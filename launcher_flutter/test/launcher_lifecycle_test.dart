import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/data/api/launcher_update.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/platform/desktop_endpoint.dart';
import 'package:whale_launcher/platform/host_control.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/platform/linux_host_platform.dart';
import 'package:whale_launcher/platform/macos_host_platform.dart';
import 'package:whale_launcher/platform/windows_host_platform.dart';

class _FakeStdin implements IOSink {
  _FakeStdin({required this.label, required this.onEvent});

  final String label;
  final void Function(String event) onEvent;
  final List<String> writes = <String>[];
  final Completer<void> _done = Completer<void>();
  bool closed = false;

  @override
  void write(Object? object) {
    final text = '$object';
    writes.add(text);
    onEvent('$label.stdin:${text.trim()}');
  }

  @override
  void writeln([Object? object = '']) {
    final text = '${object ?? ''}\n';
    writes.add(text);
    onEvent('$label.stdin:${text.trim()}');
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {
    closed = true;
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future<void> get done => _done.future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeProcess implements Process {
  _FakeProcess({
    required this.label,
    this.pidValue = 42000,
    this.exitOnShutdown = false,
    this.onEvent,
  });

  final String label;
  final int pidValue;
  final bool exitOnShutdown;
  final void Function(String event)? onEvent;
  bool allowPid = true;
  final List<ProcessSignal> kills = <ProcessSignal>[];
  final Completer<int> _exit = Completer<int>();
  late final _FakeStdin stdinSink = _FakeStdin(
    label: label,
    onEvent: (event) {
      onEvent?.call(event);
      if (exitOnShutdown &&
          event.endsWith('stdin:shutdown') &&
          !_exit.isCompleted) {
        _exit.complete(0);
      }
    },
  );

  @override
  int get pid {
    if (!allowPid) {
      throw StateError('pid must not be accessed while stopping');
    }
    return pidValue;
  }

  @override
  Future<int> get exitCode => _exit.future;

  @override
  IOSink get stdin => stdinSink;

  @override
  Stream<List<int>> get stdout => const Stream<List<int>>.empty();

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    kills.add(signal);
    onEvent?.call('$label.kill');
    if (!_exit.isCompleted) _exit.complete(-9);
    return true;
  }

  void exitWith(int code) {
    if (!_exit.isCompleted) _exit.complete(code);
  }

  bool get exited => _exit.isCompleted;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StandardHost extends HostControl {
  _StandardHost() : super(Directory.systemTemp.path);

  @override
  Future<Map<String, dynamic>> load() async => {'standardUser': true};
}

class _LifecyclePlatform extends LauncherPlatform {
  final _host = _StandardHost();
  @override
  HostControl get hostControl => _host;

  _LifecyclePlatform({
    required this.createKernel,
    this.createBridge,
    this.desktopIpc = false,
    String? root,
  }) : super(root ?? Directory.systemTemp.path,
            hostPlatform: WindowsHostPlatform());

  final _FakeProcess Function(int index) createKernel;
  final _FakeProcess Function(int index)? createBridge;
  final bool desktopIpc;
  final List<_FakeProcess> kernels = <_FakeProcess>[];
  final List<_FakeProcess> bridges = <_FakeProcess>[];
  final List<DesktopEndpoint> endpoints = <DesktopEndpoint>[];

  @override
  Future<Map<String, dynamic>> memoryUpgradeStatus() async =>
      <String, dynamic>{'ok': true, 'status': 'idle'};

  @override
  Future<LauncherProcessInfo> startKernel() async {
    final process = createKernel(kernels.length);
    kernels.add(process);
    final endpoint =
        desktopIpc ? DesktopEndpoint.windows(pid: process.pidValue) : null;
    if (endpoint != null) endpoints.add(endpoint);
    return LauncherProcessInfo(
      process: process,
      label: 'kernel',
      desktopEndpoint: endpoint,
    );
  }

  @override
  Future<LauncherProcessInfo> startBridge() async {
    final factory = createBridge;
    if (factory == null) throw StateError('unexpected bridge start');
    final process = factory(bridges.length);
    bridges.add(process);
    return LauncherProcessInfo(process: process, label: 'bridge');
  }

  @override
  Future<void> clearDesktopEndpoint([DesktopEndpoint? endpoint]) async {
    endpoints.removeWhere(
      (item) => endpoint == null || identical(item, endpoint),
    );
    await super.clearDesktopEndpoint(endpoint);
  }
}

class _LifecycleApi extends LauncherApi {
  _LifecycleApi(this._status)
      : super(
          client: MockClient(
            (_) async => http.Response('{"ok":false}', 503),
          ),
        );

  final Future<LauncherRuntimeSnapshot> Function() _status;
  @override
  String? blockedStartReason;

  @override
  Future<LauncherRuntimeSnapshot> status() => _status();
}

class _Launch {
  _Launch({
    required this.executable,
    required this.arguments,
    required this.environment,
    required this.workingDirectory,
  });

  final String executable;
  final List<String> arguments;
  final Map<String, String>? environment;
  final String? workingDirectory;
}

class _CapturePlatform extends LauncherPlatform {
  // The synthetic OS flags must also select the matching host adapter.
  // ignore: use_super_parameters
  _CapturePlatform(
    String rootDirectory, {
    Map<String, String>? environment,
    bool windows = true,
    bool macos = false,
  })  : windows = windows,
        macos = macos,
        super(
          rootDirectory,
          environment: environment,
          hostPlatform: windows
              ? WindowsHostPlatform()
              : macos
                  ? MacOSHostPlatform()
                  : LinuxHostPlatform(),
        );

  final List<_Launch> launches = <_Launch>[];
  final bool windows;
  final bool macos;

  @override
  bool get isWindows => windows;

  @override
  bool get isLinux => false;

  @override
  bool get isMacOS => macos;

  @override
  Future<Process> spawnProcess(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
    String? workingDirectory,
    bool runInShell = false,
  }) async {
    launches.add(_Launch(
      executable: executable,
      arguments: List<String>.from(arguments),
      environment:
          environment == null ? null : Map<String, String>.from(environment),
      workingDirectory: workingDirectory,
    ));
    return _FakeProcess(
      label: 'spawn-${launches.length}',
      pidValue: 42000 + launches.length - 1,
    );
  }
}

class _SessionPlatform extends _CapturePlatform {
  _SessionPlatform(super.root)
      : super(environment: {'WHALE_DATA_HOME': p.join(root, 'data')});

  final bridges = <_FakeProcess>[];
  int memoryChecks = 0;
  Future<void> Function()? preparing;

  @override
  Future<Map<String, dynamic>> memoryUpgradeStatus() async {
    memoryChecks++;
    await preparing?.call();
    return {'ok': true, 'status': 'idle'};
  }

  @override
  Future<LauncherProcessInfo> startBridge() async {
    final info = await super.startBridge();
    bridges.add(info.process! as _FakeProcess);
    return info;
  }
}

class _ManagedPlatform extends LauncherPlatform {
  _ManagedPlatform(super.rootDirectory)
      : super(hostPlatform: LinuxHostPlatform(), environment: const {});

  int kernel = 151;
  int bridge = 251;
  int stops = 0;
  int restarts = 0;
  int shutdowns = 0;
  bool ignoreStop = false;
  int? reportedKernel;
  String bridgeState = 'running';
  int statusRequests = 0;

  LauncherRuntimeSnapshot get status => LauncherRuntimeSnapshot(
        nodeUp: kernel > 0,
        nodeReady: kernel > 0,
        kernelPid: kernel,
        bridgeOnline: bridge > 0 && bridgeState == 'running',
        bridgeLastSeenSeconds: bridge > 0 ? 4 : -1,
      );

  Map<String, dynamic> get response => {
        // 顶层是 Supervisor 的 PID，内核停止后整体状态可能是 degraded。
        'pid': 51,
        'ok': kernel != 0,
        'components': {
          'kernel': {'running': kernel > 0, 'pid': reportedKernel ?? kernel},
          'bridge': {
            'running': bridge > 0,
            'pid': bridge,
            'state': bridgeState
          },
        },
      };

  @override
  Future<String> linuxCloseAction() async => 'keep-running';

  @override
  Future<Map<String, dynamic>> linuxRuntimeStatus() async {
    statusRequests++;
    return response;
  }

  @override
  Future<Map<String, dynamic>> startLinuxRuntime() async => response;

  @override
  Future<Map<String, dynamic>> stopLinuxRuntime() async {
    stops++;
    if (!ignoreStop) kernel = bridge = 0;
    return response;
  }

  @override
  Future<Map<String, dynamic>> shutdownLinuxRuntime() async {
    shutdowns++;
    return {};
  }

  @override
  Future<Map<String, dynamic>> restartLinuxKernel() async {
    restarts++;
    kernel++;
    bridge++;
    return response;
  }

  @override
  Future<Map<String, dynamic>> restartLinuxBridge() async {
    bridge++;
    return response;
  }
}

Future<Directory> _createLifecycleRoot() async {
  final root = await Directory.systemTemp.createTemp('wg-lifecycle-ipc-');
  addTearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });
  await File(p.join(root.path, 'server.js')).writeAsString('');
  await Directory(p.join(root.path, 'bridge')).create(recursive: true);
  await File(p.join(root.path, 'bridge', '__main__.py')).writeAsString('');
  await Directory(p.join(root.path, 'bridge_linux')).create(recursive: true);
  await File(p.join(root.path, 'bridge_linux', '__main__.py'))
      .writeAsString('');
  return root;
}

Future<void> _settle(WidgetTester tester, Future<void> future) async {
  var done = false;
  Object? error;
  StackTrace? stackTrace;
  unawaited(future.then(
    (_) => done = true,
    onError: (Object value, StackTrace trace) {
      error = value;
      stackTrace = trace;
      done = true;
    },
  ));
  for (var index = 0; index < 100 && !done; index++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  if (error != null) {
    Error.throwWithStackTrace(error!, stackTrace!);
  }
  if (!done) throw StateError('lifecycle operation did not settle');
  await future;
}

void _expectDesktopEnvironmentAbsent(Map<String, String>? environment) {
  expect(environment, isNotNull);
  expect(environment!.containsKey(DesktopEndpoint.pipeEnvironment), isFalse);
  expect(environment.containsKey(DesktopEndpoint.keyEnvironment), isFalse);
  expect(environment.containsKey(DesktopEndpoint.pidEnvironment), isFalse);
}

void main() {
  group('控制器会话 · Windows', () {
    test('外部 HTTP 退出后只启动一份绑定新管道的桥接', () async {
      final root = await _createLifecycleRoot();
      final platform = _SessionPlatform(root.path);
      var external = true;
      final api = _LifecycleApi(() async {
        final endpoint = platform.desktopEndpoint;
        final up = external || endpoint != null;
        return LauncherRuntimeSnapshot(
          nodeUp: up,
          nodeReady: up,
          kernelPid: external ? 40001 : endpoint?.pid ?? 0,
          bridgeOnline: up && platform.bridges.isNotEmpty &&
              !platform.bridges.last.exited &&
              platform.launches.last.environment?[DesktopEndpoint.pidEnvironment] ==
                  endpoint?.pid.toString(),
        );
      });
      final app = LauncherAppController(platform: platform, api: api);
      addTearDown(app.dispose);
      await app.startAll();
      expect(app.snapshot.externalNode, isTrue);
      expect(app.snapshot.bridgeOnline, isTrue);
      _expectDesktopEnvironmentAbsent(platform.launches.single.environment);
      final old = platform.bridges.single;
      external = false;
      await app.refreshStatus();
      await Future.wait([app.startAll(), app.startAll()]);
      await app.startAll();

      expect(old.kills, [ProcessSignal.sigterm]);
      expect(platform.bridges, hasLength(2));
      expect(platform.launches, hasLength(3));
      expect(platform.launches.last.environment,
          containsPair(DesktopEndpoint.pidEnvironment, '${app.snapshot.kernelPid}'));
      expect(platform.launches.last.environment,
          containsPair(DesktopEndpoint.pipeEnvironment, platform.desktopEndpoint!.path));
      expect(app.api.usesDesktopIpc, isTrue);
      expect(app.snapshot.ownedNode, isTrue);
      expect(app.snapshot.bridgeOnline, isTrue);
      await app.stopAll(force: true);
    });

    test('同端口外部内核换 PID 后轮询只重建一次自管桥接，保留独立桥接', () async {
      final root = await _createLifecycleRoot();
      final platform = _SessionPlatform(root.path);
      var current = const LauncherRuntimeSnapshot(
          nodeUp: true, nodeReady: true, kernelPid: 41001);
      final app = LauncherAppController(
          platform: platform, api: _LifecycleApi(() async => current));
      addTearDown(app.dispose);
      await app.startAll();
      final first = platform.bridges.single;
      current = current.copyWith(kernelPid: 41002);
      await Future.wait([app.refreshStatus(), app.refreshStatus()]);
      expect(first.kills, [ProcessSignal.sigterm]);
      expect(platform.bridges, hasLength(2));
      expect(app.snapshot.bridgeOwned, isTrue);
      await app.startAll();
      expect(platform.bridges, hasLength(2));
      current = current.copyWith(kernelPid: 41003, bridgeOnline: true);
      await app.refreshStatus();
      await app.startAll();
      expect(platform.bridges.last.kills, [ProcessSignal.sigterm]);
      expect(app.bridgeOwned, isFalse);
      expect(app.snapshot.bridgeOnline, isTrue);
      await expectLater(app.restartBridge(strict: true), throwsStateError);
      await app.stopAll();
      expect(platform.launches, hasLength(2));
      expect(app.snapshot.kernelPid, 41003);
      expect(app.snapshot.externalNode, isTrue);
    });

    test('保留外部内核重启时拒用旧心跳，等新心跳确认账号和在线状态', () async {
      final root = await _createLifecycleRoot();
      final platform = _SessionPlatform(root.path);
      var current = const LauncherRuntimeSnapshot(
          nodeUp: true, nodeReady: true, kernelPid: 41201, uptimeSeconds: 100);
      final app = LauncherAppController(
          platform: platform, api: _LifecycleApi(() async => current));
      addTearDown(app.dispose);
      await app.startAll();
      current = current.copyWith(
          bridgeOnline: true, bridgeLastSeenSeconds: 5, wechatOnline: true,
          bridgeWechatPid: 88, verifiedWechatAccount: 'fixture');
      await app.refreshStatus();
      expect(app.snapshot.wechatOnline, isTrue);
      await app.restartAll();

      expect(platform.bridges, hasLength(2));
      expect(platform.bridges.first.exited, isTrue);
      expect(app.bridgeOwned, isTrue);
      expect(app.snapshot.externalNode, isTrue);
      expect(app.snapshot.bridgeOnline, isFalse);
      expect(app.snapshot.wechatOnline, isFalse);
      expect(app.snapshot.verifiedWechatAccount, isEmpty);
      expect(app.snapshot.bridgeWechatPid, 0);
      await app.startAll();
      expect(platform.bridges, hasLength(2));
      current = current.copyWith(uptimeSeconds: 103, bridgeLastSeenSeconds: 0);
      await app.refreshStatus();
      expect(app.snapshot.bridgeOnline, isTrue);
      expect(app.snapshot.verifiedWechatAccount, 'fixture');

      await app.stopAll();
      expect(app.snapshot.bridgeOnline, isFalse);
      await app.restartBridge(strict: true);
      expect(platform.bridges, hasLength(3));
      expect(platform.launches, hasLength(3));
    });

    testWidgets('切到新管道后不能等待或采纳创建进程前的 HTTP 轮询', (tester) async {
      final root = Directory.systemTemp.createTempSync('wg-switch-');
      addTearDown(() => root.deleteSync());
      final old = Completer<LauncherRuntimeSnapshot>();
      late final Future<void> pending;
      late final LauncherAppController app;
      var duringSpawn = false;
      final platform = _LifecyclePlatform(
        root: root.path,
        desktopIpc: true,
        createKernel: (_) {
          duringSpawn = true;
          pending = app.refreshStatus();
          duringSpawn = false;
          return _FakeProcess(label: 'new', pidValue: 41401);
        },
        createBridge: (_) => _FakeProcess(label: 'bridge'),
      );
      final api = _LifecycleApi(() async {
        if (duringSpawn) return old.future;
        final up = platform.endpoints.isNotEmpty;
        return LauncherRuntimeSnapshot(
            nodeUp: up, nodeReady: up, kernelPid: up ? 41401 : 0);
      });
      app = LauncherAppController(platform: platform, api: api);
      addTearDown(app.dispose);

      final start = app.startAll();
      await tester.pump();
      final before = (app.snapshot.kernelPid, app.snapshot.ownedNode, app.starting);
      old.complete(const LauncherRuntimeSnapshot(
          nodeUp: true, nodeReady: true, kernelPid: 41400, bridgeOnline: true));
      await tester.pump();
      await Future.wait([pending, start]);
      expect(before, (41401, true, false));
      expect(app.snapshot.kernelPid, 41401);
      expect(app.snapshot.ownedNode, isTrue);
      expect(platform.bridges, hasLength(1));
    });

    for (final automatic in [true, false]) {
      testWidgets('主动停止使在途的${automatic ? '自动重连' : '手动重启桥接'}失效', (tester) async {
        final root = Directory.systemTemp.createTempSync('wg-reconnect-');
        addTearDown(() => root.deleteSync());
        const current = LauncherRuntimeSnapshot(
            nodeUp: true, nodeReady: true, kernelPid: 41501);
        final old = Completer<LauncherRuntimeSnapshot>();
        var blockOnce = false;
        final platform = _LifecyclePlatform(
          root: root.path,
          createKernel: (_) => throw StateError('unexpected kernel'),
          createBridge: (index) => _FakeProcess(label: 'bridge$index'),
        );
        final app = LauncherAppController(
          platform: platform,
          api: _LifecycleApi(() async {
            if (!blockOnce) return current;
            blockOnce = false;
            return old.future;
          }),
        );
        addTearDown(app.dispose);
        await app.startAll();
        blockOnce = true;
        Future<void>? manual;
        if (automatic) {
          platform.bridges.single.exitWith(7);
          await tester.pump();
          await tester.pump(const Duration(seconds: 3));
        } else {
          manual = app.restartBridge();
          await tester.pump();
        }
        expect(app.loadingStatus, isTrue);
        await app.stopAll();
        old.complete(current);
        await tester.pump();
        await manual;
        await tester.pump(const Duration(seconds: 5));
        expect(platform.bridges, hasLength(1));
        expect(app.bridgeOwned, isFalse);
        expect(app.snapshot.externalNode, isTrue);
        expect(app.statusText, contains('外部内核仍在运行'));
      });
    }

    test('数据目录身份未确认时不执行离线准备或启动第二个内核', () async {
      final root = await _createLifecycleRoot();
      final platform = _SessionPlatform(root.path);
      final api = _LifecycleApi(() async {
        final pid = platform.desktopEndpoint?.pid;
        return LauncherRuntimeSnapshot(nodeUp: pid != null, nodeReady: pid != null, kernelPid: pid ?? 0);
      })..blockedStartReason = '测试目录已由另一窗口使用';
      final app = LauncherAppController(platform: platform, api: api);
      addTearDown(app.dispose);
      await app.startAll();
      expect(platform.launches, isEmpty);
      expect(platform.memoryChecks, 0);
      expect(app.statusText, api.blockedStartReason);
      expect(app.canRetryLoopback, isFalse);

      api.blockedStartReason = null;
      platform.preparing = () async {
        api.blockedStartReason = '准备期间另一窗口已启动内核';
        await app.refreshStatus();
      };
      await app.startAll();
      expect(platform.memoryChecks, 1);
      expect(platform.launches, isEmpty);
      expect(app.statusText, api.blockedStartReason);
    });
  });

  group('控制器会话 · Linux', () {
    late _ManagedPlatform platform;
    late LauncherAppController app;
    Future<LauncherRuntimeSnapshot>? pendingPoll;
    var queries = 0;

    setUp(() async {
      platform = _ManagedPlatform((await _createLifecycleRoot()).path);
      queries = 0;
      pendingPoll = null;
      app = LauncherAppController(
        platform: platform,
        api: _LifecycleApi(() async {
          queries++;
          final poll = pendingPoll;
          pendingPoll = null;
          return poll == null ? platform.status : await poll;
        }),
      );
      addTearDown(app.dispose);
      await app.refreshStatus();
    });

    test('重开窗口首次有效响应只显示同一内核的微信等待原因', () async {
      // 已连接的原窗口也查询一次自动操作状态。新窗口只允许额外发出一次查询。
      expect(platform.statusRequests, 1);
      platform.bridgeState = 'waiting-client';
      final reopened = LauncherAppController(
        platform: platform,
        api: _LifecycleApi(() async => platform.status),
      );
      addTearDown(reopened.dispose);
      await reopened.refreshStatus();
      expect(platform.statusRequests, 2);
      expect(reopened.linuxBridgeHint, contains('安装 Linux 微信'));
      expect(reopened.snapshot.bridgeOnline, isFalse);

      platform.reportedKernel = platform.kernel + 1;
      await reopened.refreshStatus();
      expect(reopened.linuxBridgeHint, isNull);
    });

    test('内核启动后等待安装或登录微信时，不能把桥接报成就绪', () async {
      for (final state in ['waiting-client', 'waiting-login']) {
        platform.bridgeState = state;
        final before = platform.statusRequests;
        await app.startAll();
        expect(platform.statusRequests, before, reason: '启动回包中已经有同一进程的桥接状态');
        expect(app.snapshot.nodeReady, isTrue);
        expect(app.snapshot.bridgeOnline, isFalse);
        expect(
            app.statusText, contains(state == 'waiting-client' ? '安装' : '登录'));
        expect(app.statusText, isNot(contains('已就绪')));
        final hint = app.linuxBridgeHint!;
        await app.refreshStatus();
        expect(app.logs.where((line) => line.contains(hint)), hasLength(1));
      }
      platform.reportedKernel = 960;
      await app.startAll();
      expect(app.statusText, isNot(contains('登录')));
    });

    test('重开窗口后显式停止只发一次 stop-kernel，保留后台的关闭策略不变', () async {
      expect(app.runtimeOwned, isFalse);
      expect(app.snapshot.nodeReady, isTrue);
      await Future.wait([app.stopAll(), app.stopAll()]);
      expect(platform.stops, 1);
      expect(app.snapshot.nodeUp, isFalse);
      expect(app.statusText, contains('已停止'));
      await app.shutdownForExit();
      expect(platform.shutdowns, 0);
      expect(platform.stops, 1);
    });

    test('停止后内核仍在线时不报成功，也不丢失已有托管状态', () async {
      await app.startAll();
      platform.ignoreStop = true;
      await app.stopAll();
      expect(platform.stops, 1);
      expect(app.snapshot.nodeUp, isTrue);
      expect(app.statusText, isNot(contains('已停止')));
      expect(app.runtimeOwned, isTrue);
    });

    for (final restart in [true, false]) {
      test('${restart ? '重启' : '停止'}独立查询新状态，旧轮询迟到不回写', () async {
        final old = Completer<LauncherRuntimeSnapshot>();
        final before = platform.status;
        pendingPoll = old.future;
        final first = app.refreshStatus();
        final samePoll = app.refreshStatus();
        expect(queries, 2);
        final action = restart ? app.restartAll() : app.stopAll();
        await Future<void>.delayed(Duration.zero);
        final afterCommand = (queries, app.snapshot.kernelPid, app.loadingStatus);
        old.complete(before);
        await Future.wait([first, samePoll, action]);
        expect(afterCommand, (3, restart ? 152 : 0, false));
        expect(app.snapshot.kernelPid, platform.kernel);
        expect(app.snapshot.nodeReady, restart);
        expect(app.statusText, contains(restart ? '已重启' : '已停止'));
      });
    }

    test('重启后按组件 PID 核对，不能用 Supervisor 或其他内核的响应报成功', () async {
      platform.reportedKernel = 900;
      await Future.wait([app.restartAll(), app.restartAll()]);
      expect(platform.restarts, 1);
      expect(app.snapshot.kernelPid, 152);
      expect(app.statusText, isNot(contains('已重启')));
      expect(app.isBusy, isFalse);
    });

    test('桥接重启后旧心跳不能用来确认新进程在线', () async {
      await app.restartBridge();
      expect(platform.bridge, 252);
      expect(app.snapshot.bridgeOnline, isFalse);
      expect(app.statusText, contains('心跳'));
    });
  });

  test('启动等待正在进行的更新检查，强制升级时拒绝启动、重启和桥接', () async {
    final platform = _LifecyclePlatform(
        createKernel: (_) => throw StateError('unexpected kernel'));
    final c =
        LauncherAppController(platform: platform, initialVersion: '4.6.1');
    addTearDown(c.dispose);
    final pending = Completer<LauncherUpdateDecision>();
    final lookup = c.checkForUpdates(lookup: () => pending.future);
    final starting = c.startAll();
    await Future<void>.delayed(Duration.zero);
    expect(platform.kernels, isEmpty);
    pending.complete(LauncherUpdate.parse(
            '{"latest":"4.6.4","epoch":1,"force_versions":["4.6.1"]}')!
        .evaluate('4.6.1', 1));
    await lookup;
    await starting;
    expect(c.statusText, contains('请先完成更新'));
    expect(c.starting, isFalse);
    await expectLater(
        c.checkForUpdates(
            lookup: () async => throw const SocketException('offline')),
        throwsA(isA<SocketException>()));
    await c.restartAll();
    expect(c.statusText, contains('请先完成更新'));
    await c.restartBridge();
    expect(c.statusText, contains('请先完成更新'));
    expect(platform.kernels, isEmpty);
    expect(platform.bridges, isEmpty);
    await c.checkForUpdates(
        lookup: () async => LauncherUpdate.parse(
                '{"latest":"4.6.4","epoch":1,"force_versions":[]}')!
            .evaluate('4.6.1', 1));
    await c.restartBridge();
    expect(c.statusText, isNot(contains('请先完成更新')));
  });

  testWidgets('first start waits for real readiness before starting bridge',
      (tester) async {
    var ready = false;
    final kernel = _FakeProcess(label: 'kernel');
    final bridge = _FakeProcess(label: 'bridge');
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (_) => bridge,
    );
    final api = _LifecycleApi(() async => ready
        ? const LauncherRuntimeSnapshot(
            nodeUp: true,
            nodeReady: true,
            kernelPid: 42000,
          )
        : const LauncherRuntimeSnapshot());
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    expect(platform.kernels, hasLength(1));
    expect(platform.bridges, isEmpty,
        reason: 'bridge must wait for kernel readiness');

    ready = true;
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    await starting;

    expect(controller.snapshot.nodeReady, isTrue);
    expect(controller.snapshot.ownedNode, isTrue);
    expect(controller.snapshot.kernelPid, 42000);
    expect(platform.bridges, hasLength(1));
  });

  testWidgets('reconnect waits for a ready kernel instead of stale nodeUp',
      (tester) async {
    var ready = false;
    final bridge = _FakeProcess(label: 'bridge');
    final platform = _LifecyclePlatform(
      createKernel: (_) => throw StateError('must not create a kernel'),
      createBridge: (_) => bridge,
    );
    final api = _LifecycleApi(() async => ready
        ? const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: true)
        : const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: false));
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    await controller.refreshStatus();
    expect(controller.snapshot.externalNode, isTrue);
    expect(controller.snapshot.nodeReady, isFalse);

    final starting = controller.startAll();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    expect(platform.kernels, isEmpty);
    expect(platform.bridges, isEmpty);

    ready = true;
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    await starting;
    expect(platform.bridges, hasLength(1));
  });

  test('本机端口重试不带管道凭据，下一次正常启动恢复专用管道', () async {
    final root = await _createLifecycleRoot();
    final platform = _CapturePlatform(root.path, environment: const {});
    await platform.startLoopbackKernel();
    expect(platform.desktopEndpoint, isNull);
    final first = platform.launches.single;
    expect(first.arguments, contains('--desktop-loopback-once'));
    expect(first.arguments, isNot(contains('--desktop-pipe')));
    expect(first.environment?.containsKey(DesktopEndpoint.keyEnvironment),
        isFalse);
    expect(first.environment?.containsKey(DesktopEndpoint.pipeEnvironment),
        isFalse);
    await platform.startKernel();
    expect(platform.launches.last.arguments, contains('--desktop-pipe'));
    await expectLater(platform.startLoopbackKernel(), throwsStateError);
  });

  testWidgets('Windows 管道权限初始化失败时明确提示，未经选择绝不改用端口', (tester) async {
    final kernel = _FakeProcess(label: 'kernel');
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      desktopIpc: true,
    );
    final api = _LifecycleApi(() async => const LauncherRuntimeSnapshot());
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);
    final starting = controller.startAll();
    await tester.pump();
    kernel.exitWith(78);
    await tester.pump(const Duration(milliseconds: 1100));
    await starting;
    expect(platform.kernels, hasLength(1));
    expect(platform.endpoints, isEmpty);
    expect(controller.statusText, contains('管道'));
    expect(controller.statusText, contains('诊断'));
    expect(controller.canRetryLoopback, isTrue);
  });

  testWidgets(
      'early owned-kernel exit is reported without creating a duplicate',
      (tester) async {
    final kernel = _FakeProcess(label: 'kernel');
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (_) => throw StateError('bridge must not start'),
    );
    final api = _LifecycleApi(() async => const LauncherRuntimeSnapshot());
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    expect(platform.kernels, hasLength(1));
    kernel.exitWith(7);
    await tester.pump(const Duration(milliseconds: 1100));
    await tester.pump();
    await starting;

    expect(platform.kernels, hasLength(1));
    expect(platform.bridges, isEmpty);
    expect(controller.kernelOwned, isFalse);
    expect(controller.statusText, contains('退出'));
    expect(controller.canRetryLoopback, isFalse);
  });

  testWidgets(
      'kernel readiness timeout is bounded and creates only one process',
      (tester) async {
    final kernel = _FakeProcess(label: 'kernel');
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (_) => throw StateError('bridge must not start'),
    );
    final api = _LifecycleApi(() async => const LauncherRuntimeSnapshot());
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    for (var i = 0; i < 45; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pump();
    await starting;

    expect(platform.kernels, hasLength(1));
    expect(platform.bridges, isEmpty);
    expect(kernel.kills, isNotEmpty);
    expect(controller.kernelOwned, isFalse);
    expect(controller.statusText, contains('超时'));
  });

  testWidgets('manual launches clear PAUSED, automatic recovery respects it',
      (tester) async {
    final root = Directory.systemTemp.createTempSync('whale-pause-');
    addTearDown(() => root.deleteSync(recursive: true));
    final platform = _LifecyclePlatform(
      root: root.path,
      createKernel: (_) => _FakeProcess(label: 'kernel', exitOnShutdown: true),
      createBridge: (index) => _FakeProcess(label: 'bridge$index'),
    );
    final api = _LifecycleApi(() async => platform.kernels.isEmpty
        ? const LauncherRuntimeSnapshot()
        : const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: true));
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);
    final paused = File(p.join(platform.dataDirectory, 'PAUSED'));
    paused.parent.createSync(recursive: true);
    paused.writeAsStringSync('stop');
    await _settle(tester, controller.startAll());
    expect(paused.existsSync(), isFalse);
    paused.writeAsStringSync('stop');
    platform.bridges.single.exitWith(7);
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(paused.existsSync(), isTrue);
    expect(platform.bridges, hasLength(1));
    await _settle(tester, controller.restartBridge());
    expect(paused.existsSync(), isFalse);
    platform.bridges.last.exitWith(7);
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(platform.bridges, hasLength(3));
    await _settle(tester, controller.stopAll());
  });

  testWidgets('restart keeps kernel and IPC when save is not confirmed',
      (tester) async {
    final kernel = _FakeProcess(label: 'kernel', pidValue: 42101);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (_) => _FakeProcess(label: 'bridge'),
      desktopIpc: true,
    );
    final api = _LifecycleApi(() async {
      final up = platform.kernels.isNotEmpty && !kernel.exited;
      return LauncherRuntimeSnapshot(
        nodeUp: up,
        nodeReady: up,
        kernelPid: up ? kernel.pidValue : 0,
      );
    });
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);
    await _settle(tester, controller.startAll());
    final endpoint = platform.endpoints.single;
    final restart = controller.restartAll();
    await tester.pump();
    for (var i = 0; i < 17; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await restart;
    expect(kernel.kills, isEmpty);
    expect(kernel.stdinSink.closed, isFalse);
    expect(platform.kernels, hasLength(1));
    expect(platform.bridges, hasLength(1));
    expect(platform.endpoints.single, same(endpoint));
    expect(controller.kernelOwned, isTrue);
    expect(controller.statusText, contains('保存'));
    await _settle(tester, controller.stopAll(force: true));
    expect(kernel.kills, isNotEmpty);
  });

  testWidgets('local script can stop only the exact owned desktop kernel',
      (tester) async {
    final kernel =
        _FakeProcess(label: 'kernel', pidValue: 42105, exitOnShutdown: true);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (_) => _FakeProcess(label: 'bridge'),
      desktopIpc: true,
    );
    final api = _LifecycleApi(() async {
      final up = platform.kernels.isNotEmpty && !kernel.exited;
      return LauncherRuntimeSnapshot(
          nodeUp: up, nodeReady: up, kernelPid: up ? kernel.pidValue : 0);
    });
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);
    await _settle(tester, controller.startAll());
    final wrong =
        await controller.handlePhoneAction('stop-owned-kernel', {'pid': 42106});
    expect(wrong['ok'], isFalse);
    expect(controller.kernelOwned, isTrue);
    expect(controller.bridgeOwned, isTrue);
    final response =
        controller.handlePhoneAction('stop-owned-kernel', {'pid': 42105});
    await _settle(tester, response.then<void>((_) {}));
    expect((await response)['ok'], isTrue);
    expect((await response)['pid'], 42105);
    expect(controller.kernelOwned, isFalse);
    expect(kernel.kills, isEmpty);
    expect(platform.endpoints, isEmpty);
  });

  testWidgets('normal stop stops bridge before kernel stdin shutdown',
      (tester) async {
    final events = <String>[];
    final kernel = _FakeProcess(
      label: 'kernel',
      exitOnShutdown: true,
      onEvent: events.add,
    );
    final bridge = _FakeProcess(label: 'bridge', onEvent: events.add);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (_) => bridge,
    );
    var probes = 0;
    final api = _LifecycleApi(() async => probes++ == 0
        ? const LauncherRuntimeSnapshot()
        : const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: true));
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await starting;
    expect(platform.bridges, hasLength(1));

    kernel.allowPid = false;
    bridge.allowPid = false;
    events.clear();

    final stopping = controller.stopAll();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await stopping;

    expect(events, contains('kernel.stdin:shutdown'));
    final bridgeIndex = events.indexOf('bridge.kill');
    final kernelIndex = events.indexOf('kernel.stdin:shutdown');
    expect(bridgeIndex, isNonNegative);
    expect(kernelIndex, greaterThan(bridgeIndex));
    expect(controller.kernelOwned, isFalse);
  });

  testWidgets('exit stops bridge then shuts kernel through stdin',
      (tester) async {
    final events = <String>[];
    final kernel = _FakeProcess(
      label: 'kernel',
      exitOnShutdown: true,
      onEvent: events.add,
    );
    final bridge = _FakeProcess(label: 'bridge', onEvent: events.add);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (_) => bridge,
    );
    var probes = 0;
    final api = _LifecycleApi(() async => probes++ == 0
        ? const LauncherRuntimeSnapshot()
        : const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: true));
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await starting;

    kernel.allowPid = false;
    bridge.allowPid = false;
    events.clear();

    final exiting = controller.shutdownForExit();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await exiting;

    final bridgeIndex = events.indexOf('bridge.kill');
    final kernelIndex = events.indexOf('kernel.stdin:shutdown');
    expect(bridgeIndex, isNonNegative);
    expect(kernelIndex, greaterThan(bridgeIndex));
    expect(controller.kernelOwned, isFalse);
    expect(controller.bridgeOwned, isFalse);
  });

  testWidgets(
      'kernel shutdown timeout falls back to killing only owned process',
      (tester) async {
    final events = <String>[];
    final kernel = _FakeProcess(label: 'kernel', onEvent: events.add);
    final bridge = _FakeProcess(label: 'bridge', onEvent: events.add);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (_) => bridge,
    );
    var probes = 0;
    final api = _LifecycleApi(() async => probes++ == 0
        ? const LauncherRuntimeSnapshot()
        : const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: true));
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await starting;

    kernel.allowPid = false;
    bridge.allowPid = false;
    events.clear();

    final exiting = controller.shutdownForExit();
    await tester.pump();
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pump();
    await exiting;

    expect(events, contains('kernel.stdin:shutdown'));
    expect(events, contains('kernel.kill'));
    expect(
      events.indexOf('kernel.kill'),
      greaterThan(events.indexOf('kernel.stdin:shutdown')),
    );
    expect(controller.kernelOwned, isFalse);
  });

  testWidgets('stopping leaves an external kernel untouched', (tester) async {
    final platform = _LifecyclePlatform(
      createKernel: (_) => throw StateError('must not create a kernel'),
    );
    final api = _LifecycleApi(
      () async => const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: true),
    );
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    await controller.refreshStatus();
    expect(controller.snapshot.externalNode, isTrue);
    expect(controller.snapshot.ownedNode, isFalse);

    await controller.stopAll(force: true);
    expect(platform.kernels, isEmpty);
    expect(controller.snapshot.externalNode, isTrue);
    expect(controller.snapshot.nodeReady, isTrue);

    await controller.shutdownForExit();
    expect(platform.kernels, isEmpty);
  });

  test(
      'windows launches use desktop pipes, lifecycle env, absolute scripts, and data dir',
      () async {
    final root = await _createLifecycleRoot();

    final customData = p.join(root.path, 'isolated-data');
    final platform = _CapturePlatform(
      root.path,
      environment: <String, String>{
        'WHALE_DATA_HOME': customData,
        'WHALE_CONFIG_HOME': p.join(root.path, 'isolated-config'),
      },
    );
    expect(platform.dataDirectory, customData);
    expect(
      _CapturePlatform(root.path, environment: const <String, String>{})
          .dataDirectory,
      p.join(root.path, 'data'),
    );

    final kernelInfo = await platform.startKernel();
    final endpoint = platform.desktopEndpoint;
    expect(endpoint, isNotNull);
    expect(kernelInfo.desktopEndpoint, same(endpoint));
    expect(
      endpoint!.path,
      matches(RegExp(r'^\\\\\.\\pipe\\whale-[0-9a-f]{32}$')),
    );
    expect(endpoint.key, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(endpoint.pid, 42000);
    await platform.startBridge();
    expect(platform.launches, hasLength(2));

    final kernel = platform.launches[0];
    final kernelScript =
        p.normalize(p.absolute(p.join(root.path, 'server.js')));
    expect(kernel.arguments.first, kernelScript);
    expect(kernel.arguments, contains('--desktop-pipe'));
    expect(kernel.arguments, isNot(contains('--desktop-ipc')));
    expect(kernel.arguments, isNot(contains('--desktop-port-fallback')));
    expect(kernel.arguments.join(' '), isNot(contains(endpoint.path)));
    expect(kernel.arguments.join(' '), isNot(contains(endpoint.key)));
    expect(p.isAbsolute(kernel.arguments.first), isTrue);
    expect(kernel.workingDirectory, p.absolute(root.path));
    expect(kernel.environment?['WHALE_CONTROL_STDIN'], '1');
    expect(kernel.environment?['WHALE_PARENT_PID'], '$pid');
    expect(kernel.environment?[DesktopEndpoint.pipeEnvironment], endpoint.path);
    expect(kernel.environment?[DesktopEndpoint.keyEnvironment], endpoint.key);
    expect(
      kernel.environment?.containsKey(DesktopEndpoint.pidEnvironment),
      isFalse,
    );

    final bridge = platform.launches[1];
    final bridgeScript =
        p.normalize(p.absolute(p.join(root.path, 'bridge', '__main__.py')));
    for (final request in [kernel, bridge]) {
      expect(request.environment?['WHALE_DATA_HOME'], customData);
      expect(request.environment?['WHALE_CONFIG_HOME'],
          p.join(root.path, 'isolated-config'));
    }
    expect(bridge.arguments, ['-s', '-u', bridgeScript]);
    expect(p.isAbsolute(bridge.arguments.last), isTrue);
    expect(bridge.environment?['PYTHONNOUSERSITE'], '1');
    expect(kernel.environment, isNot(contains('PYTHONNOUSERSITE')));
    expect(kernel.arguments, isNot(contains('-s')));
    expect(bridge.arguments.join(' '), isNot(contains(endpoint.path)));
    expect(bridge.arguments.join(' '), isNot(contains(endpoint.key)));
    expect(bridge.environment?['WHALE_CONTROL_STDIN'], '1');
    expect(bridge.environment?['WHALE_PARENT_PID'], '$pid');
    expect(bridge.environment?[DesktopEndpoint.pipeEnvironment], endpoint.path);
    expect(bridge.environment?[DesktopEndpoint.keyEnvironment], endpoint.key);
    expect(bridge.environment?[DesktopEndpoint.pidEnvironment], '42000');
    expect(bridge.environment?['PYTHONIOENCODING'], 'utf-8');
    expect(bridge.environment?['PYTHONUTF8'], '1');

    final controller = LauncherAppController(platform: platform);
    addTearDown(controller.dispose);
    expect(controller.api.windowsDataDirectory, customData);
    expect(controller.api.baseUrl, platform.kernelBaseUrl);
    expect(controller.api.usesDesktopIpc, isFalse);
  });

  test('restarting a Windows kernel rotates the desktop pipe and key',
      () async {
    final root = await _createLifecycleRoot();
    final platform = _CapturePlatform(
      root.path,
      environment: const <String, String>{},
    );

    final first = await platform.startKernel();
    final firstEndpoint = first.desktopEndpoint!;
    await platform.clearDesktopEndpoint(firstEndpoint);
    expect(platform.desktopEndpoint, isNull);

    final second = await platform.startKernel();
    final secondEndpoint = second.desktopEndpoint!;
    expect(secondEndpoint.path, isNot(firstEndpoint.path));
    expect(secondEndpoint.key, isNot(firstEndpoint.key));
    expect(platform.desktopEndpoint, same(secondEndpoint));
    await platform.clearDesktopEndpoint(secondEndpoint);
  });

  test('explicit HTTP compatibility and external URL keep Windows on HTTP',
      () async {
    for (final environment in <Map<String, String>>[
      const <String, String>{'WHALE_DESKTOP_HTTP': '1'},
      const <String, String>{
        'WHALE_BOT_URL': 'http://127.0.0.1:9999/webhook/wechat',
      },
    ]) {
      final root = await _createLifecycleRoot();
      final platform = _CapturePlatform(
        root.path,
        environment: environment,
      );
      await platform.startKernel();
      await platform.startBridge();

      expect(platform.desktopEndpoint, isNull);
      final kernel = platform.launches[0];
      expect(kernel.arguments, isNot(contains('--desktop-pipe')));
      expect(kernel.arguments, isNot(contains('--desktop-ipc')));
      expect(kernel.arguments, contains('--desktop-port-fallback'));
      _expectDesktopEnvironmentAbsent(kernel.environment);
      _expectDesktopEnvironmentAbsent(platform.launches[1].environment);
    }
  });

  test('allowRemote keeps the Windows self-managed kernel on HTTP', () async {
    final root = await _createLifecycleRoot();
    await File(p.join(root.path, 'config.json')).writeAsString(
      jsonEncode(<String, dynamic>{
        'server': <String, dynamic>{'allowRemote': true},
      }),
    );
    final platform = _CapturePlatform(
      root.path,
      environment: const <String, String>{},
    );

    await platform.startKernel();
    await platform.startBridge();

    expect(platform.desktopEndpoint, isNull);
    final kernel = platform.launches[0];
    expect(kernel.arguments, isNot(contains('--desktop-pipe')));
    expect(kernel.arguments, contains('--desktop-port-fallback'));
    _expectDesktopEnvironmentAbsent(kernel.environment);
    _expectDesktopEnvironmentAbsent(platform.launches[1].environment);
  });

  test('default macOS keeps HTTP without explicit desktop IPC opt-in',
      () async {
    final root = await _createLifecycleRoot();
    final platform = _CapturePlatform(
      root.path,
      windows: false,
      macos: true,
      environment: const <String, String>{},
    );
    await platform.startKernel();

    expect(platform.desktopEndpoint, isNull);
    final kernel = platform.launches[0];
    expect(kernel.arguments, isNot(contains('--desktop-pipe')));
    expect(kernel.arguments, isNot(contains('--desktop-ipc')));
    expect(kernel.arguments, isNot(contains('--desktop-port-fallback')));
    _expectDesktopEnvironmentAbsent(kernel.environment);
  });

  test('macOS explicit IPC creates a private socket and cleans it on exit',
      () async {
    final root = await _createLifecycleRoot();
    final platform = _CapturePlatform(
      root.path,
      windows: false,
      macos: true,
      environment: const <String, String>{'WHALE_DESKTOP_IPC': '1'},
    );

    final kernelInfo = await platform.startKernel();
    final endpoint = kernelInfo.desktopEndpoint!;
    final privateDirectory = Directory(endpoint.privateDirectory!);
    expect(platform.desktopEndpoint, same(endpoint));
    expect(await privateDirectory.exists(), isTrue);
    expect(await privateDirectory.resolveSymbolicLinks(),
        endpoint.privateDirectory);
    expect(endpoint.path, p.join(endpoint.privateDirectory!, 'kernel.sock'));
    expect(
      utf8.encode(endpoint.path).length,
      lessThanOrEqualTo(DesktopEndpoint.maxUnixSocketBytes),
    );

    final kernel = platform.launches[0];
    expect(kernel.arguments, contains('--desktop-ipc'));
    expect(kernel.arguments, isNot(contains('--desktop-pipe')));
    expect(kernel.arguments, isNot(contains('--desktop-port-fallback')));
    expect(kernel.arguments.join(' '), isNot(contains(endpoint.path)));
    expect(kernel.arguments.join(' '), isNot(contains(endpoint.key)));
    expect(kernel.environment?[DesktopEndpoint.pipeEnvironment], endpoint.path);
    expect(kernel.environment?[DesktopEndpoint.keyEnvironment], endpoint.key);
    expect(
      kernel.environment?.containsKey(DesktopEndpoint.pidEnvironment),
      isFalse,
    );

    final clientEnvironment = endpoint.clientEnvironment;
    expect(
      clientEnvironment[DesktopEndpoint.pipeEnvironment],
      endpoint.path,
    );
    expect(clientEnvironment[DesktopEndpoint.keyEnvironment], endpoint.key);
    expect(clientEnvironment[DesktopEndpoint.pidEnvironment], '42000');

    await platform.clearDesktopEndpoint(endpoint);
    expect(platform.desktopEndpoint, isNull);
    expect(await File(endpoint.path).exists(), isFalse);
    expect(await privateDirectory.exists(), isFalse);
  });

  test('macOS IPC never probes HTTP before launch or after shutdown', () async {
    final root = await _createLifecycleRoot();
    final platform = _CapturePlatform(
      root.path,
      windows: false,
      macos: true,
      environment: const {'WHALE_DESKTOP_IPC': '1'},
    );
    final controller = LauncherAppController(platform: platform);
    addTearDown(controller.dispose);
    final resolve = controller.api.localIpcResolver;
    expect(resolve, isNotNull);
    expect(await resolve!(), isNull);
    final info = await platform.startKernel();
    final session = await resolve();
    expect(session?.path, info.desktopEndpoint!.path);
    expect(session?.pid, info.process!.pid);
    await platform.clearDesktopEndpoint();
    expect(await resolve(), isNull);
  });

  test('macOS cleanup preserves a non-empty private directory', () async {
    final root = await _createLifecycleRoot();
    final platform = _CapturePlatform(
      root.path,
      windows: false,
      macos: true,
      environment: const <String, String>{'WHALE_DESKTOP_IPC': '1'},
    );
    final kernelInfo = await platform.startKernel();
    final endpoint = kernelInfo.desktopEndpoint!;
    final privateDirectory = Directory(endpoint.privateDirectory!);
    final marker = File(p.join(privateDirectory.path, 'other-file'));
    addTearDown(() async {
      if (await privateDirectory.exists()) {
        await privateDirectory.delete(recursive: true);
      }
    });
    await marker.writeAsString('keep');
    await File(endpoint.path).writeAsString('stale socket');

    await platform.clearDesktopEndpoint(endpoint);

    expect(await File(endpoint.path).readAsString(), 'stale socket');
    expect(await marker.exists(), isTrue);
    expect(await privateDirectory.exists(), isTrue);
  });

  testWidgets('mismatched kernel pid is marked external rather than owned',
      (tester) async {
    var ready = false;
    final kernel = _FakeProcess(label: 'kernel', pidValue: 42001);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (index) => _FakeProcess(label: 'bridge$index'),
    );
    final api = _LifecycleApi(() async => ready
        ? const LauncherRuntimeSnapshot(
            nodeUp: true,
            nodeReady: true,
            kernelPid: 43002,
          )
        : const LauncherRuntimeSnapshot());
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    expect(platform.kernels, hasLength(1));
    ready = true;
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    await starting;

    expect(controller.snapshot.nodeReady, isTrue);
    expect(controller.snapshot.ownedNode, isFalse);
    expect(controller.snapshot.externalNode, isTrue);
    expect(controller.snapshot.kernelPid, 43002);
  });

  testWidgets('exited owned kernel connected to another process is external',
      (tester) async {
    var externalReady = false;
    final kernel = _FakeProcess(label: 'kernel', pidValue: 42001);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (index) => _FakeProcess(label: 'bridge$index'),
    );
    final api = _LifecycleApi(() async => externalReady
        ? const LauncherRuntimeSnapshot(
            nodeUp: true,
            nodeReady: true,
            kernelPid: 43002,
          )
        : const LauncherRuntimeSnapshot());
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    externalReady = true;
    kernel.exitWith(1);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    await starting;

    expect(controller.snapshot.nodeReady, isTrue);
    expect(controller.snapshot.ownedNode, isFalse);
    expect(controller.snapshot.externalNode, isTrue);
    expect(controller.snapshot.kernelPid, 43002);
    expect(controller.kernelOwned, isFalse);
    expect(platform.kernels, hasLength(1));

    await controller.shutdownForExit();
    expect(kernel.kills, isEmpty);
  });

  testWidgets('runtime owned kernel exit discovers an external kernel',
      (tester) async {
    var probes = 0;
    var external = false;
    final kernel = _FakeProcess(label: 'kernel', pidValue: 42001);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (index) => _FakeProcess(label: 'bridge$index'),
    );
    final api = _LifecycleApi(() async {
      if (probes++ == 0) return const LauncherRuntimeSnapshot();
      return LauncherRuntimeSnapshot(
        nodeUp: true,
        nodeReady: true,
        kernelPid: external ? 43002 : 42001,
      );
    });
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await starting;
    expect(controller.snapshot.ownedNode, isTrue);

    external = true;
    kernel.exitWith(1);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();

    expect(controller.kernelOwned, isFalse);
    expect(controller.snapshot.ownedNode, isFalse);
    expect(controller.snapshot.externalNode, isTrue);
    expect(controller.snapshot.nodeReady, isTrue);
    expect(controller.statusText, contains('外部'));
    expect(platform.bridges.single.kills, isNotEmpty);
    expect(controller.bridgeOwned, isFalse);
    await controller.startAll();
    expect(platform.bridges, hasLength(2));
    expect(platform.kernels, hasLength(1));
  });

  testWidgets('automatic bridge recovery waits for real kernel readiness',
      (tester) async {
    var ready = true;
    var probes = 0;
    final kernel = _FakeProcess(label: 'kernel', pidValue: 42001);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (index) => _FakeProcess(label: 'bridge$index'),
    );
    final api = _LifecycleApi(() async {
      if (probes++ == 0) return const LauncherRuntimeSnapshot();
      return LauncherRuntimeSnapshot(
        nodeUp: true,
        nodeReady: ready,
        kernelPid: 42001,
      );
    });
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final starting = controller.startAll();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await starting;
    expect(platform.bridges, hasLength(1));

    ready = false;
    platform.bridges.last.exitWith(7);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(platform.bridges, hasLength(1));

    ready = true;
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(platform.bridges, hasLength(2));
  });

  testWidgets('starting an owned kernel again does not create duplicates',
      (tester) async {
    var ready = true;
    var probes = 0;
    final kernel = _FakeProcess(label: 'kernel', pidValue: 42001);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (index) => _FakeProcess(label: 'bridge$index'),
    );
    final api = _LifecycleApi(() async {
      if (probes++ == 0) return const LauncherRuntimeSnapshot();
      return LauncherRuntimeSnapshot(
        nodeUp: true,
        nodeReady: ready,
        kernelPid: 42001,
      );
    });
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final first = controller.startAll();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await first;
    expect(platform.kernels, hasLength(1));
    expect(platform.bridges, hasLength(1));

    ready = false;
    final second = controller.startAll();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(platform.kernels, hasLength(1));
    expect(platform.bridges, hasLength(1));

    ready = true;
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    await second;
    expect(platform.kernels, hasLength(1));
    expect(platform.bridges, hasLength(1));
  });

  testWidgets('owned kernel adopts desktop IPC and stop clears it',
      (tester) async {
    final kernel = _FakeProcess(
      label: 'kernel',
      pidValue: 42010,
      exitOnShutdown: true,
    );
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (index) => _FakeProcess(label: 'bridge$index'),
      desktopIpc: true,
    );
    final api = _LifecycleApi(() async {
      final alive = platform.kernels.isNotEmpty && !kernel.exited;
      return LauncherRuntimeSnapshot(
        nodeUp: alive,
        nodeReady: alive,
        bridgeOnline: alive,
        kernelPid: alive ? kernel.pidValue : 0,
      );
    });
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    await _settle(tester, controller.startAll());
    expect(platform.endpoints, hasLength(1));
    expect(controller.api.usesDesktopIpc, isTrue);

    await _settle(tester, controller.stopAll());
    expect(platform.endpoints, isEmpty);
    expect(controller.api.usesDesktopIpc, isFalse);
  });

  testWidgets('restartAll rotates desktop IPC after stopping the old kernel',
      (tester) async {
    final platform = _LifecyclePlatform(
      createKernel: (index) => _FakeProcess(
        label: 'kernel$index',
        pidValue: 42020 + index,
        exitOnShutdown: true,
      ),
      createBridge: (index) => _FakeProcess(label: 'bridge$index'),
      desktopIpc: true,
    );
    final api = _LifecycleApi(() async {
      final kernel = platform.kernels.isEmpty ? null : platform.kernels.last;
      final alive = kernel != null && !kernel.exited;
      return LauncherRuntimeSnapshot(
        nodeUp: alive,
        nodeReady: alive,
        bridgeOnline: alive,
        kernelPid: alive ? kernel.pidValue : 0,
      );
    });
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    await _settle(tester, controller.startAll());
    final first = platform.endpoints.single;

    await _settle(tester, controller.restartAll());

    expect(platform.endpoints, hasLength(1));
    final second = platform.endpoints.single;
    expect(second.path, isNot(first.path));
    expect(second.key, isNot(first.key));
    expect(controller.api.usesDesktopIpc, isTrue);
  });

  testWidgets('unexpected kernel exit clears desktop IPC', (tester) async {
    final kernel = _FakeProcess(label: 'kernel', pidValue: 42030);
    final platform = _LifecyclePlatform(
      createKernel: (_) => kernel,
      createBridge: (index) => _FakeProcess(label: 'bridge$index'),
      desktopIpc: true,
    );
    final api = _LifecycleApi(() async {
      final alive = platform.kernels.isNotEmpty && !kernel.exited;
      return LauncherRuntimeSnapshot(
        nodeUp: alive,
        nodeReady: alive,
        bridgeOnline: alive,
        kernelPid: alive ? kernel.pidValue : 0,
      );
    });
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    await _settle(tester, controller.startAll());
    expect(controller.api.usesDesktopIpc, isTrue);

    kernel.exitWith(1);
    await tester.pump();
    await tester.pump();

    expect(controller.api.usesDesktopIpc, isFalse);
    expect(platform.endpoints, isEmpty);
  });

  testWidgets('external kernel clears stale desktop IPC and keeps HTTP',
      (tester) async {
    final stale = DesktopEndpoint.windows(pid: 43002);
    final api = _LifecycleApi(
      () async => const LauncherRuntimeSnapshot(
        nodeUp: true,
        nodeReady: true,
        bridgeOnline: true,
        kernelPid: 43002,
      ),
    );
    api.useDesktopIpc(path: stale.path, key: stale.key, pid: stale.pid);
    expect(api.usesDesktopIpc, isTrue);
    final platform = _LifecyclePlatform(
      createKernel: (_) => throw StateError('must not create a kernel'),
      desktopIpc: true,
    );
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    await _settle(tester, controller.startAll());

    expect(platform.kernels, isEmpty);
    expect(controller.api.usesDesktopIpc, isFalse);
    expect(controller.snapshot.externalNode, isTrue);
  });

  test('phone kernel-request delegates to the relay allowlist', () async {
    final platform = _LifecyclePlatform(
      createKernel: (_) => throw StateError('must not create a kernel'),
    );
    final api = _LifecycleApi(() async => const LauncherRuntimeSnapshot());
    final controller = LauncherAppController(platform: platform, api: api);
    addTearDown(controller.dispose);

    final denied = await controller.handlePhoneAction(
      'kernel-request',
      <String, dynamic>{'method': 'GET', 'path': '/probe/not-allowed'},
    );
    expect(denied['ok'], isFalse);
    expect(denied['code'], 'invalid_request');

    final proxied = await controller.handlePhoneAction(
      'kernel-request',
      <String, dynamic>{'method': 'GET', 'path': '/api/status'},
    );
    expect(proxied['ok'], isFalse);
    expect(proxied['code'], 'rejected');
    expect(proxied['error'], isNot('未知操作'));
  });
}
