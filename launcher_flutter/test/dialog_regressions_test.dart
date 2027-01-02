import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
// Markdown 实际生成原生 SelectableText，回归需要读取该类型的文字样式。
// ignore: deprecated_member_use
import 'package:flutter/material.dart' as flutter;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/plugin_permissions_dialog.dart';
import 'package:whale_launcher/ui/pages/plugins_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

Widget fixture(Widget child,
        {LauncherColors? colors, LauncherChromeTokens? tokens}) =>
    LauncherTheme(
        colors: (colors ?? LauncherColors.dark())
            .copyWith(popupBg: const Color(0x11131B26)),
        config: const LauncherUiConfig(surfaceOpacity: 0.1),
        tokens: tokens ??
            const LauncherChromeTokens(dialogSurface: Color(0x22112233)),
        child: MaterialApp(home: Scaffold(body: child)));

class DialogMarket extends PluginMarketService {
  DialogMarket(String root) : super(rootDirectory: root);
  bool failSave = false;
  Map<String, dynamic>? saved;
  final manifest = PluginManifest.parse({
    'format': 'whale-plugin/1',
    'id': 'dialog-test',
    'name': '弹窗测试插件',
    'author': 'Test',
    'version': '1.0.0',
    'minAppVersion': '4.3.0',
    'level': 1,
    'runtime': 'wasm-restricted',
    'entry': 'plugin.wasm',
    'provides': {
      'tool.run@1': {'mode': 'tool', 'scope': 'manual'}
    },
    'calls': <String>[],
    'settingsSchema': {
      'type': 'object',
      'properties': {
        'value': {'type': 'integer'}
      }
    },
    'description': List.filled(60, '用于检查长内容的滚动和按钮可见性。').join('\n'),
  });
  late final bundle = PluginPackageBundle(
      archiveBytes: Uint8List(0),
      manifestBytes: Uint8List(0),
      entryBytes: Uint8List(0),
      manifest: manifest,
      packageSha256: 'a' * 64,
      manifestSha256: 'b' * 64,
      entrySha256: 'c' * 64);
  late final installed = InstalledPlugin(
      manifest: manifest,
      bundle: bundle,
      enabled: false,
      installDirectory: rootDirectory);
  @override
  Future<List<PluginCatalogEntry>> catalog({bool force = false}) async => [];
  @override
  Future<List<PersonaCatalogEntry>> personaCatalog(
          {bool force = false}) async =>
      [];
  @override
  Future<List<PersonaCatalogEntry>> installedPersonas() async => [];
  @override
  Future<List<InstalledPlugin>> listInstalled() async => [installed];
  @override
  Future<Map<String, dynamic>> readSettings(String id) async =>
      {'value': 'invalid-old-value'};
  @override
  Future<void> saveSettings(String id, Map<String, dynamic> settings,
      {String? expectedSha256}) async {
    expect(id, 'dialog-test');
    expect(expectedSha256, installed.bundle.packageSha256);
    if (failSave) throw const FileSystemException('test disk full');
    saved = settings;
  }
}

Future<void> settleIo(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

// 文档读取、哈希校验和保存后的回读使用真实文件 I/O，不能只推进虚拟时钟。
Future<void> waitForDialogState(
    WidgetTester tester, bool Function() ready, String expected) async {
  final timer = Stopwatch()..start();
  while (!ready() || tester.binding.hasScheduledFrame) {
    if (timer.elapsed > const Duration(seconds: 10)) {
      fail('等待对话框状态超时，预期$expected');
    }
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('deprecated submit gives migration advice without a grant',
      (tester) async {
    final manifest = PluginManifest.parse({
      'format': 'whale-plugin/1',
      'id': 'test-submit',
      'name': '旧版插件',
      'author': 'Test',
      'version': '1.0.0',
      'minAppVersion': '4.3.0',
      'description': '测试授权',
      'level': 4,
      'runtime': 'node-full',
      'entry': 'plugin.js',
      'provides': {
        'tool.run@1': {'mode': 'tool', 'scope': 'manual'}
      },
      'calls': ['message.submit@1', 'status.read@1'],
    });
    await tester.pumpWidget(fixture(const SizedBox()));
    final result = showPluginPermissionsDialog(
        tester.element(find.byType(Scaffold)), manifest, enabled: false);
    await tester.pumpAndSettle();
    expect(find.textContaining('message.submit@1 已弃用'), findsOneWidget);
    expect(find.textContaining('message.send@1'), findsOneWidget);
    await tester.tap(find.text('我确认授予完整系统权限'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存选择并启用'));
    await tester.pumpAndSettle();
    expect((await result)!.approvedCalls, ['status.read@1']);
  });

  for (final colors in [LauncherColors.dark(), LauncherColors.light()]) {
    testWidgets(
        'plugin disclaimer uses theme ${colors.bg} and retries failed persistence, document closes, navigation stays available',
        (tester) async {
      tester.view.physicalSize = const Size(600, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final directory = Directory.systemTemp.createTempSync('whale-dialog-');
      final document = File('${directory.path}/docs/插件免责声明.md')
        ..parent.createSync(recursive: true);
      const disclaimer = '# 风险提示\n\n## 安全边界\n\n测试免责声明\n';
      document.writeAsStringSync(disclaimer);
      final hash = sha256.convert(utf8.encode(disclaimer)).toString();
      final market = DialogMarket(directory.path);
      var accepted = false, fail = true, navigation = 0, writes = 0;
      final api = LauncherApi(client: MockClient((request) async {
        final key = '${request.method} ${request.url.path}';
        Map<String, dynamic> body;
        switch (key) {
          case 'GET /api/config':
            body = {
              'ok': true,
              'config': {
                'plugins': {
                  'disclaimer': {
                    'acknowledged': accepted,
                    'documentHash': accepted ? hash : ''
                  }
                }
              }
            };
          case 'GET /api/features':
            body = {
              'ok': true,
              'features': [
                {'key': 'plugins', 'value': true}
              ]
            };
          case 'POST /api/config':
            final input = jsonDecode(request.body) as Map<String, dynamic>;
            expect(input.keys, ['patch']);
            expect(input['patch'], {
              'plugins.disclaimer.acknowledged': true,
              'plugins.disclaimer.documentHash': hash
            });
            writes++;
            if (fail) {
              return http.Response(
                  '{"ok":false,"error":"test write rejected"}', 400);
            }
            accepted = true;
            body = {'ok': true};
          default:
            throw StateError('Unexpected request: $key');
        }
        return http.Response(jsonEncode(body), 200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }));
      final controller = LauncherAppController(
          platform: LauncherPlatform(directory.path),
          initialVersion: '4.4.0',
          api: api,
          pluginMarket: market);
      addTearDown(() async {
        controller.dispose();
        await tester.runAsync(() => directory.delete(recursive: true));
      });
      final custom = colors.bg.computeLuminance() > .5;
      final customTokens = LauncherChromeTokens(
          dialogStyle: LauncherDialogStyle.parse({
        'variants': {
          'pluginDisclaimer': {
            'borderWidth': 3,
            'title': {'text': '第三方插件说明'},
            'actions': {
              '阅读完整免责声明': {'text': '查看完整说明'}
            }
          }
        }
      }));
      await tester.pumpWidget(fixture(
          Row(children: [
            SizedBox(
                width: 70,
                child: LauncherButton('侧栏', onPressed: () => navigation++)),
            Expanded(child: PluginsPage(controller: controller)),
          ]),
          tokens: custom ? customTokens : null,
          colors: colors));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)));
      await settleIo(tester);
      await tester.tap(find.text('侧栏'));
      expect(navigation, 1);
      if (custom) expect(find.text('第三方插件说明'), findsOneWidget);
      await tester.tap(find.text(custom ? '查看完整说明' : '阅读完整免责声明'));
      // 文件读取依赖真实 I/O；加载动画不会让 fake async 等到磁盘完成。
      final documentDeadline = DateTime.now().add(const Duration(seconds: 10));
      bool documentLoaded() => tester
          .widgetList<flutter.SelectableText>(find.byType(flutter.SelectableText))
          .any((widget) => widget.textSpan?.toPlainText() == '测试免责声明');
      while ((!documentLoaded() ||
              find.byType(CircularProgressIndicator).evaluate().isNotEmpty) &&
          DateTime.now().isBefore(documentDeadline)) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('插件免责声明'), findsOneWidget);
      expect(documentLoaded(), isTrue);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      // Markdown 文档显示后 WebView/进度层可能仍保持动画；只推进一帧即可检查渲染结果。
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('插件免责声明'), findsOneWidget);
      final rendered = tester.widgetList<flutter.SelectableText>(
          find.byType(flutter.SelectableText));
      for (final text in ['风险提示', '安全边界', '测试免责声明']) {
        final span = rendered
            .singleWhere((widget) => widget.textSpan?.toPlainText() == text)
            .textSpan!;
        final expected = text == '测试免责声明' ? colors.text2 : colors.text;
        void checkColor(InlineSpan node, Color? inherited) {
          final color = node.style?.color ?? inherited;
          if (node is TextSpan) {
            if (node.text?.isNotEmpty == true) expect(color, expected);
            for (final child in node.children ?? <InlineSpan>[]) {
              checkColor(child, color);
            }
          }
        }

        checkColor(span, null);
      }
      await tester.drag(
          find.byType(SingleChildScrollView).last, const Offset(0, -5000));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('我已阅读并理解'));
      await waitForDialogState(tester,
          () => find.text('免责声明确认失败').evaluate().isNotEmpty, '显示确认失败提示');
      expect(find.text('免责声明确认失败'), findsOneWidget);
      await tester.tap(find.text('知道了'));
      await tester.pumpAndSettle();
      expect(find.text('我已阅读并理解'), findsOneWidget);
      fail = false;
      await tester.tap(find.text('我已阅读并理解'));
      await waitForDialogState(tester,
          () => find.text('我已阅读并理解').evaluate().isEmpty, '确认成功后关闭文档');
      expect(find.text('我已阅读并理解'), findsNothing);
      expect(writes, 2);
      await tester.tap(find.text('已安装'));
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(390, 508);
      await tester.pumpAndSettle();
      await tester.tap(find.text('弹窗测试插件'));
      await tester.pumpAndSettle();
      expect(find.text('弹窗测试插件'), findsOneWidget);
      expect(find.text('卸载'), findsOneWidget);
      await tester.ensureVisible(find.text('卸载'));
      await tester.pumpAndSettle();
      expect(find.text('卸载').hitTestable(), findsOneWidget);
      await tester.tap(find.text('设置').last);
      await tester.pumpAndSettle();
      final editor = find.byType(TextField).last;
      expect(find.textContaining('当前设置不符合插件声明'), findsOneWidget);
      expect(tester.widget<TextField>(editor).controller!.text,
          contains('invalid-old-value'));
      await tester.tap(find.text('返回表单'));
      await tester.pumpAndSettle();
      expect(find.text('返回表单'), findsOneWidget,
          reason: 'invalid old value must not be silently converted');
      await tester.enterText(editor, '{');
      await tester.ensureVisible(find.text('保存设置'));
      await tester.tap(find.text('保存设置'));
      await tester.pumpAndSettle();
      expect(find.textContaining('保存失败'), findsOneWidget);
      expect(find.text('保存设置'), findsOneWidget);
      await tester.enterText(editor, '{"value":"wrong type"}');
      await tester.ensureVisible(find.text('保存设置'));
      await tester.tap(find.text('保存设置'));
      await tester.pumpAndSettle();
      expect(find.textContaining('类型必须为 integer'), findsOneWidget);
      expect(market.saved, isNull,
          reason: 'schema-invalid data must not reach save');
      expect(tester.widget<TextField>(editor).controller!.text,
          '{"value":"wrong type"}');
      market.failSave = true;
      await tester.enterText(editor, '{"value":3}');
      await tester.ensureVisible(find.text('保存设置'));
      await tester.tap(find.text('保存设置'));
      await tester.pumpAndSettle();
      expect(find.textContaining('test disk full'), findsOneWidget);
      expect(tester.widget<TextField>(editor).controller!.text, '{"value":3}');
      market.failSave = false;
      await tester.tap(find.text('保存设置'));
      await settleIo(tester);
      await tester.pumpAndSettle();
      expect(find.text('保存设置'), findsNothing);
      expect(market.saved, {'value': 3});
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
