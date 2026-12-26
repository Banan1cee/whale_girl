import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_announcement_inbox.dart';
import 'package:whale_launcher/data/api/launcher_announcements.dart';

LauncherAnnouncement _notice(String id, {String action = 'none'}) =>
    LauncherAnnouncement(id: id, title: id, body: '$id 正文', action: action);

void main() {
  test('升级旧缓存后首次回环请求失败，补拉成功只显示新公告，重新启动已读', () async {
    final data = await Directory.systemTemp.createTemp('whale-upgrade-notice-');
    addTearDown(() => data.delete(recursive: true));
    final cache = File('${data.path}/announcements-cache.json');
    await cache.writeAsString('''
      {"manifest_version":5,"announcements":[
        {"id":"old","title":"撤下的公告","body":"历史内容"}]}
    ''');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var requests = 0;
    server.listen((request) async {
      if (++requests == 1) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
      } else {
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'manifest_version': 6,
          'config': {'popups_enabled': true, 'max_popups_per_launch': 1},
          'announcements': [
            {'id': 'restored', 'title': '主仓库恢复', 'body': '公告内容'},
          ],
        }));
      }
      await request.response.close();
    });
    LauncherAnnouncementInbox open() => LauncherAnnouncementInbox(
          client: LauncherAnnouncements(data.path,
              version: '4.6.3.2',
              sources: ['http://127.0.0.1:${server.port}/announcements.json']),
        );
    final first = open();
    addTearDown(first.dispose);
    await first.refreshOnLaunch();
    expect(requests, 2);
    expect(first.startupPopupBatch.single.id, 'restored');
    expect(jsonDecode(await cache.readAsString())['manifest_version'], 6);
    await first.markRead(['restored']);
    final second = open();
    addTearDown(second.dispose);
    await second.refreshOnLaunch();
    expect(requests, 3);
    expect(second.items.single.id, 'restored');
    expect(second.startupPopupBatch, isEmpty);
  });

  for (final cached in [true, false]) {
    test('启动首轮取公告失败后只补拉一次，缓存=$cached', () async {
      var calls = 0;
      final inbox = LauncherAnnouncementInbox(
        loadFeed: () async {
          if (++calls == 1) {
            if (!cached) throw const HttpException('temporary failure');
            return LauncherAnnouncementFeed(
                items: [_notice('withdrawn')], fromCache: true);
          }
          return LauncherAnnouncementFeed(items: [_notice('restored')]);
        },
        markRead: (_) async => const <String, String>{},
      );
      addTearDown(inbox.dispose);
      await inbox.refreshOnLaunch();
      expect(calls, 2);
      expect(inbox.items.map((item) => item.id), ['restored']);
      expect(inbox.startupPopupBatch.single.id, 'restored');
      await inbox.markRead(['restored']);
      expect(inbox.startupPopupBatch, isEmpty);
    });
  }

  test('启动持续离线时只补拉一轮，旧缓存不会弹出', () async {
    var calls = 0;
    final inbox = LauncherAnnouncementInbox(
      loadFeed: () async {
        calls++;
        return LauncherAnnouncementFeed(
            items: [_notice('old')], fromCache: true);
      },
      markRead: (_) async => const <String, String>{},
    );
    addTearDown(inbox.dispose);
    await inbox.refreshOnLaunch();
    expect(calls, 2);
    expect(inbox.startupPopupBatch, isEmpty);
    expect(inbox.items.single.id, 'old');
  });

  test('启动读到已撤回的空清单时不会重新拉取旧内容', () async {
    var calls = 0;
    final inbox = LauncherAnnouncementInbox(
      loadFeed: () async {
        calls++;
        return LauncherAnnouncementFeed(items: []);
      },
      markRead: (_) async => const <String, String>{},
    );
    addTearDown(inbox.dispose);
    await inbox.refreshOnLaunch();
    expect(calls, 1);
    expect(inbox.startupPopupBatch, isEmpty);
  });

  test('铃铛已刷新成功时启动任务不会再发第三次请求', () async {
    var calls = 0;
    final inbox = LauncherAnnouncementInbox(
      loadFeed: () async {
        if (++calls == 1) throw const HttpException('offline');
        return LauncherAnnouncementFeed(items: [_notice('restored')]);
      },
      markRead: (_) async => const <String, String>{},
    );
    addTearDown(inbox.dispose);
    final start = inbox.refreshOnLaunch();
    await Future<void>.delayed(Duration.zero);
    await inbox.refresh();
    await inbox.markRead(['restored']);
    await start;
    expect(calls, 2);
    expect(inbox.startupPopupBatch, isEmpty);
  });

  test('启动已取消时不继续重试', () async {
    var calls = 0;
    final inbox = LauncherAnnouncementInbox(
      loadFeed: () async {
        calls++;
        throw const HttpException('offline');
      },
      markRead: (_) async => const <String, String>{},
    );
    final start = inbox.refreshOnLaunch();
    await Future<void>.delayed(Duration.zero);
    inbox.dispose();
    await start;
    expect(calls, 1);
  });

  test('关窗时等待首帧触发的已读状态写入结束', () async {
    final disk = Completer<Map<String, String>>();
    final inbox = LauncherAnnouncementInbox(
      loadFeed: () async => LauncherAnnouncementFeed(items: [_notice('main')]),
      markRead: (_) => disk.future,
    );
    addTearDown(inbox.dispose);
    await inbox.refresh();
    final writing = inbox.markRead(['main']);
    var closed = false;
    final closing = inbox.flushReadState().then((_) => closed = true);
    await Future<void>.delayed(Duration.zero);
    expect(closed, isFalse);
    disk.complete({'main': '2026-12-26T00:00:00Z'});
    await writing;
    await closing;
    expect(closed, isTrue);
    expect(inbox.unreadCount, 0);
  });

  test('离线时旧版缓存可以回看，但不能在升级时弹出之前撤回的公告', () async {
    final data = await Directory.systemTemp.createTemp('whale-old-notices-');
    addTearDown(() => data.delete(recursive: true));
    await File('${data.path}/announcements-cache.json').writeAsString('''
      {"manifest_version":3,"config":{"popups_enabled":true},
       "announcements":[{"id":"old","title":"旧公告","body":"历史内容"}]}
    ''');
    final inbox = LauncherAnnouncementInbox(
      client: LauncherAnnouncements(data.path, sources: const []),
    );
    addTearDown(inbox.dispose);
    await inbox.refresh();
    expect(inbox.items.single.title, '旧公告');
    expect(inbox.startupPopupBatch, isEmpty);
  });

  test('清单中重复的公告 ID 每次只显示一条', () async {
    final data = await Directory.systemTemp.createTemp('whale-duplicates-');
    addTearDown(() => data.delete(recursive: true));
    await File('${data.path}/announcements.json').writeAsString('''
      {"manifest_version":6,"announcements":[
        {"id":"same","title":"公告","body":"正文"},
        {"id":"same","title":"重复","body":"正文"}]}
    ''');
    final inbox = LauncherAnnouncementInbox(
      client: LauncherAnnouncements(data.path, sources: const []),
    );
    addTearDown(inbox.dispose);
    await inbox.refresh();
    expect(inbox.items.single.title, '公告');
    expect(inbox.startupPopupBatch, hasLength(1));
  });

  test('启动弹窗批次遵守 config 开关、上限、列表顺序和已读过滤', () async {
    final items = [
      for (var i = 1; i <= 5; i++) _notice('notice-$i'),
    ];
    LauncherAnnouncementFeed make(LauncherNoticeConfig config) =>
        LauncherAnnouncementFeed(
            items: items, config: config, readIds: {'notice-2'});

    var config = const LauncherNoticeConfig(maxPopupsPerLaunch: 2);
    late LauncherAnnouncementInbox inbox;
    inbox = LauncherAnnouncementInbox(
      loadFeed: () async => make(config),
      markRead: (_) async => const <String, String>{},
    );
    addTearDown(inbox.dispose);
    await inbox.refresh();
    expect(inbox.unreadCount, 4);
    expect(inbox.startupPopupBatch.map((item) => item.id),
        ['notice-1', 'notice-3']);
    expect(inbox.startupPopupBatch.map((item) => item.id),
        isNot(contains('notice-2')),
        reason: '已读公告不再自动弹');

    config = const LauncherNoticeConfig(maxPopupsPerLaunch: 10);
    await inbox.refresh();
    expect(inbox.startupPopupBatch.map((item) => item.id),
        ['notice-1', 'notice-3', 'notice-4', 'notice-5']);

    config = const LauncherNoticeConfig(popupsEnabled: false);
    await inbox.refresh();
    expect(inbox.startupPopupBatch, isEmpty);
    expect(inbox.unreadCount, 4, reason: '关闭弹窗仍保留未读角标');

    config = const LauncherNoticeConfig(maxPopupsPerLaunch: 0);
    await inbox.refresh();
    expect(inbox.startupPopupBatch, isEmpty);
  });

  test('记已读立即清角标，写盘合并已读并防止在途旧快照重新点亮', () async {
    final saved = <String, String>{};
    final pending = Completer<LauncherAnnouncementFeed>();
    var first = true;
    final inbox = LauncherAnnouncementInbox(
      loadFeed: () {
        if (first) {
          first = false;
          return pending.future;
        }
        return Future.value(LauncherAnnouncementFeed(
          items: [_notice('notice-a'), _notice('notice-b')],
          readIds: saved.keys.toSet(),
        ));
      },
      markRead: (ids) async {
        saved.addAll({for (final id in ids) id: '2026-12-22T00:00:00.000Z'});
        return Map<String, String>.from(saved);
      },
    );
    addTearDown(inbox.dispose);
    final refreshing = inbox.refresh();
    await inbox.markRead(['notice-a']);
    expect(inbox.unreadCount, 0, reason: '在首份 feed 未到前也先按用户操作消角标');
    pending.complete(LauncherAnnouncementFeed(
      items: [_notice('notice-a'), _notice('notice-b')],
      readIds: const <String>{},
    ));
    await refreshing;
    expect(inbox.unreadIds, {'notice-b'},
        reason: '在途读取的旧磁盘快照不能把刚点的 notice-a 重新变成未读');
    expect(inbox.feed!.readIds, contains('notice-a'));

    await inbox.markAllRead();
    expect(inbox.unreadCount, 0);
    expect(saved.keys.toSet(), {'notice-a', 'notice-b'});
    expect(inbox.feed!.readIds, containsAll(['notice-a', 'notice-b']));

    await inbox.refresh();
    expect(inbox.unreadCount, 0, reason: '重新加载只包含已读记录，不再提醒');
  });

  test('刷新失败保留上次成功公告与角标；周期检查静默更新缓存', () async {
    var fail = false;
    var loads = 0;
    final inbox = LauncherAnnouncementInbox(
      refreshInterval: const Duration(milliseconds: 30),
      loadFeed: () async {
        loads++;
        if (fail) throw Exception('offline');
        return LauncherAnnouncementFeed(items: [_notice('notice-a')]);
      },
      markRead: (_) async => const <String, String>{},
    );
    addTearDown(inbox.dispose);
    expect(await inbox.refresh(), isNotNull);
    expect(inbox.unreadCount, 1);
    fail = true;
    expect(await inbox.refresh(), isNull);
    expect(inbox.items.single.id, 'notice-a');
    expect(inbox.unreadCount, 1, reason: '离线刷新失败不能清空已有角标');

    fail = false;
    inbox.startPeriodicRefresh();
    await Future<void>.delayed(const Duration(milliseconds: 180));
    expect(loads, greaterThanOrEqualTo(3));
    expect(inbox.unreadCount, 1);
    inbox.dispose();
    final afterDispose = loads;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(loads, afterDispose, reason: '关闭启动器后周期检查必须停止');
  });
}
