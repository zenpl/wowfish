import unittest

from quant import blueguide as bg, export_lua

LOOT = '''local _, ns = ...
ns.DungeonLoot = {
    ["razorfen_kraul"] = {
        { "Overlord Ramtusk", "主宰拉姆塔斯", "", "4420", {
            { 6687, 30, true },
        } },
    },
}'''
NAMES = '{ id = "razorfen_kraul",     name = "剃刀沼泽",  nameEn = "Razorfen Kraul" },'
BIS = '''levels = {
        [30] = {
            updated = "x",
            classes = {
                { slug = "warrior", specs = { { id = "pve", slots={["two-hand"]={{6975,3,"武器伤害 +6"},{6975,3}},["waist"]={{1,3}}},rows={["two-hand"]={{item=6975,q=3,src={t="other",note="任务：旋风武器"}},{item=6687,q=3,src={boss="主宰拉姆塔斯",t="boss",dung="剃刀沼泽"}}}} } } },'''


def tip(name, bind, hand, typ, lo, hi, spd, dps, req, *stats):
    return " // ".join([name, bind, f"{hand} ~ {typ}", f"{lo} - {hi}伤害 ~ 速度 {spd:.2f}", f"（每秒伤害{dps}）", *stats, f"需要等级 {req}"])


TIPS = {
    1: tip("拍卖大斧", "装备后绑定", "双手", "斧", 60, 90, 3.3, 27.7, 28),
    2: tip("副本大斧", "拾取后绑定", "双手", "斧", 62, 94, 3.8, 28.9, 29, "+15 力量"),
    3: tip("法师杖", "装备后绑定", "双手", "法杖", 40, 60, 3.0, 20.0, 27, "+10 智力", "装备： 使所有法术和魔法效果所造成的伤害和治疗效果提高最多12点。"),
    4: tip("联盟商人剑", "拾取后绑定", "单手", "剑", 30, 50, 2.7, 21.3, 28, "+7 力量"),
    5: tip("绿斧", "装备后绑定", "双手", "斧", 50, 70, 3.0, 20.0, 28),
}
GDB = {i: dict(name="", q=3, ilvl=30, req=0, sub=0, cls=2) for i in TIPS}
GDB[5]["q"] = 2


class Guide(unittest.TestCase):
    def test_sources(self):
        self.assertEqual(bg.parse_dungeon_loot(LOOT, NAMES), {6687: "剃刀沼泽 · 主宰拉姆塔斯"})
        src, picks = bg.parse_bis(BIS)
        self.assertEqual(src[6975], "任务：旋风武器")
        self.assertEqual(src[6687], "剃刀沼泽 · 主宰拉姆塔斯")
        self.assertEqual(picks, {("战士", 6975): "30 级配装榜首选"})

    def test_ranks_tradeable_and_bound_together(self):
        g = {c["cls"]: c for c in bg.build(TIPS, GDB, {2: "剃刀沼泽 · 某首领", 4: "商人：某人（联盟）"}, {("战士", 2): "30 级配装榜首选"}, skip_side="（联盟）")}
        war = g["战士"]["bands"]
        self.assertEqual([b["band"] for b in war], ["20 级段"])
        two = next(r for r in war[0]["roles"] if r["role"] == "双手武器")
        self.assertEqual([it["id"] for it in two["items"]], [2, 1])                 # 副本那把带力量，排前面；绿武不进
        self.assertTrue(two["items"][0]["bop"] and "剃刀沼泽" in two["items"][0]["src"] and two["items"][0]["pick"])
        self.assertFalse(any(r["role"] == "单手武器" for r in war[0]["roles"]))      # 对面阵营商人卖的那把不列
        mage = g["法师"]["bands"][0]["roles"]
        self.assertEqual([it["id"] for it in mage[0]["items"]], [3])                 # 法师只看得上法杖；大斧用不了
        self.assertNotIn(3, [it["id"] for r in war[0]["roles"] for it in r["items"]])
        self.assertIn("副本大斧", bg.report(list(g.values()), prices={1: 12300}, only="战士"))

    def test_spec_weights_from_gear_addon(self):
        txt = '''  specs = {
    Warrior = {{k="arms", zh="武器", w={str=1, agi=0.7, dps_m=7}}, {k="fury", zh="狂怒", w={str=1, dps_m=7}}},
    Mage = {{k="all", zh="通用", w={sp=1, int=0.5, sta=0.5}}},
  },'''
        w = bg.parse_weights(txt)
        self.assertEqual(w[("Warrior", "arms")], {"str": 1.0, "agi": 0.7, "dps_m": 7.0})
        g = {c["cls"]: c for c in bg.build(TIPS, GDB, wts=w)}
        two = next(r for r in g["战士"]["bands"][0]["roles"] if r["role"] == "双手武器")
        self.assertEqual(two["unit"], "天赋权重分")
        self.assertEqual([(it["id"], it["score"]) for it in two["items"]], [(2, 217.3), (1, 193.9)])     # 28.9×7+15 ; 27.7×7
        staff = g["法师"]["bands"][0]["roles"][0]["items"]
        self.assertEqual([(it["id"], it["score"]) for it in staff], [(3, 17.0)])                          # 法伤 12 + 智力 10×0.5，白字不算
        self.assertEqual(next(r for r in g["圣骑士"]["bands"][0]["roles"] if r["role"].startswith("双手"))["unit"], "等效秒伤")   # 没给权重的职业退回老算法

    def test_demand_index(self):
        tips = dict(TIPS)
        tips[6] = tip("另一把拍卖斧", "装备后绑定", "双手", "斧", 50, 80, 3.0, 24.0, 28)
        tips[7] = tip("没对手的匕首", "装备后绑定", "单手", "匕首", 17, 33, 1.3, 19.2, 26, "+7 敏捷")
        gdb = {i: dict(name="", q=3, ilvl=30, req=0, sub=0, cls=2) for i in tips}
        gdb[5]["q"] = 2
        w = {("Warrior", "arms"): {"str": 1, "dps_m": 7}, ("Warrior", "fury"): {"str": 1, "agi": 0.7, "dps_m": 7}, ("Rogue", "all"): {"agi": 1, "dps_m": 7},
             ("Shaman", "enh"): {"str": 1, "agi": 0.6, "dps_m": 8}, ("Paladin", "ret"): {"str": 1, "dps_m": 8}, ("Hunter", "all"): {"agi": 1, "dps_m": 0.5}}
        d = bg.demand(tips, gdb, {2: "剃刀沼泽 · 某首领"}, {}, wts=w)
        self.assertNotIn(2, d)                                   # 不能交易的不打分
        # 28 级的拍卖大斧：能买到的里最好，但 29 级的副本大斧它那时还用不了，不算对手 -> 位置分 3，几个职业都这么看 -> 3 星
        self.assertEqual(d[1]["need"], 3)
        self.assertIn("副本 / 任务里没有比它强的", d[1]["why"])
        self.assertEqual(d[6]["need"], 0)                        # 同一级的另一把：比最好的差一成以上，排不上
        self.assertEqual(d[6]["who"], "没人专门要")
        self.assertEqual(d[7]["need"], 3)                        # 匕首：盗贼、战士、萨满都排第一
        self.assertIn("盗贼", d[7]["who"])
        tips[8] = tip("猎人的弓", "装备后绑定", "远程", "弓", 20, 40, 2.4, 16.7, 26, "+4 敏捷")
        gdb[8] = dict(name="", q=3, ilvl=30, req=0, sub=2, cls=2)
        one = bg.demand(tips, gdb, wts=w)[8]
        self.assertEqual(one["need"], 2)                         # 只有猎人把它当主武器（战士、盗贼只当属性件，最多 2 分）：降一星
        self.assertIn("猎人", one["who"])

    def test_export(self):
        blue = {"at": 1, "items": [dict(item_id=1, name="拍卖大斧", kind="双手斧", req=28, cur=1, qty=1, typ=1, low=1, high=1, spd=1.0, points=30)],
                "guide": bg.build(TIPS, GDB)}
        txt = "\n".join(export_lua.blue_lines(blue))
        self.assertIn('cls = "战士"', txt)
        self.assertIn("bop = true", txt)
        from lupa import lua51
        t = lua51.LuaRuntime().eval("{\n" + txt + "\n}")                            # 生成的是合法的 Lua
        self.assertEqual(t.blue.guide[1].cls, "战士")


if __name__ == "__main__":
    unittest.main()
