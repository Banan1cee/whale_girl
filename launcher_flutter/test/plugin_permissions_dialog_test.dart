import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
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

  testWidgets('本地 ZIP 独立授权图片、翻唱和原音频，内核只读到所选调用', (tester) async {
    final root = Directory.systemTemp.createTempSync('grant-');
    final market = PluginMarketService(rootDirectory: root.path);
    addTearDown(() {
      market.close();
      root.deleteSync(recursive: true);
    });
    const image = 'message.sendImage@1', cover = 'message.sendCover@1';
    const audio = 'message.sendAudio@1', retired = 'message.submit@1';
    const ordinary = ['message.send@1', 'message.status@1'];
    const media = [image, cover, audio];
    final manifest = {
      ...marketEntry('media-test').manifest.raw,
      'level': 4,
      'runtime': 'node-full',
      'entry': 'plugin.js',
      'calls': [...ordinary, ...media, retired],
    };
    final archive = Archive()
      ..addFile(ArchiveFile.string('plugin.json', jsonEncode(manifest)))
      ..addFile(ArchiveFile.string('plugin.js', 'module.exports = {};'));
    final item = (await tester.runAsync(() => market
        .install(market.validatePackage(ZipEncoder().encodeBytes(archive)))))!;
    final file = File('${item.installDirectory}/grant.json');
    await tester.pumpWidget(themed(const SizedBox()));
    for (final selected in const [
      <String>[],
      [image],
      [cover],
      [audio],
      [image, cover],
      media,
    ]) {
      final result = showPluginPermissionsDialog(
          tester.element(find.byType(Scaffold)), item.manifest,
          enabled: false);
      await tester.pumpAndSettle();
      expect(find.textContaining('$retired 已弃用'), findsOneWidget);
      for (final call in media) {
        final box = find.byWidgetPredicate(
            (w) => w is LauncherCheckbox && w.label.contains(call));
        expect(tester.widget<LauncherCheckbox>(box).value, isFalse);
        if (selected.contains(call)) {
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
      final permissions = (await result)!;
      final expected = unorderedEquals([...ordinary, ...selected]);
      expect(permissions.approvedCalls, expected);
      await tester.runAsync(() async {
        await market.enable(item.id, permissions);
        final grant = jsonDecode(await file.readAsString()) as Map;
        expect(grant['approvedCalls'], expected);
        // 由内核重新读盘，避免仅验证界面和启动器采用了相同的错误规则。
        final probe = await Process.run('node', [
          '../tests/fixtures/read-plugin-grant.js',
          market.dataDirectory,
          item.id,
        ]);
        expect(probe.exitCode, 0, reason: probe.stderr.toString());
        final snapshot = jsonDecode(probe.stdout as String);
        expect(snapshot, isNotNull);
        expect(snapshot['calls'], expected);
        if (selected.isEmpty) {
          await file.writeAsString(jsonEncode({
            ...grant,
            'approvedCalls': [...ordinary, retired],
          }));
          expect((await market.listInstalled()).single.enabled, isFalse);
          await market.enable(item.id, permissions);
          expect(
              jsonDecode(await file.readAsString())['approvedCalls'], expected);
        }
        await market.disable(item.id);
      });
    }
  });
}
