import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/platform/launcher_platform.dart';

void main() {
  test('installed launcher root is found without an existing data file', () async {
    final root = await Directory.systemTemp.createTemp('whale-root-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    await File(p.join(root.path, 'server.js')).writeAsString('// fixture');
    await File(p.join(root.path, '.whale-installed.json'))
        .writeAsString('{"installer":"fixture"}');
    final unrelated = await Directory(p.join(root.path, 'nested', 'cwd')).create(
      recursive: true,
    );

    expect(await LauncherPlatform.findRoot(start: unrelated.path), root.path);
  });
}
