import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// null 表示可复用。弹窗和实际下载前使用同一套规则，精简安装器仍会独立复核。
Future<String?> windowsRuntimeMismatch(String root, String id) async {
  final digest = RegExp(r'^[a-f0-9]{64}$');
  if (!digest.hasMatch(id)) return '本次更新缺少运行库标识';
  final runtime = p.join(root, 'runtime');
  const damaged = '本机运行库不完整或校验失败';
  try {
    // 安装器比较标识文件的原始字节，不能 trim 后放过有额外换行的文件。
    if (await File(p.join(runtime, 'runtime-id.txt'))
            .readAsString(encoding: ascii) !=
        id) {
      return '本次更新需要更换运行库';
    }
    final metadata =
        jsonDecode(await File(p.join(runtime, 'manifest.json')).readAsString());
    if (metadata is! Map<String, dynamic>) return damaged;
    final binaries = {
      'node.exe': metadata['node']?['sha256'],
      'python/python.exe': metadata['python']?['sha256'],
    };
    // 老版没有独立 FFmpeg 和逐文件清单。只校验固定路径，绝不跟随元数据拼接路径。
    if (metadata.containsKey('ffmpeg')) {
      final ffmpeg = metadata['ffmpeg'];
      if (ffmpeg is! Map || ffmpeg['path'] != 'runtime/ffmpeg/bin/ffmpeg.exe') {
        return damaged;
      }
      binaries['ffmpeg/bin/ffmpeg.exe'] = ffmpeg['sha256'];
    }
    final inventory = File(p.join(runtime, 'files.sha256.json'));
    const zip = 'python/python312.zip';
    if (await inventory.exists()) {
      final hashes = jsonDecode(await inventory.readAsString());
      if (hashes is! Map) return damaged;
      binaries[zip] = hashes[zip];
    } else if (!await File(p.join(runtime, zip)).exists()) {
      return damaged;
    }
    for (final entry in binaries.entries) {
      final expected = entry.value;
      if (expected is! String || !digest.hasMatch(expected)) return damaged;
      final file = File(p.join(runtime, entry.key));
      if ((await sha256.bind(file.openRead()).first).toString() != expected) {
        return damaged;
      }
    }
    return await File(p.join(runtime, 'python', 'Lib', 'site-packages',
                'wechatauto', '__init__.py'))
            .exists()
        ? null
        : damaged;
  } catch (_) {
    return damaged;
  }
}
