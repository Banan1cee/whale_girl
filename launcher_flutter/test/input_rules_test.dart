import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/theme/theme_persona_editor_service.dart';
import 'package:material_ui/material_ui.dart' show TextEditingController;
import 'package:whale_launcher/ui/widgets/input_rules.dart';

void main() {
  test('主题人设编辑器也接受 4000 字并拒绝越界', () {
    final editor = ThemePersonaEditorService(
        api: LauncherApi(),
        hasPermission: (_) => true,
        isActive: () => true,
        runWrite: (write) => write());
    for (final key in ['privateMaxChars', 'groupMaxChars']) {
      expect(editor.validatePatch({key: 4000})[key], 4000);
      expect(() => editor.validatePatch({key: 4001}),
          throwsA(isA<LauncherApiException>()));
    }
  });

  test('numeric rules keep inclusive boundaries and reject malformed drafts',
      () {
    for (final bounds in [(40, 4000), (20, 4000), (20, 80), (1, 1440)]) {
      final (min, max) = bounds;
      final check = numberRule('数值', min, max);
      for (final value in [min, max]) {
        expect(check('$value'), isNull);
      }
      for (final value in [min - 1, max + 1, 40.5, 'NaN', '0x40', '']) {
        expect(check('$value'), isNotNull);
      }
    }
    expect(numberRule('每天最多', 0, null)('9007199254740992'), isNotNull);
    final decimal = numberRule('语音概率', 0, 100, integer: false);
    expect(decimal('99.9'), isNull);
    for (final value in ['Infinity', '1e999', 'NaN', '100.01']) {
      expect(decimal(value), isNotNull);
    }
  });

  test(
      'text length and list rules validate inactive fields without leaking drafts',
      () {
    expect(lengthRule('称呼', 2)('🐳鲸'), isNotNull);
    expect(lengthRule('语音', 2, codePoints: true)('🐳鲸'), isNull);
    final editor = TextEditingController(text: '鲸\n小鲸');
    addTearDown(editor.dispose);
    final rules = {editor: listRule('别名', 2, 2, '\n')};
    checkInputs(rules);
    editor.text = '鲸\n小鲸\n鲸鲸';
    expect(() => checkInputs(rules), throwsFormatException);
    editor.text = '小鲸鲸';
    expect(rules[editor]!(editor.text), '别名每项最多 2 个字符');
    expect(editor.text, '小鲸鲸');
  });

  test('time ranges allow midnight only at the end, colors can be reset', () {
    expect(clockError('9：00'), isNull);
    expect(clockError('24:00'), isNotNull);
    final windows = windowsRule('\n');
    expect(windows('23:00～24:00\n22:00到8:00'), isNull);
    expect(windows('24:00-09:00'), isNotNull);
    expect(windows('09:60-10:00'), isNotNull);
    for (final value in ['', '#AAbbCC', '00AAbbCC']) {
      expect(colorError(value), isNull);
    }
    expect(colorError('#FFFFFFFFF'), isNotNull);
  });
}
