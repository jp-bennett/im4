import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { decode, head } from '../src/png.mjs';

// Images built with every row filter; expected pixels from Pillow.
const { png } = JSON.parse(readFileSync(new URL('./fixtures.json', import.meta.url)));

for (const name of ['rgba', 'indexed', 'grey']) {
  test(`decodes the ${name} image (row filters, Paeth ties)`, () => {
    const f = png[name];
    const img = decode(Buffer.from(f.b64, 'base64'));
    assert.equal(img.width, f.width);
    assert.equal(img.height, f.height);
    assert.deepEqual([...img.rgba], f.pixels);
  });
}

test('reads the palette and text before the image data, even cut short', () => {
  const bytes = Buffer.from(png.indexed.b64, 'base64');
  const cut = bytes.subarray(0, bytes.indexOf(Buffer.from('IDAT')) + 10); // as from a range request
  const { palette, text } = head(cut);
  assert.deepEqual([...palette], png.indexed.palette);
  assert.equal(text.gentime, '2026-12-17T16:48:43.382534Z');
});
