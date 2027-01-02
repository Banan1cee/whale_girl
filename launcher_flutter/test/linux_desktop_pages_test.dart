import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/platform/linux_host_platform.dart';
import 'package:whale_launcher/platform/voice_host.dart';
import 'package:whale_launcher/ui/pages/bridge_page.dart';
import 'package:whale_launcher/ui/pages/diagnostics_page.dart';
import 'package:whale_launcher/ui/pages/moments_page.dart';
import 'package:whale_launcher/ui/pages/voice_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

class _DesktopApi extends LauncherApi {
  String mode = 'offline';
  late final delayed = Completer<LauncherApiResult>();
  bool loadingContacts = false;
  late final contactResponse = Completer<LauncherApiResult>();
  @override
  Future<LauncherRuntimeSnapshot> status() async =>
      const LauncherRuntimeSnapshot(
          nodeUp: true, nodeReady: true, bridgeOnline: true, kernelPid: 13);
  @override
  Future<LauncherApiResult> get(String path, {int timeoutSeconds = 10}) async {
    if (path == '/api/wechat/contacts') {
      loadingContacts = true;
      return contactResponse.future;
    }
    if (path == '/api/moments/comments/snapshot') {
      if (mode == 'delayed') return delayed.future;
      if (mode == 'offline') {
        throw const LauncherApiException('内核没有运行', code: 'refused');
      }
      if (mode == 'error') {
        throw const LauncherApiException('身份校验失败', code: 'endpoint');
      }
      return LauncherApiResult(ok: true, data: {
        'account': mode == 'waiting'
            ? ''
            : (mode == 'other' ? 'other-account' : 'test-account'),
        'error': mode == 'waiting' ? '请先启动桥接并确认微信账号' : '',
        'settings': <String, dynamic>{
          if (mode == 'ready') ...{'interval': 32, 'prompt': 'first-only'},
        },
      });
    }
    return LauncherApiResult(ok: true, data: {
      'ok': true,
      'settings': <String, dynamic>{},
      'config': <String, dynamic>{
        'wechat': {'linuxSendEnabled': mode == 'recover'}
      },
      'accounts': <dynamic>[],
      'items': <dynamic>[],
    });
  }
}

class _NoWindowsAudio extends VoiceHost {
  _NoWindowsAudio() : super('');
  int attempts = 0;
  @override
  bool get supported => false;
  @override
  Future<Map<String, dynamic>> call(String action,
      [Map<String, dynamic> body = const {}]) async {
    attempts++;
    throw UnsupportedError('Windows-only');
  }
}

class _DesktopPlatform extends LauncherPlatform {
  _DesktopPlatform() : super('', hostPlatform: LinuxHostPlatform());
  int epoch = 44, kernel = 13;
  bool recovered = false, manual = false;
  bool authorized = true;
  final resumes = <Map<String, int>>[];
  @override
  Future<Map<String, dynamic>> linuxRuntimeStatus() async => {
        'components': {
          'kernel': {'pid': kernel, 'running': true},
          'bridge': {'pid': 21, 'state': 'running', 'running': true},
        },
        'control': {
          'owner': manual ? 'console' : '',
          'sendEnabled': authorized,
          'epoch': epoch,
          'recoveryRequired': !recovered,
          'autoAllowed': recovered,
        },
      };

  @override
  Future<void> recoverLinuxControl(Map<String, int> expected) async {
    resumes.add(expected);
    recovered = true;
  }

  int checks = 0;
  final _audio = _NoWindowsAudio();
  @override
  _NoWindowsAudio get voiceHost => _audio;

  @override
  Future<Map<String, dynamic>> inspectLinuxDesktop(int wechatPid) async => {
        'desktopChecks': await linuxDesktopChecks(),
        'nodeVersion': 'v24.24.0',
        'accessibility': wechatPid == 0 ? 'application_missing' : 'unconfirmed'
      };

  @override
  Future<Map<String, bool>> linuxDesktopChecks() async {
    checks++;
    return {
      'display': true,
      'dbus': true,
      'atspi': true,
      'wechat': false,
      'node': true,
      'runtime': false,
      'pactl': false,
      'paplay': true,
      'ffprobe': true,
      'unexpected-private-field': true,
    };
  }
}

void main() {
  late _DesktopPlatform platform;
  late LauncherAppController c;
  late _DesktopApi api;
  setUp(() {
    platform = _DesktopPlatform();
    api = _DesktopApi();
    c = LauncherAppController(platform: platform, api: api);
    addTearDown(c.dispose);
  });

  Future<void> show(WidgetTester t, Widget page) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1440, 1600);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    await t.pumpWidget(LauncherTheme(
      colors: LauncherColors.dark(),
      config: const LauncherUiConfig(),
      child: MaterialApp(home: Scaffold(body: page)),
    ));
    await t.pumpAndSettle();
  }

  testWidgets('Linux 评论助手缺少账号时等待，刷新后能恢复且不吞掉鉴权错误', (t) async {
    await show(t, MomentsPage(controller: c));
    expect(find.textContaining('请先启动内核并登录微信'), findsOneWidget);
    expect(find.textContaining('今日已评论'), findsNothing);
    void checkControls(bool enabled) {
      final checkbox = t.widget<LauncherCheckbox>(find.ancestor(
          of: find.text('启用评论助手'), matching: find.byType(LauncherCheckbox)));
      expect(checkbox.enabled, enabled);
      expect(checkbox.onChanged, enabled ? isNotNull : isNull);
      final check = t.widget<LauncherButton>(find.ancestor(
          of: find.text('立即检查新评论'), matching: find.byType(LauncherButton)));
      expect(check.onPressed, enabled ? isNotNull : isNull);
    }

    checkControls(false);
    for (final mode in ['waiting', 'error', 'ready', 'delayed', 'waiting']) {
      api.mode = mode;
      await t.tap(find.byTooltip('刷新评论助手'));
      await t.pumpAndSettle();
      if (mode == 'delayed') continue;
      checkControls(mode == 'ready');
      if (mode == 'error') {
        expect(find.textContaining('身份校验失败'), findsOneWidget);
      } else {
        expect(find.textContaining('最近后台错误'), findsNothing);
      }
    }
    // 已注销后才到的上一轮请求，不能恢复旧账号或其控件写权限。
    api.delayed.complete(LauncherApiResult(ok: true, data: {
      'account': 'earlier-session',
      'settings': <String, dynamic>{'prompt': 'earlier-prompt'}
    }));
    await t.pumpAndSettle();
    checkControls(false);
    expect(find.textContaining('earlier-session'), findsNothing);
    await t.ensureVisible(find.text('自动回复设置与白名单'));
    await t.tap(find.text('自动回复设置与白名单'));
    await t.pumpAndSettle();
    final interval = find.descendant(
        of: find.byKey(const ValueKey('comment-interval')),
        matching: find.byType(TextField));
    expect(t.widget<TextField>(interval).enabled, isFalse);
    expect(t.widget<TextField>(interval).controller?.text, '15');
    for (final value in ['10', '20', '08:00', '23:00']) {
      expect(
          t.widgetList<LauncherField>(find.byType(LauncherField)).where(
              (field) => !field.enabled && field.controller?.text == value),
          isNotEmpty);
    }
    expect(find.text('first-only'), findsNothing);
    expect(find.text('earlier-prompt'), findsNothing);
  });

  testWidgets('Linux 切换账号不串用评论白名单草稿，回到原账号仍能继续编辑', (t) async {
    api.mode = 'ready';
    await show(t, MomentsPage(controller: c));
    Future<void> expand() async {
      final title = find.text('自动回复设置与白名单');
      await t.ensureVisible(title);
      await t.tap(title);
      await t.pumpAndSettle();
    }

    Future<void> refresh(String mode) async {
      api.mode = mode;
      final button = find.byTooltip('刷新评论助手');
      await t.ensureVisible(button);
      await t.tap(button);
      await t.pumpAndSettle();
      await expand();
    }

    LauncherField editor(String label) => t
        .widgetList<LauncherField>(find.byType(LauncherField))
        .singleWhere((field) => field.label == label);
    await expand();
    expect(find.text('first-only'), findsOneWidget);
    editor('微信 ID').controller!.text = 'draft-contact';
    editor('显示名称').controller!.text = 'draft-name';
    await t.pump();
    await refresh('other');
    expect(editor('微信 ID').controller!.text, isEmpty);
    expect(editor('显示名称').controller!.text, isEmpty);
    expect(find.text('first-only'), findsNothing);
    await refresh('ready');
    expect(editor('微信 ID').controller!.text, 'draft-contact');
    expect(editor('显示名称').controller!.text, 'draft-name');
  });

  testWidgets('Linux 换号后不打开旧账号的联系人列表', (t) async {
    api.mode = 'ready';
    await show(t, MomentsPage(controller: c));
    Future<void> tap(Finder finder) async {
      await t.ensureVisible(finder);
      await t.tap(finder);
      await t.pumpAndSettle();
    }

    await tap(find.text('自动回复设置与白名单'));
    await tap(find.text('搜索并选择联系人'));
    expect(api.loadingContacts, isTrue);
    api.mode = 'other';
    await tap(find.byTooltip('刷新评论助手'));
    api.contactResponse.complete(LauncherApiResult(ok: true, data: {
      'contacts': [
        {'id': 'first-contact', 'name': 'first-name'}
      ],
    }));
    await t.pumpAndSettle();
    expect(find.textContaining('读取联系人失败'), findsNothing);
    expect(find.text('选择白名单联系人'), findsNothing);
    expect(find.text('first-name'), findsNothing);
  });

  testWidgets('Linux 桥接使用共享兼容设置、专用发送许可和 AT-SPI 提示', (t) async {
    c.linuxBridgeHint = '请安装 Linux 微信并登录';
    await show(t, BridgePage(controller: c));
    expect(find.textContaining('微信 4.2+'), findsNothing);
    expect(find.text('文字发送方式'), findsOneWidget);
    expect(find.text('允许 Linux 自动发送'), findsOneWidget);
    expect(find.text('双开守卫'), findsOneWidget);
    expect(find.text('启用拍一拍'), findsOneWidget);
    expect(find.text('发送后回读确认'), findsOneWidget);
    expect(find.text('微信最小化时允许恢复窗口'), findsOneWidget);
    expect(find.text('过滤无法编码字符'), findsOneWidget);
    expect(find.text('保存兼容选项'), findsOneWidget);
    expect(find.textContaining('打字间隔'), findsNothing);
    expect(find.textContaining('AT-SPI'), findsWidgets);
    expect(find.textContaining('请安装 Linux 微信并登录'), findsOneWidget);
    expect(find.text('手动绑定账号'), findsOneWidget);
    expect(find.text('打开桥接数据'), findsOneWidget);
    await t.tap(find.text('允许 Linux 自动发送'));
    await t.pumpAndSettle();
    expect(find.text('确认允许发送'), findsOneWidget);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
  });

  testWidgets('Linux 人工接管或内核不匹配时不允许恢复自动发送', (t) async {
    api.mode = 'recover';
    platform.manual = true;
    await c.refreshStatus();
    await show(t, BridgePage(controller: c));
    expect(find.text('微信正在由人工接管，自动操作已暂停。'), findsOneWidget);
    expect(find.text('检查并恢复自动发送'), findsNothing);
    platform.manual = false;
    platform.authorized = false;
    await c.refreshStatus();
    await show(t, BridgePage(controller: c));
    expect(find.text('检查并恢复自动发送'), findsNothing);
    platform.authorized = true;
    platform.kernel++;
    await c.refreshStatus();
    await show(t, BridgePage(controller: c));
    expect(find.text('检查并恢复自动发送'), findsNothing);
    expect(platform.resumes, isEmpty);
  });

  testWidgets('Linux 恢复前给用户时间切回微信，倒计时可取消且旧确认失效', (t) async {
    api.mode = 'recover';
    await c.refreshStatus();
    await show(t, BridgePage(controller: c));
    Future<void> begin() async {
      await t.tap(find.text('检查并恢复自动发送'));
      await t.pumpAndSettle();
      await t.tap(find.text('开始倒计时'));
      await t.pump(const Duration(milliseconds: 400));
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('取消恢复'), findsOneWidget);
    }

    await begin();
    await t.tap(find.text('取消恢复'));
    await t.pump(const Duration(seconds: 6));
    expect(platform.resumes, isEmpty);
    await begin();
    platform.epoch++;
    await c.refreshStatus();
    await t.pump(const Duration(seconds: 6));
    expect(platform.resumes, isEmpty);
    await begin();
    await t.pump(const Duration(seconds: 3));
    expect(platform.resumes, isEmpty);
    await t.pump(const Duration(seconds: 3));
    await t.pumpAndSettle();
    expect(platform.resumes, [
      {'kernelPid': 13, 'bridgePid': 21, 'epoch': 45}
    ]);
    expect(c.linuxBridgeHint, '微信桥接已连接，自动发送已授权。');
    platform.manual = true;
    await c.refreshStatus();
    await t.pumpAndSettle();
    expect(find.textContaining('已恢复自动操作'), findsNothing);
    expect(c.linuxBridgeHint, contains('人工接管'));
    expect(find.text('检查并恢复自动发送'), findsNothing);
  });

  testWidgets('Linux 语音页检查实际所需的音频工具，不调用 Windows 适配器', (t) async {
    await show(t, VoicePage(controller: c));
    expect(platform.voiceHost.attempts, 0);
    expect(platform.checks, 1);
    for (final name in ['pactl', 'paplay', 'ffprobe']) {
      expect(find.textContaining(name), findsWidgets);
    }
    expect(find.textContaining('pulseaudio-utils'), findsOneWidget);
    expect(find.textContaining('Unsupported'), findsNothing);
    expect(find.textContaining('unexpected-private-field'), findsNothing);
    expect(find.textContaining('启用语音发送'), findsNothing);
    await t.tap(find.text('重新检测'));
    await t.pumpAndSettle();
    expect(platform.checks, 2);
  });

  testWidgets('Linux 诊断可离线自检，重置须先明确确认', (t) async {
    await show(t, DiagnosticsPage(controller: c));
    expect(find.textContaining('linux-kernel.log'), findsWidgets);
    expect(find.textContaining('wechat-linux-bridge.log'), findsWidgets);
    expect(find.textContaining('launcher.log'), findsNothing);
    expect(find.text('UIA 自检'), findsNothing);
    expect(find.textContaining('系统 PATH'), findsOneWidget);
    expect(find.text('重置全部'), findsOneWidget);
    await t.tap(find.text('重置全部'));
    await t.pumpAndSettle();
    expect(find.textContaining('私有备份目录'), findsOneWidget);
    await t.tap(find.text('继续'));
    await t.pumpAndSettle();
    expect(find.text('最后确认'), findsOneWidget);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    await t.tap(find.text('Linux 环境自检'));
    await t.pumpAndSettle();
    expect(platform.checks, 1);
    expect(find.textContaining('D-Bus'), findsWidgets);
    expect(find.textContaining('v24.24.0'), findsOneWidget);
    expect(find.textContaining('未找到微信主窗口'), findsOneWidget);
    expect(find.textContaining('AT-SPI'), findsWidgets);
    expect(find.textContaining('未检测到 Linux 微信'), findsOneWidget);
    expect(find.textContaining('unexpected-private-field'), findsNothing);
  });
}
