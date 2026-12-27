// im4 command-level tests.
//
// Every expected stream is assembled here from the format's field lists with
// a bit writer that knows nothing of the codec, so a failure points at the
// codec, never at a stale constant. Positive cases pin the exact bytes the
// encoder produces where its choice among the alternate forms is
// unambiguous, decode hand-assembled streams for every form the decoder must
// accept, and round trip documents through encode and decode. Negative cases
// assert the failure class: damaged input is Im4InvalidPayloadException, an
// unsupported extension is Im4UnsupportedFormatException.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:im4/im4.dart';
import 'package:im4/src/raster_codec.dart';
import 'package:im4/src/types.dart' show Im4EncodingVersion, Im4RasterImage;
import 'package:im4/src/txt/txt.dart';
import 'package:test/test.dart';

const Im4Codec _codec = Im4Codec();

// ---------------------------------------------------------------------------
// Wire assembly, from the reference alone.

/// Least-significant-bit-first writer, as the canonical document is packed.
class _Bits {
  final List<int> _bytes = <int>[];
  int _current = 0;
  int _offset = 0;

  void write(int value, int bits) {
    for (var i = 0; i < bits; i++) {
      if ((value >> i) & 1 != 0) _current |= 1 << _offset;
      _offset++;
      if (_offset == 8) {
        _bytes.add(_current);
        _current = 0;
        _offset = 0;
      }
    }
  }

  void bit(bool value) => write(value ? 1 : 0, 1);

  /// ZigZag-coded signed value in [bits] bits.
  void zz(int value, int bits) =>
      write(value >= 0 ? value << 1 : ((-value) << 1) - 1, bits);

  /// `bitCompactUint`: 0+2 bits, 10+4 bits, 110+8 bits, 111+bitVarUint7.
  void compact(int value) {
    if (value <= 3) {
      write(0, 1);
      write(value, 2);
    } else if (value <= 19) {
      write(1, 1);
      write(0, 1);
      write(value - 4, 4);
    } else if (value <= 275) {
      write(1, 1);
      write(1, 1);
      write(0, 1);
      write(value - 20, 8);
    } else {
      write(1, 1);
      write(1, 1);
      write(1, 1);
      varUint7(value);
    }
  }

  void varUint7(int value) {
    var remaining = value;
    do {
      var byte = remaining & 0x7f;
      remaining >>= 7;
      if (remaining != 0) byte |= 0x80;
      write(byte, 8);
    } while (remaining != 0);
  }

  void bytes(List<int> data) {
    for (final byte in data) {
      write(byte, 8);
    }
  }

  /// An Im4Txt stream is packed most-significant bit first; it is embedded one
  /// bit at a time.
  void im4txt(Uint8List data, int bitLength) {
    for (var i = 0; i < bitLength; i++) {
      write((data[i >> 3] >> (7 - (i & 7))) & 1, 1);
    }
  }

  /// END, written only where it fits in the byte holding the last bit
  /// written so far, as the encoder writes it.
  void end() {
    if (_offset != 0 && _offset <= 4) write(_opEnd, 4);
  }

  /// END written unconditionally: the long form a decoder also accepts.
  void endLong() => write(_opEnd, 4);

  /// The canonical document: what was written, zero-padded to a byte.
  Uint8List finish() {
    final out = <int>[..._bytes];
    if (_offset != 0) out.add(_current);
    return Uint8List.fromList(out);
  }
}

/// Derived widths of a canvas, as the reference defines them.
class _Canvas {
  final int width;
  final int height;
  final PaletteProfile profile;

  const _Canvas(
    this.width,
    this.height, [
    this.profile = PaletteProfile.master8,
  ]);

  static int margin(int size) => math.min(16, math.max(1, (size + 7) ~/ 8));
  static int coordinateBits(int size) =>
      math.max(1, (size + 2 * margin(size) - 1).bitLength);

  int get xBits => coordinateBits(width);
  int get yBits => coordinateBits(height);
  int get scalarBits => math.max(1, (math.max(width, height) - 1).bitLength);
  int get colorBits =>
      math.max(1, (Im4Palette.colorsFor(profile).length - 1).bitLength);

  /// mode(2) paletteProfile(4) dimensions hasBackgroundOverride(1) [...]
  /// `background` is the profile color reference; `transparent` writes the
  /// override with a cleared presence bit.
  void header(
    _Bits b, {
    int mode = 0,
    int? background,
    bool transparent = false,
  }) {
    if (profile.index < 16) {
      b.write(mode, 2);
      b.write(profile.index, 4);
    } else {
      b.write(3, 2); // extended header
      b.write(mode, 2);
      b.compact(profile.index - 16);
    }
    dimensions(b);
    final override = background != null || transparent;
    b.bit(override);
    if (override) {
      b.bit(background != null);
      if (background != null) b.write(background, colorBits);
    }
  }

  void dimensions(_Bits b) {
    if (width == height && width <= 64) {
      b.write(0, 2);
      b.write(width - 1, 6);
    } else if (width <= 32 && height <= 32) {
      b.write(1, 2);
      b.write(width - 1, 5);
      b.write(height - 1, 5);
    } else if (width <= 64 && height <= 64) {
      b.write(2, 2);
      b.write(width - 1, 6);
      b.write(height - 1, 6);
    } else {
      b.write(3, 2);
      b.bit(width != height);
      b.write(width - 1, 8);
      if (width != height) b.write(height - 1, 8);
    }
  }

  void point(_Bits b, int x, int y) {
    b.write(x + margin(width), xBits);
    b.write(y + margin(height), yBits);
  }

  void x(_Bits b, int value) => b.write(value + margin(width), xBits);
  void y(_Bits b, int value) => b.write(value + margin(height), yBits);

  void color(_Bits b, int? ref) {
    b.bit(ref != null);
    if (ref != null) b.write(ref, colorBits);
  }

  void scalar(_Bits b, int value) => b.write(value - 1, scalarBits);
}

// Base opcodes and extended sub-opcodes, straight from the command table.
const int _opEnd = 0;
const int _opSetFill = 1;
const int _opSetStroke = 2;
const int _opSetStrokeWidth = 3;
const int _opDot = 4;
const int _opLine = 5;
const int _opRect = 6;
const int _opEllipse = 7;
const int _opRectAxisAligned = 8;
const int _opPathAbsolute = 9;
const int _opPathDelta = 10;
const int _opWave = 11;
const int _opRepeatLast = 12;
const int _opEllipseAxisAligned = 13;
const int _opRepeatShort = 14;
const int _opExtended = 15;

const int _extLineDelta = 0;
const int _extLineAxisDelta = 1;
const int _extAreaDelta = 2;
const int _extWaveDelta = 3;
const int _extPathOrthogonal = 4;
const int _extPathBounds = 5;
const int _extPathBoundsDelta = 6;
const int _extLineAxisAbsolute = 7;
const int _extEllipseDepth = 8;
const int _extRepeatBack = 9;
const int _extDotRun = 10;
const int _extSetStyle = 11;
const int _extRepeatColorRun = 12;
const int _extGroup = 13;
const int _extRasterLayer = 14;
const int _extEscape = 15;
const int _ext2Text = 0;
const int _ext2SetFont = 1;

void _ext(_Bits b, int sub) {
  b.write(_opExtended, 4);
  b.write(sub, 4);
}

// ---------------------------------------------------------------------------
// Documents.

const _Canvas _small = _Canvas(16, 16); // point 10 bits, scalar 4, color 3
const _Canvas _large = _Canvas(128, 128); // point 16 bits, scalar 7, color 3

/// Profile color ids of the test palette: white and black of master8, then
/// three more colors. Local indexes follow the list order.
const int _white = 0;
const int _black = 2;
const int _colorA = 3;
const int _colorB = 4;
const int _colorC = 5;
const List<int> _palette = <int>[_white, _black, _colorA, _colorB, _colorC];
const int _localWhite = 0;
const int _localBlack = 1;
const int _localA = 2;
const int _localB = 3;
const int _localC = 4;

const Im4Style _ink = Im4Style(strokeColor: _localBlack);

Im4Document _doc(
  _Canvas canvas,
  List<Im4Figure> figures, {
  int? background = _localWhite,
  Im4Mode mode = Im4Mode.vector,
}) {
  return Im4Document(
    mode: mode,
    width: canvas.width,
    height: canvas.height,
    paletteProfile: canvas.profile,
    palette: _palette,
    backgroundColor: background,
    initialStyle: _ink,
    figures: figures,
  );
}

Im4Dot _dot(int x, int y, {Im4Style style = _ink}) =>
    Im4Dot(point: Im4Point(x, y), style: style);

Im4Line _line(int x1, int y1, int x2, int y2, {Im4Style style = _ink}) =>
    Im4Line(start: Im4Point(x1, y1), end: Im4Point(x2, y2), style: style);

Im4Path _path(List<(int, int)> points, {bool closed = false}) => Im4Path(
  points: <Im4Point>[for (final (x, y) in points) Im4Point(x, y)],
  closed: closed,
  style: _ink,
);

// ---------------------------------------------------------------------------
// Comparing documents across the palette rebuild: colors as profile ids.

String _styleText(Im4Style style, List<int> palette) {
  String color(int? local) => local == null ? '-' : '${palette[local]}';
  return 'fill=${color(style.fillColor)} stroke=${color(style.strokeColor)} '
      'width=${style.strokeWidth}';
}

String _pointText(Im4Point point) => '(${point.x},${point.y})';

String _figureText(Im4Figure figure, List<int> palette) {
  final style = _styleText(figure.style, palette);
  switch (figure) {
    case Im4Dot(:final point):
      return 'dot ${_pointText(point)} $style';
    case Im4Line(:final start, :final end):
      return 'line ${_pointText(start)} ${_pointText(end)} $style';
    case Im4Rect(:final first, :final second, :final third):
      return 'rect ${_pointText(first)} ${_pointText(second)} '
          '${_pointText(third)} $style';
    case Im4Ellipse(:final first, :final second, :final third):
      return 'ellipse ${_pointText(first)} ${_pointText(second)} '
          '${_pointText(third)} $style';
    case Im4Path(:final points, :final closed):
      return 'path ${closed ? 'closed' : 'open'} '
          '${points.map(_pointText).join(' ')} $style';
    case Im4Wave(:final start, :final end, :final depth, :final closed):
      return 'wave ${closed ? 'closed' : 'open'} ${_pointText(start)} '
          '${_pointText(end)} depth=$depth $style';
    case Im4Text(
      :final origin,
      :final width,
      :final fontSize,
      :final align,
      :final text,
      :final font,
    ):
      return 'text ${_pointText(origin)} width=$width font=$fontSize '
          'align=${align.name} "$text" $font $style';
    case Im4RasterLayer(
      :final x,
      :final y,
      :final width,
      :final height,
      :final pixels,
      :final transparentColor,
    ):
      return 'raster ($x,$y) ${width}x$height ${pixels.join(',')} '
          'transparent=$transparentColor';
    case Im4Group(:final figures):
      // A group's own style is not on the wire; its children's are.
      final children = figures
          .where((child) => child.visible)
          .map((child) => _figureText(child, palette))
          .join('; ');
      return 'group[$children]';
  }
}

List<String> _documentText(Im4Document document) => <String>[
  for (final figure in document.figures)
    if (figure.visible) _figureText(figure, document.palette),
];

int? _backgroundOf(Im4Document document) {
  final local = document.backgroundColor;
  return local == null ? null : document.palette[local];
}

/// Encodes, decodes, and checks the decoded document says the same as the
/// input once local color indexes are mapped back to profile colors.
Im4Document _expectRoundTrip(Im4Document document) {
  final decoded = _codec.decode(_codec.encode(document));
  expect(decoded.width, document.width);
  expect(decoded.height, document.height);
  expect(decoded.paletteProfile, document.paletteProfile);
  expect(_backgroundOf(decoded), _backgroundOf(document));
  expect(_documentText(decoded), _documentText(document));
  return decoded;
}

/// The encoder's exact bytes for [document], and the round trip on top.
void _expectExact(Im4Document document, _Bits expected) {
  expect(_codec.encode(document), equals(expected.finish()));
  _expectRoundTrip(document);
}

Im4Document _decode(_Bits stream) => _codec.decode(stream.finish());

Matcher get _damaged => throwsA(isA<Im4InvalidPayloadException>());
Matcher get _unsupported => throwsA(isA<Im4UnsupportedFormatException>());
Matcher get _badInput => throwsA(isA<Im4InvalidInputException>());

void main() {
  group('header', () {
    test('an empty vector document is the header and padding', () {
      final expected = _Bits();
      _small.header(expected);
      expected.end();
      // 2 + 4 + 2 + 6 + 1 = 15 bits: END does not fit, so two bytes.
      expect(expected.finish().length, 2);

      final decoded = _codec.decode(
        _codec.encode(_doc(_small, const <Im4Figure>[])),
      );
      _expectExact(_doc(_small, const <Im4Figure>[]), expected);
      expect(decoded.figures, isEmpty);
      expect(decoded.mode, Im4Mode.vector);
      // White is registered first, then black for the initial style.
      expect(decoded.palette, <int>[_white, _black]);
      expect(decoded.backgroundColor, 0);
      expect(decoded.initialStyle, const Im4Style(strokeColor: 1));
    });

    test('dimension modes take the shortest canonical form', () {
      for (final canvas in const <_Canvas>[
        _Canvas(16, 16), // square up to 64
        _Canvas(20, 10), // non-square up to 32
        _Canvas(40, 64), // non-square up to 64
        _Canvas(33, 8), // one side past 32 needs the 64 mode
        _Canvas(100, 100), // extended square
        _Canvas(100, 200), // extended rectangle
        _Canvas(256, 1), // the largest canvas, the thinnest
      ]) {
        final expected = _Bits();
        canvas.header(expected);
        expected.end();
        _expectExact(_doc(canvas, const <Im4Figure>[]), expected);
      }
    });

    test('non-canonical dimensions are rejected', () {
      // Each stream writes a dimension mode by hand that a shorter mode
      // could have expressed.
      void reject(void Function(_Bits b) dims) {
        final stream = _Bits();
        stream.write(0, 2);
        stream.write(PaletteProfile.master8.index, 4);
        dims(stream);
        stream.bit(false);
        stream.end();
        expect(() => _decode(stream), _damaged);
      }

      reject((b) {
        b.write(1, 2); // small rectangle mode with equal sides
        b.write(9, 5);
        b.write(9, 5);
      });
      reject((b) {
        b.write(2, 2); // medium mode with equal sides
        b.write(39, 6);
        b.write(39, 6);
      });
      reject((b) {
        b.write(2, 2); // medium mode for a pair that fits the small one
        b.write(19, 6);
        b.write(9, 6);
      });
      reject((b) {
        b.write(3, 2); // extended square of 64 or less
        b.bit(false);
        b.write(63, 8);
      });
      reject((b) {
        b.write(3, 2); // extended rectangle with equal sides
        b.bit(true);
        b.write(99, 8);
        b.write(99, 8);
      });
      reject((b) {
        b.write(3, 2); // extended rectangle that fits the medium mode
        b.bit(true);
        b.write(39, 8);
        b.write(63, 8);
      });
    });

    test('a background other than profile white is an override', () {
      final expected = _Bits();
      _small.header(expected, background: _colorA);
      expected.end();
      _expectExact(
        _doc(_small, const <Im4Figure>[], background: _localA),
        expected,
      );
    });

    test('a transparent background is an override with no color', () {
      final expected = _Bits();
      _small.header(expected, transparent: true);
      expected.end();
      _expectExact(
        _doc(_small, const <Im4Figure>[], background: null),
        expected,
      );
    });

    test('the decoder registers white, the background, then black', () {
      final stream = _Bits();
      _small.header(stream, background: _colorA);
      stream.end();
      final document = _decode(stream);
      expect(document.palette, <int>[_white, _colorA, _black]);
      expect(document.backgroundColor, 1);
      expect(document.initialStyle, const Im4Style(strokeColor: 2));
    });

    test('every palette profile round-trips and writes its own code', () {
      for (final profile in PaletteProfile.values) {
        final canvas = _Canvas(16, 16, profile);
        final white = Im4Palette.whiteIndexFor(profile);
        final black = Im4Palette.blackIndexFor(profile);
        final document = Im4Document(
          width: 16,
          height: 16,
          paletteProfile: profile,
          palette: <int>[white, black],
          backgroundColor: 0,
          initialStyle: const Im4Style(strokeColor: 1),
          figures: const <Im4Figure>[],
        );
        final expected = _Bits();
        canvas.header(expected);
        expected.end();
        final encoded = _codec.encode(document);
        expect(encoded, equals(expected.finish()), reason: profile.name);
        final decoded = _codec.decode(encoded);
        expect(decoded.paletteProfile, profile);
        expect(decoded.palette, <int>[white, black], reason: profile.name);
      }
    });

    test('mode 2 is unsupported, not damage', () {
      final stream = _Bits();
      _small.header(stream, mode: 2);
      stream.end();
      expect(() => _decode(stream), _unsupported);
    });

    test('an extended header with mode 2 or 3 is unsupported, not damage', () {
      for (final mode in const <int>[2, 3]) {
        final stream = _Bits()
          ..write(3, 2)
          ..write(mode, 2)
          ..compact(0);
        _small.dimensions(stream);
        stream
          ..bit(false)
          ..end();
        expect(() => _decode(stream), _unsupported, reason: 'mode $mode');
      }
    });

    test(
      'an extended profile past the known ones is unsupported, not damage',
      () {
        final stream = _Bits()
          ..write(3, 2)
          ..write(0, 2)
          ..compact(PaletteProfile.values.length - 16);
        _small.dimensions(stream);
        stream
          ..bit(false)
          ..end();
        expect(() => _decode(stream), _unsupported);
      },
    );

    test('a mixed document without a raster layer is rejected', () {
      final stream = _Bits();
      _small.header(stream, mode: 1);
      stream.end();
      expect(() => _decode(stream), _damaged);
    });
  });

  group('style commands', () {
    test('one changed field costs a separate SET command', () {
      // SET_FILL is 8 bits, SET_STYLE with one field 15; the second dot sits
      // far enough from the first that no repeat form beats a full DOT.
      final document = _doc(_small, <Im4Figure>[
        _dot(2, 2),
        _dot(
          14,
          13,
          style: const Im4Style(fillColor: _localA, strokeColor: _localBlack),
        ),
      ]);
      final expected = _Bits();
      _small.header(expected);
      expected.write(_opDot, 4);
      _small.point(expected, 2, 2);
      expected.write(_opSetFill, 4);
      _small.color(expected, _colorA);
      expected.write(_opDot, 4);
      _small.point(expected, 14, 13);
      expected.end();
      _expectExact(document, expected);
    });

    test('three changed fields cost one SET_STYLE', () {
      // 24 bits as three commands, 23 as one.
      final document = _doc(_small, <Im4Figure>[
        _dot(2, 2),
        _dot(
          14,
          13,
          style: const Im4Style(
            fillColor: _localA,
            strokeColor: _localB,
            strokeWidth: 2,
          ),
        ),
      ]);
      final expected = _Bits();
      _small.header(expected);
      expected.write(_opDot, 4);
      _small.point(expected, 2, 2);
      _ext(expected, _extSetStyle);
      expected.write(0x07, 3);
      _small.color(expected, _colorA);
      _small.color(expected, _colorB);
      _small.scalar(expected, 2);
      expected.write(_opDot, 4);
      _small.point(expected, 14, 13);
      expected.end();
      _expectExact(document, expected);
    });

    test('the decoder applies SET_FILL, SET_STROKE and SET_STROKE_WIDTH', () {
      final stream = _Bits();
      _small.header(stream);
      stream.write(_opSetFill, 4);
      _small.color(stream, _colorA);
      stream.write(_opSetStroke, 4);
      _small.color(stream, _colorB);
      stream.write(_opSetStrokeWidth, 4);
      _small.scalar(stream, 5);
      stream.write(_opDot, 4);
      _small.point(stream, 3, 4);
      stream.end();
      final document = _decode(stream);
      expect(_documentText(document), <String>[
        'dot (3,4) fill=$_colorA stroke=$_colorB width=5',
      ]);
    });

    test('a cleared stroke leaves a line with no outline', () {
      final stream = _Bits();
      _small.header(stream);
      stream.write(_opSetStroke, 4);
      _small.color(stream, null);
      stream.write(_opLine, 4);
      _small.point(stream, 1, 1);
      _small.point(stream, 5, 6);
      stream.end();
      expect(_documentText(_decode(stream)), <String>[
        'line (1,1) (5,6) fill=- stroke=- width=1',
      ]);
    });

    test('SET_STYLE with an empty mask is rejected', () {
      final stream = _Bits();
      _small.header(stream);
      _ext(stream, _extSetStyle);
      stream.write(0, 3);
      stream.end();
      expect(() => _decode(stream), _damaged);
    });

    test('a stroke width above the canvas is rejected', () {
      // 20x10: scalarBits is 5, so the field reaches 32 while the limit is 20.
      const canvas = _Canvas(20, 10);
      final stream = _Bits();
      canvas.header(stream);
      stream.write(_opSetStrokeWidth, 4);
      canvas.scalar(stream, 25);
      stream.write(_opDot, 4);
      canvas.point(stream, 1, 1);
      stream.end();
      expect(() => _decode(stream), _damaged);
    });
  });

  group('figures', () {
    test('DOT', () {
      final expected = _Bits();
      _small.header(expected);
      expected.write(_opDot, 4);
      _small.point(expected, 3, 4);
      expected.end();
      _expectExact(_doc(_small, <Im4Figure>[_dot(3, 4)]), expected);
    });

    test('LINE', () {
      // Deltas (6, 7) need 4-bit fields, so LINE_DELTA costs 28 bits to the
      // full form's 24; not axis-aligned, so no axis form is offered.
      final expected = _Bits();
      _small.header(expected);
      expected.write(_opLine, 4);
      _small.point(expected, 1, 2);
      _small.point(expected, 7, 9);
      expected.end();
      _expectExact(_doc(_small, <Im4Figure>[_line(1, 2, 7, 9)]), expected);
    });

    test('RECT with a free third corner', () {
      // A delta of 5 forces 4-bit deltas: AREA_DELTA 37 bits, RECT 34.
      final rect = Im4Rect(
        first: const Im4Point(2, 2),
        second: const Im4Point(9, 7),
        third: const Im4Point(8, 3),
        style: _ink,
      );
      final expected = _Bits();
      _small.header(expected);
      expected.write(_opRect, 4);
      _small.point(expected, 2, 2);
      _small.point(expected, 9, 7);
      _small.point(expected, 8, 3);
      expected.end();
      _expectExact(_doc(_small, <Im4Figure>[rect]), expected);
    });

    test('ELLIPSE with a free third point', () {
      final ellipse = Im4Ellipse(
        first: const Im4Point(2, 2),
        second: const Im4Point(9, 7),
        third: const Im4Point(8, 3),
        style: _ink,
      );
      final expected = _Bits();
      _small.header(expected);
      expected.write(_opEllipse, 4);
      _small.point(expected, 2, 2);
      _small.point(expected, 9, 7);
      _small.point(expected, 8, 3);
      expected.end();
      _expectExact(_doc(_small, <Im4Figure>[ellipse]), expected);
    });

    test('RECT_AXIS_ALIGNED, both corner choices', () {
      for (final swapped in const <bool>[false, true]) {
        final third = swapped ? const Im4Point(9, 2) : const Im4Point(2, 7);
        final rect = Im4Rect(
          first: const Im4Point(2, 2),
          second: const Im4Point(9, 7),
          third: third,
          style: _ink,
        );
        final expected = _Bits();
        _small.header(expected);
        expected.write(_opRectAxisAligned, 4);
        expected.bit(swapped);
        _small.point(expected, 2, 2);
        _small.point(expected, 9, 7);
        expected.end();
        _expectExact(_doc(_small, <Im4Figure>[rect]), expected);
      }
    });

    test('ELLIPSE_AXIS_ALIGNED', () {
      final ellipse = Im4Ellipse(
        first: const Im4Point(2, 2),
        second: const Im4Point(9, 7),
        third: const Im4Point(2, 7),
        style: _ink,
      );
      final expected = _Bits();
      _small.header(expected);
      expected.write(_opEllipseAxisAligned, 4);
      expected.bit(false);
      _small.point(expected, 2, 2);
      _small.point(expected, 9, 7);
      expected.end();
      _expectExact(_doc(_small, <Im4Figure>[ellipse]), expected);
    });

    test('WAVE, open with a positive depth and closed with a negative one', () {
      // Deltas (8, 4) need 5-bit fields: WAVE_DELTA 36 bits, WAVE 30.
      for (final (depth, closed) in const <(int, bool)>[
        (3, false),
        (-2, true),
      ]) {
        final wave = Im4Wave(
          start: const Im4Point(2, 2),
          end: const Im4Point(10, 6),
          depth: depth,
          closed: closed,
          style: _ink,
        );
        final expected = _Bits();
        _small.header(expected);
        expected.write(_opWave, 4);
        expected.bit(closed);
        _small.point(expected, 2, 2);
        _small.point(expected, 10, 6);
        expected.bit(depth < 0);
        _small.scalar(expected, depth.abs());
        expected.end();
        _expectExact(_doc(_small, <Im4Figure>[wave]), expected);
      }
    });

    test('duplicate area control points are rejected', () {
      final stream = _Bits();
      _small.header(stream);
      stream.write(_opRect, 4);
      _small.point(stream, 2, 2);
      _small.point(stream, 2, 2);
      _small.point(stream, 5, 5);
      stream.end();
      expect(() => _decode(stream), _damaged);
    });

    test('a dot without a stroke color is rejected', () {
      final stream = _Bits();
      _small.header(stream);
      stream.write(_opSetStroke, 4);
      _small.color(stream, null);
      stream.write(_opDot, 4);
      _small.point(stream, 2, 2);
      stream.end();
      expect(() => _decode(stream), _damaged);
    });

    test('a wave depth above the canvas is rejected', () {
      const canvas = _Canvas(20, 10);
      final stream = _Bits();
      canvas.header(stream);
      stream.write(_opWave, 4);
      stream.bit(false);
      canvas.point(stream, 1, 1);
      canvas.point(stream, 9, 3);
      stream.bit(false);
      canvas.scalar(stream, 25);
      stream.end();
      expect(() => _decode(stream), _damaged);
    });

    test('the encoder refuses a wave of depth zero', () {
      final wave = Im4Wave(
        start: const Im4Point(2, 2),
        end: const Im4Point(10, 6),
        depth: 0,
        closed: false,
        style: _ink,
      );
      expect(() => _codec.encode(_doc(_small, <Im4Figure>[wave])), _badInput);
    });
  });

  group('alternate figure forms', () {
    test('LINE_DELTA', () {
      final stream = _Bits();
      _small.header(stream);
      _ext(stream, _extLineDelta);
      stream.write(0, 2); // 3-bit deltas
      _small.point(stream, 2, 2);
      stream.zz(3, 3);
      stream.zz(-2, 3);
      stream.end();
      expect(_documentText(_decode(stream)), <String>[
        'line (2,2) (5,0) fill=- stroke=$_black width=1',
      ]);
    });

    test('LINE_DELTA wins on a large canvas', () {
      // 16-bit points: LINE 36 bits, LINE_DELTA with 3-bit deltas 32.
      final expected = _Bits();
      _large.header(expected);
      _ext(expected, _extLineDelta);
      expected.write(0, 2);
      _large.point(expected, 10, 10);
      expected.zz(3, 3);
      expected.zz(2, 3);
      expected.end();
      _expectExact(_doc(_large, <Im4Figure>[_line(10, 10, 13, 12)]), expected);
    });

    test('LINE_AXIS_ABSOLUTE, vertical and horizontal', () {
      final vertical = _Bits();
      _small.header(vertical);
      _ext(vertical, _extLineAxisAbsolute);
      vertical.bit(true);
      _small.x(vertical, 2);
      _small.y(vertical, 1);
      _small.y(vertical, 9);
      vertical.end();
      expect(_documentText(_decode(vertical)), <String>[
        'line (2,1) (2,9) fill=- stroke=$_black width=1',
      ]);

      final horizontal = _Bits();
      _small.header(horizontal);
      _ext(horizontal, _extLineAxisAbsolute);
      horizontal.bit(false);
      _small.y(horizontal, 3);
      _small.x(horizontal, 1);
      _small.x(horizontal, 9);
      horizontal.end();
      expect(_documentText(_decode(horizontal)), <String>[
        'line (1,3) (9,3) fill=- stroke=$_black width=1',
      ]);
    });

    test('LINE_AXIS_DELTA', () {
      final stream = _Bits();
      _small.header(stream);
      _ext(stream, _extLineAxisDelta);
      stream.bit(true); // vertical
      stream.write(1, 2); // 4-bit delta
      _small.point(stream, 2, 1);
      stream.zz(6, 4);
      stream.end();
      expect(_documentText(_decode(stream)), <String>[
        'line (2,1) (2,7) fill=- stroke=$_black width=1',
      ]);
    });

    test('AREA_DELTA, rectangle and ellipse', () {
      for (final ellipse in const <bool>[false, true]) {
        final stream = _Bits();
        _small.header(stream);
        _ext(stream, _extAreaDelta);
        stream.bit(ellipse);
        stream.write(0, 2);
        _small.point(stream, 2, 2);
        stream.zz(3, 3);
        stream.zz(0, 3);
        stream.zz(0, 3);
        stream.zz(3, 3);
        stream.end();
        expect(_documentText(_decode(stream)), <String>[
          '${ellipse ? 'ellipse' : 'rect'} (2,2) (5,2) (5,5) '
              'fill=- stroke=$_black width=1',
        ]);
      }
    });

    test('AREA_DELTA wins for a small rectangle', () {
      // AREA_DELTA with 3-bit deltas is 33 bits, the three-point RECT 34.
      final rect = Im4Rect(
        first: const Im4Point(2, 2),
        second: const Im4Point(5, 4),
        third: const Im4Point(4, 1),
        style: _ink,
      );
      final expected = _Bits();
      _small.header(expected);
      _ext(expected, _extAreaDelta);
      expected.bit(false);
      expected.write(0, 2);
      _small.point(expected, 2, 2);
      expected.zz(3, 3);
      expected.zz(2, 3);
      expected.zz(-1, 3);
      expected.zz(-3, 3);
      expected.end();
      _expectExact(_doc(_small, <Im4Figure>[rect]), expected);
    });

    test('WAVE_DELTA', () {
      final stream = _Bits();
      _small.header(stream);
      _ext(stream, _extWaveDelta);
      stream.bit(true); // closed
      stream.bit(true); // negative
      _small.scalar(stream, 3);
      stream.write(0, 2);
      _small.point(stream, 2, 2);
      stream.zz(3, 3);
      stream.zz(1, 3);
      stream.end();
      expect(_documentText(_decode(stream)), <String>[
        'wave closed (2,2) (5,3) depth=-3 fill=- stroke=$_black width=1',
      ]);
    });

    test('ELLIPSE_DEPTH', () {
      // Axis (2,4)-(10,4): the normal is (0, 1), so depth 3 puts the third
      // point at (6, 7). 33 bits against 34 for the three-point form.
      final ellipse = Im4Ellipse(
        first: const Im4Point(2, 4),
        second: const Im4Point(10, 4),
        third: const Im4Point(6, 7),
        style: _ink,
      );
      final expected = _Bits();
      _small.header(expected);
      _ext(expected, _extEllipseDepth);
      _small.point(expected, 2, 4);
      _small.point(expected, 10, 4);
      expected.bit(false);
      _small.scalar(expected, 3);
      expected.end();
      _expectExact(_doc(_small, <Im4Figure>[ellipse]), expected);
    });

    test('ELLIPSE_DEPTH on the other side of the axis', () {
      final stream = _Bits();
      _small.header(stream);
      _ext(stream, _extEllipseDepth);
      _small.point(stream, 2, 4);
      _small.point(stream, 10, 4);
      stream.bit(true);
      _small.scalar(stream, 2);
      stream.end();
      expect(_documentText(_decode(stream)), <String>[
        'ellipse (2,4) (10,4) (6,2) fill=- stroke=$_black width=1',
      ]);
    });

    test('an ellipse depth off the integer grid is rejected', () {
      // Axis (0,0)-(3,0) has its midpoint at x = 1.5.
      final stream = _Bits();
      _small.header(stream);
      _ext(stream, _extEllipseDepth);
      _small.point(stream, 0, 0);
      _small.point(stream, 3, 0);
      stream.bit(false);
      _small.scalar(stream, 1);
      stream.end();
      expect(() => _decode(stream), _damaged);
    });

    test('DOT_RUN with deltas', () {
      // Three diagonal dots: 36 bits as a run, 38 as a dot and two repeats.
      final document = _doc(_small, <Im4Figure>[
        _dot(2, 2),
        _dot(3, 3),
        _dot(4, 4),
      ]);
      final expected = _Bits();
      _small.header(expected);
      _ext(expected, _extDotRun);
      expected.bit(true);
      expected.write(0, 2);
      expected.compact(1);
      _small.point(expected, 2, 2);
      expected.zz(1, 3);
      expected.zz(1, 3);
      expected.zz(1, 3);
      expected.zz(1, 3);
      expected.end();
      _expectExact(document, expected);
    });

    test('DOT_RUN with absolute points', () {
      // Four dots whose steps need 5-bit deltas: 54 bits as a delta run, 56
      // as four plain dots (a repeat costs 16 there), 52 absolute. Three dots
      // would tie the run with three plain dots, and a tie keeps the dots.
      final document = _doc(_small, <Im4Figure>[
        _dot(2, 2),
        _dot(12, 3),
        _dot(3, 12),
        _dot(13, 13),
      ]);
      final expected = _Bits();
      _small.header(expected);
      _ext(expected, _extDotRun);
      expected.bit(false);
      expected.compact(2);
      _small.point(expected, 2, 2);
      _small.point(expected, 12, 3);
      _small.point(expected, 3, 12);
      _small.point(expected, 13, 13);
      expected.end();
      _expectExact(document, expected);
    });

    test('a coordinate rebuilt from a delta must stay in range', () {
      final stream = _Bits();
      _small.header(stream);
      _ext(stream, _extLineDelta);
      stream.write(0, 2);
      _small.point(stream, 15, 15);
      stream.zz(3, 3); // 18 is past the margin of 2
      stream.zz(0, 3);
      stream.end();
      expect(() => _decode(stream), _damaged);
    });
  });

  group('paths', () {
    test('PATH_ABSOLUTE', () {
      final stream = _Bits();
      _small.header(stream);
      stream.write(_opPathAbsolute, 4);
      stream.bit(true);
      stream.compact(1); // four points, minimum three when closed
      _small.point(stream, 1, 1);
      _small.point(stream, 6, 1);
      _small.point(stream, 6, 6);
      _small.point(stream, 1, 6);
      stream.end();
      expect(_documentText(_decode(stream)), <String>[
        'path closed (1,1) (6,1) (6,6) (1,6) fill=- stroke=$_black width=1',
      ]);
    });

    test('PATH_DELTA with the per-component escape', () {
      final stream = _Bits();
      _small.header(stream);
      stream.write(_opPathDelta, 4);
      stream.bit(false);
      stream.write(0, 2);
      stream.compact(1); // three points
      _small.point(stream, 1, 1);
      stream.bit(false);
      stream.zz(1, 3);
      stream.bit(false);
      stream.zz(1, 3);
      stream.bit(true); // a jump of 10 does not fit: absolute x
      _small.x(stream, 12);
      stream.bit(false);
      stream.zz(0, 3);
      stream.end();
      expect(_documentText(_decode(stream)), <String>[
        'path open (1,1) (2,2) (12,2) fill=- stroke=$_black width=1',
      ]);
    });

    test('PATH_ORTHOGONAL', () {
      // An L on the small canvas: 32 bits orthogonal, 36 delta, 38 absolute.
      final expected = _Bits();
      _small.header(expected);
      _ext(expected, _extPathOrthogonal);
      expected.bit(false);
      expected.write(0, 2);
      expected.compact(1);
      _small.point(expected, 1, 1);
      expected.bit(false); // horizontal
      expected.zz(3, 3);
      expected.bit(true); // vertical
      expected.zz(3, 3);
      expected.end();
      _expectExact(
        _doc(_small, <Im4Figure>[
          _path(const <(int, int)>[(1, 1), (4, 1), (4, 4)]),
        ]),
        expected,
      );
    });

    test('PATH_ORTHOGONAL closed', () {
      final stream = _Bits();
      _small.header(stream);
      _ext(stream, _extPathOrthogonal);
      stream.bit(true);
      stream.write(0, 2);
      stream.compact(1); // four points
      _small.point(stream, 1, 1);
      stream.bit(false);
      stream.zz(3, 3);
      stream.bit(true);
      stream.zz(3, 3);
      stream.bit(false);
      stream.zz(-3, 3);
      stream.end();
      expect(_documentText(_decode(stream)), <String>[
        'path closed (1,1) (4,1) (4,4) (1,4) fill=- stroke=$_black width=1',
      ]);
    });

    test('PATH_BOUNDS', () {
      final stream = _Bits();
      _small.header(stream);
      _ext(stream, _extPathBounds);
      stream.bit(true);
      stream.compact(1); // four points
      _small.point(stream, 3, 3); // origin
      stream.write(4, _small.xBits); // bounds width 5: local x in 3 bits
      stream.write(2, _small.yBits); // bounds height 3: local y in 2 bits
      for (final (x, y) in const <(int, int)>[(0, 0), (4, 0), (4, 2), (0, 2)]) {
        stream.write(x, 3);
        stream.write(y, 2);
      }
      stream.end();
      expect(_documentText(_decode(stream)), <String>[
        'path closed (3,3) (7,3) (7,5) (3,5) fill=- stroke=$_black width=1',
      ]);
    });

    test('PATH_BOUNDS_DELTA', () {
      final stream = _Bits();
      _small.header(stream);
      _ext(stream, _extPathBoundsDelta);
      stream.bit(false);
      stream.write(1, 2); // 4-bit deltas: a step of 4 needs them
      stream.compact(1); // three points
      _small.point(stream, 3, 3);
      stream.write(4, _small.xBits);
      stream.write(2, _small.yBits);
      stream.write(0, 3);
      stream.write(0, 2);
      stream.zz(4, 4);
      stream.zz(0, 4);
      stream.zz(0, 4);
      stream.zz(2, 4);
      stream.end();
      expect(_documentText(_decode(stream)), <String>[
        'path open (3,3) (7,3) (7,5) fill=- stroke=$_black width=1',
      ]);
    });

    test('a bounds box past the coordinate range is rejected', () {
      final stream = _Bits();
      _small.header(stream);
      _ext(stream, _extPathBounds);
      stream.bit(false);
      stream.compact(0);
      _small.point(stream, 14, 14);
      stream.write(7, _small.xBits); // 14 + 7 = 21, past the margin
      stream.write(1, _small.yBits);
      stream.write(0, 3);
      stream.write(0, 1);
      stream.write(1, 3);
      stream.write(1, 1);
      stream.end();
      expect(() => _decode(stream), _damaged);
    });

    test('a local offset outside the bounds box is rejected', () {
      final stream = _Bits();
      _small.header(stream);
      _ext(stream, _extPathBounds);
      stream.bit(false);
      stream.compact(0);
      _small.point(stream, 3, 3);
      stream.write(4, _small.xBits); // width 5, local x in 3 bits
      stream.write(0, _small.yBits); // height 1, local y in 1 bit
      stream.write(0, 3);
      stream.write(0, 1);
      stream.write(5, 3); // 5 is not below the width
      stream.write(0, 1);
      stream.end();
      expect(() => _decode(stream), _damaged);
    });

    test('bitCompactUint reaches every form through the point count', () {
      // n - min of 4 (10 + 4 bits), 20 (110 + 8 bits) and 276 (111 + varuint).
      for (final extra in const <int>[4, 20, 276]) {
        final count = extra + 2;
        final stream = _Bits();
        _small.header(stream);
        stream.write(_opPathAbsolute, 4);
        stream.bit(false);
        stream.compact(extra);
        for (var i = 0; i < count; i++) {
          _small.point(stream, i % 16, (i ~/ 16) % 16);
        }
        stream.end();
        final path = _decode(stream).figures.single as Im4Path;
        expect(path.points.length, count, reason: '$extra');
      }
    });

    test('non-canonical bitCompactUint and bitVarUint7 are rejected', () {
      void reject(void Function(_Bits b) count) {
        final stream = _Bits();
        _small.header(stream);
        stream.write(_opPathAbsolute, 4);
        stream.bit(false);
        count(stream);
        stream.end();
        expect(() => _decode(stream), _damaged);
      }

      reject((b) {
        b.write(7, 3); // 111 form for a value the 8-bit form holds
        b.varUint7(275);
      });
      reject((b) {
        b.write(7, 3); // a leading zero group
        b.bytes(const <int>[0x80, 0x00]);
      });
      reject((b) {
        b.write(7, 3); // a sixth byte
        b.bytes(const <int>[0x80, 0x80, 0x80, 0x80, 0x80, 0x01]);
      });
    });

    test('a point count the stream cannot hold is rejected', () {
      final stream = _Bits();
      _small.header(stream);
      stream.write(_opPathAbsolute, 4);
      stream.bit(false);
      stream.compact(300);
      _small.point(stream, 1, 1);
      stream.end();
      expect(() => _decode(stream), _damaged);
    });

    test('the encoder refuses paths with too few points', () {
      expect(
        () => _codec.encode(
          _doc(_small, <Im4Figure>[
            _path(const <(int, int)>[(1, 1)]),
          ]),
        ),
        _badInput,
      );
      expect(
        () => _codec.encode(
          _doc(_small, <Im4Figure>[
            _path(const <(int, int)>[(1, 1), (4, 4)], closed: true),
          ]),
        ),
        _badInput,
      );
    });
  });

  group('repeats', () {
    test('REPEAT_SHORT follows a dot', () {
      // Two dots one cell apart: 26 bits as DOT + REPEAT_SHORT, 30 as a run.
      final expected = _Bits();
      _small.header(expected);
      expected.write(_opDot, 4);
      _small.point(expected, 2, 2);
      expected.write(_opRepeatShort, 4);
      expected.write(0, 2);
      expected.zz(1, 3);
      expected.zz(0, 3);
      expected.end();
      _expectExact(_doc(_small, <Im4Figure>[_dot(2, 2), _dot(3, 2)]), expected);
    });

    test('REPEAT_LAST carries an offset too wide for the short form', () {
      // The L path costs 40 bits orthogonal; a shift of 40 cells does not fit
      // six bits, so the repeat is REPEAT_LAST at 22 bits.
      final expected = _Bits();
      _large.header(expected);
      _ext(expected, _extPathOrthogonal);
      expected.bit(false);
      expected.write(1, 2); // 4-bit deltas
      expected.compact(1);
      _large.point(expected, 0, 0);
      expected.bit(false);
      expected.zz(5, 4);
      expected.bit(true);
      expected.zz(5, 4);
      expected.write(_opRepeatLast, 4);
      expected.zz(40, _large.xBits + 1);
      expected.zz(0, _large.yBits + 1);
      expected.end();
      _expectExact(
        _doc(_large, <Im4Figure>[
          _path(const <(int, int)>[(0, 0), (5, 0), (5, 5)]),
          _path(const <(int, int)>[(40, 0), (45, 0), (45, 5)]),
        ]),
        expected,
      );
    });

    test('REPEAT_LAST decodes against the last figure', () {
      final stream = _Bits();
      _small.header(stream);
      stream.write(_opDot, 4);
      _small.point(stream, 2, 2);
      stream.write(_opRepeatLast, 4);
      stream.zz(3, _small.xBits + 1);
      stream.zz(-1, _small.yBits + 1);
      stream.end();
      expect(_documentText(_decode(stream)), <String>[
        'dot (2,2) fill=- stroke=$_black width=1',
        'dot (5,1) fill=- stroke=$_black width=1',
      ]);
    });

    test('REPEAT_BACK reaches past an intervening figure', () {
      // Path, dot, the path shifted by (1,1): the repeat two places back costs
      // 20 bits against 32 for the path itself.
      final expected = _Bits();
      _small.header(expected);
      _ext(expected, _extPathOrthogonal);
      expected.bit(false);
      expected.write(0, 2);
      expected.compact(1);
      _small.point(expected, 1, 1);
      expected.bit(false);
      expected.zz(3, 3);
      expected.bit(true);
      expected.zz(3, 3);
      expected.write(_opDot, 4);
      _small.point(expected, 10, 10);
      _ext(expected, _extRepeatBack);
      expected.write(1, 3); // distance 2
      expected.bit(true);
      expected.write(0, 2);
      expected.zz(1, 3);
      expected.zz(1, 3);
      expected.end();
      _expectExact(
        _doc(_small, <Im4Figure>[
          _path(const <(int, int)>[(1, 1), (4, 1), (4, 4)]),
          _dot(10, 10),
          _path(const <(int, int)>[(2, 2), (5, 2), (5, 5)]),
        ]),
        expected,
      );
    });

    test('REPEAT_BACK with a full-width offset', () {
      final stream = _Bits();
      _small.header(stream);
      stream.write(_opDot, 4);
      _small.point(stream, 2, 2);
      stream.write(_opDot, 4);
      _small.point(stream, 9, 9);
      _ext(stream, _extRepeatBack);
      stream.write(1, 3);
      stream.bit(false);
      stream.zz(1, _small.xBits + 1);
      stream.zz(1, _small.yBits + 1);
      stream.end();
      expect(
        _documentText(_decode(stream)).last,
        'dot (3,3) fill=- stroke=$_black width=1',
      );
    });

    test('a repeated figure takes the current style', () {
      final stream = _Bits();
      _small.header(stream);
      stream.write(_opDot, 4);
      _small.point(stream, 2, 2);
      stream.write(_opSetStroke, 4);
      _small.color(stream, _colorA);
      stream.write(_opRepeatShort, 4);
      stream.write(0, 2);
      stream.zz(1, 3);
      stream.zz(1, 3);
      stream.end();
      expect(_documentText(_decode(stream)), <String>[
        'dot (2,2) fill=- stroke=$_black width=1',
        'dot (3,3) fill=- stroke=$_colorA width=1',
      ]);
    });

    test('REPEAT_COLOR_RUN over strokes', () {
      // A line and three copies stepping by (1,1) in three stroke colors: the
      // run costs 30 bits, three SET_STROKE + REPEAT_SHORT pairs 52.
      Im4Style stroke(int local) => Im4Style(strokeColor: local);
      final document = _doc(_small, <Im4Figure>[
        _line(1, 1, 6, 4),
        _line(2, 2, 7, 5, style: stroke(_localA)),
        _line(3, 3, 8, 6, style: stroke(_localB)),
        _line(4, 4, 9, 7, style: stroke(_localC)),
      ]);
      final expected = _Bits();
      _small.header(expected);
      expected.write(_opLine, 4);
      _small.point(expected, 1, 1);
      _small.point(expected, 6, 4);
      expected.write(_opSetStroke, 4);
      _small.color(expected, _colorA);
      _ext(expected, _extRepeatColorRun);
      expected.bit(true); // stroke run
      expected.bit(true); // short offset
      expected.write(0, 2);
      expected.zz(1, 3);
      expected.zz(1, 3);
      expected.compact(1); // three repeats
      expected.bit(true); // colors follow for the second and third
      _small.color(expected, _colorB);
      _small.color(expected, _colorC);
      expected.end();
      _expectExact(document, expected);
    });

    test(
      'REPEAT_COLOR_RUN over fills, and what it leaves as current style',
      () {
        final stream = _Bits();
        _small.header(stream);
        stream.write(_opLine, 4);
        _small.point(stream, 1, 1);
        _small.point(stream, 4, 1);
        _ext(stream, _extRepeatColorRun);
        stream.bit(false); // fill run
        stream.bit(false); // full-width offset
        stream.zz(0, _small.xBits + 1);
        stream.zz(2, _small.yBits + 1);
        stream.compact(0); // two repeats
        stream.bit(true);
        _small.color(stream, _colorC); // the second repeat only
        stream.write(_opDot, 4);
        _small.point(stream, 9, 9);
        stream.end();
        expect(_documentText(_decode(stream)), <String>[
          'line (1,1) (4,1) fill=- stroke=$_black width=1',
          'line (1,3) (4,3) fill=- stroke=$_black width=1',
          'line (1,5) (4,5) fill=$_colorC stroke=$_black width=1',
          'dot (9,9) fill=$_colorC stroke=$_black width=1',
        ]);
      },
    );

    test('REPEAT_COLOR_RUN without color changes', () {
      final stream = _Bits();
      _small.header(stream);
      stream.write(_opDot, 4);
      _small.point(stream, 1, 1);
      _ext(stream, _extRepeatColorRun);
      stream.bit(true);
      stream.bit(true);
      stream.write(0, 2);
      stream.zz(2, 3);
      stream.zz(0, 3);
      stream.compact(1);
      stream.bit(false);
      stream.end();
      expect(_documentText(_decode(stream)), <String>[
        'dot (1,1) fill=- stroke=$_black width=1',
        'dot (3,1) fill=- stroke=$_black width=1',
        'dot (5,1) fill=- stroke=$_black width=1',
        'dot (7,1) fill=- stroke=$_black width=1',
      ]);
    });

    test('a repeat with nothing to repeat is rejected', () {
      final last = _Bits();
      _small.header(last);
      last.write(_opRepeatLast, 4);
      last.zz(1, _small.xBits + 1);
      last.zz(1, _small.yBits + 1);
      last.end();
      expect(() => _decode(last), _damaged);

      final run = _Bits();
      _small.header(run);
      _ext(run, _extRepeatColorRun);
      run.bit(true);
      run.bit(true);
      run.write(0, 2);
      run.zz(1, 3);
      run.zz(1, 3);
      run.compact(0);
      run.bit(false);
      run.end();
      expect(() => _decode(run), _damaged);
    });

    test('REPEAT_BACK needs a distance of at least 2 within the history', () {
      void reject(int distanceMinus1, int dots) {
        final stream = _Bits();
        _small.header(stream);
        for (var i = 0; i < dots; i++) {
          stream.write(_opDot, 4);
          _small.point(stream, 2 + i, 2);
        }
        _ext(stream, _extRepeatBack);
        stream.write(distanceMinus1, 3);
        stream.bit(true);
        stream.write(0, 2);
        stream.zz(1, 3);
        stream.zz(1, 3);
        stream.end();
        expect(() => _decode(stream), _damaged);
      }

      reject(0, 2); // distance 1 is REPEAT_LAST's job
      reject(2, 2); // distance 3 with two figures behind
    });

    test('a repeat that leaves the coordinate range is rejected', () {
      final stream = _Bits();
      _small.header(stream);
      stream.write(_opDot, 4);
      _small.point(stream, 15, 15);
      stream.write(_opRepeatShort, 4);
      stream.write(0, 2);
      stream.zz(3, 3);
      stream.zz(3, 3);
      stream.end();
      expect(() => _decode(stream), _damaged);
    });
  });

  group('limits', () {
    /// Repeats the last figure [count] times in place.
    void repeat(_Bits b, int count) {
      _ext(b, _extRepeatColorRun);
      b.bit(true);
      b.bit(true); // short offset
      b.write(0, 2);
      b.zz(0, 3);
      b.zz(0, 3);
      b.compact(count - 2);
      b.bit(false);
    }

    void dot(_Bits b) {
      b.write(_opDot, 4);
      _small.point(b, 2, 2);
    }

    void group(_Bits b, int count) {
      _ext(b, _extGroup);
      b.compact(count - 1);
    }

    _Bits stream(void Function(_Bits b) write, {int mode = 0}) {
      final b = _Bits();
      _small.header(b, mode: mode);
      write(b);
      b.end();
      return b;
    }

    test('4096 figures decode, one more is rejected', () {
      _Bits dots(int count) => stream((b) {
        dot(b);
        repeat(b, count - 1);
      });
      expect(_decode(dots(4096)).figures, hasLength(4096));
      expect(() => _decode(dots(4097)), _damaged);
    });

    test('a repeated group counts itself and its figures each time', () {
      // 63 dots and their group are 64 figures, so 64 groups are 4096.
      _Bits groups(int count) => stream((b) {
        group(b, 63);
        dot(b);
        repeat(b, 62);
        repeat(b, count - 1);
      });
      expect(_decode(groups(64)).figures, hasLength(64));
      expect(() => _decode(groups(65)), _damaged);
    });

    test('16384 path points decode, one more path is rejected', () {
      _Bits paths(int count) => stream((b) {
        b.write(_opPathAbsolute, 4);
        b.bit(false);
        b.compact(6); // eight points
        for (var i = 0; i < 8; i++) {
          _small.point(b, i, i);
        }
        repeat(b, count - 1);
      });
      expect(_decode(paths(2048)).figures, hasLength(2048));
      expect(() => _decode(paths(2049)), _damaged);
    });

    test('16384 bytes of text decode, one more figure is rejected', () {
      final text = Im4TxtCodec.encode('жжжж'); // eight UTF-8 bytes
      _Bits texts(int count) => stream((b) {
        _ext(b, _extEscape);
        b.write(_ext2Text, 4);
        _small.point(b, 1, 1);
        b.write(0, 3); // default width, alignment and size
        b.compact(text.bitLength);
        b.im4txt(text.data, text.bitLength);
        repeat(b, count - 1);
      });
      expect(_decode(texts(2048)).figures, hasLength(2048));
      expect(() => _decode(texts(2049)), _damaged);
    });

    test('four full raster layers decode, a fifth is rejected', () {
      _Bits layers(int count) => stream(mode: 1, (b) {
        for (var i = 0; i < count; i++) {
          _ext(b, _extRasterLayer);
          _small.point(b, 0, 0);
          b.write(4, 4); // white background
          final body = _Bits()
            ..write(3, 2)
            ..bit(false)
            ..write(255, 8) // 256 x 256
            ..write(6 << 5, 8); // one solid color
          final bytes = body.finish();
          b.compact(bytes.length);
          b.bytes(bytes);
        }
      });
      expect(_decode(layers(4)).figures, hasLength(4));
      expect(() => _decode(layers(5)), _damaged);
    });

    test('groups nest 8 deep, a ninth is rejected', () {
      _Bits nested(int depth) => stream((b) {
        for (var i = 0; i < depth; i++) {
          group(b, 1);
        }
        dot(b);
      });
      expect(_decode(nested(8)).figures, hasLength(1));
      expect(() => _decode(nested(9)), _damaged);
    });

    test('groups side by side are not nested', () {
      final groups = stream((b) {
        for (var i = 0; i < 9; i++) {
          group(b, 1);
          dot(b);
        }
      });
      expect(_decode(groups).figures, hasLength(9));
    });

    test('a repeat of a repeat is rejected before it is copied', () {
      // Billions of dots in 24 bytes: without a limit this runs out of memory.
      final bomb = stream((b) {
        group(b, 65536);
        dot(b);
        repeat(b, 65535);
        repeat(b, 65536);
      });
      expect(() => _decode(bomb), _damaged);
    });

    test('the encoder refuses what a decoder would reject', () {
      Im4Figure nested(int depth) => depth == 0
          ? _dot(2, 2)
          : Im4Group(figures: <Im4Figure>[nested(depth - 1)]);
      final refused = throwsA(isA<Im4InvalidInputException>());
      final dots = List<Im4Figure>.filled(4097, _dot(2, 2));
      expect(() => _codec.encode(_doc(_small, dots)), refused);
      expect(() => _codec.encode(_doc(_small, [nested(9)])), refused);
      _expectRoundTrip(_doc(_small, [nested(8)]));
      // A hidden figure is not written, so it does not count.
      _expectRoundTrip(
        _doc(_small, [_dot(2, 2), nested(9).withVisibility(false)]),
      );
    });
  });

  group('groups', () {
    test('GROUP of two dots', () {
      // No style change ahead of the group, since its first figure already
      // has the current style; inside, the second dot is a REPEAT_SHORT.
      final expected = _Bits();
      _small.header(expected);
      _ext(expected, _extGroup);
      expected.compact(1);
      expected.write(_opDot, 4);
      _small.point(expected, 2, 2);
      expected.write(_opRepeatShort, 4);
      expected.write(0, 2);
      expected.zz(1, 3);
      expected.zz(0, 3);
      expected.end();
      _expectExact(
        _doc(_small, <Im4Figure>[
          Im4Group(figures: <Im4Figure>[_dot(2, 2), _dot(3, 2)]),
        ]),
        expected,
      );
    });

    test('a group takes the style of its first figure ahead of GROUP', () {
      final colored = Im4Style(strokeColor: _localA);
      final expected = _Bits();
      _small.header(expected);
      expected.write(_opSetStroke, 4);
      _small.color(expected, _colorA);
      _ext(expected, _extGroup);
      expected.compact(0);
      expected.write(_opDot, 4);
      _small.point(expected, 2, 2);
      // The figure after the group continues from the same style.
      expected.write(_opDot, 4);
      _small.point(expected, 12, 12);
      expected.end();
      _expectExact(
        _doc(_small, <Im4Figure>[
          Im4Group(figures: <Im4Figure>[_dot(2, 2, style: colored)]),
          _dot(12, 12, style: colored),
        ]),
        expected,
      );
    });

    test('nested style changes are discarded when the group ends', () {
      final stream = _Bits();
      _small.header(stream);
      stream.write(_opDot, 4);
      _small.point(stream, 2, 2);
      _ext(stream, _extGroup);
      stream.compact(0);
      stream.write(_opSetStroke, 4);
      _small.color(stream, _colorA);
      stream.write(_opDot, 4);
      _small.point(stream, 5, 5);
      stream.write(_opDot, 4);
      _small.point(stream, 9, 9);
      stream.end();
      expect(_documentText(_decode(stream)), <String>[
        'dot (2,2) fill=- stroke=$_black width=1',
        'group[dot (5,5) fill=- stroke=$_colorA width=1]',
        'dot (9,9) fill=- stroke=$_black width=1',
      ]);
    });

    test('groups nest, and a nested group counts as one figure', () {
      final stream = _Bits();
      _small.header(stream);
      _ext(stream, _extGroup);
      stream.compact(0); // one figure: the inner group
      _ext(stream, _extGroup);
      stream.compact(1); // two dots
      stream.write(_opDot, 4);
      _small.point(stream, 2, 2);
      stream.write(_opDot, 4);
      _small.point(stream, 9, 9);
      stream.end();
      expect(_documentText(_decode(stream)), <String>[
        'group[group[dot (2,2) fill=- stroke=$_black width=1; '
            'dot (9,9) fill=- stroke=$_black width=1]]',
      ]);
    });

    test('a nested history starts empty and a run counts every figure', () {
      final stream = _Bits();
      _small.header(stream);
      stream.write(_opDot, 4);
      _small.point(stream, 1, 1);
      _ext(stream, _extGroup);
      stream.compact(1); // two figures
      stream.write(_opDot, 4);
      _small.point(stream, 5, 5);
      stream.write(_opRepeatShort, 4); // repeats the nested dot, not (1,1)
      stream.write(0, 2);
      stream.zz(1, 3);
      stream.zz(1, 3);
      stream.end();
      expect(_documentText(_decode(stream)), <String>[
        'dot (1,1) fill=- stroke=$_black width=1',
        'group[dot (5,5) fill=- stroke=$_black width=1; '
            'dot (6,6) fill=- stroke=$_black width=1]',
      ]);
      _expectRoundTrip(
        _doc(_small, <Im4Figure>[
          Im4Group(
            figures: <Im4Figure>[
              Im4Group(figures: <Im4Figure>[_dot(2, 2), _dot(9, 9)]),
              _line(1, 1, 6, 4),
            ],
          ),
          _dot(14, 14),
        ]),
      );
    });

    test('END inside a group is rejected', () {
      final stream = _Bits();
      _small.header(stream);
      _ext(stream, _extGroup);
      stream.compact(0);
      stream.end();
      stream.end();
      expect(() => _decode(stream), _damaged);
    });

    test('a group yielding more figures than declared is rejected', () {
      final stream = _Bits();
      _small.header(stream);
      _ext(stream, _extGroup);
      stream.compact(0); // one figure declared
      _ext(stream, _extDotRun); // two produced at once
      stream.bit(false);
      stream.compact(0);
      _small.point(stream, 2, 2);
      _small.point(stream, 5, 5);
      stream.end();
      expect(() => _decode(stream), _damaged);
    });

    test('the encoder refuses an empty group', () {
      expect(
        () => _codec.encode(
          _doc(_small, <Im4Figure>[Im4Group(figures: const <Im4Figure>[])]),
        ),
        _badInput,
      );
    });
  });

  group('raster layers', () {
    final image = Im4RasterImage(
      width: 2,
      height: 2,
      paletteProfile: PaletteProfile.master8,
      pixels: const <int>[_white, _black, _black, _white],
      encodingVersion: Im4EncodingVersion.v3,
    );
    // The layer's v3 body without its packet nonce, as the encoder builds it.
    final v3Body = Im4RasterCodec()
        .encode(image, includePacketNonce: false)
        .body;

    Im4RasterLayer layer() => Im4RasterLayer(
      x: 1,
      y: 1,
      width: 2,
      height: 2,
      pixels: const <int>[_white, _black, _black, _white],
    );

    test('RASTER_LAYER in a mixed document', () {
      final expected = _Bits();
      _small.header(expected, mode: 1);
      _ext(expected, _extRasterLayer);
      _small.point(expected, 1, 1);
      expected.write(v3Body[0] >> 4, 4);
      expected.compact(v3Body.length - 1);
      expected.bytes(v3Body.sublist(1));
      expected.write(_opDot, 4);
      _small.point(expected, 10, 10);
      expected.end();
      final document = _doc(_small, <Im4Figure>[layer(), _dot(10, 10)]);
      _expectExact(document, expected);
      expect(_codec.decode(_codec.encode(document)).mode, Im4Mode.mixed);
    });

    test('a raster layer is not repeat history', () {
      // REPEAT_LAST right after the layer has no figure to repeat.
      final stream = _Bits();
      _small.header(stream, mode: 1);
      _ext(stream, _extRasterLayer);
      _small.point(stream, 1, 1);
      stream.write(v3Body[0] >> 4, 4);
      stream.compact(v3Body.length - 1);
      stream.bytes(v3Body.sublist(1));
      stream.write(_opRepeatLast, 4);
      stream.zz(1, _small.xBits + 1);
      stream.zz(1, _small.yBits + 1);
      stream.end();
      expect(() => _decode(stream), _damaged);
    });

    test('a raster layer in a vector document is rejected', () {
      final stream = _Bits();
      _small.header(stream);
      _ext(stream, _extRasterLayer);
      _small.point(stream, 1, 1);
      stream.write(v3Body[0] >> 4, 4);
      stream.compact(v3Body.length - 1);
      stream.bytes(v3Body.sublist(1));
      stream.end();
      expect(() => _decode(stream), _damaged);
    });

    test('a raster layer inside a group is rejected', () {
      final stream = _Bits();
      _small.header(stream, mode: 1);
      _ext(stream, _extGroup);
      stream.compact(0);
      _ext(stream, _extRasterLayer);
      _small.point(stream, 1, 1);
      stream.write(v3Body[0] >> 4, 4);
      stream.compact(v3Body.length - 1);
      stream.bytes(v3Body.sublist(1));
      stream.end();
      expect(() => _decode(stream), _damaged);
    });

    test('a raster payload shorter than two bytes is rejected', () {
      final stream = _Bits();
      _small.header(stream, mode: 1);
      _ext(stream, _extRasterLayer);
      _small.point(stream, 1, 1);
      stream.write(0, 4);
      stream.compact(1);
      stream.bytes(const <int>[0]);
      stream.end();
      expect(() => _decode(stream), _damaged);
    });

    test('the encoder refuses a raster layer inside a group', () {
      expect(
        () => _codec.encode(
          _doc(_small, <Im4Figure>[
            Im4Group(figures: <Im4Figure>[layer()]),
          ]),
        ),
        _badInput,
      );
    });

    test('the encoder refuses the reserved raster mode', () {
      expect(
        () => _codec.encode(
          _doc(_small, <Im4Figure>[layer()], mode: Im4Mode.raster),
        ),
        _badInput,
      );
    });
  });

  group('rgb4096 profile', () {
    const profile = PaletteProfile.rgb4096;
    final canvas = _Canvas(16, 16, profile);

    Im4Document document(List<int> palette, List<Im4Figure> figures) =>
        Im4Document(
          width: 16,
          height: 16,
          paletteProfile: profile,
          palette: palette,
          backgroundColor: 0,
          initialStyle: const Im4Style(strokeColor: 1),
          figures: figures,
        );

    test('entry 0xRGB is each 4-bit channel times 17', () {
      expect(Im4Palette.colorOfEntry(profile, 0x000).argb, 0xff000000);
      expect(Im4Palette.colorOfEntry(profile, 0xfff).argb, 0xffffffff);
      expect(Im4Palette.colorOfEntry(profile, 0x1a7).argb, 0xff11aa77);
      expect(Im4Palette.blackIndexFor(profile), 0x000);
      expect(Im4Palette.whiteIndexFor(profile), 0xfff);
    });

    test(
      'the header is mode 3, then the real mode, then the profile past 16',
      () {
        // mode 3 opens the extended header; compact 0 names profile 16.
        final expected = _Bits()
          ..write(3, 2)
          ..write(0, 2)
          ..compact(0);
        canvas.dimensions(expected);
        expected
          ..bit(false)
          ..end();
        _expectExact(
          document(const <int>[0xfff, 0x000], const <Im4Figure>[]),
          expected,
        );
      },
    );

    test('a figure keeps any 12-bit colour', () {
      final decoded = _codec.decode(
        _codec.encode(
          document(
            const <int>[0xfff, 0x000, 0x5ad],
            <Im4Figure>[
              const Im4Dot(
                point: Im4Point(3, 4),
                style: Im4Style(strokeColor: 2),
              ),
            ],
          ),
        ),
      );
      final dot = decoded.figures.single;
      final entry = decoded.palette[dot.style.strokeColor!];
      expect(Im4Palette.colorOfEntry(profile, entry).argb, 0xff55aadd);
    });

    test('a raster layer keeps 256 distinct colours exactly', () {
      final pixels = List<int>.generate(256, (i) => i * 16 + (i >> 4));
      final decoded = _codec.decode(
        _codec.encode(
          document(
            const <int>[0xfff, 0x000],
            <Im4Figure>[
              Im4RasterLayer(x: 0, y: 0, width: 16, height: 16, pixels: pixels),
            ],
          ),
          // The high level is slow with many colours, in every profile.
          compressionLevel: im4CompressionLevelNormal,
        ),
      );
      final layer = decoded.figures.single as Im4RasterLayer;
      expect(layer.pixels, pixels);
      expect(decoded.paletteProfile, profile);
    });

    test('a raster layer keeps a 12-bit transparent colour', () {
      final pixels = <int>[
        for (var i = 0; i < 64; i++) i.isEven ? 0x0f0 : 0x123 + i,
      ];
      final decoded = _codec.decode(
        _codec.encode(
          document(
            const <int>[0xfff, 0x000],
            <Im4Figure>[
              Im4RasterLayer(
                x: 2,
                y: 3,
                width: 8,
                height: 8,
                pixels: pixels,
                transparentColor: 0x0f0,
              ),
            ],
          ),
          // The high level is slow with many colours, in every profile.
          compressionLevel: im4CompressionLevelNormal,
        ),
      );
      final layer = decoded.figures.single as Im4RasterLayer;
      expect(layer.pixels, pixels);
      expect(layer.transparentColor, 0x0f0);
    });
  });

  group('text', () {
    test('TEXT with every sticky field at its default', () {
      final encodedText = Im4TxtCodec.encode(
        'Hi',
        options: const Im4TxtEncodeOptions(collectStats: false),
      );
      final expected = _Bits();
      _large.header(expected);
      _ext(expected, _extEscape);
      expected.write(_ext2Text, 4);
      _large.point(expected, 8, 8);
      expected.write(0, 3); // default width, alignment and size
      expected.compact(encodedText.bitLength);
      expected.im4txt(encodedText.data, encodedText.bitLength);
      expected.end();
      _expectExact(
        _doc(_large, <Im4Figure>[
          Im4Text(
            origin: const Im4Point(8, 8),
            fontSize: Im4Text.defaultFontSizeFor(128),
            align: Im4TextAlign.left,
            text: 'Hi',
            style: _ink,
          ),
        ]),
        expected,
      );
    });

    test('a reserved second-escape command is unsupported, not damage', () {
      final stream = _Bits();
      _small.header(stream);
      _ext(stream, _extEscape);
      stream.write(2, 4);
      stream.end();
      expect(() => _decode(stream), _unsupported);
    });

    test('an alignment of 3 is rejected', () {
      final encodedText = Im4TxtCodec.encode('a');
      final stream = _Bits();
      _large.header(stream);
      _ext(stream, _extEscape);
      stream.write(_ext2Text, 4);
      _large.point(stream, 8, 8);
      stream.write(0x02, 3);
      stream.write(3, 2);
      stream.compact(encodedText.bitLength);
      stream.im4txt(encodedText.data, encodedText.bitLength);
      stream.end();
      expect(() => _decode(stream), _damaged);
    });

    test(
      'an area width past the canvas and a font size past it are rejected',
      () {
        final encodedText = Im4TxtCodec.encode('a');
        const canvas = _Canvas(20, 10); // xBits 5 reaches 32, scalarBits 5 too
        void reject(void Function(_Bits b) fields, int mask) {
          final stream = _Bits();
          canvas.header(stream);
          _ext(stream, _extEscape);
          stream.write(_ext2Text, 4);
          canvas.point(stream, 1, 1);
          stream.write(mask, 3);
          fields(stream);
          stream.compact(encodedText.bitLength);
          stream.im4txt(encodedText.data, encodedText.bitLength);
          stream.end();
          expect(() => _decode(stream), _damaged);
        }

        reject((b) => b.write(24, canvas.xBits), 0x01); // width 25 on 20 cells
        reject((b) => canvas.scalar(b, 25), 0x04); // font 25 on max 20
      },
    );

    test('an Im4Txt stream of a version this build lacks is unsupported', () {
      // Header fields are 3 bits each, most significant bit first: version 2,
      // generation 0, language A 0, language B 7.
      final foreign = Uint8List.fromList(const <int>[0x40, 0x70]);
      final stream = _Bits();
      _large.header(stream);
      _ext(stream, _extEscape);
      stream.write(_ext2Text, 4);
      _large.point(stream, 8, 8);
      stream.write(0, 3);
      stream.compact(12);
      stream.im4txt(foreign, 12);
      stream.end();
      expect(() => _decode(stream), _unsupported);
    });
  });

  group('set font', () {
    Im4Text text(
      String value, {
      Im4TextFont font = Im4TextFont.regular,
      int x = 8,
    }) => Im4Text(
      origin: Im4Point(x, 8),
      fontSize: Im4Text.defaultFontSizeFor(128),
      align: Im4TextAlign.left,
      text: value,
      font: font,
      style: _ink,
    );
    const serifBold = Im4TextFont(family: Im4FontFamily.serif, bold: true);

    void setFont(_Bits stream, int family, bool bold, bool italic) {
      _ext(stream, _extEscape);
      stream
        ..write(_ext2SetFont, 4)
        ..write(family, 2)
        ..write(bold ? 1 : 0, 1)
        ..write(italic ? 1 : 0, 1);
    }

    void plainText(_Bits stream, String value, {int x = 8}) {
      final encoded = Im4TxtCodec.encode(
        value,
        options: const Im4TxtEncodeOptions(collectStats: false),
      );
      _ext(stream, _extEscape);
      stream.write(_ext2Text, 4);
      _large.point(stream, x, 8);
      stream.write(0, 3);
      stream.compact(encoded.bitLength);
      stream.im4txt(encoded.data, encoded.bitLength);
    }

    test('SET_FONT goes before the first text that asks for a font', () {
      final expected = _Bits();
      _large.header(expected);
      setFont(expected, 1, true, false);
      plainText(expected, 'Hi');
      expected.end();
      _expectExact(
        _doc(_large, <Im4Figure>[text('Hi', font: serifBold)]),
        expected,
      );
    });

    test('regular text needs no SET_FONT', () {
      final expected = _Bits();
      _large.header(expected);
      plainText(expected, 'Hi');
      expected.end();
      _expectExact(_doc(_large, <Im4Figure>[text('Hi')]), expected);
    });

    test('the font is sticky until the next SET_FONT', () {
      final expected = _Bits();
      _large.header(expected);
      setFont(expected, 1, true, false);
      plainText(expected, 'a');
      plainText(expected, 'b', x: 20);
      setFont(expected, 0, false, false);
      plainText(expected, 'c', x: 40);
      expected.end();
      _expectExact(
        _doc(_large, <Im4Figure>[
          text('a', font: serifBold),
          text('b', font: serifBold, x: 20),
          text('c', x: 40),
        ]),
        expected,
      );
    });

    test('a font set inside a group stays inside it', () {
      const mono = Im4TextFont(family: Im4FontFamily.monospace, italic: true);
      final decoded = _expectRoundTrip(
        _doc(_large, <Im4Figure>[
          text('a', font: serifBold),
          Im4Group(figures: <Im4Figure>[text('b', font: mono, x: 20)]),
          text('c', font: serifBold, x: 40),
          text('d', x: 60),
        ]),
      );
      final fonts = <Im4TextFont>[
        (decoded.figures[0] as Im4Text).font,
        ((decoded.figures[1] as Im4Group).figures.single as Im4Text).font,
        (decoded.figures[2] as Im4Text).font,
        (decoded.figures[3] as Im4Text).font,
      ];
      expect(fonts, [serifBold, mono, serifBold, Im4TextFont.regular]);
    });

    test('SET_FONT with no text after it changes nothing else', () {
      final stream = _Bits();
      _small.header(stream);
      setFont(stream, 2, false, true);
      stream.end();
      expect(_decode(stream).figures, isEmpty);
    });

    test('font family 3 is reserved, so unsupported', () {
      final stream = _Bits();
      _large.header(stream);
      setFont(stream, 3, false, false);
      plainText(stream, 'Hi');
      stream.end();
      expect(() => _decode(stream), _unsupported);
    });

    test('random documents keep every font, alignment and size', () {
      final random = math.Random(11);
      for (var round = 0; round < 200; round++) {
        Im4TextFont font() => Im4TextFont(
          family: Im4FontFamily.values[random.nextInt(3)],
          bold: random.nextInt(4) == 0,
          italic: random.nextInt(4) == 0,
        );
        Im4Text randomText() => Im4Text(
          origin: Im4Point(random.nextInt(100), random.nextInt(100)),
          fontSize: 1 + random.nextInt(20),
          align: Im4TextAlign.values[random.nextInt(3)],
          text: const ['a', 'mesh', 'Hi 73', 'Привет'][random.nextInt(4)],
          font: random.nextBool() ? Im4TextFont.regular : font(),
          style: _ink,
        );
        _expectRoundTrip(
          _doc(_large, <Im4Figure>[
            for (var i = 0; i < 1 + random.nextInt(6); i++)
              random.nextInt(4) == 0
                  ? Im4Group(
                      figures: <Im4Figure>[
                        for (var j = 0; j < 1 + random.nextInt(3); j++)
                          randomText(),
                      ],
                    )
                  : randomText(),
          ]),
        );
      }
    });
  });

  group('coordinates, padding and truncation', () {
    test('a spare coordinate code is rejected', () {
      // 16 cells with a margin of 2 give 20 codes in a 5-bit field.
      final stream = _Bits();
      _small.header(stream);
      stream.write(_opDot, 4);
      stream.write(25, _small.xBits);
      stream.write(4, _small.yBits);
      stream.end();
      expect(() => _decode(stream), _damaged);
    });

    test('points may sit in the overscan margin', () {
      _expectRoundTrip(_doc(_small, <Im4Figure>[_line(-2, -2, 17, 17)]));
    });

    test('non-zero padding is rejected', () {
      final stream = _Bits();
      _small.header(stream);
      stream.end();
      // Header and END take 23 bits; set the last bit of the byte.
      stream.write(1, 1);
      expect(() => _decode(stream), _damaged);
    });

    test('a truncated stream is rejected', () {
      final stream = _Bits();
      _small.header(stream);
      stream.write(_opDot, 4);
      _small.point(stream, 3, 4);
      stream.end();
      final bytes = stream.finish();
      expect(
        () => _codec.decode(Uint8List.sublistView(bytes, 0, bytes.length - 1)),
        _damaged,
      );
      expect(() => _codec.decode(Uint8List(0)), _damaged);
    });
  });

  group('ending', () {
    // The header (15 bits) and one DOT (14 bits) end 5 bits into a byte, so
    // END does not fit and the short form leaves it out.
    _Bits oneDot(int x, int y) {
      final stream = _Bits();
      _small.header(stream);
      stream.write(_opDot, 4);
      _small.point(stream, x, y);
      return stream;
    }

    test('END that does not fit is left out with its byte', () {
      final short = (oneDot(3, 4)..end()).finish();
      final long = (oneDot(3, 4)..endLong()).finish();
      expect(short.length, 4);
      expect(long, equals(<int>[...short, 0]));
      expect(
        _documentText(_codec.decode(long)),
        equals(_documentText(_codec.decode(short))),
      );
      expect(_codec.shortestForm(long), equals(short));
      expect(_codec.shortestForm(short), equals(short));
      _expectExact(_doc(_small, <Im4Figure>[_dot(3, 4)]), oneDot(3, 4)..end());
    });

    test('END that fits is written in the last byte', () {
      // Two DOTs end 3 bits into a byte, leaving room for END.
      _Bits twoDots() {
        final stream = oneDot(3, 4);
        stream.write(_opDot, 4);
        _small.point(stream, 12, 9);
        return stream;
      }

      final short = (twoDots()..end()).finish();
      expect(short, equals((twoDots()..endLong()).finish()));
      expect(short.length, 6);
      expect(_decode(twoDots()..end()).figures, hasLength(2));
      expect(_codec.shortestForm(short), equals(short));
    });

    test('a byte after the long form is rejected', () {
      final long = (oneDot(3, 4)..endLong()).finish();
      expect(
        () => _codec.decode(Uint8List.fromList(<int>[...long, 0])),
        _damaged,
      );
    });

    test('a last byte of zeros can still hold command bits', () {
      // A DOT at the top-left corner of the overscan has coordinate codes 0,
      // so the last byte is all zeros but holds the y code. Dropping it cuts
      // the DOT short.
      final document = _doc(_small, <Im4Figure>[_dot(-2, -2)]);
      final encoded = _codec.encode(document);
      expect(encoded, equals((oneDot(-2, -2)..end()).finish()));
      expect(encoded.length, 4);
      expect(encoded.last, 0);
      expect(
        () => _codec.decode(Uint8List.sublistView(encoded, 0, 3)),
        _damaged,
      );
      _expectRoundTrip(document);
    });

    test('non-zero bits after an implied END are rejected', () {
      final short = (oneDot(3, 4)..end()).finish();
      short[short.length - 1] |= 0x80;
      expect(() => _codec.decode(short), _damaged);
    });
  });

  group('whole documents', () {
    test('a document with every figure kind round-trips', () {
      final document = _doc(_large, <Im4Figure>[
        _dot(2, 2),
        _line(1, 2, 7, 9),
        Im4Rect(
          first: const Im4Point(20, 20),
          second: const Im4Point(40, 30),
          third: const Im4Point(38, 24),
          style: const Im4Style(fillColor: _localA, strokeColor: _localBlack),
        ),
        Im4Ellipse(
          first: const Im4Point(50, 50),
          second: const Im4Point(80, 50),
          third: const Im4Point(65, 60),
          style: const Im4Style(strokeColor: _localB, strokeWidth: 3),
        ),
        _path(const <(int, int)>[
          (90, 10),
          (100, 12),
          (95, 30),
          (91, 22),
        ], closed: true),
        Im4Wave(
          start: const Im4Point(10, 100),
          end: const Im4Point(60, 110),
          depth: -7,
          closed: false,
          style: _ink,
        ),
        Im4Group(
          figures: <Im4Figure>[
            _dot(100, 100, style: const Im4Style(strokeColor: _localC)),
            _dot(101, 101, style: const Im4Style(strokeColor: _localC)),
          ],
        ),
        Im4Text(
          origin: const Im4Point(4, 120),
          fontSize: 6,
          align: Im4TextAlign.center,
          width: 100,
          text: 'Привет, mesh',
          style: _ink,
        ),
        _dot(120, 120),
      ]);
      final decoded = _expectRoundTrip(document);
      // Re-encoding the decoded document reproduces the same bytes.
      expect(_codec.encode(decoded), equals(_codec.encode(document)));
    });

    test('hidden figures are not serialized', () {
      final shown = _doc(_small, <Im4Figure>[_dot(3, 4)]);
      final withHidden = _doc(_small, <Im4Figure>[
        _dot(3, 4),
        _dot(9, 9).withVisibility(false),
      ]);
      expect(_codec.encode(withHidden), equals(_codec.encode(shown)));
    });
  });
}
