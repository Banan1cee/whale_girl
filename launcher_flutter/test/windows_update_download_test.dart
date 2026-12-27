import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/data/api/launcher_update.dart';
import 'package:whale_launcher/data/api/windows_update.dart';

void main() {
  const full = 'whale-girl-4.6.3.1-setup.exe';
  const slim = 'whale-girl-4.6.3.1-slim.exe';
  final data = utf8.encode('full installer');
  final small = utf8.encode('slim installer');
  final hash = sha256.convert(data).toString();
  final slimHash = sha256.convert(small).toString();
  final sums = '$hash  $full\n$slimHash  $slim';
  final update =
      LauncherUpdate('4.6.3.1', 1, '', '', 28, hash, 'windows', full, {
    'full': ReleasePackage(full, data.length, hash),
    'slim': ReleasePackage(slim, small.length, slimHash),
  });

  Future<Directory> runtime() async {
    final root = await Directory.systemTemp.createTemp('wg-fake-runtime-');
    addTearDown(() => root.delete(recursive: true));
    for (final item in [
      'node.exe',
      'python/python.exe',
      'python/python312.zip',
      'python/Lib/site-packages/wechatauto/__init__.py',
      'manifest.json',
      'runtime-id.txt'
    ]) {
      final file = File('${root.path}/runtime/$item');
      await file.create(recursive: true);
      if (item == 'manifest.json') {
        await file.writeAsString(jsonEncode({
          'node': {'sha256': hash},
          'python': {'sha256': hash}
        }));
      } else if (item == 'runtime-id.txt') {
        await file.writeAsString(hash);
      } else {
        await file.writeAsBytes(data);
      }
    }
    return root;
  }

  Future<void> checkFull(Future<File> future) async {
    final result = await future;
    addTearDown(() => result.parent.delete(recursive: true));
    expect(result.uri.pathSegments.last, full);
    expect(await result.readAsBytes(), data);
  }

  for (final scenario in [
    'legacy',
    'valid',
    'missing file',
    'changed file',
    'missing hash',
    'invalid metadata',
    'wrong path',
  ]) {
    test('runtime reuse checks FFmpeg before choosing a download: $scenario',
        () async {
      final dir = await runtime();
      const fixedPath = 'runtime/ffmpeg/bin/ffmpeg.exe';
      if (scenario != 'legacy') {
        final manifest = File('${dir.path}/runtime/manifest.json');
        final metadata = jsonDecode(await manifest.readAsString()) as Map;
        final binary = utf8.encode('mock FFmpeg');
        metadata['ffmpeg'] = scenario == 'invalid metadata'
            ? null
            : {
                'path':
                    scenario == 'wrong path' ? 'runtime/node.exe' : fixedPath,
                if (scenario != 'missing hash')
                  'sha256': sha256.convert(binary).toString(),
              };
        await manifest.writeAsString(jsonEncode(metadata));
        if (scenario != 'missing file') {
          final exe =
              await File('${dir.path}/$fixedPath').create(recursive: true);
          await exe.writeAsBytes(scenario == 'changed file' ? small : binary);
        }
      }
      final reuse = scenario == 'legacy' || scenario == 'valid';
      final requested = <String>[];
      final client = MockClient((request) async {
        if (request.url.path.endsWith('.txt')) return http.Response(sums, 200);
        final filename = request.url.pathSegments.last;
        requested.add(filename);
        return http.Response.bytes(filename == slim ? small : data, 200);
      });
      final file =
          await WindowsUpdate(update, client).download((_) {}, root: dir.path);
      addTearDown(() => file.parent.delete(recursive: true));
      expect(requested, [reuse ? slim : full]);
      expect(await file.readAsBytes(), reuse ? small : data);
    });
  }

  test(
      'legacy metadata without package sizes can switch using the official digest',
      () async {
    final dir = await runtime();
    final legacy =
        LauncherUpdate('4.6.3.1', 1, '', '', 28, hash, 'windows', full);
    final client = MockClient((request) async {
      if (request.url.path.endsWith('.txt')) return http.Response(sums, 200);
      if (request.url.path.endsWith(slim)) return http.Response('', 503);
      expect(request.url.path, endsWith(full));
      return http.Response.bytes(data, 200);
    });
    var switched = 0;
    await checkFull(WindowsUpdate(legacy, client)
        .download((_) {}, root: dir.path, onFallback: () => switched++));
    expect(switched, 1);
  });

  test('network failure on slim switches to the verified full package',
      () async {
    final dir = await runtime();
    final attempts = <String>[];
    final client = MockClient((r) async {
      if (r.url.path.endsWith('.txt')) {
        expect(r.url.host, 'github.com');
        return http.Response(sums, 200);
      }
      attempts.add(r.url.host);
      if (r.url.path.endsWith(slim)) return http.Response('', 503);
      expect(r.url.path, endsWith(full));
      expect(r.headers['range'], isNull);
      return http.Response.bytes(data, 200);
    });
    final events = <String>[];
    await checkFull(
        WindowsUpdate(update, client).download(events.add, root: dir.path));
    expect(attempts.length, inInclusiveRange(3, 7));
    expect(events.any((event) => event.contains('完整包')), isTrue);
  });

  for (final mode in ['resume', 'ignore range', 'bad range']) {
    test('interrupted transfer: $mode', () async {
      var n = 0;
      final client = MockClient.streaming((r, body) async {
        if (r.url.path.endsWith('.txt')) {
          return http.StreamedResponse(Stream.value(utf8.encode(sums)), 200);
        }
        n++;
        if (n == 1) {
          Stream<List<int>> interrupted() async* {
            yield data.sublist(0, 5);
            throw const SocketException('connection reset');
          }

          return http.StreamedResponse(interrupted(), 200,
              contentLength: data.length);
        }
        if (n == 2) {
          expect(r.headers['range'], 'bytes=5-');
          if (mode != 'ignore range') {
            final start = mode == 'resume' ? 5 : 4;
            return http.StreamedResponse(Stream.value(data.sublist(start)), 206,
                headers: {
                  'content-range':
                      'bytes $start-${data.length - 1}/${data.length}'
                },
                contentLength: data.length - start);
          }
        } else {
          expect(r.headers['range'], isNull);
        }
        return http.StreamedResponse(Stream.value(data), 200,
            contentLength: data.length);
      });
      await checkFull(WindowsUpdate(update, client).download((_) {}));
      expect(n, mode == 'bad range' ? 3 : 2);
    });
  }

  test('HTTP 503 and timeouts are not reported as a digest mismatch', () async {
    for (final timeout in [false, true]) {
      final client = MockClient((r) async {
        if (r.url.path.endsWith('.txt')) return http.Response(sums, 200);
        if (timeout) throw TimeoutException('test');
        return http.Response('', 503);
      });
      await expectLater(
          WindowsUpdate(update, client).download((_) {}),
          throwsA(isA<FormatException>().having(
              (e) => e.message, 'reason', contains(timeout ? '超时' : '503'))));
    }
  });

  test('file errors stop without wasting bandwidth on more sources', () async {
    var attempts = 0;
    final client = MockClient((r) async {
      if (r.url.path.endsWith('.txt')) return http.Response(sums, 200);
      attempts++;
      throw const FileSystemException('denied', 'private/user/data');
    });
    await expectLater(
        WindowsUpdate(update, client).download((_) {}),
        throwsA(isA<FormatException>().having((e) => e.message, 'reason',
            allOf(contains('文件'), isNot(contains('private'))))));
    expect(attempts, 1);
  });

  test('cancel during a failed slim request stops retries and fallback',
      () async {
    final dir = await runtime();
    var stopped = false;
    var calls = 0;
    final client = MockClient((r) async {
      if (r.url.path.endsWith('.txt')) return http.Response(sums, 200);
      calls++;
      stopped = true;
      return http.Response('', 503);
    });
    await expectLater(
        WindowsUpdate(update, client, cancelled: () => stopped).download((_) {},
            root: dir.path,
            onFallback: () =>
                fail('cancelled download must not switch packages')),
        throwsA(isA<FormatException>()
            .having((e) => e.message, 'reason', contains('取消'))));
    expect(calls, 1);
  });

  test(
      'slim network failure never permits a full package with conflicting metadata',
      () async {
    final dir = await runtime();
    final log = <String>[];
    final client = MockClient((r) async {
      if (r.url.path.endsWith('.txt')) {
        expect(r.url.host, 'github.com');
        return http.Response('$slimHash  $slim\n$slimHash  $full', 200);
      }
      expect(r.url.path, endsWith(slim));
      throw http.ClientException(
          'private token', Uri.parse('https://example.com/private'));
    });
    await expectLater(
        WindowsUpdate(update, client, log: log.add)
            .download((_) {}, root: dir.path),
        throwsA(isA<FormatException>()
            .having((e) => e.message, 'reason', contains('校验清单不一致'))));
    expect(log.join(), contains('GitHub'));
    expect(log.join(), isNot(contains('private')));
  });

  test('never use an untrusted checksum or a same-length corrupt installer',
      () async {
    final client = MockClient((r) async {
      if (r.url.path.endsWith('.txt')) {
        expect(r.url.host, 'github.com');
        return http.Response(sums, 200);
      }
      return http.Response.bytes(List.filled(data.length, 0), 200);
    });
    await expectLater(
        WindowsUpdate(update, client).download((_) {}),
        throwsA(isA<FormatException>()
            .having((e) => e.message, 'reason', contains('SHA-256'))));
  });

  test('a truncated chunked response resumes with the next source', () async {
    var calls = 0;
    final client = MockClient.streaming((r, body) async {
      if (r.url.path.endsWith('.txt')) {
        return http.StreamedResponse(Stream.value(utf8.encode(sums)), 200);
      }
      calls++;
      if (calls == 1) {
        return http.StreamedResponse(Stream.value(data.sublist(0, 2)), 200);
      }
      expect(r.headers['range'], 'bytes=2-');
      if (calls == 2) throw TimeoutException('offline');
      expect(r.url.host, isNot('github.com'));
      return http.StreamedResponse(Stream.value(data.sublist(2)), 206,
          headers: {
            'content-range': 'bytes 2-${data.length - 1}/${data.length}'
          });
    });
    await checkFull(WindowsUpdate(update, client).download((_) {}));
    expect(calls, 3);
  });

  test('a transient checksum error retries the pinned Windows release',
      () async {
    var reads = 0;
    final client = MockClient((r) async {
      expect(r.url.host, 'github.com');
      expect(r.url.path, contains('/download/windows-v4.6.3.1/'));
      if (r.url.path.endsWith('.txt')) {
        reads++;
        if (reads == 1) return http.Response('', 503);
        return http.Response(sums, 200);
      }
      return http.Response.bytes(data, 200);
    });
    await checkFull(WindowsUpdate(update, client).download((_) {}));
    expect(reads, 2);
  });

  test('missing official checksums never send a request to a mirror', () async {
    final client = MockClient((r) async {
      expect(r.url.host, 'github.com');
      expect(r.url.path, endsWith('/SHA256SUMS.txt'));
      return http.Response('', 404);
    });
    await expectLater(
        WindowsUpdate(update, client).download((_) {}),
        throwsA(isA<FormatException>()
            .having((e) => e.message, 'reason', contains('官方校验清单'))));
  });
}
