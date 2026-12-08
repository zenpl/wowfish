"""游戏里的买卖流水搬到电脑上。

插件每记一笔（买入、上架、卖出、流拍……）就通过像素通道发出来（类型 LEDGER；自动买入/上架的操作日志是 TRADE），
这边按"第几条"入库。以前这些只存在游戏里，重载界面才落盘，电脑端根本不看；现在随时能查。
存盘文件里也有同一份流水，重载时会拿它兜底补齐——两边的"第几条"是同一个编号（游戏里那张表只往后加，不删不改），所以不会重复。

这里只存原始流水和按类型的汇总，不推算盈亏：哪笔卖出对应哪笔买入，游戏里的账本页有完整的规则，这边不另搞一套。
"""
import re
import time

SCHEMA = """
CREATE TABLE IF NOT EXISTS game_ledger (
    book TEXT NOT NULL,        -- ledger = 买卖流水；trade = 自动买入/上架的操作日志
    idx INTEGER NOT NULL,      -- 游戏里那张表的第几条（从 1 数）
    t INTEGER, kind TEXT, item_id INTEGER, suffix INTEGER, qty INTEGER, amount INTEGER, name TEXT, extra TEXT,
    line TEXT NOT NULL, src TEXT NOT NULL,                  -- src: wire = 像素通道实时送来；saved = 存盘文件补的
    PRIMARY KEY (book, idx)
);
CREATE INDEX IF NOT EXISTS game_ledger_t ON game_ledger(t);
"""
BOOKS = {"LEDGER": "ledger", "TRADE": "trade"}


def _fields(book, line):
    """流水 "时间|类型|物品|后缀|件数|金额|名字|备注"；操作日志 "时间|类型|物品|后缀|价|目标价|名字"（件数记 1，目标价放备注）。"""
    f = line.split("|")
    try:
        if book == "ledger":
            return int(f[0]), f[1], int(f[2]), int(f[3]), int(f[4]), int(f[5]), f[6] if len(f) > 6 else "", "|".join(f[7:])
        return int(f[0]), f[1], int(f[2]), int(f[3]), 1, int(f[4]), "|".join(f[6:]), f[5]
    except (ValueError, IndexError):
        return None


def store(db, book, rows, src):
    """rows: [(第几条, 原始行)]。返回新增的条数。同一条再来一次不重复记；内容对不上的（不该发生）以存盘文件为准。"""
    db.executescript(SCHEMA)
    n = 0
    for idx, line in rows:
        f = _fields(book, line)
        if not f:
            continue
        had = db.execute("SELECT line, src FROM game_ledger WHERE book=? AND idx=?", (book, idx)).fetchone()
        if had and (had[0] == line or src != "saved"):
            continue
        db.execute("INSERT OR REPLACE INTO game_ledger VALUES(?,?,?,?,?,?,?,?,?,?,?,?)", (book, idx) + f + (line, src))
        n += 0 if had else 1
    db.commit()
    return n


def saved_array(text, key):
    """从存盘文件的文本里取出 ForeverQuantDB[key] 这个字符串数组。"""
    m = re.search(r'^\s*\["' + re.escape(key) + r'"\] = \{\s*$', text, re.M)
    if not m:
        return []
    out = []
    for raw in text[m.end():].split("\n"):
        s = raw.strip()
        if s.startswith("}"):
            break
        g = re.match(r'^"((?:[^"\\]|\\.)*)",?\s*(?:--.*)?$', s)
        if g:
            out.append(re.sub(r"\\(.)", r"\1", g.group(1)))
    return out


def saved_base(text, key):
    """游戏里那张表前面已经裁掉了多少条（插件封顶时记的 ledgerBase / tradeBase）。"""
    m = re.search(r'^\s*\["' + re.escape(key) + r'"\] = (\d+),', text, re.M)
    return int(m.group(1)) if m else 0


def import_saved(db, text):
    return store(db, "ledger", list(enumerate(saved_array(text, "ledger"), saved_base(text, "ledgerBase") + 1)), "saved") + \
        store(db, "trade", list(enumerate(saved_array(text, "tradeLog"), saved_base(text, "tradeBase") + 1)), "saved")


def _on_wire(db, cfg, msg):                      # 登记在 quant/inbox.py。正文每行 "第几条<TAB>原始行"
    rows = []
    for r in msg.body.split("\n"):
        i, _, line = r.partition("\t")
        if i.isdigit() and line:
            rows.append((int(i), line))
    got = store(db, BOOKS[msg.kind], rows, "wire")
    last = _fields(BOOKS[msg.kind], rows[-1][1]) if rows else None
    return f"{len(rows)} 条流水（新 {got} 条）" + (f"，最后一条：{last[1]} {last[6]} {money(last[5])}" if last else "")


def money(c):
    c = int(c or 0)
    g, s, k = c // 10000, c // 100 % 100, c % 100
    return (f"{g}金" if g else "") + (f"{s}银" if s or g else "") + (f"{k}铜" if k and not g else "") or "0"


def report(db, days=1, tail=15, now=None):
    db.executescript(SCHEMA)
    now = int(now or time.time())
    lt = time.localtime(now)
    since = int(time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday, 0, 0, 0, 0, 0, -1))) - (days - 1) * 86400
    tot = db.execute("SELECT book, COUNT(*), MAX(idx) - MIN(idx) + 1, MAX(t), SUM(src='wire') FROM game_ledger GROUP BY book").fetchall()
    if not tot:
        return "电脑上还没有流水：游戏里买卖一笔（像素通道会送来），或者重载一次界面。"
    out = []
    for book, n, top, last, wired in tot:
        miss = top - n
        out.append(f"{'买卖流水' if book == 'ledger' else '自动操作日志'}：共 {n} 条，最后一条 {time.strftime('%m-%d %H:%M:%S', time.localtime(last or 0))}，"
                   f"其中 {wired or 0} 条是像素通道实时送来的" + (f"；中间缺 {miss} 条（下次重载界面会补上）" if miss else ""))
    out.append(f"\n{'今天' if days == 1 else f'最近 {days} 天'}的买卖流水，按类型（金额是游戏里记的原数，不是盈亏）：")
    for kind, n, qty, amt in db.execute("SELECT kind, COUNT(*), SUM(qty), SUM(amount) FROM game_ledger WHERE book='ledger' AND t>=? "
                                        "GROUP BY kind ORDER BY COUNT(*) DESC", (since,)):
        out.append(f"  {kind:<10}{n:>5} 条{qty or 0:>6} 件  金额合计 {money(amt)}")
    out.append(f"\n最后 {tail} 条：")
    for t, kind, qty, amt, name, extra, src in reversed(db.execute(
            "SELECT t, kind, qty, amount, name, extra, src FROM game_ledger WHERE book='ledger' ORDER BY idx DESC LIMIT ?", (tail,)).fetchall()):
        out.append(f"  {time.strftime('%m-%d %H:%M:%S', time.localtime(t))} {kind:<9}{name} ×{qty} {money(amt)}"
                   + (f"  [{extra}]" if extra else "") + ("" if src == "wire" else "  (存盘补)"))
    return "\n".join(out)
