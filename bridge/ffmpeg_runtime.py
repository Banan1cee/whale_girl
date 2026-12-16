"""Resolve FFmpeg from the installed runtime or an existing system installation."""

import os
import shutil
from pathlib import Path


def find_ffmpeg(root):
    root = Path(root)
    bundled = root / "runtime" / "ffmpeg" / "bin" / "ffmpeg.exe"
    if bundled.is_file():
        return str(bundled)
    on_path = shutil.which("ffmpeg")
    if on_path:
        return on_path
    explicit = os.environ.get("IMAGEIO_FFMPEG_EXE")
    if explicit and os.path.isfile(explicit):
        return os.path.abspath(explicit)
    for directory in (
        root / "tools" / "ffmpeg" / "bin",
        *(Path(f"{drive}:/ffmpeg/bin") for drive in "CDEF"),
        Path.home() / "ffmpeg" / "bin",
        Path(os.path.expandvars(r"%LOCALAPPDATA%\Programs\ffmpeg\bin")),
        Path(r"C:\Program Files\ffmpeg\bin"),
        Path(r"D:\Program Files\ffmpeg\bin"),
    ):
        exe = directory / "ffmpeg.exe"
        if exe.is_file():
            return str(exe)
    return None


def configure_ffmpeg(root):
    exe = find_ffmpeg(root)
    if not exe:
        return None
    exe = os.path.abspath(exe)
    if os.path.basename(exe).lower() in ("ffmpeg.exe", "ffmpeg") and shutil.which("ffmpeg") != exe:
        os.environ["PATH"] = os.path.dirname(exe) + os.pathsep + os.environ.get("PATH", "")
    os.environ["IMAGEIO_FFMPEG_EXE"] = exe
    return exe
