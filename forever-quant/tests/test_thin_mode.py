# -*- coding: utf-8 -*-
"""薄盘实验模式（空盘收筹/高锚阶梯/约半SKU A-B）的 Lua 5.1 测试。"""
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

from lupa import lua51

ROOT = Path(__file__).resolve().parents[1]
EST = timezone(timedelta(hours=-5))


def et(y, m, d, hh, mm=0):
    return int(datetime(y, m, d, hh, mm, tzinfo=EST).timestamp())


def arm(item_id, name):
    h = 5381
    for ch in f"{item_id}:{name}".encode("utf-8"):
        h = (h * 33 + ch) % 2147483647
    return "thin" if h % 100 < 50 else "control"


class ThinModeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.L = L = lua51.LuaRuntime(unpack_returned_tuples=True)
        L.execute(r'''
local function mock() local m = {}
  return setmetatable(m, { __index = function(t, k) return function(...) return t end end, __call = function(t) return t end })
end
function CreateFrame() return mock() end
UIParent, Minimap, WorldFrame, GameTooltip, AuctionHouseFrame = mock(), mock(), mock(), mock(), mock()
UISpecialFrames = {}; function tinsert(t, v) table.insert(t, v) end
NOW = 0
function time() return NOW end; function date(fmt, t) return os.date(fmt, t) end
function GetTime() return 100 end; function GetMoney() return 50000 end
function print(...) LAST = table.concat({...}, " ") end
function hooksecurefunc() end
SlashCmdList = {}
ERR_AUCTION_SOLD_S = "你的拍卖品%s已售出。"; ERR_AUCTION_EXPIRED_S = "你的拍卖品%s已过期。"
ForeverQuantScan = { running = false }
ForeverQuantDB = { ledger = {}, holdings = {}, log = {}, trade = {} }
function UnitName() return "tester" end; function UnitGUID() return "Player-1" end; function GetRealmName() return "Realm" end
QUALITY = {}
C_Item = { GetItemInfo = function(id) return "物品" .. tostring(id), nil, QUALITY[id] or 2, 20, 15, nil, nil, nil, nil, nil, 10 end,
           GetItemInfoInstant = function(id) return id, "", "", "", 1, 0, 0 end, GetItemCount = function() return 0 end }
C_Container = { GetContainerNumFreeSlots = function() return 0 end, GetContainerNumSlots = function() return 0 end,
                GetContainerItemInfo = function() return nil end, PickupContainerItem = function() end }
function ClearCursor() end; function CursorHasItem() return false end; function DeleteCursorItem() end
function UnitIsDeadOrGhost() return false end
StaticPopupDialogs = {}
StaticPopupShow = function() return nil end
''')
        L.execute((ROOT / "addon/ForeverQuantData/Recommendations.lua").read_text(encoding="utf-8"))
        L.execute((ROOT / "addon/ForeverQuant/Core.lua").read_text(encoding="utf-8"))
        cls.g = L.globals()
        L.execute("ForeverQuantLedger.Build = function() return {} end")
        L.execute("ForeverQuantAction.key = 'F6'; ForeverQuantAction.keyIdx = 1; ForeverQuantAction.Bind = function() end")

    def setUp(self):
        self.L.execute("""
NOW = 0
ForeverQuantDB.holdings = {}; ForeverQuantDB.priceLow = nil; ForeverQuantDB.thin = nil; ForeverQuantDB.ledger = {}
ForeverQuantLedger.rows = {}
ForeverQuantTrade.cancelQ = {}; ForeverQuantTrade.cancelAt = nil; ForeverQuantTrade.stock = nil; ForeverQuantTrade.stockAt = nil
ForeverQuantThin.Invalidate()
""")

    def h(self, iid, name, suffix=14312, cost=1000, target=5000):
        return dict(item_id=iid, suffix_id=suffix, name=name, cost=cost, target=target)

    def test_stable_half_assignment(self):
        C = self.g.ForeverQuantThin
        self.assertEqual(C.Arm(12345, "测试之斥候腰带"), arm(12345, "测试之斥候腰带"))
        thin = sum(C.Arm(i, f"测试装备{i}") == "thin" for i in range(1, 5001))
        self.assertGreater(thin, 2300)
        self.assertLess(thin, 2700)
        # 与后缀ID无关，只依赖物品ID+全名；同一SKU在买入/流拍后不会换组。
        self.assertEqual(C.Arm(12345, "测试之斥候腰带"), C.Arm(12345, "测试之斥候腰带"))

    def test_us_eastern_weekday_weekend_and_windows(self):
        C = self.g.ForeverQuantThin
        self.g.NOW = et(2026, 12, 21, 19)      # Monday 19:00 EST
        info = C.DayInfo(self.g.NOW)
        harvest, day, hour = info[0], info[1], info[2]
        self.assertTrue(bool(harvest)); self.assertEqual(day, "weekday")
        self.g.NOW = et(2026, 12, 20, 19)      # Sunday 19:00 EST
        info = C.DayInfo(self.g.NOW); harvest, day = info[0], info[1]
        self.assertTrue(bool(harvest)); self.assertEqual(day, "weekend")
        # Same China-date symptom: Monday 00:30 Beijing = Sunday 11:30 EST (weekend).
        self.g.NOW = et(2026, 12, 20, 11, 30)
        day = C.DayInfo(self.g.NOW)[1]
        self.assertEqual(day, "weekend")
        self.g.NOW = et(2026, 12, 22, 3)       # Tuesday 03:00 EST: sell window, still 15h to harvest
        info = C.DayInfo(self.g.NOW); harvest, day = info[0], info[1]
        self.assertFalse(bool(harvest)); self.assertEqual(day, "weekday")
        self.assertEqual(C.SecondsToHarvest(self.g.NOW), 15 * 3600)
        # 16:30 EST only 1.5h to 18:00 → 2小时挂单已不能新挂；15:59 still OK.
        self.assertLess(C.SecondsToHarvest(et(2026, 12, 22, 16, 30)), 2 * 3600)
        self.assertGreater(C.SecondsToHarvest(et(2026, 12, 22, 15, 59)), 2 * 3600)

    def test_thin_arm_blocks_posting_in_harvest_but_control_and_off_do_not(self):
        g = self.g
        T = g.ForeverQuantTrade
        name = next(f"测试腰带{i}" for i in range(99) if arm(77100 + i, f"测试腰带{i}") == "thin")
        iid = 77100 + int(name.replace("测试腰带", ""))
        ctrl = next(f"测试腰带{i}" for i in range(99, 198) if arm(77100 + i, f"测试腰带{i}") == "control")
        ciid = 77100 + int(ctrl.replace("测试腰带", ""))
        g.NOW = et(2026, 12, 21, 19)          # Monday EST harvest
        g.ForeverQuantDB.holdings = self.L.table_from([self.h(iid, name), self.h(ciid, ctrl)], recursive=True)
        g.ForeverQuantLedger.rows = self.L.table_from([
            dict(item_id=iid, suffix_id=14312, name=name, status="sold", price=5000, took=600, dur=2, sold=g.NOW - 1000),
            dict(item_id=iid, suffix_id=14312, name=name, status="sold", price=5000, took=700, dur=2, sold=g.NOW - 2000),
        ], recursive=True)
        self.assertTrue(T.Postable(g.ForeverQuantDB.holdings[1]))    # 未启用实验时走基线
        self.assertTrue(T.Postable(g.ForeverQuantDB.holdings[2]))   # 对照组原逻辑照常挂
        g.ForeverQuantThin.Enable(True)
        self.assertFalse(T.Postable(g.ForeverQuantDB.holdings[1]))
        self.assertTrue(T.Postable(g.ForeverQuantDB.holdings[2]))
        g.NOW = et(2026, 12, 22, 3)           # sell window
        self.assertTrue(T.Postable(g.ForeverQuantDB.holdings[1]))
        g.ForeverQuantThin.Enable(False)
        self.assertTrue(T.Postable(g.ForeverQuantDB.holdings[1]))

    def test_target_eight_blocks_extra_buys_for_experiment_only(self):
        g = self.g
        g.ForeverQuantDB.thin = self.L.table_from(dict(enabled=True, target=2), recursive=True)
        self.assertEqual(g.ForeverQuantThin.Cfg().target, 8)       # 旧存盘的单SKU2自动迁移到8
        g.ForeverQuantDB.thin = None
        name = next(f"测试护腕{i}" for i in range(99) if arm(77200 + i, f"测试护腕{i}") == "thin")
        iid = 77200 + int(name.replace("测试护腕", ""))
        ctrl = next(f"测试护腕{i}" for i in range(99, 198) if arm(77200 + i, f"测试护腕{i}") == "control")
        ciid = 77200 + int(ctrl.replace("测试护腕", ""))
        g.NOW = et(2026, 12, 21, 19)
        g.ForeverQuantLedger.rows = self.L.table_from([
            dict(item_id=iid, suffix_id=14312, name=name, status="sold", price=5000, took=600, dur=2, sold=g.NOW - 1000),
            dict(item_id=iid, suffix_id=14312, name=name, status="sold", price=5000, took=700, dur=2, sold=g.NOW - 2000),
        ], recursive=True)
        g.ForeverQuantThin.Enable(True)
        op = self.L.table_from(dict(item_id=iid, suffix_id=14312, name=name, strategy="GEAR", max_unit_price=1000, target_unit_price=5000), recursive=True)
        self.assertFalse(g.ForeverQuantThin.BuyBlocked(op))
        g.ForeverQuantDB.holdings = self.L.table_from([self.h(iid, name) for _ in range(7)], recursive=True)
        self.assertFalse(g.ForeverQuantThin.BuyBlocked(op))
        g.ForeverQuantDB.holdings = self.L.table_from([self.h(iid, name) for _ in range(8)], recursive=True)
        self.assertTrue(g.ForeverQuantThin.BuyBlocked(op))
        self.assertIsNotNone(g.ForeverQuantDB.holdings[1])
        cop = self.L.table_from(dict(item_id=ciid, suffix_id=14312, name=ctrl, strategy="GEAR"), recursive=True)
        self.assertFalse(g.ForeverQuantThin.BuyBlocked(cop))
        op["marked"] = "want"
        self.assertFalse(g.ForeverQuantThin.BuyBlocked(op))           # 人工点“要”不被实验限度拦住
        op["marked"] = None; op["guard"] = True
        self.assertFalse(g.ForeverQuantThin.BuyBlocked(op))

    def test_anchor_price_ladder_and_one_visible_listing(self):
        g = self.g
        C = g.ForeverQuantThin
        T = g.ForeverQuantTrade
        name = next(f"测试护腿{i}" for i in range(99) if arm(77300 + i, f"测试护腿{i}") == "thin")
        iid = 77300 + int(name.replace("测试护腿", ""))
        g.NOW = et(2026, 12, 22, 3)
        C.Enable(True)
        # OwnSold/Fast read Ledger.rows directly; two normal 10-minute sales give base 5000c.
        sold_rows = [dict(item_id=iid, suffix_id=14312, name=name, status="sold", price=5000, took=600, dur=2, sold=g.NOW - 1000),
                     dict(item_id=iid, suffix_id=14312, name=name, status="sold", price=5000, took=700, dur=2, sold=g.NOW - 2000)]
        g.ForeverQuantLedger.rows = self.L.table_from(sold_rows, recursive=True)
        h1 = self.h(iid, name)
        h2 = self.h(iid, name)
        h3 = self.h(iid, name)
        g.ForeverQuantDB.holdings = self.L.table_from([h1, h2], recursive=True)
        live1, live2 = g.ForeverQuantDB.holdings[1], g.ForeverQuantDB.holdings[2]
        self.assertTrue(T.Postable(live1))
        self.assertTrue(C.Price(live1))
        first_ask = live1.post
        self.assertEqual(first_ask, 6000)       # base5000 × (1+0.20+0.10*0)=6000
        # 真挂了以后 awaiting + 外部在挂 → 第二件不能跟着挂。
        C.OnLedger("POST", name, first_ask)
        open_rows = list(sold_rows) + [dict(item_id=iid, suffix_id=14312, name=name, status="open", price=first_ask, qty=1, posted=g.NOW)]
        g.ForeverQuantLedger.rows = self.L.table_from(open_rows, recursive=True)
        self.assertFalse(T.Postable(live2))
        # 第一件卖掉：阶梯+1档；第二件下一口为6500，不允许再挂第二件。
        C.OnLedger("SOLD", name, first_ask)
        open_rows = [dict(r) for r in sold_rows] + [dict(item_id=iid, suffix_id=14312, name=name, status="sold", price=first_ask, took=300, dur=2, sold=g.NOW)]
        g.ForeverQuantLedger.rows = self.L.table_from(open_rows, recursive=True)
        self.assertTrue(T.Postable(live2))
        self.assertEqual(C.Cfg().states[name].level, 1)
        self.assertTrue(C.Price(live2))
        self.assertEqual(live2.post, 6500)
        # 第二件流拍：降一档回0；第三件下一口回到6000。
        C.OnLedger("POST", name, 6500)
        open_rows = [dict(r) for r in sold_rows] + [dict(item_id=iid, suffix_id=14312, name=name, status="open", price=6500, qty=1, posted=g.NOW)]
        g.ForeverQuantLedger.rows = self.L.table_from(open_rows, recursive=True)
        g.ForeverQuantDB.holdings = self.L.table_from([self.h(iid, name), self.h(iid, name)], recursive=True)
        self.assertFalse(T.Postable(g.ForeverQuantDB.holdings[1]))
        C.OnLedger("EXPIRED", name, 0)
        self.assertEqual(C.Cfg().states[name].level, 0)
        g.ForeverQuantDB.holdings = self.L.table_from([self.h(iid, name), self.h(iid, name), self.h(iid, name)], recursive=True)
        live3 = g.ForeverQuantDB.holdings[1]
        # 该货已流拍回来：没有在挂；把旧的测试账页清掉，按剩余一件处理。
        open_rows = [dict(r) for r in sold_rows if r["status"] == "sold"]
        g.ForeverQuantLedger.rows = self.L.table_from(open_rows, recursive=True)
        self.assertTrue(T.Postable(live3))
        self.assertTrue(C.Price(live3))
        self.assertEqual(live3.post, 6000)

    def test_late_sell_window_and_status_no_data(self):
        g = self.g
        C = g.ForeverQuantThin
        C.Enable(True)
        name = next(f"测试披风{i}" for i in range(99) if arm(77400 + i, f"测试披风{i}") == "thin")
        iid = 77400 + int(name.replace("测试披风", ""))
        g.NOW = et(2026, 12, 22, 16, 30)
        self.L.execute("ForeverQuantDB.walk = {on=true}")
        g.ForeverQuantLedger.rows = self.L.table_from([
            dict(item_id=iid, suffix_id=14312, name=name, status="sold", price=5000, took=600, dur=2, sold=g.NOW - 1000),
            dict(item_id=iid, suffix_id=14312, name=name, status="sold", price=5000, took=700, dur=2, sold=g.NOW - 2000),
        ], recursive=True)
        g.ForeverQuantDB.holdings = self.L.table_from([self.h(iid, name)], recursive=True)
        self.assertFalse(g.ForeverQuantTrade.Postable(g.ForeverQuantDB.holdings[1]))
        g.NOW = et(2026, 12, 22, 15, 59)
        self.assertTrue(g.ForeverQuantTrade.Postable(g.ForeverQuantDB.holdings[1]))
        self.assertIn("薄盘实验", C.Status())

    def test_dedicated_thin_view_renders_phase_shadow_price_and_tab(self):
        g = self.g
        C = g.ForeverQuantThin
        name = next(f"测试长靴{i}" for i in range(99) if arm(77500 + i, f"测试长靴{i}") == "thin")
        iid = 77500 + int(name.replace("测试长靴", ""))
        g.NOW = et(2026, 12, 21, 19)          # Monday EST harvest
        C.Enable(True)
        g.ForeverQuantDB.holdings = self.L.table_from([self.h(iid, name)], recursive=True)
        g.ForeverQuantLedger.rows = self.L.table_from([
            dict(item_id=iid, suffix_id=14312, name=name, status="sold", price=5000, took=600, dur=2, sold=g.NOW - 1000),
            dict(item_id=iid, suffix_id=14312, name=name, status="sold", price=5000, took=700, dur=2, sold=g.NOW - 2000),
        ], recursive=True)
        rows = C.Rows()
        self.assertGreaterEqual(len(list(rows.values())), 1)
        r = rows[1]
        self.assertEqual(r.name, name)
        self.assertIn("空盘收筹", r.phaseText)
        self.assertEqual(r.held, 1)
        self.assertEqual(r.base, 5000)
        self.assertEqual(r.ask, 6000)
        self.assertEqual(r.level, 0)
        self.assertIn("放货", r.hint)
        self.assertEqual(r.note.count("薄盘实验组"), 1)
        label, can = g.ForeverQuantModes.SellState()
        self.assertTrue(bool(can))
        self.assertNotIn("藏仓", label)       # 实验状态只能在实验页出现，不能霸占普通「上架背包里的货」按钮
        self.assertIn("待上架", label)
        cols = g.ForeverQuantDebugCols("thin")
        self.assertEqual(len(list(cols.values())), 8)
        self.assertIn(name, cols[1][4](r))
        self.assertIn("空盘收筹", cols[2][4](r))
        self.assertEqual(cols[3][4](r), "1/0")
        g.ForeverQuantDebugGo("thin")
        self.assertIn("薄盘实验", C.TabText())
        self.assertIn("开", C.TabText())
        self.assertIn("空盘收筹", C.ShortStatus())
        c = C.Cfg()
        c.enabled = False
        self.assertIn("关", C.TabText())
        self.assertIn("关", C.ShortStatus())
        g.ForeverQuantDB.holdings = self.L.table_from([], recursive=True)
        c.states = self.L.table_from({}, recursive=True)
        empty = C.Rows()
        self.assertTrue(bool(empty[1].placeholder))
        self.assertIn("暂无", cols[1][4](empty[1]))

    def test_shadow_is_recent_real_sales_not_old_anchor_or_target(self):
        g = self.g
        C = g.ForeverQuantThin
        name = next(f"测试短剑{i}" for i in range(99) if arm(77700 + i, f"测试短剑{i}") == "thin")
        iid = 77700 + int(name.replace("测试短剑", ""))
        g.NOW = et(2026, 12, 22, 3)           # sell window
        C.Enable(True)
        h = self.L.table_from(dict(item_id=iid, suffix_id=14312, name=name, cost=3000, target=18400, anchor=18400), recursive=True)
        g.ForeverQuantDB.holdings = self.L.table_from([h], recursive=True)
        # 只有旧挂价目标/旧anchor，没有任何成交 → 影子必须是0，而且不能自己开高锚。
        self.assertEqual(C.ShadowFor(name), 0)
        b, ask, level, mult = C.Estimate(h)
        self.assertEqual((b, ask), (0, 0))
        self.assertFalse(C.Price(g.ForeverQuantDB.holdings[1]))
        r = C.Rows()[1]
        self.assertTrue(bool(r.placeholder))    # 没有实卖证据的货不再占实验页/实验格，回原基线
        # 7天外的旧成交、单笔成交都不够；两笔近7天正常实卖才形成影子，取中位。
        old = [dict(item_id=iid, suffix_id=14312, name=name, status="sold", price=18400, took=600, dur=2, sold=g.NOW - 8 * 86400)] * 2
        g.ForeverQuantLedger.rows = self.L.table_from(old, recursive=True)
        C.Invalidate()
        self.assertEqual(C.ShadowFor(name), 0)
        one = [dict(item_id=iid, suffix_id=14312, name=name, status="sold", price=6000, took=600, dur=2, sold=g.NOW - 1000)]
        g.ForeverQuantLedger.rows = self.L.table_from(one, recursive=True)
        C.Invalidate()
        self.assertEqual(C.ShadowFor(name), 0)
        two = one + [dict(item_id=iid, suffix_id=14312, name=name, status="sold", price=4000, took=700, dur=2, sold=g.NOW - 2000)]
        g.ForeverQuantLedger.rows = self.L.table_from(two, recursive=True)
        C.Invalidate()
        self.assertEqual(C.ShadowFor(name), 4000)       # 两笔取较低中位，保守
        self.assertTrue(C.Price(g.ForeverQuantDB.holdings[1]))
        self.assertEqual(g.ForeverQuantDB.holdings[1].post, 4800)

    def test_global_experiment_slot_cap_releases_excess_to_normal_business(self):
        g = self.g
        C = g.ForeverQuantThin
        g.NOW = et(2026, 12, 22, 3)
        chosen, sold = [], []
        iid = 77800
        while len(chosen) < 30:
            name = f"容量测试护腕{iid}"
            if arm(iid, name) == "thin":
                chosen.append((iid, name))
                for ago in (1000, 2000):
                    sold.append(dict(item_id=iid, suffix_id=14312, name=name, status="sold", price=5000, took=600, dur=2, sold=g.NOW - ago))
            iid += 1
        g.ForeverQuantLedger.rows = self.L.table_from(sold, recursive=True)
        g.ForeverQuantDB.holdings = self.L.table_from([self.h(i, n) for i, n in chosen], recursive=True)
        C.Enable(True)
        slots = sum(1 for i in range(1, 31) if g.ForeverQuantDB.holdings[i].thinSlot)
        overflow = sum(1 for i in range(1, 31) if g.ForeverQuantDB.holdings[i].thinOverflow)
        self.assertEqual((slots, overflow), (20, 10))
        self.assertEqual(C.SlotsUsed(), 20)
        ov_idx = next(i for i in range(1, 31) if g.ForeverQuantDB.holdings[i].thinOverflow)
        self.assertEqual(sum(1 for i in range(1, 31) if C.EligibleHolding(g.ForeverQuantDB.holdings[i])), 20)
        self.assertFalse(C.EligibleHolding(g.ForeverQuantDB.holdings[ov_idx])) # 超出总格的已退回正常生意，不再是实验舱
        self.assertIn("总格20", C.ShortStatus())
        self.assertIn("总格上限20", C.Status())
        # 总格满：有实卖证据的新候选也不再让实验组买；人工标记“要”和普通控件不受影响。
        nid = chosen[-1][0] + 1
        while arm(nid, f"容量测试护腕{nid}") != "thin": nid += 1
        nname = f"容量测试护腕{nid}"
        g.ForeverQuantLedger.rows = self.L.table_from(sold + [
            dict(item_id=nid, suffix_id=14312, name=nname, status="sold", price=5000, took=600, dur=2, sold=g.NOW - 1000),
            dict(item_id=nid, suffix_id=14312, name=nname, status="sold", price=5000, took=700, dur=2, sold=g.NOW - 2000),
        ], recursive=True)
        C.Invalidate()
        op = self.L.table_from(dict(item_id=nid, suffix_id=14312, name=nname, strategy="GEAR"), recursive=True)
        self.assertTrue(C.BuyBlocked(op))
        op["marked"] = "want"
        self.assertFalse(C.BuyBlocked(op))
        # 退回正常生意的持仓仍能被普通流程卖出，不被实验窗口压住。
        self.assertTrue(g.ForeverQuantTrade.Postable(g.ForeverQuantDB.holdings[ov_idx]))

    def test_capacity_ranks_by_absolute_shadow_spread_not_arrival_order(self):
        g = self.g
        C = g.ForeverQuantThin
        g.NOW = et(2026, 12, 22, 3)
        costs = [0, 4700, 4900] + [100 * i for i in range(1, 25)]
        chosen, sold, rows = [], [], []
        iid = 78000
        while len(chosen) < len(costs):
            name = f"择优测试护腕{iid}"
            if arm(iid, name) == "thin":
                idx = len(chosen)
                chosen.append((iid, name, costs[idx]))
                for ago in (1000, 2000):
                    sold.append(dict(item_id=iid, suffix_id=14312, name=name, status="sold", price=5000, took=600, dur=2, sold=g.NOW - ago))
                rows.append(dict(item_id=iid, suffix_id=14312, name=name, cost=costs[idx], target=5000))
            iid += 1
        self.assertEqual(len(rows), 27)
        g.ForeverQuantLedger.rows = self.L.table_from(sold, recursive=True)
        g.ForeverQuantDB.holdings = self.L.table_from(rows, recursive=True)
        C.Enable(True)
        held = g.ForeverQuantDB.holdings
        picked = [held[i] for i in range(1, len(list(held.values())) + 1) if held[i].thinSlot]
        self.assertEqual(len(picked), 20)
        picked_names = {p.name for p in picked}
        expected = {n for i, n, cost in chosen if 0 < cost <= 2000}
        self.assertEqual(picked_names, expected)             # 绝对净差 top20；零成本/负净差/高成本全部落选
        self.assertEqual(C.SlotsUsed(), 20)
        # 买断要果断：同SKU多件高净差可以连占多格，不再强行每个SKU只给一件。
        best_i, best_n, _ = next(x for x in chosen if x[2] == 100)
        rows.append(dict(item_id=best_i, suffix_id=14312, name=best_n, cost=50, target=5000))
        g.ForeverQuantDB.holdings = self.L.table_from(rows, recursive=True)
        C.SyncSlots()
        same = [h for i, h in g.ForeverQuantDB.holdings.items() if h.name == best_n and h.thinSlot]
        self.assertEqual(len(same), 2)
        self.assertEqual({int(h.cost) for h in same}, {50, 100})  # 新增的50c高净差同款也进格，挤掉原第20名
        self.assertEqual(C.SlotsUsed(), 20)

    def test_experiment_mail_held_in_inbox_during_harvest_and_released_for_sell_window(self):
        g = self.g
        C = g.ForeverQuantThin
        name = next(f"测试邮袋{i}" for i in range(99) if arm(77900 + i, f"测试邮袋{i}") == "thin")
        iid = 77900 + int(name.replace("测试邮袋", ""))
        g.NOW = et(2026, 12, 21, 19)          # Monday EST harvest
        self.L.execute("ForeverQuantDB.walk = {on=true}")
        g.ForeverQuantLedger.rows = self.L.table_from([
            dict(item_id=iid, suffix_id=14312, name=name, status="sold", price=5000, took=600, dur=2, sold=g.NOW - 1000),
            dict(item_id=iid, suffix_id=14312, name=name, status="sold", price=5000, took=700, dur=2, sold=g.NOW - 2000),
        ], recursive=True)
        g.ForeverQuantDB.holdings = self.L.table_from([self.h(iid, name)], recursive=True)
        h = g.ForeverQuantDB.holdings[1]
        C.Enable(True)
        self.assertTrue(bool(C.HoldInMail(h)))
        self.assertTrue(bool(C.HoldMailName(name)))
        g.NOW = et(2026, 12, 22, 3)          # sell window
        self.assertFalse(bool(C.HoldInMail(h)))
        self.assertFalse(bool(C.HoldMailName(name)))
        g.NOW = et(2026, 12, 22, 16, 30)     # 收盘前不再新挂，也别取出来占背包
        self.assertTrue(bool(C.HoldInMail(h)))
        C.Enable(False)
        self.assertFalse(bool(C.HoldInMail(h)))

    def test_anchor_with_saved_anchor_still_builds_recipe_index(self):
        # 重载后 Trade.recipeById 是临时表；老持仓带 h.anchor 时不能让 Slow/Behind 撞 nil。
        g = self.g
        g.ForeverQuantTrade.recipeById = None
        h = self.L.table_from(dict(item_id=77600, suffix_id=14312, name="测试腰带", anchor=7000, target=5000), recursive=True)
        self.assertEqual(g.ForeverQuantPricing.Anchor(h), 7000)
        self.assertIsNotNone(g.ForeverQuantTrade.recipeById)


if __name__ == "__main__":
    unittest.main()
