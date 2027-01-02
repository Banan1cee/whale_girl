# -*- coding: utf-8 -*-
"""Bridge runtime mixin: StickerMixin."""
import engine as G


class StickerMixin:

    def sticker_quarantine_allows(self, username, shown='', gui_locked=False):
        requested = str(username or '').strip()
        matches = [(key, entry) for key, entry in self.sticker_draft_quarantine.items() if key == requested or (not requested and (str(shown or '').strip() == key or str(shown or '').strip() in entry['aliases']))]
        if not matches:
            return True

        def inspect():
            for key, entry in matches:
                value = None
                try:
                    compat = self._compat_mod()
                    if self.ACCOUNT.get('verified') and int(self.ACCOUNT.get('hwnd') or 0) == entry['hwnd'] and (compat is not None) and (int(compat.pinned_window() or 0) == entry['hwnd']) and self.wechat_window_alive():
                        value = G.quarantined_input_value(self.gui, entry['hwnd'], entry['aliases'])
                except Exception:
                    pass
                if isinstance(value, str) and (not G.sticker_input_is_blank(value)):
                    entry['draft_observed'] = True
                if G.sticker_input_is_blank(value) and entry['draft_observed']:
                    self.sticker_draft_quarantine.pop(key, None)
                else:
                    return False
            return True
        if gui_locked:
            allowed = inspect()
        else:
            with self.gui_lock:
                allowed = inspect()
        if not allowed:
            G.log_throttled('uncertain-attachment-draft', '发送暂停：上次附件操作可能留有草稿；请手动清空目标输入框后重试。无法读取清空证据时，请手动清空后重启桥接。', ttl=60)
        return allowed

    def sticker_config_now(self):
        if not G.STICKER_TEST_ON:
            return None
        current = G.read_enabled_config(G.CONFIG_PATH)
        if current is None:
            G.STICKER_TEST_ON = False
            return None
        if str((current.get('wechat') or {}).get('account') or '').strip() != G.ACCOUNT_WANTED:
            return None
        return current

    def sticker_gate(self, generation, job_id=''):
        if not generation or self.sticker_config_now() is None:
            return False
        try:
            response = G.LOCAL_HTTP.get(self.sticker_base + '/api/stickers/gate', params={'id': job_id}, headers=self.sticker_headers, timeout=3)
            status = response.json() if response.status_code == 200 else None
            return bool(isinstance(status, dict) and status.get('ok') is True and (status.get('enabled') is True) and (status.get('generation') == generation) and (not job_id or any((isinstance(job, dict) and job.get('id') == job_id and (job.get('status') == 'sending') and (job.get('generation', generation) == generation) for job in status.get('jobs') or []))) and (self.sticker_config_now() is not None))
        except Exception:
            return False

    def sticker_activity_allowed(self, username=''):
        try:
            return not (self.foreground_is_fullscreen() or (username and (self.chat_paused(username) or not self.group_is_alive(username))))
        except Exception:
            return False

    def send_sticker(self, path, chat_display_name, chat_username='', generation='', job_id='',
                     *, expected_digest='', expected_account='', retry=False):
        """切到已核验的微信窗口，再向已聚焦的目标会话发送一次附件。"""
        from sticker_navigation import open_verified, rejected

        def failed(phase, reason, error, **kwargs):
            return rejected(G.log, job_id, phase, reason, error, **kwargs)

        if not job_id or not self.sticker_gate(generation, job_id):
            return G.sticker_result('cancelled', 'stickers are disabled or generation expired')
        if retry and not (expected_digest and expected_account and chat_username):
            return failed('prepare', 'image_invalid', 'retry identity or original image is unavailable')
        with self.send_lock, G._SendStateScope(len(str(path or ''))):
            if not self.sticker_gate(generation, job_id):
                return G.sticker_result('cancelled', 'stickers are disabled or generation expired')
            if not self.sticker_quarantine_allows(chat_username, chat_display_name):
                return failed('prepare', 'draft_present', 'an uncertain attachment draft must be cleared manually before further sends', draft=True)
            if not self.sticker_activity_allowed(chat_username):
                return failed('prepare', 'activity_blocked', 'activity gate rejected the sticker')
            if not self.account_send_allowed('表情包') or not self.ACCOUNT.get('verified') or (not self.wechat_window_alive()) or (not self.sticker_account_evidence_allowed()):
                return failed('prepare', 'account_unverified', 'target account window could not be verified')
            hwnd = int(self.ACCOUNT.get('hwnd') or 0)
            window = None
            try:
                desktop = G.WindowsDesktop()
                # 接收剪贴板图片时微信可能主动置前，等粘贴后再中止已来不及保护用户输入。
                if G.BACKGROUND_SEND and G.BG_SEND.get('enabled', True) and not G.BG_SEND.get('fallback', True):
                    import bg_media
                    from uia_tree import WHOLE_TEXT_VERSIONS
                    version = bg_media.bg._running_wechat_version(hwnd)
                    if version in WHOLE_TEXT_VERSIONS:
                        label = '.'.join(map(str, version))
                        return failed('prepare', 'precheck_failed', f'微信 {label} 严格后台仅发送文字，图片和表情包未发送。如需发图，请切换到「自动」或「仅前台」。')
                    if not desktop.foreground(hwnd):
                        return failed('prepare', 'precheck_failed', '后台严格模式不切换前台，未发送图片或表情包。')
                if not desktop.foreground(hwnd):
                    from sticker_window import StickerWindow
                    window = StickerWindow(self, desktop, hwnd)
                    if not window.prepare():
                        if window.reason == 'disabled':
                            return G.sticker_result('cancelled', 'stickers are disabled')
                        G.log_throttled('sticker-' + window.reason,
                                        '[sticker] stage=foreground result=failed reason=' + window.reason,
                                        ttl=60)
                        return failed('open', 'window_unavailable', 'could not bring the WeChat window to the foreground')
                    G.log_throttled('sticker-foreground', '[sticker] stage=foreground result=ready 表情包：已切到微信前台', ttl=120)
                with self.gui_lock:
                    current_gui = self.gui
                    if current_gui is None:
                        return failed('open', 'window_unavailable', 'window driver is not ready')
                    if not self.sticker_gate(generation, job_id):
                        return G.sticker_result('cancelled', 'stickers are disabled or generation expired')
                    try:
                        try:
                            canonical, aliases = G.resolve_sticker_target(self.db, chat_display_name, chat_username)
                        except Exception as exc:
                            return failed('resolve', 'target_unresolved', 'target cannot be resolved uniquely', exc=exc)
                        if retry and canonical != chat_username:
                            return failed('resolve', 'target_unresolved', 'original recipient no longer matches')
                        if not self.send_policy_allows(canonical, chat_display_name):
                            return G.sticker_result('cancelled', 'chat is blocked by the send policy')
                        if not self.sticker_quarantine_allows(canonical, chat_display_name, gui_locked=True):
                            return failed('prepare', 'draft_present', 'an uncertain attachment draft must be cleared manually before further sends', draft=True)
                        if not self.sticker_activity_allowed(canonical):
                            return failed('prepare', 'activity_blocked', 'target or activity gate rejected the sticker')
                        if (not self.sticker_gate(generation, job_id) or not desktop.foreground(hwnd)
                                or (window and not window.valid())):
                            return G.sticker_result('cancelled', 'send gates changed before binding')
                        if not current_gui.use_window(hwnd) or int(current_gui.main_hwnd) != hwnd:
                            return failed('open', 'window_unavailable', 'unable to bind the verified account window')
                        uia = getattr(current_gui, '_uia', None)
                        if uia is None:
                            # 冷启动/驱动重建后缓存未初始化不等于不可用，先走正式获取入口。
                            uia = current_gui._get_uia()
                        if uia is None:
                            return failed('open', 'window_unavailable', 'UIA target proof is unavailable; no OCR fallback')
                        problem = open_verified(uia, aliases, job_id, G.log, G.time.sleep)
                        if problem:
                            problem['delivery']['resolvedId'] = canonical
                            return problem
                        aliases = getattr(aliases, 'search_keys', aliases)
                        current = self.sticker_config_now()
                        if current is None:
                            return G.sticker_result('cancelled', 'stickers are disabled')
                        directory = G.resolve_sticker_directory(current, G.ROOT)

                        def pinned_account_valid():
                            try:
                                if expected_account and expected_account != getattr(self.db, 'wxid', ''):
                                    return False
                                if window and not window.valid():
                                    return False
                                compat = self._compat_mod()
                                return bool(self.ACCOUNT.get('verified') and int(self.ACCOUNT.get('hwnd') or 0) == hwnd and self.sticker_account_evidence_allowed() and self.wechat_window_alive() and (compat is not None) and (int(compat.pinned_window() or 0) == hwnd))
                            except Exception:
                                return False

                        def transaction_gate():
                            if not self.sticker_gate(generation, job_id):
                                return False
                            if not self.send_policy_allows(canonical, chat_display_name):
                                return False
                            latest = self.sticker_config_now()
                            if latest is None:
                                return False
                            latest_dir = G.resolve_sticker_directory(latest, G.ROOT)
                            wanted_hwnd = int((latest.get('wechat') or {}).get('windowHwnd') or 0)
                            return G.os.path.normcase(G.os.path.abspath(latest_dir)) == G.os.path.normcase(G.os.path.abspath(directory)) and wanted_hwnd in (0, hwnd)
                        G.SEND_STATE['start'] = G.time.time()
                        try:
                            outcome = G.guarded_sticker_send(
                                current_gui, uia, hwnd, aliases, path, directory, self.db, canonical,
                                gate=transaction_gate, account_valid=pinned_account_valid,
                                activity_allowed=lambda: self.sticker_activity_allowed(canonical),
                                desktop=desktop, expected_digest=expected_digest)
                            if not isinstance(outcome, dict) or outcome.get('status') not in {'confirmed', 'unconfirmed', 'failed', 'cancelled'}:
                                raise ValueError('unknown attachment result')
                        except Exception:
                            outcome = G.sticker_result('unconfirmed', 'transport action is uncertain; a draft may remain; do not retry', draft_may_remain=True)
                        if outcome.get('delivery'):
                            outcome['delivery']['resolvedId'] = canonical
                        if outcome.get('draft_may_remain') or outcome.get('status') == 'unconfirmed':
                            self.sticker_draft_quarantine[canonical] = {'hwnd': hwnd, 'aliases': aliases, 'draft_observed': bool(outcome.get('draft_observed'))}
                        return outcome
                    except Exception:
                        return G.sticker_result('failed', 'sticker safety checks are unavailable')
            except Exception:
                return failed('open', 'window_unavailable', 'foreground safety checks are unavailable')
            finally:
                if window:
                    try:
                        window.restore()
                    except Exception:
                        G.log_throttled('sticker-restore', '表情包发送结束，未能还原微信窗口', ttl=60)

    def claim_and_send_sticker(self, item, expected_chat='', expected_username=''):
        """Atomic claim precedes every send, including normal webhook stickers.

        Never send from an unclaimed payload, never retry a claim or attachment,
        and never interpret a truthy result dictionary as confirmed delivery.
        """
        if not isinstance(item, dict) or not self.sticker_gate(item.get('generation')):
            return G.sticker_result('cancelled', 'stickers are disabled or generation expired')
        job_id = str(item.get('id') or '')
        if not job_id:
            return G.sticker_result('failed', 'sticker job id is missing')
        try:
            response = G.LOCAL_HTTP.post(self.sticker_base + '/api/stickers/claim', json={'id': job_id}, headers=self.sticker_headers, timeout=3)
            claimed = response.json() if response.status_code == 200 else None
            claimed = claimed.get('item') if isinstance(claimed, dict) and claimed.get('ok') is True else None
        except Exception:
            claimed = None
        if not isinstance(claimed, dict):
            return G.sticker_result('failed', 'sticker job was not claimed; nothing was sent')
        if claimed.get('account') and claimed['account'] != getattr(self.db, 'wxid', ''):
            outcome = G.sticker_result('cancelled', 'sender account changed', phase='prepare', reason='account_changed')
        elif claimed.get('id') != job_id or claimed.get('generation') != item.get('generation') or claimed.get('status') != 'sending' or (expected_chat and (not expected_username) and (claimed.get('chat') != expected_chat)) or (expected_username and claimed.get('chatUsername') != expected_username):
            outcome = G.sticker_result('failed', 'claimed job identity did not match the request')
        else:
            outcome = self.send_sticker(
                claimed.get('path'), claimed.get('chat') or '', claimed.get('chatUsername') or '',
                claimed.get('generation'), job_id, expected_digest=claimed.get('contentHash') or '',
                expected_account=claimed.get('account') or '', retry=bool(claimed.get('retryOf')))
        if self.sticker_gate(item.get('generation')):
            from sticker_navigation import job_tag
            payload = {'id': job_id, 'status': outcome['status'], 'error': outcome['error']}
            delivery = outcome.get('delivery')
            if delivery:
                payload['delivery'] = delivery
            for attempt in range(3):
                try:
                    resp = G.LOCAL_HTTP.post(self.sticker_base + '/api/stickers/ack', json=payload, headers=self.sticker_headers, timeout=8)
                    if getattr(resp, 'status_code', 0) in (200, 404, 409):
                        break
                except Exception as exc:
                    if attempt == 2:
                        G.log_throttled('sticker-ack-fail', '[sticker] job=%s stage=ack result=unknown type=%s' %
                                        (job_tag(job_id), type(exc).__name__), ttl=300)
                G.time.sleep(0.4)
            if self.sticker_config_now() is not None:
                G.log('[sticker] job=%s stage=%s result=%s reason=%s' % (
                    job_tag(job_id), (delivery or {}).get('phase', 'unknown'), outcome['status'],
                    (delivery or {}).get('reason', 'missing_evidence')))
        return outcome

    def cancel_reply_sticker(self, item, expected_username):
        """Release a reserved reply without claiming it or touching WeChat."""
        if not isinstance(item, dict) or not expected_username or self.sticker_config_now() is None:
            return False
        if not item.get('id') or not item.get('generation') or item.get('chatUsername') != expected_username:
            return False
        payload = {'id': item['id'], 'generation': item['generation'], 'chatUsername': expected_username}
        try:
            response = G.LOCAL_HTTP.post(self.sticker_base + '/api/stickers/cancel',
                                         json=payload, headers=self.sticker_headers, timeout=3)
            body = response.json() if response.status_code == 200 else None
            cancelled = bool(isinstance(body, dict) and body.get('ok') is True
                             and isinstance(body.get('item'), dict)
                             and body['item'].get('status') == 'cancelled'
                             and body['item'].get('id') == item['id']
                             and body['item'].get('generation') == item['generation']
                             and body['item'].get('chatUsername') == expected_username)
            G.log('[sticker] stage=cancel result=%s reason=reply_delivery_stopped' % ('cancelled' if cancelled else 'unconfirmed'))
            return cancelled
        except Exception as exc:
            G.log('[sticker] stage=cancel result=unconfirmed reason=cancel_request_failed type=%s' % type(exc).__name__)
            return False

    def sticker_test_loop(self):
        """常驻但默认休眠：关闭时不访问任何表情包接口、文件或窗口，也不打印日志。"""
        while True:
            try:
                if G.STICKER_TEST_ON and self.sticker_config_now() is not None:
                    response = G.LOCAL_HTTP.get(self.sticker_base + '/api/stickers/pending', headers=self.sticker_headers, timeout=3)
                    body = response.json() if response.status_code == 200 else None
                    items = body.get('items') if isinstance(body, dict) and body.get('ok') is True else []
                    for item in items if isinstance(items, list) else []:
                        if not G.STICKER_TEST_ON or self.sticker_config_now() is None:
                            break
                        self.claim_and_send_sticker(item)
            except Exception:
                pass
            G.time.sleep(5)
