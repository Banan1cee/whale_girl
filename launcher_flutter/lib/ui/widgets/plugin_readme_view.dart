import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../data/plugins/plugin_market_service.dart';
import '../../app/launcher_theme.dart';

bool isPluginReadmeLinkAllowed(String? href) {
  final uri = Uri.tryParse(href ?? '');
  return uri != null &&
      uri.scheme == 'https' &&
      uri.hasAuthority &&
      uri.userInfo.isEmpty &&
      uri.port == 443;
}

Future<void> openPluginReadmeLink(String? href) async {
  if (!isPluginReadmeLinkAllowed(href)) return;
  if (!await launchUrl(Uri.parse(href!),
      mode: LaunchMode.externalApplication)) {
    throw StateError('无法打开浏览器');
  }
}

/// 不使用 Image.network：所有图片必须经过目录声明和摘要校验。
class PluginReadmeView extends StatefulWidget {
  const PluginReadmeView(
      {super.key, required this.entry, required this.market});
  final PluginCatalogEntry entry;
  final PluginMarketService market;
  @override
  State<PluginReadmeView> createState() => _PluginReadmeViewState();
}

class _PluginReadmeViewState extends State<PluginReadmeView> {
  late Future<Uint8List> _document;
  final Map<String, Future<Uint8List>> _images = {};
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant PluginReadmeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry != widget.entry || oldWidget.market != widget.market) {
      _images.clear();
      _load();
    }
  }

  void _load() {
    _document = widget.market.fetchReadme(widget.entry);
  }

  Future<Uint8List> _image(String source) async {
    final bytes = await widget.market.fetchReadmeImage(widget.entry, source);
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      if (descriptor.width > 4096 || descriptor.height > 4096) {
        throw StateError('图片尺寸超过限制');
      }
    } finally {
      descriptor.dispose();
      buffer.dispose();
    }
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      if (codec.frameCount > 300) throw StateError('GIF 帧数超过限制');
      final frame = await codec.getNextFrame();
      try {
        if (frame.image.width > 4096 || frame.image.height > 4096) {
          throw StateError('图片尺寸超过限制');
        }
      } finally {
        frame.image.dispose();
      }
    } finally {
      codec.dispose();
    }
    return bytes;
  }

  Future<void> _openLink(String? href) async {
    try {
      await openPluginReadmeLink(href);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('链接打开失败，请稍后重试')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
      future: _document,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Column(children: [
            Text('README 读取失败：${snapshot.error}'),
            TextButton(
                onPressed: () => setState(_load),
                child: const Text('重试 README')),
          ]);
        }
        if (!snapshot.hasData) return const Text('正在读取图文介绍…');
        final theme =
            context.dependOnInheritedWidgetOfExactType<LauncherTheme>();
        final colors = theme?.colors;
        final tokens = theme?.tokens;
        final base = TextStyle(
            fontFamily: theme?.tokens.fontFamily ?? 'Microsoft YaHei UI',
            fontFamilyFallback: const [
              'Microsoft YaHei UI',
              'Segoe UI Symbol',
              'Segoe UI'
            ],
            color: colors?.text2);
        final style = MarkdownStyleSheet(
          p: base.copyWith(
              fontSize: tokens?.font('body', 12, 'size') ?? 12,
              height: tokens?.font('body', 1.6, 'lineHeight') ?? 1.6,
              letterSpacing: tokens?.font('body', 0, 'letterSpacing') ?? 0,
              color: colors?.text2),
          h1: base.copyWith(
              fontSize: tokens?.font('title', 24, 'size') ?? 24,
              fontWeight: tokens?.fontWeight('title', 600) ?? FontWeight.w600,
              color: colors?.text),
          h2: base.copyWith(
              fontSize: tokens?.font('title', 19, 'size') ?? 19,
              fontWeight: tokens?.fontWeight('title', 600) ?? FontWeight.w600,
              color: colors?.text),
          h3: base.copyWith(
              fontSize: tokens?.font('title', 16, 'size') ?? 16,
              fontWeight: tokens?.fontWeight('title', 600) ?? FontWeight.w600,
              color: colors?.text),
          a: base.copyWith(
              color: colors?.accent, decoration: TextDecoration.underline),
          code: base.copyWith(
              fontFamily: 'Consolas',
              fontSize: tokens?.font('code', 12, 'size') ?? 12,
              fontWeight: tokens?.fontWeight('code', 400) ?? FontWeight.w400,
              color: colors?.text),
          codeblockDecoration: BoxDecoration(
              color: colors?.fieldBg,
              border: Border.all(color: colors?.line ?? Colors.grey),
              borderRadius: BorderRadius.circular(6)),
          codeblockPadding: const EdgeInsets.all(12),
          strong: base.copyWith(fontWeight: FontWeight.w600),
          em: base.copyWith(fontStyle: FontStyle.italic),
          listBullet: base.copyWith(color: colors?.text2, fontSize: 12),
          tableHead: base.copyWith(
              color: colors?.text,
              fontSize: tokens?.font('table', 12, 'size') ?? 12,
              fontWeight: tokens?.fontWeight('table', 600) ?? FontWeight.w600),
          tableBody: base.copyWith(
              color: colors?.text2,
              fontSize: tokens?.font('table', 12, 'size') ?? 12,
              fontWeight: tokens?.fontWeight('table', 400) ?? FontWeight.w400),
          tableBorder: TableBorder.all(color: colors?.line ?? Colors.grey),
          blockSpacing: 10,
          tableCellsPadding:
              const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        );
        return MarkdownBody(
          styleSheet: style,
          softLineBreak: true,
          data: utf8.decode(snapshot.data!).replaceFirst('\uFEFF', ''),
          selectable: true,
          onTapLink: (text, href, title) => _openLink(href),
          imageBuilder: (uri, title, alt) {
            final source = uri.toString();
            return FutureBuilder<Uint8List>(
                future: _images.putIfAbsent(source, () => _image(source)),
                builder: (context, image) {
                  if (image.hasError) {
                    return Text('${alt ?? '图片'}：图片无法加载或未通过校验');
                  }
                  if (!image.hasData) return Text('${alt ?? '图片'}：正在加载…');
                  return Image.memory(image.data!,
                      fit: BoxFit.contain,
                      semanticLabel: alt,
                      errorBuilder: (context, error, stack) =>
                          Text('${alt ?? '图片'}：格式无效'));
                });
          },
        );
      });
}
