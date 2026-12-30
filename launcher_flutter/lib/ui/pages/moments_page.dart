import 'dart:async';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/launcher_controller.dart';
import '../../app/launcher_theme.dart';
import '../../data/api/launcher_api.dart';
import '../../ui/widgets/launcher_widgets.dart';

class MomentsPage extends StatefulWidget {
  const MomentsPage({super.key, required this.controller});
  final LauncherAppController controller;

  @override
  State<MomentsPage> createState() => _MomentsPageState();
}

class _MomentsPageState extends State<MomentsPage> {
  bool _enabled = false;
  bool _scheduled = false;
  bool _moodImages = true;
  bool _onlySelf = false;
  final _formKey = GlobalKey<AutoSaveFormState>();
  late final InputRules _publishRules = {
    _hoursField: numberRule('发表间隔', null, null, integer: false, positive: true),
    _dailyField: numberRule('每天最多', 0, null),
  };
  late final InputRules _queryRules = {
    _keyword: lengthRule('正文关键词', 100),
    _publisher: lengthRule('发布者内部 ID', 120),
    _manualPublisher: lengthRule('发布者昵称', 120),
    _comment: lengthRule('评论内容', 1000),
    _replyTo: lengthRule('被回复者昵称', 120),
  };
  final _hoursField = TextEditingController();
  final _dailyField = TextEditingController();
  final _keyword = TextEditingController();
  final _publisher = TextEditingController();
  final _manualPublisher = TextEditingController();
  final _comment = TextEditingController();
  final _replyTo = TextEditingController();
  List<Map<String, dynamic>> _posts = const <Map<String, dynamic>>[];
  bool _reading = false;
  String? _readError;
  bool _autoLike = false;
  int _autoReadHours = 0;
  String _autoStatus = '正在读取自动策略…';
  String _action = 'like';

  LauncherAppController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _loadSettings();
    _loadAutoSettings();
    _loadLatest();
  }

  @override
  void dispose() {
    _hoursField.dispose();
    _dailyField.dispose();
    _keyword.dispose();
    _publisher.dispose();
    _manualPublisher.dispose();
    _comment.dispose();
    _replyTo.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    try {
      final data = await c.api.get('/api/moments/publish-settings');
      final value = data.data['settings'] is Map<String, dynamic>
          ? data.data['settings'] as Map<String, dynamic>
          : data.data;
      if (!mounted) return;
      setState(() {
        _enabled = value['featureEnabled'] == true;
        _scheduled = value['enabled'] == true;
        _moodImages = value['withImage'] != false;
        _hoursField.text = (value['interval'] as num? ?? 6).toString();
        _dailyField.text = (value['maxPerDay'] as num? ?? 1).toInt().toString();
      });
    } catch (error) {
      if (mounted) setState(() => _readError = '读取发表设置失败：$error');
    }
  }

  Future<void> _loadAutoSettings() async {
    try {
      final result = await c.api.get('/api/moments/settings');
      if (!result.ok) {
        throw LauncherApiException(result.error ?? '读取自动策略失败');
      }
      final data = result.data['settings'] is Map<String, dynamic>
          ? result.data['settings'] as Map<String, dynamic>
          : result.data;
      if (!mounted) return;
      setState(() {
        _autoLike = data['autoLike'] == true;
        _autoReadHours = (data['autoReadEveryHours'] as num?)?.toInt() ?? 0;
        _autoStatus = _autoLike
            ? '自动点赞已开，每天最多 ${data['autoLikeMaxPerDay'] ?? 0} 条。'
            : '自动点赞已关。';
      });
    } catch (error) {
      if (mounted) setState(() => _autoStatus = '读取自动策略失败：$error');
    }
  }

  Future<void> _saveAutoSettings() async {
    try {
      final result = await c.api.post('/api/moments/settings', {
        'moments.autoLike': _autoLike,
        'moments.autoReadEveryHours': _autoReadHours,
      });
      if (!result.ok) {
        throw LauncherApiException(result.error ?? '保存自动策略失败');
      }
      if (mounted) setState(() => _autoStatus = '自动策略已保存。');
    } catch (error) {
      if (mounted) setState(() => _autoStatus = '保存失败：$error');
    }
  }

  Future<void> _loadLatest() async {
    try {
      final result = await c.api.get('/api/moments/latest');
      if (!result.ok) return;
      final snapshot = result.data['snapshot'];
      if (snapshot is! Map<String, dynamic>) return;
      final raw = snapshot['items'] ?? snapshot['posts'];
      if (raw is! List || !mounted) return;
      setState(() {
        _posts = raw
            .whereType<Map<String, dynamic>>()
            .map(Map<String, dynamic>.from)
            .toList(growable: false);
      });
    } catch (_) {
      // The latest snapshot is optional; explicit reads still surface errors.
    }
  }

  Future<void> _save() async {
    checkInputs(_publishRules);
    final result = await c.api.post('/api/moments/publish-settings', {
      'featureEnabled': _enabled,
      'enabled': _scheduled,
      'withImage': _moodImages,
      'interval': double.parse(_hoursField.text.trim()),
      'maxPerDay': int.parse(_dailyField.text.trim()),
    });
    if (!result.ok) {
      if (mounted) setState(() => _readError = result.error);
      throw LauncherApiException(result.error ?? '保存失败');
    }
  }

  Future<void> _publishNow() async {
    if (!await showAppDialog(context,
        title: '立即发表',
        body: '根据近期聊天生成并真实发表一条朋友圈，执行后请在微信中确认。',
        confirm: '生成并发表')) {
      return;
    }
    try {
      await _save();
      final result = await c.api.post('/api/moments/publish-test',
          {'confirm': true, 'withImage': _moodImages});
      if (!result.ok) throw LauncherApiException(result.error ?? '发表失败');
    } catch (error) {
      if (mounted) setState(() => _readError = '$error');
    }
  }

  Future<void> _openImageFolder(String emotion) async {
    try {
      final result =
          await c.api.post('/api/moments/publish-folder', {'emotion': emotion});
      if (!result.ok) throw LauncherApiException(result.error ?? '打开失败');
      final directory = result.data['dir'];
      if (directory is! String || directory.isEmpty) {
        throw StateError('没有返回图片目录');
      }
      await c.platform.openPath(directory);
    } catch (error) {
      if (mounted) setState(() => _readError = '$error');
    }
  }

  Future<void> _read() async {
    setState(() {
      _reading = true;
      _readError = null;
    });
    try {
      checkInputs({
        for (final field in [_keyword, _publisher]) field: _queryRules[field]!
      });
      final request = await c.api.post('/api/moments/read', {
        'limit': 20,
        'keyword': _keyword.text.trim(),
        'username': _publisher.text.trim(),
        'own': _onlySelf,
      });
      if (!request.ok) throw LauncherApiException(request.error ?? '读取请求失败');
      final id = request.data['id'];
      if (id == null) throw const LauncherApiException('读取请求未返回任务 ID');
      final snapshot = await _waitMomentResult('$id');
      final raw = snapshot['posts'] ?? snapshot['items'];
      if (!mounted) return;
      setState(() {
        _reading = false;
        _posts = raw is List
            ? raw
                .whereType<Map<String, dynamic>>()
                .map((item) => Map<String, dynamic>.from(item))
                .toList()
            : const <Map<String, dynamic>>[];
      });
    } on LauncherApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _reading = false;
        _readError = error.message;
      });
    }
  }

  Future<Map<String, dynamic>> _waitMomentResult(String id) async {
    for (var attempt = 0; attempt < 240; attempt++) {
      if (!mounted) throw const LauncherApiException('页面已关闭');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final result =
          await c.api.get('/api/moments/result?id=${Uri.encodeComponent(id)}');
      if (!result.ok) throw LauncherApiException(result.error ?? '读取失败');
      if (const ['error', 'failed', 'cancelled']
          .contains(result.data['status'])) {
        throw LauncherApiException('${result.data['error']}');
      }
      if (result.data['status'] == 'done' || result.data['snapshot'] is Map) {
        return result.data['snapshot'] as Map<String, dynamic>? ?? result.data;
      }
    }
    throw const LauncherApiException('操作超时，请确认桥接在线');
  }

  Future<void> _interact() async {
    if (_reading) return;
    final publisher = _manualPublisher.text.trim();
    final keyword = _keyword.text.trim();
    if (publisher.isEmpty || keyword.isEmpty) {
      setState(() => _readError = '执行互动需要同时填写发布者准确昵称和正文关键词。');
      return;
    }
    setState(() {
      _reading = true;
      _readError = null;
    });
    try {
      checkInputs({
        for (final field in [_keyword, _manualPublisher, _comment, _replyTo])
          field: _queryRules[field]!
      });
      final request = await c.api.post('/api/moments/action', {
        'action': _action,
        'publisher': publisher,
        'keyword': keyword,
        'content': _comment.text,
        'replyTo': _replyTo.text.trim(),
      });
      if (!request.ok) {
        throw LauncherApiException(request.error ?? '互动请求失败');
      }
      final id = request.data['id'];
      if (id == null) throw const LauncherApiException('互动请求未返回任务 ID');
      final state = await _waitMomentResult('$id');
      if (state['status'] != 'done') {
        throw LauncherApiException('${state['error'] ?? '互动状态未确认'}');
      }
      if (mounted) {
        setState(() => _readError = '互动已执行；请在微信里确认结果，不要重复操作。');
      }
    } catch (error) {
      if (mounted) setState(() => _readError = '$error');
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  Future<void> _copyDraft() async {
    if (_comment.text.trim().isEmpty) return;
    await Clipboard.setData(ClipboardData(text: _comment.text));
    if (mounted) {
      setState(() => _readError = '文案已复制，请在微信朋友圈中粘贴并手动发表。');
    }
  }

  static String _autoReadLabel(int hours) => switch (hours) {
        4 => '每 4 小时',
        6 => '每 6 小时',
        12 => '每 12 小时',
        _ => '关闭',
      };

  static int _autoReadHoursFromLabel(String label) => switch (label) {
        '每 4 小时' => 4,
        '每 6 小时' => 6,
        '每 12 小时' => 12,
        _ => 0,
      };

  static String _actionLabel(String value) => switch (value) {
        'unlike' => '取消点赞',
        'comment' => '评论',
        'reply' => '回复评论',
        _ => '点赞',
      };

  static String _actionValue(String label) => switch (label) {
        '取消点赞' => 'unlike',
        '评论' => 'comment',
        '回复评论' => 'reply',
        _ => 'like',
      };

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return AutoSaveForm(
        key: _formKey,
        rules: _publishRules,
        save: _save,
        child: PageScroll(
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                PageHeader(
                  title: '朋友圈',
                  subtitle:
                      '读取使用当前桥接账号的本地缓存，未浏览过的动态可能不在缓存里。互动会短暂操作微信窗口，执行后请在微信中确认。',
                  actions: <Widget>[RefreshButton(onPressed: _loadSettings)],
                ),
                const SizedBox(height: 12),
                LauncherCard(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        const H2('自动发表朋友圈（OCR 实验）'),
                        const SizedBox(height: 5),
                        const Small('定时发表会参考近期微信群聊和私聊，包含与主人的聊天。'),
                        const SizedBox(height: 10),
                        Wrap(spacing: 16, runSpacing: 8, children: <Widget>[
                          LauncherCheckbox(
                              value: _enabled,
                              label: '启用朋友圈发表（强制前台）',
                              onChanged: (value) =>
                                  setState(() => _enabled = value)),
                          LauncherCheckbox(
                              value: _scheduled,
                              label: '定时自动发表',
                              onChanged: (value) =>
                                  setState(() => _scheduled = value)),
                          LauncherCheckbox(
                              value: _moodImages,
                              label: '按情绪配一张图片',
                              onChanged: (value) =>
                                  setState(() => _moodImages = value)),
                        ]),
                        const SizedBox(height: 6),
                        const Small('设置可手动保存，切换页面或退出时会暂存。启用发表后，微信消息会占用前台发送。'),
                        const SizedBox(height: 14),
                        Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: <Widget>[
                              const Label('每隔（小时）'),
                              const SizedBox(width: 8),
                              SizedBox(
                                  width: 72,
                                  child: LauncherField(
                                      controller: _hoursField,
                                      keyboardType: TextInputType.number)),
                              const SizedBox(width: 26),
                              const Label('每天最多'),
                              const SizedBox(width: 8),
                              SizedBox(
                                  width: 72,
                                  child: LauncherField(
                                      controller: _dailyField,
                                      keyboardType: TextInputType.number)),
                            ]),
                        const SizedBox(height: 12),
                        Wrap(spacing: 8, runSpacing: 8, children: <Widget>[
                          LauncherButton('保存自动发表设置',
                              kind: LauncherButtonKind.primary,
                              onPressed: () =>
                                  _formKey.currentState?.saveNow()),
                          LauncherButton('立即发表一条',
                              onPressed:
                                  c.snapshot.nodeUp ? _publishNow : null),
                        ]),
                        const SizedBox(height: 8),
                        const Small(
                            '立即发表会根据近期聊天生成文案，不占自动发表额度。按文案心情从开心、傲娇或炸毛目录选图，间隔支持小数小时，每日上限填 0 表示不限。'),
                        const SizedBox(height: 10),
                        Wrap(spacing: 8, runSpacing: 8, children: <Widget>[
                          LauncherButton('开心图片目录',
                              onPressed: c.snapshot.nodeUp
                                  ? () => _openImageFolder('happy')
                                  : null),
                          LauncherButton('傲娇图片目录',
                              onPressed: c.snapshot.nodeUp
                                  ? () => _openImageFolder('cute')
                                  : null),
                          LauncherButton('炸毛图片目录',
                              onPressed: c.snapshot.nodeUp
                                  ? () => _openImageFolder('angry')
                                  : null),
                        ]),
                        const SizedBox(height: 8),
                        const Small(
                            '内置配图与表情包使用相同的开心、傲娇、炸毛图片；每类 9 张，自动滚加。也可加入 PNG/JPG，单张最多 8 MB。'),
                      ]),
                ),
                const SizedBox(height: 12),
                LauncherCard(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Row(children: <Widget>[
                          const Expanded(
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                H2('读取本地缓存'),
                                SizedBox(height: 4),
                                Small('不打开微信界面，也不下载媒体。'),
                              ])),
                          LauncherCheckbox(
                              autoSave: false,
                              value: _onlySelf,
                              label: '只看自己',
                              onChanged: (value) =>
                                  setState(() => _onlySelf = value)),
                        ]),
                        const SizedBox(height: 12),
                        LauncherField(
                            label: '正文关键词（可留空）',
                            autoSave: false,
                            rule: _queryRules[_keyword],
                            controller: _keyword),
                        const SizedBox(height: 12),
                        LauncherField(
                            label: '发布者内部 ID（可留空，不是昵称）',
                            autoSave: false,
                            rule: _queryRules[_publisher],
                            controller: _publisher),
                        const SizedBox(height: 12),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: LauncherButton(_reading ? '读取中…' : '读取最近 20 条',
                              kind: LauncherButtonKind.primary,
                              onPressed: _reading ? null : _read),
                        ),
                        const SizedBox(height: 6),
                        const Small('本页不保存历史；离开页面即清空输入。读取结果会留一份最快缓存给主人回答。'),
                        const SizedBox(height: 14),
                        Divider(color: colors.line, height: 1),
                        const SizedBox(height: 12),
                        LauncherCheckbox(
                          autoSave: false,
                          value: _autoLike,
                          label: '自动点赞（模型判断）',
                          onChanged: (value) {
                            setState(() => _autoLike = value);
                            _saveAutoSettings();
                          },
                        ),
                        const SizedBox(height: 4),
                        const Small('广告、求助、讣告、负面情绪和纯图片动态会跳过。'),
                        const SizedBox(height: 10),
                        Row(children: <Widget>[
                          const Small('自动读取'),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 132,
                            child: LauncherCombo(
                              autoSave: false,
                              value: _autoReadLabel(_autoReadHours),
                              items: const <String>[
                                '关闭',
                                '每 4 小时',
                                '每 6 小时',
                                '每 12 小时',
                              ],
                              onChanged: (value) {
                                setState(() {
                                  _autoReadHours = _autoReadHoursFromLabel(
                                    value ?? '关闭',
                                  );
                                });
                                _saveAutoSettings();
                              },
                            ),
                          ),
                        ]),
                        const SizedBox(height: 6),
                        Small(_autoStatus),
                      ]),
                ),
                const SizedBox(height: 12),
                LauncherCard(
                  child: LauncherExpander(
                    title: '手动互动',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        const Small(
                          '用上方的正文关键词和下方发布者准确昵称定位动态。操作会切到微信前台。',
                        ),
                        const SizedBox(height: 12),
                        ResponsiveColumns(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Expanded(
                              child: LauncherField(
                                label: '发布者准确昵称',
                                autoSave: false,
                                rule: _queryRules[_manualPublisher],
                                controller: _manualPublisher,
                              ),
                            ),
                            const SizedBox(width: 12),
                            SizedBox(
                              width: 150,
                              child: LauncherCombo(
                                autoSave: false,
                                value: _actionLabel(_action),
                                items: const <String>[
                                  '点赞',
                                  '取消点赞',
                                  '评论',
                                  '回复评论',
                                ],
                                onChanged: (value) => setState(
                                  () => _action = _actionValue(value ?? '点赞'),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        LauncherField(
                          label: '评论内容 / 发布文案草稿',
                          autoSave: false,
                          rule: _queryRules[_comment],
                          controller: _comment,
                          minLines: 2,
                          maxLines: 5,
                        ),
                        const SizedBox(height: 12),
                        LauncherField(
                          label: '被回复者昵称（仅回复评论）',
                          autoSave: false,
                          rule: _queryRules[_replyTo],
                          controller: _replyTo,
                        ),
                        const SizedBox(height: 12),
                        Wrap(spacing: 8, runSpacing: 8, children: <Widget>[
                          LauncherButton(
                            '执行所选互动',
                            onPressed: _reading ? null : _interact,
                          ),
                          LauncherButton(
                            '复制文案',
                            onPressed: _copyDraft,
                          ),
                        ]),
                        const SizedBox(height: 8),
                        const Small(
                          '互动只代表界面操作已执行，未核验微信服务器结果；显示“未确认”时不要重复操作。',
                        ),
                      ],
                    ),
                  ),
                ),
                if (_readError != null || _posts.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 12),
                  LauncherCard(
                    child: _readError != null
                        ? Row(children: <Widget>[
                            Icon(Icons.error_outline,
                                color: colors.bad, size: 18),
                            const SizedBox(width: 8),
                            Expanded(child: Small('读取失败：$_readError')),
                            LauncherButton('重试', onPressed: _read),
                          ])
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                                const H2('读取结果'),
                                const SizedBox(height: 8),
                                for (final post in _posts)
                                  Container(
                                    margin: const EdgeInsets.only(bottom: 8),
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                        color: colors.surface3,
                                        borderRadius: BorderRadius.circular(8)),
                                    child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: <Widget>[
                                          Small(
                                              '${post['nickname'] ?? post['author'] ?? post['who'] ?? '未知发布者'} · ${post['time'] ?? ''}',
                                              color: colors.text2),
                                          const SizedBox(height: 4),
                                          Text(
                                              '${post['text'] ?? post['content'] ?? ''}',
                                              style: TextStyle(
                                                  color: colors.text,
                                                  fontSize: 12.5)),
                                        ]),
                                  ),
                              ]),
                  ),
                ],
              ]),
        ));
  }
}
