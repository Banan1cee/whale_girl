'use strict';

// 只处理官网文档用到的 Markdown。代码、原始 HTML 和链接目标分别处理，
// 避免把文档里的示例页面、脚本或外部图片带进官网执行或加载。
const escape = value => String(value).replace(/[&<>"']/g, c => ({
  '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
})[c]);
// 锚点仅由文字、数字和连接符组成，保留参数名，输出时不依赖去除 HTML 标签。
function slug(value) {
  const words = value.trim().toLowerCase().match(/[\p{L}\p{M}\p{N}\s_-]+/gu);
  return words?.join('').trim().replace(/\s/g, '-') || 'section';
}

function markdown(source, id, resolve) {
  const ids = new Map();
  const fragment = name => '#' + id + '--' + slug(name);
  function inline(text) {
    const tokens = [];
    const save = html => '\x00' + (tokens.push(html) - 1) + '\x00';
    const restore = html => html.replace(/\x00(\d+)\x00/g, (_, i) => tokens[i]);
    // README 的居中图文使用少量 HTML，仅提取文字和地址，忽略其余属性。
    const value = text.replace(/(`+)(.*?)\1/g, (_, tick, code) => save('<code>' + escape(code) + '</code>'))
      .replace(/<img\b[^>]*?\bsrc="([^"]+)"[^>]*>/gi, (tag, src) => {
        const target = resolve(src, true);
        if (!target) return '';
        const alt = tag.match(/\balt="([^"]*)"/i)?.[1] || '';
        const width = tag.match(/\bwidth="([1-9]\d{0,3})"/i)?.[1];
        return save(`<img loading="lazy" src="${escape(target)}" alt="${escape(alt)}"${width ? ' width="' + width + '"' : ''}>`);
      })
      .replace(/<a\b[^>]*?\bhref="([^"]*)"[^>]*>(.*?)<\/a>/gi, (_, href, label) => label ? '[' + label + '](' + href + ')' : '')
      .replace(/<\/?(?:p|h1|div)(?: align="center")?>/gi, '').replace(/<\/?(?:strong|b)>/gi, '**')
      .replace(/<br(?: clear="(?:left|right|both)")?\s*\/?>/gi, () => save('<br>'))
      .replace(/<(https?:\/\/[^<>\s]+)>/g, '[$1]($1)')
      .replace(/(!?)\[([^\]]+)\]\(([^)\s]+)(?:\s+"[^"]*")?\)/g, (_, img, label, url) => {
        const target = url.startsWith('#') ? fragment(url.slice(1)) : resolve(url, Boolean(img));
        const title = restore(escape(label.replace(/\*\*/g, '')));
        if (!target) return save(title);
        if (img) return save(`<img loading="lazy" src="${escape(target)}" alt="${escape(label)}">`);
        const external = target.startsWith('https://') ? ' target="_blank" rel="noopener noreferrer"' : '';
        return save(`<a href="${escape(target)}"${external}>${title}</a>`);
      });
    return restore(escape(value).replace(/\*\*([^*\n]+)\*\*/g, '<strong>$1</strong>')
      .replace(/~~([^~\n]+)~~/g, '<del>$1</del>').replace(/(^|[^*])\*([^*\n]+)\*/g, '$1<em>$2</em>'));
  }

  function cells(text) {
    // 只在未转义的分隔符处换列，保留缺值列和行内代码中的竖线。
    const columns = [''];
    for (const token of text.trim().replace(/^\||\|$/g, '').match(/`[^`]*`|\\\||[^|`\\]+|./g) || []) {
      if (token === '|') columns.push('');
      else columns[columns.length - 1] += token.replace(/\\\|/g, '|');
    }
    return columns.map(column => column.trim());
  }
  function table(rows) {
    const row = (line, tag) => '<tr>' + cells(line).map(cell => `<${tag}>${inline(cell)}</${tag}>`).join('') + '</tr>';
    return '<div class="guide-table" tabindex="0"><table><thead>' + row(rows[0], 'th') + '</thead><tbody>'
      + rows.slice(2).map(line => row(line, 'td')).join('') + '</tbody></table></div>';
  }

  let hasTitle = false;
  function blocks(lines, depth = 0) {
    if (depth > 10) return '<p>' + escape(lines.join(' ')) + '</p>';
    const html = [];
    let i = 0;
    const list = /^(\s*)([-+*]|\d+[.)])\s+(.+)$/;
    while (i < lines.length) {
      const line = lines[i++].trim();
      if (!line) continue;
      // 仅在代码块外跳过独立注释，保留结束标记后同一行的正文。
      if (line.startsWith('<!--')) {
        let rest = line.slice(4);
        while (!rest.includes('-->') && i < lines.length) rest = lines[i++];
        const end = rest.indexOf('-->');
        if (end >= 0 && rest.slice(end + 3).trim()) lines[--i] = rest.slice(end + 3);
        continue;
      }
      const fence = line.match(/^(`{3,}|~{3,})([\w-]*)/);
      if (fence) {
        const code = [];
        while (i < lines.length && !lines[i].trim().startsWith(fence[1])) code.push(lines[i++]);
        i++;
        html.push(`<pre><code data-language="${escape(fence[2])}">${escape(code.join('\n'))}</code></pre>`);
        continue;
      }
      const bookmark = line.match(/^<a (?:id|name)="([\w-]+)"><\/a>$/i);
      if (bookmark) {
        html.push(`<span id="${fragment(bookmark[1]).slice(1)}" tabindex="-1"></span>`);
        continue;
      }
      const heading = line.match(/^(#{1,6})\s+(.+?)\s*#*$/);
      if (heading) {
        if (heading[1] === '#' && !hasTitle && !depth) { hasTitle = true; continue; }
        const key = fragment(heading[2]).slice(1);
        const n = ids.get(key) || 0;
        ids.set(key, n + 1);
        const level = Math.max(2, heading[1].length);
        html.push(`<h${level} id="${key}${n ? '-' + n : ''}" tabindex="-1">${inline(heading[2])}</h${level}>`);
        continue;
      }
      if (/^(?:---+|\*\*\*+|___+)$/.test(line)) { html.push('<hr>'); continue; }
      if (/^<details(?: open)?>$/i.test(line)) { html.push('<details>'); continue; }
      if (line === '</details>') { html.push('</details>'); continue; }
      const summary = line.match(/^<summary>(.+)<\/summary>$/i);
      if (summary) { html.push('<summary>' + inline(summary[1]) + '</summary>'); continue; }
      if (line.startsWith('>')) {
        const quote = [line.slice(1).trimStart()];
        while (i < lines.length && /^\s*>/.test(lines[i])) quote.push(lines[i++].replace(/^\s*> ?/, ''));
        const inner = blocks(quote, depth + 1);
        if (inner) html.push('<blockquote>' + inner + '</blockquote>');
        continue;
      }
      if (line.includes('|') && /^\s*\|?\s*:?-{2,}:?\s*\|[\s|:-]+$/.test(lines[i])) {
        const rows = [line, lines[i++]];
        while (i < lines.length && lines[i].includes('|')) rows.push(lines[i++]);
        html.push(table(rows));
        continue;
      }
      const item = list.exec(line);
      if (item) {
        const type = /^\d/.test(item[2]) ? 'ol' : 'ul';
        const start = parseInt(item[2], 10);
        html.push(type === 'ol' && start > 1 ? `<ol start="${start}">` : '<' + type + '>');
        i--;
        const indent = lines[i].match(/^\s*/)[0].length;
        while (i < lines.length) {
          const match = list.exec(lines[i]);
          if (!match || match[1].length !== indent || /^\d/.test(match[2]) !== (type === 'ol')) break;
          i++;
          const nested = [];
          while (i < lines.length && lines[i].trim() && lines[i].match(/^\s*/)[0].length > indent) nested.push(lines[i++]);
          html.push('<li>' + inline(match[3]) + blocks(nested, depth + 1) + '</li>');
        }
        html.push('</' + type + '>');
        continue;
      }
      const paragraph = [line];
      while (i < lines.length && lines[i].trim() && !/^\s*(?:#{1,6}\s|>|```|~~~|<|\||---)/.test(lines[i]) && !list.test(lines[i])) {
        paragraph.push(lines[i++].trim());
      }
      const body = inline(paragraph.join(' ')).trim();
      if (body) html.push('<p>' + body + '</p>');
    }
    return html.join('\n');
  }
  return blocks(source.replace(/^\uFEFF/, '').replace(/\x00/g, '').split(/\r?\n/));
}
module.exports = { markdown, slug, escape };
