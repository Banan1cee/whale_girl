#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""独立 OCR 小工具：给朋友圈评论框找「发送」按钮用。

为什么要单独起进程：在桥接进程里（已经 import 过 wechatauto / uiautomation）
调 winrt 的 OcrEngine 会一直卡到超时；新开一个干净的解释器只做截图 + OCR，
几秒就能出结果。

用法：传入 --png 从标准输入读图，或传入 left top right bottom 截取发送按钮。
输出：一行 JSON 数组：[{"text":"发送","x":..,"y":..,"w":..,"h":..}, ...]
坐标是相对截图左上角的像素。
"""
import asyncio
import io
import json
import sys


def _line_boxes(source):
    lines = []
    for line in source:
        text = ''.join(line.text.split())
        # WinRT IVectorView 不接受负下标，先转成普通列表再读末词。
        words = list(line.words)
        if not text or not words:
            continue
        boxes = [w.bounding_rect for w in words]
        x = min(r.x for r in boxes)
        y = min(r.y for r in boxes)
        right = max(r.x + r.width for r in boxes)
        bottom = max(r.y + r.height for r in boxes)
        row = {'text': text, 'x': int(x), 'y': int(y),
               'w': int(right - x), 'h': int(bottom - y)}
        # 末词可以是一位窄数字。只传字数与字框，不重复传正文。
        word, rect = words[-1], boxes[-1]
        last = ''.join(word.text.split())
        if last and text.endswith(last):
            row['last'] = [len(last), int(rect.x), int(rect.y), int(rect.width), int(rect.height)]
        lines.append(row)
    return lines


async def _run(png):
    from winrt.windows.media.ocr import OcrEngine
    from winrt.windows.graphics.imaging import BitmapDecoder
    from winrt.windows.storage.streams import DataWriter, InMemoryRandomAccessStream

    stream = InMemoryRandomAccessStream()
    try:
        writer = DataWriter(stream)
        try:
            writer.write_bytes(png)
            await writer.store_async()
            writer.detach_stream()
        finally:
            writer.close()
        stream.seek(0)
        decoder = await BitmapDecoder.create_async(stream)
        bitmap = await decoder.get_software_bitmap_async()
        try:
            engine = OcrEngine.try_create_from_user_profile_languages()
            if engine is None:
                raise RuntimeError('OCR language unavailable')
            result = await engine.recognize_async(bitmap)
            return _line_boxes(result.lines)
        finally:
            bitmap.close()
    finally:
        stream.close()


def main():
    if sys.argv[1:] == ['--png']:
        png = sys.stdin.buffer.read()
    elif len(sys.argv) == 5:
        from PIL import ImageGrab
        box = tuple(int(float(v)) for v in sys.argv[1:])
        buf = io.BytesIO()
        ImageGrab.grab(bbox=box).save(buf, format='PNG')
        png = buf.getvalue()
    else:
        return 1
    lines = asyncio.run(asyncio.wait_for(_run(png), timeout=20))
    print(json.dumps(lines))
    return 0


if __name__ == '__main__':
    sys.exit(main())
