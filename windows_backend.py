"""Windows 交易端的窗口、截图和按键实现。

只使用标准库 ctypes 和 numpy，不需要 pywin32 / Xlib / 管理员权限（只要当前
桌面和游戏窗口在同一会话里）。接口沿用 mac_backend.py：

    Keyboard().wow_focused()      游戏窗口是否在最前台
    Keyboard().tap("F8")          只给魔兽窗口发一次按键
    win_rect()                    游戏客户区的屏幕坐标 (x, y, w, h)
    grab(x, y, w, h)              截屏幕一块，返回 (h, w, 3) 的 RGB int16 数组

坐标全部是物理像素。模块导入时启用 Per-Monitor DPI awareness，避免 Windows
显示缩放让截图和插件绘制的信号块错位。这里不包含听声钓鱼功能。
"""
from __future__ import annotations

import ctypes
import os
import random
import sys
import time
from ctypes import wintypes

import numpy as np

if sys.platform != "win32":
    raise RuntimeError("windows_backend 只能在 Windows 上使用")

user32 = ctypes.WinDLL("user32", use_last_error=True)
gdi32 = ctypes.WinDLL("gdi32", use_last_error=True)
kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)

WOW_PROCESS_NAMES = {
    "wow.exe", "wow-64.exe", "wowclassic.exe", "wowclassic-64.exe",
}
TITLE_HINTS = ("world of warcraft", "魔兽世界", "魔獸世界")
PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
INPUT_KEYBOARD = 1
KEYEVENTF_KEYUP = 0x0002
KEYEVENTF_EXTENDEDKEY = 0x0001
KEYEVENTF_SCANCODE = 0x0008
SRCCOPY = 0x00CC0020
DIB_RGB_COLORS = 0
ULONG_PTR = ctypes.c_size_t


# ---------------------------------------------------------------- DPI awareness
def _enable_dpi_awareness():
    """尽早启用 Per-Monitor DPI v2；老系统退回 shcore / SetProcessDPIAware。"""
    try:
        fn = user32.SetProcessDpiAwarenessContext
        fn.argtypes = [ctypes.c_void_p]
        fn.restype = wintypes.BOOL
        if fn(ctypes.c_void_p(-4)):          # DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2
            return
    except (AttributeError, OSError):
        pass
    try:
        fn = ctypes.WinDLL("shcore").SetProcessDpiAwareness
        fn.argtypes = [ctypes.c_int]
        fn.restype = ctypes.c_long
        if fn(2) in (0, -2147024891):        # S_OK 或 ERROR_ACCESS_DENIED（已经设置过）
            return
    except (AttributeError, OSError):
        pass
    try:
        user32.SetProcessDPIAware()
    except (AttributeError, OSError):
        pass


_enable_dpi_awareness()


# ---------------------------------------------------------------- Win32 prototypes
user32.IsWindow.argtypes = [wintypes.HWND]
user32.IsWindow.restype = wintypes.BOOL
user32.IsWindowVisible.argtypes = [wintypes.HWND]
user32.IsWindowVisible.restype = wintypes.BOOL
user32.IsIconic.argtypes = [wintypes.HWND]
user32.IsIconic.restype = wintypes.BOOL
user32.GetForegroundWindow.argtypes = []
user32.GetForegroundWindow.restype = wintypes.HWND
user32.GetWindowTextLengthW.argtypes = [wintypes.HWND]
user32.GetWindowTextLengthW.restype = ctypes.c_int
user32.GetWindowTextW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
user32.GetWindowTextW.restype = ctypes.c_int
user32.GetClassNameW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
user32.GetClassNameW.restype = ctypes.c_int
user32.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
user32.GetWindowThreadProcessId.restype = wintypes.DWORD
user32.GetClientRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
user32.GetClientRect.restype = wintypes.BOOL
user32.ClientToScreen.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.POINT)]
user32.ClientToScreen.restype = wintypes.BOOL
user32.GetDC.argtypes = [wintypes.HWND]
user32.GetDC.restype = wintypes.HDC
user32.ReleaseDC.argtypes = [wintypes.HWND, wintypes.HDC]
user32.ReleaseDC.restype = ctypes.c_int
user32.MapVirtualKeyW.argtypes = [wintypes.UINT, wintypes.UINT]
user32.MapVirtualKeyW.restype = wintypes.UINT
user32.SendInput.argtypes = [wintypes.UINT, ctypes.c_void_p, ctypes.c_int]
user32.SendInput.restype = wintypes.UINT

kernel32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
kernel32.OpenProcess.restype = wintypes.HANDLE
kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
kernel32.CloseHandle.restype = wintypes.BOOL
kernel32.QueryFullProcessImageNameW.argtypes = [
    wintypes.HANDLE, wintypes.DWORD, wintypes.LPWSTR, ctypes.POINTER(wintypes.DWORD),
]
kernel32.QueryFullProcessImageNameW.restype = wintypes.BOOL

gdi32.CreateCompatibleDC.argtypes = [wintypes.HDC]
gdi32.CreateCompatibleDC.restype = wintypes.HDC
gdi32.CreateCompatibleBitmap.argtypes = [wintypes.HDC, ctypes.c_int, ctypes.c_int]
gdi32.CreateCompatibleBitmap.restype = wintypes.HBITMAP
gdi32.SelectObject.argtypes = [wintypes.HDC, wintypes.HGDIOBJ]
gdi32.SelectObject.restype = wintypes.HGDIOBJ
gdi32.BitBlt.argtypes = [wintypes.HDC, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int,
                         wintypes.HDC, ctypes.c_int, ctypes.c_int, wintypes.DWORD]
gdi32.BitBlt.restype = wintypes.BOOL
gdi32.DeleteObject.argtypes = [wintypes.HGDIOBJ]
gdi32.DeleteObject.restype = wintypes.BOOL
gdi32.DeleteDC.argtypes = [wintypes.HDC]
gdi32.DeleteDC.restype = wintypes.BOOL


class BITMAPINFOHEADER(ctypes.Structure):
    _fields_ = [
        ("biSize", wintypes.DWORD), ("biWidth", wintypes.LONG), ("biHeight", wintypes.LONG),
        ("biPlanes", wintypes.WORD), ("biBitCount", wintypes.WORD), ("biCompression", wintypes.DWORD),
        ("biSizeImage", wintypes.DWORD), ("biXPelsPerMeter", wintypes.LONG),
        ("biYPelsPerMeter", wintypes.LONG), ("biClrUsed", wintypes.DWORD), ("biClrImportant", wintypes.DWORD),
    ]


class RGBQUAD(ctypes.Structure):
    _fields_ = [("rgbBlue", ctypes.c_ubyte), ("rgbGreen", ctypes.c_ubyte), ("rgbRed", ctypes.c_ubyte),
                ("rgbReserved", ctypes.c_ubyte)]


class BITMAPINFO(ctypes.Structure):
    _fields_ = [("bmiHeader", BITMAPINFOHEADER), ("bmiColors", RGBQUAD * 1)]


gdi32.GetDIBits.argtypes = [wintypes.HDC, wintypes.HBITMAP, wintypes.UINT, wintypes.UINT,
                            ctypes.c_void_p, ctypes.POINTER(BITMAPINFO), wintypes.UINT]
gdi32.GetDIBits.restype = ctypes.c_int


# ---------------------------------------------------------------- INPUT (keyboard)
class MOUSEINPUT(ctypes.Structure):
    _fields_ = [("dx", wintypes.LONG), ("dy", wintypes.LONG), ("mouseData", wintypes.DWORD),
                ("dwFlags", wintypes.DWORD), ("time", wintypes.DWORD), ("dwExtraInfo", ULONG_PTR)]


class KEYBDINPUT(ctypes.Structure):
    _fields_ = [("wVk", wintypes.WORD), ("wScan", wintypes.WORD), ("dwFlags", wintypes.DWORD),
                ("time", wintypes.DWORD), ("dwExtraInfo", ULONG_PTR)]


class HARDWAREINPUT(ctypes.Structure):
    _fields_ = [("uMsg", wintypes.DWORD), ("wParamL", wintypes.WORD), ("wParamH", wintypes.WORD)]


class _INPUTUNION(ctypes.Union):
    _fields_ = [("mi", MOUSEINPUT), ("ki", KEYBDINPUT), ("hi", HARDWAREINPUT)]


class INPUT(ctypes.Structure):
    _fields_ = [("type", wintypes.DWORD), ("u", _INPUTUNION)]


_EXPECTED_INPUT_SIZE = 40 if ctypes.sizeof(ctypes.c_void_p) == 8 else 28
if ctypes.sizeof(INPUT) != _EXPECTED_INPUT_SIZE:
    raise RuntimeError(f"INPUT 结构大小异常: {ctypes.sizeof(INPUT)} != {_EXPECTED_INPUT_SIZE}")


# ---------------------------------------------------------------- 窗口查找
_cache_hwnd = None
_cache_until = 0.0

_ENUM_PROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)


def _window_text(hwnd):
    n = user32.GetWindowTextLengthW(hwnd)
    buf = ctypes.create_unicode_buffer(max(n + 1, 1))
    user32.GetWindowTextW(hwnd, buf, len(buf))
    return buf.value


def _class_name(hwnd):
    buf = ctypes.create_unicode_buffer(256)
    user32.GetClassNameW(hwnd, buf, len(buf))
    return buf.value


def _process_name(hwnd):
    pid = wintypes.DWORD()
    if not user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid)) or not pid.value:
        return ""
    handle = kernel32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, pid.value)
    if not handle:
        return ""
    try:
        buf = ctypes.create_unicode_buffer(32768)
        size = wintypes.DWORD(len(buf))
        if kernel32.QueryFullProcessImageNameW(handle, 0, buf, ctypes.byref(size)):
            return os.path.basename(buf.value).lower()
    finally:
        kernel32.CloseHandle(handle)
    return ""


def _is_wow_hwnd(hwnd):
    """只按可执行文件名判断，避免浏览器标题里带 World of Warcraft 时误发按键。"""
    if not hwnd:
        return False
    name = _process_name(hwnd)
    if name in WOW_PROCESS_NAMES:
        return True
    # 读不到进程名（例如权限不足）时，只接受标题 + 魔兽窗口类名同时吻合的窗口。
    if not name:
        title = _window_text(hwnd).strip().lower()
        cls = _class_name(hwnd).lower()
        return title in TITLE_HINTS and cls.startswith("gxwindowclass")
    return False


def _client_size(hwnd):
    rect = wintypes.RECT()
    if not user32.GetClientRect(hwnd, ctypes.byref(rect)):
        return 0, 0
    return rect.right - rect.left, rect.bottom - rect.top


def wow_window():
    """返回当前最大的可见魔兽主窗口句柄；找不到抛 RuntimeError。"""
    global _cache_hwnd, _cache_until
    now = time.monotonic()
    if (_cache_hwnd and now < _cache_until and user32.IsWindow(_cache_hwnd)
            and user32.IsWindowVisible(_cache_hwnd) and not user32.IsIconic(_cache_hwnd)
            and _is_wow_hwnd(_cache_hwnd)):
        return _cache_hwnd

    found = []

    @_ENUM_PROC
    def _callback(hwnd, _lparam):
        if user32.IsWindowVisible(hwnd) and not user32.IsIconic(hwnd) and _is_wow_hwnd(hwnd):
            found.append(hwnd)
        return True

    if not user32.EnumWindows(_callback, 0):
        err = ctypes.get_last_error()
        if err:
            raise ctypes.WinError(err)
    if not found:
        _cache_hwnd = None
        raise RuntimeError("没找到魔兽窗口")
    hwnd = max(found, key=lambda h: (lambda s: s[0] * s[1])(_client_size(h)))
    _cache_hwnd, _cache_until = hwnd, now + 2.0
    return hwnd


def win_rect():
    """游戏客户区在屏幕上的位置 (x, y, 宽, 高)，物理像素。

    UIParent 的 TOPLEFT 对齐的是客户区左上角，不包含标题栏和窗口边框；这与
    插件在左上角绘制信号块的位置一致。
    """
    hwnd = wow_window()
    w, h = _client_size(hwnd)
    if w <= 0 or h <= 0:
        raise RuntimeError("魔兽窗口没有可截取的客户区（最小化或正在切换显示模式）")
    pt = wintypes.POINT(0, 0)
    if not user32.ClientToScreen(hwnd, ctypes.byref(pt)):
        raise ctypes.WinError(ctypes.get_last_error())
    return int(pt.x), int(pt.y), int(w), int(h)


# ---------------------------------------------------------------- 截屏（GDI）
def grab(x, y, w, h):
    """把屏幕上的 (x, y, w, h) 复制到内存并返回 RGB int16 数组。"""
    x, y, w, h = int(x), int(y), int(w), int(h)
    if w <= 0 or h <= 0:
        raise ValueError("截屏区域必须大于 0")

    screen_dc = user32.GetDC(None)
    if not screen_dc:
        raise ctypes.WinError(ctypes.get_last_error())
    mem_dc = None
    bitmap = None
    old = None
    try:
        mem_dc = gdi32.CreateCompatibleDC(screen_dc)
        if not mem_dc:
            raise ctypes.WinError(ctypes.get_last_error())
        bitmap = gdi32.CreateCompatibleBitmap(screen_dc, w, h)
        if not bitmap:
            raise ctypes.WinError(ctypes.get_last_error())
        old = gdi32.SelectObject(mem_dc, bitmap)
        if not old:
            raise ctypes.WinError(ctypes.get_last_error())
        if not gdi32.BitBlt(mem_dc, 0, 0, w, h, screen_dc, x, y, SRCCOPY):
            raise ctypes.WinError(ctypes.get_last_error())
        # GetDIBits 要求位图在调用时没有选进 DC。
        gdi32.SelectObject(mem_dc, old)
        old = None

        bmi = BITMAPINFO()
        bmi.bmiHeader.biSize = ctypes.sizeof(BITMAPINFOHEADER)
        bmi.bmiHeader.biWidth = w
        bmi.bmiHeader.biHeight = -h             # 负数 = 自上而下，第 0 行就是屏幕顶部
        bmi.bmiHeader.biPlanes = 1
        bmi.bmiHeader.biBitCount = 32
        bmi.bmiHeader.biCompression = 0         # BI_RGB
        buf = (ctypes.c_ubyte * (w * h * 4))()
        lines = gdi32.GetDIBits(mem_dc, bitmap, 0, h, ctypes.cast(buf, ctypes.c_void_p), ctypes.byref(bmi), DIB_RGB_COLORS)
        if lines != h:
            raise ctypes.WinError(ctypes.get_last_error() or 0)
        # GDI 32 位位图是 BGRA；只要 RGB，转成 int16 给 vision 的纯色判断用。
        arr = np.ctypeslib.as_array(buf).reshape(h, w, 4)
        return arr[:, :, [2, 1, 0]].astype(np.int16)
    finally:
        if old:
            gdi32.SelectObject(mem_dc, old)
        if bitmap:
            gdi32.DeleteObject(bitmap)
        if mem_dc:
            gdi32.DeleteDC(mem_dc)
        user32.ReleaseDC(None, screen_dc)


# ---------------------------------------------------------------- 键盘
# 这些是 Windows 虚拟键码。字母和数字的 VK 码和 ASCII 大写相同。
_NAMED_KEYS = {
    "ctrl": 0xA2, "shift": 0xA0, "alt": 0xA4,
    "equal": 0xBB, "=": 0xBB, "plus": 0xBB,
    "minus": 0xBD, "-": 0xBD,
    "grave": 0xC0, "`": 0xC0,
    "return": 0x0D, "enter": 0x0D,
    "space": 0x20, "tab": 0x09, "escape": 0x1B, "esc": 0x1B, "backspace": 0x08,
    "left": 0x25, "up": 0x26, "right": 0x27, "down": 0x28,
    "home": 0x24, "end": 0x23, "pageup": 0x21, "pagedown": 0x22,
    "insert": 0x2D, "delete": 0x2E,
    "numpad0": 0x60, "numpad1": 0x61, "numpad2": 0x62, "numpad3": 0x63, "numpad4": 0x64,
    "numpad5": 0x65, "numpad6": 0x66, "numpad7": 0x67, "numpad8": 0x68, "numpad9": 0x69,
    "multiply": 0x6A, "add": 0x6B, "subtract": 0x6D, "decimal": 0x6E, "divide": 0x6F,
    "pause": 0x13, "capslock": 0x14, "numlock": 0x90, "scrolllock": 0x91,
}
_EXTENDED_KEYS = {0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2D, 0x2E, 0x6F, 0x90}


def resolve_key(key):
    """把按键名转换成 (Windows 虚拟键码, 扫描码, 是否扩展键)。

    支持字母、数字、F1-F24，以及渔夫原版用到的 equal/minus/grave/return/space 等别名。
    """
    raw = str(key).strip()
    low = raw.lower()
    vk = _NAMED_KEYS.get(low)
    if vk is None and len(raw) == 1:
        ch = raw.upper()
        if ("A" <= ch <= "Z") or ("0" <= ch <= "9"):
            vk = ord(ch)
    if vk is None and low.startswith("f") and low[1:].isdigit():
        n = int(low[1:])
        if 1 <= n <= 24:
            vk = 0x6F + n                       # F1 = VK_F1 = 0x70
    if vk is None:
        raise ValueError("不认识的按键名: %s（支持字母、数字、F1-F24、equal、minus、grave、return、space）" % key)
    scan = user32.MapVirtualKeyW(vk, 0)         # MAPVK_VK_TO_VSC
    if not scan:
        raise ValueError("这个按键没有可用的扫描码: %s" % key)
    return int(vk), int(scan), vk in _EXTENDED_KEYS


def _send_key(scan, extended, keyup):
    inp = INPUT()
    inp.type = INPUT_KEYBOARD
    inp.u.ki.wVk = 0
    inp.u.ki.wScan = scan
    flags = KEYEVENTF_SCANCODE
    if extended:
        flags |= KEYEVENTF_EXTENDEDKEY
    if keyup:
        flags |= KEYEVENTF_KEYUP
    inp.u.ki.dwFlags = flags
    inp.u.ki.time = 0
    inp.u.ki.dwExtraInfo = 0
    ctypes.set_last_error(0)
    sent = user32.SendInput(1, ctypes.byref(inp), ctypes.sizeof(INPUT))
    if sent != 1:
        err = ctypes.get_last_error()
        raise OSError(err, "SendInput 没有把按键送进系统：%s" % ctypes.FormatError(err))


class Keyboard:
    """只对前台魔兽窗口发 Scan Code 按键；别的窗口在前台时绝不按键。"""

    def wow_focused(self):
        hwnd = user32.GetForegroundWindow()
        return bool(hwnd and _is_wow_hwnd(hwnd))

    def active_title(self):
        hwnd = user32.GetForegroundWindow()
        return _window_text(hwnd) if hwnd else ""

    def active_class(self):
        hwnd = user32.GetForegroundWindow()
        return _class_name(hwnd).lower() if hwnd else ""

    def tap(self, key, hold=None):
        """按一下按键，返回是否实际发送。发送前最后再检查一次前台窗口。"""
        _, scan, extended = resolve_key(key)
        if not self.wow_focused():
            return False
        _send_key(scan, extended, False)
        try:
            time.sleep(hold if hold is not None else random.uniform(0.05, 0.13))
        finally:
            # 无论中途是否失焦都要释放，避免留下按住不放的键。
            _send_key(scan, extended, True)
        return True

    def key_down(self, key):
        """按住一个键（走路用）。只在魔兽前台时发送；松开用配对的 key_up。"""
        _, scan, extended = resolve_key(key)
        if not self.wow_focused():
            return False
        _send_key(scan, extended, False)
        return True

    def key_up(self, key):
        """松开一个键。即使中途已经切走也一定要发，避免系统里留下按住的状态。"""
        _, scan, extended = resolve_key(key)
        _send_key(scan, extended, True)
        return True
