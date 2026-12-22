// The raster body's bit reader (internal), a port of the Dart _V3BitReader in
// raster_codec.dart: bits least significant first within each byte, values
// assembled least significant bit first. Unlike the document's BitReader, its
// varuints have no canonical-form checks, its compact uint takes the varuint
// as is, and finish() rejects any byte after the last partial one.
//
// There are no exceptions: the first error is kept in the ErrorSink and later
// reads return 0, so callers check ok() before acting on what they read.
#pragma once

#include "bit_reader.h"
#include <cstddef>
#include <cstdint>

namespace im4
{
namespace detail
{

// Dart's int.bitLength for a non-negative value.
inline int bitLength64(int64_t value)
{
    int n = 0;
    for (uint64_t v = static_cast<uint64_t>(value); v != 0; v >>= 1)
        n++;
    return n;
}

class V3BitReader
{
  public:
    V3BitReader(const uint8_t *bytes, size_t length, size_t byteIndex, ErrorSink &errors)
        : bytes_(bytes), length_(length), byteIndex_(byteIndex), errors_(errors)
    {
    }

    bool ok() const { return errors_.ok(); }
    bool fail(const char *message) { return errors_.invalid(message); }

    int64_t readBits(int bits)
    {
        if (!ok())
            return 0;
        if (bits < 0 || bits > 32) {
            fail("Invalid bit length");
            return 0;
        }
        uint64_t result = 0;
        int shift = 0;
        int remaining = bits;
        while (remaining > 0) {
            if (byteIndex_ >= length_) {
                fail("Unexpected end of bits");
                return 0;
            }
            int available = 8 - bitOffset_;
            int take = available < remaining ? available : remaining;
            uint32_t mask = (1u << take) - 1;
            result |= static_cast<uint64_t>((bytes_[byteIndex_] >> bitOffset_) & mask) << shift;
            bitOffset_ += take;
            if (bitOffset_ == 8) {
                byteIndex_++;
                bitOffset_ = 0;
            }
            shift += take;
            remaining -= take;
        }
        return static_cast<int64_t>(result);
    }

    // Up to five 7-bit groups, low group first; no canonical-form check.
    int64_t readBitVarUint()
    {
        int64_t result = 0;
        int shift = 0;
        for (int i = 0; i < 5; i++) {
            int64_t byte = readBits(8);
            if (!ok())
                return 0;
            result |= (byte & 0x7f) << shift;
            if ((byte & 0x80) == 0)
                return result;
            shift += 7;
        }
        fail("Varuint is too long");
        return 0;
    }

    // A value in 0..maxValue: plain bits when maxValue <= 7, else a compact uint.
    int64_t readRangeCompactUint(int64_t maxValue)
    {
        if (!ok())
            return 0;
        if (maxValue < 0) {
            fail("Invalid range compact uint limit");
            return 0;
        }
        int64_t value = maxValue <= 7 ? readBits(bitLength64(maxValue)) : readCompactUint();
        if (!ok())
            return 0;
        if (value > maxValue) {
            fail("Range compact uint exceeds limit");
            return 0;
        }
        return value;
    }

    // Like the compact uint, but the escape carries just enough bits for
    // maxValue - 276. As in Dart, a limit of 7 or less is read as
    // maxValue.bitLength plain bits WITHOUT checking the value against it.
    int64_t readBoundedCompactUint(int64_t maxValue)
    {
        if (!ok())
            return 0;
        if (maxValue < 0) {
            fail("Invalid bounded compact uint limit");
            return 0;
        }
        if (maxValue <= 7)
            return readBits(bitLength64(maxValue));
        int64_t value;
        if (readBits(1) == 0) {
            value = readBits(2);
        } else if (readBits(1) == 0) {
            value = readBits(4) + 4;
        } else if (readBits(1) == 0) {
            value = readBits(8) + 20;
        } else {
            if (!ok())
                return 0;
            if (maxValue < 276) {
                fail("Invalid bounded compact uint escape");
                return 0;
            }
            value = readBits(bitLength64(maxValue - 276)) + 276;
        }
        if (!ok())
            return 0;
        if (value > maxValue) {
            fail("Bounded compact uint exceeds limit");
            return 0;
        }
        return value;
    }

    // 0 + 2 bits, 10 + 4 bits (+4), 110 + 8 bits (+20), 111 + varuint (as is).
    int64_t readCompactUint()
    {
        if (readBits(1) == 0)
            return readBits(2);
        if (readBits(1) == 0)
            return readBits(4) + 4;
        if (readBits(1) == 0)
            return readBits(8) + 20;
        return readBitVarUint();
    }

    // The unused bits of the last byte must be zero, and no byte may follow.
    bool finish()
    {
        if (!ok())
            return false;
        if (bitOffset_ != 0) {
            unsigned unusedMask = 0xffu << bitOffset_;
            if ((bytes_[byteIndex_] & unusedMask) != 0)
                return fail("Non-zero padding bits");
            byteIndex_++;
            bitOffset_ = 0;
        }
        if (byteIndex_ != length_)
            return fail("Trailing payload bytes");
        return true;
    }

  private:
    const uint8_t *bytes_;
    size_t length_;
    size_t byteIndex_;
    int bitOffset_ = 0;
    ErrorSink &errors_;
};

} // namespace detail
} // namespace im4
