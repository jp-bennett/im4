@Tags(['slow'])
library;

import 'package:im4/im4.dart';
import 'package:test/test.dart';

const PaletteProfile _profile = PaletteProfile.master8;
const Im4Style _style = Im4Style(strokeColor: 1);

Im4Document _document(
  List<Im4Figure> figures, {
  int width = 128,
  int height = 128,
}) {
  return Im4Document(
    width: width,
    height: height,
    paletteProfile: _profile,
    palette: <int>[
      Im4Palette.whiteIndexFor(_profile),
      Im4Palette.blackIndexFor(_profile),
    ],
    backgroundColor: 0,
    initialStyle: _style,
    figures: figures,
  );
}

Im4Text _text({
  required String text,
  int x = 8,
  int y = 8,
  int? width,
  int fontSize = 15,
  Im4TextAlign align = Im4TextAlign.left,
}) {
  return Im4Text(
    origin: Im4Point(x, y),
    width: width,
    fontSize: fontSize,
    align: align,
    text: text,
    style: _style,
  );
}

({List<Im4Text> figures, int bytes}) _roundTrip(Im4Document document) {
  const codec = Im4Codec();
  final encoded = codec.encode(document);
  final decoded = codec.decode(encoded);
  return (
    figures: decoded.figures.cast<Im4Text>().toList(),
    bytes: encoded.length,
  );
}

void main() {
  group('im4 text figure', () {
    test('round-trips a default layer', () {
      final result = _roundTrip(
        _document(<Im4Figure>[_text(text: 'Hello mesh')]),
      );
      final figure = result.figures.single;

      expect(figure.text, 'Hello mesh');
      expect(figure.origin, const Im4Point(8, 8));
      expect(figure.align, Im4TextAlign.left);
      expect(figure.fontSize, 15);
      // The default width is not transmitted and resolves to the right edge.
      expect(figure.width, isNull);
      expect(figure.resolvedWidth(128), 120);
    });

    test('carries an explicit width, alignment and font size', () {
      final result = _roundTrip(
        _document(<Im4Figure>[
          _text(
            text: 'right',
            x: 4,
            y: 40,
            width: 60,
            fontSize: 24,
            align: Im4TextAlign.right,
          ),
        ]),
      );
      final figure = result.figures.single;

      expect(figure.width, 60);
      expect(figure.fontSize, 24);
      expect(figure.align, Im4TextAlign.right);
      expect(figure.origin, const Im4Point(4, 40));
    });

    test('round-trips Cyrillic text with an explicit line break', () {
      const text = 'Привет\nсеть';
      final result = _roundTrip(_document(<Im4Figure>[_text(text: text)]));

      expect(result.figures.single.text, text);
    });

    test('the default font size follows the canvas width', () {
      // 12% of the canvas width, so an average glyph is about 6% of it.
      expect(Im4Text.defaultFontSizeFor(128), 15);
      expect(Im4Text.defaultFontSizeFor(64), 7);
      expect(Im4Text.defaultFontSizeFor(8), 1);
    });

    test('a second layer inherits alignment and size for free', () {
      final inherited = _roundTrip(
        _document(<Im4Figure>[
          _text(text: 'one', y: 8, fontSize: 24, align: Im4TextAlign.center),
          _text(text: 'two', y: 48, fontSize: 24, align: Im4TextAlign.center),
        ]),
      );
      final changed = _roundTrip(
        _document(<Im4Figure>[
          _text(text: 'one', y: 8, fontSize: 24, align: Im4TextAlign.center),
          _text(text: 'two', y: 48, fontSize: 20, align: Im4TextAlign.left),
        ]),
      );

      expect(inherited.figures.map((figure) => figure.fontSize), <int>[24, 24]);
      expect(inherited.figures.map((figure) => figure.align), <Im4TextAlign>[
        Im4TextAlign.center,
        Im4TextAlign.center,
      ]);
      expect(changed.figures[1].fontSize, 20);
      expect(changed.figures[1].align, Im4TextAlign.left);
      // Repeating the state costs nothing; changing it costs the two fields.
      expect(inherited.bytes, lessThan(changed.bytes));
    });

    test('keeps its place in the paint order next to other figures', () {
      const codec = Im4Codec();
      final document = _document(<Im4Figure>[
        Im4Dot(point: const Im4Point(2, 2), style: _style),
        _text(text: 'label'),
        Im4Line(
          start: const Im4Point(0, 100),
          end: const Im4Point(120, 100),
          style: _style,
        ),
      ]);
      final decoded = codec.decode(codec.encode(document));

      expect(decoded.figures[0], isA<Im4Dot>());
      expect(decoded.figures[1], isA<Im4Text>());
      expect(decoded.figures[2], isA<Im4Line>());
    });

    test('rejects a font size and an area width the canvas cannot hold', () {
      const codec = Im4Codec();

      expect(
        () => codec.encode(
          _document(<Im4Figure>[_text(text: 'big', fontSize: 200)]),
        ),
        throwsA(isA<Im4InvalidInputException>()),
      );
      expect(
        () => codec.encode(
          _document(<Im4Figure>[_text(text: 'wide', width: 200)]),
        ),
        throwsA(isA<Im4InvalidInputException>()),
      );
    });
  });
}
