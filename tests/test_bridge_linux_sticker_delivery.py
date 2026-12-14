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


if __name__ == "__main__":
    unittest.main()
