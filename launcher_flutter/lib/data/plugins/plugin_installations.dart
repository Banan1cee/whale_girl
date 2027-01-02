part of 'plugin_market_service.dart';

enum PluginChangeKind { installed, enabled, disabled, settings, removed }

/// 只在完整写入后发布。页面按 ID 更新，不重新请求市场或保留第二份资源缓存。
class PluginInstallationChange {
  const PluginInstallationChange._(this.revision, this.kind, this.id, this.item,
      {this.hasResidualData = false});

  final int revision;
  final PluginChangeKind kind;
  final String id;
  final InstalledPlugin? item;
  final bool hasResidualData;

  List<InstalledPlugin> applyTo(Iterable<InstalledPlugin> previous) {
    final next = [
      for (final installed in previous)
        if (installed.id != id) installed,
      if (item case final current?) current,
    ];
    next.sort((a, b) => a.manifest.name.compareTo(b.manifest.name));
    return List.unmodifiable(next);
  }
}

class _Installations {
  final _changes =
      StreamController<PluginInstallationChange>.broadcast(sync: true);
  final _revisions = <String, int>{};
  int revision = 0;
  Future<void> _pending = Future.value();
  Future<List<InstalledPlugin>>? _reading;
  _InstallationWatcher? watcher;

  // 同一启动器的桌面与手机端可能同时写入。恢复事务也要排队，避免把写入中的备份当成崩溃残留。
  Future<T> exclusive<T>(Future<T> Function() operation) {
    final result = _pending.then((_) => operation());
    _pending = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  // 只合并重叠查询；授权、激活与后续手动刷新始终重新校验磁盘。
  Future<List<InstalledPlugin>> snapshot(
      Future<List<InstalledPlugin>> Function() load) async {
    while (true) {
      final before = revision;
      final reading = _reading ??= load();
      try {
        final result = await reading;
        if (before == revision) return result;
      } finally {
        if (identical(reading, _reading)) _reading = null;
      }
    }
  }

  void publish(PluginChangeKind kind, InstalledPlugin installed,
          {bool hasResidualData = false}) =>
      _publish(kind, installed.id,
          kind == PluginChangeKind.removed ? null : installed, hasResidualData);

  void _publish(PluginChangeKind kind, String id, InstalledPlugin? item,
      bool hasResidualData) {
    if (_changes.isClosed) return;
    watcher?.remember(id, item);
    _reading = null;
    _revisions[id] = ++revision;
    _changes.add(PluginInstallationChange._(revision, kind, id, item,
        hasResidualData: hasResidualData));
  }
}

/// 仅监听包指针和各插件授权文件。data/ 写入、临时文件、上一版本与市场缓存不会触发扫描。
class _InstallationWatcher {
  _InstallationWatcher(this.roots, this.owner);
  final List<String> roots;
  final _Installations owner;
  final _subscriptions = <String, StreamSubscription<FileSystemEvent>>{};
  final _delays = <String, Timer>{};
  final _known = <String, (String, bool)?>{};
  static final _package = RegExp(r'^([a-z][a-z0-9-]{0,47})\.zip$');
  bool _closed = false;
  bool get active => !_closed && roots.any(_subscriptions.containsKey);

  Future<void> start() async {
    for (final root in roots) {
      if (_closed || _diskType(root) != FileSystemEntityType.directory) {
        continue;
      }
      _watch(root, (name) {
        final id = _package.firstMatch(name)?.group(1);
        if (id != null) _schedule(id);
      });
      await for (final file in Directory(root).list(followLinks: false)) {
        if (_closed) return;
        if (file is! File) continue;
        final id = _package.firstMatch(p.basename(file.path))?.group(1);
        if (id == null || _known.containsKey(id)) continue;
        _known[id] = null;
        _watchGrant(root, id);
      }
    }
  }

  void _watchGrant(String root, String id) {
    final path = p.join(root, id);
    if (_diskType(path) != FileSystemEntityType.directory ||
        _diskType(p.join(path, 'plugin.json')) != FileSystemEntityType.file) {
      return;
    }
    _watch(path, (name) {
      if (name == 'grant.json') _schedule(id);
    });
  }

  void _watch(String path, void Function(String) changed) {
    if (_closed || _subscriptions.containsKey(path)) return;
    try {
      late final StreamSubscription<FileSystemEvent> subscription;
      void drop() {
        if (identical(_subscriptions[path], subscription)) {
          _subscriptions.remove(path);
        }
      }

      subscription = Directory(path).watch(recursive: false).listen((event) {
        if (_closed) return;
        for (final name in [
          event.path,
          if (event is FileSystemMoveEvent) event.destination
        ]) {
          if (name != null && p.equals(p.dirname(name), path)) {
            changed(p.basename(name));
          }
        }
      }, onDone: drop, onError: (Object _) => drop(), cancelOnError: true);
      _subscriptions[path] = subscription;
    } on FileSystemException {
      return;
    } on UnsupportedError {
      return;
    }
  }

  void remember(String id, InstalledPlugin? item) {
    if (_closed) return;
    _delays.remove(id)?.cancel();
    if (item == null) {
      _known.remove(id);
    } else {
      _known[id] = (item.bundle.packageSha256, item.enabled);
    }
    for (final root in roots) {
      final dir = p.join(root, id);
      if (item != null &&
          !item.manifest.isTheme &&
          p.equals(item.installDirectory, dir)) {
        _watchGrant(root, id);
      } else {
        final sub = _subscriptions.remove(dir);
        if (sub != null) unawaited(sub.cancel());
      }
    }
  }

  // 独立方法避免闭包把订阅、定时器和写入队列一起发送到工作 isolate。
  static Future<List<InstalledPlugin>> _load(List<String> roots, String id) =>
      Isolate.run(() => PluginMarketService._readInstalled(roots, id: id));

  void _schedule(String id, {bool retry = false}) {
    if (_closed) return;
    _delays.remove(id)?.cancel();
    _delays[id] = Timer(Duration(milliseconds: retry ? 550 : 200), () async {
      _delays.remove(id);
      final revision = owner._revisions[id];
      bool stale() =>
          _closed ||
          _delays.containsKey(id) ||
          revision != owner._revisions[id];
      await owner._pending;
      if (stale()) return;
      // 忽略未经安装的孤立 ZIP。读取方不替其它进程恢复或覆盖尚未提交的事务。
      final list = await _load(roots, id);
      if (stale()) return;
      final item = list.firstOrNull;
      if (item == null) {
        // 首次安装也先写 ZIP，目录内文件可能在第一次读取后才写完。
        if (!retry &&
            roots.any((root) => File(p.join(root, '$id.zip')).existsSync())) {
          _schedule(id, retry: true);
          return;
        }
        if (!_known.containsKey(id)) return;
        final residual = roots.any((root) =>
            _diskType(p.join(root, id, 'data')) ==
            FileSystemEntityType.directory);
        owner._publish(PluginChangeKind.removed, id, null, residual);
        return;
      }
      final old = _known[id];
      if (old == (item.bundle.packageSha256, item.enabled)) return;
      final kind = old?.$1 != item.bundle.packageSha256
          ? PluginChangeKind.installed
          : item.enabled
              ? PluginChangeKind.enabled
              : PluginChangeKind.disabled;
      owner.publish(kind, item);
    });
  }

  void close() {
    _closed = true;
    for (final timer in _delays.values) {
      timer.cancel();
    }
    _delays.clear();
    for (final sub in _subscriptions.values.toList()) {
      unawaited(sub.cancel());
    }
    _subscriptions.clear();
    _known.clear();
  }
}
