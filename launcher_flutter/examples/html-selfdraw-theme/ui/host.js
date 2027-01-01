/// <reference path="../.whale-dev/whale.d.ts" />
'use strict';
// 本示例把导航、取消和宿主握手放在一起。页面的显示和操作见 app.js。
window.startWhaleTheme = async function startWhaleTheme({render, status}) {
  const sdk = window.whale;
  const $ = selector => document.querySelector(selector);
  const picker = $('#sections'), notice = $('#notice'), editor = $('#edit');
  const stage = sdk.render?.createStage();
  let selection, current, busy = false, loading = false, refresh;
  let queue = Promise.resolve();

  function report(error) {
    notice.textContent = error?.code === 'USER_CANCELLED' ? '已取消。' : '暂时无法完成操作，请重试。';
  }
  async function run(command) {
    if (!current || busy) return;
    clearTimeout(refresh);
    const id = current.id;
    busy = picker.disabled = editor.disabled = true;
    $('#actions').inert = true;
    try {
      if (!command || command.editor) {
        const dialog = command ? await sdk.features.run(id, command.action) : await sdk.features.open(id);
        await dialog.closed;
      } else {
        await sdk.pages.execute(id, command.action);
      }
      await show(id);
    } catch (error) {
      report(error);
    } finally {
      busy = picker.disabled = false;
      editor.disabled = !current;
      $('#actions').inert = false;
    }
  }

  function readPage(entry, signal) {
    // 当前分区只读选中的主页面，跳过已经失效的排队导航。
    queue = queue.catch(() => {}).then(() => {
      if (!signal.aborted) return sdk.navigation.navigate(entry.page);
    });
    return queue.then(() => sdk.pages.describe(entry.id, {signal}));
  }

  function drawPage(page, retry) {
    const {entry, data} = page;
    try {
      notice.textContent = data.loading ? '内容正在更新。' : '';
      render({entry, model:data, run});
      current = entry;
      editor.disabled = false;
      if (data.loading && retry < 5) {
        refresh = setTimeout(() => show(entry.id, retry + 1), 260);
      }
    } finally {
      page.release();
    }
  }

  // 保留当前选择的请求。较慢的上一页不能覆盖新页面。
  async function show(id, retry = 0) {
    clearTimeout(refresh);
    loading = true;
    selection?.abort();
    selection = new AbortController();
    const {signal} = selection;
    const tx = stage.begin();
    current = null;
    picker.value = id;
    editor.disabled = true;
    $('main').setAttribute('aria-busy', 'true');
    notice.textContent = '正在读取功能区…';
    $('#actions').replaceChildren();
    try {
      await tx.prepare(id, {signal, load:readPage});
      tx.commit(page => drawPage(page, retry));
    } catch (error) {
      tx.cancel();
      if (!signal.aborted) report(error);
    } finally {
      if (!signal.aborted) {
        loading = false;
        $('main').removeAttribute('aria-busy');
      }
    }
  }

  $('#appearance').onclick = () => sdk.navigation.openNative('themes').catch(report);
  await sdk.ready();
  status(await sdk.runtime.getStatus());
  // 预载期间不请求业务分区。激活之后再读完整能力。
  await sdk.theme.ready(sdk.theme.presented ? {deferPresentation:true} : {});
  const caps = await sdk.capabilities.get();
  if (!caps.pageModels || !sdk.pages?.describe || !stage) {
    $('h1').textContent = '请使用支持自绘分区的 4.10 启动器';
    $('main').removeAttribute('aria-busy');
    await sdk.theme.presented?.();
    return;
  }
  const [sections, nav] = await Promise.all([sdk.features.list(), sdk.navigation.getCurrent()]);
  for (const entry of sections) picker.add(new Option(entry.label, entry.id));
  const offStatus = sdk.events.on('runtime.changed', status);
  const offNav = sdk.events.on('navigation.changed', ({page}) => {
    if (busy || loading || current?.page === page) return;
    const target = sections.find(entry => entry.page === page);
    if (!target) return;
    sdk.navigation.getCurrent().then(nav => {
      if (nav.page === page && !busy && !loading) return show(target.id);
    }).catch(report);
  });
  picker.onchange = () => show(picker.value);
  editor.onclick = () => run();
  window.addEventListener('pagehide', () => {
    clearTimeout(refresh);
    selection?.abort();
    stage.cancel();
    offStatus();
    offNav();
    sdk.pages.leave().catch(() => {});
  }, {once:true});
  await show((sections.find(entry => entry.page === nav.page) || sections[0]).id);
  picker.disabled = false;
  await sdk.theme.presented?.();
};
