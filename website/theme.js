(() => {
  // 跨页打开教程时先落在目标标题，避免从首屏开始滚完整篇文档。
  if (location.hash) {
    const style = document.documentElement.style;
    style.scrollBehavior = 'auto';
    addEventListener('pageshow', () => requestAnimationFrame(() => style.removeProperty('scroll-behavior')), { once: true });
  }
  let theme;
  try { theme = localStorage.getItem('whale-theme'); } catch (_) { /* 隐私模式下仍使用系统主题。 */ }
  document.documentElement.dataset.theme = theme === 'light' || theme === 'dark'
    ? theme : (matchMedia('(prefers-color-scheme: light)').matches ? 'light' : 'dark');
})();
