import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/theme/theme_resource_uri.dart';

void main() {
  for (final platform in ['windows', 'linux', 'macos']) {
    test('$platform isolates nested resources and keeps relative URL semantics',
        () {
      final origin =
          ThemeResourceOrigin('ui/views/index.html', platform: platform);
      final other =
          ThemeResourceOrigin('ui/views/index.html', platform: platform);
      final base = origin.entry;
      expect(origin.usesWebView2, platform == 'windows');
      expect(base.scheme == 'https', platform == 'windows');
      expect(base.scheme, isNot('file'));
      expect(origin.customSchemes,
          platform == 'windows' ? isEmpty : [base.scheme]);
      expect(origin.resourcePath(base.resolve('style.css?v=1')),
          'ui/views/style.css');
      expect(
          origin.resourcePath(base.resolve('js/app.js')), 'ui/views/js/app.js');
      expect(origin.resourcePath(base.resolve('../assets/icon.svg')),
          'ui/assets/icon.svg');
      expect(origin.isEntry(base), true);
      expect(origin.isEntry(base.resolve('style.css')), false);
      expect(origin.isEntry(other.entry), false);
      for (final uri in [
        other.entry.resolve('js/app.js'),
        base.resolve('js%2fapp.js'),
        base.replace(scheme: 'file'),
        base.replace(host: 'other.invalid'),
        base.replace(userInfo: 'user'),
        base.replace(port: 4321)
      ]) {
        expect(origin.resourcePath(uri), isNull);
      }
    });
  }
}
