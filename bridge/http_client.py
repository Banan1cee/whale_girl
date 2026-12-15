# -*- coding: utf-8 -*-
"""本机内核客户端：Windows 桌面管道优先，HTTP 仅用于兼容模式。

命名管道模式下每次请求独占一条连接，不创建 requests.Session，也不隐式回落
到 TCP。非 Windows 或显式设置 WHALE_BOT_URL 时继续使用线程局部 Session。
"""

import os
import threading

from desktop_pipe import (
    DesktopPipeClient,
    DesktopPipeConfigError,
    read_desktop_environment,
    resolve_transport_mode,
)


class ThreadLocalHTTP:
    """和 requests.Session 一样提供 get / post / close。"""

    trust_env = False

    def __init__(self, desktop_environment=None, platform=None):
        environ = os.environ
        environment = (
            desktop_environment
            if desktop_environment is not None
            else read_desktop_environment(environ)
        )
        current_platform = os.name if platform is None else platform
        self.transport_mode = resolve_transport_mode(
            environment, environ, current_platform
        )
        self._local = None
        self._all = []
        self._guard = threading.Lock()
        self._pipe = None
        self._config_error = None
        if self.transport_mode == "desktop_pipe":
            self._pipe = DesktopPipeClient(environment.endpoint)
        elif self.transport_mode == "invalid":
            self._config_error = DesktopPipeConfigError(
                environment.error or "desktop pipe configuration is invalid"
            )
        else:
            self._local = threading.local()

    def _session(self):
        # HTTP 路径延迟到第一次请求再导入，管道模式不需要 requests 模块。
        if self._pipe is not None:
            return self._pipe
        if self._config_error is not None:
            raise self._config_error
        session = getattr(self._local, "session", None)
        if session is None:
            import requests

            session = requests.Session()
            session.trust_env = False
            self._local.session = session
            with self._guard:
                self._all.append(session)
        return session

    def get(self, *args, **kwargs):
        if self._pipe is not None:
            return self._pipe.get(*args, **kwargs)
        if self._config_error is not None:
            raise self._config_error
        return self._session().get(*args, **kwargs)

    def post(self, *args, **kwargs):
        if self._pipe is not None:
            return self._pipe.post(*args, **kwargs)
        if self._config_error is not None:
            raise self._config_error
        return self._session().post(*args, **kwargs)

    def close(self):
        with self._guard:
            sessions = list(self._all)
            self._all.clear()
        for session in sessions:
            try:
                session.close()
            except Exception:
                pass
        if self._pipe is not None:
            self._pipe.close()
