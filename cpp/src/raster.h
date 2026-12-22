// Raster layer decoder (internal): a port of Im4RasterCodec's
// decodeBodyWithoutPacketNonce(body, profile:).
#pragma once

#include "bit_reader.h"
#include "im4/im4.h"
#include <cstdint>
#include <vector>

namespace im4
{
namespace detail
{

struct RasterImage {
    int32_t width = 0;
    int32_t height = 0;
    std::vector<uint16_t> pixels; // profile palette entries, row by row
    int32_t transparent = kNone;  // a profile palette entry, or kNone
};

// body[0] is the header byte (flags in the high nibble; the low nibble, the
// profile id in standalone bodies, is ignored here: profile is given), and
// body[1..] the payload. Errors go to errors, as the Dart decoder's
// exceptions would: Im4InvalidPayloadException and any other failure become
// Status::Invalid.
bool decodeRasterBody(const uint8_t *body, size_t length, Profile profile, RasterImage &out, ErrorSink &errors);

} // namespace detail
} // namespace im4
