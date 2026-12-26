"""Synthetic crash/storage/clock regressions: no live account or outgoing sends."""
import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import threading
import types
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from inbox import Inbox, InboxWriteError, durable_listener
from listener_db import ListenerDB
from media_status import diagnostic
from message_content import summarize
from contacts_sync import payload
from bridge_ast import load_function


def message(n=1, **kwargs):
    return dict(username='fixture-peer', shard='fixture-shard', local_id=n, sort_seq=n,
                content='fixture', create_time=1000, **kwargs)


class InboxTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.box = Inbox(self.tmp.name, 'fixture-account')
        self.addCleanup(self.box.db.close)

    def reopen(self):
        box = Inbox(self.tmp.name, 'fixture-account')
        self.addCleanup(box.db.close)
        return box

    def test_pending_survives_restart_and_is_deduplicated(self):
        self.box.accept(message())
        self.box.accept(message())
        self.assertEqual(len(self.reopen().pending()), 1)

    def test_processing_is_replayed_but_sending_is_held(self):
        a, b = self.box.accept(message(1)), self.box.accept(message(2))
        self.box.transition([a], 'processing')
        self.box.transition([b], 'sending')
        other = self.reopen()
        self.assertEqual([m['local_id'] for m in other.pending()], [1])
        self.assertEqual(other.snapshot()['uncertain'], 1)
        self.assertIsNone(other.db.execute('SELECT body FROM inbox WHERE id=?', (b,)).fetchone()[0])

    def test_account_isolation_and_same_local_id_different_shard(self):
        self.box.accept(message())
        msg = message(); msg['shard'] = 'other-shard'
        self.box.accept(msg)
        other = Inbox(self.tmp.name, 'other-account')
        self.addCleanup(other.db.close)
        self.assertEqual(other.pending(), [])
        self.assertEqual(len(self.box.pending()), 2)

    def test_done_deduplicates_and_erases_body(self):
        key = self.box.accept(message())
        self.box.transition([key], 'done')
        self.box.accept(message())
        self.assertEqual(self.box.pending(), [])
        self.assertIsNone(self.box.db.execute('SELECT body FROM inbox').fetchone()[0])

    def test_claim_release_and_retry(self):
        self.box.accept(message())
        first = self.box.pending()
        self.assertEqual(self.box.pending(), [])
        self.box.release(first[0]['_inbox_ids'])
        self.assertEqual(len(self.box.pending()), 1)

    def test_returning_pending_releases_only_the_requested_claim(self):
        first, second = self.box.accept(message(1)), self.box.accept(message(2))
        self.assertEqual(len(self.box.pending()), 2)
        self.box.transition([first], 'pending')
        self.assertEqual([m['_inbox_ids'] for m in self.box.pending()], [[first]])
        self.assertIn(second, self.box.active)
        self.assertEqual(self.box.pending(), [])

    def test_pending_cannot_revive_a_possibly_submitted_or_completed_message(self):
        for n, state in enumerate(('sending', 'uncertain', 'done', 'expired')):
            with self.subTest(state=state):
                key = self.box.accept(message(100 + n))
                self.box.pending()
                self.box.transition([key], state)
                self.box.transition([key], 'pending')
                self.assertEqual(self.box.db.execute(
                    'SELECT state FROM inbox WHERE id=?', (key,)).fetchone()[0], state)
                self.assertEqual(self.box.pending(), [])

    def test_pending_rollback_does_not_release_a_partially_written_batch(self):
        keys = [self.box.accept(message(n)) for n in (1, 2)]
        self.box.pending()
        self.box.transition(keys, 'processing')
        self.box.db.execute("""CREATE TRIGGER stop_second BEFORE UPDATE ON inbox
                            WHEN NEW.rowid=2 BEGIN SELECT RAISE(ABORT, 'fixture'); END""")
        with self.assertRaises(sqlite3.IntegrityError):
            self.box.transition(keys, 'pending')
        self.assertEqual(self.box.active, set(keys))
        self.assertEqual(self.box.snapshot(), {'processing': 2})
        self.assertEqual(self.box.db.execute('SELECT count(*) FROM inbox_retry').fetchone()[0], 0)

    def test_retry_survives_reopen_and_does_not_starve_new_messages(self):
        with patch('inbox.time.time', return_value=1000) as now:
            key = self.box.accept(message())
            self.box.pending()
            self.box.transition([key], 'sending')
            self.box.transition([key], 'retry')
            box = self.reopen()
            box.accept(message(2))
            self.assertEqual([m['local_id'] for m in box.pending(limit=1)], [2])
            now.return_value += 1
            retry = box.pending()
            self.assertEqual([m['local_id'] for m in retry], [1])
            self.assertEqual(retry[0]['_inbox_retries'], 1)
            self.assertEqual(box.pending(), [])
            box.transition([key], 'sending')
            interrupted = self.reopen()
            self.assertEqual(interrupted.snapshot()['uncertain'], 1)
            self.assertEqual(interrupted.db.execute('SELECT COUNT(*) FROM inbox_retry').fetchone()[0], 0)

    def test_repeated_connection_failure_eventually_expires(self):
        with patch('inbox.time.time', return_value=1000) as now:
            key = self.box.accept(message())
            for _ in range(9):
                self.assertEqual(len(self.box.pending()), 1)
                self.box.transition([key], 'sending')
                self.box.transition([key], 'retry')
                now.return_value += 20
            self.assertEqual(self.box.pending(), [])
            self.assertEqual(self.box.snapshot(), {'expired': 1})
            self.assertIsNone(self.box.db.execute('SELECT body FROM inbox').fetchone()[0])

    def test_existing_inbox_keeps_its_pending_messages_after_upgrade(self):
        key = self.box.accept(message())
        with self.box.db:
            self.box.db.execute('DROP TABLE IF EXISTS inbox_retry')
        upgraded = self.reopen()
        self.assertEqual(upgraded.pending()[0]['_inbox_ids'], [key])
        upgraded.transition([key], 'sending')
        upgraded.transition([key], 'retry')
        self.assertEqual(upgraded.snapshot(), {'pending': 1})

    def test_write_failure_is_not_acknowledged(self):
        self.box.db.close()
        with self.assertRaises(InboxWriteError):
            self.box.accept(message())
        # Prevent closing the already closed connection from mattering (sqlite allows it).

    def test_durable_callback_retries_storage_beyond_upstream_retry_limit(self):
        base = type('Base', (), {})
        listener = durable_listener(base)()
        listener._stop = threading.Event()
        listener._stop.wait = Mock()
        callback = Mock(side_effect=[InboxWriteError('disk')] * 5 + [None])
        self.assertTrue(listener._run_callbacks([callback], message()))
        self.assertEqual(callback.call_count, 6)

    def test_shutdown_does_not_ack_a_failed_handoff(self):
        listener = durable_listener(type('Base', (), {}))()
        listener._stop = threading.Event(); listener._stop.set()
        with self.assertRaises(RuntimeError):
            listener._run_callbacks([Mock()], message())

    def test_on_message_commits_before_any_memory_enqueue(self):
        env = dict(inbox=self.box, START_TS=1000, SKIP_OLDER_THAN=10, STALE_AFTER=120,
                   time=types.SimpleNamespace(time=lambda: 1001), batches=Mock())
        receive = load_function('on_message', env)
        receive(message(), None)
        env['batches'].push.assert_not_called()
        self.assertEqual(self.box.snapshot(), {'pending': 1})

    def test_merge_retains_every_journal_id(self):
        merge = load_function('merge_text_batch', dict(fix_garbled=lambda x:x, log=Mock(), safe_text=lambda x: 'fixture'))
        a, b = message(1), message(2)
        a['_inbox_ids'], b['_inbox_ids'] = ['a'], ['b']
        self.assertEqual(merge([a,b], 'fixture-peer')[0]['_inbox_ids'], ['a','b'])


    def test_processing_failure_retries_but_external_ambiguity_does_not(self):
        for external in (False, True):
            with self.subTest(external=external):
                key = self.box.accept(message(10 + int(external)))
                msg = next(m for m in self.box.pending() if m['_inbox_ids'] == [key])
                def inner(item, listener):
                    if external:
                        self.box.transition(item['_inbox_ids'], 'sending')
                        item['_inbox_effect'] = True
                    raise RuntimeError('fixture failure')
                env = dict(inbox=self.box, batches=types.SimpleNamespace(take=lambda chat: [msg]),
                           split_runs=lambda items: [items], mergeable=lambda run:False,
                           on_message_inner=inner, log=Mock(), safe_id=lambda x:'fixture')
                load_function('flush_chat',env)('fixture-peer',None)
                rows = self.box.pending()  # also reconciles deferred DB transitions
                self.assertEqual(any(key in m['_inbox_ids'] for m in rows), not external)
                if not external:
                    self.box.transition([key],'done')
        self.assertEqual(self.box.snapshot().get('uncertain'),1)

    def test_empty_merged_text_still_completes_every_claim(self):
        merge = load_function('merge_text_batch', dict(fix_garbled=lambda x:x))
        a,b=message(1),message(2)
        a.update(content=' ',_inbox_ids=['a']);b.update(content=' ',_inbox_ids=['b'])
        self.assertEqual(merge([a,b],'fixture-peer')[0]['_inbox_ids'],['a','b'])

    def test_full_memory_batch_leaves_overflow_durable(self):
        from msg_pipeline import MessageBatches
        for i in range(3): self.box.accept(message(i))
        batches = MessageBatches(limit=1)
        env = dict(inbox=self.box,batches=batches,STALE_AFTER=120,
                   time=types.SimpleNamespace(time=lambda:1001,sleep=Mock(side_effect=StopIteration)),
                   START_TS=1000,SKIP_OLDER_THAN=10,log=Mock(),log_throttled=Mock(),
                   pipeline=types.SimpleNamespace(submit=lambda *a:True),flush_chat=Mock(),listener=object())
        env['on_message']=load_function('on_message',env)
        with self.assertRaises(StopIteration): load_function('inbox_watch',env)()
        self.assertEqual(batches.pending('fixture-peer'),1)
        self.assertEqual(batches.status()['dropped'],0)
        self.assertEqual(len(self.box.pending()),2)

    def test_failed_enqueue_releases_claim_without_losing_record(self):
        from msg_pipeline import MessageBatches
        key=self.box.accept(message())
        msg=self.box.pending()[0]
        env=dict(inbox=self.box,batches=MessageBatches(),time=types.SimpleNamespace(time=lambda:1001),
                 pipeline=types.SimpleNamespace(submit=lambda *a:False),flush_chat=Mock(),
                 log=Mock(),log_throttled=Mock(),safe_id=lambda x:'fixture')
        load_function('on_message',env)(msg,None)
        self.assertEqual(self.box.pending()[0]['_inbox_ids'],[key])
        self.assertEqual(env['batches'].pending('fixture-peer'),0)

    def test_discovered_chat_includes_initial_message_without_resetting_watermark(self):
        class Base:
            def add_listener(self,user,callback):
                if user not in self._watermark: self._watermark[user]=100
        cls=durable_listener(Base)
        listener=cls();listener._thread=None;listener._watermark={}
        listener.add_listener('existing',None)
        self.assertEqual(listener._watermark['existing'],100)
        listener._thread=object()
        listener.add_listener('new',None)
        self.assertEqual(listener._watermark['new'],0)
        listener.add_listener('existing',None)
        self.assertEqual(listener._watermark['existing'],100)


class PollTests(unittest.TestCase):
    def test_discovery_ttl_and_idle_latency_with_active_fast_path(self):
        now = [0.0]
        db = Mock()
        db.get_sessions.return_value = [{'username':'fixture-peer'}]
        db.get_new_messages.return_value = []
        proxy = ListenerDB(db, clock=lambda: now[0])
        for i in range(10):
            now[0] = i * .4
            proxy.get_sessions(); proxy.get_new_messages('fixture-peer')
        self.assertEqual(db.get_sessions.call_count, 1)
        self.assertEqual(db.get_new_messages.call_count, 2)
        now[0] = 4
        db.get_new_messages.return_value = [message()]
        self.assertTrue(proxy.get_new_messages('fixture-peer', since_seq=1))
        now[0] = 4.4
        self.assertTrue(proxy.get_new_messages('fixture-peer', since_seq=2))
        db.get_new_messages.assert_called_with('fixture-peer', since_seq=2)
        now[0] = 15
        proxy.get_sessions()
        self.assertEqual(db.get_sessions.call_count, 2)
        self.assertGreater(proxy.snapshot()['idleSkips'], 0)

    def test_query_failure_does_not_poison_discovery_cache(self):
        db = Mock(); db.get_sessions.side_effect = [RuntimeError(), []]
        proxy = ListenerDB(db)
        with self.assertRaises(RuntimeError): proxy.get_sessions()
        self.assertEqual(proxy.get_sessions(), [])


class ContentTests(unittest.TestCase):
    def test_file_metadata_is_not_claimed_as_contents(self):
        text = summarize('<msg><appmsg><type>6</type><title><![CDATA[a&b.txt]]></title><appattach><totallen>1024</totallen><fileext>txt</fileext></appattach></appmsg></msg>')
        self.assertIn('a&b.txt', text); self.assertIn('1024', text); self.assertIn('未读取内容', text)

    def test_location_and_card(self):
        self.assertIn('纬度 30.000000', summarize('<msg><location x="30" y="120" label="fixture" poiname="park"/></msg>'))
        self.assertEqual(summarize('<msg username="fixture-id" nickname="fixture-name"/>'), '分享了一张个人名片：fixture-name')
        self.assertIsNone(summarize('<location x="nan" y="120"/>'))

    def test_rejects_malformed_plain_unknown_oversized_and_entities(self):
        for text in ['plain <title>foo</title>', '<msg>', '<other><appmsg/></other>', '<msg>' + 'x'*140000 + '</msg>', '<!DOCTYPE msg [<!ENTITY x "hi">]><msg>&x;</msg>']:
            self.assertIsNone(summarize(text))

    def test_link_decodes_xml_and_video_is_not_parsed(self):
        self.assertIn('?a=1&b=2', summarize('<msg><appmsg><type>5</type><url>https://example.invalid/?a=1&amp;b=2</url></appmsg></msg>'))
        self.assertIsNone(summarize('<appmsg><type>51</type><title>video</title></appmsg>'))


class MediaTests(unittest.TestCase):
    def test_voice_shard_collision_does_not_report_wrong_row(self):
        media = types.SimpleNamespace(list_voice_status=lambda *a, **k: [dict(local_id=1, shard='other', reason='ok'), dict(local_id=1, shard='target', reason='audio_not_downloaded')])
        self.assertIn('尚未下载', diagnostic(media, 'voice', 'fixture', 1, 'target'))
        self.assertIn('状态未知', diagnostic(media, 'voice', 'fixture', 1, 'absent'))

    def test_mid_is_diagnostic_not_download_veto(self):
        media = types.SimpleNamespace(image_status=lambda *a, **k: dict(reason='mid_only', available=False))
        self.assertEqual(diagnostic(media, 'image', 'fixture', 1, 'shard'), '只有中图缓存')

    def test_missing_api_and_diagnostic_errors_are_contained(self):
        self.assertIn('不支持', diagnostic(object(), 'image', '', 1))
        self.assertIn('读取失败', diagnostic(types.SimpleNamespace(image_status=Mock(side_effect=sqlite3.DatabaseError())), 'image', '', 1))


class ContactTests(unittest.TestCase):
    def test_partial_failure_and_successful_empty_are_distinct(self):
        db = Mock(wxid='fixture'); db.get_groups.return_value=[]
        db._contact_conn.side_effect=RuntimeError(); db.search_contact.return_value=[]
        self.assertFalse(payload(db,1)['complete'])
        conn=sqlite3.connect(':memory:'); conn.execute('CREATE TABLE contact(username,nick_name,remark,alias)')
        db._contact_conn.side_effect=None; db._contact_conn.return_value=conn
        self.assertTrue(payload(db,2)['complete'])
        self.assertEqual(db.search_contact.call_count,1)

    def test_refresh_clears_process_caches_and_forwards_manual_generation(self):
        import contacts_sync
        post=Mock(return_value=types.SimpleNamespace(status_code=200))
        names=Mock()
        env=dict(db=types.SimpleNamespace(nickname_map=names),name_cache={'a':'old'},
                 alias_cache={'a':'old'},_mention_cache=None,_contacts_refresh_request=42,
                 time=types.SimpleNamespace(time=lambda:1000),LOCAL_HTTP=types.SimpleNamespace(post=post),
                 token='fixture-token',bot_url='http://localhost/webhook/wechat',log=Mock(),safe_id=lambda x:'fixture')
        body={'account':'fixture','items':[],'complete':True}
        with patch.object(contacts_sync,'payload',return_value=body):
            load_function('contacts_sync_once',env)()
        post.assert_called_once()
        self.assertEqual(post.call_args.kwargs['json']['refreshRequest'],42)
        self.assertEqual(env['name_cache'],{})
        self.assertEqual(env['alias_cache'],{})
        self.assertIsNone(env['_mention_cache'])
        names.assert_called_once_with(refresh=True)

    def test_truncation_is_partial(self):
        db=Mock(wxid='fixture'); db.get_groups.return_value=[]
        conn=sqlite3.connect(':memory:'); conn.execute('CREATE TABLE contact(username,nick_name,remark,alias)')
        conn.executemany('INSERT INTO contact VALUES (?,?,?,?)', [(str(i),'name','','') for i in range(3)])
        db._contact_conn.return_value=conn
        data=payload(db,1,limit=2)
        self.assertFalse(data['complete']); self.assertEqual(len(data['items']),2)


if __name__ == '__main__': unittest.main()
