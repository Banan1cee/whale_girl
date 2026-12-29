import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/theme/launcher_theme_html.dart';

void main() {
  test('injects a restrictive policy into an existing head', () {
    final html =
        secureLauncherThemeHtml('<html><head><title>x</title></head></html>');
    expect(html, contains('<head><meta http-equiv="Content-Security-Policy"'));
    expect(html, contains("connect-src 'none'"));
    expect(html, contains("default-src 'none'"));
    expect(html, contains("script-src 'self' 'unsafe-inline' 'unsafe-eval'"));
  });

  test('only the full editor may use local computation workers', () {
    const source = '<html><head><title>test</title></head></html>';
    final normal = secureLauncherThemeHtml(source);
    expect(normal, isNot(contains('worker-src blob:')));
    expect(normal, contains("child-src 'none'"));
    final editor = secureLauncherThemeHtml(source, localWorkers: true);
    expect(editor, contains('worker-src blob:;'));
    for (final directive in [
      'connect-src',
      'frame-src',
      'child-src',
      'object-src',
      'default-src',
    ]) {
      expect(editor, contains("$directive 'none';"));
    }
    expect(editor, isNot(contains('script-src blob:')));
    expect(editor, isNot(contains('https:')));
  });

  test('adds a head when omitted and retains local document content', () {
    final html = secureLauncherThemeHtml(
        '<html><body><img src="images/a.png"></body></html>');
    expect(html,
        contains('<html><head><meta http-equiv="Content-Security-Policy"'));
    expect(html, contains('<img src="images/a.png">'));
  });

  test('supports html fragments', () {
    final html = secureLauncherThemeHtml('<canvas></canvas>');
    expect(
        html, startsWith('<head><meta http-equiv="Content-Security-Policy"'));
    expect(html, endsWith('<canvas></canvas>'));
  });
}
