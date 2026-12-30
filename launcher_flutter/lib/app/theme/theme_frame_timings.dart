import 'dart:async';
import 'package:flutter/scheduler.dart';

/// Only aggregate timings ever cross the theme bridge. Register on demand.
class ThemeFrameTimings {
  static bool _running = false;
  static Future<Map<String, Object>?> sample(int milliseconds) async {
    if (_running) return null;
    _running = true;
    final watch = Stopwatch()..start();
    final builds = <int>[], raster = <int>[], spans = <int>[];
    void receive(List<FrameTiming> timings) {
      for (final t in timings) {
        if (spans.length >= 1024) break;
        builds.add(t.buildDuration.inMicroseconds);
        raster.add(t.rasterDuration.inMicroseconds);
        spans.add(t.totalSpan.inMicroseconds);
      }
    }

    final scheduler = SchedulerBinding.instance;
    scheduler.addTimingsCallback(receive);
    try {
      await Future<void>.delayed(Duration(milliseconds: milliseconds));
    } finally {
      scheduler.removeTimingsCallback(receive);
      watch.stop();
      _running = false;
    }
    double p95(List<int> values) {
      if (values.isEmpty) return 0;
      values.sort();
      return values[(values.length * .95).ceil() - 1] / 1000;
    }

    return {
      'windowMs': watch.elapsedMilliseconds,
      'frames': spans.length,
      'buildP95Ms': p95(builds),
      'rasterP95Ms': p95(raster),
      'totalP95Ms': p95(spans)
    };
  }
}
