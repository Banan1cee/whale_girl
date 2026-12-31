import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app/launcher_controller.dart';
import '../../app/launcher_theme.dart';
import '../../data/plugins/plugin_market_service.dart';
import '../../data/theme/bundled_themes.dart';
import '../../data/theme/launcher_theme_package.dart';
import '../widgets/appearance_choice.dart';
import 'built_in_appearance_editor.dart';
import 'theme_application_flow.dart';
import '../../ui/widgets/theme_package_preview.dart';
import '../../ui/widgets/launcher_selector.dart';
import '../../ui/widgets/theme_settings_editor.dart';
import '../../ui/widgets/launcher_widgets.dart';

/// Native theme manager for installed launcher themes.
///
/// Marketplace installation remains in PluginsPage; this page focuses on the
/// themes already present locally and the currently active appearance.
class ThemesPage extends StatefulWidget {
  const ThemesPage({
    super.key,
    required this.controller,
    this.loadInstalledThemes,
    this.restoreBuiltIn,
    this.applyInstalledTheme,
  });

  final LauncherAppController controller;
  final Future<List<InstalledPlugin>> Function()? loadInstalledThemes;
  final Future<void> Function()? restoreBuiltIn;
  final Future<void> Function(InstalledPlugin item)? applyInstalledTheme;

  @override
  State<ThemesPage> createState() => _ThemesPageState();
}

class _ThemesPageState extends State<ThemesPage> {
  List<InstalledPlugin> _themes = const [];
  List<BundledTheme> _bundled = const [];
  String? _bundledError;
  bool get _native => c.activeTheme == null && !c.themeRecovery;
  bool _loading = true;
  String? _error;
  String? _busyId;
  late bool _visible;
  late final StreamSubscription<PluginInstallationChange> _changes;
  int _loadRevision = 0;

  LauncherAppController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _visible = c.page == LauncherPage.themes;
    _changes = c.pluginMarket.installationChanges.listen(_pluginChanged);
    c.addListener(_pageChanged);
    _loadBundled();
    _load();
  }

  @override
  void dispose() {
    unawaited(_changes.cancel());
    c.removeListener(_pageChanged);
    super.dispose();
  }

  void _pageChanged() {
    final visible = c.page == LauncherPage.themes;
    if (visible == _visible) return;
    _visible = visible;
    if (visible &&
        (widget.loadInstalledThemes != null ||
            _error != null ||
            !c.pluginMarket.watchingInstallations)) {
      _load();
    }
  }

  void _pluginChanged(PluginInstallationChange change) {
    if (!mounted || widget.loadInstalledThemes != null) return;
    if (change.item?.manifest.isTheme != true &&
        !_themes.any((item) => item.id == change.id)) {
      return;
    }
    setState(() {
      _themes = _sortedThemes(change.applyTo(_themes));
    });
  }

  List<InstalledPlugin> _sortedThemes(List<InstalledPlugin> installed) {
    final themes = installed.where((item) => item.manifest.isTheme).toList();
    themes.sort((a, b) {
      String name(InstalledPlugin item) {
        try {
          return (item.bundle.theme ??
                  LauncherThemePackage.parse(item.bundle.entryBytes,
                      allowExecutable: true))
              .name
              .toLowerCase();
        } catch (_) {
          return item.manifest.name.toLowerCase();
        }
      }

      final byName = name(a).compareTo(name(b));
      return byName != 0 ? byName : a.id.compareTo(b.id);
    });
    return themes;
  }

  Future<void> _loadBundled() async {
    try {
      final entries = c.bundledThemes.cached ?? await c.bundledThemes.entries;
      if (!mounted) return;
      setState(() {
        _bundled = entries.where((entry) {
          try {
            c.validateThemeCompatibility(entry.package);
            return true;
          } on LauncherThemeException {
            return false;
          }
        }).toList();
      });
    } catch (_) {
      if (mounted) setState(() => _bundledError = '内置主题资源无法读取，请检查启动器文件。');
    }
  }

  Future<void> _load() async {
    final revision = ++_loadRevision;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final installed = await (widget.loadInstalledThemes?.call() ??
          c.pluginMarket.installedSnapshot());
      if (!mounted || revision != _loadRevision) return;
      setState(() {
        _themes = _sortedThemes(installed);
      });
    } catch (error) {
      if (mounted && revision == _loadRevision) {
        setState(() => _error = '读取已安装主题失败：$error');
      }
    } finally {
      if (mounted && revision == _loadRevision) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _applyBundled(BundledTheme item) async {
    if (_busyId != null || c.activeTheme?.storageId == item.package.storageId) {
      return;
    }
    setState(() => _busyId = item.package.storageId);
    try {
      if (!await AutoSaveForm.flushAll() || !mounted) return;
      await c.applyBundledTheme(item.package.id);
    } catch (error) {
      if (mounted) {
        await showAppDialog(context,
            title: '无法切换内置主题', body: '$error', confirm: '知道了');
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _selectStartup(InstalledPlugin? item) async {
    if (_busyId != null) return;
    setState(() => _busyId = '__startup__');
    try {
      await c.selectStartupPage(item);
    } catch (error) {
      if (mounted) {
        await showAppDialog(context,
            title: '无法设置启动动画', body: '$error', confirm: '知道了');
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Widget _startupChoices() {
    final pages = _themes.where((i) => i.bundle.theme?.isStartupPage == true);
    final builtin = !pages.any(c.usesStartup);
    Widget option(InstalledPlugin? item, bool current) {
      return ListTile(
          key: ValueKey('startup:${item?.id ?? 'default'}'),
          leading: Icon(current
              ? Icons.radio_button_checked
              : Icons.radio_button_unchecked),
          title: Text(item?.bundle.theme?.name ?? '鲸鲸默认动画'),
          selected: current,
          onTap:
              current || _busyId != null ? null : () => _selectStartup(item));
    }

    return ExpansionTile(
        title: const Text('启动动画'),
        subtitle: Text(pages.isEmpty ? '使用默认动画，可从插件市场下载启动页' : '下次启动生效，不改变当前主题'),
        children: [
          option(null, builtin),
          for (final item in pages) option(item, c.usesStartup(item))
        ]);
  }

  Future<void> _apply(InstalledPlugin item) async {
    setState(() => _busyId = item.id);
    try {
      final apply = widget.applyInstalledTheme;
      if (apply == null) {
        await applyInstalledThemeFromUi(
          context: context,
          controller: c,
          item: item,
        );
      } else {
        await apply(item);
      }
    } catch (error) {
      if (mounted) {
        await showAppDialog(context,
            title: '无法应用主题', body: '$error', confirm: '知道了');
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _restoreBuiltIn() async {
    setState(() => _busyId = '__builtin__');
    try {
      final restore = widget.restoreBuiltIn;
      if (restore == null) {
        await restoreBuiltInThemeFromUi(context: context, controller: c);
      } else {
        await restore();
      }
    } catch (error) {
      if (mounted) {
        await showAppDialog(context,
            title: '无法恢复内置外观', body: '$error', confirm: '知道了');
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scope = ThemeFeatureScope.of(context);
    final section = scope?.section;
    scope?.bind({
      'startup': ThemeFeatureAction.choose(
          '切换启动动画',
          _busyId != null || _loading
              ? null
              : () sync* {
                  final animations = _themes
                      .where((i) => i.bundle.theme?.isStartupPage == true);
                  if (animations.any(c.usesStartup)) {
                    yield ThemeActionChoice(
                        'native', '鲸鲸默认动画', () => _selectStartup(null),
                        publicId: 'default:startup');
                  }
                  for (final item in animations) {
                    if (c.usesStartup(item)) continue;
                    yield ThemeActionChoice((
                      item.id,
                      item.bundle.packageSha256
                    ), '${item.manifest.name} · ${item.id} · v${item.manifest.version}',
                        () => _selectStartup(item), publicId: item.id);
                  }
                }),
      'apply': ThemeFeatureAction.choose(
          '切换主题',
          _busyId != null || _loading
              ? null
              : () sync* {
                  for (final item in _bundled) {
                    final theme = item.package;
                    if (theme.storageId == c.activeTheme?.storageId) continue;
                    yield ThemeActionChoice(theme.storageId,
                        '${theme.name} · 内置', () => _applyBundled(item),
                        publicId: theme.storageId);
                  }
                  for (final item in _themes) {
                    if (item.bundle.theme?.isStartupPage == true ||
                        c.isCurrentTheme(item)) {
                      continue;
                    }
                    yield ThemeActionChoice((
                      item.id,
                      item.bundle.packageSha256
                    ), '${item.manifest.name} · ${item.id} · v${item.manifest.version}',
                        () => _apply(item), publicId: item.id);
                  }
                }),
      'restore': ThemeFeatureAction(
          '恢复内置外观', _busyId == null && !_native ? _restoreBuiltIn : null),
      'refresh': ThemeFeatureAction('刷新主题', _loading ? null : _load),
    });
    if (scope != null && scope.document) {
      scope.project(
          loading: _loading,
          summary: {'native': _native},
          items: section != 'installed'
              ? const []
              : [
                  {
                    'id': 'default:startup',
                    'name': '鲸鲸默认动画',
                    'builtIn': true,
                    'startup': true,
                    'selected': !_themes
                        .where((i) => i.bundle.theme?.isStartupPage == true)
                        .any(c.usesStartup)
                  },
                  for (final item in _bundled)
                    {
                      'id': item.package.storageId,
                      'name': item.package.name,
                      'version': item.package.version,
                      'builtIn': true,
                      'selected':
                          item.package.storageId == c.activeTheme?.storageId
                    },
                  for (final item in _themes)
                    {
                      'id': item.id,
                      'name': item.manifest.name,
                      'version': item.manifest.version,
                      'builtIn': false,
                      'startup': item.bundle.theme?.isStartupPage == true,
                      'selected': item.bundle.theme?.isStartupPage == true
                          ? c.usesStartup(item)
                          : c.isCurrentTheme(item)
                    }
                ]);
      if (section == 'builtin') return BuiltInAppearanceEditor(controller: c);
      return const SizedBox.shrink();
    }
    final colors = LauncherTheme.of(context).colors;
    return LauncherSelector(
      controller: c,
      select: (c) =>
          (c.activeThemePluginId, c.activeTheme, c.config, c.themeRecovery),
      builder: (context) {
        final selectedId = c.activeThemePluginId;
        return ListView(
          padding: section == null
              ? const EdgeInsets.fromLTRB(24, 14, 24, 24)
              : const EdgeInsets.all(8),
          children: [
            if (section == 'installed')
              Align(
                alignment: Alignment.centerLeft,
                child: RefreshButton(onPressed: _loading ? null : _load),
              ),
            if (section == null) ...<Widget>[
              Row(children: [
                Expanded(
                  child: Text('外观与主题',
                      style: TextStyle(
                          color: colors.text,
                          fontSize: 24,
                          fontWeight: FontWeight.w700)),
                ),
                IconButton(
                    tooltip: '刷新已安装主题',
                    onPressed: _loading ? null : _load,
                    icon: const Icon(Icons.refresh_rounded)),
              ]),
              const SizedBox(height: 8),
            ],
            if (section == null || section == 'installed') ...[
              Text('切换主题',
                  style: TextStyle(
                      color: colors.text,
                      fontSize: 17,
                      fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              if (c.themeRecovery)
                const Padding(
                  padding: EdgeInsets.only(bottom: 10),
                  child: Text('已临时使用原生外观。可选择恢复内置以清除旧选择，或重新切换主题。'),
                ),
              _choices(),
              if (_bundledError != null) Text(_bundledError!),
              const SizedBox(height: 4),
              if (c.activeTheme?.isBundled == true)
                ExpansionTile(
                  title: const Text('自定义当前主题'),
                  children: [
                    ThemeSettingsEditor(
                      key: ValueKey(c.activeTheme!.storageId),
                      controller: c,
                      theme: c.activeTheme!,
                    ),
                  ],
                ),
            ],
            if (section == 'builtin') ...[
              if (!_native)
                Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton(
                        onPressed: _busyId == null ? _restoreBuiltIn : null,
                        child: const Text('恢复内置'))),
              BuiltInAppearanceEditor(controller: c),
            ] else if (section == null && (_native || c.activeTheme?.isDialogOnly == true))
              ExpansionTile(
                title: const Text('自定义内置外观'),
                children: [BuiltInAppearanceEditor(controller: c)],
              ),
            if (section == null || section == 'installed') ...<Widget>[
              _startupChoices(),
              const SizedBox(height: 18),
              Row(children: [
                Expanded(
                    child: Text('已下载主题',
                        style: TextStyle(
                            color: colors.text,
                            fontSize: 17,
                            fontWeight: FontWeight.w700))),
                if (section == null)
                  TextButton.icon(
                    icon: const Icon(Icons.download_outlined, size: 18),
                    label: const Text('获取主题'),
                    onPressed: _busyId != null
                        ? null
                        : () async {
                            if (await AutoSaveForm.flushAll() && mounted) {
                              c.openThemeMarket();
                            }
                          },
                  ),
              ]),
              const SizedBox(height: 10),
              if (_loading && _themes.isNotEmpty)
                const LinearProgressIndicator(),
              if (_loading && _themes.isEmpty)
                const Center(child: CircularProgressIndicator())
              else if (_error != null)
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.error_outline),
                    title: Text(_error!),
                    trailing:
                        TextButton(onPressed: _load, child: const Text('重试')),
                  ),
                )
              else if (_themes
                  .every((item) => item.bundle.theme?.isStartupPage == true))
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(20),
                    child: Text('暂无下载的主题。前往「插件市场 → 启动器主题」下载和管理主题文件。'),
                  ),
                )
              else
                for (final item in _themes)
                  if (item.bundle.theme?.isStartupPage != true)
                    _themeCard(item, selectedId),
            ],
          ],
        );
      },
    );
  }

  Widget _choices() => LayoutBuilder(builder: (context, constraints) {
        const gap = 14.0;
        final columns =
            constraints.maxWidth >= 560 && _bundled.isNotEmpty ? 2 : 1;
        final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(spacing: gap, runSpacing: gap, children: [
          SizedBox(
              width: width,
              child: AppearanceChoice(
                key: const ValueKey('theme:native'),
                title: '鲸鲸原生外观',
                subtitle: '默认 · 自定义背景与配色',
                selected: _native,
                busy: _busyId == '__builtin__',
                action: '恢复内置',
                onSelect: _busyId == null ? _restoreBuiltIn : null,
              )),
          for (final item in _bundled)
            SizedBox(
                width: width,
                child: AppearanceChoice(
                  key: ValueKey('theme:${item.package.storageId}'),
                  title: item.package.name,
                  subtitle: '内置 · v${item.package.version}',
                  preview: item.preview,
                  selected: c.activeTheme?.storageId == item.package.storageId,
                  busy: _busyId == item.package.storageId,
                  onSelect: _busyId == null ? () => _applyBundled(item) : null,
                )),
        ]);
      });

  Widget _themeCard(InstalledPlugin item, String activeId) {
    final colors = LauncherTheme.of(context).colors;
    try {
      final theme = item.bundle.theme ??
          LauncherThemePackage.parse(item.bundle.entryBytes,
              allowExecutable: true);
      final description = theme.metadata['description'];
      final active = c.isCurrentTheme(item);
      final replacement = !active && item.id == activeId;
      return Card(
        key: ValueKey<String>(item.id),
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(theme.name,
                          style: TextStyle(
                              color: colors.text,
                              fontSize: 17,
                              fontWeight: FontWeight.w700)),
                      const SizedBox(height: 3),
                      Text('${theme.id} · v${theme.version}',
                          style: TextStyle(color: colors.muted)),
                    ],
                  ),
                ),
                if (active)
                  const Chip(label: Text('正在使用'))
                else
                  FilledButton.tonal(
                    onPressed: _busyId == null ? () => _apply(item) : null,
                    child: Text(_busyId == item.id
                        ? '正在切换…'
                        : replacement
                            ? '应用新版'
                            : '应用主题'),
                  ),
              ]),
              if (replacement) ...[
                const SizedBox(height: 8),
                Text('当前仍使用之前确认的版本。应用成功后才会切换。',
                    style: TextStyle(color: colors.text2)),
              ],
              if (description is String && description.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(description, style: TextStyle(color: colors.text2)),
              ],
              const SizedBox(height: 12),
              ThemePackagePreview(
                theme: theme,
                previewBytes: themePreviewBytes(theme, item.bundle.files),
              ),
              // A package update can change a setting's type or range. Reload
              // that editor while preserving drafts on unchanged packages.
              ThemeSettingsEditor(
                key: ValueKey<String>('${theme.id}:${item.bundle.entrySha256}'),
                controller: c,
                theme: theme,
              ),
            ],
          ),
        ),
      );
    } catch (error) {
      return Card(
        key: ValueKey<String>(item.id),
        margin: const EdgeInsets.only(bottom: 12),
        child: ListTile(
          leading: const Icon(Icons.warning_amber_rounded),
          title: Text(item.manifest.name),
          subtitle: Text('主题包无法读取：$error'),
        ),
      );
    }
  }
}
