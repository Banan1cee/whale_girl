import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

void main() {
  testWidgets('single-line launcher fields honor exact themed heights',
      (tester) async {
    final colors = LauncherColors.dark();
    for (final height in [28.0, 40.0, 64.0]) {
      final tokens = LauncherChromeTokens(inputHeight: height);
      await tester.pumpWidget(MaterialApp(
        theme: buildLauncherTheme(colors, tokens: tokens),
        home: LauncherTheme(
          colors: colors,
          config: null,
          tokens: tokens,
          child: const Scaffold(
            body: Column(
              children: [
                LauncherField(hint: 'plain'),
                LauncherField(hint: 'with suffix', suffix: Icon(Icons.search)),
                LauncherField(hint: 'multiline', maxLines: 3),
              ],
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      final fields =
          tester.widgetList<TextField>(find.byType(TextField)).toList();
      expect(tester.getSize(find.byWidget(fields[0])).height, height);
      expect(tester.getSize(find.byWidget(fields[1])).height, height);
      expect(
          tester.getSize(find.byWidget(fields[2])).height, greaterThan(height));
      expect(tester.takeException(), isNull);
    }
  });
}
