import 'dart:convert';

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
  BundledThemes({AssetBundle? assets, this.linux = false})
      : _assets = assets ?? rootBundle;

  final bool linux;

  // The published 2.4.0 example is reproducible byte for byte. Adapt only
  // the host-owned Flutter asset snapshot, never imports or market packages.
  Future<Uint8List> _read(String id, String relative, String key) async {
    final bytes = Uint8List.sublistView(await _assets.load(key));
    if (!linux || id != 'whalehaus') return bytes;
    if (relative == 'theme.json') {
      final metadata = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      if (metadata['version'] == '2.4.0' &&
          metadata['ui']?['engine'] == 'html') {
        metadata['compatibility']['platforms'] = ['windows', 'linux'];
        return utf8.encode(jsonEncode(metadata));
      }
      return bytes;
    }
    final changes = switch (relative) {
      'ui/runtime.js' => const {'UIA 自检': 'Linux 环境自检'},
      'ui/app.js' => const {'4.10 Windows 配套启动器': 'Linux 桌面启动器'},
      'ui/pages/bridge.js' => const {
          "formTitle: '后台输入',": "formTitle: '发送兼容', editor: '设置自动发送权限与发送方式',",
          "formTitle: '接收与回应',": "formTitle: '接收与回应', editor: '账号与发送兼容设置',",
        },
      'ui/pages/voice.js' => const {
          "description: '在设备选择器中检查输出设备、测试语音和管理驱动。',":
              "description: '使用 PulseAudio 或 PipeWire 独立录音通道，发送需在微信连接中授权。', editor: '检查录音通道与测试发送',",
          "actions: ['test','cancelTest','driver']":
              "actions: ['test','cancelTest']",
          "'voice.model': {": "'voice.model': { editor: '设置模型、音色和密钥',",
        },
      _ => null,
    };
    if (changes == null) return bytes;
    var source = utf8.decode(bytes);
    for (final change in changes.entries) {
      source = source.replaceFirst(change.key, change.value);
    }
    return utf8.encode(source);
  }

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
          await _read(match[1]!, 'theme.json', path),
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
          MapEntry(file.key, await _read(id, file.key, file.value))));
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
