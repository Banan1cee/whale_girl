import importlib.util
import tempfile
import unittest
from pathlib import Path

import numpy as np
from PIL import Image


ROOT = Path(__file__).resolve().parents[1]
_SPEC = importlib.util.spec_from_file_location(
    "whale_cv2_compat", ROOT / "bridge" / "compat" / "cv2" / "__init__.py")
cv2 = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(cv2)


class ConstantsTest(unittest.TestCase):
    def test_pyscreeze_uses_pillow_for_the_subset(self):
        # PyScreeze 1.0.1 在导入阶段比较版本字符串。不能声称支持完整的 OpenCV 定位接口。
        self.assertLess(cv2.__version__, '3')
        runtime = ROOT / 'runtime/python/Lib/site-packages/cv2/__init__.py'
        if runtime.exists():
            self.assertEqual(runtime.read_bytes(), Path(_SPEC.origin).read_bytes())

    def test_constants_match_opencv_values(self):
        self.assertEqual(cv2.INTER_AREA, 3)
        self.assertEqual(cv2.COLOR_RGB2GRAY, 7)
        self.assertEqual(cv2.TM_CCOEFF_NORMED, 5)


class ImageIoTest(unittest.TestCase):
    def test_imread_returns_bgr_uint8_and_missing_file_returns_none(self):
        rgb = np.array([
            [[10, 20, 30], [40, 50, 60]],
            [[70, 80, 90], [100, 110, 120]],
        ], dtype=np.uint8)
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "pixel.png"
            Image.fromarray(rgb).save(path)

            loaded = cv2.imread(path)

            self.assertIsNotNone(loaded)
            self.assertEqual(loaded.shape, (2, 2, 3))
            self.assertEqual(loaded.dtype, np.uint8)
            self.assertTrue(loaded.flags.c_contiguous)
            np.testing.assert_array_equal(loaded, rgb[..., ::-1])
            self.assertIsNone(cv2.imread(Path(directory) / "missing.png"))


class ColorConversionTest(unittest.TestCase):
    def test_cvt_color_matches_fixed_point_gray_formula(self):
        rgb = np.array([[
            [255, 0, 0],
            [0, 255, 0],
            [0, 0, 255],
            [12, 34, 56],
        ]], dtype=np.uint8)

        gray = cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY)

        self.assertEqual(gray.shape, (1, 4))
        self.assertEqual(gray.dtype, np.uint8)
        self.assertTrue(gray.flags.c_contiguous)
        np.testing.assert_array_equal(gray, np.array([[76, 150, 29, 30]], dtype=np.uint8))

    def test_cvt_color_accepts_non_contiguous_input(self):
        base = np.empty((6, 8, 3), dtype=np.uint8)
        base[..., 0] = np.arange(48, dtype=np.uint8).reshape(6, 8)
        base[..., 1] = 100
        base[..., 2] = 200
        view = base[::2, ::2, :]

        result = cv2.cvtColor(view, cv2.COLOR_RGB2GRAY)

        self.assertFalse(view.flags.c_contiguous)
        self.assertTrue(result.flags.c_contiguous)
        np.testing.assert_array_equal(
            result, cv2.cvtColor(np.ascontiguousarray(view), cv2.COLOR_RGB2GRAY))


class ResizeTest(unittest.TestCase):
    def test_resize_supports_dsize_scale_array_shapes_and_contiguous_output(self):
        gray_base = (np.arange(12 * 18, dtype=np.uint32) % 256).astype(np.uint8).reshape(12, 18)
        gray = gray_base[::2, ::2]  # 6x9, non-contiguous
        self.assertFalse(gray.flags.c_contiguous)

        by_size = cv2.resize(gray, (4, 3), interpolation=cv2.INTER_AREA)
        by_scale = cv2.resize(gray, None, fx=2.0, fy=0.5, interpolation=cv2.INTER_AREA)
        one_pixel = cv2.resize(gray, (1, 1), interpolation=cv2.INTER_AREA)

        self.assertEqual(by_size.shape, (3, 4))
        self.assertEqual(by_size.dtype, np.uint8)
        self.assertTrue(by_size.flags.c_contiguous)
        self.assertEqual(by_scale.shape, (3, 18))
        self.assertEqual(by_scale.dtype, np.uint8)
        self.assertTrue(by_scale.flags.c_contiguous)
        self.assertEqual(one_pixel.shape, (1, 1))

        color_base = (np.arange(12 * 18 * 3, dtype=np.uint32) % 256).astype(np.uint8).reshape(12, 18, 3)
        color = color_base[::2, ::2, :]
        color_out = cv2.resize(color, (4, 3), interpolation=cv2.INTER_AREA)
        color_scaled = cv2.resize(color, None, fx=1.0, fy=1.0, interpolation=cv2.INTER_AREA)

        self.assertEqual(color_out.shape, (3, 4, 3))
        self.assertEqual(color_out.dtype, np.uint8)
        self.assertTrue(color_out.flags.c_contiguous)
        self.assertEqual(color_scaled.shape, (6, 9, 3))
        self.assertTrue(color_scaled.flags.c_contiguous)
        np.testing.assert_array_equal(
            color_scaled, np.ascontiguousarray(color))

    def test_resize_uses_area_average_when_shrinking_and_smooth_filter_when_growing(self):
        square = np.array([[0, 100], [100, 200]], dtype=np.uint8)
        shrunk = cv2.resize(square, (1, 1), interpolation=cv2.INTER_AREA)
        self.assertEqual(int(shrunk[0, 0]), 100)

        line = np.array([[0, 200]], dtype=np.uint8)
        grown = cv2.resize(line, (4, 1), interpolation=cv2.INTER_AREA)
        np.testing.assert_array_equal(
            grown, np.array([[0, 50, 150, 200]], dtype=np.uint8))

    def test_resize_rejects_missing_or_invalid_dimensions(self):
        source = np.zeros((2, 2), dtype=np.uint8)
        with self.assertRaises(ValueError):
            cv2.resize(source, None)
        with self.assertRaises(ValueError):
            cv2.resize(source, (0, 0))
        with self.assertRaises(ValueError):
            cv2.resize(source, (2, 0))


class TemplateMatchTest(unittest.TestCase):
    def test_match_template_fixed_benchmark_and_minmax_coordinates(self):
        image = np.array([
            [10, 20, 30, 40, 50],
            [15, 35, 25, 55, 45],
            [20, 10, 40, 30, 60],
            [25, 45, 15, 35, 55],
        ], dtype=np.uint8)
        template = np.array([
            [35, 25, 55],
            [10, 40, 30],
        ], dtype=np.uint8)
        expected = np.array([
            [0.58473516, -0.013349164, 0.7297888],
            [-0.15740542, 1.0, -0.15735915],
            [0.58285165, -0.5590618, 0.81082475],
        ], dtype=np.float32)

        result = cv2.matchTemplate(image, template, cv2.TM_CCOEFF_NORMED)

        self.assertEqual(result.shape, (3, 3))
        self.assertEqual(result.dtype, np.float32)
        self.assertTrue(result.flags.c_contiguous)
        np.testing.assert_allclose(result, expected, rtol=0, atol=2e-6)

        min_value, max_value, min_loc, max_loc = cv2.minMaxLoc(result)
        self.assertAlmostEqual(min_value, -0.5590618, delta=2e-6)
        self.assertAlmostEqual(max_value, 1.0, delta=2e-6)
        self.assertEqual(min_loc, (1, 2))
        self.assertEqual(max_loc, (1, 1))

    def test_match_template_accepts_non_contiguous_inputs(self):
        image_base = (np.arange(20 * 24, dtype=np.uint32) % 256).astype(np.uint8).reshape(20, 24)
        template_base = ((np.arange(8 * 10, dtype=np.uint32) * 7 + 13) % 256).astype(np.uint8).reshape(8, 10)
        image = image_base[::2, ::2]
        template = template_base[::2, ::2]

        result = cv2.matchTemplate(image, template, cv2.TM_CCOEFF_NORMED)
        expected = cv2.matchTemplate(
            np.ascontiguousarray(image), np.ascontiguousarray(template), cv2.TM_CCOEFF_NORMED)

        self.assertFalse(image.flags.c_contiguous)
        self.assertFalse(template.flags.c_contiguous)
        self.assertEqual(result.shape, (7, 8))
        self.assertEqual(result.dtype, np.float32)
        self.assertTrue(result.flags.c_contiguous)
        np.testing.assert_allclose(result, expected, rtol=0, atol=1e-6)

    def test_match_template_constant_template_returns_ones(self):
        image = (np.arange(8 * 10, dtype=np.uint32) % 256).astype(np.uint8).reshape(8, 10)
        for value in (0, 123, 255):
            with self.subTest(value=value):
                template = np.full((3, 4), value, dtype=np.uint8)
                result = cv2.matchTemplate(image, template, cv2.TM_CCOEFF_NORMED)
                self.assertEqual(result.shape, (6, 7))
                self.assertEqual(result.dtype, np.float32)
                np.testing.assert_array_equal(result, np.ones((6, 7), dtype=np.float32))

    def test_match_template_supports_three_channel_bgr_arrays(self):
        image = (np.arange(4 * 5 * 3, dtype=np.uint8) * 7 + 11).reshape(4, 5, 3)
        template = np.array([
            [[1, 10, 50], [2, 20, 60]],
            [[3, 30, 70], [4, 40, 80]],
        ], dtype=np.uint8)
        expected = np.array([
            [0.8250526, 0.8250526, 0.8250526, 0.8250526],
            [0.14081043, -0.50118804, -0.7049287, -0.7049287],
            [-0.53280544, 0.0757398, 0.8250526, 0.8250526],
        ], dtype=np.float32)

        result = cv2.matchTemplate(image, template, cv2.TM_CCOEFF_NORMED)
        reversed_bgr = cv2.matchTemplate(image[..., ::-1], template[..., ::-1],
                                         cv2.TM_CCOEFF_NORMED)
        view_result = cv2.matchTemplate(
            image[::2, ::2], template[:1, :1], cv2.TM_CCOEFF_NORMED)

        self.assertEqual(result.shape, (3, 4))
        self.assertEqual(result.dtype, np.float32)
        np.testing.assert_allclose(result, expected, rtol=0, atol=2e-6)
        np.testing.assert_allclose(reversed_bgr, result, rtol=0, atol=2e-6)
        self.assertEqual(view_result.shape, (2, 3))

    def test_match_template_multichannel_constant_edge_cases(self):
        image = np.arange(8 * 10 * 3, dtype=np.uint8).reshape(8, 10, 3)
        constant_channels = np.stack([
            np.full((3, 4), 10, dtype=np.uint8),
            np.full((3, 4), 20, dtype=np.uint8),
            np.full((3, 4), 30, dtype=np.uint8),
        ], axis=-1)
        result = cv2.matchTemplate(image, constant_channels, cv2.TM_CCOEFF_NORMED)
        np.testing.assert_array_equal(result, np.ones((6, 7), dtype=np.float32))

        constant_image = np.full((8, 10, 3), 77, dtype=np.uint8)
        varying_template = np.arange(3 * 4 * 3, dtype=np.uint8).reshape(3, 4, 3)
        zero = cv2.matchTemplate(constant_image, varying_template, cv2.TM_CCOEFF_NORMED)
        np.testing.assert_array_equal(zero, np.zeros((6, 7), dtype=np.float32))

    def test_match_template_constant_image_windows_return_zero(self):
        image = ((np.arange(12 * 14, dtype=np.uint32) * 37 + 11) % 256).astype(np.uint8).reshape(12, 14)
        image[2:8, 3:9] = 42
        template = np.array([
            [1, 4, 2, 8],
            [7, 3, 6, 9],
            [0, 5, 2, 1],
        ], dtype=np.uint8)

        result = cv2.matchTemplate(image, template, cv2.TM_CCOEFF_NORMED)

        self.assertTrue(np.any(result != 0.0))
        np.testing.assert_array_equal(result[2:6, 3:6], np.zeros((4, 3), dtype=np.float32))

        constant_image = np.full((8, 10), 77, dtype=np.uint8)
        constant_result = cv2.matchTemplate(constant_image, template, cv2.TM_CCOEFF_NORMED)
        self.assertEqual(constant_result.shape, (6, 7))
        self.assertEqual(constant_result.dtype, np.float32)
        np.testing.assert_array_equal(constant_result, np.zeros((6, 7), dtype=np.float32))

    def test_match_template_boundary_sizes(self):
        image = np.array([
            [1, 4, 2],
            [3, 8, 5],
            [7, 6, 9],
        ], dtype=np.uint8)

        exact = cv2.matchTemplate(image, image, cv2.TM_CCOEFF_NORMED)

        self.assertEqual(exact.shape, (1, 1))
        self.assertEqual(exact.dtype, np.float32)
        self.assertAlmostEqual(float(exact[0, 0]), 1.0, places=6)

        with self.assertRaises(ValueError):
            cv2.matchTemplate(image, np.ones((4, 4), dtype=np.uint8), cv2.TM_CCOEFF_NORMED)
        with self.assertRaises(ValueError):
            cv2.matchTemplate(np.empty((0, 3), dtype=np.uint8), image[:1, :1], cv2.TM_CCOEFF_NORMED)


class MinMaxLocTest(unittest.TestCase):
    def test_min_max_loc_returns_xy_coordinates_and_scalar_types(self):
        values = np.array([
            [5, 1, 9],
            [8, 1, 9],
            [2, 3, 4],
        ], dtype=np.float32)

        min_value, max_value, min_loc, max_loc = cv2.minMaxLoc(values)

        self.assertIsInstance(min_value, float)
        self.assertIsInstance(max_value, float)
        self.assertEqual(min_value, 1.0)
        self.assertEqual(max_value, 9.0)
        self.assertEqual(min_loc, (1, 0))
        self.assertEqual(max_loc, (2, 0))
        self.assertTrue(all(isinstance(value, int) for value in min_loc + max_loc))

    def test_min_max_loc_uses_top_left_coordinates_for_ties(self):
        values = np.full((2, 3), 7, dtype=np.float32)
        self.assertEqual(cv2.minMaxLoc(values), (7.0, 7.0, (0, 0), (0, 0)))


if __name__ == "__main__":
    unittest.main()
