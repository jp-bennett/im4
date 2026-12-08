import 'dart:typed_data';

import '../color.dart';

/// A rendered image: [width] × [height] pixels, row by row from the top
/// left, each a non-premultiplied ARGB colour. Unpainted pixels are
/// transparent.
final class Im4Bitmap {
  final int width;
  final int height;
  final Uint32List argb;

  Im4Bitmap(this.width, this.height) : argb = Uint32List(width * height);

  Im4Color pixelAt(int x, int y) => Im4Color(argb[y * width + x]);

  /// The pixels as RGBA bytes, the layout of a canvas `ImageData` or a
  /// `CGImage` with non-premultiplied alpha last.
  Uint8List toRgba() {
    final out = Uint8List(argb.length * 4);
    for (var i = 0; i < argb.length; i++) {
      final c = argb[i];
      out[i * 4] = (c >> 16) & 0xff;
      out[i * 4 + 1] = (c >> 8) & 0xff;
      out[i * 4 + 2] = c & 0xff;
      out[i * 4 + 3] = (c >> 24) & 0xff;
    }
    return out;
  }

  /// The image as a PNG file.
  ///
  /// The pixel data is stored without compression, which keeps the encoder
  /// small and portable; recompress the file if its size matters.
  Uint8List toPng() {
    final rgba = toRgba();
    final rowBytes = width * 4;
    final raw = Uint8List(height * (rowBytes + 1));
    for (var y = 0; y < height; y++) {
      raw.setRange(
        y * (rowBytes + 1) + 1,
        (y + 1) * (rowBytes + 1),
        rgba,
        y * rowBytes,
      );
    }
    final header = ByteData(13)
      ..setUint32(0, width)
      ..setUint32(4, height)
      ..setUint8(8, 8)
      ..setUint8(9, 6);
    final out = BytesBuilder(copy: false)
      ..add(const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
    _chunk(out, 'IHDR', header.buffer.asUint8List());
    _chunk(out, 'IDAT', _storedZlib(raw));
    _chunk(out, 'IEND', Uint8List(0));
    return out.takeBytes();
  }

  static void _chunk(BytesBuilder out, String type, Uint8List data) {
    final typed = Uint8List(4 + data.length)
      ..setAll(0, type.codeUnits)
      ..setAll(4, data);
    out
      ..add((ByteData(4)..setUint32(0, data.length)).buffer.asUint8List())
      ..add(typed)
      ..add((ByteData(4)..setUint32(0, _crc32(typed))).buffer.asUint8List());
  }

  static Uint8List _storedZlib(Uint8List data) {
    const maxBlock = 0xffff;
    final blocks = data.isEmpty ? 1 : (data.length + maxBlock - 1) ~/ maxBlock;
    final out = BytesBuilder(copy: false)..add(const [0x78, 0x01]);
    for (var i = 0; i < blocks; i++) {
      final start = i * maxBlock;
      final end = start + maxBlock < data.length
          ? start + maxBlock
          : data.length;
      final length = end - start;
      out
        ..addByte(i == blocks - 1 ? 1 : 0)
        ..add([
          length & 0xff,
          length >> 8,
          ~length & 0xff,
          (~length >> 8) & 0xff,
        ])
        ..add(Uint8List.sublistView(data, start, end));
    }
    var a = 1, b = 0;
    for (final byte in data) {
      a = (a + byte) % 65521;
      b = (b + a) % 65521;
    }
    out.add((ByteData(4)..setUint32(0, (b << 16) | a)).buffer.asUint8List());
    return out.takeBytes();
  }

  static final Uint32List _crcTable = () {
    final table = Uint32List(256);
    for (var n = 0; n < 256; n++) {
      var c = n;
      for (var k = 0; k < 8; k++) {
        c = c & 1 != 0 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
      }
      table[n] = c;
    }
    return table;
  }();

  static int _crc32(Uint8List data) {
    var crc = 0xffffffff;
    for (final byte in data) {
      crc = _crcTable[(crc ^ byte) & 0xff] ^ (crc >>> 8);
    }
    return (crc ^ 0xffffffff) & 0xffffffff;
  }
}
