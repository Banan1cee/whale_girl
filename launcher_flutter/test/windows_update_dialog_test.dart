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
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';
import 'package:whale_launcher/ui/widgets/update_dialog.dart';

class _Platform extends LauncherPlatform {
  _Platform(super.rootDirectory);
  String? opened;
  @override
  Future<void> openPath(String path) async => opened = path;
}

void main() {
  testWidgets('从更新弹窗切换包和来源，安装未能启动时保留文件，重新打开直接继续安装', (tester) async {
    final root = Directory.systemTemp.createTempSync('wg-dialog-');
    addTearDown(() => root.deleteSync(recursive: true));
    final downloads = Directory('${root.path}/重定向到这里')..createSync();
    final platform = _Platform(root.path);
    final controller = LauncherAppController(platform: platform)
      ..version = '4.6.4';
    addTearDown(controller.dispose);
    const full = 'whale-girl-4.6.4.1-setup.exe';
    const slim = 'whale-girl-4.6.4.1-slim.exe';
    final data = Uint8List(8 * 1024 * 1024);
    final hash = sha256.convert(data).toString();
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
    final update =
        LauncherUpdate('4.6.4.1', 1, '测试更新', '', 30, id, 'windows', full, {
      'full': ReleasePackage(full, data.length, hash),
      'slim': ReleasePackage(slim, 1024 * 1024, id),
    });
    var packages = 0, checks = 0;
    http.Client client() => MockClient((request) async {
          if (request.url.path.endsWith('SHA256SUMS.txt')) {
            checks++;
            expect(request.url.host, 'github.com');
            return http.Response('$hash  $full\n$id  $slim', 200);
          }
          packages++;
          expect(request.url.host, 'ghproxy.net');
          expect(request.url.path, endsWith(full));
          expect(request.headers['range'], isNull);
          return http.Response.bytes(data, 200);
        });

    Future<void> waitFor(Finder target) async {
      for (var i = 0; i < 180 && target.evaluate().isEmpty; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(target, findsOneWidget);
      await tester.pumpAndSettle();
    }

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
      await waitFor(find.text('完整包 · 8.0 MiB'));
    }

    await show();
    expect(find.textContaining('复用本机运行库'), findsOneWidget);
    await tester.tap(find.text('完整包 · 8.0 MiB'));
    await tester.pumpAndSettle();
    expect(find.textContaining('同时更新运行库'), findsOneWidget);
    await tester.tap(find.text('自动测速'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ghproxy.net').last);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('多线程加速'));
    await tester.pumpAndSettle();
    expect(tester.widget<LauncherCheckbox>(find.byType(LauncherCheckbox)).value,
        isFalse);
    await tester.tap(find.text('立即更新'));
    // 故意没有 WhaleLauncher.exe，应该在退出前报告错误。
    await waitFor(find.textContaining('找不到当前 Windows 安装目录'));
    expect(File('${downloads.path}/$full').existsSync(), isTrue);
    expect(packages, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await show();
    expect(find.text('继续安装'), findsOneWidget);
    expect(find.textContaining(full), findsOneWidget);
    await tester.tap(find.text('打开下载目录'));
    await tester.pumpAndSettle();
    expect(platform.opened, downloads.path);
    await tester.tap(find.text('继续安装'));
    await waitFor(find.textContaining('找不到当前 Windows 安装目录'));
    expect(checks, 2);
    expect(packages, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    marker.writeAsStringSync('0' * 64);
    await show();
    expect(find.textContaining('需要更换运行库'), findsOneWidget);
    await tester.tap(find.text('精简包 · 1.0 MiB'));
    await tester.pumpAndSettle();
    expect(find.text('继续安装'), findsOneWidget);
    expect(find.textContaining(full), findsOneWidget);
  }, skip: !Platform.isWindows);
}
