'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createHandler } = require('../server');

function makeResponse() {
  return {
    writableEnded: false,
    destroyed: false,
    writeHead(status, headers) { this.status = status; this.headers = headers; },
    end(body) { this.body = body; this.writableEnded = true; },
  };
}

for (const [kind, handle] of [
  ['synchronous throw', () => { throw new Error('sync failure'); }],
  ['asynchronous rejection', async () => { throw new Error('async failure'); }],
]) {
  test(`createHandler returns the same 500 response for a ${kind}`, async () => {
    const errors = [];
    const handler = createHandler({ logger: { error: (error) => errors.push(error) } }, { handle });
    const response = makeResponse();

    await handler({}, response);

    assert.equal(response.status, 500);
    assert.deepEqual(JSON.parse(response.body), { ok: false, error: 'internal error' });
    assert.equal(errors.length, 1);
    assert.match(errors[0], /未捕获错误/);
  });
}
