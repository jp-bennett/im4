// im4 decoder for C++: reads an im4 document into a model mirroring the Dart
// library's Im4Document. No exceptions; C++17; no dependencies beyond the
// standard library.
#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace im4
{

// An absent colour, width or index.
constexpr int32_t kNone = -1;

// The most a document may hold with its repeats expanded; decode returns
// Status::Invalid past any of them. Figures count groups and the figures in
// them, and raster pixels are those of all layers together.
constexpr size_t kMaxFigures = 4096;
constexpr size_t kMaxPathPoints = 16384;
constexpr size_t kMaxTextBytes = 16384;
constexpr size_t kMaxRasterPixels = 262144;
constexpr int kMaxGroupDepth = 8;

enum class Mode : uint8_t { Vector, Mixed, Raster, Reserved };

// In wire order.
enum class Profile : uint8_t {
    Mono,
    Master4,
    Master8,
    Master16,
    Master32,
    Master64,
    Grayscale16,
    Grayscale32,
    Grayscale8,
    DynamicGlobal8,
    DynamicGlobal16,
    DynamicGlobal32,
    DynamicGlobal64,
    DynamicGlobal128,
    DynamicGlobal256,
    DynamicGlobal512,
    Rgb4096,
};
constexpr int kProfileCount = 17;

enum class Align : uint8_t { Left, Center, Right };
enum class FontFamily : uint8_t { Sans, Serif, Monospace };

struct Point {
    int32_t x = 0;
    int32_t y = 0;
};

// Colours are indices into Document::palette, or kNone.
struct Style {
    int32_t fill = kNone;
    int32_t stroke = kNone;
    int32_t strokeWidth = 1;
};

struct TextFont {
    FontFamily family = FontFamily::Sans;
    bool bold = false;
    bool italic = false;
};

enum class FigureType : uint8_t { Dot, Line, Rect, Ellipse, Path, Wave, Text, Raster, Group };

// One figure. Which fields apply depends on type:
//   Dot: p[0]. Line: p[0] start, p[1] end. Rect, Ellipse: p[0] first,
//   p[1] second, p[2] third. Path: points, closed. Wave: p[0] start, p[1] end,
//   depth, closed. Text: origin, width (kNone: to the right edge), fontSize,
//   align, text (UTF-8), font. Raster: x, y, width, height, pixels (profile
//   colour ids, row by row), transparent (a profile colour id or kNone); it
//   has no style. Group: children.
struct Figure {
    FigureType type = FigureType::Dot;
    Style style;
    bool visible = true;
    Point p[3];
    std::vector<Point> points;
    bool closed = false;
    int32_t depth = 0;
    Point origin;
    int32_t width = kNone;
    int32_t height = 0;
    int32_t fontSize = 0;
    Align align = Align::Left;
    std::string text;
    TextFont font;
    int32_t x = 0;
    int32_t y = 0;
    std::vector<uint16_t> pixels;
    int32_t transparent = kNone;
    std::vector<Figure> children;
};

struct Document {
    Mode mode = Mode::Vector;
    int32_t width = 0;
    int32_t height = 0;
    Profile profile = Profile::Mono;
    // Profile palette entries: a fixed profile's colour id, a dynamic
    // profile's index into the 512-colour table, or rgb4096's 0xRGB.
    std::vector<uint16_t> palette;
    int32_t background = kNone; // palette index, or kNone for transparent
    Style initialStyle;
    std::vector<Figure> figures;
};

enum class Status : uint8_t {
    Ok,
    Invalid,     // damaged or not an im4 document
    Unsupported, // a mode, command, profile or text this build does not know
};

struct Result {
    Status status = Status::Ok;
    const char *message = ""; // static text, for logs
    bool ok() const { return status == Status::Ok; }
};

// Decodes exactly one document from bytes[0, length). Accepts the document
// with or without the optional END byte; any byte after it is Invalid.
Result decode(const uint8_t *bytes, size_t length, Document &out);

// ARGB colour of a profile palette entry (as in Document::palette and raster
// pixels); 0 when the entry is outside the profile.
uint32_t colorOfEntry(Profile profile, uint32_t entry);

// Number of colour ids a profile references (2 for mono ... 4096 for rgb4096).
uint32_t profilePaletteSize(Profile profile);

} // namespace im4
