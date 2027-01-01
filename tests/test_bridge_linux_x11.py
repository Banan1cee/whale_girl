import unittest
from unittest import mock

from bridge_linux import x11
from bridge_linux.x11 import X11WindowController, X11WindowError, map_atspi_bounds


class BridgeLinuxX11Tests(unittest.TestCase):
    def test_atspi_bounds_are_mapped_to_scaled_physical_window(self):
        mapped = map_atspi_bounds(
            (50, 32, 610, 464),
            (591, 450, 48, 29),
            (134, 78, 1176, 962),
        )
        self.assertEqual(mapped, (1177, 945, 93, 60))

    def test_non_uniform_scale_is_rejected(self):
        with self.assertRaises(X11WindowError) as caught:
            map_atspi_bounds(
                (50, 32, 610, 464),
                (591, 450, 48, 29),
                (134, 78, 1176, 800),
            )
        self.assertEqual(caught.exception.code, "coordinate_scale_mismatch")

    def test_mapped_button_must_remain_inside_physical_window(self):
        with self.assertRaises(X11WindowError) as caught:
            map_atspi_bounds(
                (50, 32, 610, 464),
                (650, 450, 48, 29),
                (134, 78, 1176, 962),
            )
        self.assertEqual(caught.exception.code, "coordinate_outside_window")

    def test_find_main_window_filters_by_pid_and_title(self):
        controller = X11WindowController()
        with mock.patch.object(x11, "client_window_ids", return_value=(1, 2)), \
             mock.patch.object(
                 x11,
                 "window_info",
                 side_effect=[
                     x11.WindowInfo(1, 100, "微信", (0, 0, 100, 100)),
                     x11.WindowInfo(2, 200, "微信", (0, 0, 100, 100)),
                 ],
             ):
            self.assertEqual(controller.find_main_window(200, "微信").xid, 2)

    def test_activate_requires_matching_active_xid(self):
        controller = X11WindowController()
        info = x11.WindowInfo(55, 200, "微信", (10, 20, 300, 400))
        fake_window = mock.Mock()
        with mock.patch.object(x11, "_gdk_window", return_value=fake_window), \
             mock.patch.object(x11, "active_xid", side_effect=[44, 44, 55]), \
             mock.patch.object(x11, "window_info", return_value=info):
            self.assertEqual(controller.activate(info, timeout=0.2), info)
        fake_window.show.assert_called_once()
        fake_window.raise_.assert_called_once()
        fake_window.focus.assert_called_once()

    def test_weixin_main_window_accepts_chat_title_but_requires_pid(self):
        with mock.patch.object(x11, 'client_window_ids', return_value=(1, 2)), mock.patch.object(
            x11, 'window_info', side_effect=[
                x11.WindowInfo(1, 100, 'Weixin', (0, 0, 100, 100)),
                x11.WindowInfo(2, 200, 'Weixin', (0, 0, 100, 100)),
            ]
        ):
            self.assertEqual(X11WindowController().find_main_window(200, 'File Transfer').xid, 2)

    def test_weixin_window_requires_unique_scaled_frame_match(self):
        windows = [x11.WindowInfo(1, 200, "Weixin", (439, 229, 560, 440)), x11.WindowInfo(2, 200, "Weixin", (0, 86, 1440, 814))]
        with mock.patch.object(x11, "client_window_ids", return_value=(1, 2)), mock.patch.object(x11, "window_info", side_effect=lambda i: windows[i-1]):
            self.assertEqual(X11WindowController().find_main_window(200, "File Transfer", frame_bounds=(0,43,722,408)).xid, 2)
            with self.assertRaises(X11WindowError):
                X11WindowController().find_main_window(200, "File Transfer", frame_bounds=(20,20,300,300))
            windows[0] = x11.WindowInfo(1, 200, "Weixin", (0,86,1440,814))
            with self.assertRaises(X11WindowError):
                X11WindowController().find_main_window(200, "File Transfer", frame_bounds=(0,43,722,408))

    def test_two_weixin_windows_are_rejected(self):
        with mock.patch.object(x11, 'client_window_ids', return_value=(1, 2)), mock.patch.object(
            x11, 'window_info', side_effect=[
                x11.WindowInfo(1, 200, 'Weixin', (0, 0, 100, 100)),
                x11.WindowInfo(2, 200, 'Weixin', (0, 0, 100, 100)),
            ]
        ):
            with self.assertRaises(X11WindowError) as caught:
                X11WindowController().find_main_window(200, 'File Transfer')
            self.assertEqual(caught.exception.code, 'main_window_ambiguous')

    def test_stale_geometry_is_rejected_before_click(self):
        window = x11.WindowInfo(1, 200, 'Weixin', (0, 0, 800, 600))
        moved = x11.WindowInfo(1, 200, 'Weixin', (900, 0, 800, 600))
        with mock.patch.object(x11, 'active_xid', return_value=1), \
             mock.patch.object(x11, 'window_info', return_value=moved):
            with self.assertRaises(X11WindowError) as error:
                X11WindowController().assert_foreground(window)
        self.assertEqual(error.exception.code, 'window_changed')


if __name__ == "__main__":
    unittest.main()
