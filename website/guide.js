'use strict';

(() => {
  const nav = document.querySelector('.guide-nav');
  const toggle = nav.querySelector('button');
  const search = nav.querySelector('input');
  const mobile = matchMedia('(max-width:850px)');
  const topics = [...nav.querySelectorAll('a')].map(link => {
    const heading = document.getElementById(link.hash.slice(1));
    // 同一节下的小标题各自建立索引，搜索结果直接定位到相关步骤。
    const parts = [heading];
    for (let node = heading.nextElementSibling; node && !node.matches('h3'); node = node.nextElementSibling) parts.push(node);
    const text = [link.textContent, ...parts.map(node => node.textContent)].join(' ').toLowerCase();
    return { link, heading, parts, text };
  });
  const groups = [...nav.querySelectorAll('strong')];
  const panel = nav.querySelector('#guide-index');
  function filter() {
    const query = search.value.trim().toLowerCase();
    for (const { link, text } of topics) link.hidden = !text.includes(query);
    for (const group of groups) {
      let node = group.nextElementSibling;
      while (node?.hidden && node.matches('a')) node = node.nextElementSibling;
      group.hidden = !node?.matches('a');
    }
    nav.querySelector('[role="status"]').hidden = topics.some(item => !item.link.hidden);
    (mobile.matches ? panel : nav).scrollTop = 0;
  }
  function expand(open) {
    toggle.setAttribute('aria-expanded', String(open));
    panel.inert = mobile.matches && !open;
    if (!open) {
      search.value = '';
      filter();
    }
  }
  toggle.hidden = search.hidden = false;
  nav.classList.add('enhanced');
  expand(false);
  toggle.addEventListener('click', () => expand(toggle.getAttribute('aria-expanded') !== 'true'));
  mobile.addEventListener('change', () => expand(false));
  search.addEventListener('input', filter);
  nav.addEventListener('keydown', event => {
    if (event.key === 'Escape') {
      if (search.value) { search.value = ''; filter(); search.focus(); }
      else if (mobile.matches) { expand(false); toggle.focus(); }
    }
    if (event.key === 'Enter' && event.target === search && !event.isComposing) {
      topics.find(item => !item.link.hidden)?.link.click();
    }
  });
  for (const { link, heading, parts } of topics) {
    link.addEventListener('click', event => {
      if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return;
      const query = search.value.trim().toLowerCase();
      for (const part of parts) {
        if (query && part.matches('details:not([open])') && part.textContent.toLowerCase().includes(query)) {
          part.querySelector('summary').click();
        }
      }
      if (mobile.matches) expand(false);
      heading.focus({ preventScroll: true });
    });
  }
  let current;
  function locate() {
    const threshold = mobile.matches ? 164 : 110;
    const atEnd = innerHeight + scrollY >= document.documentElement.scrollHeight - 2;
    // 靠近页尾时多个标题共用同一个滚动终点，优先指示用户实际选择的可见章节。
    const target = atEnd && topics.find(item => item.link.hash === location.hash && item.heading.getBoundingClientRect().top >= threshold - 20);
    const active = atEnd ? target || topics.at(-1)
      : topics.findLast(item => item.heading.getBoundingClientRect().top <= threshold) || topics[0];
    if (active === current) return;
    current?.link.removeAttribute('aria-current');
    current = active;
    active.link.setAttribute('aria-current', 'location');
    toggle.querySelector('span').textContent = active.link.textContent;
    if (mobile.matches || search.value || nav.contains(document.activeElement)) return;
    const box = active.link.getBoundingClientRect();
    const bounds = nav.getBoundingClientRect();
    if (box.top < bounds.top + search.offsetHeight || box.bottom > bounds.bottom) {
      nav.scrollTo({ top: nav.scrollTop + box.top - bounds.top - bounds.height / 2,
        behavior: document.documentElement.style.scrollBehavior === 'auto' || window.WhaleSiteMotion?.paused ? 'instant' : 'smooth' });
    }
  }
  addEventListener('scroll', locate, { passive: true });
  addEventListener('resize', locate);
  addEventListener('hashchange', locate);
  addEventListener('load', locate);
  locate();
})();
