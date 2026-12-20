"""蓝装 / 紫装名单：行情站限流时不能悄悄丢货（2026-12-11：680 种只进了 145 种，说服者这些高级紫装全没盯上）。"""
import sqlite3
import tempfile
import unittest
import urllib.error
from pathlib import Path
from unittest import mock

from quant import blue, collector

CFG = {"market": {"id": "m"}, "api": {"base": "http://x", "user_agent": "t"}}


def mkdb(rows):
    db = sqlite3.connect(":memory:")
    db.row_factory = sqlite3.Row
    db.execute("CREATE TABLE quotes(snapshot_id, item_id, median, min_buyout, quantity, sold_per_day)")
    db.executemany("INSERT INTO quotes VALUES(1,?,?,?,?,?)", rows)
    return db


def detail(price):
    return {"series": [{"t": i, "min": price} for i in range(30)], "latest": {"median": price}}


class Build(unittest.TestCase):
    def setUp(self):
        self.cache = Path(tempfile.mkdtemp()) / "c.json"
        # 1 = 便宜蓝武，2 = 贵的紫武（走得动），3 = 蓝甲
        self.gdb = {1: dict(name="便宜", q=3, ilvl=30, req=25, sub=7, cls=2), 2: dict(name="说服者", q=4, ilvl=63, req=58, sub=4, cls=2),
                    3: dict(name="蓝甲", q=3, ilvl=40, req=35, sub=3, cls=4)}
        self.db = mkdb([(1, 20000, 18000, 5, 3.0), (2, 8000000, 8000000, 1, 12.0), (3, 50000, 40000, 4, 2.0)])

    def run_build(self, fetch, now, **kw):
        with mock.patch.object(blue, "gear_db", return_value=self.gdb):
            return blue.build(CFG, self.db, 1, fetch=fetch, now=now, cache=self.cache, **kw)

    def test_limited_fetch_takes_valuable_first_and_resumes(self):
        seen = []
        f = lambda iid: (seen.append(iid), detail(1000 * iid))[1]
        b = self.run_build(f, 1000.0, max_fetch=1)
        self.assertEqual(seen, [2])                                   # 值钱走量的先拉
        self.assertEqual([i["name"] for i in b["items"]], ["说服者"])
        self.assertEqual(b["waiting"], 2)
        b = self.run_build(f, 2000.0, max_fetch=5)                    # 下一轮接着拉剩下的，拉过的不重拉
        self.assertEqual(sorted(seen), [1, 2, 3])
        self.assertEqual(len(seen), 3)
        self.assertEqual((len(b["items"]), b["waiting"]), (3, 0))

    def test_error_stops_but_keeps_what_it_has(self):
        def f(iid):
            if iid != 2:
                raise urllib.error.HTTPError("u", 429, "Too Many Requests", {}, None)
            return detail(5000)
        b = self.run_build(f, 1000.0)
        self.assertEqual([i["item_id"] for i in b["items"]], [2])
        self.assertEqual(b["waiting"], 2)
        calls = []
        b = self.run_build(lambda iid: (calls.append(iid), detail(7))[1], 2000.0)
        self.assertNotIn(2, calls)                                    # 一天内不重拉
        self.assertEqual(b["waiting"], 0)

    def test_stale_profile_refreshed_and_price_from_latest_table(self):
        self.run_build(lambda iid: detail(100), 1000.0)
        self.db.execute("UPDATE quotes SET min_buyout=7777 WHERE item_id=2")
        calls = []
        b = self.run_build(lambda iid: (calls.append(iid), detail(200))[1], 1000.0 + 3600)
        self.assertEqual(calls, [])
        self.assertEqual(next(i for i in b["items"] if i["item_id"] == 2)["cur"], 7777)
        b = self.run_build(lambda iid: (calls.append(iid), detail(200))[1], 1000.0 + 25 * 3600)
        self.assertEqual(sorted(calls), [1, 2, 3])
        self.assertEqual(b["items"][0]["typ"], 200)


class EpicWatch(unittest.TestCase):
    IT = dict(item_id=1, name="紫", armor=False, epic=True, req=58, typ=7900000, recent=7900000, lmed=8000000, spd=0.2, cur=8000000)

    def test_slow_high_price_epic_is_watched_but_never_bought(self):
        s = blue.snipe([self.IT], need={1: {"need": 0}})
        self.assertEqual(s[1], ("高价紫装", int(7900000 * 0.50), 7900000, "C", True))
        s = blue.snipe([dict(self.IT, armor=True)], need={})          # 面板没读到的紫甲（神像、圣契）也盯
        self.assertTrue(s[1][4])

    def test_fast_high_price_epic_keeps_its_tier_but_no_buy(self):
        s = blue.snipe([dict(self.IT, spd=12.0)], need={1: {"need": 3}})
        self.assertEqual((s[1][3], s[1][4]), ("A", True))

    def test_cheaper_epic_unchanged(self):
        s = blue.snipe([dict(self.IT, typ=900000, recent=900000, lmed=900000, spd=12.0)], need={1: {"need": 3}})
        self.assertFalse(s[1][4])
        self.assertEqual(blue.snipe([dict(self.IT, typ=900000, recent=900000, lmed=900000)], need={1: {"need": 0}}), {})
        s = blue.snipe([dict(self.IT, typ=2000000, recent=2000000, lmed=2000000, spd=12.0)], need={1: {"need": 3}})
        self.assertFalse(s[1][4])                                     # 100–300 金、本来就在盯的：规则不变

    def test_export_marks_nobuy(self):
        from quant import export_lua
        b = {"at": 1, "items": [dict(self.IT, kind="单手锤", qty=1, low=1, high=1, points=30, ilvl=63)], "need": {}}
        self.assertIn("nobuy = true", "\n".join(export_lua.blue_lines(b)))


class Rate(unittest.TestCase):
    def setUp(self):
        collector._RATE.update(left=None, until=0.0)

    def test_429_waits_and_retries(self):
        class R:
            status, headers = 200, {"x-ratelimit-remaining": "29", "x-ratelimit-reset": "60"}
            def read(self): return b"{}"
            def __enter__(self): return self
            def __exit__(self, *a): return False
        seq = [urllib.error.HTTPError("u", 429, "x", {"x-ratelimit-reset": "40"}, None), R()]
        slept = []
        def op(req, timeout=0):
            r = seq.pop(0)
            if isinstance(r, Exception):
                raise r
            return r
        with mock.patch("urllib.request.urlopen", op):
            st, body, _ = collector._get(CFG, "/p", sleep=slept.append, clock=lambda: 100.0)
        self.assertEqual((st, body, slept), (200, "{}", [41.0]))

    def test_waits_when_quota_nearly_used(self):
        class R:
            status, headers = 200, {"x-ratelimit-remaining": "1", "x-ratelimit-reset": "30"}
            def read(self): return b"{}"
            def __enter__(self): return self
            def __exit__(self, *a): return False
        slept = []
        with mock.patch("urllib.request.urlopen", lambda req, timeout=0: R()):
            collector._get(CFG, "/p", sleep=slept.append, clock=lambda: 100.0)
            self.assertEqual(slept, [])
            collector._get(CFG, "/p", sleep=slept.append, clock=lambda: 110.0)
        self.assertEqual(slept, [21.0])


class GearDB(unittest.TestCase):
    def make_cfg(self, d, locale=None):
        addons = Path(d) / "_forever_" / "Interface" / "AddOns"
        addons.mkdir(parents=True)
        if locale:
            wtf = Path(d) / "_forever_" / "WTF"
            wtf.mkdir(parents=True)
            (wtf / "Config.wtf").write_text('SET textLocale "%s"\n' % locale, encoding="utf-8")
        return {"addon": {"addons_dir": str(addons)}}

    def test_new_dungeonsforevergear_localized_table(self):
        """2026-12 的新版把物品表从 Core/Data/Data_Gear.lua 改到本地化文件，第 4 列图标可以是数字或字符串。"""
        with tempfile.TemporaryDirectory() as d:
            cfg = self.make_cfg(d, "zhCN")
            data = Path(d) / "_forever_" / "Interface" / "AddOns" / "DungeonsForeverGear" / "Core" / "Data"
            (data / "enUS").mkdir(parents=True)
            (data / "Data_Gear.lua").write_text("local ns = _G.DF_NS or {}\nns.GearData = readKey('X')\n", encoding="utf-8")
            # 9401 蓝武（品质3、等级38、单手剑）、3075 紫甲；最后一条图标是数字也应能读。
            (data / "enUS" / "Data_Gear.lua").write_text(
                'ns.GearData = {\n'
                '  {9401,"盗匪长剑",3748187,"inv_sword_19"},\n'
                '  {3075,"烈焰之眼",17402300,133603},\n'
                '}\n', encoding="utf-8")
            g = blue.gear_db(cfg)
            self.assertEqual(len(g), 2)
            self.assertEqual((g[9401]["q"], g[9401]["req"], g[9401]["sub"], g[9401]["cls"]), (3, 38, 7, 2))
            self.assertEqual((g[3075]["cls"], g[3075]["q"]), (4, 4))

    def test_old_inline_database_still_supported(self):
        with tempfile.TemporaryDirectory() as d:
            cfg = self.make_cfg(d)
            data = Path(d) / "_forever_" / "Interface" / "AddOns" / "DungeonsForeverGear" / "Core" / "Data"
            data.mkdir(parents=True)
            (data / "Data_Gear.lua").write_text('{35,"弯曲的法杖",1414531089,"inv_staff_08"}\n', encoding="utf-8")
            g = blue.gear_db(cfg)
            self.assertEqual(g[35]["name"], "弯曲的法杖")
            self.assertEqual(g[35]["cls"], 2)


if __name__ == "__main__":
    unittest.main()
