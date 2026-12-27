// PacketMedia (meshtastic/packet_media.proto, protobufs PR #1213), written by
// hand: im4 = 1 (bytes), im4_base = 3 (fixed32), im4_area = 4 (MapArea with
// north_i = 1, west_i = 2, east_i = 3, all sfixed32 in 1e-7 degrees).

export const PORTNUM = 80; // PACKET_MEDIA_APP

// The firmware refuses a packet (TOO_LARGE, Router.cpp) whose encoded Data
// and 16-byte header exceed the 255-byte LoRa frame. Data holds portnum (2
// bytes), the payload (tag, length, bytes), bitfield (2 bytes, always set by
// the firmware) and, for a reply, reply_id (5 bytes). A channel adds one of:
// - AEAD encryption: a 12-byte tag. Such a channel is never signed.
// - Signing: on a channel without AEAD, unless the node's packet signature
//   policy is Compatible, the firmware adds a 64-byte XEdDSA signature (66
//   bytes in Data) to every broadcast that still fits. One that does not fit
//   goes out unsigned, and nodes in Strict mode drop it.
const LORA_FRAME = 255, HEADER = 16;
const OVERHEAD = { any: 66, signed: 66, aead: 12, plain: 0 };

/** Channel security settings: 'any' fits every channel, signed ones too. */
export const SECURITY = ['any', 'aead', 'plain'];

/**
 * The largest payload that fits one packet, and fits signed where the
 * channel signs. security: 'any' (default), 'aead' or 'plain' (no AEAD, and
 * the node never signs).
 */
export function payloadLimit({ reply = false, security = 'any' } = {}) {
  if (!(security in OVERHEAD)) throw new Error(`unknown channel security ${security}`);
  const budget = LORA_FRAME - HEADER - OVERHEAD[security] - 2 - 2 - (reply ? 5 : 0);
  let n = budget - 2;
  while (n + 1 + varint(n).length > budget) n--;
  return n;
}

function varint(n) {
  const out = [];
  while (n >= 0x80) { out.push((n & 0x7f) | 0x80); n = Math.floor(n / 128); }
  out.push(n);
  return out;
}

function fixed32(n) {
  const b = Buffer.alloc(4);
  b.writeInt32LE(n | 0);
  return [...b];
}

/**
 * Encodes { im4: Uint8Array, base?: number, area?: { northI, westI, eastI } },
 * throwing if it is over limit bytes (see payloadLimit).
 */
export function encodePacketMedia({ im4, base, area }, limit = payloadLimit()) {
  const out = [0x0a, ...varint(im4.length), ...im4];
  if (base) out.push(0x1d, ...fixed32(base));
  if (area) {
    const body = [0x0d, ...fixed32(area.northI), 0x15, ...fixed32(area.westI), 0x1d, ...fixed32(area.eastI)];
    out.push(0x22, ...varint(body.length), ...body);
  }
  if (out.length > limit) throw new Error(`PacketMedia is ${out.length} bytes, over ${limit}`);
  return Uint8Array.from(out);
}

/** Decodes the fields above, for checks and logs. */
export function decodePacketMedia(bytes) {
  const b = Buffer.from(bytes);
  const out = {};
  let i = 0;
  const readVarint = () => {
    let n = 0, shift = 0, x;
    do { x = b[i++]; n += (x & 0x7f) * 2 ** shift; shift += 7; } while (x & 0x80);
    return n;
  };
  while (i < b.length) {
    const tag = readVarint();
    if (tag === 0x0a) { const n = readVarint(); out.im4 = Uint8Array.from(b.subarray(i, i + n)); i += n; }
    else if (tag === 0x1d) { out.base = b.readUInt32LE(i); i += 4; }
    else if (tag === 0x22) {
      const end = readVarint() + i; out.area = {};
      while (i < end) {
        const t = readVarint(), v = b.readInt32LE(i); i += 4;
        out.area[{ 0x0d: 'northI', 0x15: 'westI', 0x1d: 'eastI' }[t]] = v;
      }
    } else throw new Error(`unexpected PacketMedia tag ${tag}`);
  }
  return out;
}
