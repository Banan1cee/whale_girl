import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

void main() {
  test('port discovery follows the current installation and validates the port',
      () async {
    final root = await Directory.systemTemp.createTemp('whale-port-');
    addTearDown(() => root.delete(recursive: true));
    final platform = LauncherPlatform(root.path);
    final app = LauncherAppController(platform: platform);
    addTearDown(app.dispose);
    expect(app.api.baseUrl, 'http://127.0.0.1:8787');
    await Directory(platform.dataDirectory).create();
    final cfg = File('${root.path}/config.json');
    await cfg.writeAsString('{"server":{"port":18999}}');
    expect(app.api.baseUrl, 'http://127.0.0.1:18999');
    final current = File('${platform.dataDirectory}/config.json');
    await current.writeAsString('{"server":{"port":19200}}');
    expect(app.api.baseUrl, 'http://127.0.0.1:19200');
    final file = File('${platform.dataDirectory}/server-port.txt');
    await file.writeAsString(' 18787\n');
    expect(app.api.baseUrl, 'http://127.0.0.1:18787');
    final api = LauncherApi(
        portResolver: platform.kernelPort,
        client: MockClient((req) async {
          expect(req.url.host, '127.0.0.1');
          expect(req.url.port, int.parse(await file.readAsString()));
          return http.Response('{"ok":true}', 200);
        }));
    addTearDown(api.close);
    expect((await api.status()).port, 18787);
    await file.writeAsString('19898');
    await api.post('/api/mock', <String, dynamic>{});
    expect((await api.status()).port, 19898);
    for (final bad in [
      '0',
      '-1',
      '65536',
      '8787@example.org',
      'https://example.org',
      '0x50',
      ''
    ]) {
      await file.writeAsString(bad);
      expect(app.api.baseUrl, 'http://127.0.0.1:19200');
    }
  });
}
