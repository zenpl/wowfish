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
}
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
function Fire(event, a, b) for _, f in ipairs(FRAMES) do if f.events[event] and f.scripts.OnEvent then f.scripts.OnEvent(f, event, a, b) end end end
function Tick(sec) CLOCK = CLOCK + (sec or 0.4) for _, f in ipairs(FRAMES) do if f.scripts.OnUpdate then f.scripts.OnUpdate(f, sec or 0.4) end end end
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
        self.L.execute(STUB + body + "\nG = ForeverQuantGoods")
        self.g = self.L.globals()

    def plan(self, tiers, model="{ level = 560, trend = 0.02 }", lim="{ afford = 50000, age = 600 }"):
        return self.L.eval(f"function() local p, why = G.Plan(4338, {tiers}, {model}, {lim}) return p, why end")()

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
        self.L.execute(f"ForeverQuantDB.waveAt = NOW; G.Consider({item}, {tiers})")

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
        self.assertEqual(len(list(lots.values())), 0)
        self.assertTrue(any("已上架" in s for s in self.g.SAID.values()))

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
        self.L.execute("Tick(); Fire('COMMODITY_PRICE_UPDATED', 560, 22400)")       # 便宜的被人抢走了，报的是正常价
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
        self.L.execute("Tick(); Fire('COMMODITY_PRICE_UPDATED', 200, 8000); G.Act(); Fire('COMMODITY_PURCHASE_SUCCEEDED')")
        self.L.execute("ForeverQuantRecommendations.wave.items[3] = { item_id = 2589, name = 'x', level = 560, trend = 0 }")
        self.consider(item=2589)                                 # 压货上限 1 金，已经压了 80 银：第二种货只能买 20 银的
        self.L.execute("Tick()")
        self.assertEqual(self.calls()[-1], "start 2589 10")

    def test_waits_while_other_trading_is_busy(self):
        self.L.execute("G.Toggle(); ForeverQuantTrade.state = 'ready'")
        self.consider()
        self.L.execute("Tick() Tick()")
        self.assertEqual(self.calls(), [])
        self.L.execute("ForeverQuantTrade.state = 'idle'; Tick()")
        self.assertEqual(self.calls(), ["start 4338 40"])

    def test_stale_plan_is_dropped(self):
        self.L.execute("G.Toggle(); ForeverQuantScan.running = true")
        self.consider()
        self.L.execute("NOW = NOW + 400; ForeverQuantScan.running = false; Tick() Tick()")
        self.assertEqual(self.calls(), [])                       # 等了六分多钟才轮到：挂单早变了，不按旧的买

    def test_api_error_stops_everything(self):
        self.L.execute("G.Toggle(); C_AuctionHouse.StartCommoditiesPurchase = function() error('no such thing') end")
        self.consider()
        self.L.execute("Tick()")
        self.assertFalse(self.g.G.On())
        self.assertTrue(any("已自动停手" in s for s in self.g.SAID.values()))
        self.consider()
        self.L.execute("Tick()")
        self.assertFalse(self.g.G.Wanted())

    def test_falling_item_is_not_bought(self):
        self.L.execute("G.Toggle()")
        self.consider("{ {price=700, qty=40}, {price=2000, qty=300} }", item=8170)
        self.L.execute("Tick()")
        self.assertEqual(self.calls(), [])

    def test_post_price_follows_market_but_never_below_cost(self):
        self.buy()
        self.L.execute("BAG[4338] = 40; ForeverQuantDB.waveLast = { [4338] = { t = NOW, min = 400 } }; Tick(); G.Act()")
        self.assertEqual(self.calls()[-1], "post 40 @399 dur2")                 # 行情掉到 4 银：贴着挂，还是赚的
        self.setUp(); self.buy()
        self.L.execute("BAG[4338] = 40; ForeverQuantDB.waveLast = { [4338] = { t = NOW, min = 210 } }; Tick() Tick()")
        self.assertFalse(self.g.G.Wanted())                                     # 掉到 2 银 10 铜：挂出去要亏，先不挂
        self.assertTrue(any("先不挂" in s for s in self.g.SAID.values()))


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
