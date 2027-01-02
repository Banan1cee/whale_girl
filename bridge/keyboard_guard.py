"""全局按键只发送给已核对的微信窗口和当前真正获得焦点的控件。"""
from contextlib import contextmanager
import logging
import threading

from send_input import control_value, is_blank, matches_text
from sticker_transport import WindowsDesktop, db_identity, _input_title, _uia_bound_to
from uia_navigation import busy
from uia_tree import control_id_matches
from window_activation import prepare_text_window, probing_driver


class KeyboardStopped(Exception):
    """可写入日志的固定原因，不包含输入内容。"""


def send_driver(gui, *, refresh=False):
    """调用方持有 gui_lock。预热和发送可能在不同线程，旧 COM 根控件不能跨线程读取。"""
    if gui is None:
        return None
    thread = threading.current_thread()
    cached = getattr(gui, '_uia', None)
    if cached is not None and getattr(cached, '_whale_thread', None) is not thread:
        # 上游即使 refresh=True 也会先读取缓存根句柄，需要在调用前断开旧引用。
        gui._uia = None
        refresh = True
    with probing_driver():
        driver = gui._get_uia(refresh=True) if refresh else gui._get_uia()
    if driver is not None:
        driver._whale_thread = thread
    return driver


class KeyboardGuard:
    def __init__(self, runtime, operation, pause, *, driver=None):
        self.runtime = runtime
        self.operation = operation
        self.pause = pause
        self._saved_text = self._written_text = None
        self._composer_key = None
        self.desktop = WindowsDesktop()
        self.gui = runtime.gui
        self.hwnd = int(runtime.ACCOUNT.get('hwnd') or 0)
        self.pid = runtime.verified_wechat_pid()
        self.identity = self._identity()
        if (not self.pid or not self.hwnd or not self.gui or self.gui.main_hwnd != self.hwnd
                or (operation.account_identity and operation.account_identity != self.identity)):
            raise KeyboardStopped('foreground_identity_changed')
        if driver is None:
            reason = prepare_text_window(runtime, self.hwnd, normalize=False, pause=pause)
            if reason:
                raise KeyboardStopped(reason)
            self._check_owner()
            if not self.desktop.foreground(self.hwnd):
                raise KeyboardStopped('foreground_changed')
            with runtime.gui_lock:
                driver = send_driver(self.gui)
        self.uia = driver
        self.window()

    def _identity(self):
        try:
            return db_identity(self.runtime.db)
        except ValueError as exc:
            raise KeyboardStopped('foreground_identity_changed') from exc

    def _check_owner(self):
        r = self.runtime
        if (r.gui is not self.gui or self.gui.main_hwnd != self.hwnd
                or r.ACCOUNT.get('hwnd') != self.hwnd or r.verified_wechat_pid() != self.pid
                or self._identity() != self.identity):
            raise KeyboardStopped('foreground_identity_changed')
        if busy(self.hwnd):
            raise KeyboardStopped('uia_search_busy')
        if self.operation.expired():
            raise KeyboardStopped('elapsed_deadline')

    def window(self):
        self._check_owner()
        uia = self.uia
        if (not _uia_bound_to(uia, self.hwnd) or getattr(uia, '_bound_pid', None) != self.pid
                or getattr(self.gui, '_uia', uia) is not uia
                or getattr(uia._win, 'NativeWindowHandle', None) != self.hwnd):
            raise KeyboardStopped('foreground_identity_changed')
        if not self.desktop.foreground(self.hwnd):
            raise KeyboardStopped('foreground_changed')

    def focus(self, control=None):
        if control is None:
            focused = self.desktop.automation.GetFocusedControl()
            if focused is None or focused.GetTopLevelControl().NativeWindowHandle != self.hwnd:
                raise KeyboardStopped('foreground_changed')
        elif control.ControlTypeName != 'EditControl' or not self.desktop.focused(control, self.hwnd):
            raise KeyboardStopped('foreground_changed')
        # UIA 跨进程读取可能阻塞，按键前必须再核对一次当前前台。
        self.window()

    def search(self, expected):
        self.window()
        box = self.uia._search_box(self.uia._win, expand=False)
        if box is None or self.uia._in_chat_scope(box) or control_value(box) != expected:
            raise KeyboardStopped('keyboard_search_unverified')
        self.focus(box)
        return box

    @contextmanager
    def _clipboard(self):
        import win32clipboard as clip
        for _ in range(5):
            try:
                clip.OpenClipboard()
                break
            except Exception:
                self.pause(0.1)
        else:
            raise KeyboardStopped('keyboard_clipboard_busy')
        try:
            yield clip
        finally:
            clip.CloseClipboard()

    def write_clipboard(self, value):
        self.window()
        with self._clipboard() as clip:
            # 检查归属和写入必须在同一次 OpenClipboard 内，不能覆盖用户刚复制的内容。
            try:
                current = clip.GetClipboardData(clip.CF_UNICODETEXT)
            except Exception:
                current = None
            if self._written_text is None:
                self._saved_text = current
            elif current != self._written_text:
                raise KeyboardStopped('keyboard_clipboard_changed')
            clip.EmptyClipboard()
            clip.SetClipboardData(clip.CF_UNICODETEXT, value)
            self._written_text = value

    def restore_clipboard(self):
        written, saved = self._written_text, self._saved_text
        self._written_text = self._saved_text = None
        if written is None:
            return
        try:
            with self._clipboard() as clip:
                if clip.GetClipboardData(clip.CF_UNICODETEXT) == written:
                    clip.EmptyClipboard()
                    if saved is not None:
                        clip.SetClipboardData(clip.CF_UNICODETEXT, saved)
        except Exception as exc:
            logging.getLogger(__name__).warning('还原剪贴板失败 type=%s', type(exc).__name__)

    def check_permission(self):
        # 插件可能在读取控件、粘贴或节流期间被撤权。网络复核必须早于最后一次焦点检查。
        if self.operation.effect_started and self.operation.cancelled and self.operation.cancelled():
            raise KeyboardStopped('send_permission_revoked')

    def tap(self, vk, verify=None, *, paste=None, ctrl=False):
        import ctypes
        import win32con
        user32 = ctypes.windll.user32
        self.check_permission()
        if paste is not None:
            with self._clipboard() as clip:
                if clip.GetClipboardData(clip.CF_UNICODETEXT) != paste:
                    raise KeyboardStopped('keyboard_clipboard_changed')
        # 剪贴板可能被别的进程暂时占用，等待期间原会话和焦点都可能改变。
        control = verify() if verify is not None else None
        if verify is not None and control is None:
            raise KeyboardStopped('keyboard_control_unverified')
        if control is None:
            self.focus()
        try:
            if ctrl:
                user32.keybd_event(win32con.VK_CONTROL, 0, 0, 0)
                # 同窗切会话时焦点和控件 ID 可能完全不变。组合键第二步仍需核对完整证据。
                if verify is None:
                    self.focus()
                elif verify() is None:
                    raise KeyboardStopped('keyboard_control_unverified')
            try:
                user32.keybd_event(vk, 0, 0, 0)
            finally:
                user32.keybd_event(vk, 0, 2, 0)
        finally:
            # 用户可能在组合键中间切窗，已按下的键必须无条件释放。
            if ctrl:
                user32.keybd_event(win32con.VK_CONTROL, 0, 2, 0)
        self.pause(0.12)
        self.window()

    def edit(self, chat):
        self.window()
        edit = self.uia._chat_input()
        if (not chat or edit is None or edit.ControlTypeName != 'EditControl'
                or not control_id_matches(edit, 'chat_input_field')
                or _input_title(edit.Name) != chat or self.uia.current_chat() != chat):
            raise KeyboardStopped('keyboard_chat_changed')
        # UIA 控件对象可能被复用。首次核对时就保存标识的副本，不能在读取后
        # 再从同一对象取两次标识，也不能把回车后新建的空框当成本次提交证据。
        runtime_id = tuple(edit.GetRuntimeId() or ())
        if not runtime_id or self._composer_key not in (None, (chat, runtime_id)):
            raise KeyboardStopped('keyboard_chat_changed')
        self._composer_key = (chat, runtime_id)
        self.window()
        return edit

    def read_composer(self, chat):
        edit = self.edit(chat)
        value = control_value(edit)
        # 原生取值可能阻塞，返回时用户已在同一窗口切换会话。
        return self.edit(chat), value

    def composer(self, chat, expected=None):
        edit, value = self.read_composer(chat)
        if not (is_blank(value) if expected is None else matches_text(value, expected)):
            raise KeyboardStopped('keyboard_composer_unverified')
        self.focus(edit)
        return edit
