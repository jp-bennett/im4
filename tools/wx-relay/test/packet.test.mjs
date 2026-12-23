import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { encodePacketMedia, decodePacketMedia, payloadLimit } from '../src/packet.mjs';

// Expected bytes come from the protobuf code generated from packet_media.proto.
const { packets } = JSON.parse(readFileSync(new URL('./fixtures.json', import.meta.url)));
const hex = (b) => Buffer.from(b).toString('hex');
const im4 = Uint8Array.from({ length: 180 }, (_, i) => i);

test('PacketMedia bytes match the generated protobuf code', () => {
  assert.equal(hex(encodePacketMedia({ im4: Uint8Array.of(8, 15, 18, 2) })), packets['im4 only']);
  const area = { northI: 349500000, westI: -988500000, eastI: -979500000 };
  assert.equal(hex(encodePacketMedia({ im4, area })), packets['im4 + area']);
  // Southern hemisphere, across the 180th meridian, with a base whose top bit is set.
  const far = { northI: -337000000, westI: 1790000000, eastI: -1790000000 };
  assert.equal(hex(encodePacketMedia({ im4: im4.subarray(0, 150), base: 0xc5f7baf2, area: far })), packets['im4 + base + area']);
});

test('PacketMedia decodes back', () => {
  const area = { northI: -337000000, westI: 1790000000, eastI: -1790000000 };
  const m = decodePacketMedia(encodePacketMedia({ im4: im4.subarray(0, 150), base: 0xc5f7baf2, area }));
  assert.deepEqual(m.area, area);
  assert.equal(m.base, 0xc5f7baf2);
  assert.equal(m.im4.length, 150);
});

test('payload limits: Data and the 16-byte header fit 255 bytes, less 12 for AEAD', () => {
  // Checked against the Data message as protobuf encodes it, bitfield set.
  assert.equal(payloadLimit({ reply: false, aead: false }), 232);
  assert.equal(payloadLimit({ reply: true, aead: false }), 227); // reply_id costs 5
  assert.equal(payloadLimit({ reply: false, aead: true }), 220);
  assert.equal(payloadLimit({ reply: true, aead: true }), 215);
  assert.equal(payloadLimit(), 220); // a standalone card, AEAD allowed for
});

test('a message over the limit is refused', () => {
  const area = { northI: 0, westI: 0, eastI: 1 };
  assert.equal(encodePacketMedia({ im4: new Uint8Array(195), area }, 215).length, 215);
  assert.throws(() => encodePacketMedia({ im4: new Uint8Array(196), area }, 215), /over 215/);
  assert.throws(() => encodePacketMedia({ im4: new Uint8Array(201), area }), /over 220/);
});
