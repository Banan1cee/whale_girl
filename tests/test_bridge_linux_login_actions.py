import unittest
from unittest import mock

from bridge_linux.atspi import AtspiBridgeError, NodeRef
from bridge_linux.login import _qr_control, _qr_region, login_status


def node(name, role='push button', path=(0, 1)):
    value = mock.Mock()
    value.visible = True
    value.bounds = (120, 160, 100, 30)
    return NodeRef(path, value, role, name)


class LoginActionsTests(unittest.TestCase):
    def setUp(self):
        self.session = mock.Mock()
        self.session.status.return_value.state = 'running'
        self.client = mock.Mock()
        self.client.inspect.return_value = {'ok': False, 'reason': 'chat_view_not_ready'}
        self.client.find_application.return_value.get_process_id.return_value = 123
        self.items = [node('登录'), node('切换账号', path=(0, 2))]
        for target, value in [
            ('wechat_pids', [123]), ('_walk', self.items),
        ]:
            patcher = mock.patch('bridge_linux.login.' + target, return_value=value, create=True)
            patcher.start()
            self.addCleanup(patcher.stop)
        for target, effect in [('_visible', lambda n: n.visible), ('_bounds', lambda n: n.bounds)]:
            patcher = mock.patch('bridge_linux.login.' + target, side_effect=effect, create=True)
            patcher.start()
            self.addCleanup(patcher.stop)

    def test_remembered_account_requires_login_instead_of_scan(self):
        result = login_status(self.session, self.client).as_dict()
        self.assertEqual(result['status'], 'awaiting_login')
        self.assertEqual(result['availableActions'], ['continue', 'show-qr'])

    def test_status_only_queries_visibility_for_login_candidates(self):
        self.items[:0] = [node('', 'panel'), node('帮助', 'label'), node('其他操作')]
        with mock.patch('bridge_linux.login._visible', return_value=True) as visible:
            result = login_status(self.session, self.client)
        self.assertEqual(result.status, 'awaiting_login')
        self.assertFalse(result.automaticSend)
        self.assertEqual(visible.call_args_list, [mock.call(item.node) for item in self.items[-2:]])

    def test_status_rechecks_candidates_and_honours_visible_shell_first(self):
        navigation = node(' Navigation ', 'tool bar')
        conversations = node('CHATS', 'list')
        network = node(' Network Disconnected ', 'label')
        self.items[:] = [navigation, conversations, network, node('Confirm on your phone', 'label')]
        self.assertEqual(login_status(self.session, self.client).reason, 'conversation_list_ready')
        conversations.node.visible = False
        self.assertEqual(login_status(self.session, self.client).reason, 'login_network_unavailable')
        network.node.visible = False
        self.assertEqual(login_status(self.session, self.client).status, 'awaiting_phone')

    def test_status_filter_does_not_drop_window_geometry_for_operations(self):
        from bridge_linux.login import _login_nodes
        frame = node('', 'frame', (0,))
        self.items.insert(0, frame)
        self.assertEqual(login_status(self.session, self.client).status, 'awaiting_login')
        self.assertIn(frame, _login_nodes(self.client, 123))
        frame.node.visible = False
        self.assertNotIn(frame, _login_nodes(self.client, 123))

    def test_hidden_phone_and_network_pages_do_not_override_visible_login(self):
        for label in ['需在手机上完成登录', '网络连接已断开']:
            hidden = node(label, 'label')
            hidden.node.visible = False
            self.items.append(hidden)
        self.assertEqual(login_status(self.session, self.client).status, 'awaiting_login')

    def test_visible_phone_confirmation_and_network_error_are_distinct(self):
        self.items[:] = [node('需在手机上完成登录', 'label')]
        self.assertEqual(login_status(self.session, self.client).status, 'awaiting_phone')
        self.items[:] = [node('网络连接已断开', 'label')]
        self.assertEqual(login_status(self.session, self.client).reason, 'login_network_unavailable')

    def test_only_visible_qr_is_reported_as_scan(self):
        self.items[:] = [node('二维码', 'image')]
        self.assertEqual(login_status(self.session, self.client).status, 'awaiting_scan')
        self.items.clear()
        self.assertEqual(login_status(self.session, self.client).status, 'verification_required')

    def test_qr_capture_requires_the_scan_hint_and_one_exact_control(self):
        self.items[:] = [node('扫码登录', 'label')]
        self.assertIsNone(_qr_control(self.items))
        self.items[:] = [node('二维码', 'push button')]
        self.assertIsNone(_qr_control(self.items))
        self.items.append(node('扫码登录', 'label', path=(0, 3)))
        self.assertEqual(_qr_control(self.items).name, '二维码')
        self.items[:] = [node('二维码', 'image'), node('扫码登录', 'label', path=(0, 3))]
        self.assertEqual(_qr_control(self.items).role, 'image')
        self.items.append(node('二维码', 'image', path=(0, 4)))
        self.assertIsNone(_qr_control(self.items))

    def test_qr_region_maps_only_the_authorized_control(self):
        frame = node('微信', 'frame', (0,))
        frame.node.bounds = (580, 260, 280, 380)
        qr = node('二维码', 'image', (0, 1))
        qr.node.bounds = (652, 345, 136, 136)
        hint = node('扫码登录', 'label', (0, 2))
        self.items[:] = [frame, qr, hint]
        with mock.patch('bridge_linux.login._bounds', side_effect=lambda item: item.bounds):
            self.assertEqual(_qr_region(self.items, (580, 260, 280, 380)),
                             (652, 345, 136, 136))

    def test_logged_in_without_open_chat_does_not_enable_sending(self):
        self.items[:] = [node('导航', 'tool bar'), node('会话', 'list')]
        result = login_status(self.session, self.client)
        self.assertEqual(result.status, 'logged_in')
        self.assertEqual(result.reason, 'conversation_list_ready')
        self.assertFalse(result.automaticSend)
        self.assertEqual(result.availableActions, ())
        self.items.pop()
        self.assertEqual(login_status(self.session, self.client).status, 'verification_required')

    def test_login_click_maps_geometry_and_checks_foreground(self):
        from bridge_linux.login import login_action
        frame = node('微信', 'frame', (0,))
        frame.node.bounds = (100, 100, 280, 380)
        self.items.insert(0, frame)
        with mock.patch('bridge_linux.login.X11WindowController') as factory, \
             mock.patch('bridge_linux.login._mouse_click', return_value=True) as click:
            factory.return_value.assert_foreground = mock.Mock()
            window = factory.return_value.activate.return_value
            window.bounds = (200, 200, 560, 760)
            result = login_action(self.session, 'continue', self.client)
        click.assert_called_once_with((240, 320, 200, 60))
        factory.return_value.find_main_window.assert_called_once_with(123)
        factory.return_value.assert_foreground.assert_called_once_with(window)
        self.assertEqual(result['operation'], 'continue')

    def test_ambiguous_buttons_wrong_pid_or_chat_view_refuse_click(self):
        from bridge_linux.login import login_action
        with mock.patch('bridge_linux.login._mouse_click') as click:
            self.items.append(node('登录', path=(0, 3)))
            with self.assertRaises(AtspiBridgeError):
                login_action(self.session, 'continue', self.client)
            self.items.pop()
            self.client.find_application.return_value.get_process_id.return_value = 456
            with self.assertRaises(AtspiBridgeError):
                login_action(self.session, 'continue', self.client)
            self.client.find_application.return_value.get_process_id.return_value = 123
            self.client.inspect.return_value = {'ok': True}
            with self.assertRaises(AtspiBridgeError):
                login_action(self.session, 'continue', self.client)
        click.assert_not_called()

    def test_unknown_action_is_refused(self):
        from bridge_linux.login import login_action
        with self.assertRaises(AtspiBridgeError):
            login_action(self.session, 'send', self.client)

    def test_login_completed_during_activation_refuses_input(self):
        from bridge_linux.login import login_action
        self.client.inspect.side_effect = [
            {'ok': False, 'reason': 'chat_view_not_ready'}, {'ok': True},
        ]
        with mock.patch('bridge_linux.login.X11WindowController'), \
             mock.patch('bridge_linux.login._mouse_click') as click:
            with self.assertRaises(AtspiBridgeError) as raised:
                login_action(self.session, 'continue', self.client)
        self.assertEqual(raised.exception.code, 'login_action_unavailable')
        click.assert_not_called()
