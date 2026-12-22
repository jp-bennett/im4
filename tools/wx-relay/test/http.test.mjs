import { test } from 'node:test';
import assert from 'node:assert/strict';
import { retrying } from '../src/http.mjs';

const ok = () => new Response('fine', { status: 200 });
const status = (s) => new Response('busy', { status: s });
const dropped = () => { const e = new TypeError('fetch failed'); e.cause = { code: 'UND_ERR_SOCKET' }; throw e; };
function scripted(...steps) {
  const calls = [];
  return { calls, fetch: async (url) => { calls.push(url); return steps[calls.length - 1](); } };
}

test('a dropped connection is retried', async () => {
  const s = scripted(dropped, ok);
  const res = await retrying(s.fetch, { delayMs: 1 })('u');
  assert.equal(res.status, 200);
  assert.equal(s.calls.length, 2);
});

test('a 503 is retried, a 404 is not', async () => {
  const a = scripted(() => status(503), ok);
  assert.equal((await retrying(a.fetch, { delayMs: 1 })('u')).status, 200);
  const b = scripted(() => status(404), ok);
  assert.equal((await retrying(b.fetch, { delayMs: 1 })('u')).status, 404);
  assert.equal(b.calls.length, 1);
});

test('it gives up after the last try with the last error or answer', async () => {
  const a = scripted(dropped, dropped, dropped, ok);
  await assert.rejects(retrying(a.fetch, { delayMs: 1, tries: 3 })('u'), /fetch failed/);
  assert.equal(a.calls.length, 3);
  const b = scripted(() => status(502), () => status(502));
  assert.equal((await retrying(b.fetch, { delayMs: 1, tries: 2 })('u')).status, 502);
});
