"""大宗货标注表（goods_tags.toml）：每种货的来源、用途、等级段、稀缺性来自哪。和我们自己攒的价格 / 在售量走势拼在一起看。

标注是按经典旧世的常识填的，不是游戏里核对过的；sure = false 的是拿不准的。python -m quant tags 看汇总。
"""
import statistics
import tomllib
from collections import defaultdict
from pathlib import Path

FILE = Path(__file__).resolve().parent.parent / "goods_tags.toml"
TZ_SHIFT = 7 * 3600                      # 按本地日（山地时间）切天，够用


def load(path=FILE):
    """{item_id: 标注}。文件没有或写坏了返回空表（标注是辅助信息，不能因为它让分析停掉）。"""
    try:
        with open(path, "rb") as f:
            return {int(r["id"]): r for r in tomllib.load(f).get("item", [])}
    except (OSError, ValueError, KeyError):
        return {}


def band(tag):
    """等级段的下限，排序和分组用；没标的返回 None。"""
    try:
        return int(str(tag.get("level", "")).split("-")[0])
    except ValueError:
        return None


def stage(tag):
    lo = band(tag)
    if lo is None:
        return "没标"
    return "低级（40 以下）" if lo < 35 else ("中级（35-50）" if lo < 45 else "高级（45 以上）")


def trend(db, item_id):
    """这件货在我们有数据的这段时间里：前四分之一和后四分之一的日中位最低价、日中位在售量。数据不够返回 None。"""
    days_p, days_q = defaultdict(list), defaultdict(list)
    for t, mn, qty in db.execute("SELECT t, min, quantity FROM wave_ticks WHERE item_id = ? AND min > 0 ORDER BY t", (item_id,)):
        d = (t - TZ_SHIFT) // 86400
        days_p[d].append(mn)
        if qty:
            days_q[d].append(qty)
    days = sorted(days_p)
    if len(days) < 4:
        return None
    k = max(1, len(days) // 4)
    price = [statistics.median(days_p[d]) for d in days]
    qty = [statistics.median(days_q[d]) if days_q[d] else 0 for d in days]
    p0, p1 = statistics.mean(price[:k]), statistics.mean(price[-k:])
    q0, q1 = statistics.mean(qty[:k]), statistics.mean(qty[-k:])
    return {"days": len(days), "price": p1, "price_chg": p1 / p0 - 1 if p0 else 0.0,
            "qty": q1, "qty_x": (q1 / q0) if q0 else None}


def rows(db, tags=None):
    """每种在盯的大宗货一行：标注 + 走势。"""
    tags = load() if tags is None else tags
    out = []
    for item_id, name, turnover in db.execute("SELECT item_id, name, turnover FROM wave_items ORDER BY turnover DESC"):
        tag = tags.get(item_id, {})
        out.append({"item_id": item_id, "name": name, "turnover": turnover or 0, "tag": tag,
                    "stage": stage(tag), "sure": bool(tag) and tag.get("sure", True), "trend": trend(db, item_id)})
    return out


def _money(c):
    return f"{c / 10000:.1f}金" if c >= 10000 else f"{c / 100:.0f}银"


def report(db):
    rs = rows(db)
    if not rs:
        return "还没有在盯的大宗货（先跑 python -m quant wave）。"
    lines = []
    for st in ("低级（40 以下）", "中级（35-50）", "高级（45 以上）", "没标"):
        grp = [r for r in rs if r["stage"] == st]
        if not grp:
            continue
        chg = [r["trend"]["price_chg"] for r in grp if r["trend"]]
        lines.append(f"\n{st}：{len(grp)} 种" + (f"，价格变化的中位数 {statistics.median(chg) * 100:+.0f}%" if chg else ""))
        for r in sorted(grp, key=lambda r: (band(r["tag"]) or 99, -r["turnover"])):
            t, tag = r["trend"], r["tag"]
            what = " / ".join(x for x in (tag.get("source"), "、".join(tag.get("use", [])), tag.get("level"),
                                          "刷新限制" if tag.get("limit") == "server" else None) if x) or "来源和用途没标"
            move = (f"{_money(t['price'])} {t['price_chg'] * 100:+.0f}%，在售 {t['qty']:.0f}"
                    + (f"（{t['qty_x']:.1f} 倍）" if t["qty_x"] else "")) if t else "数据不够"
            lines.append(f"  {r['name'][:22]:<22} {move:<34} {what}" + ("" if r["sure"] else "  [拿不准]")
                         + (f"  · {tag['note']}" if tag.get("note") else ""))
    unsure = [r["name"] for r in rs if not r["sure"]]
    if unsure:
        lines.append(f"\n拿不准、等你补的 {len(unsure)} 种：" + "、".join(unsure) + "。改 goods_tags.toml 就行。")
    return "大宗货标注 + 这段时间的走势（价格变化 = 最近几天对比最早几天的日中位最低价）：" + "\n".join(lines)
