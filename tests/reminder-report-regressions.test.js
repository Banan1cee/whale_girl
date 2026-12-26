'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { ReminderService } = require('../src/services/reminderService');

function setup(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-reminder-report-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const clock = { ms: Date.now() };
  const config = { paths: { dataDir: dir } };
  const make = () => new ReminderService(config, { now: () => clock.ms });
  const svc = make();
  const add = (text = '开会') => svc.add({ wxid: 'wx-test', text, at: clock.ms + 1000 });
  return { clock, svc, make, add };
}

test('报告：损坏主文件从最新备份恢复，已完成的提醒不能重新待发', t => {
  const { clock, svc, make, add } = setup(t);
  const it = add(); clock.ms += 2000; svc.due(); svc.ack(it.id, { ok: true });
  fs.writeFileSync(svc.file, '{broken');
  const restored = make();
  assert.equal(restored.list()[0].status, 'done');
  assert.deepEqual(restored.due(), []);
  restored.add({ wxid: 'wx-test', text: '新提醒', at: clock.ms + 1000 });
  assert.equal(make().list().length, 2);
});

test('报告：主文件与备份都损坏时阻止覆盖；结构错误也能回退备份', t => {
  const { clock, svc, make, add } = setup(t);
  add(); fs.writeFileSync(svc.file, '{"items":null}');
  assert.equal(make().list().length, 1);
  fs.writeFileSync(svc.file + '.bak', 'broken-backup');
  const broken = make();
  assert.throws(() => broken.add({ wxid: 'wx-test', text: '不能覆盖', at: clock.ms + 1000 }), /保存失败/);
  assert.equal(fs.readFileSync(svc.file, 'utf8'), '{"items":null}');
  assert.equal(fs.readFileSync(svc.file + '.bak', 'utf8'), 'broken-backup');
});
