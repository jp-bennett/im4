#include "palette.h"

namespace im4
{
namespace
{

struct ProfileTable {
    const uint32_t *colors;   // fixed profiles: ARGB by colour id
    const uint16_t *indices;  // dynamic profiles: global index by colour id
    uint16_t size;
    uint16_t white;
    uint16_t black;
    bool dynamic;
};

#include "palette_tables.inc"

const ProfileTable &table(Profile p) { return kProfiles[static_cast<int>(p)]; }

} // namespace

namespace detail
{

bool isDynamic(Profile profile) { return table(profile).dynamic; }

int colorBits(Profile profile)
{
    int bits = bitLength(table(profile).size - 1u);
    return bits < 1 ? 1 : bits;
}

int32_t entryOfRef(Profile profile, uint32_t ref)
{
    const ProfileTable &t = table(profile);
    if (ref >= t.size)
        return kNone;
    return t.dynamic ? t.indices[ref] : static_cast<int32_t>(ref);
}

int32_t refOfEntry(Profile profile, uint32_t entry)
{
    const ProfileTable &t = table(profile);
    if (!t.dynamic)
        return entry < t.size ? static_cast<int32_t>(entry) : kNone;
    int32_t found = kNone;
    for (uint32_t i = 0; i < t.size; i++)
        if (t.indices[i] == entry)
            found = static_cast<int32_t>(i);
    return found;
}

uint16_t whiteEntry(Profile profile) { return table(profile).white; }
uint16_t blackEntry(Profile profile) { return table(profile).black; }

uint32_t global512(uint32_t index) { return index < 512 ? kGlobal512[index] : 0; }

} // namespace detail

uint32_t profilePaletteSize(Profile profile) { return table(profile).size; }

uint32_t colorOfEntry(Profile profile, uint32_t entry)
{
    const ProfileTable &t = table(profile);
    if (profile == Profile::Rgb4096) {
        if (entry > 0xfff)
            return 0;
        uint32_t r = (entry >> 8) * 17, g = ((entry >> 4) & 15) * 17, b = (entry & 15) * 17;
        return 0xff000000u | (r << 16) | (g << 8) | b;
    }
    if (t.dynamic)
        return detail::global512(entry);
    return entry < t.size ? t.colors[entry] : 0;
}

} // namespace im4
