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
        if (spans.length >= 2048) break;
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
    double percentile(List<int> values, [double fraction = .95]) {
      if (values.isEmpty) return 0;
      values.sort();
      return values[(values.length * fraction).ceil() - 1] / 1000;
    }

    return {
      'windowMs': watch.elapsedMilliseconds,
      'frames': spans.length,
      'buildP95Ms': percentile(builds),
      'rasterP95Ms': percentile(raster),
      'totalP95Ms': percentile(spans),
      'totalP99Ms': percentile(spans, .99),
      'totalMaxMs': spans.isEmpty ? 0.0 : spans.last / 1000,
      'totalMeanMs': spans.isEmpty
          ? 0.0
          : spans.reduce((a, b) => a + b) / spans.length / 1000,
      'overBudget': spans.where((v) => v > 33333).length,
    };
  }
}
