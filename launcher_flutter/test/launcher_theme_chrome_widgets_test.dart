import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

void main() {
  testWidgets('theme tokens reach shared form controls and Material sliders',
      (tester) async {
    final colors = LauncherColors.dark();
    const tokens = LauncherChromeTokens(
      checkboxSize: 22,
      checkboxRadius: 7,
      checkboxGap: 12,
      dropdownHeight: 42,
      dropdownRadius: 10,
      dropdownPadding: 16,
      sliderTrackHeight: 7,
      sliderThumbRadius: 13,
      chipHeight: 40,
      chipRadius: 14,
    );

    await tester.pumpWidget(MaterialApp(
      theme: buildLauncherTheme(colors, tokens: tokens),
      home: LauncherTheme(
        colors: colors,
        config: null,
        tokens: tokens,
        child: const Scaffold(
          body: Column(
            children: [
              LauncherCheckbox(value: true, onChanged: null, label: 'Enable'),
              SizedBox(
                key: Key('combo-size'),
                width: 180,
                child: LauncherCombo(
                  value: 'one',
                  items: ['one', 'two'],
                  onChanged: null,
                ),
              ),
              SizedBox(
                key: Key('chip-size'),
                child: LauncherChip(label: 'Selected', selected: true),
              ),
              Slider(value: 0.5, onChanged: null),
              Checkbox(value: true, onChanged: null),
              Switch(value: true, onChanged: null),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();

    final checkbox = tester.getSize(find.byType(AnimatedContainer).first);
    expect(checkbox.width, 22);
    expect(checkbox.height, 22);
    expect(
        tester.getSize(find.byKey(const Key('combo-size')).first).height, 42);
    expect(tester.getSize(find.byKey(const Key('chip-size')).first).height,
        greaterThanOrEqualTo(40));
    expect(
        Theme.of(tester.element(find.byType(Slider))).sliderTheme.trackHeight,
        7);
    expect(Theme.of(tester.element(find.byType(Slider))).sliderTheme.thumbShape,
        isA<RoundSliderThumbShape>());
    expect(tester.takeException(), isNull);
  });
}
