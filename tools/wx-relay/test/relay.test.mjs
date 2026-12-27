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
  const record = async (media, replyId, card) => {
    if (card.kind === 'outline') sent.push({ [card.cleared ? 'cleared' : 'outline']: card.alertId, replyId });
    else sent.push({ radar: card.alertIds, ...(card.outlines ? { outlines: true } : {}), ...(card.noRadar ? { noRadar: true } : {}) });
    return sent.length;
  };
  const relay = new Relay({
    fetchAlerts: async () => state.alerts,
    radarStatus: async () => ({ generated: new Date(state.now.getTime() - state.radarAgeS * 1000) }),
    makeOutline: async (alert, { cleared = false } = {}) => ({ kind: 'outline', cleared, media: Uint8Array.of(1), bytes: Uint8Array.of(1), cells: 128, alertId: alert.id }),
    makeRadar: async (alerts, status, { outlines = false, area } = {}) => ({
      kind: 'radar', media: Uint8Array.of(2), bytes: Uint8Array.of(2), cells: 48, area: area ?? 'area',
      alertIds: alerts.map((a) => a.id).join(' '), outlines, noRadar: !status,
    }),
    sender: {
      sendText: async (text) => { sent.push({ text }); return sent.length; },
      sendMedia: record,
    },
    now: () => state.now,
    log: () => {},
  }, { events: new Set(['Tornado Warning']), radarEvery: 600, maxRadarAge: 600 });
  return { relay, sent, state, record };
}

const text = (id) => ({ text: `Tornado Warning issued ${id} for Comanche, OK. NWS via mesh relay, unofficial.` });

test('a new warning sends its text, its outline as a reply to it, then a radar card standing alone', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  assert.deepEqual(h.sent, [text('A'), { outline: 'A', replyId: 1 }, { radar: 'A' }]);
});

test('several warnings get one outline each but share one radar card', async () => {
  const h = harness({ alerts: [warning('A'), warning('B')] });
  await h.relay.tick();
  assert.deepEqual(h.sent, [text('A'), text('B'), { outline: 'A', replyId: 1 }, { outline: 'B', replyId: 2 }, { radar: 'A B' }]);
});

test('the radar card repeats every radarEvery seconds; texts and outlines do not', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  h.state.now = minutes(5); await h.relay.tick();
  assert.equal(h.sent.length, 3);
  h.state.now = minutes(10); await h.relay.tick();
  assert.deepEqual(h.sent.slice(3), [{ radar: 'A' }]);
});

test('a new warning gets its outline and a radar card covering it at once, not at the next scheduled one', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  h.state.now = minutes(2);
  h.state.alerts = [warning('A'), warning('B')];
  await h.relay.tick();
  assert.deepEqual(h.sent.slice(3), [text('B'), { outline: 'B', replyId: 4 }, { radar: 'A B' }]);
});

test('an update sends no text: its outline replies to the original text, replacing the old outline', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  h.state.now = minutes(3);
  h.state.alerts = [warning('B', { messageType: 'Update', references: ['A'], headline: 'Tornado Warning updated' })];
  await h.relay.tick();
  assert.deepEqual(h.sent.slice(3), [{ outline: 'B', replyId: 1 }, { radar: 'B' }]);
  h.state.now = minutes(13); await h.relay.tick();
  assert.deepEqual(h.sent.slice(5), [{ radar: 'B' }]);
});

test('an update to a warning the relay never announced sends its text', async () => {
  const h = harness({ alerts: [warning('B', { messageType: 'Update', references: ['A'], headline: 'Tornado Warning updated' })] });
  await h.relay.tick();
  assert.deepEqual(h.sent, [
    { text: 'Tornado Warning updated for Comanche, OK. NWS via mesh relay, unofficial.' }, { outline: 'B', replyId: 1 }, { radar: 'B' },
  ]);
});

test('a cancellation sends a short text, clears the outline, and the radar card shrinks to the warnings left, or stops', async () => {
  const h = harness({ alerts: [warning('A'), warning('B')] });
  await h.relay.tick();
  h.state.now = minutes(4);
  h.state.alerts = [warning('C', { messageType: 'Cancel', references: ['A'] }), warning('B')];
  await h.relay.tick();
  assert.deepEqual(h.sent.slice(5), [{ text: 'CANCELLED: Tornado Warning for Comanche, OK. NWS via mesh relay, unofficial.' }, { cleared: 'A', replyId: 1 }, { radar: 'B' }]);
  h.state.now = minutes(6);
  h.state.alerts = [warning('D', { messageType: 'Cancel', references: ['B'] })];
  await h.relay.tick();
  h.state.now = minutes(30); await h.relay.tick();
  // The last warning gone: one empty card clears the map, then nothing.
  assert.deepEqual(h.sent.slice(8), [{ text: 'CANCELLED: Tornado Warning for Comanche, OK. NWS via mesh relay, unofficial.' }, { cleared: 'B', replyId: 2 }, { radar: '', noRadar: true }]);
});

test('an expired warning clears its outline and the radar, then nothing more', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  h.state.now = minutes(46); await h.relay.tick();
  assert.deepEqual(h.sent.slice(3), [{ cleared: 'A', replyId: 1 }, { radar: '', noRadar: true }]); // clears the map
  h.state.now = minutes(60); await h.relay.tick();
  assert.equal(h.sent.length, 5);
  assert.equal(h.relay.tracked.size, 0);
});

test('a warning without a polygon gets its text only', async () => {
  const h = harness({ alerts: [warning('A', { polygon: null })] });
  await h.relay.tick();
  assert.deepEqual(h.sent, [text('A')]);
});

test('stale radar holds back the radar card, not the text or outline; radar follows once fresh', async () => {
  const h = harness({ alerts: [warning('A')], radarAgeS: 900 });
  await h.relay.tick();
  assert.deepEqual(h.sent, [text('A'), { outline: 'A', replyId: 1 }]);
  h.state.radarAgeS = 120; h.state.now = minutes(1); await h.relay.tick();
  assert.deepEqual(h.sent.slice(2), [{ radar: 'A' }]);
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
  assert.deepEqual(h.sent.slice(3), [{ radar: 'A' }]); // the tracked warning carries on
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
  assert.deepEqual(h.sent, [text('A'), { outline: 'A', replyId: 1 }, { radar: 'A' }]);
});

test('an outline or radar card that fails to send is retried at the next check', async () => {
  const h = harness({ alerts: [warning('A')] });
  h.relay.deps.sender.sendMedia = async () => { throw new Error('radio busy'); };
  await h.relay.tick();
  assert.equal(h.sent.length, 1);
  h.relay.deps.sender.sendMedia = h.record;
  h.state.now = minutes(1); await h.relay.tick();
  assert.deepEqual(h.sent.slice(1), [{ outline: 'A', replyId: 1 }, { radar: 'A' }]);
});

test('a restored relay does not send a warning or its outline again, and keeps the radar schedule', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  const saved = JSON.parse(JSON.stringify(h.relay.snapshot()));
  const h2 = harness({ alerts: [warning('A')] });
  h2.state.now = minutes(4);
  h2.relay.restore(saved, h2.state.now);
  await h2.relay.tick();
  assert.equal(h2.sent.length, 0);
  h2.state.now = minutes(10); await h2.relay.tick();
  assert.deepEqual(h2.sent, [{ radar: 'A' }]);
});

test('state saved by the earlier version restores too', async () => {
  const old = { seen: [['A', minutes(45).getTime()]], tracked: [{ alert: warning('A'), textId: 1, lastCard: T0.getTime() }] };
  const h = harness({ alerts: [warning('A')] });
  h.state.now = minutes(1);
  h.relay.restore(old, h.state.now);
  await h.relay.tick();
  assert.deepEqual(h.sent, [{ radar: 'A' }]); // outline counted as sent; radar sent as there was none yet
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

test('test alerts say TEST, and text fits the payload', () => {
  assert.match(warningText(warning('T', { test: true, headline: 'Severe Thunderstorm Warning' })), /^TEST Severe/);
  assert.match(cancelText(warning('T', { test: true })), /^TEST CANCELLED/);
  const long = truncateUtf8('é'.repeat(300));
  assert.ok(Buffer.byteLength(long) <= 200 && long.endsWith('…') && !long.slice(0, -1).includes('…'));
});

test('the text names the area, and a long area list is cut before the attribution', () => {
  const t = warningText(warning('A', { headline: 'Tornado Warning issued December 22 at 5:17PM CST until December 22 at 5:45PM CST by NWS Norman OK', areaDesc: 'Caddo, OK; Comanche, OK; Cotton, OK; Grady, OK; Kiowa, OK; Stephens, OK; Tillman, OK; Jefferson, OK' }));
  assert.match(t, /by NWS Norman OK for Caddo, OK; Comanche, OK/);
  assert.match(t, /…\. NWS via mesh relay, unofficial\.$/);
  assert.ok(Buffer.byteLength(t) <= 200);
});

test('with texts off, only radar cards go out, carrying the outlines', async () => {
  const h = harness({ alerts: [warning('A')] });
  h.relay.config.texts = false;
  await h.relay.tick();
  assert.deepEqual(h.sent, [{ radar: 'A', outlines: true }]);
  h.state.now = minutes(2);
  h.state.alerts = [warning('B', { messageType: 'Update', references: ['A'] }), warning('C')];
  await h.relay.tick();
  assert.deepEqual(h.sent.slice(1), [{ radar: 'B C', outlines: true }]);
  h.state.now = minutes(5);
  h.state.alerts = [warning('D', { messageType: 'Cancel', references: ['B'] }), warning('C')];
  await h.relay.tick();
  assert.deepEqual(h.sent.slice(2), [{ radar: 'C', outlines: true }]);
});

test('with texts off and stale radar, a changed set of warnings still gets an outlines-only card, once', async () => {
  const h = harness({ alerts: [warning('A')], radarAgeS: 900 });
  h.relay.config.texts = false;
  await h.relay.tick();
  assert.deepEqual(h.sent, [{ radar: 'A', outlines: true, noRadar: true }]);
  h.state.now = minutes(1); await h.relay.tick();
  assert.equal(h.sent.length, 1); // radar still stale: nothing new to show
  h.state.radarAgeS = 60; h.state.now = minutes(2); await h.relay.tick();
  assert.deepEqual(h.sent.slice(1), [{ radar: 'A', outlines: true }]); // fresh radar follows at once
});

test('an outline whose warning expired while the relay was stopped is cleared after the restart', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  const saved = JSON.parse(JSON.stringify(h.relay.snapshot()));
  const h2 = harness({ alerts: [] });
  h2.state.now = minutes(50);
  h2.relay.restore(saved, h2.state.now);
  await h2.relay.tick();
  assert.deepEqual(h2.sent, [{ cleared: 'A', replyId: 1 }, { radar: '', noRadar: true }]);
});

test('an outline clear that fails is retried, and survives a restart', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  const send = h.relay.deps.sender.sendMedia;
  h.relay.deps.sender.sendMedia = async () => { throw new Error('radio busy'); };
  h.state.now = minutes(46); await h.relay.tick();
  const saved = JSON.parse(JSON.stringify(h.relay.snapshot()));
  const h2 = harness({ alerts: [] });
  h2.state.now = minutes(47);
  h2.relay.restore(saved, h2.state.now);
  await h2.relay.tick();
  assert.deepEqual(h2.sent.slice(0, 1), [{ cleared: 'A', replyId: 1 }]);
  h2.state.now = minutes(48); await h2.relay.tick();
  assert.equal(h2.sent.filter((e) => e.cleared).length, 1); // sent once
  h.relay.deps.sender.sendMedia = send;
});

test('an update replaces the outline and clears nothing', async () => {
  const h = harness({ alerts: [warning('A')] });
  await h.relay.tick();
  h.state.now = minutes(3);
  h.state.alerts = [warning('B', { messageType: 'Update', references: ['A'] })];
  await h.relay.tick();
  assert.equal(h.sent.filter((e) => e.cleared).length, 0);
});

test('cards-only mode sends no outline clears: the radar card carries the outlines', async () => {
  const h = harness({ alerts: [warning('A')] });
  h.relay.config.texts = false;
  await h.relay.tick();
  h.state.now = minutes(46); await h.relay.tick();
  assert.equal(h.sent.filter((e) => e.cleared || e.outline).length, 0);
});

test('texts fit the channel: on a signed channel a long warning text is shortened to 166 bytes, attribution kept', () => {
  const long = warning('A', { headline: 'Tornado Warning issued December 22 at 5:17PM CST until December 22 at 5:45PM CST by NWS Norman OK', areaDesc: 'Caddo, OK; Comanche, OK; Cotton, OK; Grady, OK; Kiowa, OK' });
  assert.ok(Buffer.byteLength(warningText(long)) > 166);
  const t = warningText(long, 166);
  assert.ok(Buffer.byteLength(t) <= 166);
  assert.match(t, /…\. NWS via mesh relay, unofficial\.$/);
});

test('the relay sends texts within its configured text limit', async () => {
  const h = harness({ alerts: [warning('A', { headline: 'Tornado Warning issued December 22 at 5:17PM CST until December 22 at 5:45PM CST by NWS Norman OK', areaDesc: 'Caddo, OK; Comanche, OK; Cotton, OK; Grady, OK; Kiowa, OK' })] });
  h.relay.config.textLimit = 166;
  await h.relay.tick();
  assert.ok(Buffer.byteLength(h.sent[0].text) <= 166);
});
