import tempfile
import threading
import unittest
import os
from pathlib import Path
from unittest import mock

from bridge_linux.contracts import validate_linux_config
from bridge_linux.session import BaseSession, SessionStatus
from bridge_linux.state_store import write_json
from bridge_linux.supervisor import Supervisor, _job_counts
from bridge_linux.runtime_control import ControlError
from bridge_linux.ui_jobs import UiJobStore


class FakeProcess:
    def __init__(self, pid):
        self.pid = pid
        self.returncode = None

    def poll(self):
        return self.returncode

    def terminate(self):
        self.returncode = 0

    def wait(self, timeout=None):
        self.returncode = 0
        return 0


class FakeSession:
    @property
    def environment(self):
        return {"DISPLAY": ":99", "DBUS_SESSION_BUS_ADDRESS": "unix:path=/private/test-bus"}

    def __init__(self, config, environ=None):
        self._status = SessionStatus(
            backend=config["session"],
            state="stopped",
            wechat="managed",
            wechat_owner="supervisor",
        )

    def start(self):
        self._status.state = "running"
        return self._status

    def status(self):
        return self._status

    def stop(self):
        self._status.state = "stopped"

    def restart_wechat(self):
        self._status.state = "running"
        return self._status.as_dict()


class LinuxSupervisorLifecycleTests(unittest.TestCase):
    def test_only_managed_bridge_inherits_owned_read_only_memory(self):
        from bridge_linux import supervisor as module
        runtime, _, _ = self.make_runtime()
        spec = next(item for item in runtime._specs() if item.name == 'bridge')
        spawned = mock.Mock(return_value=FakeProcess(4567))
        runtime.popen = spawned
        stat = '123 (wechat with spaces) S ' + str(os.getpid()) + ' 0 0'
        with mock.patch('bridge_linux.session.wechat_pids', return_value=[123]), \
             mock.patch.object(module.Path, 'read_text', return_value=stat), \
             mock.patch.object(module.os, 'open', return_value=42) as opened, \
             mock.patch.object(module.os, 'close') as closed:
            result = runtime._popen_component(spec)
        self.addCleanup(result.log_handle.close)
        opened.assert_called_once_with('/proc/123/mem', os.O_RDONLY)
        self.assertEqual(spawned.call_args.kwargs['pass_fds'], (42,))
        self.assertEqual(spawned.call_args.kwargs['env']['WHALE_WECHAT_MEMORY_PID'], '123')
        closed.assert_called_once_with(42)

    def test_unowned_wechat_is_never_opened_by_runtime(self):
        from bridge_linux import supervisor as module
        runtime, _, _ = self.make_runtime()
        spec = next(item for item in runtime._specs() if item.name == 'bridge')
        spawned = mock.Mock(return_value=FakeProcess(4567))
        runtime.popen = spawned
        with mock.patch('bridge_linux.session.wechat_pids', return_value=[123]), \
             mock.patch.object(module.Path, 'read_text', return_value='123 (wechat) S 2147483647 0'), \
             mock.patch.object(module.os, 'open') as opened:
            result = runtime._popen_component(spec)
        self.addCleanup(result.log_handle.close)
        opened.assert_not_called()
        self.assertNotIn('pass_fds', spawned.call_args.kwargs)
        self.assertNotIn('WHALE_WECHAT_MEMORY_FD', spawned.call_args.kwargs['env'])

    def test_recovery_rejects_control_changes_during_probe(self):
        runtime, _, _ = self.make_runtime()
        runtime.lease.mark_recovery(reason='fixture')
        def probe():
            runtime.lease.claim('manual')
            runtime.lease.release('manual')
            return dict.fromkeys(('account', 'target', 'focus', 'draft', 'queue', 'control'), True)
        with mock.patch.object(runtime, '_recovery_checks', side_effect=probe):
            with self.assertRaises(ControlError) as raised:
                runtime.dispatch('control-recover', {})
        self.assertEqual(raised.exception.code, 'control_changed')
        self.assertFalse(runtime.lease.auto_allowed())

    def test_restore_profile_conflict_keeps_current_processes_running(self):
        from bridge_linux.backup import BackupManager
        runtime, root, _ = self.make_runtime()
        runtime.start_components()
        kernel = runtime._components['kernel'].process
        bridge = runtime._components['bridge'].process
        write_json(runtime.config_path, {'linux': {'profile': 'server-browser'}})
        archive = root / 'data' / 'snapshot.tar.gz'
        BackupManager(data_root=root / 'data', config_root=runtime.config_path.parent).create(archive)
        with self.assertRaises(ControlError) as raised:
            runtime.dispatch('backup-restore', {'path': str(archive), 'confirm': True})
        self.assertEqual(raised.exception.code, 'restore_profile_conflict')
        self.assertIsNone(kernel.poll())
        self.assertIsNone(bridge.poll())

    def test_local_configuration_reuses_node_validation_without_kernel(self):
        runtime, _, _ = self.make_runtime()
        runtime.root = Path(__file__).resolve().parents[1]
        runtime.environ = {**os.environ, **runtime.environ}
        write_json(runtime.config_path, {'linux': runtime.config})
        result = runtime._local_configuration('/api/config', {'patch': {'linux.restart.maxAttempts': 5}})
        self.assertTrue(result['ok'])
        self.assertEqual(runtime._local_configuration('/api/config')['config']['linux']['restart']['maxAttempts'], 5)

    def test_config_save_when_kernel_stopped_uses_shared_local_settings(self):
        runtime, _, _ = self.make_runtime()
        runtime._http_json = mock.Mock(side_effect=ControlError('kernel_unavailable', 'offline', 503))
        with mock.patch.object(runtime, '_local_configuration', return_value={'ok': True}) as local:
            result = runtime.dispatch('config-save', {'path': '/api/config',
                'body': {'patch': {'linux.restart.maxAttempts': 5}}})
        self.assertTrue(result['linuxRestartRequired'])
        self.assertEqual(local.call_args.args[1]['patch']['linux.restart.maxAttempts'], 5)

    def test_profile_save_adjusts_dependent_session_options(self):
        runtime, _, _ = self.make_runtime(profile='desktop')
        runtime._http_json = mock.Mock(return_value={'ok': True})
        runtime.dispatch('config-save', {'path': '/api/config', 'body': {'patch': {'linux.profile': 'server-browser'}}})
        patch = runtime._http_json.call_args.args[2]['patch']
        self.assertEqual(patch['linux.session'], 'xvfb')
        self.assertEqual(patch['linux.wechat.mode'], 'managed')
        self.assertTrue(patch['linux.browserDesktop'])

    def test_failed_profile_restart_restores_previous_runtime_and_config(self):
        runtime, _, _ = self.make_runtime()
        runtime.start_components()
        old_profile = runtime.config['profile']
        write_json(runtime.config_path, {'linux': {'profile': 'server-browser'}, 'keep': 'value'})
        original_start = runtime.start_components
        attempts = []
        def start():
            attempts.append(runtime.config['profile'])
            if len(attempts) == 1:
                raise RuntimeError('fixture startup failure')
            return original_start()
        runtime.start_components = start
        runtime._reload_runtime_from_disk()
        self.assertEqual(attempts, ['server-browser', old_profile])
        self.assertEqual(runtime.config['profile'], old_profile)
        self.assertFalse(runtime._fatal)
        self.assertTrue(runtime._reload_error)

    def test_kernel_recovery_restarts_dependent_bridge(self):
        runtime, _, now = self.make_runtime()
        runtime.start_components()
        kernel = runtime._components['kernel']
        bridge = runtime._components['bridge']
        kernel.process.returncode = 1
        runtime._recover_components()
        self.assertEqual(bridge.state, 'stopped')
        now[0] = kernel.next_restart_at
        runtime._recover_components()
        self.assertIsNot(runtime._components['bridge'], bridge)
        self.assertIsNone(runtime._components['bridge'].process.poll())

    def make_runtime(self, *, profile='server-headless'):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        now = [100.0]
        runtime = Supervisor(root, environ={
            'WHALE_DATA_HOME': str(root / 'data'), 'WHALE_CONFIG_HOME': str(root / 'config'),
            'XDG_RUNTIME_DIR': str(root / 'run'),
        }, full_config={'linux': {'profile': profile}}, session_factory=FakeSession,
            clock=lambda: now[0], popen=lambda *_args, **_kwargs: FakeProcess(4321))
        self.addCleanup(lambda: [runtime._stop_component(name) for name in list(runtime._components)])
        runtime._wait_kernel = lambda: True
        runtime._wait_bridge = lambda: 'running'
        runtime._wait_port = lambda *_args, **_kwargs: True
        return runtime, root, now

    def test_persisted_ui_jobs_do_not_break_status_or_state_save(self):
        runtime, root, _ = self.make_runtime()
        jobs = UiJobStore(root / 'data' / 'wechat-linux-ui-jobs.json')
        jobs.create(target_id='target', target_title='Target', bubbles=['hello'],
                    baseline={}, idempotency_key='fixture')
        self.assertEqual(runtime.status()['uiJobs'], {'pending': 1})
        runtime._save_state()
        self.assertEqual(_job_counts({'jobs': [None, {'status': 'sending'}]}), {'sending': 1})

    def test_one_exit_schedules_one_restart_without_resetting_backoff(self):
        runtime, _, now = self.make_runtime()
        runtime.start_components()
        first = runtime._components['bridge']
        first.process.returncode = 1
        runtime._recover_components()
        due = first.next_restart_at
        runtime._recover_components()
        self.assertEqual(first.next_restart_at, due)
        self.assertEqual(len(first.restarts), 1)
        now[0] = due
        runtime._recover_components()
        self.assertIsNot(runtime._components['bridge'], first)
        self.assertEqual(len(runtime._components['bridge'].restarts), 1)
        self.assertFalse(runtime._fatal)

    def test_stop_kernel_keeps_management_alive_and_can_start_again(self):
        runtime, _, _ = self.make_runtime()
        runtime.start_components()
        web = runtime._components['web'].process
        runtime.dispatch('stop-kernel', {})
        runtime._recover_components()
        self.assertIsNone(web.poll())
        self.assertEqual(runtime._components['kernel'].state, 'stopped')
        runtime.dispatch('start', {})
        self.assertIsNone(runtime._components['kernel'].process.poll())

    def test_attached_restart_rejects_before_stopping_bridge(self):
        runtime, _, _ = self.make_runtime(profile='desktop')
        runtime.start_components()
        with self.assertRaises(ControlError):
            runtime.dispatch('restart-wechat', {})
        self.assertIsNone(runtime._components['bridge'].process.poll())

    def test_recovery_ignores_caller_supplied_positive_checks(self):
        runtime, _, _ = self.make_runtime()
        runtime.lease.mark_recovery(reason='fixture')
        with mock.patch.object(runtime, '_recovery_checks', return_value={'account': False}):
            with self.assertRaises(ControlError):
                runtime.dispatch('control-recover', {'checks': dict.fromkeys(
                    ('account', 'target', 'focus', 'draft', 'queue', 'control'), True)})
        self.assertFalse(runtime.lease.auto_allowed())

    def test_managed_wechat_exit_is_reported_without_claiming_it_is_running(self):
        session = BaseSession({"profile": "server-headless"}, environ={})
        session._wechat = FakeProcess(1234)
        session._status.state = "running"
        self.assertEqual(session.status().wechat, "running")
        session._wechat.returncode = 1
        self.assertEqual(session.status().wechat, "exited")
        self.assertEqual(session.status().reason, "wechat_exited")

    def test_runtime_entrypoint_methods_belong_to_supervisor(self):
        for name in ("diagnostics", "request_stop", "run"):
            self.assertTrue(callable(getattr(Supervisor, name, None)), name)

    def test_start_components_owns_session_kernel_and_bridge(self):
        root = Path(tempfile.mkdtemp(prefix="whale-linux-supervisor-"))
        config = validate_linux_config(
            {"profile": "server-headless"},
            environ={"WHALE_DATA_HOME": str(root / "data")},
        )
        supervisor = Supervisor(
            root,
            environ={
                "WHALE_DATA_HOME": str(root / "data"),
                "WHALE_CONFIG_HOME": str(root / "config"),
                "XDG_RUNTIME_DIR": str(root / "run"),
            },
            full_config={"linux": config},
            session_factory=FakeSession,
            popen=lambda *_args, **_kwargs: FakeProcess(4321),
        )
        supervisor._wait_kernel = lambda: True
        supervisor._wait_bridge = lambda: "running"
        supervisor._wait_port = lambda *_args, **_kwargs: True
        supervisor.start_components()
        self.assertTrue(
            supervisor._components["kernel"].spec.log_path.is_relative_to(root / "data")
        )
        self.assertEqual(supervisor.status()["overall"], "running")
        self.assertTrue(supervisor.status()["components"]["kernel"]["running"])
        self.assertTrue(supervisor.status()["components"]["bridge"]["running"])
        self.assertEqual(supervisor._components["bridge"].spec.env["DISPLAY"], ":99")
        self.assertEqual(
            supervisor._components["bridge"].spec.env["DBUS_SESSION_BUS_ADDRESS"],
            "unix:path=/private/test-bus",
        )
        for name in ("stream", "web", "bridge", "kernel"):
            supervisor._stop_component(name, reason="test")
        supervisor._session.stop()

    def test_reload_applies_saved_linux_config_only_when_control_path_is_stable(self):
        root = Path(tempfile.mkdtemp(prefix="whale-linux-reload-"))
        config_path = root / "config" / "config.json"
        config = validate_linux_config(
            {"profile": "server-headless"},
            environ={
                "WHALE_DATA_HOME": str(root / "data"),
                "XDG_RUNTIME_DIR": str(root / "run"),
            },
        )
        write_json(config_path, {"linux": config})
        supervisor = Supervisor(
            root,
            environ={
                "WHALE_DATA_HOME": str(root / "data"),
                "WHALE_CONFIG_HOME": str(root / "config"),
                "XDG_RUNTIME_DIR": str(root / "run"),
            },
            full_config={"linux": config},
            config_path=config_path,
            session_factory=FakeSession,
            popen=lambda *_args, **_kwargs: FakeProcess(6789),
        )
        supervisor._wait_kernel = lambda: True
        supervisor._wait_bridge = lambda: "running"
        supervisor._wait_port = lambda *_args, **_kwargs: True
        supervisor.start_components()
        updated = validate_linux_config(
            {"profile": "server-headless", "restart": {"maxAttempts": 5}},
            environ={
                "WHALE_DATA_HOME": str(root / "data"),
                "XDG_RUNTIME_DIR": str(root / "run"),
            },
        )
        write_json(config_path, {"linux": updated})
        supervisor._reload_runtime_from_disk()
        self.assertEqual(supervisor.config["restart"]["maxAttempts"], 5)
        self.assertEqual(supervisor.status()["restartError"], "")
        self.assertFalse(supervisor.status()["restartRequired"])
        for name in ("stream", "web", "bridge", "kernel"):
            supervisor._stop_component(name, reason="test")
        if supervisor._session:
            supervisor._session.stop()

    def test_linux_config_save_marks_restart_required_and_runtime_restart_is_scheduled(self):
        root = Path(tempfile.mkdtemp(prefix="whale-linux-dirty-"))
        supervisor = Supervisor(
            root,
            environ={
                "WHALE_DATA_HOME": str(root / "data"),
                "WHALE_CONFIG_HOME": str(root / "config"),
                "XDG_RUNTIME_DIR": str(root / "run"),
            },
            full_config={"linux": {"profile": "server-headless"}},
            session_factory=FakeSession,
            sleep=lambda _seconds: None,
        )
        supervisor._http_json = lambda *_args, **_kwargs: {"ok": True, "saved": True}
        saved = supervisor.dispatch("config-save", {
            "path": "/api/config",
            "body": {"patch": {"linux.profile": "server-browser"}},
        })
        self.assertTrue(saved["linuxRestartRequired"])
        self.assertTrue(supervisor.status()["restartRequired"])
        called = threading.Event()

        def reload():
            supervisor._reload_pending = False
            called.set()

        supervisor._reload_runtime_from_disk = reload
        scheduled = supervisor.dispatch("restart-runtime", {"confirm": True})
        self.assertTrue(scheduled["scheduled"])
        self.assertTrue(called.wait(2))


if __name__ == "__main__":
    unittest.main()
