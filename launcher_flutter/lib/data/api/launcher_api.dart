import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path/path.dart' as p;

class LauncherApiException implements Exception {
  const LauncherApiException(this.message, {this.code});

  final String message;
  final String? code;

  @override
  String toString() => message;
}

class LauncherApiResult {
  const LauncherApiResult({required this.ok, required this.data, this.error});

  final bool ok;
  final Map<String, dynamic> data;
  final String? error;

  String string(String key, [String fallback = '']) {
    final value = data[key];
    return value is String ? value : fallback;
  }

  bool boolean(String key, [bool fallback = false]) {
    final value = data[key];
    return value is bool ? value : fallback;
  }

  num number(String key, [num fallback = 0]) {
    final value = data[key];
    return value is num ? value : fallback;
  }
}

class LauncherRuntimeSnapshot {
  const LauncherRuntimeSnapshot({
    this.nodeUp = false,
    this.nodeReady = false,
    this.externalNode = false,
    this.ownedNode = false,
    this.bridgeOnline = false,
    this.bridgeOwned = false,
    this.wechatOnline = false,
    this.verifiedWechatAccount = '',
    this.port = 8787,
    this.kernelPid = 0,
    this.uptimeSeconds = 0,
    this.provider = '',
    this.model = '',
    this.needsKey = false,
    this.hasKey = false,
    this.mock = false,
    this.bridgeLastSeenSeconds = -1,
    this.bridgeUia = false,
    this.bridgeListener = false,
    this.bridgeWechatPid = 0,
    this.error = '',
    this.lastUsage,
  });

  final bool nodeUp;
  final bool nodeReady;
  final bool externalNode;
  final bool ownedNode;
  final bool bridgeOnline;
  final bool bridgeOwned;
  final bool wechatOnline;
  final String verifiedWechatAccount;
  final int port;
  final int kernelPid;
  final int uptimeSeconds;
  final String provider;
  final String model;
  final bool needsKey;
  final bool hasKey;
  final bool mock;
  final int bridgeLastSeenSeconds;
  final bool bridgeUia;
  final bool bridgeListener;
  final int bridgeWechatPid;
  final String error;
  final Map<String, dynamic>? lastUsage;

  String get nodeLabel => !nodeUp
      ? '未启动'
      : nodeReady
          ? '运行中'
          : '等待就绪';
  String get bridgeLabel => bridgeOnline
      ? '在线'
      : nodeUp
          ? '离线'
          : '未启动';
  String get wechatLabel => wechatOnline
      ? '已连接'
      : bridgeOnline
          ? '待确认'
          : '未知';

  factory LauncherRuntimeSnapshot.fromJson(
    Map<String, dynamic> json, {
    int fallbackPort = 8787,
  }) {
    Map<String, dynamic> obj(Object? value) =>
        value is Map<String, dynamic> ? value : <String, dynamic>{};
    bool boolOf(Object? value) =>
        value == true || (value is String && value.toLowerCase() == 'true');
    int intOf(Object? value) => value is num ? value.toInt() : 0;
    final rawPort = intOf(json['port']);
    final port = rawPort >= 1 && rawPort <= 65535
        ? rawPort
        : (fallbackPort >= 1 && fallbackPort <= 65535 ? fallbackPort : 8787);
    final rawPid = intOf(json['pid']);
    final probe = obj(json['probe']);
    final wechat = obj(json['wechat']);
    final gateways = json['gateways'];
    final gateway = gateways is List
        ? gateways.map(obj).firstWhere((item) => item['platform'] == 'wechat',
            orElse: () =>
                gateways.length == 1 && obj(gateways.first)['platform'] == null
                    ? obj(gateways.first)
                    : <String, dynamic>{})
        : <String, dynamic>{};
    final bridge = obj(gateway['bridge'] ?? json['bridge']);
    final nodeOk = boolOf(json['ok']);
    final bridgeOnline = boolOf(bridge['online'] ?? json['bridgeOnline']);
    // 下线后内核仍保留上次账号。仅在线且通过窗口校验的心跳能确认当前账号。
    final verified = bridgeOnline && boolOf(bridge['accountOk']);
    final legacyOnline = boolOf(json['wechatOnline']) ||
        boolOf(wechat['online']) ||
        boolOf(gateway['online']);
    final bridgeSeen = bridge['lastSeenSec'];
    return LauncherRuntimeSnapshot(
      lastUsage: obj(json['budget'])['lastUsage'] is Map<String, dynamic>
          ? obj(json['budget'])['lastUsage'] as Map<String, dynamic>
          : null,
      nodeUp: boolOf(json['nodeUp']) || nodeOk || boolOf(probe['ok']),
      nodeReady: json.containsKey('nodeReady')
          ? boolOf(json['nodeReady'])
          : nodeOk || boolOf(probe['ready']),
      externalNode: boolOf(json['externalNode']),
      ownedNode: boolOf(json['ownedNode']),
      bridgeOnline: bridgeOnline,
      bridgeOwned: boolOf(json['bridgeOwned']),
      wechatOnline: bridge.containsKey('accountOk') ? verified : legacyOnline,
      verifiedWechatAccount:
          verified ? '${bridge['account'] ?? ''}'.trim() : '',
      port: port,
      kernelPid: rawPid > 0 ? rawPid : 0,
      uptimeSeconds: intOf(json['uptimeSec']),
      provider: '${json['provider'] ?? probe['provider'] ?? ''}',
      model: '${json['model'] ?? probe['model'] ?? ''}',
      needsKey: boolOf(json['needsKey']) || boolOf(probe['needsKey']),
      hasKey: boolOf(json['hasKey']) || boolOf(probe['hasKey']),
      mock: boolOf(json['mock']) || boolOf(probe['mock']),
      bridgeLastSeenSeconds: bridgeSeen is num ? bridgeSeen.toInt() : -1,
      bridgeUia: boolOf(bridge['uia']),
      bridgeListener: boolOf(bridge['listener']),
      bridgeWechatPid: intOf(bridge['wechatPid']),
      error: '${json['error'] ?? probe['message'] ?? ''}',
    );
  }
}

class LauncherApi {
  LauncherApi({
    String baseUrl = 'http://127.0.0.1:8787',
    http.Client? client,
    this.localRead,
    this.localWrite,
    this.windowsDataDirectory,
  })  : _baseUrl = baseUrl,
        _client = client ?? _createClient(baseUrl);

  static http.Client _createClient(String baseUrl) {
    if (Uri.parse(baseUrl).host != '127.0.0.1') return http.Client();
    // Windows 对未监听的回环端口会重试约两秒。只限制建连，不能截断已送达的保存请求。
    return IOClient(HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = const Duration(milliseconds: 100));
  }

  String _baseUrl;
  final http.Client _client;
  final Future<Map<String, dynamic>?> Function(String path)? localRead;
  final Future<Map<String, dynamic>?> Function(String path, Object? body)?
      localWrite;
  final String? windowsDataDirectory;
  int? _verifiedPort;
  bool _isOffline = false;
  bool _endpointVerified = false;
  String? _livenessLockRaw;
  bool? _livenessAlive;
  DateTime? _livenessCheckedAt;

  static const _livenessCacheFor = Duration(seconds: 5);

  String get baseUrl => _baseUrl;
  int? get discoveredPort => _verifiedPort;
  bool get isOffline => _isOffline;
  bool get endpointVerified =>
      !_isOffline && (!_usesWindowsDiscovery || _endpointVerified);

  bool get _usesWindowsDiscovery =>
      windowsDataDirectory != null && windowsDataDirectory!.isNotEmpty;

  int get _fallbackPort {
    final known = _verifiedPort;
    if (known != null) return known;
    final parsed = Uri.tryParse(_baseUrl)?.port ?? 0;
    return parsed >= 1 && parsed <= 65535 ? parsed : 8787;
  }

  Uri endpointUri(
    String path, [
    Map<String, String>? queryParameters,
  ]) {
    final uri = Uri.parse('$_baseUrl$path');
    return queryParameters == null
        ? uri
        : uri.replace(queryParameters: queryParameters);
  }

  Future<LauncherApiResult> _offline(
      String path, Object? body, bool write) async {
    _goOffline();
    Map<String, dynamic>? data;
    try {
      data = write
          ? await localWrite?.call(path, body)
          : await localRead?.call(path);
    } catch (error) {
      throw LauncherApiException('本地配置操作失败：$error', code: 'local');
    }
    if (data == null) {
      throw const LauncherApiException(refusedText, code: 'refused');
    }
    return LauncherApiResult(
        ok: data['ok'] == true, data: data, error: data['error'] as String?);
  }

  String? _goOffline() {
    _isOffline = true;
    _endpointVerified = false;
    return null;
  }

  Never _endpointFailure(String message) {
    _isOffline = false;
    _endpointVerified = false;
    throw LauncherApiException(message, code: 'endpoint');
  }

  // 恢复、重置前保守判断。最终写入仍由工具自身检查数据目录锁。
  Future<bool> canUseOfflineData() async {
    if (!_usesWindowsDiscovery) return !(await status()).nodeUp;
    try {
      if (await File(p.join(windowsDataDirectory!, '.data.lock.recover'))
          .exists()) {
        return false;
      }
      return await _resolveEndpoint() == null;
    } on LauncherApiException {
      return false;
    }
  }

  Future<String?> _resolveEndpoint() async {
    if (!_usesWindowsDiscovery) return _baseUrl;
    final dataDir = windowsDataDirectory!;
    final lockFile = File(p.join(dataDir, '.data.lock'));
    String rawLock;
    try {
      if (!await lockFile.exists()) {
        _livenessLockRaw = null;
        _livenessAlive = null;
        _livenessCheckedAt = null;
        return _goOffline();
      }
      rawLock = await lockFile.readAsString();
    } on FileSystemException {
      _endpointFailure('无法读取数据目录锁，已停止连接内核。');
    }
    final lock = _parseDataLock(rawLock);
    if (lock == null) {
      _endpointFailure('数据目录锁无效，已停止连接内核。');
    }
    if (lock.purpose != 'server') {
      _endpointFailure('数据目录正被其他任务占用，已停止连接内核。');
    }
    if (_livenessLockRaw == rawLock && _livenessAlive == false) {
      return _goOffline();
    }

    int? port;
    try {
      final rawPort =
          await File(p.join(dataDir, 'server-port.txt')).readAsString();
      port = _parsePort(rawPort);
    } on FileSystemException {
      port = null;
    }

    if (port != null) {
      final healthPid = await _probeHealth(port);
      if (healthPid != null) {
        if (healthPid != lock.pid) {
          if (await _lockHolderAlive(rawLock, lock.pid) == false) {
            return _goOffline();
          }
          _endpointFailure('端口对应的是另一套鲸鲸服务，已停止连接。');
        }
        _baseUrl = 'http://127.0.0.1:$port';
        _verifiedPort = port;
        _livenessLockRaw = null;
        _livenessAlive = null;
        _livenessCheckedAt = null;
        _isOffline = false;
        _endpointVerified = true;
        return _baseUrl;
      }
      if (await _lockHolderAlive(rawLock, lock.pid) == false) {
        return _goOffline();
      }
      _endpointFailure('内核健康校验失败，已停止连接以避免误触其他服务。');
    }

    if (await _lockHolderAlive(rawLock, lock.pid) == false) {
      return _goOffline();
    }
    _endpointFailure('内核端口文件缺失或无效，已停止连接。');
  }

  _DataLock? _parseDataLock(String raw) {
    Object? value;
    try {
      value = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (value is! Map) return null;
    final rawPid = value['pid'];
    if (rawPid is! int || rawPid <= 0 || rawPid > 0x7fffffff) {
      return null;
    }
    final purpose = value['purpose'];
    if (purpose is! String) return null;
    if (value.containsKey('version') && value['version'] != 1) return null;
    final host = value['host'];
    if (host != null) {
      if (host is! String ||
          host.isEmpty ||
          host.toLowerCase() != Platform.localHostname.toLowerCase()) {
        return null;
      }
    }
    final token = value['token'];
    if (token != null && (token is! String || token.length < 8)) return null;
    final startedAt = value['startedAt'];
    if (startedAt != null && (startedAt is! num || !startedAt.isFinite)) {
      return null;
    }
    return _DataLock(pid: rawPid, purpose: purpose);
  }

  int? _parsePort(String raw) {
    final text = raw.trim();
    if (text.isEmpty || !RegExp(r'^[0-9]+$').hasMatch(text)) return null;
    final port = int.tryParse(text);
    if (port == null || port < 1 || port > 65535) return null;
    return port;
  }

  Future<int?> _probeHealth(int port) async {
    final request = http.Request(
      'GET',
      Uri.parse('http://127.0.0.1:$port/healthz'),
    )
      ..followRedirects = false
      ..headers['Accept'] = 'application/json';
    try {
      final streamed =
          await _client.send(request).timeout(const Duration(seconds: 3));
      final response = await http.Response.fromStream(streamed)
          .timeout(const Duration(seconds: 3));
      if (response.statusCode != 200) return null;
      final value = jsonDecode(response.body);
      if (value is! Map) return null;
      if (value['ok'] != true ||
          value['up'] != true ||
          value['service'] != 'whale-girl') {
        return null;
      }
      final rawPid = value['pid'];
      if (rawPid is! int || rawPid <= 0 || rawPid > 0x7fffffff) {
        return null;
      }
      return rawPid;
    } catch (_) {
      return null;
    }
  }

  Future<bool?> _isProcessAlive(int processId) async {
    if (processId <= 0) return false;
    if (processId == pid) return true;
    if (Platform.isWindows) {
      try {
        final result = await Process.run(
          'tasklist',
          <String>['/FI', 'PID eq $processId', '/FO', 'CSV', '/NH'],
          runInShell: false,
        ).timeout(const Duration(seconds: 3));
        final output = '${result.stdout}'.trim();
        final error = '${result.stderr}'.trim();
        if (result.exitCode != 0 || error.isNotEmpty) return null;
        if (RegExp('^"[^"]*","$processId",', multiLine: true)
            .hasMatch(output)) {
          return true;
        }
        if (output.isEmpty) return null;
        final lower = output.toLowerCase();
        if (lower.contains('error') ||
            lower.contains('denied') ||
            output.contains('错误') ||
            output.contains('拒绝')) {
          return null;
        }
        return false;
      } catch (_) {
        return null;
      }
    }
    if (Platform.isLinux) {
      try {
        return await Directory('/proc/$processId').exists();
      } on FileSystemException {
        return null;
      }
    }
    return null;
  }

  Future<bool?> _lockHolderAlive(String rawLock, int lockPid) async {
    final now = DateTime.now();
    if (_livenessLockRaw == rawLock && _livenessAlive != null) {
      if (_livenessAlive == false) return false;
      final checked = _livenessCheckedAt;
      if (checked != null && now.difference(checked) < _livenessCacheFor) {
        return _livenessAlive;
      }
    }
    final alive = await _isProcessAlive(lockPid);
    _livenessLockRaw = rawLock;
    _livenessAlive = alive;
    _livenessCheckedAt = now;
    return alive;
  }

  static const timeoutText = '内核没响应（可能正在整理图库），等几秒再试；别重复上传。';
  static const refusedText = '内核没在运行（连接被拒绝）。先点顶栏「启动」，或者直接在分类文件夹里拖图片。';

  Future<LauncherApiResult> get(
    String path, {
    int timeoutSeconds = 10,
  }) async {
    final base = await _resolveEndpoint();
    if (base == null) return _offline(path, null, false);
    try {
      final response =
          await _client.get(Uri.parse('$base$path'), headers: const {
        'Accept': 'application/json',
      }).timeout(Duration(seconds: timeoutSeconds));
      _isOffline = false;
      _endpointVerified = true;
      return _decode(response);
    } on TimeoutException {
      throw const LauncherApiException(timeoutText, code: 'timeout');
    } on SocketException {
      return _afterTransportFailure(path, null, false);
    } on http.ClientException {
      return _afterTransportFailure(path, null, false);
    }
  }

  Future<LauncherApiResult> post(
    String path,
    Object? body, {
    int? timeoutSeconds,
  }) async {
    // 内核允许微信账号扫描运行 30 秒，另外留出返回结果的时间。
    final scanning = path == '/api/wechat/accounts/refresh';
    final seconds = timeoutSeconds ?? (scanning ? 35 : 10);
    final base = await _resolveEndpoint();
    if (base == null) return _offline(path, body, true);
    try {
      final response = await _client
          .post(
            Uri.parse('$base$path'),
            headers: const {
              'Accept': 'application/json',
              'Content-Type': 'application/json; charset=utf-8',
            },
            body: jsonEncode(body),
          )
          .timeout(Duration(seconds: seconds));
      _isOffline = false;
      _endpointVerified = true;
      return _decode(response);
    } on TimeoutException {
      if (scanning) {
        throw const LauncherApiException('扫描微信账号超时，请确认微信已登录后再刷新。',
            code: 'timeout');
      }
      throw const LauncherApiException(timeoutText, code: 'timeout');
    } on SocketException {
      return _afterTransportFailure(path, body, true);
    } on http.ClientException {
      return _afterTransportFailure(path, body, true);
    }
  }

  Future<LauncherApiResult> _afterTransportFailure(
    String path,
    Object? body,
    bool write,
  ) async {
    if (!_usesWindowsDiscovery) return _offline(path, body, write);
    _endpointVerified = false;
    if (write) {
      throw const LauncherApiException(refusedText, code: 'refused');
    }
    final nextBase = await _resolveEndpoint();
    if (nextBase == null) return _offline(path, null, false);
    throw const LauncherApiException(refusedText, code: 'refused');
  }

  LauncherApiResult _decode(http.Response response) {
    Map<String, dynamic> json = <String, dynamic>{};
    final body = response.body;
    if (body.trim().isNotEmpty) {
      try {
        final value = jsonDecode(body);
        if (value is Map<String, dynamic>) json = value;
      } catch (_) {
        return LauncherApiResult(
          ok: false,
          data: json,
          error: '内核返回了无法读取的 JSON（HTTP ${response.statusCode}）。',
        );
      }
    }
    final topError = json['error'];
    final probe = json['probe'];
    var error = topError is String ? topError : '';
    if (error.isEmpty && probe is Map<String, dynamic>) {
      final message = probe['message'];
      final detail = probe['detail'];
      if (message is String) error = message;
      if (detail is String && detail.isNotEmpty) {
        error = error.isEmpty ? detail : '$error：$detail';
      }
    }
    final ok = response.statusCode >= 200 &&
        response.statusCode < 300 &&
        json['ok'] == true;
    if (error.isEmpty && !ok) {
      error = '请求失败（HTTP ${response.statusCode}）。';
    }
    return LauncherApiResult(
        ok: ok, data: json, error: error.isEmpty ? null : error);
  }

  Future<Map<String, dynamic>> config({int timeoutSeconds = 8}) async {
    final result = await get('/api/config', timeoutSeconds: timeoutSeconds);
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> patchConfig(
    Map<String, dynamic> patch, {
    int timeoutSeconds = 10,
  }) async {
    final result = await post(
      '/api/config',
      <String, dynamic>{'patch': patch},
      timeoutSeconds: timeoutSeconds,
    );
    _throwIfFailed(result);
    return result.data;
  }

  Future<LauncherRuntimeSnapshot> status() async {
    try {
      final result = await get('/api/status', timeoutSeconds: 3);
      if (!result.ok) {
        return LauncherRuntimeSnapshot(
          error: result.error ?? '',
          nodeUp: false,
          port: _fallbackPort,
        );
      }
      return LauncherRuntimeSnapshot.fromJson(
        result.data,
        fallbackPort: _fallbackPort,
      );
    } on LauncherApiException catch (error) {
      return LauncherRuntimeSnapshot(
        error: error.message,
        port: _fallbackPort,
      );
    }
  }

  Future<List<Map<String, dynamic>>> recent({int limit = 10}) async {
    final result = await get('/api/recent?limit=$limit', timeoutSeconds: 3);
    _throwIfFailed(result);
    return _listFrom(result.data, const ['items', 'recent']);
  }

  Future<List<Map<String, dynamic>>> accounts() async {
    final result = await get('/api/wechat/accounts', timeoutSeconds: 25);
    _throwIfFailed(result);
    return _listFrom(result.data, const ['accounts', 'items']);
  }

  Future<List<Map<String, dynamic>>> contacts() async {
    final result = await get('/api/wechat/contacts', timeoutSeconds: 20);
    _throwIfFailed(result);
    return _listFrom(result.data, const ['contacts', 'items', 'friends']);
  }

  Future<List<Map<String, dynamic>>> reminders() async {
    final result = await get('/api/reminders', timeoutSeconds: 8);
    _throwIfFailed(result);
    return _listFrom(result.data, const ['reminders', 'items']);
  }

  Future<Map<String, dynamic>> personPresets() async {
    final result = await get('/api/persona/presets');
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> pluginsStatus() async {
    final result = await get('/api/plugins/status');
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> momentsLatest() async {
    final result = await get('/api/moments/latest', timeoutSeconds: 12);
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> stickersStatus() async {
    final result = await get('/api/stickers/status', timeoutSeconds: 8);
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> settings({int timeoutSeconds = 8}) async {
    final result = await get('/api/settings', timeoutSeconds: timeoutSeconds);
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> saveSettings(
    Map<String, dynamic> settings, {
    int timeoutSeconds = 12,
  }) async {
    final result = await post(
      '/api/settings',
      settings,
      timeoutSeconds: timeoutSeconds,
    );
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> testSettings({
    Map<String, dynamic> body = const <String, dynamic>{},
  }) async {
    final result = await post(
      '/api/settings/test',
      body,
      timeoutSeconds: 60,
    );
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> testService(
    String kind,
    Map<String, dynamic> body,
  ) async {
    final result = await post(
      '/api/settings/test-service',
      <String, dynamic>{'kind': kind, ...body},
      timeoutSeconds: 60,
    );
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> testVision(
    Map<String, dynamic> body,
  ) async {
    final result = await post(
      '/api/vision/test',
      body,
      timeoutSeconds: 60,
    );
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> clearSecrets(List<String> paths) async {
    final result = await post(
      '/api/config/clear-secrets',
      <String, dynamic>{'paths': paths},
      timeoutSeconds: 12,
    );
    _throwIfFailed(result);
    return result.data;
  }

  Future<Map<String, dynamic>> resetConfig(List<String> paths) async {
    final result = await post(
      '/api/config/reset',
      <String, dynamic>{'paths': paths},
      timeoutSeconds: 12,
    );
    _throwIfFailed(result);
    return result.data;
  }

  List<Map<String, dynamic>> _listFrom(
    Map<String, dynamic> data,
    List<String> keys,
  ) {
    for (final key in keys) {
      final value = data[key];
      if (value is List) {
        return value
            .whereType<Map<String, dynamic>>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList(growable: false);
      }
    }
    return const <Map<String, dynamic>>[];
  }

  void _throwIfFailed(LauncherApiResult result) {
    if (!result.ok) {
      throw LauncherApiException(result.error ?? '请求失败。');
    }
  }

  void close() => _client.close();
}

class _DataLock {
  const _DataLock({required this.pid, required this.purpose});

  final int pid;
  final String purpose;
}
