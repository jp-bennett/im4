// Raster layer decoder: a port of Im4RasterCodec's decode path
// (lib/src/raster_codec.dart, _decodeBody and everything it calls).
// Function names mirror the Dart ones so the two can be compared. Every Dart
// exception on this path (Im4InvalidPayloadException, RangeError, ...)
// becomes Status::Invalid; the raster codec never throws
// Im4UnsupportedFormatException while decoding.
#include "raster.h"
#include "palette.h"
#include "raster_bit_reader.h"

#include <cstdint>
#include <vector>

namespace im4
{
namespace detail
{
namespace
{

// Pixels while decoding: profile palette entries or local palette indices.
using Pixels = std::vector<int32_t>;

// Im4RasterContainer, in wire order (3 bits: every id is valid).
enum class Container : uint8_t {
    Block,
    CompactBlock,
    BoundsBlock,
    CompactBoundsBlock,
    Regions,
    CompactRegionsStream,
    SolidBackground,
    SolidRects,
};

// Im4RasterBlockAlgorithm, in wire order.
enum class Algorithm : uint8_t {
    RawGlobal,
    RawLocal,
    CompactRle,
    CompactSparse,
    BiColorMask,
    RowRepeat,
    LzPixels,
    Quadtree,
    Bitplanes,
    AdaptiveBitplanes,
    DirectBitplanes,
    CompactRowDelta,
    DirectRowDelta,
    RowDelta,
    VarUintRle,
    VarUintSparse,
};
constexpr int kAlgorithmCount = 16;

// ScanMode: h (rows), v (columns), s (serpentine rows), sv (serpentine columns).
enum class Scan : uint8_t { H, V, S, SV };

constexpr int kTransparentFlag = 0x80;
constexpr int kImplicitWhiteBackgroundFlag = 0x40;
constexpr int kScanShift = 4;
constexpr int kScanMask = 0x30;
constexpr int kContainerContextContainerShift = 5;
constexpr int kContainerContextMask = 0x1f;
constexpr int kMinSize = 1;
constexpr int kMaxSize = 256;
constexpr int kMaxRegions = 32;
constexpr int kMinLzMatchLength = 3;
constexpr int kLocalPaletteDescriptorBits = 2;
constexpr int kLocalPaletteSmallLengthLimit = 64;
constexpr int kLocalPaletteMediumLengthLimit = 128;
constexpr int kLocalPaletteDescriptorBitmap = 0;
constexpr int kLocalPaletteDescriptorSortedDelta = 1;
constexpr int kLocalPaletteDescriptorRangeRuns = 2;
constexpr int kLocalPaletteDescriptorBankBitmaps = 3;
constexpr int kLocalPaletteBankDescriptorBitmaps = 0;
constexpr int kHybridCommonRegionAlgorithmMarker = 31;

constexpr int kRowDeltaOpBits = 2;
constexpr int kRowDeltaOpRaw = 0;
constexpr int kRowDeltaOpRepeat = 1;
constexpr int kRowDeltaOpIndexed = 2;
constexpr int kRowDeltaOpExtended = 3;
constexpr int kRowDeltaExtendedBits = 2;
constexpr int kRowDeltaExtendedMask = 0;
constexpr int kRowDeltaExtendedSegments = 1;
constexpr int kRowDeltaExtendedSameScalarMask = 2;
constexpr int kRowDeltaExtendedRepeatRun = 3;

constexpr int kCompactRowDeltaOpBits = 3;
constexpr int kCompactRowDeltaOpRepeat = 0;
constexpr int kCompactRowDeltaOpRaw = 1;
constexpr int kCompactRowDeltaOpIndexed = 2;
constexpr int kCompactRowDeltaOpSameScalar = 3;
constexpr int kCompactRowDeltaOpSegments = 4;
constexpr int kCompactRowDeltaOpTrimmedMask = 5;
constexpr int kCompactRowDeltaOpRepeatRun = 6;
constexpr int kCompactRowDeltaOpPredicted = 7;
constexpr int kRowDeltaPredictorSame = 0;
constexpr int kRowDeltaPredictorLeft = 1;
constexpr int kRowDeltaPredictorRight = 2;

struct Bounds {
    int32_t x = 0;
    int32_t y = 0;
    int32_t width = 0;
    int32_t height = 0;
};

int localBits(int64_t colorCount) { return colorCount <= 1 ? 0 : bitLength64(colorCount - 1); }

int geometryBits(int64_t size) { return size <= 1 ? 0 : bitLength64(size - 1); }

bool canUseCompactBlockHeader(Algorithm algorithm)
{
    return algorithm == Algorithm::RawGlobal || algorithm == Algorithm::RawLocal || algorithm == Algorithm::BiColorMask;
}

bool blockAlgorithmUsesBackgroundRef(Algorithm algorithm)
{
    return algorithm == Algorithm::CompactSparse || algorithm == Algorithm::VarUintSparse || algorithm == Algorithm::BiColorMask;
}

bool isGrayscaleProfile(Profile profile)
{
    return profile == Profile::Grayscale8 || profile == Profile::Grayscale16 || profile == Profile::Grayscale32;
}

int64_t rowLengthForScan(Scan scan, int32_t width, int32_t height)
{
    return scan == Scan::H || scan == Scan::S ? width : height;
}

bool contains(const Pixels &list, int32_t value)
{
    for (int32_t v : list)
        if (v == value)
            return true;
    return false;
}

int bitCount(int64_t value)
{
    int count = 0;
    for (uint64_t v = static_cast<uint64_t>(value); v != 0; v >>= 1)
        count += static_cast<int>(v & 1);
    return count;
}

// Puts pixels from scan order back in rows (Dart _fromScanOrder). linear
// holds exactly width * height values.
void fromScanOrder(const Pixels &linear, int32_t width, int32_t height, Scan scan, Pixels &result)
{
    if (scan == Scan::H) {
        result = linear;
        return;
    }
    result.assign(static_cast<size_t>(width) * height, 0);
    size_t index = 0;
    switch (scan) {
    case Scan::H:
        break;
    case Scan::V:
        for (int32_t x = 0; x < width; x++)
            for (int32_t y = 0; y < height; y++)
                result[y * width + x] = linear[index++];
        break;
    case Scan::S:
        for (int32_t y = 0; y < height; y++) {
            if ((y & 1) == 0) {
                for (int32_t x = 0; x < width; x++)
                    result[y * width + x] = linear[index++];
            } else {
                for (int32_t x = width - 1; x >= 0; x--)
                    result[y * width + x] = linear[index++];
            }
        }
        break;
    case Scan::SV:
        for (int32_t x = 0; x < width; x++) {
            if ((x & 1) == 0) {
                for (int32_t y = 0; y < height; y++)
                    result[y * width + x] = linear[index++];
            } else {
                for (int32_t y = height - 1; y >= 0; y--)
                    result[y * width + x] = linear[index++];
            }
        }
        break;
    }
}

// Copies a decoded block (bounds.width x bounds.height, rows) into pixels.
void blit(Pixels &pixels, int32_t width, const Bounds &bounds, const Pixels &source)
{
    for (int32_t row = 0; row < bounds.height; row++) {
        size_t srcStart = static_cast<size_t>(row) * bounds.width;
        size_t dstStart = static_cast<size_t>(bounds.y + row) * width + bounds.x;
        for (int32_t col = 0; col < bounds.width; col++)
            pixels[dstStart + col] = source[srcStart + col];
    }
}

class Decoder
{
  public:
    Decoder(V3BitReader &reader, Profile profile)
        : r(reader), profile_(profile), globalBits_(colorBits(profile)),
          paletteSize_(static_cast<int32_t>(profilePaletteSize(profile)))
    {
    }

    bool decodeBody(uint8_t header, RasterImage &out);

  private:
    V3BitReader &r;
    Profile profile_;
    int globalBits_;      // Dart _globalBits(profile)
    int32_t paletteSize_; // Dart _paletteSize(profile)

    bool fail(const char *message) { return r.fail(message); }

    // ------------------------------------------------------------ ids and checks

    bool algorithmFromId(int64_t value, Algorithm &out)
    {
        if (!r.ok())
            return false;
        if (value < 0 || value >= kAlgorithmCount)
            return fail("Unknown im4 raster algorithm");
        out = static_cast<Algorithm>(value);
        return true;
    }

    bool topLevelAlgorithm(Container container, int context, Algorithm &out)
    {
        switch (container) {
        case Container::Block:
        case Container::CompactBlock:
        case Container::BoundsBlock:
        case Container::CompactBoundsBlock:
            return algorithmFromId(context, out);
        default:
            out = Algorithm::RawGlobal;
            return true;
        }
    }

    bool validateTopLevelScan(Container container, Algorithm algorithm, Scan scan)
    {
        bool requiresHorizontalScan = false;
        switch (container) {
        case Container::CompactBlock:
        case Container::Regions:
        case Container::CompactRegionsStream:
        case Container::SolidBackground:
        case Container::SolidRects:
            requiresHorizontalScan = true;
            break;
        case Container::CompactBoundsBlock:
            requiresHorizontalScan = canUseCompactBlockHeader(algorithm);
            break;
        default:
            break;
        }
        if (requiresHorizontalScan && scan != Scan::H)
            return fail("Container requires horizontal top-level scan");
        if (algorithm == Algorithm::Quadtree && scan != Scan::H)
            return fail("Quadtree requires horizontal scan");
        return true;
    }

    // The implicit white flag only goes with containers that read a background.
    bool validateImplicitWhiteBackground(Container container, Algorithm algorithm, bool implicitWhiteBackground)
    {
        if (!implicitWhiteBackground)
            return true;
        bool allowed = true;
        if (container == Container::Block || container == Container::CompactBlock)
            allowed = blockAlgorithmUsesBackgroundRef(algorithm);
        if (!allowed)
            return fail("Implicit white background is not valid for this container");
        return true;
    }

    // ------------------------------------------------------------ geometry

    // Each size has exactly one encoding; the others are rejected.
    bool readDimensions(int32_t &width, int32_t &height)
    {
        int64_t mode = r.readBits(2);
        int64_t w = 0, h = 0;
        switch (mode) {
        case 0: // square up to 64
            w = r.readBits(6) + 1;
            h = w;
            break;
        case 1: // small, up to 32x32
            w = r.readBits(5) + 1;
            h = r.readBits(5) + 1;
            if (r.ok() && w == h)
                return fail("Non-canonical small square dimensions");
            break;
        case 2: // medium, up to 64x64
            w = r.readBits(6) + 1;
            h = r.readBits(6) + 1;
            if (r.ok() && (w == h || (w <= 32 && h <= 32)))
                return fail("Non-canonical medium dimensions");
            break;
        default: { // extended, up to 256
            bool generalRectangle = r.readBits(1) != 0;
            if (!generalRectangle) {
                w = r.readBits(8) + 1;
                h = w;
                if (r.ok() && w <= 64)
                    return fail("Non-canonical extended square dimensions");
            } else {
                w = r.readBits(8) + 1;
                h = r.readBits(8) + 1;
                if (r.ok() && (w == h || (w <= 64 && h <= 64)))
                    return fail("Non-canonical extended dimensions");
            }
            break;
        }
        }
        if (!r.ok())
            return false;
        if (w < kMinSize || h < kMinSize || w > kMaxSize || h > kMaxSize)
            return fail("Image size must be 1..256 in both axes");
        width = static_cast<int32_t>(w);
        height = static_cast<int32_t>(h);
        return true;
    }

    // Compact geometry uses just enough bits for the image, and for the
    // width and height, just enough for what remains right of and below x, y.
    bool readRegionGeometry(int32_t imageWidth, int32_t imageHeight, bool compactGeometry, Bounds &out)
    {
        int xBits = compactGeometry ? geometryBits(imageWidth) : 8;
        int yBits = compactGeometry ? geometryBits(imageHeight) : 8;
        int64_t x = r.readBits(xBits);
        int64_t y = r.readBits(yBits);
        if (!r.ok())
            return false;
        if (x >= imageWidth || y >= imageHeight)
            return fail("Invalid v3 region origin");
        int widthBits = compactGeometry ? geometryBits(imageWidth - x) : xBits;
        int heightBits = compactGeometry ? geometryBits(imageHeight - y) : yBits;
        int64_t width = r.readBits(widthBits) + 1;
        int64_t height = r.readBits(heightBits) + 1;
        if (!r.ok())
            return false;
        if (x + width > imageWidth || y + height > imageHeight)
            return fail("Invalid v3 region");
        out = {static_cast<int32_t>(x), static_cast<int32_t>(y), static_cast<int32_t>(width), static_cast<int32_t>(height)};
        return true;
    }

    bool readBoundsGeometry(int32_t imageWidth, int32_t imageHeight, bool compactGeometry, Bounds &out)
    {
        return readRegionGeometry(imageWidth, imageHeight, compactGeometry, out);
    }

    // Zigzag: 0, -1, 1, -2, 2, ...
    int64_t readSignedCompactInt()
    {
        int64_t encoded = r.readCompactUint();
        return (encoded & 1) == 0 ? encoded / 2 : -((encoded + 1) / 2);
    }

    bool readDeltaRegionGeometry(const Bounds &previous, int32_t imageWidth, int32_t imageHeight, Bounds &out)
    {
        int64_t x = previous.x + readSignedCompactInt();
        int64_t y = previous.y + readSignedCompactInt();
        int64_t width = previous.width + readSignedCompactInt();
        int64_t height = previous.height + readSignedCompactInt();
        if (!r.ok())
            return false;
        if (x < 0 || y < 0 || width <= 0 || height <= 0 || x + width > imageWidth || y + height > imageHeight)
            return fail("Invalid v3 delta region");
        out = {static_cast<int32_t>(x), static_cast<int32_t>(y), static_cast<int32_t>(width), static_cast<int32_t>(height)};
        return true;
    }

    // ------------------------------------------------------------ colours

    // Dart _colorFromProfileRef with payload: true.
    bool colorFromProfileRef(int64_t colorRef, int32_t &out)
    {
        if (!r.ok())
            return false;
        int32_t entry = colorRef < 0 || colorRef > 0xffff ? kNone : entryOfRef(profile_, static_cast<uint32_t>(colorRef));
        if (entry == kNone)
            return fail("Color is not available in the profile");
        out = entry;
        return true;
    }

    bool readColorRef(int32_t &out) { return colorFromProfileRef(r.readBits(globalBits_), out); }

    bool readBackgroundRef(bool implicitWhiteBackground, int32_t &out)
    {
        if (implicitWhiteBackground) {
            out = whiteEntry(profile_);
            return r.ok();
        }
        return readColorRef(out);
    }

    // A solid background's low colour bits (up to five) are the container context.
    bool readContextualColorRef(int context, int32_t &out)
    {
        int totalBits = globalBits_;
        int lowBits = totalBits < 5 ? totalBits : 5;
        int lowMask = (1 << lowBits) - 1;
        if ((context & ~lowMask) != 0)
            return fail("Solid background color context is out of range");
        int remainingBits = totalBits - lowBits;
        int64_t colorRef = remainingBits > 0 ? (context | (r.readBits(remainingBits) << lowBits)) : context;
        return colorFromProfileRef(colorRef, out);
    }

    bool readSolidBackgroundColor(int context, bool implicitWhiteBackground, int32_t &out)
    {
        if (implicitWhiteBackground) {
            if (context != 0)
                return fail("Implicit white solid background must use zero context");
            out = whiteEntry(profile_);
            return true;
        }
        return readContextualColorRef(context, out);
    }

    // ------------------------------------------------------------ local palettes

    // Dart _readLocalPalettePrefix: sets length (> 0) or descriptor (>= 0).
    bool readLocalPalettePrefix(int64_t &length, int64_t &descriptor)
    {
        length = -1;
        descriptor = -1;
        if (paletteSize_ <= kLocalPaletteSmallLengthLimit) {
            if (r.readBits(1) != 0)
                descriptor = r.readBits(kLocalPaletteDescriptorBits);
            else
                length = r.readBits(globalBits_) + 1;
            return r.ok();
        }
        if (r.readBits(1) == 0) {
            length = r.readBits(6) + 1;
            return r.ok();
        }
        if (r.readBits(1) == 0) {
            length = r.readBits(6) + 65;
            return r.ok();
        }
        if (r.readBits(1) == 0) {
            length = r.readBits(8) + 129;
            if (!r.ok())
                return false;
            if (length > paletteSize_)
                return fail("Invalid local palette size");
            return true;
        }
        if (r.readBits(1) == 0) {
            length = r.readBits(7) + 385;
            if (!r.ok())
                return false;
            if (length > paletteSize_)
                return fail("Invalid local palette size");
            return true;
        }
        descriptor = r.readBits(kLocalPaletteDescriptorBits);
        return r.ok();
    }

    // A local palette: a flat list of colour refs, or a descriptor.
    bool readLocalPalette(Pixels &colors)
    {
        int64_t length, descriptor;
        if (!readLocalPalettePrefix(length, descriptor))
            return false;
        if (descriptor >= 0)
            return readLocalPaletteDescriptorBody(static_cast<int>(descriptor), colors);
        colors.clear();
        // A flat palette may not name an entry twice (descriptors check refs).
        std::vector<uint8_t> seen(4096, 0);
        for (int64_t i = 0; i < length; i++) {
            int32_t color;
            if (!readColorRef(color))
                return false;
            if (seen[color])
                return fail("Duplicate local color");
            seen[color] = 1;
            colors.push_back(color);
        }
        return true;
    }

    // Dart _readLocalPaletteLength (the length grammar inside descriptors).
    bool readLocalPaletteLength(int64_t &length)
    {
        if (paletteSize_ <= kLocalPaletteSmallLengthLimit) {
            length = r.readBits(globalBits_) + 1;
            return r.ok();
        }
        if (r.readBits(1) == 0) {
            length = r.readBits(6) + 1;
            return r.ok();
        }
        if (r.readBits(1) == 0) {
            length = r.readBits(6) + 65;
            return r.ok();
        }
        if (!r.ok())
            return false;
        if (paletteSize_ <= kLocalPaletteMediumLengthLimit)
            return fail("Invalid local palette length prefix");
        length = r.readBits(bitLength64(paletteSize_ - 129)) + 129;
        if (!r.ok())
            return false;
        if (length > paletteSize_)
            return fail("Invalid local palette size");
        return true;
    }

    bool readLocalPaletteDescriptorBody(int descriptor, Pixels &colors)
    {
        std::vector<int64_t> refs;
        bool read = false;
        switch (descriptor) {
        case kLocalPaletteDescriptorBitmap:
            read = readLocalPaletteBitmapDescriptor(refs);
            break;
        case kLocalPaletteDescriptorSortedDelta:
            read = readLocalPaletteSortedDeltaDescriptor(refs);
            break;
        case kLocalPaletteDescriptorRangeRuns:
            read = readLocalPaletteRangeRunsDescriptor(refs);
            break;
        case kLocalPaletteDescriptorBankBitmaps:
            read = readLocalPaletteBankDescriptor(refs);
            break;
        default:
            return fail("Unknown local palette descriptor");
        }
        if (!read)
            return false;
        if (refs.empty() || refs.size() > static_cast<size_t>(paletteSize_))
            return fail("Invalid compact local palette size");
        colors.clear();
        std::vector<uint8_t> seen(static_cast<size_t>(paletteSize_), 0);
        for (int64_t ref : refs) {
            if (ref < 0 || ref >= paletteSize_ || seen[ref])
                return fail("Invalid compact local palette");
            seen[ref] = 1;
            // Dart _globalIndexForProfileRef: the ref is within the profile.
            colors.push_back(entryOfRef(profile_, static_cast<uint32_t>(ref)));
        }
        return true;
    }

    // One bit per profile colour, in ref order.
    bool readLocalPaletteBitmapDescriptor(std::vector<int64_t> &refs)
    {
        for (int32_t ref = 0; ref < paletteSize_; ref++) {
            if (r.readBits(1) != 0)
                refs.push_back(ref);
            if (!r.ok())
                return false;
        }
        return true;
    }

    // A count, the first ref, then gaps minus one between rising refs.
    bool readLocalPaletteSortedDeltaDescriptor(std::vector<int64_t> &refs)
    {
        int64_t count;
        if (!readLocalPaletteLength(count))
            return false;
        if (count <= 0 || count > paletteSize_)
            return fail("Invalid sorted local palette size");
        refs.push_back(r.readBits(globalBits_));
        while (r.ok() && static_cast<int64_t>(refs.size()) < count)
            refs.push_back(refs.back() + r.readCompactUint() + 1);
        return r.ok();
    }

    // Runs of consecutive refs: a start and a length each.
    bool readLocalPaletteRangeRunsDescriptor(std::vector<int64_t> &refs)
    {
        int64_t runCount = r.readRangeCompactUint(paletteSize_ - 1) + 1;
        if (!r.ok())
            return false;
        if (runCount <= 0 || runCount > paletteSize_)
            return fail("Invalid local palette range count");
        int64_t previousEnd = -1;
        for (int64_t i = 0; i < runCount; i++) {
            int64_t start = r.readBits(globalBits_);
            int64_t length = r.readCompactUint() + 1;
            if (!r.ok())
                return false;
            int64_t end = start + length - 1;
            if (start <= previousEnd || end >= paletteSize_ || static_cast<int64_t>(refs.size()) + length > paletteSize_)
                return fail("Invalid local palette range");
            for (int64_t offset = 0; offset < length; offset++)
                refs.push_back(start + offset);
            previousEnd = end;
        }
        return true;
    }

    // dynamicGlobal512 only: 0 -> bank bitmaps, 1 -> ordered banked 8x64.
    bool readLocalPaletteBankDescriptor(std::vector<int64_t> &refs)
    {
        if (profile_ != Profile::DynamicGlobal512)
            return fail("Bank palette descriptor requires dynamicGlobal512");
        int64_t kind = r.readBits(1);
        if (!r.ok())
            return false;
        return kind == kLocalPaletteBankDescriptorBitmaps ? readLocalPaletteBankBitmapsDescriptor(refs)
                                                          : readLocalPaletteOrderedBanked8x64Descriptor(refs);
    }

    // A mask of the used 64-colour banks, then a 64-bit bitmap per used bank.
    bool readLocalPaletteBankBitmapsDescriptor(std::vector<int64_t> &refs)
    {
        int64_t bankMask = r.readBits(8);
        if (!r.ok())
            return false;
        if (bankMask == 0)
            return fail("Empty bank bitmap palette");
        for (int bank = 0; bank < 8; bank++) {
            if ((bankMask & (1 << bank)) == 0)
                continue;
            size_t beforeBank = refs.size();
            for (int offset = 0; offset < 64; offset++)
                if (r.readBits(1) != 0)
                    refs.push_back((bank << 6) | offset);
            if (!r.ok())
                return false;
            if (refs.size() == beforeBank)
                return fail("Bank bitmap palette contains an empty bank");
        }
        return true;
    }

    // Refs in palette order: a bank (one, or an index into a mask of banks)
    // and a 6-bit offset each.
    bool readLocalPaletteOrderedBanked8x64Descriptor(std::vector<int64_t> &refs)
    {
        int64_t count;
        if (!readLocalPaletteLength(count))
            return false;
        bool multipleBanks = r.readBits(1) != 0;
        if (!r.ok())
            return false;
        if (!multipleBanks) {
            if (count > 64)
                return fail("Single-bank palette contains too many colors");
            int64_t bank = r.readBits(3);
            for (int64_t i = 0; i < count && r.ok(); i++)
                refs.push_back((bank << 6) | r.readBits(6));
            return r.ok();
        }
        int64_t bankMask = r.readBits(8);
        if (!r.ok())
            return false;
        int bankCount = bitCount(bankMask);
        if (bankCount <= 1)
            return fail("Invalid ordered banked palette mask");
        if (count > bankCount * 64)
            return fail("Ordered banked palette contains too many colors");
        int banks[8];
        int bankListLength = 0;
        for (int bank = 0; bank < 8; bank++)
            if ((bankMask & (1 << bank)) != 0)
                banks[bankListLength++] = bank;
        int bankBits = bitLength64(bankCount - 1);
        uint32_t usedBankIndexes = 0;
        for (int64_t i = 0; i < count; i++) {
            int64_t bankIndex = r.readBits(bankBits);
            if (!r.ok())
                return false;
            if (bankIndex >= bankListLength)
                return fail("Invalid ordered banked palette bank index");
            usedBankIndexes |= 1u << bankIndex;
            refs.push_back((static_cast<int64_t>(banks[bankIndex]) << 6) | r.readBits(6));
        }
        if (!r.ok())
            return false;
        if (bitCount(usedBankIndexes) != bankCount)
            return fail("Ordered banked palette contains an unused bank");
        return true;
    }

    // Maps local palette indices to palette entries (the Dart `.map` after
    // reading indices), failing on an index past the palette.
    bool mapLocalPixels(const Pixels &palette, const Pixels &localPixels, Pixels &out, const char *message)
    {
        out.resize(localPixels.size());
        for (size_t i = 0; i < localPixels.size(); i++) {
            int32_t index = localPixels[i];
            if (index < 0 || static_cast<size_t>(index) >= palette.size())
                return fail(message);
            out[i] = palette[index];
        }
        return true;
    }

    // Dart _dynamicProfilePalette: global indices by profile colour id.
    Pixels dynamicProfilePalette() const
    {
        Pixels palette(paletteSize_);
        for (int32_t i = 0; i < paletteSize_; i++)
            palette[i] = entryOfRef(profile_, static_cast<uint32_t>(i));
        return palette;
    }

    // ------------------------------------------------------------ containers

    // A background colour, the bounds of everything else, and a block inside them.
    bool decodeBoundsBlockBody(int32_t width, int32_t height, Algorithm algorithm, Scan scan, bool compactGeometry,
                               bool implicitWhiteBackground, Pixels &pixels)
    {
        int32_t background;
        Bounds bounds;
        if (!readBackgroundRef(implicitWhiteBackground, background) ||
            !readBoundsGeometry(width, height, compactGeometry, bounds))
            return false;
        Pixels croppedLinear, cropped;
        if (!decodeBlockBody(bounds.width, bounds.height, algorithm, scan, implicitWhiteBackground, background,
                             croppedLinear))
            return false;
        fromScanOrder(croppedLinear, bounds.width, bounds.height, scan, cropped);
        pixels.assign(static_cast<size_t>(width) * height, background);
        blit(pixels, width, bounds, cropped);
        return true;
    }

    // A background colour, then up to 32 regions drawn over it in order. The
    // compact stream adds flags for a common block header (or a hybrid one,
    // where each region may override it), delta geometry, and one local
    // palette shared by all regions.
    bool decodeRegionsBody(int32_t width, int32_t height, int regionCountContext, bool compactGeometry,
                           bool implicitWhiteBackground, Pixels &pixels)
    {
        int32_t background;
        if (!readBackgroundRef(implicitWhiteBackground, background))
            return false;
        int regionCount = regionCountContext + 1;
        if (regionCount > kMaxRegions)
            return fail("Invalid v3 region count");
        bool hasCommonBlockHeader = compactGeometry && r.readBits(1) != 0;
        bool hasDeltaGeometry = compactGeometry && r.readBits(1) != 0;
        bool hasSharedLocalPalette = compactGeometry && r.readBits(1) != 0;
        bool hasHybridCommonHeader = false;
        Algorithm commonAlgorithm = Algorithm::RawGlobal;
        Scan commonScan = Scan::H;
        if (hasCommonBlockHeader) {
            int64_t commonAlgorithmId = r.readBits(5);
            hasHybridCommonHeader = commonAlgorithmId == kHybridCommonRegionAlgorithmMarker;
            if (!algorithmFromId(hasHybridCommonHeader ? r.readBits(5) : commonAlgorithmId, commonAlgorithm))
                return false;
            commonScan = canUseCompactBlockHeader(commonAlgorithm) ? Scan::H : static_cast<Scan>(r.readBits(2));
        }
        Pixels sharedLocalPalette;
        if (hasSharedLocalPalette && !readLocalPalette(sharedLocalPalette))
            return false;
        if (!r.ok())
            return false;
        pixels.assign(static_cast<size_t>(width) * height, background);
        Bounds previousBounds;
        Pixels linear, regionPixels;
        for (int i = 0; i < regionCount; i++) {
            Bounds bounds;
            bool read = hasDeltaGeometry && i > 0 ? readDeltaRegionGeometry(previousBounds, width, height, bounds)
                                                  : readRegionGeometry(width, height, compactGeometry, bounds);
            if (!read)
                return false;
            previousBounds = bounds;
            bool hasIndividualHeader = hasHybridCommonHeader ? r.readBits(1) != 0 : !hasCommonBlockHeader;
            Algorithm algorithm = commonAlgorithm;
            Scan scan = commonScan;
            if (hasIndividualHeader) {
                if (!algorithmFromId(r.readBits(5), algorithm))
                    return false;
                scan = canUseCompactBlockHeader(algorithm) ? Scan::H : static_cast<Scan>(r.readBits(2));
            }
            if (!r.ok())
                return false;
            bool decoded = !hasSharedLocalPalette
                               ? decodeBlockBody(bounds.width, bounds.height, algorithm, scan, implicitWhiteBackground,
                                                 background, linear)
                               : decodeBlockBodyWithSharedPalette(bounds.width, bounds.height, algorithm, scan,
                                                                  sharedLocalPalette, background, linear);
            if (!decoded)
                return false;
            fromScanOrder(linear, bounds.width, bounds.height, scan, regionPixels);
            blit(pixels, width, bounds, regionPixels);
        }
        return true;
    }

    // A background, a local palette, and up to 64 solid rectangles.
    bool decodeSolidRectsBody(int32_t width, int32_t height, int rectCountContext, bool implicitWhiteBackground,
                              Pixels &pixels)
    {
        int32_t background;
        Pixels palette;
        if (!readBackgroundRef(implicitWhiteBackground, background) || !readLocalPalette(palette))
            return false;
        int bits = localBits(static_cast<int64_t>(palette.size()));
        int64_t rectCount = rectCountContext + (r.readBits(1) << 5) + 1;
        if (!r.ok())
            return false;
        if (rectCount > 64)
            return fail("Invalid solid rect count");
        pixels.assign(static_cast<size_t>(width) * height, background);
        for (int64_t i = 0; i < rectCount; i++) {
            Bounds bounds;
            if (!readBoundsGeometry(width, height, true, bounds))
                return false;
            int64_t colorIndex = r.readBits(bits);
            if (!r.ok())
                return false;
            if (colorIndex >= static_cast<int64_t>(palette.size()))
                return fail("Solid rect color index out of range");
            for (int32_t row = 0; row < bounds.height; row++) {
                size_t start = static_cast<size_t>(bounds.y + row) * width + bounds.x;
                for (int32_t col = 0; col < bounds.width; col++)
                    pixels[start + col] = palette[colorIndex];
            }
        }
        return true;
    }

    // ------------------------------------------------------------ block bodies

    // Dart _decodeBlockBody: width * height palette entries in scan order.
    // inheritedBackground is the enclosing container's background, or kNone.
    bool decodeBlockBody(int32_t width, int32_t height, Algorithm algorithm, Scan scan, bool implicitWhiteBackground,
                         int32_t inheritedBackground, Pixels &result)
    {
        const int64_t count = static_cast<int64_t>(width) * height;
        result.clear();
        switch (algorithm) {
        case Algorithm::RawGlobal: {
            result.resize(count);
            for (int64_t i = 0; i < count; i++)
                if (!readColorRef(result[i]))
                    return false;
            return true;
        }
        case Algorithm::RawLocal: {
            Pixels palette;
            if (!readLocalPalette(palette))
                return false;
            int bits = localBits(static_cast<int64_t>(palette.size()));
            result.resize(count);
            for (int64_t i = 0; i < count; i++) {
                int64_t index = r.readBits(bits);
                if (!r.ok())
                    return false;
                if (index >= static_cast<int64_t>(palette.size()))
                    return fail("Local color index out of range");
                result[i] = palette[index];
            }
            return true;
        }
        case Algorithm::VarUintRle: {
            Pixels palette;
            if (!readLocalPalette(palette))
                return false;
            return readVarUintRle(palette, count, result, "Varuint RLE color index out of range");
        }
        case Algorithm::CompactRle: {
            Pixels palette;
            if (!readLocalPalette(palette))
                return false;
            return readCompactRle(palette, count, result, "Compact RLE color index out of range");
        }
        case Algorithm::LzPixels: {
            Pixels palette;
            if (!readLocalPalette(palette))
                return false;
            return readLzPixels(palette, count, result);
        }
        case Algorithm::Quadtree: {
            if (scan != Scan::H)
                return fail("Quadtree requires horizontal scan");
            Pixels palette;
            if (!readLocalPalette(palette))
                return false;
            result.assign(count, palette.front());
            return readQuadtreeNode(result, width, 0, 0, width, height, palette,
                                    localBits(static_cast<int64_t>(palette.size())));
        }
        case Algorithm::Bitplanes: {
            Pixels palette, localPixels;
            if (!readLocalPalette(palette))
                return false;
            if (!readBitplanes(count, localBits(static_cast<int64_t>(palette.size())), localPixels))
                return false;
            return mapLocalPixels(palette, localPixels, result, "Bitplane color index out of range");
        }
        case Algorithm::AdaptiveBitplanes: {
            Pixels palette;
            if (!readLocalPalette(palette))
                return false;
            return decodeAdaptiveBitplanesBody(count, palette, result);
        }
        case Algorithm::DirectBitplanes: {
            // The whole profile is the palette: grayscale levels, or a
            // dynamic profile's global indices.
            if (isGrayscaleProfile(profile_)) {
                Pixels palette(paletteSize_);
                for (int32_t i = 0; i < paletteSize_; i++)
                    palette[i] = i;
                return decodeAdaptiveBitplanesBody(count, palette, result);
            }
            if (isDynamic(profile_))
                return decodeAdaptiveBitplanesBody(count, dynamicProfilePalette(), result);
            return fail("Direct bitplanes require a grayscale or dynamic profile");
        }
        case Algorithm::RowDelta: {
            Pixels palette, localPixels;
            if (!readLocalPalette(palette))
                return false;
            int64_t size = static_cast<int64_t>(palette.size());
            if (!readRowDeltaBody(count, rowLengthForScan(scan, width, height), localBits(size), size - 1, localPixels))
                return false;
            return mapLocalPixels(palette, localPixels, result, "Row-delta color index out of range");
        }
        case Algorithm::CompactRowDelta: {
            Pixels palette, localPixels;
            if (!readLocalPalette(palette))
                return false;
            int64_t size = static_cast<int64_t>(palette.size());
            if (!readCompactRowDeltaBody(count, rowLengthForScan(scan, width, height), localBits(size), false, size - 1,
                                         localPixels))
                return false;
            return mapLocalPixels(palette, localPixels, result, "Compact row-delta color index out of range");
        }
        case Algorithm::DirectRowDelta: {
            // Grayscale values may be coded as residuals from the prediction.
            if (isGrayscaleProfile(profile_))
                return readCompactRowDeltaBody(count, rowLengthForScan(scan, width, height), globalBits_, true,
                                               paletteSize_ - 1, result);
            if (isDynamic(profile_)) {
                Pixels profilePixels;
                if (!readCompactRowDeltaBody(count, rowLengthForScan(scan, width, height), globalBits_, false,
                                             paletteSize_ - 1, profilePixels))
                    return false;
                return mapLocalPixels(dynamicProfilePalette(), profilePixels, result,
                                      "Direct row-delta value out of range");
            }
            return fail("Direct row-delta requires a grayscale or dynamic profile");
        }
        case Algorithm::VarUintSparse: {
            int32_t background = inheritedBackground;
            if (background == kNone && !readBackgroundRef(implicitWhiteBackground, background))
                return false;
            Pixels palette;
            if (!readLocalPalette(palette))
                return false;
            if (contains(palette, background))
                return fail("Varuint sparse palette contains background");
            return readVarUintSparse(palette, background, count, false, result);
        }
        case Algorithm::CompactSparse: {
            int32_t background = inheritedBackground;
            if (background == kNone && !readBackgroundRef(implicitWhiteBackground, background))
                return false;
            Pixels palette;
            if (!readLocalPalette(palette))
                return false;
            if (contains(palette, background))
                return fail("Compact sparse palette contains background");
            return readCompactSparse(palette, background, count, false, result);
        }
        case Algorithm::BiColorMask: {
            int32_t background = inheritedBackground;
            if (background == kNone && !readBackgroundRef(implicitWhiteBackground, background))
                return false;
            int32_t foreground;
            if (!readColorRef(foreground))
                return false;
            return readBiColorMask(foreground, background, count, result);
        }
        case Algorithm::RowRepeat: {
            Pixels palette, localPixels;
            if (!readLocalPalette(palette))
                return false;
            if (!readRowRepeat(count, rowLengthForScan(scan, width, height), localBits(static_cast<int64_t>(palette.size())),
                               localPixels))
                return false;
            return mapLocalPixels(palette, localPixels, result, "Row-repeat color index out of range");
        }
        }
        return fail("Unknown im4 raster algorithm");
    }

    // Dart _decodeBlockBodyWithSharedPalette: a region of a compact regions
    // stream whose local palette was given once for all regions.
    bool decodeBlockBodyWithSharedPalette(int32_t width, int32_t height, Algorithm algorithm, Scan scan,
                                          const Pixels &palette, int32_t backgroundColor, Pixels &result)
    {
        const int64_t count = static_cast<int64_t>(width) * height;
        const int bits = localBits(static_cast<int64_t>(palette.size()));
        const char *const outOfRange = "Shared palette color index out of range";
        Pixels localPixels;
        result.clear();
        switch (algorithm) {
        case Algorithm::RawLocal:
            localPixels.resize(count);
            for (int64_t i = 0; i < count; i++)
                localPixels[i] = static_cast<int32_t>(r.readBits(bits));
            if (!r.ok())
                return false;
            return mapLocalPixels(palette, localPixels, result, outOfRange);
        case Algorithm::VarUintRle:
            return readVarUintRle(palette, count, result, "Varuint RLE shared palette index out of range");
        case Algorithm::CompactRle:
            return readCompactRle(palette, count, result, "Compact RLE shared palette index out of range");
        case Algorithm::VarUintSparse:
            return readVarUintSparse(palette, backgroundColor, count, true, result);
        case Algorithm::CompactSparse:
            return readCompactSparse(palette, backgroundColor, count, true, result);
        case Algorithm::LzPixels:
            return readLzPixels(palette, count, result);
        case Algorithm::Quadtree:
            if (scan != Scan::H)
                return fail("Quadtree requires horizontal scan");
            result.assign(count, palette.front());
            return readQuadtreeNode(result, width, 0, 0, width, height, palette, bits);
        case Algorithm::Bitplanes:
            if (!readBitplanes(count, bits, localPixels))
                return false;
            return mapLocalPixels(palette, localPixels, result, outOfRange);
        case Algorithm::AdaptiveBitplanes:
            return decodeAdaptiveBitplanesBody(count, palette, result);
        case Algorithm::RowDelta:
            if (!readRowDeltaBody(count, rowLengthForScan(scan, width, height), bits,
                                  static_cast<int64_t>(palette.size()) - 1, localPixels))
                return false;
            return mapLocalPixels(palette, localPixels, result, outOfRange);
        case Algorithm::CompactRowDelta:
            if (!readCompactRowDeltaBody(count, rowLengthForScan(scan, width, height), bits, false,
                                         static_cast<int64_t>(palette.size()) - 1, localPixels))
                return false;
            return mapLocalPixels(palette, localPixels, result, outOfRange);
        case Algorithm::BiColorMask: {
            // The foreground is a palette index; the background is inherited.
            int64_t foregroundIndex = r.readBits(bits);
            if (!r.ok())
                return false;
            if (foregroundIndex >= static_cast<int64_t>(palette.size()))
                return fail("Invalid shared bi-color foreground");
            int32_t foreground = palette[foregroundIndex];
            if (foreground == backgroundColor)
                return fail("Shared bi-color foreground equals background");
            return readBiColorMask(foreground, backgroundColor, count, result);
        }
        case Algorithm::RowRepeat:
            if (!readRowRepeat(count, rowLengthForScan(scan, width, height), bits, localPixels))
                return false;
            return mapLocalPixels(palette, localPixels, result, outOfRange);
        default:
            return fail("im4 raster algorithm cannot use a shared region palette");
        }
    }

    // ------------------------------------------------------------ runs, LZ, sparse

    // Runs of a palette index and a varuint length.
    bool readVarUintRle(const Pixels &palette, int64_t count, Pixels &result, const char *indexMessage)
    {
        int bits = localBits(static_cast<int64_t>(palette.size()));
        while (static_cast<int64_t>(result.size()) < count) {
            int64_t colorIndex = r.readBits(bits);
            if (!r.ok())
                return false;
            if (colorIndex >= static_cast<int64_t>(palette.size()))
                return fail(indexMessage);
            int64_t length = r.readBitVarUint();
            if (!r.ok())
                return false;
            if (length <= 0 || static_cast<int64_t>(result.size()) + length > count)
                return fail("Invalid varuint RLE length");
            result.insert(result.end(), static_cast<size_t>(length), palette[colorIndex]);
        }
        return true;
    }

    // Runs of a palette index and a length bounded by the pixels left. As in
    // Dart, a last run read with a limit of 7 or less can overshoot the pixel
    // count (the bounded uint does not check it); the extra pixels are kept,
    // and only a top-level horizontal block returns them.
    bool readCompactRle(const Pixels &palette, int64_t count, Pixels &result, const char *indexMessage)
    {
        int bits = localBits(static_cast<int64_t>(palette.size()));
        while (static_cast<int64_t>(result.size()) < count) {
            int64_t colorIndex = r.readBits(bits);
            if (!r.ok())
                return false;
            if (colorIndex >= static_cast<int64_t>(palette.size()))
                return fail(indexMessage);
            int64_t length = r.readBoundedCompactUint(count - static_cast<int64_t>(result.size()) - 1) + 1;
            if (!r.ok())
                return false;
            result.insert(result.end(), static_cast<size_t>(length), palette[colorIndex]);
        }
        return true;
    }

    // Tokens: 1 + distance + length copies earlier pixels (overlap allowed),
    // 0 + length + palette indices are literals.
    bool readLzPixels(const Pixels &palette, int64_t count, Pixels &result)
    {
        int bits = localBits(static_cast<int64_t>(palette.size()));
        result.reserve(count);
        while (static_cast<int64_t>(result.size()) < count) {
            const int64_t produced = static_cast<int64_t>(result.size());
            bool isMatch = r.readBits(1) != 0;
            if (!r.ok())
                return false;
            if (isMatch) {
                int64_t remaining = count - produced;
                if (produced == 0 || remaining < kMinLzMatchLength)
                    return fail("Invalid LZ pixel match");
                int64_t distance = r.readRangeCompactUint(produced - 1) + 1;
                int64_t length = r.readRangeCompactUint(remaining - kMinLzMatchLength) + kMinLzMatchLength;
                if (!r.ok())
                    return false;
                if (distance > produced || produced + length > count)
                    return fail("Invalid LZ pixel match");
                for (int64_t i = 0; i < length; i++)
                    result.push_back(result[result.size() - distance]);
            } else {
                int64_t length = r.readRangeCompactUint(count - produced - 1) + 1;
                if (!r.ok())
                    return false;
                if (produced + length > count)
                    return fail("Invalid LZ pixel literal length");
                for (int64_t i = 0; i < length; i++) {
                    int64_t colorIndex = r.readBits(bits);
                    if (!r.ok())
                        return false;
                    if (colorIndex >= static_cast<int64_t>(palette.size()))
                        return fail("LZ pixel color index out of range");
                    result.push_back(palette[colorIndex]);
                }
            }
        }
        return true;
    }

    // Segments over a background: a count, then skip, index, length each.
    // With a shared region palette, a segment may not use the background.
    bool readVarUintSparse(const Pixels &palette, int32_t background, int64_t count, bool shared, Pixels &result)
    {
        int bits = localBits(static_cast<int64_t>(palette.size()));
        int64_t segmentCount = r.readBitVarUint();
        if (!r.ok())
            return false;
        if (segmentCount <= 0 || segmentCount > count)
            return fail("Invalid varuint sparse segment count");
        result.assign(count, background);
        int64_t pos = 0;
        for (int64_t i = 0; i < segmentCount; i++) {
            int64_t skip = r.readBitVarUint();
            if (!r.ok())
                return false;
            if (skip > count - pos)
                return fail("Invalid varuint sparse skip");
            pos += skip;
            if (pos >= count)
                return fail("Invalid varuint sparse segment start");
            int64_t colorIndex = r.readBits(bits);
            if (!r.ok())
                return false;
            if (colorIndex >= static_cast<int64_t>(palette.size()) || (shared && palette[colorIndex] == background))
                return fail("Invalid varuint sparse color");
            int64_t length = r.readBitVarUint();
            if (!r.ok())
                return false;
            if (length <= 0 || pos + length > count)
                return fail("Invalid varuint sparse segment length");
            for (int64_t j = 0; j < length; j++)
                result[pos + j] = palette[colorIndex];
            pos += length;
        }
        return true;
    }

    // As readVarUintSparse, with bounded compact integers.
    bool readCompactSparse(const Pixels &palette, int32_t background, int64_t count, bool shared, Pixels &result)
    {
        int bits = localBits(static_cast<int64_t>(palette.size()));
        int64_t segmentCount = r.readBoundedCompactUint(count - 1) + 1;
        if (!r.ok())
            return false;
        result.assign(count, background);
        int64_t pos = 0;
        for (int64_t i = 0; i < segmentCount; i++) {
            if (pos >= count)
                return fail("Invalid compact sparse segment count");
            pos += r.readBoundedCompactUint(count - pos - 1);
            int64_t colorIndex = r.readBits(bits);
            if (!r.ok())
                return false;
            if (colorIndex >= static_cast<int64_t>(palette.size()))
                return fail("Compact sparse color index out of range");
            if (shared && palette[colorIndex] == background)
                return fail("Shared compact sparse segment uses background");
            int64_t length = r.readBoundedCompactUint(count - pos - 1) + 1;
            if (!r.ok())
                return false;
            // A limit of 7 or less is read as plain bits without a range
            // check, so a segment can run past the pixels: a RangeError in Dart.
            if (pos + length > count)
                return fail("Compact sparse segment exceeds pixel count");
            for (int64_t j = 0; j < length; j++)
                result[pos + j] = palette[colorIndex];
            pos += length;
        }
        return true;
    }

    bool readBiColorMask(int32_t foreground, int32_t background, int64_t count, Pixels &result)
    {
        result.resize(count);
        for (int64_t i = 0; i < count; i++)
            result[i] = r.readBits(1) != 0 ? foreground : background;
        return r.ok();
    }

    // ------------------------------------------------------------ quadtree

    // Dart _readQuadtreeNode: 1 + index fills the node, 0 splits it in two
    // (a one-pixel-wide or -tall node) or four. The recursion depth is at
    // most about 2 * log2(256), whatever the image.
    bool readQuadtreeNode(Pixels &pixels, int32_t stride, int32_t x, int32_t y, int32_t width, int32_t height,
                          const Pixels &palette, int bits)
    {
        bool isSolid = r.readBits(1) != 0;
        if (!r.ok())
            return false;
        if (isSolid) {
            int64_t colorIndex = r.readBits(bits);
            if (!r.ok())
                return false;
            if (colorIndex >= static_cast<int64_t>(palette.size()))
                return fail("Quadtree color index out of range");
            for (int32_t dy = 0; dy < height; dy++) {
                size_t rowStart = static_cast<size_t>(y + dy) * stride + x;
                for (int32_t dx = 0; dx < width; dx++)
                    pixels[rowStart + dx] = palette[colorIndex];
            }
            return true;
        }
        if (width == 1 && height == 1)
            return fail("Quadtree splits a single pixel");
        if (width == 1) {
            int32_t topHeight = height / 2;
            return readQuadtreeNode(pixels, stride, x, y, width, topHeight, palette, bits) &&
                   readQuadtreeNode(pixels, stride, x, y + topHeight, width, height - topHeight, palette, bits);
        }
        if (height == 1) {
            int32_t leftWidth = width / 2;
            return readQuadtreeNode(pixels, stride, x, y, leftWidth, height, palette, bits) &&
                   readQuadtreeNode(pixels, stride, x + leftWidth, y, width - leftWidth, height, palette, bits);
        }
        int32_t leftWidth = width / 2;
        int32_t topHeight = height / 2;
        return readQuadtreeNode(pixels, stride, x, y, leftWidth, topHeight, palette, bits) &&
               readQuadtreeNode(pixels, stride, x + leftWidth, y, width - leftWidth, topHeight, palette, bits) &&
               readQuadtreeNode(pixels, stride, x, y + topHeight, leftWidth, height - topHeight, palette, bits) &&
               readQuadtreeNode(pixels, stride, x + leftWidth, y + topHeight, width - leftWidth, height - topHeight,
                                palette, bits);
    }

    // ------------------------------------------------------------ bitplanes

    // The plain bitplanes body: per plane, 0 + raw bits, or 1 + a starting
    // bit + alternating run lengths. localPixels gets local palette indices.
    bool readBitplanes(int64_t count, int bits, Pixels &localPixels)
    {
        localPixels.assign(count, 0);
        for (int bit = 0; bit < bits; bit++) {
            bool isRle = r.readBits(1) != 0;
            if (!r.ok())
                return false;
            if (!isRle) {
                for (int64_t i = 0; i < count; i++)
                    localPixels[i] |= static_cast<int32_t>(r.readBits(1) << bit);
                if (!r.ok())
                    return false;
                continue;
            }
            int64_t value = r.readBits(1);
            int64_t position = 0;
            while (position < count) {
                int64_t length = r.readRangeCompactUint(count - position - 1) + 1;
                if (!r.ok())
                    return false;
                if (position + length > count)
                    return fail("Bitplane RLE exceeds pixel count");
                if (value != 0)
                    for (int64_t i = 0; i < length; i++)
                        localPixels[position + i] |= 1 << bit;
                position += length;
                value ^= 1;
            }
        }
        return true;
    }

    bool decodeAdaptiveBitplanesBody(int64_t pixelCount, const Pixels &palette, Pixels &result)
    {
        int bits = localBits(static_cast<int64_t>(palette.size()));
        Pixels localPixels(pixelCount, 0);
        for (int bit = 0; bit < bits; bit++) {
            // Plane modes: 0 raw, 10 runs, 110 short runs, 111 + 2 bits:
            // all zero, all one, sparse ones, sparse zeros.
            if (r.readBits(1) == 0) {
                for (int64_t i = 0; i < pixelCount; i++)
                    localPixels[i] |= static_cast<int32_t>(r.readBits(1) << bit);
                if (!r.ok())
                    return false;
                continue;
            }
            if (r.readBits(1) == 0) {
                if (!readAdaptiveBitplaneRuns(localPixels, bit, pixelCount, false))
                    return false;
                continue;
            }
            if (r.readBits(1) == 0) {
                if (!readAdaptiveBitplaneRuns(localPixels, bit, pixelCount, true))
                    return false;
                continue;
            }
            int64_t mode = r.readBits(2);
            if (!r.ok())
                return false;
            switch (mode) {
            case 0:
                break;
            case 1:
                for (int64_t i = 0; i < pixelCount; i++)
                    localPixels[i] |= 1 << bit;
                break;
            case 2:
                if (!readSparseBitplane(localPixels, bit, pixelCount, 1))
                    return false;
                break;
            default:
                for (int64_t i = 0; i < pixelCount; i++)
                    localPixels[i] |= 1 << bit;
                if (!readSparseBitplane(localPixels, bit, pixelCount, 0))
                    return false;
                break;
            }
        }
        if (!r.ok())
            return false;
        return mapLocalPixels(palette, localPixels, result, "Adaptive bitplane color index out of range");
    }

    bool readAdaptiveBitplaneRuns(Pixels &pixels, int bit, int64_t pixelCount, bool shortLengths)
    {
        int64_t value = r.readBits(1);
        int64_t position = 0;
        while (position < pixelCount) {
            int64_t length = shortLengths ? readShortBitplaneRunLength(pixelCount - position)
                                          : r.readRangeCompactUint(pixelCount - position - 1) + 1;
            if (!r.ok())
                return false;
            if (length <= 0 || position + length > pixelCount)
                return fail("Adaptive bitplane RLE exceeds pixel count");
            if (value != 0)
                for (int64_t i = 0; i < length; i++)
                    pixels[position + i] |= 1 << bit;
            position += length;
            value ^= 1;
        }
        return true;
    }

    // The positions of the minority bit: a count, then gaps bounded so the
    // remaining positions still fit.
    bool readSparseBitplane(Pixels &pixels, int bit, int64_t pixelCount, int minorityBit)
    {
        int64_t count = r.readRangeCompactUint(pixelCount - 1) + 1;
        if (!r.ok())
            return false;
        if (count > pixelCount)
            return fail("Sparse bitplane count exceeds pixel count");
        int64_t previous = -1;
        for (int64_t i = 0; i < count; i++) {
            int64_t remainingPositions = count - i - 1;
            int64_t maxGap = pixelCount - previous - remainingPositions - 2;
            int64_t gap = r.readRangeCompactUint(maxGap);
            if (!r.ok())
                return false;
            int64_t position = previous + gap + 1;
            if (position <= previous || position >= pixelCount)
                return fail("Sparse bitplane position out of range");
            if (minorityBit == 0)
                pixels[position] &= ~(1 << bit);
            else
                pixels[position] |= 1 << bit;
            previous = position;
        }
        return true;
    }

    // Short run lengths: 0 -> 1, 10 -> 2, 110 -> 3, 111 + range uint -> 4+.
    int64_t readShortBitplaneRunLength(int64_t remainingLength)
    {
        if (remainingLength <= 0) {
            fail("Invalid remaining bitplane run length");
            return 0;
        }
        if (r.readBits(1) == 0)
            return 1;
        if (remainingLength < 2) {
            fail("Bitplane run exceeds remaining pixels");
            return 0;
        }
        if (r.readBits(1) == 0)
            return 2;
        if (remainingLength < 3) {
            fail("Bitplane run exceeds remaining pixels");
            return 0;
        }
        if (r.readBits(1) == 0)
            return 3;
        if (remainingLength < 4) {
            fail("Bitplane run exceeds remaining pixels");
            return 0;
        }
        return r.readRangeCompactUint(remainingLength - 4) + 4;
    }

    // ------------------------------------------------------------ row delta

    // The value a row predicts at x from the row above: the same column, or
    // the one left or right of it (wrapping). A virtual row 0 predicts 0.
    static int32_t compactRowDeltaPredictedValue(const Pixels &values, int64_t rowLength, int64_t row, int64_t x,
                                                 int predictor, bool useVirtualBaseRow)
    {
        if (row == 0 && useVirtualBaseRow)
            return 0;
        int64_t previousStart = (row - 1) * rowLength;
        switch (predictor) {
        case kRowDeltaPredictorLeft:
            return values[previousStart + (x == 0 ? rowLength - 1 : x - 1)];
        case kRowDeltaPredictorRight:
            return values[previousStart + (x + 1 == rowLength ? 0 : x + 1)];
        default:
            return values[previousStart + x];
        }
    }

    static void copyCompactRowDeltaPredictedRow(Pixels &values, int64_t rowStart, int64_t rowLength, int64_t row,
                                                int predictor, bool useVirtualBaseRow)
    {
        for (int64_t x = 0; x < rowLength; x++)
            values[rowStart + x] = compactRowDeltaPredictedValue(values, rowLength, row, x, predictor, useVirtualBaseRow);
    }

    // 0 -> same, 10 -> left, 11 -> right.
    int readCompactRowDeltaPredictor()
    {
        if (r.readBits(1) == 0)
            return kRowDeltaPredictorSame;
        return r.readBits(1) == 0 ? kRowDeltaPredictorLeft : kRowDeltaPredictorRight;
    }

    bool readRowDeltaPredictor(int64_t row, bool useVirtualBaseRow, bool allowShiftPredictors, int &predictor)
    {
        predictor = kRowDeltaPredictorSame;
        if (!allowShiftPredictors)
            return true;
        predictor = readCompactRowDeltaPredictor();
        if (!r.ok())
            return false;
        if (row == 0 && useVirtualBaseRow && predictor != kRowDeltaPredictorSame)
            return fail("Shifted row-delta predictor cannot use virtual row");
        return true;
    }

    bool readRowDeltaValue(int valueBits, int64_t maxValue, int32_t &out)
    {
        int64_t value = r.readBits(valueBits);
        if (!r.ok())
            return false;
        if (value > maxValue)
            return fail("Row-delta value out of range");
        out = static_cast<int32_t>(value);
        return true;
    }

    // A bit per column marks changed pixels; their values follow (one shared
    // value with sameScalar).
    bool readRowDeltaMask(Pixels &result, int64_t rowStart, int64_t rowLength, int valueBits, int64_t maxValue,
                          bool sameScalar)
    {
        std::vector<int32_t> positions;
        for (int64_t x = 0; x < rowLength; x++)
            if (r.readBits(1) != 0)
                positions.push_back(static_cast<int32_t>(x));
        if (!r.ok())
            return false;
        if (positions.empty())
            return fail("Empty row-delta mask");
        if (sameScalar) {
            int32_t value;
            if (!readRowDeltaValue(valueBits, maxValue, value))
                return false;
            for (int32_t x : positions)
                result[rowStart + x] = value;
            return true;
        }
        for (int32_t x : positions)
            if (!readRowDeltaValue(valueBits, maxValue, result[rowStart + x]))
                return false;
        return true;
    }

    bool readRowDeltaSegments(Pixels &result, int64_t rowStart, int64_t rowLength, int valueBits, int64_t maxValue)
    {
        int positionBits = bitLength64(rowLength - 1);
        int64_t segmentCount = r.readBits(positionBits) + 1;
        int64_t previousEnd = -1;
        for (int64_t i = 0; i < segmentCount; i++) {
            int64_t start = r.readBits(positionBits);
            int64_t length = r.readBits(positionBits) + 1;
            if (!r.ok())
                return false;
            if (start <= previousEnd || start + length > rowLength)
                return fail("Invalid row-delta segment");
            for (int64_t x = start; x < start + length; x++)
                if (!readRowDeltaValue(valueBits, maxValue, result[rowStart + x]))
                    return false;
            previousEnd = start + length - 1;
        }
        return true;
    }

    // Dart _readRowDeltaBody: a first row (or a virtual row of zeros), then a
    // 2-bit op per row: raw, repeat, indexed changes, or an extended op (mask,
    // segments, same-value mask, repeat run).
    bool readRowDeltaBody(int64_t count, int64_t rowLength, int valueBits, int64_t maxValue, Pixels &result)
    {
        if (rowLength <= 0 || count % rowLength != 0)
            return fail("Invalid row-delta geometry");
        result.clear();
        if (count == 0)
            return true;
        bool useVirtualBaseRow = r.readBits(1) != 0;
        bool allowShiftPredictors = r.readBits(1) != 0;
        if (!r.ok())
            return false;
        result.assign(count, 0);
        if (!useVirtualBaseRow)
            for (int64_t x = 0; x < rowLength; x++)
                if (!readRowDeltaValue(valueBits, maxValue, result[x]))
                    return false;

        const int64_t rowCount = count / rowLength;
        int64_t row = useVirtualBaseRow ? 0 : 1;
        while (row < rowCount) {
            const int64_t rowStart = row * rowLength;
            int64_t op = r.readBits(kRowDeltaOpBits);
            if (!r.ok())
                return false;
            if (op == kRowDeltaOpRaw) {
                for (int64_t x = 0; x < rowLength; x++)
                    if (!readRowDeltaValue(valueBits, maxValue, result[rowStart + x]))
                        return false;
                row++;
                continue;
            }
            if (op == kRowDeltaOpRepeat) {
                copyCompactRowDeltaPredictedRow(result, rowStart, rowLength, row, kRowDeltaPredictorSame, useVirtualBaseRow);
                row++;
                continue;
            }
            if (op == kRowDeltaOpIndexed) {
                int predictor;
                if (!readRowDeltaPredictor(row, useVirtualBaseRow, allowShiftPredictors, predictor))
                    return false;
                copyCompactRowDeltaPredictedRow(result, rowStart, rowLength, row, predictor, useVirtualBaseRow);
                int64_t changeCount = r.readBits(bitLength64(rowLength));
                if (!r.ok())
                    return false;
                if (changeCount > rowLength)
                    return fail("Row-delta change count exceeds row length");
                int positionBits = bitLength64(rowLength - 1);
                int64_t previousX = -1;
                for (int64_t i = 0; i < changeCount; i++) {
                    int64_t x = r.readBits(positionBits);
                    if (!r.ok())
                        return false;
                    if (x >= rowLength || x <= previousX)
                        return fail("Invalid row-delta change position");
                    if (!readRowDeltaValue(valueBits, maxValue, result[rowStart + x]))
                        return false;
                    previousX = x;
                }
                row++;
                continue;
            }
            if (op != kRowDeltaOpExtended)
                return fail("Unknown row-delta row op");

            int64_t extendedOp = r.readBits(kRowDeltaExtendedBits);
            if (!r.ok())
                return false;
            if (extendedOp == kRowDeltaExtendedRepeatRun) {
                if (row + 2 > rowCount)
                    return fail("Invalid row-delta repeat run");
                int64_t repeatCount = r.readRangeCompactUint(rowCount - row - 2) + 2;
                if (!r.ok())
                    return false;
                for (int64_t repeat = 0; repeat < repeatCount; repeat++) {
                    int64_t repeatRow = row + repeat;
                    copyCompactRowDeltaPredictedRow(result, repeatRow * rowLength, rowLength, repeatRow,
                                                    kRowDeltaPredictorSame, useVirtualBaseRow);
                }
                row += repeatCount;
                continue;
            }

            int predictor;
            if (!readRowDeltaPredictor(row, useVirtualBaseRow, allowShiftPredictors, predictor))
                return false;
            copyCompactRowDeltaPredictedRow(result, rowStart, rowLength, row, predictor, useVirtualBaseRow);
            bool read = false;
            switch (extendedOp) {
            case kRowDeltaExtendedMask:
                read = readRowDeltaMask(result, rowStart, rowLength, valueBits, maxValue, false);
                break;
            case kRowDeltaExtendedSegments:
                read = readRowDeltaSegments(result, rowStart, rowLength, valueBits, maxValue);
                break;
            case kRowDeltaExtendedSameScalarMask:
                read = readRowDeltaMask(result, rowStart, rowLength, valueBits, maxValue, true);
                break;
            default:
                return fail("Unknown row-delta extended op");
            }
            if (!read)
                return false;
            row++;
        }
        return true;
    }

    // Dart _grayscaleDeltaFromCode: 1 -> +1, 2 -> -1, 3 -> +2, 4 -> -2, ...
    bool grayscaleDeltaFromCode(int64_t code, int64_t &delta)
    {
        if (code <= 0)
            return fail("Invalid grayscale delta");
        delta = (code & 1) != 0 ? (code + 1) / 2 : -(code / 2);
        return true;
    }

    // A changed value: plain bits, or (direct grayscale with residuals) the
    // prediction plus a zigzag delta.
    bool readCompactRowDeltaValue(const Pixels &values, int64_t rowLength, int64_t row, int64_t x, int valueBits,
                                  int predictor, bool useVirtualBaseRow, bool useResidual, int64_t maxValue,
                                  int32_t &out)
    {
        int64_t value;
        if (useResidual) {
            int64_t predicted = compactRowDeltaPredictedValue(values, rowLength, row, x, predictor, useVirtualBaseRow);
            int64_t code = r.readCompactUint() + 1;
            int64_t delta;
            if (!r.ok() || !grayscaleDeltaFromCode(code, delta))
                return false;
            value = predicted + delta;
        } else {
            value = r.readBits(valueBits);
            if (!r.ok())
                return false;
        }
        if (value < 0 || value > maxValue)
            return fail("Compact row-delta value out of range");
        out = static_cast<int32_t>(value);
        return true;
    }

    bool readCompactChangePositions(int64_t count, int64_t rowLength, std::vector<int32_t> &positions)
    {
        positions.clear();
        int64_t previousX = -1;
        for (int64_t i = 0; i < count; i++) {
            int64_t remainingPositions = count - i - 1;
            int64_t maxGap = rowLength - previousX - remainingPositions - 2;
            int64_t x = previousX + 1 + r.readRangeCompactUint(maxGap);
            if (!r.ok())
                return false;
            if (x >= rowLength)
                return fail("Compact row-delta position out of range");
            positions.push_back(static_cast<int32_t>(x));
            previousX = x;
        }
        return true;
    }

    // Dart _readCompactRowDeltaBody: a first row (or a virtual row of zeros),
    // then a 3-bit op per row: repeat, raw, indexed, same scalar, segments,
    // trimmed mask, repeat run, predicted. Changed values are written in
    // place over the predicted row.
    bool readCompactRowDeltaBody(int64_t count, int64_t rowLength, int valueBits, bool directGrayscale, int64_t maxValue,
                                 Pixels &result)
    {
        if (rowLength <= 0 || count % rowLength != 0)
            return fail("Invalid compact row-delta geometry");
        bool useVirtualBaseRow = r.readBits(1) != 0;
        if (!r.ok())
            return false;
        result.assign(count, 0);
        if (!useVirtualBaseRow) {
            for (int64_t x = 0; x < rowLength; x++) {
                int64_t value = r.readBits(valueBits);
                if (!r.ok())
                    return false;
                if (value > maxValue)
                    return fail("Compact row-delta first row value out of range");
                result[x] = static_cast<int32_t>(value);
            }
        }

        const int64_t rowCount = count / rowLength;
        int64_t row = useVirtualBaseRow ? 0 : 1;
        std::vector<int32_t> positions;
        while (row < rowCount) {
            const int64_t rowStart = row * rowLength;
            int64_t op = r.readBits(kCompactRowDeltaOpBits);
            if (!r.ok())
                return false;
            if (op == kCompactRowDeltaOpRepeat || op == kCompactRowDeltaOpRepeatRun) {
                int64_t repeatCount =
                    op == kCompactRowDeltaOpRepeat ? 1 : r.readRangeCompactUint(rowCount - row - 2) + 2;
                if (!r.ok())
                    return false;
                if (row + repeatCount > rowCount)
                    return fail("Compact row-delta repeat exceeds row count");
                for (int64_t repeat = 0; repeat < repeatCount; repeat++) {
                    int64_t repeatRow = row + repeat;
                    copyCompactRowDeltaPredictedRow(result, repeatRow * rowLength, rowLength, repeatRow,
                                                    kRowDeltaPredictorSame, useVirtualBaseRow);
                }
                row += repeatCount;
                continue;
            }
            if (op == kCompactRowDeltaOpRaw) {
                for (int64_t x = 0; x < rowLength; x++) {
                    int64_t value = r.readBits(valueBits);
                    if (!r.ok())
                        return false;
                    if (value > maxValue)
                        return fail("Compact row-delta raw value out of range");
                    result[rowStart + x] = static_cast<int32_t>(value);
                }
                row++;
                continue;
            }

            int predictor = readCompactRowDeltaPredictor();
            if (!r.ok())
                return false;
            if (row == 0 && useVirtualBaseRow && predictor != kRowDeltaPredictorSame)
                return fail("Shifted compact predictor cannot use virtual row");
            copyCompactRowDeltaPredictedRow(result, rowStart, rowLength, row, predictor, useVirtualBaseRow);
            if (op == kCompactRowDeltaOpPredicted) {
                row++;
                continue;
            }

            bool useResidual = directGrayscale && r.readBits(1) != 0;
            if (!r.ok())
                return false;
            if (op == kCompactRowDeltaOpIndexed || op == kCompactRowDeltaOpSameScalar) {
                int64_t changeCount = r.readRangeCompactUint(rowLength - 1) + 1;
                if (!r.ok())
                    return false;
                if (changeCount > rowLength)
                    return fail("Compact row-delta change count exceeds row length");
                if (!readCompactChangePositions(changeCount, rowLength, positions))
                    return false;
                if (op == kCompactRowDeltaOpSameScalar) {
                    int32_t value;
                    if (!readCompactRowDeltaValue(result, rowLength, row, positions.front(), valueBits, predictor,
                                                  useVirtualBaseRow, useResidual, maxValue, value))
                        return false;
                    for (int32_t x : positions)
                        result[rowStart + x] = value;
                } else {
                    for (int32_t x : positions) {
                        int32_t value;
                        if (!readCompactRowDeltaValue(result, rowLength, row, x, valueBits, predictor, useVirtualBaseRow,
                                                      useResidual, maxValue, value))
                            return false;
                        result[rowStart + x] = value;
                    }
                }
                row++;
                continue;
            }

            // Segments or a trimmed mask: all positions first, then their values.
            positions.clear();
            if (op == kCompactRowDeltaOpSegments) {
                int64_t segmentCount = r.readRangeCompactUint(rowLength - 1) + 1;
                if (!r.ok())
                    return false;
                if (segmentCount > rowLength)
                    return fail("Compact row-delta segment count exceeds row length");
                int64_t previousEnd = 0;
                for (int64_t i = 0; i < segmentCount; i++) {
                    int64_t remainingSegments = segmentCount - i - 1;
                    int64_t maxGap = rowLength - previousEnd - remainingSegments - 1;
                    int64_t gap = r.readRangeCompactUint(maxGap);
                    if (!r.ok())
                        return false;
                    int64_t start = previousEnd + gap;
                    int64_t maxLength = rowLength - start - remainingSegments;
                    int64_t length = r.readRangeCompactUint(maxLength - 1) + 1;
                    if (!r.ok())
                        return false;
                    if (start < previousEnd || start + length > rowLength)
                        return fail("Invalid compact row-delta segment");
                    for (int64_t x = start; x < start + length; x++)
                        positions.push_back(static_cast<int32_t>(x));
                    previousEnd = start + length;
                }
            } else if (op == kCompactRowDeltaOpTrimmedMask) {
                int64_t start = r.readRangeCompactUint(rowLength - 1);
                if (!r.ok())
                    return false;
                int64_t span = r.readRangeCompactUint(rowLength - start - 1) + 1;
                if (!r.ok())
                    return false;
                if (start + span > rowLength)
                    return fail("Invalid compact row-delta mask bounds");
                for (int64_t offset = 0; offset < span; offset++)
                    if (r.readBits(1) != 0)
                        positions.push_back(static_cast<int32_t>(start + offset));
                if (!r.ok())
                    return false;
                if (positions.empty())
                    return fail("Empty compact row-delta mask");
            } else {
                return fail("Unsupported compact row-delta op");
            }
            for (int32_t x : positions) {
                int32_t value;
                if (!readCompactRowDeltaValue(result, rowLength, row, x, valueBits, predictor, useVirtualBaseRow,
                                              useResidual, maxValue, value))
                    return false;
                result[rowStart + x] = value;
            }
            row++;
        }
        return true;
    }

    // ------------------------------------------------------------ row repeat

    // A first row of indices, then per row: 1 repeats the row above, 0 is
    // followed by a raw row.
    bool readRowRepeat(int64_t count, int64_t rowLength, int bits, Pixels &result)
    {
        if (rowLength <= 0 || count % rowLength != 0)
            return fail("Invalid row-repeat geometry");
        result.assign(count, 0);
        for (int64_t x = 0; x < rowLength; x++)
            result[x] = static_cast<int32_t>(r.readBits(bits));
        const int64_t rows = count / rowLength;
        for (int64_t row = 1; row < rows && r.ok(); row++) {
            int64_t rowStart = row * rowLength;
            int64_t previousStart = rowStart - rowLength;
            if (r.readBits(1) != 0) {
                for (int64_t x = 0; x < rowLength; x++)
                    result[rowStart + x] = result[previousStart + x];
            } else {
                for (int64_t x = 0; x < rowLength; x++)
                    result[rowStart + x] = static_cast<int32_t>(r.readBits(bits));
            }
        }
        return r.ok();
    }
};

// Dart _decodeBody: dimensions, a container byte (3-bit container, 5-bit
// context), an optional transparent colour, the container body, padding.
bool Decoder::decodeBody(uint8_t header, RasterImage &out)
{
    const Scan scan = static_cast<Scan>((header & kScanMask) >> kScanShift);
    const bool hasTransparentColor = (header & kTransparentFlag) != 0;
    const bool implicitWhiteBackground = (header & kImplicitWhiteBackgroundFlag) != 0;

    int32_t width, height;
    if (!readDimensions(width, height))
        return false;
    int64_t containerByte = r.readBits(8);
    if (!r.ok())
        return false;
    // Three bits name one of the eight containers, so every id is valid.
    const Container container = static_cast<Container>(containerByte >> kContainerContextContainerShift);
    const int containerContext = static_cast<int>(containerByte & kContainerContextMask);
    Algorithm algorithm;
    if (!topLevelAlgorithm(container, containerContext, algorithm))
        return false;
    if (container == Container::Block && canUseCompactBlockHeader(algorithm))
        return fail("Scan-independent v3 block must use compactBlock");
    if (container == Container::CompactBlock && !canUseCompactBlockHeader(algorithm))
        return fail("compactBlock cannot be used with scan-dependent algorithms");
    if (!validateTopLevelScan(container, algorithm, scan) ||
        !validateImplicitWhiteBackground(container, algorithm, implicitWhiteBackground))
        return false;
    int32_t transparentColor = kNone;
    if (hasTransparentColor && !readColorRef(transparentColor))
        return false;

    Pixels pixels, linear;
    bool decoded = false;
    switch (container) {
    case Container::Block:
        decoded = decodeBlockBody(width, height, algorithm, scan, implicitWhiteBackground, kNone, linear);
        if (decoded)
            fromScanOrder(linear, width, height, scan, pixels);
        break;
    case Container::CompactBlock:
        decoded = decodeBlockBody(width, height, algorithm, Scan::H, implicitWhiteBackground, kNone, pixels);
        break;
    case Container::BoundsBlock:
    case Container::CompactBoundsBlock:
        decoded = decodeBoundsBlockBody(width, height, algorithm, scan, container == Container::CompactBoundsBlock,
                                        implicitWhiteBackground, pixels);
        break;
    case Container::Regions:
    case Container::CompactRegionsStream:
        decoded = decodeRegionsBody(width, height, containerContext, container == Container::CompactRegionsStream,
                                    implicitWhiteBackground, pixels);
        break;
    case Container::SolidBackground: {
        int32_t color;
        decoded = readSolidBackgroundColor(containerContext, implicitWhiteBackground, color);
        if (decoded)
            pixels.assign(static_cast<size_t>(width) * height, color);
        break;
    }
    case Container::SolidRects:
        decoded = decodeSolidRectsBody(width, height, containerContext, implicitWhiteBackground, pixels);
        break;
    }
    if (!decoded || !r.finish())
        return false;

    out.width = width;
    out.height = height;
    out.pixels.assign(pixels.begin(), pixels.end());
    out.transparent = transparentColor;
    return true;
}

} // namespace

bool decodeRasterBody(const uint8_t *body, size_t length, Profile profile, RasterImage &out, ErrorSink &errors)
{
    out = RasterImage();
    if (static_cast<int>(profile) >= kProfileCount)
        return errors.invalid("Unknown im4 raster profile");
    // The header byte, then at least two payload bytes.
    if (body == nullptr || length < 3)
        return errors.invalid("im4 raster payload too short");
    V3BitReader reader(body, length, 1, errors);
    Decoder decoder(reader, profile);
    if (!decoder.decodeBody(body[0], out)) {
        out = RasterImage();
        if (errors.ok()) // every failure path records an error; this is a safety net
            errors.invalid("Invalid im4 raster payload");
        return false;
    }
    return true;
}

} // namespace detail
} // namespace im4
