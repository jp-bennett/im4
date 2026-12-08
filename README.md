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

## Development

```sh
dart pub get
dart test
```

## Credits

The codec, document model, raster layer codec and text codec were written by
[HDDen](https://github.com/HDDen) and are used here under the MIT license
(Copyright (c) 2025 zjs81). This repository packages them as a standalone
Dart library without Flutter, removes the nonce, sender envelope, reply tail
and `im4:` text transport, and makes `END` optional as described above.
