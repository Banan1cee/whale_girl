import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 一个源失败不能抢先结束请求，慢源也不应阻塞已经通过校验的结果。
Future<T?> firstValidFeed<T extends Object>(
    List<String> sources, T? Function(String) parse, Duration timeout) async {
  if (sources.isEmpty) return null;
  final client = HttpClient()..connectionTimeout = timeout;
  final result = Completer<T?>();
  var remaining = sources.length;
  Future<void> attempt(String url) async {
    try {
      final request = await client.getUrl(Uri.parse(url));
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close();
      if (response.statusCode != 200) return;
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (bytes.length + chunk.length > 512 * 1024) return;
        bytes.add(chunk);
      }
      final value = parse(utf8.decode(bytes.takeBytes()));
      if (value != null && !result.isCompleted) result.complete(value);
    } catch (_) {
      // 其他源仍可用，全部失败时由调用方决定是否回退本地缓存。
    } finally {
      if (--remaining == 0 && !result.isCompleted) result.complete(null);
    }
  }

  try {
    for (final url in sources) {
      unawaited(attempt(url));
    }
    return await result.future.timeout(timeout, onTimeout: () => null);
  } finally {
    client.close(force: true);
  }
}
