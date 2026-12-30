import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';

void main() {
  final configured = Platform.environment['WHALE_MARKET_DIR'];
  final market = Directory(configured ?? '../../WG-plugins');
  final index = File('${market.path}/index-v5.json');
  if (configured == null && !index.existsSync()) {
    test('market archive integration', () {},
        skip: 'Set WHALE_MARKET_DIR to a WG-plugins checkout');
    return;
  }
  final rows = jsonDecode(index.readAsStringSync()) as List;
  final host = jsonDecode(File('../package.json').readAsStringSync()) as Map;
  final version = host['version'] as String;
  final epoch = host['updateEpoch'] as int;

  PluginMarketService service(Directory dir) => PluginMarketService(
        rootDirectory: dir.path,
        hostVersion: version,
        hostEpoch: epoch,
        client: MockClient((req) async {
          if (req.url.path.endsWith('/index-v5.json')) {
            return http.Response.bytes(await index.readAsBytes(), 200);
          }
          final match = RegExp(
                  r'/(packages/[a-z][a-z0-9-]*-[0-9]+(?:\.[0-9]+){2,3}\.zip)$')
              .firstMatch(req.url.path);
          if (match == null) return http.Response('unexpected request', 404);
          final file = File('${market.path}/${match[1]}');
          return http.Response.bytes(await file.readAsBytes(), 200);
        }),
      );

  // Legacy and withdrawn packages are immutable and use older protocols.
  test('the active market catalog parses without losing entries', () async {
    final dir = await Directory.systemTemp.createTemp('market-catalog-');
    final reader = service(dir);
    try {
      expect(rows, isNotEmpty);
      expect(reader.parseCatalog(await index.readAsBytes()),
          hasLength(rows.length));
    } finally {
      reader.close();
      await dir.delete(recursive: true);
    }
  });
  for (final row in rows) {
    final id = row['manifest']['id'] as String;
    test('market download, install and kernel permission read for $id',
        () async {
      final dir = await Directory.systemTemp.createTemp('market-integration-');
      final writer = service(dir);
      final reader = service(dir);
      try {
        final catalog = await writer.catalog(force: true);
        expect(catalog.length, rows.length);
        final entry = catalog.singleWhere((item) => item.id == id);
        final manifest = entry.manifest;
        if (!manifest.isHostCompatible(version, appEpoch: epoch)) {
          await expectLater(
              writer.downloadPackage(entry),
              throwsA(isA<PluginMarketException>()
                  .having((e) => e.code, 'code', 'app_version_incompatible')));
          expect(await reader.listInstalled(), isEmpty);
          return;
        }
        final bundle = await writer.downloadPackage(entry);
        expect(bundle.packageSha256, row['package']['sha256']);
        final installed = await writer.install(bundle);
        final reopened = (await reader.listInstalled()).single;
        expect(reopened.id, id);
        expect(reopened.bundle.entryBytes, bundle.entryBytes);
        if (!manifest.isTheme) {
          expect(installed.enabled, isFalse);
          expect(reopened.enabled, isFalse);
          Future<Object?> readGrant() async {
            final result = await Process.run('node', [
              '../tests/fixtures/read-plugin-grant.js',
              writer.dataDirectory,
              id,
            ]);
            expect(result.exitCode, 0, reason: result.stderr.toString());
            return jsonDecode(result.stdout as String);
          }

          // Isolated data roots only. No workers, plugin entrypoints or sends.
          for (final useDefaults in [true, false]) {
            final selection = useDefaults ? null : const <String>[];
            await writer.enable(
                id,
                PluginInstallPermissions(
                  fullAccessApproved: true,
                  chatAccessApproved: useDefaults,
                  approvedProviders: selection,
                  approvedCalls: selection,
                  approvedDataAccess: selection,
                ));
            expect((await reader.listInstalled()).single.enabled, isTrue);
            expect(await readGrant(), {
              'id': id,
              'packageHash': entry.packageSha256,
              'hooks': selection ?? manifest.provides.keys.toList(),
              'calls': selection ?? manifest.defaultCalls.toList(),
              'dataAccess': selection ?? manifest.dataAccess,
              'settings': await reader.readSettings(id),
            });
            await writer.disable(id);
            expect((await reader.listInstalled()).single.enabled, isFalse);
          }
          expect(await readGrant(), isNull);
        }
        await reader.uninstall(id);
        expect(await writer.listInstalled(), isEmpty);
      } finally {
        writer.close();
        reader.close();
        await dir.delete(recursive: true);
      }
    });
  }
}
