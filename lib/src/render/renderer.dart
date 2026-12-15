import 'dart:math' as math;
import 'dart:typed_data';

import '../model.dart';
import '../palette.dart';
import '../types.dart';
import 'bitmap.dart';
import 'font.dart';
import 'raster.dart';

/// Draws im4 documents into bitmaps.
///
/// Coordinates name cells: a point `(x, y)` is the centre of cell `(x, y)`.
/// Strokes are [Im4Style.strokeWidth] cells wide, with square caps and
/// mitred joins (bevelled past a miter ratio of 4); fills use the non-zero
/// rule and are drawn before strokes. A rectangle is the parallelogram
/// first, third, second, and first + second − third. An ellipse has the axis
/// from first to second, and its other semi-axis is the distance of third
/// from that axis; under half a cell it is drawn as a line. A wave is a
/// quadratic curve whose midpoint lies [Im4Wave.depth] cells off the chord,
/// right of the direction from start to end. Raster layers paint whole cells.
///
/// Text is laid out in its area: lines break at spaces, or inside a word
/// wider than the area, and at line feeds. Each line box is
/// `ceil(fontSize × 1.209)` cells tall with the capitals centred, as in
/// Inter, whose cap height is 0.727 em. The fill colour paints the area
/// behind the lines and the stroke colour the glyphs.
///
/// Each text figure asks for an [Im4TextFont]. The renderer draws it with
/// the closest font it was given: the exact one; else the same family
/// without italic, then without bold, then neither, drawing in what is
/// missing (italic slanted 12°, bold thickened by 1/24 em); else the same
/// steps in sans. With no font at all, each character is a placeholder
/// block.
final class Im4Renderer {
  /// The regular sans font, used when [fonts] has nothing closer.
  final Im4Font? font;

  /// Fonts by the [Im4TextFont] they draw.
  final Map<Im4TextFont, Im4Font> fonts;

  /// Smooths edges; off, a pixel is painted when its centre is covered.
  final bool antiAlias;

  const Im4Renderer({this.font, this.fonts = const {}, this.antiAlias = true});

  _Face _faceFor(Im4TextFont want) {
    Im4Font? lookup(Im4FontFamily family, bool bold, bool italic) {
      final key = Im4TextFont(family: family, bold: bold, italic: italic);
      return fonts[key] ?? (key == Im4TextFont.regular ? font : null);
    }

    for (final family in {want.family, Im4FontFamily.sans}) {
      for (final (bold, italic) in [
        (want.bold, want.italic),
        (want.bold, false),
        (false, want.italic),
        (false, false),
      ]) {
        final found = lookup(family, bold, italic);
        if (found != null) {
          return _Face(
            found,
            fakeBold: want.bold && !bold,
            fakeItalic: want.italic && !italic,
          );
        }
      }
    }
    return const _Face(null);
  }

  static const double _miterLimit = 4;
  static const double _capHeight = 0.727;
  static const double _descent = 0.241;
  static const double _tolerance = 0.1;

  /// Height in cells of one line of text at [fontSize].
  static int lineHeightFor(int fontSize) =>
      (fontSize * (_capHeight + 2 * _descent)).ceil();

  /// Draws [document] with each cell [scale] × [scale] pixels.
  Im4Bitmap render(Im4Document document, {int scale = 1}) =>
      renderLayers([document], scale: scale);

  /// Draws [layers] in order, each over the ones before it, such as storm
  /// radar over a map. The first layer sets the size, with each of its cells
  /// [scale] × [scale] pixels; every later layer is scaled to cover it
  /// exactly. A layer without a background lets the layers below show.
  ///
  /// Throws [Im4InvalidInputException] when [layers] is empty or a layer's
  /// aspect ratio differs from the first's.
  Im4Bitmap renderLayers(List<Im4Document> layers, {int scale = 1}) {
    if (scale < 1 || scale > 64) {
      throw Im4InvalidInputException('Scale must be 1 to 64, not $scale');
    }
    if (layers.isEmpty) {
      throw const Im4InvalidInputException('No layers to draw');
    }
    final first = layers.first;
    final bitmap = Im4Bitmap(first.width * scale, first.height * scale);
    final raster = Rasterizer(
      bitmap.width,
      bitmap.height,
      bitmap.argb,
      antiAlias: antiAlias,
    );
    for (final layer in layers) {
      if (layer.width * first.height != layer.height * first.width) {
        throw Im4InvalidInputException(
          'A ${layer.width}x${layer.height} layer cannot cover a '
          '${first.width}x${first.height} one',
        );
      }
      final painter = _Painter(this, layer, bitmap.width / layer.width, raster);
      final background = painter.color(layer.backgroundColor);
      if (background != null) {
        raster.fillRect(0, 0, bitmap.width, bitmap.height, background);
      }
      for (final figure in layer.figures) {
        painter.figure(figure);
      }
    }
    return bitmap;
  }
}

final class _Painter {
  final Im4Renderer renderer;
  final Im4Document document;
  final double scale;
  final Rasterizer raster;

  _Painter(this.renderer, this.document, this.scale, this.raster);

  int? color(int? localIndex) {
    if (localIndex == null ||
        localIndex < 0 ||
        localIndex >= document.palette.length) {
      return null;
    }
    return profileColor(document.palette[localIndex]);
  }

  int? profileColor(int entry) {
    try {
      return Im4Palette.colorOfEntry(document.paletteProfile, entry).argb;
    } on ArgumentError {
      return null;
    }
  }

  /// The pixel position of the centre of cell ([x], [y]).
  (double, double) at(int x, int y) => ((x + 0.5) * scale, (y + 0.5) * scale);

  void figure(Im4Figure figure) {
    if (!figure.visible) return;
    switch (figure) {
      case Im4Dot(:final point, :final style):
        final stroke = color(style.strokeColor);
        if (stroke == null) return;
        final (x, y) = at(point.x, point.y);
        raster.fill([
          _ellipse(
            x,
            y,
            style.strokeWidth * scale / 2,
            style.strokeWidth * scale / 2,
            0,
          ),
        ], stroke);
      case Im4Line(:final start, :final end, :final style):
        final stroke = color(style.strokeColor);
        if (stroke == null) return;
        final (x0, y0) = at(start.x, start.y);
        final (x1, y1) = at(end.x, end.y);
        raster.fill(
          _stroke(Float64List.fromList([x0, y0, x1, y1]), style, closed: false),
          stroke,
        );
      case Im4Rect(:final first, :final second, :final third, :final style):
        final (ax, ay) = at(first.x, first.y);
        final (bx, by) = at(third.x, third.y);
        final (cx, cy) = at(second.x, second.y);
        _shape(
          Float64List.fromList([
            ax,
            ay,
            bx,
            by,
            cx,
            cy,
            ax + cx - bx,
            ay + cy - by,
          ]),
          style,
          closed: true,
        );
      case Im4Ellipse(:final first, :final second, :final third, :final style):
        final (ax, ay) = at(first.x, first.y);
        final (bx, by) = at(second.x, second.y);
        final (px, py) = at(third.x, third.y);
        final dx = bx - ax, dy = by - ay;
        final length = math.sqrt(dx * dx + dy * dy);
        if (length == 0) return;
        final mx = (ax + bx) / 2, my = (ay + by) / 2;
        final minor = ((px - mx) * -dy / length + (py - my) * dx / length)
            .abs();
        if (minor < 0.5 * scale) {
          _shape(Float64List.fromList([ax, ay, bx, by]), style, closed: false);
          return;
        }
        final outline = _ellipse(mx, my, length / 2, minor, math.atan2(dy, dx));
        _shape(
          outline,
          style,
          closed: true,
          smooth: Uint8List(outline.length >> 1)
            ..fillRange(0, outline.length >> 1, 1),
        );
      case Im4Path(:final points, :final closed, :final style):
        if (points.isEmpty) return;
        final flat = Float64List(points.length * 2);
        for (var i = 0; i < points.length; i++) {
          final (x, y) = at(points[i].x, points[i].y);
          flat[i * 2] = x;
          flat[i * 2 + 1] = y;
        }
        _shape(flat, style, closed: closed);
      case Im4Wave(
        :final start,
        :final end,
        :final depth,
        :final closed,
        :final style,
      ):
        final (x0, y0) = at(start.x, start.y);
        final (x1, y1) = at(end.x, end.y);
        final dx = x1 - x0, dy = y1 - y0;
        final length = math.sqrt(dx * dx + dy * dy);
        if (length == 0) return;
        // The curve's midpoint is halfway between the chord midpoint and
        // the control point, so the control point sits at twice the depth.
        final offset = depth * 2 * scale / length;
        final cx = (x0 + x1) / 2 - dy * offset;
        final cy = (y0 + y1) / 2 + dx * offset;
        final out = <double>[x0, y0];
        _quadratic(out, x0, y0, cx, cy, x1, y1);
        final points = out.length >> 1;
        _shape(
          Float64List.fromList(out),
          style,
          closed: closed,
          smooth: Uint8List(points)..fillRange(1, points - 1, 1),
        );
      case Im4Text():
        _text(figure);
      case Im4Group(:final figures):
        for (final child in figures) {
          this.figure(child);
        }
      case Im4RasterLayer(
        :final x,
        :final y,
        :final width,
        :final height,
        :final pixels,
        :final transparentColor,
      ):
        // Cell edges are rounded, so cells tile without gaps or overlaps
        // at any scale, including the fractional scales of layers.
        int edge(int cells) => (cells * scale).round();
        for (var row = 0; row < height; row++) {
          for (var col = 0; col < width; col++) {
            final value = pixels[row * width + col];
            if (value == transparentColor) continue;
            final c = profileColor(value);
            if (c == null) continue;
            raster.fillRect(
              edge(x + col),
              edge(y + row),
              edge(x + col + 1),
              edge(y + row + 1),
              c,
            );
          }
        }
    }
  }

  /// Fills the closed outline of [points], then strokes it.
  void _shape(
    Float64List points,
    Im4Style style, {
    required bool closed,
    Uint8List? smooth,
  }) {
    final fill = color(style.fillColor);
    if (fill != null) raster.fill([points], fill);
    final stroke = color(style.strokeColor);
    if (stroke != null) {
      raster.fill(
        _stroke(points, style, closed: closed, smooth: smooth),
        stroke,
      );
    }
  }

  /// The area a stroke covers, as polygons of one orientation, so the
  /// non-zero rule fills their union.
  ///
  /// Points marked in [smooth] lie inside a flattened curve, where the
  /// stroke follows the curve, so they get round joins instead of miters.
  List<Float64List> _stroke(
    Float64List input,
    Im4Style style, {
    required bool closed,
    Uint8List? smooth,
  }) {
    final h = style.strokeWidth * scale / 2;
    final xs = <double>[], ys = <double>[];
    final round = <bool>[];
    for (var i = 0; i < input.length; i += 2) {
      final isSmooth = smooth != null && smooth[i >> 1] != 0;
      if (xs.isNotEmpty && xs.last == input[i] && ys.last == input[i + 1]) {
        round[round.length - 1] = round.last && isSmooth;
        continue;
      }
      xs.add(input[i]);
      ys.add(input[i + 1]);
      round.add(isSmooth);
    }
    if (closed && xs.length > 1 && xs.first == xs.last && ys.first == ys.last) {
      xs.removeLast();
      ys.removeLast();
      round[0] = round[0] && round.removeLast();
    }
    final out = <Float64List>[];
    void add(List<double> polygon) {
      var area = 0.0;
      final n = polygon.length >> 1;
      for (var i = 0; i < n; i++) {
        final j = (i + 1) % n;
        area +=
            polygon[i * 2] * polygon[j * 2 + 1] -
            polygon[j * 2] * polygon[i * 2 + 1];
      }
      if (area.abs() < 1e-9) return;
      if (area > 0) {
        out.add(Float64List.fromList(polygon));
      } else {
        final reversed = Float64List(polygon.length);
        for (var i = 0; i < n; i++) {
          reversed[i * 2] = polygon[(n - 1 - i) * 2];
          reversed[i * 2 + 1] = polygon[(n - 1 - i) * 2 + 1];
        }
        out.add(reversed);
      }
    }

    final n = xs.length;
    if (n == 1) {
      // A zero-length open stroke shows its square caps.
      if (!closed && input.length >= 4) {
        add([
          xs[0] - h,
          ys[0] - h,
          xs[0] + h,
          ys[0] - h,
          xs[0] + h,
          ys[0] + h,
          xs[0] - h,
          ys[0] + h,
        ]);
      }
      return out;
    }
    final segments = closed ? n : n - 1;
    final ux = Float64List(segments), uy = Float64List(segments);
    for (var i = 0; i < segments; i++) {
      final j = (i + 1) % n;
      final dx = xs[j] - xs[i], dy = ys[j] - ys[i];
      final length = math.sqrt(dx * dx + dy * dy);
      ux[i] = dx / length;
      uy[i] = dy / length;
    }
    for (var i = 0; i < segments; i++) {
      final j = (i + 1) % n;
      var ax = xs[i], ay = ys[i], bx = xs[j], by = ys[j];
      if (!closed && i == 0) {
        ax -= ux[i] * h;
        ay -= uy[i] * h;
      }
      if (!closed && i == segments - 1) {
        bx += ux[i] * h;
        by += uy[i] * h;
      }
      final nx = -uy[i] * h, ny = ux[i] * h;
      add([
        ax + nx,
        ay + ny,
        bx + nx,
        by + ny,
        bx - nx,
        by - ny,
        ax - nx,
        ay - ny,
      ]);
    }
    for (var v = closed ? 0 : 1; v < (closed ? n : n - 1); v++) {
      final i0 = (v - 1 + segments) % segments;
      final i1 = v % segments;
      final cross = ux[i0] * uy[i1] - uy[i0] * ux[i1];
      if (cross.abs() < 1e-12) continue;
      final side = cross > 0 ? -1.0 : 1.0;
      final n0x = -uy[i0], n0y = ux[i0];
      final n1x = -uy[i1], n1y = ux[i1];
      final px = xs[v], py = ys[v];
      final a0x = px + n0x * h * side, a0y = py + n0y * h * side;
      final a1x = px + n1x * h * side, a1y = py + n1y * h * side;
      if (round[v]) {
        final from = math.atan2(a0y - py, a0x - px);
        var sweep = math.atan2(a1y - py, a1x - px) - from;
        if (sweep > math.pi) sweep -= 2 * math.pi;
        if (sweep < -math.pi) sweep += 2 * math.pi;
        final steps = math.max(1, (sweep.abs() / _arcStep(h)).ceil());
        add([
          px,
          py,
          for (var k = 0; k <= steps; k++) ...[
            px + h * math.cos(from + sweep * k / steps),
            py + h * math.sin(from + sweep * k / steps),
          ],
        ]);
        continue;
      }
      final sx = n0x + n1x, sy = n0y + n1y;
      final sum2 = sx * sx + sy * sy;
      if (sum2 > 1e-12 && 2 / math.sqrt(sum2) <= Im4Renderer._miterLimit) {
        final k = 2 * h / sum2 * side;
        add([px, py, a0x, a0y, px + sx * k, py + sy * k, a1x, a1y]);
      } else {
        add([px, py, a0x, a0y, a1x, a1y]);
      }
    }
    return out;
  }

  /// The angle step that keeps an arc of [radius] within the tolerance.
  static double _arcStep(double radius) => radius <= Im4Renderer._tolerance
      ? math.pi / 4
      : 2 * math.acos(1 - Im4Renderer._tolerance / radius);

  Float64List _ellipse(double cx, double cy, double a, double b, double angle) {
    // A multiple of four keeps the outline symmetric about both axes.
    final count = math.max(
      8,
      (2 * math.pi / _arcStep(math.max(a, b)) / 4).ceil() * 4,
    );
    final cos = math.cos(angle), sin = math.sin(angle);
    final out = Float64List(count * 2);
    for (var i = 0; i < count; i++) {
      final t = 2 * math.pi * i / count;
      final ex = a * math.cos(t), ey = b * math.sin(t);
      out[i * 2] = cx + ex * cos - ey * sin;
      out[i * 2 + 1] = cy + ex * sin + ey * cos;
    }
    return out;
  }

  /// Appends a quadratic curve to [out], which ends at its start point.
  static void _quadratic(
    List<double> out,
    double x0,
    double y0,
    double cx,
    double cy,
    double x1,
    double y1,
  ) {
    final ddx = x0 - 2 * cx + x1, ddy = y0 - 2 * cy + y1;
    final dd = math.sqrt(ddx * ddx + ddy * ddy);
    final count = math.max(
      1,
      math.sqrt(dd / (8 * Im4Renderer._tolerance)).ceil(),
    );
    for (var i = 1; i <= count; i++) {
      final t = i / count, u = 1 - t;
      out
        ..add(u * u * x0 + 2 * u * t * cx + t * t * x1)
        ..add(u * u * y0 + 2 * u * t * cy + t * t * y1);
    }
  }

  void _text(Im4Text text) {
    final stroke = color(text.style.strokeColor);
    final fill = color(text.style.fillColor);
    if (stroke == null && fill == null) return;
    final face = renderer._faceFor(text.font);
    final font = face.font;
    final size = text.fontSize.toDouble();
    final width = text.resolvedWidth(document.width).toDouble();
    final lines = _TextLayout(face, size, width).lines(text.text);
    final lineHeight = Im4Renderer.lineHeightFor(text.fontSize).toDouble();
    final left = text.origin.x + 0.5;
    final top = text.origin.y + 0.5;
    if (fill != null) {
      final x0 = left * scale, y0 = top * scale;
      final x1 = (left + width) * scale;
      final y1 = (top + lines.length * lineHeight) * scale;
      raster.fill([
        Float64List.fromList([x0, y0, x1, y0, x1, y1, x0, y1]),
      ], fill);
    }
    if (stroke == null) return;
    final polygons = <Float64List>[];
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final shift = switch (text.align) {
        Im4TextAlign.left => 0.0,
        Im4TextAlign.center => (width - line.width) / 2,
        Im4TextAlign.right => width - line.width,
      };
      final baseline =
          top +
          i * lineHeight +
          lineHeight / 2 +
          Im4Renderer._capHeight * size / 2;
      var pen = left + shift;
      for (final codePoint in line.codePoints) {
        final advance = face.advance(codePoint, size);
        if (!_TextLayout.isSpace(codePoint)) {
          if (font == null) {
            final x0 = (pen + advance * 0.1) * scale;
            final x1 = (pen + advance * 0.9) * scale;
            final y0 = (baseline - Im4Renderer._capHeight * size) * scale;
            final y1 = baseline * scale;
            polygons.add(
              Float64List.fromList([x0, y0, x1, y0, x1, y1, x0, y1]),
            );
          } else {
            _glyph(
              polygons,
              face,
              font.glyphFor(codePoint),
              pen,
              baseline,
              size,
            );
          }
        }
        pen += advance;
      }
    }
    raster.fill(polygons, stroke);
  }

  void _glyph(
    List<Float64List> out,
    _Face face,
    int glyph,
    double penX,
    double baseline,
    double size,
  ) {
    final font = face.font!;
    final k = size / font.unitsPerEm;
    final slant = face.fakeItalic ? _Face.slant : 0.0;
    // A fake bold is the glyph drawn at the corners of a square of the
    // bold strength, which thickens strokes in both directions.
    final strength = font.unitsPerEm * _Face.boldStrength;
    final offsets = face.fakeBold
        ? const [(0.0, 0.0), (1.0, 0.0), (0.0, 1.0), (1.0, 1.0)]
        : const [(0.0, 0.0)];
    for (final (ox, oy) in offsets) {
      _outline(out, font.outlineOf(glyph), (x, y) {
        final fx = x + ox * strength, fy = y + oy * strength;
        return (
          (penX + (fx + fy * slant) * k) * scale,
          (baseline - fy * k) * scale,
        );
      });
    }
  }

  /// Flattens TrueType [contours] into [out], placing each point with [at].
  void _outline(
    List<Float64List> out,
    List<Float64List> contours,
    (double, double) Function(double x, double y) at,
  ) {
    double px(double x, double y) => at(x, y).$1;
    double py(double x, double y) => at(x, y).$2;
    for (final contour in contours) {
      final n = contour.length ~/ 3;
      if (n < 2) continue;
      // Between two off-curve points lies an implied on-curve point at
      // their midpoint; with those added, start from an on-curve point.
      final xs = <double>[], ys = <double>[], on = <bool>[];
      for (var i = 0; i < n; i++) {
        final j = (i + 1) % n;
        xs.add(contour[i * 3]);
        ys.add(contour[i * 3 + 1]);
        on.add(contour[i * 3 + 2] != 0);
        if (contour[i * 3 + 2] == 0 && contour[j * 3 + 2] == 0) {
          xs.add((contour[i * 3] + contour[j * 3]) / 2);
          ys.add((contour[i * 3 + 1] + contour[j * 3 + 1]) / 2);
          on.add(true);
        }
      }
      final m = xs.length;
      final start = on.indexOf(true);
      var lastX = xs[start], lastY = ys[start];
      final path = <double>[px(lastX, lastY), py(lastX, lastY)];
      int? control;
      for (var k = 1; k <= m; k++) {
        final i = (start + k) % m;
        if (!on[i]) {
          control = i;
          continue;
        }
        if (control != null) {
          _quadratic(
            path,
            px(lastX, lastY),
            py(lastX, lastY),
            px(xs[control], ys[control]),
            py(xs[control], ys[control]),
            px(xs[i], ys[i]),
            py(xs[i], ys[i]),
          );
          control = null;
        } else if (k < m) {
          path
            ..add(px(xs[i], ys[i]))
            ..add(py(xs[i], ys[i]));
        }
        lastX = xs[i];
        lastY = ys[i];
      }
      out.add(Float64List.fromList(path));
    }
  }
}

final class _Line {
  final List<int> codePoints;

  /// Width in cells, without trailing spaces.
  final double width;

  const _Line(this.codePoints, this.width);
}

/// A font as drawn: the bold and italic it lacks are drawn in.
final class _Face {
  /// Null draws placeholder blocks.
  final Im4Font? font;
  final bool fakeBold;
  final bool fakeItalic;

  /// Bold strength in em, as FreeType's emboldening uses.
  static const double boldStrength = 1 / 24;

  /// tan 12°.
  static const double slant = 0.2126;

  const _Face(this.font, {this.fakeBold = false, this.fakeItalic = false});

  /// Advance of [codePoint] in cells; without a font, a fixed estimate.
  double advance(int codePoint, double size) {
    final font = this.font;
    final base = font == null
        ? size * (_TextLayout.isSpace(codePoint) ? 0.28 : 0.55)
        : font.advanceOf(font.glyphFor(codePoint)) * size / font.unitsPerEm;
    return fakeBold ? base + size * boldStrength : base;
  }
}

final class _TextLayout {
  final _Face face;
  final double size;
  final double width;

  _TextLayout(this.face, this.size, this.width);

  static bool isSpace(int c) =>
      c == 0x20 ||
      c == 0x09 ||
      c == 0xa0 ||
      c == 0x3000 ||
      (c >= 0x2000 && c <= 0x200b);

  List<_Line> lines(String text) {
    final out = <_Line>[];
    for (final paragraph in text.split('\n')) {
      _wrap(paragraph.runes.where((c) => c != 0x0d).toList(), out);
    }
    return out;
  }

  void _wrap(List<int> codePoints, List<_Line> out) {
    var line = <int>[];
    var lineWidth = 0.0; // including trailing spaces
    var inkWidth = 0.0; // without them
    var hasInk = false;
    void push() {
      out.add(_Line(line, inkWidth));
      line = <int>[];
      lineWidth = inkWidth = 0;
      hasInk = false;
    }

    var i = 0;
    while (i < codePoints.length) {
      if (isSpace(codePoints[i])) {
        line.add(codePoints[i]);
        lineWidth += face.advance(codePoints[i], size);
        i++;
        continue;
      }
      var end = i;
      var wordWidth = 0.0;
      while (end < codePoints.length && !isSpace(codePoints[end])) {
        wordWidth += face.advance(codePoints[end], size);
        end++;
      }
      if (hasInk && lineWidth + wordWidth > width + 1e-9) push();
      if (lineWidth + wordWidth <= width + 1e-9) {
        line.addAll(codePoints.sublist(i, end));
        lineWidth += wordWidth;
        inkWidth = lineWidth;
        hasInk = true;
      } else {
        // Wider than the area: break inside the word.
        for (var k = i; k < end; k++) {
          final a = face.advance(codePoints[k], size);
          if (hasInk && lineWidth + a > width + 1e-9) push();
          line.add(codePoints[k]);
          lineWidth += a;
          inkWidth = lineWidth;
          hasInk = true;
        }
      }
      i = end;
    }
    push();
  }
}
