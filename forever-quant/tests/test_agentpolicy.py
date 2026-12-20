import json
import tempfile
import unittest
from pathlib import Path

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
        ]})
        got = agentpolicy.load(p, now=100)
        self.assertEqual([(r["item_id"], r["action"]) for r in got["rules"]], [(42, "control"), (43, "boost")])
        self.assertEqual(got["rules"][1]["score_delta"], 30.0)
        self.assertIn('"control"', agentpolicy.lua(got))
        self.assertEqual([r["item_id"] for r in agentpolicy.load(p, now=401)["rules"]], [43])
        self.assertEqual(agentpolicy.load(p, now=501)["rules"], [])


if __name__ == "__main__":
    unittest.main()
