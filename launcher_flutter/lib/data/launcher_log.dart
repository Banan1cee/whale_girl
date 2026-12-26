final _ansi = RegExp(r'\x1b\[[0-9;]*m');
final _wechatHeader = RegExp(
  r'^\d{2}:\d{2}:\d{2}\s+[EBI]\s+'
  r'\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\s+'
  r'\[wechatauto\]\s+\[(DEBUG|INFO|WARNING|ERROR|CRITICAL)\]',
);

/// wechatauto 把各级日志都写到 stderr。只信行首的结构化级别，
/// 避免正文里的 [INFO] 掩盖真正的异常，原始行保留给诊断导出。
bool isLauncherLogError(String line, {bool includeKeywords = false}) {
  if (line.contains('[wechatauto]')) {
    final header = _wechatHeader.firstMatch(line.replaceAll(_ansi, ''));
    if (header != null) {
      return header[1] == 'ERROR' || header[1] == 'CRITICAL';
    }
  }
  if (line.contains(' E ')) return true;
  if (!includeKeywords) return false;
  final lower = line.toLowerCase();
  return lower.contains(' error ') ||
      lower.contains('失败') ||
      lower.contains('异常') ||
      lower.contains('exception') ||
      RegExp(r'\sE\s').hasMatch(line);
}
