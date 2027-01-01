import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';
import '../../app/launcher_announcement_inbox.dart';
import '../../app/launcher_controller.dart';
import '../../app/theme/theme_bridge.dart';
import '../../app/theme/theme_dialog_request.dart';
import '../../app/launcher_theme.dart';
import '../../data/theme/launcher_executable_theme.dart';
import '../../data/theme/theme_web_document.dart';
import '../../data/theme/theme_top_bar.dart';
import '../../data/theme/theme_features.dart';
import '../../data/theme/launcher_theme_package.dart';
import '../../data/api/launcher_announcements.dart';
import '../../platform/launcher_window.dart';
import '../../platform/windows_launcher_tray.dart';
import '../widgets/announcement_dialog.dart';
import '../widgets/update_dialog.dart';
import '../widgets/launcher_links.dart';
import '../../ui/tokens/launcher_tokens.dart';
import '../pages/bridge_page.dart';
import '../bridge_status.dart';
import '../pages/diagnostics_page.dart';
import '../pages/moments_page.dart';
import '../pages/persona_page.dart';
import '../pages/plugins_page.dart';
import '../pages/reminders_page.dart';
import '../pages/settings_page.dart';
import '../pages/status_page.dart';
import '../pages/stickers_page.dart';
import '../pages/themes_page.dart';
import '../pages/voice_page.dart';
import '../widgets/launcher_widgets.dart';
import '../widgets/launcher_theme_surface.dart';
import '../widgets/theme_web_view.dart';
import '../widgets/launcher_selector.dart';
import '../widgets/theme_feature_layer.dart';

Future<bool> _confirmLauncherRestart(BuildContext context) =>
    showAppDialog(context,
        title: '重启内核与桥接',
        body: '只会重启由 Flutter 启动器接管的进程。外部启动的内核不会被强行终止。',
        confirm: '重启');

enum _CloseChoice { minimize, exit }

class LauncherShell extends StatefulWidget {
  const LauncherShell(
      {super.key, required this.controller, this.announcementInbox});
  final LauncherAppController controller;

  /// 测试可注入；默认由启动器数据目录创建，并负责公告状态与周期刷新。
  final LauncherAnnouncementInbox? announcementInbox;

  @override
  State<LauncherShell> createState() => _LauncherShellState();
}

class _LauncherShellState extends State<LauncherShell> with WindowListener {
  bool _closing = false;
  late final LauncherAnnouncementInbox _announcementInbox;
  late final bool _ownsAnnouncementInbox;
  WindowsLauncherTray? _tray;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    _announcementInbox = widget.announcementInbox ??
        LauncherAnnouncementInbox(
            client: LauncherAnnouncements(controller.platform.dataDirectory,
                rootDirectory: controller.platform.rootDirectory,
                version: controller.version));
    _ownsAnnouncementInbox = widget.announcementInbox == null;
    _announcementInbox.addListener(_onAnnouncementsChanged);
    final platform = controller.platform;
    final desktop = platform.isWindows || platform.isLinux || platform.isMacOS;
    if (desktop && !platform.environment.containsKey('FLUTTER_TEST')) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // 只有工作台已经接管关闭事件后，才拦截系统关闭。启动出错仍能直接退出。
        if (!mounted) return;
        if (platform.isWindows) {
          unawaited(windowManager.setPreventClose(true));
          _tray = WindowsLauncherTray(onWindowClose,
              status: _trayStatus, run: _runTrayAction);
          controller.addListener(_tray!.refresh);
          unawaited(_tray!.start());
        }
        unawaited(_runStartupChecks());
      });
    }
  }

  TrayStatus _trayStatus() {
    final snap = controller.snapshot;
    return TrayStatus(
      nodeUp: snap.nodeUp,
      nodeReady: snap.nodeReady,
      kernelOwned: controller.kernelOwned,
      externalNode: snap.externalNode,
      bridgeOnline: snap.bridgeOnline,
      bridgeOwned: controller.bridgeOwned,
      busy: _closing || controller.exiting || controller.isBusy,
      updateBlocked: controller.updateBlocked,
      bridgeSupported: controller.platform.bridgeSupported,
    );
  }

  Future<void> _runTrayAction(TrayAction action) async {
    switch (action) {
      case TrayAction.start:
        await controller.startAll();
      case TrayAction.stop:
        await controller.stopAll();
      case TrayAction.restart:
        await WindowsLauncherTray.reveal();
        if (!mounted || !_trayStatus().allows(action)) return;
        if (!await _confirmLauncherRestart(context)) return;
        if (!mounted || !_trayStatus().allows(action)) return;
        await controller.restartAll();
      case TrayAction.bridge:
        try {
          await controller.restartBridge(strict: true);
        } catch (_) {
          // 控制器已记录失败原因，恢复窗口让用户查看。
          if (mounted && !_closing && !controller.exiting) {
            await WindowsLauncherTray.reveal();
          }
          return;
        }
    }
    if (!mounted || _closing || controller.exiting) return;
    final failed = action == TrayAction.stop
        ? controller.kernelOwned || controller.bridgeOwned
        : controller.startIssue != null || !controller.kernelOwned;
    if (failed) {
      await WindowsLauncherTray.reveal();
    }
  }

  void _onAnnouncementsChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _runStartupChecks() async {
    // 公告请求可以并行，但必须让更新检查和可能出现的更新对话框先结束。
    final notices = _announcementInbox.refreshOnLaunch();
    await showUpdateDialog(context, controller, automatic: true);
    await notices;
    if (!mounted ||
        _closing ||
        controller.shuttingDown ||
        controller.updateBlocked) {
      return;
    }
    _announcementInbox.startPeriodicRefresh();
    if (_announcementInbox.startupPopupBatch.isEmpty) return;
    await showStartupAnnouncementPopups(
      context,
      _announcementInbox,
      onCheckUpdate: () => showUpdateDialog(context, controller),
    );
  }

  Future<void> _openAnnouncements() => showAnnouncementCenter(
        context,
        load: () async {
          var feed = _announcementInbox.feed;
          if (feed == null || feed.fromCache) {
            feed = await _announcementInbox.refresh() ?? feed;
          }
          if (feed == null) throw const HttpException('无法获取公告');
          return feed;
        },
        onRead: _announcementInbox.markRead,
        onCheckUpdate: () => showUpdateDialog(context, controller),
      );

  @override
  void dispose() {
    windowManager.removeListener(this);
    if (_tray != null) controller.removeListener(_tray!.refresh);
    unawaited(_tray?.dispose());
    _featureSearch.dispose();
    _announcementInbox.removeListener(_onAnnouncementsChanged);
    if (_ownsAnnouncementInbox) _announcementInbox.dispose();
    super.dispose();
  }

  Future<bool> _confirmWindowsExit() async {
    await WindowsLauncherTray.reveal();
    if (!mounted || controller.exiting) return false;
    final choice = await showLauncherDialog<_CloseChoice>(
      variant: 'close',
      title: '关闭鲸鲸',
      context: context,
      builder: (context) => LauncherDialog(
        width: 480,
        title: const H2('关闭鲸鲸'),
        actions: [
          LauncherButton('取消', onPressed: () => Navigator.pop(context)),
          LauncherButton('退出鲸鲸',
              onPressed: () => Navigator.pop(context, _CloseChoice.exit)),
          LauncherButton('最小化到后台',
              kind: LauncherButtonKind.primary,
              onPressed: () => Navigator.pop(context, _CloseChoice.minimize)),
        ],
        child: const Text('最小化后可从任务栏重新打开窗口。退出会先保存设置，'
            '再停止本启动器接管的内核与桥接。'),
      ),
    );
    if (!mounted || controller.exiting) return false;
    if (choice == _CloseChoice.minimize) await windowManager.minimize();
    return choice == _CloseChoice.exit;
  }

  @override
  void onWindowClose() async {
    if (!mounted || _closing || controller.exiting) return;
    _closing = true;
    try {
      if (controller.platform.isWindows && !await _confirmWindowsExit()) return;
      await _finishClose();
    } finally {
      _closing = false;
    }
  }

  Future<void> _finishClose() async {
    await _announcementInbox.flushReadState().timeout(
          const Duration(seconds: 3),
          onTimeout: () {},
        );
    var stopLinuxRuntime = false;
    if (controller.platform.usesManagedRuntime &&
        await controller.platform.linuxCloseAction() == 'ask') {
      if (!mounted) return;
      final choice = await showLauncherDialog<bool>(
        variant: 'close',
        title: '关闭鲸鲸',
        context: context,
        builder: (context) => LauncherDialog(
          width: 460,
          title: const H2('关闭鲸鲸'),
          actions: [
            LauncherButton('继续后台运行',
                onPressed: () => Navigator.pop(context, false)),
            LauncherButton('停止运行',
                kind: LauncherButtonKind.primary,
                onPressed: () => Navigator.pop(context, true)),
          ],
          child: const Text('关闭窗口后是否继续后台运行？'),
        ),
      );
      if (choice == null) return;
      stopLinuxRuntime = choice;
    }
    final saved = await AutoSaveForm.flushAll();
    // 保存失败或超时时保留窗口，让用户能看到失败提示并重试。
    if (!saved || !mounted || controller.exiting) return;
    await controller.shutdownForExit(stopLinuxRuntime: stopLinuxRuntime);
    await _tray?.dispose();
    await closeLauncherWindow(controller.platform);
  }

  // 与原生按钮共用业务确认。写入前仍要收好上一张表单，失败时不覆盖草稿。
  Future<bool> _flushBeforeWrite() async =>
      mounted && await AutoSaveForm.flushAll() && mounted;

  Future<bool> _beforePersonaSelect(String id) async =>
      await _flushBeforeWrite() &&
      mounted &&
      await PersonaPage.canApply(context, controller);

  Future<Object?> _showThemeDialog(ThemeDialogRequest request) async {
    if (!mounted || ModalRoute.isCurrentOf(context) == false) return null;
    if (request.kind == 'confirm') {
      return showAppDialog(context,
          variant: request.variant,
          style: request.style,
          title: request.title,
          body: request.message,
          danger: request.danger,
          retainBody: false,
          confirm: request.confirm,
          cancel: request.cancel);
    }
    if (request.kind == 'prompt') {
      return showAppPrompt(context,
          variant: request.variant,
          style: request.style,
          title: request.title,
          label: request.label,
          initial: request.initial,
          maxLength: request.maxLength,
          confirm: request.confirm,
          cancel: request.cancel);
    }
    return showLauncherDialog<Object>(
        context: context,
        variant: request.variant,
        title: request.title,
        override: request.style,
        builder: (dialog) => LauncherDialog(
            title: H2(request.title),
            width: 480,
            actions: [
              if (request.kind == 'alert')
                LauncherButton(request.confirm,
                    kind: LauncherButtonKind.primary,
                    onPressed: () => Navigator.pop(dialog, true))
              else ...[
                LauncherButton(request.cancel,
                    dialogRole: 'cancel',
                    onPressed: () => Navigator.pop(dialog)),
                for (final action in request.actions)
                  LauncherButton(action.label,
                      themeAction: action.id,
                      dialogRole: action.role,
                      kind: action.role == 'button'
                          ? LauncherButtonKind.ghost
                          : LauncherButtonKind.primary,
                      danger: action.role == 'danger',
                      onPressed: () => Navigator.pop(dialog, action.id))
              ]
            ],
            child: LauncherDialogMessage(request.message)));
  }

  Future<void> _themeWindowOperation(String method) async {
    switch (method) {
      case 'window.minimize':
        await windowManager.minimize();
      case 'window.maximize':
        await windowManager.maximize();
      case 'window.restore':
        await windowManager.unmaximize();
        await windowManager.restore();
    }
  }

  Future<bool> _beforeRuntimeControl(String method) async {
    if (!mounted) return false;
    return method != 'runtime.restart' ||
        await _confirmLauncherRestart(context);
  }

  Future<bool> _beforeBusinessUpdate(
      String method, Map<String, Object?> patch) async {
    if (!await _flushBeforeWrite() || !mounted) return false;
    if (method == 'persona.presets.delete') {
      return PersonaPage.confirmDelete(context, id: patch['id'] as String);
    }
    return true;
  }

  Future<bool> _beforeReminderOperation(
      String method, Map<String, Object?> params) async {
    if (!await _flushBeforeWrite() || !mounted) return false;
    if (method == 'reminders.cancel') {
      return RemindersPage.confirmCancel(context, id: params['id'] as String);
    }
    // 手动新建会在未来向指定会话发消息，保留一次对收件人和内容的核对。
    return showAppDialog(context,
        title: '创建提醒',
        body: '发送对象：${params['chatId']}\n提醒内容：${params['text']}\n'
            '时间：${DateTime.fromMillisecondsSinceEpoch((params['dueAt'] as num).toInt()).toLocal()}',
        confirm: '创建提醒');
  }

  LauncherAppController get controller => widget.controller;
  final Map<LauncherPage, Widget> _pages = {};
  var _featureKey = GlobalKey<ThemeFeatureLayerState>();
  final _featureSearch = ValueNotifier<int>(0);
  ThemeFeatureViewport? _toolbar;
  final Set<LauncherPage> _nativePages = {};
  bool _fullThemeBypassed = false;
  (String, LauncherThemePackage?, LauncherExecutableTheme?)? _themePageKey;
  final Map<LauncherExecutableTheme, GlobalKey> _fullThemeKeys = {};

  GlobalKey _fullThemeKey(LauncherExecutableTheme theme) =>
      _fullThemeKeys.putIfAbsent(theme, () => GlobalKey());

  @override
  Widget build(BuildContext context) {
    final candidate = controller.pendingTheme;
    _fullThemeKeys.removeWhere((theme, _) =>
        !identical(theme, candidate) &&
        !identical(theme, controller.activeExecutableTheme));
    // 试载期间保持现有页面的元素树与 WebView，失败时原表单、焦点和滚动位置不变。
    return Stack(fit: StackFit.expand, children: [
      _buildActive(context),
      if (candidate != null)
        Positioned.fill(
            child: ExcludeFocus(
                child: IgnorePointer(
                    child: Opacity(
                        opacity: 0, child: _pendingSurface(candidate))))),
    ]);
  }

  Widget _pendingSurface(LauncherExecutableTheme candidate) {
    final bridge = ThemeBridge(controller,
        isActive: () =>
            mounted && identical(controller.pendingTheme, candidate),
        openNative: (_) {},
        initializationPackage: candidate.package,
        initializationOnly: true);
    return LauncherThemeSurfaceHost(
      key: _fullThemeKey(candidate),
      theme: candidate,
      surface: candidate.fullSurface!,
      page: controller.page.name,
      onNavigate: (_) {},
      onThemeRequest: bridge.call,
      onThemeAsyncRequest: bridge.callAsync,
      onThemeReady: () async {
        try {
          await controller.confirmPendingTheme(candidate);
        } catch (_) {
          controller.rejectPendingTheme(candidate);
        }
      },
      onThemeFailure: () => controller.rejectPendingTheme(candidate),
    );
  }

  Widget _buildActive(BuildContext context) {
    final nextThemePageKey = (
      controller.activeThemePluginId,
      controller.activeTheme,
      controller.activeExecutableTheme
    );
    if (_themePageKey != nextThemePageKey) {
      _themePageKey = nextThemePageKey;
      _featureKey = GlobalKey<ThemeFeatureLayerState>();
      _toolbar = null;
      _pages.clear();
      _nativePages.clear();
      _fullThemeBypassed = false;
    }
    final colors = LauncherTheme.of(context).colors;
    final executable = controller.activeExecutableTheme;
    final full = executable?.fullSurface;
    if (executable != null && full != null && !_fullThemeBypassed) {
      final embedded = executable.package.embedsFeatures;
      final features = _featureKey;
      final bridge = ThemeBridge(
        controller,
        confirmRuntimeControl: _beforeRuntimeControl,
        confirmSettingsUpdate: (_) => _flushBeforeWrite(),
        windowOperation: _themeWindowOperation,
        presentDialog: _showThemeDialog,
        confirmPersonaSelect: _beforePersonaSelect,
        confirmReminderOperation: _beforeReminderOperation,
        confirmStickerRescan: _flushBeforeWrite,
        confirmBusinessUpdate: _beforeBusinessUpdate,
        presentFeature: !embedded
            ? null
            : (view, active) async {
                final layer = features.currentState;
                if (layer == null) return 'THEME_INACTIVE';
                return layer.present(view, active);
              },
        confirmFieldPatch: !embedded
            ? null
            : (_) async => await _flushBeforeWrite() && _featureKey == features,
        onFeatureChanged: !embedded
            ? null
            : (page) async {
                await features.currentState?.afterWrite(page);
              },
        presentToolbar: !embedded
            ? null
            : (view, active) async {
                if (!active() || _featureKey != features) {
                  return 'THEME_INACTIVE';
                }
                setState(() => _toolbar = view);
                return null;
              },
        describeFeature: !embedded
            ? null
            : (feature, canRead) =>
                features.currentState?.describe(feature, canRead),
        executeFeature: !embedded
            ? null
            : (feature, action, active, target) async {
                final layer = features.currentState;
                if (layer == null) return 'THEME_INACTIVE';
                return layer.invoke(feature, action, active,
                    document: true, target: target);
              },
        featureActions: !embedded
            ? null
            : (feature) => features.currentState?.actions(feature),
        invokeFeature: !embedded
            ? null
            : (feature, action, active) async {
                final layer = features.currentState;
                if (layer == null) return 'THEME_INACTIVE';
                return layer.invoke(feature, action, active);
              },
        isActive: () =>
            mounted &&
            !_fullThemeBypassed &&
            identical(controller.activeExecutableTheme, executable),
        openNative: (target) {
          setState(() => _fullThemeBypassed = true);
          controller.selectPage(target);
        },
      );
      return Scaffold(
          backgroundColor: colors.bg,
          body: LayoutBuilder(builder: (context, box) {
            final bar = _toolbar;
            final integrated = embedded &&
                bar != null &&
                (!bar.visible ||
                    (box.maxWidth * bar.width >= 268 &&
                        box.maxHeight * bar.height >= 34));
            return Column(children: <Widget>[
              if (!integrated)
                _TopBar(
                    controller: controller,
                    announcementUnread: _announcementInbox.unreadCount,
                    onAnnouncements: _openAnnouncements,
                    openNative: embedded
                        ? controller.selectPage
                        : (page) {
                            setState(() => _fullThemeBypassed = true);
                            controller.selectPage(page);
                          }),
              Expanded(
                  child: Stack(fit: StackFit.expand, children: [
                LauncherThemeSurfaceHost(
                  key: _fullThemeKey(executable),
                  theme: executable,
                  surface: full,
                  page: controller.page.name,
                  stateChanges: controller,
                  featureSearch: embedded ? _featureSearch : null,
                  readStorageChange: () => controller
                      .themeStorageChange(executable.package.storageId),
                  readPluginRevision: bridge.pluginRevision,
                  onThemeRequest: bridge.call,
                  onThemeAsyncRequest: bridge.callAsync,
                  onThemeReady: () {
                    if (!controller.exiting) {
                      controller.themeStartupGuard
                          ?.markReady(executable.package.storageId);
                    }
                  },
                  onThemeFailure: () {
                    if (!mounted ||
                        controller.exiting ||
                        _fullThemeBypassed ||
                        !identical(
                            controller.activeExecutableTheme, executable)) {
                      return;
                    }
                    controller.themeStartupGuard
                        ?.markFailed(executable.package.storageId);
                    setState(() => _fullThemeBypassed = true);
                    controller.selectPage(LauncherPage.settings);
                  },
                  onNavigate: (_) {},
                ),
                if (embedded)
                  ThemeFeatureLayer(
                      key: features,
                      panel: _businessPanel,
                      onSearch: () => _featureSearch.value++),
                if (integrated && bar.visible)
                  Positioned(
                    left: bar.x * box.maxWidth,
                    top: bar.y * box.maxHeight,
                    width: bar.width * box.maxWidth,
                    height: bar.height * box.maxHeight,
                    child: Builder(builder: (context) {
                      final base = LauncherTheme.of(context);
                      final palette = bar.dark
                          ? LauncherColors.dark()
                          : LauncherColors.light();
                      return LauncherTheme(
                          colors: palette,
                          config: base.config,
                          tokens: base.tokens,
                          child: Theme(
                              data: buildLauncherTheme(palette,
                                  tokens: base.tokens),
                              child: Material(
                                  type: MaterialType.transparency,
                                  child: _TopBar(
                                      controller: controller,
                                      integrated: true,
                                      announcementUnread:
                                          _announcementInbox.unreadCount,
                                      onAnnouncements: _openAnnouncements,
                                      openNative: controller.selectPage,
                                      onRecover: () {
                                        setState(() {
                                          _fullThemeBypassed = true;
                                          _toolbar = null;
                                        });
                                        controller
                                            .selectPage(LauncherPage.themes);
                                      }))));
                    }),
                  ),
              ])),
            ]);
          }));
    }
    _pages.putIfAbsent(controller.page, () => _pageFor(controller.page));
    return Scaffold(
      backgroundColor: colors.bg,
      body: Stack(
        children: <Widget>[
          Positioned.fill(
            child: RepaintBoundary(
              child: LauncherThemeBackdrop(
                executableTheme: controller.activeExecutableTheme,
              ),
            ),
          ),
          Column(
            children: <Widget>[
              _TopBar(
                controller: controller,
                announcementUnread: _announcementInbox.unreadCount,
                onAnnouncements: _openAnnouncements,
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final compact =
                        constraints.maxWidth < LauncherTokens.compactBreakpoint;
                    if (compact != controller.compactSidebar) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        controller.setCompact(compact);
                      });
                    }
                    final chrome = LauncherTheme.of(context).tokens;
                    final bottomNavigation =
                        chrome.navigationLayout == 'bottom';
                    final sidebar = chrome.navigationLayout == 'rail' ||
                        chrome.navigationLayout == 'sidebar';
                    return Column(
                      children: <Widget>[
                        Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              if (sidebar)
                                _Sidebar(
                                    controller: controller,
                                    compact:
                                        chrome.navigationLayout == 'rail' ||
                                            compact),
                              if (sidebar)
                                Container(width: 1, color: colors.line),
                              Expanded(
                                child: IndexedStack(
                                  index: LauncherPage.values
                                      .indexOf(controller.page),
                                  children: [
                                    for (final page in LauncherPage.values)
                                      TickerMode(
                                        enabled: page == controller.page,
                                        child: _pages[page] ??
                                            const SizedBox.shrink(),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (bottomNavigation)
                          _BottomNavigation(controller: controller),
                      ],
                    );
                  },
                ),
              ),
              _Footer(controller: controller),
            ],
          ),
        ],
      ),
    );
  }

  Widget _themesPage() {
    final page = ThemesPage(controller: controller);
    final executable = controller.activeExecutableTheme;
    if (!_fullThemeBypassed || executable == null) return page;
    return Column(children: [
      Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            key: const ValueKey('full-theme-return'),
            onPressed: () async {
              final saved = await AutoSaveForm.flushAll();
              if (saved &&
                  mounted &&
                  identical(controller.activeExecutableTheme, executable)) {
                setState(() => _fullThemeBypassed = false);
              }
            },
            child: const Text('返回主题界面'),
          )),
      Expanded(child: page),
    ]);
  }

  Widget _businessPanel(LauncherPage page) => switch (page) {
        LauncherPage.status => StatusPage(controller: controller),
        LauncherPage.persona => PersonaPage(controller: controller),
        LauncherPage.stickers => StickersPage(controller: controller),
        LauncherPage.voice => VoicePage(controller: controller),
        LauncherPage.moments => MomentsPage(controller: controller),
        LauncherPage.reminders => RemindersPage(controller: controller),
        LauncherPage.bridge => BridgePage(controller: controller),
        LauncherPage.diagnostics => DiagnosticsPage(controller: controller),
        LauncherPage.plugins => PluginsPage(controller: controller),
        LauncherPage.themes => _themesPage(),
        LauncherPage.settings => SettingsPage(
            controller: controller, onAnnouncements: _openAnnouncements),
      };

  Widget _pageFor(LauncherPage page) {
    final builtIn = _businessPanel(page);
    final executable = controller.activeExecutableTheme;
    final surface = executable?.surfaceFor(page.name);
    if (executable == null || surface == null || _nativePages.contains(page)) {
      return builtIn;
    }
    final bridge = ThemeBridge(
      controller,
      confirmRuntimeControl: _beforeRuntimeControl,
      confirmSettingsUpdate: (_) => _flushBeforeWrite(),
      windowOperation: _themeWindowOperation,
      presentDialog: _showThemeDialog,
      confirmPersonaSelect: _beforePersonaSelect,
      confirmReminderOperation: _beforeReminderOperation,
      confirmStickerRescan: _flushBeforeWrite,
      confirmBusinessUpdate: _beforeBusinessUpdate,
      isActive: () =>
          mounted &&
          controller.page == page &&
          !_nativePages.contains(page) &&
          identical(controller.activeExecutableTheme, executable),
      openNative: (target) {
        setState(() {
          _nativePages.add(target);
          _pages.remove(target);
        });
        controller.selectPage(target);
      },
      navigate: (target) {
        if (_nativePages.contains(target)) {
          setState(() {
            _nativePages.remove(target);
            _pages.remove(target);
          });
        }
        controller.selectPage(target);
      },
    );
    final themed = LauncherThemeSurfaceHost(
      key: ValueKey((executable, page)),
      theme: executable,
      surface: surface,
      page: page.name,
      readStorageChange: () =>
          controller.themeStorageChange(executable.package.storageId),
      readPluginRevision: bridge.pluginRevision,
      onThemeRequest: bridge.call,
      onThemeAsyncRequest: bridge.callAsync,
      stateChanges: controller,
      onNavigate: (name) {
        for (final target in LauncherPage.values) {
          if (target.name == name) {
            controller.selectPage(target);
            return;
          }
        }
      },
    );
    if (surface.mode == 'overlay') {
      return Stack(
        fit: StackFit.expand,
        children: <Widget>[builtIn, themed],
      );
    }
    return themed;
  }
}

class LauncherThemeBackdrop extends StatelessWidget {
  const LauncherThemeBackdrop({
    super.key,
    required this.executableTheme,
    this.imageProviderForPath,
  });

  final LauncherExecutableTheme? executableTheme;
  final ImageProvider<Object> Function(String path)? imageProviderForPath;

  @override
  Widget build(BuildContext context) {
    final theme = LauncherTheme.of(context);
    final config = theme.config;
    final colors = theme.colors;
    final executable = executableTheme;
    final htmlWallpaper = executable?.backgroundHtmlPath;
    if (htmlWallpaper != null) {
      return Stack(
        fit: StackFit.expand,
        children: <Widget>[
          IgnorePointer(
            child: Opacity(
              opacity: executable!.package.backgroundOpacity,
              child: _ThemeHtmlWallpaper(
                key: ObjectKey(executable),
                theme: executable,
              ),
            ),
          ),
          ColoredBox(color: colors.backdropTint),
        ],
      );
    }
    final path = executable?.backgroundPath ?? config.backdrop as String;
    final bytes = executable?.resources[executable.package.backgroundImage];
    final ImageProvider<Object>? image = path.isEmpty
        ? null
        : imageProviderForPath?.call(path) ??
            (bytes == null ? FileImage(File(path)) : MemoryImage(bytes));
    if (image == null) return ColoredBox(color: colors.bg);
    final fit = switch (config.backdropFit as String) {
      'fill' => BoxFit.cover,
      'stretch' => BoxFit.fill,
      'uniform' => BoxFit.contain,
      'contain' => BoxFit.contain,
      'cover' => BoxFit.cover,
      'none' => BoxFit.none,
      _ => BoxFit.cover,
    };
    final themedFit = switch (executable?.package.backgroundFit) {
      'fill' => BoxFit.cover,
      'stretch' => BoxFit.fill,
      'uniform' || 'contain' => BoxFit.contain,
      'none' => BoxFit.none,
      'cover' || null || '' => fit,
      _ => fit,
    };
    final themeOpacity = executable?.package.backgroundOpacity ?? 1.0;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        Opacity(
          opacity: themeOpacity,
          child: Transform.scale(
            scale: 1.06,
            child: ImageFiltered(
              imageFilter: ImageFilter.blur(
                sigmaX: (config.backdropBlur as num).toDouble() +
                    (executable?.package.backgroundBlur ?? 0),
                sigmaY: (config.backdropBlur as num).toDouble() +
                    (executable?.package.backgroundBlur ?? 0),
              ),
              enabled: (config.backdropBlur as num) > 0 ||
                  (executable?.package.backgroundBlur ?? 0) > 0,
              child: Image(
                  image: image,
                  fit: themedFit,
                  errorBuilder: (_, __, ___) => ColoredBox(color: colors.bg)),
            ),
          ),
        ),
        ColoredBox(color: colors.backdropTint),
      ],
    );
  }
}

class _ThemeHtmlWallpaper extends StatefulWidget {
  const _ThemeHtmlWallpaper({
    super.key,
    required this.theme,
  });

  final LauncherExecutableTheme theme;

  @override
  State<_ThemeHtmlWallpaper> createState() => _ThemeHtmlWallpaperState();
}

class _ThemeHtmlWallpaperState extends State<_ThemeHtmlWallpaper> {
  late final _script =
      widget.theme.sources[widget.theme.package.backgroundScript];
  bool _failed = false;

  void _fallback() {
    if (mounted && !_failed) setState(() => _failed = true);
  }

  @override
  Widget build(BuildContext context) =>
      _failed ? const SizedBox.shrink() : _view;

  late final _view = buildThemeWebView(
    document:
        ThemeWebDocument(widget.theme, widget.theme.package.backgroundHtml),
    transparent: true,
    onCreated: (_) => mounted && !_failed,
    onLoadFailure: _fallback,
    onReceivedError: (_, request, error) {
      if (request.isForMainFrame ?? false) _fallback();
    },
    onLoadStop: (controller, url) async {
      final script = _script;
      if (script != null && script.trim().isNotEmpty) {
        try {
          await controller.evaluateJavascript(source: script);
        } catch (_) {
          _fallback();
        }
      }
    },
  );
}

// 即使主题把前景和背景设为同色，固定操作也必须可辨认。
Color _readableInk(Color ink, Color background,
    {double minimum = LauncherThemePackage.textContrast}) {
  if (contrastRatio(ink, background) >= minimum) {
    return ink;
  }
  return background.computeLuminance() > 0.179 ? Colors.black : Colors.white;
}

class _TopBar extends StatelessWidget {
  const _TopBar(
      {required this.controller,
      this.openNative,
      this.announcementUnread = 0,
      this.integrated = false,
      this.onRecover,
      this.onAnnouncements});
  final bool integrated;
  final VoidCallback? onRecover;
  final ValueChanged<LauncherPage>? openNative;
  final LauncherAppController controller;
  final int announcementUnread;
  final VoidCallback? onAnnouncements;

  @override
  Widget build(BuildContext context) => LauncherSelector(
        controller: controller,
        select: (c) => (
          c.snapshot,
          c.isBusy,
          c.kernelOwned,
          c.config.isDark,
          c.version,
          c.api.usesDesktopIpc
        ),
        builder: _buildBar,
      );

  Widget _buildBar(BuildContext context) {
    final theme = LauncherTheme.of(context);
    final colors = theme.colors;
    final chrome = theme.tokens;
    final snap = controller.snapshot;
    final running = snap.nodeUp || controller.kernelOwned;
    final localIpc = controller.api.usesDesktopIpc ||
        controller.api.localIpcResolver != null;
    final dense = integrated || MediaQuery.sizeOf(context).width < 1120;
    final skin = integrated
        ? const ThemeTopBar()
        : controller.activeExecutableTheme?.topBar ?? const ThemeTopBar();
    final bar = skin['bar'];
    final base = bar.background ?? colors.bgTop;
    final logo = skin['logo'];
    final status = skin['status'];
    Widget caption(String slot, String text, bool brand) {
      final paint = skin[slot];
      final background = paint.background ?? (brand ? base : colors.surface3);
      final ink = _readableInk(
          paint.color ?? bar.color ?? (brand ? colors.text : colors.muted),
          background);
      return Container(
        // 只限制主题长文案的上限，默认品牌和版本仍按内容紧贴排列。
        constraints: BoxConstraints(maxWidth: dense ? 80 : 160),
        decoration: BoxDecoration(
            color: paint.background ?? (brand ? null : colors.surface3),
            borderRadius: BorderRadius.circular(paint.radius ?? 6)),
        padding: brand
            ? EdgeInsets.zero
            : const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        child: brand
            ? H2(text, role: 'brand', color: ink, maxLines: 1)
            : Small(text, color: ink, maxLines: 1),
      );
    }

    // 主题给系统按钮预留的是固定区域。空间不足时整组适配，避免电源键滚到视口外。
    Widget fitActions({required Widget child}) => integrated
        ? FittedBox(fit: BoxFit.scaleDown, child: child)
        : SingleChildScrollView(scrollDirection: Axis.horizontal, child: child);

    return Container(
      key: const ValueKey('launcher-top-bar'),
      height: integrated ? null : LauncherTokens.topBarHeight,
      padding: EdgeInsets.symmetric(horizontal: integrated ? 5 : 20),
      decoration: integrated
          ? null
          : BoxDecoration(
              color: bar.background ?? colors.bgTop,
              border: Border(bottom: BorderSide(color: colors.line))),
      child: LayoutBuilder(
          builder: (context, constraints) => fitActions(
              child: ConstrainedBox(
                  constraints: BoxConstraints(
                      minWidth: !integrated && constraints.maxWidth < 480
                          ? 480
                          : constraints.maxWidth),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: <Widget>[
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        if (!integrated) ...[
                          Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(
                                  logo.radius ?? chrome.radius(11)),
                              color: logo.background ?? colors.accent,
                            ),
                            child: Icon(_brandIcon(chrome.topBarBrandIcon),
                                color: _readableInk(logo.color ?? colors.bg,
                                    logo.background ?? colors.accent,
                                    minimum:
                                        LauncherThemePackage.accentContrast),
                                size: chrome.font('icon', 22, 'size')),
                          ),
                          const SizedBox(width: 11),
                          caption(
                              'brand',
                              skin['brand'].label ?? chrome.topBarBrandTitle,
                              true),
                          if (!dense) ...<Widget>[
                            const SizedBox(width: 9),
                            caption(
                                'version',
                                controller.version.isEmpty
                                    ? '版本未知'
                                    : 'v${controller.version}',
                                false),
                          ],
                          const SizedBox(width: 16),
                          Container(width: 1, height: 20, color: colors.line),
                          const SizedBox(width: 16),
                        ],
                        LauncherMenu<String>(
                          tooltip: '查看内核、桥接与微信状态',
                          menuWidth: 320,
                          onSelected: (value) {
                            if (value == 'recover') onRecover?.call();
                            if (value == 'bridge') {
                              (openNative ??
                                  controller.selectPage)(LauncherPage.bridge);
                            }
                            if (value == 'diag') {
                              (openNative ?? controller.selectPage)(
                                  LauncherPage.diagnostics);
                            }
                          },
                          items: [
                            LauncherMenuItem<String>(
                              enabled: false,
                              child: SizedBox(
                                width: 286,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    _PopupStatusRow(
                                      color: snap.nodeReady
                                          ? colors.ok
                                          : snap.nodeUp
                                              ? colors.warn
                                              : colors.idle,
                                      title: '内核',
                                      value: snap.nodeLabel,
                                      detail: snap.nodeUp
                                          ? '${snap.externalNode ? '外部进程 · ' : ''}${localIpc ? '本地连接' : '端口 ${snap.port}'}${snap.provider.isEmpty ? '' : ' · ${snap.provider}/${snap.model}'}'
                                          : '点顶栏「启动」',
                                    ),
                                    const SizedBox(height: 12),
                                    _PopupStatusRow(
                                      color: snap.bridgeOnline
                                          ? colors.ok
                                          : snap.nodeUp
                                              ? colors.warn
                                              : colors.idle,
                                      title: '桥接',
                                      value: snap.bridgeLabel,
                                      detail: controller
                                              .platform.bridgeSupported
                                          ? snap.bridgeSummary(
                                              windows:
                                                  controller.platform.isWindows)
                                          : '当前平台暂无成熟桥接',
                                    ),
                                    const SizedBox(height: 12),
                                    _PopupStatusRow(
                                      color: snap.wechatOnline
                                          ? colors.ok
                                          : colors.idle,
                                      title: '微信',
                                      value: snap.wechatLabel,
                                      detail: snap.wechatOnline
                                          ? '桥接已识别微信'
                                          : '等待桥接识别登录窗口',
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const LauncherMenuItem.divider(),
                            const LauncherMenuItem<String>(
                                value: 'bridge', child: Small('打开微信桥接')),
                            const LauncherMenuItem<String>(
                                value: 'diag', child: Small('打开诊断')),
                            if (onRecover != null) ...[
                              const LauncherMenuItem.divider(),
                              LauncherMenuItem<String>(
                                  enabled: false,
                                  child: Small('鲸鲸  ${controller.version}')),
                              const LauncherMenuItem<String>(
                                  value: 'recover', child: Small('恢复与管理主题')),
                            ],
                          ],
                          child: Container(
                            height: 32,
                            padding: EdgeInsets.symmetric(
                                horizontal: integrated ? 5 : 11),
                            decoration: BoxDecoration(
                              color: integrated
                                  ? Colors.transparent
                                  : status.background ?? colors.ghostBg,
                              border: integrated
                                  ? null
                                  : Border.all(color: colors.line),
                              borderRadius: BorderRadius.circular(
                                  status.radius ?? LauncherTokens.radiusButton),
                            ),
                            child: Row(
                              children: <Widget>[
                                Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(
                                    color: snap.nodeReady
                                        ? colors.ok
                                        : snap.nodeUp
                                            ? colors.warn
                                            : colors.idle,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                SizedBox(width: integrated ? 4 : 8),
                                Text(
                                    dense
                                        ? (running ? '运行中' : '未启动')
                                        : (running ? '内核运行中' : '内核未启动'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        color: _readableInk(
                                            status.color ??
                                                bar.color ??
                                                colors.text2,
                                            status.background ??
                                                Color.alphaBlend(
                                                    colors.ghostBg, base)),
                                        fontSize: LauncherTokens.body,
                                        fontWeight: FontWeight.w600)),
                                SizedBox(width: integrated ? 4 : 8),
                                Icon(Icons.keyboard_arrow_down,
                                    size: 14, color: colors.muted),
                              ],
                            ),
                          ),
                        ),
                      ]),
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        for (final action
                            in const LauncherChromeTokens().topBarActions)
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 148),
                            child: _actionWidget(
                                context, action, dense, running, skin),
                          ),
                      ]),
                    ],
                  )))),
    );
  }

  Widget _actionWidget(BuildContext context, String action, bool dense,
      bool running, ThemeTopBar skin) {
    final paint = skin[action == 'power' && running ? 'stop' : action];
    final base =
        skin['bar'].background ?? LauncherTheme.of(context).colors.bgTop;
    switch (action) {
      case 'announcement':
        return _TopIcon(
          paint: paint,
          base: base,
          foreground: skin['bar'].color,
          icon: Icons.notifications_none_rounded,
          tooltip:
              announcementUnread > 0 ? '通知（$announcementUnread 条未读）' : '通知',
          badge: announcementUnread,
          onTap: onAnnouncements ??
              () => showAnnouncementDialog(
                    context,
                    load: () => LauncherAnnouncements(
                            controller.platform.dataDirectory,
                            rootDirectory: controller.platform.rootDirectory,
                            version: controller.version)
                        .load(),
                    onCheckUpdate: () => showUpdateDialog(context, controller),
                  ),
        );
      case 'settings':
        return _TopIcon(
          paint: paint,
          base: base,
          foreground: skin['bar'].color,
          icon: Icons.settings_outlined,
          tooltip: '设置',
          onTap: () =>
              (openNative ?? controller.selectPage)(LauncherPage.settings),
        );
      case 'theme':
        final target = controller.config.isDark ? '浅色' : '深色';
        return _TopIcon(
          paint: paint,
          base: base,
          foreground: skin['bar'].color,
          icon: controller.config.isDark
              ? Icons.dark_mode_outlined
              : Icons.light_mode_outlined,
          tooltip: controller.usesNativeAppearance
              ? '切换$target'
              : '切换内置外观为$target（恢复内置后生效）',
          onTap: controller.toggleTheme,
        );
      case 'restart':
        return _TopIcon(
          paint: paint,
          base: base,
          foreground: skin['bar'].color,
          icon: Icons.restart_alt_rounded,
          tooltip: '重启',
          label: dense ? null : paint.label ?? '重启',
          onTap: controller.isBusy
              ? null
              : () async {
                  final ok = await _confirmLauncherRestart(context);
                  if (ok) await controller.restartAll();
                },
        );
      case 'power':
        return Padding(
          padding: EdgeInsets.only(left: integrated ? 4 : 8),
          child: _TopIcon(
            paint: integrated
                ? controller.activeExecutableTheme
                        ?.topBar[running ? 'stop' : 'power'] ??
                    paint
                : paint,
            base: skin['bar'].background ??
                LauncherTheme.of(context).colors.bgTop,
            primary: true,
            tooltip: running ? '停止' : '启动',
            label: dense ? null : paint.label ?? (running ? '停止' : '启动'),
            icon: Icons.power_settings_new_rounded,
            onTap: controller.isBusy
                ? null
                : () async {
                    if (running) {
                      await controller.stopAll();
                    } else {
                      await controller.startAll();
                    }
                  },
          ),
        );
      default:
        return const SizedBox.shrink();
    }
  }
}

class _PopupStatusRow extends StatelessWidget {
  const _PopupStatusRow({
    required this.color,
    required this.title,
    required this.value,
    required this.detail,
  });
  final Color color;
  final String title;
  final String value;
  final String detail;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          margin: const EdgeInsets.only(top: 5),
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(children: <Widget>[
                ValueText(title, bold: false),
                const SizedBox(width: 8),
                ValueText(value),
              ]),
              const SizedBox(height: 3),
              Small(detail),
            ],
          ),
        ),
      ],
    );
  }
}

class _TopIcon extends StatelessWidget {
  const _TopIcon(
      {required this.icon,
      required this.tooltip,
      required this.paint,
      required this.base,
      this.foreground,
      this.primary = false,
      this.label,
      this.badge = 0,
      this.onTap});
  final IconData icon;
  final TopBarPaint paint;
  final Color base;
  final Color? foreground;
  final bool primary;
  final String tooltip;
  final String? label;
  final int badge;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = LauncherTheme.of(context);
    final colors = theme.colors;
    final tokens = theme.tokens;
    if (primary) {
      // 通用按钮的透明样式不能移除电源键用于对比度计算的底色。
      final background = paint.background ?? colors.primaryBg;
      return Tooltip(
        message: tooltip,
        child: LauncherButton(
          label ?? tooltip,
          icon: icon,
          kind: LauncherButtonKind.primary,
          showLabel: label != null,
          padding: label == null
              ? const EdgeInsets.symmetric(horizontal: 8, vertical: 6)
              : null,
          minWidth: label == null ? 34 : null,
          backgroundColor: background,
          foregroundColor: _readableInk(
              paint.color ?? foreground ?? colors.primaryFg,
              Color.alphaBlend(background, base)),
          borderRadius: paint.radius,
          onPressed: onTap,
        ),
      );
    }
    final bg = paint.background ?? Colors.transparent;
    final fg = _readableInk(
        paint.color ?? foreground ?? colors.text2, Color.alphaBlend(bg, base));
    final radius = BorderRadius.circular(paint.radius ?? 8);
    final iconSize = tokens.font('icon', 19, 'size');
    return Tooltip(
      message: tooltip,
      child: Material(
        color: bg,
        borderRadius: radius,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          child: Opacity(
            opacity: onTap == null ? .55 : 1,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: iconSize,
                    height: iconSize,
                    child: Stack(
                      clipBehavior: Clip.none,
                      alignment: Alignment.center,
                      children: [
                        Icon(icon, size: iconSize, color: fg),
                        if (badge > 0)
                          Positioned(
                            key: const ValueKey('announcement-badge'),
                            right: -3,
                            top: -3,
                            child: Container(
                              constraints: const BoxConstraints(minWidth: 16),
                              height: 16,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 3),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: colors.bad,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                    color: Color.alphaBlend(bg, base),
                                    width: 1),
                              ),
                              child: Text(
                                badge > 9 ? '9+' : '$badge',
                                maxLines: 1,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 9,
                                  fontWeight: FontWeight.w700,
                                  height: 1,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (label != null) ...[
                    const SizedBox(width: 5),
                    Flexible(
                        child: Text(label!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: fg,
                                fontSize: tokens.font(
                                    'control', LauncherTokens.body, 'size'),
                                fontWeight:
                                    tokens.fontWeight('control', 500)))),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.controller, required this.compact});
  final LauncherAppController controller;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    void site() => openLauncherTutorial(context);
    void sponsor() => openLauncherSponsor(context);
    void update() => showUpdateDialog(context, controller);
    final colors = LauncherTheme.of(context).colors;
    final chrome = LauncherTheme.of(context).tokens;
    final width =
        compact ? LauncherTokens.compactSidebarWidth : chrome.navigationWidth;
    final height = MediaQuery.sizeOf(context).height;
    final denseDesktop = height < 800 || height >= 900;
    String groupKey(String group) => switch (group) {
          '工作台' => 'workspace',
          '连接' => 'connection',
          _ => 'system',
        };
    const groups = <String>['工作台', '连接', '系统'];
    return Container(
      width: width,
      color: colors.bgNav,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(height: denseDesktop ? 8 : 16),
          Expanded(
            child: SingleChildScrollView(
              padding: EdgeInsets.symmetric(horizontal: compact ? 9 : 13),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (final group in groups) ...<Widget>[
                    if (!compact)
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                            9,
                            group == '工作台'
                                ? 0
                                : denseDesktop
                                    ? 9
                                    : 17,
                            6,
                            denseDesktop ? 5 : 7),
                        child: Text(
                          chrome.navigationGroupLabels[groupKey(group)] ??
                              group,
                          style: TextStyle(
                            color: colors.dim,
                            fontSize:
                                chrome.font('navigationGroup', 10, 'size'),
                            fontWeight:
                                chrome.fontWeight('navigationGroup', 700),
                            letterSpacing: chrome.font(
                                'navigationGroup', .35, 'letterSpacing'),
                          ),
                        ),
                      )
                    else if (group != '工作台')
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 9),
                        child: Container(height: 1, color: colors.line),
                      ),
                    for (final page
                        in LauncherPage.values.where((p) => p.group == group))
                      _NavItem(
                        page: page,
                        selected: controller.page == page,
                        compact: compact,
                        dense: denseDesktop,
                        onTap: () => controller.selectPage(page),
                      ),
                  ],
                ],
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(compact ? 9 : 13,
                denseDesktop ? 6 : 10, compact ? 9 : 13, denseDesktop ? 7 : 12),
            child: compact
                ? Column(children: <Widget>[
                    _MiniLink(
                        icon: Icons.public, tooltip: '官网/教程', onTap: site),
                    const SizedBox(height: 6),
                    _MiniLink(
                        icon: Icons.favorite_border,
                        tooltip: '赞助',
                        onTap: sponsor),
                    const SizedBox(height: 6),
                    _MiniLink(
                        icon: Icons.system_update_alt,
                        tooltip: '检查更新',
                        onTap: update),
                  ])
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Container(height: 1, color: colors.line),
                      const SizedBox(height: 10),
                      LauncherChip(label: '官网/教程', onTap: site),
                      const SizedBox(height: 6),
                      Row(children: <Widget>[
                        Expanded(
                            flex: 2,
                            child: LauncherChip(label: '赞助', onTap: sponsor)),
                        const SizedBox(width: 6),
                        Expanded(
                            flex: 3,
                            child: LauncherChip(label: '检查更新', onTap: update)),
                      ]),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.page,
    required this.selected,
    required this.compact,
    required this.dense,
    required this.onTap,
  });
  final LauncherPage page;
  final bool selected;
  final bool compact;
  final bool dense;
  final VoidCallback onTap;

  IconData get _defaultIcon => switch (page) {
        LauncherPage.status => Icons.dashboard_outlined,
        LauncherPage.persona => Icons.person_outline,
        LauncherPage.stickers => Icons.photo_library_outlined,
        LauncherPage.voice => Icons.mic_none_rounded,
        LauncherPage.moments => Icons.camera_alt_outlined,
        LauncherPage.reminders => Icons.notifications_active_outlined,
        LauncherPage.bridge => Icons.chat_bubble_outline_rounded,
        LauncherPage.diagnostics => Icons.monitor_heart_outlined,
        LauncherPage.plugins => Icons.storefront_outlined,
        LauncherPage.themes => Icons.palette_outlined,
        LauncherPage.settings => Icons.settings_outlined,
      };

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    final chrome = LauncherTheme.of(context).tokens;
    final label = chrome.navigationItemLabels[page.name] ?? page.label;
    final icon =
        _navigationIcon(chrome.navigationItemIcons[page.name]) ?? _defaultIcon;
    final navRadius = chrome.navigationStyle == 'pill'
        ? 999.0
        : chrome.navigationStyle == 'tile'
            ? 2.0
            : 8.0;
    final shape =
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(navRadius));
    return Padding(
      padding: EdgeInsets.only(bottom: dense ? 2 : 4),
      child: Tooltip(
        message: compact ? label : '',
        child: Material(
          color: selected && chrome.navigationStyle != 'underline'
              ? colors.accentDim
              : Colors.transparent,
          shape: shape,
          child: InkWell(
            onTap: onTap,
            customBorder: shape,
            hoverColor: colors.hover,
            child: SizedBox(
              height: MediaQuery.sizeOf(context).height < 730
                  ? 34
                  : compact
                      ? 46
                      : dense
                          ? 38
                          : 42,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: compact ? 0 : 11),
                child: Row(
                  mainAxisAlignment: compact
                      ? MainAxisAlignment.center
                      : MainAxisAlignment.start,
                  children: <Widget>[
                    Icon(icon,
                        size: chrome.font('icon', 19, 'size'),
                        color: selected ? colors.accent : colors.muted),
                    if (!compact &&
                        LauncherTheme.of(context)
                            .tokens
                            .navigationLabels) ...<Widget>[
                      const SizedBox(width: 11),
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: selected ? colors.text : colors.text2,
                            fontSize: LauncherTheme.of(context).tokens.font(
                                'navigation', LauncherTokens.body, 'size'),
                            fontWeight: selected
                                ? chrome.fontWeight('navigation', 600)
                                : chrome.fontWeight('navigation', 400),
                            height:
                                chrome.font('navigation', 1.2, 'lineHeight'),
                            letterSpacing:
                                chrome.font('navigation', 0, 'letterSpacing'),
                          ),
                        ),
                      ),
                      if (selected && chrome.navigationStyle == 'underline')
                        Container(width: 3, height: 22, color: colors.accent),
                      if (selected && chrome.navigationStyle != 'underline')
                        Container(
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(
                                color: colors.accent, shape: BoxShape.circle)),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

IconData? _navigationIcon(String? name) => switch (name) {
      'dashboard' => Icons.dashboard_outlined,
      'person' => Icons.person_outline,
      'stickers' => Icons.photo_library_outlined,
      'voice' => Icons.mic_none_rounded,
      'moments' => Icons.camera_alt_outlined,
      'reminders' => Icons.notifications_active_outlined,
      'bridge' => Icons.chat_bubble_outline_rounded,
      'diagnostics' => Icons.monitor_heart_outlined,
      'plugins' => Icons.extension_outlined,
      'settings' => Icons.settings_outlined,
      _ => null,
    };

IconData _brandIcon(String name) => switch (name) {
      'water' => Icons.water_rounded,
      'star' => Icons.star_rounded,
      'heart' => Icons.favorite_rounded,
      'sparkle' => Icons.auto_awesome_rounded,
      'leaf' => Icons.eco_rounded,
      'whale' => Icons.water_rounded,
      _ => Icons.waves_rounded,
    };

class _BottomNavigation extends StatelessWidget {
  const _BottomNavigation({required this.controller});
  final LauncherAppController controller;
  @override
  Widget build(BuildContext context) {
    final c = LauncherTheme.of(context).colors;
    return Container(
      height: 58,
      decoration: BoxDecoration(
          color: c.bgNav, border: Border(top: BorderSide(color: c.line))),
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
        for (final page in LauncherPage.values)
          Expanded(
              child: _NavItem(
                  page: page,
                  selected: controller.page == page,
                  compact: !LauncherTheme.of(context).tokens.navigationLabels,
                  dense: true,
                  onTap: () => controller.selectPage(page))),
      ]),
    );
  }
}

class _MiniLink extends StatelessWidget {
  const _MiniLink(
      {required this.icon, required this.tooltip, required this.onTap});
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(7),
        child: Container(
          height: 28,
          decoration: BoxDecoration(
            border: Border.all(color: colors.line),
            borderRadius: BorderRadius.circular(7),
          ),
          child: Icon(icon, size: 14, color: colors.muted),
        ),
      ),
    );
  }
}

class _Footer extends StatelessWidget {
  const _Footer({required this.controller});
  final LauncherAppController controller;

  @override
  Widget build(BuildContext context) => LauncherSelector(
        controller: controller,
        select: (c) => (c.statusText, c.isBusy),
        builder: _buildFooter,
      );

  Widget _buildFooter(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return Container(
      height: LauncherTokens.bottomBarHeight,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: colors.bgFoot,
        border: Border(top: BorderSide(color: colors.line)),
      ),
      child: Row(
        children: <Widget>[
          Expanded(child: Small(controller.statusText, maxLines: 1)),
          if (controller.isBusy) ...<Widget>[
            const SizedBox(width: 8),
            SizedBox(
              width: 11,
              height: 11,
              child: CircularProgressIndicator(
                  strokeWidth: 1.5, color: colors.accent),
            ),
          ],
        ],
      ),
    );
  }
}
