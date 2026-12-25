import 'package:path/path.dart' as p;

import 'desktop_endpoint.dart';
import 'host_platform.dart';
import 'linux_runtime_client.dart';

class LinuxHostPlatform extends HostPlatformBase {
  @override
  bool get isLinux => true;

  @override
  bool get usesManagedRuntime => true;

  @override
  bool get bridgeSupported => true;

  @override
  String bridgeEntry(String rootDirectory) => p.normalize(
      p.absolute(p.join(rootDirectory, 'bridge_linux', '__main__.py')));

  @override
  String bridgeRuntime(String rootDirectory) => 'python3';

  @override
  String nodeRuntime(String rootDirectory) =>
      bundledRuntime(rootDirectory, 'runtime/node', 'node');

  @override
  Future<void> openPath(String path) => openWith('xdg-open', path);

  @override
  String dataDirectory(String rootDirectory, Map<String, String> environment) {
    final configured = environment['WHALE_DATA_HOME'];
    if (configured != null && configured.isNotEmpty) return configured;
    final xdg = environment['XDG_DATA_HOME'];
    if (xdg != null && xdg.isNotEmpty) return p.join(xdg, 'whale-girl');
    final home = environment['HOME'];
    if (home != null && home.isNotEmpty) {
      return p.join(home, '.local', 'share', 'whale-girl');
    }
    return p.join(rootDirectory, 'data');
  }

  @override
  String kernelBaseUrl(String linuxUrl) => linuxUrl;

  @override
  bool shouldUseDesktopIpc(
          bool requiresHttp, Map<String, String> environment) =>
      false;

  @override
  Future<({String path, String key, int pid})?> Function()? ipcResolver({
    required Map<String, String> environment,
    required LinuxRuntimeClient linuxRuntime,
    required DesktopEndpoint? Function() desktopEndpoint,
    required bool desktopIpcEnabled,
  }) {
    if (environment['WHALE_DESKTOP_IPC'] != '1') return null;
    return linuxRuntime.kernelEndpoint;
  }
}
