import math
import random
import time
import unittest

from quant import wave

H0 = 1794000000 // 3600


def series(days, price_at):
    return {H0 + h: price_at(H0 + h) for h in range(days * 24)}


def lh(h):
    return time.localtime(h * 3600).tm_hour


class WaveTest(unittest.TestCase):
    def test_recovers_daily_wave(self):
        # 本地 4 点最便宜、16 点最贵，上下各两成
        hp = series(8, lambda h: 100 * math.exp(-0.2 * math.cos((lh(h) - 4) / 24 * 2 * math.pi)))
        m = wave.fit(hp)
        d = wave.describe(m)
        self.assertLessEqual(min(abs(d["low_hour"] - 4), 24 - abs(d["low_hour"] - 4)), 1)
        self.assertLessEqual(min(abs(d["high_hour"] - 16), 24 - abs(d["high_hour"] - 16)), 1)
        self.assertGreater(d["amp"], 0.25)

    def test_buys_near_trough_and_backtest_beats_random(self):
        rnd = random.Random(1)
        hp = series(18, lambda h: 100 * math.exp(-0.2 * math.cos((lh(h) - 4) / 24 * 2 * math.pi) + rnd.gauss(0, 0.02)))
        trough = max(h for h in hp if lh(h) == 4)
        sg = wave.signal(wave.fit(hp, upto=trough))
        self.assertEqual(sg["verdict"], "买")
        self.assertGreater(sg["edge"], 0.15)
        peak = max(h for h in hp if lh(h) == 16)
        self.assertNotEqual(wave.signal(wave.fit(hp, upto=peak))["verdict"], "买")
        bt = wave.backtest(hp)
        self.assertGreater(bt["n"], 2)
        self.assertGreater(bt["mean"], bt["base"])
        self.assertGreater(bt["mean"], 0.1)

    def test_one_week_of_data_does_not_trade_on_hour_alone(self):
        hp = series(8, lambda h: 100 * math.exp(-0.2 * math.cos((lh(h) - 4) / 24 * 2 * math.pi)))
        trough = max(h for h in hp if lh(h) == 4)
        self.assertNotEqual(wave.signal(wave.fit(hp, upto=trough))["verdict"], "买")

    def test_dip_below_normal_is_a_buy(self):
        rnd = random.Random(3)
        hp = series(8, lambda h: 100 * math.exp(rnd.gauss(0, 0.03)))
        last = max(hp)
        hp[last] = 60
        sg = wave.signal(wave.fit(hp))
        self.assertEqual(sg["verdict"], "买")
        self.assertLess(sg["z"], -1)

    def test_flat_noise_gives_no_buy(self):
        rnd = random.Random(2)
        hp = series(8, lambda h: 100 * math.exp(rnd.gauss(0, 0.01)))
        self.assertEqual(wave.backtest(hp)["n"], 0)

    def test_too_little_data(self):
        self.assertIsNone(wave.fit(series(2, lambda h: 100)))

    def test_hourly_merges_points_in_same_hour(self):
        hp = wave.hourly([(H0 * 3600 + 10, 100), (H0 * 3600 + 1900, 120), ((H0 + 1) * 3600, 0)])
        self.assertEqual(hp, {H0: 110})


class IngestTest(unittest.TestCase):
    def test_game_lines_are_stored_and_override_source(self):
        import sqlite3
        db = sqlite3.connect(":memory:")
        db.row_factory = sqlite3.Row
        db.executescript(wave.SCHEMA)
        db.execute("INSERT INTO wave_ticks VALUES(2589,1000,30,NULL,NULL,NULL,5,NULL,'table')")
        lines = ["#WAVE|1000|2589|20|9000|3|25|28", "#WAVE|1000|2592|40|500|0|0|0", "#SCAN|1|x", "#WAVE|bad"]
        self.assertEqual(wave.ingest_game(db, lines), 2)
        self.assertEqual(wave.ingest_game(db, lines), 0)
        r = db.execute("SELECT min, src FROM wave_ticks WHERE item_id=2589").fetchone()
        self.assertEqual((r["min"], r["src"]), (20, "game"))
        d = db.execute("SELECT * FROM wave_depth").fetchall()
        self.assertEqual([(x["item_id"], x["q0"], x["d20"]) for x in d], [(2589, 3, 25)])


class ExportTest(unittest.TestCase):
    def test_patch_wave_replaces_only_its_block(self):
        import tempfile, os
        from quant import export_lua
        item = dict(item_id=1, name="Ore", price=100, level=120.0, z=-1.5, trend=-0.02, low_hour=3, high_hour=15, net_amp=0.1, verdict="买",
                    edge=0.2, sell_hour=15, sell_price=130.0, buy_hour=3, buy_price=95.0, depth=dict(q0=5, d20=104), backtest=None, days=8, stale=False)
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "R.lua")
            open(p, "w", encoding="utf-8").write("ForeverQuantRecommendations = {\n    ah_cut = 0.05,\n}\n")
            export_lua.patch_wave(dict(at=10, items=[item]), path=p)
            export_lua.patch_wave(dict(at=20, items=[dict(item, price=90)]), path=p)
            txt = open(p, encoding="utf-8").read()
        self.assertEqual(txt.count("-- WAVE-BEGIN"), 1)
        self.assertIn("at = 20", txt); self.assertNotIn("at = 10", txt)
        self.assertIn("price = 90", txt); self.assertIn("q0 = 5", txt); self.assertIn("ah_cut = 0.05", txt)
        self.assertTrue(txt.rstrip().endswith("}"))


class WireInboxTest(unittest.TestCase):
    def test_inbox_dispatch(self):
        import sqlite3, tempfile, pathlib
        from quant import inbox
        db = sqlite3.connect(":memory:"); db.row_factory = sqlite3.Row
        seen = []
        handlers = dict(inbox.HANDLERS)
        try:
            inbox.handler("WAVE")(lambda db, cfg, m: seen.append((m.seq, m.sent_at)) or f"{wave.ingest_game(db, wave.wire_lines(m.body))} 点")
            inbox.handler("BOOM")(lambda db, cfg, m: 1 / 0)
            with tempfile.TemporaryDirectory() as d:
                box = pathlib.Path(d)
                (box / "a.txt").write_text("WAVE|7|1794670100\n1794670000\n2589,21,5000\n4338,541,6807,296,541,541\nbad,row\n0,0,0", encoding="utf-8")
                (box / "b.txt").write_text("TEST|1|1794670100\nhello", encoding="utf-8")
                (box / "c.txt").write_text("LEDGER|3|1794670100\nsomething nobody handles yet", encoding="utf-8")
                (box / "d.txt").write_text("BOOM|1|1\nx", encoding="utf-8")
                got = dict(inbox.process(db, {}, box))
                self.assertEqual(got["WAVE"], "2 点")
                self.assertIn("测试消息 #1", got["TEST"])
                self.assertIn("处理出错", got["BOOM"])
                self.assertEqual(sorted(p.name for p in box.iterdir()), ["c.txt", "d.bad"])     # 处理完的删掉，没人认领的留着，出错的留作 .bad
                (box / "a.txt").write_text("WAVE|8|1794670200\n1794670000\n2589,21,5000", encoding="utf-8")
                self.assertEqual(dict(inbox.process(db, {}, box))["WAVE"], "0 点")              # 重载存盘又送来同一批：不重复算
        finally:
            inbox.HANDLERS.clear(); inbox.HANDLERS.update(handlers)
        self.assertEqual(seen, [(7, 1794670100), (8, 1794670200)])
        self.assertEqual(db.execute("SELECT COUNT(*) FROM wave_ticks WHERE src='game'").fetchone()[0], 2)
        d = db.execute("SELECT q0, d20 FROM wave_depth WHERE item_id=4338").fetchone()
        self.assertEqual((d["q0"], d["d20"]), (296, 541))


class LedgerTest(unittest.TestCase):
    SAVED = '''
ForeverQuantDB = {
["ledger"] = {
"1794686802|BUY|7406|14330|1|6900|强盗之间谍腰带|", -- [1]
"1794686802|BUY|7406|14330|1|6900|强盗之间谍腰带|", -- [2]
"1794686900|POST|7406|14330|1|9900|强盗之间谍腰带|re=0", -- [3]
},
["tradeLog"] = {
"1794686900|POST|7406|14330|9900|9900|强盗之间谍腰带", -- [1]
},
["log"] = {
"#SCAN|1|Horde|x|0|0", -- [1]
},
}
'''

    def test_wire_then_saved_file_do_not_duplicate(self):
        import sqlite3
        from quant import inbox, ledger
        db = sqlite3.connect(":memory:")
        note = ledger._on_wire(db, {}, inbox.Message("LEDGER|1|1794686803\n1\t1794686802|BUY|7406|14330|1|6900|强盗之间谍腰带|\n"
                                                     "3\t1794686900|POST|7406|14330|1|9900|强盗之间谍腰带|re=0\nbroken line"))
        self.assertIn("2 条流水（新 2 条）", note)
        self.assertEqual(ledger._on_wire(db, {}, inbox.Message("LEDGER|2|1\n1\t1794686802|BUY|7406|14330|1|6900|强盗之间谍腰带|")).split("，")[0], "1 条流水（新 0 条）")
        self.assertIn("缺 1 条", ledger.report(db, now=1794690000))                 # 第 2 条没送到：看得出来
        self.assertEqual(ledger.import_saved(db, self.SAVED), 2)                    # 存盘补上第 2 条（同一秒同一件，不能被当成重复）和操作日志
        self.assertEqual(ledger.import_saved(db, self.SAVED), 0)
        rows = db.execute("SELECT idx, kind, amount, src FROM game_ledger WHERE book='ledger' ORDER BY idx").fetchall()
        self.assertEqual(rows, [(1, "BUY", 6900, "wire"), (2, "BUY", 6900, "saved"), (3, "POST", 9900, "wire")])
        self.assertEqual(db.execute("SELECT amount, extra FROM game_ledger WHERE book='trade'").fetchall(), [(9900, "9900")])

    def test_saved_file_after_trim_keeps_numbering(self):
        import sqlite3
        from quant import ledger
        db = sqlite3.connect(":memory:")
        text = ('ForeverQuantDB = {\r\n["ledgerBase"] = 100,\r\n["ledger"] = {\r\n"1794686802|BUY|7406|14330|1|6900|腰带|", -- [1]\r\n},\r\n'
                '["tradeBase"] = 40,\r\n["tradeLog"] = {\r\n"1794686900|POST|7406|14330|9900|9900|腰带", -- [1]\r\n},\r\n}\r\n')
        self.assertEqual(ledger.import_saved(db, text), 2)
        self.assertEqual(db.execute("SELECT book, idx FROM game_ledger ORDER BY book").fetchall(), [("ledger", 101), ("trade", 41)])
        rep = ledger.report(db, now=1794690000)
        self.assertNotIn("缺", rep); self.assertIn("BUY", rep)

    def test_scan_over_wire(self):
        import sqlite3
        from quant import gear, inbox
        db = sqlite3.connect(":memory:"); db.row_factory = sqlite3.Row
        body = "#SCAN|1794520894|Horde|R|0|0\n3042|0|0|44|4590|28|33|0|2|3|INVTYPE_RANGEDRIGHT||短枪\n#VSTAT|0|0\n#END|1794520929|complete|54|1"
        self.assertIn("已入库", gear._on_wire(db, {}, inbox.Message("SCAN|1|1\n" + body)))
        self.assertIn("不重复入库", gear._on_wire(db, {}, inbox.Message("SCAN|2|1\n" + body)))      # 重载存盘又送来同一次
        self.assertEqual(gear.latest_scans(db, 1)[0]["scanned_at"], 1794520894)


if __name__ == "__main__":
    unittest.main()
