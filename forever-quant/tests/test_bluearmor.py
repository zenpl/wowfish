"""蓝色防具的需求指数、进扫货名单的规矩，以及"只看掉落配方"。"""
import sqlite3
import tempfile
import unittest
from pathlib import Path

from quant import blue, bluearmor as ba, gear

W = {("Mage", "all"): {"sp": 1.0, "spdmg": 1.0, "int": 0.5, "sta": 0.5}, ("Warlock", "all"): {"sp": 1.0, "spdmg": 1.0, "int": 0.35, "sta": 0.7},
     ("Warrior", "arms"): {"str": 1.0, "agi": 0.7, "sta": 0.5, "armor": 0.02}, ("Paladin", "ret"): {"str": 1.0, "agi": 0.6, "sta": 0.5, "armor": 0.02}}


def tip(name, slot, stats, req, bop=False, extra=""):
    return " // ".join([name, "拾取后绑定" if bop else "装备后绑定", slot, "30点护甲"] + stats + ([extra] if extra else []) + [f"需要等级 {req}"])


def gdb(ids):
    return {i: dict(name=str(i), q=3, ilvl=30, req=20, sub=1, cls=4) for i in ids}


class ParseTest(unittest.TestCase):
    def test_real_tooltips(self):
        d = ba.parse_tip("统帅褶裙 // 装备后绑定 // 腿部 ~ 皮甲 // 105点护甲 // +5 力量 // +6 智力 // +14 精神 // 装备：使所有法术和魔法效果造成的治疗效果提高最多24点，伤害提高最多8点。 // 需要等级 34")
        self.assertEqual((d["slot"], d["type"], d["armor"], d["str"], d["int"], d["spi"], d["heal"], d["sp"], d["req"], d["bop"]),
                         ("腿部", "皮甲", 105, 5, 6, 14, 24, 8, 34, False))
        d = ba.parse_tip("污染者的蜥蜴皮长靴 // 拾取后绑定 // 唯一 // 脚 ~ 皮甲 // 105点护甲 // +8 敏捷 // +40护甲 // 装备：+12 攻击强度。 // 需要等级 48")
        self.assertEqual((d["slot"], d["armor"], d["ap"], d["bop"]), ("脚", 145, 12, True))
        d = ba.parse_tip("卡莉希的项链 // 装备后绑定 // 颈部 // +8 耐力 // +7 智力 // 需要等级 38")
        self.assertEqual((d["slot"], d["type"]), ("颈部", ""))
        d = ba.parse_tip("某盾 // 装备后绑定 // 副手 ~ 盾牌 // 547点护甲 // +6 力量 // 装备：防御提高7。 // 需要等级 19")
        self.assertEqual((d["slot"], d["defense"]), ("盾牌", 7))
        self.assertIsNone(ba.parse_tip("某剑 // 装备后绑定 // 单手 ~ 剑 // 20 - 38 伤害 ~ 速度 2.40 // 需要等级 20"))

    def test_who_can_wear(self):
        mail = dict(klass="", slot="胸部", type="锁甲", req=30)
        self.assertTrue(ba.wearable(mail, "Warrior", "arms"))
        self.assertFalse(ba.wearable(mail, "Hunter", "all"))                # 猎人 40 级才穿锁甲
        self.assertTrue(ba.wearable(dict(mail, req=40), "Hunter", "all"))
        self.assertFalse(ba.wearable(mail, "Mage", "all"))
        self.assertTrue(ba.wearable(dict(mail, type="布甲"), "Warrior", "arms"))
        self.assertFalse(ba.wearable(dict(klass="", slot="盾牌", type="盾牌", req=20), "Warrior", "arms"))
        self.assertFalse(ba.wearable(dict(mail, klass="法师"), "Warrior", "arms"))


class DemandTest(unittest.TestCase):
    def test_best_in_slot_for_two_classes(self):
        tips = {1: tip("好鞋", "脚 ~ 布甲", ["+4 耐力", "+4 智力"], 20, extra="装备：提高法术和魔法效果所造成的伤害和治疗效果，最多7点。"),
                2: tip("差鞋", "脚 ~ 布甲", ["+2 智力"], 20)}
        nd = ba.demand(tips, gdb([1, 2]), wts=W)
        self.assertEqual(nd[1]["need"], 3)
        self.assertIn("法师", nd[1]["who"])
        self.assertEqual(nd[2]["need"], 0)

    def test_dungeon_drop_far_better_means_no_stars(self):
        """能买到的里第一，但只有副本那件的一两成：不给星（蓝武的规矩是照样给两星，防具每个部位能买到的少，不能这么给）。"""
        tips = {1: tip("弱鞋", "脚 ~ 布甲", ["+1 智力"], 20), 2: tip("副本鞋", "脚 ~ 布甲", ["+9 智力", "+9 耐力"], 20, bop=True)}
        self.assertEqual(ba.demand(tips, gdb([1, 2]), wts=W)[1]["need"], 0)

    def test_crafter_only_items_are_not_competition(self):
        tips = {1: tip("好鞋", "脚 ~ 布甲", ["+5 智力", "+5 耐力"], 20), 2: tip("自制鞋", "脚 ~ 布甲", ["+9 智力", "+9 耐力"], 20, bop=True)}
        self.assertLess(ba.demand(tips, gdb([1, 2]), wts=W)[1]["need"], 3)
        self.assertEqual(ba.demand(tips, gdb([1, 2]), src={2: "只有制作者能穿戴"}, wts=W)[1]["need"], 3)

    def test_one_class_only_loses_a_star(self):
        tips = {1: tip("法师帽", "头部 ~ 布甲", ["+5 智力"], 20, extra="职业：法师")}
        self.assertEqual(ba.demand(tips, gdb([1]), wts=W)[1]["need"], 2)


class SnipeTest(unittest.TestCase):
    IT = dict(item_id=1, name="好鞋", armor=True, typ=30000, recent=30000, lmed=30000, spd=20)

    def test_armor_without_index_is_not_watched(self):
        self.assertEqual(blue.snipe([self.IT], need={}), {})

    def test_armor_capped_at_tier_b(self):
        self.assertEqual(blue.snipe([self.IT], need={1: {"need": 3}})[1][3], "B")
        self.assertEqual(blue.snipe([dict(self.IT, armor=False)], need={1: {"need": 3}})[1][3], "A")

    def test_high_armor_is_bought_more_carefully(self):
        """玩家 2026-12-01：高级防具（40 级以上的蓝甲、所有紫甲）可以买，但要更谨慎——按最严的 45% 折扣，一天卖不到 2 件的不盯。"""
        nd = {1: {"need": 3}}
        self.assertEqual(blue.snipe([dict(self.IT, req=39)], need=nd)[1][1], int(30000 * 0.60))
        self.assertEqual(blue.snipe([dict(self.IT, req=45)], need=nd)[1][1], int(30000 * 0.50))
        self.assertEqual(blue.snipe([dict(self.IT, req=30, epic=True)], need=nd)[1][1], int(30000 * 0.50))
        self.assertEqual(blue.snipe([dict(self.IT, req=45, spd=1.5)], need=nd), {})
        self.assertEqual(blue.snipe([dict(self.IT, req=45, armor=False)], need=nd)[1][1], int(30000 * 0.65))      # 武器不受影响


class FakeVendors:
    def __init__(self, sold):
        self.sold = sold

    def vendors(self, iid, faction="H"):
        return self.sold.get((iid, faction), [])


class RecipeDropTest(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.db.row_factory = sqlite3.Row
        self.db.execute("CREATE TABLE recipes (scan_id, item_id, subclass_id, quantity, min_price, vendor_sell, name)")
        self.db.execute("CREATE TABLE quotes (snapshot_id, item_id, median7d, min_buyout, sold_per_day, quantity)")
        for iid, price in ((1, 20000), (2, 20000), (3, 20000), (4, 90000), (5, 20000)):
            self.db.execute("INSERT INTO recipes VALUES (1, ?, 1, 3, ?, 500, ?)", (iid, price, f"配方{iid}"))
        for iid, med, spd in ((1, 60000, 4), (2, 60000, 4), (3, 60000, 0.2), (4, 60000, 4), (5, 8000, 9)):
            self.db.execute("INSERT INTO quotes VALUES (7, ?, ?, ?, ?, 3)", (iid, med, 90000 if iid == 4 else 20000, spd))
        self.series = {"series": [{"t": i, "min": 40000 + (i % 10) * 4000} for i in range(60)]}

    def run_it(self, sold, cache=None):
        asked = []
        def fetch(iid):
            asked.append(iid)
            if getattr(self, "refuse_after", 99) < len(asked):
                raise OSError("HTTP 429")
            return self.series
        out, n_vendor, self.waiting = gear.recipe_drops(self.db, 1, 7, {"ah_cut": 0.05, "min_roi": 0.15}, FakeVendors(sold), fetch, cache=cache, pick=getattr(self, "pick", False), skill=getattr(self, "skill", None))
        return out, n_vendor, asked

    def test_only_hot_and_high_recipes_are_watched(self):
        """玩家 2026-12-01：不要全盯，只看火的（日销 20+、2 金以上）和高级的（拿价格当替身：20 金以上、日销 3+）。"""
        for iid, med, spd in ((6, 30000, 40), (7, 300000, 4), (8, 300000, 1), (9, 15000, 40)):
            self.db.execute("INSERT INTO recipes VALUES (1, ?, 1, 3, 20000, 500, ?)", (iid, f"配方{iid}"))
            self.db.execute("INSERT INTO quotes VALUES (7, ?, ?, 20000, ?, 3)", (iid, med, spd))
        self.pick = True
        out, _, asked = self.run_it({})
        self.assertEqual({r["item_id"]: r["kind"] for r in out}, {6: "hot", 7: "high"})      # 2、4 不火也不贵；8 走不动；9 太便宜
        self.assertEqual(sorted(asked), [6, 7])
        # 读到了专业等级就按等级分：275 以上、5 金以上、日销 3+ 才算高级——4 号 6 金但要 300 级，算；7 号贵但只要 200 级，不算
        self.skill = {4: 300, 7: 200, 2: 150}
        out, _, _ = self.run_it({})
        self.assertEqual({r["item_id"]: (r["kind"], r["skill"]) for r in out}, {6: ("hot", 0), 4: ("high", 300)})

    def test_vendor_recipes_dropped_whichever_faction_sells(self):
        out, n_vendor, asked = self.run_it({(1, "A"): [{"name": "某联盟商人"}]})
        self.assertEqual(n_vendor, 1)
        self.assertEqual(sorted(r["item_id"] for r in out), [2, 4])          # 1 商人有卖；3 走不动；5 太便宜
        self.assertEqual(sorted(asked), [2, 4])                               # 没过关的不去拉行情
        by = {r["item_id"]: r for r in out}
        self.assertEqual(by[2]["verdict"], "可以进")
        self.assertNotIn("可以进", by[4]["verdict"])                          # 现价 9 金，高于平时的价
        self.assertEqual(out[0]["item_id"], 2)
        self.assertFalse(by[2]["snipe"])                                      # 日销 4 张：不到 5 张，不点名自动买
        self.db.execute("UPDATE quotes SET sold_per_day = 9 WHERE item_id = 2")
        by = {r["item_id"]: r for r in self.run_it({})[0]}
        self.assertTrue(by[2]["snipe"])
        self.assertEqual(by[2]["line"], int(by[2]["ref"] * 0.30))             # 日销 9 张不算特别热门：要不到三成才进
        self.db.execute("UPDATE quotes SET sold_per_day = 25 WHERE item_id = 2")
        by = {r["item_id"]: r for r in self.run_it({})[0]}
        self.assertEqual(by[2]["line"], int(by[2]["ref"] * 0.45))             # 日销 25 张：特别热门，四成五就进

    def test_stops_asking_once_refused(self):
        """行情站一拒就不再问；没拉到的不上名单，记成"下一轮再拉"。"""
        self.refuse_after = 1
        out, _, asked = self.run_it({})
        self.assertEqual((len(asked), len(out), self.waiting), (2, 1, 2))

    def test_series_cached(self):
        with tempfile.TemporaryDirectory() as d:
            c = Path(d) / "c.json"
            self.assertEqual(len(self.run_it({}, cache=c)[2]), 3)
            out, _, asked = self.run_it({}, cache=c)
            self.assertEqual(asked, [])
            self.assertEqual(len(out), 3)


if __name__ == "__main__":
    unittest.main()
