part of 'stickers_page.dart';

class _StickerDeliveriesDialog extends StatefulWidget {
  const _StickerDeliveriesDialog({required this.controller});
  final LauncherAppController controller;

  @override
  State<_StickerDeliveriesDialog> createState() =>
      _StickerDeliveriesDialogState();
}

class _StickerDeliveriesDialogState extends State<_StickerDeliveriesDialog> {
  late final _ops = LauncherStickersOperations(widget.controller.api);
  late String _account;
  late bool _online;
  Timer? _poll;
  Timer? _timeout;
  int _generation = 0;
  int _request = 0;
  bool _timedOut = false;
  bool _busy = false;
  bool? _ready;
  bool _stale = false;
  String? _notice;
  String? _submitted;
  LauncherApiResult? _contacts;
  List<StickerDelivery> _rows = const [];

  bool get _connected {
    final snapshot = widget.controller.snapshot;
    return snapshot.nodeReady && snapshot.nodeUp;
  }

  @override
  void initState() {
    super.initState();
    _account = widget.controller.snapshot.verifiedWechatAccount;
    _online = _connected;
    widget.controller.addListener(_controllerChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_controllerChanged);
    _poll?.cancel();
    _timeout?.cancel();
    super.dispose();
  }

  void _controllerChanged() {
    final account = widget.controller.snapshot.verifiedWechatAccount;
    if (_account == account && _online == _connected) return;
    _generation++;
    _poll?.cancel();
    setState(() {
      _online = _connected;
      _busy = false;
      _stale = !_online;
      if (_account != account) {
        _account = account;
        _clearAccount();
      }
    });
    if (_online) unawaited(_load());
  }

  void _clearAccount() {
    _rows = const [];
    _contacts = null;
    _notice = null;
    _submitted = null;
    _ready = null;
    _request = 0;
    _timedOut = false;
    _timeout?.cancel();
  }

  bool _valid(int generation) => mounted && generation == _generation;

  void _waitForSync(int marker) {
    _request = marker;
    _timedOut = false;
    _timeout?.cancel();
    _timeout = Timer(const Duration(seconds: 60), () {
      if (mounted) setState(() => _timedOut = true);
    });
  }

  void _schedule() {
    _poll?.cancel();
    if (!_online) return;
    final waiting =
        (_request > 0 && !_timedOut) || _rows.any((row) => row.pending);
    _poll = Timer(Duration(seconds: waiting ? 2 : 15), _load);
  }

  Future<void> _load({bool manual = false}) async {
    if (_busy || !_online) return;
    final generation = _generation;
    _poll?.cancel();
    setState(() {
      _busy = true;
      if (manual) _notice = null;
    });
    try {
      final recent = await _ops.recent();
      if (!_valid(generation)) return;
      if (!recent.accountReady) {
        _clearAccount();
        _ready = false;
        _stale = false;
        return;
      }
      final sync = await _ops.contactStatus();
      if (!_valid(generation)) return;
      _ready = true;
      _contacts = sync;
      _stale = false;
      _rows = recent.items.where((row) => !row.expired).toList();
      final pending = sync.number('refreshRequestedAt').toInt();
      final completed = sync.number('refreshCompletedRequest').toInt();
      if (pending > _request) _waitForSync(pending);
      // 202 只表示受理；旧回包、部分同步不能解锁同名收件人。
      if (_request > 0 &&
          pending == 0 &&
          sync.boolean('complete') &&
          completed >= _request) {
        _request = 0;
        _timedOut = false;
        _timeout?.cancel();
      }
      if (!_rows.any((row) => row.attemptId == _submitted)) _submitted = null;
    } catch (_) {
      if (_valid(generation)) _stale = true;
    } finally {
      if (_valid(generation)) {
        setState(() => _busy = false);
        _schedule();
      }
    }
  }

  Future<void> _act({StickerDelivery? retry}) async {
    if (_busy || !_online || _stale || _ready != true) return;
    if (retry != null &&
        (!retry.canRetry || _request > 0 || _submitted == retry.attemptId)) {
      return;
    }
    final generation = _generation;
    _poll?.cancel();
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      if (retry == null) {
        final marker = await _ops.refreshContacts();
        if (_valid(generation)) _waitForSync(marker);
      } else {
        _submitted = retry.attemptId;
        await _ops.retryOriginal(retry);
      }
    } catch (error) {
      if (!_valid(generation)) return;
      // 超时可能发生在服务器已经排队之后。先查最新记录，不自动重复请求。
      _notice = error is LauncherApiException && error.code == null
          ? error.message
          : retry == null
              ? '未能确认刷新请求，请刷新列表'
              : '未获得补发回执，请先核对微信会话和草稿';
      if (error is LauncherApiException && error.code == null) {
        _submitted = null;
      }
    } finally {
      if (_valid(generation)) {
        _busy = false;
        await _load();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    final active = _online && !_busy && !_stale && _ready == true;
    final visible = _rows.where((row) => !row.expired).toList();
    return LauncherDialog(
      title: const H2('最近发图'),
      width: 720,
      scrollable: false,
      actions: [
        LauncherButton('刷新列表',
            icon: Icons.refresh,
            onPressed: _busy || !_online ? null : () => _load(manual: true)),
        LauncherButton('刷新联系人',
            icon: Icons.sync,
            onPressed:
                active && (_request == 0 || _timedOut) ? () => _act() : null),
        LauncherButton('关闭', onPressed: () => Navigator.pop(context)),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 480),
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: visible.length + 1,
          itemBuilder: (_, i) {
            if (i == 0) return _header(colors, visible.isEmpty);
            final row = visible[i - 1];
            return _DeliveryCard(
              key: ValueKey(row.id),
              row: row,
              onRetry: active &&
                      _request == 0 &&
                      row.canRetry &&
                      _submitted != row.attemptId
                  ? () => _act(retry: row)
                  : null,
              showRetry: row.canRetry &&
                  _request == 0 &&
                  !_stale &&
                  _online &&
                  _submitted != row.attemptId,
            );
          },
        ),
      ),
    );
  }

  Widget _header(LauncherColors colors, bool empty) {
    final sync = _contacts;
    final counts = sync?.data['counts'];
    final updated = sync?.number('updatedAt').toInt() ?? 0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Small('仅显示图片投递结果。明确失败后的 24 小时内可补发原图，不会重新画图或发送文字。', color: colors.text2),
        if (sync != null && counts is Map) ...[
          const SizedBox(height: 8),
          Small([
            if (updated > 0) '联系人 ${_deliveryTime(updated)}' else '联系人尚未同步',
            if (updated > 0 && sync.boolean('complete')) '完整同步',
            '个人 ${counts['users'] ?? 0}',
            '群聊 ${counts['groups'] ?? 0}',
            if (counts['services'] != null && counts['services'] != 0)
              '服务号 ${counts['services']}',
            '关系未知 ${counts['unknown'] ?? 0}',
            if (counts['excluded'] != null && counts['excluded'] != 0)
              '已排除 ${counts['excluded']}',
          ].join(' · ')),
        ],
        if (!_online || _stale)
          Small(empty ? '暂时无法读取发图记录，请检查内核连接后刷新列表' : '无法更新，当前显示上次读取的记录，请检查内核连接',
              color: colors.warn)
        else if (_ready == false)
          Small('请先启动桥接并核验微信账号', color: colors.warn)
        else if (_ready == null)
          const Small('正在读取发图记录…')
        else ...[
          if (_timedOut)
            Small('尚未收到完整同步结果，请检查桥接后再刷新联系人', color: colors.warn)
          else if (sync != null && !sync.boolean('complete'))
            Small('联系人同步不完整，请检查微信和桥接后重新刷新', color: colors.warn)
          else if (_request > 0)
            Small('正在刷新联系人，等待桥接同步…', color: colors.accent),
          if (empty)
            const Padding(
                padding: EdgeInsets.only(top: 24), child: Small('暂无发图记录')),
        ],
        if (_notice != null) Small(_notice!, color: colors.warn),
      ]),
    );
  }
}

String _deliveryTime(int value) {
  final time = DateTime.fromMillisecondsSinceEpoch(value);
  String pad(int part) => part.toString().padLeft(2, '0');
  return '${pad(time.month)}-${pad(time.day)} ${pad(time.hour)}:${pad(time.minute)}';
}

class _DeliveryCard extends StatelessWidget {
  const _DeliveryCard(
      {super.key,
      required this.row,
      required this.onRetry,
      required this.showRetry});
  final StickerDelivery row;
  final VoidCallback? onRetry;
  final bool showRetry;

  static const _sources = {
    'plugin_file': '插件本地图片',
    'plugin_url': '插件网址图片',
    'plugin': '插件配图',
    'chat': '聊天配图',
    'manual': '手动发图',
  };

  static const _phases = {
    'resolve': '目标解析',
    'open': '打开会话',
    'title': '标题核验',
    'prepare': '发送前检查',
    'attachment': '添加附件',
    'submit': '提交发送',
    'receipt': '核对回执',
  };

  static const _reasons = {
    'ambiguous_title': '收件人同名',
    'no_searchable_alias': '找不到可搜索的唯一名称',
    'target_unresolved': '无法确定原收件人',
    'open_failed': '未能打开会话',
    'window_unavailable': '未找到微信窗口',
    'title_mismatch': '会话标题与目标不符',
    'account_changed': '发送账号已切换',
    'account_unverified': '未核验发送账号',
    'activity_blocked': '微信正在使用中',
    'precheck_failed': '发送前检查未通过',
    'clipboard_unavailable': '无法准备图片剪贴板',
    'draft_present': '微信输入框已有草稿',
    'image_invalid': '原图已失效',
    'action_uncertain': '无法确认附件操作结果',
    'receipt_missing': '没有收到可靠回执',
  };

  String get _hint {
    if (row.blocked == 'history_unavailable') {
      return '补发记录未能保存，请检查存储空间并核对微信会话和草稿。';
    }
    if (row.status == 'unconfirmed') return '请核对微信会话和草稿，避免重复发送。';
    if (row.pending) return '正在等待桥接处理及微信回执。';
    if (row.status == 'confirmed') return '';
    if (row.status == 'cancelled') return '图片任务已取消。';
    if (row.canRetry) return showRetry ? '当前已唯一匹配，请核对上方收件人后补发。' : '正在核对当前投递状态。';
    return switch (row.blocked) {
      'refresh_required' ||
      'ambiguous_title' =>
        row.reason == 'ambiguous_title' || row.blocked == 'ambiguous_title'
            ? '收件人同名，请在微信设置唯一备注后刷新联系人。'
            : '请在微信核对收件人和唯一备注，再刷新联系人。',
      'contacts_incomplete' => '请等待联系人完整同步后重新核验。',
      'target_missing' => '当前联系人中未找到原收件人，请在微信核对后刷新。',
      'identity_unknown' => '缺少原收件人身份，无法补发。',
      'grant_revoked' => '原插件授权已失效，请检查插件版本与授权。',
      'policy_blocked' => '当前发送范围不允许向此会话发图。',
      'image_unavailable' => '找不到可用的原图，请检查图库或图包。',
      'in_flight' => '此会话还有图片正在发送，请稍后刷新列表。',
      _ => '无法确认投递情况，请核对微信会话和草稿。',
    };
  }

  String get _remaining {
    final minutes = Duration(
            milliseconds: row.expiresAt - DateTime.now().millisecondsSinceEpoch)
        .inMinutes;
    if (minutes < 1) return '剩余不足 1 分钟';
    return minutes < 60
        ? '剩余 $minutes 分钟'
        : '剩余 ${minutes ~/ 60} 小时 ${minutes % 60} 分钟';
  }

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    final (status, color) = switch (row.status) {
      'confirmed' => ('已确认', colors.ok),
      'failed' => ('发送失败', colors.bad),
      'queued' || 'reserved' => ('排队中', colors.accent),
      'sending' => ('发送中', colors.accent),
      'cancelled' => ('已取消', colors.muted),
      _ => ('待核实', colors.warn),
    };
    final phase = _phases[row.phase];
    final reason = _reasons[row.reason];
    final hint = _hint;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: LauncherCard(
        padding: const EdgeInsets.all(14),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
                child: Text(row.label,
                    style: TextStyle(
                        color: colors.text2, fontWeight: FontWeight.w600))),
            const SizedBox(width: 10),
            Small(status, color: color),
          ]),
          const SizedBox(height: 4),
          Small([
            _sources[row.source] ?? '图片',
            if (row.updatedAt > 0) _deliveryTime(row.updatedAt),
            if (row.trace.isNotEmpty) '任务 ${row.trace}',
          ].join(' · ')),
          if (phase != null || reason != null)
            Small(
                [
                  if (row.status == 'failed') '上次失败',
                  if (phase != null) phase,
                  if (reason != null && !hint.startsWith(reason)) reason
                ].join(' · '),
                color: colors.text2),
          if (hint.isNotEmpty) ...[
            const SizedBox(height: 6),
            Small(hint, color: colors.text2),
          ],
          if (showRetry || (row.status == 'failed' && row.expiresAt > 0)) ...[
            const SizedBox(height: 8),
            Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (row.expiresAt > 0) Small('记录$_remaining'),
                  if (showRetry)
                    LauncherButton('补发原图',
                        icon: Icons.send_outlined,
                        kind: LauncherButtonKind.primary,
                        onPressed: onRetry),
                ]),
          ],
        ]),
      ),
    );
  }
}
