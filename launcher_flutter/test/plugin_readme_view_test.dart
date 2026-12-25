import 'dart:convert';
import 'dart:typed_data';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/ui/widgets/plugin_readme_view.dart';

class ReadmeMarket extends PluginMarketService {
  ReadmeMarket() : super(rootDirectory: '.');
  bool fail = false;
  @override
  Future<Uint8List> fetchReadme(PluginCatalogEntry entry,
      {int limit = pluginSettingsLimit}) async {
    if (fail) throw StateError('offline');
    return Uint8List.fromList(utf8.encode(
        '# Heading\n\n**Bold** and *italic* with `inline`.\n\n- Item\n\n```json\n{"enabled": true}\n```\n\n| Name | Value |\n| --- | --- |\n| Setting | On |\n\n![preview](preview.png)'));
  }

  @override
  Future<Uint8List> fetchReadmeImage(
      PluginCatalogEntry entry, String source) async {
    throw StateError('undeclared image');
  }
}

void main() {
  final entry = PluginCatalogEntry(
    manifest: PluginManifest.parse({
      'format': 'whale-plugin/1',
      'level': 1,
      'id': 'readme-test',
      'name': 'Readme',
      'author': 'Tester',
      'version': '1.0.0',
      'minAppVersion': '4.3.0',
      'entry': 'plugin.wasm',
      'runtime': 'wasm-restricted',
      'provides': <String, Object?>{
        'tool.run@1': <String, Object?>{
          'mode': 'tool',
          'scope': 'manual',
        },
      },
      'calls': <String>[],
    }),
    manifestSha256: '',
    packagePath: '',
    downloadUrl: '',
    packageSha256: '',
    packageBytes: 1,
    updatedAt: '',
    readme: null,
    discussionIssue: 0,
  );
  testWidgets('renders markdown headings tables code and safe image fallback',
      (tester) async {
    final market = ReadmeMarket();
    addTearDown(market.close);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: PluginReadmeView(entry: entry, market: market)))));
    await tester.pumpAndSettle();
    expect(find.text('Heading'), findsOneWidget);
    expect(find.byType(Table), findsOneWidget);
    expect(find.textContaining('enabled', findRichText: true), findsWidgets);
    expect(find.text('preview：图片无法加载或未通过校验'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('failed README can retry without reopening the detail page',
      (tester) async {
    final market = ReadmeMarket()..fail = true;
    addTearDown(market.close);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: PluginReadmeView(entry: entry, market: market)))));
    await tester.pumpAndSettle();
    expect(find.text('重试 README'), findsOneWidget);
    market.fail = false;
    await tester.tap(find.text('重试 README'));
    await tester.pumpAndSettle();
    expect(find.text('Heading'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
