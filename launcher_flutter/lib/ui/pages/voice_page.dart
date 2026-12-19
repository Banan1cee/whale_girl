import 'package:material_ui/material_ui.dart';
import '../../app/launcher_controller.dart';
import '../../platform/voice_host.dart';
import '../../ui/widgets/launcher_widgets.dart';

class VoicePage extends StatefulWidget {
  const VoicePage({super.key, required this.controller});
  final LauncherAppController controller;
  @override
  State<VoicePage> createState() => _VoicePageState();
}

class _VoicePageState extends State<VoicePage> {
  late final host = VoiceHost(widget.controller.platform.rootDirectory);
  final _key = TextEditingController();
  final _model = TextEditingController();
  final _voice = TextEditingController();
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
  bool _loading = true, _busy = false;
  String _status = '正在读取语音配置…';
  String _deviceError = '';
  String get provider => '${_settings['Provider'] ?? 'breezeblue'}';
  Map<String, dynamic>? get providerInfo =>
      _providers.where((p) => p['Id'] == provider).firstOrNull;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final editor in [
      _key,
      _model,
      _voice,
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

  Future<void> _load() async {
    try {
      final result = await host.call('load');
      if (!mounted) return;
      setState(() {
        _settings = Map<String, dynamic>.from(result['settings'] as Map);
        _providers = _maps(result['providers']);
        _deviceError = '${result['deviceError'] ?? ''}';
        _devices = _maps(result['devices']);
        _model.text = '${_settings['Model'] ?? ''}';
        _voice.text = '${_settings['Voice'] ?? ''}';
        _instructions.text = '${_settings['Instructions'] ?? ''}';
        _hotkey.text = '${_settings['RecordingHotkey'] ?? 'Ctrl+Alt'}';
        _timeout.text = '${_settings['SynthTimeoutSec'] ?? 85}';
        _probability.text = '${_settings['Probability'] ?? 25}';
        _loading = false;
        _status = '配置已读取。停止输入 0.3 秒或离开输入框后自动保存。';
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _status = '$error';
        });
      }
    }
  }

  Map<String, dynamic> _snapshot() {
    final chance = double.tryParse(_probability.text);
    final timeout = double.tryParse(_timeout.text);
    if (chance == null || !chance.isFinite || chance < 0 || chance > 100) {
      throw const FormatException('概率须为 0～100');
    }
    if (timeout == null || !timeout.isFinite || timeout < 5 || timeout > 90) {
      throw const FormatException('合成超时须为 5～90 秒');
    }
    return {
      ..._settings,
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
    final snapshot = _snapshot();
    final key = _key.text;
    try {
      await host.call('save', {'settings': snapshot, 'key': key});
      if (mounted) {
        setState(() {
          if (_key.text == key) _key.clear();
          _status = '语音发送设置已保存。';
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = '保存失败：$error');
      rethrow;
    }
  }

  Future<void> _action(String action) async {
    if (_busy) return;
    if (action == 'test') {
      if (!await showAppDialog(context,
          title: '发送测试语音',
          body: '将保存配置并向文件传输助手发送真实语音。请确认微信与桥接已启动，录音时不要切换会话。',
          confirm: '发送测试')) {
        return;
      }
    }
    if (mounted) {
      setState(() {
        _busy = true;
        _status = '正在执行…';
      });
    }
    try {
      if (action == 'test') await _save();
      final result = await host.call(action, {
        'provider': provider,
        'key': _key.text,
        'model': _model.text,
        'search': _search.text
      });
      if (!mounted) return;
      setState(() {
        if (action == 'models') _models = _maps(result['choices']);
        if (action == 'voices') _voices = _maps(result['choices']);
        _status = '${result['message'] ?? '读取成功'}';
      });
    } catch (error) {
      if (mounted) setState(() => _status = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _changeProvider(String? label) {
    if (label == null) return;
    final next = _providers.firstWhere((p) => p['Name'] == label);
    final profiles =
        Map<String, dynamic>.from((_settings['Profiles'] as Map?) ?? {});
    profiles[provider] = {
      'Model': _model.text,
      'Voice': _voice.text,
      'Instructions': _instructions.text
    };
    final profile = profiles[next['Id']] ?? next['defaults'];
    setState(() {
      _settings['Profiles'] = profiles;
      _settings['Provider'] = next['Id'];
      _key.clear();
      _models = [];
      _voices = [];
      if (profile is Map) {
        _model.text = '${profile['Model'] ?? ''}';
        _voice.text = '${profile['Voice'] ?? ''}';
        _instructions.text = '${profile['Instructions'] ?? ''}';
      }
    });
  }

  Widget _choices(String label, List<Map<String, dynamic>> options,
          TextEditingController editor) =>
      FieldRow(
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
                  items:
                      options.map((e) => '${e['Name']}（${e['Id']}）').toList(),
                  onChanged: (value) {
                    final picked = options
                        .firstWhere((e) => '${e['Name']}（${e['Id']}）' == value);
                    setState(() => editor.text = '${picked['Id']}');
                  }),
            LauncherField(controller: editor, hint: '$label ID'),
          ]));

  @override
  Widget build(BuildContext context) => AutoSaveForm(
      save: _save,
      child: PageScroll(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        PageHeader(
            title: '语音发送',
            actions: [RefreshButton(onPressed: _busy ? null : _load)]),
        const SizedBox(height: 12),
        Small(_status),
        const SizedBox(height: 12),
        if (_loading) const LinearProgressIndicator(),
        if (!_loading && _settings.isNotEmpty) ...[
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
                    onChanged: (value) =>
                        setState(() => _settings['Enabled'] = value)),
                const Small('录音需要微信前台和虚拟声卡。失败转文字；已发送的消息不会撤回。'),
                const SizedBox(height: 10),
                LauncherField(label: '自动发送概率（%）', controller: _probability),
                Wrap(spacing: 16, children: [
                  LauncherCheckbox(
                      value: _settings['Groups'] == true,
                      label: '群聊',
                      onChanged: (v) =>
                          setState(() => _settings['Groups'] = v)),
                  LauncherCheckbox(
                      value: _settings['Private'] == true,
                      label: '私聊',
                      onChanged: (v) =>
                          setState(() => _settings['Private'] = v)),
                ]),
                LauncherField(label: '微信录音快捷键', controller: _hotkey),
                const SizedBox(height: 10),
                LauncherField(label: '合成超时（5～90 秒）', controller: _timeout),
              ])),
          const SizedBox(height: 12),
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
                        items: _providers.map((p) => '${p['Name']}').toList(),
                        onChanged: _changeProvider)),
                const SizedBox(height: 10),
                LauncherField(
                    label: '当前厂商 API Key（留空保留）',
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
                  LauncherButton('测试 API Key 连接',
                      onPressed: _busy ? null : () => _action('check-key')),
                  LauncherButton('刷新模型',
                      onPressed: _busy ? null : () => _action('models')),
                  LauncherButton('刷新音色',
                      onPressed: _busy ? null : () => _action('voices')),
                ]),
                const SizedBox(height: 10),
                _choices('模型', _models, _model),
                const SizedBox(height: 10),
                LauncherField(label: '音色搜索', controller: _search),
                const SizedBox(height: 10),
                _choices('音色', _voices, _voice),
                const SizedBox(height: 10),
                LauncherField(
                    label: '语气指令', controller: _instructions, maxLines: 3),
              ])),
          const SizedBox(height: 12),
          LauncherCard(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                const H2('声卡与测试'),
                if (!_loading && _devices.isEmpty)
                  Small(_deviceError.isEmpty
                      ? '未读到播放设备。请检查 VB-CABLE 驱动并点「刷新声卡」。'
                      : '读取播放设备失败：$_deviceError'),
                const SizedBox(height: 8),
                const Small('微信麦克风选 CABLE Output，播放端选 CABLE Input。录音时切换会话会中止。'),
                const SizedBox(height: 10),
                LauncherCombo(
                    value: _devices
                            .where((d) => d['id'] == _settings['Device'])
                            .map((d) => '${d['name']}（${d['id']}）')
                            .firstOrNull ??
                        '',
                    items: _devices
                        .map((d) => '${d['name']}（${d['id']}）')
                        .toList(),
                    onChanged: (label) => setState(() => _settings['Device'] =
                        _devices.firstWhere(
                            (d) => '${d['name']}（${d['id']}）' == label)['id'])),
                const SizedBox(height: 10),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  LauncherButton('刷新声卡', onPressed: _load),
                  LauncherButton('安装 VB-CABLE 官方驱动', onPressed: () async {
                    if (!await showAppDialog(context,
                        title: '安装虚拟声卡',
                        body: '将启动已校验的 VB-CABLE 官方安装程序；按提示安装并重启电脑。',
                        confirm: '打开安装程序')) {
                      return;
                    }
                    try {
                      final result = await widget.controller.handlePhoneAction(
                          'voice-install-driver', {'confirm': true});
                      if (result['ok'] != true) {
                        throw StateError('${result['error'] ?? '驱动安装程序未能启动'}');
                      }
                      if (mounted) setState(() => _status = '请完成驱动安装并重启，然后刷新声卡。');
                    } catch (error) {
                      if (mounted) setState(() => _status = '打开驱动安装程序失败：$error');
                    }
                  }),
                  LauncherButton('保存语音配置',
                      kind: LauncherButtonKind.primary,
                      onPressed: _busy
                          ? null
                          : () async {
                              try {
                                await _save();
                              } catch (_) {/* Error is shown in status. */}
                            }),
                  LauncherButton('发送测试语音到文件传输助手',
                      onPressed: _busy || _settings['Enabled'] != true
                          ? null
                          : () => _action('test')),
                ]),
              ])),
        ],
      ])));
}
