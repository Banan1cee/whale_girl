import 'package:material_ui/material_ui.dart';

import '../../app/launcher_controller.dart';
import '../../data/plugins/plugin_market_service.dart';
import '../../data/theme/launcher_theme_package.dart';
import '../widgets/launcher_widgets.dart';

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
  // 应用就是用户的选择。仍在写入前检查安装文件、草稿与候选页面是否就绪。
  if (!await AutoSaveForm.flushAll() || !context.mounted) return false;
  await controller.applyThemePackage(
    item.id,
    item.bundle.entryBytes,
    installDirectory: item.installDirectory,
    packageSha256: item.bundle.packageSha256,
  );
  return true;
}

Future<bool> restoreBuiltInThemeFromUi({
  required BuildContext context,
  required LauncherAppController controller,
}) async {
  if (!await AutoSaveForm.flushAll() || !context.mounted) return false;
  await controller.clearThemePackage();
  return true;
}
