import '../data/api/launcher_api.dart';

class LauncherStickersOperations {
  LauncherStickersOperations(this.api);
  final LauncherApi api;
  Future<void> saveConfig(Map<String, dynamic> patch) async {
    await api.patchConfig(patch);
  }

  Future<void> rescan() async {
    final result = await api.post('/api/stickers/rescan', <String, dynamic>{});
    if (!result.ok) throw LauncherApiException(result.error ?? '重新扫描失败');
  }

  Future<Map<String, dynamic>> testSend(String chat, String? emotion) async {
    final result = await api.post('/api/stickers/test', {
      'chat': chat,
      if (emotion != null) 'emotion': emotion,
    });
    if (!result.ok) throw LauncherApiException(result.error ?? '测试失败');
    return result.data;
  }

  Future<({bool accountReady, List<StickerDelivery> items})> recent() async {
    final result = await api.get('/api/stickers/recent');
    final items = result.data['items'];
    if (!result.ok || items is! List || result.data['accountReady'] is! bool) {
      throw const LauncherApiException('读取发图记录失败');
    }
    final ready = result.boolean('accountReady');
    return (
      accountReady: ready,
      items: [
        if (ready)
          for (final row in items.whereType<Map<String, dynamic>>())
            StickerDelivery(row),
      ],
    );
  }

  Future<LauncherApiResult> contactStatus() async {
    final result = await api.get('/api/wechat/contacts?refreshStatus=1');
    if (!result.ok || result.data['complete'] is! bool) {
      throw const LauncherApiException('无法确认联系人同步状态');
    }
    return result;
  }

  Future<int> refreshContacts() async {
    final result = await api.post('/api/wechat/contacts/refresh', const {});
    final marker = result.number('requestedAt').toInt();
    if (!result.ok || marker <= 0) {
      throw LauncherApiException(result.error ?? '刷新联系人失败');
    }
    return marker;
  }

  Future<void> retryOriginal(StickerDelivery row) async {
    final result = await api.post('/api/stickers/retry', {
      'id': row.id,
      'attemptId': row.attemptId,
    });
    if (!result.ok) throw LauncherApiException(result.error ?? '补发被拒绝，请刷新列表');
    final item = result.data['item'];
    if (item is! Map || item['status'] != 'queued' || item['id'] is! String) {
      throw const LauncherApiException('未获得补发回执，请先核对微信会话和草稿');
    }
  }

  Future<void> category(
      {required String action, required String label, String? newLabel}) async {
    final result = await api.post(
        '/api/stickers/category',
        {
          'action': action,
          'label': label,
          if (newLabel != null) 'newLabel': newLabel,
        },
        timeoutSeconds: 30);
    if (!result.ok) throw LauncherApiException(result.error ?? '分类操作失败');
  }

  Future<void> importPresets() async {
    final result = await api.post('/api/stickers/import-presets', const {},
        timeoutSeconds: 30);
    if (!result.ok) throw LauncherApiException(result.error ?? '导入预设失败');
  }

  Future<void> saveMeaning(
      {required String emotion,
      required String name,
      required String hash,
      required Map<String, dynamic> metadata}) async {
    final result = await api.post('/api/stickers/meaning',
        {'emotion': emotion, 'name': name, 'hash': hash, 'metadata': metadata},
        timeoutSeconds: 30);
    if (!result.ok) throw LauncherApiException(result.error ?? '保存表情含义失败');
  }

  Future<void> deleteImage(
      {required String emotion, required String name, String? hash}) async {
    final result = await api.post(
        '/api/stickers/delete',
        {
          'emotion': emotion,
          'name': name,
          if (hash != null && hash.isNotEmpty) 'hash': hash,
        },
        timeoutSeconds: 30);
    if (!result.ok) throw LauncherApiException(result.error ?? '删除图片失败');
  }

  Future<List<String>> uploadBatch(
      {required String emotion,
      required List<Map<String, String>> files}) async {
    final result = await api.post(
        '/api/stickers/upload', {'emotion': emotion, 'files': files},
        timeoutSeconds: 60);
    if (!result.ok) throw LauncherApiException(result.error ?? '添加图片失败');
    return (result.data['uploaded'] as List? ?? const [])
        .whereType<Map<Object?, Object?>>()
        .map((row) => '${row['name']}')
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> saveMeaningBatch(
      List<Map<String, dynamic>> rows) async {
    var saved = 0;
    final failures = <String>[];
    for (final row in rows) {
      try {
        await saveMeaning(
            emotion: row['emotion'] as String,
            name: row['name'] as String,
            hash: row['hash'] as String,
            metadata: Map<String, dynamic>.from(row['metadata'] as Map));
        saved++;
      } catch (error) {
        failures.add('${row['failureLabel'] ?? row['hash']}: $error');
      }
    }
    return {'saved': saved, 'failures': failures};
  }
}

class StickerDelivery {
  StickerDelivery(Map<String, dynamic> row)
      : _data = LauncherApiResult(ok: true, data: row);

  final LauncherApiResult _data;
  String get id => _data.string('id');
  String get attemptId => _data.string('attemptId');
  String get label => _data.string('label', '收件人待核验');
  String get trace => _data.string('trace');
  String get source => _data.string('source');
  String get status => _data.string('status');
  String get phase => _data.string('phase');
  String get reason => _data.string('reason');
  String get blocked => _data.string('blocked');
  int get updatedAt => _data.number('updatedAt').toInt();
  int get expiresAt => _data.number('expiresAt').toInt();
  bool get expired =>
      expiresAt > 0 && expiresAt <= DateTime.now().millisecondsSinceEpoch;
  bool get pending => const {'queued', 'reserved', 'sending'}.contains(status);
  bool get canRetry =>
      status == 'failed' &&
      _data.boolean('canRetry') &&
      blocked.isEmpty &&
      id.isNotEmpty &&
      attemptId.isNotEmpty &&
      expiresAt > 0 &&
      !expired;
}
