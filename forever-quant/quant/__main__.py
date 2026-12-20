"""命令行入口:  python -m quant <命令>

  run        拉行情 + 生成建议 + 写入插件（日常用这一个）
  collect    只拉行情
  scan       只用库里最新行情生成建议
  gear       分析游戏内 /fq scan 扫到的随机后缀绿装（找错标的热门后缀）
  auto       一直开着：游戏里点「扫描拍卖行」并存盘后，自动分析并写回插件
  watch      只更新固定监控项（强效魔法杖这类买来分解的批量货源），不需要重新扫描
  show       显示最近一次建议
  buy / sell / writeoff / trades    记录和查看真实交易
  report     真实交易的绩效
  review     历史信号复盘（代理指标）
  install    把插件链接到游戏的 AddOns 目录
"""
import argparse
import os
import shutil
import sys
import time
from pathlib import Path

from . import backtest, collector, config, database, disenchant, export_lua, gear, goods, inbox, ledger, questiedb, risk, strategies, tod, watch, wave, blue as bluemod
from . import realized as real, guard, tags, news, blueguide, specrule, bluearmor, agentpolicy
from .config import gold


def _ts(t):
    return time.strftime("%m-%d %H:%M", time.localtime(t))


inbox.handler("WAVE")(wave._on_wire)
inbox.handler("SCAN")(gear._on_wire)
inbox.handler("LEDGER")(ledger._on_wire)
inbox.handler("TRADE")(ledger._on_wire)
inbox.handler("GOODS")(goods._on_wire)
inbox.handler("UNDER")(guard._on_wire)


def holdings(db):
    return {r["item_id"]: r["c"] for r in db.execute(
        "SELECT item_id, SUM(cost) c FROM trades WHERE status='HOLDING' GROUP BY item_id")}


def realized(db):
    r = db.execute("SELECT COALESCE(SUM(COALESCE(proceeds,0)-cost-fees),0) p FROM trades "
                   "WHERE status IN ('SOLD','WRITTEN_OFF')").fetchone()
    return r["p"]


def cmd_collect(cfg, db, a):
    sid, msg = collector.collect(cfg, db, force=a.force)
    print(msg)
    return sid


def cmd_scan(cfg, db, a):
    s, market = cfg["strategy"], cfg["market"]["id"]
    snap = database.latest_snapshot(db, market)
    if not snap:
        sys.exit("库里还没有行情，先运行 collect")
    age_h = (time.time() - snap["captured_at"]) / 3600
    print(f"市场 {market}，行情时间 {_ts(snap['captured_at'])}（{age_h:.1f} 小时前）")
    if age_h > s["max_snapshot_age_hours"]:
        print(f"行情超过 {s['max_snapshot_age_hours']} 小时，太旧，不出信号。")
        return
    rows = db.execute("SELECT * FROM quotes WHERE snapshot_id=?", (snap["id"],)).fetchall()
    cands = strategies.scan_flips(rows, s)
    max_px = cfg["capital"]["max_per_trade"]
    cands = [c for c in cands if c.buy_price <= max_px]     # 买不起的不用查
    print(f"{len(rows)} 个物品中粗筛出 {len(cands)} 个买得起的候选", end="")
    top, refined = cands[: cfg["api"]["detail_top_n"]], []
    if not a.offline:
        print(f"，对日销最高的 {len(top)} 个用历史最低价复核……")
        for c in top:
            try:
                d = collector.fetch_detail(cfg, db, c.item_id)
                c = strategies.refine_with_series(c, d, s)
            except Exception as e:           # 单个物品失败不影响整体；没复核过的不出
                print(f"  明细拉取失败 item {c.item_id}: {e}")
                c = None
            if c:
                refined.append(c)
            time.sleep(0.4)
        if a.disenchant:
            try:
                for op in collector.fetch_disenchant(cfg).get("opportunities", []):
                    c = strategies.evaluate_disenchant(op, s)
                    if c:
                        db.execute("INSERT INTO items(item_id,name,quality) VALUES(?,?,?) "
                                   "ON CONFLICT(item_id) DO UPDATE SET name=excluded.name",
                                   (c.item_id, op["item"].get("name"), op["item"].get("quality")))
                        refined.append(c)
            except Exception as e:
                print(f"拆解数据拉取失败: {e}")
    else:
        print("\n离线模式无法用历史最低价复核，粗筛结果不可靠，不出建议。")
        refined = []
    refined.sort(key=lambda c: c.score, reverse=True)
    orders, left = risk.allocate(refined, cfg, holdings(db), realized(db))
    now = int(time.time())
    db.execute("DELETE FROM signals WHERE snapshot_id=?", (snap["id"],))
    for o in orders:
        c = o.cand
        db.execute("INSERT OR REPLACE INTO signals(snapshot_id,item_id,generated_at,strategy,buy_price,"
                   "target_price,max_quantity,expected_profit,score) VALUES(?,?,?,?,?,?,?,?,?)",
                   (snap["id"], c.item_id, now, c.strategy, c.buy_price, c.target_price,
                    o.quantity, o.expected_profit, c.score))
    db.commit()
    names = {o.cand.item_id: database.item_name(db, o.cand.item_id) for o in orders}
    path = export_lua.export(orders, names, market, now, snap["captured_at"], agent=agentpolicy.load())
    print_orders(orders, names, left)
    print(f"\n已写入插件数据: {path}\n游戏里 /reload 后输入 /fq 查看。买之前必须在拍卖行核对实时价格。")
    print("Prices from AHledger — https://ahledger.com")


def print_orders(orders, names, left=None, criteria=None):
    if not orders:
        print("\n这次没有通过全部过滤条件的机会。这很正常，不要为了交易而放宽条件。")
        print(criteria or "（判断标准：现在的最低价要比该物品自己平时的最低价低 20% 以上，且扣完抽成每件净赚 1 银以上。）")
        return
    print(f"\n{'#':>2} {'星级':<4} {'物品':<28} {'最高买价':>11} {'目标卖价':>11} {'最多买':>4} {'每件净利':>10} {'利润上限':>11} {'ROI':>5} {'日销':>6} {'分':>5}")
    for i, o in enumerate(orders, 1):
        c = o.cand
        is_gear = c.strategy in ("GEAR", "EFFECT")
        stars = "★" * getattr(c, "stars", 0) if is_gear else c.strategy[:5]
        m = config.silver if is_gear else gold            # 装备按银计价，舍掉铜的零头
        print(f"{i:>2} {stars:<6} {(c.name or names[c.item_id])[:28]:<30} {m(c.buy_price):>12} {m(c.target_price):>12} "
              f"{o.quantity:>5} {m(c.unit_profit):>11} {m(o.expected_profit):>12} {c.roi*100:>4.0f}% {c.sold_per_day:>6.1f} {c.score:>5.1f}")
        if getattr(c, "reason", ""):
            print(f"      理由：{c.reason}")
        for n in c.notes:
            print(f"      ! {n}")
    cost = sum(o.cost for o in orders)
    print(f"\n若全部按最高买价买满：占用 {gold(cost)}，利润上限 {gold(sum(o.expected_profit for o in orders))}"
          + (f"，剩余可用预算 {gold(left)}" if left is not None else ""))
    print("注意：数据源只给最低价，不给这个价位有多少件。'最多买'是资金和销量允许的上限，"
          "实际能按此价买到的往往只有一两件，利润上限通常达不到。")


def cmd_gear(cfg, db, a):
    path = Path(a.file) if a.file else gear.find_saved_variables(cfg)
    if not path or not path.exists():
        sys.exit("找不到插件存盘文件。先在游戏里打开拍卖行输入 /fq scan，扫完后 /reload。")
    added = gear.import_scans(db, gear.parse_scans(gear.parse_log(path.read_text(encoding="utf-8", errors="replace"))))
    print(f"读取 {path.name}（{_ts(path.stat().st_mtime)} 存盘），新导入 {added} 次扫描")
    gear.learn_suffix_labels(db)
    scans = gear.latest_scans(db, 20)
    if not scans:
        sys.exit("库里没有完整的扫描。")
    cur = scans[0]
    rows = gear.load(db, cur["id"])
    age_h = (time.time() - cur["scanned_at"]) / 3600
    suffixed = [r for r in rows if r["label"]]
    print(f"最新扫描 {_ts(cur['scanned_at'])}（{age_h:.1f} 小时前）：{len(rows)} 条有一口价的绿装挂单，其中带后缀 {len(suffixed)} 条")
    prem = gear.suffix_premium(rows)
    sold = None
    older = [s for s in scans[1:] if cur["scanned_at"] - s["scanned_at"] >= 1800]
    if older:
        gap = cur["scanned_at"] - older[0]["scanned_at"]
        sold = gear.sell_through(gear.load(db, older[0]["id"]), rows, gap)
        print(f"和 {gap/3600:.1f} 小时前的扫描对比，得到走货数据（在售减少量，含过期和撤单）")
    else:
        print("还没有相隔 30 分钟以上的两次扫描：能看挂价分布，还看不出哪些后缀真的卖得动。隔 1~3 小时再扫一次。")
    print("\n各后缀的挂价溢价（单子价格 ÷ 同一件装备所有后缀的中位价；样本 ≥ 8）")
    table = sorted(((k, v) for k, v in prem.items() if v[1] >= 8), key=lambda kv: -kv[1][0])
    shown = table if len(table) <= 30 else table[:18] + [None] + table[-10:]
    for entry in shown:
        if entry is None:
            print("   …"); continue
        (kd, label), (m, n) = entry
        st = (sold or {}).get((kd, label))
        extra = f"  在售减少 {st[0]}/{st[1]}" if st and st[1] else ""
        print(f"   {kd:<4} {label:<22} ×{m:>4.2f}  ({n} 单){extra}")
    hits, checked, unknown = gear.vendor_arbitrage(db, cur["id"])
    print("\n低于商人收购价的挂单（买来直接卖店，不用再上拍卖行）")
    if checked is None:
        print("   这次扫描没有做商人价比对（旧版插件扫的）。")
    else:
        print(f"   比对了 {checked} 条全品类行情" + (f"，另有 {unknown} 条查不到商人价" if unknown else "")
              + f"，低于收购价的 {len(hits)} 条" + ("：" if hits else "。"))
        for h in hits[:a.top]:
            print(f"   {h['name'][:26]:<28} 最低 {gold(h['min_price']):>10} | 商人收 {gold(h['vendor_price']):>10} | "
                  f"每件赚 {gold(h['profit']):>9} | 该物品在售 {h['quantity']} 件")
        if hits:
            print("   注意：只能确定这个价位至少有 1 件；买之前在拍卖行确认一口价，并确认物品能卖给商人。")
    spd = {}
    snap = database.latest_snapshot(db, cfg["market"]["id"])
    if snap:
        spd = {r["item_id"]: r["sold_per_day"] for r in db.execute(
            "SELECT item_id, sold_per_day FROM quotes WHERE snapshot_id=?", (snap["id"],))}
    vdb = None
    try:
        if questiedb.toc_path(cfg).exists():
            vdb = questiedb.VendorDB(cfg)
    except Exception as e:
        print(f"读取 QuestieDB 失败（{e}），无法判断哪些配方商人有卖")
    # 配方：只看掉落的（两边商人都不卖的），在拍卖行低买高卖。商人买得到的不再跟（玩家 2026-11-20 定的）。
    recs = []
    n_rec = db.execute("SELECT COUNT(*) c FROM recipes WHERE scan_id=?", (cur["id"],)).fetchone()["c"]
    if vdb and snap:
        def _detail(iid):
            time.sleep(0.15)
            return collector.fetch_detail(cfg, db, iid)
        try:
            from . import profdb
            recs, n_vendor, n_wait = gear.recipe_drops(db, cur["id"], snap["id"], cfg["strategy"], vdb, _detail, skill=profdb.recipe_skill(cfg))
            print(f"\n掉落配方（拍卖行低买高卖）：在售配方 {n_rec} 种，其中商人有卖的 {n_vendor} 种不看；掉落的里一周中位价 1 金以上、日销 1 张以上、有一周行情的 {len(recs)} 种"
                  + (f"；另有 {n_wait} 种这次没拉到行情（一次最多拉 100 种，或者行情站拒了），下一轮接着拉" if n_wait else ""))
            print(f"   {'配方':<28}{'专业':<5}{'现在最低':>10}{'进货线':>10}{'平时卖':>10}{'净赚':>10}{'在售':>5}{'日销':>7}  结论")
            for r in recs[:a.top]:
                print(f"   {r['name'][:26]:<28}{r['profession']:<5}{gold(r['min_price']):>11}{gold(r['low']):>11}{gold(r['typ']):>11}{gold(r['net']):>11}{r['quantity']:>5}{r['sold_per_day']:>7.1f}  {r['verdict']}")
        except Exception as e:
            print(f"掉落配方分析跳过：{e}")
    else:
        print("\n掉落配方：没有 QuestieDB（分不出哪些是商人卖的）或没有行情快照，这次不出配方。")
    de_ops, de_export = [], None
    try:
        mats, mats_at = collector.fetch_materials(cfg)
        de_export = dict(brackets=disenchant.BRACKETS, mats=mats,
                         excluded=(cfg.get("disenchant") or {}).get("not_disenchantable") or [],
                         verified=(cfg.get("disenchant") or {}).get("verified") or [])
        de_cfg = cfg.get("disenchant") or {}
        de_ops, de_table, de_stats = disenchant.scan(rows, mats, cfg["strategy"],
                                                     excluded=de_cfg.get("not_disenchantable") or [],
                                                     verified=de_cfg.get("verified") or [])
        print(f"\n分解套利（买绿装 → 分解 → 卖材料；需要附魔专业）：材料行情 {mats_at}")
        print("   每档的分解期望净值 = 买入价低于它才不亏（材料按当前最低价让 3% 卖，已扣 5% 抽成；卖不动的材料按 0 算）")
        print(f"   {'类型':<4}{'物品等级':<8}{'期望净值':>10}  {'主要来源':<14}{'划算/在售':>10}  卖不动的材料")
        for (kd, br), (net, main, dead) in sorted(de_table.items(), key=lambda kv: (kv[0][0], int(kv[0][1].split('-')[0]))):
            ok, total = de_stats.get((kd, br), (0, 0))
            print(f"   {kd:<4}{br:<10}{gold(net):>11}  {main:<16}{ok:>5}/{total:<5} {'、'.join(dead)}")
        print(f"   划算的（每件净赚 ≥ {gold(cfg['strategy'].get('min_unit_profit', 0))} 且利润率 ≥ {cfg['strategy']['min_roi']*100:.0f}%）共 {len(de_ops)} 件" + ("，前几名：" if de_ops else "。"))
        for o in de_ops[:a.top]:
            tag = "已实测" if o["verified"] else "未验证能否分解"
            print(f"   {o['name'][:24]:<26} {o['kind']} 等级{o['level']:<3} 买 {gold(o['price']):>10} | 期望到手 {gold(o['net']):>10} | 净赚 {gold(o['profit']):>10} | 在售 {o['quantity']:<4} [{tag}]")
        if de_ops:
            print("   重要：有些物品游戏不允许分解（例如附魔师做的魔杖），这张表分辨不出来。标着「未验证」的，")
            print("   先只买一件试；确认能分解后把物品 ID 加进 config.toml 的 [disenchant] verified，不能分解就加进 not_disenchantable。")
            print("   期望值是大量分解的平均，单次结果随机。")
    except Exception as e:
        print(f"\n分解套利：拿不到材料行情（{e}），跳过。")
    watches = run_watch(cfg, db, rows)
    rule = specrule.load(cfg, cfg.get("gear_rule"))        # 谁想要什么属性：换成按天赋的权重（见 quant/specrule.py）
    if rule:
        cands = gear.find_by_rule(rows, cfg["strategy"], rule, sold, max_price=cfg["capital"]["max_per_trade"], prem=prem)
        rm = None
        try:                                   # 拿我们自己的成交校准：难卖的降级、目标价不超过自己的卖出价、利润按"最后能落袋多少"算
            rm, rown, _, _ = real.build(db, rule)
            n0, s3 = len(cands), sum(c.stars >= 3 for c in cands)
            cands = real.adjust(cands, rm, rown, real.attrs(db), rule, cfg["strategy"])
            if rm:
                print(f"\n实测校准：候选 {n0} → {len(cands)} 件，三星 {s3} → {sum(c.stars >= 3 for c in cands)} 件（详情 python -m quant realized）")
        except Exception as e:
            print(f"\n实测校准没做成（{e}），这次按模型原样出。")
        print("\n按规则推出的热门后缀（常识 = 输出优先；数据 = 挂价明显偏贵）：")
        for key, kind_name in (("leather", "皮甲"), ("cloth", "布甲"), ("mail", "锁甲"), ("weapon", "武器"), ("jewelry_cloak", "首饰披风")):
            hs = gear.hot_suffixes(rule, key, prem)
            by_basis = {}
            for label, why in hs.items():
                by_basis.setdefault(why, []).append(label[:-1] if label.endswith("之") else label)
            print(f"   {kind_name}: " + "；".join(f"{why}：{'、'.join(sorted(v))}" for why, v in sorted(by_basis.items())))
        stars = {kn: sorted(l[:-1] for l in (rule.get("suffix_stats") or {}) if gear.suffix_value(rule, k, l)[1] and l not in (rule.get("ignore") or []))
                 for k, kn in (("leather", "皮甲"), ("cloth", "布甲"), ("mail", "锁甲"))}
        print("   ★ 重点（同一角色最想要的属性占两个）：" + "；".join(f"{kn}：{'、'.join(v) or '无'}" for kn, v in stars.items())
              + "。不追踪：" + "、".join(rule.get("ignore") or []))
        effects = gear.find_effect_items(rows, cfg["strategy"], rule, max_price=cfg["capital"]["max_per_trade"])
        n_fx = sum(1 for r in rows if r.get("effect"))
        print(f"\n带特效的绿装：扫描里有 {n_fx} 条带特效文字" + ("（这次扫描是旧版插件做的，没有记特效；重扫一次才有）" if not n_fx else f"，其中明显便宜的 {len(effects)} 件"))
        cands = sorted(cands + effects, key=lambda c: (c.score, c.unit_profit), reverse=True)
        criteria = "（规则：热门后缀挂在这件装备的地板价附近，而同一件装备上别的热门后缀贵 3 倍以上；目标卖价 = 其中最便宜的再让 5%。）"
    else:
        cands = gear.find_mispriced(rows, cfg["strategy"], prem, sold)
        criteria = "（判断标准：后缀属于挂价偏高的那类，且这一单的价格不到同类型、同部位、同后缀、相近等级单子下四分位价的一半。）"
    if age_h > cfg["strategy"]["max_snapshot_age_hours"]:
        print(f"\n扫描已超过 {cfg['strategy']['max_snapshot_age_hours']} 小时，便宜单多半已被买走，不出绿装建议。")
        cands = []
    orders, left = risk.allocate(cands, cfg, holdings(db), realized(db))
    names = {o.cand.item_id: o.cand.name for o in orders}
    print(f"\n绿装后缀错标：符合规则的 {len(cands)} 条，按本金约束选出 {len(orders)} 条")
    print_orders(orders[:a.top], names, left, criteria)
    rule_export = None
    if rule:
        rule_export = dict(
            max_level=rule.get("max_level", 34), floor_ratio=rule.get("floor_ratio", 1.3), min_gap=rule.get("min_gap", 3.0),
            twink_min_req=rule.get("twink_min_req", 0), twink_max_req=rule.get("twink_max_req", -1),
            max_price=cfg["capital"]["max_per_trade"], min_level=rule.get("min_level", 0),
            min_unit_profit=max(cfg["strategy"].get("min_unit_profit", 0), rule.get("min_profit", 0)),
            effect_max_ratio=rule.get("effect_max_ratio", 0.5), min_roi=cfg["strategy"]["min_roi"],
            verified_max_price=rule.get("verified_max_price", 0), verified_floor_ratio=rule.get("verified_floor_ratio", rule.get("floor_ratio", 1.3)),
            verified_min_gap=rule.get("verified_min_gap", rule.get("min_gap", 3.0)), verified_gap=rule.get("verified_gap", 0),
            cheap_price=rule.get("cheap_price", 1000), cheap_bonus=rule.get("cheap_bonus", 8),
            twink_extra=[x for x in (rule.get("twink_extra") or []) if x not in (rule.get("ignore") or [])],
            uncertain=rule.get("uncertain") or [], confirmed=rule.get("confirmed") or [],
            highlight_bonus=rule.get("highlight_bonus", 15), hot_min_value=rule.get("hot_min_value", 0.5), comp_margin=rule.get("comp_margin", 0.15),
            alt_level_range=rule.get("alt_level_range", 3), scarcity_bonus=rule.get("scarcity_bonus", 10),
            premium_bonus=rule.get("premium_bonus", 12), effect_premium_ratio=rule.get("effect_premium_ratio", 0.7),
            effect_keywords=rule.get("effect_keywords") or [], tier={}, need={}, need_bonus=rule.get("need_bonus", 5),
            multi={}, multi_note={}, multi_n={}, role_short={}, premium_full_level=rule.get("premium_full_level", 34),
            nstats={l: len(v) for l, v in (rule.get("suffix_stats") or {}).items()}, boost=dict(rule.get("suffix_boost") or {}), stars_3=rule.get("stars_3", 85), stars_2=rule.get("stars_2", 55),
            stats_cn={l: gear.stats_cn(rule, l) for l in (rule.get("suffix_stats") or {})},
            hot={k: gear.hot_suffixes(rule, k, prem) for k in (rule.get("wearers") or {})},
            value={}, star={}, role={}, ok={}, role_key={}, role_value={},
            stats=rule.get("suffix_stats") or {})
    if rule_export:
        rule_export["ver"] = export_lua.rule_version(rule)
        # 实测指数（×100）：我们自己挂过 MIN_CELL 次以上的那些"类型 + 后缀"。插件扫货时拿它当成交验证（见 Core.lua 的 LiveCompute）
        try:
            rule_export["sell"] = real.sell_table(rm, rule)
        except Exception:
            pass
        labels = set(rule.get("suffix_stats") or {})
        for k in rule_export["hot"]:
            sv = {l: gear.suffix_value(rule, k, l) for l in labels}
            rule_export["value"][k] = {l: v[0] for l, v in sv.items() if v[2]}
            rule_export["star"][k] = {l: True for l, v in sv.items() if v[1]}
            rule_export["role"][k] = {l: gear.role_name(k, v[2]) for l, v in sv.items() if v[2]}
            rule_export["ok"][k] = {l: True for l in labels if gear.is_confirmed(rule, k, l)}
            rule_export["role_key"][k] = {l: v[2] for l, v in sv.items() if v[2]}
            rule_export["role_short"][k] = {l: gear.role_name(k, v[2], short=True) for l, v in sv.items() if v[2]}
            # 好词缀的需求强度（1 = 主属性级别，小于 1 = 副属性级别）
            rule_export["tier"][k] = {l: gear.premium_strength(rule, k, l) for l in labels if gear.is_premium(rule, k, l)}
            # 多职业需求：加分数和说明文字都在这里算好，插件直接用
            rule_export["multi"][k], rule_export["multi_note"][k], rule_export["multi_n"][k] = {}, {}, {}
            for l in labels:
                index, wants = gear.demand_index(rule, k, l)
                if len(wants) > 1:
                    rule_export["multi"][k][l] = round(min(rule.get("multi_role_cap", 15),
                                                           rule.get("multi_role_bonus", 10) * sum(v for _, v in wants[1:])), 1)
                    rule_export["multi_n"][k][l] = len(wants)
                    rule_export["multi_note"][k][l] = gear.wants_note(k, index, wants)
            # 特定需求属性：导出成字符串（比如 "int"），插件里用它判断替代品是否也带
            rule_export["need"][k] = {l: "+".join(sorted(gear.needed_stats(rule, k, l))) for l in labels if gear.needed_stats(rule, k, l)}
        for role in (rule.get("roles") or {}):          # 每个职业下各后缀的价值：找替代品时要按同一个职业比
            rule_export["role_value"][role] = {l: gear.role_value(rule, role, l)[0] for l in labels}
    # 面板里给全部候选（最多 200 条），本金内的排前面并打标记，方便切换"只看本金内 / 显示全部"
    chosen = {id(o.cand) for o in orders}
    extra = [risk.Order(c, 1, c.buy_price, c.unit_profit) for c in cands if id(c) not in chosen]
    for o in orders:
        o.cand.affordable = True
    all_orders = (orders + extra)[:200]
    names.update({o.cand.item_id: o.cand.name for o in extra})
    path = export_lua.export(all_orders, names, cfg["market"]["id"], int(time.time()), cur["scanned_at"],
                             recipes=recs, ah_cut=cfg["strategy"]["ah_cut"], disenchant=de_ops[:200], watch=watches,
                             rule=rule_export, de=de_export, tod=_tod(cfg, db, snap), blue=_blue(cfg, db, snap), wave=wave.load(),
                             agent=agentpolicy.load(),
                             prices={i: q for i, q in db.execute(
                                 "SELECT item_id, min_buyout FROM quotes WHERE snapshot_id=? AND min_buyout>0 AND sold_per_day>=1",
                                 (snap["id"],))} if snap else None)
    print(f"\n已写入插件数据：绿装 {len(all_orders)} 条（本金内 {len(orders)} 条），配方 {len(recs)} 种。游戏里 /reload 后 /fq 查看。")


def run_watch(cfg, db, rows=None, quiet=False):
    """算所有固定监控项并打印。rows: 最新游戏内扫描的绿装行（没有就自己读）。返回结果列表。"""
    ids = (cfg.get("watch") or {}).get("disenchant_items") or []
    if not ids:
        return []
    if rows is None:
        scans = gear.latest_scans(db, 1)
        rows = gear.load(db, scans[0]["id"]) if scans else []
    by_item = {}
    for r in rows:                       # 同一物品取最便宜的一行
        if r["item_id"] not in by_item or r["buyout"] < by_item[r["item_id"]]["buyout"]:
            by_item[r["item_id"]] = r
    try:
        mats = collector.fetch_materials(cfg)[0]
    except Exception as e:
        print(f"\n固定监控：拿不到材料行情（{e}），跳过。")
        return []
    out = []
    print("\n固定监控（买来分解）")
    for iid in ids:
        try:
            hist = watch.history(db, iid)
            w = watch.evaluate(cfg, db, iid, by_item.get(iid), mats=mats)
        except Exception as e:
            print(f"   物品 {iid}: {e}")
            continue
        tr = watch.trend(hist, w)
        watch.record(db, w)
        out.append(w)
        mark = {"可以做": "✔", "利润太薄": "△", "停": "✘"}[w["verdict"]]
        print(f"   {mark} {w['name']}（{'武器' if w['class_id'] == 2 else '护甲'} 等级 {w['level']}）—— {w['verdict']}：{w['why']}")
        print(f"      货源：最低 {gold(w['min_price'])}，约四分之一的货在 {gold(w['p25_price'])} 以下，大多数挂 {gold(w['wall_price'])}；"
              f"在售 {w['quantity']} 件（{w['source']}）" + (f"，估计日销 {w['sold_per_day']:.0f}" if w["sold_per_day"] else ""))
        print(f"      分解期望到手 {gold(w['ev'])} → 按现价每件赚 {gold(w['profit_min'])}；最高买到 {gold(int(w['ev'] / (1 + cfg['strategy']['min_roi'])))} 还划算")
        print(f"      主要材料 {w['main_name']}：现价 {gold(w['main_price'])}，日销 {w['main_spd']:.0f}；"
              f"按现价买的话，它跌到 {gold(w['breakeven_min'])} 以下就亏")
        print(f"      建议规模：每天不超过约 {w['daily_cap']} 件（不超过主要材料日销的两成、货源日销的一半）")
        if w.get("vendor_price"):
            print(f"      保底：直接卖商人 {gold(w['vendor_price'])}，按最低价买入最多每件亏 {gold(max(0, w['min_price'] - w['vendor_price']))}")
        if w["dead"]:
            print(f"      按 0 算的材料（卖不动）：{'、'.join(w['dead'])}")
        if tr and tr["hours"] >= 0.2:
            print(f"      和 {tr['hours']:.1f} 小时前比：货源最低价 {tr['min_price']:+.0f}%，在售量 {tr['quantity']:+.0f}%，"
                  f"{w['main_name']} {tr['main_price']:+.0f}%，分解期望 {tr['ev']:+.0f}%")
        elif not quiet:
            print("      这是第一条记录，下次运行起会显示趋势。")
    return out


def _tod(cfg, db, snap):
    """时段规律拉不到不该拖垮整次分析。"""
    if not snap:
        return None
    try:
        return tod.build(cfg, db, snap["id"])
    except Exception as e:
        print(f"时段分析跳过：{e}")
        return None


def _blue(cfg, db, snap):
    if not snap:
        return None
    try:
        # 维护/Windows 慢网络可用 FQ_BLUE_MAX_FETCH=0 只使用已有缓存，先出一份蓝装面板，不让导出等限流。
        b = bluemod.build(cfg, db, snap["id"], max_fetch=int(os.environ.get("FQ_BLUE_MAX_FETCH", bluemod.MAX_FETCH)))
        if b:
            b["watch"] = list((cfg.get("blue") or {}).get("watch") or [])      # 点名重点盯的蓝色武器（config.toml 的 [blue] watch）
            # 要读面板的武器：60 级以下（2026-12-01 起，原来到 49）的蓝色和绿色武器全部（不管拍卖行现在有没有货），插件把提示文字存下来，
            # 电脑端拿来比"这把蓝武比同等级段的绿武好多少"
            gdb = bluemod.gear_db(cfg)
            # 蓝色防具也读（2026-11-20 起蓝装另开一页做防具）：它的需求指数只在蓝色防具之间比，绿色防具不用读
            b["ref_ids"] = sorted(i for i, v in gdb.items() if 5 <= v["req"] <= 60
                                  and ((v["cls"] == 2 and v["q"] in (2, 3, 4)) or (v["cls"] == 4 and v["q"] in (3, 4))))
            # 需求指数：按职业的用法给每把蓝武打分（面板来自游戏里读到的提示文字；还没读到就没有）
            sv = gear.find_saved_variables(cfg)
            tips = bluemod.read_tips(sv) if sv else {}
            prices = {it["item_id"]: it["typ"] for it in b["items"] if (it.get("typ") or 0) > 0}      # 平时价：比替代品时要看价
            b["guide"], b["need"] = _blue_guide(cfg, tips, gdb, prices)
            mid = str((cfg.get("market") or {}).get("id", ""))
            other = "（联盟）" if ".horde." in mid else ("（部落）" if ".alliance." in mid else "")
            b["need"] = dict(b["need"] or {})
            b["need"].update(bluearmor.demand(tips, gdb, blueguide.sources(cfg)[0], skip_side=other, wts=blueguide.weights(cfg), prices=prices))
            if not b["need"]:                              # 2026-11-18 那次导出就是这样：没有需求指数，所有蓝武都掉了一两档，买入线全压低了
                print("注意：蓝武的需求指数没算出来（面板提示文字或天赋权重没读到），这次所有蓝武的档位都会偏低。")
        return b
    except Exception as e:
        print(f"蓝色武器分析跳过：{e}")
        return None


def _blue_guide(cfg, tips, gdb, prices=None):
    """蓝武按职业 / 等级段 / 用法整理，能交易的和不能交易的放一起排（quant/blueguide.py）。"""
    src, picks = blueguide.sources(cfg)
    mid = str((cfg.get("market") or {}).get("id", ""))               # forever.normal.horde.us
    other = "（联盟）" if ".horde." in mid else ("（部落）" if ".alliance." in mid else "")
    wts = blueguide.weights(cfg)
    # 需求指数：有按天赋的权重就按"它刚能用的那一级上排第几、副本里有没有更强的、几个职业想要"算；没有就用老的按秒伤比的算法
    need = blueguide.demand(tips, gdb, src, picks, skip_side=other, wts=wts, prices=prices) if wts else bluemod.classify(tips, gdb)
    return blueguide.build(tips, gdb, src, picks, skip_side=other, wts=wts), need


def cmd_blue(cfg, db, a):
    snap = database.latest_snapshot(db, cfg["market"]["id"])
    if not snap:
        sys.exit("还没有行情快照，先运行 collect")
    b = bluemod.build(cfg, db, snap["id"], max_age_hours=0 if a.force else 6)
    if not b:
        sys.exit("没有装备库：需要本机装了 DungeonsForeverGear 插件")
    rows = []
    for it in b["items"]:
        v, net = bluemod.judge(it, ah_cut=cfg["strategy"]["ah_cut"], min_roi=cfg["strategy"]["min_roi"])
        rows.append((v, net, it))
    order = {"可以进": 0, "可以进（走得慢）": 1, "偏低": 2, "等": 3, "在跌，先别进": 4, "高位（出货）": 5, "没货": 6}
    rows.sort(key=lambda r: (order[r[0]], -r[1] * min(r[2]["spd"], 5)))
    print(f"40 级以下的蓝色武器 {len(rows)} 把（进货线 = 一周里最低价的下四分位；平时最低 = 中位数）\n")
    print(f"{'武器':<12}{'类型':<6}{'需求':>4}{'现价':>9}{'进货线':>9}{'平时最低':>9}{'高位':>9}{'日销':>6}{'在售':>5}  {'结论':<10}{'按平时价净赚':>10}")
    for v, net, it in rows:
        print(f"{it['name'][:11]:<12}{it['kind']:<6}{it['req']:>4}{gold(it['cur']):>10}{gold(it['low']):>10}{gold(it['typ']):>10}"
              f"{gold(it['high']):>10}{it['spd']:>6.1f}{it['qty']:>5}  {v:<10}{gold(net) if net > 0 else '-':>10}")
    print("\n价格和日销来自行情源的挂单快照，日销是估计值；买之前在拍卖行核对实时价格。")
    if a.guide is not None:                      # --guide [职业]：按职业 / 等级段 / 用法看，能交易的和不能交易的放一起
        sv = gear.find_saved_variables(cfg)
        g = _blue_guide(cfg, bluemod.read_tips(sv) if sv else {}, bluemod.gear_db(cfg))[0]
        print(blueguide.report(g, prices={it["item_id"]: it["cur"] for it in b["items"] if it["cur"] > 0}, only=a.guide or None))


def cmd_tod(cfg, db, a):
    snap = database.latest_snapshot(db, cfg["market"]["id"])
    if not snap:
        sys.exit("还没有行情快照，先运行 collect")
    t = tod.build(cfg, db, snap["id"], max_age_hours=0 if a.force else 6)
    print(f"数据覆盖约 {t['hours']} 小时。{t['market_note']}\n")
    print(f"{'物品':<28}{'最便宜':>8}{'最贵':>8}{'相差':>7}{'典型最低价':>10}{'日销':>8}{'挂单最少':>9}{'样本':>6}")
    for r in t["items"]:
        print(f"{r['name'][:26]:<28}{r['low_hour']:>6}点{r['high_hour']:>6}点{r['spread']*100:>6.0f}%"
              f"{r['typical']:>10}{r['sold_per_day']:>8.0f}{r['thin_hour']:>7}点{r['points']:>6}")
    print("\n只有一周数据，样本少，只当参考。下次分析（或 quant gear）会把它写进插件的「时段」页。Prices from AHledger")


def cmd_wave(cfg, db, a):
    """大宗货价格波动：采一轮（除非 --offline），建模，打印。"""
    path = gear.find_saved_variables(cfg)
    if path:
        n = wave.ingest_game(db, gear.parse_log(path.read_text(encoding="utf-8", errors="replace")))
        print(f"游戏里自己扫的大宗货行情：新并入 {n} 个点")
    if not a.offline:
        print(wave.collect(cfg, db, force=a.force))
    res = wave.analyze(cfg, db)
    export_lua.patch_wave(res)
    if not res["items"]:
        sys.exit("数据还不够建模（每种货至少要 60 个小时的价）。")
    print(f"\n{'物品':<26}{'现价':>7}{'水位':>7}{'偏离':>6}{'低谷':>6}{'高峰':>6}{'波幅':>6}{'扣费后':>7}{'建议':>5}{'预计卖点':>14}{'回测 笔/胜/均':>16}{'随便买':>7}")
    for r in res["items"]:
        bt = r["backtest"] or {}
        sell = f"{r['sell_hour']:02d}点 {r['sell_price']:.0f}铜 {r['edge']*100:+.0f}%"
        back = f"{bt.get('n', 0)}/{bt.get('win', 0)}/{bt.get('mean', 0)*100:+.0f}%" if bt else "-"
        print(f"{r['name'][:24]:<26}{r['price']:>7.0f}{r['level']:>7.0f}{r['z']:>+6.1f}{r['low_hour']:>5}点{r['high_hour']:>5}点"
              f"{r['amp']*100:>5.0f}%{r['net_amp']*100:>+6.0f}%{r['verdict']:>5}{sell:>16}{back:>14}{bt.get('base', 0)*100:>+6.0f}%"
              + ("  （行情超过 3 小时没更新）" if r["stale"] else "")
              + (f"  最低档 {r['depth']['q0']} 件，买20件均价 {r['depth']['d20']}铜" + ("，量太少不够赚" if r.get("thin") else "") if r.get("depth") else ""))
    print("\n偏离 = 现价比'水位+这个钟点的正常高低'偏了几个标准差，负数是偏低。波幅 = 一天里高峰比低谷贵多少；扣费后 = 再扣掉拍卖行抽成。"
          "\n回测 = 只用当时已有的数据出信号，最低价买、到预计卖点按那时最低价卖再扣抽成；'随便买'是不看信号的平均收益，用来对照。"
          "\n最低价那一档有多少件不知道，挂上去也不保证有人买，回测是乐观估计；历史只有一周多，样本很少。Prices from AHledger")


def cmd_marks(cfg, db, a):
    """游戏里的人工标注（要 / 不要）和当时模型的判断对照，用来找规则哪里错了。"""
    path = gear.find_saved_variables(cfg)
    if not path:
        sys.exit("找不到插件存盘文件")
    last = {}
    for line in gear.parse_log(path.read_text(encoding="utf-8", errors="replace")):
        f = line.split("|", 10)
        if f[0] == "#MARK" and len(f) == 11:
            last[(f[3], f[4])] = f                       # 同一件多次标注只看最后一次
    rows = [f for f in last.values() if f[2] != "clear"]
    if not rows:
        print("还没有标注。在「绿装捡漏」每行末尾的按钮上左键标「要」、右键标「不要」，然后 /reload 或下线存盘。")
        return
    groups = {"模型看低了（你要，模型不到三星）": [], "模型看高了（你不要，模型给了两星以上）": [], "和模型一致": []}
    for f in rows:
        want, stars = f[2] == "want", int(f[6])
        k = ("模型看低了（你要，模型不到三星）" if want and stars < 3 else
             "模型看高了（你不要，模型给了两星以上）" if not want and stars >= 2 else "和模型一致")
        groups[k].append(f)
    for title, g in groups.items():
        print(f"\n{title}：{len(g)} 条")
        for f in sorted(g, key=lambda f: -int(f[1])):
            print(f"   {time.strftime('%m-%d %H:%M', time.localtime(int(f[1])))}  {'要  ' if f[2] == 'want' else '不要'}  "
                  f"模型 {f[6]} 星{'' if f[7] == '1' else '(未验证)'}  {f[5]}  买 {int(f[8]) // 100}s → 卖 {int(f[9]) // 100}s（差价 {int(f[9]) / max(int(f[8]), 1):.1f} 倍） | {f[10]}")


def cmd_watch(cfg, db, a):
    ws = run_watch(cfg, db)
    if ws:
        export_lua.patch_watch(ws, cfg["strategy"]["ah_cut"])
        print("\n已更新插件里的监控数据，游戏里 /reload 后生效。")


def _stale(path, hours):
    try:
        return time.time() - path.stat().st_mtime > hours * 3600
    except OSError:
        return True


def cmd_auto(cfg, db, a):
    """一直开着：游戏里扫描并存盘后，自动拉行情、分析、写回插件。"""
    path = gear.find_saved_variables(cfg)
    if not path:
        sys.exit("找不到插件存盘文件。先在游戏里扫描一次并 /reload。")
    gear.import_scans(db, gear.parse_scans(gear.parse_log(path.read_text(encoding="utf-8", errors="replace"))))
    seen = (gear.latest_scans(db, 1) or [{"scanned_at": 0}])[0]["scanned_at"]
    print(f"[{time.strftime('%H:%M:%S')}] 自动分析已启动，盯着 {path.name}。游戏里扫描并存盘后这里会自动跑。Ctrl+C 退出。", flush=True)
    mtime = path.stat().st_mtime
    next_wave = next_news = 0
    next_full = time.time() + 120
    try:
        while True:
            time.sleep(2)
            if time.time() >= next_wave:                      # 大宗货：每半小时采一次价、重算波动模型（不依赖游戏开没开）
                next_wave = time.time() + wave.settings(cfg)["interval_minutes"] * 60
                try:
                    print(f"[{time.strftime('%H:%M:%S')}] 大宗货：{wave.tick(config.load(), db)}", flush=True)
                    export_lua.patch_wave(wave.load())            # 游戏里「大宗套利」页读的就是这一段，下次重载界面生效
                except Exception as e:
                    print(f"[{time.strftime('%H:%M:%S')}] 大宗货这一轮出错：{e}", flush=True)
            if time.time() >= next_news:                      # 新闻 / 攻略：几小时读一次，有提到在盯的货的就报出来
                next_news = time.time() + 1800                # 半小时看一眼该不该读；真正的间隔在 news.collect 里按源算
                try:
                    note, fresh = news.collect(config.load(), db)
                    for e in fresh:
                        if e["goods"]:
                            print(f"[{time.strftime('%H:%M:%S')}] 新闻提到在盯的货 [{'、'.join(e['goods'])}]：{e['title']}  {e['url']}", flush=True)
                    if fresh:
                        print(f"[{time.strftime('%H:%M:%S')}] 新闻：{note}（python -m quant news 看全部）", flush=True)
                except Exception as e:
                    print(f"[{time.strftime('%H:%M:%S')}] 新闻这一轮出错：{e}", flush=True)
            for kind, note in inbox.process(db, cfg):          # 像素通道：游戏里不等重载直接送来的消息，按类型分给各自的处理函数
                print(f"[{time.strftime('%H:%M:%S')}] 像素通道 {kind}：{note}", flush=True)
                if kind == "WAVE":
                    export_lua.patch_wave(wave.load())
            m = path.stat().st_mtime
            if m != mtime:                                    # 游戏存盘了（重载 / 下线）：像素通道万一漏了什么，这里兜底补齐
                mtime = m
                time.sleep(1.5)                               # 等游戏把文件写完
                text = path.read_text(encoding="utf-8", errors="replace")
                try:
                    got = wave.ingest_game(db, gear.parse_log(text))
                    if got:
                        wave.analyze(cfg, db)
                        export_lua.patch_wave(wave.load())
                        print(f"[{time.strftime('%H:%M:%S')}] 大宗货：并入游戏里自己扫的 {got} 个点，模型已重算", flush=True)
                except Exception as e:
                    print(f"[{time.strftime('%H:%M:%S')}] 大宗货：游戏里的扫描没并进来：{e}", flush=True)
                try:
                    got = ledger.import_saved(db, text)
                    if got:
                        print(f"[{time.strftime('%H:%M:%S')}] 记账：从存盘文件补进 {got} 条流水", flush=True)
                except Exception as e:
                    print(f"[{time.strftime('%H:%M:%S')}] 记账：存盘文件里的流水没并进来：{e}", flush=True)
                gear.import_scans(db, gear.parse_scans(gear.parse_log(text)))
            latest = (gear.latest_scans(db, 1) or [{"scanned_at": 0}])[0]["scanned_at"]
            # 没有新的全量扫描也要定期重算：蓝武的参照价、档位、买入线只在这里更新。平时只做快扫、不做全量扫描，
            # 结果 2026-11-18 到 11-19 这份数据 28 小时没动（行情涨了的蓝武一直按旧价卡着）。
            stale = time.time() >= next_full and _stale(bluemod.CACHE, 6)
            if time.time() >= next_full:
                next_full = time.time() + 600
            if latest <= seen and not stale:
                continue                                      # 没有新的全量扫描（像素通道送来的和存盘里的都算）
            print(f"\n[{time.strftime('%H:%M:%S')}] " + (f"发现新扫描（{_ts(latest)}）" if latest > seen else "蓝武参照价超过 6 小时没更新") + "，开始分析……", flush=True)
            seen = latest
            try:
                cfg = config.load()                           # 每次重读配置，改了规则不用重启
                print(collector.collect(cfg, db)[1])
                a.file, a.top = None, 30
                cmd_gear(cfg, db, a)
            except SystemExit as e:
                print(f"分析中止：{e}")
            except Exception as e:
                print(f"分析出错：{e}")
            print(f"[{time.strftime('%H:%M:%S')}] 分析完成。回游戏点「载入结果」或 /reload。", flush=True)
            mtime = path.stat().st_mtime
    except KeyboardInterrupt:
        print("\n已退出")


def cmd_ledger(cfg, db, a):
    path = gear.find_saved_variables(cfg)
    if path:
        ledger.import_saved(db, path.read_text(encoding="utf-8", errors="replace"))
    print(ledger.report(db, days=a.days, tail=a.tail))


def cmd_goods(cfg, db, a):
    inbox.process(db, cfg)
    res = wave.load() or {}
    print(goods.report(db, hours=a.hours, names={r["item_id"]: r["name"] for r in res.get("items", [])}))


def cmd_tags(cfg, db, a):
    """大宗货标注（来源 / 用途 / 等级段）+ 这段时间的价格和在售量走势。标注在 goods_tags.toml。"""
    print(tags.report(db))


def cmd_news(cfg, db, a):
    """读一轮新闻 / 攻略源，列出最近和 Forever 有关的、提到在盯的大宗货的。"""
    if not a.offline:
        print(news.collect(cfg, db, force=a.force)[0])
    print(news.report(db, days=a.days))


def cmd_guard(cfg, db, a):
    inbox.process(db, cfg)
    print(guard.report(db, hours=a.hours))


def cmd_realized(cfg, db, a):
    path = gear.find_saved_variables(cfg)
    if path:
        ledger.import_saved(db, path.read_text(encoding="utf-8", errors="replace"))
    print(real.report(db, specrule.load(cfg, cfg["gear_rule"])))


def cmd_show(cfg, db, a):
    snap = db.execute("SELECT sn.* FROM snapshots sn JOIN signals s ON s.snapshot_id=sn.id "
                      "WHERE sn.market=? ORDER BY sn.captured_at DESC LIMIT 1", (cfg["market"]["id"],)).fetchone()
    if not snap:
        sys.exit("还没有生成过建议")
    print(f"行情时间 {_ts(snap['captured_at'])}")
    for r in db.execute("SELECT * FROM signals WHERE snapshot_id=? ORDER BY score DESC", (snap["id"],)):
        print(f"  [{r['strategy']}] {database.item_name(db, r['item_id'])} (id {r['item_id']}): "
              f"≤{gold(r['buy_price'])} 买 {r['max_quantity']} 件，挂 {gold(r['target_price'])}，"
              f"预期净利 {gold(r['expected_profit'])}，分 {r['score']}")


def cmd_buy(cfg, db, a):
    cost = a.quantity * a.unit_price
    cur = db.execute("INSERT INTO trades(item_id,bought_at,quantity,cost,note) VALUES(?,?,?,?,?)",
                     (a.item_id, int(time.time()), a.quantity, cost, a.note))
    db.commit()
    print(f"已记录买入 #{cur.lastrowid}: {database.item_name(db, a.item_id)} x{a.quantity}，成本 {gold(cost)}")


def cmd_sell(cfg, db, a):
    t = db.execute("SELECT * FROM trades WHERE id=?", (a.trade_id,)).fetchone()
    if not t or t["status"] != "HOLDING":
        sys.exit("找不到这笔持仓")
    gross = t["quantity"] * a.unit_price
    proceeds = gross if a.net else int(gross * (1 - cfg["strategy"]["ah_cut"]))
    db.execute("UPDATE trades SET sold_at=?, proceeds=?, fees=?, status='SOLD' WHERE id=?",
               (int(time.time()), proceeds, a.fees, a.trade_id))
    db.commit()
    print(f"已记录卖出 #{a.trade_id}: 到手 {gold(proceeds)}，净利 {gold(proceeds - t['cost'] - a.fees)}")


def cmd_writeoff(cfg, db, a):
    db.execute("UPDATE trades SET sold_at=?, proceeds=?, status='WRITTEN_OFF' WHERE id=? AND status='HOLDING'",
               (int(time.time()), a.recovered, a.trade_id))
    db.commit()
    print(f"已核销 #{a.trade_id}，回收 {gold(a.recovered)}")


def cmd_trades(cfg, db, a):
    for t in db.execute("SELECT * FROM trades ORDER BY id DESC LIMIT 40"):
        pnl = "" if t["proceeds"] is None else f" 净利 {gold(t['proceeds'] - t['cost'] - t['fees'])}"
        print(f"#{t['id']:<3} {t['status']:<11} {_ts(t['bought_at'])} {database.item_name(db, t['item_id'])} "
              f"x{t['quantity']} 成本 {gold(t['cost'])}{pnl}")


def cmd_report(cfg, db, a):
    done = db.execute("SELECT * FROM trades WHERE status IN ('SOLD','WRITTEN_OFF')").fetchall()
    hold = db.execute("SELECT * FROM trades WHERE status='HOLDING'").fetchall()
    pnl = sum((t["proceeds"] or 0) - t["cost"] - t["fees"] for t in done)
    print(f"已完结 {len(done)} 笔，已实现净利润 {gold(pnl)}")
    if done:
        wins = sum(1 for t in done if (t["proceeds"] or 0) - t["cost"] - t["fees"] > 0)
        days = [(t["sold_at"] - t["bought_at"]) / 86400 for t in done]
        print(f"盈利笔数 {wins}/{len(done)}，平均持有 {sum(days)/len(days):.1f} 天")
    now = time.time()
    stale = [t for t in hold if now - t["bought_at"] > 3 * 86400]
    print(f"持仓 {len(hold)} 笔，占用 {gold(sum(t['cost'] for t in hold))}，其中超过 3 天未卖出 {len(stale)} 笔")
    print(f"当前权益（本金+已实现）: {gold(cfg['capital']['total'] + pnl)}")


def cmd_review(cfg, db, a):
    r = backtest.review(db, cfg["market"]["id"], cfg["strategy"]["ah_cut"])
    print("历史信号复盘（代理指标：之后 72 小时内挂单中位价是否回到目标价，不是真实成交）")
    print(f"信号 {r['total']} 条：达到目标 {r['hit']}，未达到 {r['miss']}，观察期未满 {r['pending']}")
    print(f"按代理口径估算的盈亏: {gold(r['pnl'])}")
    n = db.execute("SELECT COUNT(*) c FROM snapshots WHERE market=?", (cfg["market"]["id"],)).fetchone()["c"]
    if n < 20:
        print(f"注意：库里只有 {n} 份快照，样本太少，这个结果还说明不了什么。")


def cmd_install(cfg, db, a):
    addons = Path(os.path.expanduser(cfg["addon"]["addons_dir"]))
    if not addons.is_dir():
        sys.exit(f"找不到插件目录: {addons}")
    # ForeverQuantData 是本机生成的行情/规则，仓库里只带示例；第一次安装先复制一份占位。
    data_src = config.ROOT / "addon" / "ForeverQuantData"
    data_default = data_src / "Recommendations.default.lua"
    data_rec = data_src / "Recommendations.lua"
    if not data_rec.exists() and data_default.exists():
        shutil.copyfile(data_default, data_rec)
    for name in ("ForeverQuant", "ForeverQuantData"):        # 程序、本机数据各一个插件
        src, dst = config.ROOT / "addon" / name, addons / name
        if sys.platform == "win32":
            # Windows 普通用户默认不能建符号链接，游戏目录也常和仓库不在同一个盘。
            # 复制安装；export_lua 每次写 Recommendations.lua 后会同步到游戏目录。
            dst.mkdir(parents=True, exist_ok=True)
            if name == "ForeverQuant":
                # 2026-12 上游把推荐数据拆成 ForeverQuantData；旧版放在这里的文件已不再属于本插件。
                for legacy in ("Recommendations.lua", "Recommendations.default.lua"):
                    old = dst / legacy
                    if old.is_file():
                        old.unlink()
            for item in src.iterdir():
                if item.is_file() and item.suffix.lower() in (".lua", ".toc"):
                    shutil.copyfile(item, dst / item.name)
            print(f"已复制 {dst} <- {src}")
        elif dst.is_symlink() or dst.exists():
            print(f"已存在: {dst}")
        else:
            dst.symlink_to(src, target_is_directory=True)
            print(f"已链接 {dst} -> {src}")


def cmd_poolpack(cfg, db, a):
    from . import poolpack
    f = gear.find_saved_variables(cfg)
    if not f:
        print("没找到游戏存盘（ForeverQuant.lua）。"); return
    s = poolpack.pack(f)
    print(f"快扫池已打包：{poolpack.OUT}\n  存盘 {time.strftime('%m-%d %H:%M', time.localtime(f.stat().st_mtime))} · 记过 {s['known']} 件"
          f"（三星 {s['three_star']}，二星 {s['two_star']}）· 手标 {s['marks']} 条（要 {s['want']}）· 偏好位 {s['fav']} · 物品等级 {s['key_lvl']}")


def main():
    ap = argparse.ArgumentParser(prog="python -m quant", description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("run", "collect"):
        p = sub.add_parser(name); p.add_argument("--force", action="store_true", help="忽略最短拉取间隔")
        if name == "run":
            p.add_argument("--offline", action="store_true"); p.add_argument("--disenchant", action="store_true", help="加入拆解机会（需要附魔）")
    p = sub.add_parser("scan"); p.add_argument("--offline", action="store_true", help="不拉明细复核")
    p.add_argument("--disenchant", action="store_true", help="加入拆解机会（需要附魔）")
    sub.add_parser("show")
    p = sub.add_parser("buy"); p.add_argument("item_id", type=int); p.add_argument("quantity", type=int)
    p.add_argument("unit_price", type=int, help="每件买入价（铜币）"); p.add_argument("--note", default="")
    p = sub.add_parser("sell"); p.add_argument("trade_id", type=int); p.add_argument("unit_price", type=int, help="每件成交价（铜币）")
    p.add_argument("--net", action="store_true", help="价格已是扣完抽成的到手价"); p.add_argument("--fees", type=int, default=0, help="押金损失等（铜币）")
    p = sub.add_parser("writeoff"); p.add_argument("trade_id", type=int); p.add_argument("--recovered", type=int, default=0, help="卖店等回收的铜币")
    p = sub.add_parser("gear", help="分析游戏内 /fq scan 的绿装扫描")
    p.add_argument("--file", help="指定存盘文件（默认自动找）"); p.add_argument("--top", type=int, default=30)
    p = sub.add_parser("blue", help="蓝色武器逐件的价格画像和进货线"); p.add_argument("--force", action="store_true", help="不用缓存，重新拉"); p.add_argument("--guide", nargs="?", const="", help="按职业 / 等级段 / 用法列出最好的蓝武（可以跟一个职业名只看它）")
    p = sub.add_parser("ledger", help="游戏里的买卖流水（像素通道实时送来 + 存盘文件补齐）"); p.add_argument("--days", type=int, default=1, help="看最近几天（默认 1 = 今天）"); p.add_argument("--tail", type=int, default=15, help="列出最后几条")
    p = sub.add_parser("goods", help="大宗捡漏为什么没出手：原因汇总、最接近的几次、放宽规则会多几次"); p.add_argument("--hours", type=int, default=24)
    p = sub.add_parser("guard", help="我们挂着的货被人压价的记录：多频繁、多深、多少到了保护性收货线"); p.add_argument("--hours", type=int, default=24)
    p = sub.add_parser("tod", help="大宗货一天里各时段的价格规律"); p.add_argument("--force", action="store_true", help="不用缓存，重新拉")
    p = sub.add_parser("wave", help="大宗货价格波动模型：采一轮、建模、出建议")
    p.add_argument("--offline", action="store_true", help="不拉行情，只用已存的数据重算"); p.add_argument("--force", action="store_true", help="忽略最短拉取间隔")
    p = sub.add_parser("news", help="新闻 / 攻略订阅：读一轮，列出和 Forever 有关的、提到在盯的大宗货的")
    p.add_argument("--days", type=int, default=7); p.add_argument("--offline", action="store_true", help="不联网，只看已存的"); p.add_argument("--force", action="store_true", help="忽略最短读取间隔")
    for name in ("trades", "report", "review", "install", "watch", "auto", "marks", "realized", "tags"):
        sub.add_parser(name)
    sub.add_parser("poolpack", help="把游戏存盘里的快扫池（known / marks / 偏好位）打包成 pool/quick_pool.json，放进仓库")
    a = ap.parse_args()
    cfg = config.load()
    db = database.connect(cfg["db_path"])
    if a.cmd == "run":
        cmd_collect(cfg, db, a); cmd_scan(cfg, db, a)
    else:
        globals()[f"cmd_{a.cmd}"](cfg, db, a)


if __name__ == "__main__":
    main()
