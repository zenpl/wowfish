"""大宗捡漏：判断规则（什么算标错价、买多少、挂多少）和整个买入 → 取回 → 上架的流程，在模拟的游戏接口上跑。
用仓库的虚拟环境跑：../.venv/bin/python -m unittest tests.test_goods"""
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
STUB = r'''
NOW, CLOCK, MONEY, AH_OPEN = 1794670000, 100, 1000000, true
BAG = {}                       -- 物品 ID -> 背包里的件数
CALLS = {}                     -- 记下对游戏接口的每次调用
SAID = {}
function time() return NOW end
function GetTime() return CLOCK end
function GetMoney() return MONEY end
function print(s) SAID[#SAID + 1] = s end
AuctionHouseFrame = { IsShown = function() return AH_OPEN end }
ItemLocation = { CreateFromBagAndSlot = function(_, b, s) return { bag = b, slot = s } end }
C_Item = { GetItemCount = function(id) return BAG[id] or 0 end, GetItemNameByID = function(id) return "货" .. id end }
C_Container = {
    GetContainerNumSlots = function(bag) return bag == 0 and 16 or 0 end,
    GetContainerItemID = function(bag, slot) if slot == 3 then for id, n in pairs(BAG) do if n > 0 then return id end end end end,
}
C_AuctionHouse = {
    StartCommoditiesPurchase = function(id, qty) CALLS[#CALLS + 1] = "start " .. id .. " " .. qty end,
    ConfirmCommoditiesPurchase = function(id, qty) CALLS[#CALLS + 1] = "confirm " .. id .. " " .. qty end,
    CancelCommoditiesPurchase = function() CALLS[#CALLS + 1] = "cancel" end,
    PostCommodity = function(loc, dur, qty, price) CALLS[#CALLS + 1] = "post " .. qty .. " @" .. price .. " dur" .. dur end,
    -- 单独查一件货的挂单：查询发出去，下一次 Tick 的末尾回结果（NOW_BOOK[id] 是它现在的挂单）
    MakeItemKey = function(id) return { itemID = id } end,
    SendSearchQuery = function(key) PENDING = key.itemID; SEARCHED[#SEARCHED + 1] = key.itemID end,
    GetNumCommoditySearchResults = function(id) return #(NOW_BOOK[id] or {}) end,
    GetCommoditySearchResultInfo = function(id, i) local t = NOW_BOOK[id][i] return { unitPrice = t.price, quantity = t.qty, numOwnerItems = t.own } end,
}
NOW_BOOK, SEARCHED = {}, {}
FRAMES = {}
function CreateFrame()
    local f = { events = {}, scripts = {} }
    function f:RegisterEvent(e) self.events[e] = true end
    function f:SetScript(k, fn) self.scripts[k] = fn end
    FRAMES[#FRAMES + 1] = f
    return f
end
ForeverQuantDB = {}
ForeverQuantScan = { running = false }
ForeverQuantTrade = { state = "idle" }
ForeverQuantAction = { key = "F6", Bind = function() end }
ForeverQuantRecommendations = { wave = { at = NOW - 600, items = {
    { item_id = 4338, name = "Mageweave Cloth", level = 560, trend = 0.02 },
    { item_id = 8170, name = "Rugged Leather", level = 2000, trend = -0.30 },
} } }
function Press() if G.Wanted() then G.Act() end end      -- 电脑端按一次动作键
function Fire(event, a, b) for _, f in ipairs(FRAMES) do if f.events[event] and f.scripts.OnEvent then f.scripts.OnEvent(f, event, a, b) end end end
function Tick(sec)
    CLOCK = CLOCK + (sec or 0.4)
    for pass = 1, 2 do          -- 买之前先单独查一遍挂单：为了老测试的节奏不变，查询在同一个 Tick 里发出去并回来
        for _, f in ipairs(FRAMES) do if f.scripts.OnUpdate then f.scripts.OnUpdate(f, sec or 0.4) end end
        if not (ForeverQuantGoods and ForeverQuantGoods.look and not ForeverQuantGoods.look.sent) then break end
    end
    if PENDING and not NO_ANSWER then local id = PENDING; PENDING = nil; Fire("COMMODITY_SEARCH_RESULTS_UPDATED", id) end
end
'''
# 正常行情：5 银 60 铜起，一路往上，后面很厚
BOOK = "{ {price=560, qty=300}, {price=565, qty=500}, {price=580, qty=900} }"
# 有人把 40 件标成了 2 银
MISPRICED = "{ {price=200, qty=40}, {price=560, qty=300}, {price=565, qty=500} }"


class GoodsTest(unittest.TestCase):
    def setUp(self):
        from lupa import lua51
        with open(os.path.join(HERE, "..", "addon", "ForeverQuant", "Scan.lua"), encoding="utf-8") as fh:
            src = fh.read()
        body = src[src.index("-- GOODS-BEGIN"):src.index("-- GOODS-END")]
        self.L = lua51.LuaRuntime(unpack_returned_tuples=True)
        self.L.execute(STUB + body + "\nG = ForeverQuantGoods; G.AUTO = true")       # 这些测试测的是自动买的规则；默认已经关了（见 test_auto_buy_is_off_by_default）
        self.g = self.L.globals()

    def plan(self, tiers, model="{ level = 560, trend = 0.02 }", lim="{ afford = 50000, age = 600 }"):
        return self.L.eval(f"function() local p, why = G.Plan(4338, {tiers}, {model}, {lim}) return p, why end")()

    def test_auto_buy_is_off_by_default(self):
        """玩家 2026-12-01：大宗不再主动买。标错价的摆在面前也不买；名单外的货不算高级材料，点名囤的算。"""
        self.L.execute("G.AUTO = false; G.Toggle()")
        self.consider(MISPRICED)
        self.L.execute("Tick(); Press()")
        self.assertEqual(self.calls(), [])
        self.assertTrue(self.g.G.IsMat(248822)); self.assertFalse(self.g.G.IsMat(4338))
        self.L.execute("G.Mat(4338)"); self.assertTrue(self.g.G.IsMat(4338))
        self.L.execute("G.Mat(4338); G.Hoard(4338, 1, 5)"); self.assertTrue(self.g.G.IsMat(4338))

    # ---------- 判断规则 ----------
    def test_mispriced_lot_is_bought_whole(self):
        p, _ = self.plan(MISPRICED)
        self.assertEqual((p.qty, p.cost, p.sell), (40, 8000, 559))
        self.assertEqual(p.net, int(559 * 0.95) * 40 - 8000)

    def test_normal_book_is_left_alone(self):
        self.assertEqual(self.plan(BOOK), (None, "没有明显便宜的"))

    def test_gentle_staircase_is_not_a_bargain(self):
        """一路缓缓走低的阶梯价：最便宜的虽然比 200 件处便宜四成，但买下来只能贴着下一档挂，赚不到三成。"""
        p, why = self.plan("{ {price=330, qty=30}, {price=380, qty=40}, {price=440, qty=40}, {price=500, qty=40}, {price=560, qty=300} }")
        self.assertIsNone(p); self.assertIn("赚不到三成", why)

    def test_big_cheap_volume_is_a_crash_not_a_mistake(self):
        p, why = self.plan("{ {price=200, qty=150}, {price=560, qty=300} }")
        self.assertIsNone(p); self.assertIn("真跌", why)

    def test_needs_a_known_healthy_item(self):
        self.assertIn("没有这件货", self.L.eval(f"function() local p, why = G.Plan(1, {MISPRICED}, nil, {{ afford = 50000, age = 1 }}) return why end")())
        self.assertIn("跌势", self.plan(MISPRICED, "{ level = 560, trend = -0.2 }")[1])
        self.assertIn("太旧", self.plan(MISPRICED, lim="{ afford = 50000, age = 30000 }")[1])
        self.assertIn("对不上", self.plan(MISPRICED, "{ level = 1500, trend = 0 }")[1])          # 平时 15 银的货现在整体 5 银：不认这个"正常价位"
        self.assertIn("对不上", self.plan(MISPRICED, "{ level = 300, trend = 0 }")[1])           # 平时 3 银的货被人堆到 5 银：也不认

    def test_thin_book_is_skipped(self):
        self.assertIn("看不出正常价位", self.plan("{ {price=200, qty=10}, {price=560, qty=50} }")[1])

    def test_spending_cap_limits_quantity(self):
        p, _ = self.plan(MISPRICED, lim="{ afford = 3000, age = 600 }")
        self.assertEqual((p.qty, p.cost), (15, 3000))
        self.assertIn("不够买一件", self.plan(MISPRICED, lim="{ afford = 150, age = 600 }")[1])
        self.assertIn("10 银", self.plan("{ {price=200, qty=2}, {price=560, qty=300} }")[1])       # 两件一共才赚 6 银：不折腾

    # ---------- 整个流程 ----------
    def consider(self, tiers=MISPRICED, item=4338):
        self.L.execute(f"ForeverQuantDB.waveAt = NOW; NOW_BOOK[{item}] = {tiers}; G.Consider({item}, {tiers})")

    def calls(self):
        return list(self.g.CALLS.values())

    def test_off_by_default(self):
        self.consider()
        self.L.execute("Tick() Tick()")
        self.assertEqual(self.calls(), [])
        self.assertFalse(self.g.G.On())

    def buy(self):
        self.L.execute("G.Toggle()")
        self.consider()
        self.L.execute("Tick()")
        self.assertEqual(self.calls(), [])                       # 要报价这一步也得在真实按键里做（否则游戏拦下来）
        self.assertTrue(self.g.G.Wanted())
        self.L.execute("Press()")
        self.assertEqual(self.calls(), ["start 4338 40"])
        self.assertFalse(self.g.G.Wanted())                      # 报价没回来之前不请按键
        self.L.execute("Fire('COMMODITY_PRICE_UPDATED', 200, 8000)")
        self.assertTrue(self.g.G.Wanted())
        self.L.execute("G.Act(); MONEY = MONEY - 8000; Fire('COMMODITY_PURCHASE_SUCCEEDED')")
        self.assertEqual(self.calls()[-1], "confirm 4338 40")
        self.assertFalse(self.g.G.Wanted())

    def test_buy_then_post_after_mail(self):
        self.buy()
        lots = self.g.ForeverQuantDB.goods.lots
        self.assertEqual((lots[1].qty, lots[1].cost, lots[1].sell), (40, 8000, 559))
        self.L.execute("Tick() Tick()")
        self.assertFalse(self.g.G.Wanted())                      # 货还在邮箱里：不挂
        self.L.execute("BAG[4338] = 40; Tick()")
        self.assertTrue(self.g.G.Wanted())
        self.L.execute("G.Act(); BAG[4338] = 0; Tick()")
        self.assertEqual(self.calls()[-1], "post 40 @559 dur2")
        self.assertTrue(any("已上架" in s for s in self.g.SAID.values()))
        self.assertEqual((len(list(lots.values())), bool(lots[1].listed)), (1, True))      # 挂出去了还留在名单上，等结果
        self.L.execute("Tick() Tick()")
        self.assertFalse(self.g.G.Wanted())                      # 货在拍卖行：不会再挂一遍

    def test_expired_lot_comes_back_and_is_relisted(self):
        """挂出去的到期退回来：全数回来的按行情接着挂；只回来一部分的，其余算卖掉，剩下的接着挂；一件没回来的算卖完。"""
        self.buy()
        lots = self.g.ForeverQuantDB.goods.lots
        self.L.execute("BAG[4338] = 40; Tick(); G.Act(); BAG[4338] = 0; Tick()")
        self.L.execute("NOW = NOW + 8 * 3600 + 1800; G.settledAt = nil; Tick()")
        self.assertEqual(len(list(lots.values())), 1)            # 到期不到一小时：先不下结论（信可能还没取）
        self.L.execute("BAG[4338] = 15; NOW = NOW + 3600; G.settledAt = nil; Tick(); NOW = NOW + 90; G.settledAt = nil; Tick()")
        self.assertEqual((lots[1].qty, lots[1].cost, lots[1].listed), (15, 3000, None))
        self.assertTrue(any("退回来 15 件" in s for s in self.g.SAID.values()))
        self.L.execute("ForeverQuantDB.waveLast = { [4338] = { t = NOW, min = 400 } }; Tick()")
        self.assertTrue(self.g.G.Wanted())                       # 行情 4 银、成本 2 银：到卖点，接着挂剩下的 15 件
        self.L.execute("G.Act(); BAG[4338] = 0; Tick()")
        self.assertEqual(self.calls()[-1], "post 15 @399 dur2")
        self.L.execute("NOW = NOW + 10 * 3600; G.settledAt = nil; Tick(); NOW = NOW + 90; G.settledAt = nil; Tick()")
        self.assertEqual(len(list(lots.values())), 0)            # 这回一件没退回来：卖完了

    def test_own_stock_in_bags_is_not_posted(self):
        """背包里原来就有 25 件自己的魔纹布：买的 40 件没取回来之前不挂；取回来后只挂 40 件。"""
        self.L.execute("BAG[4338] = 25")
        self.buy()
        self.L.execute("Tick() Tick()")
        self.assertFalse(self.g.G.Wanted())
        self.L.execute("BAG[4338] = 65; Tick(); G.Act()")
        self.assertEqual(self.calls()[-1], "post 40 @559 dur2")

    def test_quote_higher_than_expected_cancels(self):
        self.L.execute("G.Toggle()")
        self.consider()
        self.L.execute("Tick(); Press(); Fire('COMMODITY_PRICE_UPDATED', 560, 22400)")       # 便宜的被人抢走了，报的是正常价
        self.assertEqual(self.calls(), ["start 4338 40", "cancel"])
        self.assertFalse(self.g.G.Wanted())
        self.assertEqual(self.g.MONEY, 1000000)

    def test_no_keypress_times_out_and_cancels(self):
        self.L.execute("G.Toggle()")
        self.consider()
        self.L.execute("Tick(); Fire('COMMODITY_PRICE_UPDATED', 200, 8000); for i = 1, 40 do Tick() end")
        self.assertEqual(self.calls()[-1], "cancel")
        self.assertFalse(self.g.G.Wanted())

    def test_budget_is_respected(self):
        self.L.execute("G.Toggle(); ForeverQuantDB.goods.budget = 10000")
        self.buy_again = None
        self.consider()
        self.L.execute("Tick(); Press(); Fire('COMMODITY_PRICE_UPDATED', 200, 8000); G.Act(); Fire('COMMODITY_PURCHASE_SUCCEEDED')")
        self.L.execute("ForeverQuantRecommendations.wave.items[3] = { item_id = 2589, name = 'x', level = 560, trend = 0 }")
        self.consider(item=2589)                                 # 压货上限 1 金，已经压了 80 银：第二种货只能买 20 银的
        self.L.execute("Tick(); Press()")
        self.assertEqual(self.calls()[-1], "start 2589 10")

    def test_waits_while_other_trading_is_busy(self):
        self.L.execute("G.Toggle(); ForeverQuantTrade.state = 'ready'")
        self.consider()
        self.L.execute("Tick() Tick()")
        self.assertEqual(self.calls(), [])
        self.L.execute("ForeverQuantTrade.state = 'idle'; Tick(); Press()")
        self.assertEqual(self.calls(), ["start 4338 40"])

    def test_stale_plan_is_dropped(self):
        self.L.execute("G.Toggle(); ForeverQuantScan.running = true")
        self.consider()
        self.L.execute("NOW = NOW + 400; ForeverQuantScan.running = false; Tick() Tick()")
        self.assertEqual(self.calls(), [])                       # 等了六分多钟才轮到：挂单早变了，不按旧的买

    def test_api_error_stops_everything(self):
        self.L.execute("G.Toggle(); C_AuctionHouse.StartCommoditiesPurchase = function() error('no such thing') end")
        self.consider()
        self.L.execute("Tick(); Press()")
        self.assertFalse(self.g.G.On())
        self.assertTrue(any("已自动停手" in s for s in self.g.SAID.values()))
        self.consider()
        self.L.execute("Tick()")
        self.assertFalse(self.g.G.Wanted())

    def test_falling_item_is_swept_when_the_gap_is_real(self):
        """跌势里"标错价"那条不做，但下面一段和上面的厚价位之间是断层的话，买断这条照做（玩家 2026-11-16 定的）。"""
        self.assertIn("跌势", self.plan("{ {price=700, qty=40}, {price=2000, qty=300} }", "{ level = 2000, trend = -0.3 }")[1])
        self.L.execute("G.Toggle()")
        self.consider("{ {price=700, qty=40}, {price=2000, qty=300} }", item=8170)
        self.L.execute("Tick()")
        self.assertEqual(self.calls(), [])                                                     # 没有历史价：不做
        self.L.execute("""ForeverQuantDB.wave = {}; G.hist = nil
            for i = 1, 20 do table.insert(ForeverQuantDB.wave, string.format("#WAVE|%d|8170|1900|400|0|0|0", NOW - i * 600)) end""")
        self.consider("{ {price=700, qty=40}, {price=2000, qty=300} }", item=8170)
        self.L.execute("Tick()")
        self.assertEqual(self.calls(), [])                                                     # 只有三个多小时的记录：可能是刚被拉高，不做
        self.assertIn("钟点", self.g.G.lastWhy[8170])
        self.L.execute("""ForeverQuantDB.wave = {}; G.hist = nil
            for i = 1, 20 do table.insert(ForeverQuantDB.wave, string.format("#WAVE|%d|8170|1900|400|0|0|0", NOW - i * 3600)) end""")
        self.consider("{ {price=700, qty=40}, {price=2000, qty=300} }", item=8170)
        self.L.execute("Tick()")
        self.assertEqual(self.calls(), [])                                                     # 电脑端没有它几天的价：不做
        self.assertIn("电脑端没有", self.g.G.lastWhy[8170])
        self.L.execute("ForeverQuantRecommendations.wave = ForeverQuantRecommendations.wave or {}; ForeverQuantRecommendations.wave.ref = { [8170] = 600 }")
        self.consider("{ {price=700, qty=40}, {price=2000, qty=300} }", item=8170)
        self.L.execute("Tick()")
        self.assertEqual(self.calls(), [])                                                     # 长期只值 6 银：20 银是被拉高的，7 银不是便宜货
        self.L.execute("ForeverQuantRecommendations.wave.ref = { [8170] = 1900 }")
        self.consider("{ {price=700, qty=40}, {price=2000, qty=300} }", item=8170)
        self.L.execute("Tick(); Press()")
        self.assertEqual(self.calls(), ["start 8170 40"])

    def test_buy_ref_is_not_fooled_by_a_pump(self):
        """2026-11-29 时令鱼排：前一天九个钟点都是 2 银上下，游戏关了几小时，再开时已被拉到 10 银并扫了很多遍。按次数的中位数是 10 银，按钟点的是 2 银多。"""
        self.L.execute("""ForeverQuantDB.wave = {}; G.hist = nil
            for h = 12, 20 do table.insert(ForeverQuantDB.wave, string.format("#WAVE|%d|273295|240|400|0|0|0", NOW - h * 3600)) end
            for i = 1, 36 do table.insert(ForeverQuantDB.wave, string.format("#WAVE|%d|273295|1000|400|0|0|0", NOW - i * 600)) end
            ForeverQuantRecommendations.wave = ForeverQuantRecommendations.wave or {}; ForeverQuantRecommendations.wave.ref = { [273295] = 250 }""")
        self.assertEqual(self.g.G.Typical(273295), 1000)
        self.assertEqual(self.g.G.BuyRef(273295), 240)
        self.L.execute("ForeverQuantRecommendations.wave.ref = { [273295] = 150 }")
        self.assertEqual(self.g.G.BuyRef(273295), 180)                                         # 长期平时价 1.5 银：最多按它的 1.2 倍

    def test_hoard_buys_under_the_line_and_never_posts(self):
        """2026-12-01 死亡莲花：点名囤的货，线以下的买、买够为止，买到的不进名单不挂；线以上的不动。"""
        self.L.execute("G.Toggle(); G.Hoard(248822, 8.5, 20)")
        book = "{ {price=79000, qty=6}, {price=84000, qty=5}, {price=90000, qty=40} }"
        self.L.execute(f"G.Consider(248822, {book}); NOW_BOOK[248822] = {book}; ForeverQuantDB.waveAt = NOW")
        self.L.execute("Tick(); Tick(); Press()")
        self.assertEqual(self.calls(), ["start 248822 11"])
        self.L.execute('Fire("COMMODITY_PRICE_UPDATED", 79000 * 6 + 84000 * 5, 79000 * 6 + 84000 * 5); Press(); Fire("COMMODITY_PURCHASE_SUCCEEDED")')
        h = self.g.ForeverQuantDB.goods.hoard[248822]
        self.assertEqual((h.got, h.cost), (11, 79000 * 6 + 84000 * 5))
        self.assertEqual(len(self.g.ForeverQuantDB.goods.lots), 0)
        self.L.execute("BAG[248822] = 11; Tick(); Tick(); Press()")
        self.assertEqual(self.calls(), ["start 248822 11", "confirm 248822 11"])                # 取回背包也不挂
        self.L.execute("G.Consider(248822, { {price=90000, qty=40} })")
        self.assertIn("等", self.g.G.lastWhy[248822])
        self.L.execute("G.Consider(248822, { {price=70000, qty=40} }); ")
        self.assertEqual(self.g.G.queue[1].qty, 9)                                             # 只补还差的 9 件
        self.L.execute("G.queue = {}; G.Hoard(248822)")
        self.assertIsNone(self.g.ForeverQuantDB.goods.hoard[248822])

    # ---------- 买断低价段 ----------
    GLOBE = "{ {price=3088,qty=19}, {price=3188,qty=6}, {price=3200,qty=1}, {price=3700,qty=3}, {price=3900,qty=13}, {price=4500,qty=4}, {price=5100,qty=19}, {price=5200,qty=8}, {price=5400,qty=13}, {price=5498,qty=79}, {price=5998,qty=60} }"

    def sweep(self, tiers, afford=400000, typical=6000):
        return self.L.eval(f"function() local p, why = G.Sweep(7079, {tiers}, {{ afford = {afford}, typical = {typical} }}) return p, why end")()

    def test_sweep_is_capped_by_the_real_going_price(self):
        """2026-11-16 的 Frilled Lichen：一整天都在 25 银成交，上面 70 银挂着 38 件没人买的。那 133 件不是低价段，是正常价。"""
        lichen = "{ {price=2499,qty=8}, {price=2500,qty=1}, {price=2594,qty=119}, {price=3000,qty=3}, {price=3252,qty=2}, {price=7000,qty=38}, {price=8000,qty=7} }"
        self.assertEqual(self.sweep(lichen, typical=30000)[0].sell, 6999)                      # 不看行情的话就会这么干
        p, why = self.sweep(lichen, typical=2550)
        self.assertIsNone(p); self.assertIn("没有够低的一段", why)
        self.assertEqual(self.sweep(self.GLOBE, typical=5000)[0].sell, 5000)                   # 厚价位比平时价高：按平时价挂
        self.assertIn("不知道平时价", self.sweep(self.GLOBE, typical="nil")[1])

    def test_falling(self):
        """便宜分两种：突然冒出来的一批（之前一小时还在平时价附近）可以收；已经滑了一阵的是在跌，估值跟着降、标出来、不自动买断。"""
        def hist(item, lows):                       # lows：从旧到新，每十分钟一个
            n = len(lows)
            return "".join(f'table.insert(ForeverQuantDB.wave, "#WAVE|" .. (NOW - {(n - 1 - k) * 600}) .. "|{item}|{low}|500|0|0|0")\n' for k, low in enumerate(lows))
        self.L.execute("ForeverQuantDB.waveAt = NOW + 7; ForeverQuantDB.wave = {}\n"
                       + hist(1, [888] * 20 + [580])                               # 龙虾：一直 888，这次突然 580
                       + hist(2, [6096] * 12 + [5596] * 5 + [5400, 5400, 3000])      # 火箭燃油：滑了一小时再跳水
                       + hist(3, [888] * 19 + [580, 580]))                         # 砸下来的那批挂了两轮还在：仍然算突然
        F, V = self.L.eval("G.Falling"), self.L.eval("G.Value")
        self.assertFalse(F(1)[0])
        self.assertEqual(V(1)[0], 888)
        fall, rec, typ = F(2)
        self.assertTrue(fall)
        self.assertEqual((rec, typ), (5596, 6096))
        v, src, falling = V(2)
        self.assertEqual((v, falling), (5596, True))
        self.assertIn("在跌", src)
        self.assertFalse(F(3)[0])

    def test_typical_is_the_median_of_our_own_scans(self):
        self.L.execute("""ForeverQuantDB.waveAt = NOW; ForeverQuantDB.wave = {}
            for i = 1, 20 do table.insert(ForeverQuantDB.wave, string.format("#WAVE|%d|7079|%d|150|0|0|0", NOW - i * 600, 5000 + i * 10)) end
            table.insert(ForeverQuantDB.wave, string.format("#WAVE|%d|7079|100|150|0|0|0", NOW - 2 * 86400))      -- 一天以前的不算
            for i = 1, 5 do table.insert(ForeverQuantDB.wave, string.format("#WAVE|%d|99|700|150|0|0|0", NOW - i * 600)) end""")
        self.assertEqual(self.g.G.Typical(7079), 5100)
        self.assertIsNone(self.g.G.Typical(99))                                                # 只扫到过 5 次：不够

    def test_sweep_the_globe_of_water_book(self):
        """2026-11-16 17:11 纯水之球的真实盘面：玩家手动买了 40 银以下的 42 个挂 50 银。系统：连 45 银那 4 个零星的一起买，挂到 51 银那一档下面。"""
        p, _ = self.sweep(self.GLOBE)
        self.assertEqual((p.qty, p.cost, p.sell), (46, 142800 + 18000, 5099))
        self.assertEqual(p.net, int(5099 * 0.95) * 46 - 160800)
        self.assertTrue(p.sweep)

    def test_sweep_needs_a_real_gap(self):
        self.assertIn("没有够低的一段", self.sweep(BOOK)[1])                                  # 正常行情
        p, why = self.sweep("{ {price=330, qty=30}, {price=380, qty=40}, {price=440, qty=40}, {price=500, qty=40}, {price=560, qty=300} }")
        self.assertIsNone(p)                                                                   # 一路缓缓走低：哪一档都不成立
        self.assertIn("阶梯", self.sweep("{ {price=300, qty=30}, {price=450, qty=14}, {price=560, qty=300} }")[1])
        self.assertIn("没有够厚的价位", self.sweep("{ {price=200, qty=10}, {price=560, qty=5}, {price=700, qty=5} }")[1])
        self.assertIn("赚不到三成", self.sweep("{ {price=440, qty=40}, {price=560, qty=300} }")[1])

    def test_sweep_must_afford_the_whole_segment(self):
        p, why = self.sweep(self.GLOBE, afford=100000)
        self.assertIsNone(p); self.assertIn("不够把这一段买断", why)

    def test_big_low_volume_lifts_price_past_thin_walls(self):
        """低价段量够大：上面零星的货（哪怕 15 件一小堆）也一起买，挂到更高、更厚的那一档下面。"""
        p, _ = self.sweep("{ {price=200, qty=200}, {price=500, qty=15}, {price=560, qty=300} }")
        self.assertEqual((p.qty, p.sell), (215, 559))
        p, _ = self.sweep("{ {price=200, qty=40}, {price=500, qty=15}, {price=560, qty=300} }")
        self.assertEqual((p.qty, p.sell), (40, 499))                                           # 量不大：只买到第一个厚价位下面

    def test_sweep_leans_on_our_own_listing(self):
        """我们挂在 50 银，有人压到 30 银：把压价的买掉，挂回和自己同价。自己那一档不买。"""
        p, _ = self.sweep("{ {price=3000, qty=10}, {price=5000, qty=8, own=8}, {price=5100, qty=30} }")
        self.assertEqual((p.qty, p.sell), (10, 5000))
        self.assertIn("自己挂的", self.sweep("{ {price=4000, qty=10, own=10}, {price=5100, qty=30} }")[1])

    HOLD_ORE = """G.Toggle(); G.Typical = function() return 1035 end; G.BuyRef = G.Typical; MONEY = 5000000
            ForeverQuantDB.goods.lots[1] = { id = 11370, name = "黑铁矿石", qty = 235, cost = 220900, sell = 0, t = NOW - 40000, base = 0 }
            BAG[11370] = 235"""

    def test_add_to_a_held_lot_only_when_the_add_is_a_good_trade(self):
        """手里压着 235 件黑铁矿石（成本 9 银 40），上面 8 银 99 是厚价位。加仓和没货时的买断同一套门槛，另加：合起来不亏、不超单次上限、不在跌。"""
        self.L.execute(self.HOLD_ORE)
        self.consider("{ {price=700, qty=100}, {price=899, qty=300} }", item=11370)
        self.assertIn("赚不到三成", self.g.G.lastWhy[11370])                                   # 7 银收、8 银 98 挂：新买的只赚两成，不加
        self.consider("{ {price=500, qty=30}, {price=899, qty=300} }", item=11370)
        self.assertIn("合起来是亏的", self.g.G.lastWhy[11370])                                 # 新买的很赚，但量太少，连手里的一起挂还是亏：不加
        self.L.execute("ForeverQuantDB.goods.perBuy = 300000")
        self.consider("{ {price=500, qty=200}, {price=899, qty=300} }", item=11370)
        self.assertIn("超过单次上限", self.g.G.lastWhy[11370])                                 # 这一种货合计要压 32 金，超过上限 30 金：不加
        self.assertEqual(len(list(self.g.G.queue.values())), 0)
        self.L.execute("ForeverQuantDB.goods.perBuy = 400000")
        self.consider("{ {price=500, qty=200}, {price=899, qty=300} }", item=11370)
        q = self.g.G.queue[1]
        self.assertEqual((q.qty, q.cost, q.sell, q.support), (200, 100000, 898, True))
        self.L.execute("Tick() Press() Fire('COMMODITY_PRICE_UPDATED', 200, 100000) G.Act() MONEY = MONEY - 100000 Fire('COMMODITY_PURCHASE_SUCCEEDED')")
        lot = self.g.ForeverQuantDB.goods.lots[1]
        self.assertEqual((len(list(self.g.ForeverQuantDB.goods.lots.values())), lot.qty, lot.cost, lot.sell), (1, 435, 320900, 898))
        self.L.execute("Tick() Tick()")
        self.assertFalse(self.g.G.Wanted())                                                    # 新买的还在信箱：不挂
        self.L.execute("BAG[11370] = 435; ForeverQuantDB.waveLast = { [11370] = { t = NOW, min = 899 } }; Tick(); G.Act()")
        self.assertEqual(self.calls()[-1], "post 435 @898 dur2")                               # 整批一起挂在厚价位下面
        self.consider("{ {price=400, qty=500}, {price=899, qty=300} }", item=11370)
        self.assertEqual(len(list(self.g.G.queue.values())), 0)                                # 挂着的时候、两小时内不再加

    def test_no_thin_margin_add_up_to_a_higher_wall(self):
        """2026-11-19 黑铁矿石的实况：7 银 ×7、8 银 99 ×142、10 银 ×69。连 8 银 99 那段一起收、整批挂 9 银 99，合起来能赚 3%，
        但新买的只赚 5%，玩家否了（风险太高）：不做。价格在跌的时候更不加。"""
        self.L.execute(self.HOLD_ORE)
        self.consider("{ {price=700, qty=7}, {price=899, qty=142}, {price=1000, qty=69} }", item=11370)
        self.assertEqual(len(list(self.g.G.queue.values())), 0)
        self.assertIn("护盘", self.g.G.lastWhy[11370])
        self.L.execute("G.Falling = function() return true end")
        self.consider("{ {price=500, qty=200}, {price=899, qty=300} }", item=11370)
        self.assertEqual(len(list(self.g.G.queue.values())), 0)
        self.assertIn("在跌", self.g.G.lastWhy[11370])

    def test_listed_stock_counts_toward_the_cap(self):
        self.buy()
        self.L.execute("BAG[4338] = 40; Tick(); G.Act(); BAG[4338] = 0; Tick()")
        self.assertEqual(self.g.G.Held(), 8000)                                                # 挂出去了还没卖：照样算压货
        self.L.execute("NOW = NOW + 9 * 3600 + 600; G.settledAt = nil; Tick(); NOW = NOW + 90; G.settledAt = nil; Tick()")
        self.assertEqual(self.g.G.Held(), 0)                                                   # 到期一小时后没退回来：卖掉了，不再算压货

    def test_looks_up_the_item_before_asking_for_a_quote(self):
        """2026-11-17 实测：不先单独查这件货，报价一直不回来。买之前先查，并拿最新的挂单核一遍。"""
        self.L.execute("G.Toggle()")
        self.consider()
        self.L.execute("Tick(); Press()")
        self.assertEqual(list(self.g.SEARCHED.values()), [4338])
        self.assertEqual(self.calls(), ["start 4338 40"])

    def test_aborts_when_the_book_changed_or_never_answers(self):
        self.L.execute("G.Toggle()")
        self.consider()
        self.L.execute("NOW_BOOK[4338] = { {price=200, qty=10}, {price=560, qty=300} }; Tick()")     # 便宜的被人买走了 30 件
        self.assertNotIn("start 4338 40", self.calls())
        self.assertTrue(any("挂单变了" in s for s in self.g.SAID.values()))
        self.setUp()
        self.L.execute("G.Toggle()")
        self.consider()
        self.L.execute("NO_ANSWER = true; Tick() Tick(6)")
        self.assertNotIn("start 4338 40", self.calls())
        self.assertTrue(any("没等到这件货的挂单" in s for s in self.g.SAID.values()))

    def test_refresh_one_item(self):
        self.L.execute("""NOW_BOOK[7079] = { {price=3000, qty=5, own=0}, {price=3000, qty=5, own=0}, {price=5000, qty=8, own=8}, {price=5100, qty=30, own=0} }
            OKR = G.Refresh(7079, function(t, why) GOT = t end); Tick()""")
        w = self.g.ForeverQuantDB.waveLast[7079]
        self.assertTrue(self.g.OKR)
        self.assertEqual((w.min, w.q0, len(list(w.tiers.values())), w.tiers[1].qty, w.other), (3000, 10, 3, 10, 3000))
        self.assertEqual(len(list(self.g.GOT.values())), 3)
        self.L.execute("AH_OPEN = false; OK2, WHY2 = G.Refresh(7079, function() end)")
        self.assertIn("先打开拍卖行", self.g.WHY2)

    def test_new_caps(self):
        cfg = self.g.G.Cfg()
        self.assertEqual((cfg.budget, cfg.perBuy), (1000000, 400000))

    def test_post_price_follows_market_but_never_below_cost(self):
        self.buy()
        self.L.execute("BAG[4338] = 40; ForeverQuantDB.waveLast = { [4338] = { t = NOW, min = 400 } }; Tick(); G.Act()")
        self.assertEqual(self.calls()[-1], "post 40 @399 dur2")                 # 行情掉到 4 银：贴着挂，还是赚的
        self.setUp(); self.buy()
        self.L.execute("BAG[4338] = 40; ForeverQuantDB.waveLast = { [4338] = { t = NOW, min = 210 } }; Tick() Tick()")
        self.assertFalse(self.g.G.Wanted())                                     # 掉到 2 银 10 铜：挂出去要亏，先不挂
        self.assertTrue(any("还不到卖点" in s for s in self.g.SAID.values()))

    def test_sell_point_depends_on_our_cost_and_how_long_we_held(self):
        """买入均价 2 银。行情 2 银 60 铜：现在挂赚 23%，刚买时要 30% -> 捂着；捂 12 小时还要 28% -> 接着捂；捂满 3 天只要 20% -> 挂；行情涨了按高的挂。"""
        self.buy()
        self.L.execute("BAG[4338] = 40; ForeverQuantDB.waveLast = { [4338] = { t = NOW, min = 261 } }; Tick() Tick()")
        self.assertFalse(self.g.G.Wanted())
        self.L.execute("NOW = NOW + 12 * 3600; ForeverQuantDB.waveLast[4338].t = NOW; Tick() Tick()")
        self.assertFalse(self.g.G.Wanted())                                     # 大宗不轻易降价：12 小时还不放
        self.L.execute("NOW = NOW + 61 * 3600; ForeverQuantDB.waveLast[4338].t = NOW; Tick()")
        self.assertTrue(self.g.G.Wanted())
        self.L.execute("G.Act()")
        self.assertEqual(self.calls()[-1], "post 40 @260 dur2")
        self.setUp(); self.buy()
        self.L.execute("BAG[4338] = 40; ForeverQuantDB.waveLast = { [4338] = { t = NOW, min = 800 } }; Tick(); G.Act()")
        self.assertEqual(self.calls()[-1], "post 40 @799 dur2")                 # 行情比计划的 5 银 59 铜高：按高的挂
        self.setUp(); self.buy()
        self.L.execute("BAG[4338] = 40; NOW = NOW + 60 * 3600; ForeverQuantDB.waveLast = { [4338] = { t = NOW, min = 215 } }; Tick() Tick()")
        self.assertFalse(self.g.G.Wanted())                                     # 捂了 60 小时：214 铜扣抽成只赚 1.5%，远不到要求，还是不卖
        self.L.execute("ForeverQuantDB.waveLast[4338] = { t = NOW, min = 400, other = 300 }; Tick(); G.Act()")
        self.assertEqual(self.calls()[-1], "post 40 @299 dur2")                 # 知道哪些是别人的：压别人的最低价，不压自己
        self.setUp(); self.buy()
        self.L.execute("BAG[4338] = 40; NOW = NOW + 2 * 3600; Tick() Tick()")
        self.assertFalse(self.g.G.Wanted())                                     # 买了两小时、没有新行情：等扫描


if __name__ == "__main__":
    unittest.main()


class SkipLog(unittest.TestCase):
    """没出手的记录：入库、汇总、放宽规则的假设。"""

    def setUp(self):
        import sqlite3
        from quant import goods, inbox
        self.goods, self.db = goods, sqlite3.connect(":memory:")
        body = "\n".join(["765\t没有明显便宜的\t100\t100\t68:20,100:300", "785\t在跌势里\t200\t210\t90:500,200:50",
                          "2447\t没有明显便宜的\t100\t100\t95:5,100:400"])
        self.note = goods._on_wire(self.db, {}, inbox.Message("GOODS|1|1000\n" + body))

    def test_store(self):
        self.assertIn("3 件", self.note)
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM goods_skip").fetchone()[0], 3)

    def test_what_if(self):
        g = self.goods
        self.assertFalse(g.what_if(100, "68:20,100:300", 0.6)[0])            # 便宜 32%：现在的规则不买
        self.assertTrue(g.what_if(100, "68:20,100:300", 0.7)[0])             # 放宽到三成就买了
        self.assertFalse(g.what_if(200, "90:500,200:50", 0.6)[0])            # 便宜的有 500 件：算真跌
        self.assertFalse(g.what_if(100, "95:5,100:400", 0.8)[0])

    def test_report(self):
        txt = self.goods.report(self.db, hours=1, names={765: "宁神花"}, now=1500)
        self.assertIn("2 次  没有明显便宜的", txt)
        self.assertIn("便宜 30% 以上：1 次", txt)
        self.assertIn("宁神花  0.68", txt)
