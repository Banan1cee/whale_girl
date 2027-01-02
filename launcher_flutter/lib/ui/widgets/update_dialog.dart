import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../../app/launcher_controller.dart';
import '../../app/launcher_theme.dart';
import '../../data/api/launcher_update.dart';
import '../../data/api/launcher_update_policy.dart';
import '../../data/api/windows_update.dart';
import '../../data/theme/launcher_theme_package.dart' show contrastRatio;
import '../../platform/launcher_window.dart';
import '../tokens/launcher_tokens.dart';
import 'launcher_links.dart';
import 'launcher_markdown.dart';
import 'launcher_widgets.dart';

bool _showingUpdate = false;

Future<void> showUpdateDialog(
    BuildContext context, LauncherAppController controller,
    {bool automatic = false}) async {
  if (_showingUpdate || controller.version.isEmpty) return;
  final request = controller.checkForUpdates();
  if (automatic) {
    final LauncherUpdateDecision decision;
    try {
      decision = await request;
    } catch (_) {
      // 启动时网络异常不打断使用，手动检查时显示错误。
      return;
    }
    if (!decision.hasUpdate) return;
    if (!context.mounted || _showingUpdate) return;
    // 阻断策略必须让用户看到；普通更新若已有其它弹窗打开则不叠加。
    if (Navigator.canPop(context) && !decision.blocking) return;
  }
  _showingUpdate = true;
  try {
    await showLauncherDialog<void>(
        variant: 'update',
        title: '检查更新',
        context: context,
        barrierDismissible: false,
        builder: (_) => UpdateDialog(controller: controller, request: request));
  } finally {
    _showingUpdate = false;
  }
}

class UpdateDialog extends StatefulWidget {
  const UpdateDialog(
      {super.key,
      required this.controller,
      required this.request,
      this.downloadsDirectory = getDownloadsDirectory,
      this.createClient = http.Client.new,
      this.onExit});
  final Future<Directory?> Function() downloadsDirectory;
  final http.Client Function() createClient;
  final LauncherAppController controller;
  final Future<LauncherUpdateDecision> request;

  /// 测试可注入；默认在退出前尽量保存设置，再停止内核与启动器。
  final Future<void> Function()? onExit;

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  bool _expanded = false;
  bool _busy = false;
  bool _installing = false;
  String? _fullReason;
  File? _saved;
  http.Client? _client;

  @override
  void dispose() {
    _client?.close();
    super.dispose();
  }

  String _message = '';

  double? get _downloadProgress {
    final match = RegExp(r'^正在下载 (\d+)%').firstMatch(_message);
    return match == null ? null : int.parse(match[1]!) / 100;
  }

  bool _slim = false;
  bool _checking = true;

  @override
  void initState() {
    super.initState();
    _choosePackage();
  }

  Future<Directory> _downloadDirectory() async {
    try {
      final directory = await widget.downloadsDirectory();
      if (directory != null && directory.isAbsolute) return directory;
    } catch (_) {
      // 系统已重定向下载目录时不能猜测用户主目录，也不能退到临时目录。
    }
    throw const FormatException('无法定位系统“下载”文件夹，请检查文件夹设置或打开发布页下载。');
  }

  Future<void> _openDownloads() async {
    try {
      final dir = await _downloadDirectory();
      await widget.controller.platform.openPath(dir.path);
    } catch (_) {
      if (mounted) setState(() => _message = '无法打开系统“下载”文件夹，请在文件资源管理器中查看。');
    }
  }

  Future<void> _choosePackage() async {
    try {
      final update = (await widget.request).release;
      if (update == null || !mounted) return;
      final root = widget.controller.platform.rootDirectory;
      if (!Platform.isWindows) {
        _slim = await update.preferSlim(root);
        return;
      }
      _fullReason = await update.windowsFullReason(root);
      _slim = _fullReason == null;
      if (update.packages.isEmpty || !mounted) return;

      // 已下载完整包（含精简包回退）时，即使本机可复用运行库也不必再下精简包。
      final dir = await _downloadDirectory();
      for (final slim in [if (_slim) true, false]) {
        final pkg = update.packages[slim ? 'slim' : 'full'];
        if (pkg == null) continue;
        final saved = await WindowsUpdate.cached(dir, pkg);
        if (saved != null) {
          _saved = saved;
          _slim = slim;
          break;
        }
      }
    } catch (_) {
      // 清单错误由弹窗统一展示。目录暂时不可用时，点击更新会重试定位并提示原因。
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _exitApp() async {
    final custom = widget.onExit;
    if (custom != null) {
      await custom();
      return;
    }
    try {
      await AutoSaveForm.flushAll(timeout: const Duration(seconds: 5));
    } catch (_) {
      // 强制退出不应被未保存的表单卡住；正常关闭路径仍会等待保存结果。
    }
    await widget.controller.shutdownForExit();
    await closeLauncherWindow(widget.controller.platform);
  }

  Future<void> _apply(LauncherUpdate release, {bool full = false}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      if (full) {
        _slim = false;
        _saved = null;
      }
      _message = '正在校验更新信息…';
    });
    final client = widget.createClient();
    _client = client;
    bool cancelled() => !mounted || _client != client;
    try {
      final dir = await _downloadDirectory();
      if (cancelled()) return;
      final setup = await WindowsUpdate(
        release,
        client,
        downloads: dir,
        log: (message) => widget.controller.appendUiLog('W', '更新 · $message'),
        cancelled: cancelled,
      ).download(
          (value) {
            if (!cancelled() && value != _message) {
              setState(() => _message = value);
            }
          },
          root: widget.controller.platform.rootDirectory,
          forceFull: !_slim,
          onFallback: () {
            if (!cancelled()) setState(() => _slim = false);
          });
      if (cancelled()) return;
      setState(() {
        _saved = setup.file;
        _installing = true;
        _message = '下载校验完成，正在保存设置…';
      });
      if (!await AutoSaveForm.flushAll(timeout: const Duration(seconds: 8))) {
        throw const FormatException('还有设置未保存，请先重试保存。');
      }
      if (!mounted) return;
      setState(() => _message = '正在等待安装助手确认…');
      await setup.install(widget.controller.platform.rootDirectory,
          onReady: () async {
        if (mounted) {
          setState(() => _message = '安装助手已就绪，正在退出鲸鲸…');
          // 下载期间窗口可能被最小化，暂停绘制不能耗尽安装助手的等待时间。
          await WidgetsBinding.instance.endOfFrame
              .timeout(const Duration(seconds: 1), onTimeout: () {});
        }
        await widget.controller.shutdownForExit();
        await closeLauncherWindow(widget.controller.platform);
      });
    } on FormatException catch (error) {
      if (!cancelled()) {
        _message = error.message;
      }
    } catch (error) {
      if (!cancelled()) {
        widget.controller.appendUiLog(
            'W', '更新 · ${_installing ? "安装" : "下载"}失败（${error.runtimeType}）');
        _message = _installing ? '未能完成安装，请打开下载目录手动安装。' : '更新失败，请重试或打开发布页手动下载。';
      }
    } finally {
      client.close();
      _client = null;
      if (mounted) {
        setState(() {
          _busy = false;
          _installing = false;
        });
      }
    }
  }

  Widget _windowsSummary(
      BuildContext context, LauncherUpdate update, ReleasePackage? selected) {
    final colors = LauncherTheme.of(context).colors;
    final full = update.packages['full'];
    final saved = _saved;
    final style = Theme.of(context)
        .textTheme
        .bodyMedium!
        .copyWith(color: colors.muted, height: 1.6);
    String size(ReleasePackage package) =>
        '${(package.bytes / 1048576).toStringAsFixed(1)} MiB';
    final fallback = full == null ? '完整包' : '完整包（${size(full)}）';
    final reason = _fullReason;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(
          spacing: 12,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            H2(_slim ? '精简包' : '完整包', role: 'value'),
            if (selected != null) Label(size(selected), color: colors.text2),
          ]),
      const SizedBox(height: 6),
      if (reason != null) Text('$reason。', style: style),
      if (saved != null)
        Text('系统“下载”文件夹中已有 ${saved.uri.pathSegments.last}，安装前会再次校验。',
            style: style)
      else ...[
        if (_slim)
          Text('复用本机运行库。下载失败时，自动改用$fallback。', style: style)
        else if (reason == null)
          Text('同时更新鲸鲸和本机运行库。', style: style),
        if (!_busy) Text('安装包保留在系统“下载”文件夹。更新完成后，鲸鲸会自动重启。', style: style),
      ],
    ]);
  }

  String _title(LauncherUpdatePolicy policy, LauncherUpdate? release) {
    if (policy == LauncherUpdatePolicy.kill) return '版本已停用';
    if (policy == LauncherUpdatePolicy.force && release != null) {
      return '需要更新到 ${release.version}';
    }
    return release == null ? '检查更新' : '发现新版本 ${release.version}';
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<LauncherUpdateDecision>(
      future: widget.request,
      builder: (context, snapshot) {
        final decision = snapshot.data;
        final release = decision?.release;
        final policy = decision?.policy ?? LauncherUpdatePolicy.none;
        final blocking = policy == LauncherUpdatePolicy.force ||
            policy == LauncherUpdatePolicy.kill;
        final warning = decision?.warning ?? '';
        final theme = LauncherTheme.of(context);
        final colors = theme.colors;
        final surface = theme.tokens.dialogSurface ?? colors.popupBg;
        Color ink(Color color) {
          if (contrastRatio(color, surface) >= 4.5) return color;
          final toned = Color.lerp(color, colors.text, .2)!;
          return contrastRatio(toned, surface) >= 4.5 ? toned : colors.text;
        }

        final current = widget.controller.version;
        final windowsUpdate = Platform.isWindows && release != null;
        final windowsTitle = windowsUpdate && !blocking;
        final title = _title(policy, release);
        final secondary =
            windowsUpdate ? LauncherButtonKind.top : LauncherButtonKind.ghost;
        final selected = release?.packages[_slim ? 'slim' : 'full'];
        return PopScope(
          canPop: !_busy && !blocking,
          child: LauncherDialog(
            danger: policy == LauncherUpdatePolicy.kill,
            title: windowsTitle
                ? Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 16,
                    runSpacing: 6,
                    children: [
                        Text(title,
                            style: Theme.of(context)
                                .textTheme
                                .titleLarge
                                ?.copyWith(color: colors.text)),
                        Text('当前版本 $current',
                            style: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.copyWith(color: colors.muted)),
                      ])
                : H2(title),
            actions: [
              if (_message.isNotEmpty)
                SizedBox(
                    width: double.infinity,
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Small(_message,
                              color: _busy ? colors.text2 : ink(colors.bad)),
                          if (_busy) ...[
                            const SizedBox(height: 8),
                            LinearProgressIndicator(value: _downloadProgress),
                            const SizedBox(height: 8),
                            const Small('退出后请确认 Windows 管理员授权，安装完成后鲸鲸会自动打开。'),
                          ],
                        ])),
              if (_busy && !_installing)
                LauncherButton('取消下载', onPressed: () {
                  _client?.close();
                  _client = null;
                  if (!blocking) {
                    Navigator.pop(context);
                  } else if (mounted) {
                    // 强制/熔断态取消下载只是停止这次下载，不能借机关闭弹窗继续用旧版。
                    setState(() {
                      _message = '已取消下载，请完成更新后继续使用。';
                    });
                  }
                }),
              if (!_busy) ...[
                if (blocking)
                  LauncherButton('退出应用',
                      danger: policy == LauncherUpdatePolicy.kill,
                      onPressed: _exitApp)
                else
                  LauncherButton('关闭',
                      kind: secondary, onPressed: () => Navigator.pop(context)),
                LauncherButton('打开发布页',
                    kind: blocking && !Platform.isWindows
                        ? LauncherButtonKind.primary
                        : secondary,
                    onPressed: () => openLauncherLink(context,
                        release?.releasePage ?? LauncherUpdate.releases)),
                if (release != null &&
                    !Platform.isWindows &&
                    !_checking &&
                    release.asset.isNotEmpty)
                  LauncherButton('下载当前系统版本',
                      onPressed: () => openLauncherLink(
                          context,
                          selected == null
                              ? release.downloadUrl
                              : '${LauncherUpdate.releases}/download/${release.platform}-v${release.version}/${selected.name}')),
                if (release != null && _slim && !_checking)
                  LauncherButton('下载完整包',
                      onPressed: () => Platform.isWindows
                          ? _apply(release, full: true)
                          : openLauncherLink(context, release.downloadUrl)),
                if (_saved != null && Platform.isWindows)
                  LauncherButton('打开下载目录',
                      kind: secondary, onPressed: _openDownloads),
                if (release != null && Platform.isWindows && !_checking)
                  LauncherButton(_saved != null ? '继续安装' : '立即更新',
                      kind: LauncherButtonKind.primary,
                      onPressed: () => _apply(release)),
              ],
            ],
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (snapshot.hasError)
                    const Small('获取失败，请检查网络后重试。')
                  else if (snapshot.connectionState != ConnectionState.done)
                    const Small('正在检查更新…')
                  else if (release == null)
                    Small('当前版本 $current，暂无可用更新。')
                  else ...[
                    if (!windowsTitle) Small('当前版本 $current'),
                    if (policy == LauncherUpdatePolicy.kill) ...[
                      const SizedBox(height: 8),
                      SelectableText(
                          (decision?.message.isNotEmpty ?? false)
                              ? decision!.message
                              : '这个版本存在已知的严重问题，请下载最新版。',
                          style: TextStyle(
                              color: colors.bad,
                              fontSize: LauncherTokens.body,
                              height: 1.5)),
                      const SizedBox(height: 6),
                      Small('当前版本已被停用，请安装最新版后再继续使用。', color: colors.bad),
                    ],
                    if (policy == LauncherUpdatePolicy.force) ...[
                      const SizedBox(height: 6),
                      Small(
                          '当前版本 v$current 已停止支持，需要更新到 v${release.version}；更新完成前无法继续启动内核与桥接。',
                          color: colors.warn),
                    ],
                    if (warning.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: colors.warn.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                              color: colors.warn.withValues(alpha: 0.45)),
                        ),
                        child: SelectableText('更新提示：$warning',
                            style: TextStyle(
                                color: colors.text,
                                fontSize: LauncherTokens.body,
                                height: 1.5)),
                      ),
                    ],
                    if (!windowsTitle || warning.isNotEmpty)
                      const SizedBox(height: 12),
                    if (release.notes.isNotEmpty)
                      LauncherMarkdown(data: release.notes),
                    if (!Platform.isWindows) ...[
                      if (_checking)
                        const Small('正在检查运行环境…')
                      else if (selected != null) ...[
                        Small(
                            '更新方式  ${_slim ? "精简升级" : "完整包"}    下载大小  ${(selected.bytes / 1048576).toStringAsFixed(1)} MiB'),
                        if (Platform.isLinux)
                          Small(_slim ? '可以复用已有运行环境' : '使用完整包更新运行环境'),
                      ],
                    ],
                    if (release.details.isNotEmpty) ...[
                      LauncherButton(_expanded ? '收起详情' : '详细更新',
                          kind: secondary,
                          foregroundColor:
                              windowsUpdate ? ink(colors.accent) : null,
                          padding: windowsUpdate ? EdgeInsets.zero : null,
                          onPressed: () =>
                              setState(() => _expanded = !_expanded)),
                      if (_expanded) LauncherMarkdown(data: release.details),
                    ],
                    if (Platform.isWindows) ...[
                      if (release.notes.isNotEmpty ||
                          release.details.isNotEmpty)
                        const SizedBox(height: 18),
                      if (_checking)
                        const Small('正在检查运行环境…')
                      else
                        _windowsSummary(context, release, selected),
                    ],
                  ],
                ]),
          ),
        );
      });
}
