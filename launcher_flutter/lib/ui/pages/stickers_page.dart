import 'dart:io';
import 'dart:convert';
import 'package:path/path.dart' as p;

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/launcher_controller.dart';
import '../../app/launcher_theme.dart';
import '../../data/api/launcher_api.dart';
import '../../ui/widgets/launcher_widgets.dart';
import '../../ui/tokens/launcher_tokens.dart';

class StickersPage extends StatefulWidget {
  const StickersPage({super.key, required this.controller});
  final LauncherAppController controller;

  @override
  State<StickersPage> createState() => _StickersPageState();
}

class _StickersPageState extends State<StickersPage> {
  bool _enabled = false;
  bool _alwaysAdd = false;
  bool _saveReceived = true;
  double _probability = 70;
  String _directory = '';
  final _testChat = TextEditingController();
  final _search = TextEditingController();
  final _directoryField = TextEditingController();
  String? _selectedCategory;
  List<Map<String, dynamic>> _emotions = const <Map<String, dynamic>>[];
  bool _loading = true;
  String? _error;

  LauncherAppController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _testChat.dispose();
    _search.dispose();
    _directoryField.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      Map<String, dynamic> data;
      try {
        data = await c.api.stickersStatus();
      } catch (error) {
        // The kernel deliberately hides sticker routes while disabled. Read the
        // local library through the existing read-only scanner in that case.
        final local =
            await c.platform.localConfiguration('/api/stickers/status');
        if (local == null || local['ok'] != true) rethrow;
        data = local;
      }
      if (!mounted) return;
      setState(() {
        _enabled = data['enabled'] == true;
        _alwaysAdd = data['demandEnsure'] == true;
        _saveReceived = data['collectReceived'] == true;
        _probability =
            ((data['demandChance'] as num?)?.toDouble() ?? 0.7) * 100;
        _directory = '${data['dir'] ?? data['libraryDir'] ?? ''}';
        _directoryField.text = _directory;
        final raw = data['emotions'];
        _emotions = raw is List
            ? raw
                .whereType<Map<String, dynamic>>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
            : const <Map<String, dynamic>>[];
        _error = null;
        _loading = false;
      });
    } on LauncherApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  Future<void> _save() async {
    final ok = await c.savePatch(<String, dynamic>{
      'sticker.enabled': _enabled,
      'sticker.demandChance': _probability / 100,
      'sticker.demandEnsure': _alwaysAdd,
      'sticker.collectReceived': _saveReceived,
      'sticker.dir': _directory,
    }, done: '表情包设置已保存');
    if (!ok) throw LauncherApiException(c.statusText);
  }

  Future<void> _pickDirectory() async {
    final selected = await getDirectoryPath(confirmButtonText: '选择');
    if (selected == null) return;
    setState(() {
      _directory = selected;
      _directoryField.text = selected;
    });
    await _save();
  }

  Future<void> _testSend() async {
    try {
      final result = await c.api
          .post('/api/stickers/test', {'chat': _testChat.text.trim()});
      if (!mounted) return;
      await showAppDialog(context,
          title: result.ok ? '测试已排队' : '测试失败',
          body: result.ok ? '排队不代表送达，请到微信确认。' : result.error ?? '未知错误',
          confirm: '知道了');
    } catch (error) {
      if (mounted) {
        await showAppDialog(context,
            title: '测试失败', body: '$error', confirm: '知道了');
      }
    }
  }

  String _categoryKey(Map<String, dynamic> category) =>
      '${category['key'] ?? category['emotion'] ?? ''}';
  Map<String, dynamic>? get _currentCategory =>
      _emotions.where((e) => _categoryKey(e) == _selectedCategory).firstOrNull;

  Future<void> _mutate(String endpoint, Map<String, dynamic> body) async {
    try {
      final result =
          await c.api.post('/api/stickers/$endpoint', body, timeoutSeconds: 30);
      if (!result.ok) throw LauncherApiException(result.error ?? '操作失败');
      await _load();
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _categoryAction(String action) async {
    final current = _currentCategory;
    if (action != 'add' && current == null) return;
    final label = '${current?['label'] ?? ''}';
    if (action == 'remove') {
      if (!await showAppDialog(context,
          title: '删除分类', body: '删除「$label」分类，操作无法撤销。', danger: true)) {
        return;
      }
      await _mutate('category', {'action': action, 'label': label});
      return;
    }
    if (!mounted) return;
    final next = await showAppPrompt(context,
        title: action == 'add' ? '新分类' : '分类改名',
        label: '分类名称',
        initial: action == 'add' ? '' : label);
    if (next == null || next.isEmpty) return;
    await _mutate('category', {
      'action': action,
      'label': action == 'add' ? next : label,
      if (action == 'rename') 'newLabel': next
    });
  }

  Future<void> _upload() async {
    if (_selectedCategory == null) return;
    final files = await openFiles(acceptedTypeGroups: const [
      XTypeGroup(label: '图片', extensions: ['png', 'jpg', 'jpeg', 'gif', 'webp'])
    ]);
    for (final file in files) {
      if (await file.length() > 4 * 1024 * 1024) {
        if (mounted) setState(() => _error = '单张图片不能超过 4 MiB');
        return;
      }
      await _mutate('upload', {
        'emotion': _selectedCategory,
        'files': [
          {'name': file.name, 'data': base64Encode(await file.readAsBytes())}
        ]
      });
    }
  }

  Widget _image(Map<dynamic, dynamic> item, String emotion) {
    final path = item['path'];
    Widget broken(BuildContext context, Object error, StackTrace? stack) =>
        const Icon(Icons.broken_image_outlined, size: 34);
    if (path is String && path.isNotEmpty) {
      return Image.file(File(path),
          fit: BoxFit.contain, cacheWidth: 240, errorBuilder: broken);
    }
    final name = '${item['id'] ?? item['name'] ?? ''}';
    return Image.network(
        '${c.api.baseUrl}/api/stickers/image?emotion=${Uri.encodeComponent(emotion)}&name=${Uri.encodeComponent(name)}',
        fit: BoxFit.contain,
        cacheWidth: 240,
        errorBuilder: broken);
  }

  Widget _gallery(LauncherColors colors) {
    final current = _currentCategory;
    final query = _search.text.trim().toLowerCase();
    if (current == null) {
      final categories = _emotions
          .where((e) => '${e['label']}'.toLowerCase().contains(query))
          .toList();
      return GridView.builder(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 180,
              mainAxisExtent: 140,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10),
          itemCount: categories.length,
          itemBuilder: (context, index) {
            final item = categories[index];
            final items = item['items'];
            return InkWell(
                onTap: () => setState(() {
                      _selectedCategory = _categoryKey(item);
                      _search.clear();
                    }),
                child: LauncherCard(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Expanded(
                          child: Center(
                              child: items is List &&
                                      items.isNotEmpty &&
                                      items.first is Map
                                  ? _image(items.first as Map<dynamic, dynamic>,
                                      _categoryKey(item))
                                  : const Icon(Icons.photo_library_outlined))),
                      Small('${item['label']}', maxLines: 1),
                      Small('${item['count'] ?? 0} 张'),
                    ])));
          });
    }
    final items = (current['items'] as List? ?? [])
        .whereType<Map<dynamic, dynamic>>()
        .where((item) => '${item['name']}'.toLowerCase().contains(query))
        .toList();
    return GridView.builder(
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 180,
            mainAxisExtent: 180,
            crossAxisSpacing: 10,
            mainAxisSpacing: 10),
        itemCount: items.length,
        itemBuilder: (context, index) {
          final item = items[index];
          return LauncherCard(
              child: Column(children: [
            Expanded(child: _image(item, _selectedCategory!)),
            Small('${item['name'] ?? item['id']}', maxLines: 1),
            LauncherButton('删除图片',
                danger: true,
                onPressed: c.snapshot.nodeUp && _enabled
                    ? () async {
                        if (!await showAppDialog(context,
                            title: '删除图片', body: '删除后不可恢复。', danger: true)) {
                          return;
                        }
                        await _mutate('delete', {
                          'emotion': _selectedCategory,
                          'name': item['id'] ?? item['name']
                        });
                      }
                    : null),
          ]));
        });
  }

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    final online = c.snapshot.nodeUp;
    return AutoSaveForm(
        save: _save,
        child: PageScroll(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              PageHeader(
                title: '表情包',
                actions: <Widget>[
                  LauncherButton('打开总目录',
                      onPressed: _directory.isEmpty
                          ? c.openDataDirectory
                          : () => c.platform.openPath(_directory)),
                  RefreshButton(onPressed: _load),
                ],
              ),
              const SizedBox(height: 12),
              LauncherCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    ResponsiveColumns(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  LauncherCheckbox(
                                      value: _enabled,
                                      label: '启用表情包 · 仅前台发送',
                                      onChanged: (value) {
                                        setState(() => _enabled = value);
                                        _save();
                                      }),
                                  const SizedBox(height: 6),
                                  const Small(
                                      '发表情包会切到微信前台并占用键盘焦点。关闭后会立即取消排队的发送。'),
                                  const SizedBox(height: 16),
                                  Row(children: <Widget>[
                                    const SizedBox(
                                        width: 88, child: Label('目录')),
                                    Expanded(
                                        child: LauncherField(
                                            controller: _directoryField,
                                            onChanged: (value) =>
                                                _directory = value,
                                            hint: '尚未设置')),
                                    const SizedBox(width: 8),
                                    LauncherButton('选择…',
                                        onPressed: _pickDirectory),
                                  ]),
                                  const SizedBox(height: 14),
                                  Row(children: <Widget>[
                                    const SizedBox(
                                        width: 88, child: Label('表情包频率')),
                                    Expanded(
                                      child: Slider(
                                        value: _probability,
                                        min: 0,
                                        max: 100,
                                        divisions: 100,
                                        label: '${_probability.round()}%',
                                        onChanged: (value) => setState(
                                            () => _probability = value),
                                        onChangeEnd: (_) => _save(),
                                      ),
                                    ),
                                    SizedBox(
                                        width: 58,
                                        child:
                                            Small('${_probability.round()}%')),
                                  ]),
                                  const Small(
                                      '0% 只靠模型自觉；70% ≈ 一半多轮次提醒；100% = 每轮都提醒。'),
                                  const SizedBox(height: 8),
                                  Wrap(
                                      spacing: 12,
                                      runSpacing: 8,
                                      children: <Widget>[
                                        LauncherCheckbox(
                                            value: _alwaysAdd,
                                            label: '没写标记也补一张（必发）',
                                            onChanged: (value) {
                                              setState(
                                                  () => _alwaysAdd = value);
                                              _save();
                                            }),
                                        LauncherButton('保存频率',
                                            onPressed: _save),
                                      ]),
                                  const SizedBox(height: 10),
                                  Wrap(
                                      spacing: 10,
                                      runSpacing: 8,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: <Widget>[
                                        LauncherCheckbox(
                                            value: _saveReceived,
                                            label: '自动收集收到的表情包',
                                            onChanged: (value) {
                                              setState(
                                                  () => _saveReceived = value);
                                              _save();
                                            }),
                                        LauncherButton('打开收集文件夹',
                                            onPressed: c.openDataDirectory),
                                      ]),
                                  const SizedBox(height: 8),
                                  const Small(
                                      '保存到 data/收集的表情包，原图去重，不能还原到微信原始文件。'),
                                ]),
                          ),
                          const SizedBox(width: 20),
                          Container(width: 1, color: colors.line),
                          const SizedBox(width: 20),
                          SizedBox(
                            width: 280,
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  const H2('可选：真实消息测试'),
                                  const SizedBox(height: 6),
                                  const Small(
                                      '会向微信发一条真实消息，可能短暂切换窗口。排队不代表送达，结果请到微信确认。'),
                                  const SizedBox(height: 10),
                                  Row(children: <Widget>[
                                    const SizedBox(
                                        width: 70, child: Label('接收会话')),
                                    Expanded(
                                        child: LauncherField(
                                            controller: _testChat,
                                            hint: '联系人/群名',
                                            onChanged: (_) => setState(() {}))),
                                  ]),
                                  const SizedBox(height: 10),
                                  Align(
                                    alignment: Alignment.centerRight,
                                    child: LauncherButton('排队测试发送',
                                        kind: LauncherButtonKind.primary,
                                        onPressed: !online ||
                                                _testChat.text.trim().isEmpty
                                            ? null
                                            : _testSend),
                                  ),
                                ]),
                          ),
                        ]),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: <Widget>[
                SizedBox(
                    width: 150,
                    child: LauncherField(
                        controller: _search,
                        hint: '搜索分类或图片',
                        onChanged: (_) => setState(() {}))),
                if (_selectedCategory != null)
                  LauncherButton('返回分类',
                      onPressed: () =>
                          setState(() => _selectedCategory = null)),
                LauncherButton('+ 新分类',
                    onPressed: online && _enabled
                        ? () => _categoryAction('add')
                        : null),
                LauncherButton('分类改名',
                    onPressed: online &&
                            _enabled &&
                            _selectedCategory?.startsWith('x:') == true
                        ? () => _categoryAction('rename')
                        : null),
                LauncherButton('删除分类',
                    danger: true,
                    onPressed: online &&
                            _enabled &&
                            _selectedCategory?.startsWith('x:') == true
                        ? () => _categoryAction('remove')
                        : null),
                LauncherButton('上传图片…',
                    onPressed: online && _enabled && _currentCategory != null
                        ? _upload
                        : null),
                LauncherButton('导入预设表情包',
                    onPressed: online && _enabled
                        ? () => _mutate('import-presets', {})
                        : null),
                LauncherButton('打开本分类文件夹',
                    onPressed: _currentCategory == null
                        ? null
                        : () async {
                            final category = _currentCategory!;
                            await c.platform.openPath(
                                p.join(_directory, '${category['label']}'));
                          }),
              ]),
              const SizedBox(height: 12),
              LauncherCard(
                padding: const EdgeInsets.all(12),
                child: SizedBox(
                  height: MediaQuery.sizeOf(context).width >= 1200 &&
                          MediaQuery.sizeOf(context).height >= 900
                      ? 250
                      : 330,
                  child: _loading
                      ? Center(
                          child:
                              CircularProgressIndicator(color: colors.accent))
                      : _error != null
                          ? Center(
                              child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                  Icon(Icons.broken_image_outlined,
                                      size: 26, color: colors.dim),
                                  const SizedBox(height: 8),
                                  Small('无法读取图库', color: colors.text2),
                                  const SizedBox(height: 4),
                                  SizedBox(
                                      width: 520,
                                      child: Small(_error!,
                                          textAlign: TextAlign.center)),
                                  const SizedBox(height: 8),
                                  LauncherButton('重试', onPressed: _load),
                                ]))
                          : _emotions.isEmpty
                              ? Center(
                                  child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                      Icon(Icons.photo_library_outlined,
                                          size: 28, color: colors.dim),
                                      const SizedBox(height: 8),
                                      const Small('还没有表情包分类'),
                                      const SizedBox(height: 8),
                                      LauncherButton('打开数据目录',
                                          onPressed: c.openDataDirectory),
                                    ]))
                              : _gallery(colors),
                ),
              ),
              if (!online) ...<Widget>[
                const SizedBox(height: 8),
                const Small('内核未启动：仍可打开数据目录和修改本地外观，图库可以离线查看；真实发送需要内核和桥接。'),
              ],
            ],
          ),
        ));
  }
}
