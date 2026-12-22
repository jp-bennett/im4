// Writes the conformance corpus the C++ decoder is checked against: inputs and
// what the Dart decoder makes of them.
//
//   dart run tool/cpp_corpus.dart build/cpp_corpus
//
// documents.jsonl  {name, hex, expected}           whole documents
// raster.jsonl     {name, profile, hex, algorithm, expected}  raster bodies
// text.jsonl       {name, bitLength, hex, expected} Im4Txt bit strings
//
// expected is {ok: true, ...} with the decoded value, or {ok: false, kind:
// invalid | unsupported}. Valid inputs are joined by damaged ones (truncated,
// bit-flipped, extended, random), so the C++ decoder must also reject what
// Dart rejects, the same way.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:im4/im4.dart';
import 'package:im4/src/raster_codec.dart';
import 'package:im4/src/types.dart'
    show ScanMode, Im4RasterImage, Im4EncodingVersion;
import 'package:im4/src/txt/txt.dart';

const _codec = Im4Codec();

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Map<String, Object?> _failure(Object error) => {
  'ok': false,
  'kind': error is Im4UnsupportedFormatException ? 'unsupported' : 'invalid',
};

Map<String, Object?> _expectDocument(Uint8List bytes) {
  try {
    return {'ok': true, 'document': Im4Json.fromDocument(_codec.decode(bytes))};
  } on Object catch (e) {
    return _failure(e);
  }
}

/// Damaged copies of [bytes]: every truncation, bit flips, extra bytes.
Iterable<(String, Uint8List)> _damaged(
  String name,
  Uint8List bytes,
  math.Random random, {
  int flips = 6,
}) sync* {
  for (var n = 0; n < bytes.length; n++) {
    yield ('$name truncated to $n', Uint8List.sublistView(bytes, 0, n));
  }
  for (var i = 0; i < flips && bytes.isNotEmpty; i++) {
    final copy = Uint8List.fromList(bytes);
    final bit = random.nextInt(bytes.length * 8);
    copy[bit >> 3] ^= 1 << (bit & 7);
    yield ('$name bit $bit flipped', copy);
  }
  yield ('$name + 00', Uint8List.fromList([...bytes, 0]));
  yield (
    '$name + random byte',
    Uint8List.fromList([...bytes, 1 + random.nextInt(255)]),
  );
}

// ---------------------------------------------------------------- palettes

List<int> _entries(PaletteProfile profile) {
  if (profile == PaletteProfile.rgb4096) {
    return [for (var i = 0; i < 4096; i++) i];
  }
  if (profile.isDynamic) {
    return Im4DynamicPalette.indicesFor(profile).toSet().toList();
  }
  return [for (var i = 0; i < Im4Palette.colorsFor(profile).length; i++) i];
}

// ---------------------------------------------------------------- documents

const _texts = [
  'mesh',
  'Hello 73',
  'im4!',
  'Привет, мир',
  'Bonjour à tous',
  'Grüße aus Berlin',
  'Ciao a tutti',
  'Слава Україні',
  'Добры дзень',
  'QTH Lawton OK 73 de N0CALL',
  'TORNADO WARNING until 6:15 PM',
  '日本語のテキスト',
  'emoji 📡🌩️',
  '',
  'a',
  'line one\nline two',
  'Mixed English и русский text',
  '1234567890 +-*/=()',
  'CAPS lock MiXeD case',
];

Im4Document? _randomDocument(math.Random r, int index) {
  const sizes = [
    (16, 16),
    (32, 32),
    (40, 24),
    (64, 64),
    (128, 96),
    (100, 100),
    (200, 50),
    (256, 256),
    (7, 3),
    (1, 1),
    (33, 64),
    (64, 65),
  ];
  final (w, h) = sizes[index % sizes.length];
  final profile = PaletteProfile.values[index % PaletteProfile.values.length];
  final entries = _entries(profile);
  final palette = <int>[
    Im4Palette.whiteIndexFor(profile),
    Im4Palette.blackIndexFor(profile),
  ];
  for (var i = 0; i < 4; i++) {
    final e = entries[r.nextInt(entries.length)];
    if (!palette.contains(e)) palette.add(e);
  }
  Im4Point pt() => Im4Point(r.nextInt(w), r.nextInt(h));
  Im4Style style() => Im4Style(
    fillColor: r.nextInt(3) == 0 ? r.nextInt(palette.length) : null,
    strokeColor: r.nextInt(6) == 0 ? null : r.nextInt(palette.length),
    strokeWidth: 1 + r.nextInt(math.min(4, math.max(w, h))),
  );
  final figures = <Im4Figure>[];
  final mixed = index % 5 == 0;
  if (mixed) figures.add(_rasterLayer(r, profile, entries, w, h));
  for (var i = 0, n = 1 + r.nextInt(12); i < n; i++) {
    final a = pt(), b = pt();
    Im4Figure f = switch (r.nextInt(11)) {
      0 => Im4Dot(point: a, style: style()),
      1 => Im4Line(start: a, end: b, style: style()),
      2 => Im4Rect(
        first: a,
        second: Im4Point(b.x, a.y),
        third: b,
        style: style(),
      ),
      3 => Im4Rect(first: a, second: b, third: pt(), style: style()),
      4 => Im4Ellipse(
        first: a,
        second: Im4Point(b.x, a.y),
        third: b,
        style: style(),
      ),
      5 => Im4Path(
        points: [for (var j = 0; j < 2 + r.nextInt(6); j++) pt()],
        closed: r.nextBool(),
        style: style(),
      ),
      6 => _orthogonal(r, w, h, style()),
      7 => Im4Wave(
        start: a,
        end: b,
        depth: (1 + r.nextInt(4)) * (r.nextBool() ? 1 : -1),
        closed: r.nextBool(),
        style: style(),
      ),
      8 => Im4Text(
        origin: a,
        width: r.nextBool() ? null : 1 + r.nextInt(w),
        fontSize: 1 + r.nextInt(math.max(1, math.min(w, h))),
        align: Im4TextAlign.values[r.nextInt(3)],
        text: _texts[r.nextInt(_texts.length)],
        font: Im4TextFont(
          family: Im4FontFamily.values[r.nextInt(3)],
          bold: r.nextInt(4) == 0,
          italic: r.nextInt(4) == 0,
        ),
        style: style(),
      ),
      9 => Im4Group(
        figures: [
          Im4Dot(point: a, style: style()),
          Im4Line(start: a, end: b, style: style()),
        ],
        style: style(),
      ),
      _ => Im4Path(
        points: [a, Im4Point(a.x + 1, a.y), Im4Point(a.x + 1, a.y + 1)],
        closed: true,
        style: style(),
      ),
    };
    if (r.nextInt(12) == 0) f = f.withVisibility(false);
    figures.add(f);
    // Copies a little way off, which the encoder writes as repeats.
    if (r.nextInt(4) == 0) {
      figures.add(f.translated(r.nextInt(5) - 2, r.nextInt(5) - 2));
    }
  }
  return Im4Document(
    mode: mixed ? Im4Mode.mixed : Im4Mode.vector,
    width: w,
    height: h,
    paletteProfile: profile,
    palette: palette,
    backgroundColor: switch (r.nextInt(4)) {
      0 => null,
      1 => 2 % palette.length,
      _ => 0,
    },
    initialStyle: const Im4Style(strokeColor: 1),
    figures: figures,
  );
}

Im4Path _orthogonal(math.Random r, int w, int h, Im4Style style) {
  var x = r.nextInt(w), y = r.nextInt(h);
  final points = [Im4Point(x, y)];
  for (var i = 0; i < 2 + r.nextInt(6); i++) {
    if (i.isEven) {
      x = r.nextInt(w);
    } else {
      y = r.nextInt(h);
    }
    points.add(Im4Point(x, y));
  }
  return Im4Path(points: points, closed: r.nextBool(), style: style);
}

// ---------------------------------------------------------------- rasters

/// Pixel patterns that lead the encoder to different containers and algorithms.
List<int> _pattern(math.Random r, String kind, int w, int h, List<int> colors) {
  int c(int i) => colors[i % colors.length];
  return [
    for (var y = 0; y < h; y++)
      for (var x = 0; x < w; x++)
        switch (kind) {
          'solid' => c(0),
          'noise' => c(r.nextInt(colors.length)),
          'hstripes' => c(y ~/ 2),
          'vstripes' => c(x ~/ 3),
          'checker' => c((x + y) & 1),
          'gradient' => c((x * colors.length) ~/ w),
          'blocks' => c(
            (x ~/ math.max(1, w ~/ 3)) + 3 * (y ~/ math.max(1, h ~/ 3)),
          ),
          'sparse' =>
            r.nextInt(17) == 0
                ? c(1 + r.nextInt(math.max(1, colors.length - 1)))
                : c(0),
          'diagonal' => (x - y).abs() % 5 == 0 ? c(1) : c(0),
          'rect' =>
            (x > w ~/ 4 && x < 3 * w ~/ 4 && y > h ~/ 4 && y < 3 * h ~/ 4)
                ? c(1)
                : c(0),
          'rows' => c(y % 3 == 0 ? x ~/ 2 : (y ~/ 3) * 7 + x ~/ 4),
          'blobs' => c(
            ((math.sin(x / 3.0) + math.cos(y / 4.0)) * colors.length / 4 +
                    colors.length / 2)
                .floor()
                .clamp(0, colors.length - 1),
          ),
          _ => throw ArgumentError(kind),
        },
  ];
}

const _kinds = [
  'solid',
  'noise',
  'hstripes',
  'vstripes',
  'checker',
  'gradient',
  'blocks',
  'sparse',
  'diagonal',
  'rect',
  'rows',
  'blobs',
];

Im4RasterLayer _rasterLayer(
  math.Random r,
  PaletteProfile profile,
  List<int> entries,
  int w,
  int h,
) {
  final lw = math.max(1, math.min(w, 1 + r.nextInt(16))),
      lh = math.max(1, math.min(h, 1 + r.nextInt(12)));
  final colors = [
    for (var i = 0; i < 1 + r.nextInt(5); i++)
      entries[r.nextInt(entries.length)],
  ];
  final pixels = _pattern(r, _kinds[r.nextInt(_kinds.length)], lw, lh, colors);
  return Im4RasterLayer(
    x: r.nextInt(math.max(1, w - lw + 1)),
    y: r.nextInt(math.max(1, h - lh + 1)),
    width: lw,
    height: lh,
    pixels: pixels,
    transparentColor: r.nextInt(3) == 0 ? colors.first : null,
  );
}

Map<String, Object?> _expectRaster(Uint8List body, PaletteProfile profile) {
  try {
    final image = Im4RasterCodec().decodeBodyWithoutPacketNonce(
      body,
      profile: profile,
    );
    return {
      'ok': true,
      'width': image.width,
      'height': image.height,
      'pixels': image.pixels,
      'transparent': image.transparentColor,
    };
  } on Object catch (e) {
    return _failure(e);
  }
}

String _algorithm(Uint8List body) {
  try {
    return Im4RasterCodec.inspectBody(
      Uint8List.fromList([0, ...body]),
    ).algorithm;
  } on Object {
    return '?';
  }
}

// ---------------------------------------------------------------- text

Map<String, Object?> _expectText(Uint8List bits, int bitLength) {
  try {
    return {
      'ok': true,
      'text': Im4TxtCodec.decode(bits, bitLength: bitLength).text,
    };
  } on Im4TxtCodecException catch (e) {
    final unsupported =
        e.code == Im4TxtCodecError.unknownVersion ||
        e.code == Im4TxtCodecError.unsupportedModelGeneration ||
        e.code == Im4TxtCodecError.modelUnavailable;
    return {'ok': false, 'kind': unsupported ? 'unsupported' : 'invalid'};
  } on Object {
    return {'ok': false, 'kind': 'invalid'};
  }
}

const _languageTexts = {
  Im4TxtLanguageId.en: [
    'The quick brown fox jumps over the lazy dog.',
    'Severe thunderstorm warning for Comanche County until 5:00 PM.',
    'OK',
    'Hello, World! 73',
  ],
  Im4TxtLanguageId.ru: [
    'Съешь же ещё этих мягких французских булок, да выпей чаю.',
    'Штормовое предупреждение',
  ],
  Im4TxtLanguageId.fr: [
    'Portez ce vieux whisky au juge blond qui fume.',
    'Ça va très bien, merci !',
  ],
  Im4TxtLanguageId.de: [
    'Zwölf Boxkämpfer jagen Viktor quer über den großen Sylter Deich.',
    'Grüß Gott',
  ],
  Im4TxtLanguageId.it: [
    'Quel vituperabile xenofobo zelante assaggia il whisky ed esclama: alleluja!',
  ],
  Im4TxtLanguageId.uk: [
    'Чуєш їх, доцю, га? Кумедна ж ти, прощайся без ґольфів!',
  ],
  Im4TxtLanguageId.be: [
    'У Іўі худы жвавы чорт у зялёнай камізэльцы пабег пад’есці фаршу з юшкай.',
  ],
};

// ---------------------------------------------------------------- main

void main(List<String> args) {
  final dir = Directory(args.isEmpty ? 'build/cpp_corpus' : args[0])
    ..createSync(recursive: true);
  final random = math.Random(20261222);

  // Documents.
  final docs = File('${dir.path}/documents.jsonl').openWrite();
  var docCount = 0, docValid = 0;
  void doc(String name, Uint8List bytes) {
    final expected = _expectDocument(bytes);
    if (expected['ok'] == true) docValid++;
    docs.writeln(
      jsonEncode({'name': name, 'hex': _hex(bytes), 'expected': expected}),
    );
    docCount++;
  }

  for (var i = 0; i < 420; i++) {
    final d = _randomDocument(random, i);
    if (d == null) continue;
    final Uint8List bytes;
    try {
      bytes = _codec.encode(d, compressionLevel: im4CompressionLevelNormal);
    } on Im4InvalidInputException {
      continue; // a random figure the format cannot hold
    }
    doc('document $i', bytes);
    if (i < 160) {
      for (final (name, damaged) in _damaged('document $i', bytes, random)) {
        doc(name, damaged);
      }
    }
  }
  for (var i = 0; i < 400; i++) {
    doc(
      'random bytes $i',
      Uint8List.fromList([
        for (var j = 0; j < 1 + random.nextInt(48); j++) random.nextInt(256),
      ]),
    );
  }
  docs.close();

  // Raster bodies.
  final raster = File('${dir.path}/raster.jsonl').openWrite();
  final algorithms = <String, int>{};
  var rasterCount = 0;
  const sizes = [
    (1, 1),
    (2, 3),
    (8, 8),
    (16, 5),
    (5, 16),
    (31, 17),
    (24, 24),
    (48, 48),
    (64, 40),
    (100, 30),
    (3, 100),
  ];
  for (var i = 0; i < 900; i++) {
    final profile = PaletteProfile.values[i % PaletteProfile.values.length];
    final entries = _entries(profile);
    final (w, h) = sizes[(i ~/ 17) % sizes.length];
    final kind = _kinds[(i ~/ 3) % _kinds.length];
    final colorCount = math.min(
      entries.length,
      [1, 2, 3, 4, 6, 8, 12, 16, 33][i % 9],
    );
    final colors = (List<int>.of(
      entries,
    )..shuffle(random)).take(colorCount).toList();
    final pixels = _pattern(random, kind, w, h, colors);
    final transparent = i % 4 == 0 ? colors.first : null;
    final level = (w * h <= 576 && colorCount <= 8 && i % 3 == 0)
        ? im4CompressionLevelHigh
        : (i % 11 == 0 && w * h <= 256
              ? im4CompressionLevelExtreme
              : im4CompressionLevelNormal);
    final scans = i % 7 == 0 ? [ScanMode.values[(i ~/ 7) % 4]] : null;
    final Uint8List body;
    try {
      body = Im4RasterCodec()
          .encode(
            Im4RasterImage(
              width: w,
              height: h,
              paletteProfile: profile,
              pixels: pixels,
              transparentColor: transparent,
              encodingVersion: Im4EncodingVersion.v3,
            ),
            compressionLevel: level,
            includePacketNonce: false,
            scanModes: scans,
          )
          .body;
    } on Object {
      continue;
    }
    final name =
        'raster $i ${profile.name} ${w}x$h $kind $colorCount colours${transparent != null ? ' transparent' : ''}';
    final algorithm = _algorithm(body);
    algorithms[algorithm] = (algorithms[algorithm] ?? 0) + 1;
    raster.writeln(
      jsonEncode({
        'name': name,
        'profile': profile.index,
        'hex': _hex(body),
        'algorithm': algorithm,
        'expected': _expectRaster(body, profile),
      }),
    );
    rasterCount++;
    if (i % 9 == 0) {
      for (final (dname, damaged) in _damaged(name, body, random, flips: 4)) {
        raster.writeln(
          jsonEncode({
            'name': dname,
            'profile': profile.index,
            'hex': _hex(damaged),
            'algorithm': algorithm,
            'expected': _expectRaster(damaged, profile),
          }),
        );
        rasterCount++;
      }
    }
  }
  raster.close();

  // Text.
  final text = File('${dir.path}/text.jsonl').openWrite();
  var textCount = 0;
  void txt(String name, Uint8List bits, int bitLength) {
    text.writeln(
      jsonEncode({
        'name': name,
        'bitLength': bitLength,
        'hex': _hex(bits),
        'expected': _expectText(bits, bitLength),
      }),
    );
    textCount++;
  }

  final strings = <(String, Im4TxtEncodeOptions)>[
    for (final s in _texts) (s, const Im4TxtEncodeOptions()),
    for (final MapEntry(key: lang, value: list) in _languageTexts.entries)
      for (final s in list) ...[
        (s, Im4TxtEncodeOptions(languageA: lang)),
        (s, const Im4TxtEncodeOptions()),
        (s.toUpperCase(), Im4TxtEncodeOptions(languageA: lang)),
      ],
    (
      'English then русский then English',
      const Im4TxtEncodeOptions(
        languageA: Im4TxtLanguageId.en,
        languageB: Im4TxtLanguageId.ru,
      ),
    ),
    (
      'Українська and English mixed',
      const Im4TxtEncodeOptions(
        languageA: Im4TxtLanguageId.uk,
        languageB: Im4TxtLanguageId.en,
      ),
    ),
    ('x' * 300, const Im4TxtEncodeOptions()),
    ('A' * 40 + 'b' * 40 + '!?' * 20, const Im4TxtEncodeOptions()),
    ('tab\there "quotes" \\ back', const Im4TxtEncodeOptions()),
    (
      'Ünïcödé façade naïve café',
      const Im4TxtEncodeOptions(languageA: Im4TxtLanguageId.fr),
    ),
  ];
  for (var i = 0; i < strings.length; i++) {
    final (s, options) = strings[i];
    final Im4TxtEncodeResult encoded;
    try {
      encoded = Im4TxtCodec.encode(s, options: options);
    } on Object {
      continue;
    }
    txt('text $i', encoded.data, encoded.bitLength);
    final bits = encoded.data, n = encoded.bitLength;
    for (var cut = 0; cut < n; cut += math.max(1, n ~/ 12)) {
      txt(
        'text $i cut to $cut bits',
        Uint8List.sublistView(bits, 0, (cut + 7) >> 3),
        cut,
      );
    }
    for (var f = 0; f < 4 && n > 0; f++) {
      final copy = Uint8List.fromList(bits);
      final bit = random.nextInt(n);
      copy[bit >> 3] ^= 0x80 >> (bit & 7);
      txt('text $i bit $bit flipped', copy, n);
    }
  }
  for (var i = 0; i < 200; i++) {
    final n = 1 + random.nextInt(160);
    txt(
      'random text bits $i',
      Uint8List.fromList([
        for (var j = 0; j < (n + 7) >> 3; j++) random.nextInt(256),
      ]),
      n,
    );
  }
  text.close();

  stderr.writeln(
    'documents: $docCount ($docValid valid); raster bodies: $rasterCount; text: $textCount',
  );
  stderr.writeln(
    'raster top-level algorithms: ${(algorithms.entries.toList()..sort((a, b) => b.value - a.value)).map((e) => '${e.key} ${e.value}').join(', ')}',
  );
}
