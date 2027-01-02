'use strict';

(() => {
  const controls = document.querySelector('.guide-copy');
  const status = controls.querySelector('[role="status"]');
  let reset;

  // 快速开始由 HTML 生成。复制时统一从当前文章提取，保留站内地址和折叠的步骤，排除按钮与提示。
  function markdown(node) {
    if (node.nodeType === Node.TEXT_NODE) {
      if (!node.nodeValue.trim() && node.nodeValue.includes('\n')) return '';
      return node.nodeValue.replace(/\s+/g, ' ');
    }
    if (node.nodeType !== Node.ELEMENT_NODE || node.matches('button,[data-copy-status],[role="status"],[aria-hidden="true"]')) return '';
    const tag = node.tagName;
    if (tag === 'PRE') {
      const fence = '`'.repeat(Math.max(3, ...[...node.textContent.matchAll(/`+/g)].map(m => m[0].length + 1)));
      return fence + (node.firstElementChild?.dataset.language || '') + '\n' + node.textContent + '\n' + fence + '\n\n';
    }
    if (tag === 'CODE') {
      const fence = node.textContent.includes('`') ? '``' : '`';
      return fence + node.textContent + fence;
    }
    if (tag === 'TABLE') {
      const rows = [...node.rows].map(row => '| ' + [...row.cells].map(cell =>
        markdown(cell).trim().replace(/[\\|]/g, char => '\\' + char).replace(/\n/g, '<br>')).join(' | ') + ' |');
      rows.splice(1, 0, '| ' + '--- | '.repeat(node.rows[0].cells.length).trim());
      return rows.join('\n') + '\n\n';
    }
    if (tag === 'UL' || tag === 'OL') {
      return [...node.children].map((item, i) => {
        const marker = tag === 'OL' ? (node.start + i) + '. ' : '- ';
        return marker + markdown(item).trim().replace(/\n/g, '\n' + ' '.repeat(marker.length));
      }).join('\n') + '\n\n';
    }
    const body = [...node.childNodes].map(markdown).join('');
    const text = body.trim();
    if (/^H[1-6]$/.test(tag)) return '#'.repeat(Number(tag[1])) + ' ' + text + '\n\n';
    if (tag === 'A' && node.href) return '[' + text + '](' + node.href + ')';
    if (tag === 'IMG') return '![' + node.alt + '](' + node.src + ')\n\n';
    if (tag === 'BR') return '  \n';
    if (tag === 'HR') return '---\n\n';
    if (tag === 'EM') return '*' + text + '*';
    if (tag === 'DEL') return '~~' + text + '~~';
    if (tag === 'STRONG') return '**' + text + '**';
    if (tag === 'SUMMARY') return '### ' + text + '\n\n';
    if (tag === 'BLOCKQUOTE') return '> ' + text.replace(/\n/g, '\n> ') + '\n\n';
    if (tag === 'P' || tag === 'DETAILS' || tag === 'ASIDE' || tag === 'DIV') return text + '\n\n';
    return body;
  }

  controls.addEventListener('click', async event => {
    const button = event.target.closest('[data-format]');
    if (!button) return;
    const article = document.querySelector('.guide-content article');
    const link = button.dataset.format === 'link';
    const text = link ? location.href : markdown(article).trim();
    clearTimeout(reset);
    try {
      await navigator.clipboard.writeText(text);
      status.textContent = link ? '已复制链接' : '已复制 Markdown';
    } catch {
      const field = document.createElement('textarea');
      field.readOnly = true;
      field.value = text;
      field.setAttribute('aria-label', '手动复制');
      status.textContent = '请手动复制选中的内容';
      status.append(field);
      status.hidden = false;
      field.focus();
      field.select();
      field.addEventListener('blur', () => { field.remove(); status.hidden = true; }, { once: true });
      return;
    }
    status.hidden = false;
    reset = setTimeout(() => { status.hidden = true; }, 1800);
  });
})();
