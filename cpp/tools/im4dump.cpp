// Reads one case per line on stdin and prints one JSON line per case, in the
// Dart library's Im4Json shape, for the conformance runner:
//   im4dump doc      lines: <hex document>
//   im4dump raster   lines: <profile index> <hex body>
//   im4dump txt      lines: <bit length> <hex bits>
// Failures print {"ok":false,"kind":"invalid"|"unsupported","message":...}.
#include "../src/raster.h"
#include "../src/txt.h"
#include "im4/im4.h"
#include <cstdio>
#include <cstring>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>

using namespace im4;

namespace
{

const char *const kProfiles[] = {"mono",           "master4",          "master8",          "master16",
                                 "master32",       "master64",         "grayscale16",      "grayscale32",
                                 "grayscale8",     "dynamicGlobal8",   "dynamicGlobal16",  "dynamicGlobal32",
                                 "dynamicGlobal64", "dynamicGlobal128", "dynamicGlobal256", "dynamicGlobal512",
                                 "rgb4096"};
const char *const kModes[] = {"vector", "mixed", "raster", "reserved"};
const char *const kAligns[] = {"left", "center", "right"};
const char *const kFamilies[] = {"sans", "serif", "monospace"};

std::vector<uint8_t> fromHex(const std::string &hex)
{
    std::vector<uint8_t> out;
    for (size_t i = 0; i + 1 < hex.size(); i += 2)
        out.push_back(static_cast<uint8_t>(std::stoul(hex.substr(i, 2), nullptr, 16)));
    return out;
}

std::string quote(const std::string &s)
{
    std::string out = "\"";
    for (unsigned char c : s) {
        if (c == '"' || c == '\\') {
            out += '\\';
            out += static_cast<char>(c);
        } else if (c < 0x20) {
            char buf[8];
            std::snprintf(buf, sizeof buf, "\\u%04x", c);
            out += buf;
        } else {
            out += static_cast<char>(c);
        }
    }
    return out + "\"";
}

std::string opt(int32_t v) { return v == kNone ? "null" : std::to_string(v); }
std::string point(const Point &p) { return "[" + std::to_string(p.x) + "," + std::to_string(p.y) + "]"; }

std::string style(const Style &s)
{
    return "{\"fill\":" + opt(s.fill) + ",\"stroke\":" + opt(s.stroke) + ",\"strokeWidth\":" + std::to_string(s.strokeWidth) + "}";
}

std::string figure(const Figure &f);

std::string figures(const std::vector<Figure> &list)
{
    std::string out = "[";
    for (size_t i = 0; i < list.size(); i++)
        out += (i ? "," : "") + figure(list[i]);
    return out + "]";
}

std::string figure(const Figure &f)
{
    std::string o = "{";
    switch (f.type) {
    case FigureType::Dot:
        o += "\"type\":\"dot\",\"point\":" + point(f.p[0]);
        break;
    case FigureType::Line:
        o += "\"type\":\"line\",\"start\":" + point(f.p[0]) + ",\"end\":" + point(f.p[1]);
        break;
    case FigureType::Rect:
    case FigureType::Ellipse:
        o += std::string("\"type\":\"") + (f.type == FigureType::Rect ? "rect" : "ellipse") + "\",\"first\":" + point(f.p[0]) +
             ",\"second\":" + point(f.p[1]) + ",\"third\":" + point(f.p[2]);
        break;
    case FigureType::Path: {
        o += "\"type\":\"path\",\"points\":[";
        for (size_t i = 0; i < f.points.size(); i++)
            o += (i ? "," : "") + point(f.points[i]);
        o += std::string("],\"closed\":") + (f.closed ? "true" : "false");
        break;
    }
    case FigureType::Wave:
        o += "\"type\":\"wave\",\"start\":" + point(f.p[0]) + ",\"end\":" + point(f.p[1]) + ",\"depth\":" + std::to_string(f.depth) +
             ",\"closed\":" + (f.closed ? "true" : "false");
        break;
    case FigureType::Text:
        o += "\"type\":\"text\",\"origin\":" + point(f.origin) + ",\"width\":" + opt(f.width) +
             ",\"fontSize\":" + std::to_string(f.fontSize) + ",\"align\":\"" + kAligns[static_cast<int>(f.align)] +
             "\",\"text\":" + quote(f.text);
        if (f.font.family != FontFamily::Sans || f.font.bold || f.font.italic)
            o += std::string(",\"font\":{\"family\":\"") + kFamilies[static_cast<int>(f.font.family)] + "\",\"bold\":" +
                 (f.font.bold ? "true" : "false") + ",\"italic\":" + (f.font.italic ? "true" : "false") + "}";
        break;
    case FigureType::Raster: {
        o += "\"type\":\"raster\",\"x\":" + std::to_string(f.x) + ",\"y\":" + std::to_string(f.y) +
             ",\"width\":" + std::to_string(f.width) + ",\"height\":" + std::to_string(f.height) + ",\"pixels\":[";
        for (size_t i = 0; i < f.pixels.size(); i++)
            o += (i ? "," : "") + std::to_string(f.pixels[i]);
        o += "],\"transparent\":" + opt(f.transparent);
        break;
    }
    case FigureType::Group:
        o += "\"type\":\"group\",\"figures\":" + figures(f.children);
        break;
    }
    if (f.type != FigureType::Raster)
        o += ",\"style\":" + style(f.style);
    if (!f.visible)
        o += ",\"visible\":false";
    return o + "}";
}

std::string failure(const Result &r)
{
    return std::string("{\"ok\":false,\"kind\":\"") + (r.status == Status::Unsupported ? "unsupported" : "invalid") +
           "\",\"message\":" + quote(r.message) + "}";
}

std::string document(const Document &d)
{
    std::string o = std::string("{\"mode\":\"") + kModes[static_cast<int>(d.mode)] + "\",\"width\":" + std::to_string(d.width) +
                    ",\"height\":" + std::to_string(d.height) + ",\"profile\":\"" + kProfiles[static_cast<int>(d.profile)] +
                    "\",\"palette\":[";
    for (size_t i = 0; i < d.palette.size(); i++)
        o += (i ? "," : "") + std::to_string(d.palette[i]);
    return o + "],\"background\":" + opt(d.background) + ",\"initialStyle\":" + style(d.initialStyle) +
           ",\"figures\":" + figures(d.figures) + "}";
}

} // namespace

int main(int argc, char **argv)
{
    std::string mode = argc > 1 ? argv[1] : "doc";
    std::string line;
    while (std::getline(std::cin, line)) {
        std::istringstream in(line);
        if (mode == "doc") {
            std::string hex;
            in >> hex;
            auto bytes = fromHex(hex);
            Document doc;
            Result r = decode(bytes.data(), bytes.size(), doc);
            std::cout << (r.ok() ? "{\"ok\":true,\"document\":" + document(doc) + "}" : failure(r)) << "\n";
        } else if (mode == "raster") {
            int profile;
            std::string hex;
            in >> profile >> hex;
            auto body = fromHex(hex);
            detail::ErrorSink errors;
            detail::RasterImage image;
            detail::decodeRasterBody(body.data(), body.size(), static_cast<Profile>(profile), image, errors);
            if (!errors.ok()) {
                std::cout << failure(errors.result) << "\n";
                continue;
            }
            std::string o = "{\"ok\":true,\"width\":" + std::to_string(image.width) + ",\"height\":" + std::to_string(image.height) +
                            ",\"pixels\":[";
            for (size_t i = 0; i < image.pixels.size(); i++)
                o += (i ? "," : "") + std::to_string(image.pixels[i]);
            std::cout << o << "],\"transparent\":" << opt(image.transparent) << "}\n";
        } else if (mode == "txt") {
            size_t bitLength;
            std::string hex;
            in >> bitLength >> hex;
            auto bits = fromHex(hex);
            detail::ErrorSink errors;
            std::string text;
            detail::decodeTxt(bits.data(), bitLength, text, errors);
            std::cout << (errors.ok() ? "{\"ok\":true,\"text\":" + quote(text) + "}" : failure(errors.result)) << "\n";
        } else {
            std::cerr << "unknown mode " << mode << "\n";
            return 2;
        }
        std::cout.flush();
    }
    return 0;
}
