import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/platform/windows_host_platform.dart';

void main() {
  test('离线保存跨子进程核对原配置，缓存失效后仍保护已关闭的隐私开关', () async {
    final root = await Directory.systemTemp.createTemp('whale-config-session-');
    addTearDown(() => root.delete(recursive: true));
    final data = Directory(p.join(root.path, 'data'))..createSync();
    final primary = File(p.join(data.path, 'config.json'));
    final legacy = File(p.join(root.path, 'config.json'));
    // 让实际离线脚本只操作模拟用户目录，避免触及运行机器上的设置。
    final entry = p.absolute('..', 'src', 'services', 'launcherSnapshot.js');
    final stub =
        File(p.join(root.path, 'src', 'services', 'launcherSnapshot.js'));
    await stub.parent.create(recursive: true);
    await stub.writeAsString('''
process.env.WHALE_DATA_HOME = process.env.WHALE_CONFIG_HOME = require('node:path').resolve('data');
process.argv[1] = ${jsonEncode(entry)};
require('node:module').runMain();
''');
    final platform = LauncherPlatform(root.path,
        hostPlatform: WindowsHostPlatform(), environment: const {});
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
