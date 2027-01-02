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

import 'support/windows_update_http.dart';

void main() {
  late Directory downloads;
  setUp(() async {
    downloads = await Directory.systemTemp.createTemp('wg-downloads-');
    addTearDown(() => downloads.delete(recursive: true));
  });

  const full = 'whale-girl-4.6.3.1-setup.exe';
  const slim = 'whale-girl-4.6.3.1-slim.exe';
  final data = utf8.encode('full installer' * 32);
  final small = utf8.encode('slim installer' * 16);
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

  test('新版只提供完整包时，即使本地运行库匹配也直接测速下载完整包', () async {
    final dir = await runtime();
    final release = LauncherUpdate('4.6.3.1', 1, '', '', 28, hash, 'windows',
        full, {'full': ReleasePackage(full, data.length, hash)});
    expect(await update.preferSlim(dir.path), isTrue);
    expect(await release.preferSlim(dir.path), isFalse);
    final probes = <String>{};
    final client = MockClient((request) async {
      if (request.url.path.endsWith('.txt')) {
        return http.Response('$hash  $full', 200);
      }
      expect(request.url.path, endsWith(full));
      if (isProbe(request)) probes.add(request.url.host);
      return rangeResponse(request, data);
    });
    await checkFull(WindowsUpdate(release, client, downloads: downloads)
        .download((_) {}, root: dir.path));
    expect(probes, downloadHosts);
  });

  test('Python 标准库与随包文件清单不符时先选完整包，避免精简安装器拒装', () async {
    final dir = await runtime();
    await File('${dir.path}/runtime/files.sha256.json')
        .writeAsString(jsonEncode({'python/python312.zip': slimHash}));
    final client = MockClient((r) async {
      if (r.url.path.endsWith('.txt')) return http.Response(sums, 200);
      expect(r.url.path, endsWith(full));
      return rangeResponse(r, data);
    });
    await checkFull(WindowsUpdate(update, client, downloads: downloads)
        .download((_) {}, root: dir.path));
  });

  test('再次更新沿用已校验的安装包，不重复请求安装包正文', () async {
    var requests = 0;
    final client = MockClient((r) async {
      if (r.url.path.endsWith('.txt')) return http.Response(sums, 200);
      requests++;
      return rangeResponse(r, data);
    });
    final first = await WindowsUpdate(update, client, downloads: downloads)
        .download((_) {});
    final second = await WindowsUpdate(update, client, downloads: downloads)
        .download((_) {});
    expect(first.file.parent.path, downloads.path);
    expect(second.file.path, first.file.path);
    expect(requests, downloadHosts.length + 4);
  });

  test('下载目录同名文件校验失败时保留原件，旧清单也能复用新文件', () async {
    final other = File('${downloads.path}/$full');
    await other.writeAsBytes(List.filled(data.length, 1));
    var requests = 0;
    final client = MockClient((r) async {
      if (r.url.path.endsWith('.txt')) return http.Response(sums, 200);
      requests++;
      return rangeResponse(r, data);
    });
    final first = await WindowsUpdate(update, client, downloads: downloads)
        .download((_) {});
    expect(first.file.path, isNot(other.path));
    expect(await other.readAsBytes(), List.filled(data.length, 1));
    final legacy = await WindowsUpdate(
            const LauncherUpdate('4.6.3.1', 1, ''), client,
            downloads: downloads)
        .download((_) {});
    expect(legacy.file.path, first.file.path);
    expect(requests, downloadHosts.length + 4);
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

  for (final mode in ['small', 'legacy', 'ignore', 'invalid', 'cancel']) {
    test('每次测速，小包从 4 路起步，禁止单连接整包下载：$mode', () async {
      final bytes = Uint8List(1024 * 1024 + 7)..last = 23;
      final digest = sha256.convert(bytes).toString();
      final release = LauncherUpdate(
          '4.6.3.1', 1, '', '', 28, hash, 'windows', full, {
        if (mode != 'legacy') 'full': ReleasePackage(full, bytes.length, digest)
      });
      final probes = <String>{};
      final segments = <String>{};
      var cancelled = false;
      final client = MockClient((r) async {
        if (r.url.path.endsWith('.txt')) {
          expect(r.url.host, 'github.com');
          return http.Response('$digest  $full', 200);
        }
        expect(r.headers['range'], isNotNull, reason: '禁止单连接整包下载');
        if (isProbe(r)) {
          probes.add(r.url.host);
          if (mode == 'ignore') return http.Response.bytes(bytes, 200);
          if (r.url.host != 'gh-proxy.com') return http.Response('', 503);
        } else {
          expect(r.url.host, 'gh-proxy.com');
          segments.add(r.headers['range']!);
          if (mode == 'cancel') cancelled = true;
          if (mode == 'invalid') {
            return http.Response.bytes([0], 206,
                headers: {'content-range': 'bytes 0-0/1'});
          }
        }
        return rangeResponse(r, bytes);
      });
      final events = <String>[];
      final result = WindowsUpdate(release, client,
          downloads: downloads,
          cancelled: () => cancelled).download(events.add);
      if (['cancel', 'invalid', 'ignore'].contains(mode)) {
        await expectLater(
            result,
            throwsA(isA<FormatException>().having((e) => e.message, 'reason',
                contains(mode == 'cancel' ? '取消' : '分片'))));
        expect(downloads.listSync(), isEmpty);
      } else {
        final file = (await result).file;
        expect((await sha256.bind(file.openRead()).first).toString(), digest);
        expect(downloads.listSync(), hasLength(1));
        expect(events.any((m) => m.contains('4 路并发')), isTrue);
      }
      expect(probes, downloadHosts);
      if (mode != 'cancel') {
        expect(segments, hasLength(mode == 'ignore' ? 0 : 4));
      }
    });
  }

  test('自动测速排除错误源，最快的镜像在回环 HTTP 上从 4 路扩容，分片无重叠', () async {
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
    final ranges = <int, int>{};
    final events = <String>[];
    var active = 0, peak = 0;
    final simultaneous = Completer<void>();
    final expanded = Completer<void>();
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
        expect(ranges.containsKey(start), isFalse);
        ranges[start] = end;
        active++;
        if (active > peak) peak = active;
        if (ranges.length == 4) simultaneous.complete();
        // 不先放行首个分片，避免把串行请求误判为并发。
        await simultaneous.future.timeout(const Duration(seconds: 5));
        if (!expanded.isCompleted && events.last.contains('8 路并发')) {
          if (active == 8) expanded.complete();
          await expanded.future.timeout(const Duration(seconds: 5));
        }
        if (start == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        active--;
      }
      response.statusCode = 206;
      response.headers
          .set('content-range', 'bytes $start-$end/${bytes.length}');
      response.contentLength = end - start + 1;
      response.add(Uint8List.sublistView(bytes, start, end + 1));
      await response.close();
    });
    final setup = await WindowsUpdate(release, client, downloads: downloads)
        .download(events.add);
    expect(probes, downloadHosts);
    final lanes = events.where((m) => m.contains('路并发'));
    expect(lanes.first, contains('4 路并发'));
    expect(lanes.any((m) => m.contains('8 路并发')), isTrue);
    expect(expanded.isCompleted, isTrue);
    expect(peak, inInclusiveRange(8, 32));
    var offset = 0;
    for (final start in ranges.keys.toList()..sort()) {
      expect(start, offset);
      offset = ranges[start]! + 1;
    }
    expect(offset, bytes.length);
    expect((await sha256.bind(setup.file.openRead()).first).toString(), digest);
  });

  for (final pressure in [
    'busy',
    'reset',
    'retry-after',
    'rate-limit',
    'interrupted'
  ]) {
    test('扩容后服务器受限时降档或换源，已完成的字节不重复计数：$pressure', () async {
      final bytes = Uint8List(12 * 1024 * 1024 + 73)..last = 42;
      final digest = sha256.convert(bytes).toString();
      final release = LauncherUpdate('4.6.3.1', 1, '', '', 28, hash, 'windows',
          full, {'full': ReleasePackage(full, bytes.length, digest)});
      final lanes = <int>[];
      final requests = <String, List<String>>{};
      final switched = pressure == 'rate-limit' || pressure == 'retry-after';
      String? interrupted, missing;
      var lastPercent = 0;
      final client = MockClient.streaming((req, _) async {
        if (req.url.path.endsWith('.txt')) {
          return http.StreamedResponse(
              Stream.value(utf8.encode('$digest  $full')), 200);
        }
        final response = rangeResponse(req, bytes);
        final headers = {'content-range': response.headers['content-range']!};
        if (!isProbe(req)) {
          final range = req.headers['range']!;
          (requests[req.url.host] ??= []).add(range);
          if (lanes.last == 8 && interrupted == null) {
            interrupted = range;
            if (pressure == 'reset') {
              throw const SocketException('connection reset');
            }
            if (pressure != 'interrupted') {
              return http.StreamedResponse(
                  const Stream.empty(), pressure == 'rate-limit' ? 429 : 503,
                  headers: {
                    if (pressure == 'retry-after') 'retry-after': '30'
                  });
            }
            final parts = range.substring(6).split('-');
            missing = 'bytes=${int.parse(parts.first) + 17}-${parts.last}';
            return http.StreamedResponse(
                Stream.value(response.bodyBytes.sublist(0, 17)), 206,
                headers: headers);
          }
        }
        return http.StreamedResponse(Stream.value(response.bodyBytes), 206,
            headers: headers);
      });
      final setup = await WindowsUpdate(release, client, downloads: downloads)
          .download((event) {
        final match = RegExp(r'(\d+) 路并发').firstMatch(event);
        if (match == null) return;
        final target = int.parse(match[1]!);
        if (lanes.isEmpty || lanes.last != target) lanes.add(target);
        final percent = RegExp(r'(\d+)%').firstMatch(event);
        if (percent == null) {
          lastPercent = 0;
        } else {
          final value = int.parse(percent[1]!);
          expect(value, inInclusiveRange(lastPercent, 100));
          lastPercent = value;
        }
      });
      expect(lanes.take(3), [4, 8, 4]);
      expect(interrupted, isNotNull);
      expect(requests, hasLength(switched ? 2 : 1));
      final first = requests.values.first;
      expect(first.where((r) => r == interrupted),
          hasLength(pressure == 'busy' || pressure == 'reset' ? 2 : 1));
      if (pressure == 'interrupted') expect(first, contains(missing));
      expect(lastPercent, 100);
      expect(
          (await sha256.bind(setup.file.openRead()).first).toString(), digest);
    });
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
        if (!isProbe(request)) requested.add(filename);
        return rangeResponse(request, filename == slim ? small : data);
      });
      final file = await WindowsUpdate(update, client, downloads: downloads)
          .download((_) {}, root: dir.path);
      expect(requested, List.filled(4, reuse ? slim : full));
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
      return rangeResponse(request, data);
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
      expect(r.headers['range'], isNotNull);
      return rangeResponse(r, data);
    });
    final events = <String>[];
    await checkFull(WindowsUpdate(update, client, downloads: downloads)
        .download(events.add, root: dir.path));
    expect(attempts.length, downloadHosts.length * 2 + 4);
    expect(events.any((event) => event.contains('完整包')), isTrue);
  });

  for (final mode in ['resume', 'ignore range', 'bad range', 'truncated']) {
    test('分片中断只补当前缺口，源异常时用下一个源重新并发：$mode', () async {
      final parts = <String, List<String>>{};
      final end = data.length ~/ 4 - 1;
      final client = MockClient.streaming((r, body) async {
        if (r.url.path.endsWith('.txt')) {
          return http.StreamedResponse(Stream.value(utf8.encode(sums)), 200);
        }
        final reply = rangeResponse(r, data);
        final headers = {'content-range': reply.headers['content-range']!};
        if (!isProbe(r)) {
          final range = r.headers['range']!;
          (parts[r.url.host] ??= []).add(range);
          if (r.url.host == parts.keys.first) {
            if (range == 'bytes=0-$end') {
              Stream<List<int>> interrupted() async* {
                yield data.sublist(0, 5);
                if (mode != 'truncated') {
                  throw const SocketException('connection reset');
                }
              }

              return http.StreamedResponse(interrupted(), 206,
                  headers: headers);
            }
            if (range == 'bytes=5-$end') {
              if (mode == 'ignore range') {
                return http.StreamedResponse(Stream.value(data), 200);
              }
              if (mode == 'bad range') {
                headers['content-range'] = 'bytes 4-$end/${data.length}';
              }
            }
          }
        }
        return http.StreamedResponse(Stream.value(reply.bodyBytes), 206,
            headers: headers);
      });
      await checkFull(
          WindowsUpdate(update, client, downloads: downloads).download((_) {}));
      expect(parts.values.first, contains('bytes=5-$end'));
      expect(parts.values.first, hasLength(5));
      final switched = mode == 'ignore range' || mode == 'bad range';
      expect(parts, hasLength(switched ? 2 : 1));
      if (switched) expect(parts.values.last, hasLength(4));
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
    expect(attempts, downloadHosts.length);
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
    expect(calls, inInclusiveRange(1, downloadHosts.length));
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
      return rangeResponse(r, List.filled(data.length, 0));
    });
    await expectLater(
        WindowsUpdate(update, client, downloads: downloads).download((_) {}),
        throwsA(isA<FormatException>()
            .having((e) => e.message, 'reason', contains('SHA-256'))));
  });

  test('测速响应被截断或忽略 Range 时淘汰该源，不用单连接补整包', () async {
    var calls = 0;
    final client = MockClient.streaming((r, body) async {
      if (r.url.path.endsWith('.txt')) {
        return http.StreamedResponse(Stream.value(utf8.encode(sums)), 200);
      }
      final reply = rangeResponse(r, data);
      if (isProbe(r)) {
        if (r.url.host == 'github.com') {
          return http.StreamedResponse(Stream.value(data.sublist(0, 2)), 206,
              headers: {'content-range': reply.headers['content-range']!});
        }
        if (r.url.host == 'gh-proxy.com') throw TimeoutException('offline');
        if (r.url.host == 'ghfast.top') {
          return http.StreamedResponse(Stream.value(data), 200);
        }
      } else {
        expect(r.url.host, 'ghproxy.net');
        calls++;
      }
      return http.StreamedResponse(Stream.value(reply.bodyBytes), 206,
          headers: {'content-range': reply.headers['content-range']!});
    });
    await checkFull(
        WindowsUpdate(update, client, downloads: downloads).download((_) {}));
    expect(calls, 4);
  });

  test('a transient checksum error retries the pinned Windows release',
      () async {
    var reads = 0;
    final client = MockClient((r) async {
      expect(r.url.path, contains('/download/windows-v4.6.3.1/'));
      if (r.url.path.endsWith('.txt')) {
        expect(r.url.host, 'github.com');
        reads++;
        if (reads == 1) return http.Response('', 503);
        return http.Response(sums, 200);
      }
      return rangeResponse(r, data);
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
