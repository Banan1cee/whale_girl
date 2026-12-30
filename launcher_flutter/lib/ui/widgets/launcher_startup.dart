import 'dart:async';
import 'package:material_ui/material_ui.dart';

import '../../data/theme/launcher_executable_theme.dart';
import 'launcher_theme_surface.dart';
import 'theme_presentation.dart';

class LauncherStartup extends StatefulWidget {
  const LauncherStartup(
      {super.key,
      this.step,
      required this.initialize,
      required this.loadPage,
      required this.activeTheme,
      required this.child});
  final ValueNotifier<int>? step;
  final Future<void> Function() initialize;
  final Future<LauncherExecutableTheme?> Function() loadPage;
  final LauncherExecutableTheme? Function() activeTheme;
  final Widget child;
  @override
  State<LauncherStartup> createState() => _LauncherStartupState();
}

class _LauncherStartupState extends State<LauncherStartup> {
  LauncherExecutableTheme? _page;
  bool _built = false, _show = true, _failed = false;
  @override
  void initState() {
    super.initState();
    widget.step?.addListener(_changed);
    unawaited(_start());
  }

  void _changed() {
    if (mounted && _show) setState(() {});
  }

  @override
  void dispose() {
    widget.step?.removeListener(_changed);
    super.dispose();
  }

  Future<void> _start() async {
    unawaited(_load());
    try {
      await widget.initialize();
    } on Object catch (error, stack) {
      FlutterError.reportError(
          FlutterErrorDetails(exception: error, stack: stack));
      if (mounted) setState(() => _failed = true);
      return;
    }
    if (!mounted) return;
    setState(() => _built = true);
    await ThemePresentation.wait(widget.activeTheme());
    if (mounted) setState(() => _show = false);
  }

  Future<void> _load() async {
    try {
      final page = await widget.loadPage();
      if (mounted && _show && page != null) setState(() => _page = page);
    } on Object {
      // 加载页失败时仍由默认动画覆盖初始化，不让插件阻塞启动。
    }
  }

  @override
  Widget build(BuildContext context) => Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(fit: StackFit.expand, children: [
        if (_built) widget.child,
        if (_show)
          KeyedSubtree(
              key: const ValueKey('startup-cover'),
              child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  home: Scaffold(
                      body: Stack(fit: StackFit.expand, children: [
                    _StartupArtwork(
                        failed: _failed,
                        step: _built ? 3 : widget.step?.value ?? 0),
                    if (_page != null && !_failed)
                      ExcludeFocus(
                          child: IgnorePointer(
                              child: LauncherThemeSurfaceHost(
                                  theme: _page!,
                                  surface: _page!.surfaces.single,
                                  page: 'startup',
                                  startupStep:
                                      _built ? 3 : widget.step?.value ?? 0,
                                  onNavigate: (_) {},
                                  onThemeRequest: (_) => {
                                        'ok': false,
                                        'error': {'code': 'PERMISSION_DENIED'}
                                      },
                                  onThemeFailure: () => scheduleMicrotask(() {
                                        if (mounted) {
                                          setState(() => _page = null);
                                        }
                                      })))),
                  ]))))
      ]));
}

class _StartupArtwork extends StatelessWidget {
  const _StartupArtwork({required this.failed, required this.step});
  final bool failed;
  final int step;
  @override
  Widget build(BuildContext context) {
    const labels = ['正在准备工作台', '正在加载外观与主题', '正在连接本地服务', '正在绘制工作台'];
    final reduced = MediaQuery.disableAnimationsOf(context);
    return ColoredBox(
        color: const Color(0xff19191e),
        child: Center(
            child: SizedBox(
                width: 248,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Container(
                      width: 76,
                      height: 76,
                      decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(21),
                          boxShadow: const [
                            BoxShadow(
                                color: Color(0x304b63fb),
                                blurRadius: 30,
                                offset: Offset(0, 8))
                          ]),
                      child: ClipRRect(
                          borderRadius: BorderRadius.circular(21),
                          child: Image.asset('assets/branding/app.png',
                              fit: BoxFit.cover))),
                  const SizedBox(height: 20),
                  const Text('鲸鲸',
                      style: TextStyle(
                          fontSize: 22,
                          letterSpacing: 2,
                          fontWeight: FontWeight.w600,
                          color: Color(0xfff6f6fb))),
                  const SizedBox(height: 26),
                  ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: TweenAnimationBuilder<double>(
                          tween: Tween(begin: 0, end: step / 4),
                          duration: Duration(milliseconds: reduced ? 0 : 170),
                          curve: Curves.easeOut,
                          builder: (_, value, child) => LinearProgressIndicator(
                              value: value,
                              minHeight: 3,
                              color: const Color(0xffa397ff),
                              backgroundColor: const Color(0xff393941)))),
                  const SizedBox(height: 13),
                  Text(failed ? '启动失败，请以安全模式重试' : labels[step],
                      style: const TextStyle(
                          fontSize: 13, color: Color(0xffb1b1bd))),
                ]))));
  }
}
