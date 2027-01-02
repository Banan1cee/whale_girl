part of 'windows_update.dart';

enum _Source {
  github('GitHub', ''),
  proxy('gh-proxy.com', 'https://gh-proxy.com/'),
  net('ghproxy.net', 'https://ghproxy.net/'),
  fast('ghfast.top', 'https://ghfast.top/');

  const _Source(this.label, this.prefix);
  final String label, prefix;
}

typedef _Route = ({_Source source, int size, int micros});

extension _WindowsTransfer on WindowsUpdate {
  static const _probeBytes = 256 * 1024;
  static const _parallelism = 32;

  bool _matchesRange(
      http.StreamedResponse response, int start, int end, int size) {
    return response.headers['content-range'] == 'bytes $start-$end/$size' &&
        (response.contentLength == null ||
            response.contentLength == end - start + 1);
  }

  Future<_Route> _probe(_Source source, String url, int? size) async {
    const deadline = Duration(seconds: 4);
    final stop = Completer<void>();
    final timer = Timer(deadline, () {
      if (!stop.isCompleted) stop.complete();
    });
    final watch = Stopwatch()..start();
    try {
      final response = await _open('${source.prefix}$url',
          end: _probeBytes - 1, timeout: deadline, group: stop);
      // 老清单可能没有大小。只采信与本次范围吻合的总长，文件摘要仍取自官方。
      final total = size ??
          int.tryParse(
              response.headers['content-range']?.split('/').last ?? '');
      final length = total != null && total < _probeBytes ? total : _probeBytes;
      if (total == null ||
          total < _parallelism ||
          total > WindowsUpdate._limit ||
          !_matchesRange(response, 0, length - 1, total)) {
        await response.stream.listen(null).cancel();
        throw const HttpException('分片范围不匹配');
      }
      var received = 0;
      await for (final chunk in response.stream.timeout(deadline)) {
        _checkActive();
        received += chunk.length;
        if (received > length) throw const HttpException('分片过长');
      }
      if (stop.isCompleted) throw TimeoutException('测速超时');
      if (received != length) throw const HttpException('分片不完整');
      return (source: source, size: total, micros: watch.elapsedMicroseconds);
    } finally {
      timer.cancel();
      if (!stop.isCompleted) stop.complete();
    }
  }

  Future<void> _segments(
      String url, File file, int size, void Function(int) progress) async {
    final abort = Completer<void>();
    final output = await file.open(mode: FileMode.write);
    var pending = Future<void>.value();
    var received = 0;
    Future<void> segment(int i) async {
      final start = size * i ~/ _parallelism;
      final end = size * (i + 1) ~/ _parallelism - 1;
      var position = start;
      try {
        for (var attempt = 0;; attempt++) {
          if (abort.isCompleted) return;
          final response =
              await _open(url, offset: position, end: end, group: abort);
          if (!_matchesRange(response, position, end, size)) {
            await response.stream.listen(null).cancel();
            throw const HttpException('分片范围不匹配');
          }
          try {
            await for (final chunk
                in response.stream.timeout(const Duration(seconds: 25))) {
              _checkActive();
              if (abort.isCompleted) return;
              if (position + chunk.length > end + 1) {
                throw const HttpException('分片过长');
              }
              // 同一文件句柄不能并发 seek。每路只保留当前块，落盘后再接收下一块。
              pending = pending.then((_) async {
                await output.setPosition(position);
                await output.writeFrom(chunk);
                position += chunk.length;
                received += chunk.length;
                progress(received);
              });
              await pending;
            }
            if (position != end + 1) throw const HttpException('分片不完整');
            return;
          } on Exception catch (error) {
            _checkActive();
            // 中断只补本路的缺口，绝不把分片请求改成整包单连接。
            final interrupted = error is SocketException ||
                error is http.ClientException ||
                error is TimeoutException ||
                (error is HttpException && error.message == '分片不完整');
            if (!interrupted ||
                attempt != 0 ||
                position <= start ||
                position > end) {
              rethrow;
            }
          }
        }
      } catch (_) {
        if (!abort.isCompleted) abort.complete();
        rethrow;
      }
    }

    try {
      // 等同源请求全部结束再换源，下一轮打开文件时截断，避免迟到的分片混写。
      await Future.wait(List.generate(_parallelism, segment));
    } finally {
      await output.close();
    }
  }

  Future<void> _transfer(File file, String url, String label, int? size,
      String hash, void Function(String) progress) async {
    final failures = <String>{};
    void failed(_Source source, String step, String reason) {
      failures.add(reason);
      log?.call('$label · ${source.label} · $step失败（$reason）');
    }

    progress('正在自动测速并选择最快的分片下载源…');
    final routes = <_Route>[];
    await Future.wait(_Source.values.map((source) async {
      try {
        routes.add(await _probe(source, url, size));
      } on FileSystemException {
        rethrow;
      } on Exception catch (error) {
        _checkActive();
        failed(source, '测速', WindowsUpdate._reason(error));
      }
    }));
    _checkActive();
    routes.sort((a, b) {
      final speed = a.micros.compareTo(b.micros);
      return speed != 0 ? speed : a.source.index.compareTo(b.source.index);
    });

    for (final route in routes) {
      _checkActive();
      final host = route.source.label;
      final target = '${route.source.prefix}$url';
      final total = route.size;
      final desc = '$label · $host · $_parallelism 路并发';
      var percent = -1;
      progress('正在下载（$desc）…');
      try {
        await _segments(target, file, total, (received) {
          final next = received * 100 ~/ total;
          if (next == percent) return;
          percent = next;
          progress('正在下载 $next%（${(received / 1048576).toStringAsFixed(1)} / '
              '${(total / 1048576).toStringAsFixed(1)} MiB） · $desc');
        });
        _checkActive();
        if ((await sha256.bind(file.openRead()).first).toString() == hash) {
          return;
        }
        failed(route.source, '校验', 'SHA-256 校验不一致');
      } on FileSystemException {
        rethrow;
      } on Exception catch (error) {
        _checkActive();
        failed(route.source, '分片下载', WindowsUpdate._reason(error));
      }
    }
    _checkActive();
    throw _SourcesExhausted(
        '$label分片下载失败（${failures.join("、")}）。没有可用的 $_parallelism 路并发下载源，请稍后重试。');
  }
}
