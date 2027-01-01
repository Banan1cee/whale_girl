"""Group UI targets must come from the group's own contact, never a member."""
import ctypes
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
        env['db'].get_group_members.return_value = group['members']
        self.assertEqual(env['aliases_for'](group['username'], 'TestGroup'), ['TestGroup'])
        env['alias_cache'].clear()
        self.assertEqual(env['aliases_for'](group['username']), ['TestGroup'])

    def test_named_group_with_several_members_keeps_only_the_group_name(self):
        env = self.environment(group_name='项目讨论')
        group = self.group(members=('小林', '小雨', '小文'), name='项目讨论')
        env['db'].get_group_members.return_value = group['members']
        self.assertEqual(env['aliases_for'](group['username'], '项目讨论'), ['项目讨论'])

    def test_unnamed_group_still_falls_back_to_member_names(self):
        env = self.environment(group_name='12345@chatroom')
        two = self.group(members=('FriendA',))
        env['db'].get_group_members.return_value = two['members']
        self.assertEqual(env['aliases_for'](two['username']), ['FriendA'])
        env['alias_cache'].clear()
        many = self.group(members=('小林', '小雨'))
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


if __name__ == '__main__':
    unittest.main()
