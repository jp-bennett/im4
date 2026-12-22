// Base reflectivity from the Iowa Environmental Mesonet's US NEXRAD composite
// (https://mesonet.agron.iastate.edu/docs/nexrad_mosaic/). The composite is an
// indexed PNG whose index i means i * 0.5 - 32 dBZ; its map service draws
// those indices in the composite's own palette colours, so each pixel's
// colour gives its dBZ back exactly.
import { head, decode } from './png.mjs';
import { mx, my, metres } from './mercator.mjs';
import { fetchWithRetry } from './http.mjs';

const COMPOSITE = 'https://mesonet.agron.iastate.edu/data/gis/images/4326/USCOMP/n0q_0.png';
const WMS = 'https://mesonet.agron.iastate.edu/cgi-bin/wms/nexrad/n0q.cgi';

/**
 * The composite's palette and generation time, from the first 4 KB of the
 * composite file: { generated: Date, dbzOf: Map<rgb, dBZ> }.
 */
export async function radarStatus({ userAgent, fetchImpl = fetchWithRetry }) {
  const res = await fetchImpl(COMPOSITE, { headers: { 'User-Agent': userAgent, Range: 'bytes=0-4095' } });
  if (!res.ok) throw new Error(`radar composite: HTTP ${res.status}`);
  const { palette, text } = head(Buffer.from(await res.arrayBuffer()));
  if (!palette || !text.gentime) throw new Error('radar composite header has no palette or time');
  const dbzOf = new Map();
  for (let i = 0; i < palette.length / 3; i++) {
    const key = (palette[i * 3] << 16) | (palette[i * 3 + 1] << 8) | palette[i * 3 + 2];
    if (!dbzOf.has(key)) dbzOf.set(key, i * 0.5 - 32);
  }
  return { generated: new Date(text.gentime), dbzOf };
}

/**
 * Reflectivity over a map area as cells x cells dBZ values (NaN: no echo).
 * Each cell takes oversample x oversample samples and keeps a high one: the
 * k-th strongest, with k a quarter of the samples (the 4th of 16). A storm
 * core covers many samples and keeps its strength; a lone bright speckle,
 * such as clutter from a wind farm, does not colour the whole cell.
 * edges: { north, west, south, east } in degrees.
 */
export async function fetchReflectivity({ edges, cells, status, userAgent, oversample = 4, top = 0.25, fetchImpl = fetchWithRetry }) {
  const [x0, y0] = metres(mx(edges.west), my(edges.north));
  const [x1, y1] = metres(mx(edges.east), my(edges.south));
  const size = cells * oversample;
  const url = `${WMS}?SERVICE=WMS&VERSION=1.1.1&REQUEST=GetMap&LAYERS=nexrad-n0q-900913&STYLES=` +
    `&SRS=EPSG:3857&BBOX=${x0},${y1},${x1},${y0}&WIDTH=${size}&HEIGHT=${size}&FORMAT=image/png&TRANSPARENT=TRUE`;
  const res = await fetchImpl(url, { headers: { 'User-Agent': userAgent } });
  if (!res.ok) throw new Error(`radar map: HTTP ${res.status}`);
  const img = decode(Buffer.from(await res.arrayBuffer()));
  if (img.width !== size || img.height !== size) throw new Error(`radar map is ${img.width}x${img.height}, not ${size}x${size}`);
  const samples = Array.from({ length: cells * cells }, () => []);
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      const p = (y * size + x) * 4;
      if (img.rgba[p + 3] === 0) continue;
      const v = status.dbzOf.get((img.rgba[p] << 16) | (img.rgba[p + 1] << 8) | img.rgba[p + 2]);
      if (v !== undefined) samples[Math.floor(y / oversample) * cells + Math.floor(x / oversample)].push(v);
    }
  }
  const k = Math.max(1, Math.ceil(top * oversample * oversample));
  return Float32Array.from(samples, (s) => (s.length < k ? NaN : s.sort((a, b) => b - a)[k - 1]));
}
