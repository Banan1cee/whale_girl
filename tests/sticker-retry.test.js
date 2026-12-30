'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { loadConfig } = require('../src/infra/config');
const { StickerService } = require('../src/services/stickerService');
const { ContactsCache } = require('../src/services/contacts');
const stickers = require('../src/adapters/stickers');
const { isPluginTaskAuthorized } = require('../src/services/pluginTaskAuthorization');
const GIF = Buffer.from('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==', 'base64');
const DAY = 86_400_000;
const before = { phase: 'open', reason: 'open_failed', attachmentStarted: false,
  submitAttempted: false, draftMayRemain: false };
const conflict = { ...before, phase: 'resolve', reason: 'ambiguous_title' };
const sender = 'fixture-sender';
const target = 'fixture-peer';
const grant = {pluginId:'fixture-plugin', pluginHash:'a'.repeat(64), pluginEpoch:'epoch-1',
  pluginAuthRevision:'version-1', pluginCalls:['message.sendImage@1'], pluginCall:'message.sendImage@1'};

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-sticker-retry-'));
  const config = loadConfig({ root, env: {} });
  config.features.stickers = true;
  config.sticker.mode = 'category';
  config.root = root;
  const contacts = new ContactsCache(config);
  const state = { root, config, contacts, now: 1800000000000, account: sender, approved: true };
  const dir = stickers.stickerDir(config, root);
  const file = path.join(dir, '梗Wiki', 'original.gif');
  fs.mkdirSync(path.dirname(file), { recursive:true });
  fs.writeFileSync(file, GIF);
  state.file = file;
  state.sync = (remark = '唯一备注', extra = [], complete = true) => {
    contacts.sync({account:state.account, at:state.now, items:[
      {wxid:target, name:'同名', remark}, ...extra,
    ], complete, source:complete ? 'database' : 'search_fallback', refreshRequest:contacts.refreshRequestedAt});
  };
  state.sync();
  const instances = [];
  state.restart = () => {
    const service = new StickerService(config, {now:()=>state.now, account:()=>state.account,
      contacts, rng:()=>0});
    service.pluginAllowed = job => isPluginTaskAuthorized({
      current: flow => state.approved && flow.authRevision === grant.pluginAuthRevision
        && flow.epoch === grant.pluginEpoch && flow.packageHash === grant.pluginHash ? flow : null,
    }, job);
    instances.push(service);
    state.service = service;
    return service;
  };
  state.fail = (delivery = before, status = 'failed', local = false) => {
    const service = state.service;
    const job = local ? service.enqueueFile(file, target, '同名', grant)
      : service.enqueueImage(file, '同名', grant, target);
    service.claim(job.id);
    service.ack(job.id, status, 'sensitive-error-marker', delivery || undefined);
    return job.id;
  };
  state.restart();
  t.after(async () => {
    for (const service of instances) await service.stop();
    fs.rmSync(root, {recursive:true,force:true,maxRetries:6,retryDelay:60});
  });
  return state;
}

test('同名仅在原账号本次完整刷新找到唯一备注后才能手动补发，刷新和重启都不发送', t => {
  const f = fixture(t);
  const dup = [{wxid:'other-peer',name:'同名'}];
  f.sync('', dup);
  const id = f.fail(conflict);
  const service = f.restart();
  const row = () => service.recentDeliveries().items[0];
  assert.equal(row().canRetry, false);
  assert.equal(row().blocked, 'refresh_required');
  assert.throws(()=>service.retryImage(id,id), {statusCode:409});
  f.contacts.refreshRequestedAt = ++f.now;
  f.contacts.refreshAccount = sender;
  f.sync('唯一新备注',dup,false);
  assert.equal(row().canRetry,false);
  f.sync('',dup);
  assert.equal(row().blocked,'ambiguous_title');
  f.contacts.refreshRequestedAt = ++f.now;
  f.sync('唯一新备注',dup);
  assert.equal(row().canRetry,true);
  assert.equal(row().label,'唯一新备注');
  assert.deepEqual(service.pending(), []);
  const retry = service.retryImage(id,id);
  assert.notEqual(retry.id,id);
  assert.equal(retry.status,'queued');
  assert.equal(row().status,'queued');
  assert.throws(()=>service.retryImage(id,id), {statusCode:409});
  assert.equal(service.pending().length,1);
  const child = service.claim(retry.id);
  assert.equal(child.chatUsername,target);
  assert.equal(child.chat,'唯一新备注');
  assert.equal(child.pluginId,grant.pluginId);
  assert.deepEqual(fs.readFileSync(child.path), GIF);
  assert.throws(()=>service.claim(child.id), {statusCode:409});
  service.ack(child.id,'confirmed');
  assert.equal(row().status,'confirmed');
  assert.equal(row().canRetry,false);
  assert.throws(()=>f.restart().retryImage(id,id));
  assert.equal(fs.existsSync(path.join(f.config.paths.dataDir,'care-state.json')),false);
});

test('24 小时从首次明确失败起算，超过 50 条后仍可查，过期保留原图', t => {
  const f = fixture(t);
  const start = f.now;
  const id = f.fail();
  for (let i = 0; i < 52; i++) {
    f.now++;
    f.fail();
  }
  const service = f.restart();
  assert.equal(service.recentDeliveries().items.length,53);
  f.now = start + DAY - 60_000;
  const retry = service.retryImage(id,id);
  service.claim(retry.id);
  service.ack(retry.id,'failed','',before);
  assert.throws(()=>service.retryImage(id,id), {statusCode:409});
  const row = service.recentDeliveries().items.find(r=>r.id===id);
  assert.equal(row.attemptId,retry.id);
  assert.equal(row.expiresAt,start+DAY);
  assert.equal(row.canRetry,true);
  f.now = start + DAY;
  assert.throws(()=>service.retryImage(id,retry.id));
  assert.equal(service.recentDeliveries().items.some(r=>r.id===id),false);
  assert.deepEqual(fs.readFileSync(f.file),GIF);
});

test('已触碰附件、提交不明、旧回执和草稿均不开放补发', t => {
  const f = fixture(t);
  for (const [delivery, status] of [
    [null,'failed'], [{...before,attachmentStarted:true},'failed'],
    [{...before,submitAttempted:true},'failed'], [{...before,draftMayRemain:true},'failed'],
    [{...before,phase:'submit'},'failed'], [before,'unconfirmed'], [before,'cancelled'],
    [{...before,phase:'receipt',reason:'receipt_missing'},'failed'],
  ]) {
    const id = f.fail(delivery,status);
    assert.throws(()=>f.service.retryImage(id,id));
    const row = f.service.recentDeliveries().items.find(item=>item.id===id);
    assert.equal(row.canRetry,false);
    assert.equal(f.service.pending().length,0);
  }
});

test('补发请求建单、领取后任一阶段崩溃，重启都不会重放或再次开放', t => {
  const f = fixture(t);
  for (const claim of [false,true]) {
    const id = f.fail();
    const retry = f.service.retryImage(id,id);
    if (claim) f.service.claim(retry.id);
    const restarted = f.restart();
    assert.equal(restarted.pending().length,0);
    const row = restarted.recentDeliveries().items.find(item=>item.id===id);
    assert.equal(row.status,'unconfirmed');
    assert.equal(row.canRetry,false);
    assert.throws(()=>restarted.retryImage(id,id));
  }
});

test('切号、授权变动、发送策略、开关和文件替换在建单与领取前都受到检查', t => {
  const f = fixture(t);
  const id = f.fail();
  const service = f.restart();
  f.account='other-sender';
  assert.deepEqual(service.recentDeliveries().items,[]);
  assert.throws(()=>service.retryImage(id,id));
  f.account=sender;
  f.approved=false;
  assert.throws(()=>service.retryImage(id,id));
  f.approved=true;
  f.config.wechat.whitelistOnly=true;
  f.config.care.whitelist=[];
  assert.throws(()=>service.retryImage(id,id));
  f.config.wechat.whitelistOnly=false;
  f.config.features.stickers=false;
  assert.throws(()=>service.retryImage(id,id));
  f.config.features.stickers=true;
  fs.writeFileSync(f.file, Buffer.concat([GIF, Buffer.from('other')]));
  assert.equal(service.recentDeliveries().items[0].blocked, 'image_unavailable');
  assert.throws(()=>service.retryImage(id,id));
  fs.writeFileSync(f.file,GIF);
  const retry = service.retryImage(id,id);
  fs.writeFileSync(f.file, Buffer.concat([GIF, Buffer.from('other')]));
  assert.throws(()=>service.claim(retry.id));
  assert.equal(service.pending().length,0);
  fs.writeFileSync(f.file,GIF);
  const next = f.fail();
  const second = service.retryImage(next,next);
  f.approved=false;
  assert.throws(()=>service.claim(second.id));
  assert.equal(service.pending().length,0);
});

test('插件本地文件丢失源路径时只复用受管副本，记录不保存原始异常、令牌或绝对路径', t => {
  const f = fixture(t);
  const id = f.fail(before,'failed',true);
  fs.unlinkSync(f.file);
  const restarted = f.restart();
  const data = path.join(f.config.paths.dataDir,'sticker-deliveries');
  const persisted = fs.readdirSync(data).map(file=>fs.readFileSync(path.join(data,file),'utf8')).join('');
  assert.doesNotMatch(persisted,/sensitive-error-marker|prompt|accessToken|whale-sticker-retry-/);
  const retry = restarted.retryImage(id,id);
  const item = restarted.claim(retry.id);
  assert.ok(item.path.includes('.plugin-outbox'));
  assert.deepEqual(fs.readFileSync(item.path),GIF);
});

test('普通配图重启补发不重新调用计划函数，也不读取搭话状态', t => {
  const f = fixture(t);
  stickers.upload(f.config,f.root,'happy',[{name:'a.gif',data:GIF.toString('base64')}]);
  const job = f.service.plan({platform:'wechat',chatId:target,chatTitle:'同名'},'开心');
  f.service.claim(job.id);
  f.service.ack(job.id,'failed','',before);
  const service = f.restart();
  service.plan = () => assert.fail('补发不重新选图');
  const other = service.retryImage(job.id,job.id);
  const claim = service.claim(other.id);
  assert.equal(claim.path,job.path);
  assert.equal(claim.contentHash,job.contentHash);
  assert.equal(claim.pluginId,undefined);
  assert.equal(claim.chatUsername,target);
  service.ack(other.id,'confirmed');
  assert.equal(service.recentDeliveries().items[0].status,'confirmed');
});

test('补发写入失败时不保留排队任务，错误里不泄漏磁盘路径', t => {
  const f=fixture(t);
  const id=f.fail();
  f.service.history.reserve=()=>{ throw new Error('sensitive-path'); };
  assert.throws(()=>f.service.retryImage(id,id), {statusCode:503});
  assert.deepEqual(f.service.pending(),[]);
});

test('缓存文件即使同名、同长度也不能替代插件原件', t => {
  const f = fixture(t);
  const local = f.service.enqueueFile(f.file, target, '同名', grant);
  f.service.claim(local.id);
  f.service.ack(local.id,'failed','',before);
  const other = Buffer.from(GIF);
  other[10] ^= 1;
  fs.writeFileSync(local.path, other);
  assert.throws(()=>f.service.enqueueFile(f.file, target, '同名', grant));
  assert.equal(f.service.recentDeliveries().items[0].blocked,'image_unavailable');
  const {saveImage} = require('../src/services/remoteImage');
  const root = stickers.stickerDir(f.config,f.root);
  const image = {body:GIF,ext:'.gif',sha256:local.contentHash};
  fs.writeFileSync(saveImage(root,image),other);
  assert.throws(()=>saveImage(root,image), {code:'image_cache_invalid'});
  assert.deepEqual(f.service.pending(),[]);
});
