# -*- coding: utf-8 -*-
"""配置读取、服务地址等待与 ffmpeg 查找。

这些函数只依赖「仓库根目录 / config.json 路径 / 本机 HTTP 客户端」，拆出来后
engine.py 不再需要把 ROOT、CONFIG_PATH、LOCAL_HTTP 隐式闭包进每个函数。
"""

import json
import os
import re
import sys

from bridge_log import log, log_error, log_warn
from desktop_pipe import (
    DesktopPipeIdentityError,
    read_desktop_environment,
    resolve_transport_mode,
)
from ffmpeg_runtime import configure_ffmpeg
from runtime_config import runtime_snapshot, restart_fields

ROOT = ""
CONFIG_PATH = ""
LOCAL_HTTP = None
DESKTOP_ENVIRONMENT = None


def configure(root, config_path):
    global ROOT, CONFIG_PATH
    ROOT = str(root or "")
    CONFIG_PATH = str(config_path or "")


def set_local_http(client):
    global LOCAL_HTTP
    LOCAL_HTTP = client


def set_desktop_environment(environment):
    global DESKTOP_ENVIRONMENT
    DESKTOP_ENVIRONMENT = environment


def _desktop_environment():
    if DESKTOP_ENVIRONMENT is not None:
        return DESKTOP_ENVIRONMENT
    return read_desktop_environment(os.environ)


def _transport_mode():
    return resolve_transport_mode(_desktop_environment(), os.environ, os.name)


def read_config(strict=False):
    cfg = {}
    if strict and (not CONFIG_PATH or not os.path.exists(CONFIG_PATH)):
        raise FileNotFoundError('配置文件不存在')
    if CONFIG_PATH and os.path.exists(CONFIG_PATH):
        try:
            with open(CONFIG_PATH, "r", encoding="utf-8-sig") as f:
                cfg = json.load(f)
            if not isinstance(cfg, dict):
                raise ValueError('config.json 必须是对象')
        except Exception as e:
            if strict:
                raise
            log_error("读取 config.json 失败（会按默认值跑）：", e)
            cfg = {}
    return cfg


def wechat_token(cfg):
    # 与内核合并 DEFAULT_CONFIG 的规则一致，显式空值仍保留。
    from runtime_config import inbound_token
    return inbound_token(cfg)


def _expanded_path(key):
    value = os.environ.get(key, '').strip()
    if value == '~' or value.startswith('~/'):
        value = os.path.expanduser(value)
    return os.path.abspath(value) if value else ''


def _runtime_dirs(root):
    # 同 src/infra/platform.js：只覆盖一个目录时，另一侧也切换到 XDG。
    data = _expanded_path('WHALE_DATA_HOME')
    config = _expanded_path('WHALE_CONFIG_HOME')
    if not (data or config or (sys.platform == 'linux' and not os.access(root, os.W_OK))):
        default = os.path.join(root, 'data')
        return default, default
    if not data:
        base = _expanded_path('XDG_DATA_HOME') or os.path.expanduser('~/.local/share')
        data = os.path.join(base, 'whale-girl')
    if not config:
        base = _expanded_path('XDG_CONFIG_HOME') or os.path.expanduser('~/.config')
        config = os.path.join(base, 'whale-girl')
    return os.path.normpath(data), os.path.normpath(config)


def runtime_paths(root):
    data, config = _runtime_dirs(root)
    current = os.path.join(config, 'config.json')
    legacy = os.path.join(root, 'config.json')
    if not os.path.exists(current) and os.path.exists(legacy):
        current = legacy
    return data, current


def _data_dir():
    return _runtime_dirs(ROOT)[0]


def _http_owner():
    # 同机多份安装都能返回正确的服务名，必须先比对本目录数据锁。
    with open(os.path.join(_data_dir(), '.data.lock'), encoding='utf-8') as source:
        owner = json.load(source)
    if (not isinstance(owner, dict) or owner.get('purpose') != 'server'
            or owner.get('transport') != 'http' or type(owner.get('pid')) is not int
            or owner['pid'] <= 0 or not isinstance(owner.get('instanceId'), str)
            or not re.fullmatch('[0-9a-f]{32}', owner['instanceId'])):
        raise ValueError('本地 HTTP 内核登记无效')
    return owner['pid'], owner['instanceId']


def build_bot_url(cfg):
    explicit = os.environ.get("WHALE_BOT_URL")
    if explicit:
        return explicit
    if _transport_mode() in ("desktop_pipe", "invalid"):
        # 命名管道模式没有端口；这里只提供逻辑 URL，传输层固定走本机管道。
        return "http://localhost/webhook/wechat"
    # 端口优先级：环境变量 > 服务写下的实际端口 > config.server.port
    # （服务用 --port= 启动时 config 里还是老端口，读文件才不会连错）
    port = (cfg.get("server") or {}).get("port", 8787)
    try:
        with open(os.path.join(_data_dir(), "server-port.txt"), "r", encoding="utf-8") as _pf:
            _p = int((_pf.read() or "").strip())
            if 0 < _p < 65536:
                port = _p
    except Exception:
        pass
    return "http://127.0.0.1:%s/webhook/wechat" % port


def wait_for_server(url, timeout=30, *, cfg=None, token=None):
    """携带配置时返回通过验证的最新地址，旧调用仍返回布尔值。

    用户最常见的坑：先点桥接、后点服务，或者两者同时启动。
    服务从进程起来到 listen() 完成要 1~3 秒，这段时间桥接每来一条消息就报
    「由于目标计算机积极拒绝，无法连接」。这里先等它起来，再开始监听。
    """
    import time as _t
    deadline = _t.monotonic() + max(5, timeout)
    waited = 0
    reason = '内核尚未响应'
    local = False
    pipe_mode = False
    environment = None
    if cfg is not None:
        environment = _desktop_environment()
        mode = resolve_transport_mode(environment, os.environ, os.name)
        if mode == "invalid":
            log_error('桌面内核命名管道配置无效，已拒绝回落到 TCP。')
            return False
        pipe_mode = mode == "desktop_pipe"
        local = not os.environ.get('WHALE_BOT_URL')
    while _t.monotonic() < deadline:
        if cfg is not None:
            url = build_bot_url(cfg)
        health = url.rsplit("/webhook", 1)[0] + "/healthz"
        try:
            if local and not pipe_mode:
                pid, instance = _http_owner()
                LOCAL_HTTP.bind_local_http(url, pid, instance)
            r = LOCAL_HTTP.get(health, timeout=3, allow_redirects=False)
            body = r.json() if r.status_code == 200 else None
            if not (isinstance(body, dict) and body.get("ok") is True
                    and body.get("up") is True and body.get("service") == "whale-girl"):
                reason = '健康检查未通过（HTTP %d）' % r.status_code
            elif pipe_mode and (
                    environment.endpoint is None
                    or type(body.get('pid')) is not int
                    or body.get('pid') != environment.endpoint.pid):
                reason = '内核进程与启动器交付的 PID 不符'
            elif local and not pipe_mode and (
                    type(body.get('pid')) is not int or body['pid'] != pid):
                reason = '内核进程与当前数据目录不符'
            else:
                if local:
                    # GET 仅校验网关身份，不提前上报“已经开始监听微信”。
                    auth = LOCAL_HTTP.get(url, headers={'x-bot-token': token or ''},
                                          timeout=3, allow_redirects=False)
                    if auth.status_code in (401, 403):
                        log_error('微信桥接鉴权失败（HTTP %d），请核对桥接令牌。' % auth.status_code)
                        return False
                if local and auth.status_code != 200:
                    reason = '微信网关未就绪（HTTP %d）' % auth.status_code
                else:
                    if waited > 0:
                        log("服务已就绪（等了 %d 秒）" % waited)
                    return url if cfg is not None else True
        except Exception as exc:
            if cfg is not None and isinstance(exc, DesktopPipeIdentityError):
                log_error('桌面内核进程身份不符，已拒绝连接。')
                return False
            code = getattr(exc, 'winerror', None) or getattr(exc, 'errno', None)
            reason = type(exc).__name__ + ('（错误码 %s）' % code if code else '')
        if waited == 0:
            log("等服务起来（最多 %d 秒）…" % timeout)
        _t.sleep(1)
        waited += 1
    if pipe_mode:
        log_error("[!] 内核等待超时（%d 秒）：%s。请检查启动器是否已启动内核。" % (timeout, reason))
    else:
        log_error("[!] 内核等待超时（%d 秒）：%s。请检查内核启动日志和实际监听地址。" % (timeout, reason))
    return False


def ensure_ffmpeg_env():
    """让微信 wxgf/HEVC 转码和桥接诊断共用同一个可执行文件。"""
    exe = configure_ffmpeg(ROOT)
    if exe:
        log("找到 ffmpeg：", exe, "（微信图片是 wxgf/HEVC，靠它转 jpg）")
        return exe
    log_warn("[!] 没找到 ffmpeg：微信 4.x 的图片多是 wxgf/HEVC，没有它就看不了图。")
    log("    装一个（解压到 C:\\ffmpeg 即可）或把 ffmpeg.exe 放进 runtime\\ffmpeg\\bin")
    return None
