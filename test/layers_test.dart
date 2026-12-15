import 'dart:typed_data';

import 'package:im4/im4.dart';
import 'package:im4/src/sha256.dart';
import 'package:test/test.dart';

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Uint8List _fromHex(String hex) => Uint8List.fromList([
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);

const _codec = Im4Codec();
const _sharp = Im4Renderer(antiAlias: false);
const _profile = PaletteProfile.master8;
final int _white = Im4Palette.whiteIndexFor(_profile);
final int _black = Im4Palette.blackIndexFor(_profile);
const int _red = 3; // master8 entry 3
int _argb(int entry) => Im4Palette.colorOfEntry(_profile, entry).argb;

Im4Document _layer(
  int width,
  int height, {
  int? background,
  List<Im4Figure> figures = const [],
}) => Im4Document(
  mode: figures.any((f) => f is Im4RasterLayer)
      ? Im4Mode.mixed
      : Im4Mode.vector,
  width: width,
  height: height,
  paletteProfile: _profile,
  palette: [_white, _black],
  backgroundColor: background,
  initialStyle: const Im4Style(strokeColor: 1),
  figures: figures,
);

Im4RasterLayer _cells(int width, int height, List<int> pixels) =>
    Im4RasterLayer(
      x: 0,
      y: 0,
      width: width,
      height: height,
      pixels: pixels,
      transparentColor: _white,
    );

void main() {
  group('sha256', () {
    // Reference digests from Python's hashlib. The patterned messages are
    // bytes i % 251, at lengths around the 55/56/64-byte padding boundaries.
    final cases = <String, (Uint8List, String)>{
      'empty': (
        Uint8List(0),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      ),
      'abc': (
        Uint8List.fromList('abc'.codeUnits),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      ),
      'FIPS two-block message': (
        Uint8List.fromList(
          'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'.codeUnits,
        ),
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
      ),
    };
    const patterned = <int, String>{
      55: '463eb28e72f82e0a96c0a4cc53690c571281131f672aa229e0d45ae59b598b59',
      56: 'da2ae4d6b36748f2a318f23e7ab1dfdf45acdc9d049bd80e59de82a60895f562',
      63: '29af2686fd53374a36b0846694cc342177e428d1647515f078784d69cdb9e488',
      64: 'fdeab9acf3710362bd2658cdc9a29e8f9c757fcf9811603a8c447cd1d9151108',
      65: '4bfd2c8b6f1eec7a2afeb48b934ee4b2694182027e6d0fc075074f2fabb31781',
      1000: '4e4c294b331f7a2099a379bec34b9f9fc03dc46ab465d998f4d683da53487e6d',
    };
    for (final MapEntry(key: name, value: (message, digest)) in cases.entries) {
      test(name, () => expect(_hex(sha256(message)), digest));
    }
    for (final MapEntry(key: length, value: digest) in patterned.entries) {
      test('$length patterned bytes', () {
        final message = Uint8List.fromList([
          for (var i = 0; i < length; i++) i % 251,
        ]);
        expect(_hex(sha256(message)), digest);
      });
    }
  });

  group('baseId', () {
    // Five dots on a 16 x 16 master8 canvas; END fits in its own byte.
    const shortest = '088fd75808511445';

    test('is the first 4 bytes of SHA-256 of the shortest form', () {
      // 0xc5f7baf2 from Python's hashlib; its top bit is set, so this also
      // checks the value comes back unsigned.
      expect(_codec.baseId(_fromHex(shortest)), 0xc5f7baf2);
    });

    test('is the same with the optional END byte present', () {
      expect(_codec.baseId(_fromHex('${shortest}00')), 0xc5f7baf2);
    });

    test('rejects bytes that are not one document', () {
      expect(
        () => _codec.baseId(_fromHex('${shortest}0000')),
        throwsA(isA<Im4InvalidPayloadException>()),
      );
    });
  });

  group('renderLayers', () {
    test('scales a later layer to cover the first', () {
      final base = _layer(4, 4, background: 0);
      final update = _layer(
        2,
        2,
        figures: [
          _cells(2, 2, [_red, _white, _white, _white]),
        ],
      );
      final bitmap = _sharp.renderLayers([base, update], scale: 2);
      expect((bitmap.width, bitmap.height), (8, 8));
      // The update's cell (0, 0) covers base pixels 0..3 in each direction.
      expect(bitmap.pixelAt(0, 0), _argb(_red));
      expect(bitmap.pixelAt(3, 3), _argb(_red));
      expect(bitmap.pixelAt(4, 3), _argb(_white));
      expect(bitmap.pixelAt(3, 4), _argb(_white));
    });

    test('a layer without a background lets the layers below show', () {
      final base = _layer(
        2,
        2,
        background: 0,
        figures: [
          _cells(2, 2, [_black, _black, _black, _black]),
        ],
      );
      final update = _layer(
        2,
        2,
        figures: [
          _cells(2, 2, [_red, _white, _white, _white]),
        ],
      );
      final bitmap = _sharp.renderLayers([base, update]);
      expect(bitmap.pixelAt(0, 0), _argb(_red));
      expect(bitmap.pixelAt(1, 0), _argb(_black));
      expect(bitmap.pixelAt(1, 1), _argb(_black));
    });

    test('a layer with a background covers the layers below', () {
      final base = _layer(
        2,
        2,
        figures: [
          _cells(2, 2, [_black, _black, _black, _black]),
        ],
      );
      final bitmap = _sharp.renderLayers([base, _layer(2, 2, background: 0)]);
      for (var y = 0; y < 2; y++) {
        for (var x = 0; x < 2; x++) {
          expect(bitmap.pixelAt(x, y), _argb(_white), reason: '($x, $y)');
        }
      }
    });

    test('raster cells tile without gaps at a fractional scale', () {
      // A 2 x 2 layer over a 3 x 3 one: cells are 1.5 pixels wide, with
      // edges rounded to pixels 0, 2 and 3.
      final base = _layer(3, 3, background: 0);
      final update = _layer(
        2,
        2,
        figures: [
          _cells(2, 2, [_red, _black, _black, _red]),
        ],
      );
      final bitmap = _sharp.renderLayers([base, update]);
      const expected = [
        [_red, _red, -1],
        [_red, _red, -1],
        [-1, -1, _red],
      ];
      for (var y = 0; y < 3; y++) {
        for (var x = 0; x < 3; x++) {
          final entry = expected[y][x] == -1 ? _black : expected[y][x];
          expect(bitmap.pixelAt(x, y), _argb(entry), reason: '($x, $y)');
        }
      }
    });

    test('render draws exactly what one layer draws', () {
      final document = _layer(
        4,
        4,
        background: 0,
        figures: [
          const Im4Line(
            start: Im4Point(0, 0),
            end: Im4Point(3, 2),
            style: Im4Style(strokeColor: 1),
          ),
        ],
      );
      const renderer = Im4Renderer();
      expect(
        renderer.render(document, scale: 3).argb,
        renderer.renderLayers([document], scale: 3).argb,
      );
    });

    test('rejects a layer whose aspect ratio differs', () {
      expect(
        () => _sharp.renderLayers([_layer(4, 4), _layer(4, 2)]),
        throwsA(isA<Im4InvalidInputException>()),
      );
    });

    test('rejects an empty list', () {
      expect(
        () => _sharp.renderLayers(const []),
        throwsA(isA<Im4InvalidInputException>()),
      );
    });
  });
}
