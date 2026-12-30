import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';
import 'package:whale_launcher/ui/widgets/plugin_settings_form.dart';

Widget form(Future<void> Function() save, List<Widget> fields,
        {InputRules rules = const {}}) =>
    LauncherTheme(
      colors: LauncherColors.dark(),
      config: const LauncherUiConfig(),
      child: MaterialApp(
        home: Scaffold(
          body: AutoSaveForm(
              rules: rules, save: save, child: Column(children: fields)),
        ),
      ),
    );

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

  testWidgets('回复字数超限时保留输入并拦截保存，改回 4000 后只保存新值', (tester) async {
    final editor = TextEditingController(text: '100');
    addTearDown(editor.dispose);
    final saved = <String>[];
    await tester.pumpWidget(form(
        () async => saved.add(editor.text), [LauncherField(controller: editor)],
        rules: {editor: numberRule('私聊字数上限', 40, 4000)}));
    final state = tester.state<AutoSaveFormState>(find.byType(AutoSaveForm));
    await tester.enterText(find.byType(TextField), '4001');
    await tester.pump();
    expect(find.textContaining('私聊字数上限应为 40～4000'), findsOneWidget);
    expect(await state.submit(), isFalse);
    await tester.pump();
    expect(editor.text, '4001');
    expect(saved, isEmpty);
    await tester.enterText(find.byType(TextField), '4000');
    await tester.pump();
    expect(await state.submit(), isTrue);
    await tester.pump();
    expect(saved, ['4000']);
    expect(find.textContaining('私聊字数上限应为'), findsNothing);
  });
  testWidgets('弹窗输入超限时保留全文并禁用确认', (tester) async {
    await tester.pumpWidget(form(() async {}, [
      Builder(
          builder: (context) => TextButton(
              onPressed: () => showAppPrompt(context, title: '输入', label: '名称'),
              child: const Text('打开')))
    ]));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '鲸' * 81);
    await tester.pumpAndSettle();
    expect(find.text('最多 80 个字符'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '鲸' * 81);
    expect(
        tester
            .widget<LauncherButton>(find.widgetWithText(LauncherButton, '确定'))
            .onPressed,
        isNull);
  });

  final inputs = <String, Widget Function(TextEditingController)>{
    'text': (editor) => LauncherField(controller: editor),
    'secret': (editor) => LauncherField(controller: editor, obscure: true),
    'multiline': (editor) => LauncherField(controller: editor, maxLines: 3),
    'number': (editor) =>
        LauncherField(controller: editor, keyboardType: TextInputType.number),
    'native text': (editor) => Builder(
          builder: (context) => TextField(
            controller: editor,
            onChanged: (_) => AutoSaveForm.of(context)!.changed(),
          ),
        ),
  };
  for (final input in inputs.entries) {
    testWidgets('${input.key}: pauses and composition preserve the active edit',
        (tester) async {
      final editor = TextEditingController();
      addTearDown(editor.dispose);
      final saved = <String>[];
      await tester.pumpWidget(
          form(() async => saved.add(editor.text), [input.value(editor)]));
      await tester.enterText(find.byType(TextField), '12');
      await tester.pump(const Duration(milliseconds: 500));
      expect(saved, isEmpty);
      const composing = TextEditingValue(
        text: '123',
        selection: TextSelection.collapsed(offset: 3),
        composing: TextRange(start: 0, end: 3),
      );
      tester.testTextInput.updateEditingValue(composing);
      await tester.pump(const Duration(seconds: 1));
      expect(saved, isEmpty);
      expect(editor.value, composing);
      expect(
          tester
              .widget<EditableText>(find.byType(EditableText))
              .focusNode
              .hasFocus,
          isTrue);
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pumpAndSettle();
      expect(saved, ['123']);
    });
  }

  for (final useTab in [true, false]) {
    testWidgets('${useTab ? "Tab" : "click"} between fields preserves the form',
        (tester) async {
      final first = TextEditingController();
      final second = TextEditingController();
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      final saved = <List<String>>[];
      await tester.pumpWidget(form(
        () async => saved.add([first.text, second.text]),
        [LauncherField(controller: first), LauncherField(controller: second)],
      ));
      await tester.enterText(find.byType(TextField).first, 'first');
      if (useTab) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      } else {
        await tester.tap(find.byType(TextField).last);
      }
      await tester.pump();
      expect(
          tester
              .widgetList<EditableText>(find.byType(EditableText))
              .last
              .focusNode
              .hasFocus,
          isTrue);
      tester.testTextInput.enterText('second');
      await tester.pump(const Duration(milliseconds: 500));
      expect(saved, isEmpty);
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pumpAndSettle();
      expect(saved, [
        ['first', 'second']
      ]);
    });
  }

  testWidgets('late saves leave new edits for blur or explicit submission',
      (tester) async {
    final editor = TextEditingController();
    addTearDown(editor.dispose);
    final response = Completer<void>();
    final saved = <String>[];
    await tester.pumpWidget(form(() async {
      saved.add(editor.text);
      if (saved.length == 1) await response.future;
    }, [LauncherField(controller: editor)]));
    await tester.enterText(find.byType(TextField), 'first');
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(saved, ['first']);
    await tester.enterText(find.byType(TextField), 'still editing');
    response.complete();
    await tester.pump(const Duration(seconds: 1));
    expect(saved, ['first']);
    expect(editor.text, 'still editing');
    expect(await AutoSaveForm.flushAll(), isTrue);
    expect(saved, ['first', 'still editing']);
    await tester.pumpAndSettle();
  });

  testWidgets(
      'explicit submission waits for an in-flight save and reports failure',
      (tester) async {
    final editor = TextEditingController();
    addTearDown(editor.dispose);
    final response = Completer<void>();
    var saves = 0;
    await tester.pumpWidget(form(() async {
      saves++;
      if (saves == 1) await response.future;
      if (saves == 2) throw StateError('save failed');
    }, [LauncherField(controller: editor)]));
    await tester.enterText(find.byType(TextField), 'first');
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pumpAndSettle();
    expect(saves, 1);
    await tester.enterText(find.byType(TextField), 'second');
    final submitted = AutoSaveForm.flushAll();
    response.complete();
    expect(await submitted, isFalse);
    expect(saves, 2);
    expect(editor.text, 'second');
    await tester.pumpAndSettle();
    expect(find.textContaining('save failed'), findsOneWidget);
    await tester.tap(find.text('重试保存'));
    await tester.pumpAndSettle();
    expect(saves, 3);
    expect(await AutoSaveForm.flushAll(), isTrue);
    expect(find.textContaining('save failed'), findsNothing);
  });

  testWidgets('切页超时后旧任务不能提交后续输入', (tester) async {
    final editor = TextEditingController();
    addTearDown(editor.dispose);
    final response = Completer<void>();
    final saves = <String>[];
    await tester.pumpWidget(form(() async {
      saves.add(editor.text);
      await response.future;
    }, [LauncherField(controller: editor)]));
    final field = find.byType(TextField);
    await tester.enterText(field, 'first');
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pumpAndSettle();
    await tester.enterText(field, 'second');
    final leaving =
        AutoSaveForm.flushAll(timeout: const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 60));
    expect(await leaving, isFalse);
    await tester.enterText(field, 'third');
    response.complete();
    await tester.pump(const Duration(seconds: 1));
    expect(saves, ['first']);
    expect(await AutoSaveForm.flushAll(), isTrue);
    expect(saves, ['first', 'third']);
  });

  testWidgets('checkbox edits still save without an active text editor',
      (tester) async {
    var saves = 0;
    await tester.pumpWidget(form(() async => saves++, [
      LauncherCheckbox(value: false, label: 'switch', onChanged: (_) {}),
    ]));
    await tester.tap(find.text('switch'));
    await tester.pumpAndSettle();
    expect(saves, 1);
  });
}
