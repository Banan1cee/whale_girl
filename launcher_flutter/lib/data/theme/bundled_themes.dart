import 'package:flutter/services.dart';

import '../plugins/plugin_market_service.dart';
import 'launcher_executable_theme.dart';
import 'launcher_theme_package.dart';

/// 资源只来自 Flutter 构建清单，不从插件目录、配置文件或网络拼接路径。
class BundledTheme {
  const BundledTheme._(this.package, this._files);

  final LauncherThemePackage package;
  final Map<String, String> _files;

  String? get preview => _files[package.metadata['preview']];
}

class BundledThemes {
  BundledThemes({AssetBundle? assets}) : _assets = assets ?? rootBundle;

  final AssetBundle _assets;
  List<BundledTheme>? _entries;
  List<BundledTheme>? get cached => _entries;
  late final Future<List<BundledTheme>> entries = _discover();

  Future<List<BundledTheme>> _discover() async {
    final paths =
        (await AssetManifest.loadFromAssetBundle(_assets)).listAssets();
    final entry = RegExp(r'^examples/([a-z][a-z0-9-]{0,47})/theme\.json$');
    final themes = <BundledTheme>[];
    for (final path in paths) {
      final match = entry.firstMatch(path);
      if (match == null) continue;
      final prefix = path.substring(0, path.lastIndexOf('/') + 1);
      final files = {
        for (final key in paths)
          if (key.startsWith(prefix)) key.substring(prefix.length): key,
      };
      if (!files.containsKey('plugin.json')) continue;
      final package = LauncherThemePackage.parse(
          Uint8List.sublistView(await _assets.load(path)),
          allowExecutable: true,
          isBundled: true);
      if (package.id != match[1]) {
        throw const LauncherThemeException('内置主题目录与主题 ID 不一致。');
      }
      themes.add(BundledTheme._(package, files));
    }
    return _entries = List.unmodifiable(themes);
  }

  // 切换前才读取脚本和大图，只缓存清单，不让原生外观常驻整套主题。
  Future<LauncherExecutableTheme> load(String id, String hostVersion) async {
    try {
      final item =
          (await entries).where((item) => item.package.id == id).firstOrNull;
      if (item == null) throw const LauncherThemeException('找不到随程序提供的主题。');
      final files = await Future.wait(item._files.entries.map((file) async =>
          MapEntry(file.key,
              Uint8List.sublistView(await _assets.load(file.value)))));
      return await PluginMarketService.prepareBundledTheme(
          id, Map.fromEntries(files), hostVersion);
    } on LauncherThemeException {
      rethrow;
    } on PluginMarketException catch (error) {
      throw LauncherThemeException(error.message);
    } catch (_) {
      throw const LauncherThemeException('内置主题资源不完整，请检查启动器文件。');
    }
  }
}
