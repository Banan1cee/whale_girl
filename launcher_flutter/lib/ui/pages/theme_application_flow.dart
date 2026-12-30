import 'package:material_ui/material_ui.dart';

import '../../app/launcher_controller.dart';
import '../../data/plugins/plugin_market_service.dart';
import '../../data/theme/launcher_theme_package.dart';
import '../widgets/launcher_widgets.dart';
import '../widgets/theme_package_preview.dart';

/// Shared preflight so every installed-theme entry point applies the same
/// confirmation and pending-form save policy.
Future<bool> runThemeApplicationFlow({
  required bool requiresConfirmation,
  required Future<bool> Function() confirm,
  required Future<bool> Function() flushForms,
  required Future<void> Function() apply,
}) async {
  if (requiresConfirmation && !await confirm()) return false;
  if (!await flushForms()) return false;
  await apply();
  return true;
}

Future<bool> applyInstalledThemeFromUi({
  required BuildContext context,
  required LauncherAppController controller,
  required InstalledPlugin item,
}) async {
  // 内置主题离线可用。市场包在点击时重新读取总开关，避免沿用安装时的授权状态。
  final result = await controller.api.get('/api/features');
  if (!context.mounted) return false;
  final features = result.data['features'];
  if (!result.ok ||
      features is! List ||
      !features.any((entry) =>
          entry is Map &&
          entry['key'] == 'plugins' &&
          entry['value'] == true)) {
    throw const LauncherThemeException('请先开启插件总开关，再应用已下载的主题。原生外观和内置主题可以直接使用。');
  }
  final theme = item.bundle.theme ??
      LauncherThemePackage.parse(item.bundle.entryBytes, allowExecutable: true);
  return runThemeApplicationFlow(
    requiresConfirmation: item.manifest.isExecutableTheme,
    confirm: () async {
      if (!context.mounted) return false;
      return showAppDialog(
        context,
        title: '应用可执行主题',
        body: '这个主题会在启动器内显示包中的 Widget 或 HTML 界面，并加载主题资源。'
            '\n\n${themePermissionSummary(theme)}\n'
            '业务写入仍需宿主在执行时确认。'
            '主题内容由作者提供，请只应用你信任的主题。',
        confirm: '允许并应用',
        cancel: '取消',
        danger: true,
      );
    },
    flushForms: AutoSaveForm.flushAll,
    apply: () async {
      await controller.applyThemePackage(
        item.id,
        item.bundle.entryBytes,
        installDirectory: item.installDirectory,
        packageSha256: item.bundle.packageSha256,
      );
    },
  );
}

Future<bool> restoreBuiltInThemeFromUi({
  required BuildContext context,
  required LauncherAppController controller,
}) async {
  if (!await AutoSaveForm.flushAll() || !context.mounted) return false;
  await controller.clearThemePackage();
  return true;
}
