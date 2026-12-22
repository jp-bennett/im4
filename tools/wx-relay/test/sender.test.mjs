import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { MeshtasticSender } from '../src/senders.mjs';

const script = new URL('../fakes/fake_send.mjs', import.meta.url).pathname;
function sender(mode, timeoutMs = 5000) {
  process.env.FAKE_MODE = mode;
  process.env.FAKE_STATE = join(mkdtempSync(join(tmpdir(), 'wx-')), 'starts');
  const logs = [];
  const s = new MeshtasticSender({ python: process.execPath, script, port: '/dev/ttyACM0', channel: 2, timeoutMs, log: (m) => logs.push(m) });
  return { s, logs };
}

test('sends through the bridge and returns packet ids', async () => {
  const { s } = sender('ok');
  assert.equal(await s.sendText('hello'), 101);
  assert.equal(await s.sendMedia(Uint8Array.of(1, 2), 101), 102);
  s.close();
});

test('a send the bridge refuses fails, and the next one still works', async () => {
  const { s } = sender('ok');
  await assert.rejects(s.sendText('fail'), /radio said no/);
  assert.equal(await s.sendText('hello'), 102);
  s.close();
});

test('a bridge that exits is started again on the next send', async () => {
  const { s, logs } = sender('exit-once');
  assert.equal(await s.sendText('one'), 101);
  await new Promise((r) => setTimeout(r, 200)); // let it exit
  assert.equal(await s.sendText('two'), 201); // second start
  assert.ok(logs.some((m) => /exited/.test(m)));
  s.close();
});

test('a bridge that hangs is killed after the time limit and replaced', async () => {
  const { s, logs } = sender('hang-once', 300);
  await assert.rejects(s.sendText('one'), /did not answer/);
  assert.equal(await s.sendText('two'), 201);
  assert.ok(logs.some((m) => /did not answer/.test(m)));
  s.close();
});
