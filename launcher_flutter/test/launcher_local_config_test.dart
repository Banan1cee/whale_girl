import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/platform/windows_host_platform.dart';

Future<LauncherPlatform> _temporaryPlatform() async {
  final root = await Directory.systemTemp.createTemp('whale-config-session-');
  addTearDown(() => root.delete(recursive: true));
  await Directory(p.join(root.path, 'data')).create();
  // 让实际离线脚本只操作模拟用户目录，避免触及运行机器上的设置。
  final entry = p.absolute('..', 'src', 'services', 'launcherSnapshot.js');
  final stub =
      File(p.join(root.path, 'src', 'services', 'launcherSnapshot.js'));
  await stub.parent.create(recursive: true);
  await stub.writeAsString('''
process.env.WHALE_DATA_HOME = process.env.WHALE_CONFIG_HOME = require('node:path').resolve('data');
process.argv[1] = ${jsonEncode(entry)};
if (process.argv[2] === '--track-config') {
  process.once('beforeExit', () => {
    const fs = require('node:fs');
    fs.appendFileSync('reads', '.');
    const gate = 'pause-' + fs.statSync('reads').size;
    const wait = () => {
      if (fs.existsSync(gate)) setTimeout(wait, 10);
    };
    wait();
  });
}
require('node:module').runMain();
''');
  return LauncherPlatform(root.path,
      hostPlatform: WindowsHostPlatform(), environment: const {});
}

// 以真实读取完成为同步点，不依赖子进程启动速度。
Future<void> _waitForRead(File reads, int count) async {
  final elapsed = Stopwatch()..start();
  while (!await reads.exists() || await reads.length() < count) {
    if (elapsed.elapsed > const Duration(seconds: 5)) fail('等待快照读取超时');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  test('在线关闭提醒后立即离线，配置和提醒列表共用一次新快照，来源保护仍生效', () async {
    final platform = await _temporaryPlatform();
    final root = platform.rootDirectory;
    final primary = File(p.join(root, 'data', 'config.json'));
    final reads = File(p.join(root, 'reads'));
    await primary.writeAsString('{"reminder":{"enabled":true}}');
    final initial = await platform.localConfiguration('/api/config');
    expect(initial!['config']['reminder']['enabled'], true);

    await primary.writeAsString('{"reminder":{"enabled":false}}');
    platform.invalidateLocalSnapshot();
    final (config, reminders) = await (
      platform.localConfiguration('/api/config'),
      platform.localConfiguration('/api/reminders'),
    ).wait;
    expect(config!['config']['reminder']['enabled'], false);
    expect(reminders!['rules']['enabled'], false);
    expect(await reads.length(), 2);

    await primary.rename(p.join(root, 'config.json'));
    platform.invalidateLocalSnapshot();
    await expectLater(
        platform.localConfiguration('/api/config'), throwsStateError);
    final blocked = await platform.localConfiguration('/api/config', {
      'patch': {'reminder.maxPerDay': 8}
    });
    expect(blocked!['ok'], false);
  });

  test('失效时子进程已读取旧配置，迟到的结果不返回也不回填缓存', () async {
    final platform = await _temporaryPlatform();
    final root = platform.rootDirectory;
    final primary = File(p.join(root, 'data', 'config.json'));
    final reads = File(p.join(root, 'reads'));
    final pause = await File(p.join(root, 'pause-1')).create();
    await primary.writeAsString('{"reminder":{"enabled":true}}');
    final reading = platform.localConfiguration('/api/config');
    try {
      await _waitForRead(reads, 1);
      await primary.writeAsString('{"reminder":{"enabled":false}}');
      platform.invalidateLocalSnapshot();
    } finally {
      await pause.delete();
    }
    final first = await reading;
    final again = await platform.localConfiguration('/api/reminders');
    expect(first!['config']['reminder']['enabled'], false);
    expect(again!['rules']['enabled'], false);
    expect(await reads.length(), 2);
  });

  test('重读过程中再次切换端点会停止重试，之后的读取仍能正常入队', () async {
    final platform = await _temporaryPlatform();
    final root = platform.rootDirectory;
    final reads = File(p.join(root, 'reads'));
    final first = await File(p.join(root, 'pause-1')).create();
    final second = await File(p.join(root, 'pause-2')).create();
    final rejected = expectLater(
        platform.localConfiguration('/api/config'), throwsStateError);
    await _waitForRead(reads, 1);
    platform.invalidateLocalSnapshot();
    await first.delete();
    await _waitForRead(reads, 2);
    platform.invalidateLocalSnapshot();
    await second.delete();
    await rejected;
    expect(await reads.length(), 2);
    expect((await platform.localConfiguration('/api/config'))!['ok'], true);
    expect(await reads.length(), 3);
  });

  test('离线保存跨子进程核对原配置，缓存失效后仍保护已关闭的隐私开关', () async {
    final platform = await _temporaryPlatform();
    final root = Directory(platform.rootDirectory);
    final primary = File(p.join(root.path, 'data', 'config.json'));
    final legacy = File(p.join(root.path, 'config.json'));
    Future<Map<String, dynamic>?> save(Map<String, Object> patch) =>
        platform.localConfiguration('/api/config', {'patch': patch});

    final empty = await platform.localConfiguration('/api/config');
    expect(empty!['ok'], true);
    expect(empty.containsKey('configSource'), false);
    final created =
        await save({'log.traceRaw': false, 'env.autoDetect': false});
    expect(created!['ok'], true);
    expect(created.containsKey('configSource'), false);
    // 新窗口先从磁盘读已有配置，旧窗口则只保留刚创建文件时拿到的来源。
    final reopened = LauncherPlatform(root.path,
        hostPlatform: WindowsHostPlatform(), environment: const {});
    final snapshot = await reopened.localConfiguration('/api/config');
    expect(snapshot!['config']['log']['traceRaw'], false);
    expect(snapshot.containsKey('configSource'), false);
    expect(snapshot['config'].containsKey('configSource'), false);
    await primary.rename('${primary.path}.editing');
    expect((await save({'log.level': 'warn'}))!['ok'], false);
    expect(primary.existsSync(), false);
    await expectLater(
        platform.localConfiguration('/api/config'), throwsStateError);
    await legacy.writeAsString('{}');
    final blocked = await reopened.localConfiguration('/api/config', {
      'patch': {'log.level': 'warn'}
    });
    expect(blocked!['ok'], false);
    expect((await save({'log.level': 'warn'}))!['ok'], false);
    expect(await legacy.readAsString(), '{}');
    await File('${primary.path}.editing').rename(primary.path);
    expect((await save({'log.level': 'warn'}))!['ok'], true);
    final config = jsonDecode(await primary.readAsString());
    expect(config['log']['traceRaw'], false);
    expect(config['env']['autoDetect'], false);
    expect(config['log']['level'], 'warn');
    expect(
        (await platform.localConfiguration('/api/config'))!['config']['env']
            ['autoDetect'],
        false);
  });
}
