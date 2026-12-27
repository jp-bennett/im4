// The relay in the alerts protocol (WeatherAndAlerts, protobufs PR #1245).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { Relay } from '../src/relay.mjs';
import { alertIdOf } from '../src/alerts.mjs';

const T0 = new Date('2026-12-17T17:00:00Z');
const minutes = (n) => new Date(T0.getTime() + n * 60000);
const warning = (id, extra = {}) => ({
  id, event: 'Tornado Warning', headline: `Tornado Warning issued ${id}`, areaDesc: 'Comanche, OK',
  sent: T0.toISOString(), expires: minutes(45).toISOString(), messageType: 'Alert', references: [],
  polygon: [[34.4, -98.6], [34.3, -98.5], [34.6, -98.2]], test: false,
  vtec: `/O.NEW.KOUN.TO.W.00${id.charCodeAt(0)}.261217T1700Z-261217T1745Z/`, ...extra,
});
const hex = (n) => (n >>> 0).toString(16).padStart(8, '0');

function harness({ alerts = [], radarAgeS = 60, texts = true } = {}) {
  const sent = [];
  const state = { now: T0, alerts, radarAgeS };
  const record = async (media, replyId, card) => {
    if (card.kind === 'alert') sent.push({ alert: card.m.alert.id, id: hex(card.m.alertId), cancelled: card.m.cancelled, textId: card.m.textId });
    else if (card.kind === 'outline') sent.push({ outline: card.alertId });
    else sent.push({ radar: card.alertIds.map(hex).join(' ') });
    return sent.length;
  };
  const relay = new Relay({
    fetchAlerts: async () => state.alerts,
    radarStatus: async () => ({ generated: new Date(state.now.getTime() - state.radarAgeS * 1000) }),
    makeOutline: async (alert) => ({ kind: 'outline', media: Uint8Array.of(1), bytes: Uint8Array.of(1), cells: 128, alertId: alert.id }),
    makeAlert: async (alert, m) => ({ kind: 'alert', media: Uint8Array.of(3), fields: { revision: 1 }, m }),
    makeRadar: async (alerts, status, { alertIds = [], area } = {}) => ({
      kind: 'radar', media: Uint8Array.of(2), bytes: Uint8Array.of(2), cells: 48, area: area ?? 'area', alertIds,
    }),
    sender: {
      sendText: async (text) => { sent.push({ text: text.slice(0, 30) }); return sent.length; },
      sendMedia: record,
    },
    now: () => state.now,
    log: () => {},
  }, { events: new Set(['Tornado Warning']), radarEvery: 600, maxRadarAge: 600, texts, protocol: 'alerts' });
  return { relay, sent, state, record };
}

const idA = hex(alertIdOf(warning('A')).alertId);

test('a new warning: its text, then its alert linked to the text, then a radar layer naming it; no outline card', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  assert.deepEqual(h.sent, [
    { text: 'Tornado Warning issued A for C' },
    { alert: 'A', id: idA, cancelled: false, textId: 1 },
    { radar: idA },
  ]);
});

test('an update sends no text, only its alert, with the same id', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  h.state.now = minutes(5);
  h.state.alerts = [warning('B', { messageType: 'Update', references: ['A'], sent: minutes(5).toISOString(),
    vtec: '/O.CON.KOUN.TO.W.0065.000000T0000Z-261217T1745Z/' })];
  await h.relay.tick();
  assert.deepEqual(h.sent.slice(3, 4), [{ alert: 'B', id: idA, cancelled: false, textId: undefined }]);
  assert.ok(!h.sent.slice(3).some((e) => e.text));
});

test('a cancellation: its short text, then its alert, cancelled and linked to that text; then an empty radar layer', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  h.state.now = minutes(5);
  h.state.alerts = [warning('C', { messageType: 'Cancel', references: ['A'], vtec: '/O.CAN.KOUN.TO.W.0065.000000T0000Z-261217T1745Z/' })];
  await h.relay.tick();
  assert.deepEqual(h.sent.slice(3), [
    { text: 'CANCELLED: Tornado Warning for' },
    { alert: 'C', id: idA, cancelled: true, textId: 4 },
    { radar: '' },
  ]);
});

test('with texts off, alerts go out with no text and no text_id', async () => {
  const h = harness({ alerts: [warning('A')], texts: false });
  await h.relay.tick();
  assert.deepEqual(h.sent, [{ alert: 'A', id: idA, cancelled: false, textId: undefined }, { radar: idA }]);
});

test('two relays of the same warning send the same id', async () => {
  const one = harness({ alerts: [warning('A')], texts: false }), two = harness({ alerts: [warning('A', { id: 'urn:other-copy' })], texts: false });
  await one.relay.tick(); await two.relay.tick();
  assert.equal(one.sent[0].id, two.sent[0].id);
});

test('an alert that fails to send is retried in order, and waits across a restart', async () => {
  const h = harness({ alerts: [warning('A'), warning('B')], texts: false });
  h.relay.deps.sender.sendMedia = async () => { throw new Error('radio busy'); };
  await h.relay.tick();
  const saved = JSON.parse(JSON.stringify(h.relay.snapshot()));
  assert.equal(saved.outbox.length, 2);
  const h2 = harness({ alerts: [warning('A'), warning('B')], texts: false });
  h2.state.now = minutes(1);
  h2.relay.restore(saved, h2.state.now);
  await h2.relay.tick();
  assert.deepEqual(h2.sent.filter((e) => e.alert).map((e) => e.alert), ['A', 'B']);
});
