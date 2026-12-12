"""抓取指定标题的窗口到 BMP（纯 ctypes，不依赖 PIL）。

用法：
    python scripts/shot_win.py <输出文件.bmp> [窗口标题子串]
"""

import ctypes
import ctypes.wintypes as wt
import struct
import sys
import time

u32 = ctypes.windll.user32
g32 = ctypes.windll.gdi32

u32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))

PW_RENDERFULLCONTENT = 0x00000002


def find_window(substr: str, cls: str = ""):
    found = []

    @ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)
    def cb(hwnd, _):
        if not u32.IsWindowVisible(hwnd):
            return True
        if cls:
            buf = ctypes.create_unicode_buffer(256)
            u32.GetClassNameW(hwnd, buf, 256)
            if buf.value != cls:
                return True
        n = u32.GetWindowTextLengthW(hwnd)
        if n == 0 and not cls:
            return True
        buf = ctypes.create_unicode_buffer(n + 1)
        u32.GetWindowTextW(hwnd, buf, n + 1)
        if substr in buf.value:
            found.append(hwnd)
        return True

    u32.EnumWindows(cb, 0)
    return found[0] if found else None


def capture(hwnd, path):
    rect = wt.RECT()
    u32.GetWindowRect(hwnd, ctypes.byref(rect))
    w = rect.right - rect.left
    h = rect.bottom - rect.top
    if w <= 0 or h <= 0:
        raise SystemExit("窗口尺寸无效")

    hdc_screen = u32.GetDC(0)
    hdc = g32.CreateCompatibleDC(hdc_screen)
    hbm = g32.CreateCompatibleBitmap(hdc_screen, w, h)
    g32.SelectObject(hdc, hbm)
    ok = u32.PrintWindow(hwnd, hdc, PW_RENDERFULLCONTENT)

    class BITMAPINFOHEADER(ctypes.Structure):
        _fields_ = [
            ("biSize", wt.DWORD),
            ("biWidth", wt.LONG),
            ("biHeight", wt.LONG),
            ("biPlanes", wt.WORD),
            ("biBitCount", wt.WORD),
            ("biCompression", wt.DWORD),
            ("biSizeImage", wt.DWORD),
            ("biXPelsPerMeter", wt.LONG),
            ("biYPelsPerMeter", wt.LONG),
            ("biClrUsed", wt.DWORD),
            ("biClrImportant", wt.DWORD),
        ]

    bi = BITMAPINFOHEADER()
    bi.biSize = ctypes.sizeof(BITMAPINFOHEADER)
    bi.biWidth = w
    bi.biHeight = -h  # top-down
    bi.biPlanes = 1
    bi.biBitCount = 32
    bi.biCompression = 0

    stride = w * 4
    buf = ctypes.create_string_buffer(stride * h)
    g32.GetDIBits(hdc, hbm, 0, h, buf, ctypes.byref(bi), 0)

    file_header = b"BM" + struct.pack("<IHHI", 14 + 40 + len(buf), 0, 0, 14 + 40)
    info = struct.pack(
        "<IiiHHIIiiII",
        40,
        w,
        -h,
        1,
        32,
        0,
        len(buf),
        2835,
        2835,
        0,
        0,
    )
    with open(path, "wb") as f:
        f.write(file_header)
        f.write(info)
        f.write(buf.raw)

    g32.DeleteObject(hbm)
    g32.DeleteDC(hdc)
    u32.ReleaseDC(0, hdc_screen)
    print(f"PrintWindow={ok} size={w}x{h} -> {path}")


if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else "shot.bmp"
    title = sys.argv[2] if len(sys.argv) > 2 else "设置"
    cls = sys.argv[3] if len(sys.argv) > 3 else ""
    hwnd = find_window(title, cls)
    if not hwnd:
        raise SystemExit(f"没找到标题含「{title}」的窗口")
    time.sleep(0.3)
    capture(hwnd, out)
