"""取信走路：把插件放进一个假世界里跑——先"手动"走一遍录路线，再让它自己走。
假世界的坐标顺序、朝向正负、转向键方向都可以反过来：插件不该依赖其中任何一种。"""
import math
import re
import unittest
from pathlib import Path

from lupa import lua51

SRC = Path(__file__).resolve().parents[1] / "addon" / "ForeverQuant" / "Scan.lua"
STUB = """
NOW, PX, PY, PF, COMBAT, MAILOPEN, AHOPEN, NEWMAIL, SAID = 1000, 0, 0, 0, false, false, true, true, {}
INBOX = {}
function GetTime() return NOW end
function UnitPosition() if SWAP then return PY, PX, 0, 1 end return PX, PY, 0, 1 end
function GetPlayerFacing() return PF end
function UnitAffectingCombat() return COMBAT end
function UnitIsDeadOrGhost() return false end
function HasNewMail() return NEWMAIL end
function print(m) SAID[#SAID + 1] = m end
function CreateFrame() return { SetSize = function() end, SetPoint = function() end, SetFrameStrata = function() end, Show = function() end, Hide = function() end,
    SetScript = function() end, CreateTexture = function() return { SetAllPoints = function() end, SetColorTexture = function() end } end } end
UIParent = {}
MailFrame = { IsShown = function() return MAILOPEN end }
AuctionHouseFrame = { IsShown = function() return AHOPEN end }
TradeFrame = { IsShown = function() return TRADEOPEN end }
function CancelTrade() TRADEOPEN = false; CANCELLED = (CANCELLED or 0) + 1 end
function UnitExists(u) return u == "softinteract" and SOFT ~= nil end
function UnitIsPlayer(u) return u == "softinteract" and SOFT == "player" end
function GetInboxNumItems() return #INBOX end
function GetInboxHeaderInfo(i) local m = INBOX[i]; return nil, nil, "x", "y", m.money or 0, m.cod or 0, 3, m.item end
function TakeInboxMoney(i) INBOX[i].money = 0; if not INBOX[i].item then table.remove(INBOX, i) end end
function AutoLootMailItem(i) table.remove(INBOX, i) end
function CloseMail() MAILOPEN = false end
C_Container = { GetContainerNumFreeSlots = function(bag) return bag == 0 and 10 or 0 end }
ForeverQuantDB = {}
S = { running = false }
"""


class World:
    """假世界：每帧 1/60 秒；电脑端 lag 秒后才看到新指令；跑速 7 码/秒，键盘转向 180 度/秒。
    swap：UnitPosition 两个返回值对调；mirror：朝向变大时实际是往另一边转；keyflip：左转键让朝向变小。"""

    def __init__(self, lag=0.08, swap=False, mirror=False, keyflip=False, mail_cone=None):
        self.L = lua51.LuaRuntime()
        src = SRC.read_text(encoding="utf-8")
        block = src[src.index("    local W = { state"):]
        block = block[:block.rindex("\nend")]
        self.L.execute(STUB + "do\n" + block + "\nend")
        self.g = self.L.globals()
        self.g.SWAP = swap
        self.W = self.g.ForeverQuantWalk
        self.lag, self.pending, self.held, self.trace, self.taps = lag, [], 0, [], 0
        self.mirror, self.keyflip, self.mail_cone, self.wall = mirror, keyflip, mail_cone, False

    def said(self):
        return list(self.g.SAID.values())

    def move(self, dt, fwd, turn):
        """turn：+1 = 朝向变大。"""
        g = self.g
        g.PF = (g.PF + turn * math.pi * dt) % (2 * math.pi)
        if fwd and not self.wall:
            g.PX += math.cos(g.PF) * 7 * dt
            g.PY += math.sin(g.PF) * (-1 if self.mirror else 1) * 7 * dt
            g.AHOPEN = False

    def heading_to(self, x, y):
        g = self.g
        return math.atan2((y - g.PY) * (-1 if self.mirror else 1), x - g.PX)

    def frame(self, dt=1 / 60):
        g = self.g
        g.NOW += dt
        self.W.Tick(dt)
        cmd = self.W.cmd
        self.pending.append((g.NOW + self.lag, cmd))
        while self.pending and self.pending[0][0] <= g.NOW:
            new = self.pending.pop(0)[1]
            if new == 6 and self.held != 6:
                self.taps += 1
                if self.W.state == "openMail":
                    ok = True
                    if self.mail_cone is not None:      # 只有朝向落在这个范围里才打得开
                        lo, hi = self.mail_cone
                        ok = lo <= math.degrees(g.PF) % 360 <= hi
                    if ok:
                        g.MAILOPEN, g.AHOPEN = True, False
                elif self.W.state == "openAH":
                    if g.SOFT == "player":              # 面前是玩家：按下去开的是交易窗口
                        g.TRADEOPEN = True
                    elif getattr(self, "ah_delay", 0):   # 拍卖行窗口晚一点才弹出来（真实情况：按键、服务器来回要大半秒）
                        self.ah_at = g.NOW + self.ah_delay
                    else:
                        g.AHOPEN = True
            self.held = new
        if getattr(self, "ah_at", None) and g.NOW >= self.ah_at:
            self.ah_at, g.AHOPEN = None, True
        turn = {2: 1, 4: 1, 3: -1, 5: -1}.get(self.held, 0) * (-1 if self.keyflip else 1)
        if getattr(self, "noturn", False):
            turn = 0
        self.move(dt, self.held in (1, 4, 5), turn)
        self.trace.append((g.PX, g.PY, self.held))

    def wait(self, sec):
        """不管走没走完，过这么多秒。"""
        for _ in range(int(sec * 60)):
            self.frame()

    def run(self, sec):
        for _ in range(int(sec * 60)):
            self.frame()
            if self.W.state == "idle":
                break

    def record(self, pts, start_f=0.0, end_f=None):
        """像人一样手动走一遍：从 pts[0] 出发，先原地转向下一个点再走，最后（可选）转到 end_f，打开信箱。"""
        g = self.g
        g.PX, g.PY, g.PF, g.AHOPEN, g.MAILOPEN = pts[0][0], pts[0][1], start_f, True, False
        self.W.Slash("rec")
        dt = 1 / 60

        def turn_to(want):
            for _ in range(600):
                d = (want - g.PF + math.pi) % (2 * math.pi) - math.pi
                if abs(d) < 0.03:
                    break
                g.NOW += dt
                self.move(dt, False, 1 if d > 0 else -1)
                self.W.Tick(dt)
        for x, y in pts[1:]:
            turn_to(self.heading_to(x, y))
            for _ in range(6000):
                if math.hypot(x - g.PX, y - g.PY) < 0.3:
                    break
                d = (self.heading_to(x, y) - g.PF + math.pi) % (2 * math.pi) - math.pi
                g.NOW += dt
                self.move(dt, True, max(-1, min(1, d * 5)))
                self.W.Tick(dt)
        if end_f is not None:
            turn_to(end_f)
        g.MAILOPEN = True
        g.NOW += dt
        self.W.Tick(dt)
        g.MAILOPEN = False
        self.end = (g.PX, g.PY)
        return self.g.ForeverQuantDB.walk

    def to_start(self, pts, f=1.0):
        g = self.g
        g.PX, g.PY, g.PF, g.AHOPEN, g.MAILOPEN = pts[0][0], pts[0][1], f, True, False


BEND = [(0, 0), (30, 0), (30, 25)]
STRAIGHT = [(0, 0), (-21, 13)]


class WalkTest(unittest.TestCase):
    def test_enables_soft_target_interact_for_keyboard(self):
        """有些客户端默认 SoftTargetInteract=1（只对游戏手柄开），F10 会找不到信箱/拍卖师。走路前自动设为 3，且只设一次。"""
        w = World()
        w.L.execute("""
            SOFT_CVAR = "1"
            SOFT_SET_CALLS = 0
            C_CVar = {
                GetCVar = function(name) if name == "SoftTargetInteract" then return SOFT_CVAR end end,
                SetCVar = function(name, value)
                    if name == "SoftTargetInteract" then SOFT_SET_CALLS = SOFT_SET_CALLS + 1; SOFT_CVAR = value; return true end
                    return false
                end,
            }
        """)
        self.assertTrue(w.W.EnsureInteract())
        self.assertEqual(w.g.SOFT_CVAR, "3")
        self.assertEqual(w.g.SOFT_SET_CALLS, 1)
        self.assertTrue(w.W.EnsureInteract())
        self.assertEqual(w.g.SOFT_SET_CALLS, 1)
        self.assertTrue(any("已自动设为 3" in s for s in w.said()))

    def test_soft_target_cvar_failure_is_reported(self):
        w = World()
        w.L.execute("""
            C_CVar = {
                GetCVar = function(name) return "1" end,
                SetCVar = function(name, value) return false end,
            }
        """)
        self.assertFalse(w.W.EnsureInteract())
        self.assertTrue(any("键盘软目标交互没开" in s for s in w.said()))

    def trip(self, w, pts, sec=150):
        w.to_start(pts)
        r = w.W.Begin(True)
        self.assertTrue(r is True, r)
        before = w.taps
        w.run(sec)
        self.assertEqual(w.W.state, "idle")
        self.assertIn("取信回来了", w.said()[-1])                       # 真的到过信箱、又回来了
        self.assertGreaterEqual(w.taps - before, 2)
        self.assertTrue(w.g.AHOPEN, w.said()[-1])
        self.assertLess(math.hypot(w.g.PX - pts[0][0], w.g.PY - pts[0][1]), 1.6)

    def test_round_trip(self):
        """录一条带拐弯的路，取 3 封信，原路回来，重新打开拍卖行。"""
        w = World()
        c = w.record(BEND)
        self.assertIsNotNone(c.path, w.said()[-2:])
        self.assertFalse(c.amb)
        w.L.execute("INBOX = { { item = true }, { money = 500 }, { item = true, cod = 100 } }")
        self.trip(w, BEND)
        self.assertEqual(len(w.g.INBOX), 1)                              # 到付的那封没动
        self.assertEqual(w.taps, 2)                                      # 信箱按一次、拍卖师按一次
        self.assertIn("拿了 2 封", w.said()[-1])
        i = next(k for k, (x, y, _) in enumerate(w.trace) if x > 26)     # 第一段是沿 x 轴的直线：不该晃
        self.assertLess(max(abs(y) for x, y, _ in w.trace[:i]), 0.6)
        self.assertLess(max(abs(y) for x, y, _ in w.trace if x < 24), 3)  # 拐弯会切一点角，偏差在 3 码以内

    def test_any_convention(self):
        """坐标对调、朝向镜像、转向键反向，八种组合都得走得到——不靠事先知道游戏是哪一种。"""
        for swap in (False, True):
            for mirror in (False, True):
                for keyflip in (False, True):
                    for pts in (BEND, STRAIGHT):
                        with self.subTest(swap=swap, mirror=mirror, keyflip=keyflip, pts=pts):
                            w = World(swap=swap, mirror=mirror, keyflip=keyflip)
                            c = w.record(pts)
                            self.assertIsNotNone(c.path, w.said()[-2:])
                            self.trip(w, pts)

    def test_straight_path_resolves_on_the_way(self):
        """一路没拐弯：录完方向关系定不死（amb），走的过程中自己核对。"""
        w = World(mirror=True)
        c = w.record(STRAIGHT)
        self.assertTrue(c.amb)
        self.trip(w, STRAIGHT)

    def test_strafing_recording_rejected(self):
        """录的时候横着走：朝向和挪动方向对不上，不该录成。"""
        w = World()
        g = w.g
        g.PX, g.PY, g.PF, g.AHOPEN = 0, 0, 0.7, True
        w.W.Slash("rec")
        for _ in range(300):
            g.NOW += 1 / 60
            g.PX += 7 / 60 * math.cos(g.PF + 0.8)
            g.PY += 7 / 60 * math.sin(g.PF + 0.8)
            w.W.Tick(1 / 60)
        g.MAILOPEN = True
        w.W.Tick(1 / 60)
        self.assertIsNone(g.ForeverQuantDB.walk.path)
        self.assertIn("没录成", w.said()[-1])

    def test_rec_needs_ah_open(self):
        w = World()
        w.g.AHOPEN = False
        w.W.Slash("rec")
        self.assertIsNone(w.W.rec)
        self.assertIn("拍卖行打开", w.said()[-1])

    def test_laggy_agent_still_arrives(self):
        """电脑端慢到 0.2 秒才反应，也得走得到（可以晃，不能转圈）。"""
        w = World(lag=0.2)
        w.record(BEND)
        self.trip(w, BEND)

    def test_mailbox_needs_other_facing(self):
        """录的时候是用鼠标点开信箱的，朝向其实没对着它：到了以后换角度再试，打开后记住新朝向。"""
        w = World(mail_cone=(140, 200))
        c = w.record(BEND, end_f=math.radians(90))
        self.trip(w, BEND)
        self.assertGreater(w.taps, 2)
        f = math.degrees(c.path[len(c.path)].f) % 360
        self.assertTrue(140 <= f <= 200, f)
        w.taps = 0
        w.g.NOW += 3600
        self.trip(w, BEND)
        self.assertEqual(w.taps, 2)                                      # 第二趟一次就开

    def test_back_only_from_mailbox(self):
        """人停在信箱跟前：/fq walk go 只走回程。"""
        w = World()
        w.record(BEND)
        w.g.AHOPEN = False
        r = w.W.Begin(True)
        self.assertTrue(r is True, r)
        w.run(60)
        self.assertTrue(w.g.AHOPEN, w.said()[-1])

    def test_stuck_stops(self):
        w = World()
        w.record(BEND)
        w.to_start(BEND, f=0)
        w.W.Begin(True)
        w.wall = True
        w.run(20)
        self.assertEqual((w.W.state, w.W.cmd), ("idle", 0))
        self.assertIn("卡住", w.said()[-1])

    def test_failure_resumes_instead_of_switching_off(self):
        """半路卡住：开关不关，一分钟后自己从停下的地方走回拍卖师、重新打开拍卖行。"""
        w = World()
        w.record(BEND)
        w.g.ForeverQuantDB.walk.on = True
        w.to_start(BEND, f=0)
        w.W.Begin(True)
        w.run(3)
        w.wall = True
        w.run(10)
        self.assertEqual(w.W.state, "idle")
        self.assertIn("自己再试", w.said()[-1])
        self.assertTrue(w.g.ForeverQuantDB.walk.on)
        self.assertGreater(w.g.PX, 5)
        w.wall, w.g.AHOPEN = False, False
        w.wait(120)
        self.assertEqual(w.W.state, "idle")
        self.assertTrue(w.g.AHOPEN, w.said()[-3:])
        self.assertLess(math.hypot(w.g.PX, w.g.PY), 1.6)
        self.assertTrue(w.g.ForeverQuantDB.walk.on)

    def test_frame_hitch_is_not_a_failure(self):
        """关信箱那一下游戏会卡一两秒（画面不动、人也不动）：不能当成卡住或转不动身。路上随便哪儿卡都一样。"""
        w = World()
        w.record(BEND)
        w.g.ForeverQuantDB.walk.on = True
        w.L.execute("INBOX = { { item = true } }")
        w.to_start(BEND)
        self.assertTrue(w.W.Begin(True) is True)
        seen, hitches = None, 0
        for _ in range(150 * 60):
            w.frame()
            st = w.W.state
            if st == "idle":
                break
            if (seen == "taking" and st == "toAH") or (st in ("toMail", "toAH") and len(w.trace) % 240 == 0):
                for _ in range(3):                                       # 连着三帧、每帧卡 0.7 秒
                    w.g.NOW += 0.7
                    w.W.Tick(0.7)
                hitches += 1
            seen = st
        self.assertIn("取信回来了", w.said()[-1])
        self.assertGreater(hitches, 2)
        self.assertTrue(w.g.AHOPEN)

    def test_three_failures_switch_off(self):
        w = World()
        w.record(BEND)
        w.g.ForeverQuantDB.walk.on = True
        w.to_start(BEND, f=0)
        w.W.Begin(True)
        w.run(3)
        w.wall, w.g.AHOPEN = True, False
        w.wait(400)
        self.assertEqual(w.W.state, "idle")
        self.assertFalse(w.g.ForeverQuantDB.walk.on)
        self.assertIn("连着 3 次", w.said()[-1])
        n = len(w.said())
        w.wait(200)
        self.assertEqual(len(w.said()), n)                               # 关了就不再动

    def test_resume_refuses_far_from_route(self):
        w = World()
        w.record(BEND)
        w.g.ForeverQuantDB.walk.on = True
        w.to_start(BEND, f=0)
        w.W.Begin(True)
        w.run(3)
        w.wall = True
        w.run(10)
        w.wall, w.g.AHOPEN, w.g.PY = False, False, 40
        w.wait(90)
        self.assertEqual(w.W.state, "idle")
        self.assertFalse(w.g.ForeverQuantDB.walk.on)
        self.assertIn("接不上", w.said()[-1])

    def test_turn_key_dead_stops(self):
        """转向键不起作用（人不转身）：一秒半就停，不会一直按着。"""
        w = World()
        w.record(BEND)
        w.to_start(BEND, f=3.0)
        w.W.Begin(True)
        w.noturn = True
        w.run(20)
        self.assertEqual((w.W.state, w.W.cmd), ("idle", 0))
        self.assertIn("没转身", w.said()[-1])
        self.assertLess(w.g.NOW - 1000, 60)

    def test_combat_stops_and_too_far_refuses(self):
        w = World()
        w.record(BEND)
        w.to_start(BEND)
        w.W.Begin(True)
        w.run(1)
        w.g.COMBAT = True
        w.run(1)
        self.assertEqual((w.W.state, w.W.cmd), ("idle", 0))
        w.g.COMBAT, w.g.PX = False, 100
        ok, why = w.W.Begin(True)
        self.assertFalse(ok)
        self.assertIn("太远", why)

    def test_interact_never_opens(self):
        """到了信箱跟前转一圈按 9 次都没开：停手，不会一直按。"""
        w = World(mail_cone=(400, 500))
        w.record(BEND)
        w.to_start(BEND)
        w.W.Begin(True)
        w.run(120)
        self.assertEqual(w.W.state, "idle")
        self.assertEqual(w.taps, 9)
        self.assertIn("没打开信箱", w.said()[-1])

    def test_facing_at_auctioneer_does_not_drift(self):
        # 2026-12-12：拍卖行窗口比色块晚弹出来，每一趟都把"当时的朝向"错记成基准，几天下来人背对着拍卖师站。
        w = World()
        w.ah_delay = 0.8
        c = w.record(BEND, start_f=math.radians(200), end_f=None)
        f0 = c.path[1].f
        for _ in range(12):
            w.g.AHOPEN = True
            self.assertTrue(w.W.Begin(True) is True)
            w.run(120)
            self.assertEqual(w.W.state, "idle")
            self.assertTrue(w.g.AHOPEN)
        self.assertAlmostEqual(c.path[1].f, f0, places=6)
        d = (w.g.PF - f0 + math.pi) % (2 * math.pi) - math.pi
        self.assertLess(abs(math.degrees(d)), 25)

    def test_learned_facing_is_bounded_by_recorded_one(self):
        w = World()
        c = w.record(BEND, start_f=math.radians(200), end_f=None)
        base = c.path[1]
        w.W.pressOff = 0
        self.assertFalse(w.W.Learned(base, math.radians(230), c.f0))          # 没偏角度就打开的：不学
        w.W.pressOff = math.radians(40)
        self.assertTrue(w.W.Learned(base, math.radians(240), c.f0))           # 偏了 40 度才打开：学
        self.assertAlmostEqual(math.degrees(base.f), 240, places=3)
        self.assertFalse(w.W.Learned(base, math.radians(40), c.f0))           # 离录的朝向 160 度：不学
        self.assertAlmostEqual(math.degrees(base.f), 240, places=3)
        w.g.AHOPEN = True
        w.W.Slash("face 257")
        self.assertAlmostEqual(math.degrees(c.path[1].f), 257, places=3)
        self.assertAlmostEqual(math.degrees(c.f0), 257, places=3)

    def test_player_in_front_is_not_pressed(self):
        """回到拍卖师跟前，面前对准的是玩家：不按互动键（按了就是交易）；他走开后再按，拍卖行照常打开。"""
        w = World()
        w.record(BEND)
        w.to_start(BEND)
        w.W.Begin(True)
        for _ in range(60 * 150):
            w.frame()
            if w.W.state == "openAH":
                break
        self.assertEqual(w.W.state, "openAH")
        taps = w.taps
        w.g.SOFT = "player"
        w.wait(4)
        self.assertEqual(w.taps, taps)
        self.assertFalse(w.g.TRADEOPEN)
        w.g.SOFT = None
        w.wait(6)
        self.assertTrue(w.g.AHOPEN)
        self.assertEqual(w.W.state, "idle")

    def test_trade_window_is_closed(self):
        """还是开出了交易窗口（按下去那一刻有人凑过来）：关掉它，接着把拍卖行打开。"""
        w = World()
        w.record(BEND)
        w.to_start(BEND)
        w.W.Begin(True)
        for _ in range(60 * 150):
            w.frame()
            if w.W.state == "openAH":
                break
        w.g.TRADEOPEN = True
        w.wait(1)
        self.assertFalse(w.g.TRADEOPEN)
        self.assertEqual(w.g.CANCELLED, 1)
        w.wait(8)
        self.assertTrue(w.g.AHOPEN)
        self.assertEqual(w.W.state, "idle")

    def test_auto_start_conditions(self):
        w = World()
        w.record(BEND)
        w.to_start(BEND)
        w.g.ForeverQuantDB.walk.on = True
        w.g.NEWMAIL = False
        for _ in range(400):
            w.frame()
        self.assertEqual(w.W.state, "idle")                              # 没新信：不出发
        w.g.NEWMAIL = True
        w.g.S.running = True
        for _ in range(400):
            w.frame()
        self.assertEqual(w.W.state, "idle")                              # 正在扫描：不出发
        w.g.S.running = False
        for _ in range(400):
            w.frame()
        self.assertNotEqual(w.W.state, "idle")

    def test_demand_triggers_trip_and_hourly_cap(self):
        w = World()
        w.record(BEND)
        w.to_start(BEND)
        g, W = w.g, w.W
        c = g.ForeverQuantDB.walk
        W.lastTrip = g.NOW - 4 * 60                                      # 上一趟 4 分钟前
        self.assertEqual(W.Due(c, g.NOW), (False, "没有货要取"))          # 只有货款：等 20 分钟的例行那一趟
        self.assertEqual(W.Due(c, g.NOW + 17 * 60), (True, "例行"))
        g.ForeverQuantDB.holdings = w.L.eval("{ { target = 20000 }, { vendor = true }, { fail = 2 } }")
        self.assertEqual(W.Pending(), (1, 2))                            # 判了卖店的、挂不上的不算
        self.assertEqual(W.Due(c, g.NOW)[0], False)                      # 刚买到：等 45 秒看还有没有
        self.assertEqual(W.Due(c, g.NOW + 50), (True, "有货要取"))
        W.lastTrip = g.NOW
        self.assertEqual(W.Due(c, g.NOW + 60), (False, "刚去过"))         # 两趟至少隔 3 分钟
        W.staleN, W.lastTrip = 1, g.NOW - 4 * 60
        self.assertEqual(W.Due(c, g.NOW + 60), (False, "没有货要取"))      # 上一趟没取到的那一件：不再为它专门跑
        g.ForeverQuantDB.holdings = w.L.eval("{ { target = 20000 }, { target = 100 } }")
        self.assertEqual(W.Due(c, g.NOW + 60)[0], False)                 # 又多了一件：算新需求（先等 45 秒）
        self.assertEqual(W.Due(c, g.NOW + 120), (True, "有货要取"))
        W.staleN = None
        g.ForeverQuantTrade = w.L.eval("{ InBags = function() return true end }")
        self.assertEqual(W.Pending(), (0, 0))                            # 已经在背包里的不用取
        g.ForeverQuantTrade = None
        c.on = True
        W.lastTrip, W.pendAt = g.NOW - 4 * 60, g.NOW - 60
        W.trips = w.L.eval("{ NOW - 3000, NOW - 2400, NOW - 1800, NOW - 1200, NOW - 600, NOW - 360 }")
        c.cap = 6
        for _ in range(400):
            w.frame()
        self.assertEqual(W.state, "idle")                                # 一小时内已经 6 趟：不去
        c.cap = 7
        for _ in range(400):
            w.frame()
        self.assertNotEqual(W.state, "idle")                             # 有货要取：不等 20 分钟


    def test_experiment_mail_can_wait_in_inbox_and_money_is_still_taken(self):
        w = World()
        g, W = w.g, w.W
        g.HOLD = True
        w.L.execute('HELD = { ["实验剑"] = true }')
        g.ForeverQuantThin = w.L.eval('{ HoldInMail=function(h) return HOLD and h.keepInMail == true end, HoldMailName=function(n) return HOLD and HELD[n] == true end }')
        g.ForeverQuantDB.holdings = w.L.eval("{ { name='实验剑', target=20000, keepInMail=true }, { name='正常甲', target=10000 } }")
        self.assertEqual(W.Pending(), (1, 1))                              # 实验组的邮件不算“要去取”的普通库存
        g.INBOX = w.L.eval('{ {money=500,item=true,name="实验剑"}, {money=0,item=true,name="正常甲"} }')
        w.L.execute('function GetInboxItem(i, j) return INBOX[i].name end')
        def take():
            r = W.TakeOne()
            return r[0] if isinstance(r, tuple) else r
        self.assertTrue(bool(take()))                                      # 先取走正常货
        self.assertEqual(len(list(g.INBOX.values())), 1)
        self.assertTrue(bool(take()))                                      # 实验组邮件里的货款照取
        self.assertEqual(g.INBOX[1].money, 0)
        self.assertTrue(bool(g.INBOX[1].item))
        self.assertFalse(bool(take()))                                     # 只剩实验组流拍货：留在邮箱
        self.assertEqual(len(list(g.INBOX.values())), 1)
        self.assertEqual(g.INBOX[1].name, "实验剑")
        g.HOLD = False
        self.assertEqual(W.Pending(), (2, 3))                              # 到出货窗口重新算待取
        self.assertTrue(bool(take()))
        self.assertEqual(len(list(g.INBOX.values())), 0)                   # 可以在要卖时取出来


if __name__ == "__main__":
    unittest.main()
