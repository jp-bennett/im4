// Usage, from tools/wx-relay: node samples/alerts-test-sequence/make.mjs samples/alerts-test-sequence
// Runs wx-relay's alerts protocol through a scripted TEST sequence and writes
// what it would send, for client tests. Radar is synthetic.
import { Relay } from '../../src/relay.mjs';
import { DryRunSender } from '../../src/senders.mjs';
import { Im4 } from '../../src/im4.mjs';
import { chooseArea, buildRadarCard } from '../../src/card.mjs';
import { ALERTS_PORTNUM, encodeMapLayer, publicAlertFor } from '../../src/alerts.mjs';
import { payloadLimit, PORTNUM } from '../../src/packet.mjs';

const dir = process.argv[2];
const T0 = new Date('2026-12-22T23:00:00Z');
const at = (m) => new Date(T0.getTime() + m * 60000);
const base = (id, extra) => ({
  id, event: 'Tornado Warning', headline: 'TEST Tornado Warning - TEST, NOT A REAL WARNING', areaDesc: 'TEST Comanche, OK',
  messageType: 'Alert', references: [], test: true, status: 'Test', severity: 'Extreme', urgency: 'Immediate', certainty: 'Observed',
  sameEvent: 'TOR', sameCodes: ['040031'], ugc: ['OKC031'], source: 'TEST', language: 'en',
  hazards: { maxWindGustKmh: 0, maxHailSizeMm: 0, tornadoDetection: 'OBSERVED', damageThreat: 'CONSIDERABLE' },
  instruction: 'TEST. TAKE COVER NOW! Move to a basement or an interior room on the lowest floor of a sturdy building.', ...extra,
});
const A1 = base('TEST-A1', { sent: at(0).toISOString(), expires: at(45).toISOString(), vtec: '/T.NEW.KOUN.TO.W.0901.261222T2300Z-261222T2345Z/',
  polygon: [[34.52, -98.62], [34.70, -98.52], [34.68, -98.30], [34.50, -98.40]] });
const A2 = base('TEST-A2', { messageType: 'Update', references: ['TEST-A1'], sent: at(10).toISOString(), expires: at(45).toISOString(),
  vtec: '/T.CON.KOUN.TO.W.0901.000000T0000Z-261222T2345Z/', polygon: [[34.55, -98.50], [34.73, -98.40], [34.71, -98.18], [34.53, -98.28]] });
const B1 = base('TEST-B1', { event: 'Severe Thunderstorm Warning', headline: 'TEST Severe Thunderstorm Warning - TEST, NOT A REAL WARNING', sameEvent: 'SVR',
  severity: 'Severe', sent: at(12).toISOString(),
  hazards: { maxWindGustKmh: 97, maxHailSizeMm: 25, tornadoDetection: 'RADAR INDICATED', damageThreat: '' },
  instruction: 'TEST. For your protection move to an interior room on the lowest floor of a building.', expires: at(40).toISOString(), vtec: '/T.NEW.KOUN.SV.W.0902.261222T2312Z-261222T2340Z/',
  sameCodes: ['040031', '040033'], ugc: ['OKC031', 'OKC033'], areaDesc: 'TEST Comanche; Cotton, OK',
  polygon: [[34.30, -98.55], [34.42, -98.45], [34.36, -98.25], [34.22, -98.35]] });
const A3 = base('TEST-A3', { messageType: 'Cancel', references: ['TEST-A2'], sent: at(20).toISOString(), expires: at(45).toISOString(),
  vtec: '/T.CAN.KOUN.TO.W.0901.000000T0000Z-261222T2345Z/', polygon: A2.polygon });
const script = [[0, [A1]], [10, [A2]], [12, [A2, B1]], [20, [A3, B1]], [41, []]];

let now = T0, alerts = [];
const radarFor = (edges, cells) => new Float32Array(cells * cells).map((_, i) => {
  const x = (i % cells) / cells - 0.5, y = Math.floor(i / cells) / cells - 0.5, d = Math.hypot(x * 1.6 - y * 0.8, y);
  return d < 0.08 ? 62 : d < 0.16 ? 51 : d < 0.24 ? 42 : d < 0.34 ? 31 : d < 0.42 ? 22 : NaN;
});
const sender = new DryRunSender(dir, Im4);
const relay = new Relay({
  fetchAlerts: async () => alerts,
  radarStatus: async () => ({ generated: new Date(now.getTime() - 60000) }),
  makeOutline: async () => { throw new Error('no outlines in the alerts protocol'); },
  makeAlert: (alert, m) => { const { bytes, fields } = publicAlertFor(alert, { ...m, limit: payloadLimit() }); return { kind: 'alert', media: bytes, portnum: ALERTS_PORTNUM, fields }; },
  makeRadar: async (list, status, { area, alertIds = [] } = {}) => {
    if (!list.length) {
      const e7 = { northI: Math.round(area.north * 1e7), westI: Math.round(area.west * 1e7), eastI: Math.round(area.east * 1e7) };
      return { kind: 'radar', media: encodeMapLayer({ observed: Math.floor(now / 1000), area: e7 }), portnum: ALERTS_PORTNUM, area, cells: 0, bytes: new Uint8Array() };
    }
    return buildRadarCard({ Im4, area: chooseArea(list.flatMap((a) => a.polygon), { margin: 0.15 }), radarFor,
      wrap: (im4, a, limit) => { const media = encodeMapLayer({ observed: Math.floor(status.generated / 1000), staleAfter: 1800, alertIds, area: a, im4, source: 'SYNTHETIC' });
        if (media.length > limit) throw new Error('too big'); return { media, portnum: ALERTS_PORTNUM }; } });
  },
  sender, now: () => now, log: (m) => console.log(`${now.toISOString().slice(11, 16)}Z ${m}`),
}, { events: new Set(['Tornado Warning', 'Severe Thunderstorm Warning']), radarEvery: 600, maxRadarAge: 600, texts: true, textLimit: 166, protocol: 'alerts' });
for (const [m, list] of script) { now = at(m); alerts = list; await relay.tick(); }
