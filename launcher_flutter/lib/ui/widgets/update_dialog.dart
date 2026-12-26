import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../../app/launcher_controller.dart';
import '../../data/api/launcher_update.dart';
import '../../data/api/windows_update.dart';
import 'launcher_links.dart';
import 'launcher_widgets.dart';

bool _showingUpdate = false;

Future<void> showUpdateDialog(
    BuildContext context, LauncherAppController controller,
    {bool automatic = false}) async {
  if (_showingUpdate || controller.version.isEmpty) return;
  final request = controller.checkForUpdates();
  if (automatic) {
    try {
      if (await request == null) return;
    } catch (_) {
      // 启动时网络异常不打断使用，手动检查时显示错误。
      return;
    }
    if (!context.mounted || _showingUpdate || Navigator.canPop(context)) return;
  }
  _showingUpdate = true;
  try {
    await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => UpdateDialog(controller: controller, request: request));
  } finally {
    _showingUpdate = false;
  }
}

class UpdateDialog extends StatefulWidget {
  const UpdateDialog(
      {super.key, required this.controller, required this.request});
  final LauncherAppController controller;
  final Future<LauncherUpdate?> request;

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  bool _expanded = false;
  bool _busy = false;
  bool _installing = false;
  http.Client? _client;

  @override
  void dispose() {
    _client?.close();
    super.dispose();
  }

  String _message = '';

  bool _slim = false;
  bool _checking = true;
  bool _downloadFailed = false;

  @override
  void initState() {
    super.initState();
    _choosePackage();
  }

  Future<void> _choosePackage() async {
    try {
      final update = await widget.request;
      if (update == null || !mounted) return;
      final root = widget.controller.platform.rootDirectory;
      final slim = Platform.isWindows
          ? update.packages.containsKey('slim') &&
              await WindowsUpdate.canReuseRuntime(root, update.runtimeId)
          : await update.preferSlim(root);
      if (mounted) setState(() => _slim = slim);
    } catch (_) {
      // 获取失败由更新弹窗统一展示。
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _apply(LauncherUpdate release, {bool full = false}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _downloadFailed = false;
      _message = '';
    });
    final client = http.Client();
    _client = client;
    File? setup;
    try {
      setup = await WindowsUpdate(
        release,
        client,
        log: (message) => widget.controller.appendUiLog('W', '更新 · $message'),
        cancelled: () => !mounted || _client != client,
      ).download(
          (value) {
            if (mounted && value != _message) setState(() => _message = value);
          },
          root: widget.controller.platform.rootDirectory,
          forceFull: full || !_slim,
          onFallback: () {
            if (mounted) setState(() => _slim = false);
          });
      if (!mounted || _client == null) return;
      setState(() {
        _installing = true;
        _message = '正在准备安装…';
      });
      if (!await AutoSaveForm.flushAll(timeout: const Duration(seconds: 8))) {
        throw const FormatException('还有设置未保存，请先重试保存。');
      }
      if (!mounted) return;
      await WindowsUpdate.install(
          setup, widget.controller.platform.rootDirectory);
      setup = null;
      await widget.controller.shutdownForExit();
      exit(0);
    } on FormatException catch (error) {
      _downloadFailed = !_installing;
      _message = error.message;
    } catch (_) {
      _downloadFailed = !_installing;
      _message = '更新失败，请重试或打开发布页手动下载。';
    } finally {
      client.close();
      _client = null;
      if (mounted) {
        setState(() {
          _busy = false;
          _installing = false;
        });
      }
      if (setup != null) {
        try {
          await setup.parent.delete(recursive: true);
        } on FileSystemException {
          // 文件仍被系统占用时由临时目录清理。
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<LauncherUpdate?>(
      future: widget.request,
      builder: (context, snapshot) {
        final release = snapshot.data;
        final current = widget.controller.version;
        final policy = release?.policyFor(current) ?? UpdatePolicy.ok;
        final fullPackage = release?.packages['full'];
        final selected = release?.packages[_slim ? 'slim' : 'full'];
        return PopScope(
          canPop: !_busy,
          child: LauncherDialog(
            title: H2(release == null ? '检查更新' : '发现新版本 ${release.version}'),
            actions: [
              if (_busy && !_installing)
                LauncherButton('取消下载', onPressed: () {
                  _client?.close();
                  _client = null;
                  Navigator.pop(context);
                }),
              if (!_busy) ...[
                LauncherButton(policy.blocksStart ? '返回启动器' : '关闭',
                    onPressed: () => Navigator.pop(context)),
                LauncherButton('打开发布页',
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
                if (_downloadFailed && release != null && Platform.isWindows)
                  LauncherButton('浏览器下载完整包',
                      onPressed: () =>
                          openLauncherLink(context, release.downloadUrl)),
                if (release != null && _slim && !_checking)
                  LauncherButton('下载完整包',
                      onPressed: () => Platform.isWindows
                          ? _apply(release, full: true)
                          : openLauncherLink(context, release.downloadUrl)),
                if (release != null && Platform.isWindows && !_checking)
                  LauncherButton('立即更新',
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
                    Small('当前版本 $current'),
                    if (policy.blocksStart)
                      Small(policy == UpdatePolicy.kill
                          ? '此版本已停用，需要更新后才能启动内核或桥接。仍可返回启动器备份数据。'
                          : '此版本需要更新后才能启动内核或桥接。仍可返回启动器备份数据。'),
                    if (_checking)
                      const Small('正在检查运行环境…')
                    else if (selected != null) ...[
                      Small(
                          '更新方式  ${_slim ? "精简升级" : "完整包"}    下载大小  ${(selected.bytes / 1048576).toStringAsFixed(1)} MiB'),
                      if (Platform.isWindows || Platform.isLinux)
                        Small(_slim ? '可以复用已有运行环境' : '使用完整包更新运行环境'),
                      if (_slim && Platform.isWindows)
                        Small(fullPackage == null
                            ? '精简包不可用时会尝试下载完整包，可能需要更多流量。'
                            : '精简包下载失败时会自动改用完整包（${(fullPackage.bytes / 1048576).toStringAsFixed(1)} MiB）。'),
                    ],
                    const SizedBox(height: 12),
                    SelectableText(release.notes),
                    if (Platform.isWindows)
                      const Small('校验通过后将退出鲸鲸，覆盖当前安装目录并重新启动。'),
                    if (release.details.isNotEmpty) ...[
                      LauncherButton(_expanded ? '收起详情' : '详细更新',
                          onPressed: () =>
                              setState(() => _expanded = !_expanded)),
                      if (_expanded) SelectableText(release.details),
                    ],
                  ],
                  if (_message.isNotEmpty) Small(_message),
                  if (_busy) const LinearProgressIndicator(),
                ]),
          ),
        );
      });
}
