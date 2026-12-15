// Writes the fixtures js/im4.test.mjs checks the JavaScript build against:
// documents as JSON, the bytes the Dart encoder produces for them, the JSON
// the Dart decoder returns for those bytes, and for the first few, the
// pixels the Dart renderer draws at scale 2 with and without the test font.
//
//   dart run tool/js_fixtures.dart > build/fixtures.json

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:im4/im4.dart';

const Im4Codec _codec = Im4Codec();

/// How many fixtures also carry rendered pixels.
const int _rendered = 12;

String _hex(Uint8List bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Im4Document _randomDocument(math.Random random, int index) {
  const sizes = <(int, int)>[(16, 16), (32, 32), (40, 24), (64, 64), (128, 96)];
  const profiles = <PaletteProfile>[
    PaletteProfile.master8,
    PaletteProfile.master16,
    PaletteProfile.mono,
    PaletteProfile.grayscale16,
    PaletteProfile.dynamicGlobal64,
  ];
  final (width, height) = sizes[index % sizes.length];
  final profile = profiles[index % profiles.length];
  final colors = Im4Palette.colorsFor(profile).length;
  final palette = <int>[
    Im4Palette.whiteIndexFor(profile),
    Im4Palette.blackIndexFor(profile),
  ];
  for (var i = 0; i < 3; i++) {
    final id = profile.isDynamic
        ? Im4DynamicPalette.indicesFor(profile)[random.nextInt(colors)]
        : random.nextInt(colors);
    if (!palette.contains(id)) palette.add(id);
  }
  Im4Point point() => Im4Point(random.nextInt(width), random.nextInt(height));
  Im4Style style() => Im4Style(
    fillColor: random.nextInt(3) == 0 ? random.nextInt(palette.length) : null,
    strokeColor: 1 + random.nextInt(palette.length - 1),
    strokeWidth: 1 + random.nextInt(3),
  );
  final figures = <Im4Figure>[];
  for (var i = 0, n = 1 + random.nextInt(10); i < n; i++) {
    final a = point();
    final b = point();
    final figure = switch (random.nextInt(7)) {
      0 => Im4Dot(point: a, style: style()),
      1 => Im4Line(start: a, end: b, style: style()),
      2 => Im4Rect(
        first: a,
        second: Im4Point(b.x, a.y),
        third: b,
        style: style(),
      ),
      3 => Im4Ellipse(
        first: a,
        second: Im4Point(b.x, a.y),
        third: b,
        style: style(),
      ),
      4 => Im4Path(
        points: <Im4Point>[
          for (var j = 0; j < 2 + random.nextInt(5); j++) point(),
        ],
        closed: random.nextBool(),
        style: style(),
      ),
      5 => Im4Wave(
        start: a,
        end: b,
        depth: (1 + random.nextInt(4)) * (random.nextBool() ? 1 : -1),
        closed: false,
        style: style(),
      ),
      _ => Im4Text(
        origin: a,
        fontSize: 4 + random.nextInt(8),
        align: Im4TextAlign.values[random.nextInt(3)],
        text: const <String>[
          'mesh',
          'Hello 73',
          'im4!',
          'Привет',
        ][random.nextInt(4)],
        font: random.nextInt(3) == 0
            ? Im4TextFont(
                family: Im4FontFamily.values[random.nextInt(3)],
                bold: random.nextBool(),
                italic: random.nextBool(),
              )
            : Im4TextFont.regular,
        style: style(),
      ),
    };
    figures.add(figure);
  }
  return Im4Document(
    width: width,
    height: height,
    paletteProfile: profile,
    palette: palette,
    backgroundColor: random.nextInt(4) == 0 ? null : 0,
    initialStyle: const Im4Style(strokeColor: 1),
    figures: figures,
  );
}

Im4Document _mixed() => Im4Document(
  mode: Im4Mode.mixed,
  width: 32,
  height: 32,
  paletteProfile: PaletteProfile.master8,
  palette: const <int>[0, 2],
  backgroundColor: 0,
  initialStyle: const Im4Style(strokeColor: 1),
  figures: <Im4Figure>[
    Im4RasterLayer(
      x: 2,
      y: 2,
      width: 4,
      height: 2,
      pixels: const <int>[0, 2, 2, 0, 2, 0, 0, 2],
    ),
    Im4Group(
      figures: const <Im4Figure>[
        Im4Dot(point: Im4Point(20, 20), style: Im4Style(strokeColor: 1)),
        Im4Dot(point: Im4Point(24, 20), style: Im4Style(strokeColor: 1)),
      ],
    ),
  ],
);

/// A raster layer and a figure in 12-bit colours.
Im4Document _rgb4096() => Im4Document(
  mode: Im4Mode.mixed,
  width: 16,
  height: 12,
  paletteProfile: PaletteProfile.rgb4096,
  palette: const <int>[0xfff, 0x000, 0x48c],
  backgroundColor: 0,
  initialStyle: const Im4Style(strokeColor: 1),
  figures: <Im4Figure>[
    Im4RasterLayer(
      x: 1,
      y: 1,
      width: 4,
      height: 3,
      pixels: const <int>[
        0xf00, 0xe31, 0xd52, 0xc73, //
        0x0a5, 0x1b6, 0x2c7, 0x3d8, //
        0x05f, 0x16e, 0x27d, 0x38c,
      ],
    ),
    const Im4Dot(point: Im4Point(10, 8), style: Im4Style(strokeColor: 2)),
  ],
);

/// A 16 x 16 layer without a background, drawn over the 32 x 32 mixed
/// fixture: a raster cell pattern and a diagonal line.
Im4Document _overlay() => Im4Document(
  mode: Im4Mode.mixed,
  width: 16,
  height: 16,
  paletteProfile: PaletteProfile.master8,
  palette: const <int>[0, 3],
  backgroundColor: null,
  initialStyle: const Im4Style(strokeColor: 1),
  figures: <Im4Figure>[
    Im4RasterLayer(
      x: 5,
      y: 5,
      width: 3,
      height: 2,
      pixels: const <int>[3, 0, 3, 0, 3, 0],
      transparentColor: 0,
    ),
    const Im4Line(
      start: Im4Point(1, 14),
      end: Im4Point(14, 1),
      style: Im4Style(strokeColor: 1),
    ),
  ],
);

void main() {
  final random = math.Random(4);
  final documents = <(String, Im4Document)>[
    ('mixed', _mixed()),
    ('rgb4096', _rgb4096()),
    for (var i = 0; i < 60; i++) ('random$i', _randomDocument(random, i)),
  ];
  final font = Im4Font.parse(
    File('test/fonts/inter-subset.ttf').readAsBytesSync(),
  );
  final fixtures = <Object?>[];
  for (final (name, document) in documents) {
    final Uint8List bytes;
    try {
      bytes = _codec.encode(document);
    } on Im4InvalidInputException {
      continue; // A random figure the format cannot hold, such as a flat ellipse.
    }
    fixtures.add(<String, Object?>{
      'name': name,
      'document': Im4Json.fromDocument(document),
      'hex': _hex(bytes),
      'decoded': Im4Json.fromDocument(_codec.decode(bytes)),
      'baseId': _codec.baseId(bytes),
      if (name == 'mixed')
        'layers': <String, Object?>{
          'update': Im4Json.fromDocument(_overlay()),
          'render': base64.encode(
            const Im4Renderer().renderLayers([
              document,
              _overlay(),
            ], scale: 2).toRgba(),
          ),
        },
      if (fixtures.length < _rendered)
        'render': <String, Object?>{
          'plain': base64.encode(
            const Im4Renderer().render(document, scale: 2).toRgba(),
          ),
          'font': base64.encode(
            Im4Renderer(font: font).render(document, scale: 2).toRgba(),
          ),
        },
    });
  }
  print(const JsonEncoder.withIndent(' ').convert(fixtures));
}
