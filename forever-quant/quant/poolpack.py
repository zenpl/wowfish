"""快扫池打包：把游戏存盘里"快扫每一轮查哪些货"的那几张表抄成一份 JSON，放进仓库。

快扫池是攒出来的，不是算出来的：哪件装备 + 后缀到过二星三星、当时的进价和目标价（known），玩家手标的要 / 不要（marks），
游戏里偏好位放了哪些（favSet / favCap），拍卖行认的物品等级（keyLvl）。存盘丢了这些就得从头扫几周。
蓝紫装那一半名单是电脑端按行情算的（Recommendations.lua），随时能重算，不在这里。

只抄这几张表：流水、挂单、角色、信件都不抄（仓库是公开的）。

用法：python -m quant poolpack            写 pool/quick_pool.json
"""
import json
import time
from pathlib import Path

KEYS = ("known", "marks", "favSet", "favCap", "keyLvl")
OUT = Path(__file__).resolve().parent.parent / "pool" / "quick_pool.json"


def _plain(v):
    """Lua 表 -> dict / list。键全是 1..n 的当数组。"""
    try:
        items = list(v.items())
    except AttributeError:
        return int(v) if isinstance(v, float) and v == int(v) else v
    if items and all(isinstance(k, int) for k, _ in items) and sorted(k for k, _ in items) == list(range(1, len(items) + 1)):
        return [_plain(x) for _, x in sorted(items)]
    return {str(k): _plain(x) for k, x in items}


def read(text, keys=KEYS):
    """存盘文本 -> {表名: 内容}。存盘里没有的表不出现。"""
    from lupa import lua51
    L = lua51.LuaRuntime(unpack_returned_tuples=True)
    L.execute(text)
    db = L.globals().ForeverQuantDB
    if db is None:
        raise ValueError("存盘里没有 ForeverQuantDB")
    return {k: _plain(db[k]) for k in keys if db[k] is not None}


def summary(pack):
    kn = list((pack.get("known") or {}).values())
    best = lambda k: k.get("best") or k.get("stars") or 0
    marks = list((pack.get("marks") or {}).values())
    return {"known": len(kn), "three_star": sum(best(k) >= 3 for k in kn), "two_star": sum(best(k) == 2 for k in kn),
            "want": sum(bool(isinstance(m, dict) and m.get("want")) for m in marks), "marks": len(marks),
            "fav": len(pack.get("favSet") or {}), "key_lvl": len(pack.get("keyLvl") or {})}


def dump(pack, saved_at, now=None):
    """一件一行、按键排序：以后每次打包，改了哪几件在 diff 里看得见。"""
    head = {"packed_at": int(now or time.time()), "saved_at": int(saved_at), "summary": summary(pack)}
    out = ["{", '"meta": ' + json.dumps(head, ensure_ascii=False, sort_keys=True) + ","]
    names = [k for k in KEYS if k in pack]
    for i, k in enumerate(names):
        v, tail = pack[k], "," if i < len(names) - 1 else ""
        if isinstance(v, dict):
            rows = [json.dumps(a, ensure_ascii=False) + ": " + json.dumps(b, ensure_ascii=False, sort_keys=True) for a, b in sorted(v.items())]
            out.append(json.dumps(k) + ": {\n" + ",\n".join(rows) + "\n}" + tail)
        else:
            out.append(json.dumps(k) + ": " + json.dumps(v, ensure_ascii=False, sort_keys=True) + tail)
    out.append("}")
    return "\n".join(out) + "\n"


def pack(saved_path, out=OUT, now=None):
    saved_path = Path(saved_path)
    data = read(saved_path.read_text(encoding="utf-8", errors="replace"))
    if not data.get("known"):
        raise ValueError("存盘里的 known 是空的：不写，免得把仓库里那份好的盖掉")
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(dump(data, saved_path.stat().st_mtime, now), encoding="utf-8")
    return summary(data)
