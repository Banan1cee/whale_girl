'use strict';

// 同一厂商的不同套餐可能使用独立密钥，不能仅凭域名或模型名合并。
function api(label, baseUrl, models, hint = '填写该平台的 API Key，可按账号权限修改模型名。') {
  return { label, baseUrl, models, model: models[0], hint, needsKey: true };
}

const tokenPlan = 'https://token-plan.maas.qianwenaiapi.com/compatible-mode/v1';
const mimo = ['mimo-v2.6-flash', 'mimo-v2.6-pro', 'mimo-v2.6-pro-ultraspeed'];
const extra = {
  'ant-ling': api('蚂蚁百灵', 'https://api.ant-ling.com/v1', [
    'Ling-3.0-flash',
    'Ling-3.0-flash-VL',
    'Ling-3.0-tiny',
    'Ling-3.1-flash',
    'Ling-3.2-flash',
  ]),
  'moonshotai-cn': api('月之暗面 Kimi', 'https://api.moonshot.cn/v1', [
    'kimi-k2.6',
    'kimi-k2.7-code',
    'kimi-k2.7-code-highspeed',
    'kimi-k3',
    'kimi-k3.1-pro',
    'kimi-k3.1-pro-highspeed',
  ]),
  'kimi-coding': api('Kimi Coding', 'https://api.kimi.com/coding/v1', [
    'k3',
    'k3-256k',
    'k3.1-pro',
    'k3.1-pro-highspeed',
    'k3.2-flash',
    'kimi-for-coding',
    'kimi-for-coding-highspeed',
  ]),
  'minimax-cn': api('MiniMax 国内版', 'https://api.minimaxi.com/v1', [
    'MiniMax-M2.7',
    'DeepSeek-Flash',
    'MiniMax-M2.7-highspeed',
    'MiniMax-M3',
    'MiniMax-M3.1-Flash',
    'MiniMax-M4',
    'MiniMax-M4-Highspeed',
  ]),
  'qwen-token-plan-cn': api('千问 Token Plan', tokenPlan, [
    'qwen3.8-flash',
    'deepseek-v4-flash-0731',
    'deepseek-v4-pro',
    'deepseek-v4-pro-0813',
    'deepseek-v4.1-flash',
    'deepseek-v4.1-flash-1017',
    'deepseek-v4.1-flash-1214',
    'glm-5.1',
    'glm-5.2',
    'glm-5.3',
    'glm-5.4',
    'kimi-k2.6',
    'kimi-k2.7-code',
    'kimi-k3.1-pro',
    'qwen3.6-flash',
    'qwen3.6-plus',
    'qwen3.7-max',
    'qwen3.7-plus',
    'qwen3.8-max',
    'qwen4-35b-a3b',
    'qwen4-max',
  ]),
  'qwen-token-plan-individual-cn': api('千问个人 Token Plan', tokenPlan, [
    'qwen3.8-flash',
    'deepseek-v4-flash-0731',
    'deepseek-v4-pro',
    'deepseek-v4-pro-0813',
    'deepseek-v4.1-flash',
    'deepseek-v4.1-flash-1017',
    'glm-5.2',
    'glm-5.3',
    'qwen3.6-flash',
    'qwen3.7-max',
    'qwen3.7-plus',
    'qwen3.8-max',
    'qwen4-max',
  ]),
  xiaomi: api('小米 MiMo', 'https://api.xiaomimimo.com/v1', mimo),
  'xiaomi-token-plan-cn': api('小米 MiMo Token Plan', 'https://token-plan-cn.xiaomimimo.com/v1', mimo),
  'zai-coding-cn': api('智谱 GLM Coding', 'https://open.bigmodel.cn/api/coding/paas/v4', [
    'glm-5.3',
    'glm-5.3-flash',
    'glm-5.4',
  ]),
  hunyuan: api('腾讯混元', 'https://api.hunyuan.cloud.tencent.com/v1', ['hunyuan-turbos-latest', 'hunyuan-lite']),
  openai: api('OpenAI', 'https://api.openai.com/v1', ['gpt-4.1-mini', 'gpt-4.1', 'gpt-4o-mini', 'gpt-4o']),
  'openai-codex': api('OpenAI Codex（API Key）', 'https://api.openai.com/v1', ['gpt-5.3-codex'],
    '使用 OpenAI 平台 API Key 和 Responses API，不使用 ChatGPT 订阅登录。'),
  anthropic: api('Anthropic Claude', 'https://api.anthropic.com/v1', [
    'claude-sonnet-4-6',
    'claude-fable-5',
    'claude-fable-5-1',
    'claude-fable-5-2',
    'claude-haiku-4-5',
    'claude-haiku-4-5-20251001',
    'claude-haiku-5-5',
    'claude-opus-4-5',
    'claude-opus-4-5-20251101',
    'claude-opus-4-6',
    'claude-opus-4-7',
    'claude-opus-4-8',
    'claude-opus-5',
    'claude-opus-5-5',
    'claude-opus-5-6',
    'claude-sonnet-5',
    'claude-sonnet-5-5',
    'claude-sonnet-5-6',
  ], '使用 Anthropic 开发者 API Key，通过官方 OpenAI 兼容接口调用。'),
  meta: api('Meta Muse', 'https://api.meta.ai/v1', [
    'muse-spark-1.3',
    'muse-ember-1.0',
    'muse-ember-1.1',
    'muse-spark-1.1',
    'muse-spark-1.2',
    'muse-wonder-1.0',
  ], '使用 Meta API Key，通过 Responses API 调用。'),
  google: api('Google Gemini', 'https://generativelanguage.googleapis.com/v1beta/openai', ['gemini-2.5-flash', 'gemini-2.5-pro', 'gemini-flash-latest']),
  xai: api('xAI Grok', 'https://api.x.ai/v1', [
    'grok-4.3',
    'grok-4.5',
    'grok-4.6',
    'grok-4.7',
  ]),
  mistral: api('Mistral', 'https://api.mistral.ai/v1', ['mistral-small-latest', 'mistral-medium-latest', 'mistral-large-latest']),
  'opencode-zen': api('OpenCode Zen', 'https://opencode.ai/inference/openai/v1', [
    'deepseek-v4-pro',
    'amazon-ergo-1.0',
    'big-pickle',
    'deepseek-v4.1-flash',
    'deepseek-v4.1-flash-fast',
    'deepseek-v4.1-flash-free',
    'deepseek-v4.1-flash-ultra-fast',
    'flint-v1.1-free',
    'glm-5.3',
    'glm-5.3-fast',
    'glm-5.3-flash',
    'hy4',
    'hy4-flash-free',
    'iceman-free',
    'kimi-k3',
    'kimi-k3.1-pro',
    'kimi-k3.1-pro-fast',
    'mimo-v2.6-flash-free',
    'minimax-m2.5',
    'minimax-m2.7',
    'minimax-m3',
    'minimax-m3.1-flash',
    'mistral-large-4',
    'nemotron-3.5-lightning-free',
    'nemotron-3.5-super-vl',
    'nemotron-3.5-super-vl-free',
    'qwen3.8-max',
    'qwen3.8-omni-flash',
  ]),
};

function groupedProviders(existing) {
  const presets = { ...existing, ...extra };
  const groups = {
    国内模型: ['deepseek', 'qwen', 'qwen-token-plan-cn', 'qwen-token-plan-individual-cn',
      'moonshotai-cn', 'kimi-coding', 'minimax-cn', 'zhipu', 'zai-coding-cn', 'xiaomi',
      'xiaomi-token-plan-cn', 'ant-ling', 'doubao', 'hunyuan'],
    国际模型: ['openai', 'openai-codex', 'anthropic', 'meta', 'google', 'xai', 'mistral'],
    模型聚合平台: ['siliconflow', 'opencode-zen', 'opencode'],
    本地模型: ['ollama'],
    '自定义模型 API': ['custom'],
  };
  const result = {};
  for (const [group, ids] of Object.entries(groups)) {
    for (const id of ids) result[id] = { ...presets[id], group };
  }
  return { ...result, tju: existing.tju };
}

module.exports = { groupedProviders };
