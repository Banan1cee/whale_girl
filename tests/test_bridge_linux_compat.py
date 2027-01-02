"""Desktop bridge contracts, using only isolated fixtures."""

import unittest
from types import SimpleNamespace
from unittest import mock

from bridge_linux import daemon, settings, x11
from bridge_linux.atspi import AtspiBridgeError, AtspiWechat, NodeRef


class DesktopCompatibility(unittest.TestCase):
    def test_send_mode_and_readback_follow_configuration(self):
        self.assertEqual(settings.text_method({}), 'auto')
        for bg, method in (
            ({'enabled': False}, 'mouse'),
            ({'fallbackToForeground': False}, 'action'),
            ({}, 'auto'),
        ):
            sender = mock.Mock()
            sender.send_text.return_value.status = 'sent'
            cfg = {'wechat': {'bgSend': bg}}
            self.assertEqual(daemon._send_reply(sender, 'Target', {'reply': 'hello'}, config=cfg), 'sent')
            self.assertEqual(sender.send_text.call_args.kwargs['submit_method'], method)
        self.assertEqual(settings.text_method({'wechat': {'backgroundSend': False}}), 'mouse')
        self.assertGreater(settings.readback_seconds({}), 0)
        self.assertEqual(settings.readback_seconds({'wechat': {'bgSend': {'verify': False}}}), 0)

    def test_disabled_restore_does_not_show_or_click_a_hidden_window(self):
        view = mock.Mock()
        view.is_visible.return_value = False
        with (
            mock.patch.object(x11, '_gdk_window', return_value=view),
            mock.patch.object(
                settings, 'load_config', return_value={'wechat': {'bgSend': {'unhideWindow': False}}}
            ),
        ):
            with self.assertRaises(x11.X11WindowError) as exc:
                x11.X11WindowController().activate(x11.WindowInfo(2, 3, 'Fixture', (0, 0, 20, 20)))
            self.assertEqual(exc.exception.code, 'window_restore_disabled')
            view.show.assert_not_called()
            view.focus.assert_not_called()

    def test_utf8_and_multiple_account_guard_do_not_weaken_identity_checks(self):
        self.assertEqual(settings.clean_bubbles(['鲸🐳\x00\ud800', 'ok'], {}), ['鲸🐳', 'ok'])
        with self.assertRaises(ValueError):
            settings.clean_bubbles(['a\ud800b'], {'wechat': {'bgSend': {'stripUnencodable': False}}})
        self.assertFalse(settings.unbound_account_allowed({}, 2))
        self.assertTrue(settings.unbound_account_allowed({'wechat': {'accountGuard': False}}, 2))
        self.assertTrue(settings.unbound_account_allowed({}, 1))

    def test_pat_requires_one_semantic_action_and_unchanged_private_target(self):
        app = mock.Mock()
        app.get_process_id.return_value = 19
        view = AtspiWechat()
        frame = SimpleNamespace(
            application=app,
            title='Target',
            message_list=object(),
            input_node=object(),
            frame_bounds=(0, 0, 100, 100),
        )
        avatar = mock.Mock()
        row = NodeRef((0,), avatar, 'image', 'Target')
        with (
            mock.patch.object(view, 'nodes', return_value=frame),
            mock.patch('bridge_linux.atspi._walk', return_value=[row]) as walk,
            mock.patch('bridge_linux.atspi._bounds', return_value=(1, 2, 16, 16)),
            mock.patch('bridge_linux.atspi._clear', return_value=True),
            mock.patch('bridge_linux.atspi._action_names', return_value=('click',)) as names,
            mock.patch('bridge_linux.atspi._action', return_value=avatar),
        ):
            with self.assertRaises(AtspiBridgeError):
                view.pat_contact('Target', can_submit=lambda: True)
            names.return_value = ('click', '拍一拍')
            with self.assertRaises(AtspiBridgeError):
                view.pat_contact('Target', can_submit=lambda: False)
            walk.return_value = [row, row]
            with self.assertRaises(AtspiBridgeError):
                view.pat_contact('Target', can_submit=lambda: True)
            avatar.do_action.assert_not_called()
            walk.return_value = [row]
            avatar.do_action.return_value = True
            self.assertTrue(view.pat_contact('Target', can_submit=lambda: True))
            avatar.do_action.assert_called_once_with(1)

    def test_pat_replies_only_when_authorized_no_groups_no_duplicate(self):
        sender, navigator, ack = mock.Mock(), mock.Mock(), mock.Mock()
        sender.pat_contact.return_value = True
        target = SimpleNamespace(chat_type='private', stable_id='one', title='Target')
        result = {'pat': True, 'patId': 'pat-sample-1'}
        archive = {'items': {}}
        with mock.patch.object(daemon, '_post', ack), mock.patch.object(daemon, 'write_outbox'):

            def run(allowed=True):
                return daemon._handle_pat(
                    result,
                    target,
                    sender,
                    navigator,
                    allowed,
                    lambda: True,
                    archive,
                    'fixture',
                    'id1',
                    'fixture',
                )

            run(False)
            target.chat_type = 'group'
            run()
            sender.pat_contact.assert_not_called()
            target.chat_type = 'private'
            run()
            run()
            sender.pat_contact.assert_called_once()
            self.assertEqual(ack.call_args.args[0], '/api/pat/ack')
