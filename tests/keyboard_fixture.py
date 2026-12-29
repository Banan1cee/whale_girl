"""Inert focus, clipboard and keyboard for the real sender's fallback channel."""
import ctypes
import sys
import threading
from types import SimpleNamespace as NS
from unittest.mock import Mock, patch


class KeyboardFixture:
    def __init__(self, test, runtime, uia):
        self.fg = 123
        self.pid = 456
        self.clip = 'fixture-old-clipboard'
        self.keys = []
        self.change = lambda event: None
        self.root = NS(NativeWindowHandle=123)
        self.search = self.edit('搜索', 'search', 1)
        self.composer = self.edit('fixture-room', 'chat_input_field', 2)
        self.focus = self.composer
        runtime.ACCOUNT.update(hwnd=123, pid=456, verified=True)
        runtime.gui.main_hwnd = 123
        runtime.gui._uia = uia
        uia._whale_thread = threading.current_thread()
        runtime.verified_wechat_pid = lambda: self.pid if runtime.ACCOUNT['verified'] else None
        runtime.db = NS(account='fixture-account', wxid='fixture-self', get_messages=Mock(return_value=[]))
        uia.hwnd, uia._bound_pid, uia._win = 123, 456, self.root
        uia._search_box = lambda win, expand=False: self.search
        uia._in_chat_scope = lambda box: False
        uia._chat_input.return_value = self.composer
        self.clipboard = NS(OpenClipboard=Mock(), CloseClipboard=Mock(), EmptyClipboard=Mock(),
                            GetClipboardData=lambda fmt: self.clip,
                            SetClipboardData=Mock(side_effect=self.write), CF_UNICODETEXT=13)
        self.native = NS(GetForegroundWindow=lambda: self.fg, keybd_event=Mock(side_effect=self.key))
        windows = NS(IsWindow=lambda h: h == 123, IsIconic=lambda h: False,
                     IsWindowVisible=lambda h: True, GetAncestor=lambda h, _: h,
                     GetForegroundWindow=lambda: self.fg)
        test.enterContext(patch.dict(sys.modules, {
            'win32gui': windows, 'win32api': NS(), 'win32clipboard': self.clipboard,
            'win32con': NS(VK_CONTROL=17, VK_RETURN=13),
            'win32process': NS(GetWindowThreadProcessId=lambda _: (1, self.pid)),
            'uiautomation': NS(GetFocusedControl=lambda: self.focus),
        }))
        test.enterContext(patch.object(ctypes, 'windll', NS(user32=self.native), create=True))

    def edit(self, name, aid, rid):
        control = NS(Name=name, AutomationId=aid, ControlTypeName='EditControl', value='',
                     HasKeyboardFocus=True, GetRuntimeId=lambda: [rid],
                     GetTopLevelControl=lambda: self.root)
        control.GetValuePattern = lambda: NS(Value=control.value)
        return control

    def write(self, fmt, text):
        self.clip = text
        self.change('clipboard:' + text)

    def key(self, vk, scan, flags, extra):
        if flags:
            return
        if vk == 17:
            self.change('ctrl')
            return
        self.keys.append(vk)
        if vk == ord('F'):
            self.focus = self.search
        elif vk == ord('V'):
            self.focus.value = self.clip
        elif vk == 13:
            self.focus.value = ''
            self.focus = self.composer
        self.change('key:' + str(len(self.keys)))
