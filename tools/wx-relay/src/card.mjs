// The im4 radar card: reflectivity in radar colours and the warning outline,
// on a square canvas pinned to a map area.
import { mx, my, lonOf, latOf } from './mercator.mjs';
import { encodePacketMedia, payloadLimit, PORTNUM } from './packet.mjs';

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

// Two kinds of card. A warning's outline card is a reply to its text: the
// outline alone, as a vector, so it is small and can use a fine grid. The
// radar card stands alone: one radar picture covering every active warning,
// sent again on a schedule, each one replacing the last, so radar is never
// drawn twice over the same place.

// When a busy radar picture does not fit one packet, the radar card keeps
// less of it, in this order. Each step keeps the colours of the full scale,
// so a colour always means the same reflectivity; it only leaves the weaker
// echoes out.
export const ATTEMPTS = [
  { detail: 'full', levels: LEVELS, sizes: [48, 40, 32] },
  { detail: 'no light rain', levels: LEVELS.filter(([t]) => t >= 30), sizes: [40, 32] },
  { detail: 'heavy cores only', levels: LEVELS.filter(([t]) => t >= 45), sizes: [32, 24, 16] },
];

/** Canvas sizes for an outline card, finest first. */
export const OUTLINE_SIZES = [128, 96, 64, 48, 32, 16];

/**
 * A square area around the points ([lat, lon] pairs: one polygon, or the
 * vertices of several) with a margin on each side, at least minWidth degrees
 * of longitude wide: { north, west, east }.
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
 * The outline card for an alert: { kind: 'outline', bytes (im4), media
 * (PacketMedia), area, edges, cells, document }, on the finest canvas whose
 * packet fits.
 */
export function buildOutlineCard({ Im4, alert, area, sizes = OUTLINE_SIZES, security = 'any' }) {
  const limit = payloadLimit({ reply: true, security }); // a reply to the warning's text
  for (const cells of sizes) {
    const points = [];
    for (const [lat, lon] of alert.polygon) {
      const c = Im4.mapAreaCell(area, cells, cells, lat, lon);
      const p = [Math.floor(c.x), Math.floor(c.y)];
      const last = points[points.length - 1];
      if (!last || last[0] !== p[0] || last[1] !== p[1]) points.push(p);
    }
    if (points.length > 1 && points[0][0] === points.at(-1)[0] && points[0][1] === points.at(-1)[1]) points.pop();
    if (points.length < 3) continue;
    const card = cardOf({
      Im4, area, cells, limit, palette: [OUTLINE[alert.event] ?? 0xf0f],
      figures: [{ type: 'path', points, closed: true, style: { stroke: 0, strokeWidth: 1 } }],
    });
    if (card) return { kind: 'outline', ...card };
  }
  throw new Error('outline card does not fit in one packet at any size');
}

/**
 * An outline card with nothing in it, over the same area as the warning's
 * outline: sent as a reply to the warning's text when it expires or is
 * cancelled, so it replaces the outline and the client's map clears.
 */
export function buildClearedOutlineCard({ Im4, alert, area, security = 'any' }) {
  const limit = payloadLimit({ reply: true, security });
  const card = cardOf({ Im4, area, cells: 16, limit, palette: [0x000], figures: [] }); // im4 needs one colour; no figure uses it
  if (!card) throw new Error('cleared outline card does not fit in one packet');
  return { kind: 'outline', cleared: true, ...card };
}

// The warning polygons as closed paths on a cells x cells grid over area,
// in NWS colours: { palette, paths }.
function outlinePaths(Im4, alerts, area, cells) {
  const palette = [], paths = [];
  for (const alert of alerts) {
    const colour = OUTLINE[alert.event] ?? 0xf0f;
    if (!palette.includes(colour)) palette.push(colour);
    const points = [];
    for (const [lat, lon] of alert.polygon) {
      const c = Im4.mapAreaCell(area, cells, cells, lat, lon);
      const p = [Math.floor(c.x), Math.floor(c.y)];
      const last = points[points.length - 1];
      if (!last || last[0] !== p[0] || last[1] !== p[1]) points.push(p);
    }
    if (points.length > 1 && points[0][0] === points.at(-1)[0] && points[0][1] === points.at(-1)[1]) points.pop();
    if (points.length >= 3) {
      paths.push({ type: 'path', points, closed: true, style: { stroke: palette.indexOf(colour), strokeWidth: 1 } });
    }
  }
  return { palette, paths };
}

/**
 * The radar card for an area: { kind: 'radar', bytes, media, area, edges,
 * cells, document, detail }. Goes through attempts (ATTEMPTS by default),
 * each a radar scale and canvas sizes, until the packet fits; radar is
 * fetched once per canvas size. A picture with no echo is still sent, so it
 * replaces the last one.
 *
 * With outlines (alerts), their polygons are drawn over the radar: the card
 * is then the whole picture, for when no texts or outline cards are sent.
 * With radarFor null, the card has the outlines alone, or nothing at all: a
 * card that clears the last one.
 */
export async function buildRadarCard({ Im4, area, radarFor, outlines = [], attempts = ATTEMPTS, security = 'any', wrap = asPacketMedia }) {
  const limit = payloadLimit({ reply: false, security });
  if (!radarFor) attempts = [{ detail: 'no radar', levels: null, sizes: [48, 40, 32, 24] }];
  const radar = new Map(); // cells -> dBZ
  for (const { detail, levels, sizes } of attempts) {
    for (const cells of sizes) {
      const { palette, paths } = outlinePaths(Im4, outlines, area, cells);
      const figures = [];
      if (levels) {
        if (!radar.has(cells)) radar.set(cells, await radarFor(Im4.mapAreaEdges(area, cells, cells), cells));
        const pixels = Array.from(radar.get(cells), (dbz) => colourOf(dbz, levels));
        figures.push({ type: 'raster', x: 0, y: 0, width: cells, height: cells, pixels, transparent: NO_ECHO });
      }
      figures.push(...paths);
      const card = cardOf({
        Im4, area, cells, limit, figures, wrap,
        palette: palette.length ? palette : [0x000], // im4 needs one; then no figure uses it
      });
      if (card) return { kind: 'radar', ...card, detail };
    }
  }
  throw new Error('radar card does not fit in one packet at any size');
}

// How a card's im4 goes on the air: as PacketMedia on PACKET_MEDIA_APP, or
// (wx-relay's alerts protocol) as a WeatherAndAlerts MapLayer. Each takes the
// im4 bytes, the area in 1e-7 degrees and the byte limit, and returns
// { media, portnum }, throwing when it does not fit.
function asPacketMedia(im4, area, limit) {
  return { media: encodePacketMedia({ im4, area }, limit), portnum: PORTNUM };
}

function cardOf({ Im4, area, cells, limit, palette, figures, wrap = asPacketMedia }) {
  const document = {
    mode: figures.some((f) => f.type === 'raster') ? 'mixed' : 'vector', width: cells, height: cells, profile: 'rgb4096',
    palette, background: null, initialStyle: { stroke: 0, strokeWidth: 1 }, figures,
  };
  const bytes = Im4.encode(document, { compression: 'normal' });
  const areaE7 = { northI: Math.round(area.north * 1e7), westI: Math.round(area.west * 1e7), eastI: Math.round(area.east * 1e7) };
  try {
    const edges = Im4.mapAreaEdges(area, cells, cells);
    return { bytes, ...wrap(bytes, areaE7, limit), area, edges, cells, document };
  } catch {
    return null; // too big for one packet
  }
}
