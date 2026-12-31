import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

Uint8List themeZip(String version,
    {String id = 'rollback-theme', String name = 'Rollback'}) {
  final manifest = {
    'format': 'whale-plugin/1',
    'kind': 'theme',
    'id': id,
    'name': name,
    'author': 'Test',
    'version': version,
    'minAppVersion': '4.9.0',
    'description': 'Theme',
    'entry': 'theme.json',
    'runtime': 'theme-runtime',
  };
  final theme = {
    'schema': 1,
    'id': id,
    'name': name,
    'version': version,
    'ui': {
      'layout': 'full',
      'engine': 'html',
      'entry': 'ui/index.html',
      'fallback': 'native',
      'assets': ['ui/style.css']
    }
  };
  final archive = Archive()
    ..addFile(ArchiveFile.string('plugin.json', jsonEncode(manifest)))
    ..addFile(ArchiveFile.string('theme.json', jsonEncode(theme)))
    ..addFile(ArchiveFile.string(
        'ui/index.html', '<html><body>$version</body></html>'))
    ..addFile(ArchiveFile.string('ui/style.css', '/* $version */'));
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}
