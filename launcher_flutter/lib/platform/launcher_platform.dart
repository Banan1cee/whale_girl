import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'desktop_endpoint.dart';
import 'host_control.dart';
import 'host_platform.dart';
import 'host_platform_factory.dart';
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
  LauncherPlatform(this.rootDirectory,
      {Map<String, String>? environment, HostPlatform? hostPlatform})
      : environment = environment ?? Platform.environment,
        hostPlatform = hostPlatform ?? createHostPlatform();

  final String rootDirectory;
  final Map<String, String> environment;
  final HostPlatform hostPlatform;
  late final HostControl hostControl = HostControl(rootDirectory);
  late final LinuxRuntimeClient linuxRuntime =
      LinuxRuntimeClient(environment: environment);
  DesktopEndpoint? _desktopEndpoint;
  // macOS 运行期间使用子进程实际选定的模式，配置变更留到下次启动。
  bool? _childUsesIpc;

  DesktopEndpoint? get desktopEndpoint => _desktopEndpoint;

  late final VoiceHost voiceHost = VoiceHost(rootDirectory);
  Future<void> restartWechat(int pid) =>
      runWindowsAction(rootDirectory, wechatPid: pid);
  Future<void> openVoiceDriver() => runWindowsAction(rootDirectory);

  bool get isWindows => hostPlatform.isWindows;
  bool get isLinux => hostPlatform.isLinux;
  bool get isMacOS => hostPlatform.isMacOS;
  bool get usesManagedRuntime => hostPlatform.usesManagedRuntime;

  String get dataDirectory =>
      hostPlatform.dataDirectory(rootDirectory, environment);

  String get uiConfigPath => p.join(dataDirectory, 'launcher-ui.json');
  String get logPath => p.join(dataDirectory, 'launcher.log');
  String get kernelBaseUrl =>
      hostPlatform.kernelBaseUrl(linuxRuntime.kernelBaseUrl);

  bool get bridgeSupported => hostPlatform.bridgeSupported;
  String get bridgeEntry => hostPlatform.bridgeEntry(rootDirectory);
  String get bridgeRuntime => hostPlatform.bridgeRuntime(rootDirectory);
  String get nodeRuntime => hostPlatform.nodeRuntime(rootDirectory);

  String get _kernelScript =>
      p.normalize(p.absolute(p.join(rootDirectory, 'server.js')));

  bool get kernelAvailable => File(_kernelScript).existsSync();

  File get _runtimeConfigFile =>
      hostPlatform.runtimeConfigFile(rootDirectory, environment);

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

  Future<({String path, String key, int pid})?> Function()? get ipcResolver {
    return hostPlatform.ipcResolver(
      environment: environment,
      linuxRuntime: linuxRuntime,
      desktopEndpoint: () => _desktopEndpoint,
      desktopIpcEnabled: _childUsesIpc ?? _shouldUseDesktopIpc,
    );
  }

  bool get _requiresHttp =>
      environment['WHALE_DESKTOP_HTTP'] == '1' ||
      (environment['WHALE_BOT_URL']?.isNotEmpty ?? false) ||
      _allowRemote;

  bool get _shouldUseDesktopIpc =>
      hostPlatform.shouldUseDesktopIpc(_requiresHttp, environment);

  Future<void> clearDesktopEndpoint([DesktopEndpoint? endpoint]) async {
    final current = _desktopEndpoint;
    if (endpoint != null && !identical(current, endpoint)) return;
    _childUsesIpc = null;
    if (current == null) return;
    _desktopEndpoint = null;
    await current.dispose();
  }

  Future<void> _localTail = Future<void>.value();
  Map<String, dynamic>? _localSnapshot;
  int _localSnapshotGeneration = 0;
  // 缓存过期和保存成功后仍要记住本次会话读过的配置来源。
  String? _localConfigSource;
  DateTime _localSnapshotAt = DateTime.fromMillisecondsSinceEpoch(0);

  // 在线写入和端点切换不经过离线队列，清缓存时也要让在途快照失效。
  void invalidateLocalSnapshot() {
    _localSnapshotGeneration++;
    _localSnapshot = null;
  }

  Future<Map<String, dynamic>?> localConfiguration(String path,
      [Object? body]) {
    final result = _localTail.then((_) => _runLocalConfiguration(path, body));
    _localTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<Map<String, dynamic>?> _runLocalConfiguration(
      String path, Object? body,
      {bool retryStaleRead = true}) async {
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
    if (usesManagedRuntime) {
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
    final snapshotRead = body == null && !standalone;
    final generation = _localSnapshotGeneration;
    if (snapshotRead) {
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
          if (snapshotRead) '--track-config',
        ],
        environment: _directoryEnvironment,
        workingDirectory: rootDirectory);
    final output = process.stdout.transform(utf8.decoder).join();
    final errors = process.stderr.transform(utf8.decoder).join();
    if (body != null) {
      process.stdin.write(jsonEncode({
        'path': path,
        'body': body,
        'expectedConfigSource': _localConfigSource,
      }));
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
    if (snapshotRead && generation != _localSnapshotGeneration) {
      // 队列内只重读一次；连续切换时拒绝旧结果，也绝不重放写入。
      if (!retryStaleRead) throw StateError('本地配置已更新，请刷新后重试。');
      return _runLocalConfiguration(path, null, retryStaleRead: false);
    }
    if (!standalone && data.containsKey('configSource')) {
      final source = data.remove('configSource') as String?;
      if (_localConfigSource != null && _localConfigSource != source) {
        invalidateLocalSnapshot();
        throw StateError('原配置文件暂时不可用，请等文件恢复后重试。若已迁移配置，请重新打开鲸鲸。');
      }
      _localConfigSource ??= source;
    }
    if (body != null && data['ok'] == true) {
      invalidateLocalSnapshot();
    } else if (snapshotRead) {
      _localSnapshot = data;
      _localSnapshotAt = DateTime.now();
    }
    return body != null || standalone
        ? data
        : data[path] as Map<String, dynamic>?;
  }

  Future<Map<String, String>> readProcessIntegrity(int kernelPid) async {
    if (!isWindows) return const {};
    final script = p.join(rootDirectory, 'bridge', 'process_integrity.py');
    if (!File(script).existsSync() || !File(bridgeRuntime).existsSync()) {
      return const {};
    }
    try {
      final child = await spawnProcess(
          bridgeRuntime, ['-IB', script, '$kernelPid'],
          workingDirectory: p.absolute(rootDirectory), runInShell: false);
      final output = child.stdout.transform(utf8.decoder).join();
      final errors = child.stderr.drain<void>();
      final exit = await child.exitCode.timeout(const Duration(seconds: 3),
          onTimeout: () {
        child.kill();
        return -1;
      });
      if (exit < 0) return const {};
      await errors;
      final encoded = await output;
      if (exit != 0) return const {};
      final data = jsonDecode(encoded) as Map<String, dynamic>;
      const allowed = {'low', 'medium', 'high', 'system'};
      return {
        for (final k in ['launcher', 'kernel'])
          if (allowed.contains(data[k])) k: data[k] as String
      };
    } catch (_) {
      return const {};
    }
  }

  Future<LauncherProcessInfo> startKernel() => _spawnKernel();

  Future<LauncherProcessInfo> startLoopbackKernel() async {
    if (!isWindows || !_shouldUseDesktopIpc || _desktopEndpoint != null) {
      throw StateError('当前启动条件已改变，请重新检查内核状态。');
    }
    return _spawnKernel(loopbackOnce: true);
  }

  Future<LauncherProcessInfo> _spawnKernel({bool loopbackOnce = false}) async {
    if (usesManagedRuntime) {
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
      if (!loopbackOnce && _shouldUseDesktopIpc) {
        prepared = await hostPlatform.createDesktopEndpoint();
      }
      process = await spawnProcess(
        nodeRuntime,
        <String>[
          _kernelScript,
          '--no-browser',
          if (loopbackOnce)
            '--desktop-loopback-once'
          else if (prepared != null)
            hostPlatform.desktopIpcArgument()
          else if (hostPlatform.desktopPortFallback)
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
    _childUsesIpc = endpoint != null;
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
      environment: _directoryEnvironment,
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
    if (usesManagedRuntime) {
      throw StateError(
          'Linux 桥接由 Runtime Supervisor 管理，请使用 startLinuxRuntime。');
    }
    if (!bridgeSupported) {
      throw StateError('当前平台暂无微信桥接实现，未伪造可用状态。');
    }
    if (!File(bridgeEntry).existsSync()) {
      throw StateError('安装目录缺少微信桥接入口，桥接无法启动。');
    }
    final endpoint = _desktopEndpoint;
    final process = await spawnProcess(
      bridgeRuntime,
      <String>[if (isWindows) '-s', '-u', bridgeEntry],
      environment: <String, String>{
        ..._managedProcessEnvironment(),
        if (endpoint != null) ...endpoint.clientEnvironment,
        // 内置 Python 的 _pth 仍会处理用户 site。子进程不会自动继承 -s。
        if (isWindows) 'PYTHONNOUSERSITE': '1',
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
    if (!usesManagedRuntime) throw StateError('当前平台不使用托管运行时');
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

  Map<String, String> get _directoryEnvironment {
    if ((environment['WHALE_DATA_HOME']?.trim() ?? '').isEmpty &&
        (environment['WHALE_CONFIG_HOME']?.trim() ?? '').isEmpty) {
      return const {};
    }
    return {
      'WHALE_DATA_HOME': dataDirectory,
      'WHALE_CONFIG_HOME': _runtimeConfigFile.parent.path,
    };
  }

  Map<String, String> _managedProcessEnvironment() => <String, String>{
        ..._directoryEnvironment,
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
    await hostPlatform.openPath(path);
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
