enum Im4TxtCodecError {
  invalidInput,
  unknownVersion,
  unknownLanguage,
  modelUnavailable,
  unsupportedModelGeneration,
  unexpectedEnd,
  invalidTop4Reference,
  invalidPrimaryId,
  invalidExtensionId,
  invalidPunctuationId,
  toggleWithoutLanguageB,
  invalidShift,
  unknownExtendedControl,
  invalidOtherLanguage,
  invalidUtf8Fallback,
  invalidRawUtf8,
  unsupportedExtendedHeader,
}

class Im4TxtCodecException implements Exception {
  final Im4TxtCodecError code;
  final String message;

  const Im4TxtCodecException(this.code, this.message);

  @override
  String toString() => 'Im4TxtCodecException($code): $message';
}
