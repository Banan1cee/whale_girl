"""Group UI targets must come from the group's own contact, never a member."""
import ctypes
import sqlite3
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

from bridge_ast import load_function
from test_care_target_name import env_with


class GroupSendResolutionTests(unittest.TestCase):
    def environment(self, contact_name='', group_name=''):
        env = env_with()
        env.update(db=SimpleNamespace(get_nickname=Mock(return_value=contact_name),
                                      group_id_to_name=Mock(return_value=group_name),
                                      get_groups=Mock(return_value=[]),
                                      search_contact=Mock(return_value=[]),
                                      get_group_members=Mock(return_value=[])),
                   name_cache={}, alias_cache={}, sessions={}, me='self-test')
        load_function('display_name', env)
        load_function('aliases_for', env)
        load_function('_unique_group_aliases', env)
        load_function('_group_title_maps_uniquely', env)
        return env

    @staticmethod
    def group(username='12345@chatroom', members=('小林', '小雨'), name=''):
        roster = [{'username': 'self-test', 'nick_name': '鲸鲸'}]
        roster.extend({'username': f'fixture-peer-{index}', 'nick_name': nickname}
                      for index, nickname in enumerate(members))
        return {'username': username, 'name': name or username, 'members': roster}

    def test_default_group_resolves_to_full_member_title(self):
        env = self.environment()
        group = self.group()
        env['db'].get_groups.return_value = [group]
        self.assertEqual(env['ui_chat_name'](group['username'], group['username']), '小林、小雨')
        self.assertNotIn(group['username'], env['name_cache'])

    def test_default_group_does_not_use_a_single_member_or_an_incomplete_title(self):
        env = self.environment()
        for members in (('小林',), ('小林', '', '小雨')):
            with self.subTest(members=members):
                group = self.group(members=members)
                env['db'].get_groups.return_value = [group]
                self.assertEqual(env['ui_chat_name'](group['username']), '')

    def test_verified_default_title_does_not_pick_up_a_partial_alias(self):
        env = self.environment(group_name='12345@chatroom')
        group = self.group(members=('小林', '小雨', '小文'))
        env['db'].get_groups.return_value = [group]
        env['db'].get_group_members.return_value = group['members'][:-1]
        title = env['ui_chat_name'](group['username'])
        self.assertEqual(env['aliases_for'](group['username'], title), ['小林、小雨、小文'])
        env['db'].get_group_members.assert_not_called()

    def test_default_group_rejects_groups_with_the_same_displayed_member_names(self):
        env = self.environment()
        first = self.group()
        second = self.group('67890@chatroom', ('小雨', '小林'))
        env['db'].get_groups.return_value = [first, second]
        self.assertEqual(env['ui_chat_name'](first['username']), '')

    def test_default_group_rejects_a_contact_with_the_same_display_name(self):
        env = self.environment()
        group = self.group()
        env['db'].get_groups.return_value = [group]
        env['db'].search_contact.return_value = [{'username': 'fixture-peer', 'remark': '小林、小雨'}]
        self.assertEqual(env['ui_chat_name'](group['username']), '')

    def test_group_with_only_local_remark_is_a_searchable_target(self):
        env = self.environment(contact_name='本地群备注', group_name='12345@chatroom')
        env['db'].search_contact.return_value = [
            {'username': '12345@chatroom', 'nick_name': '', 'remark': '本地群备注'}
        ]
        self.assertEqual(env['ui_chat_name']('12345@chatroom', '12345@chatroom'), '本地群备注')
        self.assertIn('本地群备注', env['aliases_for']('12345@chatroom', '本地群备注'))
        env['db'].get_nickname.assert_called_with('12345@chatroom')

    def test_last_group_sender_is_never_used_as_group_title(self):
        env = self.environment()
        env['sessions']['12345@chatroom'] = {'last_sender': '某位群友'}
        self.assertEqual(env['ui_chat_name']('12345@chatroom', ''), '')
        self.assertNotIn('12345@chatroom', env['name_cache'])

    def test_empty_alias_lookup_is_retried_when_contact_snapshot_catches_up(self):
        env = self.environment()
        self.assertEqual(env['aliases_for']('12345@chatroom'), [])
        env['db'].group_id_to_name.return_value = '后来读取到的群名'
        env['db'].search_contact.return_value = [
            {'username': '12345@chatroom', 'nick_name': '后来读取到的群名', 'remark': ''}
        ]
        self.assertEqual(env['aliases_for']('12345@chatroom'), ['后来读取到的群名'])

    def test_unavailable_contact_api_can_use_exact_group_name(self):
        env = self.environment(group_name='测试群')
        env['db'].get_nickname.side_effect = RuntimeError('mock contact snapshot unavailable')
        self.assertEqual(env['ui_chat_name']('12345@chatroom'), '测试群')

    def test_blank_contact_remark_does_not_hide_canonical_group_name(self):
        env = self.environment(contact_name=' \u3000 ', group_name=' 测试群 ')
        self.assertEqual(env['ui_chat_name']('12345@chatroom', '12345@chatroom'), '测试群')
        env['db'].group_id_to_name.assert_called_once_with('12345@chatroom')

    def test_missing_group_name_is_retried_after_named_contact_becomes_available(self):
        env = self.environment(contact_name=' ', group_name='  ')
        self.assertEqual(env['ui_chat_name']('12345@chatroom'), '')
        self.assertEqual(env['name_cache'], {})
        env['db'].get_nickname.return_value = '真实群备注'
        self.assertEqual(env['ui_chat_name']('12345@chatroom'), '真实群备注')

    def test_internal_id_is_never_cached_as_a_group_name(self):
        env = self.environment(contact_name='12345@chatroom', group_name='12345@chatroom')
        self.assertEqual(env['ui_chat_name']('12345@chatroom'), '')
        self.assertEqual(env['name_cache'], {})

    def test_named_two_person_group_does_not_add_the_only_member_alias(self):
        env = self.environment(group_name='TestGroup')
        group = self.group(members=('FriendA',), name='TestGroup')
        env['db'].get_groups.return_value = [group]
        env['db'].get_group_members.return_value = group['members']
        self.assertEqual(env['aliases_for'](group['username'], 'TestGroup'), ['TestGroup'])
        env['alias_cache'].clear()
        self.assertEqual(env['aliases_for'](group['username']), ['TestGroup'])

    def test_named_group_with_several_members_keeps_only_the_group_name(self):
        env = self.environment(group_name='项目讨论')
        group = self.group(members=('小林', '小雨', '小文'), name='项目讨论')
        env['db'].get_groups.return_value = [group]
        env['db'].get_group_members.return_value = group['members']
        self.assertEqual(env['aliases_for'](group['username'], '项目讨论'), ['项目讨论'])

    def test_unnamed_group_still_falls_back_to_member_names(self):
        env = self.environment(group_name='12345@chatroom')
        two = self.group(members=('FriendA',))
        env['db'].get_groups.return_value = [two]
        env['db'].get_group_members.return_value = two['members']
        self.assertEqual(env['aliases_for'](two['username']), ['FriendA'])
        env['alias_cache'].clear()
        many = self.group(members=('小林', '小雨'))
        env['db'].get_groups.return_value = [many]
        env['db'].get_group_members.return_value = many['members']
        self.assertEqual(env['aliases_for'](many['username'], '12345@chatroom'), ['小林、小雨'])

    def test_background_open_chat_does_not_treat_the_member_friend_as_a_second_group(self):
        sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
        with patch.object(ctypes, 'WinDLL', Mock(), create=True), \
                patch.object(ctypes, 'windll', Mock(), create=True):
            from bridge import bg_sender as bg
        try:
            from send_attempt import logical_operation
        except ImportError:
            from bridge.send_attempt import logical_operation

        env = self.environment(group_name='TestGroup')
        group = self.group(members=('FriendA',), name='TestGroup')
        env['db'].get_groups.return_value = [group]
        env['db'].get_group_members.return_value = group['members']
        aliases = env['aliases_for'](group['username'], 'TestGroup')

        clicked = []
        sender = SimpleNamespace(hwnd=4242, click_screen=lambda *xy: clicked.append(xy))
        ctrl = SimpleNamespace(BoundingRectangle=SimpleNamespace(left=0, top=0, right=200, bottom=40))
        friend = SimpleNamespace(BoundingRectangle=SimpleNamespace(left=0, top=40, right=200, bottom=80))
        rows = [('TestGroup', ctrl), ('FriendA', friend)]
        info = dict(nodes=[1] * 200, edit=object(), value='', send_xy=(1, 2),
                    chat='别的会话', rows=rows, tabs=[])
        log = Mock()
        with logical_operation() as operation:
            operation.bind_identity(group['username'])
            with patch.object(bg, 'read_ui', side_effect=[info, dict(info, chat='TestGroup')]), \
                    patch.object(bg.time, 'sleep'):
                opened = bg.open_chat(sender, aliases, log=log)
        logged = ' '.join(str(call) for call in log.call_args_list)
        self.assertNotIn('有多个同名会话候选', logged)
        self.assertEqual(aliases, ['TestGroup'])
        self.assertTrue(opened)
        self.assertEqual(clicked, [(100, 20)])

    def test_hidden_named_group_does_not_send_to_visible_contact_with_same_remark(self):
        """目标群在第 41 行不可见时，不能把同名备注的联系人 B 当成这个群。"""
        sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
        with patch.object(ctypes, 'WinDLL', Mock(), create=True), \
                patch.object(ctypes, 'windll', Mock(), create=True):
            from bridge import bg_sender as bg
        try:
            from send_attempt import logical_operation
        except ImportError:
            from bridge.send_attempt import logical_operation

        env = self.environment(group_name='TestGroup')
        group = self.group(members=('FriendA',), name='TestGroup')
        env['db'].get_group_members.return_value = group['members']
        env['db'].search_contact.return_value = [
            {'username': group['username'], 'nick_name': 'TestGroup', 'remark': ''},
            {'username': 'wxid_friend_a', 'nick_name': 'FriendA', 'remark': ''},
            {'username': 'wxid_b', 'nick_name': '联系人B', 'remark': 'TestGroup'},
        ]
        aliases = env['aliases_for'](group['username'], 'TestGroup')

        clicked = []
        typed = []
        submitted = []
        sender = SimpleNamespace(
            hwnd=4242,
            click_screen=lambda *xy: clicked.append(xy),
            type_text=lambda text, **kwargs: typed.append(text) or (True, []),
        )
        friend = SimpleNamespace(BoundingRectangle=SimpleNamespace(left=0, top=0, right=200, bottom=40))
        contact_b = SimpleNamespace(BoundingRectangle=SimpleNamespace(left=0, top=40, right=200, bottom=80))
        filler = SimpleNamespace(BoundingRectangle=SimpleNamespace(left=0, top=80, right=200, bottom=120))
        # 可见列表只有前 40 行：私聊 FriendA、备注为 TestGroup 的联系人 B，以及其它会话。
        # 目标群 TestGroup 在第 41 行，不在这份列表里。
        rows = [('FriendA', friend), ('TestGroup', contact_b)]
        rows.extend((f'其他会话{i}', filler) for i in range(38))
        self.assertEqual(len(rows), 40)
        info = dict(nodes=[1] * 200, edit=object(), value='', send_xy=(1, 2),
                    chat='别的会话', rows=rows, tabs=[])
        log = Mock()

        # 与 bg_send 相同：没有可核对的群标题时，在打开会话、输入和提交之前停止。
        if aliases:
            with logical_operation() as operation:
                operation.bind_identity(group['username'])
                with patch.object(bg, 'read_ui', side_effect=[info, dict(info, chat='TestGroup')]), \
                        patch.object(bg.time, 'sleep'):
                    opened = bg.open_chat(sender, aliases, log=log)
            if opened:
                sender.type_text('hello')
                submitted.append('hello')

        self.assertEqual(
            {'clicked': clicked, 'typed': typed, 'submitted': submitted, 'aliases': aliases},
            {'clicked': [], 'typed': [], 'submitted': [], 'aliases': []},
        )



class _MemoryContactDB:
    """内存 SQLite 联系人与群库，结构对齐 vendor/wechatauto/db.py。"""

    def __init__(self, contacts=(), groups=()):
        self.account = 'acct-test'
        self.wxid = 'self-test'
        self.missing = False
        self._uri = f'file:wg_group_res_{id(self)}?mode=memory&cache=shared'
        self._keeper = sqlite3.connect(self._uri, uri=True)
        self._keeper.row_factory = sqlite3.Row
        cur = self._keeper.cursor()
        cur.execute(
            'CREATE TABLE contact (id INTEGER PRIMARY KEY AUTOINCREMENT, '
            'username TEXT, nick_name TEXT, remark TEXT, alias TEXT)'
        )
        cur.execute('CREATE TABLE chat_room (id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT, owner TEXT)')
        cur.execute('CREATE TABLE chatroom_member (room_id INTEGER, member_id INTEGER)')
        ids = {}

        def ensure_contact(username, nick_name='', remark='', alias=''):
            if username in ids:
                return ids[username]
            cur.execute(
                'INSERT INTO contact (username, nick_name, remark, alias) VALUES (?, ?, ?, ?)',
                (username, nick_name, remark, alias),
            )
            ids[username] = cur.lastrowid
            return ids[username]

        ensure_contact('self-test', '鲸鲸', '')
        for c in contacts:
            ensure_contact(c['username'], c.get('nick_name', ''), c.get('remark', ''), c.get('alias', ''))
        for g in groups:
            ensure_contact(g['username'], g.get('nick_name', ''), g.get('remark', ''))
            cur.execute('INSERT INTO chat_room (username, owner) VALUES (?, ?)', (g['username'], g.get('owner', 'self-test')))
            rid = cur.lastrowid
            for m in g.get('members') or []:
                mid = ensure_contact(m['username'], m.get('nick_name', ''), m.get('remark', ''))
                cur.execute('INSERT INTO chatroom_member (room_id, member_id) VALUES (?, ?)', (rid, mid))
        self._keeper.commit()

    def close(self):
        self._keeper.close()

    def _contact_conn(self):
        if self.missing:
            return None
        conn = sqlite3.connect(self._uri, uri=True)
        conn.row_factory = sqlite3.Row
        return conn

    def get_nickname(self, user):
        conn = self._contact_conn()
        if not conn:
            return user
        try:
            row = conn.execute('SELECT nick_name, remark FROM contact WHERE username=? LIMIT 1', (user,)).fetchone()
            return (row['remark'] or row['nick_name'] or user) if row else user
        finally:
            conn.close()

    def group_id_to_name(self, chatroom_wxid):
        conn = self._contact_conn()
        if not conn:
            return None
        try:
            row = conn.execute('SELECT nick_name, username FROM contact WHERE username=? LIMIT 1', (chatroom_wxid,)).fetchone()
            return (row['nick_name'] or row['username']) if row else None
        finally:
            conn.close()

    def get_group_members(self, chatroom_wxid):
        conn = self._contact_conn()
        if not conn:
            return []
        try:
            room = conn.execute('SELECT id, owner FROM chat_room WHERE username=? LIMIT 1', (chatroom_wxid,)).fetchone()
            if not room:
                return []
            rows = conn.execute(
                'SELECT c.username, c.nick_name, c.remark FROM chatroom_member m '
                'LEFT JOIN contact c ON c.id = m.member_id WHERE m.room_id=? AND c.username IS NOT NULL',
                (room['id'],),
            ).fetchall()
            return [{'username': r['username'], 'nick_name': r['nick_name'], 'remark': r['remark']} for r in rows]
        finally:
            conn.close()

    def get_groups(self):
        conn = self._contact_conn()
        if not conn:
            return []
        try:
            rooms = conn.execute('SELECT id, username, owner FROM chat_room').fetchall()
            groups = []
            for room in rooms:
                row = conn.execute('SELECT nick_name FROM contact WHERE username=? LIMIT 1', (room['username'],)).fetchone()
                name = (row['nick_name'] if row and row['nick_name'] else room['username'])
                groups.append({
                    'username': room['username'],
                    'name': name,
                    'owner': room['owner'],
                    'members': self.get_group_members(room['username']),
                })
            return groups
        finally:
            conn.close()

    def search_contact(self, keyword):
        conn = self._contact_conn()
        if not conn:
            return []
        try:
            rows = conn.execute(
                'SELECT username, nick_name, remark FROM contact '
                'WHERE nick_name LIKE ? OR remark LIKE ? OR username LIKE ? OR alias LIKE ? LIMIT 50',
                ('%' + keyword + '%',) * 4,
            ).fetchall()
            return [{'username': r['username'], 'nick_name': r['nick_name'], 'remark': r['remark']} for r in rows]
        finally:
            conn.close()


class GroupBackgroundSendPathTests(unittest.TestCase):
    """完整 bg_send -> bg_sender.send 发送链路回归（覆盖逐字输入和整段写入）。"""

    def _run_bg_send(self, db, target_username, target_shown, rows, *,
                     initial_chat='别的会话', mode='char', prewarm_cache=False, after_prewarm=None):
        root = str(Path(__file__).resolve().parents[1])
        if root not in sys.path:
            sys.path.insert(0, root)
        with patch.object(ctypes, 'WinDLL', Mock(), create=True), \
                patch.object(ctypes, 'windll', Mock(), create=True):
            from bridge import bg_sender as bg
        try:
            from send_attempt import logical_operation
        except ImportError:
            from bridge.send_attempt import logical_operation

        env = env_with()
        env.update(
            db=db,
            me='self-test',
            name_cache={},
            alias_cache={},
            sessions={target_username: {'username': target_username}},
            ACCOUNT={'hwnd': 4242, 'verified': False},
            BG_STATS={'tried': 0, 'ok': 0, 'last': '', 'lastAt': 0.0, 'disabled': False, 'cooldownUntil': 0.0},
            _bg_hwnd=lambda: 4242,
            account_send_allowed=lambda *a, **kw: True,
            send_policy_allows=lambda *a, **kw: True,
            sticker_quarantine_allows=lambda *a, **kw: True,
        )
        for fn_name in ('display_name', 'aliases_for', '_unique_group_aliases', '_group_title_maps_uniquely', 'bg_send'):
            load_function(fn_name, env)

        if prewarm_cache:
            self.assertTrue(env['aliases_for'](target_username, target_shown))
            if after_prewarm is not None:
                after_prewarm()

        state = {'chat': initial_chat, 'value': ''}
        typed = []
        submitted = []
        row_clicks = []
        send_xy = (500, 500)

        class _LegacyPattern:
            @property
            def Value(self):
                return state['value']
            def SetValue(self, value):
                typed.append(('value', state['chat'], value))
                state['value'] = value

        class _FakeEdit:
            Name = '输入'
            BoundingRectangle = SimpleNamespace(left=10, top=400, right=400, bottom=480)
            def GetRuntimeId(self):
                return (1, 2, 3)
            def GetLegacyIAccessiblePattern(self):
                return _LegacyPattern()

        edit_ctrl = _FakeEdit()

        def click_screen(x, y, *a, **kw):
            if (x, y) == send_xy:
                submitted.append((state['chat'], state['value']))
                state['value'] = ''
                return
            for name, ctrl in rows:
                r = ctrl.BoundingRectangle
                if r.left <= x <= r.right and r.top <= y <= r.bottom:
                    row_clicks.append(name)
                    state['chat'] = name
                    return

        class _FakeSender:
            def __init__(self, hwnd):
                self.hwnd = hwnd
            def begin_input(self):
                pass
            def end_input(self):
                pass
            def click_screen(self, x, y, *a, **kw):
                click_screen(x, y, *a, **kw)
            def type_text(self, text, **kw):
                typed.append(('char', state['chat'], text))
                state['value'] += text
                return True, []

        def fake_read_ui(hwnd):
            return {
                'nodes': [1] * 200,
                'edit': edit_ctrl,
                'value': state['value'],
                'send_xy': send_xy,
                'send_button': SimpleNamespace(IsEnabled=True),
                'chat': state['chat'],
                'rows': rows,
                'tabs': [],
                'root_hwnd': hwnd,
                'ctrl': SimpleNamespace(NativeWindowHandle=hwnd, ProcessId=1234),
            }

        class _FakeWatch:
            user_takeover = False
            changed = False
            def __init__(self, *a, **kw):
                pass
            def start(self):
                pass
            def __enter__(self):
                return self
            def __exit__(self, *a):
                return False

        version = (4, 2, 2, 16) if mode == 'value' else (4, 2, 1, 57)
        fake_user32 = SimpleNamespace(
            IsIconic=lambda h: False,
            IsWindowVisible=lambda h: True,
            GetForegroundWindow=lambda: 9999,
        )
        bg_cfg = {'enabled': True, 'fallback': False, 'charGap': 0.0, 'strip': True,
                  'verify': True, 'unhide': False, 'charMode': 'utf16'}
        env.update(BG_SEND=bg_cfg, BACKGROUND_SEND=True, log=Mock(), log_warn=Mock())
        with patch.object(bg, 'read_ui', side_effect=fake_read_ui), \
                patch.object(bg, '_ensure_tree', side_effect=lambda hwnd, **kw: fake_read_ui(hwnd)), \
                patch.object(bg, '_running_wechat_version', return_value=version), \
                patch.object(bg, '_click_point_on_window', return_value=True), \
                patch.object(bg, '_has_foreground', return_value=False), \
                patch.object(bg, '_wrong_root', return_value=False), \
                patch.object(bg, '_input_snapshot', return_value=(9999, 0)), \
                patch.object(bg, '_ForegroundWatch', _FakeWatch), \
                patch.object(bg, 'WeChatSender', _FakeSender), \
                patch.object(bg, 'user32', fake_user32), \
                patch.object(bg.time, 'sleep'), \
                patch.dict(sys.modules, {'bg_sender': bg}):
            with logical_operation(5) as operation:
                ok = env['bg_send']('hello', target_shown, target_username)
                status = operation.result.status
        return {'ok': ok, 'status': status, 'typed': typed, 'submitted': submitted, 'row_clicks': row_clicks}

    @staticmethod
    def _rows_with(*visible_names):
        rows = []
        top = 0
        for name in visible_names:
            ctrl = SimpleNamespace(BoundingRectangle=SimpleNamespace(left=0, top=top, right=200, bottom=top + 20))
            rows.append((name, ctrl))
            top += 20
        filler_idx = 0
        while len(rows) < 40:
            ctrl = SimpleNamespace(BoundingRectangle=SimpleNamespace(left=0, top=top, right=200, bottom=top + 20))
            rows.append((f'其他会话{filler_idx}', ctrl))
            top += 20
            filler_idx += 1
        return rows

    def test_positive_named_two_person_group_submits_once(self):
        """#364 正例：正常已命名 2 人群（无同名冲突）应准确提交一次。"""
        db = _MemoryContactDB(
            contacts=[{'username': 'wxid_friend_a', 'nick_name': 'FriendA'}],
            groups=[{
                'username': '12345@chatroom',
                'nick_name': 'TestGroup',
                'members': [{'username': 'self-test', 'nick_name': '鲸鲸'}, {'username': 'wxid_friend_a', 'nick_name': 'FriendA'}],
            }],
        )
        self.addCleanup(db.close)
        rows = self._rows_with('FriendA', 'TestGroup')
        for mode in ('char', 'value'):
            with self.subTest(mode=mode):
                res = self._run_bg_send(db, '12345@chatroom', 'TestGroup', rows, mode=mode)
                self.assertTrue(res['ok'])
                self.assertEqual(len(res['typed']), 1)
                self.assertEqual(res['submitted'], [('TestGroup', 'hello')])

    def test_case1_separator_reordered_contact_remark_stops_even_when_open(self):
        """情况 1：群名「设计、开发」在第 41 行，私聊 B 备注为「开发、设计」或「设计/开发」，即使 B 已打开也必须零输入零提交。"""
        for remark in ('开发、设计', '设计/开发'):
            for initial_chat in ('别的会话', remark):
                for mode in ('char', 'value'):
                    with self.subTest(remark=remark, initial_chat=initial_chat, mode=mode):
                        db = _MemoryContactDB(
                            contacts=[
                                {'username': 'wxid_friend_a', 'nick_name': 'FriendA'},
                                {'username': 'wxid_b', 'nick_name': '联系人B', 'remark': remark},
                            ],
                            groups=[{
                                'username': '12345@chatroom',
                                'nick_name': '设计、开发',
                                'members': [{'username': 'self-test', 'nick_name': '鲸鲸'}, {'username': 'wxid_friend_a', 'nick_name': 'FriendA'}],
                            }],
                        )
                        try:
                            rows = self._rows_with('FriendA', remark)
                            res = self._run_bg_send(db, '12345@chatroom', '设计、开发', rows,
                                                    initial_chat=initial_chat, mode=mode)
                            self.assertFalse(res['ok'])
                            self.assertEqual(res['status'], 'identity_mismatch')
                            self.assertEqual(res['typed'], [])
                            self.assertEqual(res['submitted'], [])
                        finally:
                            db.close()

    def test_case2_missing_contact_db_after_cache_hit_stops_send(self):
        """情况 2：缓存群名后联系人库缺失（联系人和群查询均返回空），第 41 行群不可见时必须零输入零提交。"""
        for mode in ('char', 'value'):
            with self.subTest(mode=mode):
                db = _MemoryContactDB(
                    contacts=[{'username': 'wxid_friend_a', 'nick_name': 'FriendA'}],
                    groups=[{
                        'username': '12345@chatroom',
                        'nick_name': 'TestGroup',
                        'members': [{'username': 'self-test', 'nick_name': '鲸鲸'}, {'username': 'wxid_friend_a', 'nick_name': 'FriendA'}],
                    }],
                )
                try:
                    rows = self._rows_with('FriendA', 'TestGroup')
                    res = self._run_bg_send(
                        db, '12345@chatroom', 'TestGroup', rows,
                        mode=mode, prewarm_cache=True,
                        after_prewarm=lambda: setattr(db, 'missing', True),
                    )
                    self.assertFalse(res['ok'])
                    self.assertEqual(res['status'], 'identity_mismatch')
                    self.assertEqual(res['typed'], [])
                    self.assertEqual(res['submitted'], [])
                finally:
                    db.close()

        # 无 _contact_conn 时，联系人和群查询都返回空列表，同样必须拒绝。
        for mode in ('char', 'value'):
            with self.subTest(mock_empty=True, mode=mode):
                state = {'missing': False}
                group = GroupSendResolutionTests.group(members=('FriendA',), name='TestGroup')
                mock_db = SimpleNamespace(
                    account='acct-test', wxid='self-test',
                    get_nickname=lambda u: '' if state['missing'] else 'TestGroup',
                    group_id_to_name=lambda u: None if state['missing'] else 'TestGroup',
                    get_groups=lambda: [] if state['missing'] else [group],
                    search_contact=lambda k: [] if state['missing'] else [{'username': '12345@chatroom', 'nick_name': 'TestGroup', 'remark': ''}],
                    get_group_members=lambda u: [] if state['missing'] else group['members'],
                )
                rows = self._rows_with('FriendA', 'TestGroup')
                res = self._run_bg_send(
                    mock_db, '12345@chatroom', 'TestGroup', rows,
                    mode=mode, prewarm_cache=True,
                    after_prewarm=lambda: state.update(missing=True),
                )
                self.assertFalse(res['ok'])
                self.assertEqual(res['status'], 'identity_mismatch')
                self.assertEqual(res['typed'], [])
                self.assertEqual(res['submitted'], [])
    def test_case3_named_group_colliding_with_unnamed_group_default_title_stops_send(self):
        """情况 3：目标群正式名「小林、小雨」在第 41 行，另一未命名群成员恰好生成相同标题，必须零输入零提交。"""
        for other_members in (('小林', '小雨'), ('小雨', '小林')):
            for mode in ('char', 'value'):
                with self.subTest(other_members=other_members, mode=mode):
                    db = _MemoryContactDB(
                        contacts=[{'username': 'wxid_friend_a', 'nick_name': 'FriendA'}],
                        groups=[
                            {
                                'username': '12345@chatroom',
                                'nick_name': '小林、小雨',
                                'members': [{'username': 'self-test', 'nick_name': '鲸鲸'}, {'username': 'wxid_friend_a', 'nick_name': 'FriendA'}],
                            },
                            {
                                'username': '67890@chatroom',
                                'nick_name': '',
                                'members': [
                                    {'username': 'self-test', 'nick_name': '鲸鲸'},
                                    {'username': 'wxid_m1', 'nick_name': other_members[0]},
                                    {'username': 'wxid_m2', 'nick_name': other_members[1]},
                                ],
                            },
                        ],
                    )
                    try:
                        rows = self._rows_with('FriendA', '小林、小雨')
                        res = self._run_bg_send(db, '12345@chatroom', '小林、小雨', rows, mode=mode)
                        self.assertFalse(res['ok'])
                        self.assertEqual(res['status'], 'identity_mismatch')
                        self.assertEqual(res['typed'], [])
                        self.assertEqual(res['submitted'], [])
                    finally:
                        db.close()

if __name__ == '__main__':
    unittest.main()
