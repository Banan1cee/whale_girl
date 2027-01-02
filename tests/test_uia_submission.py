"""Exercise sender dispatch and the shipped mention workflow with inert UI controls."""
import sys
from types import SimpleNamespace as NS
from typing import List, Optional, Union
from unittest.mock import Mock, patch

from keyboard_fixture import KeyboardFixture
from test_refactor_t14_attempts import SafeFixture, load
from send_attempt import last_result


class SubmissionTests(SafeFixture):
    def setup_chat(self):
        r, g, u, methods = self.runtime(native_composer=True)
        class UIA(NS):
            click_mention = Mock(return_value=True)
            _compare_norm = staticmethod(lambda value: ''.join(value.split()))

        u = UIA(**vars(u), _send_attempted=True, window_kind=lambda: 'main',
                _read_edit_value=lambda edit: edit.value)
        r.UIA_CACHE['u'] = u
        d = KeyboardFixture(self, r, u)
        rhythm = NS(gate=Mock(), nap=Mock(), point=lambda box: box[:2])
        # 模拟可用的新版面板。若它接到发送请求，已绕开本次会话和撤权复核。
        self.panel_send = Mock(return_value=True)
        self.enterContext(patch.dict(sys.modules, {
            'wechatauto': NS(rhythm=rhythm),
            'wechatauto.uia_driver': NS(WeChatUIA=UIA),
            'wechatauto._uia_send': NS(send=self.panel_send),
        }))
        response = NS(success=lambda *a, **kw: True, failure=lambda *a, **kw: False)
        scope = dict(__package__='wechatauto', Optional=Optional, Union=Union, List=List,
                     WxParam=NS(BACKGROUND_SEND=False), WxResponse=response, time=g.time,
                     rhythm=rhythm, wxlog=Mock())

        class GUI:
            at_member = load('vendor/wechatauto/guia.py', 'at_member', scope)
            _send_by_panel = load('vendor/wechatauto/guia.py', '_send_by_panel', scope)
            _read_input_value = load('vendor/wechatauto/guia.py', '_read_input_value', scope)

        r.gui = GUI()
        r.gui.main_hwnd, r.gui._uia = 123, u
        r.gui._get_uia = Mock(return_value=u)
        r.gui.get_input_box = lambda: (0, 600, 800, 780)
        r.gui.right_pane_left, r.gui.render_w, r.gui.render_h = 0, 800, 780
        r.gui.origin_x, r.gui.origin_y = 0, 0
        r.gui.open_chat = Mock(return_value=False)
        r.gui._update_render_rect = Mock()
        r.gui.ensure_visible = r.gui.focus_input = lambda: True
        r.gui._input = NS(type_unicode=lambda value: setattr(d.composer, 'value', value))
        r.gui.ocr = Mock(return_value=[('member', 1, 2, 3, 4)])
        r.gui.wx_click = Mock(side_effect=lambda x, y: setattr(d.composer, 'value', '@member\u2005'))
        r.gui.input_text = Mock(return_value=True)
        r.gui.click_send = Mock(return_value=False)
        u.send_text.return_value = True
        self.r, self.u, self.d, self.g, self.methods = r, u, d, g, methods
        self.rhythm = rhythm
        self.text = '0123456789'
        self.pasted = self.text

        def change(event):
            if event == 'key:1':
                d.composer.value = self.pasted
        d.change = change

    def send(self, member=None):
        args = [self.text, 'fixture-room', 'fixture-peer']
        if member is not None:
            args.insert(0, member)
        self.methods['send_at' if member else 'send_text'](self.r, *args)
        return last_result().status

    def test_never_accepts_partial_unknown_or_different_text(self):
        for pasted in ('01234', None, '012345678x', ''):
            with self.subTest(pasted=pasted):
                self.setup_chat()
                self.pasted = pasted
                self.assertEqual(self.send(), 'uncertain')
                self.assertEqual(self.d.keys, [86])
                self.assertEqual(self.d.composer.value, pasted)
                self.r.recover_uia.assert_not_called()

    def test_recheck_after_gate_and_before_enter(self):
        self.setup_chat()
        self.rhythm.gate.side_effect = lambda *_: setattr(self.d, 'focus', self.d.search)
        self.assertEqual(self.send(), 'uncertain')
        self.assertNotIn(13, self.d.keys)

    def test_switch_during_final_value_read_cannot_authorize_the_next_key(self):
        for before_paste in (True, False):
            for change in ('chat', 'control'):
                with self.subTest(before_paste=before_paste, change=change):
                    self.setup_chat()
                    body_reads = 0
                    changed = False

                    def read():
                        nonlocal body_reads, changed
                        value = self.d.composer.value
                        if self.d.keys == [86]:
                            body_reads += 1
                        # 粘贴前 Ctrl 已按下。回车前先等正文完整，再做最后一次核对。
                        at_paste = self.d.native.keybd_event.called and not self.d.keys
                        if (at_paste if before_paste else body_reads == 2):
                            changed = True
                            if change == 'chat':
                                self.d.composer.Name = self.u.current_chat.return_value = 'other-chat'
                            else:
                                self.d.composer.GetRuntimeId = lambda: [99]
                        return NS(Value=value)

                    self.d.composer.GetValuePattern = read
                    self.assertEqual(self.send(), 'uncertain')
                    self.assertTrue(changed)
                    self.assertEqual(self.d.keys, [] if before_paste else [86])
                    if before_paste:
                        self.assertEqual(self.d.native.keybd_event.call_args.args[:3], (17, 0, 2))
                    self.r.recover_uia.assert_not_called()
                    self.assertEqual(self.d.clip, 'fixture-old-clipboard')

    def test_foreground_must_be_ready_before_session_navigation(self):
        self.setup_chat()
        self.r.snapshot_win_state.return_value['fg'] = 999
        self.u.current_chat.return_value = 'other'
        self.u.open_chat.return_value = False
        self.methods['uia_send'](self.r, self.text, 'fixture-room', 'fixture-peer')
        self.u.open_chat.assert_not_called()
        self.assertFalse(self.d.keys)

    def test_wrong_root_or_pid_stops_before_navigation_or_input(self):
        for kind in ('root', 'pid', 'hwnd'):
            with self.subTest(kind=kind):
                self.setup_chat()
                self.u.current_chat.return_value = 'other'
                self.u.open_chat.return_value = False
                if kind == 'root':
                    self.d.root.NativeWindowHandle = 987
                elif kind == 'pid':
                    self.u._bound_pid = 789
                else:
                    self.u.hwnd = 987
                self.assertEqual(self.send(), 'cancelled')
                self.u.current_chat.assert_not_called()
                self.u.open_chat.assert_not_called()
                self.assertFalse(last_result().may_have_sent)
                self.assertFalse(self.d.keys)

    def test_change_during_draft_read_is_pre_input_failure(self):
        self.setup_chat()
        def read():
            self.u.current_chat.return_value = self.d.composer.Name = 'other'
            return NS(Value='')
        self.d.composer.GetValuePattern = read
        self.assertEqual(self.send(), 'cancelled')
        self.assertFalse(last_result().may_have_sent)
        self.assertFalse(self.d.keys)

    def test_submit_once_and_check_same_chat_after_enter(self):
        for switch, expected in [(True, 'uncertain'), (False, 'submitted')]:
            with self.subTest(switch=switch):
                self.setup_chat()
                if switch:
                    self.d.change = lambda event: setattr(self.u.current_chat, 'return_value', 'other') if event == 'key:2' else None
                self.assertEqual(self.send(), expected)
                self.assertEqual(self.d.keys, [86, 13])
                self.assertEqual(self.d.clip, 'fixture-old-clipboard')
                self.u.send_text.assert_not_called()

    def test_no_cached_driver_when_factory_stops_returning_it(self):
        self.setup_chat()
        self.r.gui._get_uia.return_value = None
        self.r.new_window_driver = Mock(return_value=self.r.gui)
        self.assertNotEqual(self.send(), 'submitted')
        self.u.send_text.assert_not_called()
        self.assertFalse(self.d.keys)

    def test_switch_or_cancellation_during_modifier_stops_paste(self):
        from send_attempt import logical_operation
        from uia_submit import prepare, submit
        for kind in ('chat', 'cancel'):
            with self.subTest(kind=kind):
                self.setup_chat()
                def change(event):
                    if event == 'ctrl' and kind == 'chat':
                        self.d.composer.Name = self.u.current_chat.return_value = 'other'
                self.d.change = change
                def cancelled():
                    return kind == 'cancel' and self.d.native.keybd_event.called
                with logical_operation() as op:
                    op.reserve('test')
                    composer = prepare(self.r, self.u, op, self.g.time.sleep, cancelled)
                    submit(composer, 'fixture-room', self.text, op, self.g.time.sleep)
                self.assertEqual(self.d.keys, [])
                self.assertEqual(self.d.native.keybd_event.call_args.args[:3], (17, 0, 2))

    def test_chat_changes_while_reading_empty_composer_after_enter(self):
        self.setup_chat()
        def read():
            if 13 in self.d.keys:
                self.d.composer.Name = self.u.current_chat.return_value = 'other'
            return NS(Value=self.d.composer.value)
        self.d.composer.GetValuePattern = read
        self.assertEqual(self.send(), 'uncertain')
        self.assertEqual(self.d.keys, [86, 13])

    def test_replaced_editor_cannot_confirm_the_original_submission(self):
        for during_read in (True, False):
            with self.subTest(during_read=during_read):
                self.setup_chat()
                original = self.d.change

                def replace():
                    self.d.composer.GetRuntimeId = lambda: [99]

                def change(event):
                    original(event)
                    if not during_read and event == 'key:2':
                        replace()

                def read():
                    if during_read and 13 in self.d.keys:
                        replace()
                    return NS(Value=self.d.composer.value)

                self.d.change = change
                self.d.composer.GetValuePattern = read
                self.assertEqual(self.send(), 'uncertain')
                self.assertEqual(self.d.keys, [86, 13])
                self.r.recover_uia.assert_not_called()

    def test_mention_uses_refreshed_window_origin_for_ocr_and_click(self):
        self.setup_chat()
        gui = type(self.r.gui)
        del self.r.gui._update_render_rect, self.r.gui.ocr
        gui._update_render_rect = lambda attempt: setattr(attempt, 'origin_x', 100)
        gui.ocr = lambda attempt, _: [('member', 1, 2, 3, 4)] if attempt.origin_x == 100 else []
        self.pasted = '@member ' + self.text
        self.r.gui.wx_click.side_effect = lambda *_: setattr(self.d.composer, 'value', '@member ')
        self.assertEqual(self.send('member'), 'submitted')
        self.r.gui.wx_click.assert_called_once_with(101, 2)

    def test_never_read_a_foreign_threads_root(self):
        self.setup_chat()
        owner = self.r.gui
        owner._uia = NS(_whale_thread=object())

        def acquire(refresh=False):
            if owner._uia is not None and owner._uia is not self.u:
                raise AssertionError('foreign control was still cached')
            owner._uia = self.u
            return self.u

        owner._get_uia.side_effect = acquire
        self.assertEqual(self.send(), 'submitted')
        self.assertEqual(self.d.keys, [86, 13])

    def test_rebuilt_window_uses_checked_paste_in_its_own_worker(self):
        import threading
        self.setup_chat()
        self.g.threading = threading
        fresh = self.r.gui
        fresh.send_msg = Mock(return_value=True)
        def rebind(refresh=False):
            fresh._uia = self.u
            return self.u
        fresh._get_uia.side_effect = rebind
        self.r.gui = NS(_get_uia=Mock(return_value=None))
        self.r.new_window_driver = Mock(return_value=fresh)
        self.r.recover_uia.return_value = False
        self.pasted = '01234'
        self.send()
        fresh.send_msg.assert_not_called()
        self.assertEqual(self.d.keys, [86])
        self.assertEqual(self.d.composer.value, self.pasted)

    def test_mention_no_second_navigation_or_clear(self):
        self.setup_chat()
        self.pasted = '@member\u2005' + self.text
        self.assertEqual(self.send('member'), 'submitted')
        self.panel_send.assert_not_called()
        self.u.click_mention.assert_not_called()
        self.r.gui.wx_click.assert_called_once()
        self.r.gui.open_chat.assert_not_called()
        self.r.gui.input_text.assert_not_called()
        self.r.gui.click_send.assert_not_called()
        self.assertIs(self.r.gui._get_uia(), self.u)
        self.assertEqual(self.d.keys, [86, 13])

    def test_mention_rechecks_focus_and_permission_after_upstream_waits(self):
        from send_attempt import logical_operation
        for point in ('draft_focus', 'draft_permission', 'popup_permission'):
            with self.subTest(point=point):
                self.setup_chat()
                typed = self.r.gui._input.type_unicode = Mock(wraps=self.r.gui._input.type_unicode)
                def read(edit):
                    if point == 'draft_focus':
                        self.d.focus = self.d.search
                    return edit.value
                with patch('uia_submit.control_value', side_effect=read) as value, logical_operation() as operation:
                    operation.cancelled = lambda: ((point == 'draft_permission' and value.called)
                                                   or (point == 'popup_permission' and self.r.gui.ocr.called))
                    self.assertEqual(self.send('member'), 'uncertain')
                self.assertTrue(value.called)
                self.assertEqual(typed.call_count, int(point == 'popup_permission'))
                self.r.gui.wx_click.assert_not_called()
                self.panel_send.assert_not_called()
                self.assertEqual(self.d.keys, [])

    def test_mention_cancelled_after_member_selection_never_pastes_or_retries(self):
        from send_attempt import logical_operation
        self.setup_chat()
        with logical_operation() as operation:
            operation.cancelled = lambda: self.r.gui.wx_click.called
            self.assertEqual(self.send('member'), 'uncertain')
        self.r.gui.wx_click.assert_called_once()
        self.panel_send.assert_not_called()
        self.assertEqual(self.d.keys, [])
        self.assertEqual(self.d.clip, 'fixture-old-clipboard')
        self.r.recover_uia.assert_not_called()

    def test_mention_preserves_only_the_real_prefix_not_editor_terminator(self):
        self.setup_chat()
        self.r.gui.wx_click.side_effect = lambda *_: setattr(self.d.composer, 'value', '@member\u2005\r\n')
        self.pasted = '@member\u2005' + self.text
        self.assertEqual(self.send('member'), 'submitted')
        self.assertEqual(self.d.keys, [86, 13])

    def test_strict_background_does_not_activate_wechat_for_mention(self):
        self.setup_chat()
        self.g.BG_SEND.update(enabled=True, fallback=False)
        self.r.snapshot_win_state.return_value['fg'] = 999
        self.assertFalse(self.methods['send_at'](self.r, 'member', self.text, 'fixture-room', 'fixture-peer'))
        self.r.force_send_foreground.assert_not_called()
        self.r.gui._get_uia.assert_not_called()
        self.assertFalse(self.d.keys)

    def test_account_rebind_does_not_replace_another_threads_root(self):
        self.setup_chat()
        self.r._compat_mod = lambda: None
        self.u._whale_thread = object()
        self.u._anchor = Mock(return_value=NS(NativeWindowHandle=123))
        rebind = load('bridge/account_mixin.py', 'rebind_uia', {})
        self.assertTrue(rebind(self.r, 123))
        self.u._anchor.assert_not_called()
        self.assertIs(self.u._win, self.d.root)

    def test_plugin_permission_revocation_after_paste_prevents_enter(self):
        from send_attempt import logical_operation
        self.setup_chat()
        with logical_operation() as operation:
            operation.cancelled = lambda: bool(self.d.keys)
            self.send()
        self.assertEqual(self.d.keys, [86])
        self.assertEqual(operation.result.status, 'uncertain')

    def test_mention_missing_prefix_or_unconfirmed_click_never_submits(self):
        for kind in ('wrong', 'lost', 'duplicate', 'substring', 'no_click'):
            with self.subTest(kind=kind):
                self.setup_chat()
                if kind == 'wrong':
                    self.r.gui.wx_click.side_effect = lambda *_: setattr(self.d.composer, 'value', '@other ')
                elif kind == 'duplicate':
                    self.r.gui.ocr.return_value *= 2
                elif kind == 'substring':
                    self.r.gui.ocr.return_value = [('othermember', 1, 2, 3, 4)]
                elif kind == 'no_click':
                    self.r.gui.at_member = Mock(return_value=True)
                self.assertEqual(self.send('member'), 'uncertain')
                self.assertNotIn(13, self.d.keys)
                if kind in ('duplicate', 'substring'):
                    self.r.gui.wx_click.assert_not_called()
