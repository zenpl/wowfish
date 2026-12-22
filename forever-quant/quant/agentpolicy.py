"""把定时复盘 agent 的机器指令读入交易数据（不是只写给人看的 Markdown）。

输入：data/agent_policy.json
  version, generated_at, expires_at, notes
  rules: [{item_id, suffix_id, name, action, score_delta, expires_at, reason}]
    action = "skip"（不买）、"watch"（只观察）、"boost"（只提高排序分）、"control"（持有期间按控盘保护）、
    "approve"（复核灰色候选后，在 max_unit_price 上限内允许自动买）
  顶层 expires_at 过去的整份策略自动作废；单条 expires_at 可选。
"""
from __future__ import annotations

import json
import os
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
POLICY = Path(os.environ.get("FQ_AGENT_POLICY") or (ROOT / "data" / "agent_policy.json"))


def load(path=None, now=None):
    path = Path(path or POLICY)
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {"version": 1, "generated_at": 0, "rules": [], "price_rules": []}
    if not isinstance(raw, dict) or raw.get("version") != 1:
        return {"version": 1, "generated_at": 0, "rules": [], "price_rules": []}
    now = time.time() if now is None else now
    try:
        if raw.get("expires_at") and float(raw["expires_at"]) <= now:
            return {"version": 1, "generated_at": 0, "rules": [], "price_rules": [], "expired": True}
    except (TypeError, ValueError):
        return {"version": 1, "generated_at": 0, "rules": [], "price_rules": []}
    rules = []
    for r in raw.get("rules") or []:
        if not isinstance(r, dict) or r.get("action") not in ("skip", "watch", "boost", "control", "approve"):
            continue
        try:
            item = int(r.get("item_id") or 0)
        except (TypeError, ValueError):
            continue
        if item <= 0:
            continue
        try:
            expires = float(r["expires_at"]) if r.get("expires_at") is not None else None
        except (TypeError, ValueError):
            continue
        if expires is not None and expires <= now:
            continue
        out = {"item_id": item, "action": r["action"], "reason": str(r.get("reason") or "")[:300]}
        if r.get("suffix_id") is not None:
            try:
                out["suffix_id"] = int(r["suffix_id"])
            except (TypeError, ValueError):
                continue
        if r.get("name"):
            out["name"] = str(r["name"])
        # 实验元数据只用于下一轮复盘，不参与交易判断。
        if r.get("experiment_id"):
            out["experiment_id"] = str(r["experiment_id"])[:60]
        if r.get("hypothesis"):
            out["hypothesis"] = str(r["hypothesis"])[:300]
        if r.get("review_at") is not None:
            try:
                out["review_at"] = int(float(r["review_at"]))
            except (TypeError, ValueError):
                pass
        if r.get("action") == "boost":
            try:
                delta = float(r.get("score_delta") or 0)
            except (TypeError, ValueError):
                delta = 0
            if not delta:
                continue
            out["score_delta"] = max(-30.0, min(30.0, delta))
        if r.get("action") == "approve":
            try:
                cap = int(r.get("max_unit_price") or 0)
            except (TypeError, ValueError):
                cap = 0
            if cap <= 0:
                continue
            out["max_unit_price"] = cap
        if expires is not None:
            out["expires_at"] = int(expires)
        rules.append(out)
    price_rules = []
    for q in raw.get("price_rules") or []:
        if not isinstance(q, dict) or q.get("strategy") != "BLUE":
            continue
        try:
            frac = float(q.get("max_frac") or 0)
            expires = float(q["expires_at"]) if q.get("expires_at") is not None else None
        except (TypeError, ValueError):
            continue
        if not (0.05 <= frac <= 1.2) or (expires is not None and expires <= now):
            continue
        try:
            band_cap = int(q.get("max_unit_price") or 0)
        except (TypeError, ValueError):
            band_cap = 0
        if not (1 <= band_cap <= 10 ** 12):
            continue                         # adjustment 必须有便宜价格带上限，不能成为无上限万能规则
        out = {"strategy": "BLUE", "max_frac": round(frac, 5), "id": str(q.get("id") or "rule")[:60],
               "max_unit_price": band_cap, "reason": str(q.get("reason") or "")[:300]}
        for key in ("armor", "epic", "careful"):
            if key in q and isinstance(q[key], bool):
                out[key] = q[key]
        if q.get("tier") in ("A", "B", "C"):
            out["tier"] = q["tier"]
        for key, lo, hi, integer in (("min_spd", 0, 1e6, False), ("max_spd", 0, 1e6, False),
                                     ("min_others", 0, 1000, True), ("max_others", 0, 1000, True),
                                     ("min_net_roi", 0, 10, False), ("min_profit", 0, 1e9, True)):
            if q.get(key) is not None:
                try:
                    val = int(q[key]) if integer else float(q[key])
                except (TypeError, ValueError):
                    continue
                if lo <= val <= hi:
                    out[key] = val
        for key in ("experiment_id", "hypothesis"):
            if q.get(key):
                out[key] = str(q[key])[:300]
        if q.get("review_at") is not None:
            try:
                out["review_at"] = int(float(q["review_at"]))
            except (TypeError, ValueError):
                pass
        if expires is not None:
            out["expires_at"] = int(expires)
        price_rules.append(out)
    return {"version": 1, "generated_at": int(raw.get("generated_at") or now),
            "expires_at": int(raw["expires_at"]) if raw.get("expires_at") else None,
            "notes": str(raw.get("notes") or "")[:500], "rules": rules[:100],
            "price_rules": price_rules[:100]}


def lua(v):
    """只序列化 load() 验证后的标量/字典/数组，输出纯 Lua 表。"""
    if v is None:
        return "nil"
    if v is True:
        return "true"
    if v is False:
        return "false"
    if isinstance(v, (int, float)):
        return repr(v)
    if isinstance(v, str):
        return '"' + v.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\r", "") + '"'
    if isinstance(v, (list, tuple)):
        return "{ " + ", ".join(lua(x) for x in v) + " }"
    if isinstance(v, dict):
        return "{ " + ", ".join(f"[{lua(str(k))}] = {lua(x)}" for k, x in v.items() if x is not None) + " }"
    return "nil"


def main(argv=None):
    """Portable host/agent boundary: validate a proposed policy or print the active policy.

    Usage:
      python -m quant.agentpolicy check path/to/proposed.json
      python -m quant.agentpolicy current
    Exit code 0 on success, 2 on bad JSON/schema. Does not modify anything.
    """
    args = list(sys.argv[1:] if argv is None else argv)
    if len(args) == 2 and args[0] == "check":
        try:
            raw = json.loads(Path(args[1]).read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            print(f"invalid json: {exc}", file=sys.stderr)
            return 2
        if not isinstance(raw, dict) or raw.get("version") != 1 or not isinstance(raw.get("rules"), list):
            print("invalid policy: need version=1 and rules list", file=sys.stderr)
            return 2
        clean = load(args[1])
        print(json.dumps(clean, ensure_ascii=False, indent=2))
        print(f"valid rules: {len(clean.get('rules') or [])} (invalid/expired entries ignored)", file=sys.stderr)
        return 0
    if len(args) == 2 and args[0] == "install":
        try:
            raw = json.loads(Path(args[1]).read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            print(f"invalid json: {exc}", file=sys.stderr)
            return 2
        if not isinstance(raw, dict) or raw.get("version") != 1 or not isinstance(raw.get("rules"), list):
            print("invalid policy: need version=1 and rules list", file=sys.stderr)
            return 2
        clean = load(args[1])
        current = load()
        if int(clean.get("generated_at") or 0) < int(current.get("generated_at") or 0):
            print("stale policy: generated_at older than current; not installed", file=sys.stderr)
            return 3
        POLICY.parent.mkdir(parents=True, exist_ok=True)
        tmp = POLICY.with_name(POLICY.name + ".tmp")
        tmp.write_text(json.dumps(clean, ensure_ascii=False, indent=2), encoding="utf-8")
        os.replace(tmp, POLICY)
        print(f"installed {len(clean.get('rules') or [])} valid rules to {POLICY}")
        return 0
    if args == ["current"]:
        print(json.dumps(load(), ensure_ascii=False, indent=2))
        return 0
    print("usage: python -m quant.agentpolicy check <policy.json> | install <policy.json> | current", file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
