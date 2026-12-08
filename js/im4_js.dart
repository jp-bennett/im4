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
    ..['colorOf'] = ((JSString profile, JSNumber entry) => _guard(
      () => Im4Palette.colorOfEntry(
        _profile(profile.toDart),
        entry.toDartInt,
      ).argb.toJS,
    )).toJS;
}
