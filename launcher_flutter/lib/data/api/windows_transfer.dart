part of 'windows_update.dart';

typedef _Route = ({UpdateSource source, int? rangeSize, int? micros});

extension _WindowsTransfer on WindowsUpdate {
  static const _probeBytes = 256 * 1024;
  static const _threshold = 8 * 1024 * 1024;

  bool _matchesRange(
      http.StreamedResponse response, int start, int end, int size) {
    return response.statusCode == 206 &&
        response.headers['content-range'] == 'bytes $start-$end/$size' &&
        (response.contentLength == null ||
            response.contentLength == end - start + 1);
  }

  Future<_Route> _probe(UpdateSource candidate, String url, int? size) async {
    const deadline = Duration(seconds: 4);
    final stop = Completer<void>();
    final timer = Timer(deadline, () {
      if (!stop.isCompleted) stop.complete();
    });
    final watch = Stopwatch()..start();
    try {
      final response = await _open('${candidate.prefix}$url',
          end: _probeBytes - 1, timeout: deadline, group: stop);
      // 旧清单可能没有字节数。探得的总长只用于该源分片，最终摘要始终取自官方。
      final total = size ??
          int.tryParse(
              response.headers['content-range']?.split('/').last ?? '');
      final ranges = total != null &&
          total >= _threshold &&
          total <= WindowsUpdate._limit &&
          _matchesRange(response, 0, _probeBytes - 1, total);
      if (!ranges &&
          (response.statusCode != 200 || response.contentLength != size)) {
        await response.stream.listen(null).cancel();
      } else {
        var count = 0;
        await for (final chunk in response.stream.timeout(deadline)) {
          _checkActive();
          count += chunk.length;
          if (count >= _probeBytes) {
            if (ranges && count != _probeBytes) break;
            return (
              source: candidate,
              rangeSize: ranges ? total : null,
              micros: watch.elapsedMicroseconds
            );
          }
        }
      }
    } on Exception catch (error) {
      _checkActive();
      if (error is FileSystemException) rethrow;
      log?.call('${candidate.label} · 测速失败（${WindowsUpdate._reason(error)}）');
    } finally {
      timer.cancel();
      if (!stop.isCompleted) stop.complete();
    }
    return (source: candidate, rangeSize: null, micros: null);
  }

  Future<List<_Route>> _routes(
      String url, int? size, void Function(String) progress) async {
    final auto = source == UpdateSource.automatic;
    final sources = auto ? UpdateSource.values.skip(1) : [source];
    if ((size != null && size < _threshold) || (!auto && !accelerate)) {
      return [
        for (final item in sources)
          (source: item, rangeSize: null, micros: null)
      ];
    }
    progress(auto ? '正在测速并选择下载源…' : '正在检查${source.label}的分片支持…');
    final results = await Future.wait(sources.map((s) => _probe(s, url, size)));
    _checkActive();
    // 不把错误页或只回了响应头的节点排在有效传输前。测速超时的源仍可单连接兜底。
    results.sort((a, b) {
      if (accelerate && (a.rangeSize == null) != (b.rangeSize == null)) {
        return a.rangeSize != null ? -1 : 1;
      }
      final speed = (a.micros ?? 0x7fffffff).compareTo(b.micros ?? 0x7fffffff);
      return speed != 0 ? speed : a.source.index.compareTo(b.source.index);
    });
    return results;
  }

  Future<void> _segments(String url, File file, int size, int count,
      void Function(int) progress) async {
    final abort = Completer<void>();
    final output = await file.open(mode: FileMode.write);
    var pending = Future<void>.value();
    var received = 0;
    Future<void> segment(int i) async {
      final start = size * i ~/ count;
      final end = size * (i + 1) ~/ count - 1;
      try {
        final response =
            await _open(url, offset: start, end: end, group: abort);
        if (!_matchesRange(response, start, end, size)) {
          await response.stream.listen(null).cancel();
          throw const HttpException('分片范围不匹配');
        }
        var position = start;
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
      } catch (_) {
        if (!abort.isCompleted) abort.complete();
        rethrow;
      }
    }

    try {
      // 等全部请求退出后才允许删除或复用文件，防止迟到的分片污染单连接重试。
      await Future.wait(List.generate(count, segment));
    } finally {
      await output.close();
    }
  }

  Future<void> _transfer(File file, String url, String label, int? size,
      String hash, void Function(String) progress) async {
    final routes = await _routes(url, size, progress);
    final failures = <String>{};
    var offset = 0;
    // 给最快的源一次原地续传机会，手动指定时只访问选定的安装包来源。
    final _Route retry =
        (source: routes.first.source, rangeSize: null, micros: null);
    final attempts = [routes.first, retry, ...routes.skip(1)];
    for (final (index, route) in attempts.indexed) {
      _checkActive();
      final host = route.source.label;
      final target = '${route.source.prefix}$url';
      final action = offset > 0
          ? '续传'
          : index == 0
              ? '下载'
              : '重试';
      final rangeSize = route.rangeSize;
      var percent = -1;
      void report(int received, int? total, [int connections = 1]) {
        final downloaded = (received / 1048576).toStringAsFixed(1);
        if (total != null && total > 0) {
          final next = (received * 100 ~/ total).clamp(0, 100);
          if (next == percent) return;
          percent = next;
          progress(
              '正在下载 $next%（$downloaded / ${(total / 1048576).toStringAsFixed(1)} MB）'
              ' · $label · $host · ${connections == 1 ? "单连接" : "$connections 路并发"}');
        } else {
          progress('正在下载 $downloaded MB（总大小未知） · $label · $host');
        }
      }

      if (accelerate && rangeSize != null && offset == 0) {
        const chunk = 1024 * 1024;
        final count = ((rangeSize + chunk - 1) ~/ chunk).clamp(1, 32);
        progress('正在下载$label（$host · $count 路并发）…');
        try {
          await _segments(target, file, rangeSize, count,
              (n) => report(n, rangeSize, count));
          _checkActive();
          if ((await sha256.bind(file.openRead()).first).toString() == hash) {
            return;
          }
          failures.add('SHA-256 校验不一致');
        } on FileSystemException {
          rethrow;
        } on Exception catch (error) {
          _checkActive();
          log?.call('$label · $host · 分片失败（${WindowsUpdate._reason(error)}）');
        }
        await file.delete();
        _checkActive();
        percent = -1;
        progress('分片下载未通过，正在改用单连接…');
      }
      progress('正在$action$label（$host）…');
      if (route.source == UpdateSource.github) progress('正在连接官方下载源…');
      String reason;
      try {
        final response = await _open(target, offset: offset);
        reason = await _receive(response, file, offset, size, hash, report);
        _checkActive();
        if (reason.isEmpty) return;
        offset = 0;
      } on FileSystemException {
        rethrow;
      } on FormatException {
        rethrow;
      } on Exception catch (error) {
        _checkActive();
        if (error is! IOException &&
            error is! http.ClientException &&
            error is! TimeoutException) {
          rethrow;
        }
        reason = WindowsUpdate._reason(error);
        final length = await file.exists() ? await file.length() : 0;
        offset = size != null &&
                length < size &&
                !(error is HttpException && error.message == 'HTTP 416')
            ? length
            : 0;
      }
      if (offset == 0 && await file.exists()) await file.delete();
      failures.add(reason);
      log?.call('$label · $host · $action失败（$reason）');
    }
    throw _SourcesExhausted(
        '$label下载失败（${failures.join("、")}）。可更换来源或在浏览器中下载完整包。');
  }

  Future<String> _receive(http.StreamedResponse response, File file, int offset,
      int? expected, String hash, void Function(int, int?) progress) async {
    final append = response.statusCode == 206;
    final length = response.contentLength;
    final start = append ? offset : 0;
    if (append &&
        (expected == null ||
            response.headers['content-range'] !=
                'bytes $start-${expected - 1}/$expected')) {
      await response.stream.listen(null).cancel();
      return '续传范围不匹配';
    }
    const limit = WindowsUpdate._limit;
    final total = expected ?? length;
    if ((total != null && total > limit) ||
        (length != null && expected != null && start + length != expected)) {
      await response.stream.listen(null).cancel();
      return '安装包大小不匹配';
    }
    var received = start;
    final output =
        await file.open(mode: append ? FileMode.append : FileMode.write);
    try {
      await for (final chunk
          in response.stream.timeout(const Duration(seconds: 25))) {
        _checkActive();
        received += chunk.length;
        if (received > (total ?? limit)) return '安装包大小不匹配';
        await output.writeFrom(chunk);
        progress(received, total);
      }
    } finally {
      await output.close();
    }
    if (received == 0) return '下载内容为空';
    if (total != null && received < total) {
      // 分块传输也可能提前结束，保留已写入的字节供下一次请求续传。
      throw const HttpException('传输中断');
    }
    _checkActive();
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString() == hash ? '' : 'SHA-256 校验不一致';
  }
}
