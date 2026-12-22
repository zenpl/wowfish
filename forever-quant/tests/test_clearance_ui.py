# -*- coding: utf-8 -*-
"""滞销降价 UI / 人工一口价的状态机测试（Lua 5.1 + lupa，不需要游戏）。"""
import unittest
from pathlib import Path

from lupa import lua51

ROOT = Path(__file__).resolve().parents[1]
NOW = 1797900000


class ClearanceUITests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.L = L = lua51.LuaRuntime(unpack_returned_tuples=True)
        # 最小可加载的魔兽插件宿主。Core 真正加载一次；测试只替换账本结果与拍卖行接口。
        L.execute(r'''
local function mock() local m = {}
  return setmetatable(m, { __index = function(t, k) return function(...) return t end end, __call = function(t) return t end })
end
function CreateFrame() return mock() end
UIParent, Minimap, WorldFrame, GameTooltip, AuctionHouseFrame = mock(), mock(), mock(), mock(), mock()
UISpecialFrames = {}; function tinsert(t, v) table.insert(t, v) end
NOW = 1797900000
function time() return NOW end; function date(fmt, t) return os.date(fmt, t) end
function GetTime() return 100 end; function GetMoney() return 50000 end
function print(...) LAST = table.concat({...}, " ") end
function hooksecurefunc() end
SlashCmdList = {}
ERR_AUCTION_SOLD_S = "你的拍卖品%s已售出。"; ERR_AUCTION_EXPIRED_S = "你的拍卖品%s已过期。"
ForeverQuantScan = { running = false }
ForeverQuantDB = { ledger = {}, holdings = {}, log = {}, trade = {} }
function UnitName() return "tester" end; function UnitGUID() return "Player-1" end; function GetRealmName() return "Realm" end
QUALITY = { [100] = 0, [101] = 1, [102] = 2 }
C_Item = {
  GetItemInfo = function(id) return "物品" .. tostring(id), nil, QUALITY[id] or 2, 20, 15, nil, nil, nil, nil, nil, math.floor((tonumber(id) or 100) * 2) end,
  GetItemInfoInstant = function(id) return id, "", "", "", 1, 0, 0 end,
  GetItemCount = function() return 0 end,
}
C_Container = { GetContainerNumFreeSlots = function() return 0 end, GetContainerNumSlots = function() return 0 end,
                GetContainerItemInfo = function() return nil end, PickupContainerItem = function() end }
function ClearCursor() end; function CursorHasItem() return false end; function DeleteCursorItem() end
function UnitIsDeadOrGhost() return false end
StaticPopupDialogs = {}
StaticPopup_Show = function() return nil end
''')
        L.execute((ROOT / "addon/ForeverQuantData/Recommendations.lua").read_text(encoding="utf-8"))
        L.execute((ROOT / "addon/ForeverQuant/Core.lua").read_text(encoding="utf-8"))
        cls.g = L.globals()
        # 有些用例不需要跑整个真账本：用可控的 rows + no-op Build 来测本模块的筛选。
        L.execute("ForeverQuantLedger.Build = function() return {} end")
        L.execute("ForeverQuantAction.key = 'F6'; ForeverQuantAction.keyIdx = 1; ForeverQuantAction.Bind = function() end")

    def setUp(self):
        self.L.execute("""
NOW = 1797900000
ForeverQuantDB.holdings = {}; ForeverQuantDB.priceLow = nil; ForeverQuantDB.ledger = {}
ForeverQuantLedger.rows = {}
ForeverQuantTrade.cancelQ = {}; ForeverQuantTrade.cancelAt = nil
ForeverQuantTrade.stock = nil; ForeverQuantTrade.stockAt = nil
ForeverQuantTrade.repriced = nil; ForeverQuantDB.control = {}
C_AuctionHouse = nil
""")

    def rows(self, holdings, rows):
        L = self.L
        g = self.g
        g.ForeverQuantDB.holdings = L.table_from(holdings, recursive=True)
        g.ForeverQuantLedger.rows = L.table_from(rows, recursive=True)
        made = g.ForeverQuantClearance.Build()
        return {made[i].name: made[i] for i in range(1, len(list(made.values())) + 1)}

    def test_gold_parser_and_format(self):
        C = self.g.ForeverQuantClearance
        def parse(text):
            v = C.ParseGold(text)
            return v[0] if isinstance(v, tuple) else v
        self.assertEqual(parse("0.85"), 8500)
        self.assertEqual(parse(" 1 金 "), 10000)
        self.assertEqual(parse("0.0001"), 1)
        self.assertEqual(parse("2.3456"), 23456)
        self.assertIsNone(parse("0"))
        self.assertIsNone(parse("-1"))
        self.assertIsNone(parse("abc"))
        self.assertEqual(C.GoldText(8500), "0.85")
        self.assertEqual(C.GoldText(10000), "1")
        self.assertEqual(C.GoldText(23050), "2.305")

    def test_only_repeated_unsold_or_stopped_items_are_listed_and_vendor_sort_first(self):
        H = NOW - 3600
        holdings = [
            dict(item_id=101, suffix_id=0, name="卖店甲", cost=1000, target=5000, vendor=True, fail=9, relist=0.25),
            dict(item_id=102, suffix_id=14312, name="复拍乙", cost=2000, target=5000, relist=1),
            dict(item_id=103, suffix_id=0, name="新货丙", cost=3000, target=5000),
            dict(item_id=104, suffix_id=14312, name="历史丁", cost=4000, target=5000),
            dict(item_id=106, suffix_id=14312, name="卖得动戊", cost=500, target=5000),
        ]
        ledger = [
            dict(item_id=104, suffix_id=14312, name="历史丁", status="expired", price=4000, dur=2, ended=H-10),
            dict(item_id=104, suffix_id=14312, name="历史丁", status="expired", price=4000, dur=2, ended=H-20),
            dict(item_id=106, suffix_id=14312, name="卖得动戊", status="expired", price=4000, dur=2, ended=H-10),
            dict(item_id=106, suffix_id=14312, name="卖得动戊", status="expired", price=4000, dur=2, ended=H-20),
            dict(item_id=106, suffix_id=14312, name="卖得动戊", status="sold", price=5000, dur=2, sold=H-30),
            dict(item_id=106, suffix_id=14312, name="卖得动戊", status="sold", price=5000, dur=2, sold=H-40),
            dict(item_id=106, suffix_id=14312, name="卖得动戊", status="sold", price=5000, dur=2, sold=H-50),
            dict(item_id=107, suffix_id=0, name="在挂己", status="open", price=6000, dur=2),
            dict(item_id=107, suffix_id=0, name="在挂己", status="expired", price=6000, dur=2, ended=H-100),
            dict(item_id=107, suffix_id=0, name="在挂己", status="expired", price=6000, dur=2, ended=H-200),
            dict(item_id=108, suffix_id=0, name="好卖在挂庚", status="open", price=5000, dur=2),
            dict(item_id=108, suffix_id=0, name="好卖在挂庚", status="expired", price=5000, dur=2, ended=H-100),
            dict(item_id=108, suffix_id=0, name="好卖在挂庚", status="expired", price=5000, dur=2, ended=H-200),
            dict(item_id=108, suffix_id=0, name="好卖在挂庚", status="sold", price=5000, dur=2, sold=H-300),
            dict(item_id=108, suffix_id=0, name="好卖在挂庚", status="sold", price=5000, dur=2, sold=H-400),
            dict(item_id=108, suffix_id=0, name="好卖在挂庚", status="sold", price=5000, dur=2, sold=H-500),
            dict(item_id=108, suffix_id=0, name="好卖在挂庚", status="sold", price=5000, dur=2, sold=H-600),
            dict(item_id=108, suffix_id=0, name="好卖在挂庚", status="sold", price=5000, dur=2, sold=H-700),
        ]
        got = self.rows(holdings, ledger)
        self.assertEqual(set(got), {"卖店甲", "复拍乙", "历史丁", "在挂己"})
        self.assertEqual(got["卖店甲"].vendor, 1)
        self.assertEqual(got["历史丁"].fails, 2)
        self.assertEqual(got["历史丁"].sold7, 0)
        self.assertEqual(got["在挂己"].current, 6000)
        self.assertEqual(got["在挂己"].openN, 1)
        self.assertIn("卖店停", got["卖店甲"].stateText)
        self.assertEqual(self.g.ForeverQuantClearance.n, 4)
        self.assertEqual(self.g.ForeverQuantClearance.heldN, 3)
        self.assertEqual(self.g.ForeverQuantClearance.openN, 1)
        # 列表第一项优先是已判卖店的
        self.assertEqual(self.g.ForeverQuantClearance.rows[1].name, "卖店甲")
        # 只读列表不修改、不误买这些货（vendor 货仍被自动规则拦住）
        self.assertFalse(self.g.ForeverQuantTrade.Postable(self.g.ForeverQuantDB.holdings[1]))

    def test_manual_price_clears_block_flags_survives_new_cycle_and_restores_on_clear(self):
        C = self.g.ForeverQuantClearance
        T = self.g.ForeverQuantTrade
        h = dict(item_id=201, suffix_id=14312, name="救命甲", cost=1000, target=5000, vendor=True, fail=9, failRounds=3, relist=0.25)
        got = self.rows([h], [])
        row = got["救命甲"]
        held, queued = C.SetLow(row, 3500)
        self.assertEqual((held, queued), (1, 0))
        live = self.g.ForeverQuantDB.holdings[1]
        self.assertTrue(bool(live.lowByUI))
        self.assertEqual(live.fixed, 3500)
        self.assertEqual(live.post, 3500)
        self.assertEqual(live.vendor, None)
        self.assertTrue(T.Postable(live))
        self.assertEqual(self.g.ForeverQuantDB.priceLow["201:救命甲"].price, 3500)

        # 再次打开本页：出现“手动价”，且跨下一次流拍轮回仍记住（Expired 回来的新 h 无任何旧字段）。
        self.g.ForeverQuantLedger.rows = self.L.table_from([], recursive=True)
        again = self.rows([h], [])["救命甲"]
        self.assertTrue(bool(again.hasOverride))
        self.assertEqual(again.manual, 3500)
        fresh = self.L.table_from(dict(item_id=201, suffix_id=14312, name="救命甲", cost=1000, target=5000, relist=1), recursive=True)
        C.Apply(fresh)
        self.assertTrue(bool(fresh.lowByUI))
        self.assertEqual(fresh.fixed, 3500)
        self.assertEqual(fresh.post, 3500)

        n = C.ClearLow(again)
        self.assertEqual(n, 1)
        live = self.g.ForeverQuantDB.holdings[1]
        self.assertIsNone(live.lowByUI)
        self.assertIsNone(live.fixed)
        self.assertIsNone(live.post)
        self.assertTrue(bool(live.vendor))
        self.assertEqual(live.fail, 9)
        self.assertFalse(T.Postable(live))
        C.Apply(fresh)                 # 不在当前 holdings 里的旧表也会滞后撤销
        self.assertIsNone(fresh.fixed)
        self.assertIsNone(self.g.ForeverQuantDB.priceLow["201:救命甲"])

    def test_open_listings_queue_exact_sku_cancel_and_cancel_one_keeps_manual_price(self):
        C = self.g.ForeverQuantClearance
        rows = [
            dict(item_id=301, suffix_id=0, name="准神剑", status="open", price=9000, dur=2),
            dict(item_id=301, suffix_id=0, name="准神剑", status="expired", price=9000, dur=2, ended=NOW-50),
            dict(item_id=301, suffix_id=0, name="准神剑", status="expired", price=9000, dur=2, ended=NOW-60),
        ]
        got = self.rows([], rows)["准神剑"]
        self.L.execute("""
C_AuctionHouse = { CanCancelAuction = function() return true end, CancelAuction = function() end,
  GetNumOwnedAuctions = function() return 5 end,
  GetOwnedAuctionInfo = function(i) return ({
    {status=0,itemLink="[准神剑]",buyoutAmount=9000,auctionID=11,itemKey={itemID=301}},
    {status=0,itemLink="[准神剑]",buyoutAmount=8000,auctionID=12,itemKey={itemID=301}},
    {status=0,itemLink="[别的剑]",buyoutAmount=7000,auctionID=13,itemKey={itemID=302}},
    {status=0,itemLink="[准神剑]",buyoutAmount=4000,auctionID=14,itemKey={itemID=301}},
    {status=1,itemLink="[准神剑]",buyoutAmount=9000,auctionID=15,itemKey={itemID=301}},
  })[i] end }
""")
        held, queued = C.SetLow(got, 4000)
        self.assertEqual((held, queued), (0, 2))
        q = self.g.ForeverQuantTrade.cancelQ
        self.assertEqual([q[i].auctionID for i in (1, 2)], [11, 12])
        self.assertEqual([q[i].price for i in (1, 2)], [4000, 4000])
        self.assertTrue(bool(q[1].lowByUI))
        self.assertEqual(len(list(self.g.ForeverQuantDB.holdings.values())), 0)  # 还没撤下，不凭空建持仓

        # 走既有 CancelOne 路径：撤下第一张 -> 建立待上架记录并带人工价标，Postable 不再被旧门闸拦。
        self.assertTrue(self.g.ForeverQuantTrade.CancelOne())
        h = self.g.ForeverQuantDB.holdings[1]
        self.assertEqual(h.name, "准神剑")
        self.assertTrue(bool(h.lowByUI))
        self.assertEqual(h.fixed, 4000)
        self.assertTrue(self.g.ForeverQuantTrade.Postable(h))

        # 恢复自动会同时把还在队列里的该项改为“跟着市场价”，不撤别的 SKU。
        C.ClearLow(got)
        self.assertIsNone(self.g.ForeverQuantDB.priceLow["301:准神剑"])
        remaining = self.g.ForeverQuantTrade.cancelQ[1]
        self.assertEqual(remaining.auctionID, 12)
        self.assertFalse(bool(remaining.lowByUI))
        self.assertEqual(remaining.price, 0)
        self.assertIsNone(h.lowByUI)
        self.assertIsNone(h.fixed)

    def test_view_is_registered_and_can_render_in_mock_host(self):
        view = self.g.ForeverQuantClearance
        self.assertEqual(len(list(self.g.ForeverQuantDebugCols("clearance").values())), 7)
        self.assertIsNotNone(self.g.ForeverQuantClearance.AskPrice)
        self.g.ForeverQuantDebugGo("clearance")
        # 空列表也有说明占位，不报错。
        self.assertEqual(view.n, 0)
        self.assertIn("没有", view.Summary())


if __name__ == "__main__":
    unittest.main()
