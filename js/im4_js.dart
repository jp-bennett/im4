// Entry point for the JavaScript build. It publishes the codec as
// `globalThis.__im4`, whose functions return `{ok, value}` or
// `{ok: false, kind, message}`; js/wrapper.js turns that into the public API.

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:im4/im4.dart';

const Im4Codec _codec = Im4Codec();

JSObject _ok(JSAny? value) => JSObject()
  ..['ok'] = true.toJS
  ..['value'] = value;

JSObject _failure(Object error) {
  final kind = switch (error) {
    Im4UnsupportedFormatException() => 'unsupported',
    Im4InvalidPayloadException() => 'invalid',
    Im4InvalidInputException() => 'input',
    _ => 'error',
  };
  final message = error is Im4CodecException ? error.message : '$error';
  return JSObject()
    ..['ok'] = false.toJS
    ..['kind'] = kind.toJS
    ..['message'] = message.toJS;
}

JSObject _guard(JSAny? Function() body) {
  try {
    return _ok(body());
  } catch (error) {
    return _failure(error);
  }
}

int _compressionLevel(JSAny? options) {
  final value = options.dartify();
  final name = value is Map ? value['compression'] : null;
  return switch (name) {
    null || 'high' => im4CompressionLevelHigh,
    'normal' => im4CompressionLevelNormal,
    'extreme' => im4CompressionLevelExtreme,
    _ => throw Im4InvalidInputException(
      'options.compression: expected high, normal or extreme',
    ),
  };
}

Im4Document _document(JSAny? document) =>
    document.instanceOfString('Uint8Array')
    ? _codec.decode((document as JSUint8Array).toDart)
    : Im4Json.toDocument(document.dartify());

Im4Bitmap _render(JSAny? document, JSAny? options) =>
    _renderLayers([_document(document)], options);

Im4Bitmap _renderLayers(List<Im4Document> layers, JSAny? options) {
  final object = options as JSObject?;
  final scale = object?['scale'];
  final antiAlias = object?['antiAlias'];
  final font = object?['font'];
  if (font != null && !font.isA<JSBoxedDartObject>()) {
    throw const Im4InvalidInputException(
      'options.font: expected a font from Im4.loadFont',
    );
  }
  final fonts = <Im4TextFont, Im4Font>{};
  final list = object?['fonts'];
  if (list != null) {
    if (!list.isA<JSArray>()) {
      throw const Im4InvalidInputException('options.fonts: expected an array');
    }
    final entries = (list as JSArray<JSAny?>).toDart;
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      final handle = entry.isA<JSObject>() ? (entry as JSObject)['font'] : null;
      if (handle == null || !handle.isA<JSBoxedDartObject>()) {
        throw Im4InvalidInputException(
          'options.fonts[$i].font: expected a font from Im4.loadFont',
        );
      }
      final fields = entry as JSObject;
      final key = Im4Json.toFont({
        for (final name in const ['family', 'bold', 'italic'])
          name: fields[name].dartify(),
      }, 'options.fonts[$i]');
      fonts[key] = (handle as JSBoxedDartObject).toDart as Im4Font;
    }
  }
  return Im4Renderer(
    fonts: fonts,
    font: font == null ? null : (font as JSBoxedDartObject).toDart as Im4Font,
    antiAlias: antiAlias == null || (antiAlias as JSBoolean).toDart,
  ).renderLayers(
    layers,
    scale: scale == null ? 1 : (scale as JSNumber).toDartDouble.toInt(),
  );
}

List<Im4Document> _layers(JSAny? layers) {
  if (layers == null || !layers.isA<JSArray>()) {
    throw const Im4InvalidInputException('layers: expected an array');
  }
  return [for (final layer in (layers as JSArray).toDart) _document(layer)];
}

JSObject _bitmap(Im4Bitmap bitmap) => JSObject()
  ..['width'] = bitmap.width.toJS
  ..['height'] = bitmap.height.toJS
  ..['rgba'] = bitmap.toRgba().toJS;

/// A map area from `{north, west, east}` in degrees or `{northI, westI,
/// eastI}` in 1e-7 degrees, as PacketMedia.im4_area decodes.
Im4MapArea _area(JSAny? area) {
  final map = area.dartify();
  if (map is! Map) {
    throw const Im4InvalidInputException('area: expected an object');
  }
  double field(String degrees, String e7) {
    final d = map[degrees], i = map[e7];
    if (d is num) return d.toDouble();
    if (i is num) return i / 1e7;
    throw Im4InvalidInputException('area.$degrees: expected a number');
  }

  return Im4MapArea(
    north: field('north', 'northI'),
    west: field('west', 'westI'),
    east: field('east', 'eastI'),
  );
}

int _int(JSAny? value, String name) {
  final v = value.dartify();
  if (v is num && v == v.roundToDouble()) return v.toInt();
  throw Im4InvalidInputException('$name: expected a whole number');
}

double _double(JSAny? value, String name) {
  final v = value.dartify();
  if (v is num) return v.toDouble();
  throw Im4InvalidInputException('$name: expected a number');
}

PaletteProfile _profile(String name) => PaletteProfile.values.firstWhere(
  (profile) => profile.name == name,
  orElse: () => throw Im4InvalidInputException('Unknown profile $name'),
);

void main() {
  final profiles = <String, Object?>{
    for (final profile in PaletteProfile.values)
      profile.name: <String, Object?>{
        'dynamic': profile.isDynamic,
        'colors': <int>[
          for (final color in Im4Palette.colorsFor(profile)) color.argb,
        ],
        'white': Im4Palette.whiteIndexFor(profile),
        'black': Im4Palette.blackIndexFor(profile),
      },
  };

  globalContext['__im4'] = JSObject()
    ..['version'] = Im4Codec.version.toJS
    ..['profiles'] = profiles.jsify()
    ..['encode'] = ((JSAny? document, JSAny? options) => _guard(() {
      final level = _compressionLevel(options);
      final doc = Im4Json.toDocument(document.dartify());
      return _codec.encode(doc, compressionLevel: level).toJS;
    })).toJS
    ..['decode'] = ((JSUint8Array bytes) => _guard(
      () => Im4Json.fromDocument(_codec.decode(bytes.toDart)).jsify(),
    )).toJS
    ..['shortestForm'] = ((JSUint8Array bytes) => _guard(
      () => _codec.shortestForm(bytes.toDart).toJS,
    )).toJS
    ..['loadFont'] = ((JSUint8Array bytes) => _guard(
      () => Im4Font.parse(bytes.toDart).toJSBox,
    )).toJS
    ..['baseId'] = ((JSUint8Array bytes) => _guard(
      () => _codec.baseId(bytes.toDart).toJS,
    )).toJS
    ..['render'] = ((JSAny? document, JSAny? options) => _guard(
      () => _bitmap(_render(document, options)),
    )).toJS
    ..['renderLayers'] = ((JSAny? layers, JSAny? options) => _guard(
      () => _bitmap(_renderLayers(_layers(layers), options)),
    )).toJS
    ..['renderLayersPng'] = ((JSAny? layers, JSAny? options) => _guard(
      () => _renderLayers(_layers(layers), options).toPng().toJS,
    )).toJS
    ..['renderPng'] = ((JSAny? document, JSAny? options) => _guard(
      () => _render(document, options).toPng().toJS,
    )).toJS
    ..['mapAreaEdges'] = ((JSAny? area, JSAny? width, JSAny? height) => _guard(
      () {
        final a = _area(area);
        final south = a.southFor(_int(width, 'width'), _int(height, 'height'));
        return JSObject()
          ..['north'] = a.north.toJS
          ..['west'] = a.west.toJS
          ..['south'] = south.toJS
          ..['east'] = a.east.toJS;
      },
    )).toJS
    ..['mapAreaLatLon'] =
        ((JSAny? area, JSAny? width, JSAny? height, JSAny? x, JSAny? y) =>
                _guard(() {
                  final p = _area(area).latLonAt(
                    _double(x, 'x'),
                    _double(y, 'y'),
                    _int(width, 'width'),
                    _int(height, 'height'),
                  );
                  return JSObject()
                    ..['lat'] = p.lat.toJS
                    ..['lon'] = p.lon.toJS;
                }))
            .toJS
    ..['mapAreaCell'] =
        ((JSAny? area, JSAny? width, JSAny? height, JSAny? lat, JSAny? lon) =>
                _guard(() {
                  final c = _area(area).cellAt(
                    _double(lat, 'lat'),
                    _double(lon, 'lon'),
                    _int(width, 'width'),
                    _int(height, 'height'),
                  );
                  return JSObject()
                    ..['x'] = c.x.toJS
                    ..['y'] = c.y.toJS;
                }))
            .toJS
    ..['colorOf'] = ((JSString profile, JSNumber entry) => _guard(
      () => Im4Palette.colorOfEntry(
        _profile(profile.toDart),
        entry.toDartInt,
      ).argb.toJS,
    )).toJS;
}
