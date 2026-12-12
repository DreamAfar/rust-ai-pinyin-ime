"""把 32 位 BMP 转成较小的 24 位 BMP（保留亮度），并可裁剪区域。

用法：
    python scripts/bmp_scale.py <输入.bmp> <输出.bmp> [scale] [x y w h]
"""

import struct
import sys


def load(path):
    d = open(path, "rb").read()
    off = struct.unpack_from("<I", d, 10)[0]
    w, h = struct.unpack_from("<ii", d, 18)
    bpp = struct.unpack_from("<H", d, 28)[0]
    return d, off, w, abs(h), h < 0, bpp


def main():
    src, dst = sys.argv[1], sys.argv[2]
    scale = int(sys.argv[3]) if len(sys.argv) > 3 else 2
    crop = [int(v) for v in sys.argv[4:8]] if len(sys.argv) > 7 else None

    d, off, w, h, topdown, bpp = load(src)
    assert bpp == 32, f"只支持 32 位 BMP，实际 {bpp}"
    stride = w * 4

    def px(x, y):
        row = y if topdown else (h - 1 - y)
        i = off + row * stride + x * 4
        b, g, r = d[i], d[i + 1], d[i + 2]
        return (r * 299 + g * 587 + b * 114) // 1000

    if crop:
        cx, cy, cw, ch = crop
    else:
        cx, cy, cw, ch = 0, 0, w, h
    cw = min(cw, w - cx)
    ch = min(ch, h - cy)

    nw, nh = cw // scale, ch // scale
    out = bytearray()
    for y in range(nh):
        row = bytearray()
        for x in range(nw):
            v = px(cx + x * scale, cy + y * scale)
            row += bytes((v, v, v))
        if len(row) % 4:
            row += b"\x00" * (4 - len(row) % 4)
        out += row

    fh = b"BM" + struct.pack("<IHHI", 14 + 40 + len(out), 0, 0, 14 + 40)
    info = struct.pack("<IiiHHIIiiII", 40, nw, -nh, 1, 24, 0, len(out), 2835, 2835, 0, 0)
    open(dst, "wb").write(fh + info + bytes(out))
    print(nw, nh)


main()
