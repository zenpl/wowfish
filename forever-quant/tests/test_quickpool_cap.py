"""快扫池的吞吐反馈：池子大小由实测耗时决定，不写死。"""
import unittest
from pathlib import Path

from lupa import lua51

CORE = (Path(__file__).resolve().parents[1] / "addon" / "ForeverQuant" / "Core.lua").read_text(encoding="utf-8")


def snippet(start, end_marker):
    i = CORE.index(start)
    j = CORE.index(end_marker, i)
    return CORE[i:j]


class AdaptiveCap(unittest.TestCase):
    def setUp(self):
        self.L = lua51.LuaRuntime(unpack_returned_tuples=True)
        self.L.execute("POOL_MAX = 100\nPool = {}\n" + snippet("Pool.CAP_MIN,", "function Pool.Busy()"))

    def tune(self, cap, took, fav=100, ema=None, n=None, timeouts=0):
        L = self.L
        L.execute("ForeverQuantDB = { favCap = %d, quickPoolCap = %d, quickPoolEma = %s }" %
                  (fav, cap, "nil" if ema is None else repr(ema)))
        L.execute("Pool.how = '偏好批量'; Pool.took = %r; Pool.n = %d; Pool.timeouts = %d" %
                  (took, cap if n is None else n, timeouts))
        L.execute("Pool.TuneCap()")
        return int(L.eval("ForeverQuantDB.quickPoolCap")), L.eval("ForeverQuantDB.quickPoolEma")

    def test_cap_is_clamped_to_working_bounds(self):
        self.tune(200, 0.5)
        self.assertEqual(int(self.L.eval("Pool.TargetCap()")), 100)
        self.tune(5, 0.5)
        self.assertEqual(int(self.L.eval("Pool.TargetCap()")), 24)

    def test_fast_round_grows_cap_slow_round_shrinks_it(self):
        self.assertEqual(self.tune(60, 0.5)[0], 64)          # fast -> +4
        self.assertEqual(self.tune(100, 0.5)[0], 100)         # already at hard cap
        self.assertEqual(self.tune(80, 3.0)[0], 76)           # slow -> -4
        self.assertEqual(self.tune(80, 0.5, timeouts=1)[0], 72)  # timed-out detail -> -8

    def test_never_grows_if_the_pool_did_not_fill_the_target(self):
        self.assertEqual(self.tune(80, 0.5, n=40)[0], 80)

    def test_can_exceed_available_favorite_slots_up_to_100(self):
        # 2026-12-21 玩家要求：favCap 只有42/74 时也不再锁死池子；最高100，多出的部分逐件轮查。
        self.assertEqual(self.tune(100, 0.5, fav=58)[0], 100)
        self.assertEqual(self.tune(96, 0.5, fav=74)[0], 100)


if __name__ == "__main__":
    unittest.main()
