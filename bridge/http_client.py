# -*- coding: utf-8 -*-
"""本机内核客户端：Windows 桌面管道优先，HTTP 仅用于兼容模式。

命名管道模式下每次请求独占一条连接，不创建 requests.Session，也不隐式回落
到 TCP。非 Windows 或显式设置 WHALE_BOT_URL 时继续使用线程局部 Session。
"""

import http.client
import json
import os
import threading
from urllib.parse import urlsplit

from desktop_pipe import (
    DesktopPipeClient,
    DesktopPipeConfigError,
    read_desktop_environment,
    resolve_transport_mode,
)


def _local_adapter(pid, instance):
    from requests.adapters import HTTPAdapter
    from requests.exceptions import ConnectionError
    from urllib3.connection import HTTPConnection
    from urllib3.connectionpool import HTTPConnectionPool

    expected = {'X-Whale-Expected-Instance': instance}

    class VerifiedConnection(HTTPConnection):
        def connect(self):
            super().connect()
            # 每次新建连接都在同一套接字上先验证内核，探测不携带令牌或业务正文。
            probe = http.client.HTTPConnection(self.host, self.port)
            probe.auto_open = False
            probe.sock = self.sock
            try:
                probe.request('GET', '/healthz', headers=expected)
                with probe.getresponse() as response:
                    if (response.status != 200 or response.will_close
                            or response.getheader('X-Whale-Instance') != instance):
                        raise ConnectionError('本地 HTTP 内核实例已切换')
                    data = response.read(65537)
                    if len(data) > 65536 or not response.isclosed():
                        raise ConnectionError('本地 HTTP 内核探测响应异常')
                    body = json.loads(data)
                    if (not isinstance(body, dict) or body.get('service') != 'whale-girl'
                            or body.get('ok') is not True or body.get('up') is not True
                            or type(body.get('pid')) is not int or body['pid'] != pid):
                        raise ConnectionError('本地 HTTP 内核身份不符')
            except Exception:
                self.close()
                raise
            finally:
                probe.sock = None

    class VerifiedPool(HTTPConnectionPool):
        ConnectionCls = VerifiedConnection

    class LocalAdapter(HTTPAdapter):
        def send(self, request, **kwargs):
            request.headers.update(expected)
            response = super().send(request, **kwargs)
            if response.headers.get('X-Whale-Instance') != instance:
                response.close()
                raise ConnectionError('本地 HTTP 内核响应身份不符')
            return response

    adapter = LocalAdapter(max_retries=0)
    manager = adapter.poolmanager
    manager.pool_classes_by_scheme = dict(manager.pool_classes_by_scheme, http=VerifiedPool)
    return adapter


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
        self._identity = None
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

    def bind_local_http(self, url, pid, instance):
        target = urlsplit(url)
        if (self.transport_mode != 'http' or target.scheme != 'http' or not target.port
                or target.netloc != '127.0.0.1:%d' % target.port):
            raise ValueError('本地 HTTP 内核地址无效')
        self._identity = ('http://' + target.netloc + '/', pid, instance)

    def _session(self):
        # HTTP 路径延迟到第一次请求再导入，管道模式不需要 requests 模块。
        if self._pipe is not None:
            return self._pipe
        if self._config_error is not None:
            raise self._config_error
        session = getattr(self._local, "session", None)
        identity = self._identity
        if session is None or self._local.identity != identity:
            import requests

            session = requests.Session()
            session.trust_env = False
            if identity:
                prefix, pid, instance = identity
                session.mount(prefix, _local_adapter(pid, instance))
            self._local.identity = identity
            self._local.session = session
            with self._guard:
                self._all.append(session)
        return session

    def get(self, *args, **kwargs):
        if self._pipe is not None:
            return self._pipe.get(*args, **kwargs)
        if self._config_error is not None:
            raise self._config_error
        if self._identity:
            kwargs['allow_redirects'] = False
        return self._session().get(*args, **kwargs)

    def post(self, *args, **kwargs):
        if self._pipe is not None:
            return self._pipe.post(*args, **kwargs)
        if self._config_error is not None:
            raise self._config_error
        if self._identity:
            kwargs['allow_redirects'] = False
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
