import json
import unittest

from quant import poolpack

SV = '''
ForeverQuantDB = {
["log"] = { "x", "y" },
["known"] = {
["6546:治疗之士兵护腿"] = { ["id"] = 6546, ["name"] = "治疗之士兵护腿", ["suffix"] = 14315, ["best"] = 3, ["stars"] = 2, ["buy"] = 550, ["target"] = 3300, ["verified"] = true },
["15350:预言之猎头者便鞋"] = { ["id"] = 15350, ["name"] = "预言之猎头者便鞋", ["suffix"] = 14473, ["stars"] = 2, ["buy"] = 2500, ["target"] = 6026 },
},
["marks"] = { ["9782:14303"] = { ["want"] = true, ["gap"] = 4.4 }, ["1:0"] = "no" },
["favCap"] = 100,
["favSet"] = { ["9782:14303"] = { ["id"] = 9782, ["ilvl"] = 23, ["suffix"] = 14303 } },
["holdings"] = { { ["name"] = "不该出现" } },
["chars"] = { ["某个角色"] = {} },
}
'''


class PoolPack(unittest.TestCase):
    def test_only_pool_tables_are_taken(self):
        d = poolpack.read(SV)
        self.assertEqual(set(d), {"known", "marks", "favSet", "favCap"})
        self.assertEqual(d["known"]["6546:治疗之士兵护腿"]["target"], 3300)
        self.assertEqual(d["favCap"], 100)
        self.assertEqual(d["marks"]["1:0"], "no")

    def test_dump_is_json_one_item_per_line_and_stable(self):
        d = poolpack.read(SV)
        txt = poolpack.dump(d, 1000, now=2000)
        back = json.loads(txt)
        self.assertEqual(back["known"], d["known"])
        self.assertEqual(back["meta"]["summary"], {"known": 2, "three_star": 1, "two_star": 1, "want": 1, "marks": 2, "fav": 1, "key_lvl": 0})
        self.assertNotIn("不该出现", txt)
        self.assertNotIn("某个角色", txt)
        self.assertEqual(sum(l.startswith('"6546:') for l in txt.split("\n")), 1)
        self.assertEqual(txt, poolpack.dump(poolpack.read(SV), 1000, now=2000))

    def test_empty_pool_is_not_written(self):
        import tempfile, pathlib
        with tempfile.TemporaryDirectory() as tmp:
            f = pathlib.Path(tmp) / "sv.lua"
            f.write_text('ForeverQuantDB = { ["known"] = {} }', encoding="utf-8")
            out = pathlib.Path(tmp) / "pool.json"
            with self.assertRaises(ValueError):
                poolpack.pack(f, out)
            self.assertFalse(out.exists())


if __name__ == "__main__":
    unittest.main()
