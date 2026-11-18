import unittest

from quant import gear, specrule

RULE = {
    "hot_min_value": 0.5, "no_main_penalty": 0.5, "multi_role_factor": 0.5, "multi_role_bonus": 10, "multi_role_cap": 15, "stars_2": 55, "stars_3": 85,
    "confirmed": ["leather:melee", "mail"],
    "suffix_stats": {"灵猴之": ["agi", "sta"], "能量之": ["ap"], "智力之": ["int"], "耐力之": ["sta"], "猛虎之": ["agi", "str"]},
    "roles": {"melee": {"main": ["agi", "ap"], "secondary": {"sta": 0.5}}, "mage": {"main": ["int", "sp"], "secondary": {"sta": 0.3}}},
    "wearers": {"leather": ["melee"], "cloth": ["mage"], "weapon_2h": ["melee"]},
}
W = {("Rogue", "all"): {"agi": 1, "str": 0.5, "sta": 0.4, "ap": 0.5, "dps_m": 7}, ("Hunter", "all"): {"agi": 1, "sta": 0.5, "int": 0.35, "ap": 0.45},
     ("Shaman", "enh"): {"str": 1, "agi": 0.6, "sta": 0.5, "ap": 0.5}, ("Druid", "cat"): {"str": 1, "agi": 1, "sta": 0.5, "ap": 0.5},
     ("Mage", "all"): {"sp": 1, "int": 0.5, "sta": 0.5}}


class SpecRule(unittest.TestCase):
    def test_role_table_normalises_and_doubles_attack_power(self):
        t = specrule.role_table(W[("Rogue", "all")])
        self.assertEqual(t["agi"], 1.0)
        self.assertEqual(t["ap"], 1.0)            # 0.5 × 2：后缀给的攻强是属性点的两倍
        self.assertEqual(t["str"], 0.5)
        self.assertNotIn("dps_m", t)

    def test_untouched_without_weights_or_when_switched_off(self):
        self.assertIs(specrule.apply(RULE, {}), RULE)
        self.assertIs(specrule.apply(dict(RULE, spec_weights=False), W)["roles"], RULE["roles"])

    def test_breadth_counts_talents_but_hot_set_stays(self):
        new = specrule.apply(RULE, W)
        self.assertEqual(RULE["wearers"]["leather"], ["melee"])                          # 原规则没被改动
        self.assertEqual(set(new["wearers"]["leather"]), {"rogue_all", "hunter_all", "shaman_enh", "druid_cat"})
        self.assertNotIn("rogue_all", new["wearers"]["weapon_2h"])                       # 盗贼用不了双手武器
        # 猛虎之（敏捷 + 力量）：原规则只有一个角色想要，新规则四个天赋都想要 -> 需求指数高得多
        self.assertEqual(len(gear.demand_index(RULE, "leather", "猛虎之")[1]), 1)
        self.assertEqual(len(gear.demand_index(new, "leather", "猛虎之")[1]), 4)
        self.assertGreater(gear.demand_index(new, "leather", "猛虎之")[0], gear.demand_index(new, "leather", "能量之")[0] - 1)
        # 哪些后缀算热门不变：耐力之在新权重下够 0.5 分，但原规则不算它热门，照旧不算
        self.assertGreaterEqual(gear.suffix_value(new, "leather", "耐力之")[0], 0.5)
        self.assertEqual(set(gear.hot_suffixes(new, "leather")), set(gear.hot_suffixes(RULE, "leather")))
        self.assertNotIn("耐力之", gear.hot_suffixes(new, "leather"))
        # 有成交验证的组合展开成天赋；整类写法照旧
        self.assertIn("leather:rogue_all", new["confirmed"])
        self.assertIn("mail", new["confirmed"])
        self.assertTrue(gear.is_confirmed(new, "leather", "灵猴之"))
        self.assertEqual((new["stars_2"], new["stars_3"], new["multi_role_bonus"]), (55, 85, 5.0))
        self.assertEqual(specrule.apply(dict(RULE, spec_star_shift=8), W)["stars_3"], 93)
        self.assertEqual(gear.role_name("leather", "druid_cat"), "猫德")

    def test_note_lists_only_the_top_few(self):
        wants = [("rogue_all", 1.0), ("hunter_all", 0.9), ("druid_cat", 0.8), ("shaman_enh", 0.7), ("mage_all", 0.6)]
        specrule.apply(RULE, W)
        note = gear.wants_note("leather", 2.5, wants)
        self.assertIn("等 5 个", note)
        self.assertNotIn("法师", note)


if __name__ == "__main__":
    unittest.main()
