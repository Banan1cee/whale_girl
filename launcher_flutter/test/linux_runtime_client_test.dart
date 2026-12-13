import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/platform/linux_runtime_client.dart';

void main() {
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
}
