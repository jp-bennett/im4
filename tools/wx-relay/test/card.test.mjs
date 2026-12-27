import { test } from 'node:test';
import assert from 'node:assert/strict';
import { deflateSync } from 'node:zlib';
import { chooseArea, buildOutlineCard, buildClearedOutlineCard, buildRadarCard, colourOf, ATTEMPTS, LEVELS, OUTLINE_SIZES } from '../src/card.mjs';
import { decodePacketMedia, payloadLimit } from '../src/packet.mjs';
import { radarStatus, fetchReflectivity } from '../src/radar.mjs';
import { mx, my } from '../src/mercator.mjs';
import { testAlert } from '../src/nws.mjs';
import { Im4 } from '../src/im4.mjs';

const alert = testAlert(40.02, -88.99, new Date('2026-12-17T17:00:00Z'));

test('the area is square in Web Mercator and holds the polygon with a margin', () => {
  const area = chooseArea(alert.polygon);
  const e = Im4.mapAreaEdges(area, 48, 48);
  const width = mx(e.east) - mx(e.west), height = my(e.south) - my(e.north);
  assert.ok(Math.abs(width - height) < 1e-12);
  for (const [lat, lon] of alert.polygon) {
    const c = Im4.mapAreaCell(area, 48, 48, lat, lon);
    assert.ok(c.x > 48 * 0.15 && c.x < 48 * 0.85 && c.y > 48 * 0.15 && c.y < 48 * 0.85, `${lat},${lon} -> ${c.x},${c.y}`);
  }
});

test('a small polygon still gets at least the minimum width', () => {
  const area = chooseArea([[35, -98], [35.01, -98], [35.01, -97.99]]);
  assert.ok(Math.abs(area.east - area.west - 0.45) < 1e-6);
});

test('dBZ map to radar colours at the thresholds', () => {
  assert.deepEqual([NaN, 19.5, 20, 30, 40, 45, 50, 60, 75].map(colourOf), [0, 0, 0x0d0, 0x080, 0xfe0, 0xf80, 0xd00, 0xd0d, 0xd0d]);
});

test('the cleared outline card is empty, over the outline\'s area, and fits as a reply', () => {
  const area = chooseArea(alert.polygon);
  const card = buildClearedOutlineCard({ Im4, alert, area });
  assert.equal(card.kind, 'outline');
  assert.equal(card.cleared, true);
  assert.ok(card.media.length <= payloadLimit({ reply: true }));
  const m = decodePacketMedia(card.media);
  assert.deepEqual(m.area, { northI: Math.round(area.north * 1e7), westI: Math.round(area.west * 1e7), eastI: Math.round(area.east * 1e7) });
  assert.deepEqual(Im4.decode(m.im4).figures, []);
});

test('the outline card is the warning polygon alone, on a fine grid, pinned to its area', () => {
  const area = chooseArea(alert.polygon);
  const card = buildOutlineCard({ Im4, alert, area });
  assert.equal(card.kind, 'outline');
  assert.equal(card.cells, OUTLINE_SIZES[0]);
  assert.ok(card.media.length <= payloadLimit({ reply: true }));
  const m = decodePacketMedia(card.media);
  assert.deepEqual(m.area, { northI: Math.round(area.north * 1e7), westI: Math.round(area.west * 1e7), eastI: Math.round(area.east * 1e7) });
  const doc = Im4.decode(m.im4);
  assert.equal(doc.mode, 'vector');
  assert.deepEqual(doc.figures.map((f) => f.type), ['path']);
  const outline = doc.figures[0];
  assert.equal(outline.points.length, 4);
  // Each vertex lands within the cell its latitude and longitude fall in.
  outline.points.forEach(([x, y], i) => {
    const [lat, lon] = alert.polygon[i];
    const c = Im4.mapAreaCell(area, card.cells, card.cells, lat, lon);
    assert.deepEqual([x, y], [Math.floor(c.x), Math.floor(c.y)]);
  });
  assert.equal(Im4.colorOf('rgb4096', doc.palette[outline.style.stroke]) >>> 0, 0xffffaa00); // severe thunderstorm orange
});

test('an outline with too many vertices for the finest grid uses a coarser one', () => {
  // A jagged polygon of 150 vertices; real NWS polygons have a few dozen.
  const polygon = Array.from({ length: 150 }, (_, i) => {
    const a = (i / 150) * 2 * Math.PI, r = 0.2 + (i % 2) * 0.05;
    return [34.5 + r * Math.sin(a), -98.4 + r * Math.cos(a)];
  });
  const card = buildOutlineCard({ Im4, alert: { ...alert, polygon }, area: chooseArea(polygon) });
  assert.ok(card.cells < OUTLINE_SIZES[0]);
  assert.ok(card.media.length <= payloadLimit({ reply: true }));
});

test('the radar card is the radar alone, pinned to its area', async () => {
  const area = chooseArea(alert.polygon);
  const card = await buildRadarCard({ Im4, area, radarFor: (edges, cells) => new Float32Array(cells * cells).map((_, i) => (i % cells < 24 ? 35 : NaN)) });
  assert.equal(card.kind, 'radar');
  assert.equal(card.cells, 48);
  assert.equal(card.detail, 'full');
  const m = decodePacketMedia(card.media);
  assert.deepEqual(m.area, { northI: Math.round(area.north * 1e7), westI: Math.round(area.west * 1e7), eastI: Math.round(area.east * 1e7) });
  const doc = Im4.decode(m.im4);
  assert.deepEqual(doc.figures.map((f) => f.type), ['raster']);
  assert.equal(doc.figures[0].pixels[0], 0x080);
  assert.equal(doc.figures[0].pixels[47], 0); // no echo: transparent
});

test('on a channel known not to sign, a card may use the bytes a signature would take', async () => {
  const busy = (edges, cells) => new Float32Array(cells * cells).map((_, i) => 20 + ((i * 7919) % 45));
  const attempts = [{ detail: 'full', levels: LEVELS, sizes: [48, 44, 40, 36, 32, 28, 24, 20, 16, 12] }];
  const safe = await buildRadarCard({ Im4, area: chooseArea(alert.polygon), radarFor: busy, attempts });
  const roomy = await buildRadarCard({ Im4, area: chooseArea(alert.polygon), radarFor: busy, attempts, security: 'plain' });
  assert.ok(safe.media.length <= payloadLimit());
  assert.ok(roomy.media.length <= payloadLimit({ security: 'plain' }));
  assert.ok(roomy.cells >= safe.cells);
});

test('a radar card with no echo is still made, so it replaces the last one', async () => {
  const card = await buildRadarCard({ Im4, area: chooseArea(alert.polygon), radarFor: (edges, cells) => new Float32Array(cells * cells).fill(NaN) });
  const raster = Im4.decode(decodePacketMedia(card.media).im4).figures[0];
  assert.ok(raster.pixels.every((c) => c === 0));
});

// Pseudo-random reflectivity across all levels: far too busy for 48 x 48 cells in one packet.
const noise = (edges, cells) => {
  let seed = 1;
  return new Float32Array(cells * cells).map(() => { seed = (seed * 1103515245 + 12345) % 2147483648; return 15 + (seed % 50); });
};

test('a radar card too big for one packet is made on a coarser canvas', async () => {
  const card = await buildRadarCard({ Im4, area: chooseArea(alert.polygon), radarFor: noise, attempts: [{ detail: 'full', levels: LEVELS, sizes: [48, 24, 12] }] });
  assert.ok(card.cells < 48);
  assert.ok(card.media.length <= payloadLimit());
});

test('a radar picture too busy for any canvas keeps only its stronger echoes, in the full scale\'s colours', async () => {
  let calls = 0;
  const radarFor = (edges, cells) => { calls++; return noise(edges, cells); };
  const card = await buildRadarCard({ Im4, area: chooseArea(alert.polygon), radarFor });
  assert.notEqual(card.detail, 'full');
  assert.ok(card.media.length <= payloadLimit());
  const kept = ATTEMPTS.find((a) => a.detail === card.detail).levels.map(([, c]) => c);
  const raster = card.document.figures.find((f) => f.type === 'raster');
  assert.ok(raster.pixels.every((c) => c === 0 || kept.includes(c)));
  assert.ok(kept.every((c) => LEVELS.some(([, l]) => l === c)));
  assert.ok(calls <= new Set(ATTEMPTS.flatMap((a) => a.sizes)).size); // one fetch per size at most
});

test('the radar area holds every warning when given all their vertices', () => {
  const a = [[34.4, -98.6], [34.3, -98.5], [34.6, -98.2]], b = [[35.2, -97.9], [35.0, -97.7], [35.3, -97.6]];
  const area = chooseArea([...a, ...b]);
  for (const [lat, lon] of [...a, ...b]) {
    const c = Im4.mapAreaCell(area, 48, 48, lat, lon);
    assert.ok(c.x > 0 && c.x < 48 && c.y > 0 && c.y < 48);
  }
});

// A minimal PNG writer for the fake map service: RGBA, no filters.
function rgbaPng(width, height, rgba) {
  const crcTable = Array.from({ length: 256 }, (_, n) => { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0; });
  const crc = (b) => { let c = 0xffffffff; for (const x of b) c = crcTable[(c ^ x) & 0xff] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; };
  const chunk = (type, data) => { const t = Buffer.from(type, 'latin1'); const len = Buffer.alloc(4); len.writeUInt32BE(data.length); const c = Buffer.alloc(4); c.writeUInt32BE(crc(Buffer.concat([t, data]))); return Buffer.concat([len, t, data, c]); };
  const ihdr = Buffer.alloc(13); ihdr.writeUInt32BE(width, 0); ihdr.writeUInt32BE(height, 4); ihdr[8] = 8; ihdr[9] = 6;
  const raw = Buffer.alloc((width * 4 + 1) * height);
  for (let y = 0; y < height; y++) Buffer.from(rgba.subarray(y * width * 4, (y + 1) * width * 4)).copy(raw, y * (width * 4 + 1) + 1);
  return Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk('IHDR', ihdr), chunk('IDAT', deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]);
}

test('radar colours turn back into dBZ; with 2 x 2 samples a cell keeps its strongest', async () => {
  // Palette: index i is i * 0.5 - 32 dBZ; use three distinct colours.
  const palette = Buffer.alloc(768);
  const put = (i, r, g, b) => palette.set([r, g, b], i * 3);
  put(104, 75, 214, 144); // 20 dBZ
  put(144, 234, 210, 4); // 40 dBZ
  put(164, 255, 0, 0); // 50 dBZ
  const head = Buffer.concat([
    rgbaPng(1, 1, new Uint8Array(4)).subarray(0, 33), // signature and IHDR
    (() => { const len = Buffer.alloc(4); len.writeUInt32BE(768); return Buffer.concat([len, Buffer.from('PLTE'), palette, Buffer.alloc(4)]); })(),
    (() => { const d = Buffer.from('gentime\u00002026-12-17T16:48:43Z', 'latin1'); const len = Buffer.alloc(4); len.writeUInt32BE(d.length); return Buffer.concat([len, Buffer.from('tEXt'), d, Buffer.alloc(4)]); })(),
  ]);
  const cells = 2, over = 2, size = cells * over;
  const rgba = new Uint8Array(size * size * 4);
  const px = (x, y, c) => rgba.set([...c, 255], (y * size + x) * 4);
  px(0, 0, [255, 0, 0]); px(1, 1, [75, 214, 144]); // cell (0,0): 50, then 20 -> still 50
  px(2, 0, [234, 210, 4]); // cell (1,0): 40
  px(0, 2, [1, 2, 3]); // cell (0,1): a colour not in the palette -> no echo
  const fake = async (url) => ({
    ok: true,
    arrayBuffer: async () => (url.includes('n0q_0.png') ? head : rgbaPng(size, size, rgba)),
  });
  const status = await radarStatus({ userAgent: 'test', fetchImpl: fake });
  assert.equal(status.generated.toISOString(), '2026-12-17T16:48:43.000Z');
  const dbz = await fetchReflectivity({ edges: { north: 35, west: -99, south: 34, east: -98 }, cells, status, userAgent: 'test', oversample: over, fetchImpl: fake });
  assert.deepEqual([...dbz].map((v) => (Number.isNaN(v) ? null : v)), [50, 40, null, null]);
});

test('with 4 x 4 samples a cell keeps its 4th strongest, so lone speckles drop out', async () => {
  const palette = Buffer.alloc(768);
  palette.set([255, 0, 0], 164 * 3); // 50 dBZ
  palette.set([234, 210, 4], 144 * 3); // 40 dBZ
  palette.set([255, 245, 255], 184 * 3); // 60 dBZ
  const len = (n) => { const b = Buffer.alloc(4); b.writeUInt32BE(n); return b; };
  const text = Buffer.from('gentime\u00002026-12-17T16:48:43Z', 'latin1');
  const head = Buffer.concat([rgbaPng(1, 1, new Uint8Array(4)).subarray(0, 33), len(768), Buffer.from('PLTE'), palette, Buffer.alloc(4), len(text.length), Buffer.from('tEXt'), text, Buffer.alloc(4)]);
  const cells = 2, over = 4, size = cells * over;
  const rgba = new Uint8Array(size * size * 4);
  const px = (x, y, c) => rgba.set([...c, 255], (y * size + x) * 4);
  px(1, 1, [255, 245, 255]); // cell (0,0): one 60 dBZ speckle alone -> no echo
  for (let i = 0; i < 4; i++) px(4 + i, 0, [255, 0, 0]); // cell (1,0): four at 50 ...
  px(4, 1, [255, 245, 255]); //            ... and one at 60 -> 50
  for (let i = 0; i < 3; i++) px(i, 4, [234, 210, 4]); // cell (0,1): three at 40 -> no echo
  const fake = async (url) => ({ ok: true, arrayBuffer: async () => (url.includes('n0q_0.png') ? head : rgbaPng(size, size, rgba)) });
  const status = await radarStatus({ userAgent: 'test', fetchImpl: fake });
  const dbz = await fetchReflectivity({ edges: { north: 35, west: -99, south: 34, east: -98 }, cells, status, userAgent: 'test', oversample: over, fetchImpl: fake });
  assert.deepEqual([...dbz].map((v) => (Number.isNaN(v) ? null : v)), [null, 50, null, null]);
});

test('a radar card can carry the outlines over the radar, each in its NWS colour', async () => {
  const tornado = { ...alert, event: 'Tornado Warning', polygon: alert.polygon.map(([lat, lon]) => [lat + 0.05, lon + 0.05]) };
  const area = chooseArea([...alert.polygon, ...tornado.polygon], { margin: 0.15 });
  const card = await buildRadarCard({ Im4, area, outlines: [alert, tornado], radarFor: (edges, cells) => new Float32Array(cells * cells).fill(35) });
  assert.ok(card.media.length <= payloadLimit());
  const doc = Im4.decode(decodePacketMedia(card.media).im4);
  assert.deepEqual(doc.figures.map((f) => f.type), ['raster', 'path', 'path']); // outlines drawn last, on top
  const colours = doc.figures.slice(1).map((f) => Im4.colorOf('rgb4096', doc.palette[f.style.stroke]) >>> 0);
  assert.deepEqual(colours, [0xffffaa00, 0xffff0000]);
});

test('without radar, a radar card carries the outlines alone, or nothing, to clear the map', async () => {
  const area = chooseArea(alert.polygon);
  const outlinesOnly = await buildRadarCard({ Im4, area, outlines: [alert], radarFor: null });
  assert.deepEqual(Im4.decode(decodePacketMedia(outlinesOnly.media).im4).figures.map((f) => f.type), ['path']);
  const clear = await buildRadarCard({ Im4, area, radarFor: null });
  const m = decodePacketMedia(clear.media);
  assert.deepEqual(Im4.decode(m.im4).figures, []);
  assert.ok(m.area); // pinned, so a client knows it is a map card
});
