#!/usr/bin/env python3
"""生成 App 图标（1024x1024）：深色底 + 橙色指纹同心弧。纯标准库实现。"""
import math
import struct
import zlib
import os

SIZE = 1024
CX = CY = SIZE / 2.0

RINGS = [
    (118, 19, 20),
    (206, 19, 150),
    (294, 19, 265),
    (382, 19, 55),
    (470, 19, 195),
]


def smoothstep(edge0, edge1, x):
    if edge1 == edge0:
        return 0.0
    t = max(0.0, min(1.0, (x - edge0) / (edge1 - edge0)))
    return t * t * (3 - 2 * t)


def lerp_color(c1, c2, t):
    return tuple(int(round(a + (b - a) * t)) for a, b in zip(c1, c2))


def angle_diff(a, b):
    d = (a - b) % 360.0
    if d > 180.0:
        d = 360.0 - d
    return d


def main():
    left = (255, 158, 94)
    right = (226, 32, 24)
    pixels = bytearray()
    for y in range(SIZE):
        pixels.append(0)  # PNG filter 0
        for x in range(SIZE):
            dx = (x + 0.5) - CX
            dy = (y + 0.5) - CY
            r = math.hypot(dx, dy)
            theta = math.degrees(math.atan2(dy, dx)) % 360.0

            # 背景：垂直渐变 + 中心高光
            t_bg = (y / SIZE) ** 0.9
            bg = lerp_color((22, 27, 38), (5, 7, 11), t_bg)
            glow = max(0.0, 1.0 - r / (SIZE * 0.85)) ** 2.6
            bg = tuple(min(255, int(c + glow * 26)) for c in bg)

            color = bg
            best = 0.0
            for radius, half_width, gap_center in RINGS:
                d = abs(r - radius)
                band = 1.0 - smoothstep(half_width - 2.0, half_width + 1.5, d)
                if band <= 0.0:
                    continue
                gap = smoothstep(16.0, 34.0, angle_diff(theta, gap_center))
                a = band * gap
                if a > best:
                    best = a
            if best > 0:
                t = max(0.0, min(1.0, (r - 120.0) / 420.0))
                color = lerp_color(left, right, t)

            # 中心点
            if r < 64.0:
                a = 1.0 - smoothstep(52.0, 64.0, r)
                color = lerp_color(color, lerp_color(left, right, 0.5), a)

            pixels.extend((color[0], color[1], color[2], 255))

    def chunk(tag: bytes, data: bytes) -> bytes:
        return (
            struct.pack(">I", len(data))
            + tag
            + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        )

    raw = zlib.compress(bytes(pixels), 9)
    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", SIZE, SIZE, 8, 6, 0, 0, 0))
    png += chunk(b"IDAT", raw)
    png += chunk(b"IEND", b"")

    out = os.path.join(
        os.path.dirname(__file__),
        "..",
        "Resources",
        "Assets.xcassets",
        "AppIcon.appiconset",
        "icon-1024.png",
    )
    out = os.path.abspath(out)
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "wb") as fh:
        fh.write(png)
    print("wrote", out, len(png), "bytes")


if __name__ == "__main__":
    main()
