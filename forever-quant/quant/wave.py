"""大宗货的价格波动模型：每半小时记一次价，拆成"水位 + 一天之内的波浪 + 偏离"，给出现在该买、该卖还是等。

数据：
  - 行情源的全市场价格表（一次请求，带当前最低价 / 中位价 / 在售量）：每半小时拉一次，给选中的大宗货各记一个点；
  - 行情源的单品小时序列（7 天）：每 6 小时补一次，用来回填我们没开机时的空档。
  两种都存进 wave_ticks，按小时合并后建模。超过 7 天的历史靠我们自己攒。

模型（每个物品单独算，全部用对数价）：
  水位 L(t)   = 过去 72 小时最低价的中位数（只看过去，不看未来）
  波浪 S(h)   = 一天 24 个小时各自相对水位的中位偏离，环形平滑后按样本量收缩（样本少的小时往 0 拉）
  偏离 e(t)   = 对数价 - log L - S(h)；稳健标准差 sigma；相邻两小时的相关 phi（偏离多久回去）
  预测 t+k    = log L + S(h+k) + phi^k * e(t)

信号：未来 24 小时里预测最高的那个点，扣掉拍卖行抽成后比现在的最低价高出 min_edge 以上，而且现在确实偏低
（比正常低一个标准差以上；攒够两周数据后，处在每天的低谷也算），才算"买"。
最低价不等于能买到很多件、也不等于挂上去就有人买；回测按"最低价买入、到点按当时最低价卖出再扣抽成"算，是乐观估计。
"""
import json
import math
import statistics
import time
from datetime import datetime, timezone
from pathlib import Path

from . import collector, database

OUT = Path(__file__).resolve().parent.parent / "data" / "wave.json"
SCHEMA = """
CREATE TABLE IF NOT EXISTS wave_ticks (
    item_id INTEGER NOT NULL, t INTEGER NOT NULL,          -- t: 行情本身的时间（unix 秒）
    min INTEGER, median INTEGER, p25 INTEGER, p75 INTEGER, quantity INTEGER, auctions INTEGER,
    src TEXT NOT NULL,                                     -- table = 半小时一次的价格表；series = 回填的小时序列
    PRIMARY KEY (item_id, t)
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS wave_depth (                    -- 游戏里自己扫到的挂单深度
    item_id INTEGER NOT NULL, t INTEGER NOT NULL, quantity INTEGER,
    q0 INTEGER,                                            -- 最低价那一档有几件
    d20 INTEGER, d200 INTEGER,                             -- 买 20 件 / 200 件的均价（挂单不够的是 0）
    PRIMARY KEY (item_id, t)
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS wave_items (
    item_id INTEGER PRIMARY KEY, name TEXT, turnover REAL, picked_at INTEGER, series_at INTEGER
);
"""
DEFAULTS = dict(top_n=30, interval_minutes=30, series_every_hours=6, min_listed=200, min_price=20,
                min_edge=0.08, level_hours=72, min_hours=60)
HOUR = 3600
SEASON_MIN_DAYS = 14


def settings(cfg):
    return dict(DEFAULTS, **(cfg.get("wave") or {}))


# ---------- 采集 ----------
def pick(db, snapshot_id, st):
    """大宗货 = 在售量大、卖得快的：按"估计日销 x 一周中位价"（一天的成交额）排前 top_n。"""
    rows = db.execute(
        "SELECT item_id, sold_per_day * median7d AS turnover FROM quotes "
        "WHERE snapshot_id=? AND min_buyout>=? AND quantity>=? AND median7d>0 "
        "ORDER BY turnover DESC LIMIT ?", (snapshot_id, st["min_price"], st["min_listed"], st["top_n"])).fetchall()
    return [(r["item_id"], r["turnover"]) for r in rows]


def _iso(s):
    return int(datetime.strptime(s[:19], "%Y-%m-%dT%H:%M:%S").replace(tzinfo=timezone.utc).timestamp())


def store_series(db, item_id, series):
    n = 0
    for p in series or []:
        if not p.get("min") or p["min"] <= 0:
            continue
        # 已经有同一时刻的点就不盖（价格表的点更新鲜；序列的点是整点的小时汇总，时刻不同，一般不会撞）
        cur = db.execute("INSERT OR IGNORE INTO wave_ticks VALUES(?,?,?,?,?,?,?,?,'series')",
                         (item_id, _iso(p["t"]), p["min"], p.get("median"), p.get("p25"), p.get("p75"),
                          p.get("quantity"), p.get("auctions")))
        n += cur.rowcount
    return n


def collect(cfg, db, now=None, fetch=None, force=False):
    """采一轮。返回说明文字。fetch(item_id) -> 明细（测试用）。"""
    db.executescript(SCHEMA)
    st, now = settings(cfg), int(now or time.time())
    notes = []
    if fetch is None:
        try:
            notes.append(collector.collect(cfg, db, force=force, now=now)[1])
        except Exception as e:                     # 行情源偶尔超时，不该让整轮白跑
            notes.append(f"价格表没拉到：{e}")
    snap = database.latest_snapshot(db, cfg["market"]["id"])
    if not snap:
        return "还没有行情快照"
    mats = [int(i) for i in st.get("mats") or []]
    # 玩家 2026-12-01：大宗套利改成「高级材料」，只盯点名的那几种（config.toml 的 [wave] mats）；没配名单才按成交额挑
    picked = [(i, 0) for i in mats] if mats else pick(db, snap["id"], st)
    for iid, turnover in picked:
        db.execute("INSERT INTO wave_items(item_id, turnover, picked_at) VALUES(?,?,?) "
                   "ON CONFLICT(item_id) DO UPDATE SET turnover=excluded.turnover, picked_at=excluded.picked_at", (iid, turnover, now))
    # 名单只进不出：掉出前 top_n 的继续记价，历史才连得上
    tracked = mats or [r["item_id"] for r in db.execute("SELECT item_id FROM wave_items")]
    marks = ",".join("?" * len(tracked))
    added = 0
    if tracked:
        for q in db.execute(f"SELECT * FROM quotes WHERE snapshot_id=? AND min_buyout>0 AND item_id IN ({marks})", (snap["id"], *tracked)):
            cur = db.execute("INSERT OR IGNORE INTO wave_ticks VALUES(?,?,?,?,NULL,NULL,?,NULL,'table')",
                             (q["item_id"], snap["captured_at"], q["min_buyout"], q["median"], q["quantity"]))
            added += cur.rowcount
    getter = fetch or (lambda iid: collector.fetch_detail(cfg, db, iid))
    stale = [r["item_id"] for r in db.execute("SELECT item_id FROM wave_items WHERE COALESCE(series_at,0) < ?",
                                              (now - st["series_every_hours"] * HOUR,)) if not mats or r["item_id"] in mats]
    filled = 0
    for iid in stale:
        try:
            d = getter(iid)
        except Exception:
            continue
        filled += store_series(db, iid, d.get("series"))
        name = (d.get("item") or {}).get("name")
        db.execute("UPDATE wave_items SET series_at=?, name=COALESCE(?, name) WHERE item_id=?", (now, name, iid))
        if fetch is None:
            time.sleep(0.25)
    db.commit()
    notes.append(f"盯 {len(tracked)} 种大宗货：价格表记了 {added} 个点" + (f"，回填小时序列 {filled} 个点（{len(stale)} 种）" if stale else ""))
    return "；".join(notes)


def ingest_game(db, lines):
    """把游戏插件记的 "#WAVE|时间|物品ID|最低价|在售量|最低价档件数|买20件均价|买200件均价" 并进来。返回新增的点数。
    同一时刻行情源也有点的话，以游戏里亲眼看到的为准。"""
    db.executescript(SCHEMA)
    n = 0
    for line in lines:
        if not line.startswith("#WAVE|"):
            continue
        f = line.split("|")
        try:
            t, iid, low, qty, q0, d20, d200 = (int(x) for x in f[1:8])
        except (ValueError, IndexError):
            continue
        if low <= 0:
            continue
        had = db.execute("SELECT src FROM wave_ticks WHERE item_id=? AND t=?", (iid, t)).fetchone()
        if not had or had["src"] != "game":
            n += 1
        db.execute("INSERT OR REPLACE INTO wave_ticks VALUES(?,?,?,NULL,NULL,NULL,?,NULL,'game')", (iid, t, low, qty))
        if q0 > 0:
            db.execute("INSERT OR REPLACE INTO wave_depth VALUES(?,?,?,?,?,?)", (iid, t, qty, q0, d20, d200))
    db.commit()
    return n


def wire_lines(body):
    """像素通道送来的一轮大宗货行情 -> ingest_game 认的 "#WAVE|..." 行。
    正文第一行是扫描时间，之后每行 "物品ID,最低价,在售量[,最低档件数,买20件均价,买200件均价]"。"""
    rows = body.split("\n")
    if not rows or not rows[0].isdigit():
        return []
    out = []
    for r in rows[1:]:
        f = r.split(",")
        if len(f) in (3, 6) and all(x.isdigit() for x in f):
            out.append("#WAVE|" + rows[0] + "|" + "|".join(f + ["0"] * (6 - len(f))))
    return out


# ---------- 模型 ----------
def hourly(ticks):
    """[(t, min)] -> {小时序号: 最低价}。同一小时有多个点取中位数。"""
    by = {}
    for t, p in ticks:
        if p and p > 0:
            by.setdefault(int(t) // HOUR, []).append(p)
    return {h: statistics.median(v) for h, v in by.items()}


def _local_hour(h):
    return time.localtime(h * HOUR).tm_hour


def _mad(xs):
    m = statistics.median(xs)
    return 1.4826 * statistics.median(abs(x - m) for x in xs)


def fit(hp, upto=None, level_hours=72, min_hours=60):
    """hp: {小时序号: 价}。只用 upto（含）之前的点。数据不够返回 None。"""
    hs = sorted(h for h in hp if upto is None or h <= upto)
    if len(hs) < min_hours:
        return None
    logp = {h: math.log(hp[h]) for h in hs}

    def level(h):                                      # 过去 level_hours 小时的中位数（含自己）
        win = [logp[x] for x in hs if h - level_hours < x <= h]
        return statistics.median(win)

    lv = {h: level(h) for h in hs}
    rel = {h: logp[h] - lv[h] for h in hs}
    raw, cnt = [0.0] * 24, [0] * 24
    buckets = {}
    for h in hs:
        buckets.setdefault(_local_hour(h), []).append(rel[h])
    for k, v in buckets.items():
        raw[k], cnt[k] = statistics.median(v), len(v)
    shr = [raw[k] * cnt[k] / (cnt[k] + 3.0) for k in range(24)]          # 样本少的小时往 0 收
    season = [(shr[(k - 1) % 24] + 2 * shr[k] + shr[(k + 1) % 24]) / 4 for k in range(24)]
    mean = sum(season) / 24
    season = [s - mean for s in season]
    res = {h: rel[h] - season[_local_hour(h)] for h in hs}
    sigma = max(_mad(list(res.values())), 0.01)
    pairs = [(res[h - 1], res[h]) for h in hs if h - 1 in res]
    phi = 0.0
    if len(pairs) >= 20:
        sxx = sum(a * a for a, _ in pairs)
        phi = max(0.0, min(0.98, sum(a * b for a, b in pairs) / sxx)) if sxx > 0 else 0.0
    last = hs[-1]
    near = [logp[x] for x in hs if last - 24 < x <= last]               # 走势：最近一天的中位数 比 再往前两天的中位数
    far = [logp[x] for x in hs if last - 72 < x <= last - 24]
    trend = statistics.median(near) - statistics.median(far) if len(near) >= 6 and len(far) >= 12 else 0.0
    return dict(last=last, level=lv[last], season=season, resid=res[last], sigma=sigma, phi=phi, trend=trend,
                price=hp[last], hours=len(hs), days=len({time.strftime("%j", time.localtime(h * HOUR)) for h in hs}))


def forecast(m, k):
    """k 小时后的预测价（铜）。"""
    return math.exp(m["level"] + m["season"][_local_hour(m["last"] + k)] + (m["phi"] ** k) * m["resid"])


TREND_STOP = -0.10        # 最近一天比前两天便宜一成以上 = 在往下走，不是波动


def signal(m, cut=0.05, min_edge=0.08, horizon=24, trend_stop=TREND_STOP):
    """返回 dict(verdict, edge, sell_in, sell_hour, sell_price, z, ...)。verdict: 买 / 卖点 / 等。"""
    path = [forecast(m, k) for k in range(1, horizon + 1)]
    k_hi = max(range(horizon), key=lambda i: path[i])
    k_lo = min(range(horizon), key=lambda i: path[i])
    edge = path[k_hi] * (1 - cut) / m["price"] - 1
    z = m["resid"] / m["sigma"]
    here = m["season"][_local_hour(m["last"])]
    verdict = "等"
    # 两种买法：1) 明显偏低（比正常低一个标准差以上），等它回去；2) 正处在每天的低谷——这一条要攒够两周数据才启用：
    #    2026-11-14 拿第一周的真实数据回测，光凭"钟点"买的不赚钱，只有"明显偏低"那一种比随便买强
    wave_ok = m["days"] >= SEASON_MIN_DAYS and here <= min(m["season"]) * 0.6
    if edge >= min_edge and (z <= -1.0 or wave_ok):
        # 新服的高级材料一周跌掉八九成（魔暴龙皮 6.5 金 → 42 银），"比水位低"只是水位还没跟上，接了就是接飞刀
        verdict = "跌势" if m.get("trend", 0.0) < trend_stop else "买"
    elif m["price"] >= path[k_hi] * 0.97 and (z >= 0.5 or here >= max(m["season"]) * 0.6):
        verdict = "卖点"
    return dict(verdict=verdict, edge=edge, z=z, trend=m.get("trend", 0.0), sell_in=k_hi + 1, sell_hour=_local_hour(m["last"] + k_hi + 1),
                sell_price=path[k_hi], buy_in=k_lo + 1, buy_hour=_local_hour(m["last"] + k_lo + 1), buy_price=path[k_lo])


def describe(m, cut=0.05):
    s = m["season"]
    lo, hi = min(range(24), key=lambda k: s[k]), max(range(24), key=lambda k: s[k])
    amp = math.exp(s[hi] - s[lo]) - 1
    half = math.log(0.5) / math.log(m["phi"]) if 0 < m["phi"] < 1 else 0.0
    return dict(low_hour=lo, high_hour=hi, amp=amp, net_amp=(1 + amp) * (1 - cut) - 1, sigma=m["sigma"],
                half_life=half, level=math.exp(m["level"]))


def backtest(hp, cut=0.05, min_edge=0.08, level_hours=72, min_hours=60, hold_max=24, trend_stop=TREND_STOP):
    """逐小时往前走：只用当时已有的数据拟合，出"买"就按当时最低价买，到预测的卖点按那时的最低价卖、扣抽成。
    同一时间只持有一笔。返回 dict(n, win, mean, median, base)；base = 不看信号、随便哪个小时买、同样拿到卖点的平均收益。"""
    hs = sorted(hp)
    trades, base, busy_until = [], [], -1
    for h in hs:
        m = fit(hp, upto=h, level_hours=level_hours, min_hours=min_hours)
        if not m:
            continue
        sg = signal(m, cut, min_edge, hold_max, trend_stop)
        exit_h = next((x for x in range(h + sg["sell_in"], h + sg["sell_in"] + 4) if x in hp), None)   # 那个小时没数据就顺延，最多 3 小时
        if exit_h is None:
            continue
        ret = hp[exit_h] * (1 - cut) / hp[h] - 1
        base.append(ret)
        if sg["verdict"] == "买" and h > busy_until:
            trades.append(ret)
            busy_until = exit_h
    if not base:
        return None
    return dict(n=len(trades), win=sum(1 for r in trades if r > 0), mean=statistics.mean(trades) if trades else 0.0,
                median=statistics.median(trades) if trades else 0.0, base=statistics.mean(base), tested=len(base))


REF_DAYS, REF_MIN_HOURS = 7, 24


def long_ref(db, now):
    """每种货最近 7 天的长期平时价：按小时取中位，再对各小时取中位。至少 24 个小时、跨两天才给。
    游戏里的"买断低价段"只看得到最近一天的扫描，有人把价临时拉高几个小时（2026-11-28 铜铀云母 2 金 → 7.5 金，
    2026-11-29 时令鱼排 2 银 → 10 银）它就把拉高后的价当成平时价、把 5 金 / 4.8 银的货当便宜货买下来。这个数给它当封顶。"""
    by = {}
    for iid, t, p in db.execute("SELECT item_id, t, min FROM wave_ticks WHERE t >= ? AND min > 0", (now - REF_DAYS * 86400,)):
        by.setdefault(iid, []).append((t, p))
    out = {}
    for iid, ticks in by.items():
        hp = hourly(ticks)
        if len(hp) >= REF_MIN_HOURS and len({h // 24 for h in hp}) >= 2:
            out[iid] = int(statistics.median(hp.values()))
    return out


def analyze(cfg, db, now=None):
    """对名单里每种货建模。返回 {at, items: [...]}，按"现在该不该动"排序，并写到 data/wave.json。"""
    db.executescript(SCHEMA)
    st, now = settings(cfg), int(now or time.time())
    cut = cfg["strategy"]["ah_cut"]
    out = []
    mats = {int(i) for i in st.get("mats") or []}
    for it in db.execute("SELECT * FROM wave_items ORDER BY turnover DESC").fetchall():
        if mats and it["item_id"] not in mats:
            continue
        ticks = db.execute("SELECT t, min FROM wave_ticks WHERE item_id=? ORDER BY t", (it["item_id"],)).fetchall()
        hp = hourly([(r["t"], r["min"]) for r in ticks])
        m = fit(hp, level_hours=st["level_hours"], min_hours=st["min_hours"])
        if not m:
            continue
        sg, ds = signal(m, cut, st["min_edge"]), describe(m, cut)
        bt = backtest(hp, cut, st["min_edge"], st["level_hours"], st["min_hours"])
        age = (now - m["last"] * HOUR) / HOUR
        # 游戏里两小时内亲眼看过挂单的：最低价那一档只有几件的话，"买"要按"买 20 件的均价"重算，不够赚就降成"等"
        dp = db.execute("SELECT * FROM wave_depth WHERE item_id=? AND t>=? ORDER BY t DESC LIMIT 1", (it["item_id"], now - 2 * HOUR)).fetchone()
        depth = None
        if dp:
            depth = dict(q0=dp["q0"], d20=dp["d20"], d200=dp["d200"], t=dp["t"])
            if dp["d20"]:
                depth["edge20"] = sg["sell_price"] * (1 - cut) / dp["d20"] - 1
                if sg["verdict"] == "买" and depth["edge20"] < st["min_edge"]:
                    sg["verdict"], sg["thin"] = "等", True
        sg["depth"] = depth
        own = db.execute("SELECT COUNT(*) AS n FROM wave_ticks WHERE item_id=? AND src='game'", (it["item_id"],)).fetchone()["n"]
        out.append(dict(item_id=it["item_id"], name=it["name"] or database.item_name(db, it["item_id"]), turnover=it["turnover"],
                        price=m["price"], hours=m["hours"], days=m["days"], age_hours=round(age, 1), own_points=own,
                        stale=age > 3, season=[round(x, 4) for x in m["season"]], phi=round(m["phi"], 4), **sg, **ds, backtest=bt))
    order = {"买": 0, "卖点": 1, "等": 2, "跌势": 3}
    out.sort(key=lambda r: (r["stale"], order[r["verdict"]], -r["edge"]))
    res = dict(at=now, market=cfg["market"]["id"], items=out, ref=long_ref(db, now), mats=sorted(mats))
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(res, ensure_ascii=False), encoding="utf-8")
    return res


def load():
    """上一次 analyze 的结果（没有就 None）。"""
    try:
        return json.loads(OUT.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def tick(cfg, db, now=None):
    """采一轮 + 重算模型。给自动循环用。"""
    note = collect(cfg, db, now=now)
    res = analyze(cfg, db, now=now)
    buys = [r for r in res["items"] if r["verdict"] == "买" and not r["stale"]]
    return note + f"；建模 {len(res['items'])} 种，现在偏低可买 {len(buys)} 种" + \
        ("：" + "、".join(f"{r['name']}（{r['price']:.0f}铜，预计 {r['sell_hour']} 点前后 {r['sell_price']:.0f}铜，扣费后 +{r['edge']*100:.0f}%）"
                        for r in buys[:5]) if buys else "")


def _on_wire(db, cfg, msg):                      # 登记在 quant/inbox.py：游戏里扫完大宗货，不等重载就送到
    got = ingest_game(db, wire_lines(msg.body))
    if got:
        analyze(cfg, db)
    return f"游戏里刚扫的大宗货行情 #{msg.seq}：{got} 个新点" + ("，模型已重算" if got else "（已经有了，没重复算）")
