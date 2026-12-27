"""心跳只读已核验窗口的会话树。发送驱动及其缓存不提供可用性证据。"""
import threading
from typing import NamedTuple


PROBE_SECONDS = 0.6
RETRY_SECONDS = 120


class UiaStatus(NamedTuple):
    state: str
    bridge_integrity: str = 'unknown'
    wechat_integrity: str = 'unknown'

    @property
    def available(self):
        if self.state == 'ready':
            return True
        if self.state in ('window_unavailable', 'not_ready', 'permission_mismatch'):
            return False
        return None


class _Target(NamedTuple):
    account: str
    wxid: str
    selected: str
    verified: bool
    hwnd: int
    pid: int


def _permissions(pid):
    try:
        from process_integrity import bridge_integrity
        return bridge_integrity(pid)
    except (ImportError, OSError, ValueError):
        # 旧运行库或令牌不可读不等于两边权限不一致。
        return {}


class PassiveUiaProbe:
    """每个心跳循环复用一个 COM 线程。原生调用卡住时不排队、不补开线程。"""

    def __init__(self, runtime, engine):
        self.runtime = runtime
        self.engine = engine
        self._request = threading.Event()
        self._done = threading.Event()
        self._done.set()
        self._closed = False
        self._thread = None
        self._last_target = None
        self._last_failure = UiaStatus('unknown')
        self._had_driver = False
        self._retry_at = 0
        self._failures = 0

    def close(self):
        self._closed = True
        self._request.set()

    def _target(self):
        r = self.runtime
        account = r.ACCOUNT.copy()
        return _Target(r.db.account, r.db.wxid, getattr(r, 'acct', ''), bool(account.get('verified')),
                       account.get('hwnd') or 0, account.get('pid') or 0)

    def current(self):
        return self._last_target == self._target()

    def _busy(self):
        return self.engine.SEND_STATE.get('active') or self.runtime.foreground_is_moments()

    def _read(self):
        r = self.runtime
        if self._busy():
            return UiaStatus('checking')
        if not r.try_confirm_account_window_passive():
            return UiaStatus('account_pending')
        target = self._target()
        if not target.verified or not target.hwnd or not target.pid:
            return UiaStatus('account_pending')
        # 预热未就绪时本轮可能刚确认了窗口。只接受随后实际读取的这个目标。
        if target[:3] != self._requested[:3]:
            return UiaStatus('checking')
        self._read_target = target
        pid = r.verified_wechat_pid()
        if pid != target.pid or not r.wechat_window_alive():
            return UiaStatus('window_unavailable')
        if self._closed or self.engine.time.monotonic() >= self._deadline:
            return UiaStatus('timeout')
        info = _permissions(pid)
        levels = info.get('bridge_integrity', 'unknown'), info.get('wechat_integrity', 'unknown')
        if target != self._target() or pid != r.verified_wechat_pid() or self._busy():
            return UiaStatus('checking')
        if info.get('permission_mismatch') is True:
            return UiaStatus('permission_mismatch', *levels)
        if self._closed or self.engine.time.monotonic() >= self._deadline:
            return UiaStatus('timeout')
        tree = self.engine.uia_boot.tree_state(target.hwnd, timeout=PROBE_SECONDS, account_window=True)
        if target != self._target() or pid != r.verified_wechat_pid() or self._busy():
            return UiaStatus('checking')
        if tree == 'ok':
            return UiaStatus('ready', *levels)
        if tree in ('shell', 'login'):
            return UiaStatus('not_ready', *levels)
        return UiaStatus('probe_error', *levels)

    def _worker(self):
        while True:
            self._request.wait()
            self._request.clear()
            if self._closed:
                return
            try:
                self._result = self._read()
            except Exception as exc:
                self._result = UiaStatus('probe_error')
                self.engine.log_warn('UIA 被动检查异常：type=%s' % type(exc).__name__)
            finally:
                self._done.set()

    def sample(self):
        if self._busy():
            return UiaStatus('checking')
        target = self._target()
        now = self.engine.time.monotonic()
        # 实际发送/预热刚建好驱动可以提前复查，但仍要有本轮会话树证据。
        has_driver = self.runtime.UIA_CACHE.get('u') is not None
        if target != self._last_target or (has_driver and not self._had_driver):
            self._retry_at = self._failures = 0
        self._had_driver = has_driver
        if not self._done.is_set():
            return UiaStatus('timeout')
        if now < self._retry_at:
            return self._last_failure
        if self._thread is None:
            worker = threading.Thread(target=self._worker, daemon=True, name='uia-heartbeat')
            worker.start()
            self._thread = worker
        # 上一轮超时即作废。即使迟到的结果是 ok，也只能由本轮重新证明。
        self._deadline = now + PROBE_SECONDS
        self._requested = self._read_target = target
        self._done.clear()
        self._request.set()
        remaining = max(0, self._deadline - self.engine.time.monotonic())
        if not self._done.wait(remaining) or self.engine.time.monotonic() >= self._deadline:
            status = UiaStatus('timeout')
        else:
            status = self._result
            target = self._read_target
        if self._target() != target:
            return UiaStatus('checking')
        self._last_target = target
        if status.state == 'ready':
            self._failures = self._retry_at = 0
        elif status.state != 'checking':
            self._failures += 1
            if self._failures >= 3:
                self._last_failure = status
                self._retry_at = now + RETRY_SECONDS
                if self._failures == 3:
                    self.engine.log_warn('[!] UIA 连续三次未就绪，暂停后台检查两分钟后自动重试。实际发送仍单独核验。')
        return status
