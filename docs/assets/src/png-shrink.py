#!/usr/bin/env python3
"""Shrinks an 8-bit RGBA PNG by an integer factor, averaging each block of pixels.

    png-shrink.py SOURCE FACTOR TARGET

Headless Chrome will not open a window as small as an extension icon (it renders a larger
page and the screenshot shows only part of it), so the small icon is made from the 512 px
one instead. Averaging in premultiplied alpha keeps the rounded edges free of dark fringes.
Standard library only, like the rest of the project.
"""

import struct
import sys
import zlib


def read_rgba(path):
    with open(path, "rb") as fh:
        data = fh.read()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        sys.exit("%s: not a PNG" % path)
    pos, idat = 8, b""
    while pos < len(data):
        length, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + length]
        if kind == b"IHDR":
            width, height, depth, color, _, _, interlace = struct.unpack(">IIBBBBB", body)
            if (depth, color, interlace) != (8, 6, 0):
                sys.exit("%s: only 8-bit RGBA, non-interlaced PNGs are supported" % path)
        elif kind == b"IDAT":
            idat += body
        pos += 12 + length

    raw, stride, bpp = zlib.decompress(idat), width * 4, 4
    rows, prev = [], bytearray(stride)
    for y in range(height):
        start = y * (stride + 1)
        kind, line = raw[start], bytearray(raw[start + 1:start + 1 + stride])
        for x in range(stride):
            left = line[x - bpp] if x >= bpp else 0
            up = prev[x]
            corner = prev[x - bpp] if x >= bpp else 0
            if kind == 1:
                line[x] = (line[x] + left) & 0xFF
            elif kind == 2:
                line[x] = (line[x] + up) & 0xFF
            elif kind == 3:
                line[x] = (line[x] + (left + up) // 2) & 0xFF
            elif kind == 4:
                p = left + up - corner
                pa, pb, pc = abs(p - left), abs(p - up), abs(p - corner)
                pred = left if pa <= pb and pa <= pc else (up if pb <= pc else corner)
                line[x] = (line[x] + pred) & 0xFF
        rows.append(line)
        prev = line
    return width, height, rows


def shrink(width, height, rows, factor):
    out = []
    for oy in range(height // factor):
        line = bytearray()
        for ox in range(width // factor):
            r = g = b = a = 0
            for y in range(oy * factor, oy * factor + factor):
                row = rows[y]
                for x in range(ox * factor, ox * factor + factor):
                    pa = row[x * 4 + 3]
                    r += row[x * 4] * pa
                    g += row[x * 4 + 1] * pa
                    b += row[x * 4 + 2] * pa
                    a += pa
            if a:
                line += bytes((r // a, g // a, b // a, a // (factor * factor)))
            else:
                line += b"\0\0\0\0"
        out.append(line)
    return width // factor, height // factor, out


def write_rgba(path, width, height, rows):
    def chunk(kind, body):
        return (struct.pack(">I", len(body)) + kind + body
                + struct.pack(">I", zlib.crc32(kind + body) & 0xFFFFFFFF))

    raw = b"".join(b"\0" + bytes(row) for row in rows)
    with open(path, "wb") as fh:
        fh.write(b"\x89PNG\r\n\x1a\n")
        fh.write(chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)))
        fh.write(chunk(b"IDAT", zlib.compress(raw, 9)))
        fh.write(chunk(b"IEND", b""))


def main(argv):
    if len(argv) != 4 or not argv[2].isdigit() or int(argv[2]) < 1:
        sys.exit(__doc__)
    width, height, rows = read_rgba(argv[1])
    write_rgba(argv[3], *shrink(width, height, rows, int(argv[2])))


if __name__ == "__main__":
    main(sys.argv)
