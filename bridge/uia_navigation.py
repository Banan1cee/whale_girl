"""Bound UIA search workers to a window, deadline and thread-owned controls."""
import threading
import time

_LOCK = threading.RLock()
_ACTIVE = {}
_LOCAL = threading.local()
SEARCH_TIMEOUT = 8.0


class NavigationStopped(RuntimeError):
    def __init__(self, reason='uia_search_stopped'):
        # 只记录内部原因码，异常中的搜索词或控件正文不得进入日志。
        self.reason = reason if reason in (
            'uia_search_stopped', 'uia_search_window_process_changed',
            'uia_search_value_unavailable', 'uia_search_raw_click_unavailable',
        ) else 'uia_search_stopped'
        super().__init__(self.reason)


def busy(hwnd):
    with _LOCK:
        return bool(hwnd and int(hwnd) in _ACTIVE)


def check():
    token = getattr(_LOCAL, 'token', None)
    if token is not None and (token['stop'].is_set() or time.monotonic() >= token['deadline']):
        raise NavigationStopped('uia_search_stopped')


def guarded(callback):
    def call(*args, **kwargs):
        check()
        result = callback(*args, **kwargs)
        check()
        return result
    return call


def search(hwnd, create_driver, action, operation, timeout=SEARCH_TIMEOUT):
    remaining = operation.budget - (operation.clock() - operation.started)
    timeout = min(timeout, remaining - 1.0)
    if not hwnd or timeout <= 0 or not operation.can_continue():
        operation.record('cancelled', 'uia_search_deadline')
        return False
    hwnd = int(hwnd)
    token = {'stop': threading.Event(), 'deadline': time.monotonic() + timeout}
    result = {}
    with _LOCK:
        if hwnd in _ACTIVE:
            operation.record('cancelled', 'uia_search_busy')
            return False
        _ACTIVE[hwnd] = token

    def run():
        _LOCAL.token = token
        try:
            import uiautomation as auto
            # COM 初始化和控件构造都属于这个线程；不能借用调用方的 _win。
            with auto.UIAutomationInitializerInThread():
                check()
                driver = create_driver()
                try:
                    check()
                    result['ok'] = bool(action(driver))
                    check()
                finally:
                    driver = None
        except Exception as exc:
            result['error'] = type(exc).__name__
            if isinstance(exc, NavigationStopped):
                result['reason'] = exc.reason
        finally:
            _LOCAL.token = None
            with _LOCK:
                if _ACTIVE.get(hwnd) is token:
                    del _ACTIVE[hwnd]

    thread = threading.Thread(target=run, daemon=True, name='whale-open-chat')
    try:
        thread.start()
    except Exception:
        with _LOCK:
            del _ACTIVE[hwnd]
        raise
    thread.join(timeout)
    if thread.is_alive():
        token['stop'].set()
        # 原生 COM 不能强杀；仍在运行时保留窗口占用，并阻断迟到的后续输入。
        operation.record('cancelled', 'uia_search_timeout')
        return False
    if 'error' in result:
        operation.record('cancelled', result.get('reason') or 'uia_search:' + result['error'])
        return False
    if not result.get('ok'):
        operation.record('not_sent', 'uia_search_no_results')
        return False
    return True
