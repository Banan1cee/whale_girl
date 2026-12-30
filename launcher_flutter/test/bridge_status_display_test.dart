import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/bridge_status.dart';
import 'package:whale_launcher/ui/pages/diagnostics_page.dart';

import 'support/themed.dart';

class _Platform extends LauncherPlatform {
  _Platform({this.windows = true}) : super('build/bridge-status-fixture');
  final bool windows;
  @override
  bool get isWindows => windows;
  @override
  bool get isLinux => !windows;
  @override
  bool get bridgeSupported => true;
  @override
  Future<Map<String, String>> readProcessIntegrity(int kernelPid) async =>
      const {};
}

LauncherRuntimeSnapshot _read(Map<String, dynamic> bridge) =>
    LauncherRuntimeSnapshot.fromJson({
      'ok': true,
      'gateways': [
        {
          'platform': 'wechat',
          'bridge': {'online': true, ...bridge}
        },
      ],
    });

Future<void> _diagnostics(WidgetTester tester, Map<String, dynamic> bridge,
    {bool windows = true}) async {
  final controller =
      LauncherAppController(platform: _Platform(windows: windows))
        ..snapshot = _read(bridge).copyWith(ownedNode: true);
  addTearDown(controller.dispose);
  await tester.pumpWidget(themed(DiagnosticsPage(controller: controller)));
  await tester.pump();
}

void main() {
  test('过期、未确认或无效的微信进程号不能交给自检', () {
    for (final change in <Map<String, dynamic>>[
      {'online': false},
      {'accountOk': false},
      {'accountOk': null},
      {'accountOk': 'true'},
      {'accountStale': true},
      {'wechatPid': 4.2},
      {'wechatPid': -1},
      {'wechatPid': 0x80000000},
    ]) {
      final snap = _read({'wechatPid': 17, 'accountOk': true, ...change});
      expect(snap.bridgeWechatPid, 0, reason: change.toString());
    }
    expect(_read({'wechatPid': 17, 'accountOk': true}).bridgeWechatPid, 17);
    expect(_read({'wechatPid': 17}).bridgeWechatPid, 0);
  });

  test('离线和冲突报告均不能把缓存的 UIA 误报为正常', () {
    final offline = _read({
      'online': false,
      'uia': true,
      'listener': true,
      'window': 'stale',
    });
    expect(offline.bridgeUia, isFalse);
    expect(offline.bridgeListener, isFalse);
    expect(offline.wechatWindow, isEmpty);
    for (final state in ['timeout', 'checking', 'private-text']) {
      expect(_read({'uia': true, 'uiaState': state}).bridgeUia, isFalse);
    }
    expect(_read({'uia': true}).bridgeUia, isTrue);
  });

  testWidgets('失联显示上次心跳，不能再说从未上报', (tester) async {
    await _diagnostics(tester, {'online': false, 'lastSeenSec': 63});
    expect(find.textContaining('上次心跳 63 秒前'), findsOneWidget);
    expect(find.textContaining('还没有桥接心跳'), findsNothing);
    expect(find.textContaining('UIA 未就绪'), findsNothing);
  });

  testWidgets('待探测、已停止的监听线程和账号确认分别显示', (tester) async {
    await _diagnostics(tester, {
      'uia': null,
      'uiaState': 'checking',
      'listener': false,
      'accountOk': false,
    });
    expect(find.textContaining('UIA 检查中'), findsOneWidget);
    expect(find.textContaining('监听已停止'), findsOneWidget);
    expect(find.textContaining('请打开所选账号的主窗口'), findsOneWidget);
  });

  testWidgets('低完整性且微信权限未知时不猜微信未开或要求提权', (tester) async {
    final report = <String, dynamic>{
      'uia': false,
      'uiaState': 'not_ready',
      'bridgeIntegrity': 'low',
      'wechatIntegrity': 'unknown',
      'accountOk': false,
      'listener': true,
    };
    await _diagnostics(tester, report);
    expect(find.textContaining('桥接以低完整性运行，请在正常的 Windows 桌面会话中重新启动鲸鲸'),
        findsOneWidget);
    expect(find.textContaining('微信 未知'), findsOneWidget);
    expect(find.textContaining('请打开'), findsNothing);
    expect(find.textContaining('管理员'), findsNothing);
    expect(_read(report).bridgeSummary(windows: true), contains('低完整性'));
    expect(_read(report).bridgeSummary(windows: true), contains('监听中'));
  });

  testWidgets('权限不匹配提示普通权限恢复，避免暴露账号和窗口', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1300, 1000);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await _diagnostics(tester, {
      'uia': false,
      'uiaState': 'permission_mismatch',
      'bridgeIntegrity': 'medium',
      'wechatIntegrity': 'high',
      'wechatPid': 17,
      'accountOk': true,
      'accountNick': 'private-nick',
      'window': 'private-window',
    });
    expect(find.textContaining('权限不匹配'), findsOneWidget);
    expect(find.textContaining('普通权限'), findsOneWidget);
    expect(find.textContaining('桥接 中 · 微信 高'), findsOneWidget);
    expect(find.textContaining('private-'), findsNothing);
    expect(find.textContaining('监听已停止'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('状态摘要区分待命和失败，只读视图不携带原始诊断文本', () {
    for (final entry in {
      'unknown': 'UIA 待命',
      'account_pending': '账号待确认',
      'window_unavailable': '主窗口不可用',
      'not_ready': 'UIA 未就绪',
      'checking': 'UIA 检查中',
      'timeout': 'UIA 检查超时',
      'probe_error': 'UIA 检查异常',
      'permission_mismatch': '权限不匹配',
      'private-value': 'UIA 待命',
    }.entries) {
      final snap = _read({
        'uiaState': entry.key,
        'uia': null,
        'accountOk': true,
        'wechatPid': 17,
        'bridgeIntegrity': 'private-value',
        'wechatIntegrity': 'system',
      }).copyWith(ownedNode: true);
      expect(snap.bridgeSummary(windows: true), '${entry.value} · 监听待确认');
      expect(snap.bridgeAccountOk, isTrue);
      expect(snap.bridgeIntegrity, 'unknown');
      expect(snap.wechatIntegrity, 'system');
      expect(snap.bridgeUia, isFalse);
    }
    expect(_read({'online': false}).heartbeatDetail, contains('尚未收到心跳'));
    expect(_read({'uia': false}).bridgeUiaState, 'not_ready');
    expect(_read({'uia': null}).bridgeUiaState, 'unknown');
    expect(_read({'uia': true}).bridgeUiaState, 'ready');
  });

  test('微信仍在运行时按窗口状态提示恢复聊天页，不回显原始窗口信息', () {
    for (final entry in {
      '在托盘（窗口隐藏）': '从托盘',
      '已最小化': '从任务栏',
      '可见': '点开一个会话',
      'private-window': '展开微信',
    }.entries) {
      final snap = _read({'uiaState': 'not_ready', 'window': entry.key});
      final hint = snap.automationDetail(windows: true);
      expect(hint, contains(entry.value));
      expect(hint, isNot(contains('private-window')));
      expect(snap.automationReady, isFalse);
      expect(snap.automationDetail(windows: false), 'AT-SPI 未就绪，请打开微信主窗口');
    }
  });

  testWidgets('Linux 旧布尔报告继续显示 AT-SPI，不提示 Windows UIA', (tester) async {
    await _diagnostics(tester, {'uia': true, 'listener': true}, windows: false);
    expect(find.textContaining('AT-SPI'), findsWidgets);
    expect(find.text('UIA 可用'), findsNothing);
  });
}
