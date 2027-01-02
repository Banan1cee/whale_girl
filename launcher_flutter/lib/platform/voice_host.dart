import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;

class VoiceHost {
  VoiceHost(this.root, {bool? linux, this.environment = const {}})
      : _linux = linux ?? Platform.isLinux;
  final bool _linux;
  final Map<String, String> environment;
  final String root;
  bool get supported =>
      Platform.isWindows ||
      (_linux &&
          File(p.join(root, 'bridge_linux', 'voice_host.py')).existsSync() &&
          File(p.join(root, 'bridge', 'voice_media.py')).existsSync());
  Future<Map<String, dynamic>> call(String action,
          [Map<String, dynamic> body = const {}]) =>
      _run(action, body);

  Future<Map<String, dynamic>> sendTest(
          void Function(String, String) onProgress) =>
      _run('test', const {'progress': true}, onProgress: onProgress);

  Future<Map<String, dynamic>> _run(String action, Map<String, dynamic> body,
      {void Function(String, String)? onProgress}) async {
    if (!supported) throw UnsupportedError('当前平台尚无与原版等价的语音录制发送适配');
    final executable = _linux
        ? '/usr/bin/python3'
        : p.join(root, 'runtime', 'python', 'python.exe');
    final script =
        p.join(root, _linux ? 'bridge_linux' : 'bridge', 'voice_host.py');
    if (!File(executable).existsSync() || !File(script).existsSync()) {
      throw StateError(_linux
          ? '请安装系统 Python 3 并检查桌面包是否完整'
          : '缺少语音适配器所需的包内 Python 或 bridge/voice_host.py');
    }
    final process = await Process.start(
      executable,
      _linux
          ? ['-s', '-B', '-u', '-m', 'bridge_linux.voice_host']
          : ['-s', '-u', script, root],
      workingDirectory: root,
      runInShell: false,
      environment: {
        if (_linux) ...environment,
        if (_linux) 'PYTHONPATH': '',
        'PYTHONNOUSERSITE': '1',
        'PYTHONIOENCODING': 'utf-8',
        'PYTHONUTF8': '1',
      },
    );
    final lines = process.stdout.transform(utf8.decoder);
    final output = onProgress == null
        ? lines.join()
        : lines.transform(const LineSplitter()).where((line) {
            final row = jsonDecode(line) as Map<String, dynamic>;
            if (row['progress'] is! String) return true;
            onProgress(row['testId'] as String, row['progress'] as String);
            return false;
          }).join();
    final errors = process.stderr.drain<void>();
    process.stdin.write(jsonEncode({...body, 'action': action}));
    await process.stdin.close();
    final code = await process.exitCode.timeout(const Duration(seconds: 220),
        onTimeout: () {
      process.kill();
      throw StateError('语音适配器执行超时');
    });
    await errors;
    final text = await output;
    if (text.trim().isEmpty) throw StateError('语音适配器未返回结果，请检查 Python 依赖');
    final result = jsonDecode(text) as Map<String, dynamic>;
    if (code != 0 || result['ok'] != true) {
      throw StateError('${result['error'] ?? '语音操作失败'}');
    }
    return result;
  }
}
