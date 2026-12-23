'use strict';

/**
 * 主人判定的唯一实现（src/core/master.js）：微信里认 wxid，网页等没有稳定 id 的渠道才认昵称；
 * 配了真 wxid 时昵称冒充无效，但 wxid 栏里错填成微信号时要能提示、别把主人永远挡在外面。
 */
const test = require('node:test');
const assert = require('node:assert/strict');

const { matchMaster, masterWarnings, looksLikeWxid, isVerifiedOwner, masterTargetFacts } = require('../src/core/master');

const cfg = (names, wxids) => ({ persona: { master: { names, wxids } } });
const wechat = (senderId, senderName) => ({ platform: 'wechat', senderId, senderName });

test('wxid 对上就是主人，昵称改成什么都认', () => {
  const r = matchMaster(cfg(['阿鲸'], ['wxid_master_test']), wechat('wxid_master_test', '随便改的昵称'));
  assert.equal(r.isMaster, true);
  assert.equal(r.reason, 'wxid');
});

test('配了真 wxid 时，光把昵称改成主人名字冒充不了', () => {
  const r = matchMaster(cfg(['阿鲸'], ['wxid_master_test']), wechat('wxid_fake', '阿鲸'));
  assert.equal(r.isMaster, false);
  assert.equal(r.reason, 'name_blocked');
  assert.equal(r.nameHit, true);
});

test('wxids 错填成微信号（不是 wxid_ 开头）时，昵称还能兜底', () => {
  const r = matchMaster(cfg(['阿鲸'], ['my_own_wechat_id']), wechat('wxid_master_test', '阿鲸'));
  assert.equal(r.isMaster, true);
  assert.equal(r.reason, 'nickname');
  assert.deepEqual(r.hardIds, []);
});

test('联系人搜索字段不能代替绑定的发送者 ID，选择联系人后按完整 ID 认主', () => {
  const contact = { wxid: 'wxid_master_test', wechatId: 'my_own_wechat_id', name: '阿鲸', remark: '测试联系人', label: '联系人标签' };
  const contacts = { get: (id) => (id === contact.wxid ? contact : null), items: [contact] };
  const msg = wechat(contact.wxid, '别的昵称');
  for (const form of [contact.wechatId, contact.name, contact.remark, contact.label]) {
    const unbound = cfg([], [form]);
    assert.equal(matchMaster(unbound, msg, contacts).isMaster, false);
    assert.equal(isVerifiedOwner(unbound, msg, contacts), false);
    assert.equal(masterTargetFacts(unbound, msg.senderId, contacts).verified, false);
  }
  const bound = cfg([], [contact.wxid]);
  assert.equal(matchMaster(bound, msg, contacts).reason, 'wxid');
  assert.equal(isVerifiedOwner(bound, msg, contacts), true);
  assert.equal(masterTargetFacts(bound, msg.senderId, contacts).verified, true);
});

test('一条真 wxid + 一条错填的，仍然只认真 wxid', () => {
  const r = matchMaster(cfg([], ['my_own_wechat_id', 'wxid_master_test']), wechat('wxid_fake', '阿鲸'));
  assert.equal(r.isMaster, false);
});

test('没配主人时谁都不是主人，也不叫主人', () => {
  for (const id of ['wxid_any', '']) {
    const r = matchMaster(cfg([], []), wechat(id, '阿鲸'));
    assert.equal(r.isMaster, false);
  }
});

test('没有稳定 id 的渠道（网页）按昵称认（忽略大小写）', () => {
  const r = matchMaster(cfg(['A-Jing'], ['wxid_master_test']), { platform: 'web', senderId: 'web-u-abc', senderName: 'a-jing' });
  assert.equal(r.isMaster, true);
  assert.equal(r.reason, 'nickname');
});

test('大小写和首尾空格都能容错（昵称列表容易带空格）', () => {
  const r = matchMaster(cfg(['  阿鲸 '], ['  WXID_MASTER_TEST  ']), wechat('wxid_master_test', '阿鲸'));
  assert.equal(r.isMaster, true);
  assert.equal(r.reason, 'wxid');
});

test('wxids 里填微信号会给出人话告警', () => {
  const warn = masterWarnings(cfg(['阿鲸'], ['my_own_wechat_id']));
  assert.equal(warn.length, 1);
  assert.match(warn[0], /不是 wxid/);
});

test('主人 wxid 填成机器人自己的账号时给出提示', () => {
  const warn = masterWarnings({
    persona: { master: { names: [], wxids: ['wxid_master_test_c248'] } },
    wechat: { account: 'wxid_master_test_c248' },
  });
  assert.equal(warn.length, 1);
  assert.match(warn[0], /机器人当前登录的账号/);
});

test('只填昵称时提醒可能被冒充', () => {
  const warn = masterWarnings(cfg(['阿鲸'], []));
  assert.equal(warn.length, 1);
  assert.match(warn[0], /只靠昵称/);
});

test('没配主人时提醒未设置', () => {
  const warn = masterWarnings(cfg([], []));
  assert.equal(warn.length, 1);
  assert.match(warn[0], /还没设置主人/);
});

test('选择式配置的名字和 wxid 成对时没有告警', () => {
  assert.deepEqual(masterWarnings(cfg(['阿鲸'], ['wxid_master_test'])), []);
});

test('选中的多个联系人分别按各自完整 ID 生效，显示微信号不参与授权', () => {
  const config = cfg(['联系人甲', '联系人乙'], ['wxid_test_selected', 'legacy_db_username']);
  config.persona.master.ownerContacts = { entries: [
    { name: '联系人甲', wxid: 'wxid_test_selected', wechatId: 'display_account_one' },
    { name: '联系人乙', wxid: 'legacy_db_username', wechatId: 'display_account_two' },
  ] };
  for (const id of config.persona.master.wxids) {
    assert.equal(isVerifiedOwner(config, wechat(id, '新昵称')), true);
  }
  assert.equal(isVerifiedOwner(config, wechat('display_account_two', '联系人乙')), false);
  config.persona.master.wxids.shift();
  assert.equal(matchMaster(config, wechat('another_account', '联系人乙')).isMaster, false);
  assert.deepEqual(masterWarnings(config), []);
});

test('含有合法后缀的内部 ID 保留全部字符，旧目录值需要重新选择联系人', () => {
  const config = cfg([], ['wxid_test_selected_c248']);
  assert.equal(isVerifiedOwner(config, wechat('wxid_test_selected_c248', '联系人')), true);
  assert.equal(isVerifiedOwner(config, wechat('wxid_test_selected', '联系人')), false);
});

test('looksLikeWxid 认得清 wxid 和微信号', () => {
  assert.equal(looksLikeWxid('wxid_master_test'), true);
  assert.equal(looksLikeWxid('my_own_wechat_id'), false);
  assert.equal(looksLikeWxid('阿鲸'), false);
  assert.equal(looksLikeWxid(''), false);
});
