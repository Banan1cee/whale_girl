import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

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
    this.wechatAccountIssue = '',
    this.port = 8787,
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
  final String wechatAccountIssue;
  final int port;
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

  factory LauncherRuntimeSnapshot.fromJson(Map<String, dynamic> json) {
    Map<String, dynamic> obj(Object? value) =>
        value is Map<String, dynamic> ? value : <String, dynamic>{};
    bool boolOf(Object? value) =>
        value == true || (value is String && value.toLowerCase() == 'true');
    int intOf(Object? value) => value is num ? value.toInt() : 0;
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
      nodeReady: boolOf(json['nodeReady']) || nodeOk || boolOf(probe['ready']),
      externalNode: boolOf(json['externalNode']),
      ownedNode: boolOf(json['ownedNode']),
      bridgeOnline: bridgeOnline,
      bridgeOwned: boolOf(json['bridgeOwned']),
      wechatOnline: bridge.containsKey('accountOk') ? verified : legacyOnline,
      wechatAccountIssue: bridgeOnline && bridge['accountOk'] == false
          ? '${bridge['accountWhy'] ?? ''}'.trim()
          : '',
      verifiedWechatAccount:
          verified ? '${bridge['account'] ?? ''}'.trim() : '',
      port: intOf(json['port']) == 0 ? 8787 : intOf(json['port']),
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
    this.portResolver,
    String baseUrl = 'http://127.0.0.1:8787',
    http.Client? client,
    this.localRead,
    this.localWrite,
  })  : _baseUrl = baseUrl,
        _client = client ?? _createClient(baseUrl);

  static http.Client _createClient(String baseUrl) {
    if (Uri.parse(baseUrl).host != '127.0.0.1') return http.Client();
    // Windows 对未监听的回环端口会重试约两秒。只限制建连，不能截断已送达的保存请求。
    return IOClient(HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = const Duration(milliseconds: 100));
  }

  final String _baseUrl;
  final int Function()? portResolver;
  String get baseUrl =>
      portResolver == null ? _baseUrl : 'http://127.0.0.1:${portResolver!()}';
  final http.Client _client;
  final Future<Map<String, dynamic>?> Function(String path)? localRead;
  final Future<Map<String, dynamic>?> Function(String path, Object? body)?
      localWrite;

  Future<LauncherApiResult> _offline(
      String path, Object? body, bool write) async {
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

  static const timeoutText = '内核没响应（可能正在整理图库），等几秒再试；别重复上传。';
  static const refusedText = '内核没在运行（连接被拒绝）。先点顶栏「启动」，或者直接在分类文件夹里拖图片。';

  Future<LauncherApiResult> get(
    String path, {
    int timeoutSeconds = 10,
  }) async {
    try {
      final response =
          await _client.get(Uri.parse('$baseUrl$path'), headers: const {
        'Accept': 'application/json',
      }).timeout(Duration(seconds: timeoutSeconds));
      return _decode(response);
    } on TimeoutException {
      throw const LauncherApiException(timeoutText, code: 'timeout');
    } on SocketException {
      return _offline(path, null, false);
    } on http.ClientException {
      return _offline(path, null, false);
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
    try {
      final response = await _client
          .post(
            Uri.parse('$baseUrl$path'),
            headers: const {
              'Accept': 'application/json',
              'Content-Type': 'application/json; charset=utf-8',
            },
            body: jsonEncode(body),
          )
          .timeout(Duration(seconds: seconds));
      return _decode(response);
    } on TimeoutException {
      if (scanning) {
        throw const LauncherApiException('扫描微信账号超时，请确认微信已登录后再刷新。',
            code: 'timeout');
      }
      throw const LauncherApiException(timeoutText, code: 'timeout');
    } on SocketException {
      return _offline(path, body, true);
    } on http.ClientException {
      return _offline(path, body, true);
    }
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
    final port = Uri.parse(baseUrl).port;
    try {
      final result = await get('/api/status', timeoutSeconds: 3);
      if (!result.ok) {
        return LauncherRuntimeSnapshot(
          port: port,
          error: result.error ?? '',
          nodeUp: false,
        );
      }
      return LauncherRuntimeSnapshot.fromJson({...result.data, 'port': port});
    } on LauncherApiException catch (error) {
      return LauncherRuntimeSnapshot(port: port, error: error.message);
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
