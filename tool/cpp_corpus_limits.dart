// Writes document cases around the format's limits for the C++ decoder's
// conformance runner: the last document each limit allows and the first it
// does not, then random nested groups and repeats that land on both sides.
//
//   dart run tool/cpp_corpus_limits.dart build/cpp_corpus_limits
//
// Output: documents.jsonl, in tool/cpp_corpus.dart's format
// ({name, hex, expected}).

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:im4/im4.dart';
import 'package:im4/src/txt/txt.dart';

/// Commands of a 16 x 16 mono document, written as the format packs them.
class _Stream {
  final List<int> _bits = <int>[];

  _Stream({bool mixed = false}) {
    write(mixed ? 1 : 0, 2);
    write(PaletteProfile.mono.index, 4);
    write(0, 2);
    write(15, 6);
    write(0, 1); // the default background
  }

  void write(int value, int bits) {
    for (var i = 0; i < bits; i++) {
      _bits.add((value >> i) & 1);
    }
  }

  void compact(int value) {
    if (value < 4) {
      write(0, 1);
      write(value, 2);
    } else if (value < 20) {
      write(1, 2);
      write(value - 4, 4);
    } else if (value < 276) {
      write(3, 3);
      write(value - 20, 8);
    } else {
      write(7, 3);
      for (var rest = value; ; rest >>= 7) {
        write((rest & 127) | (rest > 127 ? 128 : 0), 8);
        if (rest <= 127) break;
      }
    }
  }

  void point(int x, int y) {
    write(x + 2, 5);
    write(y + 2, 5);
  }

  void dot() {
    write(4, 4);
    point(3, 3);
  }

  void path(int points) {
    write(9, 4);
    write(0, 1);
    compact(points - 2);
    for (var i = 0; i < points; i++) {
      point(i % 16, i % 7);
    }
  }

  void text(String value) {
    final encoded = Im4TxtCodec.encode(value);
    write(15 | 15 << 4, 12);
    point(1, 1);
    write(0, 3);
    compact(encoded.bitLength);
    for (var i = 0; i < encoded.bitLength; i++) {
      write((encoded.data[i >> 3] >> (7 - (i & 7))) & 1, 1);
    }
  }

  void dotRun(int count) {
    write(15 | 10 << 4, 8);
    write(0, 1);
    compact(count - 2);
    for (var i = 0; i < count; i++) {
      point(i % 16, i % 5);
    }
  }

  void group(int figures) {
    write(15 | 13 << 4, 8);
    compact(figures - 1);
  }

  /// REPEAT_SHORT in place.
  void repeat() {
    write(14, 4);
    write(0, 8);
  }

  void repeatBack(int distance) {
    write(15 | 9 << 4, 8);
    write(distance - 1, 3);
    write(1, 1);
    write(0, 8);
  }

  /// REPEAT_COLOR_RUN in place, without color changes.
  void run(int count) {
    write(15 | 12 << 4, 8);
    write(3, 2);
    write(0, 8);
    compact(count - 2);
    write(0, 1);
  }

  /// A full 256 x 256 layer of one color.
  void raster() {
    write(15 | 14 << 4, 8);
    point(0, 0);
    write(4, 4);
    compact(3);
    write(3 | 255 << 3 | (6 << 5) << 11, 24);
  }

  Uint8List bytes() {
    final out = Uint8List((_bits.length + 7) >> 3);
    for (var i = 0; i < _bits.length; i++) {
      out[i >> 3] |= _bits[i] << (i & 7);
    }
    return out;
  }
}

_Stream _nested(int depth) {
  final s = _Stream();
  for (var i = 0; i < depth; i++) {
    s.group(1);
  }
  return s..dot();
}

/// Writes [count] figures, some of them groups with their own.
void _figures(math.Random r, _Stream s, int count, int depth) {
  var left = count;
  var history = 0;
  void wrote(int figures) {
    left -= figures;
    history += figures;
  }

  while (left > 0) {
    switch (r.nextInt(8)) {
      case 0:
        s.path(2 + r.nextInt(12));
        wrote(1);
      case 1 when left > 1:
        final n = math.min(left, 2 + r.nextInt(6));
        s.dotRun(n);
        wrote(n);
      case 2 || 3 when depth < 9:
        final n = 1 + r.nextInt(5);
        s.group(n);
        _figures(r, s, n, depth + 1);
        wrote(1);
      case 4 when history > 0:
        s.repeat();
        wrote(1);
      case 5 when history > 1:
        s.repeatBack(2 + r.nextInt(math.min(7, history - 1)));
        wrote(1);
      case 6 when history > 0 && left > 1:
        final n = math.min(left, 2 + r.nextInt(6));
        s.run(n);
        wrote(n);
      default:
        s.dot();
        wrote(1);
    }
  }
}

void main(List<String> args) {
  final dir = Directory(args.isEmpty ? 'build/cpp_corpus_limits' : args[0])
    ..createSync(recursive: true);
  final out = File('${dir.path}/documents.jsonl').openWrite();
  var count = 0, valid = 0;
  void add(String name, _Stream stream, {bool? decodes}) {
    final bytes = stream.bytes();
    Map<String, Object?> expected;
    try {
      final document = const Im4Codec().decode(bytes);
      expected = {'ok': true, 'document': Im4Json.fromDocument(document)};
      valid++;
    } on Im4InvalidPayloadException {
      expected = {'ok': false, 'kind': 'invalid'};
    }
    if (decodes != null && expected['ok'] != decodes) {
      throw StateError('$name: expected ${decodes ? 'a document' : 'damage'}');
    }
    final hex = [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')];
    out.writeln(
      jsonEncode({'name': name, 'hex': hex.join(), 'expected': expected}),
    );
    count++;
  }

  for (final (over, extra) in [(false, 0), (true, 1)]) {
    final name = over ? 'over' : 'at';
    add(
      '$name the figure limit',
      _Stream()
        ..dot()
        ..run(4095 + extra),
      decodes: !over,
    );
    add(
      '$name the figure limit in groups',
      _Stream()
        ..group(63)
        ..dot()
        ..run(62)
        ..run(63 + extra),
      decodes: !over,
    );
    add(
      '$name the path point limit',
      _Stream()
        ..path(8)
        ..run(2047 + extra),
      decodes: !over,
    );
    add(
      '$name the text limit',
      _Stream()
        ..text('жжжж')
        ..run(2047 + extra),
      decodes: !over,
    );
    final layers = _Stream(mixed: true);
    for (var i = 0; i < 4 + extra; i++) {
      layers.raster();
    }
    add('$name the raster pixel limit', layers, decodes: !over);
    add('$name the group limit', _nested(8 + extra), decodes: !over);
  }
  add(
    'a repeated group of repeats',
    _Stream()
      ..group(65536)
      ..dot()
      ..run(65535)
      ..run(65536),
    decodes: false,
  );

  final random = math.Random(20261227);
  for (var i = 0; i < 200; i++) {
    final s = _Stream();
    _figures(random, s, 1 + random.nextInt(8), 0);
    // Repeats of what is there, up to somewhere around the limits.
    for (var j = 1 + random.nextInt(2); j > 0; j--) {
      s.run(2 + random.nextInt(8 << random.nextInt(9)));
    }
    add('random repeats $i', s);
  }

  out.close();
  stderr.writeln('limit cases: $count ($valid valid)');
}
