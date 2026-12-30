/// Public UI contract. Only descriptors cross into the WebView. Editors,
/// platform handles, credentials and business responses stay in Flutter.
class ThemeFeature {
  const ThemeFeature(this.id, this.label, this.keywords,
      [this.actions = const []]);
  final String id;
  final String label;
  final String keywords;
  final List<String> actions;
  String get page => id.split('.').first;
  String get section => id.substring(page.length + 1);
  Map<String, Object> describe() => {
        'id': id,
        'page': page,
        'label': label,
        'keywords': keywords,
        'actions': actions,
      };

  // 只允许无需在表单里继续编辑的动作直接发起宿主确认。
  // 依赖当前输入、选择、草稿的动作一律在受保护的编辑器里完成。
  bool canRequest(String action) =>
      actions.contains(action) &&
      (action == 'refresh' ||
          switch (page) {
            'themes' => const {'apply', 'restore', 'startup'}.contains(action),
            'status' =>
              const {'refreshHost', 'guide', 'displayOff'}.contains(action),
            'plugins' => const {
                'install',
                'toggle',
                'toggleItem',
                'uninstall',
                'installFromMarket',
                'favorite',
                'discuss',
                'rollback',
                'rebuild',
                'managePersona'
              }.contains(action),
            'stickers' => const {
                'recent',
                'editImage',
                'toggleImage',
                'deleteImage',
                'add',
                'directory',
                'rescan',
                'data',
                'openFolder',
                'importMeanings',
                'exportMeanings',
                'share',
                'previewPack',
                'uninstallPack',
                'togglePack',
                'rebuildPack'
              }.contains(action),
            'bridge' => const {
                'restart',
                'data',
                'logFile',
                'switchAccount',
                'pause',
                'clear',
                'copy',
                'contacts',
                'bind'
              }.contains(action),
            'diagnostics' => const {
                'backup',
                'restore',
                'reset',
                'export',
                'data',
                'clear',
                'copy'
              }.contains(action),
            'settings' => section == 'system' || action == 'importMemory',
            'persona' => const {'export', 'exportPrompt'}.contains(action),
            'reminders' => action == 'folder',
            'voice' => action == 'keyPage',
            _ => false,
          });
  String get readPermission => switch (page) {
        'status' => 'runtime.read',
        'themes' when section == 'installed' => 'plugins.read',
        'themes' || 'settings' => 'settings.read',
        'reminders' when section != 'list' => 'reminders.settings.read',
        _ => '$page.read'
      };

  static const toolbar =
      ThemeFeature('system.toolbar', '系统工具栏', '状态 通知 设置 重启 启停');
  static const catalog = <ThemeFeature>[
    ThemeFeature('status.overview', '运行概览', '内核 微信 桥接 运行时间', ['refresh']),
    ThemeFeature('status.activity', '最近活动', '消息 日志', ['refresh']),
    ThemeFeature('status.usage', '用量统计', '主动搭话 Token 调用', ['refresh']),
    ThemeFeature('status.host', '主机与远程', '手机 控制台 连接 端口',
        ['refresh', 'refreshHost', 'displayOff', 'guide']),
    ThemeFeature('persona.presets', '预设管理', '切换 分享 另存 重命名', [
      'refresh',
      'save',
      'export',
      'create',
      'rename',
      'update',
      'resetMarket',
      'delete',
      'exportPrompt',
      'discard',
      'editTitle',
      'apply'
    ]),
    ThemeFeature('persona.profile', '性格与身份', '姓名 年龄 职业 内在性格',
        ['refresh', 'save', 'discard']),
    ThemeFeature('persona.owners', '主人账号', '添加 多位 联系人',
        ['refresh', 'save', 'addOwner', 'discard', 'editOwner', 'removeOwner']),
    ThemeFeature(
        'persona.appearance', '外观与经历', '背景 设定', ['refresh', 'save', 'discard']),
    ThemeFeature('persona.expression', '表达方式', '补充 模式 风格',
        ['refresh', 'save', 'discard']),
    ThemeFeature('persona.memory', '上下文与记忆', '历史 私聊 群聊 清空',
        ['refresh', 'save', 'memoryChats', 'clearMemory', 'discard']),
    ThemeFeature('persona.knowledge', '知识库', '导入 联系人 资料 范围', [
      'loadKnowledge',
      'pickTarget',
      'import',
      'saveKnowledge',
      'cancelEdit',
      'editKnowledge',
      'deleteKnowledge',
      'changeScope'
    ]),
    ThemeFeature('stickers.gallery', '图库', '添加 编辑 图片 标签 重扫 最近发图 重试', [
      'refresh',
      'recent',
      'rescan',
      'add',
      'directory',
      'createCategory',
      'renameCategory',
      'removeCategory',
      'importPresets',
      'match',
      'importMeanings',
      'exportMeanings',
      'recognize',
      'commonTags',
      'categories',
      'select',
      'share',
      'recognizeSelected',
      'shareSelected',
      'openCategory',
      'openFolder',
      'editImage',
      'toggleImage',
      'deleteImage',
      'data'
    ]),
    ThemeFeature('stickers.rules', '发送规则', '启用 概率 触发', [
      'refresh',
      'rescan',
      'directory',
      'pickDirectory',
      'testSend',
      'save',
      'data',
      'saveAndRefresh'
    ]),
    ThemeFeature('stickers.packs', '表情包管理', '打包 导入 导出 分享', [
      'refresh',
      'rescan',
      'directory',
      'importLocal',
      'share',
      'market',
      'refreshPacks',
      'refreshMarket',
      'previewPack',
      'togglePack',
      'rebuildPack',
      'uninstallPack'
    ]),
    ThemeFeature('voice.delivery', '发送设置', '语音 方式 触发', ['refresh', 'save']),
    ThemeFeature('voice.model', '模型与音色', '服务商 TTS 发音', [
      'refresh',
      'models',
      'voices',
      'preview',
      'save',
      'checkKey',
      'keyPage'
    ]),
    ThemeFeature('voice.devices', '声卡与测试', '安装 试听 设备 测试发送',
        ['refresh', 'save', 'test', 'cancelTest', 'driver']),
    ThemeFeature('moments.assistant', '评论助手', '白名单 回复 审核 记录', [
      'refresh',
      'pickContacts',
      'loadComments',
      'check',
      'saveParameters',
      'savePrompt',
      'addContact',
      'removeContact',
      'regenerate',
      'reviewReply',
      'ignoreComment'
    ]),
    ThemeFeature('moments.proactive', '主动评论', '好友 目标 计划',
        ['refresh', 'targets', 'preview', 'saveSchedule', 'removeTarget']),
    ThemeFeature('moments.publish', '发表朋友圈', '立即发表 定时 OCR 预览', [
      'refresh',
      'save',
      'publish',
      'imagesHappy',
      'imagesCute',
      'imagesAngry'
    ]),
    ThemeFeature('moments.cache', '本地缓存', '读取 点赞 结果', ['refresh', 'read']),
    ThemeFeature('moments.interact', '手动互动', '点赞 评论 结果',
        ['refresh', 'interact', 'copy']),
    ThemeFeature('reminders.list', '提醒列表', '创建 取消 定时', ['refresh', 'cancel']),
    ThemeFeature('reminders.rules', '提醒规则', '重试 到点', ['refresh', 'save']),
    ThemeFeature('reminders.diary', '日记', '记录 自动',
        ['refresh', 'save', 'generate', 'folder']),
    ThemeFeature('reminders.care', '主动搭话', '私聊 关怀', ['refresh', 'save']),
    ThemeFeature(
        'reminders.group', '群聊话题', '冷场 话题', ['refresh', 'pickGroups', 'save']),
    ThemeFeature('bridge.accounts', '微信账号', '切换 重启 绑定',
        ['refresh', 'switchAccount', 'restart']),
    ThemeFeature('bridge.compatibility', '账号与图片', '手动绑定 兼容 微信数据',
        ['refresh', 'bind', 'save', 'data']),
    ThemeFeature('bridge.delivery', '后台发送', '文字 图片 语音 前台', ['refresh', 'save']),
    ThemeFeature(
        'bridge.scope', '发言范围', '黑名单 白名单 联系人', ['refresh', 'contacts']),
    ThemeFeature('bridge.console', '桥接控制台', '日志 筛选',
        ['refresh', 'pause', 'clear', 'copy', 'logFile']),
    ThemeFeature('diagnostics.checks', '环境检查', 'UIA 自检 端口 重试',
        ['refresh', 'uia', 'loopback']),
    ThemeFeature('diagnostics.logs', '日志', '导出 脱敏',
        ['refresh', 'export', 'clear', 'copy']),
    ThemeFeature(
        'diagnostics.environment', '运行环境', '数据目录 路径 运行库', ['refresh', 'data']),
    ThemeFeature('diagnostics.maintenance', '维护', '清理 修复',
        ['refresh', 'backup', 'restore', 'reset']),
    ThemeFeature('plugins.overview', '全部内容', '已安装 本地安装 导入 ZIP 市场源', [
      'refresh',
      'install',
      'toggle',
      'terms',
      'discover',
      'installed',
      'details',
      'manage',
      'settings',
      'toggleItem',
      'uninstall',
      'installFromMarket',
      'favorite',
      'discuss',
      'rollback',
      'document',
      'clearSearch'
    ]),
    ThemeFeature('plugins.plugins', '功能插件', '启用 停用 更新 设置 分类', [
      'refresh',
      'install',
      'toggle',
      'terms',
      'discover',
      'installed',
      'details',
      'manage',
      'settings',
      'toggleItem',
      'uninstall',
      'installFromMarket',
      'favorite',
      'discuss',
      'document',
      'clearSearch'
    ]),
    ThemeFeature('plugins.personas', '人设包', '安装 详情', [
      'refresh',
      'install',
      'toggle',
      'terms',
      'discover',
      'installed',
      'details',
      'managePersona',
      'document',
      'clearSearch'
    ]),
    ThemeFeature('plugins.stickers', '表情包', '安装 详情', [
      'refresh',
      'install',
      'terms',
      'discover',
      'installed',
      'details',
      'manage',
      'toggleItem',
      'rebuild',
      'uninstall',
      'document',
      'clearSearch'
    ]),
    ThemeFeature('plugins.themes', '主题包', '安装 下载 更新 卸载 详情', [
      'refresh',
      'install',
      'terms',
      'discover',
      'installed',
      'details',
      'manage',
      'uninstall',
      'installFromMarket',
      'favorite',
      'discuss',
      'rollback',
      'document',
      'clearSearch'
    ]),
    ThemeFeature('themes.installed', '切换主题', '我的主题 内置 下载 启用 配置 预览 启动动画 开屏',
        ['refresh', 'apply', 'restore', 'startup']),
    ThemeFeature('themes.builtin', '内置外观', '恢复 配色 背景',
        ['refresh', 'restore', 'backdrop', 'clearBackdrop', 'save']),
    ThemeFeature('settings.api.chat', '聊天接口', '模型 API 密钥 连接 测试',
        ['refresh', 'test', 'save', 'defaults']),
    ThemeFeature('settings.api.vision', '看图接口', '视觉 图片 模型',
        ['refresh', 'test', 'save', 'copyChat']),
    ThemeFeature('settings.api.voice', '语音识别', '转写 ASR 供应商',
        ['refresh', 'test', 'save']),
    ThemeFeature(
        'settings.api.search', '搜索接口', '联网 搜索引擎', ['refresh', 'test', 'save']),
    ThemeFeature(
        'settings.admin', '管理员', '权限 主人', ['refresh', 'save', 'clearAdmin']),
    ThemeFeature('settings.advanced.group', '群聊设置', '回复 提及',
        ['refresh', 'save', 'defaults']),
    ThemeFeature('settings.advanced.wechat', '微信与管道', '数据 目录',
        ['refresh', 'save', 'defaults']),
    ThemeFeature('settings.advanced.web-links', '联网与链接', '网页',
        ['refresh', 'save', 'defaults']),
    ThemeFeature('settings.advanced.conversation', '对话设置', '预算 上下文',
        ['refresh', 'save', 'defaults']),
    ThemeFeature('settings.advanced.runtime', '服务与迁移', '端口 旧版记忆',
        ['refresh', 'importMemory', 'save', 'defaults']),
    ThemeFeature('settings.system', '帮助与更新', '检查更新 通知 公告 官网 教程 赞助 版本',
        ['update', 'notices', 'tutorial', 'sponsor']),
  ];
  static final byId = Map<String, ThemeFeature>.unmodifiable({
    for (final entry in catalog) entry.id: entry,
  });
}

/// Keyframes are authored by the theme. Coordinates are fractions of the
/// panel, with uniformly spaced samples and an identity endpoint.
class ThemeFramePlan {
  ThemeFramePlan._(this.duration, this.frames, this.reflow);
  final int duration;
  final List<List<double>> frames;
  final List<double>? reflow;

  static ThemeFramePlan? parse(Object? value) {
    if (value is! Map ||
        value.keys
            .any((key) => !const {'ms', 'frames', 'reflow'}.contains(key))) {
      return null;
    }
    final ms = value['ms'];
    final frames = value['frames'];
    if (ms is! int ||
        ms < 0 ||
        ms > 1500 ||
        frames is! List ||
        frames.length < 2 ||
        frames.length > 32) {
      return null;
    }
    final layout = value['reflow'];
    if (value.containsKey('reflow') &&
        (layout is! List ||
            layout.length != frames.length ||
            layout.first != 0 ||
            layout.last != 1 ||
            layout.any((v) => v is! num || !v.isFinite || v < 0 || v > 1))) {
      return null;
    }
    final parsed = <List<double>>[];
    for (final frame in frames) {
      if (frame is! List ||
          frame.length != 4 ||
          frame.any((v) => v is! num || !v.isFinite)) {
        return null;
      }
      final f = frame.cast<num>().map((v) => v.toDouble()).toList();
      if (f[0].abs() > 1 ||
          f[1].abs() > 1 ||
          f[2] < .5 ||
          f[2] > 1.5 ||
          f[3] < 0 ||
          f[3] > 1) {
        return null;
      }
      parsed.add(f);
    }
    final end = parsed.last;
    if (end[0] != 0 || end[1] != 0 || end[2] != 1 || end[3] != 1) return null;
    return ThemeFramePlan._(ms, parsed,
        (layout as List?)?.cast<num>().map((v) => v.toDouble()).toList());
  }

  double sample(double t, int index) {
    final p = t.clamp(0.0, 1.0) * (frames.length - 1);
    double value(int i) => index == 4 ? reflow![i] : frames[i][index];
    final a = value(p.floor());
    return a + (value(p.ceil()) - a) * (p - p.floor());
  }
}

/// Rectangles use viewport fractions so CSS and Flutter DPI can differ.
class ThemeFeatureViewport {
  const ThemeFeatureViewport._(
      this.feature,
      this.x,
      this.y,
      this.width,
      this.height,
      this.dark,
      this.still,
      this.visible,
      this.accent,
      this.field,
      this.flat,
      this.headerActions,
      this.motion,
      this.staged,
      this.frozen,
      {this.document = false});
  // 外部传入的坐标不能创建自绘会话。两种调用通道互斥。
  factory ThemeFeatureViewport.forDocument(ThemeFeature feature) =>
      ThemeFeatureViewport._(feature, 0, 0, 1, 1, false, true, false, null,
          null, false, const {}, null, false, false,
          document: true);
  final bool document;
  final ThemeFramePlan? motion;
  final bool staged, frozen;
  final ThemeFeature feature;
  final double x, y, width, height;
  final bool dark, still, visible;
  final int? accent;
  final String? field;
  final bool flat;
  final Set<String> headerActions;

  static ThemeFeatureViewport? parse(Map<Object?, Object?> params,
      {bool toolbar = false}) {
    if (params.keys.any((k) => !{
          'id',
          'x',
          'y',
          'width',
          'height',
          'dark',
          'still',
          'visible',
          'accent',
          if (!toolbar) ...[
            'field',
            'flat',
            'headerActions',
            'motion',
            'staged',
            'frozen'
          ]
        }.contains(k))) {
      return null;
    }
    final feature = toolbar
        ? params['id'] == ThemeFeature.toolbar.id
            ? ThemeFeature.toolbar
            : null
        : ThemeFeature.byId[params['id']];
    if (feature == null) return null;
    for (final field in const ['dark', 'still', 'visible']) {
      if (params[field] is! bool) return null;
    }
    for (final field in const ['x', 'y', 'width', 'height']) {
      final value = params[field];
      if (value is! num || !value.isFinite || value < 0 || value > 1) {
        return null;
      }
    }
    final x = (params['x'] as num).toDouble();
    final y = (params['y'] as num).toDouble();
    final w = (params['width'] as num).toDouble();
    final h = (params['height'] as num).toDouble();
    if (w <= 0 || h <= 0 || x + w > 1.000001 || y + h > 1.000001) return null;
    if (params.containsKey('flat') && params['flat'] is! bool) return null;
    final actions = params.containsKey('headerActions')
        ? params['headerActions']
        : const <String>[];
    if (actions is! List ||
        actions.length > feature.actions.length ||
        actions.any(
            (name) => name is! String || !feature.actions.contains(name))) {
      return null;
    }
    final field = params['field'];
    if (params.containsKey('field') &&
        (toolbar || field is! String || field.isEmpty || field.length > 100)) {
      return null;
    }
    final accent = params['accent'];
    if (params.containsKey('accent') &&
        (accent is! String || !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(accent))) {
      return null;
    }
    final motion = ThemeFramePlan.parse(params['motion']);
    if ((params.containsKey('motion') && motion == null) ||
        ['staged', 'frozen']
            .any((k) => params.containsKey(k) && params[k] is! bool) ||
        (params['staged'] == true && params['frozen'] == true)) {
      return null;
    }
    return ThemeFeatureViewport._(
        feature,
        x,
        y,
        w,
        h,
        params['dark'] as bool,
        params['still'] as bool,
        params['visible'] as bool,
        accent == null
            ? null
            : 0xff000000 |
                int.parse((accent as String).substring(1), radix: 16),
        field as String?,
        params['flat'] == true,
        Set<String>.unmodifiable(actions.cast<String>()),
        motion,
        params['staged'] == true,
        params['frozen'] == true);
  }
}

typedef ThemeFeaturePresenter = Future<String?> Function(
    ThemeFeatureViewport? view, bool Function() isCurrent);
typedef ThemeFeatureInvoker = Future<String?> Function(
    ThemeFeature feature, String action, bool Function() isCurrent);
