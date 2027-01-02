'use strict';

// 离线配置复用内核的验证和保存规则，不启动聊天服务。
const { join } = require('node:path');
const { loadConfig } = require('../infra/config');
const { readRawConfig } = require('../infra/configWriter');
const { configPath } = require('../infra/configPath');
const fs = require('node:fs');
const { publicConfig, applyConfigPatch, resetConfig, clearSecrets } = require('../infra/configPatch');
const { DeepSeekClient } = require('../llm/client');
const { getSettings, applySettings } = require('./settings');
const persona = require('../persona/store');
const presets = require('../persona/presets');
const features = require('../infra/features');
const { ReminderService } = require('./reminderService');

const {
  applyPersonaPatch, savePersonaPreset, deletePersonaPreset, renamePersonaPreset, currentPersonaWarnings,
  shareDocument, importPersonaPreset,
} = require('./persona');
const { DiaryService } = require('./diary');
const { MomentsPublisher } = require('./momentsPublisher');
const { MomentAutoComment } = require('./momentAutoComment');
const {
  applyFeatureToggle, momentsSettings, prepareMomentsSettingsPatch, applyMomentsSettings, prepareMomentsPublishPatch,
} = require('./configCommands');

// 首次离线打开不落盘，但读取和首次写入需要与内核 ensureConfigFile 复制的模板一致。
// 已有配置（包括旧路径和损坏文件）仍由 loadConfig 按原规则处理。
function launcherConfig(root, env) {
  const options = { root, env, readOnly: true };
  if (fs.existsSync(configPath(root, env))) return loadConfig(options);
  const initial = readRawConfig(join(root, 'config', 'config.example.json'));
  const config = loadConfig({ ...options, fileSnapshot: initial });
  if (config.configExists) return loadConfig(options);
  Object.defineProperty(config, 'initialConfig', { value: initial });
  return config;
}

async function saveOffline(root, request, env = process.env) {
  // 启动器确认离线到子进程写盘之间，内核可能已抢先启动。
  const { dataDir } = require('../infra/platform').resolveRuntimePaths(root, env);
  const lock = require('../memory/dataLock').acquire({ dataDir, purpose: 'launcher-save' });
  try {
    return await saveLocalConfiguration(root, request, env);
  } finally {
    lock.releaseSync();
  }
}

// 离线读写分别启动短进程，只传来源类别，不接受客户端指定的文件路径。
function configSource(config) {
  if (!config.configExists) return null;
  return config.paths.configFile === join(config.root, 'config.json') ? 'legacy' : 'primary';
}

async function saveLocalConfiguration(root, { path, body, expectedConfigSource }, env = process.env) {
  const config = launcherConfig(root, env);
  if (expectedConfigSource != null && configSource(config) !== expectedConfigSource) {
    return { ok: false, error: '原配置文件暂时不可用，未保存。请等文件恢复后重试，若已迁移配置请重新打开鲸鲸。' };
  }
  const result = await applyLocalRequest(config, path, body);
  // 首次保存可能刚创建配置，后续请求也应保护它。旧调用方保持原返回格式。
  return expectedConfigSource === undefined ? result : { ...result, configSource: configSource(config) };
}

async function applyLocalRequest(config, path, body) {
  persona.apply(config, persona.load(config));
  const llm = new DeepSeekClient({ config });
  // 离线保存只在本机估算人设长度，不调用模型服务。
  llm.countPromptTokens = undefined;
  const runtime = { config, llm, logger: { info() {}, warn() {} },
    gateways: new Map(), store: { summary: () => ({}) }, startedAt: Date.now(), offlineConfiguration: true };
  const save = patch => { applyConfigPatch(runtime, patch); return { ok: true, ...publicConfig(config) }; };
  switch (path) {
    case '/api/wechat/account': {
      // 离线手动绑定也只接受本机唯一匹配的账号，留空恢复自动选择。
      const { wechatAccountsPayload, matchAccountDir } = require('./wechat');
      const wanted = String(body.account ?? '').trim();
      const accounts = wechatAccountsPayload(runtime).accounts;
      if (wanted && !matchAccountDir(accounts, wanted)) {
        return { ok: false, error: '请填写本机已登录的微信账号目录或内部 ID。' };
      }
      applyConfigPatch(runtime, { 'wechat.account': wanted });
      return { ...wechatAccountsPayload(runtime), offline: true };
    }
    case '/api/config': return save(body.patch);
    case '/api/config/clear-secrets': {
      const result = clearSecrets(runtime, body.paths);
      return { ok: true, ...result, ...publicConfig(config) };
    }
    case '/api/config/reset': {
      const result = resetConfig(runtime, body.paths);
      return { ok: true, ...result, ...publicConfig(config) };
    }
    case '/api/settings': return applySettings(runtime, body);
    case '/api/persona': return applyPersonaPatch(runtime, body);
    case '/api/persona/preset/save': return savePersonaPreset(runtime, body);
    case '/api/persona/preset/delete': return deletePersonaPreset(runtime, body);
    case '/api/persona/preset/rename': return renamePersonaPreset(runtime, body);
    case '/api/persona/preset/reset-market': return presets.resetMarketCopy(config, body.id);
    case '/api/persona/export': {
      const { document, overLimit } = shareDocument(config);
      return overLimit ? { ok: false, error: '可分享包的自定义提示词最多 24000 字符，请先精简。' }
        : { ok: true, persona: document };
    }
    case '/api/persona/preset': {
      const result = await importPersonaPreset(runtime, body);
      if (!result.ok) {
        // 离线保持原合同：缺预设/空预设同一句；超限保留共享实现抛出的原文。
        return { ok: false, error: result.code === 'too_long' ? result.error : '没有可导入的人设预设' };
      }
      return {
        ok: true,
        persona: result.persona,
        tokenCheck: result.tokenCheck,
        warnings: result.warnings,
        llm: result.llm,
      };
    }
    case '/api/features': {
      try { applyFeatureToggle(runtime, body); } catch (err) {
        // 参数问题沿用离线原来的固定文案；写盘其它故障原样抛给最外层返回真实原因。
        if (err && err.statusCode === 400) return { ok: false, error: '无效的功能设置' };
        throw err;
      }
      return { ok: true, features: features.list(config) };
    }
    case '/api/moments/settings':
      applyMomentsSettings(runtime, prepareMomentsSettingsPatch(body));
      return momentsSettings(config);
    case '/api/moments/publish-settings': {
      const publisher = new MomentsPublisher({ config });
      const current = publisher.settings();
      const patch = prepareMomentsPublishPatch(body, current);
      const enabled = (patch['moments.publishFeatureEnabled'] ?? current.featureEnabled)
        && (patch['moments.publishEnabled'] ?? current.enabled);
      const changingEnablement = Object.hasOwn(patch, 'moments.publishFeatureEnabled') || Object.hasOwn(patch, 'moments.publishEnabled');
      if (changingEnablement && enabled && !current.account) {
        return { ok: false, error: '首次开启定时发表需要启动桥接并确认微信账号；可先保存其他发表设置。' };
      }
      save(patch);
      return { ok: true, ...publisher.settings(), ...publisher.status() };
    }
    default: return { ok: false, error: '此操作需要启动内核。' };
  }
}

function readSnapshot(root, env = process.env, trackConfig = false) {
  const config = launcherConfig(root, env);
  Object.defineProperty(config, 'readOnly', { value: true });
  persona.apply(config, persona.load(config));
  const runtime = { config, llm: new DeepSeekClient({ config }) };
  const pub = publicConfig(config);
  const reminders = new ReminderService(config);
  const rules = reminders.rules();
  const publisher = new MomentsPublisher({ config });
  return {
    ...(trackConfig ? { configSource: configSource(config) } : {}),
    '/api/diary': { ok: true, ...new DiaryService(config, {}).status(), message: '启动内核后可生成日记' },
    '/api/moments/settings': momentsSettings(config),
    '/api/moments/auto-comment': { ok: true, settings: new MomentAutoComment({ config }).settings() },
    '/api/moments/publish-settings': { ok: true, ...publisher.settings(), ...publisher.status() },
    '/api/config': { ok: true, config: pub.config, secrets: pub.secrets, secretMasks: pub.secretMasks },
    '/api/settings': getSettings(runtime),
    '/api/persona': (() => {
      const p = persona.summary(config);
      return { ok: true, persona: p, warnings: currentPersonaWarnings(config), presetSource: presets.sourceOf(config, p.sourcePreset) };
    })(),
    '/api/persona/presets': { ok: true, presets: presets.list(config) },
    '/api/features': { ok: true, features: features.list(config) },
    '/api/reminders': { ok: true, items: reminders.list(), rules: {
      enabled: rules.enabled, maxPerDay: rules.dailyCap,
      quietAfterMinutes: rules.quietAfterMinutes, sentToday: rules.sentToday,
    } },
  };
}

if (require.main === module) {
  (async () => {
    // 账号列表单独读取，避免每次打开普通设置时遍历微信目录。
    if (process.argv[2] === '--accounts') {
      const config = launcherConfig(process.cwd(), process.env);
      return { ...require('./wechat').wechatAccountsPayload({ config }, { allowAutoDiscovery: process.platform === 'linux' }), offline: true };
    }
    if (process.argv[2] === '--preview-preset') {
      const config = launcherConfig(process.cwd(), process.env);
      const patch = presets.toPatch(presets.load(config, process.argv[3]));
      return patch ? { ok: true, patch } : { ok: false, error: '没有可预览的人设预设' };
    }
    if (process.argv[2] !== '--save') return readSnapshot(process.cwd(), process.env, process.argv[2] === '--track-config');
    const chunks = [];
    for await (const chunk of process.stdin) chunks.push(chunk);
    try { return await saveOffline(process.cwd(), JSON.parse(Buffer.concat(chunks).toString('utf8'))); }
    catch (error) { return { ok: false, error: error.message }; }
  })().then(result => process.stdout.write(JSON.stringify(result))).catch(() => {
    process.stderr.write('无法读取本地配置，请检查配置文件格式与目录权限。');
    process.exitCode = 1;
  });
}

module.exports = { readSnapshot, saveLocalConfiguration };
