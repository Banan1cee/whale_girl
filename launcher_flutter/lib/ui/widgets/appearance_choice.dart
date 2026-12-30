import 'package:material_ui/material_ui.dart';

import '../../app/launcher_theme.dart';

/// 缩略图只用静态资源，浏览列表时不会启动主题脚本或额外的 WebView。
class AppearanceChoice extends StatelessWidget {
  const AppearanceChoice({
    super.key,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.busy,
    required this.onSelect,
    this.preview,
    this.action = '切换',
  });

  final String title;
  final String subtitle;
  final bool selected;
  final bool busy;
  final VoidCallback? onSelect;
  final String? preview;
  final String action;

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    final disabled = selected || busy || onSelect == null;
    final label = busy
        ? '切换中…'
        : selected
            ? '正在使用'
            : action;
    return Semantics(
      selected: selected,
      button: true,
      enabled: !disabled,
      child: Material(
        color: colors.cardBg,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            width: selected ? 2 : 1,
            color: selected ? colors.accent : colors.cardBorder,
          ),
        ),
        child: InkWell(
          onTap: disabled ? null : onSelect,
          hoverColor: colors.hover,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(children: [
              Flexible(
                flex: 2,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(9),
                  child: SizedBox(
                    height: 78,
                    width: double.infinity,
                    child: preview == null
                        ? DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [colors.accentDim, colors.accentSoft],
                              ),
                            ),
                            child: Center(
                              child: Image.asset('assets/branding/app.png',
                                  height: 62, excludeFromSemantics: true),
                            ),
                          )
                        : Image.asset(preview!,
                            fit: BoxFit.cover,
                            alignment: const Alignment(.5, -.36),
                            cacheWidth: 540,
                            excludeFromSemantics: true,
                            errorBuilder: (_, __, ___) =>
                                const Icon(Icons.broken_image_outlined)),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                flex: 3,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: colors.text,
                              fontSize: 16,
                              fontWeight: FontWeight.w700)),
                      const SizedBox(height: 4),
                      Text(subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: colors.muted, fontSize: 12)),
                      const SizedBox(height: 8),
                      Row(children: [
                        if (busy) ...[
                          const SizedBox.square(
                              dimension: 15,
                              child: CircularProgressIndicator(strokeWidth: 2)),
                          const SizedBox(width: 5),
                        ] else if (selected) ...[
                          Icon(Icons.check_circle_rounded,
                              size: 17, color: colors.accent),
                          const SizedBox(width: 5),
                        ],
                        Flexible(
                            child: Text(label,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: !selected && disabled
                                        ? colors.muted
                                        : colors.accent))),
                        if (!selected && !busy)
                          Icon(Icons.chevron_right_rounded,
                              size: 17, color: colors.accent),
                      ]),
                    ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
