import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/plugins/plugin_slider_spec.dart';

void main() {
  test('slider precision follows WPF and does not snap to step', () {
    final probability = PluginSliderSpec.fromSchema(
        {'type': 'number', 'minimum': 0, 'maximum': 1})!;
    expect(probability.step, 0.01);
    expect(probability.roundValue(0.123), 0.12);
    final seconds = PluginSliderSpec.fromSchema(
        {'type': 'integer', 'minimum': 0, 'maximum': 86400})!;
    expect(seconds.step, 500);
    expect(seconds.roundValue(123), 123);
    expect(seconds.clamp(double.nan), 0);
    expect(seconds.roundValue(90000), 86400);
    expect(
        PluginSliderSpec.fromSchema(
            {'type': 'number', 'minimum': 1, 'maximum': 1}),
        isNull);
  });
}
