import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/platform/linux_host_platform.dart';
import 'package:whale_launcher/platform/linux_runtime_client.dart';
import 'package:whale_launcher/platform/macos_host_platform.dart';
import 'package:whale_launcher/platform/windows_host_platform.dart';

void main() {
  final root = p.absolute('whale-girl');

  test('只覆盖一个目录时，桌面端与 Node 使用相同的 XDG 回退路径', () {
    final profile = p.join(root, 'profile');
    final config = p.join(root, 'settings');
    final data = p.join(root, 'files');
    for (final host in [WindowsHostPlatform(), MacOSHostPlatform()]) {
      final env = {'HOME': profile, 'USERPROFILE': profile};
      expect(host.dataDirectory(root, env), p.join(root, 'data'));
      expect(host.dataDirectory(root, {...env, 'WHALE_CONFIG_HOME': config}),
          p.join(profile, '.local', 'share', 'whale-girl'));
      expect(
          host.dataDirectory(root, {
            ...env,
            'WHALE_CONFIG_HOME': config,
            'XDG_DATA_HOME': data,
          }),
          p.join(data, 'whale-girl'));
      expect(
          host.runtimeConfigFile(root, {
            ...env,
            'WHALE_DATA_HOME': data,
            'XDG_CONFIG_HOME': config,
          }).path,
          p.join(config, 'whale-girl', 'config.json'));
      expect(host.dataDirectory(root, {...env, 'WHALE_DATA_HOME': '~/whale'}),
          p.join(profile, 'whale'));
      expect(
          host.dataDirectory(root, {...env, 'WHALE_DATA_HOME': 'files'}), data);
    }
  });

  test('Windows adapter owns local process and bridge paths', () {
    final host = WindowsHostPlatform();
    expect(host.usesManagedRuntime, isFalse);
    expect(host.bridgeSupported, isTrue);
    expect(host.bridgeEntry(root), p.join(root, 'bridge', '__main__.py'));
    expect(host.bridgeRuntime(root),
        p.join(root, 'runtime', 'python', 'python.exe'));
    expect(host.shouldUseDesktopIpc(false, const {}), isTrue);
    expect(host.shouldUseDesktopIpc(true, const {}), isFalse);
    expect(host.desktopPortFallback, isTrue);
  });

  test('Linux adapter owns XDG paths and supervisor bridge paths', () {
    final host = LinuxHostPlatform();
    const environment = <String, String>{
      'HOME': '/home/test',
      'XDG_DATA_HOME': '/data/test',
    };
    expect(host.usesManagedRuntime, isTrue);
    expect(host.dataDirectory('/opt/whale', environment),
        p.join('/data/test', 'whale-girl'));
    expect(
      host.bridgeEntry('/opt/whale'),
      p.normalize(
          p.absolute(p.join('/opt/whale', 'bridge_linux', '__main__.py'))),
    );
    expect(host.bridgeRuntime('/opt/whale'), 'python3');
    expect(
        host.kernelBaseUrl('http://127.0.0.1:9000'), 'http://127.0.0.1:9000');
    expect(
      host.ipcResolver(
        environment: const {'WHALE_DESKTOP_IPC': '1'},
        linuxRuntime: LinuxRuntimeClient(environment: environment),
        desktopEndpoint: () => null,
        desktopIpcEnabled: true,
      ),
      isNotNull,
    );
  });

  test('macOS adapter exposes desktop IPC while keeping WeChat bridge disabled',
      () {
    final host = MacOSHostPlatform();
    expect(host.usesManagedRuntime, isFalse);
    expect(host.bridgeSupported, isFalse);
    expect(host.bridgeEntry(root), isEmpty);
    expect(
      host.shouldUseDesktopIpc(
          false, const <String, String>{'WHALE_DESKTOP_IPC': '1'}),
      isTrue,
    );
    expect(
      host.shouldUseDesktopIpc(
          true, const <String, String>{'WHALE_DESKTOP_IPC': '1'}),
      isFalse,
    );
  });
}
