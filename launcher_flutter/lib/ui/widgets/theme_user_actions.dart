import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// 业务写入沿用原版的交互，不再显示第二个授权框。只接受来自可见
/// WebView 的本机输入，不信任脚本声称的手势，也不允许一次点击批量执行命令。
class ThemeUserActions {
  static const _commands = {
    'features.execute',
    'features.invoke',
    'features.update',
    'settings.update',
    'settings.updateFields',
    'runtime.start',
    'runtime.stop',
    'runtime.restart',
    'bridge.restart',
    'persona.select',
    'persona.update',
    'persona.presets.create',
    'persona.presets.rename',
    'persona.presets.delete',
    'reminders.create',
    'reminders.cancel',
    'reminders.updateSettings',
    'voice.update',
    'moments.update',
    'stickers.rescan',
    'window.minimize',
    'window.maximize',
    'window.restore',
    'dialogs.show',
  };

  final _elapsed = Stopwatch();
  int? _pointer;
  bool _released = false;

  void _begin({bool released = false}) {
    _released = released;
    _elapsed
      ..reset()
      ..start();
  }

  void clear() {
    _pointer = null;
    _released = false;
    _elapsed.stop();
  }

  bool accept(String method, {required bool visible}) {
    if (!_commands.contains(method)) return true;
    final active = visible &&
        _elapsed.isRunning &&
        _elapsed.elapsed < const Duration(seconds: 4);
    clear();
    return active;
  }

  /// 用户在宿主弹窗确认后，允许提交紧跟着的单次业务请求。
  void confirmed() => _begin();

  /// WebKitGTK 需要原始按键交给本机输入法，Flutter 不会再收到该事件。
  void keyPressed() => _begin();

  Widget listen(Widget child) => TapRegion(
      onTapOutside: (_) => clear(),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (hasFocus) {
          // WebView2 会在按下期间或松开之后接走键盘焦点。网页的 click
          // 还在跨进程排队。失焦只作废键盘和按下阶段的许可，保留同一
          // 指针的配对。点到别处、切页、取消或执行过一次仍全部失效。
          if (!hasFocus && !_released) _elapsed.stop();
        },
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              !event.synthesized &&
              (event.logicalKey == LogicalKeyboardKey.enter ||
                  event.logicalKey == LogicalKeyboardKey.numpadEnter ||
                  event.logicalKey == LogicalKeyboardKey.space ||
                  (HardwareKeyboard.instance.isControlPressed &&
                      event.logicalKey == LogicalKeyboardKey.keyS))) {
            keyPressed();
          }
          return KeyEventResult.ignored;
        },
        child: Listener(
          onPointerDown: (event) {
            clear();
            if (event.buttons != kPrimaryButton || event.synthesized) return;
            _pointer = event.pointer;
            _begin();
          },
          onPointerUp: (event) {
            if (_pointer != event.pointer) return;
            _pointer = null;
            if (event.synthesized) {
              clear();
            } else {
              _begin(released: true);
            }
          },
          onPointerCancel: (_) => clear(),
          child: child,
        ),
      ));
}
