import 'dart:io';

import 'host_platform.dart';
import 'linux_host_platform.dart';
import 'macos_host_platform.dart';
import 'windows_host_platform.dart';

HostPlatform createHostPlatform() {
  if (Platform.isWindows) return WindowsHostPlatform();
  if (Platform.isLinux) return LinuxHostPlatform();
  if (Platform.isMacOS) return MacOSHostPlatform();
  return UnsupportedHostPlatform();
}
