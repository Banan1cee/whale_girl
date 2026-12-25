import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

void main() {
  test('window constraints match the launcher contract', () {
    expect(LauncherTokens.minWindowWidth, 880);
    expect(LauncherTokens.minWindowHeight, 508);
    expect(LauncherTokens.topBarHeight, 58);
    expect(LauncherTokens.bottomBarHeight, 30);
    expect(LauncherTokens.sidebarWidth, 186);
    expect(LauncherTokens.compactSidebarWidth, 68);
  });

  testWidgets('shared controls render inside the launcher theme', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      LauncherTheme(
        colors: LauncherColors.dark(),
        config: const LauncherUiConfig(),
        child: MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const H1('状态'),
                  const SizedBox(height: 12),
                  LauncherCard(
                    child: Row(
                      children: <Widget>[
                        const ValueText('内核'),
                        const Spacer(),
                        LauncherButton('启动', onPressed: () {}),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('状态'), findsOneWidget);
    expect(find.text('内核'), findsOneWidget);
    expect(find.text('启动'), findsOneWidget);
  });
}
