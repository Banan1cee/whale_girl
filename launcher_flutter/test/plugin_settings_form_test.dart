import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/plugin_settings_form.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

void main() {
  testWidgets('plugin field limits keep the draft and clear after correction',
      (tester) async {
    Map<String, dynamic>? draft;
    await tester.pumpWidget(LauncherTheme(
        colors: LauncherColors.dark(),
        config: const LauncherUiConfig(),
        child: MaterialApp(
            home: Scaffold(
                body: PluginSettingsForm(
          schema: const {
            'type': 'object',
            'properties': {
              '次数': {'type': 'integer', 'minimum': 1, 'maximum': 5},
              '称呼': {'type': 'string', 'maxLength': 2},
            },
          },
          value: const {},
          onChanged: (v) => draft = v,
        )))));
    final field = find.byType(TextField);
    await tester.enterText(field.first, '6');
    await tester.pump();
    expect(find.textContaining('超过最大值 5'), findsOneWidget);
    expect(draft!['次数'], 6);
    await tester.enterText(field.first, 'NaN');
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(draft!['次数'], 'NaN');
    await tester.enterText(field.first, '5');
    await tester.enterText(field.last, '小鲸鲸');
    await tester.pump();
    expect(find.textContaining('超过最大值'), findsNothing);
    expect(find.textContaining('最多 2 个字符'), findsOneWidget);
    await tester.enterText(field.last, '鲸鲸');
    await tester.pump();
    expect(find.textContaining('最多 2 个字符'), findsNothing);
    expect(draft, {'次数': 5, '称呼': '鲸鲸'});
  });

  testWidgets('color picker cancel preserves draft and confirm commits RGB',
      (tester) async {
    Map<String, dynamic>? saved;
    await tester.pumpWidget(LauncherTheme(
        colors: LauncherColors.dark(),
        config: const LauncherUiConfig(),
        child: MaterialApp(
            home: Scaffold(
                body: PluginSettingsForm(
          schema: const {
            'type': 'object',
            'required': ['tint'],
            'properties': {
              'tint': {'type': 'string', 'format': 'color'}
            }
          },
          value: const {'tint': '#123456'},
          onChanged: (v) => saved = v,
        )))));
    await tester.tap(find.text('选择…'));
    await tester.pumpAndSettle();
    expect(find.text('#123456'), findsWidgets);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(saved, isNull);
    await tester.tap(find.text('选择…'));
    await tester.pumpAndSettle();
    await tester.drag(
        find.byKey(const ValueKey('color-channel-0')), const Offset(50, 0));
    await tester.pumpAndSettle();
    expect(saved, isNull);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(saved!['tint'], matches(RegExp(r'^#[0-9A-F]{6}$')));
    expect(saved!['tint'], isNot('#123456'));
    expect(saved!['tint'].substring(3), '3456');
    expect(tester.takeException(), isNull);
  });
  testWidgets('restricted boolean enum offers only declared values',
      (tester) async {
    Map<String, dynamic>? saved;
    await tester.pumpWidget(LauncherTheme(
        colors: LauncherColors.dark(),
        config: const LauncherUiConfig(),
        child: MaterialApp(
            home: Scaffold(
                body: PluginSettingsForm(
          schema: const {
            'type': 'object',
            'properties': {
              'consent': {
                'type': 'boolean',
                'enum': [true]
              }
            }
          },
          value: const {},
          onChanged: (v) => saved = v,
        )))));
    expect(find.byType(LauncherCheckbox), findsNothing);
    expect(find.byType(LauncherCombo), findsOneWidget);
    await tester.tap(find.byType(LauncherCombo));
    await tester.pumpAndSettle();
    expect(find.text('false'), findsNothing);
    await tester.tap(find.text('true').last);
    await tester.pumpAndSettle();
    expect(saved, {'consent': true});
    expect(tester.takeException(), isNull);
  });
  testWidgets('object array rows preserve independent edits', (tester) async {
    Map<String, dynamic>? saved;
    await tester.pumpWidget(LauncherTheme(
        colors: LauncherColors.dark(),
        config: const LauncherUiConfig(),
        child: MaterialApp(
            home: Scaffold(
                body: SingleChildScrollView(
          child: PluginSettingsForm(schema: const {
            'type': 'object',
            'properties': {
              'rows': {
                'type': 'array',
                'maxItems': 2,
                'items': {
                  'type': 'object',
                  'properties': {
                    'name': {'type': 'string'}
                  }
                }
              }
            }
          }, value: const {}, onChanged: (v) => saved = v),
        )))));
    await tester.tap(find.text('添加一行'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'first');
    await tester.pump();
    await tester.ensureVisible(find.text('添加一行'));
    await tester.tap(find.text('添加一行'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(TextField).last);
    await tester.enterText(find.byType(TextField).last, 'second');
    await tester.pump();
    expect(saved!['rows'], [
      {'name': 'first'},
      {'name': 'second'}
    ]);
    await tester.ensureVisible(find.text('上移'));
    await tester.tap(find.text('上移'));
    await tester.pumpAndSettle();
    expect(saved!['rows'], [
      {'name': 'second'},
      {'name': 'first'}
    ]);
    expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        'second');
    expect(tester.takeException(), isNull);
  });
  testWidgets('array edits preserve order and enforce maximum', (tester) async {
    Map<String, dynamic>? saved;
    await tester.pumpWidget(LauncherTheme(
        colors: LauncherColors.dark(),
        config: const LauncherUiConfig(),
        child: MaterialApp(
            home: Scaffold(
                body: SingleChildScrollView(
          child: PluginSettingsForm(schema: const {
            'type': 'object',
            'properties': {
              'names': {
                'type': 'array',
                'maxItems': 2,
                'items': {'type': 'string'}
              }
            }
          }, value: const {
            'names': ['a', 'b']
          }, onChanged: (v) => saved = v),
        )))));
    expect(saved, isNull);
    await tester.tap(find.text('下移'));
    await tester.pumpAndSettle();
    expect(saved!['names'], ['b', 'a']);
    await tester.enterText(find.byType(TextField).first, 'changed');
    await tester.pump();
    expect(saved!['names'], ['changed', 'a']);
    await tester.ensureVisible(find.text('添加一项'));
    await tester.tap(find.text('添加一项'));
    await tester.pump();
    expect(saved!['names'], hasLength(2));
    await tester.ensureVisible(find.text('删除').last);
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();
    expect(saved!['names'], ['changed']);
    await tester.ensureVisible(find.text('添加一项'));
    await tester.tap(find.text('添加一项'));
    await tester.pumpAndSettle();
    expect(saved!['names'], ['changed', '']);
    await tester.ensureVisible(find.text('删除').last);
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('删除'));
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(saved!.containsKey('names'), false,
        reason: 'removing final optional item restores unset rather than []');
    expect(tester.takeException(), isNull);
  });
  for (final width in [390.0, 880.0]) {
    testWidgets('plugin fields preserve optional values at $width',
        (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      Map<String, dynamic>? saved;
      await tester.pumpWidget(LauncherTheme(
          colors: LauncherColors.dark(),
          config: const LauncherUiConfig(),
          child: MaterialApp(
              home: Scaffold(
                  body: SingleChildScrollView(
            child: PluginSettingsForm(schema: const {
              'type': 'object',
              'properties': {
                'name': {'type': 'string', 'title': '名称'},
                'untouched': {'type': 'string', 'title': '可选'},
                'clock': {'type': 'string', 'format': 'time'},
                'nested': {
                  'type': 'object',
                  'title': '分组',
                  'properties': {
                    'count': {
                      'type': 'integer',
                      'title': '数量',
                      'minimum': 0,
                      'maximum': 100
                    }
                  }
                }
              }
            }, value: const {}, onChanged: (v) => saved = v),
          )))));
      expect(saved, isNull, reason: 'building must not write defaults');
      await tester.enterText(find.byType(TextField).first, 'test');
      await tester.pump();
      expect(saved, {'name': 'test'});
      await tester.ensureVisible(find.byType(TextField).last);
      await tester.enterText(find.byType(TextField).last, '7');
      await tester.pump();
      expect(saved, {
        'name': 'test',
        'nested': {'count': 7}
      });
      final nestedInput =
          tester.widget<TextField>(find.byType(TextField).last).controller;
      await tester.enterText(find.byType(TextField).last, '78');
      await tester.pump();
      expect(tester.widget<TextField>(find.byType(TextField).last).controller,
          same(nestedInput),
          reason: 'nested input must survive attachment');
      expect(saved!['nested'], {'count': 78});
      await tester.ensureVisible(find.byType(Slider));
      await tester.tap(find.byType(Slider));
      await tester.pumpAndSettle();
      final count = (saved!['nested'] as Map<String, dynamic>)['count'];
      expect(count, inInclusiveRange(40, 60));
      expect(
          tester
              .widget<TextField>(find.byType(TextField).last)
              .controller!
              .text,
          '$count',
          reason: 'slider updates the precision input');
      final beforeDrag = count as num;
      await tester.drag(find.byType(Slider), const Offset(40, 0));
      await tester.pumpAndSettle();
      final afterDrag =
          (saved!['nested'] as Map<String, dynamic>)['count'] as num;
      expect(afterDrag, greaterThan(beforeDrag));
      expect(afterDrag, lessThanOrEqualTo(100));
      expect(
          tester
              .widget<TextField>(find.byType(TextField).last)
              .controller!
              .text,
          '$afterDrag');
      await tester.enterText(find.byType(TextField).at(2), '9：00');
      await tester.pump();
      expect(saved!['clock'], '09:00');
      await tester.enterText(find.byType(TextField).at(2), '25:00');
      await tester.pump();
      expect(saved!['clock'], '25:00', reason: 'invalid draft stays editable');
      final clearName = find.byKey(const ValueKey('unset:/name'));
      await tester.ensureVisible(clearName);
      await tester.tap(clearName);
      await tester.pumpAndSettle();
      expect(saved!.containsKey('name'), false,
          reason:
              'clear removes optional field rather than storing empty text');
      expect(
          tester
              .widget<TextField>(find.byType(TextField).first)
              .controller!
              .text,
          '');
      final clearGroup = find.byKey(const ValueKey('unset:/nested'));
      await tester.ensureVisible(clearGroup);
      await tester.tap(clearGroup);
      await tester.pumpAndSettle();
      expect(saved!.containsKey('nested'), false);
      expect(
          tester
              .widget<TextField>(find.byType(TextField).last)
              .controller!
              .text,
          '');
      await tester.enterText(find.byType(TextField).last, '3');
      await tester.pump();
      expect(saved!['nested'], {'count': 3});
      expect(saved!.containsKey('untouched'), false);
      expect(tester.takeException(), isNull);
    });
  }
}
