// Generated from pluginProtocolRegistry.json by node scripts/generate-plugin-permissions.js.
// dart format off
part of 'plugin_market_service.dart';

const _pluginMinTimeout = 100;
const _pluginMaxTimeout = 120000;
const pluginDisabledCalls = <String>{'message.submit@1'};
const pluginIndependentlyApprovedCalls = <String>{'message.sendCover@1', 'message.sendImage@1', 'message.sendAudio@1'};
const pluginDeprecatedCalls = <String, String>{
  'message.submit@1': 'message.send@1',
};
const _chatDataProviders = <String>{'chat.generate@1', 'chat.reply@1', 'chat.pre_reply@1', 'chat.prompt@1', 'chat.before_send@1', 'chat.received@1'};

const _providersByLevel = <int, Set<String>>{
  1: <String>{
    'tool.run@1',
  },
  2: <String>{
    'tool.run@1',
    'agent.tool@1',
  },
  3: <String>{
    'tool.run@1',
    'chat.reply@1',
    'chat.pre_reply@1',
    'chat.prompt@1',
    'chat.before_send@1',
    'chat.received@1',
  },
  4: <String>{
    'tool.run@1',
    'agent.tool@1',
    'chat.reply@1',
    'chat.generate@1',
    'chat.handle@1',
    'chat.search@1',
    'task.tick@1',
    'chat.pre_reply@1',
    'chat.prompt@1',
    'chat.before_send@1',
    'chat.dispatched@1',
    'app.start@1',
    'app.stop@1',
    'chat.received@1',
  },
};

const _callsByLevel = <int, Set<String>>{
  1: <String>{},
  2: <String>{},
  3: <String>{},
  4: <String>{
    'status.read@1',
    'search.query@1',
    'model.complete@1',
    'message.submit@1',
    'message.send@1',
    'message.sendCover@1',
    'message.sendImage@1',
    'message.sendAudio@1',
    'settings.read@1',
    'features.read@1',
    'features.control@1',
    'persona.read@1',
    'memory.recent@1',
    'reminders.list@1',
    'reminders.create@1',
    'reminders.cancel@1',
    'stickers.status@1',
    'diary.status@1',
    'moments.latest@1',
    'care.decide@1',
    'contacts.search@1',
    'wechat.status@1',
    'bridge.status@1',
    'digest.generate@1',
    'plugins.status@1',
    'reminders.rules@1',
    'stickers.enqueue@1',
    'diary.generate@1',
    'diary.read@1',
    'digest.status@1',
    'moments.snapshot@1',
    'moments.request@1',
    'moments.action@1',
    'moments.result@1',
    'moments.publish@1',
    'moments.settings@1',
    'contacts.get@1',
    'contacts.list@1',
    'persona.write@1',
    'settings.write@1',
    'memory.recall@1',
    'memory.write@1',
    'process.start@1',
    'process.status@1',
    'process.cancel@1',
    'voice.settings@1',
    'message.status@1',
    'care.context@1',
    'relay.start@1',
    'relay.status@1',
    'relay.stop@1',
  },
};

const _dataAccessByLevel = <int, Set<String>>{
  1: <String>{},
  2: <String>{},
  3: <String>{
    'chat.history',
    'model.prompt',
  },
  4: <String>{
    'chat.history',
    'model.prompt',
  },
};

const _providerRules = <String, ({Set<String> modes, Set<String> scopes,
    (int, int)? interval, (int, int)? priority})>{
  'tool.run@1': (
    modes: <String>{'tool'}, scopes: <String>{'manual'},
    interval: null,
    priority: null,
  ),
  'agent.tool@1': (
    modes: <String>{'tool'}, scopes: <String>{'agent'},
    interval: null,
    priority: null,
  ),
  'chat.generate@1': (
    modes: <String>{'replace', 'route'}, scopes: <String>{'all'},
    interval: null,
    priority: (-1000, 1000),
  ),
  'chat.reply@1': (
    modes: <String>{'observe', 'enhance', 'replace'}, scopes: <String>{'all'},
    interval: null,
    priority: null,
  ),
  'chat.handle@1': (
    modes: <String>{'replace'}, scopes: <String>{'all'},
    interval: null,
    priority: null,
  ),
  'chat.search@1': (
    modes: <String>{'replace', 'enhance', 'route'}, scopes: <String>{'all'},
    interval: null,
    priority: (-1000, 1000),
  ),
  'task.tick@1': (
    modes: <String>{'schedule'}, scopes: <String>{'all'},
    interval: (1, 86400),
    priority: null,
  ),
  'chat.pre_reply@1': (
    modes: <String>{'gate'}, scopes: <String>{'all'},
    interval: null,
    priority: null,
  ),
  'chat.prompt@1': (
    modes: <String>{'enhance'}, scopes: <String>{'all'},
    interval: null,
    priority: null,
  ),
  'chat.before_send@1': (
    modes: <String>{'enhance'}, scopes: <String>{'all'},
    interval: null,
    priority: null,
  ),
  'chat.dispatched@1': (
    modes: <String>{'observe'}, scopes: <String>{'all'},
    interval: null,
    priority: null,
  ),
  'app.start@1': (
    modes: <String>{'observe'}, scopes: <String>{'all'},
    interval: null,
    priority: null,
  ),
  'app.stop@1': (
    modes: <String>{'observe'}, scopes: <String>{'all'},
    interval: null,
    priority: null,
  ),
  'chat.received@1': (
    modes: <String>{'observe'}, scopes: <String>{'all'},
    interval: null,
    priority: null,
  ),
};
