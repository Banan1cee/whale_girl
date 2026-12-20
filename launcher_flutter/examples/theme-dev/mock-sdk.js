/* Browser preview only. Load before your theme script, never ship in a theme ZIP. */
(() => {
  if (window.whale) return;
  const listeners = new Set();
  let status = {running: false, ready: false, bridgeConnected: false,
    wechatConnected: false, uptimeSeconds: 0, busy: false};
  const info = {version: '4.9.0-preview', sdkVersion: '1.0.0', platform: 'windows'};
  const pages = new Set(['status', 'persona', 'stickers', 'voice', 'moments',
    'reminders', 'bridge', 'diagnostics', 'plugins', 'settings']);
  const snapshot = () => Object.freeze({...status});
  const on = (event, listener) => {
    if (event !== 'runtime.changed' || typeof listener !== 'function') {
      throw Object.assign(new Error('INVALID_EVENT'), {code: 'INVALID_EVENT'});
    }
    listeners.add(listener);
    return () => listeners.delete(listener);
  };
  Object.defineProperty(window, 'whale', {value: Object.freeze({
    ready: async () => ({...info}),
    app: Object.freeze({getInfo: async () => ({...info})}),
    runtime: Object.freeze({getStatus: async () => snapshot()}),
    theme: Object.freeze({ready: async () => null}),
    capabilities: Object.freeze({get: async () => ({runtimeRead: true, runtimeEvents: true,
      nativeNavigation: true, runtimeControl: false, settingsWrite: false})}),
    events: Object.freeze({on, off: (name, listener) => {
      if (name === 'runtime.changed') listeners.delete(listener);
    }}),
    navigation: Object.freeze({openNative: async page => {
      if (!pages.has(page)) throw Object.assign(new Error('INVALID_PARAMS'), {code: 'INVALID_PARAMS'});
      window.dispatchEvent(new CustomEvent('whale-preview:navigate', {detail: {page}}));
      return null;
    }}),
  }), writable: false, configurable: false});
  window.whalePreview = Object.freeze({setRuntime(next) {
    for (const key of Object.keys(next)) {
      if (!(key in status) || typeof next[key] !== typeof status[key]) throw new Error('Invalid mock status');
    }
    status = {...status, ...next};
    for (const listener of [...listeners]) {
      try { listener(snapshot()); } catch (_) { /* Isolate theme listeners. */ }
    }
  }});
})();
