"""历史背包货品：未绑定绿/蓝装备的认领条件和市场跟价。"""
import unittest
from pathlib import Path

from lupa import lua51

CORE = (Path(__file__).resolve().parents[1] / "addon" / "ForeverQuant" / "Core.lua").read_text(encoding="utf-8")


def snippet(start, end_marker):
    i = CORE.index(start)
    j = CORE.index(end_marker, i)
    return CORE[i:j]


class LegacyEligible(unittest.TestCase):
    def setUp(self):
        self.L = lua51.LuaRuntime(unpack_returned_tuples=True)
        self.L.execute("Trade = {}\n" + snippet("function Trade.LegacyEligible(info)", "\n-- 把背包里尚未登记"))
        self.fn = self.L.eval("Trade.LegacyEligible")

    def ok(self, **kw):
        info = dict(class_=4, quality=2, bind=2, bound=False, sell=1000, equip="INVTYPE_CHEST", noValue=False)
        info.update(kw)
        info["class"] = info.pop("class_")
        return bool(self.fn(self.L.table_from(info)))

    def test_unbound_green_blue_and_weapon(self):
        self.assertTrue(self.ok())
        self.assertTrue(self.ok(quality=3, **{"class_": 2}))
        self.assertTrue(self.ok(bind=0, sell=100, quality=2))
        self.assertTrue(self.ok())

    def test_soulbound_or_quest_items_are_never_adopted(self):
        self.assertFalse(self.ok(bound=True))
        self.assertFalse(self.ok(bind=1))
        self.assertFalse(self.ok(bind=4))

    def test_hearthstone_white_gray_and_non_gear_are_excluded(self):
        self.assertFalse(self.ok(**{"class_": 15, "quality": 1, "bind": 1, "bound": True, "equip": "INVTYPE_NON_EQUIP_IGNORE", "noValue": True}))
        self.assertFalse(self.ok(quality=1))
        self.assertFalse(self.ok(quality=0, sell=0))
        self.assertFalse(self.ok(sell=0))
        self.assertFalse(self.ok(noValue=True))
        self.assertFalse(self.ok(equip="INVTYPE_NON_EQUIP_IGNORE"))


class LegacyPricing(unittest.TestCase):
    def setUp(self):
        L = lua51.LuaRuntime(unpack_returned_tuples=True)
        harness = """
        AH_CUT = 0.05
        function Undercut(p) return math.max(100, math.floor((p - math.max(100, p * 0.03)) / 100) * 100) end
        function SilverText(x) return tostring(x) end
        function ItemInfo(id) return nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, 1000 end
        function time() return 1700000000 end
        Pricing = { Slow = function() return false end, Dumping = function() return false end }
        _PRINTED = {}
        function print(s) _PRINTED[#_PRINTED + 1] = tostring(s) end
        """
        body = snippet("local function PriceDecide(h, prices)", "\nPricing.Decide = PriceDecide")
        L.execute(harness + body + "\n_PriceDecide = PriceDecide")
        self.L = L
        self.decide = L.eval("_PriceDecide")

    def item(self, **kw):
        h = {"name": "历史护腿", "item_id": 1, "legacy": True, "cost": 1000, "target": 3000}
        h.update(kw)
        return self.L.table_from(h)

    def test_first_listing_undercuts_market_and_never_buys_mistakes(self):
        h = self.item()
        self.decide(h, self.L.table_from([5000, 6000]))
        self.assertEqual(int(h["post"]), 4800)
        self.assertEqual(int(h["priced_at"]), 1700000000)

    def test_vendor_floor_blocks_tiny_market_price(self):
        h = self.item()
        self.decide(h, self.L.table_from([100]))
        self.assertEqual(int(h["post"]), 3000)              # 同款最低太低，用商店回收保底和参考价

    def test_no_comparables_uses_reference_price(self):
        h = self.item()
        self.decide(h, self.L.table_from([]))
        self.assertEqual(int(h["post"]), 3000)


if __name__ == "__main__":
    unittest.main()
