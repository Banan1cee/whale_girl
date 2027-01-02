"""隔离 WinRT OCR，避免 UIA 线程中的原生阻塞绕过 asyncio 的超时。"""
import io
import json
import subprocess
import sys
from pathlib import Path


class MomentsOCRError(RuntimeError):
    pass


class MomentsOCR:
    @staticmethod
    def recognize(image, *, timeout=30, last_word=False):
        from wechatauto.param import WxParam
        if not getattr(WxParam, 'ENABLE_OCR', True):
            return []

        try:
            png = io.BytesIO()
            image.save(png, format='PNG')
            helper = Path(__file__).resolve().with_name('moments_ocr_cli.py')
            # run 超时会终止并等待子进程。管道中可能有朋友圈正文，不能写日志或落盘。
            result = subprocess.run(
                [sys.executable, '-B', *(['-s'] if sys.platform == 'win32' and sys.flags.isolated else []),
                 str(helper), '--png'],
                input=png.getvalue(), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                timeout=min(30, timeout), creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
            if result.returncode:
                raise MomentsOCRError('OCR worker failed')
            rows = json.loads(result.stdout)
            if not isinstance(rows, list):
                raise ValueError
            lines = []
            for row in rows:
                x, y, w, h = (int(row[k]) for k in ('x', 'y', 'w', 'h'))
                if not (isinstance(row['text'], str) and 0 <= x < x+w <= image.width
                        and 0 <= y < y+h <= image.height):
                    raise ValueError
                line = (row['text'], x, y, w, h)
                if last_word and 'last' in row:
                    n, left, top, width, height = map(int, row['last'])
                    if not (0 < n <= len(row['text']) and x <= left < left+width <= x+w
                            and y <= top < top+height <= y+h):
                        raise ValueError
                    line += ((n, left, top, width, height),)
                lines.append(line)
            return lines
        except Exception:
            raise MomentsOCRError('Moments OCR failed') from None
