import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/data/theme/theme_features.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';
import 'package:whale_launcher/ui/widgets/theme_feature_layer.dart';

void main() {
  testWidgets(
      'local target selection exposes no rows and rechecks target identity',
      (tester) async {
    final key = GlobalKey<ThemeFeatureLayerState>();
    final feature = ThemeFeature.byId['plugins.plugins']!;
    final executed = <String>[];
    var epoch = 1;
    var active = true;
    var available = true;
    var conflict = false;
    await tester.pumpWidget(LauncherTheme(
      colors: LauncherColors.light(),
      config: const LauncherUiConfig(),
      child: MaterialApp(
          home: Scaffold(
              body: ThemeFeatureLayer(
        key: key,
        onSearch: () {},
        panel: (_) => Builder(builder: (context) {
          ThemeFeatureScope.of(context)!.bind({
            if (ThemeFeatureScope.of(context)!.document)
              'toggleItem': ThemeFeatureAction.choose('切换已装插件', () sync* {
                for (final name in ['alpha', 'beta', if (conflict) 'beta']) {
                  yield ThemeActionChoice(
                      (name, epoch), name, () => executed.add(name),
                      publicId: name);
                }
              }),
            'settings': ThemeFeatureAction.choose('编辑插件设置', () sync* {
              if (!available) return;
              for (final name in [
                'test alpha',
                'test beta',
                if (conflict) 'test beta'
              ]) {
                yield ThemeActionChoice(
                    (name, epoch), name, () => executed.add(name));
              }
            }),
          });
          return const Text('编辑区');
        }),
      ))),
    ));
    final layer = key.currentState!;
    final opened = layer.present(
        ThemeFeatureViewport.parse({
          'id': feature.id,
          'visible': true,
          'dark': false,
          'still': true,
          'width': 1,
          'height': 1,
          'x': 0,
          'y': 0,
        }),
        () => active);
    await tester.pumpAndSettle();
    expect(await opened, isNull);
    final actions = layer.actions(feature)!;
    expect(actions.single,
        {'action': 'settings', 'label': '编辑插件设置', 'enabled': true});
    expect(jsonEncode(actions), isNot(contains('beta')));
    Future<String?> choose() => layer.invoke(feature, 'settings', () => active);
    Future<void> select() async {
      await tester.pumpAndSettle();
      expect(find.text('主题请求编辑插件设置'), findsOneWidget);
      expect(
          tester
              .widget<FilledButton>(find.widgetWithText(FilledButton, '继续'))
              .onPressed,
          isNull);
      expect(await choose(), 'FEATURE_BUSY');
      await tester.enterText(find.byType(TextField), 'BETA');
      await tester.pumpAndSettle();
      expect(find.text('test alpha'), findsNothing);
      await tester.tap(find.text('test beta'));
      await tester.pumpAndSettle();
    }

    Future<void> complete(String button) async {
      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
    }

    final first = choose();
    await select();
    await complete('继续');
    expect(await first, isNull);
    expect(executed, ['test beta']);
    final cancelled = choose();
    await select();
    await complete('取消');
    expect(await cancelled, 'USER_CANCELLED');
    final replaced = choose();
    await select();
    epoch++;
    await complete('继续');
    expect(await replaced, 'FEATURE_UNAVAILABLE');
    final duplicate = choose();
    await select();
    conflict = true;
    await complete('继续');
    expect(await duplicate, 'FEATURE_UNAVAILABLE');
    conflict = false;
    final inactive = choose();
    await select();
    active = false;
    await complete('继续');
    expect(await inactive, 'THEME_INACTIVE');
    active = true;
    available = false;
    expect(layer.actions(feature)!.single['enabled'], false);
    expect(await choose(), 'FEATURE_UNAVAILABLE');
    expect(executed, ['test beta']);
    final dismissed = layer.present(null, () => active);
    await tester.pumpAndSettle();
    expect(await dismissed, isNull);
    final doc =
        layer.present(ThemeFeatureViewport.forDocument(feature), () => active);
    await tester.pumpAndSettle();
    expect(await doc, isNull);
    Future<String?> requested(String id) =>
        layer.invoke(feature, 'toggleItem', () => active,
            document: true, target: id);
    expect(await requested('unknown'), 'FEATURE_UNAVAILABLE');
    expect(find.byType(AlertDialog), findsNothing);
    final stale = requested('beta');
    await tester.pumpAndSettle();
    expect(find.text('beta'), findsOneWidget);
    expect(find.text('alpha'), findsNothing);
    epoch++;
    await complete('继续');
    expect(await stale, 'FEATURE_UNAVAILABLE');
    conflict = true;
    expect(await requested('beta'), 'FEATURE_UNAVAILABLE');
    conflict = false;
    final ok = requested('beta');
    await tester.pumpAndSettle();
    await complete('继续');
    expect(await ok, isNull);
    expect(executed, ['test beta', 'beta']);
  });
}
