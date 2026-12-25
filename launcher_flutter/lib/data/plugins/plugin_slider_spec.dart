import 'dart:math' as math;

/// Matches PluginSliderSpec: step determines decimal precision, not snapping.
class PluginSliderSpec {
  PluginSliderSpec(
      this.minimum, this.maximum, this.step, this.decimals, this.integer);
  final double minimum, maximum, step;
  final int decimals;
  final bool integer;
  static PluginSliderSpec? fromSchema(Map<String, dynamic> schema) {
    final integer = schema['type'] == 'integer';
    if (!integer && schema['type'] != 'number') return null;
    final lo = schema['minimum'], hi = schema['maximum'];
    if (lo is! num || hi is! num || !lo.isFinite || !hi.isFinite || hi <= lo) {
      return null;
    }
    final declared = schema['step'];
    double step;
    if (declared != null) {
      if (declared is! num || !declared.isFinite || declared <= 0) return null;
      step = integer
          ? math.max(1, declared.round()).toDouble()
          : declared.toDouble();
    } else {
      final raw = (hi - lo) / 200;
      final scale =
          math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
      step = 10 * scale;
      for (final m in [1, 2, 5]) {
        if (raw <= m * scale * (1 + 1e-12)) {
          step = m * scale;
          break;
        }
      }
      step = math.max(integer ? 1 : 0.01, step).toDouble();
    }
    var decimals = 4;
    for (var i = 0; i <= 4; i++) {
      final scaled = step * math.pow(10, i);
      if ((scaled - scaled.round()).abs() < 1e-9) {
        decimals = i;
        break;
      }
    }
    return PluginSliderSpec(
        lo.toDouble(), hi.toDouble(), step, integer ? 0 : decimals, integer);
  }

  double clamp(num value) =>
      value.isFinite ? value.clamp(minimum, maximum).toDouble() : minimum;
  num roundValue(num value) {
    final factor = math.pow(10, decimals);
    final result = (clamp(value) * factor).round() / factor;
    return integer ? result.round() : result;
  }
}
