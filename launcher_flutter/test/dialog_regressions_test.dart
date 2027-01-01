import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart' show Archive, ArchiveFile, ZipEncoder;
import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/plugins_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

Widget fixture(Widget child) => LauncherTheme(
    colors: LauncherColors.dark().copyWith(popupBg: const Color(0x11131B26)),
    config: const LauncherUiConfig(surfaceOpacity: 0.1),
    tokens: const LauncherChromeTokens(dialogSurface: Color(0x22112233)),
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
    'provides': <String, dynamic>{},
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
  Future<void> saveSettings(String id, Map<String, dynamic> settings) async {
    expect(id, 'dialog-test');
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
  testWidgets('independent image and cover grants for a local Node ZIP',
      (tester) async {
    final root = Directory.systemTemp.createTempSync('grant-');
    final market = PluginMarketService(rootDirectory: root.path);
    addTearDown(() {
      market.close();
      root.deleteSync(recursive: true);
    });
    const image = 'message.sendImage@1', cover = 'message.sendCover@1';
    const ordinary = ['message.send@1', 'message.status@1'];
    final archive = Archive()
      ..addFile(ArchiveFile.string(
          'plugin.json',
          jsonEncode({
            'format': 'whale-plugin/1',
            'id': 'local-node',
            'name': '本地插件',
            'author': 'Test',
            'version': '1.0.0',
            'minAppVersion': '4.3.0',
            'description': '测试插件',
            'level': 4,
            'runtime': 'node-full',
            'entry': 'plugin.js',
            'provides': {
              'tool.run@1': {'mode': 'tool', 'scope': 'manual'}
            },
            'calls': [...ordinary, image, cover, 'message.submit@1']
          })))
      ..addFile(ArchiveFile.string('plugin.js', 'module.exports = {};'));
    final item = (await tester.runAsync(() async {
      await market
          .install(market.validatePackage(ZipEncoder().encodeBytes(archive)));
      return (await market.listInstalled()).single;
    }))!;
    await tester.pumpWidget(fixture(const SizedBox()));
    for (final selected in [
      <String>[],
      [image],
      [cover],
      [image, cover]
    ]) {
      final result =
          confirmPluginEnable(tester.element(find.byType(Scaffold)), item);
      await tester.pumpAndSettle();
      expect(find.textContaining('message.submit@1 已弃用', findRichText: true),
          findsOneWidget);
      for (final key in [image, cover]) {
        final box = find.byWidgetPredicate(
            (w) => w is LauncherCheckbox && w.label.contains(key));
        expect(box, findsOneWidget);
        expect(tester.widget<LauncherCheckbox>(box).value, isFalse);
        if (selected.contains(key)) {
          await tester.ensureVisible(box);
          await tester.tap(box);
          await tester.pumpAndSettle();
        }
      }
      await tester.tap(find.text('确认完整权限并启用'));
      await tester.pumpAndSettle();
      final permissions = (await result)!;
      await tester.runAsync(() async {
        await market.enable(item.id, permissions);
        final grant = jsonDecode(
            File('${item.installDirectory}/grant.json').readAsStringSync());
        expect(grant['approvedCalls'],
            unorderedEquals([...ordinary, ...selected]));
        final kernel = await Process.run('node', [
          '../tests/fixtures/read-plugin-grant.js',
          market.dataDirectory,
          item.id,
        ]);
        expect(kernel.exitCode, 0, reason: kernel.stderr.toString());
        final snapshot = jsonDecode(kernel.stdout as String);
        expect(snapshot, isNotNull);
        expect(snapshot['calls'], unorderedEquals([...ordinary, ...selected]));
        final file = File('${item.installDirectory}/grant.json');
        await file.writeAsString(jsonEncode({
          ...grant as Map,
          'approvedCalls': [...ordinary, 'message.submit@1']
        }));
        expect((await market.listInstalled()).single.enabled, isFalse);
        await market.enable(item.id,
            const PluginInstallPermissions(fullAccessApproved: true));
        expect(jsonDecode(await file.readAsString())['approvedCalls'], ordinary);
        await expectLater(
            market.enable(
                item.id,
                const PluginInstallPermissions(
                    fullAccessApproved: true,
                    approvedCalls: ['message.submit@1'])),
            throwsA(isA<PluginMarketException>()));
        await market.disable(item.id);
      });
    }
  });

  for (final size in [
    const Size(390, 508),
    const Size(600, 800),
    const Size(1240, 800)
  ]) {
    testWidgets(
        'opaque confirmation keeps actions visible for long text at $size',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      bool? result;
      await tester.pumpWidget(fixture(Builder(
          builder: (context) => LauncherButton('打开', onPressed: () async {
                result = await showAppDialog(context,
                    title: '长内容确认',
                    body: List.filled(150, '长内容需要滚动，但操作必须可见。').join('\n'),
                    confirm: '放弃修改并退出',
                    cancel: '返回继续编辑');
              }))));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      final dialog = tester.widget<Dialog>(find.byType(Dialog));
      expect(dialog.backgroundColor!.a, 1);
      expect(dialog.backgroundColor!.toARGB32(), 0xFF112233);
      expect(find.text('返回继续编辑').hitTestable(), findsOneWidget);
      expect(find.text('放弃修改并退出').hitTestable(), findsOneWidget);
      await tester.tap(find.text('返回继续编辑'));
      await tester.pumpAndSettle();
      expect(result, false);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('prompt remains opaque and can reopen after confirm or cancel',
      (tester) async {
    tester.view.physicalSize = const Size(390, 508);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    String? value;
    await tester.pumpWidget(fixture(Builder(
        builder: (context) => LauncherButton('输入', onPressed: () async {
              value = await showAppPrompt(context,
                  title: '重命名', label: '名称', initial: '原名称');
            }))));
    for (final confirm in [true, false]) {
      await tester.tap(find.text('输入'));
      await tester.pumpAndSettle();
      expect(tester.widget<Dialog>(find.byType(Dialog)).backgroundColor!.a, 1);
      await tester.enterText(find.byType(TextField), '鲸' * 81);
      await tester.pumpAndSettle();
      expect(find.text('最多 80 个字符'), findsOneWidget);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
          '鲸' * 81);
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      await tester.enterText(find.byType(TextField), '新名称');
      await tester.pumpAndSettle();
      expect(find.text('最多 80 个字符'), findsNothing);
      await tester.tap(find.text(confirm ? '确定' : '取消'));
      await tester.pumpAndSettle();
      expect(value, confirm ? '新名称' : null);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
      'plugin disclaimer retries failed persistence, document closes, navigation stays available',
      (tester) async {
    tester.view.physicalSize = const Size(600, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final directory = Directory.systemTemp.createTempSync('whale-dialog-');
    final document = File('${directory.path}/docs/插件免责声明.md')
      ..parent.createSync(recursive: true);
    document.writeAsStringSync('测试免责声明\n');
    final hash = sha256.convert(utf8.encode('测试免责声明\n')).toString();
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
    await tester.pumpWidget(fixture(Row(children: [
      SizedBox(
          width: 70,
          child: LauncherButton('侧栏', onPressed: () => navigation++)),
      Expanded(child: PluginsPage(controller: controller)),
    ])));
    await waitForDialogState(
        tester,
        () => find.text('阅读完整免责声明').hitTestable().evaluate().isNotEmpty &&
            find.byType(CircularProgressIndicator).evaluate().isEmpty,
        '可打开免责声明');
    await tester.tap(find.text('侧栏'));
    expect(navigation, 1);
    await tester.tap(find.text('阅读完整免责声明'));
    await waitForDialogState(
        tester, () => find.text('我已阅读并理解').evaluate().isNotEmpty, '文档加载完成');
    expect(find.text('插件免责声明'), findsOneWidget);
    await tester.drag(
        find.byType(SingleChildScrollView).last, const Offset(0, -5000));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我已阅读并理解'));
    await waitForDialogState(
        tester, () => find.text('免责声明确认失败').evaluate().isNotEmpty, '拒绝写入时显示失败提示');
    expect(find.text('免责声明确认失败'), findsOneWidget);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    expect(find.text('我已阅读并理解'), findsOneWidget);
    fail = false;
    await tester.tap(find.text('我已阅读并理解'));
    await waitForDialogState(tester,
        () => writes == 2 && find.text('我已阅读并理解').evaluate().isEmpty, '回读成功后关闭文档');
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
