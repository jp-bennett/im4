# im4

A Dart encoder and decoder for im4, a compact image format that fits a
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
  command, or text in a language this build has no tables for, throws
  `Im4UnsupportedFormatException`.
- `shortestForm` returns the shortest encoding of valid input. Use it before
  comparing or hashing documents.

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
| `encode(document, { compression })` | Returns a `Uint8Array`. `compression` is `high`, `normal` (default) or `extreme`. |
| `decode(bytes)` | Returns a document object. |
| `shortestForm(bytes)` | Returns the shortest encoding of valid input. |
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
| `text` | `origin`, `width` (optional), `fontSize`, `align` (`left`, `center`, `right`), `text` |
| `raster` | `x`, `y`, `width`, `height`, `pixels`, `transparent` (no `style`); pixels are profile colour ids |
| `group` | `figures`, optional `style` |

Dart code can use the same shape through `Im4Json`.

## Development

```sh
dart pub get
dart test
bash tool/build_js.sh
dart run tool/js_fixtures.dart > build/fixtures.json
node --test js/im4.test.mjs
```

## Credits

The codec, document model, raster layer codec and text codec were written by
[HDDen](https://github.com/HDDen) and are used here under the MIT license
(Copyright (c) 2025 zjs81). This repository packages them as a standalone
Dart library without Flutter, removes the nonce, sender envelope, reply tail
and `im4:` text transport, and makes `END` optional as described above.
