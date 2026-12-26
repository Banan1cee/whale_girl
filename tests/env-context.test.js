'use strict';

/**
 * 提示词里的 <env> 块：把「这台机器是什么样」这类稳定信息交给模型。
 *
 * 起因：问她「你用的什么系统 / 你那边几点了 / 你电脑卡不卡」，模型只能按训练数据猜。
 * 但这类信息一旦拼错位置，代价是双份的：
 *   1. 进了静态 system 就要求**逐字节稳定**，否则每轮都在打碎前缀缓存；
 *   2. 进 system 的每个字段都会跟着请求发到模型接口，所以主机名/用户名/路径一个都不能带。
 *
 * 这一组用例把「该有的字段在」「不该有的字段一个都不在」「同一配置下两次拼出来一模一样」
 * 三件事钉住。隐私断言不是形式主义：`formatBlock` 的输入只有快照，宿主信息根本没进来。
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const env = require('../src/core/env');
const envInfo = require('../src/services/envInfo');
const persona = require('../src/persona');
const { DEFAULT_CONFIG } = require('../src/infra/config');

const VERSION = '4.0';


/** 和运行时一样从 DEFAULT_CONFIG 起步，只覆盖要用到的段 */
function config(extra = {}) {
  return Object.assign({}, DEFAULT_CONFIG, {
    persona: Object.assign({}, DEFAULT_CONFIG.persona, {
      name: '鲸鲸',
      aliases: ['鲸鲸', '鲸娘'],
      ownerName: '主人',
      master: { names: ['Master'], wxids: ['wxid_test_master'] },
    }),
    chat: Object.assign({}, DEFAULT_CONFIG.chat),
    websearch: Object.assign({}, DEFAULT_CONFIG.websearch),
    env: Object.assign({}, DEFAULT_CONFIG.env),
    features: Object.assign({}, DEFAULT_CONFIG.features),
  }, extra);
}

function buildAt(cfg, date, envBlock) {
  return persona.buildSystem({
    config: cfg,
    msg: { chatType: 'private', senderName: '小海', chatTitle: '深海鱼塘' },
    now: date,
    envBlock,
  });
}

/** data/ 里一个文件都不该多出来：环境信息只活在内存里 */
function walkFiles(dir) {
  const out = [];
  if (!fs.existsSync(dir)) return out;
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) out.push(...walkFiles(full));
    else out.push(full);
  }
  return out;
}

test('formatBlock：不含主机名 / 家目录 / 用户名', () => {
  const block = env.formatBlock(env.snapshot(), { location: '上海市浦东新区', version: VERSION });
  const secrets = [
    ['主机名', os.hostname()],
    ['家目录', os.homedir()],
    ['用户名', process.env.USERNAME || (os.userInfo && os.userInfo().username) || ''],
    ['用户目录', process.env.USERPROFILE || ''],
  ];
  for (const [label, value] of secrets) {
    if (!value || String(value).length < 2) continue;
    assert.equal(block.includes(String(value)), false, `环境块里出现了${label}：${value}`);
  }
  // 顺带钉死：不能有盘符路径、IP、经纬度这种定位信息
  assert.doesNotMatch(block, /[A-Za-z]:\\/);
  assert.doesNotMatch(block, /\b\d{1,3}(\.\d{1,3}){3}\b/);
});

/* ---------------- 地点解析顺序 ---------------- */

test('地点：自动探测只到市 —— 定位再准也不写区县（落点会偏到隔壁区）', () => {
  const probe = require('../src/services/location');
  const cfg = config({ env: { location: '', timezone: '' }, websearch: { enabled: true, city: '', timeoutMs: 8000 } });
  probe._setCacheForTest({ text: '厦门市', source: 'system', accuracyM: 30 });
  try {
    const block = envInfo.systemBlock(cfg, VERSION);
    assert.match(block, /^所在地：厦门市（系统定位，精度约 30 米，只到市）$/m);
    // 实测定位点会落到隔壁区，所以自动探测一个区名都不许出现
    assert.doesNotMatch(block, /同安|思明|湖里|集美|海沧|翔安/, '自动探测不许点名到区');
  } finally {
    probe._clearForTest();
  }
});

test('地点：探测结果里混进街道门牌也要被砍掉', () => {
  const probe = require('../src/services/location');
  const cfg = config({ env: { location: '', timezone: '' }, websearch: { enabled: true, city: '', timeoutMs: 8000 } });
  probe._setCacheForTest({ text: '深圳市南山区粤海街道科技园 1 号', source: 'system', accuracyM: 60 });
  try {
    const block = envInfo.systemBlock(cfg, VERSION);
    assert.match(block, /^所在地：深圳市南山区/m);
    assert.doesNotMatch(block, /科技园|街道|1 号/);
  } finally {
    probe._clearForTest();
  }
});

test('地点：env.autoDetect=false 时不采用探测结果', () => {
  const probe = require('../src/services/location');
  const cfg = config({ env: { location: '', timezone: '', autoDetect: false }, websearch: { enabled: true, city: '', timeoutMs: 8000 } });
  probe._setCacheForTest({ text: '厦门市', source: 'system', accuracyM: 80 });
  try {
    assert.equal(envInfo.resolveLocation(cfg), '');
    assert.doesNotMatch(envInfo.systemBlock(cfg, VERSION), /所在地/);
  } finally {
    probe._clearForTest();
  }
});

test('探测：默认只拼到市，要区得显式 allowDistrict；拼接与括注是纯函数', () => {
  const probe = require('../src/services/location');
  const admin = { province: '福建省', city: '厦门市', district: '同安区' };
  // 默认（自动探测走这条）：只到市，跟精度无关
  assert.equal(probe.composeLocation(admin, 80), '厦门市');
  assert.equal(probe.composeLocation(admin, 50000), '厦门市');
  // 显式要求 + 精度够好，才带区
  assert.equal(probe.composeLocation(admin, 80, { allowDistrict: true }), '厦门市同安区');
  assert.equal(probe.composeLocation(admin, 50000, { allowDistrict: true }), '厦门市');
  assert.equal(probe.composeLocation({ province: '福建省', city: '厦门市' }, 80), '厦门市');
  // 直辖市别拼成「北京市北京市」
  assert.equal(probe.composeLocation({ province: '北京市', city: '北京市', district: '朝阳区' }, 80), '北京市');
  assert.equal(probe.composeLocation({ province: '北京市', city: '北京市', district: '朝阳区' }, 80, { allowDistrict: true }), '北京市朝阳区');
  // 什么都没有就是空串
  assert.equal(probe.composeLocation({}, 80), '');
  assert.equal(probe.composeLocation(null, 80), '');
  // 括注三种来源
  assert.match(probe.noteFor('system', 80), /系统定位，精度约 80 米/);
  assert.match(probe.noteFor('system', 50000), /只到市/);
  assert.match(probe.noteFor('ip', 0), /出口 IP/);
  assert.equal(probe.noteFor('manual', 0), '');
});

test('地点：比「区」更细的地址会被砍掉（红线：最多到区）', () => {
  for (const [input, expected] of [
    ['上海市浦东新区张江路 1 号', '上海市浦东新区'],
    ['北京市海淀区中关村大街 5 号院', '北京市海淀区'],
    ['深圳市南山区粤海街道', '深圳市南山区'],
    ['上海市浦东新区', '上海市浦东新区'],
  ]) {
    assert.equal(envInfo.clampLocation(input), expected, input);
  }
  // 经纬度不进来
  assert.equal(envInfo.clampLocation('31.2304, 121.4737'), '');
});

test('snapshot：字段固定，且没有时间类字段', () => {
  const snap = env.snapshot();
  assert.deepEqual(
    Object.keys(snap).sort(),
    ['arch', 'cpuCores', 'memGB', 'node', 'osName', 'osVersion', 'tz'],
    '字段一旦变多，就得先想清楚是不是又把「此刻」塞进静态块了'
  );
  for (const key of Object.keys(snap)) {
    assert.doesNotMatch(key, /time|date|now|ts$|uptime|clock/i, `快照里不该有时间类字段：${key}`);
  }
  assert.equal(typeof snap.osName, 'string');
  assert.ok(snap.cpuCores > 0);
  assert.ok(snap.memGB > 0);
});

/* ---------------- 不落盘 ---------------- */

test('环境块不会被写进 data/ 下的任何文件', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-env-'));
  try {
    const cfg = config({ paths: { dataDir: dir } });
    const block = envInfo.systemBlock(cfg, VERSION);
    assert.match(block, /<env>/);
    // 完整走一遍拼装：谁要是顺手 mkdir/writeFile，这里就会多出文件来
    const system = buildAt(cfg, new Date(2026, 10, 3, 10, 0, 0), block);
    assert.match(system, /<env>/);
    envInfo.bridgeLine({ bridgeStatus: { online: true, uia: true, ffmpeg: true } });
    assert.deepEqual(walkFiles(dir), [], '环境信息只该在内存里，data/ 下不许落盘');
  } finally {
    fs.rmSync(dir, { recursive: true, force: true, maxRetries: 8, retryDelay: 80 });
  }
});

function containsStoredEnvironment(text, file) {
  // 配置模板的说明会介绍 <env> 标记；只排除说明字段，不放过其他值里的环境内容。
  if (/\.json$/i.test(file)) {
    try {
      text = JSON.stringify(JSON.parse(text), (key, value) => key === '_说明' ? undefined : value);
    } catch { /* 损坏 JSON 仍按原文检查，不能因解析失败放行。 */ }
  }
  return text.includes('<env>') || text.includes('所在地：');
}

test('落盘检测允许模板说明，但仍拦截实际环境信息及损坏 JSON', () => {
  const template = fs.readFileSync(path.join(__dirname, '..', 'config', 'config.example.json'), 'utf8');
  assert.equal(containsStoredEnvironment(template, 'config.json'), false);
  for (const value of ['<env>\n系统：Windows\n</env>', '所在地：测试城市']) {
    assert.equal(containsStoredEnvironment(JSON.stringify({ prompt: value }), 'config.json'), true);
    assert.equal(containsStoredEnvironment(value, 'chat.log'), true);
    assert.equal(containsStoredEnvironment('{"broken":' + value, 'config.json'), true);
  }
});

test('仓库 data/ 里也没有环境块痕迹（真跑过也不许留档）', () => {
  const dataDir = path.join(__dirname, '..', 'data');
  const files = walkFiles(dataDir);
  if (!files.length) return; // 干净检出本来就没有 data/
  const hits = [];
  for (const file of files) {
    if (!/\.(json|jsonl|log|txt|md)$/i.test(file)) continue;
    let text = '';
    try {
      text = fs.readFileSync(file, 'utf8');
    } catch {
      continue;
    }
    if (containsStoredEnvironment(text, file)) hits.push(path.relative(path.join(__dirname, '..'), file));
  }
  assert.deepEqual(hits, [], 'data/ 里出现了环境块内容，说明有地方把它写盘了');
});
