"""Fail-closed, one-shot sticker transport. Importing this module does no UI work.

There is deliberately no navigation, visibility/foreground manipulation, OCR,
retry, or dependency on WeChatGUI.send_image. The operator must already have
opened the unique target in the pinned main window. Background mode uses
the owned file picker; only foreground mode may focus the empty input.
"""
import hashlib
import json
import os
import re
import stat
import sys
import time

try:
    from .contacts_sync import contact_columns, relationship
except ImportError:
    from contacts_sync import contact_columns, relationship

MAX_BYTES = 64 * 1024 * 1024
IMAGE_TYPES = {'.gif': 'GIF', '.png': 'PNG', '.jpg': 'JPEG', '.jpeg': 'JPEG', '.webp': 'WEBP'}
MEDIA_TYPES = {'图片', '表情', '动画表情'}

FILE_TYPES = {'文件', '文件/链接/卡片', '链接/卡片'}


def resolve_directory(config, root):
    """与内核 stickerDir 共用目录语义，避免已入队图片被当作越界文件。"""
    directory = str((config.get('sticker') or {}).get('dir') or 'data/stickers')
    parts = directory.replace('\\', '/').split('/')
    if parts[0] == 'data' and len(parts) > 1 and '..' not in parts:
        data_dir = (config.get('paths') or {}).get('dataDir')
        if not data_dir:
            def expanded(value):
                value = str(value or '').strip()
                if value == '~' or value.startswith('~/'):
                    value = os.path.expanduser(value)
                return os.path.abspath(value) if value else ''

            data_dir = expanded(os.environ.get('WHALE_DATA_HOME'))
            use_xdg = (data_dir or expanded(os.environ.get('WHALE_CONFIG_HOME'))
                       or (sys.platform == 'linux' and not os.access(root, os.W_OK)))
            if not data_dir:
                if use_xdg:
                    xdg = expanded(os.environ.get('XDG_DATA_HOME')) or os.path.expanduser('~/.local/share')
                    data_dir = os.path.join(xdg, 'whale-girl')
                else:
                    data_dir = os.path.join(root, 'data')
        return os.path.abspath(os.path.join(data_dir, *parts[1:]))
    return os.path.abspath(os.path.join(root, directory))


def _file_marker(path):
    """算出「怎么证明刚发出去的就是这张图」的指纹。"""
    try:
        with open(path, 'rb') as handle:
            digest = hashlib.md5(handle.read()).hexdigest()
        return {'md5': digest, 'name': os.path.basename(path)}
    except Exception:
        return None


def _message_matches(message, marker):
    """Only structured attachment evidence can strongly identify an upload.

    A normal text reply such as '找不到a.gif' is NOT delivery confirmation.
    """
    kind = message.get('type')
    if kind not in MEDIA_TYPES | FILE_TYPES or not isinstance(marker, dict):
        return False
    try:
        import xml.etree.ElementTree as ET
        tree = ET.fromstring(str(message.get('content') or ''))
    except Exception:
        return False
    wanted_md5 = str(marker.get('md5') or '').lower()
    wanted_name = str(marker.get('name') or '')
    for node in tree.iter():
        tag = str(node.tag).lower()
        for attr, value in node.attrib.items():
            if wanted_md5 and 'md5' in attr.lower() and str(value).lower() == wanted_md5:
                return True
        if wanted_md5 and 'md5' in tag and str(node.text or '').strip().lower() == wanted_md5:
            return True
        if (kind in FILE_TYPES and wanted_name and tag in {'title', 'filename', 'file_name'}
                and str(node.text or '').strip() == wanted_name):
            return True
    return False


def result(status, error='', draft_may_remain=False, draft_observed=False, *,
           phase='', reason='', touched=False, submitted=False):
    if status not in {'confirmed', 'unconfirmed', 'failed', 'cancelled'}:
        status = 'failed'
    outcome = {'status': status, 'error': str(error)}
    if phase:
        outcome['delivery'] = dict(phase=phase, reason=reason, attachmentStarted=bool(touched),
                                   submitAttempted=bool(submitted), draftMayRemain=bool(draft_may_remain))
    if draft_may_remain:
        outcome['draft_may_remain'] = True
    if draft_observed:
        outcome['draft_observed'] = True
    return outcome


def is_on(value):
    return value is True or (isinstance(value, (str, int, float))
                            and str(value).strip().lower() in {'1', 'true', 'yes', 'on', '开'})


def read_enabled_config(config_path):
    """Only this config read is permitted while the local master switch is off."""
    try:
        with open(config_path, encoding='utf-8-sig') as stream:
            cfg = json.load(stream)
        return cfg if isinstance(cfg, dict) and is_on((cfg.get('features') or {}).get('stickers')) else None
    except Exception:
        return None


class StickerImageError(ValueError):
    """A file rejection safe to display without revealing its path."""


def _verify_image(path, expected):
    from PIL import Image
    try:
        with Image.open(path) as image:
            if image.format != expected:
                raise StickerImageError('图片内容与扩展名不匹配。请用图片工具另存为 PNG 或 GIF，再放回分类文件夹。')
            if image.width * image.height > 16000000:
                raise StickerImageError('图片像素过多，请缩小尺寸后再试。')
            image.verify()
    except Image.DecompressionBombError as exc:
        raise StickerImageError('图片像素过多，请缩小尺寸后再试。') from exc
    except (OSError, SyntaxError) as exc:
        raise StickerImageError('无法读取图片内容，请重新导出图片后再试。') from exc


def validate_path(path, root, image_check=None):
    """Reject escapes, reparse points/symlinks, nonimages and changed files.

    Returns a fingerprint for revalidation before paste. Paths/errors are never
    echoed to the result (a job can originate in an untrusted webhook response).

    注意：不能要求「abspath 必须等于 realpath」。Windows 的 8.3 短名
    （用户名那种短名目录）和 junction 都会让两者不同，而它们本身不是链接；
    以前按这个相等性判断，导致 TEMP 带短名的机器上一张表情包也发不出去。
    链接/重解析点改由下面的 lstat 逐级检查负责。
    """
    root = os.path.abspath(os.fspath(root))
    candidate = os.path.abspath(os.fspath(path))
    real_root, real_file = os.path.realpath(root), os.path.realpath(candidate)
    try:
        inside = os.path.commonpath([real_root, real_file]) == real_root
    except ValueError:                     # 不同盘符：commonpath 直接抛
        inside = False
    if not inside or real_file == real_root:
        raise ValueError('sticker path is outside the approved directory or uses a link')
    for start in {candidate, real_file}:
        cursor = start
        while True:
            info = os.lstat(cursor)
            if (stat.S_ISLNK(info.st_mode)
                    or getattr(info, 'st_file_attributes', 0) & 0x400):
                raise ValueError('sticker links/reparse points are not allowed')
            parent = os.path.dirname(cursor)
            if parent == cursor:
                break
            cursor = parent
    info = os.stat(real_file)
    extension = os.path.splitext(real_file)[1].lower()
    if not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= MAX_BYTES or extension not in IMAGE_TYPES:
        raise ValueError('sticker must be an approved image of at most 64 MiB')
    (image_check or _verify_image)(real_file, IMAGE_TYPES[extension])
    with open(real_file, 'rb') as stream:
        digest = hashlib.sha256(stream.read(MAX_BYTES + 1)).hexdigest()
    after = os.stat(real_file)
    if (info.st_size, info.st_mtime_ns, info.st_ino) != (after.st_size, after.st_mtime_ns, after.st_ino):
        raise ValueError('sticker changed while validating')
    return real_file, (after.st_size, after.st_mtime_ns, after.st_ino, digest)


class _TruncatedContacts(ValueError):
    """搜索被截断时，只排除这个别名；独立验证过的备注仍然可用。"""


def _contacts(db, key):
    rows = db.search_contact(key)
    # Runtime search_contact has LIMIT 50. A truncated result cannot prove uniqueness.
    if not isinstance(rows, list):
        raise ValueError('contact search is unavailable')
    if len(rows) >= 50:
        raise _TruncatedContacts('contact search is unavailable or truncated')
    return [row for row in rows if isinstance(row, dict)
            and relationship(row, str(row.get('username') or '')) not in ('deleted', 'non_friend')]


def _lookup_contacts(db, key, *, check_title=False):
    """按 wxid / 自定义微信号(alias) / 昵称 / 备注查联系人，返回含 alias 的行。

    WeChatDB.search_contact 的结果不含 alias，只看它会漏掉自定义微信号这一种写法；
    真实运行时直查 contact 表，测试替身没有 _contact_conn 时退回 search_contact。
    """
    key = str(key or '').strip()
    if not key:
        return []
    try:
        conn = db._contact_conn()
    except Exception:
        conn = None
    if conn is None:
        return _contacts(db, key)
    try:
        projection, alias_column = contact_columns(conn)
        identity = "username=:key OR " + alias_column + "=:key COLLATE NOCASE "
        where = identity + "OR nick_name=:key OR remark=:key"
        if check_title:
            # UIA 会去掉首尾空格与语音提示。先找可能碰撞的标题，再按同一规则核对；
            # 普通前缀相同的联系人不能占用 50 条上限。
            where = (identity +
                     "OR trim(nick_name)=:key OR trim(remark)=:key "
                     "OR (instr(nick_name, :key) AND instr(nick_name, '语音输入')) "
                     "OR (instr(remark, :key) AND instr(remark, '语音输入'))")
        rows = conn.execute(
            "SELECT " + projection + " FROM contact WHERE " + where + " LIMIT 50",
            {'key': key},
        ).fetchall()
    except Exception as exc:
        raise ValueError('contact search is unavailable') from exc
    finally:
        try:
            conn.close()
        except Exception:
            pass
    if len(rows) >= 50:
        raise _TruncatedContacts('contact search is unavailable or truncated')
    out = []
    for row in rows:
        def field(index, name):
            try:
                return row[index] if not isinstance(row, dict) else row.get(name)
            except Exception:
                return row.get(name) if isinstance(row, dict) else ''
        username = str(field(0, 'username') or '').strip()
        if relationship(row, username) in ('deleted', 'non_friend'):
            continue
        out.append({
            'username': username,
            'alias': str(field(3, 'alias') or '').strip(),
            'nick_name': str(field(1, 'nick_name') or '').strip(),
            'remark': str(field(2, 'remark') or '').strip(),
        })
    return out


def _input_title(raw):
    # The runtime appends this known accessibility hint, not a recipient name.
    # No substring/partial matching or unread-count stripping is permitted.
    return re.sub(r'(?:(?:长按|按住)鼠标\s*)?语音输入(?:文字)?$', '', str(raw or '').strip()).strip()


class TargetAliases(frozenset):
    """保留精确匹配集合，同时给窗口搜索提供确定的优先顺序。"""

    def __new__(cls, safe, candidates):
        aliases = super().__new__(cls, safe)
        aliases.kinds = {}
        for name, kind in candidates:
            if name and name in safe and not re.search(r'^wxid_|@chatroom$', name, re.I):
                aliases.kinds.setdefault(name, kind)
        aliases.search_keys = tuple(aliases.kinds)
        aliases.conflict = any(name and name not in safe for name, _ in candidates)
        return aliases


def resolve_target(db, shown, username=''):
    """Resolve an exact canonical username and unambiguous exact title aliases.

    No first search hit, substring, group-member alias or cached open-chat name.
    Every admitted alias is checked for collisions across exact contact hits.
    三号合一：wxid / 自定义微信号(alias) / 昵称 / 备注都能定位到同一个联系人；
    返回值里的 aliases 也包含微信号，窗口标题显示其中任意一个都能核对通过。
    """
    key = str(username or shown or '').strip()
    if not key:
        raise ValueError('target is empty')
    hits = _lookup_contacts(db, key)
    folded = key.lower()

    def exact_match(row):
        if key in {str(row.get(k) or '').strip() for k in ('username', 'nick_name', 'remark')}:
            return True
        alias = str(row.get('alias') or '').strip()
        return bool(alias) and alias.lower() == folded

    exact = [row for row in hits if exact_match(row)]
    ids = {str(row.get('username') or '').strip() for row in exact}
    ids.discard('')
    filehelper = key in {'filehelper', '文件传输助手'}
    if filehelper:
        if ids - {'filehelper'}:
            raise ValueError('target name is ambiguous')
        canonical = 'filehelper'
        aliases = {'filehelper', '文件传输助手'}
        candidates = [('文件传输助手', 'nickname'), ('filehelper', 'alias')]
    else:
        if len(ids) != 1:
            raise ValueError('target cannot be resolved uniquely')
        canonical = next(iter(ids))
        if canonical != key and (folded.startswith('wxid_') or folded.endswith('@chatroom')):
            raise ValueError('internal target id does not match')
        row = next(row for row in exact if row.get('username') == canonical)
        forms = {canonical, str(row.get('alias') or '').strip(), str(row.get('nick_name') or '').strip(),
                 str(row.get('remark') or '').strip()}
        forms = {value for value in forms if value}
        if username:
            requested = str(username).strip()
            if requested.lower() not in {value.lower() for value in forms}:
                raise ValueError('canonical target does not match requested username')
        candidates = [(str(row.get(key) or '').strip(), kind) for key, kind in
                      [('remark', 'remark'), ('nick_name', 'nickname'), ('alias', 'alias')]]
        aliases = set(forms)
        aliases.discard('')
    safe = set()
    for alias in aliases:
        try:
            others = _lookup_contacts(db, alias, check_title=True)
        except _TruncatedContacts:
            continue
        folded_alias = alias.lower()
        matched = set()
        for row in others:
            names = {str(row.get(k) or '').strip() for k in ('username', 'alias', 'nick_name', 'remark')}
            names |= {_input_title(name) for name in names}
            if any(name and name.lower() == folded_alias for name in names):
                matched.add(str(row.get('username') or '').strip())
        if matched - {canonical}:
            continue
        safe.add(alias)
    if not safe:
        raise ValueError('all target aliases are ambiguous')
    return canonical, TargetAliases(safe, candidates)


def account_evidence_allowed(*, configured_account, db_account, reason, explicit_pin,
                             account_dirs, visible_windows=None):
    """May the current window be trusted for this account?

    规则（从宽到严）：
      1. 手动钉过窗口 → 认。
      2. **本机只登着一个微信（只有一个主窗）→ 认。**
         这时候根本不存在「从别的号发出去」的可能，历史账号目录多不多无关。
         以前这里要求「先在启动器里选账号」，结果默认配置下表情包一条也发不出去。
      3. 账号目录只有一个 → 认。
      4. 多开（多个主窗）且分不清 → 要求：启动器里明确选了账号，且数据库就是用
         这个号打开的，否则拒绝（这时候猜错真的会从别人的号发消息）。
    """
    wanted = str(configured_account or '').strip()
    current = str(db_account or '').strip()
    # A configured/DB mismatch must never be bypassed merely by counting windows.
    if wanted and wanted != current:
        return False
    count = None
    if visible_windows is not None:
        try:
            count = int(visible_windows)
        except (TypeError, ValueError):
            return False
        if count < 1:
            return False
    if explicit_pin:
        return True
    if count == 1:
        return bool(current)
    if str(reason or '').startswith('命中最近会话'):
        return bool(current)
    if count is None and len(account_dirs or []) == 1:
        return bool(current)
    return bool(wanted and current and wanted == current)


def db_identity(db):
    identity = (str(getattr(db, 'account', '') or ''), str(getattr(db, 'wxid', '') or ''))
    if not all(identity):
        raise ValueError('database account identity is unavailable')
    return identity


def watermark(db, username):
    rows = db.get_messages(username, limit=20)
    if not isinstance(rows, list):
        raise ValueError('database baseline is unavailable')
    return max((int(row.get('sort_seq') or 0) for row in rows), default=0)


def _outgoing(db, message, own_username):
    sender = str(message.get('sender_username') or '')
    if not sender and message.get('shard') and message.get('sender_id') is not None:
        resolver = getattr(db, 'sender_username', None)
        if callable(resolver):
            sender = str(resolver(message['shard'], message['sender_id']) or '')
    # real_sender_id is SHARD-LOCAL. In particular, sender_id == 2 is not proof.
    return sender == own_username


def confirm_delivery(db, username, baseline, identity, gate, timeout=5.0,
                     clock=time.monotonic, sleep=time.sleep, marker=None):
    deadline = clock() + timeout
    while True:
        if not gate():
            return result('unconfirmed', 'send was attempted; switch/generation changed before confirmation; do not retry')
        try:
            if db_identity(db) != identity:
                return result('unconfirmed', 'database account changed; do not retry')
            messages = db.get_new_messages(username, since_seq=baseline, limit=30)
            fresh = [m for m in messages if int(m.get('sort_seq') or 0) > baseline
                     and _outgoing(db, m, identity[1])]
            # 现场问题：把 gif 粘进输入框后，微信有时发成「文件卡片」而不是「图片/表情」，
            # 老逻辑只认 MEDIA_TYPES，于是明明发出去了还报「未确认」。
            # 现在先用 md5 / 文件名认领，认不到再看类型。
            strong = [m for m in fresh if _message_matches(m, marker)]
            if len(strong) == 1:
                return result('confirmed')
            if len(strong) > 1:
                return result('unconfirmed', 'multiple outgoing messages match the sticker; delivery is ambiguous; do not retry')
            candidates = [m for m in fresh if m.get('type') in MEDIA_TYPES]
            # More than one candidate is ambiguous. Never claim which image was sent.
            if len(candidates) == 1:
                return result('confirmed')
            if len(candidates) > 1:
                return result('unconfirmed', 'multiple outgoing media messages; delivery is ambiguous; do not retry')
        except Exception:
            return result('unconfirmed', 'database confirmation unavailable; do not retry')
        if clock() >= deadline:
            return result('unconfirmed', 'no new outgoing media message confirmed; do not retry')
        sleep(0.25)


class WindowsDesktop:
    """Lazy adapter; constructed only after all master/account gates passed."""
    def __init__(self):
        import win32gui
        import uiautomation
        self.windows = win32gui
        self.automation = uiautomation

    def foreground(self, hwnd):
        return bool(self.windows.IsWindow(hwnd)
                    and self.windows.IsWindowVisible(hwnd)
                    and not self.windows.IsIconic(hwnd)
                    and self.windows.GetForegroundWindow() == hwnd
                    and self.windows.GetAncestor(hwnd, 2) == hwnd)

    def focused(self, control, hwnd):
        focused = self.automation.GetFocusedControl()
        return bool(control.HasKeyboardFocus and focused is not None
                    and control.GetRuntimeId() and control.GetRuntimeId() == focused.GetRuntimeId()
                    and focused.GetTopLevelControl().NativeWindowHandle == hwnd)

    def focus(self, control):
        control.SetFocus()

    def value(self, control):
        pattern = control.GetValuePattern()
        if pattern is None:
            raise ValueError('input value pattern is unavailable')
        return pattern.Value

    def clipboard_matches(self, path):
        import win32clipboard
        win32clipboard.OpenClipboard()
        try:
            files = win32clipboard.GetClipboardData(15)  # CF_HDROP, not text/bitmap
            return (len(files) == 1
                    and os.path.normcase(os.path.abspath(files[0])) == os.path.normcase(path))
        finally:
            win32clipboard.CloseClipboard()


def _alias_match(current, aliases):
    # Only strip surrounding UIA whitespace. Casefold/removing INTERNAL spaces
    # merges distinct contacts ('A B' vs 'AB'), unlike resolve_target's proof.
    cur = str(current or '').strip()
    return bool(cur) and any(str(alias or '').strip() == cur for alias in (aliases or ()))


def _is_blank(value):
    """微信输入框「空」时 UIA 读到的并不是空字符串，而是 '\n'（有时带空格）。

    现场问题：只要按 `!= ''` 判断，输入框永远算「有草稿」，私聊里表情包
    一张也发不出去（日志：input contains a draft）。
    """
    try:
        from send_input import is_blank
    except ImportError:
        from .send_input import is_blank
    return is_blank(value)


def _is_attachment(value):
    """粘贴附件后输入框里只剩一个占位符 U+FFFC（前后可能有换行）。"""
    return str(value if value is not None else '').strip() == '\ufffc'


def alias_match(current, aliases):
    """公开的标题比较：只忽略首尾空白，保留收件人身份。"""
    return _alias_match(current, aliases)


def _uia_bound_to(uia, hwnd):
    """Accept the shipped driver's public binding and older private bindings.

    WeChatUIA(hwnd=...) stores hwnd, not _pinned_hwnd. An explicitly unbound
    public driver must still fail closed, even if private metadata is stale.
    Callers separately verify the live root, account, chat and input control.
    """
    try:
        missing = object()
        public = getattr(uia, 'hwnd', missing)
        legacy = int(getattr(uia, '_pinned_hwnd', 0) or 0)
        if int(hwnd) <= 0:
            return False
        if public is missing:
            return legacy == hwnd
        return int(public or 0) == hwnd and legacy in (0, hwnd)
    except (AttributeError, TypeError, ValueError):
        return False


def quarantined_input_value(gui, hwnd, aliases):
    """Read-only proof for a quarantined target; never creates/rebinds UIA.

    None means unavailable or a different target. Empty string is useful only
    after nonempty draft/value evidence was observable for this quarantine.
    """
    try:
        if gui is None or int(gui.main_hwnd) != hwnd:
            return None
        uia = getattr(gui, '_uia', None)
        if (uia is None or not _uia_bound_to(uia, hwnd)
                or uia._win is None or int(uia._win.NativeWindowHandle) != hwnd
                or not _alias_match(uia.current_chat(), aliases)):
            return None
        control = uia._chat_input()
        if (control is None or getattr(control, 'ControlTypeName', '') != 'EditControl'
                or not _alias_match(_input_title(getattr(control, 'Name', '')), aliases)
                or 'chat_input_field' not in str(getattr(control, 'AutomationId', '')).split('.')):
            return None
        pattern = control.GetValuePattern()
        value = pattern.Value if pattern is not None else None
        return value if isinstance(value, str) else None
    except Exception:
        return None


def guarded_send(gui, uia, hwnd, aliases, path, root, db, username, gate,
                 account_valid, activity_allowed, desktop=None, image_check=None,
                 sleep=time.sleep, confirm_timeout=5.0, sender=None, expected_digest=''):
    """One paste and at most one Enter; the caller owns send_lock + gui_lock.

    gate must reread disk and backend generation. Returns structured evidence,
    never a truthy response object pretending that a failed operation succeeded.
    Cancellation after paste is *unconfirmed*, as a draft may remain. No global
    cleanup keys are sent into a possibly changed window; clear such drafts by
    hand before any future send.
    """
    touched = False
    attempted_enter = False
    draft_observed = False

    def finish(status, error, draft_may_remain=False, draft_observed=False, *, reason=''):
        # 在调用系统选图、粘贴或提交之前就翻转标记，异常也不能把尝试误记成未发送。
        phase = 'submit' if attempted_enter else 'attachment' if touched else 'prepare'
        return result(status, error, draft_may_remain, draft_observed, phase=phase,
                      reason=reason or ('action_uncertain' if touched else 'precheck_failed'),
                      touched=touched, submitted=attempted_enter)

    try:
        if not gate():
            return finish('cancelled', 'stickers are disabled or generation expired')
        if not aliases or not hwnd or not account_valid() or not activity_allowed():
            return finish('failed', 'account or activity gate rejected the sticker')
        desktop = desktop or WindowsDesktop()
        identity = db_identity(db)
        baseline = watermark(db, username)
        approved, fingerprint = validate_path(path, root, image_check)
        if expected_digest and fingerprint[-1] != expected_digest:
            return finish('failed', 'sticker content changed after claim', reason='image_invalid')

        def guard(*, require_focus=True):
            # Potentially blocking HTTP/DB work precedes immediate window/title/focus reads.
            if not gate() or not activity_allowed() or not account_valid() or db_identity(db) != identity:
                return None
            if sender:
                import bg_media
                bg_media.check_window(sender)
                if sender.hwnd != hwnd:
                    return None
            if ((not sender and not desktop.foreground(hwnd)) or int(getattr(gui, 'main_hwnd', 0)) != hwnd
                    or not _uia_bound_to(uia, hwnd)
                    or uia._win is None or int(uia._win.NativeWindowHandle) != hwnd
                    or not _alias_match(uia.current_chat(), aliases)):
                return None
            control = uia._chat_input()
            if (control is None or getattr(control, 'ControlTypeName', '') != 'EditControl'
                    or not _alias_match(_input_title(getattr(control, 'Name', '')), aliases)):
                return None
            aid = str(getattr(control, 'AutomationId', '') or '')
            if 'chat_input_field' not in aid.split('.') or (not sender and require_focus and not desktop.focused(control, hwnd)):
                return None
            return control

        def guard_problem():
            """只读：返回第一条不满足的条件名，失败日志才有可操作信息。"""
            try:
                if not gate():
                    return 'gate(reloaded config/generation)'
                if not activity_allowed():
                    return 'activity gate (game/fullscreen/away)'
                if not account_valid():
                    return 'account evidence changed'
                if db_identity(db) != identity:
                    return 'database account changed'
                if not desktop.foreground(hwnd):
                    return 'WeChat is not the foreground window'
                if int(getattr(gui, 'main_hwnd', 0)) != hwnd:
                    return 'window driver points at another window'
                if not _uia_bound_to(uia, hwnd):
                    return 'UIA is pinned to another window'
                if uia._win is None or int(uia._win.NativeWindowHandle) != hwnd:
                    return 'UIA root window changed'
                chat = uia.current_chat()
                if not _alias_match(chat, aliases):
                    return 'current chat title does not match'
                control = uia._chat_input()
                if control is None:
                    return 'chat input control not found'
                if getattr(control, 'ControlTypeName', '') != 'EditControl':
                    return 'chat input is not an EditControl'
                if not _alias_match(_input_title(getattr(control, 'Name', '')), aliases):
                    return 'chat input title does not match'
                if 'chat_input_field' not in str(getattr(control, 'AutomationId', '') or '').split('.'):
                    return 'chat input has an unexpected AutomationId'
                if not desktop.focused(control, hwnd):
                    return 'chat input does not have keyboard focus'
                return ''
            except Exception as exc:                       # noqa: BLE001
                return 'guard read failed: ' + type(exc).__name__

        control = guard(require_focus=False)
        if control is None:
            problem = guard_problem() or 'unknown guard state'
            return finish('failed', 'cannot send yet: ' + problem)
        # 刚发完文字时微信输入框偶尔还有短暂残留（私聊里尤其常见），
        # 这里只「等它自己清空」，绝不替用户按删除键；等不到才失败。
        for _ in range(20):
            if _is_blank(desktop.value(control)):
                break
            sleep(0.2)
            control = guard(require_focus=False)
            if control is None:
                return finish('cancelled', 'send gates changed while waiting for an empty input')
        else:
            return finish('failed', 'input contains a draft; clear it manually before sending', draft_may_remain=True, reason='draft_present')
        # Validation can take time. Repeat guards before changing the clipboard/pasting.
        if validate_path(approved, root, image_check)[1] != fingerprint:
            return finish('failed', 'sticker file changed before paste')
        # 后台文字发送可能留下焦点在会话列表。只给已核验的空输入框设置一次焦点，
        # 并重新读取账号、会话、控件和真实键盘焦点，再允许粘贴。
        control = guard(require_focus=False)
        if control is None:
            return finish('cancelled', 'before paste: ' + (guard_problem() or 'send gates changed'))
        if sender:
            import bg_media
            chat = bg_media.exact_chat(bg_media.bg.read_ui(hwnd))

            def verify():
                if (validate_path(approved, root, image_check)[1] != fingerprint or not guard()):
                    raise ValueError('attachment gate changed')
                info = bg_media.bg.read_ui(hwnd)
                if not _alias_match(chat, aliases) or bg_media.exact_chat(info) != chat or not _is_blank(info['value']):
                    raise ValueError('attachment target changed')
                return info

            touched = True
            bg_media.choose_image(sender, str(approved), verify)
        elif not desktop.focused(control, hwnd):
            if not _is_blank(desktop.value(control)):
                return finish('cancelled', 'target or draft changed before focusing the chat input')
            desktop.focus(control)
            if guard() is None:
                return finish('failed', 'cannot send yet: ' + (guard_problem() or 'chat input focus could not be verified'))
        if not sender:
            control = guard()
            if control is None:
                return finish('cancelled', 'before paste: ' + (guard_problem() or 'send gates changed'))
            if not _is_blank(desktop.value(control)):
                return finish('cancelled', 'input acquired a draft before paste')
            if not gui.copy_files_to_clipboard([approved]):
                return finish('failed', 'unable to prepare attachment clipboard', reason='clipboard_unavailable')
            if validate_path(approved, root, image_check)[1] != fingerprint:
                return finish('failed', 'sticker file changed before paste', reason='image_invalid')
            control = guard()
            if control is None or not _is_blank(desktop.value(control)) or not desktop.clipboard_matches(approved):
                return finish('cancelled', 'target/focus/switch/draft/clipboard changed before paste')
            touched = True
            gui._input.key(0x56, ctrl=True)
        # 群聊缩略图可能晚于私聊出现。只等待已粘贴的同一份附件，不重放粘贴。
        # 每轮核对原账号、窗口、会话和焦点，一旦读到非预期草稿就立即停止。
        value = None
        deadline = time.monotonic() + 2.5
        for _ in range(25):
            if time.monotonic() >= deadline:
                break
            sleep(0.1)
            control = guard()
            if control is None:
                break
            value = desktop.value(control)
            if isinstance(value, str) and not _is_blank(value):
                break
        draft_observed = isinstance(value, str) and not _is_blank(value)
        if not _is_attachment(value):
            return finish('unconfirmed', 'no exact attachment draft evidence; Enter not pressed; clear draft manually; do not retry',
                          draft_may_remain=True, draft_observed=draft_observed)
        # 文件核验可能耗时，必须在最后一次窗口、焦点和草稿检查之前完成。
        if validate_path(approved, root, image_check)[1] != fingerprint:
            return finish('unconfirmed', 'attachment changed after paste; Enter not pressed',
                          draft_may_remain=True, draft_observed=draft_observed)
        # Recheck immediately at the irreversible action boundary, including backend generation.
        control = guard()
        if control is None:
            return finish('unconfirmed', 'send gates changed after paste (focus/target lost); Enter not pressed; clear draft manually; do not retry',
                          draft_may_remain=True, draft_observed=draft_observed)
        _post = desktop.value(control)
        if not _is_attachment(_post):
            evidence = 'unreadable' if _post is None else 'empty' if _is_blank(_post) else 'other draft'
            return finish('unconfirmed',
                          'send gates changed after paste (input: %s); Enter not pressed; clear draft manually; do not retry'
                          % evidence,
                          draft_may_remain=True, draft_observed=draft_observed)
        attempted_enter = True
        if sender:
            bg_media.submit_image(sender, chat)
        else:
            gui._input.key(0x0D)
        outcome = confirm_delivery(db, username, baseline, identity, gate,
                                   timeout=confirm_timeout, sleep=sleep,
                                   marker=_file_marker(approved))
        if outcome['status'] != 'confirmed':
            outcome.update(draft_may_remain=True, draft_observed=draft_observed)
        outcome['delivery'] = dict(phase='receipt',
                                   reason='confirmed' if outcome['status'] == 'confirmed' else 'receipt_missing',
                                   attachmentStarted=True, submitAttempted=True,
                                   draftMayRemain=bool(outcome.get('draft_may_remain')))
        return outcome
    except Exception as exc:
        if touched or attempted_enter:
            return finish('unconfirmed', 'attachment action is uncertain; a draft may remain; do not retry',
                          draft_may_remain=True, draft_observed=draft_observed)
        if isinstance(exc, StickerImageError):
            return finish('failed', str(exc), reason='image_invalid')
        return finish('failed', 'sticker safety checks or transport are unavailable')
