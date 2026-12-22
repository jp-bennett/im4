// Im4Txt text decoder (internal): a port of Im4TxtCodec.decode.
#pragma once

#include "bit_reader.h"
#include <cstddef>
#include <cstdint>
#include <string>

namespace im4
{
namespace detail
{

// bits holds bitLength bits, most significant bit of each byte first (as the
// document decoder's _readIm4TxtBits packs them). On success out is the text
// in UTF-8. Errors: an unknown codec version, unsupported model generation or
// unavailable model is Status::Unsupported; anything else Status::Invalid.
bool decodeTxt(const uint8_t *bits, size_t bitLength, std::string &out, ErrorSink &errors);

} // namespace detail
} // namespace im4
