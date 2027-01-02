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

class _SourceBusy extends HttpException {
  const _SourceBusy() : super('HTTP 503');
}

extension _WindowsTransfer on WindowsUpdate {
  static const _probeBytes = 256 * 1024;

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
          total < UpdateConcurrency.minimum ||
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
      String url, File file, int size, void Function(int, int) progress) async {
    final abort = Completer<void>();
    final drained = Completer<void>();
    final output = await file.open(mode: FileMode.write);
    final control = UpdateConcurrency();
    final watch = Stopwatch()..start();
    final retries = <(int, int)>[];
    var pending = Future<void>.value();
    var received = 0, cursor = 0, active = 0;
    late void Function() fill;
    Object? failure;
    StackTrace? trace;

    Future<void> segment(int start, int end, bool retry) async {
      var position = start;
      final launchedAt = control.target;
      try {
        final response =
            await _open(url, offset: start, end: end, group: abort);
        if (!_matchesRange(response, start, end, size)) {
          await response.stream.listen(null).cancel();
          throw const HttpException('分片范围不匹配');
        }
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
          });
          await pending;
          if (abort.isCompleted) return;
          control.record(watch.elapsed, received, size - cursor,
              active: active);
          progress(received, control.target);
          if (active < control.target) fill();
        }
        if (position != end + 1) throw const HttpException('分片不完整');
      } on Exception catch (error) {
        _checkActive();
        final interrupted = error is SocketException ||
            error is http.ClientException ||
            error is TimeoutException ||
            (error is HttpException && error.message == '分片不完整');
        // 部分镜像会直接断开超过限制的连接，连响应头都不会返回。
        final overloaded = launchedAt > UpdateConcurrency.minimum &&
            (error is _SourceBusy || interrupted);
        if (abort.isCompleted ||
            retry ||
            position > end ||
            !(overloaded || (interrupted && position > start))) {
          rethrow;
        }
        // 同一批分片受限只降一次。缺口重新排队，等空出连接再补，避免重试超限。
        if (launchedAt <= control.target) {
          control.backOff(watch.elapsed, received);
          progress(received, control.target);
        }
        retries.add((position, end));
      }
    }

    // 每条连接完成后再领下一段。降档时保留已发出的请求，空出的名额不再补齐。
    fill = () {
      while (!abort.isCompleted &&
          active < control.target &&
          (cursor < size || retries.isNotEmpty)) {
        final retry = retries.isNotEmpty;
        final int start, end;
        if (retry) {
          (start, end) = retries.removeLast();
        } else {
          start = cursor;
          cursor += control.nextLength(size - cursor, control.target - active);
          end = cursor - 1;
        }
        active++;
        unawaited(segment(start, end, retry)
            .catchError((Object error, StackTrace stack) {
          failure ??= error;
          trace ??= stack;
          if (!abort.isCompleted) abort.complete();
        }).whenComplete(() {
          active--;
          fill();
        }));
      }
      if (active == 0) drained.complete();
    };

    try {
      fill();
      // 先等同源请求与写入全部结束再换源，避免迟到的分片混写。
      await drained.future;
      if (failure != null) Error.throwWithStackTrace(failure!, trace!);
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
      var lanes = UpdateConcurrency.minimum;
      String desc() => '$label · $host · $lanes 路并发';
      var percent = -1;
      progress('正在下载（${desc()}）…');
      try {
        await _segments(target, file, total, (received, targetLanes) {
          final next = received * 100 ~/ total;
          if (next == percent && lanes == targetLanes) return;
          lanes = targetLanes;
          percent = next;
          progress('正在下载 $next%（${(received / 1048576).toStringAsFixed(1)} / '
              '${(total / 1048576).toStringAsFixed(1)} MiB） · ${desc()}');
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
        '$label分片下载失败（${failures.join("、")}）。没有可用的分片下载源，请稍后重试。');
  }
}
