part of 'plugin_market_service.dart';

/// 单文件只包装用户在选择器中选中的内容。完整主题仍通过 ZIP 显式声明依赖，
/// 避免 HTML 或 JSON 引用同目录下的私人文件。
Uint8List _wrapLocalTheme(Uint8List bytes, String fileName) {
  final archive = Archive();
  final html = p.extension(fileName).toLowerCase() != '.json';
  final limit =
      html ? LauncherExecutableTheme.maxSurfaceBytes : pluginThemeLimit;
  if (bytes.isEmpty || bytes.length > limit) {
    throw PluginMarketException(
        html ? 'HTML 壁纸为空或超过 2 MiB。' : '主题 JSON 为空或超过 64 KiB。');
  }
  final LauncherThemePackage theme;
  try {
    if (html) {
      const entry = 'background/index.html';
      final source = utf8.decode(bytes);
      if (source.trim().isEmpty ||
          source.contains('\u0000') ||
          !RegExp(r'<[a-zA-Z!]').hasMatch(source)) {
        throw const PluginMarketException('请选择可独立打开的 UTF-8 HTML 壁纸。');
      }
      final base = p.basenameWithoutExtension(fileName);
      final name = base.isEmpty || base.length > 40 ? '本地 HTML 壁纸' : base;
      // 同名文件可更新和回滚。名称仅用于区分壁纸，安装仍按完整包摘要校验。
      final hash =
          sha256.convert(utf8.encode(fileName.toLowerCase())).toString();
      theme = LauncherThemePackage.parse(
          utf8.encode(jsonEncode({
            'schema': 1,
            'id': 'local-html-${hash.substring(0, 24)}',
            'name': name,
            'type': 'light',
            'permissions': <String>[],
            'background': {'html': entry}
          })),
          allowExecutable: true);
      archive.addFile(ArchiveFile.bytes(entry, bytes));
    } else {
      theme = LauncherThemePackage.parse(bytes, allowExecutable: true);
      final permissions = theme.metadata['permissions'];
      if (theme.backgroundImage.isNotEmpty ||
          theme.backgroundHtml.isNotEmpty ||
          theme.runtime.keys.any((key) => key != 'chrome') ||
          theme.metadata.containsKey('preview') ||
          (permissions is List && permissions.isNotEmpty) ||
          !const {null, 'light'}.contains(theme.metadata['type'])) {
        throw const PluginMarketException(
            '单个 JSON 仅支持配色和原生界面样式。含资源、脚本或权限的主题请打包为 ZIP。');
      }
    }
  } on FormatException {
    throw const PluginMarketException('请选择有效的 UTF-8 主题文件。');
  } on LauncherThemeException catch (error) {
    throw PluginMarketException('主题文件无效：${error.message}');
  }
  final manifest = {
    'format': 'whale-plugin/1',
    'kind': 'theme',
    'id': theme.id,
    'name': theme.name,
    'author': theme.author.isEmpty ? '本地导入' : theme.author,
    'version':
        parsePluginVersion(theme.version) == null ? '1.0.0' : theme.version,
    'minAppVersion': ThemeWebAssets.minAppVersion,
    'description': html
        ? '独立 HTML 动态壁纸，可运行页面内脚本。保留原生页面，不读取相邻文件，不提供主题 SDK。'
        : '本地 JSON 样式，保留原生页面。',
    'runtime': 'theme-runtime',
    'entry': 'theme.json',
  };
  archive
    ..addFile(ArchiveFile.string('plugin.json', jsonEncode(manifest)))
    ..addFile(ArchiveFile.string('theme.json', jsonEncode(theme.toJson())));
  // 把同一份文件重复导入时，打包时间不能把它变成一个新版本。
  return ZipEncoder().encodeBytes(archive, modified: DateTime.utc(2000));
}
