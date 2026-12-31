import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import 'app/launcher_controller.dart';
import 'app/launcher_theme.dart';
import 'app/theme/theme_startup_guard.dart';
import 'app/window_geometry.dart';
import 'data/config/launcher_ui_config.dart';
import 'data/theme/launcher_theme_package.dart';
import 'platform/launcher_platform.dart';
import 'ui/shell/launcher_shell.dart';
import 'ui/tokens/launcher_tokens.dart';
import 'ui/widgets/launcher_selector.dart';
import 'ui/widgets/launcher_startup.dart';
import 'ui/widgets/theme_presentation.dart';

Future<void> main(List<String> arguments) async {
  WidgetsFlutterBinding.ensureInitialized();
  final runningInTest = Platform.environment.containsKey('FLUTTER_TEST');
  if (Platform.isWindows ||
      (!runningInTest && (Platform.isLinux || Platform.isMacOS))) {
    await windowManager.ensureInitialized();
  }
  if (!runningInTest &&
      (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    final display = await screenRetriever.getPrimaryDisplay();
    final visible = display.visibleSize ?? display.size;
    final options = WindowOptions(
      size: launcherWindowSize(visible),
      minimumSize: const Size(
        LauncherTokens.minWindowWidth,
        LauncherTokens.minWindowHeight,
      ),
      center: true,
      title: '鲸鲸',
      // Windows 上传入透明色会启用系统透明合成。留空沿用普通 Win32 窗口。
      backgroundColor: Platform.isWindows ? null : Colors.transparent,
      skipTaskbar: false,
    );
    // Linux 需在关闭前询问是否保留后台运行。
    await windowManager.setPreventClose(Platform.isLinux);
    await windowManager.waitUntilReadyToShow(options, () async {
      await windowManager.show();
      await windowManager.focus();
    });
  }
  final root = await LauncherPlatform.findRoot();
  final platform = LauncherPlatform(root);
  final startupGuard = ThemeStartupGuard(platform.dataDirectory);
  final safeMode =
      ThemeStartupGuard.explicitlyRequested(arguments, Platform.environment) ||
          startupGuard.needsRecovery;
  final controller = LauncherAppController(
    platform: platform,
    themeStartupGuard: startupGuard,
  );
  runApp(LauncherStartup(
    step: controller.startupStep,
    initialize: () async {
      await controller.initialize(skipThirdPartyThemes: safeMode);
      if (safeMode) {
        controller.statusText = '主题安全模式：已恢复原生界面，请在「外观与主题」重新选择';
      }
      final requestedPage = Platform.environment['WHALE_LAUNCHER_PAGE'];
      if (requestedPage != null) {
        for (final page in LauncherPage.values) {
          if (page.name == requestedPage) {
            controller.selectPage(page);
            break;
          }
        }
      }

      unawaited(controller.pluginMarket.watchInstallations());
    },
    loadPage: () async => safeMode ? null : await controller.loadStartupPage(),
    activeTheme: () => controller.activeExecutableTheme,
    child: LauncherApp(controller: controller),
  ));
}

class LauncherApp extends StatelessWidget {
  const LauncherApp({super.key, required this.controller});
  final LauncherAppController controller;

  @override
  Widget build(BuildContext context) {
    // 主题包的配色和控件参数独立于业务状态。每次通知都重建 ThemeData
    // 会生成新的状态解析回调，MaterialApp 会把普通切页误判成换肤并插帧。
    return LauncherSelector(
      controller: controller,
      select: (c) => (
        c.activeTheme,
        c.usesNativeAppearance ? c.config : null,
        c.themeDialogPreferences,
      ),
      builder: (context) {
        final package = controller.activeTheme;
        // 只配置弹窗时，页面仍要跟随内置明暗模式、强调色和背景偏好。
        final appearance = package == null || package.isDialogOnly
            ? controller.config
            : LauncherUiConfig(
                theme:
                    (package.colors['background']?.computeLuminance() ?? 0) < .5
                        ? 'dark'
                        : 'light',
                backdropBlur: 0,
                surfaceOpacity: 1,
                monet: false,
                textHalo: false,
              );
        final colors =
            appearance.isDark ? LauncherColors.dark() : LauncherColors.light();
        final merged = colors.copyWith(
          accent: launcherColorFromHex(
            appearance.accentColor,
            fallback: colors.accent,
          ),
          text: launcherColorFromHex(
            appearance.textColor,
            fallback: colors.text,
          ),
          backdropTint: launcherColorFromHex(
            appearance.tintColor,
            fallback: colors.backdropTint.withValues(
              alpha: appearance.backdropOpacity,
            ),
          ),
          cardBg: colors.cardBg.withValues(
            alpha: appearance.surfaceOpacity,
          ),
          ghostBg: colors.ghostBg.withValues(
            alpha: appearance.surfaceOpacity,
          ),
          fieldBg: colors.fieldBg.withValues(
            alpha: appearance.surfaceOpacity,
          ),
          popupBg: colors.popupBg.withValues(
            alpha: 1,
          ),
          surface3: colors.surface3.withValues(
            alpha: appearance.surfaceOpacity,
          ),
        );
        final tokens = package == null
            ? const LauncherChromeTokens()
            : LauncherChromeTokens.fromPackage(package,
                preferences: controller.themeDialogPreferences);
        final themed = package == null || package.isDialogOnly
            ? merged
            : applyThemePackage(merged, package);
        final material = buildLauncherTheme(themed, tokens: tokens);
        return LauncherTheme(
          colors: themed,
          config: appearance,
          tokens: tokens,
          child: MaterialApp(
            title: '鲸鲸',
            debugShowCheckedModeBanner: false,
            theme: material,
            themeAnimationDuration: Duration.zero,
            builder: (context, child) {
              final media = MediaQuery.of(context);
              final content = child ?? const SizedBox.shrink();
              return MediaQuery(
                data: media.copyWith(
                  textScaler: TextScaler.linear(
                    media.textScaler.scale(1) * tokens.fontScale,
                  ),
                ),
                // 背景和弹窗可以半透明，但窗口底层必须覆盖整个客户区。
                child: Platform.isWindows
                    ? ColoredBox(
                        key: const ValueKey('windows-window-background'),
                        color: themed.bg.withAlpha(255),
                        child: content,
                      )
                    : content,
              );
            },
            home: LauncherSelector(
              controller: controller,
              select: (c) => (
                c.activeThemePluginId,
                c.activeExecutableTheme,
                c.pendingTheme,
                c.page,
                c.snapshot.nodeUp,
                c.snapshot.nodeReady,
                c.isBusy,
              ),
              builder: (_) => ThemeCurtain(
                  identity: controller.activeTheme,
                  target: controller.activeExecutableTheme,
                  child: LauncherShell(controller: controller)),
            ),
          ),
        );
      },
    );
  }
}
