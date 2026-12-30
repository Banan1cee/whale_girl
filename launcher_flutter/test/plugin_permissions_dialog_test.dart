import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/ui/pages/plugin_permissions_dialog.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

import 'support/market_fixtures.dart';
import 'support/themed.dart';

void main() {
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
}
