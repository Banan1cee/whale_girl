import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/platform/linux_runtime_client.dart';

class _ControlFixture extends LinuxRuntimeClient {
  _ControlFixture(this.result);
  final Map<String, dynamic> result;

  @override
  Future<Map<String, dynamic>> request(String action,
      [Map<String, dynamic> payload = const {}]) async {
    expect(action, 'kernel-endpoint');
    return result;
  }
}

void main() {
  test('control token and socket overrides are merged independently', () async {
    final home = Directory.systemTemp.createTempSync('whale-runtime-control-');
    addTearDown(() => home.deleteSync(recursive: true));
    final token = p.join(home.path, 'custom.token');
    File(token).writeAsStringSync('invalid-token');
    File(p.join(home.path, 'config.json')).writeAsStringSync(jsonEncode({
      'linux': {
        'control': {'tokenFile': token}
      },
    }));
    for (final override in [false, true]) {
      final client = LinuxRuntimeClient(environment: {
        'WHALE_CONFIG_HOME': home.path,
        'XDG_RUNTIME_DIR': home.path,
        if (override) 'WHALE_RUNTIME_SOCKET': p.join(home.path, 'other.sock'),
      });
      await expectLater(
          client.kernelEndpoint(),
          throwsA(isA<LinuxRuntimeException>()
              .having((e) => e.code, 'code', 'runtime_token_invalid')));
    }
  });

  test('malformed control replies cannot signal an offline kernel', () async {
    for (final raw in ['{"ok":true}', '{"ok":true,"data":[]}']) {
      expect(() => decodeRuntimeResponse(raw),
          throwsA(isA<LinuxRuntimeException>()));
    }
    expect(await _ControlFixture({}).kernelEndpoint(), isNull);
    const validPath = '/tmp/whale-fixture/kernel.sock';
    final session = {'key': 'a' * 64, 'pid': 123, 'path': validPath};
    expect((await _ControlFixture(session).kernelEndpoint())?.path, validPath);
    for (final path in [
      'relative/kernel.sock',
      '/tmp/../kernel.sock',
      '/tmp/aa\x00/kernel.sock',
      '/tmp/${'中' * 34}/kernel.sock'
    ]) {
      await expectLater(
          _ControlFixture({...session, 'path': path}).kernelEndpoint(),
          throwsA(isA<LinuxRuntimeException>()));
    }
  });

  test('runtime response requires ok true and returns data', () {
    final value = decodeRuntimeResponse(
      '{"ok":true,"data":{"overall":"running"}}\n',
    );
    expect(value['overall'], 'running');
  });

  test('runtime errors keep stable code', () {
    expect(
      () => decodeRuntimeResponse(
        '{"ok":false,"error":{"code":"manual_control_active","message":"paused"}}\n',
      ),
      throwsA(
        isA<LinuxRuntimeException>()
            .having((error) => error.code, 'code', 'manual_control_active'),
      ),
    );
  });

  test('Linux close action defaults only through explicit parser', () {
    expect(
      linuxCloseActionFromConfig({
        'linux': {
          'desktop': {'closeAction': 'stop-runtime'},
        },
      }),
      'stop-runtime',
    );
    expect(linuxCloseActionFromConfig({}), isNull);
  });

  test('configured runtime paths expand XDG once', () {
    expect(
      expandLinuxControlPath(
        r'$XDG_RUNTIME_DIR/whale-girl/runtime.sock',
        {'HOME': '/home/test', 'XDG_RUNTIME_DIR': '/run/user/1000'},
      ).replaceAll('\\', '/'),
      '/run/user/1000/whale-girl/runtime.sock',
    );
    expect(
      expandLinuxControlPath(
        r'$XDG_RUNTIME_DIR/whale-girl/runtime.token',
        {'HOME': '/home/test', 'WHALE_DATA_HOME': '/data/whale'},
      ).replaceAll('\\', '/'),
      '/data/whale/runtime/runtime.token',
    );
  });

  test('kernel port follows config and environment overrides', () {
    expect(
      linuxKernelPortFromConfig({
        'linux': {
          'ports': {'kernel': 19000},
        },
      }),
      19000,
    );
    expect(
      linuxKernelPortFromConfig(
        {
          'linux': {
            'ports': {'kernel': 19000},
          },
        },
        environment: {'WHALE_KERNEL_PORT': '19001'},
      ),
      19001,
    );
    expect(linuxKernelPortFromConfig({}), 8787);
  });

  test('没有会话运行目录时，控制路径跟随 XDG 数据目录', () {
    const env = {'HOME': '/home/test', 'XDG_DATA_HOME': '/mnt/storage'};
    final client = LinuxRuntimeClient(environment: env);
    expect(client.socketPath.replaceAll('\\', '/'),
        '/mnt/storage/whale-girl/runtime/runtime.sock');
    expect(
        expandLinuxControlPath(
                r'$XDG_RUNTIME_DIR/whale-girl/runtime.token', env)
            .replaceAll('\\', '/'),
        '/mnt/storage/whale-girl/runtime/runtime.token');
  });

  test('plugin market accepts an XDG data directory', () {
    final service = PluginMarketService(
      rootDirectory: '/opt/whale-girl',
      dataDirectory: '/var/lib/whale-girl',
    );
    expect(
      service.preferredPluginsRoot.replaceAll('\\', '/'),
      '/var/lib/whale-girl/plugins',
    );
  });
}
