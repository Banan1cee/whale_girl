import unittest
from unittest import mock

import test_bridge_linux_supervisor as lifecycle
from bridge_linux.atspi import AtspiBridgeError
from bridge_linux.runtime_control import ControlError


class LoginControlTests(unittest.TestCase):
    make_runtime = lifecycle.LinuxSupervisorLifecycleTests.make_runtime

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
