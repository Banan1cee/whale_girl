import 'package:material_ui/material_ui.dart';

import '../../app/launcher_theme.dart';
import '../tokens/launcher_tokens.dart';
import 'launcher_widgets.dart';

class PersonaPresetPicker extends StatelessWidget {
  const PersonaPresetPicker({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final String value;
  final List<String> items;
  final ValueChanged<String> onChanged;

  static final _level = RegExp(r'（((?:极低|很低|低|中低|中|中高|高|很高|极高)攻击力)）$');

  @override
  Widget build(BuildContext context) {
    final theme = LauncherTheme.of(context);
    final c = theme.colors;
    final tokens = theme.tokens;
    final style = TextStyle(
      fontSize: tokens.font('menu', LauncherTokens.body, 'size'),
      color: c.text,
      fontWeight: tokens.fontWeight('menu', 400),
    );
    final hasValue = items.contains(value);
    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      return MenuAnchor(
        alignmentOffset: const Offset(0, 5),
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(c.popupBg),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
          elevation: const WidgetStatePropertyAll(6),
          side: WidgetStatePropertyAll(BorderSide(color: c.cardBorder)),
          shape: WidgetStatePropertyAll(RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(tokens.dropdownRadius + 4),
          )),
        ),
        menuChildren: [
          for (final item in items)
            MenuItemButton(
              style: MenuItemButton.styleFrom(
                backgroundColor:
                    item == value ? c.accentSoft : Colors.transparent,
                foregroundColor: c.text,
                padding: EdgeInsets.zero,
                shape: RoundedRectangleBorder(
                  borderRadius:
                      BorderRadius.circular(LauncherTokens.radiusComboItem),
                ),
              ),
              onPressed: () {
                onChanged(item);
                AutoSaveForm.of(context)?.changed(immediate: true);
              },
              child: SizedBox(
                width: width - 12,
                child: _option(item, style, c),
              ),
            ),
        ],
        builder: (context, controller, _) => SizedBox(
          height: tokens.dropdownHeight,
          child: OutlinedButton(
            style: OutlinedButton.styleFrom(
              backgroundColor: c.fieldBg,
              foregroundColor: c.text,
              padding: EdgeInsets.symmetric(horizontal: tokens.dropdownPadding),
              side: BorderSide(
                  color: controller.isOpen ? c.accent : c.fieldBorder),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(tokens.dropdownRadius),
              ),
            ),
            onPressed: items.isEmpty
                ? null
                : controller.isOpen
                    ? controller.close
                    : controller.open,
            child: Row(children: [
              Expanded(
                  child: Text(hasValue ? value : '请选择',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: hasValue ? style : style.copyWith(color: c.dim))),
              Icon(controller.isOpen ? Icons.expand_less : Icons.expand_more,
                  size: tokens.font('icon', 16, 'size'), color: c.muted),
            ]),
          ),
        ),
      );
    });
  }

  Widget _option(String item, TextStyle style, LauncherColors c) {
    final level = _level.firstMatch(item);
    final selected = item == value;
    return Semantics(
      selected: selected,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(children: [
          SizedBox(
              width: 18,
              child: selected
                  ? Icon(Icons.check_rounded, size: 16, color: c.accent)
                  : null),
          const SizedBox(width: 6),
          Expanded(
              child: Text(level == null ? item : item.substring(0, level.start),
                  style: selected
                      ? style.copyWith(fontWeight: FontWeight.w600)
                      : style)),
          if (level != null) ...[
            const SizedBox(width: 8),
            DecoratedBox(
              decoration: BoxDecoration(
                  color: selected ? c.popupBg : c.chipBg,
                  borderRadius: BorderRadius.circular(6)),
              child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  child: Text(level[1]!,
                      style: style.copyWith(
                          color: c.text2, fontSize: style.fontSize! - 1))),
            ),
          ],
        ]),
      ),
    );
  }
}
