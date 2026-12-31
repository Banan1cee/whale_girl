"""心跳检查已核验窗口的会话树，微信 4.2.2.16 空壳时仅恢复已预热或已核实数据库归属的窗口。发送驱动及其缓存不提供可用性证据。"""
import os
import threading
from typing import NamedTuple


PROBE_SECONDS = 0.6
ACCOUNT_RETRY_SECONDS = 60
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


def _expanded(hwnd):
    try:
        import win32gui
        return win32gui.IsWindowVisible(hwnd) and not win32gui.IsIconic(hwnd)
    except Exception:
        return False


def own_integrity():
    """微信进程还未确认时，仅报告本进程的权限。"""
    try:
        from process_integrity import integrity
        return integrity(os.getpid())
    except (ImportError, OSError, ValueError, AttributeError):
        return 'unknown'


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
        self._account_pending = False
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

    def _recover_shell(self, target):
        r = self.runtime
        warm = getattr(r, '_UIA_READY', {}).get('res') or {}
        warmed = (warm.get('ok') and warm.get('hwnd') == target.hwnd
                  and warm.get('pid') == target.pid)
        if warmed:
            if warm.get('version') != '4.2.2.16':
                return 'shell'
        elif (not target.selected or target.selected != target.account
              or r.ACCOUNT.get('why') != '微信进程持有该账号数据库'):
            return 'shell'
        if not _expanded(target.hwnd) or not r.send_lock.acquire(blocking=False):
            return 'shell'
        try:
            if (self._closed or self._busy() or self._target() != target
                    or r.verified_wechat_pid() != target.pid
                    or self.engine.time.monotonic() >= self._deadline):
                return 'shell'
            boot = self.engine.uia_boot
            # 登录晚于预热或微信重启时，旧进程的版本和句柄都不能沿用。
            if not warmed:
                win = boot.pick_window(target.hwnd, strict=True)
                if (not win or win['hwnd'] != target.hwnd or win['pid'] != target.pid
                        or win.get('version') != '4.2.2.16' or self._target() != target
                        or self._busy() or self.engine.time.monotonic() >= self._deadline):
                    return 'shell'
            result = boot.ensure(prefer_hwnd=target.hwnd, expected_pid=target.pid,
                                 strict=True, max_candidates=1, settle=0.35)
            if not result.get('ok') or self._target() != target or not _expanded(target.hwnd):
                return 'shell'
            state = boot.tree_state(target.hwnd, timeout=0.3, account_window=True)
            if state == 'ok' and not getattr(self, '_reported_recovery', False):
                self.engine.log('UIA 心跳：已恢复并复核锁定账号的会话树')
                self._reported_recovery = True
            return state
        finally:
            r.send_lock.release()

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
        pid = r.verified_wechat_pid()
        if pid != target.pid or not r.wechat_window_alive():
            return UiaStatus('window_unavailable')
        if self._closed or self.engine.time.monotonic() >= self._deadline:
            return UiaStatus('timeout')
        self._read_target = target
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
        if tree == 'shell':
            tree = self._recover_shell(target)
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
        status = self._sample()
        # 忙碌或超时没有产生新的账号证据，不能重新认可曾被拒绝的绑定。
        if status.state in ('account_pending', 'window_unavailable'):
            self._account_pending = True
        elif self._account_pending:
            return UiaStatus('account_pending')
        return status

    def _sample(self):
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
            # 微信重启时 ACCOUNT 可能仍指向旧进程，旧窗口的读树退避不能挡住重新认窗。
            replaced = (not self._account_pending and target.verified and target.pid
                        and self.runtime.verified_wechat_pid() != target.pid)
            # 切回聊天页可能只重建控件，不换进程和句柄。窗口展开只允许提前复查，
            # 权限、账号归属、读取超时等失败仍按原周期退避。
            recheck = (self._last_failure.state == 'not_ready' and not self._account_pending
                       and target.verified and target.hwnd and _expanded(target.hwnd))
            if not replaced and not recheck:
                return self._last_failure
            if replaced:
                self._retry_at = self._failures = 0
        if self._thread is None:
            worker = threading.Thread(target=self._worker, daemon=True, name='uia-heartbeat')
            worker.start()
            self._thread = worker
        # 上一轮超时即作废。即使迟到的结果是 ok，也只能由本轮重新证明。
        self._deadline = now + PROBE_SECONDS
        self._requested = target
        self._read_target = None
        self._done.clear()
        self._request.set()
        remaining = max(0, self._deadline - self.engine.time.monotonic())
        if not self._done.wait(remaining) or self.engine.time.monotonic() >= self._deadline:
            status = UiaStatus('timeout')
        else:
            status = self._result
            target = self._read_target or target
        if self._target() != target:
            return UiaStatus('checking')
        self._last_target = target
        # 进程归属复核通过后，即使控件树读不出来，账号也已重新确认。
        if status.state not in ('checking', 'timeout') and self._read_target is not None:
            self._account_pending = False
        if status.state == 'ready':
            self._failures = self._retry_at = 0
        elif status.state != 'checking':
            self._failures += 1
            if self._failures >= 3:
                self._last_failure = status
                # 账号确认不需要读取控件树，缩短重试周期并给心跳请求耗时留出余量。
                waiting = status.state in ('account_pending', 'window_unavailable', 'timeout')
                self._retry_at = now + (ACCOUNT_RETRY_SECONDS if waiting else RETRY_SECONDS)
                if self._failures == 3:
                    retry = ('窗口隐藏或最小化时暂停后台检查，展开聊天页后复查。'
                             if status.state == 'not_ready' else '暂停后台检查后将自动重试。')
                    self.engine.log_warn('[!] UIA 连续三次未就绪，' + retry + '实际发送仍单独核验。')
        return status
