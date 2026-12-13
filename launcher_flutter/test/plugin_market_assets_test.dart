import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/ui/widgets/plugin_readme_view.dart';
import 'support/market_fixtures.dart';

void main() {
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('market-assets-');
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });
  final text = Uint8List.fromList(utf8.encode('# README'));
  PluginCatalogEntry entry() {
    final base = marketEntry('readme-test');
    final asset = PluginDisplayAsset(
        path: 'plugins/readme-test/README.md',
        sha256: sha256.convert(text).toString(),
        bytes: text.length);
    return PluginCatalogEntry(
        manifest: base.manifest,
        manifestSha256: '',
        packagePath: '',
        downloadUrl: '',
        packageSha256: '',
        packageBytes: 1,
        updatedAt: '',
        readme: asset,
        discussionIssue: 0,
        images: [
          PluginDisplayAsset(
              path: 'plugins/readme-test/preview.png',
              sha256: asset.sha256,
              bytes: asset.bytes)
        ]);
  }

  test(
      'README deduplicates concurrent reads and restores verified disk cache offline',
      () async {
    var requests = 0;
    final service = PluginMarketService(
        rootDirectory: root.path,
        client: MockClient((request) async {
          requests++;
          return http.Response.bytes(text, 200);
        }));
    await Future.wait(
        [service.fetchReadme(entry()), service.fetchReadme(entry())]);
    expect(requests, 1);
    service.close();
    final offline = PluginMarketService(
        rootDirectory: root.path,
        client: MockClient((request) async {
          fail('Verified cache should not access network');
        }));
    try {
      expect(await offline.fetchReadme(entry()), text);
    } finally {
      offline.close();
    }
  });
  test(
      'image declarations prevent external and traversal requests and cache valid resources',
      () async {
    var requests = 0;
    final service = PluginMarketService(
        rootDirectory: root.path,
        client: MockClient((request) async {
          requests++;
          return http.Response.bytes(text, 200);
        }));
    try {
      for (final source in [
        'https://example.com/x.png',
        '../preview.png',
        'missing.png',
        'file:///tmp/x.png'
      ]) {
        await expectLater(service.fetchReadmeImage(entry(), source),
            throwsA(isA<PluginMarketException>()));
      }
      expect(requests, 0);
      await Future.wait([
        service.fetchReadmeImage(entry(), 'preview.png'),
        service.fetchReadmeImage(entry(), 'preview.png')
      ]);
      expect(requests, 1);
    } finally {
      service.close();
    }
  });
  test('failed digest is not cached and the next request can retry', () async {
    var bad = true;
    final service = PluginMarketService(
        rootDirectory: root.path,
        client: MockClient((request) async =>
            http.Response.bytes(bad ? utf8.encode('tampered') : text, 200)));
    try {
      await expectLater(
          service.fetchReadme(entry()), throwsA(isA<PluginMarketException>()));
      bad = false;
      expect(await service.fetchReadme(entry()), text);
      await expectLater(service.fetchReadme(entry(), limit: 1),
          throwsA(isA<PluginMarketException>()));
    } finally {
      service.close();
    }
  });
  test(
      'official registration accepts trusted fixtures and rejects edited metadata',
      () async {
    final rows = jsonDecode(
        await File('test/fixtures/official-market-entries.json')
            .readAsString()) as List;
    expect(rows, hasLength(2));
    for (final row in rows) {
      expect(PluginCatalogEntry.tryParse(row)!.isOfficial, true);
      final altered = jsonDecode(jsonEncode(row)) as Map<String, dynamic>;
      (altered['manifest'] as Map)['name'] = '伪造官方';
      expect(PluginCatalogEntry.tryParse(altered)!.isOfficial, false);
    }
  });
  test('README links use the same HTTPS boundary as WPF', () {
    expect(isPluginReadmeLinkAllowed('https://github.com/Muzi0336/WG-plugins'),
        true);
    for (final value in [
      'http://example.com',
      'file:///a',
      'javascript:alert(1)',
      'https://user@example.com',
      'https://example.com:8080'
    ]) {
      expect(isPluginReadmeLinkAllowed(value), false);
    }
  });
}
