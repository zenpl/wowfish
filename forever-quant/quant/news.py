"""订阅魔兽新闻和攻略：定时读几个公开的 RSS / Atom 源，留下和 Forever 有关的，标出提到了我们在盯的哪些大宗货。

为什么要看：热门货会被当成"赚钱经验"写出来，看的人多了就带动市场；版本改动也会直接改变材料的来源和用途。
这里只做"读到了什么、提到了哪些货"，不据此自动买卖——一篇文章提到某个货，是涨是跌要人来判断。

源在 config.toml 的 [news] feeds 里配；默认是 Wowhead 新闻和 r/woweconomy。每 interval_hours 小时读一次，不带任何个人信息。
"""
import re
import time
import urllib.request
import xml.etree.ElementTree as ET
from email.utils import parsedate_to_datetime
from datetime import datetime

SCHEMA = """
CREATE TABLE IF NOT EXISTS news (
    url TEXT PRIMARY KEY, feed TEXT NOT NULL, title TEXT NOT NULL, summary TEXT NOT NULL DEFAULT '',
    published INTEGER NOT NULL DEFAULT 0, fetched INTEGER NOT NULL,
    goods TEXT NOT NULL DEFAULT ''                         -- 提到的在盯的大宗货，逗号分隔
);
CREATE TABLE IF NOT EXISTS news_state (feed TEXT PRIMARY KEY, fetched INTEGER NOT NULL, note TEXT NOT NULL DEFAULT '');
"""
DEFAULT_FEEDS = ["https://www.wowhead.com/news/rss/all", "https://www.reddit.com/r/woweconomy/.rss"]
AGENT = "feed-reader/0.1"
ATOM = "{http://www.w3.org/2005/Atom}"


def settings(cfg):
    n = (cfg or {}).get("news", {})
    return {"feeds": n.get("feeds", DEFAULT_FEEDS), "interval_hours": n.get("interval_hours", 6),
            "must": [w.lower() for w in n.get("must", ["forever"])]}


def _fetch(url):
    req = urllib.request.Request(url, headers={"User-Agent": AGENT})
    with urllib.request.urlopen(req, timeout=30) as r:
        return r.read()


def _text(s):
    """去掉 HTML 标签和多余空白。"""
    s = re.sub(r"<[^>]+>", " ", s or "")
    for a, b in (("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", '"'), ("&#39;", "'"), ("&nbsp;", " ")):
        s = s.replace(a, b)
    return re.sub(r"\s+", " ", s).strip()


def _when(s):
    if not s:
        return 0
    try:
        return int(parsedate_to_datetime(s).timestamp())             # RSS：Mon, 16 Nov 2026 08:00:00 +0000
    except (TypeError, ValueError):
        pass
    try:
        return int(datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp())      # Atom：2026-11-16T08:00:00+00:00
    except ValueError:
        return 0


def parse(body):
    """RSS 2.0 或 Atom -> [{url, title, summary, published}]。"""
    root = ET.fromstring(body)
    out = []
    for it in root.iter("item"):                                     # RSS
        out.append({"url": (it.findtext("link") or "").strip(), "title": _text(it.findtext("title")),
                    "summary": _text(it.findtext("description"))[:600], "published": _when(it.findtext("pubDate"))})
    for it in root.iter(ATOM + "entry"):                             # Atom（reddit）
        link = it.find(ATOM + "link")
        out.append({"url": (link.get("href") if link is not None else "") or "", "title": _text(it.findtext(ATOM + "title")),
                    "summary": _text(it.findtext(ATOM + "content") or it.findtext(ATOM + "summary"))[:600],
                    "published": _when(it.findtext(ATOM + "updated") or it.findtext(ATOM + "published"))})
    return [e for e in out if e["url"] and e["title"]]


def mentions(text, names):
    """文字里提到了哪些货（整词匹配，不分大小写）。names：{item_id: 名字}。"""
    low = text.lower()
    return [n for n in dict.fromkeys(names.values()) if n and re.search(r"(?<![a-z])" + re.escape(n.lower()) + r"s?(?![a-z])", low)]


def goods_names(db):
    try:
        return {i: n for i, n in db.execute("SELECT item_id, name FROM wave_items")}
    except Exception:
        return {}


def collect(cfg, db, now=None, fetch=None, force=False):
    """读一轮。只留提到 must 里任何一个词（默认 forever）的条目。返回一句话的结果和新条目的列表。"""
    db.executescript(SCHEMA)
    st, now, fetch = settings(cfg), int(now or time.time()), fetch or _fetch
    names, fresh, notes = goods_names(db), [], []
    for feed in st["feeds"]:
        last = db.execute("SELECT fetched FROM news_state WHERE feed = ?", (feed,)).fetchone()
        if not force and last and now - last[0] < st["interval_hours"] * 3600 - 60:
            continue
        note = ""
        try:
            for e in parse(fetch(feed)):
                text = e["title"] + " " + e["summary"]
                if st["must"] and not any(w in text.lower() for w in st["must"]):
                    continue
                if db.execute("SELECT 1 FROM news WHERE url = ?", (e["url"],)).fetchone():
                    continue
                e["goods"], e["feed"] = mentions(text, names), feed
                db.execute("INSERT INTO news (url, feed, title, summary, published, fetched, goods) VALUES (?,?,?,?,?,?,?)",
                           (e["url"], feed, e["title"], e["summary"], e["published"], now, ",".join(e["goods"])))
                fresh.append(e)
        except Exception as err:                                     # 一个源挂了不影响别的；记下来，报告里能看到
            note = str(err)[:120]
            notes.append(f"{feed.split('/')[2]} 没读到（{note}）")
        db.execute("INSERT OR REPLACE INTO news_state (feed, fetched, note) VALUES (?,?,?)", (feed, now, note))
    db.commit()
    hot = [e for e in fresh if e["goods"]]
    msg = f"新条目 {len(fresh)} 条" + (f"，其中 {len(hot)} 条提到了在盯的货" if hot else "") + ("；" + "；".join(notes) if notes else "")
    return msg, fresh


def report(db, days=7, now=None):
    db.executescript(SCHEMA)
    now = int(now or time.time())
    rows = db.execute("SELECT published, fetched, title, url, goods, feed FROM news WHERE fetched > ? ORDER BY MAX(published, 1) DESC, fetched DESC",
                      (now - days * 86400,)).fetchall()
    bad = db.execute("SELECT feed, note FROM news_state WHERE note != ''").fetchall()
    if not rows:
        return "最近没有读到和 Forever 有关的新闻。" + ("".join(f"\n  {f} 上次没读到：{n}" for f, n in bad))
    hot = [r for r in rows if r[4]]
    lines = [f"最近 {days} 天读到 {len(rows)} 条和 Forever 有关的，{len(hot)} 条提到了在盯的大宗货。"]
    if hot:
        lines.append("\n提到在盯的货的：")
        for pub, got, title, url, goods, feed in hot:
            lines.append(f"  {time.strftime('%m-%d', time.localtime(pub or got))} [{goods}] {title}\n        {url}")
    lines.append("\n其余（最新 20 条）：")
    for pub, got, title, url, goods, feed in [r for r in rows if not r[4]][:20]:
        lines.append(f"  {time.strftime('%m-%d', time.localtime(pub or got))} {title}\n        {url}")
    lines += [f"\n{f} 上次没读到：{n}" for f, n in bad]
    return "\n".join(lines)
