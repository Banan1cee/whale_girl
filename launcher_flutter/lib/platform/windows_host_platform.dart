import 'package:path/path.dart' as p;

import 'desktop_endpoint.dart';
import 'host_platform.dart';

class WindowsHostPlatform extends HostPlatformBase {
  @override
  bool get isWindows => true;

  @override
  bool get bridgeSupported => true;

  @override
  bool get desktopPortFallback => true;

  @override
  String bridgeEntry(String rootDirectory) =>
      p.normalize(p.absolute(p.join(rootDirectory, 'bridge', '__main__.py')));

  @override
  String bridgeRuntime(String rootDirectory) =>
      p.join(rootDirectory, 'runtime', 'python', 'python.exe');

  @override
  String nodeRuntime(String rootDirectory) =>
      bundledRuntime(rootDirectory, 'runtime/node.exe', 'node');

  @override
  Future<void> openPath(String path) => openWith('explorer.exe', path);

  @override
  bool shouldUseDesktopIpc(
          bool requiresHttp, Map<String, String> environment) =>
      !requiresHttp;

  @override
  Future<DesktopEndpoint> createDesktopEndpoint() async =>
      DesktopEndpoint.windows();

  @override
  String desktopIpcArgument() => DesktopEndpoint.windowsArgument;
}
