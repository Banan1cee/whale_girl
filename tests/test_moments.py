"""仅用假数据库/HTTP，不访问真实微信或朋友圈。"""
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bridge'))
from moments import collect, collect_own_comments, reply_to_comment, MomentsReader
from moments_actions import perform


def _ok():
    return SimpleNamespace(is_success=True)


def _failed():
    return SimpleNamespace(is_success=False)


class MomentsTest(unittest.TestCase):

    def test_collect_own_comments_requires_bounded_limit_and_account(self):
        factory = Mock()
        for account, limit in (('', 10), ('self', True), ('self', 51)):
            with self.subTest(account=account, limit=limit):
                with self.assertRaises(ValueError):
                    collect_own_comments(SimpleNamespace(wxid=account), {'limit': limit}, factory)
        factory.assert_not_called()


    @patch('moments_actions._open_moments', return_value=True)
    @patch('moments_actions._bring_foreground', return_value=True)
    def test_comment_reply_rejects_changed_comment_identity_before_click(self, _fg, _open):
        comment = {'comment_id': 'target', 'username': 'peer-id', 'nickname': 'Peer',
                   'content': 'current text', 'b_deleted': 0}
        store = Mock(get_moment=Mock(return_value={
            'tid': 123, 'username': 'self-id', 'nickname': 'Me', 'text': 'post', 'comments': [comment],
        }))
        moment = Mock()
        moment._wx = SimpleNamespace(_db=SimpleNamespace(wxid='self-id'))
        with patch.dict('sys.modules', {'wechatauto': SimpleNamespace(MomentDB=lambda db: store)}):
            result = reply_to_comment(moment, {'postId': '123', 'commentId': 'target',
                                               'authorId': 'changed-peer', 'text': 'current text',
                                               'content': 'answer'})
        self.assertEqual(result, {'status': 'failed', 'error': 'target_mismatch'})
        moment.ReplyComment.assert_not_called()


    @patch('moments_actions._open_moments', return_value=True)
    @patch('moments_actions._bring_foreground', return_value=True)
    def test_comment_reply_rejects_automatic_multi_comment_author_and_duplicate_name_text(self, _fg, _open):
        target = {'comment_id': 'target', 'username': 'peer-id', 'nickname': 'Peer',
                  'content': 'same text', 'b_deleted': 0}
        cases = [
            ([target, {'comment_id': 'other', 'username': 'other-id', 'nickname': 'P eer',
                       'content': 'same text twice', 'b_deleted': 0}], False),
            ([target, {'comment_id': 'other', 'username': 'peer-id', 'nickname': 'Peer',
                       'content': 'different', 'b_deleted': 0}], True),
            ([target, {'comment_id': 'other', 'username': 'other-id', 'nickname': 'Peer',
                       'content': 'same text', 'b_deleted': 0}], False),
        ]
        for comments, auto in cases:
            store = Mock()
            post = {'tid': 123, 'username': 'self-id', 'nickname': 'Me', 'text': 'post',
                    'comments': comments}
            store.get_moment.return_value = post
            moment = Mock()
            moment._wx = SimpleNamespace(_db=SimpleNamespace(wxid='self-id'))
            with patch.dict('sys.modules', {'wechatauto': SimpleNamespace(MomentDB=lambda db: store)}):
                result = reply_to_comment(moment, {'postId': '123', 'commentId': 'target',
                                                   'authorId': 'peer-id', 'text': 'same text',
                                                   'content': 'answer', 'auto': auto})
            self.assertEqual(result, {'status': 'failed', 'error': 'target_ambiguous'})
            moment.ReplyComment.assert_not_called()

    @patch('moments_actions._open_moments', return_value=True)
    @patch('moments_actions._bring_foreground', return_value=True)
    def test_reply_outcomes_and_return_to_chat(self, _fg, _open):
        target = dict(comment_id='target', username='peer', nickname='Peer', content='123')
        reply = dict(comment_id='answer', username='self', content='ok', ref_comment_id='target')
        post = dict(tid=1, username='self', nickname='Me', text='post', comments=[target])
        query = dict(postId='1', commentId='target', authorId='peer', text='123', content='ok',
                     _permission_allowed=lambda: True)
        for response, added, state in [
            ({'status': '失败', 'message': 'reply_not_sent:cell_not_found'}, [], 'failed'),
            ({'status': '失败', 'message': 'reply_unknown:send_unconfirmed'}, [], 'uncertain'),
            (_ok(), [], 'uncertain'), (_ok(), [reply], 'sent'),
            (_ok(), [dict(reply, ref_comment_id='another')], 'uncertain'),
            (OSError('UI unavailable'), [], 'uncertain'),
        ]:
            store, moment = Mock(), Mock()
            store.get_moment.side_effect = [post, dict(post, comments=[target]+added)]
            store.get_moments.return_value = [post]
            moment._wx = SimpleNamespace(_db=SimpleNamespace(wxid='self'))
            moment.find_moment.return_value = SimpleNamespace(nickname='Me', content='post', _ensure_parsed=lambda: None)
            moment.ReplyComment.side_effect = [response]
            with patch.dict(sys.modules, wechatauto=SimpleNamespace(MomentDB=lambda db: store)), \
                    patch('moments_actions._leave_moments', create=True) as leave:
                result = reply_to_comment(moment, query)
                self.assertEqual(result['status'], state)
                leave.assert_called_once()
                if state == 'failed':
                    self.assertEqual(result['error'], 'cell_not_found')
                    self.assertEqual(store.get_moment.call_count, 1)

    def test_nested_reply_checks_parent_and_rejects_same_rendered_text(self):
        target = dict(comment_id='2', ref_comment_id='1', username='peer', nickname='小明', content='123')
        parent = dict(comment_id='1', username='self', nickname='小红', content='hello')
        for others, expected in [([], 'target_mismatch'), ([parent], 'comment_not_matched'),
                                 ([parent, dict(comment_id='3', nickname='小明回复小红', content='123')], 'target_ambiguous'),
                                 ([parent, dict(comment_id='4', nickname='小明回复小红1', content='23')], 'target_ambiguous')]:
            post = dict(tid=123, username='self', nickname='Me', text='post', comments=[target]+others)
            store = Mock()
            store.get_moment.return_value = post
            store.get_moments.return_value = [post]
            moment = SimpleNamespace(_wx=SimpleNamespace(_db=SimpleNamespace(wxid='self')))
            bg = Mock()
            bg.interact.return_value = 'comment_not_matched'
            query = dict(postId='123', commentId='2', authorId='peer', text='123',
                         content='answer', _permission_allowed=lambda: True)
            with patch.dict(sys.modules, wechatauto=SimpleNamespace(MomentDB=lambda db: store)):
                result = reply_to_comment(moment, query, background=bg)
                self.assertEqual(result.get('error'), expected)
                if expected == 'comment_not_matched':
                    self.assertEqual(bg.interact.call_args.args[-2:], ('小明回复小红', '123'))
                else:
                    bg.interact.assert_not_called()

    def test_comment_reply_permission_is_rechecked_immediately_before_callback(self):
        http = Mock()
        interact = Mock(return_value={'status': 'sent'})
        http.post.side_effect = [
            SimpleNamespace(status_code=200, json=lambda: {'job': {'id': 'comments-3', 'action': 'comments_reply', 'query': {'account': 'self-id'}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': False}),
        ]
        MomentsReader(SimpleNamespace(wxid='self-id'), http, '', {}, Mock(), interact=interact).tick()
        interact.assert_not_called()
        self.assertEqual([call.args[0].rsplit('/', 1)[-1] for call in http.post.call_args_list],
                         ['claim', 'permission', 'permission'])

    def test_interaction_checks_target_before_writing(self):
        moment = Mock()
        moment.find_moment.return_value = SimpleNamespace(nickname='Other', content='spring', _ensure_parsed=lambda: None)
        self.assertEqual(perform(moment, 'comment',
                                 {'publisher': 'Peer', 'keyword': 'spring', 'content': 'hello'}),
                         'target_mismatch')
        moment.Comment.assert_not_called()


    @patch('moments_actions._bring_foreground', return_value=False)
    def test_does_not_click_when_wechat_is_not_foreground(self, _foreground):
        moment = Mock()
        moment.find_moment.return_value = SimpleNamespace(nickname='Peer', content='spring', _ensure_parsed=lambda: None)
        self.assertEqual(perform(moment, 'like', {'publisher': 'Peer', 'keyword': 'spring'}),
                         'interaction_failed')
        moment.Like.assert_not_called()

    def test_bounded_read_and_own_account(self):
        reader = Mock()
        reader.get_moments.return_value = [{'tid': 123, 'text': '测试', 'images': [1], 'location': 'private'}]
        db = SimpleNamespace(wxid='test-account')
        factory = Mock(return_value=reader)
        items = collect(db, {'limit': 2, 'keyword': '测试', 'own': True, 'username': 'other'}, factory)
        factory.assert_called_once_with(db)
        reader.get_moments.assert_called_once_with(limit=2, keyword='测试', username='test-account')
        self.assertEqual(items[0]['id'], '123')
        self.assertEqual(items[0]['imageCount'], 1)
        self.assertNotIn('location', items[0])

    def test_reject_unbounded_scan(self):
        factory = Mock()
        for limit in (0, 51, True, -1, '20'):
            with self.assertRaises(ValueError):
                collect(SimpleNamespace(wxid='test'), {'limit': limit}, factory)
        factory.assert_not_called()

    def test_no_task_no_database_read(self):
        http, factory = Mock(), Mock()
        http.post.return_value = SimpleNamespace(status_code=200, json=lambda: {'job': None})
        MomentsReader(SimpleNamespace(wxid='test'), http, '', {}, Mock(), factory).tick()
        factory.assert_not_called()
        self.assertEqual(http.post.call_count, 1)

    def test_error_is_safe_and_not_retried(self):
        http, factory, log = Mock(), Mock(side_effect=RuntimeError('private text')), Mock()
        http.post.side_effect = [
            SimpleNamespace(status_code=200, json=lambda: {'job': {'id': 'j', 'query': {}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            SimpleNamespace(status_code=200, json=lambda: {'ok': True}),
        ]
        MomentsReader(SimpleNamespace(wxid='test'), http, '', {}, log, factory).tick()
        payload = http.post.call_args_list[-1].kwargs['json']
        self.assertEqual(payload['error'], 'read_failed')
        self.assertNotIn('private', str(log.call_args))
        self.assertEqual(factory.call_count, 1)

    def test_claim_uses_account_directory_for_binding(self):
        http = Mock()
        http.post.return_value = SimpleNamespace(status_code=200, json=lambda: {'job': None})
        db = SimpleNamespace(account='account-dir', wxid='wxid-1')
        MomentsReader(db, http, '', {}, Mock(), Mock()).tick()
        self.assertEqual(http.post.call_args.kwargs['json']['account'], 'account-dir')

    def test_claim_http_error_is_logged_without_reading(self):
        http, factory, log = Mock(), Mock(), Mock()
        http.post.return_value = SimpleNamespace(status_code=403)
        reader = MomentsReader(SimpleNamespace(wxid='test'), http, '', {}, log, factory)
        reader.tick()
        reader.tick()
        factory.assert_not_called()
        self.assertEqual(log.call_count, 1)
        self.assertIn('403', str(log.call_args))


    def test_read_execution_gate_blocks_claimed_job_without_reading_or_completing(self):
        http, factory = Mock(), Mock()
        http.post.side_effect = [
            SimpleNamespace(status_code=200, json=lambda: {'job': {'id': 'j', 'action': 'read', 'query': {}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': False, 'status': 'cancelled'}),
        ]
        MomentsReader(SimpleNamespace(wxid='test'), http, '', {}, Mock(), factory).tick()
        factory.assert_not_called()
        self.assertEqual(http.post.call_count, 2)
        self.assertEqual(http.post.call_args_list[1].args[0].rsplit('/', 1)[-1], 'permission')

    def test_action_execution_gate_blocks_claimed_job_before_interaction(self):
        http, interact = Mock(), Mock()
        http.post.side_effect = [
            SimpleNamespace(status_code=200,
                            json=lambda: {'job': {'id': 'j', 'action': 'like', 'query': {}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': False, 'status': 'cancelled'}),
        ]
        MomentsReader(SimpleNamespace(wxid='test'), http, '', {}, Mock(), Mock(), interact=interact).tick()
        interact.assert_not_called()
        self.assertEqual(http.post.call_count, 2)

    def test_permission_failure_stops_all_fallbacks_for_this_job(self):
        http, observed = Mock(), []
        http.post.side_effect = [
            SimpleNamespace(status_code=200, json=lambda: {'job': {'id': 'j', 'action': 'reply', 'query': {}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            TimeoutError(),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
        ]

        def interact(action, query):
            check = query['_permission_allowed']
            observed.extend([check(), check()])

        MomentsReader(SimpleNamespace(account='current'), http, '', {}, Mock(), interact=interact).tick()
        self.assertEqual(observed, [False, False])
        self.assertEqual(http.post.call_args.kwargs['json']['error'], 'permission_denied')

    @patch('moments_actions._open_moments', return_value=True)
    @patch('moments_actions._bring_foreground', return_value=True)
    def test_interactions_recheck_after_target_lookup(self, _foreground, _open):
        for action, method in [('like', 'Like'), ('unlike', 'Like'), ('comment', 'Comment'), ('reply', 'ReplyComment')]:
            for revoked in (True, False):
                with self.subTest(action=action, revoked=revoked):
                    moment, http = Mock(), Mock()
                    getattr(moment, method).return_value = _ok()
                    moment.find_moment.return_value = SimpleNamespace(
                        nickname='Peer', content='spring', _ensure_parsed=lambda: None)
                    job = {'id': 'job', 'action': action, 'query': {
                        'publisher': 'Peer', 'keyword': 'spring', 'content': 'answer', 'replyTo': 'Other'}}

                    def post(url, *, json, **kwargs):
                        if url.endswith('/claim'):
                            body = {'job': job}
                        elif url.endswith('/permission'):
                            self.assertEqual(json, {'id': 'job', 'account': 'current'})
                            body = {'allowed': not (moment.find_moment.called and revoked)}
                        else:
                            body = {}
                        return SimpleNamespace(status_code=200, json=lambda: body)

                    http.post.side_effect = post
                    reader = MomentsReader(SimpleNamespace(account='current'), http, '', {}, Mock(),
                                           interact=lambda name, query: perform(moment, name, query))
                    reader.tick()
                    self.assertEqual(getattr(moment, method).call_count, 0 if revoked else 1)
                    result = http.post.call_args.kwargs['json']
                    if revoked:
                        self.assertEqual(result.get('error'), 'permission_denied')
                    else:
                        self.assertIs(result.get('performed'), True)

    def test_comments_read_and_reply_use_existing_claim_permission_complete_pipeline(self):
        http = Mock()
        feed = [{'id': 'post', 'comments': []}]
        factory = Mock(return_value=SimpleNamespace(get_moments=Mock(return_value=[])))
        http.post.side_effect = [
            SimpleNamespace(status_code=200, json=lambda: {'job': {'id': 'comments-1', 'action': 'comments_read', 'query': {'account': 'account-dir', 'limit': 10}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            SimpleNamespace(status_code=200),
        ]
        MomentsReader(SimpleNamespace(account='account-dir', wxid='self-id'), http, '', {}, Mock(), factory).tick()
        self.assertEqual(http.post.call_args_list[-1].kwargs['json']['items'], [])
        self.assertEqual([call.args[0].rsplit('/', 1)[-1] for call in http.post.call_args_list],
                         ['claim', 'permission', 'complete'])

    def test_comments_read_requires_matching_account_directory(self):
        http = Mock()
        http.post.side_effect = [
            SimpleNamespace(status_code=200, json=lambda: {'job': {'id': 'comments-4', 'action': 'comments_read',
                                                                      'query': {'account': 'other-dir', 'limit': 10}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            SimpleNamespace(status_code=200),
        ]
        factory = Mock()
        MomentsReader(SimpleNamespace(account='account-dir', wxid='self-id'), http, '', {}, Mock(), factory).tick()
        factory.assert_not_called()
        self.assertEqual(http.post.call_args_list[-1].kwargs['json']['error'], 'account_mismatch')

    def test_comments_reply_missing_callback_completes_as_safe_failure(self):
        http = Mock()
        http.post.side_effect = [
            SimpleNamespace(status_code=200, json=lambda: {'job': {'id': 'comments-2', 'action': 'comments_reply', 'query': {'account': 'self-id'}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            SimpleNamespace(status_code=200),
        ]
        MomentsReader(SimpleNamespace(wxid='self-id'), http, '', {}, Mock()).tick()
        result = http.post.call_args_list[-1].kwargs['json']
        self.assertEqual(result['status'], 'failed')
        self.assertEqual(result['error'], 'unsupported')

    def test_comments_reply_permission_is_rechecked_before_interaction(self):
        http = Mock()
        interact = Mock(return_value={'status': 'sent'})
        http.post.side_effect = [
            SimpleNamespace(status_code=200, json=lambda: {'job': {'id': 'comments-3', 'action': 'comments_reply', 'query': {'account': 'self-id'}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': False}),
        ]
        MomentsReader(SimpleNamespace(wxid='self-id'), http, '', {}, Mock(), interact=interact).tick()
        interact.assert_not_called()
        self.assertEqual([call.args[0].rsplit('/', 1)[-1] for call in http.post.call_args_list],
                         ['claim', 'permission', 'permission'])

    def test_comments_reply_account_directory_mismatch_never_calls_interaction(self):
        http = Mock()
        interact = Mock()
        http.post.side_effect = [
            SimpleNamespace(status_code=200, json=lambda: {'job': {'id': 'comments-5', 'action': 'comments_reply',
                                                                      'query': {'account': 'other-dir'}}}),
            SimpleNamespace(status_code=200, json=lambda: {'allowed': True}),
            SimpleNamespace(status_code=200),
        ]
        MomentsReader(SimpleNamespace(account='account-dir', wxid='self-id'), http, '', {}, Mock(), interact=interact).tick()
        interact.assert_not_called()
        self.assertEqual(http.post.call_args_list[-1].kwargs['json']['error'], 'account_mismatch')


    @patch('moments_actions._bring_foreground', return_value=True)
    def test_comment_failure_detail_is_logged_without_content(self, _foreground):
        moment = Mock()
        item = SimpleNamespace(nickname='Peer', content='spring', _ensure_parsed=lambda: None)
        moment._wx._gui.main_hwnd = 0
        moment.find_moment.return_value = item
        moment.Comment.return_value = {'status': '失败', 'message': '粘贴 spring 失败 peer 机密评论'}
        logs = []
        result = perform(moment, 'comment', {
            'publisher': 'Peer', 'keyword': 'spring', 'content': '机密评论',
            '_permission_allowed': lambda: True,
        }, log=logs.append)
        self.assertEqual(result, 'interaction_failed')
        text = '\n'.join(logs)
        self.assertIn('failed reason=', text)
        self.assertNotIn('spring', text)
        self.assertNotIn('机密评论', text)


if __name__ == '__main__':
    unittest.main()
