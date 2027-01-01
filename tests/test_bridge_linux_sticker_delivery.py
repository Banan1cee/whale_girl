import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

from bridge_linux import daemon
from bridge_linux.catalog import ChatCatalog, ChatTarget
from bridge_linux.media import MediaError
from bridge_linux.ui_jobs import UiJobStore


def target():
    return ChatTarget(
        stable_id="wechat:filehelper",
        username="filehelper",
        title="文件传输助手",
        chat_type="private",
        account="self_1234",
    )


def account():
    return SimpleNamespace(account="self_1234")


def media_row():
    return {
        "sort_seq": 1,
        "create_time": 1001,
        "local_id": 1,
        "shard": "message_0.db",
        "msg_id": "new-media",
        "sender_username": "self",
        "username": "filehelper",
        "type": "图片",
        "content": "",
    }


class StickerSender:
    calls = []
    error = None

    def __init__(self, _atspi):
        pass

    def send(self, path, chat):
        self.__class__.calls.append((Path(path), chat))
        if self.__class__.error is not None:
            raise self.__class__.error
        return {"status": "submitted"}


class LinuxStickerDeliveryTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="whale-linux-sticker-delivery-"))
        self.jobs = UiJobStore(self.root / "ui-jobs.json")
        self.catalog = ChatCatalog([target()])
        self.navigator = mock.Mock()
        self.pending = {
            "items": [{
                "id": "kernel-sticker-1",
                "chat": "filehelper",
                "chatName": "文件传输助手",
                "path": "/data/stickers/check.png",
            }],
        }
        StickerSender.calls = []
        StickerSender.error = None

    def run_queue(self, *, read_rows, posts, sender_error=None):
        StickerSender.error = sender_error

        def post(path, body, token="", **_kwargs):
            posts.append((path, dict(body)))
            if path == "/api/stickers/claim":
                return {"item": {
                    "id": body["id"],
                    "status": "sending",
                    "path": "/data/stickers/check.png",
                }}
            if path == "/api/stickers/ack":
                return {"ok": True}
            raise AssertionError("unexpected post " + path)

        with (
            mock.patch.object(daemon, "_get", return_value=self.pending),
            mock.patch.object(daemon, "_post", side_effect=post),
            mock.patch.object(daemon, "read_messages", side_effect=read_rows),
            mock.patch.object(daemon, "refresh_account", return_value=0),
            mock.patch.object(daemon, "ImageClipboardSender", StickerSender),
        ):
            changed = daemon.process_sticker_queue(
                atspi=object(),
                navigator=self.navigator,
                catalog=self.catalog,
                workdir=self.root,
                account=account(),
                keys={},
                token="test-token",
                jobs=self.jobs,
                control=SimpleNamespace(auto_allowed=lambda: True),
            )
        return changed

    def only_job(self):
        jobs = self.jobs.snapshot()["jobs"]
        self.assertEqual(len(jobs), 1)
        return jobs[0]

    def test_reserved_image_stops_if_control_changes_during_navigation(self):
        reservation = dict(id="reserved", chatUsername="filehelper", generation="generation")
        gate = {"jobs": [dict(reservation, status="reserved")]}
        active = [True]
        self.navigator.select.side_effect = lambda _: active.clear()
        with mock.patch.object(daemon, "_get", return_value=gate), \
             mock.patch.object(daemon, "_post") as post, \
             mock.patch.object(daemon, "read_messages", return_value=[]), \
             mock.patch.object(daemon, "ImageClipboardSender", StickerSender):
            done = daemon.process_sticker_queue(
                atspi=object(), navigator=self.navigator, catalog=self.catalog, workdir=self.root,
                account=account(), keys={}, token="test-token", jobs=self.jobs,
                control=SimpleNamespace(auto_allowed=lambda: bool(active)), reservation=reservation,
                target_id=target().stable_id)
        self.assertFalse(done)
        self.navigator.select.assert_called_once()
        post.assert_not_called()
        self.assertEqual(StickerSender.calls, [])

    def test_confirmed_new_native_media_row_acks_confirmed_once(self):
        posts = []
        changed = self.run_queue(
            read_rows=[[], [media_row()]],
            posts=posts,
        )

        self.assertTrue(changed)
        self.assertEqual(len(StickerSender.calls), 1)
        self.assertEqual(self.only_job()["status"], "confirmed")
        self.assertEqual(
            [(path, body.get("status")) for path, body in posts],
            [
                ("/api/stickers/claim", None),
                ("/api/stickers/ack", "confirmed"),
            ],
        )

    def test_web_chat_title_without_chat_name_uses_unique_catalog_title(self):
        self.pending["items"][0]["chat"] = "文件传输助手"
        self.pending["items"][0]["chatName"] = None
        posts = []
        changed = self.run_queue(
            read_rows=[[], [media_row()]],
            posts=posts,
        )

        self.assertTrue(changed)
        self.assertEqual(len(StickerSender.calls), 1)
        self.assertEqual(self.only_job()["status"], "confirmed")
        self.assertEqual(
            [path for path, _body in posts],
            ["/api/stickers/claim", "/api/stickers/ack"],
        )

    def test_duplicate_chat_titles_are_not_guessed_or_claimed(self):
        self.catalog = ChatCatalog([
            target(),
            ChatTarget(
                stable_id="wechat:other",
                username="other",
                title="文件传输助手",
                chat_type="private",
                account="self_1234",
            ),
        ])
        self.pending["items"][0]["chat"] = "文件传输助手"
        self.pending["items"][0]["chatName"] = None
        posts = []
        changed = self.run_queue(read_rows=[[]], posts=posts)

        self.assertFalse(changed)
        self.assertEqual(StickerSender.calls, [])
        self.assertEqual(posts, [])
        self.assertEqual(self.jobs.snapshot()["jobs"], [])

    def test_terminal_claim_result_never_resends(self):
        for kernel_status, local_status, ack_status in [
            ("confirmed", "confirmed", None),
            ("unconfirmed", "uncertain", None),
            ("uncertain", "uncertain", None),
            ("failed", "failed", None),
            ("cancelled", "cancelled", None),
        ]:
            with self.subTest(kernel_status=kernel_status):
                self.setUp()
                posts = []

                def post(path, body, token="", **_kwargs):
                    posts.append((path, dict(body)))
                    if path == "/api/stickers/claim":
                        return {"item": {
                            "id": body["id"],
                            "status": kernel_status,
                            "path": "/data/stickers/check.png",
                        }}
                    if path == "/api/stickers/ack":
                        return {"ok": True}
                    raise AssertionError("unexpected post " + path)

                with (
                    mock.patch.object(daemon, "_get", return_value=self.pending),
                    mock.patch.object(daemon, "_post", side_effect=post),
                    mock.patch.object(daemon, "read_messages", return_value=[]),
                    mock.patch.object(daemon, "ImageClipboardSender", StickerSender),
                ):
                    changed = daemon.process_sticker_queue(
                        atspi=object(),
                        navigator=self.navigator,
                        catalog=self.catalog,
                        workdir=self.root,
                        account=account(),
                        keys={},
                        token="test-token",
                        jobs=self.jobs,
                        control=SimpleNamespace(auto_allowed=lambda: True),
                    )

                self.assertTrue(changed)
                self.assertEqual(StickerSender.calls, [])
                self.assertEqual(self.only_job()["status"], local_status)
                self.assertEqual(
                    [path for path, _body in posts],
                    ["/api/stickers/claim"],
                )

    def test_submitted_readback_failure_becomes_uncertain_with_evidence(self):
        posts = []
        changed = self.run_queue(
            read_rows=[[], OSError("database temporarily unavailable")],
            posts=posts,
        )

        self.assertTrue(changed)
        self.assertEqual(len(StickerSender.calls), 1)
        job = self.only_job()
        self.assertEqual(job["status"], "uncertain")
        self.assertEqual(job["reason"], "OSError")
        self.assertEqual(job["evidence"]["status"], "uncertain")
        self.assertEqual(job["evidence"]["reason"], "OSError")
        self.assertEqual(
            [(path, body.get("status")) for path, body in posts],
            [
                ("/api/stickers/claim", None),
                ("/api/stickers/ack", "unconfirmed"),
            ],
        )

    def test_sender_failure_after_submit_boundary_never_leaves_job_sending(self):
        posts = []
        changed = self.run_queue(
            read_rows=[[]],
            posts=posts,
            sender_error=MediaError("paste_failed", "synthetic send failure"),
        )

        self.assertTrue(changed)
        self.assertEqual(self.only_job()["status"], "uncertain")
        self.assertEqual(self.only_job()["evidence"]["reason"], "paste_failed")
        self.assertEqual(
            [(path, body.get("status")) for path, body in posts],
            [
                ("/api/stickers/claim", None),
                ("/api/stickers/ack", "unconfirmed"),
            ],
        )

    def test_ack_failure_after_confirmation_keeps_local_terminal_state(self):
        posts = []

        def post(path, body, token="", **_kwargs):
            posts.append((path, dict(body)))
            if path == "/api/stickers/claim":
                return {"item": {
                    "id": body["id"],
                    "status": "sending",
                    "path": "/data/stickers/check.png",
                }}
            if path == "/api/stickers/ack":
                raise daemon.KernelHttpError(502, path)
            raise AssertionError("unexpected post " + path)

        with (
            mock.patch.object(daemon, "_get", return_value=self.pending),
            mock.patch.object(daemon, "_post", side_effect=post),
            mock.patch.object(daemon, "read_messages", side_effect=[[], [media_row()]]),
            mock.patch.object(daemon, "refresh_account", return_value=0),
            mock.patch.object(daemon, "ImageClipboardSender", StickerSender),
        ):
            changed = daemon.process_sticker_queue(
                atspi=object(),
                navigator=self.navigator,
                catalog=self.catalog,
                workdir=self.root,
                account=account(),
                keys={},
                token="test-token",
                jobs=self.jobs,
                control=SimpleNamespace(auto_allowed=lambda: True),
            )

        self.assertTrue(changed)
        self.assertEqual(self.only_job()["status"], "confirmed")
        self.assertEqual(
            [path for path, _body in posts],
            ["/api/stickers/claim", "/api/stickers/ack"],
        )


class ReservedStickerTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.jobs = UiJobStore(self.root / 'jobs.json')
        self.reservation = dict(id='image-1', generation='generation-1', chatUsername='filehelper')
        self.claimed = dict(self.reservation, path='/data/stickers/claimed.gif', status='sending')
        self.control = mock.Mock()
        self.control.auto_allowed.return_value = True
        self.posts = []
        StickerSender.calls = []
        StickerSender.error = None

    def stored(self, only=True):
        outbox = daemon._outbox_default()
        result = dict(reply='synthetic', stickerOnly=only, sticker=dict(
            self.reservation, status='reserved', path='/never/use/webhook.gif'))
        key = daemon.put_outbox(outbox, source='db', msg_id='msg', target=target().title,
                                result=result, target_id=target().stable_id)
        path = self.root / 'outbox.json'
        daemon.write_outbox(outbox, path)
        return daemon.load_outbox(path)['items'][key]

    def deliver(self, record, *, rows=None, expired=False, claim_error=None):
        def post(path, body, **_):
            self.posts.append((path, body))
            if path == '/api/stickers/claim':
                if claim_error:
                    raise claim_error
                return {'item': self.claimed}
            return {'ok': True}

        active = [] if expired else [dict(self.reservation, status='reserved')]
        with (
            mock.patch.object(daemon, '_post', side_effect=post),
            mock.patch.object(daemon, '_get', return_value={'jobs': active}),
            mock.patch.object(daemon, 'ImageClipboardSender', StickerSender),
            mock.patch.object(daemon, 'refresh_account'),
            mock.patch.object(daemon, 'read_messages', side_effect=rows or [[], [media_row()]]),
        ):
            return daemon.process_sticker_queue(
                atspi=object(), navigator=mock.Mock(), catalog=ChatCatalog([target()]),
                workdir=self.root, account=account(), keys={}, token='fixture', jobs=self.jobs,
                control=self.control, reservation=record['reply']['sticker'], target_id=record['targetId'],
            )

    def test_image_only_never_sends_placeholder_and_only_persists_reference(self):
        record = self.stored()
        self.assertEqual(record['reply']['bubbles'], [])
        self.assertEqual(record['reply']['reply'], '')
        self.assertEqual(record['reply']['sticker'], self.reservation)
        self.assertEqual(daemon.outbox_record_decision(record, False), 'defer')
        self.assertEqual(daemon.outbox_record_decision(record, True), 'sticker')
        self.assertTrue(self.deliver(record))
        self.assertEqual(StickerSender.calls, [(Path(self.claimed['path']), target().title)])
        self.assertEqual(self.posts[-1][1]['status'], 'confirmed')
        self.deliver(record)
        self.assertEqual(len(StickerSender.calls), 1)

    def test_mixed_reply_waits_for_text_confirmation_and_never_repeats_text(self):
        record = self.stored(only=False)
        self.assertEqual(daemon.outbox_record_decision(record, True), 'send')
        self.assertEqual(record['reply']['bubbles'], ['synthetic'])
        self.assertEqual(record['reply']['sticker'], self.reservation)
        record['status'] = 'uncertain'
        self.assertEqual(daemon.outbox_record_decision(record, True), 'blocked')
        record['status'] = 'sticker_pending'
        self.assertEqual(daemon.outbox_record_decision(record, True), 'sticker')
        self.assertEqual(daemon.outbox_record_decision(record, False), 'defer')

    def test_never_guess_target_or_submit_mismatched_claim(self):
        record = self.stored()
        record['targetId'] = 'wechat:elsewhere'
        self.deliver(record)
        self.assertEqual(self.posts, [])
        for field in ('chatUsername', 'generation', 'id'):
            with self.subTest(field=field):
                original = self.claimed[field]
                self.claimed[field] = 'other'
                self.deliver(self.stored())
                self.claimed[field] = original
                self.assertEqual(StickerSender.calls, [])

    def test_lost_readback_does_not_resubmit(self):
        record = self.stored()
        self.deliver(record, rows=[[], OSError('synthetic')])
        self.assertEqual(self.posts[-1][1]['status'], 'unconfirmed')
        self.deliver(record)
        self.assertEqual(len(StickerSender.calls), 1)

    def test_manual_takeover_defers_before_claim(self):
        self.control.auto_allowed.return_value = False
        self.assertFalse(self.deliver(self.stored()))
        self.assertEqual(self.posts, [])
        self.assertEqual(StickerSender.calls, [])

    def test_expired_image_does_not_block_the_next_inbound_message(self):
        self.assertTrue(self.deliver(self.stored(), expired=True))
        self.assertEqual(self.posts, [])
        self.assertEqual(self.jobs.snapshot()['jobs'], [])

    def test_transient_claim_error_keeps_reference_for_another_gate_check(self):
        record = self.stored()
        self.assertFalse(self.deliver(record, claim_error=OSError('offline')))
        self.assertEqual(StickerSender.calls, [])
        self.assertTrue(self.deliver(record))
        self.assertEqual(len(StickerSender.calls), 1)

    def test_takeover_after_claim_cancels_before_paste(self):
        self.control.auto_allowed.side_effect = lambda: not any(
            path == '/api/stickers/claim' for path, _ in self.posts)
        self.assertTrue(self.deliver(self.stored()))
        self.assertEqual(self.posts[0][0], '/api/stickers/claim')
        self.assertEqual(self.posts[-1][1]['status'], 'cancelled')
        self.assertEqual(StickerSender.calls, [])


if __name__ == "__main__":
    unittest.main()
