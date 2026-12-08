// Draws a document to a PNG file:
//
//   dart run example/render.dart out.png [font.ttf]
//
// Without a font, text is drawn as placeholder blocks.

import 'dart:io';

import 'package:im4/im4.dart';

void main(List<String> args) {
  final path = args.isEmpty ? 'im4.png' : args[0];
  final font = args.length > 1
      ? Im4Font.parse(File(args[1]).readAsBytesSync())
      : null;

  const profile = PaletteProfile.master8;
  final document = Im4Document(
    width: 64,
    height: 48,
    paletteProfile: profile,
    palette: [
      Im4Palette.whiteIndexFor(profile),
      Im4Palette.blackIndexFor(profile),
      3,
    ],
    backgroundColor: 0,
    initialStyle: const Im4Style(strokeColor: 1),
    figures: [
      Im4Ellipse(
        first: const Im4Point(8, 16),
        second: const Im4Point(56, 16),
        third: const Im4Point(32, 6),
        style: const Im4Style(fillColor: 2, strokeColor: 1, strokeWidth: 2),
      ),
      Im4Text(
        origin: const Im4Point(0, 30),
        width: 64,
        fontSize: 12,
        align: Im4TextAlign.center,
        text: 'im4',
        style: const Im4Style(strokeColor: 1),
      ),
    ],
  );

  final bitmap = Im4Renderer(font: font).render(document, scale: 4);
  File(path).writeAsBytesSync(bitmap.toPng());
  print('Wrote ${bitmap.width}×${bitmap.height} pixels to $path');
}
