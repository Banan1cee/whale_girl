import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_theme_surface.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('wildcard theme surface targets every launcher page', () {
    final theme = LauncherExecutableTheme.parse(
      package: LauncherThemePackage.parse(
        utf8.encode(jsonEncode(<String, dynamic>{
          'schema': 1,
          'id': 'all-pages-theme',
          'name': 'All pages',
          'colors': <String, dynamic>{'accent': '#86ADFF'},
          'ui': <String, dynamic>{
            'surfaces': <Object>[
              <String, dynamic>{
                'pages': <String>['*'],
                'engine': 'widget',
                'entry': 'ui/all.json',
              },
            ],
          },
        })),
        allowExecutable: true,
      ),
      installDirectory: 'test/fixtures',
      archiveFiles: const <String>{'ui/all.json'},
    );
    expect(LauncherExecutableTheme.pageNames, hasLength(10));
    for (final page in LauncherExecutableTheme.pageNames) {
      expect(theme.surfaceFor(page), isNotNull, reason: 'missing page $page');
    }
  });
  test('executable theme rejects duplicate pages and missing script files', () {
    LauncherThemePackage parse(List<Object> surfaces) =>
        LauncherThemePackage.parse(
          utf8.encode(jsonEncode(<String, dynamic>{
            'schema': 1,
            'id': 'invalid-theme',
            'name': 'Invalid',
            'colors': <String, dynamic>{'accent': '#86ADFF'},
            'ui': <String, dynamic>{'surfaces': surfaces},
          })),
          allowExecutable: true,
        );
    expect(
      () => LauncherExecutableTheme.parse(
        package: parse(<Object>[
          <String, dynamic>{
            'page': 'status',
            'engine': 'widget',
            'entry': 'ui/page.json',
          },
          <String, dynamic>{
            'page': 'status',
            'engine': 'html',
            'entry': 'ui/page.html',
          },
        ]),
        installDirectory: 'test/fixtures',
        archiveFiles: const <String>{'ui/page.json', 'ui/page.html'},
      ),
      throwsA(isA<LauncherThemeException>()),
    );
    expect(
      () => LauncherExecutableTheme.parse(
        package: parse(<Object>[
          <String, dynamic>{
            'page': 'status',
            'engine': 'html',
            'entry': 'ui/page.html',
            'script': 'ui/missing.js',
          },
        ]),
        installDirectory: 'test/fixtures',
        archiveFiles: const <String>{'ui/page.html'},
      ),
      throwsA(isA<LauncherThemeException>()),
    );
  });

  testWidgets('declarative Flutter widget surfaces render and navigate',
      (tester) async {
    final theme = LauncherExecutableTheme.parse(
      package: LauncherThemePackage.parse(
        utf8.encode(jsonEncode(<String, dynamic>{
          'schema': 1,
          'id': 'surface-theme',
          'name': 'Surface',
          'colors': <String, dynamic>{'accent': '#86ADFF'},
          'ui': <String, dynamic>{
            'surfaces': <Object>[
              <String, dynamic>{
                'page': 'status',
                'engine': 'widget',
                'entry': 'ui/page.json',
              },
            ],
          },
        })),
        allowExecutable: true,
      ),
      installDirectory: 'test/fixtures',
      archiveFiles: const <String>{'ui/page.json'},
    );
    String? navigated;
    await tester.pumpWidget(LauncherTheme(
      colors: LauncherColors.dark(),
      config: const LauncherUiConfig(),
      child: MaterialApp(
        home: Scaffold(
          body: LauncherThemeSurfaceHost(
            theme: theme,
            surface: theme.surfaces.single,
            page: 'status',
            onNavigate: (page) => navigated = page,
          ),
        ),
      ),
    ));
    expect(find.text('Custom theme'), findsOneWidget);
    await tester.tap(find.text('Settings'));
    expect(navigated, 'settings');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Dart theme source injects a Flutter widget', (tester) async {
    final theme = LauncherExecutableTheme.parse(
      package: LauncherThemePackage.parse(
        utf8.encode(jsonEncode(<String, dynamic>{
          'schema': 1,
          'id': 'dart-theme',
          'name': 'Dart',
          'colors': <String, dynamic>{'accent': '#86ADFF'},
          'ui': <String, dynamic>{
            'surfaces': <Object>[
              <String, dynamic>{
                'page': 'status',
                'engine': 'dart',
                'entry': 'ui/page.dart',
                'class': 'ThemePage',
              },
            ],
          },
        })),
        allowExecutable: true,
      ),
      installDirectory: 'test/fixtures',
      archiveFiles: const <String>{'ui/page.dart'},
    );
    await tester.pumpWidget(LauncherTheme(
      colors: LauncherColors.dark(),
      config: const LauncherUiConfig(),
      child: MaterialApp(
        home: Scaffold(
          body: LauncherThemeSurfaceHost(
            theme: theme,
            surface: theme.surfaces.single,
            page: 'status',
            onNavigate: (_) {},
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle(const Duration(seconds: 1));
    expect(find.text('Dart theme: status'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
