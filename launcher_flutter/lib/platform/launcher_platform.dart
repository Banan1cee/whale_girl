import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'desktop_endpoint.dart';
import 'host_control.dart';
import 'linux_runtime_client.dart';
import 'voice_host.dart';
import 'windows_phone_actions.dart';

class LauncherProcessInfo {
  LauncherProcessInfo({
    required this.process,
    required this.label,
    this.remote = false,
    this.desktopEndpoint,
  }) {
    process?.exitCode.then((value) => exitCode = value);
  }

  LauncherProcessInfo.remote({required this.label})
      : process = null,
        remote = true,
        desktopEndpoint = null;

  final Process? process;
  final String label;
  final List<String> logLines = <String>[];
  final bool remote;
  final DesktopEndpoint? desktopEndpoint;
  bool stopping = false;
  int? exitCode;
}

class LauncherPlatform {
  LauncherPlatform(this.rootDirectory, {Map<String, String>? environment})
      : environment = environment ?? Platform.environment;

  final String rootDirectory;
  final Map<String, String> environment;
  late final HostControl hostControl = HostControl(rootDirectory);
  late final LinuxRuntimeClient linuxRuntime =
      LinuxRuntimeClient(environment: environment);
  DesktopEndpoint? _desktopEndpoint;

  DesktopEndpoint? get desktopEndpoint => _desktopEndpoint;

  late final VoiceHost voiceHost = VoiceHost(rootDirectory);
  Future<void> restartWechat(int pid) =>
      runWindowsAction(rootDirectory, wechatPid: pid);
  Future<void> openVoiceDriver() => runWindowsAction(rootDirectory);

  bool get isWindows => Platform.isWindows;
  bool get isLinux => Platform.isLinux;
  bool get isMacOS => Platform.isMacOS;
  bool get linuxRuntimeManaged => isLinux;

  String get dataDirectory {
    final configured = environment['WHALE_DATA_HOME'];
    if (configured != null && configured.isNotEmpty) return configured;
    if (!isLinux) return p.join(rootDirectory, 'data');
    final xdg = environment['XDG_DATA_HOME'];
    if (xdg != null && xdg.isNotEmpty) return p.join(xdg, 'whale-girl');
    final home = environment['HOME'];
    if (home != null && home.isNotEmpty) {
      return p.join(home, '.local', 'share', 'whale-girl');
    }
    return p.join(rootDirectory, 'data');
  }

  String get uiConfigPath => p.join(dataDirectory, 'launcher-ui.json');
  String get logPath => p.join(dataDirectory, 'launcher.log');
  String get kernelBaseUrl =>
      isLinux ? linuxRuntime.kernelBaseUrl : 'http://127.0.0.1:8787';

  bool get bridgeSupported => isWindows || isLinux;
  String get bridgeEntry => p.normalize(p.absolute(p.join(
      rootDirectory, isWindows ? 'bridge' : 'bridge_linux', '__main__.py')));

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

  String get _kernelScript =>
      p.normalize(p.absolute(p.join(rootDirectory, 'server.js')));

  bool get kernelAvailable => File(_kernelScript).existsSync();

  File get _runtimeConfigFile {
    final configHome = environment['WHALE_CONFIG_HOME']?.trim() ?? '';
    if (configHome.isNotEmpty) return File(p.join(configHome, 'config.json'));
    final dataHome = environment['WHALE_DATA_HOME']?.trim() ?? '';
    if (dataHome.isNotEmpty) {
      final xdgConfig = environment['XDG_CONFIG_HOME']?.trim() ?? '';
      final home = environment['HOME']?.trim() ??
          environment['USERPROFILE']?.trim() ??
          '';
      final configRoot = xdgConfig.isNotEmpty
          ? xdgConfig
          : (home.isNotEmpty ? p.join(home, '.config') : '');
      if (configRoot.isNotEmpty) {
        return File(p.join(configRoot, 'whale-girl', 'config.json'));
      }
    }
    return File(p.join(rootDirectory, 'data', 'config.json'));
  }

  bool get _allowRemote {
    final candidates = <File>[
      _runtimeConfigFile,
      File(p.join(rootDirectory, 'config.json')),
    ];
    for (final file in candidates) {
      if (!file.existsSync()) continue;
      try {
        var raw = file.readAsStringSync();
        if (raw.startsWith('\uFEFF')) raw = raw.substring(1);
        if (raw.trim().isEmpty) return false;
        final value = jsonDecode(raw);
        if (value is! Map) return false;
        final server = value['server'];
        return server is Map && server['allowRemote'] == true;
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  // macOS 没有外部内核发现协议，启动前和退出后都必须保持离线。
  // 启动器和内核在本次启动器会话内使用同一选择。
  late final bool _macIpc = isMacOS &&
      environment['WHALE_DESKTOP_IPC'] == '1' &&
      !_requiresHttp;

  Future<({String path, String key, int pid})?> Function()? get ipcResolver {
    if (linuxRuntimeManaged && environment['WHALE_DESKTOP_IPC'] == '1') {
      return linuxRuntime.kernelEndpoint;
    }
    if (!_macIpc) return null;
    return () async {
      final current = _desktopEndpoint;
      if (current == null) return null;
      return (path: current.path, key: current.key, pid: current.pid);
    };
  }

  bool get _requiresHttp =>
      environment['WHALE_DESKTOP_HTTP'] == '1' ||
      (environment['WHALE_BOT_URL']?.isNotEmpty ?? false) ||
      _allowRemote;

  bool get _shouldUseDesktopIpc {
    if (isWindows) return !_requiresHttp;
    return _macIpc;
  }

  Future<void> clearDesktopEndpoint([DesktopEndpoint? endpoint]) async {
    final current = _desktopEndpoint;
    if (current == null) return;
    if (endpoint != null && !identical(current, endpoint)) return;
    _desktopEndpoint = null;
    await current.dispose();
  }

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
    final script = path == '/api/stickers/status'
        ? 'launcher_flutter/scripts/local-stickers.cjs'
        : 'src/services/launcherSnapshot.js';
    if (!File(p.join(rootDirectory, script)).existsSync()) {
      throw StateError('安装目录缺少本地配置脚本，请使用完整启动器目录。');
    }
    final process = await Process.start(
        nodeRuntime,
        [
          script,
          if (path == '/api/wechat/accounts') '--accounts',
          if (body != null) '--save',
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
    await clearDesktopEndpoint();
    DesktopEndpoint? prepared;
    late final Process process;
    try {
      if (_shouldUseDesktopIpc) {
        prepared =
            isMacOS ? await DesktopEndpoint.macos() : DesktopEndpoint.windows();
      }
      process = await spawnProcess(
        nodeRuntime,
        <String>[
          _kernelScript,
          '--no-browser',
          if (prepared != null)
            isMacOS
                ? DesktopEndpoint.macosArgument
                : DesktopEndpoint.windowsArgument
          else if (isWindows)
            '--desktop-port-fallback',
        ],
        workingDirectory: p.absolute(rootDirectory),
        environment: <String, String>{
          ..._managedProcessEnvironment(),
          if (prepared != null) ...prepared.kernelEnvironment,
        },
        runInShell: false,
      );
    } catch (_) {
      await prepared?.dispose();
      rethrow;
    }
    final endpoint = prepared?.withPid(process.pid);
    _desktopEndpoint = endpoint;
    final info = LauncherProcessInfo(
      process: process,
      label: '内核',
      desktopEndpoint: endpoint,
    );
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
    final endpoint = _desktopEndpoint;
    final process = await spawnProcess(
      bridgeRuntime,
      <String>['-u', bridgeEntry],
      environment: <String, String>{
        ..._managedProcessEnvironment(),
        if (endpoint != null) ...endpoint.clientEnvironment,
        'PYTHONIOENCODING': 'utf-8',
        'PYTHONUTF8': '1',
      },
      workingDirectory: p.absolute(rootDirectory),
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

  Map<String, String> _managedProcessEnvironment() => <String, String>{
        'WHALE_CONTROL_STDIN': '1',
        'WHALE_PARENT_PID': '$pid',
      };

  Future<Process> spawnProcess(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
    String? workingDirectory,
    bool runInShell = false,
  }) {
    return Process.start(
      executable,
      arguments,
      environment: environment,
      workingDirectory: workingDirectory,
      runInShell: runInShell,
      includeParentEnvironment: true,
    );
  }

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
