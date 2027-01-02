import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/launcher_controller.dart';
import '../../app/launcher_theme.dart';
import '../../data/api/launcher_api.dart';
import '../../data/launcher_log.dart';
import '../../ui/tokens/launcher_tokens.dart';
import '../../ui/widgets/launcher_widgets.dart';
import '../../ui/widgets/linux_send_recovery.dart';

class BridgePage extends StatefulWidget {
  const BridgePage({super.key, required this.controller});
  final LauncherAppController controller;

  @override
  State<BridgePage> createState() => _BridgePageState();
}

class _BridgePageState extends State<BridgePage> {
  final _form = GlobalKey<AutoSaveFormState>();
  static const _draftScope = 'launcher/settings/bridge';
  bool _restoringDraft = false;
  List<Map<String, dynamic>> _accounts = const <Map<String, dynamic>>[];
  final Set<String> _selectedContacts = <String>{};
  String _sendMethod = '自动：后台优先，失败回前台';
  bool _guard = false;
  bool _linuxSend = false, _savingLinuxSend = false;
  String _imageMode = '本地清晰取图（默认）';
  bool _switchingAccount = false;
  String _boundAccount = '';
  String _waitingFor = '';
  Timer? _switchTimeout;
  bool get _switchLocked => _switchingAccount || _waitingFor.isNotEmpty;

  // 重启进程会先返回，旧心跳还会保留几秒。等目标窗口确认，避免连点切回原账号。
  void _awaitConfirmation(String target) {
    if (target.isEmpty) return;
    _waitingFor = target;
    _switchTimeout?.cancel();
    _switchTimeout = Timer(const Duration(seconds: 15), () {
      if (mounted) setState(() => _waitingFor = '');
    });
  }

  bool _configLoaded = false;
  final _replyChance = TextEditingController();
  final _backChance = TextEditingController();
  final _patCooldown = TextEditingController();
  final _patMax = TextEditingController();
  final _charGap = TextEditingController();
  String _charMode = 'auto';
  bool _unhide = true, _verify = true, _strip = true;

  bool _snap = false;
  bool _onlyErrors = false;
  bool _follow = true;
  String _logQuery = '';
  String _scopeKind = 'care.whitelist';
  bool _whitelistOnly = false;
  bool _loadingAccounts = false;
  bool _scanningAccounts = false;
  bool _nodeReady = false;
  String? _accountError;

  LauncherAppController get c => widget.controller;
  bool get _linuxDesktop => c.platform.isLinux && !c.platform.isWindows;
  String? get _sendOverride =>
      c.platform.environment['WHALE_LINUX_BRIDGE_SEND'];

  Map<String, TextEditingController> get _draftFields => {
        'replyChance': _replyChance,
        'backChance': _backChance,
        'patCooldown': _patCooldown,
        'patMax': _patMax,
        'charGap': _charGap,
      };

  Map<String, Object?> _draftSnapshot() => {
        for (final entry in _draftFields.entries) entry.key: entry.value.text,
        'sendMethod': _sendMethod,
        'guard': _guard,
        'imageMode': _imageMode,
        'snap': _snap,
        'charMode': _charMode,
        'unhide': _unhide,
        'verify': _verify,
        'strip': _strip,
      };

  void _stageDraft() {
    if (!_configLoaded || _restoringDraft) return;
    c.themeSettingsDrafts.update(_draftScope, _draftSnapshot());
  }

  void _changeCompatibility(VoidCallback action) {
    setState(action);
    _stageDraft();
  }

  void _restoreDraft() {
    final draft = c.themeSettingsDrafts.read(_draftScope);
    for (final entry in _draftFields.entries) {
      entry.value.text = draft[entry.key] as String;
    }
    _sendMethod = draft['sendMethod'] as String;
    _guard = draft['guard'] as bool;
    _imageMode = draft['imageMode'] as String;
    _snap = draft['snap'] as bool;
    _charMode = draft['charMode'] as String;
    _unhide = draft['unhide'] as bool;
    _verify = draft['verify'] as bool;
    _strip = draft['strip'] as bool;
  }

  @override
  void initState() {
    super.initState();
    for (final field in _draftFields.values) {
      field.addListener(_stageDraft);
    }
    _nodeReady = c.snapshot.nodeReady;
    c.addListener(_onKernelChanged);
    _loadAccounts();
    _loadConfig();
  }

  // 桥接页会留在 IndexedStack 中。内核从离线恢复时重读账号列表，不主动触发耗时扫描。
  void _onKernelChanged() {
    if (!mounted) return;
    // verifiedWechatAccount 是账号目录 ID，_waitingFor 来自 current/所选目录，同为 ID 才能比较。
    if (_waitingFor.isNotEmpty &&
        (c.snapshot.verifiedWechatAccount == _waitingFor ||
            !c.snapshot.nodeUp)) {
      _switchTimeout?.cancel();
      setState(() => _waitingFor = '');
    }
    if (_loadingAccounts || _scanningAccounts || _switchingAccount) {
      return;
    }
    if (_nodeReady == c.snapshot.nodeReady) return;
    _nodeReady = c.snapshot.nodeReady;
    if (_nodeReady) {
      _loadAccounts();
      if (!_configLoaded) _loadConfig();
    }
  }

  @override
  void dispose() {
    _switchTimeout?.cancel();
    c.removeListener(_onKernelChanged);
    for (final field in [
      _replyChance,
      _backChance,
      _patCooldown,
      _patMax,
      _charGap
    ]) {
      field.dispose();
    }
    super.dispose();
  }

  String _percentage(num fraction) {
    final percent = fraction * 100;
    if (percent == percent.round()) return percent.round().toString();
    return percent.toStringAsFixed(10).replaceFirst(RegExp(r'\.?0+$'), '');
  }

  Future<void> _loadConfig() async {
    try {
      final response = await c.api.config();
      if (!mounted) return;
      final config = response['config'] as Map<String, dynamic>? ?? {};
      final wx = config['wechat'] as Map<String, dynamic>? ?? {};
      final bg = wx['bgSend'] as Map<String, dynamic>? ?? {};
      final pat = config['pat'] as Map<String, dynamic>? ?? {};
      setState(() {
        _restoringDraft = true;
        _guard = wx['accountGuard'] == true;
        _linuxSend = _sendOverride == null
            ? wx['linuxSendEnabled'] == true
            : _sendOverride == '1';
        _boundAccount = '${wx['account'] ?? ''}';
        _snap = (config['features'] as Map?)?['pat'] == true;
        _imageMode = wx['imageFetchMode'] == 'window' ? '窗口截图' : '本地清晰取图（默认）';
        _sendMethod = bg['enabled'] == false || wx['backgroundSend'] == false
            ? '仅前台：传统前台发送'
            : bg['fallbackToForeground'] == false
                ? '后台严格（原有设置）'
                : '自动：后台优先，失败回前台';
        _replyChance.text = _percentage(pat['replyChance'] as num? ?? 1);
        _backChance.text = _percentage(pat['backChance'] as num? ?? 1);
        _patCooldown.text = '${pat['cooldownSec'] ?? 8}';
        _patMax.text = '${pat['maxPerHour'] ?? 0}';
        _charGap.text = '${bg['charGapMs'] ?? 40}';
        _charMode = '${bg['charMode'] ?? 'auto'}';
        _unhide = bg['unhideWindow'] != false;
        _verify = bg['verify'] != false;
        _strip = bg['stripUnencodable'] != false;
        c.themeSettingsDrafts.open(_draftScope, _draftSnapshot());
        _restoreDraft();
        _restoringDraft = false;
        _configLoaded = true;
      });
    } catch (error) {
      if (mounted) setState(() => _accountError = '$error');
    }
  }

  late final InputRules _rules = {
    _replyChance: numberRule('回话概率', 0, 100, integer: false),
    _backChance: numberRule('回拍概率', 0, 100, integer: false),
    _patCooldown: numberRule('拍一拍间隔', 0, 3600),
    _patMax: numberRule('每小时次数', 0, 200),
    if (!_linuxDesktop) _charGap: numberRule('打字间隔', 20, 80),
  };

  Future<void> _changeLinuxSend(bool next) async {
    if (_sendOverride != null ||
        !_configLoaded ||
        _savingLinuxSend ||
        next == _linuxSend) {
      return;
    }
    if (next) {
      final confirmed = await showAppDialog(context,
          title: '允许 Linux 自动发送',
          body: '启用后，桥接可按发言范围和已启用功能操作当前微信并发送回复，可能包含等待中的任务。请先确认账号和黑白名单。',
          confirm: '确认允许发送',
          cancel: '取消',
          danger: true);
      if (!confirmed || !mounted) return;
    }
    // 发送许可单独保存，不能因其它字段校验失败而无法关闭，或由延迟保存重新打开。
    setState(() => _savingLinuxSend = true);
    try {
      final saved = await c.savePatch({'wechat.linuxSendEnabled': next},
          done: next ? '已允许 Linux 自动发送' : '已关闭 Linux 自动发送');
      if (mounted && saved) setState(() => _linuxSend = next);
    } finally {
      if (mounted) setState(() => _savingLinuxSend = false);
    }
  }

  Future<void> _saveCompatibility() async {
    if (!_configLoaded) throw StateError('请先读取桥接设置');
    _stageDraft();
    final savedDraft = _draftSnapshot();
    double chance(TextEditingController field, String label) {
      final value = double.tryParse(field.text.trim());
      if (value == null || !value.isFinite || value < 0 || value > 100) {
        throw FormatException('$label请填写 0 到 100 之间的数字');
      }
      return value / 100;
    }

    int integer(TextEditingController field, String label, int min, int max) {
      final value = int.tryParse(field.text.trim(), radix: 10);
      if (value == null || value < min || value > max) {
        throw FormatException('$label请填写 $min 到 $max 之间的整数');
      }
      return value;
    }

    final ok = await c.savePatch({
      'wechat.accountGuard': _guard,
      if (!_linuxDesktop)
        'wechat.imageFetchMode': _imageMode == '窗口截图' ? 'window' : 'clear',
      'features.pat': _snap,
      'pat.replyChance': chance(_replyChance, '回话概率'),
      'pat.backChance': chance(_backChance, '回拍概率'),
      'pat.cooldownSec': integer(_patCooldown, '拍一拍间隔', 0, 3600),
      'pat.maxPerHour': integer(_patMax, '每小时次数', 0, 200),
      if (!_linuxDesktop) 'wechat.bgSend.charMode': _charMode,
      if (!_linuxDesktop)
        'wechat.bgSend.charGapMs': integer(_charGap, '打字间隔', 20, 80),
      'wechat.bgSend.unhideWindow': _unhide,
      'wechat.bgSend.verify': _verify,
      'wechat.bgSend.stripUnencodable': _strip,
      'wechat.bgSend.enabled': _sendMethod != '仅前台：传统前台发送',
      'wechat.bgSend.fallbackToForeground': _sendMethod == '自动：后台优先，失败回前台',
      'wechat.backgroundSend': _sendMethod != '仅前台：传统前台发送',
    }, done: '桥接兼容选项已保存');
    if (!ok) throw LauncherApiException(c.statusText);
    final latestDraft = c.themeSettingsDrafts.read(_draftScope);
    c.themeSettingsDrafts.commit(_draftScope, savedDraft);
    c.themeSettingsDrafts.update(_draftScope, latestDraft);
  }

  Future<void> _refreshAccounts() async {
    if (_scanningAccounts || _switchLocked || _loadingAccounts) return;
    setState(() {
      _scanningAccounts = true;
      _accountError = null;
    });
    try {
      if (!_configLoaded) await _loadConfig();
      if (!mounted || !_configLoaded) return;
      if (!c.snapshot.nodeReady) {
        await _loadAccounts();
        return;
      }
      final result = await c.api.post('/api/wechat/accounts/refresh', {});
      if (!result.ok || result.data['refreshed'] == false) {
        throw StateError('${result.error ?? result.data['error'] ?? '扫描失败'}');
      }
      if (mounted) await _loadAccounts();
    } catch (error) {
      if (mounted) setState(() => _accountError = '$error');
    } finally {
      if (mounted) setState(() => _scanningAccounts = false);
    }
  }

  Future<void> _loadAccounts() async {
    setState(() {
      _loadingAccounts = true;
      _accountError = null;
    });
    try {
      final accounts = await c.api.accounts();
      if (!mounted) return;
      setState(() {
        _accounts = accounts;
        _loadingAccounts = false;
      });
    } on LauncherApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingAccounts = false;
        _accountError =
            error.code == 'refused' ? '请先启动内核，启动后会自动读取微信账号。' : error.message;
      });
    } finally {
      if (mounted && !_scanningAccounts && !_switchingAccount) {
        _onKernelChanged();
      }
    }
  }

  String _accountName(Map<String, dynamic> item) {
    for (final key in ['nick', 'name', 'nickname']) {
      final value = item[key]?.toString().trim();
      if (value != null && value.isNotEmpty) return value;
    }
    return '未读取到昵称';
  }

  ({String id, String identifier}) _identity(Map<String, dynamic> item) {
    final wxid = '${item['wxid'] ?? ''}'.trim();
    final folder = '${item['account'] ?? ''}'.trim();
    final id = folder.isNotEmpty
        ? folder
        : wxid.isNotEmpty
            ? wxid
            : '${item['id'] ?? ''}'.trim();
    final showFolder =
        wxid.isEmpty || _accounts.where((a) => a['wxid'] == wxid).length > 1;
    final identifier = showFolder ? id : wxid;
    return (id: id, identifier: identifier);
  }

  bool _canSwitch(Map<String, dynamic> item) {
    final id = _identity(item).id;
    return _configLoaded &&
        !_switchLocked &&
        !_scanningAccounts &&
        !c.isBusy &&
        id.isNotEmpty &&
        !(item['active'] == true &&
            id == c.snapshot.verifiedWechatAccount &&
            _waitingFor.isEmpty);
  }

  Widget _accountCard(Map<String, dynamic> item, LauncherColors colors) {
    final (:id, :identifier) = _identity(item);
    final name = _accountName(item);
    // active 只表示配置里选了这个目录。实际连接的账号由桥接心跳确认。
    final selected = item['active'] == true;
    // 账号卡 id 是目录 ID，和 verifiedWechatAccount（同为目录 ID，不是昵称）比较。
    final current = id.isNotEmpty &&
        id == c.snapshot.verifiedWechatAccount &&
        _waitingFor.isEmpty;
    final disabled = !_canSwitch(item);
    final label = current
        ? '当前账号'
        : selected
            ? '已选，待确认'
            : '点击切换';
    return SizedBox(
        key: ValueKey(id),
        width: 294,
        child: InkWell(
          onTap: disabled ? null : () => _switchAccount(id),
          borderRadius: BorderRadius.circular(10),
          child: LauncherCard(
            radius: 10,
            padding: const EdgeInsets.all(10),
            color: current || selected ? colors.accentDim : null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ValueText(name, bold: true),
                const SizedBox(height: 2),
                Small(identifier),
                Small(label, color: current ? colors.accent : colors.muted),
              ],
            ),
          ),
        ));
  }

  Future<void> _bindManually() async {
    final account = await showAppPrompt(context,
        title: '手动绑定账号', label: '账号目录或微信内部 ID（留空自动选择）', initial: _boundAccount);
    if (account != null && mounted) await _switchAccount(account);
  }

  Future<void> _switchAccount(String accountId) async {
    if (_switchLocked || _scanningAccounts || !_configLoaded || c.isBusy) {
      return;
    }
    setState(() {
      _switchingAccount = true;
      _accountError = null;
    });
    try {
      // 账号只能由专用接口校验、保存，其他选项的延迟写入不能改回旧账号。
      final result =
          await c.api.post('/api/wechat/account', {'account': accountId});
      if (!result.ok) throw StateError(result.error ?? '切换失败');
      _boundAccount = result.data['wanted'] as String? ?? accountId;
      final rows = result.data['accounts'];
      if (mounted && rows is List) {
        setState(
            () => _accounts = rows.whereType<Map<String, dynamic>>().toList());
      }
      if (result.data['offline'] == true) return;
      if (c.snapshot.nodeUp) {
        await c.restartBridge();
        if (!mounted) return;
        if (!c.platform.usesManagedRuntime && !c.bridgeOwned) {
          setState(() => _accountError = '账号已保存，${c.statusText}');
          return;
        }
        _awaitConfirmation(result.data['current'] as String? ?? accountId);
      }
      if (mounted && rows is! List) await _loadAccounts();
    } catch (error) {
      if (mounted) setState(() => _accountError = '$error');
    } finally {
      if (mounted) {
        setState(() => _switchingAccount = false);
        _onKernelChanged();
      }
    }
  }

  Future<void> _openContacts() async {
    try {
      final response = await c.api.config();
      final config = response['config'] as Map<String, dynamic>? ?? {};
      _whitelistOnly = (config['wechat'] as Map?)?['whitelistOnly'] == true;
      if (!mounted) return;
      final kind = await showLauncherDialog<String>(
          variant: 'bridgeScope',
          title: '发言范围 · 黑白名单',
          context: context,
          builder: (dialogContext) => LauncherDialog(
                title: const H2('发言范围 · 黑白名单'),
                actions: [
                  LauncherButton('黑名单',
                      onPressed: () =>
                          Navigator.pop(dialogContext, 'group.mutedGroups')),
                  LauncherButton('白名单',
                      onPressed: () =>
                          Navigator.pop(dialogContext, 'care.whitelist')),
                  LauncherButton('关闭',
                      onPressed: () => Navigator.pop(dialogContext)),
                ],
                child: StatefulBuilder(
                    builder: (context, update) => LauncherCheckbox(
                        value: _whitelistOnly,
                        label: '仅白名单可发言',
                        onChanged: (value) async {
                          final ok = await c
                              .savePatch({'wechat.whitelistOnly': value});
                          if (ok && dialogContext.mounted) {
                            update(() => _whitelistOnly = value);
                          }
                        })),
              ));
      if (kind == null) return;
      _scopeKind = kind;
      final parts = kind.split('.');
      final values = (config[parts.first] as Map?)?[parts.last];
      _selectedContacts
        ..clear()
        ..addAll(values is List ? values.whereType<String>() : <String>[]);
      final contacts = await c.api.contacts();
      if (!mounted) return;
      final saved = await showLauncherDialog<bool>(
        variant: 'bridgeContacts',
        title: kind == 'care.whitelist' ? '发言范围 · 白名单' : '发言范围 · 黑名单',
        context: context,
        barrierColor: Colors.black.withValues(alpha: 0.6),
        builder: (context) => _ContactsDialog(
          contacts: contacts,
          whitelist: kind == 'care.whitelist',
          selected: _selectedContacts,
        ),
      );
      if (saved == true) {
        await c.savePatch(
            <String, dynamic>{_scopeKind: _selectedContacts.toList()},
            done: '发言范围已保存');
      }
    } on LauncherApiException catch (error) {
      if (!mounted) return;
      await showAppDialog(context,
          title: '读取联系人失败', body: error.message, confirm: '知道了', cancel: '关闭');
    }
  }

  Future<void> _openBridgeLog() async {
    final path = c.platform.bridgeLogPath;
    if (_linuxDesktop && !await File(path).exists()) {
      if (!mounted) return;
      await showAppDialog(context,
          title: '还没有桥接日志', body: '启动桥接后可在诊断页查看日志文件位置。', confirm: '知道了');
      return;
    }
    try {
      await c.platform.openPath(path);
    } on ProcessException {
      if (!_linuxDesktop) rethrow;
      if (!mounted) return;
      await showAppDialog(context,
          title: '无法打开桥接日志',
          body: '请安装 xdg-utils，或在诊断页复制日志路径后使用文本编辑器打开。',
          confirm: '知道了');
    }
  }

  List<String> get _filteredLogs => c.logs
      .where((line) =>
          (!_onlyErrors || isLauncherLogError(line)) &&
          (_logQuery.isEmpty ||
              line.toLowerCase().contains(_logQuery.toLowerCase())))
      .toList();
  Future<void> _copyLogs() =>
      Clipboard.setData(ClipboardData(text: _filteredLogs.join('\n')));
  @override
  Widget build(BuildContext context) {
    final scope = ThemeFeatureScope.of(context);
    final section = scope?.section;
    final linux = _linuxDesktop;
    final canRestart =
        !c.isBusy && !_switchLocked && (!linux || c.snapshot.nodeReady);
    final canBind =
        _configLoaded && !_scanningAccounts && !_switchLocked && !c.isBusy;
    scope?.bind({
      'restart':
          ThemeFeatureAction('重启微信桥接', canRestart ? c.restartBridge : null),
      'data': ThemeFeatureAction('打开桥接数据目录', c.openDataDirectory),
      'logFile': ThemeFeatureAction('打开日志文件', _openBridgeLog),
      'switchAccount': ThemeFeatureAction.choose('切换微信账号', () sync* {
        for (final item in _accounts.where(_canSwitch)) {
          final (:id, :identifier) = _identity(item);
          yield ThemeActionChoice(id, '${_accountName(item)} · $identifier',
              () => _switchAccount(id));
        }
      }),
      'save': ThemeFeatureAction(
          '保存兼容设置', _configLoaded ? () => _form.currentState?.submit() : null),
      'pause':
          ThemeFeatureAction('切换日志暂停状态', () => c.setLogPaused(!c.logPaused)),
      'clear': ThemeFeatureAction('清空控制台', c.clearLogs),
      'copy': ThemeFeatureAction('复制当前可见日志', () => _copyLogs()),
      'refresh': ThemeFeatureAction(
          '刷新微信账号',
          _scanningAccounts || _loadingAccounts || _switchLocked
              ? null
              : _refreshAccounts),
      'contacts': ThemeFeatureAction('设置发言范围', _openContacts),
      'bind': ThemeFeatureAction('手动绑定账号', canBind ? _bindManually : null),
    });
    if (scope != null && scope.document) {
      scope.project(loading: _loadingAccounts || _scanningAccounts, summary: {
        'accounts': _accounts.length,
        'switching': _switchLocked,
        'whitelistOnly': _whitelistOnly,
        'logs': c.logs.length,
        'paused': c.logPaused,
        'configured': _configLoaded,
        if (linux) 'linuxSendEnabled': _linuxSend,
        'unhide': _unhide,
        'verify': _verify,
        'strip': _strip
      });
      return const SizedBox.shrink();
    }
    final colors = LauncherTheme.of(context).colors;
    final logs = _filteredLogs;
    return AutoSaveForm(
        key: _form,
        rules: _configLoaded ? _rules : const {},
        save: _saveCompatibility,
        child: PageScroll(
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                PageHeader(
                  title: '微信 · 桥接',
                  subtitle: linux
                      ? 'Linux 桥接通过 AT-SPI 操作微信窗口，请保持桌面会话可用。'
                      : '点击账号卡片切换微信，也可在下方手动绑定账号。',
                  actions: <Widget>[
                    if (section == null)
                      LauncherButton('发言范围·黑白名单', onPressed: _openContacts),
                    RefreshButton(
                        label: _scanningAccounts ? '正在扫描…' : '刷新',
                        onPressed: _scanningAccounts ||
                                _loadingAccounts ||
                                _switchLocked
                            ? null
                            : _refreshAccounts),
                    LauncherButton('↻ 重启桥接',
                        onPressed: canRestart ? c.restartBridge : null),
                  ],
                ),
                const SizedBox(height: 12),
                if (section == 'scope')
                  LauncherCard(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const H2('发言范围'),
                          const SizedBox(height: 8),
                          const Small('选择鲸鲸可以回复的联系人和群聊。黑名单优先于白名单。'),
                          const SizedBox(height: 14),
                          LauncherButton('发言范围·黑白名单',
                              kind: LauncherButtonKind.primary,
                              onPressed: _openContacts),
                        ]),
                  ),
                if (linux && (section == null || section == 'delivery')) ...[
                  LauncherCheckbox(
                      value: _linuxSend,
                      label: '允许 Linux 自动发送',
                      autoSave: false,
                      enabled: _configLoaded &&
                          !_savingLinuxSend &&
                          _sendOverride == null,
                      onChanged: _changeLinuxSend),
                  if (_sendOverride != null)
                    const Small(
                        '当前由环境变量 WHALE_LINUX_BRIDGE_SEND 指定。取消该变量并重启桌面后台后，可用此开关设置。'),
                  const SizedBox(height: 6),
                  Small(c.linuxBridgeHint ??
                      (c.snapshot.bridgeOnline
                          ? '微信桥接已连接'
                          : '请启动内核并登录 Linux 微信，等待桥接连接。')),
                  if (_linuxSend && !_savingLinuxSend && !_switchLocked)
                    LinuxSendRecovery(controller: c),
                  const SizedBox(height: 10),
                ],
                if (section == null || section == 'delivery') ...<Widget>[
                  Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        const SizedBox(width: 92, child: Label('文字发送方式')),
                        SizedBox(
                            width: 250,
                            child: LauncherCombo(
                              value: _sendMethod,
                              items: const <String>[
                                '自动：后台优先，失败回前台',
                                '仅前台：传统前台发送',
                                '后台严格（原有设置）'
                              ],
                              onChanged: (value) => _changeCompatibility(
                                  () => _sendMethod = value ?? _sendMethod),
                            )),
                      ]),
                  const SizedBox(height: 7),
                  if (linux)
                    const Small(
                        '自动优先用 AT-SPI 按钮动作，缺少动作时才尝试前台点击。后台严格模式不回退到鼠标点击。发送结果不明确时不会自动重发。')
                  else
                    const Small(
                        '图片、语音和表情包在微信 4.2+ 可尝试后台发送；不支持或失败时按前台兜底设置处理。朋友圈后台操作失败时不会切到前台重试。'),
                ],
                if (section == null || section == 'accounts') ...<Widget>[
                  const SizedBox(height: 12),
                  if (_loadingAccounts)
                    const LinearProgressIndicator(minHeight: 2)
                  else if (_accountError != null)
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                          color: colors.surface3,
                          borderRadius: BorderRadius.circular(8)),
                      child: Row(children: <Widget>[
                        Icon(Icons.link_off_rounded,
                            size: 17, color: colors.warn),
                        const SizedBox(width: 8),
                        Expanded(child: Small(_accountError!)),
                        LauncherButton('重试', onPressed: _refreshAccounts),
                      ]),
                    )
                  else if (_accounts.isEmpty &&
                      (!linux || c.snapshot.bridgeOnline))
                    const Small('没有读到微信账号。确认微信已登录并启动桥接。'),
                  if (_accounts.isNotEmpty)
                    ListenableBuilder(
                        listenable: c,
                        builder: (context, _) => Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(spacing: 10, runSpacing: 10, children: [
                                    for (final item in _accounts)
                                      _accountCard(item, colors),
                                  ]),
                                  if (_switchLocked)
                                    const Small('正在切换，请等待微信确认账号…')
                                  else if (!c.snapshot.nodeReady)
                                    const Small('可先选择账号，启动后再连接微信。')
                                  else if (c
                                      .snapshot.wechatAccountIssue.isNotEmpty)
                                    Small(
                                        '微信未确认账号 · ${c.snapshot.wechatAccountIssue}',
                                        color: colors.warn)
                                  else if (_accounts.any((item) =>
                                      item['active'] == true &&
                                      item['account'] !=
                                          c.snapshot.verifiedWechatAccount))
                                    Small('所选账号尚未连接，请打开该账号的微信主窗口。',
                                        color: colors.warn),
                                ])),
                ],
                if (section == null) const SizedBox(height: 12),
                if (section == null ||
                    section == 'compatibility' ||
                    section == 'delivery') ...<Widget>[
                  LauncherCard(
                      padding: const EdgeInsets.fromLTRB(14, 9, 14, 9),
                      child: LauncherExpander(
                        initiallyExpanded: linux || section != null,
                        title: section == 'delivery'
                            ? '发送兼容'
                            : linux
                                ? '账号与发送兼容'
                                : '账号与图片兼容',
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              if (section == null ||
                                  section == 'compatibility') ...<Widget>[
                                Wrap(spacing: 16, runSpacing: 8, children: [
                                  LauncherCheckbox(
                                      value: _guard,
                                      label: '双开守卫',
                                      onChanged: (v) => _changeCompatibility(
                                          () => _guard = v)),
                                  LauncherButton('手动绑定账号',
                                      onPressed:
                                          canBind ? _bindManually : null),
                                  if (_boundAccount.isNotEmpty)
                                    Small(_boundAccount),
                                ]),
                                const SizedBox(height: 10),
                                if (linux)
                                  const Small(
                                      '双开守卫要求在发现多个账号时先手动绑定。关闭后仍需核对当前账号、进程和会话。')
                                else
                                  SizedBox(
                                      width: 280,
                                      child: LauncherCombo(
                                          value: _imageMode,
                                          items: const ['本地清晰取图（默认）', '窗口截图'],
                                          onChanged: (v) =>
                                              _changeCompatibility(() =>
                                                  _imageMode =
                                                      v ?? _imageMode))),
                                const SizedBox(height: 10),
                                LauncherCheckbox(
                                    value: _snap,
                                    label: '启用拍一拍',
                                    onChanged: (value) => _changeCompatibility(
                                        () => _snap = value)),
                                const SizedBox(height: 12),
                                Wrap(spacing: 12, runSpacing: 8, children: [
                                  for (final entry in {
                                    '回话概率（%）': _replyChance,
                                    '回拍概率（%）': _backChance,
                                    '间隔（秒）': _patCooldown,
                                    '每小时次数（0=不限）': _patMax
                                  }.entries)
                                    SizedBox(
                                        width: 150,
                                        child: LauncherField(
                                            label: entry.key,
                                            controller: entry.value,
                                            keyboardType:
                                                TextInputType.number)),
                                ]),
                              ],
                              if (section == null ||
                                  section == 'delivery') ...<Widget>[
                                const SizedBox(height: 12),
                                LauncherExpander(
                                    initiallyExpanded: linux || section != null,
                                    title: '后台发送兼容',
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        if (linux)
                                          const Small(
                                              '关闭回读后仅做一次必要的送达核对。拍一拍仅用于能确认对方头像和拍一拍动作的私聊。')
                                        else
                                          Wrap(
                                              spacing: 12,
                                              runSpacing: 8,
                                              children: [
                                                SizedBox(
                                                    width: 180,
                                                    child: LauncherCombo(
                                                        value: _charMode,
                                                        items: const [
                                                          'auto',
                                                          'gbk',
                                                          'utf16'
                                                        ],
                                                        onChanged: (v) =>
                                                            _changeCompatibility(
                                                                () => _charMode =
                                                                    v ??
                                                                        'auto'))),
                                                SizedBox(
                                                    width: 150,
                                                    child: LauncherField(
                                                        label: '打字间隔（20–80 ms）',
                                                        controller: _charGap,
                                                        keyboardType:
                                                            TextInputType
                                                                .number)),
                                              ]),
                                        const SizedBox(height: 8),
                                        LauncherCheckbox(
                                            value: _unhide,
                                            label: '微信最小化时允许恢复窗口',
                                            onChanged: (v) =>
                                                _changeCompatibility(
                                                    () => _unhide = v)),
                                        LauncherCheckbox(
                                            value: _verify,
                                            label: '发送后回读确认',
                                            onChanged: (v) =>
                                                _changeCompatibility(
                                                    () => _verify = v)),
                                        LauncherCheckbox(
                                            value: _strip,
                                            label: '过滤无法编码字符',
                                            onChanged: (v) =>
                                                _changeCompatibility(
                                                    () => _strip = v)),
                                      ],
                                    )),
                              ],
                              const SizedBox(height: 12),
                              const Label('权限与窗口'),
                              const SizedBox(height: 6),
                              const Small(
                                  '桥接需要读取微信窗口控件并操作键盘。Windows 版使用 UIA，Linux 版使用 AT-SPI；macOS 暂无成熟桥接会显示不可用。'),
                              const SizedBox(height: 10),
                              Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: <Widget>[
                                    LauncherButton('保存兼容选项',
                                        onPressed: _configLoaded
                                            ? () => _form.currentState?.submit()
                                            : null),
                                    LauncherButton('打开桥接数据',
                                        onPressed: c.openDataDirectory),
                                  ]),
                            ]),
                      )),
                ],
                if (section == null || section == 'console') ...<Widget>[
                  const SizedBox(height: 12),
                  AutoSaveForm(
                      save: () async {},
                      child: LauncherCard(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: <Widget>[
                                    const H2('桥接控制台'),
                                    const SizedBox(width: 14),
                                    LauncherCheckbox(
                                        value: _follow,
                                        label: '跟随',
                                        onChanged: (value) =>
                                            setState(() => _follow = value)),
                                    const SizedBox(width: 12),
                                    LauncherCheckbox(
                                        value: _onlyErrors,
                                        label: '仅错误',
                                        onChanged: (value) => setState(
                                            () => _onlyErrors = value)),
                                    const SizedBox(width: 12),
                                    SizedBox(
                                        width: 210,
                                        child: LauncherField(
                                            hint: '筛选日志',
                                            onChanged: (value) => setState(
                                                () => _logQuery = value))),
                                    LauncherButton(c.logPaused ? '继续' : '暂停',
                                        onPressed: () =>
                                            c.setLogPaused(!c.logPaused)),
                                    const SizedBox(width: 8),
                                    LauncherButton('清屏',
                                        onPressed: c.clearLogs),
                                    const SizedBox(width: 8),
                                    LauncherButton('复制', onPressed: _copyLogs),
                                  ]),
                              const SizedBox(height: 8),
                              Container(
                                height: 265,
                                decoration: BoxDecoration(
                                    color: colors.bgDeep,
                                    borderRadius: BorderRadius.circular(6)),
                                padding: const EdgeInsets.all(8),
                                child: logs.isEmpty
                                    ? const Center(child: Small('暂无桥接日志'))
                                    : ListView.builder(
                                        itemCount: logs.length,
                                        itemBuilder: (context, index) => Text(
                                          logs[index],
                                          style: TextStyle(
                                            color:
                                                isLauncherLogError(logs[index])
                                                    ? colors.bad
                                                    : colors.text2,
                                            fontFamily: 'Consolas',
                                            fontSize: 10.5,
                                            height: 1.55,
                                          ),
                                        ),
                                      ),
                              ),
                              const SizedBox(height: 7),
                              Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: <Widget>[
                                    Small(
                                        '共 ${logs.length} 行 · 缓冲 1/3000 · 内核${c.snapshot.nodeUp ? '运行中' : '未启动'} · 错误 ${logs.where(isLauncherLogError).length} 条'),
                                    LauncherButton('打开日志文件',
                                        onPressed: _openBridgeLog),
                                  ]),
                            ]),
                      )),
                ],
              ]),
        ));
  }
}

class _ContactsDialog extends StatefulWidget {
  const _ContactsDialog(
      {required this.contacts,
      required this.selected,
      required this.whitelist});
  final bool whitelist;
  final List<Map<String, dynamic>> contacts;
  final Set<String> selected;

  @override
  State<_ContactsDialog> createState() => _ContactsDialogState();
}

class _ContactsDialogState extends State<_ContactsDialog> {
  final _search = TextEditingController();
  final Set<String> _selected = <String>{};
  String _filter = '全部';
  bool _allMuted = false;

  @override
  void initState() {
    super.initState();
    _selected.addAll(widget.selected.where((id) => id != '*'));
    _allMuted = !widget.whitelist && widget.selected.contains('*');
    _search.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    final query = _search.text.trim().toLowerCase();
    bool isGroup(Map<String, dynamic> item) {
      if (item['isGroup'] is bool) return item['isGroup'] as bool;
      final type = '${item['type'] ?? ''}'.toLowerCase();
      return type.contains('group') ||
          type.contains('群') ||
          '${item['wxid'] ?? item['id'] ?? ''}'
              .toLowerCase()
              .endsWith('@chatroom');
    }

    final available = [
      ...widget.contacts,
      // 缓存缺失的已选账号也要能看见和取消，不能只在隐藏集合中保留。
      for (final id in widget.selected.where((id) => id != '*'))
        if (!widget.contacts
            .any((item) => '${item['wxid'] ?? item['id'] ?? ''}' == id))
          <String, dynamic>{'wxid': id, 'name': id},
    ];
    final items = available.where((item) {
      if (item['wxid'] == '*' || item['id'] == '*') return false;
      final group = isGroup(item);
      if (_filter == '群聊' && !group) return false;
      if (_filter == '联系人' && group) return false;
      if (query.isEmpty) return true;
      return ['name', 'nickname', 'label', 'remark', 'wxid', 'id']
          .any((key) => '${item[key] ?? ''}'.toLowerCase().contains(query));
    }).toList();
    return LauncherDialog(
        width: 590,
        title: H2(widget.whitelist ? '发言范围 · 白名单' : '发言范围 · 黑名单'),
        onClose: () => Navigator.pop(context, false),
        actions: [
          Small(_allMuted ? '全部静音' : '已选 ${_selected.length} 个'),
          LauncherButton('取消', onPressed: () => Navigator.pop(context, false)),
          LauncherButton('保存范围', kind: LauncherButtonKind.primary,
              onPressed: () {
            widget.selected
              ..clear()
              ..addAll(_allMuted ? <String>{'*'} : _selected);
            Navigator.pop(context, true);
          }),
        ],
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!widget.whitelist) ...[
                LauncherCheckbox(
                    value: _allMuted,
                    label: '全部静音',
                    onChanged: (value) => setState(() => _allMuted = value)),
                if (_allMuted) const Small('暂停向所有会话发言；取消后恢复按名单静音。'),
                const SizedBox(height: 8),
              ],
              Small(widget.whitelist
                  ? '开启「仅白名单可发言」后，只回复勾选的群聊和联系人。留空将全部禁言，点名或 @ 也不会回复。'
                  : '勾选的群聊和联系人将被禁言，点名或 @ 也不会回复。黑名单优先于白名单。'),
              const SizedBox(height: 12),
              LauncherField(controller: _search, hint: '搜索联系人或群聊'),
              const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final filter in const ['全部', '群聊', '联系人'])
                  LauncherChip(
                      label: filter,
                      selected: _filter == filter,
                      onTap: () => setState(() => _filter = filter)),
              ]),
              const SizedBox(height: 10),
              SizedBox(
                  height: 240,
                  child: DecoratedBox(
                      decoration: BoxDecoration(
                          color: colors.fieldBg,
                          border: Border.all(color: colors.fieldBorder),
                          borderRadius: BorderRadius.circular(8)),
                      child: items.isEmpty
                          ? const Center(child: Small('没有匹配的联系人'))
                          : ListView.builder(
                              primary: false,
                              itemCount: items.length,
                              itemBuilder: (context, index) {
                                final item = items[index];
                                final id =
                                    '${item['wxid'] ?? item['id'] ?? item['name'] ?? index}';
                                final name =
                                    '${item['name'] ?? item['nickname'] ?? id}';
                                final remark = '${item['remark'] ?? ''}'.trim();
                                final selected = _selected.contains(id);
                                final tokens = LauncherTheme.of(context).tokens;
                                void toggle() => setState(() => selected
                                    ? _selected.remove(id)
                                    : _selected.add(id));
                                return InkWell(
                                    onTap: _allMuted ? null : toggle,
                                    child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 10, vertical: 8),
                                        child: Row(children: [
                                          Semantics(
                                            checked: selected,
                                            child: AnimatedContainer(
                                              duration: const Duration(
                                                  milliseconds: 120),
                                              width: tokens.checkboxSize,
                                              height: tokens.checkboxSize,
                                              decoration: BoxDecoration(
                                                color: selected
                                                    ? colors.accent
                                                    : Colors.transparent,
                                                border: Border.all(
                                                    color: selected
                                                        ? colors.accent
                                                        : colors.idle),
                                                borderRadius:
                                                    BorderRadius.circular(
                                                        tokens.checkboxRadius),
                                              ),
                                              child: selected
                                                  ? Icon(Icons.check,
                                                      size:
                                                          tokens.checkboxSize *
                                                              .75,
                                                      color: colors.bg)
                                                  : null,
                                            ),
                                          ),
                                          SizedBox(width: tokens.checkboxGap),
                                          Expanded(
                                              child: Small(
                                                  remark.isEmpty ||
                                                          remark == name
                                                      ? name
                                                      : '$remark（$name）',
                                                  color: colors.text2)),
                                          Small(isGroup(item) ? '群聊' : '联系人'),
                                        ])));
                              }))),
            ]));
  }
}
