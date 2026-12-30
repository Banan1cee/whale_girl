/// <reference path="../.whale-dev/whale.d.ts" />
'use strict';
(async () => {
  const sdk = window.whale;
  const $ = selector => document.querySelector(selector);
  const picker = $('#sections'), notice = $('#notice'), editor = $('#edit');
  const stage = sdk.render?.createStage();
  let selection, current, busy = false, loading = false, refresh;
  let queue = Promise.resolve();
  function status(value) {
    $('#status').textContent = value.ready ? '已就绪' : value.running ? '启动中' : '未启动';
  }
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
      await tx.prepare(id, {
        signal,
        async load(entry) {
          // 宿主一次选中一个主页面。合并排队期间已失效的导航。
          queue = queue.catch(() => {}).then(() => {
            if (!signal.aborted) return sdk.navigation.navigate(entry.page);
          });
          await queue;
          return sdk.pages.describe(id, {signal});
        }
      });
      tx.commit(({entry, data}) => {
        current = entry;
        $('h1').textContent = entry.label;
        notice.textContent = data.loading ? '内容正在更新。' : '';
        $('#actions').replaceChildren(...data.actions.map(command => {
          const button = document.createElement('button');
          button.textContent = command.label;
          button.disabled = !command.enabled;
          button.onclick = () => run(command);
          return button;
        }));
        editor.disabled = false;
        if (data.loading && retry < 5) {
          refresh = setTimeout(() => show(id, retry+1), 260);
        }
      });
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
})().catch(() => {
  document.querySelector('#notice').textContent = '启动器未能连接，请在外观与主题中恢复原生外观。';
});
