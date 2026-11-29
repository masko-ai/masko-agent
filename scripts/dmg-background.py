#!/usr/bin/env python3
"""Generate branded DMG installer background for Masko.

Output: 1280x840 PNG (2x Retina for a 640x420 Finder window).
Uses Pillow when available and falls back to a small stdlib PNG writer so
release builds do not depend on globally installed Python packages.
"""
import struct
import sys
import zlib

try:
    from PIL import Image, ImageDraw
except ModuleNotFoundError:
    Image = None
    ImageDraw = None

W, H = 1280, 840

# Brand palette
BG = (250, 249, 247)  # #faf9f7 warm cream
ARROW = (209, 204, 199)  # subtle warm gray


def main(output_path):
    if Image is None:
        write_background_without_pillow(output_path)
        return

    img = Image.new("RGB", (W, H), BG)
    draw = ImageDraw.Draw(img)

    # Dashed arrow between icon positions
    # Finder icon positions at 1x: app (160, 200), Applications (480, 200)
    # At 2x pixels: centers at (320, 400) and (960, 400)
    # PIL origin is top-left, so y = 200*2 = 400
    y = 400
    x_start = 440
    x_end = 840

    # Dashed line
    dash_len, gap_len = 12, 8
    x = x_start
    while x < x_end:
        x2 = min(x + dash_len, x_end)
        draw.line([(x, y), (x2, y)], fill=ARROW, width=3)
        x += dash_len + gap_len

    # Arrowhead
    draw.polygon(
        [(x_end, y), (x_end - 16, y - 9), (x_end - 16, y + 9)],
        fill=ARROW,
    )

    img.save(output_path, "PNG")


def write_background_without_pillow(output_path):
    pixels = bytearray(BG * W * H)

    def set_pixel(x, y, color):
        if 0 <= x < W and 0 <= y < H:
            offset = (y * W + x) * 3
            pixels[offset : offset + 3] = bytes(color)

    def rect(x0, y0, x1, y1, color):
        for y in range(max(0, y0), min(H, y1)):
            for x in range(max(0, x0), min(W, x1)):
                set_pixel(x, y, color)

    y = 400
    x_start = 440
    x_end = 840
    dash_len, gap_len = 12, 8
    x = x_start
    while x < x_end:
        rect(x, y - 1, min(x + dash_len, x_end), y + 2, ARROW)
        x += dash_len + gap_len

    for dx in range(16):
        half_height = max(1, 9 - dx // 2)
        rect(x_end - dx, y - half_height, x_end - dx + 1, y + half_height + 1, ARROW)

    write_png(output_path, W, H, pixels)


def write_png(path, width, height, rgb_pixels):
    def chunk(kind, data):
        payload = kind + data
        return struct.pack(">I", len(data)) + payload + struct.pack(">I", zlib.crc32(payload) & 0xFFFFFFFF)

    rows = bytearray()
    stride = width * 3
    for y in range(height):
        rows.append(0)
        start = y * stride
        rows.extend(rgb_pixels[start : start + stride])

    with open(path, "wb") as file:
        file.write(b"\x89PNG\r\n\x1a\n")
        file.write(chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)))
        file.write(chunk(b"IDAT", zlib.compress(bytes(rows), level=9)))
        file.write(chunk(b"IEND", b""))


if __name__ == "__main__":
    main(sys.argv[1])
