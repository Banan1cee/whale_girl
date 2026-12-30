import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/data/api/launcher_api.dart';

const _identity = '1234567890abcdef1234567890abcdef';

class _TestNode {
  _TestNode(this.server, this.pid);

  final HttpServer server;
  final int pid;
  final List<String> paths = <String>[];

  int get port => server.port;

  Future<void> close() => server.close(force: true);
}

Future<_TestNode> _startNode({
  required int pid,
  String service = 'whale-girl',
  int? healthPid,
  String marker = 'node',
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final node = _TestNode(server, pid);
  server.listen((request) async {
    node.paths.add(request.uri.path);
    if (request.method == 'POST') await request.drain<void>();
    request.response.headers.contentType = ContentType.json;
    request.response.headers.set('X-Whale-Instance', _identity);
    final Object body;
    switch (request.uri.path) {
      case '/healthz':
        body = <String, dynamic>{
          'ok': true,
          'up': true,
          'service': service,
          'pid': healthPid ?? pid,
        };
      case '/api/config':
        body = <String, dynamic>{
          'ok': true,
          'config': <String, dynamic>{'marker': marker},
        };
      case '/api/status':
        body = <String, dynamic>{
          'ok': true,
          'port': node.port,
          'pid': pid,
          'uptimeSec': 1,
        };
      default:
        body = <String, dynamic>{'ok': true, 'path': request.uri.path};
    }
    request.response.write(jsonEncode(body));
    await request.response.close();
  });
  return node;
}

void _writeLock(
  Directory dataDir, {
  required int pid,
  String purpose = 'server',
  String? host,
  String token = 'fixture-lock-token',
}) {
  File(p.join(dataDir.path, '.data.lock')).writeAsStringSync(
    jsonEncode(<String, dynamic>{
      'version': 1,
      'token': token,
      'pid': pid,
      'startedAt': DateTime.now().millisecondsSinceEpoch,
      'host': host ?? Platform.localHostname,
      'purpose': purpose,
      'transport': 'http',
      'instanceId': _identity,
    }),
  );
}

void _writePort(Directory dataDir, Object value) {
  File(p.join(dataDir.path, 'server-port.txt')).writeAsStringSync('$value');
}

void main() {
  late Directory root;
  late Directory dataDir;

  setUp(() {
    root = Directory.systemTemp.createTempSync('whale-endpoint-test-');
    dataDir = Directory(p.join(root.path, 'data'))..createSync();
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('discovers the verified port from lock, health and updates on change',
      () async {
    final first = await _startNode(pid: pid, marker: 'first');
    addTearDown(first.close);
    _writeLock(dataDir, pid: pid);
    _writePort(dataDir, first.port);

    final api = LauncherApi(
      windowsDataDirectory: dataDir.path,
      localRead: (_) async => throw StateError('unexpected offline read'),
      localWrite: (_, __) async => throw StateError('unexpected offline write'),
    );
    addTearDown(api.close);

    expect((await api.config())['config']['marker'], 'first');
    expect(api.baseUrl, 'http://127.0.0.1:${first.port}');
    expect(api.discoveredPort, first.port);
    expect(api.isOffline, isFalse);
    expect(api.endpointVerified, isTrue);

    final second = await _startNode(pid: pid, marker: 'second');
    addTearDown(second.close);
    _writeLock(dataDir, pid: pid, token: 'fixture-lock-token-2');
    _writePort(dataDir, second.port);

    expect((await api.config())['config']['marker'], 'second');
    expect(api.baseUrl, 'http://127.0.0.1:${second.port}');
    expect(api.discoveredPort, second.port);
    final image = api.endpointUri(
      '/api/stickers/image',
      <String, String>{'emotion': '开心', 'name': '001.png'},
    );
    expect(image.host, '127.0.0.1');
    expect(image.port, second.port);
    expect(image.queryParameters['emotion'], '开心');

    final status = await api.status();
    expect(status.port, second.port);
    expect(status.kernelPid, pid);
  });

  test('no lock stays offline and never probes a stale port file', () async {
    final foreign = await _startNode(pid: pid, service: 'other');
    addTearDown(foreign.close);
    _writePort(dataDir, foreign.port);
    var writes = 0;
    final api = LauncherApi(
      windowsDataDirectory: dataDir.path,
      localRead: (_) async => <String, dynamic>{
        'ok': true,
        'config': <String, dynamic>{'marker': 'offline'},
      },
      localWrite: (_, __) async {
        writes++;
        return <String, dynamic>{'ok': true};
      },
    );
    addTearDown(api.close);

    expect((await api.config())['config']['marker'], 'offline');
    await api.patchConfig(<String, dynamic>{'enabled': true});
    expect(writes, 1);
    expect(api.isOffline, isTrue);
    expect(api.endpointVerified, isFalse);
    expect(foreign.paths, isEmpty);
  });

  test('stale crash lock allows offline work without touching another service',
      () async {
    final foreign = await _startNode(pid: pid, service: 'other');
    addTearDown(foreign.close);
    _writeLock(dataDir, pid: 2147483647);
    _writePort(dataDir, foreign.port);
    var writes = 0;
    final api = LauncherApi(
      windowsDataDirectory: dataDir.path,
      localRead: (_) async => <String, dynamic>{
        'ok': true,
        'config': <String, dynamic>{'marker': 'offline'},
      },
      localWrite: (_, __) async {
        writes++;
        return <String, dynamic>{'ok': true};
      },
    );
    addTearDown(api.close);

    expect((await api.config())['config']['marker'], 'offline');
    await api.patchConfig(<String, dynamic>{'enabled': true});
    expect(writes, 1);
    expect(api.isOffline, isTrue);
    expect(foreign.paths, <String>['/healthz']);
  });

  test('non-server lock purpose fails closed without local writes', () async {
    final node = await _startNode(pid: pid);
    addTearDown(node.close);
    _writeLock(dataDir, pid: pid, purpose: 'migration');
    _writePort(dataDir, node.port);
    var writes = 0;
    final api = LauncherApi(
      windowsDataDirectory: dataDir.path,
      localWrite: (_, __) async {
        writes++;
        return <String, dynamic>{'ok': true};
      },
    );
    addTearDown(api.close);

    await expectLater(
      api.patchConfig(<String, dynamic>{'enabled': true}),
      throwsA(
        isA<LauncherApiException>().having(
          (error) => error.code,
          'code',
          'endpoint',
        ),
      ),
    );
    expect(writes, 0);
    expect(node.paths, isEmpty);
  });

  test('foreign service or mismatched health pid fails closed before config',
      () async {
    for (final node in <Future<_TestNode>>[
      _startNode(pid: pid, service: 'other'),
      _startNode(pid: pid, healthPid: pid + 1),
    ]) {
      final server = await node;
      addTearDown(server.close);
      _writeLock(dataDir, pid: pid);
      _writePort(dataDir, server.port);
      var writes = 0;
      final api = LauncherApi(
        windowsDataDirectory: dataDir.path,
        localRead: (_) async => <String, dynamic>{'ok': true},
        localWrite: (_, __) async {
          writes++;
          return <String, dynamic>{'ok': true};
        },
      );
      addTearDown(api.close);

      await expectLater(
        api.patchConfig(<String, dynamic>{'enabled': true}),
        throwsA(
          isA<LauncherApiException>().having(
            (error) => error.code,
            'code',
            'endpoint',
          ),
        ),
      );
      expect(writes, 0);
      expect(server.paths.where((path) => path == '/api/config'), isEmpty);
    }
  });

  test('invalid port file with a live lock fails closed', () async {
    for (final value in <Object>['', 'not-a-port', 0, 70000]) {
      _writeLock(dataDir, pid: pid);
      _writePort(dataDir, value);
      var writes = 0;
      final api = LauncherApi(
        windowsDataDirectory: dataDir.path,
        localWrite: (_, __) async {
          writes++;
          return <String, dynamic>{'ok': true};
        },
      );
      addTearDown(api.close);

      await expectLater(
        api.patchConfig(<String, dynamic>{'enabled': true}),
        throwsA(
          isA<LauncherApiException>().having(
            (error) => error.code,
            'code',
            'endpoint',
          ),
        ),
      );
      expect(writes, 0);
    }
  });

  test('injected client keeps the legacy base URL without discovery', () async {
    final paths = <String>[];
    final api = LauncherApi(
      baseUrl: 'http://127.0.0.1:9123',
      client: MockClient((request) async {
        paths.add(request.url.path);
        return http.Response('{"ok":true,"config":{"marker":"mock"}}', 200);
      }),
    );
    addTearDown(api.close);

    expect((await api.config())['config']['marker'], 'mock');
    expect(api.baseUrl, 'http://127.0.0.1:9123');
    expect(api.discoveredPort, isNull);
    expect(api.endpointVerified, isTrue);
    expect(paths, <String>['/api/config']);
  });

  test('post transport failure never falls back to an offline write', () async {
    _writeLock(dataDir, pid: pid);
    _writePort(dataDir, 19191);
    var writes = 0;
    final api = LauncherApi(
      windowsDataDirectory: dataDir.path,
      client: MockClient((request) async {
        if (request.url.path == '/healthz') {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'ok': true,
              'up': true,
              'service': 'whale-girl',
              'pid': pid,
            }),
            200,
            headers: const {'x-whale-instance': _identity},
          );
        }
        if (request.method == 'POST' && request.url.path == '/api/config') {
          File(p.join(dataDir.path, '.data.lock')).deleteSync();
          throw const SocketException('connection reset');
        }
        return http.Response('{"ok":true}', 200);
      }),
      localWrite: (_, __) async {
        writes++;
        return <String, dynamic>{'ok': true};
      },
    );
    addTearDown(api.close);

    await expectLater(
      api.patchConfig(<String, dynamic>{'enabled': true}),
      throwsA(isA<LauncherApiException>()),
    );
    expect(writes, 0);
    expect(api.isOffline, isFalse);
    expect(api.endpointVerified, isFalse);
  });

  test('health, writes and binary reads carry the same directory instance', () async {
    _writeLock(dataDir, pid: pid);
    _writePort(dataDir, 19191);
    final seen = <String>[];
    var reject = false;
    var localWrites = 0;
    final api = LauncherApi(
      windowsDataDirectory: dataDir.path,
      client: MockClient((request) async {
        seen.add(request.url.path);
        expect(request.headers['x-whale-expected-instance'], _identity);
        expect(request.followRedirects, isFalse);
        return http.Response(
          jsonEncode({'ok': true, 'service': 'whale-girl', 'up': true, 'pid': pid}),
          200,
          headers: {'x-whale-instance': reject && request.url.path != '/healthz' ? '0' * 32 : _identity},
        );
      }),
      localWrite: (_, __) async {
        localWrites++;
        return {'ok': true};
      },
    );
    addTearDown(api.close);
    await api.patchConfig({'enabled': true});
    await api.getBytes('/api/stickers/image');
    expect(seen, ['/healthz', '/api/config', '/healthz', '/api/stickers/image']);
    reject = true;
    await expectLater(api.patchConfig({'enabled': false}), throwsA(isA<LauncherApiException>()));
    expect(api.endpointVerified, isFalse);
    expect(localWrites, 0);
  });

  test('another IPC owner blocks startup without using a stale port', () async {
    final other = await _startNode(pid: pid);
    addTearDown(other.close);
    _writeLock(dataDir, pid: pid);
    final file = File(p.join(dataDir.path, '.data.lock'));
    final lock = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    file.writeAsStringSync(jsonEncode({...lock, 'transport': 'ipc'}));
    _writePort(dataDir, other.port);
    final api = LauncherApi(windowsDataDirectory: dataDir.path);
    addTearDown(api.close);
    final status = await api.status();
    expect(status.nodeUp, false);
    expect(api.blockedStartReason, contains('其他窗口'));
    expect(await api.canUseOfflineData(), isFalse);
    expect(other.paths, isEmpty);
    file.deleteSync();
    await api.status();
    expect(api.blockedStartReason, isNull);
  });

  test('offline maintenance checks the owner and recovery guard, not a port',
      () async {
    final unrelated = await _startNode(pid: pid, service: 'other');
    addTearDown(unrelated.close);
    _writePort(dataDir, unrelated.port);
    final api = LauncherApi(windowsDataDirectory: dataDir.path);
    addTearDown(api.close);
    expect(await api.canUseOfflineData(), isTrue);
    expect(unrelated.paths, isEmpty);
    final guard = File(p.join(dataDir.path, '.data.lock.recover'))
      ..createSync();
    expect(await api.canUseOfflineData(), isFalse);
    guard.deleteSync();
    _writeLock(dataDir, pid: pid);
    expect(await api.canUseOfflineData(), isFalse);
  });

  test('explicit not-ready wins over successful status response', () {
    final status =
        LauncherRuntimeSnapshot.fromJson({'ok': true, 'nodeReady': false});
    expect(status.nodeUp, isTrue);
    expect(status.nodeReady, isFalse);
  });

  test('runtime snapshot exposes optional kernel pid from status', () {
    final snapshot = LauncherRuntimeSnapshot.fromJson(<String, dynamic>{
      'ok': true,
      'port': 19191,
      'pid': 4321,
    });
    expect(snapshot.port, 19191);
    expect(snapshot.kernelPid, 4321);
    expect(LauncherRuntimeSnapshot.fromJson(<String, dynamic>{}).kernelPid, 0);
  });

  test('sticker status distinguishes kernel HTTP from local fallback',
      () async {
    final offline = LauncherApi(
      windowsDataDirectory: dataDir.path,
      localRead: (_) async => <String, dynamic>{
        'ok': true,
        'origin': 'local',
        'enabled': true,
        'emotions': <Object>[],
      },
    );
    addTearDown(offline.close);
    final local = await offline.stickersStatus();
    expect(local.online, isFalse);
    expect(local.data['origin'], 'local');

    final node = await _startNode(pid: pid);
    addTearDown(node.close);
    _writeLock(dataDir, pid: pid);
    _writePort(dataDir, node.port);
    final online = LauncherApi(
      windowsDataDirectory: dataDir.path,
      localRead: (_) async => throw StateError('unexpected offline read'),
    );
    addTearDown(online.close);
    final remote = await online.stickersStatus();
    expect(remote.online, isTrue);
    expect(node.paths, contains('/api/stickers/status'));
  });
}
