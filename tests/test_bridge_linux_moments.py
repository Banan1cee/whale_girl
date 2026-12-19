import unittest
from contextlib import nullcontext
from unittest.mock import Mock, patch
from test_bridge_linux_atspi import FakeNode
from bridge_linux import moments


class TextMoments(unittest.TestCase):
    def setUp(self):
        self.submit = FakeNode("发表", "button", action_count=1)
        self.field = FakeNode(role="text", editable=True)
        self.menu = FakeNode("发表文字", "menu item", action_count=1)
        self.frame = FakeNode("朋友圈", "frame", [FakeNode("发表", "button")])
        self.app = FakeNode(children=[self.frame, self.menu])
        self.app.get_process_id = lambda: 13
        self.atspi = Mock()
        self.atspi.find_application.return_value = self.app
        self.control = Mock()
        self.control.automatic_write.return_value = nullcontext()
        self.menu.do_action = self.open_editor

    def open_editor(self, index):
        self.frame.children.append(FakeNode(children=[
            self.field, self.submit, FakeNode("取消", "button")]))
        return True

    def run_job(self, permissions):
        calls = []
        def post(path, body):
            calls.append((path, body))
            if path.endswith("/claim"):
                self.assertTrue(body["publishOnly"])
                return {"job": {"id": "a", "action": "publish", "query": {"text": "鲸鲸 🐋"}}}
            if path.endswith("/publish-gate"):
                return {"allowed": permissions.pop(0)}
            return {}
        with patch.object(moments, "_bounds", return_value=(10, 20, 30, 40)),                 patch.object(moments.subprocess, "run"):
            moments.poll(post, "fixture", self.atspi, self.control, 13, lambda: True)
        self.assertTrue(calls[-1][0].endswith("/complete"))
        return calls[-1][1]["publishStatus"]

    def test_submit_once_without_claiming_success(self):
        self.assertEqual(self.run_job([True, True]), "unconfirmed")
        self.assertEqual(self.field.text, "鲸鲸 🐋")
        self.assertEqual(self.submit.action_calls, 1)

    def test_revoke_before_submit(self):
        self.assertEqual(self.run_job([True, False]), "failed")
        self.assertEqual(self.submit.action_calls, 0)

    def test_existing_draft(self):
        self.field.text = "保留草稿"
        self.open_editor(0)
        self.assertEqual(self.run_job([True]), "failed")
        self.assertEqual(self.field.text, "保留草稿")
        self.assertEqual(self.submit.action_calls, 0)
