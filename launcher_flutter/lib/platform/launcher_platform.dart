import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'host_control.dart';
import 'linux_runtime_client.dart';
import 'voice_host.dart';
import 'windows_phone_actions.dart';

class LauncherProcessInfo {
  LauncherProcessInfo({
    required this.process,
    required this.label,
    this.remote = false,
  }) {
    process?.exitCode.then((value) => exitCode = value);
  }

  LauncherProcessInfo.remote({required this.label})
      : process = null,
        remote = true;

  final Process? process;
  final String label;
  final List<String> logLines = <String>[];
  final bool remote;
  bool stopping = false;
  int? exitCode;
}

class LauncherPlatform {
  LauncherPlatform(this.rootDirectory);

  final String rootDirectory;
  late final HostControl hostControl = HostControl(rootDirectory);
  late final LinuxRuntimeClient linuxRuntime = LinuxRuntimeClient();

  late final VoiceHost voiceHost = VoiceHost(rootDirectory);
  Future<void> restartWechat(int pid) =>
      runWindowsAction(rootDirectory, wechatPid: pid);
  Future<void> openVoiceDriver() => runWindowsAction(rootDirectory);

  bool get isWindows => Platform.isWindows;
  bool get isLinux => Platform.isLinux;
  bool get isMacOS => Platform.isMacOS;
  bool get linuxRuntimeManaged => isLinux;

  String get dataDirectory {
    if (!isLinux) return p.join(rootDirectory, 'data');
    final configured = Platform.environment['WHALE_DATA_HOME'];
    if (configured != null && configured.isNotEmpty) return configured;
    final xdg = Platform.environment['XDG_DATA_HOME'];
    if (xdg != null && xdg.isNotEmpty) return p.join(xdg, 'whale-girl');
    final home = Platform.environment['HOME'];
    if (home != null && home.isNotEmpty) {
      return p.join(home, '.local', 'share', 'whale-girl');
    }
    return p.join(rootDirectory, 'data');
  }

  // 内核启动后写入实际监听端口。未启动时使用安装目录下的配置。
  int kernelPort() {
    int? parsePort(Object? value) {
      final text = '$value'.trim();
      if (!RegExp(r'^[0-9]{1,5}$').hasMatch(text)) return null;
      final port = int.parse(text);
      return port > 0 && port <= 65535 ? port : null;
    }

    final runtime = File(p.join(dataDirectory, 'server-port.txt'));
    try {
      if (runtime.existsSync() && runtime.lengthSync() <= 32) {
        final port = parsePort(runtime.readAsStringSync());
        if (port != null) return port;
      }
    } on FileSystemException {
      // 文件可能正在被内核替换。
    } on FormatException {
      // 无效的端口文件不影响读取配置。
    }
    // 与内核的 configPath 保持一致，升级后根目录可能还留有旧配置。
    final current = File(p.join(dataDirectory, 'config.json'));
    final config = current.existsSync()
        ? current
        : File(p.join(rootDirectory, 'config.json'));
    try {
      if (config.existsSync()) {
        final data = jsonDecode(config.readAsStringSync());
        if (data is Map && data['server'] is Map) {
          return parsePort(data['server']['port']) ?? 8787;
        }
      }
    } on FileSystemException {
      return 8787;
    } on FormatException {
      return 8787;
    }
    return 8787;
  }

  String get uiConfigPath => p.join(dataDirectory, 'launcher-ui.json');
  String get logPath => p.join(dataDirectory, 'launcher.log');
  String get kernelBaseUrl =>
      isLinux ? linuxRuntime.kernelBaseUrl : 'http://127.0.0.1:8787';

  bool get bridgeSupported => isWindows || isLinux;
  String get bridgeEntry => isWindows
      ? p.join(rootDirectory, 'bridge', '__main__.py')
      : p.join(rootDirectory, 'bridge_linux', '__main__.py');

  String get bridgeRuntime {
    if (isWindows) {
      return p.join(rootDirectory, 'runtime', 'python', 'python.exe');
    }
    return 'python3';
  }

  String get nodeRuntime {
    final bundled =
        p.join(rootDirectory, 'runtime', isWindows ? 'node.exe' : 'node');
    return File(bundled).existsSync() ? bundled : 'node';
  }

  bool get kernelAvailable =>
      File(p.join(rootDirectory, 'server.js')).existsSync();

  Future<void> _localTail = Future<void>.value();
  Map<String, dynamic>? _localSnapshot;
  DateTime _localSnapshotAt = DateTime.fromMillisecondsSinceEpoch(0);
  Future<Map<String, dynamic>?> localConfiguration(String path,
      [Object? body]) {
    final result = _localTail.then((_) => _runLocalConfiguration(path, body));
    _localTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<Map<String, dynamic>?> _runLocalConfiguration(
      String path, Object? body) async {
    const reads = {
      '/api/wechat/accounts',
      '/api/config',
      '/api/settings',
      '/api/persona',
      '/api/persona/presets',
      '/api/features',
      '/api/reminders',
      '/api/diary',
      '/api/moments/settings',
      '/api/moments/publish-settings',
      '/api/stickers/status'
    };
    const writes = {
      '/api/wechat/account',
      '/api/config',
      '/api/config/reset',
      '/api/config/clear-secrets',
      '/api/settings',
      '/api/persona',
      '/api/persona/preset/save',
      '/api/persona/preset/delete',
      '/api/persona/preset/rename',
      '/api/persona/preset/reset-market',
      '/api/persona/export',
      '/api/persona/preset',
      '/api/features',
      '/api/moments/settings',
      '/api/moments/publish-settings'
    };
    if (!(body == null ? reads : writes).contains(path)) return null;
    if (!isWindows && path == '/api/wechat/accounts') return null;
    if (isLinux) {
      return linuxRuntime.request(
        body == null ? 'config-read' : 'config-save',
        <String, dynamic>{
          'path': path,
          if (body != null) 'body': body,
        },
      );
    }
    final standalone =
        path == '/api/stickers/status' || path == '/api/wechat/accounts';
    if (body == null && !standalone) {
      final cached = _localSnapshot;
      if (cached != null &&
          DateTime.now().difference(_localSnapshotAt) <
              const Duration(seconds: 10)) {
        return cached[path] is Map<String, dynamic>
            ? Map<String, dynamic>.from(cached[path] as Map<String, dynamic>)
            : null;
      }
    }
    final process = await Process.start(
        nodeRuntime,
        [
          path == '/api/stickers/status'
              ? 'launcher_flutter/scripts/local-stickers.cjs'
              : 'src/services/launcherSnapshot.js',
          if (path == '/api/wechat/accounts') '--accounts',
          if (body != null) '--save'
        ],
        workingDirectory: rootDirectory);
    final output = process.stdout.transform(utf8.decoder).join();
    final errors = process.stderr.transform(utf8.decoder).join();
    if (body != null) {
      process.stdin.write(jsonEncode({'path': path, 'body': body}));
    }
    await process.stdin.close();
    final code = await process.exitCode.timeout(const Duration(seconds: 10),
        onTimeout: () {
      process.kill();
      throw TimeoutException('读取本地配置超时');
    });
    if (code != 0) {
      await errors;
      throw StateError('本地配置读取失败，请检查 JSON 格式、Node 运行时及目录权限。');
    }
    await errors;
    final data = jsonDecode(await output) as Map<String, dynamic>;
    if (body != null && data['ok'] == true) {
      _localSnapshot = null;
    } else if (body == null && !standalone) {
      _localSnapshot = data;
      _localSnapshotAt = DateTime.now();
    }
    return body != null || standalone
        ? data
        : data[path] as Map<String, dynamic>?;
  }

  Future<LauncherProcessInfo> startKernel() async {
    if (isLinux) {
      throw StateError(
          'Linux 内核由 Runtime Supervisor 管理，请使用 startLinuxRuntime。');
    }
    if (!kernelAvailable) {
      throw StateError('安装目录缺少 server.js，请使用完整启动器目录。');
    }
    final process = await Process.start(
      nodeRuntime,
      const <String>['server.js', '--no-browser'],
      workingDirectory: rootDirectory,
      runInShell: false,
    );
    final info = LauncherProcessInfo(process: process, label: '内核');
    _pipe(process.stdout, info, 'I');
    _pipe(process.stderr, info, 'E');
    return info;
  }

  Future<Map<String, dynamic>> memoryUpgradeStatus() => _runMemoryTool(
      p.join(rootDirectory, 'scripts', 'migrate', 'upgrade-maintenance.js'),
      'status');

  Future<Map<String, dynamic>> runAutoMemoryUpgrade() => _runMemoryTool(
      p.join(rootDirectory, 'scripts', 'migrate-memory.js'), '--auto-upgrade');

  Future<Map<String, dynamic>> _runMemoryTool(
      String script, String operation) async {
    if (!File(script).existsSync()) {
      throw StateError('安装目录缺少记忆转换工具，请重新安装完整版本。');
    }
    final process = await Process.start(
      nodeRuntime,
      <String>[
        script,
        operation,
        '--json',
        '--data',
        dataDirectory,
      ],
      workingDirectory: rootDirectory,
      runInShell: false,
    );
    final output = process.stdout.transform(utf8.decoder).join();
    final errors = process.stderr.transform(utf8.decoder).join();
    final code = await process.exitCode.timeout(
      const Duration(minutes: 10),
      onTimeout: () {
        process.kill();
        throw TimeoutException('记忆转换超过 10 分钟，已终止，请检查备份后重试。');
      },
    );
    // 工具把失败状态写入 JSON，不能只看 stderr，也不向手机端转发本机路径。
    await errors;
    final raw = (await output).trim();
    final decoded = raw.isEmpty ? null : jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('记忆转换工具返回无效结果。');
    }
    if (code != 0 || decoded['ok'] != true) {
      throw StateError(switch (decoded['status']) {
        'busy' => '记忆目录被占用，请关闭其他鲸鲸后重试。',
        'backup_failed' => '记忆备份校验失败，请检查磁盘空间、权限和备份。',
        'future' => '记忆来自更高版本，请更新鲸鲸。',
        'cleanup_pending' => '记忆转换尚未完成，请保留备份并重试。',
        _ => '记忆检查或转换失败，请检查数据目录和备份。',
      });
    }
    return decoded;
  }

  Future<LauncherProcessInfo> startBridge() async {
    if (isLinux) {
      throw StateError(
          'Linux 桥接由 Runtime Supervisor 管理，请使用 startLinuxRuntime。');
    }
    if (isMacOS) {
      throw StateError('macOS 暂无成熟的微信桥接实现，未伪造可用状态。');
    }
    if (!File(bridgeEntry).existsSync()) {
      throw StateError(
          '安装目录缺少 ${isWindows ? 'bridge' : 'bridge_linux'}，桥接无法启动。');
    }
    final process = await Process.start(
      bridgeRuntime,
      <String>['-u', bridgeEntry],
      environment: const {'PYTHONIOENCODING': 'utf-8', 'PYTHONUTF8': '1'},
      workingDirectory: rootDirectory,
      runInShell: false,
    );
    final info = LauncherProcessInfo(process: process, label: '桥接');
    _pipe(process.stdout, info, 'B');
    _pipe(process.stderr, info, 'E');
    return info;
  }

  Future<LauncherProcessInfo> startLinuxRuntime() async {
    if (!isLinux) throw StateError('当前平台不是 Linux');
    await linuxRuntime.start(root: rootDirectory);
    return LauncherProcessInfo.remote(label: 'Linux runtime');
  }

  Future<Map<String, dynamic>> stopLinuxRuntime() => linuxRuntime.stop();
  Future<Map<String, dynamic>> shutdownLinuxRuntime() =>
      linuxRuntime.shutdown();
  Future<Map<String, dynamic>> restartLinuxKernel() =>
      linuxRuntime.restartKernel();
  Future<Map<String, dynamic>> restartLinuxBridge() =>
      linuxRuntime.restartBridge();
  Future<Map<String, dynamic>> linuxRuntimeStatus() => linuxRuntime.status();
  Future<Map<String, dynamic>> linuxRuntimeDiagnostics() =>
      linuxRuntime.diagnostics();
  Future<Map<String, dynamic>> linuxRuntimeLogs({
    String component = 'bridge',
    int lines = 200,
  }) =>
      linuxRuntime.logs(component: component, lines: lines);
  Future<String> linuxCloseAction() => linuxRuntime.closeAction();

  void _pipe(Stream<List<int>> stream, LauncherProcessInfo info, String level) {
    stream
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
      final stamp = DateTime.now().toIso8601String().substring(11, 19);
      info.logLines.add('$stamp  $level  $line');
      if (info.logLines.length > 2000) info.logLines.removeAt(0);
    });
  }

  Future<void> openPath(String path) async {
    if (isWindows) {
      await Process.start('explorer.exe', <String>[path],
          mode: ProcessStartMode.detached);
    } else if (isMacOS) {
      await Process.start('open', <String>[path],
          mode: ProcessStartMode.detached);
    } else {
      await Process.start('xdg-open', <String>[path],
          mode: ProcessStartMode.detached);
    }
  }

  static Future<String> findRoot({String? start}) async {
    final candidates = <String>{
      if (start != null) start,
      if (!Platform.environment.containsKey('FLUTTER_TEST'))
        p.dirname(Platform.resolvedExecutable),
      Directory.current.path,
    };
    for (final candidate in candidates) {
      var current = Directory(p.normalize(candidate));
      for (var depth = 0; depth < 10; depth++) {
        final server = File(p.join(current.path, 'server.js')).existsSync();
        final installed =
            File(p.join(current.path, '.whale-installed.json')).existsSync();
        final checkout = Directory(p.join(current.path, 'launcher'))
                .existsSync() ||
            Directory(p.join(current.path, 'launcher_flutter')).existsSync();
        if (server && (installed || checkout)) {
          return current.path;
        }
        if (File(p.join(current.path, 'data', 'launcher-ui.json'))
            .existsSync()) {
          return current.path;
        }
        final parent = current.parent;
        if (parent.path == current.path) break;
        current = parent;
      }
    }
    return p.normalize(start ?? Directory.current.path);
  }
}
