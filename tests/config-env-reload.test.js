'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { loadConfig, DEFAULT_CONFIG } = require('../src/infra/config');
const { applyConfigPatch, publicConfig, watchConfigFile } = require('../src/infra/configPatch');

function fixture(t, fileEnv = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-reload-env-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 }));
  const source = {
    WHALE_CONFIG_HOME: path.join(root, 'config-home'),
    WHALE_DATA_HOME: path.join(root, 'data-home'),
    PORT: '8601', DEEPSEEK_MODEL: 'process-model', FIXTURE: 'inherited',
  };
  fs.mkdirSync(source.WHALE_CONFIG_HOME);
  const file = path.join(source.WHALE_CONFIG_HOME, 'config.json');
  const write = raw => fs.writeFileSync(file, JSON.stringify(raw));
  write({ env: fileEnv });
  const cold = () => loadConfig({ root, env: source, readOnly: true });
  const config = cold();
  const runtime = { config, offlineConfiguration: true, logger: { info() {}, warn() {} } };
  return { runtime, config, source, root, write, cold };
}

function simulateEdit(t, f) {
  let onChange, reload;
  t.mock.method(fs, 'watch', (_dir, fn) => {
    onChange = fn;
    return { on() {}, close() {} };
  });
  t.mock.method(global, 'setTimeout', fn => { reload = fn; return {}; });
  watchConfigFile(f.runtime);
  t.after(() => f.runtime.stopConfigWatch());
  return raw => {
    f.write(raw);
    onChange('change', 'config.json');
    reload();
  };
}

test('删除环境配置后与冷启动一致，恢复探测默认值，移除多余自有键并保留原型', t => {
  const f = fixture(t, { FIXTURE: 'from-file', extra: 'temporary' });
  const env = f.config.env;
  const edit = simulateEdit(t, f);
  for (const autoDetect of [true, false]) {
    applyConfigPatch(f.runtime, { env: { autoDetect, location: 'test', timezone: 'UTC' } });
    assert.equal(env.autoDetect, autoDetect);
    edit({});
    assert.equal(f.config.env, env);
    assert.equal(Object.getPrototypeOf(env), f.source);
    assert.equal(env.autoDetect, DEFAULT_CONFIG.env.autoDetect);
    assert.deepEqual(env, f.cold().env);
    assert.equal(Object.hasOwn(env, 'FIXTURE'), false);
    assert.equal(env.FIXTURE, 'inherited');
    assert.equal('extra' in env, false);
    assert.deepEqual(publicConfig(f.config).config.env, DEFAULT_CONFIG.env);
  }
});

test('文件重载不会把上一轮 env 当成进程端口和模型覆盖项', t => {
  const f = fixture(t, { PORT: '8801', DEEPSEEK_MODEL: 'old-model' });
  const edit = simulateEdit(t, f);
  f.source.PORT = '8602';
  for (const raw of [{ env: { PORT: '8901', DEEPSEEK_MODEL: 'new-model' } }, {}]) {
    edit(raw);
    const cold = f.cold();
    assert.deepEqual(f.config.env, cold.env);
    assert.deepEqual([f.config.server.port, f.config.deepseek.model], [cold.server.port, cold.deepseek.model]);
    assert.equal(f.config.env.PORT, raw.env?.PORT ?? '8602');
  }
});

test('保存时忽略文件 env 中与进程目录同名的键，不从别的配置目录重载', t => {
  const f = fixture(t);
  const other = path.join(f.root, 'unrelated');
  fs.mkdirSync(other);
  fs.writeFileSync(path.join(other, 'config.json'), JSON.stringify({ env: { location: 'wrong' } }));
  f.write({ env: { WHALE_CONFIG_HOME: other, location: 'original' } });
  const runtime = { ...f.runtime, config: f.cold() };
  applyConfigPatch(runtime, { 'env.location': 'updated' });
  assert.equal(runtime.config.env.location, 'updated');
  assert.deepEqual(runtime.config.env, f.cold().env);
  assert.equal(runtime.config.paths.configFile, path.join(f.source.WHALE_CONFIG_HOME, 'config.json'));
});

test('删除旧 env 段时，重载的人设始终来自原进程数据目录', t => {
  const f = fixture(t);
  const other = path.join(f.root, 'other-data');
  for (const [dir, name] of [[f.source.WHALE_DATA_HOME, 'original'], [other, 'unrelated']]) {
    fs.mkdirSync(dir);
    fs.writeFileSync(path.join(dir, 'persona.json'), JSON.stringify({ name }));
  }
  const edit = simulateEdit(t, f);
  edit({ env: { WHALE_DATA_HOME: other } });
  edit({});
  assert.equal(f.config.persona.name, 'original');
  assert.equal(f.config.env.WHALE_DATA_HOME, f.source.WHALE_DATA_HOME);
  assert.equal(Object.hasOwn(f.config.env, 'WHALE_DATA_HOME'), false);
});
