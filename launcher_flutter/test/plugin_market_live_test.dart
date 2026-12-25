import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/plugins/official_plugin_records.dart';

void main() {
  test(
    'loads the live WG-plugins v5 catalog',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'whale-plugin-live-read-only-',
      );
      final service = PluginMarketService(rootDirectory: directory.path);
      try {
        final entries = await service.catalog(force: true);
        expect(entries, isNotEmpty);
        expect(entries.length, greaterThanOrEqualTo(20));
        expect(entries.every((entry) => entry.manifest.isTheme || (entry.level != null && entry.level! >= 1 && entry.level! <= 4)), isTrue);
        for (final record in officialPluginRecords) {
          final entry = entries.where((value) => value.id == record['id']);
          expect(entry, hasLength(1));
          expect(entry.single.isOfficial, isTrue);
        }
        final withDiscussion = entries.where((entry) => entry.discussionIssue > 0);
        expect(withDiscussion, isNotEmpty);
        final documented = entries.where((entry) => entry.readme != null);
        expect(documented, isNotEmpty);
        final readmeEntry = documented.first;
        expect(await service.fetchReadme(readmeEntry), isNotEmpty);
        if (readmeEntry.images.isNotEmpty) {
          expect(await service.fetchReadmeImage(
              readmeEntry, readmeEntry.images.first.path), isNotEmpty);
        }
        expect(await service.listInstalled(), isEmpty);
      } finally {
        service.close();
        if (await directory.exists()) await directory.delete(recursive: true);
      }
    },
    skip: Platform.environment['WHALE_LIVE_MARKET'] != '1',
  );
}
