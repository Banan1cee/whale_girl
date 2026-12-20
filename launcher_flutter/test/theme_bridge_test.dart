import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/theme/theme_bridge.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

void main() {
  late LauncherAppController host;
  late ThemeBridge bridge;
  late bool active;
  LauncherPage? selected;
  setUp(() {
    active = true;
    selected = null;
    host = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path));
    bridge = ThemeBridge(host,
        isActive: () => active, openNative: (page) => selected = page);
  });
  tearDown(() {
    bridge.dispose();
    host.dispose();
  });
  Map<String, Object?> call(String method,
          [Map<String, Object?> params = const {}]) =>
      bridge.call({'method': method, 'params': params});

  test('status exposes only the approved projection', () {
    host.snapshot = const LauncherRuntimeSnapshot(
        nodeUp: true,
        nodeReady: true,
        verifiedWechatAccount: 'private-account',
        wechatWindow: 'private-window');
    final result = call('runtime.getStatus')['result'] as Map;
    expect(result['running'], true);
    expect(result.keys.toSet(), {
      'running',
      'ready',
      'bridgeConnected',
      'wechatConnected',
      'uptimeSeconds',
      'busy'
    });
    expect(result.toString(), isNot(contains('private')));
  });
  test('unrecognized and write operations are denied', () {
    for (final method in [
      'runtime.start',
      'settings.get',
      'settings.update',
      'process.exec'
    ]) {
      expect(call(method)['error'], {'code': 'METHOD_NOT_ALLOWED'});
    }
  });
  test('native navigation accepts known routes only', () {
    expect(call('navigation.openNative', {'page': 'settings'})['ok'], true);
    expect(selected, LauncherPage.settings);
    expect(call('navigation.openNative', {'page': '../secret'})['ok'], false);
    expect(call('navigation.openNative', {'page': 'status', 'extra': 1})['ok'],
        false);
  });
  test('stale and disposed themes cannot call the host', () {
    active = false;
    expect(call('app.getInfo')['error'], {'code': 'THEME_INACTIVE'});
    active = true;
    bridge.dispose();
    expect(call('app.getInfo')['error'], {'code': 'THEME_INACTIVE'});
  });
  test('malformed requests fail without throwing', () {
    for (final input in <Object?>[
      null,
      <Object?>[],
      'text',
      {'method': 'app.getInfo'},
      {'method': 'app.getInfo', 'params': <String, Object?>{}, 'extra': true}
    ]) {
      expect(bridge.call(input)['error'], {'code': 'INVALID_REQUEST'});
    }
    expect(call('runtime.getStatus', {'extra': 1})['ok'], false);
  });
}
