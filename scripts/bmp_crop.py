"""把 32 位 BMP 裁剪 + 降采样成 24 位彩色 BMP（保留颜色，便于核对主题色）。

用法：
    python scripts/bmp_crop.py <输入.bmp> <输出.bmp> [scale] [x y w h]
"""

import struct
import sys


def main():
    src, dst = sys.argv[1], sys.argv[2]
    scale = int(sys.argv[3]) if len(sys.argv) > 3 else 1
    crop = [int(v) for v in sys.argv[4:8]] if len(sys.argv) > 7 else None

    d = open(src, "rb").read()
    off = struct.unpack_from("<I", d, 10)[0]
    w, h = struct.unpack_from("<ii", d, 18)
    bpp = struct.unpack_from("<H", d, 28)[0]
    assert bpp == 32, f"只支持 32 位 BMP，实际 {bpp}"
    topdown = h < 0
    h = abs(h)
    stride = w * 4

    cx, cy, cw, ch = crop if crop else (0, 0, w, h)
    cw = min(cw, w - cx)
    ch = min(ch, h - cy)
    nw, nh = max(1, cw // scale), max(1, ch // scale)

    out = bytearray()
    for y in range(nh):
        row = bytearray()
        for x in range(nw):
            sx, sy = cx + x * scale, cy + y * scale
            srow = sy if topdown else (h - 1 - sy)
            i = off + srow * stride + sx * 4
            row += bytes((d[i], d[i + 1], d[i + 2]))
        if len(row) % 4:
            row += b"\x00" * (4 - len(row) % 4)
        out += row

    fh = b"BM" + struct.pack("<IHHI", 14 + 40 + len(out), 0, 0, 14 + 40)
    info = struct.pack("<IiiHHIIiiII", 40, nw, -nh, 1, 24, 0, len(out), 2835, 2835, 0, 0)
    open(dst, "wb").write(fh + info + bytes(out))
    print(nw, nh)


main()
