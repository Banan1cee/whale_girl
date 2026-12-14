enum PluginMarketCategory {
  chat,
  models,
  memory,
  media,
  automation,
  utilities;

  static PluginMarketCategory infer(Iterable<String> provides) {
    final hooks = provides.toSet();
    if (hooks.contains('task.tick@1') ||
        hooks.any((hook) => hook.startsWith('app.'))) {
      return automation;
    }
    if (hooks.contains('agent.tool@1') ||
        hooks.contains('chat.generate@1') ||
        hooks.contains('chat.search@1')) {
      return models;
    }
    if (hooks.contains('chat.received@1') && hooks.contains('chat.prompt@1')) {
      return memory;
    }
    if (hooks.any((hook) => hook.startsWith('chat.'))) return chat;
    return utilities;
  }

  static PluginMarketCategory? parse(Object? value) {
    for (final category in values) {
      if (category.name == value) return category;
    }
    return null;
  }
}
