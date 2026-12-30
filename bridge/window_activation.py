# -*- coding: utf-8 -*-
"""不合并输入队列的窗口激活兼容层。"""
from contextlib import contextmanager
from contextvars import ContextVar


_probing = ContextVar('uia_probing', default=False)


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
