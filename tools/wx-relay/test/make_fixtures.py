"""Writes test/fixtures.json from independent sources: PacketMedia bytes from
the protobuf code generated from packet_media.proto, and PNG images built
here with every row filter, decoded by Pillow.

Usage: python make_fixtures.py <dir with generated meshtastic/packet_media_pb2.py> > fixtures.json
"""
import base64
import io
import json
import struct
import sys
import zlib

sys.path.insert(0, sys.argv[1])
from meshtastic import packet_media_pb2 as pm  # noqa: E402
from PIL import Image  # noqa: E402

im4 = bytes(range(180))
cases = {
    "im4 only": pm.PacketMedia(im4=b"\x08\x0f\x12\x02"),
    "im4 + area": pm.PacketMedia(im4=im4, im4_area=pm.MapArea(north_i=349500000, west_i=-988500000, east_i=-979500000)),
    "im4 + base + area": pm.PacketMedia(
        im4=im4[:150], im4_base=0xC5F7BAF2,
        im4_area=pm.MapArea(north_i=-337000000, west_i=1790000000, east_i=-1790000000)),
}
packets = {k: v.SerializeToString().hex() for k, v in cases.items()}


def chunk(t, d):
    return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)


def png(width, height, colour, rows, extra=b""):
    """A PNG whose rows use the given filters (0 none .. 4 Paeth)."""
    ch = {0: 1, 2: 3, 3: 1, 6: 4}[colour]
    raw = b""
    prev = bytes(width * ch)
    for f, line in rows:
        out = bytearray()
        for i, v in enumerate(line):
            a = line[i - ch] if i >= ch else 0
            b = prev[i]
            c = prev[i - ch] if i >= ch else 0
            if f == 0:
                p = 0
            elif f == 1:
                p = a
            elif f == 2:
                p = b
            elif f == 3:
                p = (a + b) // 2
            else:
                pp = a + b - c
                pa, pb, pc = abs(pp - a), abs(pp - b), abs(pp - c)
                p = a if pa <= pb and pa <= pc else (b if pb <= pc else c)
            out.append((v - p) & 0xFF)
        raw += bytes([f]) + bytes(out)
        prev = line
    ihdr = struct.pack(">IIBBBBB", width, height, 8, colour, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + extra
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def pixels(data):
    return list(Image.open(io.BytesIO(data)).convert("RGBA").tobytes())


W, H = 7, 5
rows = [(f, bytes((x * 37 + y * 91 + k * 53 + f * 17) % 256 for x in range(W) for k in range(4)))
        for y, f in enumerate([0, 1, 2, 3, 4])]
rgba = png(W, H, 6, rows)
plte = bytes([0, 0, 0, 10, 20, 30, 200, 100, 50, 255, 255, 255])
extra = (chunk(b"tEXt", b"gentime\x002026-12-17T16:48:43.382534Z") + chunk(b"PLTE", plte)
         + chunk(b"tRNS", bytes([0])))
idx_rows = [(f, bytes((x + y + f) % 4 for x in range(5))) for y, f in enumerate([4, 3, 2, 1])]
indexed = png(5, 4, 3, idx_rows, extra)
# A Paeth tie: left 10, above 25, above-left 20 gives equal distances to the
# left and above-left pixels; the spec picks the left one.
grey = png(2, 2, 0, [(0, bytes([20, 25])), (4, bytes([10, 77]))])
json.dump({"packets": packets, "png": {
    "grey": {"b64": base64.b64encode(grey).decode(), "width": 2, "height": 2, "pixels": pixels(grey)},
    "rgba": {"b64": base64.b64encode(rgba).decode(), "width": W, "height": H, "pixels": pixels(rgba)},
    "indexed": {"b64": base64.b64encode(indexed).decode(), "width": 5, "height": 4,
                "pixels": pixels(indexed), "palette": list(plte)},
}}, sys.stdout)
