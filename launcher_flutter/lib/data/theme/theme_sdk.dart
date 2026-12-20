/// Injected before theme scripts so page authors can await whale.ready().
const themeSdkScript = r'''
(() => {
  if (window.whale) return;
  let initialized;
  const ready = new Promise(resolve => { initialized = resolve; });
  const initialize = () => {
    if (window.flutter_inappwebview?.callHandler) initialized();
  };
  window.addEventListener('flutterInAppWebViewPlatformReady', initialize);
  initialize();
  const listeners = new Set();
  window.addEventListener('whale:runtime.changed', event => {
    for (const listener of [...listeners]) {
      try { listener(Object.freeze({...event.detail})); }
      catch (_) { /* One theme callback must not break other subscribers. */ }
    }
  });
  function on(name, listener) {
    if (name !== 'runtime.changed' || typeof listener !== 'function') {
      throw Object.assign(new Error('INVALID_EVENT'), {code: 'INVALID_EVENT'});
    }
    listeners.add(listener);
    return () => listeners.delete(listener);
  }
  async function call(method, params = {}) {
    let timer;
    let expired = false;
    const timeout = new Promise((_, reject) => {
      timer = setTimeout(() => {
        expired = true;
        reject(Object.assign(new Error('THEME_TIMEOUT'), {code: 'THEME_TIMEOUT'}));
      }, 5000);
    });
    try {
      return await Promise.race([timeout, (async () => {
        await ready;
        if (expired) return;
        const response = await window.flutter_inappwebview.callHandler(
          'whaleTheme', {method, params});
        if (!response?.ok) throw Object.assign(
          new Error(response?.error?.code || 'HOST_ERROR'), response?.error);
        return response.result;
      })()]);
    } finally { clearTimeout(timer); }
  }
  Object.defineProperty(window, 'whale', {value: Object.freeze({
    ready: () => call('app.getInfo'),
    app: Object.freeze({getInfo: () => call('app.getInfo')}),
    runtime: Object.freeze({getStatus: () => call('runtime.getStatus')}),
    capabilities: Object.freeze({get: () => call('capabilities.get')}),
    events: Object.freeze({on, off: (name, listener) => {
      if (name === 'runtime.changed') listeners.delete(listener);
    }}),
    navigation: Object.freeze({openNative: page => call('navigation.openNative', {page})})
  }), writable: false, configurable: false});
})();
''';
