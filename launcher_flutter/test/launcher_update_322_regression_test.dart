import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_update.dart';
import 'package:whale_launcher/data/api/launcher_update_policy.dart';

// #322 的两种失效：同号缓存误报失败，异常候选阻断后续有效源。
void main() {
  test('同号在线清单一致不误报失败，异常候选不阻断更高序号有效源', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    final cached = <String, dynamic>{
      'latest': '4.6.4',
      'brand_latest': '4.6.4',
      'target': '4.6.4',
      'epoch': 1,
      'manifest_version': 29,
      'force_versions': <String>[],
      'force_after_hours': 12,
    };
    server.listen((request) async {
      switch (request.uri.path) {
        case '/same':
          request.response.write(jsonEncode(cached));
        case '/down':
          request.response.statusCode = 503;
        case '/bad-hours':
          // 真实 JSON 数字 1e999 溢出为 Infinity，不是字符串。
          request.response.write('{"latest":"4.6.4","brand_latest":"4.6.4",'
              '"target":"4.6.4","epoch":1,"manifest_version":29,'
              '"force_versions":[],"force_after_hours":1e999}');
        case '/newer':
          await Future<void>.delayed(const Duration(milliseconds: 60));
          request.response.write(jsonEncode({
            ...cached,
            'latest': '4.9.3',
            'brand_latest': '4.9.3',
            'target': '4.9.3',
            'manifest_version': 30,
          }));
        default:
          request.response.statusCode = 404;
      }
      await request.response.close();
    });

    final same =
        await LauncherUpdate.fetch(sources: ['$base/same', '$base/down']);
    expect(same, isNotNull);
    expect(same!.manifestVersion, 29);
    expect(same.version, '4.6.4');
    expect(same.evaluate('4.6.4', 1).policy, LauncherUpdatePolicy.none);

    // 对照：备源中第一份不可用、第三份有效 30 时仍能选到 30。
    final control = await LauncherUpdate.fetch(
        sources: ['$base/same', '$base/down', '$base/newer']);
    expect(control?.version, '4.9.3');
    expect(control?.manifestVersion, 30);

    // 同号异常候选先于有效 30 返回时，不能把坏值当成功而漏选 30。
    final mixed = await LauncherUpdate.fetch(
        sources: ['$base/same', '$base/bad-hours', '$base/newer']);
    expect(mixed?.version, '4.9.3');
    expect(mixed?.manifestVersion, 30);
  });

  test('非有限 force_after_hours 的真实 JSON 数字被当作损坏清单拒绝', () {
    expect(
        LauncherUpdate.parse(
            '{"latest":"4.9.3","epoch":1,"force_after_hours":1e999}'),
        isNull);
    expect(
        LauncherUpdate.fromFeed(
            '{"platform":"windows","latest":"4.9.3",'
            '"tag":"windows-v4.9.3",'
            '"files":["whale-girl-4.9.3-setup.exe"],'
            '"force_after_hours":1e999}',
            'windows'),
        isNull);
  });
}
