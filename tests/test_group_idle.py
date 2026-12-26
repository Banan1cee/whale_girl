"""Synthetic group-idle observations and dispatch races; no real WeChat sends."""
from pathlib import Path
import sys
import types
import unittest
from unittest.mock import Mock, patch
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
import group_idle
from runtime_config import runtime_snapshot


class GroupIdleTests(unittest.TestCase):
    def fixture(self):
        row = dict(sender_username='peer', create_time=1000, shard='shard', local_id=1, sort_seq=1, local_type=1)
        runtime = types.SimpleNamespace(db=Mock(get_messages=Mock(return_value=[row])), me='self',
            foreground_is_fullscreen=Mock(return_value=False), bot_url='http://localhost/webhook', token='fixture',
            display_name=Mock(return_value='test group'), ui_chat_name=Mock(return_value='test group'), send_text=Mock(return_value=False))
        prepare=Mock(json=Mock(return_value={'due': True, 'ticket':'ticket', 'target':{'wxid':'a@chatroom'},'text':'test opener'}))
        claim=Mock(json=Mock(return_value={'allowed':True}))
        G=types.SimpleNamespace(GROUP_IDLE_ENABLED=True, GROUP_IDLE_GROUPS=('a@chatroom',), LOCAL_HTTP=Mock(),log=Mock(),log_warn=Mock(),log_throttled=Mock())
        G.LOCAL_HTTP.post.side_effect=[prepare,claim]
        return runtime,G,row


    def test_disabled_or_fullscreen_does_not_query(self):
        for disabled in (True,False):
            r,g,row=self.fixture()
            if disabled: g.GROUP_IDLE_ENABLED=False
            else: r.foreground_is_fullscreen.return_value=True
            group_idle.run_once(r,g)
            r.db.get_messages.assert_not_called()
            g.LOCAL_HTTP.post.assert_not_called()

    def test_claim_denial_never_sends(self):
        r,g,row=self.fixture()
        g.LOCAL_HTTP.post.side_effect=[Mock(json=Mock(return_value={'due':True,'ticket':'t','target':{'wxid':'a@chatroom'},'text':'test'})),Mock(json=Mock(return_value={'allowed':False}))]
        group_idle.run_once(r,g)
        r.send_text.assert_not_called()


    def test_disabling_during_generation_prevents_send(self):
        r,g,row=self.fixture()
        def request(*args,**kwargs):
            g.GROUP_IDLE_ENABLED=False
            return Mock(json=Mock(return_value={'due':True,'ticket':'t','target':{'wxid':'a@chatroom'},'text':'test'}))
        g.LOCAL_HTTP.post.side_effect=request
        group_idle.run_once(r,g)
        r.send_text.assert_not_called()


    def test_runtime_settings_support_multiple_groups_and_hot_values(self):
        cfg={'groupIdle':{'enabled':'true','groups':['a@chatroom','friend','b@chatroom']}}
        a=runtime_snapshot(cfg)['values']
        self.assertTrue(a['GROUP_IDLE_ENABLED'])
        self.assertEqual(a['GROUP_IDLE_GROUPS'],('a@chatroom','b@chatroom'))
        cfg['groupIdle']['enabled']=False
        self.assertFalse(runtime_snapshot(cfg)['values']['GROUP_IDLE_ENABLED'])


if __name__ == '__main__':
    unittest.main()
