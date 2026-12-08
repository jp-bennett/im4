import 'model.dart';
import 'types.dart';

/// Converts documents to and from JSON-compatible maps.
///
/// The JSON mirrors [Im4Document]: `palette` holds profile palette entries,
/// and every colour in a style, `background` and `initialStyle` is an index
/// into that palette. Raster `pixels` and `transparent` are profile colour
/// ids. Points are `[x, y]` pairs.
abstract final class Im4Json {
  /// Converts [document] to a map of JSON values.
  static Map<String, Object?> fromDocument(Im4Document document) {
    return <String, Object?>{
      'mode': document.mode.name,
      'width': document.width,
      'height': document.height,
      'profile': document.paletteProfile.name,
      'palette': List<int>.of(document.palette),
      'background': document.backgroundColor,
      'initialStyle': _style(document.initialStyle),
      'figures': <Object?>[for (final f in document.figures) _figure(f)],
    };
  }

  /// Builds a document from a map of JSON values.
  ///
  /// Throws [Im4InvalidInputException] naming the first field that is
  /// missing or of the wrong type.
  static Im4Document toDocument(Object? json) {
    final map = _map(json, 'document');
    return Im4Document(
      mode: _enum(
        Im4Mode.values,
        map['mode'] ?? Im4Mode.vector.name,
        'document.mode',
      ),
      width: _int(map['width'], 'document.width'),
      height: _int(map['height'], 'document.height'),
      paletteProfile: _enum(
        PaletteProfile.values,
        map['profile'],
        'document.profile',
      ),
      palette: _intList(map['palette'], 'document.palette'),
      backgroundColor: _optionalInt(map['background'], 'document.background'),
      initialStyle: map['initialStyle'] == null
          ? const Im4Style(strokeColor: 0)
          : _toStyle(map['initialStyle'], 'document.initialStyle'),
      figures: _toFigures(map['figures'], 'document.figures'),
    );
  }

  static Map<String, Object?> _style(Im4Style style) => <String, Object?>{
    'fill': style.fillColor,
    'stroke': style.strokeColor,
    'strokeWidth': style.strokeWidth,
  };

  static List<int> _point(Im4Point point) => <int>[point.x, point.y];

  static Map<String, Object?> _figure(Im4Figure figure) {
    final json = switch (figure) {
      Im4Dot(:final point) => <String, Object?>{
        'type': 'dot',
        'point': _point(point),
      },
      Im4Line(:final start, :final end) => <String, Object?>{
        'type': 'line',
        'start': _point(start),
        'end': _point(end),
      },
      Im4Rect(:final first, :final second, :final third) => <String, Object?>{
        'type': 'rect',
        'first': _point(first),
        'second': _point(second),
        'third': _point(third),
      },
      Im4Ellipse(:final first, :final second, :final third) =>
        <String, Object?>{
          'type': 'ellipse',
          'first': _point(first),
          'second': _point(second),
          'third': _point(third),
        },
      Im4Path(:final points, :final closed) => <String, Object?>{
        'type': 'path',
        'points': <Object?>[for (final p in points) _point(p)],
        'closed': closed,
      },
      Im4Wave(:final start, :final end, :final depth, :final closed) =>
        <String, Object?>{
          'type': 'wave',
          'start': _point(start),
          'end': _point(end),
          'depth': depth,
          'closed': closed,
        },
      Im4Text(
        :final origin,
        :final width,
        :final fontSize,
        :final align,
        :final text,
        :final font,
      ) =>
        <String, Object?>{
          'type': 'text',
          'origin': _point(origin),
          'width': width,
          'fontSize': fontSize,
          'align': align.name,
          'text': text,
          if (font != Im4TextFont.regular)
            'font': <String, Object?>{
              'family': font.family.name,
              'bold': font.bold,
              'italic': font.italic,
            },
        },
      Im4RasterLayer(
        :final x,
        :final y,
        :final width,
        :final height,
        :final pixels,
        :final transparentColor,
      ) =>
        <String, Object?>{
          'type': 'raster',
          'x': x,
          'y': y,
          'width': width,
          'height': height,
          'pixels': List<int>.of(pixels),
          'transparent': transparentColor,
        },
      Im4Group(:final figures) => <String, Object?>{
        'type': 'group',
        'figures': <Object?>[for (final f in figures) _figure(f)],
      },
    };
    if (figure is! Im4RasterLayer) json['style'] = _style(figure.style);
    if (!figure.visible) json['visible'] = false;
    return json;
  }

  static List<Im4Figure> _toFigures(Object? json, String path) {
    final list = _list(json, path);
    return <Im4Figure>[
      for (var i = 0; i < list.length; i++) _toFigure(list[i], '$path[$i]'),
    ];
  }

  static Im4Figure _toFigure(Object? json, String path) {
    final map = _map(json, path);
    final type = map['type'];
    final visible = map['visible'] == null
        ? true
        : _bool(map['visible'], '$path.visible');
    Im4Style style() => _toStyle(map['style'], '$path.style');
    Im4Point point(String key) => _toPoint(map[key], '$path.$key');
    return switch (type) {
      'dot' => Im4Dot(point: point('point'), style: style(), visible: visible),
      'line' => Im4Line(
        start: point('start'),
        end: point('end'),
        style: style(),
        visible: visible,
      ),
      'rect' => Im4Rect(
        first: point('first'),
        second: point('second'),
        third: point('third'),
        style: style(),
        visible: visible,
      ),
      'ellipse' => Im4Ellipse(
        first: point('first'),
        second: point('second'),
        third: point('third'),
        style: style(),
        visible: visible,
      ),
      'path' => Im4Path(
        points: <Im4Point>[
          for (final (i, p) in _list(map['points'], '$path.points').indexed)
            _toPoint(p, '$path.points[$i]'),
        ],
        closed: _bool(map['closed'], '$path.closed'),
        style: style(),
        visible: visible,
      ),
      'wave' => Im4Wave(
        start: point('start'),
        end: point('end'),
        depth: _int(map['depth'], '$path.depth'),
        closed: _bool(map['closed'], '$path.closed'),
        style: style(),
        visible: visible,
      ),
      'text' => Im4Text(
        origin: point('origin'),
        width: _optionalInt(map['width'], '$path.width'),
        fontSize: _int(map['fontSize'], '$path.fontSize'),
        align: _enum(
          Im4TextAlign.values,
          map['align'] ?? Im4TextAlign.left.name,
          '$path.align',
        ),
        text: _string(map['text'], '$path.text'),
        font: map['font'] == null
            ? Im4TextFont.regular
            : toFont(map['font'], '$path.font'),
        style: style(),
        visible: visible,
      ),
      'raster' => Im4RasterLayer(
        x: _int(map['x'], '$path.x'),
        y: _int(map['y'], '$path.y'),
        width: _int(map['width'], '$path.width'),
        height: _int(map['height'], '$path.height'),
        pixels: _intList(map['pixels'], '$path.pixels'),
        transparentColor: _optionalInt(map['transparent'], '$path.transparent'),
        visible: visible,
      ),
      'group' => Im4Group(
        figures: _toFigures(map['figures'], '$path.figures'),
        style: map['style'] == null ? null : style(),
        visible: visible,
      ),
      _ => throw Im4InvalidInputException('$path.type: unknown type $type'),
    };
  }

  /// Reads a text font: `{family, bold, italic}`, each optional, with the
  /// family `sans`, `serif` or `monospace`. [path] names it in errors.
  static Im4TextFont toFont(Object? json, [String path = 'font']) {
    final map = _map(json, path);
    return Im4TextFont(
      family: _enum(
        Im4FontFamily.values,
        map['family'] ?? Im4FontFamily.sans.name,
        '$path.family',
      ),
      bold: map['bold'] == null ? false : _bool(map['bold'], '$path.bold'),
      italic: map['italic'] == null
          ? false
          : _bool(map['italic'], '$path.italic'),
    );
  }

  static Im4Style _toStyle(Object? json, String path) {
    final map = _map(json, path);
    return Im4Style(
      fillColor: _optionalInt(map['fill'], '$path.fill'),
      strokeColor: _optionalInt(map['stroke'], '$path.stroke'),
      strokeWidth: map['strokeWidth'] == null
          ? 1
          : _int(map['strokeWidth'], '$path.strokeWidth'),
    );
  }

  static Im4Point _toPoint(Object? json, String path) {
    final list = _list(json, path);
    if (list.length != 2) {
      throw Im4InvalidInputException('$path: expected [x, y]');
    }
    return Im4Point(_int(list[0], '$path[0]'), _int(list[1], '$path[1]'));
  }

  static Map<Object?, Object?> _map(Object? json, String path) {
    if (json is Map) return json;
    throw Im4InvalidInputException('$path: expected an object');
  }

  static List<Object?> _list(Object? json, String path) {
    if (json is List) return json;
    throw Im4InvalidInputException('$path: expected an array');
  }

  static List<int> _intList(Object? json, String path) {
    final list = _list(json, path);
    return <int>[
      for (var i = 0; i < list.length; i++) _int(list[i], '$path[$i]'),
    ];
  }

  static int _int(Object? json, String path) {
    if (json is int) return json;
    // JavaScript numbers arrive as doubles.
    if (json is double && json == json.truncateToDouble() && json.isFinite) {
      return json.toInt();
    }
    throw Im4InvalidInputException('$path: expected an integer');
  }

  static int? _optionalInt(Object? json, String path) =>
      json == null ? null : _int(json, path);

  static bool _bool(Object? json, String path) {
    if (json is bool) return json;
    throw Im4InvalidInputException('$path: expected true or false');
  }

  static String _string(Object? json, String path) {
    if (json is String) return json;
    throw Im4InvalidInputException('$path: expected a string');
  }

  static T _enum<T extends Enum>(List<T> values, Object? json, String path) {
    for (final value in values) {
      if (value.name == json) return value;
    }
    throw Im4InvalidInputException(
      '$path: expected one of ${values.map((v) => v.name).join(', ')}',
    );
  }
}
