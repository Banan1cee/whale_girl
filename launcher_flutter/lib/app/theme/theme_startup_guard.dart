import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 未完成的主题启动标记在下次启动时触发原生恢复。
class ThemeStartupGuard {
  ThemeStartupGuard(String dataDirectory)
      : _file = File(p.join(dataDirectory, 'theme-startup.json'));

  final File _file;
  String? _loading;

  static bool explicitlyRequested(
    List<String> arguments,
    Map<String, String> environment,
  ) =>
      arguments.contains('--safe-mode') ||
      environment['WHALE_LAUNCHER_SAFE_MODE'] == '1';

  bool get needsRecovery {
    if (File('${_file.path}.tmp').existsSync()) return true;
    if (!_file.existsSync()) return false;
    try {
      final value = jsonDecode(_file.readAsStringSync());
      return value is! Map ||
          (value['state'] != 'ready' && value['state'] != 'cancelled');
    } catch (_) {
      return true;
    }
  }

  void begin(String themeId) => _write('loading', themeId);

  void markReady(String themeId) => _write('ready', themeId);

  void markFailed(String themeId) => _write('failed', themeId);

  // 只有当前实例主动关闭时才能取消本轮加载。安全模式下不要清掉
  // 上一轮崩溃或已失败的记录，否则下次启动又会执行有问题的主题。
  void cancelLoading() {
    final id = _loading;
    if (id != null) _write('cancelled', id);
  }

  void _write(String state, String themeId) {
    _file.parent.createSync(recursive: true);
    // 先写临时文件，异常退出导致标记损坏时仍按恢复处理。
    final temporary = File('${_file.path}.tmp');
    temporary.writeAsStringSync(
        jsonEncode({'state': state, 'themeId': themeId}),
        flush: true);
    if (_file.existsSync()) _file.deleteSync();
    temporary.renameSync(_file.path);
    _loading = state == 'loading' ? themeId : null;
  }
}
