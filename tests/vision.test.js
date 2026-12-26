'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const visionSrc = fs.readFileSync(path.join(root, 'src', 'adapters', 'vision.js'), 'utf8');
const bridgeSrc = require('./helpers/bridge-source');

test('桥接用 BOM 安全的方式读配置（否则 token 读不到，她就不理人）', () => {
  assert.match(bridgeSrc, /utf-8-sig/, 'config.json 带 BOM 时 json.load 会失败');
  assert.match(bridgeSrc, /webhook token/, '启动时要打印 token 状态');
});

/* ---------------- Key 的查找顺序（以前只认 config.vision.apiKey） ---------------- */

const os = require('node:os');
const https = require('node:https');
const { EventEmitter } = require('node:events');
const { Readable } = require('node:stream');
const vision = require('../src/adapters/vision');

function makeCfg(settings, visionCfg = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-vis-'));
  const file = path.join(dir, 'settings.json');
  if (settings) fs.writeFileSync(file, JSON.stringify(settings), 'utf8');
  return {
    config: { vision: visionCfg, paths: { settingsFile: file }, env: {} },
    cleanup: () => fs.rmSync(dir, { recursive: true, force: true, maxRetries: 8, retryDelay: 80 }),
  };
}

function stubVisionResponse(t, body) {
  const requests = [];
  t.mock.method(https, 'request', (options, callback) => {
    const req = new EventEmitter();
    req.write = (payload) => requests.push(JSON.parse(payload));
    req.end = () => {
      const response = Readable.from([Buffer.from(JSON.stringify(body))]);
      response.statusCode = 200;
      callback(response);
    };
    return req;
  });
  return requests;
}

test('仅 DeepSeek 官方看图请求关闭思考，复用原有输出预算', async (t) => {
  const requests = stubVisionResponse(t, { choices: [{ message: { content: '蓝色' } }] });
  for (const baseUrl of ['https://api.deepseek.com/v1', 'https://open.bigmodel.cn/api/paas/v4',
    'https://api.deepseek.com.example.test/v1']) {
    const { config, cleanup } = makeCfg({}, { followMain: false, baseUrl, model: 'deepseek-flash',
      apiKey: 'fixture-key', maxTokens: 300 });
    t.after(cleanup);
    assert.equal(await vision.describe(config, { imageBase64: vision.TEST_IMAGE }), '蓝色');
  }
  assert.deepEqual(requests.map(body => body.thinking), [{ type: 'disabled' }, undefined, undefined]);
  assert.deepEqual(requests.map(body => body.max_tokens), [300, 300, 300]);
});

test('config.json 里填了 vision.apiKey 就优先用它', () => {
  const { config, cleanup } = makeCfg({ visionApiKey: 'from-settings-key' }, { apiKey: 'from-config-key' });
  assert.equal(vision.resolveKey(config), 'from-config-key');
  cleanup();
});

test('启动器「设置」里存的 visionApiKey 能被读到（这正是以前一直提示未配置的原因）', () => {
  const { config, cleanup } = makeCfg({ visionApiKey: 'web-ui-key-123456' });
  assert.equal(vision.resolveKey(config), 'web-ui-key-123456');
  assert.equal(vision.status(config).configured, true);
  cleanup();
});

test('没单独填看图 Key 时，沿用主模型里存过的智谱 Key', () => {
  const { config, cleanup } = makeCfg({ keys: { zhipu: 'zhipu-key-abcdef' } });
  assert.equal(vision.resolveKey(config), 'zhipu-key-abcdef');
  cleanup();
});

test('status() 只给掩码，不回显明文 Key', () => {
  const { config, cleanup } = makeCfg({}, { apiKey: 'secret-key-1234567890' });
  const st = vision.status(config);
  assert.equal(st.configured, true);
  assert.doesNotMatch(st.keyMasked, /1234567890/);
  assert.match(st.keyMasked, /\*\*\*\*/);
  cleanup();
});

/* ---------------- 真实格式 & 微信私有容器（wxgf） ---------------- */

test('微信的 wxgf 图能被认出来，不会再当 jpeg 发出去', () => {
  const wx = Buffer.concat([Buffer.from('wxgf'), Buffer.alloc(200)]);
  assert.equal(vision.sniffMime(wx.toString('base64')), 'image/wxgf');
  assert.equal(vision.sniffMime(Buffer.from([0xff, 0xd8, 0xff, 0, 0, 0, 0, 0, 0, 0, 0, 0]).toString('base64')), 'image/jpeg');
});

test('wxgf 直发时立刻给出可操作的报错，不白花一次模型调用', async () => {
  const { config, cleanup } = makeCfg({}, { apiKey: 'k-123456789' });
  await assert.rejects(
    () => vision.describe(config, { imageBase64: Buffer.from('wxgf' + '0'.repeat(200)).toString('base64') }),
    (err) => /wxgf|HEVC/.test(err.message) && /ffmpeg/.test(err.message)
  );
  cleanup();
});

test('智谱的 max_tokens 不超过 1024（超过会被 400 拒掉）', () => {
  const m = visionSrc.match(/max_tokens:\s*([^\n]+)/);
  assert.ok(m, '找不到 max_tokens');
  assert.match(m[1], /1024/, '智谱上限 1024，必须按服务商区分');
  assert.match(visionSrc, /bigmodel/);
});

test('桥接会自己把 ffmpeg 找出来，并处理 wxgf 和长截图', () => {
  assert.match(bridgeSrc, /def ensure_ffmpeg_env/);
  assert.match(bridgeSrc, /_wxgf_to_jpg/, '要真的转码，而不是原样发');
  assert.match(bridgeSrc, /长截图/, '长截图要分段识别');
  assert.match(bridgeSrc, /本机 ffmpeg 没能转出来/, '转不出来要说人话');
});
