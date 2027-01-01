"""Execute actual reply delivery branches with fake HTTP and no WeChat/UI."""
import ast
import json
from pathlib import Path
from types import SimpleNamespace
import unittest
from unittest.mock import Mock

from bridge_ast import init, load_function
from agent_diagnostics import Flow

ROOT = Path(__file__).resolve().parents[1]


class ReplyStickerCancelTests(unittest.TestCase):
    def setUp(self):
        self.item = {'id': 'reply-job', 'generation': 'generation-one', 'chatUsername': 'peer-test'}
        self.http = Mock(return_value=SimpleNamespace(status_code=200, json=lambda: {
            'ok': True, 'item': {**self.item, 'status': 'cancelled'}}))
        self.env = dict(sticker_config_now=Mock(return_value={}),
                        LOCAL_HTTP=SimpleNamespace(post=self.http),
                        sticker_base='http://test.invalid', sticker_headers={'x-bot-token': 'test-only'},
                        log=Mock(), time=SimpleNamespace(sleep=Mock()),
                        data={'sticker': self.item}, username='peer-test', target='测试会话',
                        first=True, mention=None, is_group=False, flow=None, voice_options={},
                        bubbles=['first', 'second'], send_text=Mock(return_value=False), pat_submitted=False)
        init(self.env)
        load_function('cancel_reply_sticker', self.env)

    def run_branch(self, kind, *, include_sticker=False):
        source = ROOT / 'bridge' / 'receiver_mixin.py'
        tree = ast.parse(source.read_text(encoding='utf-8'))
        if kind == 'text':
            node = next(n for n in ast.walk(tree) if isinstance(n, ast.For)
                        and isinstance(n.iter, ast.Name) and n.iter.id == 'bubbles')
        elif kind == 'rate':
            node = next(n for n in ast.walk(tree) if isinstance(n, ast.If)
                        and isinstance(n.test, ast.UnaryOp) and isinstance(n.test.operand, ast.Call)
                        and isinstance(n.test.operand.func, ast.Attribute) and n.test.operand.func.attr == 'rate_guard')
        else:
            node = next(n for n in ast.walk(tree) if isinstance(n, ast.If)
                        and isinstance(n.test, ast.Call) and isinstance(n.test.func, ast.Attribute)
                        and n.test.func.attr == 'send_voice_reply')
        wrapper = ast.parse('def deliver():\n    pass\n').body[0]
        first = next(n for n in ast.walk(tree) if isinstance(n, ast.Assign)
                     and any(isinstance(t, ast.Name) and t.id == 'first' for t in n.targets)
                     and isinstance(n.value, ast.Constant) and n.value.value is True)
        sent = next(n for n in ast.walk(tree) if isinstance(n, ast.Assign)
                    and any(isinstance(t, ast.Name) and t.id == 'sent_bubbles' for t in n.targets)
                    and isinstance(n.value, ast.Constant) and n.value.value == 0)
        wrapper.body = [first, sent, node]
        if include_sticker:
            pending = next(n for n in ast.walk(tree) if isinstance(n, ast.Assign)
                           and any(isinstance(t, ast.Name) and t.id == '_stk' for t in n.targets))
            dispatch = next(n for n in ast.walk(tree) if isinstance(n, ast.If)
                            and '_stk' in ast.unparse(n.test) and 'STICKER_TEST_ON' in ast.unparse(n.test))
            wrapper.body.extend([pending, dispatch])
        if kind == 'voice':
            outcome = next(n for n in ast.walk(tree) if isinstance(n, ast.Assign)
                           and any(isinstance(t, ast.Name) and t.id == 'voice_outcome' for t in n.targets))
            wrapper.body.insert(1, outcome)
        module = ast.fix_missing_locations(ast.Module(body=[wrapper], type_ignores=[]))
        exec(compile(module, str(source), 'exec'), self.env)
        self.env['deliver']()

    def test_text_failure_cancels_reserved_job_and_stops_remaining_bubbles(self):
        self.run_branch('text')
        self.env['send_text'].assert_called_once()
        self.http.assert_called_once_with('http://test.invalid/api/stickers/cancel',
            json={'id': 'reply-job', 'generation': 'generation-one', 'chatUsername': 'peer-test'},
            headers=self.env['sticker_headers'], timeout=3)

    def test_completed_text_continues_to_the_reserved_sticker_once(self):
        self.env.update(STICKER_TEST_ON=True, claim_and_send_sticker=Mock(return_value={'status': 'confirmed'}))
        self.env['send_text'].return_value = True
        self.run_branch('text', include_sticker=True)
        self.assertEqual(self.env['send_text'].call_count, 2)
        self.env['claim_and_send_sticker'].assert_called_once_with(
            self.item, expected_chat='测试会话', expected_username='peer-test')
        self.http.assert_not_called()

    def test_uncertain_text_stops_the_reserved_sticker_even_when_handled_is_true(self):
        from send_attempt import logical_operation

        def uncertain(*_args):
            with logical_operation() as operation:
                operation.record('uncertain', 'fixture_no_receipt')
            return True

        self.env.update(STICKER_TEST_ON=True, claim_and_send_sticker=Mock(), send_text=Mock(side_effect=uncertain))
        self.run_branch('text', include_sticker=True)
        self.env['send_text'].assert_called_once()
        self.env['claim_and_send_sticker'].assert_not_called()
        self.http.assert_called_once()

    def test_failed_text_and_sticker_cancellation_share_diagnostic_flow(self):
        lines = []
        self.env['flow'] = Flow(lines.append)
        self.run_branch('text')
        failed, cancelled = [json.loads(line.removeprefix('[agent_diag] ')) for line in lines]
        self.assertEqual(failed['code'], 'TEXT_SEND_FAILED')
        self.assertEqual(cancelled['status'], 'cancelled')
        self.assertEqual(cancelled['causedBy'], failed['eventId'])
        self.assertEqual(cancelled['flowId'], failed['flowId'])
        self.assertNotIn('peer-test', ''.join(lines))

    def test_voice_handled_reply_also_releases_unused_sticker(self):
        self.env.update(send_voice_reply=Mock(return_value=True), spoken='test voice')
        self.run_branch('voice')
        self.http.assert_called_once()
        self.env['send_text'].assert_not_called()

    def test_failure_after_one_bubble_cancels_sticker_and_stops_later_text(self):
        self.env['bubbles'] = ['first', 'second', 'third']
        self.env['send_text'].side_effect = [True, False]
        self.run_branch('text')
        self.assertEqual(self.env['send_text'].call_count, 2)
        self.http.assert_called_once()

    def test_unrelated_cancellation_response_is_not_reported_as_success(self):
        self.http.return_value = SimpleNamespace(status_code=200, json=lambda: {
            'ok': True, 'item': {**self.item, 'id': 'other-job', 'status': 'cancelled'}})
        self.assertFalse(self.env['cancel_reply_sticker'](self.item, 'peer-test'))

    def test_cancellation_of_claimed_job_is_not_retried_or_sent(self):
        self.http.return_value = SimpleNamespace(status_code=409)
        self.run_branch('text')
        self.http.assert_called_once()

    def test_disabled_or_wrong_chat_never_requests_cancellation(self):
        self.assertFalse(self.env['cancel_reply_sticker'](self.item, 'another-peer'))
        self.env['sticker_config_now'].return_value = None
        self.assertFalse(self.env['cancel_reply_sticker'](self.item, 'peer-test'))
        self.http.assert_not_called()

    def test_rate_limit_releases_reserved_sticker_without_sending(self):
        self.env['rate_guard'] = Mock(return_value=False)
        self.env['safe_name'] = lambda value: value
        self.run_branch('rate')
        self.http.assert_called_once()
        self.env['send_text'].assert_not_called()

    def test_text_failure_without_sticker_never_calls_sticker_api(self):
        self.env['data'] = {}
        self.run_branch('text')
        self.http.assert_not_called()


if __name__ == '__main__':
    unittest.main()
