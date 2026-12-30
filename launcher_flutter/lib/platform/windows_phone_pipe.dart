import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

// Windows 只在完成回调中交还 OVERLAPPED 和缓冲区的所有权。每个实例最多
// 挂起一次操作，避免阻塞 Flutter 线程，也不需要轮询、转发进程或定时唤醒。
class WindowsPhonePipe {
  WindowsPhonePipe._(this._handleClient);

  final Future<void> Function(WindowsPhoneClient) _handleClient;
  final _memory = _Memory();
  final _clients = <WindowsPhoneClient>{};
  late final Pointer<Uint16> _path;
  late final Pointer<_SecurityAttributes> _security;
  bool _closed = false;
  int _waiting = 0;

  static Future<WindowsPhonePipe> listen(String name,
      Future<void> Function(WindowsPhoneClient) handleClient) async {
    final server = WindowsPhonePipe._(handleClient);
    try {
      server._path = server._memory.wide(r'\\.\pipe\' + name);
      server._security = _currentUserSecurity(server._memory);
      server._listen();
      return server;
    } catch (_) {
      await server.close();
      rethrow;
    }
  }

  void _listen() {
    // 预留连接槽，避免一个慢请求阻塞停机，同时限制未认证连接的资源占用。
    while (!_closed && _waiting < 4 && _clients.length < 16) {
      const duplexOverlapped = 0x40000003;
      const firstInstance = 0x00080000;
      const rejectRemoteClients = 0x8;
      final handle = _createNamedPipe(
          _path,
          duplexOverlapped | (_clients.isEmpty ? firstInstance : 0),
          rejectRemoteClients,
          16,
          _chunk,
          _chunk,
          0,
          _security);
      if (handle == -1) throw _failure('CreateNamedPipe');
      final client = WindowsPhoneClient._(handle);
      _clients.add(client);
      _waiting++;
      unawaited(_serve(client));
    }
  }

  Future<void> _serve(WindowsPhoneClient client) async {
    try {
      try {
        await client._connect();
      } finally {
        _waiting--;
      }
      if (_closed) return;
      _listen();
      await _handleClient(client);
    } on IOException {
      // 提前断开、读写取消只影响这次连接。
    } finally {
      await client.close();
      _clients.remove(client);
      if (!_closed) {
        try {
          _listen();
        } on IOException {
          // 资源不足时保留其他已有实例，下一次连接结束时会再次补齐。
        }
      }
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await Future.wait(_clients.toList().map((client) => client.close()));
    _memory.free();
  }
}

const _chunk = 64 * 1024;

class WindowsPhoneClient {
  WindowsPhoneClient._(this._handle) {
    try {
      _overlapped = _memory.alloc<_Overlapped>(sizeOf<_Overlapped>());
      _buffer = _memory.alloc<Uint8>(_chunk);
      if (_bindIo(_handle, _callback.nativeFunction, 0) == 0) {
        throw _failure('BindIoCompletionCallback');
      }
    } catch (_) {
      _release();
      rethrow;
    }
  }

  final int _handle;
  final _memory = _Memory();
  late final Pointer<_Overlapped> _overlapped;
  late final Pointer<Uint8> _buffer;
  late final _callback = NativeCallable<_Completion>.listener(_complete);
  Completer<(int, int)>? _pending;
  Future<void>? _closing;

  void _complete(int error, int count, Pointer<_Overlapped> operation) {
    _pending!.complete((error, count));
  }

  Future<int> _perform(int Function() issue, {bool connect = false}) async {
    if (_closing != null) throw const FileSystemException('控制通道已关闭');
    final bytes = _overlapped.cast<Uint8>().asTypedList(sizeOf<_Overlapped>());
    bytes.fillRange(0, bytes.length, 0);
    const ioPending = 997;
    const pipeConnected = 535;
    final lastError = _lastError;
    if (issue() == 0) {
      final error = lastError();
      // 客户端可能在 CreateNamedPipe 与 ConnectNamedPipe 之间已连接。
      if (connect && error == pipeConnected) return 0;
      // Dart 在两次 FFI 调用之间可能清空线程错误码。内核仍持有挂起的
      // OVERLAPPED，此时关闭回调会使随后的完成通知直接终止进程。
      if (error != ioPending && error != 0) {
        throw _failure('Pipe I/O', error);
      }
    }
    // 同步成功也会投递完成通知，NativeCallable.listener 在本 isolate 中处理。
    final pending = _pending = Completer<(int, int)>();
    final (error, count) = await pending.future;
    _pending = null;
    if (_closing != null || error != 0) throw _failure('Pipe I/O', error);
    return count;
  }

  Future<int> _connect() =>
      _perform(() => _connectNamedPipe(_handle, _overlapped), connect: true);

  Future<Uint8List> read() async {
    final count = await _perform(
        () => _readFile(_handle, _buffer, _chunk, nullptr, _overlapped));
    if (_closing != null || count <= 0) {
      throw const FileSystemException('控制连接已断开');
    }
    return Uint8List.fromList(_buffer.asTypedList(count));
  }

  Future<void> write(Uint8List data) async {
    var offset = 0;
    while (offset < data.length) {
      if (_closing != null) throw const FileSystemException('控制连接已断开');
      final length = math.min(_chunk, data.length - offset);
      _buffer.asTypedList(length).setRange(0, length, data, offset);
      final count = await _perform(
          () => _writeFile(_handle, _buffer, length, nullptr, _overlapped));
      if (count <= 0) throw const FileSystemException('控制连接已断开');
      offset += count;
    }
  }

  Future<void> close() => _closing ??= _cancelAndRelease();

  Future<void> _cancelAndRelease() async {
    final pending = _pending;
    if (pending != null) {
      _cancelIoEx(_handle, _overlapped);
      // CancelIoEx 只请求取消，完成通知到达前不能释放本机内存和回调。
      await pending.future;
    }
    _release();
  }

  void _release() {
    _closeHandle(_handle);
    _callback.close();
    _memory.free();
  }
}

// 默认命名管道 ACL 允许其他用户读取。显式使用进程令牌的用户 SID，
// 不继承句柄，也不把用户标识或密钥放进管道名。
Pointer<_SecurityAttributes> _currentUserSecurity(_Memory memory) {
  final token = memory.alloc<IntPtr>(sizeOf<IntPtr>());
  const tokenQuery = 0x8;
  if (_openProcessToken(-1, tokenQuery, token) == 0) {
    throw _failure('OpenProcessToken');
  }
  try {
    const tokenUser = 1;
    const aclRevision = 2;
    const fileAllAccess = 0x001F01FF;
    // TOKEN_USER、单条 ACCESS_ALLOWED_ACE 连同最大 68 字节 SID 均小于 256 字节。
    final user = memory.alloc<Pointer<Void>>(256);
    final length = memory.alloc<Uint32>(sizeOf<Uint32>());
    final acl = memory.alloc<Void>(256);
    final descriptor = memory.alloc<Void>(64);
    if (_getTokenInformation(
                token.value, tokenUser, user.cast(), 256, length) ==
            0 ||
        _initializeAcl(acl, 256, aclRevision) == 0 ||
        _addAllowed(acl, aclRevision, fileAllAccess, user.value) == 0 ||
        _initializeDescriptor(descriptor, 1) == 0 ||
        _setDacl(descriptor, 1, acl, 0) == 0) {
      throw _failure('控制管道用户权限');
    }
    final attributes =
        memory.alloc<_SecurityAttributes>(sizeOf<_SecurityAttributes>());
    attributes.ref
      ..length = sizeOf<_SecurityAttributes>()
      ..descriptor = descriptor
      ..inherit = 0;
    return attributes;
  } finally {
    _closeHandle(token.value);
  }
}

final class _SecurityAttributes extends Struct {
  @Uint32()
  external int length;
  external Pointer<Void> descriptor;
  @Int32()
  external int inherit;
}

final class _Overlapped extends Struct {
  @UintPtr()
  external int internal;
  @UintPtr()
  external int internalHigh;
  @Uint32()
  external int offset;
  @Uint32()
  external int offsetHigh;
  @IntPtr()
  external int event;
}

class _Memory {
  final _blocks = <Pointer<Void>>[];

  Pointer<T> alloc<T extends NativeType>(int size) {
    final block = _localAlloc(0x0040, size);
    if (block == nullptr) throw _failure('LocalAlloc');
    _blocks.add(block);
    return block.cast<T>();
  }

  Pointer<Uint16> wide(String text) {
    final data = alloc<Uint16>((text.length + 1) * 2);
    data.asTypedList(text.length).setAll(0, text.codeUnits);
    return data;
  }

  void free() {
    for (final block in _blocks) {
      _localFree(block);
    }
    _blocks.clear();
  }
}

FileSystemException _failure(String operation, [int? error]) =>
    FileSystemException(
        operation, '', OSError('Windows 控制管道', error ?? _lastError()));

typedef _Completion = Void Function(Uint32, Uint32, Pointer<_Overlapped>);
typedef _IoNative = Int32 Function(
    IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, Pointer<_Overlapped>);
typedef _Io = int Function(
    int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<_Overlapped>);

final _kernel = DynamicLibrary.open('kernel32.dll');
final _securityApi = DynamicLibrary.open('advapi32.dll');
final _lastError = _kernel.lookupFunction<Uint32 Function(), int Function()>(
    'GetLastError',
    isLeaf: true);
final _localAlloc = _kernel.lookupFunction<
    Pointer<Void> Function(Uint32, UintPtr),
    Pointer<Void> Function(int, int)>('LocalAlloc');
final _localFree = _kernel.lookupFunction<Pointer<Void> Function(Pointer<Void>),
    Pointer<Void> Function(Pointer<Void>)>('LocalFree');
final _closeHandle = _kernel
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
final _createNamedPipe = _kernel.lookupFunction<
    IntPtr Function(Pointer<Uint16>, Uint32, Uint32, Uint32, Uint32, Uint32,
        Uint32, Pointer<_SecurityAttributes>),
    int Function(Pointer<Uint16>, int, int, int, int, int, int,
        Pointer<_SecurityAttributes>)>('CreateNamedPipeW');
final _bindIo = _kernel.lookupFunction<
    Int32 Function(IntPtr, Pointer<NativeFunction<_Completion>>, Uint32),
    int Function(int, Pointer<NativeFunction<_Completion>>,
        int)>('BindIoCompletionCallback');
final _connectNamedPipe = _kernel.lookupFunction<
    Int32 Function(IntPtr, Pointer<_Overlapped>),
    int Function(int, Pointer<_Overlapped>)>('ConnectNamedPipe', isLeaf: true);
final _readFile =
    _kernel.lookupFunction<_IoNative, _Io>('ReadFile', isLeaf: true);
final _writeFile =
    _kernel.lookupFunction<_IoNative, _Io>('WriteFile', isLeaf: true);
final _cancelIoEx = _kernel.lookupFunction<
    Int32 Function(IntPtr, Pointer<_Overlapped>),
    int Function(int, Pointer<_Overlapped>)>('CancelIoEx');
final _openProcessToken = _securityApi.lookupFunction<
    Int32 Function(IntPtr, Uint32, Pointer<IntPtr>),
    int Function(int, int, Pointer<IntPtr>)>('OpenProcessToken');
final _getTokenInformation = _securityApi.lookupFunction<
    Int32 Function(IntPtr, Uint32, Pointer<Void>, Uint32, Pointer<Uint32>),
    int Function(
        int, int, Pointer<Void>, int, Pointer<Uint32>)>('GetTokenInformation');
final _initializeAcl = _securityApi.lookupFunction<
    Int32 Function(Pointer<Void>, Uint32, Uint32),
    int Function(Pointer<Void>, int, int)>('InitializeAcl');
final _addAllowed = _securityApi.lookupFunction<
    Int32 Function(Pointer<Void>, Uint32, Uint32, Pointer<Void>),
    int Function(
        Pointer<Void>, int, int, Pointer<Void>)>('AddAccessAllowedAce');
final _initializeDescriptor = _securityApi.lookupFunction<
    Int32 Function(Pointer<Void>, Uint32),
    int Function(Pointer<Void>, int)>('InitializeSecurityDescriptor');
final _setDacl = _securityApi.lookupFunction<
    Int32 Function(Pointer<Void>, Int32, Pointer<Void>, Int32),
    int Function(
        Pointer<Void>, int, Pointer<Void>, int)>('SetSecurityDescriptorDacl');
