"""保底试挂：商店收购价托底，但先把一次挂单押金算进最大亏损；小额每日预算。"""
import unittest
from pathlib import Path

from lupa import lua51

CORE = (Path(__file__).resolve().parents[1] / "addon" / "ForeverQuant" / "Core.lua").read_text(encoding="utf-8")


class VendorFloor(unittest.TestCase):
    def setUp(self):
        X = lua51.LuaRuntime(unpack_returned_tuples=True)
        X.execute("AH_CUT=0.05; SilverText=function(c) return tostring(c) end; "
                  "date=function() return '20261220' end; ForeverQuantDB={}; "
                  "ForeverQuantTrade={done={}, PostDur=function() return 1 end}; INFO={}; function ItemInfo(id) "
                  "local v=INFO[id]; if not v then return nil end; "
                  "return v.name, '', 2, v.ilvl, 1, v.class, 0, 0, v.equip, 0, v.vendor end")
        i = CORE.index("ForeverQuantFloor = { DAILY")
        j = CORE.index("-- 分解套利：", i)
        X.execute(CORE[i:j])
        self.X = X
        self.L = X.globals()
        self.L.INFO = X.table_from({
            100: X.table_from({"name": "测试胸甲", "class": 4, "equip": "INVTYPE_CHEST", "ilvl": 20, "vendor": 1800}),
            200: X.table_from({"name": "便宜鞋", "class": 4, "equip": "INVTYPE_FEET", "ilvl": 20, "vendor": 1100}),
        })
        self.rule = X.table_from({"max_price": 3000})

    def rows(self, other=5000):
        return self.X.table_from([
            {"id": 100, "suffix": 1, "price": 2000, "ilvl": 20, "name": "测试胸甲A", "key": "a"},
            {"id": 100, "suffix": 2, "price": other, "ilvl": 20, "name": "测试胸甲B", "key": "b"},
            {"id": 100, "suffix": 3, "price": other + 500, "ilvl": 20, "name": "测试胸甲C", "key": "c"},
        ])

    def picks(self, rows=None):
        r = self.L.ForeverQuantFloor.Compute(rows or self.rows(), self.rule)
        return [] if r is None or len(list(r.keys())) == 0 else [r[i] for i in range(1, len(list(r.keys())) + 1)]

    def test_bounded_loss_is_priced_as_an_option(self):
        p = self.picks()[0]
        self.assertTrue(p["floor"])
        self.assertEqual(p["max_unit_price"], 2000)
        self.assertEqual(p["target_unit_price"], 4500)       # other suffix cheapest 5000, undercut 10%
        self.assertEqual(p["floor_deposit"], 90)              # 5% vendor price for a 2-hour listing
        self.assertEqual(p["floor_loss"], 290)                # 2000 + 90 - 1800
        self.assertEqual(p["expected_profit"], 2275)
        self.assertEqual(p["stars"], 2)
        self.assertIn("保底试挂", p["reason"])

    def test_expiry_deposit_can_break_the_floor(self):
        self.L.INFO[100].vendor = 1500                         # loss 575 > 15% of price
        self.assertEqual(self.picks(), [])
        self.L.INFO[100].vendor = 1800
        self.X.execute("ForeverQuantTrade.PostDur = function() return 2 end")  # 8-hour deposit 360
        self.assertEqual(self.picks(), [])

    def test_vendor_price_falls_back_to_persisted_full_scan_log(self):
        # 快扫时 C_Item.GetItemInfo 对未缓存物品可能返回 nil/0；全量扫描的 #VENDOR 行必须能兜底。
        self.L.INFO[100].vendor = 0
        self.L.ForeverQuantDB.lastScanAt = 123
        self.L.ForeverQuantDB.log = self.X.table_from(["#VENDOR|100|2|20|1|2000|1800|测试胸甲B"])
        got = self.picks()
        self.assertEqual(len(got), 1)
        self.assertEqual(got[0]["vendor_price"], 1800)
        self.assertEqual(got[0]["floor_loss"], 290)

    def test_requires_enough_upside_for_the_risk(self):
        self.assertEqual(self.picks(self.rows(2500)), [])      # target 2250: profit 137, leverage 0.47x

    def test_only_one_pick_and_daily_budget_limits_follow_up(self):
        got = self.picks()
        self.assertEqual(len(got), 1)
        self.assertEqual(got[0]["name"], "测试胸甲A")
        self.assertEqual(self.L.ForeverQuantFloor.DAILY, 200000)       # 20 gold/day
        self.L.ForeverQuantFloor.Spent(got[0]["max_unit_price"])
        self.assertEqual(self.L.ForeverQuantDB.floorBook.spent, 2000)
        self.assertEqual(int(self.L.ForeverQuantFloor.Budget()[0]), 198000)
        self.L.ForeverQuantDB.floorBook.spent = 199500        # only 500 copper left; this item costs 2000
        self.assertEqual(self.picks(), [])

    def test_done_key_is_not_bought_twice(self):
        self.L.ForeverQuantTrade.done["100:1:2000"] = True
        self.assertEqual(self.picks(), [])


if __name__ == "__main__":
    unittest.main()
