import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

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

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LifecyclePlatform extends LauncherPlatform {
  _LifecyclePlatform({
    required this.createKernel,
    this.createBridge,
  }) : super(Directory.systemTemp.path);

  final _FakeProcess Function(int index) createKernel;
  final _FakeProcess Function(int index)? createBridge;
  final List<_FakeProcess> kernels = <_FakeProcess>[];
  final List<_FakeProcess> bridges = <_FakeProcess>[];

  @override
  bool get isWindows => true;

  @override
  bool get isLinux => false;

  @override
  bool get bridgeSupported => true;

  @override
  Future<LauncherProcessInfo> startKernel() async {
    final process = createKernel(kernels.length);
    kernels.add(process);
    return LauncherProcessInfo(process: process, label: 'kernel');
  }

  @override
  Future<LauncherProcessInfo> startBridge() async {
    final factory = createBridge;
    if (factory == null) throw StateError('unexpected bridge start');
    final process = factory(bridges.length);
    bridges.add(process);
    return LauncherProcessInfo(process: process, label: 'bridge');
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
  _CapturePlatform(super.rootDirectory, {super.environment});

  final List<_Launch> launches = <_Launch>[];

  @override
  bool get isWindows => true;

  @override
  bool get isLinux => false;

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
    return _FakeProcess(label: 'spawn-${launches.length}');
  }
}

void main() {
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

  test('windows launches use lifecycle env, absolute scripts, and data dir',
      () async {
    final root = await Directory.systemTemp.createTemp('wg-lifecycle-env-');
    addTearDown(() => root.delete(recursive: true));
    await File(p.join(root.path, 'server.js')).writeAsString('');
    await Directory(p.join(root.path, 'bridge')).create(recursive: true);
    await File(p.join(root.path, 'bridge', '__main__.py')).writeAsString('');

    final customData = p.join(root.path, 'isolated-data');
    final platform = _CapturePlatform(
      root.path,
      environment: <String, String>{'WHALE_DATA_HOME': customData},
    );
    expect(platform.dataDirectory, customData);
    expect(
      _CapturePlatform(root.path, environment: const <String, String>{})
          .dataDirectory,
      p.join(root.path, 'data'),
    );

    await platform.startKernel();
    await platform.startBridge();
    expect(platform.launches, hasLength(2));

    final kernel = platform.launches[0];
    final kernelScript =
        p.normalize(p.absolute(p.join(root.path, 'server.js')));
    expect(kernel.arguments.first, kernelScript);
    expect(kernel.arguments, contains('--desktop-port-fallback'));
    expect(p.isAbsolute(kernel.arguments.first), isTrue);
    expect(kernel.workingDirectory, p.absolute(root.path));
    expect(kernel.environment?['WHALE_CONTROL_STDIN'], '1');
    expect(kernel.environment?['WHALE_PARENT_PID'], '$pid');

    final bridge = platform.launches[1];
    final bridgeScript =
        p.normalize(p.absolute(p.join(root.path, 'bridge', '__main__.py')));
    expect(bridge.arguments[1], bridgeScript);
    expect(p.isAbsolute(bridge.arguments[1]), isTrue);
    expect(bridge.environment?['WHALE_CONTROL_STDIN'], '1');
    expect(bridge.environment?['WHALE_PARENT_PID'], '$pid');
    expect(bridge.environment?['PYTHONIOENCODING'], 'utf-8');
    expect(bridge.environment?['PYTHONUTF8'], '1');

    final controller = LauncherAppController(platform: platform);
    addTearDown(controller.dispose);
    expect(controller.api.windowsDataDirectory, customData);
    expect(controller.api.baseUrl, platform.kernelBaseUrl);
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
}
