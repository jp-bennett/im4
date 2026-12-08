import 'dart:typed_data';

import '../types.dart';

/// A TrueType font with `glyf` outlines, used to draw text figures.
///
/// Only what drawing needs is read: the character map, advance widths and
/// glyph outlines. Kerning, ligatures and hinting are ignored. A variable
/// font draws its default instance.
final class Im4Font {
  final ByteData _data;
  final int _glyf;
  final int _loca;
  final bool _longLoca;
  final int _hmtx;
  final int _numberOfHMetrics;
  final int _numGlyphs;
  final int _cmap;
  final int _cmapFormat;

  /// Font units per em.
  final int unitsPerEm;

  final Map<int, List<Float64List>> _outlines = {};

  Im4Font._(
    this._data, {
    required int glyf,
    required int loca,
    required bool longLoca,
    required int hmtx,
    required int numberOfHMetrics,
    required int numGlyphs,
    required int cmap,
    required int cmapFormat,
    required this.unitsPerEm,
  }) : _glyf = glyf,
       _loca = loca,
       _longLoca = longLoca,
       _hmtx = hmtx,
       _numberOfHMetrics = numberOfHMetrics,
       _numGlyphs = numGlyphs,
       _cmap = cmap,
       _cmapFormat = cmapFormat;

  /// Reads a font from the bytes of a `.ttf` file.
  ///
  /// Throws [Im4InvalidInputException] for anything else, including fonts
  /// with CFF outlines (`.otf`) and font collections.
  factory Im4Font.parse(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    try {
      final tables = <String, int>{};
      final numTables = data.getUint16(4);
      for (var i = 0; i < numTables; i++) {
        final record = 12 + i * 16;
        final tag = String.fromCharCodes(bytes, record, record + 4);
        tables[tag] = data.getUint32(record + 8);
      }
      for (final tag in const ['head', 'hhea', 'hmtx', 'maxp', 'cmap']) {
        if (!tables.containsKey(tag)) {
          throw Im4InvalidInputException('Font has no $tag table');
        }
      }
      if (!tables.containsKey('glyf') || !tables.containsKey('loca')) {
        throw const Im4InvalidInputException(
          'Font has no TrueType outlines (glyf)',
        );
      }
      final head = tables['head']!;
      final cmap = _pickCmap(data, tables['cmap']!);
      if (cmap == null) {
        throw const Im4InvalidInputException('Font has no Unicode cmap');
      }
      return Im4Font._(
        data,
        glyf: tables['glyf']!,
        loca: tables['loca']!,
        longLoca: data.getInt16(head + 50) != 0,
        hmtx: tables['hmtx']!,
        numberOfHMetrics: data.getUint16(tables['hhea']! + 34),
        numGlyphs: data.getUint16(tables['maxp']! + 4),
        cmap: cmap.$1,
        cmapFormat: cmap.$2,
        unitsPerEm: data.getUint16(head + 18),
      );
    } on ArgumentError {
      // RangeError in the VM, ArgumentError from a JavaScript DataView.
      throw const Im4InvalidInputException('Font file is truncated');
    }
  }

  static (int, int)? _pickCmap(ByteData data, int cmap) {
    final count = data.getUint16(cmap + 2);
    (int, int)? best;
    var bestRank = 0;
    for (var i = 0; i < count; i++) {
      final record = cmap + 4 + i * 8;
      final platform = data.getUint16(record);
      final encoding = data.getUint16(record + 2);
      final offset = cmap + data.getUint32(record + 4);
      final format = data.getUint16(offset);
      final unicode =
          platform == 0 || (platform == 3 && (encoding == 1 || encoding == 10));
      if (!unicode) continue;
      final rank = switch (format) {
        12 => 2,
        4 => 1,
        _ => 0,
      };
      if (rank > bestRank) {
        best = (offset, format);
        bestRank = rank;
      }
    }
    return best;
  }

  /// The glyph for [codePoint], or 0 (the missing glyph) when there is none.
  int glyphFor(int codePoint) {
    try {
      return _cmapFormat == 12 ? _lookup12(codePoint) : _lookup4(codePoint);
    } on ArgumentError {
      return 0;
    }
  }

  int _lookup12(int codePoint) {
    final groups = _data.getUint32(_cmap + 12);
    var low = 0;
    var high = groups - 1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      final group = _cmap + 16 + mid * 12;
      final start = _data.getUint32(group);
      final end = _data.getUint32(group + 4);
      if (codePoint < start) {
        high = mid - 1;
      } else if (codePoint > end) {
        low = mid + 1;
      } else {
        return _data.getUint32(group + 8) + codePoint - start;
      }
    }
    return 0;
  }

  int _lookup4(int codePoint) {
    if (codePoint > 0xffff) return 0;
    final segments = _data.getUint16(_cmap + 6) >> 1;
    final ends = _cmap + 14;
    final starts = ends + segments * 2 + 2;
    final deltas = starts + segments * 2;
    final rangeOffsets = deltas + segments * 2;
    for (var i = 0; i < segments; i++) {
      if (_data.getUint16(ends + i * 2) < codePoint) continue;
      final start = _data.getUint16(starts + i * 2);
      if (start > codePoint) return 0;
      final delta = _data.getInt16(deltas + i * 2);
      final rangeOffset = _data.getUint16(rangeOffsets + i * 2);
      if (rangeOffset == 0) return (codePoint + delta) & 0xffff;
      final address =
          rangeOffsets + i * 2 + rangeOffset + (codePoint - start) * 2;
      final glyph = _data.getUint16(address);
      return glyph == 0 ? 0 : (glyph + delta) & 0xffff;
    }
    return 0;
  }

  /// Advance width of [glyph] in font units.
  int advanceOf(int glyph) {
    final index = glyph < _numberOfHMetrics ? glyph : _numberOfHMetrics - 1;
    return _data.getUint16(_hmtx + index * 4);
  }

  /// Contours of [glyph] in font units, y up, each a flat list of
  /// `x, y, onCurve` triples (onCurve is 1 or 0), as stored in the font.
  List<Float64List> outlineOf(int glyph) =>
      _outlines[glyph] ??= _readGlyph(glyph, 0);

  int _glyphOffset(int glyph) => _longLoca
      ? _data.getUint32(_loca + glyph * 4)
      : _data.getUint16(_loca + glyph * 2) * 2;

  List<Float64List> _readGlyph(int glyph, int depth) {
    if (glyph < 0 || glyph >= _numGlyphs || depth > 8) return const [];
    try {
      final start = _glyphOffset(glyph);
      final end = _glyphOffset(glyph + 1);
      if (end <= start) return const [];
      final offset = _glyf + start;
      final contours = _data.getInt16(offset);
      return contours >= 0
          ? _readSimple(offset, contours)
          : _readComposite(offset, depth);
    } on ArgumentError {
      return const [];
    }
  }

  List<Float64List> _readSimple(int offset, int contourCount) {
    final endPoints = <int>[
      for (var i = 0; i < contourCount; i++)
        _data.getUint16(offset + 10 + i * 2),
    ];
    if (endPoints.isEmpty) return const [];
    final points = endPoints.last + 1;
    var p = offset + 10 + contourCount * 2;
    p += 2 + _data.getUint16(p);
    final flags = Uint8List(points);
    for (var i = 0; i < points;) {
      final flag = _data.getUint8(p++);
      flags[i++] = flag;
      if (flag & 8 != 0) {
        var repeat = _data.getUint8(p++);
        while (repeat-- > 0 && i < points) {
          flags[i++] = flag;
        }
      }
    }
    final xs = Float64List(points);
    final ys = Float64List(points);
    var value = 0;
    for (var i = 0; i < points; i++) {
      final flag = flags[i];
      if (flag & 2 != 0) {
        final delta = _data.getUint8(p++);
        value += flag & 16 != 0 ? delta : -delta;
      } else if (flag & 16 == 0) {
        value += _data.getInt16(p);
        p += 2;
      }
      xs[i] = value.toDouble();
    }
    value = 0;
    for (var i = 0; i < points; i++) {
      final flag = flags[i];
      if (flag & 4 != 0) {
        final delta = _data.getUint8(p++);
        value += flag & 32 != 0 ? delta : -delta;
      } else if (flag & 32 == 0) {
        value += _data.getInt16(p);
        p += 2;
      }
      ys[i] = value.toDouble();
    }
    final result = <Float64List>[];
    var first = 0;
    for (final last in endPoints) {
      final count = last - first + 1;
      if (count > 0) {
        final contour = Float64List(count * 3);
        for (var i = 0; i < count; i++) {
          contour[i * 3] = xs[first + i];
          contour[i * 3 + 1] = ys[first + i];
          contour[i * 3 + 2] = flags[first + i] & 1 != 0 ? 1 : 0;
        }
        result.add(contour);
      }
      first = last + 1;
    }
    return result;
  }

  List<Float64List> _readComposite(int offset, int depth) {
    final result = <Float64List>[];
    var p = offset + 10;
    while (true) {
      final flags = _data.getUint16(p);
      final component = _data.getUint16(p + 2);
      p += 4;
      double dx;
      double dy;
      if (flags & 1 != 0) {
        dx = _data.getInt16(p).toDouble();
        dy = _data.getInt16(p + 2).toDouble();
        p += 4;
      } else {
        dx = _data.getInt8(p).toDouble();
        dy = _data.getInt8(p + 1).toDouble();
        p += 2;
      }
      // Point-matched placement (args are point numbers) is rare; such a
      // component is drawn unshifted.
      if (flags & 2 == 0) dx = dy = 0;
      var a = 1.0, b = 0.0, c = 0.0, d = 1.0;
      double f2dot14(int at) => _data.getInt16(at) / 16384;
      if (flags & 8 != 0) {
        a = d = f2dot14(p);
        p += 2;
      } else if (flags & 0x40 != 0) {
        a = f2dot14(p);
        d = f2dot14(p + 2);
        p += 4;
      } else if (flags & 0x80 != 0) {
        a = f2dot14(p);
        b = f2dot14(p + 2);
        c = f2dot14(p + 4);
        d = f2dot14(p + 6);
        p += 8;
      }
      for (final contour in _readGlyph(component, depth + 1)) {
        final moved = Float64List.fromList(contour);
        for (var i = 0; i < moved.length; i += 3) {
          final x = contour[i];
          final y = contour[i + 1];
          moved[i] = a * x + c * y + dx;
          moved[i + 1] = b * x + d * y + dy;
        }
        result.add(moved);
      }
      if (flags & 0x20 == 0) break;
    }
    return result;
  }
}
