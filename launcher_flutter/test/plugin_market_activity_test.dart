import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';

void main() {
  test('favorite states reject malformed, duplicate and inconsistent counts',
      () {
    for (final rows in [
      [
        {'id': 'tool', 'count': -1, 'favorited': false}
      ],
      [
        {'id': 'tool', 'count': 0, 'favorited': true}
      ],
      [
        {'id': 'tool', 'count': 1, 'favorited': false},
        {'id': 'tool', 'count': 1, 'favorited': false}
      ],
    ]) {
      expect(() => PluginMarketService.parseFavorites({'favorites': rows}),
          throwsA(isA<PluginMarketException>()));
    }
  });
  test(
      'favorite PUT uses persistent installation identity and server confirmation',
      () async {
    final root = await Directory.systemTemp.createTemp('market-activity-');
    String? key;
    final service = PluginMarketService(
        rootDirectory: root.path,
        client: MockClient((request) async {
          expect(request.headers['authorization'], startsWith('Bearer '));
          key ??= request.headers['authorization'];
          expect(request.headers['authorization'], key);
          expect(request.followRedirects, isFalse);
          final active = request.method == 'PUT';
          if (active) {
            expect(jsonDecode(request.body), {'id': 'tool', 'favorited': true});
          }
          return http.Response(
              jsonEncode({
                'favorites': [
                  {'id': 'tool', 'count': active ? 1 : 0, 'favorited': active}
                ]
              }),
              200);
        }));
    try {
      expect((await service.favorites(['tool']))['tool']!.favorited, false);
      expect((await service.setFavorite('tool', true)).favorited, true);
    } finally {
      service.close();
      await root.delete(recursive: true);
    }
  });
  test('feedback reads GitHub comments and excludes pull requests', () async {
    final service = PluginMarketService(
        rootDirectory: '.',
        client: MockClient((request) async {
          expect(request.url.host, 'api.github.com');
          return http.Response(
              jsonEncode([
                {'number': 12, 'comments': 3},
                {
                  'number': 13,
                  'comments': 9,
                  'pull_request': <String, Object?>{}
                }
              ]),
              200);
        }));
    try {
      expect(await service.feedback(), {12: 3});
    } finally {
      service.close();
    }
  });
}
