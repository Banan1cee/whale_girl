import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:material_ui/material_ui.dart';

import '../../data/theme/launcher_executable_theme.dart';

/// 激活时切换权限，首屏完成时才撤掉遮罩。两者不能混用。
class ThemePresentation {
  static final _signals = Expando<Completer<void>>();
  static void signal(LauncherExecutableTheme theme) {
    final done = _signals[theme] ??= Completer<void>();
    if (!done.isCompleted) done.complete();
  }

  static Future<void> wait(LauncherExecutableTheme? theme) async {
    await WidgetsBinding.instance.endOfFrame;
    if (theme?.fullSurface != null) {
      final done = _signals[theme!] ??= Completer<void>();
      await done.future.timeout(const Duration(seconds: 4), onTimeout: () {});
      await WidgetsBinding.instance.endOfFrame;
    }
  }
}

/// 只保留上一帧的像素，不在切换时同时运行两份业务页面。
class ThemeCurtain extends StatefulWidget {
  const ThemeCurtain(
      {super.key,
      required this.identity,
      required this.target,
      required this.child});
  final Object? identity;
  final LauncherExecutableTheme? target;
  final Widget child;
  @override
  State<ThemeCurtain> createState() => _ThemeCurtainState();
}

class _ThemeCurtainState extends State<ThemeCurtain>
    with SingleTickerProviderStateMixin {
  final _capture = GlobalKey();
  late final _fade = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 185));
  ui.Image? _image;
  int _serial = 0;
  @override
  void didUpdateWidget(ThemeCurtain oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(widget.identity, oldWidget.identity)) return;
    final serial = ++_serial;
    _fade.stop();
    final box = _capture.currentContext?.findRenderObject();
    if (_image == null &&
        box is RenderRepaintBoundary &&
        box.hasSize &&
        !box.size.isEmpty) {
      try {
        final ratio = View.of(context).devicePixelRatio;
        _image = box.toImageSync(pixelRatio: ratio.clamp(1.0, 2.0));
      } on Object {
        // 切换显卡或窗口最小化时，旧纹理可能不再可读。
        return;
      }
    }
    if (_image == null) return;
    _fade.value = 1;
    unawaited(_reveal(serial));
  }

  Future<void> _reveal(int serial) async {
    await ThemePresentation.wait(widget.target);
    if (!mounted || serial != _serial) return;
    if (!MediaQuery.disableAnimationsOf(context)) await _fade.reverse();
    if (!mounted || serial != _serial) return;
    final previous = _image;
    setState(() => _image = null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      previous?.dispose();
    });
  }

  @override
  void dispose() {
    _fade.dispose();
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(fit: StackFit.expand, children: [
        RepaintBoundary(key: _capture, child: widget.child),
        if (_image != null)
          AbsorbPointer(
              child: FadeTransition(
                  opacity: _fade,
                  child: RawImage(image: _image, fit: BoxFit.fill)))
      ]);
}
