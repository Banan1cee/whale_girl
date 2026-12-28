'use strict';

const { LlmError, FRIENDLY } = require('../llm/client');
const { parseDsmlToolRequest } = require('./dsmlToolRequest');

const invalid = detail => new LlmError(FRIENDLY.default, { code: 'agent_invalid_response', detail });

function looksLikeTextToolRequest(text) {
  return /["']action["']\s*:\s*["']call_tools["']/i.test(text)
    || /["'](?:calls|tool_calls)["']\s*:\s*\[\s*\{/i.test(text)
    || /["']function_call["']\s*:\s*\{/i.test(text);
}

function hasEmbeddedToolRequest(text) {
  // 只用于拒绝混合输出，绝不从说明文字里提取并执行一段调用。
  // 普通句子里的工具名、action/calls 字段说明不构成控制信封。
  for (const match of text.matchAll(/(?:^|\n)[ \t]*(?:```(?:json)?[ \t]*\r?\n[ \t]*)?\{/gi)) {
    if (looksLikeTextToolRequest(text.slice(match.index))) return true;
  }
  return /\{\s*["'](?:action|calls|tool_calls|function_call)["']\s*:/i.test(text)
    && /["'](?:calls|tool_calls)["']\s*:\s*\[/i.test(text)
    && looksLikeTextToolRequest(text);
}

function parseTextToolRequest(text, finishReason) {
  const dsml = parseDsmlToolRequest(text, finishReason);
  if (dsml) return dsml;
  if (typeof text !== 'string') return null;
  text = text.trim();
  if (!text.startsWith('{') && !text.startsWith('```')) {
    if (hasEmbeddedToolRequest(text)) throw invalid('tool request mixed with assistant prose');
    return null;
  }
  const json = text.replace(/^```(?:json)?\s*([\s\S]*?)\s*```$/i, '$1').trim();
  let value;
  try { value = JSON.parse(json); } catch {
    if (looksLikeTextToolRequest(json)) throw invalid('invalid text tool request JSON');
    return null;
  }
  if (value?.action !== 'call_tools') {
    if (looksLikeTextToolRequest(json)) throw invalid('text tool request missing its action');
    return null;
  }
  if (finishReason === 'length' || !Array.isArray(value.calls) || !value.calls.length
    || Object.keys(value).some(key => !['action', 'calls'].includes(key))) {
    throw invalid('incomplete or malformed text tool request');
  }
  if (value.calls.some(call => !call || typeof call !== 'object' || Array.isArray(call)
    || Object.keys(call).some(key => !['name', 'arguments'].includes(key)))) {
    throw new LlmError(FRIENDLY.default, { code: 'agent_invalid_call', detail: 'malformed text tool call' });
  }
  return value.calls;
}

module.exports = { parseTextToolRequest };
