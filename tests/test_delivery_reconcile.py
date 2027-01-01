# -*- coding: utf-8 -*-
"""Issue #331 桥接侧回归：inbox 单号/原因续列、对账补答与 delivery-ack 回写。"""
import hashlib
import json
import os
import sqlite3
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from inbox import Inbox, RETRY_DELAYS  # noqa: E402
from bridge_ast import load_function  # noqa: E402


def message(n=1, **kwargs):
    return dict(username='fixture-peer', shard='fixture-shard', local_id=n, sort_seq=n,
                content='fixture', create_time=1000, **kwargs)


def response(status=200, body=None):
    return types.SimpleNamespace(status_code=status, json=lambda: body or {})


class InboxReceiptTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.box = Inbox(self.tmp.name, 'fixture-account')
        self.addCleanup(self.box.db.close)

    def reopen(self):
        box = Inbox(self.tmp.name, 'fixture-account')
        self.addCleanup(box.db.close)
        return box

    def test_pending_carries_msg_id_and_empty_note(self):
        self.box.accept(message())
        msg = self.box.pending()[0]
        self.assertEqual(msg['msg_id'], 'fixture-peer:fixture-shard:1')
        self.assertEqual(msg['note'], '')

    def test_long_ids_with_a_shared_prefix_do_not_collide(self):
        for n in (1, 2):
            self.box.accept(message(n, msg_id='long' * 70 + str(n)))
        first, second = self.box.pending()
        self.assertNotEqual(first['msg_id'], second['msg_id'])
        self.assertLessEqual(len(first['msg_id']), 200)

    def test_uncertain_keeps_body_and_lists_msg_id_note_for_reconcile(self):
        key = self.box.accept(message())
        self.box.transition([key], 'processing')
        self.box.transition([key], 'sending')
        self.box.transition([key], 'uncertain', 'text_unconfirmed')
        self.assertEqual(self.box.snapshot(), {'uncertain': 1})
        self.assertEqual(self.box.pending(), [])
        row = self.box.uncertain()[0]
        self.assertEqual((row['id'], row['msg_id'], row['note']),
                         (key, 'fixture-peer:fixture-shard:1', 'text_unconfirmed'))
        self.assertNotIn('body', row)
        self.assertIsNotNone(self.box.db.execute('SELECT body FROM inbox WHERE id=?', (key,)).fetchone()[0])
        # 重启后 uncertain 仍保留正文与原因，不会被再次自动发送。
        again = self.reopen()
        self.assertEqual(again.pending(), [])
        self.assertEqual(again.uncertain()[0]['note'], 'text_unconfirmed')
        self.assertIsNotNone(again.db.execute('SELECT body FROM inbox WHERE id=?', (key,)).fetchone()[0])

    def test_requeue_for_replay_only_moves_uncertain_rows_and_is_bounded(self):
        key = self.box.accept(message())
        self.box.transition([key], 'sending')
        self.assertEqual(self.box.requeue_for_replay([key]), [], '非 uncertain 不能重投')
        self.box.annotate([key], delivery_id='db' * 16)
        self.box.transition([key], 'uncertain', 'text_not_sent')
        self.assertEqual(self.box.requeue_for_replay([key]), [key])
        replayed = self.box.pending()[0]
        self.assertEqual(replayed['msg_id'], 'fixture-peer:fixture-shard:1')
        self.assertEqual(replayed['note'], 'replay_confirmed_failure')
        self.assertEqual(replayed['content'], 'fixture', '重投正文必须仍然存在')
        # 每次再失败都重新进入 uncertain；达到重试上限后过期并清除正文。
        for _ in range(len(RETRY_DELAYS) + 2):
            if self.box.db.execute('SELECT state FROM inbox WHERE id=?', (key,)).fetchone()[0] == 'expired':
                break
            self.box.transition([key], 'sending')
            self.box.transition([key], 'uncertain', 'text_not_sent')
            with patch('inbox.time.time', return_value=10**10):
                self.box.requeue_for_replay([key])
        row = self.box.db.execute('SELECT state,body FROM inbox WHERE id=?', (key,)).fetchone()
        self.assertEqual(row[0], 'expired')
        self.assertIsNone(row[1])

    def test_done_and_prune_clear_retained_uncertain_body(self):
        key = self.box.accept(message(1))
        self.box.transition([key], 'sending')
        self.box.transition([key], 'uncertain', 'text_unconfirmed')
        self.box.transition([key], 'done')
        self.assertIsNone(self.box.db.execute('SELECT body FROM inbox WHERE id=?', (key,)).fetchone()[0])
        key2 = self.box.accept(message(2))
        self.box.transition([key2], 'sending')
        self.box.transition([key2], 'uncertain', 'text_unconfirmed')
        with patch('inbox.time.time', return_value=10**10):
            self.box.prune(retention=1)
        self.assertIsNone(self.box.db.execute('SELECT body FROM inbox WHERE id=?', (key2,)).fetchone())

    def test_old_database_is_migrated_and_keeps_computed_msg_id(self):
        name = hashlib.sha256(b'legacy-account').hexdigest()[:24] + '.sqlite'
        path = os.path.join(self.tmp.name, name)
        db = sqlite3.connect(path)
        db.execute('CREATE TABLE inbox (id TEXT PRIMARY KEY, body TEXT, state TEXT, at REAL)')
        db.execute('INSERT INTO inbox VALUES (?,?,?,?)',
                   ('legacy-key', json.dumps(message(9)), 'pending', 1.0))
        db.commit()
        db.close()
        box = Inbox(self.tmp.name, 'legacy-account')
        self.addCleanup(box.db.close)
        msg = box.pending()[0]
        self.assertEqual(msg['msg_id'], 'fixture-peer:fixture-shard:9')
        self.assertEqual(msg['note'], '')


class ReconcileTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.box = Inbox(self.tmp.name, 'fixture-account')
        self.addCleanup(self.box.db.close)
        self.env = {'inbox': self.box, 'bot_url': 'http://127.0.0.1:8787/webhook/wechat?ignored=1',
                    'token': 'fixture-token', 'log': lambda *a, **k: None,
                    'log_throttled': lambda *a, **k: None}
        self.reconcile = load_function('reconcile_uncertain', self.env)

    def uncertain(self, n, note='text_not_sent'):
        key = self.box.accept(message(n))
        self.box.transition([key], 'sending')
        self.box.annotate([key], delivery_id='%032x' % n)
        self.box.transition([key], 'uncertain', note)
        return key

    def test_only_confirmed_failed_is_requeued_done_is_closed_others_stay(self):
        done = self.uncertain(1)
        failed = self.uncertain(2)
        unknown = self.uncertain(3)
        requests = []
        statuses = iter(['done', 'failed', 'uncertain'])

        def get(url, **kwargs):
            requests.append((url, kwargs))
            return response(200, {'ok': True, 'known': True, 'status': next(statuses),
                                  'msgId': 'fixture-peer:fixture-shard:%d' % len(requests)})

        self.env['LOCAL_HTTP'] = types.SimpleNamespace(get=Mock(side_effect=get), post=Mock())
        summary = self.reconcile()
        self.assertEqual(summary, {'checked': 3, 'done': 1, 'failed': 1, 'kept': 1})
        self.assertEqual(requests[0][0],
                         'http://127.0.0.1:8787/api/bridge/message-status?msgId=fixture-peer%3Afixture-shard%3A1')
        self.assertEqual(requests[0][1], {'headers': {'x-whale-bridge': '1', 'x-bot-token': 'fixture-token',
                                                     'x-whale-delivery': '%032x' % 1},
                                          'timeout': 3, 'allow_redirects': False})
        self.assertEqual(self.box.db.execute('SELECT state,body FROM inbox WHERE id=?', (done,)).fetchone(), ('done', None))
        state, body = self.box.db.execute('SELECT state,body FROM inbox WHERE id=?', (failed,)).fetchone()
        self.assertEqual(state, 'pending')
        self.assertIsNotNone(body)
        self.assertEqual(self.box.pending()[0]['note'], 'replay_confirmed_failure')
        self.assertEqual(self.box.db.execute('SELECT state FROM inbox WHERE id=?', (unknown,)).fetchone()[0], 'uncertain')
        self.env['LOCAL_HTTP'].post.assert_not_called()

    def test_unknown_or_failed_query_never_replays(self):
        key = self.uncertain(1)
        for result in (types.SimpleNamespace(status_code=503), response(200, {'ok': True, 'status': 'pending'}),
                       response(200, {'ok': True, 'status': 'unknown'})):
            self.env['LOCAL_HTTP'] = types.SimpleNamespace(get=Mock(return_value=result), post=Mock())
            summary = self.reconcile()
            self.assertEqual(summary['failed'], 0)
            self.assertEqual(self.box.db.execute('SELECT state FROM inbox WHERE id=?', (key,)).fetchone()[0], 'uncertain')
        self.env['LOCAL_HTTP'] = types.SimpleNamespace(get=Mock(side_effect=TimeoutError('private')), post=Mock())
        self.assertEqual(self.reconcile()['checked'], 1)
        self.assertEqual(self.box.db.execute('SELECT state FROM inbox WHERE id=?', (key,)).fetchone()[0], 'uncertain')

    def test_reconcile_requires_known_matching_response_and_zero_submission(self):
        for n, (reason, delta) in enumerate([
                ('text_not_sent', {'ok': False}), ('text_not_sent', {'known': False}),
                ('text_not_sent', {'msgId': 'unrelated'}), ('text_not_sent', {'msgId': '', 'status': 'done'}),
                ('text_partially_sent', {}), ('text_unconfirmed', {}), ('voice_unconfirmed', {}),
                ('sticker_unconfirmed', {}), ('webhook_outcome_unknown', {})], 1):
            with self.subTest(n=n):
                key = self.uncertain(n, reason)
                result = {'ok': True, 'known': True, 'msgId': 'fixture-peer:fixture-shard:%d' % n,
                          'status': 'failed', **delta}
                self.env['LOCAL_HTTP'] = types.SimpleNamespace(get=Mock(return_value=response(200, result)))
                self.reconcile()
                self.assertEqual(self.box.db.execute('SELECT state FROM inbox WHERE id=?', (key,)).fetchone()[0], 'uncertain')
                self.assertNotIn(key, self.box.active)
                self.box.transition([key], 'done')

    def test_timeout_on_first_query_rotates_without_resending_or_blocking_next(self):
        self.uncertain(1)
        second = self.uncertain(2)
        get = Mock(side_effect=[TimeoutError('private'), response(200, {
            'ok': True, 'known': True, 'msgId': 'fixture-peer:fixture-shard:2', 'status': 'done'})])
        self.env['LOCAL_HTTP'] = types.SimpleNamespace(get=get)
        self.assertEqual(self.reconcile()['checked'], 1)
        self.assertEqual(self.reconcile()['done'], 1)
        self.assertTrue(get.call_args.args[0].endswith('%3A2'))
        self.assertEqual(self.box.db.execute('SELECT state FROM inbox WHERE id=?', (second,)).fetchone()[0], 'done')
        self.assertEqual(self.box.snapshot(), {'done': 1, 'uncertain': 1})

    def test_first_fifty_unresolved_do_not_block_fifty_first_terminal(self):
        keys = [self.uncertain(n) for n in range(1, 52)]
        queried = []

        def get(url, **kwargs):
            queried.append(url)
            # 前 50 条一直未决，第 51 条已有终态 failed。
            status = 'failed' if url.endswith('%3A51') else 'uncertain'
            from urllib.parse import unquote
            return response(200, {'ok': True, 'known': True, 'msgId': unquote(url.split('msgId=')[1]), 'status': status})

        self.env['LOCAL_HTTP'] = types.SimpleNamespace(get=Mock(side_effect=get), post=Mock())
        first = self.reconcile()
        self.assertEqual(first, {'checked': 50, 'done': 0, 'failed': 0, 'kept': 50})
        self.assertFalse(any(url.endswith('%3A51') for url in queried))
        # 第二轮游标轮转到第 51 条：前 50 条未变化也能处理它。
        second = self.reconcile()
        self.assertEqual(second, {'checked': 1, 'done': 0, 'failed': 1, 'kept': 0})
        self.assertTrue(queried[-1].endswith('%3A51'))
        self.assertEqual(self.box.db.execute(
            'SELECT state FROM inbox WHERE id=?', (keys[50],)).fetchone()[0], 'pending')
        self.assertEqual(self.box.pending()[0]['note'], 'replay_confirmed_failure')
        self.assertEqual(self.box.snapshot(), {'pending': 1, 'uncertain': 50})
        # 到尾后回绕，仍未决的前 50 条会被重新核对而不是被游标跳过。
        third = self.reconcile()
        self.assertEqual(third, {'checked': 50, 'done': 0, 'failed': 0, 'kept': 50})

    def test_merged_request_stays_together_across_status_page_boundary(self):
        keys = [self.uncertain(n) for n in (1, 2)]
        merged = 'fixture-peer:fixture-shard:1|2'
        self.box.annotate(keys, msg_id=merged, delivery_id='af' * 16)
        get = Mock(return_value=response(200, {'ok': True, 'known': True, 'msgId': merged, 'status': 'failed'}))
        self.env['LOCAL_HTTP'] = types.SimpleNamespace(get=get)
        self.assertEqual(self.reconcile(limit=1)['failed'], 2)
        self.assertEqual(self.box.snapshot(), {'pending': 2})
        self.assertEqual([m['msg_id'] for m in self.box.pending()], [merged, merged])
        get.assert_called_once()

    def test_non_loopback_kernel_url_is_refused(self):
        self.uncertain(1)
        self.env['bot_url'] = 'https://example.org/webhook/wechat'
        get = Mock()
        self.env['LOCAL_HTTP'] = types.SimpleNamespace(get=get, post=Mock())
        self.assertEqual(self.reconcile()['checked'], 0)
        get.assert_not_called()


class DeliveryAckTests(unittest.TestCase):
    def setUp(self):
        self.logs = []
        self.env = {'bot_url': 'http://127.0.0.1:8787/webhook/wechat?ignored=1', 'token': 'fixture-token',
                    'log': lambda *a: self.logs.append(a), 'log_throttled': lambda *a, **k: self.logs.append(a)}
        self.ack = load_function('_report_delivery_ack', self.env)

    def test_done_ack_posts_fixed_fields_to_loopback_only(self):
        post = Mock(return_value=response(200, {'ok': True}))
        self.env['LOCAL_HTTP'] = types.SimpleNamespace(post=post, get=Mock())
        headers = {'x-whale-bridge': '1', 'x-bot-token': 'fixture-token'}
        self.assertTrue(self.ack('ab' * 16, 'fixture-peer:fixture-shard:1', 'done', 'sent', headers))
        post.assert_called_once_with('http://127.0.0.1:8787/api/bridge/delivery-ack',
                                     json={'deliveryId': 'ab' * 16, 'msgId': 'fixture-peer:fixture-shard:1',
                                           'status': 'done', 'note': 'sent'},
                                     headers=headers, timeout=3, allow_redirects=False)

    def test_invalid_or_nonlocal_ack_is_not_sent(self):
        post = Mock(return_value=response(200, {}))
        self.env['LOCAL_HTTP'] = types.SimpleNamespace(post=post, get=Mock())
        self.assertFalse(self.ack('not-an-id', 'm', 'done'))
        self.assertFalse(self.ack('ab' * 16, 'm', 'pending'))
        self.assertFalse(self.ack('ab' * 16, '', 'done'))
        self.env['bot_url'] = 'https://example.org/webhook/wechat'
        self.assertFalse(self.ack('ab' * 16, 'm', 'done'))
        post.assert_not_called()
        self.env['bot_url'] = 'http://localhost/webhook/wechat'
        self.env['LOCAL_HTTP'] = types.SimpleNamespace(post=Mock(return_value=response(503)), get=Mock())
        self.assertFalse(self.ack('ab' * 16, 'm', 'done'))
        self.assertIn('ack_unavailable', str(self.logs))


class ReceiverFlowTests(unittest.TestCase):
    def setUp(self):
        from test_user_flows import BridgeUserFlows
        self.env, _, _, _, self.logs = BridgeUserFlows().env()
        import guards
        from inbox import Inbox
        from msg_pipeline import split_runs, mergeable
        tmp = self.enterContext(tempfile.TemporaryDirectory())
        self.box = Inbox(tmp, 'fixture')
        self.addCleanup(self.box.db.close)
        self.enterContext(patch.dict(guards._recent_dup, {}, clear=True))
        self.env.update(inbox=self.box, duplicate_guard=guards.duplicate_guard, split_runs=split_runs,
                        mergeable=mergeable, batches=types.SimpleNamespace(take=lambda _: self.box.pending()))
        self.env['_report_delivery_ack'] = load_function('_report_delivery_ack', self.env)
        self.env['on_message_inner'] = load_function('on_message_inner', self.env)
        self.env['merge_text_batch'] = load_function('merge_text_batch', self.env)
        self.flush = load_function('flush_chat', self.env)

    def message(self, **kw):
        return dict(username='peer', sender_username='friend', type='文本', content='问题',
                    create_time=200., local_id=1, **kw)

    def test_successful_reply_acks_done_with_msg_id(self):
        import send_attempt
        from test_user_flows import Response
        delivery = 'ab' * 16
        def confirmed(*_):
            with send_attempt.logical_operation() as operation:
                operation.record('confirmed', 'db_confirmed')
            return True
        self.env['send_text'] = confirmed
        self.env['LOCAL_HTTP'].post = Mock(side_effect=[
            Response({'ok': True, 'action': 'reply', 'reply': '回答', 'bubbles': ['回答'], 'deliveryId': delivery}),
            Response({'ok': True})])
        self.box.accept(self.message())
        self.flush('peer', None)
        self.assertEqual(self.box.snapshot(), {'done': 1})
        post = self.env['LOCAL_HTTP'].post
        self.assertEqual(post.call_args_list[0].kwargs['json']['msg_id'], 'peer::1')
        self.assertEqual(post.call_args_list[1].args[0], 'http://localhost/api/bridge/delivery-ack')
        self.assertEqual(post.call_args_list[1].kwargs['json'],
                         {'deliveryId': delivery, 'msgId': 'peer::1', 'status': 'done', 'note': 'sent'})
        self.assertEqual(post.call_args_list[1].kwargs['headers'],
                         {'x-whale-bridge': '1', 'x-bot-token': 'test'})

    def test_submitted_is_not_confirmed_or_safe_to_replay(self):
        import send_attempt
        from test_user_flows import Response
        def submitted(*_):
            with send_attempt.logical_operation() as operation:
                operation.record('submitted', 'button_clicked')
            return True
        self.env['send_text'] = submitted
        self.env['LOCAL_HTTP'].post = Mock(side_effect=[
            Response({'ok': True, 'action': 'reply', 'reply': '回答', 'deliveryId': 'ab' * 16}),
            Response({'ok': True})])
        self.box.accept(self.message())
        self.flush('peer', None)
        self.assertEqual(self.env['LOCAL_HTTP'].post.call_args.kwargs['json']['status'], 'uncertain')
        self.assertEqual(self.box.snapshot(), {'uncertain': 1})
        self.assertEqual(len(self.box.active), 0)

    def test_lost_ack_after_confirmed_send_retries_only_receipt_after_restart(self):
        import send_attempt
        from test_user_flows import Response
        def confirmed(*_):
            with send_attempt.logical_operation() as operation:
                operation.record('confirmed', 'db_confirmed')
            return True
        self.env['send_text'] = Mock(side_effect=confirmed)
        delivery = 'da' * 16
        self.env['LOCAL_HTTP'].post = Mock(side_effect=[
            Response({'ok': True, 'action': 'reply', 'reply': '回答', 'deliveryId': delivery}),
            TimeoutError('private-response')])
        self.box.accept(self.message())
        self.flush('peer', None)
        self.assertEqual(self.box.snapshot(), {'uncertain': 1})
        self.assertIsNone(self.box.db.execute('SELECT body FROM inbox').fetchone()[0])
        directory = os.path.dirname(self.box.db.execute('PRAGMA database_list').fetchone()[2])
        reopened = Inbox(directory, 'fixture')
        self.addCleanup(reopened.db.close)
        self.env['inbox'] = reopened
        self.assertEqual(reopened.pending(), [])
        post = self.env['LOCAL_HTTP'].post = Mock(return_value=Response({
            'ok': True, 'status': 'done', 'msgId': 'peer::1'}))
        reconcile = load_function('reconcile_uncertain', self.env)
        self.assertEqual(reconcile()['done'], 1)
        self.assertEqual(reconcile()['checked'], 0)
        self.assertEqual(post.call_count, 1)
        self.assertTrue(post.call_args.args[0].endswith('/delivery-ack'))
        self.assertEqual(post.call_args.kwargs['json']['deliveryId'], delivery)
        self.env['send_text'].assert_called_once()
        self.assertNotIn('private-response', str(self.logs))
        self.assertEqual(reopened.snapshot(), {'done': 1})

    def test_only_sticker_acknowledges_confirmation_but_does_not_own_image_retries(self):
        from test_user_flows import Response
        for n, status in enumerate(['confirmed', 'unconfirmed', 'failed'], 1):
            with self.subTest(status=status):
                self.env['claim_and_send_sticker'] = Mock(return_value={'status': status})
                self.env['LOCAL_HTTP'].post = Mock(side_effect=[
                    Response({'ok': True, 'action': 'reply', 'reply': '表情', 'stickerOnly': True,
                              'sticker': {'id': 'fixture'}, 'deliveryId': 'ab' * 16}), Response({'ok': True})])
                self.box.accept(dict(self.message(), local_id=n, content='图片%d' % n))
                self.flush('peer', None)
                self.assertEqual(self.env['LOCAL_HTTP'].post.call_count, 2)
                ack = self.env['LOCAL_HTTP'].post.call_args.kwargs['json']
                self.assertEqual(ack['status'], 'done' if status == 'confirmed' else 'uncertain')

    def test_zero_submission_retry_keeps_attempt_id_and_never_merges_with_fresh_messages(self):
        import send_attempt
        from test_user_flows import Response
        delivery = 'de' * 16
        def failed(*_):
            with send_attempt.logical_operation() as operation:
                operation.record('not_sent', 'driver_unavailable')
            return False
        self.env['send_text'] = failed
        self.env['_report_delivery'] = load_function('_report_delivery', self.env)
        self.env['LOCAL_HTTP'].post = Mock(side_effect=[
            Response({'ok': True, 'action': 'reply', 'reply': '回答', 'deliveryId': delivery}), Response({'ok': True})])
        self.box.accept(self.message())
        self.flush('peer', None)
        directory = os.path.dirname(self.box.db.execute('PRAGMA database_list').fetchone()[2])
        reopened = Inbox(directory, 'fixture')
        self.addCleanup(reopened.db.close)
        self.env.update(inbox=reopened, batches=types.SimpleNamespace(take=lambda _: reopened.pending()))
        self.env['LOCAL_HTTP'].get = Mock(return_value=response(200, {
            'ok': True, 'known': True, 'status': 'failed', 'msgId': 'peer::1'}))
        self.assertEqual(load_function('reconcile_uncertain', self.env)()['failed'], 1)
        reopened.accept(dict(self.message(), local_id=2, content='新问题'))
        post = self.env['LOCAL_HTTP'].post = Mock(return_value=Response({'ok': True, 'action': 'ignore'}))
        self.flush('peer', None)
        self.assertEqual(post.call_count, 2)
        old, fresh = [c.kwargs['json'] for c in post.call_args_list]
        self.assertEqual((old['msg_id'], old['note'], old['replayDeliveryId']),
                         ('peer::1', 'replay_confirmed_failure', delivery))
        self.assertEqual(fresh['msg_id'], 'peer::2')
        self.assertNotIn('note', fresh)
        self.assertNotIn('replayDeliveryId', fresh)
        self.assertEqual(reopened.snapshot(), {'done': 2})

    def test_unconfirmed_reply_keeps_inbox_uncertain_with_reason(self):
        import send_attempt
        from test_user_flows import Response
        delivery = 'cd' * 16
        def send(*args):
            with send_attempt.logical_operation() as operation:
                operation.record('uncertain', 'uia_composer_unverified_after_submit')
            return True
        self.env['send_text'] = Mock(side_effect=send)
        self.env['_report_delivery'] = Mock(return_value=None)
        self.env['LOCAL_HTTP'].post = Mock(side_effect=[
            Response({'ok': True, 'action': 'reply', 'reply': '回答', 'bubbles': ['回答'], 'deliveryId': delivery}),
            Response({'ok': True})])
        self.box.accept(self.message())
        self.flush('peer', None)
        self.assertEqual(self.box.snapshot(), {'uncertain': 1})
        self.assertEqual(self.box.uncertain()[0]['note'], 'text_unconfirmed')
        self.env['_report_delivery'].assert_called_once_with(delivery,
            {'x-whale-bridge': '1', 'x-bot-token': 'test'}, 'text_unconfirmed')
        # 只有 webhook 调用一次；uncertain 不会被自动重发。
        self.assertEqual(self.env['LOCAL_HTTP'].post.call_count, 1)

    def test_partial_send_is_never_replayed_whole_after_restart_reconcile(self):
        # 组合回归：首段已发 → 次段明确未发 → 重启对账。
        # 不能按整条 failed 入账，否则补答会重复首段并追加附件。
        import send_attempt
        from test_user_flows import Response
        delivery = 'ef' * 16
        sent = []
        outcomes = iter([('confirmed', 'submitted', True), ('not_sent', 'driver_unavailable', False)])

        def send(text, *args):
            status, reason, ok = next(outcomes)
            with send_attempt.logical_operation() as operation:
                operation.record(status, reason)
            if ok:
                sent.append(text)
            return ok

        self.env['send_text'] = Mock(side_effect=send)
        self.env['cancel_reply_sticker'] = Mock(return_value=True)
        self.env['_report_delivery'] = load_function('_report_delivery', self.env)
        self.env['LOCAL_HTTP'].post = Mock(side_effect=[
            Response({'ok': True, 'action': 'reply', 'reply': '第一段第二段',
                      'bubbles': ['第一段', '第二段'], 'deliveryId': delivery,
                      'sticker': {'id': 'fixture'}}),
            Response({'ok': True})])
        self.box.accept(self.message())
        self.flush('peer', None)
        self.assertEqual(sent, ['第一段'], '首段只应提交一次')
        self.assertEqual(self.box.snapshot(), {'uncertain': 1})
        self.assertEqual(self.box.uncertain()[0]['note'], 'text_partially_sent')
        fail_post = self.env['LOCAL_HTTP'].post.call_args_list[1]
        self.assertEqual(fail_post.args[0], 'http://localhost/api/bridge/delivery-fail')
        self.assertEqual(fail_post.kwargs['json'],
                         {'deliveryId': delivery, 'reason': 'text_partially_sent'},
                         '部分已发不能报 text_not_sent，否则内核会记 failed 并整条补答')
        self.env['cancel_reply_sticker'].assert_called_once()
        # 重启后对账：内核对 text_partially_sent 记 uncertain（见 Node 回归），
        # 因此不重投、首段不重复、附件不追加。
        directory = os.path.dirname(self.box.db.execute('PRAGMA database_list').fetchone()[2])
        reopened = Inbox(directory, 'fixture')
        self.addCleanup(reopened.db.close)
        self.assertEqual(reopened.pending(), [])
        env = {'inbox': reopened, 'bot_url': 'http://127.0.0.1:8787/webhook/wechat',
               'token': 'fixture-token', 'log': lambda *a, **k: None,
               'log_throttled': lambda *a, **k: None,
               'LOCAL_HTTP': types.SimpleNamespace(
                   get=Mock(return_value=response(200, {'ok': True, 'status': 'uncertain'})),
                   post=Mock())}
        summary = load_function('reconcile_uncertain', env)()
        self.assertEqual(summary, {'checked': 1, 'done': 0, 'failed': 0, 'kept': 1})
        self.assertEqual(reopened.snapshot(), {'uncertain': 1})
        self.assertEqual(reopened.pending(), [])
        self.assertEqual(sent, ['第一段'])
        self.assertEqual(self.env['send_text'].call_count, 2, '对账后不能再发送任何一段')


if __name__ == '__main__':
    unittest.main()
