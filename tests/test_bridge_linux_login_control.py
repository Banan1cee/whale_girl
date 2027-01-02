import threading
import unittest
from concurrent.futures import ThreadPoolExecutor
from unittest import mock

import test_bridge_linux_supervisor as lifecycle
from bridge_linux.atspi import AtspiBridgeError
from bridge_linux.runtime_control import ControlError


class LoginControlTests(unittest.TestCase):
    make_runtime = lifecycle.LinuxSupervisorLifecycleTests.make_runtime

    def test_slow_ui_probe_keeps_status_live_and_writes_serialized(self):
        for action in ('login-status', 'login-qr', 'update-notice'):
            with self.subTest(action=action):
                runtime, _, _ = self.make_runtime()
                runtime.start_components()
                probing, finish, writing = threading.Event(), threading.Event(), threading.Event()

                def slow_probe(*args, **kwargs):
                    probing.set()
                    self.assertTrue(finish.wait(5))
                    return {'status': 'unavailable', 'reason': 'network'}

                def claim():
                    writing.set()
                    return runtime.dispatch('control-claim', {'owner': 'cli'})

                with mock.patch('bridge_linux.ui_probe.probe', side_effect=slow_probe), \
                        mock.patch('bridge_linux.supervisor.probe_ui', side_effect=slow_probe), \
                        ThreadPoolExecutor(max_workers=3) as pool:
                    inspection = pool.submit(runtime.dispatch, action, {})
                    try:
                        self.assertTrue(probing.wait(2))
                        writer = pool.submit(claim)
                        self.assertTrue(writing.wait(2))
                        status = pool.submit(runtime.dispatch, 'status', {}).result(timeout=1)
                        self.assertEqual(status['overall'], 'running')
                        report = pool.submit(runtime.dispatch, 'diagnostics', {}).result(timeout=1)
                        self.assertEqual(report['overall'], 'running')
                        self.assertTrue(report['components']['kernel']['running'])
                        self.assertIn('kernel', report['logs'])
                        self.assertFalse(report['bodyLogged'])
                        control = pool.submit(runtime.dispatch, 'control-status', {}).result(timeout=1)
                        self.assertFalse(control['owner'])
                        logs = pool.submit(runtime.dispatch, 'logs', {'component': 'kernel'}).result(timeout=1)
                        self.assertEqual(logs['component'], 'kernel')
                        self.assertFalse(logs['bodyLogged'])
                        self.assertFalse(writer.done())
                        runtime._components['bridge'].process.returncode = 1
                        changed = pool.submit(runtime.dispatch, 'status', {}).result(timeout=1)
                        self.assertFalse(changed['components']['bridge']['running'])
                        self.assertEqual(changed['overall'], 'degraded')
                    finally:
                        finish.set()
                    inspection.result(timeout=2)
                    self.assertEqual(writer.result(timeout=2)['owner'], 'cli')

    def test_status_during_startup_maintenance_does_not_wait_on_lease(self):
        runtime, _, _ = self.make_runtime()
        runtime.start_components()
        checking, finish = threading.Event(), threading.Event()
        before = runtime.dispatch('status', {})['control']
        self.assertTrue(before['autoAllowed'])

        def delayed_notice(*args):
            checking.set()
            self.assertTrue(finish.wait(5))
            raise ControlError('ui_probe_timeout', 'timeout')

        with mock.patch('bridge_linux.supervisor.probe_ui', side_effect=delayed_notice), \
                ThreadPoolExecutor(max_workers=2) as pool:
            notice = pool.submit(runtime._check_login_window)
            try:
                self.assertTrue(checking.wait(2))
                status = pool.submit(runtime.dispatch, 'status', {}).result(timeout=1)
                self.assertTrue(status['ok'])
                self.assertFalse(status['control']['autoAllowed'])
                report = pool.submit(runtime.dispatch, 'diagnostics', {}).result(timeout=1)
                self.assertFalse(report['control']['autoAllowed'])
                control = pool.submit(runtime.dispatch, 'control-status', {}).result(timeout=1)
                self.assertFalse(control['autoAllowed'])
                self.assertFalse(control['owner'])
                self.assertNotIn('sendEnabled', control)
                logs = pool.submit(runtime.dispatch, 'logs', {}).result(timeout=1)
                self.assertFalse(logs['bodyLogged'])
            finally:
                finish.set()
            with self.assertRaises(ControlError):
                notice.result(timeout=2)
        self.assertEqual(runtime.dispatch('status', {})['control'], before)

    def test_control_status_never_uses_a_cached_owner_to_authorize_a_session(self):
        runtime, _, _ = self.make_runtime()
        runtime._maintenance_control = runtime.lease.claim('web')
        runtime.lease.release('web')
        self.assertFalse(runtime.dispatch('control-status', {})['owner'])
        self.assertFalse(runtime.dispatch('control-status', {})['autoAllowed'])

    def assert_log_read_keeps_status_responsive(self, runtime, action, payload):
        reading, finish = threading.Event(), threading.Event()

        def slow_log(*args):
            reading.set()
            self.assertTrue(finish.wait(5))
            return []

        with mock.patch('bridge_linux.supervisor._tail', side_effect=slow_log) as tail, \
                ThreadPoolExecutor(max_workers=2) as pool:
            report = pool.submit(runtime.dispatch, action, payload)
            try:
                self.assertTrue(reading.wait(2))
                self.assertTrue(pool.submit(runtime.dispatch, 'status', {}).result(timeout=1)['ok'])
            finally:
                finish.set()
            return report.result(timeout=2), tail

    def test_slow_diagnostic_log_read_does_not_hold_up_status(self):
        runtime, _, _ = self.make_runtime()
        runtime.start_components()
        report, _ = self.assert_log_read_keeps_status_responsive(runtime, 'diagnostics', {})
        self.assertTrue(report['ok'])

    def test_slow_log_read_keeps_status_responsive_and_validates_the_component(self):
        runtime, _, _ = self.make_runtime()
        runtime.start_components()
        with mock.patch('bridge_linux.supervisor._tail') as tail:
            with self.assertRaises(ControlError):
                runtime.dispatch('logs', {'component': 'invalid'})
            tail.assert_not_called()
        log, tail = self.assert_log_read_keeps_status_responsive(
            runtime, 'logs', {'component': 'bridge', 'lines': 7})
        self.assertEqual(log, {'component': 'bridge', 'lines': [], 'bodyLogged': False})
        tail.assert_called_once_with(runtime._component_log_path('bridge'), 7)

    def test_login_status_does_not_advertise_sending_during_manual_control(self):
        runtime, _, _ = self.make_runtime()
        runtime.lease.claim('web')
        snapshot = mock.Mock()
        snapshot.as_dict.return_value = {'status': 'logged_in', 'automaticSend': True}
        with mock.patch('bridge_linux.supervisor.login_status', return_value=snapshot):
            self.assertFalse(runtime.dispatch('login-status', {})['automaticSend'])

    def test_login_action_requires_confirmation_and_managed_process(self):
        runtime, _, _ = self.make_runtime()
        with mock.patch('bridge_linux.supervisor.login_action') as click:
            with self.assertRaises(ControlError) as raised:
                runtime.dispatch('login-action', {'operation': 'continue'})
            self.assertEqual(raised.exception.code, 'login_confirmation_required')
            runtime.config['wechat']['mode'] = 'attached'
            with self.assertRaises(ControlError) as raised:
                runtime.dispatch('login-action', {'operation': 'continue', 'confirm': True})
            self.assertEqual(raised.exception.code, 'attached_wechat_not_owned')
        click.assert_not_called()

    def test_login_action_pauses_automatic_writes_and_requires_recovery(self):
        runtime, _, _ = self.make_runtime()
        observed = []
        def click(*args):
            observed.append(runtime.lease.snapshot())
            return {'clicked': True}
        with mock.patch('bridge_linux.supervisor.login_action', side_effect=click):
            result = runtime.dispatch('login-action', {'operation': 'continue', 'confirm': True})
        self.assertTrue(result['clicked'])
        self.assertEqual(observed[0]['owner'], 'login-console')
        self.assertFalse(observed[0]['autoAllowed'])
        self.assertEqual(runtime.lease.snapshot()['owner'], '')
        self.assertTrue(runtime.lease.snapshot()['recoveryRequired'])

    def test_other_owner_is_not_displaced_and_same_owner_keeps_lease(self):
        runtime, _, _ = self.make_runtime()
        runtime.lease.claim('desktop')
        with mock.patch('bridge_linux.supervisor.login_action') as click:
            with self.assertRaises(ControlError) as raised:
                runtime.dispatch('login-action', {'operation': 'continue', 'confirm': True, 'owner': 'web'})
            self.assertEqual(raised.exception.code, 'control_busy')
            click.assert_not_called()
            runtime.dispatch('login-action', {'operation': 'continue', 'confirm': True, 'owner': 'desktop'})
        self.assertEqual(runtime.lease.snapshot()['owner'], 'desktop')

    def test_failed_click_releases_temporary_lease_without_resuming_automation(self):
        runtime, _, _ = self.make_runtime()
        with mock.patch('bridge_linux.supervisor.login_action', side_effect=AtspiBridgeError('login_click_failed', 'failed')):
            with self.assertRaises(ControlError):
                runtime.dispatch('login-action', {'operation': 'continue', 'confirm': True})
        self.assertEqual(runtime.lease.snapshot()['owner'], '')
        self.assertFalse(runtime.lease.auto_allowed())
