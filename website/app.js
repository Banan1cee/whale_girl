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
