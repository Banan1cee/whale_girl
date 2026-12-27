# -*- coding: utf-8 -*-
"""带硬超时的「进程打开的文件」查询。

Windows 上 psutil 的 Process.open_files() 会卡在个别微信句柄上不返回，而且占着 GIL。
2026-12-21 现场：桥接的启动线程停在 threading.Thread.start 等新线程拿 GIL，心跳线程停在
psutil.open_files 里，bridge-ready.json 永远不刷新，14:06 之后每次重启都卡在同一个点。
把查询挪到子进程里跑，超时就放弃 —— 宁可认不出账号，也不能把整个桥接拖死。
"""

import json
import subprocess
import sys
import time
from contextlib import contextmanager
from contextvars import ContextVar

_PROBE = r'''
import json, sys
try:
    import psutil
    print(json.dumps([str(f.path) for f in psutil.Process(int(sys.argv[1])).open_files()]))
except Exception:
    print('null')
'''

DEFAULT_TIMEOUT = 3.0
_round = ContextVar('account_probe', default=None)


class ProbeBudget:
    """一次扫描共用一个截止时间。保存未知结果，防止诊断再等一轮。"""

    def __init__(self):
        self.deadline = time.monotonic() + DEFAULT_TIMEOUT
        self.cache = {}
        self.pending = set()

    def plan(self, pids):
        self.pending = set(pids).difference(self.cache)

    def retry_unknown(self, pid):
        """候选都查完后，只允许配置窗用剩下的时间再查一次。"""
        if (self.pending or self.cache.get(pid, ()) is not None
                or time.monotonic() >= self.deadline):
            return False
        del self.cache[pid]
        self.pending.add(pid)
        return True

    def query(self, pid):
        if pid not in self.cache:
            slots = max(1, len(self.pending))
            self.pending.discard(pid)
            seconds = (self.deadline - time.monotonic()) / slots
            self.cache[pid] = open_files(pid, timeout=seconds) if seconds > 0 else None
        return self.cache[pid]


@contextmanager
def probe_round():
    """仅在本次加锁择窗期间共享，下一次调用必须重新验证 PID 的归属。"""
    token = _round.set(ProbeBudget())
    try:
        yield
    finally:
        _round.reset(token)


def current_budget():
    return _round.get() or ProbeBudget()


def probe_active():
    return _round.get() is not None


def open_files(pid, timeout=DEFAULT_TIMEOUT):
    """返回进程打开的文件路径列表；超时、进程不存在或查询失败都返回 None。"""
    try:
        proc = subprocess.run(
            [sys.executable, *(['-s'] if sys.platform == 'win32' and sys.flags.isolated else []),
             '-c', _PROBE, str(int(pid))],
            capture_output=True, text=True, timeout=timeout,
            creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
    except (subprocess.TimeoutExpired, OSError, ValueError):
        return None
    if proc.returncode != 0:
        return None
    try:
        return json.loads(proc.stdout or 'null')
    except ValueError:
        return None
