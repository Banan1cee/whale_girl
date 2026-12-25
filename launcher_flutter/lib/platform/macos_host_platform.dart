import 'desktop_endpoint.dart';
import 'host_platform.dart';
import 'linux_runtime_client.dart';

class MacOSHostPlatform extends HostPlatformBase {
  @override
  bool get isMacOS => true;

  @override
  String bridgeEntry(String rootDirectory) => '';

  @override
  String bridgeRuntime(String rootDirectory) => 'python3';

  @override
  String nodeRuntime(String rootDirectory) =>
      bundledRuntime(rootDirectory, 'runtime/node', 'node');

  @override
  Future<void> openPath(String path) => openWith('open', path);

  @override
  bool shouldUseDesktopIpc(
          bool requiresHttp, Map<String, String> environment) =>
      environment['WHALE_DESKTOP_IPC'] == '1' && !requiresHttp;

  @override
  Future<DesktopEndpoint> createDesktopEndpoint() => DesktopEndpoint.macos();

  @override
  String desktopIpcArgument() => DesktopEndpoint.macosArgument;

  @override
  Future<({String path, String key, int pid})?> Function()? ipcResolver({
    required Map<String, String> environment,
    required LinuxRuntimeClient linuxRuntime,
    required DesktopEndpoint? Function() desktopEndpoint,
    required bool desktopIpcEnabled,
  }) {
    if (!desktopIpcEnabled) return null;
    return () async {
      final current = desktopEndpoint();
      if (current == null) return null;
      return (path: current.path, key: current.key, pid: current.pid);
    };
  }
}
