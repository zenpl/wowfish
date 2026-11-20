"""拿我们自己的成交反过来校准选品和定价。

流水（game_ledger）里每一件货都有完整的经历：多少钱买的、当时模型估的目标价、挂过几次、每次挂多少、
多久卖掉或者流拍。这里把它还原成一件件货的"经历"，再按（装备类型, 后缀）汇总成实测的指数。
"""
import re
import time
from collections import defaultdict
from statistics import median

from . import gear, ledger

BAD = (1794620000, 1794642000)        # 2026-11-13 晚上定价出错、贱卖的那一段：这段挂的单不算正常成交
CUT = 0.05


def units(db):
    """把流水配成一件件货。返回 [dict]：
    name,item_id,cost,target(买入时模型的目标价),bought,posts=[{t,p,dep,end,out}],sold(价),sold_at,state(sold/open/held/unknown)"""
    db.executescript(ledger.SCHEMA)
    tgt = defaultdict(list)                                   # 自动买入日志里的目标价：按名字、时间排
    for t, name, price, extra in db.execute("SELECT t,name,amount,extra FROM game_ledger WHERE book='trade' AND kind='BUY' ORDER BY idx"):
        if (extra or "").isdigit():
            tgt[name].append((t, price, int(extra)))
    stock, live, unk, last_sold, out = defaultdict(list), defaultdict(list), defaultdict(list), defaultdict(list), []

    def back(u, t, how):                                      # 这一次没卖掉，货回到手里
        p = u["posts"][-1]
        if how == "expired":                                  # 到期回来的：这一段在架上挂满了它那一档的时长（按上架时记的档位算，不按发现的时间）
            p["shelf"] = p.get("shelf", 0) + p.get("durh", 8) * 3600
        if how == "expired" and p["shelf"] < FULL_SHELF:      # 挂 2 小时流拍的：还没挂满一个"8 小时窗口"，等它重新挂上接着算
            how = "short"
        p.update(end=t, out=how)
        u["state"] = "held"
        stock[u["name"]].insert(0, u)

    for t, kind, iid, qty, amt, name, extra in db.execute(
            "SELECT t,kind,item_id,qty,amount,name,extra FROM game_ledger WHERE book='ledger' ORDER BY idx"):
        if kind == "BUY":
            for _ in range(max(1, qty)):
                cost = amt / max(1, qty)
                hit = next((x for x in tgt[name] if abs(x[0] - t) <= 30 and abs(x[1] - cost) < 1), None)
                if hit:
                    tgt[name].remove(hit)
                u = dict(name=name, item_id=iid, cost=cost, target=hit[2] if hit else None, bought=t, posts=[], state="held", ab=bool(hit))
                stock[name].append(u)
                out.append(u)
        elif kind == "POST":
            u = stock[name].pop(0) if stock[name] else None
            if u is None:                                     # 不是这套系统买的（打到的、以前的存货）：也算一件，成本未知
                u = dict(name=name, item_id=iid, cost=None, target=None, bought=None, posts=[], state="held", ab=False)
                out.append(u)
            if not u["item_id"]:
                u["item_id"] = iid
            m = re.search(r"dep=(\d+)", extra or "")
            dep, prev = int(m.group(1)) if m else 0, u["posts"][-1] if u["posts"] else None
            md = re.search(r"dur=(\d+)", extra or "")
            durh = DUR_HOURS.get(int(md.group(1)), 8) if md else 8
            if prev and prev["out"] == "short":               # 接着上一段没挂满的：并成同一次挂单（价按最新的；前几段的押金已经赔掉，记在 lost）
                prev.update(p=amt / max(1, qty), lost=prev.get("lost", 0) + prev["dep"], dep=dep, end=None, out="open", durh=durh)
            else:
                u["posts"].append(dict(t=t, p=amt / max(1, qty), dep=dep, end=None, out="open", shelf=0, durh=durh))
            u["state"] = "open"
            live[name].append(u)
        elif kind in ("SOLD", "EXPIRED", "CANCEL", "UNKNOWN"):
            if not live[name]:
                continue
            u = live[name].pop(0)
            if kind == "SOLD":
                u["posts"][-1].update(end=t, out="sold")
                u.update(state="sold", sold=u["posts"][-1]["p"], sold_at=t, inferred=(extra or "").startswith("补记"))
                last_sold[name].append(u)
            elif kind == "UNKNOWN":
                u["state"] = "unknown"
                unk[name].append(u)
            else:
                back(u, t, "expired" if kind == "EXPIRED" else "cancel")
        elif kind == "FOUND":
            if unk[name]:
                back(unk[name].pop(0), t, "expired")
            elif live[name]:
                back(live[name].pop(0), t, "expired")
        elif kind == "PAID" and unk[name]:
            u = unk[name].pop(0)
            u["posts"][-1].update(end=t, out="sold")
            u.update(state="sold", sold=amt / (1 - CUT) if amt else u["posts"][-1]["p"], sold_at=t, inferred=True)
        elif kind == "UNSOLD" and last_sold[name]:
            u = last_sold[name].pop()
            u.pop("sold", None), u.pop("sold_at", None)
            back(u, t, "expired")
        elif kind == "USED" and stock[name]:
            stock[name].pop(0)["state"] = "used"
    return out


def attrs(db):
    """物品 ID -> 扫描里见过的属性（类型、部位、物品等级、需求等级）。"""
    out = {}
    for r in db.execute("SELECT item_id, class_id, subclass_id, equip_loc, MAX(level) level, MAX(CASE WHEN time_left=0 THEN min_bid ELSE 0 END) req "
                        "FROM gear_listings GROUP BY item_id"):
        d = dict(r)
        d["kind"] = gear.kind(d["class_id"], d["subclass_id"])
        out[d["item_id"]] = d
    return out


def tag(u, at, labels):
    """给一件货补上：后缀、规则类型（皮甲/布甲/某种武器…）、部位、等级段。认不出的返回 False。"""
    a = at.get(u["item_id"])
    lab = next((l for l in labels if u["name"].startswith(l)), None)
    if not a or not lab:
        return False
    u.update(label=lab, key=gear.rule_key(a), loc=a["equip_loc"].replace("INVTYPE_", ""), level=a["level"], band=a["level"] // 5 * 5)
    return u["key"] is not None


def stat(us, now=None):
    """一组货的实测表现。只看"正常"的挂单（不含贱卖那一晚）。"""
    now = now or time.time()
    first = [u["posts"][0] for u in us if u["posts"] and not BAD[0] <= u["posts"][0]["t"] <= BAD[1] and u["posts"][0]["out"] in ("sold", "expired")]
    posts = [p for u in us for p in u["posts"] if not BAD[0] <= p["t"] <= BAD[1] and p["out"] in ("sold", "expired")]
    sold = [u for u in us if u["state"] == "sold" and not BAD[0] <= u["posts"][-1]["t"] <= BAD[1]]
    done = [u for u in us if u["cost"] is not None and (u["state"] == "sold" or (u["posts"] and now - u["posts"][0]["t"] > 86400))]
    d = dict(n=len(us), posts=len(posts), first_n=len(first), sold_n=len(sold))
    d["hit1"] = sum(p["out"] == "sold" for p in first) / len(first) if first else None           # 第一次挂就卖掉的比例
    d["hit"] = sum(p["out"] == "sold" for p in posts) / len(posts) if posts else None             # 每挂一次卖掉的比例
    d["price"] = median(u["sold"] for u in sold) if sold else None
    d["hours"] = median((u["sold_at"] - u["posts"][-1]["t"]) / 3600 for u in sold) if sold else None
    cal = [u["sold"] / u["target"] for u in sold if u.get("target")]
    d["cal"], d["cal_n"] = (median(cal), len(cal)) if cal else (None, 0)
    d["cost"] = median(u["cost"] for u in us if u["cost"] is not None) if any(u["cost"] is not None for u in us) else None
    # 每买一件最后落袋多少：卖掉的算净收入，一天后还没卖掉的按 0 收入算（偏保守），流拍的押金都扣
    net = [(u["sold"] * (1 - CUT) if u["state"] == "sold" else 0) - u["cost"] - sum(p.get("lost", 0) + (p["dep"] if p["out"] in ("expired", "short") else 0) for p in u["posts"]) for u in done]
    d["net"], d["net_n"] = (sum(net) / len(net), len(net)) if net else (None, 0)
    d["roi"] = sum(net) / sum(u["cost"] for u in done) if done and sum(u["cost"] for u in done) > 0 else None
    return d


# ---------------------------------------------------------------------------------------------------------------------
# 实测指数：一次挂单（8 小时）卖不卖得掉，拿我们自己的挂单结果拟合。
#   因素：装备类型、后缀、类型×后缀、部位、等级段、挂价档、第几次挂、我们自己已经挂着几件一模一样的。
#   每个因素一组系数，样本少的往 0 收（岭回归）。
#   试过但没放进来的："几点挂的"和"我们一共挂着多少件"——单看都很显著（凌晨 3-9 点挂的只卖掉四成），
#   但按时间前后分开检验时加了它们反而更不准：数据只有三天，这两样和"是哪一天"分不开。等数据多了再试。
#   用途：给模型的"需求指数"一个实测的修正，并算出"按这个价挂，最后大概能落袋多少"。
# ---------------------------------------------------------------------------------------------------------------------
import json
import math
from pathlib import Path

import numpy as np

OUT = Path(__file__).resolve().parent.parent / "data" / "realized.json"
PRICE_EDGES = [2500, 5000, 7500, 10000, 15000]             # 挂价档（铜）：25 银以下 / 25-50 / 50-75 / 75-100 / 1-1.5 金 / 1.5 金以上
PENALTY = {"key": 2.0, "label": 2.0, "cell": 5.0, "loc": 3.0, "band": 3.0, "price": 1.0, "try": 1.0, "dup": 1.0}
# 2026-11-19 起绿装改挂 2 小时（保证金是 8 小时的 1/4）。卖出率、模型、流拍降价都是按"挂满 8 小时算一次"定的，
# 所以把同一件货接连几次 2 小时的挂单并成一次：在架上累计不到 FULL_SHELF 就流拍的记成 short，下次上架接着算。
FULL_SHELF = 7 * 3600
DUR_HOURS = {1: 2, 2: 8, 3: 24}                              # 上架时记的档位 -> 小时（保证金 1 : 4 : 12，游戏里实测）
RELIST_CUT = 0.85                                           # 流拍一次降 15%（和插件的 Pricing.RELIST_KEEP 一致）


def price_band(p):
    return sum(p >= e for e in PRICE_EDGES)


def feats(key, label, loc, band, price, attempt=1, dup=0):
    """dup = 挂的那一刻，我们自己已经挂着几件一模一样的。"""
    f = [f"key={key}", f"label={label}", f"cell={key}|{label}", f"loc={loc}", f"band={band}", f"price={price_band(price)}"]
    if dup > 0:
        f.append(f"dup={min(dup, 3)}")
    if attempt > 1:
        f.append(f"try={min(attempt, 3)}")
    return f


def postings(us):
    """每一次有结果的挂单一行：(时间, 特征, 卖掉没有)。贱卖那一晚和撤单的不算。"""
    out, now = [], time.time()
    spans = [(p["t"], p["end"] or now, u["name"]) for u in us for p in u["posts"]]       # 我们每一次挂单在架上的时间段
    for u in us:
        if "key" not in u:
            continue
        for i, p in enumerate(u["posts"]):
            if p["out"] in ("sold", "expired") and not BAD[0] <= p["t"] <= BAD[1]:
                dup = sum(1 for a, b, n in spans if n == u["name"] and a <= p["t"] < b) - 1
                out.append((p["t"], feats(u["key"], u["label"], u["loc"], u["band"], p["p"], i + 1, dup), p["out"] == "sold"))
    return sorted(out, key=lambda r: r[0])


def on_hand(us):
    """现在手里（挂着的 + 没挂的）每种货各有几件，以及一共挂着多少件。"""
    have = defaultdict(int)
    for u in us:
        if u["state"] in ("open", "held", "unknown"):
            have[u["name"]] += 1
    return dict(have), sum(u["state"] == "open" for u in us)


class Model:
    def __init__(self, w=None, base=0.0, n=None):
        self.w, self.base, self.n, self.have, self.sold, self.seen = w or {}, base, n or {}, {}, None, None

    def p(self, fs):
        return 1 / (1 + math.exp(-(self.base + sum(self.w.get(f, 0.0) for f in fs))))

    def cell_n(self, key, label):
        return self.n.get(f"cell={key}|{label}", 0)

    def dump(self):
        return {"base": self.base, "w": self.w, "n": self.n}


def fit(rows, rounds=30):
    names = sorted({f for _, fs, _ in rows for f in fs})
    ix = {f: i + 1 for i, f in enumerate(names)}
    X = np.zeros((len(rows), len(names) + 1))
    X[:, 0] = 1
    for r, (_, fs, _) in enumerate(rows):
        for f in fs:
            X[r, ix[f]] = 1
    y = np.array([float(s) for _, _, s in rows])
    lam = np.array([0.0] + [PENALTY[f.split("=")[0]] for f in names])
    w = np.zeros(X.shape[1])
    for _ in range(rounds):                                  # 带惩罚的牛顿法
        p = 1 / (1 + np.exp(-X @ w))
        H = X.T @ (X * (p * (1 - p))[:, None]) + np.diag(lam) + 1e-9 * np.eye(len(w))
        step = np.linalg.solve(H, X.T @ (y - p) - lam * w)
        w += step
        if np.abs(step).max() < 1e-7:
            break
    return Model({f: float(w[ix[f]]) for f in names}, float(w[0]), {f: int(X[:, ix[f]].sum()) for f in names})


def holdout(rows, frac=0.7):
    """按时间前 70% 拟合、后 30% 检验。返回 dict：样本数、基准（一律猜平均）和模型各自的对数损失、按预测分三档后的实际卖出率。"""
    k = int(len(rows) * frac)
    tr, te = rows[:k], rows[k:]
    m = fit(tr)
    base = sum(s for _, _, s in tr) / len(tr)
    ll = lambda ps: -sum(math.log(p if s else 1 - p) for p, (_, _, s) in zip(ps, te)) / len(te)
    ps = [min(0.98, max(0.02, m.p(fs))) for _, fs, _ in te]
    order = sorted(range(len(te)), key=lambda i: ps[i])
    third = len(te) // 3
    tiers = []
    for lo, hi in ((0, third), (third, 2 * third), (2 * third, len(te))):
        idx = order[lo:hi]
        tiers.append((sum(ps[i] for i in idx) / len(idx), sum(te[i][2] for i in idx) / len(idx), len(idx)))
    pos, neg = [ps[i] for i in range(len(te)) if te[i][2]], [ps[i] for i in range(len(te)) if not te[i][2]]
    neg.sort()
    import bisect
    auc = sum(bisect.bisect_left(neg, x) + 0.5 * (bisect.bisect_right(neg, x) - bisect.bisect_left(neg, x)) for x in pos) / (len(pos) * len(neg))
    return dict(train=len(tr), test=len(te), base_ll=ll([base] * len(te)), model_ll=ll(ps), auc=auc, tiers=tiers,
                train_rate=base, test_rate=sum(s for _, _, s in te) / len(te))


def expected_price_factor(p):
    """按目标价挂、每流拍一次降一成，一直挂到卖掉：最后成交价平均是目标价的几成。"""
    return p / (1 - RELIST_CUT * (1 - p))


def own_prices(us, min_n=3):
    """具体到某一件货（带后缀的全名）：我们自己正常卖出过 min_n 次以上的 -> (卖出价中位, 次数)。"""
    by = defaultdict(list)
    for u in us:
        if u["state"] == "sold" and not BAD[0] <= u["posts"][-1]["t"] <= BAD[1]:
            by[u["name"]].append(u["sold"])
    return {k: (median(v), len(v)) for k, v in by.items() if len(v) >= min_n}


def build(db, rule):
    """重算一遍，写到 data/realized.json。返回 (模型, 自己的卖出价表, 检验结果, 货的列表)。"""
    us, at = units(db), attrs(db)
    labels = sorted(rule.get("suffix_stats") or {}, key=len, reverse=True)
    us = [u for u in us if tag(u, at, labels)]
    rows = postings(us)
    if len(rows) < 200:
        return None, {}, None, us
    m, own, chk = fit(rows), own_prices(us), holdout(rows)
    m.have = on_hand(us)[0]
    m.sold = sorted(own_prices(us, 1))                    # 正常卖出过至少一次的货
    # 经手过的货（买过、挂过；贱卖那一晚卖掉的不算）：经手过却一件没卖出去的不再加仓，从没经手过的新货不拦
    m.seen = sorted({u["name"] for u in us if not (u["state"] == "sold" and BAD[0] <= u["posts"][-1]["t"] <= BAD[1])})
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps({"at": int(time.time()), "rows": len(rows), "model": m.dump(), "own": own, "check": chk, "have": m.have, "sold": m.sold, "seen": m.seen}, ensure_ascii=False), encoding="utf-8")
    return m, own, chk, us


def load():
    try:
        d = json.loads(OUT.read_text(encoding="utf-8"))
        m = Model(d["model"]["w"], d["model"]["base"], d["model"]["n"])
        m.have, m.sold, m.seen = d.get("have") or {}, d.get("sold"), d.get("seen")
        return m, {k: tuple(v) for k, v in d["own"].items()}
    except (OSError, ValueError, KeyError):
        return None, {}


def index(m, key, label):
    """实测指数：同样的部位、等级、价位下，这类货一次挂单卖掉的概率 ÷ 平均水平。1.0 = 平均。"""
    ref = m.p([])
    return m.p([f"key={key}", f"label={label}", f"cell={key}|{label}"]) / ref


def sell_table(m, rule):
    """给插件用的实测指数表：{类型: {后缀: 指数 × 100}}，只含我们自己挂过 MIN_CELL 次以上的。"""
    out = {}
    if not m:
        return out
    for key in (rule.get("wearers") or {}):
        for label in (rule.get("suffix_stats") or {}):
            if m.cell_n(key, label) >= MIN_CELL:
                out.setdefault(key, {})[label] = int(round(index(m, key, label) * 100))
    return out


MIN_CELL = 15            # 这类货我们自己至少挂过这么多次，才敢凭实测把它判成"难卖"
HARD = 0.40              # 一次挂单卖掉的概率低于这个数 = 难卖


def adjust(cands, m, own, at, rule, s):
    """拿实测结果修正候选：目标价不超过自己卖出价中位的 1.15 倍；按"最后能落袋多少"重算利润，不够的剔掉；
    好卖的加分、难卖的减分，实测明确难卖的压到一星（不自动买）。返回留下的候选。"""
    if not m:
        return cands
    labels = sorted(rule.get("suffix_stats") or {}, key=len, reverse=True)
    avg, out = m.p([]), []
    for c in cands:
        u = dict(name=c.name, item_id=c.item_id)
        if not tag(u, at, labels):
            out.append(c)
            continue
        o = own.get(c.name)
        if o and c.target_price > o[0] * 1.15:
            c.notes.append(f"实测：这件我们卖出过 {o[1]} 次，中位 {gear.silver(o[0])}；目标价从 {gear.silver(c.target_price)} 压到它的 1.15 倍")
            c.target_price = int(o[0] * 1.15)
        dup = m.have.get(c.name, 0)                       # 手里（挂着 + 没挂）已经有几件一模一样的：再买一件就是和自己抢买家
        p = m.p(feats(u["key"], u["label"], u["loc"], u["band"], c.target_price, dup=dup))
        n = m.cell_n(u["key"], u["label"])
        take = int(c.target_price * expected_price_factor(p))
        c.unit_profit = int(take * (1 - s["ah_cut"])) - c.buy_price
        c.roi = c.unit_profit / c.buy_price if c.buy_price else 0
        if c.unit_profit < max(s.get("min_unit_profit", 0), rule.get("min_profit", 0)):
            continue
        c.score = round(c.score + max(-20, min(15, (p - avg) * 50)), 1)
        c.stars = gear.stars_for(c.score, rule)
        c.notes.append(f"实测：这类货（{n} 次挂单）按这个价挂，一次（8 小时）卖掉的概率约 {p * 100:.0f}%（全部货平均 {avg * 100:.0f}%）；"
                       f"算上流拍降价，最后平均落袋价约 {gear.silver(take)}")
        if dup:
            c.notes.append(f"实测：手里已经有 {dup} 件一模一样的，上面的概率已经把「和自己抢买家」算进去了")
        seen = m.seen if m.seen is not None else m.have       # 老的模型文件没有"经手过"这张表：按手里有的算
        if m.sold is not None and c.name in seen and c.name not in m.sold:
            c.stars = 1                                       # 进过货却一件没卖出去的不再加仓（游戏里也按这条拦；你亲手标「要」的除外）
            c.reason = "进过货还没卖出过 · " + c.reason
        elif n >= MIN_CELL and p < HARD:
            c.stars = 1
            c.reason = ("手里已有，难卖 · " if dup else "实测难卖 · ") + c.reason
        elif n >= MIN_CELL:
            c.reason += f" · 实测{p * 100:.0f}%"
        out.append(c)
    out.sort(key=lambda c: (c.score, c.unit_profit), reverse=True)
    return out


KEY_NAME = {"leather": "皮甲", "cloth": "布甲", "mail": "锁甲", "jewelry_cloak": "首饰披风", **gear.WEAPON_NAME}


def table(m, us, rule, min_n=10):
    """每类货（装备类型 × 后缀）一行：模型原来给的价值、实测指数、实测的卖出情况。按实测指数从高到低。"""
    cells = defaultdict(list)
    for u in us:
        cells[(u["key"], u["label"])].append(u)
    out = []
    for (k, lab), v in cells.items():
        if m.cell_n(k, lab) < min_n:
            continue
        d = stat(v)
        d.update(key=k, label=lab, model=gear.suffix_value(rule, k, lab)[0], index=index(m, k, lab), posts=m.cell_n(k, lab))
        out.append(d)
    return sorted(out, key=lambda d: -d["index"])


def report(db, rule):
    m, own, chk, us = build(db, rule)
    if not m:
        return "成交数据还不够（有结果的挂单不到 200 次）。"
    pc = lambda v: "-" if v is None else f"{v * 100:.0f}%"
    sv = lambda v: "-" if v is None else gear.silver(v)
    avg = m.p([])
    out = [f"拿 {sum(m.n[f] for f in m.n if f.startswith('key='))} 次有结果的挂单（{len(us)} 件货）拟合。基准：没有同款在挂、第一次挂，一次（8 小时）卖掉的概率 {pc(avg)}。",
           f"检验（按时间前 70% 拟合、后 30% 检验，{chk['test']} 次）：把后 30% 按预测分三档，预测 "
           + " / ".join(pc(a) for a, _, _ in chk["tiers"]) + "，实际 " + " / ".join(pc(b) for _, b, _ in chk["tiers"])
           + f"；排序准确度 {chk['auc']:.2f}（0.5 = 瞎猜，1 = 全对）。",
           "\n实测指数（同部位、同等级、同价位下，一次挂单卖掉的概率 ÷ 平均；1.00 = 平均）："]
    for d in table(m, us, rule):
        flag = "难卖" if d["index"] < 0.75 else ("好卖" if d["index"] > 1.12 else "")
        gap = "  ← 模型高估" if d["model"] >= 0.9 and d["index"] < 0.85 else ("  ← 模型低估" if d["model"] <= 0.65 and d["index"] > 1.1 else "")
        out.append(f"  {KEY_NAME.get(d['key'], d['key']):<8}{d['label']:<7} 指数 {d['index']:.2f} {flag:<3} 模型价值 {d['model']:.2f}  挂 {d['posts']:>3} 次 "
                   f"每次卖出 {pc(d['hit']):>4}  卖价 {sv(d['price']):>6}  成本 {sv(d['cost']):>6}  每买一件净落袋 {sv(d['net']):>6}{gap}")
    names = {"price": ("挂价档", ["25 银以下", "25-50 银", "50-75 银", "75 银-1 金", "1-1.5 金", "1.5 金以上"]),
             "dup": ("自己已挂着同款", [None, "1 件", "2 件", "3 件以上"]), "try": ("第几次挂", [None, None, "第 2 次", "第 3 次以上"])}
    out.append("\n其他因素（都换算成：别的条件取基准时，一次挂单卖掉的概率）：")
    for g, (title, labs) in names.items():
        parts = [f"{labs[int(f.split('=')[1])]} {pc(m.p([f]))}（{m.n[f]} 次）" for f in sorted(m.w) if f.startswith(g + "=")]
        out.append(f"  {title}：" + "，".join(parts))
    for g, title in (("band", "物品等级段"), ("loc", "部位")):
        parts = [f"{f.split('=')[1]} {pc(m.p([f]))}" for f in sorted(m.w, key=lambda f: -m.w[f]) if f.startswith(g + "=") and m.n[f] >= 20]
        out.append(f"  {title}：" + "，".join(parts))
    have, n_open = on_hand(us)
    many = sorted(((n, k) for k, n in have.items() if n >= 3), reverse=True)
    out.append(f"\n现在挂着 {n_open} 件。同一件货手里有 3 件以上的 {len(many)} 种：" + "、".join(f"{k}×{n}" for n, k in many[:12]))
    out.append(f"\n有自己成交价可依的货 {len(own)} 种（正常卖出 3 次以上），卖得最多的：")
    for name, (med, n) in sorted(own.items(), key=lambda kv: -kv[1][1])[:15]:
        out.append(f"  {name}  卖出 {n} 次，中位 {gear.silver(med)}")
    return "\n".join(out)
