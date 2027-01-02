'use strict';

// 已发行的桌面端和手机控制台都使用这个旧地址。
const phoneHelp = document.querySelector('#phone-control');
if (phoneHelp && window.location?.hash === '#phone-control') window.location.replace(phoneHelp.href);

const dialog = document.querySelector('#article-dialog');
function toggleReport(open) {
  if (window.WhaleSiteMotion) window.WhaleSiteMotion.dialog(dialog, open);
  else if (open) dialog.showModal();
  else dialog.close();
}
document.querySelector('[data-article="report"]').addEventListener('click', () => toggleReport(true));
document.querySelector('#close-dialog').addEventListener('click', () => toggleReport(false));
dialog.addEventListener('click', event => {
  const rect = dialog.getBoundingClientRect();
  if (event.clientX < rect.left || event.clientX > rect.right || event.clientY < rect.top || event.clientY > rect.bottom) toggleReport(false);
});

function setupSupportPages() {
  const list = document.querySelector('#supporters ol');
  const controls = document.querySelector('.support-pages div');
  if (!list || !controls) return;
  list.classList.add('paged');
  for (const item of list.children) item.title = item.textContent;
  const [previous, status, next] = controls.children;
  let first = 0;
  function show(direction = 0) {
    const count = getComputedStyle(list).gridTemplateColumns.split(' ').length * 2;
    const pages = Math.ceil(list.children.length / count);
    const page = (Math.floor(first / count) + direction + pages) % pages;
    first = page * count;
    const render = () => {
      Array.from(list.children).forEach((item, index) => {
        item.hidden = index < first || index >= first + count;
      });
      controls.hidden = pages <= 1;
      status.textContent = (page + 1) + ' / ' + pages;
    };
    const motion = window.WhaleSiteMotion;
    if (!direction || !motion || motion.paused) { render(); return; }
    // 连点时先从当前透明度淡出，只在换页中点更新名单。
    const opacity = getComputedStyle(list).opacity;
    motion.animate(list, [{ opacity }, { opacity: 0 }], { duration: 110, fill: 'forwards' }, 'page', () => {
      render();
      motion.animate(list, [{ opacity: 0 }, { opacity: 1 }], { duration: 190 }, 'page');
    });
  }
  previous.onclick = () => show(-1);
  next.onclick = () => show(1);
  window.addEventListener('resize', () => show());
  show();
}
setupSupportPages();
