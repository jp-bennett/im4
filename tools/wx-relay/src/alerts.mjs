// WeatherAndAlerts (meshtastic/weather_and_alerts.proto, draft in protobufs
// PR #1245), written by hand: the Data.payload of WEATHER_AND_ALERTS_APP. One
// of PublicAlert (alert = 1) or MapLayer (layer = 2) per packet.
import { createHash } from 'node:crypto';

export const ALERTS_PORTNUM = 14; // WEATHER_AND_ALERTS_APP

// Enum values, as in the proto.
export const STATUS = { Actual: 1, Exercise: 2, Test: 3, System: 4 };
export const SEVERITY = { Extreme: 1, Severe: 2, Moderate: 3, Minor: 4 };
export const URGENCY = { Immediate: 1, Expected: 2, Future: 3, Past: 4 };
export const CERTAINTY = { Observed: 1, Likely: 2, Possible: 3, Unlikely: 4 };
export const AREA = { none: 0, official: 1, approximate: 2 };
export const ID_SOURCE = { sender: 0, vtec: 1 };
export const TORNADO = { POSSIBLE: 1, 'RADAR INDICATED': 2, OBSERVED: 3 };
export const DAMAGE = { CONSIDERABLE: 1, DESTRUCTIVE: 2, CATASTROPHIC: 3 };
export const TEXT_MAX = 160; // PublicAlert.text max_size in the draft's nanopb options

// --- protobuf writing ------------------------------------------------------

const varint = (n) => {
  const out = [];
  while (n >= 0x80) { out.push((n % 128) | 0x80); n = Math.floor(n / 128); }
  out.push(n);
  return out;
};
const zigzag = (v) => (v >= 0 ? 2 * v : -2 * v - 1);
const tag = (field, wire) => varint(field * 8 + wire);
const fixed32 = (n) => { const b = Buffer.alloc(4); b.writeUInt32LE(n >>> 0); return [...b]; };
const sfixed32 = (n) => { const b = Buffer.alloc(4); b.writeInt32LE(n | 0); return [...b]; };

// Fields are written in field-number order and skipped at their default
// value, as protobuf's own encoders do, so the bytes match theirs exactly.
class Writer {
  constructor() { this.out = []; }
  uint(f, v) { if (v) this.out.push(...tag(f, 0), ...varint(v)); return this; }
  bool(f, v) { if (v) this.out.push(...tag(f, 0), 1); return this; }
  fixed(f, v) { if (v) this.out.push(...tag(f, 5), ...fixed32(v)); return this; }
  sfixed(f, v) { if (v) this.out.push(...tag(f, 5), ...sfixed32(v)); return this; }
  bytes(f, b) { if (b && b.length) this.out.push(...tag(f, 2), ...varint(b.length), ...b); return this; }
  string(f, s) { return this.bytes(f, s ? [...Buffer.from(s, 'utf8')] : null); }
  strings(f, list) { for (const s of list ?? []) this.out.push(...tag(f, 2), ...varint(Buffer.byteLength(s)), ...Buffer.from(s, 'utf8')); return this; }
  packedSint(f, list) {
    if (!list || !list.length) return this;
    const body = list.flatMap((v) => varint(zigzag(v)));
    this.out.push(...tag(f, 2), ...varint(body.length), ...body);
    return this;
  }
  packedFixed(f, list) {
    if (!list || !list.length) return this;
    const body = list.flatMap((v) => fixed32(v));
    this.out.push(...tag(f, 2), ...varint(body.length), ...body);
    return this;
  }
  message(f, inner) { return this.bytes(f, inner.out); }
}

/**
 * A PublicAlert inside WeatherAndAlerts. a holds the proto's fields in
 * camelCase; polygon is [[lat, lon], ...] in degrees, written at decimals.
 */
export function encodePublicAlert(a) {
  const lat = [], lon = [];
  const scale = 10 ** (a.decimals || 7);
  let py = 0, px = 0;
  for (const [la, lo] of a.polygon ?? []) {
    const y = Math.round(la * scale), x = Math.round(lo * scale);
    lat.push(y - py); lon.push(x - px); py = y; px = x;
  }
  const w = new Writer()
    .fixed(1, a.alertId).uint(2, a.revision).uint(3, a.status).bool(4, a.cancelled)
    .string(5, a.eventCode).string(6, a.eventScheme).uint(7, a.severity)
    .fixed(8, a.issued).uint(9, a.expiresAfter).uint(10, a.areaSource)
    .uint(11, lat.length ? a.decimals : 0).packedSint(12, lat).packedSint(13, lon)
    .string(14, a.regionScheme).strings(15, a.regionCodes).string(16, a.areaDescription)
    .string(17, a.eventText).string(18, a.language).uint(19, a.urgency).uint(20, a.certainty)
    .string(21, a.source).fixed(22, a.textId).uint(23, a.idSource)
    .uint(24, a.maxWindGustKmh).uint(25, a.maxHailSizeMm).uint(26, a.tornadoDetection).uint(27, a.damageThreat)
    .string(28, a.text);
  return Uint8Array.from(new Writer().message(1, w).out);
}

/** A MapLayer inside WeatherAndAlerts. area is { northI, westI, eastI }. */
export function encodeMapLayer({ kind = 0, observed, staleAfter, legend = 0, alertIds, area, im4, source }) {
  const w = new Writer()
    .uint(1, kind).fixed(2, observed).uint(3, staleAfter).uint(4, legend).packedFixed(5, alertIds)
    .sfixed(6, area?.northI).sfixed(7, area?.westI).sfixed(8, area?.eastI)
    .bytes(9, im4 ? [...im4] : null).string(10, source);
  return Uint8Array.from(new Writer().message(2, w).out);
}

// --- alert ids ------------------------------------------------------------

const hash32 = (s) => createHash('sha256').update(s, 'utf8').digest().readUInt32BE(0);

/**
 * The NWS_VTEC key for an alert with VTEC, as the proto defines it: office,
 * phenomenon, significance, event tracking number and year, then the sorted
 * UGC zones when the alert has no polygon. null without VTEC.
 */
export function vtecKey(alert) {
  const v = alert.vtec?.replace(/^\/|\/$/g, '').split('.');
  if (!v || v.length < 7) return null;
  const begin = v[6].split('-')[0];
  const year = begin.startsWith('000000') ? new Date(alert.sent).getUTCFullYear() : 2000 + Number(begin.slice(0, 2));
  let key = `${v[2]}.${v[3]}.${v[4]}.${v[5]}.${year}`;
  if (!alert.polygon) key += '.' + [...(alert.ugc ?? [])].sort().join(',');
  return key;
}

/** { alertId, idSource }: derived from VTEC when there is one, else from lineage. */
export function alertIdOf(alert, lineageId = alert.id) {
  const key = vtecKey(alert);
  return key ? { alertId: hash32(key), idSource: ID_SOURCE.vtec } : { alertId: hash32(lineageId), idSource: ID_SOURCE.sender };
}

// --- building one alert message -----------------------------------------

const seconds = (iso) => Math.floor(new Date(iso).getTime() / 1000);

/**
 * The PublicAlert for an NWS alert, within limit bytes. Optional fields give
 * way in the order the draft proto asks: the region codes when there is a
 * polygon (it already gives the area), then the area description, then the
 * text, shortened by whole sentences and then dropped. alertId and
 * idSource come from alertIdOf; revision is the CAP sent time; issued is the
 * time of the first message of the alert.
 */
export function publicAlertFor(alert, { alertId, idSource, issued, cancelled = false, textId, limit }) {
  const fields = {
    alertId, idSource, revision: seconds(alert.sent), cancelled, textId,
    status: alert.test ? STATUS.Test : (STATUS[alert.status] ?? 0),
    eventCode: alert.sameEvent, eventScheme: alert.sameEvent ? 'SAME' : '',
    severity: SEVERITY[alert.severity] ?? 0, urgency: URGENCY[alert.urgency] ?? 0, certainty: CERTAINTY[alert.certainty] ?? 0,
    issued, expiresAfter: alert.expires ? Math.max(0, seconds(alert.expires) - issued) : 0,
    source: alert.source,
  };
  if (!cancelled) {
    Object.assign(fields, {
      areaSource: alert.polygon ? AREA.official : AREA.none, decimals: 2, polygon: alert.polygon,
      regionScheme: alert.sameCodes?.length ? 'SAME' : '', regionCodes: alert.sameCodes,
      areaDescription: shorten(alert.areaDesc, 64),
      eventText: alert.sameEvent ? '' : alert.event,
      maxWindGustKmh: alert.hazards?.maxWindGustKmh ?? 0,
      maxHailSizeMm: alert.hazards?.maxHailSizeMm ?? 0,
      tornadoDetection: TORNADO[alert.hazards?.tornadoDetection] ?? 0,
      damageThreat: DAMAGE[alert.hazards?.damageThreat] ?? 0,
      text: leadingSentences(alert.instruction, TEXT_MAX),
    });
  }
  const noCodes = fields.polygon ? { regionScheme: '', regionCodes: [] } : {};
  const tries = [fields, { ...fields, ...noCodes }];
  for (const f of tries) {
    const bytes = encodePublicAlert(withLanguage(f));
    if (bytes.length <= limit) return { bytes, fields: withLanguage(f) };
  }
  const fitted = fitText({ ...fields, ...noCodes, areaDescription: '' }, limit);
  if (fitted) return fitted;
  throw new Error(`alert does not fit ${limit} bytes`);
}

// The fields with their text shortened, or dropped, until the alert fits:
// { bytes, fields }, or null if it does not fit even without text.
const withLanguage = (f) => ({ ...f, language: f.text || f.areaDescription || f.eventText ? 'en' : '' });

function fitText(fields, limit) {
  const full = withLanguage(fields);
  let bytes = encodePublicAlert(full);
  if (bytes.length <= limit) return { bytes, fields: full };
  // Shorten to fewer whole sentences, or a cut first sentence of at least
  // MIN_TEXT bytes, until it fits.
  let max = Buffer.byteLength(fields.text ?? '');
  while (max > 0) {
    max -= Math.max(1, bytes.length - limit);
    const text = leadingSentences(fields.text, max);
    if (!text || (text.endsWith('…') && Buffer.byteLength(text) < MIN_TEXT)) break;
    const f = withLanguage({ ...fields, text });
    bytes = encodePublicAlert(f);
    if (bytes.length <= limit) return { bytes, fields: f };
  }
  const f = withLanguage({ ...fields, text: '' });
  bytes = encodePublicAlert(f);
  return bytes.length <= limit ? { bytes, fields: f } : null;
}

const MIN_TEXT = 24; // a sentence cut shorter than this says too little to keep

// Whole sentences from the start of text, up to max bytes; a first sentence
// longer than that is shortened with an ellipsis.
export function leadingSentences(text, max) {
  if (!text) return '';
  const sentences = text.split(/(?<=[.!?])\s+/);
  let out = '';
  for (const s of sentences) {
    const next = out ? `${out} ${s}` : s;
    if (Buffer.byteLength(next) > max) break;
    out = next;
  }
  return out || (max > 1 ? shorten(sentences[0], max) : '');
}

function shorten(text, max) {
  if (!text || Buffer.byteLength(text) <= max) return text ?? '';
  const cs = [...text];
  while (cs.length && Buffer.byteLength(cs.join('') + '…') > max) cs.pop();
  return cs.join('') + '…';
}
