import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;

class VoiceHost {
  VoiceHost(this.root);
  final String root;
  bool get supported => Platform.isWindows;
  Future<Map<String, dynamic>> call(String action,
      [Map<String, dynamic> body = const {}]) async {
    if (!supported) throw UnsupportedError('当前平台尚无与原版等价的语音录制发送适配');
    final executable = p.join(root, 'runtime', 'python', 'python.exe');
    final script = p.join(root, 'bridge', 'voice_host.py');
    if (!File(executable).existsSync() || !File(script).existsSync()) {
      throw StateError('缺少语音适配器所需的包内 Python 或 bridge/voice_host.py');
    }
    final process = await Process.start(executable, ['-u', script, root],
        workingDirectory: root, runInShell: false);
    final output = process.stdout.transform(utf8.decoder).join();
    final errors = process.stderr.transform(utf8.decoder).join();
    process.stdin.write(jsonEncode({'action': action, ...body}));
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
