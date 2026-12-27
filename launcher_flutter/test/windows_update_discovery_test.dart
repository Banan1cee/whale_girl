import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_update.dart';

// 检查真正的 check() 入口，所有请求只到回环地址，不用线上清单或真实安装目录。
class _LocalRoutes extends HttpOverrides {
  _LocalRoutes(this.port);
  final int port;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _LocalClient(super.createHttpClient(context), port);
}

class _LocalClient implements HttpClient {
  _LocalClient(this.client, this.port);
  final HttpClient client;
  final int port;

  @override
  set connectionTimeout(Duration? timeout) =>
      client.connectionTimeout = timeout;

  @override
  Future<HttpClientRequest> getUrl(Uri url) =>
      client.getUrl(Uri.http('127.0.0.1:$port', '/${url.host}${url.path}'));

  @override
  void close({bool force = false}) => client.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('官网目录同步滞后时，Windows 检查更新仍发现主仓库的新版本', () async {
    final dir = await Directory.systemTemp.createTemp('whale-update-source-');
    addTearDown(() => dir.delete(recursive: true));
    await File('${dir.path}/package.json').writeAsString('{"updateEpoch":1}');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      const release = '/github.com/Banan1cee/whale_girl/releases';
      switch (request.uri.path) {
        case '/wgirl.zyyc.cc/updates/windows.json':
          request.response.write(jsonEncode({
            'platform': 'windows',
            'latest': '4.6.4',
            'tag': 'windows-v4.6.4',
            'files': ['whale-girl-4.6.4-setup.exe'],
          }));
        case '$release/download/windows-v4.6.4/release-manifest.json':
        case '/raw.githubusercontent.com/Banan1cee/whale_girl/main/release-manifest.json':
          request.response
              .write('{"latest":"4.6.4","epoch":1,"manifest_version":29}');
        case '$release/latest/download/release-manifest.json':
          request.response
              .write('{"latest":"4.9.3","epoch":1,"manifest_version":30}');
        default:
          request.response.statusCode = 404;
      }
      await request.response.close();
    });
    final result = await HttpOverrides.runWithHttpOverrides(
      () => LauncherUpdate.check(dir.path, '4.6.4'),
      _LocalRoutes(server.port),
    );
    expect(result.hasUpdate, isTrue);
    expect(result.release?.version, '4.9.3');
    expect(result.release?.manifestVersion, 30);
  }, skip: !Platform.isWindows);
}
