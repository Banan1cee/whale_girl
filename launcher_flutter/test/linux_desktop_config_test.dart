import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/platform/linux_runtime_client.dart';

void main() {
  group('Linux 桌面离线配置', () {
    late Directory home;
    late Map<String, String> env;
    late LauncherPlatform platform;

    setUp(() async {
      home = await Directory('/tmp').createTemp('whale-config-');
      env = {
        'WHALE_DATA_HOME': '${home.path}/data',
        'WHALE_CONFIG_HOME': '${home.path}/config',
        'XDG_RUNTIME_DIR': home.path,
        'WHALE_RUNTIME_SOCKET': '${home.path}/control.sock',
        'WHALE_RUNTIME_TOKEN_FILE': '${home.path}/control.token',
        'WHALE_LINUX_PROFILE': 'desktop',
      };
      platform =
          LauncherPlatform(Directory.current.parent.path, environment: env);
      addTearDown(() => home.delete(recursive: true));
    });

    test('离线只允许选择实际发现的账号，找不到时保持原值', () async {
      const account = 'desktop_fixture_aabb';
      final dir = await Directory(
              '${home.path}/Documents/xwechat_files/$account/db_storage/message')
          .create(recursive: true);
      await File('${dir.path}/message_0.db').writeAsString('fixture');
      env['HOME'] = home.path;
      final app = LauncherAppController(platform: platform);
      addTearDown(app.dispose);
      final accounts = await app.api.accounts();
      expect(accounts.single['account'], account);
      expect(
          (await app.api.post('/api/wechat/account', {'account': account})).ok,
          isTrue);
      expect((await app.api.accounts()).single['active'], isTrue);
      await expectLater(
          platform.localConfiguration(
              '/api/wechat/account', {'account': 'unknown'}),
          throwsStateError);
      expect((await app.api.accounts()).single['active'], isTrue);
    });

    for (final ipc in [false, true]) {
      test('首次打开和退出后可读写配置，未启动内核也能浏览图库，IPC=$ipc', () async {
        if (ipc) env['WHALE_DESKTOP_IPC'] = '1';
        final app = LauncherAppController(platform: platform);
        addTearDown(app.dispose);
        for (final path in [
          '/api/config',
          '/api/settings',
          '/api/persona',
          '/api/persona/presets',
          '/api/reminders',
          '/api/diary',
          '/api/moments/settings',
          '/api/moments/auto-comment',
          '/api/moments/publish-settings',
          '/api/features',
          '/api/stickers/status',
        ]) {
          expect((await app.api.get(path)).ok, isTrue, reason: path);
        }
        expect(app.api.isOffline, isTrue);
        final token = File(env['WHALE_RUNTIME_TOKEN_FILE']!);
        await token.parent.create(recursive: true);
        await token.writeAsString('a' * 64);
        final result = await app.api.post('/api/config', {
          'patch': {'reminder.maxPerDay': 7}
        });
        expect(result.ok, isTrue);
        final file = File('${env['WHALE_CONFIG_HOME']}/config.json');
        expect(
            jsonDecode(await file.readAsString())['reminder']['maxPerDay'], 7);
        expect((await app.api.get('/api/reminders')).data['rules']['maxPerDay'],
            7);
        expect(await app.api.canUseOfflineData(), isTrue);
      });
    }

    for (final ipc in [false, true]) {
      test('真实后台可等待微信、重启、重开窗口后停机并离线保存，IPC=$ipc', () async {
        // 仅暴露启动脚本所需命令，禁止访问已安装的微信及当前图形会话。
        final bin = await Directory('${home.path}/bin').create();
        final node = await Process.run('node', ['-p', 'process.execPath']);
        for (final target in ['dirname', 'readlink']) {
          await Link('${bin.path}/$target').create('/usr/bin/$target');
        }
        await Link('${bin.path}/node').create((node.stdout as String).trim());
        final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        env.addAll({
          'PATH': bin.path,
          'DISPLAY': ':65534',
          'DBUS_SESSION_BUS_ADDRESS': 'unix:path=${home.path}/unavailable',
          'WHALE_ROOT': platform.rootDirectory,
          'WHALE_BOT_URL': '',
          'WHALE_DESKTOP_IPC': ipc ? '1' : '0',
          'WHALE_KERNEL_PORT': '${socket.port}',
        });
        await socket.close();
        final config = File('${env['WHALE_CONFIG_HOME']}/config.json');
        await config.parent.create(recursive: true);
        await config.writeAsString(jsonEncode({
          'linux': {'profile': 'desktop'},
          'watchConfig': false,
          'deepseek': {'mock': true},
        }));
        final app = LauncherAppController(platform: platform);
        addTearDown(app.dispose);
        addTearDown(() async {
          await Process.run(
              '${platform.rootDirectory}/linux/bin/whale-linux', ['stop'],
              environment: env);
          for (var i = 0; i < 100; i++) {
            if (await FileSystemEntity.type(env['WHALE_RUNTIME_SOCKET']!) ==
                FileSystemEntityType.notFound) {
              return;
            }
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          fail('后台未完全退出');
        });
        expect((await platform.linuxDesktopChecks())['wechat'], isFalse);
        await app.startAll();
        expect(app.snapshot.nodeReady, isTrue, reason: app.statusText);
        expect(app.statusText, contains('安装 Linux 微信'));
        expect(app.snapshot.bridgeOnline, isFalse);
        final initialPid = app.snapshot.kernelPid;
        expect(await File(platform.kernelLogPath).exists(), isTrue);
        expect(await File(platform.bridgeLogPath).exists(), isTrue);
        expect((await app.api.get('/api/settings')).ok, isTrue);
        // 表情包功能关闭时在线端点按约定返回 404，页面必须仍能读本地图库。
        final library =
            await platform.localConfiguration('/api/stickers/status');
        expect(library?['enabled'], isFalse);
        expect(library?['emotions'], isNotEmpty);
        await app.restartAll();
        expect(app.statusText, contains('已重启'));
        expect(app.snapshot.kernelPid, isNot(initialPid));
        final restartedPid = app.snapshot.kernelPid;
        await app.shutdownForExit();
        final reopened = LauncherAppController(
            platform:
                LauncherPlatform(platform.rootDirectory, environment: env));
        addTearDown(reopened.dispose);
        // 实际窗口通过 initialize 启动轮询。进程繁忙导致单次探测超时时，
        // 仍需在限定时间内由窗口自己恢复，且不得认领错误的内核。
        final observed = Completer<void>();
        void onStatus() {
          if (!observed.isCompleted &&
              !reopened.loadingStatus &&
              reopened.linuxBridgeHint != null) {
            observed.complete();
          }
        }

        reopened.addListener(onStatus);
        await reopened.initialize();
        await observed.future.timeout(const Duration(seconds: 10));
        reopened.removeListener(onStatus);
        expect(reopened.snapshot.kernelPid, restartedPid);
        expect(reopened.snapshot.nodeReady, isTrue);
        expect(reopened.snapshot.bridgeOnline, isFalse);
        expect(reopened.linuxBridgeHint, contains('安装 Linux 微信'));
        await reopened.stopAll();
        expect(reopened.statusText, contains('已停止'));
        expect((await reopened.api.get('/api/stickers/status')).ok, isTrue);
        expect(
            (await reopened.api.post('/api/config', {
              'patch': {'reminder.maxPerDay': 8},
            }))
                .ok,
            isTrue);
        expect(jsonDecode(await config.readAsString())['reminder']['maxPerDay'],
            8);
        final backups = await reopened.platform.resetLinuxDesktop();
        expect(backups, isNotEmpty);
        expect(await FileSystemEntity.type(env['WHALE_RUNTIME_SOCKET']!),
            FileSystemEntityType.notFound);
        final template = File('../config/config.example.json');
        expect(jsonDecode(await config.readAsString()),
            jsonDecode(await template.readAsString()));
      },
          skip: Platform.environment['WHALE_TEST_DESKTOP_KERNEL'] != '1',
          timeout: const Timeout(Duration(seconds: 100)));
    }

    test('未配置专用目录时遵循 XDG，离线导出人设不需要启动后台', () async {
      env.remove('WHALE_CONFIG_HOME');
      env.remove('WHALE_DATA_HOME');
      env['XDG_CONFIG_HOME'] = '${home.path}/cfg';
      env['XDG_DATA_HOME'] = '${home.path}/user';
      final app = LauncherAppController(platform: platform);
      addTearDown(app.dispose);
      expect((await app.api.get('/api/persona')).ok, isTrue);
      expect(
          (await app.api.post('/api/config', {
            'patch': {'reminder.maxPerDay': 4},
          }))
              .ok,
          isTrue);
      expect(await File('${home.path}/cfg/whale-girl/config.json').exists(),
          isTrue);
      expect((await app.api.post('/api/persona/export', {})).ok, isTrue);
    });

    test('确认停机后等待套接字移除，不再向关停中的控制器发送状态请求', () async {
      final token = File(env['WHALE_RUNTIME_TOKEN_FILE']!);
      await token.writeAsString('a' * 64);
      final address = InternetAddress(env['WHALE_RUNTIME_SOCKET']!,
          type: InternetAddressType.unix);
      final config = File('${env['WHALE_CONFIG_HOME']}/config.json');
      await config.parent.create(recursive: true);
      await config.writeAsString('{"linux":{"profile":"desktop"},"custom":5}');
      final server = await ServerSocket.bind(address, 0);
      addTearDown(server.close);
      final actions = <String>[];
      final closed = Completer<void>();
      server.listen((client) async {
        final first = await client
            .cast<List<int>>()
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first;
        final action = jsonDecode(first)['action'] as String;
        actions.add(action);
        client.writeln(jsonEncode({
          'ok': true,
          'data': action == 'stop' ? {'stopping': true} : {'profile': 'desktop'}
        }));
        await client.close();
        if (action == 'stop') {
          await Future<void>.delayed(const Duration(milliseconds: 320));
          await server.close();
          closed.complete();
        }
      });
      final paths = await platform.resetLinuxDesktop();
      await closed.future;
      expect(actions, ['status', 'stop']);
      expect(paths, isNotEmpty);
      expect(
          jsonDecode(await config.readAsString())['wechat']['linuxSendEnabled'],
          isFalse);
    });

    test('控制器未明确接受停机时拒绝重置，控制路径残留也不能当成已退出', () async {
      await File(env['WHALE_RUNTIME_TOKEN_FILE']!).writeAsString('b' * 64);
      final path = env['WHALE_RUNTIME_SOCKET']!;
      final server = await ServerSocket.bind(
          InternetAddress(path, type: InternetAddressType.unix), 0);
      addTearDown(server.close);
      server.listen((client) async {
        await client.first;
        client.writeln('{"ok":true,"data":{"profile":"desktop"}}');
        await client.close();
      });
      await expectLater(
          platform.resetLinuxDesktop(),
          throwsA(isA<StateError>()
              .having((e) => e.message, 'message', contains('未确认停止'))));
      await expectLater(
          platform.linuxRuntime.waitForShutdown(limit: Duration.zero),
          throwsA(isA<LinuxRuntimeException>()
              .having((e) => e.code, 'code', 'runtime_busy')));
      expect(await Directory(env['WHALE_CONFIG_HOME']!).exists(), isFalse);
    });

    test('后台返回同名错误码时也不能重放已发送的请求', () async {
      await File(env['WHALE_RUNTIME_TOKEN_FILE']!).writeAsString('a' * 64);
      final address = InternetAddress(env['WHALE_RUNTIME_SOCKET']!,
          type: InternetAddressType.unix);
      final server = await ServerSocket.bind(address, 0);
      addTearDown(server.close);
      var requests = 0;
      server.listen((client) async {
        await client.first;
        requests++;
        client.writeln('{"ok":false,"error":{"code":"runtime_absent"}}');
        await client.close();
      });
      await expectLater(
          platform.localConfiguration('/api/config', {
            'patch': {'reminder.maxPerDay': 6}
          }),
          throwsA(isA<LinuxRuntimeException>()
              .having((e) => e.code, 'code', 'runtime_absent')));
      expect(requests, 1);
      expect(await File('${env['WHALE_CONFIG_HOME']}/config.json').exists(),
          isFalse);
    });

    test('控制接口仍在或令牌损坏时不得回退到离线写入', () async {
      final token = File(env['WHALE_RUNTIME_TOKEN_FILE']!);
      await token.parent.create(recursive: true);
      await token.writeAsString('invalid');
      Future<void> rejected(String code) async {
        await expectLater(
            platform.localConfiguration('/api/config', {
              'patch': {'reminder.maxPerDay': 6}
            }),
            throwsA(isA<LinuxRuntimeException>()
                .having((e) => e.code, 'code', code)));
        expect(await File('${env['WHALE_CONFIG_HOME']}/config.json').exists(),
            isFalse);
      }

      await rejected('runtime_token_invalid');
      await token.writeAsString('b' * 64);
      await File(env['WHALE_RUNTIME_SOCKET']!).create();
      await rejected('runtime_unavailable');
    });
  }, skip: !Platform.isLinux);
}
