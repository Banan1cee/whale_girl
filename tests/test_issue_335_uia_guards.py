"""Issue #335 离线回归：全部使用合成窗口/输入框替身，绝不触碰真实微信。"""
import ast
import ctypes
import difflib
import importlib.util
from pathlib import Path
import re
import sys
from types import MethodType, ModuleType, SimpleNamespace
import typing
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "bridge"), str(ROOT / "tests")]

from test_refactor_t14_attempts import SafeFixture, load  # noqa: E402
import test_user_flows as user_flows  # noqa: E402
import send_attempt  # noqa: E402


def vendor_function(path, name, extra):
    tree = ast.parse((ROOT / path).read_text(encoding="utf-8-sig"))
    node = next(n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name == name)
    scope = {"Optional": typing.Optional}
    scope.update(extra)
    exec(compile(ast.Module(body=[node], type_ignores=[]), str(ROOT / path), "exec"), scope)
    return scope[name]


class WxResponse(dict):
    def __init__(self, status, message, data=None):
        super().__init__(status=status, message=message, data=data)

    def __bool__(self):
        return self["status"] == "成功"

    @classmethod
    def success(cls, message=None, data=None):
        return cls("成功", message, data)

    @classmethod
    def failure(cls, message, data=None):
        return cls("失败", message, data)


class FakeEdit:
    def __init__(self):
        self.Name = "fixture-room"
        self.value = ""
        self.readable = True
        self.legacy_value = None
        self.paste_count = 0
        self.enter_count = 0
        self.clip = ""
        self.on_paste = None

    def SendKeys(self, keys, waitTime=0):
        if "{Ctrl}" in keys and "v" in keys:
            self.paste_count += 1
            self.value = self.clip
            if self.on_paste:
                self.on_paste(self)
        elif "{Enter}" in keys:
            self.enter_count += 1
        elif "Delete" in keys:
            self.value = ""

    def GetValuePattern(self):
        return SimpleNamespace(Value=self.value)

    def GetLegacyIAccessiblePattern(self):
        if self.legacy_value is None:
            raise RuntimeError("no Legacy")
        return SimpleNamespace(Value=self.legacy_value)


class DriverAndGuiCase(SafeFixture):
    def setUp(self):
        super().setUp()
        self.fg = [123]

    def make_env(self):
        self.fg[0] = 123
        spec = importlib.util.spec_from_file_location(
            "issue335_uia_compat_" + self._testMethodName.replace(".", "_"),
            ROOT / "bridge" / "compat" / "uia_compat.py")
        compat = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(compat)
        compat._APPLIED = False

        win32gui = ModuleType("win32gui")
        win32gui.IsWindow = lambda h: True
        win32gui.GetForegroundWindow = lambda: self.fg[0]

        wxlog = SimpleNamespace(debug=Mock(), warning=Mock(), info=Mock(), error=Mock())
        rhythm = SimpleNamespace(gate=lambda *a: None, nap=lambda *a: None)
        gate_cls = type("AccessibilityGate", (), {})
        # 驱动类头部把若干 gate 静态方法复制为类属性；类定义期间只需可绑定的占位函数。
        gate_cls = type("GateType", (type,), {"__getattr__": lambda cls, name: staticmethod(lambda *a, **k: None)})("AccessibilityGate", (), {})
        acc = SimpleNamespace(AccessibilityGate=gate_cls, hot_activate_enabled=lambda: True)
        tree = ast.parse((ROOT / "vendor" / "wechatauto" / "uia_driver.py").read_text(encoding="utf-8-sig"))
        node = next(n for n in tree.body if isinstance(n, ast.ClassDef) and n.name == "WeChatUIA")
        ns = {"__name__": "fixture_uia_driver", "Optional": typing.Optional, "List": typing.List,
              "Tuple": typing.Tuple, "Dict": typing.Dict, "_acc": acc, "difflib": difflib,
              "MAIN_CLASSES": ("mmui::MainWindow",),
              "CHAT_WINDOW_CLASSES": ("mmui::ChatWindow",),
              "HISTORY_WINDOW_CLASSES": ("mmui::HistoryWindow",),
              "LOGIN_CLASSES": ("mmui::LoginWindow",),
              "SESSION_LIST_AIDS": ("session_list",),
              "CHAT_INPUT_AID": "chat_input_field", "CHAT_INPUT_AIDS": ("chat_input_field",),
              "SEARCH_EDIT_NAME": "搜索", "_STICKER_CODE": re.compile(r"\[[^\[\]\n]{1,12}\]"),
              "WxParam": SimpleNamespace(SEND_CONTENT_RATIO=0.6), "rhythm": rhythm, "wxlog": wxlog,
              "UIATimeout": type("UIATimeout", (RuntimeError,), {})}
        exec(compile(ast.Module(body=[node], type_ignores=[]), "uia_driver.py", "exec"), ns)
        Driver = ns["WeChatUIA"]

        pid = [456]
        chat = ["fixture-room"]
        clip = [""]
        edit = FakeEdit()
        root_holder = [SimpleNamespace(NativeWindowHandle=123, ClassName="mmui::MainWindow")]
        d = Driver.__new__(Driver)
        d.hwnd, d._bound_pid, d._win, d.quiet_mode, d.timeout = 123, 456, root_holder[0], False, 5
        d._anchor = lambda h: root_holder[0]
        d._pid_from_hwnd = lambda h: pid[0]
        d._chat_input = lambda win=None: edit
        d.current_chat = lambda: chat[0]
        d._click_ctrl = lambda *a, **k: True
        d._clip_set = lambda value: (clip.__setitem__(0, value), setattr(edit, "clip", value))

        hooks = {}
        def activate(w):
            cb = hooks.get("activate")
            if cb:
                cb()
        d._activate = activate

        gui_ns = {"Optional": typing.Optional, "time": SimpleNamespace(sleep=lambda *_: None, time=lambda: 1.0),
                  "rhythm": SimpleNamespace(gate=lambda *a: None, nap=lambda *a: None,
                                             point=lambda rc: (int((rc[0]+rc[2])/2), int((rc[1]+rc[3])/2))),
                  "wxlog": wxlog, "WxResponse": WxResponse, "VK_RETURN": 13}
        GUI = type("FixtureGUI", (), {})
        GUI.click_send = vendor_function("vendor/wechatauto/guia.py", "click_send", gui_ns)
        GUI.at_member = vendor_function("vendor/wechatauto/guia.py", "at_member", gui_ns)
        GUI._pending_text_ok = vendor_function("vendor/wechatauto/guia.py", "_pending_text_ok", gui_ns)

        uia_mod = ModuleType("wechatauto.uia_driver")
        uia_mod.WeChatUIA = Driver
        uia_mod.MAIN_CLASSES = ns["MAIN_CLASSES"]
        uia_mod.CHAT_WINDOW_CLASSES = ns["CHAT_WINDOW_CLASSES"]
        uia_mod.HISTORY_WINDOW_CLASSES = ns["HISTORY_WINDOW_CLASSES"]
        uia_mod._title_is_main = lambda t: t in ("微信", "Weixin")
        uia_mod._acc = acc
        pkg = ModuleType("wechatauto")
        pkg.uia_driver = uia_mod
        guia_mod = ModuleType("wechatauto.guia")
        guia_mod.WeChatGUI = GUI
        guia_mod.WxResponse = WxResponse
        guia_mod.time = SimpleNamespace(sleep=lambda *_: None, time=lambda: 1.0)
        guia_mod.rhythm = gui_ns["rhythm"]
        pkg.guia = guia_mod

        self.enterContext(patch.dict(sys.modules, {"win32gui": win32gui, "wechatauto": pkg,
                                                  "wechatauto.uia_driver": uia_mod,
                                                  "wechatauto.guia": guia_mod}))
        log_mock = Mock()
        compat.log = log_mock
        self.assertTrue(compat.apply(verbose=False))

        d._win = root_holder[0]
        return SimpleNamespace(d=d, edit=edit, pid=pid, chat=chat, hooks=hooks, fg=self.fg,
                               compat=compat, log_mock=log_mock, wxlog=wxlog, GUI=GUI,
                               root_holder=root_holder, clip=clip)


class BoundWindowGuardTests(DriverAndGuiCase):
    def test_find_main_keeps_upstream_pid_and_root_handle_checks(self):
        for kind in ("pid", "root"):
            with self.subTest(kind=kind):
                env = self.make_env()
                d = env.d
                if kind == "pid":
                    d._pid_from_hwnd = lambda h: 999
                else:
                    env.root_holder[0] = SimpleNamespace(NativeWindowHandle=999, ClassName="mmui::MainWindow")
                    d._win = env.root_holder[0]
                self.assertIsNone(d._find_main())

    def test_pid_change_during_ensure_window_never_pastes_or_enters(self):
        env = self.make_env()
        env.hooks["activate"] = lambda: env.pid.__setitem__(0, 789)
        self.assertFalse(env.d.send_text("1234567890"))
        self.assertEqual((env.edit.paste_count, env.edit.enter_count), (0, 0))

    def test_root_handle_change_during_ensure_window_never_pastes_or_enters(self):
        env = self.make_env()
        other = SimpleNamespace(NativeWindowHandle=999, ClassName="mmui::MainWindow")
        def swap_root():
            env.root_holder[0] = other
            env.d._win = other
        env.hooks["activate"] = swap_root
        self.assertFalse(env.d.send_text("1234567890"))
        self.assertEqual((env.edit.paste_count, env.edit.enter_count), (0, 0))

    def test_chat_switch_or_unreadable_chat_during_prepare_stops_input(self):
        for mode in ("switch", "unreadable"):
            with self.subTest(mode=mode):
                env = self.make_env()
                def change():
                    env.chat[0] = "another-room" if mode == "switch" else None
                env.hooks["activate"] = change
                self.assertFalse(env.d.send_text("1234567890"))
                self.assertEqual((env.edit.paste_count, env.edit.enter_count), (0, 0))

    def test_focus_loss_before_paste_and_after_paste_never_enters(self):
        env = self.make_env()
        env.hooks["activate"] = lambda: env.fg.__setitem__(0, 999)
        self.assertFalse(env.d.send_text("1234567890"))
        self.assertEqual((env.edit.paste_count, env.edit.enter_count), (0, 0))

        env = self.make_env()
        env.edit.on_paste = lambda edit: env.fg.__setitem__(0, 999)
        self.assertFalse(env.d.send_text("1234567890"))
        self.assertEqual(env.edit.paste_count, 1)
        self.assertEqual(env.edit.enter_count, 0)

    def test_strict_readback_blocks_partial_and_unreadable_without_logging_body(self):
        for kind in ("partial", "unreadable"):
            with self.subTest(kind=kind):
                env = self.make_env()
                if kind == "partial":
                    env.edit.on_paste = lambda edit: setattr(edit, "value", "12345")
                else:
                    def unreadable(edit):
                        edit.value = None
                        edit.GetValuePattern = Mock(side_effect=RuntimeError("no value"))
                        edit.GetLegacyIAccessiblePattern = Mock(side_effect=RuntimeError("no legacy"))
                    env.edit.on_paste = unreadable
                self.assertFalse(env.d._paste_landed(env.edit, "1234567890")[0])
                self.assertFalse(env.d.send_text("1234567890"))
                self.assertEqual(env.edit.enter_count, 0)
                logged = repr([c.args for m in (env.wxlog.warning, env.wxlog.debug,
                                               env.log_mock.warning) for c in m.call_args_list])
                self.assertNotIn("12345", logged)

    def test_legacy_only_value_is_shared_and_unknown_differs_from_empty(self):
        from send_input import input_value
        env = self.make_env()
        d = env.d
        ctrl = SimpleNamespace(
            GetValuePattern=lambda: SimpleNamespace(Value=""),
            GetLegacyIAccessiblePattern=lambda: SimpleNamespace(Value="legacy-body"))
        uia = SimpleNamespace(_chat_input=lambda: ctrl)
        self.assertEqual(input_value(uia), "legacy-body")
        self.assertEqual(d._read_edit_value(ctrl), "legacy-body")
        ctrl.GetLegacyIAccessiblePattern = lambda: SimpleNamespace(Value="")
        self.assertEqual(input_value(uia), "")
        ctrl.GetValuePattern = Mock(side_effect=RuntimeError("none"))
        ctrl.GetLegacyIAccessiblePattern = Mock(side_effect=RuntimeError("none"))
        self.assertIsNone(input_value(uia))
        self.assertIsNone(d._read_edit_value(ctrl))

    def test_newlines_and_inline_emoji_match_strictly(self):
        from send_input import pending_reply
        self.assertTrue(pending_reply("hello\r\nworld", "hello\nworld"))
        self.assertTrue(pending_reply("你好\ufffc", "你好[微笑]"))
        self.assertFalse(pending_reply("别的内容\ufffc", "你好[微笑]"))
        env = self.make_env()
        env.edit.on_paste = lambda edit: setattr(edit, "value", "你好\ufffc\r\n第二行")
        self.assertTrue(env.d.send_text("你好[微笑]\n第二行"))
        self.assertEqual(env.edit.enter_count, 1)

    def test_bridge_uia_send_preserves_driver_pre_submit_stop_without_replay(self):
        for mode in ("pid", "blur_after_paste"):
            with self.subTest(mode=mode):
                env = self.make_env()
                if mode == "pid":
                    env.hooks["activate"] = lambda: env.pid.__setitem__(0, 789)
                else:
                    env.edit.on_paste = lambda edit: env.fg.__setitem__(0, 999)
                runtime, _g, _uia, methods = self.runtime()
                runtime.gui._get_uia.return_value = env.d
                runtime.UIA_CACHE["u"] = env.d
                with send_attempt.logical_operation() as operation:
                    returned = methods["uia_send"](runtime, "1234567890", "fixture-room", "fixture-peer")
                self.assertFalse(returned)
                self.assertEqual(operation.result.status, "cancelled")
                self.assertFalse(operation.result.may_have_sent)
                self.assertEqual(env.edit.enter_count, 0)


class StrictGuiReadbackTests(DriverAndGuiCase):
    def test_guia_pending_text_check_never_passes_unreadable_or_mismatched(self):
        env = self.make_env()
        gui = env.GUI()
        gui._get_uia = lambda: env.d
        env.edit.value = "12345"
        self.assertFalse(gui._pending_text_ok("1234567890"))
        env.edit.GetValuePattern = Mock(side_effect=RuntimeError("lost"))
        self.assertFalse(gui._pending_text_ok("1234567890"))

class KeyboardFocusGuardTests(SafeFixture):
    def run_keyboard(self, lose_at):
        runtime, g, uia, methods = self.runtime()
        runtime.ACCOUNT["hwnd"] = 123
        runtime.db = SimpleNamespace(account="fixture-account", wxid="fixture-self",
            get_messages=lambda *a, **k: [{"create_time": 10001, "content": "fixture text",
                                           "sender_username": "fixture-self"}])
        fg = [123]
        body_clip = [False]
        ctrl_down = [False]
        events = []

        def set_clip(cf, value):
            if value == "fixture text":
                body_clip[0] = True
                if lose_at == "after_clip":
                    fg[0] = 999

        def key_event(vk, scan, flags, extra):
            if vk == 17:
                ctrl_down[0] = flags != 2
            if vk == ord("V") and flags == 0 and ctrl_down[0] and body_clip[0]:
                events.append("paste")
            if vk == ord("V") and flags == 2 and body_clip[0] and lose_at == "after_paste":
                fg[0] = 999
            if vk == 13 and flags == 0 and body_clip[0]:
                events.append("enter")

        native = SimpleNamespace(GetForegroundWindow=lambda: fg[0],
                                 SetForegroundWindow=lambda h: fg.__setitem__(0, h),
                                 SwitchToThisWindow=lambda *a: None,
                                 keybd_event=key_event)
        clipboard = SimpleNamespace(OpenClipboard=Mock(), CloseClipboard=Mock(), EmptyClipboard=Mock(),
                                    GetClipboardData=Mock(return_value="old-clip"),
                                    SetClipboardData=set_clip, CF_UNICODETEXT=13)
        modules = {"win32api": SimpleNamespace(), "win32gui": SimpleNamespace(),
                   "win32con": SimpleNamespace(VK_CONTROL=17, VK_RETURN=13, VK_MENU=18),
                   "win32clipboard": clipboard}
        with patch.dict(sys.modules, modules), \
                patch.object(ctypes, "windll", SimpleNamespace(user32=native), create=True):
            with send_attempt.logical_operation() as operation:
                returned = methods["keyboard_send"](runtime, "fixture text", "fixture-room", "fixture-peer")
        return returned, operation.result, events

    def test_focus_loss_after_body_clipboard_never_pastes_or_enters(self):
        returned, result, events = self.run_keyboard("after_clip")
        self.assertFalse(returned)
        self.assertNotIn("paste", events)
        self.assertNotIn("enter", events)
        self.assertIn(result.status, ("not_sent", "cancelled"))
        self.assertFalse(result.may_have_sent)

    def test_focus_loss_after_paste_never_sends_enter(self):
        returned, result, events = self.run_keyboard("after_paste")
        self.assertIn("paste", events)
        self.assertNotIn("enter", events)
        self.assertTrue(returned)
        self.assertEqual(result.status, "uncertain")
        self.assertTrue(result.may_have_sent)

    def test_keyboard_focus_kept_still_confirms_once(self):
        returned, result, events = self.run_keyboard(None)
        self.assertTrue(returned)
        self.assertEqual(result.status, "confirmed")
        self.assertEqual(events, ["paste", "enter"])


class MentionResultTests(DriverAndGuiCase):
    def make_gui(self, env, behavior="clears", found=True, open_ok=True):
        gui = env.GUI()
        gui.main_hwnd = 123
        gui._send_attempted = False
        gui._pending_text = None
        gui._last_input_box = (0, 400, 800, 500)
        gui.ensure_visible = lambda: True
        gui.open_chat = Mock(return_value=open_ok)
        gui.focus_input = Mock(return_value=True)
        gui.get_input_box = lambda: (0, 400, 800, 500)
        gui.right_pane_left, gui.render_w, gui.render_h = 0, 800, 600
        gui.origin_x, gui.origin_y = 0, 0
        gui.ocr = lambda rect: [("成员甲", 10, 410, 60, 20)] if found else []
        gui.wx_click = Mock()
        gui._get_uia = lambda: env.d
        gui._input_box_has_text = lambda box=None: bool(env.edit.value)
        def input_text(value):
            gui._pending_text = value
            env.edit.value = ("12345" if behavior == "partial" else value)
            return True
        gui.input_text = Mock(side_effect=input_text)
        def key(vk, **kwargs):
            if vk == 13:
                env.edit.enter_count += 1
                if behavior == "clears":
                    env.edit.value = ""
        gui._input = SimpleNamespace(type_unicode=Mock(), key=key)
        return gui

    def test_vendor_at_member_distinguishes_refusal_uncertainty_and_submission(self):
        env = self.make_env()
        refused = self.make_gui(env, behavior="partial")
        env.edit.value = ""
        self.assertFalse(refused.at_member("成员甲", "1234567890", who=None, verify=False))
        self.assertEqual(env.edit.enter_count, 0)
        self.assertIn(getattr(refused, "_whale_at_status", None), ("not_sent", "cancelled"))

        env = self.make_env()
        residue = self.make_gui(env, behavior="residue")
        self.assertFalse(residue.at_member("成员甲", "1234567890", who=None, verify=False))
        self.assertEqual(env.edit.enter_count, 1)
        self.assertEqual(getattr(residue, "_whale_at_status", None), "uncertain")

        env = self.make_env()
        ok_gui = self.make_gui(env, behavior="clears")
        self.assertTrue(ok_gui.at_member("成员甲", "1234567890", who=None, verify=False))
        self.assertEqual(getattr(ok_gui, "_whale_at_status", None), "submitted")

    def test_missing_member_and_failed_reopen_stop_every_later_step(self):
        env = self.make_env()
        missing = self.make_gui(env, found=False)
        self.assertFalse(missing.at_member("成员甲", "正文", who=None, verify=False))
        missing.input_text.assert_not_called()
        self.assertEqual(env.edit.enter_count, 0)

        env = self.make_env()
        failed_open = self.make_gui(env, open_ok=False)
        self.assertFalse(failed_open.at_member("成员甲", "正文", who="目标群", verify=False))
        failed_open.focus_input.assert_not_called()
        failed_open.input_text.assert_not_called()
        self.assertEqual(env.edit.enter_count, 0)

    def bridge_mention(self, behavior, found=True):
        env = self.make_env()
        gui = self.make_gui(env, behavior=behavior, found=found)
        env.edit.value = ""
        runtime, g, uia, methods = self.runtime()
        runtime.gui.at_member = gui.at_member
        runtime.gui.open_chat = gui.open_chat
        # send_at 预检读取当前会话与空输入框；驱动的 _chat_input 指向同一个 edit。
        with send_attempt.logical_operation():
            returned = methods["send_at"](runtime, "成员甲", "1234567890", "fixture-room", "fixture-peer")
            result = send_attempt.last_result()
        gui.open_chat.assert_not_called()
        return returned, result, env, gui

    def test_bridge_send_at_uses_real_phase_outcome_without_renavigation(self):
        returned, result, _, _ = self.bridge_mention("partial")
        self.assertFalse(returned)
        self.assertNotEqual(result.status, "submitted")
        self.assertFalse(result.may_have_sent)

        returned, result, _, _ = self.bridge_mention("residue")
        self.assertEqual(result.status, "uncertain")
        self.assertTrue(returned)

        returned, result, _, _ = self.bridge_mention("clears")
        self.assertTrue(returned)
        self.assertEqual(result.status, "submitted")

        returned, result, _, gui = self.bridge_mention("clears", found=False)
        self.assertFalse(returned)
        gui.input_text.assert_not_called()

    def flow_result(self, behavior, found=True):
        returned, _unused, _env, _gui = None, None, None, None
        # 在同一个逻辑会话里驱动真实 send_at，供 receiver 读取新鲜 last_result。
        env_drv = self.make_env()
        gui = self.make_gui(env_drv, behavior=behavior, found=found)
        env_drv.edit.value = ""
        runtime, _g, _uia, methods = self.runtime()
        runtime.gui.at_member = gui.at_member
        runtime.gui.open_chat = gui.open_chat

        helper = user_flows.BridgeUserFlows(methodName="test_unconfirmed_mention_does_not_replay_as_text_or_send_attachment")
        flow_env, _, sent, stickers, _ = helper.env()
        flow_env.update(self_mention_names=lambda _: [], cancel_reply_sticker=Mock(return_value=True),
                        _report_delivery=Mock(), STICKER_TEST_ON=True)
        flow_env["send_at"] = Mock(side_effect=lambda *args: methods["send_at"](runtime, *args))
        flow_env["LOCAL_HTTP"].post = Mock(return_value=user_flows.Response({
            "action": "reply", "reply": "第一条", "bubbles": ["第一条", "第二条"], "mention": "成员甲",
            "deliveryId": "ab" * 16, "sticker": {"id": "demo"}, "ok": True}))
        msg = helper.message()
        msg["username"] = "synthetic@chatroom"
        user_flows.function("on_message_inner", flow_env)(msg, None)
        return sent, stickers, flow_env["send_at"].call_count, flow_env["cancel_reply_sticker"].call_count

    def test_receiver_schedules_bubbles_and_stickers_only_from_real_result(self):
        sent, stickers, at_calls, cancel_calls = self.flow_result("partial")
        self.assertEqual((sent, stickers, at_calls), ([], [], 1))
        self.assertGreaterEqual(cancel_calls, 1)

        sent, stickers, _, _ = self.flow_result("residue")
        self.assertEqual((sent, stickers), ([], []))

        sent, stickers, _, _ = self.flow_result("clears", found=False)
        self.assertEqual((sent, stickers), ([], []))

        sent, stickers, _, _ = self.flow_result("clears")
        self.assertEqual(sent, ["第二条"])
        self.assertEqual(len(stickers), 1)


if __name__ == "__main__":
    unittest.main()
