import 'dart:io';

import 'package:path/path.dart' as p;

import 'desktop_endpoint.dart';
import 'linux_runtime_client.dart';

abstract class HostPlatform {
  bool get isWindows;
  bool get isLinux;
  bool get isMacOS;
  bool get usesManagedRuntime;
  bool get bridgeSupported;

  String dataDirectory(String rootDirectory, Map<String, String> environment);
  File runtimeConfigFile(String rootDirectory, Map<String, String> environment);
  String kernelBaseUrl(String linuxUrl);
  String bridgeEntry(String rootDirectory);
  String bridgeRuntime(String rootDirectory);
  String nodeRuntime(String rootDirectory);
  bool shouldUseDesktopIpc(bool requiresHttp, Map<String, String> environment);
  Future<DesktopEndpoint> createDesktopEndpoint();
  String desktopIpcArgument();
  bool get desktopPortFallback;
  Future<({String path, String key, int pid})?> Function()? ipcResolver({
    required Map<String, String> environment,
    required LinuxRuntimeClient linuxRuntime,
    required DesktopEndpoint? Function() desktopEndpoint,
    required bool desktopIpcEnabled,
  });
  Future<void> openPath(String path);
}

abstract class HostPlatformBase implements HostPlatform {
  @override
  bool get isWindows => false;
  @override
  bool get isLinux => false;
  @override
  bool get isMacOS => false;
  @override
  bool get usesManagedRuntime => false;
  @override
  bool get bridgeSupported => false;
  @override
  bool get desktopPortFallback => false;

  // 与 Node resolveRuntimePaths 保持一致。只设置一项覆盖时，另一项也会转到 XDG。
  String _runtimeDirectory(String root, Map<String, String> env,
      {required bool data}) {
    final home = (isWindows ? env['USERPROFILE'] : env['HOME']) ??
        env['HOME'] ??
        env['USERPROFILE'] ??
        '';
    String expand(String key) {
      final value = env[key]?.trim() ?? '';
      if (value.isEmpty) return '';
      if (value == '~') return home;
      if (value.startsWith('~/')) {
        return p.normalize(p.join(home, value.substring(2)));
      }
      return p.normalize(p.isAbsolute(value) ? value : p.join(root, value));
    }

    final dataHome = expand('WHALE_DATA_HOME');
    final configHome = expand('WHALE_CONFIG_HOME');
    final override = data ? dataHome : configHome;
    if (override.isNotEmpty) return override;
    if (usesManagedRuntime || dataHome.isNotEmpty || configHome.isNotEmpty) {
      final xdg = expand(data ? 'XDG_DATA_HOME' : 'XDG_CONFIG_HOME');
      if (xdg.isNotEmpty) return p.join(xdg, 'whale-girl');
      if (home.isNotEmpty) {
        return data
            ? p.join(home, '.local', 'share', 'whale-girl')
            : p.join(home, '.config', 'whale-girl');
      }
    }
    return p.join(root, 'data');
  }

  @override
  String dataDirectory(String rootDirectory, Map<String, String> environment) =>
      _runtimeDirectory(rootDirectory, environment, data: true);

  @override
  File runtimeConfigFile(
          String rootDirectory, Map<String, String> environment) =>
      File(p.join(_runtimeDirectory(rootDirectory, environment, data: false),
          'config.json'));

  @override
  String kernelBaseUrl(String linuxUrl) => 'http://127.0.0.1:8787';

  @override
  bool shouldUseDesktopIpc(
          bool requiresHttp, Map<String, String> environment) =>
      false;

  @override
  Future<DesktopEndpoint> createDesktopEndpoint() async =>
      throw UnsupportedError('当前平台不支持桌面内核 IPC');

  @override
  String desktopIpcArgument() => throw UnsupportedError('当前平台不支持桌面内核 IPC');

  @override
  Future<({String path, String key, int pid})?> Function()? ipcResolver({
    required Map<String, String> environment,
    required LinuxRuntimeClient linuxRuntime,
    required DesktopEndpoint? Function() desktopEndpoint,
    required bool desktopIpcEnabled,
  }) =>
      null;

  String bundledRuntime(
      String rootDirectory, String relativePath, String fallback) {
    final bundled = p.join(rootDirectory, relativePath);
    return File(bundled).existsSync() ? bundled : fallback;
  }

  Future<void> openWith(String command, String path) async {
    await Process.start(command, <String>[path],
        mode: ProcessStartMode.detached);
  }
}

class UnsupportedHostPlatform extends HostPlatformBase {
  @override
  String bridgeEntry(String rootDirectory) => '';

  @override
  String bridgeRuntime(String rootDirectory) => '';

  @override
  String nodeRuntime(String rootDirectory) => 'node';

  @override
  Future<void> openPath(String path) => throw UnsupportedError('当前平台不支持打开文件位置');
}
