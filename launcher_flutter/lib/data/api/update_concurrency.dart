import 'dart:math' as math;

/// 每个下载源独立采样。用实际落盘的字节衡量收益，测速不计入进度。
class UpdateConcurrency {
  static const minimum = 4;
  static const maximum = 32;
  static const _minBlock = 512 * 1024;
  static const _maxBlock = 4 * 1024 * 1024;
  static const _firstCooldown = Duration(seconds: 5);

  int _target = minimum;
  int get target => _target;
  int _block = _minBlock;
  int _lastBytes = 0;
  Duration _lastTime = Duration.zero;
  Duration _nextTrial = Duration.zero;
  Duration _cooldown = _firstCooldown;
  double? _baseline;
  double? _steadyRate;
  bool _slowing = false;

  // 新任务只切未分配的字节。尾部均分给空闲连接，免去最后一次极小的请求。
  int nextLength(int available, int vacant) {
    final lanes = math.min(_target, available ~/ _minBlock);
    final blocks =
        math.max(math.max(vacant, lanes), (available + _block - 1) ~/ _block);
    return math.max(1, available ~/ blocks);
  }

  void record(Duration now, int received, int unassigned,
      {required int active}) {
    // 降档后，旧连接尚未收尾时的吞吐不能算作新档位的表现。
    if (active > _target) {
      _lastBytes = received;
      _lastTime = now;
      return;
    }
    final elapsed = now - _lastTime;
    final bytes = received - _lastBytes;
    // 慢链路按时间采样。高速链路每路平均传完一块即可判断，以免整包已下完。
    if (bytes <= 0 ||
        elapsed.inMicroseconds <= 0 ||
        (elapsed.inMilliseconds < 750 && bytes < _target * _minBlock) ||
        (elapsed.inSeconds < 2 && bytes < _target * 16384)) {
      return;
    }
    _lastBytes = received;
    _lastTime = now;
    final rate =
        bytes * Duration.microsecondsPerSecond / elapsed.inMicroseconds;
    final baseline = _baseline;
    _baseline = null;
    // 增开连接后的吞吐收益要能覆盖采样波动，否则退回已验证的档位。
    if (baseline != null) {
      if (rate < baseline * 1.12) {
        backOff(now, received);
        return;
      }
      _cooldown = _firstCooldown;
    }
    final previous = _steadyRate;
    // 已经在下限时直接重建基准，不能让之前的高速样本永久挡住下一次试探。
    final slower =
        _target > minimum && previous != null && rate < previous * 0.7;
    if (slower && _slowing) {
      backOff(now, received);
      return;
    }
    _slowing = slower;
    if (!slower) _steadyRate = rate;
    final next = _target * 2;
    if (!slower &&
        next <= maximum &&
        now >= _nextTrial &&
        unassigned >= next * _minBlock) {
      _baseline = rate;
      _steadyRate = null;
      _target = next;
      _block = _minBlock;
    } else {
      // 稳定后每路领约两秒的数据，减少重定向开销，又能及时收回慢连接。
      _block = (rate * 2 / _target).round().clamp(_minBlock, _maxBlock);
    }
  }

  void backOff(Duration now, int received) {
    _target = math.max(minimum, _target ~/ 2);
    _baseline = null;
    _steadyRate = null;
    _slowing = false;
    _block = _minBlock;
    _lastBytes = received;
    _lastTime = now;
    _nextTrial = now + _cooldown;
    _cooldown = Duration(seconds: math.min(30, _cooldown.inSeconds * 2));
  }
}
