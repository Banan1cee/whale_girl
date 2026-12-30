import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:whale_launcher/data/api/desktop_pipe_client.dart';

void main() {
  const String key = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const String path = r'\\.\pipe\whale-0123456789abcdef0123456789abcdef';

  test('constructor validates inputs and never loads Win32 by itself', () {
    expect(
      () => DesktopPipeClient(
        path: r'\\.\pipe\whale-0123456789ABCDEF0123456789abcdef',
        key: key,
        pid: 1,
      ),
      throwsArgumentError,
    );
    expect(
      () => DesktopPipeClient(path: path, key: 'A' * 64, pid: 1),
      throwsArgumentError,
    );
    expect(
      () => DesktopPipeClient(path: path, key: key, pid: 0),
      throwsArgumentError,
    );
    expect(
      () => DesktopPipeClient(path: path, key: key, pid: 0x100000000),
      throwsArgumentError,
    );

    final DesktopPipeClient client =
        DesktopPipeClient(path: path, key: key, pid: 1);
    expect(client, isA<http.BaseClient>());
    client.close();
    client.close();
  });

  test(
    'non-Windows send fails without loading Win32 transport',
    () async {
      final DesktopPipeClient client =
          DesktopPipeClient(path: path, key: key, pid: 1);
      addTearDown(client.close);
      await expectLater(
        client.sendWithTimeout(
          http.Request('GET', Uri.parse('http://localhost/healthz')),
          const Duration(seconds: 1),
        ),
        throwsUnsupportedError,
      );
    },
    skip: Platform.isWindows,
  );

  test('preserves headers and echoes large binary bodies', () async {
    final _PipeTestServer server = await _PipeTestServer.start();
    addTearDown(server.close);
    final DesktopPipeClient client = DesktopPipeClient(
      path: server.path,
      key: server.key,
      pid: server.serverPid,
    );
    addTearDown(client.close);

    final http.Request headersRequest = http.Request(
      'GET',
      Uri.parse('http://127.0.0.1:8787/headers?probe=1'),
    )
      ..headers['Authorization'] = 'Bearer fixture-auth'
      ..headers['X-CSRF-Token'] = 'fixture-csrf'
      ..headers['X-Whale-Desktop-Key'] = 'caller-supplied-key';
    final http.Response headersResponse = await http.Response.fromStream(
      await client.sendWithTimeout(
        headersRequest,
        const Duration(seconds: 5),
      ),
    );
    expect(headersResponse.statusCode, 200);
    final Map<String, dynamic> echoed =
        jsonDecode(headersResponse.body) as Map<String, dynamic>;
    expect(echoed['method'], 'GET');
    expect(echoed['url'], '/headers?probe=1');
    expect(echoed['host'], 'localhost');
    expect(echoed['key'], server.key);
    expect(echoed['authorization'], 'Bearer fixture-auth');
    expect(echoed['csrf'], 'fixture-csrf');
    expect(echoed['connection'], 'close');
    expect(echoed['contentLength'], '0');
    expect(echoed['transferEncoding'], isNull);

    final Uint8List payload = Uint8List.fromList(
      List<int>.generate(
        2 * 1024 * 1024 + 17,
        (int index) => (index * 31 + 7) & 0xff,
      ),
    );
    final http.Response echoResponse = await http.Response.fromStream(
      await client.sendWithTimeout(
        http.Request('POST', Uri.parse('http://localhost/echo'))
          ..headers['Content-Type'] = 'application/octet-stream'
          ..bodyBytes = payload,
        const Duration(seconds: 10),
      ),
    );
    expect(echoResponse.statusCode, 200);
    expect(echoResponse.bodyBytes, orderedEquals(payload));
    expect(
      server.log.where((String line) => line.startsWith('REQ ')),
      <String>['REQ GET /headers?probe=1', 'REQ POST /echo'],
    );
  }, skip: !Platform.isWindows);

  test('supports chunked requests, large chunked responses and protocols',
      () async {
    final _PipeTestServer server = await _PipeTestServer.start();
    addTearDown(server.close);
    final DesktopPipeClient client = DesktopPipeClient(
      path: server.path,
      key: server.key,
      pid: server.serverPid,
    );
    addTearDown(client.close);

    final http.StreamedRequest chunkedRequest = http.StreamedRequest(
      'POST',
      Uri.parse('http://localhost/headers'),
    )
      ..headers['Authorization'] = 'Bearer fixture-auth'
      ..headers['X-CSRF-Token'] = 'fixture-csrf'
      ..headers['X-Whale-Desktop-Key'] = 'caller-supplied-key';
    final Future<http.StreamedResponse> chunkedSending =
        client.sendWithTimeout(chunkedRequest, const Duration(seconds: 5));
    chunkedRequest.sink.add(<int>[0, 1, 2, 255]);
    final Future<void> chunkedClosing = chunkedRequest.sink.close();
    final http.Response headersResponse = await http.Response.fromStream(
      await chunkedSending,
    );
    await chunkedClosing;
    final Map<String, dynamic> echoed =
        jsonDecode(headersResponse.body) as Map<String, dynamic>;
    expect(echoed['transferEncoding'], 'chunked');
    expect(echoed['contentLength'], isNull);
    expect(echoed['key'], server.key);
    expect(echoed['authorization'], 'Bearer fixture-auth');
    expect(echoed['csrf'], 'fixture-csrf');
    expect(echoed['bodyLength'], 4);

    final Uint8List first = Uint8List.fromList(<int>[0, 1, 2, 255]);
    final Uint8List middle = Uint8List.fromList(
      List<int>.generate(
        2 * 1024 * 1024 + 123,
        (int index) => (index * 17 + 3) & 0xff,
      ),
    );
    final Uint8List last = Uint8List.fromList(<int>[254, 253]);
    final BytesBuilder expected = BytesBuilder(copy: false)
      ..add(first)
      ..add(middle)
      ..add(last);

    final http.StreamedRequest echoRequest = http.StreamedRequest(
      'POST',
      Uri.parse('http://localhost/echo?chunked=1'),
    );
    final Future<http.StreamedResponse> echoSending =
        client.sendWithTimeout(echoRequest, const Duration(seconds: 15));
    echoRequest.sink.add(first);
    echoRequest.sink.add(middle);
    echoRequest.sink.add(last);
    final Future<void> echoClosing = echoRequest.sink.close();
    final http.Response echoResponse = await http.Response.fromStream(
      await echoSending,
    );
    await echoClosing;
    expect(echoResponse.statusCode, 200);
    expect(echoResponse.bodyBytes, orderedEquals(expected.takeBytes()));
  }, skip: !Platform.isWindows);

  test('streams chunked response chunks before the server completes', () async {
    final _PipeTestServer server = await _PipeTestServer.start();
    addTearDown(server.close);
    final DesktopPipeClient client = DesktopPipeClient(
      path: server.path,
      key: server.key,
      pid: server.serverPid,
    );
    addTearDown(client.close);

    final http.StreamedResponse response = await client.sendWithTimeout(
      http.Request('GET', Uri.parse('http://localhost/stream-gate')),
      const Duration(seconds: 5),
    );
    final StreamIterator<List<int>> iterator =
        StreamIterator<List<int>>(response.stream);
    addTearDown(iterator.cancel);

    expect(await iterator.moveNext(), isTrue);
    expect(iterator.current, <int>[0, 1, 2, 255]);
    await server.waitForLine('GATE');
    server.go();
    expect(await iterator.moveNext(), isTrue);
    expect(iterator.current, <int>[3, 4, 5, 254]);
    expect(await iterator.moveNext(), isFalse);
  }, skip: !Platform.isWindows);

  test('deadlines cancel pending reads, stalled streams and blocked writes',
      () async {
    final _PipeTestServer server = await _PipeTestServer.start();
    addTearDown(server.close);
    final DesktopPipeClient client = DesktopPipeClient(
      path: server.path,
      key: server.key,
      pid: server.serverPid,
    );
    addTearDown(client.close);

    final Stopwatch slowWatch = Stopwatch()..start();
    await expectLater(
      client.sendWithTimeout(
        http.Request('GET', Uri.parse('http://localhost/slow?ms=2000')),
        const Duration(milliseconds: 150),
      ),
      throwsA(isA<TimeoutException>()),
    );
    expect(slowWatch.elapsed, lessThan(const Duration(seconds: 2)));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(
      server.log.where((String line) => line == 'REQ GET /slow?ms=2000').length,
      1,
    );

    final http.StreamedResponse stalled = await client.sendWithTimeout(
      http.Request('GET', Uri.parse('http://localhost/stall-body?ms=2000')),
      const Duration(milliseconds: 350),
    );
    final StreamIterator<List<int>> iterator =
        StreamIterator<List<int>>(stalled.stream);
    expect(await iterator.moveNext(), isTrue);
    expect(iterator.current, utf8.encode('abc'));
    await expectLater(
      iterator.moveNext(),
      throwsA(isA<TimeoutException>()),
    );
    await iterator.cancel();

    final http.Request blocked = http.Request(
      'POST',
      Uri.parse('http://localhost/no-read'),
    )..bodyBytes = Uint8List(8 * 1024 * 1024);
    await expectLater(
      client.sendWithTimeout(blocked, const Duration(milliseconds: 250)),
      throwsA(isA<TimeoutException>()),
    );
  }, skip: !Platform.isWindows);

  test('immediate close cancels before the worker sends headers', () async {
    final server = await _PipeTestServer.start();
    addTearDown(server.close);
    final client = DesktopPipeClient(
      path: server.path,
      key: server.key,
      pid: server.serverPid,
    );
    final pending =
        client.send(http.Request('GET', Uri.parse('http://localhost/headers')));
    client.close();
    await expectLater(pending, throwsA(isA<http.ClientException>()));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(server.log.where((line) => line.startsWith('REQ ')), isEmpty);
  }, skip: !Platform.isWindows);

  test('close cancels an in-flight request and rejects later requests',
      () async {
    final _PipeTestServer server = await _PipeTestServer.start();
    addTearDown(server.close);
    final DesktopPipeClient client = DesktopPipeClient(
      path: server.path,
      key: server.key,
      pid: server.serverPid,
    );

    final Future<http.StreamedResponse> pending = client.sendWithTimeout(
      http.Request('GET', Uri.parse('http://localhost/slow?ms=3000')),
      const Duration(seconds: 10),
    );
    final Future<void> cancelled = expectLater(
      pending,
      throwsA(isA<http.ClientException>()),
    );
    await server.waitForLine('REQ GET /slow?ms=3000');
    final Stopwatch closeWatch = Stopwatch()..start();
    client.close();
    await cancelled.timeout(const Duration(seconds: 2));
    expect(closeWatch.elapsed, lessThan(const Duration(seconds: 2)));

    await expectLater(
      client.sendWithTimeout(
        http.Request('GET', Uri.parse('http://localhost/headers')),
        const Duration(seconds: 1),
      ),
      throwsA(isA<http.ClientException>()),
    );
  }, skip: !Platform.isWindows);

  test('rejects a mismatched server PID before writing credentials', () async {
    final _PipeTestServer server = await _PipeTestServer.start();
    addTearDown(server.close);
    final DesktopPipeClient client = DesktopPipeClient(
      path: server.path,
      key: server.key,
      pid: server.serverPid + 1,
    );
    addTearDown(client.close);

    await expectLater(
      client.sendWithTimeout(
        http.Request('GET', Uri.parse('http://localhost/headers')),
        const Duration(seconds: 3),
      ),
      throwsA(
        isA<http.ClientException>().having(
          (http.ClientException error) => error.message,
          'message',
          contains('credentials were not sent'),
        ),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(
      server.log.where((String line) => line.startsWith('REQ ')),
      isEmpty,
    );
  }, skip: !Platform.isWindows);

  for (final dropBeforeBody in [false, true]) {
    final phase = dropBeforeBody ? 'body write' : 'first read';
    test('peer closed before $phase fails without replay or timeout', () async {
      final server = await _PipeTestServer.start();
      addTearDown(server.close);
      final client = DesktopPipeClient(
        path: server.path,
        key: server.key,
        pid: server.serverPid,
      );
      addTearDown(client.close);

      // 服务端先确认已断开，再放行下一次 I/O，稳定覆盖同步失败分支。
      final path = dropBeforeBody ? '/drop-before-body' : '/drop';
      final payload = utf8.encode('{"fixture":true}');
      final request =
          http.StreamedRequest('POST', Uri.parse('http://localhost$path'))
            ..contentLength = payload.length;
      final failed = expectLater(
        client.sendWithTimeout(request, const Duration(seconds: 5)),
        throwsA(isA<http.ClientException>().having(
          (error) => error.message,
          'message',
          contains('not replayed'),
        )),
      );
      if (!dropBeforeBody) request.sink.add(payload);
      await server.waitForLine('DROPPED');
      if (dropBeforeBody) request.sink.add(payload);
      await request.sink.close();
      await failed;
      expect(server.log.where((line) => line.startsWith('REQ ')),
          ['REQ POST $path']);
    }, skip: !Platform.isWindows);
  }

  test('disconnect after write is not replayed and missing pipes fail fast',
      () async {
    final _PipeTestServer server = await _PipeTestServer.start();
    addTearDown(server.close);
    final DesktopPipeClient client = DesktopPipeClient(
      path: server.path,
      key: server.key,
      pid: server.serverPid,
    );
    addTearDown(client.close);

    final http.Request dropRequest = http.Request(
      'POST',
      Uri.parse('http://localhost/drop'),
    )
      ..headers['Content-Type'] = 'application/json'
      ..body = '{"fixture":true}';
    // 不控制读写顺序，覆盖正常发送后对端立即断开的场景。
    await expectLater(
      client.sendWithTimeout(dropRequest, const Duration(seconds: 15)),
      throwsA(
        isA<http.ClientException>().having(
          (http.ClientException error) => error.message,
          'message',
          contains('not replayed'),
        ),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(
      server.log.where((String line) => line == 'REQ POST /drop').length,
      1,
    );

    final Random random = Random.secure();
    final String missingPath = '\\\\.\\pipe\\whale-${_hex(random, 16)}';
    final DesktopPipeClient missingClient = DesktopPipeClient(
      path: missingPath,
      key: key,
      pid: 1,
    );
    addTearDown(missingClient.close);
    final Stopwatch watch = Stopwatch()..start();
    await expectLater(
      missingClient.sendWithTimeout(
        http.Request('GET', Uri.parse('http://localhost/headers')),
        const Duration(seconds: 2),
      ),
      throwsA(isA<http.ClientException>()),
    );
    expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
  }, skip: !Platform.isWindows);
}

String _hex(Random source, int byteCount) {
  final StringBuffer output = StringBuffer();
  for (int index = 0; index < byteCount; index++) {
    output.write(source.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return output.toString();
}

String _nodeExecutable() {
  for (final String candidate in <String>[
    '../runtime/node.exe',
    'runtime/node.exe',
  ]) {
    final File file = File(candidate);
    if (file.existsSync()) return file.absolute.path;
  }
  return 'node.exe';
}

final class _PipeTestServer {
  _PipeTestServer._({
    required this.path,
    required this.key,
    required this.serverPid,
    required this.log,
    required Process process,
    required Directory directory,
    required StreamSubscription<String> stdoutSubscription,
    required StreamSubscription<String> stderrSubscription,
    required StreamController<String> lineEvents,
  })  : _process = process,
        _directory = directory,
        _stdoutSubscription = stdoutSubscription,
        _stderrSubscription = stderrSubscription,
        _lineEvents = lineEvents;

  final String path;
  final String key;
  final int serverPid;
  final List<String> log;
  final Process _process;
  final Directory _directory;
  final StreamSubscription<String> _stdoutSubscription;
  final StreamSubscription<String> _stderrSubscription;
  final StreamController<String> _lineEvents;
  bool _closed = false;

  static Future<_PipeTestServer> start() async {
    final Random random = Random.secure();
    final String key = _hex(random, 32);
    final String path = '\\\\.\\pipe\\whale-${_hex(random, 16)}';
    final Directory directory =
        await Directory.systemTemp.createTemp('whale-pipe-test-');
    final File script = File(
      '${directory.path}${Platform.pathSeparator}server.cjs',
    );
    await script.writeAsString(_nodeServerScript);

    final Process process = await Process.start(
      _nodeExecutable(),
      <String>[script.path],
      environment: <String, String>{
        'WHALE_TEST_PIPE': path,
        'WHALE_TEST_KEY': key,
      },
      runInShell: false,
    );
    final Completer<void> ready = Completer<void>();
    final StringBuffer stderr = StringBuffer();
    final StreamController<String> lineEvents =
        StreamController<String>.broadcast();
    final List<String> log = <String>[];
    final StreamSubscription<String> stdoutSubscription = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((String line) {
      log.add(line);
      if (!lineEvents.isClosed) lineEvents.add(line);
      if (line == 'READY' && !ready.isCompleted) {
        ready.complete();
      }
    });
    final StreamSubscription<String> stderrSubscription =
        process.stderr.transform(utf8.decoder).listen(stderr.write);
    unawaited(process.exitCode.then((int code) {
      if (!ready.isCompleted) {
        ready.completeError(
          StateError('node pipe fixture exited early ($code): $stderr'),
        );
      }
    }));

    final _PipeTestServer server = _PipeTestServer._(
      path: path,
      key: key,
      serverPid: process.pid,
      log: log,
      process: process,
      directory: directory,
      stdoutSubscription: stdoutSubscription,
      stderrSubscription: stderrSubscription,
      lineEvents: lineEvents,
    );
    try {
      await ready.future.timeout(const Duration(seconds: 5));
      return server;
    } catch (_) {
      await server.close();
      rethrow;
    }
  }

  void go() {
    _process.stdin.writeln('go');
  }

  Future<void> waitForLine(String prefix) async {
    final Stopwatch watch = Stopwatch()..start();
    while (!log.any((String line) => line.startsWith(prefix))) {
      if (watch.elapsed > const Duration(seconds: 5)) {
        throw TimeoutException('Timed out waiting for "$prefix".');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      _process.stdin.writeln('shutdown');
      await _process.stdin.close();
    } catch (_) {
      // The fixture may already have exited.
    }
    try {
      await _process.exitCode.timeout(const Duration(seconds: 2));
    } on TimeoutException {
      _process.kill();
      await _process.exitCode.timeout(
        const Duration(seconds: 1),
        onTimeout: () => -1,
      );
    }
    await _stdoutSubscription.cancel();
    await _stderrSubscription.cancel();
    await _lineEvents.close();
    try {
      if (await _directory.exists()) {
        await _directory.delete(recursive: true);
      }
    } on FileSystemException {
      // Best-effort test cleanup.
    }
  }
}

const String _nodeServerScript = r'''
'use strict';
const http = require('http');
const key = process.env.WHALE_TEST_KEY;
const pipe = process.env.WHALE_TEST_PIPE;
const server = http.createServer((req, res) => {
  const method = req.method || 'GET';
  const rawUrl = req.url || '/';
  process.stdout.write('REQ ' + method + ' ' + rawUrl + '\n');
  const url = new URL(rawUrl, 'http://localhost');
  if (req.headers.host !== 'localhost' || req.headers['x-whale-desktop-key'] !== key) {
    req.resume();
    res.writeHead(403, { 'Content-Length': '0', 'Connection': 'close' });
    res.end();
    return;
  }
  function drop() {
    const socket = req.socket;
    socket.once('close', () => process.stdout.write('DROPPED\n'));
    res.destroy();
    socket.destroy();
  }
  if (url.pathname === '/drop-before-body') return drop();
  if (url.pathname === '/no-read') {
    return;
  }
  const chunks = [];
  let size = 0;
  req.on('data', (chunk) => {
    chunks.push(chunk);
    size += chunk.length;
  });
  req.on('end', () => {
    const body = Buffer.concat(chunks, size);
    if (url.pathname === '/echo') {
      if (url.searchParams.get('chunked') !== '1') {
        res.writeHead(200, {
          'Content-Type': 'application/octet-stream',
          'Content-Length': String(body.length),
          'Connection': 'close',
        });
        res.end(body);
        return;
      }
      res.writeHead(200, {
        'Content-Type': 'application/octet-stream',
        'Transfer-Encoding': 'chunked',
        'Connection': 'close',
      });
      const step = 64 * 1024 + 17;
      for (let offset = 0; offset < body.length; offset += step) {
        const part = body.subarray(offset, Math.min(offset + step, body.length));
        res.write(part);
      }
      res.end();
      return;
    }
    if (url.pathname === '/headers') {
      const payload = Buffer.from(JSON.stringify({
        method,
        url: rawUrl,
        host: req.headers.host || null,
        key: req.headers['x-whale-desktop-key'] || null,
        authorization: req.headers.authorization || null,
        csrf: req.headers['x-csrf-token'] || null,
        connection: req.headers.connection || null,
        contentLength: req.headers['content-length'] || null,
        transferEncoding: req.headers['transfer-encoding'] || null,
        bodyLength: body.length,
      }));
      res.writeHead(200, {
        'Content-Type': 'application/json',
        'Content-Length': String(payload.length),
        'Connection': 'close',
      });
      res.end(payload);
      return;
    }
    if (url.pathname === '/slow') {
      const ms = Number(url.searchParams.get('ms') || '1000');
      setTimeout(() => {
        if (res.destroyed) return;
        res.writeHead(200, { 'Content-Length': '2', 'Connection': 'close' });
        res.end('ok');
      }, ms);
      return;
    }
    if (url.pathname === '/stream-gate') {
      res.writeHead(200, {
        'Content-Type': 'application/octet-stream',
        'Transfer-Encoding': 'chunked',
        'Connection': 'close',
      });
      const first = Buffer.from([0, 1, 2, 255]);
      const second = Buffer.from([3, 4, 5, 254]);
      res.write(first);
      process.stdout.write('GATE\n');
      let command = '';
      const onData = (chunk) => {
        command += chunk.toString();
        if (!command.includes('go\n')) return;
        process.stdin.removeListener('data', onData);
        res.end(second);
      };
      process.stdin.on('data', onData);
      return;
    }
    if (url.pathname === '/stall-body') {
      const ms = Number(url.searchParams.get('ms') || '2000');
      res.writeHead(200, {
        'Content-Type': 'application/octet-stream',
        'Transfer-Encoding': 'chunked',
        'Connection': 'close',
      });
      res.write('abc');
      setTimeout(() => {
        if (res.destroyed) return;
        res.end();
      }, ms);
      return;
    }
    if (url.pathname === '/drop') return drop();
    res.writeHead(404, { 'Content-Length': '0', 'Connection': 'close' });
    res.end();
  });
});
server.on('clientError', (_, socket) => socket.destroy());
server.listen(pipe, () => process.stdout.write('READY\n'));
let closing = false;
function shutdown() {
  if (closing) return;
  closing = true;
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(0), 500).unref();
}
process.stdin.resume();
process.stdin.on('data', (chunk) => {
  if (chunk.toString().includes('shutdown')) shutdown();
});
process.stdin.on('end', shutdown);
''';
