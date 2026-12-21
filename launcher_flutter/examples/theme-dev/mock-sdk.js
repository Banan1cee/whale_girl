/* Browser preview only. Load before your theme script, never ship in a theme ZIP. */
(() => {
  if (window.whale) return;
  const listeners = new Map(['runtime.changed', 'settings.changed', 'storage.changed', 'navigation.changed']
    .map(name => [name, new Set()]));
  let status = {running: false, ready: false, bridgeConnected: false,
    wechatConnected: false, uptimeSeconds: 0, busy: false};
  const info = {version: '4.9.0-preview', sdkVersion: '1.0.0', platform: 'windows'};
  const storage = new Map();
  const reminders = [];
  let reminderSequence = 0;
  const previewStickers = [{id: 'preview-happy', category: 'happy', label: '开心', tags: ['开心', '问候']}];
  const previewPlugins = [{id: 'preview-theme', name: '预览主题', version: '1.0.0', kind: 'theme', enabled: false}];
  const invalidBusiness = () => { throw Object.assign(new Error('INVALID_PARAMS'), {code: 'INVALID_PARAMS'}); };
  const listOptions = (options, allowed) => {
    if (!options || typeof options !== 'object' || Array.isArray(options) ||
        Object.keys(options).some(key => !allowed.includes(key))) invalidBusiness();
    const limit = options.limit === undefined ? 100 : options.limit;
    if (!Number.isInteger(limit) || limit < 1 || limit > 100) invalidBusiness();
    return limit;
  };
  const invalidReminder = () => { throw Object.assign(new Error('INVALID_PARAMS'),
    {code: 'INVALID_PARAMS'}); };
  let settings = {theme: 'light', monet: false, textHalo: true,
    backdropOpacity: 0.35, surfaceOpacity: 0.82};
  const request = (method, detail) => {
    window.dispatchEvent(new CustomEvent('whale-preview:operation',
      {detail: {method, ...detail}}));
  };
  const pages = new Set(['status', 'persona', 'stickers', 'voice', 'moments',
    'reminders', 'bridge', 'diagnostics', 'plugins', 'themes', 'settings']);
  let currentPage = 'status';
  const snapshot = () => Object.freeze({...status});
  const on = (event, listener) => {
    if (!listeners.has(event) || typeof listener !== 'function') {
      throw Object.assign(new Error('INVALID_EVENT'), {code: 'INVALID_EVENT'});
    }
    listeners.get(event).add(listener);
    return () => listeners.get(event).delete(listener);
  };
  const emit = (event, detail) => {
    for (const listener of [...listeners.get(event)]) {
      try { listener(Object.freeze({...detail})); } catch (_) { /* Isolate listeners. */ }
    }
  };
  Object.defineProperty(window, 'whale', {value: Object.freeze({
    ready: async () => ({...info}),
    app: Object.freeze({getInfo: async () => ({...info})}),
    runtime: Object.freeze({getStatus: async () => snapshot(),
      start: async () => { request('runtime.start', {}); status = {...status, running: true}; return null; },
      stop: async () => { request('runtime.stop', {}); status = {...status, running: false}; return null; },
      restart: async () => { request('runtime.restart', {}); return null; }}),
    theme: Object.freeze({ready: async () => null}),
    capabilities: Object.freeze({get: async () => ({runtimeRead: true, runtimeEvents: true,
      nativeNavigation: true, runtimeControl: true, storage: true,
      themeNavigation: true, navigationEvents: true,
      window: true, personaRead: true, personaWrite: true, settingsRead: true, settingsWrite: true,
      stickersRead: true, stickersWrite: true, diagnosticsRead: true, pluginsRead: true,
      remindersRead: true, remindersWrite: true})}),
    storage: Object.freeze({get: async key => storage.get(key) ?? null,
      set: async (key, value) => { storage.set(key, value);
        emit('storage.changed', {revision: Date.now(), operation: 'set', key}); return null; },
      remove: async key => { storage.delete(key);
        emit('storage.changed', {revision: Date.now(), operation: 'remove', key}); return null; },
      clear: async () => { storage.clear();
        emit('storage.changed', {revision: Date.now(), operation: 'clear'}); return null; }}),
    settings: Object.freeze({get: async () => ({...settings}),
      update: async patch => {
        request('settings.update', {patch});
        settings = {...settings, ...patch};
        emit('settings.changed', settings);
        return {...settings};
      }}),
    persona: Object.freeze({list: async () => [
      {id: 'preview-default', name: '预览预设'},
    ], select: async id => { request('persona.select', {id}); return null; }}),
    reminders: Object.freeze({list: async (options = {}) => {
      const {limit = 100} = options;
      if (Object.keys(options).some(key => key !== 'limit') ||
          !Number.isInteger(limit) || limit < 1 || limit > 100) invalidReminder();
      return reminders.slice(0, limit).map(item => ({...item}));
    },
      create: async item => {
        if (!item || typeof item !== 'object' || Array.isArray(item) ||
            Object.keys(item).some(key => !['chatId', 'text', 'dueAt', 'chatType'].includes(key)) ||
            typeof item.chatId !== 'string' || !item.chatId.trim() || item.chatId.length > 120 ||
            /[\x00-\x1f]/.test(item.chatId) || typeof item.text !== 'string' ||
            !item.text.trim() || item.text.length > 200 ||
            !Number.isInteger(item.dueAt) || item.dueAt <= Date.now() || item.dueAt > 8640000000000000 ||
            ('chatType' in item && !['private', 'group'].includes(item.chatType))) invalidReminder();
        request('reminders.create', {item});
        const reminder = {id: `preview-${++reminderSequence}`, chatId: item.chatId,
          text: item.text, dueAt: item.dueAt, status: 'pending'};
        reminders.unshift(reminder);
        return {id: reminder.id, dueAt: reminder.dueAt, status: reminder.status};
      },
      cancel: async id => {
        if (typeof id !== 'string' || !id || id.length > 80 || /[\x00-\x1f]/.test(id)) invalidReminder();
        request('reminders.cancel', {id});
        const index = reminders.findIndex(item => item.id === id);
        if (index < 0) throw Object.assign(new Error('REMINDERS_OPERATION_FAILED'),
          {code: 'REMINDERS_OPERATION_FAILED'});
        reminders.splice(index, 1);
        return null;
      }}),
    stickers: Object.freeze({getStatus: async () => ({enabled: true, total: previewStickers.length,
      categories: [{id: 'happy', label: '开心', count: previewStickers.length}]}),
      list: async (options = {}) => {
        const limit = listOptions(options, ['limit', 'category']);
        if ('category' in options && (typeof options.category !== 'string' || !options.category ||
            options.category.length > 120 || /[\x00-\x1f\\/]/.test(options.category) ||
            ['.', '..'].includes(options.category) ||
            (options.category.includes(':') && !options.category.startsWith('x:') && !options.category.startsWith('pack:')))) invalidBusiness();
        return previewStickers.filter(item => !options.category || item.category === options.category)
          .slice(0, limit).map(item => ({...item, tags: [...item.tags]}));
      }, rescan: async () => { request('stickers.rescan', {}); return null; }}),
    diagnostics: Object.freeze({summary: async () => ({running: status.running, ready: status.ready,
      bridgeConnected: status.bridgeConnected, wechatConnected: status.wechatConnected,
      uptimeSeconds: Math.min(Number.MAX_SAFE_INTEGER, Math.max(0, Math.trunc(status.uptimeSeconds))), hasError: false,
      counters: {received: 0, replied: 0, sent: 0, failed: 0},
      bridge: {uiaReady: false, listenerReady: false, lastSeenSeconds: -1}})}),
    plugins: Object.freeze({list: async (options = {}) => {
      const limit = listOptions(options, ['limit']);
      return previewPlugins.slice(0, limit).map(item => ({...item}));
    }}),
    window: Object.freeze({minimize: async () => { request('window.minimize', {}); return null; },
      maximize: async () => { request('window.maximize', {}); return null; },
      restore: async () => { request('window.restore', {}); return null; }}),
    events: Object.freeze({on, off: (name, listener) => {
      if (listeners.has(name)) listeners.get(name).delete(listener);
    }}),
    navigation: Object.freeze({getCurrent: async () => Object.freeze({page: currentPage}),
      navigate: async page => {
        if (!pages.has(page)) throw Object.assign(new Error('INVALID_PARAMS'), {code: 'INVALID_PARAMS'});
        if (page !== currentPage) {
          currentPage = page;
          emit('navigation.changed', {page});
        }
        request('navigation.navigate', {page});
        return null;
      }, openNative: async page => {
      if (!pages.has(page)) throw Object.assign(new Error('INVALID_PARAMS'), {code: 'INVALID_PARAMS'});
      if (page !== currentPage) {
        currentPage = page;
        emit('navigation.changed', {page});
      }
      window.dispatchEvent(new CustomEvent('whale-preview:navigate', {detail: {page}}));
      return null;
    }}),
  }), writable: false, configurable: false});
  window.whalePreview = Object.freeze({setRuntime(next) {
    for (const key of Object.keys(next)) {
      if (!(key in status) || typeof next[key] !== typeof status[key]) throw new Error('Invalid mock status');
    }
    status = {...status, ...next};
    emit('runtime.changed', snapshot());
  }, onOperation(listener) {
    window.addEventListener('whale-preview:operation', listener);
    return () => window.removeEventListener('whale-preview:operation', listener);
  }});
})();
