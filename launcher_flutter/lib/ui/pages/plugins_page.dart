import 'package:crypto/crypto.dart';
import 'dart:convert';
import 'dart:io';
import 'package:url_launcher/url_launcher.dart';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app/launcher_controller.dart';
import '../../app/launcher_theme.dart';
import '../../data/plugins/plugin_market_service.dart';
import '../../ui/tokens/launcher_tokens.dart';
import '../../ui/widgets/launcher_widgets.dart';
import '../../ui/widgets/plugin_settings_form.dart';
import '../../ui/widgets/plugin_readme_view.dart';
import '../../ui/widgets/plugin_market_layout.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import '../../data/plugins/plugin_settings_validation.dart';

class PluginsPage extends StatefulWidget {
  const PluginsPage({super.key, required this.controller});

  final LauncherAppController controller;

  @override
  State<PluginsPage> createState() => _PluginsPageState();
}

class _PluginsPageState extends State<PluginsPage> {
  final TextEditingController _search = TextEditingController();
  List<PluginCatalogEntry> _catalog = const <PluginCatalogEntry>[];
  List<InstalledPlugin> _installed = const <InstalledPlugin>[];
  List<PersonaCatalogEntry> _personas = [];
  Map<String, MarketFavorite> _favorites = {};
  Map<int, int> _comments = {};
  final Set<String> _savingFavorites = {};
  PluginCatalogEntry? _detailEntry;
  int _tab = 0;
  int _level = -1;
  InstalledPlugin? _settingsItem;
  Map<String, dynamic> _settingsValue = {};
  final _listScroll = ScrollController();
  final _detailScroll = ScrollController();
  final _settingsKey = GlobalKey<_PluginSettingsDialogState>();
  PersonaCatalogEntry? _detailPersona;
  String? _documentTitle;
  String _documentText = '';
  bool _refreshing = false;
  String? _busyId;
  bool _loading = true;
  bool _disclaimerAccepted = false;
  bool _disclaimerReadComplete = false;
  bool _pluginsEnabled = false;
  bool _accepting = false;
  String _status = '正在读取市场目录…';

  LauncherAppController get c => widget.controller;
  PluginMarketService get market => c.pluginMarket;

  @override
  void initState() {
    super.initState();
    _detailScroll.addListener(_updateDisclaimerReadState);
    _refresh();
  }

  @override
  void dispose() {
    _search.dispose();
    _listScroll.dispose();
    _detailScroll.removeListener(_updateDisclaimerReadState);
    _detailScroll.dispose();
    super.dispose();
  }

  Future<void> _refresh({bool forceCatalog = false}) async {
    if (_refreshing) return;
    _refreshing = true;
    setState(() {
      _loading = true;
      _status = '正在刷新市场与已安装插件…';
    });
    final errors = <String>[];
    Future<void> load<T>(
        String label, Future<T> task, void Function(T) apply) async {
      try {
        final value = await task;
        if (mounted) setState(() => apply(value));
      } catch (error) {
        errors.add('$label：$error');
      }
    }

    try {
      await Future.wait([
        load('市场目录', market.catalog(force: forceCatalog), (value) {
          _catalog = value;
          _loadActivity();
        }),
        load('人设目录', market.personaCatalog(force: forceCatalog), (value) {
          _personas = [
            ...value,
            ..._personas
                .where((local) => !value.any((entry) => entry.id == local.id))
          ];
        }),
        load('本地插件', market.listInstalled(), (value) => _installed = value),
        load('本地人设', market.installedPersonas(), (value) {
          _personas = [
            ..._personas,
            ...value.where(
                (local) => !_personas.any((entry) => entry.id == local.id))
          ];
        }),
        load('免责声明', _loadDisclaimerAcknowledgement(),
            (value) => _disclaimerAccepted = value),
        load('总开关', c.api.get('/api/features'), (value) {
          if (!value.ok) throw StateError(value.error ?? '无法读取总开关');
          final features = value.data['features'];
          _pluginsEnabled = features is List &&
              features.any((f) =>
                  f is Map && f['key'] == 'plugins' && f['value'] == true);
        }),
      ]);
      if (mounted) {
        setState(() => _status =
            errors.isEmpty ? '' : '${errors.join('；')}。已有内容仍可使用，点刷新重试。');
      }
    } finally {
      _refreshing = false;
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadActivity() async {
    await Future.wait([
      market.favorites(_catalog.map((entry) => entry.id)).then((states) {
        if (mounted) setState(() => _favorites = states);
      }).catchError((Object _) {}),
      market.feedback().then((states) {
        if (mounted) setState(() => _comments = states);
      }).catchError((Object _) {}),
    ]);
  }

  Future<void> _favorite(PluginCatalogEntry entry) async {
    if (!_savingFavorites.add(entry.id)) return;
    setState(() {});
    try {
      final state = await market.setFavorite(
          entry.id, !(_favorites[entry.id]?.favorited ?? false));
      if (mounted) setState(() => _favorites[entry.id] = state);
    } catch (error) {
      if (mounted) setState(() => _status = '收藏失败：$error');
    } finally {
      _savingFavorites.remove(entry.id);
      if (mounted) setState(() {});
    }
  }

  Future<void> _comment(PluginCatalogEntry entry) async {
    try {
      if (!await launchUrl(
          Uri.parse(
              'https://github.com/Muzi0336/WG-plugins/issues/${entry.discussionIssue}'),
          mode: LaunchMode.externalApplication)) {
        throw StateError('无法打开浏览器');
      }
    } catch (error) {
      if (mounted) setState(() => _status = '评论打开失败：$error');
    }
  }

  static String _count(int? value) {
    if (value == null) return '—';
    if (value < 10000) return '$value';
    return '${(value / 10000).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')}万';
  }

  Widget _activity(PluginCatalogEntry entry) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        if (entry.discussionIssue > 0) ...[
          MarketAction('评论 ${_count(_comments[entry.discussionIssue])}',
              onPressed: () => _comment(entry)),
          const SizedBox(width: 6),
        ],
        MarketAction(
            '${_favorites[entry.id]?.favorited == true ? '♥ 已收藏' : '♡ 收藏'} ${_count(_favorites[entry.id]?.count)}',
            onPressed: _savingFavorites.contains(entry.id)
                ? null
                : () => _favorite(entry)),
      ]);

  Future<String> _disclaimerHash() async {
    final file = File(p.join(c.platform.rootDirectory, 'docs', '插件免责声明.md'));
    final text = (await file.readAsString())
        .replaceFirst(RegExp(r'^﻿'), '')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
    return sha256.convert(utf8.encode(text)).toString();
  }

  Future<bool> _loadDisclaimerAcknowledgement() async {
    try {
      final expected = await _disclaimerHash();
      final response = await c.api.config();
      final config = response['config'];
      final plugins = config is Map ? config['plugins'] : null;
      final ack = plugins is Map ? plugins['disclaimer'] : null;
      return ack is Map &&
          ack['acknowledged'] == true &&
          '${ack['documentHash']}'.toLowerCase() == expected;
    } catch (_) {
      return false;
    }
  }

  Future<void> _acceptDisclaimer() async {
    if (_accepting) return;
    setState(() => _accepting = true);
    try {
      final hash = await _disclaimerHash();
      await c.api.patchConfig({
        'plugins.disclaimer.acknowledged': true,
        'plugins.disclaimer.documentHash': hash
      });
      if (!await _loadDisclaimerAcknowledgement()) {
        throw StateError('保存后确认状态不一致，请重试');
      }
      if (mounted) {
        setState(() {
          _disclaimerAccepted = true;
          _documentTitle = null;
        });
      }
    } catch (error) {
      if (mounted) {
        await showAppDialog(context,
            title: '免责声明确认失败', body: '$error', confirm: '知道了');
      }
    } finally {
      if (mounted) setState(() => _accepting = false);
    }
  }

  Future<void> _togglePlugins() async {
    final target = !_pluginsEnabled;
    try {
      final result = await c.api
          .post('/api/features', {'key': 'plugins', 'value': target});
      if (!result.ok) throw StateError(result.error ?? '保存失败');
      if (!target) await c.clearThemePackage();
      if (mounted) {
        setState(() {
          _pluginsEnabled = target;
          _status = target ? '总开关已开，仍需逐个确认权限。' : '已关闭插件、人设与主题总开关。';
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = '插件总开关保存失败：$error');
    }
  }

  List<PluginCatalogEntry> get _visibleCatalog {
    final query = _search.text.trim().toLowerCase();
    final result = _catalog.where((entry) {
      if (_level == -2 && !entry.manifest.isTheme) {
        return false;
      }
      if (_level >= 1 && (entry.manifest.isTheme || entry.level != _level)) {
        return false;
      }
      if (query.isEmpty) return true;
      return <String>[
        entry.manifest.name,
        entry.manifest.id,
        entry.manifest.author,
        entry.manifest.description,
      ].join(' ').toLowerCase().contains(query);
    }).toList(growable: false);
    if (_level == -1) {
      return [
        ...result.where((entry) => entry.isOfficial),
        ...result.where((entry) => !entry.isOfficial),
      ];
    }
    return result;
  }

  List<InstalledPlugin> get _visibleInstalled {
    final query = _search.text.trim().toLowerCase();
    final result = _installed.where((item) {
      if (_level == -2 && !item.manifest.isTheme) {
        return false;
      }
      if (_level >= 1 &&
          (item.manifest.isTheme || item.manifest.level != _level)) {
        return false;
      }
      if (query.isEmpty) return true;
      return <String>[
        item.manifest.name,
        item.manifest.id,
        item.manifest.author,
        item.manifest.description,
      ].join(' ').toLowerCase().contains(query);
    }).toList(growable: false);
    result.sort((a, b) => a.manifest.name.compareTo(b.manifest.name));
    return result;
  }

  InstalledPlugin? _installedFor(String id) {
    for (final item in _installed) {
      if (item.id == id) return item;
    }
    return null;
  }

  bool _effectiveEnabled(InstalledPlugin item) =>
      item.manifest.isTheme ? c.activeThemePluginId == item.id : item.enabled;

  static const _documents = <String>[
    '插件下载指南',
    '插件免责声明',
    '插件作者入门',
    '插件市场规范',
    '插件安全检测',
  ];

  Future<void> _showDocument(String name) async {
    try {
      final text =
          await File(p.join(c.platform.rootDirectory, 'docs', '$name.md'))
              .readAsString();
      if (mounted) {
        setState(() {
          _documentTitle = name;
          _documentText = text;
          if (name == '插件免责声明') _disclaimerReadComplete = false;
        });
        if (_detailScroll.hasClients) _detailScroll.jumpTo(0);
        if (name == '插件免责声明') {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _updateDisclaimerReadState();
          });
        }
      }
    } catch (error) {
      if (mounted) setState(() => _status = '文档读取失败：$error');
    }
  }

  void _updateDisclaimerReadState() {
    if (!mounted ||
        _documentTitle != '插件免责声明' ||
        _disclaimerReadComplete ||
        !_detailScroll.hasClients) {
      return;
    }
    final position = _detailScroll.position;
    if (position.maxScrollExtent <= 0 ||
        position.pixels >= position.maxScrollExtent - 2) {
      setState(() => _disclaimerReadComplete = true);
    }
  }

  Future<void> _pickLocalPackage() async {
    if (!_pluginsEnabled) {
      if (mounted) setState(() => _status = '请先启用插件、人设与主题总开关。');
      return;
    }
    if (!_disclaimerAccepted) {
      await _showDisclaimerGate();
      if (!_disclaimerAccepted) return;
    }
    const typeGroup = XTypeGroup(
      label: '鲸鲸插件安装包',
      extensions: <String>['zip'],
    );
    final file = await openFile(
      acceptedTypeGroups: const <XTypeGroup>[typeGroup],
    );
    if (!mounted || file == null) return;
    setState(() {
      _busyId = 'local';
      _status = '正在校验本地插件包…';
    });
    try {
      final bytes = await file.readAsBytes();
      final persona = market.localPersona(bytes);
      if (persona != null) {
        if (!mounted ||
            !await showAppDialog(context,
                title: '安装本地人设',
                body:
                    '${persona.name} · ${persona.author} · v${persona.version}',
                confirm: '安装')) {
          return;
        }
        await market.installPersonaBytes(persona, bytes);
        await _refresh();
        return;
      }
      if (!mounted) return;
      final bundle = market.validatePackageFile(file.path);
      final existing = _installedFor(bundle.manifest.id);
      final confirmed = await showAppDialog(
        context,
        title: existing == null ? '安装本地插件' : '更新本地插件',
        body: '${bundle.manifest.name} · v${bundle.manifest.version}\n'
            '${bundle.manifest.id} · ${bundle.manifest.levelLabel}\n\n'
            '${bundle.manifest.description.isEmpty ? '作者未提供简介。' : bundle.manifest.description}\n\n'
            '安装不会自动授予运行权限。',
        confirm: existing == null ? '安装' : '更新',
        cancel: '取消',
      );
      if (!confirmed) return;
      await market.install(bundle, replaceExisting: existing != null);
      await _refresh();
      if (!mounted) return;
      setState(() => _status = '已安装 ${bundle.manifest.name}。');
    } catch (error) {
      if (!mounted) return;
      setState(() => _status = '本地安装失败：$error');
      await showAppDialog(
        context,
        title: '本地安装失败',
        body: '$error',
        confirm: '知道了',
        cancel: '关闭',
        danger: true,
      );
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _showDisclaimerGate() async {
    final accepted = await showAppDialog(
      context,
      title: '插件免责声明',
      body: '插件由第三方作者提供，拥有其清单声明的能力。'
          '4 级插件以当前用户权限运行，不是沙箱；声明的 calls 只约束宿主 SDK，'
          '不限制代码本身。请只安装你信任的插件。\n\n'
          '继续使用表示你已阅读并理解上述风险。',
      confirm: '我已了解',
      cancel: '取消',
      danger: true,
    );
    if (accepted) await _acceptDisclaimer();
  }

  Future<void> _installCatalogEntry(PluginCatalogEntry entry) async {
    if (!_pluginsEnabled) {
      if (mounted) setState(() => _status = '请先启用插件、人设与主题总开关。');
      return;
    }
    if (!_disclaimerAccepted) {
      await _showDisclaimerGate();
      if (!_disclaimerAccepted) return;
    }
    if (!_compatible(entry.manifest)) {
      setState(() => _status = '此版本与你的鲸鲸不兼容');
      return;
    }
    final existing = _installedFor(entry.id);
    if (existing != null &&
        existing.manifest.author.trim().toLowerCase() !=
            entry.author.trim().toLowerCase()) {
      setState(() => _status = '作者不一致，请先卸载');
      return;
    }
    if (existing != null &&
        _compareVersions(entry.version, existing.manifest.version) <= 0) {
      if (!mounted) return;
      setState(() => _status = '${entry.name} 已安装，无需更新。');
      return;
    }
    if (!mounted) return;
    final confirmed = await showAppDialog(
      context,
      title: existing == null ? '安装插件' : '更新插件',
      body: '${entry.name} · v${entry.version}\n'
          '${entry.id} · ${entry.manifest.levelLabel} · ${entry.author}\n\n'
          '${entry.manifest.description.isEmpty ? '作者未提供简介。' : entry.manifest.description}\n\n'
          '下载后会校验大小、SHA-256 和插件清单。安装完成不会自动授予运行权限。',
      confirm: existing == null ? '下载并安装' : '下载并更新',
      cancel: '取消',
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _busyId = entry.id;
      _status = '正在下载并校验 ${entry.name}…';
    });
    try {
      final bundle = await market.downloadPackage(entry);
      if (!mounted) return;
      await market.install(bundle, replaceExisting: existing != null);
      await _refresh();
      if (!mounted) return;
      setState(() => _status = '已安装 ${entry.name}，当前未启用。');
      final enable = await showAppDialog(
        context,
        title: '安装完成',
        body: '${entry.name} 已通过校验并安装。\n\n现在启用它吗？'
            '${entry.manifest.level == 4 ? '\n\n这是 4 级 Node 插件，会以当前用户权限运行。' : ''}',
        confirm: '启用',
        cancel: '稍后',
        danger: entry.manifest.level == 4,
      );
      if (enable) {
        final installed = _installedFor(entry.id);
        if (installed != null) await _enablePlugin(installed);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _status = '安装失败：$error');
      await showAppDialog(
        context,
        title: '安装失败',
        body: '$error',
        confirm: '知道了',
        cancel: '关闭',
        danger: true,
      );
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  int _compareVersions(String left, String right) {
    final leftParts = left.split(RegExp(r'[.+-]'));
    final rightParts = right.split(RegExp(r'[.+-]'));
    for (var index = 0; index < 3; index++) {
      final a =
          index < leftParts.length ? int.tryParse(leftParts[index]) ?? 0 : 0;
      final b =
          index < rightParts.length ? int.tryParse(rightParts[index]) ?? 0 : 0;
      if (a != b) return a.compareTo(b);
    }
    return 0;
  }

  Future<void> _enablePlugin(InstalledPlugin item) async {
    if (!_pluginsEnabled) {
      if (mounted) setState(() => _status = '请先启用插件、人设与主题总开关。');
      return;
    }
    final manifest = item.manifest;
    if (manifest.isTheme) {
      if (manifest.isExecutableTheme) {
        final approved = await showAppDialog(
          context,
          title: '应用可执行主题',
          body: '这个 1 级主题会在启动器页面中运行包内 Dart/Flutter Widget、'
              'HTML 与脚本，并加载包内背景图片。\n\n'
              '运行环境不会自动获得宿主文件、网络或方法通道权限；'
              '但主题内容仍由插件作者提供，请只应用你信任的包。',
          confirm: '允许并应用',
          cancel: '取消',
          danger: true,
        );
        if (!approved || !mounted) return;
      }
      await market.enable(item.id);
      await c.applyThemePackage(
        item.id,
        item.bundle.entryBytes,
        installDirectory: item.installDirectory,
      );
      await _refresh();
      if (mounted) setState(() => _status = '已选中主题 ${manifest.name}。');
      return;
    }
    final warnings = <String>[
      if (manifest.provides.isNotEmpty)
        '扩展点：${manifest.provides.keys.join('、')}',
      if (manifest.calls.isNotEmpty) '宿主调用：${manifest.calls.join('、')}',
      if (manifest.dataAccess.isNotEmpty)
        '数据访问：${manifest.dataAccess.join('、')}',
      if (manifest.requiresFullAccess) '此插件是 4 级 Node，以当前用户权限执行，不是沙箱。',
      if (manifest.requiresChatAccess) '此插件会读取当前聊天内容，可能在发送前改写回复。',
    ].join('\n');
    final confirmed = await showAppDialog(
      context,
      title: '${item.enabled ? '更新权限并启用' : '启用'} ${manifest.name}',
      body: '$warnings\n\n停用权限不能撤销插件已经产生的副作用。',
      confirm: manifest.requiresFullAccess ? '确认完整权限并启用' : '确认并启用',
      cancel: '取消',
      danger: manifest.requiresFullAccess || manifest.requiresChatAccess,
    );
    if (!confirmed || !mounted) return;
    setState(() => _busyId = item.id);
    try {
      await market.enable(
        item.id,
        PluginInstallPermissions(
          fullAccessApproved: manifest.requiresFullAccess,
          chatAccessApproved: manifest.requiresChatAccess,
        ),
      );
      await _refresh();
      if (mounted) setState(() => _status = '已启用 ${manifest.name}。');
    } catch (error) {
      if (!mounted) return;
      setState(() => _status = '启用失败：$error');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _disablePlugin(InstalledPlugin item) async {
    setState(() => _busyId = item.id);
    try {
      await market.disable(item.id);
      if (item.manifest.isTheme && c.activeThemePluginId == item.id) {
        await c.clearThemePackage();
      }
      await _refresh();
      if (mounted) setState(() => _status = '已停用 ${item.manifest.name}。');
    } catch (error) {
      if (mounted) setState(() => _status = '停用失败：$error');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _uninstallPlugin(InstalledPlugin item) async {
    final confirmed = await showAppDialog(
      context,
      title: '卸载插件',
      body: '卸载 ${item.manifest.name}？\n\n'
          '插件包、清单、入口、设置与授权会被移除；插件自己的 data 目录会保留。',
      confirm: '卸载',
      cancel: '取消',
      danger: true,
    );
    if (!confirmed) return;
    setState(() => _busyId = item.id);
    try {
      if (item.manifest.isTheme && c.activeThemePluginId == item.id) {
        await c.clearThemePackage();
      }
      await market.uninstall(item.id);
      await _refresh();
      if (mounted) {
        setState(() {
          _status = '已卸载 ${item.manifest.name}。';
          _detailEntry = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = '卸载失败：$error');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _openSettings(InstalledPlugin item) async {
    try {
      final current = await market.readSettings(item.id);
      if (mounted) {
        setState(() {
          _settingsItem = item;
          _settingsValue = current;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = '设置读取失败：$error');
    }
  }

  Future<void> _openDetail(PluginCatalogEntry entry,
      {InstalledPlugin? installed}) async {
    if (_detailScroll.hasClients) _detailScroll.jumpTo(0);
    setState(() => _detailEntry = entry);
  }

  Widget _secondary(Widget content, {VoidCallback? onBack}) => Padding(
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Align(
            alignment: Alignment.centerLeft,
            child: LauncherButton('← 返回插件市场',
                onPressed: onBack ??
                    () => setState(() {
                          _detailEntry = null;
                          _detailPersona = null;
                          _documentTitle = null;
                        }))),
        const SizedBox(height: 10),
        Expanded(
            child: Scrollbar(
                controller: _detailScroll,
                child: SingleChildScrollView(
                    controller: _detailScroll,
                    padding: const EdgeInsets.fromLTRB(12, 12, 22, 12),
                    child: content))),
      ]));

  Widget _detailTitle(String title, {bool official = false}) => Row(children: [
        Expanded(child: H1(title, maxLines: 1)),
        if (official) const OfficialPluginBadge(),
      ]);

  Widget _metadata(
          {required String version,
          required String author,
          required String updated,
          required String description,
          String? current,
          bool newer = false}) =>
      Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 12),
          child: LauncherCard(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 92),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Small(
                            '版本：v$version（当前版本：${current == null ? '未安装' : 'v$current'}）${newer ? ' · 可更新' : ''}'),
                        Small('作者：$author'),
                        Small('上次更新：${updated.isEmpty ? '暂未提供' : updated}'),
                        const SizedBox(height: 10),
                        Small(description),
                      ]))));

  Widget _detailPage(PluginCatalogEntry entry) {
    final installed = _installedFor(entry.id);
    final compatible = _compatible(entry.manifest);
    final enabled = installed != null && _effectiveEnabled(installed);
    return _secondary(
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _detailTitle(entry.name,
          official: installed == null
              ? entry.isOfficial
              : market.isOfficialPackage(installed)),
      _metadata(
          version: entry.version,
          author: entry.author,
          updated: entry.updatedAt,
          description: entry.manifest.description,
          current: installed?.manifest.version,
          newer: installed != null &&
              _compareVersions(entry.version, installed.manifest.version) > 0),
      Wrap(spacing: 8, runSpacing: 8, children: [
        _marketPrimary(entry),
        LauncherButton('设置',
            onPressed: installed == null ||
                    !compatible ||
                    entry.manifest.isTheme ||
                    _busyId != null
                ? null
                : () => _openSettings(installed)),
        LauncherButton(enabled ? '停用' : '启用',
            onPressed: installed == null ||
                    !compatible ||
                    _busyId != null ||
                    (!enabled && !_pluginsEnabled)
                ? null
                : () => enabled
                    ? _disablePlugin(installed)
                    : _enablePlugin(installed)),
        LauncherButton('卸载',
            onPressed: installed == null || _busyId != null
                ? null
                : () => _uninstallPlugin(installed)),
      ]),
      const SizedBox(height: 12),
      const H2('README'),
      const SizedBox(height: 2),
      if (entry.readme == null)
        const Small('暂无图文介绍')
      else
        PluginReadmeView(
            key: ValueKey('${entry.id}-${entry.version}'),
            entry: entry,
            market: market),
      if (_status.contains('失败'))
        Padding(padding: const EdgeInsets.only(top: 12), child: Small(_status)),
    ]));
  }

  Widget _personaDetail(PersonaCatalogEntry entry) => _secondary(
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _detailTitle(entry.name),
        _metadata(
            version: entry.version,
            author: entry.author,
            updated: '',
            description: entry.description,
            current: market.personaInstalled(entry.id) ? entry.version : null),
        Wrap(spacing: 8, children: [
          LauncherButton(market.personaInstalled(entry.id) ? '卸载' : '安装',
              onPressed: _busyId != null ? null : () => _managePersona(entry))
        ]),
        const SizedBox(height: 12),
        const Small('人设预设 · 纯数据，不执行代码。安装后可在人设页应用。'),
      ]));

  Future<void> _openInstalledDetail(InstalledPlugin item) async {
    final entry = _catalog.where((entry) => entry.id == item.id).firstOrNull;
    await _openDetail(
        entry ??
            PluginCatalogEntry(
                manifest: item.manifest,
                manifestSha256: item.bundle.manifestSha256,
                packagePath: '',
                downloadUrl: '',
                packageSha256: item.bundle.packageSha256,
                packageBytes: item.bundle.archiveBytes.length,
                updatedAt: '',
                readme: null,
                discussionIssue: 0),
        installed: item);
  }

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    final secondary = _settingsItem != null ||
        _detailEntry != null ||
        _detailPersona != null ||
        _documentTitle != null;
    return Stack(fit: StackFit.expand, children: [
      Offstage(
          offstage: secondary,
          child: Padding(
              padding: const EdgeInsets.fromLTRB(28, 24, 28, 20),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    PageHeader(title: '插件市场', actions: [
                      RefreshButton(
                          onPressed: _loading
                              ? null
                              : () => _refresh(forceCatalog: true)),
                      LauncherButton('从本地安装…',
                          onPressed:
                              _busyId == null ? _pickLocalPackage : null),
                      PopupMenuButton<String>(
                          tooltip: '文档（必看）',
                          onSelected: _showDocument,
                          itemBuilder: (_) => [
                                for (final name in _documents)
                                  PopupMenuItem(value: name, child: Text(name))
                              ],
                          child: const Padding(
                              padding: EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 8),
                              child: Text('文档（必看） ▾'))),
                    ]),
                    const SizedBox(height: 6),
                    LayoutBuilder(builder: (context, box) {
                      final tabs = Wrap(spacing: 8, runSpacing: 8, children: [
                        LauncherButton('发现',
                            kind: _tab == 0
                                ? LauncherButtonKind.primary
                                : LauncherButtonKind.ghost,
                            minWidth: 80,
                            onPressed: () => setState(() => _tab = 0)),
                        LauncherButton('已安装',
                            kind: _tab == 1
                                ? LauncherButtonKind.primary
                                : LauncherButtonKind.ghost,
                            minWidth: 80,
                            onPressed: () => setState(() => _tab = 1)),
                        LauncherButton(
                            _pluginsEnabled ? '关闭插件、人设与主题' : '启用插件、人设与主题',
                            onPressed: _busyId == null ? _togglePlugins : null),
                      ]);
                      if (box.maxWidth < 740) {
                        return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              tabs,
                              const SizedBox(height: 8),
                              _searchField(colors)
                            ]);
                      }
                      return Row(children: [
                        Expanded(child: tabs),
                        const SizedBox(width: 10),
                        SizedBox(width: 228, child: _searchField(colors))
                      ]);
                    }),
                    const SizedBox(height: 8),
                    Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          const Padding(
                              padding: EdgeInsets.only(right: 4),
                              child: Label('分类')),
                          for (final level in const <int>[-1, -2, 1, 2, 3, 4])
                            LauncherButton(
                                level == -1
                                    ? '全部'
                                    : level == -2
                                        ? '主题'
                                        : 'LV.$level',
                                kind: _level == level
                                    ? LauncherButtonKind.primary
                                    : LauncherButtonKind.ghost,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 6),
                                onPressed: () =>
                                    setState(() => _level = level)),
                        ]),
                    if (_status.isNotEmpty || _loading || _busyId != null)
                      Padding(
                          padding: const EdgeInsets.only(top: 6, bottom: 8),
                          child: Row(children: [
                            Expanded(child: Small(_status)),
                            if (_loading || _busyId != null)
                              const SizedBox(
                                  width: 12,
                                  height: 12,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 1.5))
                          ])),
                    Expanded(
                        child: Scrollbar(
                            controller: _listScroll,
                            child: SingleChildScrollView(
                                controller: _listScroll,
                                child: _tab == 0
                                    ? _catalogGrid()
                                    : _installedGrid(colors)))),
                  ]))),
      if (_settingsItem != null)
        Positioned.fill(
            child: _secondary(
                _PluginSettingsDialog(
                    key: _settingsKey,
                    item: _settingsItem!,
                    current: _settingsValue,
                    save: (settings) =>
                        market.saveSettings(_settingsItem!.id, settings),
                    onClose: () => setState(() => _settingsItem = null),
                    onSaved: () => setState(() {
                          _status = '设置已保存';
                          _settingsItem = null;
                        })), onBack: () {
          if (_settingsKey.currentState?._busy != true) {
            setState(() => _settingsItem = null);
          }
        })),
      if (_settingsItem == null && _documentTitle != null)
        Positioned.fill(
            child: _secondary(Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
              H1(_documentTitle!),
              const SizedBox(height: 12),
              MarkdownBody(
                  data: _documentText,
                  selectable: true,
                  imageBuilder: (uri, title, alt) => Small(alt ?? '图片'),
                  onTapLink: (text, href, title) async {
                    try {
                      await openPluginReadmeLink(href);
                    } catch (_) {
                      if (mounted) setState(() => _status = '链接打开失败');
                    }
                  }),
              if (_documentTitle == '插件免责声明' && !_disclaimerAccepted) ...[
                const SizedBox(height: 18),
                Small(
                    _disclaimerReadComplete ? '已阅读到底部，可以确认。' : '请向下滚动到免责声明底部。'),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: LauncherButton(
                    '我已阅读并理解',
                    kind: LauncherButtonKind.primary,
                    onPressed: _disclaimerReadComplete && !_accepting
                        ? _acceptDisclaimer
                        : null,
                  ),
                ),
              ],
            ]))),
      if (_settingsItem == null &&
          _documentTitle == null &&
          _detailEntry != null)
        Positioned.fill(child: _detailPage(_detailEntry!)),
      if (_settingsItem == null &&
          _documentTitle == null &&
          _detailEntry == null &&
          _detailPersona != null)
        Positioned.fill(child: _personaDetail(_detailPersona!)),
      if (!_disclaimerAccepted && _documentTitle == null) ...[
        const Positioned.fill(
            child: ModalBarrier(dismissible: false, color: Color(0x99000000))),
        Positioned.fill(
            child: Center(
                child: SingleChildScrollView(
                    child: Padding(
          padding: const EdgeInsets.all(16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: LauncherCard(
                color: (LauncherTheme.of(context).tokens.dialogSurface ??
                        LauncherTheme.of(context).colors.popupBg)
                    .withValues(alpha: 1),
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const H2('插件免责声明'),
                      const SizedBox(height: 12),
                      const Small(
                          '插件由第三方作者提供。检测通过不代表代码无害。插件可能读取聊天、访问文件或执行系统命令。4 级 Node 插件以当前用户权限运行，不是沙箱。请只安装你信任的插件。'),
                      const SizedBox(height: 12),
                      LauncherButton('阅读完整免责声明',
                          onPressed: () => _showDocument('插件免责声明')),
                    ])),
          ),
        )))),
      ],
    ]);
  }

  Widget _searchField(LauncherColors colors) {
    return LauncherInputHeight(
        child: TextField(
      controller: _search,
      style: TextStyle(color: colors.text, fontSize: LauncherTokens.field),
      decoration: InputDecoration(
        hintText: '搜索名称、作者或简介',
        prefixIcon: Icon(Icons.search, size: 18, color: colors.muted),
        suffixIcon: _search.text.isEmpty
            ? null
            : IconButton(
                tooltip: '清除搜索',
                onPressed: () {
                  _search.clear();
                  setState(() {});
                },
                icon: Icon(Icons.close, size: 16, color: colors.muted),
              ),
      ),
      onChanged: (_) => setState(() {}),
    ));
  }

  Future<void> _managePersona(PersonaCatalogEntry entry) async {
    if (!_disclaimerAccepted) return;
    setState(() => _busyId = entry.id);
    try {
      if (market.personaInstalled(entry.id)) {
        if (!await showAppDialog(context,
            title: '卸载人设', body: '确定卸载 ${entry.name}？', danger: true)) {
          return;
        }
        await market.uninstallPersona(entry.id);
      } else {
        if (!_pluginsEnabled) throw StateError('请先启用插件总开关');
        await market.installPersona(entry);
      }
      if (mounted) setState(() => _status = '人设包已更新；在人设页选择预设后应用');
    } catch (error) {
      if (mounted) setState(() => _status = '$error');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Widget _catalogGrid() {
    final entries = _visibleCatalog;
    final personas = _visiblePersonas(false);
    if (entries.isEmpty && personas.isEmpty) {
      return _emptyState(
          icon: Icons.storefront_outlined,
          title: _loading ? '正在读取市场目录…' : '没有符合条件的插件',
          body: _loading ? '正在加载目录。' : '调整搜索内容或分类后再试。');
    }
    return PluginMarketGrid(children: [
      for (final entry in entries)
        PluginMarketCard(
            key: ValueKey('market-${entry.id}'),
            name: entry.name,
            author: entry.author,
            version: entry.version,
            description: entry.manifest.description,
            official: entry.isOfficial,
            badge: _LevelBadge(manifest: entry.manifest),
            activity: _activity(entry),
            onOpen: () => _openDetail(entry),
            primary: _marketPrimary(entry)),
      for (final entry in personas) _personaCard(entry),
    ]);
  }

  bool _compatible(PluginManifest manifest) =>
      _compareVersions(c.version, manifest.minAppVersion) >= 0;
  Widget _marketPrimary(PluginCatalogEntry entry) {
    final installed = _installedFor(entry.id);
    if (_busyId == entry.id) {
      return const SizedBox(
          width: 13,
          height: 13,
          child: CircularProgressIndicator(strokeWidth: 1.5));
    }
    if (!_compatible(entry.manifest)) return const Small('此版本与你的鲸鲸不兼容');
    if (installed != null &&
        installed.manifest.author.trim().toLowerCase() !=
            entry.author.trim().toLowerCase()) {
      return const Small('作者不一致，请先卸载');
    }
    if (installed != null &&
        _compareVersions(entry.version, installed.manifest.version) <= 0) {
      return const Small('已安装');
    }
    return MarketAction(installed == null ? '安装' : '更新',
        primary: true,
        onPressed: !_pluginsEnabled || _busyId != null
            ? null
            : () => _installCatalogEntry(entry));
  }

  List<PersonaCatalogEntry> _visiblePersonas(bool installedOnly) {
    if (_level > 0) return [];
    final query = _search.text.trim().toLowerCase();
    return _personas
        .where((entry) =>
            (!installedOnly || market.personaInstalled(entry.id)) &&
            '${entry.name} ${entry.author} ${entry.description}'
                .toLowerCase()
                .contains(query))
        .toList();
  }

  Widget _personaCard(PersonaCatalogEntry entry) => PluginMarketCard(
      name: entry.name,
      author: entry.author,
      version: entry.version,
      description: entry.description,
      badge: const Tooltip(message: '人设预设 · 纯数据，不执行代码', child: Small('纯数据')),
      onOpen: () => setState(() => _detailPersona = entry),
      primary: _tab == 1 || market.personaInstalled(entry.id)
          ? const Small('已安装')
          : MarketAction('安装',
              primary: true,
              onPressed: !_pluginsEnabled || _busyId != null
                  ? null
                  : () => _managePersona(entry)));
  Widget? _installedActivity(String id) {
    final entry = _catalog.where((entry) => entry.id == id).firstOrNull;
    return entry == null ? null : _activity(entry);
  }

  Widget _installedGrid(LauncherColors colors) {
    final entries = _visibleInstalled;
    final personas = _visiblePersonas(true);
    if (entries.isEmpty && personas.isEmpty) {
      return _emptyState(
          icon: Icons.extension_off_outlined,
          title: '还没有安装插件',
          body: '从市场安装后会在这里显示。');
    }
    return PluginMarketGrid(children: [
      for (final item in entries)
        PluginMarketCard(
            key: ValueKey('installed-${item.id}'),
            name: item.manifest.name,
            author: item.manifest.author,
            version: item.manifest.version,
            description: item.manifest.description,
            badge: _LevelBadge(manifest: item.manifest),
            official: market.isOfficialPackage(item),
            activity: _installedActivity(item.id),
            primary: Small(item.manifest.isTheme
                ? (_effectiveEnabled(item) ? '已启用' : '已停用')
                : '已安装'),
            onOpen: () => _openInstalledDetail(item)),
      for (final entry in personas) _personaCard(entry),
    ]);
  }

  Widget _emptyState({
    required IconData icon,
    required String title,
    required String body,
  }) {
    final colors = LauncherTheme.of(context).colors;
    return LauncherCard(
      child: SizedBox(
        height: 230,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 430),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(icon, size: 34, color: colors.dim),
                const SizedBox(height: 12),
                ValueText(title),
                const SizedBox(height: 6),
                Small(body, textAlign: TextAlign.center),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

extension<T> on Iterable<T> {
  T? get firstOrNull {
    final iterator = this.iterator;
    return iterator.moveNext() ? iterator.current : null;
  }
}

class _PluginSettingsDialog extends StatefulWidget {
  const _PluginSettingsDialog(
      {super.key,
      required this.item,
      required this.current,
      required this.save,
      required this.onClose,
      required this.onSaved});
  final InstalledPlugin item;
  final Map<String, dynamic> current;
  final Future<void> Function(Map<String, dynamic>) save;
  final VoidCallback onClose, onSaved;
  @override
  State<_PluginSettingsDialog> createState() => _PluginSettingsDialogState();
}

class _PluginSettingsDialogState extends State<_PluginSettingsDialog> {
  bool _raw = false;
  @override
  void initState() {
    super.initState();
    final schema = widget.item.manifest.settingsSchema;
    if (schema != null) {
      try {
        validatePluginSettings(schema, widget.current);
      } on FormatException catch (error) {
        _raw = true;
        _error = '当前设置不符合插件声明，已保留原始 JSON：${error.message}';
      }
    }
  }

  late final _editor = TextEditingController(
      text: const JsonEncoder.withIndent('  ').convert(widget.current));
  bool _busy = false;
  String? _error;
  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final value = jsonDecode(_editor.text);
      if (value is! Map<String, dynamic>) {
        throw const FormatException('设置必须是 JSON 对象');
      }
      final schema = widget.item.manifest.settingsSchema;
      if (schema != null) validatePluginSettings(schema, value);
      await widget.save(value);
      if (mounted) widget.onSaved();
    } catch (error) {
      if (mounted) setState(() => _error = '保存失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        H1('${widget.item.manifest.name} · 设置'),
        const SizedBox(height: 12),
        _settingsBody(context),
        const SizedBox(height: 12),
        Wrap(spacing: 8, children: [
          LauncherButton(_busy ? '正在保存…' : '保存设置',
              kind: LauncherButtonKind.primary,
              onPressed: _busy ? null : _save),
          LauncherButton('取消', onPressed: _busy ? null : widget.onClose)
        ]),
      ]);
  Widget _settingsBody(BuildContext context) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Small('保存设置只更新 settings 快照，不会重新选择或扩大权限集合。'),
            const SizedBox(height: 12),
            if (widget.item.manifest.settingsSchema != null) ...[
              LauncherButton(_raw ? '返回表单' : '编辑原始 JSON',
                  onPressed: _busy
                      ? null
                      : () {
                          try {
                            final value = jsonDecode(_editor.text);
                            if (value is! Map<String, dynamic>) {
                              throw const FormatException('设置必须是 JSON 对象');
                            }
                            if (_raw) {
                              validatePluginSettings(
                                  widget.item.manifest.settingsSchema!, value);
                            }
                            setState(() {
                              _raw = !_raw;
                              _error = null;
                            });
                          } catch (error) {
                            setState(() => _error = '$error');
                          }
                        }),
              const SizedBox(height: 8),
            ],
            if (!_raw && widget.item.manifest.settingsSchema != null)
              PluginSettingsForm(
                  schema: widget.item.manifest.settingsSchema!,
                  value: jsonDecode(_editor.text) as Map<String, dynamic>,
                  enabled: !_busy,
                  onChanged: (value) => _editor.text =
                      const JsonEncoder.withIndent('  ').convert(value))
            else
              SizedBox(
                  height: 240,
                  child: TextField(
                      controller: _editor,
                      enabled: !_busy,
                      maxLines: null,
                      expands: true,
                      decoration: const InputDecoration(hintText: '{}'))),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Small(_error!, color: LauncherTheme.of(context).colors.bad)
            ],
          ]);
}

class _LevelBadge extends StatelessWidget {
  const _LevelBadge({required this.manifest});
  final PluginManifest manifest;
  @override
  Widget build(BuildContext context) {
    final foreground = manifest.isTheme
        ? 0xff86adff
        : const [
            0xff86adff,
            0xff98a6b8,
            0xff48e3a1,
            0xffffc266,
            0xffff7b7b
          ][(manifest.level ?? 0).clamp(0, 4)];
    final background = manifest.isTheme
        ? 0xff1a2a47
        : const [
            0xff1a2a47,
            0xff1a2431,
            0xff123126,
            0xff3a2a12,
            0xff3a171a
          ][(manifest.level ?? 0).clamp(0, 4)];
    return Align(
        alignment: Alignment.centerLeft,
        child: Tooltip(
          message: manifest.levelLabel,
          child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                  color: Color(background),
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: Color(foreground))),
              child: Text(manifest.isTheme ? '主题' : 'LV.${manifest.level}',
                  style: TextStyle(color: Color(foreground), fontSize: 11))),
        ));
  }
}
