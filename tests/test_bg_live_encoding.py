"""模拟同一微信窗口运行时切换编码；绝不接触真实微信或输入设备。"""
import ctypes
import os
import sys
import unittest
import tempfile
import ast
import time
from types import SimpleNamespace
from contextlib import nullcontext
from unittest.mock import patch, Mock

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from bridge import bg_sender as bg


class ComposerRecoveryTests(unittest.TestCase):
    def test_recovery_only_reads_and_observes_intermediate_chat_change(self):
        missing = dict(chat=None, edit=None, value=None, nodes=[])
        ready = dict(chat='目标', edit=object(), value='正文', nodes=[1] * 150)
        for second, expected in ((missing, True), (dict(ready, value=None), True),
                                 (dict(ready, value=None, chat='其他'), False)):
            with self.subTest(chat=second['chat']), \
                    patch.object(bg, 'read_ui', side_effect=[missing, second, ready]) as read, \
                    patch.object(bg, '_wake_with_hotkey') as wake, \
                    patch.object(bg, 'user32') as win, \
                    patch.object(bg._ScreenReader, 'enable') as spi, \
                    patch.object(bg, '_gate_pulse') as activate, patch.object(bg.time, 'sleep'):
                _, _, stable = bg._read_typed_composer(
                    42, '目标', '正文', deadline=time.monotonic() + 5)
                self.assertEqual(stable, expected)
                self.assertEqual(read.call_count, 3 if expected else 2)
                wake.assert_not_called()
                win.ShowWindow.assert_not_called()
                spi.assert_not_called()
                activate.assert_not_called()

    def test_slow_read_cannot_authorize_recovery_or_submission(self):
        for value in (None, '正文'):
            tick = [0.0]

            def read(_hwnd):
                tick[0] += 1.0
                return dict(chat='目标', edit=object(), value=value, nodes=[1] * 150)

            with self.subTest(value=value), patch.object(bg, 'read_ui', side_effect=read), \
                    patch.object(bg, '_ensure_tree') as recover, \
                    patch.object(bg.time, 'monotonic', side_effect=lambda: tick[0]):
                info, observed, stable = bg._read_typed_composer(42, '目标', '正文', deadline=0.5)
                self.assertEqual((info.get('value'), observed, stable), (None, None, False))
                recover.assert_not_called()

    def test_cancelled_read_does_not_start_recovery(self):
        missing = dict(chat=None, edit=None, value=None, nodes=[])
        with patch.object(bg, 'read_ui', return_value=missing) as read, \
                patch.object(bg, '_ensure_tree') as recover:
            self.assertFalse(bg._read_typed_composer(
                42, '目标', '正文', deadline=time.monotonic() + 5, should_stop=lambda: read.called)[2])
            recover.assert_not_called()

    def test_missing_tree_or_value_recovers_once(self):
        ready = dict(chat='目标', edit=object(), value='正文', nodes=[1] * 150)
        for missing in (dict(chat=None, edit=None, value=None, nodes=[]),
                        dict(ready, value=None)):
            with self.subTest(tree=bool(missing['nodes'])), \
                    patch.object(bg, 'read_ui', return_value=missing), \
                    patch.object(bg, '_ensure_tree', return_value=ready) as recover:
                _, value, stable = bg._read_typed_composer(
                    42, '目标', '正文', deadline=time.monotonic() + 5)
                self.assertEqual((value, stable), ('正文', True))
                recover.assert_called_once_with(42, unhide=False, wake=False, want_edit=True,
                                                need_value=True)

    def test_changed_chat_is_never_recovered(self):
        other = dict(chat='其他', edit=object(), value=None, nodes=[1] * 150)
        with patch.object(bg, 'read_ui', return_value=other), \
                patch.object(bg, '_ensure_tree') as recover:
            _, _, stable = bg._read_typed_composer(42, '目标', '正文', deadline=time.monotonic() + 5)
            self.assertFalse(stable)
            recover.assert_not_called()

    def test_stop_during_recovery_discards_snapshot(self):
        missing = dict(chat=None, edit=None, value=None, nodes=[])
        ready = dict(chat='目标', edit=object(), value='正文', nodes=[1] * 150)
        with patch.object(bg, 'read_ui', return_value=missing), \
                patch.object(bg, '_ensure_tree', return_value=ready) as recover:
            info, _, stable = bg._read_typed_composer(
                42, '目标', '正文', deadline=time.monotonic() + 5, should_stop=lambda: recover.called)
            self.assertFalse(stable)
            self.assertIsNone(info.get('value'))
            recover.assert_called_once()


class BackgroundWindowFixture(unittest.TestCase):
    def setUp(self):
        self.state = dict(text='', actual='gbk', chat='测试群', sent=[], modes=[], clears=0,
                          unreadable=False, never_matches=False, clear_ok=True, switch_on_clear=False,
                          drop_linebreaks=False, short_first=False, stale_reads=0, replace_while_reading=False,
                          probes=[], input_tick=123, foreground=4242, manual_draft=False,
                          other_app_input=False, raise_on_clear=False, switch_on_send=False,
                          probe_lag=0, probe_lost=False, uia_ok=False, touch_during_probe=False,
                          click_lost=False, clicks=0, send_button=None, click_point_valid=True, node_count=200)
        state = self.state

        class Sender:
            def __init__(self, hwnd):
                self.hwnd = hwnd

            def type_text(self, text, char_gap=0, strip_unencodable=True, mode='gbk', should_stop=None):
                if should_stop and should_stop():
                    return False, []
                (state['probes'] if text == '鲸' else state['modes']).append(mode)
                skipped = []
                if text == '鲸' and state['probe_lost']:
                    # 探测字根本没落进输入框，但用户这时正好动了一下键鼠
                    state['input_tick'] += 1
                    return True, []
                if text == '鲸' and state['touch_during_probe']:
                    # 探测字打进去了，同时用户动了一下鼠标/键盘
                    state['input_tick'] += 1
                if mode == 'gbk':
                    payload, skipped = bg.encode_gbk(text, strip_unencodable)
                    if payload is None:
                        return False, skipped
                    text = payload.decode('gbk')
                state['text'] = text if mode == state['actual'] and not state['never_matches'] else '¾¨乱码'
                if state['drop_linebreaks']:
                    state['text'] = state['text'].replace('\r', '').replace('\n', '')
                if text != '鲸' and state['short_first'] and len(state['modes']) == 1:
                    state['text'] = state['text'][:-1]
                if state['manual_draft']:
                    state['text'] = '用户刚输入的草稿'
                    state['input_tick'] += 1
                if state['other_app_input']:
                    state['input_tick'] += 1
                return True, skipped

            def begin_input(self):
                pass

            def end_input(self):
                pass

            def click_screen(self, *xy):
                state['clicks'] += 1
                if state['click_lost']:
                    return
                state['sent'].append(state['text'])
                state['text'] = ''
                if state['switch_on_send']:
                    state['chat'] = '另一个群'

        def read(hwnd):
            value = None if state['unreadable'] and state['modes'] else state['text']
            if state['probe_lag'] and state['text'] == '鲸':
                # WM_CHAR 已经投出去，但 UIA 还没把字同步进控件模型
                state['probe_lag'] -= 1
                value = ''
            if state['modes'] and state['stale_reads']:
                state['stale_reads'] -= 1
                value = ''
            if state['modes'] and state['replace_while_reading']:
                state['text'] += '手动输入'
            return dict(nodes=[1] * state['node_count'], edit=state.get('edit', object()), value=value, send_xy=(1, 2),
                        send_button=state['send_button'], chat=state['chat'])

        def clear(*args):
            if state['raise_on_clear']:
                raise RuntimeError('UIA 控件断开')
            state['clears'] += 1
            if state['clear_ok']:
                state['text'] = ''
            if state['switch_on_clear']:
                state['chat'] = '另一个群'
            return state['clear_ok']

        def uia_write(edit, text):
            if not state['uia_ok']:
                return False
            state['text'] = text
            return True

        for name, replacement in [
            ('user32', Mock(IsIconic=lambda h: False, GetForegroundWindow=lambda: state['foreground'])),
            ('WeChatSender', Sender),
            ('read_ui', read), ('_ensure_tree', lambda *a, **k: read(1)),
            ('open_chat', lambda *a, **k: True), ('_WriteGuard', nullcontext),
            ('_clear_composer', clear), ('_detect_char_mode_by_version', lambda h=0: 'utf16'),
            ('_last_input_tick', lambda: state['input_tick']),
            ('_click_point_on_window', lambda _hwnd, _xy: state['click_point_valid']),
            ('_running_wechat_version', lambda _hwnd: (4, 1, 13, 10)),
            ('_uia_write', uia_write),
        ]:
            p = patch.object(bg, name, replacement)
            p.start()
            self.addCleanup(p.stop)
        p = patch.object(bg.time, 'sleep', lambda _: None)
        p.start()
        self.addCleanup(p.stop)
        bg._DETECTED_MODES.clear()
        bg._CONFIGURED_MODES.clear()
        p = patch.object(bg, '_MODE_STATE_FILE', None)
        p.start()
        self.addCleanup(p.stop)
        p = patch.object(bg, '_LAST_MODE_STATE', '')
        p.start()
        self.addCleanup(p.stop)
        bg._DETECT_DIRTY.clear()
        self.addCleanup(bg._DETECTED_MODES.clear)
        self.addCleanup(bg._CONFIGURED_MODES.clear)


class LiveEncodingTests(BackgroundWindowFixture):
    def test_background_recovery_preserves_window_and_never_replays_text(self):
        original = bg.read_ui
        for root, chat, expected_clicks in ((4242, '测试群', 1), (77, '测试群', 0), (4242, '其他', 0)):
            self.state.update(actual='utf16', foreground=9876, text='', modes=[], clicks=0, sent=[])
            reads = 0

            def read(hwnd):
                nonlocal reads
                info = original(hwnd)
                if self.state['modes']:
                    reads += 1
                    if reads == 1:
                        info.update(value=None, edit=None, chat=None, nodes=[])
                    elif reads == 2:
                        info.update(ctrl=SimpleNamespace(NativeWindowHandle=root), chat=chat)
                return info

            with self.subTest(root=root, chat=chat), patch.object(bg, 'read_ui', side_effect=read), \
                    patch.object(bg, '_ensure_tree', side_effect=lambda hwnd, **_: read(hwnd)):
                result = self.send(char_mode='utf16', background_guard=lambda: True)
                self.assertEqual(result[0], bool(expected_clicks))
                self.assertEqual(self.state['clicks'], expected_clicks)
                self.assertEqual(self.state['modes'], ['utf16'])
                self.assertEqual(self.state['clears'], 0)

    def test_revoked_background_permission_during_read_stops_legacy_click(self):
        self.state.update(actual='utf16', foreground=9876, send_button=SimpleNamespace(IsEnabled=True))
        original = bg.read_ui
        allowed = [True]

        def read(hwnd):
            info = original(hwnd)
            if self.state['modes'] and allowed[0]:
                allowed[0] = False
                info['value'] = None
            return info

        with patch.object(bg, 'read_ui', side_effect=read):
            self.assertFalse(self.send(char_mode='utf16', background_guard=lambda: allowed[0])[0])
        self.assertEqual(self.state['modes'], ['utf16'])
        self.assertEqual(self.state['clicks'], 0)
        self.assertEqual(self.state['clears'], 0)

    def send(self, **kwargs):
        return bg.send('鲸鲸测试', chat='测试群', hwnd=4242, **kwargs)

    def send_with_watch(self, watch):
        class Scope:
            def __enter__(self):
                watch.start = lambda: None
                return watch

            def __exit__(self, *_args):
                return False

        with patch.object(bg, '_restore_minimized', lambda *_args, **_kwargs: Scope()):
            return self.send()

    def test_bridge_owned_activation_continues_and_completes_send(self):
        watch = SimpleNamespace(changed=True, user_takeover=False, started_input=123)
        self.assertEqual(self.send_with_watch(watch), (True, 'sent'))
        self.assertEqual(self.state['sent'], ['鲸鲸测试'])

    def test_user_foreground_takeover_stops_before_writing_or_sending(self):
        watch = SimpleNamespace(changed=True, user_takeover=True, started_input=123)
        self.assertEqual(self.send_with_watch(watch), (False, 'foreground_changed'))
        self.assertEqual(self.state['modes'], [])
        self.assertEqual(self.state['sent'], [])
        self.assertEqual(self.state['text'], '')
    def test_minimized_after_open_chat_never_starts_input(self):
        minimized = False

        def navigate(*args, **kwargs):
            nonlocal minimized
            minimized = True
            return True

        with patch.object(bg.user32, 'IsIconic', side_effect=lambda _: minimized), \
                patch.object(bg, 'open_chat', side_effect=navigate), \
                patch.object(bg, '_type_text') as write:
            self.assertEqual(self.send(char_mode='gbk'), (False, 'minimized'))
        write.assert_not_called()
        self.assertEqual(self.state['probes'], [])
        self.assertEqual(self.state['clicks'], 0)

    def test_minimized_after_typing_preserves_draft_instead_of_invoking_send(self):
        invoke = Mock()
        self.state['send_button'] = SimpleNamespace(
            IsEnabled=True, GetInvokePattern=lambda: SimpleNamespace(Invoke=invoke))
        with patch.object(bg.user32, 'IsIconic', side_effect=lambda _: bool(self.state['modes'])):
            self.assertEqual(self.send(char_mode='gbk'), (False, 'input_dirty'))
        invoke.assert_not_called()
        self.assertEqual(self.state['clicks'], 0)
        self.assertEqual(self.state['text'], '鲸鲸测试')

    def test_ambiguous_group_navigation_is_a_terminal_identity_failure(self):
        try:
            from send_attempt import operation_for_call
        except ImportError:
            from bridge.send_attempt import operation_for_call

        def ambiguous(*args, **kwargs):
            operation_for_call().record('identity_mismatch', 'ambiguous_group_rows')
            return False

        with patch.object(bg, 'open_chat', side_effect=ambiguous):
            self.assertEqual(self.send(), (False, 'chat_mismatch'))
        self.assertEqual(self.state['modes'], [])
        self.assertEqual(self.state['clicks'], 0)

    def test_background_uses_send_button_pattern_when_posted_click_would_be_lost(self):
        self.state.update(actual='utf16', click_lost=True)

        def invoke():
            self.state['sent'].append(self.state['text'])
            self.state['text'] = ''

        activate = Mock(side_effect=invoke)
        self.state['send_button'] = SimpleNamespace(
            IsEnabled=True, GetInvokePattern=lambda: SimpleNamespace(Invoke=activate))
        self.assertEqual(self.send(), (True, 'sent'))
        self.assertEqual(self.state['sent'], ['鲸鲸测试'])
        self.assertEqual(self.state['clicks'], 0)
        activate.assert_called_once_with()

    def test_auto_legacy_route_never_navigates_or_writes_to_background(self):
        with patch.object(bg, '_running_wechat_version', return_value=(4, 1, 15, 13)), \
                patch.object(bg, '_ensure_tree') as prepare, patch.object(bg, 'open_chat') as navigate:
            self.assertEqual(self.send(allow_legacy_invoke=False), (False, 'foreground_required'))
        prepare.assert_not_called()
        navigate.assert_not_called()
        self.assertEqual(self.state['modes'], [])
        self.assertEqual(self.state['clicks'], 0)

    def test_missing_invoke_pattern_keeps_coordinate_path(self):
        self.state.update(actual='utf16', send_button=SimpleNamespace(
            IsEnabled=True, GetInvokePattern=Mock(side_effect=RuntimeError('pattern unavailable'))))
        self.assertEqual(self.send(), (True, 'sent'))
        self.assertEqual(self.state['clicks'], 1)

    def test_wechat_42_and_unreadable_versions_avoid_silent_invoke(self):
        invoke = Mock()
        self.state.update(actual='utf16', node_count=76, send_button=SimpleNamespace(
            IsEnabled=True, GetInvokePattern=lambda: SimpleNamespace(Invoke=invoke)))
        versions = ((4, 2, 0, 13), (4, 2, 0, 53), ())
        for version in versions:
            with self.subTest(version=version), patch.object(bg, '_running_wechat_version', return_value=version):
                self.state.update(clicks=0, text='', sent=[])
                self.assertEqual(self.send(), (True, 'sent'))
                self.assertEqual(self.state['sent'], ['鲸鲸测试'])
                self.assertEqual(self.state['clicks'], 1)
        invoke.assert_not_called()

    def test_offscreen_coordinate_path_stops_before_writing(self):
        self.state.update(actual='utf16', click_point_valid=False)
        self.assertEqual(self.send(), (False, 'send_point_unavailable'))
        self.assertEqual(self.state['modes'], [])
        self.assertEqual(self.state['clicks'], 0)

    def test_disabling_verification_does_not_claim_confirmation(self):
        self.state.update(actual='utf16', click_lost=True)
        self.assertEqual(self.send(verify=False), (True, 'sent_unverified'))
        self.assertEqual(self.state['clicks'], 1)

    def test_invoke_exception_preserves_draft_and_prevents_second_submission(self):
        activate = Mock(side_effect=RuntimeError('no response after invoking'))
        self.state.update(actual='utf16', send_button=SimpleNamespace(
            IsEnabled=True, GetInvokePattern=lambda: SimpleNamespace(Invoke=activate)))
        self.assertEqual(self.send(), (False, 'input_dirty'))
        self.assertEqual(self.state['text'], '鲸鲸测试')
        self.assertEqual(self.state['clicks'], 0)
        activate.assert_called_once_with()

    def test_invoke_without_clearing_input_reports_residue_without_retrying(self):
        activate = Mock()
        self.state.update(actual='utf16', send_button=SimpleNamespace(
            IsEnabled=True, GetInvokePattern=lambda: SimpleNamespace(Invoke=activate)))
        self.assertEqual(self.send(), (False, 'residue_left'))
        self.assertEqual(self.state['text'], '鲸鲸测试')
        self.assertEqual(self.state['clicks'], 0)
        activate.assert_called_once_with()

    def test_disabled_send_button_does_not_submit(self):
        lookup = Mock()
        self.state.update(actual='utf16', send_button=SimpleNamespace(
            IsEnabled=False, GetInvokePattern=lookup))
        self.assertEqual(self.send(), (False, 'input_dirty'))
        self.assertEqual(self.state['text'], '鲸鲸测试')
        self.assertEqual(self.state['clicks'], 0)
        lookup.assert_not_called()

    def test_hot_switch_both_directions_uses_content_and_updates_cache(self):
        self.assertEqual(self.send(), (True, 'sent'))
        self.assertEqual(self.state['modes'], ['utf16', 'gbk'])
        self.assertEqual(self.state['sent'], ['鲸鲸测试'])
        self.assertEqual(bg._DETECTED_MODES[4242], 'gbk')
        self.state['actual'] = 'utf16'
        self.state['modes'].clear()
        self.assertEqual(self.send(), (True, 'sent'))
        self.assertEqual(self.state['modes'], ['gbk', 'utf16'])
        self.assertEqual(self.state['sent'], ['鲸鲸测试', '鲸鲸测试'])
        self.assertEqual(bg._DETECTED_MODES[4242], 'utf16')

    def test_verified_mode_stays_fixed_despite_original_manual_setting(self):
        self.assertEqual(self.send(char_mode='utf16'), (True, 'sent'))
        self.assertEqual(self.state['modes'], ['utf16', 'gbk'])
        self.state['modes'].clear()
        self.assertEqual(self.send(char_mode='utf16'), (True, 'sent'))
        self.assertEqual(self.state['modes'], ['gbk'])
        self.state['actual'] = 'utf16'
        self.state['modes'].clear()
        self.assertEqual(self.send(char_mode='utf16'), (True, 'sent'))
        self.assertEqual(self.state['modes'], ['gbk', 'utf16'])
        self.state['modes'].clear()
        self.assertEqual(self.send(char_mode='utf16'), (True, 'sent'))
        self.assertEqual(self.state['modes'], ['utf16'])

    def test_verified_mode_survives_bridge_restart(self):
        with tempfile.TemporaryDirectory() as root:
            file = os.path.join(root, 'encoding.json')
            bg.configure({}, state_file=file)
            self.assertEqual(self.send(char_mode='utf16'), (True, 'sent'))
            bg._DETECTED_MODES.clear()
            bg._CONFIGURED_MODES.clear()
            bg._MODE_STATE_FILE = None
            bg.configure({}, state_file=file)
            self.state['modes'].clear()
            self.assertEqual(self.send(char_mode='utf16'), (True, 'sent'))
            self.assertEqual(self.state['modes'], ['gbk'])

    def test_second_failure_never_clicks_send_even_if_verify_disabled(self):
        self.state['never_matches'] = True
        self.assertEqual(self.send(verify=False), (False, 'content_mismatch'))
        self.assertEqual(self.state['modes'], ['utf16'])
        self.assertEqual(self.state['probes'], ['utf16', 'gbk'])
        self.assertEqual(self.state['sent'], [])
        self.assertEqual(self.state['text'], '')

    def test_multiline_uses_whole_unicode_without_probing_or_flattening(self):
        self.state.update(actual='utf16', drop_linebreaks=True, uia_ok=True)
        legacy = SimpleNamespace(Value='', SetValue=Mock(side_effect=lambda text: self.state.update(text=text)))
        self.state['edit'] = SimpleNamespace(GetLegacyIAccessiblePattern=lambda: legacy)
        body = '第一段\r\n\r\n  第二段🐋\u2029' + '长文' * 1200 + r'C:\notes'
        expected = body.replace('\r\n', '\n').replace('\u2029', '\n')
        for foreground in (4242, 9876):
            with self.subTest(foreground=foreground):
                self.state.update(foreground=foreground, sent=[])
                with patch.object(bg, '_uia_write', wraps=bg._uia_write) as write:
                    self.assertEqual(bg.send(body, chat='测试群', hwnd=4242, char_mode='gbk'), (True, 'sent'))
                self.assertEqual(self.state['sent'], [expected])
                self.assertEqual(write.call_count, int(foreground == 4242))
        legacy.SetValue.assert_called_once_with(expected)
        self.assertEqual(self.state['modes'], [])
        self.assertEqual(self.state['probes'], [])
        self.assertNotIn(4242, bg._DETECTED_MODES)

    def test_multiline_readback_accepts_qt_paragraphs_and_wechat_faces(self):
        legacy = SimpleNamespace(Value='', SetValue=Mock(side_effect=lambda _: self.state.update(text='一\u2029二\ufffc\n')))
        self.state.update(foreground=9876, edit=SimpleNamespace(GetLegacyIAccessiblePattern=lambda: legacy))
        self.assertEqual(bg.send('一\n二[微笑]', chat='测试群', hwnd=4242), (True, 'sent'))
        self.assertEqual(self.state['clicks'], 1)

    def test_multiline_without_safe_writer_requests_fallback_before_input(self):
        self.state.update(foreground=9876, actual='utf16')
        for version in ((4, 1, 13, 10), (4, 2, 2, 13), (4, 2, 2, 16)):
            with self.subTest(version=version), patch.object(bg, '_running_wechat_version', return_value=version):
                self.assertEqual(bg.send('一\n二', chat='测试群', hwnd=4242), (False, 'foreground_required'))
        self.assertEqual(self.state['modes'], [])
        self.assertEqual(self.state['clicks'], 0)

    def test_multiline_never_submits_a_prefix_or_collapsed_lines_or_retries(self):
        self.state.update(foreground=9876, actual='utf16')
        for actual in ('一', '一 二', '一二', '一\n二加字'):
            with self.subTest(actual=actual):
                self.state['text'] = ''
                legacy = SimpleNamespace(Value='', SetValue=Mock(side_effect=lambda _: self.state.update(text=actual)))
                self.state['edit'] = SimpleNamespace(GetLegacyIAccessiblePattern=lambda: legacy)
                self.assertEqual(bg.send('一\n二', chat='测试群', hwnd=4242), (False, 'input_dirty'))
                legacy.SetValue.assert_called_once()
                self.assertEqual(self.state['text'], actual)
                self.assertEqual(self.state['clicks'], 0)
                self.assertEqual(self.state['clears'], 0)

    def test_multiline_protects_legacy_draft_and_ambiguous_write(self):
        legacy = SimpleNamespace(Value='草稿', SetValue=Mock(side_effect=RuntimeError('write failed')))
        self.state.update(foreground=9876, actual='utf16', edit=SimpleNamespace(GetLegacyIAccessiblePattern=lambda: legacy))
        self.assertEqual(bg.send('第一行\n第二行', chat='测试群', hwnd=4242), (False, 'input_not_empty'))
        legacy.SetValue.assert_not_called()
        legacy.Value = ''
        self.assertEqual(bg.send('第一行\n第二行', chat='测试群', hwnd=4242), (False, 'input_dirty'))
        legacy.SetValue.assert_called_once()
        self.assertEqual(self.state['modes'], [])
        self.assertEqual(self.state['clicks'], 0)

    def test_correct_encoding_with_a_dropped_character_does_not_retype_in_gbk(self):
        self.state.update(actual='utf16', short_first=True)
        self.assertEqual(self.send(), (True, 'sent'))
        self.assertEqual(self.state['modes'], ['utf16', 'utf16'])
        self.assertEqual(self.state['probes'], ['utf16'])
        self.assertEqual(self.state['sent'], ['鲸鲸测试'])

    def test_slow_uia_readback_does_not_clear_or_switch(self):
        self.state.update(actual='utf16', stale_reads=2)
        self.assertEqual(self.send(), (True, 'sent'))
        self.assertEqual(self.state['modes'], ['utf16'])
        self.assertEqual(self.state['clears'], 0)

    def test_background_prefers_window_messages_and_verifies_chinese_and_emoji(self):
        self.state.update(actual='utf16', foreground=9876, uia_ok=True, stale_reads=3)
        with patch.object(bg, '_uia_write', wraps=bg._uia_write) as uia:
            result = bg.send('你好🐋', chat='测试群', hwnd=4242, char_mode='utf16')
        self.assertEqual(result, (True, 'sent'))
        uia.assert_not_called()
        self.assertEqual(self.state['modes'], ['utf16'])
        self.assertEqual(self.state['sent'], ['你好🐋'])
        self.assertEqual(self.state['clicks'], 1)
        self.assertEqual(self.state['clears'], 0)

    def test_partial_background_write_cannot_be_replaced_by_uia(self):
        self.state.update(actual='utf16', foreground=9876, uia_ok=True)

        def partial(*args, **kwargs):
            self.state['text'] = '鲸'
            raise OSError('fixture partial post')

        with patch.object(bg.WeChatSender, 'type_text', side_effect=partial) as typed, \
                patch.object(bg, '_uia_write', wraps=bg._uia_write) as uia:
            self.assertEqual(self.send(char_mode='utf16'), (False, 'input_dirty'))
        typed.assert_called_once()
        uia.assert_not_called()
        self.assertEqual(self.state['text'], '鲸')
        self.assertEqual(self.state['clicks'], 0)
        self.assertEqual(self.state['clears'], 0)

    def test_background_partial_readback_never_overwrites_pending_characters(self):
        self.state.update(actual='utf16', foreground=9876, short_first=True)
        self.assertEqual(self.send(char_mode='utf16'), (False, 'input_dirty'))
        self.assertEqual(self.state['text'], '鲸鲸测')
        self.assertEqual(self.state['modes'], ['utf16'])
        self.assertEqual(self.state['clicks'], 0)
        self.assertEqual(self.state['clears'], 0)

    def test_delayed_background_prefix_waits_for_the_original_write(self):
        self.state.update(actual='utf16', foreground=9876, uia_ok=True)
        original = bg.read_ui
        pending_reads = 12

        def lagged_read(hwnd):
            nonlocal pending_reads
            info = original(hwnd)
            if self.state['modes'] and pending_reads:
                pending_reads -= 1
                info['value'] = '鲸鲸'
            return info

        with patch.object(bg, 'read_ui', side_effect=lagged_read):
            self.assertEqual(self.send(char_mode='utf16'), (True, 'sent'))
        self.assertEqual(self.state['modes'], ['utf16'])
        self.assertEqual(self.state['sent'], ['鲸鲸测试'])
        self.assertEqual(self.state['clicks'], 1)
        self.assertEqual(self.state['clears'], 0)

    def test_delayed_send_button_waits_without_retyping_or_submitting_early(self):
        self.state.update(actual='utf16', foreground=9876)

        class DelayedButton:
            @property
            def IsEnabled(_self):
                return self.state.get('ready_reads', 0) >= 12

        self.state['send_button'] = DelayedButton()
        original = bg.read_ui

        def counted_read(hwnd):
            info = original(hwnd)
            if self.state['text'] == '鲸鲸测试':
                self.state['ready_reads'] = self.state.get('ready_reads', 0) + 1
            return info

        with patch.object(bg, 'read_ui', side_effect=counted_read):
            self.assertEqual(self.send(char_mode='utf16'), (True, 'sent'))
        self.assertEqual(self.state['modes'], ['utf16'])
        self.assertEqual(self.state['sent'], ['鲸鲸测试'])
        self.assertEqual(self.state['clicks'], 1)

    def test_long_background_text_waits_for_each_chunk_before_appending(self):
        self.state.update(actual='utf16', foreground=9876)
        body = '后台消息🐋' * 18
        pieces = []
        acknowledged = ''
        original = bg.read_ui

        def write_piece(text, **_options):
            self.assertEqual(self.state['text'], acknowledged,
                             'next chunk must wait for the preceding draft to be observed')
            self.assertLessEqual(len(text), 32, 'limit queued characters before UIA acknowledgement')
            pieces.append(text)
            self.state['modes'].append('utf16')
            self.state['text'] += text
            return True, []

        def acknowledge(hwnd):
            nonlocal acknowledged
            info = original(hwnd)
            acknowledged = self.state['text']
            return info

        with patch.object(bg.WeChatSender, 'type_text', side_effect=write_piece), \
                patch.object(bg, 'read_ui', side_effect=acknowledge):
            self.assertEqual(bg.send(body, chat='测试群', hwnd=4242, char_mode='utf16'), (True, 'sent'))
        self.assertEqual(''.join(pieces), body)
        self.assertGreater(len(pieces), 1)
        self.assertEqual(self.state['sent'], [body])
        self.assertEqual(self.state['clicks'], 1)
        self.assertEqual(self.state['clears'], 0)

    def test_user_takeover_while_waiting_for_send_button_keeps_unsent_draft(self):
        self.state.update(actual='utf16', foreground=9876)
        watch = SimpleNamespace(changed=False, user_takeover=False, started_input=123)

        class DelayedButton:
            @property
            def IsEnabled(_self):
                watch.user_takeover = True
                return False

        self.state['send_button'] = DelayedButton()
        self.assertEqual(self.send_with_watch(watch), (False, 'input_dirty'))
        self.assertEqual(self.state['text'], '鲸鲸测试')
        self.assertEqual(self.state['clicks'], 0)
        self.assertEqual(self.state['clears'], 0)

    def test_long_background_text_stops_if_draft_changes_between_chunks(self):
        self.state.update(actual='utf16', foreground=9876)
        original = bg.read_ui
        pieces = []
        reads_after_write = 0

        def write_piece(text, **_options):
            pieces.append(text)
            self.state['text'] += text
            return True, []

        def changed_draft(hwnd):
            nonlocal reads_after_write
            if pieces:
                reads_after_write += 1
                if reads_after_write == 2:
                    self.state['text'] = '用户接着输入的草稿'
            return original(hwnd)

        with patch.object(bg.WeChatSender, 'type_text', side_effect=write_piece), \
                patch.object(bg, 'read_ui', side_effect=changed_draft):
            self.assertEqual(bg.send('后台消息' * 24, chat='测试群', hwnd=4242, char_mode='utf16'),
                             (False, 'input_dirty'))
        self.assertEqual(len(pieces), 1)
        self.assertEqual(self.state['text'], '用户接着输入的草稿')
        self.assertEqual(self.state['clicks'], 0)
        self.assertEqual(self.state['clears'], 0)

    def test_waiting_for_send_button_rechecks_the_target_conversation(self):
        self.state.update(actual='utf16', foreground=9876)
        original = bg.read_ui

        class DelayedButton:
            @property
            def IsEnabled(_self):
                self.state['button_waiting'] = True
                return False

        self.state['send_button'] = DelayedButton()

        def switched_read(hwnd):
            if self.state.get('button_waiting'):
                self.state['chat'] = '另一个群'
            return original(hwnd)

        with patch.object(bg, 'read_ui', side_effect=switched_read):
            self.assertEqual(self.send(char_mode='utf16'), (False, 'chat_mismatch'))
        self.assertEqual(self.state['clicks'], 0)
        self.assertEqual(self.state['clears'], 0)

    def test_background_readback_cannot_extend_the_logical_send_budget(self):
        try:
            import send_attempt as attempts
        except ImportError:
            from bridge import send_attempt as attempts
        self.state.update(actual='utf16', foreground=9876, short_first=True)
        elapsed = [0.0]
        clock = SimpleNamespace(monotonic=lambda: elapsed[0],
                                sleep=lambda delay: elapsed.__setitem__(0, elapsed[0] + delay))
        watch = SimpleNamespace(changed=False, user_takeover=False, started_input=123)
        with patch.object(bg, 'time', clock), patch.object(attempts, 'time', clock):
            with attempts.logical_operation() as operation:
                operation.started = -38.0  # Only two seconds remain in the original 40-second send.
                self.assertEqual(self.send_with_watch(watch), (False, 'input_dirty'))
        self.assertLessEqual(elapsed[0], 2.001)
        self.assertEqual(self.state['modes'], ['utf16'])
        self.assertEqual(self.state['clicks'], 0)
        self.assertEqual(self.state['clears'], 0)

    def test_background_legacy_uses_gbk_without_typing_a_probe(self):
        self.state.update(actual='gbk', foreground=9876, uia_ok=True)
        with patch.object(bg, '_detect_char_mode_by_version', return_value='gbk'):
            self.assertEqual(self.send(), (True, 'sent'))
        self.assertEqual(self.state['modes'], ['gbk'])
        self.assertEqual(self.state['probes'], [])
        self.assertEqual(self.state['sent'], ['鲸鲸测试'])

    def test_failed_recalibration_keeps_last_proven_mode(self):
        self.assertEqual(self.send(), (True, 'sent'))
        self.state.update(never_matches=True)
        self.assertEqual(self.send(), (False, 'content_mismatch'))
        self.assertEqual(bg._DETECTED_MODES[4242], 'gbk')

    def test_changing_draft_is_never_cleared_or_sent(self):
        self.state.update(actual='utf16', short_first=True, replace_while_reading=True)
        self.assertEqual(self.send(), (False, 'input_dirty'))
        self.assertEqual(self.state['clears'], 0)
        self.assertEqual(self.state['sent'], [])

    def test_user_can_finish_typing_before_first_read_without_losing_draft(self):
        self.state.update(actual='utf16', manual_draft=True)
        self.assertEqual(self.send(), (False, 'input_dirty'))
        self.assertEqual(self.state['text'], '用户刚输入的草稿')
        self.assertEqual(self.state['clears'], 0)
        self.assertEqual(self.state['sent'], [])

    def test_other_app_input_does_not_count_as_wechat_takeover(self):
        self.state.update(foreground=9876, other_app_input=True)
        self.assertEqual(self.send(), (True, 'sent'))
        self.assertEqual(self.state['modes'], ['utf16', 'gbk'])
        self.assertEqual(self.state['sent'], ['鲸鲸测试'])

    def test_switch_after_click_does_not_treat_another_chats_empty_input_as_confirmation(self):
        self.state.update(actual='utf16', switch_on_send=True)
        self.assertEqual(self.send(), (True, 'sent_unverified'))
        self.assertEqual(self.state['sent'], ['鲸鲸测试'])

    def test_failed_initial_probe_cleanup_never_requests_foreground_fallback(self):
        self.state['raise_on_clear'] = True
        with patch.object(bg, '_detect_char_mode_by_version', return_value='gbk'):
            self.assertEqual(self.send(), (False, 'input_dirty'))
        self.assertEqual(self.state['modes'], [])
        self.assertEqual(self.state['sent'], [])

    def test_gbk_unrepresentable_message_tries_verified_utf16_before_fallback(self):
        self.state['actual'] = 'utf16'
        self.assertEqual(bg.send('😀', chat='测试群', hwnd=4242, char_mode='gbk'), (True, 'sent'))
        self.assertEqual(self.state['probes'], ['utf16'])
        self.assertEqual(self.state['sent'], ['😀'])
        self.assertEqual(bg._DETECTED_MODES[4242], 'utf16')

    def test_unreadable_after_typing_does_not_guess_encoding_or_send(self):
        self.state['unreadable'] = True
        self.assertEqual(self.send(), (False, 'input_dirty'))
        self.assertEqual(self.state['clears'], 0)
        self.assertEqual(self.state['sent'], [])

    def test_probe_char_that_lands_late_is_still_cleared(self):
        # 现场日志：探测后回读到空框，紧接着收尾时字才落进来 → 探测字残留在框里，
        # 下一次发送直接 input_not_empty，这台机器就再也发不出去。
        self.state.update(actual='utf16', probe_lag=5)
        with patch.object(bg, '_detect_char_mode_by_version', return_value='gbk'):
            self.assertEqual(self.send(), (True, 'sent'))
        self.assertEqual(self.state['probes'], ['utf16'])
        self.assertEqual(self.state['sent'], ['鲸鲸测试'])
        self.assertEqual(self.state['text'], '')

    def test_user_activity_during_probe_preserves_ambiguous_draft(self):
        # 检测到输入活动后，即使仍是探测字，也无法排除用户删掉后重打了相同文字。
        self.state.update(actual='utf16', touch_during_probe=True)
        with patch.object(bg, '_detect_char_mode_by_version', return_value='gbk'):
            self.assertEqual(self.send(), (False, 'input_dirty'))
        self.assertEqual(self.state['probes'], ['utf16'])
        self.assertEqual(self.state['modes'], [])
        self.assertEqual(self.state['clears'], 0)
        self.assertEqual(self.state['sent'], [])
        self.assertEqual(self.state['text'], '鲸')

    def test_probe_that_writes_nothing_stops_after_user_activity(self):
        # 探测字没打进输入框（WM_CHAR 没落到控件里），用户这时又动了一下键鼠：
        # 即使输入框仍为空，也要尊重用户接管，不能继续写入或发送。
        self.state.update(actual='utf16', probe_lost=True, uia_ok=True)
        with patch.object(bg, '_detect_char_mode_by_version', return_value='gbk'):
            self.assertEqual(self.send(), (False, 'input_dirty'))
        self.assertEqual(self.state['sent'], [])
        self.assertEqual(self.state['clears'], 0)

    def test_existing_draft_is_preserved(self):
        self.state['text'] = '用户正在编辑的草稿'
        self.assertEqual(self.send(), (False, 'input_not_empty'))
        self.assertEqual(self.state['modes'], [])
        self.assertEqual(self.state['clears'], 0)
        self.assertEqual(self.state['text'], '用户正在编辑的草稿')

    def test_clear_failure_stops_without_appending_another_encoding(self):
        self.state['clear_ok'] = False
        self.assertEqual(self.send(), (False, 'input_dirty'))
        self.assertEqual(self.state['modes'], ['utf16'])
        self.assertEqual(self.state['sent'], [])

    def test_chat_switch_during_clear_never_types_into_other_chat(self):
        self.state['switch_on_clear'] = True
        self.assertEqual(self.send(), (False, 'input_dirty'))
        self.assertEqual(self.state['modes'], ['utf16'])
        self.assertEqual(self.state['sent'], [])

    def test_gbk_skipped_emoji_is_compared_against_actual_payload(self):
        self.assertEqual(bg.send('鲸鲸😀', chat='测试群', hwnd=4242, char_mode='gbk'), (True, 'sent_partial'))
        self.assertEqual(self.state['sent'], ['鲸鲸'])
        self.assertEqual(self.state['clears'], 0)

    def test_correct_utf16_sends_emoji_without_switching(self):
        self.state['actual'] = 'utf16'
        self.assertEqual(bg.send('鲸鲸😀', chat='测试群', hwnd=4242), (True, 'sent'))
        self.assertEqual(self.state['sent'], ['鲸鲸😀'])
        self.assertEqual(self.state['modes'], ['utf16'])


class PausedChatTests(unittest.TestCase):
    """连续发送失败只停一会儿，不再永久跳过会话。"""

    def build(self):
        from bridge_ast import init, load_function
        clock = {'now': 1000.0}
        env = dict(dead_chats=set(), dead_chat_until={}, log=Mock(),
                   safe_name=lambda v: v,
                   time=SimpleNamespace(time=lambda: clock['now']))
        init(env)
        load_function('chat_paused', env)
        load_function('pause_chat', env)
        return env, clock

    def test_failed_chat_is_retried_after_cooldown(self):
        env, clock = self.build()
        env['pause_chat']('peer', 'Peer')
        self.assertTrue(env['chat_paused']('peer'))
        clock['now'] += 299
        self.assertTrue(env['chat_paused']('peer'))
        clock['now'] += 2
        self.assertFalse(env['chat_paused']('peer'))

    def test_removed_group_stays_stopped(self):
        env, clock = self.build()
        env['dead_chats'].add('group')
        clock['now'] += 10 ** 6
        self.assertTrue(env['chat_paused']('group'))


class DirtyDraftPipelineTests(unittest.TestCase):
    def test_bridge_does_not_fall_back_or_disable_chat_after_dirty_draft(self):
        # 只提取发送闭包，避开 main 的真实微信连接；执行的仍是实际桥接代码。
        from bridge_ast import init, load_chat_name_helpers, load_function
        for reason in ('input_dirty', 'residue_left', 'input_not_empty', 'content_mismatch'):
            with self.subTest(reason=reason):
                draft_error = type('DraftDirtyError', (RuntimeError,), {})
                fallback = Mock(side_effect=AssertionError('不能进入会抢前台的下一条发送通道'))
                env = dict(time=time, BACKGROUND_SEND=True, BG_SEND={'enabled': True},
                    BG_STATS=dict(disabled=False, cooldownUntil=0, tried=0),
                    _bg_hwnd=lambda: 4242, log=Mock(), log_error=Mock(),
                    DraftDirtyError=draft_error, ChatIdentityError=type('ChatIdentityError', (RuntimeError,), {}),
                    dead_chats=set(), dead_chat_until={}, fail_streak={}, account_send_allowed=lambda *a: True,
                    chat_paused=lambda u: u in env['dead_chats'],
                    send_policy_allows=lambda *a: True,
                    sticker_quarantine_allows=lambda *a: True, send_lock=nullcontext(),
                    _SendStateScope=lambda n: nullcontext(), STICKER_TEST_ON=False,
                    SEND_STATE={}, gui=None, WeChatGUI=fallback)
                module = SimpleNamespace(configure=Mock(), send=Mock(return_value=(False, reason)))
                with patch.dict(sys.modules, {'bg_sender': module}):
                    init(env)
                    load_chat_name_helpers(env)
                    load_function('bg_send', env)
                    load_function('send_text', env)
                    self.assertFalse(env['send_text']('测试正文', '测试群'))
                fallback.assert_not_called()
                self.assertEqual(env['dead_chats'], set())
                self.assertEqual(env['fail_streak'], {})
                messages = '\n'.join(str(call.args[0]) for call in env['log_error'].call_args_list)
                self.assertNotIn('草稿或正文校验失败', messages)
                events = '\n'.join(str(call.args[0]) for call in env['log'].call_args_list)
                self.assertIn('stage=background result=failed reason=' + reason, events)


class InputChannelTests(unittest.TestCase):
    def test_uia_value_pattern_is_preferred_when_wechat_already_has_focus(self):
        edit = Mock()
        sender = SimpleNamespace(hwnd=4242, type_text=Mock())
        bg._UIA_WRITE_LOGGED.clear()
        with patch.object(bg.user32, 'GetForegroundWindow', return_value=4242):
            ok, skipped = bg._type_text(sender, edit, '鲸鲸测试', mode='utf16', log=Mock())
        self.assertTrue(ok)
        self.assertEqual(skipped, [])
        edit.GetValuePattern.return_value.SetValue.assert_called_once_with('鲸鲸测试')
        sender.type_text.assert_not_called()

    def test_wm_char_is_used_when_value_pattern_fails(self):
        edit = Mock()
        edit.GetValuePattern.side_effect = RuntimeError('no ValuePattern')
        sender = SimpleNamespace(hwnd=4242, type_text=Mock(return_value=(True, [])))
        bg._UIA_WRITE_LOGGED.clear()
        with patch.object(bg.user32, 'GetForegroundWindow', return_value=4242):
            ok, _skipped = bg._type_text(sender, edit, '鲸鲸测试', mode='utf16', log=Mock())
        self.assertTrue(ok)
        sender.type_text.assert_called_once()

    def test_unknown_foreground_does_not_attempt_setvalue_or_clear(self):
        sender = SimpleNamespace(hwnd=4242, type_text=Mock(return_value=(True, [])))
        edit = Mock()
        with patch.object(bg.user32, 'GetForegroundWindow', return_value=0), \
                patch.object(bg, '_composer_value', return_value='部分内容'), patch.object(bg.time, 'sleep'):
            self.assertEqual(bg._type_text(sender, edit, '中文', mode='utf16'), (True, []))
            self.assertFalse(bg._clear_composer(4242, edit))
        edit.GetValuePattern.assert_not_called()
        sender.type_text.assert_called_once()

    def test_foreground_setvalue_exception_does_not_append_wm_char(self):
        sender = SimpleNamespace(hwnd=4242, type_text=Mock(return_value=(True, [])))
        edit = Mock()
        edit.GetValuePattern.return_value.SetValue.side_effect = OSError('unknown write result')
        with patch.object(bg.user32, 'GetForegroundWindow', return_value=4242):
            with self.assertRaises(OSError):
                bg._type_text(sender, edit, '中文', mode='utf16')
        sender.type_text.assert_not_called()

    def test_open_chat_refuses_fuzzy_row_and_lets_search_channel_handle_it(self):
        clicked = []
        sender = SimpleNamespace(hwnd=4242, click_screen=lambda *xy: clicked.append(xy))
        ctrl = SimpleNamespace(BoundingRectangle=SimpleNamespace(left=0, top=0, right=200, bottom=40))
        info = dict(nodes=[1] * 200, edit=object(), value='', send_xy=(1, 2),
                    chat='另一个群', rows=[('群A2', ctrl)], tabs=[])
        with patch.object(bg, 'read_ui', return_value=info):
            self.assertFalse(bg.open_chat(sender, ['群A'], log=Mock()))
        self.assertEqual(clicked, [])

    def test_default_group_row_accepts_full_member_set_in_wechat_order(self):
        try:
            from send_attempt import logical_operation
        except ImportError:
            from bridge.send_attempt import logical_operation
        sender = SimpleNamespace(hwnd=4242, click_screen=Mock())
        ctrl = SimpleNamespace(BoundingRectangle=SimpleNamespace(left=0, top=0, right=200, bottom=40))
        info = dict(nodes=[1] * 200, edit=object(), value='', send_xy=(1, 2),
                    chat='别的群', rows=[('小雨、小林', ctrl), ('小雨、小林、小文', ctrl)], tabs=[])
        with logical_operation() as operation:
            operation.bind_identity('12345@chatroom')
            with patch.object(bg, 'read_ui', side_effect=[info, dict(info, chat='小雨、小林')]), \
                    patch.object(bg.time, 'sleep'):
                self.assertTrue(bg.open_chat(sender, ['小林、小雨'], log=Mock()))
        sender.click_screen.assert_called_once_with(100, 20)

    def test_default_group_row_rejects_two_matching_rows(self):
        try:
            from send_attempt import logical_operation
        except ImportError:
            from bridge.send_attempt import logical_operation
        sender = SimpleNamespace(hwnd=4242, click_screen=Mock())
        info = dict(nodes=[1] * 200, edit=object(), value='', send_xy=(1, 2),
                    chat='小雨、小林', rows=[('小雨、小林', Mock()), ('小林、小雨', Mock())], tabs=[])
        with logical_operation() as operation:
            operation.bind_identity('12345@chatroom')
            with patch.object(bg, 'read_ui', return_value=info):
                self.assertFalse(bg.open_chat(sender, ['小林、小雨'], log=Mock()))
            self.assertEqual(operation.result.status, 'identity_mismatch')
        sender.click_screen.assert_not_called()

    def test_tree_shell_wakes_before_running_spi_or_gate(self):
        shell = dict(nodes=[1], edit=None, value=None, send_xy=None, chat=None, rows=[], tabs=[])
        healthy = dict(nodes=[1] * 200, edit=object(), value='', send_xy=(1, 2),
                       chat='测试群', rows=[], tabs=[])
        with patch.object(bg, 'read_ui', side_effect=[shell, healthy]), \
                patch.object(bg, '_wake_with_hotkey', return_value=True) as wake, \
                patch.object(bg._ScreenReader, 'enable') as enable:
            info = bg._ensure_tree(4242, wake=True)
        self.assertEqual(len(info['nodes']), 200)
        wake.assert_called_once()
        enable.assert_not_called()

    def test_readable_minimized_tree_is_restored_before_return(self):
        healthy = dict(nodes=[1] * 76, edit=object(), value='', send_xy=(1, 2),
                       chat='测试群', rows=[], tabs=[])
        with patch.object(bg, 'read_ui', return_value=healthy), \
                patch.object(bg.user32, 'IsIconic', return_value=True), \
                patch.object(bg.user32, 'IsWindowVisible', return_value=True), \
                patch.object(bg.user32, 'GetForegroundWindow', return_value=123), \
                patch.object(bg.user32, 'ShowWindow') as show, \
                patch.object(bg.time, 'sleep'):
            self.assertIs(bg._ensure_tree(4242), healthy)
        show.assert_called_once_with(4242, bg.SW_SHOWNOACTIVATE)

    def test_missing_native_value_is_not_an_empty_input(self):
        edit = SimpleNamespace(AutomationId=bg.CHAT_INPUT_AID, Name='测试群',
                               GetValuePattern=lambda: SimpleNamespace(Value=None))
        with patch.object(bg, '_uia', return_value=SimpleNamespace(ControlFromHandle=lambda _hwnd: object())), \
                patch.object(bg, '_descendants', return_value=[edit]):
            self.assertIsNone(bg.read_ui(4242)['value'])

    def test_tree_shell_stays_quiet_when_wake_is_disabled(self):
        shell = dict(nodes=[1], edit=None, value=None, send_xy=None, chat=None, rows=[], tabs=[])
        with patch.object(bg, 'read_ui', return_value=shell), \
                patch.object(bg, '_wake_with_hotkey') as wake, \
                patch.object(bg.user32, 'IsWindowVisible', return_value=True), \
                patch.object(bg.user32, 'IsIconic', return_value=False), \
                patch.object(bg._ScreenReader, 'enable', return_value=True), \
                patch.object(bg, '_gate_pulse', return_value=False), \
                patch.object(bg.time, 'sleep', lambda _s: None):
            bg._ensure_tree(4242, wake=False)
        wake.assert_not_called()

    def test_screen_reader_write_checks_flags_and_readback(self):
        calls = []

        def spi(action, ui, param, flags):
            calls.append((action, ui, param is None, flags))
            if action == bg.SPI_GETSCREENREADER:
                ctypes.cast(param, ctypes.POINTER(ctypes.wintypes.BOOL))[0] = 1
            return True

        with patch.object(bg.user32, 'SystemParametersInfoW', side_effect=spi), \
                patch.object(bg._ScreenReader, '_last_error', ''):
            self.assertTrue(bg._ScreenReader._set(True))
        # Win32 SET 的布尔值在 uiParam。只广播本次变化，不写用户配置。
        self.assertEqual(calls, [(0x0047, 1, True, 0x02), (0x0046, 0, False, 0)])

    def test_ensure_tree_skips_spi_settle_when_spi_fails(self):
        shell = dict(nodes=[], edit=None, value=None, send_xy=None, chat='', rows=[], tabs=[])
        healthy = dict(nodes=[1] * 160, edit=object(), value='\n', send_xy=(1, 2),
                       chat='测试群', rows=[], tabs=[])
        sleeps = []
        with patch.object(bg, 'read_ui', side_effect=[shell, healthy]), \
                patch.object(bg.user32, 'IsWindowVisible', return_value=True), \
                patch.object(bg.user32, 'IsIconic', return_value=False), \
                patch.object(bg._ScreenReader, 'enable', return_value=False), \
                patch.object(bg, '_gate_pulse', return_value=True) as pulse, \
                patch.object(bg.time, 'sleep', side_effect=sleeps.append):
            info = bg._ensure_tree(4242, unhide=False, wake=False, want_edit=True)
        self.assertEqual(len(info['nodes']), 160)
        pulse.assert_called_once_with(4242)
        self.assertNotIn(bg.TIMING['spiSettle'], sleeps)

    def test_unreadable_chat_after_write_clears_own_draft_instead_of_chat_mismatch(self):
        state = {'value': '\n', 'set_values': []}

        class FakeLegacy:
            @property
            def Value(self):
                return state['value']

            def SetValue(self, v):
                state['set_values'].append(v)
                state['value'] = v

        class FakeEdit:
            Name = '输入'

            def GetRuntimeId(self):
                return (1, 2, 3)

            def GetLegacyIAccessiblePattern(self):
                return FakeLegacy()

        class FakeRoot:
            NativeWindowHandle = 4242
            ProcessId = 999

        class FakeButton:
            IsEnabled = True

            def GetInvokePattern(self):
                raise RuntimeError('no invoke')

        def make(chat, nodes, value, with_edit=True):
            return dict(ctrl=FakeRoot(), edit=FakeEdit() if with_edit else None,
                        chat=chat, value=value, send_xy=(10, 10) if with_edit else None,
                        send_button=FakeButton() if with_edit else None, nodes=[1] * nodes)

        ready_empty = make('测试好友', 160, '\n')
        collapsed = make('', 0, None, with_edit=False)
        ready_typed = make('测试好友', 160, '你好世界')
        ready_cleared = make('测试好友', 160, '\n')

        class FakeSender:
            def __init__(self, hwnd):
                self.hwnd = hwnd

            def begin_input(self):
                pass

            def end_input(self):
                pass

            def click_screen(self, *_a, **_kw):
                raise AssertionError('should not click send when composer collapsed')

        class FakeWatch:
            user_takeover = False
            changed = False
            minimize_on_exit = False

            def __enter__(self):
                return self

            def __exit__(self, *_a):
                pass

            def start(self):
                pass

        with patch.object(bg, '_running_wechat_version', return_value=(4, 2, 2, 16)), \
                patch.object(bg, '_has_foreground', return_value=False), \
                patch.object(bg, '_WriteGuard', return_value=nullcontext()), \
                patch.object(bg, '_restore_minimized', return_value=FakeWatch()), \
                patch.object(bg, 'WeChatSender', FakeSender), \
                patch.object(bg, 'open_chat', return_value=True), \
                patch.object(bg, '_click_point_on_window', return_value=True), \
                patch.object(bg, '_read_typed_composer', return_value=({}, None, False)), \
                patch.object(bg, 'read_ui', side_effect=[ready_empty, ready_empty, collapsed, ready_typed, ready_cleared]), \
                patch.object(bg, '_ensure_tree', side_effect=[ready_empty, ready_typed]), \
                patch.object(bg.user32, 'IsWindowVisible', return_value=True), \
                patch.object(bg.user32, 'IsIconic', return_value=False), \
                patch.object(bg.time, 'sleep', return_value=None):
            result = bg.send('你好世界', chat='测试好友', hwnd=4242, verify=True, unhide=False)
        self.assertEqual(result, (False, 'draft_cleared'))
        self.assertEqual(state['set_values'], ['你好世界', ''])

    def test_inline_face_trailing_newline_passes_draft_key_and_clears(self):
        text = '你好[捂脸]'
        rendered = '你好\ufffc\n'
        state = {'value': rendered, 'set_values': []}

        class FakeLegacy:
            @property
            def Value(self):
                return state['value']

            def SetValue(self, v):
                state['set_values'].append(v)
                state['value'] = v

        class FakeEdit:
            Name = '输入'

            def GetRuntimeId(self):
                return (1, 2, 3)

            def GetLegacyIAccessiblePattern(self):
                return FakeLegacy()

        class FakeRoot:
            NativeWindowHandle = 4242
            ProcessId = 999

        typed = dict(ctrl=FakeRoot(), edit=FakeEdit(), chat='测试群',
                     value=rendered, send_xy=(10, 10), send_button=None, nodes=[1] * 160)
        empty = dict(typed, value='\n')
        key = bg._composer_key(4242, typed)
        with patch.object(bg, 'read_ui', side_effect=[typed, typed, empty]), \
                patch.object(bg.time, 'sleep', return_value=None):
            self.assertTrue(bg._clear_own_text(4242, key, text, None, lambda: False))
        self.assertEqual(state['set_values'], [''])
        edited = dict(typed, value='你好\ufffc多出来的字\n')
        state['value'] = edited['value']
        state['set_values'].clear()
        with patch.object(bg, 'read_ui', return_value=edited), \
                patch.object(bg.time, 'sleep', return_value=None):
            self.assertFalse(bg._clear_own_text(4242, key, text, None, lambda: False))
        self.assertEqual(state['set_values'], [])


if __name__ == '__main__':
    unittest.main()
