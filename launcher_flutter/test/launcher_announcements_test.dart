import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_announcements.dart';

void main() {
  test('announcement local override loads without kernel or network', () async {
    final dir = await Directory.systemTemp.createTemp('launcher-notices-');
    addTearDown(() => dir.delete(recursive: true));
    await File('${dir.path}/announcements.json').writeAsString('''
      {"schema":1,"manifest_version":1,"announcements":[
        {"id":"offline","title":"离线公告","body":"内核关闭时也可以读取"}
      ]}
    ''');
    final notices = await LauncherAnnouncements(dir.path).load();
    expect(notices, hasLength(1));
    expect(notices.single.title, '离线公告');
    expect(notices.single.body, '内核关闭时也可以读取');
  });
}
