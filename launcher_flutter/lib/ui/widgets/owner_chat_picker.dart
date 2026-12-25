import 'package:material_ui/material_ui.dart';

import '../../data/api/launcher_api.dart';
import 'launcher_widgets.dart';

class OwnerChatPicker extends StatefulWidget {
  const OwnerChatPicker({
    super.key,
    required this.api,
    required this.account,
    required this.boundIds,
    required this.multiple,
  });

  final LauncherApi api;
  final String account;
  final Set<String> boundIds;
  final bool multiple;

  @override
  State<OwnerChatPicker> createState() => _OwnerChatPickerState();
}

class _Chat {
  _Chat(this.entry, this.remark, this.prefixes);

  final Map<String, String> entry;
  final String remark;
  final List<String> prefixes;

  String get id => entry['wxid']!.toLowerCase();
  String get name => entry['name']!;
  String get details => [
        if (remark.isNotEmpty && remark != name) '备注 $remark',
        if (entry['wechatId']!.isNotEmpty) '微信号 ${entry['wechatId']}',
        entry['wxid']!,
      ].join(' · ');
}

// 仅登录账号的目录名可能带四位后缀，截短联系人 ID 会把不同的人认成同一个主人。
final _folderSuffix = RegExp(r'_[0-9a-f]{4}$');
bool _sameAccount(String folder, String id) =>
    folder == id || folder.replaceFirst(_folderSuffix, '') == id;

class _OwnerChatPickerState extends State<OwnerChatPicker> {
  final _selected = <String, _Chat>{};
  List<_Chat> _chats = [];
  String _query = '';
  String _source = '';
  String? _message;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  List<_Chat> _privateChats(
      List<dynamic> items, String account, String source) {
    final seen = {...widget.boundIds};
    final chats = <_Chat>[];
    for (final item in items.whereType<Map<String, dynamic>>()) {
      String field(String key) =>
          item[key] is String ? (item[key] as String).trim() : '';
      final wxid = field('wxid');
      final id = wxid.toLowerCase();
      if (id.isEmpty ||
          item['isGroup'] == true ||
          id.endsWith('@chatroom') ||
          id.startsWith('gh_') ||
          const {
            'unknown',
            'filehelper',
            'fmessage',
            'newsapp',
            'weixin',
            'medianote',
            'floatbottle',
            'brandsessionholder'
          }.contains(id) ||
          _sameAccount(account, id) ||
          _sameAccount(source, id) ||
          !seen.add(id)) {
        continue;
      }
      final remark = field('remark');
      final name = field('name');
      final alias = field('wechatId');
      final label = field('label');
      final display =
          [name, remark, label, wxid].firstWhere((s) => s.isNotEmpty);
      chats.add(_Chat(
        {'name': display, 'wxid': wxid, 'wechatId': alias},
        remark,
        {name, remark, label, alias, wxid}.map((s) => s.toLowerCase()).toList(),
      ));
    }
    return chats;
  }

  Future<bool> _matchesSource(String account, String source) async {
    if (account.isEmpty || _sameAccount(account, source)) return true;
    // 旧配置也可能保存昵称或唯一前缀。只接受内核解析出的唯一账号，
    // 不用昵称或前缀直接匹配通讯录来源。确认时重新解析，防止中途切号。
    final snapshot =
        await widget.api.get('/api/wechat/accounts', timeoutSeconds: 5);
    final current = snapshot.string('current').trim();
    final accounts = snapshot.data['accounts'];
    if (!snapshot.ok ||
        snapshot.string('wanted').trim() != widget.account.trim() ||
        current.isEmpty ||
        accounts is! List) {
      return false;
    }
    final matches = accounts
        .whereType<Map<String, dynamic>>()
        .where((a) => a['account'] == current);
    if (matches.length != 1) return false;
    final wxid = matches.single['wxid'];
    return current.toLowerCase() == source ||
        (wxid is String && wxid.trim().toLowerCase() == source);
  }

  Future<void> _load({bool confirm = false}) async {
    if (confirm && (_loading || _selected.isEmpty)) return;
    if (!_loading) setState(() => _loading = true);
    try {
      // 弹窗打开期间可能切号。仅在确认时复核配置和缓存，输入搜索词仍完全在本地完成。
      final account = widget.account.trim().toLowerCase();
      if (confirm) {
        final config = (await widget.api.config(timeoutSeconds: 5))['config'];
        if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
        final wechat = config is Map ? config['wechat'] : null;
        final current = wechat is Map ? '${wechat['account'] ?? ''}' : '';
        if (config is! Map || current.trim().toLowerCase() != account) {
          _message = '微信账号配置已变化，请关闭弹窗并刷新人设页。';
          return;
        }
      }
      final result = await widget.api.get(
        '/api/wechat/contacts?type=user&includeWechatId=1',
        timeoutSeconds: 5,
      );
      if (!mounted) return;
      final source = result.string('account').trim().toLowerCase();
      final items = result.data['items'];
      if (!result.ok || items is! List) {
        _message = '暂时读不到私聊，请启动桥接后重新读取。';
      } else if (items.isNotEmpty && source.isEmpty) {
        _message = '无法核对通讯录来源账号，请启动桥接并等待同步后再试。';
      } else if ((confirm && source != _source) ||
          (source.isNotEmpty && !await _matchesSource(account, source))) {
        _message = '通讯录与当前微信账号不一致，请核对桥接账号并等待同步后再试。';
      } else {
        if (!mounted) return;
        _source = source;
        _chats = _privateChats(items, account, source);
        if (confirm) {
          if (ModalRoute.of(context)?.isCurrent != true) return;
          final available = {for (final chat in _chats) chat.id: chat};
          if (!_selected.keys.every(available.containsKey)) {
            _message = '已选联系人发生变化，请重新读取后再选择。';
            return;
          }
          Navigator.pop(context, [
            for (final id in _selected.keys) available[id]!.entry,
          ]);
          return;
        }
        _message =
            _chats.isEmpty ? '没有可添加的私聊。请启动桥接并等待通讯录同步，已绑定的主人不会重复列出。' : null;
      }
    } catch (_) {
      _message = '暂时读不到私聊，请启动桥接后重新读取。';
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          if (_message != null) _selected.clear();
        });
      }
    }
  }

  void _toggle(_Chat chat, bool? checked) {
    setState(() {
      if (checked == true) {
        if (!widget.multiple) _selected.clear();
        _selected[chat.id] = chat;
      } else {
        _selected.remove(chat.id);
      }
    });
  }

  Widget _results() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_message != null) {
      return Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
        Small(_message!),
        const SizedBox(height: 12),
        LauncherButton('重新读取', onPressed: _load),
      ]));
    }
    final matches = _query.isEmpty
        ? _chats
        : _chats
            .where((chat) => chat.prefixes.any((s) => s.startsWith(_query)))
            .toList();
    if (matches.isEmpty) {
      return const Center(child: Small('没有匹配的私聊，试试昵称或备注的开头。'));
    }
    return ListView.builder(
      key: ValueKey(_query),
      itemCount: matches.length,
      itemBuilder: (context, index) {
        final chat = matches[index];
        return CheckboxListTile(
          key: ValueKey(chat.id),
          value: _selected.containsKey(chat.id),
          onChanged: (checked) => _toggle(chat, checked),
          title: ValueText(chat.name),
          subtitle: Small(chat.details),
          controlAffinity: ListTileControlAffinity.leading,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return LauncherDialog(
      title: const H2('绑定主人私聊'),
      scrollable: false,
      width: 560,
      actions: [
        LauncherButton('取消', onPressed: () => Navigator.pop(context)),
        LauncherButton(
          '确认绑定',
          kind: LauncherButtonKind.primary,
          onPressed:
              _loading || _selected.isEmpty ? null : () => _load(confirm: true),
        ),
      ],
      child: SizedBox(
          height: 420,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LauncherInputHeight(
                  child: TextField(
                autofocus: true,
                decoration:
                    const InputDecoration(hintText: '输入昵称、备注、微信号或 WXID 的开头'),
                onChanged: (text) =>
                    setState(() => _query = text.trim().toLowerCase()),
              )),
              const SizedBox(height: 10),
              Small(
                  _selected.isEmpty
                      ? (widget.multiple
                          ? '可以多选，请核对账号后再授予主人权限。'
                          : '选择一位新主人，确认后替换原账号。')
                      : '已选 ${_selected.length} 位 · ${_selected.values.map((chat) => chat.name).join('、')}',
                  maxLines: 2),
              const SizedBox(height: 6),
              Expanded(child: _results()),
            ],
          )),
    );
  }
}
