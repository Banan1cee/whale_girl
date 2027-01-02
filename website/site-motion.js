'use strict';

(() => {
  const root = document.documentElement;
  root.classList.add('site-enhanced');
  const media = matchMedia('(prefers-reduced-motion: reduce)');
  const finePointer = matchMedia('(hover: hover) and (pointer: fine)');
  let preference = 'running';
  try { preference = localStorage.getItem('whale-motion') || 'running'; } catch (_) { /* 不影响当前页面。 */ }
  let paused = media.matches || preference === 'paused';
  const active = new Set();
  const jobs = new WeakMap();
  let observer;
  const disclosures = new WeakMap();
  const menus = new WeakMap();
  const dialogs = new WeakMap();
  let themeTransition = null;
  let themeReady = Promise.resolve();
  let pressed;

  function cancel(element, key) {
    const map = jobs.get(element); const animation = map?.get(key);
    if (animation) { map.delete(key); animation.cancel(); }
  }
  function animate(element, frames, options = {}, key = 'feedback', complete) {
    cancel(element, key);
    if (paused || !element.animate) { complete?.(); return null; }
    // 延迟期间也保持起始帧，避免新内容先显示一次，再跳回起点。
    const animation = element.animate(frames, { easing: 'cubic-bezier(.25,.65,.3,1)', fill: 'backwards', ...options });
    if (!jobs.has(element)) jobs.set(element, new Map());
    const map = jobs.get(element);
    map.set(key, animation);
    active.add(animation);
    animation.finished.then(() => {
      if (map.get(key) === animation) complete?.();
    }, () => {}).finally(() => {
      const fill = animation.effect?.getTiming().fill;
      if (map.get(key) === animation && !['forwards', 'both'].includes(fill)) map.delete(key);
      active.delete(animation);
    });
    return animation;
  }
  function update() {
    paused = media.matches || preference === 'paused';
    root.dataset.motion = paused ? 'paused' : 'running';
    for (const button of document.querySelectorAll('[data-motion-toggle], #motion-toggle')) {
      button.disabled = media.matches;
      button.setAttribute('aria-pressed', String(paused));
      button.setAttribute('aria-label', media.matches ? '已跟随系统减少动态效果' : paused ? '开启动画' : '暂停动态效果');
      const label = button.querySelector('[data-motion-label]') || (button.id !== 'motion-toggle' ? button.querySelector('span') : null);
      const text = media.matches ? '静态模式' : paused ? '开启动画' : '暂停动画';
      if (label) label.textContent = text;
      else if (button.id === 'motion-toggle') button.textContent = text;
    }
    // 暂停完成当前有效操作，而不是把面板锁在半展开状态。
    if (paused) {
      if (pressed) { cancel(pressed, 'press'); pressed = null; }
      themeTransition?.skipTransition();
      for (const animation of active) { try { animation.finish(); } catch { animation.cancel(); } }
    }
    window.dispatchEvent(new CustomEvent('whale:motion-change', { detail: { paused } }));
  }
  for (const button of document.querySelectorAll('[data-motion-toggle], #motion-toggle')) button.addEventListener('click', () => {
    preference = paused ? 'running' : 'paused';
    try { localStorage.setItem('whale-motion', preference); } catch (_) { /* 存储不可用仍能暂停。 */ }
    update();
  });
  media.addEventListener('change', update);
  window.addEventListener('storage', event => {
    if (event.key === 'whale-motion') { preference = event.newValue || 'running'; update(); }
  });

  function settleItem(item) {
    observer?.unobserve(item);
    cancel(item, 'presence');
    item.dataset.motionState = 'settled';
  }

  function enter(item) {
    observer.unobserve(item);
    if (paused || item.matches(':focus-within') || item.getBoundingClientRect().top < innerHeight - 48) {
      settleItem(item);
      return;
    }
    item.dataset.motionState = 'entering';
    animate(item, [{ opacity: 0.45, translate: '0px 9px' }, { opacity: 1, translate: '0px 0px' }],
      { duration: 360 }, 'presence', () => { item.dataset.motionState = 'settled'; });
  }

  let ghostLayer;
  function clearGhosts() {
    if (!ghostLayer) return;
    for (const child of [...ghostLayer.children]) { for (const animation of child.getAnimations()) animation.cancel(); child.remove(); }
  }
  function transitionList(container, mutate) {
    const items = [...container.querySelectorAll('[data-filter-item]')];
    const before = new Map(items.filter(item => !item.hidden).map(item => [item, { rect: item.getBoundingClientRect(), opacity: getComputedStyle(item).opacity }]));
    const oldHeight = container.getBoundingClientRect().height;
    clearGhosts();
    // 先记下屏幕上的位置，再取消上一次重排。测量目标位置时不能带着旧偏移。
    cancel(container, 'height');
    for (const item of items) {
      cancel(item, 'layout');
      settleItem(item);
    }
    mutate();
    if (paused) return;
    if (container.tagName !== 'TBODY') {
      let count = 0;
      for (const [item, previous] of before) if (item.hidden && previous.rect.bottom > 76 && previous.rect.top < innerHeight && count++ < 6) {
        if (!ghostLayer) {
          ghostLayer = document.createElement('div'); ghostLayer.className = 'motion-ghost-layer';
          ghostLayer.setAttribute('aria-hidden', 'true'); ghostLayer.inert = true; document.body.append(ghostLayer);
        }
        const ghost = item.cloneNode(true);
        ghost.removeAttribute('hidden'); ghost.removeAttribute('data-filter-item'); ghost.removeAttribute('id');
        for (const child of ghost.querySelectorAll('[id],[data-filter-item]')) { child.removeAttribute('id'); child.removeAttribute('data-filter-item'); }
        ghost.inert = true;
        Object.assign(ghost.style, { left: `${previous.rect.left}px`, top: `${previous.rect.top}px`, width: `${previous.rect.width}px`, height: `${previous.rect.height}px`, transform: 'none' });
        ghostLayer.append(ghost);
        const animation = animate(ghost, [{ opacity: previous.opacity, translate: '0px 0px', scale: 1 }, { opacity: 0, translate: '0px -7px', scale: 0.985 }], { duration: 170 }, 'exit');
        animation?.finished.then(() => ghost.remove(), () => ghost.remove());
      }
    }
    const inView = box => box.bottom > 0 && box.top < innerHeight;
    const targets = items.filter(item => !item.hidden).map(item => [item, item.getBoundingClientRect()]);
    for (const [item, rect] of targets) {
      const previous = before.get(item);
      const dx = previous ? previous.rect.left - rect.left : 0;
      const dy = previous ? previous.rect.top - rect.top : 0;
      if (previous && Math.abs(dx) < 0.5 && Math.abs(dy) < 0.5 && Number(previous.opacity) === 1) continue;
      if (!inView(rect) && !(previous && inView(previous.rect))) continue;
      // 搜索会让几十行外的结果排到第一行，避免它们穿过整屏。
      const move = previous && Math.abs(dy) < innerHeight && Math.abs(dx) < innerWidth;
      animate(item, [
        { translate: move ? `${dx}px ${dy}px` : '0px 8px', opacity: move ? previous.opacity : 0 },
        { translate: '0px 0px', opacity: 1 },
      ], { duration: move ? 320 : 260 }, 'layout');
    }
    if (container.tagName !== 'TBODY') {
      container.style.alignContent = 'start';
      const height = container.getBoundingClientRect().height;
      if (Math.abs(height - oldHeight) > 1) animate(container, [{ height: `${oldHeight}px` }, { height: `${height}px` }], { duration: 320 }, 'height');
    }
  }

  function disclose(details, open) {
    const body = details.querySelector('.disclosure-body');
    if (!body) { details.open = open; return; }
    const old = disclosures.get(details);
    if (old?.open === open) return;
    const height = details.open && !body.hidden ? body.getBoundingClientRect().height : 0;
    const opacity = height ? getComputedStyle(body).opacity : 0;
    cancel(body, 'disclosure');
    const state = { open, revision: (old?.revision || 0) + 1 };
    disclosures.set(details, state);
    const summary = details.querySelector('summary');
    summary.setAttribute('aria-expanded', String(open));
    body.hidden = false; details.open = true; body.inert = !open;
    details.dataset.disclosureState = open ? 'opening' : 'closing';
    const finish = () => {
      if (disclosures.get(details) !== state) return;
      details.open = open; body.hidden = !open; body.inert = !open;
      details.dataset.disclosureState = open ? 'open' : 'closed';
      cancel(body, 'disclosure');
    };
    animate(body, [{ height: `${height}px`, opacity }, { height: `${open ? body.getBoundingClientRect().height : 0}px`, opacity: open ? 1 : 0 }], { duration: open ? 320 : 260, fill: 'forwards' }, 'disclosure', finish);
  }
  function prepareDisclosures(root) {
    for (const details of root.querySelectorAll('details:not([data-disclosure-state])')) {
      const summary = details.querySelector('summary');
      if (!summary) continue;
      const body = document.createElement('div'); body.className = 'disclosure-body';
      for (const child of [...details.childNodes]) if (child !== summary) body.append(child);
      details.append(body); body.hidden = !details.open; body.inert = !details.open;
      disclosures.set(details, { open: details.open, revision: 0 });
      details.dataset.disclosureState = details.open ? 'open' : 'closed';
      summary.setAttribute('aria-expanded', String(details.open));
      summary.addEventListener('click', event => { event.preventDefault(); disclose(details, !disclosures.get(details).open); });
      summary.addEventListener('keydown', event => {
        if (!['Enter', ' '].includes(event.key)) return;
        event.preventDefault();
        if (!event.repeat) disclose(details, !disclosures.get(details).open);
      });
    }
  }
  prepareDisclosures(document);

  function menu(panel, open) {
    if (!matchMedia('(max-width: 900px)').matches) { cancel(panel, 'menu'); panel.classList.remove('open'); panel.inert = false; panel.dataset.panelState = 'desktop'; return; }
    if (menus.get(panel)?.open === open && panel.dataset.panelState !== 'desktop') return;
    const wasVisible = panel.getBoundingClientRect().height > 0;
    const style = getComputedStyle(panel);
    const from = { opacity: wasVisible ? style.opacity : 0, translate: wasVisible && style.translate !== 'none' ? style.translate : '0px -6px' };
    cancel(panel, 'menu');
    const state = { open }; menus.set(panel, state);
    panel.classList.add('open'); panel.inert = !open; panel.dataset.panelState = open ? 'opening' : 'closing';
    const finish = () => {
      if (menus.get(panel) !== state) return;
      panel.classList.toggle('open', open); panel.dataset.panelState = open ? 'open' : 'closed';
      cancel(panel, 'menu');
    };
    if (!wasVisible && !open) { finish(); return; }
    animate(panel, [from, { opacity: open ? 1 : 0, translate: open ? '0px 0px' : '0px -6px' }], { duration: open ? 260 : 210, fill: 'forwards' }, 'menu', finish);
  }
  function dialog(panel, open) {
    const slide = panel.hasAttribute('data-slide-in');
    const from = panel.open ? { opacity: getComputedStyle(panel).opacity, translate: getComputedStyle(panel).translate } : { opacity: 0, translate: slide ? '-32px 0px' : '0px 10px' };
    cancel(panel, 'dialog');
    const state = { open }; dialogs.set(panel, state);
    if (!panel.open && !open) return;
    if (open && !panel.open) panel.showModal();
    panel.dataset.dialogState = open ? 'opening' : 'closing';
    animate(panel, [from, { opacity: open ? 1 : 0, translate: open ? '0px 0px' : slide ? '-22px 0px' : '0px 5px' }], { duration: open ? 280 : 220, fill: 'forwards' }, 'dialog', () => {
      if (dialogs.get(panel) !== state) return;
      if (!open) panel.close(); panel.dataset.dialogState = open ? 'open' : 'closed'; cancel(panel, 'dialog');
    });
  }
  for (const panel of document.querySelectorAll('dialog')) panel.addEventListener('cancel', event => { event.preventDefault(); dialog(panel, false); });

  function theme(mutate, button) {
    themeTransition?.skipTransition();
    if (paused || !document.startViewTransition) {
      mutate(); themeReady = Promise.resolve();
      if (!paused) animate(button, [{ rotate: '-18deg', scale: 0.9 }, { rotate: '0deg', scale: 1 }], { duration: 240 }, 'theme-icon');
      return;
    }
    const transition = document.startViewTransition(mutate); themeTransition = transition;
    // 快速连点会跳过上一轮快照，ready 会拒绝，即使样式更新已正常完成。
    themeReady = Promise.allSettled([transition.ready, transition.updateCallbackDone, transition.finished])
      .then(() => { if (themeTransition === transition) themeTransition = null; });
  }

  window.WhaleSiteMotion = { get paused() { return paused; }, get themeReady() { return themeReady; }, transitionList, animate, disclose, prepareDisclosures, menu, dialog, theme };
  update();
  // 卡片只在首次接近视口时入场。回滚、滚动边缘抖动以及键盘聚焦都不会重新隐藏正文。
  if ('IntersectionObserver' in window) {
    observer = new IntersectionObserver(entries => {
      for (const entry of entries) {
        if (entry.isIntersecting && entry.target.dataset.motionState === 'pending') enter(entry.target);
      }
    }, { rootMargin: '0px 0px 56px' });
    const items = document.querySelectorAll('.reveal, .highlight-panel, .install-brief, .archive-row, .plugin-card, .person-card, .credit-card, .support-hero, .contribution-card, .stats-grid>div, .table-scroll, .plugin-section, .release-downloads, .faq-layout');
    for (const item of items) {
      if (paused || item.getBoundingClientRect().top < innerHeight) {
        item.dataset.motionState = 'settled';
      } else {
        item.dataset.motionState = 'pending';
        observer.observe(item);
      }
    }
  }
  let pointerFrame;
  let pointer;
  document.addEventListener('pointermove', event => {
    if (paused || !finePointer.matches) return;
    const card = event.target.closest('.plugin-card, .person-card, .contribution-card, .highlight-panel');
    if (!card) return;
    pointer = { card, x: event.clientX, y: event.clientY };
    if (pointerFrame) return;
    pointerFrame = requestAnimationFrame(() => {
      pointerFrame = null;
      const { card, x, y } = pointer;
      const rect = card.getBoundingClientRect();
      card.style.setProperty('--pointer-x', (x - rect.left) + 'px');
      card.style.setProperty('--pointer-y', (y - rect.top) + 'px');
    });
  }, { passive: true });
  function press(target) {
    const element = target.closest('button, .button, .repo-star, .back-top');
    if (!element || element.disabled || paused) return;
    if (pressed && pressed !== element) release();
    pressed = element;
    animate(element, [{ scale: getComputedStyle(element).scale === 'none' ? 1 : getComputedStyle(element).scale }, { scale: 0.98 }], { duration: 95, fill: 'forwards' }, 'press');
  }
  function release() {
    if (!pressed) return;
    const element = pressed; pressed = null;
    animate(element, [{ scale: getComputedStyle(element).scale === 'none' ? 1 : getComputedStyle(element).scale }, { scale: 1 }], { duration: 200, fill: 'forwards' }, 'press', () => cancel(element, 'press'));
  }
  document.addEventListener('pointerdown', event => { if (event.button === 0) press(event.target); });
  window.addEventListener('blur', release);
  document.addEventListener('pointerup', release); document.addEventListener('pointercancel', release);
  document.addEventListener('keydown', event => {
    if (event.key === ' ' && event.target.closest('a')) return;
    if (!event.repeat && ['Enter', ' '].includes(event.key)) press(event.target);
  });
  document.addEventListener('keyup', event => { if (['Enter', ' '].includes(event.key)) release(); });

  const header = document.querySelector('.header');
  const ambient = document.querySelector('.site-ambient');
  let scheduled = false;
  function progress() {
    scheduled = false;
    const range = root.scrollHeight - innerHeight;
    // 只让实际消费变量的两处重新计算样式，避免每次滚动影响整篇教程和卡片列表。
    const offset = Math.max(0, scrollY);
    header.style.setProperty('--page-progress', String(range > 0 ? Math.min(1, offset / range) : 0));
    ambient?.style.setProperty('--ambient-shift', (paused ? 0 : Math.min(80, offset * 0.035)) + 'px');
  }
  function scheduleProgress() { if (!scheduled) { scheduled = true; requestAnimationFrame(progress); } }
  if ('ResizeObserver' in window) new ResizeObserver(scheduleProgress).observe(document.body);
  addEventListener('scroll', scheduleProgress, { passive: true }); addEventListener('resize', scheduleProgress); progress();
  if (!('PageRevealEvent' in window) && document.referrer && new URL(document.referrer).origin === location.origin) {
    animate(document.querySelector('main'), [{ opacity: 0.7 }, { opacity: 1 }], { duration: 220 }, 'arrival');
  }
  addEventListener('pageshow', event => {
    clearGhosts();
    scheduleProgress();
    if (event.persisted) for (const animation of active) { try { animation.finish(); } catch { animation.cancel(); } }
  });
})();
