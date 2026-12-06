"""蓝色防具的需求指数：和蓝武同一个思路（见 blueguide.demand），只是"用法"换成"部位"。

面板来自游戏里读到的提示文字（插件存在 SavedVariables 的 blueTips）。对每个"职业天赋 + 部位"：
把这个天赋穿得上的蓝色防具按 GearInsight 的天赋权重打分，看这件在它刚能穿的那个等级上排第几、
副本 / 任务里有没有不花钱就能拿到的更好的。只在蓝色防具之间比——绿色防具大多是随机后缀，面板不固定，读不了。
饰品的"使用"效果、圣物不算分（读不出数值），所以它们基本没有指数，也就不会被自动扫。
"""
import re

from . import blue, blueguide

SLOTS = ("头部", "颈部", "肩部", "背部", "胸部", "手腕", "手部", "腰部", "腿部", "脚", "手指", "饰品", "副手物品", "副手")
TYPES = ("布甲", "皮甲", "锁甲", "板甲", "盾牌")
CLASS_CN = {v: k for k, v in blueguide.CLASS_EN.items()}
SPEC_CN = {"arms": "武器", "fury": "狂暴", "tank": "防护", "ret": "惩戒", "prot": "防护", "holy": "神圣", "all": "", "shadow": "暗影", "heal": "治疗",
           "enh": "增强", "ele": "元素", "resto": "恢复", "cat": "猫", "bear": "熊", "balance": "平衡"}
CASTER = {("Paladin", "holy"), ("Priest", "shadow"), ("Priest", "heal"), ("Shaman", "ele"), ("Shaman", "resto"), ("Mage", "all"),
          ("Warlock", "all"), ("Druid", "balance"), ("Druid", "resto")}
SHIELD = {("Warrior", "tank"), ("Paladin", "prot"), ("Paladin", "holy"), ("Shaman", "ele"), ("Shaman", "resto")}
# 各职业能穿到哪一档：(40 级前, 40 级起)。布 1 皮 2 锁 3 板 4
WEAR = {"Warrior": (3, 4), "Paladin": (3, 4), "Hunter": (2, 3), "Shaman": (2, 3), "Rogue": (2, 2), "Druid": (2, 2),
        "Priest": (1, 1), "Mage": (1, 1), "Warlock": (1, 1)}
RANK = {"布甲": 1, "皮甲": 2, "锁甲": 3, "板甲": 4}
WINDOW = blueguide.WINDOW


def parse_tip(text):
    """提示文字 -> 面板字典；不是防具（有武器伤害行，或认不出部位）返回 None。"""
    if re.search(r"\d+ - \d+\s*\S*?伤害 ~ 速度", text):
        return None
    parts = text.split(" // ")
    slot, typ = "", ""
    for p in parts[1:6]:
        a, _, b = p.partition(" ~ ")
        if a in SLOTS and (not b or b in TYPES):
            slot, typ = a, b
            break
    if not slot:
        return None
    if slot == "副手":
        slot = "盾牌" if typ == "盾牌" else "副手物品"
    d = dict(name=parts[0], slot=slot, type=typ, bop="拾取后绑定" in text, req=0, klass="", armor=0, sp=0, heal=0, ap=0, sp_school="",
             defense=0, mp5=0, crit=0.0, hit=0.0, block=0.0, dodge=0.0, blockv=0, str=0, agi=0, sta=0, int=0, spi=0)
    for p in parts[1:]:
        mm = re.match(r"\+?(\d+)点?护甲$", p)
        if mm:
            d["armor"] += int(mm.group(1))
        mm = re.match(r"\+(\d+) (力量|敏捷|耐力|智力|精神)$", p)
        if mm:
            d[blue.STAT_CN[mm.group(2)]] = int(mm.group(1))
        mm = re.match(r"需要等级 (\d+)", p)
        if mm:
            d["req"] = int(mm.group(1))
        mm = re.match(r"职业：(.+)", p)
        if mm:
            d["klass"] = mm.group(1)
        if not p.startswith("装备："):
            continue
        nums = [int(x) for x in re.findall(r"(\d+)点", p)]
        if re.search(r"\+(\d+) 攻击强度", p):
            d["ap"] += int(re.search(r"\+(\d+) 攻击强度", p).group(1))
        elif "治疗效果提高最多" in p and "伤害提高最多" in p and len(nums) >= 2:      # 治疗 N，伤害 M
            d["heal"], d["sp"] = max(d["heal"], nums[0]), max(d["sp"], nums[1])
        elif "伤害和治疗效果" in p and nums:
            d["sp"], d["heal"] = max(d["sp"], nums[0]), max(d["heal"], nums[0])
        elif "的治疗效果提高" in p and nums:
            d["heal"] = max(d["heal"], nums[0])
        elif re.search(r"使(\S+?)法术和效果所造成的伤害提高最多", p) and nums:          # 单系法伤
            d["sp"], d["sp_school"] = max(d["sp"], nums[0]), re.search(r"使(\S+?)法术", p).group(1)
        elif re.match(r"装备：使法术和魔法效果所造成的伤害提高最多", p) and nums:
            d["sp"] = max(d["sp"], nums[0])
        elif re.match(r"装备：防御提高(\d+)", p):
            d["defense"] += int(re.match(r"装备：防御提高(\d+)", p).group(1))
        elif re.search(r"每5秒恢复(\d+)法力值", p):
            d["mp5"] += int(re.search(r"每5秒恢复(\d+)法力值", p).group(1))
        elif re.search(r"造成爆击的几率提高([\d.]+)%", p):
            d["crit"] += float(re.search(r"造成爆击的几率提高([\d.]+)%", p).group(1))
        elif re.search(r"击中目标的几率提高([\d.]+)%", p):
            d["hit"] += float(re.search(r"击中目标的几率提高([\d.]+)%", p).group(1))
        elif re.search(r"格挡攻击的几率提高([\d.]+)%", p):
            d["block"] += float(re.search(r"格挡攻击的几率提高([\d.]+)%", p).group(1))
        elif re.search(r"躲闪攻击的几率提高([\d.]+)%", p):
            d["dodge"] += float(re.search(r"躲闪攻击的几率提高([\d.]+)%", p).group(1))
        elif re.search(r"盾牌格挡值提高(\d+)", p):
            d["blockv"] += int(re.search(r"盾牌格挡值提高(\d+)", p).group(1))
    return d


def stat_line(d):
    """面板 -> GearInsight 权重认的属性名。"""
    st = {k: d[k] for k in ("str", "agi", "sta", "int", "spi", "ap", "armor", "mp5", "crit", "hit", "block", "dodge", "blockv") if d[k]}
    if d["defense"]:
        st["def"] = d["defense"]
    if d["sp"] and d["sp"] == d["heal"]:
        st["sp"] = d["sp"]
    else:
        if d["sp"]:
            st[blueguide.SCHOOL.get(d["sp_school"], "spdmg")] = d["sp"]
        if d["heal"]:
            st["heal"] = d["heal"]
    return st


def wearable(d, cls_en, spec):
    """这个天赋穿不穿得上 / 用不用得上这件。"""
    if d["klass"] and CLASS_CN[cls_en] not in d["klass"]:
        return False
    if d["slot"] == "盾牌":
        return (cls_en, spec) in SHIELD
    if d["slot"] == "副手物品":
        return (cls_en, spec) in CASTER
    if d["slot"] == "饰品":
        return True
    if d["type"] in RANK:
        return RANK[d["type"]] <= WEAR[cls_en][1 if d["req"] >= 40 else 0]
    return True                                           # 项链、戒指、披风：谁都能戴


def score(d, w):
    """按天赋权重打分。法系天赋的护甲不算分；物理 / 坦克的护甲按权重算（权重里有 armor 才算）。"""
    return sum(w.get(k, 0) * v for k, v in stat_line(d).items())


def _txt(d):
    names = (("str", "力量"), ("agi", "敏捷"), ("sta", "耐力"), ("int", "智力"), ("spi", "精神"))
    s = " ".join(f"+{d[k]}{cn}" for k, cn in names if d[k])
    s += (f" {d['sp_school']}法伤{d['sp']}" if d["sp"] else "") + (f" 治疗{d['heal']}" if d["heal"] and d["heal"] != d["sp"] else "")
    s += (f" 攻强{d['ap']}" if d["ap"] else "") + (f" 防御{d['defense']}" if d["defense"] else "") + (f" 5秒回蓝{d['mp5']}" if d["mp5"] else "")
    s += (f" 爆击{d['crit']:g}%" if d["crit"] else "") + (f" 命中{d['hit']:g}%" if d["hit"] else "")
    return f"{d['slot']}{'' if d['type'] == d['slot'] else d['type']} {d['req']}级" + (f" 护甲{d['armor']}" if d["armor"] else "") + (" " + s.strip() if s.strip() else "")


def armors(tips, gdb):
    out = []
    for iid, text in tips.items():
        g = gdb.get(iid)
        if not g or g["q"] not in (3, 4) or g["cls"] != 4:                 # 蓝甲和紫甲放一起比
            continue
        d = parse_tip(text)
        if not d:
            continue
        d["id"], d["req"] = iid, d["req"] or g["req"]
        out.append(d)
    return out


def demand(tips, gdb, src=None, skip_side="", wts=None, prices=None):
    """能交易的蓝色防具的需求指数：{物品ID: {need 0-3, who, why, wide}}，格式和 blueguide.demand 一样（进货档位靠它定）。

    位置分和蓝武同一套：
      3 = 这个天赋在这个部位能买到的里最好，而且副本 / 任务给的没有比它强的
      2 = 能买到的里排前两名、不低于最好那件的 95%；或者能买到的里最好、有不能交易的更强但差不到两成
      1 = 能买到的里排前三、不低于最好那件的 90%
    需求指数 = 最高的位置分；只有一个职业给到这个分的降一星。
    """
    src, ws = src or {}, armors(tips, gdb)
    notes = {}
    for (cls_en, spec), w in (wts or {}).items():
        cls = CLASS_CN.get(cls_en)
        if not cls:
            continue
        pools = {}
        for d in ws:
            if not wearable(d, cls_en, spec):
                continue
            if skip_side and src.get(d["id"], "").endswith(skip_side):
                continue
            if d["bop"] and "只有制作者" in src.get(d["id"], ""):      # 专业自制自用的：别人拿不到，不算"不花钱就有更好的"
                continue
            sc = score(d, w) if (cls_en, spec) not in CASTER else sum(w.get(k, 0) * v for k, v in stat_line(d).items() if k != "armor")
            if sc > 0:
                pools.setdefault(d["slot"], []).append((sc, d))
        for slot, pool in pools.items():
            for sc, d in pool:
                if d["bop"]:
                    continue
                cand = sorted(((s2, d2) for s2, d2 in pool if d["req"] - WINDOW <= d2["req"] <= d["req"]), key=lambda x: -x[0])
                ahead, pricey, cheap = blueguide.rivals(cand, sc, d, prices)      # 替代品要看价，规矩和蓝武同一套
                far = {id(x) for x, _ in pricey}
                best = max(s2 for s2, d2 in cand if id(d2) not in far)
                rank = 1 + len(ahead) + len(cheap)
                better = [b for bs, b in cand if b["bop"] and bs > sc * 1.02]
                ratio = sc / best
                # 和蓝武不同的一处：防具每个部位能买到的少，"能买到的里第一"可能只有副本那件的一两成——所以第一名也要够到八成才给两星
                star = 3 if rank == 1 and not better else (2 if (rank <= 2 and ratio >= 0.95) or (rank == 1 and ratio >= 0.80) else (1 if rank <= 3 and ratio >= 0.90 else 0))
                if star:
                    txt = f"{SPEC_CN.get(spec, spec)}：{d['req']} 级时这个部位能买到的里排第 {rank}，是这时最好那件的 {ratio * 100:.0f}%"
                    txt += (f"；有 {len(better)} 件不能交易的更强（如{better[0]['name']}" + (f"，{src[better[0]['id']]}" if src.get(better[0]["id"]) else "") + "）") if better else "；副本 / 任务里没有比它强的"
                    txt += blueguide.rival_txt(pricey, cheap, (prices or {}).get(d["id"]))
                    notes.setdefault(d["id"], []).append((star, cls, spec, txt))
    out = {}
    byid = {d["id"]: d for d in ws}
    for iid, ns in notes.items():
        ns.sort(key=lambda x: -x[0])
        d, need = byid[iid], ns[0][0]
        top = [x for x in ns if x[0] == need]
        if len({x[1] for x in top}) < 2:                  # 只有一个职业这么看：想要的人少，降一星
            need = max(1, need - 1)
        who = "/".join(dict.fromkeys(x[1] for x in top)) + d["slot"]
        out[iid] = dict(need=need, who=who, wide=len({x[1] for x in ns if x[0] >= 2}),
                        why="\n".join([_txt(d)] + [f"{'★' * st} {cls}{txt}" for st, cls, _, txt in ns[:6]]))
    for d in ws:
        if not d["bop"] and d["id"] not in out:
            out[d["id"]] = dict(need=0, who="没人专门要", wide=0,
                                why=_txt(d) + "\n☆ 它刚能穿的那个等级上，每个天赋在这个部位都有三件以上能买到的比它强，或者差最好的那件一成以上（饰品的使用效果不算分）")
    return out
