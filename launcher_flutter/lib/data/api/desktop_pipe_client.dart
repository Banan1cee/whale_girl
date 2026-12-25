import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;

const int _pipeIoChunkSize = 64 * 1024;
const int _nativeIoBufferSize = _pipeIoChunkSize + 64;
const int _maxResponseHeaderBytes = 64 * 1024;
const int _maxChunkLineBytes = 8 * 1024;
const int _pollIntervalMicros = 2000;

const int _messageReady = 0;
const int _messageHeaders = 1;
const int _messageChunk = 2;
const int _messageDone = 3;
const int _messageError = 4;
const int _messageBodyAck = 5;

const int _opBodyChunk = 10;
const int _opBodyDone = 11;
const int _opBodyError = 12;
const int _opCancel = 13;
const int _opReadNext = 14;
const int _opGo = 15;

const int _errorTimeout = 1;
const int _errorCancelled = 2;
const int _errorDisconnected = 3;
const int _errorProtocol = 4;
const int _errorTransport = 5;
const int _errorInternal = 6;

const int _genericRead = 0x80000000;
const int _genericWrite = 0x40000000;
const int _openExisting = 3;
const int _fileFlagOverlapped = 0x40000000;
const int _heapZeroMemory = 0x8;

const int _waitObject0 = 0;
const int _waitTimeout = 0x102;

const int _statusSuccess = 0;
const int _statusPending = 0x103;
const int _statusBufferOverflow = 0x80000005;
const int _statusEndOfFile = 0xC0000011;
const int _statusPipeDisconnected = 0xC00000B0;
const int _statusPipeClosing = 0xC00000B1;
const int _statusCancelled = 0xC0000120;
const int _statusPipeBroken = 0xC000014B;
const int _overlappedSentinel = 0x7FFFFFFF;

bool _isClosedStatus(int status) =>
    status == _statusEndOfFile ||
    status == _statusPipeDisconnected ||
    status == _statusPipeClosing ||
    status == _statusPipeBroken ||
    status == _statusCancelled;

final Uint8List _crlfBytes = Uint8List.fromList(const <int>[13, 10]);
final Uint8List _chunkTerminator = Uint8List.fromList(const <int>[
  48, 13, 10, 13, 10, // 0\r\n\r\n
]);

final class DesktopPipeClient extends http.BaseClient {
  DesktopPipeClient({
    required String path,
    required String key,
    required int pid,
  })  : _path = _validatePath(path),
        _key = _validateKey(key),
        _pid = _validatePid(pid);

  static const Duration defaultTimeout = Duration(seconds: 60);

  final String _path;
  final String _key;
  final int _pid;
  final Set<_PipeRequestSession> _sessions = <_PipeRequestSession>{};
  bool _closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      sendWithTimeout(request, defaultTimeout);

  Future<http.StreamedResponse> sendWithTimeout(
    http.BaseRequest request,
    Duration timeout,
  ) async {
    if (_closed) {
      throw http.ClientException(
        'Desktop named-pipe client is closed.',
        request.url,
      );
    }
    if (timeout.isNegative) {
      throw ArgumentError.value(timeout, 'timeout', 'Must not be negative.');
    }
    if (!Platform.isWindows) {
      throw UnsupportedError(
        'Desktop named-pipe transport is only available on Windows.',
      );
    }

    final http.ByteStream body = request.finalize();
    final _SerializedRequest serialized = _serializeRequest(request, _key);
    final _PipeRequestSession session = _PipeRequestSession(
      owner: this,
      request: request,
      body: body,
      serialized: serialized,
      timeout: timeout,
    );
    _sessions.add(session);
    return session.start();
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    final List<_PipeRequestSession> sessions =
        _sessions.toList(growable: false);
    _sessions.clear();
    for (final _PipeRequestSession session in sessions) {
      session.cancelForClose();
    }
  }

  void _removeSession(_PipeRequestSession session) {
    _sessions.remove(session);
  }
}

final class _SerializedRequest {
  const _SerializedRequest({
    required this.headerBytes,
    required this.contentLength,
  });

  final Uint8List headerBytes;
  final int? contentLength;
}

final class _PipeRequestSession {
  _PipeRequestSession({
    required this.owner,
    required this.request,
    required this.body,
    required this.serialized,
    required this.timeout,
  });

  final DesktopPipeClient owner;
  final http.BaseRequest request;
  final http.ByteStream body;
  final _SerializedRequest serialized;
  final Duration timeout;

  final ReceivePort _fromWorker = ReceivePort();
  final Completer<http.StreamedResponse> _responseCompleter =
      Completer<http.StreamedResponse>();
  final Completer<void> _cancelled = Completer<void>();

  StreamController<Uint8List>? _responseController;
  StreamSubscription<Object?>? _workerSubscription;
  Timer? _guardTimer;
  Timer? _cancelAckTimer;
  SendPort? _toWorker;
  Completer<void>? _pendingBodyAck;
  Uint8List? _pendingResponseChunk;
  bool _responseStarted = false;
  bool _bodyPumpStarted = false;
  bool _readOutstanding = false;
  bool _cancelSent = false;
  bool _terminated = false;
  bool _cleanedUp = false;

  Future<http.StreamedResponse> start() {
    _guardTimer = Timer(
      timeout + const Duration(seconds: 2),
      () {
        _terminate(
          TimeoutException(
            'Desktop named-pipe request timed out.',
            timeout,
          ),
          sendCancel: true,
        );
      },
    );
    _workerSubscription = _fromWorker.listen(_onWorkerMessage);

    Isolate.spawn<List<Object?>>(
      _desktopPipeWorker,
      <Object?>[
        _fromWorker.sendPort,
        owner._path,
        owner._pid,
        request.method,
        serialized.headerBytes,
        serialized.contentLength != null,
        serialized.contentLength ?? -1,
        timeout.inMicroseconds,
      ],
    ).then<void>(
      (Isolate isolate) {},
      onError: (Object error, StackTrace stackTrace) {
        if (_terminated) {
          _finalizeDeferredCleanup();
        } else {
          _terminate(
            http.ClientException(
              'Unable to start the desktop named-pipe worker.',
              request.url,
            ),
            sendCancel: false,
          );
        }
      },
    );

    return _responseCompleter.future;
  }

  void cancelForClose() {
    _terminate(
      http.ClientException(
        'Desktop named-pipe client is closed.',
        request.url,
      ),
      sendCancel: true,
    );
  }

  void _onWorkerMessage(Object? raw) {
    if (raw is! List<Object?> || raw.isEmpty) {
      if (_terminated) {
        _finalizeDeferredCleanup();
      } else {
        _terminate(
          http.ClientException(
            'Desktop named-pipe worker returned an invalid message.',
            request.url,
          ),
          sendCancel: true,
        );
      }
      return;
    }

    final int kind = raw[0] as int;
    if (kind == _messageReady) {
      _toWorker = raw[1] as SendPort;
      if (_terminated) {
        _sendCancelIfReady();
      } else {
        _toWorker!.send(<Object?>[_opGo]);
        _startBodyPump();
      }
      return;
    }
    if (kind == _messageDone || kind == _messageError) {
      if (_terminated) {
        _finalizeDeferredCleanup();
        return;
      }
      if (kind == _messageDone) {
        _finishNormally();
      } else {
        _terminate(
          _mapWorkerError(raw[1] as int, raw[2] as String),
          sendCancel: false,
        );
      }
      return;
    }
    if (_terminated) return;
    if (kind == _messageBodyAck) {
      final Completer<void>? ack = _pendingBodyAck;
      if (ack != null && !ack.isCompleted) {
        ack.complete();
      }
      return;
    }
    if (kind == _messageHeaders) {
      _handleHeaders(raw);
      return;
    }
    if (kind == _messageChunk) {
      _handleResponseChunk(raw[1] as Uint8List);
      return;
    }
    _terminate(
      http.ClientException(
        'Desktop named-pipe worker returned an unknown message.',
        request.url,
      ),
      sendCancel: true,
    );
  }

  Object _mapWorkerError(int kind, String message) {
    switch (kind) {
      case _errorTimeout:
        return TimeoutException(message, timeout);
      case _errorCancelled:
        return http.ClientException(
          'Desktop named-pipe request was cancelled.',
          request.url,
        );
      case _errorDisconnected:
      case _errorProtocol:
      case _errorTransport:
        return http.ClientException(message, request.url);
      case _errorInternal:
      default:
        return http.ClientException(
          'Desktop named-pipe transport failed.',
          request.url,
        );
    }
  }

  void _startBodyPump() {
    if (_bodyPumpStarted || _terminated) return;
    _bodyPumpStarted = true;
    unawaited(_pumpRequestBody());
  }

  Future<void> _pumpRequestBody() async {
    final StreamIterator<List<int>> iterator = StreamIterator<List<int>>(body);
    unawaited(
      _cancelled.future.then<void>((_) async {
        try {
          await iterator.cancel();
        } catch (_) {
          // The session is already ending; cancellation errors are irrelevant.
        }
      }),
    );

    try {
      while (!_terminated) {
        final bool hasNext = await iterator.moveNext();
        if (!hasNext || _terminated) break;
        final List<int> chunk = iterator.current;
        if (chunk.isEmpty) continue;

        int offset = 0;
        while (offset < chunk.length && !_terminated) {
          final int length = math.min(_pipeIoChunkSize, chunk.length - offset);
          final Uint8List slice = chunk is Uint8List
              ? Uint8List.sublistView(chunk, offset, offset + length)
              : Uint8List.fromList(chunk.sublist(offset, offset + length));
          offset += length;

          final Completer<void> ack = Completer<void>();
          _pendingBodyAck = ack;
          _toWorker!.send(<Object?>[_opBodyChunk, slice]);
          await ack.future;
          _pendingBodyAck = null;
        }
      }
      if (!_terminated) {
        _toWorker!.send(<Object?>[_opBodyDone]);
      }
    } catch (_) {
      if (!_terminated) {
        _toWorker?.send(<Object?>[_opBodyError]);
      }
    } finally {
      try {
        await iterator.cancel();
      } catch (_) {
        // Ignore cancellation errors after the body stream is no longer used.
      }
    }
  }

  void _handleHeaders(List<Object?> message) {
    if (_responseStarted || _terminated) {
      _terminate(
        http.ClientException(
          'Desktop named-pipe worker sent duplicate response headers.',
          request.url,
        ),
        sendCancel: true,
      );
      return;
    }

    final Map<Object?, Object?> incomingHeaders =
        message[3] as Map<Object?, Object?>;
    final Map<String, String> headers = <String, String>{};
    incomingHeaders.forEach((Object? key, Object? value) {
      headers[key! as String] = value! as String;
    });

    final StreamController<Uint8List> controller = StreamController<Uint8List>(
      sync: true,
      onListen: _requestNextResponseChunk,
      onResume: _onResponseResume,
      onCancel: _onResponseCancel,
    );
    _responseController = controller;
    _responseStarted = true;
    _responseCompleter.complete(
      http.StreamedResponse(
        controller.stream,
        message[1] as int,
        contentLength: message[4] as int?,
        request: request,
        headers: headers,
        isRedirect: message[5] as bool,
        persistentConnection: false,
        reasonPhrase: message[2] as String?,
      ),
    );
  }

  void _requestNextResponseChunk() {
    if (_terminated || _readOutstanding || _pendingResponseChunk != null) {
      return;
    }
    final SendPort? worker = _toWorker;
    if (worker == null) return;
    _readOutstanding = true;
    worker.send(<Object?>[_opReadNext]);
  }

  void _handleResponseChunk(Uint8List chunk) {
    if (_terminated) return;
    _readOutstanding = false;
    final StreamController<Uint8List>? controller = _responseController;
    if (controller == null || controller.isClosed) return;
    if (chunk.isEmpty) {
      _requestNextResponseChunk();
      return;
    }
    if (controller.isPaused) {
      _pendingResponseChunk = chunk;
      return;
    }
    controller.add(chunk);
    if (!_terminated && !controller.isPaused) {
      _requestNextResponseChunk();
    }
  }

  void _onResponseResume() {
    if (_terminated) return;
    final Uint8List? pending = _pendingResponseChunk;
    _pendingResponseChunk = null;
    final StreamController<Uint8List>? controller = _responseController;
    if (controller == null || controller.isClosed) return;
    if (pending != null) {
      controller.add(pending);
      if (_terminated || controller.isPaused) return;
    }
    _requestNextResponseChunk();
  }

  void _onResponseCancel() {
    _terminate(
      http.ClientException(
        'Desktop named-pipe response stream was cancelled.',
        request.url,
      ),
      sendCancel: true,
      emitStreamError: false,
    );
  }

  void _finishNormally() {
    if (_terminated) return;
    _terminated = true;
    _readOutstanding = false;
    if (!_responseCompleter.isCompleted) {
      _responseCompleter.completeError(
        http.ClientException(
          'Desktop named-pipe worker finished before response headers.',
          request.url,
        ),
      );
    }
    final StreamController<Uint8List>? controller = _responseController;
    if (controller != null && !controller.isClosed) {
      controller.close();
    }
    _beginTermination(sendCancel: false);
  }

  void _terminate(
    Object error, {
    required bool sendCancel,
    bool emitStreamError = true,
  }) {
    if (_terminated) return;
    _terminated = true;
    _readOutstanding = false;
    if (!_responseCompleter.isCompleted) {
      _responseCompleter.completeError(error);
    } else if (_responseStarted && emitStreamError) {
      final StreamController<Uint8List>? controller = _responseController;
      if (controller != null && !controller.isClosed) {
        if (controller.hasListener) {
          controller.addError(error);
        }
        controller.close();
      }
    }
    _beginTermination(sendCancel: sendCancel);
  }

  void _beginTermination({required bool sendCancel}) {
    _guardTimer?.cancel();
    _guardTimer = null;
    _readOutstanding = false;
    _pendingResponseChunk = null;
    if (!_cancelled.isCompleted) {
      _cancelled.complete();
    }
    final Completer<void>? ack = _pendingBodyAck;
    if (ack != null && !ack.isCompleted) {
      ack.complete();
    }
    _pendingBodyAck = null;

    if (!sendCancel) {
      _finalizeDeferredCleanup();
      return;
    }
    _sendCancelIfReady();
    _cancelAckTimer ??= Timer(
      const Duration(seconds: 2),
      _finalizeDeferredCleanup,
    );
  }

  void _sendCancelIfReady() {
    final SendPort? worker = _toWorker;
    if (!_terminated || worker == null || _cancelSent) return;
    _cancelSent = true;
    worker.send(<Object?>[_opCancel]);
  }

  void _finalizeDeferredCleanup() {
    if (_cleanedUp) return;
    _cleanedUp = true;
    _guardTimer?.cancel();
    _guardTimer = null;
    _cancelAckTimer?.cancel();
    _cancelAckTimer = null;
    if (!_cancelled.isCompleted) {
      _cancelled.complete();
    }
    final Completer<void>? ack = _pendingBodyAck;
    if (ack != null && !ack.isCompleted) {
      ack.complete();
    }
    _pendingBodyAck = null;
    _toWorker = null;
    final StreamSubscription<Object?>? subscription = _workerSubscription;
    _workerSubscription = null;
    if (subscription != null) {
      unawaited(subscription.cancel());
    }
    _fromWorker.close();
    owner._removeSession(this);
  }
}

String _validatePath(String path) {
  const String prefix = r'\\.\pipe\whale-';
  if (!path.startsWith(prefix) ||
      path.length != prefix.length + 32 ||
      !_isLowerHex(path.substring(prefix.length), 32)) {
    throw ArgumentError(
      'path must be \\\\.\\pipe\\whale- followed by 32 lowercase hex digits.',
    );
  }
  return path;
}

String _validateKey(String key) {
  if (!_isLowerHex(key, 64)) {
    throw ArgumentError('key must be 64 lowercase hexadecimal characters.');
  }
  return key;
}

int _validatePid(int pid) {
  if (pid <= 0 || pid > 0xFFFFFFFF) {
    throw ArgumentError('pid must be a valid Windows process ID.');
  }
  return pid;
}

bool _isLowerHex(String value, int length) {
  if (value.length != length) return false;
  for (final int codeUnit in value.codeUnits) {
    final bool digit = codeUnit >= 0x30 && codeUnit <= 0x39;
    final bool lower = codeUnit >= 0x61 && codeUnit <= 0x66;
    if (!digit && !lower) return false;
  }
  return true;
}

_SerializedRequest _serializeRequest(
  http.BaseRequest request,
  String key,
) {
  final Uri url = request.url;
  final String path = url.path.isEmpty ? '/' : url.path;
  final String target = url.hasQuery ? '$path?${url.query}' : path;
  for (final int codeUnit in target.codeUnits) {
    if (codeUnit < 0x21 || codeUnit > 0x7e) {
      throw ArgumentError(
        'request URL must produce an ASCII HTTP request target.',
      );
    }
  }

  final int? contentLength = request.contentLength;
  if (contentLength != null && contentLength < 0) {
    throw ArgumentError('request contentLength must not be negative.');
  }

  const Set<String> controlledHeaders = <String>{
    'host',
    'connection',
    'content-length',
    'transfer-encoding',
    'x-whale-desktop-key',
  };

  final StringBuffer head = StringBuffer()
    ..write('${request.method} $target HTTP/1.1\r\n')
    ..write('Host: localhost\r\n')
    ..write('X-Whale-Desktop-Key: $key\r\n')
    ..write('Connection: close\r\n');

  for (final MapEntry<String, String> entry in request.headers.entries) {
    if (controlledHeaders.contains(entry.key.toLowerCase())) continue;
    _validateHeaderName(entry.key);
    _validateHeaderValue(entry.value);
    head
      ..write(entry.key)
      ..write(': ')
      ..write(entry.value)
      ..write('\r\n');
  }

  if (contentLength != null) {
    head.write('Content-Length: $contentLength\r\n');
  } else {
    head.write('Transfer-Encoding: chunked\r\n');
  }
  head.write('\r\n');

  return _SerializedRequest(
    headerBytes: Uint8List.fromList(utf8.encode(head.toString())),
    contentLength: contentLength,
  );
}

final RegExp _headerNamePattern = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");

void _validateHeaderName(String name) {
  if (!_headerNamePattern.hasMatch(name)) {
    throw ArgumentError('request header name is invalid.');
  }
}

void _validateHeaderValue(String value) {
  for (final int codeUnit in value.codeUnits) {
    if (codeUnit == 0x0d ||
        codeUnit == 0x0a ||
        codeUnit == 0x00 ||
        codeUnit == 0x7f ||
        (codeUnit < 0x20 && codeUnit != 0x09)) {
      throw ArgumentError('request header value contains a control character.');
    }
  }
}

Future<void> _desktopPipeWorker(List<Object?> start) async {
  final SendPort mainPort = start[0] as SendPort;
  final String path = start[1] as String;
  final int expectedPid = start[2] as int;
  final String method = start[3] as String;
  final Uint8List headerBytes = start[4] as Uint8List;
  final bool hasKnownLength = start[5] as bool;
  final int expectedLength = start[6] as int;
  final int timeoutMicros = start[7] as int;

  final _WorkerChannel channel = _WorkerChannel();
  final ReceivePort controlPort = ReceivePort();
  channel.attach(controlPort);
  mainPort.send(<Object?>[_messageReady, controlPort.sendPort]);

  final Stopwatch stopwatch = Stopwatch()..start();
  _PipeConnection? connection;
  try {
    if (!Platform.isWindows) {
      throw const _PipeTransportException(
        'Desktop named-pipe transport is only available on Windows.',
      );
    }
    // 主端可能在 isolate 初始化期间关闭。确认仍需发送后再打开管道。
    final first = await channel.next(
      stopwatch: stopwatch,
      timeoutMicros: timeoutMicros,
    );
    if (first is! List<Object?> || first.isEmpty || first.first != _opGo) {
      throw const _PipeCancelException();
    }
    final _Kernel32 api = _Kernel32.instance;
    connection = await _PipeConnection.connect(
      api: api,
      path: path,
      expectedPid: expectedPid,
      stopwatch: stopwatch,
      timeoutMicros: timeoutMicros,
      channel: channel,
    );

    await connection.writeBytes(headerBytes);

    int writtenBody = 0;
    while (true) {
      final Object message = await channel.next(
        stopwatch: stopwatch,
        timeoutMicros: timeoutMicros,
      );
      if (message is! List<Object?> || message.isEmpty) {
        throw const _PipeProtocolException(
          'Invalid request body control message.',
        );
      }
      final int op = message[0] as int;
      if (op == _opCancel) {
        throw const _PipeCancelException();
      }
      if (op == _opBodyChunk) {
        final Uint8List chunk = message[1] as Uint8List;
        if (chunk.isEmpty) {
          mainPort.send(<Object?>[_messageBodyAck]);
          continue;
        }
        if (hasKnownLength) {
          if (writtenBody + chunk.length > expectedLength) {
            throw const _PipeProtocolException(
              'Request body exceeded its declared Content-Length.',
            );
          }
          await connection.writeBytes(chunk);
        } else {
          final Uint8List sizeLine = Uint8List.fromList(
            ascii.encode('${chunk.length.toRadixString(16)}\r\n'),
          );
          await connection.writeBytes(sizeLine);
          await connection.writeBytes(chunk);
          await connection.writeBytes(_crlfBytes);
        }
        writtenBody += chunk.length;
        mainPort.send(<Object?>[_messageBodyAck]);
        continue;
      }
      if (op == _opBodyDone) {
        if (hasKnownLength) {
          if (writtenBody != expectedLength) {
            throw const _PipeProtocolException(
              'Request body ended before reaching its declared '
              'Content-Length.',
            );
          }
        } else {
          await connection.writeBytes(_chunkTerminator);
        }
        break;
      }
      if (op == _opBodyError) {
        throw const _PipeTransportException('Request body stream failed.');
      }
      throw const _PipeProtocolException(
        'Unexpected request body control message.',
      );
    }

    final _ResponseHead head = await _readResponseHead(
      connection,
      method,
      stopwatch: stopwatch,
      timeoutMicros: timeoutMicros,
      channel: channel,
    );

    final Map<Object?, Object?> headerMap = <Object?, Object?>{};
    head.headers.forEach((String key, String value) {
      headerMap[key] = value;
    });
    mainPort.send(<Object?>[
      _messageHeaders,
      head.statusCode,
      head.reasonPhrase,
      headerMap,
      head.responseContentLength,
      head.isRedirect,
    ]);

    final _ResponseBodyReader? reader = head.createBodyReader(connection);
    if (reader == null) {
      mainPort.send(<Object?>[_messageDone]);
      return;
    }

    while (true) {
      final Object command = await channel.next(
        stopwatch: stopwatch,
        timeoutMicros: timeoutMicros,
      );
      if (command is! List<Object?> || command.isEmpty) {
        throw const _PipeProtocolException(
          'Invalid response read control message.',
        );
      }
      final int op = command[0] as int;
      if (op == _opCancel) {
        throw const _PipeCancelException();
      }
      if (op != _opReadNext) {
        throw const _PipeProtocolException(
          'Unexpected response read control message.',
        );
      }
      final Uint8List? chunk = await reader.nextChunk();
      if (chunk == null || chunk.isEmpty) {
        mainPort.send(<Object?>[_messageDone]);
        return;
      }
      mainPort.send(<Object?>[_messageChunk, chunk]);
    }
  } on _PipeTimeoutException {
    mainPort.send(<Object?>[
      _messageError,
      _errorTimeout,
      'Desktop named-pipe request timed out.',
    ]);
  } on _PipeCancelException {
    mainPort.send(<Object?>[
      _messageError,
      _errorCancelled,
      'Desktop named-pipe request was cancelled.',
    ]);
  } on _PipeDisconnectedException catch (error) {
    mainPort.send(<Object?>[
      _messageError,
      _errorDisconnected,
      error.message,
    ]);
  } on _PipeProtocolException catch (error) {
    mainPort.send(<Object?>[
      _messageError,
      _errorProtocol,
      error.message,
    ]);
  } on _PipeTransportException catch (error) {
    mainPort.send(<Object?>[
      _messageError,
      _errorTransport,
      error.message,
    ]);
  } catch (_) {
    mainPort.send(<Object?>[
      _messageError,
      _errorInternal,
      'Desktop named-pipe transport failed.',
    ]);
  } finally {
    connection?.close();
    channel.close();
  }
}

final class _WorkerChannel {
  final Queue<Object> _queue = Queue<Object>();
  ReceivePort? _port;
  Completer<void>? _wake;
  bool _cancelled = false;

  void attach(ReceivePort port) {
    _port = port;
    port.listen((Object? message) {
      if (message is List<Object?> &&
          message.isNotEmpty &&
          message[0] == _opCancel) {
        _cancelled = true;
        final Completer<void>? wake = _wake;
        _wake = null;
        if (wake != null && !wake.isCompleted) {
          wake.complete();
        }
        return;
      }
      _queue.add(message!);
      final Completer<void>? wake = _wake;
      _wake = null;
      if (wake != null && !wake.isCompleted) {
        wake.complete();
      }
    });
  }

  Future<Object> next({
    required Stopwatch stopwatch,
    required int timeoutMicros,
  }) async {
    while (true) {
      if (_cancelled) {
        throw const _PipeCancelException();
      }
      if (_queue.isNotEmpty) {
        return _queue.removeFirst();
      }
      final int remaining = timeoutMicros - stopwatch.elapsedMicroseconds;
      if (remaining <= 0) {
        throw const _PipeTimeoutException();
      }
      final Completer<void> wake = _wake ??= Completer<void>();
      await wake.future.timeout(Duration(microseconds: remaining),
          onTimeout: () => throw const _PipeTimeoutException());
    }
  }

  void close() {
    _port?.close();
    _port = null;
    final Completer<void>? wake = _wake;
    _wake = null;
    if (wake != null && !wake.isCompleted) {
      wake.complete();
    }
  }
}

final class _Kernel32 {
  _Kernel32._() : _library = DynamicLibrary.open('kernel32.dll') {
    createFileW = _library.lookupFunction<_CreateFileWNative, _CreateFileWDart>(
      'CreateFileW',
    );
    closeHandle = _library.lookupFunction<_CloseHandleNative, _CloseHandleDart>(
      'CloseHandle',
    );
    waitNamedPipeW =
        _library.lookupFunction<_WaitNamedPipeWNative, _WaitNamedPipeWDart>(
      'WaitNamedPipeW',
    );
    createEventW =
        _library.lookupFunction<_CreateEventWNative, _CreateEventWDart>(
      'CreateEventW',
    );
    resetEvent = _library.lookupFunction<_ResetEventNative, _ResetEventDart>(
      'ResetEvent',
    );
    waitForSingleObject = _library
        .lookupFunction<_WaitForSingleObjectNative, _WaitForSingleObjectDart>(
      'WaitForSingleObject',
    );
    readFile = _library.lookupFunction<_ReadFileNative, _ReadFileDart>(
      'ReadFile',
    );
    writeFile = _library.lookupFunction<_WriteFileNative, _WriteFileDart>(
      'WriteFile',
    );
    getOverlappedResult = _library
        .lookupFunction<_GetOverlappedResultNative, _GetOverlappedResultDart>(
      'GetOverlappedResult',
    );
    cancelIoEx = _library.lookupFunction<_CancelIoExNative, _CancelIoExDart>(
      'CancelIoEx',
    );
    getNamedPipeServerProcessId = _library.lookupFunction<
        _GetNamedPipeServerProcessIdNative, _GetNamedPipeServerProcessIdDart>(
      'GetNamedPipeServerProcessId',
    );
    getProcessHeap =
        _library.lookupFunction<_GetProcessHeapNative, _GetProcessHeapDart>(
      'GetProcessHeap',
    );
    heapAlloc = _library.lookupFunction<_HeapAllocNative, _HeapAllocDart>(
      'HeapAlloc',
    );
    heapFree = _library.lookupFunction<_HeapFreeNative, _HeapFreeDart>(
      'HeapFree',
    );
  }

  static _Kernel32? _instance;

  static _Kernel32 get instance => _instance ??= _Kernel32._();

  final DynamicLibrary _library;
  late final _CreateFileWDart createFileW;
  late final _CloseHandleDart closeHandle;
  late final _WaitNamedPipeWDart waitNamedPipeW;
  late final _CreateEventWDart createEventW;
  late final _ResetEventDart resetEvent;
  late final _WaitForSingleObjectDart waitForSingleObject;
  late final _ReadFileDart readFile;
  late final _WriteFileDart writeFile;
  late final _GetOverlappedResultDart getOverlappedResult;
  late final _CancelIoExDart cancelIoEx;
  late final _GetNamedPipeServerProcessIdDart getNamedPipeServerProcessId;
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
      throw const _PipeTransportException(
        'Unable to allocate native named-pipe memory.',
      );
    }
    return raw.cast<T>();
  }

  void free(Pointer<NativeType> pointer) {
    if (pointer.address == 0) return;
    _api.heapFree(_heap, 0, pointer.cast<Void>());
  }
}

final class _PipeConnection {
  _PipeConnection._({
    required _Kernel32 api,
    required _NativeMemory memory,
    required int handle,
    required int event,
    required Pointer<_OVERLAPPED> overlapped,
    required Pointer<Uint32> transferred,
    required Pointer<Uint8> buffer,
    required Stopwatch stopwatch,
    required int timeoutMicros,
    required _WorkerChannel channel,
  })  : _api = api,
        _memory = memory,
        _handle = handle,
        _event = event,
        _overlapped = overlapped,
        _transferred = transferred,
        _buffer = buffer,
        _stopwatch = stopwatch,
        _timeoutMicros = timeoutMicros,
        _channel = channel;

  final _Kernel32 _api;
  final _NativeMemory _memory;
  final int _handle;
  final int _event;
  final Pointer<_OVERLAPPED> _overlapped;
  final Pointer<Uint32> _transferred;
  final Pointer<Uint8> _buffer;
  final Stopwatch _stopwatch;
  final int _timeoutMicros;
  final _WorkerChannel _channel;
  final _ReadBuffer _readBuffer = _ReadBuffer();

  bool _pendingOverlapped = false;
  bool _closed = false;

  static Future<_PipeConnection> connect({
    required _Kernel32 api,
    required String path,
    required int expectedPid,
    required Stopwatch stopwatch,
    required int timeoutMicros,
    required _WorkerChannel channel,
  }) async {
    final _NativeMemory memory = _NativeMemory(api);
    final Pointer<Uint16> pathPtr = _toNativeUtf16(memory, path);
    int handle = 0;
    int event = 0;
    Pointer<_OVERLAPPED>? overlappedPtr;
    Pointer<Uint32>? transferredPtr;
    Pointer<Uint8>? bufferPtr;

    try {
      handle = await _openPipe(
        api: api,
        pathPtr: pathPtr,
        stopwatch: stopwatch,
        timeoutMicros: timeoutMicros,
        channel: channel,
      );

      event = api.createEventW(
        Pointer<Void>.fromAddress(0),
        1,
        0,
        Pointer<Uint16>.fromAddress(0),
      );
      if (event == 0) {
        throw const _PipeTransportException(
          'Unable to create a named-pipe I/O event.',
        );
      }

      overlappedPtr = memory.allocate<_OVERLAPPED>(sizeOf<_OVERLAPPED>());
      transferredPtr = memory.allocate<Uint32>(4);
      bufferPtr = memory.allocate<Uint8>(_nativeIoBufferSize);

      final Pointer<Uint32> serverPidPtr = memory.allocate<Uint32>(4);
      final int ok = api.getNamedPipeServerProcessId(handle, serverPidPtr);
      final int actualPid = serverPidPtr.value;
      memory.free(serverPidPtr);
      if (ok == 0) {
        throw const _PipeTransportException(
          'Unable to verify the named-pipe server process.',
        );
      }
      if (actualPid != expectedPid) {
        throw const _PipeTransportException(
          'Named-pipe server PID does not match the expected kernel PID; '
          'credentials were not sent.',
        );
      }

      return _PipeConnection._(
        api: api,
        memory: memory,
        handle: handle,
        event: event,
        overlapped: overlappedPtr,
        transferred: transferredPtr,
        buffer: bufferPtr,
        stopwatch: stopwatch,
        timeoutMicros: timeoutMicros,
        channel: channel,
      );
    } catch (_) {
      if (bufferPtr != null) memory.free(bufferPtr);
      if (transferredPtr != null) memory.free(transferredPtr);
      if (overlappedPtr != null) memory.free(overlappedPtr);
      if (event != 0) api.closeHandle(event);
      if (handle != 0 && handle != -1) api.closeHandle(handle);
      rethrow;
    } finally {
      memory.free(pathPtr);
    }
  }

  static Future<int> _openPipe({
    required _Kernel32 api,
    required Pointer<Uint16> pathPtr,
    required Stopwatch stopwatch,
    required int timeoutMicros,
    required _WorkerChannel channel,
  }) async {
    int retries = 0;
    while (true) {
      _checkControl(channel, stopwatch, timeoutMicros);
      final int handle = api.createFileW(
        pathPtr,
        _genericRead | _genericWrite,
        0,
        Pointer<Void>.fromAddress(0),
        _openExisting,
        _fileFlagOverlapped,
        0,
      );
      if (handle != 0 && handle != -1) {
        return handle;
      }

      final int remaining = _remainingMicros(stopwatch, timeoutMicros);
      if (remaining <= 0) {
        throw const _PipeTimeoutException();
      }
      final int waitMs = math.min(25, math.max(1, (remaining + 999) ~/ 1000));
      // 只在尚未打开管道时有限重试。调度耗时无法区分管道繁忙与不存在。
      if (retries++ >= 4) {
        throw const _PipeTransportException(
            'Unable to open desktop named pipe.');
      }
      api.waitNamedPipeW(pathPtr, waitMs);
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  static void _checkControl(
    _WorkerChannel channel,
    Stopwatch stopwatch,
    int timeoutMicros,
  ) {
    if (channel._cancelled) {
      throw const _PipeCancelException();
    }
    if (_remainingMicros(stopwatch, timeoutMicros) <= 0) {
      throw const _PipeTimeoutException();
    }
  }

  Future<void> writeBytes(Uint8List bytes) async {
    int offset = 0;
    while (offset < bytes.length) {
      _ensureActive();
      final int length = math.min(bytes.length - offset, _nativeIoBufferSize);
      _buffer.asTypedList(length).setRange(0, length, bytes, offset);
      final int written = await _writeRaw(length);
      if (written <= 0) {
        throw const _PipeDisconnectedException(
          'Desktop named pipe closed while sending the request; '
          'the request was not replayed.',
        );
      }
      offset += written;
    }
  }

  Future<int> _writeRaw(int length) async {
    _prepareOverlapped();
    final int ok = _api.writeFile(
      _handle,
      _buffer,
      length,
      _transferred,
      _overlapped,
    );
    if (ok != 0) {
      return _transferred.value;
    }

    final int status = _overlappedStatus();
    if (status == _statusPending) {
      _pendingOverlapped = true;
      return _waitOverlapped(isWrite: true);
    }
    return _completedResult(status, isWrite: true);
  }

  Future<Uint8List> readRaw(int maxBytes) async {
    if (maxBytes <= 0) return Uint8List(0);
    _ensureActive();
    final int capacity = math.min(maxBytes, _nativeIoBufferSize);
    _prepareOverlapped();
    final int ok = _api.readFile(
      _handle,
      _buffer,
      capacity,
      _transferred,
      _overlapped,
    );
    if (ok != 0) {
      return _copyFromNative(_transferred.value);
    }

    final int status = _overlappedStatus();
    if (status == _statusPending) {
      _pendingOverlapped = true;
      final int count = await _waitOverlapped(isWrite: false);
      return _copyFromNative(count);
    }
    return _copyFromNative(_completedResult(status, isWrite: false));
  }

  Uint8List _copyFromNative(int count) {
    if (count <= 0) return Uint8List(0);
    return Uint8List.fromList(_buffer.asTypedList(count));
  }

  Future<int> _waitOverlapped({required bool isWrite}) async {
    while (true) {
      if (_channel._cancelled) {
        _cancelAndReap();
        throw const _PipeCancelException();
      }
      final int remaining = _remainingMicros(_stopwatch, _timeoutMicros);
      if (remaining <= 0) {
        _cancelAndReap();
        throw const _PipeTimeoutException();
      }

      final int wait = _api.waitForSingleObject(_event, 0);
      if (wait == _waitObject0) {
        final int status = _overlappedStatus();
        if (status == _statusPending) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
          continue;
        }
        _pendingOverlapped = false;
        return _completedResult(status, isWrite: isWrite);
      }
      if (wait != _waitTimeout) {
        _cancelAndReap();
        throw const _PipeTransportException(
          'Unable to wait for named-pipe I/O.',
        );
      }

      final int delayMicros =
          remaining < _pollIntervalMicros ? remaining : _pollIntervalMicros;
      await Future<void>.delayed(Duration(microseconds: delayMicros));
    }
  }

  int _completedResult(int status, {required bool isWrite}) {
    if (status == _statusSuccess || status == _statusBufferOverflow) {
      return _overlappedTransferred();
    }
    if (_isClosedStatus(status) || status == _overlappedSentinel) {
      if (isWrite) {
        throw const _PipeDisconnectedException(
          'Desktop named pipe closed while sending the request; '
          'the request was not replayed.',
        );
      }
      return 0;
    }
    throw _PipeTransportException(
      'Named-pipe ${isWrite ? 'write' : 'read'} failed '
      '(NTSTATUS 0x${status.toRadixString(16)}).',
    );
  }

  int _overlappedStatus() => _overlapped.ref.internalValue & 0xFFFFFFFF;

  int _overlappedTransferred() => _overlapped.ref.internalHigh & 0xFFFFFFFF;

  void _prepareOverlapped() {
    final _OVERLAPPED native = _overlapped.ref;
    native.internalValue = _overlappedSentinel;
    native.internalHigh = 0;
    native.offset = 0;
    native.offsetHigh = 0;
    native.event = _event;
    _api.resetEvent(_event);
  }

  void _ensureActive() {
    if (_closed) {
      throw const _PipeTransportException('Named-pipe connection is closed.');
    }
    if (_channel._cancelled) {
      _cancelAndReap();
      throw const _PipeCancelException();
    }
    if (_remainingMicros(_stopwatch, _timeoutMicros) <= 0) {
      _cancelAndReap();
      throw const _PipeTimeoutException();
    }
  }

  void _cancelAndReap() {
    if (!_pendingOverlapped) return;
    _pendingOverlapped = false;
    _api.cancelIoEx(_handle, _overlapped);
    _api.getOverlappedResult(_handle, _overlapped, _transferred, 1);
  }

  Future<Uint8List> readHeaderBlock(int maxBytes) async {
    while (true) {
      final int index = _readBuffer.indexOfHeaderEnd();
      if (index >= 0) {
        final Uint8List headers = _readBuffer.takeCopy(index);
        _readBuffer.consume(index + 4);
        return headers;
      }
      if (_readBuffer.length >= maxBytes) {
        throw const _PipeProtocolException(
          'HTTP response headers exceeded the size limit.',
        );
      }
      final Uint8List raw = await readRaw(_nativeIoBufferSize);
      if (raw.isEmpty) {
        if (_readBuffer.length == 0) {
          throw const _PipeDisconnectedException(
            'Desktop named pipe disconnected before a response was received; '
            'the request was not replayed.',
          );
        }
        throw const _PipeProtocolException(
          'HTTP response headers were incomplete when the named pipe closed; '
          'the request was not replayed.',
        );
      }
      _readBuffer.append(raw);
    }
  }

  Future<Uint8List> readLine(int maxBytes) async {
    while (true) {
      final int index = _readBuffer.indexOfCrLf();
      if (index >= 0) {
        final Uint8List line = _readBuffer.takeCopy(index);
        _readBuffer.consume(index + 2);
        return line;
      }
      if (_readBuffer.length >= maxBytes) {
        throw const _PipeProtocolException(
          'HTTP chunk framing line exceeded the size limit.',
        );
      }
      final Uint8List raw = await readRaw(_maxChunkLineBytes);
      if (raw.isEmpty) {
        throw const _PipeDisconnectedException(
          'Desktop named pipe disconnected before the chunked response '
          'completed; the request was not replayed.',
        );
      }
      _readBuffer.append(raw);
    }
  }

  Future<Uint8List> readExact(int count) async {
    while (_readBuffer.length < count) {
      final Uint8List raw = await readRaw(_nativeIoBufferSize);
      if (raw.isEmpty) {
        throw const _PipeDisconnectedException(
          'Desktop named pipe disconnected before the chunked response '
          'completed; the request was not replayed.',
        );
      }
      _readBuffer.append(raw);
    }
    final Uint8List result = _readBuffer.takeCopy(count);
    _readBuffer.consume(count);
    return result;
  }

  Uint8List? takeBuffered(int maxBytes) {
    if (_readBuffer.length == 0) return null;
    final int count = math.min(maxBytes, _readBuffer.length);
    final Uint8List result = _readBuffer.takeCopy(count);
    _readBuffer.consume(count);
    return result;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _cancelAndReap();
    _api.closeHandle(_handle);
    _api.closeHandle(_event);
    _memory.free(_buffer);
    _memory.free(_transferred);
    _memory.free(_overlapped);
  }
}

final class _ReadBuffer {
  Uint8List _bytes = Uint8List(0);
  int _offset = 0;

  int get length => _bytes.length - _offset;

  void append(Uint8List chunk) {
    if (chunk.isEmpty) return;
    if (_offset >= _bytes.length) {
      _bytes = chunk;
      _offset = 0;
      return;
    }
    final int remaining = _bytes.length - _offset;
    final Uint8List merged = Uint8List(remaining + chunk.length);
    merged.setRange(0, remaining, _bytes, _offset);
    merged.setRange(remaining, merged.length, chunk);
    _bytes = merged;
    _offset = 0;
  }

  int indexOfHeaderEnd() {
    for (int index = _offset; index <= _bytes.length - 4; index++) {
      if (_bytes[index] == 0x0d &&
          _bytes[index + 1] == 0x0a &&
          _bytes[index + 2] == 0x0d &&
          _bytes[index + 3] == 0x0a) {
        return index - _offset;
      }
    }
    return -1;
  }

  int indexOfCrLf() {
    for (int index = _offset; index <= _bytes.length - 2; index++) {
      if (_bytes[index] == 0x0d && _bytes[index + 1] == 0x0a) {
        return index - _offset;
      }
    }
    return -1;
  }

  Uint8List takeCopy(int count) {
    return Uint8List.fromList(
      _bytes.sublist(_offset, _offset + count),
    );
  }

  void consume(int count) {
    _offset += count;
    if (_offset >= _bytes.length) {
      _bytes = Uint8List(0);
      _offset = 0;
    }
  }
}

final class _OVERLAPPED extends Struct {
  @IntPtr()
  external int internalValue;

  @IntPtr()
  external int internalHigh;

  @Uint32()
  external int offset;

  @Uint32()
  external int offsetHigh;

  @IntPtr()
  external int event;
}

final class _ResponseHead {
  const _ResponseHead({
    required this.statusCode,
    required this.reasonPhrase,
    required this.headers,
    required this.responseContentLength,
    required this.isRedirect,
    required this.bodyKind,
    required this.declaredBodyLength,
  });

  final int statusCode;
  final String? reasonPhrase;
  final Map<String, String> headers;
  final int? responseContentLength;
  final bool isRedirect;
  final _ResponseBodyKind bodyKind;
  final int declaredBodyLength;

  _ResponseBodyReader? createBodyReader(_PipeConnection connection) {
    switch (bodyKind) {
      case _ResponseBodyKind.none:
        return null;
      case _ResponseBodyKind.contentLength:
        return _FixedBodyReader(connection, declaredBodyLength);
      case _ResponseBodyKind.chunked:
        return _ChunkedBodyReader(connection);
      case _ResponseBodyKind.closeDelimited:
        return _CloseDelimitedBodyReader(connection);
    }
  }
}

enum _ResponseBodyKind {
  none,
  contentLength,
  chunked,
  closeDelimited,
}

abstract interface class _ResponseBodyReader {
  Future<Uint8List?> nextChunk();
}

final class _FixedBodyReader implements _ResponseBodyReader {
  _FixedBodyReader(this._connection, this._remaining);

  final _PipeConnection _connection;
  int _remaining;

  @override
  Future<Uint8List?> nextChunk() async {
    if (_remaining <= 0) return null;
    final int limit = math.min(_remaining, _pipeIoChunkSize);
    Uint8List? chunk = _connection.takeBuffered(limit);
    if (chunk == null) {
      chunk = await _connection.readRaw(limit);
      if (chunk.isEmpty) {
        throw const _PipeDisconnectedException(
          'Desktop named pipe disconnected before the complete response body '
          'was received; the request was not replayed.',
        );
      }
    }
    _remaining -= chunk.length;
    return chunk;
  }
}

final class _CloseDelimitedBodyReader implements _ResponseBodyReader {
  _CloseDelimitedBodyReader(this._connection);

  final _PipeConnection _connection;

  @override
  Future<Uint8List?> nextChunk() async {
    final Uint8List? buffered = _connection.takeBuffered(_pipeIoChunkSize);
    if (buffered != null) return buffered;
    final Uint8List chunk = await _connection.readRaw(_pipeIoChunkSize);
    return chunk.isEmpty ? null : chunk;
  }
}

final class _ChunkedBodyReader implements _ResponseBodyReader {
  _ChunkedBodyReader(this._connection);

  final _PipeConnection _connection;
  int _chunkRemaining = 0;
  bool _expectChunkCrlf = false;
  bool _finished = false;

  static final RegExp _hexPattern = RegExp(r'^[0-9A-Fa-f]+$');

  @override
  Future<Uint8List?> nextChunk() async {
    while (true) {
      if (_finished) return null;
      if (_expectChunkCrlf) {
        final Uint8List crlf = await _connection.readExact(2);
        if (crlf[0] != 0x0d || crlf[1] != 0x0a) {
          throw const _PipeProtocolException(
            'Chunked response is missing its trailing CRLF.',
          );
        }
        _expectChunkCrlf = false;
      }
      if (_chunkRemaining == 0) {
        final Uint8List line = await _connection.readLine(_maxChunkLineBytes);
        String sizeText;
        try {
          sizeText = ascii.decode(line);
        } on FormatException {
          throw const _PipeProtocolException(
            'Chunked response contains a non-ASCII size line.',
          );
        }
        final int semicolon = sizeText.indexOf(';');
        if (semicolon >= 0) {
          sizeText = sizeText.substring(0, semicolon);
        }
        sizeText = sizeText.trim();
        if (sizeText.isEmpty || !_hexPattern.hasMatch(sizeText)) {
          throw const _PipeProtocolException(
            'Chunked response contains an invalid chunk size.',
          );
        }
        final int? size = int.tryParse(sizeText, radix: 16);
        if (size == null || size < 0) {
          throw const _PipeProtocolException(
            'Chunked response chunk size is out of range.',
          );
        }
        if (size == 0) {
          await _consumeTrailers();
          _finished = true;
          return null;
        }
        _chunkRemaining = size;
        continue;
      }

      final int limit = math.min(_chunkRemaining, _pipeIoChunkSize);
      Uint8List? piece = _connection.takeBuffered(limit);
      if (piece == null) {
        piece = await _connection.readRaw(limit);
        if (piece.isEmpty) {
          throw const _PipeDisconnectedException(
            'Desktop named pipe disconnected before the chunked response '
            'completed; the request was not replayed.',
          );
        }
      }
      _chunkRemaining -= piece.length;
      if (_chunkRemaining == 0) {
        _expectChunkCrlf = true;
      }
      return piece;
    }
  }

  Future<void> _consumeTrailers() async {
    int totalBytes = 0;
    while (true) {
      final Uint8List line = await _connection.readLine(_maxChunkLineBytes);
      totalBytes += line.length + 2;
      if (totalBytes > _maxResponseHeaderBytes) {
        throw const _PipeProtocolException(
          'Chunked response trailers exceeded the size limit.',
        );
      }
      if (line.isEmpty) return;
    }
  }
}

Future<_ResponseHead> _readResponseHead(
  _PipeConnection connection,
  String method, {
  required Stopwatch stopwatch,
  required int timeoutMicros,
  required _WorkerChannel channel,
}) async {
  for (int interimCount = 0; interimCount < 8; interimCount++) {
    _PipeConnection._checkControl(channel, stopwatch, timeoutMicros);
    final Uint8List headerBytes =
        await connection.readHeaderBlock(_maxResponseHeaderBytes);
    final _ResponseHead head = _parseResponseHead(headerBytes, method);
    if (head.statusCode >= 100 &&
        head.statusCode < 200 &&
        head.statusCode != 101) {
      continue;
    }
    return head;
  }
  throw const _PipeProtocolException(
    'Too many interim HTTP responses.',
  );
}

_ResponseHead _parseResponseHead(Uint8List bytes, String method) {
  String text;
  try {
    text = latin1.decode(bytes);
  } on FormatException {
    throw const _PipeProtocolException(
      'HTTP response headers are not valid ISO-8859-1.',
    );
  }
  final List<String> lines = text.split('\r\n');
  if (lines.isEmpty) {
    throw const _PipeProtocolException('HTTP response status line is missing.');
  }
  final RegExpMatch? statusMatch =
      RegExp(r'^HTTP/1\.[01] ([0-9]{3})(?:[ \t]+(.*))?$')
          .firstMatch(lines.first);
  if (statusMatch == null) {
    throw const _PipeProtocolException('HTTP response status line is invalid.');
  }
  final int statusCode = int.parse(statusMatch.group(1)!);
  if (statusCode < 100 || statusCode > 999) {
    throw const _PipeProtocolException(
      'HTTP response status code is out of range.',
    );
  }
  final String? reasonPhrase = statusMatch.group(2);

  final Map<String, String> headers = <String, String>{};
  for (final String line in lines.skip(1)) {
    if (line.isEmpty) continue;
    if (line.startsWith(' ') || line.startsWith('\t')) {
      throw const _PipeProtocolException(
        'Folded HTTP response headers are not supported.',
      );
    }
    final int colon = line.indexOf(':');
    if (colon <= 0) {
      throw const _PipeProtocolException(
        'HTTP response header line is invalid.',
      );
    }
    final String name = line.substring(0, colon);
    if (!_headerNamePattern.hasMatch(name)) {
      throw const _PipeProtocolException(
        'HTTP response header name is invalid.',
      );
    }
    final String value = _trimHeaderValue(line.substring(colon + 1));
    final String lowercaseName = name.toLowerCase();
    final String? existing = headers[lowercaseName];
    headers[lowercaseName] = existing == null ? value : '$existing, $value';
  }

  int? declaredContentLength;
  final String? rawContentLength = headers['content-length'];
  if (rawContentLength != null) {
    for (final String part in rawContentLength.split(',')) {
      final String value = part.trim();
      if (value.isEmpty || !RegExp(r'^[0-9]+$').hasMatch(value)) {
        throw const _PipeProtocolException(
          'HTTP response Content-Length is invalid.',
        );
      }
      final int? parsed = int.tryParse(value);
      if (parsed == null || parsed < 0) {
        throw const _PipeProtocolException(
          'HTTP response Content-Length is out of range.',
        );
      }
      if (declaredContentLength == null) {
        declaredContentLength = parsed;
      } else if (declaredContentLength != parsed) {
        throw const _PipeProtocolException(
          'HTTP response contains conflicting Content-Length values.',
        );
      }
    }
  }

  final String? rawTransferEncoding = headers['transfer-encoding'];
  bool chunked = false;
  if (rawTransferEncoding != null) {
    final List<String> codings = rawTransferEncoding
        .split(',')
        .map((String value) => value.trim().toLowerCase())
        .where((String value) => value.isNotEmpty)
        .toList(growable: false);
    if (codings.isNotEmpty && codings.last == 'chunked') {
      chunked = true;
    } else if (codings.contains('chunked')) {
      throw const _PipeProtocolException(
        'Chunked transfer coding must be the final coding.',
      );
    }
  }

  final bool isHead = method == 'HEAD';
  final bool noBody = isHead ||
      (statusCode >= 100 && statusCode < 200) ||
      statusCode == 204 ||
      statusCode == 304;

  final _ResponseBodyKind bodyKind;
  if (noBody) {
    bodyKind = _ResponseBodyKind.none;
  } else if (chunked) {
    bodyKind = _ResponseBodyKind.chunked;
  } else if (declaredContentLength != null) {
    bodyKind = _ResponseBodyKind.contentLength;
  } else {
    bodyKind = _ResponseBodyKind.closeDelimited;
  }

  return _ResponseHead(
    statusCode: statusCode,
    reasonPhrase:
        reasonPhrase == null || reasonPhrase.isEmpty ? null : reasonPhrase,
    headers: headers,
    responseContentLength: chunked ? null : declaredContentLength,
    isRedirect: statusCode == 301 ||
        statusCode == 302 ||
        statusCode == 303 ||
        statusCode == 307 ||
        statusCode == 308,
    bodyKind: bodyKind,
    declaredBodyLength: declaredContentLength ?? 0,
  );
}

String _trimHeaderValue(String value) {
  int start = 0;
  int end = value.length;
  while (start < end &&
      (value.codeUnitAt(start) == 0x20 || value.codeUnitAt(start) == 0x09)) {
    start++;
  }
  while (end > start &&
      (value.codeUnitAt(end - 1) == 0x20 ||
          value.codeUnitAt(end - 1) == 0x09)) {
    end--;
  }
  return value.substring(start, end);
}

int _remainingMicros(Stopwatch stopwatch, int timeoutMicros) =>
    timeoutMicros - stopwatch.elapsedMicroseconds;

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

final class _PipeTimeoutException implements Exception {
  const _PipeTimeoutException();
}

final class _PipeCancelException implements Exception {
  const _PipeCancelException();
}

final class _PipeDisconnectedException implements Exception {
  const _PipeDisconnectedException(this.message);

  final String message;
}

final class _PipeProtocolException implements Exception {
  const _PipeProtocolException(this.message);

  final String message;
}

final class _PipeTransportException implements Exception {
  const _PipeTransportException(this.message);

  final String message;
}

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

typedef _CreateEventWNative = IntPtr Function(
  Pointer<Void>,
  Int32,
  Int32,
  Pointer<Uint16>,
);
typedef _CreateEventWDart = int Function(
  Pointer<Void>,
  int,
  int,
  Pointer<Uint16>,
);

typedef _ResetEventNative = Int32 Function(IntPtr);
typedef _ResetEventDart = int Function(int);

typedef _WaitForSingleObjectNative = Uint32 Function(IntPtr, Uint32);
typedef _WaitForSingleObjectDart = int Function(int, int);

typedef _ReadFileNative = Int32 Function(
  IntPtr,
  Pointer<Uint8>,
  Uint32,
  Pointer<Uint32>,
  Pointer<_OVERLAPPED>,
);
typedef _ReadFileDart = int Function(
  int,
  Pointer<Uint8>,
  int,
  Pointer<Uint32>,
  Pointer<_OVERLAPPED>,
);

typedef _WriteFileNative = Int32 Function(
  IntPtr,
  Pointer<Uint8>,
  Uint32,
  Pointer<Uint32>,
  Pointer<_OVERLAPPED>,
);
typedef _WriteFileDart = int Function(
  int,
  Pointer<Uint8>,
  int,
  Pointer<Uint32>,
  Pointer<_OVERLAPPED>,
);

typedef _GetOverlappedResultNative = Int32 Function(
  IntPtr,
  Pointer<_OVERLAPPED>,
  Pointer<Uint32>,
  Int32,
);
typedef _GetOverlappedResultDart = int Function(
  int,
  Pointer<_OVERLAPPED>,
  Pointer<Uint32>,
  int,
);

typedef _CancelIoExNative = Int32 Function(IntPtr, Pointer<_OVERLAPPED>);
typedef _CancelIoExDart = int Function(int, Pointer<_OVERLAPPED>);

typedef _GetNamedPipeServerProcessIdNative = Int32 Function(
  IntPtr,
  Pointer<Uint32>,
);
typedef _GetNamedPipeServerProcessIdDart = int Function(
  int,
  Pointer<Uint32>,
);

typedef _GetProcessHeapNative = IntPtr Function();
typedef _GetProcessHeapDart = int Function();

typedef _HeapAllocNative = Pointer<Uint8> Function(IntPtr, Uint32, IntPtr);
typedef _HeapAllocDart = Pointer<Uint8> Function(int, int, int);

typedef _HeapFreeNative = Int32 Function(IntPtr, Uint32, Pointer<Void>);
typedef _HeapFreeDart = int Function(int, int, Pointer<Void>);
