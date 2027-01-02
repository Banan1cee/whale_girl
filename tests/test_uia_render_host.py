"""Use synthetic Windows child windows; never open WeChat or read user text."""
import ctypes
import sys
import time
from pathlib import Path
from types import SimpleNamespace as Node
from unittest import TestCase, main
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
import uia_boot
import uia_tree
import uia_render


def control(cls, handle=0, pid=7, role='PaneControl', aid='', children=()):
    return Node(ClassName=cls, AutomationId=aid, ProcessId=pid, NativeWindowHandle=handle,
                FrameworkId='Win32', ControlTypeName=role, IsOffscreen=False,
                GetChildren=lambda: list(children))


class RenderHostTests(TestCase):
    def setUp(self):
        qt = 'Qt51514QWindowIcon'
        self.frame = control(qt, 14)
        self.surface = control('MMUIRenderSubWindowHW', 15)
        self.root = control(qt, 12, children=(self.frame, self.surface))
        self.table = control('mmui::XTableView', role='ListControl', aid='MainView.session_list')
        self.editor = control('mmui::ChatInputField', role='EditControl', aid='chat_input_field')
        self.host = control('MMUIRenderSubWindowHW', 15, children=(self.table, self.editor))
        self.windows = {12: self.root, 15: self.host}
        self.pids = {12: 7, 15: 7}
        self.child = Mock(return_value=True)
        self.source = Mock(side_effect=self.windows.get)
        modules = {'win32gui': Node(IsWindow=lambda h: h in self.pids, IsChild=self.child,
                                    IsWindowVisible=lambda h: True,
                                    GetClassName=lambda h: self.windows[h].ClassName),
                   'win32process': Node(GetWindowThreadProcessId=lambda h: (1, self.pids[h])),
                   'uiautomation': Node(ControlFromHandle=self.source)}
        self.enterContext(patch.dict(sys.modules, modules))
        self.enterContext(patch.object(uia_boot, '_ensure_com', return_value=True))

    def state(self, **kw):
        return uia_boot.tree_state(12, account_window=True, **kw)

    def test_direct_child_exposes_list_behind_two_panes(self):
        self.assertEqual(self.state(), 'ok')
        self.assertIn(15, [c.args[0] for c in self.source.call_args_list])
        self.child.assert_called_with(12, 15)

    def test_render_editor_requires_a_unique_visible_input_in_our_child(self):
        self.assertIs(uia_tree.render_chat_input(self.root), self.editor)
        other = control('mmui::ChatInputField', role='EditControl', aid='other.chat_input_field')
        self.host.GetChildren = lambda: [other, self.editor]
        self.assertIsNone(uia_tree.render_chat_input(self.root))
        other.IsOffscreen = True
        self.assertIs(uia_tree.render_chat_input(self.root), self.editor)
        self.pids[15] = 99
        self.assertIsNone(uia_tree.render_chat_input(self.root))

    def test_render_editor_cannot_replace_a_populated_or_incomplete_main_tree(self):
        other = control('mmui::ChatInputField', role='EditControl', aid='other.chat_input_field')
        for read in (lambda: [other], Mock(side_effect=TimeoutError)):
            with self.subTest(read=read):
                self.frame.GetChildren = read
                self.assertIsNone(uia_tree.render_chat_input(self.root))
                self.source.assert_not_called()

    def test_editor_only_is_not_a_session_list(self):
        self.host.GetChildren = lambda: [self.editor]
        self.assertNotEqual(self.state(), 'ok')

    def test_wrong_child_or_process_is_never_authorized(self):
        for field, value in (('NativeWindowHandle', 18), ('ProcessId', 8)):
            with self.subTest(field=field), patch.object(self.host, field, value):
                self.assertNotEqual(self.state(), 'ok')
        self.pids[15] = 8
        self.assertNotEqual(self.state(), 'ok')
        self.pids[15] = 7
        self.child.return_value = False
        self.assertNotEqual(self.state(), 'ok')

    def test_wrong_process_below_a_legitimate_host_is_rejected(self):
        self.table.ProcessId = 99
        self.assertNotEqual(self.state(), 'ok')

    def test_window_changes_during_enumeration_discard_the_whole_read(self):
        def children():
            self.pids[12] = 9
            return [self.table, self.editor]
        self.host.GetChildren = children
        self.assertNotEqual(self.state(), 'ok')
        self.assertEqual(self.pids[12], 9)

    def test_exhausted_budget_does_not_allow_a_second_walk(self):
        self.assertNotEqual(self.state(max_nodes=2), 'ok')
        self.source.assert_called_once_with(12)

    def test_existing_chat_tree_never_uses_a_different_window(self):
        self.root.GetChildren = lambda: [self.table]
        self.assertEqual(self.state(), 'ok')
        self.source.assert_called_once_with(12)

    def test_session_list_id_on_a_button_does_not_authorize(self):
        button = control('QPushButton', role='ButtonControl', aid='MainView.session_list')
        self.root.GetChildren = lambda: [button]
        self.assertFalse(uia_tree.is_session_list(button))
        self.assertIsNone(uia_tree.session_list([button]))
        self.assertNotEqual(self.state(), 'ok')

    def test_native_session_query_checks_the_control_role(self):
        self.root.ClassName = 'mmui::MainWindow'
        self.root.GetChildren = lambda: []
        hit = Node(CurrentProcessId=7, CurrentClassName='QWidget', CurrentAutomationId='session_list')
        self.root.Element = Node(FindFirst=lambda *_: hit)
        client = Node(IUIAutomation=Mock())
        impl = Node(_AutomationClient=Node(instance=lambda: client),
                    PropertyId=Node(ClassNameProperty=1, AutomationIdProperty=2))
        sys.modules['uiautomation'].Control = Node(CreateControlFromElement=lambda _: self.table)
        with patch.dict(sys.modules, {'uiautomation.uiautomation': impl}):
            for role, expected in (('ButtonControl', 'shell'), ('ListControl', 'ok')):
                self.table.ControlTypeName = role
                self.assertEqual(self.state(strict=True, expected_pid=7), expected)
                self.assertEqual(uia_tree.is_session_list(self.table), expected == 'ok')

    def test_strict_diagnostics_never_confirm_an_interrupted_or_truncated_read(self):
        self.root.GetChildren = lambda: [self.table, self.editor]
        self.assertEqual(self.state(strict=True, expected_pid=7, max_nodes=1), 'unreachable')
        self.editor.GetChildren = Mock(side_effect=OSError('fixture'))
        self.assertEqual(self.state(strict=True, expected_pid=7), 'unreachable')
        self.editor.GetChildren = lambda: []
        self.editor.GetRuntimeId = Mock(side_effect=OSError('fixture'))
        self.assertEqual(self.state(strict=True, expected_pid=7), 'unreachable')

    def test_two_empty_panes_are_explained_without_reporting_a_chat(self):
        self.host.GetChildren = lambda: []
        self.assertEqual(self.state(), 'shell')
        self.assertEqual(self.state(strict=True, expected_pid=7), 'window_only')
        counts = dict(total=2, panels=2, mmui=0, session_list=0, rows=0, input=0, outline_buttons=0)
        for total, expected in ((2, 'window_only'), (10, 'no_chat_tree')):
            report = dict(levels={'permission_mismatch': False}, counts=dict(counts, total=total),
                          rounds=[['shell', 35]] * 3)
            self.assertEqual(uia_render.summarize(report), {
                'state': expected, 'sessionList': False, 'chatEditor': False})

    def test_truncated_report_cannot_claim_a_readable_conversation(self):
        counts = dict(total=12, panels=2, mmui=8, session_list=1, rows=2, input=1, outline_buttons=1)
        report = dict(levels={'permission_mismatch': False}, counts=counts, rounds=[['ok', 35]] * 3)
        for invalid in (dict(report, truncated=True), dict(report, counts=dict(counts, truncated=True))):
            self.assertEqual(uia_render.summarize(invalid)['state'], 'incomplete')

    def test_same_role_with_nested_viewport_is_not_a_chat_editor(self):
        self.editor.AutomationId = 'MainView.chat_input_field.viewport'
        self.assertFalse(uia_tree.is_chat_input(self.editor))

    def test_shared_matcher_distinguishes_chat_markers_from_search_and_viewport(self):
        for node, want in (
                (control('mmui::ChatSessionList', role='GroupControl'), 'sessions'),
                (control('mmui::ChatSessionCell', role='ListItemControl'), 'sessions'),
                (control('mmui::XTableView', role='ListControl', aid='MainView.chat.session_list'), 'sessions'),
                (control('QList', role='ListControl', aid='root.session_list'), 'sessions'),
                (self.editor, 'editor'),
                (control('mmui::ChatInputField', role='EditControl', aid='MainView.chat_input_field'), 'editor'),
                (control('QWidget', role='EditControl', aid='search_field'), ''),
                (control('mmui::XTableView', role='TableControl', aid='fake_session_list'), ''),
                (control('QWidget', role='ButtonControl', aid='session_list'), ''),
                (control('QWidget', role='EditControl', aid='chat_input_field.qt_scrollarea_viewport'), ''),
                (control('QWidget', role='ListControl', aid='session_list.scroll'), ''),
                (self.surface, ''), (self.frame, ''),
                (self.table, 'sessions'),
                (control('QWidget', role='EditControl', aid='MainView.chat_input_field'), 'editor'),
                (control('QWidget', role='EditControl', aid='x.chat_input_field.viewport'), ''),
                (control('QWidget', role='ListControl', aid='x.session_list.viewport'), '')):
            with self.subTest(want=want, aid=node.AutomationId):
                self.assertEqual(uia_render.control_kind(node), want)
                self.assertEqual(uia_tree.is_chat_input(node), want == 'editor')
                self.assertEqual(uia_tree.is_session_list(node) or node.ClassName == 'mmui::ChatSessionCell',
                                 want == 'sessions')

    def test_array_path_and_walk_share_the_same_rebound_controls(self):
        if sys.platform != 'win32':
            self.enterContext(patch.object(ctypes, 'WinDLL', create=True))
        import bg_sender
        raw = [self.frame, self.surface]
        self.root.Element = Node(FindAll=lambda *_: Node(Length=2, GetElement=raw.__getitem__))
        client = Node(IUIAutomation=Node(CreateTrueCondition=lambda: True))
        impl = Node(_AutomationClient=Node(instance=lambda: client))
        package = sys.modules['uiautomation']
        package.Control = Node(CreateControlFromElement=lambda x: x)
        with patch.dict(sys.modules, {'uiautomation.uiautomation': impl}):
            self.assertEqual(bg_sender._descendants(self.root), raw + [self.table, self.editor])
            # 提供方仍声称有两个控件，但第二个已被撤销，不能沿用过期数组。
            raw.pop()
            self.assertEqual(bg_sender._descendants(self.root), [])

    def test_interrupted_host_enumeration_drops_partial_evidence(self):
        def partial():
            yield self.table
            raise RuntimeError('window replaced')
        self.host.GetChildren = partial
        self.assertNotEqual(self.state(), 'ok')

    def test_interrupted_parent_cannot_be_treated_as_exactly_two_panes(self):
        def partial():
            yield self.frame
            yield self.surface
            raise OSError('fixture')
        self.root.GetChildren = partial
        self.assertNotEqual(self.state(), 'ok')
        self.source.assert_called_once_with(12)
        self.assertEqual(self.state(strict=True, expected_pid=7), 'unreachable')

    def test_strict_must_not_yield_an_editor_before_the_rest_has_been_read(self):
        stale = control('child')
        stale.GetChildren = Mock(side_effect=OSError('provider gone'))
        root = control('mmui::MainWindow', children=[self.editor, stale])
        with self.assertRaises(RuntimeError):
            next(uia_tree.descendants(root, deadline=time.monotonic() + 2, strict=True))
        self.assertEqual(next(uia_tree.descendants(root, deadline=time.monotonic() + 2))[1],
                         self.editor)

    def test_strict_requires_complete_finite_walk(self):
        root = control('QWidget', children=[self.editor])
        self.assertEqual(list(uia_tree.descendants(root, deadline=time.monotonic() + 2,
                                                   max_nodes=1, max_depth=1, strict=True)),
                         [(1, self.editor)])
        self.editor.GetChildren = lambda: [self.table]
        for limits in ({'max_nodes': 1}, {'max_depth': 1}):
            with self.subTest(limits=limits), self.assertRaises(RuntimeError):
                list(uia_tree.descendants(root, deadline=time.monotonic() + 2, strict=True, **limits))
        with self.assertRaises(TimeoutError):
            list(uia_tree.descendants(root, deadline=0, strict=True))
        self.editor.GetChildren = lambda: [self.editor]
        with self.assertRaises(RuntimeError):
            list(uia_tree.descendants(root, deadline=time.monotonic() + 2, strict=True))

    def test_strict_reports_broken_rebound_children_without_partial_evidence(self):
        self.host.GetChildren = Mock(side_effect=OSError('provider gone'))
        with self.assertRaises(RuntimeError):
            list(uia_tree.descendants(self.root, deadline=time.monotonic() + 2, strict=True))
        self.host.GetChildren = lambda: [self.table, self.editor]
        view = list(uia_tree.descendants(self.root, deadline=time.monotonic() + 2, strict=True))
        self.assertEqual([n for _, n in view], [self.frame, self.surface, self.table, self.editor])
        self.pids[15] = 8
        with self.assertRaises(RuntimeError):
            list(uia_tree.descendants(self.root, deadline=time.monotonic() + 2, strict=True))

    def test_unverified_duplicate_or_malformed_counts_cannot_claim_a_unique_editor(self):
        good = {'levels': {'permission_mismatch': False},
                'rounds': [['ok', 90], ['ok', 88], ['ok', 32]],
                'counts': {'total': 30, 'panels': 2, 'mmui': 25, 'session_list': 1,
                           'rows': 12, 'input': 1, 'outline_buttons': 1}}
        self.assertEqual(uia_render.summarize(good)['state'], 'both')
        for inputs in (2, True, -1, 55, '1', None):
            row = dict(good, counts=dict(good['counts'], input=inputs))
            self.assertFalse(uia_render.summarize(row)['chatEditor'])
        for override in ({'rounds': [['ok', 1]]}, {'error': 'unavailable'},
                         {'rounds': [['timeout', 600]] * 3}, {'levels': {'permission_mismatch': True}}):
            summary = uia_render.summarize(dict(good, **override))
            self.assertFalse(summary['sessionList'] or summary['chatEditor'])

    def test_two_panels_missing_or_separate_controls_have_distinct_results(self):
        for expected, state, lists, inputs in [('window_only','window_only',0,0),
                                               ('editor_only','shell',0,1),
                                               ('list_only','ok',1,0),
                                               ('ambiguous','ok',1,2)]:
            panels = state == 'window_only'
            counts = dict(total=2 if panels else 11, panels=2, mmui=0 if panels else 8,
                          session_list=lists, rows=0, input=inputs, outline_buttons=0)
            report = dict(levels={'permission_mismatch': False}, counts=counts, rounds=[[state, 35]] * 3)
            self.assertEqual(uia_render.summarize(report)['state'], expected)


if __name__ == '__main__':
    main()
