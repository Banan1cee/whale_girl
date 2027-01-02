# -*- coding: utf-8 -*-
"""Bridge runtime mixin: SenderMixin."""
import engine as G

# 拍一拍的硬预算（BUGS #127）。拍不到就放弃，绝不能把可能卡住的原生界面调用
# 塞进全局发送锁：拍一拍曾经在「当前会话里没有可右键的对方消息行」时，
# 把 send_lock 永久占住，导致所有会话都不再回话。
PAT_PROBE_BUDGET = 3.5     # 秒：只读探测（找消息列表 / 翻屏找对方行）的总时限
PAT_LOCK_WAIT = 2.0        # 秒：等发送锁的上限；等不到就不拍，不排进发送队列
PAT_TOTAL_BUDGET = 9.0     # 秒：整次拍一拍（探测 + 右键点菜单）的硬截止
PAT_FAIL_BACKOFF = 20.0    # 秒：失败后同一会话的退避，避免连续触发重活


class SenderMixin:

    def bg_send(self, text, chat_display_name, chat_username=''):
        """后台通道：用已绑定的编辑框或窗口消息输入，再点击发送。

        见 `bridge/bg_sender.py` 与 `docs/微信消息后台发送.md`。只有确认未输入才可回退；
        不透明或可能已发送的结果按 handled 终止。**不动 gui、不碰 win32gui**，
        所以即使 wechatauto 的 UIA 引擎挂了这条也能用。
        """
        from send_attempt import operation_for_call, bind_runtime_identity
        import time as elapsed_time
        operation = operation_for_call(len(text))
        if not bind_runtime_identity(operation, self, chat_username):
            raise G.ChatIdentityError('后台通道账号或目标改变')
        clock = getattr(G.time, 'monotonic', elapsed_time.monotonic)
        if not G.BG_SEND.get('enabled', True) or self.BG_STATS['disabled']:
            return False
        hwnd = self._bg_hwnd()
        if not hwnd:
            return False
        from uia_navigation import busy
        if busy(hwnd):
            operation.record('cancelled', 'uia_search_busy')
            return False
        allow_foreground = G.BG_SEND.get('fallback', True)
        if clock() < self.BG_STATS['cooldownUntil']:
            return False
        if not operation.reserve('background'):
            return operation.result.handled
        try:
            import bg_sender
        except Exception:
            try:
                from . import bg_sender
            except Exception as e:
                self.BG_STATS['disabled'] = True
                G.log('后台通道：模块导入失败，本次运行内关闭这条通道：', repr(e))
                return False
        if allow_foreground and self.BG_STATS.get('residueHwnd') == hwnd:
            # 整段写入每次都会核对实际草稿。一次残留不能让后面的发送永久改走前台。
            from uia_tree import WHOLE_TEXT_VERSIONS
            version = getattr(bg_sender, '_running_wechat_version', lambda _: ())(hwnd)
            if version not in WHOLE_TEXT_VERSIONS:
                operation.record('not_sent', 'background_residue_session')
                return False
        try:
            bg_sender.configure(G.BG_SEND, state_file=G.os.path.join(G.ROOT, 'data', 'wechat-encoding.json'))
        except Exception:
            pass
        if chat_username:
            keys = self.aliases_for(chat_username, chat_display_name)
            if not keys:
                # 目标核验已剔除重名标题，不能在后台通道把同一标题加回去。
                operation.record('identity_mismatch', 'no_authorized_title')
                return False
        else:
            keys = [chat_display_name]

        account = getattr(self, 'ACCOUNT', {}).copy()
        bound_pid = account.get('pid') if account.get('verified') else None

        def account_guard():
            return (bind_runtime_identity(operation, self, chat_username)
                    and self.account_send_allowed('后台窗口复核') and self._bg_hwnd() == hwnd
                    and (not bound_pid or self.verified_wechat_pid() == bound_pid))

        def background_guard():
            return (G.BACKGROUND_SEND and G.BG_SEND.get('enabled', True) and account_guard()
                    and self.send_policy_allows(chat_username, chat_display_name)
                    and self.sticker_quarantine_allows(chat_username, chat_display_name))

        t0 = clock()
        try:
            ok, why = bg_sender.send(text, chat=keys, hwnd=hwnd, log=G.log,
                                     char_gap=G.BG_SEND.get('charGap', 0.04),
                                     strip_unencodable=G.BG_SEND.get('strip', True),
                                     verify=G.BG_SEND.get('verify', True), unhide=G.BG_SEND.get('unhide', True),
                                     char_mode=G.BG_SEND.get('charMode') or 'auto',
                                     allow_legacy_invoke=not allow_foreground,
                                     allow_tray=allow_foreground, draft_guard=account_guard,
                                     background_guard=background_guard)
        except Exception as e:
            ok, why = (False, 'exception:' + type(e).__name__)
            G.log_warn('后台通道异常：', repr(e))
        self.BG_STATS['tried'] += 1
        self.BG_STATS['last'] = why
        self.BG_STATS['lastAt'] = G.time.time()
        status = 'uncertain' if why == 'sent_unverified' else 'submitted' if ok else 'failed'
        G.log('[delivery] stage=background result=%s reason=%s' % (status, why))
        if why in ('foreground_changed', 'gate_changed', 'draft_cleared'):
            operation.record('cancelled', why)
            return False
        if why == 'chat_mismatch':
            operation.record('identity_mismatch', why)
            raise G.ChatIdentityError('后台通道：当前会话不是目标 %s' % G.safe_name(chat_display_name))
        if why == 'content_mismatch':
            operation.record('draft_dirty', why)
            raise G.DraftDirtyError('正文回读校验未通过，本次输入已清理，未发送（%s）' % why)
        if why == 'input_not_empty':
            operation.record('draft_dirty', why)
            raise G.DraftDirtyError('目标输入框已有草稿，本条未输入也未发送，请先手动处理草稿（input_not_empty）')
        if why == 'input_dirty':
            operation.record('draft_dirty', why)
            raise G.DraftDirtyError('本次输入中断或清理未确认，已暂停发送，请检查目标输入框（input_dirty）')
        if why == 'residue_left':
            # 这次提交不能重放。旧版的前台兜底只适用于后续新消息。
            self.BG_STATS['residueHwnd'] = hwnd
            if not allow_foreground:
                self.BG_STATS['cooldownUntil'] = clock() + 120
            operation.record('draft_dirty', why)
            raise G.DraftDirtyError('已尝试点击发送但输入框未清空，请先核对微信是否已收到，避免重复补发（residue_left）')
        if ok:
            self.BG_STATS.pop('residueHwnd', None)
            operation.effect_started = True
            operation.record('uncertain' if why == 'sent_unverified' else 'submitted', why)
            self.BG_STATS['ok'] += 1
            self.BG_STATS['treeFails'] = 0
            G.log('后台通道已处理（%s，未确认送达，%.1fs）' % (why, clock() - t0))
            return True
        if not operation.can_continue() and not operation.effect_started:
            return False
        safe_before_input = {'empty', 'no_window', 'minimized', 'tree_not_ready', 'chat_not_found',
                             'no_input_field', 'no_send_button', 'send_point_unavailable',
                             'gbk_unsupported', 'uipi_denied', 'input_unreadable', 'foreground_required'}
        if why not in safe_before_input:
            operation.effect_started = True
            operation.record('uncertain', str(why))
            G.log('后台通道结果不确定，禁止换通道重发：', str(why))
            return True
        operation.record('not_sent', why)
        G.log('后台通道确认未输入（%s，%.1fs），可准备其它通道：%s' % (why, clock() - t0, G.safe_name(chat_display_name)))
        if why == 'tree_not_ready':
            self.BG_STATS['treeFails'] += 1
            if self.BG_STATS['treeFails'] >= 3:
                self.BG_STATS['cooldownUntil'] = clock() + 600
                self.BG_STATS['treeFails'] = 0
                G.log_throttled('bg-tree-cooldown', '后台通道连续 3 次读不到控件树，先停 10 分钟再试（其余通道不受影响）。排查：python -m bridge --bg-probe')
        if why == 'uipi_denied':
            G.log_throttled('bg-uipi', '后台通道被 UIPI 拒绝：微信是管理员权限、桥接不是。把两边权限调成一样（都用管理员，或都不用）即可。')
        elif why == 'minimized':
            G.log_throttled('bg-min', '微信最小化了：零焦点通道要求窗口显示出来（用「显示但不激活」拉出来，不抢前台）。')
        elif why == 'tree_not_ready':
            G.log_throttled('bg-tree', '后台通道读不到控件树：确认微信没缩在托盘；4.2 需要 wechatauto 的 gate 热激活，必要时提权重试。诊断：python -m bridge --bg-probe')
        elif why == 'chat_not_found' and chat_username:
            G.log('后台通道：%s 不在会话列表里，改用会搜索的通道' % G.safe_name(chat_display_name))
        return False

    def uia_send(self, text, who, username='', *, require_foreground=False):
        """UIA 发送一次。True 表示已处理，不等于确认送达。"""
        from send_attempt import operation_for_call, bind_runtime_identity
        from send_input import is_blank, input_value
        operation = operation_for_call(len(text))
        if not operation.reserve('uia'):
            return operation.result.handled
        if not self.account_send_allowed('UIA'):
            operation.record('identity_mismatch', 'uia_account')
            return False
        if not self.wechat_window_alive():
            with self.gui_lock:
                self.UIA_CACHE['u'] = None
            return False
        from keyboard_guard import send_driver
        # 当前窗口已失效时，旧缓存不能作为另一条发送路径。
        with self.gui_lock:
            owner = self.gui
            try:
                u = send_driver(owner)
            except Exception:
                u = None
            self.UIA_CACHE['u'] = u
        if u is None:
            operation.record('not_sent', 'uia_unavailable')
            return False

        def window_binding():
            account = self.ACCOUNT.copy()
            db = getattr(self, 'db', None)
            return (account.get('hwnd'), account.get('pid'), account.get('verified'),
                    getattr(db, 'account', ''), getattr(db, 'wxid', ''))

        binding = window_binding()

        def same_window():
            if self.gui is not owner or binding != window_binding():
                return False
            hwnd, pid, verified = binding[:3]
            if not verified:
                return False
            try:
                # 微信重启后同一窗口句柄可能属于另一个进程，不能靠标题和句柄判定。
                root = getattr(u, '_win', None)
                return bool(hwnd and pid and getattr(u, 'hwnd', None) == hwnd
                            and getattr(u, '_bound_pid', None) == pid
                            and (root is None or root.NativeWindowHandle == hwnd)
                            and self.verified_wechat_pid() == pid)
            except Exception:
                return False

        def same_target():
            try:
                return (not operation.expired() and same_window() and bool(verified_chat)
                        and u.current_chat() == verified_chat and same_window() and not operation.expired())
            except Exception:
                return False

        if not same_window():
            with self.gui_lock:
                if self.gui is owner and self.UIA_CACHE.get('u') is u:
                    self.UIA_CACHE['u'] = None
                    self.gui = None
            operation.record('cancelled', 'uia_window_changed')
            G.log_warn('UIA 绑定的账号窗口已变化，本条停止，下次重新建立驱动')
            return False
        from uia_navigation import busy
        if busy(getattr(u, 'hwnd', 0)):
            operation.record('cancelled', 'uia_search_busy')
            return False
        if G.BACKGROUND_SEND:
            self.install_quiet_uia(u)
        # 后台通道结束后，UIA 切会话本身可能点击窗口，必须先完成前台准备。
        window = self.snapshot_win_state()
        if not window['hwnd'] or window['fg'] != window['hwnd']:
            forced = require_foreground or not G.BACKGROUND_SEND or getattr(G, 'MOMENTS_FORCE_FOREGROUND', False)
            operation.record('cancelled' if forced else 'not_sent', 'uia_foreground_lost')
            return False
        from uia_submit import prepare, submit
        composer = prepare(self, u, operation, G.time.sleep)
        if composer is None:
            return False
        keys = self.aliases_for(username, who) if username else [who]
        if username and not keys:
            operation.record('identity_mismatch', 'no_authorized_title')
            return False
        try:
            cur = None
            try:
                cur = u.current_chat()
            except Exception:
                pass
            hit_cur = cur == who or any((cur == k for k in keys if k))
            if not hit_cur and username:
                hit_cur = bool(cur) and self.open_cache.get(username) == cur
            if not hit_cur:
                if not u.open_chat(keys):
                    if not operation.can_continue():
                        return operation.result.handled
                    try:
                        u.back_to_chat_tab()
                    except Exception:
                        pass
                    if not operation.reserve('uia_reopen') or not u.open_chat(keys):
                        return False
                if username:
                    try:
                        self.open_cache[username] = u.current_chat() or ''
                        G.log('UIA 已切到会话：', G.safe_name(self.open_cache[username]))
                    except Exception:
                        pass
            verified_chat = self._require_chat_identity(u, who, keys, 'UIA')
            if not bind_runtime_identity(operation, self, username):
                raise G.ChatIdentityError('UIA 准备期间账号或目标改变')
            if (not self.account_send_allowed('UIA 复核') or not self.send_policy_allows(username, who)
                    or not self.sticker_quarantine_allows(username, who)):
                operation.record('cancelled', 'uia_gate_changed')
                return False
            if not is_blank(input_value(u)):
                raise G.DraftDirtyError('UIA 输入框有草稿或不可读，本条不输入')
            current = self.snapshot_win_state()
            if current['hwnd'] != window['hwnd'] or current['fg'] != window['hwnd']:
                operation.record('cancelled', 'uia_foreground_lost')
                return False
            if not same_target():
                operation.record('cancelled', 'uia_target_changed')
                return False
            if require_foreground or not G.BACKGROUND_SEND or getattr(G, 'MOMENTS_FORCE_FOREGROUND', False):
                # 前台通道按已核验的目标整段写入，避免依赖微信的回车设置。
                # 不再搜索、不借用其他窗口，也不在失败后再交给上游按一次回车。
                root = getattr(u, '_win', None)
                hwnd = int(getattr(root, 'NativeWindowHandle', 0) or 0)
                if hwnd:
                    import bg_sender
                    from uia_tree import WHOLE_TEXT_VERSIONS
                    if bg_sender._running_wechat_version(hwnd) in WHOLE_TEXT_VERSIONS:
                        def guard():
                            state = self.snapshot_win_state()
                            return (state['hwnd'] == state['fg'] == hwnd and not state['iconic']
                                    and int(getattr(u._find_main(), 'NativeWindowHandle', 0) or 0) == hwnd
                                    and same_target()
                                    and bind_runtime_identity(operation, self, username)
                                    and self.account_send_allowed('UIA 提交复核')
                                    and self.send_policy_allows(username, who)
                                    and self.sticker_quarantine_allows(username, who))

                        ok, reason = bg_sender.send(text, chat=[verified_chat], hwnd=hwnd, log=G.log,
                                                    unhide=False, foreground_guard=guard)
                        if not operation.result.terminal:
                            operation.record('submitted' if ok else 'cancelled', reason)
                        if operation.result.status == 'submitted' and (reason == 'sent_unverified' or not same_target()):
                            operation.record('uncertain', 'uia_composer_unverified_after_submit')
                        G.log('[delivery] stage=foreground_value result=%s reason=%s'
                              % (operation.result.status, reason))
                        return ok
            handled = submit(composer, verified_chat, text, operation, G.time.sleep)
            # 回读期间也可能换号、切会话或超过预算。只降低回执可信度，不再输入。
            if operation.result.status == 'submitted' and not same_target():
                operation.record('uncertain', 'uia_composer_unverified_after_submit')
            G.log('UIA 发送阶段=%s（不确定结果不重发）' % operation.result.status)
            return handled
        except (G.ChatIdentityError, G.DraftDirtyError) as exc:
            operation.record('identity_mismatch' if isinstance(exc, G.ChatIdentityError) else 'draft_dirty', type(exc).__name__)
            raise
        except Exception as e:
            operation.record('not_sent', 'uia_preparation:' + type(e).__name__)
            G.log_warn('UIA 发送异常：', repr(e))
        return False

    def recover_uia(self, reason=''):
        """强制重新热激活 UIA（rewrite gate byte + 校验），成功返回 True。

        微信跑久了会把 accessibility gate byte 归零，UIA 引擎就变成「假死」：
        能读消息、发不出去。以前只能重启桥接；这里让它自己救回来。
        """
        try:
            if self.gui is None:
                return False
            if not self.wechat_window_alive():
                with self.gui_lock:
                    self.UIA_CACHE['u'] = None
                G.log('UIA 重新热激活跳过（微信主窗当前不存在）')
                return False
            with self.gui_lock:
                self.UIA_CACHE['u'] = None
                from keyboard_guard import send_driver
                u = send_driver(self.gui, refresh=True)
                if self.uia_driver_ready(u):
                    self.UIA_CACHE['u'] = u
                else:
                    u = None
            if u is not None:
                G.log('UIA 已重新热激活%s' % ('（' + reason + '）' if reason else ''))
                return True
            G.log_warn('UIA 重新热激活失败%s' % ('（' + reason + '）' if reason else ''))
        except Exception as e:
            G.log('UIA 重新热激活异常：', repr(e))
        return False

    def keyboard_send(self, text, chat_display_name, chat_username=''):
        """全局热键必须同时核对窗口和具体控件；正文粘贴后只允许一次提交。"""
        from send_attempt import operation_for_call, bind_runtime_identity
        from keyboard_guard import KeyboardGuard, KeyboardStopped
        from sticker_transport import _outgoing
        operation = operation_for_call(len(text))
        if not operation.reserve('keyboard'):
            return operation.result.handled
        if not self.account_send_allowed('键盘通道') or not bind_runtime_identity(operation, self, chat_username):
            operation.record('identity_mismatch', 'keyboard_account')
            return False
        guard = None
        try:
            import win32con
            guard = KeyboardGuard(self, operation, G.time.sleep)
            aliases = self.aliases_for(chat_username, chat_display_name) if chat_username else [chat_display_name]
            if not aliases:
                raise G.ChatIdentityError('键盘通道没有可核对的目标标题')
            t_start = G.time.time()
            guard.tap(ord('F'), ctrl=True)
            G.time.sleep(0.5)
            guard.search('')
            guard.write_clipboard(chat_display_name)
            guard.tap(ord('V'), lambda: guard.search(''), paste=chat_display_name, ctrl=True)
            G.time.sleep(0.8)
            guard.tap(win32con.VK_RETURN, lambda: guard.search(chat_display_name))
            G.time.sleep(0.9)
            guard.window()
            chat = self._require_chat_identity(guard.uia, chat_display_name, aliases, '键盘')
            if (not bind_runtime_identity(operation, self, chat_username)
                    or not self.account_send_allowed('键盘复核')
                    or not self.send_policy_allows(chat_username, chat_display_name)
                    or not self.sticker_quarantine_allows(chat_username, chat_display_name)):
                operation.record('cancelled', 'keyboard_gate_changed')
                return False
            guard.composer(chat)
            guard.write_clipboard(text)
            guard.composer(chat)
            if not operation.begin_effect('keyboard_paste'):
                return operation.result.handled
            # 发送授权复核可能阻塞。焦点、会话、草稿和剪贴板均须重新读取。
            guard.tap(ord('V'), lambda: guard.composer(chat), paste=text, ctrl=True)
            G.time.sleep(0.4)
            guard.tap(win32con.VK_RETURN, lambda: guard.composer(chat, text))
            for _ in range(8):
                G.time.sleep(0.5)
                guard.window()
                try:
                    msgs = self.db.get_messages(chat_username or chat_display_name, limit=5) or []
                except Exception:
                    continue
                for m in msgs:
                    try:
                        if float(m.get('create_time') or 0) <= t_start:
                            continue
                    except (TypeError, ValueError):
                        continue
                    if (_outgoing(self.db, m, guard.identity[1])
                            and str(m.get('content') or '').strip() == str(text).strip()):
                        guard.composer(chat)
                        operation.record('confirmed', 'keyboard_paste')
                        return True
            raise KeyboardStopped('keyboard_not_confirmed')
        except G.ChatIdentityError:
            if operation.effect_started:
                operation.record('uncertain', 'keyboard_target_changed')
                return True
            operation.record('identity_mismatch', 'keyboard_target_changed')
            raise
        except Exception as e:
            reason = str(e) if isinstance(e, KeyboardStopped) else 'keyboard_exception:' + type(e).__name__
            operation.record('uncertain' if operation.effect_started else 'cancelled', reason)
            G.log('键盘通道已停止，禁止重发，阶段=%s 原因=%s' % (operation.result.status, reason))
            return operation.result.handled
        finally:
            if guard is not None:
                guard.restore_clipboard()

    # 连续发送失败只是暂时停发：以前一旦停掉就永久跳过，要重启桥接才恢复。
    def chat_paused(self, chat_username):
        """这个会话要不要停发：被移出群是长期失效，连续失败只停一会儿。"""
        if not chat_username:
            return False
        if chat_username in self.dead_chats:
            return True
        until = (self.dead_chat_until or {}).get(chat_username) or 0
        if until and G.time.time() < until:
            return True
        if until:
            self.dead_chat_until.pop(chat_username, None)
            G.log('重新尝试发送（停发时间已到）：', G.safe_name(chat_username))
        return False

    def pause_chat(self, chat_username, display):
        retry_sec = 300
        if not chat_username:
            return
        self.dead_chat_until[chat_username] = G.time.time() + retry_sec
        G.log('连续发送失败，先停掉这个会话 %d 分钟：%s'
              % (retry_sec // 60, G.safe_name(display)))

    def send_policy_allows(self, chat_username, chat_display_name):
        # 排队、模型生成或语音合成期间都可能改名单，发送前向内核核对当前规则。
        base = self.bot_url.rsplit('/webhook', 1)[0]
        headers = {'x-whale-bridge': '1', 'x-bot-token': self.token}
        try:
            response = G.LOCAL_HTTP.post(base + '/api/wechat/send-permission', headers=headers,
                                         json={'chatId': chat_username, 'name': chat_display_name}, timeout=3)
            policy = response.json() if response.status_code == 200 else None
            if isinstance(policy, dict) and policy.get('ok') is True:
                if policy.get('allowed') is True:
                    return True
                reason = {'not_whitelisted': '不在白名单内', 'unresolved_chat': '无法确认会话 ID'}.get(policy.get('reason'), '已静音')
                G.log_throttled('send-policy-' + reason, '发言范围：' + reason + '，跳过发送', ttl=60)
                return False
        except Exception:
            pass
        G.log_throttled('send-policy-unavailable', '发言范围：内核未确认允许发送，已暂停', ttl=60)
        return False

    # ---------- 拍一拍：复用 wechatauto.poke 的头像定位与原生菜单 ----------

    def _pat_note_skip(self, key, target, reason, backoff=True):
        """记一次「这次不拍」；确实失败了才退避，忙碌类跳过不记罚。"""
        import time as _time
        if backoff:
            fails = getattr(self, 'PAT_FAIL', None)
            if fails is None:
                fails = self.PAT_FAIL = {}
            fails[key] = _time.monotonic()
        G.log('拍一拍跳过（原因=%s）：%s' % (reason or 'unknown', G.safe_name(target)))
        G.log('[delivery] stage=pat result=skipped reason=%s target=%s'
              % (reason or 'unknown', G.safe_name(target)))

    def _pat_probe_bounded(self, resolved, keys, deadline):
        """Run UIA initialization, identity checks, and avatar probing in a killable process."""
        import json
        import subprocess
        import sys
        hwnd = int(self.ACCOUNT.get('hwnd') or 0)
        if not hwnd:
            return None, None, 'window_unavailable'
        payload = json.dumps({'mode': 'probe', 'hwnd': hwnd,
                              'pid': int(self.ACCOUNT.get('pid') or 0),
                              'chat': str(resolved or ''), 'keys': list(keys or [resolved]),
                              'allow_open': not self.send_lock.locked()},
                             ensure_ascii=False).encode('utf-8')
        remaining = max(0.1, min(PAT_PROBE_BUDGET, deadline - G.time.monotonic()))
        worker = G.os.path.join(G.os.path.dirname(G.os.path.abspath(__file__)), 'pat_worker.py')
        try:
            run_worker = getattr(self, '_pat_worker_run', subprocess.run)
            result = run_worker(
                [sys.executable, '-X', 'utf8', '-B',
                 *(['-s'] if sys.platform == 'win32' and sys.flags.isolated else []), worker], input=payload,
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                timeout=remaining, creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
        except subprocess.TimeoutExpired:
            G.log('[wechat-ui] op=pat stage=probe result=timeout elapsed_ms=%d' % int(remaining * 1000))
            return None, None, 'probe_timeout'
        except Exception as exc:
            G.log_warn('[wechat-ui] op=pat stage=probe result=failed type=%s' % type(exc).__name__)
            return None, None, 'probe_worker_failed'
        try:
            response = json.loads(result.stdout.decode('utf-8'))
        except Exception:
            response = {}
        if result.returncode == 0 and response.get('ok') is True:
            return None, True, ''
        reason = response.get('reason')
        allowed = ('send_busy', 'chat_not_opened', 'chat_mismatch', 'window_mismatch',
                   'window_unavailable', 'uia_unavailable', 'wechatauto_api_missing',
                   'no_friend_row', 'probe_failed')
        if reason not in allowed:
            reason = 'probe_worker_exited'
        return None, None, reason

    def _pat_click_row(self, who, keys, deadline):
        """复用 wechatauto.poke 完成右键头像与原生“拍一拍”菜单点击。

        头像定位、DPI 换算、透明层点击、窗口归属和菜单识别全部由
        wechatauto 处理。原生调用在有时限的独立进程中执行，结果不明确时不会重试。
        """
        import json
        import subprocess
        import sys
        hwnd = int(self.ACCOUNT.get('hwnd') or 0)
        if not hwnd:
            G.log('拍一拍跳过：没有已核验的微信窗口句柄')
            return False, 'window_unavailable'
        payload = json.dumps({'mode': 'poke', 'hwnd': hwnd,
                              'pid': int(self.ACCOUNT.get('pid') or 0),
                              'chat': str(who or ''), 'keys': list(keys or [str(who or '')])},
            ensure_ascii=False).encode('utf-8')
        remaining = max(0.1, deadline - G.time.monotonic())
        worker = G.os.path.join(G.os.path.dirname(G.os.path.abspath(__file__)), 'pat_worker.py')
        try:
            run_worker = getattr(self, '_pat_worker_run', subprocess.run)
            result = run_worker(
                [sys.executable, '-X', 'utf8', '-B',
                 *(['-s'] if sys.platform == 'win32' and sys.flags.isolated else []), worker], input=payload,
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                timeout=remaining, creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
        except subprocess.TimeoutExpired:
            G.log('[wechat-ui] op=pat stage=poke result=timeout elapsed_ms=%d' % int(remaining * 1000))
            return False, 'worker_timeout'
        except Exception as exc:
            G.log_warn('[wechat-ui] op=pat stage=worker_start result=failed type=%s' % type(exc).__name__)
            return False, 'worker_start'
        try:
            response = json.loads(result.stdout.decode('utf-8'))
        except Exception:
            response = {}
        if result.returncode == 0 and response.get('ok') is True:
            G.log('[pat] wechatauto.poke ok %s' % G.safe_name(who))
            return True, 'sent'
        reason = response.get('reason')
        if reason in ('window_mismatch', 'chat_mismatch', 'window_unavailable', 'uia_unavailable', 'poke_failed'):
            G.log('[wechat-ui] op=pat stage=poke result=failed reason=%s' % reason)
        else:
            G.log('[wechat-ui] op=pat stage=poke result=failed reason=worker_exited code=%d' % result.returncode)
        return False, reason if reason in ('window_mismatch', 'chat_mismatch', 'window_unavailable',
                                            'uia_unavailable', 'poke_failed') else 'worker_exited'

    def send_pat(self, chat_display_name, chat_username='', pat_id=''):
        """在微信里对当前会话的对方发起「拍一拍」，并把结果回执给内核。

        拍一拍不是消息：它不经过输入框和发送按钮，实际动作复用
        ``wechatauto.poke()``（DPI 头像定位 + 原生 UIA 菜单）。失败只记日志，
        不补发文字，避免把「没拍到」伪装成「拍到了」。

        两条硬约束（BUGS #127）：拍不到就跳过，绝不让它拖住别的消息。
          1. 找行这种只读探测放在守护线程里、带硬截止；上游原生界面调用
             一旦卡住，只丢这一条拍一拍，不占消息 worker；
          2. 右键点菜单这种必须串行的动作才进 ``send_lock``，等锁有上限、
             进锁后每一步都看截止时间，不会再让全局发送锁被永久占住。

        无论拍没拍到，只要内核给了回执单号（``patId``）就回一条
        ``POST /api/pat/ack``：内核据此落账每小时额度、并把结果记进动作账本，
        下一轮她才知道自己到底拍没拍到（BUGS #128）。
        """
        ok = False
        reason = 'unknown'
        try:
            ok, reason = self._send_pat_impl(chat_display_name, chat_username)
        except Exception as exc:
            reason = 'exception'
            G.log_warn('拍一拍异常（不影响正文回复）：', repr(exc))
        if pat_id:
            self.notify_pat_result(chat_username or chat_display_name, pat_id, ok, reason)
        return bool(ok)

    def notify_pat_result(self, chat_username, pat_id, ok, reason):
        """把拍一拍结果回执给内核（best-effort：回执失败只记日志，不影响回复）。"""
        try:
            base = self.bot_url.rsplit('/webhook', 1)[0]
            headers = {'x-whale-bridge': '1'}
            if self.token:
                headers['x-bot-token'] = self.token
            G.LOCAL_HTTP.post(base + '/api/pat/ack', headers=headers,
                              json={'chatId': str(chat_username or ''),
                                    'patId': str(pat_id or ''),
                                    'ok': bool(ok),
                                    'reason': str(reason or '')[:60]},
                              timeout=3)
        except Exception as exc:
            G.log_warn('拍一拍回执没送到内核（不影响回复）：', repr(exc))

    def _send_pat_impl(self, chat_display_name, chat_username=''):
        """拍一拍的实际执行体；返回 (是否拍到, 原因码)。"""
        import time as _time
        target = str(chat_display_name or '').strip()
        key = str(chat_username or target or '').strip()
        if not key or not target:
            return False, 'no_target'
        if not self._pat_feature_on():
            G.log('拍一拍功能已关闭，跳过发送：', G.safe_name(target))
            return False, 'feature_off'
        pat_last = getattr(self, 'PAT_LAST', None)
        if pat_last is None:
            pat_last = self.PAT_LAST = {}
        now = _time.monotonic()
        last = float(pat_last.get(key) or 0.0)
        cooldown = 8.0
        cfg = getattr(G, 'CURRENT_CONFIG', None) or {}
        if isinstance(cfg, dict):
            try:
                cooldown = float((cfg.get('pat') or {}).get('cooldownSec', 8) or 0)
            except Exception:
                cooldown = 8.0
        cooldown = max(0.0, min(3600.0, cooldown))
        if cooldown > 0 and now - last < cooldown:
            G.log('拍一拍冷却中（%.0f 秒），跳过：%s' % (cooldown, G.safe_name(target)))
            return False, 'cooldown'
        # 失败退避：拍不到时（当前会话没有可右键的对方行等）不要每条消息都把
        # 上游头像定位/窗口探测这套重活重来一遍。
        pat_fail = getattr(self, 'PAT_FAIL', None)
        if isinstance(pat_fail, dict):
            fail_at = float(pat_fail.get(key) or 0.0)
            if PAT_FAIL_BACKOFF > 0 and now - fail_at < PAT_FAIL_BACKOFF:
                G.log_throttled('pat-fail-backoff:' + key,
                                '拍一拍上次没拍成，%.0f 秒内不再重试：%s'
                                % (PAT_FAIL_BACKOFF, G.safe_name(target)), ttl=30)
                return False, 'fail_backoff'
        if chat_username and self.chat_paused(chat_username):
            G.log('跳过已失效的会话（拍一拍）：', G.safe_name(target))
            return False, 'chat_paused'
        if chat_username and self.is_self_chat(chat_username):
            G.log('拍一拍跳过：文件传输助手不支持拍一拍')
            return False, 'self_chat'
        if str(chat_username or '').lower().endswith('@chatroom'):
            # 群聊里右键只能拍到「当前可见的一条好友消息」的头像，无法保证是目标人；
            # 宁可不拍，也不要在群里拍错人。
            G.log('拍一拍跳过：群聊不主动拍（避免拍到别人）')
            return False, 'group_skip'
        resolved = self.ui_chat_name(chat_username, target)
        if not resolved:
            G.log('拍一拍跳过：会话名不可用：', G.safe_id(chat_username or target))
            return False, 'name_unresolved'
        if not self.account_send_allowed('拍一拍'):
            return False, 'account_denied'
        keys = [str(k).strip() for k in (self.aliases_for(chat_username, resolved) or [resolved])
                if str(k or '').strip()]
        if not keys:
            keys = [str(resolved)]
        if self.send_lock.locked():
            self._pat_note_skip(key, resolved, 'send_busy', backoff=False)
            return False, 'send_busy'
        deadline = now + PAT_TOTAL_BUDGET
        # UIA 初始化、会话核对和头像探测都在可终止子进程中运行。超时后子进程
        # 会被回收，不会留下继续访问共享 UIA/COM 状态的后台线程。
        def probe_in_foreground():
            got = self.force_send_foreground(
                lambda: self._pat_probe_bounded(resolved, keys, deadline),
                require_foreground=True, normalize=False)
            return got if isinstance(got, tuple) else (None, None, 'foreground_required')

        u, probe, reason = self.with_window_on_top(probe_in_foreground)
        if not probe:
            reason = reason or 'no_friend_row'
            self._pat_note_skip(key, resolved, reason,
                                backoff=reason not in ('send_busy', 'pat_busy', 'gui_busy'))
            return False, reason
        # 探测子进程已将消息列表恢复到底部。
        # 第二段：右键 + 点菜单必须和其它发送串行，但具体动作交给
        # wechatauto.poke()；等锁有上限，进锁后每一步都看截止时间。
        if not self.send_lock.acquire(timeout=PAT_LOCK_WAIT):
            self._pat_note_skip(key, resolved, 'send_busy', backoff=False)
            return False, 'send_busy'
        ok = False
        fail_reason = 'click_failed'
        try:
            if (not self.account_send_allowed('拍一拍复核')
                    or not self.send_policy_allows(chat_username, resolved)):
                self._pat_note_skip(key, resolved, 'policy_denied', backoff=False)
                return False, 'policy_denied'
            # wechatauto.poke 会检查微信是否真的在前台；复用现有安全的
            # force_send_foreground 准备窗口，不另写一套抢焦点/置顶逻辑。
            click_result = self.with_window_on_top(
                lambda: self.force_send_foreground(
                    lambda: self._pat_click_row(resolved, keys, deadline),
                    require_foreground=True, normalize=False))
            if isinstance(click_result, tuple) and len(click_result) == 2:
                ok, fail_reason = bool(click_result[0]), str(click_result[1])
            else:
                ok = bool(click_result)
        except G.ChatIdentityError as exc:
            G.log_error('拍一拍会话核对没通过：%s' % exc)
            ok = False
            fail_reason = 'identity_mismatch'
        except Exception as exc:
            G.log_warn('拍一拍异常：', repr(exc))
            ok = False
            fail_reason = 'exception'
        finally:
            self.send_lock.release()
        if ok:
            pat_last[key] = _time.monotonic()
            fails = getattr(self, 'PAT_FAIL', None)
            if isinstance(fails, dict):
                fails.pop(key, None)
            sent_at = getattr(self, 'PAT_SENT', None)
            if sent_at is None:
                sent_at = self.PAT_SENT = {}
            sent_at[key] = _time.time()
            G.log('[delivery] stage=pat result=submitted reason=wechat_unverified target=%s' % G.safe_name(resolved))
            return True, 'sent'
        self._pat_note_skip(key, resolved, fail_reason)
        return False, fail_reason

    def send_text(self, text, chat_display_name, chat_username='', force=False):
        from send_attempt import logical_operation, prepared_adapter, bind_runtime_identity
        from uia_navigation import busy
        if busy(self._bg_hwnd()):
            G.log('UIA 搜索尚未结束，本条不切换会话或输入')
            return False
        pending = getattr(self, '_text_send_inflight', None)
        if pending is not None and pending.is_alive():
            G.log('前一次不透明发送尚未结束，本条不进入输入框')
            return False
        if chat_username and self.chat_paused(chat_username):
            G.log('跳过已失效的会话：', G.safe_name(chat_display_name))
            return False
        if chat_username and (not self.group_is_alive(chat_username)):
            # 只有明确的移出通知才长期停发；成员表快照可能不全，下次发送重新核对。
            G.log('群成员表里没有当前账号，跳过本次发送：', G.safe_name(chat_display_name))
            return False
        if chat_username and self.is_self_chat(chat_username):
            # 微信里没有「和自己聊天」，只能发文件传输助手；否则会拿 wxid 去搜会话。
            chat_username, chat_display_name = 'filehelper', '文件传输助手'
        # 所有发送入口统一把「内部 id 当会话名」挡在这里。以前只有 care 会传 wxid，
        # 现在不管调用方是谁，都先换成昵称/备注；换不出来就放弃，别让 open_chat 空转。
        resolved = self.ui_chat_name(chat_username, chat_display_name)
        if not resolved:
            G.log('[delivery] stage=resolve_target result=failed reason=chat_name_unresolved chat=%s' % G.safe_id(chat_username or chat_display_name))
            hint = ('请为该群设置可搜索的群名或群备注'
                    if str(chat_username or chat_display_name).lower().endswith('@chatroom')
                    else '请为该联系人设置可搜索的备注')
            G.log_throttled('send-no-name-' + str(chat_username or chat_display_name)[:18],
                            '发送跳过：%s 没有可核对的会话名称，%s后重试'
                            % (G.safe_id(chat_username or chat_display_name), hint),
                            ttl=600)
            return False
        chat_display_name = resolved
        display = G.safe_name(chat_display_name)
        if not self.account_send_allowed('发送'):
            return False
        with self.send_lock, G._SendStateScope(len(text)), logical_operation(len(text)) as operation:
            if not bind_runtime_identity(operation, self, chat_username):
                return False
            pending = getattr(self, '_text_send_inflight', None)
            if pending is not None and pending.is_alive():
                return False
            if not self.send_policy_allows(chat_username, chat_display_name):
                return False
            if not self.sticker_quarantine_allows(chat_username, chat_display_name):
                return False
            t_start = G.time.time()
            allow_mark_dead = True
            foreground_fallback = False
            if G.BACKGROUND_SEND and G.BG_SEND.get('enabled', True):
                G.SEND_STATE['start'] = G.time.time()
                try:
                    if self.bg_send(text, chat_display_name, chat_username):
                        self.fail_streak.pop(chat_username, None)
                        if operation.result.status == 'uncertain':
                            G.log('后台发送结果未知，禁止重发（%.1fs）→ %s' % (G.time.time() - t_start, display))
                        elif operation.result.status == 'submitted':
                            G.log('后台发送已提交（%.1fs）→ %s' % (G.time.time() - t_start, display))
                        elif operation.result.status == 'confirmed':
                            G.log('后台发送已确认（%.1fs）→ %s' % (G.time.time() - t_start, display))
                        else:
                            G.log('后台发送已处理，结果尚未确认（阶段=%s，%.1fs）→ %s' % (operation.result.status, G.time.time() - t_start, display))
                        return True
                except G.DraftDirtyError as e:
                    allow_mark_dead = False
                    G.log_error('发送暂停：%s' % e)
                    return False
                except (G.ChatIdentityError, G.DraftDirtyError) as e:
                    G.log_error('会话核对没通过，这条不发（%s）：%s' % (display, e))
                    return False
                except Exception as e:
                    operation.effect_started = True
                    operation.record('uncertain', 'background_exception:' + type(e).__name__)
                    G.log('后台通道结果不确定，不再换通道：', type(e).__name__)
                    return True
                if not G.BG_SEND.get('fallback', True):
                    allow_mark_dead = False
                    G.log_error('后台通道失败且已关闭前台兜底，这条不发：', display)
                    return False
                foreground_fallback = operation.result.reason in ('foreground_required', 'background_residue_session')
                if foreground_fallback:
                    G.log('[delivery] stage=foreground result=prepare reason=%s' % operation.result.reason)
            if not operation.can_continue():
                return operation.result.handled
            with self.gui_lock:
                if self.gui is None:
                    G.log('初始化微信窗口驱动…（会抢一下焦点，约 5~10 秒）')
                    self.gui = self.new_window_driver()
            self.bind_gui_window(self.gui)
            uia_available = False
            try:
                from keyboard_guard import send_driver
                with self.gui_lock:
                    uia_available = send_driver(self.gui) is not None
            except Exception:
                uia_available = False

            def send_uia():
                if foreground_fallback:
                    return self.uia_send(text, chat_display_name, chat_username, require_foreground=True)
                return self.uia_send(text, chat_display_name, chat_username)

            G.SEND_STATE['start'] = G.time.time()
            try:
                if self.with_window_on_top(lambda: prepared_adapter(operation, 'uia', send_uia),
                                           require_foreground=foreground_fallback):
                    self.fail_streak.pop(chat_username, None)
                    G.log('UIA 已处理，阶段=%s（不等于确认送达）' % operation.result.status)
                    return True
            except (G.ChatIdentityError, G.DraftDirtyError) as e:
                operation.record('identity_mismatch' if isinstance(e, G.ChatIdentityError) else 'draft_dirty', type(e).__name__)
                G.log_error('会话或草稿核对没通过，这条不发（%s）' % display)
                return False
            except Exception as e:
                if operation.effect_started:
                    operation.record('uncertain', 'uia_exception')
                    return True
                G.log('UIA 准备未完成：', type(e).__name__)
            if not operation.can_continue():
                return operation.result.handled
            if operation.result.reason != 'uia_foreground_lost' and operation.reserve('recovery'):
                if self.recover_uia('发送失败'):
                    try:
                        if self.with_window_on_top(lambda: prepared_adapter(operation, 'uia_recovery', send_uia),
                                                   require_foreground=foreground_fallback):
                            self.fail_streak.pop(chat_username, None)
                            if operation.result.status == 'uncertain':
                                G.log('重新激活后的发送结果不确定，禁止重发：', display)
                            else:
                                G.log('重新激活 UIA 后已提交（未确认送达）→ %s' % display)
                            return True
                    except (G.ChatIdentityError, G.DraftDirtyError) as e:
                        operation.record('identity_mismatch' if isinstance(e, G.ChatIdentityError) else 'draft_dirty', type(e).__name__)
                        G.log_error('会话或草稿核对没通过，这条不发（%s）' % display)
                        return False
                    except Exception as e:
                        if operation.effect_started:
                            operation.record('uncertain', 'recovery_send_exception')
                            return True
                        G.log('重新激活后仍未准备好：', type(e).__name__)
            if not operation.can_continue():
                return operation.result.handled
            if not foreground_fallback and operation.reserve('foreground_preparation'):
                try:
                    # The previous attempts are proved pre-input failures.
                    # Preparation may now move the window, then invoke once.
                    if self.with_window_on_top(
                            lambda: prepared_adapter(operation, 'uia_foreground',
                                lambda: self.uia_send(text, chat_display_name, chat_username, require_foreground=True)),
                            require_foreground=True):
                        self.fail_streak.pop(chat_username, None)
                        G.log('安全前台准备后的发送阶段=%s' % operation.result.status)
                        return True
                except (G.ChatIdentityError, G.DraftDirtyError) as e:
                    operation.record('identity_mismatch' if isinstance(e, G.ChatIdentityError) else 'draft_dirty', type(e).__name__)
                    return False
                except Exception as e:
                    if operation.effect_started:
                        operation.record('uncertain', 'foreground_send_exception')
                        return True
                    G.log('前台准备未完成，尚未输入：', type(e).__name__)
            if not operation.can_continue():
                return operation.result.handled
            if uia_available:
                G.log('UIA 已可用，跳过驱动重建：', display)
            else:
                G.log_throttled('uia-unavailable', 'UIA 不可用：先试键盘通道；如果一直这样，到启动器「诊断」页点「UIA 自检」看原因（常见：微信需要重新登录、鲸鱼娘不是管理员而微信是、微信缩在托盘）', ttl=600)
                G.log('UIA 不可用，键盘通道未输入时尝试重建窗口驱动')
            if G.KEYBOARD_FALLBACK:
                G.SEND_STATE['start'] = G.time.time()
                try:
                    if prepared_adapter(operation, 'keyboard', lambda: self.keyboard_send(text, chat_display_name, chat_username)):
                        self.fail_streak.pop(chat_username, None)
                        G.log('键盘发送阶段=%s（未确认结果不重发）' % operation.result.status)
                        return True
                except (G.ChatIdentityError, G.DraftDirtyError) as e:
                    G.log_error('会话核对没通过，这条不发（%s）：%s' % (display, e))
                    return False
            if not operation.can_continue():
                return operation.result.handled
            if not uia_available:
                G.SEND_STATE['start'] = G.time.time()
                try:
                    from send_input import is_blank, input_value
                    if not operation.reserve('ocr'):
                        return operation.result.handled
                    with self.gui_lock:
                        try:
                            self.gui = self.new_window_driver()
                        except Exception as e:
                            G.log('重建窗口驱动失败：', repr(e))
                    self.bind_gui_window(self.gui)
                    target_gui = self.gui
                    with self.gui_lock:
                        u = send_driver(target_gui)
                    if u is None:
                        raise G.ChatIdentityError('重建后仍读不到当前会话，本条不输入')
                    chat = self._require_chat_identity(u, chat_display_name, self.aliases_for(chat_username, chat_display_name), '重建驱动')
                    if not is_blank(input_value(u)):
                        raise G.DraftDirtyError('重建后输入框有草稿或不可读')
                    if not bind_runtime_identity(operation, self, chat_username):
                        raise G.ChatIdentityError('重建期间账号或目标改变')
                    if (not self.account_send_allowed('重建后复核') or not self.send_policy_allows(chat_username, chat_display_name)
                            or not self.sticker_quarantine_allows(chat_username, chat_display_name)):
                        operation.record('cancelled', 'ocr_gate_changed')
                        return False
                    _box = {}
                    _ocr_cancel = G.threading.Event()

                    def _ocr_send():
                        try:
                            if _ocr_cancel.is_set():
                                return
                            # 重建后已经能读取会话。沿用同一条受控输入路径，不再按名称重新导航。
                            from uia_submit import prepare, submit
                            with self.gui_lock:
                                driver = send_driver(target_gui) if self.gui is target_gui else None
                            if driver is None or _ocr_cancel.is_set():
                                return
                            def send_rebuilt():
                                if _ocr_cancel.is_set():
                                    return False
                                composer = prepare(self, driver, operation, G.time.sleep, _ocr_cancel.is_set)
                                return submit(composer, chat, text, operation, G.time.sleep, stage='ocr_send')

                            _box['r'] = self.with_window_on_top(send_rebuilt, require_foreground=True)
                        except Exception as _e:
                            _box['e'] = _e
                        finally:
                            operation.finish_inflight()
                    _th = G.threading.Thread(target=_ocr_send, daemon=True)
                    self._text_send_inflight = _th
                    operation.begin_inflight()
                    try:
                        _th.start()
                    except Exception:
                        operation.finish_inflight()
                        raise
                    _th.join(min(8.0, max(0.0, operation.budget - (operation.clock() - operation.started))))
                    if _th.is_alive():
                        G.log('重建后的发送未返回，结果不确定，禁止重复及并行发送')
                        _ocr_cancel.set()
                        operation.record('uncertain', 'ocr_inflight_timeout')
                        return True
                    else:
                        if 'e' in _box:
                            raise _box['e']
                        resp = _box.get('r')
                    if bool(resp):
                        self.fail_streak.pop(chat_username, None)
                        return True
                    G.log('兜底发送失败：%s' % resp)
                except (G.ChatIdentityError, G.DraftDirtyError) as e:
                    operation.record('identity_mismatch' if isinstance(e, G.ChatIdentityError) else 'draft_dirty', type(e).__name__)
                    return False
                except Exception as e:
                    pending = getattr(self, '_text_send_inflight', None)
                    if pending is not None and pending.is_alive():
                        _ocr_cancel.set()
                        operation.record('uncertain', 'ocr_wait_exception')
                        return True
                    if operation.effect_started:
                        operation.record('uncertain', 'ocr_exception')
                        return True
                    G.log('兜底准备异常：%s' % type(e).__name__)
            if not operation.can_continue():
                return operation.result.handled
            if chat_username and allow_mark_dead:
                if G.time.time() - float(self.ACCOUNT.get('blockedAt') or 0) < 30:
                    G.log('账号窗口没确认，这条不算会话失效，先不发：', display)
                    return False
                self.fail_streak[chat_username] = self.fail_streak.get(chat_username, 0) + 1
                if self.fail_streak[chat_username] >= 2:
                    self.fail_streak[chat_username] = 0
                    self.pause_chat(chat_username, chat_display_name)
            G.log_error('发送最终失败，请把微信窗口保持在桌面、别最小化（这条 %d 字，正文不写日志）' % len(text))
            return False

    def send_at(self, member, text, chat_display_name, chat_username=''):
        """真 @；仅已知未输入的失败可回退，进入不透明调用后按 handled 终止。"""
        from send_attempt import logical_operation, bind_runtime_identity
        from send_input import is_blank, input_value
        pending = getattr(self, '_text_send_inflight', None)
        if pending is not None and pending.is_alive():
            return False
        if not member or not text:
            return False
        strict = G.BACKGROUND_SEND and G.BG_SEND.get('enabled', True) and not G.BG_SEND.get('fallback', True)
        if strict:
            window = self.snapshot_win_state()
            if not window['hwnd'] or window['fg'] != window['hwnd']:
                # 尚未输入，普通群回复可沿用后台文字通道。
                return False
        # 和 send_text 同一道闸：群名/成员名可能是 wxid，@ 的时候同样搜不到。
        chat_display_name = self.ui_chat_name(chat_username, chat_display_name)
        if not chat_display_name:
            return False
        if chat_username and (self.chat_paused(chat_username) or not self.group_is_alive(chat_username)):
            return False
        if not self.account_send_allowed('@ 成员'):
            return False
        with self.send_lock, G._SendStateScope(len(text)), logical_operation(len(text)) as operation:
            if not bind_runtime_identity(operation, self, chat_username):
                return False
            pending = getattr(self, '_text_send_inflight', None)
            if pending is not None and pending.is_alive():
                return False
            if not self.send_policy_allows(chat_username, chat_display_name):
                return False
            if not self.sticker_quarantine_allows(chat_username, chat_display_name):
                return False
            with self.gui_lock:
                if self.gui is None:
                    G.log('初始化微信窗口驱动…（会抢一下焦点，约 5~10 秒）')
                    self.gui = self.new_window_driver()
            self.bind_gui_window(self.gui)
            try:
                if not operation.reserve('mention'):
                    return operation.result.handled
                from keyboard_guard import send_driver
                with self.gui_lock:
                    u = send_driver(self.gui)
                if u is None:
                    raise G.ChatIdentityError('@ 读不到当前会话')
                chat = self._require_chat_identity(u, chat_display_name, self.aliases_for(chat_username, chat_display_name), '@')
                if not is_blank(input_value(u)):
                    raise G.DraftDirtyError('@ 输入框有草稿或不可读')
                if not bind_runtime_identity(operation, self, chat_username):
                    raise G.ChatIdentityError('@ 准备期间账号或目标改变')
                if (not self.account_send_allowed('@ 复核') or not self.send_policy_allows(chat_username, chat_display_name)
                        or not self.sticker_quarantine_allows(chat_username, chat_display_name)):
                    operation.record('cancelled', 'mention_gate_changed')
                    return False
                from uia_submit import prepare, submit

                def send_mention():
                    composer = prepare(self, u, operation, G.time.sleep)
                    return submit(composer, chat, text, operation, G.time.sleep, stage='mention', member=member)

                ok = bool(self.with_window_on_top(send_mention, require_foreground=not strict))
                if ok:
                    G.log('@ 已处理，阶段=%s → %s' % (operation.result.status, G.safe_name(chat_display_name)))
                    return True
                G.log('@ 成员失败（%s），改用普通发送' % G.safe_name(member))
            except (G.ChatIdentityError, G.DraftDirtyError) as e:
                operation.record('identity_mismatch' if isinstance(e, G.ChatIdentityError) else 'draft_dirty', type(e).__name__)
                return False
            except Exception as e:
                if operation.effect_started:
                    operation.record('uncertain', 'mention_exception')
                    return True
                G.log('@ 成员异常：', repr(e))
        return False
