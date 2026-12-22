import { test } from 'node:test';
import assert from 'node:assert/strict';
import { Relay, warningText, cancelText, truncateUtf8 } from '../src/relay.mjs';

const T0 = new Date('2026-12-17T17:00:00Z');
const minutes = (n) => new Date(T0.getTime() + n * 60000);
const warning = (id, extra = {}) => ({
  id, event: 'Tornado Warning', headline: `Tornado Warning issued ${id}`, areaDesc: 'Comanche, OK',
  sent: T0.toISOString(), expires: minutes(45).toISOString(), messageType: 'Alert', references: [],
  polygon: [[34.4, -98.6], [34.3, -98.5], [34.6, -98.2]], test: false, ...extra,
});

function harness({ alerts = [], radarAgeS = 60 } = {}) {
  const sent = [];
  const state = { now: T0, alerts, radarAgeS };
  const relay = new Relay({
    fetchAlerts: async () => state.alerts,
    radarStatus: async () => ({ generated: new Date(state.now.getTime() - state.radarAgeS * 1000) }),
    makeCard: async (alert) => ({ media: Uint8Array.of(1), bytes: Uint8Array.of(1), cells: 48, alertId: alert.id }),
    sender: {
      sendText: async (text) => { sent.push({ text }); return sent.length; },
      sendMedia: async (media, replyId, card) => { sent.push({ card: card.alertId, replyId }); return sent.length; },
    },
    now: () => state.now,
    log: () => {},
  }, { events: new Set(['Tornado Warning']), radarEvery: 600, maxRadarAge: 600 });
  return { relay, sent, state };
}

test('a new warning sends its text, then the card as a reply to it', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  assert.deepEqual(h.sent, [{ text: 'Tornado Warning issued A for Comanche, OK. NWS via mesh relay, unofficial.' }, { card: 'A', replyId: 1 }]);
});

test('the card repeats every radarEvery seconds, the text does not', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  h.state.now = minutes(5); await h.relay.tick();
  assert.equal(h.sent.length, 2);
  h.state.now = minutes(10); await h.relay.tick();
  assert.deepEqual(h.sent.slice(2), [{ card: 'A', replyId: 1 }]);
});

test('an update replaces the warning it references', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  h.state.now = minutes(3);
  h.state.alerts = [warning('B', { messageType: 'Update', references: ['A'], headline: 'Tornado Warning updated' })];
  await h.relay.tick();
  assert.deepEqual(h.sent.slice(2), [{ text: 'Tornado Warning updated for Comanche, OK. NWS via mesh relay, unofficial.' }, { card: 'B', replyId: 3 }]);
  h.state.now = minutes(14); await h.relay.tick();
  assert.deepEqual(h.sent.slice(4), [{ card: 'B', replyId: 3 }]); // only B repeats
});

test('a cancellation sends a short text and stops the cards', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  h.state.now = minutes(4);
  h.state.alerts = [warning('C', { messageType: 'Cancel', references: ['A'] })];
  await h.relay.tick();
  assert.deepEqual(h.sent.slice(2), [{ text: 'CANCELLED: Tornado Warning for Comanche, OK. NWS via mesh relay, unofficial.' }]);
  h.state.now = minutes(30); await h.relay.tick();
  assert.equal(h.sent.length, 3);
});

test('nothing more is sent once a warning expires', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  h.state.now = minutes(46); await h.relay.tick();
  assert.equal(h.sent.length, 2);
  assert.equal(h.relay.tracked.size, 0);
});

test('stale radar sends the text but no card, and the card follows once radar is fresh', async () => {
  const h = harness({ alerts: [warning('A')], radarAgeS: 900 });
  await h.relay.tick();
  assert.deepEqual(h.sent, [{ text: 'Tornado Warning issued A for Comanche, OK. NWS via mesh relay, unofficial.' }]);
  h.state.radarAgeS = 120; h.state.now = minutes(1); await h.relay.tick();
  assert.deepEqual(h.sent.slice(1), [{ card: 'A', replyId: 1 }]);
});

test('other events and expired alerts are ignored', async () => {
  const h = harness({ alerts: [warning('W', { event: 'Winter Storm Warning' }), warning('E', { expires: minutes(-1).toISOString() })] });
  await h.relay.tick();
  assert.equal(h.sent.length, 0);
});

test('alerts failing to load do not stop the relay', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  h.relay.deps.fetchAlerts = async () => { throw new Error('offline'); };
  h.state.now = minutes(10); await h.relay.tick();
  assert.deepEqual(h.sent.slice(2), [{ card: 'A', replyId: 1 }]); // the tracked warning carries on
});

test('test alerts say TEST, and text fits the payload', () => {
  assert.match(warningText(warning('T', { test: true, headline: 'Severe Thunderstorm Warning' })), /^TEST Severe/);
  assert.match(cancelText(warning('T', { test: true })), /^TEST CANCELLED/);
  const long = truncateUtf8('é'.repeat(300));
  assert.ok(Buffer.byteLength(long) <= 200 && long.endsWith('…') && !long.slice(0, -1).includes('…'));
});

test('a text that fails to send is retried at the next check, and counts only once sent', async () => {
  const h = harness({ alerts: [warning('A')] });
  const send = h.relay.deps.sender.sendText;
  h.relay.deps.sender.sendText = async () => { throw new Error('radio unplugged'); };
  await h.relay.tick();
  assert.equal(h.sent.length, 0);
  assert.equal(h.relay.tracked.size, 0);
  h.relay.deps.sender.sendText = send;
  h.state.now = minutes(1); await h.relay.tick();
  assert.deepEqual(h.sent, [{ text: 'Tornado Warning issued A for Comanche, OK. NWS via mesh relay, unofficial.' }, { card: 'A', replyId: 1 }]);
});

test('a card that fails to send is retried at the next check', async () => {
  const h = harness({ alerts: [warning('A')] });
  h.relay.deps.sender.sendMedia = async () => { throw new Error('radio busy'); };
  await h.relay.tick();
  assert.equal(h.sent.length, 1);
  h.relay.deps.sender.sendMedia = async (media, replyId, card) => { h.sent.push({ card: card.alertId, replyId }); };
  h.state.now = minutes(1); await h.relay.tick();
  assert.deepEqual(h.sent.slice(1), [{ card: 'A', replyId: 1 }]);
});

test('a restored relay does not announce a warning again and keeps its card schedule', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  const saved = JSON.parse(JSON.stringify(h.relay.snapshot()));
  const h2 = harness({ alerts: [warning('A')] });
  h2.state.now = minutes(4);
  h2.relay.restore(saved, h2.state.now);
  await h2.relay.tick();
  assert.equal(h2.sent.length, 0); // no text again, no card before 10 minutes
  h2.state.now = minutes(10); await h2.relay.tick();
  assert.deepEqual(h2.sent, [{ card: 'A', replyId: 1 }]); // a reply to the original text
});

test('restoring drops warnings that expired meanwhile, and old ids are forgotten after a day', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  const saved = h.relay.snapshot();
  const h2 = harness({ alerts: [] });
  h2.relay.restore(saved, minutes(50));
  assert.equal(h2.relay.tracked.size, 0);
  assert.ok(h2.relay.seen.has('A'));
  h2.state.now = minutes(45 + 24 * 60 + 1); await h2.relay.tick();
  assert.ok(!h2.relay.seen.has('A'));
});

test('the text names the area, and a long area list is cut before the attribution', () => {
  const t = warningText(warning('A', { headline: 'Tornado Warning issued December 22 at 5:17PM CST until December 22 at 5:45PM CST by NWS Norman OK', areaDesc: 'Caddo, OK; Comanche, OK; Cotton, OK; Grady, OK; Kiowa, OK; Stephens, OK; Tillman, OK; Jefferson, OK' }));
  assert.match(t, /by NWS Norman OK for Caddo, OK; Comanche, OK/);
  assert.match(t, /…\. NWS via mesh relay, unofficial\.$/);
  assert.ok(Buffer.byteLength(t) <= 200);
});
