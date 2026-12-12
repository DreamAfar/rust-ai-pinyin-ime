"""向当前前台窗口发送按键（用于验证候选窗渲染）。

用法：
    python scripts/type_keys.py <文本> [间隔毫秒]
"""

import ctypes
import ctypes.wintypes as wt
import sys
import time

u32 = ctypes.windll.user32
u32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))

INPUT_KEYBOARD = 1
KEYEVENTF_KEYUP = 0x0002
KEYEVENTF_SCANCODE = 0x0008


class KEYBDINPUT(ctypes.Structure):
    _fields_ = [
        ("wVk", wt.WORD),
        ("wScan", wt.WORD),
        ("dwFlags", wt.DWORD),
        ("time", wt.DWORD),
        ("dwExtraInfo", ctypes.POINTER(ctypes.c_ulong)),
    ]


class _INPUTunion(ctypes.Union):
    _fields_ = [("ki", KEYBDINPUT), ("padding", ctypes.c_byte * 32)]


class INPUT(ctypes.Structure):
    _fields_ = [("type", wt.DWORD), ("u", _INPUTunion)]


def tap(vk, scan):
    for flags in (KEYEVENTF_SCANCODE, KEYEVENTF_SCANCODE | KEYEVENTF_KEYUP):
        inp = INPUT(type=INPUT_KEYBOARD)
        inp.u.ki = KEYBDINPUT(0, scan, flags, 0, None)
        u32.SendInput(1, ctypes.byref(inp), ctypes.sizeof(INPUT))
        time.sleep(0.012)


if __name__ == "__main__":
    text = sys.argv[1]
    gap = int(sys.argv[2]) / 1000.0 if len(sys.argv) > 2 else 0.09
    for ch in text:
        vk = u32.VkKeyScanW(ord(ch)) & 0xFF
        scan = u32.MapVirtualKeyW(vk, 0)
        tap(vk, scan)
        time.sleep(gap)
    print("typed", text)
