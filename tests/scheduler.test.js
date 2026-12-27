'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { Scheduler } = require('../src/infra/scheduler');

function fakeClock() {
  let now = 0;
  let seq = 0;
  const timers = new Map();
  const clock = {
    now: () => now,
    pending: () => timers.size,
    timers: {
      setTimeout(fn, ms) {
        const timer = { id: ++seq, at: now + Math.max(0, Number(ms) || 0), fn, unref() { return timer; } };
        timers.set(timer.id, timer);
        return timer;
      },
      clearTimeout(timer) {
        if (timer) timers.delete(timer.id);
      },
    },
    async advance(ms) {
      const end = now + Math.max(0, Number(ms) || 0);
      for (;;) {
        const due = [...timers.values()].filter((t) => t.at <= end).sort((a, b) => a.at - b.at)[0];
        if (!due) break;
        timers.delete(due.id);
        now = due.at;
        due.fn();
        // 让 async fn 的 finally 跑完，下一轮才能看到 running=false
        await new Promise((resolve) => setImmediate(resolve));
      }
      now = end;
      await new Promise((resolve) => setImmediate(resolve));
    },
  };
  return clock;
}

test('定时器：跨越最大延迟的任务按实际到期时间调度，分段等待可取消', async () => {
  const clock = fakeClock();
  const scheduler = new Scheduler({ now: clock.now, timers: clock.timers });
  const delay = 30 * 86400000;
  const fired = [];
  scheduler.at('once', new Date(delay), () => fired.push('once'));
  scheduler.at('cancelled', delay, () => fired.push('cancelled'));
  scheduler.every('repeat', delay, () => fired.push('repeat'));
  await clock.advance(0x7fffffff);
  assert.deepEqual(fired, []);
  assert.ok(scheduler.list().every(job => job.nextAt === delay));
  assert.equal(scheduler.cancel('cancelled'), true);
  await clock.advance(delay - 0x7fffffff);
  assert.deepEqual(fired, ['once', 'repeat']);
  await clock.advance(delay);
  assert.deepEqual(fired, ['once', 'repeat', 'repeat']);
  scheduler.stopAll();
  assert.equal(clock.pending(), 0);
});

test('定时器：执行中的一次性任务不能注销后来注册的同名任务', async () => {
  const clock = fakeClock();
  const scheduler = new Scheduler({ now: clock.now, timers: clock.timers });
  const calls = [];
  scheduler.at('once', 10, () => {
    calls.push(1);
    scheduler.at('once', 20, () => calls.push(2));
  });
  await clock.advance(21);
  assert.deepEqual(calls, [1, 2]);
  assert.deepEqual(scheduler.list(), []);
});
