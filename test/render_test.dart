import 'dart:io';
import 'dart:typed_data';

import 'package:im4/im4.dart';
import 'package:test/test.dart';

// Palette entries in master8: white, black, then four colours used to tell
// figures apart.
const _profile = PaletteProfile.master8;
final int _white = Im4Palette.whiteIndexFor(_profile);
final int _black = Im4Palette.blackIndexFor(_profile);
final List<int> _palette = [_white, _black, 3, 4, 5, 6];

int _argb(int local) => Im4Palette.colorOfEntry(_profile, _palette[local]).argb;

Im4Document _doc(
  List<Im4Figure> figures, {
  int width = 16,
  int height = 16,
  int? background = 0,
}) => Im4Document(
  width: width,
  height: height,
  paletteProfile: _profile,
  palette: _palette,
  backgroundColor: background,
  initialStyle: const Im4Style(strokeColor: 1),
  figures: figures,
);

const _sharp = Im4Renderer(antiAlias: false);

/// Pixels painted in [color], as `(x, y)` records.
Set<(int, int)> _painted(Im4Bitmap bitmap, int color) => {
  for (var y = 0; y < bitmap.height; y++)
    for (var x = 0; x < bitmap.width; x++)
      if (bitmap.argb[y * bitmap.width + x] == color) (x, y),
};

/// Pixels that differ from the background colour (palette entry 0).
Set<(int, int)> _ink(Im4Bitmap bitmap) => {
  for (var y = 0; y < bitmap.height; y++)
    for (var x = 0; x < bitmap.width; x++)
      if (bitmap.argb[y * bitmap.width + x] != _argb(0)) (x, y),
};

(int, int, int, int) _bounds(Set<(int, int)> pixels) {
  var minX = 1 << 30, minY = 1 << 30, maxX = -1, maxY = -1;
  for (final (x, y) in pixels) {
    if (x < minX) minX = x;
    if (y < minY) minY = y;
    if (x > maxX) maxX = x;
    if (y > maxY) maxY = y;
  }
  return (minX, minY, maxX, maxY);
}

Im4Font _font() =>
    Im4Font.parse(File('test/fonts/inter-subset.ttf').readAsBytesSync());

void main() {
  group('canvas', () {
    test('the background fills every pixel at the chosen scale', () {
      final bitmap = _sharp.render(_doc(const []), scale: 3);
      expect((bitmap.width, bitmap.height), (48, 48));
      expect(bitmap.argb.every((c) => c == _argb(0)), isTrue);
    });

    test('without a background, unpainted pixels stay transparent', () {
      final bitmap = _sharp.render(_doc(const [], background: null));
      expect(bitmap.argb.every((c) => c == 0), isTrue);
    });

    test('a scale outside 1 to 64 is refused', () {
      expect(
        () => _sharp.render(_doc(const []), scale: 0),
        throwsA(isA<Im4InvalidInputException>()),
      );
    });

    test('a decoded document draws exactly like the original', () {
      final document = _doc([
        Im4Ellipse(
          first: const Im4Point(2, 8),
          second: const Im4Point(13, 8),
          third: const Im4Point(7, 3),
          style: const Im4Style(fillColor: 2, strokeColor: 1),
        ),
      ]);
      const codec = Im4Codec();
      final decoded = codec.decode(codec.encode(document));
      expect(
        const Im4Renderer().render(decoded, scale: 2).argb,
        const Im4Renderer().render(document, scale: 2).argb,
      );
    });
  });

  group('strokes', () {
    test('a line covers its cells and its square caps', () {
      final bitmap = _sharp.render(
        _doc([
          Im4Line(
            start: const Im4Point(2, 3),
            end: const Im4Point(6, 3),
            style: const Im4Style(strokeColor: 1),
          ),
        ]),
      );
      expect(_painted(bitmap, _argb(1)), {for (var x = 2; x <= 6; x++) (x, 3)});
    });

    test(
      'a line from a point to itself draws a square of the stroke width',
      () {
        final bitmap = _sharp.render(
          _doc([
            Im4Line(
              start: const Im4Point(5, 5),
              end: const Im4Point(5, 5),
              style: const Im4Style(strokeColor: 1, strokeWidth: 3),
            ),
          ]),
        );
        expect(_painted(bitmap, _argb(1)), {
          for (var y = 4; y <= 6; y++)
            for (var x = 4; x <= 6; x++) (x, y),
        });
      },
    );

    test('a right-angle corner is mitred', () {
      // The outer corner pixel (1, 1) lies outside a bevel and inside a miter.
      final bitmap = _sharp.render(
        _doc([
          Im4Path(
            points: const [Im4Point(2, 8), Im4Point(2, 2), Im4Point(8, 2)],
            closed: false,
            style: const Im4Style(strokeColor: 1, strokeWidth: 3),
          ),
        ]),
      );
      final ink = _painted(bitmap, _argb(1));
      expect(ink, contains((1, 1)));
      expect(_bounds(ink), (1, 1, 9, 9));
    });

    test('a corner sharper than the miter limit is bevelled', () {
      // A mitred tip of this 6° turn would reach about 27 cells above it.
      final bitmap = _sharp.render(
        _doc([
          Im4Path(
            points: const [Im4Point(5, 38), Im4Point(6, 20), Im4Point(7, 38)],
            closed: false,
            style: const Im4Style(strokeColor: 1, strokeWidth: 3),
          ),
        ], height: 40),
      );
      final (_, top, _, _) = _bounds(_painted(bitmap, _argb(1)));
      expect(top, inInclusiveRange(18, 20));
    });

    test('a closed rectangle has a filled inside and mitred corners', () {
      final bitmap = _sharp.render(
        _doc([
          Im4Rect(
            first: const Im4Point(2, 2),
            third: const Im4Point(8, 2),
            second: const Im4Point(8, 6),
            style: const Im4Style(fillColor: 2, strokeColor: 1),
          ),
        ]),
      );
      final stroke = _painted(bitmap, _argb(1));
      final fill = _painted(bitmap, _argb(2));
      expect(stroke, containsAll([(2, 2), (8, 2), (8, 6), (2, 6), (5, 2)]));
      expect(fill, {
        for (var y = 3; y <= 5; y++)
          for (var x = 3; x <= 7; x++) (x, y),
      });
      expect(_bounds({...stroke, ...fill}), (2, 2, 8, 6));
    });

    test('a fill without a stroke draws only the inside', () {
      final bitmap = _sharp.render(
        _doc([
          Im4Rect(
            first: const Im4Point(2, 2),
            third: const Im4Point(8, 2),
            second: const Im4Point(8, 6),
            style: const Im4Style(fillColor: 2),
          ),
        ]),
      );
      expect(_ink(bitmap), {
        for (var y = 2; y <= 5; y++)
          for (var x = 2; x <= 7; x++) (x, y),
      });
    });

    test('a wide stroke on a flat ellipse has rounded ends', () {
      // Along a curve the stroke follows it; a miter at each flattened
      // vertex would make the tips of this ellipse spike past its axis.
      final bitmap = const Im4Renderer().render(
        _doc(
          [
            Im4Ellipse(
              first: const Im4Point(10, 10),
              second: const Im4Point(30, 10),
              third: const Im4Point(20, 11),
              style: const Im4Style(strokeColor: 1, strokeWidth: 6),
            ),
          ],
          width: 40,
          height: 20,
        ),
        scale: 2,
      );
      final (left, _, right, _) = _bounds(_ink(bitmap));
      // The axis runs from x 21 to 61 in pixels; the stroke adds 6.
      expect(left, greaterThanOrEqualTo(14));
      expect(right, lessThanOrEqualTo(67));
    });
  });

  group('figures', () {
    test('a dot is a disc of the stroke width in the stroke colour', () {
      final bitmap = _sharp.render(
        _doc([
          Im4Dot(
            point: const Im4Point(7, 7),
            style: const Im4Style(strokeColor: 1, strokeWidth: 5),
          ),
        ]),
      );
      final ink = _painted(bitmap, _argb(1));
      expect(_bounds(ink), (5, 5, 9, 9));
      expect(ink, isNot(contains((5, 5))));
      expect(ink, contains((7, 7)));
    });

    test('an ellipse is filled around its centre and symmetric', () {
      // At scale 2 no edge passes through a pixel centre.
      final bitmap = _sharp.render(
        _doc([
          Im4Ellipse(
            first: const Im4Point(2, 8),
            second: const Im4Point(12, 8),
            third: const Im4Point(7, 5),
            style: const Im4Style(fillColor: 2),
          ),
        ]),
        scale: 2,
      );
      final ink = _painted(bitmap, _argb(2));
      expect(_bounds(ink), (5, 11, 24, 22));
      for (final (x, y) in ink) {
        expect(ink, contains((29 - x, y)));
        expect(ink, contains((x, 33 - y)));
      }
    });

    test('an ellipse under half a cell thick is drawn as a line', () {
      final bitmap = _sharp.render(
        _doc([
          Im4Ellipse(
            first: const Im4Point(2, 5),
            second: const Im4Point(12, 5),
            third: const Im4Point(7, 5),
            style: const Im4Style(fillColor: 2, strokeColor: 1),
          ),
        ]),
      );
      expect(_ink(bitmap), {for (var x = 2; x <= 12; x++) (x, 5)});
    });

    test('a wave with positive depth bulges right of its direction', () {
      // From left to right on screen, right is down.
      final bitmap = _sharp.render(
        _doc([
          Im4Wave(
            start: const Im4Point(2, 4),
            end: const Im4Point(12, 4),
            depth: 4,
            closed: true,
            style: const Im4Style(fillColor: 2),
          ),
        ]),
      );
      final (_, top, _, bottom) = _bounds(_painted(bitmap, _argb(2)));
      expect(top, 4);
      expect(bottom, 7);
    });

    test('a raster layer paints whole cells in profile colours', () {
      final bitmap = _sharp.render(
        _doc([
          Im4RasterLayer(
            x: 1,
            y: 2,
            width: 2,
            height: 2,
            pixels: [3, 4, 5, 0],
            transparentColor: 0,
          ),
        ]),
        scale: 2,
      );
      Im4Color profile(int entry) => Im4Palette.colorOfEntry(_profile, entry);
      expect(bitmap.pixelAt(2, 4), profile(3));
      expect(bitmap.pixelAt(3, 5), profile(3));
      expect(bitmap.pixelAt(4, 4), profile(4));
      expect(bitmap.pixelAt(2, 6), profile(5));
      expect(bitmap.pixelAt(4, 6).argb, _argb(0));
      expect(_ink(bitmap).length, 12);
    });

    test('hidden figures and the children of hidden groups are skipped', () {
      Im4Dot dot(int x) =>
          Im4Dot(point: Im4Point(x, 5), style: const Im4Style(strokeColor: 1));
      final bitmap = _sharp.render(
        _doc([
          Im4Group(figures: [dot(2), dot(4)]),
          Im4Group(figures: [dot(6)], visible: false),
          Im4Dot(
            point: const Im4Point(8, 5),
            style: const Im4Style(strokeColor: 1),
            visible: false,
          ),
        ]),
      );
      expect(_ink(bitmap), {(2, 5), (4, 5)});
    });

    test('anti-aliasing blends the edges of a diagonal line', () {
      final document = _doc([
        Im4Line(
          start: const Im4Point(1, 2),
          end: const Im4Point(14, 11),
          style: const Im4Style(strokeColor: 1),
        ),
      ]);
      final smooth = const Im4Renderer().render(document).argb.toSet();
      final sharp = _sharp.render(document).argb.toSet();
      expect(sharp, {_argb(0), _argb(1)});
      expect(smooth.length, greaterThan(4));
    });
  });

  group('text', () {
    Im4Text text(
      String value, {
      int? width,
      Im4TextAlign align = Im4TextAlign.left,
      int fontSize = 10,
      Im4Style style = const Im4Style(strokeColor: 1),
      Im4Point origin = const Im4Point(0, 0),
    }) => Im4Text(
      origin: origin,
      width: width,
      fontSize: fontSize,
      align: align,
      text: value,
      style: style,
    );

    test('a line is ceil(1.209 × font size) cells tall', () {
      expect(Im4Renderer.lineHeightFor(10), 13);
      expect(Im4Renderer.lineHeightFor(1), 2);
      expect(Im4Renderer.lineHeightFor(32), 39);
    });

    test('the fill covers the area width and one line box per line', () {
      final bitmap = Im4Renderer(font: _font(), antiAlias: false).render(
        _doc(
          [text('a\nb', width: 20, style: const Im4Style(fillColor: 2))],
          width: 40,
          height: 40,
        ),
      );
      // The area starts at the centre of cell (0, 0).
      expect(_bounds(_painted(bitmap, _argb(2))), (0, 0, 19, 25));
    });

    test('lines break at spaces, and inside a word wider than the area', () {
      int lines(String value) {
        final bitmap = Im4Renderer(font: _font(), antiAlias: false).render(
          _doc(
            [text(value, width: 30, style: const Im4Style(fillColor: 2))],
            width: 64,
            height: 64,
          ),
        );
        final (_, _, _, bottom) = _bounds(_painted(bitmap, _argb(2)));
        return (bottom + 1) ~/ 13;
      }

      expect(lines('mesh'), 1);
      expect(lines('mesh mesh mesh'), 3);
      expect(lines('meshmesh'), 2);
    });

    test('alignment places the line inside the area', () {
      (int, int) span(Im4TextAlign align) {
        final bitmap = Im4Renderer(font: _font(), antiAlias: false).render(
          _doc(
            [text('Hi', width: 60, align: align, fontSize: 20)],
            width: 64,
            height: 32,
          ),
        );
        final (left, _, right, _) = _bounds(_painted(bitmap, _argb(1)));
        return (left, right);
      }

      final (leftL, rightL) = span(Im4TextAlign.left);
      final (leftC, rightC) = span(Im4TextAlign.center);
      final (leftR, rightR) = span(Im4TextAlign.right);
      expect(leftL, lessThan(4));
      expect(rightR, greaterThan(54));
      // Same width, give or take a pixel of sampling.
      expect((rightL - leftL) - (rightR - leftR), inInclusiveRange(-1, 1));
      expect(((leftC + rightC) / 2 - 30).abs(), lessThan(3));
    });

    test('capitals sit in the middle of the line box', () {
      final bitmap = Im4Renderer(
        font: _font(),
        antiAlias: false,
      ).render(_doc([text('H', fontSize: 40)], width: 64, height: 64));
      final (_, top, _, bottom) = _bounds(_painted(bitmap, _argb(1)));
      // Box 49 cells tall from y 0.5; the cap height is 29 cells.
      expect(((top + bottom + 1) / 2 - 25).abs(), lessThanOrEqualTo(1));
      expect(bottom - top + 1, inInclusiveRange(28, 30));
    });

    test('a glyph with a counter leaves its middle unpainted', () {
      final bitmap = Im4Renderer(
        font: _font(),
        antiAlias: false,
      ).render(_doc([text('O', fontSize: 40)], width: 64, height: 64));
      final ink = _painted(bitmap, _argb(1));
      final (left, top, right, bottom) = _bounds(ink);
      expect(right - left, greaterThan(20));
      expect(ink, isNot(contains(((left + right) ~/ 2, (top + bottom) ~/ 2))));
      expect(ink, contains((left + 1, (top + bottom) ~/ 2)));
    });

    test('a composite glyph draws its components', () {
      Set<(int, int)> ink(String value) => _painted(
        Im4Renderer(
          font: _font(),
          antiAlias: false,
        ).render(_doc([text(value, fontSize: 40)], width: 64, height: 64)),
        _argb(1),
      );
      final plain = ink('e');
      final accented = ink('é');
      expect(accented.containsAll(plain), isTrue);
      final (leftPlain, topPlain, rightPlain, _) = _bounds(plain);
      final (_, topAccented, _, _) = _bounds(accented);
      expect(topAccented, lessThan(topPlain - 4));
      // Inter shifts the accent right by 356 units to sit over the e.
      final (leftAccent, _, rightAccent, _) = _bounds(
        accented.where((p) => p.$2 < topPlain - 1).toSet(),
      );
      expect(
        leftAccent,
        greaterThan(leftPlain + (rightPlain - leftPlain) ~/ 4),
      );
      expect(rightAccent, lessThanOrEqualTo(rightPlain + 2));
      // A double quote is two single quotes 340 units (6.6 cells) apart.
      final (leftSingle, _, rightSingle, _) = _bounds(ink("'"));
      final (leftDouble, _, rightDouble, _) = _bounds(ink('"'));
      expect(
        (rightDouble - leftDouble) - (rightSingle - leftSingle),
        inInclusiveRange(6, 7),
      );
    });

    test('glyphs cover the area their outlines enclose', () {
      // Areas in font units², from fontTools' AreaPen on the same font
      // after removeOverlaps: e and & overlap, and the non-zero rule paints
      // an overlap once.
      const areas = {
        'O': 723113.79,
        'o': 507872.63,
        'e': 556945.67,
        'S': 647329.88,
        '&': 769331.21,
      };
      for (final MapEntry(key: glyph, value: area) in areas.entries) {
        final bitmap = Im4Renderer(font: _font()).render(
          _doc(
            [text(glyph, fontSize: 64)],
            width: 64,
            height: 80,
            background: null,
          ),
          scale: 4,
        );
        var covered = 0.0;
        for (final pixel in bitmap.argb) {
          covered += (pixel >>> 24) / 255;
        }
        final expected = area * (64 * 4 / 2048) * (64 * 4 / 2048);
        expect(covered, closeTo(expected, expected * 0.003), reason: glyph);
      }
    });

    test('without a font each character is a block of cap height', () {
      final bitmap = _sharp.render(
        _doc([text('ab c', fontSize: 20)], width: 64, height: 32),
      );
      final ink = _painted(bitmap, _argb(1));
      final (_, top, _, bottom) = _bounds(ink);
      expect(bottom - top + 1, inInclusiveRange(14, 15));
      // Three blocks: a gap between a and b, and a wider one for the space.
      final columns = {for (final (x, _) in ink) x}.toList()..sort();
      var runs = 1;
      for (var i = 1; i < columns.length; i++) {
        if (columns[i] != columns[i - 1] + 1) runs++;
      }
      expect(runs, 3);
    });
  });

  group('font choice', () {
    Set<(int, int)> ink(
      Im4TextFont font, {
      Im4Font? regular,
      Map<Im4TextFont, Im4Font> fonts = const {},
      String value = 'I',
    }) => _painted(
      Im4Renderer(font: regular, fonts: fonts, antiAlias: false).render(
        _doc(
          [
            Im4Text(
              origin: const Im4Point(4, 4),
              fontSize: 40,
              align: Im4TextAlign.left,
              text: value,
              font: font,
              style: const Im4Style(strokeColor: 1),
            ),
          ],
          width: 96,
          height: 64,
        ),
      ),
      _argb(1),
    );

    const serif = Im4TextFont(family: Im4FontFamily.serif);
    const serifBold = Im4TextFont(family: Im4FontFamily.serif, bold: true);

    test('a family with no font of its own falls back to sans', () {
      final font = _font();
      expect(
        ink(serif, regular: font),
        ink(Im4TextFont.regular, regular: font),
      );
    });

    test('an exact match is drawn as it is', () {
      // The serif bold slot holds a regular font: nothing is thickened.
      final font = _font();
      expect(
        ink(serifBold, fonts: {serifBold: font}),
        ink(Im4TextFont.regular, regular: font),
      );
    });

    test('a missing bold is drawn in, wider by 1/24 em', () {
      final font = _font();
      final one = ink(serif, fonts: {serif: font});
      final oneBold = ink(serifBold, fonts: {serif: font});
      expect(oneBold.containsAll(one), isTrue);
      int stem(Set<(int, int)> pixels) {
        final (_, top, _, bottom) = _bounds(pixels);
        return pixels.where((p) => p.$2 == (top + bottom) ~/ 2).length;
      }

      // The stem thickens by 40 / 24 = 1.7 cells.
      expect(stem(oneBold) - stem(one), inInclusiveRange(1, 3));
      final plain = ink(serif, fonts: {serif: font}, value: 'II');
      final bold = ink(serifBold, fonts: {serif: font}, value: 'II');
      final (_, _, rightPlain, _) = _bounds(plain);
      final (_, _, rightBold, _) = _bounds(bold);
      // Two advances and the thickening: 3 × 40 / 24 = 5 cells.
      expect(rightBold - rightPlain, inInclusiveRange(4, 6));
    });

    test('a missing italic is drawn in, slanted 12°', () {
      final font = _font();
      final italic = ink(const Im4TextFont(italic: true), regular: font);
      final (_, top, _, bottom) = _bounds(italic);
      double centre(int row) {
        final xs = [
          for (final (x, y) in italic)
            if (y == row) x,
        ];
        return xs.reduce((a, b) => a + b) / xs.length;
      }

      // The stem leans right by tan 12° of its height.
      final lean = centre(top + 1) - centre(bottom - 1);
      expect(lean / (bottom - top - 2), closeTo(0.2126, 0.03));
    });

    test('without any font, text is still placeholder blocks', () {
      final blocks = ink(serifBold);
      final (left, top, right, bottom) = _bounds(blocks);
      expect(blocks.length, (right - left + 1) * (bottom - top + 1));
    });
  });

  group('font', () {
    test('reads metrics and maps characters to glyphs', () {
      final font = _font();
      expect(font.unitsPerEm, 2048);
      expect(font.advanceOf(font.glyphFor(0x41)), 1413);
      expect(font.glyphFor(0x416), isNot(0));
      expect(font.glyphFor(0x4e2d), 0);
    });

    test('refuses bytes that are not a TrueType font', () {
      expect(
        () => Im4Font.parse(Uint8List.fromList(List.filled(64, 7))),
        throwsA(isA<Im4InvalidInputException>()),
      );
      expect(
        () => Im4Font.parse(Uint8List(3)),
        throwsA(isA<Im4InvalidInputException>()),
      );
    });
  });

  group('rgb4096', () {
    test('paints 12-bit colours as entry 0xRGB', () {
      final document = Im4Document(
        width: 4,
        height: 4,
        paletteProfile: PaletteProfile.rgb4096,
        palette: const <int>[0x48c],
        backgroundColor: 0,
        initialStyle: const Im4Style(strokeColor: 0),
        figures: <Im4Figure>[
          Im4RasterLayer(
            x: 1,
            y: 1,
            width: 2,
            height: 1,
            pixels: const <int>[0xf00, 0x0a5],
          ),
        ],
      );
      final bitmap = _sharp.render(document);
      expect(bitmap.pixelAt(0, 0), 0xff4488cc);
      expect(bitmap.pixelAt(1, 1), 0xffff0000);
      expect(bitmap.pixelAt(2, 1), 0xff00aa55);
    });
  });

  group('png', () {
    test('holds the pixels, uncompressed, in valid chunks', () {
      final bitmap = _sharp.render(
        _doc([
          Im4Dot(
            point: const Im4Point(3, 3),
            style: const Im4Style(strokeColor: 1, strokeWidth: 3),
          ),
        ], background: null),
        scale: 2,
      );
      final png = bitmap.toPng();
      final data = ByteData.sublistView(png);
      expect(png.sublist(0, 8), [137, 80, 78, 71, 13, 10, 26, 10]);
      expect(String.fromCharCodes(png, 12, 16), 'IHDR');
      expect((data.getUint32(16), data.getUint32(20)), (32, 32));
      expect(png.sublist(24, 29), [8, 6, 0, 0, 0]);
      // Every IEND chunk has the same CRC.
      expect(data.getUint32(png.length - 4), 0xae426082);
      final idatLength = data.getUint32(33);
      expect(String.fromCharCodes(png, 37, 41), 'IDAT');
      final raw = zlib.decode(png.sublist(41, 41 + idatLength));
      final rgba = bitmap.toRgba();
      for (var y = 0; y < 32; y++) {
        expect(raw[y * 129], 0);
        expect(
          raw.sublist(y * 129 + 1, (y + 1) * 129),
          rgba.sublist(y * 128, (y + 1) * 128),
        );
      }
    });
  });
}
