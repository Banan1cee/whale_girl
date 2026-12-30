import 'package:material_ui/material_ui.dart';
import 'dart:typed_data';

import '../../data/theme/launcher_theme_package.dart';

/// Returns only the image explicitly declared by the theme package. Keeping
/// this lookup shared ensures the local manager and market details preview the
/// same verified ZIP member.
List<int>? themePreviewBytes(
  LauncherThemePackage theme,
  Map<String, List<int>> packageFiles,
) {
  final path = theme.metadata['preview'];
  if (path is! String || path.isEmpty) return null;
  return packageFiles[path];
}

String themePermissionSummary(LauncherThemePackage theme) {
  final permissions = theme.metadata['permissions'];
  return permissions is List && permissions.isNotEmpty
      ? '声明权限：${permissions.join('、')}'
      : '未声明额外权限，使用宿主提供的基础接口。';
}

class ThemePackagePreview extends StatelessWidget {
  const ThemePackagePreview({
    super.key,
    required this.theme,
    this.previewBytes,
  });
  final LauncherThemePackage theme;
  final List<int>? previewBytes;

  @override
  Widget build(BuildContext context) {
    final compatibility = theme.metadata['compatibility'];
    final platforms = compatibility is Map ? compatibility['platforms'] : null;
    final sdk = compatibility is Map ? compatibility['sdk'] : null;
    final bytes = previewBytes;
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('主题配色预览', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final entry in theme.colors.entries)
            Tooltip(
              message: entry.key,
              child: Semantics(
                label: '${entry.key} 配色',
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: entry.value,
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(color: Theme.of(context).dividerColor),
                  ),
                ),
              ),
            ),
        ]),
        const SizedBox(height: 10),
        Wrap(spacing: 16, runSpacing: 4, children: [
          if (theme.requiresWebView2)
            const Text('运行要求：Windows 和 WebView2')
          else
            Text('平台声明：${platforms is List ? platforms.join('、') : '未限制'}'),
          Text('SDK 要求：${sdk ?? '未限制'}'),
        ]),
        const SizedBox(height: 6),
        Text(themePermissionSummary(theme)),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: bytes == null || bytes.isEmpty
          ? details
          : LayoutBuilder(builder: (context, constraints) {
              // 预览是完整截图。根据栏宽切换排列，保留四边和原有宽高比。
              final width =
                  constraints.hasBoundedWidth ? constraints.maxWidth : 320.0;
              final horizontal = width >= 580;
              final extent = horizontal
                  ? (width * .31).clamp(208.0, 336.0).toDouble()
                  : width.clamp(0.0, 336.0).toDouble();
              final pixels = (extent * MediaQuery.devicePixelRatioOf(context))
                  .ceil()
                  .clamp(1, 1280);
              final photo = SizedBox(
                width: extent,
                height: extent * 9 / 16,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: ColoredBox(
                    color: Theme.of(context).colorScheme.surfaceContainerLow,
                    child: Image(
                      image: ResizeImage(
                        MemoryImage(bytes is Uint8List
                            ? bytes
                            : Uint8List.fromList(bytes)),
                        width: pixels,
                        height: (pixels * 9 / 16).ceil(),
                        policy: ResizeImagePolicy.fit,
                      ),
                      fit: BoxFit.contain,
                      semanticLabel: '${theme.name} 主题预览',
                      errorBuilder: (_, __, ___) =>
                          const Center(child: Text('主题预览图片无法显示')),
                    ),
                  ),
                ),
              );
              if (horizontal) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    photo,
                    const SizedBox(width: 18),
                    Expanded(child: details)
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [photo, const SizedBox(height: 12), details],
              );
            }),
    );
  }
}
