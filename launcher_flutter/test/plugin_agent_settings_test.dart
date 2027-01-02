import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/theme/theme_settings_drafts.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/ui/pages/plugins_page.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

import 'support/market_fixtures.dart';
import 'support/themed.dart';

void main() {
  for (final agent in [true, false]) {
    testWidgets('只有联网 Agent 隐藏自动查询控件，其他设置可编辑 · $agent', (tester) async {
      final manifest = {
        ...marketEntry('query-test').manifest.raw,
        'level': 4,
        'runtime': 'node-full',
        'entry': 'plugin.js',
        if (agent) ...{
          'provides': {
            'agent.tool@1': {'mode': 'tool', 'scope': 'agent'},
          },
          'agentTools': {
            'lookup': {
              'description': '查询',
              'parameters': {
                'type': 'object',
                'properties': <String, dynamic>{},
                'additionalProperties': false
              },
            },
          },
        },
        'settingsSchema': {
          'type': 'object',
          'properties': {
            'allowAgentQueries': {'type': 'boolean', 'title': '允许聊天自动查询'},
            'allowStickerSend': {'type': 'boolean', 'title': '发送表情'},
          },
          'additionalProperties': false,
        },
      };
      final archive = Archive()
        ..addFile(ArchiveFile.string('plugin.json', jsonEncode(manifest)))
        ..addFile(ArchiveFile.string('plugin.js', 'exports.providers = {};'));
      final service = PluginMarketService(rootDirectory: '.');
      addTearDown(service.close);
      final bundle = service.validatePackage(
          Uint8List.fromList(ZipEncoder().encodeBytes(archive)));
      final plugin = InstalledPlugin(
          manifest: bundle.manifest,
          bundle: bundle,
          enabled: true,
          installDirectory: '.');
      Map<String, dynamic>? saved;
      await tester.pumpWidget(themed(SingleChildScrollView(
        child: PluginSettingsEditor(
          item: plugin,
          drafts: ThemeSettingsDrafts(),
          current: const {
            'allowAgentQueries': false,
            'allowStickerSend': false
          },
          save: (value) async {
            saved = value;
          },
          onClose: () {},
          onSaved: () {},
        ),
      )));
      Finder control(String title) => find
          .byWidgetPredicate((w) => w is LauncherCheckbox && w.label == title);
      expect(control('允许聊天自动查询'), agent ? findsNothing : findsOneWidget);
      expect(control('发送表情'), findsOneWidget);
      await tester.tap(control('发送表情'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑原始 JSON'));
      await tester.pumpAndSettle();
      final raw =
          tester.widget<TextField>(find.byType(TextField)).controller!.text;
      expect(jsonDecode(raw),
          {'allowStickerSend': true, if (!agent) 'allowAgentQueries': false});
      await tester.tap(find.text('保存设置'));
      await tester.pumpAndSettle();
      expect(saved, jsonDecode(raw));
    });
  }
}
