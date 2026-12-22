import json
import io
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch

from quant import agentpolicy


class AgentPolicyTests(unittest.TestCase):
    def write(self, obj):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        p = Path(d.name) / "agent_policy.json"
        p.write_text(json.dumps(obj), encoding="utf-8")
        return p

    def test_expired_policy_is_ignored(self):
        p = self.write({"version": 1, "expires_at": 10, "rules": [{"item_id": 1, "action": "skip"}]})
        self.assertEqual(agentpolicy.load(p, now=11)["rules"], [])

    def test_valid_rules_are_bounded_and_expire(self):
        p = self.write({"version": 1, "expires_at": 500, "rules": [
            {"item_id": 42, "suffix_id": 7, "name": "试验绿装", "action": "control", "expires_at": 400, "reason": "实测高需求高差"},
            {"item_id": 43, "action": "boost", "score_delta": 999},
            {"item_id": 44, "action": "skip", "expires_at": 5},
            {"item_id": 45, "action": "nonsense"},
            {"item_id": 46, "name": "灰色绿装", "action": "approve", "max_unit_price": 2500,
             "reason": "成交证据支持", "experiment_id": "E1", "hypothesis": "验证后能卖掉", "review_at": 400},
            {"item_id": 47, "action": "approve"},  # 没有价格上限的放行无效
        ]})
        got = agentpolicy.load(p, now=100)
        self.assertEqual([(r["item_id"], r["action"]) for r in got["rules"]], [(42, "control"), (43, "boost"), (46, "approve")])
        self.assertEqual(got["rules"][1]["score_delta"], 30.0)
        self.assertEqual(got["rules"][2]["max_unit_price"], 2500)
        self.assertEqual(got["rules"][2]["experiment_id"], "E1")
        self.assertEqual(got["rules"][2]["review_at"], 400)
        self.assertIn('"control"', agentpolicy.lua(got))
        self.assertEqual([r["item_id"] for r in agentpolicy.load(p, now=401)["rules"]], [43, 46])
        self.assertEqual(agentpolicy.load(p, now=501)["rules"], [])

    def test_cli_install_and_reject_stale_snapshot(self):
        src = self.write({"version": 1, "generated_at": 200, "rules": [{"item_id": 42, "action": "watch"}]})
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        dst = Path(d.name) / "active.json"
        with patch.object(agentpolicy, "POLICY", dst):
            with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
                self.assertEqual(agentpolicy.main(["check", str(src)]), 0)
                self.assertEqual(agentpolicy.main(["install", str(src)]), 0)
                self.assertEqual(agentpolicy.load()["rules"][0]["item_id"], 42)
            old = self.write({"version": 1, "generated_at": 100, "rules": [{"item_id": 77, "action": "skip"}]})
            with redirect_stderr(io.StringIO()):
                self.assertEqual(agentpolicy.main(["install", str(old)]), 3)
            self.assertEqual(agentpolicy.load()["rules"][0]["item_id"], 42)

    def test_price_rules_are_validated_bounded_and_expire(self):
        p = self.write({"version": 1, "expires_at": 500, "rules": [], "price_rules": [
            {"id": "blue-armor-B", "strategy": "BLUE", "armor": True, "careful": False, "tier": "B",
             "min_spd": 15, "max_others": 6, "max_frac": 0.75, "min_net_roi": 0.2,
             "max_unit_price": 110000, "expires_at": 400, "reason": "实测赢家"},
            {"id": "bad", "strategy": "BLUE", "max_frac": 9},          # 比例超界，丢弃
            {"id": "wrong-strategy", "strategy": "GEAR", "max_frac": 0.6},
            {"id": "no-band-cap", "strategy": "BLUE", "max_frac": 0.5},  # adjustment 必须有价格带上限
        ]})
        got = agentpolicy.load(p, now=100)
        self.assertEqual(len(got["price_rules"]), 1)
        q = got["price_rules"][0]
        self.assertEqual((q["tier"], q["armor"], q["careful"], q["max_unit_price"]), ("B", True, False, 110000))
        self.assertIn('["price_rules"]', agentpolicy.lua(got))
        self.assertEqual(agentpolicy.load(p, now=401)["price_rules"], [])
        self.assertEqual(agentpolicy.load(p, now=501)["price_rules"], [])


if __name__ == "__main__":
    unittest.main()
