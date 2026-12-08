import 'dart:math' as math;

import 'types.dart';

enum Im4Mode { vector, mixed, raster, reserved }

class Im4Point {
  final int x;
  final int y;

  const Im4Point(this.x, this.y);

  Im4Point translated(int dx, int dy) => Im4Point(x + dx, y + dy);

  @override
  bool operator ==(Object other) =>
      other is Im4Point && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(x, y);
}

class Im4Style {
  final int? fillColor;
  final int? strokeColor;
  final int strokeWidth;

  const Im4Style({this.fillColor, this.strokeColor, this.strokeWidth = 1});

  Im4Style copyWith({
    Object? fillColor = _unchanged,
    Object? strokeColor = _unchanged,
    int? strokeWidth,
  }) {
    return Im4Style(
      fillColor: identical(fillColor, _unchanged)
          ? this.fillColor
          : fillColor as int?,
      strokeColor: identical(strokeColor, _unchanged)
          ? this.strokeColor
          : strokeColor as int?,
      strokeWidth: strokeWidth ?? this.strokeWidth,
    );
  }

  static const Object _unchanged = Object();

  @override
  bool operator ==(Object other) =>
      other is Im4Style &&
      other.fillColor == fillColor &&
      other.strokeColor == strokeColor &&
      other.strokeWidth == strokeWidth;

  @override
  int get hashCode => Object.hash(fillColor, strokeColor, strokeWidth);
}

sealed class Im4Figure {
  final Im4Style style;
  final bool visible;

  const Im4Figure({required this.style, this.visible = true});

  Im4Figure translated(int dx, int dy);

  Im4Figure withStyle(Im4Style style);

  Im4Figure withVisibility(bool visible);
}

class Im4Dot extends Im4Figure {
  final Im4Point point;

  const Im4Dot({required this.point, required super.style, super.visible});

  @override
  Im4Dot translated(int dx, int dy) =>
      Im4Dot(point: point.translated(dx, dy), style: style, visible: visible);

  @override
  Im4Dot withStyle(Im4Style style) =>
      Im4Dot(point: point, style: style, visible: visible);

  @override
  Im4Dot withVisibility(bool visible) =>
      Im4Dot(point: point, style: style, visible: visible);
}

class Im4Line extends Im4Figure {
  final Im4Point start;
  final Im4Point end;

  const Im4Line({
    required this.start,
    required this.end,
    required super.style,
    super.visible,
  });

  @override
  Im4Line translated(int dx, int dy) => Im4Line(
    start: start.translated(dx, dy),
    end: end.translated(dx, dy),
    style: style,
    visible: visible,
  );

  @override
  Im4Line withStyle(Im4Style style) =>
      Im4Line(start: start, end: end, style: style, visible: visible);

  @override
  Im4Line withVisibility(bool visible) =>
      Im4Line(start: start, end: end, style: style, visible: visible);
}

sealed class Im4AreaFigure extends Im4Figure {
  final Im4Point first;
  final Im4Point second;
  final Im4Point third;

  const Im4AreaFigure({
    required this.first,
    required this.second,
    required this.third,
    required super.style,
    super.visible,
  });
}

class Im4Rect extends Im4AreaFigure {
  const Im4Rect({
    required super.first,
    required super.second,
    required super.third,
    required super.style,
    super.visible,
  });

  @override
  Im4Rect translated(int dx, int dy) => Im4Rect(
    first: first.translated(dx, dy),
    second: second.translated(dx, dy),
    third: third.translated(dx, dy),
    style: style,
    visible: visible,
  );

  @override
  Im4Rect withStyle(Im4Style style) => Im4Rect(
    first: first,
    second: second,
    third: third,
    style: style,
    visible: visible,
  );

  @override
  Im4Rect withVisibility(bool visible) => Im4Rect(
    first: first,
    second: second,
    third: third,
    style: style,
    visible: visible,
  );
}

class Im4Ellipse extends Im4AreaFigure {
  const Im4Ellipse({
    required super.first,
    required super.second,
    required super.third,
    required super.style,
    super.visible,
  });

  @override
  Im4Ellipse translated(int dx, int dy) => Im4Ellipse(
    first: first.translated(dx, dy),
    second: second.translated(dx, dy),
    third: third.translated(dx, dy),
    style: style,
    visible: visible,
  );

  @override
  Im4Ellipse withStyle(Im4Style style) => Im4Ellipse(
    first: first,
    second: second,
    third: third,
    style: style,
    visible: visible,
  );

  @override
  Im4Ellipse withVisibility(bool visible) => Im4Ellipse(
    first: first,
    second: second,
    third: third,
    style: style,
    visible: visible,
  );
}

class Im4Path extends Im4Figure {
  final List<Im4Point> points;
  final bool closed;

  Im4Path({
    required List<Im4Point> points,
    required this.closed,
    required super.style,
    super.visible,
  }) : points = List<Im4Point>.unmodifiable(points);

  @override
  Im4Path translated(int dx, int dy) => Im4Path(
    points: points.map((point) => point.translated(dx, dy)).toList(),
    closed: closed,
    style: style,
    visible: visible,
  );

  @override
  Im4Path withStyle(Im4Style style) =>
      Im4Path(points: points, closed: closed, style: style, visible: visible);

  @override
  Im4Path withVisibility(bool visible) =>
      Im4Path(points: points, closed: closed, style: style, visible: visible);
}

class Im4Wave extends Im4Figure {
  final Im4Point start;
  final Im4Point end;
  final int depth;
  final bool closed;

  const Im4Wave({
    required this.start,
    required this.end,
    required this.depth,
    required this.closed,
    required super.style,
    super.visible,
  });

  @override
  Im4Wave translated(int dx, int dy) => Im4Wave(
    start: start.translated(dx, dy),
    end: end.translated(dx, dy),
    depth: depth,
    closed: closed,
    style: style,
    visible: visible,
  );

  @override
  Im4Wave withStyle(Im4Style style) => Im4Wave(
    start: start,
    end: end,
    depth: depth,
    closed: closed,
    style: style,
    visible: visible,
  );

  @override
  Im4Wave withVisibility(bool visible) => Im4Wave(
    start: start,
    end: end,
    depth: depth,
    closed: closed,
    style: style,
    visible: visible,
  );
}

enum Im4TextAlign { left, center, right }

/// A generic font family. Fonts are not transmitted: each client draws with
/// a font it has of this family.
enum Im4FontFamily { sans, serif, monospace }

/// The font a text figure asks for: a family, and whether it is bold or
/// italic. A client without a matching font uses the closest it has.
class Im4TextFont {
  final Im4FontFamily family;
  final bool bold;
  final bool italic;

  const Im4TextFont({
    this.family = Im4FontFamily.sans,
    this.bold = false,
    this.italic = false,
  });

  /// Sans, neither bold nor italic: what text uses until a document says
  /// otherwise.
  static const Im4TextFont regular = Im4TextFont();

  @override
  bool operator ==(Object other) =>
      other is Im4TextFont &&
      other.family == family &&
      other.bold == bold &&
      other.italic == italic;

  @override
  int get hashCode => Object.hash(family, bold, italic);

  @override
  String toString() =>
      'Im4TextFont(${family.name}${bold ? ', bold' : ''}'
      '${italic ? ', italic' : ''})';
}

/// A block of text drawn inside a rectangular area.
///
/// [origin] is the top-left corner of that area and lines grow downward.
/// Line breaking inside the area is left to the renderer, so only explicit
/// line feeds travel on the wire.
///
/// [width] is the area width in canvas cells; null means the default width,
/// from [origin] to the right canvas edge, which costs nothing to transmit.
/// [fontSize] is the em height in canvas cells.
///
/// Glyph shapes are deliberately outside the format: no font is transmitted,
/// so two clients may draw the same text differently. Only the anchor, the
/// area width and the em height are normative.
class Im4Text extends Im4Figure {
  final Im4Point origin;
  final int? width;
  final int fontSize;
  final Im4TextAlign align;
  final String text;
  final Im4TextFont font;

  const Im4Text({
    required this.origin,
    required this.fontSize,
    required this.align,
    required this.text,
    this.width,
    this.font = Im4TextFont.regular,
    required super.style,
    super.visible,
  });

  /// Area width for a figure that carries none: from [originX] to the right
  /// canvas edge. Both ends derive it the same way, so it costs no bits.
  static int defaultWidthFor({required int canvasWidth, required int originX}) {
    return math.max(1, math.min(canvasWidth, canvasWidth - originX));
  }

  /// Em height a document starts at: about 12% of the canvas width, which
  /// puts an average Latin glyph at roughly 6% of it.
  static int defaultFontSizeFor(int canvasWidth) {
    return math.max(1, (canvasWidth * 12) ~/ 100);
  }

  int resolvedWidth(int canvasWidth) =>
      width ?? defaultWidthFor(canvasWidth: canvasWidth, originX: origin.x);

  Im4Text copyWith({
    Im4Point? origin,
    Object? width = _unchanged,
    int? fontSize,
    Im4TextAlign? align,
    String? text,
    Im4TextFont? font,
    Im4Style? style,
    bool? visible,
  }) {
    return Im4Text(
      origin: origin ?? this.origin,
      width: identical(width, _unchanged) ? this.width : width as int?,
      fontSize: fontSize ?? this.fontSize,
      align: align ?? this.align,
      text: text ?? this.text,
      font: font ?? this.font,
      style: style ?? this.style,
      visible: visible ?? this.visible,
    );
  }

  static const Object _unchanged = Object();

  @override
  Im4Text translated(int dx, int dy) =>
      copyWith(origin: origin.translated(dx, dy));

  @override
  Im4Text withStyle(Im4Style style) => copyWith(style: style);

  @override
  Im4Text withVisibility(bool visible) => copyWith(visible: visible);
}

class Im4RasterLayer extends Im4Figure {
  final int x;
  final int y;
  final int width;
  final int height;

  /// Profile color ids, not local document palette indexes.
  final List<int> pixels;

  /// Profile color id used as transparent in [pixels].
  final int? transparentColor;

  Im4RasterLayer({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required List<int> pixels,
    this.transparentColor,
    super.visible,
  }) : pixels = List<int>.unmodifiable(pixels),
       super(style: const Im4Style(strokeColor: null));

  @override
  Im4RasterLayer translated(int dx, int dy) => Im4RasterLayer(
    x: x + dx,
    y: y + dy,
    width: width,
    height: height,
    pixels: pixels,
    transparentColor: transparentColor,
    visible: visible,
  );

  @override
  Im4RasterLayer withStyle(Im4Style style) => this;

  @override
  Im4RasterLayer withVisibility(bool visible) => Im4RasterLayer(
    x: x,
    y: y,
    width: width,
    height: height,
    pixels: pixels,
    transparentColor: transparentColor,
    visible: visible,
  );
}

class Im4Group extends Im4Figure {
  final List<Im4Figure> figures;

  Im4Group({required List<Im4Figure> figures, Im4Style? style, super.visible})
    : figures = List<Im4Figure>.unmodifiable(figures),
      super(style: style ?? _styleForFigures(figures));

  static Im4Style _styleForFigures(List<Im4Figure> figures) {
    if (figures.isEmpty) return const Im4Style(strokeColor: 0);
    for (final figure in figures) {
      if (figure.visible) return figure.style;
    }
    return figures.first.style;
  }

  @override
  Im4Group translated(int dx, int dy) => Im4Group(
    figures: figures.map((figure) => figure.translated(dx, dy)).toList(),
    style: style,
    visible: visible,
  );

  @override
  Im4Group withStyle(Im4Style style) {
    if (style == this.style) {
      return Im4Group(figures: figures, style: style, visible: visible);
    }
    return Im4Group(
      figures: figures.map((figure) => figure.withStyle(style)).toList(),
      style: style,
      visible: visible,
    );
  }

  @override
  Im4Group withVisibility(bool visible) =>
      Im4Group(figures: figures, style: style, visible: visible);
}

class Im4Document {
  final Im4Mode mode;
  final int width;
  final int height;

  /// Fixed-profile color ids or dynamic-profile global512 indices.
  final List<int> palette;
  final PaletteProfile paletteProfile;
  final int? backgroundColor;
  final Im4Style initialStyle;
  final List<Im4Figure> figures;

  Im4Document({
    this.mode = Im4Mode.vector,
    required this.width,
    required this.height,
    required this.paletteProfile,
    required List<int> palette,
    this.backgroundColor,
    this.initialStyle = const Im4Style(strokeColor: 0),
    required List<Im4Figure> figures,
  }) : palette = List<int>.unmodifiable(palette),
       figures = List<Im4Figure>.unmodifiable(figures);

  Im4Document copyWith({
    Im4Mode? mode,
    int? width,
    int? height,
    PaletteProfile? paletteProfile,
    List<int>? palette,
    Object? backgroundColor = Im4Style._unchanged,
    Im4Style? initialStyle,
    List<Im4Figure>? figures,
  }) {
    return Im4Document(
      mode: mode ?? this.mode,
      width: width ?? this.width,
      height: height ?? this.height,
      paletteProfile: paletteProfile ?? this.paletteProfile,
      palette: palette ?? this.palette,
      backgroundColor: identical(backgroundColor, Im4Style._unchanged)
          ? this.backgroundColor
          : backgroundColor as int?,
      initialStyle: initialStyle ?? this.initialStyle,
      figures: figures ?? this.figures,
    );
  }
}
