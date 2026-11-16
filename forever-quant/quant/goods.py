"""大宗捡漏没出手的记录。

游戏里「大宗捡漏」每看一件货的挂单明细、决定不买时，把原因连同最便宜的几档挂单通过像素通道发出来（类型 GOODS），
这边存下来。python -m quant goods 汇总：规则卡在哪一条、最接近出手的是哪几次、把"便宜四成"放宽一点会多出几次。
正文每行：物品<TAB>原因<TAB>第 200 件所在的价位<TAB>平时价<TAB>价:件数,价:件数,…（最便宜的 8 档）
"""
import time

SCHEMA = """
CREATE TABLE IF NOT EXISTS goods_skip (
    t INTEGER NOT NULL, item_id INTEGER NOT NULL, why TEXT, wall INTEGER, level REAL, tiers TEXT,
    PRIMARY KEY (t, item_id)
);
"""
CHEAP, MAX_QTY, CUT, MIN_NET = 0.6, 100, 0.05, 0.30          # 和插件 Scan.lua 的 GOODS 段一致


def _on_wire(db, cfg, msg):                      # 登记在 quant/inbox.py
    db.executescript(SCHEMA)
    n = 0
    for r in msg.body.split("\n"):
        f = r.split("\t")
        if len(f) >= 5 and f[0].isdigit():
            db.execute("INSERT OR REPLACE INTO goods_skip VALUES(?,?,?,?,?,?)",
                       (msg.sent_at or int(time.time()), int(f[0]), f[1], int(float(f[2] or 0)), float(f[3] or 0), f[4]))
            n += 1
    db.commit()
    return f"大宗捡漏这一轮 {n} 件没出手"


def what_if(wall, tiers, cheap):
    """把"便宜多少算标错"换成 cheap，这一次会不会出手。其余规则（件数、净赚三成）不变。返回 (会不会, 最低价/正常价)。"""
    ts = [(int(p), int(q)) for p, q in (x.split(":") for x in tiers.split(",") if ":" in x)]
    if not ts or wall <= 0:
        return False, None
    ratio = ts[0][0] / wall
    low = [(p, q) for p, q in ts if p <= wall * cheap]
    rest = [p for p, q in ts if p > wall * cheap]
    if not low or not rest or sum(q for _, q in low) > MAX_QTY:
        return False, ratio
    qty, cost = sum(q for _, q in low), sum(p * q for p, q in low)
    return int((rest[0] - 1) * (1 - CUT)) * qty - cost >= cost * MIN_NET, ratio


def report(db, hours=24, names=None, now=None):
    db.executescript(SCHEMA)
    now = int(now or time.time())
    rows = db.execute("SELECT t, item_id, why, wall, level, tiers FROM goods_skip WHERE t>=? ORDER BY t", (now - hours * 3600,)).fetchall()
    if not rows:
        return f"最近 {hours} 小时没有收到大宗捡漏的记录：游戏里要重载过界面、开着「大宗捡漏」、扫过一轮大宗才有。"
    names = names or {}
    out = [f"最近 {hours} 小时，大宗捡漏看了 {len(rows)} 次挂单明细（{len({r[0] for r in rows})} 轮扫描，{len({r[1] for r in rows})} 种货），都没出手。原因："]
    why = {}
    for r in rows:
        why[r[2]] = why.get(r[2], 0) + 1
    for k, n in sorted(why.items(), key=lambda x: -x[1]):
        out.append(f"  {n:>5} 次  {k}")
    near = []
    for t, iid, w, wall, level, tiers in rows:
        ok, ratio = what_if(wall, tiers, CHEAP)
        if ratio is not None:
            near.append((ratio, t, iid, w, wall, tiers))
    out.append("\n把「比正常价便宜多少算标错」放宽，其余规则不变，会多出手几次（同一单可能在连续几轮里重复算）：")
    for c in (0.6, 0.7, 0.8):
        n = sum(1 for _, t, iid, w, wall, tiers in near if what_if(wall, tiers, c)[0])
        out.append(f"  便宜 {round((1 - c) * 100)}% 以上：{n} 次" + ("（现在的规则；不为 0 说明是别的规则挡住的）" if c == CHEAP else ""))
    out.append("\n离出手最近的 10 次（最低价 ÷ 正常价位，越小越便宜）：")
    for ratio, t, iid, w, wall, tiers in sorted(near)[:10]:
        out.append(f"  {time.strftime('%m-%d %H:%M', time.localtime(t))} {names.get(iid, iid)}  {ratio:.2f}  正常价位 {wall}铜  最便宜几档 {tiers}  没买：{w}")
    return "\n".join(out)
