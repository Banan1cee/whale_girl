import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

Future<String> readLauncherVersion(String rootDirectory) async {
  try {
    final file = File(p.join(rootDirectory, 'package.json'));
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map<String, dynamic>) return '';
    final version = decoded['version'];
    if (version is! String) return '';
    final text = version.trim();
    return RegExp(r'^\d+\.\d+(?:\.\d+){0,2}$').hasMatch(text) ? text : '';
  } catch (_) {
    return '';
  }
}
