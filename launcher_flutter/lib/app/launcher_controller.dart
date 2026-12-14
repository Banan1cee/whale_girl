import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:crypto/crypto.dart';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'launcher_version.dart';
import '../data/api/launcher_api.dart';
import '../data/config/launcher_ui_config.dart';
import '../data/plugins/plugin_market_service.dart';
import '../data/theme/launcher_executable_theme.dart';
import '../data/theme/launcher_theme_package.dart';
import '../platform/launcher_platform.dart';
import '../platform/phone_control.dart';

part 'phone_features.dart';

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
              portResolver: platform.isWindows ? platform.kernelPort : null,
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
        _phoneControl = PhoneControl(platform.rootDirectory, handlePhoneAction);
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

  Future<String> disclaimerHash() async {
    final file = File(p.join(platform.rootDirectory, 'docs', '插件免责声明.md'));
    final text = (await file.readAsString())
        .replaceFirst(RegExp(r'^﻿'), '')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
    return sha256.convert(utf8.encode(text)).toString();
  }

  Future<bool> disclaimerAcknowledged() async {
    try {
      final expected = await disclaimerHash();
      final response = await api.config();
      final config = response['config'];
      final plugins = config is Map ? config['plugins'] : null;
      final ack = plugins is Map ? plugins['disclaimer'] : null;
      return ack is Map &&
          ack['acknowledged'] == true &&
          '${ack['documentHash']}'.toLowerCase() == expected;
    } catch (_) {
      return false;
    }
  }

  late final _phoneFeatures = _PhoneFeatures(this);

  Future<Map<String, dynamic>> _restartWechat() async {
    starting = true;
    notifyListeners();
    try {
      await refreshStatus();
      final pid = snapshot.bridgeWechatPid;
      if (loadingStatus ||
          !kernelOwned ||
          !snapshot.wechatOnline ||
          !snapshot.bridgeOnline ||
          pid <= 0 ||
          !bridgeOwned) {
        return {'ok': false, 'error': '未唯一确认当前微信，请先在电脑上核对账号和桥接'};
      }
      _cancelRecovery();
      await _stopProcess(_bridge);
      try {
        await platform.restartWechat(pid);
      } finally {
        if (!_disposed && !_exiting && kernelOwned) await _launchBridge();
      }
      return {'ok': true, 'message': '已请求重新打开微信，请核对登录状态。'};
    } on StateError catch (e) {
      return {'ok': false, 'error': e.message};
    } catch (_) {
      return {'ok': false, 'error': '重启未完成，请在电脑上检查微信和桥接'};
    } finally {
      starting = false;
      if (!_disposed && !_exiting) notifyListeners();
    }
  }

  Future<Map<String, dynamic>> handlePhoneAction(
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
    if (action == 'voice-install-driver' &&
        (await host.load())['standardUser'] != true) {
      return {'ok': false, 'error': '请在电脑上以普通用户启动鲸鲸，并在安装时确认权限'};
    }
    if (_PhoneFeatures.actions.contains(action)) {
      return _phoneFeatures.dispatch(action, payload);
    }
    if (!{'start', 'stop', 'restart', 'restart-bridge', 'restart-wechat'}
        .contains(action)) {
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
    if (isBusy || _disposed || _exiting) {
      return {'ok': false, 'error': '启动器忙，请稍后再试'};
    }
    if (action == 'restart-wechat') return _restartWechat();
    final previousBridge = _bridge;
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
    // 创建进程后桥接可能因为配置错误或单实例锁立即退出。
    if (action != 'stop' && bridgeOwned && _bridge != previousBridge) {
      final process = _bridge?.process;
      if (process != null) {
        await Future.any<void>([
          process.exitCode.then<void>((_) {}),
          Future<void>.delayed(const Duration(seconds: 1))
        ]);
      }
    }
    final success = switch (action) {
      'stop' => !snapshot.nodeUp && !bridgeOwned,
      'restart-bridge' => bridgeOwned && _bridge != previousBridge,
      _ => snapshot.nodeReady &&
          (!platform.bridgeSupported ||
              bridgeOwned ||
              (_bridge == previousBridge && snapshot.bridgeOnline)),
    };
    return success
        ? {'ok': true, 'message': statusText}
        : {'ok': false, 'error': statusText};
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
        verifiedWechatAccount: next.verifiedWechatAccount,
        wechatAccountIssue: next.wechatAccountIssue,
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

  Timer? _recoverTimer;
  int _bridgeGeneration = 0;
  int _consecutiveRetries = 0;
  final _recoveries = <DateTime>[];
  bool _exiting = false;

  void _cancelRecovery() {
    _bridgeGeneration++;
    _recoverTimer?.cancel();
    _recoverTimer = null;
    _consecutiveRetries = 0;
    _recoveries.clear();
  }

  Future<void> _launchBridge() async {
    final generation = _bridgeGeneration;
    final child = await platform.startBridge();
    if (_disposed || _exiting || generation != _bridgeGeneration) {
      await _stopProcess(child);
      return;
    }
    _bridge = child;
    final process = child.process;
    if (process == null) return;
    final started = DateTime.now();
    // 旧进程的退出回调不能重启或覆盖手动切换后的新桥接。
    unawaited(process.exitCode.then((code) {
      if (_disposed ||
          _exiting ||
          generation != _bridgeGeneration ||
          child.stopping ||
          !identical(_bridge, child)) {
        return;
      }
      statusText = '桥接已退出（退出码 $code）';
      if (code != 0 && code != 1 && code != 2 && platform.isWindows) {
        if (DateTime.now().difference(started).inSeconds >= 60) {
          _consecutiveRetries = 0;
        }
        statusText = code == 7 ? '桥接请求重新连接，3 秒后重试' : '桥接异常退出，3 秒后重试';
        _recoverTimer =
            Timer(const Duration(seconds: 3), () => _recoverBridge(generation));
      }
      notifyListeners();
    }));
  }

  Future<void> _recoverBridge(int generation) async {
    _recoverTimer = null;
    if (_disposed ||
        _exiting ||
        generation != _bridgeGeneration ||
        isBusy ||
        bridgeOwned) {
      return;
    }
    starting = true;
    try {
      if (File(p.join(platform.dataDirectory, 'PAUSED')).existsSync() ||
          !(snapshot.ownedNode ? kernelOwned : snapshot.nodeUp)) {
        statusText = '桥接已退出，内核未运行或已暂停';
        return;
      }
      final now = DateTime.now();
      _recoveries.removeWhere((time) => now.difference(time).inMinutes >= 10);
      if (_consecutiveRetries >= 3 || _recoveries.length >= 5) {
        statusText = '桥接反复退出，已停止自动重试，请检查诊断后手动重启桥接';
        return;
      }
      _recoveries.add(now);
      _consecutiveRetries++;
      statusText = '正在重新连接微信…';
      notifyListeners();
      await _launchBridge();
    } catch (error) {
      statusText = '自动重启桥接失败：$error';
    } finally {
      starting = false;
      if (!_disposed && !_exiting) notifyListeners();
    }
  }

  // 与旧启动器一样先离线检查。转换工具负责目录锁、归档校验和中断恢复。
  Future<void> _prepareMemory(int generation) async {
    statusText = '正在检查记忆…';
    notifyListeners();
    var state = await platform.memoryUpgradeStatus();
    if (_startCancelled(generation)) return;
    if (state['ok'] == true &&
        state['status'] == 'pending' &&
        state['canAuto'] == true) {
      statusText = '正在备份并转换旧版记忆，请勿退出…';
      notifyListeners();
      final result = await platform.runAutoMemoryUpgrade();
      if (_startCancelled(generation)) return;
      if (result['ok'] != true ||
          !{'done', 'idle'}.contains(result['status'])) {
        throw StateError('旧版记忆转换未完成，请检查备份后重试。');
      }
      // 转换进程退出并不保证归档、清理和完成记录已全部落盘。
      state = await platform.memoryUpgradeStatus();
    }
    if (state['ok'] != true || state['status'] != 'idle') {
      throw StateError(switch (state['status']) {
        'future' => '记忆来自更高版本，请更新鲸鲸后再启动。',
        'invalid' => '记忆格式标记损坏，请保留原文件并检查备份。',
        _ => '记忆尚未准备好，请到「设置 → 旧版记忆」检查并转换。',
      });
    }
  }

  bool _startCancelled(int generation) =>
      _disposed || _exiting || generation != _bridgeGeneration;

  Future<bool> _waitForKernel(LauncherProcessInfo child, int generation) async {
    // 进程创建成功时 HTTP 服务可能尚未监听，桥接只能连接到已就绪的内核。
    final timer = Stopwatch()..start();
    while (!_startCancelled(generation) && identical(child, _kernel)) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (_startCancelled(generation)) return false;
      await refreshStatus();
      if (_startCancelled(generation)) return false;
      if (child.exitCode != null) {
        statusText = '内核启动失败（退出码 ${child.exitCode}），请查看诊断。';
        return false;
      }
      if (snapshot.nodeReady && snapshot.ownedNode) return true;
      if (timer.elapsed >= const Duration(seconds: 30)) {
        statusText = '内核 30 秒内未就绪，未启动桥接。请查看诊断。';
        return false;
      }
    }
    return false;
  }

  Future<void> startAll() async {
    if (isBusy || _disposed || _exiting) return;
    final generation = _bridgeGeneration;
    starting = true;
    notifyListeners();
    try {
      await _initialStatus;
      if (_startCancelled(generation)) return;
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
      if (!snapshot.nodeUp && !kernelOwned) {
        if (platform.isWindows) {
          await _prepareMemory(generation);
          if (_startCancelled(generation)) return;
        }
        statusText = '正在启动内核…';
        notifyListeners();
        final child = await platform.startKernel();
        if (_startCancelled(generation)) {
          await _stopProcess(child);
          return;
        }
        _kernel = child;
        if (!await _waitForKernel(child, generation)) return;
      } else if (snapshot.externalNode) {
        statusText = '检测到外部内核，将直接连接，不接管进程';
      }
      await refreshStatus();
      if (_startCancelled(generation)) return;
      if (!snapshot.nodeReady) {
        statusText = '内核尚未就绪，未启动桥接。请查看诊断。';
        return;
      }
      if (platform.bridgeSupported && !snapshot.bridgeOnline && !bridgeOwned) {
        try {
          _cancelRecovery();
          await _launchBridge();
          if (bridgeOwned) statusText = '内核已启动，桥接正在连接微信…';
        } catch (error) {
          statusText = '内核已启动；桥接未启动：$error';
        }
      } else if (!platform.bridgeSupported) {
        statusText = '内核已启动；macOS 微信桥接当前不可用';
      }
      await refreshStatus();
    } catch (error) {
      if (!_startCancelled(generation)) statusText = '启动失败：$error';
    } finally {
      starting = false;
      if (!_disposed && !_exiting) notifyListeners();
    }
  }

  Future<void> stopAll({bool force = false}) async {
    if (shuttingDown) return;
    _cancelRecovery();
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
    _exiting = true;
    _cancelRecovery();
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
      if (!bridgeOwned && snapshot.bridgeOnline && _bridge == null) {
        throw StateError('桥接由其他进程启动，请通过原入口重启');
      }
      _cancelRecovery();
      await _stopProcess(_bridge);
      await _launchBridge();
      if (bridgeOwned) statusText = '桥接进程已启动，正在连接微信…';
    } catch (error) {
      statusText = '重启桥接失败：$error';
    } finally {
      starting = false;
      notifyListeners();
    }
  }

  Future<void> _stopProcess(LauncherProcessInfo? info) async {
    if (info == null || info.exitCode != null) return;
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
    _cancelRecovery();
    _pollTimer?.cancel();
    _logTimer?.cancel();
    unawaited(_phoneControl?.dispose() ?? Future<void>.value());
    api.close();
    pluginMarket.close();
    super.dispose();
  }
}
