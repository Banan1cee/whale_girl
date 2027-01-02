"""微信语音缓存沿用 .silk 后缀，实际格式以文件头为准。"""
import ctypes
import io
from functools import lru_cache
from pathlib import Path


class VoiceDecodeError(ValueError):
    """仅使用本模块定义的固定原因码，避免带出缓存路径或音频内容。"""


@lru_cache(maxsize=1)
def _opus():
    # 只加载随包的解码库，不在当前目录或 PATH 中找同名 DLL。
    lib = ctypes.CDLL(str(Path(__file__).resolve().parents[1] / 'runtime/opus/whale_opus.dll'))
    lib.opus_decoder_create.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.POINTER(ctypes.c_int)]
    lib.opus_decoder_create.restype = ctypes.c_void_p
    lib.opus_decode.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int,
                                ctypes.POINTER(ctypes.c_int16), ctypes.c_int, ctypes.c_int]
    lib.opus_decode.restype = ctypes.c_int
    lib.opus_decoder_destroy.argtypes = [ctypes.c_void_p]
    lib.opus_decoder_destroy.restype = None
    return lib


def _packets(src):
    # V1 的三字节附加头为采样率索引、声道数、保留位。包长按小端读取。
    header = src.read(3)
    if len(header) != 3 or header[0] > 4 or header[1] not in (1, 2) or header[2]:
        raise VoiceDecodeError('invalid_opus_header')
    total = 0
    while True:
        size = src.read(2)
        if not size and total:
            return
        length = int.from_bytes(size, 'little')
        total += length
        if len(size) != 2 or not length or total > 16 * 1024 * 1024:
            raise VoiceDecodeError('invalid_opus_size')
        packet = src.read(length)
        if len(packet) != length:
            raise VoiceDecodeError('incomplete_opus_packet')
        yield packet


def decode_voice(src, rate, max_seconds):
    head = src.read(16)
    pcm = io.BytesIO()
    if 0 <= head.find(b'#!SILK_V3') <= 3:
        import pysilk
        src.seek(0)
        pysilk.decode(src, pcm, rate)
        return pcm.getvalue()

    magic = b'#!OPUS_RAW_V1'
    offset = head.find(magic)
    if not 0 <= offset <= 3:
        raise VoiceDecodeError('unknown_voice_format')
    src.seek(offset + len(magic))
    # 解码状态只属于本条语音。Opus 可直接输出识别所需的单声道采样率，最长单包 120 ms。
    samples = (ctypes.c_int16 * (rate * 120 // 1000))()
    decoder = None
    try:
        for packet in _packets(src):
            if decoder is None:
                try:
                    lib = _opus()
                except (OSError, AttributeError) as exc:
                    raise VoiceDecodeError('opus_decoder_unavailable') from exc
                error = ctypes.c_int()
                decoder = lib.opus_decoder_create(rate, 1, ctypes.byref(error))
                if not decoder or error.value:
                    raise VoiceDecodeError('opus_init_failed')
            count = lib.opus_decode(decoder, packet, len(packet), samples, len(samples), 0)
            if not 0 < count <= len(samples):
                raise VoiceDecodeError('invalid_opus_packet')
            if pcm.tell() + count * 2 > rate * 2 * min(600, max_seconds):
                raise VoiceDecodeError('opus_too_long')
            pcm.write(ctypes.string_at(samples, count * 2))
    finally:
        if decoder:
            lib.opus_decoder_destroy(decoder)
    return pcm.getvalue()
