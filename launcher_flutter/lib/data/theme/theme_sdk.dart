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
    navigation: Object.freeze({openNative: page => call('navigation.openNative', {page})})
  }), writable: false, configurable: false});
})();
''';
