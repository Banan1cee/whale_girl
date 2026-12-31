import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/theme/theme_settings_fields.dart';
import 'package:whale_launcher/app/theme/theme_page_fields.dart';
import 'package:whale_launcher/data/theme/theme_features.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('developer catalog contains the exact live command and field schema',
      () async {
    final fields = await ThemeSettingsFields.load();
    final live = {
      'sdk': LauncherThemePackage.currentSdk,
      'dialogStyle': themeDialogContract,
      'permissions': LauncherThemePackage.permissionNames.toList(),
      'features': [for (final f in ThemeFeature.catalog) f.describe()],
      'models': {
        for (final f in ThemeFeature.catalog)
          f.id: {
            'permission': f.readPermission,
            'requests': f.actions.where(f.canRequest).toList()
          }
      },
      'pageFields': {
        for (final entry in ThemePageField.groups.entries)
          entry.key: {
            'write': ThemePageField.writePermission(entry.key),
            'fields': [for (final field in entry.value) field.field(const {})]
          }
      },
      'fields': fields.describe(),
    };
    final file = File('examples/theme-dev/catalog.json');
    if (Platform.environment['WHALE_EXPORT_THEME_CATALOG'] == '1') {
      file.writeAsStringSync(
          '${const JsonEncoder.withIndent('  ').convert(live)}\n');
    }
    expect(jsonDecode(file.readAsStringSync()), live,
        reason:
            'Regenerate with WHALE_EXPORT_THEME_CATALOG=1 flutter test test/theme_catalog_test.dart');
    final declared = File('docs/whale.d.ts').readAsStringSync();
    for (final entry in ThemeFeature.catalog) {
      final commands = entry.actions.map((v) => "'$v'").join(' | ');
      expect(declared, contains("'${entry.id}': $commands;"), reason: entry.id);
    }
    for (final name in ['WhaleSettingPath', 'WhaleEditablePath']) {
      final union = declared.split('type $name =').last.split(';').first;
      final keys = RegExp("'([^']+)'").allMatches(union).map((m) => m.group(1));
      expect(
          keys,
          unorderedEquals([
            for (final field in fields.describe())
              if (name == 'WhaleSettingPath' || field['direct'] == true)
                field['path']
          ]),
          reason: name);
    }
  });
}
