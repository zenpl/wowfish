"""蓝色武器按职业整理：每个职业、每个等级段（10 / 20 / 30 / 40 级段）、每种用法，最好的几把蓝武是哪些。

能交易的（装备后绑定，拍卖行买得到）和不能交易的（拾取后绑定：副本掉落、任务奖励、商人卖）放在一起按同一个分数排，
这样能看出"拍卖行这把值不值得买"：旁边要是有一把差不多、打个副本就有的，这把就卖不上价。

面板来自游戏里读到的提示文字（blue.read_tips），来源来自本机装的 DungeonsForever 系列插件的数据（副本掉落表、商人、稀有怪、
任务奖励、配装榜）。

分数：优先用本机 GearInsight_Forever 插件带的"按天赋的属性权重"（SpecGearData.lua，它自己的推荐装备就是这么排的）：
  分数 = 各属性 × 该天赋的权重之和；武器秒伤乘 dps_m（远程乘 dps_r），副手那把秒伤只算一半。
它没给法系的魔杖秒伤权重（魔杖只算属性会全是 0 分），这一项我们自己补：魔杖秒伤按 1 分算。
没装那个插件时退回我们自己按经典旧世常识定的折算（下面那几个函数）。分数只在同一种用法里可比。
"""
import os
import re
from pathlib import Path

from . import blue

BANDS = [(10, 19, "10 级段"), (20, 29, "20 级段"), (30, 39, "30 级段"), (40, 49, "40 级段"), (50, 60, "50 ~ 60 级段")]
WINDOW = 5                               # 需求指数：和需要等级低不超过这么多级的武器比
TOP_TRADE, TOP_BOUND = 3, 3              # 每种用法各列几把：能交易的、不能交易的

ONE = ("单手", "主手")                    # 能拿在主手的单手武器
OFF = ("单手", "副手")
# 用法的打分方式：返回分数，0 或 None = 这把武器对这种用法没意义
def _phys(str_w, agi_w):
    return lambda d: d["dps"] + (d["str"] * str_w + d["agi"] * agi_w + d["ap"]) / 14.0 if not _caster_only(d) else 0


def _caster_only(d):
    return (d["sp"] or d["heal"]) and not (d["str"] or d["agi"] or d["ap"])


def _staff_only(d):
    return d["hand"] == "双手" and d["type"] != "法杖"          # 法系拿双手武器只拿法杖


def _spell(d):
    if _staff_only(d):
        return 0
    return d["sp"] + d["int"] * 0.4 + d["sta"] * 0.2 + d["spi"] * 0.2 if (d["sp"] or d["int"] >= 4) else 0


def _heal(d):
    if _staff_only(d):
        return 0
    return max(d["heal"], d["sp"]) + d["int"] * 0.6 + d["spi"] * 0.5 if (d["heal"] or d["sp"] or d["spi"] >= 4 or d["int"] >= 4) else 0


def _wand(d):
    return d["dps"] + d["sp"] * 0.5 + d["int"] * 0.3 + d["sta"] * 0.2 + d["spi"] * 0.2


def _stats(str_w, agi_w, sta_w):
    return lambda d: d["str"] * str_w + d["agi"] * agi_w + d["sta"] * sta_w + d["ap"] * 0.5


MELEE_2H, MELEE_1H = ("斧", "剑", "锤", "长柄武器"), ("斧", "剑", "锤", "匕首", "拳套")
GUNS = ("弓", "枪械", "弩")
# 职业 -> [(用法, 哪只手, 哪些武器类型, 打分, 分数叫什么)]。武器熟练度按经典旧世。
ROLES = {
    "战士": [("双手武器", ("双手",), MELEE_2H, _phys(2, 0.6), "等效秒伤"),
             ("单手武器", ONE, MELEE_1H, _phys(2, 0.6), "等效秒伤"),
             ("远程（只看属性）", ("远程", "投掷"), GUNS + ("投掷武器",), _stats(1, 0.6, 0.5), "属性分")],
    "圣骑士": [("双手武器（惩戒）", ("双手",), MELEE_2H, _phys(2, 0.4), "等效秒伤"),
               ("单手武器（防护）", ONE, ("斧", "剑", "锤"), _phys(2, 0.4), "等效秒伤"),
               ("治疗武器（神圣）", ONE + ("双手",), ("剑", "锤", "斧"), _heal, "治疗分")],
    "猎人": [("远程武器", ("远程",), GUNS, _phys(0, 2), "等效秒伤"),
             ("近战武器（只看属性）", ("双手",) + ONE, ("斧", "剑", "长柄武器", "法杖", "匕首", "拳套"), _stats(0.3, 1, 0.5), "属性分")],
    "盗贼": [("主手", ONE, ("剑", "锤", "拳套", "匕首"), _phys(1, 1.5), "等效秒伤"),
             ("副手", OFF, ("剑", "锤", "拳套", "匕首"), _phys(1, 1.5), "等效秒伤"),
             ("远程（只看属性）", ("远程", "投掷"), GUNS + ("投掷武器",), _stats(0.5, 1, 0.5), "属性分")],
    "牧师": [("法伤武器（暗影）", ONE + ("双手",), ("法杖", "锤", "匕首"), _spell, "法伤分"),
             ("治疗武器", ONE + ("双手",), ("法杖", "锤", "匕首"), _heal, "治疗分"),
             ("魔杖", ("远程",), ("魔杖",), _wand, "魔杖分")],
    "法师": [("法伤武器", ONE + ("双手",), ("法杖", "剑", "匕首"), _spell, "法伤分"),
             ("魔杖", ("远程",), ("魔杖",), _wand, "魔杖分")],
    "术士": [("法伤武器", ONE + ("双手",), ("法杖", "剑", "匕首"), _spell, "法伤分"),
             ("魔杖", ("远程",), ("魔杖",), _wand, "魔杖分")],
    "德鲁伊": [("野性（只看属性）", ONE + ("双手",), ("法杖", "锤", "匕首", "拳套"), _stats(2, 1.5, 0.5), "属性分"),
               ("法伤武器（平衡）", ONE + ("双手",), ("法杖", "锤", "匕首", "拳套"), _spell, "法伤分"),
               ("治疗武器（恢复）", ONE + ("双手",), ("法杖", "锤", "匕首", "拳套"), _heal, "治疗分")],
    "萨满": [("双手武器（增强）", ("双手",), ("斧", "锤"), _phys(2, 0.6), "等效秒伤"),
             ("单手武器（增强）", ONE, ("斧", "锤", "匕首", "拳套"), _phys(2, 0.6), "等效秒伤"),
             ("法伤武器（元素）", ONE + ("双手",), ("法杖", "锤", "匕首", "斧", "拳套"), _spell, "法伤分"),
             ("治疗武器（恢复）", ONE + ("双手",), ("法杖", "锤", "匕首", "斧", "拳套"), _heal, "治疗分")],
}
# 每种用法对应 GearInsight 里的哪个职业 / 天赋的权重，以及这种用法的性质（决定哪些武器根本不算）：
#   phys 物理输出（纯法系武器不算） / stat 只看属性 / spell 法伤 / heal 治疗（都要有法系属性，双手只认法杖） / wand 魔杖
SPEC = {"战士": [("arms", "phys"), ("fury", "phys"), ("arms", "stat")], "圣骑士": [("ret", "phys"), ("prot", "phys"), ("holy", "heal")], "猎人": [("all", "phys"), ("all", "stat")], "盗贼": [("all", "phys"), ("all", "phys"), ("all", "stat")], "牧师": [("shadow", "spell"), ("heal", "heal"), ("shadow", "wand")], "法师": [("all", "spell"), ("all", "wand")], "术士": [("all", "spell"), ("all", "wand")], "德鲁伊": [("cat", "stat"), ("balance", "spell"), ("resto", "heal")], "萨满": [("enh", "phys"), ("enh", "phys"), ("ele", "spell"), ("resto", "heal")]}
CLASS_EN = {"战士": "Warrior", "圣骑士": "Paladin", "猎人": "Hunter", "盗贼": "Rogue", "牧师": "Priest", "法师": "Mage", "术士": "Warlock", "德鲁伊": "Druid", "萨满": "Shaman"}
SCHOOL = {"暗影": "sd_shadow", "火焰": "sd_fire", "冰霜": "sd_frost", "奥术": "sd_arcane", "自然": "sd_nature", "神圣": "sd_holy"}
BIS_SLUG = {"warrior": "战士", "paladin": "圣骑士", "hunter": "猎人", "rogue": "盗贼", "priest": "牧师", "mage": "法师",
            "warlock": "术士", "druid": "德鲁伊", "shaman": "萨满"}
WEAPON_SLOTS = "two-hand|main-hand|off-hand|one-hand|ranged"


def parse_weights(text):
    """GearInsight 的 SpecGearData.lua -> {(职业英文名, 天赋): {属性: 权重}}。"""
    out = {}
    for line in text.splitlines():
        m = re.match(r"\s+(\w+) = \{\{k=", line)
        if not m:
            continue
        for k, w in re.findall(r'\{k="(\w+)",.*?w=\{([^}]*)\}\}', line):
            out[(m.group(1), k)] = {a: float(b) for a, b in re.findall(r"(\w+)=([\d.]+)", w)}
    return out


def weights(cfg):
    return parse_weights(_read(cfg, "GearInsight_Forever/SpecGearData.lua"))


def stat_line(d):
    """我们从提示文字里读到的面板 -> GearInsight 权重认的属性名。"""
    st = {k: d[k] for k in ("str", "agi", "sta", "int", "spi", "ap") if d[k]}
    if d["sp"] and d["sp"] == d["heal"]:
        st["sp"] = d["sp"]                                    # 伤害和治疗都加
    else:
        if d["sp"]:
            st[SCHOOL.get(d.get("sp_school", ""), "spdmg")] = d["sp"]
        if d["heal"]:
            st["heal"] = d["heal"]
    return st


def weighted(d, w, kind, off=False):
    """按 GearInsight 的算法打分；这种用法用不上这把武器时返回 0。"""
    casterish = d["sp"] or d["heal"] or d["int"] >= 4 or d["spi"] >= 4
    if kind in ("spell", "heal") and (not casterish or _staff_only(d)):
        return 0
    if kind == "phys" and _caster_only(d):
        return 0
    s = sum(w.get(k, 0) * v for k, v in stat_line(d).items())
    if kind == "wand":
        s += d["dps"]                                         # 我们自己补的：练级时魔杖秒伤是实打实的输出
    elif kind != "stat":
        s += w.get("dps_r" if d["hand"] == "远程" else "dps_m", 0) * d["dps"] * (0.5 if off else 1)
    return s


def _read(cfg, rel):
    try:
        return (Path(os.path.expanduser(cfg["addon"]["addons_dir"])) / rel).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""


def parse_dungeon_loot(loot_text, names_text=""):
    """副本掉落表 -> {物品ID: "副本 · 首领"}。"""
    names = dict(re.findall(r'id = "(\w+)",\s*name = "([^"]+)"', names_text))
    out, dung, boss = {}, "", ""
    for m in re.finditer(r'^\s{4}\["(\w+)"\] = \{|\{ "((?:[^"\\]|\\.)*)", "((?:[^"\\]|\\.)*)", "[^"]*", "[^"]*", \{|\{ (\d+), (?:nil|[\d.]+), (?:true|false) \}',
                         loot_text, re.M):
        if m.group(1):
            dung = names.get(m.group(1), m.group(1))
        elif m.group(2) is not None:
            boss = m.group(3) or m.group(2)
        elif m.group(4):
            out.setdefault(int(m.group(4)), f"{dung} · {boss}")
    return out


def parse_bis(text):
    """配装榜 -> (来源 {物品ID: 文字}, 点名 {(职业, 物品ID): "20 级配装榜首选"})。"""
    src, picks = {}, {}
    for m in re.finditer(r'\{item=(\d+),q=\d(?:,side="\w")?,src=\{([^}]*)\}', text):
        f = dict(re.findall(r'(\w+)="([^"]*)"', m.group(2)))
        s = f"{f['dung']} · {f.get('boss', '')}".rstrip(" ·") if f.get("dung") else f.get("note", "")
        if s:
            src.setdefault(int(m.group(1)), s)
    level, cls = None, None
    for m in re.finditer(r'\[(\d+)\] = \{\s*updated|slug = "(\w+)"|\["(?:' + WEAPON_SLOTS + r')"\]=\{((?:\{\d+,\d+(?:,"[^"]*")?\},?)+)\}', text):
        if m.group(1):
            level = int(m.group(1))
        elif m.group(2):
            cls = BIS_SLUG.get(m.group(2))
        elif m.group(3) and level and cls:
            for iid in re.findall(r"\{(\d+),", m.group(3)):
                picks.setdefault((cls, int(iid)), f"{level} 级配装榜首选")
    return src, picks


def sources(cfg):
    """{物品ID: 从哪来}，以及配装榜点名。几个数据文件都读不到时返回空表（那就只是不显示来源）。"""
    src, picks = parse_bis(_read(cfg, "DungeonsForeverGear/Core/Data/Data_BIS.lua"))
    out = dict(src)
    for iid, q in re.findall(r"\[(\d+)\]=(\d+)", _read(cfg, "DungeonsForeverGear/Core/Data/Data_GearQuestReward.lua")):
        out.setdefault(int(iid), "任务奖励")
    for iid, name in re.findall(r'\[(\d+)\]=\{\{\d+,\d+,\d+,[\d.]+,[\d.]+,"([^"]*)"', _read(cfg, "DungeonsForeverGear/Core/Data/Data_GearRareSpawns.lua")):
        out[int(iid)] = "稀有怪：" + name
    for iid, side, name in re.findall(r'\[(\d+)\] = \{\{ \d+, \d+, "(\w*)", "[^"]*", "([^"]*)"', _read(cfg, "DungeonsForeverGear/Core/Data/Data_GearVendors.lua")):
        out[int(iid)] = "商人：" + name + ({"a": "（联盟）", "h": "（部落）"}.get(side, ""))
    out.update(parse_dungeon_loot(_read(cfg, "DungeonsForever/Core/Data/Data_DungeonLoot.lua"), _read(cfg, "DungeonsForever/Core/Data/Data_Dungeons.lua")))
    return out, picks


def _txt(d):
    stats = " ".join(f"+{d[k]}{cn}" for cn, k in blue.STAT_CN.items() if d[k]) + (f" 法伤{d['sp']}" if d["sp"] else "") + \
        (f" 治疗{d['heal']}" if d["heal"] and d["heal"] != d["sp"] else "") + (f" 攻强{d['ap']}" if d["ap"] else "")
    return f"{d['hand']}{d['type']} {d['req']}级 秒伤{d['dps']:.1f} 速度{d['speed']:.1f}" + (" " + stats.strip() if stats.strip() else "") + (" 有特效" if d["proc"] else "")


def weapons(tips, gdb):
    """提示文字 -> 蓝色武器的面板列表，带上能不能交易。"""
    out = []
    for iid, text in tips.items():
        g, d = gdb.get(iid), blue.parse_tip(text)
        if not d or not g or g["q"] not in (3, 4):                     # 蓝武和紫武放一起比
            continue
        d["id"], d["req"] = iid, d["req"] or g["req"]
        d["bop"] = "拾取后绑定" in text
        out.append(d)
    return out


def build(tips, gdb, src=None, picks=None, skip_side="", wts=None):
    """[{cls, bands: [{band, roles: [{role, unit, items: [{id, name, bop, score, txt, src, pick}]}]}]}]。"""
    src, picks, ws = src or {}, picks or {}, weapons(tips, gdb)
    out = []
    for cls, roles in ROLES.items():
        bands = []
        for lo, hi, label in BANDS:
            rs = []
            for n, (role, hands, types, score, unit) in enumerate(roles):
                spec, kind = SPEC[cls][n]
                w = (wts or {}).get((CLASS_EN[cls], spec))
                if w:                                                # 有 GearInsight 的权重就用它的
                    score, unit = (lambda d, w=w, kind=kind, off=(role == "副手"): weighted(d, w, kind, off)), "天赋权重分"
                cand = []
                for d in ws:
                    if not (lo <= d["req"] <= hi) or d["hand"] not in hands or d["type"] not in types:
                        continue
                    if d["klass"] and cls not in d["klass"]:
                        continue
                    if skip_side and src.get(d["id"], "").endswith(skip_side):      # 对面阵营的商人才卖的：我们这边的人拿不到
                        continue
                    s = score(d) or 0
                    if s > 0:
                        cand.append((s, d))
                cand.sort(key=lambda x: -x[0])
                keep = [x for x in cand if not x[1]["bop"]][:TOP_TRADE] + [x for x in cand if x[1]["bop"]][:TOP_BOUND]
                keep.sort(key=lambda x: -x[0])
                if keep:
                    rs.append({"role": role, "unit": unit, "items": [
                        {"id": d["id"], "name": d["name"], "bop": d["bop"], "score": round(s, 1), "txt": _txt(d),
                         "src": src.get(d["id"], ""), "pick": picks.get((cls, d["id"]), "")} for s, d in keep]})
            if rs:
                bands.append({"band": label, "lo": lo, "hi": hi, "roles": rs})
        out.append({"cls": cls, "bands": bands})
    return out


# 替代品要看价（玩家 2026-12-06："不只需要看有无替代，还要看替代品价格"）。两把武器都有平时价时：
#   比它强、但平时价是它 1.5 倍以上的：买它的人本来就不会去买那把，不算压着它；
#   只比它弱一点（不低于它的 95%）、平时价却不到它六成的：便宜的平替，算排在它前面。
# 没有平时价的（没人挂过）照旧只按面板比。
PRICE_FAR, PRICE_CHEAP, NEAR = 1.5, 0.6, 0.95


def rivals(cand, sc, d, prices):
    """能交易的对手分三种：(真排在前面的, 强但贵得多不算数的, 便宜的平替)。后两种是 [(物品, 平时价)]。"""
    p = (prices or {}).get(d["id"])
    ahead, pricey, cheap = [], [], []
    for s2, d2 in cand:
        if d2["bop"] or d2 is d:
            continue
        p2 = (prices or {}).get(d2["id"])
        if s2 > sc:
            if p and p2 and p2 > p * PRICE_FAR:
                pricey.append((d2, p2))
            else:
                ahead.append(d2)
        elif p and p2 and s2 >= sc * NEAR and p2 <= p * PRICE_CHEAP:
            cheap.append((d2, p2))
    return ahead, pricey, cheap


def rival_txt(pricey, cheap, p):
    g = lambda v: f"{v / 10000:.1f} 金"
    t = ""
    if pricey:
        t += f"；有 {len(pricey)} 件更强但贵得多的不算对手（如{pricey[0][0]['name']} {g(pricey[0][1])}，它 {g(p)}）"
    if cheap:
        t += f"；有 {len(cheap)} 件差不多强却便宜得多的平替（如{cheap[0][0]['name']} {g(cheap[0][1])}，它 {g(p)}）"
    return t


def demand(tips, gdb, src=None, picks=None, skip_side="", wts=None, prices=None):
    """能交易的蓝武的需求指数：{物品ID: {need 0-3, who, why}}，和 blue.classify 的输出同一个格式（进货档位靠它定）。

    看的是"它刚能用的那个等级上，同一种用法里它排第几，有没有不花钱就能拿到的更好的"
    （和需要等级不高于它、低不超过 5 级的比：26 级的人用不了 29 级的武器，不能拿整个 20 级段一起比）：
      先给每个"职业 + 用法"打位置分：
        3 = 它是能买到的里最好的，而且副本 / 任务 / 商人给的没有比它强的；或者被配装榜点名
        2 = 能买到的里排前两名，分数不低于最好那把（含不能交易的）的 95%；或者能买到的里最好、但有不能交易的更强
        1 = 能买到的里排前三，分数不低于最好那把的 90%
      需求指数 = 最高的位置分；但只有一个职业给到这个分的降一星（想要的人少），两个以上职业都这么看才保留。
      小号毕业名单上的再加一星。
    "只看属性"的用法（战士 / 盗贼的远程、猎人的近战）最多算 2 星：那是顺手带的属性件，没人专门为它花大钱。
    """
    src, picks, ws = src or {}, picks or {}, weapons(tips, gdb)
    notes = {}                                              # 物品 -> [(星, 职业, 用法, 说明)]
    for cls, roles in ROLES.items():
        for n, (role, hands, types, score, unit) in enumerate(roles):
            spec, kind = SPEC[cls][n]
            w = (wts or {}).get((CLASS_EN[cls], spec))
            if w:
                score = (lambda d, w=w, kind=kind, off=(role == "副手"): weighted(d, w, kind, off))
            pool = []
            for d in ws:
                if d["hand"] not in hands or d["type"] not in types or (d["klass"] and cls not in d["klass"]):
                    continue
                if skip_side and src.get(d["id"], "").endswith(skip_side):
                    continue
                sc = score(d) or 0
                if sc > 0:
                    pool.append((sc, d))
            for sc, d in pool:
                if d["bop"]:
                    continue
                # 和谁比：这把武器刚能用的那个等级上，玩家手里可能拿着的——需要等级不高于它、也不比它低超过 WINDOW 级的
                cand = sorted(((s2, d2) for s2, d2 in pool if d["req"] - WINDOW <= d2["req"] <= d["req"]), key=lambda x: -x[0])
                ahead, pricey, cheap = rivals(cand, sc, d, prices)
                far = {id(x) for x, _ in pricey}
                best = max(s2 for s2, d2 in cand if id(d2) not in far)
                rank = 1 + len(ahead) + len(cheap)
                better = [b for bs, b in cand if b["bop"] and bs > sc * 1.02]
                ratio = sc / best
                star = 3 if rank == 1 and not better else (2 if (rank <= 2 and ratio >= 0.95) or rank == 1 else (1 if rank <= 3 and ratio >= 0.90 else 0))
                if kind == "stat":
                    star = min(star, 2)
                pick = picks.get((cls, d["id"]))
                if pick:
                    star = 3
                if star:
                    txt = f"{role}：{d['req']} 级时能买到的里排第 {rank}，是这时最好那把的 {ratio * 100:.0f}%"
                    txt += (f"；有 {len(better)} 把不能交易的更强（如{better[0]['name']}" + (f"，{src[better[0]['id']]}" if src.get(better[0]["id"]) else "") + "）") if better else "；副本 / 任务里没有比它强的"
                    txt += rival_txt(pricey, cheap, (prices or {}).get(d["id"]))
                    notes.setdefault(d["id"], []).append((star, cls, role, txt + (f"；{pick}" if pick else "")))
    out = {}
    byid = {d["id"]: d for d in ws}
    for iid, ns in notes.items():
        ns.sort(key=lambda x: -x[0])
        d, need = byid[iid], ns[0][0]
        top = [x for x in ns if x[0] == need]
        # 几乎每把蓝武都是"某个职业在某一级的最好选择"，光看这个分不出高低（六成都是 3 星）。
        # 所以再看广度：只有一个职业这么看的降一星；两个以上职业都把它排在这个位置的才保留。
        if len({x[1] for x in top}) < 2:
            need = max(1, need - 1)
        who = "/".join(dict.fromkeys(x[1] for x in top)) + top[0][2].split("（")[0]
        why = [_txt(d)] + [f"{'★' * st} {cls}{txt}" for st, cls, role, txt in ns[:6]]
        if iid in blue.TWINK:
            need = min(3, need + 1)
            who += " · " + blue.TWINK[iid].split(" ")[0] + "小号"
            why.append(f"小号毕业名单：{blue.TWINK[iid]}（网上的攻略里点名，买家是大号带的，不在乎价）")
        out[iid] = dict(need=need, who=who, why="\n".join(why), wide=len({x[1] for x in ns if x[0] >= 2}))
    for d in ws:                                            # 没有任何职业排得上号的：0 星，也写明白
        if not d["bop"] and d["id"] not in out:
            tw = blue.TWINK.get(d["id"])
            out[d["id"]] = dict(need=1 if tw else 0, who=(tw.split(" ")[0] + "小号") if tw else "没人专门要", wide=0,
                                why=_txt(d) + "\n☆ 它刚能用的那个等级上，每种用法都有三把以上能买到的比它强，或者差最好的那把一成以上"
                                + (f"\n小号毕业名单：{tw}" if tw else ""))
    return out


def report(guide, prices=None, only=None):
    """文字版。prices：{物品ID: 现价（铜）}。only：只看某个职业。"""
    prices, lines = prices or {}, []
    for c in guide:
        if only and only not in c["cls"]:
            continue
        lines.append(f"\n━━ {c['cls']} ━━")
        for b in c["bands"]:
            lines.append(f"  {b['band']}（需要等级 {b['lo']}-{b['hi']}）")
            for r in b["roles"]:
                lines.append(f"    {r['role']}（按{r['unit']}排）")
                for it in r["items"]:
                    p = prices.get(it["id"])
                    how = "不可交易" if it["bop"] else (f"{p / 10000:.2f}金" if p else "拍卖行没货 / 没行情")
                    lines.append(f"      {it['score']:>5}  {it['name']:<10} {how:<12} {it['txt']}"
                                 + (f" · {it['src']}" if it["src"] else (" · 来源没记录" if it["bop"] else ""))
                                 + (f" · {it['pick']}" if it["pick"] else ""))
    return "\n".join(lines) if lines else "还没有蓝色武器的面板数据（游戏里打开过插件、/reload 存盘之后才有）。"
