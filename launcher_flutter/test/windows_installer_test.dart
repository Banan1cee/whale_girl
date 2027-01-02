import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/data/api/windows_installer.dart';

void main() {
  group('Windows 安装交接', () {
    late Directory dir;
    late File setup;
    late WindowsInstaller installer;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('鲸鲸 安装 (A&B) ');
      addTearDown(() => dir.delete(recursive: true));
      await File(p.join(dir.path, 'WhaleLauncher.exe')).create();
      setup = await File(p.join(dir.path, '下载', 'test.bin'))
          .create(recursive: true);
      await setup.writeAsString('installer');
      final digest = sha256.convert(await setup.readAsBytes()).toString();
      installer = WindowsInstaller(setup, digest, '4.6.4.1');
    });

    test('下载后被改写的文件不能让启动器退出', () async {
      await setup.writeAsString('tampered!');
      await expectLater(
          installer.install(dir.path, onReady: () async {
            fail('文件已被替换');
          }),
          throwsA(isA<FormatException>()
              .having((e) => e.message, 'message', contains('安装包已变化'))));
      expect(await setup.exists(), isTrue);
    });

    test('助手确认锁定后才请求退出，退出失败保留下载且取消交接', () async {
      var ready = false;
      await expectLater(
          installer.install(dir.path, onReady: () async {
            ready = true;
            // 手动中止关窗，测试永远不进入安装或提权阶段。
            throw StateError('window still open');
          }),
          throwsA(isA<FormatException>()
              .having((e) => e.message, 'message', contains('未能正常退出'))));
      expect(ready, isTrue);
      expect(await setup.readAsString(), 'installer');
    });
  }, skip: !Platform.isWindows);
}
