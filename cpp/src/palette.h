// Palette helpers shared by the decoders (internal).
#pragma once

#include "im4/im4.h"

namespace im4
{
namespace detail
{

bool isDynamic(Profile profile);

// Bits of a colour reference: the bit length of (palette size - 1), at least 1.
int colorBits(Profile profile);

// The palette entry a colour reference names (a fixed profile's colour id, a
// dynamic profile's global index, rgb4096's 0xRGB), or kNone when the
// reference is outside the profile.
int32_t entryOfRef(Profile profile, uint32_t ref);

// The colour reference of a palette entry, or kNone. For a dynamic profile
// whose table names a global index twice, the later reference wins.
int32_t refOfEntry(Profile profile, uint32_t entry);

uint16_t whiteEntry(Profile profile);
uint16_t blackEntry(Profile profile);

// ARGB of a global (dynamicGlobal512) index.
uint32_t global512(uint32_t index);

// Number of bits needed for values 0..value (0 for 0), as Dart's int.bitLength.
inline int bitLength(uint32_t value)
{
    int n = 0;
    while (value) {
        n++;
        value >>= 1;
    }
    return n;
}

} // namespace detail
} // namespace im4
