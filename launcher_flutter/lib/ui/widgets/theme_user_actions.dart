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
  void _begin() {
    _elapsed
      ..reset()
      ..start();
  }

  void clear() {
    _pointer = null;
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

  Widget listen(Widget child) => Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (hasFocus) {
          if (!hasFocus) clear();
        },
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.enter ||
                  event.logicalKey == LogicalKeyboardKey.numpadEnter ||
                  event.logicalKey == LogicalKeyboardKey.space ||
                  (HardwareKeyboard.instance.isControlPressed &&
                      event.logicalKey == LogicalKeyboardKey.keyS))) {
            _begin();
          }
          return KeyEventResult.ignored;
        },
        child: Listener(
          onPointerDown: (event) {
            clear();
            if ((event.buttons & 1) == 0 || event.synthesized) return;
            _pointer = event.pointer;
            _begin();
          },
          onPointerUp: (event) {
            if (_pointer == event.pointer && !event.synthesized) _begin();
            _pointer = null;
          },
          onPointerCancel: (_) => clear(),
          child: child,
        ),
      );
}
