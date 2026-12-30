"""Keyboard fallback must stop if foreground, binding or input evidence changes."""
import unittest

from keyboard_fixture import KeyboardFixture
from test_refactor_t14_attempts import SafeFixture
from send_attempt import logical_operation


class KeyboardGuardTests(SafeFixture):
    def send(self, event, change, restored='fixture-old-clipboard'):
        runtime, _, uia, methods = self.runtime()
        desktop = KeyboardFixture(self, runtime, uia)
        desktop.change = lambda label: change(desktop, runtime, uia) if label == event else None
        desktop.change('initial')
        with logical_operation() as operation:
            handled = methods['keyboard_send'](runtime, 'fixture text', 'fixture-room', 'fixture-peer')
            self.assertFalse(operation.can_continue())
            self.assertEqual(handled, operation.result.handled)
        self.assertEqual(desktop.clip, restored)
        return desktop, operation.result

    def test_foreground_loss_at_each_stage_stops_subsequent_keys(self):
        for event, count in [('clipboard:fixture-room', 1), ('key:2', 2),
                             ('clipboard:fixture text', 3), ('key:4', 4)]:
            with self.subTest(event=event):
                desktop, result = self.send(event, lambda d, r, u: setattr(d, 'fg', 999))
                self.assertEqual(len(desktop.keys), count)
                if count == 4:
                    self.assertEqual(result.status, 'uncertain')

    def test_search_needs_its_own_focused_control_and_exact_value(self):
        for event, change, count in [
                ('key:1', lambda d, r, u: setattr(d, 'focus', d.composer), 1),
                ('key:1', lambda d, r, u: setattr(u, '_in_chat_scope', lambda _: True), 1),
                ('key:2', lambda d, r, u: setattr(d.search, 'value', 'other'), 2)]:
            with self.subTest(event=event):
                desktop, _ = self.send(event, change)
                self.assertEqual(len(desktop.keys), count)

    def test_composer_changes_stop_before_paste_and_before_enter(self):
        for event, count in [('clipboard:fixture text', 3), ('key:4', 4)]:
            for kind, change in [
                    ('pid', lambda d, r, u: setattr(d, 'pid', 999)),
                    ('account', lambda d, r, u: setattr(r.db, 'account', 'other')),
                    ('driver', lambda d, r, u: setattr(u, 'hwnd', 999)),
                    ('focus', lambda d, r, u: setattr(d, 'focus', d.search)),
                    ('chat', lambda d, r, u: setattr(u.current_chat, 'return_value', 'other')),
                    ('draft', lambda d, r, u: setattr(d.composer, 'value', 'fixture')),
                    ('unreadable', lambda d, r, u: setattr(d.composer, 'value', None))]:
                with self.subTest(event=event, kind=kind):
                    desktop, result = self.send(event, change)
                    self.assertEqual(len(desktop.keys), count)
                    if count == 4:
                        self.assertEqual(result.status, 'uncertain')

    def test_lost_foreground_during_ctrl_releases_modifier_without_typing(self):
        desktop, _ = self.send('ctrl', lambda d, r, u: setattr(d, 'fg', 999))
        self.assertEqual(desktop.keys, [])
        self.assertEqual([(c.args[0], c.args[2]) for c in desktop.native.keybd_event.call_args_list],
                         [(17, 0), (17, 2)])

    def test_invalid_initial_identity_or_focus_prevents_even_search(self):
        for kind, change in [
                ('account', lambda d, r, u: setattr(r.db, 'account', '')),
                ('wxid', lambda d, r, u: setattr(r.db, 'wxid', None)),
                ('unverified', lambda d, r, u: r.ACCOUNT.update(verified=False)),
                ('pid', lambda d, r, u: setattr(d, 'pid', 999)),
                ('missing pid', lambda d, r, u: setattr(d, 'pid', None)),
                ('stale driver', lambda d, r, u: setattr(u, '_bound_pid', 999)),
                ('focus', lambda d, r, u: setattr(d, 'focus', None)),
                ('root', lambda d, r, u: setattr(d.root, 'NativeWindowHandle', 999))]:
            with self.subTest(kind=kind):
                desktop, result = self.send('initial', change)
                self.assertEqual(result.status, 'cancelled')
                desktop.native.keybd_event.assert_not_called()
                desktop.clipboard.SetClipboardData.assert_not_called()

    def test_someone_elses_clipboard_is_neither_pasted_nor_restored_over(self):
        desktop, _ = self.send('clipboard:fixture text', lambda d, r, u: setattr(d, 'clip', 'unrelated'),
                               restored='unrelated')
        self.assertEqual(len(desktop.keys), 3)

    def test_chat_must_still_match_after_blocking_clipboard_read(self):
        def switch_on_read(d, runtime, uia):
            def read(fmt):
                uia.current_chat.return_value = 'other'
                return d.clip
            d.clipboard.GetClipboardData = read

        desktop, _ = self.send('clipboard:fixture text', switch_on_read)
        self.assertEqual(len(desktop.keys), 3)

    def test_bound_driver_uses_vendor_segment_match_without_reactivation(self):
        from keyboard_guard import KeyboardGuard
        runtime, settings, uia, _ = self.runtime()
        desktop = KeyboardFixture(self, runtime, uia)
        desktop.composer.AutomationId = ' MainView.Chat_Input_Field '
        desktop.composer.Name = 'fixture-room按住鼠标 语音输入文字'
        with logical_operation() as op:
            guard = KeyboardGuard(runtime, op, settings.time.sleep, driver=uia)
            self.assertIs(guard.composer('fixture-room'), desktop.composer)
            runtime.gui._get_uia.assert_not_called()

    def test_multiple_writes_restore_the_original_text_once(self):
        from keyboard_guard import KeyboardGuard
        runtime, settings, uia, _ = self.runtime()
        desktop = KeyboardFixture(self, runtime, uia)
        with logical_operation() as op:
            guard = KeyboardGuard(runtime, op, settings.time.sleep, driver=uia)
            guard.write_clipboard('first')
            guard.write_clipboard('second')
            guard.restore_clipboard()
            guard.restore_clipboard()
        self.assertEqual(desktop.clip, 'fixture-old-clipboard')
        self.assertEqual(desktop.clipboard.SetClipboardData.call_count, 3)

    def test_external_copy_between_writes_stops_the_second_write(self):
        from keyboard_guard import KeyboardGuard, KeyboardStopped
        runtime, settings, uia, _ = self.runtime()
        desktop = KeyboardFixture(self, runtime, uia)
        with logical_operation() as op:
            guard = KeyboardGuard(runtime, op, settings.time.sleep, driver=uia)
            guard.write_clipboard('first')
            desktop.clip = 'someone else'
            with self.assertRaises(KeyboardStopped):
                guard.write_clipboard('second')
            guard.restore_clipboard()
        self.assertEqual(desktop.clip, 'someone else')


if __name__ == '__main__':
    unittest.main()
