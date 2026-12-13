import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';

const _switchKey = Key('theme-switch');
const _linearKey = Key('theme-linear-progress');
const _circularKey = Key('theme-circular-progress');
const _linearBoundaryKey = Key('theme-linear-progress-boundary');
const _circularBoundaryKey = Key('theme-circular-progress-boundary');

LauncherChromeTokens _tokensFromTheme(Map<String, dynamic> controls) {
  final package = LauncherThemePackage.parse(
    utf8.encode(jsonEncode(<String, dynamic>{
      'schema': 1,
      'id': 'switch-progress-rendering',
      'name': 'Switch Progress Rendering',
      'ui': <String, dynamic>{
        'chrome': <String, dynamic>{'controls': controls},
      },
    })),
    allowExecutable: true,
  );
  return LauncherChromeTokens.fromPackage(package);
}

Widget _themedApp(LauncherChromeTokens tokens) {
  final colors = LauncherColors.dark();
  return MaterialApp(
    theme: buildLauncherTheme(colors, tokens: tokens),
    home: const Scaffold(
      body: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Switch(key: _switchKey, value: true, onChanged: null),
          SizedBox(
            width: 96,
            child: LinearProgressIndicator(
              key: _linearKey,
              value: 0.5,
            ),
          ),
          SizedBox(
            width: 48,
            height: 48,
            child: CircularProgressIndicator(
              key: _circularKey,
              value: 0.5,
            ),
          ),
        ],
      ),
    ),
  );
}

void main() {
  testWidgets('package switch and progress controls reach rendered widgets',
      (tester) async {
    final tokens = _tokensFromTheme(<String, dynamic>{
      'switch': <String, dynamic>{'padding': 2, 'tapTarget': 'shrink'},
      'progress': <String, dynamic>{'thickness': 9, 'radius': 6},
    });

    await tester.pumpWidget(_themedApp(tokens));
    await tester.pump();

    final switchContext = tester.element(find.byKey(_switchKey));
    final switchTheme = Theme.of(switchContext).switchTheme;
    expect(switchTheme.padding, const EdgeInsets.all(2));
    expect(
      switchTheme.materialTapTargetSize,
      MaterialTapTargetSize.shrinkWrap,
    );
    expect(
      tester.getSize(find.byKey(_switchKey)),
      lessThan(const Size(60, 48)),
    );

    final linearContext = tester.element(find.byKey(_linearKey));
    final progressTheme = Theme.of(linearContext).progressIndicatorTheme;
    expect(progressTheme.linearMinHeight, 9);
    expect(progressTheme.strokeWidth, 9);
    expect(progressTheme.borderRadius, BorderRadius.circular(6));

    expect(tester.getSize(find.byKey(_linearKey)).height, 9);
    expect(
      (tester.widget(find.byKey(_linearKey)) as LinearProgressIndicator)
          .borderRadius,
      isNull,
    );
    expect(
      (tester.widget(find.byKey(_circularKey)) as CircularProgressIndicator)
          .strokeWidth,
      isNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('custom circular progress uses the themed stroke thickness',
      (tester) async {
    final defaultTokens = _tokensFromTheme(<String, dynamic>{});
    await tester.pumpWidget(_themedApp(defaultTokens));
    await tester.pump();
    final defaultContext = tester.element(find.byKey(_circularKey));
    final defaultTheme = Theme.of(defaultContext).progressIndicatorTheme;
    expect(defaultTheme.strokeWidth, 4);

    final customTokens = _tokensFromTheme(<String, dynamic>{
      'progress': <String, dynamic>{'thickness': 9, 'radius': 6},
    });
    final customTheme = buildLauncherTheme(
      LauncherColors.dark(),
      tokens: customTokens,
    ).progressIndicatorTheme;
    expect(customTheme.strokeWidth, 9);
    expect(customTheme.borderRadius, BorderRadius.circular(6));
    expect(tester.takeException(), isNull);
  });

  testWidgets('default switch and progress behavior is unchanged',
      (tester) async {
    const defaultTokens = LauncherChromeTokens();
    await tester.pumpWidget(_themedApp(defaultTokens));
    await tester.pump();

    final switchContext = tester.element(find.byKey(_switchKey));
    final switchTheme = Theme.of(switchContext).switchTheme;
    expect(switchTheme.padding, isNull);
    expect(
      switchTheme.materialTapTargetSize,
      MaterialTapTargetSize.padded,
    );
    expect(
      tester.getSize(find.byKey(_switchKey)),
      const Size(60, 48),
    );

    final progressContext = tester.element(find.byKey(_linearKey));
    final progressTheme = Theme.of(progressContext).progressIndicatorTheme;
    expect(progressTheme.linearMinHeight, 4);
    expect(progressTheme.strokeWidth, 4);
    expect(progressTheme.borderRadius, BorderRadius.zero);
    expect(tester.getSize(find.byKey(_linearKey)).height, 4);

    expect(tester.takeException(), isNull);
  });
}
