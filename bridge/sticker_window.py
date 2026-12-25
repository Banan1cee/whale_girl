"""表情包专用的前台等待与还原，不重放附件操作。"""
import ctypes
import time
from ctypes import wintypes


class StickerWindow:
    def __init__(self, runtime, desktop, hwnd):
        import win32gui
        import win32process

        self.win = win32gui
        self.process = win32process
        self.runtime = runtime
        self.desktop = desktop
        self.hwnd = hwnd
        self.pid = self._pid(hwnd)
        self.previous = self.win.GetForegroundWindow()
        self.previous_pid = self._pid(self.previous) if self.previous else None
        self.visible = self.win.IsWindowVisible(hwnd)
        self.iconic = self.win.IsIconic(hwnd)
        self.touched = False
        self.acquired = False
        self.reason = 'window_not_ready'

    def _pid(self, hwnd):
        return self.process.GetWindowThreadProcessId(hwnd)[1] if self.win.IsWindow(hwnd) else None

    def valid(self):
        account = self.runtime.ACCOUNT
        return (bool(self.pid) and self._pid(self.hwnd) == self.pid
                and account.get('verified') and int(account.get('hwnd') or 0) == self.hwnd
                and int(account.get('pid') or self.pid) == self.pid)

    def prepare(self):
        if not self.valid() or self.win.GetForegroundWindow() not in (None, 0, self.previous, self.hwnd):
            self.reason = 'window_changed'
            return False
        deadline = time.monotonic() + 1.0
        self.touched = True
        self.runtime.force_foreground(self.hwnd)
        # ShowWindowAsync 只投递恢复请求。托盘窗口显示后才可能接受激活，
        # 因此只在窗口实际展开后补一次激活，不能反复抢占用户正在操作的窗口。
        retry_after_show = self.iconic or not self.visible
        seen_focus = self.previous == self.hwnd
        while True:
            if not self.valid():
                self.reason = 'window_changed'
                return False
            fg = self.win.GetForegroundWindow()
            # 刚拿到焦点时窗口可能仍在展开。此时切回原应用也算用户切走。
            if fg and fg != self.hwnd and (seen_focus or fg != self.previous):
                self.touched = False
                self.reason = 'foreground_changed'
                return False
            if fg == self.hwnd:
                seen_focus = True
                if self.desktop.foreground(self.hwnd):
                    self.acquired = True
                    return True
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return False
            if (retry_after_show and not seen_focus and fg == self.previous
                    and self.win.IsWindowVisible(self.hwnd) and not self.win.IsIconic(self.hwnd)):
                retry_after_show = False
                if self.runtime.sticker_config_now() is None:
                    self.reason = 'disabled'
                    return False
                if time.monotonic() >= deadline:
                    return False
                if not self.valid() or self.win.GetForegroundWindow() != fg:
                    continue
                self.runtime.force_foreground(self.hwnd)
                continue
            time.sleep(min(.03, remaining))

    def restore(self):
        if not self.touched or not self.valid():
            return
        fg = self.win.GetForegroundWindow()
        # 发送期间用户切走，连原来的前台也不能抢回。准备超时时仅撤销本次
        # 恢复出来的微信窗口，不向仍在前台的其他应用注入任何按键。
        if fg != self.hwnd and (self.acquired or fg != self.previous):
            return
        if (fg == self.hwnd and self.previous != self.hwnd and self.previous_pid
                and self._pid(self.previous) == self.previous_pid):
            try:
                self.win.SetForegroundWindow(self.previous)
            except Exception:
                pass
        if not self.valid() or self.win.GetForegroundWindow() not in (None, 0, self.previous, self.hwnd):
            return
        if not self.win.IsWindowVisible(self.hwnd):
            return
        if not self.visible:
            command = 0  # SW_HIDE
        elif self.iconic and not self.win.IsIconic(self.hwnd):
            command = 7  # SW_SHOWMINNOACTIVE
        else:
            return
        if not ctypes.windll.user32.ShowWindowAsync(wintypes.HWND(self.hwnd), command):
            raise OSError('WeChat window restore request was rejected')
