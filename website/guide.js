'use strict';

(() => {
  const get = selector => document.querySelector(selector);
  const nav = get('.guide-nav');
  const tabs = get('.guide-tabs');
  const side = get('.guide-side');
  const drawer = get('#guide-drawer');
  const open = get('.guide-open');
  const toc = get('.guide-outline');
  const sections = get('#guide-sections');
  const toggle = toc.querySelector('button');
  const pager = get('.guide-pager');
  const copy = get('.guide-copy');
  const phone = matchMedia('(max-width: 900px)');
  const dialog = get('#guide-search-dialog');
  const search = dialog.querySelector('input');
  const results = dialog.querySelector('.guide-results');
  const searchButton = get('.guide-search');
  const base = new URL('./', location.href);
  const status = get('.guide-status');
  const links = [...nav.querySelectorAll('a[data-key]')];
  // pushState 会改变相对锚点的基准。保留初次解析的地址，另存链接和新标签页也能打开对应文档。
  for (const link of [...links, ...tabs.children]) link.href = new URL(link.href).href;
  const docs = links.map((link, index) => ({
    id: link.dataset.key, category: link.closest('[data-nav-group]').dataset.navGroup,
    index, link, url: new URL(link.href), title: link.textContent,
  }));
  const byId = new Map(docs.map(doc => [doc.id, doc]));
  const targets = new Map();
  const requests = new Map();
  function collect(root) {
    for (const article of root.querySelectorAll('.guide-content article[data-doc]')) {
      const doc = byId.get(article.dataset.doc);
      if (!doc || doc.article) continue;
      doc.article = article;
      doc.title = article.querySelector('h1').textContent;
      for (const heading of article.querySelectorAll('[id]')) targets.set(heading.id, { doc, heading });
    }
  }
  collect(document);
  // 只读构建时生成的同源静态页，按需替换正文。重复打开文章可以保留折叠状态。
  async function load(doc) {
    if (doc.article) return;
    const path = doc.url.pathname;
    if (!requests.has(path)) {
      const task = fetch(doc.url, { mode: 'same-origin', redirect: 'error' }).then(async response => {
        if (!response.ok) throw new Error('HTTP ' + response.status);
        collect(new DOMParser().parseFromString(await response.text(), 'text/html'));
      }).finally(() => requests.delete(path));
      requests.set(path, task);
    }
    await requests.get(path);
    if (!doc.article) throw new Error('Missing article');
  }
  let current, outline = [], active, scrollFrame;
  const motion = window.WhaleSiteMotion;
  const panelState = (panel, open) => {
    if (motion) motion.dialog(panel, open);
    else if (open) panel.showModal();
    else panel.close();
  };
  const paused = () => motion?.paused || matchMedia('(prefers-reduced-motion: reduce)').matches;
  const decode = hash => {
    try { return decodeURIComponent(hash.replace(/^#/, '')); } catch { return ''; }
  };
  const linkTo = (id, title, owner = targets.get(id)?.doc || byId.get(id)) => {
    const a = document.createElement('a');
    const url = new URL(owner.url);
    if (id !== owner.id) url.hash = id;
    a.href = url.href;
    a.dataset.article = owner.id;
    a.textContent = title;
    return a;
  };
  function follow(panel, link) {
    const box = link.getBoundingClientRect();
    const container = panel.getBoundingClientRect();
    if (box.top < container.top || box.bottom > container.bottom) {
      panel.scrollTop += box.top - container.top - container.height / 2;
    }
  }
  function locate() {
    scrollFrame = null;
    if (!outline.length) return;
    const top = parseFloat(getComputedStyle(document.documentElement).scrollPaddingTop) || 120;
    const end = innerHeight + scrollY >= document.documentElement.scrollHeight - 2;
    const selected = end && outline.find(item => item.heading.id === decode(location.hash) && item.heading.getBoundingClientRect().top >= top - 4);
    const item = selected || (end && scrollY > 0 ? outline.at(-1) :
      outline.findLast(entry => entry.heading.getBoundingClientRect().top <= top + 8) || outline[0]);
    if (active === item) return;
    active?.link.removeAttribute('aria-current');
    active = item;
    active.link.setAttribute('aria-current', 'location');
    if (!phone.matches) follow(sections, active.link);
  }
  function schedule() {
    if (!scrollFrame) scrollFrame = requestAnimationFrame(locate);
  }
  function setOutline(doc) {
    let headings = [...doc.article.querySelectorAll('h2[id],h3[id]')];
    if (headings.length > 50) headings = headings.filter(h => h.tagName === 'H2');
    outline = headings.map(heading => {
      const link = linkTo(heading.id, heading.textContent);
      if (heading.tagName === 'H3') link.className = 'nested';
      return { heading, link };
    });
    sections.replaceChildren(...outline.map(item => item.link));
    toc.hidden = !outline.length;
    sections.scrollTop = 0;
    active = null;
  }
  function setPage(doc) {
    const previous = current;
    previous?.link.removeAttribute('aria-current');
    if (previous) previous.article.replaceWith(doc.article);
    current = doc;
    motion?.prepareDisclosures(doc.article);
    if (doc.id === 'author-skill') window.initPromptCopy?.(document, navigator);
    document.title = doc.title + ' · 教程文档 — 鲸鲸 Whale Girl';
    const canonical = get('link[rel="canonical"]');
    if (canonical) canonical.href = new URL(doc.url.pathname.slice(base.pathname.length) || './', canonical.href).href;
    doc.link.setAttribute('aria-current', 'page');
    for (const group of nav.children[0].children) group.hidden = group.dataset.navGroup !== doc.category;
    for (const tab of tabs.children) {
      if (tab.dataset.tab === doc.category) {
        tab.setAttribute('aria-current', 'page');
        const rect = tab.getBoundingClientRect(), box = tabs.getBoundingClientRect();
        if (rect.left < box.left || rect.right > box.right) tabs.scrollLeft += rect.left - box.left - 16;
      } else tab.removeAttribute('aria-current');
    }
    if (previous?.category !== doc.category) nav.scrollTop = 0;
    if (!phone.matches) follow(nav, doc.link);
    copy.querySelector('[role="status"]').hidden = true;
    setOutline(doc);
    pager.replaceChildren();
    for (const offset of [-1, 1]) {
      const other = docs[doc.index + offset];
      if (!other || other.category !== doc.category) continue;
      const link = linkTo(other.id, other.link.textContent);
      const label = document.createElement('span');
      label.textContent = offset < 0 ? '← 上一篇' : '下一篇 →';
      link.rel = offset < 0 ? 'prev' : 'next';
      link.prepend(label);
      pager.append(link);
    }
    pager.hidden = !pager.children.length;
    if (previous && !paused()) {
      motion?.animate(doc.article, [{ opacity: 0.54, translate: '0 4px' }, { opacity: 1, translate: '0 0' }],
        { duration: 215, easing: 'cubic-bezier(.2,.7,.3,1)' }, 'article');
    }
  }
  function destination(url) {
    const id = decode(url.hash);
    if (id === 'documents') return { doc: byId.get('settings'), id: 'settings' };
    const doc = targets.get(id)?.doc || byId.get(id.split('--')[0])
      || (!id && (url.pathname === base.pathname ? byId.get('install') : docs.find(d => d.url.pathname === url.pathname)));
    return doc && { doc, id: id || doc.id };
  }
  // 后退时无法再修改刚离开的历史条目，在内存中记住它，供前进时恢复。
  const positions = new Map();
  let visit = history.state?.visit ?? 0;
  let revision = 0;
  async function show(target, { restore, push = false, focus = false } = {}) {
    if (!target) return;
    const { doc, id } = target;
    const token = ++revision;
    status.hidden = true;
    if (!doc.article) {
      const pending = setTimeout(() => {
        if (revision === token) { status.textContent = '正在加载' + doc.link.textContent + '…'; status.hidden = false; }
      }, 250);
      try { await load(doc); }
      catch {
        if (revision === token) {
          status.textContent = '未能加载这篇文档，请检查网络后重新选择。';
          status.hidden = false;
        }
        return;
      } finally { clearTimeout(pending); }
    }
    // 后点的文章先返回时，旧响应只能进入缓存，不能覆盖用户的选择。
    if (token !== revision) return;
    status.hidden = true;
    const heading = targets.get(id)?.heading || doc.article.querySelector('h1');
    const changed = doc !== current;
    if (push) {
      const url = new URL(doc.url);
      if (heading.id !== doc.id) url.hash = heading.id;
      if (url.href !== location.href) {
        positions.set(visit, scrollY);
        history.replaceState({ visit, scroll: scrollY }, '');
        visit++;
        positions.delete(visit);
        history.pushState({ visit }, '', url);
      }
    }
    if (changed) setPage(doc);
    setSections(false, false);
    if (focus) {
      // 对话框淡出期间正文仍不可聚焦。等原生焦点还原后，再定位到最终选择的标题。
      const panel = [drawer, dialog].find(element => element.open);
      const focusHeading = () => { if (revision === token) heading.focus({ preventScroll: true }); };
      if (panel) panel.addEventListener('close', focusHeading, { once: true });
      else focusHeading();
    }
    if (Number.isFinite(restore)) window.scrollTo({ top: restore, behavior: 'instant' });
    else if (heading.id === doc.id) window.scrollTo({ top: 0, behavior: 'instant' });
    else heading.scrollIntoView({ block: 'start', behavior: changed || paused() ? 'instant' : 'smooth' });
    schedule();
  }
  document.addEventListener('click', event => {
    if (event.defaultPrevented || event.ctrlKey || event.metaKey || event.altKey || event.shiftKey || event.button) return;
    const a = event.target.closest('a[href]');
    if (!a || a.target || a.origin !== location.origin || !a.pathname.startsWith(base.pathname)) return;
    const target = a.dataset.article ? { doc: byId.get(a.dataset.article), id: decode(a.hash) || a.dataset.article }
      : destination(new URL(a.href));
    if (!target) return;
    event.preventDefault();
    if (dialog.open) panelState(dialog, false);
    if (drawer.open) panelState(drawer, false);
    show(target, { push: true, focus: true });
  });
  history.scrollRestoration = 'manual';
  addEventListener('popstate', event => {
    positions.set(visit, scrollY);
    visit = event.state?.visit ?? visit + 1;
    show(destination(new URL(location.href)), { restore: positions.get(visit) ?? event.state?.scroll });
  });
  addEventListener('scroll', schedule, { passive: true });
  addEventListener('resize', schedule);
  addEventListener('load', schedule);
  function setSections(expand, animate = true) {
    const height = sections.getBoundingClientRect().height;
    const visible = expand || !phone.matches;
    toggle.setAttribute('aria-expanded', String(visible));
    sections.inert = !visible;
    if (!animate || !motion) {
      for (const effect of sections.getAnimations()) effect.cancel();
      sections.hidden = !visible;
      return;
    }
    sections.hidden = false;
    motion.animate(sections, [{ height: height + 'px' }, { height: visible ? Math.min(sections.scrollHeight, innerHeight * .48) + 'px' : '0px' }],
      { duration: 240 }, 'sections', () => { sections.hidden = !visible; });
  }
  toggle.addEventListener('click', () => setSections(toggle.getAttribute('aria-expanded') !== 'true'));
  function placeMenu() {
    if (drawer.open) drawer.close();
    (phone.matches ? drawer : side).append(nav);
    open.hidden = !phone.matches;
    toggle.disabled = !phone.matches;
    setSections(false, false);
    if (!phone.matches) follow(nav, current.link);
  }
  open.addEventListener('click', () => {
    panelState(drawer, true);
    current.link.focus({ preventScroll: true });
    follow(nav, current.link);
  });
  phone.addEventListener('change', placeMenu);
  for (const panel of [drawer, dialog]) {
    panel.querySelector('button').addEventListener('click', () => panelState(panel, false));
    panel.addEventListener('click', event => {
      const r = panel.getBoundingClientRect();
      if (event.target === panel && (event.clientX < r.left || event.clientX > r.right || event.clientY < r.top || event.clientY > r.bottom)) panelState(panel, false);
    });
  }
  let index, loading;
  function find() {
    const query = search.value.trim().toLowerCase();
    const matches = [];
    for (const doc of docs) {
      if (!query && doc.category !== current.category) continue;
      const direct = (doc.link.textContent + ' ' + doc.title).toLowerCase().includes(query);
      const hit = !direct && index?.get(doc.id)?.find(([, text]) => text.toLowerCase().includes(query));
      if (direct || hit) matches.push({ doc, direct, hit });
    }
    matches.sort((a, b) => Number(b.direct) - Number(a.direct));
    results.replaceChildren();
    for (const { doc, hit } of matches) {
      const a = linkTo(hit ? hit[0] : doc.id, doc.link.textContent, doc);
      const info = document.createElement('small');
      const tab = tabs.querySelector('[data-tab="' + doc.category + '"]').textContent;
      const text = hit ? hit[1] : doc.title;
      const start = Math.max(0, text.toLowerCase().indexOf(query) - 16);
      info.textContent = tab + ' · ' + (start ? '…' : '') + text.slice(start, start + 96);
      a.append(info);
      results.append(a);
    }
    results.scrollTop = 0;
    dialog.querySelector('[role="status"]').textContent = query && !index
      ? (loading ? '正在搜索正文…' : '未能加载全文索引，当前仅搜索标题。')
      : matches.length ? '共 ' + matches.length + ' 篇文档' : '没有找到匹配的内容，请换个关键词。';
  }
  function startSearch() {
    if (drawer.open) panelState(drawer, false);
    panelState(dialog, true);
    search.value = '';
    find();
    search.focus();
    if (index || loading) return;
    loading = fetch(new URL('search.json', base), { mode: 'same-origin', redirect: 'error' })
      .then(response => response.json()).then(entries => { index = new Map(entries); })
      .catch(() => { index = null; })
      .finally(() => { loading = null; if (dialog.open) find(); });
  }
  searchButton.addEventListener('click', startSearch);
  search.addEventListener('input', find);
  dialog.addEventListener('keydown', event => {
    if (event.isComposing) return;
    if (event.key === 'Escape') { event.preventDefault(); panelState(dialog, false); return; }
    if (event.key === 'Enter' && event.target === search) { event.preventDefault(); results.firstElementChild?.click(); }
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      event.preventDefault();
      const down = event.key === 'ArrowDown';
      const target = event.target === search ? (down ? results.firstElementChild : results.lastElementChild)
        : down ? event.target.nextElementSibling : event.target.previousElementSibling;
      (target || search).focus();
    }
  });
  document.addEventListener('keydown', event => {
    if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === 'k') {
      event.preventDefault();
      if (!dialog.open || dialog.dataset.dialogState === 'closing') startSearch();
    }
    if (event.key === 'Escape' && !dialog.open && !drawer.open && phone.matches && toggle.getAttribute('aria-expanded') === 'true') {
      setSections(false);
      toggle.focus();
    }
  });
  const requested = destination(new URL(location.href));
  const initial = requested?.doc.article ? requested.doc : docs.find(doc => doc.article);
  if (!initial) return;
  for (const doc of docs) if (doc !== initial) doc.article?.remove();
  copy.hidden = searchButton.hidden = false;
  document.body.classList.add('guide-ready');
  show({ doc: initial, id: requested?.doc === initial ? requested.id : initial.id }, { restore: history.state?.scroll });
  if (requested && requested.doc !== initial) show(requested);
  placeMenu();
})();
