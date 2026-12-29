
'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {ContactsCache} = require('../src/services/contacts');

const user = n => ({wxid:`fixture-${n}`, name:`name-${n}`});

const {Readable} = require('node:stream');
function routes() {
  const handlers = new Map();
  const router = {get:(p,h)=>handlers.set('GET '+p,h),post:(p,h)=>handlers.set('POST '+p,h),pattern:()=>{}};
  require('../src/http/routes/wechat')(router);
  require('../src/http/routes/bridge')(router);
  return handlers;
}
async function call(handlers, runtime, method, path, body={}, remote='127.0.0.1', token='fixture-token') {
  const req=Readable.from([Buffer.from(JSON.stringify(body))]);
  req.socket={remoteAddress:remote};req.headers={'x-bot-token':token};
  const result={};const res={writeHead:code=>result.code=code,end:text=>result.body=JSON.parse(text)};
  await handlers.get(method+' '+path.split('?')[0])(runtime,req,res,{url:new URL(path,'http://localhost')});
  return result;
}
test('manual refresh heartbeat/ack handshake rejects stale or partial acknowledgements', async () => {
  const h=routes(), contacts=new ContactsCache({});
  const gateway={verifyToken:req=>req.headers['x-bot-token']==='fixture-token', heartbeat:()=>({ok:true})};
  const runtime={contacts,gateways:new Map([['wechat',gateway]]),logger:{info(){}}};
  const refresh=await call(h,runtime,'POST','/api/wechat/contacts/refresh');
  assert.equal(refresh.code,202);
  const id=refresh.body.requestedAt;
  const beat=await call(h,runtime,'POST','/api/bridge/heartbeat');
  assert.equal(beat.body.contactsRefresh,id);
  const sync={account:'fixture',items:[user(1)],refreshRequest:id,complete:false};
  await call(h,runtime,'POST','/api/wechat/contacts/sync',sync);
  assert.equal(contacts.refreshRequestedAt,id);
  await call(h,runtime,'POST','/api/wechat/contacts/sync',{...sync,complete:true,refreshRequest:id-1});
  assert.equal(contacts.refreshRequestedAt,id);
  await call(h,runtime,'POST','/api/wechat/contacts/sync',{...sync,complete:true});
  assert.equal(contacts.refreshRequestedAt,0);
  assert.equal((await call(h,runtime,'GET','/api/wechat/contacts?refreshStatus=1')).body.refreshRequestedAt,0);
  assert.equal((await call(h,runtime,'POST','/api/wechat/contacts/refresh',{},'203.0.113.1')).code,403);
  assert.equal((await call(h,runtime,'POST','/api/wechat/contacts/sync',sync,'127.0.0.1','wrong')).code,403);
});

test('gateway exposes finite polling/inbox metrics without copying arbitrary data', () => {
  const {Gateway}=require('../src/adapters/gateway');
  const gw=new Gateway({platform:'wechat',options:{},bot:{},logger:{},chat:{}});
  gw.heartbeat({listener_metrics:{sessionQueries:3,messageQueries:7,idleSkips:4,querySeconds:0.2,text:'discard'},
    inbox_metrics:{pending:2,uncertain:1,text:'discard',done:-1}});
  const status=gw.status().bridge;
  assert.deepEqual(status.listenerMetrics,{sessionQueries:3,messageQueries:7,idleSkips:4,querySeconds:0.2});
  assert.deepEqual(status.inboxMetrics,{pending:2,uncertain:1});
});

test('完整同步覆盖清空的备注，降级、乱序和无效记录不会伪造唯一目标', () => {
  const cache = new ContactsCache({});
  const a = { ...user(1), name: '同名', remark: '旧备注', relationship: 'friend', wechatId: 'aliasA' };
  const b = { ...user(2), name: '同名' };
  const group = { wxid: 'room@chatroom', name: '群' };
  cache.sync({ account: 'owner', at: 10, items: [a, b, group], complete: true, source: 'database' });
  assert.equal(cache.get('同名'), null);
  cache.sync({ account: 'owner', at: 12, items: [{...a, remark: ''}], source: 'search_fallback', complete: false });
  assert.equal(cache.get(a.wxid).remark, '旧备注');
  assert.equal(cache.get('同名'), null);
  assert.equal(cache.payload().complete, false);
  assert.equal(cache.payload().source, 'search_fallback');
  cache.sync({ account: 'owner', at: 11, items: [a], complete: true });
  assert.equal(cache.updatedAt, 12);
  cache.sync({ account: 'owner', at: 13, items: [{...a, remark: ''}, group,
    {...b, relationship:'deleted'}, {...user(3), relationship:'non_friend'}, user(4)], complete: true });
  assert.equal(cache.get('同名').remark, '');
  assert.equal(cache.get('旧备注'), null);
  const matches = cache.payload({q:'同名'});
  assert.equal(matches.total, 3);
  assert.equal(matches.matched, 1);
  assert.deepEqual(matches.counts, { users: 2, groups: 1, services: 0, unknown: 1, excluded: 2 });
  assert.equal(matches.complete, true);
  cache.sync({ account: 'owner', at: 14, items: [{...a, remark:'新备注'}] });
  assert.equal(cache.get('新备注').wxid, a.wxid);
  assert.equal(cache.get(b.wxid), null);
});

test('刷新确认只接受原账号同一请求的完整新快照，拒绝过期回包', async () => {
  const contacts = new ContactsCache({});
  const gateway = {verifyToken:()=>true, bridge:{accountWxid:'owner', accountOk:true}, bridgeStatus:()=>({online:true})};
  const runtime = {contacts, gateways:new Map([['wechat',gateway]]), logger:{info(){}}};
  const h=routes();
  const request = async () => (await call(h,runtime,'POST','/api/wechat/contacts/refresh')).body.requestedAt;
  const first = await request(), next = await request();
  const send = body => call(h,runtime,'POST','/api/wechat/contacts/sync',{refreshRequest:next,items:[user(1)],account:'owner',complete:true,...body});
  const status = async () => (await call(h,runtime,'GET','/api/wechat/contacts?refreshStatus=1')).body;
  await send({account:'wrong'});
  assert.equal((await status()).refreshRequestedAt,next);
  await send({refreshRequest:first});
  await send({complete:false, source:'search_fallback'});
  assert.equal((await status()).refreshRequestedAt,next);
  assert.equal((await status()).complete,false);
  await send({});
  assert.equal((await status()).refreshCompletedRequest,next);
  assert.equal((await status()).refreshRequestedAt,0);
  assert.equal(contacts.account,'owner');
  assert.equal(contacts.complete,true);
});

test('自定义微信号参与匹配，但公开接口不返回该字段；不完整同步不能以未知状态冒充完整结果', async () => {
  const contacts = new ContactsCache({});
  contacts.sync({account:'current',items:[{...user(1),wechatId:'name-alias'}, user(2)], at:10});
  const runtime={contacts, gateways:new Map()};
  const out = await call(routes(),runtime,'GET','/api/wechat/contacts?q=NAME-ALIAS');
  assert.equal(out.body.matched,1);
  assert.equal(out.body.items[0].wechatId,undefined);
  contacts.sync({account:'current',items:[null, user(2)],at:11,complete:true});
  assert.equal(contacts.complete,false);
  assert.equal(contacts.items.length,2);
});

test('部分快照在条数上限处保留已知联系人，缓存重载后保留本次刷新证据', t => {
  const fs = require('node:fs'), path = require('node:path'), os = require('node:os');
  const dir=fs.mkdtempSync(path.join(os.tmpdir(),'whale-contacts-'));
  t.after(()=>fs.rmSync(dir,{recursive:true,force:true}));
  const cfg = {paths:{dataDir:dir}};
  const contacts=new ContactsCache(cfg);
  contacts.refreshRequestedAt=123;
  contacts.sync({account:'one',at:124,complete:true,source:'database',
    refreshRequest:123,items:Array.from({length:5000},(_,i)=>user(i))});
  const restored=new ContactsCache(cfg);
  assert.equal(restored.refreshCompletedRequest,123);
  assert.equal(restored.complete,true);
  restored.sync({account:'one',at:125,complete:false,items:[user(5001)]});
  assert.ok(restored.get('fixture-4999'));
  assert.equal(restored.complete,false);
  restored.sync({account:'two',at:126,complete:true,items:[user(1)]});
  assert.equal(restored.refreshCompletedRequest,0);
  assert.equal(restored.items.length,1);
});

test('换号期间不给新账号旧通讯录统计或刷新请求，未完成刷新不能算作新账号的结果', async () => {
  const contacts=new ContactsCache({});
  const gateway={verifyToken:()=>true, bridge:{accountWxid:'one',accountOk:true},
    bridgeStatus:()=>({online:true}),heartbeat:()=>({ok:true})};
  const runtime={contacts,gateways:new Map([['wechat',gateway]]),logger:{info(){}}};
  const h=routes();
  contacts.sync({account:'one',items:[user(1)],complete:true});
  const marker=(await call(h,runtime,'POST','/api/wechat/contacts/refresh')).body.requestedAt;
  gateway.bridge.accountWxid='two';
  const status=async()=> (await call(h,runtime,'GET','/api/wechat/contacts?refreshStatus=1')).body;
  const beat=async()=> (await call(h,runtime,'POST','/api/bridge/heartbeat')).body;
  assert.equal((await beat()).contactsRefresh,undefined);
  assert.equal((await status()).total,0);
  assert.equal((await status()).complete,false);
  assert.deepEqual((await call(h,runtime,'GET','/api/wechat/contacts')).body.items,[]);
  contacts.sync({account:'two',items:[user(2)],complete:true,refreshRequest:marker});
  assert.equal((await status()).refreshRequestedAt,0);
  assert.equal((await status()).refreshCompletedRequest,0);
  assert.equal((await status()).total,1);
});
