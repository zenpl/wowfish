"""Windows 交易端适配的离线测试（不需要真的打开游戏）。"""
import sys
import unittest
from pathlib import Path
from unittest import mock

import numpy as np

PROJECT_ROOT = Path(__file__).resolve().parents[2]
if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))

from quant import collector as _collector  # noqa: E402

_ORIGINAL_COLLECTOR_GET = _collector._get       # test_core 会把 collector._get 留成 lambda，先保存原函数
IS_WIN = sys.platform == "win32"


@unittest.skipUnless(IS_WIN, "Windows backend")
class TestWindowsBackend(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        import windows_backend
        cls.wb = windows_backend

    def test_input_struct_matches_native_layout(self):
        self.assertEqual(self.wb.ctypes.sizeof(self.wb.INPUT), 40 if sys.maxsize > 2 ** 32 else 28)

    def test_plugin_keys_resolve_to_scancodes(self):
        for name in ("F5", "F6", "F7", "F8", "F9", "F11", "F12", "0", "f10", "equal"):
            vk, scan, _ = self.wb.resolve_key(name)
            self.assertGreater(vk, 0)
            self.assertGreater(scan, 0)
        self.assertEqual(self.wb.resolve_key("F8")[0], 0x77)
        self.assertEqual(self.wb.resolve_key("0")[0], 0x30)
        self.assertEqual(self.wb.resolve_key("equal")[0], 0xBB)

    def test_unknown_key_rejected(self):
        with self.assertRaises(ValueError):
            self.wb.resolve_key("不是按键")

    def test_hold_keys_are_gated_but_release_always_goes_out(self):
        kb = self.wb.Keyboard()
        with mock.patch.object(kb, "wow_focused", return_value=False), \
                mock.patch.object(self.wb, "_send_key") as send:
            self.assertFalse(kb.key_down("Up"))
            send.assert_not_called()
            self.assertTrue(kb.key_up("Up"))          # 失焦也要把按住的状态释放掉
            send.assert_called_once()


@unittest.skipUnless(IS_WIN, "Windows signal reader")
class TestWindowsSignalReader(unittest.TestCase):
    def setUp(self):
        import agent
        self.agent = agent

    @staticmethod
    def screen(block=None, x=0, y=0, size=24):
        # agent.read_screen 在 Windows 请求的是 40x160 的客户区左上角（含自疗色块）。
        img = np.zeros((160, 40, 3), dtype=np.int16)
        if block is not None:
            img[y:y + size, x:x + size] = block
        return img

    def read(self, img):
        with mock.patch.object(self.agent.vision, "win_rect", return_value=(0, 0, 1280, 720)), \
                mock.patch.object(self.agent.vision, "grab", return_value=img):
            return self.agent.read_screen()

    def test_no_signal_in_empty_frame(self):
        self.assertEqual(self.read(self.screen()), {"press": None, "fish": False, "guard": None, "walk": 0, "heal": False, "heal_low": False, "self_heal_low": False, "chain_ready": False, "follow": False, "interact": False})

    def test_slow_disenchant_signal_maps_to_f8(self):
        # 插件：品红，绿色通道 = 键在 DE_KEYS 里的序号 * 30；F8 是第 1 个（30）。
        out = self.read(self.screen((255, 30, 255)))
        self.assertEqual(out["press"], ("F8", "slow"))

    def test_fast_buy_signal_maps_to_f7(self):
        # 蓝色，绿色 = 60；第 2 个键 F7。买入/上架只需按一次。
        out = self.read(self.screen((0, 60, 255)))
        self.assertEqual(out["press"], ("F7", "fast"))

    def test_last_disenchant_key_maps_to_f9(self):
        out = self.read(self.screen((255, 210, 255)))
        self.assertEqual(out["press"], ("F9", "slow"))

    def test_fishing_requests_are_parsed_but_agent_disables_fishing_on_windows(self):
        self.assertFalse(self.agent.FISHING_SUPPORTED)
        out = self.read(self.screen((255, 255, 0), y=44, size=14))
        self.assertTrue(out["fish"])

    def test_heal_request_is_amber_and_distinct_from_fishing(self):
        out = self.read(self.screen((255, 209, 0), x=0, y=84, size=14))
        self.assertTrue(out["heal"])
        self.assertFalse(out["fish"])

    def test_low_health_red_meter_triggers_heal_low_but_green_does_not(self):
        low = self.read(self.screen((255, 115, 115), x=0, y=84, size=14))
        high = self.read(self.screen((115, 255, 115), x=0, y=84, size=14))
        self.assertTrue(low["heal_low"])
        self.assertFalse(high["heal_low"])
        self.assertFalse(low["heal"])
        self.assertFalse(high["heal"])

    def test_self_low_health_pink_block_is_separate_from_leader_heal(self):
        out = self.read(self.screen((255, 115, 115), x=0, y=132, size=14))
        self.assertTrue(out["self_heal_low"])
        self.assertFalse(out["heal_low"])
        self.assertFalse(out["chain_ready"])

    def test_chain_ready_requires_bright_sky_blue_mana_block(self):
        ready = self.read(self.screen((115, 217, 255), x=0, y=108, size=14))
        low = self.read(self.screen((46, 64, 128), x=0, y=108, size=14))
        self.assertTrue(ready["chain_ready"])
        self.assertFalse(low["chain_ready"])
        self.assertFalse(ready["heal_low"])
        self.assertFalse(ready["interact"])

    def test_follow_request_is_cyan_and_distinct_from_other_signals(self):
        out = self.read(self.screen((0, 255, 255), x=24, y=84, size=14))
        self.assertTrue(out["follow"])
        self.assertFalse(out["heal"])
        self.assertFalse(out["fish"])
        self.assertIsNone(out["press"])

    def test_interact_request_is_blue_and_not_decoded_as_action_key(self):
        out = self.read(self.screen((0, 0, 255), x=24, y=108, size=14))
        self.assertTrue(out["interact"])
        self.assertIsNone(out["press"])
        self.assertFalse(out["follow"])
        self.assertFalse(out["heal"])

    def test_walk_signal_decodes_command(self):
        # 上游 2026-12 新增：绿+蓝，蓝通道 = 走路指令号 x 30。
        out = self.read(self.screen((0, 255, 30)))
        self.assertEqual(out["walk"], 1)
        out = self.read(self.screen((0, 255, 210)))
        self.assertEqual(out["walk"], 7)
        out = self.read(self.screen((0, 255, 240)))
        self.assertEqual(out["walk"], 0)             # 超出 1..7 不认

    def test_guard_states(self):
        self.assertEqual(self.read(self.screen((0, 255, 0), y=26, size=14))["guard"], "ok")
        self.assertEqual(self.read(self.screen((255, 0, 0), y=26, size=14))["guard"], "full")
        self.assertEqual(self.read(self.screen((255, 128, 0), y=26, size=14))["guard"], "dead")

    def test_small_noise_block_is_not_a_signal(self):
        # 只有 8x8，不满足插件的纯色方块 10x10 门槛。
        self.assertIsNone(self.read(self.screen((255, 30, 255), size=8))["press"])

    def test_missing_window_returns_empty_state(self):
        with mock.patch.object(self.agent.vision, "win_rect", side_effect=RuntimeError("没找到魔兽窗口")):
            self.assertEqual(self.agent.read_screen(), {"press": None, "fish": False, "guard": None, "walk": 0, "heal": False, "heal_low": False, "self_heal_low": False, "chain_ready": False, "follow": False, "interact": False})


@unittest.skipUnless(IS_WIN, "Windows walker")
class TestWindowsWalker(unittest.TestCase):
    class FakeKeyboard:
        def __init__(self):
            self.events = []

        def key_down(self, key):
            self.events.append(("down", key))
            return True

        def key_up(self, key):
            self.events.append(("up", key))
            return True

        def tap(self, key):
            self.events.append(("tap", key))
            return True

    def setUp(self):
        import agent
        self.agent = agent

    def test_hold_release_and_interact(self):
        kb = self.FakeKeyboard()
        walker = self.agent.Walker(kb, "F10")
        self.assertTrue(walker.apply(4))             # 前进 + 左转：同时按住两个键
        self.assertEqual(set(kb.events), {("down", "Up"), ("down", "Left")})
        self.assertTrue(walker.apply(1))             # 只前进：松开左转
        self.assertIn(("up", "Left"), kb.events)
        self.assertTrue(walker.apply(6))             # 互动：按一下 F10
        self.assertIn(("tap", "F10"), kb.events)
        walker.release_all()                         # 色块消失/失焦必须全部松开
        self.assertEqual(walker.down, set())
        self.assertFalse(walker.apply(0))


class TestPortHelpers(unittest.TestCase):
    def test_export_syncs_to_new_installed_data_addon(self):
        import tempfile
        from quant import config as quant_config
        from quant import export_lua
        with tempfile.TemporaryDirectory() as d:
            base = Path(d)
            src = base / "Recommendations.lua"
            src.write_text("new data", encoding="utf-8")
            target_dir = base / "AddOns" / "ForeverQuantData"
            target_dir.mkdir(parents=True)
            target = target_dir / "Recommendations.lua"
            target.write_text("old data", encoding="utf-8")
            with mock.patch.object(export_lua, "OUT", src), \
                    mock.patch.object(quant_config, "load", return_value={"addon": {"addons_dir": str(base / "AddOns")}}):
                export_lua._sync_installed(src)
            self.assertEqual(target.read_text(encoding="utf-8"), "new data")
            self.assertFalse((target_dir / "Recommendations.lua.tmp").exists())

    def test_transient_timeout_is_retried(self):
        class R:
            status, headers = 200, {}
            def read(self): return b"{}"
            def __enter__(self): return self
            def __exit__(self, *a): return False
        responses = [TimeoutError("read timed out"), R()]
        def fake_urlopen(req, timeout=0):
            value = responses.pop(0)
            if isinstance(value, Exception):
                raise value
            return value
        slept = []
        old_rate = dict(_collector._RATE)
        _collector._RATE.update(left=None, until=0.0)
        try:
            with mock.patch("urllib.request.urlopen", fake_urlopen):
                status, body, _ = _ORIGINAL_COLLECTOR_GET(
                    {"api": {"base": "https://x", "user_agent": "t"}}, "/p",
                    sleep=slept.append, clock=lambda: 100.0)
        finally:
            _collector._RATE.update(old_rate)
        self.assertEqual((status, body, slept), (200, "{}", [1.5]))


if __name__ == "__main__":
    unittest.main()
