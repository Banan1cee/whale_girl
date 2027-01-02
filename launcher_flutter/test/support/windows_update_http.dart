import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

const downloadHosts = {
  'github.com',
  'gh-proxy.com',
  'ghproxy.net',
  'ghfast.top'
};

bool isProbe(http.BaseRequest request) =>
    request.headers['range'] == 'bytes=0-262143';

http.Response rangeResponse(http.BaseRequest request, List<int> bytes) {
  final range =
      RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(request.headers['range'] ?? '');
  expect(range, isNotNull, reason: '安装包请求必须使用有边界的分片');
  final start = int.parse(range![1]!);
  final end = math.min(int.parse(range[2]!), bytes.length - 1);
  expect(start, inInclusiveRange(0, end));
  return http.Response.bytes(bytes.sublist(start, end + 1), 206,
      headers: {'content-range': 'bytes $start-$end/${bytes.length}'});
}
