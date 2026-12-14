import unittest
from unittest import mock

from bridge_linux.atspi import AtspiBridgeError
from bridge_linux.login import _qr_crop, login_status


class LoginQrTests(unittest.TestCase):
    def test_phone_confirmation_is_a_wait_state_not_a_process_failure(self):
        session, client = mock.Mock(), mock.Mock()
        session.status.return_value.state = 'running'
        client.inspect.return_value = {'ok': False, 'reason': 'chat_view_not_ready'}
        with mock.patch('bridge_linux.login.wechat_pids', return_value=[123]), \
             mock.patch('bridge_linux.atspi._walk', return_value=[mock.Mock(name='unused')]) as walk:
            node = mock.Mock()
            node.name = 'Confirm on your phone'
            walk.return_value = [node]
            result = login_status(session, client)
        self.assertEqual(result.status, 'awaiting_phone')

    def test_detect_uses_boolean_and_points_then_crops_only_qr(self):
        frame = mock.MagicMock()
        frame.shape = (900, 1440, 3)
        cv2 = mock.Mock()
        cv2.QRCodeDetector.return_value.detect.return_value = (
            True, [[[100, 200], [300, 200], [300, 400], [100, 400]]],
        )
        self.assertIs(_qr_crop(frame, cv2), frame.__getitem__.return_value)
        frame.__getitem__.assert_called_once_with((slice(188, 412), slice(88, 312)))

    def test_missing_qr_does_not_return_desktop_capture(self):
        cv2 = mock.Mock()
        cv2.QRCodeDetector.return_value.detect.return_value = (False, None)
        with self.assertRaises(AtspiBridgeError) as raised:
            _qr_crop(mock.Mock(), cv2)
        self.assertEqual(raised.exception.code, "qr_not_visible")
