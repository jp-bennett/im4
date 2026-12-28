import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { encodePublicAlert, encodeMapLayer, vtecKey, alertIdOf, publicAlertFor, leadingSentences, ID_SOURCE, STATUS, TORNADO, DAMAGE } from '../src/alerts.mjs';
import { hazardsOf } from '../src/nws.mjs';
import { payloadLimit } from '../src/packet.mjs';

// Expected bytes come from the protobuf code generated from the draft
// weather_and_alerts.proto (make_alert_fixtures.py).
const fixtures = JSON.parse(readFileSync(new URL('./alert_fixtures.json', import.meta.url)));
const hex = (b) => Buffer.from(b).toString('hex');

for (const c of fixtures.alerts) {
  test(`PublicAlert bytes match the generated protobuf code: ${c.name}`, () => {
    assert.equal(hex(encodePublicAlert(c.input)), c.hex);
  });
}
for (const c of fixtures.layers) {
  test(`MapLayer bytes match the generated protobuf code: ${c.name}`, () => {
    assert.equal(hex(encodeMapLayer({ ...c.input, im4: c.input.im4 && Uint8Array.from(c.input.im4) })), c.hex);
  });
}

const nws = (extra) => ({
  id: 'urn:oid:2.49.0.1.840.0.abc.001.1', sent: '2026-12-27T13:20:00-05:00', expires: '2026-12-27T14:05:00-05:00',
  event: 'Severe Thunderstorm Warning', areaDesc: 'Comanche, OK', status: 'Actual', severity: 'Severe',
  urgency: 'Immediate', certainty: 'Observed', sameEvent: 'SVR', sameCodes: ['040031'], ugc: ['OKC031'],
  vtec: '/O.NEW.KOUN.SV.W.0042.261227T1820Z-261227T1905Z/', source: 'NWS OUN',
  polygon: [[34.61, -98.4], [34.75, -98.21], [34.52, -98.05]], test: false, ...extra,
});

test('the VTEC key is office, phenomenon, significance, tracking number and year', () => {
  assert.equal(vtecKey(nws()), 'KOUN.SV.W.0042.2026');
  // Already in effect: the beginning time is zero, so the year comes from the sent time.
  assert.equal(vtecKey(nws({ vtec: '/O.CON.KOUN.SV.W.0042.000000T0000Z-261227T1905Z/' })), 'KOUN.SV.W.0042.2026');
  // Without a polygon, the sorted zones make split segments distinct.
  assert.equal(vtecKey(nws({ polygon: null, vtec: '/O.CON.KLWX.FA.A.0020.261228T0600Z-261229T0000Z/', ugc: ['MDZ004', 'MDZ003'] })), 'KLWX.FA.A.0020.2026.MDZ003,MDZ004');
  assert.equal(vtecKey(nws({ vtec: null })), null);
});

test('every relay derives the same id from VTEC, across updates; without VTEC the lineage gives it', () => {
  // The same value Python's hashlib gave for this live NWS key.
  assert.equal(alertIdOf(nws({ vtec: '/O.NEW.KPDT.HW.W.0006.261227T1820Z-261228T0000Z/' })).alertId, 0xdc4aa5db);
  const first = alertIdOf(nws()), update = alertIdOf(nws({ id: 'urn:other', vtec: '/O.CON.KOUN.SV.W.0042.000000T0000Z-261227T1905Z/' }));
  assert.deepEqual(first, update);
  assert.equal(first.idSource, ID_SOURCE.vtec);
  const sender = alertIdOf(nws({ vtec: null }), 'urn:first');
  assert.equal(sender.idSource, ID_SOURCE.sender);
  assert.deepEqual(sender, alertIdOf(nws({ vtec: null, id: 'urn:later' }), 'urn:first'));
});

test('an alert carries the CAP fields, its polygon at 0.01 degree, and the sent time as revision', () => {
  const issued = Date.parse('2026-12-27T13:20:00-05:00') / 1000;
  const { fields, bytes } = publicAlertFor(nws(), { ...alertIdOf(nws()), issued, limit: payloadLimit() });
  assert.equal(fields.status, STATUS.Actual);
  assert.equal(fields.revision, issued);
  assert.equal(fields.expiresAfter, 45 * 60);
  assert.deepEqual(fields.regionCodes, ['040031']);
  assert.ok(bytes.length <= 166);
});

test('test alerts are marked TEST, whatever their event', () => {
  const { fields } = publicAlertFor(nws({ test: true, status: 'Actual' }), { alertId: 1, idSource: 0, issued: 0, limit: 166 });
  assert.equal(fields.status, STATUS.Test);
});

test('to fit, the region codes go first when there is a polygon, then the area description', () => {
  const big = nws({ areaDesc: 'x'.repeat(60), sameCodes: Array.from({ length: 12 }, (_, i) => `0400${String(i).padStart(2, '0')}`) });
  const base = { alertId: 1, idSource: 1, issued: 0 };
  const roomy = publicAlertFor(big, { ...base, limit: 1000 });
  assert.ok(roomy.fields.areaDescription && roomy.fields.regionCodes.length === 12);
  const sizes = { all: roomy.bytes.length };
  const noCodes = publicAlertFor(big, { ...base, limit: sizes.all - 1 });
  assert.deepEqual(noCodes.fields.regionCodes, []);
  assert.ok(noCodes.fields.areaDescription); // kept while the codes alone make room
  const neither = publicAlertFor(big, { ...base, limit: noCodes.bytes.length - 1 }).fields;
  assert.equal(neither.areaDescription, '');
  assert.throws(() => publicAlertFor(big, { ...base, limit: 60 }), /does not fit/);
});

test('without a polygon the region codes stay, since they are the area', () => {
  const zones = nws({ polygon: null, areaDesc: 'x'.repeat(60), sameCodes: ['040031', '040033'] });
  const base = { alertId: 1, idSource: 1, issued: 0 };
  const all = publicAlertFor(zones, { ...base, limit: 1000 }).bytes.length;
  const tight = publicAlertFor(zones, { ...base, limit: all - 1 }).fields;
  assert.deepEqual(tight.regionCodes, ['040031', '040033']);
  assert.equal(tight.areaDescription, '');
});

test('a cancellation carries no area', () => {
  const { fields } = publicAlertFor(nws(), { alertId: 1, idSource: 1, issued: 0, cancelled: true, limit: 166 });
  assert.equal(fields.cancelled, true);
  assert.equal(fields.polygon, undefined);
});

test('NWS hazard tags become numbers in metric units and enum values', () => {
  // Values in the forms NWS sent in December 2026.
  assert.deepEqual(hazardsOf({ maxWindGust: ['60 MPH'], maxHailSize: ['1.00'], tornadoDetection: ['RADAR INDICATED'] }),
    { maxWindGustKmh: 97, maxHailSizeMm: 25, tornadoDetection: 'RADAR INDICATED', damageThreat: '' });
  assert.equal(hazardsOf({ maxHailSize: ['Up to .75'] }).maxHailSizeMm, 19);
  assert.equal(hazardsOf({ maxHailSize: ['0.00'] }).maxHailSizeMm, 0);
  assert.equal(hazardsOf({ maxWindGust: ['35 KTS'] }).maxWindGustKmh, 65);
  // The highest damage threat across hazards counts.
  assert.equal(hazardsOf({ flashFloodDamageThreat: ['CONSIDERABLE'], tornadoDamageThreat: ['CATASTROPHIC'] }).damageThreat, 'CATASTROPHIC');
  assert.deepEqual(hazardsOf({}), { maxWindGustKmh: 0, maxHailSizeMm: 0, tornadoDetection: '', damageThreat: '' });
});

test('the text is the instruction\'s leading sentences, up to the field\'s limit', () => {
  assert.equal(leadingSentences('Move to higher ground now! Act quickly to protect your life.', 160), 'Move to higher ground now! Act quickly to protect your life.');
  assert.equal(leadingSentences('Move to higher ground now! Act quickly to protect your life.', 40), 'Move to higher ground now!');
  const long = leadingSentences('x'.repeat(300) + '. Next.', 160);
  assert.ok(Buffer.byteLength(long) <= 160 && long.endsWith('…'));
  assert.equal(leadingSentences('', 160), '');
});

test('an alert carries its hazards and text, in English', () => {
  const a = nws({
    hazards: { maxWindGustKmh: 97, maxHailSizeMm: 25, tornadoDetection: 'RADAR INDICATED', damageThreat: 'CONSIDERABLE' },
    instruction: 'For your protection move to an interior room on the lowest floor of a building. Large hail and damaging winds are imminent.',
    sameCodes: [], areaDesc: '',
  });
  const { fields, bytes } = publicAlertFor(a, { alertId: 1, idSource: 1, issued: 0, limit: 232 });
  assert.equal(fields.maxWindGustKmh, 97);
  assert.equal(fields.tornadoDetection, TORNADO['RADAR INDICATED']);
  assert.equal(fields.damageThreat, DAMAGE.CONSIDERABLE);
  assert.match(fields.text, /^For your protection move to an interior room/);
  assert.equal(fields.language, 'en');
  assert.ok(bytes.length <= 232);
});

test('the instruction text outlasts the region codes and area description', () => {
  // As in the replayed tornado-observed update of April 30, 2024.
  const a = nws({ areaDesc: 'Comanche, OK; Caddo, OK', sameCodes: ['040031', '040015', '040051'], instruction: 'TAKE COVER NOW! Move to a basement or an interior room on the lowest floor of a sturdy building.' });
  const base = { alertId: 1, idSource: 1, issued: 0 };
  const full = publicAlertFor(a, { ...base, limit: 1000 }).bytes.length;
  let limit = full;
  let f;
  do { f = publicAlertFor(a, { ...base, limit: --limit }).fields; } while (f.areaDescription);
  assert.deepEqual(f.regionCodes, []); // codes went before the description
  assert.match(f.text, /^TAKE COVER NOW!/); // and both before the text
  const shortened = publicAlertFor(a, { ...base, limit: limit - 30 }).fields;
  assert.equal(shortened.text, 'TAKE COVER NOW!'); // whole sentences first
  // With room only for the alert without any text, the text goes last.
  const bare = publicAlertFor({ ...a, instruction: '', areaDesc: '', sameCodes: [] }, { ...base, limit: 1000 }).bytes.length;
  const noText = publicAlertFor(a, { ...base, limit: bare }).fields;
  assert.equal(noText.text, '');
});

test('a cancellation carries no hazards or text', () => {
  const a = nws({ hazards: { maxWindGustKmh: 97 }, instruction: 'Take cover.' });
  const { fields } = publicAlertFor(a, { alertId: 1, idSource: 1, issued: 0, cancelled: true, limit: 166 });
  assert.equal(fields.maxWindGustKmh, undefined);
  assert.equal(fields.text, undefined);
});

test('a shortened text keeps whole sentences when it can', () => {
  const a = nws({ sameCodes: [], areaDesc: '', instruction: 'TAKE COVER NOW! Move to a basement or an interior room on the lowest floor of a sturdy building.' });
  const base = { alertId: 1, idSource: 1, issued: 0 };
  const full = publicAlertFor(a, { ...base, limit: 1000 }).bytes.length;
  assert.equal(publicAlertFor(a, { ...base, limit: full - 30 }).fields.text, 'TAKE COVER NOW!');
});
