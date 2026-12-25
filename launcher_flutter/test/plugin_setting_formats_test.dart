import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/plugins/plugin_setting_formats.dart';

void main() {
  test('WPF scalar format normalization', () {
    expect(normalizePluginSettingString('time', '9：00'), '09:00');
    expect(normalizePluginSettingString('color', 'a1b2c3'), '#A1B2C3');
    expect(normalizePluginSettingString('ranges', '9:00～12:00；23:00-24:00'),
        '09:00-12:00\n23:00-24:00');
    expect(normalizePluginSettingString('ranges', ''), '');
    for (final time in ['24:00', '12:60', '-1:00', '9:0']) {
      expect(() => normalizePluginSettingString('time', time),
          throwsFormatException);
    }
    expect(() => normalizePluginSettingString('ranges', '24:00-24:00'),
        throwsFormatException);
  });
}
