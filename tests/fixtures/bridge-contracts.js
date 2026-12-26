'use strict';

// Keep the Node producers real so Python checks the payload that actually crosses the boundary.
const fs = require('node:fs');
const path = require('node:path');
const { StickerService } = require('../../src/services/stickerService');
const { Bot } = require('../../src/pipeline/bot');
const { Gateway } = require('../../src/adapters/gateway');
const { DEFAULT_CONFIG } = require('../../src/infra/config');

async function main(input) {
  if (input.kind === 'image') {
    const source = path.join(input.root, 'source.gif');
    fs.writeFileSync(source, Buffer.from('R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7', 'base64'));
    const config = { root: input.root, env: input.env, paths: input.paths,
      features: { stickers: true }, sticker: { dir: input.dir } };
    return new StickerService(config).enqueueFile(source, 'peer', 'Peer');
  }
  const bot = { config: DEFAULT_CONFIG, finalize: (_, reply) => [reply],
    failureReply: Bot.prototype.failureReply };
  const failure = Bot.prototype.finishFailure.call(bot, {}, new Error('fixture failure'));
  const results = {
    failure,
    normal: { action: 'reply', reply: '中文🐋', bubbles: ['中文🐋'] },
    command: { action: 'reply', reply: '命令结果', commandType: 'status' },
    separate: { action: 'reply', reply: '独立文字', separateText: true },
  };
  const replies = {};
  for (const [name, result] of Object.entries(results)) {
    bot.handle = async () => result;
    const gateway = new Gateway({ platform: 'wechat', bot, options: { enabled: true } });
    replies[name] = await gateway.handleInbound({ chat_id: 'peer', sender_id: 'peer',
      chat_type: 'private', text: '你好' }, { local: true });
  }
  return replies;
}

main(JSON.parse(fs.readFileSync(0, 'utf8'))).then(result => {
  process.stdout.write(JSON.stringify(result));
}).catch(error => { console.error(error); process.exitCode = 1; });
