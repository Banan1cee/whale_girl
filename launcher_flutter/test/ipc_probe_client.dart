import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

const String _tokenEnvName = 'WHALE_PROBE_TOKEN';
const String _pipePrefix = r'\\.\pipe\whale-probe-';
const Duration _isolateGuard = Duration(seconds: 1);
const Duration _pollDelay = Duration(milliseconds: 5);
const int _maxResponseBytes = 256 * 1024;
const int _readChunkBytes = 8192;

const int _genericRead = 0x80000000;
const int _genericWrite = 0x40000000;
const int _openExisting = 3;
const int _heapZeroMemory = 0x8;

typedef _CreateFileWNative = IntPtr Function(
  Pointer<Uint16>,
  Uint32,
  Uint32,
  Pointer<Void>,
  Uint32,
  Uint32,
  IntPtr,
);
typedef _CreateFileWDart = int Function(
  Pointer<Uint16>,
  int,
  int,
  Pointer<Void>,
  int,
  int,
  int,
);

typedef _CloseHandleNative = Int32 Function(IntPtr);
typedef _CloseHandleDart = int Function(int);

typedef _WaitNamedPipeWNative = Int32 Function(Pointer<Uint16>, Uint32);
typedef _WaitNamedPipeWDart = int Function(Pointer<Uint16>, int);

typedef _ReadFileNative = Int32 Function(
  IntPtr,
  Pointer<Uint8>,
  Uint32,
  Pointer<Uint32>,
  Pointer<Void>,
);
typedef _ReadFileDart = int Function(
  int,
  Pointer<Uint8>,
  int,
  Pointer<Uint32>,
  Pointer<Void>,
);

typedef _WriteFileNative = Int32 Function(
  IntPtr,
  Pointer<Uint8>,
  Uint32,
  Pointer<Uint32>,
  Pointer<Void>,
);
typedef _WriteFileDart = int Function(
  int,
  Pointer<Uint8>,
  int,
  Pointer<Uint32>,
  Pointer<Void>,
);

typedef _PeekNamedPipeNative = Int32 Function(
  IntPtr,
  Pointer<Void>,
  Uint32,
  Pointer<Uint32>,
  Pointer<Uint32>,
  Pointer<Uint32>,
);
typedef _PeekNamedPipeDart = int Function(
  int,
  Pointer<Void>,
  int,
  Pointer<Uint32>,
  Pointer<Uint32>,
  Pointer<Uint32>,
);

typedef _GetProcessHeapNative = IntPtr Function();
typedef _GetProcessHeapDart = int Function();

typedef _HeapAllocNative = Pointer<Uint8> Function(IntPtr, Uint32, IntPtr);
typedef _HeapAllocDart = Pointer<Uint8> Function(int, int, int);

typedef _HeapFreeNative = Int32 Function(IntPtr, Uint32, Pointer<Void>);
typedef _HeapFreeDart = int Function(int, int, Pointer<Void>);

final class _Kernel32 {
  _Kernel32() : _library = DynamicLibrary.open('kernel32.dll') {
    createFileW = _library.lookupFunction<_CreateFileWNative, _CreateFileWDart>(
      'CreateFileW',
    );
    closeHandle = _library.lookupFunction<_CloseHandleNative, _CloseHandleDart>(
      'CloseHandle',
      isLeaf: true,
    );
    waitNamedPipeW =
        _library.lookupFunction<_WaitNamedPipeWNative, _WaitNamedPipeWDart>(
      'WaitNamedPipeW',
    );
    readFile = _library.lookupFunction<_ReadFileNative, _ReadFileDart>(
      'ReadFile',
    );
    writeFile = _library.lookupFunction<_WriteFileNative, _WriteFileDart>(
      'WriteFile',
    );
    peekNamedPipe =
        _library.lookupFunction<_PeekNamedPipeNative, _PeekNamedPipeDart>(
      'PeekNamedPipe',
    );
    getProcessHeap =
        _library.lookupFunction<_GetProcessHeapNative, _GetProcessHeapDart>(
      'GetProcessHeap',
      isLeaf: true,
    );
    heapAlloc = _library.lookupFunction<_HeapAllocNative, _HeapAllocDart>(
      'HeapAlloc',
      isLeaf: true,
    );
    heapFree = _library.lookupFunction<_HeapFreeNative, _HeapFreeDart>(
      'HeapFree',
      isLeaf: true,
    );
  }

  final DynamicLibrary _library;
  late final _CreateFileWDart createFileW;
  late final _CloseHandleDart closeHandle;
  late final _WaitNamedPipeWDart waitNamedPipeW;
  late final _ReadFileDart readFile;
  late final _WriteFileDart writeFile;
  late final _PeekNamedPipeDart peekNamedPipe;
  late final _GetProcessHeapDart getProcessHeap;
  late final _HeapAllocDart heapAlloc;
  late final _HeapFreeDart heapFree;
}

final class _NativeMemory {
  _NativeMemory(this._api) : _heap = _api.getProcessHeap();

  final _Kernel32 _api;
  final int _heap;

  Pointer<T> allocate<T extends NativeType>(int byteLength) {
    final Pointer<Uint8> raw = _api.heapAlloc(
      _heap,
      _heapZeroMemory,
      byteLength,
    );
    if (raw.address == 0) {
      throw const _ProbeException('native allocation failed');
    }
    return raw.cast<T>();
  }

  void free(Pointer<NativeType> pointer) {
    _api.heapFree(_heap, 0, pointer.cast<Void>());
  }
}

final class _ProbeException implements Exception {
  const _ProbeException(this.message);

  final String message;
}

final class _ProbeTimeoutException implements Exception {
  const _ProbeTimeoutException();
}

final class _PipeDisconnectedException implements Exception {
  const _PipeDisconnectedException();
}

final class _HttpResponse {
  const _HttpResponse(this.statusCode, this.body);

  final int statusCode;
  final Uint8List body;
}

Future<void> main(List<String> args) async {
  if (!Platform.isWindows) {
    stderr.writeln('Windows only.');
    exitCode = 2;
    return;
  }
  if (args.length != 1 || !_isNamedPipePath(args.single)) {
    stderr.writeln('Usage: dart test/ipc_probe_client.dart <pipePath>');
    exitCode = 64;
    return;
  }

  final String? token = _readProbeToken();
  if (token == null || !_isUsableHeaderValue(token)) {
    stderr.writeln('$_tokenEnvName is missing or invalid.');
    exitCode = 2;
    return;
  }

  final String pipePath = args.single;
  try {
    final List<String> results = await Future.wait<String>(<Future<String>>[
      _runProbe(
        pipePath: pipePath,
        token: token,
        method: 'GET',
        target: '/healthz',
        verify: _verifyHealthz,
      ),
      _runProbe(
        pipePath: pipePath,
        token: token,
        method: 'POST',
        target: '/api/bridge/heartbeat',
        body: Uint8List.fromList(utf8.encode('{}')),
        verify: _verifyHeartbeat,
      ),
      _runProbe(
        pipePath: pipePath,
        token: token,
        method: 'GET',
        target: '/probe/bytes',
        verify: _verifyBytes,
      ),
    ]);
    for (final String result in results) {
      stdout.writeln(result);
    }
    stdout.writeln('PASS concurrent named-pipe probe (3 requests)');
    for (final drop in [true, false]) {
      final request = _buildRequest(
        method: drop ? 'POST' : 'GET',
        target: drop ? '/probe/drop' : '/probe/slow',
        token: token,
        body: drop ? Uint8List.fromList(utf8.encode('{}')) : null,
      );
      try {
        await _exchangeOnce(pipePath, request, timeoutMs: drop ? 4000 : 150);
      } on _ProbeException catch (error) {
        final expected = drop ? 'disconnected' : 'timed out';
        if (!error.message.contains(expected)) rethrow;
        stdout.writeln('PASS Dart $expected without replay');
        continue;
      }
      throw const _ProbeException('missing transport failure');
    }
  } on _ProbeException catch (error) {
    stderr.writeln('FAIL: ${error.message}');
    exitCode = 1;
  } catch (_) {
    stderr.writeln('FAIL: named-pipe probe failed.');
    exitCode = 1;
  }
}

String? _readProbeToken() {
  final Map<String, String> environment = Platform.environment;
  final String? exact = environment[_tokenEnvName];
  if (exact != null) {
    return exact;
  }
  for (final MapEntry<String, String> entry in environment.entries) {
    if (entry.key.toUpperCase() == _tokenEnvName) {
      return entry.value;
    }
  }
  return null;
}

bool _isNamedPipePath(String path) {
  return path.length > _pipePrefix.length &&
      path.toLowerCase().startsWith(_pipePrefix);
}

bool _isUsableHeaderValue(String value) {
  if (value.isEmpty) {
    return false;
  }
  for (final int codeUnit in value.codeUnits) {
    if (codeUnit < 0x21 || codeUnit > 0x7e) {
      return false;
    }
  }
  return true;
}

Future<String> _runProbe({
  required String pipePath,
  required String token,
  required String method,
  required String target,
  Uint8List? body,
  required String Function(_HttpResponse response) verify,
}) async {
  final Uint8List request = _buildRequest(
    method: method,
    target: target,
    token: token,
    body: body,
  );
  final Uint8List rawResponse = await _exchangeOnce(pipePath, request);
  return verify(_parseHttpResponse(rawResponse));
}

Uint8List _buildRequest({
  required String method,
  required String target,
  required String token,
  Uint8List? body,
}) {
  final StringBuffer head = StringBuffer()
    ..write('$method $target HTTP/1.1\r\n')
    ..write('Host: localhost\r\n')
    ..write('x-bot-token: $token\r\n')
    ..write('x-whale-bridge: 1\r\n')
    ..write('Connection: close\r\n')
    ..write('Accept: application/json\r\n');
  if (body != null) {
    head
      ..write('Content-Type: application/json\r\n')
      ..write('Content-Length: ${body.length}\r\n');
  }
  head.write('\r\n');

  final BytesBuilder request = BytesBuilder(copy: true)
    ..add(utf8.encode(head.toString()));
  if (body != null) {
    request.add(body);
  }
  return request.takeBytes();
}

Future<Uint8List> _exchangeOnce(String pipePath, Uint8List request,
    {int timeoutMs = 4000}) async {
  final List<Object?> outcome;
  try {
    outcome = await Isolate.run<List<Object?>>(
      () => _pipeWorker(pipePath, request, timeoutMs),
    ).timeout(
      Duration(milliseconds: timeoutMs + _isolateGuard.inMilliseconds),
    );
  } on TimeoutException {
    throw const _ProbeException('named-pipe request timed out');
  } catch (_) {
    throw const _ProbeException('named-pipe isolate failed');
  }

  final Object? kind = outcome.isEmpty ? null : outcome[0];
  final Object? payload = outcome.length > 1 ? outcome[1] : null;
  if (kind == 0 && payload is Uint8List) {
    return payload;
  }
  if (kind == 1) {
    throw const _ProbeException('named-pipe request timed out');
  }
  if (kind == 2) {
    throw const _ProbeException(
      'named pipe disconnected before a response; request was not replayed',
    );
  }
  if (kind == 3 && payload is String) {
    throw _ProbeException(payload);
  }
  throw const _ProbeException('named-pipe worker returned an invalid result');
}

Future<List<Object?>> _pipeWorker(
  String pipePath,
  Uint8List request,
  int timeoutMs,
) async {
  try {
    final Uint8List response =
        await _exchangeWithWin32(pipePath, request, timeoutMs);
    return <Object?>[0, response];
  } on _ProbeTimeoutException {
    return <Object?>[1];
  } on _PipeDisconnectedException {
    return <Object?>[2];
  } on _ProbeException catch (error) {
    return <Object?>[3, error.message];
  } catch (_) {
    return <Object?>[3, 'unexpected named-pipe I/O failure'];
  }
}

Future<Uint8List> _exchangeWithWin32(
  String pipePath,
  Uint8List request,
  int timeoutMs,
) async {
  final _Kernel32 api = _Kernel32();
  final _NativeMemory memory = _NativeMemory(api);
  final Stopwatch stopwatch = Stopwatch()..start();
  final int deadlineMicros = stopwatch.elapsedMicroseconds + timeoutMs * 1000;

  int? pipeHandle;
  try {
    pipeHandle =
        await _openPipe(api, memory, pipePath, stopwatch, deadlineMicros);
    _writeAll(api, memory, pipeHandle, request);
    final Uint8List response = await _readUntilClosed(
      api,
      memory,
      pipeHandle,
      stopwatch,
      deadlineMicros,
    );
    if (response.isEmpty) {
      throw const _PipeDisconnectedException();
    }
    return response;
  } finally {
    if (pipeHandle != null && pipeHandle != 0 && pipeHandle != -1) {
      api.closeHandle(pipeHandle);
    }
  }
}

Future<int> _openPipe(
  _Kernel32 api,
  _NativeMemory memory,
  String pipePath,
  Stopwatch stopwatch,
  int deadlineMicros,
) async {
  final Pointer<Uint16> pathPtr = _toNativeUtf16(memory, pipePath);
  final Pointer<Void> nullSecurity = Pointer<Void>.fromAddress(0);
  try {
    while (true) {
      final int handle = api.createFileW(
        pathPtr,
        _genericRead | _genericWrite,
        0,
        nullSecurity,
        _openExisting,
        0,
        0,
      );
      if (handle != 0 && handle != -1) {
        return handle;
      }
      final int waitMs = _remainingWaitMilliseconds(
        stopwatch,
        deadlineMicros,
        100,
      );
      api.waitNamedPipeW(pathPtr, waitMs);
      await Future<void>.delayed(_pollDelay);
    }
  } finally {
    memory.free(pathPtr);
  }
}

void _writeAll(
  _Kernel32 api,
  _NativeMemory memory,
  int pipeHandle,
  Uint8List request,
) {
  final Pointer<Uint8> nativeRequest = memory.allocate<Uint8>(request.length);
  final Pointer<Uint32> writtenPtr = memory.allocate<Uint32>(4);
  final Pointer<Void> nullOverlapped = Pointer<Void>.fromAddress(0);
  try {
    for (int index = 0; index < request.length; index++) {
      nativeRequest[index] = request[index];
    }
    int written = 0;
    while (written < request.length) {
      writtenPtr.value = 0;
      final int ok = api.writeFile(
        pipeHandle,
        nativeRequest + written,
        request.length - written,
        writtenPtr,
        nullOverlapped,
      );
      final int count = writtenPtr.value;
      if (ok == 0 || count == 0) {
        throw const _PipeDisconnectedException();
      }
      written += count;
    }
  } finally {
    memory.free(nativeRequest);
    memory.free(writtenPtr);
  }
}

Future<Uint8List> _readUntilClosed(
  _Kernel32 api,
  _NativeMemory memory,
  int pipeHandle,
  Stopwatch stopwatch,
  int deadlineMicros,
) async {
  final Pointer<Uint8> chunk = memory.allocate<Uint8>(_readChunkBytes);
  final Pointer<Uint32> available = memory.allocate<Uint32>(4);
  final Pointer<Uint32> transferred = memory.allocate<Uint32>(4);
  final Pointer<Void> nullVoid = Pointer<Void>.fromAddress(0);
  final Pointer<Uint32> nullUint32 = Pointer<Uint32>.fromAddress(0);
  final BytesBuilder response = BytesBuilder(copy: true);
  try {
    while (true) {
      _remainingWaitMilliseconds(stopwatch, deadlineMicros, 0);
      available.value = 0;
      final int peeked = api.peekNamedPipe(
        pipeHandle,
        nullVoid,
        0,
        nullUint32,
        available,
        nullUint32,
      );
      if (peeked == 0) {
        break;
      }

      final int ready = available.value;
      if (ready > 0) {
        final int remaining = _maxResponseBytes - response.length;
        if (remaining <= 0) {
          throw const _ProbeException(
            'named-pipe response exceeded size limit',
          );
        }
        int count = ready;
        if (count > _readChunkBytes) {
          count = _readChunkBytes;
        }
        if (count > remaining) {
          count = remaining;
        }
        transferred.value = 0;
        final int read = api.readFile(
          pipeHandle,
          chunk,
          count,
          transferred,
          nullVoid,
        );
        final int got = transferred.value;
        if (read == 0 || got == 0) {
          break;
        }
        response.add(chunk.asTypedList(got));
        if (response.length >= _maxResponseBytes) {
          throw const _ProbeException(
            'named-pipe response exceeded size limit',
          );
        }
      } else {
        await Future<void>.delayed(_pollDelay);
      }
    }
  } finally {
    memory.free(chunk);
    memory.free(available);
    memory.free(transferred);
  }
  return response.takeBytes();
}

Pointer<Uint16> _toNativeUtf16(_NativeMemory memory, String value) {
  final List<int> codeUnits = value.codeUnits;
  final Pointer<Uint16> pointer =
      memory.allocate<Uint16>((codeUnits.length + 1) * 2);
  for (int index = 0; index < codeUnits.length; index++) {
    pointer[index] = codeUnits[index];
  }
  pointer[codeUnits.length] = 0;
  return pointer;
}

int _remainingWaitMilliseconds(
  Stopwatch stopwatch,
  int deadlineMicros,
  int cap,
) {
  final int remainingMicros = deadlineMicros - stopwatch.elapsedMicroseconds;
  if (remainingMicros <= 0) {
    throw const _ProbeTimeoutException();
  }
  final int milliseconds = (remainingMicros + 999) ~/ 1000;
  if (cap > 0 && milliseconds > cap) {
    return cap;
  }
  return milliseconds;
}

_HttpResponse _parseHttpResponse(Uint8List raw) {
  final int headerEnd = _indexOfHeaderEnd(raw);
  if (headerEnd < 0) {
    throw const _ProbeException(
      'HTTP response headers were incomplete or the pipe closed early',
    );
  }

  final String headerText = ascii.decode(
    Uint8List.sublistView(raw, 0, headerEnd),
    allowInvalid: true,
  );
  final List<String> lines = headerText.split('\r\n');
  final RegExpMatch? statusMatch =
      RegExp(r'^HTTP/\d(?:\.\d)?\s+(\d{3})(?:\s|$)').firstMatch(lines.first);
  final String? statusText = statusMatch?.group(1);
  final int? statusCode = statusText == null ? null : int.tryParse(statusText);
  if (statusCode == null) {
    throw const _ProbeException('HTTP response status line is invalid');
  }

  int? contentLength;
  for (final String line in lines.skip(1)) {
    final int colon = line.indexOf(':');
    if (colon <= 0) {
      continue;
    }
    if (line.substring(0, colon).trim().toLowerCase() == 'content-length') {
      contentLength = int.tryParse(line.substring(colon + 1).trim());
    }
  }
  if (contentLength == null || contentLength < 0) {
    throw const _ProbeException('HTTP response is missing Content-Length');
  }

  final Uint8List body = Uint8List.sublistView(raw, headerEnd + 4);
  if (body.length != contentLength) {
    throw const _ProbeException(
      'HTTP response body was incomplete or had an unexpected length',
    );
  }
  return _HttpResponse(statusCode, body);
}

int _indexOfHeaderEnd(Uint8List raw) {
  for (int index = 0; index <= raw.length - 4; index++) {
    if (raw[index] == 0x0d &&
        raw[index + 1] == 0x0a &&
        raw[index + 2] == 0x0d &&
        raw[index + 3] == 0x0a) {
      return index;
    }
  }
  return -1;
}

void _expectSuccess(_HttpResponse response, String label) {
  if (response.statusCode < 200 || response.statusCode >= 300) {
    throw _ProbeException('$label returned HTTP ${response.statusCode}');
  }
}

String _verifyHealthz(_HttpResponse response) {
  _expectSuccess(response, 'GET /healthz');
  final Object? decoded;
  try {
    decoded = jsonDecode(utf8.decode(response.body));
  } on FormatException {
    throw const _ProbeException('GET /healthz response is not valid JSON');
  }
  if (decoded is! Map<String, Object?> || decoded['service'] != 'whale-girl') {
    throw const _ProbeException(
      'GET /healthz did not return service whale-girl',
    );
  }
  return 'PASS GET /healthz -> HTTP ${response.statusCode}, service=whale-girl';
}

String _verifyHeartbeat(_HttpResponse response) {
  _expectSuccess(response, 'POST /api/bridge/heartbeat');
  return 'PASS POST /api/bridge/heartbeat -> HTTP ${response.statusCode}';
}

String _verifyBytes(_HttpResponse response) {
  _expectSuccess(response, 'GET /probe/bytes');
  if (response.body.length != 16384) {
    throw _ProbeException(
      'GET /probe/bytes returned ${response.body.length} bytes instead of 16384',
    );
  }
  for (final int byte in response.body) {
    if (byte != 0x42) {
      throw const _ProbeException('GET /probe/bytes body is not all B bytes');
    }
  }
  return 'PASS GET /probe/bytes -> HTTP ${response.statusCode}, 16384 bytes B';
}
