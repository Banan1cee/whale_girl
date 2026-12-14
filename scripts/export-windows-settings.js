#!/usr/bin/env node
'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

const { FIELDS } = require('../src/infra/configSchema');
const ROOT = path.resolve(__dirname, '..');
const SETTINGS_SOURCE = 'launcher/Views/SettingsPage.xaml.cs';
const APPEARANCE_SOURCE = 'launcher/Appearance.cs';
const CONFIG_SAVER_SOURCE = 'launcher/ConfigSaver.cs';
const CONFIG_ROUTE_SOURCE = 'src/http/routes/config.js';
const SETTINGS_ROUTE_SOURCE = 'src/http/routes/settings.js';
const SETTINGS_SERVICE_SOURCE = 'src/services/settings.js';
const RESOURCE_FILE = 'launcher_flutter/assets/config/windows-settings.json';

const EXPECTED = Object.freeze({
  fieldSpec: 48,
  staticFieldSpec: 33,
  dynamicFieldSpec: 15,
});

const SECRET_CONFIG_PATHS = new Set([
  'admin.spell',
  'deepseek.apiKey',
  'vision.apiKey',
  'voice.apiKey',
  'websearch.deepseek.apiKey',
  'websearch.zhihu.accessSecret',
]);

const STATIC_TITLE_TO_GROUP = Object.freeze({
  '群聊': 'advanced.group',
  '微信 · 数据与管道': 'advanced.wechat',
  '联网与链接': 'advanced.web-links',
  '对话与维护': 'advanced.conversation',
  '高级': 'advanced.runtime',
});

const DYNAMIC_FIELD_GROUP = Object.freeze({
  'admin.minutes': 'admin',
  'deepseek.temperature': 'api.chat',
  'deepseek.maxTokens': 'api.chat',
  'deepseek.frequencyPenalty': 'api.chat',
  'deepseek.presencePenalty': 'api.chat',
  'deepseek.timeoutMs': 'api.chat',
  'vision.timeoutMs': 'api.vision',
  'voice.apiKey': 'api.voice',
  'voice.baseUrl': 'api.voice',
  'voice.model': 'api.voice',
  'voice.timeoutMs': 'api.voice',
  'voice.maxSeconds': 'api.voice',
  'websearch.deepseek.apiKey': 'api.search',
  'websearch.zhihu.accessSecret': 'api.search',
  'websearch.zhihu.dailyLimit': 'api.search',
});

const GROUP_ORDER = Object.freeze([
  'api.chat',
  'api.vision',
  'api.voice',
  'api.search',
  'admin',
  'advanced.group',
  'advanced.wechat',
  'advanced.web-links',
  'advanced.conversation',
  'advanced.runtime',
  'appearance',
]);

const GROUP_META = Object.freeze({
  'api.chat': {
    section: 'api',
    title: '聊天（文本）',
    note: '',
    layout: 'tab',
    saveMode: 'mixed: /api/settings for model identity, /api/config for sampling',
  },
  'api.vision': {
    section: 'api',
    title: '看图（视觉）',
    note: '自动跟随聊天模型；也可手动选择预设视觉服务商，或填写自定义接口。',
    layout: 'tab',
    saveMode: 'mixed: /api/settings for vision identity, /api/config for timeout',
  },
  'api.voice': {
    section: 'api',
    title: '语音（识别）',
    note: '接收微信语音并识别成文字；关闭后不下载、不请求，并删除专用语音 Key。',
    layout: 'tab',
    saveMode: 'per-field /api/config and clear-secrets',
  },
  'api.search': {
    section: 'api',
    title: '搜索',
    note: '搜索 API 总开关；关闭会清空服务商列表并删除搜索 Key。',
    layout: 'tab',
    saveMode: 'per-field /api/config and clear-secrets',
  },
  admin: {
    section: 'admin-spell',
    title: '管理员魔咒',
    note: '主人在微信私聊发魔咒后，可在同一私聊发送管理命令；默认有效 30 分钟。',
    layout: 'section',
    saveMode: 'per-field /api/config',
  },
  'advanced.group': {
    section: 'advanced',
    title: '群聊',
    note: '',
    layout: 'advanced-tab',
    saveMode: 'per-field /api/config',
  },
  'advanced.wechat': {
    section: 'advanced',
    title: '微信 · 数据与管道',
    note: '',
    layout: 'advanced-tab',
    saveMode: 'per-field /api/config',
  },
  'advanced.web-links': {
    section: 'advanced',
    title: '联网与链接',
    note: '',
    layout: 'advanced-tab',
    saveMode: 'per-field /api/config',
  },
  'advanced.conversation': {
    section: 'advanced',
    title: '对话与维护',
    note: '实现与维护选项，不属于角色性格。按需展开调整；原有配置保持，保存后按各项说明生效。',
    layout: 'advanced-tab',
    saveMode: 'per-field /api/config',
  },
  'advanced.runtime': {
    section: 'advanced',
    title: '高级',
    note: '改完要重启的项都在这里（对话预算和时区例外，改完立刻生效）。',
    layout: 'advanced-tab',
    saveMode: 'per-field /api/config',
  },
  appearance: {
    section: 'appearance',
    title: '外观',
    note: '只影响启动器界面，不写 config.json，也不影响人设和聊天。',
    layout: 'section',
    saveMode: 'local data/launcher-ui.json',
  },
});

const FIELD_ORDER = Object.freeze({
  'api.chat': [
    'provider',
    'baseUrl',
    'model',
    'apiKey',
    'deepseek.temperature',
    'deepseek.maxTokens',
    'deepseek.frequencyPenalty',
    'deepseek.presencePenalty',
    'deepseek.timeoutMs',
    'thinking',
  ],
  'api.vision': [
    'visionProvider',
    'visionBaseUrl',
    'visionModel',
    'vision.timeoutMs',
    'visionApiKey',
  ],
  'api.voice': [
    'voice.enabled',
    'voice.provider',
    'voice.apiKey',
    'voice.baseUrl',
    'voice.model',
    'voice.timeoutMs',
    'voice.maxSeconds',
  ],
  'api.search': [
    'websearch.api.enabled',
    'websearch.api.followChat',
    'websearch.api.providers',
    'websearch.deepseek.apiKey',
    'websearch.zhihu.accessSecret',
    'websearch.zhihu.dailyLimit',
  ],
  admin: ['admin.spell', 'admin.minutes'],
  'advanced.group': [
    'group.requireAt',
    'group.freeChat',
    'group.freeChatChance',
    'group.cooldownSec',
    'group.maxRepliesPerMinute',
    'group.masterAlwaysReply',
    'group.engagedMinutes',
    'group.silentMinutes',
    'chat.messageSettleMs',
    'chat.groupMaxBatchWaitMs',
  ],
  appearance: [
    'theme',
    'backdrop',
    'backdropFit',
    'backdropBlur',
    'backdropOpacity',
    'surfaceOpacity',
    'monet',
    'accentColor',
    'tintColor',
    'textColor',
    'textHalo',
  ],
});

function readSource(relativePath) {
  return fs.readFileSync(path.join(ROOT, relativePath), 'utf8').replace(/\r\n/g, '\n');
}

function sha256(value) {
  return crypto.createHash('sha256').update(value).digest('hex');
}

function countNewlines(value) {
  let count = 0;
  for (const ch of value) if (ch === '\n') count += 1;
  return count;
}

/**
 * Small C# lexer for object initializers. It intentionally understands only the
 * lexical forms used by SettingsPage.xaml.cs, but it handles comments, escaped
 * strings and verbatim strings so braces inside text cannot corrupt the parse.
 */
function lexCSharp(source) {
  const tokens = [];
  let index = 0;
  let line = 1;

  const push = (kind, value, start) => {
    tokens.push({ kind, value, start, end: index, line });
  };
  const advance = (length) => {
    const end = index + length;
    while (index < end) {
      if (source[index] === '\n') line += 1;
      index += 1;
    }
  };

  while (index < source.length) {
    const ch = source[index];
    const next = source[index + 1];

    if (/\s/.test(ch)) {
      advance(1);
      continue;
    }
    if (ch === '/' && next === '/') {
      const end = source.indexOf('\n', index);
      advance((end === -1 ? source.length : end) - index);
      continue;
    }
    if (ch === '/' && next === '*') {
      const end = source.indexOf('*/', index + 2);
      if (end === -1) throw new Error('C# source has an unterminated block comment');
      advance(end + 2 - index);
      continue;
    }

    const start = index;
    const verbatim = ch === '@' && next === '"';
    const interpolatedVerbatim = ch === '$' && next === '@' && source[index + 2] === '"';
    const interpolated = ch === '$' && next === '"';
    if (verbatim || interpolatedVerbatim || interpolated) {
      const prefix = interpolatedVerbatim ? 3 : 2;
      advance(prefix);
      if (verbatim || interpolatedVerbatim) {
        while (index < source.length) {
          if (source[index] === '"' && source[index + 1] === '"') {
            advance(2);
            continue;
          }
          if (source[index] === '"') {
            advance(1);
            break;
          }
          advance(1);
        }
      } else {
        while (index < source.length) {
          if (source[index] === '\\') {
            advance(Math.min(2, source.length - index));
            continue;
          }
          if (source[index] === '"') {
            advance(1);
            break;
          }
          advance(1);
        }
      }
      const raw = source.slice(start + prefix, index - 1);
      let value;
      if (verbatim || interpolatedVerbatim) value = raw.replace(/""/g, '"');
      else value = decodeCSharpEscapes(raw);
      tokens.push({
        kind: interpolated || interpolatedVerbatim ? 'interpolated-string' : 'string',
        value,
        start,
        end: index,
        line: tokenLineAt(source, start),
      });
      continue;
    }
    if (ch === '"') {
      advance(1);
      while (index < source.length) {
        if (source[index] === '\\') {
          advance(Math.min(2, source.length - index));
          continue;
        }
        if (source[index] === '"') {
          advance(1);
          break;
        }
        advance(1);
      }
      const raw = source.slice(start + 1, index - 1);
      tokens.push({ kind: 'string', value: decodeCSharpEscapes(raw), start, end: index, line: tokenLineAt(source, start) });
      continue;
    }
    if (ch === '\'') {
      advance(1);
      while (index < source.length) {
        if (source[index] === '\\') {
          advance(Math.min(2, source.length - index));
          continue;
        }
        if (source[index] === '\'') {
          advance(1);
          break;
        }
        advance(1);
      }
      continue;
    }
    if (/[0-9]/.test(ch)) {
      advance(1);
      while (index < source.length && /[0-9A-Fa-fxX._eE+-]/.test(source[index])) advance(1);
      tokens.push({ kind: 'number', value: source.slice(start, index), start, end: index, line: tokenLineAt(source, start) });
      continue;
    }
    if (/[A-Za-z_]/.test(ch)) {
      advance(1);
      while (index < source.length && /[A-Za-z0-9_]/.test(source[index])) advance(1);
      tokens.push({ kind: 'ident', value: source.slice(start, index), start, end: index, line: tokenLineAt(source, start) });
      continue;
    }

    if ((ch === '=' && next === '>') || (ch === '=' && next === '=') || (ch === '!' && next === '=')) {
      advance(2);
      push('punct', source.slice(start, index), start);
      continue;
    }
    advance(1);
    push('punct', ch, start);
  }

  return tokens;
}

function tokenLineAt(source, position) {
  let line = 1;
  for (let index = 0; index < position; index += 1) {
    if (source[index] === '\n') line += 1;
  }
  return line;
}

function decodeCSharpEscapes(raw) {
  return raw.replace(/\\(u[0-9A-Fa-f]{4}|.)/g, (_, escape) => {
    if (escape.startsWith('u')) return String.fromCharCode(Number.parseInt(escape.slice(1), 16));
    return ({ n: '\n', r: '\r', t: '\t', '0': '\0', '\\': '\\', '"': '"', '\'': '\'' })[escape] ?? escape;
  });
}

function tokenText(tokens) {
  return tokens.map((token) => token.value).join('');
}

function matchingToken(tokens, openIndex) {
  const pairs = { '{': '}', '(': ')', '[': ']' };
  const open = tokens[openIndex].value;
  const close = pairs[open];
  if (!close) throw new Error(`Token ${openIndex} is not an opening delimiter`);
  let depth = 1;
  for (let index = openIndex + 1; index < tokens.length; index += 1) {
    if (tokens[index].value === open) depth += 1;
    else if (tokens[index].value === close) depth -= 1;
    if (depth === 0) return index;
  }
  throw new Error(`Unclosed ${open} near line ${tokens[openIndex].line}`);
}

function splitInitializerAssignments(tokens, openIndex, closeIndex) {
  const assignments = [];
  let index = openIndex + 1;
  while (index < closeIndex) {
    if (tokens[index].value === ',') {
      index += 1;
      continue;
    }
    if (tokens[index].kind !== 'ident') {
      throw new Error(`Expected property name at line ${tokens[index].line}, got ${tokens[index].value}`);
    }
    const name = tokens[index].value;
    index += 1;
    if (tokens[index]?.value !== '=') {
      throw new Error(`Expected '=' after ${name} at line ${tokens[index - 1].line}`);
    }
    index += 1;
    const valueStart = index;
    let cursorDepth = 0;
    while (index < closeIndex) {
      const value = tokens[index].value;
      if (value === '{' || value === '(' || value === '[') cursorDepth += 1;
      else if (value === '}' || value === ')' || value === ']') cursorDepth -= 1;
      if (value === ',' && cursorDepth === 0) break;
      index += 1;
    }
    if (cursorDepth !== 0) throw new Error(`Unbalanced initializer value for ${name}`);
    assignments.push({ name, tokens: tokens.slice(valueStart, index) });
    if (tokens[index]?.value === ',') index += 1;
  }
  return assignments;
}

function parseLiteral(tokens, context) {
  if (tokens.length === 1 && tokens[0].kind === 'string') return tokens[0].value;
  if (tokens.length === 1 && tokens[0].value === 'null') return null;
  if (tokens.length === 1 && tokens[0].value === 'true') return true;
  if (tokens.length === 1 && tokens[0].value === 'false') return false;
  if (tokens.length === 1 && tokens[0].kind === 'number') return parseNumber(tokens[0].value, context);
  if (tokens.length === 2 && (tokens[0].value === '-' || tokens[0].value === '+') && tokens[1].kind === 'number') {
    const value = parseNumber(tokens[1].value, context);
    return tokens[0].value === '-' ? -value : value;
  }
  return undefined;
}

function parseNumber(raw, context) {
  const normalized = raw.replace(/[fFdDmMlLuU]+$/g, '');
  const value = Number(normalized);
  if (!Number.isFinite(value)) throw new Error(`Invalid number '${raw}' in ${context}`);
  return value;
}

function parseStringArray(tokens, context) {
  if (tokens.length < 5) throw new Error(`Invalid array initializer in ${context}`);
  const compact = tokens.map((token) => token.value).join('');
  if (!compact.startsWith('new[]{') || !compact.endsWith('}')) {
    throw new Error(`Unsupported array initializer in ${context}`);
  }
  const open = tokens.findIndex((token) => token.value === '{');
  const values = [];
  let index = open + 1;
  while (index < tokens.length - 1) {
    if (tokens[index].value === ',') {
      index += 1;
      continue;
    }
    if (tokens[index].kind !== 'string') {
      throw new Error(`Only string arrays are supported in ${context}`);
    }
    values.push(tokens[index].value);
    index += 1;
  }
  return values;
}

function parseInitializerValue(tokens, context) {
  const literal = parseLiteral(tokens, context);
  if (literal !== undefined) return literal;
  const compact = tokens.map((token) => token.value).join('');
  if (compact.startsWith('new[]{')) return parseStringArray(tokens, context);
  throw new Error(`Unsupported initializer value in ${context}: ${compact.slice(0, 120)}`);
}

function parseFieldSpecAt(tokens, newIndex, scope) {
  if (tokens[newIndex + 1]?.value !== 'FieldSpec' || tokens[newIndex + 2]?.value !== '{') {
    throw new Error(`Expected FieldSpec initializer at token ${newIndex}`);
  }
  const openIndex = newIndex + 2;
  const closeIndex = matchingToken(tokens, openIndex);
  const assignments = Object.fromEntries(
    splitInitializerAssignments(tokens, openIndex, closeIndex)
      .map(({ name, tokens: valueTokens }) => [
        name,
        parseInitializerValue(valueTokens, `FieldSpec.${name}`),
      ])
  );
  if (typeof assignments.Path !== 'string' || !assignments.Path) {
    throw new Error(`FieldSpec at line ${tokens[newIndex].line} has no Path`);
  }
  if (typeof assignments.Label !== 'string' || !assignments.Label) {
    throw new Error(`FieldSpec ${assignments.Path} has no Label`);
  }
  return {
    path: assignments.Path,
    label: assignments.Label,
    kind: assignments.Kind ?? 'text',
    hint: assignments.Hint ?? '',
    min: assignments.Min ?? null,
    max: assignments.Max ?? null,
    inputMin: assignments.InputMin ?? null,
    inputMax: assignments.InputMax ?? null,
    options: assignments.Options ?? [],
    isInteger: assignments.IsInt ?? true,
    unit: assignments.Unit ?? '',
    line: tokens[newIndex].line,
    tokenIndex: newIndex,
    endTokenIndex: closeIndex,
    scope,
  };
}

function findSpecsRange(tokens) {
  for (let specsIndex = 0; specsIndex < tokens.length; specsIndex += 1) {
    if (tokens[specsIndex].value !== 'Specs' || tokens[specsIndex + 1]?.value !== '(') continue;
    const argsClose = matchingToken(tokens, specsIndex + 1);
    let arrow = argsClose + 1;
    while (tokens[arrow] && tokens[arrow].value !== '=>' && tokens[arrow].value !== ';') arrow += 1;
    if (tokens[arrow]?.value !== '=>') continue;
    let depth = 0;
    for (let index = arrow + 1; index < tokens.length; index += 1) {
      if (['{', '(', '['].includes(tokens[index].value)) depth += 1;
      else if (['}', ')', ']'].includes(tokens[index].value)) depth -= 1;
      else if (tokens[index].value === ';' && depth === 0) {
        return { start: arrow + 1, end: index };
      }
    }
  }
  throw new Error('SettingsPage.Specs() expression body was not found');
}

function parseStaticSections(tokens, specsRange, fieldSpecs) {
  const sections = [];
  for (let index = specsRange.start; index < specsRange.end; index += 1) {
    if (tokens[index].value !== 'new' || tokens[index + 1]?.value !== 'SectionSpec' || tokens[index + 2]?.value !== '{') continue;
    const openIndex = index + 2;
    const closeIndex = matchingToken(tokens, openIndex);
    const assignments = splitInitializerAssignments(tokens, openIndex, closeIndex);
    const titleAssignment = assignments.find((assignment) => assignment.name === 'Title');
    const noteAssignment = assignments.find((assignment) => assignment.name === 'Note');
    const title = titleAssignment ? parseInitializerValue(titleAssignment.tokens, 'SectionSpec.Title') : '';
    const note = noteAssignment ? parseInitializerValue(noteAssignment.tokens, 'SectionSpec.Note') : '';
    const fields = fieldSpecs.filter((field) => field.tokenIndex > openIndex && field.tokenIndex < closeIndex);
    if (!title || fields.length === 0) throw new Error(`Incomplete SectionSpec at line ${tokens[index].line}`);
    sections.push({ title, note, openIndex, closeIndex, fields });
  }
  return sections;
}

function parseFieldSpecs(source) {
  const tokens = lexCSharp(source);
  const specsRange = findSpecsRange(tokens);
  const specs = [];
  for (let index = 0; index < tokens.length; index += 1) {
    if (tokens[index].value !== 'new' || tokens[index + 1]?.value !== 'FieldSpec') continue;
    const scope = index > specsRange.start && index < specsRange.end ? 'static' : 'dynamic';
    specs.push(parseFieldSpecAt(tokens, index, scope));
    index = matchingToken(tokens, index + 2);
  }
  return { tokens, specsRange, specs };
}

function optionObjects(values, labels = {}) {
  return values.map((value) => ({ value, label: labels[value] ?? value }));
}

function normalizedStep(field) {
  if (field.kind === 'slider' || field.kind === 'sliderInput') return field.kind === 'sliderInput' ? 100 : 1;
  if (field.kind === 'num') return field.isInteger ? 1 : null;
  return null;
}

function finiteOrNull(value) {
  return Number.isFinite(value) ? value : null;
}

function configInterface(fieldPath) {
  const result = {
    kind: 'config-patch',
    method: 'POST',
    endpoint: '/api/config',
    path: fieldPath,
    requestPath: `patch.${fieldPath}`,
    readPath: `config.${fieldPath}`,
  };
  if (SECRET_CONFIG_PATHS.has(fieldPath)) {
    result.clear = {
      method: 'POST',
      endpoint: '/api/config/clear-secrets',
      requestPath: 'paths[]',
    };
  }
  return result;
}

function settingsInterface(fieldPath, readPath, options = {}) {
  return {
    kind: 'settings',
    method: 'POST',
    endpoint: '/api/settings',
    path: fieldPath,
    requestPath: fieldPath,
    readPath: readPath ?? fieldPath,
    blankMeansUnchanged: options.secret === true,
    statusProjection: options.statusProjection === true,
  };
}

function launcherInterface(fieldPath) {
  return {
    kind: 'launcher-json',
    file: 'data/launcher-ui.json',
    path: fieldPath,
    requestPath: fieldPath,
    readPath: fieldPath,
  };
}

function adminSpellInterface() {
  const result = configInterface('admin.spell');
  result.clear = {
    method: 'POST',
    endpoint: '/api/config',
    requestPath: 'patch.admin.spell',
    value: '',
  };
  return result;
}

function sourceRef(file, line, anchor, kind) {
  return { kind, file, line, anchor };
}

function manualField(definition) {
  const numericKind = ['num', 'slider', 'sliderInput', 'selectnum'].includes(definition.kind);
  const inferredValueType = definition.kind === 'bool' ? 'boolean'
    : numericKind ? 'number'
      : definition.kind === 'multiselect' ? 'array'
        : 'string';
  return {
    path: definition.path,
    label: definition.label,
    kind: definition.kind,
    hint: definition.hint ?? '',
    min: definition.min ?? null,
    max: definition.max ?? null,
    step: definition.step ?? null,
    options: definition.options ?? [],
    unit: definition.unit ?? '',
    isInteger: definition.isInteger ?? numericKind,
    inputMin: definition.inputMin ?? null,
    inputMax: definition.inputMax ?? null,
    optionsSource: definition.optionsSource ?? null,
    editable: definition.editable ?? false,
    multiple: definition.multiple ?? false,
    valueType: definition.valueType ?? inferredValueType,
    visibleWhen: definition.visibleWhen ?? null,
    interface: definition.interface,
    source: definition.source,
    fieldSpecBacked: false,
    group: definition.group,
  };
}

function dynamicFields() {
  return [
    manualField({
      group: 'api.chat',
      path: 'provider',
      label: '模型服务',
      kind: 'select',
      hint: '',
      optionsSource: '/api/settings.providers',
      interface: settingsInterface('provider', 'provider'),
      source: sourceRef(SETTINGS_SOURCE, 2146, 'Row("模型服务"', 'dynamic-ui'),
    }),
    manualField({
      group: 'api.chat',
      path: 'baseUrl',
      label: '接口地址',
      kind: 'text',
      hint: '',
      interface: settingsInterface('baseUrl', 'baseUrl'),
      source: sourceRef(SETTINGS_SOURCE, 2147, 'Row("接口地址"', 'dynamic-ui'),
    }),
    manualField({
      group: 'api.chat',
      path: 'model',
      label: '模型名',
      kind: 'select',
      hint: '点下拉直接选；没有的型号也可以自己输入',
      optionsSource: '/api/settings.providers.<provider>.models',
      editable: true,
      interface: settingsInterface('model', 'model'),
      source: sourceRef(SETTINGS_SOURCE, 2148, 'Row("模型名"', 'dynamic-ui'),
    }),
    manualField({
      group: 'api.chat',
      path: 'apiKey',
      label: 'API Key',
      kind: 'secret',
      hint: '留空表示不改；已保存的 Key 以首尾各两位显示',
      interface: settingsInterface('apiKey', 'keyMasked', { secret: true, statusProjection: true }),
      source: sourceRef(SETTINGS_SOURCE, 2149, 'Row("API Key"', 'dynamic-ui'),
    }),
    manualField({
      group: 'api.chat',
      path: 'thinking',
      label: '深度思考',
      kind: 'bool',
      hint: '打开后会先想再答：更慢、更贵（思考 token 计入输出预算）',
      interface: settingsInterface('thinking', 'thinking'),
      source: sourceRef(SETTINGS_SOURCE, 2180, '"深度思考"', 'dynamic-ui'),
    }),

    manualField({
      group: 'api.vision',
      path: 'visionProvider',
      label: '服务商',
      kind: 'select',
      hint: '自动跟随 = 用聊天模型同一家的看图模型和 Key；自定义 = 地址和模型都自己填',
      optionsSource: '/api/settings.providers where visionModels is non-empty; plus "" (auto) and custom',
      interface: settingsInterface('visionProvider', 'vision.provider', { statusProjection: true }),
      source: sourceRef(SETTINGS_SOURCE, 2321, 'var visionProviderRow', 'dynamic-ui'),
    }),
    manualField({
      group: 'api.vision',
      path: 'visionBaseUrl',
      label: '接口地址',
      kind: 'text',
      hint: '自定义接口就填这里（例如 https://api.example.com/v1）；和聊天一样时直接复用聊天那把 Key',
      visibleWhen: { field: 'visionProvider', equals: 'custom' },
      interface: settingsInterface('visionBaseUrl', 'vision.baseUrl', { statusProjection: true }),
      source: sourceRef(SETTINGS_SOURCE, 2323, 'visionUrlRow', 'dynamic-ui'),
    }),
    manualField({
      group: 'api.vision',
      path: 'visionModel',
      label: '模型',
      kind: 'select',
      hint: '',
      optionsSource: '/api/settings.providers.<visionProvider>.models and .visionModels',
      editable: true,
      visibleWhen: { field: 'visionProvider', notEquals: '' },
      interface: settingsInterface('visionModel', 'vision.model', { statusProjection: true }),
      source: sourceRef(SETTINGS_SOURCE, 2322, 'visionModelRow', 'dynamic-ui'),
    }),
    manualField({
      group: 'api.vision',
      path: 'visionApiKey',
      label: '看图 Key',
      kind: 'secret',
      hint: '留空表示不改；和聊天同一地址会自动复用聊天 Key；本机 / 内网服务可以留空',
      visibleWhen: { field: 'visionProvider', notEquals: '' },
      interface: settingsInterface('visionApiKey', 'vision.keyMasked', { secret: true, statusProjection: true }),
      source: sourceRef(SETTINGS_SOURCE, 2325, 'visionKeyRow', 'dynamic-ui'),
    }),

    manualField({
      group: 'api.voice',
      path: 'voice.enabled',
      label: '启用语音识别',
      kind: 'bool',
      hint: '关闭后不下载语音、不请求 ASR，并删除专用语音 Key；不会删除聊天 Key。',
      interface: configInterface('voice.enabled'),
      source: sourceRef(SETTINGS_SOURCE, 2469, 'Row("启用语音识别"', 'dynamic-ui'),
    }),
    manualField({
      group: 'api.voice',
      path: 'voice.provider',
      label: '语音服务',
      kind: 'select',
      hint: '',
      options: optionObjects(['follow', 'auto', 'deepseek', 'dashscope', 'custom'], {
        follow: '跟随主模型（默认，共用聊天 Key）',
        auto: '自动（按接口地址判断）',
        deepseek: 'DeepSeek 语音识别',
        dashscope: '阿里云百炼 qwen3-asr-flash',
        custom: '自定义接口',
      }),
      interface: configInterface('voice.provider'),
      source: sourceRef(SETTINGS_SOURCE, 2476, 'var voiceProviderChoices', 'dynamic-ui'),
    }),

    manualField({
      group: 'api.search',
      path: 'websearch.api.enabled',
      label: '启用搜索 API',
      kind: 'bool',
      hint: '关闭时不调用任何第三方搜索 API，并清空已添加的 API、删除已保存的搜索 Key。开启后先走 API，失败或没有结果再回退本地 Bing/360。',
      interface: configInterface('websearch.api.enabled'),
      source: sourceRef(SETTINGS_SOURCE, 2555, 'Row("启用搜索 API"', 'dynamic-ui'),
    }),
    manualField({
      group: 'api.search',
      path: 'websearch.api.followChat',
      label: '跟随主模型',
      kind: 'bool',
      hint: '默认沿用聊天 Key；DeepSeek / 千问官方接口自动适配，失败回退本地搜索。',
      interface: configInterface('websearch.api.followChat'),
      source: sourceRef(SETTINGS_SOURCE, 2562, 'Row("跟随主模型"', 'dynamic-ui'),
    }),
    manualField({
      group: 'api.search',
      path: 'websearch.api.providers',
      label: '搜索 API 列表',
      kind: 'multiselect',
      hint: 'Win 界面一次显示一个已选服务商；新增或移除都会写回整个数组。',
      options: optionObjects(['deepseek', 'zhihu'], {
        deepseek: 'DeepSeek 搜索',
        zhihu: '知乎搜索',
      }),
      multiple: true,
      valueType: 'array',
      interface: configInterface('websearch.api.providers'),
      source: sourceRef(SETTINGS_SOURCE, 2580, 'var apiChoices', 'dynamic-ui'),
    }),

    manualField({
      group: 'admin',
      path: 'admin.spell',
      label: '管理员口令',
      kind: 'secret',
      hint: '设置后只显示是否已设置。',
      interface: adminSpellInterface(),
      source: sourceRef(SETTINGS_SOURCE, 208, 'var password', 'dynamic-ui'),
    }),

    manualField({
      group: 'advanced.group',
      path: 'group.requireAt',
      label: '被点名时回复',
      kind: 'bool',
      hint: '群聊回复方式控件总是把这一项写成 true；允许偶尔插话由 group.freeChat 控制。',
      editable: false,
      visibleWhen: { managedBy: 'group.replyMode' },
      interface: configInterface('group.requireAt'),
      source: sourceRef(SETTINGS_SOURCE, 359, '["group.requireAt"]', 'dynamic-ui'),
    }),
    manualField({
      group: 'advanced.group',
      path: 'group.freeChat',
      label: '允许偶尔插话',
      kind: 'bool',
      hint: '群聊回复方式选择「允许偶尔插话」时写 true。',
      editable: false,
      visibleWhen: { managedBy: 'group.replyMode' },
      interface: configInterface('group.freeChat'),
      source: sourceRef(SETTINGS_SOURCE, 360, '["group.freeChat"]', 'dynamic-ui'),
    }),

    manualField({
      group: 'appearance',
      path: 'theme',
      label: '主题',
      kind: 'select',
      hint: '顶栏右上角的太阳 / 月亮也能快速切换',
      options: optionObjects(['dark', 'light'], { dark: '深色模式', light: '浅色模式' }),
      interface: launcherInterface('theme'),
      source: sourceRef(APPEARANCE_SOURCE, 276, 'theme = Theme', 'dynamic-ui'),
    }),
    manualField({
      group: 'appearance',
      path: 'backdrop',
      label: '背景图片',
      kind: 'file',
      hint: '支持 JPG / PNG / BMP。有图时顶栏、导航和卡片都会透出背景。',
      interface: launcherInterface('backdrop'),
      source: sourceRef(APPEARANCE_SOURCE, 277, 'backdrop = Backdrop', 'dynamic-ui'),
    }),
    manualField({
      group: 'appearance',
      path: 'backdropFit',
      label: '背景填充',
      kind: 'select',
      hint: '等比裁剪会裁掉多余边缘；拉伸会让画面变形；等比完整会在空出来的地方露出主题底色。',
      options: optionObjects(['fill', 'stretch', 'uniform'], {
        fill: '等比裁剪（铺满）',
        stretch: '拉伸铺满',
        uniform: '等比完整（留边）',
      }),
      interface: launcherInterface('backdropFit'),
      source: sourceRef(APPEARANCE_SOURCE, 281, 'backdropFit = BackdropFit', 'dynamic-ui'),
    }),
    manualField({
      group: 'appearance',
      path: 'backdropBlur',
      label: '背景模糊',
      kind: 'slider',
      hint: '0 = 清晰，60 = 最柔；只模糊背景图，文字和卡片保持锐利。',
      min: 0,
      max: 60,
      step: 1,
      unit: ' px',
      interface: launcherInterface('backdropBlur'),
      source: sourceRef(APPEARANCE_SOURCE, 278, 'backdropBlur = BackdropBlur', 'dynamic-ui'),
    }),
    manualField({
      group: 'appearance',
      path: 'backdropOpacity',
      label: '背景透明度',
      kind: 'slider',
      hint: '0% = 图片完全不透明，100% = 只看主题底色。图片越透明，底下的主题色越多。',
      min: 0,
      max: 100,
      step: 1,
      unit: '%',
      visibleWhen: {
        transform: 'storageOpacity = 1 - uiPercent / 100',
        storageMin: 0,
        storageMax: 1,
      },
      interface: launcherInterface('backdropOpacity'),
      source: sourceRef(APPEARANCE_SOURCE, 279, 'backdropOpacity = BackdropOpacity', 'dynamic-ui'),
    }),
    manualField({
      group: 'appearance',
      path: 'surfaceOpacity',
      label: '面板不透明度',
      kind: 'slider',
      hint: '0% = 文字框完全透明，只留描边；100% = 更实的玻璃。',
      min: 0,
      max: 100,
      step: 1,
      unit: '%',
      visibleWhen: {
        transform: 'storageOpacity = uiPercent / 100',
        storageMin: 0,
        storageMax: 1,
      },
      interface: launcherInterface('surfaceOpacity'),
      source: sourceRef(APPEARANCE_SOURCE, 280, 'surfaceOpacity = SurfaceOpacity', 'dynamic-ui'),
    }),
    manualField({
      group: 'appearance',
      path: 'monet',
      label: '莫奈取色',
      kind: 'bool',
      hint: '从背景图挑主色生成主题色和低饱和遮罩色；下面手选的颜色优先。',
      interface: launcherInterface('monet'),
      source: sourceRef(APPEARANCE_SOURCE, 282, 'monet = MonetEnabled', 'dynamic-ui'),
    }),
    manualField({
      group: 'appearance',
      path: 'accentColor',
      label: '主题色',
      kind: 'color',
      hint: '按钮、选中态和强调文字用的颜色。点「自动」就回到莫奈取色。',
      valueType: 'color',
      interface: launcherInterface('accentColor'),
      source: sourceRef(APPEARANCE_SOURCE, 284, 'accentColor = AccentOverride', 'dynamic-ui'),
    }),
    manualField({
      group: 'appearance',
      path: 'tintColor',
      label: '遮罩色',
      kind: 'color',
      hint: '压在背景图上的统一色调；觉得画面发灰时可以换一个颜色。',
      valueType: 'color',
      interface: launcherInterface('tintColor'),
      source: sourceRef(APPEARANCE_SOURCE, 285, 'tintColor = TintOverride', 'dynamic-ui'),
    }),
    manualField({
      group: 'appearance',
      path: 'textColor',
      label: '文字色',
      kind: 'color',
      hint: '正文和说明文字的颜色；选完后注意和背景的明暗差。',
      valueType: 'color',
      interface: launcherInterface('textColor'),
      source: sourceRef(APPEARANCE_SOURCE, 286, 'textColor = TextOverride', 'dynamic-ui'),
    }),
    manualField({
      group: 'appearance',
      path: 'textHalo',
      label: '文字描边',
      kind: 'bool',
      hint: '只在有背景图时生效；关掉后靠自定义文字色保证可读。',
      interface: launcherInterface('textHalo'),
      source: sourceRef(APPEARANCE_SOURCE, 283, 'textHalo = TextHaloEnabled', 'dynamic-ui'),
    }),
  ];
}

function fieldFromSpec(spec, group) {
  // Keep WPF slider bounds intact. Plain numeric edits must accept existing
  // values from the same config API the launcher uses to save the group.
  const rule = spec.kind === 'num' ? FIELDS[spec.path] : null;
  return {
    path: spec.path,
    label: spec.label,
    kind: spec.kind,
    hint: spec.hint,
    min: finiteOrNull(spec.min),
    max: finiteOrNull(spec.max),
    step: normalizedStep(spec),
    options: optionObjects(spec.options),
    unit: spec.unit,
    isInteger: spec.isInteger,
    inputMin: finiteOrNull(rule && rule.min !== spec.min ? rule.min : spec.inputMin),
    inputMax: finiteOrNull(rule && rule.max !== spec.max ? rule.max : spec.inputMax),
    optionsSource: null,
    editable: true,
    multiple: false,
    valueType: spec.kind === 'bool' ? 'boolean'
      : ['num', 'slider', 'sliderInput', 'selectnum'].includes(spec.kind) ? 'number'
        : spec.kind === 'multiline' ? 'array-or-string'
          : 'string',
    visibleWhen: null,
    interface: configInterface(spec.path),
    source: {
      kind: 'field-spec',
      scope: spec.scope,
      file: SETTINGS_SOURCE,
      line: spec.line,
    },
    fieldSpecBacked: true,
    group,
  };
}

function sortFields(groupId, fields) {
  const order = FIELD_ORDER[groupId];
  if (!order) return fields;
  const rank = new Map(order.map((fieldPath, index) => [fieldPath, index]));
  return fields
    .map((field, index) => ({ field, index }))
    .sort((left, right) => {
      const leftRank = rank.has(left.field.path) ? rank.get(left.field.path) : order.length + left.index;
      const rightRank = rank.has(right.field.path) ? rank.get(right.field.path) : order.length + right.index;
      return leftRank - rightRank;
    })
    .map((entry) => entry.field);
}

function validateSourceAnchor(sources, source) {
  if (!source || !source.file || !source.line || !source.anchor) return;
  const lines = sources.get(source.file);
  if (!lines || source.line < 1 || source.line > lines.length) {
    throw new Error(`Source anchor is outside ${source.file}: ${JSON.stringify(source)}`);
  }
  if (!lines[source.line - 1].includes(source.anchor)) {
    throw new Error(`Source anchor moved for ${source.file}:${source.line}: expected '${source.anchor}'`);
  }
}

function buildInterfaces() {
  return {
    'config-patch': {
      read: {
        method: 'GET',
        endpoint: '/api/config',
        valuePath: 'config',
        secretMaskPath: 'secretMasks',
      },
      write: {
        method: 'POST',
        endpoint: '/api/config',
        bodyPath: 'patch',
      },
      reset: {
        method: 'POST',
        endpoint: '/api/config/reset',
        requestPath: 'paths[]',
      },
      clearSecrets: {
        method: 'POST',
        endpoint: '/api/config/clear-secrets',
        requestPath: 'paths[]',
      },
    },
    settings: {
      read: { method: 'GET', endpoint: '/api/settings' },
      write: { method: 'POST', endpoint: '/api/settings', body: 'flat object' },
      test: { method: 'POST', endpoint: '/api/settings/test', body: '{} or pending settings' },
      testService: {
        method: 'POST',
        endpoint: '/api/settings/test-service',
        body: { provider: 'voice | websearch provider key', optional: ['audio'] },
      },
    },
    vision: {
      test: { method: 'POST', endpoint: '/api/vision/test', body: '{}' },
    },
    'launcher-json': {
      read: { type: 'file', file: 'data/launcher-ui.json' },
      write: { type: 'atomic-json-file', file: 'data/launcher-ui.json', keys: 'whole file' },
    },
  };
}

function buildRequestProfiles() {
  return [
    {
      id: 'chat.save',
      group: 'api.chat',
      method: 'POST',
      endpoint: '/api/settings',
      fields: [
        'provider',
        'baseUrl',
        'model',
        'visionProvider',
        'visionModel',
        'thinking',
      ],
      always: { mock: false },
      includeWhenNonEmpty: ['apiKey'],
      includeWhen: [
        {
          field: 'visionProvider',
          equals: 'custom',
          fields: ['visionBaseUrl'],
        },
      ],
      blankMeansUnchanged: ['apiKey'],
    },
    {
      id: 'vision.save',
      group: 'api.vision',
      method: 'POST',
      endpoint: '/api/settings',
      fields: ['visionProvider', 'visionModel'],
      includeWhenNonEmpty: ['visionApiKey'],
      includeWhen: [
        {
          field: 'visionProvider',
          equals: 'custom',
          fields: ['visionBaseUrl'],
        },
      ],
      blankMeansUnchanged: ['visionApiKey'],
    },
    {
      id: 'voice.providerPreset',
      group: 'api.voice',
      method: 'POST',
      endpoint: '/api/config',
      bodyPath: 'patch',
      fields: ['voice.provider'],
      presets: [
        {
          when: { 'voice.provider': 'deepseek' },
          patch: {
            'voice.provider': 'deepseek',
            'voice.baseUrl': 'https://api.deepseek.com/v1/tools/asr',
            'voice.model': '',
          },
        },
        {
          when: { 'voice.provider': 'dashscope' },
          patch: {
            'voice.provider': 'dashscope',
            'voice.baseUrl': 'https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation',
            'voice.model': 'qwen3-asr-flash',
          },
        },
      ],
    },
    {
      id: 'search.apiToggle',
      group: 'api.search',
      method: 'POST',
      endpoint: '/api/config',
      bodyPath: 'patch',
      fields: ['websearch.api.enabled'],
      whenDisabled: {
        'websearch.api.providers': [],
        clearSecrets: [
          'websearch.deepseek.apiKey',
          'websearch.zhihu.accessSecret',
        ],
      },
    },
    {
      id: 'voice.disable',
      group: 'api.voice',
      method: 'POST',
      endpoint: '/api/config',
      bodyPath: 'patch',
      fields: ['voice.enabled'],
      whenDisabled: {
        clearSecrets: ['voice.apiKey'],
      },
    },
  ];
}

function buildBehaviors() {
  return [
    {
      id: 'group.replyMode',
      group: 'advanced.group',
      kind: 'two-field-select',
      fields: ['group.requireAt', 'group.freeChat'],
      options: [
        {
          value: 'require-at',
          label: '被点名时回复',
          patch: { 'group.requireAt': true, 'group.freeChat': false },
        },
        {
          value: 'free-chat',
          label: '允许偶尔插话',
          patch: { 'group.requireAt': true, 'group.freeChat': true },
        },
      ],
      interface: 'config-patch',
      source: sourceRef(SETTINGS_SOURCE, 357, '_saver.SaveAsync', 'dynamic-behavior'),
    },
    {
      id: 'chat.providerSelection',
      group: 'api.chat',
      kind: 'provider-defaults-and-save',
      fields: ['provider', 'baseUrl', 'model', 'thinking'],
      interface: 'settings',
      detail: 'Selecting a provider fills baseUrl/model from /api/settings.providers and POSTs the whole chat form.',
      source: sourceRef(SETTINGS_SOURCE, 2068, 'cmb.SelectionChanged', 'dynamic-behavior'),
    },
    {
      id: 'vision.modeVisibility',
      group: 'api.vision',
      kind: 'conditional-fields',
      fields: ['visionProvider', 'visionBaseUrl', 'visionModel', 'vision.timeoutMs', 'visionApiKey'],
      when: {
        auto: { visionProvider: '' },
        manual: { visionProvider: 'not-empty-and-not-custom' },
        custom: { visionProvider: 'custom' },
      },
      interface: 'mixed',
      source: sourceRef(SETTINGS_SOURCE, 2344, 'void ApplyVisionMode', 'dynamic-behavior'),
    },
    {
      id: 'voice.manualVisibility',
      group: 'api.voice',
      kind: 'conditional-fields',
      fields: ['voice.apiKey', 'voice.baseUrl', 'voice.model'],
      when: { hidden: { 'voice.provider': 'follow' } },
      interface: 'config-patch',
      source: sourceRef(SETTINGS_SOURCE, 2500, 'void PaintVoiceMode', 'dynamic-behavior'),
    },
    {
      id: 'search.policyLock',
      group: 'api.search',
      kind: 'computed-lock',
      fields: ['websearch.api.enabled', 'websearch.api.followChat', 'websearch.api.providers'],
      detail: 'DeepSeek and supported Qwen models lock search route selection; the UI mirrors the server policy.',
      interface: 'config-patch',
      source: sourceRef(SETTINGS_SOURCE, 2658, 'void SyncSearchPolicy', 'dynamic-behavior'),
    },
    {
      id: 'search.removeProvider',
      group: 'api.search',
      kind: 'array-edit-and-secret-clear',
      fields: ['websearch.api.providers', 'websearch.deepseek.apiKey', 'websearch.zhihu.accessSecret'],
      interface: 'config-patch+clear-secrets',
      source: sourceRef(SETTINGS_SOURCE, 2606, 'remove.Click', 'dynamic-behavior'),
    },
  ];
}

function buildActions() {
  return [
    {
      id: 'model.chat.test',
      group: 'api.chat',
      method: 'POST',
      endpoint: '/api/settings/test',
      request: {},
      precondition: 'save chat form first',
    },
    {
      id: 'vision.copyFromChat',
      group: 'api.vision',
      method: 'POST',
      endpoint: '/api/settings',
      request: { visionCopyFromChat: true },
    },
    {
      id: 'vision.test',
      group: 'api.vision',
      method: 'POST',
      endpoint: '/api/vision/test',
      request: {},
      precondition: 'save vision form first',
    },
    {
      id: 'voice.test',
      group: 'api.voice',
      method: 'POST',
      endpoint: '/api/settings/test-service',
      request: { provider: 'voice', audio: 'base64 WAV, <= 2 MiB' },
      precondition: 'save pending voice fields first',
    },
    {
      id: 'search.deepseek.test',
      group: 'api.search',
      method: 'POST',
      endpoint: '/api/settings/test-service',
      request: { provider: 'deepseek' },
      precondition: 'save pending search fields first',
    },
    {
      id: 'search.zhihu.test',
      group: 'api.search',
      method: 'POST',
      endpoint: '/api/settings/test-service',
      request: { provider: 'zhihu' },
      precondition: 'save pending search fields first',
    },
    {
      id: 'config.reset',
      group: 'advanced.*',
      method: 'POST',
      endpoint: '/api/config/reset',
      request: { paths: 'field paths in one advanced group; API keys are excluded' },
    },
    {
      id: 'budget.estimate',
      group: 'advanced.runtime',
      method: 'GET',
      endpoint: '/api/budget/estimate?dialogueBudget=<integer>',
      request: null,
    },
    {
      id: 'memory.import.status',
      group: 'advanced.runtime',
      method: 'GET',
      endpoint: '/api/memory/import/status',
      request: null,
    },
    {
      id: 'memory.import.apply',
      group: 'advanced.runtime',
      method: 'POST',
      endpoint: '/api/memory/import',
      request: {},
    },
    {
      id: 'memory.import.ack',
      group: 'advanced.runtime',
      method: 'POST',
      endpoint: '/api/memory/import/ack',
      request: {},
    },
  ];
}

function buildSpecialUi() {
  return [
    {
      id: 'theme.current',
      group: 'appearance',
      title: '当前主题',
      reason: 'Theme packages are installed and toggled in the plugin market; Settings only previews the active package.',
      files: ['data/launcher-theme.json'],
      managedBy: 'launcher/LauncherTheme.cs and plugin market',
    },
    {
      id: 'page.style',
      group: 'appearance',
      title: '页面样式',
      reason: 'Import/apply/cancel/disable is a dedicated JSON workflow, not a scalar launcher-ui.json field.',
      files: ['data/launcher-pages.json'],
      managedBy: 'launcher/PageAppearance.cs',
    },
    {
      id: 'legacy.memory',
      group: 'advanced.runtime',
      title: '旧版记忆',
      reason: 'Automatic conversion/import actions need status, confirm, apply and ack UI rather than a normal field.',
      files: ['data/memory/legacy/'],
      managedBy: '/api/memory/import endpoints',
    },
    {
      id: 'search.policy',
      group: 'api.search',
      title: '搜索路线锁定',
      reason: 'The server-computed model policy can disable manual search controls and override the visible API route.',
      files: ['src/infra/modelFollow.js'],
      managedBy: '/api/settings.status/search',
    },
  ];
}

function validateManualDefinitions(manual, sources) {
  const required = ['path', 'label', 'kind', 'hint', 'min', 'max', 'step', 'options', 'interface', 'source'];
  for (const field of manual) {
    for (const key of required) {
      if (!Object.hasOwn(field, key)) throw new Error(`Manual field ${field.path} is missing ${key}`);
    }
    validateSourceAnchor(sources, field.source);
  }
  return manual;
}

function buildWindowsSettings() {
  const settingsText = readSource(SETTINGS_SOURCE);
  const appearanceText = readSource(APPEARANCE_SOURCE);
  const sources = new Map([
    [SETTINGS_SOURCE, settingsText.split(/\r?\n/)],
    [APPEARANCE_SOURCE, appearanceText.split(/\r?\n/)],
  ]);
  const parsed = parseFieldSpecs(settingsText);
  const staticCount = parsed.specs.filter((field) => field.scope === 'static').length;
  const dynamicCount = parsed.specs.filter((field) => field.scope === 'dynamic').length;
  if (parsed.specs.length !== EXPECTED.fieldSpec
      || staticCount !== EXPECTED.staticFieldSpec
      || dynamicCount !== EXPECTED.dynamicFieldSpec) {
    throw new Error(
      `FieldSpec count changed: total=${parsed.specs.length}, static=${staticCount}, dynamic=${dynamicCount}; `
      + `expected ${EXPECTED.fieldSpec}/${EXPECTED.staticFieldSpec}/${EXPECTED.dynamicFieldSpec}`
    );
  }

  const pathSet = new Set();
  for (const field of parsed.specs) {
    if (pathSet.has(field.path)) throw new Error(`Duplicate FieldSpec path: ${field.path}`);
    pathSet.add(field.path);
  }

  const staticSections = parseStaticSections(parsed.tokens, parsed.specsRange, parsed.specs);
  const specGroups = new Map();
  for (const section of staticSections) {
    const group = STATIC_TITLE_TO_GROUP[section.title];
    if (!group) throw new Error(`Unmapped SectionSpec title: ${section.title}`);
    for (const field of section.fields) {
      if (specGroups.has(field.path)) throw new Error(`FieldSpec belongs to two sections: ${field.path}`);
      specGroups.set(field.path, group);
    }
  }
  for (const field of parsed.specs.filter((item) => item.scope === 'dynamic')) {
    const group = DYNAMIC_FIELD_GROUP[field.path];
    if (!group) throw new Error(`Unmapped dynamic FieldSpec path: ${field.path}`);
    specGroups.set(field.path, group);
  }

  const manual = validateManualDefinitions(dynamicFields(), sources);
  const fields = [
    ...parsed.specs.map((field) => fieldFromSpec(field, specGroups.get(field.path))),
    ...manual,
  ];
  if (fields.length !== parsed.specs.length + manual.length) throw new Error('Field merge lost entries');

  const duplicateFields = new Set();
  for (const field of fields) {
    if (duplicateFields.has(field.path)) throw new Error(`Duplicate field path in resource: ${field.path}`);
    duplicateFields.add(field.path);
    for (const key of ['path', 'label', 'kind', 'hint', 'min', 'max', 'step', 'options', 'interface']) {
      if (!Object.hasOwn(field, key)) throw new Error(`Field ${field.path} is missing ${key}`);
    }
  }

  const groups = GROUP_ORDER.map((id) => {
    const meta = GROUP_META[id];
    if (!meta) throw new Error(`Missing group metadata for ${id}`);
    const groupFields = sortFields(id, fields.filter((field) => field.group === id));
    if (groupFields.length === 0) throw new Error(`Group ${id} has no fields`);
    return {
      id,
      section: meta.section,
      title: meta.title,
      note: meta.note,
      layout: meta.layout,
      saveMode: meta.saveMode,
      fields: groupFields,
    };
  });

  const assignedGroups = new Map(groups.map((group) => [group.id, group.fields.length]));
  const groupTotal = groups.reduce((sum, group) => sum + group.fields.length, 0);
  if (groupTotal !== fields.length) throw new Error('Group field counts do not cover all fields');
  for (const field of fields) {
    if (!assignedGroups.has(field.group)) throw new Error(`Field ${field.path} references unknown group ${field.group}`);
  }

  const sourceFiles = [
    SETTINGS_SOURCE,
    APPEARANCE_SOURCE,
    CONFIG_SAVER_SOURCE,
    CONFIG_ROUTE_SOURCE,
    SETTINGS_ROUTE_SOURCE,
    SETTINGS_SERVICE_SOURCE,
  ].map((file) => {
    const content = readSource(file);
    return { path: file, sha256: sha256(content), bytes: Buffer.byteLength(content) };
  });

  const routeText = readSource(CONFIG_ROUTE_SOURCE) + '\n' + readSource(SETTINGS_ROUTE_SOURCE);
  for (const endpoint of ['/api/config', '/api/config/reset', '/api/config/clear-secrets', '/api/settings', '/api/settings/test', '/api/settings/test-service']) {
    if (!routeText.includes(endpoint)) throw new Error(`Endpoint is missing from route source: ${endpoint}`);
  }

  return {
    schema: 'whale-girl/windows-settings/v1',
    generatedBy: 'scripts/export-windows-settings.js',
    flutterUsage: 'assets/config/windows-settings.json',
    source: {
      settingsPage: SETTINGS_SOURCE,
      fieldSpecContract: {
        fields: ['Path', 'Label', 'Kind', 'Hint', 'Min', 'Max', 'InputMin', 'InputMax', 'Options', 'IsInt', 'Unit'],
        defaults: { Kind: 'text', Hint: '', IsInt: true, Unit: '' },
      },
      files: sourceFiles,
    },
    coverage: {
      fieldSpecTotal: parsed.specs.length,
      fieldSpecStatic: staticCount,
      fieldSpecDynamic: dynamicCount,
      dynamicUiFields: manual.length,
      fieldTotal: fields.length,
      groups: groups.length,
      sourceFieldSpecMissing: 0,
    },
    interfaces: buildInterfaces(),
    requestProfiles: buildRequestProfiles(),
    groups,
    behaviors: buildBehaviors(),
    actions: buildActions(),
    specialUi: buildSpecialUi(),
  };
}

function renderJson(value) {
  return JSON.stringify(value, null, 2) + '\n';
}

function main(argv) {
  const check = argv.includes('--check');
  const stdout = argv.includes('--stdout');
  const rendered = renderJson(buildWindowsSettings());
  if (stdout) {
    process.stdout.write(rendered);
    return 0;
  }
  const target = path.join(ROOT, RESOURCE_FILE);
  if (check) {
    if (!fs.existsSync(target)) {
      process.stderr.write(`missing ${RESOURCE_FILE}\n`);
      return 1;
    }
    const current = fs.readFileSync(target, 'utf8');
    if (current !== rendered) {
      process.stderr.write(`${RESOURCE_FILE} is stale; run node ${path.relative(ROOT, __filename)}\n`);
      return 1;
    }
    process.stdout.write(`${RESOURCE_FILE} is current (${JSON.parse(rendered).coverage.fieldSpecTotal} FieldSpecs)\n`);
    return 0;
  }
  fs.mkdirSync(path.dirname(target), { recursive: true });
  const temporary = `${target}.tmp`;
  fs.writeFileSync(temporary, rendered, 'utf8');
  fs.renameSync(temporary, target);
  process.stdout.write(`wrote ${RESOURCE_FILE} (${JSON.parse(rendered).coverage.fieldSpecTotal} FieldSpecs)\n`);
  return 0;
}

module.exports = {
  EXPECTED,
  RESOURCE_FILE,
  buildWindowsSettings,
  lexCSharp,
  parseFieldSpecs,
  renderJson,
};

if (require.main === module) {
  try {
    process.exitCode = main(process.argv.slice(2));
  } catch (error) {
    process.stderr.write(`${error.stack || error.message}\n`);
    process.exitCode = 1;
  }
}
