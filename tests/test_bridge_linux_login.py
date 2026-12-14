import unittest
from unittest import mock

from bridge_linux.atspi import AtspiBridgeError, _walk
from bridge_linux.login import (
    LoginSnapshot,
    _capture_qr_payload,
    _qr_crop,
    capture_login_qr,
    login_status,
)


class LoginQrTests(unittest.TestCase):
    def test_new_atspi_button_name_keeps_remembered_login_available(self):
        session, client = mock.Mock(), mock.Mock()
        session.status.return_value.state = 'running'
        client.inspect.return_value = {'ok': False, 'reason': 'chat_view_not_ready'}
        button = mock.Mock()
        button.get_role_name.return_value = 'button'
        button.get_name.return_value = '登录'
        button.get_child_count.return_value = 0
        with mock.patch('bridge_linux.login.wechat_pids', return_value=[123]), \
             mock.patch('bridge_linux.login._login_nodes', return_value=list(_walk(button))):
            result = login_status(session, client)
        self.assertEqual(result.status, 'awaiting_login')
        self.assertIn('continue', result.availableActions)

    def test_logged_in_chat_qr_cannot_be_exposed_as_login_qr(self):
        session = mock.Mock()
        session.status.return_value.state = 'running'
        with mock.patch('bridge_linux.login.login_status', return_value=LoginSnapshot('logged_in', 'conversation_list_ready')):
            with self.assertRaises(AtspiBridgeError) as raised:
                capture_login_qr(session)
        self.assertEqual(raised.exception.code, 'qr_not_visible')

    def test_phone_confirmation_is_a_wait_state_not_a_process_failure(self):
        session, client = mock.Mock(), mock.Mock()
        session.status.return_value.state = 'running'
        client.inspect.return_value = {'ok': False, 'reason': 'chat_view_not_ready'}
        with mock.patch('bridge_linux.login.wechat_pids', return_value=[123]), \
             mock.patch('bridge_linux.login._login_nodes') as walk:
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

    def test_capture_retries_a_stale_frame_before_accepting_qr(self):
        stale = mock.MagicMock()
        stale.shape = (136, 136, 3)
        fresh = mock.MagicMock()
        fresh.shape = (136, 136, 3)
        cv2 = mock.Mock()
        cv2.QRCodeDetector.return_value.detect.side_effect = [
            (False, None),
            (False, None),
            (False, None),
            (True, [[[20, 20], [120, 20], [120, 120], [20, 120]]]),
        ]
        capture = mock.Mock(side_effect=[stale, fresh])
        self.assertIs(_capture_qr_payload(capture, cv2, attempts=2, delay=0),
                      fresh.__getitem__.return_value)
        self.assertEqual(capture.call_count, 2)

    def test_detector_miss_retries_with_white_padding_without_returning_padding(self):
        frame = mock.MagicMock()
        frame.shape = (136, 136, 3)
        padded = mock.MagicMock()
        cv2 = mock.Mock()
        cv2.copyMakeBorder.return_value = padded
        cv2.QRCodeDetector.return_value.detect.side_effect = [
            (False, None),
            (True, [[[36, 36], [136, 36], [136, 136], [36, 136]]]),
        ]
        self.assertIs(_capture_qr_payload(lambda: frame, cv2, attempts=1, delay=0),
                      frame.__getitem__.return_value)
        cv2.copyMakeBorder.assert_called_once()

    def test_detector_miss_retries_with_nearest_scaled_padded_frame(self):
        frame = mock.MagicMock()
        frame.shape = (136, 136, 3)
        padded = mock.MagicMock()
        scaled = mock.MagicMock()
        cv2 = mock.Mock()
        cv2.copyMakeBorder.return_value = padded
        cv2.resize.return_value = scaled
        cv2.QRCodeDetector.return_value.detect.side_effect = [
            (False, None),
            (False, None),
            (True, [[[72, 72], [272, 72], [272, 272], [72, 272]]]),
        ]
        self.assertIs(_capture_qr_payload(lambda: frame, cv2, attempts=1, delay=0),
                      frame.__getitem__.return_value)
        cv2.resize.assert_called_once_with(
            padded,
            None,
            fx=2,
            fy=2,
            interpolation=cv2.INTER_NEAREST,
        )

    def test_all_detector_variants_must_fail_closed(self):
        frame = mock.MagicMock()
        frame.shape = (136, 136, 3)
        cv2 = mock.Mock()
        cv2.copyMakeBorder.return_value = mock.MagicMock()
        cv2.resize.return_value = mock.MagicMock()
        cv2.QRCodeDetector.return_value.detect.return_value = (False, None)
        with self.assertRaises(AtspiBridgeError) as raised:
            _capture_qr_payload(lambda: frame, cv2, attempts=1, delay=0)
        self.assertEqual(raised.exception.code, "qr_not_visible")
