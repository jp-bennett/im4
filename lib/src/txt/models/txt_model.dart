enum Im4TxtLanguageId {
  en,
  ru,
  fr,
  de,
  it,
  uk,
  be;

  int get wireId {
    return switch (this) {
      Im4TxtLanguageId.en => 0,
      Im4TxtLanguageId.ru => 1,
      Im4TxtLanguageId.fr => 2,
      Im4TxtLanguageId.de => 3,
      Im4TxtLanguageId.it => 4,
      Im4TxtLanguageId.uk => 5,
      Im4TxtLanguageId.be => 6,
    };
  }

  int get globalId => wireId;

  bool get hasInlineHeaderId => wireId >= 0 && wireId <= 6;

  static Im4TxtLanguageId? fromWireId(int value) {
    return switch (value) {
      0 => Im4TxtLanguageId.en,
      1 => Im4TxtLanguageId.ru,
      2 => Im4TxtLanguageId.fr,
      3 => Im4TxtLanguageId.de,
      4 => Im4TxtLanguageId.it,
      5 => Im4TxtLanguageId.uk,
      6 => Im4TxtLanguageId.be,
      7 => null,
      _ => null,
    };
  }

  static Im4TxtLanguageId? fromGlobalId(int value) {
    return fromWireId(value);
  }
}

enum Im4TxtTableId {
  en,
  ru,
  fr,
  de,
  it,
  uk,
  be,
  punctuation;

  static Im4TxtTableId fromLanguage(Im4TxtLanguageId language) {
    return switch (language) {
      Im4TxtLanguageId.en => Im4TxtTableId.en,
      Im4TxtLanguageId.ru => Im4TxtTableId.ru,
      Im4TxtLanguageId.fr => Im4TxtTableId.fr,
      Im4TxtLanguageId.de => Im4TxtTableId.de,
      Im4TxtLanguageId.it => Im4TxtTableId.it,
      Im4TxtLanguageId.uk => Im4TxtTableId.uk,
      Im4TxtLanguageId.be => Im4TxtTableId.be,
    };
  }
}

class Im4TxtLanguageModel {
  final Im4TxtLanguageId id;
  final bool available;
  final String? wireHash;
  final List<int> primarySymbols;
  final List<int> extensionSymbols;
  final List<List<int>> top4;
  final List<int> startTop4;
  final List<int> punctStartTop4;
  final Map<int, int> uppercaseToLowercase;
  final Map<int, int> lowercaseToUppercase;
  final Map<int, int> _primaryIdByRune;
  final Map<int, int> _extensionIdByRune;
  final Map<int, int> _symbolIndexByRune;

  Im4TxtLanguageModel({
    required this.id,
    this.wireHash,
    required Iterable<int> primarySymbols,
    required Iterable<int> extensionSymbols,
    required Iterable<int> startTop4,
    required Iterable<int> punctStartTop4,
    required Iterable<Iterable<int>> top4,
    required Map<int, int> uppercaseToLowercase,
  }) : available = true,
       primarySymbols = List<int>.unmodifiable(primarySymbols),
       extensionSymbols = List<int>.unmodifiable(extensionSymbols),
       startTop4 = List<int>.unmodifiable(startTop4),
       punctStartTop4 = List<int>.unmodifiable(punctStartTop4),
       top4 = List<List<int>>.unmodifiable(
         top4.map((row) => List<int>.unmodifiable(row)),
       ),
       uppercaseToLowercase = Map<int, int>.unmodifiable(uppercaseToLowercase),
       lowercaseToUppercase = Map<int, int>.unmodifiable({
         for (final entry in uppercaseToLowercase.entries)
           entry.value: entry.key,
       }),
       _primaryIdByRune = {
         for (var i = 0; i < primarySymbols.length; i++)
           primarySymbols.elementAt(i): i,
       },
       _extensionIdByRune = {
         for (var i = 0; i < extensionSymbols.length; i++)
           extensionSymbols.elementAt(i): i,
       },
       _symbolIndexByRune = {
         for (var i = 0; i < primarySymbols.length; i++)
           primarySymbols.elementAt(i): i,
         for (var i = 0; i < extensionSymbols.length; i++)
           extensionSymbols.elementAt(i): primarySymbols.length + i,
       } {
    if (this.primarySymbols.length > 32) {
      throw ArgumentError('Im4Txt primary table is limited to 32 symbols');
    }
    if (this.extensionSymbols.length > 32) {
      throw ArgumentError('Im4Txt extension table is limited to 32 symbols');
    }
    if (!this.primarySymbols.contains(0x20)) {
      throw ArgumentError('Im4Txt primary table must contain SPACE');
    }
    if (this.startTop4.length != 4) {
      throw ArgumentError('Im4Txt startTop4 must contain exactly 4 symbols');
    }
    if (this.punctStartTop4.length != 4) {
      throw ArgumentError(
        'Im4Txt punctStartTop4 must contain exactly 4 symbols',
      );
    }
    if (this.top4.length != symbolCount ||
        this.top4.any((row) => row.length != 4)) {
      throw ArgumentError(
        'Im4Txt top4 must contain one 4-symbol row per symbol',
      );
    }
    _validateTop4Row(this.startTop4, 'startTop4');
    _validateTop4Row(this.punctStartTop4, 'punctStartTop4');
    for (var i = 0; i < this.top4.length; i++) {
      _validateTop4Row(this.top4[i], 'top4[$i]');
    }
  }

  Im4TxtLanguageModel.unavailable({required this.id})
    : available = false,
      wireHash = null,
      primarySymbols = const <int>[],
      extensionSymbols = const <int>[],
      top4 = const <List<int>>[],
      startTop4 = const <int>[],
      punctStartTop4 = const <int>[],
      uppercaseToLowercase = const <int, int>{},
      lowercaseToUppercase = const <int, int>{},
      _primaryIdByRune = const <int, int>{},
      _extensionIdByRune = const <int, int>{},
      _symbolIndexByRune = const <int, int>{};

  int get symbolCount => primarySymbols.length + extensionSymbols.length;

  int get globalId => id.globalId;

  List<int> get symbols => <int>[...primarySymbols, ...extensionSymbols];

  bool containsSymbol(int rune) => _symbolIndexByRune.containsKey(rune);

  int? symbolIndex(int rune) => _symbolIndexByRune[rune];

  int? primaryId(int rune) => _primaryIdByRune[rune];

  int? extensionId(int rune) => _extensionIdByRune[rune];

  int? normalizeRune(int rune) {
    if (containsSymbol(rune)) return rune;
    return uppercaseToLowercase[rune];
  }

  List<int> top4ForContext(
    Im4TxtPredictionContextKind contextKind,
    int? previousRune,
  ) {
    if (contextKind == Im4TxtPredictionContextKind.start) return startTop4;
    if (contextKind == Im4TxtPredictionContextKind.afterPunctuation) {
      return punctStartTop4;
    }
    if (previousRune == null) return const <int>[];
    final index = symbolIndex(previousRune);
    return index == null ? const <int>[] : top4[index];
  }

  void _validateTop4Row(List<int> row, String label) {
    final seen = <int>{};
    for (final symbol in row) {
      if (!containsSymbol(symbol)) {
        throw ArgumentError('Im4Txt $label contains an unknown symbol');
      }
      if (!seen.add(symbol)) {
        throw ArgumentError('Im4Txt $label contains duplicate symbols');
      }
    }
  }
}

enum Im4TxtPredictionContextKind { start, afterPunctuation, symbol }
