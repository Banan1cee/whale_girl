import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;

class VoiceHost {
  VoiceHost(this.root);
  final String root;
  bool get supported => Platform.isWindows;
  Future<Map<String, dynamic>> call(String action,
          [Map<String, dynamic> body = const {}]) =>
      _run(action, body);

  Future<Map<String, dynamic>> sendTest(
          void Function(String, String) onProgress) =>
      _run('test', const {'progress': true}, onProgress: onProgress);

  Future<Map<String, dynamic>> _run(String action, Map<String, dynamic> body,
      {void Function(String, String)? onProgress}) async {
    if (!supported) throw UnsupportedError('当前平台尚无与原版等价的语音录制发送适配');
    final executable = p.join(root, 'runtime', 'python', 'python.exe');
    final script = p.join(root, 'bridge', 'voice_host.py');
    if (!File(executable).existsSync() || !File(script).existsSync()) {
      throw StateError('缺少语音适配器所需的包内 Python 或 bridge/voice_host.py');
    }
    final process = await Process.start(
      executable,
      ['-s', '-u', script, root],
      workingDirectory: root,
      runInShell: false,
      environment: const {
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
    final errors = process.stderr.transform(utf8.decoder).join();
    process.stdin.write(jsonEncode({...body, 'action': action}));
    await process.stdin.close();
    final code = await process.exitCode.timeout(const Duration(seconds: 220),
        onTimeout: () {
      process.kill();
      throw StateError('语音适配器执行超时');
    });
    await errors;
    final text = await output;
    final result = jsonDecode(text) as Map<String, dynamic>;
    if (code != 0 || result['ok'] != true) {
      throw StateError('${result['error'] ?? '语音操作失败'}');
    }
    return result;
  }
}
