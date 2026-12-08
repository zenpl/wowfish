import time
"""用模拟环境加载插件，检查账本配对和垃圾鱼的保护逻辑。用法（需要 lupa）：python tests/lua_ledger_test.py"""
import sys
import lupa

from lupa import lua51            # 游戏用的是 Lua 5.1：用同一个版本跑，才拦得住"一个函数超过 60 个外部变量"这类只在 5.1 里出的错
L = lua51.LuaRuntime(unpack_returned_tuples=True)
L.execute(r'''
local function mock() local m = {}
  return setmetatable(m, { __index = function(t, k) return function(...) return t end end, __call = function(t) return t end }) end
function CreateFrame() return mock() end
UIParent, Minimap, WorldFrame, GameTooltip, AuctionHouseFrame = mock(), mock(), mock(), mock(), mock()
UISpecialFrames = {}
function tinsert(t, v) table.insert(t, v) end
NOW = 1794520000
function time() return NOW end
function date(fmt, t) return os.date(fmt, t) end
function GetTime() return 100 end
function GetMoney() return 50000 end
function print(...) LAST = table.concat({...}, " ") end
function hooksecurefunc() end
SlashCmdList = {}
ERR_AUCTION_SOLD_S = "你的拍卖品%s已售出。"
ERR_AUCTION_EXPIRED_S = "你的拍卖品%s已过期。"
ForeverQuantScan = { running = false }
ForeverQuantDB = { log = {}, buyNew = true }      -- 老测试里的货都没有卖出记录：先放开"只接卖出过的"，专门那一段再关上
QUALITY = { [100] = 0, [101] = 1, [102] = 2 }
C_Item = { GetItemInfo = function(id) return "物品" .. id, nil, QUALITY[id] or 1, 20, 15 end,
           GetItemInfoInstant = function(id) return id, "", "", "", 1, 0, 0 end, GetItemCount = function() return 0 end }
BAGS = {}
C_Container = {
  GetContainerNumFreeSlots = function(bag) return bag == 0 and FREE or 0 end,
  GetContainerNumSlots = function(bag) return bag == 0 and 4 or 0 end,
  GetContainerItemInfo = function(bag, slot) return BAGS[slot] end,
  PickupContainerItem = function(bag, slot) CURSOR = slot end,
}
function ClearCursor() CURSOR = nil end
function CursorHasItem() return CURSOR ~= nil end
function DeleteCursorItem() DELETED = BAGS[CURSOR].itemID; BAGS[CURSOR] = nil; CURSOR = nil end
function UnitIsDeadOrGhost() return false end
''')
L.execute(open("addon/ForeverQuantData/Recommendations.lua", encoding="utf-8").read())
L.execute(open("addon/ForeverQuant/Core.lua", encoding="utf-8").read())
L.execute("for _, r in ipairs(ForeverQuantRecommendations.blue and ForeverQuantRecommendations.blue.items or {}) do r.snipe = nil end")   # 真实数据里要盯的蓝武先拿掉，池子的测试才不受它影响
# 默认当作"账上的货都在手里"；要测背包的地方自己换掉 BagNames
L.execute("ALL_IN_HAND = function() return setmetatable({}, { __index = function() return 99 end }) end; EMPTY_BAG = function() return {} end; ForeverQuantLedger.BagNames = ALL_IN_HAND")
g = L.globals()
ok = True
def check(name, cond):
    global ok
    ok = ok and bool(cond)
    print(("  通过  " if cond else "  失败  ") + name)
# Lua 5.1 的硬限制：一个函数最多 60 个外部变量（超了整个插件加载不了）。主刷新函数离上限有多远，每次都看一眼
nups = L.eval("debug.getinfo(ForeverQuantDebugRefreshFn(), 'u').nups")
print(f"  主刷新函数引用了 {nups} 个外部变量（上限 60）")
check("主刷新函数离 60 个外部变量的上限至少还有 4 个的余量", nups <= 56)
def check(name, cond):
    global ok
    ok = ok and bool(cond)
    print(("  通过  " if cond else "  失败  ") + name)

# ---- 账本配对
T = 1794500000
lines = [
    f"{T}|BUY|15137|14313|1|2400|能量之切喉者手套|",
    f"{T+600}|POST|15137|14313|1|9405|能量之切喉者手套|dep=120",
    f"{T+4200}|SOLD|0|0|1|0|能量之切喉者手套|",                # 挂了 1 小时卖掉
    f"{T+100}|BUY|9781|14306|1|1000|孤狼之歹徒短裤|",
    f"{T+700}|POST|9781|14306|1|6500|孤狼之歹徒短裤|dep=80",
    f"{T+90000}|EXPIRED|0|0|1|0|孤狼之歹徒短裤|",               # 流拍
    f"{T+200}|POST|6358|0|20|900|油性黑口鱼|commodity",           # 没有买入记录（自己钓的）
    f"{T+3800}|SOLD|0|0|1|0|油性黑口鱼|",
    f"{T+300}|BUY|4251|0|3|2400|山地护肩|",                        # 买了没挂
    f"{T+5000}|SOLD|0|0|1|0|装插件之前挂的东西|",
]
g.ForeverQuantDB.ledger = L.table_from(lines)
s = g.ForeverQuantLedger.Build()
rows = {r.name: r for r in g.ForeverQuantLedger.rows.values()}
r = rows["能量之切喉者手套"]
check("买 24s 卖 94s：净赚 = 94.05s x 0.95 - 24s", r.status == "sold" and r.net == int(9405 * 0.95) - 2400 and r.took == 3600)
wolf = [r for r in g.ForeverQuantLedger.rows.values() if r.name == "孤狼之歹徒短裤"]
check("流拍的标成流拍，不算卖出；货回到手里（多一行「只买未挂」）", sorted(r.status for r in wolf) == ["expired", "held"] and all(r.net is None for r in wolf))
check("自己钓的鱼没有买入价：算卖出但不计入净赚", rows["油性黑口鱼"].status == "sold" and rows["油性黑口鱼"].cost is None)
check("买了没挂的列为持有", rows["山地护肩"].status == "held" and rows["山地护肩"].qty == 3)
check("没有上架记录的卖出也记一行", rows["装插件之前挂的东西"].status == "sold")
check("汇总：卖出 3 笔，1 笔有净赚，2 笔缺买入价，流拍 1", (s.sold, s.noCost, s.expired, s.open) == (3, 2, 1, 0) and s.net == int(9405 * 0.95) - 2400)

# ---- 经营总览（简化的商户账）
g.NOW = T + 7200
g.ForeverQuantDB.ledger = L.table_from([
    f"{T}|BUY|1|0|1|1000|甲|", f"{T+10}|POST|1|0|1|5000|甲|dep=100", f"{T+600}|SOLD|0|0|1|0|甲|",          # 卖掉：到手 4750，赚 3750
    f"{T}|BUY|2|0|1|2000|乙|", f"{T+10}|POST|2|0|1|8000|乙|dep=200",                                       # 还在卖
    f"{T}|BUY|3|0|1|1500|丙|",                                                                             # 买了没挂
    f"{T}|BUY|4|0|1|800|丁|", f"{T+10}|POST|4|0|1|3000|丁|dep=50", f"{T+900}|EXPIRED|0|0|1|0|丁|",        # 流拍：货回到手里，押金没了
])
Lg = g.ForeverQuantLedger
L.execute("OLD_INFO = C_Item.GetItemInfo; VEND = { [2] = 300, [3] = 200 }; C_Item.GetItemInfo = function(id) return '物品' .. id, nil, 2, 20, 15, nil, nil, nil, nil, nil, VEND[id] end")
S = Lg.Stats()
check("买入成本 = 在售的 + 没挂的 + 流拍退回的", (S.listedCost, S.heldCost, S.cost) == (2000, 1500 + 800, 4300) and S.heldN == 2)
check("货值按商店收购价的底线算：在售 3s + 没挂 2s，查不到商店价的那件按 0 并且说明", (S.stock, S.floorUnknown) == (500, 1))
check("垫着的押金只算在售的；流拍的押金记成损失", S.depHeld == 200 and S.depLost[2] == 50)
check("现金流：卖货收回 4750 - 买货 5300 - 押金损失 50", S.back[2] == 4750 and S.buy[2] == 5300 and S.flow[2] == 4750 - 5300 - 50)
check("已实现净赚 3750；资产 = 现金 + 货（底线）+ 押金", S.profit[2] == 3750 and S.assets == 50000 + 500 + 200)
check("全卖光的话：现金 + 在售挂牌价扣抽成 + 押金", S.ifSold == 50000 + int(8000 * 0.95) + 200)
g.NOW = T + 1800            # 卖出才 20 分钟：钱还被拍卖行押着
S = Lg.Stats()
check("卖出不到一小时：货款算「没到账」，不算收回，但算资产", (S.transit, S.transitN, S.back[2]) == (4750, 1, 0) and S.flow[2] == -5300 - 50
      and S.assets == 50000 + 500 + 200 + 4750 and S.profit[2] == 3750)
g.NOW = T + 7200
check("生成总览表不出错", len(list(Lg.BizRows()[0].values())) > 10)
g.ForeverQuantDB.ledger[len(list(g.ForeverQuantDB.ledger.values())) + 1] = f"{T+1000}|USED|3|0|1|1500|丙|"      # 丙不卖了，自己用
S = Lg.Stats()
check("标成自用的货不再算压货", S.heldCost == 800 and S.heldN == 1 and any(r.status == "used" for r in Lg.rows.values()))
check("自用单列：1 件、成本 1500；买货花掉不变；倒卖净成绩 = 净赚 - 赔掉的押金", (S.used[2], S.usedN[2], S.buy[2]) == (1500, 1, 5300) and S.result[2] == 3750 - 50)
g.ForeverQuantDB.ledger[len(list(g.ForeverQuantDB.ledger.values())) + 1] = f"{T+1100}|RESTOCK|3|0|1|1500|丙|"   # 又拿出来卖
S = Lg.Stats()
check("自用后又拿出来卖：成本回到压货，自用清零，买货花掉还是不变", (S.heldCost, S.used[2], S.buy[2]) == (2300, 0, 5300))
g.NOW = 1794520000

# ---- 钓鱼时自动静音
L.execute('CV = { Sound_EnableMusic = "1", Sound_EnableAmbience = "1", Sound_EnableSFX = "0", Sound_EnableAllSound = "1" }; C_CVar = { GetCVar = function(k) return CV[k] end, SetCVar = function(k, v) CV[k] = v end }')
g.ForeverQuantFishSound(True)
check("开始钓鱼：音乐、环境音关掉，音效打开", (g.CV.Sound_EnableMusic, g.CV.Sound_EnableAmbience, g.CV.Sound_EnableSFX) == ("0", "0", "1"))
g.ForeverQuantFishSound(True); g.ForeverQuantFishSound(False)
check("停止钓鱼：恢复成原来的设置（连着开两次也不会把原设置盖掉）", (g.CV.Sound_EnableMusic, g.CV.Sound_EnableAmbience, g.CV.Sound_EnableSFX) == ("1", "1", "0") and g.ForeverQuantDB.soundSaved is None)

# ---- 卖出消息、对账补记
Lg = g.ForeverQuantLedger
g.ForeverQuantDB.ledger = L.table_from([f"{T}|BUY|15125|0|1|1100|强盗之粗鲁手套|", f"{T+40}|POST|15125|0|1|2850|强盗之粗鲁手套|dep=198",
                                        f"{T+50}|POST|9807|0|1|11300|强盗之超强护肩|dep=251", f"{T+60}|POST|7409|0|1|9700|强盗之间谍之靴|dep=457"])
Lg.OnSystemMessage("你拍卖的强盗之粗鲁手套已经售出。")       # 这个客户端里实际的文字，和全局模板不一样
Lg.Build(); rows = {r.name: r for r in Lg.rows.values()}
check("收到「已售出」的系统消息：记成卖出", rows["强盗之粗鲁手套"].status == "sold" and rows["强盗之粗鲁手套"].net == int(2850 * 0.95) - 1100)
L.execute("""
OWNED = { { itemLink = "|cff1eff00|Hitem:7409:0:0:0:0:0:1547|h[强盗之间谍之靴]|h|r", status = 0 } }
C_AuctionHouse = { HasFullOwnedAuctionResults = function() return true end,
  GetNumOwnedAuctions = function() return #OWNED end, GetOwnedAuctionInfo = function(i) return OWNED[i] end }
""")
Lg.Reconcile(); Lg.Build(); rows = {r.name: r for r in Lg.rows.values()}
check("对账：我的拍卖里已经没有的补记成卖出，还挂着的不动", rows["强盗之超强护肩"].status == "sold" and rows["强盗之间谍之靴"].status == "open")
Lg.Reconcile(); check("再对一次账不会重复记", sum(1 for x in g.ForeverQuantDB.ledger.values() if "|SOLD|" in x) == 2)

L.execute("C_Item.GetItemInfo = OLD_INFO")
# ---- 垃圾鱼的保护
J = g.ForeverQuantJunk
g.ForeverQuantDB.junk = L.table()
J.Toggle(102); check("绿色品质不允许标成垃圾", not g.ForeverQuantDB.junk[102])
J.Toggle(100); check("灰色品质可以标记", g.ForeverQuantDB.junk[100])
g.BAGS = L.table_from({1: L.table_from({"itemID": 101, "quality": 1, "stackCount": 5}),
                       2: L.table_from({"itemID": 100, "quality": 0, "stackCount": 9}),
                       3: L.table_from({"itemID": 102, "quality": 2, "stackCount": 1})})
g.FREE = 2
check("没开钓鱼时不扔", not J.Wanted())
bag, slot, iid, n = J.Find()
check("只找得到标记过的那一堆", (slot, iid, n) == (2, 100, 9))
g.ForeverQuantDB.junk[102] = True      # 就算有人硬把绿装塞进名单
g.BAGS[2] = None
check("品质高于白色的永远不扔", J.Find() is None)
g.BAGS[2] = L.table_from({"itemID": 100, "quality": 0, "stackCount": 9})
check("执行销毁：扔掉的是标记的那堆", J.DeleteOne() and g.DELETED == 100 and g.BAGS[2] is None and g.BAGS[1] is not None and g.BAGS[3] is not None)
# ---- 同款印证
P = g.ForeverQuantPeer
def op(buy, target, stars=2, verified=False):
    return L.table_from(dict(item_id=1, suffix_id=2, name="x", max_unit_price=buy, target_unit_price=target,
                             expected_profit=int(target * 0.95) - buy, stars=stars, verified=verified, reason="未验证"))
def peers(*prices):
    return L.table_from(dict(n=len(prices), low=prices[0] if prices else 0, text="", t=0))
o = op(2000, 8000); P.Apply(o, peers(7000, 7000, 7200))
check("一件 20s、三件 70s：算已验证并加一星，目标价贴着 70s", o.peer == "ok" and o.model_verified and o.model_stars == 3 and o.target_unit_price == 6700)
o = op(2000, 3500); P.Apply(o, peers(6200, 6500, 6800))
check("模型估 35s、同款三件 62s 起：目标价抬到 60s", o.target_unit_price == 6000)
o = op(2000, 3500); P.Apply(o, peers(6200))
check("只有一件同款挂得贵：目标价不往上抬", o.target_unit_price == 3500)
o = op(2000, 8000, stars=3, verified=True); P.Apply(o, peers(2200, 2500))
check("同款也只挂 22s：取消验证并减一星", o.peer == "flat" and not o.model_verified and o.model_stars == 2 and o.expected_profit <= 0)
o = op(2000, 8000); P.Apply(o, peers(7000))
check("只有一件同款挂得贵：只列出来，不改星级", o.peer == "weak" and o.model_stars == 2 and not o.model_verified)
o = op(2000, 8000); P.Apply(o, peers())
check("没有同款：什么都不动", o.peer is None and o.target_unit_price == 8000)
# ---- 上架前定价
D = g.ForeverQuantPricingDecide
def hold(cost, target): return L.table_from(dict(name="x", cost=cost, target=target))
h = hold(1500, 3500); D(h, L.table_from([6200, 6500, 6800])); check("同款都挂 60 多、原目标 35s：挂 60s", h.post == 6000)
h = hold(1500, 3500); D(h, L.table_from([6200])); check("只有一件同款 62s：取中间 47s", h.post == 4700)
h = hold(1500, 3500); D(h, L.table_from([])); check("没有同款：按原目标 35s", h.post == 3500)
h = hold(1500, 3500); D(h, L.table_from([1600, 1700])); check("同款只挂 16s（低于成本线）：不跟着砸，按原目标挂", h.post == 3500)
h = hold(1500, 3500); D(h, L.table_from([2600, 2700])); check("同款 26s，比原目标低但还有利润：贴着挂 25s", h.post == 2500)
hot = lambda name, relist=0: L.table_from(dict(name=name, item_id=101, cost=1000, target=5000, relist=relist))
h = hot("强盗之刚硬护肩"); D(h, L.table_from([])); check("强盗词缀、没有同款在售：比原目标价提 15%", h.post == 5700)
h = hot("强盗之刚硬护肩"); D(h, L.table_from([5400])); check("强盗、唯一一件同款挂得更高：提价但不越过它", 5000 < h.post < 5400)
h = hot("强盗之刚硬护肩"); D(h, L.table_from([4000, 4200])); check("强盗、有人压在下面：不提，照旧贴着最低的挂", h.post < 4000)
h = hot("野熊之刚硬护肩"); D(h, L.table_from([])); check("别的词缀不提", h.post == 5000)
h = hot("强盗之刚硬护肩", 1); D(h, L.table_from([])); check("流拍过的强盗不提，照样打折", h.post == 4200)
# ---- 贵的蓝紫装、配方不急着出
slow = lambda target=80000, **kw: L.table_from(dict(dict(name="慢货蓝剑", item_id=101, cost=30000, target=target, blue=True), **kw))
h = slow(); D(h, L.table_from([50000, 52000, 90000]))
check("贵蓝装、同款最低才卖货点的六成：不上架，等半小时", h.post is None and h.wait and h.wait > g.NOW and not g.ForeverQuantTrade.Postable(h))
h = slow(); D(h, L.table_from([70000, 90000])); check("贵蓝装、同款最低在卖货点八成以上：照常贴着挂", h.post and h.post >= 64000 and not h.wait)
h = slow(); D(h, L.table_from([])); check("贵蓝装、没有同款：照常按卖货点挂", h.post == 80000 and not h.wait)
h = slow(); D(h, L.table_from([50000])); D(h, L.table_from([70000, 90000])); check("等着的货，行情回到卖货点八成以上：恢复上架", h.post and not h.wait and g.ForeverQuantTrade.Postable(h))
h = slow(15000, cost=5000); D(h, L.table_from([8000, 8200])); check("便宜的蓝装（卖货点不到 2 金）不等，照旧跟市场", h.post and not h.wait)
h2 = slow(fixed=60000); check("你指定了价的不管", not g.ForeverQuantPricing.Slow(h2))
L.execute("""
    local T, P, Pool = ForeverQuantTrade, ForeverQuantPricing, ForeverQuantPool
    local ob, om, buy = Pool.BudgetOk, GetMoney, T.blue.buy
    GetMoney = function() return 9000000 end; Pool.BudgetOk = function() return true end; T.blue.buy = true
    local h = { name = "慢货蓝剑", item_id = 101, cost = 30000, target = 80000, blue = true }
    G1a, G1b = P.Protect(h, { 50000, 90000 })
    G2 = P.Protect(h, { 50000, 52000, 54000, 90000 })
    G3 = P.Protect(h, { 60000, 90000 })
    G4a, G4b = P.Protect(h, { 50000 })
    T.blue.buy = false; G5 = P.Protect(h, { 50000, 90000 }); T.blue.buy = true
    Pool.BudgetOk = function() return false end; G6 = P.Protect(h, { 50000, 90000 })
    GetMoney = om; Pool.BudgetOk = ob; T.blue.buy = buy""")
check("保护性收购：压在下面只有一件、不到卖货点七成、后面的在八成以上：买 1 件", (g.G1a, g.G1b) == (1, 90000))
check("保护性收购：压在下面的有三件，那是行情：不买", g.G2 == 0)
check("保护性收购：那件超过卖货点七成，买下来赚头不够：不买", g.G3 == 0)
check("保护性收购：只有这一件压着：买下来，之后没有同款", (g.G4a, g.G4b) == (1, None))
check("保护性收购：蓝装买入没开、或预算不够：不买", g.G5 == 0 and g.G6 == 0)
# ---- 走差价的货：卖货点定住、流拍不打折、压 1 银、一次一件
h = slow(relist=3); D(h, L.table_from([])); check("走差价：流拍过三次也不打折，还按卖货点挂", h.post == 80000 and h.relist == 0)
h = slow(); D(h, L.table_from([75000, 76000])); check("走差价：同款 7g50s，只压 1 银", h.post == 74900)
h = slow(1000000, cost=800000); D(h, L.table_from([950000, 960000])); check("走差价：贴着挂不到 15% 利润（买入 80 金、同款 95 金）：不上架", h.post is None and h.wait)
h = L.table_from(dict(name="贵绿装", item_id=101, cost=20000, target=60000)); D(h, L.table_from([30000, 31000])); check("卖货点 5 金以上的货不分品质都走差价：同款才一半价，不上架", h.post is None and h.wait)
L.execute("""
    local P = ForeverQuantPricing
    ForeverQuantDB.anchor = nil
    local h = { name = "铁炉图", item_id = 101, cost = 800000, target = 1358800 }
    P.Remember(h)
    local back = { name = "铁炉图", item_id = 101, cost = 800000, target = 966200, relist = 0.75 }     -- 流拍退回来：目标价被写成了上次的挂价
    P.Restore(back)
    A1 = P.Anchor(back)
    P.Decide(back, { 966200, 970000 })
    A2, A3 = back.post, back.wait
    P.Decide(back, { 1300000, 1310000 })
    A4, A5 = back.post, back.target
    local old = ForeverQuantDB.holdings
    local a, b = { name = "铁炉图", item_id = 101, cost = 800000, target = 1358800 }, { name = "铁炉图", item_id = 101, cost = 800000, target = 1358800 }
    ForeverQuantDB.holdings = { a, b }
    P.openNames, P.openAt = {}, GetTime() + 1000
    B1, B2 = P.Behind(a), P.Behind(b)
    ForeverQuantDB.holdings = { b }
    B3 = P.Behind(b)
    P.openNames["铁炉图"] = true
    B4 = P.Behind(b)
    P.openNames, P.openAt = nil, nil
    ForeverQuantDB.holdings = old; ForeverQuantDB.anchor = nil""")
check("走差价：流拍退回来的货，卖货点还是买的时候那个数，不跟着上次挂价降", g.A1 == 1358800)
check("走差价：行情 96 金、卖货点 135 金：不跟着挂 93 金，等", g.A2 is None and g.A3)
check("走差价：行情回到 130 金：压 1 银挂出去，卖货点不变", g.A4 == 1299900 and g.A5 == 1358800)
check("走差价：两件同款，只有排前面那件能挂", not g.B1 and g.B2)
check("走差价：前面那件挂出去了、还没卖掉：后面这件接着等；卖掉了才轮到它", not g.B3 and g.B4)
# ---- 分线只看卖货点；清仓
h = L.table_from(dict(name="草药学公式", item_id=7801, cost=40000, target=27500, blue=True)); D(h, L.table_from([17500, 18000]))
check("卖货点 2 金多的蓝装 / 配方是走量的：不按住，也不排队一件一件挂", not h.wait and h.post and not g.ForeverQuantPricing.Behind(h))
check("走量的货成本线还在：同款 1g75s、买入 4 金，不跟着砸", h.post >= 27500)
L.execute("ForeverQuantDB.dump = { [7801] = true }")
h = L.table_from(dict(name="草药学公式", item_id=7801, cost=40000, target=27500)); D(h, L.table_from([17500, 18000]))
check("清仓的货：贴着同款最低价挂，不守成本", h.post == 16900)
h = L.table_from(dict(name="草药学公式", item_id=7801, cost=40000, target=80000)); D(h, L.table_from([17500, 18000]))
check("清仓的货就算卖货点高也不按住", h.post == 16900 and not h.wait)
L.execute("ForeverQuantDB.dump = nil")
L.execute("""
    local P, old = ForeverQuantPricing, ForeverQuantDB.holdings
    local function mk() return { name = "雪球公式", item_id = 7809, cost = 20000, target = 30000 } end
    ForeverQuantDB.holdings = { mk(), mk() }
    SN1 = P.Stocked(ForeverQuantDB.holdings[1])
    ForeverQuantDB.holdings = { mk(), mk(), mk(), mk() }
    SN2 = P.Stocked(ForeverQuantDB.holdings[1])
    ForeverQuantDB.holdings = old""")
check("上架时买压价单有上限：同一种手里已有 3 件就不再买", g.SN1 == 2 and g.SN2 >= 3)
M = lambda target, *ps: g.ForeverQuantPricing.Mistakes(L.table_from(dict(name="x", item_id=101, cost=1000, target=target)), L.table_from(list(ps)))
check("一件 20s、后面三件 60s 起：标错的压价单，买 1 件，参照 60s", M(5000, 2000, 6000, 6200, 6500) == (1, 6000))
check("两件 20s 上下、后面都 60s 起：买 2 件", M(5000, 2000, 2200, 6000, 6200) == (2, 6000))
check("三件都 20s 上下：那是行情，不买", M(5000, 2000, 2100, 2200, 6000, 6200)[0] == 0 if isinstance(M(5000, 2000, 2100, 2200, 6000, 6200), tuple) else M(5000, 2000, 2100, 2200, 6000, 6200) == 0)
check("只比后面便宜三成：正常压价，不买", (M(5000, 4200, 6000, 6200) or 0) in (0, (0,)))
check("后面只有一件挂天价：不信它，按原目标价当参照", M(5000, 2000, 90000) == (1, 5000))
check("只有这一件、不到原目标价一半：买", M(5000, 2000) == (1, 5000))
check("转手赚不到 15s 的不买", (M(3000, 1400, 3000, 3100) or 0) in (0, (0,)))
def rehold(cost, last, n, iid=101): return L.table_from(dict(name="x", item_id=iid, cost=cost, target=last, relist=n))
g.SELL = L.table_from({101: 300})
L.execute("C_Item.GetItemInfo = function(id) return '物品' .. id, nil, QUALITY[id] or 1, 20, 15, nil, nil, nil, nil, nil, SELL[id] or 0 end")
h = rehold(1500, 6000, 1); D(h, L.table_from([])); check("流拍一次、没有同款：比上次的 60s 降 15% 挂 51s", h.post == 5100)
h = rehold(1500, 6000, 2); D(h, L.table_from([9000])); check("流拍两次、只有一件同款挂得更贵：不往上抬，降到 43s", h.post == 4300)
h = rehold(1500, 6000, 1); D(h, L.table_from([5000, 5200, 5500])); check("流拍后同款有三件 50s 起：跟市场，挂 48s", h.post == 4800)
h = rehold(1500, 2000, 4); D(h, L.table_from([])); check("逐步打折不守成本：成本 15s 的货第四次降到 10s 照挂", h.post == 1000 and not h.vendor)
h = rehold(1500, 400, 3); D(h, L.table_from([])); check("降到拍卖行到手不如卖店（商店收 3s）：不再上架，标成该卖店", h.vendor and h.fail >= 2 and h.post is None)
h = rehold(1500, 6000, 0.25); D(h, L.table_from([300, 310])); check("同款两件按商店价在抛、自己才流拍一次：不判卖店，先不挂等一等", not h.vendor and h.post is None and h.wait and (h.fail or 0) < 2)
h.lowSince = h.lowSince - 13 * 3600; D(h, L.table_from([300, 310])); check("抛货的 12 小时还在：不等了，按自己的降价挂 57s，仍不卖店", not h.vendor and h.post == 5700)
h = L.table_from(dict(name="x", item_id=101, cost=1500, target=6000, relist=0.25, vendor=True, fail=9))
h2 = L.table_from(dict(name="x", item_id=101, cost=1500, target=400, relist=3, vendor=True, fail=9))
g.TMPH = L.table_from([h, h2])
L.execute("local old = ForeverQuantDB.holdings; ForeverQuantDB.holdings = TMPH; UNV = ForeverQuantPricing.Unvendor(); ForeverQuantDB.holdings = old")
check("以前被误判卖店的放回待上架，真降到底的不动", g.UNV == 1 and not h.vendor and not h.fail and h2.vendor)
L.execute("""
    local T, P = ForeverQuantTrade, ForeverQuantPricing
    local real = P.OwnSold
    P.OwnSold = function(n) return n == '老货' and 5000 or (n == '贵货' and 40000) or nil end
    BA = { T.Baited({ strategy = 'GEAR', name = '老货' }, 200400), T.Baited({ strategy = 'GEAR', name = '老货' }, 9000),
           T.Baited({ strategy = 'GEAR', name = '没卖过' }, 20000), T.Baited({ strategy = 'GEAR', name = '贵货' }, 20000),
           T.Baited({ strategy = 'BLUE', name = '老货' }, 200400), T.Baited({ strategy = 'GEAR', name = '老货', marked = 'want' }, 200400),
           T.Baited({ strategy = 'GEAR', name = '老货', marked = 'want', guard = true }, 50000) }
    local old = ForeverQuantDB.anchor
    ForeverQuantDB.anchor = { ['老货'] = { p = 485300 } }
    BH = { name = '老货', item_id = 101, cost = 500, target = 485300, anchor = 485300, relist = 0.25 }
    BS = P.Slow(BH)
    BH2 = { name = '贵货', item_id = 101, cost = 500, target = 90000, anchor = 90000 }
    BS2 = P.Slow(BH2)
    BH3 = { name = '老货', item_id = 101, cost = 500, target = 485300, anchor = 485300, blue = true }
    BS3 = P.Slow(BH3)
    P.OwnSold, ForeverQuantDB.anchor = real, old""")
BA = [bool(g.BA[i]) for i in range(1, 8)]; print(BA)
check("绿装买入闸：50 银的货要 20 金不买；1 金以内照常；没卖出过的超过 1 金不买；自己卖 4 金的 2 金照买；蓝装、亲手标要的不管；保护性收货也拦",
      BA == [True, False, True, False, False, False, True])
check("绿装卖货点被别人的挂价带到 48 金（自己只卖 50 银）：不算走差价，目标价拉回自己的成交价；自己真卖过 4 金的 9 金卖货点不动；蓝装不动",
      (g.BS, g.BH.target, g.BH.anchor, g.BS2, g.BH2.anchor, g.BS3) == (False, 5000, None, True, 90000, True))
g.ForeverQuantDB.ledger = L.table_from([f"{T}|BUY|101|0|1|1500|x|", f"{T+9}|VENDOR|101|0|1|300|x|"])
S = Lg.Stats()
check("卖店记账：收回 3s 算现金，亏 12s 算进净赚，不再压货", (S.back[2], S.profit[2], S.heldCost, S.vendorN[2]) == (300, -1200, 0, 1))

# ---- 背包里找流拍退回来的货
SAVE = (g.ForeverQuantDB.ledger, g.ForeverQuantDB.holdings, g.ForeverQuantDB.known)
now = int(g.NOW)
g.ForeverQuantDB.ledger = L.table_from([
    f"{now-40000}|BUY|501|7|1|1000|甲|", f"{now-39000}|POST|501|7|1|6000|甲|dep=10,dur=2",          # 还标着在售，其实退回来了
    f"{now-40000}|BUY|502|7|1|1000|乙|", f"{now-39000}|POST|502|7|1|6000|乙|dep=10,dur=2", f"{now-100}|SOLD|0|0|1|0|乙|补记",   # 被对账误记成卖出
    f"{now-40000}|BUY|503|7|1|1000|丙|", f"{now-39000}|POST|503|7|1|6000|丙|dep=10,dur=2", f"{now-100}|SOLD|0|0|1|0|丙|",       # 亲眼看到卖出消息的
    f"{now-40000}|BUY|504|7|1|1000|丁|", f"{now-30000}|USED|504|0|1|1000|丁|",                       # 标成自用的
    f"{now-40000}|BUY|505|7|1|1000|戊|",                                                             # 买了还在待上架
])
g.ForeverQuantDB.holdings = L.table_from([L.table_from(dict(item_id=505, suffix_id=7, name="戊", cost=1000, target=5000))])
g.ForeverQuantDB.known = L.table()
L.execute("C_Container.GetContainerItemLink = C_Container.GetContainerItemLink or function() return nil end")
L.execute("ForeverQuantLedger.BagNames = function() return { ['甲'] = 1, ['乙'] = 1, ['丙'] = 1, ['丁'] = 1, ['戊'] = 1, ['路人'] = 2 } end")
n = Lg.BagCheck()
hn = sorted(h.name for h in g.ForeverQuantDB.holdings.values())
check("背包里的货：在售的记流拍、误记卖出的更正，都放回待上架；真卖出的、自用的、本来就待上架的、无关的不动",
      n == 2 and hn == ["乙", "戊", "甲"])
Lg.Build(); st = {r.name: r.status for r in Lg.rows.values() if r.price}
check("账上两笔都改成流拍，成本放回压货", st["甲"] == "expired" and st["乙"] == "expired" and st["丙"] == "sold" and Lg.Stats().heldCost >= 3000)
check("流拍放回的带流拍次数（重挂会打折）", all((h.relist or 0) == 1 for h in g.ForeverQuantDB.holdings.values() if h.name in ("甲", "乙")))
check("再检查一遍不会重复放", Lg.BagCheck() == 0 and len(list(g.ForeverQuantDB.holdings.values())) == 3)
g.ForeverQuantDB.durHours = None
Lg.LearnDur(2, now - 3600, 7 * 3600 - 60)
check("从剩余时间学到这一档是 8 小时", Lg.DurHours(2) == 8 and Lg.DurHours(3) == 24 and Lg.DurHours(1) == 2)
g.ForeverQuantDB.durHours = None
g.ForeverQuantDB.ledger, g.ForeverQuantDB.holdings, g.ForeverQuantDB.known = SAVE
L.execute("ForeverQuantLedger.BagNames = ALL_IN_HAND")

# ---- 没到账的钱：以拍卖行报的为准
SAVE2 = (g.ForeverQuantDB.ledger, g.OWNED)
now = int(g.NOW)
g.ForeverQuantDB.ledger = L.table_from([
    f"{now-9000}|BUY|601|7|1|1000|子|", f"{now-8000}|POST|601|7|1|6000|子|dep=10,dur=2",
    f"{now-9000}|BUY|602|7|1|1000|丑|", f"{now-8000}|POST|602|7|1|4000|丑|dep=10,dur=2",
    f"{now-9000}|BUY|603|7|1|1000|寅|", f"{now-8000}|POST|603|7|1|9000|寅|dep=10,dur=2", f"{now-7000}|SOLD|0|0|1|0|寅|补记",   # 近两小时前卖的，早到账了
])
lk = lambda i, n: f"|cff1eff00|Hitem:{i}:0:0:0:0:0:7|h[{n}]|h|r"
g.OWNED = L.table_from([
    L.table_from(dict(itemLink=lk(601, "子"), status=1, buyoutAmount=6000, timeLeftSeconds=1200)),     # 卖了 40 分钟，还要等 20 分钟
    L.table_from(dict(itemLink=lk(602, "丑"), status=0, buyoutAmount=4000, timeLeftSeconds=50000)),    # 还在卖
])
Lg.Reconcile()
S = Lg.Stats()
check("没到账的钱 = 拍卖行报的已售出那一笔（扣抽成），早到账的和还在卖的不算", (S.transit, S.transitN, S.transitExact) == (5700, 1, True))
Lg.Build(); r = [r for r in Lg.rows.values() if r.name == "子"][0]
check("补记的卖出时间用拍卖行报的（40 分钟前），不是对账的时刻", r.status == "sold" and abs((now - r.sold) - 2400) <= 2)
g.NOW = now + 1300
check("过了到账时间就不再算在路上", Lg.Stats().transit == 0)
g.NOW = now
Lg.pend = None
g.ForeverQuantDB.ledger, g.OWNED = SAVE2

# ---- 自用只认真在手里的
SAVE4 = (g.ForeverQuantDB.ledger, g.ForeverQuantDB.holdings)
g.ForeverQuantDB.ledger = L.table_from([
    f"{T}|BUY|701|0|1|1000|早挂了的|", f"{T+10}|POST|701|0|1|5000|早挂了的|dep=1,dur=2", f"{T+20}|USED|701|0|1|1000|早挂了的|",       # 多记的待上架被清掉时误记的自用
    f"{T}|BUY|702|0|1|2000|真留着的|", f"{T+20}|USED|702|0|1|2000|真留着的|",
    f"{T}|BUY|703|0|1|3000|又挂了的|", f"{T+20}|USED|703|0|1|3000|又挂了的|", f"{T+30}|POST|703|0|1|9000|又挂了的|dep=1,dur=2",
    f"{T}|BUY|704|0|1|1100|甲后缀|", f"{T+1}|BUY|704|0|1|2200|乙后缀|", f"{T+5}|POST|704|0|1|8000|乙后缀|dep=1,dur=2",
])
sm = Lg.Build(); S = Lg.Stats()
rows = {r.name: r for r in Lg.rows.values()}
check("账上没有可销批次的「自用」不算数；真留着的才算", S.usedN[2] == 1 and S.used[2] == 2000 and sm.ghostUsed == 1)
check("标了自用后来又挂出去的：自用作废，成本接到上架那一笔", [r.cost for r in Lg.rows.values() if r.name == "又挂了的" and r.status == "open"] == [3000])
check("同一个物品 ID 的不同后缀：上架先配同名的买入批次", [r.cost for r in Lg.rows.values() if r.name == "乙后缀" and r.status == "open"] == [2200])
g.ForeverQuantDB.ledger = L.table_from([f"{T}|BUY|705|0|1|1000|在包里|"])
g.ForeverQuantDB.holdings = L.table_from([L.table_from(dict(item_id=705, name="在包里", cost=1000, target=5000)),
                                          L.table_from(dict(item_id=706, name="不存在", cost=900, target=5000))])
L.execute("OLD_BN = ForeverQuantLedger.BagNames; ForeverQuantLedger.BagNames = function() return { ['在包里'] = 1 } end")
g.ForeverQuantModes.ClearPending()
used = [x for x in g.ForeverQuantDB.ledger.values() if "|USED|" in x]
check("清空待上架：在背包里的记自用，背包里没有的直接删、不记账", len(used) == 1 and "在包里" in used[0] and len(list(g.ForeverQuantDB.holdings.values())) == 0)
L.execute("ForeverQuantLedger.BagNames = OLD_BN")
g.ForeverQuantDB.ledger, g.ForeverQuantDB.holdings = SAVE4

# ---- 挂价不跟着别人的虚高挂价走；改价重挂
SAVE6 = (g.ForeverQuantDB.ledger, g.ForeverQuantDB.holdings, g.OWNED)
g.ForeverQuantDB.ledger = L.table_from([
    f"{T}|BUY|801|0|1|2200|卖过的|", f"{T+10}|POST|801|0|1|10000|卖过的|dep=1,dur=2", f"{T+600}|SOLD|0|0|1|0|卖过的|补记",
    f"{T}|BUY|801|0|1|2200|卖过的|", f"{T+20}|POST|801|0|1|11000|卖过的|dep=1,dur=2", f"{T+900}|SOLD|0|0|1|0|卖过的|补记",
])
Lg.Build()
h = L.table_from(dict(name="卖过的", item_id=801, cost=2200, target=9700)); D(h, L.table_from([30000, 31000, 32000]))
check("同款都挂 3 金，但自己前两件是 1 金上下卖的：挂价不超过自己卖出价中位的 1.3 倍", h.post == 13000)
h = L.table_from(dict(name="卖过的", item_id=801, cost=2200, target=28200, relist=1)); D(h, L.table_from([30000, 31000, 32000]))
check("标高到 2.8 金流拍了一次：重挂时回到自己卖出价中位 1 金，不再跟同款的 3 金", h.post == 10000)
h = L.table_from(dict(name="卖过的", item_id=801, cost=2200, target=10000, relist=2)); D(h, L.table_from([30000, 31000, 32000]))
check("按 1 金挂又流拍：再降一成到 90 银", h.post == 9000)
h = L.table_from(dict(name="没卖过的", item_id=802, cost=2200, target=9700)); D(h, L.table_from([30000, 31000, 32000]))
check("没有自己的卖出记录：照旧跟同款", h.post > 28000)
lk = lambda i, n: f"|cff1eff00|Hitem:{i}:0:0:0:0:0:7|h[{n}]|h|r"
own = lambda aid, price, st=0: L.table_from(dict(auctionID=aid, itemLink=lk(801, "卖过的"), status=st, buyoutAmount=price, itemKey=L.table_from(dict(itemID=801))))
g.OWNED = L.table_from([own(1, 29100), own(2, 28200), own(3, 27100), own(4, 11000), own(5, 30000, 1)])
L.execute("CANCELLED = {}; C_AuctionHouse.CancelAuction = function(id) CANCELLED[#CANCELLED + 1] = id end; C_AuctionHouse.CanCancelAuction = function() return true end")
g.ForeverQuantDB.holdings = L.table()
Tr = g.ForeverQuantTrade
g.ForeverQuantAction.key, g.ForeverQuantAction.keyIdx = "F6", 1
n = Tr.Reprice(801, 2, 11500)
check("改价重挂：只排挂得比新价贵的，从最贵的开始，要几件排几件；已售出的不碰", n == 2 and [c.auctionID for c in Tr.cancelQ.values()] == [1, 2])
Tr.cancelAt = 0; Tr.CancelOne()
hs = list(g.ForeverQuantDB.holdings.values())
check("撤一件：撤的是最贵那件，放进待上架并钉死新价", list(g.CANCELLED.values()) == [1] and len(hs) == 1 and hs[0].fixed == 11500)
check("撤单之间留间隔，不连着撤", not Tr.CancelOne() and len(list(g.CANCELLED.values())) == 1)
Tr.cancelQ = L.table(); Tr.repriced = None
Lg.Build()
n = Tr.AutoReprice()
q = [(c.auctionID, c.price) for c in Tr.cancelQ.values()]
check("自动纠正：挂价比自己卖出价中位高一半以上的排去撤，新价 = 卖出价中位的 1.1 倍；挂得合理的和已售出的不动",
      n == 3 and sorted(q) == [(1, 11000), (2, 11000), (3, 11000)])
check("同一批挂单不会重复排", Tr.AutoReprice() == 0)
Tr.cancelQ = L.table(); Tr.repriced = None
g.ForeverQuantDB.ledger, g.ForeverQuantDB.holdings, g.OWNED = SAVE6
L.execute("C_AuctionHouse.CancelAuction = nil; C_AuctionHouse.CanCancelAuction = nil")

# ---- 囤够了就不再买
SAVE7 = (g.ForeverQuantDB.ledger, g.ForeverQuantDB.holdings)
Tr = g.ForeverQuantTrade
now = int(g.NOW)
gop = lambda name: L.table_from(dict(item_id=7, suffix_id=2, name=name, strategy="GEAR", ikey=L.table(), key=name, max_unit_price=1000, target_unit_price=5000, stars=3, verified=True))
g.ForeverQuantDB.holdings = L.table_from([L.table_from(dict(item_id=7, name="走得慢的", cost=1000, target=5000))])
g.ForeverQuantDB.ledger = L.table_from([
    f"{now-5000}|BUY|7|0|1|1000|走得慢的|", f"{now-4000}|POST|7|0|1|5000|走得慢的|dep=1,dur=2",                                   # 挂着 1 件 + 待上架 1 件 = 2 件，没卖出
    f"{now-9000}|BUY|8|0|1|1000|走得快的|", f"{now-8000}|POST|8|0|1|5000|走得快的|dep=1,dur=2", f"{now-7000}|SOLD|0|0|1|0|走得快的|补记",
    f"{now-9000}|BUY|8|0|1|1000|走得快的|", f"{now-8000}|POST|8|0|1|5000|走得快的|dep=1,dur=2", f"{now-6000}|SOLD|0|0|1|0|走得快的|补记",
    f"{now-900}|BUY|8|0|1|1000|走得快的|", f"{now-800}|POST|8|0|1|5000|走得快的|dep=1,dur=2",
    f"{now-900}|BUY|8|0|1|1000|走得快的|", f"{now-700}|POST|8|0|1|5000|走得快的|dep=1,dur=2",
])
Tr.stockAt = None
check("手里已有 2 件、一天没卖出 2 件：囤够了，不再买", g.ForeverQuantVerdict(gop("走得慢的")) == "full")
check("手里有 2 件但一天卖出过 2 件：走得快，照买", g.ForeverQuantVerdict(gop("走得快的")) == "buy")
check("手里没有的：照买", g.ForeverQuantVerdict(gop("新货")) == "buy")
g.ForeverQuantDB.holdings = L.table(); Tr.stockAt = None
check("手里只有 1 件、最近一天一件没卖出：也不再买第二件", g.ForeverQuantVerdict(gop("走得慢的")) == "full")
g.ForeverQuantDB.holdings = L.table_from([L.table_from(dict(item_id=7, name="走得慢的", cost=1000, target=5000))]); Tr.stockAt = None
w = gop("走得慢的"); w.marked, w.wantGap = "want", 0
check("标过「要」的也受这条限制（不会自己越买越多）", g.ForeverQuantVerdict(w) == "full")
g.ForeverQuantDB.ledger, g.ForeverQuantDB.holdings = SAVE7

# ---- 多次流拍的货：买的时候要罚
def flops(name, n, sold=0, age=0):
    out, t = [f"{now-90000-age}|BUY|9|0|1|1000|{name}|"], now - 80000 - age
    for i in range(n):
        out += [f"{t}|POST|9|0|1|5000|{name}|dep=1,dur=2", f"{t+7300}|EXPIRED|9|0|1|0|{name}|"]
        t += 8000
    for i in range(sold):
        out += [f"{t}|BUY|9|0|1|1000|{name}|", f"{t+10}|POST|9|0|1|5000|{name}|dep=1,dur=2", f"{t+600}|SOLD|9|0|1|4000|{name}|"]
        t += 1000
    return out
g.ForeverQuantDB.holdings = L.table()
g.ForeverQuantDB.ledger = L.table_from(flops("流拍一次", 1) + flops("流拍两次", 2) + flops("流拍三次", 3) + flops("流拍四次", 4)
                                       + flops("流拍四次卖两次", 4, sold=2) + flops("很久以前流拍", 4, age=8 * 86400))
Tr.stockAt = None
fop = lambda name, target=4000: L.table_from(dict(item_id=9, suffix_id=0, name=name, strategy="GEAR", ikey=L.table(), key=name, max_unit_price=1000, target_unit_price=target, stars=3, verified=True))
check("流拍一次：不罚", Tr.Flop("流拍一次") is None and g.ForeverQuantVerdict(fop("流拍一次")) == "buy")
check("流拍两次：目标价按 75% 算，差价还够就照买", Tr.Flop("流拍两次")[0] == 0.75 and g.ForeverQuantVerdict(fop("流拍两次")) == "buy")
check("流拍两次：打完折差价不够了就不买", g.ForeverQuantVerdict(fop("流拍两次", 3000)) == "flop")
check("流拍三次：目标价按 50% 算，4 倍差价的货不买、6 倍的还买",
      Tr.Flop("流拍三次")[0] == 0.5 and g.ForeverQuantVerdict(fop("流拍三次")) == "flop" and g.ForeverQuantVerdict(fop("流拍三次", 6000)) == "buy")
check("流拍四次：再便宜也不买", Tr.Flop("流拍四次")[0] == 0 and g.ForeverQuantVerdict(fop("流拍四次", 90000)) == "flop")
check("卖出一件抵一次流拍：流拍四次、卖出两次，按两次罚", Tr.Flop("流拍四次卖两次")[0] == 0.75)
check("流拍满 7 天不再算", Tr.Flop("很久以前流拍") is None)
o = fop("流拍三次"); g.ForeverQuantVerdict(o)
check("判完之后目标卖价原样不动", o.target_unit_price == 4000)
w = fop("流拍四次"); w.marked, w.wantGap = "want", 0
check("标过「要」的也受罚", g.ForeverQuantVerdict(w) == "flop")
n = fop("流拍四次", 1100)
check("本来就不买的照旧显示原来的结论，不显示流拍多", g.ForeverQuantVerdict(n) != "flop")
# ---- 只接卖出过的货
g.ForeverQuantDB.holdings = L.table()
g.ForeverQuantDB.ledger = L.table_from([f"{now-9000}|BUY|8|0|1|1000|卖出过的|", f"{now-8000}|POST|8|0|1|5000|卖出过的|dep=1,dur=2", f"{now-7000}|SOLD|0|0|1|0|卖出过的|拍卖行"])
Tr.stockAt = None; g.ForeverQuantDB.buyNew = None
check("卖出过的货：照买", g.ForeverQuantVerdict(gop("卖出过的")) == "buy")
check("从没经手过的新货：不拦，照评分买", g.ForeverQuantVerdict(gop("新货")) == "buy")
g.ForeverQuantDB.ledger = L.table_from([f"{now-9000}|BUY|8|0|1|1000|卖出过的|", f"{now-8000}|POST|8|0|1|5000|卖出过的|dep=1,dur=2", f"{now-7000}|SOLD|0|0|1|0|卖出过的|拍卖行",
                                        f"{now-6000}|BUY|9|0|1|1000|挂着没卖|", f"{now-5000}|POST|9|0|1|5000|挂着没卖|dep=1,dur=2"])
g.ForeverQuantDB.holdings = L.table_from([L.table_from({"name": "刚买还没挂"})])
Tr.stockAt = None
check("挂着还没卖出过的：不再加仓（手里有 1 件、一天没卖出，先按「囤够了」拦下）", g.ForeverQuantVerdict(gop("挂着没卖")) == "full")
check("刚买进、还在手里没挂的：不再加仓", g.ForeverQuantVerdict(gop("刚买还没挂")) == "full")
check("卖出过的货不受影响", g.ForeverQuantVerdict(gop("卖出过的")) == "buy")
w = gop("挂着没卖"); w.marked, w.wantGap = "want", 0
check("你亲手标「要」的：手里那件没卖掉之前也不买第二件", g.ForeverQuantVerdict(w) == "full")
lowgap = gop("挂着没卖"); lowgap.target_unit_price = 1100
check("本来就不买的：照旧显示原来的结论", g.ForeverQuantVerdict(lowgap) != "new")
g.ForeverQuantDB.buyNew = True; Tr.stockAt = None
check("/fq new on：手里那件没卖掉之前仍然不买第二件", g.ForeverQuantVerdict(gop("挂着没卖")) == "full")
g.ForeverQuantDB.holdings = L.table()
# ---- 保护性收货
def sold_then_open(name, n_sold, opens):
    out = []
    for i in range(n_sold):
        out += [f"{now-90000-i}|BUY|8|0|1|1000|{name}|", f"{now-80000-i}|POST|8|0|1|6000|{name}|dep=1,dur=2", f"{now-70000-i}|SOLD|0|0|1|0|{name}|拍卖行"]
    for i, p in enumerate(opens):
        out += [f"{now-900-i}|BUY|8|0|1|1000|{name}|", f"{now-800-i}|POST|8|0|1|{p}|{name}|dep=1,dur=2"]
    return out
g.ForeverQuantDB.holdings = L.table()
g.ForeverQuantDB.ledger = L.table_from(sold_then_open("挂着一件", 3, [6000]) + sold_then_open("挂着三件", 3, [6000, 6200, 6400]) + sold_then_open("卖得少", 2, [6000]) + sold_then_open("没挂着", 3, []))
Tr.stockAt = None; g.ForeverQuantDB.guard = None; g.MONEY = 10 ** 7; was_on = Tr.on; Tr.on = True
check("挂着 1 件：收货线是我们挂价的 75%", Tr.GuardLine("挂着一件")[0] == 4500)
check("挂着 3 件：线降到 66%", Tr.GuardLine("挂着三件")[0] == 3960)
check("自己卖出不到 3 次的、没挂着的：不做", Tr.GuardLine("卖得少") is None and Tr.GuardLine("没挂着") is None)
check("压到线以下、别人只有 1 件：收", Tr.GuardWant("挂着一件", 4400, 1) is True)
check("只便宜一点：不收", Tr.GuardWant("挂着一件", 5500, 1)[0] is False)
check("别人同款有 3 件：是行情，不收", Tr.GuardWant("挂着一件", 4000, 3)[0] is False)
Tr.GuardCount("挂着一件", 4400); Tr.GuardCount("挂着一件", 4400)
check("同一种货一天收过 2 件：不再收", Tr.GuardWant("挂着一件", 4000, 1)[0] is False)
g.ForeverQuantDB.guard.daily = 9000
check("今天的总额用完：不收", Tr.GuardWant("挂着三件", 3000, 1)[0] is False)
g.ForeverQuantDB.guard.daily = None; Tr.on = False
check("「自动买入」没开：不收", Tr.GuardWant("挂着三件", 3000, 1)[0] is False)
Tr.on = True
gd = gop("挂着三件"); gd.guard, gd.marked, gd.max_unit_price, gd.target_unit_price = True, "want", 3000, 6000
check("保护性收货的候选：手里已有三件也照买（不受「囤够了」限制）", g.ForeverQuantVerdict(gd) == "buy")
gd.marked = "no"
check("你标过「不要」的：不收", g.ForeverQuantVerdict(gd) != "buy")
g.ForeverQuantDB.guard = None
e3 = L.table_from(dict(kn=L.table_from(dict(id=8, name="挂着三件", suffix=7, target=6000, buy=1500, stars=3, best=3, ilvl=30)), ikey=L.table()))
Pl = g.ForeverQuantPool
o3 = Pl.Judge(e3, L.table_from([1500, 6000, 6200, 6400]))
check("压得特别狠（到我们挂价的四分之一）、手里还挂着三件：按保护性收货买，不被「囤够了」拦下；自己那三件不算别人的同款",
      o3 is not None and o3.guard and g.ForeverQuantVerdict(o3) == "buy" and o3.target_unit_price == 6000)
g.ForeverQuantDB.guard = None
o4 = Pl.Judge(e3, L.table_from([1500, 1600, 1700, 1800, 6000, 6200, 6400]))
check("别人有四件都挂得很低：是行情，不当保护性收货；普通候选又因为手里有货算囤够了，不买",
      o4 is None or (not o4.guard and g.ForeverQuantVerdict(o4) != "buy"))
# ---- 被压价的撤下来重挂
def mine(aid, name, price, left_h):
    return L.table_from(dict(auctionID=aid, itemLink=f"|cff1eff00|Hitem:8:0|h[{name}]|h|r", status=0, buyoutAmount=price, timeLeftSeconds=left_h * 3600,
                             itemKey=L.table_from(dict(itemID=8))))
SAVE_U = g.OWNED
g.ForeverQuantDB.guard = None; g.ForeverQuantDB.under = None; Tr.cancelQ = L.table(); Tr.repriced = L.table()
g.ForeverQuantDB.walk = L.table_from(dict(on=True))
g.OWNED = L.table_from([mine(1, "挂着一件", 6000, 4), mine(2, "挂着三件", 6000, 7), mine(3, "挂着三件", 6200, 4.5), mine(4, "挂着三件", 6400, 1)])
check("压得深到该买下来的：归保护性收货，不撤", Tr.UnderSee("挂着一件", 8, 4000) is False)
check("浅压价、我们那件挂了 4 小时：撤下来", Tr.UnderSee("挂着一件", 8, 5500) is True and len(Tr.cancelQ) == 1 and Tr.cancelQ[1].price == 0 and Tr.cancelQ[1].ref == 5500)
check("同一种货已经在排队：不重复撤", Tr.UnderSee("挂着一件", 8, 5400) is False)
check("三件里只撤挂够 3 小时、又不是快到期的那件（刚挂 1 小时的、只剩 1 小时的不动）",
      Tr.UnderSee("挂着三件", 8, 5800) is True and Tr.cancelQ[2].auctionID == 3)
Tr.cancelQ = L.table()
check("撤过一次的那张单不再撤", Tr.UnderSee("挂着一件", 8, 5500) is False)
Tr.repriced = L.table()
check("贴着对方价重挂不赚（扣手续费不到买入价 1.1 倍）：不撤", Tr.UnderSee("挂着一件", 8, 1100) is False)
check("没被压（对方不比我们便宜）：不撤", Tr.UnderSee("挂着一件", 8, 6000) is False)
g.ForeverQuantDB.walk.on = False
check("自动取信没开：不撤（撤下来没人取）", Tr.UnderSee("挂着一件", 8, 5500) is False)
g.ForeverQuantDB.walk.on = True; g.ForeverQuantDB.under.off = True
check("/fq under off：不撤", Tr.UnderSee("挂着一件", 8, 5500) is False)
g.ForeverQuantDB.under.off = None; g.ForeverQuantDB.under.n = 30
check("一天撤满 30 件：不再撤", Tr.UnderSee("挂着一件", 8, 5500) is False)
g.ForeverQuantDB.under = None; Tr.on = False
check("「自动买入」没开：不撤", Tr.UnderSee("挂着一件", 8, 5500) is False)
g.OWNED = SAVE_U; Tr.cancelQ = L.table(); Tr.repriced = L.table(); g.ForeverQuantDB.under = None; g.ForeverQuantDB.walk = None
Tr.on = was_on; g.ForeverQuantDB.guard = None
# ---- 「鬼子进村」：没全开就全开，全开着再点一次全关
M = g.ForeverQuantModes
L.execute("""
GOODS_ON = false
ForeverQuantGoods = { On = function() return GOODS_ON end, Toggle = function() GOODS_ON = not GOODS_ON end }
ForeverQuantWalk = { Ready = function() local c = ForeverQuantDB.walk; return c ~= nil and c.path ~= nil end,
    Slash = function(a) ForeverQuantDB.walk.on = (a == "on") end }
""")
try:
    g.ForeverQuantDB.walk = L.table_from(dict(on=False, s=1, c=0, path=L.table_from([L.table_from(dict(x=0, y=0, f=0)), L.table_from(dict(x=5, y=0, f=0))])))
    start = (bool(M.sniping()), bool(M.pressing()))
    M.allFlag = None
    if M.sniping(): M.Snipe()
    if M.pressing(): M.Press()
    M.All()
    on_all = M.walking() and g.ForeverQuantGoods.On() and M.sniping() and M.pressing() and Tr.blue.scan and Tr.blue.buy and Tr.blue.post
    M.All()
    off_all = not (M.sniping() or M.pressing() or Tr.blue.scan or Tr.blue.buy or Tr.blue.post or g.ForeverQuantGoods.On() or M.walking())
    check("鬼子进村：点一次全部打开（含大宗、自动取信），再点一次全部关掉", bool(on_all) and bool(off_all))
    g.ForeverQuantDB.walk = L.table()
    M.All()
    check("路线没录时：其余照样全开，自动取信不开", bool(M.sniping() and g.ForeverQuantGoods.On()) and not M.walking())
    M.All()
    check("……再点一次照样全关", not (M.sniping() or M.pressing() or g.ForeverQuantGoods.On() or Tr.blue.buy))
    if start[0] != bool(M.sniping()): M.Snipe()
    if start[1] != bool(M.pressing()): M.Press()
finally:
    g.ForeverQuantDB.walk = None
    L.execute("ForeverQuantGoods, ForeverQuantWalk = nil, nil")
# ---- 上架先后：快货先挂
def hist(name, tooks, flops=0):
    out = []
    for i, tk in enumerate(tooks):
        out += [f"{now-50000+i*10}|BUY|8|0|1|1000|{name}|", f"{now-40000+i*10}|POST|8|0|1|6000|{name}|dep=1,dur=2", f"{now-40000+i*10+tk}|SOLD|0|0|1|0|{name}|拍卖行"]
    for i in range(flops):
        out += [f"{now-90000+i*10}|BUY|8|0|1|1000|{name}|", f"{now-80000+i*10}|POST|8|0|1|6000|{name}|dep=1,dur=2", f"{now-50000+i*10}|EXPIRED|8|0|1|0|{name}|"]
    return out
g.ForeverQuantDB.ledger = L.table_from(hist("快货", [300, 600, 900, 1200]) + hist("慢货", [9000, 12000], flops=3) + hist("新来的", [300]))
Tr.stockAt = None
check("快货：一小时内卖掉的占十成；慢货：零；不足 4 次的不知道", Tr.Speed("快货") == 1 and Tr.Speed("慢货") == 0 and Tr.Speed("新来的") is None)
hs = L.table_from([L.table_from(dict(name=n, relist=r)) for n, r in (("慢货", 0), ("新来的", 0), ("快货", 1), ("快货", 0))])
order = [(h.name, h.relist) for h in Tr.PostOrder(hs).values()]
check("上架顺序：快货 → 流拍过一次的快货 → 没数据的 → 慢货", order == [("快货", 0), ("快货", 1), ("新来的", 0), ("慢货", 0)])
# ---- 独家提价
g.ForeverQuantDB.ledger = L.table_from([x for i in range(2) for x in (f"{now-9000-i}|BUY|8|0|1|1000|独家货|", f"{now-8000-i}|POST|8|0|1|{6000+i*400}|独家货|dep=1,dur=2", f"{now-7000-i}|SOLD|0|0|1|0|独家货|拍卖行")])
g.ForeverQuantLedger.Build()
solo = lambda relist=0: L.table_from(dict(name="独家货", item_id=101, cost=1000, target=3500, relist=relist))
D = g.ForeverQuantPricingDecide
h = solo(); D(h, L.table_from([])); check("只有我们在卖、自己卖出过两次（中位 60s）：挂 69s（提 15%）", h.post == 6900)
h = solo(); D(h, L.table_from([6500])); check("只有一件同款挂 65s：提价但不越过它", 6000 < h.post < 6500)
h = solo(); D(h, L.table_from([5000, 5200])); check("有两件同款在卖：不提，照旧跟市场价", h.post < 5000)
h = solo(1); D(h, L.table_from([])); check("流拍过的不提", h.post < 6000)
def two_sales(took):
    g.ForeverQuantDB.ledger = L.table_from([x for i, pr in enumerate((6000, 7000)) for x in (f"{now-9000+i*1000}|BUY|8|0|1|1000|独家货|", f"{now-8000+i*1000}|POST|8|0|1|{pr}|独家货|dep=1,dur=2", f"{now-8000+i*1000+took}|SOLD|0|0|1|0|独家货|拍卖行")])
    g.ForeverQuantLedger.Build()
two_sales(300)
check("最近两次都是 5 分钟卖掉：认作秒卖，取最近那次成交价 70s", g.ForeverQuantPricing.Fast("独家货") == 7000)
h = solo(); D(h, L.table_from([])); check("秒卖的按上次成交价再提 15%，但一步不超过中位的 1.3 倍：挂 78s", h.post == 7800)
two_sales(2000)
check("卖了半个多小时：不算秒卖", g.ForeverQuantPricing.Fast("独家货") is None)
h = solo(); D(h, L.table_from([])); check("不是秒卖：回到按中位提 15%，挂 69s", h.post == 6900)
g.ForeverQuantDB.ledger, g.ForeverQuantDB.holdings = SAVE7
Tr.stockAt = None
Tr.stockAt = None

# ---- 蓝色武器页的「买这把」
Tr = g.ForeverQuantTrade
g.ForeverQuantAction.key, g.ForeverQuantAction.keyIdx = "F6", 1
L.execute("C_AuctionHouse.MakeItemKey = function(id, lvl, suf) return { itemID = id, itemLevel = lvl, itemSuffix = suf } end")
row = L.table_from(dict(item_id=950, name="行内买的", ilvl=30, now=40000, typ=80000, recent=80000, high=95000))
Tr.queue, Tr.state, Tr.cur = L.table(), "idle", None
check("点「买这把」：排到买入队首，买价上限就是这一行显示的现价", Tr.BuyBlueRow(row) and Tr.queue[1].blueRow.item_id == 950 and Tr.queue[1].max_unit_price == 40000 and Tr.queue[1].strategy == "BLUE")
check("同一行正在买时再点不重复排", not Tr.BuyBlueRow(row) and len(list(Tr.queue.values())) == 1)
row0 = L.table_from(dict(item_id=951, name="没货的", ilvl=30, now=0, typ=80000))
check("没货的行点了没反应", not Tr.BuyBlueRow(row0))
Tr.queue = L.table()

# ---- 蓝武的卖出单独标出来
SAVE8 = g.ForeverQuantDB.ledger
L.execute("ForeverQuantRecommendations.blue = ForeverQuantRecommendations.blue or { at = 0, items = {} }; table.insert(ForeverQuantRecommendations.blue.items, { item_id = 960, name = '高亮蓝剑', kind = '单手剑', req = 20, cur = 1, qty = 1, typ = 1, low = 1, high = 1, recent = 1, spd = 1, points = 1 }); ForeverQuantLedger.blueNames = nil")
g.ForeverQuantDB.ledger = L.table_from([f"{T}|BUY|960|0|1|30000|高亮蓝剑|", f"{T+10}|POST|960|0|1|60000|高亮蓝剑|dep=1,dur=2",
                                        f"{T}|BUY|961|0|1|1000|普通绿装|", f"{T+10}|POST|961|0|1|5000|普通绿装|dep=1,dur=2"])
g.LAST = ""
Lg.OnSystemMessage("你拍卖的高亮蓝剑已经售出。")
check("蓝武卖出：聊天栏单独醒目地报一句，带卖价、买价、净赚", "蓝武卖出" in g.LAST and "高亮蓝剑" in g.LAST and "净赚" in g.LAST)
g.LAST = ""
Lg.OnSystemMessage("你拍卖的普通绿装已经售出。")
check("绿装卖出不报这句", "蓝武卖出" not in (g.LAST or ""))
Lg.Build()
cols = {c[1]: c[4] for c in g.ForeverQuantDebugCols("ledger").values()}
rb = [r for r in Lg.rows.values() if r.name == "高亮蓝剑"][0]; rg = [r for r in Lg.rows.values() if r.name == "普通绿装"][0]
check("买卖记录里蓝武那一行带记号和蓝色，状态写「蓝武 已卖出」", "◆" in cols["物品"](rb) and "蓝武" in cols["状态"](rb) and "◆" not in cols["物品"](rg) and "蓝武" not in cols["状态"](rg))
L.execute("table.remove(ForeverQuantRecommendations.blue.items); ForeverQuantLedger.blueNames = nil")
g.ForeverQuantDB.ledger = SAVE8

# ---- 查完当场买
Tr = g.ForeverQuantTrade
A = g.ForeverQuantAction; A.key, A.keyIdx = "F6", 1
def cand(**kw):
    return L.table_from(dict(dict(item_id=7, suffix_id=2, name="y", strategy="GEAR", ikey=L.table(), key="7:2:1000", max_unit_price=1000,
                                  target_unit_price=5000, stars=3, verified=True), **kw))
best = lambda price: L.table_from({"auctionID": 99, "buyoutAmount": price})
Tr.on, Tr.state, Tr.queue = True, "idle", L.table()
c = cand()
check("刚查完同款、该买的：不排队重查，当场进待买", Tr.Direct(c, best(1000)) and Tr.state == "ready" and Tr.ready.auctionID == 99 and Tr.done["7:2:1000"])
Tr.state, Tr.cur, Tr.ready = "idle", None, None
check("同一条挂单不会买第二次", not Tr.Direct(c, best(1000)))
check("最便宜的那条已经涨过建议买价：不买", not Tr.Direct(cand(key="7:2:b"), best(1200)) and Tr.state == "idle")
check("不够格的（二星差价不到 3 倍）：不买", not Tr.Direct(cand(key="7:2:c", stars=2, target_unit_price=2500), best(1000)))
Tr.on = False
check("自动买入关着：不买", not Tr.Direct(cand(key="7:2:d"), best(1000)))
Tr.on = True
# 建议那一列：动过手的写结果
col = [c for c in g.ForeverQuantDebugCols("gear").values() if c[1] == "建议"][0][4] if g.ForeverQuantDebugCols else None
if col:
    c2 = cand(key="7:2:z")
    check("没动过的写建议", "买" in col(c2) and "买到" not in col(c2))
    Tr.cur = c2; check("正在买的写买入中", "买入中" in col(c2)); Tr.cur = None
    Tr.outcome["7:2:z"] = "yes"; check("买到的写买到了", "买到了" in col(c2))
    Tr.outcome["7:2:z"] = "no"; check("没抢到的写没买到", "没买到" in col(c2))
Tr.on, Tr.state, Tr.queue = False, "idle", L.table()

# ---- 不打扰你看货
V = g.ForeverQuantView
L.execute("""
C_AuctionHouse = C_AuctionHouse or {}
C_AuctionHouse.IsThrottledMessageSystemReady = function() return true end
SENT = {}
C_AuctionHouse.SendSearchQuery = function(key) SENT[#SENT + 1] = key end
OLD_AH = AuctionHouseFrame
PAGE = { shown = true, itemKey = 'mine', IsShown = function(self) return self.shown end }
OVER = true
AuctionHouseFrame = { ItemBuyFrame = PAGE, IsMouseOver = function() return OVER end, IsShown = function() return true end }
""")
check("你的鼠标停在某件物品的挂单页上：后台查询先停", V.Hover() and not V.Ready())
g.OVER = False
check("鼠标移开：照常查，并记下把你那页冲掉了", V.Ready() and (V.Search("theirs", L.table(), False) or True) and V.dirty)
g.OVER = True
L.execute("VIEW_TICK = ForeverQuantView.frame"); V.Tick() if V.Tick else None
check("鼠标移回来：先把你那页重查一遍", list(g.SENT.values())[-1] == "mine" and not V.dirty and not V.Ready())
L.execute("AuctionHouseFrame = OLD_AH; ForeverQuantView.restoring = nil; C_AuctionHouse.SendSearchQuery = nil; C_AuctionHouse.IsThrottledMessageSystemReady = nil")

# ---- 高概率池
Pl = g.ForeverQuantPool
g.ForeverQuantDB.marks = L.table()
kn = lambda i, best, **kw: L.table_from(dict(dict(id=i, name="货%d" % i, suffix=7, target=6000, buy=1500, stars=best, best=best, ilvl=30, t=i), **kw))
g.ForeverQuantDB.known = L.table_from({"a": kn(1, 1), "b": kn(2, 2), "c": kn(3, 3), "d": kn(4, 3)})
g.ForeverQuantDB.marks["4:7"] = "no"; g.ForeverQuantDB.marks["1:7"] = "want"
order = [e.kn.id for e in Pl.Build().values()]
check("池子：标「要」的最先；标「不要」的不进", order[0] == 1 and 4 not in order and sorted(order) == [1, 2, 3])
# 规则换了：旧的"到过几星"作废；标「要」的还在池里；同一版本再调一次不动
g.ForeverQuantDB.ruleVer = "旧版本"
n = Pl.RuleReset()
order = [e.kn.id for e in Pl.Build().values()]
check("规则换了：到过二星三星的旧记录清掉（3 件），只剩标「要」的在池里",
      n == 3 and order == [1] and g.ForeverQuantDB.known["c"].best is None and g.ForeverQuantDB.known["c"].stars == 1
      and g.ForeverQuantDB.known["c"].verified is False and g.ForeverQuantDB.ruleAt is not None)
g.ForeverQuantDB.known["b"].best = 3
check("规则没变：再调一次不清", Pl.RuleReset() == 0 and g.ForeverQuantDB.known["b"].best == 3)
g.ForeverQuantDB.marks = L.table()
g.ForeverQuantDB.known = L.table_from({"a": kn(51, 3, target=4000, buy=1000), "b": kn(52, 2, target=9000, buy=1000), "c": kn(53, 2, target=3500, buy=1000),
                                       "d": kn(54, 3, target=2500, buy=500)})
g.ForeverQuantDB.ledger = L.table_from([f"{T}|POST|53|0|1|3500|货53|dep=1", f"{T+5}|SOLD|0|0|1|0|货53|"])
Pl.soldAt = None
Tr.stockAt = None
check("优先级：好卖的在前——卖出过的排在没卖出过的前面，没卖出过的之间按差价；能卖价不到 30s 的不进池",
      [e.kn.id for e in Pl.Build().values()] == [53, 52, 51])
g.ForeverQuantDB.ledger = L.table_from([f"{T}|POST|53|0|1|3500|货53|dep=1", f"{T+5}|SOLD|0|0|1|0|货53|",
                                        f"{T}|POST|51|0|1|4000|货51|dep=1", f"{T+5}|SOLD|0|0|1|0|货51|", f"{T+9}|POST|51|0|1|4000|货51|dep=1", f"{T+15}|SOLD|0|0|1|0|货51|"])
Tr.stockAt = None
check("卖出过两次的排在卖出过一次的前面", [e.kn.id for e in Pl.Build().values()] == [51, 53, 52] and Pl.Sell("货51")[1] == 2)
g.ForeverQuantDB.ledger = L.table()
Tr.stockAt = None
g.ForeverQuantDB.known = L.table_from({str(i): kn(i, 3, target=3000 + i * 10) for i in range(1, 131)})
ids = [e.kn.id for e in Pl.Build().values()]
check("池子封顶 100 件，留下的是差价最大的", len(ids) == 100 and min(ids) == 31)
g.ForeverQuantDB.favCap = 40
check("偏好位更少时按偏好位封顶", len(list(Pl.Build().values())) == 40)
g.ForeverQuantDB.favCap = None
# 蓝色武器超低价单
L.execute("ForeverQuantRecommendations.blue = ForeverQuantRecommendations.blue or { at = 0, items = {} }")
L.execute("table.insert(ForeverQuantRecommendations.blue.items, { item_id = 900, name = '测试蓝剑', kind = '单手剑', req = 19, ilvl = 24, cur = 80000, qty = 5, typ = 80000, low = 70000, high = 90000, recent = 80000, spd = 10, points = 100, snipe = '小号', line = 48000, ref = 80000, tier = 'A' })"); L.execute("ForeverQuantPool.tiers = nil")
g.ForeverQuantDB.known = L.table_from({str(i): kn(i, 3, target=3000 + i * 10) for i in range(1, 131)})
bl = list(Pl.Build().values())
check("蓝装也进偏好池：绿装够多时蓝装占自己那份（这里只有 1 把），总数不超过 100，绿装让出 1 个位子",
      len(bl) == 100 and bl[-1].kn.id == 900 and Pl.nBlue == 1 and Pl.nGreen == 99 and bl[-1].ilvl == 24)
g.ForeverQuantDB.known = L.table()
for i in range(901, 961):
    L.execute("table.insert(ForeverQuantRecommendations.blue.items, { item_id = %d, name = '蓝%d', ilvl = 30, spd = %d, snipe = '走量', line = 10000, ref = 20000, tier = '%s' })" % (i, i, i - 900, "A" if i % 2 else "C"))
bl = list(Pl.Build().values())
check("没有绿装时蓝装可以多占：61 把全进；A 档排在 C 档前面，同档日销高的在前",
      len(bl) == 61 and bl[0].kn.id == 959 and [e.kn.tier for e in bl[:31]].count("A") == 31)
g.ForeverQuantDB.known = L.table_from({str(i): kn(i, 3, target=3000 + i * 10) for i in range(1, 131)})
bl = list(Pl.Build().values())
check("绿装蓝装都多：蓝装占 40，绿装占 60", Pl.nBlue == 40 and Pl.nGreen == 60 and len(bl) == 100)
L.execute("for i = #ForeverQuantRecommendations.blue.items, 1, -1 do if ForeverQuantRecommendations.blue.items[i].item_id > 900 then table.remove(ForeverQuantRecommendations.blue.items, i) end end")
ents = Pl.BlueEntries()
check("要盯的蓝武单独成一份名单，带着档位", ents[900] is not None and ents[900].kn.tier == "A" and "小号" in ents[900].kn.blue)
mk = lambda iid, price, suf=0: L.table_from(dict(itemKey=L.table_from(dict(itemID=iid, itemSuffix=suf, itemLevel=24)), minPrice=price))
check("蓝武那一遍浏览的结果：没到买入线的不细查", len(list(Pl.BlueResults(L.table_from([mk(900, 60000), mk(12345, 100)])).values())) == 0 and Pl.blueSeen == 1)
q = list(Pl.BlueResults(L.table_from([mk(900, 70000), mk(900, 40000)])).values())
check("低于买入线的排去细查，用的是拍卖行给的物品键", len(q) == 1 and q[0].kn.id == 900 and L.eval("ForeverQuantPool.keys['900:0'].itemLevel") == 24)
check("蓝武那一遍顺带记下所有蓝武的现价和件数（「蓝色武器」页用）", L.eval("ForeverQuantPool.blueLive[900].price") == 40000 and L.eval("ForeverQuantPool.blueLive[900].qty") == 2)
Pl.pull = True; g.LAST = ""
Pl.BlueResults(L.table_from([mk(900, 70000)]))
check("点「刷新现价」拉回来后报一句，并且收起刷新中的状态", "现价已刷新" in g.LAST and not Pl.pull)
L.execute("ForeverQuantPool.blueLive = nil")
Pl.bq, Pl.wantBlue = None, None
check("接在快扫后面扫蓝武；已经在扫就不重复开", Pl.StartBlue(False) and Pl.bq is not None and not Pl.StartBlue(False) and Pl.Busy())
Pl.bq = None
e = ents[900]; e.ikey = L.table()
# 买断重挂（Pool.CORNER）：参照价 8 金。在售少、日销大、低价单全买下来花不了多少 → 买断，按参照价（或比上面最便宜的低一点）重挂
e.spd = 12
L.execute("ForeverQuantDB.cornerOff = nil; ForeverQuantPool.Budget().total = 5000000; ForeverQuantPool.Budget().unitHigh = 1500000")
oc = Pl.Judge(e, L.table_from([50000, 52000, 80000]))
check("买断重挂：三件在售、两件挂在参照价七成以下、日销 12 → 建议买，重挂价比上面那件低一点",
      oc is not None and oc.corner is not None and oc.corner.n == 2 and oc.corner.cost == 102000 and g.ForeverQuantVerdict(oc) == "buy" and 70000 <= oc.target_unit_price < 80000)
oc1 = Pl.Judge(e, L.table_from([40000]))
check("买断重挂：只有一件在卖、比参照价低一半 → 买下按参照价重挂", oc1 is not None and oc1.corner is not None and oc1.target_unit_price == 80000 and g.ForeverQuantVerdict(oc1) == "buy")
def nocorner(*a):
    r = Pl.Corner(*a)
    return (r[0] if isinstance(r, tuple) else r) is None
check("买断重挂：在售太多（超过 8 件）不做", nocorner(e.kn, 12, L.table_from([50000] * 3 + [80000] * 6)))
check("买断重挂：日销不够不做", nocorner(e.kn, 3, L.table_from([50000, 80000])))
check("买断重挂：低价单比半天的销量还多不做", nocorner(e.kn, 6, L.table_from([50000, 50000, 50000, 50000, 80000])))
check("买断重挂：上面的挂单也只比低价单高一点（行情就是低了）不做", nocorner(e.kn, 12, L.table_from([50000, 58000, 60000])))
check("买断重挂：差一点不到七成的不算低价单", nocorner(e.kn, 12, L.table_from([57000, 80000])))
L.execute("ForeverQuantPool.Budget().total = 400000")
check("买断重挂：合计本钱超过蓝装预算的两成不做", nocorner(e.kn, 12, L.table_from([50000, 52000, 80000])))
L.execute("ForeverQuantPool.Budget().total = 5000000")
e.kn.recipe = True
check("买断重挂：配方不走这条", nocorner(e.kn, 12, L.table_from([40000, 80000])))
e.kn.recipe = None
L.execute("ForeverQuantDB.cornerOff = true")
check("买断重挂：/fq corner off 之后不做", nocorner(e.kn, 12, L.table_from([40000, 80000])))
e = L.eval("ForeverQuantPool.BlueEntries()")[900]; e.ikey = L.table()
check("蓝武价没到买入线（六成）：不提醒", Pl.Judge(e, L.table_from([50000, 80000])) is None)
check("二十把都挂得差不多低：那是行情不是漏，哪怕比历史价低一大截也不提醒", Pl.Judge(e, L.table_from([12800] + [13000 + i * 100 for i in range(19)])) is None)
o = Pl.Judge(e, L.table_from([40000, 41000, 75000, 80000, 82000]))
check("蓝武明显低于其它挂单、可比的有两把以上：建议是「买」；挂价按其它挂单的中位价、不高于历史价",
      o is not None and o.strategy == "BLUE" and g.ForeverQuantVerdict(o) == "buy" and o.target_unit_price == 75000 and o.peer != "flat")
o2 = Pl.Judge(e, L.table_from([40000]))
check("只有这一把在卖：用行情站的历史价当参照，但只提醒不自动买", o2 is not None and o2.target_unit_price == 80000 and g.ForeverQuantVerdict(o2) == "look")
Tr.on = True; Tr.blue.buy = False
check("蓝武开关关着：绿装的「自动买入」开着也不会买蓝武", not Tr.Direct(o, best(40000)))
gl = L.table(); gl[1] = o
Tr.on = False; Tr.blue.buy = True
check("蓝武开关开着、可比的太少：不买", not Tr.Direct(o2, best(40000)))
check("蓝武开关开着、明显的漏：直接买，不用开绿装的「自动买入」", Tr.Direct(o, best(40000)) and Tr.state == "ready")
Tr.on, Tr.state, Tr.cur, Tr.ready, Tr.queue = False, "idle", None, None, L.table()
# 扫货预算：总共 30 金，A 档单把 8 金 / B 档 5 金 / C 档 2.5 金；C ≤ 5 金，B+C ≤ 15 金，合计 ≤ 30 金
o.max_unit_price = 90000
check("A 档单把超过 8 金：不自动买，只提醒", g.ForeverQuantVerdict(o) == "look")
o.max_unit_price = 40000
SAVE3 = g.ForeverQuantDB.ledger
g.ForeverQuantDB.ledger = L.table_from([f"{T}|BUY|900|0|1|70000|测试蓝剑|ab", f"{T}|BUY|900|0|1|70000|测试蓝剑|ab", f"{T}|BUY|900|0|1|70000|测试蓝剑|ab", f"{T}|BUY|900|0|1|70000|测试蓝剑|ab"])
Pl.blueHeldAt = None; Tr.stockAt = None
sp = Pl.BlueSpent()
check("自动扫进来的蓝武已经压了 28 金，再买 4 金就超 30 金：不自动买", sp.all == 280000 and sp.A == 280000 and not Pl.BudgetOk("A", 40000)[0] if isinstance(Pl.BudgetOk("A", 40000), tuple) else not Pl.BudgetOk("A", 40000))
g.ForeverQuantDB.ledger = L.table_from([f"{T}|BUY|900|0|1|70000|测试蓝剑|", f"{T}|BUY|900|0|1|70000|测试蓝剑|"])
Pl.blueHeldAt = None
check("手动买的蓝武不占扫货预算", Pl.BlueSpent().all == 0)
g.ForeverQuantDB.ledger = SAVE3; Pl.blueHeldAt = None; Tr.stockAt = None
check("没压货时照常买", g.ForeverQuantVerdict(o) == "buy")
ok1 = lambda t, p: (Pl.BudgetOk(t, p)[0] if isinstance(Pl.BudgetOk(t, p), tuple) else Pl.BudgetOk(t, p))
check("预算 30 金：单件 C 档 1.5 金以下、B 档 3 金以下、A 档 6 金以下（总额的半成 / 一成 / 两成）", ok1("C", 15000) and not ok1("C", 16000) and ok1("B", 30000) and not ok1("B", 31000) and ok1("A", 60000) and not ok1("A", 61000))
L.execute("ForeverQuantPool.blueSpent = { A = 0, B = 0, C = 40000, all = 40000 }; ForeverQuantPool.blueHeldAt = GetTime()")
check("C 档合计到 5 金封顶；它用掉的也算进 B 档和总数里", not ok1("C", 15000) and ok1("C", 10000) and ok1("B", 30000))
L.execute("ForeverQuantPool.blueSpent = { A = 0, B = 120000, C = 0, all = 120000 }")
check("B + C 合计到 15 金封顶，但 A 档还能用剩下的", not ok1("B", 31000) and ok1("B", 30000) and ok1("A", 60000))
L.execute("ForeverQuantPool.blueSpent = nil; ForeverQuantPool.blueHeldAt = nil")
# 预算是填出来的：各档上限按比例跟着变，存盘里记着
B = Pl.SetBudget(60)
check("预算改成 60 金：C 档 10 金、B + C 30 金、合计 60 金；单件上限跟着变（A 档 12 金）", (B.total, B.cum.C, B.cum.B, B.cum.A, B.unit.A) == (600000, 100000, 300000, 600000, 120000) and g.ForeverQuantDB.blueBudget == 60)
Pl.SetBudget(0); Pl.blueHeldAt = None
check("预算填 0：不自动买", g.ForeverQuantVerdict(o) == "look")
Pl.SetBudget(30)
# 蓝装捡漏页：和绿装一样是一张候选表
L.execute("ForeverQuantRecommendations.blue.guide = nil")      # 真实数据里按职业整理的那一段先拿掉：下面先测没有它时的老样子，再放一份假的测
L.execute("ForeverQuantPool.blueLive = { [900] = { price = 40000, qty = 5 } }; ForeverQuantPool.blueLiveAt = time(); ForeverQuantPool.blueOps = ForeverQuantPool.blueOps or {}")
g.ForeverQuantPool.blueOps[900] = o
L.execute("ForeverQuantDebugGo('blue')")
rows = [r for r in L.eval("ForeverQuantRecommendations.blueRows").values()]
r9 = [r for r in rows if r.item_id == 900][0]
check("蓝装捡漏页：细查过、该买的排最前，建议是「买」，目标卖价和差价照细查的结果", rows[0].item_id == 900 and r9.vcode == "buy" and r9.tgt == 75000 and abs(r9.gap - 1.875) < 0.01)
L.execute("ForeverQuantPool.blueLive[900].price = 70000; ForeverQuantDebugGo('blue')")
r9 = [r for r in L.eval("ForeverQuantRecommendations.blueRows").values() if r.item_id == 900][0]
check("最便宜那单没了、现价回到 7 金：不再是「买」，目标卖价退回按行情站的价估", r9.vcode == "wait" and r9.tgt == 80000)
Tr.blue.buy, Tr.blue.scan, Tr.blue.post = False, False, False
g.ForeverQuantModes.BlueToggle("buy")
check("三个开关各管各的：开了蓝装买入，扫货和上架仍是关的", Tr.blue.buy and not Tr.blue.scan and not Tr.blue.post)
g.ForeverQuantModes.BlueToggle("buy")
# 分三段：我持有的 / 扫到的低价货 / 其余
SAVE9 = (g.ForeverQuantDB.ledger, g.ForeverQuantDB.holdings)
now = int(g.NOW)
g.ForeverQuantDB.ledger = L.table_from([f"{now-900}|BUY|900|0|1|40000|测试蓝剑|", f"{now-800}|POST|900|0|1|70000|测试蓝剑|dep=1,dur=2",
                                        f"{now-900}|BUY|900|0|1|42000|测试蓝剑|", f"{now-700}|POST|900|0|1|90000|测试蓝剑|dep=1,dur=2",
                                        f"{now-600}|BUY|900|0|1|44000|测试蓝剑|"])
g.ForeverQuantDB.holdings = L.table_from([L.table_from(dict(item_id=900, name="测试蓝剑", cost=44000, target=90000))])
L.execute("ForeverQuantPool.blueLive[900].price = 40000; ForeverQuantLedger.blueNames = nil; ForeverQuantDebugGo('blue')")
bl = list(L.eval("ForeverQuantRecommendations.blueList").values())
heads = [str(r.head) for r in bl if r.head]
hr = [r for r in bl if r.heldRow]
check("蓝装页分段：我持有的、扫到的低价货、架上能买的、现在没货的", len(heads) == 4 and "我持有的" in heads[0] and "扫到的低价货" in heads[1] and "架上能买的" in heads[2] and "没货" in heads[3] and bl[0].head)
_plain = [r for r in bl if not r.head and not r.heldRow]
_deals = sum(1 for r in _plain if r.vcode in ("buy", "look", "check"))
check("架上能买的默认展开、都是有现价的；没货的默认收起", all((r.now or 0) > 0 for r in _plain))
L.execute("ForeverQuantDB.blueOpen.shelfHide = true; ForeverQuantDB.blueOpen.gone = true; ForeverQuantDebugGo('blue')")
_p2 = [r for r in L.eval("ForeverQuantRecommendations.blueList").values() if not r.head and not r.heldRow]
check("点标题：架上的收起、没货的展开", len(_p2) > len(_plain) and all(r.vcode in ("buy", "look", "check") or (r.now or 0) <= 0 for r in _p2))
L.execute("ForeverQuantDB.blueOpen.shelfHide = nil; ForeverQuantDB.blueOpen.gone = nil; ForeverQuantDebugGo('blue')")
# 账上有"买了没挂"、但背包和待上架名单里都没有的：不在手里，不该出现在「我持有的」
_led, _hold = g.ForeverQuantDB.ledger, g.ForeverQuantDB.holdings
g.ForeverQuantDB.holdings = L.table_from([])
L.execute("ForeverQuantLedger.BagNames = EMPTY_BAG; ForeverQuantDebugGo('blue')")
_g = [r for r in L.eval("ForeverQuantRecommendations.blueList").values() if r.heldRow]
check("账上有、手里没有的蓝武不算待挂（仇杀卖光后还显示待挂 3 把）", len(_g) == 1 and "待挂" not in str(_g[0].vtext) and "在挂 2" in str(_g[0].vtext))
g.ForeverQuantDB.holdings = _hold
L.execute("ForeverQuantLedger.BagNames = ALL_IN_HAND; ForeverQuantDebugGo('blue')")
check("持有的一种一行：在挂 2 把、待挂 1 把，成本取平均，卖价取挂着的最低价", len(hr) == 1 and hr[0].now == 42000 and hr[0].tgt == 70000 and "在挂 2" in hr[0].vtext and "待挂 1" in hr[0].vtext and "7g" in hr[0].whyLine.replace("0s", "").replace(" ", ""))
cols = [c[4] for c in g.ForeverQuantDebugCols("blue").values()]
check("段标题那一行只有第一格有字，持有那一行每格都算得出来", all(f(bl[0]) == "" for f in cols[1:]) and all(isinstance(f(hr[0]), str) for f in cols))
# 按职业看：职业标题点开后，按等级段 / 用法列出蓝武；能交易的沿用行情那一行（带现价），不能交易的写着来源
L.execute("""ForeverQuantRecommendations.blue.guide = { { cls = '战士', bands = { { band = '20 级段', lo = 20, hi = 29, roles = { { role = '单手武器', unit = '等效秒伤', items = {
    { id = 901, name = '副本剑', bop = true, score = 23.5, txt = '单手剑 28级', src = '剃刀沼泽 · 某首领', pick = '30 级配装榜首选' },
    { id = 900, name = '测试蓝剑', bop = false, score = 22.1, txt = '单手剑 19级', src = '', pick = '' },
    { id = 902, name = '没行情的剑', bop = false, score = 20.0, txt = '单手剑 25级', src = '', pick = '' } } } } } } },
  { cls = '法师', bands = {} } }""")
L.execute("ForeverQuantDB.blueOpen = nil; ForeverQuantDebugGo('blue')")
gl = list(L.eval("ForeverQuantRecommendations.blueList").values())
tg = [r for r in gl if r.toggle]
check("按职业看：每个职业一行标题，默认收起；架上那张平铺的表照样在", [r.toggle for r in tg] == ["shelfHide", "gone", "战士", "法师"] and not [r for r in gl if r.guide]
      and [r for r in gl if not r.head and not r.heldRow and (r.now or 0) > 0])
L.execute("ForeverQuantDB.blueOpen['战士'] = true; ForeverQuantDebugGo('blue')")
gl = list(L.eval("ForeverQuantRecommendations.blueList").values())
gr = [r for r in gl if r.guide]
check("展开后按分数列出三把：不能交易的写来源和配装榜，能交易的带现价", [r.item_id for r in gr] == [901, 900, 902] and gr[0].bop and "剃刀沼泽" in gr[0].whyLine and "配装榜" in gr[0].whyLine
      and gr[1].market and gr[1].now == 40000 and not gr[2].market and gr[2].now == 0)
check("这几行每一格都画得出来：不可交易 / 现价 / 没行情", "不可交易" in cols[2](gr[0]) and "4g" in cols[2](gr[1]) and "没行情" in cols[2](gr[2]) and all(isinstance(f(r), str) for f in cols for r in gr))
L.execute("""local function pick() for _, r in ipairs(ForeverQuantRecommendations.blueList) do if r.guide and r.item_id == 900 then return r end end end
    GUIDE_A = pick(); ForeverQuantDebugGo('blue'); GUIDE_B = pick()""")
check("刷新后还是同一个行对象（「买」按钮靠它防重复下单）", L.eval("GUIDE_A ~= nil and rawequal(GUIDE_A, GUIDE_B)"))
L.execute("ForeverQuantRecommendations.blue.guide = nil")
g.ForeverQuantDB.ledger, g.ForeverQuantDB.holdings = SAVE9
L.execute("ForeverQuantPool.blueLive = nil; ForeverQuantRecommendations.blueList = nil; ForeverQuantDebugGo('gear')")
# 控价的货
g.ForeverQuantDB.control = L.table_from({"测试蓝剑": L.table_from(dict(ask=90000, bid=60000))})
ce = Pl.BlueEntries()[900]; ce.ikey = L.table()
check("控价的货：收货线和挂价用你定的", ce.kn.blue == "控价" and ce.kn.line == 60000 and ce.kn.target == 90000)
SAVE5 = (g.ForeverQuantDB.ledger, g.ForeverQuantDB.holdings)
g.ForeverQuantDB.ledger = L.table(); g.ForeverQuantDB.holdings = L.table()
co = Pl.Judge(ce, L.table_from([55000, 58000, 70000, 80000]))
check("有人挂到收货线以下：建议是「买」（自动买入开着才真买），哪怕没比别人便宜四成", co is not None and g.ForeverQuantVerdict(co) == "buy" and co.target_unit_price == 90000)
check("都在收货线以上：不管", Pl.Judge(ce, L.table_from([65000, 70000])) is None)
Tr.on, Tr.state, Tr.cur, Tr.ready = False, "idle", None, None; Tr.blue.buy = False
L.execute("OLD_MONEY = GetMoney; function GetMoney() return 500000 end")
check("蓝武开关关着：控价的货也不收", not Tr.Direct(co, best(55000)))
Tr.blue.buy = True; Tr.blue.scan = True
check("蓝武开关开着：控价的货在收货线以下就收，不看绿装的开关", Tr.Direct(co, best(55000)) and Tr.state == "ready")
L.execute("GetMoney = OLD_MONEY")
Tr.state, Tr.cur, Tr.ready = "idle", None, None
g.LAST = ""
L.execute("ForeverQuantTrade.ctlSayAt = 0; ForeverQuantTrade.ctlScanAt = 1e12; ForeverQuantTrade.ControlTick(true)")
check("定时报状态：有变化才说一句", "控价" in (g.LAST or "") and "测试蓝剑" in g.LAST)
g.LAST = ""
L.execute("ForeverQuantTrade.ctlSayAt = 0; ForeverQuantTrade.ControlTick(true)")
check("没变化不重复说", "控价" not in (g.LAST or ""))
Tr.blue.buy = False; Tr.blue.scan = False
g.ForeverQuantDB.holdings = L.table_from([L.table_from(dict(item_id=900, name="测试蓝剑", cost=50000, target=90000)) for _ in range(12)])
check("手里加挂着已经 12 把：到上限了，只提醒不再收", g.ForeverQuantVerdict(co) == "look")
# 排班：最多挂 3 把，先补前排 7 金，其余 9 金，多的按住
g.ForeverQuantDB.holdings = L.table()
for _ in range(5): Tr.AddHolding(900, 0, "测试蓝剑", 50000, 90000)
Tr.ControlPlan()
hs = list(g.ForeverQuantDB.holdings.values())
check("控价的货进待上架但先按住，一次只放行一把：前排没货先挂 7 金", [bool(h.hold) for h in hs] == [False, True, True, True, True] and hs[0].post == 70000 and all(Tr.Postable(h) == (i == 0) for i, h in enumerate(hs)))
now = int(g.NOW)
g.ForeverQuantDB.ledger = L.table_from([f"{now-100}|POST|900|0|1|70000|测试蓝剑|dep=1,dur=2"])
g.ForeverQuantDB.holdings = L.table_from(hs[1:])
Tr.ControlPlan(); hs = list(g.ForeverQuantDB.holdings.values())
check("前排已经有一把：下一把挂计划价 9 金", hs[0].post == 90000 and not hs[0].hold and hs[1].hold)
g.ForeverQuantDB.ledger = L.table_from([f"{now-100}|POST|900|0|1|70000|测试蓝剑|dep=1,dur=2", f"{now-90}|POST|900|0|1|90000|测试蓝剑|dep=1,dur=2", f"{now-80}|POST|900|0|1|90000|测试蓝剑|dep=1,dur=2"])
Tr.ControlPlan(); hs = list(g.ForeverQuantDB.holdings.values())
check("已经挂了 3 把：剩下的全按住，等卖掉再补", all(h.hold for h in hs) and not any(Tr.Postable(h) for h in hs))
g.ForeverQuantDB.ledger = L.table_from([f"{now-90}|POST|900|0|1|90000|测试蓝剑|dep=1,dur=2", f"{now-80}|POST|900|0|1|90000|测试蓝剑|dep=1,dur=2"])
Tr.ControlPlan(); hs = list(g.ForeverQuantDB.holdings.values())
check("前排那把卖掉了：补一把到前排", hs[0].post == 70000 and not hs[0].hold)
g.ForeverQuantDB.ledger, g.ForeverQuantDB.holdings = SAVE5
g.ForeverQuantDB.control = L.table()
g.ForeverQuantDB.marks["900:0"] = "no"
check("蓝武标了「不要」就不再盯", Pl.BlueEntries()[900] is None)
g.ForeverQuantDB.marks = L.table()
L.execute("table.remove(ForeverQuantRecommendations.blue.items)")
g.ForeverQuantDB.ledger = L.table(); Pl.soldAt = None
e = L.table_from(dict(kn=kn(9, 3), ikey=L.table()))
o = Pl.Judge(e, L.table_from([2000, 6500, 6800, 7000]))
check("池内装备出现 20s（同款 65s 起）：成为候选，三星已验证，目标贴着同款", o is not None and o.model_stars == 3 and o.model_verified and o.target_unit_price == 6300)
check("池内装备现在最低 40s（不到目标价一半的差距）：不算", Pl.Judge(e, L.table_from([4000, 6500])) is None)
check("没货：不算", Pl.Judge(e, L.table_from([])) is None)
# ---- 星级和差价是两个独立指标
V = g.ForeverQuantVerdict
def cand(stars, buy, target, verified=True, **kw):
    return L.table_from(dict(dict(strategy="GEAR", stars=stars, verified=verified, max_unit_price=buy, target_unit_price=target), **kw))
check("三星、已验证、差价 3 倍：买", V(cand(3, 2000, 6000)) == "buy")
check("三星但差价只有 2 倍：犹豫，不自动买", V(cand(3, 3000, 6000)) == "hesitate")
# 老主顾：卖出过 3 次以上、很少流拍的那件货，按自己的成交价算，1.6 倍就买，不看星级
SAVE_L = g.ForeverQuantDB.ledger
rows = []
for k in range(3):
    rows += [f"{T + k * 100}|POST|77|5|1|5000|强盗之测试护腕|dep=1", f"{T + k * 100 + 50}|SOLD|0|0|1|0|强盗之测试护腕|"]
g.ForeverQuantDB.ledger = L.table_from(rows); Tr.stockAt = None; g.ForeverQuantLedger.Build()
own, n = Tr.Fast("强盗之测试护腕")
check("老主顾：卖出过 3 次，自己的成交价中位 50s", (own, n) == (5000, 3) and Tr.Fast("没卖过的货") is None)
check("老主顾：一星、差价只有 1.7 倍也买（按自己的成交价）", V(cand(1, 2900, 9000, verified=False, name="强盗之测试护腕")) == "buy")
check("老主顾：差价不到 1.6 倍不买", V(cand(1, 3300, 9000, verified=False, name="强盗之测试护腕")) != "buy")
check("老主顾：同款印证后目标价被压到 40s，按它算就不够了", V(cand(1, 2900, 4000, verified=False, name="强盗之测试护腕", peer="weak")) != "buy")
check("老主顾：单件超过 60s 的不走这条", V(cand(1, 6100, 20000, verified=False, name="强盗之测试护腕")) != "buy")
check("不是老主顾的照旧：一星不买", V(cand(1, 2900, 9000, verified=False, name="别的货")) == "skip")
g.ForeverQuantDB.ledger = SAVE_L; Tr.stockAt = None; g.ForeverQuantLedger.Build()
check("二星、已验证、差价 5 倍：买", V(cand(2, 1200, 6000)) == "buy")
check("二星、没验证、差价 5 倍：值得看，不自动买", V(cand(2, 1200, 6000, verified=False)) == "look")
check("二星、已验证、差价 3 倍：买（起买线从 4 倍降到 3 倍）", V(cand(2, 2000, 6000)) == "buy")
check("二星、差价 2.8 倍：不买", V(cand(2, 2000, 5600)) == "skip")
check("实测明显好卖的类别：二星、差价 2.1 倍就买", V(cand(2, 2000, 4200, si=120)) == "buy" and V(cand(2, 2000, 3800, si=120)) == "skip")
check("实测不低于平均的类别：二星 2.6 倍买；三星 2.1 倍还是犹豫", V(cand(2, 2000, 5200, si=103)) == "buy" and V(cand(3, 2000, 4200, si=103)) == "hesitate")
o = op(1200, 3500, stars=2); P.Apply(o, peers(6500, 6800, 7000)); o.stars, o.verified, o.strategy = o.model_stars, o.model_verified, "GEAR"
check("二星、特别便宜、同款抬轿子（三件 65s 起）：买", V(o) == "buy")
check("同款也只值这个价：不买", V(cand(3, 2000, 6000, peer="flat")) == "skip")
check("标「要」时差价 3.2 倍：以后 3.2 倍及以上才买，星级不变", V(cand(1, 1000, 3300, marked="want", wantGap=3.2)) == "buy"
      and V(cand(1, 1500, 3300, verified=False, marked="want", wantGap=3.2)) == "skip")
check("你标了「要」：买；标了「不要」：不买", V(cand(1, 5000, 6000, marked="want")) == "buy" and V(cand(3, 1000, 6000, marked="no")) == "skip")
# ---- 偏好批量快扫
L.execute("""
FAVS, FAVMAX = {}, 3
C_AuctionHouse.MakeItemKey = function(id, ilvl, suffix) return { itemID = id, itemLevel = ilvl, itemSuffix = suffix } end
C_AuctionHouse.SetFavoriteItem = function(k, on) FAVS[k.itemID .. ":" .. k.itemSuffix] = on or nil end
C_AuctionHouse.HasMaxFavorites = function() local n = 0 for _ in pairs(FAVS) do n = n + 1 end return n >= FAVMAX end
C_AuctionHouse.SearchForFavorites = function() end
ForeverQuantScan.running = false
""")
g.ForeverQuantDB.marks = L.table()
g.ForeverQuantDB.known = L.table_from({"a": kn(11, 3), "b": kn(12, 3), "c": kn(13, 2), "d": kn(14, 2)})
check("开始快扫：走偏好批量", Pl.Start() and Pl.how == "偏好批量" and Pl.fav is not None)
check("偏好只放得下 3 件：只占 3 个位，并记下容量", len(list(g.FAVS.keys())) == 3 and g.ForeverQuantDB.favCap == 3)
res = L.table_from([L.table_from(dict(itemKey=L.table_from(dict(itemID=11, itemSuffix=7)), minPrice=2000)),      # 20s，目标 60s：够便宜
                    L.table_from(dict(itemKey=L.table_from(dict(itemID=12, itemSuffix=7)), minPrice=5500))])     # 55s：不够
q = [e.kn.id for e in Pl.FavResults(res).values()]
left_out = [i for i in (11, 12, 13, 14) if f"{i}:7" not in list(g.FAVS.keys())]
check("批量结果：够便宜的去细查；偏好位以外的轮流查", sorted(q) == sorted(([11] if "11:7" in list(g.FAVS.keys()) else []) + left_out) and Pl.fav is None)
Pl.queue = L.table()
g.ForeverQuantDB.known = L.table_from({"a": kn(11, 3)})
Pl.Start()
check("出了池子的：只取消自己设的偏好", list(g.FAVS.keys()) == ["11:7"])
Pl.fav = None; Pl.queue = L.table()
# ---- 买卖记录里逐件「不卖了 / 再上架」
L.execute("C_Container.GetContainerItemLink = function() return nil end")
g.ForeverQuantDB.ledger = L.table_from([f"{T}|BUY|21|0|1|1000|留着穿的|", f"{T}|BUY|22|0|1|2000|要卖的|"])
g.ForeverQuantDB.holdings = L.table_from([L.table_from(dict(item_id=21, suffix_id=0, name="留着穿的", cost=1000, target=5000)),
                                          L.table_from(dict(item_id=22, suffix_id=0, name="要卖的", cost=2000, target=6000))])
Lg.Build(); row = [r for r in Lg.rows.values() if r.name == "留着穿的"][0]
g.ForeverQuantModes.Relist(row)
names = [h.name for h in g.ForeverQuantDB.holdings.values()]
S = Lg.Stats()
check("点「不卖了」：只把这一件拿出待上架、记成自用，别的不动", names == ["要卖的"] and S.usedN[2] == 1 and S.heldCost == 2000)
row = [r for r in Lg.rows.values() if r.status == "used"][0]
g.ForeverQuantModes.Relist(row)
names = sorted(h.name for h in g.ForeverQuantDB.holdings.values()); S = Lg.Stats()
check("点「再上架」：放回待上架，成本回到压货", names == ["留着穿的", "要卖的"] and S.usedN[2] == 0 and S.heldCost == 3000)
g.ForeverQuantDB.holdings = L.table()

# ---- 流拍：放回待上架
g.NOW = T + 90000                                                   # 挂了 25 小时
g.ForeverQuantDB.ledger = L.table_from([f"{T}|BUY|31|0|1|1000|到期的|", f"{T+10}|POST|31|0|1|5000|到期的|dep=100,dur=2",
                                        f"{T+80000}|BUY|32|0|1|1000|刚卖的|", f"{T+80010}|POST|32|0|1|4000|刚卖的|dep=80,dur=2"])
g.ForeverQuantDB.holdings = L.table()
g.OWNED = L.table()                                                 # 我的拍卖里两件都不见了
g.ForeverQuantDB.fixedUnknown, g.ForeverQuantDB.settledOld = True, True
Lg.Reconcile(); Lg.Build()
st = {r.name: r.status for r in Lg.rows.values() if r.price}
check("对账：挂满时长才不见的分不清卖没卖，记去向不明；没到期就不见的算卖出", st == {"到期的": "unknown", "刚卖的": "sold"})
S = Lg.Stats()
check("去向不明的不算卖出、不算净赚、不放进待上架，单列出来", S.unkN == 1 and S.sold[2] == 1 and len(list(g.ForeverQuantDB.holdings.values())) == 0)
# 信箱给准信
L.execute("""
MAILS = { { sender = '部落拍卖行', days = 29.99, items = 1, item = '到期的' } }
function GetInboxNumItems() return #MAILS end
function GetInboxHeaderInfo(i) local m = MAILS[i] return nil, nil, m.sender, 'x', 0, 0, m.days, m.items end
function GetInboxInvoiceInfo(i) local m = MAILS[i] if m.invoice then return 'seller', m.item, '买家', 0, m.buyout end end
function GetInboxItem(i, n) return MAILS[i].item end
""")
paid, back = Lg.MailScan()
Lg.Build(); st = {r.name: r.status for r in Lg.rows.values() if r.price}
hs = [(h.name, h.cost, h.target) for h in g.ForeverQuantDB.holdings.values()]
check("信箱里有拍卖行退回的那件：判明是流拍，放回待上架（成本照旧，暂定上次的挂价）", (paid, back) == (0, 1) and st["到期的"] == "expired" and hs == [("到期的", 1000, 5000)])
check("同一封信再看一遍不重复记", Lg.MailScan() == (0, 0))
g.ForeverQuantDB.ledger = L.table_from([f"{T}|BUY|37|0|1|1000|没退信的|", f"{T+10}|POST|37|0|1|5000|没退信的|dep=1,dur=2", f"{T+89000}|UNKNOWN|0|0|1|0|没退信的|"])
L.execute("ForeverQuantLedger.BagNames = EMPTY_BAG")
paid, back = Lg.MailScan(); Lg.Build(); r = [r for r in Lg.rows.values() if r.price][0]
check("信箱看全了、没有它的退货信、背包里也没有：只能是卖了，按卖出入账", paid == 1 and r.status == "sold" and r.net == 3750 and r.fix)
# 按件数核对：买 2 件，现在挂着 1 件，手里没有 -> 只卖了 1 件；三笔去向不明里最近一笔算卖出，前两笔是流拍重挂
g.ForeverQuantDB.ledger = L.table_from([
    f"{T}|BUY|38|0|1|1000|核对的|", f"{T}|BUY|38|0|1|1200|核对的|",
    f"{T+10}|POST|38|0|1|5000|核对的|dep=1,dur=2", f"{T+11}|POST|38|0|1|5000|核对的|dep=1,dur=2",
    f"{T+100}|UNKNOWN|0|0|1|0|核对的|", f"{T+101}|UNKNOWN|0|0|1|0|核对的|",
    f"{T+200}|POST|38|0|1|4500|核对的|dep=1,dur=2", f"{T+300}|UNKNOWN|0|0|1|0|核对的|", f"{T+400}|POST|38|0|1|4000|核对的|dep=1,dur=2",
])
n = Lg.SettleUnknown("测试"); sm = Lg.Build(); S = Lg.Stats()
stc = sorted(r.status for r in Lg.rows.values() if r.price)
check("买 2 挂着 1 手里 0：三笔去向不明里 1 笔算卖出、2 笔是流拍重挂；成本都配得上、不多出没挂的货",
      n == 1 and stc == ["expired", "expired", "open", "sold"] and S.heldN == 0 and S.goneN == 0 and S.listedNoCost == 0 and S.sold[2] == 1)
g.ForeverQuantDB.ledger = L.table_from([f"{T}|BUY|39|0|1|1000|没挂过的|"])
S = Lg.Stats()
check("买了没挂、手里也没有：单列成「账上有、手里没有」，不算压货", (S.goneN, S.goneCost, S.heldN) == (1, 1000, 0))
L.execute("ForeverQuantLedger.BagNames = ALL_IN_HAND")
g.ForeverQuantDB.ledger = L.table_from([f"{T}|BUY|31|0|1|1000|到期的|", f"{T+10}|POST|31|0|1|5000|到期的|dep=100,dur=2", f"{T+89000}|UNKNOWN|0|0|1|0|到期的|"])
g.ForeverQuantDB.mailSeen = L.table(); g.ForeverQuantDB.holdings = L.table()
L.execute("MAILS = { { sender = '部落拍卖行', days = 29.99, items = 0, item = '到期的', invoice = true, buyout = 5000 } }")
paid, back = Lg.MailScan(); Lg.Build(); r = [r for r in Lg.rows.values() if r.price][0]
check("信箱里是货款信（带发票）：判明是卖出，净赚照算", (paid, back) == (1, 0) and r.status == "sold" and r.net == 3750)
# 流拍后又挂了一次：上一笔推断的卖出不可能成立
g.ForeverQuantDB.ledger = L.table_from([f"{T}|BUY|33|0|1|1000|重挂的|", f"{T+10}|POST|33|0|1|5000|重挂的|dep=100,dur=2", f"{T+40000}|SOLD|0|0|1|0|重挂的|补记",
                                        f"{T+50000}|POST|33|0|1|4500|重挂的|dep=100,dur=2"])
Lg.Build(); rs = sorted([(r.posted, r.status, r.cost) for r in Lg.rows.values() if r.price])
check("同一件没有新买入却又挂了一次：上一笔「推断卖出」改成流拍，成本接到新的一笔", rs == [(T + 10, "expired", 1000), (T + 50000, "open", 1000)])
# 老账更正
g.ForeverQuantDB.ledger = L.table_from([f"{T}|BUY|34|0|1|1000|拖很久的|", f"{T+10}|POST|34|0|1|5000|拖很久的|dep=1,dur=2", f"{T+88000}|SOLD|0|0|1|0|拖很久的|补记",
                                        f"{T}|BUY|35|0|1|1000|很快卖的|", f"{T+10}|POST|35|0|1|5000|很快卖的|dep=1,dur=2", f"{T+3000}|SOLD|0|0|1|0|很快卖的|补记"])
g.ForeverQuantDB.fixedUnknown, g.ForeverQuantDB.settledOld = None, None; g.ForeverQuantDB.durHours = L.table_from({2: 24})
L.execute("OLD_BN2 = ForeverQuantLedger.BagNames; ForeverQuantLedger.BagNames = function() return { ['还在包里的'] = 1 } end")
g.ForeverQuantDB.ledger[len(list(g.ForeverQuantDB.ledger.values())) + 1] = f"{T}|BUY|36|0|1|1000|还在包里的|"
g.ForeverQuantDB.ledger[len(list(g.ForeverQuantDB.ledger.values())) + 1] = f"{T+10}|POST|36|0|1|5000|还在包里的|dep=1,dur=2"
g.ForeverQuantDB.ledger[len(list(g.ForeverQuantDB.ledger.values())) + 1] = f"{T+88000}|SOLD|0|0|1|0|还在包里的|补记"
n = Lg.FixHistory(); Lg.Build(); st = {r.name: r.status for r in Lg.rows.values() if r.price}
check("更正老账：到期后才记上的卖出先打回去向不明；不在背包也没重挂的按排除法算卖出，背包里还有的留给背包去认",
      n == 2 and st == {"拖很久的": "sold", "很快卖的": "sold", "还在包里的": "unknown"} and Lg.FixHistory() == 0)
nb = Lg.BagCheck(); Lg.Build()
check("背包那一步把剩下那件认成流拍", nb == 1 and {r.name: r.status for r in Lg.rows.values() if r.price}["还在包里的"] == "expired")
g.ForeverQuantDB.holdings = L.table()
L.execute("ForeverQuantLedger.BagNames = OLD_BN2")
g.ForeverQuantDB.durHours = None; g.ForeverQuantDB.mailSeen = None
L.execute("GetInboxNumItems = nil")
Lg.OnSystemMessage("你拍卖的不存在的东西已经过期。")
check("收到「已经过期」的消息：账上找不到的只记一笔，不乱加待上架", len(list(g.ForeverQuantDB.holdings.values())) == 0)
g.ForeverQuantDB.holdings = L.table(); g.NOW = 1794520000

# ---- 每个页签都真的刷一遍（模拟环境里控件是假的，但表格内容、文字格式都会实际算）
L.execute('GetRealZoneText = function() return "测试区" end; GetSubZoneText = function() return "" end; GetZoneText = GetRealZoneText; GetMinimapZoneText = GetRealZoneText')
L.execute("TABERR = {}; for _, m in ipairs({'gear','blue','recipe','ledger','tod','biz','de','watch','fish'}) do local okk, err = pcall(ForeverQuantDebugGo, m); if not okk then TABERR[#TABERR + 1] = m .. ': ' .. tostring(err) end end")
errs = list(g.TABERR.values())
for e in errs: print("   ", e)
check("九个页签逐个打开都不报错", not errs)

# ---- 大宗套利页：游戏里拿刚扫到的价当场重算，结论要和电脑端同一套算法一致
import math
import os; sys.path.insert(0, os.getcwd()); from quant import wave as _wave
_season = [0.10 * math.sin((k - 3) / 24 * 2 * math.pi) for k in range(24)]
def _row(**kw):
    r = dict(item_id=4338, name="Mageweave Cloth", price=560, level=560, z=0.0, trend=0.01, low_hour=21, high_hour=9, net_amp=0.16, verdict="等",
             edge=0.0, sell_hour=9, sell_price=600, buy_hour=21, buy_price=500, bt_n=0, bt_win=0, bt_mean=0.0, days=8, stale=False, sigma=0.08, phi=0.9)
    r.update(kw)
    return "{ " + ", ".join(f"{k} = " + (f"'{v}'" if isinstance(v, str) else str(v).lower() if isinstance(v, bool) else str(v)) for k, v in r.items()) \
        + ", season = { " + ", ".join(f"{x:.4f}" for x in _season) + " } }"
def _lines(row, live):
    L.execute("WR = " + row + "; ForeverQuantDB.waveLast = " + (live or "nil"))
    L.execute("WL = ForeverQuantDebugTod.Verdict(WR) .. ' | ' .. ForeverQuantDebugTod.Action(WR); WC = ForeverQuantDebugCalc(WR)")
    return g.WL, g.WC
T0 = 1794520000 - (1794520000 % 3600)
g.NOW = T0 + 1800
H = time.localtime(T0).tm_hour
def _pc(price, trend=0.01):
    resid = math.log(price / 560) - _season[H]
    m = dict(last=T0 // 3600, level=math.log(560), season=_season, resid=resid, sigma=0.08, phi=0.9, trend=trend, price=price, days=8)
    return _wave.signal(m, 0.05, 0.08)
txt, c = _lines(_row(), None)
check("大宗套利：没有新扫的价就用电脑端的结论", "等" in txt and not c.live)
txt, c = _lines(_row(), "{ [4338] = { t = %d, min = 400, qty = 900, q0 = 6 } }" % T0)
pc = _pc(400)
check("大宗套利：刚扫到的价明显偏低 → 当场变成买，和电脑端算法一致",
      pc["verdict"] == "买" and c.verdict == "买" and abs(c.z - pc["z"]) < 0.01 and c.sell_hour == pc["sell_hour"] and abs(c.sell_price - pc["sell_price"]) < 1)
check("大宗套利：最低档只有几件时写明", "最低档才 6 件" in txt)
txt, c = _lines(_row(verdict="买"), "{ [4338] = { t = %d, min = 400, qty = 900, q0 = 6, d20 = 600 } }" % T0)
check("大宗套利：买 20 件的均价不够赚就不提示买", c.verdict != "买" and "别追" in txt)
txt, c = _lines(_row(trend=-0.35), "{ [4338] = { t = %d, min = 400, qty = 900 } }" % T0)
check("大宗套利：在跌的货写别接", c.verdict == "跌势" and _pc(400, -0.35)["verdict"] == "跌势" and "跌了 35%" in txt)
txt, c = _lines(_row(), "{ [4338] = { t = %d, min = 760, qty = 900 } }" % T0)
check("大宗套利：价明显偏高 → 卖点，和电脑端一致", c.verdict == "卖点" and _pc(760)["verdict"] == "卖点")
txt, c = _lines(_row(stale=True), None)
check("大宗套利：行情太旧又没新扫的，不给买卖建议", "扫描存盘" in txt)
# ---- 大宗套利页的新样子：估值 / 挂单分段 / 点一段收
_scan = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "addon", "ForeverQuant", "Scan.lua"), encoding="utf-8").read()
L.execute("C_AuctionHouse = C_AuctionHouse or {}\n" + _scan[_scan.index("-- GOODS-BEGIN"):_scan.index("-- GOODS-END")])
L.execute("HAVE_GOODS = ForeverQuantGoods ~= nil")
if g.HAVE_GOODS:
    L.execute("""
        local now = time()
        ForeverQuantDB.waveAt = now
        ForeverQuantDB.wave = {}
        for i = 1, 20 do table.insert(ForeverQuantDB.wave, string.format("#WAVE|%d|7079|6000|150|0|0|0", now - i * 600)) end
        ForeverQuantDB.waveLast = { [7079] = { t = now, min = 3088, qty = 291, tiers = {
            {price=3088,qty=19},{price=3188,qty=6},{price=3200,qty=1},{price=3700,qty=3},{price=3900,qty=13},{price=4500,qty=4},{price=5100,qty=19},{price=5200,qty=8} } },
          [4338] = { t = now, min = 560, qty = 900 } }
        ForeverQuantGoods.hist = nil
        ForeverQuantGoods.MATS = { [7079] = true, [4338] = true, [8170] = true, [248822] = true }      -- 2026-12-01 起这一页只列「高级材料」名单上的；这里把测试用的货当成名单
        if ForeverQuantRecommendations.wave then ForeverQuantRecommendations.wave.mats = nil end                    -- 电脑端导出的名单优先于默认名单：这里不用它
        for _, r in ipairs(ForeverQuantRecommendations.wave and ForeverQuantRecommendations.wave.items or {}) do ForeverQuantGoods.MATS[r.item_id] = true end
        ForeverQuantDebugTod.cache, ForeverQuantDebugTod.open, ForeverQuantDebugTod.keep = nil, {}, {}
        ForeverQuantDebugGo('tod')
        TR = ForeverQuantDebugTod.Rows()
        TCOL = ForeverQuantDebugCols('tod')
        function TLINE(r) local t = '' for _, c in ipairs(TCOL) do t = t .. tostring(c[4](r)) .. ' | ' end return t end
    """)
    tr = list(g.TR.values())
    top = [r for r in tr if r.item_id == 7079][0]
    _ids = [r.item_id for r in tr]
    L.execute("for i, r in ipairs(TR) do if r.item_id == 7079 then TI = i end end")
    check("大宗页：一种货一行，有估值和分段，比估值便宜得多的排在估值附近的前面", _ids.index(7079) < _ids.index(4338) and top.value == 6000 and len(list(top.segs.values())) == 5 and not [r for r in tr if r.seg])
    line = g.TLINE(top)
    check("大宗页：一行里写出各段的价和件数", "30s88c" in line and "×26" in line and "37s" in line and "×13" in line and "最低段比估值低 49%" in line)
    L.execute("local ah = AuctionHouseFrame; AuctionHouseFrame = nil; ForeverQuantTodClick(TR[TI]); AuctionHouseFrame = ah; ForeverQuantGoods.look = nil; TR = ForeverQuantDebugTod.Rows()")
    tr = list(g.TR.values())
    subs = [r for r in tr if r.seg]
    check("大宗页：点货名展开，一段一行，写着收到这一段为止的件数、花费和净赚", len(subs) == 5 and subs[2].sg.cumQty == 42 and subs[2].sg.cumCost == 142800 and "42 件" in g.TLINE(subs[2]) and "净赚" in g.TLINE(subs[2]))
    L.execute("""AuctionHouseFrame = AuctionHouseFrame or {}; local old = AuctionHouseFrame.IsShown; AuctionHouseFrame.IsShown = function() return true end
        local m = GetMoney; GetMoney = function() return 5000000 end
        TOK, TWHY = ForeverQuantGoods.Take(7079, 3); TQ = ForeverQuantGoods.queue[1]
        TOK2, TWHY2 = ForeverQuantGoods.Take(7079, 3)
        GetMoney = function() return 20000 end; ForeverQuantGoods.queue = {}
        TOK3, TWHY3 = ForeverQuantGoods.Take(7079, 3)
        ForeverQuantGoods.queue = {}; GetMoney = m; AuctionHouseFrame.IsShown = old""")
    check("大宗页：收到第 3 段 = 42 件 14.28 金，挂价取下一段下面 1 铜；重复点不重复买；钱不够不买",
          g.TOK and g.TQ.qty == 42 and g.TQ.cost == 142800 and g.TQ.sell == 4499 and g.TQ.manual and not g.TOK2 and not g.TOK3 and "钱不够" in str(g.TWHY3))
    L.execute("""TN = 0; for _, r in ipairs(TR) do if r.item_id == 4338 then TN = TN + 1; TL = TLINE(r) end end""")
    check("大宗页：没看明细的货也列出来，写着点一下查各段", g.TN == 1 and "点一下查各段" in str(g.TL))
    L.execute("ForeverQuantTodClick(TR[TI]); ForeverQuantDB.wave = nil; ForeverQuantDB.waveLast = nil; ForeverQuantGoods.hist = nil; ForeverQuantDebugTod.cache = nil")
L.execute("ForeverQuantDB.waveLast = nil")
g.NOW = 1794520000
L.execute("""
    local T, w = ForeverQuantTrade, ForeverQuantDB.walk
    ForeverQuantDB.walk = { on = true }; ForeverQuantDB.postDur = nil
    D1, D2, D3 = T.PostDur({}), T.PostDur({ blue = true }), T.PostDur({ ctl = true })
    ForeverQuantDB.walk.on = false; D4 = T.PostDur({})
    ForeverQuantDB.walk.on = true; ForeverQuantDB.postDur = 2; D5 = T.PostDur({}); ForeverQuantDB.postDur = nil
    ForeverQuantDB.walk = w
    E1, E2, E3 = T.ExpUnit(2), T.ExpUnit(8), T.ExpUnit(24)""")
check("上架时长：开着自动取信的绿装挂 2 小时；蓝装、控价的、没开自动取信的、/fq dur 8 的挂 8 小时",
      (g.D1, g.D2, g.D3, g.D4, g.D5) == (1, 2, 2, 2, 2))
check("挂 2 小时流拍只算 1/4 次，8 小时、24 小时算 1 次", (g.E1, g.E2, g.E3) == (0.25, 1, 1))
L.execute("""
    ForeverQuantDB.goods = ForeverQuantDB.goods or {}
    local old = ForeverQuantDB.goods.lots
    ForeverQuantDB.goods.lots = { { id = 11370, name = "黑铁矿石", qty = 235, cost = 220900 } }
    ForeverQuantDebugTod.cache = nil
    local rows = ForeverQuantDebugTod.Rows()
    H1, H1N = rows[1] and rows[1].item_id, rows[1] and rows[1].name
    ForeverQuantDB.goods.lots = old; ForeverQuantDebugTod.cache = nil""")
check("大宗页：手里有的货排在最上面，名字前标件数", g.H1 == 11370 and "[持235]" in str(g.H1N) and "黑铁矿石" in str(g.H1N))
# 蓝甲页：防具只在蓝甲页，武器只在蓝武页；两页的「买」数各算各的
L.execute("""
    local B = ForeverQuantRecommendations.blue
    B.guide = nil
    table.insert(B.items, { item_id = 801, name = '测试蓝鞋', armor = true, kind = '布甲', req = 20, ilvl = 25, cur = 30000, qty = 2, typ = 30000, low = 25000, high = 35000, recent = 30000, spd = 8, points = 90, snipe = '走量', line = 16500, ref = 30000, tier = 'B', need = 3, who = '法师/术士脚' })
    table.insert(B.items, { item_id = 802, name = '测试蓝斧', kind = '单手斧', req = 20, ilvl = 25, cur = 30000, qty = 2, typ = 30000, low = 25000, high = 35000, recent = 30000, spd = 8, points = 90, snipe = '走量', line = 16500, ref = 30000, tier = 'B' })
    local function names(kind)
        ForeverQuantDB.blueKind = kind
        ForeverQuantDebugGo("blue")
        local t = {}
        for _, r in ipairs(ForeverQuantRecommendations.blueRows or {}) do t[r.name] = true end
        return t
    end
    local a, w = names("armor"), names(nil)
    ARMOR_OK = a['测试蓝鞋'] and not a['测试蓝斧'] and w['测试蓝斧'] and not w['测试蓝鞋']
    local e = ForeverQuantPool.BlueEntries()
    ARMOR_ENT = e[801] and e[801].kn.armor == true and e[802] and not e[802].kn.armor
    table.remove(B.items); table.remove(B.items)
    ForeverQuantLedger.blueNames = nil
    ForeverQuantDebugGo("gear")""")
check("蓝甲页只列防具、蓝武页只列武器", g.ARMOR_OK)
check("防具和武器进同一份扫货名单，防具带着标记", g.ARMOR_ENT)
# 掉落配方：现价不高于进货线、按平时价卖还赚一成半 = 可以进
L.execute("""
    local J = ForeverQuantModes.RecipeJudge
    local a = { typ = 60000, low = 45000, min_price = 40000, sold_per_day = 4 }; J(a)
    local b = { typ = 60000, low = 45000, min_price = 48000, sold_per_day = 4 }; J(b)
    local c = { typ = 60000, low = 45000, min_price = 56000, sold_per_day = 4 }; J(c)
    local d = { typ = 60000, low = 45000, min_price = 0, sold_per_day = 4 }; J(d)
    RJ = (a.vtext:find("可以进") and b.vtext:find("偏低") and c.vtext:find("等") and d.vtext:find("没货")) and a.net == 17000
        and a.vkey > b.vkey and b.vkey > c.vkey and c.vkey > d.vkey
    ForeverQuantDebugGo("recipe"); ForeverQuantDebugGo("gear")""")
check("掉落配方的结论和排序：可以进 > 偏低 > 等 > 没货", g.RJ)
# 紫武单把上限 50 金，蓝武还是按档（A 档 8 金）
L.execute("""
    local P = ForeverQuantPool
    local old = ForeverQuantDB.blueBudget
    P.SetBudget(200); P.blueHeldAt = nil
    E1 = P.BudgetOk("A", 400000, true) == true
    E2 = P.BudgetOk("A", 410000, true) == false
    E3 = P.BudgetOk("A", 400000) == true and P.BudgetOk("A", 410000) == false and P.BudgetOk("B", 210000) == false
    P.SetBudget(500)
    E4 = P.BudgetOk("A", 1000000) == true and P.BudgetOk("A", 1010000) == false and P.BudgetOk("A", 1000000, true) == true
        and P.BudgetOk("C", 100000, nil, true) == true and P.BudgetOk("C", 110000, nil, true) == false and P.BudgetOk("B", 500000) == true and P.BudgetOk("C", 250000) == true and P.BudgetOk("C", 260000) == false
    E5 = P.BudgetOk("B", 1500000, nil, nil, true) == true and P.BudgetOk("B", 1510000, nil, nil, true) == false and P.BudgetOk("B", 1500000, true, nil, true) == true
    P.SetBudget(old or 30)""")
check("预算 500 金：高级防具单件 150 金封顶，不分档、紫的也一样", g.E5)
check("预算 200 金：紫武和 A 档蓝武单件 40 金封顶", g.E1 and g.E2 and g.E3)
check("预算 500 金：A 档、紫装单件 100 金，B 档 50 金，C 档 25 金，配方单张 10 金", g.E4)
# 掉落配方买回来在包里：自动排进待上架，目标价 = 平时卖；只认账上从拍卖行买的那几张
L.execute("""
    local T, DB = ForeverQuantTrade, ForeverQuantDB
    local oldL, oldH, oldLink, oldSlots = DB.ledger, DB.holdings, C_Container.GetContainerItemLink, C_Container.GetContainerNumSlots
    table.insert(ForeverQuantRecommendations.recipes, { item_id = 7777, name = '图样：测试', profession = '裁缝', cost = 0, min_price = 20000, net = 0, quantity = 3, sold_per_day = 5, typ = 60000, low = 45000, vendors = {} })
    T.recipeById = nil
    DB.ledger = { NOW - 600 .. "|BUY|7777|0|1|20000|图样：测试|", NOW - 500 .. "|BUY|7777|0|1|22000|图样：测试|" }
    DB.holdings = {}
    local bag = {}
    C_Container.GetContainerNumSlots = function(b) return b == 0 and 4 or 0 end
    C_Container.GetContainerItemLink = function(b, s) return b == 0 and bag[s] or nil end
    local link = "|cffffffff|Hitem:7777::::::::22:::::|h[图样：测试]|h|r"
    R0 = T.AdoptRecipes()                                   -- 还在邮箱里：不认
    bag[1] = link
    R1 = T.AdoptRecipes(); H1 = #DB.holdings; TG = DB.holdings[1] and DB.holdings[1].target; CS = DB.holdings[1] and DB.holdings[1].cost
    R2 = T.AdoptRecipes()                                   -- 再来一遍不重复认
    bag[2] = link; bag[3] = link                            -- 包里 3 张，账上只买过 2 张：只认 2 张
    R3 = T.AdoptRecipes(); H3 = #DB.holdings
    DB.ledger = { NOW - 600 .. "|BUY|7778|0|1|20000|别的东西|" }; DB.holdings = {}
    R4 = T.AdoptRecipes()                                   -- 账上没买过这张配方：包里有也不动
    DB.ledger, DB.holdings, C_Container.GetContainerItemLink, C_Container.GetContainerNumSlots = oldL, oldH, oldLink, oldSlots
    table.remove(ForeverQuantRecommendations.recipes); T.recipeById = nil""")
check("掉落配方：到了包里才认领，目标价是平时卖，成本是买入价", g.R0 == 0 and g.R1 == 1 and g.H1 == 1 and g.TG == 60000 and g.CS == 21000)
check("掉落配方：不重复认领；账上买过几张就最多认几张；账上没买过的不动", g.R2 == 0 and g.R3 == 1 and g.H3 == 2 and g.R4 == 0)
# 掉落配方自动买：点了名的才进名单；比买入线便宜的才细查；合计 20 金封顶；单张按 C 档上限
L.execute("""
    local P, R = ForeverQuantPool, ForeverQuantRecommendations.recipes
    table.insert(R, { item_id = 7801, name = '配方：点名', profession = '炼金', cost = 0, min_price = 30000, net = 0, quantity = 9, sold_per_day = 9, typ = 40000, low = 30000, vendors = {}, snipe = true, line = 18000, ref = 40000 })
    table.insert(R, { item_id = 7802, name = '配方：没点名', profession = '炼金', cost = 0, min_price = 30000, net = 0, quantity = 9, sold_per_day = 2, typ = 40000, low = 30000, vendors = {} })
    local e = P.RecipeEntries()
    RE1 = e[7801] ~= nil and e[7801].kn.recipe == true and e[7801].kn.tier == "C" and e[7802] == nil
    local function mk(id, price) return { itemKey = { itemID = id, itemSuffix = 0, itemLevel = 0 }, minPrice = price } end
    RE2 = #P.RecipeResults({ mk(7801, 25000), mk(7802, 100) }) == 0
    local q = P.RecipeResults({ mk(7801, 25000), mk(7801, 15000) })
    RE3 = #q == 1 and q[1].kn.id == 7801 and q[1].low == 15000
    local old = ForeverQuantDB.blueBudget
    P.SetBudget(200); P.blueHeldAt = nil
    RE4 = P.BudgetOk("C", 40000, nil, true) == true and P.BudgetOk("C", 50000, nil, true) == false
    P.blueSpent = { A = 0, B = 0, C = 0, all = 110000, recipe = 110000 }; P.blueHeldAt = GetTime()
    RE5 = P.BudgetOk("C", 20000, nil, true) == false and P.BudgetOk("C", 20000) == true
    P.blueHeldAt = nil; P.SetBudget(old or 30)
    P.bq, P.bqTurn = nil, nil
    local saved = P.BlueEntries
    P.BlueEntries = function() return {} end
    RE6 = P.StartBlue(false) == true and P.bq.recipe == true          -- 只有配方要盯：那一遍就扫配方
    P.bq, P.BlueEntries = nil, saved
    table.remove(R); table.remove(R); P.recipeIds = nil""")
check("配方自动买：只有点了名的进名单，C 档；比买入线贵的不细查，便宜的细查", g.RE1 and g.RE2 and g.RE3)
check("配方自动买：预算 200 金时单张 4 金封顶、配方合计 12 金封顶（不影响蓝装）；扫货那一遍会轮到配方", g.RE4 and g.RE5 and g.RE6)
L.execute("""
    local keepDB, keepNote = ForeverQuantDB, ForeverQuantWire and ForeverQuantWire.Note
    local now = 1800000000
    local led, tl = {}, {}
    for i = 1, 90000 do led[i] = (now - (90000 - i) * 10) .. "|POST|1|0|1|100|x" .. i .. "|" end      -- 十秒一行：5 天 = 43200 行
    for i = 1, 9000 do tl[i] = now .. "|POST|1|0|1|1|y" .. i end
    ForeverQuantDB = { ledger = led, tradeLog = tl, ledgerBase = 7 }
    TB1a, TB1b = ForeverQuantTrimBooks(now)
    TB2 = #ForeverQuantDB.ledger == 43201 and ForeverQuantDB.ledgerBase == 7 + 90000 - 43201 and ForeverQuantDB.ledger[1] == led[90000 - 43200]
    TB3 = #ForeverQuantDB.tradeLog == 5000 and ForeverQuantDB.tradeBase == 4000 and ForeverQuantDB.tradeLog[5000] == tl[9000]
    TB4a, TB4b = ForeverQuantTrimBooks(now)                                -- 再来一次：没什么可裁
    local big = {}
    for i = 1, 80000 do big[i] = now .. "|POST|1|0|1|100|z" .. i .. "|" end -- 全是今天的：按 7 万行封顶
    ForeverQuantDB = { ledger = big }
    ForeverQuantTrimBooks(now)
    TB5 = #ForeverQuantDB.ledger == 70000 and ForeverQuantDB.ledgerBase == 10000
    ForeverQuantDB = keepDB""")
check("两本账封顶：流水留 5 天且不超 7 万行、操作日志留 5000 行，裁掉的条数记进 base，再裁一次不动",
      g.TB1a == 90000 - 43201 and g.TB1b == 4000 and g.TB2 and g.TB3 and g.TB4a == 0 and g.TB4b == 0 and g.TB5)
L.execute("""
    local keep = ForeverQuantDB
    ForeverQuantDB = { known = { ["15524:孤狼之斥候外套"] = { suffix = 14306, target = 7200 } }, holdings = {
        { item_id = 6584, name = "孤狼之斥候外套", suffix_id = 14306, target = 4000, priced_at = 5, post = 4000, fail = 9, vendor = true },
        { item_id = 6584, name = "孤狼之斥候外套", suffix_id = 14306, target = 4100 },
        { item_id = 6586, name = "夜枭之斥候手套", target = 3000 },
        { item_id = 100, name = "别的货", target = 1 } } }
    local T = ForeverQuantTrade
    FX1 = T.FixIds({ { id = 15524, name = "孤狼之斥候外套" }, { id = 6584, name = "孤狼之斥候外套" }, { id = 15527, name = "夜枭之斥候手套" }, { id = 999, name = "别的货" } })
    local h = ForeverQuantDB.holdings
    FX2 = h[1].item_id == 15524 and h[1].target == 7200 and h[1].priced_at == nil and h[1].fail == nil and h[1].vendor == nil
    FX3 = h[2].item_id == 6584 and h[2].target == 4100                    -- 包里确实有一件 6584：这条不动
    FX4 = h[3].item_id == 15527 and h[3].target == 3000 and h[4].item_id == 999
    FX5 = T.FixIds({ { id = 15524, name = "孤狼之斥候外套" }, { id = 6584, name = "孤狼之斥候外套" }, { id = 15527, name = "夜枭之斥候手套" } })
    ForeverQuantDB = keep""")
check("同名不同编号：记录的编号在包里没货、包里有同名另一编号没人认的 → 记录改过去并重新查价；对得上的不动；再跑一次不动",
      g.FX1 == 3 and g.FX2 and g.FX3 and g.FX4 and g.FX5 == 0)
print("全部通过" if ok else "有失败项")
sys.exit(0 if ok else 1)
