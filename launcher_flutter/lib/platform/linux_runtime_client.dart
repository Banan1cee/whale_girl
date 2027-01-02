import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'desktop_endpoint.dart';

class LinuxRuntimeException implements Exception {
  LinuxRuntimeException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

// 只有本地确认控制接口不存在时才可离线操作。服务端错误码不能触发重放。
class LinuxRuntimeAbsent extends LinuxRuntimeException {
  LinuxRuntimeAbsent() : super('runtime_absent', 'Linux runtime 尚未启动。');
}

Future<bool> _pathMissing(String path) async =>
    await FileSystemEntity.type(path, followLinks: false) ==
    FileSystemEntityType.notFound;

Map<String, dynamic> decodeRuntimeResponse(String raw) {
  final lines = const LineSplitter().convert(raw);
  final line = lines.isEmpty ? '' : lines.first;
  dynamic decoded;
  try {
    decoded = jsonDecode(line);
  } on FormatException {
    throw LinuxRuntimeException(
      'runtime_response_invalid',
      'Linux runtime 返回了无效数据。',
    );
  }
  if (decoded is! Map<String, dynamic>) {
    throw LinuxRuntimeException(
      'runtime_response_invalid',
      'Linux runtime 返回结构无效。',
    );
  }
  if (decoded['ok'] != true) {
    final error = decoded['error'];
    throw LinuxRuntimeException(
      error is Map ? '${error['code'] ?? 'runtime_error'}' : 'runtime_error',
      error is Map
          ? '${error['message'] ?? 'Linux runtime 拒绝了操作。'}'
          : 'Linux runtime 拒绝了操作。',
    );
  }
  // 只有明确返回空对象才表示内核已停，格式错误不能放行离线保存。
  final data = decoded['data'];
  if (data is! Map<String, dynamic>) {
    throw LinuxRuntimeException(
      'runtime_response_invalid',
      'Linux runtime 返回的数据结构无效。',
    );
  }
  return data;
}

String? linuxCloseActionFromConfig(Object? value) {
  if (value is! Map) return null;
  final linux = value['linux'];
  if (linux is! Map) return null;
  final desktop = linux['desktop'];
  if (desktop is! Map) return null;
  final action = desktop['closeAction'];
  return action is String ? action : null;
}

int linuxKernelPortFromConfig(
  Object? value, {
  Map<String, String> environment = const <String, String>{},
}) {
  final override = int.tryParse(environment['WHALE_KERNEL_PORT'] ?? '');
  if (override != null && override >= 1 && override <= 65535) return override;
  if (value is Map && value['linux'] is Map) {
    final linux = value['linux'] as Map;
    final ports = linux['ports'];
    if (ports is Map) {
      final port = int.tryParse('${ports['kernel'] ?? ''}');
      if (port != null && port >= 1 && port <= 65535) return port;
    }
  }
  return 8787;
}

String _linuxDataHome(Map<String, String> environment) {
  final configured = environment['WHALE_DATA_HOME'];
  if (configured != null && configured.isNotEmpty) return configured;
  final xdg = environment['XDG_DATA_HOME'];
  if (xdg != null && xdg.isNotEmpty) return p.join(xdg, 'whale-girl');
  return p.join(environment['HOME'] ?? '', '.local', 'share', 'whale-girl');
}

String expandLinuxControlPath(String value, Map<String, String> environment) {
  final home = environment['HOME'] ?? '';
  final xdg = environment['XDG_RUNTIME_DIR'];
  final fallback = p.join(_linuxDataHome(environment), 'runtime');
  var expanded = value;
  if (xdg != null && xdg.isNotEmpty) {
    expanded = expanded
        .replaceAll(r'$XDG_RUNTIME_DIR', xdg)
        .replaceAll(r'${XDG_RUNTIME_DIR}', xdg);
  } else {
    expanded = expanded
        .replaceAll(r'$XDG_RUNTIME_DIR/whale-girl', fallback)
        .replaceAll(r'${XDG_RUNTIME_DIR}/whale-girl', fallback)
        .replaceAll(r'$XDG_RUNTIME_DIR', fallback)
        .replaceAll(r'${XDG_RUNTIME_DIR}', fallback);
  }
  expanded = expanded.replaceAll(r'$HOME', home).replaceAll(r'${HOME}', home);
  return p.isAbsolute(expanded)
      ? p.normalize(expanded)
      : p.join(home, expanded);
}

class LinuxRuntimeClient {
  LinuxRuntimeClient({
    Map<String, String>? environment,
    this.timeout = const Duration(seconds: 15),
  }) : environment = environment ?? Platform.environment;

  final Map<String, String> environment;
  final Duration timeout;

  String get _runtimeHome {
    final configured = environment['WHALE_RUNTIME_HOME'];
    if (configured != null && configured.isNotEmpty) return configured;
    final xdg = environment['XDG_RUNTIME_DIR'];
    if (xdg != null && xdg.isNotEmpty) return p.join(xdg, 'whale-girl');
    return p.join(_linuxDataHome(environment), 'runtime');
  }

  String get socketPath =>
      environment['WHALE_RUNTIME_SOCKET'] ??
      p.join(_runtimeHome, 'runtime.sock');
  String get tokenPath =>
      environment['WHALE_RUNTIME_TOKEN_FILE'] ??
      p.join(_runtimeHome, 'runtime.token');

  String get _configHome {
    final configured = environment['WHALE_CONFIG_HOME'];
    if (configured != null && configured.isNotEmpty) return configured;
    final xdg = environment['XDG_CONFIG_HOME'];
    if (xdg != null && xdg.isNotEmpty) return p.join(xdg, 'whale-girl');
    final home = environment['HOME'] ?? '';
    return p.join(home, '.config', 'whale-girl');
  }

  Future<String> closeAction() async {
    try {
      final raw = await File(p.join(_configHome, 'config.json')).readAsString();
      return linuxCloseActionFromConfig(jsonDecode(raw)) ?? 'keep-running';
    } on FileSystemException {
      return 'keep-running';
    } on FormatException {
      return 'keep-running';
    }
  }

  String get kernelBaseUrl {
    var value = <String, dynamic>{};
    try {
      final decoded = jsonDecode(
          File(p.join(_configHome, 'config.json')).readAsStringSync());
      if (decoded is Map<String, dynamic>) value = decoded;
    } on FileSystemException {
      // Defaults are safe when the runtime has not initialized yet.
    } on FormatException {
      // Defaults are safe when the config is being edited.
    }
    final port = linuxKernelPortFromConfig(value, environment: environment);
    return 'http://127.0.0.1:$port';
  }

  Future<(String, String)> _controlPaths() async {
    String? configuredSocket;
    String? configuredToken;
    try {
      final raw = await File(p.join(_configHome, 'config.json')).readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is Map && decoded['linux'] is Map) {
        final control = (decoded['linux'] as Map)['control'];
        if (control is Map) {
          if (control['socket'] is String) configuredSocket = control['socket'] as String;
          if (control['tokenFile'] is String) configuredToken = control['tokenFile'] as String;
        }
      }
    } on FileSystemException {
      // No configuration yet. Each environment override still takes effect.
    } on FormatException {
      // Fall through to the same runtime defaults.
    }
    String resolve(String key, String? configured, String fallback) {
      final env = environment[key];
      final value = env != null && env.isNotEmpty ? env : configured;
      return value == null || value.isEmpty ? fallback : expandLinuxControlPath(value, environment);
    }
    return (
      resolve('WHALE_RUNTIME_SOCKET', configuredSocket, p.join(_runtimeHome, 'runtime.sock')),
      resolve('WHALE_RUNTIME_TOKEN_FILE', configuredToken, p.join(_runtimeHome, 'runtime.token')),
    );
  }

  Future<Map<String, dynamic>> request(
    String action, [
    Map<String, dynamic> payload = const <String, dynamic>{},
  ]) async {
    final paths = await _controlPaths();
    String token;
    try {
      token = (await File(paths.$2).readAsString()).trim();
    } on FileSystemException catch (error) {
      if (error.osError?.errorCode == 2 &&
          await _pathMissing(paths.$2) &&
          await _pathMissing(paths.$1)) {
        throw LinuxRuntimeAbsent();
      }
      throw LinuxRuntimeException(
        'runtime_unavailable',
        '无法读取 Linux runtime 控制令牌。',
      );
    }
    if (!RegExp(r'^[a-f0-9]{64}$', caseSensitive: false).hasMatch(token)) {
      throw LinuxRuntimeException(
        'runtime_token_invalid',
        'Linux runtime 控制令牌无效。',
      );
    }
    Socket socket;
    try {
      socket = await Socket.connect(
        InternetAddress(paths.$1, type: InternetAddressType.unix),
        0,
        timeout: timeout,
      );
    } on SocketException catch (error) {
      if (error.osError?.errorCode == 2 && await _pathMissing(paths.$1)) {
        throw LinuxRuntimeAbsent();
      }
      throw LinuxRuntimeException(
        'runtime_unavailable',
        '无法连接 Linux runtime 控制接口。',
      );
    }
    try {
      socket.write(jsonEncode(<String, dynamic>{
        'version': 1,
        'token': token,
        'action': action,
        'payload': payload,
      }));
      socket.write('\n');
      await socket.flush();
      final raw = await socket
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(timeout);
      return decodeRuntimeResponse(raw);
    } on TimeoutException {
      throw LinuxRuntimeException(
        'runtime_timeout',
        'Linux runtime 响应超时。',
      );
    } on SocketException {
      throw LinuxRuntimeException(
        'runtime_disconnected',
        'Linux runtime 控制连接断开。',
      );
    } finally {
      socket.destroy();
    }
  }

  Future<({String path, String key, int pid})?> kernelEndpoint() async {
    final Map<String, dynamic> data;
    try {
      data = await request('kernel-endpoint');
    } on LinuxRuntimeAbsent {
      return null;
    }
    if (data.isEmpty) return null;
    final path = data['path'];
    final key = data['key'];
    final pid = data['pid'];
    if (path is! String ||
        !DesktopEndpoint.validUnixPath(path) ||
        key is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(key) ||
        pid is! int ||
        pid <= 0) {
      throw LinuxRuntimeException('runtime_response_invalid', '内核连接信息无效');
    }
    return (path: path, key: key, pid: pid);
  }

  // Supervisor 收到 stop 后会先关闭监听，再删除套接字。继续发 status 可能被重置连接。
  // 不跟随链接，也不把连接失败当成已停机。真正写入前 CLI 还会再次检查运行锁和数据锁。
  Future<void> waitForShutdown(
      {Duration limit = const Duration(seconds: 30)}) async {
    final (path, _) = await _controlPaths();
    final elapsed = Stopwatch()..start();
    while (!await _pathMissing(path)) {
      if (elapsed.elapsed >= limit) {
        throw LinuxRuntimeException('runtime_busy', '后台未完全退出，已取消重置');
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
  }

  Future<Map<String, dynamic>> status() => request('status');
  Future<Map<String, dynamic>> start({String? root}) async {
    try {
      return await request('start');
    } on LinuxRuntimeAbsent {
      if (root == null) rethrow;
      final script = p.join(root, 'linux', 'bin', 'whale-linux');
      final result = await Process.run(script, ['start'],
          workingDirectory: root, environment: environment);
      if (result.exitCode != 0) {
        throw LinuxRuntimeException(
            'runtime_start_failed', 'Linux runtime 启动失败，请查看启动日志。');
      }
      return request('status');
    }
  }

  Future<Map<String, dynamic>> stop() => request('stop-kernel');
  Future<Map<String, dynamic>> shutdown() => request('stop');
  Future<Map<String, dynamic>> restartKernel() => request('restart-kernel');
  Future<Map<String, dynamic>> restartBridge() => request('restart-bridge');
  Future<Map<String, dynamic>> diagnostics() => request('diagnostics');
  Future<Map<String, dynamic>> logs({
    String component = 'bridge',
    int lines = 200,
  }) =>
      request('logs', <String, dynamic>{
        'component': component,
        'lines': lines,
      });
}
