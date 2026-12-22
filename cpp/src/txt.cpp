// Im4Txt text decoder: a port of Im4TxtCodec.decode (txt/txt_codec.dart),
// its bit reader (txt/bit_reader.dart) and the parts of the language models
// (txt/models/) decoding uses. Every Im4TxtCodecException becomes an error in
// the ErrorSink: unknownVersion, unsupportedModelGeneration and
// modelUnavailable are Status::Unsupported, the rest Status::Invalid.
#include "txt.h"

namespace im4
{
namespace detail
{
namespace
{

enum TxtModelState : uint8_t { kTxtNotDeclared, kTxtUnavailable, kTxtAvailable };

// One language of one model generation. Offsets index kTxtRunes / kTxtTop4.
struct TxtModelTable {
    uint16_t symbolOffset; // primary symbols, then extension symbols
    uint16_t top4Offset;   // four symbol indexes per symbol
    uint16_t caseOffset;   // caseCount (lowercase, uppercase) pairs, sorted
    uint8_t caseCount;
    uint8_t primaryCount;
    uint8_t extensionCount;
    uint8_t startTop4[4];      // symbol indexes
    uint8_t punctStartTop4[4]; // symbol indexes
    uint8_t state;             // TxtModelState
};

struct TxtModelSetTable {
    uint16_t generation;
    uint16_t firstModel; // kTxtModels index of kTxtLanguageCount rows, by language id
};

#include "txt_tables.inc"

const uint32_t kVersion = 1;
const int kHeaderFieldBits = 3;
const uint32_t kHeaderFieldEscape = 7;
const int kHeaderFieldEscapeBits = 8;
const int kLanguageBits = 3;
const int kRawUtf8PaddingBits = 4;
const uint32_t kPrimaryLimit = 32;
const uint32_t kExtensionLimit = 32;
const int kExtendedControlSubopcodeBits = 3;
const uint32_t kSwitchOtherLanguageSubopcode = 0;
const uint32_t kResetContextSubopcode = 1;
const uint32_t kUtf8RunSubopcode = 2;
const uint32_t kToggleCaseModeSubopcode = 3;
const int kUtf8RunLengthBits = 5;
const size_t kUtf8RunMaxBytes = 32;
const int kNoLanguage = -1;
const size_t kPunctuationCount = sizeof kTxtPunctuation / sizeof kTxtPunctuation[0];

enum class ContextKind { start, afterPunctuation, symbol };

// Port of txt/bit_reader.dart: most significant bit of each byte first.
// After an error reads return 0.
class TxtBitReader
{
  public:
    TxtBitReader(const uint8_t *data, size_t bitLength, ErrorSink &errors)
        : data_(data), bitLength_(bitLength), errors_(errors)
    {
    }

    size_t remainingBits() const { return bitLength_ - bitIndex_; }

    uint32_t readBit() { return readBits(1); }

    uint32_t readBits(int count)
    {
        if (!errors_.ok())
            return 0;
        if (count < 0 || count > 32) {
            errors_.invalid("Invalid bit field length");
            return 0;
        }
        if (static_cast<size_t>(count) > remainingBits()) {
            errors_.invalid("Unexpected end of Im4Txt bitstream");
            return 0;
        }
        uint32_t value = 0;
        for (int i = 0; i < count; i++) {
            uint32_t bit = (data_[bitIndex_ >> 3] >> (7 - (bitIndex_ & 7))) & 1u;
            value = (value << 1) | bit;
            bitIndex_++;
        }
        return value;
    }

  private:
    const uint8_t *data_;
    size_t bitLength_;
    size_t bitIndex_ = 0;
    ErrorSink &errors_;
};

// A view of one TxtModelTable, mirroring Im4TxtLanguageModel.
struct LanguageModel {
    const TxtModelTable *table = nullptr;

    size_t symbolCount() const { return static_cast<size_t>(table->primaryCount) + table->extensionCount; }
    uint32_t symbol(size_t index) const { return kTxtRunes[table->symbolOffset + index]; }
    uint32_t primarySymbol(uint32_t id) const { return symbol(id); }
    uint32_t extensionSymbol(uint32_t id) const { return symbol(table->primaryCount + id); }

    // _symbolIndexByRune is a map filled primary then extension, so a rune in
    // both tables maps to its last position.
    int symbolIndex(uint32_t rune) const
    {
        for (size_t i = symbolCount(); i-- > 0;)
            if (symbol(i) == rune)
                return static_cast<int>(i);
        return -1;
    }

    // lowercaseToUppercase[rune]: false when the map has no entry.
    bool lowercaseToUppercase(uint32_t rune, uint32_t &uppercase) const
    {
        const TxtRune *pairs = &kTxtRunes[table->caseOffset];
        size_t low = 0, high = table->caseCount;
        while (low < high) {
            size_t middle = (low + high) / 2;
            uint32_t key = pairs[middle * 2];
            if (key == rune) {
                uppercase = pairs[middle * 2 + 1];
                return true;
            }
            if (key < rune)
                low = middle + 1;
            else
                high = middle;
        }
        return false;
    }

    // top4ForContext as four symbol indexes; nullptr is the empty list.
    const uint8_t *top4ForContext(ContextKind kind, bool hasPrevious, uint32_t previousRune) const
    {
        if (kind == ContextKind::start)
            return table->startTop4;
        if (kind == ContextKind::afterPunctuation)
            return table->punctStartTop4;
        if (!hasPrevious)
            return nullptr;
        int index = symbolIndex(previousRune);
        return index < 0 ? nullptr : &kTxtTop4[table->top4Offset + static_cast<size_t>(index) * 4];
    }
};

const TxtModelSetTable *_modelSetForGeneration(uint32_t generation)
{
    for (const TxtModelSetTable &set : kTxtModelSets)
        if (set.generation == generation)
            return &set;
    return nullptr;
}

// Im4TxtModelSet.declarationFor; language is a language id (not kNoLanguage).
const TxtModelTable &declarationFor(const TxtModelSetTable *set, int language)
{
    return kTxtModels[set->firstModel + static_cast<size_t>(language)];
}

// Im4TxtModelSet.isAvailable; language is a language id or kNoLanguage.
bool isAvailable(const TxtModelSetTable *set, int language)
{
    return language >= 0 && declarationFor(set, language).state == kTxtAvailable;
}

// Im4TxtModelRegistry.languageForGlobalId. Language, wire and global ids are
// the same numbers (the generator checks this).
int languageForGlobalId(uint32_t globalId)
{
    if (globalId == static_cast<uint32_t>(kTxtGlobalLanguageNoneId) || globalId >= static_cast<uint32_t>(kTxtLanguageCount))
        return kNoLanguage;
    return static_cast<int>(globalId);
}

int fromWireId(uint32_t wireId)
{
    return wireId < static_cast<uint32_t>(kTxtLanguageCount) ? static_cast<int>(wireId) : kNoLanguage;
}

// Runes come from the tables, which hold Unicode scalar values only.
void appendUtf8(std::string &out, uint32_t rune)
{
    if (rune < 0x80) {
        out += static_cast<char>(rune);
    } else if (rune < 0x800) {
        out += static_cast<char>(0xc0 | (rune >> 6));
        out += static_cast<char>(0x80 | (rune & 0x3f));
    } else if (rune < 0x10000) {
        out += static_cast<char>(0xe0 | (rune >> 12));
        out += static_cast<char>(0x80 | ((rune >> 6) & 0x3f));
        out += static_cast<char>(0x80 | (rune & 0x3f));
    } else {
        out += static_cast<char>(0xf0 | (rune >> 18));
        out += static_cast<char>(0x80 | ((rune >> 12) & 0x3f));
        out += static_cast<char>(0x80 | ((rune >> 6) & 0x3f));
        out += static_cast<char>(0x80 | (rune & 0x3f));
    }
}

// Dart's utf8.decode(bytes, allowMalformed: false): strict UTF-8, without
// overlongs, surrogates or runes past U+10FFFF. Like Dart it drops one
// leading byte order mark. Valid input re-encodes to the same bytes, so the
// bytes are appended as they are.
bool appendStrictUtf8(const uint8_t *bytes, size_t length, std::string &out)
{
    for (size_t i = 0; i < length;) {
        uint8_t lead = bytes[i];
        size_t extra;
        uint32_t min;
        uint32_t rune;
        if (lead < 0x80) {
            i++;
            continue;
        } else if (lead >= 0xc2 && lead <= 0xdf) {
            extra = 1, min = 0x80, rune = lead & 0x1fu;
        } else if (lead >= 0xe0 && lead <= 0xef) {
            extra = 2, min = 0x800, rune = lead & 0x0fu;
        } else if (lead >= 0xf0 && lead <= 0xf4) {
            extra = 3, min = 0x10000, rune = lead & 0x07u;
        } else {
            return false;
        }
        if (extra > length - i - 1)
            return false;
        for (size_t k = 1; k <= extra; k++) {
            uint8_t next = bytes[i + k];
            if ((next & 0xc0) != 0x80)
                return false;
            rune = (rune << 6) | (next & 0x3fu);
        }
        if (rune < min || rune > 0x10ffff || (rune >= 0xd800 && rune <= 0xdfff))
            return false;
        i += extra + 1;
    }
    size_t start = (length >= 3 && bytes[0] == 0xef && bytes[1] == 0xbb && bytes[2] == 0xbf) ? 3 : 0;
    out.append(reinterpret_cast<const char *>(bytes) + start, length - start);
    return true;
}

// Version and generation: three bits, or the escape 7 and eight more bits
// of value - 7.
uint32_t _readHeaderField(TxtBitReader &reader)
{
    uint32_t inlineValue = reader.readBits(kHeaderFieldBits);
    if (inlineValue != kHeaderFieldEscape)
        return inlineValue;
    return kHeaderFieldEscape + reader.readBits(kHeaderFieldEscapeBits);
}

struct Header {
    bool rawUtf8 = false;
    int languageA = kNoLanguage;
    int languageB = kNoLanguage;
};

// The language part of the header; decodeTxt checks the generation has
// tables for the languages.
bool _readHeader(TxtBitReader &reader, Header &header, ErrorSink &errors)
{
    uint32_t languageAInline = reader.readBits(kLanguageBits);
    uint32_t languageBInlineOrFormat = reader.readBits(kLanguageBits);
    if (!errors.ok())
        return false;
    if (languageAInline != static_cast<uint32_t>(kTxtExtendedLanguageHeaderWireId)) {
        header.languageA = fromWireId(languageAInline);
        if (header.languageA == kNoLanguage)
            return errors.invalid("Invalid Im4Txt Language A");
        header.languageB = fromWireId(languageBInlineOrFormat);
        if (languageBInlineOrFormat != static_cast<uint32_t>(kTxtLanguageNoneWireId) && header.languageB == kNoLanguage)
            return errors.invalid("Invalid Im4Txt Language B");
        return true;
    }
    if (languageBInlineOrFormat == static_cast<uint32_t>(kTxtRawUtf8HeaderFormat)) {
        header.rawUtf8 = true;
        return true;
    }
    if (languageBInlineOrFormat != static_cast<uint32_t>(kTxtExtendedLanguagePair8Format))
        return errors.invalid("Unsupported Im4Txt extended language header");
    uint32_t languageAGlobal = reader.readBits(8);
    uint32_t languageBGlobal = reader.readBits(8);
    if (!errors.ok())
        return false;
    if (languageAGlobal == static_cast<uint32_t>(kTxtGlobalLanguageNoneId))
        return errors.invalid("Im4Txt extended Language A cannot be NONE");
    header.languageA = languageForGlobalId(languageAGlobal);
    header.languageB = languageForGlobalId(languageBGlobal);
    if (header.languageA == kNoLanguage ||
        (languageBGlobal != static_cast<uint32_t>(kTxtGlobalLanguageNoneId) && header.languageB == kNoLanguage))
        return errors.invalid("Unknown Im4Txt global language ID");
    return true;
}

bool _readRawUtf8Payload(TxtBitReader &reader, std::string &out, ErrorSink &errors)
{
    uint32_t padding = reader.readBits(kRawUtf8PaddingBits);
    if (!errors.ok())
        return false;
    if (padding != 0)
        return errors.invalid("Im4Txt RAW_UTF8 padding bits must be zero");
    if (reader.remainingBits() % 8 != 0)
        return errors.invalid("Im4Txt RAW_UTF8 payload must be byte-aligned");
    std::string bytes;
    bytes.reserve(reader.remainingBits() / 8);
    while (reader.remainingBits() > 0)
        bytes += static_cast<char>(reader.readBits(8));
    if (!appendStrictUtf8(reinterpret_cast<const uint8_t *>(bytes.data()), bytes.size(), out))
        return errors.invalid("Invalid Im4Txt RAW_UTF8 bytes");
    return true;
}

// The TOP4 rank after the leading 0: 0 -> 0, 10 -> 1, 110 -> 2, 111 -> 3.
uint32_t _readTop4Rank(TxtBitReader &reader)
{
    if (reader.readBit() == 0)
        return 0;
    if (reader.readBit() == 0)
        return 1;
    return reader.readBit() == 0 ? 2 : 3;
}

// The state of Im4TxtCodec.decode's loop and its local closures.
struct Decoder {
    TxtBitReader &reader;
    ErrorSink &errors;
    std::string &output;
    const TxtModelSetTable *modelSet;
    int languageA;
    int languageB;
    int currentLanguage;
    ContextKind contextKind = ContextKind::start;
    bool hasPreviousRune = false;
    uint32_t previousRune = 0;
    bool shift = false;
    bool capsMode = false;

    void startContext()
    {
        hasPreviousRune = false;
        contextKind = ContextKind::start;
    }

    bool currentModel(LanguageModel &model)
    {
        if (isAvailable(modelSet, currentLanguage)) {
            model.table = &declarationFor(modelSet, currentLanguage);
            return true;
        }
        bool knownLanguage = currentLanguage >= 0 && declarationFor(modelSet, currentLanguage).state != kTxtNotDeclared;
        return knownLanguage ? errors.unsupported("Im4Txt model is unavailable")
                             : errors.invalid("Language token without active Im4Txt language");
    }

    bool emitLanguageRune(const LanguageModel &model, uint32_t rune)
    {
        uint32_t uppercaseRune = 0;
        bool caseable = model.lowercaseToUppercase(rune, uppercaseRune);
        if (shift && !caseable)
            return errors.invalid("Im4Txt SHIFT cannot be applied to this symbol");
        // SHIFT inverts the case of one symbol; CAPS_MODE makes uppercase the
        // default. Symbols without an uppercase form ignore both.
        bool makeUppercase = caseable && (capsMode != shift);
        appendUtf8(output, makeUppercase ? uppercaseRune : rune);
        contextKind = ContextKind::symbol;
        hasPreviousRune = true;
        previousRune = rune;
        shift = false;
        return true;
    }

    bool assertNoPendingShiftBeforeControl()
    {
        return shift ? errors.invalid("Im4Txt SHIFT must be followed by a language symbol") : true;
    }

    // _contextAfterPunctuationRune: SPACE keeps a symbol context (and turns
    // AFTER_PUNCT into START), LF starts over, anything else is AFTER_PUNCT.
    void contextAfterPunctuationRune(uint32_t rune)
    {
        if (rune == kTxtPunctuationSpace) {
            if (contextKind != ContextKind::symbol)
                startContext();
            return;
        }
        if (rune == kTxtPunctuationLineFeed) {
            startContext();
            return;
        }
        contextKind = ContextKind::afterPunctuation;
        hasPreviousRune = false;
    }

    bool extendedControl()
    {
        if (!assertNoPendingShiftBeforeControl())
            return false;
        uint32_t subopcode = reader.readBits(kExtendedControlSubopcodeBits);
        if (!errors.ok())
            return false;
        switch (subopcode) {
        case kSwitchOtherLanguageSubopcode: {
            uint32_t globalId = reader.readBits(8);
            if (!errors.ok())
                return false;
            int language = languageForGlobalId(globalId);
            if (language == kNoLanguage)
                return errors.invalid("Invalid Im4Txt SWITCH_OTHER_LANGUAGE");
            if (!isAvailable(modelSet, language))
                return errors.unsupported("Im4Txt SWITCH_OTHER_LANGUAGE references an unavailable model");
            currentLanguage = language;
            startContext();
            return true;
        }
        case kResetContextSubopcode:
            startContext();
            return true;
        case kUtf8RunSubopcode: {
            size_t length = reader.readBits(kUtf8RunLengthBits) + 1;
            uint8_t bytes[kUtf8RunMaxBytes];
            for (size_t i = 0; i < length; i++)
                bytes[i] = static_cast<uint8_t>(reader.readBits(8));
            if (!errors.ok())
                return false;
            if (!appendStrictUtf8(bytes, length, output))
                return errors.invalid("Invalid Im4Txt UTF8_RUN bytes");
            startContext();
            return true;
        }
        case kToggleCaseModeSubopcode:
            // Case mode leaves the prediction context alone: the model is
            // defined over lowercase symbols.
            capsMode = !capsMode;
            return true;
        default:
            return errors.invalid("Unknown Im4Txt extended control");
        }
    }

    // Reads one bit of the token tree into bit; false after an error.
    bool next(uint32_t &bit)
    {
        bit = reader.readBit();
        return errors.ok();
    }

    // One token: 0 TOP4, 10 PRIMARY, 110 PUNCT, 1110 EXTENSION, 11110 SHIFT,
    // 111110 TOGGLE_LANGUAGE, 111111 extended control.
    bool token()
    {
        LanguageModel model;
        uint32_t bit;
        if (!next(bit))
            return false;
        if (bit == 0) {
            uint32_t rank = _readTop4Rank(reader);
            if (!errors.ok() || !currentModel(model))
                return false;
            const uint8_t *predictions = model.top4ForContext(contextKind, hasPreviousRune, previousRune);
            if (predictions == nullptr) // rows otherwise hold four symbols
                return errors.invalid("Invalid Im4Txt TOP4 reference");
            return emitLanguageRune(model, model.symbol(predictions[rank]));
        }
        if (!next(bit))
            return false;
        if (bit == 0) {
            uint32_t primaryId = reader.readBits(5);
            if (!errors.ok() || !currentModel(model))
                return false;
            if (primaryId >= kPrimaryLimit || primaryId >= model.table->primaryCount)
                return errors.invalid("Invalid Im4Txt primary literal");
            return emitLanguageRune(model, model.primarySymbol(primaryId));
        }
        if (!next(bit))
            return false;
        if (bit == 0) {
            if (!assertNoPendingShiftBeforeControl())
                return false;
            uint32_t punctuationId = reader.readBits(5);
            if (!errors.ok())
                return false;
            if (punctuationId >= kPunctuationCount)
                return errors.invalid("Invalid Im4Txt punctuation literal");
            uint32_t rune = kTxtPunctuation[punctuationId];
            appendUtf8(output, rune);
            contextAfterPunctuationRune(rune);
            return true;
        }
        if (!next(bit))
            return false;
        if (bit == 0) {
            uint32_t extensionId = reader.readBits(5);
            if (!errors.ok() || !currentModel(model))
                return false;
            if (extensionId >= kExtensionLimit || extensionId >= model.table->extensionCount)
                return errors.invalid("Invalid Im4Txt extension literal");
            return emitLanguageRune(model, model.extensionSymbol(extensionId));
        }
        if (!next(bit))
            return false;
        if (bit == 0) {
            if (shift)
                return errors.invalid("Duplicate Im4Txt SHIFT");
            shift = true;
            return true;
        }
        if (!next(bit))
            return false;
        if (bit == 0) {
            if (!assertNoPendingShiftBeforeControl())
                return false;
            if (languageB == kNoLanguage)
                return errors.invalid("Im4Txt TOGGLE_LANGUAGE without Language B");
            if (currentLanguage == languageA)
                currentLanguage = languageB;
            else if (currentLanguage == languageB)
                currentLanguage = languageA;
            else
                return errors.invalid("Im4Txt TOGGLE_LANGUAGE outside A/B context");
            startContext();
            return true;
        }
        return extendedControl();
    }
};

bool decode(TxtBitReader &reader, std::string &out, ErrorSink &errors)
{
    uint32_t receivedVersion = _readHeaderField(reader);
    if (!errors.ok())
        return false;
    if (receivedVersion != kVersion)
        return errors.unsupported("Unsupported Im4Txt version");
    uint32_t generation = _readHeaderField(reader);
    if (!errors.ok())
        return false;
    Header header;
    if (!_readHeader(reader, header, errors))
        return false;
    if (header.rawUtf8) {
        // RAW_UTF8 uses no tables, so a stream of any generation decodes.
        return _readRawUtf8Payload(reader, out, errors);
    }
    const TxtModelSetTable *modelSet = _modelSetForGeneration(generation);
    if (modelSet == nullptr)
        return errors.unsupported("Im4Txt model generation is not available in this build");
    if (!isAvailable(modelSet, header.languageA) || (header.languageB != kNoLanguage && !isAvailable(modelSet, header.languageB)))
        return errors.unsupported("Im4Txt payload requires a language model unavailable in this build");

    Decoder decoder{reader, errors, out, modelSet, header.languageA, header.languageB, header.languageA};
    while (reader.remainingBits() > 0)
        if (!decoder.token())
            return false;
    if (decoder.shift)
        return errors.invalid("Im4Txt stream ends after SHIFT");
    return errors.ok();
}

} // namespace

bool decodeTxt(const uint8_t *bits, size_t bitLength, std::string &out, ErrorSink &errors)
{
    out.clear();
    TxtBitReader reader(bits, bitLength, errors);
    if (decode(reader, out, errors))
        return true;
    out.clear();
    return false;
}

} // namespace detail
} // namespace im4
