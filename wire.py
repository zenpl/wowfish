"""像素通道（电脑端）：读游戏插件画在屏幕左上角的数据条，还原成一条条消息。

插件不能写文件、不能联网，只有重载界面时才存盘。但它能画色块，这边截图读回来——不用重载、不用按键。
2026-11-14 校准过：这台机器上颜色一点不失真，1 像素的色块也读得准。协议仍然按"可能失真、可能被缩放"来做：

  画面    一片方格，有两种规格：small 128x16 格、每格 4 像素（平时用）；bulk 256x64 格、每格 3 像素（全量扫描这种大消息用）。
          第 0 行是定位行：最左、最右各一个 白黑白白白黑白 的定位标（比例 1:1:3:1:1），其余全黑。
          读的时候先在截图里找这两个定位标，量出每格实际多少像素（可以不是整数），所以界面缩放、窗口位置变了都不怕。
          第 1 行起是数据格（第 1 行最左 7 格留黑，用来量定位标的高度），每格取正中间那个点的颜色。
  编码    8 位模式：一格 3 个字节（红绿蓝各一个）。4 位模式：一格 3 个半字节，每个通道只用 16 档，颜色偏差 ±8 以内都读得对。
          读的时候两种都试，哪种校验得过用哪种。
  帧      16 字节的头（"FQ"、版本、第几帧、共几帧、消息号、本帧长度、消息总长、Adler-32 校验）+ 数据。
          截图正好截在换帧的一瞬间会读到半新半旧，校验过不了就丢掉，下一张再读；插件每帧停 0.4 秒，整条消息循环播好几遍。
  消息    所有帧凑齐、总长对得上才算收到。同一条消息只交出去一次。

布局常数必须和插件 Scan.lua 里 WIRE 段的一致。
"""
import os
import sys
import threading
import time
import zlib

import numpy as np

FINDER = (1, 0, 1, 1, 1, 0, 1)
HEAD, VERSION = 16, 1


class Profile:
    """数据条的一种规格。small 是平时用的：格子大、容错好；bulk 给全量扫描这种近 1 MB 的大消息：格子小、面积大，一帧装 8 倍多。
    读的时候不用事先知道是哪种——两个定位标之间隔多少格，一量就知道。"""

    def __init__(self, name, cols, rows, cell):
        self.name, self.cols, self.rows, self.cell = name, cols, rows, cell
        self.cells = [(r, c) for r in range(1, rows) for c in range(cols) if not (r == 1 and c < len(FINDER))]
        self.rc = np.array(self.cells)

    def capacity(self, bits):
        """一帧能装多少字节的数据（不含头）。"""
        n = len(self.cells) * 3
        return (n if bits == 8 else n // 2) - HEAD


SMALL, BULK = Profile("small", 128, 16, 4), Profile("bulk", 256, 64, 3)
PROFILES = (SMALL, BULK)


def capacity(bits, prof=SMALL):
    return prof.capacity(bits)


# ---------- 编码（测试用；真正的编码在插件里） ----------
def frames(payload, msgid, bits=8, prof=SMALL):
    cap = prof.capacity(bits)
    chunks = [payload[i:i + cap] for i in range(0, len(payload), cap)] or [b""]
    out = []
    for i, ch in enumerate(chunks):
        head = bytes([0x46, 0x51, VERSION, i, len(chunks), msgid >> 8, msgid & 255, len(ch) >> 8, len(ch) & 255,
                      (len(payload) >> 16) & 255, (len(payload) >> 8) & 255, len(payload) & 255])
        out.append(head + (zlib.adler32(head + ch) & 0xffffffff).to_bytes(4, "big") + ch)
    return out


def cell_colors(frame, bits=8, prof=SMALL):
    """一帧的字节 -> 每个数据格的 (r, g, b)。"""
    if bits == 8:
        vals = list(frame)
    else:
        vals = [n * 17 for b in frame for n in (b >> 4, b & 15)]
    vals += [0] * (len(prof.cells) * 3 - len(vals))
    return [tuple(vals[i * 3:i * 3 + 3]) for i in range(len(prof.cells))]


def render(frame, bits=8, prof=SMALL, pad=4):
    """画成图（uint8, HxWx3），和插件画出来的一样。"""
    cell = prof.cell
    img = np.zeros((prof.rows * cell + 2 * pad, prof.cols * cell + 2 * pad, 3), dtype=np.uint8)

    def put(r, c, rgb):
        img[pad + r * cell:pad + (r + 1) * cell, pad + c * cell:pad + (c + 1) * cell] = rgb
    for i, v in enumerate(FINDER):
        if v:
            put(0, i, (255, 255, 255)); put(0, prof.cols - len(FINDER) + i, (255, 255, 255))
    for (r, c), rgb in zip(prof.cells, cell_colors(frame, bits, prof)):
        put(r, c, rgb)
    return img


# ---------- 找定位标 ----------
def _runs(row):
    """一行两态值（1 白 / 0 不白）-> [(值, 起点, 长度)]。"""
    cut = np.flatnonzero(np.diff(row)) + 1
    starts = np.concatenate(([0], cut))
    ends = np.concatenate((cut, [len(row)]))
    return [(int(row[s]), int(s), int(e - s)) for s, e in zip(starts, ends)]


def _finders(row):
    """这一行里所有像定位标的地方：[(起点 x, 每格宽)]。"""
    rs, out = _runs(row), []
    for i in range(len(rs) - 4):
        seg = rs[i:i + 5]
        if [v for v, _, _ in seg] != [1, 0, 1, 0, 1]:
            continue
        a, b, c, d, e = (n for _, _, n in seg)
        u = (a + b + c + d + e) / 7.0
        if u < 1.5:
            continue
        tol = max(1.0, 0.4 * u)
        if all(abs(x - u) <= tol for x in (a, b, d, e)) and abs(c - 3 * u) <= max(1.5, 0.6 * u):
            out.append((seg[0][1], u))
    return out


def _centroid(v):
    """一段亮度（0~1）的重心位置（相对这一段的起点，按像素中心算）。"""
    tot = float(v.sum())
    return float((v * (np.arange(len(v)) + 0.5)).sum() / tot) if tot > 0 else len(v) / 2.0


def find(img):
    """在截图（HxWx3）里找数据条。返回 (x0, y0, 每格像素, 规格) —— x0、y0 是第 0 行第 0 格的左上角，可以带小数；找不到返回 None。"""
    # 定位行只有黑白两色，按"最暗的通道过不过半"一刀切成两态；缩放把边缘糊成灰色也不影响先后顺序
    tri = (img.min(axis=2) >= 128).astype(np.int8)
    nf = len(FINDER)
    for y in np.flatnonzero(tri.sum(axis=1) >= 6):
        fs = _finders(tri[y])
        for i, (xl, u) in enumerate(fs):
            for xr, u2 in fs[i + 1:]:
                if abs(u2 - u) > 0.3 * u:
                    continue
                for prof in PROFILES:                                     # 两个定位标之间隔了多少格 = 是哪种规格
                    span = prof.cols - nf
                    pitch = (xr - xl) / span
                    if abs(pitch - u) > 0.3 * u:
                        continue
                    col = min(int(xl + pitch / 2), tri.shape[1] - 1)      # 顺着第一个白格往上下找到它的上下沿
                    top = y
                    while top > 0 and tri[top - 1, col] == 1:
                        top -= 1
                    bot = y
                    while bot + 1 < tri.shape[0] and tri[bot + 1, col] == 1:
                        bot += 1
                    if not 0.6 * pitch <= bot - top + 1 <= 1.6 * pitch:
                        continue
                    # 上面量的都是整像素。一行一两百格排下来，每格差百分之一像素到最右边就偏出一格了，所以用"亮度重心"量到小数：
                    # 定位标左右对称，边缘被糊成灰色时重心不动。左右两个定位标的重心一减，就是中间那些格的精确宽度。
                    mid = (top + bot) // 2
                    lum = img[mid].min(axis=1).astype(float) / 255.0
                    pad = int(pitch) + 1

                    def center(x):
                        a, b = max(0, int(x) - pad), min(len(lum), int(x + nf * pitch) + pad + 1)
                        return a + _centroid(lum[a:b])
                    cl, cr = center(xl), center(xr)
                    pitch = (cr - cl) / span
                    x0 = cl - nf / 2.0 * pitch
                    a, b = max(0, top - pad), min(img.shape[0], bot + pad + 1)
                    y0 = a + _centroid(img[a:b, col].min(axis=1).astype(float) / 255.0) - pitch / 2.0
                    return float(x0), float(y0), float(pitch), prof
    return None


def sample(img, geo):
    """按量出来的位置读每个数据格正中间的颜色。读不全（数据条有一部分在截图外）返回 None。"""
    x0, y0, p, prof = geo
    ys = np.floor(y0 + (prof.rc[:, 0] + 0.5) * p).astype(int)
    xs = np.floor(x0 + (prof.rc[:, 1] + 0.5) * p).astype(int)
    if ys.min() < 0 or xs.min() < 0 or ys.max() >= img.shape[0] or xs.max() >= img.shape[1]:
        return None
    return img[ys, xs].astype(np.int16)


# ---------- 解码 ----------
def _bytes(cells, bits):
    if bits == 8:
        return cells.astype(np.uint8).reshape(-1).tobytes()
    n = np.clip(np.rint(cells.reshape(-1) / 17.0), 0, 15).astype(np.uint8)
    n = n[:len(n) // 2 * 2]
    return ((n[0::2] << 4) | n[1::2]).tobytes()


def parse(cells, prof=SMALL):
    """数据格颜色 -> dict(msgid, index, count, total, payload, bits)；校验不过返回 None。"""
    for bits in (8, 4):
        b = _bytes(cells, bits)
        if b[:2] != b"FQ" or b[2] != VERSION:
            continue
        plen = (b[7] << 8) | b[8]
        if plen > prof.capacity(bits) or b[4] == 0 or b[3] >= b[4]:
            continue
        body = b[HEAD:HEAD + plen]
        if zlib.adler32(b[:12] + body) & 0xffffffff != int.from_bytes(b[12:16], "big"):
            continue
        return dict(msgid=(b[5] << 8) | b[6], index=b[3], count=b[4], total=(b[9] << 16) | (b[10] << 8) | b[11],
                    payload=body, bits=bits)
    return None


def decode(img, geo=None):
    """一张截图 -> (帧 dict 或 None, 用到的定位)。geo 是上一次的定位，先拿它试，不行再重新找。"""
    for g in ((geo,) if geo else ()) + (None,):
        g = g or find(img)
        if not g:
            return None, None
        # 每格只有两三个像素时，定位差半个像素就会读到格子边上糊掉的颜色：正着读不出来就前后左右各挪一点再试
        for dx, dy in ((0, 0), (0.4, 0), (-0.4, 0), (0, 0.4), (0, -0.4), (0.4, 0.4), (-0.4, -0.4), (0.4, -0.4), (-0.4, 0.4)):
            g2 = (g[0] + dx, g[1] + dy, g[2], g[3])
            cells = sample(img, g2)
            fr = parse(cells, g[3]) if cells is not None else None
            if fr:
                return fr, g2
    return None, None


class Assembler:
    """把一帧帧拼成完整的消息。同一条消息只交出去一次。"""

    def __init__(self):
        self.parts, self.done = {}, []

    def feed(self, fr):
        mid = fr["msgid"]
        if mid in self.done:
            return None
        got = self.parts.setdefault(mid, {})
        got[fr["index"]] = fr["payload"]
        if len(got) < fr["count"]:
            return None
        msg = b"".join(got[i] for i in range(fr["count"]))
        del self.parts[mid]
        if len(msg) != fr["total"]:
            return None                                  # 凑齐了但总长不对（混进了别的消息的帧）：丢掉重收
        self.done = (self.done + [mid])[-50:]
        if len(self.parts) > 20:
            self.parts.clear()
        return msg


# ---------- 消息 ----------
class Message:
    """一条收到的消息。插件发的时候第一行是 "类型|流水号|发送时间"，后面是正文。"""

    def __init__(self, raw):
        head, _, body = raw.partition(b"\n")
        f = head.decode("utf-8", "replace").split("|")
        self.raw, self.kind, self.body = raw, f[0], body.decode("utf-8", "replace")
        self.seq = int(f[1]) if len(f) > 1 and f[1].isdigit() else 0
        self.sent_at = int(f[2]) if len(f) > 2 and f[2].isdigit() else 0

    def filename(self):
        safe = "".join(ch for ch in self.kind if ch.isalnum() or ch in "_-")[:24] or "UNKNOWN"
        return f"{time.strftime('%Y%m%d-%H%M%S')}-{safe}-{self.seq:06d}.txt"


def read_file(path):
    """收件箱里的一个文件 -> Message。"""
    with open(path, "rb") as fh:
        return Message(fh.read())


# ---------- 常驻读取（agent 里开一个线程） ----------
class Reader(threading.Thread):
    """每秒看几次游戏窗口的左上角，收到完整的消息就分发出去。
    handlers: {类型: 函数(Message)}，在这个线程里直接调，适合 agent 自己要立刻用的消息；函数返回 True 表示"我处理完了，不用再存"。
    没登记处理函数的类型（以及处理函数没说处理完的）写成 inbox 目录里的一个文件，别的进程（行情分析）来取。"""

    def __init__(self, inbox, log=print, region=(1200, 340), handlers=None):
        super().__init__(daemon=True)
        self.inbox, self.log, self.region, self.handlers = inbox, log, region, dict(handlers or {})
        self.asm, self.geo, self.received, self.last_bits = Assembler(), None, 0, None
        self.last_seq = {}
        os.makedirs(inbox, exist_ok=True)

    def grab(self):
        """游戏窗口左上角一块，HxWx3。找不到窗口返回 None。
        Linux 直接读窗口内容，不在前台也能读；Windows 用 GDI 截桌面，只在魔兽位于前台时读。"""
        if sys.platform == "win32":
            # Windows 没有 X11 的窗口离屏读取：GDI 截的是桌面合成结果，所以只在魔兽位于前台
            # （没有被别的窗口盖住）时读。插件会循环重播同一帧，偶发漏一帧不要紧。
            try:
                import windows_backend as wb
                if not wb.Keyboard().wow_focused():
                    return None
                x, y, cw, ch = wb.win_rect()
                w, h = min(self.region[0], cw), min(self.region[1], ch)
                if w <= 0 or h <= 0:
                    return None
                return wb.grab(x, y, w, h).astype(np.uint8)
            except Exception:
                return None
        from Xlib import X, display
        if not getattr(self, "d", None):
            self.d = display.Display()
            self.win = None
        d = self.d
        if self.win is None:
            root = d.screen().root
            for wid in root.get_full_property(d.intern_atom('_NET_CLIENT_LIST'), X.AnyPropertyType).value:
                w = d.create_resource_object('window', wid)
                n = w.get_full_property(d.intern_atom('_NET_WM_NAME'), X.AnyPropertyType)
                if n and n.value.decode('utf8', 'replace').strip().lower() in ('world of warcraft', '魔兽世界', '魔獸世界'):
                    self.win = w
                    break
            if self.win is None:
                return None
        try:
            g = self.win.get_geometry()
            w, h = min(self.region[0], g.width), min(self.region[1], g.height)
            raw = self.win.get_image(0, 0, w, h, X.ZPixmap, 0xffffffff)
        except Exception:
            self.win = None                               # 游戏关了或者窗口重建了：下次重新找
            return None
        return np.frombuffer(raw.data, dtype=np.uint8).reshape(h, w, 4)[:, :, 2::-1]

    def step(self, img):
        """处理一张截图。返回收到的完整消息（bytes）或 None。"""
        fr, self.geo = decode(img, self.geo)
        if not fr:
            return None
        self.last_bits = fr["bits"]
        return self.asm.feed(fr)

    def save(self, m):
        name = m.filename()
        tmp = os.path.join(self.inbox, "." + name)
        with open(tmp, "wb") as fh:
            fh.write(m.raw)
        os.replace(tmp, os.path.join(self.inbox, name))    # 先写临时文件再改名：那边不会读到写了一半的
        return name

    def deliver(self, raw):
        """一条完整的消息到了：记流水号（看有没有漏），交给处理函数或者存进收件箱。返回一句话的日志。"""
        m = Message(raw)
        self.received += 1
        prev = self.last_seq.get(m.kind)
        gap = f"，中间漏了 {m.seq - prev - 1} 条" if prev and m.seq > prev + 1 else ""
        if m.seq:
            self.last_seq[m.kind] = m.seq
        where = None
        fn = self.handlers.get(m.kind)
        if fn:
            try:
                where = "已处理" if fn(m) else None
            except Exception as e:
                where = None
                self.log(f"像素通道：{m.kind} 的处理函数出错：{e}（消息照常存进收件箱）")
        where = where or ("已存 " + self.save(m))
        geo = f"，{self.geo[3].name} 规格，每格 {self.geo[2]:.2f} 像素" if self.geo else ""
        return f"像素通道收到 {m.kind} #{m.seq}（{len(raw)} 字节，{self.last_bits} 位模式{geo}）{gap}，{where}"

    def run(self):
        while True:
            try:
                img = self.grab()
                if img is None:
                    time.sleep(0.5 if sys.platform == "win32" else 3)
                    continue
                msg = self.step(img)
                if msg is not None:
                    self.log(self.deliver(msg))
                time.sleep(0.12 if self.geo else 0.5)        # 数据条在播：快一点读；没有：半秒看一眼
            except Exception as e:                           # 这个线程不能死
                self.d = None
                self.log(f"像素通道这一轮出错：{e}")
                time.sleep(5)


if __name__ == "__main__":                                   # 单独跑：python wire.py [收件箱目录]，用来测试；平时由 agent 带起来
    import sys
    box = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "forever-quant", "data", "wire")
    r = Reader(box, lambda m: print(time.strftime("[%H:%M:%S]"), m, flush=True))
    print(f"像素通道：盯着游戏窗口左上角，收到的消息存到 {box}。Ctrl+C 退出。", flush=True)
    r.start()
    try:
        while True:
            time.sleep(1)
    except KeyboardInterrupt:
        pass
