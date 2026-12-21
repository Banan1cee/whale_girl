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

_PROBE = r'''
import json, sys
try:
    import psutil
    print(json.dumps([str(f.path) for f in psutil.Process(int(sys.argv[1])).open_files()]))
except Exception:
    print('null')
'''

DEFAULT_TIMEOUT = 3.0


def open_files(pid, timeout=DEFAULT_TIMEOUT):
    """返回进程打开的文件路径列表；超时、进程不存在或查询失败都返回 None。"""
    try:
        proc = subprocess.run(
            [sys.executable, '-c', _PROBE, str(int(pid))],
            capture_output=True, text=True, timeout=timeout)
    except (subprocess.TimeoutExpired, OSError, ValueError):
        return None
    if proc.returncode != 0:
        return None
    try:
        return json.loads(proc.stdout or 'null')
    except ValueError:
        return None
