import 'dart:async';
import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';

import '../../data/theme/launcher_executable_theme.dart';
import 'launcher_theme_surface.dart';
import 'theme_presentation.dart';

class LauncherStartup extends StatefulWidget {
  const LauncherStartup(
      {super.key,
      required this.initialize,
      required this.loadPage,
      required this.activeTheme,
      required this.child});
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
    unawaited(_start());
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
                    _StartupArtwork(failed: _failed),
                    if (_page != null && !_failed)
                      ExcludeFocus(
                          child: IgnorePointer(
                              child: LauncherThemeSurfaceHost(
                                  theme: _page!,
                                  surface: _page!.surfaces.single,
                                  page: 'startup',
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

class _StartupArtwork extends StatefulWidget {
  const _StartupArtwork({required this.failed});
  final bool failed;
  @override
  State<_StartupArtwork> createState() => _StartupArtworkState();
}

class _StartupArtworkState extends State<_StartupArtwork>
    with SingleTickerProviderStateMixin {
  late final _turn = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1800));
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _turn.stop();
    } else if (!_turn.isAnimating) {
      _turn.repeat();
    }
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DecoratedBox(
      decoration: const BoxDecoration(
          gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
            Color(0xffe6f2ff),
            Color(0xfffcfaf5),
            Color(0xffffe6d5)
          ])),
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        RepaintBoundary(
            child: RotationTransition(
                turns: _turn,
                child: CustomPaint(
                    size: const Size.square(88), painter: _Orbit()))),
        const SizedBox(height: 22),
        const Text('鲸鲸',
            style: TextStyle(
                fontSize: 27,
                fontWeight: FontWeight.w700,
                letterSpacing: 4,
                color: Color(0xff10234a))),
        const SizedBox(height: 8),
        Text(widget.failed ? '启动失败，请关闭窗口后以安全模式重试' : '正在准备工作台',
            style: const TextStyle(fontSize: 14, color: Color(0xff435772)))
      ]));
}

class _Orbit extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = const Color(0xff1853ed);
    canvas.drawArc(const Rect.fromLTWH(4, 4, 80, 80), 0, math.pi, true, p);
    p.color = const Color(0xffff6137);
    canvas.drawCircle(const Offset(62, 24), 15, p);
    p.color = const Color(0xfff6c42d);
    canvas.drawRect(const Rect.fromLTWH(18, 16, 22, 22), p);
  }

  @override
  bool shouldRepaint(_Orbit oldDelegate) => false;
}
