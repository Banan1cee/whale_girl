"""离线联系人校验。内存 SQLite 覆盖真实 SQL，拒绝把同名窗口当作目标。"""
import os
from pathlib import Path
import sqlite3
import sys
import types
import unittest
from unittest.mock import patch

BRIDGE = Path(__file__).resolve().parents[1] / 'bridge'
sys.path.insert(0, str(BRIDGE))
import sticker_transport  # noqa: E402

with patch.dict(sys.modules, {'engine': types.SimpleNamespace(os=os)}):
    from account_mixin import AccountMixin


class Contacts:
    def __init__(self, *others):
        self.rows = [('wxid_peer', 'fish_alias', 'Peer', 'Friend'), *others]

    def _contact_conn(self):
        conn = sqlite3.connect(':memory:')
        conn.row_factory = sqlite3.Row
        conn.execute('CREATE TABLE contact(username, alias, nick_name, remark)')
        conn.executemany('INSERT INTO contact VALUES(?, ?, ?, ?)', self.rows)
        return conn

    def search_contact(self, key):
        # 旧版由 search_contact 返回不含 alias 的搜索结果。
        return [dict(username=user, nick_name=nick, remark=remark)
                for user, alias, nick, remark in self.rows
                if any(key.lower() in name.lower() for name in (user, alias, nick, remark))]


class RecipientIdentityTests(unittest.TestCase):
    def account(self, contacts):
        account = AccountMixin()
        account.db = contacts
        account.alias_cache = {}
        account.display_name = lambda username: username
        return account

    def test_sticker_id_with_no_contact_cannot_resolve_to_another_persons_display_name(self):
        for missing in ('wxid_absent', '12345@chatroom'):
            with self.subTest(missing=missing):
                contacts = Contacts(('wxid_other', 'other_alias', missing, 'Different'))
                with self.assertRaises(ValueError):
                    sticker_transport.resolve_target(contacts, 'Requested', missing)

    def test_sticker_alias_collision_after_input_title_normalization(self):
        for title in ('Peer语音输入', 'Peer长按鼠标语音输入文字', ' Peer ', 'Peer按住鼠标语音输入'):
            with self.subTest(title=title):
                contacts = Contacts(('wxid_other', 'other_alias', title, ''))
                canonical, aliases = sticker_transport.resolve_target(contacts, 'Friend', 'wxid_peer')
                self.assertEqual(canonical, 'wxid_peer')
                self.assertNotIn('Peer', aliases)
                self.assertIn('Friend', aliases)

    def test_text_id_with_no_contact_cannot_resolve_to_another_persons_nickname(self):
        contacts = Contacts(('wxid_other', 'other_alias', 'wxid_absent', 'Different'))
        account = self.account(contacts)
        self.assertEqual(account.ui_chat_name('wxid_absent', 'wxid_absent'), '')

    def test_text_unique_remark_does_not_authorize_another_users_nickname(self):
        contacts = Contacts(('wxid_other', 'other_alias', 'Peer', ''))
        account = self.account(contacts)
        keys = account.aliases_for('wxid_peer', 'Friend')
        self.assertIn('Friend', keys)
        self.assertNotIn('Peer', keys)

    def test_longer_title_does_not_block_a_unique_recipient(self):
        contacts = Contacts(*[('wxid_other_%d' % i, '', 'Peer %d' % i, '') for i in range(60)])
        _, aliases = sticker_transport.resolve_target(contacts, 'Peer', 'wxid_peer')
        self.assertIn('Peer', aliases)
