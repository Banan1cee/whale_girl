import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'launcher_theme_package.dart';
import 'launcher_theme_html.dart';
import 'theme_sdk.dart';
import 'theme_top_bar.dart';
import 'theme_web_assets.dart';

enum LauncherThemeSurfaceEngine { dart, html, widget }

class LauncherThemeSurface {
  const LauncherThemeSurface({
    required this.pages,
    required this.engine,
    required this.entry,
    required this.script,
    required this.className,
    required this.mode,
  });

  final Set<String> pages;
  final LauncherThemeSurfaceEngine engine;
  final String entry;
  final String script;
  final String className;
  final String mode;

  bool targets(String page) => pages.contains('*') || pages.contains(page);
}

/// Executable theme resources are resolved only after the plugin package has
/// passed ZIP path and size validation. Paths remain relative in storage.
class LauncherExecutableTheme {
  const LauncherExecutableTheme({
    required this.package,
    required this.installDirectory,
    required this.surfaces,
    this.topBar = const ThemeTopBar(),
    this.assets = const <String>[],
    this.resources = const {},
    this.documents = const {},
    this.sources = const {},
    this.widgets = const {},
    this.packageSha256,
  });

  static const int maxSurfaceBytes = 2 * 1024 * 1024;
  static const int maxWidgetBytes = 512 * 1024;
  static const int maxBackgroundBytes = 5 * 1024 * 1024;
  static const Set<String> pageNames = <String>{
    'status',
    'persona',
    'stickers',
    'voice',
    'moments',
    'reminders',
    'bridge',
    'diagnostics',
    'plugins',
    'settings',
  };

  final LauncherThemePackage package;
  final String installDirectory;
  final List<LauncherThemeSurface> surfaces;
  final ThemeTopBar topBar;
  final List<String> assets;
  // 当前文档独占已通过校验的内容。更新或卸载磁盘版本不改变正在显示的页面。
  final Map<String, Uint8List> resources;
  final Map<String, Uint8List> documents;
  final Map<String, String> sources;
  final Map<String, Object?> widgets;
  final String? packageSha256;

  bool get usesExtendedAssets =>
      package.requiresWebView2 ||
      (fullSurface == null && assets.isNotEmpty) ||
      (fullSurface?.entry.toLowerCase().endsWith('.htm') ?? false) ||
      assets.any((path) =>
          ThemeWebAssets.extended.contains(ThemeWebAssets.extension(path)));

  String? assetText(String path) =>
      assets.contains(path) && ThemeWebAssets.isText(path)
          ? sources[path]
          : null;

  LauncherThemeSurface? get fullSurface =>
      package.runtime['layout'] == 'full' ? surfaces.single : null;

  bool get allowsLocalWorkers =>
      fullSurface?.engine == LauncherThemeSurfaceEngine.html &&
      package.embedsFeatures &&
      package.negotiatedSdk != '1.0.0';

  String? get backgroundPath => package.backgroundImage.isEmpty
      ? null
      : p.join(installDirectory, package.backgroundImage);

  String? get backgroundHtmlPath => package.backgroundHtml.isEmpty
      ? null
      : p.join(installDirectory, package.backgroundHtml);

  String? get backgroundScriptPath => package.backgroundScript.isEmpty
      ? null
      : p.join(installDirectory, package.backgroundScript);

  LauncherThemeSurface? surfaceFor(String page) {
    if (fullSurface != null) return null;
    for (final surface in surfaces) {
      if (surface.targets(page)) return surface;
    }
    return null;
  }

  String absolutePath(String relative) => p.join(installDirectory, relative);

  static LauncherExecutableTheme parse({
    required LauncherThemePackage package,
    required String installDirectory,
    required Set<String> archiveFiles,
    bool checkFiles = false,
    Map<String, Uint8List>? verifiedFiles,
    String? packageSha256,
  }) {
    final hasBackground =
        package.backgroundImage.isNotEmpty || package.backgroundHtml.isNotEmpty;
    final hasChrome = package.runtime['chrome'] is Map &&
        (package.runtime['chrome'] as Map).isNotEmpty;
    if (package.runtime.isEmpty && !hasBackground) {
      throw const LauncherThemeException('主题必须声明全局壁纸或至少一个页面界面。');
    }
    final ui = package.runtime;
    final full = ui['layout'] == 'full';
    _rejectUnknown(
        ui,
        full
            ? <String>{
                if (package.embedsFeatures) 'chrome',
                'layout',
                'engine',
                'entry',
                'script',
                'fallback',
                'assets'
              }
            : const <String>{'surfaces', 'chrome', 'assets'},
        'ui');
    if (full &&
        (!LauncherThemePackage.isHtmlEngine(ui['engine']) ||
            ui['fallback'] != 'native' ||
            ui['entry'] is! String ||
            !RegExp(r'\.html?$', caseSensitive: false)
                .hasMatch(ui['entry'] as String) ||
            (ui['script'] != null &&
                (ui['script'] is! String ||
                    !(ui['script'] as String)
                        .toLowerCase()
                        .endsWith('.js'))))) {
      throw const LauncherThemeException(
          '完整主题要求 HTML 入口、JavaScript 脚本及 native 回退。');
    }
    final assets = <String>[];
    final rawAssets =
        ui.containsKey('assets') ? ui['assets'] : const <Object?>[];
    if (rawAssets is! List || rawAssets.length > 50) {
      throw const LauncherThemeException('ui.assets 必须是最多 50 项的资源路径数组。');
    }
    final reserved = {
      package.backgroundHtml.toLowerCase(),
      package.backgroundScript.toLowerCase(),
      package.backgroundImage.toLowerCase(),
    };
    for (final raw in rawAssets) {
      final asset = LauncherThemePackage.assetPath(raw, 'ui.assets');
      if (const {'.mp4', '.webm'}.contains(ThemeWebAssets.extension(asset)) &&
          !package.isStartupPage) {
        throw const LauncherThemeException('视频资源仅供启动页使用');
      }
      if (!ThemeWebAssets.supports(asset) ||
          !reserved.add(asset.toLowerCase()) ||
          !archiveFiles.contains(asset)) {
        throw const LauncherThemeException('主题附加资源重复、缺失或类型不支持。');
      }
      if (checkFiles) _checkFileSize(installDirectory, asset, maxSurfaceBytes);
      assets.add(asset);
    }
    final rawSurfaces = full
        ? <Object?>[
            <String, dynamic>{
              'pages': ['*'],
              'engine': ui['engine'],
              'entry': ui['entry'],
              if (ui['script'] != null) 'script': ui['script'],
            }
          ]
        : ui['surfaces'] ?? const <Object?>[];
    if (rawSurfaces is! List ||
        rawSurfaces.length > 12 ||
        (rawSurfaces.isEmpty && !hasBackground && !hasChrome)) {
      throw const LauncherThemeException('ui.surfaces 必须包含 1–12 个界面，除非主题声明壁纸。');
    }
    final seenPages = <String>{};
    final surfaces = <LauncherThemeSurface>[];
    for (var index = 0; index < rawSurfaces.length; index++) {
      final raw = rawSurfaces[index];
      if (raw is! Map<String, dynamic>) {
        throw LauncherThemeException('ui.surfaces[$index] 必须是对象。');
      }
      _rejectUnknown(
        raw,
        const <String>{
          'page',
          'pages',
          'engine',
          'entry',
          'script',
          'class',
          'mode',
        },
        'ui.surfaces[$index]',
      );
      final pages = <String>{};
      if (raw['page'] != null) {
        pages.add(_page(raw['page'], 'ui.surfaces[$index].page'));
      }
      if (raw['pages'] != null) {
        final values = raw['pages'];
        if (values is! List || values.isEmpty) {
          throw LauncherThemeException(
            'ui.surfaces[$index].pages 必须是非空数组。',
          );
        }
        for (final value in values) {
          pages.add(_page(value, 'ui.surfaces[$index].pages'));
        }
      }
      if (pages.isEmpty) {
        throw LauncherThemeException('ui.surfaces[$index] 未指定 page/pages。');
      }
      final engineName = raw['engine'] ?? 'widget';
      final engine = switch (engineName) {
        'dart' => LauncherThemeSurfaceEngine.dart,
        'html' || 'webview2' => LauncherThemeSurfaceEngine.html,
        'widget' => LauncherThemeSurfaceEngine.widget,
        _ => throw LauncherThemeException(
            'ui.surfaces[$index].engine 只支持 dart/html/webview2/widget。',
          ),
      };
      final entry = LauncherThemePackage.assetPath(
          raw['entry'], 'ui.surfaces[$index].entry');
      final script = raw['script'] == null
          ? ''
          : LauncherThemePackage.assetPath(
              raw['script'], 'ui.surfaces[$index].script');
      if (engine == LauncherThemeSurfaceEngine.html &&
          (!RegExp(r'\.html?$', caseSensitive: false).hasMatch(entry) ||
              (script.isNotEmpty && !script.toLowerCase().endsWith('.js')))) {
        throw const LauncherThemeException(
            'HTML 主题需使用 .html 或 .htm 入口和可选的 .js 脚本。');
      }
      if (reserved.contains(entry.toLowerCase()) ||
          (script.isNotEmpty && reserved.contains(script.toLowerCase()))) {
        throw const LauncherThemeException('页面入口及脚本不可重复声明为壁纸或附加资源。');
      }
      final className =
          raw['class'] == null ? 'ThemePage' : _text(raw['class']);
      if (engine == LauncherThemeSurfaceEngine.dart &&
          !RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(className)) {
        throw const LauncherThemeException('Dart 主题 class 名无效。');
      }
      final mode = _text(raw['mode'] ?? 'replace');
      if (pages.contains('startup') &&
          (rawSurfaces.length != 1 ||
              pages.length != 1 ||
              engine != LauncherThemeSurfaceEngine.html ||
              mode != 'replace' ||
              hasBackground ||
              hasChrome ||
              (package.metadata['permissions'] as List?)?.isNotEmpty == true)) {
        throw const LauncherThemeException('启动动画须是独立、无权限的 HTML 局部页面。');
      }
      if (mode != 'replace' && mode != 'overlay') {
        throw const LauncherThemeException('主题界面 mode 只支持 replace/overlay。');
      }
      for (final page in pages) {
        if (!seenPages.add(page)) {
          throw LauncherThemeException('同一页面只能声明一个主题界面：$page');
        }
      }
      if (!archiveFiles.contains(entry)) {
        throw LauncherThemeException('主题包缺少界面资源：$entry');
      }
      if (script.isNotEmpty && !archiveFiles.contains(script)) {
        throw LauncherThemeException('主题包缺少脚本资源：$script');
      }
      final entryLimit = engine == LauncherThemeSurfaceEngine.widget
          ? maxWidgetBytes
          : maxSurfaceBytes;
      if (checkFiles) _checkFileSize(installDirectory, entry, entryLimit);
      if (script.isNotEmpty) {
        if (checkFiles) {
          _checkFileSize(installDirectory, script, maxSurfaceBytes);
        }
      }
      surfaces.add(
        LauncherThemeSurface(
          pages: Set<String>.unmodifiable(pages),
          engine: engine,
          entry: entry,
          script: script,
          className: className,
          mode: mode,
        ),
      );
    }
    if (package.backgroundImage.isNotEmpty) {
      if (!archiveFiles.contains(package.backgroundImage)) {
        throw LauncherThemeException(
          '主题包缺少背景图片：${package.backgroundImage}',
        );
      }
      if (!RegExp(r'\.(?:png|jpe?g|webp|gif)$', caseSensitive: false)
          .hasMatch(package.backgroundImage)) {
        throw const LauncherThemeException('主题背景只支持 PNG/JPEG/WebP/GIF。');
      }
      if (checkFiles) {
        _checkFileSize(
          installDirectory,
          package.backgroundImage,
          maxBackgroundBytes,
        );
      }
    }
    if (package.backgroundHtml.isNotEmpty) {
      if (!archiveFiles.contains(package.backgroundHtml)) {
        throw LauncherThemeException('主题包缺少 HTML 壁纸：${package.backgroundHtml}');
      }
      if (checkFiles) {
        _checkFileSize(
            installDirectory, package.backgroundHtml, maxSurfaceBytes);
      }
      if (package.backgroundScript.isNotEmpty) {
        if (!archiveFiles.contains(package.backgroundScript)) {
          throw LauncherThemeException('主题包缺少壁纸脚本：${package.backgroundScript}');
        }
        if (checkFiles) {
          _checkFileSize(
              installDirectory, package.backgroundScript, maxSurfaceBytes);
        }
      }
    }
    final previewPath = package.metadata['preview'];
    if (previewPath != null) {
      final declared = <String>{
        ...assets,
        package.backgroundImage,
      };
      if (previewPath is! String ||
          !declared.contains(previewPath) ||
          !archiveFiles.contains(previewPath)) {
        throw const LauncherThemeException('主题预览图片必须是已声明且存在的图片资源。');
      }
      if (checkFiles) {
        _checkFileSize(installDirectory, previewPath, maxBackgroundBytes);
      }
    }
    if (surfaces.isEmpty && !hasBackground && !hasChrome) {
      throw const LauncherThemeException('主题必须声明全局壁纸或页面界面。');
    }
    final resources = <String, Uint8List>{};
    final documents = <String, Uint8List>{};
    final sources = <String, String>{};
    final widgets = <String, Object?>{};
    var topBar = const ThemeTopBar();
    if (checkFiles || verifiedFiles != null) {
      Uint8List bytes(String name) {
        if (verifiedFiles != null) {
          return verifiedFiles[name] ??
              (throw LauncherThemeException('主题资源缺失：$name'));
        }
        final root = Directory(installDirectory).resolveSymbolicLinksSync();
        final file = File(p.join(installDirectory, name));
        if (!p.isWithin(root, file.resolveSymbolicLinksSync())) {
          throw LauncherThemeException('主题资源超出安装目录：$name');
        }
        return file.readAsBytesSync();
      }

      String text(String name) => utf8.decode(bytes(name));
      for (final name in assets) {
        final data = bytes(name);
        if (checkFiles) ThemeWebAssets.validate(name, data);
        if (ThemeWebAssets.isText(name)) {
          sources[name] = utf8.decode(data);
        } else {
          resources[name] = data.asUnmodifiableView();
        }
      }
      if (package.backgroundImage.isNotEmpty) {
        resources[package.backgroundImage] =
            bytes(package.backgroundImage).asUnmodifiableView();
      }
      if (package.backgroundHtml.isNotEmpty) {
        documents[package.backgroundHtml] = utf8
            .encode(secureLauncherThemeHtml(text(package.backgroundHtml)))
            .asUnmodifiableView();
        if (package.backgroundScript.isNotEmpty) {
          sources[package.backgroundScript] = text(package.backgroundScript);
        }
      }
      for (final surface in surfaces) {
        final entry = surface.entry;
        if (surface.script.isNotEmpty) {
          sources.putIfAbsent(surface.script, () => text(surface.script));
        }
        if (surface.engine == LauncherThemeSurfaceEngine.widget) {
          widgets.putIfAbsent(
              entry, () => validateWidgetDocument(bytes(entry)));
        } else if (surface.engine == LauncherThemeSurfaceEngine.dart) {
          sources.putIfAbsent(entry, () => text(entry));
        } else if (!documents.containsKey(entry)) {
          final html = text(entry);
          if (topBar.slots.isEmpty) topBar = ThemeTopBar.parse(html);
          final head = RegExp(r'<head\b[^>]*>', caseSensitive: false);
          // 主题文案可能含有 HTML 结束标签。数据只能作为 JSON 字面量进入脚本。
          final popup = jsonEncode(package.dialogStyle.values)
              .replaceAll('<', r'\u003c')
              .replaceAll('>', r'\u003e')
              .replaceAll('&', r'\u0026');
          final code = themeSdkScript.replaceFirst(
              'window.whalePreviewDialog||{}', popup);
          final sdk = '<script>$code</script>';
          final secured = secureLauncherThemeHtml(
            head.hasMatch(html)
                ? html.replaceFirstMapped(head, (m) => '${m[0]}$sdk')
                : '$sdk$html',
            localWorkers: Platform.isWindows &&
                full &&
                package.embedsFeatures &&
                package.negotiatedSdk != '1.0.0',
          );
          documents[entry] = utf8.encode(secured).asUnmodifiableView();
        }
      }
    }
    return LauncherExecutableTheme(
      resources: Map.unmodifiable(resources),
      documents: Map.unmodifiable(documents),
      sources: Map.unmodifiable(sources),
      widgets: Map.unmodifiable(widgets),
      packageSha256: packageSha256,
      topBar: topBar,
      package: package,
      installDirectory: installDirectory,
      surfaces: List<LauncherThemeSurface>.unmodifiable(surfaces),
      assets: List<String>.unmodifiable(assets),
    );
  }

  static Map<String, dynamic> validateWidgetDocument(List<int> data) {
    final decoded = jsonDecode(utf8.decode(data));
    if (decoded is! Map<String, dynamic> ||
        decoded['type'] is! String ||
        decoded['type'] == '') {
      throw const LauncherThemeException('Widget 主题根节点必须包含 type。');
    }
    _walkWidget(decoded, 0);
    return decoded;
  }

  static void _walkWidget(Object? value, int depth) {
    if (value == null) return;
    if (depth > 32) {
      throw const LauncherThemeException('Widget 主题层级超过 32。');
    }
    if (value is List) {
      if (value.length > 256) {
        throw const LauncherThemeException('Widget 主题节点超过 256 个。');
      }
      for (final child in value) {
        _walkWidget(child, depth + 1);
      }
      return;
    }
    if (value is! Map<String, dynamic>) {
      throw const LauncherThemeException('Widget 主题节点必须是对象或数组。');
    }
    if (value['type'] is! String || (value['type'] as String).isEmpty) {
      throw const LauncherThemeException('Widget 主题节点缺少 type。');
    }
    _walkWidget(value['children'], depth + 1);
  }

  static void _checkFileSize(String root, String relative, int limit) {
    final file = File(p.join(root, relative));
    if (!file.existsSync() ||
        file.lengthSync() <= 0 ||
        file.lengthSync() > limit) {
      throw LauncherThemeException('主题资源大小无效：$relative');
    }
  }

  static String _page(Object? value, String field) {
    final page = _text(value);
    if (page != '*' && page != 'startup' && !pageNames.contains(page)) {
      throw LauncherThemeException('$field 不是已知页面：$page');
    }
    return page;
  }

  static String _text(Object? value) => value is String ? value.trim() : '';

  static void _rejectUnknown(
    Map<String, dynamic> value,
    Set<String> allowed,
    String where,
  ) {
    for (final key in value.keys) {
      if (!allowed.contains(key)) {
        throw LauncherThemeException('$where 含不支持的字段：$key');
      }
    }
  }
}
