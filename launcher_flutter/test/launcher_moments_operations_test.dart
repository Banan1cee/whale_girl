import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:whale_launcher/app/launcher_moments_operations.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';

void main() {
  test('comment assistant methods map account fields and fixed routes',
      () async {
    final requests = <String>[];
    final api = LauncherApi(client: MockClient((request) async {
      requests.add('${request.method} ${request.url.path}');
      if (request.url.path.endsWith('/snapshot')) {
        return Response(jsonEncode({'ok': true, 'account': 'wx-1'}), 200);
      }
      return Response(jsonEncode({'ok': true}), 200);
    }));
    final operations = LauncherMomentsOperations(api);
    expect((await operations.loadCommentSnapshot())['account'], 'wx-1');
    await operations.commentAction('check', account: 'wx-1');
    await operations.commentAction('reply',
        account: 'wx-1', id: 'post-1', content: '你好');
    await operations.saveCommentSettings(
        account: 'wx-1', revision: 3, settings: {'enabled': true});
    expect(requests, contains('POST /api/moments/comments/check'));
    expect(requests, contains('POST /api/moments/comments/reply'));
    expect(requests, contains('POST /api/moments/comments/settings'));
    await expectLater(operations.commentAction('reply', account: 'wx-1'),
        throwsA(isA<LauncherApiException>()));
    api.close();
  });
}
