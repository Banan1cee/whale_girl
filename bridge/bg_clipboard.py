"""为后台图片短暂提供单文件剪贴板，用户的新复制优先。"""
from contextlib import contextmanager
import ctypes
from ctypes import wintypes
import struct
import time


class ClipboardUnavailable(ValueError):
    """剪贴板繁忙或当前格式不能安全还原。"""


@contextmanager
def _opened(cb, owner, attempts=50):
    for _ in range(attempts):
        try:
            cb.OpenClipboard(owner)
            break
        except cb.error:
            time.sleep(.01)
    else:
        raise ClipboardUnavailable('clipboard busy')
    try:
        yield
    finally:
        cb.CloseClipboard()


def _memory_api():
    kernel = ctypes.WinDLL('kernel32')
    duplicate = ctypes.WinDLL('ole32').OleDuplicateData
    duplicate.argtypes = [wintypes.HANDLE, wintypes.WORD, wintypes.UINT]
    duplicate.restype = wintypes.HANDLE
    kernel.GlobalSize.argtypes = kernel.GlobalFree.argtypes = [wintypes.HANDLE]
    kernel.GlobalSize.restype = ctypes.c_size_t
    kernel.GlobalFree.restype = wintypes.HANDLE
    return kernel.GlobalSize, duplicate, kernel.GlobalFree


def _snapshot(cb, saved, size_of, duplicate):
    """只复制能按原格式放回的内存块，拒绝所有者绘制、私有句柄与 OLE 对象。"""
    formats = []
    fmt = 0
    while fmt := cb.EnumClipboardFormats(fmt):
        formats.append(fmt)
    size = 0
    for fmt in formats:
        if fmt == 2 and (8 in formats or 17 in formats):
            # Windows 会从 CF_DIB / CF_DIBV5 合成 CF_BITMAP，不能把 GDI 句柄当内存。
            continue
        if fmt >= 0xc000:
            if cb.GetClipboardFormatName(fmt) in ('DataObject', 'Ole Private Data', 'FileContents'):
                raise ValueError('clipboard holds a live object')
        elif fmt not in (1, 7, 8, 13, 15, 16, 17):
            raise ValueError('unsupported clipboard format')
        source = cb.GetClipboardDataHandle(fmt)
        length = size_of(source)
        if not length:
            raise ValueError('unreadable clipboard format')
        size += length
        if size > 64 * 1024 * 1024:
            raise ValueError('clipboard too large')
        # 按句柄复制，避免 pywin32 把已有终止符的文字再次追加 NUL。
        copy = duplicate(source, fmt, 0)
        if not copy or copy == source:
            raise ValueError('cannot back up clipboard')
        saved[fmt] = copy


@contextmanager
def temporary_file(path):
    """在持锁期间保存和替换内容。只在序号和所有者仍匹配时还原。"""
    import win32api
    import win32clipboard as cb
    import win32gui

    # DROPFILES 的偏移固定为 20 字节，宽字符文件列表以两个 NUL 终止。
    payload = struct.pack('<5I', 20, 0, 0, 0, 1) + (path + '\0\0').encode('utf-16-le')
    exclude = cb.RegisterClipboardFormat('ExcludeClipboardContentFromMonitorProcessing')
    size_of, duplicate, free = _memory_api()
    saved = {}
    # 消息窗口仅用作剪贴板所有者，不显示，也不借用用户的前台窗口。
    owner = win32gui.CreateWindow('STATIC', '', 0, 0, 0, 0, 0, -3, 0, win32api.GetModuleHandle(None), None)

    def restore():
        cb.EmptyClipboard()
        # 个别格式一时写不回时先保住其他格式，只重试尚未移交的句柄。
        for _ in range(2):
            for fmt in list(saved):
                try:
                    cb.SetClipboardData(fmt, saved[fmt])
                except cb.error:
                    continue
                del saved[fmt]  # 成功后由系统释放句柄。
            if not saved:
                return
        raise ClipboardUnavailable('incomplete clipboard restore')

    def mine():
        return cb.GetClipboardOwner() == owner and cb.GetClipboardSequenceNumber() == sequence

    def check():
        with _opened(cb, owner):
            if not mine() or tuple(cb.GetClipboardData(15)) != (path,):
                raise ValueError('attachment clipboard changed')

    try:
        with _opened(cb, owner):
            try:
                _snapshot(cb, saved, size_of, duplicate)
            except (ValueError, cb.error) as exc:
                raise ClipboardUnavailable('cannot preserve clipboard') from exc
            cb.EmptyClipboard()
            try:
                cb.SetClipboardData(exclude, struct.pack('<I', 1))
                cb.SetClipboardData(15, payload)
                sequence = cb.GetClipboardSequenceNumber()
                if not sequence or not mine():
                    raise ValueError('cannot verify clipboard owner')
            except Exception:
                restore()
                raise
        try:
            check()
            yield check
        finally:
            with _opened(cb, owner, attempts=200):
                if mine():
                    restore()
    finally:
        for handle in saved.values():
            free(handle)
        win32gui.DestroyWindow(owner)
