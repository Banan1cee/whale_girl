import 'package:material_ui/material_ui.dart';

import '../../app/launcher_controller.dart';

/// 日志、轮询和页面切换共用控制器。只把所选字段的变化传给子树，
/// 主题、窗口尺寸等 InheritedWidget 仍由子树自己的上下文订阅。
class LauncherSelector<T> extends StatelessWidget {
  const LauncherSelector({
    super.key,
    required this.controller,
    required this.select,
    required this.builder,
  });

  final LauncherAppController controller;
  final T Function(LauncherAppController) select;
  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context) {
    T? previous;
    Widget? child;
    return ListenableBuilder(
      listenable: controller,
      builder: (_, __) {
        final value = select(controller);
        if (child == null || previous != value) {
          previous = value;
          child = Builder(builder: builder);
        }
        return child!;
      },
    );
  }
}
