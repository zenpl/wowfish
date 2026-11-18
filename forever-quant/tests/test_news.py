import sqlite3
import unittest

from quant import news, tags

RSS = b"""<?xml version="1.0"?><rss><channel><title>Feed</title>
<item><title>WoW: Forever hotfix raises Thorium Ore spawn rate</title><link>https://example.test/a</link>
<description>&lt;p&gt;More veins, and Runecloth turn-ins.&lt;/p&gt;</description><pubDate>Mon, 16 Nov 2026 08:00:00 +0000</pubDate></item>
<item><title>Retail patch notes</title><link>https://example.test/b</link><description>Nothing about the other game.</description></item>
</channel></rss>"""
ATOM = b"""<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom">
<entry><title>Forever: is flipping Mithril Bars worth it?</title><link href="https://example.test/c"/>
<updated>2026-11-15T10:00:00+00:00</updated><content type="html">&lt;div&gt;thoughts on mithril bar&lt;/div&gt;</content></entry></feed>"""


def make_db():
    db = sqlite3.connect(":memory:")
    db.execute("CREATE TABLE wave_items (item_id INTEGER, name TEXT, turnover REAL)")
    db.execute("CREATE TABLE wave_ticks (item_id INTEGER, t INTEGER, min REAL, median REAL, quantity INTEGER)")
    db.executemany("INSERT INTO wave_items VALUES (?,?,?)", [(10620, "Thorium Ore", 9), (14047, "Runecloth", 8), (3860, "Mithril Bar", 7), (2771, "Tin Ore", 1)])
    return db


class News(unittest.TestCase):
    def test_parse_both_formats(self):
        r = news.parse(RSS)
        self.assertEqual([e["url"] for e in r], ["https://example.test/a", "https://example.test/b"])
        self.assertEqual(r[0]["summary"], "More veins, and Runecloth turn-ins.")
        self.assertGreater(r[0]["published"], 0)
        a = news.parse(ATOM)
        self.assertEqual(a[0]["url"], "https://example.test/c")
        self.assertGreater(a[0]["published"], 0)

    def test_mentions_whole_words_and_plurals(self):
        names = {1: "Tin Ore", 2: "Mithril Bar", 3: "Runecloth"}
        self.assertEqual(news.mentions("Selling mithril bars and RUNECLOTH", names), ["Mithril Bar", "Runecloth"])
        self.assertEqual(news.mentions("Mithril Barrage and Satin Ore", names), [])

    def test_collect_keeps_relevant_once(self):
        db, cfg = make_db(), {"news": {"feeds": ["https://x.test/rss", "https://y.test/atom"]}}
        fetch = lambda url: RSS if "rss" in url else ATOM
        note, fresh = news.collect(cfg, db, now=1000000, fetch=fetch)
        self.assertEqual(sorted(e["url"][-1] for e in fresh), ["a", "c"])             # 没提 Forever 的那条不留
        self.assertEqual({e["url"][-1]: e["goods"] for e in fresh}, {"a": ["Thorium Ore", "Runecloth"], "c": ["Mithril Bar"]})
        self.assertEqual(news.collect(cfg, db, now=1000100, fetch=fetch)[1], [])       # 没到间隔：不读
        self.assertEqual(news.collect(cfg, db, now=1000000 + 7 * 3600, fetch=fetch)[1], [])   # 到了间隔：读了，但都见过
        self.assertIn("Thorium Ore", news.report(db, now=1000200))

    def test_broken_feed_does_not_stop_others(self):
        db, cfg = make_db(), {"news": {"feeds": ["https://bad.test/rss", "https://y.test/atom"]}}
        def fetch(url):
            if "bad" in url:
                raise OSError("HTTP 429")
            return ATOM
        note, fresh = news.collect(cfg, db, now=1000000, fetch=fetch)
        self.assertEqual(len(fresh), 1)
        self.assertIn("bad.test", note)
        self.assertIn("429", news.report(db, now=1000100))


class Tags(unittest.TestCase):
    def test_table_loads_and_covers_stages(self):
        t = tags.load()
        self.assertGreater(len(t), 40)
        self.assertEqual(tags.stage(t[2771]), "低级（40 以下）")
        self.assertEqual(tags.stage(t[10620]), "高级（45 以上）")
        self.assertEqual(tags.stage(t[249409]), "没标")
        self.assertEqual(tags.load("/nonexistent.toml"), {})

    def test_trend_and_report(self):
        db = make_db()
        for d in range(8):                       # 瑟银矿 8 天从 100 跌到 30，在售从 10 涨到 80
            db.execute("INSERT INTO wave_ticks VALUES (10620, ?, ?, 0, ?)", (1794000000 + d * 86400, 100 - d * 10, 10 + d * 10))
        tr = tags.trend(db, 10620)
        self.assertLess(tr["price_chg"], -0.5)
        self.assertGreater(tr["qty_x"], 4)
        self.assertIsNone(tags.trend(db, 2771))
        rep = tags.report(db)
        self.assertIn("Thorium Ore", rep)
        self.assertIn("高级", rep)


if __name__ == "__main__":
    unittest.main()
