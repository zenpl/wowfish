"""绿装规则里"谁想要什么属性"这一层，换成按天赋的属性权重（本机 GearInsight_Forever 插件的 SpecGearData.lua）。

原来是 7 个粗角色（法师 / 术士 / 牧师 / 近战 / 圣骑 / 德鲁伊 / 法系德），权重是我们按常识定的。
拿我们自己的成交核对过（2026-11-16，48 类货各挂过 10 次以上）：原来的价值和"实际好不好卖"基本不相关（秩相关 -0.1），
换成 19 个天赋各自的权重之后，"有几个天赋想要它"和实际好不好卖的秩相关是 +0.4（皮甲 +0.8）。
也就是说：想要的人多不多，比"对最想要的那个人有多合适"更说明问题。

做法：不改算法（属性预算、需求指数、替代品……都在 gear.py 里原样跑），只把规则里的 roles / wearers 两张表换掉：
  每个天赋一个角色，权重 = 插件的权重 ÷ 该天赋最看重的那项主属性的权重（最高 1.0）；
  攻强翻倍——后缀给攻强是按"1 点属性预算 = 2 点攻强"给的，插件的权重是每 1 点攻强的；
  谁穿什么：40 级前猎人、萨满穿皮甲，战士、圣骑穿锁甲（和原规则一致）；武器沿用原规则里验证过的人群，只是拆细到天赋。
哪些后缀算"热门"（才会进候选、才当参照价）不变，仍按原规则；新权重管的是热门后缀之间的先后和"想要的人多不多"。
没装那个插件时原规则不动。config.toml 里 [gear_rule] spec_weights = false 可以关掉。
"""
import copy

from . import blueguide, gear

CN = {"Warrior": "战士", "Paladin": "圣骑", "Hunter": "猎人", "Rogue": "盗贼", "Priest": "牧师", "Mage": "法师", "Warlock": "术士",
      "Druid": "德鲁伊", "Shaman": "萨满"}
SPEC_CN = {"arms": "武器战", "fury": "狂暴战", "tank": "防战", "ret": "惩戒骑", "prot": "防骑", "holy": "奶骑", "enh": "增强萨", "ele": "元素萨",
           "resto": "恢复", "shadow": "暗牧", "heal": "奶牧", "cat": "猫德", "bear": "熊德", "balance": "鸟德"}
# 规则里的属性名 -> 插件权重表里的属性名
STAT = {"sp_frost": "sd_frost", "sp_fire": "sd_fire", "sp_arcane": "sd_arcane", "sp_shadow": "sd_shadow", "sp_nature": "sd_nature", "sp_holy": "sd_holy"}
PRIMARY = ("str", "agi", "int", "sp", "heal", "spdmg")
AP_PER_POINT = 2
STAR_SHIFT = 0
ARMOR = {"cloth": ["Mage", "Warlock", "Priest"], "leather": ["Rogue", "Hunter", "Shaman", "Druid"], "mail": ["Warrior", "Paladin"]}
# 原规则的粗角色 -> 天赋（武器沿用原规则验证过的人群）
OLD = {"melee": ["Rogue.all", "Hunter.all", "Shaman.enh"], "paladin": ["Paladin.ret", "Warrior.arms"], "druid": ["Druid.cat"],
       "druid_caster": ["Druid.balance", "Druid.resto"], "mage": ["Mage.all"], "warlock": ["Warlock.all"], "priest": ["Priest.shadow", "Priest.heal"]}
NO_ROGUE = ("weapon_2h", "weapon_axe1h", "weapon_mace2h", "weapon_staff")        # 盗贼用不了的武器


def key_of(cls, spec):
    return f"{cls.lower()}_{spec}"


def name_of(cls, spec, short=False):
    if spec == "all":
        return CN[cls]
    if spec == "resto":
        return ("奶德" if cls == "Druid" else "奶萨")
    return SPEC_CN.get(spec, CN[cls] + spec)


def role_table(w):
    """一个天赋的权重 -> 规则里的角色权重表 {属性: 0~1}。"""
    top = max((w.get(k, 0) for k in PRIMARY), default=0) or 1.0
    out = {}
    for st in ("str", "agi", "int", "sta", "spi", "sp", "heal", "def", "mp5", "ap", *STAT):
        v = w.get(STAT.get(st, st), 0) * (AP_PER_POINT if st == "ap" else 1) / top
        if v >= 0.1:
            out[st] = round(min(1.0, v), 2)
    return out


def apply(rule, weights):
    """返回换好 roles / wearers 的新规则；weights 为空或规则里关掉了就原样返回。"""
    if not weights or not rule or rule.get("spec_weights") is False:
        return rule
    r = copy.deepcopy(rule)
    r["roles"], names = {}, {}
    for (cls, spec), w in weights.items():
        if cls in CN:
            r["roles"][key_of(cls, spec)] = role_table(w)
            names[f"{cls}.{spec}"] = key_of(cls, spec)
            gear.ROLE_NAME[key_of(cls, spec)] = gear.ROLE_SHORT[key_of(cls, spec)] = name_of(cls, spec)
    by_cls = {}
    for full, k in names.items():
        by_cls.setdefault(full.split(".")[0], []).append(k)
    wear = {}
    for key, old in (rule.get("wearers") or {}).items():
        if key in ARMOR:
            wear[key] = [k for c in ARMOR[key] for k in by_cls.get(c, [])]
        elif key == "jewelry_cloak":
            wear[key] = list(names.values())
        else:
            ks = [names[f] for o in old for f in OLD.get(o, []) if f in names]
            wear[key] = [k for k in dict.fromkeys(ks) if not (key in NO_ROGUE and k == "rogue_all")]
    r["wearers"] = wear
    # 哪些后缀算"热门"仍然以原规则为准：19 个天赋里总有人要耐力、精神，全放进来的话"耐力之"这类也成了热门，
    # 它们会被当成参照价，把真正热门的货的目标价拉低。新权重只用来在原来的热门后缀里排先后、数想要的人有多少。
    # 星级门槛：在我们实际买卖的那 48 类货上，新算法的分数平均高出 7.8 分（按挂单次数加权），
    # 门槛抬 8 分才和原来一样严。玩家 2026-11-16 定的：绿装利润高，多买一些没问题——所以默认不抬（spec_star_shift = 0），
    # 等于比原来松一档。想收回去在 config.toml 的 [gear_rule] 里写 spec_star_shift = 8。
    shift = rule.get("spec_star_shift", STAR_SHIFT)
    r["stars_2"], r["stars_3"] = rule.get("stars_2", 55) + shift, rule.get("stars_3", 85) + shift
    r["hot_gate"] = {key: sorted(lab for lab in (rule.get("suffix_stats") or {})
                                 if gear.suffix_value(rule, key, lab)[0] >= rule.get("hot_min_value", 0.5))
                     for key in (rule.get("wearers") or {})}
    r["no_main_penalty"] = 1.0          # 权重本身已经分出了主次，不再对"没有主属性"的后缀另外减半
    # 想要的人多的加分：角色从 7 个变成 19 个，同样的"每多一个人加几分"会让大多数货都顶到上限，分不出高低，所以减半
    r["multi_role_bonus"] = rule.get("spec_multi_role_bonus", rule.get("multi_role_bonus", 10) / 2)
    # 有成交验证的组合：原来写的是粗角色，展开成对应的天赋
    conf = []
    for c in rule.get("confirmed") or []:
        key, _, old = c.partition(":")
        conf += [f"{key}:{names[f]}" for f in OLD.get(old, []) if f in names] if old else [c]
    r["confirmed"] = conf
    r["spec_source"] = "GearInsight_Forever"
    return r


def load(cfg, rule):
    """读本机插件的权重并套到规则上。"""
    try:
        return apply(rule, blueguide.weights(cfg))
    except Exception:
        return rule
