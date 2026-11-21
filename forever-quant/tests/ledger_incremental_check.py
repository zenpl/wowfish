"""拿真实账本核对：接着上次算（增量）和从头算，结果要一模一样。用法：python tests/ledger_incremental_check.py
没有存盘文件时跳过。"""
import contextlib, io, os, random, sys, time
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from quant import config, gear
SV = gear.find_saved_variables(config.load())        # 本机游戏里最近写过的那个账号的存盘
SV = str(SV) if SV else ""
if not os.path.exists(SV):
    print("没有存盘文件，跳过"); sys.exit(0)
src = open(os.path.join(os.path.dirname(__file__), "lua_ledger_test.py"), encoding="utf-8").read()
with contextlib.redirect_stdout(io.StringIO()):
    exec(src[:src.index("# ---- 账本配对")])
from lupa import lua51
R = lua51.LuaRuntime(); R.execute(open(SV, encoding="utf-8", errors="replace").read())
lines = list(R.globals().ForeverQuantDB.ledger.values())
L.execute("""
function SNAP()
    local sum = ForeverQuantLedger.Build()
    local t = {}
    for _, r in ipairs(ForeverQuantLedger.rows) do
        t[#t + 1] = table.concat({ tostring(r.name), tostring(r.status), tostring(r.item_id), tostring(r.suffix_id), tostring(r.qty), tostring(r.price), tostring(r.cost),
            tostring(r.net), tostring(r.posted), tostring(r.sold), tostring(r.ended), tostring(r.took), tostring(r.fix), tostring(r.dur), tostring(r.dep), tostring(r.re), tostring(r.ab), tostring(r.inferred) }, "|")
    end
    table.sort(t)
    return table.concat(t, "\\n") .. "\\n#" .. table.concat({ sum.sold, sum.net, sum.noCost, sum.open, sum.expired, sum.tookSum, tostring(sum.unknown), tostring(sum.ghostUsed), tostring(sum.bestHour) }, "|")
end
function FEED(n) for i = 1, n do NEXT = NEXT + 1; if ALL[NEXT] then INC[#INC + 1] = ALL[NEXT] end end end
""")
g = L.globals()
g.ALL = L.table_from(lines)
L.execute("INC = {}; NEXT = 0; NOW = %d; ForeverQuantDB.holdings = {}" % int(time.time()))
random.seed(7)
fed, checks, t_inc, t_full = 0, 0, 0.0, 0.0
while fed < len(lines):
    n = random.choice([1, 1, 1, 2, 3, 7, 40, 400])
    L.execute("FEED(%d)" % n); fed = min(len(lines), fed + n)
    L.execute("ForeverQuantDB.ledger = INC; ForeverQuantLedger.builtSig = nil")
    t0 = time.perf_counter(); a = g.SNAP(); t_inc += time.perf_counter() - t0
    if checks % 25 == 0 or fed == len(lines):                # 隔一阵从头算一遍来对
        L.execute("COPY = {}; for i, v in ipairs(INC) do COPY[i] = v end; SAVEF, SAVEB = ForeverQuantLedger.fold, ForeverQuantLedger.bulk; ForeverQuantLedger.fold = nil; ForeverQuantDB.ledger = COPY; ForeverQuantLedger.builtSig = nil")
        t0 = time.perf_counter(); b = g.SNAP(); t_full += time.perf_counter() - t0
        L.execute("ForeverQuantLedger.fold = SAVEF; ForeverQuantDB.ledger = INC; ForeverQuantLedger.builtSig = nil")
        if a != b:
            la, lb = a.split("\n"), b.split("\n")
            diff = [x for x in zip(la, lb) if x[0] != x[1]][:3]
            print("不一致：喂到第 %d 行。行数 %d / %d" % (fed, len(la), len(lb))); print(diff); sys.exit(1)
    checks += 1
print("真实账本 %d 行，分 %d 次喂进去，增量结果和从头算逐行一致。" % (len(lines), checks))
