// Replays the April 30 - May 1, 2024 Lawton storm through wx-relay's alerts
// protocol: the NWS Norman warnings for Comanche County, OK, with their
// updates, hazards and instructions (source/, NWS text products as archived
// by the Iowa Environmental Mesonet), and historical radar from IEM's
// archive, fetched at each 5-minute step. Every alert is marked EXERCISE.
//
//   node samples/2024-04-30-lawton-replay/make.mjs <out dir> [frames.json]
//
// frames.json, if given, gets each step's warnings and radar layer, for
// drawing maps.
import { readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { Relay } from '../../src/relay.mjs';
import { DryRunSender } from '../../src/senders.mjs';
import { Im4 } from '../../src/im4.mjs';
import { chooseArea, buildRadarCard } from '../../src/card.mjs';
import { radarStatus, fetchReflectivity } from '../../src/radar.mjs';
import { ALERTS_PORTNUM, encodeMapLayer, publicAlertFor } from '../../src/alerts.mjs';
import { payloadLimit } from '../../src/packet.mjs';
import { hazardsOf } from '../../src/nws.mjs';
import { fetchWithRetry } from '../../src/http.mjs';

const [outDir, framesFile] = process.argv.slice(2);
const userAgent = 'wx-relay prototype (im4 Meshtastic experiment)';
const dir = new URL('./source', import.meta.url).pathname;
const EVENT = { TO: 'Tornado Warning', SV: 'Severe Thunderstorm Warning', FF: 'Flash Flood Warning' };
const SAME = { TO: 'TOR', SV: 'SVR', FF: 'FFW' };
const STATE = { OK: '40', TX: '48' };

// --- parsing NWS text products ----------------------------------------------
const vtecTime = (s) => new Date(Date.UTC(2000 + +s.slice(0, 2), +s.slice(2, 4) - 1, +s.slice(4, 6), +s.slice(7, 9), +s.slice(9, 11)));
function productTime(text, near) {
  const m = text.match(/^[A-Z]{4}\d{2} K[A-Z]{3} (\d{2})(\d{2})(\d{2})/m);
  const base = new Date(near);
  for (const dm of [0, 1, -1]) {
    const t = new Date(Date.UTC(base.getUTCFullYear(), base.getUTCMonth() + dm, +m[1], +m[2], +m[3]));
    if (Math.abs(t - base) < 3 * 86400000) return t;
  }
  throw new Error('no product time');
}
function segmentFor(text, key) {
  return text.split('$$').find((s) => s.includes(key));
}
function parseSegment(seg) {
  const vtec = seg.match(/\/O\.([A-Z]{3})\.K[A-Z]{3}\.[A-Z]{2}\.[A-Z]\.\d{4}\.(\d{6}T\d{4}Z)-(\d{6}T\d{4}Z)\//);
  const ll = seg.match(/LAT\.\.\.LON([\s\d]+?)(?:TIME\.\.\.MOT|\n\s*\n)/);
  const nums = ll ? ll[1].trim().split(/\s+/).map(Number) : [];
  const polygon = [];
  for (let i = 0; i + 1 < nums.length; i += 2) polygon.push([nums[i] / 100, -nums[i + 1] / 100]);
  const tag = (re) => seg.match(re)?.[1]?.trim();
  const parameters = {};
  const put = (k, v) => { if (v) parameters[k] = [v]; };
  put('tornadoDetection', tag(/^TORNADO\.\.\.(.+)$/m));
  put('maxHailSize', tag(/^MAX HAIL SIZE\.\.\.([\d.]+) IN/m));
  put('maxWindGust', tag(/^MAX WIND GUST\.\.\.(.+)$/m));
  put('tornadoDamageThreat', tag(/^TORNADO DAMAGE THREAT\.\.\.(.+)$/m));
  put('thunderstormDamageThreat', tag(/^THUNDERSTORM DAMAGE THREAT\.\.\.(.+)$/m));
  put('flashFloodDamageThreat', tag(/^FLASH FLOOD DAMAGE THREAT\.\.\.(.+)$/m));
  const actions = seg.match(/PRECAUTIONARY\/PREPAREDNESS ACTIONS\.\.\.([\s\S]*?)&&/);
  return {
    action: vtec?.[1], vtecLine: vtec?.[0], begins: vtec?.[2], ends: vtec && vtecTime(vtec[3]),
    polygon: polygon.length >= 3 ? polygon : null,
    parameters, instruction: actions ? actions[1].replace(/\s+/g, ' ').trim() : '',
  };
}

// --- events as wx-relay alerts --------------------------------------------------
const events = [];
for (const f of readdirSync(dir)) {
  const j = JSON.parse(readFileSync(`${dir}/${f}`, 'utf8'));
  const ph = j.phenomena, etn = String(j.etn).padStart(4, '0');
  const key = `.KOUN.${ph}.W.${etn}.`;
  const counties = j.ugcs.map((u) => u.ugc);
  const areaDesc = j.ugcs.map((u) => `${u.name}, ${u.ugc.slice(0, 2)}`).join('; ');
  const texts = [j.report?.text ?? j.report, ...(j.svs ?? []).map((s) => s.text)].filter(Boolean);
  const products = texts.map((t) => ({ sent: productTime(t, j.utc_issue), ...parseSegment(segmentFor(t, key) ?? '') }))
    .filter((p) => p.action && p.action !== 'EXP').sort((a, b) => a.sent - b.sent);
  const alerts = [];
  for (const [n, p] of products.entries()) {
    alerts.push({
      id: `${ph}.${etn}.${n}`, event: EVENT[ph], headline: null, areaDesc,
      sent: p.sent.toISOString(), expires: p.ends.toISOString(),
      messageType: n === 0 ? 'Alert' : p.action === 'CAN' ? 'Cancel' : 'Update',
      references: alerts.map((a) => a.id), polygon: p.polygon ?? alerts.at(-1)?.polygon ?? null, test: false,
      status: 'Exercise', severity: ph === 'TO' ? 'Extreme' : 'Severe', urgency: 'Immediate',
      certainty: /OBSERVED/.test(p.parameters.tornadoDetection?.[0] ?? '') ? 'Observed' : 'Likely',
      sameEvent: SAME[ph], sameCodes: counties.map((c) => `0${STATE[c.slice(0, 2)]}${c.slice(3)}`), ugc: counties,
      vtec: p.vtecLine, source: 'NWS OUN', hazards: hazardsOf(p.parameters), instruction: p.instruction, language: 'en',
    });
  }
  events.push({ key: `${ph}.W.${etn}`, alerts });
}
const products = events.flatMap((e) => e.alerts);
console.log(`${events.length} warnings, ${products.length} products`);

// --- replay ---------------------------------------------------------------------
let now = new Date('2024-04-30T23:50:00Z');
const live = await radarStatus({ userAgent }); // its palette; IEM's archive uses the same colors
const historical = (url, options) => fetchWithRetry(url.replace('/n0q.cgi?', '/n0q-t.cgi?').replace('nexrad-n0q-900913', 'nexrad-n0q-wmst') +
  `&TIME=${new Date(Math.floor(now / 300000) * 300000).toISOString().slice(0, 19)}Z`, options);
const fetchAlerts = async () => events.map((e) => e.alerts.filter((a) => new Date(a.sent) <= now).at(-1)).filter(Boolean)
  .filter((a) => a.messageType === 'Cancel' || new Date(a.expires) > now);
const frames = [];
let lastLayer = null;
const sender = new DryRunSender(outDir, Im4);
const relay = new Relay({
  fetchAlerts,
  radarStatus: async () => ({ ...live, generated: new Date(now) }),
  makeOutline: async () => { throw new Error('no outlines in the alerts protocol'); },
  makeAlert: (alert, m) => { const { bytes, fields } = publicAlertFor(alert, { ...m, limit: payloadLimit() }); return { kind: 'alert', media: bytes, portnum: ALERTS_PORTNUM, fields }; },
  makeRadar: async (list, status, { area, alertIds = [] } = {}) => {
    if (!list.length) {
      const e7 = { northI: Math.round(area.north * 1e7), westI: Math.round(area.west * 1e7), eastI: Math.round(area.east * 1e7) };
      lastLayer = null;
      return { kind: 'radar', media: encodeMapLayer({ observed: Math.floor(now / 1000), area: e7 }), portnum: ALERTS_PORTNUM, area, cells: 0, bytes: new Uint8Array() };
    }
    const card = await buildRadarCard({
      Im4, area: chooseArea(list.flatMap((a) => a.polygon), { margin: 0.15 }),
      radarFor: (edges, cells) => fetchReflectivity({ edges, cells, status, userAgent, fetchImpl: historical }),
      wrap: (im4, a, limit) => {
        const media = encodeMapLayer({ observed: Math.floor(status.generated / 1000), staleAfter: 1800, alertIds, area: a, im4, source: 'NEXRAD' });
        if (media.length > limit) throw new Error('too big');
        return { media, portnum: ALERTS_PORTNUM };
      },
    });
    lastLayer = card;
    return card;
  },
  sender, now: () => now, log: (m) => console.log(`${now.toISOString().slice(11, 16)}Z ${m}`),
}, { events: new Set(Object.values(EVENT)), radarEvery: 600, maxRadarAge: 600, texts: false, protocol: 'alerts' });

for (; now <= new Date('2024-05-01T04:40:00Z'); now = new Date(now.getTime() + 300000)) {
  await relay.tick();
  frames.push({
    time: now.toISOString(),
    alerts: [...relay.tracked.values()].filter((t) => t.alert.polygon).map((t) => ({ event: t.alert.event, id: t.alert.id, polygon: t.alert.polygon })),
    layer: lastLayer && { im4: Buffer.from(lastLayer.bytes).toString('hex'), area: lastLayer.area, cells: lastLayer.cells, detail: lastLayer.detail },
  });
}
if (framesFile) writeFileSync(framesFile, JSON.stringify(frames));
