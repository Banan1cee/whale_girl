import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/data/theme/theme_features.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/theme_feature_layer.dart';
import 'package:whale_launcher/ui/widgets/theme_feature_scope.dart';

void main() {
  testWidgets(
      'Hidden theme pages keep drafts without rebuilding on every navigation',
      (tester) async {
    final key = GlobalKey<ThemeFeatureLayerState>();
    final version = ValueNotifier(0);
    addTearDown(version.dispose);
    final factories = <LauncherPage, int>{};
    final builds = <LauncherPage, int>{};
    final field = GlobalKey();
    var accent = 0xff0058ff;
    await tester.pumpWidget(MaterialApp(
        home: ValueListenableBuilder<int>(
            valueListenable: version,
            builder: (context, number, child) => LauncherTheme(
                  colors: LauncherColors.light(),
                  config: const LauncherUiConfig(),
                  child: ThemeFeatureLayer(
                      key: key,
                      onSearch: () {},
                      panel: (page) {
                        factories.update(page, (v) => v + 1, ifAbsent: () => 1);
                        return Builder(builder: (context) {
                          final scope = ThemeFeatureScope.of(context)!;
                          final color = LauncherTheme.of(context).colors.accent;
                          builds.update(page, (v) => v + 1, ifAbsent: () => 1);
                          return Column(children: [
                            Text(
                                '${scope.feature.id}:${color.toARGB32()}:$number'),
                            Text(
                                '${scope.field}:${scope.headerActions.join(',')}'),
                            if (page == LauncherPage.settings)
                              TextField(key: field),
                          ]);
                        });
                      }),
                ))));
    Future<void> show(String? id,
        {double left = 0,
        bool visible = true,
        String? path,
        bool header = false}) async {
      final next = id == null
          ? null
          : ThemeFeatureViewport.parse({
              'id': id,
              'visible': visible,
              'x': left,
              'y': 0.0,
              'width': .85,
              'height': .8,
              'dark': false,
              'flat': true,
              if (path != null) 'field': path,
              if (header) 'headerActions': ['refresh', 'test'],
              'still': true,
              'accent': '#${accent.toRadixString(16).substring(2)}'
            });
      if (id != null) expect(next, isNotNull);
      final result = key.currentState!.present(next, () => true);
      await tester.pumpAndSettle();
      expect(await result, isNull);
    }

    const settings = LauncherPage.settings;
    await show('settings.api.chat');
    await tester.enterText(find.byKey(field), 'draft');
    await tester.pump();
    await show(null);
    await show('status.overview');
    final f = factories[settings], b = builds[settings];
    version.value++;
    await tester.pumpAndSettle();
    await show('status.activity');
    await show('status.activity', left: .1);
    expect(find.text('status.activity:$accent:1'), findsOneWidget);
    expect(factories[settings], f,
        reason: 'Inactive editors must not run their builders');
    expect(builds[settings], b,
        reason: 'Hidden editors keep their own unchanged inherited styles');
    expect(find.byKey(field), findsNothing);
    accent = 0xffaa4411;
    await show('settings.api.chat');
    expect(find.text('settings.api.chat:$accent:1'), findsOneWidget);
    expect(find.text('draft'), findsOneWidget);
    final reads = factories[settings], paints = builds[settings];
    await show('settings.api.chat', left: .1);
    expect(factories[settings], reads,
        reason: 'Moving a slot does not change its contents');
    expect(builds[settings], paints);
    await show('settings.api.chat', path: 'model.api', header: true);
    expect(find.text('model.api:refresh,test'), findsOneWidget);
    await show('settings.api.chat', path: 'model.api');
    expect(find.text('model.api:'), findsOneWidget);
    version.value++;
    await tester.pumpAndSettle();
    expect(find.text('settings.api.chat:$accent:2'), findsOneWidget);
    expect(find.text('draft'), findsOneWidget);
    await show('settings.api.chat', visible: false);
    expect(find.byKey(field), findsNothing);
    expect(key.currentState!.actions(ThemeFeature.byId['settings.api.chat']!),
        isNull);
    await show('settings.api.chat');
    expect(find.text('draft'), findsOneWidget);
  });

  testWidgets(
      'Flat editors animate once, never move for slot updates, and respect reduced motion',
      (tester) async {
    final key = GlobalKey<ThemeFeatureLayerState>();
    var calls = 0;
    Widget harness({bool reduce = false}) => MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: reduce),
            child: LauncherTheme(
              colors: LauncherColors.light(),
              config: const LauncherUiConfig(),
              child: ThemeFeatureLayer(
                  key: key,
                  onSearch: () {},
                  panel: (page) => TextButton(
                        onPressed: () => calls++,
                        child: Text(page.name),
                      )),
            ),
          ),
        );
    await tester.pumpWidget(harness());
    Future<void> show(String id, {double left = 0, bool still = false}) async {
      final viewport = ThemeFeatureViewport.parse({
        'id': id,
        'visible': true,
        'x': left,
        'y': 0.0,
        'width': .8,
        'height': .7,
        'flat': true,
        'still': still,
        'dark': false,
      });
      expect(viewport, isNotNull);
      final future = key.currentState!.present(viewport, () => true);
      // 跨页先等表单保存，再等新编辑区的第一帧。这里保持模拟时钟不动。
      await tester.idle();
      await tester.pump();
      await tester.pump();
      expect(await future, isNull);
    }

    final box = find.byType(ThemeFeatureLayer);
    Offset position() => tester.getTopLeft(
        find.descendant(of: box, matching: find.byType(TextButton)));
    await show('settings.api.chat');
    final initial = position();
    await tester.pump(const Duration(milliseconds: 55));
    final moving = position();
    await tester.tap(find.text('settings'));
    expect(calls, 1);
    await tester.pumpAndSettle();
    final resting = position();
    expect(initial.dy, greaterThan(moving.dy));
    expect(moving.dy, greaterThan(resting.dy));
    expect(initial.dy - resting.dy, lessThan(12));
    await show('settings.api.chat', left: .1);
    expect(position().dy, resting.dy);
    expect(position().dx, greaterThan(resting.dx));
    await show('status.overview', still: true);
    expect(position(), resting);
    await show('settings.api.chat');
    expect(position().dy, greaterThan(resting.dy));
    await tester.pumpWidget(harness(reduce: true));
    expect(position(), resting);
    await show('status.overview');
    expect(position(), resting);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
