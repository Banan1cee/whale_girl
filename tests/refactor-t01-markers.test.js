'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { Bot } = require('../src/pipeline/bot');
const { Store } = require('../src/memory/store');
const { DEFAULT_CONFIG } = require('../src/infra/config');
function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-t01-marks-'));
  const config = structuredClone(DEFAULT_CONFIG);
  config.paths = { root, dataDir: root, settingsFile: path.join(root, 'settings.json') };
  config.env = { autoDetect: false };
  const store = new Store({ file: path.join(root, 'store.json'), limits: config.memory });
  const bot = new Bot({ config, store, llm: { isMock: true }, logger: null, rng: () => 0.99 });
  let index = 0;
  t.after(() => { store.close(); assert.equal(path.dirname(root), os.tmpdir()); fs.rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 }); });
  return (raw, extra = {}) => {
    const key = 'fixture-' + (++index); store.ensureSession(key, {});
    const decision = { action: 'reply', key, msg: { chatType: 'group', ...extra } };
    const bubbles = bot.finalize(decision, raw);
    return { text: decision.finalText || '', bubbles, category: decision.stickerCategory || '', state: store.getState(key) };
  };
}

test('silence remains bounded and authorized only for explicitly addressed groups', t => {
  const finalize = fixture(t);
  const unaddressed = finalize('prefix((silence:5\nnormal body\n((silence:2))suffix');
  assert.ok(unaddressed.text.includes('normal body')); assert.equal(Number(unaddressed.state.silentUntil) || 0, 0);
  const addressed = finalize('prefix((silence:999))suffix', { atMe: true });
  const minutes = (addressed.state.silentUntil - Date.now()) / 60000;
  assert.ok(minutes > 59 && minutes <= 60.1); assert.doesNotMatch(addressed.text, /silence/);
});
