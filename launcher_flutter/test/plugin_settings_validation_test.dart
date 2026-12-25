import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/plugins/plugin_settings_validation.dart';

void main() {
  final schema = <String, dynamic>{
    'type': 'object',
    'additionalProperties': false,
    'required': ['enabled'],
    'properties': {
      'enabled': {'type': 'boolean'},
      'count': {'type': 'integer', 'minimum': 1, 'maximum': 10},
      'mode': {
        'type': 'string',
        'enum': ['a', 'b']
      },
      'names': {
        'type': 'array',
        'maxItems': 2,
        'items': {'type': 'string', 'maxLength': 3}
      }
    }
  };
  test('color format matches WPF six digit RGB acceptance', () {
    final color = <String, dynamic>{'type': 'string', 'format': 'color'};
    for (final value in ['#a1b2c3', 'A1B2C3', ' #123456 ']) {
      validatePluginSettings(color, value);
    }
    for (final value in ['', '#abc', '#80123456', 'red', '#GG0000']) {
      expect(() => validatePluginSettings(color, value), throwsFormatException);
    }
  });
  test('time and range drafts cannot bypass save validation', () {
    final time = <String, dynamic>{'type': 'string', 'format': 'time'};
    final ranges = <String, dynamic>{'type': 'string', 'format': 'ranges'};
    validatePluginSettings(time, '09:00');
    validatePluginSettings(ranges, '23:00-24:00');
    validatePluginSettings(ranges, '');
    for (final value in ['25:00', '12:60', '24:00', '9:0']) {
      expect(() => validatePluginSettings(time, value), throwsFormatException);
    }
    for (final value in ['24:00-24:00', '09:00', '09:00-25:00']) {
      expect(
          () => validatePluginSettings(ranges, value), throwsFormatException);
    }
  });
  test('valid snapshot is not defaulted or mutated', () {
    final value = <String, dynamic>{'enabled': true};
    validatePluginSettings(schema, value);
    expect(value, {'enabled': true});
  });
  test('schema rejects invalid nested values and unknown fields', () {
    for (final patch in <Map<String, dynamic>>[
      {},
      {'enabled': 'true'},
      {'enabled': true, 'count': 1.5},
      {'enabled': true, 'count': 11},
      {'enabled': true, 'mode': 'c'},
      {'enabled': true, 'extra': 1},
      {
        'enabled': true,
        'names': ['long']
      },
      {
        'enabled': true,
        'names': ['a', 'b', 'c']
      },
    ]) {
      expect(() => validatePluginSettings(schema, patch), throwsFormatException,
          reason: '$patch');
    }
  });
}
