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
  final request = LauncherUpdate.check(
      controller.platform.rootDirectory, controller.version);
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

  Future<void> _apply(LauncherUpdate release) async {
    if (_busy) return;
    setState(() => _busy = true);
    final client = http.Client();
    _client = client;
    File? setup;
    try {
      setup = await WindowsUpdate(release, client).download((value) {
        if (mounted && value != _message) setState(() => _message = value);
      }, root: widget.controller.platform.rootDirectory);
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
      widget.controller.shutdownForExit();
      exit(0);
    } on FormatException catch (error) {
      _message = error.message;
    } catch (_) {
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
                LauncherButton('关闭', onPressed: () => Navigator.pop(context)),
                LauncherButton('打开发布页',
                    onPressed: () => openLauncherLink(context,
                        release?.releasePage ?? LauncherUpdate.releases)),
                if (release != null &&
                    !Platform.isWindows &&
                    release.asset.isNotEmpty)
                  LauncherButton('下载当前系统版本',
                      onPressed: () =>
                          openLauncherLink(context, release.downloadUrl)),
                if (release != null && Platform.isWindows)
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
