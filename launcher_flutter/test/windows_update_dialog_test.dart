import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_update.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart'
    show contrastRatio;
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_markdown.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';
import 'package:whale_launcher/ui/widgets/update_dialog.dart';

import 'support/windows_update_http.dart';

class _Platform extends LauncherPlatform {
  _Platform(super.rootDirectory);
  String? opened;
  @override
  Future<void> openPath(String path) async => opened = path;
}

void main() {
  Future<void> waitFor(WidgetTester tester, Finder target) async {
    await tester.pump();
    for (var i = 0; i < 480 && target.evaluate().isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(target, findsOneWidget);
    await tester.pumpAndSettle();
  }

  testWidgets('保留更新留言和详情，默认使用精简包，自动测速并发下载，重新打开可继续安装', (tester) async {
    final root = Directory.systemTemp.createTempSync('wg-dialog-');
    addTearDown(() => root.deleteSync(recursive: true));
    final downloads = Directory('${root.path}/重定向到这里')..createSync();
    final platform = _Platform(root.path);
    final controller = LauncherAppController(platform: platform)
      ..version = '4.6.4';
    addTearDown(controller.dispose);
    const full = 'whale-girl-4.6.4.1-setup.exe';
    const slim = 'whale-girl-4.6.4.1-slim.exe';
    final data = Uint8List(2 * 1024 * 1024);
    final hash = sha256.convert(data).toString();
    final slimData = Uint8List(1024 * 1024 + 19)..last = 42;
    final slimHash = sha256.convert(slimData).toString();
    final binary = utf8.encode('runtime');
    final id = sha256.convert(binary).toString();
    for (final name in [
      'node.exe',
      'python/python.exe',
      'python/python312.zip',
      'python/Lib/site-packages/wechatauto/__init__.py'
    ]) {
      File('${root.path}/runtime/$name')
        ..createSync(recursive: true)
        ..writeAsBytesSync(binary);
    }
    final marker = File('${root.path}/runtime/runtime-id.txt')
      ..writeAsStringSync(id);
    File('${root.path}/runtime/manifest.json').writeAsStringSync(jsonEncode({
      'node': {'sha256': id},
      'python': {'sha256': id}
    }));
    final update = LauncherUpdate(
        '4.6.4.1', 1, '测试更新原文', '详细更新原文', 30, id, 'windows', full, {
      'full': ReleasePackage(full, data.length, hash),
      'slim': ReleasePackage(slim, slimData.length, slimHash),
    });
    var segments = 0, checks = 0;
    final probes = <String>{};
    var expected = slim;
    http.Client client() => MockClient((request) async {
          if (request.url.path.endsWith('SHA256SUMS.txt')) {
            checks++;
            expect(request.url.host, 'github.com');
            return http.Response('$hash  $full\n$slimHash  $slim', 200);
          }
          expect(request.url.path, endsWith(expected));
          if (isProbe(request)) {
            probes.add(request.url.host);
            if (request.url.host != 'ghproxy.net') {
              return http.Response('', 503);
            }
          } else {
            segments++;
            expect(request.url.host, 'ghproxy.net');
          }
          return rangeResponse(request, expected == slim ? slimData : data);
        });

    Future<void> show() async {
      await tester.pumpWidget(LauncherTheme(
        colors: LauncherColors.dark(),
        config: const LauncherUiConfig(),
        child: MaterialApp(
            home: Scaffold(
                body: UpdateDialog(
          controller: controller,
          request: Future.value(update.evaluate('4.6.4', 1)),
          createClient: client,
          downloadsDirectory: () async => downloads,
        ))),
      ));
      await waitFor(
          tester,
          find.byWidgetPredicate(
              (w) => w is Text && (w.data == '精简包' || w.data == '完整包')));
    }

    await show();
    final markdown = find.byType(LauncherMarkdown);
    expect(tester.widget<LauncherMarkdown>(markdown).data, '测试更新原文');
    expect(tester.getTopLeft(markdown).dy,
        lessThan(tester.getTopLeft(find.text('精简包')).dy));
    expect(find.text('精简包'), findsOneWidget);
    expect(find.text('1.0 MiB'), findsOneWidget);
    expect(find.text('当前版本 4.6.4'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(find.byType(Icon), findsNothing);
    expect(find.text('下载完整包'), findsOneWidget);
    expect(find.byType(LauncherChip), findsNothing);
    expect(find.byType(LauncherCombo), findsNothing);
    expect(find.byType(LauncherCheckbox), findsNothing);
    expect(find.text('打开下载目录'), findsNothing);
    await tester.tap(find.text('详细更新'));
    await tester.pumpAndSettle();
    expect(tester.widgetList<LauncherMarkdown>(markdown).map((w) => w.data),
        ['测试更新原文', '详细更新原文']);
    await tester.tap(find.text('收起详情'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('立即更新'));
    // 故意没有 WhaleLauncher.exe，应该在退出前报告错误。
    await waitFor(tester, find.textContaining('找不到当前 Windows 安装目录'));
    expect(File('${downloads.path}/$slim').existsSync(), isTrue);
    expect(probes, downloadHosts);
    expect(segments, 4);
    await tester.pumpWidget(const SizedBox.shrink());
    await show();
    expect(find.text('继续安装'), findsOneWidget);
    expect(find.textContaining(slim), findsOneWidget);
    await tester.tap(find.text('打开下载目录'));
    await tester.pumpAndSettle();
    expect(platform.opened, downloads.path);
    await tester.tap(find.text('继续安装'));
    await waitFor(tester, find.textContaining('找不到当前 Windows 安装目录'));
    expect(checks, 2);
    expect(segments, 4);

    expected = full;
    probes.clear();
    await tester.tap(find.text('下载完整包'));
    await waitFor(tester, find.textContaining('找不到当前 Windows 安装目录'));
    expect(File('${downloads.path}/$full').existsSync(), isTrue);
    expect(probes, downloadHosts);
    expect(segments, 8);

    await tester.pumpWidget(const SizedBox.shrink());
    await show();
    expect(find.textContaining(slim), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    marker.writeAsStringSync('0' * 64);
    await show();
    expect(find.textContaining('需要更换运行库'), findsOneWidget);
    expect(find.text('下载完整包'), findsNothing);
    expect(find.text('继续安装'), findsOneWidget);
    expect(find.textContaining(full), findsOneWidget);
  }, skip: !Platform.isWindows);
  testWidgets('展开长篇更新详情后仍能看到下载进度和失败提示', (tester) async {
    tester.view.physicalSize = const Size(880, 508);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final root = Directory.systemTemp.createTempSync('wg-long-update-');
    addTearDown(() => root.deleteSync(recursive: true));
    final controller = LauncherAppController(platform: _Platform(root.path))
      ..version = '4.6.4';
    addTearDown(controller.dispose);
    final update =
        LauncherUpdate('4.6.4.1', 1, '保留这句原文', '这是一段很长的更新记录。\n\n' * 40);
    final response = Completer<http.Response>();
    final colors = LauncherColors.light();
    await tester.pumpWidget(LauncherTheme(
      colors: colors,
      config: const LauncherUiConfig(theme: 'light'),
      child: MaterialApp(
          theme: buildLauncherTheme(colors),
          home: Scaffold(
              body: MediaQuery(
                  data: const MediaQueryData(
                      size: Size(880, 508),
                      textScaler: TextScaler.linear(1.25)),
                  child: UpdateDialog(
                    controller: controller,
                    request: Future.value(update.evaluate('4.6.4', 1)),
                    createClient: () => MockClient((_) => response.future),
                    downloadsDirectory: () async => root,
                  )))),
    ));
    await tester.pumpAndSettle();
    final link = tester.widget<Text>(find.text('详细更新'));
    expect(contrastRatio(link.style!.color!, colors.popupBg),
        greaterThanOrEqualTo(4.5));
    await tester.tap(find.text('详细更新'));
    await tester.pumpAndSettle();
    expect(find.byType(LauncherMarkdown), findsNWidgets(2));
    await tester.tap(find.text('立即更新'));
    await tester.pump();
    expect(find.text('正在读取校验清单…').hitTestable(), findsOneWidget);
    expect(find.text('取消下载').hitTestable(), findsOneWidget);
    response.complete(http.Response('', 404));
    await waitFor(tester, find.textContaining('无法取得官方校验清单'));
    expect(find.textContaining('无法取得官方校验清单').hitTestable(), findsOneWidget);
    final error = tester.widget<Text>(find.textContaining('无法取得官方校验清单'));
    expect(contrastRatio(error.style!.color!, colors.popupBg),
        greaterThanOrEqualTo(4.5));
    expect(tester.takeException(), isNull);
  }, skip: !Platform.isWindows);
}
