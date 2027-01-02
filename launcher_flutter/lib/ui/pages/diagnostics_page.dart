import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:archive/archive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../app/launcher_controller.dart';
import '../../app/launcher_theme.dart';
import '../../data/api/launcher_api.dart' show LauncherRuntimeSnapshot;
import '../../data/launcher_log.dart';
import '../../platform/launcher_window.dart';
import '../../ui/tokens/launcher_tokens.dart';
import '../../ui/widgets/launcher_widgets.dart';
import '../bridge_status.dart';

// 离线只检查唯一主窗。在线必须由桥接确认进程，不能把过期 PID 当作绑定。
({int pid, String account})? uiaCheckTarget(LauncherRuntimeSnapshot status) {
  if (!status.bridgeOnline) return (pid: 0, account: '');
  final pid = status.bridgeWechatPid;
  if (status.bridgeAccountOk != true || pid <= 0 || pid >= 0x100000000) {
    return null;
  }
  return (pid: pid, account: status.verifiedWechatAccount);
}

class DiagnosticsPage extends StatefulWidget {
  const DiagnosticsPage({super.key, required this.controller});

  final LauncherAppController controller;

  @override
  State<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends State<DiagnosticsPage> {
  final TextEditingController _search = TextEditingController();
  final _logScroll = ScrollController();
  bool _onlyErrors = false;
  bool _includeRaw = false;
  int _tail = 500;
  bool _busy = false;
  Map<String, String> _integrity = const {};
  int _inspectedPid = -1;
  int _integrityCheck = 0;
  bool? _systemNodeAvailable;

  LauncherAppController get c => widget.controller;

  String get _kernelDetail {
    final pid = c.snapshot.kernelPid;
    final localIpc = c.api.usesDesktopIpc || c.api.localIpcResolver != null;
    final connection =
        localIpc ? '本地连接' : '端口 ${c.api.discoveredPort ?? c.snapshot.port}';
    return pid > 0 ? '$connection · PID $pid' : connection;
  }

  @override
  void initState() {
    super.initState();
    c.addListener(_onControllerChanged);
  }

  bool _visible = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled;
    if (_visible) unawaited(_checkIntegrity());
  }

  @override
  void dispose() {
    c.removeListener(_onControllerChanged);
    _logScroll.dispose();
    _search.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!_visible) return;
    unawaited(_checkIntegrity());
    if (mounted) setState(() {});
  }

  Future<void> _checkIntegrity({bool refresh = false}) async {
    if (!c.platform.isWindows || !mounted) return;
    final pid = c.snapshot.ownedNode ? c.snapshot.kernelPid : 0;
    if (!refresh && pid == _inspectedPid) return;
    _inspectedPid = pid;
    final check = ++_integrityCheck;
    final result = await c.platform.readProcessIntegrity(pid);
    if (!mounted || check != _integrityCheck) return;
    setState(() => _integrity = result);
    if (result.isNotEmpty) {
      c.appendUiLog(result.containsValue('low') ? 'W' : 'I',
          '进程完整性 launcher=${result['launcher'] ?? 'unknown'} kernel=${result['kernel'] ?? 'unknown'}');
    }
  }

  Future<void> _recheck() async {
    if (_busy) return;
    setState(() => _busy = true);
    await c.refreshStatus();
    await _checkIntegrity(refresh: true);
    if (!mounted) return;
    setState(() => _busy = false);
  }

  Future<void> _exportLogs() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (_includeRaw &&
          !await showAppDialog(context,
              title: '包含原文导出',
              body: '诊断包将包含最近三十分钟最多六十份判定链原文。可能含聊天正文，请只交给可信接收方。',
              confirm: '包含原文导出',
              danger: true)) {
        return;
      }
      final location = await getSaveLocation(
          suggestedName:
              'whale-diagnostic-${DateTime.now().millisecondsSinceEpoch}.zip',
          acceptedTypeGroups: const [
            XTypeGroup(label: '诊断压缩包', extensions: ['zip'])
          ]);
      if (location == null) return;
      Map<String, dynamic>? status;
      String doctor = 'doctor 未运行';
      try {
        final response = await c.api.get('/api/status', timeoutSeconds: 5);
        if (response.ok) status = response.data;
      } catch (_) {
        status = null;
      }
      try {
        final process = await Process.start(
          c.platform.nodeRuntime,
          ['server.js', '--doctor'],
          environment: c.platform.toolEnvironment,
          workingDirectory: c.platform.rootDirectory,
          runInShell: false,
        );
        final stdout = process.stdout.transform(utf8.decoder).join();
        final stderr = process.stderr.transform(utf8.decoder).join();
        try {
          final code = await process.exitCode
              .timeout(const Duration(seconds: 15), onTimeout: () {
            process.kill();
            throw TimeoutException('doctor 超时');
          });
          doctor = '退出码 $code\n${await stdout}${await stderr}'.trim();
        } catch (error) {
          doctor = 'doctor 执行失败：$error';
        }
      } catch (error) {
        doctor = 'doctor 无法启动：$error';
      }
      final process = await Process.start(c.platform.nodeRuntime,
          ['launcher_flutter/scripts/diagnostic-report.cjs'],
          environment: c.platform.toolEnvironment,
          workingDirectory: c.platform.rootDirectory);
      final output = process.stdout.transform(utf8.decoder).join();
      final errors = process.stderr.transform(utf8.decoder).join();
      process.stdin.write(jsonEncode({
        'includeRaw': _includeRaw,
        'logs': c.logs.join('\n'),
        'status': status,
        'doctor': doctor,
      }));
      await process.stdin.close();
      final code = await process.exitCode.timeout(const Duration(seconds: 30),
          onTimeout: () {
        process.kill();
        throw StateError('资料收集超时');
      });
      await errors;
      if (code != 0) throw StateError('诊断资料收集失败');
      final collected = jsonDecode(await output) as Map<String, dynamic>;
      final archive = Archive();
      for (final entry
          in (collected['files'] as Map<String, dynamic>).entries) {
        archive.addFile(
            ArchiveFile.bytes(entry.key, utf8.encode('${entry.value}')));
      }
      final file = File(location.path);
      await file.writeAsBytes(ZipEncoder().encode(archive), flush: true);
      if (!mounted) return;
      await showAppDialog(
        context,
        title: '日志已导出',
        body: file.path,
        confirm: '知道了',
        cancel: '关闭',
      );
    } catch (error) {
      if (!mounted) return;
      await showAppDialog(
        context,
        title: '导出失败',
        body: '$error',
        confirm: '知道了',
        cancel: '关闭',
        danger: true,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showLinuxCheck() async {
    if (_busy) return;
    setState(() => _busy = true);
    String message;
    try {
      final target = uiaCheckTarget(c.snapshot);
      final report = await c.platform.inspectLinuxDesktop(target?.pid ?? -1);
      final checks = Map<String, bool>.from(report['desktopChecks'] as Map);
      final sameTarget = uiaCheckTarget(c.snapshot) == target;
      final node = report['nodeVersion'];
      final window =
          switch (sameTarget ? report['accessibility'] : 'pid_changed') {
        'ready' => '已核对微信主窗口、消息列表、输入框和发送按钮',
        'application_ambiguous' => '多个微信窗口，无法确认目标',
        'application_missing' => '未找到微信主窗口',
        'unconfirmed' => '账号尚未确认，跳过控件检查',
        'pid_changed' => '微信进程已变化，请重新自检',
        'controls_missing' => '请打开微信聊天页后重新自检',
        _ => '暂时无法读取控件，请检查桌面会话和辅助功能',
      };
      _systemNodeAvailable = checks['node'];
      message = [
        checks['display'] == true ? '已设置 X11 显示' : '缺少 X11 显示，请检查 DISPLAY',
        checks['dbus'] == true ? '已设置 D-Bus 会话' : '缺少 D-Bus 桌面会话',
        checks['atspi'] == true
            ? '已安装 AT-SPI 绑定'
            : '请安装 python3-gi 和 gir1.2-atspi-2.0',
        'AT-SPI 自检 · $window',
        checks['node'] == true
            ? 'Node.js $node 版本检查通过'
            : '请安装 Node.js 24.24.0 或更高版本',
        if (checks['pactl'] != true ||
            checks['paplay'] != true ||
            checks['ffprobe'] != true)
          '语音工具不全，请安装 pulseaudio-utils 和 ffmpeg',
        if (checks['wechat'] != true)
          '未检测到 Linux 微信，可先编辑本地配置'
        else if (checks['compatible'] != true)
          '未通过微信版本检查，请核对受支持的官方 deb 版本'
        else
          '微信客户端版本受支持',
        checks['runtime'] == true ? '可连接后台控制接口' : '后台尚未启动或控制接口不可达',
      ].join('\n');
    } catch (_) {
      message = '自检失败，请检查安装目录中的 linux/bin/whale-linux、系统 Python 3 和配置文件。';
    }
    if (!mounted) return;
    setState(() => _busy = false);
    await showAppDialog(context,
        title: 'Linux 环境自检', body: message, confirm: '知道了', cancel: null);
  }

  Future<void> _showUiaCheck() async {
    if (!c.platform.isWindows) {
      await showAppDialog(
        context,
        title: 'UIA 自检',
        body: '当前平台不使用 Windows UIA 微信桥接。',
        confirm: '知道了',
      );
      return;
    }
    final python = p.join(
      c.platform.rootDirectory,
      'runtime',
      'python',
      'python.exe',
    );
    final script = p.join(
      c.platform.rootDirectory,
      'scripts',
      'tools',
      'uia-check.py',
    );
    if (!File(python).existsSync() || !File(script).existsSync()) {
      await showAppDialog(
        context,
        title: 'UIA 自检失败',
        body: '缺少内置 Python 或 scripts/tools/uia-check.py，未执行检查。',
        confirm: '知道了',
        danger: true,
      );
      return;
    }
    final target = uiaCheckTarget(c.snapshot);
    if (target == null) {
      await showAppDialog(
        context,
        title: '等待确认微信窗口',
        body: '请打开所选账号的微信聊天列表，在「微信桥接」确认账号后重试。自检不会改查其他窗口。',
        confirm: '知道了',
      );
      return;
    }
    await _runAndShow(
      title: 'UIA 自检',
      executable: python,
      args: <String>[
        '-s',
        '-B',
        script,
        if (target.pid > 0) ...['--wechat-pid', '${target.pid}'],
      ],
      timeout: const Duration(seconds: 20),
      stillCurrent: () => uiaCheckTarget(c.snapshot) == target,
    );
  }

  Future<bool> _runAndShow({
    required String title,
    required String executable,
    required List<String> args,
    Duration timeout = const Duration(minutes: 5),
    bool Function()? stillCurrent,
  }) async {
    if (_busy) return false;
    setState(() => _busy = true);
    try {
      final result = await Process.run(
        executable,
        args,
        workingDirectory: c.platform.rootDirectory,
        runInShell: false,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
        environment: <String, String>{
          ...c.platform.toolEnvironment,
          'PYTHONIOENCODING': 'utf-8',
          'PYTHONUTF8': '1',
          'PYTHONUNBUFFERED': '1',
          if (executable == c.platform.bridgeRuntime) 'PYTHONNOUSERSITE': '1',
        },
      ).timeout(timeout);
      final output = '${result.stdout}${result.stderr}'.trim();
      if (mounted && stillCurrent != null && !stillCurrent()) {
        await showAppDialog(
          context,
          title: '微信连接已变化',
          body: '本次检查结果已失效。请确认当前账号后重新自检。',
          confirm: '知道了',
        );
        return false;
      }
      if (!mounted) return false;
      await showAppDialog(
        context,
        title: title,
        body: output.isEmpty
            ? '命令结束，退出码 ${result.exitCode}。'
            : '退出码 ${result.exitCode}\n\n$output',
        confirm: '知道了',
        danger: result.exitCode != 0,
      );
      return result.exitCode == 0;
    } on TimeoutException {
      if (!mounted) return false;
      await showAppDialog(
        context,
        title: '$title超时',
        body: '命令超过 ${timeout.inSeconds} 秒仍未完成。',
        confirm: '知道了',
        danger: true,
      );
      return false;
    } catch (error) {
      if (!mounted) return false;
      await showAppDialog(
        context,
        title: '$title失败',
        body: '$error',
        confirm: '知道了',
        danger: true,
      );
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _retryLoopback() async {
    final ok = await showAppDialog(
      context,
      title: '本次改用本机端口？',
      body:
          'Windows 未能建立专用管道。本次启动将监听 127.0.0.1 的随机端口。同机其他程序也可能访问本机接口，请只在可信的电脑上使用。下次启动仍优先使用管道。',
      confirm: '仅本次重试',
    );
    if (ok && mounted) await c.retryWithLoopback();
  }

  Future<void> _backupMemory() async {
    final node = c.platform.nodeRuntime;
    final script =
        p.join(c.platform.rootDirectory, 'scripts', 'memory-tool.js');
    if (!File(node).existsSync() &&
        !const <String>{'node', 'node.exe'}.contains(node)) {
      await showAppDialog(
        context,
        title: '备份失败',
        body: '找不到 Node 运行时。',
        confirm: '知道了',
        danger: true,
      );
      return;
    }
    final location = await getSaveLocation(
      suggestedName:
          'whale-memory-${DateTime.now().toIso8601String().substring(0, 10)}.json',
      acceptedTypeGroups: const <XTypeGroup>[
        XTypeGroup(label: '记忆备份', extensions: <String>['json']),
      ],
    );
    if (location == null || !mounted) return;
    await _runAndShow(
      title: '备份记忆',
      executable: node,
      args: <String>[script, 'export', location.path],
    );
  }

  Future<void> _restoreMemory() async {
    final script =
        p.join(c.platform.rootDirectory, 'scripts', 'memory-tool.js');
    final node = c.platform.nodeRuntime;
    List<Map<String, dynamic>> snapshots = [];
    try {
      final result = await Process.run(node, [script, 'list', '--json'],
          environment: c.platform.toolEnvironment,
          workingDirectory: c.platform.rootDirectory, runInShell: false);
      if (result.exitCode == 0) {
        final decoded = jsonDecode('${result.stdout}');
        if (decoded is List) {
          snapshots = decoded
              .whereType<Map<dynamic, dynamic>>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList(growable: false);
        }
      }
    } catch (_) {
      // 外部备份文件仍可恢复；快照列表失败时在选择界面说明原因。
    }
    if (!mounted) return;
    final source = await showLauncherDialog<String>(
      variant: 'diagnostics',
      title: '选择记忆备份',
      context: context,
      builder: (dialogContext) => LauncherDialog(
        title: const H2('选择记忆备份'),
        actions: [
          LauncherButton('选择备份文件',
              kind: LauncherButtonKind.primary,
              onPressed: () => Navigator.pop(dialogContext, 'file')),
          LauncherButton('取消', onPressed: () => Navigator.pop(dialogContext)),
        ],
        child: snapshots.isEmpty
            ? const Small('没有找到应用自动快照。也可以选择外部备份文件。')
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const Small('应用自动快照（新到旧）'),
                for (final item in snapshots)
                  LauncherButton(
                    '${item['name'] ?? '记忆快照'} · ${item['sessions'] ?? 0} 个聊天 / ${item['messages'] ?? 0} 条消息',
                    onPressed: () =>
                        Navigator.pop(dialogContext, '${item['file'] ?? ''}'),
                  ),
              ]),
      ),
    );
    if (source == null || !mounted) return;
    final selectedFile = source == 'file'
        ? await openFile(acceptedTypeGroups: const <XTypeGroup>[
            XTypeGroup(label: '记忆备份', extensions: <String>['json']),
          ]).then((file) => file?.path)
        : source;
    if (selectedFile == null || selectedFile.isEmpty || !mounted) return;
    final confirmed = await showAppDialog(
      context,
      title: '恢复记忆',
      body: '将恢复：$selectedFile\n\n'
          '恢复前会先停止由启动器接管的内核与桥接，并确认数据目录已空闲。'
          '外部启动的内核不会被强行终止。',
      confirm: '恢复',
      cancel: '取消',
      danger: true,
    );
    if (!confirmed) return;
    await c.stopAll();
    if (!await c.api.canUseOfflineData()) {
      if (!mounted) return;
      await showAppDialog(
        context,
        title: '恢复已取消',
        body: '无法确认数据目录空闲，未写入记忆。请关闭外部启动的内核后重试。',
        confirm: '知道了',
        danger: true,
      );
      return;
    }
    final restored = await _runAndShow(
      title: '恢复记忆',
      executable: c.platform.nodeRuntime,
      args: <String>[
        p.join(c.platform.rootDirectory, 'scripts', 'memory-tool.js'),
        'restore',
        selectedFile,
      ],
    );
    if (!restored || !mounted) return;
    final restart = await showAppDialog(
      context,
      title: '恢复完成',
      body: '现在重新启动内核和桥接吗？',
      confirm: '立即启动',
      cancel: '稍后',
    );
    if (restart) await c.startAll();
  }

  Future<void> _resetLinux() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final backups = await c.platform.resetLinuxDesktop();
      if (!mounted) return;
      await showAppDialog(context,
          title: '重置完成',
          body: [
            '关闭后请重新打开鲸鲸。',
            if (backups.isNotEmpty) '原配置和数据已移至以下私有备份目录，其中可能含密钥，请妥善保管。',
            ...backups
          ].join('\n'),
          confirm: '关闭鲸鲸',
          cancel: null);
      await closeLauncherWindow(c.platform);
    } catch (error) {
      if (mounted) {
        await showAppDialog(context,
            title: '未完成重置', body: '$error', confirm: '知道了', danger: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _factoryReset() async {
    final linux = c.platform.isLinux && !c.platform.isWindows;
    final first = await showAppDialog(
      context,
      title: '重置全部',
      body: linux
          ? '将退出当前桌面后台，把鲸鲸的记忆、配置、密钥、插件和日志移入私有备份目录，恢复默认设置并关闭启动器。不会清理微信本身或已有备份。'
          : '会清空聊天记忆、API Key、人设调教、主人名单、网关令牌和设置。\n\n'
              '重置前会尽量创建备份，但仍不可当作可靠归档。',
      confirm: '继续',
      cancel: '取消',
      danger: true,
    );
    if (!first || !mounted) return;
    final second = await showAppDialog(
      context,
      title: '最后确认',
      body: linux ? '确认备份并重置当前鲸鲸实例吗？重置后需要重新配置服务。' : '确定恢复出厂设置吗？这个操作不可撤销。',
      confirm: '确定重置',
      cancel: '取消',
      danger: true,
    );
    if (!second || !mounted) return;
    if (linux) return _resetLinux();
    if (!c.platform.isWindows) {
      await showAppDialog(
        context,
        title: '当前平台不支持',
        body: '现有 factory-reset.ps1 只适用于 Windows。macOS 暂不支持重置。',
        confirm: '知道了',
        danger: true,
      );
      return;
    }
    await c.stopAll();
    if (!await c.api.canUseOfflineData()) {
      if (!mounted) return;
      await showAppDialog(
        context,
        title: '重置已取消',
        body: '无法确认数据目录空闲，未删除数据。',
        confirm: '知道了',
        danger: true,
      );
      return;
    }
    await _runAndShow(
      title: '重置全部',
      executable: 'powershell.exe',
      args: <String>[
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        p.join(c.platform.rootDirectory, 'scripts', 'factory-reset.ps1'),
        '-Yes',
        '-NoStart',
      ],
    );
  }

  List<String> _filteredLogs() {
    final query = _search.text.trim().toLowerCase();
    var rows = c.logs.where((line) {
      if (_onlyErrors && !_looksLikeError(line)) return false;
      if (query.isNotEmpty && !line.toLowerCase().contains(query)) return false;
      return true;
    }).toList(growable: false);
    if (_tail > 0 && rows.length > _tail) {
      rows = rows.sublist(rows.length - _tail);
    }
    return rows;
  }

  bool _looksLikeError(String line) =>
      isLauncherLogError(line, includeKeywords: true);

  @override
  Widget build(BuildContext context) {
    final scope = ThemeFeatureScope.of(context);
    final section = scope?.section;
    final linux = !c.platform.isWindows && c.platform.isLinux;
    final checkLabel = linux ? 'Linux 环境自检' : 'UIA 自检';
    final check = linux ? _showLinuxCheck : _showUiaCheck;
    scope?.bind({
      'clear': ThemeFeatureAction('清空日志视图', _clearLogView),
      'copy': ThemeFeatureAction('复制可见日志', _copyLogView),
      'backup': ThemeFeatureAction('备份记忆', _busy ? null : _backupMemory),
      'restore': ThemeFeatureAction('恢复记忆', _busy ? null : _restoreMemory),
      'reset': ThemeFeatureAction('重置全部数据',
          _busy || (!linux && !c.platform.isWindows) ? null : _factoryReset),
      'loopback': ThemeFeatureAction(
          '本次改用本机端口重试', _busy || !c.canRetryLoopback ? null : _retryLoopback),
      'refresh': ThemeFeatureAction('检查运行环境', _busy ? null : _recheck),
      'uia': ThemeFeatureAction(checkLabel, _busy ? null : check),
      'export': ThemeFeatureAction('导出日志', _busy ? null : _exportLogs),
      'data': ThemeFeatureAction('打开数据目录', c.openDataDirectory),
    });
    if (scope != null && scope.document) {
      scope.project(loading: _busy, summary: {
        'logs': c.logs.length,
        'onlyErrors': _onlyErrors,
        'paused': c.logPaused
      });
      return const SizedBox.shrink();
    }
    final colors = LauncherTheme.of(context).colors;
    return PageScroll(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          PageHeader(
            title: '诊断',
            actions: <Widget>[
              RefreshButton(onPressed: _busy ? null : _recheck),
              if (c.canRetryLoopback)
                LauncherButton('本机端口重试',
                    onPressed: _busy ? null : _retryLoopback),
              LauncherButton(
                checkLabel,
                themeAction: 'uia',
                icon: Icons.accessibility_new,
                onPressed: _busy ? null : check,
              ),
              LauncherButton(
                '数据目录',
                themeAction: 'data',
                icon: Icons.folder_open_outlined,
                onPressed: c.openDataDirectory,
              ),
              LauncherCheckbox(
                  value: _includeRaw,
                  onChanged: (value) => setState(() => _includeRaw = value),
                  label: '包含原文'),
              LauncherButton(
                '导出日志',
                icon: Icons.download_outlined,
                onPressed: _busy ? null : _exportLogs,
              ),
            ],
          ),
          if (c.platform.isWindows && c.snapshot.bridgeLowIntegrity) ...[
            const SizedBox(height: 12),
            Small(BridgeStatusDisplay.lowIntegrityHelp, color: colors.warn),
          ],
          if (_integrity.containsValue('low')) ...[
            const SizedBox(height: 12),
            const Small(
                '检测到低完整性进程，可能无法保存记忆或设置。请退出鲸鲸，检查启动器文件和安装目录的完整性标签，再从可信目录正常启动。'),
          ],
          const SizedBox(height: 12),
          if (section == 'checks') _checks(colors),
          if (section == 'logs') SizedBox(height: 380, child: _logCard(colors)),
          if (section == null) ...<Widget>[
            LayoutBuilder(
              builder: (context, constraints) {
                final checks = _checks(colors);
                final logs = _logCard(colors);
                final compactDesktop =
                    MediaQuery.sizeOf(context).width >= 1200 &&
                        MediaQuery.sizeOf(context).height >= 900;
                if (constraints.maxWidth < 760) {
                  return Column(
                    children: <Widget>[
                      checks,
                      const SizedBox(height: 12),
                      SizedBox(height: compactDesktop ? 370 : 480, child: logs),
                    ],
                  );
                }
                // 状态行数和换行会随心跳变化。由自检卡撑开高度，日志列表跟随。
                return Stack(
                  children: <Widget>[
                    ConstrainedBox(
                      constraints:
                          BoxConstraints(minHeight: compactDesktop ? 370 : 480),
                      child: SizedBox(width: 330, child: checks),
                    ),
                    Positioned.fill(left: 342, child: logs),
                  ],
                );
              },
            ),
          ],
          if (section == null) const SizedBox(height: 12),
          if (section == null || section == 'environment') ...<Widget>[
            LayoutBuilder(
              builder: (context, constraints) {
                final paths = _pathsCard(colors);
                final runtime = _runtimeCard(colors);
                if (constraints.maxWidth < 680) {
                  return Column(
                    children: <Widget>[
                      paths,
                      const SizedBox(height: 12),
                      runtime,
                    ],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(child: paths),
                    const SizedBox(width: 12),
                    Expanded(child: runtime),
                  ],
                );
              },
            ),
          ],
          if (section == null) const SizedBox(height: 12),
          if (section == null || section == 'maintenance')
            _maintenanceCard(colors),
        ],
      ),
    );
  }

  Widget _checks(LauncherColors colors) {
    final snap = c.snapshot;
    final systemNode = c.platform.isLinux && c.platform.nodeRuntime == 'node';
    return LauncherCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const H2('自检'),
          const SizedBox(height: 10),
          _CheckRow(
            ok: snap.nodeUp,
            title: '内核在跑',
            detail: snap.nodeUp ? _kernelDetail : '点顶栏启动',
          ),
          _CheckRow(
            ok: !c.platform.bridgeSupported || !snap.nodeReady
                ? null
                : snap.bridgeOnline,
            title: '桥接在线',
            detail: c.platform.bridgeSupported
                ? c.linuxBridgeHint ?? snap.heartbeatDetail
                : '当前平台暂不支持成熟桥接',
          ),
          _CheckRow(
            ok: systemNode
                ? (snap.nodeReady ? true : _systemNodeAvailable)
                : File(c.platform.nodeRuntime).existsSync(),
            title: 'Node 运行时',
            detail: systemNode ? '使用系统 PATH 中的 node' : c.platform.nodeRuntime,
          ),
          _CheckRow(
            ok: c.platform.kernelAvailable,
            title: '内核文件',
            detail: 'server.js',
          ),
          if (c.platform.bridgeSupported) ...[
            _CheckRow(
              ok: snap.bridgeListenerState,
              title: '消息监听',
              detail: !snap.bridgeOnline
                  ? '等待桥接上线'
                  : snap.bridgeListenerState == false
                      ? '监听已停止，若未恢复请重启桥接'
                      : snap.listenerLabel,
            ),
            _CheckRow(
              ok: snap.bridgeAccountOk,
              title: '微信账号',
              detail: !snap.bridgeOnline
                  ? '等待桥接上线'
                  : switch (snap.bridgeAccountOk) {
                      true => '账号已确认',
                      false when !snap.bridgeLowIntegrity => '请打开所选账号的主窗口',
                      false => '账号待确认',
                      null => '等待账号确认',
                    },
            ),
            _CheckRow(
              ok: snap.automationReady,
              title: '窗口自动化',
              detail: snap.automationDetail(windows: c.platform.isWindows),
            ),
            if (c.platform.isWindows &&
                snap.bridgeOnline &&
                (snap.bridgeIntegrity != 'unknown' ||
                    snap.wechatIntegrity != 'unknown'))
              _CheckRow(
                ok: snap.bridgeUiaState == 'permission_mismatch' ? false : null,
                title: '进程完整性级别',
                detail: snap.integrityDetail,
              ),
          ],
          _CheckRow(
            ok: !snap.nodeReady
                ? null
                : !snap.needsKey || snap.hasKey || snap.mock,
            title: '模型 Key',
            detail: !snap.nodeReady
                ? '等待内核返回模型配置'
                : !snap.needsKey
                    ? '当前模型不需要 Key'
                    : snap.mock
                        ? '演示模式'
                        : snap.hasKey
                            ? '已配置'
                            : '去设置页填写',
          ),
          const SizedBox(height: 4),
          Small(
            _busy ? '正在刷新诊断状态…' : '检查结果只反映当前本机状态。',
            color: _busy ? colors.accent : colors.muted,
          ),
        ],
      ),
    );
  }

  void _clearLogView() {
    c.clearLogs();
    setState(() {});
  }

  Future<void> _copyLogView() =>
      Clipboard.setData(ClipboardData(text: _filteredLogs().join('\n')));

  Widget _logCard(LauncherColors colors) {
    final rows = _filteredLogs();
    return LauncherCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Container(
            padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: colors.line)),
            ),
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                const H2('内核日志'),
                Small('桥接日志在微信桥接页'),
                LauncherCheckbox(
                  value: _onlyErrors,
                  onChanged: (value) => setState(() => _onlyErrors = value),
                  label: '仅异常',
                ),
                SizedBox(
                  width: 140,
                  child: LauncherInputHeight(
                      child: TextField(
                    controller: _search,
                    style: TextStyle(
                      color: colors.text,
                      fontSize: LauncherTokens.body,
                    ),
                    decoration: const InputDecoration(hintText: '搜索关键字'),
                    onChanged: (_) => setState(() {}),
                  )),
                ),
                LauncherCombo(
                  value: _tail == 0 ? '全部' : '尾部 $_tail',
                  items: const <String>['尾部 500', '尾部 2000', '全部'],
                  width: 104,
                  onChanged: (value) => setState(() {
                    _tail = switch (value) {
                      '尾部 2000' => 2000,
                      '全部' => 0,
                      _ => 500,
                    };
                  }),
                ),
                LauncherButton(
                  '清屏',
                  kind: LauncherButtonKind.top,
                  onPressed: _clearLogView,
                ),
                LauncherButton(
                  '复制',
                  kind: LauncherButtonKind.top,
                  onPressed: _copyLogView,
                ),
              ],
            ),
          ),
          Expanded(
            child: rows.isEmpty
                ? Center(
                    child: Small(
                      _onlyErrors ? '没有异常日志。' : '还没有内核日志。',
                      textAlign: TextAlign.center,
                    ),
                  )
                : Scrollbar(
                    controller: _logScroll,
                    child: ListView.builder(
                      controller: _logScroll,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      itemCount: rows.length,
                      itemBuilder: (context, index) {
                        final line = rows[index];
                        final error = _looksLikeError(line);
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(
                            line,
                            style: TextStyle(
                              color: error ? colors.bad : colors.text2,
                              fontSize: 11.5,
                              fontFamily: 'Cascadia Mono',
                              fontFamilyFallback: const <String>[
                                'Consolas',
                                'monospace',
                              ],
                              height: 1.35,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _pathsCard(LauncherColors colors) {
    return LauncherCard(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const Label('路径与占用'),
          const SizedBox(height: 8),
          _PathRow(label: '数据目录', value: c.platform.dataDirectory),
          if (c.platform.isLinux && !c.platform.isWindows) ...[
            _PathRow(label: '内核日志', value: c.platform.kernelLogPath),
            _PathRow(label: '桥接日志', value: c.platform.bridgeLogPath),
          ] else
            _PathRow(label: '启动器日志', value: c.platform.logPath),
        ],
      ),
    );
  }

  Widget _runtimeCard(LauncherColors colors) {
    final snap = c.snapshot;
    return LauncherCard(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Label('运行与通道'),
          const SizedBox(height: 8),
          ValueText(
            '内核 node ${snap.nodeUp ? '运行中' : '未运行'}',
            bold: false,
          ),
          const SizedBox(height: 4),
          ValueText(
            '桥接 ${snap.bridgeOnline ? '在线' : '离线'}',
            bold: false,
          ),
          const SizedBox(height: 4),
          Small(
            '$_kernelDetail · ${snap.provider.isEmpty ? '模型服务未声明' : '${snap.provider}/${snap.model}'}',
          ),
        ],
      ),
    );
  }

  Widget _maintenanceCard(LauncherColors colors) {
    return LauncherCard(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final actions = Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              LauncherButton(
                '备份记忆',
                onPressed: _busy ? null : _backupMemory,
              ),
              LauncherButton(
                '恢复记忆',
                onPressed: _busy ? null : _restoreMemory,
              ),
              if (c.platform.isWindows ||
                  (c.platform.isLinux && c.platform.usesManagedRuntime))
                LauncherButton(
                  '重置全部',
                  danger: true,
                  onPressed: _busy ? null : _factoryReset,
                ),
            ],
          );
          final hint = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Label('数据维护'),
              const SizedBox(height: 5),
              Small(
                '备份默认不含 Key；恢复前会自动留一份当前记忆。',
                color: colors.dim,
              ),
            ],
          );
          if (constraints.maxWidth < 700) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                hint,
                const SizedBox(height: 10),
                actions,
              ],
            );
          }
          return Row(
            children: <Widget>[
              Expanded(child: hint),
              const SizedBox(width: 14),
              actions,
            ],
          );
        },
      ),
    );
  }
}

class _CheckRow extends StatelessWidget {
  const _CheckRow({
    required this.ok,
    required this.title,
    required this.detail,
  });

  final bool? ok;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            margin: const EdgeInsets.only(top: 2),
            width: 16,
            height: 16,
            decoration: BoxDecoration(
              color: ok == null
                  ? colors.muted
                  : ok!
                      ? colors.ok
                      : colors.bad,
              shape: BoxShape.circle,
            ),
            child: Icon(
              ok == null
                  ? Icons.remove
                  : ok!
                      ? Icons.check
                      : Icons.close,
              size: 11,
              color: colors.bg,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ValueText(title, bold: false),
                const SizedBox(height: 2),
                Small(detail, maxLines: 2),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PathRow extends StatelessWidget {
  const _PathRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(width: 82, child: Small(label)),
          Expanded(
            child: SelectableText(
              value,
              style: TextStyle(
                color: LauncherTheme.of(context).colors.text2,
                fontSize: LauncherTokens.small,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
