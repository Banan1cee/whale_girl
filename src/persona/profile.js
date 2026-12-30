'use strict';

const { DEFAULT_CONFIG } = require('../infra/config');

// 持久化、接口校验和提示词只共享数据定义，不互相调用，避免保存时触发构造副作用。
const IDENTITY_FIELDS = Object.freeze({
  name: { max: 40, fallback: '鲸鲸' },
  job: { max: 80 },
  appearance: { max: 400 },
  personality: { max: 500 },
  background: { max: 500 },
});

function identityPatch(body = {}) {
  const patch = {};
  for (const [key, spec] of Object.entries(IDENTITY_FIELDS)) {
    if (body[key] === undefined) continue;
    const value = String(body[key] == null ? '' : body[key]).trim().slice(0, spec.max);
    patch[key] = value || spec.fallback || '';
  }
  if (body.age !== undefined) patch.age = Math.max(1, Math.min(120, Number(body.age) || 23));
  if (body.customPrompt !== undefined) patch.customPrompt = String(body.customPrompt ?? '').trim();
  return patch;
}

// 这里仅渲染系统提示。合并后的配置没有逐字段来源，不能把随配置带入的
// 通用描述当成新角色的硬要求，也不能因字段留空而重新填入默认经历。
function roleBlock(persona = {}, maxChars = Infinity) {
  const custom = String(persona.customPrompt || '').trim();
  const fields = [`你现在的名字是「${persona.name || '鲸鲸'}」。`];
  if (persona.age) fields.push(`年龄：${persona.age} 岁`);
  const defaults = [];
  for (const [key, label] of Object.entries({ job: '职业', appearance: '外观', personality: '性格', background: '背景' })) {
    const value = String(persona[key] || '').trim();
    if (!value) continue;
    const target = custom && value === DEFAULT_CONFIG.persona[key] ? defaults : fields;
    target.push(`${label}：${value}`);
  }
  const identity = [
    [custom ? '【当前基础人设】以下字段与正文冲突时以这些字段为准。' : '【当前人设】', ...fields].join('\n'),
    defaults.length && ['【默认补充】仅在符合当前角色且正文未设定时参考。', ...defaults].join('\n'),
  ].filter(Boolean).join('\n\n');
  // 受限的评论通道先给当前身份留出空间。普通聊天始终使用完整正文。
  if (identity.length >= maxChars) return identity.slice(0, maxChars).replace(/[\uD800-\uDBFF]$/, '');
  const body = custom.slice(0, Math.max(0, maxChars - identity.length - 2)).replace(/[\uD800-\uDBFF]$/, '');
  return [body, identity].filter(Boolean).join('\n\n');
}

module.exports = { IDENTITY_FIELDS, identityPatch, roleBlock };
