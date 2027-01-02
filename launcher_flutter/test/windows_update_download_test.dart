import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/data/api/launcher_update.dart';
import 'package:whale_launcher/data/api/windows_installer.dart';
import 'package:whale_launcher/data/api/windows_update.dart';

void main() {
  late Directory downloads;
  setUp(() async {
    downloads = await Directory.systemTemp.createTemp('wg-downloads-');
    addTearDown(() => downloads.delete(recursive: true));
  });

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

  Future<void> checkFull(Future<WindowsInstaller> future) async {
    final result = (await future).file;
    expect(result.uri.pathSegments.last, full);
    expect(await result.readAsBytes(), data);
  }

  test('弹窗与下载器对 Windows 双包和仅带运行库标识的旧清单选包一致', () async {
    final dir = await runtime();
    for (final release in [
      update,
      LauncherUpdate('4.6.3.1', 1, '', '', 28, hash),
      LauncherUpdate.fromFeed(
          jsonEncode({
            'platform': 'windows',
            'latest': '4.6.3.1',
            'tag': 'windows-v4.6.3.1',
            'files': [full, slim],
            'runtime_id': hash,
            'packages': {
              'slim': {'name': slim, 'bytes': small.length, 'sha256': slimHash},
              'full': {'name': full, 'bytes': data.length, 'sha256': hash}
            }
          }),
          'windows')!,
    ]) {
      expect(await release.preferSlim(dir.path), isTrue);
    }
    for (final marker in [slimHash, '\uFEFF$hash', '$hash\r\n']) {
      await File('${dir.path}/runtime/runtime-id.txt').writeAsString(marker);
      expect(await update.preferSlim(dir.path), isFalse);
    }
  });

  test('Python 标准库与随包文件清单不符时先选完整包，避免精简安装器拒装', () async {
    final dir = await runtime();
    await File('${dir.path}/runtime/files.sha256.json')
        .writeAsString(jsonEncode({'python/python312.zip': slimHash}));
    final client = MockClient((r) async {
      if (r.url.path.endsWith('.txt')) return http.Response(sums, 200);
      expect(r.url.path, endsWith(full));
      return http.Response.bytes(data, 200);
    });
    await checkFull(WindowsUpdate(update, client, downloads: downloads)
        .download((_) {}, root: dir.path));
  });

  test('再次更新沿用已校验的安装包，不重复请求安装包正文', () async {
    var requests = 0;
    final client = MockClient((r) async {
      if (r.url.path.endsWith('.txt')) return http.Response(sums, 200);
      requests++;
      return http.Response.bytes(data, 200);
    });
    final first = await WindowsUpdate(update, client, downloads: downloads)
        .download((_) {});
    final second = await WindowsUpdate(update, client, downloads: downloads)
        .download((_) {});
    expect(first.file.parent.path, downloads.path);
    expect(second.file.path, first.file.path);
    expect(requests, 1);
  });

  test('下载目录同名文件校验失败时保留原件，旧清单也能复用新文件', () async {
    final other = File('${downloads.path}/$full');
    await other.writeAsBytes(List.filled(data.length, 1));
    var requests = 0;
    final client = MockClient((r) async {
      if (r.url.path.endsWith('.txt')) return http.Response(sums, 200);
      expect(r.url.host, 'ghproxy.net');
      expect(r.headers['range'], isNull);
      requests++;
      return http.Response.bytes(data, 200);
    });
    final first = await WindowsUpdate(update, client,
            downloads: downloads, source: UpdateSource.net, accelerate: false)
        .download((_) {});
    expect(first.file.path, isNot(other.path));
    expect(await other.readAsBytes(), List.filled(data.length, 1));
    final legacy = await WindowsUpdate(
            const LauncherUpdate('4.6.3.1', 1, ''), client,
            downloads: downloads)
        .download((_) {});
    expect(legacy.file.path, first.file.path);
    expect(requests, 1);
    expect(downloads.listSync(), hasLength(2));
  });

  test('即使已有本地副本，官方校验值不一致也不允许安装', () async {
    await File('${downloads.path}/$full').writeAsBytes(data);
    final client = MockClient((r) async {
      expect(r.url.host, 'github.com');
      expect(r.url.path, endsWith('SHA256SUMS.txt'));
      return http.Response('$slimHash  $full', 200);
    });
    await expectLater(
        WindowsUpdate(update, client, downloads: downloads).download((_) {}),
        throwsFormatException);
  });

  for (final mode in ['bad range', 'cancel', 'disabled', 'ignore', 'legacy']) {
    test('手动指定镜像，分片与单连接不混写：$mode', () async {
      final bytes = Uint8List(8 * 1024 * 1024 + 1)..last = 23;
      final digest = sha256.convert(bytes).toString();
      final release = LauncherUpdate(
          '4.6.3.1', 1, '', '', 28, hash, 'windows', full, {
        if (mode != 'legacy') 'full': ReleasePackage(full, bytes.length, digest)
      });
      var segments = 0, singles = 0, probes = 0;
      var cancelled = false;
      final client = MockClient((r) async {
        if (r.url.path.endsWith('.txt')) {
          expect(r.url.host, 'github.com');
          return http.Response('$digest  $full', 200);
        }
        expect(r.url.host, 'gh-proxy.com');
        final range = r.headers['range'];
        if (range == null) {
          singles++;
          return http.Response.bytes(bytes, 200);
        }
        final parts = range.substring(6).split('-').map(int.parse).toList();
        final start = parts.first, end = parts.last;
        if (end == 262143) {
          probes++;
          if (mode == 'ignore') return http.Response.bytes(bytes, 200);
        } else {
          segments++;
          if (mode == 'cancel') cancelled = true;
          if (mode == 'bad range' && end == bytes.length - 1) {
            return http.Response.bytes([0], 206,
                headers: {'content-range': 'bytes 0-0/1'});
          }
        }
        return http.Response.bytes(
            Uint8List.sublistView(bytes, start, end + 1), 206,
            headers: {'content-range': 'bytes $start-$end/${bytes.length}'});
      });
      final result = WindowsUpdate(release, client,
              downloads: downloads,
              source: UpdateSource.proxy,
              cancelled: () => cancelled,
              accelerate: mode != 'disabled')
          .download((_) {});
      if (mode == 'cancel') {
        await expectLater(
            result,
            throwsA(isA<FormatException>()
                .having((e) => e.message, 'message', contains('取消'))));
        expect(downloads.listSync(), isEmpty);
      } else {
        final file = (await result).file;
        expect((await sha256.bind(file.openRead()).first).toString(), digest);
        expect(downloads.listSync(), hasLength(1));
      }
      expect(probes, mode == 'disabled' ? 0 : 1);
      expect(segments > 0, ['cancel', 'bad range', 'legacy'].contains(mode));
      expect(singles, mode == 'cancel' || mode == 'legacy' ? 0 : 1);
    });
  }

  test('自动测速排除错误源，最快的有效镜像在回环 HTTP 上并发 32 路并按序组装', () async {
    final bytes = Uint8List(32 * 1024 * 1024 + 19);
    for (var i = 0; i < bytes.length; i += 4096) {
      bytes[i] = i ~/ 4096 % 251;
    }
    final digest = sha256.convert(bytes).toString();
    final release = LauncherUpdate('4.6.3.1', 1, '', '', 28, hash, 'windows',
        full, {'full': ReleasePackage(full, bytes.length, digest)});
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final transport = http.Client();
    addTearDown(transport.close);
    // 只替换目标地址，保留真实的 HTTP 客户端、流、重定向和取消语义。
    final client = MockClient.streaming((req, _) {
      final local = Uri.http('127.0.0.1:${server.port}',
          '/${req.url.host}/${req.url.pathSegments.last}');
      return transport.send(http.AbortableRequest('GET', local,
          abortTrigger: (req as http.AbortableRequest).abortTrigger)
        ..headers.addAll(req.headers));
    });
    final probes = <String>{};
    final starts = <int>{};
    final simultaneous = Completer<void>();
    server.listen((req) async {
      final host = req.uri.pathSegments.first;
      final response = req.response;
      if (req.uri.path.endsWith('.txt')) {
        expect(host, 'github.com');
        response.write('$digest  $full');
        await response.close();
        return;
      }
      final range = RegExp(r'^bytes=(\d+)-(\d+)$')
          .firstMatch(req.headers.value('range') ?? '');
      if (range == null) {
        response.statusCode = 400;
        await response.close();
        return;
      }
      final start = int.parse(range[1]!);
      final end = int.parse(range[2]!);
      if (end < 256 * 1024) {
        probes.add(host);
        if (host == 'gh-proxy.com') {
          response.statusCode = 206;
          response.headers.set('content-range', 'bytes 1-1/2');
          response.add([1]);
          await response.close();
          return;
        }
        if (host != 'ghfast.top') {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      } else if (req.uri.path.endsWith(full)) {
        await response.redirect(Uri.parse('/$host/asset'));
        return;
      } else {
        expect(host, 'ghfast.top');
        starts.add(start);
        if (starts.length == 32) simultaneous.complete();
        // 不先放行首个分片，避免把串行请求误判为并发。
        await simultaneous.future.timeout(const Duration(seconds: 5));
        if (start == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
      }
      response.statusCode = 206;
      response.headers
          .set('content-range', 'bytes $start-$end/${bytes.length}');
      response.contentLength = end - start + 1;
      response.add(Uint8List.sublistView(bytes, start, end + 1));
      await response.close();
    });
    final setup = await WindowsUpdate(release, client, downloads: downloads)
        .download((_) {});
    expect(probes, {'github.com', 'gh-proxy.com', 'ghproxy.net', 'ghfast.top'});
    expect(starts, hasLength(32));
    expect((await sha256.bind(setup.file.openRead()).first).toString(), digest);
  });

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
      final file = await WindowsUpdate(update, client, downloads: downloads)
          .download((_) {}, root: dir.path);
      expect(requested, [reuse ? slim : full]);
      expect(await file.file.readAsBytes(), reuse ? small : data);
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
    await checkFull(WindowsUpdate(legacy, client, downloads: downloads)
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
    await checkFull(WindowsUpdate(update, client, downloads: downloads)
        .download(events.add, root: dir.path));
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
      await checkFull(
          WindowsUpdate(update, client, downloads: downloads).download((_) {}));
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
          WindowsUpdate(update, client, downloads: downloads).download((_) {}),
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
        WindowsUpdate(update, client, downloads: downloads).download((_) {}),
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
        WindowsUpdate(update, client,
                downloads: downloads, cancelled: () => stopped)
            .download((_) {},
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
        WindowsUpdate(update, client, downloads: downloads, log: log.add)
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
        WindowsUpdate(update, client, downloads: downloads).download((_) {}),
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
    await checkFull(
        WindowsUpdate(update, client, downloads: downloads).download((_) {}));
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
    await checkFull(
        WindowsUpdate(update, client, downloads: downloads).download((_) {}));
    expect(reads, 2);
  });

  test('missing official checksums never send a request to a mirror', () async {
    final client = MockClient((r) async {
      expect(r.url.host, 'github.com');
      expect(r.url.path, endsWith('/SHA256SUMS.txt'));
      return http.Response('', 404);
    });
    await expectLater(
        WindowsUpdate(update, client, downloads: downloads).download((_) {}),
        throwsA(isA<FormatException>()
            .having((e) => e.message, 'reason', contains('官方校验清单'))));
  });
}
