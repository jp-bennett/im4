# im4

A Dart encoder, decoder and renderer for im4, a compact image format that fits a
drawing in one LoRa packet. An im4 document is a bit-packed stream of
vector figures (dots, lines, rectangles, ellipses, paths, waves, text and
groups) with optional raster layers, drawn with a fixed or dynamic palette.

## Usage

```dart
import 'package:im4/im4.dart';

const codec = Im4Codec();
const profile = PaletteProfile.master8;
final document = Im4Document(
  width: 64,
  height: 64,
  paletteProfile: profile,
  palette: [
    Im4Palette.whiteIndexFor(profile),
    Im4Palette.blackIndexFor(profile),
  ],
  backgroundColor: 0,
  initialStyle: const Im4Style(strokeColor: 1),
  figures: [
    Im4Line(
      start: const Im4Point(4, 4),
      end: const Im4Point(60, 60),
      style: const Im4Style(strokeColor: 1),
    ),
  ],
);

final bytes = codec.encode(document);
final decoded = codec.decode(bytes);
```

The same code runs as `dart run example/main.dart`.

- `encode` returns the shortest encoding of a document.
- `decode` reads exactly one document; any byte after it is an error.
  Damaged input throws `Im4InvalidPayloadException`. A reserved mode or
  command, a palette profile this build does not know, or text in a
  language this build has no tables for, throws
  `Im4UnsupportedFormatException`.
- `shortestForm` returns the shortest encoding of valid input. Use it before
  comparing or hashing documents.

## Rendering

```dart
final font = Im4Font.parse(File('Inter.ttf').readAsBytesSync());
final bitmap = Im4Renderer(font: font).render(document, scale: 4);
File('out.png').writeAsBytesSync(bitmap.toPng());
```

`render` returns an `Im4Bitmap` of `width × scale` by `height × scale`
pixels: `argb` holds non-premultiplied ARGB colours row by row, `toRgba()`
gives RGBA bytes and `toPng()` an uncompressed PNG file. Pixels outside every
figure stay transparent when the document has no background.
`antiAlias: false` paints a pixel only when its centre is covered.
`dart run example/render.dart out.png [font.ttf]` writes an example.

The renderer is pure Dart and draws as follows:

- A point `(x, y)` is the centre of cell `(x, y)`.
- Fills use the non-zero rule and are drawn before strokes. Strokes are
  `strokeWidth` cells wide with square caps and mitred joins, bevelled past a
  miter ratio of 4. Inside a curve, the stroke follows the curve.
- A dot is a disc `strokeWidth` cells across in the stroke colour.
- A rectangle is the parallelogram first, third, second, and
  first + second − third.
- An ellipse has its axis from first to second; its other semi-axis is the
  distance of third from that axis. Under half a cell, it is drawn as the
  line from first to second.
- A wave is a quadratic curve from start to end whose midpoint lies `depth`
  cells from the chord, to the right of the direction of travel on screen.
  `closed` adds the chord.
- A raster layer paints whole cells in profile colours; `transparent` cells
  are skipped.
- Text is laid out in an area `width` cells wide (by default, to the right
  edge of the canvas). Lines break at line feeds and at spaces, and inside a
  word wider than the area. Each line box is `ceil(fontSize × 1.209)` cells
  tall, with capitals centred as in Inter (cap height 0.727 em). The fill
  colour paints the area behind the lines, and the stroke colour the glyphs.
  Glyphs come from the TrueType (`.ttf`) fonts given to the renderer;
  kerning and ligatures are not applied. Without a font, each character is
  a placeholder block.
- Each text figure asks for a font (see [Text fonts](#text-fonts-draft)).
  `font:` is the regular sans font and `fonts:` maps other `Im4TextFont`s
  to fonts. The renderer uses the exact font; else the same family without
  italic, then without bold, then neither, drawing in what is missing
  (italic slanted 12°, bold thickened by 1/24 em); else the same steps in
  sans.

Glyph shapes are not part of the format, so other clients may draw text
differently. [Inter](https://github.com/rsms/inter) draws it closest to the
reference app.

## Exact colours (draft)

`PaletteProfile.rgb4096` allows any colour with 4 bits per channel: palette
entry `0xRGB` is the colour (R×17, G×17, B×17). Raster layer pixels and
figure colours are entries in the same form. Use it for photos, where a
fixed table has no colour close to many real ones.

```dart
final layer = Im4RasterLayer(
  x: 0, y: 0, width: 2, height: 1,
  pixels: const [0xd52, 0x38c], // two colours from the photo
);
```

The 4-bit profile field has no room for a 17th profile, so documents in
`rgb4096` use the extended header:

| Bits | Field |
| --- | --- |
| 2 | mode `3`: extended header |
| 2 | mode (`0` vector, `1` mixed) |
| compact uint | palette profile − 16; for `rgb4096` the three bits `000` |

The dimensions and the rest of the document follow as usual. Colour
references are 12 bits. Decoders without the extended header reject such
a document as unsupported, as they do any reserved mode.

## Layers

A document can be drawn over an earlier one, its base: for example storm
radar over a map that was sent once. The base travels on its own; the
document drawn over it names it by its base ID.

```dart
final id = codec.baseId(baseBytes); // sent with each update
final bitmap = renderer.renderLayers([base, update], scale: 6);
```

- `baseId(bytes)` is the first 4 bytes of the SHA-256 digest of the
  document's shortest form, read as a big-endian unsigned integer. Both
  encodings of a document have the same ID.
- `renderLayers` draws the layers in order. The first sets the size, with
  each cell `scale` × `scale` pixels; each later layer is scaled to cover it
  exactly, so a 32 × 32 radar layer can lie over a 64 × 64 map. Layers must
  have the first layer's aspect ratio. A layer without a background lets the
  layers below show; one with a background covers them.
- Raster cells drawn at a fractional scale have their edges rounded to whole
  pixels, so they tile without gaps.
- Put anything that must stay readable, such as labels, in the upper layer:
  the base is always drawn underneath.

In Meshtastic, `PacketMedia.im4_base` carries the base ID next to `im4`.
A receiver without the base, or with a base whose aspect ratio differs,
draws the document alone. Meshtastic cannot ask for a missed packet, so
senders repeat the base from time to time.

## Map areas

An image can be pinned to the map, so a client draws it over its own map
tiles: for example radar and warning outlines over the area they cover.
`Im4MapArea` is that rectangle in Web Mercator, the projection of map tiles,
in which the image's cells stay square. It holds the top edge's latitude and
the left and right edges' longitudes; the bottom edge follows from the
image's aspect ratio.

```dart
final area = Im4MapArea.fromE7(media.im4Area.northI, media.im4Area.westI,
    media.im4Area.eastI);
final south = area.southFor(doc.width, doc.height); // for a ground overlay
final corner = area.latLonOfPoint(path.points.first, doc.width, doc.height);
final cell = area.pointAt(34.6036, -98.3959, doc.width, doc.height); // sender
```

- Positions on the image are in cells from its top-left corner: the image
  spans `0..width` across and `0..height` down, and an im4 point `(x, y)` is
  the centre of its cell, `(x + 0.5, y + 0.5)`. `latLonAt` and `cellAt`
  convert between positions and latitude and longitude; `latLonOfPoint` and
  `pointAt` do the same for im4 points.
- Rows are spaced in Web Mercator, not evenly in latitude: halfway down a
  48 × 48 image over Lawton, OK is 90 m from the average of its edge
  latitudes.
- An area whose `east` is less than its `west` crosses the 180th meridian.
- Map ground-overlay APIs take the four edges. For outlines that keep their
  width on screen at any zoom, a client can draw an im4 path as a native map
  line through the latitudes and longitudes of its points.

In Meshtastic, `PacketMedia.im4_area` carries the area in 1e-7 degrees
(`north_i`, `west_i`, `east_i`); `fromE7` and `northE7`, `westE7`, `eastE7`
convert. A client that cannot show the image on a map draws it on its own.

`dart run example/radar.dart` builds a made-up storm radar image over Lawton,
OK: a 48 × 48 rgb4096 raster in radar colours and a tornado warning polygon
placed from latitudes and longitudes, 180 bytes, or 200 as a `PacketMedia`
with its area. It then prints where a client puts it on the map and writes
the image alone as a PNG.

[`tools/wx-relay`](tools/wx-relay) is a prototype that relays NWS storm
warnings over Meshtastic as text plus a live radar card built this way.

## Text fonts (draft)

im4 has a command, not yet agreed with other im4 implementations,
that names the font for the text after it. Fonts are not transmitted:
a client draws each text figure with its closest font of the family named.

`SET_FONT` is escaped command 1: opcode `EXTENDED` (15), `ESCAPE` (15), then
`1` in 4 bits, followed by

| Field | Bits | Values |
| --- | --- | --- |
| family | 2 | 0 sans, 1 serif, 2 monospace, 3 reserved |
| bold | 1 | |
| italic | 1 | |

16 bits in all. The font applies to every later `TEXT` until the next
`SET_FONT`, like alignment and size. It starts as sans, neither bold nor
italic; a `SET_FONT` inside a group applies only within that group. An
encoder writes `SET_FONT` right before a `TEXT` whose font differs from the
current one. A decoder rejects family 3 as unsupported, and a decoder
without this command rejects any document that uses it as unsupported.

In the model, `Im4Text.font` is an `Im4TextFont` (`family`, `bold`,
`italic`).

## Document ending

The document has no length field; the container supplies its byte length.
The `END` opcode (0) is optional when it would not fit in the byte holding
the last bit of the last top-level command. Encoders should then leave it
out, together with the all-zero byte it would occupy. A top-level command
boundary with fewer than 4 bits left, all zero, is an implied `END`. Decoders
accept both forms.

Only that exact byte may be dropped: a last byte of zeros can still hold
command bits.

In Meshtastic, a document travels in the `im4` field of a `PacketMedia`
message on portnum 80 (`PACKET_MEDIA_APP`).

## Limits (draft)

A repeat copies a figure or a whole group without spending more bytes on it,
so without limits a 20-byte document can ask for billions of figures. A
document may hold at most, with its repeats expanded:

| Limit | Most | Counts |
| --- | --- | --- |
| figures | 4096 | every figure, each group and the figures in it |
| path points | 16384 | the points of all paths |
| text bytes | 16384 | the text of all text figures, in UTF-8 |
| raster pixels | 262144 | `width` × `height` of all raster layers, four full canvases |
| nested groups | 8 | the groups around a figure |

A decoder rejects a document past any limit as damaged input, and counts a
copy before making it. An encoder refuses to write one.

## JavaScript

`tool/build_js.sh` compiles the library with `dart compile js` into a single
file, `build/im4.js`. CI uploads it as the `im4.js` artifact. Load it with a
`<script>` tag, which sets `globalThis.Im4`, or with `require` in Node.

```js
const Im4 = require('./im4.js');

const bytes = Im4.encode({
  width: 64,
  height: 64,
  profile: 'master8',
  palette: [Im4.profiles.master8.white, Im4.profiles.master8.black],
  background: 0,
  initialStyle: { stroke: 1 },
  figures: [{ type: 'line', start: [4, 4], end: [60, 60], style: { stroke: 1 } }],
});
const document = Im4.decode(bytes);
```

| Member | Description |
| --- | --- |
| `encode(document, { compression })` | Returns a `Uint8Array`. `compression` is `high` (default), `normal` or `extreme`. |
| `decode(bytes)` | Returns a document object. |
| `shortestForm(bytes)` | Returns the shortest encoding of valid input. |
| `render(document, { scale, antiAlias, font, fonts })` | Draws a document object or document bytes; returns `{ width, height, rgba }`, ready for `ImageData`. |
| `renderPng(document, options)` | As `render`, but returns a PNG file. |
| `renderLayers(layers, options)` | Draws an array of document objects or bytes, each over the ones before (see [Layers](#layers)); options and result as for `render`. |
| `renderLayersPng(layers, options)` | As `renderLayers`, but returns a PNG file. |
| `baseId(bytes)` | Returns the base ID of document bytes, a number. |
| `mapAreaEdges(area, width, height)` | Returns `{ north, west, south, east }` in degrees for a `width` × `height` image in `area` (see [Map areas](#map-areas)). `area` is `{ north, west, east }` in degrees or `{ northI, westI, eastI }` in 1e-7 degrees. |
| `mapAreaLatLon(area, width, height, x, y)` | Returns `{ lat, lon }` of position (`x`, `y`) in cells. |
| `mapAreaCell(area, width, height, lat, lon)` | Returns `{ x, y }` in cells of a latitude and longitude. |
| `loadFont(bytes)` | Reads a `.ttf` font for `render`'s `font` option. |

| `loadFont(bytes)` | Reads a `.ttf` font for `render`: `font` is the regular sans font, and `fonts` a list of `{ family, bold, italic, font }` for the others. |
| `colorOf(profile, entry)` | Returns the ARGB colour of a palette entry. |
| `profiles` | Per profile: `dynamic`, `colors` (ARGB), `white` and `black` entries. |
| `version` | The im4 format version, 4. |

Errors are thrown as `Im4.Im4Error` with a `kind`: `input` (bad document
object), `invalid` (damaged bytes), `unsupported` (reserved mode or command,
or a text language without tables) or `error`.

A document object has `mode` (`vector`, `mixed` or `raster`; default `vector`), `width`, `height`,
`profile`, `palette` (profile palette entries), `background`, `initialStyle`
and `figures`. Colours in styles, `background` and `initialStyle` index
`palette`. A style is `{ fill, stroke, strokeWidth }`. Points are `[x, y]`.
Figures carry `type`, a `style`, and `visible: false` when hidden:

| `type` | Fields |
| --- | --- |
| `dot` | `point` |
| `line` | `start`, `end` |
| `rect`, `ellipse` | `first`, `second`, `third` |
| `path` | `points`, `closed` |
| `wave` | `start`, `end`, `depth`, `closed` |
| `text` | `origin`, `width` (optional), `fontSize`, `align` (`left`, `center`, `right`), `text`, `font` (optional: `{ family, bold, italic }`, family `sans`, `serif` or `monospace`) |
| `raster` | `x`, `y`, `width`, `height`, `pixels`, `transparent` (no `style`); pixels are profile colour ids |
| `group` | `figures`, optional `style` |

Dart code can use the same shape through `Im4Json`.

## C++

`cpp/` is a decoder for C++17 with no dependencies beyond the standard
library and no exceptions, for firmware such as Meshtastic's device UI. It
reads a document into the same model as the Dart library; drawing is left to
the caller.

```cpp
#include "im4/im4.h"

im4::Document doc;
im4::Result r = im4::decode(bytes, length, doc);
if (r.ok()) {
    for (const im4::Figure &f : doc.figures) { /* f.type, f.style, f.points ... */ }
    uint32_t argb = im4::colorOfEntry(doc.profile, doc.palette[0]);
}
```

- `decode` returns `Status::Invalid` for damaged input and
  `Status::Unsupported` for a mode, command, palette profile or text this
  build does not know, as the Dart decoder's exceptions do.
- `Figure` holds every figure kind; which fields apply depends on `type` (see
  `cpp/include/im4/im4.h`). Raster `pixels` and `transparent` are profile
  palette entries; style colours index `Document::palette`.
- PlatformIO uses it through `library.json` at the repository root; CMake
  through `cpp/CMakeLists.txt`.

The decoder is a port of the Dart one and is checked against it: CI decodes a
corpus of documents, raster layers and texts, valid and damaged, with both
and requires the same result, under AddressSanitizer and UBSan. The palette
and text tables are generated from the Dart library's own.

## Development

```sh
dart pub get
dart test
bash tool/build_js.sh
dart run tool/js_fixtures.dart > build/fixtures.json
node --test js/im4.test.mjs
cmake -S cpp -B build/cpp && cmake --build build/cpp
dart run tool/cpp_corpus.dart build/cpp_corpus
node cpp/tools/conformance.mjs build/cpp/im4dump build/cpp_corpus
```

## Credits

The codec, document model, raster layer codec and text codec were written by
[HDDen](https://github.com/HDDen) and are used here under the MIT license
(Copyright (c) 2025 zjs81). This repository packages them as a standalone
Dart library without Flutter, removes the nonce, sender envelope, reply tail
and `im4:` text transport, and makes `END` optional as described above. The
renderer follows the drawing rules of HDDen's painter.

`test/fonts/inter-subset.ttf` is a subset of Inter, Copyright 2020 The Inter
Project Authors, under the SIL Open Font License (`test/fonts/OFL.txt`).
