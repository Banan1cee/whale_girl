import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../../app/launcher_controller.dart';
import '../../platform/voice_host.dart';
import '../widgets/launcher_widgets.dart';

typedef _Row = Map<String, dynamic>;

class VoicePage extends StatefulWidget {
  const VoicePage({super.key, required this.controller, this.voiceHost});
  final LauncherAppController controller;
  final VoiceHost? voiceHost;

  @override
  State<VoicePage> createState() => _VoicePageState();
}

class _VoicePageState extends State<VoicePage> {
  late final host = widget.voiceHost ?? widget.controller.platform.voiceHost;
  final _form = GlobalKey<AutoSaveFormState>();
  final _key = TextEditingController();
  final _model = TextEditingController();
  final _voice = TextEditingController();
  final _instructions = TextEditingController();
  final _hotkey = TextEditingController();
  final _timeout = TextEditingController();
  final _probability = TextEditingController();
  final _search = TextEditingController();
  _Row _settings = {};
  List<_Row> _providers = [], _devices = [];
  final _remote = <String, List<_Row>>{};
  final _requests = <String, int>{};
  final _pending = <String>{};
  Timer? _debounce;
  bool _loading = true, _busy = false, _editing = false, _enabled = false;
  bool _wanted = false;
  String? _testId;
  bool _cancelling = false;
  String _status = '正在读取语音配置…';
  String _catalogInfo = '';
  String get provider => '${_settings['Provider'] ?? 'breezeblue'}';
  _Row get info => _providers.firstWhere((p) => p['Id'] == provider);
  _Row get _profiles => _settings['Profiles'] as _Row;
  _Row get _profile => _map(_profiles[provider]);
  bool get _hasKey => info['hasKey'] == true;
  String _modelValue = '';

  static _Row _map(dynamic raw) => raw is Map ? _Row.from(raw) : {};
  static List<_Row> _rows(dynamic raw) =>
      raw is List ? raw.whereType<_Row>().toList() : [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    for (final c in [
      _key,
      _model,
      _voice,
      _instructions,
      _hotkey,
      _timeout,
      _probability,
      _search
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _resetCatalog() {
    _debounce?.cancel();
    _pending.clear();
    for (final action in ['models', 'voices']) {
      _requests[action] = (_requests[action] ?? 0) + 1;
    }
    _search.clear();
    _catalogInfo = '';
    _remote.clear();
  }

  Future<void> _load() async {
    if (_form.currentState?.hasPendingChanges == true) {
      await _form.currentState!.flush();
      if (!mounted || _form.currentState?.hasPendingChanges == true) return;
    }
    setState(() => _loading = true);
    try {
      final result = await host.call('load');
      if (!mounted) return;
      final saved = _map(result['settings']);
      final providers = _rows(result['providers']);
      if (!providers.any((r) => r['Id'] == saved['Provider'])) {
        throw const FormatException('没有找到已选的语音厂商，请检查安装文件');
      }
      setState(() {
        _resetCatalog();
        _settings = saved;
        _settings['Profiles'] = _map(saved['Profiles']);
        _providers = providers;
        _devices = _rows(result['devices']);
        _modelValue = _model.text = '${saved['Model'] ?? ''}';
        _voice.text = '${saved['Voice'] ?? ''}';
        _instructions.text = '${saved['Instructions'] ?? ''}';
        _hotkey.text = '${saved['RecordingHotkey'] ?? 'Ctrl+Alt'}';
        _timeout.text = _number(saved['SynthTimeoutSec'] ?? 85);
        _probability.text = _number(saved['Probability'] ?? 25);
        _enabled = _wanted = saved['Enabled'] == true;
        _editing = _enabled;
        _loading = false;
        _status = _enabled ? '已启用，修改会自动保存。' : '';
      });
      if (_enabled && _hasKey) _refreshCatalog();
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _status = '读取失败，$e';
        });
      }
    }
  }

  String _number(dynamic value) => '$value'.replaceFirst(RegExp(r'\.0$'), '');

  void _remember() {
    final model = _model.text.trim();
    final voice = _voice.text.trim();
    final voices = _map(_profile['ModelVoices']);
    if (model.isNotEmpty && voice.isNotEmpty) voices[model] = voice;
    _profiles[provider] = {
      ..._profile,
      'Model': model,
      'Voice': voice,
      'Instructions': _instructions.text.trim(),
      'ModelVoices': voices,
    };
  }

  void _changeProvider(String? id) {
    if (id == null || id == provider) return;
    if ([_model, _voice, _instructions].any(_invalid)) return;
    _remember();
    setState(() {
      _resetCatalog();
      _settings['Provider'] = id;
      _key.clear();
      final choice = {..._map(info['defaults']), ..._profile};
      _modelValue = _model.text = '${choice['Model'] ?? ''}';
      _voice.text = '${choice['Voice'] ?? ''}';
      _instructions.text = '${choice['Instructions'] ?? ''}';
    });
    if (_hasKey) _refreshCatalog();
  }

  void _changeModel(String? id) {
    if (id == null || _modelValue == id.trim()) return;
    final map = _map(_profile['ModelVoices']);
    if (_modelValue.isNotEmpty &&
        _rules[_model]!(_modelValue) == null &&
        !_invalid(_voice) &&
        _voice.text.trim().isNotEmpty) {
      map[_modelValue] = _voice.text.trim();
    }
    final defaults = _map(info['defaults']);
    final next = id.trim();
    setState(() {
      _profiles[provider] = {..._profile, 'ModelVoices': map};
      if (_model.text != id) _model.text = id;
      _modelValue = next;
      _voice.text = map[next]?.toString() ??
          (provider == 'siliconflow'
              ? '$next:claire'
              : '${defaults['Voice'] ?? ''}');
      _remote.remove('voices');
      _search.clear();
      _scheduleVoices();
    });
  }

  late final InputRules _rules = {
    _probability: numberRule('自动发送概率', 0, 100, integer: false),
    _timeout: numberRule('合成超时', 5, 90, integer: false),
    _key: lengthRule('API Key', 250, codePoints: true),
    _model: lengthRule('模型 ID', 160, codePoints: true),
    _voice: lengthRule('音色 ID', 160, codePoints: true),
    _instructions: lengthRule('语气指令', 1000, codePoints: true),
    _hotkey: lengthRule('语音快捷键', 60, codePoints: true),
  };

  bool _invalid(TextEditingController field) =>
      _rules[field]!(field.text) != null;

  _Row _snapshot() {
    checkInputs(_rules);
    final chance = double.parse(_probability.text);
    final timeout = double.parse(_timeout.text);
    if (_model.text.trim().isEmpty || _voice.text.trim().isEmpty) {
      throw const FormatException('请选择模型和音色');
    }
    _remember();
    return {
      ..._settings,
      'Enabled': _wanted,
      'Profiles': {..._profiles},
      'Model': _model.text.trim(),
      'Voice': _voice.text.trim(),
      'Instructions': _instructions.text.trim(),
      'RecordingHotkey': _hotkey.text.trim(),
      'Probability': chance,
      'SynthTimeoutSec': timeout
    };
  }

  Future<void> _save() async {
    if (_loading || !host.supported || _settings.isEmpty) return;
    final id = provider;
    final key = _key.text.trim();
    final desired = _wanted;
    final wasEnabled = _enabled;
    try {
      // 关闭要独立于尚未填写完的输入框，避免错误配置挡住停用。
      final disabling = !desired && wasEnabled;
      final result = disabling
          ? await host.call('disable')
          : await host.call(
              'save', {'settings': _snapshot(), 'confirm': true, 'key': key});
      final saved = _map(result['settings']);
      if (saved['Enabled'] != desired) throw StateError('语音开关未保存，请刷新后重试');
      if (!mounted) return;
      setState(() {
        _enabled = desired;
        if (disabling && !_wanted) {
          _editing = false;
          _key.clear();
          _resetCatalog();
        }
        if (id == provider && key.isNotEmpty && !disabling) {
          info['hasKey'] = true;
          if (_key.text.trim() == key) _key.clear();
        }
        _status = desired
            ? '已启用 · 配置已保存'
            : (_editing ? '配置已保存，请勾选开关启用语音。' : '语音发送已关闭。');
      });
      if (_editing &&
          id == provider &&
          _hasKey &&
          (key.isNotEmpty || desired && !wasEnabled)) {
        _refreshCatalog();
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          if (_wanted == desired) _wanted = _enabled;
          _editing = true;
          _status = '${_enabled ? "当前仍为已启用" : "尚未启用"}，保存失败。$error';
        });
      }
      rethrow;
    }
  }

  Future<bool> _commit() async {
    final form = _form.currentState;
    if (form == null) return false;
    form.changed(immediate: true);
    await form.flush();
    return mounted && !form.hasPendingChanges && form.error == null;
  }

  void _refreshCatalog() {
    if (provider == 'deepseek') return;
    _fetch('models');
    _fetch('voices');
  }

  void _scheduleVoices() {
    _debounce?.cancel();
    _requests['voices'] = (_requests['voices'] ?? 0) + 1;
    _pending.remove('voices');
    if (_hasKey && provider != 'deepseek') {
      _debounce =
          Timer(const Duration(milliseconds: 450), () => _fetch('voices'));
    }
  }

  Future<void> _fetch(String action) async {
    if (!mounted || !_editing || _invalid(_key) || _invalid(_model)) return;
    if (!_hasKey && _key.text.trim().isEmpty) {
      setState(() => _catalogInfo = '可先选内置音色，填写 Key 后自动加载账户列表。');
      return;
    }
    final revision = _requests[action] = (_requests[action] ?? 0) + 1;
    setState(() {
      _pending.add(action);
      _catalogInfo = '';
    });
    try {
      final result = await host.call(action, {
        'provider': provider,
        'key': _key.text.trim(),
        'model': _model.text.trim(),
        'search': action == 'voices' ? _search.text.trim() : '',
      });
      if (!mounted || _requests[action] != revision) return;
      setState(() => _remote[action] = _rows(result['choices']));
    } catch (e) {
      if (mounted && _requests[action] == revision) {
        setState(() => _catalogInfo = '在线列表暂不可用，已保留本地选项。$e');
      }
    } finally {
      if (mounted && _requests[action] == revision) {
        setState(() => _pending.remove(action));
      }
    }
  }

  Future<void> _action(String action) async {
    if (_busy || _invalid(_key)) return;
    if (action == 'test') {
      if (!_enabled || !_wanted) return;
      if (!await showAppDialog(context,
          title: '发送测试语音',
          body: '将保存配置并向文件传输助手发送真实语音。请确认微信与桥接已启动，录音时不要切换会话。',
          confirm: '发送测试')) {
        return;
      }
      if (!mounted ||
          _busy ||
          !_enabled ||
          !_wanted ||
          !await _commit() ||
          !_enabled) {
        return;
      }
    }
    if (!mounted || _busy) return;
    setState(() {
      _busy = true;
      _status = action == 'test' ? '正在准备语音测试…' : '正在测试 API Key…';
    });
    try {
      final result = action == 'test'
          ? await host.sendTest((id, message) {
              if (!mounted || _cancelling) return;
              setState(() {
                _testId = id;
                _status = message;
              });
            })
          : await host
              .call(action, {'provider': provider, 'key': _key.text.trim()});
      if (mounted) setState(() => _status = '${result['message'] ?? '完成'}');
    } catch (e) {
      if (mounted) setState(() => _status = '$e');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _testId = null;
          _cancelling = false;
        });
      }
    }
  }

  Future<void> _cancelTest() async {
    final id = _testId;
    if (id == null || _cancelling) return;
    setState(() {
      _cancelling = true;
      _status = '正在取消本次测试…';
    });
    try {
      await host.call('cancel-test', {'testId': id});
    } catch (e) {
      if (mounted && _testId == id) {
        setState(() {
          _cancelling = false;
          _status = '取消请求失败，请重试。$e';
        });
      }
    }
  }

  Future<void> _refreshDevices() async {
    final old = _settings['Device'];
    setState(() => _busy = true);
    try {
      final result = await host.call('devices', {'device': old});
      if (!mounted) return;
      setState(() {
        _devices = _rows(result['devices']);
        if (_settings['Device'] == old &&
            '${result['selected'] ?? ''}'.isNotEmpty) {
          _settings['Device'] = result['selected'];
        }
        _status = '已刷新播放设备。';
      });
    } catch (e) {
      if (mounted) setState(() => _status = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _choices(String label, String action, TextEditingController editor) {
    final voices = action == 'voices';
    final opts = <String, String>{};
    final query = voices ? _search.text.trim().toLowerCase() : '';
    for (final row in [..._rows(info[action]), ...?_remote[action]]) {
      var id = '${row['Id'] ?? ''}';
      if (voices && provider == 'siliconflow') {
        final base = info['defaults']['Model'] as String;
        if (id.startsWith('$base:')) {
          id = _modelValue + id.substring(base.length);
        }
      }
      final name = '${row['Name'] ?? id}';
      if (id.isEmpty ||
          (id != editor.text &&
              query.isNotEmpty &&
              !'$id $name'.toLowerCase().contains(query))) {
        continue;
      }
      opts.putIfAbsent(id, () => name);
    }
    final selected = editor.text.trim();
    if (selected.isNotEmpty) {
      opts.putIfAbsent(selected, () => '自定义$label · $selected');
    }
    return FieldRow(
        label: label,
        child: LauncherCombo(
          value: selected,
          items: opts.keys.toList(),
          itemLabels: opts,
          onChanged: voices
              ? (v) {
                  if (v != null) {
                    setState(() {
                      _voice.text = v;
                      if (!_invalid(_model) && !_invalid(_voice)) _remember();
                    });
                  }
                }
              : _changeModel,
        ));
  }

  Future<void> _install() async {
    try {
      await widget.controller.platform.openVoiceDriver();
    } catch (e) {
      if (mounted) setState(() => _status = '打开声卡安装器失败。$e');
    }
  }

  Widget _guide() => LauncherExpander(
      title: '首次使用 · 从安装声卡到发送测试',
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Small(
            '1. 检查下方设备列表。已有 CABLE Input 就跳过安装。没有时点「安装虚拟声卡」，按提示完成安装，必要时重启系统。'),
        const SizedBox(height: 8),
        const Small(
            '2. 打开微信设置，把麦克风选为 CABLE Output。在微信快捷键里设置「发语音」，并在本页填写相同组合，例如 Ctrl+Alt。'),
        const SizedBox(height: 8),
        const Small(
            '3. 按下方按钮打开所选厂商的官网，创建 API Key 并粘贴到本页，点击「测试 API Key 连接」。BreezeBlue 默认用中英双语版和大肥鱼（机灵版）。语气指令可以留空。'),
        const SizedBox(height: 8),
        const Small(
            '4. 本页播放设备选 CABLE Input。确认群聊、私聊和概率，保存并启用。概率设为 0 时仍会响应明确的语音请求。'),
        const SizedBox(height: 8),
        const Small(
            '5. 登录微信并启动桥接，打开文件传输助手，清空输入框。点击发送测试并确认，录音完成前请勿切换窗口。试发合成最长等 30 秒，可随时取消本次测试。日常回复仍按下方设置等待。'),
        const SizedBox(height: 12),
        LauncherButton('安装虚拟声卡', onPressed: _install)
      ]));

  @override
  Widget build(BuildContext context) => AutoSaveForm(
      key: _form,
      save: _save,
      child: PageScroll(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        PageHeader(title: '语音发送', actions: [
          RefreshButton(onPressed: _loading || _busy ? null : _load)
        ]),
        const SizedBox(height: 12),
        if (_loading) const LinearProgressIndicator(),
        if (!_loading && _settings.isNotEmpty) ...[
          LauncherCard(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                LauncherCheckbox(
                    value: _wanted,
                    label: '启用语音发送（实验性）',
                    enabled: host.supported,
                    onChanged: (v) => setState(() {
                          _wanted = v;
                          _editing = v || _enabled;
                          _status = v ? '正在检查声卡和配置…' : '正在关闭语音发送…';
                        })),
                const Small('录音会切换到微信前台并占用焦点。关闭后只发送文字，不再合成语音。'),
                if (_status.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Small(_status)
                ],
                if (_editing) ...[
                  const SizedBox(height: 10),
                  _guide(),
                ]
              ])),
          if (_editing) ...[
            const SizedBox(height: 12),
            LauncherCard(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                  const H2('模型与音色'),
                  const SizedBox(height: 12),
                  FieldRow(
                      label: '语音厂商',
                      child: LauncherCombo(
                          value: provider,
                          enabled: !_busy && _key.text.trim().isEmpty,
                          items: _providers.map((e) => '${e['Id']}').toList(),
                          itemLabels: {
                            for (final p in _providers)
                              '${p['Id']}': '${p['Name']}'
                          },
                          onChanged: _changeProvider)),
                  const SizedBox(height: 10),
                  LauncherField(
                      label: 'API Key',
                      rule: _rules[_key],
                      controller: _key,
                      obscure: true,
                      hint: _hasKey ? '已保存，留空保留原 Key' : '粘贴当前厂商的 API Key',
                      onChanged: (_) => setState(() {})),
                  const SizedBox(height: 10),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    LauncherButton('获取 API Key',
                        onPressed: () => widget.controller.platform
                            .openPath('${info['KeyUrl']}')),
                    LauncherButton('测试 API Key 连接',
                        onPressed: _busy ? null : () => _action('check-key')),
                    LauncherButton('刷新模型',
                        onPressed: _pending.contains('models')
                            ? null
                            : () => _fetch('models')),
                    LauncherButton('刷新音色',
                        onPressed: _pending.contains('voices')
                            ? null
                            : () => _fetch('voices')),
                  ]),
                  const SizedBox(height: 10),
                  if (_pending.isNotEmpty) const Small('正在加载账户列表，可先使用内置选项。'),
                  if (_catalogInfo.isNotEmpty) Small(_catalogInfo),
                  _choices('模型', 'models', _model),
                  const SizedBox(height: 10),
                  LauncherField(
                      label: '音色搜索',
                      controller: _search,
                      autoSave: false,
                      hint: '输入名称或音色 ID',
                      onChanged: (_) => setState(_scheduleVoices)),
                  const SizedBox(height: 10),
                  _choices('音色', 'voices', _voice),
                  const SizedBox(height: 8),
                  LauncherExpander(
                      title: '自定义模型和音色 ID',
                      child: Column(children: [
                        LauncherField(
                            label: '模型 ID',
                            rule: _rules[_model],
                            controller: _model,
                            onChanged: _changeModel),
                        LauncherField(
                            label: '音色 ID',
                            rule: _rules[_voice],
                            controller: _voice,
                            onChanged: (_) => setState(() {}))
                      ])),
                  const SizedBox(height: 10),
                  if (provider == 'breezeblue' ||
                      (provider == 'siliconflow' &&
                          !_modelValue.contains('MOSS')))
                    LauncherField(
                        label: '语气指令（可选）',
                        rule: _rules[_instructions],
                        controller: _instructions,
                        maxLines: 3,
                        hint: '默认留空，使用音色原本的语气'),
                  Small(switch (provider) {
                    'breezeblue' => 'BreezeBlue 可按名称搜索音色，模型和音色会分别记住上次选择。',
                    'minimax' => 'MiniMax 可选择系统音色，也可刷新账户音色。此处不发送语气指令。',
                    'siliconflow' =>
                      '切换 CosyVoice 或 MOSS 时会切换到对应的音色。MOSS 不使用自由语气指令。',
                    _ => 'DeepSeek 使用内置音色，合成可能产生费用。'
                  }),
                ])),
            const SizedBox(height: 12),
            LauncherCard(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                  const H2('发送范围'),
                  const SizedBox(height: 8),
                  Wrap(spacing: 16, children: [
                    LauncherCheckbox(
                        value: _settings['Private'] == true,
                        label: '私聊',
                        onChanged: (v) =>
                            setState(() => _settings['Private'] = v)),
                    LauncherCheckbox(
                        value: _settings['Groups'] == true,
                        label: '群聊',
                        onChanged: (v) =>
                            setState(() => _settings['Groups'] = v)),
                  ]),
                  ResponsiveColumns(children: [
                    Expanded(
                        child: LauncherField(
                            label: '自动发送概率（0～100%）',
                            rule: _rules[_probability],
                            controller: _probability)),
                    const SizedBox(width: 14),
                    Expanded(
                        child: LauncherField(
                            label: '合成超时（5～90 秒）',
                            rule: _rules[_timeout],
                            controller: _timeout)),
                  ]),
                  const Small('在所选范围内，对方明确说「发一条语音听听」时优先用语音回复。其他消息按概率决定。'),
                ])),
            const SizedBox(height: 12),
            LauncherCard(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                  const H2('声卡与测试'),
                  const SizedBox(height: 10),
                  const Small('本页选 CABLE Input，微信麦克风选 CABLE Output。'),
                  if (!_devices.any((d) => d['id'] == _settings['Device']))
                    const Small('未匹配到播放设备，请检查虚拟声卡并重新选择。'),
                  const SizedBox(height: 8),
                  FieldRow(
                      label: '播放设备',
                      child: LauncherCombo(
                          value: '${_settings['Device'] ?? ''}',
                          items: _devices.map((d) => '${d['id']}').toList(),
                          itemLabels: {
                            for (final d in _devices)
                              '${d['id']}': '${d['name']}'
                          },
                          onChanged: (v) =>
                              setState(() => _settings['Device'] = v))),
                  const SizedBox(height: 10),
                  LauncherField(
                      label: '微信发语音快捷键',
                      rule: _rules[_hotkey],
                      controller: _hotkey),
                  const SizedBox(height: 10),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    LauncherButton('刷新声卡',
                        onPressed: _busy ? null : _refreshDevices),
                    LauncherButton(_enabled ? '保存语音配置' : '保存并启用',
                        kind: LauncherButtonKind.primary,
                        onPressed: _busy
                            ? null
                            : () async {
                                if (!_enabled) setState(() => _wanted = true);
                                await _commit();
                              }),
                    if (_testId != null)
                      LauncherButton('取消本次测试',
                          onPressed: _cancelling ? null : _cancelTest)
                    else
                      LauncherButton('发送测试语音到文件传输助手',
                          onPressed: _busy || !_enabled || !_wanted
                              ? null
                              : () => _action('test')),
                    if (!_enabled && !_wanted)
                      LauncherButton('收起设置',
                          onPressed: () => setState(() => _editing = false)),
                  ]),
                  if (_status.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Small(_status)
                  ],
                ]))
          ]
        ] else if (!_loading)
          Small(_status),
      ])));
}
