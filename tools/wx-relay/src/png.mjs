// A small PNG reader: 8-bit greyscale, RGB, RGBA and indexed images, not
// interlaced. Enough for map-service images and the radar composite header.
import { inflateSync } from 'node:zlib';

const SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);

/** The chunks of a PNG, stopping early if the data ends (as with a range request). */
export function chunks(buf) {
  if (buf.length < 8 || !buf.subarray(0, 8).equals(SIGNATURE)) throw new Error('not a PNG');
  const out = [];
  for (let i = 8; i + 8 <= buf.length; ) {
    const length = buf.readUInt32BE(i);
    const type = buf.toString('latin1', i + 4, i + 8);
    if (i + 12 + length > buf.length) {
      out.push({ type, data: null, truncated: true });
      break;
    }
    out.push({ type, data: buf.subarray(i + 8, i + 8 + length) });
    i += 12 + length;
    if (type === 'IEND') break;
  }
  return out;
}

/** Palette and text fields from the chunks before the image data. */
export function head(buf) {
  let palette = null;
  const text = {};
  for (const c of chunks(buf)) {
    if (c.type === 'IDAT') break;
    if (c.type === 'PLTE' && c.data) palette = c.data;
    if (c.type === 'tEXt' && c.data) {
      const zero = c.data.indexOf(0);
      text[c.data.toString('latin1', 0, zero)] = c.data.toString('latin1', zero + 1);
    }
  }
  return { palette, text };
}

/** Decodes a whole PNG to { width, height, rgba }. */
export function decode(buf) {
  const all = chunks(buf);
  const ihdr = all.find((c) => c.type === 'IHDR')?.data;
  if (!ihdr) throw new Error('PNG has no header');
  const width = ihdr.readUInt32BE(0), height = ihdr.readUInt32BE(4);
  const depth = ihdr[8], colour = ihdr[9], interlace = ihdr[12];
  const channels = { 0: 1, 2: 3, 3: 1, 4: 2, 6: 4 }[colour];
  if (depth !== 8 || !channels || interlace !== 0) {
    throw new Error(`unsupported PNG: depth ${depth}, colour type ${colour}, interlace ${interlace}`);
  }
  const plte = all.find((c) => c.type === 'PLTE')?.data;
  const trns = all.find((c) => c.type === 'tRNS')?.data;
  const raw = inflateSync(Buffer.concat(all.filter((c) => c.type === 'IDAT').map((c) => c.data)));
  const stride = width * channels;
  const pixels = Buffer.alloc(stride * height);
  for (let y = 0; y < height; y++) {
    const filter = raw[y * (stride + 1)];
    const line = raw.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1));
    const out = pixels.subarray(y * stride, (y + 1) * stride);
    const prev = y > 0 ? pixels.subarray((y - 1) * stride, y * stride) : null;
    for (let i = 0; i < stride; i++) {
      const a = i >= channels ? out[i - channels] : 0;
      const b = prev ? prev[i] : 0;
      const c = prev && i >= channels ? prev[i - channels] : 0;
      let v = line[i];
      switch (filter) {
        case 0: break;
        case 1: v += a; break;
        case 2: v += b; break;
        case 3: v += (a + b) >> 1; break;
        case 4: {
          const p = a + b - c, pa = Math.abs(p - a), pb = Math.abs(p - b), pc = Math.abs(p - c);
          v += pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
          break;
        }
        default: throw new Error(`bad PNG filter ${filter}`);
      }
      out[i] = v & 0xff;
    }
  }
  const rgba = new Uint8Array(width * height * 4);
  for (let p = 0; p < width * height; p++) {
    const s = p * channels, d = p * 4;
    if (colour === 6) rgba.set(pixels.subarray(s, s + 4), d);
    else if (colour === 2) { rgba.set(pixels.subarray(s, s + 3), d); rgba[d + 3] = 255; }
    else if (colour === 0) { rgba.fill(pixels[s], d, d + 3); rgba[d + 3] = 255; }
    else if (colour === 4) { rgba.fill(pixels[s], d, d + 3); rgba[d + 3] = pixels[s + 1]; }
    else {
      const k = pixels[s];
      rgba.set(plte.subarray(k * 3, k * 3 + 3), d);
      rgba[d + 3] = trns && k < trns.length ? trns[k] : 255;
    }
  }
  return { width, height, rgba };
}
