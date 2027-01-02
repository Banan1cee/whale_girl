"""UIA、重建驱动与群聊共用同一条受控输入路径。"""
from copy import copy
from types import SimpleNamespace

from keyboard_guard import KeyboardGuard, KeyboardStopped
from send_input import control_value, is_blank, matches_text


class Composer:
    def __init__(self, runtime, driver, operation, pause, cancelled=None):
        self.guard = KeyboardGuard(runtime, operation, pause, driver=driver)
        self.chat = None
        self.cancelled = cancelled
        self.expected = None
        self.entered = False

    def verify_chat(self, chat):
        self.guard.edit(chat)
        self.chat = chat

    def _check(self, expected=None):
        control = self.guard.composer(self.chat, expected)
        if self.cancelled and self.cancelled():
            raise KeyboardStopped('input_cancelled')
        return control

    def _focus(self):
        guard = self.guard
        edit, value = guard.read_composer(self.chat)
        if not is_blank(value):
            raise KeyboardStopped('draft_changed')
        if not guard.desktop.focused(edit, guard.hwnd):
            guard.window()
            guard.desktop.focus(edit)
            guard.pause(0.08)
        self._check()
        return True

    def _paste(self, text, prefix=''):
        guard = self.guard
        self._check(prefix or None)
        guard.write_clipboard(text)
        guard.tap(ord('V'), lambda: self._check(prefix or None), paste=text, ctrl=True)
        self.expected = prefix + text
        return True

    def _enter(self):
        from wechatauto import rhythm
        if self.entered or not self.expected:
            return False
        rhythm.gate('send')
        # 富文本渲染可能迟于粘贴。等待期间只读，绝不全选删除或补发。
        for _ in range(6):
            edit = self.guard.edit(self.chat)
            self.guard.focus(edit)
            if matches_text(control_value(edit), self.expected):
                self.guard.tap(13, lambda: self._check(self.expected))
                self.entered = True
                return True
            self.guard.pause(0.08)
        return False

    def _mention(self, member, text):
        gui = self.guard.gui
        # 复用上游弹层定位和流程。所有替换仅在本次调用的副本上生效。
        attempt = copy(gui)
        attempt._update_render_rect()
        read_popup, click = attempt.ocr, attempt.wx_click

        def unique_member(popup):
            rows = [r for r in read_popup(popup) if r[0].strip() == member]
            return rows if len(rows) == 1 else []

        def type_at(value):
            # 上游在聚焦之后还会读取草稿。返回时焦点或权限可能已经改变。
            if value != '@':
                raise KeyboardStopped('keyboard_composer_unverified')
            self.guard.check_permission()
            self._check()
            gui._input.type_unicode(value)

        def choose(x, y):
            self.guard.check_permission()
            self._check('@')
            click(x, y)

        def append(body, *, clear):
            if clear or body != text:
                return False
            _, prefix = self.guard.read_composer(self.chat)
            if isinstance(prefix, str):
                for ending in ('\r\n', '\n', '\r', '\u2029', '\u2028'):
                    if prefix.endswith(ending):
                        prefix = prefix[:-len(ending)]
                        break
            if not isinstance(prefix, str) or prefix.rstrip(' \u2005\xa0') != '@' + member:
                return False
            return self._paste(body, prefix)

        # 1.3.0.17 会先尝试面板直发，选人还允许子串匹配。只给本次调用提供
        # 只读控件，保留上游对草稿、@ 标记和追加正文的检查。输入仍由同一把锁保护。
        uia = self.guard.uia
        reader = SimpleNamespace(_win=uia._win, window_kind=uia.window_kind,
                                 _chat_input=lambda: self.guard.edit(self.chat),
                                 _read_edit_value=control_value)
        attempt._get_uia = lambda: reader
        attempt._input = copy(gui._input)
        attempt._input.type_unicode = type_at
        attempt.ensure_visible = lambda: bool(self.guard.edit(self.chat))
        attempt.focus_input = self._focus
        attempt.ocr = unique_member
        attempt.wx_click = choose
        attempt.input_text = append
        attempt.click_send = self._enter
        # 已经核实目标会话，传 who 会让上游重新搜索。仅承认本次受控回车。
        ok = attempt.at_member(member, text, who=None, verify=False)
        return bool(ok) and self.entered

    def send(self, text, member=None):
        try:
            if member:
                return self._mention(member, text)
            self._focus()
            self._paste(text)
            return self._enter()
        finally:
            self.guard.restore_clipboard()

    def value(self):
        _, value = self.guard.read_composer(self.chat)
        return value


def prepare(runtime, driver, operation, pause, cancelled=None):
    """在导航前校验驱动归属。此处还没有向输入框写入任何内容。"""
    try:
        return Composer(runtime, driver, operation, pause, cancelled)
    except Exception as exc:
        operation.record('cancelled', str(exc) if isinstance(exc, KeyboardStopped) else 'uia_window_unavailable')
        return None


def submit(composer, chat, text, operation, pause, *, stage='uia_send_text', member=None):
    if composer is None:
        return False
    try:
        composer.verify_chat(chat)
    except Exception:
        operation.record('cancelled', 'uia_chat_changed')
        return False
    return operation.opaque(stage, lambda: _send_once(composer, text, member, pause))


def _send_once(composer, text, member, pause):
    if not composer.send(text, member):
        return False
    # 上游成功只说明发起了操作。仅同一会话已清空才允许后续段落或附件。
    for attempt in range(4):
        remaining = composer.value()
        if is_blank(remaining):
            return True
        if attempt == 3 or not matches_text(remaining, composer.expected):
            return False
        pause(0.08)
    return False
