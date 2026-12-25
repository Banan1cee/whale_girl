
'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {ContactsCache} = require('../src/services/contacts');
const {hostCall} = require('../src/services/features/hostCall');
const user = n => ({wxid:`fixture-${n}`, name:`name-${n}`});
test('partial sync merges same-account records; complete empty and account switch replace', async () => {
  const contacts = new ContactsCache({});
  const runtime = {contacts};
  await hostCall(runtime, 'contacts.sync@1', {account:'fixture-a',items:Array.from({length:100},(_,i)=>user(i))});
  await hostCall(runtime, 'contacts.sync@1', {account:'fixture-a',items:[{...user(0),name:'changed'}], complete:false});
  assert.equal(contacts.items.length,100);
  assert.equal(contacts.get('fixture-0').name,'changed');
  contacts.sync({account:'fixture-a',items:[], complete:false});
  assert.equal(contacts.items.length,100);
  contacts.sync({account:'fixture-b',items:[user(101)], complete:false});
  assert.equal(contacts.items.length,1);
  contacts.sync({account:'fixture-b',items:[], complete:true});
  assert.equal(contacts.items.length,0);
});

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

test('partial rows retain missing remarks/aliases while complete rows can clear them', () => {
  const c=new ContactsCache({});
  c.sync({account:'fixture',items:[{...user(1),remark:'saved remark',wechatId:'saved-alias'}]});
  c.sync({account:'fixture',items:[{wxid:'fixture-1'}],complete:false});
  assert.equal(c.get('fixture-1').name,'name-1');
  assert.equal(c.get('fixture-1').remark,'saved remark');
  assert.equal(c.get('fixture-1').wechatId,'saved-alias');
  c.sync({account:'fixture',items:[user(1)],complete:true});
  assert.equal(c.get('fixture-1').remark,'');
  assert.equal(c.get('fixture-1').wechatId,undefined);
});
