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
  assert.deepEqual(h.sent, [{ text: 'Tornado Warning issued A. NWS via mesh relay, unofficial.' }, { card: 'A', replyId: 1 }]);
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
  assert.deepEqual(h.sent.slice(2), [{ text: 'Tornado Warning updated. NWS via mesh relay, unofficial.' }, { card: 'B', replyId: 3 }]);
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
  assert.deepEqual(h.sent, [{ text: 'Tornado Warning issued A. NWS via mesh relay, unofficial.' }]);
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
