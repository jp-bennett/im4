// Converting documents to JSON and back must keep every figure kind and every
// optional field, and bad JSON must be refused with the path of the field.

import 'dart:convert';

import 'package:im4/im4.dart';
import 'package:test/test.dart';

const Im4Style _ink = Im4Style(strokeColor: 1);
const Im4Style _filled = Im4Style(fillColor: 2, strokeColor: 1, strokeWidth: 2);

Im4Document _everyKind() => Im4Document(
  mode: Im4Mode.mixed,
  width: 128,
  height: 96,
  paletteProfile: PaletteProfile.master8,
  palette: const <int>[0, 2, 3],
  backgroundColor: 0,
  initialStyle: _ink,
  figures: <Im4Figure>[
    const Im4Dot(point: Im4Point(1, 2), style: _ink),
    const Im4Line(start: Im4Point(0, 0), end: Im4Point(10, 5), style: _ink),
    const Im4Rect(
      first: Im4Point(4, 4),
      second: Im4Point(20, 4),
      third: Im4Point(20, 12),
      style: _filled,
    ),
    const Im4Ellipse(
      first: Im4Point(30, 30),
      second: Im4Point(50, 30),
      third: Im4Point(50, 40),
      style: _filled,
    ),
    Im4Path(
      points: const <Im4Point>[
        Im4Point(0, 90),
        Im4Point(9, 80),
        Im4Point(18, 90),
      ],
      closed: true,
      style: _ink,
    ),
    const Im4Wave(
      start: Im4Point(60, 10),
      end: Im4Point(60, 50),
      depth: -6,
      closed: false,
      style: _ink,
    ),
    const Im4Text(
      origin: Im4Point(4, 60),
      width: 80,
      fontSize: 12,
      align: Im4TextAlign.center,
      text: 'mesh',
      style: _ink,
    ),
    Im4RasterLayer(
      x: 100,
      y: 70,
      width: 2,
      height: 2,
      pixels: const <int>[0, 2, 2, 0],
      transparentColor: 0,
    ),
    Im4Group(
      figures: const <Im4Figure>[
        Im4Dot(point: Im4Point(5, 5), style: _ink),
        Im4Dot(point: Im4Point(7, 5), style: _ink),
      ],
    ),
    const Im4Dot(point: Im4Point(9, 9), style: _ink, visible: false),
  ],
);

void main() {
  test('every figure kind survives JSON text and back', () {
    final document = _everyKind();
    final json = jsonDecode(jsonEncode(Im4Json.fromDocument(document)));
    final back = Im4Json.toDocument(json);
    expect(Im4Json.fromDocument(back), equals(Im4Json.fromDocument(document)));
  });

  test('a document from JSON encodes like the original', () {
    const codec = Im4Codec();
    final document = _everyKind();
    final back = Im4Json.toDocument(
      jsonDecode(jsonEncode(Im4Json.fromDocument(document))),
    );
    expect(codec.encode(back), equals(codec.encode(document)));
  });

  test('whole-number doubles are accepted as integers', () {
    final json = Im4Json.fromDocument(_everyKind());
    json['width'] = 128.0;
    expect(Im4Json.toDocument(json).width, 128);
  });

  test('the rgb4096 profile survives JSON', () {
    final document = Im4Document(
      width: 8,
      height: 8,
      paletteProfile: PaletteProfile.rgb4096,
      palette: const <int>[0xfff, 0x48c],
      backgroundColor: 1,
      initialStyle: const Im4Style(strokeColor: 0),
      figures: const <Im4Figure>[],
    );
    final json = Im4Json.fromDocument(document);
    expect(json['profile'], 'rgb4096');
    final back = Im4Json.toDocument(json);
    expect(back.paletteProfile, PaletteProfile.rgb4096);
    expect(back.palette, <int>[0xfff, 0x48c]);
  });

  test('bad JSON names the field', () {
    Matcher refusedAt(String path) => throwsA(
      isA<Im4InvalidInputException>().having(
        (e) => e.message,
        'message',
        startsWith(path),
      ),
    );
    final json = Im4Json.fromDocument(_everyKind());
    expect(
      () => Im4Json.toDocument(<String, Object?>{...json, 'width': 1.5}),
      refusedAt('document.width'),
    );
    expect(
      () => Im4Json.toDocument(<String, Object?>{...json, 'profile': 'nope'}),
      refusedAt('document.profile'),
    );
    final figures = List<Object?>.of(json['figures'] as List);
    figures[1] = <String, Object?>{
      'type': 'line',
      'start': <int>[0, 0],
    };
    expect(
      () => Im4Json.toDocument(<String, Object?>{...json, 'figures': figures}),
      refusedAt('document.figures[1].end'),
    );
    figures[1] = <String, Object?>{'type': 'blob'};
    expect(
      () => Im4Json.toDocument(<String, Object?>{...json, 'figures': figures}),
      refusedAt('document.figures[1].type'),
    );
  });

  test('a palette entry resolves to its colour', () {
    expect(Im4Palette.colorOfEntry(PaletteProfile.master8, 2).argb, 0xff000000);
    expect(
      Im4Palette.colorOfEntry(PaletteProfile.dynamicGlobal8, 0).argb,
      0xffffffff,
    );
    expect(
      () => Im4Palette.colorOfEntry(PaletteProfile.mono, 2),
      throwsA(isA<Im4InvalidInputException>()),
    );
  });

  test('a text font survives JSON, and regular text has no font key', () {
    final document = Im4Document(
      width: 64,
      height: 64,
      paletteProfile: PaletteProfile.master8,
      palette: const [0, 2],
      initialStyle: const Im4Style(strokeColor: 1),
      figures: const [
        Im4Text(
          origin: Im4Point(1, 1),
          fontSize: 8,
          align: Im4TextAlign.left,
          text: 'a',
          font: Im4TextFont(family: Im4FontFamily.monospace, italic: true),
          style: Im4Style(strokeColor: 1),
        ),
        Im4Text(
          origin: Im4Point(1, 20),
          fontSize: 8,
          align: Im4TextAlign.left,
          text: 'b',
          style: Im4Style(strokeColor: 1),
        ),
      ],
    );
    final json = Im4Json.fromDocument(document);
    final figures = json['figures']! as List<Object?>;
    expect((figures[0]! as Map)['font'], {
      'family': 'monospace',
      'bold': false,
      'italic': true,
    });
    expect((figures[1]! as Map).containsKey('font'), isFalse);
    final back = Im4Json.toDocument(json);
    expect(
      (back.figures[0] as Im4Text).font,
      const Im4TextFont(family: Im4FontFamily.monospace, italic: true),
    );
    expect(
      () => Im4Json.toDocument({
        ...json,
        'figures': [
          {
            ...(figures[0]! as Map),
            'font': {'family': 'fantasy'},
          },
        ],
      }),
      throwsA(isA<Im4InvalidInputException>()),
    );
  });
}
