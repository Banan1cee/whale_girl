# -*- coding: utf-8 -*-
"""拍一拍发送：拍不到就跳过，绝不能让全局发送锁 / 消息 worker 跟着卡死。

BUGS #127 的故障路径会在头像探测或原生菜单调用中卡住。只检查 Python 截止时间
无法打断 UIA/COM 调用，旧实现会遗留线程或长期持有 `send_lock`。

修复后的契约（这几条就是回归线）：
  1. UIA 初始化、头像探测与菜单操作都在有硬超时的独立进程里运行；
  2. 探测期间不占全局 send_lock，其它会话必须还能发消息；
  3. 当前界面没有可拍对象、或者目标会话根本不是当前会话时，直接跳过：
     不右键、不点击、不留锁、不抛异常；
  4. 失败后要退避，不能每条消息都把截屏/翻屏这套重活重来一遍。

拍一拍复用 ``wechatauto.poke()`` 的头像定位和菜单识别；超时后等待工作进程退出，
再释放发送锁，且不重试提交状态未知的操作。
"""

import sys
import subprocess
import threading
import time
import types
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT / 'bridge') not in sys.path:
    sys.path.insert(0, str(ROOT / 'bridge'))

import engine  # noqa: E402
import sender_mixin  # noqa: E402
import window_mixin  # noqa: E402


def _stub_third_party():
    """假掉 wechatauto / uiautomation 这类要真微信环境才能用的模块。

    和 tests/test_uia_recovery.py 的做法一致：只伪造 OS / 第三方边界，
    被测的 sender_mixin 用的是仓库里的真实代码。
    """
    rhythm = types.ModuleType('wechatauto.rhythm')
    rhythm.nap = lambda seconds=0.0: None          # 拟人节奏在测试里不能真睡
    wechatauto = types.ModuleType('wechatauto')
    wechatauto.rhythm = rhythm
    wechatauto.uia_driver = types.ModuleType('wechatauto.uia_driver')
    uiautomation = types.ModuleType('uiautomation')
    uiautomation.SendKeys = lambda keys: None
    return {
        'wechatauto': wechatauto,
        'wechatauto.rhythm': rhythm,
        'wechatauto.uia_driver': wechatauto.uia_driver,
        'uiautomation': uiautomation,
    }


class _Logs:
    def __init__(self):
        self.lines = []

    def __call__(self, *args, **kwargs):
        self.lines.append(' '.join(str(a) for a in args if not isinstance(a, (dict, list))))

    def clear(self):
        del self.lines[:]

    def text(self):
        return '\n'.join(self.lines)


class _Acks:
    """假的内核 HTTP 客户端：记录桥接回执（/api/pat/ack）。"""

    def __init__(self):
        self.calls = []

    def post(self, url, headers=None, json=None, timeout=None, **kwargs):
        self.calls.append({'url': url, 'headers': headers or {}, 'json': json or {}, 'timeout': timeout})
        return types.SimpleNamespace(status_code=200, json=lambda: {'ok': True})

    def pat_acks(self):
        return [c for c in self.calls if 'pat/ack' in c['url']]


class _MessageList:
    """消息列表控件：真机上的 GetChildren / WheelUp 都可能卡在原生 UIA 上。"""

    def __init__(self):
        self.wheels = 0

    def WheelUp(self, **kwargs):
        self.wheels += 1
        return True


class _FakeUIA:
    """模拟 wechatauto.uia_driver.WeChatUIA 的拍一拍接口。"""

    def __init__(self, chat='目标昵称', open_ok=True, avatar=(120, 140), poke_ok=True):
        self.chat = chat
        self.open_ok = open_ok
        self.avatar = avatar
        self.poke_ok = poke_ok
        self.hwnd = 4242
        self.message_list = _MessageList()
        self._win = types.SimpleNamespace(NativeWindowHandle=4242)
        self.win = self._win
        self.open_calls = 0
        self.find_avatar_calls = 0
        self.poke_calls = 0
        self.poke_who = 'unset'
        self.scroll_bottom_calls = 0

    def current_chat(self):
        return self.chat

    def open_chat(self, keyword):
        self.open_calls += 1
        if self.open_ok:
            if isinstance(keyword, (list, tuple)):
                self.chat = str(keyword[0]) if keyword else ''
            else:
                self.chat = str(keyword)
        return self.open_ok

    def ensure_window(self):
        return True

    def _message_list(self):
        return self.message_list

    def scroll_message_list_to_bottom(self, max_rounds=20):
        self.scroll_bottom_calls += 1
        return True

    def _find_friend_avatar(self, dpi=96):
        self.find_avatar_calls += 1
        return self.avatar

    def poke(self, who=None):
        self.poke_calls += 1
        self.poke_who = who
        return bool(self.poke_ok)


def _new_bridge(u, logs):
    """把真实的 SenderMixin / WindowMixin 挂到假对象上，只替换外部协作者。"""

    class _Bridge(sender_mixin.SenderMixin, window_mixin.WindowMixin):
        pass

    bridge = _Bridge()
    bridge.send_lock = threading.Lock()
    bridge.gui_lock = threading.Lock()
    bridge.PAT_LAST = {}
    bridge.PAT_SENT = {}
    bridge.bot_url = 'http://127.0.0.1:8787/webhook/wechat'
    bridge.token = 'bridge-token-for-test'
    bridge.ACCOUNT = {'hwnd': 4242, 'pid': 1, 'verified': True}
    bridge.gui = types.SimpleNamespace(_get_uia=lambda: u)
    bridge.identity_checks = []
    bridge.force_calls = []
    def fake_pat_worker(args, input=None, **kwargs):
        request = __import__('json').loads(input.decode('utf-8'))
        if u.hwnd != request['hwnd']:
            payload = {'ok': False, 'reason': 'window_mismatch'}
        elif request['mode'] == 'probe':
            if not callable(getattr(u, 'poke', None)):
                payload = {'ok': False, 'reason': 'wechatauto_api_missing'}
                return types.SimpleNamespace(returncode=0, stdout=__import__('json').dumps(payload).encode('utf-8'))
            if u.chat != request['chat']:
                if request.get('allow_open') and u.open_chat(request['keys']):
                    pass
                else:
                    payload = {'ok': False, 'reason': 'chat_not_opened' if request.get('allow_open') else 'send_busy'}
                    return types.SimpleNamespace(returncode=0, stdout=__import__('json').dumps(payload).encode('utf-8'))
            avatar = u._find_friend_avatar()
            if avatar is None:
                u.message_list.WheelUp()
                avatar = u._find_friend_avatar()
                u.scroll_message_list_to_bottom(max_rounds=3)
            payload = {'ok': avatar is not None, 'reason': 'row_found' if avatar is not None else 'no_friend_row'}
        elif not callable(getattr(u, 'poke', None)):
            payload = {'ok': False, 'reason': 'wechatauto_api_missing'}
        elif u.chat != request['chat']:
            payload = {'ok': False, 'reason': 'chat_mismatch'}
        else:
            u.poke_calls += 1
            u.poke_who = None
            payload = {'ok': bool(u.poke_ok), 'reason': 'submitted' if u.poke_ok else 'poke_failed'}
        return types.SimpleNamespace(returncode=0, stdout=__import__('json').dumps(payload).encode('utf-8'))
    bridge._pat_worker_run = fake_pat_worker
    bridge.snapshot_win_state = lambda: {'hwnd': 4242, 'iconic': False, 'fg': 0}
    bridge.restore_win_state = lambda snap: None
    # 这些在真机上分别是账号 / 发言范围 / 窗口 / 会话名模块
    bridge._pat_feature_on = lambda: True
    bridge.ui_chat_name = lambda username, shown='': '目标昵称'
    bridge.aliases_for = lambda username, shown='': ['目标昵称']
    bridge.account_send_allowed = lambda where, engine=None: True
    bridge.send_policy_allows = lambda username, shown='': True
    bridge.chat_paused = lambda username: False
    bridge.is_self_chat = lambda username: False
    bridge.bind_gui_window = lambda gui: None
    bridge.find_weixin_hwnd = lambda: 0
    bridge._require_chat_identity = lambda uu, who, keys, where: bridge.identity_checks.append(where)

    def fake_force(fn, *, require_foreground=False, normalize=True):
        bridge.force_calls.append((bool(require_foreground), bool(normalize)))
        if not require_foreground:
            raise AssertionError('拍一拍点击必须复用要求前台的安全激活')
        if normalize:
            raise AssertionError('拍一拍不应为了点击顺手改变微信窗口尺寸')
        return fn()

    bridge.force_send_foreground = fake_force
    bridge.logs = logs
    return bridge


class PatSendTests(unittest.TestCase):
    def setUp(self):
        self._modules = patch.dict(sys.modules, _stub_third_party())
        self._modules.start()
        self.addCleanup(self._modules.stop)
        self.logs = _Logs()
        self.acks = _Acks()
        self._saved = (
            engine.log, engine.log_warn, engine.log_error, engine.log_throttled,
            engine.CURRENT_CONFIG, engine.BACKGROUND_SEND, engine.MOMENTS_FORCE_FOREGROUND,
            engine.LOCAL_HTTP,
        )
        engine.log = self.logs
        engine.log_warn = self.logs
        engine.log_error = self.logs
        engine.log_throttled = lambda key, *args, **kwargs: self.logs(*args)
        engine.LOCAL_HTTP = self.acks
        # 冷却置 0，让每个用例都能真的走到发送逻辑
        engine.CURRENT_CONFIG = {'features': {'pat': True}, 'pat': {'cooldownSec': 0}}
        engine.BACKGROUND_SEND = True
        engine.MOMENTS_FORCE_FOREGROUND = False

    def tearDown(self):
        (engine.log, engine.log_warn, engine.log_error, engine.log_throttled,
         engine.CURRENT_CONFIG, engine.BACKGROUND_SEND, engine.MOMENTS_FORCE_FOREGROUND,
         engine.LOCAL_HTTP) = self._saved


    # ---- BUGS #128：拍没拍到都要给内核回执 ----
    def test_failed_pat_reports_result_to_kernel(self):
        u = _FakeUIA(avatar=None)
        bridge = _new_bridge(u, self.logs)
        self.assertIs(bridge.send_pat('目标昵称', 'peer_wxid', pat_id='pat-abc-1'), False)
        acks = self.acks.pat_acks()
        self.assertEqual(len(acks), 1, '拍不到也要回执，否则内核会把额度扣掉还以为是拍到了')
        payload = acks[0]['json']
        self.assertEqual(payload['patId'], 'pat-abc-1')
        self.assertEqual(payload['chatId'], 'peer_wxid')
        self.assertIs(payload['ok'], False)
        self.assertEqual(payload['reason'], 'no_friend_row')
        self.assertEqual(acks[0]['url'], 'http://127.0.0.1:8787/api/pat/ack')
        self.assertEqual(acks[0]['headers'].get('x-bot-token'), 'bridge-token-for-test')

    def test_successful_pat_reports_ok_to_kernel(self):
        u = _FakeUIA(avatar=(120, 140), poke_ok=True)
        bridge = _new_bridge(u, self.logs)
        self.assertIs(bridge.send_pat('目标昵称', 'peer_wxid', pat_id='pat-abc-2'), True)
        acks = self.acks.pat_acks()
        self.assertEqual(len(acks), 1)
        self.assertEqual(acks[0]['json']['patId'], 'pat-abc-2')
        self.assertIs(acks[0]['json']['ok'], True)
        self.assertEqual(acks[0]['json']['reason'], 'sent')
        self.assertEqual(u.poke_calls, 1)


    def test_pat_without_receipt_id_does_not_call_kernel(self):
        u = _FakeUIA(avatar=None)
        bridge = _new_bridge(u, self.logs)
        bridge.send_pat('目标昵称', 'peer_wxid')
        self.assertEqual(self.acks.pat_acks(), [], '旧调用方没有单号时不要凭空造回执')

    def test_identity_recheck_blocks_stale_chat_before_poke(self):
        u = _FakeUIA(avatar=(120, 140), poke_ok=True)
        bridge = _new_bridge(u, self.logs)

        original_worker = bridge._pat_worker_run
        def switched_chat(args, input=None, **kwargs):
            request = __import__('json').loads(input.decode('utf-8'))
            if request['mode'] == 'poke':
                return types.SimpleNamespace(returncode=0, stdout=b'{"ok":false,"reason":"chat_mismatch"}')
            return original_worker(args, input=input, **kwargs)
        bridge._pat_worker_run = switched_chat
        self.assertIs(bridge.send_pat('目标昵称', 'peer_wxid', pat_id='pat-stale-1'), False)
        self.assertEqual(u.poke_calls, 0, '拿锁后必须重新核对会话，不能让 poke 拍到别人')
        self.assertEqual(self.acks.pat_acks()[0]['json']['reason'], 'chat_mismatch')

    def test_bound_window_mismatch_skips_poke(self):
        u = _FakeUIA(avatar=(120, 140), poke_ok=True)
        u.hwnd = 5555
        bridge = _new_bridge(u, self.logs)
        self.assertIs(bridge.send_pat('目标昵称', 'peer_wxid', pat_id='pat-win-1'), False)
        self.assertEqual(u.find_avatar_calls, 0, '窗口没绑到已确认账号时不能开始探测/点击')
        self.assertEqual(u.poke_calls, 0)
        self.assertEqual(self.acks.pat_acks()[0]['json']['reason'], 'window_mismatch')

    def test_missing_wechatauto_poke_api_fails_cleanly(self):
        u = _FakeUIA(avatar=(120, 140), poke_ok=True)
        u.poke = None
        bridge = _new_bridge(u, self.logs)
        self.assertIs(bridge.send_pat('目标昵称', 'peer_wxid', pat_id='pat-api-1'), False)
        self.assertEqual(u.find_avatar_calls, 0)
        self.assertFalse(bridge.send_lock.locked() or bridge.gui_lock.locked())
        self.assertEqual(self.acks.pat_acks()[0]['json']['reason'], 'wechatauto_api_missing')


if __name__ == '__main__':
    unittest.main(verbosity=2)
