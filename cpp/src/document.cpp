// Document decoder: a port of the Dart Im4Codec's decode path (codec.dart:
// _decodeCanonicalDocument, _readCanonicalDocument, _readFigure,
// _readExtendedCommand and the readers they call), with the same checks.
// Every Dart exception becomes a Status: Im4UnsupportedFormatException is
// Unsupported, everything else Invalid.
#include "bit_reader.h"
#include "palette.h"
#include "raster.h"
#include "txt.h"
#include "im4/im4.h"
#include <algorithm>
#include <cmath>
#include <cstdlib>

namespace im4
{
namespace
{

using detail::BitReader;
using detail::ErrorSink;

// Opcodes (4 bits).
constexpr int kOpEnd = 0, kOpSetFill = 1, kOpSetStroke = 2, kOpSetStrokeWidth = 3, kOpDot = 4, kOpLine = 5, kOpRect = 6,
              kOpEllipse = 7, kOpRectAxisAligned = 8, kOpPathAbsolute = 9, kOpPathDelta = 10, kOpWave = 11,
              kOpRepeatLast = 12, kOpEllipseAxisAligned = 13, kOpRepeatShort = 14, kOpExtended = 15;
constexpr int kOpBits = 4, kModeBits = 2, kProfileBits = 4, kExtendedHeaderMode = 3, kFirstExtendedProfile = 16;

// Extended sub-opcodes (4 bits).
constexpr int kExtLineDelta = 0, kExtLineAxisDelta = 1, kExtAreaDelta = 2, kExtWaveDelta = 3, kExtPathOrthogonal = 4,
              kExtPathBounds = 5, kExtPathBoundsDelta = 6, kExtLineAxisAbsolute = 7, kExtEllipseDepth = 8,
              kExtRepeatBack = 9, kExtDotRun = 10, kExtSetStyle = 11, kExtRepeatColorRun = 12, kExtGroup = 13,
              kExtRasterLayer = 14, kExtEscape = 15;
constexpr int kExtBits = 4, kExt2Bits = 4, kExt2Text = 0, kExt2SetFont = 1, kFontFamilyBits = 2, kTextMaskBits = 3,
              kTextAlignBits = 2;
constexpr int kDeltaWidths[4] = {3, 4, 5, 6};
constexpr int kCoordinateOverscanMax = 16;

int margin(int size) { return std::min(kCoordinateOverscanMax, std::max(1, (size + 7) / 8)); }
int valueCount(int size) { return size + margin(size) * 2; }
int coordinateBits(int size) { return std::max(1, detail::bitLength(static_cast<uint32_t>(valueCount(size) - 1))); }
int localCoordinateBits(int size) { return std::max(1, detail::bitLength(static_cast<uint32_t>(size - 1))); }
int scalarBitsFor(int w, int h) { return std::max(1, detail::bitLength(static_cast<uint32_t>(std::max(w, h) - 1))); }
bool inRange(int value, int size) { return value >= -margin(size) && value < size + margin(size); }
int zigZagDecode(uint32_t v) { return (v & 1) == 0 ? static_cast<int>(v >> 1) : -static_cast<int>((v + 1) >> 1); }

bool sameStyle(const Style &a, const Style &b)
{
    return a.fill == b.fill && a.stroke == b.stroke && a.strokeWidth == b.strokeWidth;
}

void translate(Figure &f, int dx, int dy)
{
    auto move = [&](Point &p) {
        p.x += dx;
        p.y += dy;
    };
    switch (f.type) {
    case FigureType::Dot:
        move(f.p[0]);
        break;
    case FigureType::Line:
    case FigureType::Wave:
        move(f.p[0]);
        move(f.p[1]);
        break;
    case FigureType::Rect:
    case FigureType::Ellipse:
        move(f.p[0]);
        move(f.p[1]);
        move(f.p[2]);
        break;
    case FigureType::Path:
        for (Point &p : f.points)
            move(p);
        break;
    case FigureType::Text:
        move(f.origin);
        break;
    case FigureType::Raster:
        f.x += dx;
        f.y += dy;
        break;
    case FigureType::Group:
        for (Figure &c : f.children)
            translate(c, dx, dy);
        break;
    }
}

// As Dart's withStyle: a group given a different style passes it to every child.
void withStyle(Figure &f, const Style &style)
{
    if (f.type == FigureType::Group && !sameStyle(style, f.style))
        for (Figure &c : f.children)
            withStyle(c, style);
    f.style = style;
}

struct TextState {
    Align align = Align::Left;
    int32_t fontSize = 1;
    TextFont font;
};

// What an extended command leaves behind (Dart's _V4ExtendedReadResult).
struct ExtResult {
    Style style;
    std::vector<Figure> figures;
    bool setsText = false; // TEXT: align and fontSize become sticky
    bool setsFont = false; // TEXT or SET_FONT
    TextState text;
};

class Decoder
{
  public:
    Decoder(const uint8_t *bytes, size_t length, ErrorSink &errors) : r_(bytes, length, errors), e_(errors) {}

    bool run(Document &doc);

  private:
    BitReader r_;
    ErrorSink &e_;
    Document *doc_ = nullptr;
    int w_ = 0, h_ = 0, xBits_ = 0, yBits_ = 0, scalarBits_ = 0;
    size_t figures_ = 0, pathPoints_ = 0, textBytes_ = 0, rasterPixels_ = 0;
    int groupDepth_ = 0;

    bool count(const Figure &f);
    bool countFigure();
    bool enterGroup();

    bool readDimensions(int &width, int &height);
    int32_t localColorFromEntry(uint32_t entry);
    int32_t localColorFromRef();
    int32_t optionalLocalColor() { return r_.readBit() ? localColorFromRef() : kNone; }
    int readCoordinate(int bits, int size);
    int readLocalCoordinate(int bits, int size);
    Point readPoint();
    bool checkPoint(const Point &p);
    bool readFigure(int opcode, const Style &style, Figure &out);
    bool readPath(int opcode, const Style &style, Figure &out);
    bool readPointDeltaSequence(int count, Point *out);
    int readPathComponent(int previous, int shortBits, int absoluteBits, int axisSize);
    bool readOrthogonalPath(const Style &style, Figure &out);
    bool readBoundsPath(const Style &style, Figure &out, bool delta);
    bool readDotRun(const Style &style, std::vector<Figure> &out);
    bool readText(const Style &style, const TextState &state, Figure &out);
    bool readRasterLayer(Figure &out);
    bool readExtended(const Style &style, std::vector<Figure> &history, bool allowRaster, const TextState &text,
                      ExtResult &out);
    bool readRepeatDelta(int &dx, int &dy);
    bool validateFigure(const Figure &f);
};

// Counts a figure and, for a group, every figure in it against the limits in
// im4.h. A repeat copies figures without reading them again, so count before
// copying.
bool Decoder::count(const Figure &f)
{
    if (f.type == FigureType::Group) {
        if (!enterGroup())
            return false;
        for (const Figure &c : f.children)
            if (!count(c))
                return false;
        groupDepth_--;
        return true;
    }
    if (!countFigure())
        return false;
    pathPoints_ += f.points.size();
    if (pathPoints_ > kMaxPathPoints)
        return e_.invalid("im4 document has too many path points");
    textBytes_ += f.text.size();
    if (textBytes_ > kMaxTextBytes)
        return e_.invalid("im4 document has too much text");
    rasterPixels_ += f.pixels.size();
    if (rasterPixels_ > kMaxRasterPixels)
        return e_.invalid("im4 document has too many raster pixels");
    return true;
}

bool Decoder::countFigure()
{
    if (++figures_ > kMaxFigures)
        return e_.invalid("im4 document has too many figures");
    return true;
}

bool Decoder::enterGroup()
{
    if (++groupDepth_ > kMaxGroupDepth)
        return e_.invalid("im4 groups are nested too deeply");
    return countFigure();
}

bool Decoder::readDimensions(int &width, int &height)
{
    switch (r_.readBits(2)) {
    case 0: // square up to 64
        width = height = static_cast<int>(r_.readBits(6)) + 1;
        break;
    case 1: // both up to 32
        width = static_cast<int>(r_.readBits(5)) + 1;
        height = static_cast<int>(r_.readBits(5)) + 1;
        if (r_.ok() && width == height)
            return e_.invalid("Non-canonical v4 small square dimensions");
        break;
    case 2: // both up to 64
        width = static_cast<int>(r_.readBits(6)) + 1;
        height = static_cast<int>(r_.readBits(6)) + 1;
        if (r_.ok() && (width == height || (width <= 32 && height <= 32)))
            return e_.invalid("Non-canonical v4 medium dimensions");
        break;
    default:
        if (!r_.readBit()) {
            width = height = static_cast<int>(r_.readBits(8)) + 1;
            if (r_.ok() && width <= 64)
                return e_.invalid("Non-canonical v4 extended square dimensions");
        } else {
            width = static_cast<int>(r_.readBits(8)) + 1;
            height = static_cast<int>(r_.readBits(8)) + 1;
            if (r_.ok() && (width == height || (width <= 64 && height <= 64)))
                return e_.invalid("Non-canonical v4 extended dimensions");
        }
    }
    return r_.ok();
}

int32_t Decoder::localColorFromEntry(uint32_t entry)
{
    auto &palette = doc_->palette;
    for (size_t i = 0; i < palette.size(); i++)
        if (palette[i] == entry)
            return static_cast<int32_t>(i);
    palette.push_back(static_cast<uint16_t>(entry));
    return static_cast<int32_t>(palette.size() - 1);
}

int32_t Decoder::localColorFromRef()
{
    uint32_t ref = r_.readBits(detail::colorBits(doc_->profile));
    if (!r_.ok())
        return kNone;
    int32_t entry = detail::entryOfRef(doc_->profile, ref);
    if (entry == kNone) {
        e_.invalid("Color reference is outside the profile");
        return kNone;
    }
    return localColorFromEntry(static_cast<uint32_t>(entry));
}

int Decoder::readCoordinate(int bits, int size)
{
    uint32_t value = r_.readBits(bits);
    if (r_.ok() && value >= static_cast<uint32_t>(valueCount(size)))
        e_.invalid("im4 coordinate is out of range");
    return static_cast<int>(value) - margin(size);
}

int Decoder::readLocalCoordinate(int bits, int size)
{
    uint32_t value = r_.readBits(bits);
    if (r_.ok() && value >= static_cast<uint32_t>(size))
        e_.invalid("im4 coordinate is out of range");
    return static_cast<int>(value);
}

Point Decoder::readPoint()
{
    Point p;
    p.x = readCoordinate(xBits_, w_);
    p.y = readCoordinate(yBits_, h_);
    return p;
}

bool Decoder::checkPoint(const Point &p)
{
    if (!inRange(p.x, w_) || !inRange(p.y, h_))
        return e_.invalid("im4 coordinate is out of range");
    return true;
}

bool Decoder::readFigure(int opcode, const Style &style, Figure &f)
{
    f = Figure();
    f.style = style;
    switch (opcode) {
    case kOpDot:
        f.type = FigureType::Dot;
        f.p[0] = readPoint();
        break;
    case kOpLine:
        f.type = FigureType::Line;
        f.p[0] = readPoint();
        f.p[1] = readPoint();
        break;
    case kOpRect:
    case kOpEllipse:
        f.type = opcode == kOpRect ? FigureType::Rect : FigureType::Ellipse;
        f.p[0] = readPoint();
        f.p[1] = readPoint();
        f.p[2] = readPoint();
        break;
    case kOpRectAxisAligned:
    case kOpEllipseAxisAligned: {
        f.type = opcode == kOpRectAxisAligned ? FigureType::Rect : FigureType::Ellipse;
        bool swapped = r_.readBit();
        f.p[0] = readPoint();
        f.p[1] = readPoint();
        f.p[2] = swapped ? Point{f.p[1].x, f.p[0].y} : Point{f.p[0].x, f.p[1].y};
        break;
    }
    case kOpPathAbsolute:
    case kOpPathDelta:
        return readPath(opcode, style, f);
    case kOpWave: {
        f.type = FigureType::Wave;
        f.closed = r_.readBit();
        f.p[0] = readPoint();
        f.p[1] = readPoint();
        bool negative = r_.readBit();
        int magnitude = static_cast<int>(r_.readBits(scalarBits_)) + 1;
        f.depth = negative ? -magnitude : magnitude;
        break;
    }
    default:
        return e_.invalid("Unknown im4 opcode");
    }
    return r_.ok();
}

bool Decoder::readPath(int opcode, const Style &style, Figure &f)
{
    f.type = FigureType::Path;
    f.style = style;
    f.closed = r_.readBit();
    int shortBits = opcode == kOpPathDelta ? kDeltaWidths[r_.readBits(2)] : 0;
    uint64_t count = r_.readCompactUint() + (f.closed ? 3 : 2);
    if (!r_.ok())
        return false;
    int minimumBitsPerPoint = shortBits == 0 ? xBits_ + yBits_ : 2 * (shortBits + 1);
    if (count - 1 > r_.remainingBits() / static_cast<size_t>(std::max(1, minimumBitsPerPoint)))
        return e_.invalid("im4 path point count exceeds payload");
    f.points.reserve(static_cast<size_t>(count));
    f.points.push_back(readPoint());
    while (r_.ok() && f.points.size() < count) {
        const Point previous = f.points.back();
        if (shortBits == 0) {
            f.points.push_back(readPoint());
        } else {
            Point p;
            p.x = readPathComponent(previous.x, shortBits, xBits_, w_);
            p.y = readPathComponent(previous.y, shortBits, yBits_, h_);
            f.points.push_back(p);
        }
    }
    return r_.ok();
}

int Decoder::readPathComponent(int previous, int shortBits, int absoluteBits, int axisSize)
{
    int value = r_.readBit() ? readCoordinate(absoluteBits, axisSize) : previous + zigZagDecode(r_.readBits(shortBits));
    if (r_.ok() && !inRange(value, axisSize))
        e_.invalid("im4 path coordinate is out of range");
    return value;
}

bool Decoder::readPointDeltaSequence(int count, Point *out)
{
    int shortBits = kDeltaWidths[r_.readBits(2)];
    out[0] = readPoint();
    for (int i = 1; i < count && r_.ok(); i++) {
        Point p;
        p.x = out[i - 1].x + zigZagDecode(r_.readBits(shortBits));
        p.y = out[i - 1].y + zigZagDecode(r_.readBits(shortBits));
        if (r_.ok() && !checkPoint(p))
            return false;
        out[i] = p;
    }
    return r_.ok();
}

bool Decoder::readOrthogonalPath(const Style &style, Figure &f)
{
    f = Figure();
    f.type = FigureType::Path;
    f.style = style;
    f.closed = r_.readBit();
    int shortBits = kDeltaWidths[r_.readBits(2)];
    uint64_t count = r_.readCompactUint() + (f.closed ? 3 : 2);
    f.points.push_back(readPoint());
    // Each further point takes at least 1 + shortBits bits.
    while (r_.ok() && f.points.size() < count) {
        const Point previous = f.points.back();
        bool vertical = r_.readBit();
        int delta = zigZagDecode(r_.readBits(shortBits));
        Point p = vertical ? Point{previous.x, previous.y + delta} : Point{previous.x + delta, previous.y};
        if (r_.ok() && !checkPoint(p))
            return false;
        f.points.push_back(p);
    }
    return r_.ok();
}

bool Decoder::readBoundsPath(const Style &style, Figure &f, bool delta)
{
    f = Figure();
    f.type = FigureType::Path;
    f.style = style;
    f.closed = r_.readBit();
    int shortBits = delta ? kDeltaWidths[r_.readBits(2)] : 0;
    uint64_t count = r_.readCompactUint() + (f.closed ? 3 : 2);
    Point origin = readPoint();
    int boundsWidth = static_cast<int>(r_.readBits(xBits_)) + 1;
    int boundsHeight = static_cast<int>(r_.readBits(yBits_)) + 1;
    if (!r_.ok())
        return false;
    if (!inRange(origin.x + boundsWidth - 1, w_) || !inRange(origin.y + boundsHeight - 1, h_))
        return e_.invalid("im4 path bounds are outside the coordinate range");
    int localXBits = localCoordinateBits(boundsWidth), localYBits = localCoordinateBits(boundsHeight);
    // Every point takes at least two bits, so the loops end with the data.
    if (!delta) {
        while (r_.ok() && f.points.size() < count) {
            Point p;
            p.x = origin.x + readLocalCoordinate(localXBits, boundsWidth);
            p.y = origin.y + readLocalCoordinate(localYBits, boundsHeight);
            f.points.push_back(p);
        }
        return r_.ok();
    }
    Point local;
    local.x = readLocalCoordinate(localXBits, boundsWidth);
    local.y = readLocalCoordinate(localYBits, boundsHeight);
    std::vector<Point> locals{local};
    while (r_.ok() && locals.size() < count) {
        Point p;
        p.x = locals.back().x + zigZagDecode(r_.readBits(shortBits));
        p.y = locals.back().y + zigZagDecode(r_.readBits(shortBits));
        if (r_.ok() && (p.x < 0 || p.x >= boundsWidth || p.y < 0 || p.y >= boundsHeight))
            return e_.invalid("im4 coordinate is out of range");
        locals.push_back(p);
    }
    for (const Point &p : locals)
        f.points.push_back(Point{origin.x + p.x, origin.y + p.y});
    return r_.ok();
}

bool Decoder::readDotRun(const Style &style, std::vector<Figure> &out)
{
    bool deltaEncoded = r_.readBit();
    int shortBits = deltaEncoded ? kDeltaWidths[r_.readBits(2)] : 0;
    uint64_t dots = r_.readCompactUint() + 2;
    std::vector<Point> points{readPoint()};
    while (r_.ok() && points.size() < dots) {
        if (!deltaEncoded) {
            points.push_back(readPoint());
            continue;
        }
        Point p;
        p.x = points.back().x + zigZagDecode(r_.readBits(shortBits));
        p.y = points.back().y + zigZagDecode(r_.readBits(shortBits));
        if (r_.ok() && !checkPoint(p))
            return false;
        points.push_back(p);
    }
    if (!r_.ok())
        return false;
    for (const Point &p : points) {
        Figure f;
        f.type = FigureType::Dot;
        f.style = style;
        f.p[0] = p;
        if (!count(f))
            return false;
        out.push_back(f);
    }
    return true;
}

bool Decoder::readText(const Style &style, const TextState &state, Figure &f)
{
    f = Figure();
    f.type = FigureType::Text;
    f.style = style;
    f.origin = readPoint();
    uint32_t mask = r_.readBits(kTextMaskBits);
    f.width = (mask & 1) ? static_cast<int32_t>(r_.readBits(xBits_)) + 1 : kNone;
    f.align = state.align;
    if (mask & 2) {
        uint32_t raw = r_.readBits(kTextAlignBits);
        if (r_.ok() && raw > 2)
            return e_.invalid("Invalid im4 text alignment");
        f.align = static_cast<Align>(raw);
    }
    f.fontSize = (mask & 4) ? static_cast<int32_t>(r_.readBits(scalarBits_)) + 1 : state.fontSize;
    f.font = state.font;
    uint64_t bitLength = r_.readCompactUint();
    if (!r_.ok())
        return false;
    if (bitLength > r_.remainingBits())
        return e_.invalid("Unexpected end of v4 bits");
    // The text's bits, packed most significant bit first (_readIm4TxtBits).
    std::vector<uint8_t> bits(static_cast<size_t>((bitLength + 7) >> 3), 0);
    for (uint64_t i = 0; i < bitLength; i++)
        if (r_.readBits(1))
            bits[i >> 3] |= static_cast<uint8_t>(1u << (7 - (i & 7)));
    if (!r_.ok())
        return false;
    return detail::decodeTxt(bits.data(), static_cast<size_t>(bitLength), f.text, e_);
}

bool Decoder::readRasterLayer(Figure &f)
{
    f = Figure();
    f.type = FigureType::Raster;
    Point origin = readPoint();
    uint32_t headerHigh = r_.readBits(4);
    uint64_t length = r_.readCompactUint();
    if (!r_.ok())
        return false;
    if (length < 2)
        return e_.invalid("im4 raster layer payload too short");
    std::vector<uint8_t> payload;
    if (!r_.readBytes(length, payload))
        return false;
    std::vector<uint8_t> body(payload.size() + 1);
    body[0] = static_cast<uint8_t>(headerHigh << 4);
    std::copy(payload.begin(), payload.end(), body.begin() + 1);
    detail::RasterImage image;
    if (!detail::decodeRasterBody(body.data(), body.size(), doc_->profile, image, e_))
        return false;
    f.x = origin.x;
    f.y = origin.y;
    f.width = image.width;
    f.height = image.height;
    f.pixels = std::move(image.pixels);
    f.transparent = image.transparent;
    return true;
}

bool Decoder::readRepeatDelta(int &dx, int &dy)
{
    bool isShort = r_.readBit();
    if (isShort) {
        int shortBits = kDeltaWidths[r_.readBits(2)];
        dx = zigZagDecode(r_.readBits(shortBits));
        dy = zigZagDecode(r_.readBits(shortBits));
    } else {
        dx = zigZagDecode(r_.readBits(xBits_ + 1));
        dy = zigZagDecode(r_.readBits(yBits_ + 1));
    }
    return r_.ok();
}

bool Decoder::readExtended(const Style &style, std::vector<Figure> &history, bool allowRaster, const TextState &text,
                           ExtResult &out)
{
    out = ExtResult();
    out.style = style;
    Figure f;
    uint32_t subop = r_.readBits(kExtBits);
    if (!r_.ok())
        return false;
    auto one = [&](bool ok) {
        if (!ok || !count(f))
            return false;
        out.figures.push_back(std::move(f));
        return true;
    };
    switch (subop) {
    case kExtSetStyle: {
        uint32_t mask = r_.readBits(3);
        if (r_.ok() && mask == 0)
            return e_.invalid("Empty im4 style change");
        if (mask & 1)
            out.style.fill = optionalLocalColor();
        if (mask & 2)
            out.style.stroke = optionalLocalColor();
        if (mask & 4)
            out.style.strokeWidth = static_cast<int32_t>(r_.readBits(scalarBits_)) + 1;
        return r_.ok();
    }
    case kExtLineDelta:
        f.type = FigureType::Line;
        f.style = style;
        return one(readPointDeltaSequence(2, f.p));
    case kExtLineAxisDelta: {
        f.type = FigureType::Line;
        f.style = style;
        bool vertical = r_.readBit();
        int shortBits = kDeltaWidths[r_.readBits(2)];
        f.p[0] = readPoint();
        int delta = zigZagDecode(r_.readBits(shortBits));
        f.p[1] = vertical ? Point{f.p[0].x, f.p[0].y + delta} : Point{f.p[0].x + delta, f.p[0].y};
        if (!r_.ok() || !checkPoint(f.p[1]))
            return false;
        return one(true);
    }
    case kExtLineAxisAbsolute: {
        f.type = FigureType::Line;
        f.style = style;
        if (r_.readBit()) {
            int x = readCoordinate(xBits_, w_);
            int startY = readCoordinate(yBits_, h_);
            int endY = readCoordinate(yBits_, h_);
            f.p[0] = {x, startY};
            f.p[1] = {x, endY};
        } else {
            int y = readCoordinate(yBits_, h_);
            int startX = readCoordinate(xBits_, w_);
            int endX = readCoordinate(xBits_, w_);
            f.p[0] = {startX, y};
            f.p[1] = {endX, y};
        }
        return one(r_.ok());
    }
    case kExtAreaDelta: {
        bool isEllipse = r_.readBit();
        f.type = isEllipse ? FigureType::Ellipse : FigureType::Rect;
        f.style = style;
        return one(readPointDeltaSequence(3, f.p));
    }
    case kExtWaveDelta: {
        f.type = FigureType::Wave;
        f.style = style;
        f.closed = r_.readBit();
        bool negative = r_.readBit();
        int magnitude = static_cast<int>(r_.readBits(scalarBits_)) + 1;
        f.depth = negative ? -magnitude : magnitude;
        return one(readPointDeltaSequence(2, f.p));
    }
    case kExtEllipseDepth: {
        f.type = FigureType::Ellipse;
        f.style = style;
        f.p[0] = readPoint();
        f.p[1] = readPoint();
        bool negative = r_.readBit();
        int magnitude = static_cast<int>(r_.readBits(scalarBits_)) + 1;
        if (!r_.ok())
            return false;
        int depth = negative ? -magnitude : magnitude;
        // _ellipseThirdFromDepth: the point depth cells off the chord's
        // middle, which must land exactly on a cell.
        double dx = f.p[1].x - f.p[0].x, dy = f.p[1].y - f.p[0].y;
        double length = std::sqrt(dx * dx + dy * dy);
        if (length == 0)
            return e_.invalid("Invalid im4 ellipse depth");
        double cx = (f.p[0].x + f.p[1].x) / 2.0, cy = (f.p[0].y + f.p[1].y) / 2.0;
        double x = cx + (-dy / length) * depth, y = cy + (dx / length) * depth;
        double rx = std::round(x), ry = std::round(y);
        if (std::fabs(x - rx) > 1e-9 || std::fabs(y - ry) > 1e-9)
            return e_.invalid("Invalid im4 ellipse depth");
        f.p[2] = {static_cast<int32_t>(rx), static_cast<int32_t>(ry)};
        return one(true);
    }
    case kExtRepeatBack: {
        uint32_t distance = r_.readBits(3) + 1;
        if (!r_.ok())
            return false;
        if (distance < 2 || distance > history.size())
            return e_.invalid("im4 repeat back has no matching figure");
        int dx, dy;
        if (!readRepeatDelta(dx, dy))
            return false;
        const Figure &source = history[history.size() - distance];
        if (!count(source))
            return false;
        f = source;
        translate(f, dx, dy);
        withStyle(f, style);
        out.figures.push_back(std::move(f));
        return true;
    }
    case kExtRepeatColorRun: {
        if (history.empty())
            return e_.invalid("im4 repeat color run has no previous figure");
        bool strokeColorRun = r_.readBit();
        int dx, dy;
        if (!readRepeatDelta(dx, dy))
            return false;
        uint64_t runLength = r_.readCompactUint() + 2;
        bool hasColorChanges = r_.readBit();
        if (!r_.ok())
            return false;
        Figure previous = history.back();
        Style runStyle = style;
        for (uint64_t i = 0; i < runLength; i++) {
            if (i > 0 && hasColorChanges) {
                int32_t color = optionalLocalColor();
                if (!r_.ok())
                    return false;
                runStyle = style;
                (strokeColorRun ? runStyle.stroke : runStyle.fill) = color;
            }
            if (!count(previous))
                return false;
            Figure next = previous;
            translate(next, dx, dy);
            withStyle(next, runStyle);
            out.figures.push_back(next);
            previous = std::move(next);
        }
        out.style = runStyle;
        return true;
    }
    case kExtDotRun:
        return readDotRun(style, out.figures);
    case kExtPathOrthogonal:
        return one(readOrthogonalPath(style, f));
    case kExtPathBounds:
        return one(readBoundsPath(style, f, false));
    case kExtPathBoundsDelta:
        return one(readBoundsPath(style, f, true));
    case kExtEscape: {
        uint32_t extended = r_.readBits(kExt2Bits);
        if (!r_.ok())
            return false;
        if (extended == kExt2SetFont) {
            uint32_t family = r_.readBits(kFontFamilyBits);
            if (r_.ok() && family > 2)
                return e_.unsupported("Unknown im4 font family");
            out.setsFont = true;
            out.text = text;
            out.text.font.family = static_cast<FontFamily>(family);
            out.text.font.bold = r_.readBits(1) != 0;
            out.text.font.italic = r_.readBits(1) != 0;
            return r_.ok();
        }
        if (extended != kExt2Text)
            return e_.unsupported("Unknown im4 extended command");
        if (!readText(style, text, f))
            return false;
        out.setsText = out.setsFont = true;
        out.text.align = f.align;
        out.text.fontSize = f.fontSize;
        out.text.font = f.font;
        return one(true);
    }
    case kExtRasterLayer:
        if (!allowRaster)
            return e_.invalid("im4 raster layer is only valid in mixed mode");
        return one(readRasterLayer(f));
    case kExtGroup: {
        if (!enterGroup())
            return false;
        uint64_t size = r_.readCompactUint() + 1;
        Style nestedStyle = style;
        TextState nestedText = text;
        std::vector<Figure> nestedHistory, figures;
        auto addNested = [&](std::vector<Figure> &next) {
            if (figures.size() + next.size() > size)
                return e_.invalid("im4 group contains too many figures");
            for (Figure &g : next) {
                figures.push_back(g);
                nestedHistory.push_back(std::move(g));
            }
            return true;
        };
        // Every iteration reads at least an opcode, so the loop ends with the data.
        while (r_.ok() && figures.size() < size) {
            uint32_t op = r_.readBits(kOpBits);
            if (!r_.ok())
                return false;
            std::vector<Figure> next;
            switch (op) {
            case kOpEnd:
                return e_.invalid("Unexpected im4 end inside group");
            case kOpSetFill:
                nestedStyle.fill = optionalLocalColor();
                break;
            case kOpSetStroke:
                nestedStyle.stroke = optionalLocalColor();
                break;
            case kOpSetStrokeWidth:
                nestedStyle.strokeWidth = static_cast<int32_t>(r_.readBits(scalarBits_)) + 1;
                break;
            case kOpRepeatLast:
            case kOpRepeatShort: {
                if (nestedHistory.empty())
                    return e_.invalid("im4 group repeat has no previous figure");
                int dx, dy;
                if (op == kOpRepeatLast) {
                    dx = zigZagDecode(r_.readBits(xBits_ + 1));
                    dy = zigZagDecode(r_.readBits(yBits_ + 1));
                } else {
                    int shortBits = kDeltaWidths[r_.readBits(2)];
                    dx = zigZagDecode(r_.readBits(shortBits));
                    dy = zigZagDecode(r_.readBits(shortBits));
                }
                if (!r_.ok())
                    return false;
                if (!count(nestedHistory.back()))
                    return false;
                Figure g = nestedHistory.back();
                translate(g, dx, dy);
                withStyle(g, nestedStyle);
                next.push_back(std::move(g));
                if (!addNested(next))
                    return false;
                break;
            }
            case kOpExtended: {
                ExtResult nested;
                if (!readExtended(nestedStyle, nestedHistory, false, nestedText, nested))
                    return false;
                nestedStyle = nested.style;
                if (nested.setsText) {
                    nestedText.align = nested.text.align;
                    nestedText.fontSize = nested.text.fontSize;
                }
                if (nested.setsFont)
                    nestedText.font = nested.text.font;
                if (!addNested(nested.figures))
                    return false;
                break;
            }
            default: {
                Figure g;
                if (!readFigure(static_cast<int>(op), nestedStyle, g) || !count(g))
                    return false;
                next.push_back(std::move(g));
                if (!addNested(next))
                    return false;
            }
            }
        }
        if (!r_.ok())
            return false;
        f = Figure();
        f.type = FigureType::Group;
        f.style = style;
        f.children = std::move(figures);
        groupDepth_--;
        out.figures.push_back(std::move(f));
        return true;
    }
    default:
        return e_.unsupported("Unknown im4 extended opcode");
    }
}

// _validateFigure, as the Dart decoder applies it to every top-level figure.
bool Decoder::validateFigure(const Figure &f)
{
    const int paletteLength = static_cast<int>(doc_->palette.size());
    const int scalarSize = std::max(w_, h_);
    auto ref = [&](int32_t c) { return c == kNone || (c >= 0 && c < paletteLength); };
    if (f.type != FigureType::Raster) {
        if (!ref(f.style.fill) || !ref(f.style.stroke))
            return e_.invalid("im4 palette reference is out of range");
        if (f.style.strokeWidth < 1 || f.style.strokeWidth > scalarSize)
            return e_.invalid("Invalid im4 stroke width");
    }
    auto point = [&](const Point &p) { return inRange(p.x, w_) && inRange(p.y, h_); };
    switch (f.type) {
    case FigureType::Dot:
        if (!point(f.p[0]))
            return e_.invalid("im4 point is outside the coordinate range");
        if (f.style.stroke == kNone)
            return e_.invalid("im4 dot requires a stroke color");
        return true;
    case FigureType::Line:
        if (!point(f.p[0]) || !point(f.p[1]))
            return e_.invalid("im4 point is outside the coordinate range");
        return true;
    case FigureType::Rect:
    case FigureType::Ellipse: {
        if (!point(f.p[0]) || !point(f.p[1]) || !point(f.p[2]))
            return e_.invalid("im4 point is outside the coordinate range");
        auto same = [](const Point &a, const Point &b) { return a.x == b.x && a.y == b.y; };
        if (same(f.p[0], f.p[1]) || same(f.p[0], f.p[2]) || same(f.p[1], f.p[2]))
            return e_.invalid("im4 area figure has duplicate control points");
        return true;
    }
    case FigureType::Path:
        if (f.points.size() < (f.closed ? 3u : 2u))
            return e_.invalid("im4 path has too few points");
        for (const Point &p : f.points)
            if (!point(p))
                return e_.invalid("im4 point is outside the coordinate range");
        return true;
    case FigureType::Wave:
        if (!point(f.p[0]) || !point(f.p[1]))
            return e_.invalid("im4 point is outside the coordinate range");
        if (f.depth == 0 || std::abs(f.depth) > scalarSize)
            return e_.invalid("Invalid im4 wave depth");
        return true;
    case FigureType::Text:
        if (!point(f.origin))
            return e_.invalid("im4 point is outside the coordinate range");
        if (f.width != kNone && (f.width < 1 || f.width > w_))
            return e_.invalid("Invalid im4 text area width");
        if (f.fontSize < 1 || f.fontSize > scalarSize)
            return e_.invalid("Invalid im4 text font size");
        return true;
    case FigureType::Raster:
        if (!point(Point{f.x, f.y}))
            return e_.invalid("im4 point is outside the coordinate range");
        if (f.width < 1 || f.width > 256 || f.height < 1 || f.height > 256)
            return e_.invalid("Invalid im4 raster layer size");
        if (f.pixels.size() != static_cast<size_t>(f.width) * static_cast<size_t>(f.height))
            return e_.invalid("Invalid im4 raster layer pixels");
        if (f.transparent != kNone && detail::refOfEntry(doc_->profile, static_cast<uint32_t>(f.transparent)) == kNone)
            return e_.invalid("Color is outside the profile");
        for (uint16_t c : f.pixels)
            if (detail::refOfEntry(doc_->profile, c) == kNone)
                return e_.invalid("Color is outside the profile");
        return true;
    case FigureType::Group:
        if (f.children.empty())
            return e_.invalid("im4 group is empty");
        for (const Figure &c : f.children) {
            if (!c.visible)
                continue;
            if (c.type == FigureType::Raster)
                return e_.invalid("im4 raster layer cannot be nested in a group");
            if (!validateFigure(c))
                return false;
        }
        return true;
    }
    return true;
}

bool Decoder::run(Document &doc)
{
    doc_ = &doc;
    uint32_t modeIndex = r_.readBits(kModeBits);
    bool extendedHeader = modeIndex == kExtendedHeaderMode;
    if (extendedHeader)
        modeIndex = r_.readBits(kModeBits);
    if (!r_.ok())
        return false;
    doc.mode = static_cast<Mode>(modeIndex);
    if (doc.mode != Mode::Vector && doc.mode != Mode::Mixed)
        return e_.unsupported("Unsupported im4 mode");
    uint64_t profileIndex = extendedHeader ? kFirstExtendedProfile + r_.readCompactUint() : r_.readBits(kProfileBits);
    if (!r_.ok())
        return false;
    if (profileIndex >= static_cast<uint64_t>(kProfileCount))
        return e_.unsupported("Unsupported im4 palette profile");
    doc.profile = static_cast<Profile>(profileIndex);
    if (!readDimensions(w_, h_))
        return false;
    doc.width = w_;
    doc.height = h_;
    xBits_ = coordinateBits(w_);
    yBits_ = coordinateBits(h_);
    scalarBits_ = scalarBitsFor(w_, h_);

    // White and black are the defaults, so they come first in the palette.
    int32_t defaultBackground = localColorFromEntry(detail::whiteEntry(doc.profile));
    doc.background = r_.readBit() ? optionalLocalColor() : defaultBackground;
    Style current;
    current.stroke = localColorFromEntry(detail::blackEntry(doc.profile));
    doc.initialStyle = current;
    TextState text;
    text.fontSize = std::max(1, (w_ * 12) / 100);
    std::vector<Figure> history;

    auto addFigure = [&](Figure &&f) {
        if (!validateFigure(f))
            return false;
        if (f.type != FigureType::Raster)
            history.push_back(f);
        doc.figures.push_back(std::move(f));
        return true;
    };

    while (r_.ok()) {
        // Fewer bits than an opcode at a top-level command boundary is an
        // implied END; finish() then checks they are zero.
        if (r_.remainingBits() < static_cast<size_t>(kOpBits))
            break;
        uint32_t op = r_.readBits(kOpBits);
        if (op == kOpEnd)
            break;
        switch (op) {
        case kOpSetFill:
            current.fill = optionalLocalColor();
            break;
        case kOpSetStroke:
            current.stroke = optionalLocalColor();
            break;
        case kOpSetStrokeWidth:
            current.strokeWidth = static_cast<int32_t>(r_.readBits(scalarBits_)) + 1;
            break;
        case kOpRepeatLast:
        case kOpRepeatShort: {
            if (history.empty())
                return e_.invalid("im4 repeat has no previous figure");
            int dx, dy;
            if (op == kOpRepeatLast) {
                dx = zigZagDecode(r_.readBits(xBits_ + 1));
                dy = zigZagDecode(r_.readBits(yBits_ + 1));
            } else {
                int shortBits = kDeltaWidths[r_.readBits(2)];
                dx = zigZagDecode(r_.readBits(shortBits));
                dy = zigZagDecode(r_.readBits(shortBits));
            }
            if (!r_.ok())
                return false;
            if (!count(history.back()))
                return false;
            Figure f = history.back();
            translate(f, dx, dy);
            withStyle(f, current);
            if (!addFigure(std::move(f)))
                return false;
            break;
        }
        case kOpExtended: {
            ExtResult result;
            if (!readExtended(current, history, doc.mode == Mode::Mixed, text, result))
                return false;
            current = result.style;
            if (result.setsText) {
                text.align = result.text.align;
                text.fontSize = result.text.fontSize;
            }
            if (result.setsFont)
                text.font = result.text.font;
            for (Figure &f : result.figures)
                if (!addFigure(std::move(f)))
                    return false;
            break;
        }
        default: {
            Figure f;
            if (!readFigure(static_cast<int>(op), current, f) || !count(f))
                return false;
            if (!addFigure(std::move(f)))
                return false;
        }
        }
    }
    if (!r_.ok())
        return false;
    if (doc.mode == Mode::Mixed &&
        std::none_of(doc.figures.begin(), doc.figures.end(), [](const Figure &f) { return f.type == FigureType::Raster; }))
        return e_.invalid("im4 mixed document has no raster layers");
    if (r_.remainingBits() >= 8)
        return e_.invalid("Bytes after the im4 document");
    return r_.finish();
}

} // namespace

Result decode(const uint8_t *bytes, size_t length, Document &out)
{
    out = Document();
    ErrorSink errors;
    Decoder decoder(bytes, length, errors);
    if (!decoder.run(out) && errors.ok())
        errors.invalid("Invalid im4 document");
    if (!errors.ok())
        out = Document();
    return errors.result;
}

} // namespace im4
