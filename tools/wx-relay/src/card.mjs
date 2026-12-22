// The im4 radar card: reflectivity in radar colours and the warning outline,
// on a square canvas pinned to a map area.
import { mx, my, lonOf, latOf } from './mercator.mjs';
import { encodePacketMedia } from './packet.mjs';

// Radar colours (dBZ threshold, 0xRGB in the rgb4096 profile).
export const LEVELS = [[20, 0x0d0], [30, 0x080], [40, 0xfe0], [45, 0xf80], [50, 0xd00], [60, 0xd0d]];
const NO_ECHO = 0x000; // transparent

// NWS warning outline colours.
const OUTLINE = { 'Tornado Warning': 0xf00, 'Severe Thunderstorm Warning': 0xfa0, 'Flash Flood Warning': 0x800 };

// levels defaults to the full scale also when map() passes an index.
export const colourOf = (dbz, levels) => {
  if (!Array.isArray(levels)) levels = LEVELS;
  let c = NO_ECHO;
  for (const [t, colour] of levels) if (dbz >= t) c = colour;
  return c;
};

// When a busy radar picture does not fit one packet, the card keeps less of
// it, in this order. Each step keeps the colours of the full scale, so a
// colour always means the same reflectivity; it only leaves the weaker
// echoes out. The last resort is the warning outline alone.
export const ATTEMPTS = [
  { detail: 'full', levels: LEVELS, sizes: [48, 40, 32] },
  { detail: 'no light rain', levels: LEVELS.filter(([t]) => t >= 30), sizes: [40, 32] },
  { detail: 'heavy cores only', levels: LEVELS.filter(([t]) => t >= 45), sizes: [32, 24] },
  { detail: 'outline only', levels: null, sizes: [48] },
];

/**
 * A square area around the polygon with a margin on each side, at least
 * minWidth degrees of longitude wide: { north, west, east }.
 */
export function chooseArea(polygon, { margin = 0.35, minWidth = 0.45 } = {}) {
  const xs = polygon.map(([, lon]) => mx(lon)), ys = polygon.map(([lat]) => my(lat));
  const cx = (Math.min(...xs) + Math.max(...xs)) / 2, cy = (Math.min(...ys) + Math.max(...ys)) / 2;
  const span = Math.max(Math.max(...xs) - Math.min(...xs), Math.max(...ys) - Math.min(...ys));
  const size = Math.max(span * (1 + 2 * margin), minWidth / 360);
  const round7 = (v) => Math.round(v * 1e7) / 1e7;
  return { north: round7(latOf(cy - size / 2)), west: round7(lonOf(cx - size / 2)), east: round7(lonOf(cx + size / 2)) };
}

/**
 * Builds the card for an alert: { bytes (im4), media (PacketMedia), area,
 * edges, cells, detail }. Goes through attempts (ATTEMPTS by default), each
 * a radar scale and canvas sizes to try, until the packet fits; radar is
 * fetched once per canvas size.
 */
export async function buildCard({ Im4, alert, area, radarFor, attempts = ATTEMPTS }) {
  const radar = new Map(); // cells -> dBZ
  for (const { detail, levels, sizes } of attempts) {
    for (const cells of sizes) {
      const card = await cardOf({ Im4, alert, area, radar, radarFor, levels, cells });
      if (card) return { ...card, detail };
    }
  }
  throw new Error('radar card does not fit in one packet at any size');
}

async function cardOf({ Im4, alert, area, radar, radarFor, levels, cells }) {
  const edges = Im4.mapAreaEdges(area, cells, cells);
  const figures = [];
  if (levels) {
    if (!radar.has(cells)) radar.set(cells, await radarFor(edges, cells));
    const pixels = Array.from(radar.get(cells), (dbz) => colourOf(dbz, levels));
    // A raster layer with no echo at all adds nothing.
    if (pixels.some((c) => c !== NO_ECHO)) {
      figures.push({ type: 'raster', x: 0, y: 0, width: cells, height: cells, pixels, transparent: NO_ECHO });
    }
  }
  const points = [];
  for (const [lat, lon] of alert.polygon) {
    const c = Im4.mapAreaCell(area, cells, cells, lat, lon);
    const p = [Math.floor(c.x), Math.floor(c.y)];
    const last = points[points.length - 1];
    if (!last || last[0] !== p[0] || last[1] !== p[1]) points.push(p);
  }
  if (points.length > 1 && points[0][0] === points.at(-1)[0] && points[0][1] === points.at(-1)[1]) points.pop();
  if (points.length >= 3) figures.push({ type: 'path', points, closed: true, style: { stroke: 0, strokeWidth: 1 } });
  if (!figures.length) return null;
  const document = {
    mode: figures.some((f) => f.type === 'raster') ? 'mixed' : 'vector', width: cells, height: cells, profile: 'rgb4096',
    palette: [OUTLINE[alert.event] ?? 0xf0f], background: null,
    initialStyle: { stroke: 0, strokeWidth: 1 }, figures,
  };
  const bytes = Im4.encode(document, { compression: 'normal' });
  const areaE7 = { northI: Math.round(area.north * 1e7), westI: Math.round(area.west * 1e7), eastI: Math.round(area.east * 1e7) };
  try {
    return { bytes, media: encodePacketMedia({ im4: bytes, area: areaE7 }), area, edges, cells, document };
  } catch {
    return null; // too big for one packet
  }
}
