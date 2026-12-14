import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'launcher_version.dart';
import '../data/api/launcher_api.dart';
import '../data/config/launcher_ui_config.dart';
import '../data/plugins/plugin_market_service.dart';
import '../data/theme/launcher_executable_theme.dart';
import '../data/theme/launcher_theme_package.dart';
import '../platform/launcher_platform.dart';
import '../platform/phone_control.dart';

enum LauncherPage {
  status('状态', '工作台'),
  persona('人设', '工作台'),
  stickers('表情包', '工作台'),
  voice('语音发送', '工作台'),
  moments('朋友圈', '工作台'),
  reminders('主动与提醒', '工作台'),
  bridge('微信桥接', '连接'),
  diagnostics('诊断', '连接'),
  plugins('插件市场', '系统'),
  settings('设置', '系统');

  const LauncherPage(this.label, this.group);
  final String label;
  final String group;
}

class LauncherAppController extends ChangeNotifier {
  LauncherAppController({
    required this.platform,
    LauncherApi? api,
    PluginMarketService? pluginMarket,
    LauncherUiConfig? initialConfig,
    String initialVersion = '',
  })  : api = api ??
            LauncherApi(
              baseUrl: platform.kernelBaseUrl,
              localRead: (path) => platform.localConfiguration(path),
              localWrite: (path, body) =>
                  platform.localConfiguration(path, body),
            ),
        pluginMarket = pluginMarket ??
            PluginMarketService(
              rootDirectory: platform.rootDirectory,
              dataDirectory: platform.dataDirectory,
            ),
        _config = initialConfig ?? const LauncherUiConfig(),
        version = initialVersion;

  final LauncherPlatform platform;
  final LauncherApi api;
  final PluginMarketService pluginMarket;
  LauncherUiConfig _config;
  LauncherThemePackage? activeTheme;
  LauncherExecutableTheme? activeExecutableTheme;
  String activeThemePluginId = '';
  LauncherRuntimeSnapshot snapshot = const LauncherRuntimeSnapshot();
  LauncherPage page = LauncherPage.status;
  bool compactSidebar = false;
  Future<void>? _initialStatus;
  bool _disposed = false;
  bool loadingStatus = false;
  bool shuttingDown = false;
  bool starting = false;
  bool logPaused = false;
  String statusText = '启动器就绪';
  String version;
  List<String> logs = <String>[];
  LauncherProcessInfo? _kernel;
  LauncherProcessInfo? _bridge;
  LauncherProcessInfo? _runtime;
  PhoneControl? _phoneControl;
  bool phoneControlReady = false;
  Timer? _pollTimer;
  Timer? _logTimer;

  LauncherUiConfig get config => _config;
  bool get kernelOwned => _kernel != null && _kernel!.exitCode == null;
  bool get bridgeOwned => _bridge != null && _bridge!.exitCode == null;
  bool get runtimeOwned => _runtime != null && _runtime!.exitCode == null;
  bool get isBusy => starting || shuttingDown;

  Future<void> initialize() async {
    final (installedVersion, savedConfig) = await (
      readLauncherVersion(platform.rootDirectory),
      LauncherUiConfigStore(platform.uiConfigPath).load(),
    ).wait;
    version = installedVersion;
    _config = savedConfig;
    try {
      await platform.hostControl.restore();
    } catch (error) {
      _appendLog('W', '主机电源配置恢复失败：$error');
    }
    final theme = LauncherThemeStore(platform.dataDirectory).loadSelection();
    activeTheme = null;
    activeThemePluginId = '';
    if (theme != null) {
      try {
        validateThemeAgainstPalette(theme.package);
        activeTheme = theme.package;
        activeThemePluginId = theme.pluginId;
        if (theme.package.runtime.isNotEmpty) {
          final installed = (await pluginMarket.listInstalled())
              .where((item) => item.id == theme.pluginId);
          if (installed.isEmpty) {
            throw const LauncherThemeException('可执行主题对应的插件已不存在。');
          }
          final item = installed.first;
          activeExecutableTheme = LauncherExecutableTheme.parse(
            package: theme.package,
            installDirectory: item.installDirectory,
            archiveFiles: <String>{
              'plugin.json',
              item.manifest.entry,
              ...item.bundle.files.keys,
            },
            checkFiles: true,
          );
        }
      } on LauncherThemeException catch (error) {
        // Persisted selections must meet the same rules as a fresh application.
        activeTheme = null;
        activeExecutableTheme = null;
        activeThemePluginId = '';
        _appendLog('W', '已保存主题未通过校验，使用内置外观：$error');
      }
    }
    try {
      if (platform.isWindows) {
        _phoneControl = PhoneControl(platform.rootDirectory, _phoneAction);
        await _phoneControl!.start();
        phoneControlReady = true;
      }
    } catch (error) {
      _appendLog('W', '手机控制通道启动失败：$error');
    }
    _appendLog('I', '启动器就绪 · ${platform.rootDirectory}');
    notifyListeners();
    _initialStatus = refreshStatus();
    _pollTimer =
        Timer.periodic(const Duration(seconds: 2), (_) => refreshStatus());
    _logTimer =
        Timer.periodic(const Duration(milliseconds: 350), (_) => _drainLogs());
  }

  Future<Map<String, dynamic>> _phoneAction(
      String action, Map<String, dynamic> payload) async {
    final host = platform.hostControl;
    if (action.startsWith('host-')) {
      if (action == 'host-state') {
        return {'ok': true, 'data': await host.load()};
      }
      if (action == 'host-keep-awake') {
        return {
          'ok': true,
          'data': await host.update('keepAwake', payload['mode'])
        };
      }
      if (action == 'host-wake-display') {
        await host.wakeDisplay();
        return {'ok': true};
      }
      if (action == 'host-display-off') {
        await host.displayOff();
        return {'ok': true};
      }
      if (action == 'host-config') {
        if (payload.containsKey('remoteProcessLaunch')) {
          return {'ok': false, 'error': '请在电脑端更改允许手机启动内核。'};
        }
        for (final key in ['autoStart', 'displayControl']) {
          if (payload.containsKey(key)) {
            if (payload[key] is! bool) return {'ok': false, 'error': '主机设置无效'};
            await host.update(key, payload[key]);
          }
        }
        return {'ok': true, 'data': await host.load()};
      }
    }
    if (action == 'configuration-read' || action == 'configuration-save') {
      final reading = action == 'configuration-read';
      const readable = {
        '/api/config',
        '/api/persona',
        '/api/persona/presets',
        '/api/features',
        '/api/moments/settings',
        '/api/moments/publish-settings',
        '/api/reminders',
        '/api/settings'
      };
      const writable = {
        '/api/config',
        '/api/persona',
        '/api/persona/preset',
        '/api/features',
        '/api/settings',
        '/api/moments/settings',
        '/api/moments/publish-settings'
      };
      final path = payload['path'];
      if (path is! String || !(reading ? readable : writable).contains(path)) {
        return {'ok': false, 'error': '这个设置不能通过手机调整'};
      }
      if (!reading && payload['body'] is! Map<String, dynamic>) {
        return {'ok': false, 'error': '设置内容无效'};
      }
      final result =
          reading ? await api.get(path) : await api.post(path, payload['body']);
      return result.ok
          ? {'ok': true, 'data': result.data}
          : {'ok': false, 'error': result.error};
    }
    if (action == 'diagnostics') {
      await refreshStatus();
      return {
        'ok': true,
        'kernelRunning': snapshot.nodeUp,
        'kernelReady': snapshot.nodeReady,
        'bridgeRunning': bridgeOwned,
        'bridgeOnline': snapshot.bridgeOnline,
        'logs': logs.skip(logs.length > 120 ? logs.length - 120 : 0).toList()
      };
    }
    if (!{'start', 'stop', 'restart', 'restart-bridge'}.contains(action)) {
      return {'ok': false, 'error': '未知操作'};
    }
    if (isBusy) return {'ok': false, 'error': '启动器正在执行另一项操作'};
    final state = await host.load();
    if (action != 'stop' &&
        (state['standardUser'] != true ||
            state['remoteProcessLaunch'] != true)) {
      return {'ok': false, 'error': '请在电脑端以普通用户开启允许手机启动内核'};
    }
    if (snapshot.externalNode) {
      return {'ok': false, 'error': '内核由其他进程启动，请通过原入口停止'};
    }
    switch (action) {
      case 'start':
        await startAll();
      case 'stop':
        await stopAll();
      case 'restart':
        await restartAll();
      case 'restart-bridge':
        await restartBridge();
    }
    return {
      'ok': action == 'stop' ? !snapshot.nodeUp : snapshot.nodeReady,
      'message': statusText
    };
  }

  void selectPage(LauncherPage value) {
    if (page == value) return;
    page = value;
    statusText = '${value.label} · 已切换';
    notifyListeners();
  }

  void setCompact(bool value) {
    if (compactSidebar == value) return;
    compactSidebar = value;
    notifyListeners();
  }

  Future<void> refreshStatus() async {
    if (loadingStatus) return;
    loadingStatus = true;
    notifyListeners();
    try {
      final next = await api.status();
      final ownedNode = kernelOwned;
      final ownedBridge = bridgeOwned;
      snapshot = LauncherRuntimeSnapshot(
        nodeUp: next.nodeUp || ownedNode,
        nodeReady: next.nodeReady,
        externalNode: next.nodeUp && !ownedNode,
        ownedNode: ownedNode,
        bridgeOnline: next.bridgeOnline,
        bridgeOwned: ownedBridge,
        wechatOnline: next.wechatOnline,
        port: next.port,
        uptimeSeconds: next.uptimeSeconds,
        provider: next.provider,
        model: next.model,
        needsKey: next.needsKey,
        hasKey: next.hasKey,
        mock: next.mock,
        bridgeLastSeenSeconds: next.bridgeLastSeenSeconds,
        bridgeUia: next.bridgeUia,
        bridgeListener: next.bridgeListener,
        bridgeWechatPid: next.bridgeWechatPid,
        error: next.error,
        lastUsage: next.lastUsage,
      );
    } finally {
      loadingStatus = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> startAll() async {
    if (isBusy) return;
    starting = true;
    notifyListeners();
    try {
      await _initialStatus;
      if (platform.linuxRuntimeManaged) {
        statusText = '正在启动 Linux runtime…';
        notifyListeners();
        _runtime = await platform.startLinuxRuntime();
        await refreshStatus();
        statusText = snapshot.nodeReady
            ? 'Linux runtime 已就绪'
            : 'Linux runtime 已启动，等待内核或微信就绪';
        return;
      }
      if (!snapshot.nodeUp) {
        statusText = '正在启动内核…';
        notifyListeners();
        _kernel = await platform.startKernel();
        await Future<void>.delayed(const Duration(milliseconds: 900));
      } else if (snapshot.externalNode) {
        statusText = '检测到外部内核，将直接连接，不接管进程';
      }
      await refreshStatus();
      if (snapshot.nodeUp &&
          platform.bridgeSupported &&
          !snapshot.bridgeOnline) {
        try {
          _bridge = await platform.startBridge();
          statusText = '内核已启动，桥接正在连接微信…';
        } catch (error) {
          statusText = '内核已启动；桥接未启动：$error';
        }
      } else if (!platform.bridgeSupported) {
        statusText = '内核已启动；macOS 微信桥接当前不可用';
      }
      await refreshStatus();
    } catch (error) {
      statusText = '启动失败：$error';
    } finally {
      starting = false;
    }
    notifyListeners();
  }

  Future<void> stopAll({bool force = false}) async {
    if (shuttingDown) return;
    shuttingDown = true;
    statusText = '正在停止内核与桥接…';
    notifyListeners();
    try {
      if (platform.linuxRuntimeManaged) {
        if (force || _runtime != null) {
          await platform.stopLinuxRuntime();
        }
        _runtime = null;
        statusText = 'Linux runtime 已停止';
      } else {
        if (force || _bridge != null) await _stopProcess(_bridge);
        if (force || _kernel != null) await _stopProcess(_kernel);
        _bridge = null;
        _kernel = null;
        statusText = snapshot.externalNode ? '外部内核仍在运行；启动器未将它终止' : '已停止';
      }
    } catch (error) {
      statusText = '停止失败：$error';
    } finally {
      shuttingDown = false;
      notifyListeners();
    }
    await refreshStatus();
  }

  Future<void> shutdownForExit({bool stopLinuxRuntime = false}) async {
    _pollTimer?.cancel();
    _logTimer?.cancel();
    _pollTimer = null;
    _logTimer = null;
    final phone = _phoneControl;
    _phoneControl = null;
    if (phone != null) unawaited(phone.dispose());
    if (platform.linuxRuntimeManaged) {
      final closeAction = await platform.linuxCloseAction();
      if (closeAction == 'stop-runtime' || stopLinuxRuntime) {
        try {
          await platform.shutdownLinuxRuntime();
        } catch (_) {}
      }
      _runtime = null;
      return;
    }
    final bridge = _bridge;
    if (bridge?.process != null && bridge!.exitCode == null) {
      try {
        Process.killPid(bridge.process!.pid, ProcessSignal.sigterm);
      } catch (_) {}
    }
    final kernel = _kernel;
    if (kernel?.process != null && kernel!.exitCode == null) {
      try {
        Process.killPid(kernel.process!.pid, ProcessSignal.sigterm);
      } catch (_) {}
    }
    _bridge = null;
    _kernel = null;
  }

  Future<void> restartAll() async {
    if (platform.linuxRuntimeManaged) {
      await platform.restartLinuxKernel();
      await refreshStatus();
      statusText = 'Linux runtime 内核已重启';
      notifyListeners();
      return;
    }
    await stopAll(force: false);
    await startAll();
  }

  Future<void> restartBridge() async {
    if (isBusy) return;
    starting = true;
    notifyListeners();
    try {
      if (!platform.bridgeSupported) throw StateError('当前平台暂无微信桥接');
      if (platform.linuxRuntimeManaged) {
        await platform.restartLinuxBridge();
        await refreshStatus();
        statusText = 'Linux 桥接已重启，正在重新核对状态…';
        return;
      }
      if (!snapshot.nodeUp) throw StateError('请先启动内核');
      await _stopProcess(_bridge);
      _bridge = await platform.startBridge();
      statusText = '桥接已重新启动，正在连接微信…';
    } catch (error) {
      statusText = '重启桥接失败：$error';
    } finally {
      starting = false;
      notifyListeners();
    }
  }

  Future<void> _stopProcess(LauncherProcessInfo? info) async {
    if (info == null) return;
    final process = info.process;
    if (info.remote || process == null) return;
    info.stopping = true;
    try {
      if (platform.isWindows) {
        Process.killPid(process.pid, ProcessSignal.sigterm);
        await process.exitCode.timeout(const Duration(seconds: 3));
      } else {
        process.kill(ProcessSignal.sigterm);
        await process.exitCode.timeout(const Duration(seconds: 5));
      }
    } catch (_) {
      try {
        process.kill(ProcessSignal.sigkill);
      } catch (_) {}
    }
  }

  Future<void> toggleTheme() async {
    _config = _config.copyWith(theme: _config.isDark ? 'light' : 'dark');
    await LauncherUiConfigStore(platform.uiConfigPath).save(_config);
    statusText = _config.isDark ? '已切换为深色模式' : '已切换为浅色模式';
    notifyListeners();
  }

  Future<void> updateConfig(LauncherUiConfig value, {String? message}) async {
    _config = value;
    await LauncherUiConfigStore(platform.uiConfigPath).save(value);
    statusText = message ?? '外观设置已保存';
    notifyListeners();
  }

  Future<void> applyThemePackage(
    String pluginId,
    List<int> bytes, {
    String? installDirectory,
  }) async {
    final package = LauncherThemePackage.parse(
      bytes,
      allowExecutable: true,
    );
    if (package.id != pluginId) {
      throw const LauncherThemeException('theme.json 的 id 必须与插件清单 id 一致。');
    }
    validateThemeAgainstPalette(package);
    LauncherExecutableTheme? executable;
    if (package.runtime.isNotEmpty) {
      var directory = installDirectory;
      if (directory == null || directory.isEmpty) {
        final installed = (await pluginMarket.listInstalled())
            .where((item) => item.id == pluginId);
        if (installed.isEmpty) {
          throw const LauncherThemeException('可执行主题尚未安装。');
        }
        directory = installed.first.installDirectory;
      }
      final installed = (await pluginMarket.listInstalled())
          .where((item) => item.id == pluginId);
      if (installed.isEmpty) {
        throw const LauncherThemeException('可执行主题尚未安装。');
      }
      executable = LauncherExecutableTheme.parse(
        package: package,
        installDirectory: directory,
        archiveFiles: <String>{
          'plugin.json',
          installed.first.manifest.entry,
          ...installed.first.bundle.files.keys,
        },
        checkFiles: true,
      );
    }
    await LauncherThemeStore(platform.dataDirectory).save(
      package,
      pluginId: pluginId,
    );
    activeTheme = package;
    activeExecutableTheme = executable;
    activeThemePluginId = pluginId;
    statusText = '已应用主题 ${package.name}';
    notifyListeners();
  }

  Future<void> clearThemePackage() async {
    await LauncherThemeStore(platform.dataDirectory).clear();
    activeTheme = null;
    activeExecutableTheme = null;
    activeThemePluginId = '';
    statusText = '已恢复内置外观';
    notifyListeners();
  }

  Future<bool> savePatch(Map<String, dynamic> patch, {String? done}) async {
    try {
      await api.patchConfig(patch);
      statusText = done ?? '已保存';
      notifyListeners();
      return true;
    } on LauncherApiException catch (error) {
      statusText = '保存失败：${error.message}';
      notifyListeners();
      return false;
    }
  }

  Future<void> openDataDirectory() async {
    await platform.openPath(platform.dataDirectory);
  }

  void setLogPaused(bool value) {
    logPaused = value;
    notifyListeners();
  }

  void clearLogs() {
    logs = <String>[];
    notifyListeners();
  }

  void appendUiLog(String level, String message) => _appendLog(level, message);

  void _appendLog(String level, String message) {
    final stamp = DateTime.now().toIso8601String().substring(11, 19);
    logs.add('$stamp  $level  $message');
    if (logs.length > 2000) logs.removeAt(0);
  }

  void _drainLogs() {
    if (logPaused) return;
    final sources = <LauncherProcessInfo?>[_kernel, _bridge, _runtime];
    var changed = false;
    for (final source in sources) {
      if (source == null) continue;
      if (source.logLines.isNotEmpty) {
        logs.addAll(source.logLines);
        source.logLines.clear();
        changed = true;
      }
    }
    if (changed) {
      if (logs.length > 2000) logs.removeRange(0, logs.length - 2000);
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _pollTimer?.cancel();
    _logTimer?.cancel();
    unawaited(_phoneControl?.dispose() ?? Future<void>.value());
    api.close();
    pluginMarket.close();
    super.dispose();
  }
}
