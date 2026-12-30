import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';

void main() {
  test(
      'independent persona package installs with whitelist and never copies secret fields',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('whale-persona-market-');
    final manifest = <String, dynamic>{
      'Id': 'test-persona',
      'Name': '测试人设',
      'Version': '1.0.0',
      'Author': 'Test',
      'Api': 1,
      'Kind': 'persona'
    };
    final archive = Archive()
      ..add(ArchiveFile.string('plugin.json', jsonEncode(manifest)))
      ..add(ArchiveFile.string(
          'persona.json',
          jsonEncode({
            'customPrompt': '测试提示词',
            'privateMaxChars': 4000,
            'groupMaxChars': 4000,
            'deepseek': {'apiKey': 'must-not-copy'},
          })));
    final bytes = Uint8List.fromList(ZipEncoder().encodeBytes(archive));
    final entry = PersonaCatalogEntry.parse({
      ...manifest,
      'Sha256': sha256.convert(bytes).toString(),
      'Download':
          'https://raw.githubusercontent.com/Muzi0336/WG-plugins/main/packages/test-persona-1.0.0.zip'
    });
    expect(entry, isNotNull);
    final service = PluginMarketService(
        rootDirectory: directory.path,
        client: MockClient((_) async => http.Response.bytes(bytes, 200)));
    try {
      await service.installPersona(entry!);
      expect(service.personaInstalled(entry.id), isTrue);
      final file = File('${service.pluginsRoot}/${entry.id}.persona.json');
      final stored =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      expect(stored['customPrompt'], '测试提示词');
      expect(stored['privateMaxChars'], 4000);
      expect(stored['groupMaxChars'], 4000);
      expect(stored.containsKey('deepseek'), isFalse);
      final localEntry = service.localPersona(bytes);
      expect(localEntry?.id, entry.id);
      await service.installPersonaBytes(localEntry!, bytes);
      expect((await service.installedPersonas()).single.id, entry.id);
      await service.uninstallPersona(entry.id);
      expect(service.personaInstalled(entry.id), isFalse);
    } finally {
      service.close();
      await directory.delete(recursive: true);
    }
  });
}
