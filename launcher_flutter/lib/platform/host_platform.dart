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

  @override
  String dataDirectory(String rootDirectory, Map<String, String> environment) {
    final configured = environment['WHALE_DATA_HOME'];
    return configured != null && configured.isNotEmpty
        ? configured
        : p.join(rootDirectory, 'data');
  }

  @override
  File runtimeConfigFile(
      String rootDirectory, Map<String, String> environment) {
    final configHome = environment['WHALE_CONFIG_HOME']?.trim() ?? '';
    if (configHome.isNotEmpty) return File(p.join(configHome, 'config.json'));
    final dataHome = environment['WHALE_DATA_HOME']?.trim() ?? '';
    if (dataHome.isNotEmpty) {
      final xdgConfig = environment['XDG_CONFIG_HOME']?.trim() ?? '';
      final home = environment['HOME']?.trim() ??
          environment['USERPROFILE']?.trim() ??
          '';
      final configRoot = xdgConfig.isNotEmpty
          ? xdgConfig
          : (home.isNotEmpty ? p.join(home, '.config') : '');
      if (configRoot.isNotEmpty) {
        return File(p.join(configRoot, 'whale-girl', 'config.json'));
      }
    }
    return File(p.join(rootDirectory, 'data', 'config.json'));
  }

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
