#!/usr/bin/env python3
"""Exercise the unmodified vendor wxgf -> JPEG path with real HEVC fixtures."""

from __future__ import annotations

import argparse
import ast
from io import BytesIO
import os
from pathlib import Path
import shutil
import sys
import tempfile

from PIL import Image, ImageStat


ROOT = Path(__file__).resolve().parents[2]
DEFAULT_MEDIA = ROOT / "vendor" / "wechatauto" / "media.py"
DEFAULT_FIXTURES = ROOT / "tests" / "fixtures" / "ffmpeg"
FIXTURES = (
    ("hevc8_64x64.hevc", "hevc8_64x64.reference.png", 64, 64),
    ("hevc10_64x64.hevc", "hevc10_64x64.reference.png", 64, 64),
)


def load_vendor_converter(media_path: Path = DEFAULT_MEDIA):
    """Load only the three unmodified vendor methods used by wxgf conversion."""
    tree = ast.parse(media_path.read_text(encoding="utf-8-sig"), str(media_path))
    for node in tree.body:
        if isinstance(node, ast.ClassDef) and node.name == "MediaDownloader":
            wanted = {"_extract_hevc", "_ffmpeg_exe", "_wxgf_to_jpg"}
            methods = [
                item
                for item in node.body
                if isinstance(item, ast.FunctionDef) and item.name in wanted
            ]
            if {item.name for item in methods} != wanted:
                raise RuntimeError("vendor MediaDownloader 缺少 wxgf 转码所需方法")
            selected = ast.ClassDef(
                name="VendorMediaConverter",
                bases=[],
                keywords=[],
                body=methods,
                decorator_list=[],
            )
            module = ast.fix_missing_locations(
                ast.Module(body=[selected], type_ignores=[])
            )
            namespace = {"os": os}
            exec(compile(module, str(media_path), "exec"), namespace)
            return namespace["VendorMediaConverter"]()
    raise RuntimeError("vendor 中找不到 MediaDownloader")


def compute_ssim(left: Image.Image, right: Image.Image) -> float:
    left = left.convert("RGB")
    right = right.convert("RGB")
    if left.size != right.size:
        raise ValueError(f"图像尺寸不同：{left.size} != {right.size}")
    channels: list[float] = []
    for channel in ("R", "G", "B"):
        a = list(left.getchannel(channel).tobytes())
        b = list(right.getchannel(channel).tobytes())
        count = len(a)
        mean_a = sum(a) / count
        mean_b = sum(b) / count
        var_a = sum((value - mean_a) ** 2 for value in a) / count
        var_b = sum((value - mean_b) ** 2 for value in b) / count
        covariance = (
            sum((av - mean_a) * (bv - mean_b) for av, bv in zip(a, b)) / count
        )
        c1 = (0.01 * 255) ** 2
        c2 = (0.03 * 255) ** 2
        numerator = (2 * mean_a * mean_b + c1) * (2 * covariance + c2)
        denominator = (
            (mean_a**2 + mean_b**2 + c1) * (var_a + var_b + c2)
        )
        channels.append(numerator / denominator)
    return sum(channels) / len(channels)


def _converter_for_exe(exe: Path, media_path: Path):
    exe = exe.resolve()
    if exe.name.lower() != "ffmpeg.exe":
        raise ValueError(f"Windows 验证需要 ffmpeg.exe，实际是 {exe.name}")
    converter = load_vendor_converter(media_path)
    old_path = os.environ.get("PATH")
    os.environ["PATH"] = str(exe.parent) + os.pathsep + (old_path or "")
    resolved = shutil.which("ffmpeg")
    if not resolved or Path(resolved).resolve() != exe:
        if old_path is None:
            os.environ.pop("PATH", None)
        else:
            os.environ["PATH"] = old_path
        raise RuntimeError(f"未修改的 vendor 链路没有选中目标 FFmpeg：{resolved}")
    return converter, old_path


def verify_fixtures(
    exe: Path,
    fixtures_dir: Path = DEFAULT_FIXTURES,
    media_path: Path = DEFAULT_MEDIA,
) -> dict[str, object]:
    converter, old_path = _converter_for_exe(exe, media_path)
    rows: list[dict[str, object]] = []
    try:
        for hevc_name, reference_name, width, height in FIXTURES:
            hevc = (fixtures_dir / hevc_name).read_bytes()
            if not hevc.startswith(b"\x00\x00\x00\x01"):
                raise RuntimeError(f"{hevc_name} 不是 Annex-B 起始码开头")
            wxgf = b"wxgf-header-without-start-code" + hevc
            jpeg = converter._wxgf_to_jpg(wxgf)
            if not jpeg or not jpeg.startswith(b"\xff\xd8\xff"):
                raise RuntimeError(f"{hevc_name} 经 vendor 转码后不是有效 JPEG")
            with Image.open(BytesIO(jpeg)) as output_image:
                output_image.load()
                actual = output_image.convert("RGB")
            with Image.open(fixtures_dir / reference_name) as reference_image:
                reference = reference_image.convert("RGB")
            if actual.size != (width, height) or reference.size != (width, height):
                raise RuntimeError(
                    f"{hevc_name} 尺寸不符：输出 {actual.size}，参考 {reference.size}"
                )
            if min(ImageStat.Stat(reference).stddev) < 1.0:
                raise RuntimeError(f"{reference_name} 是纯色图，无法用于相似度比较")
            similarity = compute_ssim(actual, reference)
            if similarity < 0.99:
                raise RuntimeError(
                    f"{hevc_name} 像素相似度 {similarity:.6f} 低于 0.99"
                )
            rows.append(
                {
                    "fixture": hevc_name,
                    "width": width,
                    "height": height,
                    "jpegBytes": len(jpeg),
                    "ssim": round(similarity, 6),
                }
            )
    finally:
        if old_path is None:
            os.environ.pop("PATH", None)
        else:
            os.environ["PATH"] = old_path
    return {"fixtures": rows}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--exe", type=Path, required=True)
    parser.add_argument("--fixtures-dir", type=Path, default=DEFAULT_FIXTURES)
    parser.add_argument("--media-path", type=Path, default=DEFAULT_MEDIA)
    args = parser.parse_args(argv)
    try:
        result = verify_fixtures(args.exe, args.fixtures_dir, args.media_path)
    except Exception as exc:
        print(f"[wxgf-pipeline] 失败：{exc}", file=sys.stderr)
        return 1
    for row in result["fixtures"]:
        print(
            f"[wxgf-pipeline] {row['fixture']} {row['width']}x{row['height']} "
            f"ssim={row['ssim']:.6f} jpeg={row['jpegBytes']} bytes"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
