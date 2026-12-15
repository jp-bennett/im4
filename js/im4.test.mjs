// Checks the JavaScript build against fixtures written by the Dart library:
//
//   bash tool/build_js.sh
//   dart run tool/js_fixtures.dart > build/fixtures.json
//   node --test js/im4.test.mjs

import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { test } from 'node:test';

const require = createRequire(import.meta.url);
const Im4 = require('../build/im4.js');
const fixtures = JSON.parse(
  readFileSync(new URL('../build/fixtures.json', import.meta.url), 'utf8'),
);
const hex = (bytes) => Buffer.from(bytes).toString('hex');
const fromHex = (text) => Uint8Array.from(Buffer.from(text, 'hex'));

test('there are fixtures to check', () => {
  assert.ok(fixtures.length > 40, `only ${fixtures.length} fixtures`);
});

test('encode produces the bytes the Dart encoder produces', () => {
  for (const f of fixtures) assert.equal(hex(Im4.encode(f.document)), f.hex, f.name);
});

test('decode returns what the Dart decoder returns', () => {
  for (const f of fixtures) assert.deepEqual(Im4.decode(fromHex(f.hex)), f.decoded, f.name);
});

test('the long form with END in its own byte decodes and shortens', () => {
  let longForms = 0;
  for (const f of fixtures) {
    const long = Uint8Array.from([...fromHex(f.hex), 0]);
    let decoded;
    try {
      decoded = Im4.decode(long);
    } catch (e) {
      // END fitted in the last byte, so there is no long form to add.
      assert.equal(e.kind, 'invalid', f.name);
      continue;
    }
    longForms++;
    assert.deepEqual(decoded, f.decoded, f.name);
    assert.equal(hex(Im4.shortestForm(long)), f.hex, f.name);
  }
  assert.ok(longForms > 0, 'no fixture had a long form');
});

test('errors carry a kind', () => {
  assert.throws(() => Im4.encode({ width: 1.5 }), { name: 'Im4Error', kind: 'input' });
  assert.throws(() => Im4.decode(new Uint8Array(0)), { name: 'Im4Error', kind: 'invalid' });
  // Mode 2 is reserved: an unsupported format, not damage.
  assert.throws(() => Im4.decode(Uint8Array.of(0x02, 0x00, 0x00)), {
    name: 'Im4Error',
    kind: 'unsupported',
  });
});

test('render draws what the Dart renderer draws', () => {
  const font = Im4.loadFont(
    readFileSync(new URL('../test/fonts/inter-subset.ttf', import.meta.url)),
  );
  let checked = 0;
  for (const f of fixtures.filter((f) => f.render)) {
    for (const [key, options] of [
      ['plain', { scale: 2 }],
      ['font', { scale: 2, font }],
    ]) {
      const expected = Buffer.from(f.render[key], 'base64');
      const fromBytes = Im4.render(fromHex(f.hex), options);
      const fromObject = Im4.render(f.document, options);
      assert.deepEqual(fromObject.rgba, fromBytes.rgba, f.name);
      assert.equal(fromBytes.width * fromBytes.height * 4, expected.length, f.name);
      // Math.sin and friends may differ from the Dart VM in the last bit,
      // which can move an edge pixel's blend by a step.
      let worst = 0;
      for (let i = 0; i < expected.length; i++) {
        worst = Math.max(worst, Math.abs(expected[i] - fromBytes.rgba[i]));
      }
      assert.ok(worst <= 2, `${f.name} ${key}: a channel differs by ${worst}`);
      checked++;
    }
  }
  assert.equal(checked, 24);
});

test('baseId returns the Dart base ID', () => {
  for (const f of fixtures) assert.equal(Im4.baseId(fromHex(f.hex)), f.baseId, f.name);
  assert.throws(() => Im4.baseId(Uint8Array.of(0xff, 0xff)), { kind: 'unsupported' });
});

test('renderLayers draws what the Dart renderer draws', () => {
  const f = fixtures.find((f) => f.layers);
  const expected = Buffer.from(f.layers.render, 'base64');
  const drawn = Im4.renderLayers([fromHex(f.hex), f.layers.update], { scale: 2 });
  assert.equal(drawn.width * drawn.height * 4, expected.length);
  let worst = 0;
  for (let i = 0; i < expected.length; i++) {
    worst = Math.max(worst, Math.abs(expected[i] - drawn.rgba[i]));
  }
  assert.ok(worst <= 2, `a channel differs by ${worst}`);
  const png = Im4.renderLayersPng([f.document, f.layers.update], { scale: 2 });
  assert.equal(hex(png.subarray(0, 8)), '89504e470d0a1a0a');
  assert.throws(() => Im4.renderLayers(f.document), { kind: 'input' });
  assert.throws(
    () => Im4.renderLayers([f.document, { ...f.layers.update, width: 8 }]),
    { kind: 'input' },
  );
});

test('render picks fonts by family, bold and italic', () => {
  const font = Im4.loadFont(
    readFileSync(new URL('../test/fonts/inter-subset.ttf', import.meta.url)),
  );
  const text = (style) => ({
    width: 64,
    height: 32,
    profile: 'master8',
    palette: [Im4.profiles.master8.white, Im4.profiles.master8.black],
    background: 0,
    figures: [
      { type: 'text', origin: [2, 2], fontSize: 20, text: 'Hi', style: { stroke: 1 }, font: style },
    ],
  });
  const serifBold = { family: 'serif', bold: true };
  const plain = Im4.render(text(undefined), { font }).rgba;
  // An exact match draws as given; a fallback to sans regular fakes the bold.
  const exact = Im4.render(text(serifBold), { fonts: [{ ...serifBold, font }] }).rgba;
  const faked = Im4.render(text(serifBold), { font }).rgba;
  assert.deepEqual(exact, plain);
  assert.notDeepEqual(faked, plain);
  assert.equal(Im4.decode(Im4.encode(text(serifBold))).figures[0].font.family, 'serif');
  assert.throws(() => Im4.render(text(serifBold), { fonts: [{ family: 'fantasy', font }] }), { kind: 'input' });
  assert.throws(() => Im4.render(text(serifBold), { fonts: [{ family: 'serif' }] }), { kind: 'input' });
});

test('map area helpers', () => {
  // Reference values from an independent Python implementation.
  const area = { north: 34.95, west: -98.85, east: -97.95 };
  const close = (a, b) => assert.ok(Math.abs(a - b) < 1e-8, `${a} is not ${b}`);
  const edges = Im4.mapAreaEdges(area, 48, 48);
  close(edges.south, 34.2090045547);
  close(edges.north, 34.95);
  const e7 = Im4.mapAreaEdges({ northI: 349500000, westI: -988500000, eastI: -979500000 }, 48, 48);
  close(e7.south, 34.2090045547);
  const centre = Im4.mapAreaLatLon(area, 48, 48, 24, 24);
  close(centre.lat, 34.5803280354);
  close(centre.lon, -98.4);
  const lawton = Im4.mapAreaCell(area, 48, 48, 34.6036, -98.3959);
  assert.ok(Math.abs(lawton.x - 24.21866667) < 1e-6 && Math.abs(lawton.y - 22.49228944) < 1e-6);
  assert.throws(() => Im4.mapAreaEdges({ north: 89, west: 0, east: 1 }, 4, 4), { kind: 'input' });
  assert.throws(() => Im4.mapAreaEdges({ west: 0, east: 1 }, 4, 4), { kind: 'input' });
  assert.throws(() => Im4.mapAreaEdges(area, 4.5, 4), { kind: 'input' });
});

test('renderPng returns a PNG file', () => {
  const png = Im4.renderPng(fixtures[0].document, { scale: 3 });
  assert.equal(hex(png.subarray(0, 8)), '89504e470d0a1a0a');
  assert.throws(() => Im4.render(fixtures[0].document, { font: 'Inter' }), { kind: 'input' });
  assert.throws(() => Im4.loadFont(Uint8Array.of(1, 2, 3)), { kind: 'input' });
});

test('palette helpers', () => {
  assert.equal(Im4.version, 4);
  assert.equal(Im4.colorOf('master8', 2) >>> 0, 0xff000000);
  const master8 = Im4.profiles.master8;
  assert.equal(master8.colors.length, 8);
  assert.equal(master8.black, 2);
});
