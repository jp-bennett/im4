import 'package:im4/im4.dart';

void main() {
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
  print('${bytes.length} bytes, ${decoded.figures.length} figure');
}
