'use strict';

/**
 * 语音消息：配置要存在，桥接要真的把语音转成文字再交给服务端。
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');


const bridge = require('./helpers/bridge-source');

test('Node 语音能力快照只公开安全的火山 TTS 配置字段', () => {
  const fs = require('node:fs');
  const os = require('node:os');
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'voice-feature-'));
  try {
    fs.mkdirSync(path.join(dir, 'data'));
    fs.writeFileSync(path.join(dir, 'data', 'voice-send.json'), JSON.stringify({
      Provider: 'volcengine', Model: 'clone', Voice: 'clone-id',
      StandardVoice: 'standard-id', CloneVoice: 'clone-id', Speed: 1.4,
      ApiKey: 'must-not-leak',
    }));
    const feature = require('../src/services/features/voice').create({ config: { paths: { dataDir: path.join(dir, 'data') } } });
    const snapshot = feature['voice.settings@1']();
    assert.equal(snapshot.config.Provider, 'volcengine');
    assert.equal(snapshot.config.Model, 'clone');
    assert.equal(snapshot.config.StandardVoice, 'standard-id');
    assert.equal(snapshot.config.CloneVoice, 'clone-id');
    assert.equal(snapshot.config.Speed, 1.4);
    assert.doesNotMatch(JSON.stringify(snapshot), /must-not-leak/);
    assert.equal(snapshot.config.ApiKey, undefined);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('语音识别有长度和开关保护，失败不影响其它消息', () => {
  assert.match(bridge, /VOICE_MAX_SECONDS/);
  assert.match(bridge, /VOICE_ENABLED/);
  assert.match(bridge, /语音没识别出内容，先不说话/);
  assert.match(bridge, /语音识别失败/);
});
