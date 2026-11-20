import sqlite3
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from quant import ledger, realized as R, strategies


def db_with(lines, trade=()):
    db = sqlite3.connect(":memory:")
    ledger.store(db, "ledger", list(enumerate(lines, 1)), "saved")
    ledger.store(db, "trade", list(enumerate(trade, 1)), "saved")
    return db


class ShortListings(unittest.TestCase):
    def test_two_hour_posts_merge_into_one_window(self):
        """挂 2 小时流拍三次再卖掉 = 一次 8 小时窗口内卖掉；连着四次流拍 = 流拍一次。押金都算赔掉的。"""
        db = db_with(["100|BUY|7|0|1|1000|甲|", "200|POST|7|0|1|5000|甲|dep=10,dur=1", "7500|EXPIRED|7|0|1|0|甲|",
                      "8000|POST|7|0|1|4800|甲|dep=10,dur=1", "15300|EXPIRED|7|0|1|0|甲|", "16000|POST|7|0|1|4600|甲|dep=10,dur=1", "17000|SOLD|0|0|1|0|甲|拍卖行",
                      "100|BUY|8|0|1|1000|乙|"] + [x for i in range(4) for x in (f"{200 + i * 8000}|POST|8|0|1|3000|乙|dep=5,dur=1", f"{7500 + i * 8000}|EXPIRED|8|0|1|0|乙|")]
                     + ["40000|POST|8|0|1|2500|乙|dep=5,dur=1"])
        a, b = R.units(db)
        self.assertEqual((a["state"], a["sold"], [p["out"] for p in a["posts"]], a["posts"][0]["lost"]), ("sold", 4600, ["sold"], 20))
        self.assertEqual([p["out"] for p in b["posts"]], ["expired", "open"])
        self.assertEqual((b["posts"][0]["lost"], b["posts"][0]["dep"]), (15, 5))
        d = R.stat([a])
        self.assertEqual((d["hit1"], d["posts"]), (1.0, 1))


class Units(unittest.TestCase):
    def test_lifecycle(self):
        db = db_with(["100|BUY|7|0|1|1000|强盗之甲|", "200|POST|7|0|1|5000|强盗之甲|dep=30,dur=2", "29000|EXPIRED|7|0|1|0|强盗之甲|",
                      "30000|POST|7|0|1|4500|强盗之甲|dep=30,dur=2", "31000|SOLD|0|0|1|0|强盗之甲|拍卖行",
                      "100|BUY|8|0|1|800|智力之乙|", "300|POST|8|0|1|3000|智力之乙|dep=10,dur=2", "400|SOLD|0|0|1|0|智力之乙|补记",
                      "900|UNSOLD|0|0|1|0|智力之乙|"], trade=["100|BUY|7|0|1000|5000|强盗之甲"])
        a, b = R.units(db)
        self.assertEqual((a["state"], a["sold"], a["target"], [p["out"] for p in a["posts"]]), ("sold", 4500, 5000, ["expired", "sold"]))
        self.assertEqual((b["state"], b["posts"][0]["out"]), ("held", "expired"))          # 补记的卖出后来更正成流拍
        d = R.stat([a])
        self.assertEqual((d["hit1"], d["hit"], d["price"]), (0.0, 0.5, 4500))


class Fit(unittest.TestCase):
    def rows(self):
        out = []
        for i in range(300):                                   # 好卖的 9 成卖掉，难卖的 2 成；自己已挂着同款的再砍一截
            out.append((i, R.feats("leather", "好之", "WRIST", 25, 5000), i % 10 != 0))
            out.append((i, R.feats("leather", "差之", "WRIST", 25, 5000), i % 5 == 0))
            out.append((i, R.feats("leather", "好之", "WRIST", 25, 5000, dup=2), i % 2 == 0))
        return out

    def test_recovers(self):
        m = R.fit(self.rows())
        self.assertAlmostEqual(m.p(R.feats("leather", "好之", "WRIST", 25, 5000)), 0.9, delta=0.05)
        self.assertAlmostEqual(m.p(R.feats("leather", "差之", "WRIST", 25, 5000)), 0.2, delta=0.05)
        self.assertAlmostEqual(m.p(R.feats("leather", "好之", "WRIST", 25, 5000, dup=2)), 0.5, delta=0.06)
        self.assertGreater(R.index(m, "leather", "好之"), R.index(m, "leather", "差之") * 2)
        self.assertEqual(m.cell_n("leather", "差之"), 300)

    def test_unseen_cell_falls_back(self):
        m = R.fit(self.rows())
        p = m.p(R.feats("cloth", "没见过之", "WRIST", 25, 5000))
        self.assertTrue(0.2 < p < 0.9)

    def test_expected_price(self):
        self.assertAlmostEqual(R.expected_price_factor(1.0), 1.0)
        self.assertLess(R.expected_price_factor(0.25), 0.8)

    def test_adjust(self):
        m = R.fit(self.rows())
        rule = {"suffix_stats": {"好之": ["agi"], "差之": ["int"]}, "stars_3": 85, "stars_2": 55, "min_profit": 1500}
        at = {1: dict(item_id=1, class_id=4, subclass_id=2, equip_loc="INVTYPE_WRIST", level=27, kind="皮甲")}
        mk = lambda name, buy=1000, target=5000: strategies.Candidate(1, "GEAR", buy, target, 3750, 3.75, 0.8, 0, 90, name=name, stars=3)
        good, bad, thin, capped, dup = mk("好之护腕"), mk("差之护腕"), mk("差之手环", buy=2500), mk("好之臂甲", target=9000), mk("好之腕轮")
        m.have = {"好之腕轮": 2}
        out = R.adjust([good, bad, thin, capped, dup], m, {"好之臂甲": (5000, 4)}, at, rule, {"ah_cut": 0.05})
        self.assertEqual(good.stars, 3)
        self.assertEqual(bad.stars, 1)                         # 实测难卖：压到一星，不自动买
        self.assertIn("实测难卖", bad.reason)
        self.assertLess(bad.unit_profit, good.unit_profit)     # 利润按"最后能落袋多少"算
        self.assertNotIn(thin, out)                            # 难卖 + 本钱高：算下来不够赚，剔掉
        self.assertEqual(capped.target_price, 5750)            # 目标价不超过自己卖出价中位的 1.15 倍
        self.assertLess(dup.score, good.score)                 # 手里已有两件一模一样的：减分
        m.sold = ["好之腕轮"]
        a, b2 = mk("好之护腕"), mk("好之腕轮")
        R.adjust([a, b2], m, {}, at, rule, {"ah_cut": 0.05})
        self.assertEqual((a.stars, b2.stars), (3, 3))          # 从没经手过的新货不拦
        m.seen = ["好之护腕", "好之腕轮"]
        a = mk("好之护腕")
        R.adjust([a], m, {}, at, rule, {"ah_cut": 0.05})
        self.assertEqual(a.stars, 1)                           # 经手过却没卖出过的：压到一星
        self.assertIn("还没卖出过", a.reason)


if __name__ == "__main__":
    unittest.main()


class UnderLog(unittest.TestCase):
    def test_store_and_report(self):
        from quant import guard, inbox
        db = sqlite3.connect(":memory:")
        note = guard._on_wire(db, {}, inbox.Message("UNDER|1|1000\n7\t强盗之甲\t4000\t6000\t2\t2\t5\t4380\n8\t智力之乙\t5500\t6000\t1\t1\t1\t0"))
        self.assertIn("2 种", note)
        txt = guard.report(db, hours=1, now=1500)
        self.assertIn("压到保护性收货线以下的：1 次", txt)
        self.assertIn("不在保护范围的（自己卖出不到 3 次）：1 次", txt)
