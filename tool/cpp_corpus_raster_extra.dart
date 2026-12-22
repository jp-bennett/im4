// Writes extra raster cases for the C++ decoder's conformance runner, aimed
// at decode paths tool/cpp_corpus.dart rarely reaches: every candidate body
// the encoder tries (debugEncode), not only the one it picks, over images
// made for large local palettes, bank palette descriptors, direct grayscale
// and dynamic bodies, narrow quadtrees, region streams and row deltas.
//
//   dart run tool/cpp_corpus_raster_extra.dart build/cpp_corpus_raster_extra
//
// Output: raster.jsonl, in tool/cpp_corpus.dart's format
// ({name, profile, hex, algorithm, expected}).

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:im4/im4.dart';
import 'package:im4/src/raster_codec.dart';
import 'package:im4/src/types.dart'
    show ScanMode, Im4RasterImage, Im4EncodingVersion, Im4EncodeDiagnostics;

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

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
    return {
      'ok': false,
      'kind': e is Im4UnsupportedFormatException ? 'unsupported' : 'invalid',
    };
  }
}

String _label(Uint8List body, String container) {
  try {
    final algorithm = Im4RasterCodec.inspectBody(
      Uint8List.fromList([0, ...body]),
    ).algorithm;
    return algorithm == 'Regions' ? 'Regions $container' : algorithm;
  } on Object {
    return '?';
  }
}

List<int> _entries(PaletteProfile profile) {
  if (profile == PaletteProfile.rgb4096) {
    return [for (var i = 0; i < 4096; i++) i];
  }
  if (profile.isDynamic) {
    return Im4DynamicPalette.indicesFor(profile).toSet().toList();
  }
  return [for (var i = 0; i < Im4Palette.colorsFor(profile).length; i++) i];
}

class _Image {
  final String name;
  final PaletteProfile profile;
  final int width, height;
  final List<int> pixels;
  final int? transparent;
  _Image(
    this.name,
    this.profile,
    this.width,
    this.height,
    this.pixels, [
    this.transparent,
  ]);
}

List<_Image> _images(math.Random r) {
  final images = <_Image>[];
  void add(
    String name,
    PaletteProfile p,
    int w,
    int h,
    int Function(int x, int y) f, {
    int? transparent,
  }) {
    images.add(
      _Image(name, p, w, h, [
        for (var y = 0; y < h; y++)
          for (var x = 0; x < w; x++) f(x, y),
      ], transparent),
    );
  }

  List<int> pick(PaletteProfile p, int n, {bool consecutive = false}) {
    final e = _entries(p);
    if (consecutive) {
      final start = r.nextInt(math.max(1, e.length - n));
      return e.sublist(start, start + n);
    }
    return (List<int>.of(e)..shuffle(r)).take(n).toList();
  }

  // Flat local palettes past 64, 128 and 384 colours; range-run and bitmap
  // descriptors (consecutive refs).
  for (final n in [70, 130, 200, 400, 500]) {
    final colors = pick(PaletteProfile.rgb4096, n);
    add(
      'rgb4096 noise $n',
      PaletteProfile.rgb4096,
      32,
      32,
      (x, y) => colors[(x * 7 + y * 13 + r.nextInt(3)) % n],
    );
    final run = pick(PaletteProfile.rgb4096, n, consecutive: true);
    add(
      'rgb4096 consecutive $n',
      PaletteProfile.rgb4096,
      32,
      32,
      (x, y) => run[(x + y * 32) % n],
    );
  }
  // Bank descriptors (dynamicGlobal512 only) and the descriptor length grammar.
  for (final n in [3, 20, 70, 100, 140, 300]) {
    final colors = pick(PaletteProfile.dynamicGlobal512, n);
    add(
      'dg512 $n colours',
      PaletteProfile.dynamicGlobal512,
      24,
      24,
      (x, y) => colors[(x + y * 24) % n],
    );
    final run = pick(
      PaletteProfile.dynamicGlobal512,
      math.min(n, 64),
      consecutive: true,
    );
    add(
      'dg512 one bank ${run.length}',
      PaletteProfile.dynamicGlobal512,
      16,
      16,
      (x, y) => run[(x * y) % run.length],
    );
  }
  for (final p in [
    PaletteProfile.dynamicGlobal128,
    PaletteProfile.dynamicGlobal256,
  ]) {
    final colors = pick(p, 100);
    add(
      '${p.name} 100 colours',
      p,
      24,
      24,
      (x, y) => colors[(x + y * 24) % 100],
    );
  }
  // Direct grayscale and dynamic bodies: smooth gradients and row deltas.
  for (final p in [
    PaletteProfile.grayscale8,
    PaletteProfile.grayscale16,
    PaletteProfile.grayscale32,
  ]) {
    final n = Im4Palette.colorsFor(p).length;
    add('${p.name} gradient', p, 40, 24, (x, y) => ((x + y) * n ~/ 64) % n);
    add(
      '${p.name} noisy gradient',
      p,
      24,
      24,
      (x, y) => ((x * n ~/ 24) + r.nextInt(2)).clamp(0, n - 1),
    );
    add('${p.name} all levels', p, 32, 8, (x, y) => (x + y * 3) % n);
    add(
      '${p.name} drift',
      p,
      16,
      20,
      (x, y) => ((y + (x ~/ 4)) * 2 + (x == y ? 1 : 0)) % n,
    );
  }
  for (final p in [
    PaletteProfile.dynamicGlobal16,
    PaletteProfile.dynamicGlobal64,
    PaletteProfile.dynamicGlobal256,
  ]) {
    final e = Im4DynamicPalette.indicesFor(p);
    add(
      '${p.name} all colours',
      p,
      32,
      16,
      (x, y) => e[(x + y * 32) % e.length],
    );
    add('${p.name} shifted rows', p, 24, 24, (x, y) => e[(x + y) % e.length]);
  }
  // Narrow images: quadtrees split one-pixel-wide and -tall nodes.
  for (final (w, h) in [
    (1, 16),
    (16, 1),
    (1, 37),
    (37, 1),
    (2, 40),
    (40, 2),
    (3, 64),
    (1, 256),
    (256, 1),
  ]) {
    final c = pick(PaletteProfile.master16, 3);
    add(
      'master16 ${w}x$h blocks',
      PaletteProfile.master16,
      w,
      h,
      (x, y) => c[((x ~/ 5) + (y ~/ 5)) % 3],
    );
    add(
      'master16 ${w}x$h halves',
      PaletteProfile.master16,
      w,
      h,
      (x, y) => c[(x * 2 >= w ? 1 : 0) + (y * 2 >= h ? 1 : 0)],
    );
  }
  // Region streams: a background with separate objects of different kinds.
  for (final p in [
    PaletteProfile.master8,
    PaletteProfile.master64,
    PaletteProfile.dynamicGlobal32,
    PaletteProfile.rgb4096,
  ]) {
    final c = pick(p, 8);
    add('${p.name} objects', p, 48, 40, (x, y) {
      if (x >= 2 && x < 12 && y >= 3 && y < 13) return c[1 + ((x + y) & 1)];
      if (x >= 30 && x < 46 && y >= 2 && y < 6) return c[3 + (x ~/ 4) % 2];
      if (x >= 20 && x < 24 && y >= 20 && y < 38) return c[5];
      if (x >= 5 && x < 40 && y == 30) return c[6];
      if ((x - 35) * (x - 35) + (y - 25) * (y - 25) < 20) return c[7];
      return c[0];
    }, transparent: p == PaletteProfile.master8 ? c[0] : null);
    add(
      '${p.name} sparse marks',
      p,
      40,
      40,
      (x, y) => (x * 31 + y * 17) % 97 == 0 ? c[1 + (x % 3)] : c[0],
    );
    add('${p.name} two boxes', p, 32, 32, (x, y) {
      if (x < 10 && y < 10) return c[(x ~/ 2 + y) % 3 + 1];
      if (x > 20 && y > 20) return c[(x + y ~/ 3) % 3 + 4];
      return c[0];
    });
    add(
      '${p.name} white with text-like rows',
      p,
      64,
      20,
      (x, y) => (y % 5 < 2 && (x * 7 + y) % 9 < 4)
          ? c[1]
          : Im4Palette.whiteIndexFor(p),
    );
  }
  // Row deltas: rows that change in segments, repeat in runs, or shift.
  for (final p in [
    PaletteProfile.master16,
    PaletteProfile.grayscale16,
    PaletteProfile.dynamicGlobal64,
  ]) {
    final c = pick(p, 6);
    add('${p.name} segment rows', p, 40, 30, (x, y) {
      final base = c[(x ~/ 8) % 3];
      if (y % 7 == 3 && x > 10 && x < 18) return c[3];
      if (y % 7 == 5 && (x == 2 || x == 30 || (x > 20 && x < 24))) return c[4];
      return base;
    });
    add(
      '${p.name} shifted stripes',
      p,
      30,
      30,
      (x, y) => c[((x + y) ~/ 3) % 5],
    );
    add(
      '${p.name} repeat runs',
      p,
      20,
      40,
      (x, y) => c[(y ~/ 10 + x ~/ 5) % 4],
    );
  }
  // Bitplane modes: constant, sparse and short-run planes.
  for (final p in [
    PaletteProfile.master32,
    PaletteProfile.grayscale32,
    PaletteProfile.dynamicGlobal128,
  ]) {
    final c = pick(p, 16);
    add(
      '${p.name} bitplane mix',
      p,
      32,
      32,
      (x, y) =>
          c[(((x ~/ 3) & 1) |
              (((x * y) % 29 == 0) ? 2 : 0) |
              4 |
              ((y & 1) << 3))],
    );
    add(
      '${p.name} high bit sparse',
      p,
      24,
      24,
      (x, y) => c[(x + y) % 8 + ((x == y) ? 8 : 0)],
    );
    add(
      '${p.name} short runs',
      p,
      30,
      10,
      (x, y) =>
          c[(x % 3 == 0 ? 1 : 0) + (x % 2) * 2 + ((x + y) % 5 == 0 ? 4 : 0)],
    );
  }
  // Large sparse images, where varuint segments beat bounded ones.
  for (final p in [
    PaletteProfile.mono,
    PaletteProfile.master4,
    PaletteProfile.dynamicGlobal8,
  ]) {
    final c = pick(p, math.min(3, _entries(p).length));
    add(
      '${p.name} far marks',
      p,
      200,
      120,
      (x, y) =>
          (x * 131 + y * 71) % 1999 == 0 ? c[1 + (x % (c.length - 1))] : c[0],
    );
    add(
      '${p.name} long runs',
      p,
      256,
      64,
      (x, y) => (y * 256 + x) % 700 < 300 ? c[1] : c[0],
    );
  }
  // Small noisy images in every profile, with and without transparency.
  for (final p in PaletteProfile.values) {
    final c = pick(p, math.min(5, _entries(p).length));
    add(
      '${p.name} small noise',
      p,
      7,
      5,
      (x, y) => c[r.nextInt(c.length)],
      transparent: p.index.isEven ? c[0] : null,
    );
    add(
      '${p.name} white field',
      p,
      20,
      12,
      (x, y) =>
          (x > 4 && x < 9 && y > 2) ? c.last : Im4Palette.whiteIndexFor(p),
    );
  }
  return images;
}

/// A few damaged copies: truncations, bit flips, header flag and scan
/// changes, and extra bytes.
Iterable<(String, Uint8List)> _damaged(
  String name,
  Uint8List bytes,
  math.Random random,
) sync* {
  final cuts = <int>{
    0,
    1,
    2,
    3,
    bytes.length - 1,
    bytes.length ~/ 2,
    bytes.length * 3 ~/ 4,
  };
  for (final n in cuts) {
    if (n >= 0 && n < bytes.length) {
      yield ('$name truncated to $n', Uint8List.sublistView(bytes, 0, n));
    }
  }
  for (var i = 0; i < 6; i++) {
    final copy = Uint8List.fromList(bytes);
    final bit = random.nextInt(bytes.length * 8);
    copy[bit >> 3] ^= 1 << (bit & 7);
    yield ('$name bit $bit flipped', copy);
  }
  for (final bit in [4, 5, 6, 7]) {
    final copy = Uint8List.fromList(bytes);
    copy[0] ^= 1 << bit;
    yield ('$name header bit $bit flipped', copy);
  }
  yield ('$name + 00', Uint8List.fromList([...bytes, 0]));
  yield (
    '$name + random byte',
    Uint8List.fromList([...bytes, 1 + random.nextInt(255)]),
  );
}

void main(List<String> args) {
  final dir = Directory(
    args.isEmpty ? 'build/cpp_corpus_raster_extra' : args[0],
  )..createSync(recursive: true);
  final random = math.Random(20261223);
  final out = File('${dir.path}/raster.jsonl').openWrite();
  final seen = <String>{};
  final labels = <String, int>{};
  final damagedPerLabel = <String, int>{};
  var count = 0;

  void write(
    String name,
    PaletteProfile profile,
    Uint8List body,
    String label,
  ) {
    out.writeln(
      jsonEncode({
        'name': name,
        'profile': profile.index,
        'hex': _hex(body),
        'algorithm': label,
        'expected': _expectRaster(body, profile),
      }),
    );
    count++;
  }

  final images = _images(random);
  for (var i = 0; i < images.length; i++) {
    final image = images[i];
    final raster = Im4RasterImage(
      width: image.width,
      height: image.height,
      paletteProfile: image.profile,
      pixels: image.pixels,
      transparentColor: image.transparent,
      encodingVersion: Im4EncodingVersion.v3,
    );
    // The high and extreme searches are slow on large or colourful images.
    final area = image.width * image.height;
    final colours = image.pixels.toSet().length;
    final small = area <= 640 && colours <= 8;
    final levels = [
      im4CompressionLevelNormal,
      if (small) im4CompressionLevelHigh,
      if (area <= 64 && colours <= 6) im4CompressionLevelExtreme,
    ];
    final stopwatch = Stopwatch()..start();
    for (final level in levels) {
      for (final scans in <List<ScanMode>?>[
        null,
        if (small) [ScanMode.sv],
        if (small) [ScanMode.v],
      ]) {
        final Im4EncodeDiagnostics diagnostics;
        try {
          diagnostics = Im4RasterCodec().debugEncode(
            raster,
            compressionLevel: level,
            scanModes: scans,
          );
        } on Object catch (e) {
          stderr.writeln('${image.name}: $e');
          continue;
        }
        for (final candidate in diagnostics.candidates) {
          // Candidates carry the packet nonce; layers are stored without it.
          final body = Uint8List.sublistView(
            candidate.payload,
            Im4RasterCodec.packetNonceLength,
          );
          final hex = _hex(body);
          if (!seen.add('${image.profile.index} $hex')) continue;
          final label = _label(body, candidate.container);
          labels[label] = (labels[label] ?? 0) + 1;
          final name =
              'extra $i ${image.name} level $level${scans == null ? '' : ' ${scans.first.name}'} ${candidate.container}';
          write(name, image.profile, body, label);
          // Damaged copies of the first few bodies of each kind.
          final damaged = damagedPerLabel[label] ?? 0;
          if (damaged < 12) {
            damagedPerLabel[label] = damaged + 1;
            for (final (dname, bytes) in _damaged(
              name,
              Uint8List.fromList(body),
              random,
            )) {
              write(dname, image.profile, bytes, label);
            }
          }
        }
      }
    }
    stderr.writeln(
      '${image.name}: ${stopwatch.elapsedMilliseconds} ms, $count cases so far',
    );
  }
  out.close();
  stderr.writeln('extra raster cases: $count');
  stderr.writeln(
    (labels.entries.toList()..sort((a, b) => b.value - a.value))
        .map((e) => '${e.key} ${e.value}')
        .join('\n'),
  );
}
