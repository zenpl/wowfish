"""误补记卖出的回滚：只有仍在拍卖行出售的同名货才撤销等量 SOLD…补记。"""
import json
import unittest
from pathlib import Path

from lupa import lua51

CORE = (Path(__file__).resolve().parents[1] / "addon" / "ForeverQuant" / "Core.lua").read_text(encoding="utf-8")


class SoldRepair(unittest.TestCase):
    def setUp(self):
        L = lua51.LuaRuntime(unpack_returned_tuples=True)
        L.execute("print = function() end; time = function() return 123 end; "
                  "ForeverQuantDB = { ledger = {} }; Ledger = { rows = {}, Build = function() end }")
        i = CORE.index("function Ledger.RepairInferredSold(active)")
        j = CORE.index("function Ledger.Reconcile()", i)
        L.execute(CORE[i:j])
        self.L = L
        self.fn = L.eval("Ledger.RepairInferredSold")

    def set_ledger(self, ledger):
        lua_list = "{" + ", ".join(json.dumps(x, ensure_ascii=False) for x in ledger) + "}"
        self.L.execute("ForeverQuantDB.ledger = " + lua_list)

    def test_removes_only_explicit_inferred_sold_rows_where_item_is_active_again(self):
        ledger = [
            "1|POST|4568|0|1|4000|铁片刀|",
            "2|SOLD|0|0|1|0|铁片刀|补记",
            "3|SOLD|0|0|1|0|真实成交|拍卖行",
            "4|SOLD|0|0|1|0|铁片刀|补记",
        ]
        self.set_ledger(ledger)
        self.L.execute("Ledger.rows = { { name = '铁片刀', status = 'sold' } }")
        active = self.L.table_from({"铁片刀": 1})
        n = self.fn(active)
        self.assertEqual(int(n), 1)
        left = [str(self.L.eval("ForeverQuantDB.ledger")[i]) for i in range(1, len(self.L.eval("ForeverQuantDB.ledger")) + 1)]
        self.assertEqual(len(left), 3)
        self.assertIn("|铁片刀|补记", left[1])       # the newest inferred one was rolled back
        self.assertIn("|真实成交|拍卖行", left[2])    # explicit observation is never removed
        self.assertEqual(int(self.L.eval("ForeverQuantDB.soldRepair.n")), 1)

    def test_does_nothing_when_owned_snapshot_matches_open_rows(self):
        ledger = ["1|SOLD|0|0|1|0|铁片刀|补记"]
        self.set_ledger(ledger)
        self.L.execute("Ledger.rows = { { name = '铁片刀', status = 'open' } }")
        self.assertEqual(int(self.fn(self.L.table_from({"铁片刀": 1}))), 0)
        self.assertEqual(int(self.L.eval("#ForeverQuantDB.ledger")), 1)


if __name__ == "__main__":
    unittest.main()
