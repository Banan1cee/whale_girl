import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:whale_launcher/data/plugins/plugin_market_category.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';

PluginCatalogEntry marketEntry(String id,
    {String? name,
    String minimum = '4.3.0',
    String version = '1.0.0',
    PluginMarketCategory? category,
    bool theme = false}) {
  final manifest = PluginManifest.parse({
    'format': 'whale-plugin/1',
    if (theme) 'kind': 'theme' else 'level': 1,
    'id': id,
    'name': name ?? id,
    'author': '鲸鲸插件作者',
    'version': version,
    'minAppVersion': minimum,
    'description': '这是插件的完整介绍，用于检查卡片的文字截断、元数据对齐与详情页面展示。',
    'entry': theme ? 'theme.json' : 'plugin.wasm',
    'runtime': theme ? 'theme-runtime' : 'wasm-restricted',
    if (!theme)
      'provides': {
        'tool.run@1': {'mode': 'tool', 'scope': 'manual'}
      },
    if (!theme) 'calls': <String>[],
    if (!theme)
      'settingsSchema': {
        'type': 'object',
        'properties': {
          'enabled': {'type': 'boolean', 'default': false, 'title': '启用查询'}
        }
      },
  });
  return PluginCatalogEntry(
      manifest: manifest,
      marketCategory: category,
      manifestSha256: '',
      packagePath: '',
      downloadUrl: '',
      packageSha256: '',
      packageBytes: 1,
      updatedAt: '2026-12-10',
      readme: PluginDisplayAsset(
          path: 'plugins/$id/README.md',
          sha256: sha256.convert(utf8.encode('README')).toString(),
          bytes: 6),
      discussionIssue: 12);
}

InstalledPlugin installedEntry(PluginCatalogEntry entry) => InstalledPlugin(
    manifest: entry.manifest,
    enabled: false,
    installDirectory: '.',
    bundle: PluginPackageBundle(
        archiveBytes: Uint8List(0),
        manifestBytes: Uint8List(0),
        entryBytes: Uint8List(0),
        manifest: entry.manifest,
        packageSha256: '',
        manifestSha256: '',
        entrySha256: ''));
