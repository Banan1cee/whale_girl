import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/data/api/launcher_api.dart';

import 'support/local_ipc_fixture.dart';

class _TcpTrap {
  _TcpTrap(this.server);

  final HttpServer server;
  final List<String> paths = <String>[];

  String get url => 'http://127.0.0.1:${server.port}';

  static Future<_TcpTrap> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final trap = _TcpTrap(server);
    server.listen((request) async {
      trap.paths.add('${request.method} ${request.uri.path}');
      await request.drain<void>();
      request.response.statusCode = 500;
      await request.response.close();
    });
    return trap;
  }

  Future<void> close() => server.close(force: true);
}

class _HeldIpcServer {
  _HeldIpcServer._({
    required this.path,
    required this.key,
    required this.pid,
    required this.hold,
    required Process process,
    required Directory directory,
  })  : _process = process,
        _directory = directory;

  final String path;
  final String key;
  final int pid;
  final String hold;
  final Process _process;
  final Directory _directory;
  final List<String> requests = <String>[];
  final List<String> _lines = <String>[];
  final List<Completer<void>> _waiters = <Completer<void>>[];
  StreamSubscription<String>? _stdout;
  StreamSubscription<String>? _stderr;
  bool _closed = false;

  static Future<_HeldIpcServer> start({required String hold}) async {
    final directory = await Directory.systemTemp.createTemp('whale-held-ipc-');
    final script = File(p.join(directory.path, 'server.cjs'));
    await script.writeAsString(_heldServerScript);
    final source = Random.secure();
    final key = _hex(source, 32);
    final path = Platform.isWindows
        ? r'\\.\pipe\whale-' + _hex(source, 16)
        : p.join(directory.path, 'kernel.sock');
    final process = await Process.start(
      _nodeExecutable(),
      <String>[script.path],
      workingDirectory: Directory.current.path,
      environment: <String, String>{
        'WHALE_DESKTOP_PIPE': path,
        'WHALE_DESKTOP_KEY': key,
        'WHALE_RACE_HOLD': hold,
      },
      runInShell: false,
    );
    final server = _HeldIpcServer._(
      path: path,
      key: key,
      pid: process.pid,
      hold: hold,
      process: process,
      directory: directory,
    );
    final errors = StringBuffer();
    server._stdout = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(server._onLine);
    server._stderr =
        process.stderr.transform(utf8.decoder).listen(errors.write);
    try {
      await server.waitFor('READY');
    } catch (_) {
      process.kill();
      await process.exitCode
          .timeout(const Duration(seconds: 3), onTimeout: () => -1);
      await server.close();
      throw StateError('held IPC server did not start: $errors');
    }
    return server;
  }

  void _onLine(String line) {
    if (line.startsWith('REQ ')) requests.add(line.substring(4));
    _lines.add(line);
    final waiting = _waiters.toList(growable: false);
    _waiters.clear();
    for (final waiter in waiting) {
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  Future<void> waitFor(String line) {
    if (_lines.contains(line)) return Future<void>.value();
    final waiter = Completer<void>();
    _waiters.add(waiter);
    return waiter.future.timeout(const Duration(seconds: 5));
  }

  Future<void> release({int? statusPid, bool drop = false}) async {
    if (drop) {
      _process.stdin.writeln('DROP');
    } else if (hold == 'status') {
      _process.stdin.writeln('RELEASE ${statusPid ?? pid}');
    } else {
      _process.stdin.writeln('RELEASE');
    }
    await _process.stdin.flush();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      _process.stdin.writeln('SHUTDOWN');
      await _process.stdin.close();
    } catch (_) {}
    try {
      await _process.exitCode.timeout(const Duration(seconds: 3));
    } on TimeoutException {
      _process.kill();
      await _process.exitCode
          .timeout(const Duration(seconds: 2), onTimeout: () => -1);
    }
    await _stdout?.cancel();
    await _stderr?.cancel();
    try {
      if (await _directory.exists()) {
        await _directory.delete(recursive: true);
      }
    } on FileSystemException {
      // Best-effort cleanup for temp fixtures.
    }
  }
}

String _hex(Random source, int byteCount) {
  final output = StringBuffer();
  for (var index = 0; index < byteCount; index++) {
    output.write(source.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return output.toString();
}

String _nodeExecutable() {
  final candidates = Platform.isWindows
      ? <String>[p.join('..', 'runtime', 'node.exe'), 'node.exe']
      : <String>[p.join('..', 'runtime', 'node'), 'node'];
  for (final candidate in candidates) {
    final file = File(candidate);
    if (file.existsSync()) return file.absolute.path;
  }
  return Platform.isWindows ? 'node.exe' : 'node';
}

void _writeLock(Directory dataDir, int ownerPid, {String purpose = 'server'}) {
  File(p.join(dataDir.path, '.data.lock')).writeAsStringSync(jsonEncode({
    'version': 1,
    'token': 'fixture-lock-token',
    'pid': ownerPid,
    'startedAt': DateTime.now().millisecondsSinceEpoch,
    'host': Platform.localHostname,
    'purpose': purpose,
  }));
}

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 4),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('condition not reached');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  test('useDesktopIpc selects local transports and clear releases them', () {
    final api = LauncherApi(
      client: MockClient((request) async {
        fail('unexpected TCP request: ${request.url}');
      }),
    );
    addTearDown(api.close);

    expect(api.usesDesktopIpc, isFalse);
    api.useDesktopIpc(
      path: '/tmp/whale-test/kernel.sock',
      key: 'a' * 64,
      pid: 4321,
    );
    expect(api.usesDesktopIpc, isTrue);
    expect(api.endpointVerified, isFalse);
    expect(
      api.endpointUri('/api/config').toString(),
      'http://localhost/api/config',
    );
    api.clearDesktopIpc();
    expect(api.usesDesktopIpc, isFalse);

    api.useDesktopIpc(
      path: r'\\.\pipe\whale-' + ('b' * 32),
      key: 'c' * 64,
      pid: 4322,
    );
    expect(api.usesDesktopIpc, isTrue);
    expect(api.endpointUri('/api/config').host, 'localhost');
    api.clearDesktopIpc();
    expect(api.usesDesktopIpc, isFalse);
  });

  test('IPC carries status, config, writes and image bytes without TCP',
      () async {
    final fixture = await LocalIpcFixture.start();
    addTearDown(fixture.close);
    final trap = await _TcpTrap.start();
    addTearDown(trap.close);
    final dataDir = Directory.systemTemp.createTempSync('whale-ipc-data-');
    addTearDown(() {
      if (dataDir.existsSync()) dataDir.deleteSync(recursive: true);
    });
    _writeLock(dataDir, fixture.serverPid);
    File(p.join(dataDir.path, 'server-port.txt'))
        .writeAsStringSync('${trap.server.port}');

    final api = LauncherApi(
      baseUrl: trap.url,
      windowsDataDirectory: dataDir.path,
      localRead: (_) async => fail('unexpected offline read'),
      localWrite: (_, __) async => fail('unexpected offline write'),
    );
    addTearDown(api.close);
    api.useDesktopIpc(
      path: fixture.path,
      key: fixture.key,
      pid: fixture.serverPid,
    );

    final snapshot = await api.status();
    expect(snapshot.nodeUp, isTrue);
    expect(snapshot.nodeReady, isTrue);
    expect(snapshot.kernelPid, fixture.serverPid);
    expect(api.endpointVerified, isTrue);
    expect(api.discoveredPort, isNull);
    expect(await api.canUseOfflineData(), isFalse);

    expect((await api.config())['config']['marker'], 'ipc');
    await api.patchConfig(<String, dynamic>{'enabled': true});
    final image = await api.getBytes(
      '/api/stickers/image',
      queryParameters: <String, String>{
        'emotion': '开心',
        'name': '001.png',
      },
    );

    expect(image, fixturePng);
    expect(fixture.denied, 0);
    expect(
      fixture.requests.where((request) => request == 'GET /api/status'),
      hasLength(1),
    );
    expect(fixture.requests, contains('GET /api/config'));
    expect(fixture.requests, contains('POST /api/config'));
    expect(
      fixture.requests.any(
        (request) =>
            request.startsWith('GET /api/stickers/image?') &&
            request.contains('emotion=') &&
            request.contains('name=001.png'),
      ),
      isTrue,
    );
    expect(trap.paths, isEmpty);
  });

  test('status PID mismatch rejects the session without business requests',
      () async {
    final fixture = await LocalIpcFixture.start(statusPidDelta: 1);
    addTearDown(fixture.close);
    final trap = await _TcpTrap.start();
    addTearDown(trap.close);
    final dataDir = Directory.systemTemp.createTempSync('whale-ipc-pid-');
    addTearDown(() {
      if (dataDir.existsSync()) dataDir.deleteSync(recursive: true);
    });
    _writeLock(dataDir, fixture.serverPid);

    final api = LauncherApi(
      baseUrl: trap.url,
      windowsDataDirectory: dataDir.path,
      localRead: (_) async => fail('unexpected offline read'),
      localWrite: (_, __) async => fail('unexpected offline write'),
    );
    addTearDown(api.close);
    api.useDesktopIpc(
      path: fixture.path,
      key: fixture.key,
      pid: fixture.serverPid,
    );

    final snapshot = await api.status();
    expect(snapshot.nodeUp, isFalse);
    expect(snapshot.error, contains('进程'));
    expect(api.endpointVerified, isFalse);
    expect(fixture.requests, <String>['GET /api/status']);

    await expectLater(
      api.config(),
      throwsA(
        isA<LauncherApiException>().having(
          (error) => error.code,
          'code',
          'endpoint',
        ),
      ),
    );
    expect(fixture.requests, <String>['GET /api/status']);
    expect(trap.paths, isEmpty);
  });

  test('dropped writes are not replayed, saved offline or sent over TCP',
      () async {
    final fixture = await LocalIpcFixture.start(dropWrite: true);
    addTearDown(fixture.close);
    final trap = await _TcpTrap.start();
    addTearDown(trap.close);
    final dataDir = Directory.systemTemp.createTempSync('whale-ipc-drop-');
    addTearDown(() {
      if (dataDir.existsSync()) dataDir.deleteSync(recursive: true);
    });
    _writeLock(dataDir, fixture.serverPid);
    File(p.join(dataDir.path, 'server-port.txt'))
        .writeAsStringSync('${trap.server.port}');
    var offlineWrites = 0;

    final api = LauncherApi(
      baseUrl: trap.url,
      windowsDataDirectory: dataDir.path,
      localRead: (_) async => fail('unexpected offline read'),
      localWrite: (_, __) async {
        offlineWrites++;
        return <String, dynamic>{'ok': true};
      },
    );
    addTearDown(api.close);
    api.useDesktopIpc(
      path: fixture.path,
      key: fixture.key,
      pid: fixture.serverPid,
    );

    await expectLater(
      api.patchConfig(<String, dynamic>{'enabled': true}),
      throwsA(isA<LauncherApiException>()),
    );
    await _waitFor(
      () => fixture.requests.contains('POST /api/config'),
    );
    expect(
      fixture.requests.where((request) => request == 'POST /api/config'),
      hasLength(1),
    );
    expect(offlineWrites, 0);
    expect(trap.paths, isEmpty);
    expect(api.isOffline, isFalse);
  });

  test('IPC keeps data lock safety and only goes offline before sending',
      () async {
    final fixture = await LocalIpcFixture.start();
    addTearDown(fixture.close);
    final trap = await _TcpTrap.start();
    addTearDown(trap.close);
    final dataDir = Directory.systemTemp.createTempSync('whale-ipc-lock-');
    addTearDown(() {
      if (dataDir.existsSync()) dataDir.deleteSync(recursive: true);
    });
    _writeLock(dataDir, fixture.serverPid, purpose: 'migration');
    File(p.join(dataDir.path, 'server-port.txt'))
        .writeAsStringSync('${trap.server.port}');
    var offlineWrites = 0;
    var offlineReads = 0;

    final api = LauncherApi(
      baseUrl: trap.url,
      windowsDataDirectory: dataDir.path,
      localRead: (_) async {
        offlineReads++;
        return <String, dynamic>{
          'ok': true,
          'config': <String, dynamic>{'marker': 'offline'},
        };
      },
      localWrite: (_, __) async {
        offlineWrites++;
        return <String, dynamic>{'ok': true};
      },
    );
    addTearDown(api.close);
    api.useDesktopIpc(
      path: fixture.path,
      key: fixture.key,
      pid: fixture.serverPid,
    );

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
    expect(fixture.requests, isEmpty);
    expect(offlineWrites, 0);
    expect(trap.paths, isEmpty);

    File(p.join(dataDir.path, '.data.lock')).deleteSync();
    expect(await api.canUseOfflineData(), isTrue);
    expect((await api.config())['config']['marker'], 'offline');
    expect(offlineReads, 1);
    expect(fixture.requests, isEmpty);
    expect(trap.paths, isEmpty);

    File(p.join(dataDir.path, '.data.lock.recover')).createSync();
    expect(await api.canUseOfflineData(), isFalse);
    expect(trap.paths, isEmpty);
  });

  test('托管会话与数据锁不一致时，拒绝启动、离线保存和恢复，不探测旧端口', () async {
    final home = await Directory.systemTemp.createTemp('whale-owner-');
    addTearDown(() => home.delete(recursive: true));
    final trap = await _TcpTrap.start();
    addTearDown(trap.close);
    await File(p.join(home.path, 'server-port.txt'))
        .writeAsString('${trap.server.port}');
    final fixture = await LocalIpcFixture.start();
    addTearDown(fixture.close);
    var attached = false;
    var writes = 0;
    final api = LauncherApi(
      desktopDataDirectory: home.path,
      localIpcResolver: () async => attached
          ? (path: fixture.path, key: fixture.key, pid: fixture.serverPid)
          : null,
      localWrite: (_, __) async {
        writes++;
        return {'ok': true};
      },
    );
    addTearDown(api.close);
    _writeLock(home, fixture.serverPid);
    final lock = File(p.join(home.path, '.data.lock'));
    final owner = jsonDecode(await lock.readAsString()) as Map;
    owner['transport'] = 'ipc';
    await lock.writeAsString(jsonEncode(owner));
    expect((await api.status()).nodeReady, isFalse);
    expect(api.blockedStartReason, contains('其他窗口'));
    expect(await api.canUseOfflineData(), isFalse);
    await expectLater(api.patchConfig({'enabled': true}),
        throwsA(isA<LauncherApiException>()));
    attached = true;
    expect((await api.status()).nodeReady, isTrue);
    expect(api.blockedStartReason, isNull);
    await lock.delete();
    expect(await api.canUseOfflineData(), isFalse);
    await expectLater(api.patchConfig({'enabled': true}),
        throwsA(isA<LauncherApiException>()));
    expect(writes, 0);
    attached = false;
    expect(await api.canUseOfflineData(), isTrue);
    await api.patchConfig({'enabled': true});
    expect(writes, 1);
    expect(trap.paths, isEmpty);
  });

  test('offline restore requires a confirmed absent IPC session', () async {
    final api = LauncherApi(
        localIpcResolver: () async => throw StateError('unavailable'));
    addTearDown(api.close);
    expect(await api.canUseOfflineData(), isFalse);
    final stopped = LauncherApi(localIpcResolver: () async => null);
    addTearDown(stopped.close);
    expect(await stopped.canUseOfflineData(), isTrue);
  });

  test('localIpcResolver reuses, rotates, goes offline and rejects failures',
      () async {
    final first = await LocalIpcFixture.start();
    addTearDown(first.close);
    final second = await LocalIpcFixture.start();
    addTearDown(second.close);
    final trap = await _TcpTrap.start();
    addTearDown(trap.close);

    ({String path, String key, int pid})? current = (
      path: first.path,
      key: first.key,
      pid: first.serverPid,
    );
    var resolveCount = 0;
    var discoveryFails = false;
    var offlineReads = 0;
    var offlineWrites = 0;
    final api = LauncherApi(
      baseUrl: trap.url,
      localIpcResolver: () async {
        resolveCount++;
        if (discoveryFails) throw StateError('discovery failed');
        return current;
      },
      localRead: (_) async {
        offlineReads++;
        return <String, dynamic>{
          'ok': true,
          'config': <String, dynamic>{'marker': 'offline'},
        };
      },
      localWrite: (_, __) async {
        offlineWrites++;
        return <String, dynamic>{'ok': true};
      },
    );
    addTearDown(api.close);

    expect((await api.config())['config']['marker'], 'ipc');
    expect(resolveCount, 1);
    expect(api.usesDesktopIpc, isTrue);
    expect(api.endpointVerified, isTrue);
    expect(first.requests, <String>['GET /api/status', 'GET /api/config']);

    expect((await api.config())['config']['marker'], 'ipc');
    expect(resolveCount, 2);
    expect(first.requests, <String>[
      'GET /api/status',
      'GET /api/config',
      'GET /api/config',
    ]);

    current = (
      path: second.path,
      key: second.key,
      pid: second.serverPid,
    );
    expect((await api.config())['config']['marker'], 'ipc');
    expect(resolveCount, 3);
    expect(second.requests, <String>['GET /api/status', 'GET /api/config']);
    expect(first.requests, hasLength(3));

    current = null;
    expect((await api.config())['config']['marker'], 'offline');
    expect(resolveCount, 4);
    expect(offlineReads, 1);
    expect(api.usesDesktopIpc, isFalse);
    expect(api.isOffline, isTrue);
    expect(first.requests, hasLength(3));
    expect(second.requests, hasLength(2));

    current = (
      path: second.path,
      key: second.key,
      pid: second.serverPid,
    );
    expect((await api.config())['config']['marker'], 'ipc');
    expect(resolveCount, 5);
    expect(second.requests, <String>[
      'GET /api/status',
      'GET /api/config',
      'GET /api/status',
      'GET /api/config',
    ]);

    discoveryFails = true;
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
    expect(resolveCount, 6);
    expect(offlineWrites, 0);
    expect(first.requests, hasLength(3));
    expect(second.requests, hasLength(4));
    expect(trap.paths, isEmpty);
  });

  test('session rotation isolates late status validation success and failure',
      () async {
    for (final statusPidDelta in <int>[0, 1]) {
      final old = await _HeldIpcServer.start(hold: 'status');
      final current = await LocalIpcFixture.start();
      final trap = await _TcpTrap.start();
      final api = LauncherApi(
        baseUrl: trap.url,
        localRead: (_) async => fail('unexpected offline read'),
        localWrite: (_, __) async => fail('unexpected offline write'),
      );
      try {
        api.useDesktopIpc(
          path: old.path,
          key: old.key,
          pid: old.pid,
        );
        final staleWrite = api.patchConfig(
          <String, dynamic>{'old': true, 'case': statusPidDelta},
        );
        await old.waitFor('HELD GET /api/status');

        api.useDesktopIpc(
          path: current.path,
          key: current.key,
          pid: current.serverPid,
        );
        expect((await api.config())['config']['marker'], 'ipc');
        expect(api.usesDesktopIpc, isTrue);
        expect(api.endpointVerified, isTrue);
        expect(api.isOffline, isFalse);

        await old.release(statusPid: old.pid + statusPidDelta);
        await expectLater(staleWrite, throwsA(anything));
        expect(old.requests.where((r) => r == 'POST /api/config'), isEmpty);
        expect(
          current.requests.where((r) => r == 'POST /api/config'),
          isEmpty,
        );
        expect(api.usesDesktopIpc, isTrue);
        expect(api.endpointVerified, isTrue);
        expect(api.isOffline, isFalse);

        expect(
          (await api.patchConfig(<String, dynamic>{'new': true}))['saved'],
          isTrue,
        );
        expect(
          current.requests.where((r) => r == 'POST /api/config'),
          hasLength(1),
        );
        expect(trap.paths, isEmpty);
      } finally {
        api.close();
        await trap.close();
        await current.close();
        await old.close();
      }
    }
  });

  test('in-flight old writes finish on the old session and never hit new IPC',
      () async {
    for (final drop in <bool>[false, true]) {
      final old = await _HeldIpcServer.start(hold: 'write');
      final current = await LocalIpcFixture.start();
      final trap = await _TcpTrap.start();
      final api = LauncherApi(
        baseUrl: trap.url,
        localRead: (_) async => fail('unexpected offline read'),
        localWrite: (_, __) async => fail('unexpected offline write'),
      );
      try {
        api.useDesktopIpc(
          path: old.path,
          key: old.key,
          pid: old.pid,
        );
        expect((await api.config())['config']['marker'], 'ipc');
        final staleWrite = api.patchConfig(
          <String, dynamic>{'old': true, 'drop': drop},
        );
        await old.waitFor('HELD POST /api/config');

        api.useDesktopIpc(
          path: current.path,
          key: current.key,
          pid: current.serverPid,
        );
        expect((await api.config())['config']['marker'], 'ipc');
        expect(api.usesDesktopIpc, isTrue);
        expect(api.endpointVerified, isTrue);
        expect(api.isOffline, isFalse);

        await old.release(drop: drop);
        if (drop) {
          await expectLater(staleWrite, throwsA(anything));
        } else {
          expect((await staleWrite)['saved'], isTrue);
        }
        expect(
          current.requests.where((r) => r == 'POST /api/config'),
          isEmpty,
        );
        expect(api.usesDesktopIpc, isTrue);
        expect(api.endpointVerified, isTrue);
        expect(api.isOffline, isFalse);

        expect(
          (await api.patchConfig(<String, dynamic>{'new': true}))['saved'],
          isTrue,
        );
        expect(
          current.requests.where((r) => r == 'POST /api/config'),
          hasLength(1),
        );
        expect(trap.paths, isEmpty);
      } finally {
        api.close();
        await trap.close();
        await current.close();
        await old.close();
      }
    }
  });
}

const String _heldServerScript = r'''
'use strict';
const http = require('http');
const readline = require('readline');
const key = process.env.WHALE_DESKTOP_KEY;
const pipe = process.env.WHALE_DESKTOP_PIPE;
const hold = process.env.WHALE_RACE_HOLD || '';
let held = null;
let closing = false;

function sendJson(res, status, body) {
  if (res.destroyed || res.writableEnded) return;
  const raw = Buffer.from(JSON.stringify(body));
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': raw.length,
    'Connection': 'close',
  });
  res.end(raw);
}

function status(res, pid) {
  sendJson(res, 200, {
    ok: true,
    pid,
    port: 8787,
    uptimeSec: 1,
    provider: 'fixture',
    model: 'fixture',
  });
}

function normal(res, method, url) {
  if (method === 'GET' && url === '/api/status') return status(res, process.pid);
  if (method === 'GET' && url === '/api/config') {
    return sendJson(res, 200, { ok: true, config: { marker: 'ipc' } });
  }
  if (method === 'POST' && url === '/api/config') {
    return sendJson(res, 200, { ok: true, saved: true });
  }
  return sendJson(res, 200, { ok: true, path: url });
}

const server = http.createServer((req, res) => {
  const method = req.method || 'GET';
  const url = req.url || '/';
  res.on('error', () => {});
  process.stdout.write('REQ ' + method + ' ' + url + '\n');
  if (req.headers['x-whale-desktop-key'] !== key || req.headers.host !== 'localhost') {
    req.resume();
    req.on('end', () => sendJson(res, 403, { ok: false, error: 'forbidden' }));
    return;
  }
  req.resume();
  req.on('end', () => {
    if ((hold === 'status' && method === 'GET' && url === '/api/status') ||
        (hold === 'write' && method === 'POST' && url === '/api/config')) {
      held = { res, kind: hold };
      process.stdout.write('HELD ' + method + ' ' + url + '\n');
      return;
    }
    normal(res, method, url);
  });
});

server.on('clientError', () => {});
const lines = readline.createInterface({ input: process.stdin });
lines.on('line', (raw) => {
  const parts = raw.trim().split(/\s+/);
  if (parts[0] === 'SHUTDOWN') return shutdown();
  if (!held) return;
  const current = held;
  held = null;
  current.res.on('error', () => {});
  if (parts[0] === 'DROP') {
    current.res.destroy();
    return;
  }
  if (current.kind === 'status') {
    status(current.res, Number(parts[1]));
  } else {
    sendJson(current.res, 200, { ok: true, saved: true });
  }
});

function shutdown() {
  if (closing) return;
  closing = true;
  if (held) {
    held.res.destroy();
    held = null;
  }
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(0), 1500).unref();
}

process.stdin.on('end', shutdown);
server.listen(pipe, () => process.stdout.write('READY\n'));
''';
