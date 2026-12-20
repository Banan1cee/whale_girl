import '../launcher_controller.dart';

/// Theme requests expose a fixed projection, never the host configuration.
class ThemeBridge {
  ThemeBridge(this.controller,
      {required this.isActive, required this.openNative});

  final LauncherAppController controller;
  final bool Function() isActive;
  final void Function(LauncherPage page) openNative;
  bool _disposed = false;

  void dispose() => _disposed = true;

  Map<String, Object?> call(Object? request) {
    Map<String, Object?> failure(String code) => {
          'ok': false,
          'error': {'code': code},
        };
    if (_disposed || !isActive()) return failure('THEME_INACTIVE');
    if (request is! Map ||
        request.length != 2 ||
        request['method'] is! String ||
        request['params'] is! Map) {
      return failure('INVALID_REQUEST');
    }
    final params = request['params'] as Map;
    final method = request['method'];
    Object? result;
    switch (method) {
      case 'app.getInfo':
        if (params.isNotEmpty) return failure('INVALID_PARAMS');
        result = {
          'version': controller.version,
          'sdkVersion': '1.0.0',
          'platform': controller.platform.isWindows
              ? 'windows'
              : controller.platform.isMacOS
                  ? 'macos'
                  : 'linux'
        };
      case 'runtime.getStatus':
        if (params.isNotEmpty) return failure('INVALID_PARAMS');
        final state = controller.snapshot;
        result = {
          'running': state.nodeUp,
          'ready': state.nodeReady,
          'bridgeConnected': state.bridgeOnline,
          'wechatConnected': state.wechatOnline,
          'uptimeSeconds': state.uptimeSeconds,
          'busy': controller.isBusy
        };
      case 'capabilities.get':
        if (params.isNotEmpty) return failure('INVALID_PARAMS');
        result = {
          'runtimeRead': true,
          'runtimeEvents': true,
          'nativeNavigation': true,
          'runtimeControl': false,
          'settingsWrite': false
        };
      case 'navigation.openNative':
        if (params.length != 1 || params['page'] is! String) {
          return failure('INVALID_PARAMS');
        }
        final matches =
            LauncherPage.values.where((p) => p.name == params['page']);
        if (matches.isEmpty) return failure('INVALID_PARAMS');
        openNative(matches.first);
        result = null;
      default:
        return failure('METHOD_NOT_ALLOWED');
    }
    return {'ok': true, 'result': result};
  }
}
