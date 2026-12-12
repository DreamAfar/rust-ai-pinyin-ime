"""按逻辑坐标点击设置窗口（自动换算到物理像素）。

用法：
    python scripts/click_settings.py <lx> <ly> [...]
"""

import ctypes
import ctypes.wintypes as wt
import sys
import time

u32 = ctypes.windll.user32
u32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))


def find_settings():
    found = []

    @ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)
    def cb(h, _):
        if u32.IsWindowVisible(h):
            buf = ctypes.create_unicode_buffer(256)
            u32.GetClassNameW(h, buf, 256)
            if buf.value == "RustAiGlobalImeSettingsWinV1":
                found.append(h)
        return True

    u32.EnumWindows(cb, 0)
    return found[0] if found else None


def client_origin(hwnd):
    pt = wt.POINT(0, 0)
    u32.ClientToScreen(hwnd, ctypes.byref(pt))
    return pt.x, pt.y


def click(x, y):
    u32.SetCursorPos(int(x), int(y))
    time.sleep(0.12)
    u32.mouse_event(0x0002, 0, 0, 0, 0)
    time.sleep(0.05)
    u32.mouse_event(0x0004, 0, 0, 0, 0)
    time.sleep(0.45)


if __name__ == "__main__":
    hwnd = find_settings()
    if not hwnd:
        raise SystemExit("设置窗口没开")
    # 只调 SetForegroundWindow 时，系统可能拒绝把窗口提到最前（前台锁定），
    # 结果点击全落到挡在上面的浏览器窗口上。这里先临时置顶再取消置顶，强制提升。
    SW_RESTORE = 9
    HWND_TOPMOST = -1
    HWND_NOTOPMOST = -2
    SWP_NOSIZE = 0x0001
    SWP_NOMOVE = 0x0002
    SWP_SHOWWINDOW = 0x0040
    flags = SWP_NOSIZE | SWP_NOMOVE | SWP_SHOWWINDOW
    u32.ShowWindow(hwnd, SW_RESTORE)
    u32.SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0, flags)
    u32.SetWindowPos(hwnd, HWND_NOTOPMOST, 0, 0, 0, 0, flags)
    u32.BringWindowToTop(hwnd)
    u32.SetForegroundWindow(hwnd)
    time.sleep(0.8)
    ox, oy = client_origin(hwnd)
    scale = 2  # 本机 DPI 200%
    vals = [int(v) for v in sys.argv[1:]]
    for i in range(0, len(vals), 2):
        lx, ly = vals[i], vals[i + 1]
        print(f"click logical ({lx},{ly}) -> physical ({ox + lx * scale},{oy + ly * scale})")
        click(ox + lx * scale, oy + ly * scale)
