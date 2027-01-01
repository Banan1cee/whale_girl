import 'package:material_ui/material_ui.dart';

import '../../data/plugins/plugin_market_service.dart';
import '../widgets/launcher_widgets.dart';

Future<PluginInstallPermissions?> showPluginPermissionsDialog(
  BuildContext context,
  PluginManifest manifest, {
  required bool enabled,
}) {
  final providers = manifest.provides.keys.toSet();
  // 普通宿主调用默认勾选；发图、原音频与翻唱会触达微信外部副作用，必须由用户单独勾选。
  // 不勾选时不会出现在 approvedCalls 中，非 UI 调用默认也不授予它们。
  final calls = manifest.defaultCalls.toSet();
  final dataAccess = manifest.dataAccess.toSet();
  final hasIndependentCalls =
      manifest.calls.any(pluginIndependentlyApprovedCalls.contains);
  var fullAccess = false;
  var chatAccess = false;
  return showLauncherDialog<PluginInstallPermissions>(
    variant: 'permissions',
    title: '${enabled ? '更新权限' : '启用'} ${manifest.name}',
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, update) {
        final needsChat = manifest.requiresChatAccessFor(providers);
        return LauncherDialog(
          width: 620,
          danger: manifest.requiresFullAccess || needsChat,
          title: H2('${enabled ? '更新权限' : '启用'} ${manifest.name}'),
          actions: [
            LauncherButton('取消', onPressed: () => Navigator.pop(dialogContext)),
            LauncherButton('保存选择并启用',
                kind: LauncherButtonKind.primary,
                onPressed: (!manifest.requiresFullAccess || fullAccess) &&
                        (!needsChat || chatAccess)
                    ? () {
                        Navigator.pop(
                            dialogContext,
                            PluginInstallPermissions(
                              fullAccessApproved: fullAccess,
                              chatAccessApproved: chatAccess,
                              approvedProviders:
                                  providers.toList(growable: false),
                              approvedCalls: calls.toList(growable: false),
                              approvedDataAccess:
                                  manifest.level == 3 && !needsChat
                                      ? const <String>[]
                                      : dataAccess.toList(growable: false),
                            ));
                      }
                    : null),
          ],
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Small(manifest.requiresFullAccess
                ? '4 级 Node 插件会以当前用户权限运行，可访问文件、网络和启动进程；下方选择只限制宿主能力，不能撤销系统权限。'
                : '默认勾选清单声明的权限。取消单项后，宿主将拒绝对应调用或数据访问。'),
            if (manifest.hasNetworkAgent) ...[
              const SizedBox(height: 6),
              const Small(
                  '批准 agent.tool@1 后，聊天工具和联网功能开启时，模型可自动调用此插件，将查询参数发往外部服务。'),
            ],
            if (hasIndependentCalls) ...[
              const SizedBox(height: 6),
              const Small(
                  '标有「独立授权」的发送操作默认不勾选。仅勾选你允许插件向微信发送的内容，排队不代表已送达。'),
            ],
            if (manifest.requiresFullAccess)
              LauncherCheckbox(
                value: fullAccess,
                label: '我确认授予完整系统权限',
                onChanged: (value) => update(() => fullAccess = value),
              ),
            if (needsChat)
              LauncherCheckbox(
                value: chatAccess,
                label: '我确认允许访问聊天数据',
                onChanged: (value) => update(() => chatAccess = value),
              ),
            if (manifest.provides.isNotEmpty) ...[
              const SizedBox(height: 8),
              const H2('扩展点'),
              for (final key in manifest.provides.keys)
                LauncherCheckbox(
                  value: providers.contains(key),
                  label: key,
                  onChanged: (value) => update(() {
                    if (value) {
                      providers.add(key);
                    } else {
                      providers.remove(key);
                      if (!manifest.requiresChatAccessFor(providers)) {
                        chatAccess = false;
                      }
                    }
                  }),
                ),
            ],
            if (manifest.calls.isNotEmpty) ...[
              const SizedBox(height: 8),
              const H2('宿主调用'),
              for (final key
                  in manifest.calls.where(pluginDisabledCalls.contains))
                Small(pluginDeprecatedCalls.containsKey(key)
                    ? '$key 已弃用，不会授权。请插件作者改用 ${pluginDeprecatedCalls[key]}。'
                    : '$key（宿主未开放）'),
              for (final key in manifest.availableCalls)
                LauncherCheckbox(
                  value: calls.contains(key),
                  label: switch (key) {
                    'message.sendAudio@1' =>
                      '$key（独立授权：将本地或网络 WAV 作为微信语音发送）',
                    'message.sendCover@1' => '$key（独立授权：发送翻唱订单的原音频）',
                    'message.sendImage@1' => '$key（独立授权：向微信排队发送图片，需手动勾选）',
                    _ => key,
                  },
                  onChanged: (value) =>
                      update(() => value ? calls.add(key) : calls.remove(key)),
                ),
            ],
            if (manifest.dataAccess.isNotEmpty &&
                (manifest.level != 3 || needsChat)) ...[
              const SizedBox(height: 8),
              const H2('额外数据访问'),
              for (final key in manifest.dataAccess)
                LauncherCheckbox(
                  value: dataAccess.contains(key),
                  label: key,
                  onChanged: (value) => update(() =>
                      value ? dataAccess.add(key) : dataAccess.remove(key)),
                ),
            ],
          ]),
        );
      },
    ),
  );
}
