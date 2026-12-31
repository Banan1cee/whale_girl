import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/platform/windows_host_platform.dart';
import 'package:whale_launcher/platform/host_control.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/ui/pages/diagnostics_page.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'support/themed.dart' show themed;
import 'dart:ui' show Size;
import 'package:whale_launcher/platform/voice_host.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'support/market_fixtures.dart';

class _Voice extends VoiceHost {
  _Voice() : super('build/isolated');
  final actions = <String>[];
  @override
  Future<Map<String, dynamic>> call(String action,
      [Map<String, dynamic> body = const {}]) async {
    actions.add(action);
    return {'ok': true, 'message': 'done'};
  }
}

class _Market extends PluginMarketService {
  _Market(String root) : super(rootDirectory: root);
  final changes = <String>[];
  @override
  Future<List<InstalledPlugin>> listInstalled() async => [
        installedEntry(marketEntry('sample')),
        installedEntry(marketEntry('paper', theme: true, minimum: '4.10.0'))
      ];
  @override
  Future<List<PluginCatalogEntry>> catalog({bool force = false}) async =>
      [marketEntry('future', minimum: '99.0.0')];
  @override
  Future<void> disable(String id, {String? expectedSha256}) async {
    changes.add('disable');
  }

  @override
  Future<void> uninstall(String id, {String? expectedSha256}) async {
    changes.add('uninstall');
  }
}

class _Host extends HostControl {
  _Host() : super('build/isolated');
  bool allowed = true;
  bool? standard = true;
  bool unavailable = false;
  final actions = <String>[];
  @override
  Future<Map<String, dynamic>> load() async {
    if (unavailable) throw StateError('state unavailable');
    return {
      if (standard != null) 'standardUser': standard,
      'remoteProcessLaunch': allowed
    };
  }

  @override
  Future<void> restore() async {}
  @override
  Future<Map<String, dynamic>> update(String key, dynamic value) async {
    actions.add(key);
    return load();
  }

  @override
  Future<void> wakeDisplay() async => actions.add('wake');
  @override
  Future<void> displayOff() async => actions.add('off');
}

class _Process implements Process {
  final done = Completer<int>();
  @override
  int get pid => 4242;
  @override
  Future<int> get exitCode => done.future;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Platform extends LauncherPlatform {
  _Platform([super.rootDirectory = 'build/isolated', Map<String, String>? env])
      : super(hostPlatform: WindowsHostPlatform(), environment: env);
  final _host = _Host();
  final _voice = _Voice();
  @override
  _Host get hostControl => _host;
  @override
  _Voice get voiceHost => _voice;
  final opened = <String>[];
  bool driverOpened = false;
  @override
  Future<void> openPath(String path) async {
    opened.add(path);
  }

  @override
  Future<void> openVoiceDriver() async {
    driverOpened = true;
  }

  @override
  Future<void> restartWechat(int pid) async {
    throw StateError('unexpected real restart');
  }

  final calls = <String>[];
  String memory = 'idle';
  String outcome = 'done';
  Completer<void>? waitForUpgrade;
  late final kernel = _Process();
  @override
  Future<LauncherProcessInfo> startKernel() async {
    calls.add('kernel');
    return LauncherProcessInfo(process: kernel, label: '内核');
  }

  @override
  Future<Map<String, dynamic>> memoryUpgradeStatus() async {
    calls.add('check');
    return {'ok': true, 'status': memory, 'canAuto': memory == 'pending'};
  }

  @override
  Future<Map<String, dynamic>> runAutoMemoryUpgrade() async {
    calls.add('upgrade');
    await waitForUpgrade?.future;
    if (outcome == 'still_pending') return {'ok': true, 'status': 'done'};
    if (outcome == 'done') memory = 'idle';
    return {'ok': outcome == 'done', 'status': outcome};
  }

  final children = <_Process>[];
  bool fail = false;
  @override
  Future<LauncherProcessInfo> startBridge() async {
    if (fail) throw StateError('模拟启动失败');
    final child = _Process();
    children.add(child);
    return LauncherProcessInfo(process: child, label: 'test');
  }
}

class _Api extends LauncherApi {
  _Api([this.folder = '']);
  final String folder;
  @override
  Future<LauncherApiResult> get(String path, {int timeoutSeconds = 10}) async =>
      const LauncherApiResult(ok: true, data: {'features': <Object>[]});
  @override
  Future<LauncherApiResult> post(String path, Object? body,
          {int? timeoutSeconds}) async =>
      LauncherApiResult(ok: true, data: {'dir': folder});
  LauncherRuntimeSnapshot state =
      const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: true);
  @override
  Future<LauncherRuntimeSnapshot> status() async => state;
}

void main() {
  late _Platform env;
  late LauncherAppController c;
  setUp(() {
    env = _Platform();
    c = LauncherAppController(platform: env, api: _Api());
    c.snapshot = const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: true);
  });
  tearDown(() => c.dispose());
  test('saved host preferences cannot supply a missing native privilege',
      () async {
    final root = await Directory.systemTemp.createTemp('wg-host-');
    addTearDown(() => root.delete(recursive: true));
    final host = HostControl(root.path);
    final file = File(host.path);
    await file.parent.create(recursive: true);
    await file.writeAsString('{"standardUser":true,"displayControl":true}');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(HostControl.channel, (_) async => {});
    addTearDown(
        () => messenger.setMockMethodCallHandler(HostControl.channel, null));
    final loaded = await host.load();
    expect(loaded['standardUser'], isNot(true));
    expect(loaded['displayControl'], isTrue);
  });
  test('administrator and unknown privilege skip phone control at startup',
      () async {
    for (final state in [false, null, true]) {
      final root = await Directory.systemTemp.createTemp('wg-privilege-');
      addTearDown(() => root.delete(recursive: true));
      final platform = _Platform(root.path);
      platform.hostControl.standard = state;
      platform.hostControl.unavailable = state == true;
      final app = LauncherAppController(platform: platform, api: _Api());
      try {
        await app.initialize();
        expect(app.phoneControlReady, isFalse);
        expect(app.logs.join(), contains('普通用户'));
      } finally {
        app.dispose();
      }
    }
  });
  test('首窗空闲时次窗不抢启动权，首窗退出后次窗可以接管', () async {
    final root = await Directory.systemTemp.createTemp('wg-two-launchers-');
    addTearDown(() => root.delete(recursive: true));
    final sandbox = {'LOCALAPPDATA': root.path};
    final other = _Platform(root.path, sandbox);
    final first = LauncherAppController(
        platform: _Platform(root.path, sandbox), api: _Api());
    final second = LauncherAppController(
        platform: other, api: _Api()..state = const LauncherRuntimeSnapshot());
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    await first.initialize();
    await second.initialize();
    expect(first.phoneControlReady, isTrue);
    expect(second.phoneControlReady, isFalse);
    other.kernel.done.complete(1);
    await second.startAll();
    expect(other.calls, isEmpty);
    expect(second.statusText, contains('原窗口'));
    await first.shutdownForExit();
    expect(first.phoneControlReady, isFalse);
    await second.startAll();
    expect(second.phoneControlReady, isTrue);
    expect(other.calls, ['check', 'kernel']);
    await second.shutdownForExit();
  }, skip: !Platform.isWindows);
  test('phone actions require confirmed standard privileges on every call',
      () async {
    final host = env.hostControl;
    expect((await c.handlePhoneAction('host-state', {}))['ok'], isTrue);
    for (final state in [false, null, true]) {
      host.standard = state;
      host.unavailable = state == true;
      for (final action in [
        'host-state',
        'host-keep-awake',
        'host-wake-display',
        'host-display-off',
        'host-config',
        'configuration-read',
        'configuration-save',
        'diagnostics',
        'kernel-request',
        'appearance-read',
        'voice-install-driver',
        'start',
        'restart-bridge',
        'stop'
      ]) {
        final result = await c.handlePhoneAction(action, {'autoStart': true});
        expect(result['ok'], isFalse, reason: action);
        expect(result['error'], contains('普通用户'), reason: action);
      }
    }
    expect(host.actions, isEmpty);
    expect(env.calls, isEmpty);
    expect(env.driverOpened, isFalse);
    expect(env.voiceHost.actions, isEmpty);
    host.unavailable = false;
    expect(
        (await c.handlePhoneAction('host-config', {'autoStart': true}))['ok'],
        isTrue);
    expect(host.actions, ['autoStart']);
  });
  test('start and stop leave an existing external kernel running', () async {
    final api = LauncherApi(client: MockClient((request) async {
      expect(request.method, 'GET');
      expect(request.url.path, '/api/status');
      return http.Response('{"ok":true,"bridge":{"online":true}}', 200);
    }));
    final app = LauncherAppController(platform: env, api: api);
    addTearDown(app.dispose);

    await app.refreshStatus();
    expect(app.snapshot.externalNode, isTrue);
    expect(app.snapshot.ownedNode, isFalse);

    await app.startAll();
    expect(app.statusText, contains('检测到外部内核'));
    expect(env.children, isEmpty);

    await app.stopAll();
    expect(app.snapshot.nodeReady, isTrue);
    expect(app.snapshot.externalNode, isTrue);
    expect(app.snapshot.ownedNode, isFalse);
    expect(app.statusText, contains('外部内核仍在运行'));
  });
  void offline() {
    (c.api as _Api).state = c.snapshot = const LauncherRuntimeSnapshot();
  }

  testWidgets('4.3.1 old memory is upgraded once before kernel and bridge',
      (tester) async {
    offline();
    env.memory = 'pending';
    final task = c.startAll();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 950));
    expect(env.calls, ['check', 'upgrade', 'check', 'kernel']);
    expect(env.children, isEmpty);
    (c.api as _Api).state = const LauncherRuntimeSnapshot(
      nodeUp: true,
      nodeReady: true,
      kernelPid: 4242,
    );
    await tester.pump(const Duration(seconds: 1));
    expect(c.isBusy, false);
    await task;
    expect(env.children, hasLength(1));
    env.children.single.done.complete(2);
    env.kernel.done.complete(0);
    await tester.pump();
  });
  testWidgets(
      'current memory skips conversion and early kernel exit never launches bridge',
      (tester) async {
    offline();
    final task = c.startAll();
    await tester.pump();
    expect(env.calls, ['check', 'kernel']);
    env.kernel.done.complete(1);
    await tester.pump(const Duration(seconds: 1));
    expect(c.isBusy, false);
    await task;
    expect(env.children, isEmpty);
    expect(c.statusText, contains('内核启动失败'));
  });
  for (final state in [
    'future',
    'invalid',
    'busy',
    'backup_failed',
    'still_pending'
  ]) {
    testWidgets('startup stops safely on memory state $state', (tester) async {
      offline();
      env.memory = {'busy', 'backup_failed', 'still_pending'}.contains(state)
          ? 'pending'
          : state;
      env.outcome = state;
      final task = c.startAll();
      await tester.pump();
      expect(c.isBusy, false);
      await task;
      expect(env.calls, isNot(contains('kernel')));
      expect(env.children, isEmpty);
      expect(c.statusText, contains('记忆'));
      if (state == 'future' || state == 'invalid') expect(env.calls, ['check']);
    });
  }
  testWidgets('external kernel is attached without offline conversion',
      (tester) async {
    await c.refreshStatus();
    expect(c.snapshot.externalNode, true);
    await c.startAll();
    expect(env.calls, isEmpty);
    expect(env.children, hasLength(1));
    env.children.single.done.complete(2);
    await tester.pump();
  });

  testWidgets('shutdown during conversion cannot start the kernel',
      (tester) async {
    offline();
    env.memory = 'pending';
    env.waitForUpgrade = Completer<void>();
    final task = c.startAll();
    await tester.pump();
    expect(env.calls, ['check', 'upgrade']);
    c.shutdownForExit();
    env.waitForUpgrade!.complete();
    await tester.pump();
    expect(env.calls, isNot(contains('kernel')));
    await task;
  });

  testWidgets('exit 7 reconnects and repeated crashes stop', (tester) async {
    await c.restartBridge();
    for (final code in [7, -1, 7, 7]) {
      env.children.last.done.complete(code);
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
    }
    expect(env.children, hasLength(4));
    expect(c.bridgeOwned, false);
    expect(c.statusText, contains('已停止自动'));
  });
  testWidgets('manual stop cancels pending restart', (tester) async {
    await c.restartBridge();
    env.children.single.done.complete(7);
    await tester.pump();
    await c.stopAll();
    await tester.pump(const Duration(seconds: 5));
    expect(env.children, hasLength(1));
  });
  testWidgets('configuration failure does not loop', (tester) async {
    await c.restartBridge();
    env.children.single.done.complete(2);
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(env.children, hasLength(1));
    expect(c.statusText, contains('退出'));
  });
  test('phone reports failed bridge even if kernel is ready', () async {
    env.fail = true;
    final result = await c.handlePhoneAction('restart-bridge', {});
    expect(result['ok'], false);
    expect(result['error'], contains('模拟启动失败'));
  });
  test('phone features and confirmation gates', () async {
    final appearance = await c.handlePhoneAction('appearance-read', {});
    expect(appearance['dark'], true);
    for (final action in [
      'voice-install-driver',
      'voice-test',
      'appearance-save',
      'moments-open-pictures',
      'restart-wechat'
    ]) {
      final result = await c.handlePhoneAction(action, {});
      expect(result['ok'], false, reason: action);
      expect(result['error'], isNot('未知操作'), reason: action);
    }
    env.hostControl.allowed = false;
    expect((await c.handlePhoneAction('restart-wechat', {}))['error'],
        contains('普通用户'));
  });
  test('the remote file market cannot switch off or remove an active theme',
      () async {
    final root = await Directory.systemTemp.createTemp('wg-phone-themes-');
    addTearDown(() => root.delete(recursive: true));
    final market = _Market(root.path);
    final app = LauncherAppController(
        platform: _Platform(root.path),
        pluginMarket: market,
        api: _Api(root.path),
        initialVersion: '4.10.0');
    addTearDown(app.dispose);
    app.activeThemePluginId = 'paper';
    for (final action in ['market-enabled', 'market-remove']) {
      final result = await app.handlePhoneAction(
          action, {'id': 'paper', 'enabled': false, 'confirm': true});
      expect(result['ok'], isFalse);
      expect(result['error'], contains('外观与主题'));
    }
    expect(market.changes, isEmpty);
    expect(app.activeThemePluginId, 'paper');
    app.activeThemePluginId = '';
    final removed = await app
        .handlePhoneAction('market-remove', {'id': 'paper', 'confirm': true});
    expect(removed['ok'], isTrue);
    expect(market.changes, ['uninstall']);
  });

  test('all 18 phone commands reach their handlers without invoking Windows',
      () async {
    final root = await Directory.systemTemp.createTemp('wg-phone-');
    addTearDown(() => root.delete(recursive: true));
    final platform = _Platform(root.path);
    final app = LauncherAppController(
        platform: platform,
        api: _Api(root.absolute.path),
        pluginMarket: _Market(root.path),
        initialVersion: '4.4.0');
    addTearDown(app.dispose);
    app.snapshot = const LauncherRuntimeSnapshot(
        nodeUp: true, nodeReady: true, bridgeOnline: true);
    for (final action in [
      'voice-read',
      'voice-toggle',
      'voice-save',
      'voice-check-key',
      'voice-catalog',
      'voice-test',
      'voice-test-status',
      'voice-install-driver',
      'sticker-open',
      'sticker-open-collected',
      'moments-open-pictures',
      'appearance-read',
      'appearance-save',
      'market-read',
      'market-install',
      'market-enabled',
      'market-remove',
      'restart-wechat'
    ]) {
      final response = await app.handlePhoneAction(action, {
        'setting': 'halo',
        'enabled': false,
        'emotion': 'cute',
        'confirm': true,
        'id': 'sample'
      });
      expect(response['error'], isNot('未知操作'), reason: action);
      if (action == 'market-install' || action == 'restart-wechat') {
        expect(response['ok'], false, reason: action);
      } else {
        expect(response['ok'], true, reason: '$action $response');
      }
      if (action == 'market-read') {
        expect(response['items'].first['installed'], isTrue);
        expect(response['items'].last['canInstall'], isFalse);
      }
    }
    expect(platform.opened, hasLength(3));
    expect(platform.driverOpened, isTrue);
    expect(
        platform.voiceHost.actions,
        containsAll([
          'voice-read',
          'voice-toggle',
          'voice-save',
          'voice-check-key',
          'voice-catalog',
          'test'
        ]));
    expect(app.config.textHalo, false);
    expect((app.pluginMarket as _Market).changes, ['disable', 'uninstall']);
  });
  testWidgets('phone does not report success for an immediate exit',
      (tester) async {
    final request = c.handlePhoneAction('restart-bridge', {});
    await tester.pump();
    env.children.single.done.complete(2);
    await tester.pump(const Duration(seconds: 2));
    expect((await request)['ok'], false);
  });
  testWidgets('shutdown invalidates an already queued bridge recovery',
      (tester) async {
    await c.restartBridge();
    env.children.single.done.complete(7);
    await tester.pump();
    c.shutdownForExit();
    await tester.pump(const Duration(seconds: 5));
    expect(env.children, hasLength(1));
  });
  testWidgets('offline key is unknown', (tester) async {
    tester.view.physicalSize = const Size(1900, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    c.snapshot = const LauncherRuntimeSnapshot();
    await tester.pumpWidget(themed(DiagnosticsPage(controller: c)));
    expect(find.text('当前模型不需要 Key'), findsNothing);
    expect(find.text('等待内核返回模型配置'), findsOneWidget);
  });
}
