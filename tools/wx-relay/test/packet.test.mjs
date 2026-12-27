import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { encodePacketMedia, decodePacketMedia, payloadLimit } from '../src/packet.mjs';

// Expected bytes come from the protobuf code generated from packet_media.proto.
const { packets } = JSON.parse(readFileSync(new URL('./fixtures.json', import.meta.url)));
const hex = (b) => Buffer.from(b).toString('hex');
const im4 = Uint8Array.from({ length: 180 }, (_, i) => i);
const plain = payloadLimit({ security: 'plain' }); // these fixtures are over the default limit

test('PacketMedia bytes match the generated protobuf code', () => {
  assert.equal(hex(encodePacketMedia({ im4: Uint8Array.of(8, 15, 18, 2) })), packets['im4 only']);
  const area = { northI: 349500000, westI: -988500000, eastI: -979500000 };
  assert.equal(hex(encodePacketMedia({ im4, area }, plain)), packets['im4 + area']);
  // Southern hemisphere, across the 180th meridian, with a base whose top bit is set.
  const far = { northI: -337000000, westI: 1790000000, eastI: -1790000000 };
  assert.equal(hex(encodePacketMedia({ im4: im4.subarray(0, 150), base: 0xc5f7baf2, area: far }, plain)), packets['im4 + base + area']);
});

test('PacketMedia decodes back', () => {
  const area = { northI: -337000000, westI: 1790000000, eastI: -1790000000 };
  const m = decodePacketMedia(encodePacketMedia({ im4: im4.subarray(0, 150), base: 0xc5f7baf2, area }, plain));
  assert.deepEqual(m.area, area);
  assert.equal(m.base, 0xc5f7baf2);
  assert.equal(m.im4.length, 150);
});

test('payload limits: Data and the 16-byte header fit 255 bytes, less 12 for AEAD or 66 for a signature', () => {
  // Checked against the Data message as protobuf encodes it, bitfield set,
  // and with a 64-byte xeddsa_signature for 'any'.
  assert.equal(payloadLimit({ security: 'plain' }), 232);
  assert.equal(payloadLimit({ security: 'plain', reply: true }), 227); // reply_id costs 5
  assert.equal(payloadLimit({ security: 'aead' }), 220);
  assert.equal(payloadLimit({ security: 'aead', reply: true }), 215);
  assert.equal(payloadLimit({ security: 'any' }), 166); // fits signed
  assert.equal(payloadLimit({ security: 'any', reply: true }), 161);
  assert.equal(payloadLimit(), 166);
  assert.throws(() => payloadLimit({ security: 'aed' }), /unknown channel security/);
});

test('a message over the limit is refused', () => {
  const area = { northI: 0, westI: 0, eastI: 1 };
  assert.equal(encodePacketMedia({ im4: new Uint8Array(195), area }, 215).length, 215);
  assert.throws(() => encodePacketMedia({ im4: new Uint8Array(196), area }, 215), /over 215/);
  assert.throws(() => encodePacketMedia({ im4: new Uint8Array(147), area }), /over 166/);
  assert.equal(encodePacketMedia({ im4: new Uint8Array(146), area }).length, 166);
});
