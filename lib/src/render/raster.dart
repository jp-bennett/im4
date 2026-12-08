import 'dart:math' as math;
import 'dart:typed_data';

/// Fills polygons into an ARGB pixel buffer with the non-zero winding rule
/// and source-over blending. Coordinates are in pixels; a pixel's area is
/// `[x, x + 1) × [y, y + 1)`.
///
/// With anti-aliasing, each pixel row is sampled on [_subRows] scanlines
/// and the horizontal coverage of every span is exact. Without it, a pixel
/// is painted when its centre is inside.
final class Rasterizer {
  static const int _subRows = 5;

  final int width;
  final int height;
  final Uint32List argb;
  final bool antiAlias;
  final Float64List _cover;

  Rasterizer(this.width, this.height, this.argb, {required this.antiAlias})
    : _cover = Float64List(width + 1);

  /// Fills [polygons], each a closed polygon given as a flat `x, y` list.
  void fill(List<Float64List> polygons, int color) {
    if (color >>> 24 == 0) return;
    final edges = <_Edge>[];
    var minY = double.infinity;
    var maxY = double.negativeInfinity;
    for (final polygon in polygons) {
      final n = polygon.length >> 1;
      for (var i = 0; i < n; i++) {
        final j = i + 1 == n ? 0 : i + 1;
        final x0 = polygon[i * 2], y0 = polygon[i * 2 + 1];
        final x1 = polygon[j * 2], y1 = polygon[j * 2 + 1];
        if (y0 == y1 ||
            !(x0.isFinite && y0.isFinite && x1.isFinite && y1.isFinite)) {
          continue;
        }
        final edge = y0 < y1
            ? _Edge(x0, y0, x1, y1, 1)
            : _Edge(x1, y1, x0, y0, -1);
        edges.add(edge);
        minY = math.min(minY, edge.y0);
        maxY = math.max(maxY, edge.y1);
      }
    }
    if (edges.isEmpty) return;
    edges.sort((a, b) => a.y0.compareTo(b.y0));
    final firstRow = math.max(0, minY.floor());
    final lastRow = math.min(height, maxY.ceil());
    final active = <_Edge>[];
    final crossings = <_Crossing>[];
    var next = 0;
    final samples = antiAlias ? _subRows : 1;
    final weight = 1 / samples;
    for (var row = firstRow; row < lastRow; row++) {
      while (next < edges.length && edges[next].y0 < row + 1) {
        active.add(edges[next++]);
      }
      active.removeWhere((e) => e.y1 <= row);
      if (active.isEmpty) continue;
      var touchedMin = width;
      var touchedMax = -1;
      for (var s = 0; s < samples; s++) {
        final sy = row + (s + 0.5) / samples;
        crossings.clear();
        for (final e in active) {
          if (e.y0 <= sy && sy < e.y1) {
            crossings.add(_Crossing(e.xAt(sy), e.direction));
          }
        }
        if (crossings.length < 2) continue;
        crossings.sort((a, b) => a.x.compareTo(b.x));
        var winding = 0;
        double spanStart = 0;
        for (final c in crossings) {
          final before = winding;
          winding += c.direction;
          if (before == 0 && winding != 0) {
            spanStart = c.x;
          } else if (before != 0 && winding == 0) {
            final range = _addSpan(spanStart, c.x, weight);
            if (range != null) {
              touchedMin = math.min(touchedMin, range.$1);
              touchedMax = math.max(touchedMax, range.$2);
            }
          }
        }
      }
      final rowOffset = row * width;
      for (var x = touchedMin; x <= touchedMax; x++) {
        final coverage = _cover[x];
        if (coverage > 0) {
          _blend(rowOffset + x, color, coverage > 1 ? 1 : coverage);
          _cover[x] = 0;
        }
      }
    }
  }

  /// Fills whole pixels `[x0, x1) × [y0, y1)`.
  void fillRect(int x0, int y0, int x1, int y1, int color) {
    if (color >>> 24 == 0) return;
    x0 = math.max(0, x0);
    y0 = math.max(0, y0);
    x1 = math.min(width, x1);
    y1 = math.min(height, y1);
    for (var y = y0; y < y1; y++) {
      for (var x = x0; x < x1; x++) {
        _blend(y * width + x, color, 1);
      }
    }
  }

  (int, int)? _addSpan(double a, double b, double weight) {
    if (antiAlias) {
      a = a < 0 ? 0 : a;
      b = b > width ? width.toDouble() : b;
      if (b <= a) return null;
      final ia = a.floor();
      final ib = b.floor();
      if (ia == ib) {
        _cover[ia] += (b - a) * weight;
        return (ia, ia);
      }
      _cover[ia] += (ia + 1 - a) * weight;
      for (var i = ia + 1; i < ib; i++) {
        _cover[i] += weight;
      }
      if (ib < width && b > ib) _cover[ib] += (b - ib) * weight;
      return (ia, math.min(ib, width - 1));
    }
    final first = math.max(0, (a - 0.5).ceil());
    final last = math.min(width, (b - 0.5).ceil()) - 1;
    if (last < first) return null;
    for (var i = first; i <= last; i++) {
      _cover[i] = 1;
    }
    return (first, last);
  }

  void _blend(int index, int color, double coverage) {
    final sa = (color >>> 24) / 255 * coverage;
    if (sa >= 1) {
      argb[index] = color;
      return;
    }
    final dst = argb[index];
    final da = (dst >>> 24) / 255;
    final outA = sa + da * (1 - sa);
    if (outA <= 0) return;
    final dw = da * (1 - sa);
    int channel(int shift) {
      final s = (color >> shift) & 0xff;
      final d = (dst >> shift) & 0xff;
      return ((s * sa + d * dw) / outA).round().clamp(0, 255);
    }

    argb[index] =
        ((outA * 255).round().clamp(0, 255) << 24) |
        (channel(16) << 16) |
        (channel(8) << 8) |
        channel(0);
  }
}

final class _Edge {
  final double x0, y0, x1, y1;
  final int direction;
  final double _slope;

  _Edge(this.x0, this.y0, this.x1, this.y1, this.direction)
    : _slope = (x1 - x0) / (y1 - y0);

  double xAt(double y) => x0 + (y - y0) * _slope;
}

final class _Crossing {
  final double x;
  final int direction;

  const _Crossing(this.x, this.direction);
}
