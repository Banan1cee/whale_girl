# -*- coding: utf-8 -*-
"""Desktop-kernel HTTP/1.1 transport over an authenticated named pipe.

Safe to import on every platform. The Win32 backend is imported only on
Windows when a request is actually made. Request/response encoding is
delegated to requests; this module owns the environment contract and the
GET/POST adapter only.
"""

from __future__ import annotations

import http.client
import io
import math
import os
import time
from dataclasses import dataclass, field
from urllib.parse import urlsplit


PIPE_ENV = "WHALE_DESKTOP_PIPE"
KEY_ENV = "WHALE_DESKTOP_KEY"
PID_ENV = "WHALE_DESKTOP_PID"
BOT_URL_ENV = "WHALE_BOT_URL"
DESKTOP_ENV_NAMES = (PIPE_ENV, KEY_ENV, PID_ENV)

PIPE_PREFIX = r"\\.\pipe\whale-"
DEFAULT_TIMEOUT = 30.0
READ_CHUNK_SIZE = 64 * 1024

_LOOPBACK_HOSTS = frozenset(("localhost", "127.0.0.1", "::1", "::ffff:127.0.0.1"))
_LOWER_HEX = frozenset("0123456789abcdef")
_MISSING = object()


class DesktopPipeError(RuntimeError):
    """Base error for desktop named-pipe transport failures."""


class DesktopPipeConfigError(DesktopPipeError):
    """Invalid desktop-pipe configuration or request arguments."""


class DesktopPipeConnectionError(DesktopPipeError):
    """The pipe could not be opened or an I/O operation failed."""

    def __init__(self, message, *, winerror=None):
        super().__init__(message)
        self.winerror = winerror


class DesktopPipeIdentityError(DesktopPipeConnectionError):
    """The pipe server process did not match WHALE_DESKTOP_PID."""


class DesktopPipeTimeoutError(DesktopPipeError):
    """The request exceeded its connect/write/read deadline."""


class DesktopPipeDisconnectedError(DesktopPipeConnectionError):
    """The server closed the pipe after the request was written."""


def _validate_pipe_path(value):
    if not isinstance(value, str) or not value.startswith(PIPE_PREFIX):
        raise DesktopPipeConfigError("desktop pipe path is invalid")
    suffix = value[len(PIPE_PREFIX):]
    if len(suffix) != 32 or any(ch not in _LOWER_HEX for ch in suffix):
        raise DesktopPipeConfigError("desktop pipe path is invalid")
    return value


def _validate_key(value):
    if not isinstance(value, str) or len(value) != 64 or any(ch not in _LOWER_HEX for ch in value):
        raise DesktopPipeConfigError("desktop pipe key is invalid")
    return value


def _validate_pid(value):
    if isinstance(value, bool):
        raise DesktopPipeConfigError("desktop pipe pid is invalid")
    if isinstance(value, int):
        pid = value
    elif isinstance(value, str) and value and len(value) <= 10 and value.isascii() and value.isdigit():
        pid = int(value)
    else:
        raise DesktopPipeConfigError("desktop pipe pid is invalid")
    if pid <= 0 or pid > 0xFFFFFFFF:
        raise DesktopPipeConfigError("desktop pipe pid is invalid")
    return pid


@dataclass(frozen=True)
class DesktopPipeEndpoint:
    """Validated connection material; repr and str never expose its values."""

    pipe: str = field(repr=False)
    key: str = field(repr=False)
    pid: int = field(repr=False)

    def __post_init__(self):
        _validate_pipe_path(self.pipe)
        _validate_key(self.key)
        pid = _validate_pid(self.pid)
        if pid != self.pid:
            object.__setattr__(self, "pid", pid)

    def __repr__(self):
        return "DesktopPipeEndpoint(<redacted>)"

    def __str__(self):
        return self.__repr__()


@dataclass(frozen=True)
class DesktopEnvironment:
    """Result of reading or consuming the launcher-provided environment."""

    present: bool = False
    endpoint: DesktopPipeEndpoint | None = None
    error: str | None = None

    @property
    def valid(self):
        return self.present and self.endpoint is not None and not self.error

    def __repr__(self):
        return "DesktopEnvironment(present=%s, valid=%s)" % (self.present, self.valid)


def _parse_environment(values):
    present = any(value is not _MISSING for value in values.values())
    if not present:
        return DesktopEnvironment()
    if any(value is _MISSING for value in values.values()):
        return DesktopEnvironment(present=True, error="desktop pipe environment is incomplete")
    try:
        endpoint = DesktopPipeEndpoint(
            pipe=values[PIPE_ENV],
            key=values[KEY_ENV],
            pid=values[PID_ENV],
        )
    except DesktopPipeConfigError as exc:
        return DesktopEnvironment(present=True, error=str(exc))
    return DesktopEnvironment(present=True, endpoint=endpoint)


def read_desktop_environment(environ=None):
    """Read desktop variables without mutating the mapping."""
    env = os.environ if environ is None else environ
    return _parse_environment({
        name: env[name] if name in env else _MISSING
        for name in DESKTOP_ENV_NAMES
    })


def capture_desktop_environment(environ=None):
    """Consume and remove all desktop variables so child processes cannot inherit them."""
    env = os.environ if environ is None else environ
    return _parse_environment({
        name: env.pop(name, _MISSING)
        for name in DESKTOP_ENV_NAMES
    })


def _explicit_bot_url(environ=None):
    env = os.environ if environ is None else environ
    value = env.get(BOT_URL_ENV)
    return value if isinstance(value, str) and value.strip() else None


def resolve_transport_mode(environment, environ=None, platform=None):
    """Return http, desktop_pipe, or invalid; never imply a TCP fallback."""
    if _explicit_bot_url(environ):
        return "http"
    platform = os.name if platform is None else platform
    if platform != "nt":
        return "http"
    if environment is None:
        return "http"
    if environment.error:
        return "invalid"
    return "desktop_pipe" if environment.endpoint is not None else "http"


class _PipeReader(io.RawIOBase):
    def __init__(self, connection, deadline):
        super().__init__()
        self.connection = connection
        self.deadline = deadline

    def readable(self):
        return True

    def readinto(self, target):
        if self.closed or not target:
            return 0
        data = self.connection.read_chunk(self.deadline, len(target))
        target[:len(data)] = data
        return len(data)

    def makefile(self, mode="rb"):
        return io.BufferedReader(self, READ_CHUNK_SIZE)

    def close(self):
        if not self.closed:
            try:
                super().close()
            finally:
                self.connection.close()


class _PipeRaw:
    """Minimal urllib3-like raw adapter for requests.Response.iter_content()."""

    def __init__(self, raw, reader, connection):
        self._raw = raw
        self._reader = reader
        self._connection = connection
        self._closed = False

    def stream(self, chunk_size=READ_CHUNK_SIZE, decode_content=False):
        try:
            if chunk_size is None:
                while True:
                    chunk = self._raw.read1(READ_CHUNK_SIZE)
                    if not chunk:
                        break
                    yield chunk
            else:
                while True:
                    chunk = self._raw.read(chunk_size)
                    if not chunk:
                        break
                    yield chunk
        except Exception as exc:
            _raise_transport(exc)
        finally:
            self.close()

    def read(self, amt=None, decode_content=False):
        try:
            data = self._raw.read() if amt is None else self._raw.read(amt)
        except Exception as exc:
            self.close()
            _raise_transport(exc)
        if amt is None or not data:
            self.close()
        return data or b""

    def close(self):
        if self._closed:
            return
        self._closed = True
        for resource in (self._raw, self._reader, self._connection):
            try:
                resource.close()
            except Exception:
                pass

    def release_conn(self):
        self.close()


def _raise_transport(exc):
    if isinstance(exc, DesktopPipeError):
        raise exc
    if isinstance(exc, (http.client.RemoteDisconnected, http.client.IncompleteRead,
                        ConnectionResetError, BrokenPipeError)):
        raise DesktopPipeDisconnectedError("desktop pipe response interrupted") from exc
    if isinstance(exc, http.client.HTTPException):
        raise DesktopPipeConnectionError("desktop pipe returned invalid HTTP") from exc
    if isinstance(exc, OSError):
        raise DesktopPipeConnectionError(
            "desktop pipe I/O failed", winerror=getattr(exc, "winerror", None)
        ) from exc
    raise exc


def _load_requests():
    import requests
    return requests


def _prepare_request(endpoint, method, url, *, params=None, data=None, headers=None, json=None):
    requests = _load_requests()
    try:
        prepared = requests.Request(
            method, url, params=params, data=data, headers=headers, json=json
        ).prepare()
    except Exception:
        # Request/header errors can echo caller-supplied values; keep logs and
        # exceptions free of credentials, bodies, and URL query strings.
        raise DesktopPipeConfigError("desktop pipe request is invalid") from None

    try:
        parts = urlsplit(prepared.url)
    except ValueError:
        raise DesktopPipeConfigError("desktop pipe request is invalid") from None
    host = (parts.hostname or "").lower()
    if parts.scheme.lower() != "http" or host not in _LOOPBACK_HOSTS:
        raise DesktopPipeConfigError("desktop pipe URL must target the local kernel")
    if parts.username is not None or parts.password is not None:
        raise DesktopPipeConfigError("desktop pipe URL must not contain credentials")
    target = parts.path or "/"
    if parts.query:
        target += "?" + parts.query
    if any(ord(ch) < 0x21 or ord(ch) > 0x7e for ch in target):
        raise DesktopPipeConfigError("invalid desktop pipe request target")

    body = prepared.body
    if body is None:
        body = b""
    elif isinstance(body, str):
        body = body.encode("utf-8")
    elif isinstance(body, (bytes, bytearray, memoryview)):
        body = bytes(body)
    elif hasattr(body, "read"):
        value = body.read()
        body = value.encode("utf-8") if isinstance(value, str) else bytes(value)
    else:
        raise DesktopPipeConfigError("unsupported request body")

    prepared_headers = requests.structures.CaseInsensitiveDict(prepared.headers)
    for name in ("Host", "Connection", "Content-Length", "Transfer-Encoding",
                 "X-Whale-Desktop-Key", "Accept-Encoding"):
        prepared_headers.pop(name, None)
    prepared_headers["Host"] = "localhost"
    prepared_headers["Connection"] = "close"
    prepared_headers["X-Whale-Desktop-Key"] = endpoint.key
    prepared_headers["Content-Length"] = str(len(body))

    lines = ["%s %s HTTP/1.1" % (method, target)]
    lines.extend("%s: %s" % item for item in prepared_headers.items())
    try:
        head = ("\r\n".join(lines) + "\r\n\r\n").encode("latin-1")
    except UnicodeEncodeError as exc:
        raise DesktopPipeConfigError("desktop pipe request headers must be Latin-1") from exc
    return method, head + body, prepared.url


def _resolve_timeout(timeout):
    def positive(value, name):
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            raise ValueError("%s must be a positive number or None" % name)
        number = float(value)
        if not math.isfinite(number) or number <= 0:
            raise ValueError("%s must be a positive finite number or None" % name)
        return number

    if timeout is None:
        return None, None, DEFAULT_TIMEOUT
    if isinstance(timeout, (tuple, list)):
        if len(timeout) != 2:
            raise ValueError("timeout tuple must contain connect and read values")
        connect = None if timeout[0] is None else positive(timeout[0], "connect timeout")
        read = None if timeout[1] is None else positive(timeout[1], "read timeout")
        return connect, read, None
    return None, None, positive(timeout, "timeout")


class DesktopPipeClient:
    """GET/POST client for one authenticated desktop pipe."""

    trust_env = False

    def __init__(self, endpoint, *, connection_factory=None):
        if not isinstance(endpoint, DesktopPipeEndpoint):
            raise DesktopPipeConfigError("desktop pipe endpoint is invalid")
        self._endpoint = endpoint
        self._connection_factory = connection_factory

    def close(self):
        return None

    def _open(self, deadline):
        if self._connection_factory is not None:
            return self._connection_factory(self._endpoint, deadline)
        if os.name != "nt":
            raise DesktopPipeConfigError("desktop pipe transport requires Windows")
        from desktop_pipe_windows import open_verified_pipe
        return open_verified_pipe(self._endpoint, deadline)

    def _request(self, method, url, *, params=None, data=None, headers=None,
                 timeout=None, stream=None, allow_redirects=True, json=None):
        # Redirects are intentionally not followed: the pipe is bound to one
        # verified kernel and a redirect must not forward the desktop key.
        del allow_redirects
        method, payload, response_url = _prepare_request(
            self._endpoint, method, url,
            params=params, data=data, headers=headers, json=json,
        )
        connect_timeout, read_timeout, unified = _resolve_timeout(timeout)
        if unified is not None:
            connect_deadline = time.monotonic() + unified
        else:
            connect_deadline = time.monotonic() + (
                connect_timeout if connect_timeout is not None else DEFAULT_TIMEOUT
            )

        try:
            connection = self._open(connect_deadline)
        except (DesktopPipeTimeoutError, DesktopPipeConnectionError) as exc:
            # Only this boundary can prove that no request bytes were written.
            # Identity errors and access denials must not trigger a retry.
            if (isinstance(exc, DesktopPipeTimeoutError)
                    or (type(exc) is DesktopPipeConnectionError
                        and exc.winerror in (2, 3, 121, 231, 233))):
                exc.before_write = True
            raise
        try:
            connection.write_all(payload, connect_deadline)
            if unified is not None:
                read_deadline = connect_deadline
            elif read_timeout is None:
                read_deadline = None
            else:
                read_deadline = time.monotonic() + read_timeout
            return self._response(
                connection, method, read_deadline, response_url, bool(stream)
            )
        except Exception:
            connection.close()
            raise

    def _response(self, connection, method, deadline, url, stream):
        requests = _load_requests()
        reader = _PipeReader(connection, deadline)
        raw = None
        try:
            raw = http.client.HTTPResponse(reader, method=method)
            raw.begin()
        except Exception as exc:
            if raw is not None:
                try:
                    raw.close()
                except Exception:
                    pass
            try:
                reader.close()
            except Exception:
                pass
            connection.close()
            _raise_transport(exc)

        response = requests.Response()
        response.status_code = raw.status
        response.reason = raw.reason
        response.headers = requests.structures.CaseInsensitiveDict(raw.getheaders())
        response.url = url
        raw_adapter = _PipeRaw(raw, reader, connection)
        if stream:
            response.raw = raw_adapter
            response._content = False
            response._content_consumed = False
            return response

        try:
            content = raw.read()
        except Exception as exc:
            raw_adapter.close()
            _raise_transport(exc)
        raw_adapter.close()
        response._content = bytes(content or b"")
        response._content_consumed = True
        response.raw = None
        return response

    def get(self, url, params=None, headers=None, timeout=None, stream=None,
            allow_redirects=True):
        return self._request(
            "GET", url, params=params, headers=headers, timeout=timeout,
            stream=stream, allow_redirects=allow_redirects,
        )

    def post(self, url, data=None, json=None, headers=None, params=None, timeout=None,
             stream=None, allow_redirects=True):
        return self._request(
            "POST", url, params=params, data=data, json=json, headers=headers,
            timeout=timeout, stream=stream, allow_redirects=allow_redirects,
        )


__all__ = [
    "BOT_URL_ENV",
    "DEFAULT_TIMEOUT",
    "DESKTOP_ENV_NAMES",
    "DesktopEnvironment",
    "DesktopPipeClient",
    "DesktopPipeConfigError",
    "DesktopPipeConnectionError",
    "DesktopPipeDisconnectedError",
    "DesktopPipeEndpoint",
    "DesktopPipeError",
    "DesktopPipeIdentityError",
    "DesktopPipeTimeoutError",
    "KEY_ENV",
    "PID_ENV",
    "PIPE_ENV",
    "PIPE_PREFIX",
    "capture_desktop_environment",
    "read_desktop_environment",
    "resolve_transport_mode",
]
