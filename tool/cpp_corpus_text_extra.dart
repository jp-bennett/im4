// Writes extra Im4Txt conformance cases for the C++ text decoder: hand-built
// bit strings for the decode paths the encoder rarely or never writes
// (extended language-pair headers, escaped header fields, every extended
// control, case toggles and shifts in every position, RAW_UTF8 edge cases),
// encodings of awkward texts, and random token streams after valid headers.
//
//   dart run tool/cpp_corpus_text_extra.dart build/cpp_corpus_text_extra
//
// text.jsonl has the shape of tool/cpp_corpus.dart's:
// {name, bitLength, hex, expected}.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:im4/src/txt/txt.dart';

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Map<String, Object?> _expectText(Uint8List bits, int bitLength) {
  try {
    return {
      'ok': true,
      'text': Im4TxtCodec.decode(bits, bitLength: bitLength).text,
    };
  } on Im4TxtCodecException catch (e) {
    final unsupported =
        e.code == Im4TxtCodecError.unknownVersion ||
        e.code == Im4TxtCodecError.unsupportedModelGeneration ||
        e.code == Im4TxtCodecError.modelUnavailable;
    return {'ok': false, 'kind': unsupported ? 'unsupported' : 'invalid'};
  } on Object {
    return {'ok': false, 'kind': 'invalid'};
  }
}

/// A bit string under construction; each method appends one field or token.
class _B {
  final BitWriter w = BitWriter();

  _B bits(int value, int count) {
    w.writeBits(value, count);
    return this;
  }

  _B field(int value) =>
      value < 7 ? bits(value, 3) : bits(7, 3).bits(value - 7, 8);
  _B header(int a, [int b = 7, int generation = 0]) =>
      field(1).field(generation).bits(a, 3).bits(b, 3);
  _B pair8(int a, int b, [int generation = 0]) =>
      field(1).field(generation).bits(7, 3).bits(0, 3).bits(a, 8).bits(b, 8);
  _B raw(List<int> bytes, {int generation = 0, int padding = 0}) {
    field(1).field(generation).bits(7, 3).bits(1, 3).bits(padding, 4);
    for (final b in bytes) {
      bits(b, 8);
    }
    return this;
  }

  _B top4(int rank) => switch (rank) {
    0 => bits(0, 2),
    1 => bits(2, 3),
    2 => bits(6, 4),
    _ => bits(7, 4),
  };
  _B primary(int id) => bits(2, 2).bits(id, 5);
  _B punct(int id) => bits(6, 3).bits(id, 5);
  _B ext(int id) => bits(14, 4).bits(id, 5);
  _B shift() => bits(30, 5);
  _B toggle() => bits(62, 6);
  _B control(int subopcode) => bits(63, 6).bits(subopcode, 3);
  _B switchOther(int globalId) => control(0).bits(globalId, 8);
  _B reset() => control(1);
  _B utf8Run(List<int> bytes) {
    control(2).bits(bytes.length - 1, 5);
    for (final b in bytes) {
      bits(b, 8);
    }
    return this;
  }

  _B caps() => control(3);
}

const _en = 0, _ru = 1, _fr = 2, _de = 3, _uk = 5, _be = 6;

void main(List<String> args) {
  final dir = Directory(args.isEmpty ? 'build/cpp_corpus_text_extra' : args[0])
    ..createSync(recursive: true);
  final random = math.Random(20261223);
  final out = File('${dir.path}/text.jsonl').openWrite();
  var count = 0, valid = 0;
  void txt(String name, Uint8List bits, int bitLength) {
    final expected = _expectText(bits, bitLength);
    if (expected['ok'] == true) valid++;
    out.writeln(
      jsonEncode({
        'name': name,
        'bitLength': bitLength,
        'hex': _hex(bits),
        'expected': expected,
      }),
    );
    count++;
  }

  void add(String name, _B b) => txt(name, b.w.toBytes(), b.w.bitLength);

  // Every cut of a stream, so each field also ends early.
  void addWithCuts(String name, _B b) {
    add(name, b);
    final bytes = b.w.toBytes();
    for (var cut = 0; cut < b.w.bitLength; cut++) {
      txt(
        '$name cut to $cut bits',
        Uint8List.sublistView(bytes, 0, (cut + 7) >> 3),
        cut,
      );
    }
  }

  // ---------------------------------------------------------------- headers
  for (var a = 0; a < 7; a++) {
    for (var b = 0; b < 8; b++) {
      add(
        'inline header $a/$b',
        _B().header(a, b).top4(0).top4(1).top4(2).top4(3).primary(5).ext(0),
      );
    }
  }
  add(
    'inline header A = B, toggle',
    _B().header(_en, _en).top4(0).toggle().top4(0),
  );
  add('empty after header', _B().header(_en));
  for (final (a, b) in [
    (_en, _ru),
    (_ru, 255),
    (_fr, _de),
    (_be, _uk),
    (0, 0),
    (6, 255),
  ]) {
    addWithCuts(
      'pair8 header $a/$b',
      _B().pair8(a, b).top4(0).primary(3).toggle().top4(1).ext(2),
    );
  }
  for (final (a, b) in [
    (255, 0),
    (255, 255),
    (7, 255),
    (7, 0),
    (0, 7),
    (3, 200),
    (200, 1),
    (254, 255),
  ]) {
    add('pair8 header bad $a/$b', _B().pair8(a, b).top4(0));
  }
  add('pair8 header toggle without B', _B().pair8(_de, 255).top4(0).toggle());
  for (var format = 2; format < 8; format++) {
    add(
      'extended header format $format',
      _B().field(1).field(0).bits(7, 3).bits(format, 3).bits(0, 16),
    );
    add(
      'extended header format $format, generation 9',
      _B().field(1).field(9).bits(7, 3).bits(format, 3).bits(0, 16),
    );
  }
  for (final version in [0, 2, 3, 6, 7, 8, 100, 262]) {
    add(
      'version $version',
      _B().field(version).field(0).bits(0, 3).bits(7, 3).top4(0),
    );
  }
  addWithCuts('escaped version 7', _B().field(7).field(0));
  for (final generation in [1, 2, 6, 7, 8, 255, 262]) {
    add(
      'generation $generation inline header',
      _B().header(_en, 7, generation).top4(0),
    );
    add(
      'generation $generation pair8 header',
      _B().pair8(_en, _ru, generation).top4(0),
    );
    add(
      'generation $generation bad pair8 header',
      _B().pair8(255, _ru, generation).top4(0),
    );
    add(
      'generation $generation RAW_UTF8',
      _B().raw(utf8.encode('héllo 😀'), generation: generation),
    );
  }
  addWithCuts(
    'escaped generation 7 RAW_UTF8',
    _B().raw([0x41, 0x42], generation: 7),
  );

  // ---------------------------------------------------------------- RAW_UTF8
  final rawCases = <String, List<int>>{
    'empty': [],
    'BOM only': [0xef, 0xbb, 0xbf],
    'BOM then text': [0xef, 0xbb, 0xbf, 0x41, 0x42],
    'two BOMs': [0xef, 0xbb, 0xbf, 0xef, 0xbb, 0xbf],
    'BOM inside': [0x41, 0xef, 0xbb, 0xbf],
    'NUL': [0x00, 0x41],
    'controls': [0x01, 0x09, 0x0a, 0x0d, 0x1f, 0x7f, 0x22, 0x5c],
    'U+FFFF': [0xef, 0xbf, 0xbf],
    'U+10FFFF': [0xf4, 0x8f, 0xbf, 0xbf],
    'emoji': utf8.encode('👍🏽 ok'),
    'CJK': utf8.encode('天気予報 雷雨'),
    'two-byte minimum': [0xc2, 0x80],
    'three-byte minimum': [0xe0, 0xa0, 0x80],
    'four-byte minimum': [0xf0, 0x90, 0x80, 0x80],
    'U+D7FF': [0xed, 0x9f, 0xbf],
    'U+E000': [0xee, 0x80, 0x80],
    'overlong C0': [0xc0, 0x80],
    'overlong C1': [0xc1, 0xbf],
    'overlong E0': [0xe0, 0x80, 0x80],
    'overlong E0 9F': [0xe0, 0x9f, 0xbf],
    'overlong F0': [0xf0, 0x8f, 0xbf, 0xbf],
    'surrogate high': [0xed, 0xa0, 0x80],
    'surrogate low': [0xed, 0xbf, 0xbf],
    'surrogate pair': [0xed, 0xa0, 0xbd, 0xed, 0xb8, 0x80],
    'past U+10FFFF': [0xf4, 0x90, 0x80, 0x80],
    'F5': [0xf5, 0x80, 0x80, 0x80],
    'F8': [0xf8, 0x88, 0x80, 0x80, 0x80],
    'FF': [0xff],
    'lone continuation': [0x80],
    'continuation after text': [0x41, 0xbf],
    'truncated two-byte': [0xc2],
    'truncated three-byte': [0xe2, 0x82],
    'truncated four-byte': [0xf0, 0x9f, 0x98],
    'missing continuation': [0xc2, 0x41],
    'missing third byte': [0xe2, 0x41, 0x82],
    'BOM then bad': [0xef, 0xbb, 0xbf, 0x80],
    'partial BOM': [0xef, 0xbb],
  };
  for (final MapEntry(:key, :value) in rawCases.entries) {
    add('RAW_UTF8 $key', _B().raw(value));
  }
  add('RAW_UTF8 padding 1', _B().raw([0x41], padding: 1));
  add('RAW_UTF8 padding 8', _B().raw([0x41], padding: 8));
  for (final extra in [1, 3, 7]) {
    add('RAW_UTF8 + $extra zero bits', _B().raw([0x41]).bits(0, extra));
  }
  addWithCuts('RAW_UTF8 header', _B().raw([]));

  // ---------------------------------------------------------------- tokens
  for (var lang = 0; lang < 7; lang++) {
    final primaries = _B().header(lang);
    for (var id = 0; id < 32; id++) {
      primaries.primary(id);
    }
    add('language $lang every primary', primaries);
    final model = Im4TxtModelRegistry.latest.modelFor(
      Im4TxtLanguageId.values[lang],
    )!;
    final extensions = _B().header(lang);
    for (var id = 0; id < model.extensionSymbols.length; id++) {
      extensions.ext(id);
    }
    add('language $lang every extension', extensions);
    for (final id in [model.extensionSymbols.length, 31]) {
      add('language $lang extension $id', _B().header(lang).ext(id));
    }
    // TOP4 in each context: START, AFTER_PUNCT, after each symbol, after
    // SPACE in each context, after LF.
    for (var rank = 0; rank < 4; rank++) {
      add(
        'language $lang START rank $rank',
        _B().header(lang).top4(rank).top4(rank),
      );
      add(
        'language $lang AFTER_PUNCT rank $rank',
        _B().header(lang).punct(1).top4(rank).punct(3).top4(rank),
      );
      add(
        'language $lang after SPACE at START rank $rank',
        _B().header(lang).punct(0).top4(rank),
      );
      add(
        'language $lang after SPACE after punct rank $rank',
        _B().header(lang).punct(2).punct(0).top4(rank),
      );
      add(
        'language $lang after LF rank $rank',
        _B().header(lang).primary(3).punct(31).top4(rank),
      );
      add(
        'language $lang after reset rank $rank',
        _B().header(lang).primary(3).reset().top4(rank),
      );
      add(
        'language $lang after UTF8_RUN rank $rank',
        _B().header(lang).primary(3).utf8Run([0x2a]).top4(rank),
      );
      add(
        'language $lang after caps toggle rank $rank',
        _B().header(lang).primary(4).caps().top4(rank),
      );
    }
    for (var id = 0; id < model.symbolCount; id++) {
      final b = _B().header(lang);
      id < 32 ? b.primary(id) : b.ext(id - 32);
      b.top4(0).top4(1).top4(2).top4(3);
      b.punct(0).top4(random.nextInt(4));
      add('language $lang after symbol $id', b);
    }
  }
  final punctuation = _B().header(_en);
  for (var id = 0; id < 32; id++) {
    punctuation.punct(id).top4(0);
  }
  add('every punctuation', punctuation);
  add(
    'punctuation after SPACE after symbol',
    _B().header(_en).primary(1).punct(0).punct(0).top4(0),
  );

  // SHIFT and CAPS_MODE.
  add(
    'shift letter',
    _B().header(_en).shift().primary(1).shift().top4(0).shift().ext(0),
  );
  add('shift space', _B().header(_en).shift().primary(0));
  add('shift digit', _B().header(_en).shift().primary(24));
  add('shift extension digit', _B().header(_en).shift().ext(1));
  add('shift top4 space', _B().header(_en).primary(1).punct(1).shift().top4(0));
  add('shift shift', _B().header(_en).shift().shift().primary(1));
  add('shift punctuation', _B().header(_en).shift().punct(1));
  add('shift toggle', _B().header(_en, _ru).shift().toggle());
  for (var sub = 0; sub < 8; sub++) {
    add(
      'shift control $sub',
      _B().header(_en, _ru).shift().control(sub).bits(0, 8),
    );
  }
  add('shift at end', _B().header(_en).primary(1).shift());
  add('shift cut', _B().header(_en).primary(1).bits(15, 4));
  add('shift bad primary', _B().header(_en).shift().primary(31).shift());
  add(
    'caps mode',
    _B()
        .header(_en)
        .caps()
        .primary(1)
        .primary(2)
        .primary(0)
        .primary(24)
        .top4(0)
        .shift()
        .primary(3)
        .ext(0)
        .caps()
        .primary(1),
  );
  add('caps mode shift space', _B().header(_en).caps().shift().primary(0));
  add(
    'caps mode across toggle',
    _B()
        .header(_ru, _en)
        .caps()
        .primary(1)
        .toggle()
        .primary(1)
        .toggle()
        .shift()
        .primary(1),
  );
  add('caps mode twice', _B().header(_de).caps().caps().primary(1).caps());
  add(
    'caps mode German extension',
    _B().header(_de).caps().ext(5).shift().ext(5).caps().shift().ext(5),
  );

  // TOGGLE_LANGUAGE and SWITCH_OTHER_LANGUAGE.
  add(
    'toggle',
    _B()
        .header(_en, _ru)
        .primary(1)
        .toggle()
        .primary(1)
        .toggle()
        .primary(1)
        .toggle()
        .top4(0),
  );
  add('toggle without B', _B().header(_en).primary(1).toggle());
  add(
    'toggle after switch',
    _B().header(_en, _ru).switchOther(_fr).primary(1).toggle(),
  );
  add(
    'toggle after switch to A',
    _B().header(_en, _ru).switchOther(_en).primary(1).toggle().primary(1),
  );
  add(
    'toggle after switch to B',
    _B().header(_en, _ru).switchOther(_ru).primary(1).toggle().primary(1),
  );
  for (final id in [0, 1, 2, 3, 4, 5, 6, 7, 8, 100, 254, 255]) {
    add(
      'switch other $id',
      _B().header(_en).primary(1).switchOther(id).primary(1).top4(0),
    );
  }
  add(
    'switch other symbol context',
    _B().header(_en).primary(1).switchOther(_ru).top4(0).top4(1),
  );
  add(
    'reset in symbol context',
    _B().header(_en).primary(1).reset().top4(0).reset().reset(),
  );

  // UTF8_RUN.
  final runCases = <String, List<int>>{
    'one byte': [0x2a],
    'emoji': utf8.encode('😀'),
    'two emoji': utf8.encode('😀🎉'),
    'CJK': utf8.encode('雷雨'),
    '32 bytes': utf8.encode('abcdefghijklmnopqrstuvwxyz012345'),
    '32 bytes emoji': utf8.encode('😀😀😀😀😀😀😀😀'),
    'BOM only': [0xef, 0xbb, 0xbf],
    'BOM then text': [0xef, 0xbb, 0xbf, 0x41],
    'text then BOM': [0x41, 0xef, 0xbb, 0xbf],
    'NUL': [0x00],
    'quote and backslash': [0x22, 0x5c],
    'surrogate': [0xed, 0xa0, 0x80],
    'overlong': [0xc0, 0xaf],
    'truncated': [0xf0, 0x9f, 0x98],
    'lone continuation': [0x80],
    'past U+10FFFF': [0xf4, 0x90, 0x80, 0x80],
  };
  for (final MapEntry(:key, :value) in runCases.entries) {
    add('UTF8_RUN $key', _B().header(_en).primary(1).utf8Run(value).top4(0));
  }
  add(
    'two UTF8_RUNs, BOM in second',
    _B().header(_en).utf8Run([0x41]).utf8Run([0xef, 0xbb, 0xbf, 0x42]),
  );
  addWithCuts('UTF8_RUN cut', _B().header(_en).utf8Run(utf8.encode('😀a')));
  for (var sub = 4; sub < 8; sub++) {
    add('unknown control $sub', _B().header(_en).primary(1).control(sub));
  }
  addWithCuts(
    'every control',
    _B()
        .header(_en, _ru)
        .switchOther(_fr)
        .primary(1)
        .reset()
        .utf8Run([0x41])
        .caps()
        .primary(2),
  );
  add('trailing zero bits', _B().header(_en).primary(1).bits(0, 1));
  add('trailing one bit', _B().header(_en).primary(1).bits(1, 1));

  // ---------------------------------------------------------------- encoder
  final texts = <(String, Im4TxtEncodeOptions)>[
    (
      'THIS IS A LONG SHOUTED SENTENCE WITH A lower WORD',
      const Im4TxtEncodeOptions(languageA: Im4TxtLanguageId.en),
    ),
    (
      'ВНИМАНИЕ! Штормовое ПРЕДУПРЕЖДЕНИЕ до 17:00',
      const Im4TxtEncodeOptions(languageA: Im4TxtLanguageId.ru),
    ),
    (
      'STRAẞE und Straße, ÄÖÜ äöü',
      const Im4TxtEncodeOptions(languageA: Im4TxtLanguageId.de),
    ),
    ('Tornado warning 🌪️ take shelter now!', const Im4TxtEncodeOptions()),
    ('\uFEFFstarts with a byte order mark', const Im4TxtEncodeOptions()),
    ('\uFEFF天気', const Im4TxtEncodeOptions()),
    (
      'mid \uFEFF text',
      const Im4TxtEncodeOptions(languageA: Im4TxtLanguageId.en),
    ),
    (
      'English, русский, français: déjà vu',
      const Im4TxtEncodeOptions(
        languageA: Im4TxtLanguageId.en,
        languageB: Im4TxtLanguageId.ru,
      ),
    ),
    ('Line one\nLine two\r\nLine three\rend', const Im4TxtEncodeOptions()),
    ('e\u0301 combining and ё via е\u0308', const Im4TxtEncodeOptions()),
    (
      '£€¥ © ® ™ … · • °C',
      const Im4TxtEncodeOptions(languageA: Im4TxtLanguageId.en),
    ),
    (
      'a😀b😀c😀d😀e😀f😀g😀h😀',
      const Im4TxtEncodeOptions(languageA: Im4TxtLanguageId.en),
    ),
    (
      'Ґанок і їжак, Ўвечары',
      const Im4TxtEncodeOptions(
        languageA: Im4TxtLanguageId.uk,
        languageB: Im4TxtLanguageId.be,
      ),
    ),
    ('', const Im4TxtEncodeOptions()),
    (' ', const Im4TxtEncodeOptions()),
    ('.', const Im4TxtEncodeOptions()),
    ('x', const Im4TxtEncodeOptions()),
    ('X', const Im4TxtEncodeOptions()),
    (
      'Hi  there .  , !',
      const Im4TxtEncodeOptions(languageA: Im4TxtLanguageId.en),
    ),
  ];
  for (var i = 0; i < texts.length; i++) {
    final (s, options) = texts[i];
    final encoded = Im4TxtCodec.encode(s, options: options);
    txt('encoded $i', encoded.data, encoded.bitLength);
    final n = encoded.bitLength;
    for (var f = 0; f < 6 && n > 0; f++) {
      final copy = Uint8List.fromList(encoded.data);
      final bit = random.nextInt(n);
      copy[bit >> 3] ^= 0x80 >> (bit & 7);
      txt('encoded $i bit $bit flipped', copy, n);
    }
  }

  // ---------------------------------------------------------------- random
  // Random token streams after a valid header: mostly well-formed tokens,
  // with the occasional raw bit.
  for (var i = 0; i < 3000; i++) {
    final b = _B();
    final a = random.nextInt(7);
    final langB = random.nextInt(4) == 0 ? 7 : random.nextInt(7);
    if (random.nextInt(5) == 0) {
      b.pair8(a, langB == 7 ? 255 : langB);
    } else {
      b.header(a, langB);
    }
    final tokens = 1 + random.nextInt(40);
    for (var t = 0; t < tokens; t++) {
      final r = random.nextInt(100);
      if (r < 35) {
        b.top4(random.nextInt(4));
      } else if (r < 55) {
        b.primary(random.nextInt(32));
      } else if (r < 65) {
        b.punct(random.nextInt(32));
      } else if (r < 73) {
        b.ext(random.nextInt(random.nextBool() ? 12 : 32));
      } else if (r < 80) {
        b.shift();
      } else if (r < 84) {
        b.toggle();
      } else if (r < 87) {
        b.switchOther(
          random.nextInt(10) == 0 ? random.nextInt(256) : random.nextInt(7),
        );
      } else if (r < 89) {
        b.reset();
      } else if (r < 93) {
        b.caps();
      } else if (r < 96) {
        final s = String.fromCharCodes([
          for (var k = 0; k < 1 + random.nextInt(4); k++)
            random.nextBool()
                ? 0x41 + random.nextInt(26)
                : 0x1f600 + random.nextInt(64),
        ]);
        final bytes = utf8.encode(s);
        if (random.nextInt(8) == 0) {
          bytes[random.nextInt(bytes.length)] = random.nextInt(256);
        }
        b.utf8Run(bytes.take(32).toList());
      } else if (r < 98) {
        b.control(4 + random.nextInt(4));
      } else {
        b.bits(random.nextInt(2), 1);
      }
    }
    add('random tokens $i', b);
  }

  out.close();
  stderr.writeln('extra text cases: $count ($valid valid)');
}
