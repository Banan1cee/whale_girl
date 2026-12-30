import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/reminders_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

const _scope = 'launcher/settings/reminders';
const _limit = '每天最多提醒几次（0 = 不限）';

Finder _field(String label) => find.descendant(
      of: find.widgetWithText(LauncherField, label),
      matching: find.byType(TextField),
    );

class _RemindersHost {
  final config = <String, Map<String, dynamic>>{
    'reminder': {'enabled': true, 'maxPerDay': 5},
  };
  final writes = <Map<String, dynamic>>[];
  Completer<bool>? nextSave;
  late final LauncherAppController controller;

  Future<Map<String, dynamic>> _write(String path, Object? body) async {
    expect(path, '/api/config');
    final patch =
        (body as Map<String, dynamic>)['patch'] as Map<String, dynamic>;
    writes.add(patch);
    final pending = nextSave;
    nextSave = null;
    if (pending != null && !await pending.future) {
      return {'ok': false, 'error': '模拟写入失败'};
    }
    for (final entry in patch.entries) {
      final parts = entry.key.split('.');
      (config[parts.first] ??= {})[parts.last] = entry.value;
    }
    return {'ok': true};
  }

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final root = Directory.systemTemp.createTempSync('whale-reminders-');
    addTearDown(() => root.deleteSync(recursive: true));
    controller = LauncherAppController(
      platform: LauncherPlatform(root.path, environment: const {}),
      api: LauncherApi(
        localIpcResolver: () async => null,
        localRead: (path) async => switch (path) {
          '/api/config' => {'ok': true, 'config': config},
          '/api/reminders' => {'ok': true, 'items': <Map<String, dynamic>>[]},
          _ => throw StateError(path),
        },
        localWrite: _write,
      ),
    );
    addTearDown(controller.dispose);
    await show(tester);
  }

  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(LauncherTheme(
      colors: LauncherColors.dark(),
      config: const LauncherUiConfig(),
      child: MaterialApp(
          home: Scaffold(body: RemindersPage(controller: controller))),
    ));
    await tester.pumpAndSettle();
  }
}

void main() {
  testWidgets('只改每日上限不会重新打开其他地方已关闭的提醒，手动保存和自动保存不重复写入', (tester) async {
    final host = _RemindersHost();
    await host.open(tester);
    host.config['reminder']!['enabled'] = false;
    await tester.enterText(_field(_limit), '8');
    await tester.tap(find.text('保存规则'));
    await tester.pumpAndSettle();
    expect(await AutoSaveForm.flushAll(), isTrue);
    expect(host.config['reminder']!['enabled'], false);
    expect(host.writes, [
      {'reminder.maxPerDay': 8}
    ]);

    await tester.enterText(_field(_limit), '9');
    await tester.enterText(_field(_limit), '8');
    await tester.tap(find.text('保存规则'));
    await tester.pumpAndSettle();
    expect(host.writes, hasLength(1));
    await tester.enterText(_field(_limit), '08');
    await tester.enterText(_field('主动搭话时段（逗号分隔）'), '09:00-12:00，14:00-23:00');
    expect(await AutoSaveForm.flushAll(), isTrue);
    await tester.pumpAndSettle();
    expect(host.writes, hasLength(1));
    expect(host.controller.themeSettingsDrafts.isDirty(_scope), isFalse);
  });

  testWidgets('保存中继续输入，旧请求完成后仍保留新草稿，下一次只交新改动', (tester) async {
    final host = _RemindersHost();
    await host.open(tester);
    final first = host.nextSave = Completer<bool>();
    await tester.enterText(_field(_limit), '8');
    await tester.tap(find.text('保存规则'));
    await tester.pump();
    expect(host.writes, hasLength(1));
    await tester.enterText(_field(_limit), '9');
    first.complete(true);
    await tester.pump(const Duration(seconds: 1));
    expect(host.writes, hasLength(1));
    expect(host.controller.themeSettingsDrafts.isDirty(_scope), isTrue);
    expect(tester.widget<TextField>(_field(_limit)).controller!.text, '9');
    expect(await AutoSaveForm.flushAll(), isTrue);
    await tester.pumpAndSettle();
    expect(host.writes, [
      {'reminder.maxPerDay': 8},
      {'reminder.maxPerDay': 9},
    ]);
    expect(host.controller.themeSettingsDrafts.isDirty(_scope), isFalse);
  });

  testWidgets('保存失败保留草稿和重试入口，重试仍只写改动字段', (tester) async {
    final host = _RemindersHost();
    await host.open(tester);
    host.nextSave = Completer<bool>()..complete(false);
    await tester.enterText(_field(_limit), '8');
    expect(await AutoSaveForm.flushAll(), isFalse);
    await tester.pump();
    expect(find.textContaining('模拟写入失败'), findsOneWidget);
    expect(host.controller.themeSettingsDrafts.isDirty(_scope), isTrue);
    await tester.tap(find.text('重试保存'));
    await tester.pumpAndSettle();
    expect(host.writes, [
      {'reminder.maxPerDay': 8},
      {'reminder.maxPerDay': 8},
    ]);
    expect(find.text('重试保存'), findsNothing);
    expect(host.controller.themeSettingsDrafts.isDirty(_scope), isFalse);
  });

  testWidgets('带未保存草稿刷新时，未编辑开关采用最新配置', (tester) async {
    final host = _RemindersHost();
    await host.open(tester);
    await tester.enterText(_field(_limit), '8');
    host.config['reminder']!['enabled'] = false;
    await tester.tap(find.text('刷新'));
    await tester.pump();
    await tester.pump();
    expect(
        tester
            .widget<LauncherCheckbox>(
                find.widgetWithText(LauncherCheckbox, '开启提醒'))
            .value,
        isFalse);
    expect(tester.widget<TextField>(_field(_limit)).controller!.text, '8');
    expect(await AutoSaveForm.flushAll(), isTrue);
    await tester.pumpAndSettle();
    expect(host.writes, [
      {'reminder.maxPerDay': 8}
    ]);
  });

  testWidgets('离开页面时写入失败，回来后可手动重试草稿且不会恢复旧开关', (tester) async {
    final host = _RemindersHost();
    await host.open(tester);
    host.nextSave = Completer<bool>()..complete(false);
    await tester.enterText(_field(_limit), '8');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(host.controller.themeSettingsDrafts.isDirty(_scope), isTrue);
    host.config['reminder']!['enabled'] = false;
    await host.show(tester);
    expect(tester.widget<TextField>(_field(_limit)).controller!.text, '8');
    await tester.tap(find.text('保存规则'));
    await tester.pumpAndSettle();
    expect(host.writes, [
      {'reminder.maxPerDay': 8},
      {'reminder.maxPerDay': 8},
    ]);
    expect(host.config['reminder']!['enabled'], false);
    expect(host.controller.themeSettingsDrafts.isDirty(_scope), isFalse);
  });

  testWidgets('保存回包晚于页面重建时，下一次编辑不会重发已保存字段或旧开关', (tester) async {
    final host = _RemindersHost();
    await host.open(tester);
    final first = host.nextSave = Completer<bool>();
    await tester.enterText(_field(_limit), '8');
    await tester.tap(find.text('保存规则'));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    host.config['reminder']!['enabled'] = false;
    await host.show(tester);
    first.complete(true);
    await tester.pump();
    expect(host.controller.themeSettingsDrafts.isDirty(_scope), isFalse);
    await tester.enterText(_field('刚聊过先跳过（分钟）').first, '45');
    expect(await AutoSaveForm.flushAll(), isTrue);
    await tester.pumpAndSettle();
    expect(host.writes, [
      {'reminder.maxPerDay': 8},
      {'reminder.quietAfterMinutes': 45},
    ]);
  });

  testWidgets('开关、时间和列表沿用原类型和分隔规则，数字校验失败后可修正', (tester) async {
    final host = _RemindersHost();
    await host.open(tester);
    await tester.tap(find.text('开启提醒'));
    await tester.pumpAndSettle();
    expect(host.writes, [
      {'reminder.enabled': false}
    ]);
    await tester.enterText(_field('生成时间'), ' 22:15 ');
    await tester.enterText(_field('主动搭话时段（逗号分隔）'), '07:00-08:00， 12:00-13:00');
    await tester.enterText(
        _field('选择群聊 ID（每行一个，最多 20 个）'), 'group-a\ngroup-b，group-c');
    await tester.enterText(_field(_limit), '-1');
    expect(await AutoSaveForm.flushAll(), isFalse);
    await tester.pump();
    expect(host.writes, hasLength(1));
    await tester.enterText(_field(_limit), '7');
    expect(await AutoSaveForm.flushAll(), isTrue);
    await tester.pumpAndSettle();
    expect(host.writes.last, {
      'diary.time': '22:15',
      'care.windows': ['07:00-08:00', '12:00-13:00'],
      'groupIdle.groups': ['group-a', 'group-b', 'group-c'],
      'reminder.maxPerDay': 7,
    });
  });
}
