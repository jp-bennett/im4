import 'models/txt_model.dart';
import 'models/txt_model_registry.dart';

/// The two languages a stream declares: A is the starting language, B the one
/// `TOGGLE_LANGUAGE` reaches, or none.
class Im4TxtLanguagePair {
  const Im4TxtLanguagePair(this.a, [this.b]);

  final Im4TxtLanguageId a;
  final Im4TxtLanguageId? b;

  /// A default pair derived from the UI language:
  /// that language and EN, or EN and RU when the UI is English. A UI
  /// language with no model falls back to RU when it is written in Cyrillic
  /// and to EN otherwise, so the second language stays the one most likely
  /// to be mixed in. Trying every available pair instead costs a full planning
  /// pass per pair on every encode.
  factory Im4TxtLanguagePair.forLocale(
    String languageCode, {
    Im4TxtModelSet? modelSet,
  }) {
    final set = modelSet ?? Im4TxtModelRegistry.latest;
    final code = languageCode.trim().toLowerCase();
    Im4TxtLanguageId? own;
    for (final id in Im4TxtLanguageId.values) {
      if (id.name == code) {
        own = id;
        break;
      }
    }
    if (own == null || !set.isAvailable(own)) {
      own = _cyrillicLanguageCodes.contains(code)
          ? Im4TxtLanguageId.ru
          : Im4TxtLanguageId.en;
    }
    final other = own == Im4TxtLanguageId.en
        ? Im4TxtLanguageId.ru
        : Im4TxtLanguageId.en;
    return Im4TxtLanguagePair(own, set.isAvailable(other) ? other : null);
  }

  static const Set<String> _cyrillicLanguageCodes = <String>{
    'ru',
    'uk',
    'be',
    'bg',
    'sr',
    'mk',
    'kk',
    'ky',
    'tg',
    'mn',
  };

  @override
  bool operator ==(Object other) =>
      other is Im4TxtLanguagePair && other.a == a && other.b == b;

  @override
  int get hashCode => Object.hash(a, b);

  @override
  String toString() => 'Im4TxtLanguagePair(${a.name}, ${b?.name})';
}

class Im4TxtEncodeOptions {
  final Im4TxtLanguageId? languageA;
  final Im4TxtLanguageId? languageB;

  /// Model-set generation to encode with; null takes the latest one the
  /// build has. A generation this build lacks is `unsupportedModelGeneration`.
  final int? modelGeneration;
  final bool collectStats;

  const Im4TxtEncodeOptions({
    this.languageA,
    this.languageB,
    this.modelGeneration,
    this.collectStats = true,
  });
}
