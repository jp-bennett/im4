// Writes cpp/src/txt_tables.inc, the Im4Txt language tables of the C++
// decoder, from this library's own tables:
//
//   dart run tool/gen_cpp_txt_tables.dart > cpp/src/txt_tables.inc
//
// Every model's symbols (primary then extension) go in one rune array; the
// TOP4 rows and the START / AFTER_PUNCT rows hold indexes into that model's
// symbols, one byte each; the case map is sorted (lowercase, uppercase) pairs
// for a binary search. Everything is const, so it stays in flash.

import 'dart:io';

import 'package:im4/src/txt/txt.dart';

Never _fail(String message) {
  stderr.writeln('gen_cpp_txt_tables: $message');
  exit(1);
}

void _array(
  StringBuffer out,
  String type,
  String name,
  List<int> values, {
  String Function(int)? fmt,
  int perLine = 12,
}) {
  final f = fmt ?? (v) => '$v';
  out.writeln(
    'static const $type $name[${values.isEmpty ? 1 : values.length}] = {',
  );
  if (values.isEmpty) out.writeln('    0,');
  for (var i = 0; i < values.length; i += perLine) {
    out.writeln('    ${values.skip(i).take(perLine).map(f).join(', ')},');
  }
  out.writeln('};');
}

String _hex(int v) => '0x${v.toRadixString(16).padLeft(4, '0')}';

bool _isScalar(int rune) =>
    rune >= 0 && rune <= 0x10ffff && (rune < 0xd800 || rune > 0xdfff);

void main() {
  const languages = Im4TxtLanguageId.values;
  // The decoder treats a language's enum index as its wire and global id.
  for (var i = 0; i < languages.length; i++) {
    if (languages[i].wireId != i || languages[i].globalId != i) {
      _fail('language ids are not the enum index');
    }
  }
  for (var id = 0; id < 256; id++) {
    final expected = id < languages.length ? languages[id] : null;
    if (Im4TxtLanguageId.fromWireId(id) != expected ||
        Im4TxtModelRegistry.languageForGlobalId(id) !=
            (id == Im4TxtModelRegistry.globalLanguageNoneId
                ? null
                : expected)) {
      _fail('language id $id does not map to the enum index');
    }
  }
  if (languages.length > Im4TxtModelRegistry.extendedLanguageHeaderWireId) {
    _fail('too many inline languages');
  }

  final runes = <int>[]; // all model symbols, then all case pairs
  final top4 = <int>[]; // symbol indexes
  final rows = <String>[];
  final sets = <String>[];
  var maxRune = 0;
  for (final generation in Im4TxtModelRegistry.generations) {
    final set = Im4TxtModelRegistry.setFor(generation)!;
    final firstRow = rows.length;
    for (final language in languages) {
      final model = set.declarationFor(language);
      if (model == null) {
        rows.add(
          '    {0, 0, 0, 0, 0, 0, {0, 0, 0, 0}, {0, 0, 0, 0}, kTxtNotDeclared}, // g$generation ${language.name}',
        );
        continue;
      }
      if (!model.available) {
        rows.add(
          '    {0, 0, 0, 0, 0, 0, {0, 0, 0, 0}, {0, 0, 0, 0}, kTxtUnavailable}, // g$generation ${language.name}',
        );
        continue;
      }
      final symbols = model.symbols;
      if (model.primarySymbols.length > 32 ||
          model.extensionSymbols.length > 32) {
        _fail('table too long');
      }
      int indexOf(int rune) {
        final index = model.symbolIndex(rune);
        if (index == null) {
          _fail('${language.name}: TOP4 symbol outside the model');
        }
        return index;
      }

      for (final rune in [
        ...symbols,
        ...model.lowercaseToUppercase.keys,
        ...model.lowercaseToUppercase.values,
      ]) {
        if (!_isScalar(rune)) {
          _fail('${language.name}: rune $rune is not a Unicode scalar value');
        }
        if (rune > maxRune) maxRune = rune;
      }
      final symbolOffset = runes.length;
      runes.addAll(symbols);
      final top4Offset = top4.length;
      if (model.top4.length != symbols.length) {
        _fail('${language.name}: TOP4 rows');
      }
      for (final row in model.top4) {
        if (row.length != 4) _fail('${language.name}: TOP4 row length');
        top4.addAll(row.map(indexOf));
      }
      final pairs = model.lowercaseToUppercase.entries.toList()
        ..sort((a, b) => a.key - b.key);
      if (pairs.length > 255) _fail('${language.name}: case map too long');
      final caseOffset = runes.length;
      for (final p in pairs) {
        runes
          ..add(p.key)
          ..add(p.value);
      }
      String row4(List<int> r) {
        if (r.length != 4) _fail('${language.name}: start row length');
        return '{${r.map(indexOf).join(', ')}}';
      }

      rows.add(
        '    {$symbolOffset, $top4Offset, $caseOffset, ${pairs.length}, ${model.primarySymbols.length}, '
        '${model.extensionSymbols.length}, ${row4(model.startTop4)}, ${row4(model.punctStartTop4)}, kTxtAvailable}, '
        '// g$generation ${language.name}',
      );
    }
    sets.add('    {$generation, $firstRow},');
  }
  if (runes.length > 0xffff || top4.length > 0xffff) {
    _fail('tables too large for 16-bit offsets');
  }
  final runeType = maxRune <= 0xffff ? 'uint16_t' : 'uint32_t';

  final punctuation = Im4TxtPunctuation.symbols;
  for (final rune in punctuation) {
    if (!_isScalar(rune)) {
      _fail('punctuation rune $rune is not a Unicode scalar value');
    }
  }

  final out = StringBuffer()
    ..writeln(
      '// Generated by tool/gen_cpp_txt_tables.dart from the Dart library. Do not edit.',
    )
    ..writeln()
    ..writeln('typedef $runeType TxtRune;')
    ..writeln('static const int kTxtLanguageCount = ${languages.length};')
    ..writeln(
      'static const int kTxtLanguageNoneWireId = ${Im4TxtModelRegistry.languageNoneWireId};',
    )
    ..writeln(
      'static const int kTxtExtendedLanguageHeaderWireId = ${Im4TxtModelRegistry.extendedLanguageHeaderWireId};',
    )
    ..writeln(
      'static const int kTxtExtendedLanguagePair8Format = ${Im4TxtModelRegistry.extendedLanguagePair8Format};',
    )
    ..writeln(
      'static const int kTxtRawUtf8HeaderFormat = ${Im4TxtModelRegistry.rawUtf8HeaderFormat};',
    )
    ..writeln(
      'static const int kTxtGlobalLanguageNoneId = ${Im4TxtModelRegistry.globalLanguageNoneId};',
    )
    ..writeln(
      'static const uint32_t kTxtPunctuationSpace = ${_hex(Im4TxtPunctuation.space)};',
    )
    ..writeln(
      'static const uint32_t kTxtPunctuationLineFeed = ${_hex(Im4TxtPunctuation.lineFeed)};',
    )
    ..writeln();
  _array(out, 'TxtRune', 'kTxtPunctuation', punctuation, fmt: _hex);
  _array(out, 'TxtRune', 'kTxtRunes', runes, fmt: _hex);
  _array(out, 'uint8_t', 'kTxtTop4', top4, perLine: 16);
  out
    ..writeln()
    ..writeln('static const TxtModelTable kTxtModels[${rows.length}] = {')
    ..writeAll(rows.map((r) => '$r\n'))
    ..writeln('};')
    ..writeln()
    ..writeln('static const TxtModelSetTable kTxtModelSets[${sets.length}] = {')
    ..writeAll(sets.map((r) => '$r\n'))
    ..writeln('};');
  final runeBytes = runeType == 'uint16_t' ? 2 : 4;
  out
    ..writeln()
    ..writeln(
      '// ${(punctuation.length + runes.length) * runeBytes} bytes of runes, ${top4.length} bytes of TOP4 rows, '
      '${rows.length} model rows, ${sets.length} model sets.',
    );
  stdout.write(out.toString());
}
