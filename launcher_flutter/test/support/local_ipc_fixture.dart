import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

final Uint8List fixturePng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
  '/x8AAusB9Y9Z1N8AAAAASUVORK5CYII=',
);

class LocalIpcLog {
  final List<String> requests = <String>[];
  int denied = 0;

  void add(String line) {
    if (line.startsWith('REQ ')) {
      requests.add(line.substring(4));
    } else if (line == 'DENIED') {
      denied++;
    }
  }
}

class LocalIpcFixture {
  LocalIpcFixture._({
    required this.path,
    required this.key,
    required this.serverPid,
    required this.log,
    required Future<void> Function() close,
  }) : _close = close;

  final String path;
  final String key;
  final int serverPid;
  final LocalIpcLog log;
  final Future<void> Function() _close;
  bool _closed = false;

  List<String> get requests => log.requests;
  int get denied => log.denied;

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _close();
  }

  static Future<LocalIpcFixture> start({
    int statusPidDelta = 0,
    bool dropWrite = false,
  }) {
    final source = Random.secure();
    final key = _hex(source, 32);
    if (Platform.isWindows) {
      return _startWindows(
        key: key,
        pipe: '\\\\.\\pipe\\whale-${_hex(source, 16)}',
        statusPidDelta: statusPidDelta,
        dropWrite: dropWrite,
      );
    }
    return _startUnix(
      key: key,
      statusPidDelta: statusPidDelta,
      dropWrite: dropWrite,
    );
  }

  static Future<LocalIpcFixture> _startWindows({
    required String key,
    required String pipe,
    required int statusPidDelta,
    required bool dropWrite,
  }) async {
    final temp = await Directory.systemTemp.createTemp('whale-ipc-node-');
    final script = File(p.join(temp.path, 'server.cjs'));
    await script.writeAsString(_nodeServerScript);
    final log = LocalIpcLog();
    final ready = Completer<void>();
    final errors = StringBuffer();
    final Process child;
    try {
      child = await Process.start(
        _nodeExecutable(),
        <String>[script.path],
        workingDirectory: Directory.current.path,
        environment: <String, String>{
          'WHALE_DESKTOP_PIPE': pipe,
          'WHALE_DESKTOP_KEY': key,
          'WHALE_TEST_STATUS_PID_DELTA': '$statusPidDelta',
          'WHALE_TEST_DROP_WRITE': dropWrite ? '1' : '0',
        },
        runInShell: false,
      );
    } catch (_) {
      await _deleteDirectory(temp);
      rethrow;
    }
    final stdoutSub = child.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      if (line == 'READY') {
        if (!ready.isCompleted) ready.complete();
      } else {
        log.add(line);
      }
    });
    final stderrSub = child.stderr.transform(utf8.decoder).listen(errors.write);
    unawaited(child.exitCode.then((code) {
      if (!ready.isCompleted) {
        ready.completeError(
          StateError('local IPC fixture exited early ($code): $errors'),
        );
      }
    }));
    try {
      await ready.future.timeout(const Duration(seconds: 10));
    } catch (_) {
      child.kill();
      await child.exitCode
          .timeout(const Duration(seconds: 3), onTimeout: () => -1);
      await stdoutSub.cancel();
      await stderrSub.cancel();
      await _deleteDirectory(temp);
      rethrow;
    }
    return LocalIpcFixture._(
      path: pipe,
      key: key,
      serverPid: child.pid,
      log: log,
      close: () async {
        try {
          child.stdin.writeln('shutdown');
          await child.stdin.close();
        } catch (_) {}
        try {
          await child.exitCode.timeout(const Duration(seconds: 3));
        } on TimeoutException {
          child.kill();
          await child.exitCode
              .timeout(const Duration(seconds: 2), onTimeout: () => -1);
        }
        await stdoutSub.cancel();
        await stderrSub.cancel();
        await _deleteDirectory(temp);
      },
    );
  }

  static Future<LocalIpcFixture> _startUnix({
    required String key,
    required int statusPidDelta,
    required bool dropWrite,
  }) async {
    final temp = await Directory.systemTemp.createTemp('whale-ipc-unix-');
    final socketPath = p.join(temp.path, 'kernel.sock');
    final log = LocalIpcLog();
    final server = await HttpServer.bind(
      InternetAddress(socketPath, type: InternetAddressType.unix),
      0,
    );
    final fixturePid = pid;
    final statusPid = fixturePid + statusPidDelta;
    server.listen((request) async {
      final target = request.uri.hasQuery
          ? '${request.uri.path}?${request.uri.query}'
          : request.uri.path;
      log.requests.add('${request.method} $target');
      final suppliedKey = request.headers.value('x-whale-desktop-key');
      final host = request.headers.host;
      if (suppliedKey != key ||
          (host != 'localhost' && host != 'localhost:80')) {
        log.denied++;
        await request.drain<void>();
        await _sendJson(
          request.response,
          403,
          <String, dynamic>{'ok': false, 'error': 'forbidden'},
        );
        return;
      }
      await request.drain<void>();
      if (dropWrite &&
          request.method == 'POST' &&
          request.uri.path == '/api/config') {
        final socket = await request.response.detachSocket(writeHeaders: false);
        socket.destroy();
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/api/status') {
        await _sendJson(request.response, 200, <String, dynamic>{
          'ok': true,
          'pid': statusPid,
          'port': 8787,
          'uptimeSec': 1,
          'provider': 'fixture',
          'model': 'fixture',
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/api/config') {
        await _sendJson(request.response, 200, <String, dynamic>{
          'ok': true,
          'config': <String, dynamic>{'marker': 'ipc'},
        });
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/api/config') {
        await _sendJson(
          request.response,
          200,
          <String, dynamic>{'ok': true, 'saved': true},
        );
        return;
      }
      if (request.method == 'GET' &&
          request.uri.path == '/api/stickers/status') {
        await _sendJson(
          request.response,
          200,
          <String, dynamic>{
            'ok': true,
            'enabled': false,
            'emotions': <Map<String, dynamic>>[
              <String, dynamic>{
                'key': 'dafeiyu',
                'label': '大肥鱼',
                'items': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'id': '001.png',
                    'name': '001.png',
                    'hash': 'a' * 64,
                    'metadata': <String, dynamic>{
                      'enabled': true,
                      'source': 'manual',
                    },
                  },
                ],
              },
            ],
          },
        );
        return;
      }
      if (request.method == 'GET' &&
          request.uri.path == '/api/stickers/image') {
        request.response.statusCode = 200;
        request.response.headers.contentType = ContentType('image', 'png');
        request.response.headers.set(HttpHeaders.connectionHeader, 'close');
        request.response.contentLength = fixturePng.length;
        request.response.add(fixturePng);
        await request.response.close();
        return;
      }
      await _sendJson(
        request.response,
        200,
        <String, dynamic>{'ok': true, 'path': request.uri.path},
      );
    });
    return LocalIpcFixture._(
      path: socketPath,
      key: key,
      serverPid: fixturePid,
      log: log,
      close: () async {
        await server.close(force: true);
        await _deleteDirectory(temp);
      },
    );
  }
}

Future<void> _sendJson(
  HttpResponse response,
  int statusCode,
  Map<String, dynamic> body,
) async {
  final raw = utf8.encode(jsonEncode(body));
  response.statusCode = statusCode;
  response.headers.contentType = ContentType.json;
  response.headers.set(HttpHeaders.connectionHeader, 'close');
  response.contentLength = raw.length;
  response.add(raw);
  await response.close();
}

Future<void> _deleteDirectory(Directory directory) async {
  try {
    if (await directory.exists()) await directory.delete(recursive: true);
  } on FileSystemException {
    // Best-effort cleanup for temp fixtures.
  }
}

String _nodeExecutable() {
  for (final candidate in <String>[
    p.join('..', 'runtime', 'node.exe'),
    p.join('runtime', 'node.exe'),
  ]) {
    final file = File(candidate);
    if (file.existsSync()) return file.absolute.path;
  }
  return 'node.exe';
}

String _hex(Random source, int byteCount) {
  final output = StringBuffer();
  for (var index = 0; index < byteCount; index++) {
    output.write(source.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return output.toString();
}

const String _nodeServerScript = r'''
'use strict';
const http = require('http');
const key = process.env.WHALE_DESKTOP_KEY;
const pipe = process.env.WHALE_DESKTOP_PIPE;
const delta = Number(process.env.WHALE_TEST_STATUS_PID_DELTA || 0);
const dropWrite = process.env.WHALE_TEST_DROP_WRITE === '1';
const png = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
  + '/x8AAusB9Y9Z1N8AAAAASUVORK5CYII=',
  'base64',
);
const statusPid = process.pid + delta;
function sendJson(res, status, body) {
  const raw = Buffer.from(JSON.stringify(body));
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': raw.length,
    'Connection': 'close',
  });
  res.end(raw);
}
const server = http.createServer((req, res) => {
  const method = req.method || 'GET';
  process.stdout.write('REQ ' + method + ' ' + req.url + '\n');
  if (req.headers['x-whale-desktop-key'] !== key || req.headers.host !== 'localhost') {
    process.stdout.write('DENIED\n');
    req.on('end', () => sendJson(res, 403, { ok: false, error: 'forbidden' }));
    req.resume();
    return;
  }
  req.on('end', () => {
    if (method === 'POST' && req.url === '/api/config' && dropWrite) {
      req.socket.destroy();
      return;
    }
    if (method === 'GET' && req.url === '/api/status') {
      sendJson(res, 200, {
        ok: true,
        pid: statusPid,
        port: 8787,
        uptimeSec: 1,
        provider: 'fixture',
        model: 'fixture',
      });
      return;
    }
    if (method === 'GET' && req.url === '/api/config') {
      sendJson(res, 200, { ok: true, config: { marker: 'ipc' } });
      return;
    }
    if (method === 'POST' && req.url === '/api/config') {
      sendJson(res, 200, { ok: true, saved: true });
      return;
    }
    if (method === 'GET' && req.url === '/api/stickers/status') {
      sendJson(res, 200, {
        ok: true,
        enabled: false,
        emotions: [{
          key: 'dafeiyu',
          label: '大肥鱼',
          items: [{
            id: '001.png',
            name: '001.png',
            hash: 'a'.repeat(64),
            metadata: { enabled: true, source: 'manual' },
          }],
        }],
      });
      return;
    }
    if (method === 'GET' && req.url.startsWith('/api/stickers/image')) {
      res.writeHead(200, {
        'Content-Type': 'image/png',
        'Content-Length': png.length,
        'Connection': 'close',
      });
      res.end(png);
      return;
    }
    sendJson(res, 200, { ok: true, path: req.url });
  });
  req.resume();
});
server.on('clientError', () => {});
let closing = false;
function close() {
  if (closing) return;
  closing = true;
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(0), 1500).unref();
}
process.stdin.resume();
process.stdin.on('data', (chunk) => {
  if (chunk.toString().includes('shutdown')) close();
});
process.stdin.on('end', close);
server.listen(pipe, () => process.stdout.write('READY\n'));
''';
