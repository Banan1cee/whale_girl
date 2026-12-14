import 'package:material_ui/material_ui.dart';
import '../../app/launcher_theme.dart';
import 'launcher_widgets.dart';

/// 复用 WPF PluginCardLayout：320 基准宽、12 间隙、174 默认高度。
class PluginMarketGrid extends StatelessWidget {
  const PluginMarketGrid({super.key, required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final columns = ((box.maxWidth + 12) / 332).floor().clamp(1, 100);
        final width = (box.maxWidth - (columns - 1) * 12) / columns;
        return Wrap(spacing: 12, runSpacing: 12, children: [
          for (final child in children) SizedBox(width: width, child: child),
        ]);
      });
}

class PluginMarketCard extends StatelessWidget {
  const PluginMarketCard(
      {super.key,
      required this.name,
      required this.author,
      required this.version,
      required this.description,
      required this.badge,
      required this.onOpen,
      required this.primary,
      this.activity,
      this.preview,
      this.official = false});
  final String name, author, version, description;
  final Widget badge, primary;
  final Widget? activity;
  final Widget? preview;
  final VoidCallback onOpen;
  final bool official;
  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    final elements = description.characters;
    final summary =
        elements.length > 30 ? '${elements.take(29)}…' : description;
    final scale = MediaQuery.textScalerOf(context).scale(11) / 11;
    return SizedBox(
        height: 174 * scale.clamp(1, 2.5),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onOpen,
            borderRadius: BorderRadius.circular(18),
            child: LauncherCard(
                child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (preview != null)
                      Padding(
                        padding: const EdgeInsets.only(right: 10),
                        child: SizedBox(width: 48, height: 48, child: preview),
                      ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(children: [
                            Expanded(
                                child: Tooltip(
                                    message: name,
                                    child: Text(name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontSize: 17,
                                            fontWeight: FontWeight.w600,
                                            color: colors.text)))),
                            if (official)
                              const Padding(
                                  padding: EdgeInsets.only(left: 6),
                                  child: OfficialPluginBadge()),
                          ]),
                          const SizedBox(height: 2),
                          Row(children: [
                            Expanded(
                                child: Small('$author  ·  v$version',
                                    maxLines: 1)),
                            badge
                          ]),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Tooltip(
                    message: description, child: Small(summary, maxLines: 2)),
                const Spacer(),
                LayoutBuilder(
                    builder: (context, box) => Row(children: [
                          if (activity != null)
                            Expanded(child: activity!)
                          else
                            const Spacer(),
                          const SizedBox(width: 6),
                          primary,
                        ])),
              ],
            )),
          ),
        ));
  }
}

class OfficialPluginBadge extends StatelessWidget {
  const OfficialPluginBadge({super.key});
  @override
  Widget build(BuildContext context) => Tooltip(
        message: '鲸鲸维护的官方插件，不代表梗 Wiki 平台出品。',
        child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
                color: const Color(0xff1a2a47),
                border: Border.all(color: const Color(0xff86adff)),
                borderRadius: BorderRadius.circular(5)),
            child: const Text('官方',
                style: TextStyle(color: Color(0xff86adff), fontSize: 11))),
      );
}

/// 卡片动作采用 WPF 的 11 号字、10×5 内边距，避免默认按钮撑开卡片。
class MarketAction extends StatelessWidget {
  const MarketAction(this.label,
      {super.key, this.onPressed, this.primary = false});
  final String label;
  final VoidCallback? onPressed;
  final bool primary;
  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return Opacity(
        opacity: onPressed == null ? .43 : 1,
        child: Material(
          color: primary ? colors.primaryBg : colors.ghostBg,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(10),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border:
                    Border.all(color: primary ? colors.primaryBg : colors.line),
              ),
              child: Text(label,
                  style: TextStyle(
                      fontSize: 11,
                      color: primary ? colors.primaryFg : colors.text2)),
            ),
          ),
        ));
  }
}
