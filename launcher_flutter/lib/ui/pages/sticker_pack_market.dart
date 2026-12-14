part of 'plugins_page.dart';

class _StickerPackException implements Exception {
  const _StickerPackException(this.message);

  final String message;

  @override
  String toString() => message;
}

Map<String, dynamic> _stickerPackMap(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map<dynamic, dynamic>) return Map<String, dynamic>.from(value);
  return const <String, dynamic>{};
}

String _stickerPackText(Object? value) => value is String ? value : '';

String _stickerErrorText(Object error) =>
    '$error'.trim().replaceFirst(RegExp(r'[。；;]+$'), '');

int _stickerPackInt(Object? value, [int fallback = 0]) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? fallback;
  return fallback;
}

Map<String, dynamic> _stickerPackManifestSource(
  Map<String, dynamic> raw,
) {
  final nested = _stickerPackMap(raw['manifest']);
  if (nested.isEmpty) return raw;
  return <String, dynamic>{...raw, ...nested};
}

({Uint8List bytes, String mime})? _decodeStickerPackImage(
  String value, {
  String fallbackMime = 'image/png',
}) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return null;
  var encoded = trimmed;
  var mime = fallbackMime.trim().isEmpty ? 'image/png' : fallbackMime.trim();
  if (trimmed.startsWith('data:')) {
    final comma = trimmed.indexOf(',');
    if (comma < 0) return null;
    final header = trimmed.substring(5, comma);
    final semicolon = header.indexOf(';');
    final headerMime = semicolon < 0 ? header : header.substring(0, semicolon);
    if (headerMime.isNotEmpty) mime = headerMime;
    encoded = trimmed.substring(comma + 1);
  }
  if (!mime.startsWith('image/')) return null;
  try {
    final bytes = base64Decode(encoded);
    if (bytes.isEmpty) return null;
    return (bytes: bytes, mime: mime);
  } on FormatException {
    return null;
  }
}

Uint8List? _decodeStickerPackThumbnail(String value) {
  final decoded = _decodeStickerPackImage(value);
  if (decoded == null || decoded.bytes.length > 32 * 1024) return null;
  return decoded.bytes;
}

bool _isStickerPackArchive(Uint8List bytes) {
  try {
    final archive = ZipDecoder().decodeBytes(bytes, verify: true);
    for (final file in archive.files) {
      if (file.name != 'manifest.json' ||
          !file.isFile ||
          file.isSymbolicLink ||
          file.size > 128 * 1024) {
        continue;
      }
      final decoded = jsonDecode(utf8.decode(file.content as List<int>));
      if (decoded is Map<dynamic, dynamic> &&
          decoded['format'] == 'whale-sticker-pack/1') {
        return true;
      }
    }
  } catch (_) {
    return false;
  }
  return false;
}

class _StickerPackManifest {
  const _StickerPackManifest({
    required this.id,
    required this.name,
    required this.author,
    required this.version,
    required this.category,
    required this.description,
    required this.license,
    required this.imageCount,
    required this.vectorVersion,
    required this.dictionaryVersion,
    required this.animatedCount,
  });

  final String id;
  final String name;
  final String author;
  final String version;
  final String category;
  final String description;
  final String license;
  final int imageCount;
  final int vectorVersion;
  final int dictionaryVersion;
  final int animatedCount;

  static _StickerPackManifest? tryParse(Map<String, dynamic> raw) {
    final source = _stickerPackManifestSource(raw);
    final format = _stickerPackText(source['format']);
    if (format.isNotEmpty && format != 'whale-sticker-pack/1') return null;
    final id = _stickerPackText(source['id']).trim();
    final name = _stickerPackText(source['name']).trim();
    final author = _stickerPackText(source['author']);
    final version = _stickerPackText(source['version']).trim();
    if (id.isEmpty ||
        name.isEmpty ||
        author.trim().isEmpty ||
        version.isEmpty) {
      return null;
    }
    return _StickerPackManifest(
      id: id,
      name: name,
      author: author,
      version: version,
      category: _stickerPackText(source['category']).trim(),
      description: _stickerPackText(source['description']).trim(),
      license: _stickerPackText(source['license']).trim(),
      imageCount: _stickerPackInt(source['imageCount']),
      vectorVersion: _stickerPackInt(source['vectorVersion']),
      dictionaryVersion: _stickerPackInt(source['dictionaryVersion']),
      animatedCount: _stickerPackInt(
        source['animatedCount'] ?? raw['animatedCount'],
      ),
    );
  }
}

class _StickerPackCatalogEntry {
  const _StickerPackCatalogEntry({
    required this.manifest,
    required this.animatedCount,
    required this.previewBytes,
    required this.packagePath,
    required this.packageSha256,
    required this.packageBytes,
  });

  final _StickerPackManifest manifest;
  final int animatedCount;
  final Uint8List? previewBytes;
  final String packagePath;
  final String packageSha256;
  final int packageBytes;

  static _StickerPackCatalogEntry? tryParse(Map<String, dynamic> raw) {
    final manifest = _StickerPackManifest.tryParse(raw);
    if (manifest == null) return null;
    final package = _stickerPackMap(raw['package']);
    return _StickerPackCatalogEntry(
      manifest: manifest,
      animatedCount: _stickerPackInt(
        raw['animatedCount'],
        manifest.animatedCount,
      ),
      previewBytes: _decodeStickerPackThumbnail(
        _stickerPackText(raw['preview']),
      ),
      packagePath: _stickerPackText(package['path']),
      packageSha256: _stickerPackText(package['sha256']),
      packageBytes: _stickerPackInt(package['bytes']),
    );
  }
}

class _InstalledStickerPack {
  const _InstalledStickerPack({
    required this.manifest,
    required this.enabled,
    required this.animatedCount,
    required this.damaged,
  });

  final _StickerPackManifest manifest;
  final bool enabled;
  final int animatedCount;
  final bool damaged;

  static _InstalledStickerPack? tryParse(Map<String, dynamic> raw) {
    final manifest = _StickerPackManifest.tryParse(raw);
    if (manifest == null) return null;
    return _InstalledStickerPack(
      manifest: manifest,
      enabled: raw['enabled'] == true,
      animatedCount: _stickerPackInt(
        raw['animatedCount'],
        manifest.animatedCount,
      ),
      damaged: raw['damaged'] == true,
    );
  }
}

class _StickerPackPreviewImage {
  const _StickerPackPreviewImage({
    required this.bytes,
    required this.mime,
    required this.summary,
    required this.meaning,
  });

  final Uint8List bytes;
  final String mime;
  final String summary;
  final String meaning;

  static _StickerPackPreviewImage? tryParse(Map<String, dynamic> raw) {
    final decoded = _decodeStickerPackImage(
      _stickerPackText(raw['data']),
      fallbackMime: _stickerPackText(raw['mime']),
    );
    if (decoded == null) return null;
    return _StickerPackPreviewImage(
      bytes: decoded.bytes,
      mime: decoded.mime,
      summary: _stickerPackText(raw['summary']).trim(),
      meaning: _stickerPackText(raw['meaning']).trim(),
    );
  }
}

class _StickerPackPreview {
  const _StickerPackPreview({
    required this.manifest,
    required this.images,
    required this.rebuilt,
    required this.sha256,
  });

  final _StickerPackManifest manifest;
  final List<_StickerPackPreviewImage> images;
  final int rebuilt;
  final String sha256;

  static _StickerPackPreview? tryParse(Map<String, dynamic> raw) {
    final manifest = _StickerPackManifest.tryParse(
      _stickerPackMap(raw['manifest']),
    );
    if (manifest == null) return null;
    final rawImages = raw['images'];
    final images = rawImages is List
        ? rawImages
            .whereType<Map<dynamic, dynamic>>()
            .map(
              (item) => _StickerPackPreviewImage.tryParse(
                  Map<String, dynamic>.from(item)),
            )
            .whereType<_StickerPackPreviewImage>()
            .toList(growable: false)
        : const <_StickerPackPreviewImage>[];
    return _StickerPackPreview(
      manifest: manifest,
      images: images,
      rebuilt: _stickerPackInt(raw['rebuilt']),
      sha256: _stickerPackText(raw['sha256']).trim(),
    );
  }
}

class _StickerPackBadge extends StatelessWidget {
  const _StickerPackBadge({required this.animatedCount});

  final int animatedCount;

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return Align(
      alignment: Alignment.centerLeft,
      child: Tooltip(
        message: animatedCount > 0
            ? '纯数据表情包 · 不执行代码 · 含 $animatedCount 张动态图'
            : '纯数据表情包 · 不执行代码',
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: colors.accentDim,
            borderRadius: BorderRadius.circular(5),
            border: Border.all(color: colors.accent.withValues(alpha: 0.65)),
          ),
          child: Text(
            animatedCount > 0 ? '动态表情包' : '表情包',
            style: TextStyle(color: colors.accent, fontSize: 11),
          ),
        ),
      ),
    );
  }
}

class _StickerPackThumbnail extends StatelessWidget {
  const _StickerPackThumbnail({required this.bytes});

  final Uint8List bytes;

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return Semantics(
      label: '表情包预览缩略图',
      image: true,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: ColoredBox(
          color: colors.fieldBg,
          child: Image.memory(
            bytes,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            filterQuality: FilterQuality.low,
            errorBuilder: (_, __, ___) => Center(
              child: Icon(Icons.broken_image_outlined, color: colors.dim),
            ),
          ),
        ),
      ),
    );
  }
}

class _StickerPackNotice extends StatelessWidget {
  const _StickerPackNotice({
    required this.message,
    this.actionLabel,
    this.onAction,
    this.danger = false,
  });

  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    final icon = Icon(
      danger ? Icons.report_problem_outlined : Icons.info_outline,
      size: 18,
      color: danger ? colors.bad : colors.accent,
    );
    final text = Small(message);
    final action = actionLabel == null
        ? null
        : LauncherButton(
            actionLabel!,
            onPressed: onAction,
          );
    return LauncherCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      color: danger
          ? colors.bad.withValues(alpha: 0.08)
          : colors.accentDim.withValues(alpha: 0.72),
      borderColor: danger
          ? colors.bad.withValues(alpha: 0.45)
          : colors.accent.withValues(alpha: 0.35),
      child: LayoutBuilder(
        builder: (context, box) {
          if (box.maxWidth < 480 && action != null) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: icon,
                    ),
                    const SizedBox(width: 9),
                    Expanded(child: text),
                  ],
                ),
                const SizedBox(height: 8),
                action,
              ],
            );
          }
          return Row(
            children: [
              icon,
              const SizedBox(width: 9),
              Expanded(child: text),
              if (action != null) ...[
                const SizedBox(width: 10),
                action,
              ],
            ],
          );
        },
      ),
    );
  }
}

class _StickerPackMetadataCard extends StatelessWidget {
  const _StickerPackMetadataCard({
    required this.manifest,
    required this.installed,
    required this.animatedCount,
  });

  final _StickerPackManifest manifest;
  final _InstalledStickerPack? installed;
  final int animatedCount;

  @override
  Widget build(BuildContext context) {
    final current = installed?.manifest.version;
    final newer = installed != null &&
        _compareVersionStrings(manifest.version, installed!.manifest.version) >
            0;
    final state = installed == null
        ? null
        : installed!.damaged
            ? '已损坏'
            : installed!.enabled
                ? '已启用'
                : '已停用';
    final imageLabel = animatedCount > 0
        ? '${manifest.imageCount} 张（$animatedCount 张动态）'
        : '${manifest.imageCount} 张（静态）';
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 12),
      child: LauncherCard(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Small(
              '版本：v${manifest.version}'
              '（当前版本：${current == null ? '未安装' : 'v$current'}）'
              '${newer ? ' · 可更新' : ''}',
            ),
            const SizedBox(height: 2),
            Small('标识：${manifest.id}'),
            const SizedBox(height: 2),
            Small('作者：${manifest.author}'),
            const SizedBox(height: 2),
            Small(
                '分类：${manifest.category.isEmpty ? '未分类' : manifest.category}'),
            const SizedBox(height: 2),
            Small('图片：$imageLabel'),
            const SizedBox(height: 2),
            Small('许可：${manifest.license.isEmpty ? '未提供' : manifest.license}'),
            if (manifest.vectorVersion > 0 ||
                manifest.dictionaryVersion > 0) ...[
              const SizedBox(height: 2),
              Small(
                '数据版本：向量 v${manifest.vectorVersion}'
                ' · 词典 v${manifest.dictionaryVersion}',
              ),
            ],
            if (state != null) ...[
              const SizedBox(height: 2),
              Small('状态：$state'),
            ],
            const SizedBox(height: 10),
            Small(
              manifest.description.isEmpty ? '作者未提供简介。' : manifest.description,
            ),
          ],
        ),
      ),
    );
  }
}

int _compareVersionStrings(String left, String right) {
  final leftParts = left.split(RegExp(r'[.+-]'));
  final rightParts = right.split(RegExp(r'[.+-]'));
  for (var index = 0; index < 3; index++) {
    final a =
        index < leftParts.length ? int.tryParse(leftParts[index]) ?? 0 : 0;
    final b =
        index < rightParts.length ? int.tryParse(rightParts[index]) ?? 0 : 0;
    if (a != b) return a.compareTo(b);
  }
  return 0;
}

class _StickerPackPreviewGallery extends StatelessWidget {
  const _StickerPackPreviewGallery({
    required this.preview,
    required this.loading,
    required this.error,
    required this.onRetry,
  });

  final _StickerPackPreview? preview;
  final bool loading;
  final String? error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return LauncherCard(
        child: SizedBox(
          height: 84,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const SizedBox(
                width: 15,
                height: 15,
                child: CircularProgressIndicator(strokeWidth: 1.6),
              ),
              const SizedBox(width: 10),
              Small('正在载入图片预览…'),
            ],
          ),
        ),
      );
    }
    if (error != null) {
      return _StickerPackNotice(
        message: '预览加载失败：$error',
        actionLabel: '重试',
        onAction: onRetry,
        danger: true,
      );
    }
    final value = preview;
    if (value == null) {
      return const LauncherCard(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 15),
          child: Small('暂未读取预览。'),
        ),
      );
    }
    if (value.images.isEmpty) {
      return const _StickerPackNotice(message: '这个表情包没有可预览的图片。');
    }
    final digest = value.sha256;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (digest.isNotEmpty) ...[
          Tooltip(
            message: digest,
            child: Small(
              '校验摘要：${digest.length > 12 ? '${digest.substring(0, 12)}…' : digest}',
            ),
          ),
          const SizedBox(height: 4),
        ],
        if (value.rebuilt > 0) ...[
          Small('预览时已为 ${value.rebuilt} 张图片重建检索向量。'),
          const SizedBox(height: 4),
        ],
        Small('共 ${value.images.length} 张预览图'),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, box) {
            final columns = box.maxWidth >= 980
                ? 4
                : box.maxWidth >= 680
                    ? 3
                    : box.maxWidth >= 360
                        ? 2
                        : 1;
            final width = (box.maxWidth - (columns - 1) * 12) / columns;
            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (var index = 0; index < value.images.length; index++)
                  SizedBox(
                    width: width,
                    child: _StickerPackPreviewTile(
                      key: ValueKey('sticker-preview-$index'),
                      image: value.images[index],
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 8),
        Small('预览只展示图片与现有含义；安装时会重新校验包体与完整性。'),
      ],
    );
  }
}

class _StickerPackPreviewTile extends StatelessWidget {
  const _StickerPackPreviewTile({super.key, required this.image});

  final _StickerPackPreviewImage image;

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    final summary = image.summary.isEmpty ? image.meaning : image.summary;
    final meaning = image.meaning == summary ? '' : image.meaning;
    return LauncherCard(
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            label: '表情预览：${summary.isEmpty ? '未提供含义' : summary}',
            image: true,
            child: AspectRatio(
              aspectRatio: 1,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: ColoredBox(
                  color: colors.fieldBg,
                  child: Image.memory(
                    image.bytes,
                    fit: BoxFit.contain,
                    gaplessPlayback: true,
                    filterQuality: FilterQuality.medium,
                    errorBuilder: (_, __, ___) => Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.broken_image_outlined,
                            color: colors.dim,
                          ),
                          const SizedBox(height: 4),
                          const Small('图片无法显示'),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 9),
          Small(
            summary.isEmpty ? '未提供含义说明' : summary,
            color: colors.text2,
            maxLines: 2,
          ),
          if (meaning.isNotEmpty) ...[
            const SizedBox(height: 4),
            Small(meaning, maxLines: 3),
          ],
        ],
      ),
    );
  }
}
