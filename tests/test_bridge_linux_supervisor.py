import errno
import json
import os
import subprocess
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

from bridge_linux.capabilities import capability_report
from bridge_linux.contracts import control_paths, validate_linux_config
from bridge_linux.kernel_http import LocalKernel
from bridge_linux.kernel_ipc import KernelEndpoint
from bridge_linux.paths import bridge_ready_file
from bridge_linux.session import BaseSession, SessionStatus
from bridge_linux.state_store import write_json
from bridge_linux.supervisor import Supervisor, SupervisorError, _job_counts
from bridge_linux.runtime_control import ControlError, ControlLease, RECOVERY_CHECKS
from bridge_linux.ui_jobs import UiJobStore


def fake_kernel_ready(runtime):
    if runtime.environ.get('WHALE_DESKTOP_IPC') != '1':
        runtime._http_kernel = LocalKernel(
            runtime._components['kernel'].pid, runtime.config['ports']['kernel'], 'a' * 32,
        )
    return True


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
    @classmethod
    def setUpClass(cls):
        # 测试只切换子进程，不安装或删除依赖。复用一次真实探测结果，
        # 避免每次保存组件状态时重复扫描整条系统 PATH。
        capabilities = mock.patch("bridge_linux.supervisor.capability_report",
                                  return_value=capability_report())
        capabilities.start()
        cls.addClassCleanup(capabilities.stop)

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

    def test_replacement_pauses_before_termination_and_rejects_previous_checks(self):
        for action in ('restart-kernel', 'restart-bridge', 'stop-kernel',
                       'kernel-exit', 'bridge-exit', 'both-exit', 'start-after-kernel-exit',
                       'start-after-bridge-exit', 'shutdown'):
            with self.subTest(action=action):
                runtime, _, now = self.make_runtime(profile='desktop')
                runtime.environ['WHALE_DESKTOP_IPC'] = '1'
                checks = dict.fromkeys(RECOVERY_CHECKS, True)
                reader = ControlLease(runtime.lease.path)
                observed = []
                with mock.patch.object(KernelEndpoint, 'create', side_effect=[
                    KernelEndpoint(str(runtime.root / suffix / 'kernel.sock'), suffix * 64)
                    for suffix in ('a', 'b')
                ]):
                    runtime.start_components()
                    epoch = runtime.lease.recover(checks)['epoch']
                    old_bridge = runtime._components['bridge'].process
                    kernel = runtime._components['kernel'].process
                    original_terminate = old_bridge.terminate

                    def observe_stop():
                        observed.append(reader.auto_allowed())
                        original_terminate()

                    old_bridge.terminate = observe_stop
                    if action.endswith('-exit'):
                        if action in ('kernel-exit', 'both-exit', 'start-after-kernel-exit'):
                            kernel.returncode = 1
                        if action in ('bridge-exit', 'both-exit', 'start-after-bridge-exit'):
                            old_bridge.returncode = 1
                        if action.startswith('start-after'):
                            runtime.dispatch('start', {})
                        else:
                            runtime._recover_components()
                            self.assertFalse(reader.auto_allowed(), 'retry interval')
                            now[0] += 30
                            runtime._recover_components()
                    elif action == 'shutdown':
                        runtime._stop_component('bridge', reason='shutdown')
                        runtime._stop_component('kernel', reason='shutdown')
                    else:
                        runtime.dispatch(action, {})
                        if action == 'stop-kernel':
                            runtime.dispatch('start', {})
                    if action != 'shutdown':
                        self.assertIsNot(runtime._components['bridge'].process, old_bridge)
                    self.assertNotIn(True, observed, 'old bridge stopped before revocation')
                    state = reader.snapshot()
                    self.assertTrue(state['recoveryRequired'])
                    self.assertFalse(state['autoAllowed'])
                    self.assertGreater(state['epoch'], epoch)
                    with self.assertRaises(ControlError) as stale:
                        reader.recover(checks, expected_epoch=epoch)
                    self.assertEqual(stale.exception.code, 'control_changed')
                    if action != 'shutdown':
                        with mock.patch.object(runtime, '_recovery_checks', return_value=checks):
                            self.assertTrue(runtime.dispatch('control-recover', {})['autoAllowed'])

    def test_recovery_cannot_resume_if_a_process_exits_inside_probe(self):
        for component in ('kernel', 'bridge'):
            with self.subTest(component=component):
                runtime, _, _ = self.make_runtime(profile='desktop')
                runtime.start_components()
                runtime.lease.mark_recovery(reason='fixture')

                def probe():
                    runtime._components[component].process.returncode = 1
                    return dict.fromkeys(RECOVERY_CHECKS, True)

                with mock.patch.object(runtime, '_recovery_checks', side_effect=probe):
                    with self.assertRaises(ControlError):
                        runtime.dispatch('control-recover', {})
                self.assertFalse(ControlLease(runtime.lease.path).auto_allowed())

    def test_failed_stop_pauses_without_releasing_an_existing_manual_owner(self):
        runtime, _, _ = self.make_runtime(profile='desktop')
        runtime.start_components()
        runtime.lease.claim('web')
        with mock.patch.object(runtime, '_terminate_process', return_value=False):
            with self.assertRaises(SupervisorError):
                runtime.dispatch('restart-kernel', {})
        state = ControlLease(runtime.lease.path).snapshot()
        self.assertTrue(state['recoveryRequired'])
        self.assertEqual(state['owner'], 'web')
        self.assertFalse(state['autoAllowed'])

    def test_duplicate_start_and_web_rotation_keep_valid_permission(self):
        runtime, _, _ = self.make_runtime()
        runtime.start_components()
        allowed = runtime.lease.recover(dict.fromkeys(RECOVERY_CHECKS, True))
        runtime.dispatch('start', {})
        runtime.dispatch('pairing-create', {})
        self.assertEqual(runtime.lease.snapshot(), allowed)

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

    def test_ipc_incompatible_config_never_reaches_online_or_offline_writer(self):
        runtime, _, _ = self.make_runtime(profile='desktop')
        runtime.environ['WHALE_DESKTOP_IPC'] = '1'
        write_json(runtime.config_path, runtime.full_config)
        original = runtime.config_path.read_bytes()
        runtime.root = Path(__file__).resolve().parents[1]
        runtime.environ = {**os.environ, **runtime.environ, 'WHALE_BOT_URL': ''}
        payload = {'path': '/api/config', 'body': {'patch': {
            'server.allowRemote': True, 'reminder.maxPerDay': 12,
        }}}
        # 没有活动端点时走实际 Node 离线保存，整批补丁都必须留在盘外。
        with self.assertRaises(ControlError) as blocked:
            runtime.dispatch('config-save', payload)
        self.assertEqual(blocked.exception.code, 'ipc_mode_conflict')
        self.assertEqual(runtime.config_path.read_bytes(), original)
        self.assertFalse(runtime.status()['restartRequired'])
        saved = runtime.dispatch('config-save', {'path': '/api/config',
            'body': {'patch': {'server.allowRemote': 'false', 'reminder.maxPerDay': 8}}})
        self.assertTrue(saved['ok'])
        disk = json.loads(runtime.config_path.read_text('utf-8'))
        self.assertIs(disk['server']['allowRemote'], False)
        self.assertEqual(disk['reminder']['maxPerDay'], 8)

    def test_ipc_config_checks_nested_dotted_and_profile_changes_as_a_batch(self):
        runtime, _, _ = self.make_runtime(profile='desktop')
        runtime.environ['WHALE_DESKTOP_IPC'] = '1'
        write_json(runtime.config_path, runtime.full_config)
        runtime._configuration = mock.Mock(return_value={'ok': True})
        for patch in (
            {'server': {'allowRemote': 'yes'}},
            {' server.allowRemote ': 1},
            {'server..allowRemote': True},
            {'server': '{"allowRemote": true}'},
            {'server.allowRemote': True, 'linux.restart.maxAttempts': 4},
            {'linux.web.enabled': True},
            {'linux.web': {'enabled': True}},
            {'linux': {'profile': 'desktop', 'web': {'enabled': True}}},
            {'linux.profile': 'server-headless'},
        ):
            with self.subTest(patch=patch):
                with self.assertRaises(ControlError) as blocked:
                    runtime.dispatch('config-save', {'path': '/api/config', 'body': {'patch': patch}})
                self.assertEqual(blocked.exception.code, 'ipc_mode_conflict')
                runtime._configuration.assert_not_called()
                self.assertFalse(runtime.status()['restartRequired'])
        runtime.environ['WHALE_DESKTOP_IPC'] = '0'
        self.assertTrue(runtime.dispatch('config-save', {'path': '/api/config',
            'body': {'patch': {'server.allowRemote': True}}})['ok'])
        runtime._configuration.assert_called_once()

    def test_ipc_disk_conflict_keeps_original_components_and_lease(self):
        for key in ('remote', 'web'):
            with self.subTest(key=key):
                runtime, _, _ = self.make_runtime(profile='desktop')
                runtime.environ['WHALE_DESKTOP_IPC'] = '1'
                with mock.patch.object(KernelEndpoint, 'create', return_value=KernelEndpoint(
                        str(runtime.root / 'session' / 'kernel.sock'), 'a' * 64)):
                    runtime.start_components()
                    old = dict(runtime._components)
                    endpoint = runtime._endpoint
                    allowed = runtime.lease.recover(dict.fromkeys(RECOVERY_CHECKS, True))
                    conf = {'linux': {'profile': 'desktop', 'web': {'enabled': key == 'web'}},
                            'server': {'allowRemote': key == 'remote'}}
                    write_json(runtime.config_path, conf)
                    runtime._reload_runtime_from_disk()
                    self.assertEqual(runtime._reload_error, 'ipc_mode_conflict')
                    self.assertFalse(runtime._fatal)
                    with self.assertRaises(ControlError) as blocked:
                        runtime.dispatch('restart-kernel', {})
                    self.assertEqual(blocked.exception.code, 'ipc_mode_conflict')
                    for name, component in old.items():
                        self.assertIs(runtime._components[name], component)
                        self.assertIsNone(component.process.poll())
                    self.assertIs(runtime._endpoint, endpoint)
                    self.assertEqual(runtime.lease.snapshot(), allowed)

    def test_ipc_failed_reload_rolls_back_only_runtime_settings_and_rechecks_readiness(self):
        runtime, _, _ = self.make_runtime(profile='desktop')
        runtime.environ['WHALE_DESKTOP_IPC'] = '1'
        original = {'server': {'allowRemote': False, 'port': 8777}, 'linux': {'profile': 'desktop'},
                    'reminder': {'maxPerDay': 8}}
        write_json(runtime.config_path, original)
        runtime.full_config = json.loads(runtime.config_path.read_text('utf-8'))
        # 启动器可直接向 Node 保存业务设置，Supervisor 的启动快照可能已过时。
        expected = {**original, 'reminder': {'maxPerDay': 10}}
        with mock.patch.object(KernelEndpoint, 'create', side_effect=[
                KernelEndpoint(str(runtime.root / suffix / 'kernel.sock'), suffix * 64)
                for suffix in ('a', 'b', 'c')]):
            runtime.start_components()
            old = runtime._endpoint
            write_json(runtime.config_path, {'linux': {'profile': 'desktop', 'restart': {'maxAttempts': 5}},
                                             'server': {'port': 8888}, 'reminder': {'maxPerDay': 10}})
            runtime._wait_kernel = mock.Mock(side_effect=[False, True])
            runtime._wait_bridge = mock.Mock(return_value='running')
            runtime._reload_runtime_from_disk()
            self.assertEqual(runtime._reload_error, 'component_not_ready')
            self.assertFalse(runtime._fatal)
            self.assertEqual(runtime.full_config, expected)
            self.assertEqual(json.loads(runtime.config_path.read_text('utf-8')), expected)
            self.assertIsNot(runtime._endpoint, old)
            self.assertEqual(runtime._wait_kernel.call_count, 2)
            runtime._wait_bridge.assert_called_once()
            self.assertTrue(runtime.status()['ok'])
            self.assertFalse(runtime.lease.auto_allowed())

    def make_offline_desktop(self):
        runtime, root, _ = self.make_runtime(profile='desktop')
        runtime.root = Path(__file__).resolve().parents[1]
        runtime.environ.update({key: os.environ[key] for key in (
            'PATH', 'SYSTEMROOT', 'WINDIR', 'COMSPEC', 'PATHEXT',
        ) if key in os.environ})
        runtime.environ.update(HOME=str(root), USERPROFILE=str(root), TEMP=str(root), TMP=str(root))
        runtime.full_config['reminder'] = {'maxPerDay': 7}
        write_json(runtime.config_path, runtime.full_config)
        return runtime, root

    def test_bridge_keeps_live_control_lease_after_socket_path_save_and_restart(self):
        runtime, root = self.make_offline_desktop()
        runtime.environ['WHALE_DESKTOP_IPC'] = '1'
        runtime.popen = mock.Mock(wraps=runtime.popen)
        with mock.patch.object(KernelEndpoint, 'create', side_effect=[
            self.make_endpoint(root / name, name * 64) for name in ('a', 'b')
        ]):
            runtime.start_components()
            runtime.dispatch('stop-kernel', {})
            pending = root / 'pending'
            saved = runtime.dispatch('config-save', {'path': '/api/config', 'body': {'patch': {
                'linux.control.socket': str(pending / 'runtime.sock'),
                'linux.control.tokenFile': str(pending / 'runtime.token'),
            }}})
            self.assertTrue(saved['ok'])
            linux = json.loads(runtime.config_path.read_text('utf-8'))['linux']
            self.assertEqual(control_paths(linux, environ=runtime.environ)[0], pending / 'runtime.sock')
            runtime.dispatch('restart-kernel', {})
        # 按 daemon.run 的方式从实际子进程环境和已保存配置重新解析许可。
        env = runtime.popen.call_args.kwargs['env']
        socket_path, token_path = control_paths(linux, environ=env)
        bridge = ControlLease(socket_path.with_name('control-lease.json'))
        self.assertFalse(runtime.lease.auto_allowed())
        self.assertFalse(bridge.auto_allowed())
        self.assertEqual((socket_path, token_path), (runtime.control_socket, runtime.control_token))
        self.assertEqual(bridge.snapshot(), runtime.lease.snapshot())

    def test_failed_reload_preserves_saved_business_settings(self):
        runtime, _ = self.make_offline_desktop()
        attempts = runtime.config['restart']['maxAttempts']
        for key, value in (('reminder.maxPerDay', 9), ('linux.restart.maxAttempts', 5)):
            saved = runtime.dispatch('config-save', {'path': '/api/config', 'body': {'patch': {key: value}}})
            self.assertTrue(saved['ok'])
        disk = json.loads(runtime.config_path.read_text('utf-8'))
        self.assertEqual(disk['reminder']['maxPerDay'], 9)
        self.assertEqual(validate_linux_config(disk['linux'], environ=runtime.environ)['restart']['maxAttempts'], 5)
        runtime._wait_kernel = mock.Mock(wraps=runtime._wait_kernel, side_effect=[False, mock.DEFAULT])
        runtime._reload_runtime_from_disk()
        self.assertEqual(runtime._reload_error, 'component_not_ready')
        self.assertEqual(runtime._wait_kernel.call_count, 2)
        self.assertTrue(runtime.status()['ok'])
        disk = json.loads(runtime.config_path.read_text('utf-8'))
        self.assertEqual(disk['reminder']['maxPerDay'], 9)
        self.assertEqual(validate_linux_config(disk['linux'], environ=runtime.environ)['restart']['maxAttempts'],
                         attempts)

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

    def test_web_inherits_only_explicit_deployment_overrides_as_managed_settings(self):
        runtime, _, _ = self.make_runtime()
        runtime.environ.update({
            'WHALE_LINUX_PROFILE': 'server-browser',
            'WHALE_LINUX_BROWSER_DESKTOP': '1',
            'WHALE_STREAM_PORT': '3111',
            'WHALE_LINUX_MANAGED_SETTINGS': '{"unrelated":true}',
        })
        runtime.config = validate_linux_config(runtime.full_config['linux'], environ=runtime.environ)
        spec = next(item for item in runtime._specs() if item.name == 'web')
        managed = json.loads(spec.env['WHALE_LINUX_MANAGED_SETTINGS'])
        self.assertEqual(managed, {
            'linux.profile': 'server-browser', 'linux.browserDesktop': True, 'linux.ports.stream': 3111,
        })
        self.assertEqual(runtime.full_config['linux']['profile'], 'server-headless')

    def make_runtime(self, *, profile='server-headless'):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        # 仅展开临时根目录的 Windows 短名，再在其下创建受检的运行目录。
        root = Path(directory.name).resolve()
        (root / 'run').mkdir(mode=0o700)
        now = [100.0]
        runtime = Supervisor(root, environ={
            'WHALE_DATA_HOME': str(root / 'data'), 'WHALE_CONFIG_HOME': str(root / 'config'),
            'XDG_RUNTIME_DIR': str(root / 'run'),
        }, full_config={'linux': {'profile': profile}}, session_factory=FakeSession,
            clock=lambda: now[0], popen=lambda *_args, **_kwargs: FakeProcess(4321))
        self.addCleanup(lambda: [runtime._stop_component(name) for name in list(runtime._components)])
        runtime._wait_kernel = lambda: fake_kernel_ready(runtime)
        runtime._wait_bridge = lambda: 'running'
        runtime._wait_port = lambda *_args, **_kwargs: True
        return runtime, root, now

    @staticmethod
    def make_endpoint(directory: Path, key: str) -> KernelEndpoint:
        directory.mkdir(parents=True)
        return KernelEndpoint(str(directory / "kernel.sock"), key)

    def test_ipc_endpoint_survives_readonly_tmp_and_is_cleaned_on_shutdown(self):
        runtime, root, _ = self.make_runtime(profile='desktop')
        runtime.environ['WHALE_DESKTOP_IPC'] = '1'
        real_mkdir = os.mkdir

        def readonly_tmp(path, *args, **kwargs):
            if Path(path).parent == Path('/tmp'):
                raise OSError(errno.EROFS, 'read-only /tmp')
            return real_mkdir(path, *args, **kwargs)

        with mock.patch('os.mkdir', side_effect=readonly_tmp):
            runtime._start_component('kernel')
        path = Path(runtime.dispatch('kernel-endpoint', {})['path'])
        self.assertEqual(path.parent.parent, root / 'run' / 'whale-girl')
        self.assertLessEqual(len(os.fsencode(path)), 103)
        self.assertTrue(path.parent.is_dir())
        runtime._stop_component('kernel')
        self.assertFalse(path.parent.exists())

    def test_stdin_guard_belongs_only_to_kernel_and_closes_on_exit(self):
        runtime, _, _ = self.make_runtime(profile='server-browser')
        runtime.config['stream']['manager'] = 'supervisor'
        runtime.environ['WHALE_CONTROL_STDIN'] = '1'
        calls = []

        def spawn(_argv, **kwargs):
            calls.append(kwargs)
            process = FakeProcess(1000 + len(calls))
            process.stdin = mock.Mock(closed=False) if kwargs['stdin'] == subprocess.PIPE else None
            return process

        runtime.popen = spawn
        with mock.patch('bridge_linux.session.wechat_pids', return_value=[]):
            runtime.start_components()
        self.assertEqual(len(calls), 4)
        self.assertEqual(calls[0]['stdin'], subprocess.PIPE)
        self.assertEqual(calls[0]['env']['WHALE_CONTROL_STDIN'], '1')
        for child in calls[1:]:
            self.assertEqual(child['stdin'], subprocess.DEVNULL)
            self.assertNotIn('WHALE_CONTROL_STDIN', child['env'])
        self.assertNotIn('WHALE_CONTROL_STDIN', runtime._base_env())
        kernel = runtime._components['kernel']
        kernel.process.returncode = 1
        runtime._recover_components()
        kernel.process.stdin.close.assert_called_once()
        self.assertIsNone(kernel.log_handle)

    def test_restart_not_ready_stops_unhealthy_kernel_and_closes_pipe(self):
        runtime, _, _ = self.make_runtime(profile='desktop')
        runtime.start_components()
        runtime._wait_kernel = lambda: False
        with self.assertRaises(ControlError):
            runtime.dispatch('restart-kernel', {})
        self.assertIsNotNone(runtime._components['kernel'].process.poll())
        self.assertFalse(runtime.lease.auto_allowed())

    def test_private_kernel_session_rotates_and_does_not_leak_to_status(self):
        runtime, root, _ = self.make_runtime(profile="desktop")
        runtime.environ["WHALE_DESKTOP_IPC"] = "1"
        with mock.patch.object(KernelEndpoint, "create", side_effect=[
            KernelEndpoint(str(root / "first" / "kernel.sock"), "a" * 64),
            KernelEndpoint(str(root / "next" / "kernel.sock"), "b" * 64),
        ]):
            runtime.start_components()
            session = runtime.dispatch("kernel-endpoint", {})
            self.assertEqual(session["key"], "a" * 64)
            self.assertEqual(session["pid"], runtime._components["kernel"].pid)
            self.assertIn("--desktop-ipc", runtime._components["kernel"].spec.argv)
            self.assertNotIn(session["key"], str(runtime.status()))
            self.assertNotIn("WHALE_DESKTOP_KEY", runtime._base_env())
            runtime.dispatch("restart-kernel", {})
            next_session = runtime.dispatch("kernel-endpoint", {})
            self.assertNotEqual(session["key"], next_session["key"])
            self.assertNotEqual(session["path"], next_session["path"])
            with mock.patch.object(KernelEndpoint, "request", side_effect=OSError()), \
                 mock.patch.object(runtime, "_local_configuration") as offline:
                with self.assertRaises(ControlError):
                    runtime._configuration("POST", "/api/config", {})
                offline.assert_not_called()
            runtime.dispatch("stop-kernel", {})
            self.assertEqual(runtime.dispatch("kernel-endpoint", {}), {})

    def test_dead_kernel_rotates_session_before_restarting_bridge(self):
        runtime, root, _ = self.make_runtime(profile="desktop")
        runtime.environ["WHALE_DESKTOP_IPC"] = "1"
        first = self.make_endpoint(root / "first", "a" * 64)
        second = self.make_endpoint(root / "next", "b" * 64)
        launches = []
        pid = [4300]

        def launch(argv, **kwargs):
            pid[0] += 1
            launches.append((list(argv), dict(kwargs["env"])))
            return FakeProcess(pid[0])

        runtime.popen = launch
        with mock.patch.object(KernelEndpoint, "create", side_effect=[first, second]):
            runtime.start_components()
            old_bridge = runtime._components["bridge"]
            old_session = runtime.dispatch("kernel-endpoint", {})
            old_bridge_launch = [
                env for argv, env in launches if "--daemon" in argv
            ][-1]
            runtime._components["kernel"].process.returncode = 1

            runtime.start_components()

            self.assertIsNot(runtime._components["bridge"], old_bridge)
            self.assertIsNotNone(old_bridge.process.poll())
            new_session = runtime.dispatch("kernel-endpoint", {})
            self.assertNotEqual(new_session["path"], old_session["path"])
            self.assertNotEqual(new_session["key"], old_session["key"])
            self.assertEqual(new_session["pid"], runtime._components["kernel"].pid)
            self.assertFalse((root / "first").exists())
            self.assertEqual(old_bridge_launch["WHALE_DESKTOP_PIPE"], old_session["path"])
            self.assertEqual(old_bridge_launch["WHALE_DESKTOP_KEY"], old_session["key"])
            new_bridge_launch = [
                env for argv, env in launches if "--daemon" in argv
            ][-1]
            self.assertEqual(new_bridge_launch["WHALE_DESKTOP_PIPE"], new_session["path"])
            self.assertEqual(new_bridge_launch["WHALE_DESKTOP_KEY"], new_session["key"])
            self.assertEqual(new_bridge_launch["WHALE_DESKTOP_PID"], str(new_session["pid"]))

    def test_exhausted_kernel_restart_clears_endpoint_and_stops_bridge(self):
        runtime, root, now = self.make_runtime(profile="desktop")
        runtime.environ["WHALE_DESKTOP_IPC"] = "1"
        endpoint = self.make_endpoint(root / "stopped", "c" * 64)
        runtime.config["restart"]["maxAttempts"] = 1
        with mock.patch.object(KernelEndpoint, "create", return_value=endpoint):
            runtime.start_components()
            kernel = runtime._components["kernel"]
            bridge = runtime._components["bridge"]
            kernel.restarts = [now[0]]
            kernel.process.returncode = 1

            runtime._recover_components()

            self.assertEqual(kernel.state, "restart-exhausted")
            self.assertIsNone(runtime._endpoint)
            self.assertFalse((root / "stopped").exists())
            self.assertEqual(bridge.state, "stopped")
            self.assertIsNotNone(bridge.process.poll())
            self.assertEqual(runtime.dispatch("kernel-endpoint", {}), {})

    def test_ipc_conflict_rejects_before_session_or_process_start(self):
        for case in ("web", "remote", "bot-url", "profile"):
            with self.subTest(case=case):
                profile = "server-headless" if case == "profile" else "desktop"
                runtime, _, _ = self.make_runtime(profile=profile)
                runtime.environ["WHALE_DESKTOP_IPC"] = "1"
                if case == "web":
                    runtime.config["web"]["enabled"] = True
                elif case == "remote":
                    runtime.full_config["server"] = {"allowRemote": True}
                elif case == "bot-url":
                    runtime.environ["WHALE_BOT_URL"] = "http://127.0.0.1:8787"
                runtime.session_factory = mock.Mock(side_effect=AssertionError("session started"))
                runtime.popen = mock.Mock(side_effect=AssertionError("process started"))
                runtime._pairing_create = mock.Mock(side_effect=AssertionError("pairing created"))
                with mock.patch.object(KernelEndpoint, "create") as created:
                    with self.assertRaises(SupervisorError) as raised:
                        runtime.start_components()
                self.assertEqual(raised.exception.code, "ipc_mode_conflict")
                created.assert_not_called()
                runtime.session_factory.assert_not_called()
                runtime.popen.assert_not_called()
                runtime._pairing_create.assert_not_called()

    def test_failed_kernel_start_and_readiness_clean_endpoint(self):
        for failure in ("spawn", "ready"):
            with self.subTest(failure=failure):
                runtime, root, _ = self.make_runtime(profile="desktop")
                runtime.environ["WHALE_DESKTOP_IPC"] = "1"
                endpoint = self.make_endpoint(root / failure, "d" * 64)
                if failure == "spawn":
                    runtime.popen = mock.Mock(side_effect=OSError("spawn failed"))
                else:
                    runtime._wait_kernel = lambda: False
                with mock.patch.object(KernelEndpoint, "create", return_value=endpoint):
                    with self.assertRaises((OSError, SupervisorError)):
                        runtime.start_components()
                self.assertIsNone(runtime._endpoint)
                self.assertFalse((root / failure).exists())

    def test_ipc_transport_failure_never_falls_back_to_loopback_tcp(self):
        runtime, _, _ = self.make_runtime(profile="desktop")
        runtime.environ["WHALE_DESKTOP_IPC"] = "1"
        endpoint = KernelEndpoint("/tmp/example/kernel.sock", "e" * 64, 4321)
        with mock.patch.object(KernelEndpoint, "create", return_value=endpoint):
            runtime.start_components()
        with mock.patch.object(KernelEndpoint, "request", side_effect=OSError("gone")), \
             mock.patch("bridge_linux.supervisor.LocalKernel.discover") as tcp:
            with self.assertRaises(ControlError) as raised:
                runtime._http_json("GET", "/api/status")
        self.assertEqual(raised.exception.code, "kernel_disconnected")
        tcp.assert_not_called()

        runtime._endpoint = None
        with mock.patch("bridge_linux.supervisor.LocalKernel.discover") as tcp:
            with self.assertRaises(ControlError) as raised:
                runtime._http_json("GET", "/api/status")
        self.assertEqual(raised.exception.code, "kernel_unavailable")
        tcp.assert_not_called()

    def test_ipc_bridge_does_not_spawn_without_a_live_kernel_session(self):
        runtime, _, _ = self.make_runtime(profile="desktop")
        runtime.environ["WHALE_DESKTOP_IPC"] = "1"
        runtime.popen = mock.Mock(side_effect=AssertionError("bridge spawned"))
        with self.assertRaises(SupervisorError) as raised:
            runtime._start_component("bridge")
        self.assertEqual(raised.exception.code, "kernel_unavailable")
        runtime.popen.assert_not_called()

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

    def test_wait_bridge_requires_live_bridge_pid(self):
        runtime, _, _ = self.make_runtime(profile='desktop')
        runtime.popen = mock.Mock(side_effect=[FakeProcess(101), FakeProcess(202)])
        runtime.start_components()
        bridge = runtime._components['bridge']
        marker = bridge_ready_file(runtime.environ)
        for case, pid, code, expected in (
            ('live', bridge.pid, None, 'running'),
            ('kernel', runtime._components['kernel'].pid, None, None),
            ('exited', bridge.pid, 5, None),
        ):
            with self.subTest(case=case):
                bridge.process.returncode = code
                write_json(marker, {'ready': True, 'pid': pid, 'state': 'running', 'at': runtime.clock()})
                runtime.stop_event.clear()
                runtime.sleep = lambda _: runtime.stop_event.set()
                self.assertEqual(Supervisor._wait_bridge(runtime, timeout=1), expected)

    def test_restarting_bridge_reports_its_confirmed_state_immediately(self):
        runtime, _, _ = self.make_runtime()
        runtime.start_components()
        runtime._wait_bridge = lambda: "waiting-login"
        result = runtime.dispatch("restart-bridge", {})
        self.assertEqual(result["components"]["bridge"]["state"], "waiting-login")
        self.assertTrue(result["ok"])

    def test_restart_bridge_after_stop_kernel_rejects_before_spawn(self):
        runtime, _, _ = self.make_runtime(profile='desktop')
        runtime.start_components()
        runtime.dispatch('stop-kernel', {})
        runtime.popen = mock.Mock(wraps=runtime.popen)
        with self.assertRaises(ControlError) as blocked:
            runtime.dispatch('restart-bridge', {})
        self.assertEqual(blocked.exception.code, 'kernel_unavailable')
        runtime.popen.assert_not_called()
        self.assertEqual(runtime._components['bridge'].state, 'stopped')

    def test_http_bridge_rejects_missing_stale_or_dead_kernel_before_spawn(self):
        for case in ('missing', 'pid', 'port', 'dead'):
            with self.subTest(case=case):
                runtime, _, _ = self.make_runtime(profile='desktop')
                kernel = runtime._start_component('kernel')
                if case != 'missing':
                    runtime._http_kernel = LocalKernel(
                        kernel.pid + int(case == 'pid'),
                        runtime.config['ports']['kernel'] + int(case == 'port'), 'a' * 32,
                    )
                if case == 'dead':
                    kernel.process.returncode = 1
                runtime.popen = mock.Mock(wraps=runtime.popen)
                with self.assertRaises(SupervisorError) as blocked:
                    runtime._start_component('bridge')
                self.assertEqual(blocked.exception.code, 'kernel_unavailable')
                runtime.popen.assert_not_called()

    def test_explicit_url_allows_bridge_restart_after_stop_kernel(self):
        runtime, _, _ = self.make_runtime(profile='desktop')
        runtime.environ['WHALE_BOT_URL'] = 'http://127.0.0.1:9999'
        runtime.start_components()
        runtime.dispatch('stop-kernel', {})
        runtime.popen = mock.Mock(wraps=runtime.popen)
        result = runtime.dispatch('restart-bridge', {})
        self.assertTrue(result['components']['bridge']['running'])
        self.assertFalse(result['components']['kernel']['running'])
        runtime.popen.assert_called_once()
        self.assertEqual(runtime.popen.call_args.kwargs['env']['WHALE_BOT_URL'], runtime.environ['WHALE_BOT_URL'])

    def test_attached_restart_rejects_before_stopping_bridge(self):
        runtime, _, _ = self.make_runtime(profile='desktop')
        runtime.start_components()
        with self.assertRaises(ControlError):
            runtime.dispatch('restart-wechat', {})
        self.assertIsNone(runtime._components['bridge'].process.poll())

    def test_stopping_bridge_removes_own_marker_not_another_session(self):
        for owns in [False, True]:
            runtime, _, _ = self.make_runtime(profile='desktop')
            runtime.start_components()
            marker = bridge_ready_file(runtime.environ)
            pid = runtime._components['bridge'].pid
            write_json(marker, {'ready': True, 'pid': pid if owns else pid + 1})
            runtime.dispatch('stop-kernel', {})
            self.assertEqual(marker.exists(), not owns)

    def test_desktop_resume_is_bound_to_confirmed_processes_permission_and_epoch(self):
        runtime, _, _ = self.make_runtime(profile='desktop')
        runtime.popen = mock.Mock(side_effect=[FakeProcess(101), FakeProcess(202)])
        runtime.start_components()
        epoch = runtime.lease.mark_recovery(reason='startup')['epoch']
        expected = dict(kernelPid=101, bridgePid=202, epoch=epoch)
        ready = dict.fromkeys(('account', 'target', 'focus', 'draft', 'queue', 'control'), True)
        with mock.patch.object(runtime, '_recovery_checks', return_value=ready) as checks:
            for changed in [expected, {}, dict(expected, kernelPid=999), dict(expected, bridgePid=999),
                            dict(expected, epoch=epoch + 1)]:
                with self.assertRaises(ControlError):
                    runtime.dispatch('control-recover', {'expected': changed})
                self.assertFalse(runtime.lease.auto_allowed())
                write_json(runtime.config_path, {'wechat': {'linuxSendEnabled': True}})
            checks.assert_not_called()
            checks.return_value = dict(ready, focus=False)
            with self.assertRaisesRegex(ControlError, 'focus'):
                runtime.dispatch('control-recover', {'expected': expected, 'checks': ready})
            self.assertFalse(runtime.lease.auto_allowed())
            checks.return_value = ready
            result = runtime.dispatch('control-recover', {'expected': expected})
            self.assertTrue(result['autoAllowed'])
            self.assertGreater(result['epoch'], epoch)

    def test_recovery_ignores_caller_supplied_positive_checks(self):
        runtime, _, _ = self.make_runtime()
        runtime.lease.mark_recovery(reason='fixture')
        with mock.patch.object(runtime, '_recovery_checks', return_value={'account': False}):
            with self.assertRaises(ControlError):
                runtime.dispatch('control-recover', {'checks': dict.fromkeys(
                    ('account', 'target', 'focus', 'draft', 'queue', 'control'), True)})
        self.assertFalse(runtime.lease.auto_allowed())

    def test_retire_desktop_requires_the_same_process_and_an_explicitly_stopped_stack(self):
        runtime, _, _ = self.make_runtime(profile='desktop')
        runtime.environ['WHALE_LINUX_DETACHED'] = '1'
        owner = {'pid': os.getpid()}
        with self.assertRaises(ControlError):
            runtime.dispatch('retire-desktop', owner)
        runtime.start_components()
        with self.assertRaises(ControlError):
            runtime.dispatch('retire-desktop', owner)
        runtime.dispatch('stop-kernel', {})
        with self.assertRaises(ControlError):
            runtime.dispatch('retire-desktop', {'pid': os.getpid() + 1})
        runtime.lease.claim('cli')
        with self.assertRaises(ControlError):
            runtime.dispatch('retire-desktop', owner)
        runtime.lease.release('cli')
        self.assertFalse(runtime.stop_event.is_set())
        self.assertTrue(runtime.dispatch('retire-desktop', owner)['stopping'])
        self.assertTrue(runtime.stop_event.is_set())
        with self.assertRaises(ControlError):
            runtime.dispatch('start', {})

    def test_retire_desktop_leaves_services_and_foreground_supervisors_running(self):
        for profile in ('desktop', 'server-headless', 'server-browser'):
            with self.subTest(profile=profile):
                runtime, _, _ = self.make_runtime(profile=profile)
                runtime.start_components()
                runtime.dispatch('stop-kernel', {})
                with self.assertRaises(ControlError):
                    runtime.dispatch('retire-desktop', {'pid': os.getpid()})
                self.assertFalse(runtime.stop_event.is_set())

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

    def test_startup_never_reports_healthy_between_spawning_components(self):
        for profile in ('desktop', 'server-headless', 'server-browser'):
            with self.subTest(profile=profile):
                runtime, _, _ = self.make_runtime(profile=profile)
                if profile == 'server-browser':
                    runtime.config['stream']['manager'] = 'supervisor'
                snapshots = []

                def capture():
                    snapshots.append(runtime.dispatch('status', {}))

                def wait_kernel():
                    capture()
                    return fake_kernel_ready(runtime)

                def wait_bridge():
                    capture()
                    return 'waiting-login'

                def wait_port(*args, **kwargs):
                    capture()
                    return True

                runtime._wait_kernel = wait_kernel
                runtime._wait_bridge = wait_bridge
                runtime._wait_port = wait_port
                ready = runtime.start_components()
                self.assertEqual(len(snapshots), len(ready['components']))
                for item in snapshots:
                    self.assertFalse(item['ok'], list(item['components']))
                    self.assertEqual(item['overall'], 'degraded')
                self.assertEqual(ready['components']['bridge']['state'], 'waiting-login')
                self.assertTrue(ready['ok'])
                for name in list(runtime._components):
                    missing = runtime._components.pop(name)
                    try:
                        self.assertFalse(runtime.status()['ok'], name)
                    finally:
                        runtime._components[name] = missing

    def test_cold_server_start_can_wait_beyond_twenty_seconds_without_trusting_the_wrong_pid(self):
        runtime, _, _ = self.make_runtime()
        runtime._start_component('kernel')
        runtime.sleep = mock.Mock()
        pid = runtime._components['kernel'].pid
        with mock.patch('bridge_linux.supervisor.time.monotonic', side_effect=[0, 1, 24]), \
                mock.patch.object(runtime, '_http_json', side_effect=[
                    {'ok': True, 'pid': pid + 1}, {'ok': True, 'pid': pid},
                ]) as request:
            self.assertTrue(Supervisor._wait_kernel(runtime))
        self.assertEqual(request.call_count, 2)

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
        supervisor._wait_kernel = lambda: fake_kernel_ready(supervisor)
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
        supervisor._wait_kernel = lambda: fake_kernel_ready(supervisor)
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
