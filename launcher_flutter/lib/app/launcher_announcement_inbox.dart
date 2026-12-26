import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/api/launcher_announcements.dart';

typedef AnnouncementFeedLoader = Future<LauncherAnnouncementFeed> Function();
typedef AnnouncementReadWriter = Future<Map<String, String>> Function(
    Iterable<String> ids);

/// 启动器共享的公告收件箱：保存最近一次成功读取的可见公告与未读状态，
/// 供顶栏角标、公告中心、启动弹窗和每 6 小时的静默刷新使用。
///
/// 公告永远不阻断启动：读取失败只保留旧内容或维持空列表，不清掉已有的已读记录。
class LauncherAnnouncementInbox extends ChangeNotifier {
  LauncherAnnouncementInbox({
    LauncherAnnouncements? client,
    AnnouncementFeedLoader? loadFeed,
    AnnouncementReadWriter? markRead,
    this.refreshInterval = const Duration(hours: 6),
  })  : assert(client != null || loadFeed != null),
        _loadFeed = loadFeed ?? client!.loadFeed,
        _markRead = markRead ?? client!.markRead;

  final AnnouncementFeedLoader _loadFeed;
  final AnnouncementReadWriter _markRead;
  final Duration refreshInterval;

  LauncherAnnouncementFeed? _feed;
  final Set<String> _knownRead = <String>{};
  Set<String> _unreadIds = <String>{};
  Future<LauncherAnnouncementFeed?>? _activeRefresh;
  final _pendingWrites = <Future<void>>{};
  Timer? _periodicTimer;
  bool _disposed = false;

  LauncherAnnouncementFeed? get feed => _feed;
  bool get hasFeed => _feed != null;
  bool get refreshing => _activeRefresh != null;
  Set<String> get unreadIds => Set<String>.unmodifiable(_unreadIds);
  List<LauncherAnnouncement> get items =>
      _feed?.items ?? const <LauncherAnnouncement>[];
  int get unreadCount => _unreadIds.length;
  LauncherNoticeConfig get config =>
      _feed?.config ?? const LauncherNoticeConfig();

  /// 仅启动时的未读批次：先按 config 决定是否弹、弹几条，再取列表顺序。
  List<LauncherAnnouncement> get startupPopupBatch {
    final current = _feed;
    // 旧版缓存可能含已撤回的公告；离线时仅供铃铛回看。
    if (current == null || current.fromCache || !current.config.popupsEnabled) {
      return const <LauncherAnnouncement>[];
    }
    final limit = current.config.maxPopupsPerLaunch;
    if (limit <= 0) return const <LauncherAnnouncement>[];
    final batch = items
        .where((item) => _unreadIds.contains(item.id))
        .take(limit)
        .toList(growable: false);
    return List<LauncherAnnouncement>.unmodifiable(batch);
  }

  /// 首轮请求撞上网络刚恢复时，再给线上清单一次机会。
  /// 周期刷新不弹窗，因此本次启动不能只等下个周期。
  Future<void> refreshOnLaunch() async {
    final first = await refresh();
    if (_disposed || (first != null && !first.fromCache)) return;
    await Future<void>.delayed(const Duration(milliseconds: 500));
    // 等待期间打开铃铛可能已经拿到最新清单，撤下公告的空清单也有效。
    if (_disposed || _feed?.fromCache == false) return;
    await refresh();
  }

  /// 拉取一次公告并更新角标。失败返回 null，保留上一份成功结果；
  /// 同一时刻已有读取时复用它，避免启动与周期检查撞在一起。
  Future<LauncherAnnouncementFeed?> refresh() {
    if (_activeRefresh != null) return _activeRefresh!;
    final request = _refresh().whenComplete(() {
      _activeRefresh = null;
    });
    _activeRefresh = request;
    return request;
  }

  Future<LauncherAnnouncementFeed?> _refresh() async {
    try {
      final loaded = await _loadFeed();
      if (_disposed) return loaded;
      // 写盘可能晚于刚点击已读；在途刷新不能用旧磁盘快照把角标重新点亮。
      _knownRead.addAll(loaded.readIds);
      final normalized = LauncherAnnouncementFeed(
        items: loaded.items,
        config: loaded.config,
        fromCache: loaded.fromCache,
        readIds: _knownRead,
      );
      _feed = normalized;
      _unreadIds = normalized.unread.map((item) => item.id).toSet();
      notifyListeners();
      return normalized;
    } catch (_) {
      return null;
    }
  }

  /// 记已读并立即更新角标；落盘失败时本次会话仍保持已读，避免同批反复弹。
  Future<void> markRead(Iterable<String> ids) {
    final write = _saveRead(ids);
    _pendingWrites.add(write);
    return write.whenComplete(() => _pendingWrites.remove(write));
  }

  Future<void> flushReadState() async {
    await Future.wait(_pendingWrites.toList());
  }

  Future<void> _saveRead(Iterable<String> ids) async {
    final valid = <String>{
      for (final id in ids)
        if (id.isNotEmpty) id,
    };
    if (valid.isEmpty) return;
    _knownRead.addAll(valid);
    _unreadIds.removeAll(valid);
    _rebuildFeedReadIds();
    if (!_disposed) notifyListeners();
    Map<String, String> saved;
    try {
      saved = await _markRead(valid);
    } catch (_) {
      return;
    }
    if (_disposed) return;
    _knownRead.addAll(saved.keys);
    // 当前可见公告里，磁盘已读但尚未反映到内存的条目也一起消掉角标。
    _unreadIds.removeAll(saved.keys);
    _rebuildFeedReadIds();
    notifyListeners();
  }

  void _rebuildFeedReadIds() {
    final current = _feed;
    if (current == null) return;
    _feed = LauncherAnnouncementFeed(
      items: current.items,
      config: current.config,
      fromCache: current.fromCache,
      readIds: _knownRead,
    );
    _unreadIds = _feed!.unread.map((item) => item.id).toSet();
  }

  Future<void> markAllRead() => markRead(_unreadIds.toList(growable: false));

  /// 启动检查完成后调用：每 [refreshInterval] 静默拉一次，只更新缓存/角标，
  /// 不弹公告（自动弹窗只发生在启动阶段）。
  void startPeriodicRefresh() {
    if (_disposed || _periodicTimer != null) return;
    _periodicTimer = Timer.periodic(refreshInterval, (_) {
      unawaited(refresh());
    });
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _periodicTimer?.cancel();
    _periodicTimer = null;
    super.dispose();
  }
}
