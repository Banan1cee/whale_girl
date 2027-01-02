import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:crypto/crypto.dart';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'launcher_version.dart';
import 'theme/theme_startup_guard.dart';
import 'theme/theme_settings_drafts.dart';
import 'theme/persona_operations.dart';
import '../data/theme/theme_storage.dart';
import '../data/api/launcher_api.dart';
import '../data/config/launcher_ui_config.dart';
import '../data/plugins/plugin_market_service.dart';
import '../data/theme/bundled_themes.dart';
import '../data/theme/launcher_executable_theme.dart';
import '../data/theme/launcher_theme_package.dart';
import '../data/api/launcher_update.dart';
import '../data/api/launcher_update_policy.dart';
import '../platform/desktop_endpoint.dart';
import '../platform/launcher_platform.dart';
import '../platform/phone_control.dart';
import '../platform/phone_kernel_request.dart';

part 'launcher_lifecycle.dart';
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
  themes('外观与主题', '系统'),
  settings('设置', '系统');

  const LauncherPage(this.label, this.group);
  final String label;
  final String group;
}

/// 主题仅接收有限的状态码。异常原文可能包含本机路径、账号或日志。
enum LauncherStartIssue {
  updateRequired,
  otherWindow,
  incomplete,
  memory,
  blocked,
  timeout,
  pipe,
  exited,
  unverified,
  bridge,
  failed,
}

enum _KernelWaitOutcome { ready, exited, external, timedOut }

class LauncherAppController extends ChangeNotifier {
  static const Duration _kernelReadyTimeout = Duration(seconds: 30);
  static const Duration _kernelReadyPollInterval = Duration(milliseconds: 250);
  static const Duration _kernelShutdownTimeout = Duration(seconds: 5);
  static const Duration _kernelShutdownGrace = Duration(seconds: 1);

  LauncherAppController({
    required this.platform,
    this.themeStartupGuard,
    LauncherApi? api,
    PluginMarketService? pluginMarket,
    LauncherUiConfig? initialConfig,
    String initialVersion = '',
  })  : api = api ??
            LauncherApi(
              baseUrl: platform.kernelBaseUrl,
              desktopDataDirectory: platform.dataDirectory,
              localIpcResolver: platform.isMacOS ? null : platform.ipcResolver,
              ipcResolverProvider: platform.isMacOS ? () => platform.ipcResolver : null,
              onLocalConfigInvalidated: platform.invalidateLocalSnapshot,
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
        version = initialVersion {
    _installationChanges = this.pluginMarket.installationChanges.listen(_pluginChanged);
  }

  final LauncherPlatform platform;
  final ThemeSettingsDrafts themeSettingsDrafts = ThemeSettingsDrafts();
  final PersonaOperations personaOperations = PersonaOperations();
  final ThemeStartupGuard? themeStartupGuard;
  final Map<String, ThemeStorage> _themeStorage = {};
  final Map<String, int> _themeStorageRevisions = <String, int>{};
  final Map<String, Map<String, Object?>> _themeStorageChanges =
      <String, Map<String, Object?>>{};

  /// Announces a successful theme-owned storage mutation without exposing its
  /// value. Visible surfaces can re-read the affected key after the event.
  void announceThemeStorageChange(String themeId,
      {required String operation, String? key, List<String>? keys}) {
    if (!{'set', 'remove', 'clear'}.contains(operation)) {
      throw ArgumentError.value(operation, 'operation');
    }
    final revision = (_themeStorageRevisions[themeId] ?? 0) + 1;
    _themeStorageRevisions[themeId] = revision;
    _themeStorageChanges[themeId] = <String, Object?>{
      'revision': revision,
      'operation': operation,
      if (key != null) 'key': key,
      if (keys != null) 'keys': List<String>.unmodifiable(keys),
    };
    if (!_disposed) notifyListeners();
  }

  Map<String, Object?>? themeStorageChange(String themeId) {
    final change = _themeStorageChanges[themeId];
    return change == null ? null : Map<String, Object?>.unmodifiable(change);
  }

  bool _themeRuntimeOperationPending = false;
  bool acquireThemeRuntimeOperation() {
    if (_themeRuntimeOperationPending) return false;
    _themeRuntimeOperationPending = true;
    return true;
  }

  void releaseThemeRuntimeOperation() => _themeRuntimeOperationPending = false;

  ThemeStorage storageForTheme(String id) => _themeStorage.putIfAbsent(
      id, () => ThemeStorage(platform.dataDirectory, id));
  final LauncherApi api;
  final PluginMarketService pluginMarket;
  late final StreamSubscription<PluginInstallationChange> _installationChanges;
  LauncherUiConfig _config;
  late final bundledThemes =
      BundledThemes(linux: platform.isLinux && !platform.isWindows);
  bool themeRecovery = false;
  LauncherThemePackage? _activeTheme;
  LauncherThemePackage? get activeTheme => _activeTheme;
  bool get usesNativeAppearance => _activeTheme?.isDialogOnly ?? true;
  LauncherDialogPreferences _popupPreferences =
      const LauncherDialogPreferences();
  LauncherDialogPreferences get themeDialogPreferences => _popupPreferences;
  set activeTheme(LauncherThemePackage? theme) {
    if (!identical(theme, _activeTheme)) {
      _popupPreferences = const LauncherDialogPreferences();
    }
    _activeTheme = theme;
  }

  void setThemeDialogPreferences(LauncherDialogPreferences next) {
    if (_disposed || _activeTheme == null) return;
    final before = _popupPreferences;
    if (before.dark == next.dark &&
        before.still == next.still &&
        before.solid == next.solid &&
        (identical(before.style, next.style) ||
            jsonEncode(before.style.values) == jsonEncode(next.style.values))) {
      return;
    }
    _activeTheme!.dialogStyle.merge(next.style).checkContrast();
    _popupPreferences = next;
    notifyListeners();
  }

  LauncherExecutableTheme? activeExecutableTheme;
  String activeThemePluginId = '';
  String? _activeThemeSha256;
  int _themeRequest = 0;
  bool _keepPreviousOnFailure = false;
  LauncherExecutableTheme? pendingTheme;
  Completer<void>? _themeActivation;
  Future<void> _themeWrites = Future<void>.value();
  LauncherExecutableTheme? _confirmingTheme;

  // 市场操作只保护下载包。与内置主题同 ID 的文件仍可独立管理。
  bool themeFileInUse(String id) =>
      activeThemePluginId == id ||
      (pendingTheme?.package.isBundled == false &&
          pendingTheme?.package.id == id);

  bool isCurrentTheme(InstalledPlugin item) =>
      item.manifest.isTheme &&
      activeThemePluginId == item.id &&
      (_activeThemeSha256 == null ||
          _activeThemeSha256 == item.bundle.packageSha256);

  void _pluginChanged(PluginInstallationChange change) {
    if (_disposed) return;
    final removed = change.kind == PluginChangeKind.removed ||
        change.kind == PluginChangeKind.disabled;
    final candidate = pendingTheme;
    if (candidate != null &&
        !candidate.package.isBundled &&
        candidate.package.id == change.id &&
        (removed ||
            candidate.packageSha256 != change.item?.bundle.packageSha256)) {
      rejectPendingTheme(candidate, cancelled: true);
    }
    if (activeThemePluginId == change.id && removed) {
      unawaited(_deactivateTheme().catchError((Object error) {
        if (!_disposed) _appendLog('W', '清理主题选择失败：$error');
      }));
    } else if (activeExecutableTheme?.package.metadata['permissions']
        case final List<Object?> permissions) {
      if (permissions.contains('plugins.read')) notifyListeners();
    }
  }

  Future<void> _serializeThemeWrite(Future<void> Function() action) {
    final next = _themeWrites.then((_) => action());
    _themeWrites = next.catchError((Object _) {});
    return next;
  }

  void rejectPendingTheme(LauncherExecutableTheme candidate,
      {bool cancelled = false}) {
    if (!identical(pendingTheme, candidate)) return;
    if (_keepPreviousOnFailure || cancelled) {
      themeStartupGuard?.markReady(activeTheme?.storageId ?? '');
    } else {
      themeStartupGuard?.markFailed(candidate.package.storageId);
    }
    pendingTheme = null;
    final activation = _themeActivation;
    _themeActivation = null;
    statusText = cancelled ? '已取消主题切换' : '主题加载失败，保留原来的界面';
    if (activation != null && !activation.isCompleted) {
      activation.completeError(
          LauncherThemeException(cancelled ? '主题已变更，已取消切换。' : '主题未能完成初始化。'));
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> _saveTheme(LauncherThemePackage package, String? digest,
          bool Function() isCurrent) =>
      _serializeThemeWrite(() async {
        if (!isCurrent()) return;
        final store = LauncherThemeStore(platform.dataDirectory);
        final previous = store.loadSelection();
        await store.save(package, pluginId: package.id, packageSha256: digest);
        // 写盘期间仍可取消切换。回补旧选择后，队列中的下一次保存才能开始。
        if (!isCurrent()) {
          if (previous == null || previous.pluginId.isEmpty) {
            await store.clear();
          } else {
            await store.save(previous.package,
                pluginId: previous.pluginId,
                packageSha256: previous.packageSha256);
          }
        }
      });

  Future<void> confirmPendingTheme(LauncherExecutableTheme candidate) async {
    if (!identical(pendingTheme, candidate)) return;
    if (identical(_confirmingTheme, candidate)) return;
    _confirmingTheme = candidate;
    try {
      await _saveTheme(candidate.package, candidate.packageSha256,
          () => !_disposed && identical(pendingTheme, candidate));
    } finally {
      if (identical(_confirmingTheme, candidate)) _confirmingTheme = null;
    }
    if (_disposed || !identical(pendingTheme, candidate)) return;
    themeStartupGuard?.markReady(candidate.package.storageId);
    themeRecovery = false;
    // 完整主题首次展示工作台，避免切换后停在主题管理页。
    if (page == LauncherPage.plugins || page == LauncherPage.themes) {
      page = LauncherPage.status;
    }
    activeTheme = candidate.package;
    activeExecutableTheme = candidate;
    activeThemePluginId =
        candidate.package.isBundled ? '' : candidate.package.id;
    _activeThemeSha256 = candidate.packageSha256;
    pendingTheme = null;
    statusText = '已应用主题 ${candidate.package.name}';
    final activation = _themeActivation;
    _themeActivation = null;
    activation?.complete();
    notifyListeners();
  }

  LauncherRuntimeSnapshot snapshot = const LauncherRuntimeSnapshot();
  LauncherPage page = LauncherPage.status;
  bool compactSidebar = false;
  Future<void>? _initialStatus;
  Future<void>? _refreshing;
  int _statusGeneration = 0;
  bool _disposed = false;
  bool loadingStatus = false;
  bool shuttingDown = false;
  bool starting = false;
  bool logPaused = false;
  String statusText = '启动器就绪';
  String? linuxBridgeHint;
  LinuxRecoveryTarget? linuxRecoveryTarget;
  String version;

  String get pluginHostVersion {
    if (platform.isLinux &&
        !platform.isWindows &&
        pluginMarket.hostVersion.isNotEmpty) {
      return pluginMarket.hostVersion;
    }
    return version;
  }

  Future<LauncherUpdateDecision>? _checkingUpdate;

  Future<LauncherUpdateDecision> checkForUpdates(
      {Future<LauncherUpdateDecision> Function()? lookup}) {
    final active = _checkingUpdate;
    if (active != null) return active;
    final request = Future.sync(
        lookup ?? () => LauncherUpdate.check(platform.rootDirectory, version));
    _checkingUpdate = request;
    trackUpdateCheck(request);
    return request.whenComplete(() {
      if (identical(_checkingUpdate, request)) _checkingUpdate = null;
    });
  }

  Future<bool> _startBlocked() async {
    await _resolvePendingUpdate();
    if (!updateBlocked) return false;
    statusText = _updateBlockedMessage;
    if (!_disposed) notifyListeners();
    return true;
  }

  List<String> logs = <String>[];
  LauncherProcessInfo? _kernel;
  LauncherProcessInfo? _bridge;
  LauncherProcessInfo? _runtime;
  PhoneControl? _phoneControl;
  bool _otherWindowControlsStartup = false;
  bool phoneControlReady = false;
  Timer? _pollTimer;
  Timer? _logTimer;

  LauncherUiConfig get config => _config;
  bool get kernelOwned => _kernel != null && _kernel!.exitCode == null;
  bool get bridgeOwned =>
      _bridge?.process != null && !_bridge!.remote && _bridge!.exitCode == null;
  bool get runtimeOwned => _runtime != null && _runtime!.exitCode == null;
  bool get isBusy => starting || shuttingDown;
  bool get exiting => _exiting;

  LauncherUpdateDecision? _updateDecision;
  Future<LauncherUpdateDecision>? _pendingUpdateCheck;

  /// 最近一次更新检查的结论；force/kill 时旧版不能再启动内核与桥接。
  LauncherUpdateDecision? get updateDecision => _updateDecision;
  bool get updateBlocked => _updateDecision?.blocking == true;

  /// 记录一次检查结论（包括「无更新」），后续启动以最新结论为准。
  void applyUpdateDecision(LauncherUpdateDecision decision) {
    _updateDecision = decision;
    _pendingUpdateCheck = null;
    if (!_disposed) notifyListeners();
  }

  /// 登记正在进行的启动检查：结论出来前启动内核会先等它，避免自动弹窗出现前
  /// 抢先启动旧版；检查失败或离线时保持既有放行行为。
  void trackUpdateCheck(Future<LauncherUpdateDecision> request) {
    _pendingUpdateCheck = request;
    request.then((decision) {
      if (!identical(_pendingUpdateCheck, request)) return;
      _updateDecision = decision;
      _pendingUpdateCheck = null;
      if (!_disposed) notifyListeners();
    }, onError: (Object _) {
      if (identical(_pendingUpdateCheck, request)) _pendingUpdateCheck = null;
    });
  }

  String get _updateBlockedMessage =>
      _updateDecision?.policy == LauncherUpdatePolicy.kill
          ? '当前版本已被停用，请先更新到 v${_updateDecision?.release?.version ?? '新版本'}'
          : '当前版本需要更新到 v${_updateDecision?.release?.version ?? '新版本'}，请先完成更新';

  Future<void> _resolvePendingUpdate() async {
    final pending = _pendingUpdateCheck;
    if (pending == null) return;
    try {
      final decision = await pending;
      if (identical(_pendingUpdateCheck, pending)) {
        _updateDecision = decision;
        _pendingUpdateCheck = null;
      }
    } catch (_) {
      if (identical(_pendingUpdateCheck, pending)) _pendingUpdateCheck = null;
    }
  }

  Future<bool> _allowRuntimeStart() async {
    starting = true;
    if (!_disposed) notifyListeners();
    try {
      await _resolvePendingUpdate();
    } finally {
      starting = false;
    }
    if (!updateBlocked) return true;
    statusText = _updateBlockedMessage;
    if (!_disposed) notifyListeners();
    return false;
  }

  final startupStep = ValueNotifier<int>(0);

  Future<void> initialize({bool skipThirdPartyThemes = false}) async {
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
    if (!_disposed) startupStep.value = 1;
    await restoreThemeSelection(skipThirdPartyThemes: skipThirdPartyThemes);
    if (_disposed || _exiting) return;
    startupStep.value = 2;
    await _registerPhoneControl();
    if (_disposed || _exiting) return;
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
      await _stopBoundBridge();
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

  static const _phonePrivilegeError = '手机控制已停用，请在电脑端以普通用户运行鲸鲸。';

  Future<void> _registerPhoneControl() async {
    if (!platform.isWindows || phoneControlReady) return;
    if (await _phoneHostState() == null) {
      _appendLog('W', _phonePrivilegeError);
      return;
    }
    if (_disposed || _exiting) return;
    final phone = PhoneControl(platform.rootDirectory, handlePhoneAction,
        localAppData: platform.environment['LOCALAPPDATA']);
    _phoneControl = phone;
    try {
      await phone.start();
      if (_disposed || _exiting || _phoneControl != phone) {
        await phone.dispose();
        return;
      }
      _otherWindowControlsStartup = false;
      phoneControlReady = true;
    } catch (error) {
      if (_phoneControl == phone) _phoneControl = null;
      if (error is PhoneControlInUse) _otherWindowControlsStartup = true;
      _appendLog('W', '手机控制通道启动失败：$error');
    }
  }

  Future<Map<String, dynamic>?> _phoneHostState() async {
    if (!platform.isWindows) return null;
    try {
      final state = await platform.hostControl.load();
      return state['standardUser'] == true ? state : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> openVoiceDriver() async {
    if (await _phoneHostState() == null) throw StateError(_phonePrivilegeError);
    await _phoneFeatures.openVoiceDriver();
  }

  Future<Map<String, dynamic>> handlePhoneAction(
      String action, Map<String, dynamic> payload) async {
    final state = await _phoneHostState();
    if (state == null) {
      return {
        'ok': false,
        'code': 'standard_user_required',
        'error': _phonePrivilegeError
      };
    }
    if (action == 'kernel-request') {
      return handlePhoneKernelRequest(api, payload);
    }
    final host = platform.hostControl;
    if (action.startsWith('host-')) {
      if (action == 'host-state') {
        return {'ok': true, 'data': state};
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
    if (_PhoneFeatures.actions.contains(action)) {
      return _phoneFeatures.dispatch(action, payload);
    }
    // stop-all 仅通过本机已鉴权的控制连接请求，旧启动器遇到未知动作会拒绝。
    if (action == 'stop-owned-kernel') {
      final target = payload['pid'];
      final kernel = _kernel;
      if (isBusy ||
          _disposed ||
          _exiting ||
          snapshot.externalNode ||
          !kernelOwned ||
          kernel == null ||
          kernel.remote ||
          kernel.desktopEndpoint == null ||
          target is! int ||
          target <= 0 ||
          kernel.process?.pid != target) {
        return {'ok': false, 'error': '无法确认自管桌面内核或启动器正在忙'};
      }
      await stopAll();
      return {
        'ok': kernel.exitCode == 0 && !kernelOwned && !bridgeOwned,
        'pid': target,
      };
    }
    if (!{'start', 'stop', 'restart', 'restart-bridge', 'restart-wechat'}
        .contains(action)) {
      return {'ok': false, 'error': '未知操作'};
    }
    if (isBusy) return {'ok': false, 'error': '启动器正在执行另一项操作'};
    if (action != 'stop' && state['remoteProcessLaunch'] != true) {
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
      'stop' => !kernelOwned && !snapshot.nodeUp && !bridgeOwned,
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

  bool _themeMarketRequested = false;

  void openThemeMarket() {
    _themeMarketRequested = true;
    selectPage(LauncherPage.plugins);
  }

  bool takeThemeMarketRequest() {
    if (!_themeMarketRequested || page != LauncherPage.plugins) return false;
    _themeMarketRequested = false;
    return true;
  }

  void selectPage(LauncherPage value) {
    if (page == value) return;
    if (value != LauncherPage.plugins) _themeMarketRequested = false;
    page = value;
    statusText = '${value.label} · 已切换';
    notifyListeners();
  }

  void setCompact(bool value) {
    if (compactSidebar == value) return;
    compactSidebar = value;
    notifyListeners();
  }

  Future<void> refreshStatus() => _refreshStatus();

  // 普通轮询可以合并。跨过启停边界后必须重新发请求，旧响应也不能回写状态。
  Future<void> _refreshStatus({bool fresh = false, _LinuxComponents? runtime}) {
    final active = _refreshing;
    if (!fresh && active != null) return active;
    final future = _refreshStatusNow(++_statusGeneration, runtime);
    _refreshing = future;
    return future.whenComplete(() {
      if (identical(_refreshing, future)) _refreshing = null;
    });
  }

  Future<_LinuxComponents?> _linuxStatus(
      LauncherRuntimeSnapshot state, _LinuxComponents? confirmed) async {
    if (!platform.usesManagedRuntime ||
        !state.nodeReady ||
        state.kernelPid <= 0) {
      return null;
    }
    // 启停回包已含桥接状态。仅在内核 PID 一致时复用，避免繁忙时重复请求超时。
    if (confirmed != null && confirmed.matchesKernel(state)) {
      return confirmed;
    }
    try {
      final runtime = _LinuxComponents(await platform
          .linuxRuntimeStatus()
          .timeout(const Duration(seconds: 2)));
      return runtime.matchesKernel(state) ? runtime : null;
    } catch (_) {
      // 诊断提示不可用时仍应展示内核返回的真实状态。
      return null;
    }
  }

  Future<void> _refreshStatusNow(
      int generation, _LinuxComponents? runtime) async {
    loadingStatus = true;
    if (!_disposed) notifyListeners();
    try {
      final next = await api.status();
      if (_disposed || _exiting || generation != _statusGeneration) return;
      final linux = await _linuxStatus(next, runtime);
      if (_disposed || _exiting || generation != _statusGeneration) return;
      final hint = next.bridgeOnline ? linux?.controlHint : linux?.bridgeHint;
      linuxRecoveryTarget = next.bridgeOnline ? linux?.recoveryTarget : null;
      final previous = snapshot;
      final previousHint = linuxBridgeHint;
      linuxBridgeHint = hint;
      final ownedNode = _statusMatchesOwnedKernel(next);
      // 除归属和已退出桥接的残留心跳外，其余字段从接口快照原样继承。
      snapshot = next.copyWith(
        externalNode: next.nodeUp && !ownedNode,
        ownedNode: ownedNode,
        bridgeOwned: bridgeOwned,
      );
      final session = _currentSession;
      final retired = _retiredHeartbeat;
      if (retired != null && session != null) {
        if (retired.session == session && retired.isStale(snapshot)) {
          snapshot = _withoutHeartbeat(snapshot);
        } else {
          _retiredHeartbeat = null;
        }
      }
      // Linux 后台由 Supervisor 持有，不转抄可能含用户信息的子进程原始输出。
      if (platform.usesManagedRuntime && !logPaused) {
        if (snapshot.nodeReady &&
            (!previous.nodeReady || previous.kernelPid != snapshot.kernelPid)) {
          _appendLog('I', 'Linux 内核已就绪 · PID ${snapshot.kernelPid}');
        } else if (previous.nodeReady && !snapshot.nodeReady) {
          _appendLog('I', 'Linux 内核连接已断开');
        }
        if (hint != null && hint != previousHint) {
          _appendLog('B', 'Linux 桥接 · $hint');
        } else if (snapshot.bridgeOnline && !previous.bridgeOnline) {
          _appendLog('B', 'Linux 桥接已连接');
        }
      }
      if (!platform.usesManagedRuntime && !isBusy) {
        await _rebindIfNeeded();
      }
    } finally {
      if (generation == _statusGeneration) {
        loadingStatus = false;
        if (!_disposed) notifyListeners();
      }
    }
  }

  bool _statusMatchesOwnedKernel(LauncherRuntimeSnapshot next) {
    final kernel = _kernel;
    if (kernel == null || kernel.exitCode != null || !next.nodeUp) return false;
    final process = kernel.process;
    if (process == null) return false;
    if (next.kernelPid > 0) return next.kernelPid == process.pid;
    // 旧版状态没有 PID，保留对仍存活的启动器子进程的兼容。
    return true;
  }

  void _adoptDesktopIpc(DesktopEndpoint? endpoint) {
    if (endpoint == null) {
      if (api.usesDesktopIpc) api.clearDesktopIpc();
      return;
    }
    api.useDesktopIpc(
      path: endpoint.path,
      key: endpoint.key,
      pid: endpoint.pid,
    );
  }

  Future<void> _releaseDesktopIpc(LauncherProcessInfo? child) async {
    if (child != null && _kernel != null && !identical(_kernel, child)) return;
    _adoptDesktopIpc(null);
    final endpoint = child?.desktopEndpoint ?? platform.desktopEndpoint;
    await platform.clearDesktopEndpoint(endpoint);
  }

  _BridgeSession? _bridgeSession;
  _RetiredHeartbeat? _retiredHeartbeat;
  bool _rebindPending = false;
  Future<void>? _stoppingBridge;

  _BridgeSession? get _currentSession {
    if (!snapshot.nodeUp) return null;
    return (
      kernel: snapshot.ownedNode ? _kernel : null,
      pid: snapshot.kernelPid,
      port: api.usesDesktopIpc ? 0 : api.discoveredPort ?? snapshot.port,
      ipc: api.usesDesktopIpc,
    );
  }

  void _retireBridge(LauncherProcessInfo child) {
    if (!identical(_bridge, child)) return;
    final session = _bridgeSession;
    _bridge = null;
    _bridgeSession = null;
    snapshot = snapshot.copyWith(bridgeOwned: false);
    if (session == null) return;
    _retiredHeartbeat = _RetiredHeartbeat(session);
    if (session == _currentSession) snapshot = _withoutHeartbeat(snapshot);
  }

  Future<void> _stopBoundBridge() {
    final child = _bridge;
    if (child == null) return Future<void>.value();
    // 退出回调、主动停止和轮询可能同时发现旧会话，只等同一次退出。
    return _stoppingBridge ??= _stopProcess(child).then((_) {
      if (child.exitCode == null) {
        throw StateError('尚未确认原桥接退出，未启动第二个桥接');
      }
      _retireBridge(child);
    }).whenComplete(() => _stoppingBridge = null);
  }

  bool get _bridgeTargetChanged =>
      bridgeOwned &&
      _bridgeSession != _currentSession &&
      // 自管内核短暂不响应时仍有原进程句柄，退出由 _watchKernelExit 处理。
      (snapshot.nodeUp || _bridgeSession?.kernel == null || !kernelOwned);

  Future<void> _stopMismatchedBridge() async {
    if (_bridgeTargetChanged) await _stopBoundBridge();
  }

  Future<void> _rebindIfNeeded() async {
    if (!_bridgeTargetChanged && !_rebindPending) return;
    final generation = _bridgeGeneration;
    starting = true;
    try {
      // 只有之前确实在运行的自管桥接可自动跟随换代，空闲轮询不能代用户启动。
      _rebindPending = true;
      await _stopMismatchedBridge();
      if (_startCancelled(generation) || !snapshot.nodeReady) return;
      _rebindPending = false;
      if (snapshot.bridgeOnline || bridgeOwned ||
          File(p.join(platform.dataDirectory, 'PAUSED')).existsSync()) {
        return;
      }
      await _launchBridge();
      if (bridgeOwned) statusText = '内核已切换，桥接正在重新连接…';
    } catch (error) {
      _rebindPending = false;
      if (!_startCancelled(generation)) statusText = '重新连接桥接失败：$error';
    } finally {
      starting = false;
    }
  }

  Timer? _recoverTimer;
  int _bridgeGeneration = 0;
  int _consecutiveRetries = 0;
  final _recoveries = <DateTime>[];
  bool _exiting = false;

  void _cancelRecovery() {
    _bridgeGeneration++;
    _rebindPending = false;
    _recoverTimer?.cancel();
    _recoverTimer = null;
    _consecutiveRetries = 0;
    _recoveries.clear();
  }

  Future<_KernelWaitOutcome> _waitForKernelReady({
    required bool requireOwned,
  }) {
    final completer = Completer<_KernelWaitOutcome>();
    var stopped = false;
    late final Timer timeoutTimer;

    void finish(_KernelWaitOutcome outcome) {
      if (completer.isCompleted) return;
      stopped = true;
      timeoutTimer.cancel();
      completer.complete(outcome);
    }

    timeoutTimer = Timer(_kernelReadyTimeout, () {
      finish(_KernelWaitOutcome.timedOut);
    });

    unawaited(() async {
      try {
        while (!stopped) {
          // 内核启动前的轮询可能仍在等待旧端口，不能拿来确认新进程。
          await _refreshStatus(fresh: true);
          if (stopped) return;
          if (requireOwned) {
            if (snapshot.nodeReady && snapshot.ownedNode) {
              finish(_KernelWaitOutcome.ready);
              return;
            }
            if (!kernelOwned) {
              await refreshStatus();
              if (stopped) return;
              finish(snapshot.nodeReady && snapshot.externalNode
                  ? _KernelWaitOutcome.external
                  : _KernelWaitOutcome.exited);
              return;
            }
            if (snapshot.externalNode) {
              finish(_KernelWaitOutcome.external);
              return;
            }
          } else if (snapshot.nodeReady) {
            finish(_KernelWaitOutcome.ready);
            return;
          }
          if (_exiting || _disposed) {
            finish(_KernelWaitOutcome.exited);
            return;
          }
          await _waitForNextKernelPoll(requireOwned ? _kernel?.process : null);
        }
      } catch (error, stackTrace) {
        if (completer.isCompleted) return;
        stopped = true;
        timeoutTimer.cancel();
        completer.completeError(error, stackTrace);
      }
    }());

    return completer.future;
  }

  Future<void> _waitForNextKernelPoll(Process? process) {
    final done = Completer<void>();
    final timer = Timer(_kernelReadyPollInterval, () {
      if (!done.isCompleted) done.complete();
    });
    if (process != null) {
      unawaited(process.exitCode.then((_) {
        timer.cancel();
        if (!done.isCompleted) done.complete();
      }));
    }
    return done.future;
  }

  void _watchKernelExit(LauncherProcessInfo child) {
    final process = child.process;
    if (process == null) return;
    unawaited(process.exitCode.then((code) async {
      if (_disposed ||
          child.stopping ||
          _exiting ||
          !identical(_kernel, child)) {
        return;
      }
      await _releaseDesktopIpc(child);
      // 桥接启动后会保留原内核地址。旧内核退出时不能继续向这个端口发消息。
      if (identical(_bridgeSession?.kernel, child)) {
        _cancelRecovery();
        try {
          await _stopBoundBridge();
        } catch (error) {
          statusText = '内核已退出，停止桥接失败：$error';
          if (!_disposed) notifyListeners();
          return;
        }
        if (_disposed || _exiting || !identical(_kernel, child)) return;
      }
      if (starting) {
        statusText = '内核已退出（退出码 $code）';
        if (!_disposed) notifyListeners();
        return;
      }
      await _refreshStatus(fresh: true);
      if (_disposed || _exiting || !identical(_kernel, child)) return;
      statusText = snapshot.nodeReady && snapshot.externalNode
          ? '自管内核已退出，连接到外部内核'
          : '内核已退出（退出码 $code）';
      if (!_disposed) notifyListeners();
    }));
  }

  Future<void> _launchBridge({bool manual = false}) async {
    final generation = _bridgeGeneration;
    if (await _startBlocked() || _startCancelled(generation)) return;
    if (bridgeOwned || snapshot.bridgeOnline || shuttingDown) return;
    final session = _currentSession;
    if (!snapshot.nodeReady || session == null) {
      statusText = '内核尚未就绪，桥接未启动';
      if (!_disposed) notifyListeners();
      return;
    }
    if (session.kernel?.exitCode != null) return;
    final paused = File(p.join(platform.dataDirectory, 'PAUSED'));
    // 只清理这次手动启动前已有的标记。启动失败或期间再次停止时保留暂停。
    final pausedAt = manual && platform.isWindows && paused.existsSync()
        ? paused.lastModifiedSync()
        : null;
    final child = await platform.startBridge();
    if (_startCancelled(generation) ||
        session.kernel?.exitCode != null ||
        session != _currentSession) {
      await _stopProcess(child);
      if (!_startCancelled(generation)) _rebindPending = true;
      return;
    }
    if (pausedAt != null) {
      try {
        if (paused.existsSync() && paused.lastModifiedSync() == pausedAt) {
          paused.deleteSync();
        }
      } on FileSystemException {
        await _stopProcess(child);
        throw StateError('无法解除桥接暂停，请检查 data/PAUSED 的写入权限');
      }
    }
    _bridgeSession = session;
    _bridge = child;
    snapshot = snapshot.copyWith(bridgeOwned: bridgeOwned);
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
      _retireBridge(child);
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
        bridgeOwned ||
        updateBlocked) {
      return;
    }
    starting = true;
    try {
      if (File(p.join(platform.dataDirectory, 'PAUSED')).existsSync()) {
        statusText = '桥接已退出，内核未运行或已暂停';
        return;
      }
      await _refreshStatus(fresh: true);
      if (_startCancelled(generation)) return;
      if (!snapshot.nodeReady) {
        if (!kernelOwned && !snapshot.nodeUp) {
          statusText = '桥接已退出，内核未运行或已暂停';
          return;
        }
        statusText = '内核尚未就绪，等待后再重连桥接…';
        notifyListeners();
        final outcome = await _waitForKernelReady(requireOwned: kernelOwned);
        if (_startCancelled(generation)) return;
        if (outcome != _KernelWaitOutcome.ready) {
          statusText = '桥接已退出，内核尚未就绪';
          return;
        }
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
      if (!_startCancelled(generation)) statusText = '自动重启桥接失败：$error';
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

  LauncherStartIssue? _startIssue;
  LauncherStartIssue? get startIssue {
    if (isBusy) return null;
    if (snapshot.nodeReady) {
      return !snapshot.bridgeOnline && _startIssue == LauncherStartIssue.bridge
          ? _startIssue
          : null;
    }
    if (updateBlocked) return LauncherStartIssue.updateRequired;
    if (canRetryLoopback) return LauncherStartIssue.pipe;
    return _startIssue;
  }

  bool _pipeUnavailable = false;
  bool get canRetryLoopback =>
      _pipeUnavailable &&
      platform.isWindows &&
      !kernelOwned &&
      !snapshot.nodeUp &&
      !bridgeOwned &&
      !isBusy &&
      !_exiting &&
      !_disposed;

  Future<void> startAll() => _startAll();

  Future<void> retryWithLoopback() async {
    if (canRetryLoopback) await _startAll(loopbackOnce: true);
  }

  Future<void> _startAll({bool loopbackOnce = false}) async {
    if (isBusy || _disposed || _exiting) return;
    if (updateBlocked) {
      statusText = _updateBlockedMessage;
      notifyListeners();
      return;
    }
    if (_pendingUpdateCheck != null) {
      if (!await _allowRuntimeStart()) return;
      if (isBusy || _disposed || _exiting) return;
    }
    _pipeUnavailable = false;
    final generation = _bridgeGeneration;
    _startIssue = null;
    starting = true;
    notifyListeners();
    try {
      await _initialStatus;
      if (await _startBlocked()) return;
      if (_startCancelled(generation)) return;
      // 同目录的安全停机请求只会发给登记窗口。该窗口退出后允许在这里重新登记。
      if (_otherWindowControlsStartup) {
        await _registerPhoneControl();
        if (_startCancelled(generation)) return;
        if (_otherWindowControlsStartup) {
          _startIssue = LauncherStartIssue.otherWindow;
          statusText = '此目录已有启动器，请在原窗口启动，或关闭原窗口后重试。';
          return;
        }
      }
      if (platform.usesManagedRuntime) {
        statusText = '正在启动 Linux runtime…';
        notifyListeners();
        final started = _LinuxComponents(await platform.startLinuxRuntime());
        _runtime = LauncherProcessInfo.remote(label: 'Linux runtime');
        if (_startCancelled(generation)) return;
        await _refreshStatus(fresh: true, runtime: started);
        if (_startCancelled(generation)) return;
        statusText = !snapshot.nodeReady
            ? '未能确认 Linux 内核启动，请检查诊断'
            : snapshot.bridgeOnline
                ? 'Linux 内核与桥接已就绪'
                : 'Linux 内核已启动，${linuxBridgeHint ?? '等待桥接连接'}';
        return;
      }

      if (_kernel != null && !kernelOwned) {
        final exited = _kernel;
        _kernel = null;
        await _releaseDesktopIpc(exited);
      }
      if (_kernel == null) _adoptDesktopIpc(null);
      await _refreshStatus(fresh: true);
      if (_startCancelled(generation)) return;
      await _stopMismatchedBridge();
      if (_startCancelled(generation)) return;

      _KernelWaitOutcome? outcome;
      var spawned = false;
      if (loopbackOnce && (kernelOwned || snapshot.nodeUp || bridgeOwned)) {
        _startIssue = LauncherStartIssue.blocked;
        statusText = '内核状态已改变，没有另起本机端口。';
        return;
      }
      if (snapshot.nodeReady) {
        if (snapshot.externalNode) {
          statusText = '检测到外部内核，将直接连接，不接管进程';
        } else {
          statusText = '内核已就绪';
        }
      } else if (kernelOwned) {
        statusText = '正在等待内核就绪…';
        notifyListeners();
        outcome = await _waitForKernelReady(requireOwned: true);
      } else if (snapshot.nodeUp) {
        statusText = '检测到外部内核，正在等待就绪…';
        notifyListeners();
        outcome = await _waitForKernelReady(requireOwned: false);
      } else {
        final blocked = api.blockedStartReason;
        if (blocked != null) {
          _startIssue = LauncherStartIssue.blocked;
          statusText = blocked;
          return;
        }
        if (platform.isWindows) {
          try {
            await _prepareMemory(generation);
          } catch (_) {
            if (!_startCancelled(generation)) {
              _startIssue = platform.kernelAvailable
                  ? LauncherStartIssue.memory
                  : LauncherStartIssue.incomplete;
            }
            rethrow;
          }
          if (_startCancelled(generation)) return;
          // 记忆准备期间其他窗口可能已经占用了数据目录。
          final reason = api.blockedStartReason;
          if (reason != null || snapshot.nodeUp) {
            _startIssue = LauncherStartIssue.blocked;
            statusText = reason ?? '准备期间已有内核启动，请重新连接。';
            return;
          }
        }
        statusText = '正在启动内核…';
        notifyListeners();
        final child = await (loopbackOnce
            ? platform.startLoopbackKernel()
            : platform.startKernel());
        if (_startCancelled(generation)) {
          await _shutdownKernel(child);
          return;
        }
        spawned = true;
        _kernel = child;
        _adoptDesktopIpc(child.desktopEndpoint ?? platform.desktopEndpoint);
        _watchKernelExit(child);
        outcome = await _waitForKernelReady(requireOwned: true);
      }

      if (outcome == _KernelWaitOutcome.timedOut) {
        _startIssue = LauncherStartIssue.timeout;
        if (spawned && kernelOwned) {
          final child = _kernel;
          _kernel = null;
          await _shutdownKernel(child);
          statusText = '内核启动超时，已停止本次启动的进程';
        } else {
          statusText = '等待内核就绪超时';
        }
        return;
      }
      if (outcome == _KernelWaitOutcome.exited) {
        final exited = _kernel;
        if (exited != null && !kernelOwned) {
          _kernel = null;
          await _releaseDesktopIpc(exited);
        }
        final code = exited?.exitCode ?? _kernel?.exitCode;
        if (spawned &&
            !loopbackOnce &&
            platform.isWindows &&
            code == 78 &&
            exited?.desktopEndpoint != null &&
            !kernelOwned &&
            !_startCancelled(generation)) {
          _pipeUnavailable = true;
          statusText = '本地管道初始化失败，请到「诊断」选择本机端口重试。';
          _appendLog('W', statusText);
          return;
        }
        _startIssue = LauncherStartIssue.exited;
        statusText = code == null ? '内核启动失败：进程提前退出' : '内核启动失败：进程已退出（退出码 $code）';
        return;
      }
      if (outcome == _KernelWaitOutcome.external) {
        if (_kernel != null && !kernelOwned) {
          final exited = _kernel;
          _kernel = null;
          await _releaseDesktopIpc(exited);
        } else if (_kernel == null) {
          _adoptDesktopIpc(null);
        }
        await refreshStatus();
        if (!snapshot.externalNode) {
          _startIssue = LauncherStartIssue.unverified;
          statusText = '内核启动失败：未确认内核归属';
          return;
        }
        statusText =
            snapshot.nodeReady ? '检测到外部内核，将直接连接，不接管进程' : '检测到其他内核进程，启动器未接管';
        if (!snapshot.nodeReady) return;
      } else if (outcome == _KernelWaitOutcome.ready) {
        statusText = snapshot.externalNode ? '检测到外部内核，将直接连接，不接管进程' : '内核已就绪';
      }

      if (_startCancelled(generation)) return;
      await _stopMismatchedBridge();
      if (_startCancelled(generation)) return;
      if (snapshot.nodeReady &&
          platform.bridgeSupported &&
          !snapshot.bridgeOnline &&
          !bridgeOwned) {
        try {
          _cancelRecovery();
          await _launchBridge(manual: true);
          if (bridgeOwned) {
            statusText =
                snapshot.externalNode ? '检测到外部内核，桥接正在连接微信…' : '内核已启动，桥接正在连接微信…';
          }
        } catch (error) {
          _startIssue = LauncherStartIssue.bridge;
          statusText = '内核已启动；桥接未启动：$error';
        }
      } else if (!platform.bridgeSupported) {
        statusText = snapshot.externalNode
            ? '检测到外部内核；macOS 微信桥接当前不可用'
            : '内核已启动；macOS 微信桥接当前不可用';
      }
      await _refreshStatus(fresh: true);
    } catch (error) {
      if (!_startCancelled(generation)) {
        _startIssue ??=
            !platform.usesManagedRuntime && !platform.kernelAvailable
                ? LauncherStartIssue.incomplete
                : LauncherStartIssue.failed;
        statusText = '启动失败：$error';
      }
    } finally {
      starting = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<_LinuxComponents> _changeLinuxRuntime(
    Future<Map<String, dynamic>> Function() command, {
    bool restartBridge = false,
  }) async {
    final previous = _currentSession;
    _LinuxComponents? result;
    try {
      result = _LinuxComponents(await command());
      if (restartBridge && previous != null) {
        _retiredHeartbeat = _RetiredHeartbeat(previous);
      }
      return result;
    } finally {
      // 即便控制通道报错，命令也可能已执行，界面要反映实际状态。
      if (!_disposed && !_exiting) {
        await _refreshStatus(fresh: true, runtime: result);
      }
    }
  }

  Future<void> stopAll({bool force = false}) async {
    if (shuttingDown) return;
    _cancelRecovery();
    _startIssue = null;
    shuttingDown = true;
    var stoppedNormally = false;
    statusText = '正在停止内核与桥接…';
    notifyListeners();
    try {
      if (platform.usesManagedRuntime) {
        // 重开窗口后没有本地句柄。主动停止只让 Supervisor 停止其内核和桥接，
        // 关闭窗口是否连同 Supervisor 一起退出仍由 shutdownForExit 决定。
        final result = await _changeLinuxRuntime(platform.stopLinuxRuntime);
        if (_disposed || _exiting) return;
        if (snapshot.nodeUp || snapshot.nodeReady || snapshot.bridgeOnline) {
          statusText = '停止未完成，Linux 内核或桥接仍在运行';
        } else if (result.stopped ||
            (result.response.isEmpty && snapshot.error.isEmpty)) {
          _runtime = null;
          statusText = 'Linux 内核与桥接已停止';
        } else {
          statusText = '未能确认 Linux 内核与桥接停止，请检查诊断';
        }
        return;
      } else {
        await _stopBoundBridge();
        final kernel = _kernel;
        if (kernel != null) {
          if (force) {
            await _stopProcess(kernel);
          } else {
            await _shutdownKernel(kernel, preserveOnTimeout: true);
          }
        }
        _kernel = null;
        await _releaseDesktopIpc(null);
        stoppedNormally = true;
        statusText = snapshot.externalNode ? '外部内核仍在运行；启动器未将它终止' : '已停止';
      }
    } catch (error) {
      statusText = '停止失败：$error';
    } finally {
      shuttingDown = false;
      if (!_disposed) notifyListeners();
    }
    if (platform.usesManagedRuntime) return;
    await _refreshStatus(fresh: true);
    if (stoppedNormally && !_disposed && !_exiting && snapshot.externalNode) {
      statusText = '外部内核仍在运行；启动器未将它终止';
      notifyListeners();
    }
  }

  Future<void> shutdownForExit({bool stopLinuxRuntime = false}) async {
    _exiting = true;
    _themeRequest++;
    try {
      final candidate = pendingTheme;
      if (candidate != null) {
        rejectPendingTheme(candidate, cancelled: true);
      }
      themeStartupGuard?.cancelLoading();
    } on FileSystemException {
      // 无法更新标记时保留安全恢复，不阻塞内核和窗口退出。
    }
    _cancelRecovery();
    _pollTimer?.cancel();
    _logTimer?.cancel();
    _pollTimer = null;
    _logTimer = null;
    final phone = _phoneControl;
    _phoneControl = null;
    phoneControlReady = false;
    if (phone != null) {
      try {
        await phone.dispose();
      } catch (error) {
        _appendLog('W', '关闭手机控制通道失败：$error');
      }
    }
    await _themeWrites;
    if (platform.usesManagedRuntime) {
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
    _bridge = null;
    await _stopProcess(bridge);
    final kernel = _kernel;
    _kernel = null;
    await _shutdownKernel(kernel);
    await _releaseDesktopIpc(null);
  }

  Future<void> restartAll() async {
    if (isBusy || _disposed || _exiting || await _startBlocked()) return;
    if (isBusy || _disposed || _exiting) return;
    if (platform.usesManagedRuntime) {
      final generation = _bridgeGeneration;
      final previousPid = snapshot.kernelPid;
      starting = true;
      statusText = '正在重启 Linux 内核…';
      notifyListeners();
      try {
        final result = await _changeLinuxRuntime(platform.restartLinuxKernel);
        if (_startCancelled(generation)) return;
        final changed = snapshot.kernelPid > 0 && snapshot.kernelPid != previousPid;
        final confirmed = result.matchesKernel(snapshot) ||
            (result.response.isEmpty && previousPid > 0 && snapshot.nodeUp &&
                snapshot.nodeReady);
        statusText = changed && confirmed
            ? 'Linux runtime 内核已重启'
            : '未能确认 Linux 内核重启，请检查诊断';
      } catch (error) {
        if (!_startCancelled(generation)) statusText = '重启内核失败：$error';
      } finally {
        starting = false;
        if (!_disposed && !_exiting) notifyListeners();
      }
      return;
    }
    await stopAll(force: false);
    if (kernelOwned || bridgeOwned) return;
    await startAll();
  }

  Future<void> restartBridge({bool strict = false}) async {
    if (isBusy) {
      if (strict) throw StateError('桥接操作繁忙');
      return;
    }
    if (updateBlocked) {
      statusText = _updateBlockedMessage;
      notifyListeners();
      if (strict) throw StateError(_updateBlockedMessage);
      return;
    }
    starting = true;
    notifyListeners();
    var generation = _bridgeGeneration;
    try {
      if (await _startBlocked() || _startCancelled(generation)) return;
      if (!platform.bridgeSupported) throw StateError('当前平台暂无微信桥接');
      if (platform.usesManagedRuntime) {
        final result = await _changeLinuxRuntime(platform.restartLinuxBridge,
            restartBridge: true);
        if (_startCancelled(generation)) return;
        if (!result.matchesKernel(snapshot) || result.runningPid('bridge') == null) {
          throw StateError('未能确认 Linux 桥接进程，请检查诊断');
        }
        statusText = snapshot.bridgeOnline
            ? 'Linux 桥接已重启'
            : 'Linux 桥接进程正在运行，等待新心跳';
        return;
      }
      await _ensureKernelReadyForBridge();
      if (_startCancelled(generation)) return;
      if (!bridgeOwned && snapshot.bridgeOnline && _bridge == null) {
        throw StateError('桥接由其他进程启动，请通过原入口重启');
      }
      _cancelRecovery();
      generation = _bridgeGeneration;
      await _stopBoundBridge();
      if (_startCancelled(generation)) return;
      await _ensureKernelReadyForBridge();
      if (_startCancelled(generation)) return;
      if (snapshot.bridgeOnline) {
        throw StateError('桥接由其他进程启动，请通过原入口重启');
      }
      await _launchBridge(manual: true);
      if (bridgeOwned) statusText = '桥接进程已启动，正在连接微信…';
    } catch (error) {
      if (_startCancelled(generation)) return;
      statusText = '重启桥接失败：$error';
      if (strict) rethrow;
    } finally {
      starting = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _ensureKernelReadyForBridge() async {
    await _refreshStatus(fresh: true);
    if (snapshot.nodeReady) return;
    if (!kernelOwned && !snapshot.nodeUp) {
      throw StateError('请先启动内核');
    }
    final outcome = await _waitForKernelReady(requireOwned: kernelOwned);
    final ready = outcome == _KernelWaitOutcome.ready ||
        (outcome == _KernelWaitOutcome.external &&
            snapshot.nodeReady &&
            snapshot.externalNode);
    if (!ready) throw StateError('内核尚未就绪，请稍后再试');
  }

  Future<void> _stopProcess(LauncherProcessInfo? info) async {
    if (info == null || info.exitCode != null) return;
    final process = info.process;
    if (info.remote || process == null) return;
    info.stopping = true;
    try {
      process.kill(ProcessSignal.sigterm);
      await process.exitCode.timeout(
        platform.isWindows
            ? const Duration(seconds: 3)
            : const Duration(seconds: 5),
      );
      return;
    } catch (_) {}
    try {
      process.kill(ProcessSignal.sigkill);
      await process.exitCode.timeout(const Duration(seconds: 1));
    } catch (_) {}
  }

  Future<void> _shutdownKernel(LauncherProcessInfo? info,
      {bool preserveOnTimeout = false}) async {
    if (info == null) return;
    if (info.exitCode != null) {
      await _releaseDesktopIpc(info);
      return;
    }
    final process = info.process;
    if (info.remote || process == null) return;
    info.stopping = true;
    try {
      try {
        process.stdin.writeln('shutdown');
        await process.stdin.flush().timeout(const Duration(seconds: 1));
      } catch (_) {}
      try {
        await process.exitCode.timeout(preserveOnTimeout
            ? const Duration(seconds: 12)
            : _kernelShutdownTimeout);
        await _closeProcessStdin(process);
        return;
      } catch (_) {
        if (preserveOnTimeout) {
          // 关 stdin 会被内核视为启动器已退出，即使保存失败也会退出。
          info.stopping = false;
          throw StateError('内核尚未确认保存，已保留进程。请检查磁盘空间和数据目录权限后重试');
        }
      }

      await _closeProcessStdin(process);
      try {
        await process.exitCode.timeout(_kernelShutdownGrace);
        return;
      } catch (_) {}
      try {
        process.kill(ProcessSignal.sigterm);
        await process.exitCode.timeout(const Duration(seconds: 2));
        return;
      } catch (_) {}
      try {
        process.kill(ProcessSignal.sigkill);
        await process.exitCode.timeout(const Duration(seconds: 1));
      } catch (_) {}
    } finally {
      if (info.stopping) await _releaseDesktopIpc(info);
    }
  }

  Future<void> _closeProcessStdin(Process process) async {
    try {
      await process.stdin.close().timeout(const Duration(seconds: 1));
    } catch (_) {}
  }

  Future<void> toggleTheme() {
    final next = config.copyWith(theme: config.isDark ? 'light' : 'dark');
    final mode = next.isDark ? '深色' : '浅色';
    return updateConfig(next,
        message: usesNativeAppearance
            ? '已切换为$mode模式'
            : '内置外观已设为$mode，恢复内置后生效');
  }

  Future<void> updateConfig(LauncherUiConfig value, {String? message}) async {
    _config = value;
    await LauncherUiConfigStore(platform.uiConfigPath).save(value);
    statusText = message ?? '外观设置已保存';
    notifyListeners();
  }

  void validateThemeCompatibility(LauncherThemePackage package) {
    final name = platform.isWindows
        ? 'windows'
        : platform.isMacOS
            ? 'macos'
            : 'linux';
    final permissions = package.metadata['permissions'];
    if (permissions is List &&
        permissions.contains('features.invoke') &&
        !package.embedsFeatures) {
      throw const LauncherThemeException(
          'features.invoke 需要 features.embed 权限。');
    }
    if (permissions is List &&
        (permissions.contains('settings.fields.read') ||
            permissions.contains('settings.fields.write')) &&
        (package.negotiatedSdk == '1.0.0' || !package.embedsFeatures)) {
      throw const LauncherThemeException('设置字段需要 features.embed 和主题 SDK 1.1。');
    }
    if (package.embedsFeatures &&
        (package.runtime['layout'] != 'full' ||
            !LauncherThemePackage.isHtmlEngine(package.runtime['engine']) ||
            package.negotiatedSdk == '1.0.0')) {
      throw const LauncherThemeException('功能区需要完整 HTML 布局和主题 SDK 1.1。');
    }
    if (package.embedsFeatures && !platform.isWindows && !platform.isLinux) {
      throw const LauncherThemeException('当前平台暂不支持嵌入主题功能区。');
    }
    if (package.requiresWebView2 && !platform.isWindows) {
      throw const LauncherThemeException('此主题指定了 WebView2，请在 Windows 上应用。');
    }
    if (platform.isLinux && package.usesWebView) {
      switch (platform.environment['WHALE_LINUX_WEBVIEW']) {
        case '0':
          throw const LauncherThemeException(
              '此 Linux 构建未包含 WebKit，无法使用网页主题。可使用原生外观或非网页主题。');
        case 'missing-runtime':
          throw const LauncherThemeException(
              '无法加载网页主题，请安装 libwebkit2gtk-4.1-0 后重启启动器。');
        case 'blocked-sandbox':
          throw const LauncherThemeException('当前系统不允许启动 WebKit 沙箱，已保留原生外观。');
        case 'missing-sandbox':
          throw const LauncherThemeException(
              '缺少 WebKit 沙箱组件，请安装 bubblewrap 和 xdg-dbus-proxy 后重启启动器。');
      }
    }
    if (!package.supportsHost(
        platform: name, sdkVersion: package.negotiatedSdk)) {
      throw const LauncherThemeException('主题不兼容当前平台或 SDK 版本。');
    }
  }

  Future<void> restoreThemeSelection(
      {bool skipThirdPartyThemes = false}) async {
    final request = ++_themeRequest;
    activeTheme = null;
    activeExecutableTheme = null;
    activeThemePluginId = '';
    _activeThemeSha256 = null;
    final store = LauncherThemeStore(platform.dataDirectory);
    final theme = store.loadSelection();
    themeRecovery = skipThirdPartyThemes &&
        (theme != null || themeStartupGuard?.needsRecovery == true);
    if (skipThirdPartyThemes || theme == null) return;
    final bundled = theme.package.isBundled;
    final revision = bundled ? null : pluginMarket.revisionOf(theme.pluginId);
    bool current() =>
        !_disposed &&
        _themeRequest == request &&
        (bundled || revision == pluginMarket.revisionOf(theme.pluginId));
    try {
      // 内置主题只从本版资源清单恢复，不执行用户配置或同名插件里的内容。
      LauncherExecutableTheme? executable;
      if (bundled) {
        executable =
            await bundledThemes.load(theme.pluginId, pluginHostVersion);
        if (!current()) return;
      }
      final package = executable?.package ?? theme.package;
      validateThemeCompatibility(package);
      validateThemeAgainstPalette(package);
      if (!bundled && (package.hasResources || theme.packageSha256 != null)) {
        final item = await _verifiedTheme(theme.pluginId,
            selectedThemeSha256: theme.packageSha256);
        if (!current()) return;
        if (jsonEncode(item.bundle.theme!.toJson()) !=
            jsonEncode(package.toJson())) {
          throw const LauncherThemeException('已安装主题已变化，请重新应用。');
        }
        // 旧版本仅保存 theme.json。首次通过完整校验后补记包摘要。
        if (theme.packageSha256 == null) {
          await _saveTheme(package, item.bundle.packageSha256, current);
          if (!current()) return;
        }
        executable = item.preparedTheme;
        _activeThemeSha256 = item.bundle.packageSha256;
      }
      if (executable?.fullSurface != null) {
        themeStartupGuard?.begin(package.storageId);
      }
      activeExecutableTheme = executable;
      activeTheme = package;
      activeThemePluginId = bundled ? '' : theme.pluginId;
    } on LauncherThemeException catch (error) {
      if (!current()) return;
      themeRecovery = true;
      _appendLog('W', '已保存主题未通过校验，使用原生外观：$error');
    } on FileSystemException catch (error) {
      if (!current()) return;
      themeRecovery = true;
      _appendLog('W', '无法读取已保存主题，使用原生外观：$error');
    }
  }

  Future<InstalledPlugin> _verifiedTheme(String pluginId,
      {String? selectedThemeSha256}) async {
    try {
      final item = await pluginMarket.findInstalled(pluginId,
          prepareTheme: true, selectedThemeSha256: selectedThemeSha256);
      if (item == null || item.bundle.theme == null) {
        throw const LauncherThemeException('主题未安装或资源校验失败。');
      }
      final host = pluginHostVersion.isEmpty
          ? pluginMarket.hostVersion
          : pluginHostVersion;
      if (host.isNotEmpty) {
        item.manifest
            .ensureHostCompatible(host, appEpoch: pluginMarket.hostEpoch);
      }
      return item;
    } on PluginMarketException catch (error) {
      throw LauncherThemeException(error.message);
    }
  }

  int _beginThemeRequest() {
    if (_disposed || _exiting || pendingTheme != null) {
      throw const LauncherThemeException('已有主题正在加载，请稍后重试。');
    }
    return ++_themeRequest;
  }

  void _checkThemeRequest(bool Function() current) {
    if (!current()) throw const LauncherThemeException('已取消切换或主题已更新，请重新确认。');
  }

  // 启动页与主主题分开选择。摘要变化后不自动执行新版本。
  File get _splashFile =>
      File(p.join(platform.dataDirectory, 'startup-page.json'));

  (String, String)? get _startupSelection {
    try {
      if (!_splashFile.existsSync() || _splashFile.lengthSync() > 1024) {
        return null;
      }
      final value = jsonDecode(_splashFile.readAsStringSync());
      if (value is Map &&
          value['id'] is String &&
          value['sha'] is String &&
          RegExp(r'^[a-f0-9]{64}$').hasMatch(value['sha'] as String)) {
        return (value['id'] as String, value['sha'] as String);
      }
    } on Object {
      // 损坏的选择记录不得阻碍启动。
    }
    return null;
  }

  bool usesStartup(InstalledPlugin item) =>
      _startupSelection == (item.id, item.bundle.packageSha256);

  Future<LauncherExecutableTheme?> loadStartupPage() async {
    final selected = _startupSelection;
    if (selected == null) return null;
    try {
      final item =
          await _verifiedTheme(selected.$1, selectedThemeSha256: selected.$2);
      if (!usesStartup(item) || item.bundle.theme?.isStartupPage != true) {
        return null;
      }
      validateThemeCompatibility(item.bundle.theme!);
      return item.preparedTheme;
    } on Object {
      return null;
    }
  }

  Future<void> selectStartupPage(InstalledPlugin? item) =>
      _serializeThemeWrite(() async {
        final file = _splashFile;
        if (item == null) {
          if (await file.exists()) await file.delete();
        } else {
          final verified = await _verifiedTheme(item.id,
              selectedThemeSha256: item.bundle.packageSha256);
          if (verified.preparedTheme == null ||
              verified.bundle.theme?.isStartupPage != true ||
              verified.bundle.packageSha256 != item.bundle.packageSha256) {
            throw const LauncherThemeException('请重新选择有效的启动动画。');
          }
          validateThemeCompatibility(verified.bundle.theme!);
          await file.parent.create(recursive: true);
          final temp = File('${file.path}.tmp');
          await temp.writeAsString(
              jsonEncode({'id': item.id, 'sha': item.bundle.packageSha256}),
              flush: true);
          await temp.rename(file.path);
        }
        if (!_disposed) notifyListeners();
      });

  Future<void> applyBundledTheme(String id) async {
    final request = _beginThemeRequest();
    bool current() => !_disposed && request == _themeRequest;
    final executable = await bundledThemes.load(id, pluginHostVersion);
    _checkThemeRequest(current);
    validateThemeCompatibility(executable.package);
    validateThemeAgainstPalette(executable.package);
    await _activateTheme(executable.package, executable, current);
  }

  Future<void> applyThemePackage(
    String pluginId,
    List<int> bytes, {
    String? installDirectory,
    String? packageSha256,
  }) async {
    final package = LauncherThemePackage.parse(bytes, allowExecutable: true);
    if (package.id != pluginId) {
      throw const LauncherThemeException('theme.json 的 id 必须与插件清单 id 一致。');
    }
    validateThemeCompatibility(package);
    validateThemeAgainstPalette(package);
    final request = _beginThemeRequest();
    final revision = pluginMarket.revisionOf(pluginId);
    bool current() =>
        !_disposed &&
        request == _themeRequest &&
        revision == pluginMarket.revisionOf(pluginId);

    LauncherExecutableTheme? executable;
    String? digest;
    if (package.hasResources || packageSha256 != null) {
      final item = await _verifiedTheme(pluginId);
      _checkThemeRequest(current);
      if (!listEquals(bytes, item.bundle.entryBytes) ||
          (packageSha256 != null &&
              item.bundle.packageSha256 != packageSha256) ||
          (installDirectory != null &&
              installDirectory.isNotEmpty &&
              !p.equals(installDirectory, item.installDirectory))) {
        throw const LauncherThemeException('主题已更新，请刷新后重新确认。');
      }
      executable = item.preparedTheme;
      digest = item.bundle.packageSha256;
    }
    if (package.isStartupPage) {
      await selectStartupPage(
          await _verifiedTheme(pluginId, selectedThemeSha256: digest));
      return;
    }
    await _activateTheme(package, executable, current, digest: digest);
  }

  Future<void> _activateTheme(LauncherThemePackage package,
      LauncherExecutableTheme? executable, bool Function() current,
      {String? digest}) async {
    if (executable?.fullSurface != null) {
      _keepPreviousOnFailure =
          activeTheme != null && !(themeStartupGuard?.needsRecovery ?? false);
      themeStartupGuard?.begin(package.storageId);
      pendingTheme = executable;
      final activation = Completer<void>();
      _themeActivation = activation;
      notifyListeners();
      return activation.future;
    }
    await _saveTheme(package, digest, current);
    _checkThemeRequest(current);
    _finishRecovery();
    activeTheme = package;
    activeExecutableTheme = executable;
    activeThemePluginId = package.isBundled ? '' : package.id;
    _activeThemeSha256 = digest;
    statusText = '已应用主题 ${package.name}';
    notifyListeners();
  }

  void _finishRecovery() {
    if (themeStartupGuard?.needsRecovery == true) {
      themeStartupGuard?.markReady('');
    }
    themeRecovery = false;
  }

  Future<void> clearThemePackage() {
    _themeRequest++;
    if (pendingTheme != null) {
      rejectPendingTheme(pendingTheme!, cancelled: true);
    }
    return _deactivateTheme();
  }

  Future<void> _deactivateTheme() {
    _finishRecovery();
    activeTheme = null;
    activeExecutableTheme = null;
    activeThemePluginId = '';
    _activeThemeSha256 = null;
    statusText = '已恢复鲸鲸原生外观';
    final saved = _serializeThemeWrite(
        () => LauncherThemeStore(platform.dataDirectory).clear());
    if (!_disposed) notifyListeners();
    return saved;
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
    unawaited(_installationChanges.cancel());
    if (pendingTheme != null) rejectPendingTheme(pendingTheme!,cancelled:true);
    _cancelRecovery();
    _pollTimer?.cancel();
    _logTimer?.cancel();
    unawaited(_phoneControl?.dispose() ?? Future<void>.value());
    api.clearDesktopIpc();
    api.close();
    unawaited(platform.clearDesktopEndpoint(_kernel?.desktopEndpoint));
    pluginMarket.close();
    startupStep.dispose();
    super.dispose();
  }
}
