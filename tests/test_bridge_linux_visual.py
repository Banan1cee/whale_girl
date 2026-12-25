import unittest

from bridge_linux.visual import bubble_direction


class VisualDirectionTests(unittest.TestCase):
    def image(self, left, right, background=30):
        width, height = 100, 40
        pixels = bytearray([background] * width * height * 3)
        for y in range(10, 30):
            for x in range(left, right):
                offset = (y * width + x) * 3
                pixels[offset:offset + 3] = bytes([100, 200, 150])
        return pixels, width, height, width * 3, 3

    def test_left_and_right_bubbles_on_light_and_dark_backgrounds(self):
        for background in (30, 245):
            self.assertEqual(bubble_direction(*self.image(5, 65, background)), "left")
            self.assertEqual(bubble_direction(*self.image(35, 95, background)), "right")

    def test_centered_timestamp_and_uniform_background_remain_unknown(self):
        self.assertEqual(bubble_direction(*self.image(40, 60)), "unknown")
        self.assertEqual(bubble_direction(*self.image(0, 0)), "unknown")

    def test_truncated_or_invalid_image_is_unknown(self):
        self.assertEqual(bubble_direction(b"", 100, 40, 300, 3), "unknown")
        self.assertEqual(bubble_direction(bytes(12000), 100, 40, 100, 3), "unknown")


if __name__ == "__main__":
    unittest.main()
