#!/usr/bin/env python3
"""像素通道的颜色校准：读游戏里 /fq cal 画的色卡，报告每个通道能分辨多少档、色块最小能做多小。

用法（在 ~/wow-fisher 下）：.venv/bin/python forever-quant/tools/wire_cal.py [存图.png]
色卡布局必须和 addon/ForeverQuant/Scan.lua 末尾的色卡代码 一致。
"""
import os
import sys

import numpy as np

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
import vision  # noqa: E402
from Xlib import X  # noqa: E402

X0, COLS = 48, 64


def rand(seed):
    x = seed
    while True:
        x = (x * 75 + 74) % 65537
        yield x % 256


def expected():
    """[(名字, 块大小, [(x, y, (r, g, b)), ...])]，坐标是色卡内的像素。"""
    out, y = [], 0
    for ch, name in enumerate("RGB"):
        bl = []
        for v in range(256):
            c = [0, 0, 0]; c[ch] = v
            bl.append(((v % COLS) * 8, y + (v // COLS) * 8, tuple(c)))
        out.append((f"{name} 通道色阶", 8, bl)); y += 32
    g = rand(1)
    out.append(("三通道随机色", 8, [((i % COLS) * 8, y + (i // COLS) * 8, (next(g), next(g), next(g))) for i in range(256)])); y += 32
    for si, size in enumerate((6, 4, 3, 2, 1), 1):
        g = rand(100 + si)
        out.append((f"{size} 像素小块", size, [(i * size, y + row * size, (next(g), next(g), next(g))) for row in range(2) for i in range(COLS)]))
        y += size * 2 + 2
    return out, y


def capture(w, h):
    win = vision.wow_window()
    geo = win.get_geometry()
    raw = win.get_image(0, 0, min(w, geo.width), min(h, geo.height), X.ZPixmap, 0xffffffff)
    a = np.frombuffer(raw.data, dtype=np.uint8).reshape(min(h, geo.height), min(w, geo.width), 4)
    return a[:, :, 2::-1].astype(np.int16), (geo.width, geo.height)


def read(img, x, y, size):
    """读一个块：取中间的像素（8 像素块取中间 4x4 的中位数，小块取正中一个点）。"""
    if size >= 4:
        m = size // 4
        return np.median(img[y + m:y + size - m, x + m:x + size - m].reshape(-1, 3), axis=0)
    return img[y + size // 2, x + size // 2].astype(float)


def score(img, ox, oy, blocks, size):
    got = np.array([read(img, ox + x, oy + y, size) for x, y, _ in blocks])
    want = np.array([c for _, _, c in blocks], dtype=float)
    return got, want, np.abs(got - want)


def main():
    exp, height = expected()
    img, geo = capture(X0 + COLS * 8 + 60, height + 90)
    if len(sys.argv) > 1:
        from PIL import Image
        Image.fromarray(img.astype("uint8")).save(sys.argv[1])
    # 色卡画在游戏画面的 (48, 0)，在附近找误差最小的位置
    best = None
    for oy in range(0, 60):                               # 窗口截图里带着标题栏和边框，色卡会往右下偏几十个像素
        for ox in range(X0 - 8, X0 + 24):
            try:
                e = score(img, ox, oy, exp[3][2], 8)[2].mean()
            except IndexError:
                continue
            if best is None or e < best[0]:
                best = (e, ox, oy)
    err0, ox, oy = best
    # 8 像素的块读的是中间一片，差两三个像素也看不出来；用 1 像素的小块把位置对准到像素
    fine = min(((score(img, ox + dx, oy + dy, exp[-1][2], 1)[2].mean(), ox + dx, oy + dy) for dx in range(-4, 5) for dy in range(-4, 5)))
    if fine[0] < 20:
        ox, oy = fine[1], fine[2]
    print(f"游戏画面 {geo[0]}x{geo[1]}；色卡位置 ({ox}, {oy})（预期 ({X0}, 0)），随机色平均误差 {err0:.2f}")
    if err0 > 40:
        print("没找到色卡：游戏里输 /fq cal 了吗？被别的界面挡住了吗？")
        return 1
    for name, size, blocks in exp:
        got, want, err = score(img, ox, oy, blocks, size)
        exact = (err.max(axis=1) == 0).mean()
        line = f"{name:<10} 完全一致 {exact * 100:5.1f}%  最大误差 {err.max():5.1f}  平均误差 {err.mean():5.2f}"
        for bits in (8, 7, 6, 5, 4):                      # 每通道只取高 bits 位（按档位中心量化）时还错不错
            step = 256 >> bits
            ok = (np.abs(got - want) < step / 2).all(axis=1).mean() if bits < 8 else exact
            line += f"  {bits}位:{ok * 100:.0f}%"
        print(line)
    for ch, (name, size, blocks) in enumerate(exp[:3]):   # 色阶的读数是不是单调、有没有被压缩（伽马 / 色彩管理）
        got = score(img, ox, oy, blocks, size)[0][:, ch]
        print(f"{name}：0→{got[0]:.0f}  64→{got[64]:.0f}  128→{got[128]:.0f}  192→{got[192]:.0f}  255→{got[255]:.0f}  不同读数 {len(set(got.tolist()))} 个")
    return 0


if __name__ == "__main__":
    sys.exit(main())
