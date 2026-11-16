"""我们挂着的货被人压价的记录（只读）。

游戏里快扫每一轮，发现"别人的同款最低价比我们自己的最低挂价还低"就发一条（类型 UNDER，同一种货同一个价半小时一条）。
正文每行：物品<TAB>名字<TAB>对方最低价<TAB>我们的最低挂价<TAB>我们挂着几件<TAB>手里共几件<TAB>我们卖出过几次<TAB>保护性收货的线（0 = 这种货不做）
python -m quant guard 汇总：被压得多频繁、多深、其中多少压到了收货线以下。
"""
import time

SCHEMA = """
CREATE TABLE IF NOT EXISTS under_log (
    t INTEGER NOT NULL, item_id INTEGER, name TEXT NOT NULL, price INTEGER, mine INTEGER, n_open INTEGER, have INTEGER, ever INTEGER, line INTEGER,
    PRIMARY KEY (t, name, price)
);
"""


def _on_wire(db, cfg, msg):                      # 登记在 quant/inbox.py
    db.executescript(SCHEMA)
    n = 0
    for r in msg.body.split("\n"):
        f = r.split("\t")
        if len(f) >= 8 and f[0].isdigit():
            db.execute("INSERT OR REPLACE INTO under_log VALUES(?,?,?,?,?,?,?,?,?)",
                       (msg.sent_at or int(time.time()), int(f[0]), f[1]) + tuple(int(float(x or 0)) for x in f[2:8]))
            n += 1
    db.commit()
    return f"{n} 种挂着的货被人压价"


def report(db, hours=24, now=None):
    db.executescript(SCHEMA)
    now = int(now or time.time())
    rows = db.execute("SELECT t,name,price,mine,n_open,have,ever,line FROM under_log WHERE t>=? ORDER BY t", (now - hours * 3600,)).fetchall()
    if not rows:
        return f"最近 {hours} 小时没有被压价的记录（游戏里要重载过界面、开着快扫才有）。"
    names = {r[1] for r in rows}
    out = [f"最近 {hours} 小时：我们挂着的货有 {len(names)} 种被人压过价，共 {len(rows)} 次（同一种货同一个价半小时算一次）。压价深度（对方价 ÷ 我们最低挂价）："]
    edges = [(0, 0.5, "一半以下"), (0.5, 0.66, "50%-66%"), (0.66, 0.75, "66%-75%"), (0.75, 0.9, "75%-90%"), (0.9, 1.01, "90% 以上（浅压价）")]
    for lo, hi, label in edges:
        v = [r for r in rows if lo <= r[2] / r[3] < hi]
        out.append(f"  {label:<14}{len(v):>4} 次，{len({r[1] for r in v})} 种")
    hit = [r for r in rows if r[7] and r[2] <= r[7]]
    out.append(f"压到保护性收货线以下的：{len(hit)} 次，{len({r[1] for r in hit})} 种，全收要花 {sum(r[2] for r in hit) / 10000:.1f} 金"
               f"（实际还受「别人同款不超过 2 件、每种每天 2 件、每天总额」限制）。")
    no = [r for r in rows if not r[7]]
    out.append(f"不在保护范围的（自己卖出不到 3 次）：{len(no)} 次。")
    out.append("最近 10 次：")
    for t, name, price, mine, n_open, have, ever, line in rows[-10:]:
        out.append(f"  {time.strftime('%m-%d %H:%M', time.localtime(t))} {name}  对方 {price / 100:.0f}银 / 我们 {mine / 100:.0f}银（{price * 100 // mine}%），挂着 {n_open} 件，线 {line / 100:.0f}银")
    return "\n".join(out)
