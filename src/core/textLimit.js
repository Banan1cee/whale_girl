'use strict';

const graphemes = new Intl.Segmenter('zh', { granularity: 'grapheme' });

// 字数按码点计算，切口则要避开组合字符。省略号也占一个字。
function limitText(text, maxChars) {
  if (text.length <= maxChars || Array.from(text).length <= maxChars) return text;
  let remaining = maxChars - 1;
  let end = 0;
  for (const { segment } of graphemes.segment(text)) {
    remaining -= Array.from(segment).length;
    if (remaining < 0) break;
    end += segment.length;
  }
  return text.slice(0, end).trimEnd() + '…';
}

module.exports = { limitText };
