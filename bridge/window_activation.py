# -*- coding: utf-8 -*-
"""不合并输入队列的窗口激活兼容层。"""
import atexit
from contextlib import contextmanager
from contextvars import ContextVar
import sys
import threading


_probing = ContextVar('uia_probing', default=False)
_spi_lock = threading.Lock()
_spi_guards = {}


def _disabled_screen_reader(enable=None, spi=None):
    # 这里没有设置成功，依赖方必须继续按不可用处理。
    return False


def _guard_screen_reader():
    """只停用随包依赖中操作码错误的 SPI 兜底，不改变其他版本和能力。"""
    api = sys.modules.get('wechatauto.accessibility')
    if (getattr(api, 'SPI_GETSCREENREADER', None), getattr(api, 'SPI_SETSCREENREADER', None)) != (
            0x1046, 0x1047):
        return
    with _spi_lock:
        original = getattr(api, '_spi_screen_reader', None)
        if id(api) in _spi_guards or not callable(original):
            return
        # 驱动已保留静态方法的别名，但两个入口最终都从模块全局查找这个函数。
        api._spi_screen_reader = _disabled_screen_reader
        _spi_guards[id(api)] = (api, original)


def uninstall_screen_reader_guard():
    with _spi_lock:
        for api, original in _spi_guards.values():
            if getattr(api, '_spi_screen_reader', None) is _disabled_screen_reader:
                api._spi_screen_reader = original
        _spi_guards.clear()


atexit.register(uninstall_screen_reader_guard)


@contextmanager
def probing_driver():
    """驱动构造也会调用 ensure_window，必须等发送方记录原前台后才能激活。"""
    token = _probing.set(True)
    try:
        yield
    finally:
        _probing.reset(token)


def activate(hwnd):
    import ctypes
    from ctypes import wintypes
    import win32gui

    if not hwnd or not win32gui.IsWindow(hwnd):
        return False
    # 同步恢复 + 合并输入队列会等待目标 GUI 线程；双开时会把另一个微信也拖住。
    user32 = ctypes.windll.user32
    show = user32.ShowWindowAsync
    show.argtypes = [wintypes.HWND, ctypes.c_int]
    show.restype = wintypes.BOOL
    if win32gui.IsIconic(hwnd):
        show(hwnd, 9)
    elif not win32gui.IsWindowVisible(hwnd):
        show(hwnd, 4)
    try:
        win32gui.SetForegroundWindow(hwnd)
    except Exception:
        return False
    return win32gui.GetForegroundWindow() == hwnd


def prepare_text_window(runtime, hwnd, *, normalize, pause):
    """等待异步恢复真正生效。只有输入前允许尝试，永远不在这里重放正文。"""
    import win32gui as win
    import win32process

    account = runtime.ACCOUNT.copy()
    try:
        pid = win32process.GetWindowThreadProcessId(hwnd)[1]
        if not pid or int(account.get('pid') or pid) != pid:
            return 'foreground_identity_changed'
        previous = win.GetForegroundWindow()
        seen = previous == hwnd
        requested = 0
        for tick in range(26):
            current = runtime.ACCOUNT
            if (not win.IsWindow(hwnd) or int(current.get('hwnd') or 0) != hwnd
                    or int(current.get('pid') or pid) != pid
                    or (account.get('verified') and not current.get('verified'))
                    or win32process.GetWindowThreadProcessId(hwnd)[1] != pid):
                return 'foreground_identity_changed'
            fg = win.GetForegroundWindow()
            if fg and fg != hwnd and (seen or fg != previous):
                return 'foreground_changed'
            shown = win.IsWindowVisible(hwnd) and not win.IsIconic(hwnd)
            if fg == hwnd:
                seen = True
                if shown:
                    if normalize:
                        runtime.normalize_window(hwnd)
                        normalize = False
                        continue
                    return ''
            # ShowWindowAsync 的提交结果不是恢复完成通知。只在窗口已经显示且用户
            # 没有切走时再请求一次前台，不改全局前台锁、不合并输入队列。
            if requested == 0 or (requested == 1 and tick >= 8 and shown and not seen and fg == previous):
                requested += 1
                runtime.force_foreground(hwnd)
            if tick < 24:
                pause(0.05)
            else:
                break
    except Exception:
        return 'foreground_check_failed'
    return 'foreground_timeout'


def install_uia(driver):
    _guard_screen_reader()
    # 主桥接先装激活层，回拍和朋友圈的顺序相反。不能覆盖已安装的搜索取消保护。
    if driver.__dict__.get('_whale_safe_activation'):
        return

    def activate_control(self, win):
        if not _probing.get() and not getattr(self, 'quiet_mode', False):
            return activate(win.NativeWindowHandle)

    driver._force_foreground = staticmethod(activate)
    driver._activate = activate_control
    driver._whale_safe_activation = True


def install():
    from wechatauto.guia import WeChatGUI
    from wechatauto.uia_driver import WeChatUIA

    def bring_to_front(self, keep_topmost=False):
        # 不能为抢焦点改全机前台锁，也不能把两个账号的输入线程绑在一起。
        return activate(self.main_hwnd)

    WeChatGUI.bring_to_front = bring_to_front
    install_uia(WeChatUIA)
