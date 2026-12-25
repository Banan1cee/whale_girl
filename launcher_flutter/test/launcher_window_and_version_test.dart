import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/app/launcher_version.dart';
import 'package:whale_launcher/app/window_geometry.dart';

void main() {
  test('window starts below the desktop size and can be resized', () {
    final hd = launcherWindowSize(const Size(1920, 1040));
    expect(hd.width, 1440);
    expect(hd.height, 920);
    expect(hd.width, lessThan(1920));
    expect(hd.height, lessThan(1040));

    final small = launcherWindowSize(const Size(1366, 728));
    expect(small.width, 1270);
    expect(small.height, 632);
  });

  test('launcher version comes from the installed package metadata', () async {
    final root = await Directory.systemTemp.createTemp('whale-version-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    await File(p.join(root.path, 'package.json'))
        .writeAsString('{"version":"4.4.0"}');

    expect(await readLauncherVersion(root.path), '4.4.0');
  });
}
