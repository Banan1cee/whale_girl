import 'dart:async';

/// WebView 可能不返回成功或失败回调，宿主不能无限等待。
class ThemeLoadDeadline {
  ThemeLoadDeadline({
    required this.onTimeout,
    this.duration = const Duration(seconds: 5),
  });

  final void Function() onTimeout;
  final Duration duration;
  Timer? _timer;

  void start() {
    cancel();
    _timer = Timer(duration, () {
      _timer = null;
      onTimeout();
    });
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
  }
}
