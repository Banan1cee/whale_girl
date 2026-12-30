import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/ui/pages/diagnostics_page.dart';

void main() {
  LauncherRuntimeSnapshot status(
      {bool online = true, bool? verified, int pid = 17, String account = 'a'}) {
    return LauncherRuntimeSnapshot.fromJson({
      'ok': true,
      'bridge': {
        'online': online,
        if (verified != null) 'accountOk': verified,
        'wechatPid': pid,
        'account': account,
      },
    });
  }

  test('在线自检只跟随已核验的微信进程', () {
    expect(uiaCheckTarget(status(verified: true)), (pid: 17, account: 'a'));
    expect(uiaCheckTarget(status(verified: false)), isNull);
    expect(uiaCheckTarget(status()), isNull);
    for (final pid in [-1, 0, 0x100000000]) {
      expect(uiaCheckTarget(status(verified: true, pid: pid)), isNull);
    }
  });

  test('已离线的旧 PID 不参与单窗自检，切号后丢弃此前的结果', () {
    final chosen = uiaCheckTarget(status(verified: true));
    expect(uiaCheckTarget(status(verified: true, online: false)),
        (pid: 0, account: ''));
    expect(uiaCheckTarget(status(verified: true, account: 'b')),
        isNot(equals(chosen)));
    expect(uiaCheckTarget(status(verified: true, pid: 18)), isNot(equals(chosen)));
  });
}
