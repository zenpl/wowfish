"""像素通道：插件端的编码（真的跑 Scan.lua 里的 WIRE 段）画出来的图，电脑端要能原样读回来；
缩放、偏移、颜色偏差、换帧时截到半新半旧，都要么读对、要么明确丢掉，不能读出错的内容。
用仓库的虚拟环境跑：../.venv/bin/python -m unittest tests.test_wire"""
import os
import random
import sys
import unittest

import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", ".."))
import wire  # noqa: E402

TEXT = "WAVE\n1794673795\n" + "\n".join(f"{2000 + i},{100 + i * 7},{500 + i}" + (",12,130,140" if i % 5 == 0 else "") for i in range(330))


def scene(strip, at=(56, 30), size=(1500, 400), seed=1):
    """把数据条贴到一张花花绿绿的"游戏画面"上。"""
    rng = np.random.default_rng(seed)
    img = rng.integers(0, 256, (size[1], size[0], 3), dtype=np.uint8)
    img[:, :, :] = (img // 3 + 40)                                 # 中等亮度的杂色背景
    h, w = strip.shape[:2]
    img[at[1]:at[1] + h, at[0]:at[0] + w] = strip
    return img


def scaled(strip, k, how=Image.BILINEAR):
    h, w = strip.shape[:2]
    return np.array(Image.fromarray(strip).resize((round(w * k), round(h * k)), how))


BIG = "SCAN|1|1794670000\n" + "\n".join(f"{3000 + i}|0|0|{i % 60}|{4000 + i * 3}|28|33|0|2|3|INVTYPE_CHEST||测试护甲{i}" for i in range(4000))


def receive(images):
    asm, geo, out = wire.Assembler(), None, None
    for im in images:
        fr, geo = wire.decode(im, geo)
        if fr:
            out = asm.feed(fr) or out
    return out


class PythonSide(unittest.TestCase):
    def roundtrip(self, bits, k=1.0, how=Image.BILINEAR, at=(56, 30), noise=0):
        payload = TEXT.encode()
        imgs = []
        for f in wire.frames(payload, 4242, bits):
            s = wire.render(f, bits)
            if k != 1.0:
                s = scaled(s, k, how)
            im = scene(s, at)
            if noise:
                rng = np.random.default_rng(7)
                im = np.clip(im.astype(np.int16) + rng.integers(-noise, noise + 1, im.shape), 0, 255).astype(np.uint8)
            imgs.append(im)
        return receive(imgs) == payload

    def test_bulk_profile(self):
        """大容量规格（全量扫描用）：自动认出规格，原样、缩放、换位置都读对；一帧装 4 万多字节。"""
        payload = BIG.encode()
        fs = wire.frames(payload, 77, 8, wire.BULK)
        self.assertGreater(wire.BULK.capacity(8), 40000)
        self.assertLess(len(fs), 8)
        for k, at in ((1.0, (68, 30)), (1.0, (3, 1)), (1.34, (68, 30)), (2.0, (20, 5))):
            imgs = [scene(wire.render(f, 8, wire.BULK) if k == 1.0 else scaled(wire.render(f, 8, wire.BULK), k), at, size=(1700, 460)) for f in fs]
            fr, geo = wire.decode(imgs[0])
            self.assertIs(geo[3], wire.BULK)
            self.assertEqual(receive(imgs), payload, f"x{k} {at}")
        small = scene(wire.render(wire.frames(b"hello", 1)[0]))
        self.assertIs(wire.decode(small)[1][3], wire.SMALL)

    def test_exact(self):
        self.assertTrue(self.roundtrip(8))
        self.assertTrue(self.roundtrip(4))

    def test_any_position(self):
        for at in ((0, 0), (3, 1), (52, 30), (301, 77), (575, 219)):
            self.assertTrue(self.roundtrip(8, at=at), at)

    def test_scaling(self):
        """界面缩放不是整数倍：每格不再是整 4 像素，边上还会糊，照样读对。"""
        for k in [x / 100 for x in range(75, 205, 4)]:                # 每格 3 像素到 8 像素
            for at in ((56, 30), (57, 31)):
                self.assertTrue(self.roundtrip(8, k, Image.NEAREST, at), f"8 位 最近邻 x{k} {at}")
                self.assertTrue(self.roundtrip(8, k, Image.BILINEAR, at), f"8 位 双线性 x{k} {at}")
                self.assertTrue(self.roundtrip(4, k, Image.BILINEAR, at), f"4 位 双线性 x{k} {at}")

    def test_too_small_is_rejected_not_misread(self):
        """缩到每格不足 3 像素：读不出来就是读不出来，不能交出错的内容。"""
        payload = TEXT.encode()
        for k in (0.5, 0.6, 0.7):
            got = receive([scene(scaled(wire.render(f), k)) for f in wire.frames(payload, 5, 8)])
            self.assertIn(got, (None, payload), k)

    def test_color_drift(self):
        """颜色有 ±6 的偏差：8 位模式读不出来（校验拦住），4 位模式照样读对。"""
        self.assertFalse(self.roundtrip(8, noise=6))
        self.assertTrue(self.roundtrip(4, noise=6))

    def test_torn_frame_is_dropped_not_misread(self):
        """截图截在换帧的一瞬间：上半是新帧、下半是旧帧。必须丢掉，之后完整的帧来了照常收齐。"""
        payload = (TEXT * 3).encode()
        fs = wire.frames(payload, 7, 8)
        self.assertGreaterEqual(len(fs), 2)
        a, b = wire.render(fs[0]), wire.render(fs[1])
        torn = a.copy(); torn[36:] = b[36:]
        asm = wire.Assembler()
        fr, _ = wire.decode(scene(torn))
        self.assertIsNone(fr)
        self.assertEqual(receive([scene(torn)] + [scene(wire.render(f)) for f in fs]), payload)

    def test_partly_covered(self):
        """数据条被别的界面挡住一角：读不出来，但不会读出错的东西。"""
        f = wire.frames(TEXT.encode(), 9, 8)[0]
        s = wire.render(f); s[20:40, 100:200] = (90, 60, 30)
        self.assertIsNone(wire.decode(scene(s))[0])

    def test_no_strip(self):
        self.assertEqual(wire.decode(scene(np.zeros((1, 1, 3), np.uint8)))[0], None)
        white = np.full((300, 1100, 3), 255, np.uint8)                 # 纯白、纯黑、黑白条纹的画面都不能误认
        self.assertIsNone(wire.decode(white)[0])
        stripes = np.zeros((300, 1100, 3), np.uint8); stripes[:, ::8] = 255; stripes[:, 1::8] = 255
        self.assertIsNone(wire.decode(stripes)[0])

    def test_frames_out_of_order_and_repeated(self):
        payload = (TEXT * 3).encode()
        fs = wire.frames(payload, 11, 8)
        order = list(range(len(fs))) * 3
        random.Random(3).shuffle(order)
        asm, got = wire.Assembler(), []
        for i in order:
            m = asm.feed(wire.parse(np.array(wire.cell_colors(fs[i]), dtype=np.int16)))
            if m is not None:
                got.append(m)
        self.assertEqual(got, [payload])                               # 收齐一次，重复播的不再交第二次

    def test_mixed_messages_do_not_merge(self):
        a, b = wire.frames(b"A" * 9000, 1), wire.frames(b"B" * 9000, 2)
        asm = wire.Assembler()
        cells = lambda f: np.array(wire.cell_colors(f), dtype=np.int16)
        self.assertIsNone(asm.feed(wire.parse(cells(a[0]))))
        self.assertIsNone(asm.feed(wire.parse(cells(b[1]))))
        self.assertEqual(asm.feed(wire.parse(cells(a[1]))), b"A" * 9000)
        self.assertEqual(asm.feed(wire.parse(cells(b[0]))), b"B" * 9000)


class LuaSide(unittest.TestCase):
    """跑插件里真正的编码，把它画的每个小格按位置和颜色还原成图，再用电脑端解。"""

    @classmethod
    def setUpClass(cls):
        from lupa import lua51
        with open(os.path.join(HERE, "..", "addon", "ForeverQuant", "Scan.lua"), encoding="utf-8") as fh:
            src = fh.read()
        body = src[src.index("-- WIRE-BEGIN"):src.index("-- WIRE-END")]
        L = lua51.LuaRuntime(unpack_returned_tuples=True)
        L.execute('''
            ForeverQuantDB = {}
            function time() return 1794670000 end
            TEX = {}
            UIParent = { GetEffectiveScale = function() return 0.71 end }
            function GetPhysicalScreenSize() return 3374, 1408 end
            CLOCK = 0
            function GetTime() return CLOCK end
            FRAMES = {}
            function CreateFrame()
                local f = { shown = false, tex = {} }
                FRAMES[#FRAMES + 1] = f
                function f:IsShown() return self.shown end
                function f:SetScale(s) self.scale = s end
                function f:SetFrameStrata() end function f:SetFrameLevel() end function f:SetSize(w, h) self.w, self.h = w, h end
                function f:SetPoint(_, _, _, x, y) self.x, self.y = x, y end
                function f:Show() self.shown = true end function f:Hide() self.shown = false end
                function f:SetScript(_, fn) self.update = fn end
                function f:CreateTexture()
                    local t = { r = 0, g = 0, b = 0, x = 0, y = 0, w = 0, h = 0 }
                    function t:SetAllPoints() self.all = true end
                    function t:SetSize(w, h) self.w, self.h = w, h end
                    function t:SetPoint(_, _, _, x, y) self.x, self.y = x, -y end
                    function t:SetColorTexture(r, g, b) self.r, self.g, self.b = r, g, b end
                    f.tex[#f.tex + 1] = t
                    return t
                end
                return f
            end
            local W = {}
            ForeverQuantWire = W
            local function Say() end
        ''' + body + '''
            W_ = W
        ''')
        cls.L, cls.g = L, L.globals()

    def strip(self):
        """正在显示的那条数据条（没有就 None）。"""
        return self.g.W_.Showing()

    def picture(self):
        """把模拟环境里的小格画成图。游戏里颜色是 0~1 的小数，显卡按四舍五入变成 0~255。"""
        f = self.strip()
        img = np.zeros((int(f.h), int(f.w), 3), dtype=np.uint8)
        for t in f.tex.values():
            if t.all:
                continue
            img[int(t.y):int(t.y + t.h), int(t.x):int(t.x + t.w)] = [int(round(t.r * 255)), int(round(t.g * 255)), int(round(t.b * 255))]
        return img

    def pump(self, limit=600, k=None):
        """按插件自己的节奏一帧帧播到收起为止，每帧截一张交给电脑端，返回收到的所有消息。"""
        got, asm, geo, n = [], wire.Assembler(), None, 0
        while self.strip() is not None and n < limit:
            n += 1
            pic = self.picture()
            fr, geo = wire.decode(scene(scaled(pic, k) if k else pic, size=(1700, 460)), geo)
            raw = asm.feed(fr) if fr else None
            if raw is not None:
                got.append(wire.Message(raw))
            f = self.strip()
            f.update(f, 0.41)
        self.shots = n
        return got

    def play(self, bits, k=None):
        self.g.ForeverQuantDB.wireBits = bits
        kind, text = TEXT.split("\n", 1)
        n = self.g.W_.Send(kind, text)
        return n, self.pump(k=k)

    def test_lua_frames_decode(self):
        for bits in (8, 4):
            n, got = self.play(bits)
            self.assertGreaterEqual(self.shots, max(n * 4, 15) - 1)                # 整条消息至少播 4 遍、至少 6 秒
            self.assertIsNone(self.strip())                                        # 播完自己收起
            self.assertEqual([(m.kind, m.body) for m in got], [("WAVE", TEXT.split("\n", 1)[1])], f"{bits} 位")
            self.assertGreater(got[0].seq, 0); self.assertEqual(got[0].sent_at, 1794670000)

    def test_lua_frames_decode_when_scaled(self):
        for bits, k in ((8, 1.3), (4, 0.8), (8, 1.9)):
            _, got = self.play(bits, k)
            self.assertEqual([m.body for m in got], [TEXT.split("\n", 1)[1]], f"{bits} 位 x{k}")

    def test_big_message_uses_bulk_strip(self):
        """全量扫描那么大的消息自动换大容量的数据条，播完收起，之后的小消息回到小条。"""
        self.g.ForeverQuantDB.wireBits = 8
        body = BIG.split("\n", 1)[1]
        n = self.g.W_.Send("SCAN", body)
        self.assertLess(n, 8)
        self.assertEqual(int(self.strip().w), 256 * 3 + 8)
        got = self.pump()
        self.assertEqual([(m.kind, m.body) for m in got], [("SCAN", body)])
        self.g.W_.Send("PING", "x")
        self.assertEqual(int(self.strip().w), 128 * 4 + 8)
        self.assertEqual([m.kind for m in self.pump()], ["PING"])

    def test_notes_are_batched(self):
        """一笔笔流水先攒着，2 秒没有新的再合成一条消息发。"""
        W, g = self.g.W_, self.g
        g.CLOCK = 100
        W.Note("LEDGER", "1\t1794670000|BUY|7406|14330|1|6900|强盗之间谍腰带|")
        W.Note("LEDGER", "2\t1794670001|POST|7406|14330|1|9900|强盗之间谍腰带|re=0")
        W.Note("TRADE", "9\t1794670001|POST|7406|14330|9900|9900|强盗之间谍腰带")
        g.CLOCK = 101; W.Flush()
        self.assertEqual(W.Pending(), 0)                                            # 还没到 2 秒
        g.CLOCK = 102.1; W.Flush()
        self.assertEqual(W.Pending(), 2)
        got = {m.kind: m.body for m in self.pump()}
        self.assertEqual(got["LEDGER"].count("\n"), 1)
        self.assertIn("9\t1794670001|POST", got["TRADE"])

    def test_frame_bytes_match_python(self):
        payload = TEXT.encode()
        for bits in (8, 4):
            hexes = self.L.eval("""function(p, id, bits) local out = {} for i, f in ipairs(W_.Frames(p, id, bits)) do
                out[i] = (string.gsub(f, ".", function(ch) return string.format("%02x", string.byte(ch)) end)) end return table.concat(out, " ") end""")(TEXT * 2, 4660, bits)
            got = [bytes.fromhex(h) for h in hexes.split(" ")]
            self.assertEqual(got, wire.frames((TEXT * 2).encode(), 4660, bits))
            self.assertEqual(self.g.W_.Capacity(bits), wire.capacity(bits))
            self.assertEqual(self.g.W_.Capacity(bits, "bulk"), wire.BULK.capacity(bits))

    def test_queue_and_replace(self):
        """连着发几条：排队一条条播，都收得到，流水号连续；replace 的把队列里没播的同类作废。"""
        W, g = self.g.W_, self.g
        g.ForeverQuantDB.wireBits = 8
        W.Send("AAA", "first"); W.Send("STATE", "old", self.L.eval("{ replace = true }")); W.Send("BBB", "x" * 7000)
        W.Send("STATE", "new", self.L.eval("{ replace = true }"))
        self.assertEqual(W.Pending(), 3)
        got = self.pump()
        self.assertEqual([(m.kind, m.body) for m in got], [("AAA", "first"), ("BBB", "x" * 7000), ("STATE", "new")])
        self.assertEqual(W.Pending(), 0)
        W.Send("AAA", "again")
        self.assertEqual(self.pump()[0].seq, got[0].seq + 1)                # 同一类型的流水号一条条往上加

    def test_reader_dispatch(self):
        """电脑端：登记了处理函数的类型直接交给它，其余的存进收件箱；流水号跳了要说出来。"""
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            seen, logs = [], []
            r = wire.Reader(d, logs.append, handlers={"PING": lambda m: seen.append(m.body) or True})
            r.last_bits = 8
            self.assertIn("已处理", r.deliver(b"PING|1|100\nhi"))
            self.assertIn("已存", r.deliver(b"WAVE|4|100\n1\n2,3,4"))
            self.assertIn("漏了 2 条", r.deliver(b"WAVE|7|100\n1\n2,3,4"))
            files = sorted(os.listdir(d))
            self.assertEqual(seen, ["hi"]); self.assertEqual(len(files), 2)
            self.assertEqual(wire.read_file(os.path.join(d, files[0])).seq, 4)

    def test_strip_sits_clear_of_signal_blocks(self):
        self.g.W_.Send("PING", "x")
        self.assertGreaterEqual(self.strip().x, 48)
        self.pump()                          # agent 认信号只看最左 40 像素


if __name__ == "__main__":
    unittest.main()
