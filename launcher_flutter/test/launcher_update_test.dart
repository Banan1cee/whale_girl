import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/data/api/windows_update.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_update.dart';
import 'package:whale_launcher/data/api/launcher_update_policy.dart';
import 'package:whale_launcher/data/api/remote_feed.dart';

import 'support/windows_update_http.dart';

void main() {
  late Directory downloads;
  setUp(() async {
    downloads = await Directory.systemTemp.createTemp('wg-downloads-');
    addTearDown(() => downloads.delete(recursive: true));
  });

  test('精确强制名单、熔断、旧清单时间和跨代策略互不串用', () {
    LauncherUpdate parse(Map<String, dynamic> fields) => LauncherUpdate.parse(
        jsonEncode({'latest': '4.6.4', 'epoch': 1, ...fields}))!;
    final exact = parse({
      'force_versions': ['4.6.1'],
      'force': false
    });
    expect(exact.evaluate('4.6.1.0', 1).policy, LauncherUpdatePolicy.force);
    expect(exact.evaluate('4.6.1.1', 1).policy, LauncherUpdatePolicy.notify);
    expect(exact.evaluate('4.6.4', 1).policy, LauncherUpdatePolicy.none);
    expect(exact.evaluate('4.6.5', 1).policy, LauncherUpdatePolicy.none);
    expect(exact.evaluate('', 1).policy, LauncherUpdatePolicy.none);
    for (final bad in [
      null,
      <String>[],
      '4.6.1',
      [123],
      ['4.6.1', 'bad'],
      List.filled(257, '4.6.1')
    ]) {
      expect(
          parse({'force': true, 'force_versions': bad})
              .evaluate('4.6.1', 1)
              .policy,
          LauncherUpdatePolicy.notify);
    }
    final kill = parse({'force_versions': <String>[], 'kill_below': '4.6.2'});
    expect(kill.evaluate('4.6.1', 1).policy, LauncherUpdatePolicy.kill);
    expect(kill.evaluate('4.6.2', 1).policy, LauncherUpdatePolicy.notify);
    expect(parse({'kill_below': '4.17'}).evaluate('4.6.1', 1).policy,
        LauncherUpdatePolicy.notify);
    final old = parse({'force': true, 'force_from': '4.6.1'});
    expect(old.evaluate('4.6.0', 1).policy, LauncherUpdatePolicy.notify);
    expect(old.evaluate('4.6.1', 1).policy, LauncherUpdatePolicy.force);
    final clock =
        parse({'released_at': '2026-01-01T00:00:00Z', 'force_after_hours': 2});
    expect(
        clock
            .evaluate('4.6.1', 1, now: DateTime.utc(2026, 1, 1, 1, 59, 59))
            .policy,
        LauncherUpdatePolicy.notify);
    expect(clock.evaluate('4.6.1', 1, now: DateTime.utc(2026, 1, 1, 2)).policy,
        LauncherUpdatePolicy.force);
    expect(parse({'released_at': 'bad'}).evaluate('4.6.1', 1).policy,
        LauncherUpdatePolicy.notify);
    final next = parse({'epoch': 2, 'kill_below': '4.6.3', 'force': true});
    expect(next.evaluate('4.6.1', 1).policy, LauncherUpdatePolicy.notify);
    expect(next.evaluate('4.6.1', 3).hasUpdate, isFalse);
  });

  const release = LauncherUpdate('4.4.1', 1, '摘要');
  const name = 'whale-girl-4.4.1-setup.exe';
  final bytes = utf8.encode('fake installer' * 32);
  final hash = sha256.convert(bytes).toString();

  test('Windows hotfix uses the restored repository for checksum and setup',
      () async {
    const base = 'https://github.com/Banan1cee/whale_girl/releases';
    const file = 'whale-girl-4.6.3.1-setup.exe';
    const tag = 'windows-v4.6.3.1';
    final update = LauncherUpdate.parse(jsonEncode({
      'brand_latest': '4.6.3.1',
      'target': '4.6.3.1',
      'epoch': 1,
      'manifest_version': 28,
      'packages': {
        'full': {'name': file, 'bytes': bytes.length, 'sha256': hash},
      },
    }))!;
    expect(update.newerThan('4.6.3', 1), isTrue);
    expect(update.newerThan('4.6.3.1', 1), isFalse);
    expect(update.newerThan('4.6.4', 1), isFalse);
    expect(update.releasePage, '$base/tag/$tag');
    expect(update.downloadUrl, '$base/download/$tag/$file');
    final requests = <String>[];
    final client = MockClient((req) async {
      requests.add(req.url.toString());
      return req.url.path.endsWith('SHA256SUMS.txt')
          ? http.Response('$hash  $file', 200)
          : rangeResponse(req, bytes);
    });
    final setup = await WindowsUpdate(update, client, downloads: downloads)
        .download((_) {});
    expect(requests.first, '$base/download/$tag/SHA256SUMS.txt');
    expect(
        requests.skip(1), everyElement(endsWith('$base/download/$tag/$file')));
    expect(requests, hasLength(1 + downloadHosts.length + 32));
    expect(await setup.file.readAsBytes(), bytes);
  });

  test('platform tags and file names must match the running client', () {
    for (final entry in {
      'windows': 'whale-girl-1.2.3-setup.exe',
      'linux': 'whale-linux-desktop-1.2.3.tar.gz',
      'docker': 'whale-docker-1.2.3.tar.gz',
      'macos': 'whale-macos-1.2.3.dmg',
      'android': 'whale-android-1.2.3.apk'
    }.entries) {
      final feed = {
        'platform': entry.key,
        'latest': '1.2.3',
        'tag': '${entry.key}-v1.2.3',
        'files': [entry.value],
        'packages': {
          'full': {'name': entry.value, 'bytes': 123, 'sha256': hash},
          'slim': {'name': 'other.apk', 'bytes': 12, 'sha256': hash}
        }
      };
      final update = LauncherUpdate.fromFeed(jsonEncode(feed), entry.key)!;
      expect(update.packages.keys, ['full']);
      expect(update.packages['full']!.bytes, 123);
      expect(
          update.downloadUrl, endsWith('/${entry.key}-v1.2.3/${entry.value}'));
      expect(
          LauncherUpdate.fromFeed(
              jsonEncode({
                ...feed,
                'files': ['other']
              }),
              entry.key),
          isNull);
      expect(
          LauncherUpdate.fromFeed(
              jsonEncode({...feed, 'tag': 'v1.2.3'}), entry.key),
          isNull);
    }
    expect(
        LauncherUpdate.parse('{"platform":"docker","latest":"9.9.9"}'), isNull);
  });

  test(
      'reuse only matching runtime, fall back on missing hashes or damaged files',
      () async {
    final root = await Directory.systemTemp.createTemp('whale-runtime-');
    addTearDown(() => root.delete(recursive: true));
    Future<void> write(String path, String value) async {
      final file = File('${root.path}/runtime/$path');
      await file.create(recursive: true);
      await file.writeAsString(value);
    }

    await write('runtime-id.txt', hash);
    await write(
        'manifest.json',
        jsonEncode({
          'node': {'sha256': hash},
          'python': {'sha256': hash}
        }));
    for (final path in [
      'node.exe',
      'python/python.exe',
      'python/python312.zip',
      'python/Lib/site-packages/wechatauto/__init__.py'
    ]) {
      await write(path, 'fake installer' * 32);
    }
    const slim = 'whale-girl-4.4.1-slim.exe';
    final update = LauncherUpdate('4.4.1', 1, '', '', 0, hash);
    var serial = 0;
    Future<String> download(bool includeSlim,
        {bool forceFull = false, int? size}) async {
      final client = MockClient((req) async => req.url.path.endsWith('.txt')
          ? http.Response(
              includeSlim ? '$hash  $name\n$hash  $slim' : '$hash  $name', 200)
          : rangeResponse(req, bytes));
      final installer = await WindowsUpdate(
              size == null
                  ? update
                  : LauncherUpdate('4.4.1', 1, '', '', 0, hash, 'windows', '',
                      {'slim': ReleasePackage(slim, size, hash)}),
              client,
              downloads: Directory('${downloads.path}/${serial++}'))
          .download((_) {}, root: root.path, forceFull: forceFull);
      return installer.file.uri.pathSegments.last;
    }

    expect(await download(true), slim);
    expect(await download(false), name);
    expect(await download(true, forceFull: true), name);
    expect(await download(true, size: bytes.length), slim);
    await expectLater(
        download(true, size: bytes.length + 1), throwsFormatException);
    await write('node.exe', 'damaged');
    expect(await download(true), name);
  });

  test('only verified bytes from a pinned version may be installed', () async {
    final client = MockClient((request) async {
      expect(request.url.path, contains('/download/windows-v4.4.1/'));
      if (request.url.path.endsWith('SHA256SUMS.txt')) {
        expect(request.url.host, 'github.com');
        return http.Response('$hash  $name', 200);
      }
      if (request.url.host == 'github.com') {
        return http.Response('corrupt', 200);
      }
      return rangeResponse(request, bytes);
    });
    final setup = await WindowsUpdate(release, client, downloads: downloads)
        .download((_) {});
    expect(await setup.file.readAsBytes(), bytes);
  });

  test('未声明 Content-Length 时按分片总长报告进度', () async {
    final messages = <String>[];
    final client = MockClient.streaming((request, body) async {
      if (request.url.path.endsWith('.txt')) {
        return http.StreamedResponse(
            Stream.value(utf8.encode('$hash  $name')), 200);
      }
      final part = rangeResponse(request, bytes);
      return http.StreamedResponse(Stream.value(part.bodyBytes), 206,
          headers: {'content-range': part.headers['content-range']!});
    });
    addTearDown(client.close);
    await WindowsUpdate(release, client, downloads: downloads)
        .download(messages.add);
    expect(messages.any((m) => m.contains('自动测速')), isTrue);
    expect(messages.any((m) => m.contains('100%') && m.contains('32 路并发')),
        isTrue);
  });

  test('mismatched, conflicting and missing checksums fail closed', () async {
    expect(WindowsUpdate.checksum('$hash  other.exe', name), isNull);
    final other = sha256.convert([0]).toString();
    expect(WindowsUpdate.checksum('$hash  $name\n$other  $name', name), isNull);
    final client = MockClient((req) async => http.Response(
        req.url.path.endsWith('.txt') ? '$hash  $name' : 'broken', 200));
    await expectLater(
        WindowsUpdate(release, client, downloads: downloads).download((_) {}),
        throwsFormatException);
  });

  test('popup keeps summary and details separate', () {
    final parsed = LauncherUpdate.parse(
        '{"latest":"4.4.1","manifest_version":24,"release_notes":"摘要","release_details":"详细修复"}')!;
    expect(parsed.notes, '摘要');
    expect(parsed.details, '详细修复');
    expect(parsed.manifestVersion, 24);
  });
  test('first valid result wins even when another mirror never responds',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      if (request.uri.path == '/slow') return;
      request.response.write(
          request.uri.path == '/ok' ? '{"latest":"4.10.0","epoch":1}' : 'bad');
      await request.response.close();
    });
    final result = await firstValidFeed(['$base/slow', '$base/bad', '$base/ok'],
            LauncherUpdate.parse, const Duration(seconds: 4))
        .timeout(const Duration(seconds: 1));
    expect(result!.newerThan('4.9.9', 1), true);
    expect(result.newerThan('4.10.0.1', 1), false);
    expect(result.newerThan('4.0.0', 2), false);
    expect(
        await firstValidFeed(
            ['$base/bad'], LauncherUpdate.parse, const Duration(seconds: 1)),
        isNull);
  });
  test('the highest manifest version wins regardless of response order',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      if (request.uri.path == '/release') {
        await Future<void>.delayed(const Duration(milliseconds: 90));
        request.response
            .write('{"latest":"4.2.2","manifest_version":22,"epoch":1}');
      } else if (request.uri.path == '/main') {
        request.response
            .write('{"latest":"4.5.0","manifest_version":24,"epoch":1}');
      } else {
        request.response.statusCode = 503;
      }
      await request.response.close();
    });
    final current =
        await LauncherUpdate.fetch(sources: ['$base/release', '$base/main']);
    expect(current?.version, '4.5.0');
    final fallback =
        await LauncherUpdate.fetch(sources: ['$base/down', '$base/main']);
    expect(fallback?.version, '4.5.0');
  });
  test('a missing latest asset cannot hide a newer pinned Windows release',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    var pinned = '4.6.3.1';
    var serial = 28;
    final requests = <String>[];
    server.listen((request) async {
      requests.add(request.uri.path);
      switch (request.uri.path) {
        case '/main':
          request.response.write('{"latest":"4.6.3","manifest_version":27}');
        case '/feed':
          request.response.write(jsonEncode({
            'platform': 'windows',
            'latest': '4.6.3.1',
            'tag': 'windows-v4.6.3.1',
            'files': ['whale-girl-4.6.3.1-setup.exe'],
          }));
        case '/download/windows-v4.6.3.1/release-manifest.json':
          request.response.write(jsonEncode({
            'latest': pinned,
            'manifest_version': serial,
            'epoch': 1,
          }));
        default:
          request.response.statusCode = 404;
      }
      await request.response.close();
    });
    Future<LauncherUpdate?> check() => LauncherUpdate.fetch(
          sources: ['$base/missing', '$base/main'],
          windowsFeed: '$base/feed',
          releaseBase: base,
        );
    final update = await check();
    expect(update?.version, '4.6.3.1');
    expect(update?.manifestVersion, 28);
    expect(
        requests, contains('/download/windows-v4.6.3.1/release-manifest.json'));
    pinned = '4.6.5';
    expect((await check())?.version, '4.6.3');
    pinned = '4.6.3.1';
    serial = 26;
    expect((await check())?.version, '4.6.3');
    expect(
        (await LauncherUpdate.fetch(
                sources: ['$base/main'],
                windowsFeed: '$base/down',
                releaseBase: base))
            ?.version,
        '4.6.3');
  });

  test('update track and selected target must match', () {
    expect(LauncherUpdate.parse('{"latest":"9.1","target":"4.2"}'), isNull);
    expect(LauncherUpdate.parse('{"latest":"4.5","channel":"dev"}'), isNull);
    expect(LauncherUpdate.parse('{"latest":"4.5","manifest_version":"24"}'),
        isNull);
    final value = LauncherUpdate.parse(
        '{"latest":"9.1","brand_latest":"4.2.1","epoch":2,"target":"4.2.1"}')!;
    expect(value.newerThan('4.4.0', 1), true);
    expect(value.newerThan('4.4.0', 2), false);
  });
}
