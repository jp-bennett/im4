// The im4 radar card: reflectivity in radar colours and the warning outline,
// on a square canvas pinned to a map area.
import { mx, my, lonOf, latOf } from './mercator.mjs';
import { encodePacketMedia } from './packet.mjs';

// Radar colours (dBZ threshold, 0xRGB in the rgb4096 profile).
export const LEVELS = [[20, 0x0d0], [30, 0x080], [40, 0xfe0], [45, 0xf80], [50, 0xd00], [60, 0xd0d]];
const NO_ECHO = 0x000; // transparent

// NWS warning outline colours.
const OUTLINE = { 'Tornado Warning': 0xf00, 'Severe Thunderstorm Warning': 0xfa0, 'Flash Flood Warning': 0x800 };

export const colourOf = (dbz) => {
  let c = NO_ECHO;
  for (const [t, colour] of LEVELS) if (dbz >= t) c = colour;
  return c;
};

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
 * edges, cells }. Shrinks the canvas until the packet fits.
 */
export async function buildCard({ Im4, alert, area, radarFor, sizes = [48, 40, 32] }) {
  for (const cells of sizes) {
    const edges = Im4.mapAreaEdges(area, cells, cells);
    const dbz = await radarFor(edges, cells);
    const figures = [{
      type: 'raster', x: 0, y: 0, width: cells, height: cells,
      pixels: Array.from(dbz, colourOf), transparent: NO_ECHO,
    }];
    const points = [];
    for (const [lat, lon] of alert.polygon) {
      const c = Im4.mapAreaCell(area, cells, cells, lat, lon);
      const p = [Math.floor(c.x), Math.floor(c.y)];
      const last = points[points.length - 1];
      if (!last || last[0] !== p[0] || last[1] !== p[1]) points.push(p);
    }
    if (points.length > 1 && points[0][0] === points.at(-1)[0] && points[0][1] === points.at(-1)[1]) points.pop();
    if (points.length >= 3) figures.push({ type: 'path', points, closed: true, style: { stroke: 0, strokeWidth: 1 } });
    const document = {
      mode: 'mixed', width: cells, height: cells, profile: 'rgb4096',
      palette: [OUTLINE[alert.event] ?? 0xf0f], background: null,
      initialStyle: { stroke: 0, strokeWidth: 1 }, figures,
    };
    const bytes = Im4.encode(document, { compression: 'normal' });
    const areaE7 = { northI: Math.round(area.north * 1e7), westI: Math.round(area.west * 1e7), eastI: Math.round(area.east * 1e7) };
    try {
      return { bytes, media: encodePacketMedia({ im4: bytes, area: areaE7 }), area, edges, cells, document };
    } catch {
      // Too big for one packet: try a coarser canvas.
    }
  }
  throw new Error('radar card does not fit in one packet at any size');
}
