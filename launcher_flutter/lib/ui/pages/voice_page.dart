import 'package:material_ui/material_ui.dart';
import '../../app/launcher_controller.dart';
import '../../platform/voice_host.dart';
import '../../ui/widgets/launcher_widgets.dart';

class VoicePage extends StatefulWidget {
  const VoicePage({super.key, required this.controller, this.voiceHost});
  final LauncherAppController controller;
  final VoiceHost? voiceHost;
  @override
  State<VoicePage> createState() => _VoicePageState();
}

class _VoicePageState extends State<VoicePage> {
  static const _scope = 'launcher/settings/voice';
  final _form = GlobalKey<AutoSaveFormState>();
  bool _draftReady = false;
  bool _savedEnabled = false;
  bool _restoringDraft = false;
  Map<String, TextEditingController> get _draftFields => {
        'key': _key,
        'model': _model,
        'voice': _voice,
        'speed': _speed,
        'instructions': _instructions,
        'hotkey': _hotkey,
        'timeout': _timeout,
        'probability': _probability,
      };
  Map<String, Object?> _draftSnapshot() => {
        'settings': Map<String, dynamic>.from(_settings),
        for (final entry in _draftFields.entries) entry.key: entry.value.text,
      };
  void _stageDraft() {
    if (!_draftReady || _restoringDraft) return;
    widget.controller.themeSettingsDrafts.update(_scope, _draftSnapshot());
  }

  void _change(VoidCallback action) {
    setState(action);
    _stageDraft();
  }

  void _restoreDraft() {
    final draft = widget.controller.themeSettingsDrafts.read(_scope);
    _settings = Map<String, dynamic>.from(draft['settings'] as Map);
    for (final entry in _draftFields.entries) {
      entry.value.text = draft[entry.key] as String;
    }
  }

  late final host = widget.voiceHost ?? widget.controller.platform.voiceHost;
  bool get _linux =>
      !widget.controller.platform.isWindows &&
      widget.controller.platform.isLinux;
  bool get _linuxAudio => _linux && !host.supported;
  Map<String, bool>? _audioChecks;

  Future<void> _checkLinuxAudio() async {
    setState(() => _loading = true);
    Map<String, bool>? result;
    try {
      result = await widget.controller.platform.linuxDesktopChecks();
    } catch (_) {
      // 自检脚本缺失或结果不完整时提供可操作提示，不显示原始异常。
    }
    if (!mounted) return;
    setState(() {
      _audioChecks = result;
      _loading = false;
    });
  }

  final _key = TextEditingController();
  final _model = TextEditingController();
  final _voice = TextEditingController();
  final _preview = TextEditingController(text: '你好呀，我是鲸鲸。');
  final _speed = TextEditingController();
  final _instructions = TextEditingController();
  final _hotkey = TextEditingController();
  final _timeout = TextEditingController();
  final _probability = TextEditingController();
  final _search = TextEditingController();
  Map<String, dynamic> _settings = {};
  List<Map<String, dynamic>> _providers = [],
      _devices = [],
      _models = [],
      _voices = [];
  bool _loading = true, _busy = false, _cancelling = false;
  bool get _local => provider == 'local-openai';
  String? _testId;
  final Map<String, int> _requestRevision = {};
  String _status = '正在读取语音配置…';
  String _deviceError = '';
  String get provider => '${_settings['Provider'] ?? 'breezeblue'}';
  Map<String, dynamic>? get providerInfo =>
      _providers.where((p) => p['Id'] == provider).firstOrNull;

  @override
  void initState() {
    super.initState();
    if (_linuxAudio) {
      _checkLinuxAudio();
      return;
    }
    for (final field in _draftFields.values) {
      field.addListener(_stageDraft);
    }
    _search.addListener(_refreshSearch);
    _load();
  }

  void _refreshSearch() => setState(() {});

  @override
  void dispose() {
    for (final editor in [
      _key,
      _model,
      _voice,
      _speed,
      _preview,
      _instructions,
      _hotkey,
      _timeout,
      _probability,
      _search
    ]) {
      editor.dispose();
    }
    super.dispose();
  }

  List<Map<String, dynamic>> _maps(dynamic raw) =>
      raw is List ? raw.whereType<Map<String, dynamic>>().toList() : [];

  Future<void> _refresh() async {
    if (await _form.currentState?.flush() != true || !mounted) return;
    await _load();
  }

  Future<void> _load() async {
    final revision = _form.currentState?.revision;
    try {
      final result = await host.call('load');
      if (!mounted) return;
      if (revision != null && revision != _form.currentState?.revision) return;
      _change(() {
        _restoringDraft = true;
        _settings = Map<String, dynamic>.from(result['settings'] as Map);
        _savedEnabled = _settings['Enabled'] == true;
        _providers = _maps(result['providers']);
        final selectedProvider = _providers
            .where((row) => row['Id'] == _settings['Provider'])
            .firstOrNull;
        _models = _maps(selectedProvider?['models']);
        _voices = _maps(selectedProvider?['voices']);
        _deviceError = '${result['deviceError'] ?? ''}';
        _devices = _maps(result['devices']);
        _model.text = '${_settings['Model'] ?? ''}';
        _voice.text = '${_settings['Voice'] ?? ''}';
        if (_settings['Provider'] == 'volcengine') {
          _model.text = '${_settings['Model'] ?? 'standard'}';
          _voice.text =
              '${_settings[_model.text == 'clone' ? 'CloneVoice' : 'StandardVoice'] ?? _settings['Voice'] ?? ''}';
        }
        _speed.text = '${_settings['Speed'] ?? 1.0}';
        _instructions.text = '${_settings['Instructions'] ?? ''}';
        _hotkey.text = '${_settings['RecordingHotkey'] ?? 'Ctrl+Alt'}';
        _timeout.text = '${_settings['SynthTimeoutSec'] ?? 85}';
        _probability.text = '${_settings['Probability'] ?? 25}';
        widget.controller.themeSettingsDrafts.open(_scope, _draftSnapshot());
        _restoreDraft();
        if (widget.controller.themeSettingsDrafts.isDirty(_scope)) {
          _form.currentState?.restoreDraft();
        }
        _draftReady = true;
        _restoringDraft = false;
        _loading = false;
        _status = '配置已读取。离开当前表单输入框后自动保存。';
      });
    } catch (error) {
      if (mounted) {
        _change(() {
          _loading = false;
          _status = '$error';
        });
      }
    }
  }

  InputRules get _rules => {
        if (provider == 'volcengine')
          _speed: numberRule('语速倍率', 0.5, 2, integer: false),
        _probability: numberRule('自动发送概率', 0, 100, integer: false),
        _timeout: numberRule('合成超时', 5, 90, integer: false),
        _key: lengthRule('API Key', 250, codePoints: true),
        _model: lengthRule('模型 ID', 160, codePoints: true),
        _voice: lengthRule('音色 ID', 160, codePoints: true),
        _instructions: lengthRule('语气指令', 1000, codePoints: true),
        _hotkey: lengthRule('语音快捷键', 60, codePoints: true),
      };

  Map<String, dynamic> _snapshot() {
    checkInputs(_rules);
    final chance = double.tryParse(_probability.text);
    final timeout = double.tryParse(_timeout.text);
    final speed = double.tryParse(_speed.text);
    if (chance == null || !chance.isFinite || chance < 0 || chance > 100) {
      throw const FormatException('概率须为 0～100');
    }
    if (timeout == null || !timeout.isFinite || timeout < 5 || timeout > 90) {
      throw const FormatException('合成超时须为 5～90 秒');
    }
    if (provider == 'volcengine' &&
        (speed == null || !speed.isFinite || speed < 0.5 || speed > 2)) {
      throw const FormatException('火山引擎语速倍率须为 0.5～2.0');
    }
    if (_local) {
      final id = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]*(?:\.[A-Za-z0-9_-]+)*$');
      for (final field in [_model, _voice]) {
        final value = field.text.trim();
        if (!id.hasMatch(value) ||
            RegExp(r'\.(wav|mp3|flac|ogg|m4a|aac)$', caseSensitive: false)
                .hasMatch(value)) {
          throw const FormatException('请填写本机模型和音色 ID，不能使用路径或参考文件');
        }
      }
    }
    final standardVoice = _model.text == 'standard'
        ? _voice.text.trim()
        : '${_settings['StandardVoice'] ?? ''}';
    final cloneVoice = _model.text == 'clone'
        ? _voice.text.trim()
        : '${_settings['CloneVoice'] ?? ''}';
    return {
      ..._settings,
      'Model': _model.text.trim(),
      'Voice': _voice.text.trim(),
      if (provider == 'volcengine') ...{
        'StandardVoice': standardVoice,
        'CloneVoice': cloneVoice,
        'Speed': speed,
      },
      'Instructions': _local ? '' : _instructions.text.trim(),
      'RecordingHotkey': _hotkey.text.trim(),
      'Probability': chance,
      'SynthTimeoutSec': timeout
    };
  }

  Future<void> _save() async {
    if (_loading || !host.supported || _settings.isEmpty) {
      throw StateError('请先读取语音配置');
    }
    _stageDraft();
    // 关闭语音不应被无效草稿阻塞。单独落盘开关，保留其他输入和未保存提示。
    final Map<String, dynamic> snapshot;
    try {
      _rememberModelVoice();
      snapshot = _snapshot();
    } on FormatException {
      if (_savedEnabled && _settings['Enabled'] == false) {
        final result = await host.call('disable');
        if (result['ok'] == false || result['settings']?['Enabled'] != false) {
          throw StateError('关闭语音失败');
        }
        _savedEnabled = false;
        if (mounted) _change(() => _status = '语音已关闭，其他设置仍需修正。');
      }
      rethrow;
    }
    final savedDraft = _draftSnapshot();
    final key = _local ? '' : _key.text;
    final drafts = widget.controller.themeSettingsDrafts;
    try {
      final result =
          await host.call('save', {'settings': snapshot, 'key': key});
      if (result['ok'] == false) throw StateError('语音设置保存失败');
      _savedEnabled = snapshot['Enabled'] == true;
      final latest = drafts.read(_scope);
      // 成功写入的密钥无需继续留在内存草稿；飞行中新输入仍归用户所有。
      final baseline = Map<String, Object?>.from(savedDraft)..['key'] = '';
      if (latest['key'] == key) latest['key'] = '';
      drafts.commit(_scope, baseline);
      drafts.update(_scope, latest);
      if (mounted) {
        _change(() {
          AutoSaveForm.clearSavedSecret(_key, key);
          _status = '语音发送设置已保存。';
        });
      }
    } catch (error) {
      if (mounted) _change(() => _status = '保存失败：$error');
      rethrow;
    }
  }

  Future<void> _action(String action) async {
    if (_busy || (_local && action != 'preview')) return;
    if (action == 'test') {
      if (!await showAppDialog(context,
          title: '发送测试语音',
          body: '将保存配置并向文件传输助手发送真实语音。请确认微信与桥接已启动，录音时不要切换会话。',
          confirm: '发送测试')) {
        return;
      }
    }
    if (mounted) {
      _change(() {
        _busy = true;
        _status = '正在执行…';
      });
    }
    try {
      if (action == 'test' && await _form.currentState?.submit() != true) {
        return;
      }
      final providerAtStart = provider;
      final revision = (_requestRevision[action] ?? 0) + 1;
      _requestRevision[action] = revision;
      final result = action == 'test'
          ? await host.sendTest((id, message) {
              if (!mounted || _cancelling) return;
              _change(() {
                _testId = id;
                _status = message;
              });
            })
          : await host.call(action, {
              'provider': provider,
              'key': _local ? '' : _key.text,
              'model': _model.text,
              if (action == 'preview') ...{
                'settings': _previewSettings(),
                'text': _preview.text
              },
              'search': _search.text
            });
      if (!mounted) return;
      if (_requestRevision[action] != revision || provider != providerAtStart) {
        return;
      }
      _change(() {
        if (action == 'models') _models = _maps(result['choices']);
        if (action == 'voices') _voices = _maps(result['choices']);
        _status = '${result['message'] ?? '读取成功'}';
      });
    } catch (error) {
      if (mounted) _change(() => _status = '$error');
    } finally {
      if (mounted) {
        _change(() {
          _busy = false;
          _testId = null;
          _cancelling = false;
        });
      }
    }
  }

  Map<String, dynamic> _previewSettings() {
    final settings = _snapshot();
    if (!_local) return settings;
    // 试听不需要历史厂商的配置、设备或快捷键。
    return {
      for (final name in ['Provider', 'Model', 'Voice', 'SynthTimeoutSec'])
        name: settings[name],
    };
  }

  void _rememberModelVoice() {
    if (provider == 'volcengine') return;
    final profiles =
        Map<String, dynamic>.from((_settings['Profiles'] as Map?) ?? {});
    final profile =
        Map<String, dynamic>.from((profiles[provider] as Map?) ?? {});
    final voices =
        Map<String, dynamic>.from((profile['ModelVoices'] as Map?) ?? {});
    if (_model.text.trim().isNotEmpty && _voice.text.trim().isNotEmpty) {
      voices[_model.text.trim()] = _voice.text.trim();
    }
    profiles[provider] = {...profile, 'ModelVoices': voices};
    _settings['Profiles'] = profiles;
  }

  void _changeModel(String id) {
    if (provider == 'volcengine' ||
        id.trim().isEmpty ||
        id.trim() == _model.text.trim()) {
      return;
    }
    _rememberModelVoice();
    final profiles =
        Map<String, dynamic>.from((_settings['Profiles'] as Map?) ?? {});
    final profile =
        Map<String, dynamic>.from((profiles[provider] as Map?) ?? {});
    final voices =
        Map<String, dynamic>.from((profile['ModelVoices'] as Map?) ?? {});
    final defaults = providerInfo?['defaults'] as Map? ?? const {};
    _change(() {
      _model.text = id.trim();
      _voice.text = '${voices[id.trim()] ?? defaults['Voice'] ?? ''}';
      _voices = [];
      _settings['Profiles'] = {
        ...profiles,
        provider: {...profile, 'ModelVoices': voices}
      };
      _search.clear();
    });
  }

  Future<void> _cancelTest() async {
    final id = _testId;
    if (id == null || _cancelling) return;
    _change(() {
      _cancelling = true;
      _status = '正在取消本次测试…';
    });
    try {
      await host.call('cancel-test', {'testId': id});
    } catch (error) {
      if (mounted && _testId == id) {
        _change(() {
          _cancelling = false;
          _status = '取消请求失败，请重试。$error';
        });
      }
    }
  }

  void _changeProvider(String? label) {
    if (label == null) return;
    _rememberModelVoice();
    for (final key in ['models', 'voices']) {
      _requestRevision[key] = (_requestRevision[key] ?? 0) + 1;
    }
    final next = _providers.firstWhere((p) => p['Name'] == label);
    final profiles =
        Map<String, dynamic>.from((_settings['Profiles'] as Map?) ?? {});
    profiles[provider] = {
      'Model': _model.text,
      'Voice': _voice.text,
      'Instructions': _instructions.text,
      if (provider != 'volcengine')
        'ModelVoices': Map<String, dynamic>.from(
            ((profiles[provider] as Map?)?['ModelVoices'] as Map?) ?? {}),
      if (provider == 'volcengine') ...{
        'StandardVoice': _model.text == 'standard'
            ? _voice.text
            : '${_settings['StandardVoice'] ?? ''}',
        'CloneVoice': _model.text == 'clone'
            ? _voice.text
            : '${_settings['CloneVoice'] ?? ''}',
        'Speed': _speed.text,
      },
    };
    if (next['Id'] == 'local-openai') {
      final saved = profiles[next['Id']];
      if (saved is! Map ||
          (saved['ModelVoices'] != null && saved['ModelVoices'] is! Map)) {
        profiles.remove(next['Id']);
      }
    }
    final profile = profiles[next['Id']] ?? next['defaults'];
    _change(() {
      _settings['Profiles'] = profiles;
      _settings['Provider'] = next['Id'];
      _settings.remove('Address');
      _key.clear();
      _models = _maps(next['models']);
      _voices = _maps(next['voices']);
      if (profile is Map) {
        _model.text = '${profile['Model'] ?? ''}';
        final modelVoices =
            Map<String, dynamic>.from((profile['ModelVoices'] as Map?) ?? {});
        _voice.text = '${modelVoices[_model.text] ?? profile['Voice'] ?? ''}';
        _instructions.text = '${profile['Instructions'] ?? ''}';
      }
      if (_local) {
        // 切换服务只保存选择。即使旧服务已开启，首次使用本机服务也要单独确认。
        _settings['Enabled'] = false;
        _settings['StandardVoice'] = '';
        _settings['CloneVoice'] = '';
        _instructions.clear();
        _search.clear();
        _status = '已切到本机语音。可先试听，再手动开启语音发送。';
      }
      if (next['Id'] == 'volcengine') {
        _model.text =
            '${profile is Map ? profile['Model'] ?? 'standard' : 'standard'}';
        _voice.text =
            '${profile is Map ? profile[_model.text == 'clone' ? 'CloneVoice' : 'StandardVoice'] ?? profile['Voice'] ?? '' : ''}';
        if (profile is Map) {
          _settings['StandardVoice'] =
              profile['StandardVoice'] ?? profile['Voice'] ?? '';
          _settings['CloneVoice'] = profile['CloneVoice'] ?? '';
        }
        _speed.text = '${profile is Map ? profile['Speed'] ?? 1.0 : 1.0}';
      }
    });
  }

  Widget _choices(String label, List<Map<String, dynamic>> options,
      TextEditingController editor) {
    final query = _search.text.trim().toLowerCase();
    // 保留正在使用的音色，筛选不能悄悄改掉用户选择。
    if (editor == _voice && query.isNotEmpty) {
      options = options
          .where((item) =>
              item['Id'] == editor.text ||
              '${item['Id'] ?? ''}'.toLowerCase().contains(query) ||
              '${item['Name'] ?? ''}'.toLowerCase().contains(query))
          .toList();
    }
    return FieldRow(
        label: label,
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (options.isNotEmpty)
            LauncherCombo(
                value: options
                        .where((e) => e['Id'] == editor.text)
                        .map((e) => '${e['Name']}（${e['Id']}）')
                        .firstOrNull ??
                    '',
                items: options.map((e) => '${e['Name']}（${e['Id']}）').toList(),
                onChanged: (value) {
                  final picked = options
                      .firstWhere((e) => '${e['Name']}（${e['Id']}）' == value);
                  if (editor == _model) {
                    _changeModel('${picked['Id']}');
                  } else {
                    _change(() => editor.text = '${picked['Id']}');
                  }
                }),
          LauncherField(
              rule: _rules[editor], controller: editor, hint: '$label ID'),
        ]));
  }

  Future<void> _installDriver() async {
    if (!await showAppDialog(context,
        title: '安装虚拟声卡',
        body: '将启动已校验的 VB-CABLE 官方安装程序；按提示安装并重启电脑。',
        confirm: '打开安装程序')) {
      return;
    }
    try {
      await widget.controller.openVoiceDriver();
      if (mounted) {
        _change(() => _status = '请完成驱动安装并重启，然后刷新声卡。');
      }
    } catch (error) {
      if (mounted) {
        _change(() => _status = '打开驱动安装程序失败：$error');
      }
    }
  }

  Widget _linuxVoicePage(ThemeFeatureScope? scope) {
    final refresh = _loading ? null : _checkLinuxAudio;
    scope?.bind({'refresh': ThemeFeatureAction('重新检测', refresh)});
    final checks = _audioChecks;
    if (scope != null && scope.document) {
      scope.project(loading: _loading, summary: {
        'hasDeviceError': checks == null ||
            checks['pactl'] != true ||
            checks['paplay'] != true ||
            checks['ffprobe'] != true,
        'testing': false,
      });
      return const SizedBox.shrink();
    }
    const tools = {
      'pactl': '音频路由',
      'paplay': '音频播放',
      'ffprobe': '语音时长检测',
    };
    return PageScroll(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        PageHeader(title: '语音发送', actions: [
          LauncherButton('重新检测', icon: Icons.refresh, onPressed: refresh),
        ]),
        const SizedBox(height: 12),
        LauncherCard(
            child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const H2('Linux 语音环境'),
            const SizedBox(height: 8),
            const Small('桌面语音适配器缺失，请检查桌面包是否完整。下方检测不会录音或发送消息。'),
            const SizedBox(height: 16),
            if (_loading)
              const LinearProgressIndicator()
            else if (checks == null)
              const Small('无法读取检测结果，请在诊断页运行 Linux 环境自检。')
            else ...[
              for (final tool in tools.entries)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(children: [
                    Icon(
                        checks[tool.key] == true
                            ? Icons.check_circle_outline
                            : Icons.info_outline,
                        size: 18),
                    const SizedBox(width: 8),
                    Expanded(child: Label('${tool.value} · ${tool.key}')),
                    Small(checks[tool.key] == true ? '已安装' : '未找到'),
                  ]),
                ),
              const SizedBox(height: 12),
              if (checks['pactl'] != true || checks['paplay'] != true)
                const Small(
                    'Ubuntu 请安装 pulseaudio-utils，并确认当前用户可使用 PulseAudio 或 PipeWire 的兼容服务。'),
              if (checks['ffprobe'] != true)
                const Small('Ubuntu 请安装 ffmpeg，其中包含 ffprobe。'),
              if (checks['wechat'] != true || checks['compatible'] != true)
                const Small('请安装受支持的 Linux 微信版本，并在诊断页检查桌面环境。'),
            ],
          ],
        )),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scope = ThemeFeatureScope.of(context);
    if (_linuxAudio) return _linuxVoicePage(scope);
    final section = scope?.section;
    scope?.bind({
      'keyPage': ThemeFeatureAction(
          '打开当前厂商的密钥页面',
          _busy ||
                  _loading ||
                  (providerInfo?['KeyUrl'] ?? '').toString().isEmpty
              ? null
              : () => widget.controller.platform
                  .openPath('${providerInfo?['KeyUrl']}')),
      'save': ThemeFeatureAction(
          '保存语音配置',
          _local || _busy || _loading || _settings.isEmpty
              ? null
              : () => _form.currentState?.submit()),
      'checkKey': ThemeFeatureAction('测试语音服务密钥',
          _local || _busy || _loading ? null : () => _action('check-key')),
      'test': ThemeFeatureAction(
          '向文件传输助手发送测试语音',
          _local || _busy || _testId != null || _settings['Enabled'] != true
              ? null
              : () => _action('test')),
      'cancelTest': ThemeFeatureAction(
          '取消语音测试', _testId == null || _cancelling ? null : _cancelTest),
      if (!_linux)
        'driver': ThemeFeatureAction(
            '打开官方驱动安装程序', _busy || _loading ? null : _installDriver),
      'refresh': ThemeFeatureAction('刷新语音配置', _busy ? null : _refresh),
      'models': ThemeFeatureAction(
          '获取模型', _local || _busy ? null : () => _action('models')),
      'voices': ThemeFeatureAction(
          '获取音色', _local || _busy ? null : () => _action('voices')),
      'preview': ThemeFeatureAction(
          '试听语音', _local || _busy ? null : () => _action('preview')),
    });
    if (scope != null && scope.document) {
      scope.project(loading: _loading, summary: {
        'devices': _devices.length,
        'providers': _providers.length,
        'hasDeviceError': _deviceError.isNotEmpty,
        'testing': _testId != null
      });
      return const SizedBox.shrink();
    }
    return AutoSaveForm(
        key: _form,
        save: _save,
        child: PageScroll(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
              PageHeader(
                  title: '语音发送',
                  actions: [RefreshButton(onPressed: _busy ? null : _refresh)]),
              const SizedBox(height: 12),
              Small(_status),
              const SizedBox(height: 12),
              if (_loading) const LinearProgressIndicator(),
              if (!_loading && _settings.isNotEmpty) ...[
                if (section == null || section == 'delivery') ...<Widget>[
                  LauncherCard(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                        const H2('语音发送（实验性）'),
                        const SizedBox(height: 8),
                        LauncherCheckbox(
                            value: _settings['Enabled'] == true,
                            label: '启用语音发送（实验性）',
                            enabled: host.supported,
                            autoSave: false,
                            onChanged: (value) {
                              _change(() => _settings['Enabled'] = value);
                              // 切换语音是明确的提交操作，即使焦点还在输入框也要执行。
                              final form = _form.currentState;
                              form?.changed();
                              form?.flush();
                            }),
                        Small(_linux
                            ? '需要微信前台和独立录音通道。合成失败可转文字，开始录音后不会补发。'
                            : '录音需要微信前台和虚拟声卡。失败转文字；已发送的消息不会撤回。'),
                        const SizedBox(height: 10),
                        LauncherField(
                            label: '自动发送概率（%）',
                            rule: _rules[_probability],
                            controller: _probability),
                        Wrap(spacing: 16, children: [
                          LauncherCheckbox(
                              value: _settings['Groups'] == true,
                              label: '群聊',
                              onChanged: (v) =>
                                  _change(() => _settings['Groups'] = v)),
                          LauncherCheckbox(
                              value: _settings['Private'] == true,
                              label: '私聊',
                              onChanged: (v) =>
                                  _change(() => _settings['Private'] = v)),
                        ]),
                        if (_linux)
                          const Small(
                              '请在微信桥接中允许 Linux 自动发送，并将微信麦克风设为系统默认。录音时请勿切换会话。')
                        else
                          LauncherField(
                            label: '微信录音快捷键',
                            rule: _rules[_hotkey],
                            controller: _hotkey),
                        const SizedBox(height: 10),
                        LauncherField(
                            label: '合成超时（5～90 秒）',
                            rule: _rules[_timeout],
                            controller: _timeout),
                      ])),
                ],
                if (section == null) const SizedBox(height: 12),
                if (section == null || section == 'model') ...<Widget>[
                  LauncherCard(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                        const H2('模型与音色'),
                        const SizedBox(height: 10),
                        FieldRow(
                            label: '语音厂商',
                            child: LauncherCombo(
                                value: '${providerInfo?['Name'] ?? ''}',
                                saveBeforeChange: true,
                                items: _providers
                                    .map((p) => '${p['Name']}')
                                    .toList(),
                                onChanged: _changeProvider)),
                        const SizedBox(height: 10),
                        if (_local) ...[
                          const Small(
                              '请先在本机启动兼容 OpenAI 语音合成接口的服务。固定地址为 http://127.0.0.1:8880/v1/audio/speech。'),
                          const SizedBox(height: 8),
                          const Small(
                              '仅发送文本、模型和音色 ID，要求服务直接返回 WAV，最长等待 30 秒。请确认本机服务如何处理文本。'),
                          const SizedBox(height: 10),
                          LauncherField(
                              label: '本机模型 ID',
                              rule: _rules[_model],
                              controller: _model),
                          LauncherField(
                              label: '本机音色 ID',
                              rule: _rules[_voice],
                              controller: _voice),
                          LauncherField(
                              label: '试听文本',
                              autoSave: false,
                              controller: _preview),
                          const Small('试听只在电脑播放。切换到本机服务后，需要手动开启语音发送。'),
                          LauncherButton('本地试听',
                              onPressed:
                                  _busy ? null : () => _action('preview')),
                        ] else ...[
                          LauncherField(
                              label: '当前厂商 API Key（留空保留）',
                              rule: _rules[_key],
                              controller: _key,
                              obscure: true),
                          Small(providerInfo?['hasKey'] == true
                              ? '当前厂商已保存 Key'
                              : '当前厂商未保存 Key'),
                          const SizedBox(height: 10),
                          Wrap(spacing: 8, runSpacing: 8, children: [
                            LauncherButton('打开当前厂商的 Key 页面',
                                onPressed: () => widget.controller.platform
                                    .openPath('${providerInfo?['KeyUrl']}')),
                            if (provider != 'volcengine')
                              LauncherButton('测试 API Key 连接',
                                  onPressed: _busy
                                      ? null
                                      : () => _action('check-key')),
                            if (provider != 'volcengine')
                              LauncherButton('刷新模型',
                                  onPressed:
                                      _busy ? null : () => _action('models')),
                            if (provider != 'volcengine')
                              LauncherButton('刷新音色',
                                  onPressed:
                                      _busy ? null : () => _action('voices')),
                          ]),
                        ],
                        const SizedBox(height: 10),
                        if (provider == 'volcengine') ...[
                          FieldRow(
                              label: '合成模式',
                              child: LauncherCombo(
                                  value: _model.text,
                                  items: const ['standard', 'clone'],
                                  itemLabels: const {
                                    'standard': '标准音色 2.0',
                                    'clone': '已有复刻音色 2.0',
                                  },
                                  onChanged: (mode) {
                                    if (mode == null) return;
                                    _change(() {
                                      _settings[_model.text == 'clone'
                                          ? 'CloneVoice'
                                          : 'StandardVoice'] = _voice.text;
                                      _model.text = mode;
                                      _voice.text =
                                          '${_settings[mode == 'clone' ? 'CloneVoice' : 'StandardVoice'] ?? ''}';
                                    });
                                  })),
                          if (_model.text == 'clone')
                            const Small('复刻音色需先在火山引擎控制台完成训练并取得音色 ID。'),
                          if (_model.text == 'clone')
                            LauncherField(
                                label: '复刻音色 ID',
                                rule: _rules[_voice],
                                controller: _voice)
                          else ...[
                            LauncherField(
                                label: '音色搜索',
                                autoSave: false,
                                controller: _search,
                                hint: '输入名称或 ID，留空查看所有预设'),
                            LauncherButton('查询标准音色',
                                onPressed:
                                    _busy ? null : () => _action('voices')),
                            _choices('标准音色 ID', _voices, _voice),
                          ],
                          LauncherField(
                              label: '语速倍率（0.5～2.0）',
                              rule: _rules[_speed],
                              controller: _speed,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                      decimal: true)),
                          LauncherField(
                              label: '试听文本',
                              autoSave: false,
                              controller: _preview),
                          const Small('试听会调用火山引擎并消耗合成额度，仅在本机播放。'),
                          LauncherButton('本地试听',
                              onPressed:
                                  _busy ? null : () => _action('preview')),
                        ] else if (!_local) ...[
                          _choices('模型', _models, _model),
                          const SizedBox(height: 10),
                          LauncherField(
                              label: '音色搜索',
                              autoSave: false,
                              controller: _search),
                          const SizedBox(height: 10),
                          _choices('音色', _voices, _voice),
                        ],
                        const SizedBox(height: 10),
                        if (provider != 'volcengine' && !_local)
                          LauncherField(
                              label: '语气指令',
                              rule: _rules[_instructions],
                              controller: _instructions,
                              maxLines: 3),
                      ])),
                ],
                if (section == null) const SizedBox(height: 12),
                if (section == null || section == 'devices') ...<Widget>[
                  LauncherCard(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                        const H2('声卡与测试'),
                        if (!_loading && _devices.isEmpty)
                          Small(_deviceError.isEmpty
                              ? (_linux
                                  ? '请检查 PulseAudio 或 PipeWire 并点「刷新声卡」。'
                                  : '未读到播放设备。请检查 VB-CABLE 驱动并点「刷新声卡」。')
                              : '读取播放设备失败：$_deviceError'),
                        const SizedBox(height: 8),
                        Small(_linux
                            ? '发送时临时切换默认录音源，结束后恢复。请先停止其他录音。试听只在本机播放。'
                            : '微信麦克风选 CABLE Output，播放端选 CABLE Input。录音时切换会话会中止。'),
                        const SizedBox(height: 10),
                        LauncherCombo(
                            value: _devices
                                    .where(
                                        (d) => d['id'] == _settings['Device'])
                                    .map((d) => '${d['name']}（${d['id']}）')
                                    .firstOrNull ??
                                '',
                            items: _devices
                                .map((d) => '${d['name']}（${d['id']}）')
                                .toList(),
                            onChanged: (label) => _change(() =>
                                _settings['Device'] = _devices.firstWhere((d) =>
                                    '${d['name']}（${d['id']}）' ==
                                    label)['id'])),
                        const SizedBox(height: 10),
                        Wrap(spacing: 8, runSpacing: 8, children: [
                          LauncherButton('刷新声卡', onPressed: _refresh),
                          if (!_linux)
                            LauncherButton('安装 VB-CABLE 官方驱动',
                                onPressed: _installDriver),
                          LauncherButton('保存语音配置',
                              kind: LauncherButtonKind.primary,
                              onPressed: _busy
                                  ? null
                                  : () => _form.currentState?.submit()),
                          if (_testId != null)
                            LauncherButton('取消本次测试',
                                onPressed: _cancelling ? null : _cancelTest)
                          else if (!_local)
                            LauncherButton('发送测试语音到文件传输助手',
                                onPressed: _busy || _settings['Enabled'] != true
                                    ? null
                                    : () => _action('test')),
                        ]),
                      ])),
                ],
              ],
            ])));
  }
}
