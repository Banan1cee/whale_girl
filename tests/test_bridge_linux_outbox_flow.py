import tempfile
import unittest
from pathlib import Path
from unittest import mock

from bridge_linux.daemon import put_outbox, outbox_reply, _send_reply
from bridge_linux.ui_jobs import UiJobStore


class LinuxOutboxFlowTests(unittest.TestCase):
    def test_persisted_reply_creates_nonempty_ui_job(self):
        with tempfile.TemporaryDirectory() as directory:
            outbox = {}
            key = put_outbox(outbox, source='db', msg_id='fixture', target='Target',
                             result={'reply': 'hello', 'bubbles': ['hello']})
            bubbles = outbox_reply(outbox['items'][key])['bubbles']
            job = UiJobStore(Path(directory) / 'jobs.json').create(
                target_id='target', target_title='Target', bubbles=bubbles,
                baseline={}, idempotency_key='fixture')
            self.assertEqual(job['bubbles'], ['hello'])

    def test_empty_reply_is_never_reported_as_sent(self):
        sender = mock.Mock()
        self.assertEqual(_send_reply(sender, 'Target', {'bubbles': []}), 'not_sent')
        sender.send_text.assert_not_called()
