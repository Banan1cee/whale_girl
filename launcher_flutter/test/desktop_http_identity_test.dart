import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/platform/host_platform.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/platform/linux_host_platform.dart';
import 'package:whale_launcher/platform/macos_host_platform.dart';

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port == 8787 ? _freePort() : port;
}

class _IsolatedDesktop extends LauncherPlatform {
  _IsolatedDesktop(String home, HostPlatform host,
      {bool ipc = false, bool configOnly = false})
      : super(Directory.current.parent.path, hostPlatform: host, environment: {
          for (final key in [
            'HOME',
            'USERPROFILE',
            'APPDATA',
            'LOCALAPPDATA',
            'XDG_DATA_HOME',
            'XDG_CONFIG_HOME',
            'XDG_STATE_HOME',
            'XDG_CACHE_HOME',
            'XDG_RUNTIME_DIR',
            if (!configOnly) 'WHALE_DATA_HOME',
            'WHALE_CONFIG_HOME',
            'WHALE_RUNTIME_HOME',
            'TEMP',
            'TMP',
            'TMPDIR',
          ])
            key: home,
          if (ipc) 'WHALE_DESKTOP_IPC': '1',
        });

  Process? child;
  LauncherProcessInfo? info;
  int offlineWrites = 0;

  // 不允许离线配置脚本、Supervisor 或微信桥接接管请求。
  @override
  Future<Map<String, dynamic>?> localConfiguration(String path,
      [Object? body]) async {
    if (body != null) offlineWrites++;
    return null;
  }

  @override
  Future<LauncherProcessInfo> startKernel() async {
    final result = await super.startKernel();
    info = result;
    return result;
  }

  @override
  Future<Process> spawnProcess(String executable, List<String> arguments,
      {Map<String, String>? environment,
      String? workingDirectory,
      bool runInShell = false}) async {
    expect(child, isNull);
    expect(executable, nodeRuntime);
    expect(arguments, [p.join(rootDirectory, 'server.js'), '--no-browser']);
    final process = await Process.start(executable, arguments,
        workingDirectory: workingDirectory,
        includeParentEnvironment: false,
        environment: {
          'PATH': Platform.environment['PATH'] ?? '',
          if (Platform.isWindows)
            'SystemRoot': Platform.environment['SystemRoot']!,
          ...?environment,
          ...this.environment,
        });
    child = process;
    return process;
  }
}

class _Desktop {
  _Desktop(this.home, this.port, {bool ipc = false, bool configOnly = false})
      : platform = _IsolatedDesktop(home.path, MacOSHostPlatform(),
            ipc: ipc, configOnly: configOnly);

  final Directory home;
  final int port;
  final _IsolatedDesktop platform;
  late final app = LauncherAppController(platform: platform);
  File get config => File(p.join(home.path, 'config.json'));
  File get published => File(p.join(platform.dataDirectory, 'server-port.txt'));
  File get lock => File(p.join(platform.dataDirectory, '.data.lock'));

  static Future<_Desktop> open(int port,
      {bool ipc = false, bool configOnly = false}) async {
    final home = await Directory.systemTemp.createTemp('wg-http-identity-');
    addTearDown(() => home.delete(recursive: true));
    final desktop = _Desktop(home, port, ipc: ipc, configOnly: configOnly);
    final expected = configOnly ? p.join(home.path, 'whale-girl') : home.path;
    expect(desktop.platform.dataDirectory, expected);
    await Directory(expected).create(recursive: true);
    await desktop.configure();
    await File(p.join(expected, 'settings.json'))
        .writeAsString(jsonEncode({'mock': true, 'provider': 'deepseek'}));
    addTearDown(desktop.dispose);
    // 在用户改配置前构造控制器，捕获窗口打开时的实际传输选择。
    expect(desktop.app.api.localIpcResolver != null, ipc);
    return desktop;
  }

  Future<void> configure({bool allowRemote = false}) async {
    await config.writeAsString(jsonEncode({
      'server': {'host': '127.0.0.1', 'port': port, 'allowRemote': allowRemote},
      'linux': {
        'ports': {'kernel': port}
      },
      'env': {'autoDetect': false},
      'deepseek': {'mock': true},
      'watchConfig': false,
      'reminder': {'enabled': false, 'maxPerDay': 7},
    }));
  }

  Future<int> diskLimit() async =>
      jsonDecode(await config.readAsString())['reminder']['maxPerDay'] as int;

  Future<void> start() async {
    await app.startAll();
    expect(app.snapshot.nodeReady, isTrue, reason: app.statusText);
    expect(app.kernelOwned, isTrue);
    expect(app.snapshot.ownedNode, isTrue);
    expect(app.snapshot.kernelPid, platform.child!.pid);
    expect(app.snapshot.mock, isTrue);
    expect(app.api.usesDesktopIpc, isFalse);
    expect(app.api.endpointVerified, isTrue);
    expect(app.api.discoveredPort, port);
    expect(int.parse((await published.readAsString()).trim()), port);
    final owner = jsonDecode(await lock.readAsString());
    expect(owner['pid'], platform.child!.pid);
    expect(owner['transport'], 'http');
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      final request =
          await client.getUrl(Uri.http('127.0.0.1:$port', '/healthz'));
      request.followRedirects = false;
      final response = await request.close();
      final health = jsonDecode(await utf8.decoder.bind(response).join());
      expect(response.statusCode, 200);
      expect(health['pid'], platform.child!.pid);
    } finally {
      client.close(force: true);
    }
  }

  Future<void> stop() async {
    await app.stopAll();
    expect(
        await platform.child!.exitCode.timeout(const Duration(seconds: 4)), 0);
    expect(app.kernelOwned, isFalse);
    expect(app.snapshot.nodeUp, isFalse);
    expect(await lock.exists(), isFalse);
    expect(await published.exists(), isFalse);
  }

  Future<void> dispose() async {
    try {
      if (app.kernelOwned) await app.stopAll();
    } finally {
      app.dispose();
      final child = platform.child;
      if (child != null) {
        try {
          await child.stdin.close();
        } on IOException {
          // 端口冲突的子进程可能已经退出。
        }
        try {
          await child.exitCode.timeout(const Duration(seconds: 5));
        } on TimeoutException {
          child.kill(ProcessSignal.sigkill);
          await child.exitCode.timeout(const Duration(seconds: 3));
        }
      }
    }
  }
}

Future<void> _checkCollision(HostPlatform host) async {
  final port = await _freePort();
  final a = await _Desktop.open(port);
  final b = await _Desktop.open(port);
  await a.start();
  // 模拟上一次退出遗留的端口文件，不能把同端口的 A 当成 B。
  await b.published.writeAsString('$port');
  await b.app.startAll();
  expect(b.app.snapshot.nodeUp, isFalse, reason: b.app.statusText);
  expect(b.app.kernelOwned, isFalse);
  expect(b.platform.child, isNotNull, reason: b.app.statusText);
  expect(
      await b.platform.child!.exitCode.timeout(const Duration(seconds: 5)), 1);
  expect(b.platform.info!.logLines.join('\n'), contains('EADDRINUSE'));
  expect(await b.lock.exists(), isFalse);
  expect(await b.published.readAsString(), '$port');

  // 两端都用真实宿主适配器做 HTTP 发现。Linux 只连内核，不启动 Supervisor。
  LauncherAppController attach(_Desktop desktop) {
    final platform = _IsolatedDesktop(desktop.home.path, host);
    final controller = LauncherAppController(platform: platform);
    addTearDown(controller.dispose);
    return controller;
  }

  final first = attach(a);
  final second = attach(b);
  await second.refreshStatus();
  expect(second.snapshot.nodeUp, isFalse);
  expect(await second.savePatch({'reminder.maxPerDay': 11}), isFalse);
  expect(await a.diskLimit(), 7);
  expect(await b.diskLimit(), 7);

  // 即使 PID 已被复用，旧实例标识也不能通过当前端口的健康校验。
  await b.lock.writeAsString(jsonEncode({
    'purpose': 'server',
    'transport': 'http',
    'pid': a.platform.child!.pid,
    'instanceId': '00000000000000000000000000000000',
  }));
  final before = (second.platform as _IsolatedDesktop).offlineWrites;
  await second.refreshStatus();
  expect(second.snapshot.nodeUp, isFalse);
  expect(second.api.blockedStartReason, isNotNull);
  expect(second.api.endpointVerified, isFalse);
  expect(await second.savePatch({'reminder.maxPerDay': 12}), isFalse);
  expect((second.platform as _IsolatedDesktop).offlineWrites, before);
  expect(await a.diskLimit(), 7);
  expect(await b.diskLimit(), 7);

  await first.refreshStatus();
  expect(first.snapshot.nodeReady, isTrue, reason: first.snapshot.error);
  expect(first.snapshot.kernelPid, a.platform.child!.pid);
  expect(first.api.discoveredPort, port);
  expect(await first.savePatch({'reminder.maxPerDay': 8}), isTrue,
      reason: first.statusText);
  expect((await first.api.config())['config']['reminder']['maxPerDay'], 8);
  expect(await a.diskLimit(), 8);
  expect(await b.diskLimit(), 7);
  expect((first.platform as _IsolatedDesktop).offlineWrites, 0);
  await a.stop();
}

void main() {
  const timeout = Timeout(Duration(seconds: 65));
  group('桌面 HTTP 内核身份', () {
    test('只指定配置目录时，在 XDG 数据目录发现实际内核并正常保存和停机', () async {
      final desktop = await _Desktop.open(await _freePort(), configOnly: true);
      await desktop.start();
      expect(await desktop.app.savePatch({'reminder.maxPerDay': 13}), isTrue);
      expect(await desktop.diskLimit(), 13);
      expect(
          File(p.join(desktop.home.path, '.data.lock')).existsSync(), isFalse);
      await desktop.stop();
    }, timeout: timeout);
    for (final ipc in [false, true]) {
      test(ipc ? 'macOS 打开窗口后从 IPC 切换 HTTP 再启动' : 'macOS 自定义 HTTP 回环端口',
          () async {
        final desktop = await _Desktop.open(await _freePort(), ipc: ipc);
        if (ipc) {
          await desktop.configure(allowRemote: true);
          expect(desktop.app.api.localIpcResolver, isNull);
        }
        await desktop.start();
        await desktop.stop();
      }, timeout: timeout);
    }
    test('Linux 同端口的 B 无法改 A，A 可写入和读回',
        () => _checkCollision(LinuxHostPlatform()),
        timeout: timeout);
    test('macOS 同端口的 B 无法改 A，A 可写入和读回',
        () => _checkCollision(MacOSHostPlatform()),
        timeout: timeout);
  }, skip: Platform.environment['WHALE_TEST_DESKTOP_KERNEL'] != '1');
}
