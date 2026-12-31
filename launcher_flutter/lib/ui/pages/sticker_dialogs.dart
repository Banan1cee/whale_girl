part of 'stickers_page.dart';

extension _StickerDialogs on _StickersPageState {
  Future<void> _editSticker(
    Map<String, dynamic> item,
    String emotion, {
    bool readOnly = false,
  }) async {
    final changed = await showLauncherDialog<bool>(
      variant: 'stickerMeaning',
      title: readOnly ? '表情含义' : '编辑表情含义',
      context: context,
      barrierDismissible: false,
      builder: (_) => _StickerMeaningDialog(
        api: c.api,
        item: item,
        emotion: emotion,
        readOnly: readOnly,
        preview: _image(item, emotion),
      ),
    );
    if (changed == true && mounted) await _load();
  }

  Future<void> _batchRecognize(_StickerBatchPlan batch) async {
    final generation = _kernelGeneration;
    final pending = batch.pending;
    final missing = batch.missing;
    final alreadyAnnotated = batch.alreadyAnnotated;
    final duplicates = batch.duplicates;
    if (pending.isEmpty) {
      await showAppDialog(
        context,
        title: '没有待识别图片',
        body: missing > 0
            ? '$missing 张图片无法读取，请检查图片是否完整，点「重新扫描」后重试。'
            : alreadyAnnotated > 0
                ? '这些图片已有含义。想重看某一张，请打开「编辑含义」，点「AI 识别预览」。'
                : '当前范围没有图片。请添加图片或清除筛选后重试。',
        confirm: '知道了',
        cancel: '关闭',
      );
      return;
    }
    final accepted = await showAppDialog(
      context,
      title: '发送 ${pending.length} 张图片给看图模型？',
      body: '只会逐张上传所选图片，并在本地保存识别结果。'
          '${alreadyAnnotated > 0 ? '\n已有标注而跳过的图片：$alreadyAnnotated 张。' : ''}'
          '${duplicates > 0 ? '\n内容相同而合并的图片：$duplicates 张。' : ''}'
          '${missing > 0 ? '\n缺少内容指纹，跳过 $missing 张。请重新扫描。' : ''}'
          '\n图片会上传到当前看图服务，可能产生费用。请先检查图片是否含有私人信息。',
      confirm: '开始识别',
      cancel: '取消',
    );
    if (!accepted || !mounted) return;
    bool connected() =>
        mounted && _online && _enabled && generation == _kernelGeneration;
    if (!connected()) {
      _showRecognitionError('内核或图库状态已变化，未上传图片。请刷新后重新确认。');
      return;
    }
    await showLauncherDialog<void>(
      variant: 'recognition',
      title: '批量识别表情含义',
      context: context,
      barrierDismissible: false,
      builder: (_) => _StickerBatchRecognitionDialog(
        api: c.api,
        targets: pending,
        online: connected,
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _testMatch() async {
    await showLauncherDialog<void>(
      variant: 'stickerMatch',
      title: '测试智能选图',
      context: context,
      barrierDismissible: false,
      builder: (_) => _StickerMatchDialog(
        api: c.api,
        imageBuilder: _image,
      ),
    );
  }
}

String _stickerDialogId(Map<dynamic, dynamic> item) =>
    '${item['id'] ?? item['name'] ?? ''}'.trim();

String _stickerDialogHash(Map<dynamic, dynamic> item) =>
    '${item['hash'] ?? ''}'.trim().toLowerCase();

Map<String, dynamic> _stickerDialogMetadata(Map<dynamic, dynamic> item) {
  final raw = item['metadata'];
  if (raw is Map<String, dynamic>) return Map<String, dynamic>.from(raw);
  if (raw is Map<dynamic, dynamic>) {
    return raw.map((key, value) => MapEntry('$key', value));
  }
  return <String, dynamic>{};
}

List<String> _stickerDialogTerms(Object? value) {
  if (value is List) {
    return value
        .whereType<Object>()
        .map((item) => '$item'.trim())
        .where((item) => item.isNotEmpty)
        .toList();
  }
  if (value is String) {
    return value
        .split(RegExp(r'[,，、\n]'))
        .map((item) => item.trim())
        .where((item) => item.isNotEmpty)
        .toList();
  }
  return const <String>[];
}

String _stickerDialogTermsText(Object? value) =>
    _stickerDialogTerms(value).join('、');

bool _stickerDialogHasMeaning(Map<String, dynamic> metadata) {
  const fields = <String>[
    'summary',
    'meaning',
    'emotion',
    'intent',
    'tone',
    'action',
    'useWhen',
    'avoidWhen',
    'keywords',
  ];
  return fields.any((field) {
    final value = metadata[field];
    if (value is String) return value.trim().isNotEmpty;
    return value is List && value.isNotEmpty;
  });
}

String _stickerDialogSource(Map<String, dynamic> metadata) =>
    switch ('${metadata['source'] ?? 'pending'}') {
      'official' => '官方标注',
      'manual' => '手动标注',
      'ai' => 'AI 草稿',
      'pack' => '资源包标注',
      _ => '等待标注',
    };

Map<String, dynamic> _stickerDialogMap(Object? value) {
  if (value is Map<String, dynamic>) return Map<String, dynamic>.from(value);
  if (value is Map<dynamic, dynamic>) {
    return value.map((key, item) => MapEntry('$key', item));
  }
  return <String, dynamic>{};
}

class _StickerBatchTarget {
  _StickerBatchTarget({
    required this.emotion,
    required this.id,
    required this.hash,
    required this.item,
  });

  final String emotion;
  final String id;
  final String hash;
  final Map<String, dynamic> item;
  String status = '等待';
  String? error;
  bool failed = false;
  bool saved = false;
  Map<String, dynamic>? draft;
}

// 计数、确认和提交共用同一批图片。仅有共同标签的图片仍需要识别。
class _StickerBatchPlan {
  _StickerBatchPlan(List<_Entry> entries) {
    final protected = <String>{
      for (final entry in entries)
        if (entry.metadata['source'] != 'pending')
          _stickerDialogHash(entry.item),
    };
    final seen = <String>{};
    for (final entry in entries) {
      final id = _stickerDialogId(entry.item);
      final hash = _stickerDialogHash(entry.item);
      if (entry.emotion.isEmpty || id.isEmpty || hash.isEmpty) {
        missing++;
      } else if (!seen.add(hash)) {
        duplicates++;
      } else if (protected.contains(hash)) {
        alreadyAnnotated++;
      } else {
        pending.add(_StickerBatchTarget(
          emotion: entry.emotion,
          id: id,
          hash: hash,
          item: entry.item,
        ));
      }
    }
  }

  final pending = <_StickerBatchTarget>[];
  int missing = 0;
  int duplicates = 0;
  int alreadyAnnotated = 0;
}

class _StickerBatchRecognitionDialog extends StatefulWidget {
  const _StickerBatchRecognitionDialog({
    required this.api,
    required this.targets,
    required this.online,
  });

  final LauncherApi api;
  final List<_StickerBatchTarget> targets;
  final bool Function() online;

  @override
  State<_StickerBatchRecognitionDialog> createState() =>
      _StickerBatchRecognitionDialogState();
}

class _StickerBatchRecognitionDialogState
    extends State<_StickerBatchRecognitionDialog> {
  final _scroll = ScrollController();
  bool _running = false;
  bool _paused = false;
  bool _cancelled = false;
  int _index = 0;
  int _uploaded = 0;
  int _saved = 0;
  bool _inFlight = false;
  int _failed = 0;
  String? _message;

  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    if (_inFlight || _cancelled || _paused) return;
    _running = true;
    while (
        mounted && !_paused && !_cancelled && _index < widget.targets.length) {
      if (!widget.online()) {
        _cancelled = true;
        break;
      }
      final target = widget.targets[_index++];
      if (target.saved || target.failed) continue;
      setState(() {
        _inFlight = true;
        target.status = target.draft == null ? '识别中…' : '保存中…';
      });
      _scrollToEnd();
      final identity = <String, dynamic>{
        'emotion': target.emotion,
        'name': target.id,
        'hash': target.hash,
      };
      try {
        // 保存失败时保留已付费的草稿，重试只补保存。
        if (target.draft == null) {
          final result = await widget.api.post(
            '/api/stickers/recognize',
            {...identity, 'confirm': true, 'pendingOnly': true},
            timeoutSeconds: 120,
          );
          if (!mounted) return;
          _uploaded++;
          if (!result.ok) throw LauncherApiException(result.error ?? '识别失败');
          final draft = _stickerDialogMap(result.data['metadata']);
          if (!_stickerDialogHasMeaning(draft)) {
            throw const LauncherApiException('看图服务没有返回可用含义');
          }
          target.draft = {
            ...draft,
            'enabled': _stickerDialogMetadata(target.item)['enabled'] != false,
            'source': 'ai',
          };
        }
        if (!widget.online()) throw const LauncherApiException('内核离线，未保存');
        final saveResult = await widget.api.post(
          '/api/stickers/meaning',
          {...identity, 'pendingOnly': true, 'metadata': target.draft},
          timeoutSeconds: 30,
        );
        if (!saveResult.ok) {
          throw LauncherApiException(saveResult.error ?? '保存失败');
        }
        target
          ..saved = true
          ..status = '已保存';
        _saved++;
      } catch (error) {
        target
          ..failed = true
          ..status = target.draft == null ? '识别失败' : '保存失败'
          ..error = _stickerFriendlyError(error);
        _failed++;
      }
      if (!mounted) return;
      setState(() => _inFlight = false);
    }
    if (!mounted) return;
    if (_index >= widget.targets.length || _cancelled) {
      setState(() {
        _running = false;
        _paused = false;
        if (_cancelled) _message = '已停止，已保存的结果会保留。';
      });
    }
  }

  void _scrollToEnd() {
    if (!_scroll.hasClients) return;
    _scroll.animateTo(
      _scroll.position.maxScrollExtent,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
    );
  }

  Future<void> _retryFailures() async {
    final failed = widget.targets.where((item) => item.failed).toList();
    if (failed.isEmpty || _running || !widget.online()) return;
    final count = failed.where((item) => item.draft == null).length;
    if (count > 0 &&
        !await showAppDialog(
          context,
          title: '重试失败项',
          body: '将重新上传 $count 张图片给看图服务，可能再次产生费用。已识别的图片只重试保存。',
          confirm: '确认重试',
        )) {
      return;
    }
    if (!mounted || !widget.online()) return;
    setState(() {
      for (final target in failed) {
        target
          ..failed = false
          ..status = '等待重试'
          ..error = null;
      }
      // 取消后尚未开始的图片不在重试范围内。
      widget.targets
          .removeWhere((item) => !item.saved && !failed.contains(item));
      _index = 0;
      _failed = 0;
      _cancelled = false;
      _message = null;
    });
    await _run();
  }

  void _cancel() {
    if (!_running) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _cancelled = true;
      _running = _inFlight;
      _paused = false;
      _message = _inFlight ? '当前图片处理完后停止，已保存的结果会保留。' : '已停止，已保存的结果会保留。';
    });
  }

  @override
  Widget build(BuildContext context) {
    final done = _saved + _failed;
    final total = widget.targets.length;
    final progress = total == 0 ? 0.0 : done / total;
    return PopScope(
      canPop: !_running,
      child: LauncherDialog(
        width: 760,
        title: H2('批量识别表情含义'),
        scrollable: false,
        actions: <Widget>[
          if (_failed > 0 && !_running)
            LauncherButton('重试失败项', onPressed: _retryFailures),
          if (_running)
            LauncherButton(
              _paused ? '继续' : '暂停',
              onPressed: _cancelled
                  ? null
                  : () {
                      setState(() => _paused = !_paused);
                      if (!_paused) _run();
                    },
            ),
          LauncherButton(
            _running ? '取消' : '关闭',
            onPressed: _running && _cancelled ? null : _cancel,
          ),
        ],
        child: SizedBox(
          height: 460,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 7,
                    ),
                  ),
                  const SizedBox(width: 12),
                  ValueText('$done / $total'),
                ],
              ),
              const SizedBox(height: 8),
              Small(
                '已请求 $_uploaded 次，已保存 $_saved 张，失败 $_failed 张。'
                '${_paused ? (_inFlight ? ' 当前图片处理完后暂停。' : ' 已暂停。') : ''}',
              ),
              if (_message != null) ...<Widget>[
                const SizedBox(height: 6),
                Small(_message!),
              ],
              const SizedBox(height: 12),
              Expanded(
                child: ListView.separated(
                  controller: _scroll,
                  itemCount: widget.targets.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final target = widget.targets[index];
                    return LauncherCard(
                      padding: const EdgeInsets.all(10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  '${index + 1}. ${target.id}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Small(
                                target.status,
                                color: target.failed
                                    ? LauncherTheme.of(context).colors.bad
                                    : null,
                              ),
                            ],
                          ),
                          Small(target.hash, maxLines: 1),
                          if (target.error != null)
                            Small(
                              target.error!,
                              color: LauncherTheme.of(context).colors.bad,
                            ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StickerMeaningDialog extends StatefulWidget {
  const _StickerMeaningDialog({
    required this.api,
    required this.item,
    required this.emotion,
    required this.readOnly,
    required this.preview,
  });

  final LauncherApi api;
  final Map<String, dynamic> item;
  final String emotion;
  final bool readOnly;
  final Widget preview;

  @override
  State<_StickerMeaningDialog> createState() => _StickerMeaningDialogState();
}

class _StickerMeaningDialogState extends State<_StickerMeaningDialog> {
  late final Map<String, dynamic> _initial;
  late final TextEditingController _summary;
  late final TextEditingController _meaning;
  late final TextEditingController _visibleText;
  late final TextEditingController _emotion;
  late final TextEditingController _intent;
  late final TextEditingController _tone;
  late final TextEditingController _action;
  late final TextEditingController _useWhen;
  late final TextEditingController _avoidWhen;
  late final TextEditingController _keywords;
  bool _detailed = false;
  bool _enabled = true;
  double _intensity = 3;
  bool _busy = false;
  bool _aiDraft = false;
  String? _message;

  String get _id => _stickerDialogId(widget.item);
  String get _hash => _stickerDialogHash(widget.item);
  String get _source =>
      '${_initial['source'] ?? (widget.readOnly ? 'pending' : 'manual')}';

  @override
  void initState() {
    super.initState();
    _initial = _stickerDialogMetadata(widget.item);
    _summary = TextEditingController(
      text: '${_initial['summary'] ?? _initial['name'] ?? ''}',
    );
    _meaning = TextEditingController(text: '${_initial['meaning'] ?? ''}');
    _visibleText = TextEditingController(
        text: _stickerDialogTermsText(_initial['visibleText']));
    _emotion = TextEditingController(
        text: _stickerDialogTermsText(_initial['emotion']));
    _intent = TextEditingController(
        text: _stickerDialogTermsText(_initial['intent']));
    _tone =
        TextEditingController(text: _stickerDialogTermsText(_initial['tone']));
    _action = TextEditingController(
        text: _stickerDialogTermsText(_initial['action']));
    _useWhen = TextEditingController(
        text: _stickerDialogTermsText(_initial['useWhen']));
    _avoidWhen = TextEditingController(
      text: _stickerDialogTermsText(_initial['avoidWhen']),
    );
    _keywords = TextEditingController(
      text: _stickerDialogTermsText(_initial['keywords']),
    );
    _enabled = _initial['enabled'] != false;
    _intensity = ((_initial['intensity'] as num?)?.toDouble() ?? 3)
        .clamp(1, 5)
        .toDouble();
  }

  @override
  void dispose() {
    _summary.dispose();
    _meaning.dispose();
    _visibleText.dispose();
    _emotion.dispose();
    _intent.dispose();
    _tone.dispose();
    _action.dispose();
    _useWhen.dispose();
    _avoidWhen.dispose();
    _keywords.dispose();
    super.dispose();
  }

  void _applyMetadata(Map<String, dynamic> metadata) {
    setState(() {
      _summary.text = '${metadata['summary'] ?? ''}';
      _meaning.text = '${metadata['meaning'] ?? ''}';
      _visibleText.text = _stickerDialogTermsText(metadata['visibleText']);
      _emotion.text = _stickerDialogTermsText(metadata['emotion']);
      _intent.text = _stickerDialogTermsText(metadata['intent']);
      _tone.text = _stickerDialogTermsText(metadata['tone']);
      _action.text = _stickerDialogTermsText(metadata['action']);
      _useWhen.text = _stickerDialogTermsText(metadata['useWhen']);
      _avoidWhen.text = _stickerDialogTermsText(metadata['avoidWhen']);
      _keywords.text = _stickerDialogTermsText(metadata['keywords']);
      _enabled = metadata['enabled'] != false;
      _intensity = ((metadata['intensity'] as num?)?.toDouble() ?? 3)
          .clamp(1, 5)
          .toDouble();
    });
  }

  Map<String, dynamic> _formMetadata({String source = 'manual'}) {
    return <String, dynamic>{
      'summary': _summary.text.trim(),
      'meaning': _meaning.text.trim(),
      'visibleText': _stickerDialogTerms(_visibleText.text),
      'emotion': _stickerDialogTerms(_emotion.text),
      'intent': _stickerDialogTerms(_intent.text),
      'tone': _stickerDialogTerms(_tone.text),
      'action': _stickerDialogTerms(_action.text),
      'useWhen': _stickerDialogTerms(_useWhen.text),
      'avoidWhen': _stickerDialogTerms(_avoidWhen.text),
      'keywords': _stickerDialogTerms(_keywords.text),
      'intensity': _intensity.round(),
      'enabled': _enabled,
      'source': source,
    };
  }

  Future<void> _recognize() async {
    final accepted = await showAppDialog(
      context,
      title: '发送这张图片给看图模型？',
      body: '只会上传当前图片，结果先作为草稿显示。'
          '检查并点击保存后才会写入图库，同时使用当前看图服务并产生相应费用。',
      confirm: '预览结果',
      cancel: '取消',
    );
    if (!accepted || !mounted) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final result = await widget.api.post(
        '/api/stickers/recognize',
        <String, dynamic>{
          'emotion': widget.emotion,
          'name': _id,
          'hash': _hash,
          'confirm': true,
        },
        timeoutSeconds: 120,
      );
      if (!result.ok) {
        throw LauncherApiException(result.error ?? 'AI 识别失败');
      }
      final metadata = _stickerDialogMap(result.data['metadata']);
      if (metadata.isEmpty) {
        throw const LauncherApiException('看图模型没有返回可用标注');
      }
      if (!mounted) return;
      _applyMetadata(metadata);
      setState(() {
        _aiDraft = true;
        _message = 'AI 草稿已载入。请检查字段，再点击保存写入图库。';
      });
    } catch (error) {
      if (mounted) setState(() => _message = _stickerFriendlyError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  late final InputRules _rules = {
    _summary: lengthRule('简述', 240),
    _meaning: lengthRule('具体含义', 480),
    for (final entry in {
      _visibleText: '画面文字',
      _emotion: '情绪',
      _intent: '交流意图',
      _tone: '语气',
      _action: '动作',
      _useWhen: '适用场景',
      _avoidWhen: '避免场景',
      _keywords: '关键词与别名',
    }.entries)
      entry.key: listRule(entry.value, 16, 56, RegExp(r'[,，、\n]')),
  };

  Future<void> _save() async {
    try {
      checkInputs(_rules);
    } on FormatException catch (error) {
      setState(() {
        _message = error.message;
        _detailed = true;
      });
      return;
    }
    if (_summary.text.trim().isEmpty && _meaning.text.trim().isEmpty) {
      setState(() => _message = '至少填写简述或具体含义。');
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final result = await widget.api.post(
        '/api/stickers/meaning',
        <String, dynamic>{
          'emotion': widget.emotion,
          'name': _id,
          'hash': _hash,
          'metadata': _formMetadata(),
        },
        timeoutSeconds: 30,
      );
      if (!result.ok) {
        throw LauncherApiException(result.error ?? '保存标注失败');
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _message = _stickerFriendlyError(error);
        });
      }
    }
  }

  Future<void> _reset() async {
    final accepted = await showAppDialog(
      context,
      title: '重置表情含义？',
      body: '有官方标注的图片将恢复原有含义，其他图片将清除标注并回到待理解状态。所有相同图片都会受影响。',
      confirm: '恢复',
      danger: true,
    );
    if (!accepted || !mounted) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final result = await widget.api.post(
        '/api/stickers/meaning',
        <String, dynamic>{
          'emotion': widget.emotion,
          'name': _id,
          'hash': _hash,
          'reset': true,
        },
        timeoutSeconds: 30,
      );
      if (!result.ok) {
        throw LauncherApiException(result.error ?? '恢复官方标注失败');
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _message = _stickerFriendlyError(error);
        });
      }
    }
  }

  Widget _readOnlyValue(String label, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Label(label),
            const SizedBox(height: 4),
            SelectableText(value.isEmpty ? '未标注' : value),
          ],
        ),
      );

  Widget _termField(
    String label,
    TextEditingController controller,
    String hint,
  ) =>
      LauncherField(
        label: label,
        controller: controller,
        rule: _rules[controller],
        hint: hint,
      );

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    final fields = widget.readOnly
        ? <Widget>[
            _readOnlyValue('简述', _summary.text),
            _readOnlyValue('具体含义', _meaning.text),
            _readOnlyValue('画面文字', _visibleText.text),
            _readOnlyValue('情绪', _emotion.text),
            _readOnlyValue('交流意图', _intent.text),
            _readOnlyValue('语气', _tone.text),
            _readOnlyValue('动作', _action.text),
            _readOnlyValue('适用场景', _useWhen.text),
            _readOnlyValue('避免场景', _avoidWhen.text),
            _readOnlyValue('关键词与别名', _keywords.text),
            _readOnlyValue('强度', '${_intensity.round()} / 5'),
            _readOnlyValue('状态', _enabled ? '参与智能选图' : '已停用'),
          ]
        : <Widget>[
            LauncherField(
              label: '简述',
              controller: _summary,
              rule: _rules[_summary],
              hint: '例如：挥拳冲破极限',
            ),
            const SizedBox(height: 10),
            LauncherField(
              label: '具体含义',
              controller: _meaning,
              rule: _rules[_meaning],
              hint: '例如：鼓励对方振作、突破困难',
              maxLines: 3,
              minLines: 2,
            ),
            const SizedBox(height: 10),
            _termField('关键词与别名', _keywords, '鼓励、别放弃、冲'),
            if (_detailed) ...<Widget>[
              const SizedBox(height: 10),
              _termField('情绪', _emotion, '热血、开心、难过'),
              const SizedBox(height: 10),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(child: _termField('交流意图', _intent, '鼓励、安慰、调侃')),
                  const SizedBox(width: 10),
                  Expanded(child: _termField('语气', _tone, '温柔、热血、强势')),
                ],
              ),
              const SizedBox(height: 10),
              _termField('动作', _action, '挥拳、鼓掌、拥抱'),
              const SizedBox(height: 10),
              _termField('适用场景', _useWhen, '对方准备放弃时'),
              const SizedBox(height: 10),
              _termField('避免场景', _avoidWhen, '严肃道歉场景'),
              const SizedBox(height: 10),
              _termField('画面文字', _visibleText, 'BREAK THROUGH'),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  const SizedBox(width: 60, child: Label('强度')),
                  Expanded(
                    child: Slider(
                      value: _intensity,
                      min: 1,
                      max: 5,
                      divisions: 4,
                      label: '${_intensity.round()} / 5',
                      onChanged: (value) => setState(() => _intensity = value),
                    ),
                  ),
                  SizedBox(
                    width: 42,
                    child: Small('${_intensity.round()} / 5'),
                  ),
                ],
              ),
              LauncherCheckbox(
                value: _enabled,
                label: '参与智能选图',
                onChanged: (value) => setState(() => _enabled = value),
              ),
            ],
            if (_message != null) ...<Widget>[
              const SizedBox(height: 10),
              Small(_message!,
                  color: _message!.contains('已载入') ? null : colors.bad),
            ],
          ];
    final actions = widget.readOnly
        ? <Widget>[
            LauncherButton('关闭', onPressed: () => Navigator.of(context).pop()),
          ]
        : <Widget>[
            LauncherButton(
              '重置含义',
              onPressed: _busy || _source.isEmpty ? null : _reset,
            ),
            LauncherButton(
              'AI 识别预览',
              icon: Icons.auto_awesome_outlined,
              onPressed: _busy || _hash.isEmpty ? null : _recognize,
            ),
            LauncherButton('取消',
                onPressed: _busy ? null : () => Navigator.of(context).pop()),
            LauncherButton(
              _busy ? '处理中…' : '保存标注',
              kind: LauncherButtonKind.primary,
              onPressed: _busy ? null : _save,
            ),
          ];
    return PopScope(
      canPop: !_busy,
      child: LauncherDialog(
        width: 760,
        title: H2(widget.readOnly ? '表情含义' : '编辑表情含义'),
        scrollable: true,
        actions: actions,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                LauncherCard(
                  padding: const EdgeInsets.all(8),
                  child: SizedBox(
                    width: 152,
                    height: 152,
                    child: widget.preview,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      ValueText(_id),
                      const SizedBox(height: 5),
                      Small(
                          '分类 ${widget.emotion} · ${_stickerDialogSource(_initial)}'),
                      if (_hash.isNotEmpty) Small('内容指纹 $_hash', maxLines: 1),
                      if (!widget.readOnly) ...<Widget>[
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: <Widget>[
                            LauncherChip(
                              label: '简单',
                              selected: !_detailed,
                              onTap: () => setState(() => _detailed = false),
                            ),
                            LauncherChip(
                              label: '详细',
                              selected: _detailed,
                              onTap: () => setState(() => _detailed = true),
                            ),
                          ],
                        ),
                        if (_aiDraft)
                          const Padding(
                            padding: EdgeInsets.only(top: 8),
                            child: Small('当前字段来自 AI 草稿，保存时按手动确认后的标注处理。'),
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            ...fields,
          ],
        ),
      ),
    );
  }
}

class _StickerMatchDialog extends StatefulWidget {
  const _StickerMatchDialog({
    required this.api,
    required this.imageBuilder,
  });

  final LauncherApi api;
  final Widget Function(Map<dynamic, dynamic>, String) imageBuilder;

  @override
  State<_StickerMatchDialog> createState() => _StickerMatchDialogState();
}

class _StickerMatchDialogState extends State<_StickerMatchDialog> {
  final _text = TextEditingController();
  List<Map<String, dynamic>> _items = const <Map<String, dynamic>>[];
  bool _busy = false;
  String? _message;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  final _textRule = lengthRule('模拟对话', 1000);

  Future<void> _match() async {
    if (_textRule(_text.text) != null) return;
    final text = _text.text.trim();
    if (text.isEmpty) {
      setState(() => _message = '先输入一段模拟对话。');
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final result = await widget.api.post(
        '/api/stickers/match',
        <String, dynamic>{'text': text},
        timeoutSeconds: 20,
      );
      if (!result.ok) {
        throw LauncherApiException(result.error ?? '选图测试失败');
      }
      final raw = result.data['items'];
      final items = raw is List
          ? raw
              .whereType<Map<dynamic, dynamic>>()
              .map((item) => _stickerDialogMap(item))
              .take(3)
              .toList()
          : <Map<String, dynamic>>[];
      setState(() {
        _items = items;
        _message = items.isEmpty ? '没有达到阈值的候选图片。' : null;
      });
    } catch (error) {
      setState(() => _message = _stickerFriendlyError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _scoreText(Object? value) {
    final score = value is num ? value.toDouble() : 0;
    return '${(score <= 1 ? score * 100 : score).round()} 分';
  }

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return PopScope(
      canPop: !_busy,
      child: LauncherDialog(
        width: 820,
        title: H2('测试智能选图'),
        scrollable: true,
        actions: <Widget>[
          LauncherButton('关闭',
              onPressed: _busy ? null : () => Navigator.of(context).pop()),
          LauncherButton(
            _busy ? '匹配中…' : '测试选图',
            kind: LauncherButtonKind.primary,
            onPressed: _busy ? null : _match,
          ),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const Small('只读取本地语义向量并展示最多三张候选，不会发送微信消息，也不上传图片。'),
            const SizedBox(height: 10),
            LauncherField(
              label: '模拟对话',
              controller: _text,
              rule: _textRule,
              hint: '例如：这次真的不想继续了',
              maxLines: 4,
              minLines: 3,
              onChanged: (_) => setState(() {}),
            ),
            if (_message != null) ...<Widget>[
              const SizedBox(height: 10),
              Small(_message!, color: colors.bad),
            ],
            for (var index = 0; index < _items.length; index++) ...<Widget>[
              const SizedBox(height: 10),
              LauncherCard(
                padding: const EdgeInsets.all(10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    SizedBox(
                      width: 112,
                      height: 112,
                      child: widget.imageBuilder(
                        _items[index],
                        '${_items[index]['emotion'] ?? ''}',
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Expanded(
                                child: ValueText(
                                  '${index + 1}. '
                                  '${_items[index]['id'] ?? _items[index]['name'] ?? ''}',
                                ),
                              ),
                              Small(_scoreText(_items[index]['score'])),
                            ],
                          ),
                          const SizedBox(height: 5),
                          Small(
                            '${_stickerDialogMetadata(_items[index])['summary'] ?? ''}',
                          ),
                          const SizedBox(height: 5),
                          Small(
                            _stickerDialogTerms(_items[index]['reasons'])
                                .join('；'),
                          ),
                          const SizedBox(height: 5),
                          Small(
                            '分类 ${_items[index]['emotion'] ?? ''} · '
                            '${_stickerDialogSource(_stickerDialogMetadata(_items[index]))}',
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

String _stickerFriendlyError(Object error) {
  if (error is LauncherApiException) return error.message;
  return '$error';
}
