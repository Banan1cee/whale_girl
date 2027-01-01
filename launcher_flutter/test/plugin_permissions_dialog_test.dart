import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/ui/pages/plugin_permissions_dialog.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

import 'support/market_fixtures.dart';
import 'support/themed.dart';

void main() {
  testWidgets('授权弹窗说明自动联网，撤销 Agent 扩展点后不再授予它', (tester) async {
    final manifest = PluginManifest.parse({
      ...marketEntry('network-example').manifest.raw,
      'level': 4,
      'runtime': 'node-full',
      'entry': 'plugin.js',
      'provides': {
        'agent.tool@1': {'mode': 'tool', 'scope': 'agent'}
      },
    });
    PluginInstallPermissions? result;
    await tester.pumpWidget(themed(Builder(builder: (context) {
      return LauncherButton('打开', onPressed: () async {
        result = await showPluginPermissionsDialog(context, manifest,
            enabled: false);
      });
    })));
    Future<void> tap(String label) async {
      final target = find.text(label);
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap('打开');
    expect(find.textContaining('将查询参数发往外部服务'), findsOneWidget);
    await tap('我确认授予完整系统权限');
    await tap('agent.tool@1');
    await tap('保存选择并启用');
    expect(result!.fullAccessApproved, isTrue);
    expect(result!.approvedProviders, isEmpty);
  });

  testWidgets('用户取消全部聊天扩展点后可以重新勾选，并须重新确认聊天访问', (tester) async {
    final manifest = PluginManifest.parse({
      ...marketEntry('chat-test').manifest.raw,
      'level': 3,
      'provides': {
        'chat.prompt@1': {'mode': 'enhance', 'scope': 'all'}
      },
      'dataAccess': ['model.prompt'],
    });
    PluginInstallPermissions? result;
    await tester.pumpWidget(themed(Builder(builder: (context) {
      return LauncherButton('打开', onPressed: () async {
        result = await showPluginPermissionsDialog(context, manifest,
            enabled: false);
      });
    })));
    Future<void> tap(String label) async {
      final target = find.text(label);
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    bool canSave() =>
        tester
            .widget<LauncherButton>(find.byWidgetPredicate(
              (w) => w is LauncherButton && w.label == '保存选择并启用',
            ))
            .onPressed !=
        null;

    await tap('打开');
    expect(canSave(), isFalse);
    await tap('我确认允许访问聊天数据');
    expect(canSave(), isTrue);
    await tap('model.prompt');
    expect(find.text('model.prompt'), findsOneWidget);
    await tap('chat.prompt@1');
    expect(find.text('我确认允许访问聊天数据'), findsNothing);
    expect(find.text('model.prompt'), findsNothing);
    expect(canSave(), isTrue);
    await tap('chat.prompt@1');
    expect(canSave(), isFalse);
    await tap('chat.prompt@1');
    await tap('保存选择并启用');
    expect(result!.approvedProviders, isEmpty);
    expect(result!.approvedDataAccess, isEmpty);
    expect(result!.chatAccessApproved, isFalse);
  });

  testWidgets('原音频单独授权，与图片和翻唱互不联动', (tester) async {
    final manifest = PluginManifest.parse({
      ...marketEntry('wav-test').manifest.raw,
      'level': 4,
      'runtime': 'node-full',
      'entry': 'plugin.js',
      'calls': [
        'message.sendAudio@1',
        'message.sendImage@1',
        'message.sendCover@1'
      ],
    });
    await tester.pumpWidget(themed(const SizedBox()));
    final result = showPluginPermissionsDialog(
        tester.element(find.byType(Scaffold)), manifest, enabled: false);
    await tester.pumpAndSettle();
    for (final call in manifest.calls) {
      final box = find.byWidgetPredicate(
          (w) => w is LauncherCheckbox && w.label.contains(call));
      expect(tester.widget<LauncherCheckbox>(box).value, isFalse);
      if (call == 'message.sendAudio@1') {
        await tester.ensureVisible(box);
        await tester.tap(box);
        await tester.pumpAndSettle();
      }
    }
    final confirm = find.text('我确认授予完整系统权限');
    await tester.ensureVisible(confirm);
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存选择并启用'));
    await tester.pumpAndSettle();
    expect((await result)!.approvedCalls, ['message.sendAudio@1']);
  });
}
