#!/usr/bin/env python3
"""Verify the built FFmpeg 9.1 Windows runtime and its real wxgf conversion path."""

from __future__ import annotations

import argparse
from pathlib import Path
import re
import subprocess
import sys

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import verify_windows_exe as pe
import verify_wxgf_pipeline as wxgf


DEFAULT_EXE_NAME = "ffmpeg.exe"


def _run(exe: Path, *args: str, timeout: int = 30) -> str:
    try:
        proc = subprocess.run(
            [str(exe), *args],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise RuntimeError(f"无法运行 {exe}: {exc}") from exc
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout).strip().splitlines()
        tail = detail[-1] if detail else "无输出"
        raise RuntimeError(f"{' '.join(args) or '-version'} 返回 {proc.returncode}: {tail}")
    return (proc.stdout or "") + (proc.stderr or "")


def _require_tokens(output: str, tokens: tuple[str, ...], label: str) -> None:
    missing = [
        token
        for token in tokens
        if re.search(rf"(?m)(?:^|\s){re.escape(token)}(?:\s|$)", output) is None
    ]
    if missing:
        raise RuntimeError(f"{label} 缺少：{', '.join(missing)}")


def verify(exe: Path, version: str, fixtures_dir: Path, media_path: Path) -> dict[str, object]:
    info = pe.parse_pe(exe)
    if info["machine"] != "x64":
        raise RuntimeError(f"PE 架构是 {info['machine']}，需要 x64")
    unexpected = pe.validate_imports(info["imports"], pe.WINDOWS_SYSTEM_DLLS)
    if unexpected:
        raise RuntimeError("依赖非 Windows 系统 DLL：" + ", ".join(unexpected))

    output = _run(exe, "-version")
    first_line = output.splitlines()[0] if output.splitlines() else ""
    pattern = rf"^ffmpeg version {re.escape(version)}(?:\D|$)"
    if re.match(pattern, first_line) is None:
        raise RuntimeError(f"版本不符，需要 {version}，实际：{first_line}")
    for forbidden in ("--enable-gpl", "--enable-version3", "--enable-nonfree"):
        if forbidden in output:
            raise RuntimeError(f"构建启用了禁止选项：{forbidden}")

    _require_tokens(_run(exe, "-hide_banner", "-demuxers"), ("hevc", "image2"), "解复用器")
    _require_tokens(_run(exe, "-hide_banner", "-decoders"), ("hevc",), "解码器")
    _require_tokens(_run(exe, "-hide_banner", "-encoders"), ("mjpeg",), "编码器")
    _require_tokens(_run(exe, "-hide_banner", "-muxers"), ("image2",), "复用器")
    _require_tokens(_run(exe, "-hide_banner", "-filters"), ("scale", "format"), "滤镜")
    _require_tokens(_run(exe, "-hide_banner", "-protocols"), ("file",), "协议")

    pipeline = wxgf.verify_fixtures(exe, fixtures_dir, media_path)
    return {
        "version": version,
        "executable": info,
        "wxgf": pipeline,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--exe", type=Path, required=True)
    parser.add_argument("--version", default="9.1")
    parser.add_argument("--fixtures-dir", type=Path, default=wxgf.DEFAULT_FIXTURES)
    parser.add_argument("--media-path", type=Path, default=wxgf.DEFAULT_MEDIA)
    args = parser.parse_args(argv)
    try:
        result = verify(args.exe, args.version, args.fixtures_dir, args.media_path)
    except Exception as exc:
        print(f"[ffmpeg-runtime] 失败：{exc}", file=sys.stderr)
        return 1
    info = result["executable"]
    print(
        f"[ffmpeg-runtime] FFmpeg {result['version']} {info['machine']} "
        f"sha256={info['sha256']}"
    )
    for row in result["wxgf"]["fixtures"]:
        print(
            f"[ffmpeg-runtime] {row['fixture']} {row['width']}x{row['height']} "
            f"ssim={row['ssim']:.6f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
