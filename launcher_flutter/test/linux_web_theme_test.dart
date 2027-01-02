import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/theme/theme_page_fields.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/platform/linux_host_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Linux 网页主题不能直接授权自动发送或写入 Windows 专用设置', () {
    for (final key in [
      'wechat.linuxSendEnabled',
      'wechat.bgSend.charMode',
      'wechat.bgSend.charGapMs'
    ]) {
      expect(
          ThemePageField.validate('bridge.delivery', {key: true}, linux: true),
          isNull);
    }
    expect(
        ThemePageField.validate(
            'bridge.delivery', {'wechat.bgSend.charGapMs': 25},
            linux: true),
        isNull);
    expect(
        ThemePageField.validate(
            'bridge.delivery', {'wechat.bgSend.charGapMs': 25}),
        isNotNull);
    expect(
        ThemePageField.validate(
            'bridge.delivery', {'wechat.bgSend.verify': false},
            linux: true),
        isNotNull);
  });
  test('Linux 内置玻璃构成使用随包内核版本，外部 Windows 专用包仍被拒绝', () async {
    final root = await Directory.systemTemp.createTemp('whale-linux-theme-');
    addTearDown(() => root.delete(recursive: true));
    File('${root.path}/package.json').writeAsStringSync(jsonEncode({
      'platform': 'linux',
      'version': '0.1.0',
      'coreVersion': '4.10.0',
    }));
    LauncherAppController controller(String backend) {
      final c = LauncherAppController(
        initialVersion: '0.1.0',
        platform: LauncherPlatform(root.path,
            hostPlatform: LinuxHostPlatform(),
            environment: {
              'WHALE_DATA_HOME': '${root.path}/data',
              'WHALE_LINUX_WEBVIEW': backend,
            }),
      );
      addTearDown(c.dispose);
      return c;
    }

    final c = controller('webkitgtk');
    expect(c.version, '0.1.0');
    expect(c.pluginHostVersion, '4.10.0');
    final theme = await c.bundledThemes.load('whalehaus', c.pluginHostVersion);
    expect(theme.package.embedsFeatures, isTrue);
    expect(utf8.decode(theme.resources['ui/runtime.js']!),
        isNot(contains('UIA 自检')));
    expect(utf8.decode(theme.resources['ui/pages/bridge.js']!),
        contains('自动发送权限'));
    expect(
        utf8.decode(theme.resources['ui/pages/voice.js']!), contains('独立录音通道'));
    expect(theme.package.requiresWebView2, isFalse);
    c.validateThemeCompatibility(theme.package);
    final imported = LauncherThemePackage.parse(
      File('examples/whalehaus/theme.json').readAsBytesSync(),
      allowExecutable: true,
    );
    expect(() => c.validateThemeCompatibility(imported),
        throwsA(isA<LauncherThemeException>()));
    for (final blocked in [
      '0',
      'missing-runtime',
      'missing-sandbox',
      'blocked-sandbox'
    ]) {
      expect(
          () => controller(blocked).validateThemeCompatibility(theme.package),
          throwsA(isA<LauncherThemeException>()));
    }
    await LauncherThemeStore(c.platform.dataDirectory)
        .save(theme.package, pluginId: theme.package.id);
    final restarted = controller('webkitgtk');
    await restarted.restoreThemeSelection();
    expect(restarted.activeExecutableTheme?.package.id, 'whalehaus');
  });
}
