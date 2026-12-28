// Active alerts from the NWS API (https://www.weather.gov/documentation/services-web-api).

import { fetchWithRetry } from './http.mjs';

const API = 'https://api.weather.gov/alerts/active';

/** Alerts for the given zones (for example OKC031, Comanche County OK). */
export async function fetchAlerts({ zones, userAgent, fetchImpl = fetchWithRetry }) {
  const url = `${API}?zone=${zones.map(encodeURIComponent).join(',')}`;
  const res = await fetchImpl(url, { headers: { 'User-Agent': userAgent, Accept: 'application/geo+json' } });
  if (!res.ok) throw new Error(`NWS alerts: HTTP ${res.status}`);
  const json = await res.json();
  return (json.features ?? []).map(normalise);
}

/** The fields the relay uses, with the warning polygon as [lat, lon] pairs. */
export function normalise(feature) {
  const p = feature.properties ?? {};
  return {
    id: p.id ?? feature.id,
    event: p.event,
    headline: p.headline ?? null,
    areaDesc: p.areaDesc ?? '',
    sent: p.sent,
    expires: p.ends ?? p.expires,
    messageType: p.messageType ?? 'Alert',
    references: (p.references ?? []).map((r) => r.identifier),
    polygon: outerRing(feature.geometry),
    test: false,
    // For WeatherAndAlerts (alerts.mjs).
    status: p.status ?? 'Actual',
    severity: p.severity ?? null,
    urgency: p.urgency ?? null,
    certainty: p.certainty ?? null,
    sameEvent: p.eventCode?.SAME?.[0] ?? '',
    sameCodes: p.geocode?.SAME ?? [],
    ugc: p.geocode?.UGC ?? [],
    vtec: p.parameters?.VTEC?.[0] ?? null,
    source: sourceName(p),
    hazards: hazardsOf(p.parameters ?? {}),
    instruction: (p.instruction ?? '').replace(/\s+/g, ' ').trim(),
    language: 'en',
  };
}

// NWS hazard tags, as numbers and words: maxWindGust "60 MPH", maxHailSize
// "1.00" or "Up to .75" (inches; "0.00" means none), tornadoDetection
// "POSSIBLE", "RADAR INDICATED" or "OBSERVED", and damage threat tags per
// hazard, of which the highest counts.
export function hazardsOf(parameters) {
  const first = (k) => parameters[k]?.[0] ?? '';
  const wind = first('maxWindGust').match(/([\d.]+)\s*(MPH|KTS|KT)/i);
  const kmh = wind ? Number(wind[1]) * (/^K/i.test(wind[2]) ? 1.852 : 1.609344) : 0;
  const hail = Number(first('maxHailSize').match(/[\d]*\.?\d+/)?.[0] ?? 0);
  const threats = ['thunderstormDamageThreat', 'tornadoDamageThreat', 'flashFloodDamageThreat'].map(first);
  const rank = ['CONSIDERABLE', 'DESTRUCTIVE', 'CATASTROPHIC'];
  const damage = threats.reduce((best, t) => (rank.indexOf(t.toUpperCase()) > rank.indexOf(best) ? t.toUpperCase() : best), '');
  return {
    maxWindGustKmh: Math.round(kmh),
    maxHailSizeMm: Math.round(hail * 25.4),
    tornadoDetection: first('tornadoDetection').toUpperCase(),
    damageThreat: damage,
  };
}

// A short issuer name, as "NWS OUN" from the VTEC office KOUN.
function sourceName(p) {
  const office = p.parameters?.VTEC?.[0]?.split('.')[2];
  if (office) return `NWS ${office.replace(/^[KP]/, '')}`;
  const name = p.senderName ?? '';
  return name.length <= 16 ? name : name.slice(0, 16);
}

function outerRing(geometry) {
  if (!geometry) return null;
  const rings = geometry.type === 'Polygon' ? [geometry.coordinates[0]]
    : geometry.type === 'MultiPolygon' ? geometry.coordinates.map((p) => p[0]) : [];
  if (!rings.length) return null;
  const area = (r) => Math.abs(r.reduce((s, [x, y], i) => { const [x2, y2] = r[(i + 1) % r.length]; return s + x * y2 - x2 * y; }, 0));
  const ring = rings.reduce((a, b) => (area(b) > area(a) ? b : a));
  const pts = ring.map(([lon, lat]) => [lat, lon]);
  const [f, l] = [pts[0], pts[pts.length - 1]];
  if (pts.length > 1 && f[0] === l[0] && f[1] === l[1]) pts.pop(); // GeoJSON repeats the first point
  return pts.length >= 3 ? pts : null;
}

/**
 * A made-up warning for testing, labelled TEST everywhere: a polygon about
 * 30 x 15 km around (lat, lon), oriented south-west to north-east, expiring
 * in 45 minutes.
 */
export function testAlert(lat, lon, now) {
  const k = 1 / 111; // degrees per km of latitude
  const kx = k / Math.cos((lat * Math.PI) / 180);
  const corner = (along, across) => {
    const a = Math.PI / 4; // north-east
    const east = along * Math.cos(a) - across * Math.sin(a), north = along * Math.sin(a) + across * Math.cos(a);
    return [+(lat + north * k).toFixed(2), +(lon + east * kx).toFixed(2)];
  };
  const expires = new Date(now.getTime() + 45 * 60 * 1000);
  return {
    id: `TEST-${now.getTime()}`,
    event: 'Severe Thunderstorm Warning',
    headline: `TEST Severe Thunderstorm Warning until ${expires.toISOString().slice(11, 16)} UTC - TEST, NOT A REAL WARNING`,
    areaDesc: 'TEST',
    sent: now.toISOString(),
    expires: expires.toISOString(),
    messageType: 'Alert',
    references: [],
    polygon: [corner(-15, -7.5), corner(-15, 7.5), corner(15, 7.5), corner(15, -7.5)],
    test: true,
    status: 'Test',
    severity: 'Severe',
    urgency: 'Immediate',
    certainty: 'Observed',
    sameEvent: 'SVR',
    sameCodes: [],
    ugc: [],
    vtec: null,
    source: 'TEST',
  };
}
