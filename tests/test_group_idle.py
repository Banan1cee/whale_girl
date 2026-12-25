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

    def test_snapshot_uses_db_times_and_ignores_self_system_and_unknown_senders(self):
        r,g,row=self.fixture()
        r.db.get_messages.return_value=[dict(row,sender_username='self',create_time=1100,local_id=2), row,
            dict(row,sender_username='system',create_time=1099,local_type=10000),dict(row,sender_username='',create_time=1098)]
        snap=group_idle.snapshot(r,'a@chatroom',1200)
        self.assertEqual(snap['lastMessageAt'],1100000)
        self.assertEqual(snap['lastHumanAt'],1000000)
        self.assertEqual(snap['latestId'],'shard:2:1')
        r.me=''
        self.assertIsNone(group_idle.snapshot(r,'a@chatroom',1200))

    def test_new_message_during_generation_cancels_before_claim(self):
        r,g,row=self.fixture()
        r.db.get_messages.side_effect=[[row],[dict(row,local_id=2)]]
        group_idle.run_once(r,g)
        r.send_text.assert_not_called()
        self.assertEqual(g.LOCAL_HTTP.post.call_count,1)

    def test_new_message_after_claim_cancels_send(self):
        r,g,row=self.fixture()
        r.db.get_messages.side_effect=[[row],[row],[row],[dict(row,local_id=2)]]
        group_idle.run_once(r,g)
        self.assertEqual(g.LOCAL_HTTP.post.call_count,2)
        r.send_text.assert_not_called()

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

    def test_unconfirmed_send_is_attempted_once_and_not_receipted(self):
        r,g,row=self.fixture()
        attempt=types.SimpleNamespace(result=None,account_identity='fixture',effect_started=False)
        manager=Mock(__enter__=Mock(return_value=attempt),__exit__=Mock(return_value=False))
        with patch.object(group_idle,'logical_operation',return_value=manager), patch.object(group_idle,'bind_runtime_identity',return_value=True):
            group_idle.run_once(r,g)
        r.send_text.assert_called_once_with('test opener','test group','a@chatroom')
        self.assertEqual(g.LOCAL_HTTP.post.call_count,2)

    def test_disabling_during_generation_prevents_send(self):
        r,g,row=self.fixture()
        def request(*args,**kwargs):
            g.GROUP_IDLE_ENABLED=False
            return Mock(json=Mock(return_value={'due':True,'ticket':'t','target':{'wxid':'a@chatroom'},'text':'test'}))
        g.LOCAL_HTTP.post.side_effect=request
        group_idle.run_once(r,g)
        r.send_text.assert_not_called()

    def test_confirmed_send_retries_only_context_receipt(self):
        r,g,row=self.fixture()
        prepare=Mock(json=Mock(return_value={'due':True,'ticket':'t','target':{'wxid':'a@chatroom'},'text':'test'}))
        claim=Mock(json=Mock(return_value={'allowed':True}))
        g.LOCAL_HTTP.post.side_effect=[prepare,claim,RuntimeError('fixture receipt failure'),Mock(json=Mock(return_value={'ok':True}))]
        attempt=types.SimpleNamespace(result=None,account_identity='fixture',effect_started=False)
        manager=Mock(__enter__=Mock(return_value=attempt),__exit__=Mock(return_value=False))
        def send(*args):
            attempt.effect_started=True
            attempt.result=types.SimpleNamespace(status='confirmed')
            return True
        r.send_text.side_effect=send
        with patch.object(group_idle,'logical_operation',return_value=manager), patch.object(group_idle,'bind_runtime_identity',return_value=True):
            group_idle.run_once(r,g)
        r.send_text.assert_called_once()
        self.assertEqual(g.LOCAL_HTTP.post.call_count,4)
        receipt=g.LOCAL_HTTP.post.call_args.kwargs['json']
        self.assertEqual(receipt['id'],'group-idle:t')
        self.assertTrue(receipt['group'])

    def test_unreadable_state_is_reported_without_sending(self):
        r,g,row=self.fixture()
        g.LOCAL_HTTP.post.side_effect=[Mock(json=Mock(return_value={'due':False,'reason':'state_unavailable'}))]
        group_idle.run_once(r,g)
        g.log_throttled.assert_called_once()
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
