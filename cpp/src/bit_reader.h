// The document's bit reader (internal), a port of the Dart _V4BitReader:
// bits least significant first within each byte. There are no exceptions:
// the first error is kept in an ErrorSink and later reads return zeros, so
// callers check ok() before acting on what they read.
#pragma once

#include "im4/im4.h"
#include <cstddef>
#include <cstdint>
#include <vector>

namespace im4
{
namespace detail
{

struct ErrorSink {
    Result result;
    bool ok() const { return result.status == Status::Ok; }
    // Keeps the first error only.
    bool fail(Status status, const char *message)
    {
        if (ok()) {
            result.status = status;
            result.message = message;
        }
        return false;
    }
    bool invalid(const char *message) { return fail(Status::Invalid, message); }
    bool unsupported(const char *message) { return fail(Status::Unsupported, message); }
};

class BitReader
{
  public:
    BitReader(const uint8_t *bytes, size_t length, ErrorSink &errors)
        : bytes_(bytes), limit_(length * 8), errors_(errors)
    {
    }

    size_t bitIndex() const { return index_; }
    size_t remainingBits() const { return limit_ - index_; }
    bool ok() const { return errors_.ok(); }
    ErrorSink &errors() { return errors_; }

    uint32_t readBits(int bits)
    {
        if (!errors_.ok())
            return 0;
        if (bits < 0 || bits > 32 || index_ + static_cast<size_t>(bits) > limit_) {
            errors_.invalid("Unexpected end of v4 bits");
            return 0;
        }
        uint32_t value = 0;
        for (int shift = 0; shift < bits; shift++) {
            value |= static_cast<uint32_t>((bytes_[index_ >> 3] >> (index_ & 7)) & 1u) << shift;
            index_++;
        }
        return value;
    }

    bool readBit() { return readBits(1) != 0; }

    uint64_t readCompactUint()
    {
        if (readBits(1) == 0)
            return readBits(2);
        if (readBits(1) == 0)
            return readBits(4) + 4;
        if (readBits(1) == 0)
            return readBits(8) + 20;
        uint64_t value = readCanonicalBitVarUint();
        if (errors_.ok() && value <= 275)
            errors_.invalid("Non-canonical v4 compact uint");
        return errors_.ok() ? value : 0;
    }

    uint64_t readCanonicalBitVarUint()
    {
        uint64_t result = 0;
        int shift = 0;
        for (int i = 0; i < 5; i++) {
            uint32_t byte = readBits(8);
            if (!errors_.ok())
                return 0;
            result |= static_cast<uint64_t>(byte & 0x7f) << shift;
            if ((byte & 0x80) == 0) {
                if (i > 0 && (byte & 0x7f) == 0) {
                    errors_.invalid("Non-canonical v4 bit varuint");
                    return 0;
                }
                return result;
            }
            shift += 7;
        }
        errors_.invalid("V4 bit varuint is too long");
        return 0;
    }

    // Reads whole bytes at the current (not necessarily aligned) position.
    bool readBytes(uint64_t length, std::vector<uint8_t> &out)
    {
        if (!errors_.ok())
            return false;
        if (length > remainingBits() / 8)
            return errors_.invalid("Unexpected end of v4 bits");
        out.resize(static_cast<size_t>(length));
        for (size_t i = 0; i < out.size(); i++)
            out[i] = static_cast<uint8_t>(readBits(8));
        return errors_.ok();
    }

    // The bits after the last command must all be zero.
    bool finish()
    {
        while (errors_.ok() && index_ < limit_)
            if (readBits(1) != 0)
                return errors_.invalid("Non-zero im4 padding");
        return errors_.ok();
    }

    bool finishByte()
    {
        size_t padding = index_ & 7;
        if (padding == 0)
            return errors_.ok();
        if (readBits(static_cast<int>(8 - padding)) != 0)
            return errors_.invalid("Non-zero im4 padding");
        return errors_.ok();
    }

  private:
    const uint8_t *bytes_;
    size_t limit_;
    size_t index_ = 0;
    ErrorSink &errors_;
};

} // namespace detail
} // namespace im4
