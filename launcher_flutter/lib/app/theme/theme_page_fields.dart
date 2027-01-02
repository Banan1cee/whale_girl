/// 当前分区可独立修改的标量选项。账号、文件、联系人和自由文本仍走专用接口。
class ThemePageField {
  const ThemePageField(this.path, this.label, this.fallback,
      {this.min,
      this.max,
      this.step = 1,
      this.unit = '',
      this.choices = const {},
      this.clock = false});
  final String path, label, unit;
  final Object fallback;
  final num? min, max;
  final num step;
  final Map<Object, String> choices;
  final bool clock;

  bool accepts(Object? value) {
    if (clock) {
      return value is String &&
          value.length == 5 &&
          RegExp(r'^(?:[01]\d|2[0-3]):[0-5]\d$').hasMatch(value);
    }
    if (choices.isNotEmpty) return choices.containsKey(value);
    if (fallback is bool) return value is bool;
    return value is num &&
        value.isFinite &&
        value >= min! &&
        value <= max! &&
        (step != 1 || value % 1 == 0);
  }

  String describe(Object? value) {
    final display =
        choices[value] ?? (value is bool ? (value ? '开启' : '关闭') : value);
    return '$label → $display$unit';
  }

  Map<String, Object> field(Map<Object?, Object?> config) {
    Object? value = config;
    for (final key in path.split('.')) {
      value = value is Map ? value[key] : null;
    }
    return {
      'path': path,
      'label': label,
      'value': accepts(value) ? value! : fallback,
      'kind': clock
          ? 'time'
          : choices.isNotEmpty
              ? 'select'
              : fallback is bool
                  ? 'bool'
                  : 'num',
      if (min != null) ...{
        'min': min!,
        'max': max!,
        'step': step,
        'unit': unit
      },
      if (choices.isNotEmpty)
        'options': [
          for (final option in choices.entries)
            {'value': option.key, 'label': option.value}
        ],
    };
  }

  static const groups = <String, List<ThemePageField>>{
    'stickers.rules': [
      ThemePageField('features.stickers', '启用表情包', false),
      ThemePageField('sticker.mode', '选图方式', 'smart',
          choices: {'category': '分类选图', 'smart': '智能选图', 'strict': '严格智能'}),
      ThemePageField('sticker.fallback', '智能选图失败时按分类选择', false),
      ThemePageField('sticker.ensureSend', '确保发送表情包', false),
      ThemePageField('sticker.demandChance', '主动配图概率', 0.7,
          min: 0, max: 1, unit: '', step: 0.01),
      ThemePageField('sticker.collectReceived', '收集收到的表情包', false),
    ],
    'reminders.diary': [
      ThemePageField('diary.enabled', '写日记', false),
      ThemePageField('diary.sendToOwner', '发送给主人', false),
      ThemePageField('diary.time', '写日记时间', '23:00', clock: true),
    ],
    'reminders.care': [
      ThemePageField('care.enabled', '主动关心', false),
      ThemePageField('care.onlyMaster', '只关心主人', true),
      ThemePageField('care.allowGroups', '允许群聊', false),
      ThemePageField('care.allowOthers', '允许其他联系人', false),
      ThemePageField('care.everyMinutes', '关心间隔', 60,
          min: 1, max: 1440, unit: '分钟', step: 1),
      ThemePageField('care.jitterMinutes', '随机浮动', 10,
          min: 0, max: 180, unit: '分钟', step: 1),
      ThemePageField('care.maxPerDay', '每天上限', 0,
          min: 0, max: 50, unit: '次', step: 1),
      ThemePageField('care.quietAfterMinutes', '刚聊过时跳过', 30,
          min: 0, max: 1440, unit: '分钟', step: 1),
    ],
    'reminders.group': [
      ThemePageField('groupIdle.enabled', '群聊冷场时主动接话', false),
      ThemePageField('groupIdle.silenceMinutes', '安静多久后接话', 60,
          min: 5, max: 1440, unit: '分钟', step: 1),
      ThemePageField('groupIdle.cooldownMinutes', '同群最短间隔', 120,
          min: 5, max: 1440, unit: '分钟', step: 1),
      ThemePageField('groupIdle.maxPerDay', '每群每日上限', 2,
          min: 1, max: 20, unit: '次', step: 1),
    ],
    'moments.proactive': [
      ThemePageField('moments.autoComment', '开启主动评论', false),
      ThemePageField('moments.autoCommentUseImage', '参考配图', true),
      ThemePageField('moments.autoCommentMaxPerDay', '每天最多', 3,
          min: 0, max: 20, unit: '条', step: 1),
      ThemePageField('moments.autoCommentMinGapMinutes', '最小间隔', 120,
          min: 5, max: 1440, unit: '分钟', step: 1),
      ThemePageField('moments.autoCommentMaxChars', '每条最多', 20,
          min: 4, max: 80, unit: '字', step: 1),
    ],
    'moments.cache': [
      ThemePageField('moments.autoLike', '自动点赞', true),
      ThemePageField('moments.autoReadEveryHours', '自动读取', 0,
          choices: {0: '关闭', 4: '每 4 小时', 6: '每 6 小时', 12: '每 12 小时'}),
      ThemePageField('moments.autoLikeMaxPerDay', '每天最多点赞', 3,
          min: 0, max: 20, unit: '次', step: 1),
    ],
    'bridge.compatibility': [
      ThemePageField('wechat.imageFetchMode', '图片获取方式', 'clear',
          choices: {'clear': '本地清晰取图', 'window': '窗口截图'}),
      ThemePageField('features.pat', '回应拍一拍', false),
      ThemePageField('pat.replyChance', '回话概率', 1,
          min: 0, max: 1, unit: '', step: 0.01),
      ThemePageField('pat.backChance', '回拍概率', 1,
          min: 0, max: 1, unit: '', step: 0.01),
      ThemePageField('pat.cooldownSec', '拍一拍间隔', 8,
          min: 0, max: 3600, unit: '秒', step: 1),
      ThemePageField('pat.maxPerHour', '每小时次数上限', 0,
          min: 0, max: 200, unit: '次', step: 1),
    ],
    'bridge.delivery': [
      ThemePageField('wechat.bgSend.charMode', '字符输入方式', 'auto',
          choices: {'auto': '自动', 'gbk': 'GBK', 'utf16': 'UTF-16'}),
      ThemePageField('wechat.bgSend.charGapMs', '打字间隔', 40,
          min: 20, max: 80, unit: '毫秒', step: 1),
      ThemePageField('wechat.bgSend.unhideWindow', '发送时显示窗口', true),
      ThemePageField('wechat.bgSend.stripUnencodable', '过滤不可编码的字符', true),
    ],
  };
  static String writePermission(String id) => switch (id.split('.').first) {
        'moments' => 'moments.write',
        'stickers' => 'stickers.write',
        'reminders' => 'reminders.settings.write',
        'bridge' => 'bridge.control',
        _ => throw const FormatException('Unknown group')
      };

  static List<ThemePageField>? forHost(Object? id, {required bool linux}) {
    final fields = groups[id];
    if (fields == null || !linux) return fields;
    if (id == 'bridge.delivery') {
      return const [
        ThemePageField('wechat.bgSend.unhideWindow', '允许恢复最小化窗口', true),
        ThemePageField('wechat.bgSend.verify', '发送后等待回读确认', true),
        ThemePageField('wechat.bgSend.stripUnencodable', '过滤不可编码的字符', true),
      ];
    }
    if (id == 'bridge.compatibility') {
      return fields
          .where((field) => field.path != 'wechat.imageFetchMode')
          .toList();
    }
    return fields;
  }

  static Map<String, Object>? validate(String id, Object? raw,
      {bool linux = false}) {
    final fields = forHost(id, linux: linux);
    if (fields == null ||
        raw is! Map ||
        raw.isEmpty ||
        raw.length > fields.length) {
      return null;
    }
    final patch = <String, Object>{};
    for (final field in fields) {
      if (!raw.containsKey(field.path)) continue;
      final value = raw[field.path];
      if (!field.accepts(value)) return null;
      patch[field.path] = value as Object;
    }
    if (patch.length != raw.length) return null;
    // 与图库现有规则一致，离开智能选图也要关掉回退。
    if (patch.containsKey('sticker.mode') && patch['sticker.mode'] != 'smart') {
      patch['sticker.fallback'] = false;
    }
    return patch;
  }
}
