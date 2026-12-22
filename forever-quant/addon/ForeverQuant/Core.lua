-- ForeverQuant：展示 Python 生成的建议。只读行情、帮你搜索；不出价、不购买、不上架。
local ROWS, ROW_H, WIDTH, NCOL = 16, 22, 880, 10
local data = ForeverQuantRecommendations or {}
-- 定时复盘 agent 的机器指令（由 quant.agentpolicy 从 data/agent_policy.json 校验并导出，带过期时间）。
ForeverQuantAgent = {}
function ForeverQuantAgent.Rule(op)
    local p = rawget(_G, "ForeverQuantAgentPolicy")
    if type(p) ~= "table" or type(op) ~= "table" then return nil end
    local now = time()
    for _, r in ipairs(p.rules or {}) do
        local ends = tonumber(r.expires_at)
        if (ends == nil or now <= ends) and tonumber(r.item_id) == op.item_id
            and (r.suffix_id == nil or tonumber(r.suffix_id) == tonumber(op.suffix_id or 0)) then return r end
    end
end
function ForeverQuantAgent.Controls(name)
    local p = rawget(_G, "ForeverQuantAgentPolicy")
    if type(p) ~= "table" then return false end
    local now = time()
    for _, r in ipairs(p.rules or {}) do
        local ends = tonumber(r.expires_at)
        if r.action == "control" and r.name == name and (ends == nil or now <= ends) then return true end
    end
    return false
end
function ForeverQuantAgent.PriceRule(op, price, target)
    -- 智能层只写“什么条件下值得买”的价格函数；每一轮用当前同款实时中位价/参照重算，不记住上次批准价。
    local p = rawget(_G, "ForeverQuantAgentPolicy")
    if type(p) ~= "table" or type(op) ~= "table" then return nil end
    local now, px = time(), tonumber(price or op.max_unit_price) or 0
    local tgt = tonumber(target or op.target_unit_price) or 0
    if px <= 0 or tgt <= 0 then return nil end
    for _, q in ipairs(p.price_rules or {}) do
        local ends, ok = tonumber(q.expires_at), q.strategy == "BLUE" and op.strategy == "BLUE"
        if ok and (ends == nil or now <= ends) then
            if q.armor ~= nil and ((op.armor and true or false) ~= q.armor) then ok = false end
            if q.epic ~= nil and ((op.epic and true or false) ~= q.epic) then ok = false end
            if q.careful ~= nil and ((op.careful and true or false) ~= q.careful) then ok = false end
            if q.tier ~= nil and q.tier ~= op.tier then ok = false end
            local spd, others = tonumber(op.spd) or 0, tonumber(op.others) or 0
            if q.min_spd ~= nil and spd < q.min_spd then ok = false end
            if q.max_spd ~= nil and spd > q.max_spd then ok = false end
            if q.min_others ~= nil and others < q.min_others then ok = false end
            if q.max_others ~= nil and others > q.max_others then ok = false end
            if q.max_unit_price ~= nil and px > q.max_unit_price then ok = false end
            if px > math.floor(tgt * q.max_frac + 1e-9) then ok = false end
            local profit = math.floor(tgt * (1 - ((data and data.ah_cut) or 0.05))) - px
            if q.min_profit ~= nil and profit < q.min_profit then ok = false end
            if q.min_net_roi ~= nil and profit < px * q.min_net_roi then ok = false end
            if ok then return q end
        end
    end
end
local gearAll = data.opportunities or {}
local gearBudget = {}
for _, op in ipairs(gearAll) do if op.affordable then gearBudget[#gearBudget + 1] = op end end
local showAll = true                -- 「含买不起的」开关 2026-11-19 去掉了（预算早就取消了），一律显示全部
local gear = gearAll
local recipes = data.recipes or {}
local deList = data.disenchant or {}
local watches = data.watch or {}
local watchLiveAt
local AH_CUT = data.ah_cut or 0.05
local mode, offset, rows, headers = "gear", 0, {}, {}
local liveAt                     -- 配方价格最后一次在游戏内刷新的时间

local function Money(c)
    c = math.floor(c or 0)
    local neg = c < 0
    if neg then c = -c end
    local g, s, k = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
    local t
    if g > 0 then t = string.format("|cffffd700%dg|r |cffc7c7cf%ds|r", g, s)
    elseif s > 0 then t = string.format("|cffc7c7cf%ds|r |cffeda55f%dc|r", s, k)
    else t = string.format("|cffeda55f%dc|r", k) end
    return neg and ("|cffff4040-|r" .. t) or t
end

-- 装备用的计价：舍掉铜的零头，最小单位是银
local function Silver(c)
    c = math.floor(c or 0)
    local neg = c < 0
    if neg then c = -c end
    local g, s = math.floor(c / 10000), math.floor(c / 100) % 100
    local t
    if g > 0 then t = string.format("|cffffd700%dg|r", g) .. (s > 0 and string.format(" |cffc7c7cf%ds|r", s) or "")
    elseif s > 0 then t = string.format("|cffc7c7cf%ds|r", s)
    else t = "|cff808080<1s|r" end
    return neg and ("|cffff4040-|r" .. t) or t
end
local function SilverText(c)        -- 不带颜色的版本，写进说明文字里
    c = math.floor(c or 0)
    local g, s = math.floor(c / 10000), math.floor(c / 100) % 100
    if g > 0 then return s > 0 and string.format("%dg %ds", g, s) or string.format("%dg", g) end
    return s > 0 and string.format("%ds", s) or "<1s"
end

local function Age(t)
    if not t or t == 0 then return "?" end
    local m = math.floor((time() - t) / 60)
    if m < 1 then return "刚刚" end
    if m < 60 then return m .. " 分钟前" end
    return string.format("%.1f 小时前", m / 60)
end

local function Stars(n)       -- 一到三星：金色实心 + 灰色补位；零星 = 你标了"不要"
    n = math.max(0, math.min(3, n or 1))
    return "|cffffd700" .. string.rep("★", n) .. "|r|cff444444" .. string.rep("★", 3 - n) .. "|r"
end
-- 人工标注：你说"要"的一律三星（并且当作已验证，可以进自动买入），你说"不要"的一律零星。
-- 每标一次记一条校正记录（当时模型给了几星、理由是什么），电脑端用 python3 -m quant marks 汇总，看模型错在哪。
-- 两个独立的指标：星级 = 这件东西好不好（有没有人要）；差价 = 目标卖价是现价的几倍（标得有多便宜）。
-- 买不买由两者一起定：
--   三星 + 已验证 + 差价够       -> 买
--   三星但差价低                 -> 犹豫（列出来，不自动买）
--   二星但差价特别高             -> 已验证的买；没验证的"值得看"
--   同款抬轿子（别人都挂得贵）   -> 在同款印证那一步已经加了一星并算作已验证，所以二星会走到上面"买"的那一档
local GAP_OK, GAP_BIG = 2.5, 3.0      -- 三星的起买线；二星的起买线（本钱高了，从 4 倍降到 3 倍）
local function Gap(op)
    if (op.max_unit_price or 0) <= 0 then return 0 end
    return (op.target_unit_price or 0) / op.max_unit_price
end
local function Verdict(op, raw)
    if ForeverQuantDB and ForeverQuantDB.selfUse and ForeverQuantDB.selfUse[op.item_id] then return "skip" end -- 当前明确的用户自用保留品：不是可挑战的历史偏好
    if not raw and ForeverQuantThin and ForeverQuantThin.BuyBlocked(op) then return "full" end
    local agent = ForeverQuantAgent and ForeverQuantAgent.Rule(op)
    if agent then
        -- 玩家给智能的授权：旧的人工「要/不要」是可被证据和实验挑战的先验，不是永久禁令。
        if agent.action == "skip" then return "skip" end
        if agent.action == "watch" then return "look" end
    end
    -- 同款仓位满：同一件货手里+挂着的件数不超过"最近一天卖出的件数 + 1"（最多 8 件）；卖得快的可多备，没卖的只留1件。
    -- （你亲手点「要」的那一下照买；控价的货有自己的件数上限，不走这条）
    local T = ForeverQuantTrade
    if op.bid then return ((op.max_unit_price or 0) <= op.bid) and "buy" or "look" end      -- 你定了收购价的配方：到价就买（张数在做候选时已经卡过）
    if op.corner then                                      -- 买断重挂（条件在做候选时查过，见 Pool.CORNER）：不看「囤够了」「待卖出」，只看标注、单件上限和蓝装总预算
        local P = ForeverQuantPool
        if op.marked == "no" or not P then return "skip" end
        local B, price = P.Budget(), op.max_unit_price or 0
        return (price <= B.unitHigh and P.BlueSpent().all + price <= B.total) and "buy" or "look"
    end
    if op.floor then                                      -- 保底试挂：独立的小额1只规则，不冒充高胜率模型，也不受「新品先试」拦阻
        local T = ForeverQuantTrade
        if op.marked == "no" then return "skip" end
        if not op.floorBuy or (op.expected_profit or 0) < ((ForeverQuantFloor and ForeverQuantFloor.MIN_PROFIT) or 100) then return "look" end
        if T and T.Overstocked and T.Overstocked(op.name) then return "full" end
        if T and T.Flop and T.Flop(op.name) then return "flop" end
        return "buy"
    end
    if T and T.Overstocked and not op.ctlBuy and not op.guard and T.Overstocked(op.name) then return "full" end
    -- 保护性收货（规则见 Trade.GUARD，条件在做成候选时已经查过）：我们已经有货在挂，低价同行会压住我们的卖价。
    -- 历史流拍说明普通加仓要谨慎，但不能反过来阻止护住现有库存的价；因此只受人工「不要」和购买前资金/数量闸约束。
    if op.guard and (op.marked ~= "no" or (agent and agent.action == "approve")) then return "buy" end
    -- 多次流拍的货要罚（规则见 Trade.Flop）：本来该买的，先把目标卖价按档打折再判一遍，打完折还够买、还有 15% 利润才买；
    -- 罚到头的（系数 0）一律不买。你标过「要」的也受这条限制。
    if not raw and T and T.Flop and not op.ctlBuy then
        -- 进过货却一件没卖出去的不再加仓：这件货（带后缀的全名）我们经手过（手里有、挂过）但从没正常卖出过的，不自动买。
        -- 从没经手过的新货不拦（先买一件试，卖掉才接着买）。你亲手标「要」的照买；/fq new on 可以整体放开。
        if op.marked ~= "want" and (op.strategy == "GEAR" or op.strategy == "BLUE") and not T.Proven(op.name) then
            local v = Verdict(op, true)
            return v == "buy" and "new" or v
        end
        local f = T.Flop(op.name)
        if f then
            local v = Verdict(op, true)
            if v ~= "buy" then return v end
            if f <= 0 then return "flop" end
            local keep = op.target_unit_price or 0
            op.target_unit_price = math.floor(keep * f)
            v = Verdict(op, true)
            if v == "buy" and math.floor(op.target_unit_price * (1 - AH_CUT)) < (op.max_unit_price or 0) * 1.15 then v = "flop" end
            op.target_unit_price = keep
            return v == "buy" and "buy" or "flop"
        end
    end
    -- 你标过「要」：意思是"这个差价倍数我愿意买"。以后差价不低于当时那个倍数才自动买；星级不因此改变。
    if op.marked == "want" and Gap(op) >= (op.wantGap or 0) * 0.97 then return "buy" end
    -- 旧的「不要」可以被有价格上限/有效期的 approve 实验覆盖；peer=="flat" 是价格证据而不是人工偏好，仍保留。
    if (op.marked == "no" and not (agent and agent.action == "approve")) or op.peer == "flat" then return "skip" end
    -- 蓝色武器的超低价单：另有两把以上同款作参照、明显是标错的，直接算「买」（「自动买入」开着才会真去买）；
    -- 只有它一把或只有一把可比时，参照价靠不住，只提醒
    -- 不在蓝装上压大本钱：单把超过上限的、或者买了以后蓝武占用的本钱超过总上限的，也只提醒
    if op.strategy == "BLUE" and op.ctlBuy then
        local T = ForeverQuantTrade
        local c = T and T.Control(op.name)
        if not c or (op.max_unit_price or 0) > c.bid then return "look" end
        local listed, held = T.ControlState(op.name)
        return (#listed + held < c.maxUnits) and "buy" or "look"
    end
    if op.strategy == "BLUE" then
        local P = ForeverQuantPool
        local price = op.max_unit_price or 0
        -- 实时价格条件（首选）：每轮用当前实时中位价/历史参照重算，由智能设定的品类价格函数决定。
        local priceRule = ForeverQuantAgent and ForeverQuantAgent.PriceRule(op)
        -- approve 只留作特殊例外：可覆盖旧“同款参照不足”/nobuy/人工不要，蓝装预算仍强制。
        local agentOk = agent and agent.action == "approve"
        local cap = agentOk and tonumber(agent.max_unit_price) or nil
        local evidenceOk = op.blueAuto or priceRule or (cap and price > 0 and price <= cap)
        if evidenceOk and P and P.BudgetOk(op.tier, price, op.epic, op.recipe, op.careful) then return "buy" end
        return "look"
    end
    if op.strategy ~= "GEAR" then return "skip" end
    -- 老主顾（Trade.Fast）：按自己的成交价算，差价够 1.6 倍就买，不看星级。同款印证过的（op.peer），目标价已经压到同款以下，取低的那个
    local own = T and T.Fast and (op.max_unit_price or 0) <= T.FAST.maxPrice and T.Fast(op.name)
    if own then
        local t, price = own, op.max_unit_price or 0
        if op.peer and (op.target_unit_price or 0) < t then t = op.target_unit_price or 0 end
        if price > 0 and t >= price * T.FAST.gap and math.floor(t * (1 - AH_CUT)) - price >= (RULE and RULE.min_unit_profit or 1500) then return "buy" end
    end
    -- 定时复盘 agent 的灰色地带复核：只对正常绿装且已经通过验证/囤货/流拍等风控、走到最后一档仍拿不准的候选，
    -- 才可按明确的价格上限和有效期放行（approve）；不能盖过人工「不要」、囤够了、流拍惩罚。
    if agent and agent.action == "approve" and op.strategy == "GEAR" and not op.guard then
        local cap = tonumber(agent.max_unit_price)
        if cap and cap > 0 and (op.max_unit_price or 0) <= cap then return "buy" end
    end
    -- 起买线跟着"好不好卖"走（玩家 2026-11-18 定的：要的是真能卖出去的流动性，利润倍数可以让）：
    -- 这类货（类型 + 后缀）实测明显好卖的（op.si >= 114）2 倍就买，不低于平均的 2.5 倍，没有实测数据的照旧（三星 2.5 倍、二星 3 倍）。
    local stars, gap = op.stars or 1, Gap(op)
    local si = op.si or 0
    local liq = (T and T.GAP_LIQ) or 2.0                   -- 实测明显好卖的那些类别的起买线（Trade.GAP_LIQ）
    local need3 = (si >= 114) and liq or GAP_OK
    local need2 = (si >= 114) and liq or ((si >= 100) and GAP_OK or GAP_BIG)
    -- 已验证的组合才放宽保底差价；未验证/属性待确认的仍按原 2.5/3 倍，不能靠纯低价绕过验证。
    if op.verified and RULE and tonumber(RULE.verified_gap) then
        local vg = tonumber(RULE.verified_gap)
        need3 = math.min(need3, vg)
        need2 = math.min(need2, vg)
    end
    if stars >= 3 then
        if gap < need3 then return "hesitate" end
        return op.verified and "buy" or "look"
    end
    if stars == 2 and gap >= need2 then return op.verified and "buy" or "look" end
    return "skip"
end
ForeverQuantVerdict = Verdict       -- 给测试用
local VERDICT_TEXT = { new = "|cffaaaaaa待卖出|r", flop = "|cffff8040流拍多|r", full = "|cffaaaaaa同款仓位满|r", buy = "|cff40ff40买|r", hesitate = "|cffffd040犹豫|r", look = "|cff55ccff值得看|r", skip = "|cff808080-|r" }

local function MarkKey(op) return op.item_id .. ":" .. (op.suffix_id or 0) end
-- 标注存的是：「要」连同当时的差价倍数 { want = true, gap = 3.2 }；「不要」是 "no"。老版本存的 "want" 没有倍数，当作 0（任何差价都要）。
local function MarkOf(m)
    if type(m) == "table" then return "want", m.gap or 0 end
    if m == "want" then return "want", 0 end
    return m, nil
end
local function ApplyMarks(list)
    if not ForeverQuantDB or not list then return list end
    local marks = ForeverQuantDB.marks or {}
    local keep, drop = {}, {}
    ForeverQuantDB.known = ForeverQuantDB.known or {}
    for _, op in ipairs(list) do
        if op.name and (op.target_unit_price or 0) > 0 and not op.guard then      -- 保护性收货的那条不是模型的估价，不记进池子
            local k = op.item_id .. ":" .. op.name
            local old = ForeverQuantDB.known[k]
            local st = op.model_stars or op.stars or 1
            ForeverQuantDB.known[k] = { target = op.target_unit_price, buy = op.max_unit_price, suffix = op.suffix_id or 0, stars = st,
                best = math.max(st, old and (old.best or old.stars) or 0),               -- 历史上到过的最高星级：决定进不进高概率池
                verified = (op.model_verified or op.verified or (old and old.verified)) and true or false, si = op.si or (old and old.si),
                ilvl = (op.ikey and op.ikey.itemLevel) or (old and old.ilvl), id = op.item_id, name = op.name, t = time() }
        end
        if op.model_stars == nil then op.model_stars, op.model_verified = op.stars or 1, op.verified end
        local m, wantGap = MarkOf(marks[MarkKey(op)])
        op.wantGap = wantGap
        if m == "want" then op.stars, op.verified, op.marked = op.model_stars, op.model_verified, "want"      -- 星级照模型的，不改
        elseif m == "no" then op.stars, op.verified, op.marked = 0, false, "no"
        elseif op.guard then op.marked = "want"                             -- 保护性收货本来就是“标要”候选：不能被人工标注表覆盖成 nil
        else op.stars, op.verified, op.marked = op.model_stars, op.model_verified, nil end
        if m == "no" then drop[#drop + 1] = op else keep[#keep + 1] = op end
    end
    for i = 1, #keep do list[i] = keep[i] end              -- "不要"的沉到最后，顺序其余不变
    for i = 1, #drop do list[#keep + i] = drop[i] end
    return list
end
local function SetMark(op, want)
    ForeverQuantDB.marks = ForeverQuantDB.marks or {}
    ForeverQuantDB.corrections = ForeverQuantDB.corrections or {}
    local k = MarkKey(op)
    local old = MarkOf(ForeverQuantDB.marks[k])
    local kind = want and "want" or "no"
    local new = nil
    if old ~= kind then                                    -- 再点一次同一个 = 取消标注
        new = want and { want = true, gap = math.floor(Gap(op) * 10) / 10, t = time() } or "no"
    end
    ForeverQuantDB.marks[k] = new
    local clean = function(t) return (string.gsub(tostring(t or ""), "|", "/")) end
    table.insert(ForeverQuantDB.corrections, table.concat({ "#MARK", time(), (new == nil and "clear") or kind, op.item_id, op.suffix_id or 0,
        clean(op.name), op.model_stars or op.stars or 1, op.model_verified and 1 or 0, op.max_unit_price or 0,
        op.target_unit_price or 0, clean(op.reason) }, "|"))
end

local function ItemInfo(id) return ((C_Item and C_Item.GetItemInfo) or GetItemInfo)(id) end
local function BagCount(id) return ((C_Item and C_Item.GetItemCount) or GetItemCount)(id) or 0 end
-- 自动分解的状态和入口在文件后面定义，这里先声明，前面的界面代码才引用得到
local auto, StartAutoDE, StopAutoDE
local function ItemLink(id) local _, link = ItemInfo(id) return link end

-- 监控项：按当前价格重算分解期望、利润和结论（和 Python 里的算法一致）
local function Recalc(w)
    local ev, best = 0, 0
    for _, y in ipairs(w.yields) do
        local v = y.chance * y.qty * math.floor(math.floor(y.price * 0.97) * (1 - AH_CUT))
        ev = ev + v
        if y.id == w.main_id then w.main_price = y.price end
    end
    w.ev = math.floor(ev)
    w.profit_min, w.profit_wall = w.ev - w.min_price, w.ev - w.wall_price
    w.max_buy = math.floor(w.ev / (1 + (w.min_roi or 0.15)))      -- 买入价超过这个数，利润率就不够了
    if (w.main_spd or 0) < 50 then w.verdict = "停"
    elseif w.profit_min > 0 and w.min_price > 0 and w.profit_min / w.min_price >= (w.min_roi or 0.15) then w.verdict = "可以做"
    elseif w.profit_min > 0 then w.verdict = "利润太薄"
    else w.verdict = "停" end
end
for _, w in ipairs(watches) do Recalc(w) end
local VERDICT_COLOR = { ["可以做"] = "|cff40ff40", ["利润太薄"] = "|cffffd040", ["停"] = "|cffff4040" }

-- 选一个商人：优先玩家当前所在地图的，其次列表里第一个；r.pick 是玩家点"导航"轮换到的那个
local function BestVendor(r)
    local vs = r.vendors
    if not vs or #vs == 0 then return nil end
    if r.pick and vs[r.pick] then return vs[r.pick], r.pick end
    local here = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    for i, v in ipairs(vs) do
        if v.map ~= 0 and v.map == here then return v, i end
    end
    return vs[1], 1
end

-- 在地图上给商人打导航点，并把世界地图翻到那里（装了 OpenMap 就用它的无缝地图）
local function Navigate(r)
    local vs = r.vendors
    if not vs or #vs == 0 then return end
    local _, cur = BestVendor(r)
    if r.navigated then r.pick = cur % #vs + 1 end      -- 再点一次：换下一个商人
    r.navigated = true
    local v = BestVendor(r)
    local x, y = v.x / 100, v.y / 100
    local where = string.format("%s %.0f,%.0f %s", v.zone, v.x, v.y, v.name)
    if v.map == 0 then
        print("|cff55ccffFQ|r 这张地图没有对应的地图编号，没法自动导航：" .. where)
        return
    end
    local pinned = false
    if C_Map.SetUserWaypoint and UiMapPoint and UiMapPoint.CreateFromCoordinates
        and (not C_Map.CanSetUserWaypointOnMap or C_Map.CanSetUserWaypointOnMap(v.map)) then
        pinned = pcall(C_Map.SetUserWaypoint, UiMapPoint.CreateFromCoordinates(v.map, x, y))
        if pinned and C_SuperTrack and C_SuperTrack.SetSuperTrackedUserWaypoint then
            pcall(C_SuperTrack.SetSuperTrackedUserWaypoint, true)
        end
    end
    if TomTom and TomTom.AddWaypoint then
        pcall(TomTom.AddWaypoint, TomTom, v.map, x, y, { title = v.name .. "（" .. r.name .. "）", from = "ForeverQuant" })
    end
    pcall(function()
        if not WorldMapFrame:IsShown() then ToggleWorldMap() end
        WorldMapFrame:SetMapID(v.map)
        if OpenMapAPI and OpenMapAPI.WorldFromMap and OpenMapAPI.ShowWorld then
            local u, w = OpenMapAPI.WorldFromMap(v.map, x, y)
            if u then OpenMapAPI.ShowWorld(u, w) end
        end
    end)
    print(string.format("|cff55ccffFQ|r %s：%s%s%s", r.name, where, pinned and "（已设导航点）" or "（没能设导航点，请按坐标找）",
        #vs > 1 and string.format("。共 %d 处有卖，再点一次「导航」换下一处。", #vs) or ""))
end

-- 每个页签：列定义 {标题, x, 宽, 取值函数}
local fishRows = {}        -- 钓鱼页的行，内容在后面的 BuildFishRows 里填
local bizRows = {}         -- 经营总览页的行
local ledgerRows = {}      -- 账本页的行，内容在后面的 BuildLedgerRows 里填
local todRows = (ForeverQuantRecommendations and ForeverQuantRecommendations.wave and ForeverQuantRecommendations.wave.items) or {}      -- 大宗套利页的行
local function Dur(sec)    -- 时长：分钟 / 小时 / 天
    if not sec then return "-" end
    if sec < 3600 then return string.format("%d 分钟", math.max(1, math.floor(sec / 60))) end
    if sec < 86400 then return string.format("%.1f 小时", sec / 3600) end
    return string.format("%.1f 天", sec / 86400)
end

--------------------------------------------------------------------------------
-- 滞销降价：反复流拍的装备可以在这里由人亲手设一个「一口价」。
-- 这不是新的自动规则：只有点了行尾按钮、在弹窗里确认后，才给这些货加上 h.fixed / h.lowByUI。
-- 人工价记在 ForeverQuantDB.priceLow（同物品编号+全名，含后缀名），从在挂撤下或流拍回来再次上架时仍然生效；
-- 直到点「恢复自动」或库存卖空（下次打开本页时自动清理），不会改动别件同名不同编号的货。
-- 用全局模块是为了不增加 Refresh 的外部变量；Lua 5.1 每函数最多 60 个。
ForeverQuantClearance = { DAYS = 7, MIN_FAILS = 2, rows = {}, n = 0 }
function ForeverQuantClearance.Key(itemId, name) return tostring(itemId or 0) .. ":" .. tostring(name or "") end
function ForeverQuantClearance.Override(row)
    local m = ForeverQuantDB and ForeverQuantDB.priceLow
    return m and row and m[ForeverQuantClearance.Key(row.item_id, row.name)] or nil
end
function ForeverQuantClearance.GoldText(price)
    price = math.floor(tonumber(price) or 0)
    local g, rest = math.floor(price / 10000), price % 10000
    if rest == 0 then return tostring(g) end
    return (string.format("%d.%04d", g, rest):gsub("0+$", ""))
end
function ForeverQuantClearance.ParseGold(text)
    if type(text) ~= "string" then return nil, "没有输入价格" end
    local s = string.gsub(text, "%s+", "")
    s = string.gsub(s, "金$", "")
    if s == "" or (not string.match(s, "^%d+%.?%d*$") and not string.match(s, "^%.%d+$")) then
        return nil, "只填数字（单位金，可带小数，例如 0.85）"
    end
    local gold = tonumber(s)
    if not gold or gold <= 0 then return nil, "价格必须大于 0" end
    local copper = math.floor(gold * 10000 + 0.5)
    if copper < 1 or copper > 99999999 then return nil, "价格超出可填范围" end
    return copper
end
function ForeverQuantClearance.Same(a, row)
    return a and row and a.name == row.name and (a.item_id or 0) == (row.item_id or 0)
end
function ForeverQuantClearance.Restore(h)
    local p = h and h.lowPrev
    if not (h and h.lowByUI) then return end
    h.lowByUI, h.lowPrev = nil, nil
    h.fixed = p and p.fixed or nil
    h.vendor = p and p.vendor or nil
    h.fail = p and p.fail or nil
    h.failRounds = p and p.failRounds or nil
    h.hold = p and p.hold or nil
    h.wait = p and p.wait or nil
    h.waitLow = p and p.waitLow or nil
    h.lowSince = p and p.lowSince or nil
    h.failAt = p and p.failedAt or nil
    h.post, h.priced_at = nil, nil
end
function ForeverQuantClearance.Apply(h)
    if not (h and h.name and h.item_id and ForeverQuantDB) then return false end
    local low = ForeverQuantClearance.Override(h)
    if low then
        if not h.lowByUI then
            h.lowPrev = { vendor = h.vendor, fail = h.fail, failRounds = h.failRounds, hold = h.hold, wait = h.wait,
                           waitLow = h.waitLow, lowSince = h.lowSince, failedAt = h.failAt, fixed = h.fixed }
            h.lowByUI = true
        end
        h.fixed, h.post, h.priced_at = low.price, low.price, time()
        h.vendor, h.fail, h.failRounds, h.hold, h.wait, h.waitLow, h.lowSince = nil, nil, nil, nil, nil, nil, nil
        return true
    elseif h.lowByUI then
        ForeverQuantClearance.Restore(h)
    end
    return false
end
-- 对正在挂的货：只撤同编号、同全名的挂单，并且只在当前挂价高于新价时撤（低价改价才需要重挂）。
-- 复用插件原有的撤单队列；CancelOne 会把撤下来的货放进待上架并带上 lowByUI，取回后继续按人工价挂。
function ForeverQuantClearance.QueueCancel(row, price)
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then return 0, "拍卖行没开" end
    if not (C_AuctionHouse and C_AuctionHouse.GetNumOwnedAuctions and C_AuctionHouse.GetOwnedAuctionInfo) then return 0, "没有拍卖行接口" end
    local T = ForeverQuantTrade
    T.cancelQ = T.cancelQ or {}
    local queued = {}
    for _, c in ipairs(T.cancelQ) do if c.auctionID then queued[c.auctionID] = true end end
    local n = 0
    for i = 1, (C_AuctionHouse.GetNumOwnedAuctions() or 0) do
        local info = C_AuctionHouse.GetOwnedAuctionInfo(i)
        local name = info and info.itemLink and string.match(info.itemLink, "%[(.-)%]")
        local id = info and info.itemKey and info.itemKey.itemID
        if info and (info.status or 0) == 0 and id == row.item_id and name == row.name
            and (info.buyoutAmount or 0) > price and not queued[info.auctionID] then
            T.cancelQ[#T.cancelQ + 1] = { auctionID = info.auctionID, name = name, was = info.buyoutAmount, price = price,
                                          id = id, lowByUI = true }
            queued[info.auctionID] = true
            n = n + 1
        end
    end
    if n > 0 then
        if ForeverQuantAction and not ForeverQuantAction.key then pcall(ForeverQuantAction.Bind) end
    end
    return n
end
function ForeverQuantClearance.SetLow(row, price)
    if not (row and row.item_id and row.name) then return 0, 0 end
    price = math.floor(tonumber(price) or 0)
    if price < 1 then print("|cff55ccffFQ|r 低价无效：请填大于 0 的金数。") return 0, 0 end
    local DB = ForeverQuantDB
    DB.priceLow = DB.priceLow or {}
    local key = ForeverQuantClearance.Key(row.item_id, row.name)
    DB.priceLow[key] = { price = price, item_id = row.item_id, name = row.name, t = time() }
    local held = 0
    for _, h in ipairs(DB.holdings or {}) do
        if ForeverQuantClearance.Same(h, row) then
            ForeverQuantClearance.Apply(h)
            held = held + 1
        end
    end
    local queued, why = ForeverQuantClearance.QueueCancel(row, price)
    local msg = string.format("|cffffd040手动低价|r %s：%s，持续到恢复自动或卖完（在手 %d 件", row.name or "?", SilverText(price), held)
    if queued > 0 then msg = msg .. string.format("；在挂 %d 件已排队撤下，取回后按此价重挂", queued) end
    msg = msg .. "）。"
    if (row.openN or 0) > queued then
        msg = msg .. (why and ("在挂的还没动：" .. why .. "；") or "其余在挂当前价不高于新价，未撤；")
        msg = msg .. "打开拍卖行再点一次可立即改在挂的，到期也会按此价。"
    end
    if held + queued > 0 then msg = msg .. " 去「上架背包里的货」或等自动上架。" end
    print("|cff55ccffFQ|r " .. msg)
    return held, queued
end
function ForeverQuantClearance.ClearLow(row)
    if not (row and row.item_id and row.name) then return 0 end
    local DB = ForeverQuantDB
    DB.priceLow = DB.priceLow or {}
    DB.priceLow[ForeverQuantClearance.Key(row.item_id, row.name)] = nil
    local n = 0
    for _, h in ipairs(DB.holdings or {}) do
        if ForeverQuantClearance.Same(h, row) and h.lowByUI then
            ForeverQuantClearance.Restore(h)
            n = n + 1
        end
    end
    local T = ForeverQuantTrade
    for _, c in ipairs((T and T.cancelQ) or {}) do
        if c.lowByUI and c.id == row.item_id and c.name == row.name then
            c.lowByUI, c.price = nil, 0
            c.ref = ((row.target or 0) > 0 and row.target) or c.ref or c.was
        end
    end
    print(string.format("|cff55ccffFQ|r |cffffd040恢复自动|r %s：已清除手动低价（恢复在手 %d 件%s）。已经挂在拍卖行的当前价格不会立刻改；到期后自动定价。",
        row.name or "?", n, n > 0 and "，原本被拦/卖店的标记也一并恢复" or ""))
    return n
end
function ForeverQuantClearance.AskPrice(row)
    if not (row and row.item_id and row.name) then return end
    local ok = pcall(function()
        StaticPopupDialogs["FOREVERQUANT_LOW"] = StaticPopupDialogs["FOREVERQUANT_LOW"] or {
            text = "%s", button1 = "确认低价", button2 = "取消", hasEditBox = true, timeout = 0, whileDead = true, hideOnEscape = true,
            OnAccept = function(self, d)
                local box = self.editBox or self.EditBox
                local price, why = ForeverQuantClearance.ParseGold(box and box:GetText() or "")
                if not price then print("|cff55ccffFQ|r 低价无效：" .. tostring(why)) return end
                ForeverQuantClearance.SetLow(d, price)
                if ForeverQuantDebugGo then ForeverQuantDebugGo("clearance") end
            end,
        }
        local vendor = select(11, ItemInfo(row.item_id)) or 0
        local txt = string.format("%s\n近7天流拍 %d 次 / 成交 %d 次 · 在手 %d 件 / 在挂 %d 件\n成本约 %s · 当前/目标 %s · 商店回收 %s\n\n输入你愿意接受的一口价（金，可带小数，例如 0.85）：",
            row.name or "?", row.fails or 0, row.sold7 or 0, #(row.holdings or {}), row.openN or 0,
            row.cost > 0 and SilverText(row.cost) or "-", row.current > 0 and SilverText(row.current) or (row.target > 0 and SilverText(row.target) or "-"),
            vendor > 0 and SilverText(vendor) or "-")
        local dlg = StaticPopup_Show("FOREVERQUANT_LOW", txt)
        if dlg then
            dlg.data = row
            local box = dlg.editBox or dlg.EditBox
            if box then
                box:SetText(ForeverQuantClearance.GoldText(row.manual or row.current or row.target or row.cost or 0))
                if box.HighlightText then box:HighlightText() end
                if box.SetFocus then box:SetFocus() end
            end
        end
    end)
    if not ok then print("|cff55ccffFQ|r 弹不出低价输入框：请确认插件界面已加载。") end
end
function ForeverQuantClearance.Build()
    local DB, Lg = ForeverQuantDB or {}, ForeverQuantLedger
    if Lg and Lg.Build then Lg.Build() end
    -- 先把手上的低价标记录应用上（读档后也靠这一步接着生效）。
    for _, h in ipairs(DB.holdings or {}) do ForeverQuantClearance.Apply(h) end
    local now, since = time(), time() - ForeverQuantClearance.DAYS * 86400
    local groups, list = {}, {}
    local function group(id, name, suffix)
        local key = ForeverQuantClearance.Key(id, name)
        local g = groups[key]
        if not g then
            g = { key = key, item_id = id, name = name, suffix_id = suffix or 0, holdings = {}, openRows = {}, fails = 0, sold7 = 0,
                  relist = 0, vendor = 0, stuck = 0, cost = 0, costN = 0, current = 0, target = 0, openN = 0, openSum = 0 }
            groups[key] = g
        end
        if (not g.suffix_id or g.suffix_id == 0) and suffix and suffix ~= 0 then g.suffix_id = suffix end
        return g
    end
    for _, h in ipairs(DB.holdings or {}) do
        if h.name and h.item_id then
            local g = group(h.item_id, h.name, h.suffix_id)
            g.holdings[#g.holdings + 1] = h
            if h.relist and h.relist > g.relist then g.relist = h.relist end
            if h.vendor then g.vendor = g.vendor + 1 end
            if (h.fail or 0) >= 2 or h.hold then g.stuck = g.stuck + 1 end
            if h.cost then g.cost, g.costN = g.cost + h.cost, g.costN + 1 end
            if (h.target or 0) > g.target then g.target = h.target end
        end
    end
    for _, r in ipairs((Lg and Lg.rows) or {}) do
        if r.name and r.item_id and r.item_id ~= 0 then
            local g = group(r.item_id, r.name, r.suffix_id)
            if r.status == "open" then
                g.openRows[#g.openRows + 1] = r
                g.openN = g.openN + 1
                local p = r.price or 0
                g.openSum = g.openSum + p
                if p > 0 and (g.current == 0 or p < g.current) then g.current = p end
            elseif r.status == "expired" and (r.ended or 0) >= since then
                g.fails = g.fails + 1
            elseif r.status == "sold" and (r.sold or 0) >= since then
                g.sold7 = g.sold7 + 1
            end
        end
    end
    local live = {}
    for key, g in pairs(groups) do
        local low = ForeverQuantClearance.Override(g)
        local nHold, nOpen = #g.holdings, #g.openRows
        if nHold + nOpen > 0 then
            live[key] = true
            local chronic = (g.fails >= ForeverQuantClearance.MIN_FAILS and g.fails > g.sold7) or g.relist >= 1 or g.vendor > 0 or g.stuck > 0
            if chronic or low then
                g.manual = low and low.price or nil
                g.hasOverride = low ~= nil
                g.cost = g.costN > 0 and math.floor(g.cost / g.costN) or 0
                local bits = {}
                if nHold > 0 then bits[#bits + 1] = "待挂 " .. nHold end
                if nOpen > 0 then bits[#bits + 1] = "在挂 " .. nOpen end
                if g.vendor > 0 then bits[#bits + 1] = "卖店停" elseif g.stuck > 0 then bits[#bits + 1] = "挂失败停" end
                g.stateText = table.concat(bits, " · ")
                g.hint = g.manual and "手动低价中" or (nOpen > 0 and "可撤下改价" or "可设低价")
                list[#list + 1] = g
            end
        end
    end
    table.sort(list, function(a, b)
        if (a.vendor > 0) ~= (b.vendor > 0) then return a.vendor > 0 end
        if a.fails ~= b.fails then return a.fails > b.fails end
        if a.relist ~= b.relist then return a.relist > b.relist end
        if a.openN ~= b.openN then return a.openN > b.openN end
        return tostring(a.name) < tostring(b.name)
    end)
    -- 没有库存/在挂的旧手动价清掉，免得下次碰巧买到同名装备时意外沿用。
    local stale = {}
    for key, _ in pairs(DB.priceLow or {}) do if not live[key] then stale[#stale + 1] = key end end
    for _, key in ipairs(stale) do DB.priceLow[key] = nil end
    local heldN, openN = 0, 0
    for _, g in ipairs(list) do heldN, openN = heldN + #g.holdings, openN + #g.openRows end
    ForeverQuantClearance.n, ForeverQuantClearance.heldN, ForeverQuantClearance.openN = #list, heldN, openN
    ForeverQuantClearance.rows = list
    if #list == 0 then
        ForeverQuantClearance.rows = { { note = true, noteText = "现在没有反复卖不出去的装备（近7天流拍≥2次且多于成交，或已停卖/挂失败）。" } }
    end
    return ForeverQuantClearance.rows
end
ForeverQuantClearance.Rows = ForeverQuantClearance.Build
function ForeverQuantClearance.Summary()
    if ForeverQuantClearance.n <= 0 then return "现在没有反复卖不出去的装备 · 条件：近7天流拍≥2次且多于成交，或已判卖店的货" end
    return string.format("反复卖不出去 %d 种（在手 %d 件 / 在挂 %d 件）· 行尾左键设低价，右键恢复自动 · 设价后打开拍卖行点「上架背包里的货」或等自动上架",
        ForeverQuantClearance.n, ForeverQuantClearance.heldN or 0, ForeverQuantClearance.openN or 0)
end

--------------------------------------------------------------------------------
-- 薄盘实验 v1：稳定把约一半的绿色后缀SKU分到实验组，另半保持原逻辑做对照。
-- 实验组只在美东18:00–01:59「空盘收筹」——不挂自己的货，只吃无货推荐价/低价挂单；
-- 美东02:00–17:59「薄盘高锚」——一次只允许一件在挂，按自己的实卖中位/快速成交价上浮，成交后阶梯加价、流拍降档。
-- 16:00以后不再新挂（2小时挂单自然到期），避免18:00切换时还留着旧价当公开锚。
-- 这是可回退的A/B实验：/fq thin off 立即让这批SKU走回基线；/fq thin reset 清掉阶梯状态。
-- 时间按美东标准时（冬季UTC-5，本机UTC+8减13小时）；周中/周末各自存配置和计数，后续用实盘数据调窗。
ForeverQuantThin = { VERSION = "thin-v1", ET_OFFSET = -5 }
function ForeverQuantThin.Key(item_id, name) return tostring(item_id or 0) .. ":" .. tostring(name or "") end
function ForeverQuantThin.Hash(item_id, name)
    local s, h = ForeverQuantThin.Key(item_id, name), 5381
    for i = 1, #s do h = (h * 33 + string.byte(s, i)) % 2147483647 end
    return h
end
function ForeverQuantThin.Arm(item_id, name)
    return (ForeverQuantThin.Hash(item_id, name) % 100 < 50) and "thin" or "control"
end
function ForeverQuantThin.Cfg()
    local DB = ForeverQuantDB
    if not DB then return nil end
    local c = DB.thin
    if not c then
        c = { enabled = false }
        DB.thin = c
    end
    if c.enabled == nil then c.enabled = false end
    if c.target == nil then c.target = 2 end
    if c.baseLift == nil then c.baseLift = 0.20 end
    if c.stepLift == nil then c.stepLift = 0.10 end
    if c.maxLevel == nil then c.maxLevel = 3 end
    if c.minLevel == nil then c.minLevel = -2 end
    if c.shadowDays == nil then c.shadowDays = 7 end
    if c.maxItems == nil then c.maxItems = 20 end          -- 实验仓总格数硬上限：正常生意优先，不让实验把背包/邮箱塞满
    c.weekday = c.weekday or { start = 18, finish = 2 }
    c.weekend = c.weekend or { start = 18, finish = 2 }
    c.states = c.states or {}
    return c
end
function ForeverQuantThin.Active()
    local DB = ForeverQuantDB
    return DB and DB.thin and DB.thin.enabled == true
end
function ForeverQuantThin.Enable(on)
    local c = ForeverQuantThin.Cfg()
    if not c then return nil end
    c.enabled = on and true or false
    if on and not c.startedAt then c.startedAt = time() end
    for _, h in ipairs((ForeverQuantDB and ForeverQuantDB.holdings) or {}) do
        if h.name and ForeverQuantThin.GreenSuffix(h.item_id, h.suffix_id, h.name) and ForeverQuantThin.Arm(h.item_id, h.name) == "thin" then
            h.post, h.priced_at, h.thinAsk = nil, nil, nil
        end
    end
    ForeverQuantThin.Invalidate()
    if on then ForeverQuantThin.SyncSlots() end
    return c
end
function ForeverQuantThin.Reset()
    local c = ForeverQuantThin.Cfg()
    if c then c.states = {} end
    ForeverQuantThin.Invalidate()
    return c
end
function ForeverQuantThin.GreenSuffix(item_id, suffix_id, name, quality)
    if not item_id or not name or (tonumber(suffix_id) or 0) == 0 then return false end
    if quality == nil then quality = select(3, ItemInfo(item_id)) end
    return quality == nil or quality == 2
end
function ForeverQuantThin.Structural(h)
    if not (h and h.name and h.item_id) then return false end
    if h.lowByUI or h.fixed or h.manual or h.ctl or h.vendor or (h.fail or 0) >= 2 then return false end
    local suffix = h.suffix_id or 0
    if suffix == 0 then
        local kn = ForeverQuantTrade and ForeverQuantTrade.Known(h.item_id, h.name)
        suffix = kn and kn.suffix or 0
    end
    if not ForeverQuantThin.GreenSuffix(h.item_id, suffix, h.name, select(3, ItemInfo(h.item_id))) then return false end
    return ForeverQuantThin.Arm(h.item_id, h.name) == "thin"
end
function ForeverQuantThin.EligibleHolding(h)
    if not ForeverQuantThin.Structural(h) then return false end
    if ForeverQuantThin.ShadowFor(h.name) <= 0 then return false end -- 没有近期实卖证据的不占实验格，直接走原基线
    if h.thinSlot == nil and not h.thinOverflow then ForeverQuantThin.SyncSlots() end
    return h.thinSlot == true
end
function ForeverQuantThin.ET(now)
    return date("!*t", (now or time()) + ForeverQuantThin.ET_OFFSET * 3600)
end
function ForeverQuantThin.DayInfo(now)
    local t = ForeverQuantThin.ET(now)
    local weekend = (t.wday == 1 or t.wday == 7)
    local name = weekend and "weekend" or "weekday"
    local c = ForeverQuantThin.Cfg()
    local prof = (c and c[name]) or { start = 18, finish = 2 }
    local hour = t.hour + t.min / 60 + t.sec / 3600
    local start, finish = prof.start or 18, prof.finish or 2
    local harvest
    if finish <= start then harvest = (hour >= start or hour < finish) else harvest = (hour >= start and hour < finish) end
    return harvest, name, hour, t, prof
end
function ForeverQuantThin.SecondsToHarvest(now)
    local harvest, _, hour, _, prof = ForeverQuantThin.DayInfo(now)
    if harvest then return 0 end
    local start = prof.start or 18
    if hour <= start then return math.floor((start - hour) * 3600) end
    return math.floor((24 - hour + start) * 3600)
end
function ForeverQuantThin.Invalidate()
    ForeverQuantThin.openCache, ForeverQuantThin.openAt = nil, nil
    ForeverQuantThin.shadowCache, ForeverQuantThin.shadowAt = nil, nil
end
function ForeverQuantThin.OpenCounts()
    local now = time()
    if ForeverQuantThin.openCache and ForeverQuantThin.openAt == now then return ForeverQuantThin.openCache end
    local counts = {}
    local Lg = ForeverQuantLedger
    if Lg and Lg.Build then Lg.Build() end
    for _, r in ipairs((Lg and Lg.rows) or {}) do
        if r.name and r.status == "open" then counts[r.name] = (counts[r.name] or 0) + (r.qty or 1) end
    end
    ForeverQuantThin.openCache, ForeverQuantThin.openAt = counts, now
    return counts
end
function ForeverQuantThin.Inventory(name)
    local held = 0
    for _, h in ipairs((ForeverQuantDB and ForeverQuantDB.holdings) or {}) do
        if h.name == name then held = held + 1 end
    end
    local open = ForeverQuantThin.OpenCounts()[name] or 0
    return held, open
end
function ForeverQuantThin.State(name)
    local c = ForeverQuantThin.Cfg()
    local s = c.states[name]
    if not s then
        s = { level = 0, sales = 0, expiries = 0, listings = 0, byDay = { weekday = { sales = 0, expiries = 0, listings = 0 }, weekend = { sales = 0, expiries = 0, listings = 0 } } }
        c.states[name] = s
    end
    return s
end
-- 买入闸：实验组每个SKU只让总持仓/在挂最多到 target 件，防止收筹窗口里越买越多。
function ForeverQuantThin.BuyBlocked(op)
    if not ForeverQuantThin.Active() or not op or op.guard or op.manual or op.marked == "want" or op.ctlBuy then return false end
    if not ForeverQuantThin.GreenSuffix(op.item_id, op.suffix_id, op.name, select(3, ItemInfo(op.item_id))) then return false end
    if ForeverQuantThin.Arm(op.item_id, op.name) ~= "thin" then return false end
    if ForeverQuantThin.ShadowFor(op.name) <= 0 then return false end
    local held, open = ForeverQuantThin.Inventory(op.name)
    local c = ForeverQuantThin.Cfg()
    return held + open >= (c.target or 2) or ForeverQuantThin.SlotsUsed() >= (c.maxItems or 20)
end
-- 上架闸：返回 nil=不归薄盘管（走基线）；false=实验组当前不挂；true=实验组单挂高锚。
function ForeverQuantThin.Decide(h)
    if not ForeverQuantThin.Active() or not ForeverQuantThin.EligibleHolding(h) then return nil end
    local now = time()
    if ForeverQuantThin.DayInfo(now) then return false end
    local s = ForeverQuantThin.Cfg().states[h.name]
    local _, open = ForeverQuantThin.Inventory(h.name)
    if open > 0 then return false end
    if s and s.awaiting then s.awaiting = nil end      -- 离线卖掉/事件漏了：没有在挂就不能永远等它
    local dur = (ForeverQuantTrade.PostDur(h) == 1) and 7200 or 28800
    if ForeverQuantThin.SecondsToHarvest(now) <= dur then return false end
    return true
end
function ForeverQuantThin.Price(h)
    if ForeverQuantThin.Decide(h) ~= true then return false end
    local c = ForeverQuantThin.Cfg()
    local s = ForeverQuantThin.State(h.name)
    s.item_id, s.suffix_id = s.item_id or h.item_id, s.suffix_id or h.suffix_id
    if not s.base or s.base <= 0 then
        local base = ForeverQuantThin.ShadowFor(h.name)
        if base <= 0 then return false end
        s.base, s.baseAt, s.baseSrc = base, time(), "sold7d"
    end
    local level = math.max(c.minLevel or -2, math.min(c.maxLevel or 3, s.level or 0))
    local mult = 1 + (c.baseLift or 0.20) + (c.stepLift or 0.10) * level
    if mult < 0.9 then mult = 0.9 end
    local ask = math.floor(s.base * mult / 100) * 100
    if ask < 100 then ask = 100 end
    h.post, h.priced_at, h.thinAsk = ask, time(), ask
    s.lastAsk = ask
    return true
end
function ForeverQuantThin.OnLedger(kind, name, price)
    ForeverQuantThin.Invalidate()
    if not name or not ForeverQuantDB or not ForeverQuantDB.thin then return end
    local s = ForeverQuantDB.thin.states and ForeverQuantDB.thin.states[name]
    if not s then return end
    local _, day = ForeverQuantThin.DayInfo(time())
    local d = s.byDay and s.byDay[day]
    if kind == "POST" then
        if s.lastAsk and (price == nil or price == s.lastAsk) then
            s.awaiting, s.awaitingAt = true, time()
            s.listings = (s.listings or 0) + 1
            if d then d.listings = d.listings + 1 end
        end
    elseif kind == "SOLD" and s.awaiting then
        s.awaiting = nil
        s.sales = (s.sales or 0) + 1
        s.level = math.min((ForeverQuantThin.Cfg().maxLevel or 3), (s.level or 0) + 1)
        s.lastSoldAt = time()
        if d then d.sales = d.sales + 1 end
    elseif kind == "EXPIRED" and s.awaiting then
        s.awaiting = nil
        s.expiries = (s.expiries or 0) + 1
        s.level = math.max((ForeverQuantThin.Cfg().minLevel or -2), (s.level or 0) - 1)
        if d then d.expiries = d.expiries + 1 end
    elseif kind == "CANCEL" and s.awaiting then
        s.awaiting = nil
    end
    if (kind == "SOLD" or kind == "EXPIRED" or kind == "CANCEL") and ForeverQuantThin.Active() then pcall(ForeverQuantThin.SyncSlots) end
end
function ForeverQuantThin.HiddenCount()
    if not ForeverQuantThin.Active() then return 0 end
    local n = 0
    for _, h in ipairs((ForeverQuantDB and ForeverQuantDB.holdings) or {}) do
        if ForeverQuantThin.EligibleHolding(h) and ForeverQuantThin.Decide(h) == false then n = n + 1 end
    end
    return n
end
-- 实验仓里的货在收筹窗口（以及收盘前2小时的停挂期）就留在信箱，不取出来占背包；到出货窗口正常取。
-- 只认仍然占着实验格的货；已经退回正常生意的货和普通库存照旧自动取。货款永远优先取走，不受此限。
function ForeverQuantThin.HoldInMail(h)
    if not ForeverQuantThin.Active() or not h or not h.name then return false end
    if not ForeverQuantThin.EligibleHolding(h) then return false end
    local dur = (ForeverQuantTrade.PostDur(h) == 1) and 7200 or 28800
    if ForeverQuantThin.SecondsToHarvest(time()) > dur then return false end
    return not (ForeverQuantTrade.InBags and ForeverQuantTrade.InBags(h))
end
function ForeverQuantThin.HoldMailName(name)
    if not name or not ForeverQuantThin.Active() then return false end
    for _, h in ipairs((ForeverQuantDB and ForeverQuantDB.holdings) or {}) do
        if h.name == name and ForeverQuantThin.HoldInMail(h) then return true end
    end
    return false
end
function ForeverQuantThin.UntilRelease(now)
    local harvest, _, hour, _, prof = ForeverQuantThin.DayInfo(now)
    if not harvest then return 0 end
    local finish = prof.finish or 2
    if hour < finish then return math.floor((finish - hour) * 3600) end
    return math.floor((24 - hour + finish) * 3600)
end
-- 影子的唯一来源：最近 shadowDays 天自己正常卖出的记录（至少2笔，取最近5笔中位）。
-- h.target / h.anchor 是旧的挂价目标，不是成交；没有实卖证据时不能冒充影子价，更不能拿来开高锚。
function ForeverQuantThin.ShadowFor(name)
    local Lg = ForeverQuantLedger
    if not name or not (Lg and Lg.rows and ForeverQuantPricing) then return 0 end
    local c = ForeverQuantThin.Cfg()
    local now = time()
    if ForeverQuantThin.shadowAt ~= now then ForeverQuantThin.shadowCache, ForeverQuantThin.shadowAt = {}, now end
    local hit = ForeverQuantThin.shadowCache and ForeverQuantThin.shadowCache[name]
    if hit ~= nil then return hit end
    local since, ps = time() - (c.shadowDays or 7) * 86400, {}
    for _, r in ipairs(Lg.rows) do
        local bad = (r.posted or 0) >= ForeverQuantPricing.BAD_FROM and (r.posted or 0) <= ForeverQuantPricing.BAD_TO
        if r.name == name and r.status == "sold" and r.price and not r.fix and not bad
            and (r.sold or 0) >= since and (r.took or 0) < (r.dur or 8) * 3600 - 300 then
            ps[#ps + 1] = r.price
            if #ps >= 5 then break end
        end
    end
    local v = 0
    if #ps >= 2 then
        table.sort(ps)
        v = ps[math.ceil(#ps / 2)]
    end
    ForeverQuantThin.shadowCache[name] = v
    return v
end
-- 一格实验仓只放一件：比较"以近期真实卖出价（扣5%拍卖行手续费）卖掉的绝对净差"，不是百分比ROI。
-- 没成本/没近期实卖证据/预期净差<=0的，不配占限量的实验格。
function ForeverQuantThin.SlotScore(h)
    if not h or not ForeverQuantThin.Structural(h) then return nil end
    local cost, base = tonumber(h.cost) or 0, ForeverQuantThin.ShadowFor(h.name)
    if cost <= 0 or base <= 0 then return nil end
    return math.floor(base * (1 - AH_CUT)) - cost
end
function ForeverQuantThin.SlotsUsed()
    local n, c = 0, ForeverQuantThin.Cfg()
    for _, h in ipairs((ForeverQuantDB and ForeverQuantDB.holdings) or {}) do
        if h.thinSlot and ForeverQuantThin.Structural(h) and (tonumber(h.cost) or 0) > 0 and ForeverQuantThin.ShadowFor(h.name) > 0 then n = n + 1 end
    end
    for _, s in pairs(c.states or {}) do if s.awaiting then n = n + 1 end end
    return n
end
-- 容量有限时重新选货：先每个SKU取一件，按绝对净差从高到低；没填满再用第二件。
-- 在挂的 await 位先占格，剩下的格按同一规则重排；调仓/买到新品/卖出流拍后都重算。
function ForeverQuantThin.SyncSlots()
    local c = ForeverQuantThin.Cfg()
    if not c then return 0 end
    local hs, cands, nameUse, awaiting = (ForeverQuantDB and ForeverQuantDB.holdings) or {}, {}, {}, 0
    local maxN, per = c.maxItems or 20, c.target or 2
    for _, h in ipairs(hs) do
        h.thinSlot, h.thinOverflow = nil, nil
    end
    for name, s in pairs(c.states or {}) do
        if s.awaiting then awaiting, nameUse[name] = awaiting + 1, (nameUse[name] or 0) + 1 end
    end
    for _, h in ipairs(hs) do
        local score = ForeverQuantThin.SlotScore(h)
        if score and score > 0 then cands[#cands + 1] = { h = h, name = h.name, score = score, idx = #cands + 1 } end
    end
    table.sort(cands, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        if a.name ~= b.name then return a.name < b.name end
        return a.idx < b.idx
    end)
    local chosen, used = {}, awaiting
    for _, x in ipairs(cands) do                         -- 第一轮：每个SKU最多一件，优先总净差
        if used < maxN and (nameUse[x.name] or 0) == 0 then chosen[x], nameUse[x.name], used = true, 1, used + 1 end
    end
    for _, x in ipairs(cands) do                         -- 第二轮：有空位才给同SKU第二件
        if not chosen[x] and used < maxN and (nameUse[x.name] or 0) < per then
            chosen[x], nameUse[x.name], used = true, (nameUse[x.name] or 0) + 1, used + 1
        end
    end
    for _, x in ipairs(cands) do
        if chosen[x] then x.h.thinSlot, x.h.thinOverflow = true, nil
        else x.h.thinSlot, x.h.thinOverflow = nil, true end
    end
    for _, h in ipairs(hs) do
        if h.thinSlot == nil and h.thinOverflow == nil and ForeverQuantThin.Structural(h) and ForeverQuantThin.ShadowFor(h.name) > 0 then
            h.thinOverflow = true                           -- 证据有但净差<=0/缺成本：不占限量实验格，回正常生意
        end
    end
    return used
end
do
    local f = CreateFrame("Frame")
    f:RegisterEvent("PLAYER_LOGIN")
    f:SetScript("OnEvent", function() if ForeverQuantThin.Active() then pcall(ForeverQuantThin.SyncSlots) end end)
end
function ForeverQuantThin.Estimate(h)
    local c = ForeverQuantThin.Cfg()
    local s = c.states[h.name]
    local base = s and s.base
    if not base or base <= 0 then base = ForeverQuantThin.ShadowFor(h.name) end
    local level = math.max(c.minLevel or -2, math.min(c.maxLevel or 3, s and s.level or 0))
    local mult = 1 + (c.baseLift or 0.20) + (c.stepLift or 0.10) * level
    if mult < 0.9 then mult = 0.9 end
    local ask = base > 0 and math.max(100, math.floor(base * mult / 100) * 100) or 0
    return base, ask, level, mult
end
-- 薄盘实验页：只列实验组的持仓/阶梯状态；对照组不在本表里，以免把对照行为也当成实验行为。
function ForeverQuantThin.Rows()
    local c = ForeverQuantThin.Cfg()
    local out, groups = {}, {}
    local now = time()
    local harvest = ForeverQuantThin.DayInfo(now)
    local openMap = ForeverQuantThin.OpenCounts()
    for _, h in ipairs((ForeverQuantDB and ForeverQuantDB.holdings) or {}) do
        if ForeverQuantThin.EligibleHolding(h) then
            local g = groups[h.name]
            if not g then
                g = { name = h.name, item_id = h.item_id, suffix_id = h.suffix_id or 0, held = 0 }
                groups[h.name] = g
            end
            g.held, g.first = g.held + 1, g.first or h
            local sc = ForeverQuantThin.SlotScore(h) or 0
            if not g.score or sc > g.score then g.score = sc end
        end
    end
    for name, s in pairs(c.states or {}) do
        local g = groups[name]
        if not g and s.item_id and s.item_id ~= 0 then
            g = { name = name, item_id = s.item_id, suffix_id = s.suffix_id or 0, held = 0 }
            groups[name] = g
        end
        if g then g.state = s end
    end
    for name, g in pairs(groups) do
        local s = g.state or c.states[name]
        local held, opened = g.held or 0, openMap[name] or 0
        local base, ask, level, mult = ForeverQuantThin.Estimate({ name = name, item_id = g.item_id, suffix_id = g.suffix_id, target = g.first and g.first.target or 0 })
        local phase, rank, hint
        if s and s.awaiting then
            phase, rank, hint = "|cff40ff40高锚在挂|r", 1, "卖一件→提一档"        -- 唯一在挂的那件；不追最低价
        elseif held == 0 and opened == 0 then
            phase, rank, hint = "|cffaaaaaa已清空|r", 9, "本轮已卖完"
        elseif harvest then
            phase, rank = "|cffff8040空盘收筹|r", 4
            hint = string.format("%.1f小时后放货", ForeverQuantThin.UntilRelease(now) / 3600)
        elseif held > 0 and ForeverQuantThin.SecondsToHarvest(now) <= ((ForeverQuantTrade.PostDur(g.first or {}) == 1) and 7200 or 28800) then
            phase, rank, hint = "|cffffd040停挂等窗|r", 3, "快到收筹窗，不新挂"
        elseif opened > 0 then
            phase, rank, hint = "|cffffd040在挂|r", 2, "等外部成交"
        elseif held > 0 and base <= 0 then
            phase, rank, hint = "|cffaaaaaa无实卖·走基线|r", 2, "不冒充影子，不挂实验高锚"
        elseif held > 0 then
            phase, rank, hint = "|cff55ccff高锚待挂|r", 2, "下一件只露一件"
        else
            phase, rank, hint = "|cffaaaaaa待观察|r", 8, "等下一轮"
        end
        out[#out + 1] = {
            name = name, item_id = g.item_id, suffix_id = g.suffix_id or 0,
            phaseText = phase, rank = rank, hint = hint, held = held, open = opened,
            base = base, ask = ask, level = level, mult = mult, score = g.score or 0,
            sales = s and s.sales or 0, expiries = s and s.expiries or 0,
            note = string.format("薄盘实验组 SKU。影子底 %s；当前档位 %+d（%.2f倍），下口 %s；已成交 %d 次、流拍 %d 次；藏 %d 件、在挂 %d 件。",
                SilverText(base), level, mult, SilverText(ask), s and s.sales or 0, s and s.expiries or 0, held, opened),
        }
    end
    table.sort(out, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        if (a.score or 0) ~= (b.score or 0) then return (a.score or 0) > (b.score or 0) end
        return a.name < b.name
    end)
    if #out == 0 then out[1] = { placeholder = true, noteText = "薄盘实验暂无持仓或阶梯记录。" } end
    ForeverQuantThin.rows = out
    return out
end
function ForeverQuantThin.ShortStatus()
    local c = ForeverQuantThin.Cfg()
    if not c or not c.enabled then return "薄盘实验 v1：|cffaaaaaa关|r · 哈希分组保留，当前全部按原基线 · /fq thin on 开启" end
    local now = time()
    local harvest, day, hour, t = ForeverQuantThin.DayInfo(now)
    local nHeld, names, nState = 0, {}, 0
    for _, h in ipairs((ForeverQuantDB and ForeverQuantDB.holdings) or {}) do
        if ForeverQuantThin.EligibleHolding(h) then
            nHeld = nHeld + 1
            if not names[h.name] then names[h.name], nState = true, nState + 1 end
        end
    end
    local nLadder = 0
    for _ in pairs(c.states or {}) do nLadder = nLadder + 1 end
    local phase = harvest and string.format("|cffff8040空盘收筹|r（%.1f小时后放货）", ForeverQuantThin.UntilRelease(now) / 3600)
        or string.format("|cff40ff40薄锚出货|r（%.1f小时后收筹）", ForeverQuantThin.SecondsToHarvest(now) / 3600)
    return string.format("薄盘实验：|cff40ff40开|r · 哈希50%% · 美东%s %02d:%02d · %s · 仓%d件/%d种 · 阶梯%d种 · 单SKU%d/总格%d",
        day == "weekend" and "周末" or "周中", math.floor(hour), t.min, phase, nHeld, nState, nLadder, c.target or 2, c.maxItems or 20)
end
function ForeverQuantThin.TabText()
    return "薄盘实验·" .. (ForeverQuantThin.Active() and "开" or "关")
end
function ForeverQuantThin.Status()
    local c = ForeverQuantThin.Cfg()
    if not c then return "无角色数据" end
    local thinHeld, ctlHeld, states = 0, 0, 0
    for _, h in ipairs((ForeverQuantDB and ForeverQuantDB.holdings) or {}) do
        if c.enabled and ForeverQuantThin.EligibleHolding(h) then thinHeld = thinHeld + 1 end
    end
    for _, s in pairs(c.states or {}) do states = states + 1 end
    local now = time()
    local harvest, day, hour = ForeverQuantThin.DayInfo(now)
    local prof = c[day] or { start = 18, finish = 2 }
    return string.format("薄盘实验 v1：%s · 实验组哈希%d%%（同一item+全名固定）· 窗口 美东执行期=%s %02d时→%02d时 收筹/其余高锚 · 每SKU上限%d件/总格上限%d件 · 当前%s %.2f时，%s · 藏仓%d件/有状态SKU%d",
        c.enabled and "开" or "关", 50, day == "weekend" and "周末" or "周中", prof.start or 18, prof.finish or 2, c.target or 2, c.maxItems or 20,
        day == "weekend" and "周末" or "周中", hour, harvest and "空盘收筹中" or string.format("高锚出货期（距收筹还有%.1f小时）", ForeverQuantThin.SecondsToHarvest(now) / 3600), thinHeld, states)
end
local VIEWS = {
    gear = {
        list = function() return gear end,
        cols = {
            { "物品", 58, 200, function(op)
                local suffixed = (op.suffix_id or 0) ~= 0 and op.name ~= ""
                local tag = (op.isNew and "|cff40ff40新|r " or "") .. (op.strategy == "EFFECT" and "|cffff8000[特效]|r " or "")
                return tag .. ((suffixed and ("|cff1eff00[" .. op.name .. "]|r")) or ItemLink(op.item_id)
                    or (op.name ~= "" and op.name) or ("item:" .. op.item_id)) end },
            { "买价", 262, 64, function(op) return Silver(op.max_unit_price) end },
            { "目标卖价", 330, 70, function(op) return Silver(op.target_unit_price) end },
            { "净赚(估)", 404, 64, function(op) return Silver(op.expected_profit) end },
            { "差价", 472, 50, function(op)
                local g = Gap(op)
                -- 用装备品质的配色：灰 < 1.5 倍，白 < 2.5，绿 < 3，蓝 < 6，紫 < 10，橙 10 倍以上
                local c = (g >= 10 and "ff8000") or (g >= 6 and "a335ee") or (g >= GAP_BIG and "0070dd") or (g >= GAP_OK and "1eff00")
                    or (g >= 1.5 and "ffffff") or "9d9d9d"
                return "|cff" .. c .. string.format("%.1f倍|r", g) end },
            { "星级", 526, 50, function(op) return Stars(op.stars) end },
            { "建议", 580, 50, function(op)                 -- 这条挂单已经动过手的，写结果；否则写建议
                local T = ForeverQuantTrade
                if T and T.cur == op then return "|cffffd040买入中|r" end
                local o = T and T.outcome and op.key and T.outcome[op.key]
                if o == "yes" then return "|cff40ff40买到了|r" elseif o == "no" then return "|cffff6060没买到|r" end
                return VERDICT_TEXT[Verdict(op)] end },
            { "理由", 634, 230, function(op) return op.reason or "" end },
        },
    },
    watch = {
        list = function() return watches end,
        cols = {
            { "常分解的物品", 12, 190, function(w) return ItemLink(w.item_id) or w.name end },
            { "现在最低价", 206, 90, function(w) return Money(w.min_price) end },
            { "在售", 300, 50, function(w) return w.quantity end },
            { "分解期望到手", 354, 100, function(w) return Money(w.ev) end },
            { "按现价每件赚", 458, 100, function(w) return Money(w.profit_min) end },
            { "止买线", 562, 100, function(w) return Money(w.max_buy) end },
            { "结论", 666, 130, function(w) return (VERDICT_COLOR[w.verdict] or "") .. w.verdict .. "|r" end },
        },
    },
    de = {
        list = function() return deList end,
        cols = {
            { "物品（买最便宜的后缀即可）", 12, 220, function(o) return "|cff1eff00[" .. o.name .. "]|r" end },
            { "类型", 236, 40, function(o) return o.kind end },
            { "等级", 280, 36, function(o) return o.level end },
            { "现在最低价", 320, 84, function(o) return Silver(o.price) end },
            { "分解期望到手", 408, 96, function(o) return Silver(o.net) end },
            { "按现价每件赚", 508, 96, function(o) return Silver(o.profit) end },
            { "止买线", 608, 80, function(o) return Silver(math.floor(o.net / 1.15)) end },
            { "在售", 692, 40, function(o) return o.quantity end },
            { "能否分解", 736, 60, function(o) return o.verified and "|cff40ff40已实测|r" or "|cffffd040先试一件|r" end },
        },
    },
    ledger = {
        list = function() return ledgerRows end,
        cols = {
            -- 蓝色武器的买卖单独标出来：名字用蓝装的颜色，前面带个记号
            { "物品", 12, 230, function(r)
                if ForeverQuantLedger.IsBlue(r.name) then return "|cff0070dd◆ " .. (r.name or "?") .. "|r" end
                return r.name end },
            { "买入", 246, 70, function(r) return r.cost and Silver(r.cost) or "|cff808080?|r" end },
            { "卖出价", 320, 70, function(r) return r.price and Silver(r.price) or "-" end },
            { "净赚", 394, 80, function(r)
                if r.status ~= "sold" and r.status ~= "vendor" then return "-" end
                if not r.cost then return "|cff808080缺买入价|r" end
                return (r.net >= 0 and "|cff40ff40+|r" or "") .. Silver(r.net) end },
            { "多久卖掉", 478, 90, function(r) return r.status == "sold" and Dur(r.took) or (r.status == "open" and ("已挂 " .. Dur(time() - r.posted)) or "-") end },
            { "卖出时间", 572, 110, function(r) return r.sold and date("%m-%d %H:%M", r.sold) or "-" end },
            { "状态", 686, 180, function(r)
                if r.status == "sold" then
                    return ForeverQuantLedger.IsBlue(r.name) and "|cff0070dd◆ 蓝武|r |cff40ff40已卖出|r" or "|cff40ff40已卖出|r"
                end
                if r.status == "open" then return "|cffffd040在售|r" end
                if r.status == "expired" then return "|cffff6060流拍|r" end
                if r.status == "unknown" then return "|cffffa040去向不明（等取信判明）|r" end
                if r.status == "cancelled" then return "|cffaaaaaa已撤单|r" end
                if r.status == "used" then return "|cffaaaaaa自用（不卖了）|r" end
                if r.status == "restocked" then return "|cffaaaaaa自用后又拿出来卖|r" end
                if r.status == "vendor" then return "|cffaaaaaa卖店|r" end
                for _, h in ipairs((ForeverQuantDB and ForeverQuantDB.holdings) or {}) do
                    if h.name == r.name then
                        if h.vendor then return "|cffff8040该卖店了（挂不动）|r" end
                        local re = (h.relist or 0) > 0 and string.format("，已挂 %d 小时", h.relist * 8 + 0.5) or ""
                        return string.format("|cffffd040待上架%s%s|r", h.post and (" " .. SilverText(h.post)) or "", re)
                    end
                end
                return "|cffaaaaaa只买未挂|r" end },
        },
    },
    -- 滞销降价：反复卖不出去的装备，人工一口价。行的内容由 ForeverQuantClearance.Build 生成。
    clearance = {
        list = function() return ForeverQuantClearance.rows or {} end,
        cols = {
            { "物品", 12, 180, function(r) if r.note then return r.noteText end return r.name or ("物品 " .. (r.item_id or 0)) end },
            { "状态", 196, 112, function(r) return r.note and "" or (r.stateText or "") end },
            { "成本", 310, 68, function(r) return (not r.note and r.cost > 0) and Money(r.cost) or "-" end },
            { "现挂/目标", 382, 96, function(r)
                if r.note then return "" end
                return r.current > 0 and Money(r.current) or (r.target > 0 and Money(r.target) or "-") end },
            { "7天流拍/售", 480, 96, function(r) return r.note and "" or string.format("%d / %d", r.fails or 0, r.sold7 or 0) end },
            { "手动价", 582, 96, function(r) return (not r.note and r.manual) and Money(r.manual) or (r.note and "" or "自动") end },
            { "提示", 680, 120, function(r) return r.note and "" or (r.hint or "") end },
        },
    },
    -- 薄盘实验：只列稳定哈希分到实验组的绿装后缀SKU；当前阶段、仓位、影子价、倍率与阶梯一目了然。
    thin = {
        list = function() return ForeverQuantThin.rows or {} end,
        cols = {
            { "物品（实验组）", 12, 186, function(r)
                if r.placeholder then return r.noteText end
                return "|cff1eff00[" .. (r.name or "?") .. "]|r"
            end },
            { "阶段", 202, 90, function(r) return r.placeholder and "" or (r.phaseText or "") end },
            { "藏/挂", 296, 60, function(r)
                if r.placeholder then return "" end
                return string.format("%d/%d", r.held or 0, r.open or 0)
            end },
            { "影子底", 360, 76, function(r) return (not r.placeholder and (r.base or 0) > 0) and Silver(r.base) or (r.placeholder and "" or "-") end },
            { "倍率", 440, 56, function(r) return r.placeholder and "" or string.format("%.2f倍", r.mult or 0) end },
            { "下一口/锚", 500, 80, function(r) return (not r.placeholder and (r.ask or 0) > 0) and Silver(r.ask) or (r.placeholder and "" or "-") end },
            { "本梯售/流", 584, 64, function(r) return r.placeholder and "" or string.format("%d / %d", r.sales or 0, r.expiries or 0) end },
            { "提示", 652, 136, function(r) return r.placeholder and "" or (r.hint or "") end },
        },
    },
    -- 蓝色武器：一共就一百来把，一把一把看它自己的价格（进货线 / 平时最低 / 高位 / 走货速度），不看后缀
    blue = {
        list = function() return data.blueList or data.blueRows or {} end,       -- 表还在建，这里引用不到 VIEWS 自己，所以行存在 data 上
        cols = {
            -- 这张表分三段：我持有的（在挂 / 待挂）、扫到的低价货、其余盯着的。段标题是一行只有第一格有字的行（r.head）。
            { "物品", 58, 176, function(r)
                if r.head then return r.head end
                return ItemLink(r.item_id) or ("|cff0070dd[" .. r.name .. "]|r") end },
            { "档", 238, 24, function(r)
                if r.head then return "" end
                return r.tier and (({ A = "|cffffd700", B = "|cffffffff", C = "|cffaaaaaa" })[r.tier] .. r.tier .. "|r") or "|cff555555-|r" end },
            { "买价/成本", 266, 82, function(r)
                if r.head then return "" end
                if r.heldRow then return r.now > 0 and (Silver(r.now) .. " |cff808080成本|r") or "|cff808080?|r" end
                if r.bop then return "|cffff8040不可交易|r" end
                if r.guide and not r.market then return "|cff808080没行情|r" end
                return r.now > 0 and (Silver(r.now) .. ((r.nowQty or 0) > 0 and (" |cff808080×" .. r.nowQty .. "|r") or "")) or "|cff808080没货|r" end },
            { "卖价", 352, 64, function(r)
                if r.head then return "" end
                return (r.heldRow or r.now > 0) and (r.tgt or 0) > 0 and Silver(r.tgt) or "-" end },
            { "净赚", 420, 58, function(r)
                if r.head then return "" end
                return ((r.heldRow or r.now > 0) and (r.net or 0) > 0) and Silver(r.net) or "-" end },
            { "差价", 482, 44, function(r)
                if r.head or (r.now or 0) <= 0 or (r.gap or 0) <= 0 then return r.head and "" or "-" end
                local g = r.gap
                local c = (g >= 3 and "a335ee") or (g >= 2 and "0070dd") or (g >= 1.6 and "1eff00") or (g >= 1.2 and "ffffff") or "9d9d9d"
                return "|cff" .. c .. string.format("%.1f倍|r", g) end },
            { "指数", 530, 50, function(r)
                if r.head then return "" end
                return r.need and Stars(r.need) or "|cff555555?|r" end },
            { "建议/状态", 584, 60, function(r) return r.head and "" or r.vtext end },
            { "理由", 648, 228, function(r) return r.head and (r.headNote or "") or (r.whyLine or "") end },
        },
    },
    biz = {
        list = function() return bizRows end,
        cols = {
            { "项目", 12, 250, function(r) return r.label end },
            { "今天", 270, 110, function(r) return r.a end },
            { "累计 / 现在", 386, 110, function(r) return r.b end },
            { "说明", 502, 360, function(r) return r.note end },
        },
    },
    tod = {                                        -- 大宗套利（页签的内部名字沿用 tod）
        list = function() return todRows end,      -- 后面换成 VIEWS.tod.Rows（这里还引用不到 VIEWS）
        cols = {},                                 -- 列在后面填（要用到 VIEWS.tod 里的函数，这里还引用不到）
    },
    fish = {
        list = function() return fishRows end,
        cols = {
            { "这片水域钓到的 / 地点", 12, 300, function(r)
                if r.kind == "fish" then return ItemLink(r.item_id) or ("物品 " .. r.item_id) end
                if r.kind == "spot" then return (r.here and "|cff40ff40▶ |r" or "   ") .. r.key end
                return "|cffaaaaaa" .. r.text .. "|r" end },
            { "条数", 316, 60, function(r) return r.kind == "fish" and r.n or (r.kind == "spot" and r.sp.total or "") end },
            { "占比 / 每小时", 380, 100, function(r)
                if r.kind == "fish" then return string.format("%.0f%%", r.share * 100) end
                if r.kind == "spot" then return r.perHour and string.format("%.0f 条/时", r.perHour) or "时间太短" end
                return "" end },
            { "单价(到手)", 484, 100, function(r)
                if r.kind == "fish" then return Money(r.unit) .. (r.src ~= "拍卖行" and (" |cff808080" .. r.src .. "|r") or "") end
                if r.kind == "spot" then return Money(r.sp.total > 0 and r.value / r.sp.total or 0) .. " |cff808080/条|r" end
                return "" end },
            { "每竿贡献 / 每小时收益", 600, 180, function(r)
                if r.kind == "fish" then return Money(r.each) end
                if r.kind == "spot" then return r.valuePerHour and (Silver(r.valuePerHour) .. " |cff808080/小时|r") or "-" end
                return "" end },
        },
    },
    recipe = {
        list = function() return recipes end,
        cols = {
            { "配方", 12, 190, function(r) return ItemLink(r.item_id) or r.name end },
            { "专业", 206, 62, function(r)       -- 专业 + 要的专业等级；橙色 = 火的，紫色 = 高级的
                local t = (r.profession or "") .. ((r.skill or 0) > 0 and r.skill or "")
                return (r.kind == "hot" and ("|cffff8040" .. t .. "|r")) or (r.kind == "high" and ("|cffa335ee" .. t .. "|r")) or t
            end },
            -- 只看掉落的配方（商人买得到的不跟了）：在拍卖行低买高卖。平时卖 = 一周每小时最低价的中位，进货线 = 下四分位
            { "现在最低", 270, 84, function(r) return r.min_price > 0 and Money(r.min_price) or "|cff808080无货|r" end },
            { "进货线", 358, 84, function(r)             -- 你定了收购价的显示收购价（见 Trade.SetBid）
                local b = ForeverQuantDB and ForeverQuantDB.recipeBid and ForeverQuantDB.recipeBid[r.item_id]
                return b and ("|cffffd040收 " .. SilverText(b.price) .. (b.n > 1 and (" ×" .. b.n) or "") .. "|r") or Money(r.low or 0)
            end },
            { "平时卖", 446, 84, function(r) return Money(r.typ or 0) end },
            { "现在买净赚", 534, 84, function(r) return r.min_price > 0 and Money(r.net) or "-" end },
            { "在售", 622, 40, function(r) return r.quantity end },
            { "日销", 666, 50, function(r) return r.sold_per_day >= 0 and string.format("%.1f", r.sold_per_day) or "?" end },
            { "结论", 720, 90, function(r) return r.vtext or "" end },
        },
    },
}

--------------------------------------------------------------------------------
-- 钓鱼记录：边钓边记"在哪片水域钓到了什么"，配上拍卖行价格估收益。
-- 游戏里查不到某片水域的掉落表，所以用实际钓到的来统计；钓过的地方越多，对比越有意义。
--------------------------------------------------------------------------------
local livePrices = {}            -- 最近一次全量扫描读到的最低价：物品ID -> 铜

local function SpotHere()
    local zone, sub = GetRealZoneText() or "?", GetSubZoneText() or ""
    return zone .. (sub ~= "" and (" · " .. sub) or ""), zone, sub
end

local function PlayerXY()
    local m = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    local pos = m and C_Map.GetPlayerMapPosition(m, "player")
    if pos then local x, y = pos:GetXY(); return x * 100, y * 100 end
end

-- 一件东西卖掉能到手多少：拍卖行按最低价再让 3%、扣抽成；和卖店价取高的。返回 (铜, 来源)
local function NetValue(id)
    local ah = livePrices[id] or (data.prices and data.prices[id])
    local _, _, _, _, _, _, _, _, _, _, vendor = ItemInfo(id)
    local net = ah and math.floor(math.floor(ah * 0.97) * (1 - AH_CUT)) or 0
    if (vendor or 0) > net then return vendor, "卖店" end
    return net, ah and "拍卖行" or "无价格"
end

local function SpotStats(sp)
    local value = 0
    for id, n in pairs(sp.catches) do value = value + n * NetValue(id) end
    local hours = (sp.seconds or 0) / 3600
    return value, hours > 0.02 and sp.total / hours or nil, hours > 0.02 and value / hours or nil
end

local function BuildFishRows()
    local db = ForeverQuantDB and ForeverQuantDB.fish
    local out = {}
    local key = SpotHere()
    local here = db and db.spots[key]
    if here and here.total > 0 then
        local items = {}
        for id, n in pairs(here.catches) do
            local v, src = NetValue(id)
            items[#items + 1] = { kind = "fish", item_id = id, n = n, share = n / here.total, unit = v, src = src, contrib = n * v }
        end
        table.sort(items, function(a, b) return a.contrib > b.contrib end)
        local value = SpotStats(here)
        for _, it in ipairs(items) do
            it.each = value > 0 and it.contrib / here.total or 0        -- 平均到每一竿上，这种东西贡献多少
            out[#out + 1] = it
        end
    else
        out[#out + 1] = { kind = "note", text = "还没在这里钓过，钓了就有记录" }
    end
    if db then
        local spots = {}
        for k, sp in pairs(db.spots) do
            if sp.total >= 5 then
                local value, perHour, valuePerHour = SpotStats(sp)
                spots[#spots + 1] = { kind = "spot", key = k, sp = sp, value = value, perHour = perHour, valuePerHour = valuePerHour, here = (k == key) }
            end
        end
        if #spots > 0 then
            table.sort(spots, function(a, b) return (a.valuePerHour or 0) > (b.valuePerHour or 0) end)
            out[#out + 1] = { kind = "note", text = "—— 钓过的地点对比（至少 5 条才列出；按每小时收益排序）——" }
            for _, r in ipairs(spots) do out[#out + 1] = r end
        end
    end
    fishRows = out
    return out
end

local frame = CreateFrame("Frame", "ForeverQuantFrame", UIParent, "BackdropTemplate")
frame:SetSize(WIDTH, 168 + ROWS * ROW_H)
frame:SetPoint("CENTER")
frame:SetBackdrop({ bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 14,
    insets = { left = 3, right = 3, top = 3, bottom = 3 } })
frame:SetBackdropColor(0, 0, 0, 0.9)
frame:SetMovable(true); frame:EnableMouse(true); frame:RegisterForDrag("LeftButton")
frame:SetScript("OnDragStart", frame.StartMoving)
frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
frame:SetFrameStrata("HIGH")
frame:Hide()
-- 窗口可以拖右下角改大小：往下拉多显示几行，往右拉把最后一列（理由）拉宽。大小记在存盘里。
frame.curW = WIDTH
function frame.ApplySize(save)
    local w, h = frame:GetWidth(), frame:GetHeight()
    if type(w) ~= "number" or type(h) ~= "number" then return end
    ROWS = math.max(8, math.min(40, math.floor((h - 168) / ROW_H + 0.5)))
    frame.curW = math.max(WIDTH, math.min(1600, math.floor(w + 0.5)))
    if save then
        frame:SetSize(frame.curW, 168 + ROWS * ROW_H)        -- 高度吸到整行
        if ForeverQuantDB then ForeverQuantDB.win = { w = frame.curW, rows = ROWS } end
    end
end
frame:SetResizable(true)
if frame.SetResizeBounds then frame:SetResizeBounds(WIDTH, 168 + 8 * ROW_H, 1600, 168 + 40 * ROW_H)
elseif frame.SetMinResize then frame:SetMinResize(WIDTH, 168 + 8 * ROW_H); frame:SetMaxResize(1600, 168 + 40 * ROW_H) end
frame.grip = CreateFrame("Button", nil, frame)
frame.grip:SetSize(16, 16); frame.grip:SetPoint("BOTTOMRIGHT", -2, 2)
frame.grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
frame.grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
frame.grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
frame.grip:SetFrameLevel((tonumber(frame:GetFrameLevel()) or 1) + 10)
frame.grip:SetScript("OnMouseDown", function() frame.sizing = true; frame:StartSizing("BOTTOMRIGHT") end)
frame.grip:SetScript("OnMouseUp", function()
    frame:StopMovingOrSizing()
    frame.sizing = nil
    frame.ApplySize(true)
    if frame.Relayout then frame.Relayout() end
end)
frame.grip:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOPLEFT"); GameTooltip:AddLine("拖动改窗口大小", 1, 1, 1); GameTooltip:Show()
end)
frame.grip:SetScript("OnLeave", function() GameTooltip:Hide() end)
frame:SetScript("OnSizeChanged", function()
    if frame.sizing then frame.ApplySize(false); if frame.Relayout then frame.Relayout() end end      -- 拖的时候跟着变
end)
tinsert(UISpecialFrames, "ForeverQuantFrame")   -- Esc 关闭

local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
title:SetPoint("TOPLEFT", 12, -12)
local sub = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
sub:SetPoint("TOPLEFT", 12, -100)
local foot = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
foot:SetPoint("BOTTOMLEFT", 12, 10)
foot:SetWidth(WIDTH - 420); foot:SetJustifyH("LEFT"); foot:SetWordWrap(false)
local credit = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")      -- 行情源要求的署名，留在左下角
credit:SetPoint("BOTTOMLEFT", 12, 12)
-- 只在确实用了 AHledger 数据的页上署名，并写明用的是哪一部分；绿装和买卖记录的数字全是游戏里自己扫的、自己记的，不署
local CREDIT = {
    tod = "历史价格来自 AHledger（ahledger.com），加上游戏内每半小时自己扫的",
    recipe = "日销量来自 AHledger；价格是游戏内扫描的",
    watch = "材料日销量来自 AHledger；价格是游戏内扫描的（没扫过时用 AHledger 的）",
    de = "没做过游戏内全量扫描时，材料价格来自 AHledger",
    fish = "游戏内没扫到价格的物品，用 AHledger 的最低价",
}
local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
close:SetPoint("TOPRIGHT", 0, 0)

local Refresh
local ROW1, ROW2 = -38, -68      -- 第一行：做哪件事（场景）；第二行：这件事里看哪张表 + 这张表自己的操作
-- 界面上三种东西，样子和位置各不相同：
--   页签（去哪看）：左上两行，只有文字，选中的发亮带下划线       -> MakeTab
--   操作（做一次）：右上，红色按钮                               -> MakeButton
--   开关（一直开着/关着）：右下，一个小方框打勾                  -> StyleToggle
local function MakeTab(text, x, w, onClick, y, big)
    local b = CreateFrame("Button", nil, frame)
    b:SetSize(w, 22); b:SetPoint("TOPLEFT", x, y or ROW2)
    b:SetNormalFontObject(big and "GameFontNormalLarge" or "GameFontNormal")            -- 没选中：金色
    b:SetHighlightFontObject(big and "GameFontHighlightLarge" or "GameFontHighlight")   -- 鼠标移上去：白色
    b:SetDisabledFontObject(big and "GameFontHighlightLarge" or "GameFontHighlight")    -- 选中（当前页，不能再点）：白色 + 下划线
    b:SetText(text)
    b.line = b:CreateTexture(nil, "ARTWORK")
    b.line:SetColorTexture(1, 0.82, 0, 0.9)
    b.line:SetPoint("BOTTOMLEFT", 6, 0); b.line:SetPoint("BOTTOMRIGHT", -6, 0); b.line:SetHeight(big and 2 or 1)
    b.line:Hide()
    local setEnabled = b.SetEnabled
    b.SetEnabled = function(self, on)
        setEnabled(self, on)
        if on then self.line:Hide() else self.line:Show() end
    end
    b:SetScript("OnClick", onClick)
    return b
end
local function StyleToggle(b)       -- 把一个按钮做成"方框 + 文字"的开关；用 b:Set(开没开, 文字) 更新
    b.box = b:CreateTexture(nil, "ARTWORK")
    b.box:SetTexture("Interface\\Buttons\\UI-CheckBox-Up")
    b.box:SetSize(20, 20); b.box:SetPoint("LEFT", 0, 0)
    b.check = b:CreateTexture(nil, "OVERLAY")
    b.check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
    b.check:SetSize(20, 20); b.check:SetPoint("LEFT", 0, 0)
    b.label = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.label:SetPoint("LEFT", 22, 0); b.label:SetPoint("RIGHT", 0, 0); b.label:SetJustifyH("LEFT"); b.label:SetWordWrap(false)
    b.Set = function(self, on, text)
        if on then self.check:Show() else self.check:Hide() end
        self.label:SetText((on and "|cff40ff40" or "|cffaaaaaa") .. text .. "|r")
    end
    return b
end
local function MakeButton(text, x, w, onClick, y)
    local b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    b:SetSize(w, 22); b:SetPoint("TOPLEFT", x, y or ROW2); b:SetText(text)
    b:SetScript("OnClick", onClick)
    return b
end
-- 三个场景：钓鱼 / 分解（套利名单 + 监控）/ 交易（绿装 + 配方）。场景里再分小页签。
-- 大宗套利页：结论是电脑端波动模型算的（半小时一次，重载界面时读进来）；"刚扫到"是游戏里自己半小时扫一次的现价。
-- 只给建议，不自动买卖。点一行去拍卖行搜这件。
function VIEWS.tod.Plain(c)                        -- 不带颜色、保留铜的价钱：大宗货几银一件，舍掉铜就看不出差别
    c = math.floor(c or 0)
    local g, sv, k = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
    if g > 0 then return string.format("%dg%ds", g, sv) end
    if sv > 0 then return k > 0 and string.format("%ds%dc", sv, k) or (sv .. "s") end
    return k .. "c"
end
function VIEWS.tod.Tip(r)                          -- 鼠标停在一行上：把这件货的依据摆出来
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(string.format("平时 %s，一天里 %d点前后最便宜、%d点前后最贵，扣抽成后高低差 %+.0f%%",
        VIEWS.tod.Plain(r.level), r.low_hour, r.high_hour, r.net_amp * 100), 1, 1, 1, true)
    local c = VIEWS.tod.Calc(r)
    GameTooltip:AddLine(string.format("未来一天预计：最低 %d点前后 %s，最高 %d点前后 %s%s", c.buy_hour, VIEWS.tod.Plain(c.buy_price),
        c.sell_hour, VIEWS.tod.Plain(c.sell_price), c.live and "（按刚扫到的价当场算的）" or "（电脑端上次算的）"), 1, 1, 1, true)
    local w = VIEWS.tod.Live(r)
    if w then
        GameTooltip:AddLine(string.format("游戏里 %s扫到：最低 %s%s%s，共挂 %d 件", Age(w.t), VIEWS.tod.Plain(w.min),
            w.q0 and ("（这一档 " .. w.q0 .. " 件）") or "", w.d20 and ("，买 20 件均价 " .. VIEWS.tod.Plain(w.d20)) or "", w.qty or 0), 0.4, 1, 0.4, true)
    end
    GameTooltip:AddLine(r.bt_n > 0 and string.format("这件货过去一周按这套规则会买 %d 次，%d 次赚，平均 %+.0f%%（按最低价成交算，偏乐观）",
        r.bt_n, r.bt_win, r.bt_mean * 100) or "这件货过去一周没出过买入信号，没有回测可看", 0.7, 0.7, 0.7, true)
    GameTooltip:AddLine("上面几行是电脑端波动模型的看法，只供参考。点这一行展开各段，点某一段收货。", 0.7, 0.7, 0.7, true)
end
function VIEWS.tod.Live(r)                         -- 两小时内游戏里扫到的这件货的价；没有返回 nil
    local w = ForeverQuantDB and ForeverQuantDB.waveLast and ForeverQuantDB.waveLast[r.item_id]
    if w and time() - (w.t or 0) < 7200 then return w end
end
-- 用电脑端给的模型参数（平时价、每个钟点的正常高低、波动大小）加上游戏里刚扫到的价，当场重算这件货的偏离和建议。
-- 算法和电脑端 quant/wave.py 的 signal 一样。没有新扫的价、或者文件里没带参数（旧文件），就原样用电脑端的结论。
function VIEWS.tod.Calc(r)
    local w = VIEWS.tod.Live(r)
    if not (w and r.season and #r.season == 24 and (r.sigma or 0) > 0 and (r.level or 0) > 0 and (w.min or 0) > 0) then
        return { z = r.z, verdict = r.verdict, sell_hour = r.sell_hour, sell_price = r.sell_price, buy_hour = r.buy_hour,
                 buy_price = r.buy_price, now = r.price, stale = r.stale }
    end
    local c = r.calc
    if c and c.t == w.t and c.min == w.min and c.d20 == w.d20 then return c end
    local cut, h = data.ah_cut or 0.05, tonumber(date("%H", w.t))
    local here = r.season[h + 1]
    local resid = math.log(w.min / r.level) - here
    c = { t = w.t, min = w.min, d20 = w.d20, live = true, z = resid / r.sigma, now = w.d20 or w.min }   -- 有挂单明细就按"买 20 件的均价"算收益
    local hi, lo, smin, smax = 0, math.huge, math.huge, -math.huge
    for k = 1, 24 do
        local hk = (h + k) % 24
        local f = r.level * math.exp(r.season[hk + 1] + (r.phi or 0) ^ k * resid)
        if f > hi then hi, c.sell_hour, c.sell_price = f, hk, f end
        if f < lo then lo, c.buy_hour, c.buy_price = f, hk, f end
        smin, smax = math.min(smin, r.season[k]), math.max(smax, r.season[k])
    end
    local edge = hi * (1 - cut) / c.now - 1
    if edge >= 0.08 and (c.z <= -1 or ((r.days or 0) >= 14 and here <= smin * 0.6)) then
        c.verdict = (r.trend or 0) < -0.10 and "跌势" or "买"
    elseif w.min >= hi * 0.97 and (c.z >= 0.5 or here >= smax * 0.6) then
        c.verdict = "卖点"
    else
        c.verdict = "等"
    end
    r.calc = c
    return c
end
function VIEWS.tod.State(r)                        -- 这一行现在的状态
    local c = VIEWS.tod.Calc(r)
    if c.stale then return "old", c.now, c end
    return (c.verdict == "买" and "buy") or (c.verdict == "卖点" and "sell") or (c.verdict == "跌势" and "fall") or "wait", c.now, c
end
function VIEWS.tod.Verdict(r)
    local st = VIEWS.tod.State(r)
    return ({ buy = "|cff40ff40买|r", sell = "|cffffd200卖点|r", fall = "|cffff4040在跌|r", wait = "|cffaaaaaa等|r", old = "|cff808080旧|r" })[st]
end
function VIEWS.tod.Action(r)
    local st, now, c = VIEWS.tod.State(r)
    if st == "old" then return "|cff808080行情超过 3 小时没更新，点「扫描存盘」|r" end
    if st == "buy" then
        local net = c.sell_price * (1 - (data.ah_cut or 0.05)) / now - 1
        local w = VIEWS.tod.Live(r)
        return string.format("%s 以下买%s，%d点前后挂 %s（+%.0f%%）", VIEWS.tod.Plain(now * 1.03),
            (w and w.q0 and w.q0 < 20) and ("，最低档才 " .. w.q0 .. " 件") or "", c.sell_hour, VIEWS.tod.Plain(c.sell_price), net * 100)
    end
    if st == "sell" then return string.format("手里有就现在挂；想进等 %d点前后（约 %s）", c.buy_hour, VIEWS.tod.Plain(c.buy_price)) end
    if st == "fall" then return string.format("三天跌了 %.0f%%，别接；手里有的尽快出", -r.trend * 100) end
    if r.verdict == "买" and c.live then return "便宜的那几件没了，现价不够赚，别追" end
    if r.net_amp >= 0.08 then return string.format("等 %d点前后（约 %s）再看", c.buy_hour, VIEWS.tod.Plain(c.buy_price)) end
    return "一天里高低差不够抽成，不做"
end
-- 这一页的行（玩家 2026-11-17 定的样子）：每种货一行——估计当下价值、现在的挂单分成几段各多少钱多少件；
-- 点货名那一行展开，下面一段一行，写着"从最便宜的收到这一段为止"要多少件、多少钱、均价是估值的几成、按估值卖能赚多少；
-- 点某一段那一行 = 收到这一段为止（先弹确认框）。电脑端模型的平时价、走势、钟点规律挪到鼠标提示里。
-- 估值、分段、收货都在 Scan.lua 的 GOODS 段（G.Value / G.Segments / G.Take）。
function VIEWS.tod.Rows()
    local G, DB = ForeverQuantGoods, ForeverQuantDB
    local T = VIEWS.tod
    local held, sig = {}, 0                           -- 手里有的大宗货（大宗模块名单上的批次）：排在最上面，名字前标出件数
    for _, lot in ipairs((DB and DB.goods and DB.goods.lots) or {}) do
        held[lot.id] = (held[lot.id] or 0) + (lot.qty or 0)
        sig = sig + lot.id + (lot.qty or 0)
    end
    local at = (DB and DB.waveAt or 0) .. "|" .. (T.ver or 0) .. "|" .. sig
    if T.cache and T.cacheAt == at then return T.cache end
    T.open, T.keep = T.open or {}, T.keep or {}
    local model, items = {}, {}
    for _, r in ipairs(todRows) do model[r.item_id] = r end
    local seen = {}
    local function add(id)
        if seen[id] then return end
        seen[id] = true
        local w = DB and DB.waveLast and DB.waveLast[id]
        local m = model[id]
        if not (w and time() - (w.t or 0) < 7200) and not m and not held[id] then return end
        if not held[id] and G and G.IsMat and not G.IsMat(id) then return end        -- 2026-12-01 起这一页只列「高级材料」名单上的和手里压着的
        local live = w and time() - (w.t or 0) < 7200 and w or nil
        local r = T.keep[id] or { item_id = id }
        T.keep[id] = r
        r.m, r.w, r.name = m, live, (m and m.name) or ("物品" .. id)
        r.held = held[id]
        if r.held then
            local nm                                  -- 批次上记的是游戏里的中文名，优先用它；行情站给的常是英文名
            for _, lot in ipairs(DB.goods.lots) do if lot.id == id and lot.name then nm = nm or lot.name end end
            nm = nm or (m and m.name)
            r.name = "|cffffd040[持" .. r.held .. "]|r " .. (nm or ("物品" .. id))
        end
        r.value, r.valueSrc = nil, nil
        r.falling = nil
        if G then r.value, r.valueSrc, r.falling = G.Value(id) end
        r.segs = (G and live and live.tiers) and G.Segments(live.tiers) or {}
        r.low = r.segs[1] and r.segs[1].lo or (live and live.min) or (m and m.price) or 0
        r.ratio = (r.value and r.value > 0 and r.low > 0) and r.low / r.value or 9
        if r.falling and r.ratio < 9 then r.ratio = r.ratio + 2 end       -- 在跌的货再便宜也排到后面：那不是机会
        items[#items + 1] = r
    end
    for id in pairs(held) do add(id) end
    for id in pairs(DB and DB.waveLast or {}) do add(id) end           -- 扫到的每一种都列出来，都能点
    for _, r in ipairs(todRows) do add(r.item_id) end
    table.sort(items, function(a, b)                 -- 手里有的排最前；其余现价比估值便宜得多的排前面；估不出价值的排最后
        if (a.held ~= nil) ~= (b.held ~= nil) then return a.held ~= nil end
        if a.ratio ~= b.ratio then return a.ratio < b.ratio end
        return a.item_id < b.item_id
    end)
    local out = {}
    for _, r in ipairs(items) do
        out[#out + 1] = r
        if T.open[r.item_id] then
            r.sub = r.sub or {}
            for k, sg in ipairs(r.segs) do
                local sr = r.sub[k] or { seg = k, parent = r }
                r.sub[k] = sr
                sr.sg = sg
                out[#out + 1] = sr
            end
        end
    end
    T.cache, T.cacheAt = out, at
    return out
end
VIEWS.tod.list = function() return VIEWS.tod.Rows() end
function VIEWS.tod.SegText(r)                       -- 一行里把各段写出来：比估值便宜两成以上的绿色，不超过估值的白色，更贵的灰色
    if VIEWS.tod.loading == r.item_id then return "|cffffd040正在查这件货现在的挂单……|r" end
    if #r.segs == 0 then                             -- 现价在估值附近或更高的，整轮扫描时不逐个看明细；点一下单独查
        return r.w and ("最低 " .. VIEWS.tod.Plain(r.w.min) .. (r.w.qty and (" |cff909090共 " .. r.w.qty .. " 件|r") or "") .. " |cff808080· 点一下查各段|r")
            or "|cff808080还没扫到，点一下单独查|r"
    end
    local parts = {}
    for k, sg in ipairs(r.segs) do
        if k > 5 then break end
        local col = (r.value and sg.lo <= r.value * 0.8 and "|cff40ff40") or (r.value and sg.lo <= r.value and "|cffffffff") or "|cff909090"
        parts[k] = col .. VIEWS.tod.Plain(sg.lo) .. "|r|cff909090×" .. sg.qty .. "|r" .. (sg.own > 0 and "|cffff8040我|r" or "")
    end
    return table.concat(parts, "  ")
end
function VIEWS.tod.SegLine(sr)                      -- 展开后一段一行："收到这一段为止"的账
    local r, sg = sr.parent, sr.sg
    local avg = sg.cumCost / sg.cumQty
    local sell = (r.value and sg.next) and math.min(r.value, sg.next - 1) or r.value or (sg.next and sg.next - 1)
    local txt = string.format("收到这段为止：%d 件 共 %s，均价 %s", sg.cumQty, Money(sg.cumCost), VIEWS.tod.Plain(avg))
    if r.value then txt = txt .. string.format("（估值的 %.0f%%）", avg / r.value * 100) end
    if sell then
        local net = math.floor(sell * (1 - (data.ah_cut or 0.05))) / avg - 1
        txt = txt .. string.format(" · 挂 %s 净赚 %s%+.0f%%|r", VIEWS.tod.Plain(sell), net >= 0.3 and "|cff40ff40" or (net > 0 and "|cffffffff" or "|cffff6060"), net * 100)
    end
    return txt
end
function VIEWS.tod.Hint(r)                          -- 货名那一行最右边：一句话
    local sg = r.segs[1]
    local s = VIEWS.tod.open[r.item_id] and "|cffffd040▼|r " or "|cff808080▶|r "
    if not r.value then return s .. "|cff808080扫的次数还不够，估不出价值|r" end
    if (r.low or 0) <= 0 then return s end
    if r.falling then return s .. "|cffff6060价格在跌，便宜是因为在跌|r · 不建议收" end
    local d = 1 - r.low / r.value
    if d >= 0.2 and sg then return s .. string.format("|cff40ff40最低段比估值低 %.0f%%|r，%d 件 %s", d * 100, sg.qty, Money(sg.cost)) end
    if d >= 0.2 then return s .. string.format("|cff40ff40现价比估值低 %.0f%%|r", d * 100) end
    if d > -0.05 then return s .. "|cffaaaaaa在估值附近|r" end
    return s .. string.format("|cff909090现在比估值高 %.0f%%|r", -d * 100)
end
VIEWS.tod.cols = {
    { "大宗货（点开看各段）", 12, 170, function(r)
        if r.seg then return string.format("      |cff55ccff第 %d 段|r  %s%s ×%d", r.seg, VIEWS.tod.Plain(r.sg.lo),
            r.sg.hi > r.sg.lo and ("~" .. VIEWS.tod.Plain(r.sg.hi)) or "", r.sg.qty) end
        return ItemLink(r.item_id) or r.name end },
    { "估计当下价值", 186, 84, function(r)
        if r.seg then return "" end
        return r.value and (Money(r.value) .. (r.falling and " |cffff6060↓|r" or "")) or "|cff808080-|r" end },
    { "现在的挂单段（价×件数）", 274, 330, function(r)
        if r.seg then return VIEWS.tod.SegLine(r) end
        return VIEWS.tod.SegText(r) end },
    { "", 610, 264, function(r)
        if r.seg then return r.sg.own > 0 and "|cffff8040这段里有我们自己的|r" or "|cffffd040点这一行收|r" end
        return VIEWS.tod.Hint(r) end },
}
-- 点一行：货名那一行 = 展开 / 收起；某一段那一行 = 弹确认框，确认后收到这一段为止
function ForeverQuantTodClick(op)
    local T = VIEWS.tod
    if op.seg then
        local r, sg = op.parent, op.sg
        if not StaticPopupDialogs.FOREVERQUANT_TAKE then
            StaticPopupDialogs.FOREVERQUANT_TAKE = { text = "%s", button1 = "收", button2 = "不收", timeout = 0, whileDead = true, hideOnEscape = true,
                OnAccept = function(_, d)
                    local ok, why = ForeverQuantGoods.Take(d.id, d.k)
                    if not ok then print("|cff55ccffFQ|r 没收成：" .. tostring(why)) end
                end }
        end
        local dlg = StaticPopup_Show("FOREVERQUANT_TAKE", string.format("收 %s：从最便宜的到第 %d 段，一共 %d 件，%s？",
            ItemLink(r.item_id) or r.name, op.seg, sg.cumQty, Money(sg.cumCost))
            .. (r.falling and "\n\n|cffff6060这件货的价格在跌：之前一小时就已经低于平时价，现在的便宜多半会继续便宜下去。|r" or ""))
        if dlg then dlg.data = { id = r.item_id, k = op.seg } end
        return true
    end
    if op.segs then                                   -- 货名那一行：已经展开的收起；没展开的先单独查一遍这件货现在的挂单，再展开
        local id = op.item_id
        local function redraw() T.ver = (T.ver or 0) + 1; if frame.Relayout then frame.Relayout() end end
        if T.open[id] then T.open[id] = nil; redraw() return true end
        local G = ForeverQuantGoods
        local ok, why = false, "大宗模块没加载"
        if G then
            ok, why = G.Refresh(id, function(tiers, err)
                T.loading = nil
                if tiers then T.open[id] = true else print("|cff55ccffFQ|r 没查到 " .. (ItemLink(id) or op.name or id) .. " 的挂单：" .. tostring(err)) end
                redraw()
            end)
        end
        if ok then T.loading = id
        elseif #op.segs > 0 then T.open[id] = true                   -- 查不了（拍卖行没开）：先按上次扫到的展开
        else print("|cff55ccffFQ|r " .. tostring(why) .. "，再点这一行查它的挂单。") end
        redraw()
        return true
    end
end
-- 「扫描存盘」：点一下扫一遍拍卖行的大宗货。扫完这一页当场按新价重算（VIEWS.tod.Calc），
-- 同时这一轮行情通过像素通道（Scan.lua 的 WIRE 段）直接送到电脑上入库，所以不用再重载界面存盘。
function VIEWS.tod.Step()
    local S = ForeverQuantScan
    if S and S.running and S.mode == "goods" then return "scan" end
    if S and S.goodsWanted then return "queued" end
    return "idle"
end
VIEWS.tod.btn = MakeButton("扫描存盘", 710, 160, function()       -- 2026-12-01：原来从 660 起、宽 210，压在「经营总览」页签上
    if VIEWS.tod.Step() ~= "idle" then return end
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then
        print("|cffffd200ForeverQuant|r 先打开拍卖行（点拍卖师），再点「扫描存盘」。")
        return
    end
    ForeverQuantScan.goodsWanted = true
end)
VIEWS.tod.btn:Hide()
VIEWS.tod.btn:SetScript("OnUpdate", function(self)
    local st = VIEWS.tod.Step()
    local S = ForeverQuantScan
    local text = ({
        idle = "扫描存盘",
        queued = "排队中……",
        scan = (S and S.state == "depth") and string.format("看明细 %d/%d……", S.di or 0, S.dq and #S.dq or 0) or "正在扫……",
    })[st]
    if text ~= self.shown then
        self.shown = text; self:SetText(text)
        if self.last == "scan" and st ~= "scan" and frame.Relayout then frame.Relayout() end     -- 刚扫完：马上按新价重画这一页
    end
    self.last = st
    self:SetEnabled(st == "idle")
end)
VIEWS.tod.btn:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("现在就扫一遍拍卖行的大宗货（要开着拍卖行，一两分钟）。扫完这一页当场按新价重算偏离和建议。", 1, 1, 1, true)
    GameTooltip:AddLine("扫到的行情会自动送到电脑上存起来（左上角闪几秒的彩色格子就是在传），不用重载界面。电脑端的 agent 没开的话，这些数据等下次重载或下线时再写过去。", 0.7, 0.7, 0.7, true)
    GameTooltip:Show()
end)
VIEWS.tod.btn:SetScript("OnLeave", function() GameTooltip:Hide() end)
function VIEWS.tod.Texts()
    local rows, n, low = VIEWS.tod.Rows(), 0, 0
    for _, r in ipairs(rows) do
        if r.segs then
            n = n + 1
            if r.value and (r.low or 0) > 0 and r.low <= r.value * 0.8 then low = low + 1 end
        end
    end
    if n == 0 then return "还没有高级材料的行情：打开拍卖行点「扫描存盘」扫一遍。", "点货名展开各段，点某一段收到那一段为止。" end
    local scanAt = ForeverQuantDB and ForeverQuantDB.waveAt
    return string.format("%d 种（不主动买，/fq mat 改名单，/fq hoard 囤）· 挂单是 %s · 现价比估值便宜两成以上的 %d 种", n, scanAt and (Age(scanAt) .. "扫的") or "还没扫过", low)
            .. ((ForeverQuantGoods and ForeverQuantDB) and (" · " .. ForeverQuantGoods.Summary()) or ""),
        "估值 = 最近一天扫到的最低价的中位数。段：价差 5% 以内并成一段，绿色 = 比估值便宜两成以上。点货名 = 单独查它现在的挂单并展开；点某一段 = 从最便宜的收到那一段（会先问你）。整轮扫描只逐个看比估值便宜的。"
end
-- 蓝色武器页：一键把所有蓝色武器现在的最低价拉回来（一次浏览查询，一两秒）
VIEWS.blue.btn = MakeButton("刷新现价", 720, 100, function()
    local P = ForeverQuantPool
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then print("|cff55ccffFQ|r 刷新现价要先打开拍卖行。") return end
    if not P or P.bq then return end
    P.pull = true
    if P.Busy() then
        P.wantBlue = true                                  -- 正在快扫：排在这一轮后面
        print("|cff55ccffFQ|r 正在扫货，这一轮完了就刷新蓝武现价。")
    elseif not P.StartBlue(true) then
        P.pull = nil
        print("|cff55ccffFQ|r 没有蓝色武器的数据，刷新不了。")
    end
    Refresh()
end, ROW2)
VIEWS.blue.btn:Hide()
local SCENE = { fish = "fish", de = "de", watch = "de", gear = "trade", recipe = "trade", ledger = "trade", tod = "trade", biz = "trade", blue = "trade", clearance = "trade", thin = "trade" }
local lastMode = { fish = "fish", de = "de", trade = "gear" }
local function Go(m) mode, offset = m, 0; lastMode[SCENE[m]] = m; Refresh() end
ForeverQuantDebugGo = Go          -- 给测试用：逐个页签刷一遍，确认打开不报错
ForeverQuantDebugRefreshFn = function() return Refresh end       -- 给测试用：数主刷新函数引用了多少外部变量（Lua 5.1 上限 60）
ForeverQuantDebugCalc = function(r) return VIEWS.tod.Calc(r) end
ForeverQuantDebugTod = VIEWS.tod
ForeverQuantDebugBlue = VIEWS.blue      -- 给 /fq perf 计时用
ForeverQuantDebugCols = function(view) return VIEWS[view] and VIEWS[view].cols end
local sceneFish = MakeTab("蹲点钓鱼", 10, 88, function() Go(lastMode.fish) end, ROW1, true)
local sceneDe = MakeTab("分解套利", 100, 90, function() Go(lastMode.de) end, ROW1, true)
local sceneTrade = MakeTab("倒卖套利", 192, 90, function() if mode == "thin" then Go("gear") else Go(lastMode.trade) end end, ROW1, true)
VIEWS.thin.tab = MakeTab("薄盘实验", 284, 116, function() Go("thin") end, ROW1, true)
local tabGear = MakeTab("", 10, 110, function() Go("gear") end)
-- 三页：蓝武、蓝甲（防具）、紫装（紫武+紫甲合并）。同一个页面（mode = "blue"）换名单，开关和预算共用。
VIEWS.blue.tab = MakeTab("蓝武捡漏", 122, 104, function() ForeverQuantDB.blueKind = nil; Go("blue") end)
VIEWS.blue.tabArmor = MakeTab("蓝甲捡漏", 228, 104, function() ForeverQuantDB.blueKind = "armor"; Go("blue") end)
VIEWS.blue.Armor = function() return ForeverQuantDB and ForeverQuantDB.blueKind == "armor" end
VIEWS.blue.tabEpic = MakeTab("紫装捡漏", 334, 92, function() ForeverQuantDB.blueKind = "epic"; Go("blue") end)
VIEWS.blue.Epic = function() return ForeverQuantDB and ForeverQuantDB.blueKind == "epic" end
local tabRecipe = MakeTab("", 432, 110, function() Go("recipe") end)
local tabLedger = MakeTab("买卖记录", 544, 80, function() Go("ledger") end)
local tabTod = MakeTab("高级材料", 626, 92, function() Go("tod") end)
local tabBiz = MakeTab("经营总览", 720, 80, function() Go("biz") end)
VIEWS.clearance.tab = MakeTab("滞销降价", 800, 80, function() Go("clearance") end)
local btnAll = StyleToggle(CreateFrame("Button", nil, frame))
btnAll:SetSize(140, 20); btnAll:SetPoint("BOTTOMRIGHT", -400, 8)
btnAll:SetScript("OnClick", function()
    showAll = not showAll
    gear = showAll and gearAll or gearBudget
    offset = 0
    Refresh()
end)
-- 卖货按钮：点一下 = 认领背包里名单上的货并挂出一件（点击本身就是游戏要求的"亲手操作"，不需要另按键）
local btnSell = MakeButton("上架背包里的货", 530, 180, function() ForeverQuantModes.Sell() end, ROW1)
btnSell:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:AddLine("上架背包里的货", 0.33, 0.8, 1)
    GameTooltip:AddLine("找出背包里和「绿装捡漏」名单对得上的装备，按名单上的目标卖价挂出去；背包里未绑定的历史绿/蓝装备也会一起认领，按同款市场价定价、商店回收价做地板。需要先打开拍卖行。", 1, 1, 1, true)
    GameTooltip:AddLine("点一次就把背包里所有待上架的集中挂完：先认出拍卖行退回来的流拍货，逐件查同款价，再由电脑端一件件挂出去，挂完自己停。中途再点一次可以停下。", 1, 1, 1, true)
    GameTooltip:AddLine("电脑端程序没连上时，点一下挂一件。右下角「自动上架」开着的话不用点，有货就会自己挂。", 0.7, 0.7, 0.7, true)
    GameTooltip:Show()
end)
btnSell:SetScript("OnLeave", function() GameTooltip:Hide() end)
-- 待上架里有些货其实不卖了（自己穿、送人、分解……）：一键清掉，不再等它们上架；账上记成"自用"，不再算压货
local btnClear = MakeButton("清空待上架", 404, 120, function() ForeverQuantModes.ClearPending() end, ROW1)
btnClear:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:AddLine("清空待上架", 0.33, 0.8, 1)
    GameTooltip:AddLine("把等着上架的货全部从名单里拿掉：不再自动上架它们，买卖记录里记成「自用」，经营总览不再把它们算作压着的货。", 1, 1, 1, true)
    GameTooltip:AddLine("只是清名单，不会动背包里的东西。以后想卖其中某件，点「上架背包里的货」会重新认出来。", 0.7, 0.7, 0.7, true)
    GameTooltip:Show()
end)
btnClear:SetScript("OnLeave", function() GameTooltip:Hide() end)
local tabDe = MakeTab("", 10, 150, function() Go("de") end)
local tabWatch = MakeTab("", 164, 150, function() Go("watch") end)
-- 把一批新价格（{物品ID = {price, qty}}）套到监控项上并重算结论
local function ApplyWatchPrices(found, quiet)
    for _, w in ipairs(watches) do
        local p = found[w.item_id]
        if p then
            -- 主流挂价没法实时读，保持不变；但不会低于新的最低价
            w.min_price, w.quantity = p.price, p.qty
            w.wall_price = math.max(w.wall_price, p.price)
        end
        for _, y in ipairs(w.yields) do
            if found[y.id] then y.price = found[y.id].price end
        end
        Recalc(w)
        if not quiet then
            print(string.format("|cff55ccffFQ|r 常分解的 %s：最低 %s，在售 %d，分解期望 %s，按现价每件赚 %s —— %s%s|r",
                w.name, Money(w.min_price), w.quantity, Money(w.ev), Money(w.profit_min),
                VERDICT_COLOR[w.verdict] or "", w.verdict))
        end
    end
    watchLiveAt = time()
end

-- 把一批新价格套到配方列表上并重排
local function ApplyRecipePrices(prices)
    for _, r in ipairs(recipes) do
        local p = prices[r.item_id]
        r.min_price, r.quantity = p and p.price or 0, p and p.qty or 0
        ForeverQuantModes.RecipeJudge(r)
    end
    table.sort(recipes, function(a, b)
        if a.vkey ~= b.vkey then return a.vkey > b.vkey end
        return a.item_id < b.item_id
    end)
    liveAt = time()
end

local btnWatch = MakeButton("刷新这几件的价格", 720, 150, function()
    local items, missing = {}, 0
    local function add(id)
        local name = ItemInfo(id)
        if name then items[#items + 1] = { id = id, name = name } else missing = missing + 1 end
    end
    local seen = {}
    for _, w in ipairs(watches) do
        add(w.item_id)
        for _, y in ipairs(w.yields) do
            if not seen[y.id] then seen[y.id] = true; add(y.id) end
        end
    end
    if missing > 0 then
        print("|cff55ccffFQ|r 有 " .. missing .. " 件物品的名称还没从服务器取到，过两秒再点一次。")
        return
    end
    ForeverQuantScan.StartItems(items, function(found)
        ApplyWatchPrices(found)
        Refresh()
    end)
end)
local btnLive = MakeButton("刷新配方价格", 720, 150, function()
    ForeverQuantScan.StartRecipes(function(prices, count)
        ApplyRecipePrices(prices)
        offset = 0
        print(string.format("|cff55ccffFQ|r 配方价格已刷新：拍卖行在售配方 %d 种。", count))
        Refresh()
    end)
end)

-- 整个插件的扫描按钮：扫完之后所有页签都在游戏内直接重算，不需要重载界面。
-- （数据仍会写进存盘文件，下次下线或重载时落盘，电脑端到时再更新日销量、商人位置这类慢变的数据。）
local LiveAll       -- 在后面定义：拿一次完整扫描的结果更新所有页签
local btnScan = MakeButton("扫描整个拍卖行", 720, 150, function()
    if ForeverQuantScan.running then
        if ForeverQuantScan.mode == "full" then ForeverQuantScan.Stop() end
    else
        ForeverQuantScan.onFullDone = function(status)
            if status == "complete" and LiveAll then LiveAll() end
            if frame:IsShown() then Refresh() end
        end
        ForeverQuantScan.Start()
    end
    Refresh()
end, ROW1)
btnScan:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:AddLine("扫描整个拍卖行", 0.33, 0.8, 1)
    GameTooltip:AddLine("读取全部绿装、配方和全品类最低价，约半分钟。需要先打开拍卖行。", 1, 1, 1, true)
    GameTooltip:AddLine("扫完后「分解套利」和「倒卖套利」两个场景里的所有表都当场更新，不用重载界面。", 1, 1, 1, true)
    GameTooltip:Show()
end)
btnScan:SetScript("OnLeave", function() GameTooltip:Hide() end)
local scanTick = 0
frame:HookScript("OnUpdate", function(_, elapsed)       -- 扫描中每半秒更新一次按钮上的进度
    scanTick = scanTick + elapsed
    if scanTick < 0.5 then return end
    scanTick = 0
    if ForeverQuantScan.running and ForeverQuantScan.mode == "full" then
        btnScan:SetText(string.format("扫描中 %d…", #(ForeverQuantScan.list or {}) + #(ForeverQuantScan.all or {})))
    else
        btnScan:SetText("扫描整个拍卖行")
    end
end)

--------------------------------------------------------------------------------
-- 游戏内实时筛选：扫完绿装直接在这里按规则算，面板当场更新，不用重载也不用电脑端。
-- 规则（热门后缀表等）由电脑端分析时导出到 data.rule；算法和 Python 的 find_by_rule 一致。
--------------------------------------------------------------------------------
local RULE = data.rule
local liveGearAt, autoOn, autoNextAt, autoPausedSaid = nil, false, 0, false
local AUTO_INTERVAL = 5          -- 上一轮扫完之后隔多少秒再扫（秒）
local SWEEP_EVERY = 60           -- 全量绿装扫描隔多久做一次（秒）；中间都是高概率池快扫
local lastSweepAt = nil
local knownKeys = nil              -- 上一轮的候选，用来标"新"

local RuleKey
do
local WEAPON_KEY = { [15] = "weapon_dagger", [7] = "weapon_sword1h", [4] = "weapon_mace1h", [0] = "weapon_axe1h", [13] = "weapon_fist",
    [1] = "weapon_2h", [8] = "weapon_2h", [6] = "weapon_2h", [5] = "weapon_mace2h", [10] = "weapon_staff",
    [2] = "weapon_ranged", [3] = "weapon_ranged", [18] = "weapon_ranged", [16] = "weapon_ranged", [19] = "weapon_wand" }
local WEAPON_NAME = { weapon_dagger = "匕首", weapon_sword1h = "单手剑", weapon_mace1h = "单手锤", weapon_axe1h = "单手斧", weapon_fist = "拳套",
    weapon_2h = "双手剑/斧/长柄", weapon_mace2h = "双手锤", weapon_staff = "法杖", weapon_ranged = "弓/枪/弩", weapon_wand = "魔杖" }
function RuleKey(classID, subclassID, equipLoc)
    if equipLoc == "INVTYPE_CLOAK" or equipLoc == "INVTYPE_FINGER" or equipLoc == "INVTYPE_NECK" then return "jewelry_cloak", "首饰/披风" end
    if classID == 2 then                                   -- 武器按类型分规则（和电脑端 gear.py 的 WEAPON_KEY 一致）
        local k = WEAPON_KEY[subclassID]
        if k and RULE and RULE.hot and RULE.hot[k] then return k, WEAPON_NAME[k] end
        return "weapon", "武器"
    end
    if classID == 4 then
        if subclassID == 1 then return "cloth", "布甲" end
        if subclassID == 2 then return "leather", "皮甲" end
        if subclassID == 3 then return "mail", "锁甲" end
    end
end
end

local function Median(sorted)
    local n = #sorted
    if n % 2 == 1 then return sorted[(n + 1) / 2] end
    return (sorted[n / 2] + sorted[n / 2 + 1]) / 2
end

local function LiveCompute(list)
    local instant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
    local groups, slots = {}, {}
    for _, e in ipairs(list) do
        if e.suffix ~= 0 and e.name then
            -- 后缀名：中文是"孤狼之歹徒短裤"取到第一个"之"，英文是 "... of the Wolf"
            local label = string.match(e.name, "^(.-之)") or string.match(e.name, "( of .+)$")
            if label then
                local gk = e.id .. ":" .. e.ilvl
                local g = groups[gk]
                if not g then
                    local _, _, _, equipLoc, _, classID, subclassID = instant(e.id)
                    local key, what = RuleKey(classID, subclassID, equipLoc)
                    local _, _, _, _, minLevel = ItemInfo(e.id)
                    g = { rows = {}, key = key, what = what, ilvl = e.ilvl, req = minLevel or 0,
                          slot = (classID or -1) .. ":" .. (subclassID or -1) .. ":" .. (equipLoc or "") }
                    groups[gk] = g
                    slots[g.slot] = slots[g.slot] or {}
                end
                local row = { e = e, label = label }
                g.rows[#g.rows + 1] = row
                table.insert(slots[g.slot], row)      -- 替代品索引：同类型、同部位的所有带后缀挂单
            end
        end
    end
    local out = {}
    for _, g in pairs(groups) do
        local hot = g.key and RULE.hot[g.key]
        local twink = g.req >= RULE.twink_min_req and g.req <= RULE.twink_max_req
        if hot and #g.rows >= 4 and (g.ilvl <= RULE.max_level or twink) and g.ilvl >= (RULE.min_level or 0) then
            local floor, hots = math.huge, {}
            for _, r in ipairs(g.rows) do
                if r.e.price < floor then floor = r.e.price end
                if hot[r.label] or (twink and RULE.twink_extra[r.label]) then hots[#hots + 1] = r end
            end
            if #hots >= 2 then
                for _, r in ipairs(hots) do
                    local price = r.e.price
                    local unsure = RULE.uncertain[r.label]
                    local ok
                    if RULE.ok then ok = RULE.ok[g.key] and RULE.ok[g.key][r.label] or false
                    else ok = RULE.confirmed[g.key] and not unsure end
                    local si0 = RULE.sell and RULE.sell[g.key] and RULE.sell[g.key][r.label]
                    if si0 and si0 >= 100 and not unsure then ok = true end
                    -- 只对已验证/实测卖得动的组合放宽价格档；未验证仍按原门槛（2026-12-20 玩家定的）。
                    local max_price = ok and RULE.verified_max_price or RULE.max_price
                    local floor_ratio = ok and RULE.verified_floor_ratio or RULE.floor_ratio
                    local min_gap = ok and RULE.verified_min_gap or RULE.min_gap
                    if price <= max_price and price <= floor * floor_ratio then
                        -- 参照物只取"价值不比自己高出 1 分以上"的热门后缀，弱后缀不能拿强后缀的挂价当目标
                        local vmap = RULE.value and RULE.value[g.key]
                        local function val(label)
                            local v = vmap and vmap[label]
                            return (v and v > 0) and v or (RULE.hot_min_value or 0.5)
                        end
                        local own, others = val(r.label), {}
                        for _, h in ipairs(hots) do
                            if h ~= r and (not vmap or val(h.label) <= own + (RULE.comp_margin or 0.15) + 1e-9) then others[#others + 1] = h.e.price end
                        end
                        table.sort(others)
                        local kept = {}
                        if #others > 0 then
                            local med = Median(others)
                            for _, o in ipairs(others) do if o <= med * 10 then kept[#kept + 1] = o end end   -- 乱挂的天价不算
                        end
                        local ref = kept[1]
                        if ref and ref >= price * ((si0 and si0 >= 114 and math.min(min_gap, 2.0)) or (si0 and si0 >=100 and math.min(min_gap, 2.5)) or min_gap) then
                            local target = math.floor(ref * 0.95)
                            -- 替代品：同类型、同部位、相近等级里，对同一个职业同样好或更好的其他装备
                            local roleKey = RULE.role_key and RULE.role_key[g.key] and RULE.role_key[g.key][r.label]
                            local rv = roleKey and RULE.role_value and RULE.role_value[roleKey]
                            local nAlt, cheapestAlt = 0, nil
                            local needMap = RULE.need and RULE.need[g.key]
                            local need = needMap and needMap[r.label]        -- 带特定需求属性的：替代品也得带同样的
                            if rv then
                                local ownValue = (vmap and vmap[r.label]) or 0
                                for _, a in ipairs(slots[g.slot]) do
                                    if a ~= r and math.abs(a.e.ilvl - g.ilvl) <= (RULE.alt_level_range or 3)
                                        and (not need or needMap[a.label] == need)
                                        and (rv[a.label] or 0) >= ownValue - 1e-9 then
                                        nAlt = nAlt + 1
                                        if not cheapestAlt or a.e.price < cheapestAlt then cheapestAlt = a.e.price end
                                    end
                                end
                                if cheapestAlt and math.floor(cheapestAlt * 0.95) < target then
                                    target = math.floor(cheapestAlt * 0.95)       -- 有同样好的更便宜的，卖不过它
                                end
                            end
                            local profit = math.floor(target * (1 - AH_CUT)) - price
                            if profit >= RULE.min_unit_profit then
                                -- 实测指数（×100）：这类货（类型 + 后缀）我们自己挂过 15 次以上才有。一次挂单卖掉的概率 ÷ 平均水平。
                                -- 不低于平均的，当作"有成交验证"（这本来就是成交验证）；明显好卖的再加 10 分；明显难卖的压到一星。
                                local si = si0
                                local parts = {}
                                for i = 1, math.min(#kept, 5) do parts[i] = SilverText(kept[i]) end
                                local note = string.format("%s %s，物品等级 %d%s；这件装备的地板价 %s\n同件装备其他热门后缀挂价：%s\n%s",
                                    g.what, r.label, g.ilvl, g.req > 0 and ("，需求等级 " .. g.req) or "", SilverText(floor), table.concat(parts, " / "),
                                    ok and "规则有成交验证" or "这类规则没有成交验证")
                                if unsure then note = note .. "\n注意：这个后缀加什么属性是推断的，买之前看一眼真实属性" end
                                local why = hot[r.label]
                                if why == "常识" and RULE.stats[r.label] then
                                    note = note .. "\n热门依据：常识（输出优先），这个后缀带 " .. RULE.stats[r.label]
                                elseif why == "数据" then
                                    note = note .. "\n热门依据：挂价数据里这个后缀明显偏贵"
                                end
                                if twink then note = note .. string.format("\n39 级战场小号档（需求等级 %d）", g.req) end
                                local value = RULE.value and RULE.value[g.key] and RULE.value[g.key][r.label]
                                local role = RULE.role and RULE.role[g.key] and RULE.role[g.key][r.label]
                                local star = RULE.star and RULE.star[g.key] and RULE.star[g.key][r.label]
                                if role then note = note .. string.format("\n属性有 %.0f%% 落在%s想要的属性上", (value or 0) * 100, role) end
                                local multi = RULE.multi and RULE.multi[g.key] and RULE.multi[g.key][r.label]
                                if multi then note = note .. "\n" .. RULE.multi_note[g.key][r.label] end
                                if need then
                                    note = note .. "\n特定需求：这类装备上带" .. need .. "是专门有人找的（比如圣骑兼职奶要智力撑蓝量）；替代品只算同样带它的"
                                end
                                local scarce = rv and nAlt == 0
                                if rv then
                                    if scarce then
                                        note = note .. string.format("\n稀缺：同部位、物品等级 ±%d 内，没有对%s同样好或更好的其他装备在售", RULE.alt_level_range or 3, role or "")
                                    else
                                        note = note .. string.format("\n替代品：同部位、物品等级 ±%d 内，对%s同样好或更好的还有 %d 件，最便宜 %s",
                                            RULE.alt_level_range or 3, role or "", nAlt, SilverText(cheapestAlt))
                                    end
                                end
                                local tier = RULE.tier and RULE.tier[g.key] and RULE.tier[g.key][r.label]     -- 需求强度：1 = 主属性级别
                                local tierBonus = 0
                                if tier then
                                    local share = ({ 1.0, 0.7, 0.55 })[(RULE.nstats and RULE.nstats[r.label]) or 1] or 0.5
                                    local lvl = math.max(0.3, math.min(1.0, g.ilvl / (RULE.premium_full_level or 34)))
                                    local mag = math.floor(lvl * share * 1000 + 0.5) / 1000
                                    tierBonus = math.floor((RULE.premium_bonus or 12) * tier * mag * 10 + 0.5) / 10
                                    note = string.format("好词缀（攻强/法伤/治疗）：%s，数值系数 %.2f（按物品等级和后缀属性个数估），加 %s 分\n",
                                        tier >= 1 and "主属性级别的需求" or "只是副属性级别的需求", mag, tostring(tierBonus)) .. note
                                end
                                local boost = (RULE.boost and RULE.boost[r.label]) or 0
                                if boost ~= 0 then note = string.format("玩家点名的词缀（%s），加 %s 分\n", r.label, tostring(boost)) .. note end
                                if star then note = "★ 重点：好词缀叠加主属性\n" .. note end
                                local score
                                if role then
                                    score = (ok and 50 or 20) + math.min(profit, 10000) / 10000 * 40 + math.min(value or 0, 1) * 10
                                else
                                    score = (ok and 50 or 20) + math.min(profit, 10000) / 10000 * 50
                                end
                                score = math.floor((score + (scarce and (RULE.scarcity_bonus or 10) or 0)
                                    + tierBonus + boost + ((si and si >= 114) and 10 or 0)
                                    + (need and (RULE.need_bonus or 5) or 0)
                                    + (multi or 0)
                                    + (star and (RULE.highlight_bonus or 15) or 0)) * 10 + 0.5) / 10
                                -- 低总价买断倾向：便宜的一手占用资金少，加分封顶；星和最低利润仍受原规则约束。
                                local cheapPrice, cheapBonus = RULE.cheap_price or 1000, RULE.cheap_bonus or 8
                                if cheapBonus > 0 and price < cheapPrice then
                                    score = score + cheapBonus * (1 - price / cheapPrice)
                                end
                                -- 面板的列宽有限，理由写得紧凑；完整说明在鼠标提示里
                                local why = { unsure and "属性待确认" or (ok and "已验证" or "未验证") }
                                if role then
                                    local short = (RULE.role_short and RULE.role_short[g.key] and RULE.role_short[g.key][r.label]) or role
                                    why[#why + 1] = string.format("%s %s %.0f%%", short, (RULE.stats_cn and RULE.stats_cn[r.label]) or "", (value or 0) * 100)
                                elseif hot[r.label] == "数据" then
                                    why[#why + 1] = "挂价偏贵"
                                end
                                if star then why[#why + 1] = "好词缀+主属性" elseif tier then why[#why + 1] = (tier >= 1) and "好词缀" or "好词缀(副)" end
                                local nRoles = RULE.multi_n and RULE.multi_n[g.key] and RULE.multi_n[g.key][r.label]
                                if nRoles then why[#why + 1] = nRoles .. "职业都要" end
                                if need then why[#why + 1] = "圣骑要智力" end
                                if twink then why[#why + 1] = "39级档" end
                                if si then why[#why + 1] = (si >= 114 and "实测好卖") or (si >= 100 and "实测卖得动") or (si < 75 and "实测难卖") or nil end
                                if rv then why[#why + 1] = (nAlt == 0) and "无替代品" or ("替代" .. nAlt .. "件") end
                                local stars = (score >= (RULE.stars_3 or 85)) and 3 or ((score >= (RULE.stars_2 or 55)) and 2 or 1)
                                if si and si < 75 then stars = 1 end
                                if si then note = note .. string.format("\n实测：这类货一次挂单卖掉的概率是平均水平的 %d%%", si) end
                                out[#out + 1] = { item_id = r.e.id, suffix_id = r.e.suffix, name = r.e.name, strategy = "GEAR",
                                    stars = stars, reason = table.concat(why, " · "), ikey = r.e.key, verified = ok and true or false, si = si,
                                    max_unit_price = price, target_unit_price = target, max_quantity = 1, expected_profit = profit,
                                    score = score, highlight = star and true or false, premium = tier and true or false, note = note,
                                    key = r.e.id .. ":" .. r.e.suffix .. ":" .. price }
                            end
                        end
                    end
                end
            end
        end
    end
    -- 老主顾：这件货（带后缀的全名）我们自己卖出过好几次、很少流拍。它值多少不用猜——就是我们自己的成交价。
    -- 所以不要求"别的后缀挂得贵三倍"，也不看星级：现价不到自己成交价中位的 1/1.6，就是候选（规则见 Trade.FAST）。
    local TF = ForeverQuantTrade
    if TF and TF.Fast then
        local got = {}
        for _, op in ipairs(out) do got[op.key] = true end
        for _, g in pairs(groups) do
            for _, r in ipairs(g.rows) do
                local price, key = r.e.price, r.e.id .. ":" .. r.e.suffix .. ":" .. r.e.price
                local own, n = nil, nil
                if not got[key] and price > 0 and price <= TF.FAST.maxPrice then own, n = TF.Fast(r.e.name) end
                if own and own >= price * TF.FAST.gap and math.floor(own * (1 - AH_CUT)) - price >= RULE.min_unit_profit then
                    got[key] = true
                    out[#out + 1] = { item_id = r.e.id, suffix_id = r.e.suffix, name = r.e.name, strategy = "GEAR", fast = true,
                        stars = 2, verified = true, ikey = r.e.key, key = key, score = 60, max_quantity = 1,
                        max_unit_price = price, target_unit_price = own, expected_profit = math.floor(own * (1 - AH_CUT)) - price,
                        reason = string.format("老主顾 · 卖出过 %d 次，中位 %s，这件只挂它的 %d%%", n, SilverText(own), math.floor(price * 100 / own + 0.5)),
                        note = string.format("这件货我们自己正常卖出过 %d 次，最近几次成交价的中位是 %s。目标价就用它，不看别的后缀挂多少。", n, SilverText(own)) }
                end
            end
        end
    end
    -- 带特效的装备：和同类型、同部位、相近等级的其他绿装比，明显便宜的才报
    local effectOf = ForeverQuantScan.EffectText
    if effectOf and RULE.effect_max_ratio then
        local cheapest = {}
        for _, e in ipairs(list) do
            local k = e.id .. ":" .. e.ilvl
            if not cheapest[k] or e.price < cheapest[k].price then cheapest[k] = e end
        end
        local comps, meta = {}, {}
        for k, e in pairs(cheapest) do
            local _, _, _, equipLoc, _, classID, subclassID = instant(e.id)
            local gk = (classID or -1) .. ":" .. (subclassID or -1) .. ":" .. (equipLoc or "") .. ":" .. math.floor(e.ilvl / 5)
            comps[gk] = comps[gk] or {}
            table.insert(comps[gk], e.price)
            meta[k] = gk
        end
        for _, c in pairs(comps) do table.sort(c) end
        for k, e in pairs(cheapest) do
            local c = comps[meta[k]]
            if e.price <= RULE.max_price and #c >= 6 and e.ilvl >= (RULE.min_level or 0) then
                local med = Median(c)
                local fx = (e.price <= med * math.max(RULE.effect_max_ratio, RULE.effect_premium_ratio or 0)) and effectOf(e.id) or ""
                local good = false
                if fx ~= "" then
                    for _, kw in ipairs(RULE.effect_keywords or {}) do
                        if string.find(fx, kw, 1, true) then good = true break end
                    end
                end
                if fx ~= "" and e.price <= med * (good and (RULE.effect_premium_ratio or 0.7) or RULE.effect_max_ratio) then
                    do
                        local target = math.floor(med * 0.9)
                        local profit = math.floor(target * (1 - AH_CUT)) - e.price
                        if profit >= RULE.min_unit_profit then
                            local fxStrength, fxBonus = 0.6, 0
                            if good then
                                local last
                                for num in string.gmatch(fx, "%d+") do last = tonumber(num) end
                                if last and e.ilvl > 0 then
                                    local typical = e.ilvl * (string.find(fx, "攻击强度", 1, true) and 0.5 or 0.35)
                                    fxStrength = math.floor(math.max(0.3, math.min(1.2, last / typical)) * 1000 + 0.5) / 1000
                                end
                                fxBonus = math.floor((RULE.premium_bonus or 12) * fxStrength * 10 + 0.5) / 10
                            end
                            out[#out + 1] = { item_id = e.id, suffix_id = e.suffix, name = e.name or ItemInfo(e.id) or "", strategy = "EFFECT",
                                max_unit_price = e.price, target_unit_price = target, max_quantity = 1, expected_profit = profit,
                                score = math.floor((15 + math.min(profit, 10000) / 10000 * 30 + fxBonus) * 10 + 0.5) / 10,
                                premium = good,
                                reason = string.format("未验证 · %s · 同类中位价的 %.0f%%", good and "好特效" or "带特效", e.price / med * 100),
                                note = string.format("%s特效：%s\n物品等级 %d；同类 %d 件的最低价中位 %s\n依据：玩家经验（特效好卖）。目标价只是按同类中位价估的，没有成交验证",
                                    good and string.format("好特效（攻强/法伤/治疗/击中触发）：数值是同等级典型值的 %.0f%%，加 %s 分\n", fxStrength * 100, tostring(fxBonus)) or "",
                                    fx, e.ilvl, #c, SilverText(med)),
                                key = e.id .. ":" .. e.suffix .. ":" .. e.price }
                        end
                    end
                end
            end
        end
    end
    for _, op in ipairs(out) do
        if not op.stars then op.stars = (op.score >= (RULE.stars_3 or 85)) and 3 or ((op.score >= (RULE.stars_2 or 55)) and 2 or 1) end
    end
    do
        -- 保底试挂：下行由商店收购价托底，上行按同件其他后缀的最低价再让 10% 试挂。
        -- 独立预算（每天 20 金），返回至多一只；不混入高胜率绿装模型的评分/验证口径。
        if ForeverQuantFloor and ForeverQuantFloor.Compute then
            local offered = {}
            for _, op in ipairs(out) do offered[op.item_id .. ":" .. (op.suffix_id or 0)] = true end
            for _, op in ipairs(ForeverQuantFloor.Compute(list, RULE)) do
                local k = op.item_id .. ":" .. (op.suffix_id or 0)
                if not offered[k] then offered[k] = true; out[#out + 1] = op end
            end
        end
    end
    -- 定时复盘 agent 的机器指令：skip 从实时名单移除；boost 只调整排序分，不改验证/利润门槛。
    do
        for i = #out, 1, -1 do
            local op, rule = out[i], ForeverQuantAgent and ForeverQuantAgent.Rule(out[i])
            if rule then
                if rule.action == "skip" then
                    table.remove(out, i)
                elseif rule.action == "boost" then
                    op.score = math.max(0, (op.score or 0) + (tonumber(rule.score_delta) or 0))
                    op.reason = "agent调整 · " .. (rule.reason or "") .. " · " .. (op.reason or "")
                end
            end
        end
    end
    table.sort(out, function(a, b) if a.score ~= b.score then return a.score > b.score end return a.expected_profit > b.expected_profit end)
    -- 本金内：按分数从高到低买，花到手头金币的八成为止
    local budget, afford, fresh, seen = GetMoney() * 0.8, {}, 0, {}
    for _, op in ipairs(out) do
        if op.max_unit_price <= budget then
            budget = budget - op.max_unit_price
            op.affordable = true
            afford[#afford + 1] = op
        end
        seen[op.key] = true
        if knownKeys and not knownKeys[op.key] then op.isNew = true; fresh = fresh + 1 end
    end
    -- 把每条候选第一次出现时的建议价记进存盘（最多留 600 条），以后卖掉了能对上当时建议的买价和目标价
    ForeverQuantDB.liveLog = ForeverQuantDB.liveLog or {}
    ForeverQuantDB.liveSeen = ForeverQuantDB.liveSeen or {}
    local lg = ForeverQuantDB.liveLog
    for _, op in ipairs(out) do
        if not ForeverQuantDB.liveSeen[op.key] then
            ForeverQuantDB.liveSeen[op.key] = true
            lg[#lg + 1] = string.format("%d|%d|%d|%d|%d|%d|%s", time(), op.item_id, op.suffix_id or 0, op.max_unit_price,
                op.target_unit_price, op.stars or 1, op.name or "")
        end
    end
    if #lg > 600 then
        local trimmed = {}
        for i = #lg - 499, #lg do trimmed[#trimmed + 1] = lg[i] end
        ForeverQuantDB.liveLog = trimmed
        ForeverQuantDB.liveSeen = {}          -- 去重表跟着清掉，免得无限增长；最坏情况是同一条再记一次
    end
    local first = knownKeys == nil
    knownKeys = seen
    gearAll, gearBudget = ApplyMarks(out), ApplyMarks(afford)
    gear = showAll and gearAll or gearBudget
    liveGearAt, offset = time(), 0
    return #out, #afford, first and 0 or fresh
end

-- 保底试挂（2026-12-20 玩家思路）：现价接近商店收购价，失败时把货卖店，最大损失有限；
-- 成功时按同件其他后缀的现价试挂，赚的是需求/错标的期权。不是无风险套利：
-- 2 小时挂单押金约为商店价的 5%；若只能挂 8 小时（自动取信关着）押金约 20%，门槛会更严。
-- 只拿一只、每天最多花 20 金；原有 GEAR 阈值不动，人工标「不要」仍一票否决。
ForeverQuantFloor = { DAILY = 200000, MAX_LOSS = 0.15, MIN_LEVERAGE = 3, MIN_PROFIT = 100, UNDERCUT = 0.10, NEAR = 1.2 }
function ForeverQuantFloor.Budget()
    local db = ForeverQuantDB or {}
    local today = date("%Y%m%d")
    local b = db.floorBook
    if not b or b.day ~= today then b = { day = today, spent = 0 }; db.floorBook = b end
    return math.max(0, ForeverQuantFloor.DAILY - (b.spent or 0)), b
end
function ForeverQuantFloor.Spent(cost)
    local _, b = ForeverQuantFloor.Budget()
    b.spent = (b.spent or 0) + (cost or 0)
end
function ForeverQuantFloor.VendorMap()
    local F, db = ForeverQuantFloor, ForeverQuantDB or {}
    if F.vendorStamp == db.lastScanAt and F.vendorFor then return F.vendorFor end
    local m = {}
    -- 全量扫描把"拍卖价不高于商店价1.2倍"的每一行写进了 #VENDOR。
    -- 用它比临时 ItemInfo 更可靠：快扫的 list 名称来自拍卖行接口，不一定触发物品缓存。
    for _, line in ipairs(db.log or {}) do
        if string.sub(line, 1, 8) == "#VENDOR|" then
            local id, sell = string.match(line, "^#VENDOR|(%d+)|[^|]*|[^|]*|[^|]*|[^|]*|(%d+)|")
            if id and sell then m[tonumber(id)] = tonumber(sell) end
        end
    end
    F.vendorFor, F.vendorStamp = m, db.lastScanAt
    return m
end
function ForeverQuantFloor.Compute(list, rule)
    local F = ForeverQuantFloor
    if not rule then return {} end
    local left = F.Budget()
    if left <= 0 then return {} end
    local short = ForeverQuantTrade and ForeverQuantTrade.PostDur and ForeverQuantTrade.PostDur({}) == 1
    local depRate = short and 0.05 or 0.20
    local vendorMap = F.VendorMap()
    local instant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
    local info, groups = {}, {}
    for _, e in ipairs(list) do
        local c = info[e.id]
        if c == nil then
            local nm, _, rarity, ilvl, req, classID, _, _, equipLoc, _, vendor = ItemInfo(e.id)
            if classID == nil or equipLoc == nil or (vendor or 0) <= 0 then
                local v0 = vendorMap[e.id]
                if (vendor or 0) <= 0 and v0 then vendor = v0 end
                if classID == nil or equipLoc == nil then
                    local _, _, _, el, _, cid = instant(e.id)
                    if classID == nil then classID = cid end
                    if equipLoc == nil then equipLoc = el end
                end
            end
            c = (vendor or 0) > 0 and { vendor = vendor, classID = classID, equip = equipLoc or "" } or false
            info[e.id] = c
        end
        if c and (c.classID == 2 or c.classID == 4) and c.equip ~= "" and (e.price or 0) > 0 then
            local gk = e.id .. ":" .. (e.ilvl or 0)
            local g = groups[gk]
            if not g then g = {}; groups[gk] = g end
            g[#g + 1] = e
        end
    end
    local picks, done = {}, (ForeverQuantTrade and ForeverQuantTrade.done) or {}
    for _, g in pairs(groups) do
        if #g >= 3 then
            for _, e in ipairs(g) do
                local c = info[e.id]
                local price, vendor = e.price, c.vendor
                if price <= vendor * F.NEAR and price <= rule.max_price then
                    local others = {}
                    for _, o in ipairs(g) do
                        if o ~= e and (o.suffix or 0) ~= (e.suffix or 0) and (o.price or 0) > 0 then others[#others + 1] = o.price end
                    end
                    table.sort(others)
                    if #others >= 2 then
                        local target = math.floor(others[1] * (1 - F.UNDERCUT))
                        local profit = math.floor(target * (1 - AH_CUT)) - price
                        local deposit = math.floor(vendor * depRate)
                        local loss = math.max(0, price + deposit - vendor)
                        local leverage = loss > 0 and profit / loss or 999
                        if profit >= F.MIN_PROFIT and loss <= price * F.MAX_LOSS and leverage >= F.MIN_LEVERAGE then
                            local score = math.min(95, 35 + math.min(profit, 10000) / 10000 * 35 + math.min(leverage, 10) * 3)
                            picks[#picks + 1] = {
                                item_id = e.id, suffix_id = e.suffix or 0, name = e.name or ItemInfo(e.id), strategy = "GEAR",
                                floor = true, floorBuy = true, max_unit_price = price, target_unit_price = target,
                                max_quantity = 1, expected_profit = profit, score = math.floor(score * 10 + 0.5) / 10, stars = 2,
                                verified = false, vendor_price = vendor, floor_loss = loss, floor_deposit = deposit, floor_leverage = leverage,
                                reason = string.format("保底试挂 · 最多少 %s / 挂售净赚 %s", SilverText(loss), SilverText(profit)),
                                note = string.format("保底试挂：现价 %s，商店收购 %s；按当前 %s 小时时长押金约 %s，失败卖店最多少 %s，成功按其他后缀最低价九折挂 %s，扣抽成净赚 %s，盈亏比 %.1f 倍。其他后缀只作参照，不保证成交；下行兜底是直接卖店。",
                                    SilverText(price), SilverText(vendor), short and "2" or "8", SilverText(deposit), SilverText(loss),
                                    SilverText(target), SilverText(profit), leverage),
                                ikey = e.key, key = e.id .. ":" .. (e.suffix or 0) .. ":" .. price,
                            }
                        end
                    end
                end
            end
        end
    end
    table.sort(picks, function(a, b)
        if a.floor_leverage ~= b.floor_leverage then return a.floor_leverage > b.floor_leverage end
        return a.expected_profit > b.expected_profit
    end)
    for _, op in ipairs(picks) do
        if not done[op.key] and op.max_unit_price <= left then return { op } end
    end
    return {}
end

-- 分解套利：按分解表和当前材料价，找"买来分解再卖材料"划算的绿装。priceOf = {材料ID = 最低价}
local DE = data.de
local function LiveDE(list, priceOf)
    if not DE then return 0 end
    local instant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
    local cheapest = {}
    for _, e in ipairs(list) do
        if not DE.excluded[e.id] then
            local k = e.id .. ":" .. e.ilvl
            if not cheapest[k] or e.price < cheapest[k].price then cheapest[k] = e end
        end
    end
    local out = {}
    for _, e in pairs(cheapest) do
        local _, _, _, _, _, classID = instant(e.id)
        local b
        if classID == 2 or classID == 4 then
            for _, br in ipairs(DE.brackets) do
                if e.ilvl >= br.lo and e.ilvl <= br.hi then b = br break end
            end
        end
        if b then
            local p = classID == 2 and b.weapon or b.armor
            local ys = { { b.dust, p[1], b.dust_qty }, { b.ess, p[2], b.ess_qty } }
            if b.shard ~= 0 and p[3] > 0 then ys[3] = { b.shard, p[3], 1 } end
            local net, best, main = 0, 0, ""
            for _, y in ipairs(ys) do
                local m, price = DE.mats[y[1]], priceOf[y[1]]
                if m and price and price > 0 and m.spd >= 5 then      -- 卖不动的材料按 0 算
                    local v = y[2] * y[3] * math.floor(math.floor(price * 0.97) * (1 - AH_CUT))
                    net = net + v
                    if v > best then best, main = v, (ItemInfo(y[1]) or m.name) end
                end
            end
            net = math.floor(net)
            local profit = net - e.price
            if net > 0 and profit >= RULE.min_unit_profit and profit / e.price >= RULE.min_roi then
                out[#out + 1] = { item_id = e.id, suffix_id = e.suffix, name = e.name or ItemInfo(e.id) or "", kind = classID == 2 and "武器" or "护甲",
                    level = e.ilvl, price = e.price, net = net, profit = profit, quantity = e.qty, main = main, verified = DE.verified[e.id] or false }
            end
        end
    end
    table.sort(out, function(a, b) return a.profit > b.profit end)
    deList = out
    return #out
end

-- 一次完整扫描之后：所有页签都用这次的数据在游戏内重算
function LiveAll()
    local S = ForeverQuantScan
    local prices = {}                    -- 全品类：物品ID -> {最低价, 在售}
    for _, e in ipairs(S.all or {}) do
        local p = prices[e.id]
        if not p then prices[e.id] = { price = e.price, qty = e.qty }
        else p.price, p.qty = math.min(p.price, e.price), p.qty + e.qty end
    end
    for id, p in pairs(prices) do livePrices[id] = p.price end      -- 钓鱼页估收益用
    ForeverQuantDB.keyLvl = ForeverQuantDB.keyLvl or {}             -- 拍卖行认的物品等级：快扫查蓝色武器时拼物品键要用
    for _, e in ipairs(S.all or {}) do if e.suffix == 0 and (e.ilvl or 0) > 0 then ForeverQuantDB.keyLvl[e.id] = e.ilvl end end
    local msg = {}
    if RULE then
        local total, afford = LiveCompute(S.list or {})
        msg[#msg + 1] = string.format("绿装错标 %d 条（本金内 %d）", total, afford)
        local priceOf = {}
        for id, p in pairs(prices) do priceOf[id] = p.price end
        msg[#msg + 1] = string.format("分解 %d 件", LiveDE(S.list or {}, priceOf))
    end
    if #recipes > 0 then ApplyRecipePrices(prices); msg[#msg + 1] = "配方价格已更新" end
    if #watches > 0 then ApplyWatchPrices(prices, true); msg[#msg + 1] = "常分解的货已更新" end
    offset = 0
    print("|cff55ccffFQ|r 全部页签已用这次扫描更新：" .. table.concat(msg, "，") .. "。")
    if not RULE then print("|cff55ccffFQ|r 插件里还没有筛选规则，绿装和分解没法在游戏内算：在电脑上跑一次 python3 -m quant gear 后重载一次即可。") end
end

-- 给测试用的入口：让外部脚本能拿同一份数据调这些计算，和电脑端的结果对比
ForeverQuantLive = { Compute = LiveCompute, DE = LiveDE, Get = function() return gearAll, gearBudget, deList end }

local function LiveRefresh(quiet)
    if not RULE then
        print("|cff55ccffFQ|r 插件里还没有筛选规则：先在电脑上跑一次 python3 -m quant gear，再 /reload。")
        return false
    end
    return ForeverQuantScan.StartGear(function(list)
        local total, afford, fresh = LiveCompute(list)
        lastSweepAt = GetTime()
        if ForeverQuantPeer then ForeverQuantPeer.Check(gearAll) end
        local T = ForeverQuantTrade
        if T then                      -- 你标过「要」的，重扫后又出现新挂单：直接去买（同一条挂单只买一次）
            for _, op in ipairs(gearAll) do
                if op.marked == "want" and Verdict(op) == "buy" and op.ikey and not (op.key and T.done[op.key]) then T.BuyNow(op) end
            end
            T.wantAfterScan = nil
        end
        if ForeverQuantTrade and ForeverQuantTrade.on then
            local n = ForeverQuantTrade.Enqueue()
            if n > 0 then print(string.format("|cff55ccffFQ|r 自动买入：%d 条新的进了买入队列。", n)) end
        end
        if fresh > 0 then
            print(string.format("|cff55ccffFQ|r |cff40ff40发现 %d 条新的错标单|r（共 %d 条，本金内 %d 条）。", fresh, total, afford))
            if PlaySound then pcall(PlaySound, (SOUNDKIT and SOUNDKIT.RAID_WARNING) or 8959, "Master") end
        elseif not quiet then
            print(string.format("|cff55ccffFQ|r 绿装错标已刷新：共 %d 条，本金内 %d 条。", total, afford))
        end
        if frame:IsShown() then Refresh() end
    end, quiet)
end

local btnAuto = StyleToggle(CreateFrame("Button", nil, frame))
btnAuto:SetSize(160, 20); btnAuto:SetPoint("BOTTOMRIGHT", -230, 8)      -- 和另外两个自动开关排在一起：扫货 → 买入 → 上架
btnAuto:SetScript("OnClick", function()
    autoOn = not autoOn
    if autoOn then
        autoPausedSaid = false
        if LiveRefresh(false) then autoNextAt = GetTime() + AUTO_INTERVAL else autoNextAt = GetTime() + 5 end
    end
    Refresh()
end)
btnAuto:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("自动扫货", 0.33, 0.8, 1)
    GameTooltip:AddLine(string.format("打开后，拍卖行开着时每一轮忙完 %d 秒后开始下一轮。大多数轮次是「快扫」：只查偏好池里那一百件以内——最好卖的绿装（我们卖出过、少流拍的优先，按新规则到过二星以上才算）和最好卖的蓝装（最多 40 把）；每 1 分钟做一次全量。按钮上会写当前在做什么。", AUTO_INTERVAL), 1, 1, 1, true)
    GameTooltip:AddLine("出现新的错标单时会响一声并在聊天栏提示，新的那几条前面有「新」标记。", 1, 1, 1, true)
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("只更新「绿装捡漏」这一张表。其他表用右上角的「扫描整个拍卖行」。", 0.7, 0.7, 0.7, true)
    GameTooltip:Show()
end)
btnAuto:SetScript("OnLeave", function() GameTooltip:Hide() end)

local btnNow = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
btnNow:SetSize(84, 22); btnNow:SetPoint("TOPLEFT", 710, ROW2)       -- 2026-12-01：原来在 632，压在「经营总览」页签（622 ~ 702）上
btnNow:SetText("现在重扫")
btnNow:SetScript("OnClick", function()
    if LiveRefresh(false) and autoOn then autoNextAt = GetTime() + AUTO_INTERVAL end
end)

local autoFrame = CreateFrame("Frame")      -- 面板关着也要计时，所以单独一个框架
local autoTick = 0
autoFrame:SetScript("OnUpdate", function(_, elapsed)
    autoTick = autoTick + elapsed
    if autoTick < 1 then return end
    autoTick = 0
    local ahOpen = AuctionHouseFrame and AuctionHouseFrame:IsShown()
    if ahOpen and ForeverQuantTrade and ForeverQuantTrade.ControlTick then ForeverQuantTrade.ControlTick(autoOn) end
    if autoOn then
        if not ahOpen then
            if not autoPausedSaid then
                autoPausedSaid = true
                print("|cff55ccffFQ|r 拍卖行关了，自动扫货先停着；重新打开拍卖行会继续。")
            end
        else
            autoPausedSaid = false
            local busy = ForeverQuantTrade and ForeverQuantTrade.state ~= "idle"                -- 正在买
                or (ForeverQuantPeer and ForeverQuantPeer.Busy())                               -- 正在查同款
                or (ForeverQuantTrade and #ForeverQuantTrade.queue > 0)                         -- 还有排队没买的
                or (ForeverQuantPool and ForeverQuantPool.Busy())                               -- 快扫还没查完
                or (ForeverQuantTrade and ForeverQuantTrade.backlog)                            -- 包里积压多：先上架
            if ForeverQuantScan.running or busy then
                autoNextAt = math.max(autoNextAt, GetTime() + AUTO_INTERVAL)                    -- 间隔从"忙完"算起，不抢买入和查价的时间
            elseif GetTime() >= autoNextAt then
                autoNextAt = GetTime() + AUTO_INTERVAL
                -- 快扫只能看已认识的货。持久化全量行情超过 4 小时就先只读刷新全表；
                -- 否则分析端到 6 小时会把整页绿装建议当成过期而清空（2026-12-20 实际发生）。
                local scanAge = time() - (tonumber(ForeverQuantDB.lastScanAt) or 0)
                if scanAge >= 4 * 3600 and time() >= (tonumber(ForeverQuantDB.autoFullTryAt) or 0) then
                    ForeverQuantDB.autoFullTryAt = time() + 300
                    print(string.format("|cff55ccffFQ|r 全量行情已 %.1f 小时未刷新，自动重扫一遍（只读，不买卖）；扫完会重新算绿装建议。", scanAge / 3600))
                    ForeverQuantScan.Start()
                -- 该全量了（或者池子还是空的）就全量，否则只快扫高概率池
                elseif not lastSweepAt or GetTime() - lastSweepAt >= SWEEP_EVERY or not (ForeverQuantPool and ForeverQuantPool.Start()) then
                    LiveRefresh(true)
                end
            end
        end
    end
    if frame:IsShown() then
        local A = ForeverQuantAction
        local online = A and A.Online and A.Online()
        title:SetText(string.format("ForeverQuant  |cffaaaaaa%s|r   电脑端程序：%s", data.market or "",
            online and "|cff40ff40已连上|r" or (A and A.key and "|cffff6060没连上（自动功能都不会动）|r" or "|cffaaaaaa没有可用的按键|r")))
        if autoOn then
            local left = math.max(0, math.floor(autoNextAt - GetTime()))
            local P, T, txt = ForeverQuantPool, ForeverQuantTrade, nil
            if not ahOpen then txt = "未开拍卖行"
            elseif ForeverQuantScan.running then txt = "全量"
            elseif P and P.fav then txt = "快扫 批量"
            elseif P and P.Busy() then txt = string.format("快扫 细查剩%d", #P.queue)
            elseif ForeverQuantPeer and ForeverQuantPeer.Busy() then txt = "查同款"
            elseif T and (T.state ~= "idle" or #T.queue > 0) then txt = "买入中"
            else txt = string.format("%d秒", left) end
            btnAuto:Set(true, "自动扫货 " .. txt)
        else
            btnAuto:Set(false, "自动扫货")
        end
    end
end)

-- 面板右下角：自动开关，只在对应的场景里出现。实际干活的是电脑上的 agent，这里只是告诉它该做什么。
local modeFish, modeSnipe, modePress
ForeverQuantModes = {}        -- 具体做什么在文件后面填进来
-- 掉落配方这一行现在值不值得进（和电脑端 blue.judge 同一个口径）：现价不高于进货线、按平时的价卖扣完抽成还赚一成半以上 = 可以进
ForeverQuantModes.RecipeJudge = function(r)
    local typ, low, now = r.typ or 0, r.low or 0, r.min_price or 0
    r.net = math.floor(typ * (1 - AH_CUT)) - now
    local spd = math.min(math.max(r.sold_per_day or 0, 0), 20)
    if now <= 0 then r.vtext, r.vkey = "|cff555555没货|r", -1
    elseif r.net >= now * 0.15 and now <= low then r.vtext, r.vkey = "|cff40ff40可以进|r", 2e9 + r.net * spd
    elseif r.net >= now * 0.15 then r.vtext, r.vkey = "|cff55ccff偏低|r", 1e9 + r.net * spd
    else r.vtext, r.vkey = "|cff808080等|r", r.net end
end
for _, r in ipairs(recipes) do ForeverQuantModes.RecipeJudge(r) end
local function ModeButton(xFromRight, w, onClick, tip)
    local b = StyleToggle(CreateFrame("Button", nil, frame))
    b:SetSize(w, 20); b:SetPoint("BOTTOMRIGHT", -xFromRight, 8)
    b:SetScript("OnClick", onClick)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP"); GameTooltip:AddLine(tip, 1, 1, 1, true); GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return b
end
modeFish = ModeButton(10, 100, function() ForeverQuantModes.Fish() end,
    "开始或停止自动钓鱼。电脑端程序听到水花声替你收竿；背包满、死亡、掉线会自动停。")
modeSnipe = ModeButton(120, 100, function() ForeverQuantModes.Snipe() end,
    "打开后：「绿装捡漏」里「建议」一栏是「买」的货，就去核对实时挂单，价格没变就排队等买；买到的货到包里后排队等上架。每一笔由电脑端程序按一次动作键成交；电脑端程序没连上时要你自己按。")
modePress = ModeButton(10, 100, function() ForeverQuantModes.Press() end,
    "打开后：背包里待上架的货，查好同款价就由电脑端程序自动挂出去。关着时要你点「挂出」按钮，一次一件。")
-- 蓝装捡漏有自己的三个开关和一个预算框，只在「蓝装捡漏」页显示；绿装那三个开关在这一页不显示。两边互不相干。
ForeverQuantModes.blueScanBtn = ModeButton(230, 160, function() ForeverQuantModes.BlueToggle("scan") end,
    "蓝装自己的扫货循环：拍卖行开着时每 30 秒把 40 级以下的蓝色武器扫一遍（一次查询），更新这张表的现价，低于买入线的再细查全部挂单。和绿装的「自动扫货」无关。重载后默认关。")
ForeverQuantModes.blueBuyBtn = ModeButton(120, 100, function() ForeverQuantModes.BlueToggle("buy") end,
    "打开后，这张表里「建议」是「买」的蓝武会自动买，受左边的预算和各档的单把上限限制；控价的货在收货线以下也会收。和绿装的「自动买入」无关。重载后默认关。")
ForeverQuantModes.bluePostBtn = ModeButton(10, 100, function() ForeverQuantModes.BlueToggle("post") end,
    "打开后，背包里的蓝武（这边自动买进的、控价的货）查好价就自动挂出去；只挂蓝武，绿装的待上架不动。和绿装的「自动上架」无关。重载后默认关。")
ForeverQuantModes.blueBudget = CreateFrame("EditBox", nil, frame, "InputBoxTemplate")
do
    local e = ForeverQuantModes.blueBudget
    e:SetSize(44, 20); e:SetPoint("BOTTOMRIGHT", -420, 8)
    e:SetAutoFocus(false); e:SetNumeric(true); e:SetMaxLetters(4)
    e.label = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    e.label:SetPoint("RIGHT", e, "LEFT", -8, 0); e.label:SetText("蓝装预算")
    e.unit = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    e.unit:SetPoint("LEFT", e, "RIGHT", 4, 0); e.unit:SetText("金")
    e.Commit = function(self)
        local g = tonumber(self:GetText() or "")
        if g and g >= 0 then ForeverQuantPool.SetBudget(g) end
        self:ClearFocus()
        Refresh()
    end
    e:SetScript("OnEnterPressed", e.Commit)
    e:SetScript("OnEscapePressed", function(self) self:ClearFocus(); Refresh() end)
    e:SetScript("OnEditFocusLost", function(self) local g = tonumber(self:GetText() or ""); if g and g >= 0 then ForeverQuantPool.SetBudget(g) end end)
    e:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("蓝装扫货预算（金）", 0.33, 0.8, 1)
        GameTooltip:AddLine("填一个数，回车生效，会记住。自动买进、还没卖掉的蓝武按买入成本合计不超过这个数；卖掉一把就放出对应的额度。", 1, 1, 1, true)
        GameTooltip:AddLine("按档分：C 档合计不超过预算的 1/6，B + C 不超过一半，其余归 A 档。你手动点「买」的和控价的货不占预算。填 0 = 不自动买。", 0.7, 0.7, 0.7, true)
        GameTooltip:Show()
    end)
    e:SetScript("OnLeave", function() GameTooltip:Hide() end)
end
ForeverQuantModes.autoBtn, ForeverQuantModes.scanning = btnAuto, function() return autoOn end
ForeverQuantModes.allBtn = MakeButton("鬼子进村", 0, 90, function() ForeverQuantModes.All() end)       -- 左下角的普通按钮：没全开就全开，全开着就全关
do    -- 「去取信 / 停下」：和 /fq walk go、/fq walk stop 一样（玩家 2026-12-06 要的按钮）。闲着时点 = 现在就走一趟；正在走时点 = 停下
    local b = MakeButton("去取信", 0, 70, function()
        local W = ForeverQuantWalk
        if W and W.Slash then W.Slash((W.Busy and W.Busy() or W.rec) and "stop" or "go") end
    end)
    b:ClearAllPoints(); b:SetPoint("BOTTOMLEFT", 106, 7)
    ForeverQuantModes.walkBtn, b.tick = b, 0
    b:SetScript("OnUpdate", function(self, elapsed)
        self.tick = self.tick + elapsed
        if self.tick < 0.3 then return end
        self.tick = 0
        local W = ForeverQuantWalk
        local busy = W and ((W.Busy and W.Busy()) or W.rec)
        local t = busy and "|cffff6060停下|r" or "去取信"
        if self.shown ~= t then self.shown = t; self:SetText(t) end
    end)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("去取信 / 停下", 0.33, 0.8, 1)
        GameTooltip:AddLine("闲着时点：角色现在就按录好的路线走去信箱取信，再走回拍卖师（同 /fq walk go）。正在走时点：马上停下、松开按键（同 /fq walk stop）。", 1, 1, 1, true)
        GameTooltip:AddLine("路线没录过要先开着拍卖行 /fq walk rec 录一遍。", 0.7, 0.7, 0.7, true)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
end
do
    local b = ForeverQuantModes.allBtn
    b:ClearAllPoints(); b:SetPoint("BOTTOMLEFT", 10, 7)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("一键全开：绿装的自动扫货、自动买入、自动上架，蓝装的扫货、买入、上架，大宗，自动取信，全部打开。全都开着的时候再点一次 = 全部关掉。各开关原来的规矩和上限都不变（蓝装照样受预算限制）。", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
end
VIEWS.tod.toggle = ModeButton(10, 100, function()
    if not ForeverQuantGoods then return end
    ForeverQuantGoods.Toggle()
    if frame.Relayout then frame.Relayout() end
end, "大宗货里明显标错价的那几件，自动买下来、按正常价挂回去。只做把握大的：最便宜的一小批（不超过 100 件）比正常价位便宜四成以上，转手扣抽成还净赚三成以上，而且电脑端的模型认得这件货、没在跌。单次最多 5 金、压货合计最多 20 金（/fq goods 能改）。买到的货走邮箱，取回背包后自动挂，只挂这次买的件数。开着时每 10 分钟扫一次大宗货。「鬼子进村」会一起打开它。")
VIEWS.tod.toggle:Hide()
-- 买卖页上另外两个开关：大宗（和「大宗套利」页那个是同一个开关）、自动取信（= /fq walk on | off）
ForeverQuantModes.goodsBtn = ModeButton(400, 66, function()
    if ForeverQuantGoods then ForeverQuantGoods.Toggle() end
    if frame:IsShown() then Refresh() end
end, "大宗货的自动买卖（和「大宗套利」页的「大宗捡漏」是同一个开关）：明显标错价的买下来按正常价挂回去；低价段整段买下挂到厚价位下面。价格在跌的不买。上限用 /fq goods 改。「鬼子进村」会一起开关它。")
ForeverQuantModes.walkBtn = ModeButton(470, 96, function()
    if ForeverQuantWalk then ForeverQuantWalk.Slash(ForeverQuantModes.walking() and "off" or "on") end
    if frame:IsShown() then Refresh() end
end, "自动取信：拍卖行开着、手上没活、有新信、离上一趟够久时，角色自己走到信箱取信再走回来（路线用 /fq walk rec 录）。开着它，绿装只挂 2 小时（保证金是 8 小时的四分之一），流拍的靠它取回来按新行情重挂；关了就退回挂 8 小时。关掉只是不再出发，正在走的那一趟用 /fq walk stop 停。「鬼子进村」会一起开关它。")
ForeverQuantModes.walking = function() return (ForeverQuantDB and ForeverQuantDB.walk and ForeverQuantDB.walk.on) and true or false end
ForeverQuantModes.sweepBtn = ModeButton(570, 110, function() ForeverQuantModes.Sweep() end,
    "默认开着。上架查同款价时，如果最便宜的一两件明显是标错的（比后面的同款便宜一半以上），不跟着它压价，直接买下来，买到的一起挂。关掉后只贴着同款最低价挂，不买。")

for i = 1, NCOL do
    local h = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    h:SetJustifyH("LEFT"); headers[i] = h
end

-- 把表头和每一行画出来。也是因为 Lua 5.1 的 60 个外部变量上限，从主刷新函数里拆出来的。
frame.DrawRows = function(view, list)
    local extraW = math.max(0, (frame.curW or WIDTH) - WIDTH)          -- 窗口拉宽出来的部分全给最后一列
    for i = 1, NCOL do
        local c = view.cols[i]
        if c then
            headers[i]:ClearAllPoints(); headers[i]:SetPoint("TOPLEFT", c[2], -122)
            headers[i]:SetWidth(c[3] + (i == #view.cols and extraW or 0)); headers[i]:SetText(c[1]); headers[i]:Show()
        else
            headers[i]:Hide()
        end
    end
    for i = 1, ROWS do
        local r, op = rows[i], list[i + offset]
        if op then
            for j = 1, NCOL do
                local c, fs = view.cols[j], r.cells[j]
                if c then
                    fs:ClearAllPoints(); fs:SetPoint("LEFT", c[2], 0); fs:SetWidth(c[3] + (j == #view.cols and extraW or 0))
                    fs:SetText(c[4](op)); fs:Show()
                else
                    fs:Hide()
                end
            end
            r.op = op; r:SetWidth((frame.curW or WIDTH) - 84); r:Show()
            r.nav:ClearAllPoints()
            if mode == "gear" or mode == "blue" then    -- 标注 / 买入按钮放行首，好点
                r.nav:SetSize(44, ROW_H - 2); r.nav:SetPoint("TOPLEFT", 8, r.navY)
            else
                r.nav:SetSize(60, ROW_H - 2); r.nav:SetPoint("TOPLEFT", (frame.curW or WIDTH) - 76, r.navY)
            end
            if mode == "gear" then
                r.nav:SetText(op.marked == "want" and string.format("|cff40ff40要%.1f|r", op.wantGap or 0) or (op.marked == "no" and "|cffff6060不要|r" or "|cff808080标|r"))
                r.nav:Show()
            elseif mode == "clearance" and not op.note then
                r.nav:SetText(op.hasOverride and "改低价" or "设低价"); r.nav:Show()
            elseif mode == "ledger" and (op.status == "held" or op.status == "used") then
                r.nav:SetText(op.status == "held" and "不卖了" or "|cff40ff40再上架|r"); r.nav:Show()
            elseif mode == "blue" and not op.head and not op.heldRow and ((op.now or 0) > 0 or (ForeverQuantTrade.cur and ForeverQuantTrade.cur.blueRow == op)) then
                local T = ForeverQuantTrade
                local busy = (T.cur and T.cur.blueRow == op)
                for _, q in ipairs(T.queue or {}) do if q.blueRow == op then busy = true end end
                r.nav:SetText(busy and "|cffffd040…|r" or "|cff40ff40买|r"); r.nav:Show()
            elseif mode == "recipe" then                              -- 左键买现在最便宜的那张；右键定收购价
                r.nav:SetText((op.min_price or 0) > 0 and "|cff40ff40买|r" or "|cff808080收|r"); r.nav:Show()
            elseif mode == "fish" and op.kind == "fish" then
                local junk = ForeverQuantDB.junk and ForeverQuantDB.junk[op.item_id]
                r.nav:SetText(junk and "|cffff6060会扔|r" or "保留")
                r.nav:Show()
            elseif mode == "watch" then
                local n = BagCount(op.item_id)
                if auto and auto.itemId == op.item_id then
                    r.nav:SetText("|cffff6060停止|r 剩" .. n)
                else
                    r.nav:SetText(n > 0 and ("分解 x" .. n) or "包里没有")
                end
                r.nav:Show()
            else
                r.nav:Hide()
            end
        else
            r.op = nil; r:Hide(); r.nav:Hide()
        end
    end
end

-- 「蓝装捡漏」页的内容单独算（返回 行列表, 副标题）。放在刷新函数外面，是因为游戏用的 Lua 5.1 规定一个函数最多引用 60 个外部变量，
-- 主刷新函数已经到顶了：再往里加东西，整个插件就加载不了。
VIEWS.blue.Build = function()
    local B, P, T = data.blue, ForeverQuantPool, ForeverQuantTrade
    local ORDER = { buy = 1, look = 2, check = 3, full = 4, flop = 4, new = 4, wait = 5, off = 6, none = 7 }
    local TEXT = { new = "|cffaaaaaa待卖出|r", flop = "|cffff8040流拍多|r", buy = "|cff40ff40买|r", look = "|cff55ccff值得看|r", check = "|cffffd040待细查|r", full = "|cffaaaaaa同款仓位满|r",
                   wait = "|cff808080等|r", off = "|cff555555不盯|r", none = "|cff555555没货|r" }
    local out, nBuy, nBuyArmor, nBuyEpic = {}, 0, 0, 0
    local armorPage, epicPage = VIEWS.blue.Armor(), VIEWS.blue.Epic()  -- 蓝武 / 蓝甲 / 紫装（紫武+紫甲）三页；三类买数都要算给页签
    local U, kindOf, epicOf, nEpicTotal = (armorPage or epicPage) and "件" or "把", {}, {}, 0
    local scanned = next(livePrices) ~= nil
    for _, r in ipairs(B and B.items or {}) do
        kindOf[r.name] = r.armor and true or false
        epicOf[r.name] = r.epic and true or false
        if r.epic then nEpicTotal = nEpicTotal + 1 end
        if P and P.blueLive then                         -- 蓝装这边自己扫到的：最新
            local e = P.blueLive[r.item_id]
            r.now, r.nowQty = e and e.price or 0, e and e.qty or 0
        else
            r.now, r.nowQty = scanned and (livePrices[r.item_id] or 0) or r.cur, nil
        end
        local op = P and P.blueOps and P.blueOps[r.item_id]
        if op and op.max_unit_price ~= r.now then op = nil end          -- 细查过的那一单已经不是现在最便宜的了
        local ref = math.min(r.typ, r.recent or r.typ)                  -- 在跌的货按最近一天的价估
        r.tgt = op and op.target_unit_price or ref
        r.net = math.floor(r.tgt * (1 - AH_CUT)) - r.now
        r.gap = r.now > 0 and r.tgt / r.now or 0
        local v
        if r.now <= 0 then v = "none"
        elseif op then
            v = Verdict(op)
            if v ~= "buy" and v ~= "full" and v ~= "flop" and v ~= "new" then v = "look" end
        elseif not r.tier then v = "off"
        elseif T and T.Overstocked and T.Overstocked(r.name) then v = "full"
        elseif r.now <= (r.line or 0) then v = "check"                  -- 比行情站的买入线低，等这边细查它现在的全部挂单
        else v = "wait" end
        r.vcode, r.vtext = v, TEXT[v]
        local o = op and T and T.outcome and op.key and T.outcome[op.key]
        if o == "yes" then r.vtext = "|cff40ff40买到了|r" elseif o == "no" then r.vtext = "|cffff6060没买到|r" end
        if T and T.cur and (T.cur == op or T.cur.blueRow == r) then r.vtext = "|cffffd040买入中|r" end
        local mine, plan = 0, nil
        for _, h in ipairs(ForeverQuantDB.holdings or {}) do
            if h.name == r.name then mine = mine + 1; plan = plan or h.post or h.target end
        end
        r.whyLine = (mine > 0 and string.format("|cffffd040手里 %d %s待挂 %s|r · ", mine, U, SilverText(plan or 0)) or "")
            .. (op and op.reason and (op.reason .. " · ") or "")
            .. (r.who or "还没有面板数据") .. string.format(" · 日销 %.0f · 平时 %s%s", r.spd or 0, SilverText(r.typ),
                r.recent < r.typ * 0.85 and " |cffff6060↓|r" or (r.recent > r.typ * 1.15 and " |cff40ff40↑|r" or ""))
        if v == "buy" then
            if r.epic then nBuyEpic = nBuyEpic + 1
            elseif r.armor then nBuyArmor = nBuyArmor + 1
            else nBuy = nBuy + 1 end
        end
        local isEpic = r.epic and true or false
        if epicPage then
            if isEpic then out[#out + 1] = r end
        elseif not isEpic and (r.armor and true or false) == armorPage then out[#out + 1] = r end
    end
    table.sort(out, function(a, b)
        if ORDER[a.vcode] ~= ORDER[b.vcode] then return ORDER[a.vcode] < ORDER[b.vcode] end
        if a.gap ~= b.gap then return a.gap > b.gap end
        return a.item_id < b.item_id
    end)
    data.blueRows, data.blueBuyN, data.armorBuyN, data.epicBuyN = out, nBuy, nBuyArmor, nBuyEpic
    -- 第一段：我持有的蓝武，一种一行（在挂的、待挂的都算，手动买的、自动扫的、控价的都在这儿）
    local byName, info = {}, {}
    for _, r in ipairs(out) do info[r.name] = r end
    local Lg = ForeverQuantLedger
    if Lg and Lg.Build then
        Lg.Build()
        -- 账上"买了没挂"的只认真在手里的（背包里的 + 待上架名单上的），和经营总览同一个口径：
        -- 账本配错时会留下早就不在手里的货（仇杀卖光后这里还显示"待挂 3 把、成本 6 金"）。
        local inHand = Lg.BagNames()
        for _, h in ipairs(ForeverQuantDB.holdings or {}) do if h.name then inHand[h.name] = (inHand[h.name] or 0) + 1 end end
        for _, lr in ipairs(Lg.rows or {}) do
            local wantHeld = lr.name and (epicPage and epicOf[lr.name] or (not epicPage and not epicOf[lr.name] and kindOf[lr.name] == armorPage))
            if lr.name and Lg.IsBlue(lr.name) and wantHeld and (lr.status == "open" or lr.status == "held") then
                local q, full = lr.qty or 1, lr.qty or 1
                if lr.status == "held" then
                    q = math.min(q, inHand[lr.name] or 0)
                    inHand[lr.name] = (inHand[lr.name] or 0) - q
                end
                if q > 0 then
                    local e = byName[lr.name] or { listed = {}, pend = 0, cost = 0, n = 0, costN = 0 }
                    byName[lr.name] = e
                    if lr.status == "open" then e.listed[#e.listed + 1] = lr.price or 0 else e.pend = e.pend + q end
                    e.n = e.n + q
                    if lr.cost then e.cost, e.costN = e.cost + math.floor(lr.cost * q / full), e.costN + q end
                end
            end
        end
    end
    local heldRows, heldN, heldCost = {}, 0, 0
    for name, e in pairs(byName) do
        local r0 = info[name] or {}
        table.sort(e.listed)
        local plan
        for _, h in ipairs(ForeverQuantDB.holdings or {}) do if h.name == name then plan = plan or h.post or h.target end end
        local avg = e.costN > 0 and math.floor(e.cost / e.costN) or 0
        local sell = e.listed[1] or plan or r0.tgt or 0
        local show = {}
        for k, pz in ipairs(e.listed) do show[k] = SilverText(pz) end
        local ctl = T and T.Control and T.Control(name)
        heldRows[#heldRows + 1] = { heldRow = true, item_id = r0.item_id, name = name, tier = r0.tier, need = r0.need, who = r0.who, why = r0.why,
            now = avg, tgt = sell, net = avg > 0 and (math.floor(sell * (1 - AH_CUT)) - avg) or 0, gap = avg > 0 and sell / avg or 0,
            vtext = (#e.listed > 0 and string.format("|cffffd040在挂 %d|r", #e.listed) or "") .. (e.pend > 0 and string.format("%s|cff55ccff待挂 %d|r", #e.listed > 0 and " " or "", e.pend) or ""),
            whyLine = (ctl and "|cffff8000控价|r · " or "")
                .. (#e.listed > 0 and ("挂着 " .. table.concat(show, " / ")) or "还没挂")
                .. (e.pend > 0 and string.format(" · 待挂 %d %s%s", e.pend, U, plan and ("（计划 " .. SilverText(plan) .. "）") or "") or "")
                .. ((r0.now or 0) > 0 and string.format(" · 市场最低 %s×%d", SilverText(r0.now), r0.nowQty or 0) or " · 市场上没别的货"),
            sortKey = e.cost }
        heldN, heldCost = heldN + e.n, heldCost + e.cost
    end
    table.sort(heldRows, function(a, b) if a.sortKey ~= b.sortKey then return a.sortKey > b.sortKey end return (a.name or "") < (b.name or "") end)
    -- 第二段：扫到的低价货；第三段：其余盯着的
    local deals, rest = {}, {}
    for _, r in ipairs(out) do
        if r.vcode == "buy" or r.vcode == "look" or r.vcode == "check" then deals[#deals + 1] = r else rest[#rest + 1] = r end
    end
    local list = {}
    list[#list + 1] = { head = string.format("|cffffd040▼ 我持有的|r  %d 种 %d %s，成本合计 %s%s", #heldRows, heldN, U, SilverText(heldCost), #heldRows == 0 and (epicPage and "（现在手里没有紫装）" or (armorPage and "（现在手里没有蓝色防具）" or "（现在手里没有蓝武）")) or "") }
    for _, r in ipairs(heldRows) do list[#list + 1] = r end
    list[#list + 1] = { head = string.format("|cff40ff40▼ 扫到的低价货|r  %d 条%s", #deals, #deals == 0 and "（现在没有；开着「蓝装扫货」会一直盯）" or "") }
    for _, r in ipairs(deals) do list[#list + 1] = r end
    -- 第三段：架上能买的全部蓝武（一张平铺的表，和下面按职业的那张并存；玩家 2026-11-17 要的）。标题点一下收起 / 展开，默认展开。
    -- 现在没货的另收一行，默认收起。
    ForeverQuantDB.blueOpen = ForeverQuantDB.blueOpen or {}
    local shelf, gone = {}, {}
    for _, r in ipairs(rest) do
        if (r.now or 0) > 0 then shelf[#shelf + 1] = r else gone[#gone + 1] = r end
    end
    local hideShelf, showGone = ForeverQuantDB.blueOpen.shelfHide, ForeverQuantDB.blueOpen.gone
    list[#list + 1] = { head = string.format("%s |cffaaaaaa架上能买的|r  %d %s", hideShelf and "|cff808080▶|r" or "|cffffd040▼|r", #shelf, U), toggle = "shelfHide",
                        headNote = "|cffaaaaaa现在拍卖行有货、还没到买入线的（等 / 同款仓位满 / 不盯）。点标题收起|r" }
    if not hideShelf then for _, r in ipairs(shelf) do list[#list + 1] = r end end
    list[#list + 1] = { head = string.format("%s |cff808080现在没货的|r  %d %s", showGone and "|cffffd040▼|r" or "|cff808080▶|r", #gone, U), toggle = "gone" }
    if showGone then for _, r in ipairs(gone) do list[#list + 1] = r end end
    -- 第四段：按职业看。每个职业一行标题（点一下展开 / 收起），下面按等级段、用法列出最好的几把蓝武；
    -- 能交易的（带现价，能点「买」）和不能交易的（副本 / 任务 / 商人，写着来源）按同一个分数排在一起，看得出拍卖行那把值不值。
    local byId = {}
    for _, r in ipairs(out) do byId[r.item_id] = r end
    local open = ForeverQuantDB.blueOpen
    if B and B.guide and not armorPage and not epicPage then  -- 按职业整理的那张表只有武器的（防具页和紫装合并页没有）
        list[#list + 1] = { head = "|cffaaaaaa▼ 按职业看|r（点职业名展开）", headNote = "|cffaaaaaa各等级段、各种用法最好的几把；「不可交易」的是副本 / 任务 / 商人给的，和拍卖行的放一起比。开头的数字是分数|r" }
        data.blueGuideCache = data.blueGuideCache or {}
        for _, c in ipairs(B.guide) do
            list[#list + 1] = { head = string.format("  %s |cffffd040%s|r", open[c.cls] and "|cffffd040▼|r" or "|cff808080▶|r", c.cls), toggle = c.cls }
            if open[c.cls] then
                for _, b in ipairs(c.bands) do
                    for _, ro in ipairs(b.roles) do
                        list[#list + 1] = { head = string.format("    |cff55ccff%s|r %s", b.band, ro.role),
                                            headNote = string.format("|cff808080需要等级 %d-%d 的 · 按%s从高到低|r", b.lo, b.hi, ro.unit) }
                        for _, it in ipairs(ro.items) do
                            -- 行对象跨刷新沿用同一个：「买」按钮靠"是不是同一行"防重复下单
                            local ck = c.cls .. "|" .. b.band .. "|" .. ro.role .. "|" .. it.id
                            local m, g = byId[it.id], data.blueGuideCache[ck] or {}
                            data.blueGuideCache[ck] = g
                            g.guide, g.bop, g.item_id, g.name, g.now, g.nowQty, g.vtext, g.market = true, it.bop, it.id, it.name, 0, nil, "", nil
                            if m and not it.bop then                       -- 拍卖行有行情的：价格、建议、「买」按钮都沿用那一行的
                                for k, v in pairs(m) do g[k] = v end
                                g.guide, g.market = true, true
                            end
                            g.whyLine = string.format("|cffffffff%s|r %s", tostring(it.score), it.txt)
                                .. (it.src ~= "" and (" · " .. it.src) or (it.bop and " · 来源没记录" or ""))
                                .. (it.pick ~= "" and (" · |cff40ff40" .. it.pick .. "|r") or "")
                            list[#list + 1] = g
                        end
                    end
                end
            end
        end
    end
    data.blueList = list
    local sp, BG = P.BlueSpent(), P.Budget()
    local nKind = 0
    for _, r in ipairs(out) do if r.tier then nKind = nKind + 1 end end
    -- 重载后还没扫过现价时 P.blueWatchN 是 0；这时至少显示电脑端给出的候选数，
    -- 别让已经有几百行蓝装数据的页面看起来像「蓝装一共 0」。
    local totalWatch = P.blueWatchN or 0
    if totalWatch <= 0 then totalWatch = #out end
    local subtitle
    if B then
        local priceSrc = P.blueLive and ("是 " .. Age(P.blueLiveAt) .. "扫的") or "来自电脑端（开「蓝装扫货」或点「刷新现价」）"
        if epicPage then
            subtitle = string.format("紫装捡漏（紫色武器和紫色防具合并；开关和预算与蓝装共用）· 盯 %d 件（紫装一共 %d）· 现价%s · 预算 %s，已压 %s（A %s / B %s / C %s）",
                nKind, nEpicTotal, priceSrc, SilverText(BG.total), SilverText(sp.all), SilverText(sp.A), SilverText(sp.B), SilverText(sp.C))
        elseif armorPage then
            subtitle = string.format("蓝甲捡漏（蓝色防具；指数是新做的，最多给到 B 档；开关和预算与蓝武共用）· 盯 %d 件（蓝装一共 %d）· 现价%s · 预算 %s，已压 %s（A %s / B %s / C %s）",
                nKind, totalWatch, priceSrc, SilverText(BG.total), SilverText(sp.all), SilverText(sp.A), SilverText(sp.B), SilverText(sp.C))
        else
            subtitle = string.format("蓝武捡漏（实验区，和绿装分开扫、分开买、分开挂）· 盯 %d 把（蓝装一共 %d）· 现价%s · 预算 %s，已压 %s（A %s / B %s / C %s）",
                nKind, totalWatch, priceSrc, SilverText(BG.total), SilverText(sp.all), SilverText(sp.A), SilverText(sp.B), SilverText(sp.C))
        end
    else
        subtitle = "还没有蓝装/紫装的数据：电脑端下次分析时生成（或运行 python3 -m quant blue）。需要本机装了 DungeonsForeverGear 插件。"
    end
    return list, subtitle
end

function Refresh()
    local view = VIEWS[mode]
    local list = view.list()
    local A = ForeverQuantAction
    local online = A and A.Online and A.Online()
    title:SetText(string.format("ForeverQuant  |cffaaaaaa%s|r   电脑端程序：%s", data.market or "",
        online and "|cff40ff40已连上|r" or (A and A.key and "|cffff6060没连上（自动功能都不会动）|r" or "|cffaaaaaa没有可用的按键|r")))
    tabGear:SetText(string.format("绿装捡漏 (%d)", #gearBudget))
    tabRecipe:SetText(string.format("掉落配方 (%d)", #recipes))
    tabLedger:SetEnabled(mode ~= "ledger"); tabTod:SetEnabled(mode ~= "tod"); tabBiz:SetEnabled(mode ~= "biz"); VIEWS.clearance.tab:SetEnabled(mode ~= "clearance"); VIEWS.thin.tab:SetEnabled(mode ~= "thin"); VIEWS.blue.tab:SetEnabled(mode ~= "blue" or VIEWS.blue.Armor() or VIEWS.blue.Epic()); VIEWS.blue.tabArmor:SetEnabled(mode ~= "blue" or not VIEWS.blue.Armor()); VIEWS.blue.tabEpic:SetEnabled(mode ~= "blue" or not VIEWS.blue.Epic())
    tabDe:SetText(string.format("今天划算的 (%d)", #deList))
    tabWatch:SetText(string.format("我常分解的 (%d)", #watches))
    tabGear:SetEnabled(mode ~= "gear"); tabRecipe:SetEnabled(mode ~= "recipe"); tabDe:SetEnabled(mode ~= "de")
    tabWatch:SetEnabled(mode ~= "watch")
    local scene = SCENE[mode]
    sceneFish:SetEnabled(scene ~= "fish"); sceneDe:SetEnabled(scene ~= "de"); sceneTrade:SetEnabled(scene ~= "trade" or mode == "thin")
    for b, sc in pairs({ [tabGear] = "trade", [tabRecipe] = "trade", [tabLedger] = "trade", [tabTod] = "trade", [tabBiz] = "trade", [VIEWS.clearance.tab] = "trade", [VIEWS.thin.tab] = "trade", [VIEWS.blue.tab] = "trade", [VIEWS.blue.tabArmor] = "trade", [VIEWS.blue.tabEpic] = "trade", [tabDe] = "de", [tabWatch] = "de" }) do
        if sc == scene then b:Show() else b:Hide() end
    end
    -- 各场景自己的开关只在自己的页签里出现
    if mode == "gear" then btnNow:Show() else btnNow:Hide() end
    if scene == "trade" then btnAuto:Show() else btnAuto:Hide() end
    foot:Hide()        -- 底部那行说明放不下整句，去掉了；要点都在各按钮的鼠标提示里
    credit:SetText("")        -- 界面上不显示数据来源（用户决定）
    if scene == "fish" then modeFish:Show() else modeFish:Hide() end
    if scene == "trade" then modeSnipe:Show(); modePress:Show(); ForeverQuantModes.sweepBtn:Show() else modeSnipe:Hide(); modePress:Hide(); ForeverQuantModes.sweepBtn:Hide() end
    if scene == "trade" and mode ~= "blue" and mode ~= "tod" then ForeverQuantModes.goodsBtn:Show(); ForeverQuantModes.walkBtn:Show() else ForeverQuantModes.goodsBtn:Hide(); ForeverQuantModes.walkBtn:Hide() end
    if scene == "fish" then btnScan:Hide() else btnScan:Show() end
    if scene == "trade" then
        local text, can = "上架背包里的货", true
        if ForeverQuantModes.SellState then text, can = ForeverQuantModes.SellState() end
        btnSell:SetText(text); btnSell:SetEnabled(can)
        btnSell:Show()
        local n = #((ForeverQuantDB and ForeverQuantDB.holdings) or {})
        if n > 0 then btnClear:SetText(string.format("清空待上架 (%d)", n)); btnClear:Show() else btnClear:Hide() end
    else
        btnSell:Hide(); btnClear:Hide()
    end
    if mode == "watch" then btnWatch:Show() else btnWatch:Hide() end
    if mode == "gear" then
        btnAll:Hide()
    else
        btnAll:Hide()
    end
    if mode == "ledger" then
        btnLive:Hide()
        local sum = ForeverQuantLedger.Build(); list = ledgerRows
        sub:SetText(string.format("已卖出 %d 笔 · 净赚合计 %s（%d 笔缺买入价没算）· 平均 %s 卖掉 · 在售 %d · 流拍 %d%s",
            sum.sold, SilverText(sum.net), sum.noCost, sum.sold > 0 and Dur(sum.avgTook) or "-", sum.open, sum.expired,
            sum.bestHour and string.format(" · 卖出最多的时段 %02d 点（%d 笔）", sum.bestHour, sum.bestHourN) or ""))
        foot:SetText(string.format("只显示在手的货和最近一天了结的（最多 40 笔），共 %d 笔记录都算在上面的合计里。卖出和流拍靠系统消息，不在线时卖掉的上线后才记上。", #(ForeverQuantLedger.rows or {})))
    elseif mode == "clearance" then
        btnLive:Hide()
        list = ForeverQuantClearance.Rows()
        sub:SetText(ForeverQuantClearance.Summary())
        VIEWS.clearance.tab:SetText("滞销降价")
    elseif mode == "thin" then
        btnLive:Hide()
        list = ForeverQuantThin.Rows()
        sub:SetText(ForeverQuantThin.ShortStatus())
        foot:SetText("收筹期空盘不挂；出货期每SKU只露1件，按自己实卖影子价上浮挂高锚。卖一件升一档，流拍降一档；到手后按同款重新开下一轮。")
        VIEWS.thin.tab:SetText(ForeverQuantThin.TabText())
    elseif mode == "blue" then
        btnLive:Hide()
        local t
        list, t = VIEWS.blue.Build()
        sub:SetText(t)
    elseif mode == "biz" then
        btnLive:Hide()
        local S
        bizRows, S = ForeverQuantLedger.BizRows(); list = bizRows
        sub:SetText(string.format("资产 %s = 现金 %s + 货（按商店收购价）%s + 没到账的货款 %s + 押金 %s · 只统计买卖记录里记到的",
            SilverText(S.assets), SilverText(S.cash), SilverText(S.stock), SilverText(S.transit), SilverText(S.depHeld)))
    elseif mode == "tod" then
        btnLive:Hide()
        local a, b = VIEWS.tod.Texts()
        sub:SetText(a); foot:SetText(b)
    elseif mode == "fish" then
        btnLive:Hide()
        BuildFishRows(); list = fishRows
        local key = SpotHere()
        local x, y = PlayerXY()
        local sp = ForeverQuantDB.fish and ForeverQuantDB.fish.spots[key]
        local where = key .. (x and string.format("（%.0f, %.0f）", x, y) or "")
        if sp and sp.total > 0 then
            local value, perHour, valuePerHour = SpotStats(sp)
            sub:SetText(string.format("当前位置：%s · 这里已钓 %d 条 · %s · %s", where, sp.total,
                perHour and string.format("约 %.0f 条/小时", perHour) or "时间太短，还算不出速度",
                valuePerHour and ("估算每小时 " .. SilverText(valuePerHour)) or "每条平均 " .. SilverText(value / sp.total)))
        else
            sub:SetText("当前位置：" .. where .. " · 这里还没有记录")
        end
        foot:SetText("价格用最近一次扫描的拍卖行最低价（让 3%、扣抽成），和卖店价取高的。收益是按实际钓到的东西算的。")
    elseif mode == "recipe" then
        btnLive:Show()
        sub:SetText(string.format("价格：%s · 共 %d 种 · 滚轮翻页 · 只看掉落的配方（商人买得到的不跟）· 平时卖 = 一周最低价的中位，进货线 = 下四分位",
            liveAt and ("游戏内刷新于 " .. Age(liveAt)) or ("扫描于 " .. Age(data.prices_at)), #list))
        foot:SetText(ForeverQuantPool.RecipeState() .. " 行尾按钮：左键买现在最便宜的那张，右键定收购价（/fq bid 物品ID 金 [张数]）。")
    elseif mode == "watch" then
        btnLive:Hide()
        sub:SetText(string.format("价格：%s · 鼠标放到行上看材料明细和保本价 · 「止买线」= 买入价高过它，利润率就不到 15%% 了，别再买",
            watchLiveAt and ("游戏内刷新于 " .. Age(watchLiveAt)) or ("更新于 " .. Age(data.watch_at))))
        foot:SetText("这里是你固定反复买来分解的货。每行右侧按钮：把包里的这种物品全部自动分解（需要电脑端程序已连上）。")
    elseif mode == "de" then
        btnLive:Hide()
        sub:SetText(string.format("%s · 共 %d 件 · 有些物品游戏不允许分解，这里分辨不出来：没实测过的先只买一件试",
            liveGearAt and ("游戏内刷新于 " .. Age(liveGearAt)) or ("扫描于 " .. Age(data.prices_at)), #list))
        foot:SetText("打开拍卖行后点一行搜索。从最便宜的往上买，买到「止买线」为止。标「先试一件」的没实测过能否分解。")
    else
        btnLive:Hide()
        local P = ForeverQuantPool
        local quick = (P and P.doneAt) and string.format(" · 快扫 %d 秒前（%s %d 件%s，细查 %d，用时 %d 秒%s）", GetTime() - P.doneAt, P.how or "", P.n,
            ((P.nBlue or 0) > 0 and string.format("，其中蓝装 %d", P.nBlue) or "") .. (P.how == "偏好批量" and ("、有货 " .. (P.favSeen or 0) .. ((P.over or 0) > 0 and ("、偏好位外 " .. P.over) or "")) or "")
                .. (P.blueN and string.format("；另扫蓝武 %d 把", P.blueN) or ""), P.detail or 0, P.took or 0,
            (P.timeouts or 0) > 0 and ("，" .. P.timeouts .. " 件没回应") or "") or ""
        sub:SetText(string.format("全量%s%s · %s %d 条 · 鼠标放到行上看依据",
            liveGearAt and (" " .. Age(liveGearAt)) or ("（电脑端）" .. Age(data.prices_at)), quick,
            showAll and "全部" or "买得起的", #list))
        foot:SetText("点一行：去拍卖行搜这件。行首小按钮：左键标「要」、右键标「不要」。 Prices from AHledger")
    end
    local M = ForeverQuantModes
    modeFish:Set(M.fishing and M.fishing(), "自动钓鱼")
    modeSnipe:Set(M.sniping and M.sniping(), "自动买入")
    modePress:Set(M.pressing and M.pressing(), "自动上架")
    M.sweepBtn:Set(M.sweeping and M.sweeping(), "买断压价单")
    M.goodsBtn:Set(ForeverQuantGoods and ForeverQuantGoods.On(), "大宗")
    M.walkBtn:Set(M.walking(), "自动取信")
    if scene == "trade" then M.allBtn:Show() else M.allBtn:Hide() end
    VIEWS.blue.tab:SetText(string.format("蓝武捡漏 (%d)", data.blueBuyN or 0)); VIEWS.blue.tabArmor:SetText(string.format("蓝甲捡漏 (%d)", data.armorBuyN or 0)); VIEWS.blue.tabEpic:SetText(string.format("紫装捡漏 (%d)", data.epicBuyN or 0))
    VIEWS.thin.tab:SetText(ForeverQuantThin.TabText())
    if mode == "blue" then
        local P, T = ForeverQuantPool, ForeverQuantTrade
        -- 这一页只放蓝装自己的开关；绿装的收起来
        btnAuto:Hide(); modeSnipe:Hide(); modePress:Hide(); M.sweepBtn:Hide()
        local nextIn = T.blue.scan and math.max(0, math.floor((T.ctlScanAt or 0) - GetTime())) or nil
        M.blueScanBtn:Set(T.blue.scan, "蓝装扫货" .. ((P.bq and " 扫描中") or (nextIn and (" " .. nextIn .. "秒") or "")))
        M.blueBuyBtn:Set(T.blue.buy, "蓝装买入")
        M.bluePostBtn:Set(T.blue.post, "蓝装上架")
        M.blueScanBtn:Show(); M.blueBuyBtn:Show(); M.bluePostBtn:Show()
        local e = M.blueBudget
        if not (e.HasFocus and e:HasFocus() == true) then e:SetText(tostring(P.Budget().gold)) end
        e:Show(); e.label:Show(); e.unit:Show()
        VIEWS.blue.btn:SetText((P.pull or P.bq) and "刷新中……" or "刷新现价")
        VIEWS.blue.btn:SetEnabled(not (P.pull or P.bq))
        VIEWS.blue.btn:Show()
    else
        M.blueScanBtn:Hide(); M.blueBuyBtn:Hide(); M.bluePostBtn:Hide()
        M.blueBudget:Hide(); M.blueBudget.label:Hide(); M.blueBudget.unit:Hide()
        VIEWS.blue.btn:Hide()
    end
    if mode == "tod" then
        VIEWS.tod.btn:Show()
        VIEWS.tod.toggle:Set(ForeverQuantGoods and ForeverQuantGoods.On(), "材料买卖"); VIEWS.tod.toggle:Show()
    else
        VIEWS.tod.btn:Hide(); VIEWS.tod.toggle:Hide()
    end
    frame.DrawRows(view, list)
end

local function SearchAH(name)
    if not (name and AuctionHouseFrame and AuctionHouseFrame:IsShown()) then return false end
    return pcall(function()
        local bar = AuctionHouseFrame.SearchBar
        bar.SearchBox:SetText(name)
        bar:StartSearch()
    end)
end

for i = 1, 40 do                     -- 行按最多 40 行建好，实际显示几行看窗口有多高（ROWS）
    local r = CreateFrame("Button", nil, frame)
    r:SetSize(WIDTH - 84, ROW_H); r:SetPoint("TOPLEFT", 0, -140 - (i - 1) * ROW_H)
    r.nav = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    r.navY = -141 - (i - 1) * ROW_H
    r.nav:SetSize(60, ROW_H - 2); r.nav:SetPoint("TOPLEFT", WIDTH - 76, r.navY)
    r.nav:SetFrameLevel((tonumber(r:GetFrameLevel()) or 1) + 3)          -- 绿装页里它在行首、压在行上面，要保证点得到
    r.nav:SetText("导航")
    r.nav:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    r.nav:SetScript("OnEnter", function(self)
        if mode == "clearance" then
            GameTooltip:SetOwner(self, "ANCHOR_LEFT")
            GameTooltip:AddLine("滞销装备：手动设一口价", 1, 0.82, 0)
            GameTooltip:AddLine("左键：填金数（可带小数）设/改手动低价。清掉卖店停、挂失败停等拦截，按这个价重新挂；流拍回来继续用，直到右键恢复自动或卖完。", 1, 1, 1, true)
            GameTooltip:AddLine("在挂的会排队撤单（新价低于当前挂价才撤），取回后按新价重挂；撤单押金不退。右键：恢复自动定价。", 0.7, 0.7, 0.7, true)
            GameTooltip:Show()
            return
        end
        if mode == "blue" then
            GameTooltip:SetOwner(self, "ANCHOR_LEFT")
            GameTooltip:AddLine("买下这把武器现在最便宜的那一件", 0.25, 1, 0.25)
            GameTooltip:AddLine("买之前会核对实时挂单：价格没涨过这一行显示的现价才买。买到后记下计划挂价（贴着下一把的价，不超过这把平时的高位），并把这一行的现价换成下一把的价。", 1, 1, 1, true)
            GameTooltip:AddLine("每一笔由电脑端程序按一次动作键成交；没连上时要你自己按。", 0.7, 0.7, 0.7, true)
            GameTooltip:Show()
            return
        end
        if mode ~= "gear" then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("左键：要 —— 记下现在的差价倍数，这个倍数及以上的都买（星级不变）", 0.25, 1, 0.25)
        GameTooltip:AddLine("右键：不要（零星，沉到最后，不会自动买）", 1, 0.4, 0.4)
        GameTooltip:AddLine("再点一次同一个键取消。每次标注都会记一条校正记录。", 0.7, 0.7, 0.7, true)
        GameTooltip:Show()
    end)
    r.nav:SetScript("OnLeave", function() GameTooltip:Hide() end)
    r.nav:SetScript("OnClick", function(_, button)
        if not r.op then return end
        if mode == "gear" then
            SetMark(r.op, button ~= "RightButton")
            ApplyMarks(gearAll); ApplyMarks(gearBudget)
            local T = ForeverQuantTrade
            if T and r.op.marked == "want" then T.BuyNow(r.op) elseif T then T.Drop(r.op) end
            Refresh()
            return
        end
        if mode == "recipe" then
            if button == "RightButton" then ForeverQuantTrade.AskBid(r.op) else ForeverQuantTrade.BuyRecipeRow(r.op) end
            Refresh()
            return
        end
        if mode == "clearance" then
            if button == "RightButton" then ForeverQuantClearance.ClearLow(r.op)
            else ForeverQuantClearance.AskPrice(r.op) end
            Refresh()
            return
        end
        if button == "RightButton" then return end
        if mode == "ledger" then
            ForeverQuantModes.Relist(r.op)
            return
        end
        if mode == "blue" then
            ForeverQuantTrade.BuyBlueRow(r.op)
            Refresh()
            return
        end
        if mode == "watch" then
            StartAutoDE(r.op.item_id, r.op.name)       -- 正在跑的话就是停止
            return
        end
        if mode == "fish" then
            if r.op.kind == "fish" then ForeverQuantJunk.Toggle(r.op.item_id) end
            Refresh()
            return
        end
        Navigate(r.op); Refresh()
        frame:Hide()          -- 让开位置，不然会挡住地图；点小地图图标或输入 /fq 回来
    end)
    r.nav:Hide()
    r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    r.cells = {}
    for j = 1, NCOL do
        local fs = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetJustifyH("LEFT"); fs:SetWordWrap(false)
        r.cells[j] = fs
    end
    r:SetScript("OnEnter", function(self)
        local op = self.op
        if not op or not op.item_id or op.item_id == 0 then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetHyperlink(string.format("item:%d:0:0:0:0:0:%d", op.item_id, op.suffix_id or 0))
        if mode == "tod" and op.segs then
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine(op.value and ("估计当下价值 " .. VIEWS.tod.Plain(op.value) .. "：" .. op.valueSrc) or "估不出价值：这件货扫到的次数还不够", 1, 0.82, 0, true)
            for k, sg in ipairs(op.segs) do
                GameTooltip:AddLine(string.format("第 %d 段 %s%s ×%d，收到这段为止 %d 件 %s", k, VIEWS.tod.Plain(sg.lo), sg.hi > sg.lo and ("~" .. VIEWS.tod.Plain(sg.hi)) or "",
                    sg.qty, sg.cumQty, VIEWS.tod.Plain(sg.cumCost)), 0.4, 1, 0.4, true)
            end
            if op.m then VIEWS.tod.Tip(op.m) end
        end
        if mode == "blue" and op.why then            -- 需求指数的完整理由
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("需求指数 " .. Stars(op.need or 0) .. "  " .. (op.who or ""), 0.33, 0.8, 1)
            for line in string.gmatch(op.why .. " ## ", "(.-) ## ") do
                if line ~= "" then GameTooltip:AddLine(line, 1, 1, 1, true) end
            end
        end
        if mode == "watch" and op.yields then       -- 切页签的瞬间，鼠标下的行可能还是上一张表的数据
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("每次分解只出下面一种：", 0.4, 1, 0.4)
            for _, y in ipairs(op.yields) do
                GameTooltip:AddDoubleLine(string.format("%d%%  %s x%.1f", y.chance * 100 + 0.5, ItemInfo(y.id) or y.name, y.qty),
                    "现价 " .. Money(y.price), 1, 0.82, 0, 1, 1, 1)
            end
            -- 主要材料跌到多少还保本（其余材料价格不变）
            local k, other, coef = 0.97 * (1 - AH_CUT), 0, 0
            for _, y in ipairs(op.yields) do
                if y.id == op.main_id then coef = coef + y.chance * y.qty else other = other + y.chance * y.qty * y.price end
            end
            if coef > 0 then
                GameTooltip:AddLine(" ")
                GameTooltip:AddDoubleLine("按现价买，主要材料跌到多少就亏", Money(math.max(0, (op.min_price / k - other) / coef)), 1, 1, 1, 1, 1, 1)
            end
            GameTooltip:AddLine(string.format("建议每天不超过约 %d 件，免得自己把材料价砸下去。", op.daily_cap or 0), 0.7, 0.7, 0.7, true)
            if (op.vendor_price or 0) > 0 then
                GameTooltip:AddDoubleLine("保底：直接卖商人", Money(op.vendor_price), 1, 1, 1, 1, 1, 1)
            end
            GameTooltip:AddLine("买入价超过「分解期望到手」就别买了。", 0.7, 0.7, 0.7, true)
        end
        if mode == "gear" and (op.suffix_id or 0) ~= 0 then
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("要买的是：" .. op.name, 0.4, 1, 0.4, true)
            GameTooltip:AddLine("这里显示的是不带后缀的基础款，所以看不到属性。", 0.7, 0.7, 0.7, true)
            GameTooltip:AddLine("打开拍卖行后点这一行，会搜出这件装备的所有后缀，挑上面这个名字的。", 0.7, 0.7, 0.7, true)
        end
        if op.reason and op.reason ~= "" then
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine(Stars(op.stars) .. "  " .. op.reason, 1, 1, 1, true)
        end
        if op.note and op.note ~= "" then
            GameTooltip:AddLine(" "); GameTooltip:AddLine(op.note, 1, 0.6, 0.2, true)
        end
        if op.vendors and #op.vendors > 0 then
            GameTooltip:AddLine(" "); GameTooltip:AddLine("哪里的商人有卖：", 0.4, 1, 0.4)
            for i, v in ipairs(op.vendors) do
                if i > 8 then GameTooltip:AddLine(string.format("…… 共 %d 处", #op.vendors), 0.7, 0.7, 0.7) break end
                GameTooltip:AddLine(string.format("%s %.0f,%.0f  %s", v.zone, v.x, v.y, v.name), 1, 0.82, 0)
            end
        end
        GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    r:SetScript("OnClick", function(self)
        local op = self.op
        if op and (op.seg or op.segs) and mode == "tod" then ForeverQuantTodClick(op) return end
        if op and op.toggle and ForeverQuantDB.blueOpen then                 -- 「蓝装捡漏」页的职业标题：展开 / 收起
            ForeverQuantDB.blueOpen[op.toggle] = not ForeverQuantDB.blueOpen[op.toggle] or nil
            if frame.Relayout then frame.Relayout() end
            return
        end
        if not op or not op.item_id or op.item_id == 0 then return end      -- 说明行、缺物品编号的账本行不能搜
        -- 拍卖行搜索只认不带后缀的基础名
        local base = ItemInfo(op.item_id) or (op.name ~= "" and op.name)
        if not SearchAH(base) then
            print("|cff55ccffFQ|r 先打开拍卖行，再点这一行就会自动搜索：" .. (op.name ~= "" and op.name or base or "?"))
        end
    end)
    rows[i] = r
end

frame:EnableMouseWheel(true)
frame:SetScript("OnMouseWheel", function(_, delta)
    local n = #VIEWS[mode].list()
    offset = math.max(0, math.min(math.max(0, n - ROWS), offset - delta * 3))
    Refresh()
end)
frame.Relayout = function()
    for i = ROWS + 1, #rows do rows[i].op = nil; rows[i]:Hide(); rows[i].nav:Hide() end
    Refresh()
end
frame:SetScript("OnShow", function()
    local win = ForeverQuantDB and ForeverQuantDB.win
    if win and not frame.sized then                       -- 恢复上次拖好的大小
        frame.sized = true
        ROWS = math.max(8, math.min(40, tonumber(win.rows) or ROWS))
        frame.curW = math.max(WIDTH, math.min(1600, tonumber(win.w) or WIDTH))
        frame:SetSize(frame.curW, 168 + ROWS * ROW_H)
    end
    frame.Relayout()
end)

local function Toggle(which)
    if which and which ~= mode then
        mode, offset = which, 0
        frame:Show(); Refresh()
    elseif frame:IsShown() then
        frame:Hide()
    else
        frame:Show(); Refresh()
    end
end

-- 钓鱼保护：给外部的钓鱼脚本一个状态块（在分解信号块的正下方）。
-- 绿 = 一切正常；红 = 背包满了；橙 = 角色死了。状态块不见了 = 掉线、读条界面或不在游戏世界里。
-- 脚本看到非绿色或连续几秒看不到状态块就停止按键。用 /fq fish 开关，开关状态会记住。
local guard = CreateFrame("Frame", "ForeverQuantGuard", UIParent)
guard:SetSize(14, 14); guard:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, -26)
guard:SetFrameStrata("TOOLTIP")
local guardTex = guard:CreateTexture(nil, "OVERLAY")
guardTex:SetAllPoints()
guard:Hide()
local guardTick, guardState = 0, nil
local function FreeBagSlots()
    local free = 0
    local get = (C_Container and C_Container.GetContainerNumFreeSlots) or GetContainerNumFreeSlots
    for bag = 0, 4 do
        local n = get and get(bag)
        if n then free = free + n end
    end
    return free
end
local function UpdateGuard()
    local state = "ok"
    if UnitIsDeadOrGhost and UnitIsDeadOrGhost("player") then state = "dead"
    elseif FreeBagSlots() == 0 then state = "full" end
    if state ~= guardState then
        guardState = state
        if state == "ok" then guardTex:SetColorTexture(0, 1, 0, 1)
        elseif state == "full" then
            guardTex:SetColorTexture(1, 0, 0, 1)
            print("|cff55ccffFQ|r 背包满了，钓鱼脚本会停下。")
        else
            guardTex:SetColorTexture(1, 0.5, 0, 1)
            print("|cff55ccffFQ|r 角色死亡，钓鱼脚本会停下。")
        end
    end
end
guard:SetScript("OnUpdate", function(_, elapsed)
    guardTick = guardTick + elapsed
    if guardTick < 1 then return end
    guardTick = 0
    UpdateGuard()
end)
local function SetGuard(on)
    ForeverQuantDB.fishGuard = on and true or false
    guardState = nil
    if on then UpdateGuard(); guard:Show() else guard:Hide() end
end

-- 钓鱼请求：黄色小块（在状态块正下方）。亮着 = 请电脑端的 agent 开始钓鱼；灭了就停。
-- 背包满或角色死亡时自动撤掉。重载界面后默认是关的，要重新开。
local fishReq = CreateFrame("Frame", "ForeverQuantFishRequest", UIParent)
fishReq:SetSize(14, 14); fishReq:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, -44)
fishReq:SetFrameStrata("TOOLTIP")
local fishReqTex = fishReq:CreateTexture(nil, "OVERLAY")
fishReqTex:SetAllPoints(); fishReqTex:SetColorTexture(1, 1, 0, 1)
fishReq:Hide()
local fishingOn = false
-- 听声钓鱼要安静：开始钓鱼时关掉音乐和环境音、确保音效开着，停止时恢复成原来的设置。
-- 原来的设置存在存盘里，万一钓到一半重载或掉线，下次登录时也能恢复。
local QUIET = { Sound_EnableMusic = "0", Sound_EnableAmbience = "0", Sound_EnableSFX = "1", Sound_EnableAllSound = "1" }
local function FishSound(quiet)
    local get, set = (C_CVar and C_CVar.GetCVar) or GetCVar, (C_CVar and C_CVar.SetCVar) or SetCVar
    if not (get and set and ForeverQuantDB) then return end
    if quiet then
        if not ForeverQuantDB.soundSaved then
            local saved = {}
            for k in pairs(QUIET) do saved[k] = get(k) end
            ForeverQuantDB.soundSaved = saved
        end
        for k, v in pairs(QUIET) do pcall(set, k, v) end
    elseif ForeverQuantDB.soundSaved then
        for k, v in pairs(ForeverQuantDB.soundSaved) do if v ~= nil then pcall(set, k, v) end end
        ForeverQuantDB.soundSaved = nil
    end
end
ForeverQuantFishSound = FishSound
local function SetFishing(on, why)
    fishingOn = on and true or false
    if fishingOn then
        SetGuard(true)
        if guardState ~= "ok" then
            fishingOn = false
            print("|cff55ccffFQ|r 现在不能钓鱼：" .. (guardState == "full" and "背包满了" or "角色死亡"))
            return
        end
        fishReq:Show()
        FishSound(true)
        print("|cff55ccffFQ|r 自动钓鱼已开启（音乐和环境音已暂时关掉，停止后恢复）：电脑端程序会开始抛竿（需要它已连上，且你站在能钓鱼的水边）。再输入 /fq fish 或点面板上的按钮停止。")
    else
        fishReq:Hide()
        FishSound(false)
        print("|cff55ccffFQ|r 钓鱼已停止" .. (why and ("（" .. why .. "）") or "") .. "。")
    end
    if frame:IsShown() then Refresh() end
end
-- 钓鱼期间：累计这片水域的钓鱼时长，记下钓到的每样东西
local fishTick, fishSpot = 0, nil
fishReq:SetScript("OnUpdate", function(_, elapsed)
    if fishingOn and guardState and guardState ~= "ok" then
        SetFishing(false, guardState == "full" and "背包满了" or "角色死亡")
        return
    end
    if not fishingOn then return end
    fishTick = fishTick + elapsed
    if fishTick < 1 then return end
    ForeverQuantDB.fish = ForeverQuantDB.fish or { spots = {} }
    local key, zone, sub = SpotHere()
    local sp = ForeverQuantDB.fish.spots[key]
    if not sp then
        sp = { zone = zone, sub = sub, total = 0, seconds = 0, catches = {} }
        ForeverQuantDB.fish.spots[key] = sp
    end
    sp.seconds = sp.seconds + fishTick
    fishTick = 0
    local x, y = PlayerXY()
    if x then sp.x, sp.y = x, y end
    fishSpot = sp
end)
local fishLoot = CreateFrame("Frame")
pcall(fishLoot.RegisterEvent, fishLoot, "CHAT_MSG_LOOT")
fishLoot:SetScript("OnEvent", function(_, _, msg, _, _, _, who)
    if not fishingOn or not fishSpot or type(msg) ~= "string" then return end
    if who and who ~= "" and not string.find(who, UnitName("player") or "?", 1, true) then return end   -- 别人的拾取不算
    local id = tonumber(string.match(msg, "|Hitem:(%d+)"))
    if not id then return end
    local n = tonumber(string.match(msg, "|h|r[xX×](%d+)")) or 1
    fishSpot.catches[id] = (fishSpot.catches[id] or 0) + n
    fishSpot.total = fishSpot.total + n
    fishSpot.last = time()
    if frame:IsShown() and mode == "fish" then Refresh() end
end)

-- 小地图图标：左键开关面板，右键直接看配方，按住拖动可以沿小地图边缘挪位置
local mini = CreateFrame("Button", "ForeverQuantMinimapButton", Minimap)
mini:SetSize(31, 31)
mini:SetFrameStrata("MEDIUM"); mini:SetFrameLevel(8)
mini:RegisterForClicks("LeftButtonUp", "RightButtonUp")
mini:RegisterForDrag("LeftButton")
mini:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
local miniIcon = mini:CreateTexture(nil, "BACKGROUND")
miniIcon:SetTexture("Interface\\Icons\\INV_Misc_Coin_01")
miniIcon:SetSize(20, 20); miniIcon:SetPoint("CENTER", 0, 1)
miniIcon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
local miniBorder = mini:CreateTexture(nil, "OVERLAY")
miniBorder:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
miniBorder:SetSize(53, 53); miniBorder:SetPoint("TOPLEFT")

local function PlaceMini()
    local angle = math.rad((ForeverQuantDB and ForeverQuantDB.minimapAngle) or 5)
    local radius = Minimap:GetWidth() / 2 + 6
    mini:ClearAllPoints()
    mini:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end
mini:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", function()
        local mx, my = Minimap:GetCenter()
        local cx, cy = GetCursorPosition()
        local scale = Minimap:GetEffectiveScale()
        ForeverQuantDB.minimapAngle = math.deg(math.atan2(cy / scale - my, cx / scale - mx))
        PlaceMini()
    end)
end)
mini:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
mini:SetScript("OnClick", function(_, button)
    if button == "RightButton" then Toggle("recipe") else Toggle() end
end)
mini:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("ForeverQuant", 0.33, 0.8, 1)
    GameTooltip:AddDoubleLine("绿装错标", string.format("%d 条（全部 %d）", #gearBudget, #gearAll), 1, 1, 1, 1, 0.82, 0)
    GameTooltip:AddDoubleLine("掉落配方", #recipes .. " 种", 1, 1, 1, 1, 0.82, 0)
    GameTooltip:AddDoubleLine("今天划算的分解", #deList .. " 件", 1, 1, 1, 1, 0.82, 0)
    for _, w in ipairs(watches) do
        GameTooltip:AddDoubleLine("常分解 " .. w.name, string.format("%s%s|r 每件 %s", VERDICT_COLOR[w.verdict] or "", w.verdict, Money(w.profit_min)),
            1, 1, 1, 1, 1, 1)
    end
    if autoOn then GameTooltip:AddDoubleLine("自动扫货", liveGearAt and ("上次 " .. Age(liveGearAt)) or "已开启", 1, 1, 1, 0.25, 1, 0.25) end
    GameTooltip:AddDoubleLine("行情", liveAt and ("配方刷新于 " .. Age(liveAt)) or ("扫描于 " .. Age(data.prices_at)), 1, 1, 1, 0.7, 0.7, 0.7)
    local best = recipes[1]
    if best and best.min_price > 0 then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("当前排第一的配方：", 0.4, 1, 0.4)
        GameTooltip:AddDoubleLine(best.name, (best.vtext or "") .. " 净赚 " .. Money(best.net), 1, 1, 1, 1, 1, 1)
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("左键：开关面板    右键：配方页", 0.7, 0.7, 0.7)
    GameTooltip:AddLine("拖动：沿小地图边缘移动图标", 0.7, 0.7, 0.7)
    GameTooltip:Show()
end)
mini:SetScript("OnLeave", function() GameTooltip:Hide() end)

-- 小地图旁的插件收纳菜单（新版界面有）里也能点开
function ForeverQuant_OnAddonCompartmentClick(_, button)
    if button == "RightButton" then Toggle("recipe") else Toggle() end
end

-- 一个战网账号下的几个角色共用一份存盘。行情、规则、成交记录是共用的；但"手里有什么"是各人各的（玩家 2026-12-06：换了个号跑，
-- 待上架里全是另一个号的货）。所以下面这几项按角色分开存：登录时把上一个角色的收进 ForeverQuantDB.chars，把自己的换出来，
-- 别处的代码照旧读 ForeverQuantDB.holdings 这些，不用知道有这回事。
--   holdings 待上架 · goods 大宗货（压着的、挂着的、囤货单）· blueOpen 蓝装挂单 · guard / under 当天护盘、压价的额度 · mailSeen 看过的信
ForeverQuantChar = { KEYS = { "holdings", "goods", "blueOpen", "guard", "under", "mailSeen", "priceLow", "thin" } }
function ForeverQuantChar.Me() return UnitGUID("player") or ((UnitName("player") or "?") .. "-" .. (GetRealmName() or "?")) end      -- 这个服的名字是两段的，UnitName 只给前一段，认不准人：用角色编号
function ForeverQuantChar.Name(key) return (ForeverQuantDB.charNames or {})[key] or key end
function ForeverQuantChar.Fresh(old)                       -- 新角色的一套：货是空的，大宗的设置（开关、上限、名单）沿用
    local g = old and old.goods
    return { holdings = {}, blueOpen = {}, mailSeen = {},
             goods = g and { on = g.on, v2 = g.v2, budget = g.budget, perBuy = g.perBuy, mats = g.mats, lots = {}, posted = {}, hoard = {} } or nil }
end
function ForeverQuantChar.Swap(to, fresh)                  -- 把现在这一套记到 charNow 名下，换上 to 的
    local DB, C = ForeverQuantDB, ForeverQuantChar
    DB.chars = DB.chars or {}
    local cur = {}
    for _, k in ipairs(C.KEYS) do cur[k] = DB[k] end
    if DB.charNow then DB.chars[DB.charNow] = cur end
    local nxt = (not fresh and DB.chars[to]) or C.Fresh(cur)
    for _, k in ipairs(C.KEYS) do DB[k] = nxt[k] end
    DB.chars[to], DB.charNow = nil, to                     -- 正在用的那一套就放在外面，不留两份
end
ForeverQuantChar.LEGACY = "?"                              -- 没认领的旧数据（分开存之前攒下的那一套）
function ForeverQuantChar.Login()
    local DB, C = ForeverQuantDB, ForeverQuantChar
    local me = C.Me()
    DB.charNames = DB.charNames or {}
    DB.charNames[me] = UnitName("player") or "?"
    if DB.charNow and not string.find(DB.charNow, "^Player%-") and DB.charNow ~= C.LEGACY then DB.charNow = nil end      -- 早先按名字记的，不作数
    if not DB.charNow then DB.charNow = me return end      -- 第一次：现有的这一套先算在当前角色名下（不是他的就打 /fq char new）
    if DB.charNow ~= me then
        local had = DB.chars and DB.chars[me] ~= nil
        C.Swap(me)
        print(string.format("|cff55ccffFQ|r 换角色了：待上架、压货、囤货单换成这个角色自己的（%s）。行情和成交记录还是共用的。", had and "接着上次的" or "新角色，从空的开始"))
    end
    local old = DB.chars and DB.chars[C.LEGACY]
    if old then print(string.format("|cff55ccffFQ|r 有一套没认领的旧数据（待上架 %d 件、压货、囤货单）。是这个角色的就打 |cffffd200/fq char take|r。", #(old.holdings or {}))) end
end
-- /fq char：看现在是谁、存着谁的
-- /fq char new ：现在这一套其实不是这个角色的——存成"没认领的旧数据"，这个角色从空的开始（背包里找得到的那几件留给他）
-- /fq char take：那套没认领的旧数据是这个角色的——换上（这个角色现有的待上架并进去）
function ForeverQuantChar.Command(sub, hours)
    local DB, C = ForeverQuantDB, ForeverQuantChar
    local me = C.Me()
    DB.chars = DB.chars or {}
    if sub == "new" then
        if DB.chars[C.LEGACY] then print("|cff55ccffFQ|r 已经存着一套没认领的旧数据了，不能再存一套（会盖掉）。先到原主那边 /fq char take。") return end
        DB.charNow = C.LEGACY
        C.Swap(me, true)
        local theirs, moved = DB.chars[C.LEGACY].holdings or {}, 0
        for i = #theirs, 1, -1 do
            if ForeverQuantTradeInBags and ForeverQuantTradeInBags(theirs[i]) then
                table.insert(DB.holdings, 1, table.remove(theirs, i))
                moved = moved + 1
            end
        end
        print(string.format("|cff55ccffFQ|r 原来那一套（待上架 %d 件、压货、囤货单）存起来了，等原主上线打 /fq char take 认领。这个角色从空的开始，背包里找得到的 %d 件留在这边。", #theirs, moved))
        return
    elseif sub == "mine" then                               -- /fq char mine 小时数：旧数据里最近这几小时买的其实是这个角色买的（分开之前他已经跑了一阵），挪回来
        local old, cut, moved = DB.chars[C.LEGACY], time() - (tonumber(hours) or 0) * 3600, 0
        if not old or not tonumber(hours) then print("|cff55ccffFQ|r 用法：/fq char mine 小时数（要先有没认领的旧数据）。") return end
        local theirs = old.holdings or {}
        DB.holdings = DB.holdings or {}
        for i = #theirs, 1, -1 do
            if (theirs[i].t or 0) >= cut then table.insert(DB.holdings, 1, table.remove(theirs, i)); moved = moved + 1 end
        end
        print(string.format("|cff55ccffFQ|r 旧数据里最近 %s 小时买的 %d 件挪到这个角色名下了；旧数据还剩 %d 件。", hours, moved, #theirs))
        return
    elseif sub == "take" then
        -- /fq char take：认领没认领的旧数据。/fq char take 名字：把另一个角色名下的也并过来（玩家 2026-12-06：旧号把挂单全撤了，连背包里的一起寄给新号）
        -- 并进来，不是盖掉：这个角色自己攒的待上架、压货、囤货单都留着
        local from, who = C.LEGACY, "旧数据"
        if hours and hours ~= "" then
            from = nil
            for key, nm in pairs(DB.charNames or {}) do
                if key ~= me and DB.chars[key] and string.lower(nm) == string.lower(hours) then from, who = key, nm .. " 的" end
            end
            if not from then print("|cff55ccffFQ|r 没有存着叫 " .. hours .. " 的角色的数据。/fq char 看存着谁的。") return end
        end
        local old = DB.chars[from]
        if not old then print("|cff55ccffFQ|r 没有没认领的旧数据。") return end
        DB.holdings = DB.holdings or {}
        local nh, nl = #(old.holdings or {}), 0
        for _, h in ipairs(old.holdings or {}) do DB.holdings[#DB.holdings + 1] = h end
        local og, g = old.goods, DB.goods
        if og and not g then DB.goods = og
        elseif og then
            g.lots, g.hoard = g.lots or {}, g.hoard or {}
            for _, lot in ipairs(og.lots or {}) do g.lots[#g.lots + 1] = lot; nl = nl + 1 end
            for id, h in pairs(og.hoard or {}) do
                local cur = g.hoard[id]
                if cur then cur.got, cur.cost = (cur.got or 0) + (h.got or 0), (cur.cost or 0) + (h.cost or 0)      -- 两边都囤这样东西：线和数量听现在的，已买的合起来
                else g.hoard[id] = h end
            end
        end
        if from == C.LEGACY then DB.chars[from] = nil            -- 旧号还挂在拍卖行上的单子不跟过来：那些卖掉的钱是寄给旧号的
        else
            old.holdings = {}                                    -- 有主的那一套：货拿走，他自己的设置和还挂着的单子留着
            if og and og ~= DB.goods then og.lots, og.hoard = {}, {} end
        end
        print(string.format("|cff55ccffFQ|r %s并过来了：待上架 %d 件、压着的大宗 %d 批；这个角色现在待上架 %d 件。", who, nh, nl, #DB.holdings))
        return
    end
    local n = 0
    for key, c in pairs(DB.chars) do
        n = n + 1
        local hn = 0
        for _ in pairs((c.goods and c.goods.hoard) or {}) do hn = hn + 1 end
        print(string.format("|cff55ccffFQ|r   存着 %s 的：待上架 %d 件，压着的大宗 %d 批，囤货单 %d 张", key == C.LEGACY and "没认领的旧数据" or C.Name(key), #(c.holdings or {}), #((c.goods and c.goods.lots) or {}), hn))
    end
    print(string.format("|cff55ccffFQ|r 现在是 %s：待上架 %d 件。另外存着 %d 套。/fq char new = 现在这一套不是这个角色的；/fq char take = 认领旧数据。", C.Name(DB.charNow or "?"), #(DB.holdings or {}), n))
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:RegisterEvent("GET_ITEM_INFO_RECEIVED")
ev:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LOGIN" then
        -- 存盘文件读不进来时的补救（2026-12-07 出过一次：文件大到游戏拒读，报 constant table overflow）：
        -- 电脑端把修好的数据临时放进插件文件里的 ForeverQuantRestore，这里接回来。同一份只接一次。
        if type(ForeverQuantRestore) == "table" and ForeverQuantRestore.restoreStamp
            and (not ForeverQuantDB or ForeverQuantDB.restoredFrom ~= ForeverQuantRestore.restoreStamp) then
            ForeverQuantDB = ForeverQuantRestore
            ForeverQuantDB.restoredFrom, ForeverQuantDB.restoreStamp = ForeverQuantDB.restoreStamp, nil
            print("|cff55ccffFQ|r 存盘数据已从电脑端的备份接回来。")
        end
        ForeverQuantRestore = nil
        ForeverQuantDB = ForeverQuantDB or {}
        ForeverQuantChar.Login()
        ForeverQuantDB.waveShow, ForeverQuantDB.waveSentAt, ForeverQuantDB.waveDoneAt = nil, nil, nil      -- 以前"点我存盘"那几步留下的标记，不用了
        ForeverQuantDB.log = ForeverQuantDB.log or {}
        for k, v in pairs(ForeverQuantDB.known or {}) do          -- 名单上出现过的货：普通的记 3 天
            local keepDays = ((v.best or v.stars or 1) >= 2) and 14 or 3      -- 到过二星以上的是高概率池，留两周
            if time() - (v.t or 0) > keepDays * 86400 then ForeverQuantDB.known[k] = nil end
        end
        ForeverQuantDB.known = ForeverQuantDB.known or {}
        local reset = ForeverQuantPool.RuleReset()                  -- 打分规则换过了：按旧规则记的"到过几星"作废
        if reset > 0 then print(string.format("|cff55ccffFQ|r 打分规则更新了：%d 件货「以前到过二星、三星」的旧记录已清掉，按新规则重新扫到、重新达标的才回到快扫名单。", reset)) end
        -- 历史快扫池（仓库 pool/quick_pool.json 由旧机器打包）：只补本机缺的候选和手动标记，
        -- 不覆盖本机现有记录；旧价格只作为“先扫谁”的参考，实际买入仍要看本轮拍卖行现价。
        local qp = ForeverQuantPoolPack
        if type(qp) == "table" and type(qp.known) == "table" and ForeverQuantDB.poolPackStamp ~= qp.stamp then
            ForeverQuantDB.known, ForeverQuantDB.marks = ForeverQuantDB.known or {}, ForeverQuantDB.marks or {}
            local now, added, kept, marksAdded, marksKept = time(), 0, 0, 0, 0
            for k, v in pairs(qp.known) do
                if type(v) == "table" then
                    if ForeverQuantDB.known[k] then kept = kept + 1 else
                        local e = {}
                        for kk, vv in pairs(v) do e[kk] = vv end
                        e.packT, e.t, e.fromPack = v.t, now, qp.stamp          -- 保留原观察时间；只刷新入池年龄，避免一登录就被当过期删掉
                        ForeverQuantDB.known[k] = e
                        added = added + 1
                    end
                end
            end
            for k, v in pairs(qp.marks or {}) do
                if ForeverQuantDB.marks[k] == nil then
                    if type(v) == "table" then local e = {}; for kk, vv in pairs(v) do e[kk] = vv end; ForeverQuantDB.marks[k] = e else ForeverQuantDB.marks[k] = v end
                    marksAdded = marksAdded + 1
                else marksKept = marksKept + 1 end
            end
            if qp.favCap and (not ForeverQuantDB.favCap or ForeverQuantDB.favCap < qp.favCap) then ForeverQuantDB.favCap = qp.favCap end
            if not ForeverQuantDB.quickPoolCap then ForeverQuantDB.quickPoolCap = math.min(100, tonumber(qp.favCap) or 60) end
            ForeverQuantDB.poolPackStamp, ForeverQuantDB.poolPackMergedAt = qp.stamp, now
            print(string.format("|cff55ccffFQ|r 历史快扫池已合并：新增 %d 件，保留本机 %d 件，手标 +%d / 保留 %d；池目标 %d 件。",
                added, kept, marksAdded, marksKept, ForeverQuantDB.quickPoolCap))
        end
        for _, line in ipairs(ForeverQuantDB.liveLog or {}) do      -- 以前扫到过的候选也算（你这次手动买的那些就在里面）
            local t, id, suffix, buy, target, stars, name = string.match(line, "^(%d+)|(%d+)|(%-?%d+)|(%d+)|(%d+)|(%d+)|(.+)$")
            if name and tonumber(target) > 0 and tonumber(t) >= (ForeverQuantDB.ruleAt or 0) then      -- 换规则之前记的星级不算
                local k = id .. ":" .. name
                local old = ForeverQuantDB.known[k]
                if (not old or (old.t or 0) < tonumber(t)) and time() - tonumber(t) <= 3 * 86400 then
                    ForeverQuantDB.known[k] = { target = tonumber(target), buy = tonumber(buy), suffix = tonumber(suffix), stars = tonumber(stars),
                        best = math.max(tonumber(stars), old and (old.best or old.stars) or 0), verified = old and old.verified or false,
                        ilvl = old and old.ilvl, id = tonumber(id), name = name, t = tonumber(t) }
                end
            end
        end
        ApplyMarks(gearAll); ApplyMarks(gearBudget)
        if ForeverQuantFishSound then ForeverQuantFishSound(false) end      -- 上次钓到一半就重载/掉线了：把声音设置恢复
        PlaceMini()
        if ForeverQuantDB.fishGuard then SetGuard(true) end
        if ForeverQuantAction then ForeverQuantAction.Bind(); ForeverQuantAction.nextPing = GetTime() + 5 end
        for _, op in ipairs(gearAll) do ItemLink(op.item_id) end   -- 预取物品信息
        print(string.format("|cff55ccffForeverQuant|r 已载入 绿装 %d 条、配方 %d 种、分解 %d 件（扫描于 %s）。/fq 查看，/fq help 看命令。",
            #gearBudget, #recipes, #deList, Age(data.prices_at)))
    elseif frame:IsShown() then
        Refresh()
    end
end)

-- 分解宏：按一次键分解一件指定物品。只认这一个物品 ID，不会分解别的东西。
local DE_SPELL, DE_MACRO = 13262, "FQ分解"
local DE_KEYS = { "F8", "F7", "F6", "F5", "F11", "F12", "F9" }   -- 依次找一个没被占用的
local function SetupDisenchantMacro(arg, quiet)
    if InCombatLockdown and InCombatLockdown() then print("|cff55ccffFQ|r 战斗中不能改宏和按键，脱战后再试") return end
    local itemId = tonumber(arg) or (watches[1] and watches[1].item_id)
    if not itemId then print("|cff55ccffFQ|r 「我常分解的」里还没有物品，用 /fq demacro 物品ID 指定要分解的物品") return end
    local spell = (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(DE_SPELL)) or (GetSpellInfo and GetSpellInfo(DE_SPELL))
    if not spell then print("|cff55ccffFQ|r 查不到「分解」这个技能，你的角色学附魔了吗？") return end
    local known = (IsSpellKnown and IsSpellKnown(DE_SPELL)) or (IsPlayerSpell and IsPlayerSpell(DE_SPELL))
    -- 第一行和最后一行取消"等待选择目标"的状态：物品用完后再按也不会留下一个待分解的光标
    local body = string.format("/stopspelltarget\n/cast %s\n/use item:%d\n/stopspelltarget", spell, itemId)
    local idx = GetMacroIndexByName(DE_MACRO)
    local ok, err
    if idx and idx > 0 then
        ok, err = pcall(EditMacro, idx, DE_MACRO, nil, body)
    else
        ok, err = pcall(CreateMacro, DE_MACRO, "INV_Enchant_Disenchant", body, nil)
    end
    if not ok then print("|cff55ccffFQ|r 创建宏失败（宏栏满了？）：" .. tostring(err)) return end
    local name = ItemInfo(itemId) or ("物品 " .. itemId)
    local mine, key = "MACRO " .. DE_MACRO, nil
    for _, k in ipairs(DE_KEYS) do            -- 已经绑过的优先，其次第一个空闲的
        if GetBindingAction(k) == mine then key = k break end
    end
    if not key then
        for _, k in ipairs(DE_KEYS) do
            if GetBindingAction(k) == "" then key = k break end
        end
    end
    if key then
        SetBindingMacro(key, DE_MACRO)
        SaveBindings(GetCurrentBindingSet())
        if not quiet then
            print(string.format("|cff55ccffFQ|r 宏「%s」已就绪并绑定到 %s：每按一次分解一件 %s（背包里现有 %d 件）。",
                DE_MACRO, key, name, BagCount(itemId)))
        end
    else
        print(string.format("|cff55ccffFQ|r 宏「%s」已建好（分解 %s），但 %s 这几个键都被占用了，没有改绑。请打开宏界面把它拖到动作条上，或自己绑一个键。",
            DE_MACRO, name, table.concat(DE_KEYS, "/")))
    end
    if not known then print("|cff55ccffFQ|r 提醒：没检测到你已学会「分解」，宏按了不会有效果。") end
    return key
end

-- 自动分解：游戏里不能自己连续施法，所以在屏幕左上角亮一个色块当信号，
-- 电脑上的 de_watch.py 看到色块就替你按分解键；包里分完了（或你点停止）色块消失，它就停。
-- 色块颜色：红蓝拉满，绿色通道 = 键在 DE_KEYS 里的序号 x 30，告诉外部程序该按哪个键。
local signal = CreateFrame("Frame", "ForeverQuantSignal", UIParent)
signal:SetSize(24, 24); signal:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, 0)
signal:SetFrameStrata("TOOLTIP")
local signalTex = signal:CreateTexture(nil, "OVERLAY")
signalTex:SetAllPoints()
signal:Hide()
-- auto = { itemId, name, startCount, lastCount, lastChange }

-- 这一轮分出来的东西：{物品ID = 数量}，从拾取消息里记
local lootFrame = CreateFrame("Frame")
lootFrame:SetScript("OnEvent", function(_, _, msg)
    local run = auto or lootFrame.tail
    if not run or type(msg) ~= "string" then return end
    local id = tonumber(string.match(msg, "|Hitem:(%d+)"))
    if not id or id == run.itemId then return end
    local n = tonumber(string.match(msg, "|h|r[xX×](%d+)")) or 1
    run.loot[id] = (run.loot[id] or 0) + n
end)
pcall(lootFrame.RegisterEvent, lootFrame, "CHAT_MSG_LOOT")

local function Summarize(run, reason)
    local done = run.startCount - BagCount(run.itemId)
    local parts = {}
    for id, n in pairs(run.loot) do parts[#parts + 1] = string.format("%s x%d", ItemLink(id) or ItemInfo(id) or ("物品" .. id), n) end
    print(string.format("|cff55ccffFQ|r 自动分解停止（%s）：%s 分解了 %d 件，包里还剩 %d 件。", reason, run.name, done, BagCount(run.itemId)))
    if #parts > 0 then print("|cff55ccffFQ|r 这一轮得到：" .. table.concat(parts, "，")) end
    -- 存一份，Python 那边可以拿来校准分解表
    ForeverQuantDB.deRuns = ForeverQuantDB.deRuns or {}
    local rec = string.format("%d|%d|%d", time(), run.itemId, done)
    for id, n in pairs(run.loot) do rec = rec .. string.format("|%d:%d", id, n) end
    table.insert(ForeverQuantDB.deRuns, rec)
end

function StopAutoDE(reason)
    if not auto then return end
    local run = auto
    signal:Hide()
    auto = nil
    -- 最后一件的拾取消息会晚一点到，等两秒再汇总
    lootFrame.tail = run
    local function finish() lootFrame.tail = nil; Summarize(run, reason) end
    if C_Timer and C_Timer.After then C_Timer.After(2.5, finish) else finish() end
    if frame:IsShown() then Refresh() end
end

function StartAutoDE(itemId, name)
    if auto then StopAutoDE("手动停止") return end
    local n = BagCount(itemId)
    if n == 0 then print("|cff55ccffFQ|r 包里没有 " .. name .. "，先去买。") return end
    local key = SetupDisenchantMacro(itemId, true)
    if not key then return end
    local idx
    for i, k in ipairs(DE_KEYS) do if k == key then idx = i end end
    signalTex:SetColorTexture(1, idx * 30 / 255, 1, 1)
    signal:Show()
    auto = { itemId = itemId, name = name, startCount = n, lastCount = n, lastChange = GetTime(), loot = {} }
    print(string.format("|cff55ccffFQ|r 自动分解开始：%s x%d，按键 %s。需要电脑端程序已连上。再点一次按钮停止。", name, n, key))
    if frame:IsShown() then Refresh() end
end

signal:SetScript("OnUpdate", function()
    if not auto then return end
    local n = BagCount(auto.itemId)
    if n ~= auto.lastCount then auto.lastCount, auto.lastChange = n, GetTime() end
    if n == 0 then StopAutoDE("分完了")
    elseif InCombatLockdown and InCombatLockdown() then StopAutoDE("进入战斗")
    elseif GetTime() - auto.lastChange > 40 then StopAutoDE("40 秒没有进展：电脑上的 de_watch 没开，或者背包满了")
    end
end)

--------------------------------------------------------------------------------
-- 狙击买入 + 一键上架
-- 买：自动刷新发现高星候选 -> 逐条去查实时挂单 -> 价格没变就进入"待买" -> 你按一下键（或电脑端程序替你按）就买。
-- 卖：买到的东西在邮箱里，取回后在拍卖行按一下键挂一件，价格自动用当时的目标价。
-- 每次购买/上架都由一次按键触发，这是游戏对插件的硬性要求。
-- 保险：只买"已验证"的、星级够的；实时价格高于建议买价就跳过；金币不够就跳过；每笔都记进存盘。（以前有个"本次预算"，开的时候定死、卖了货也不涨，已去掉）
--------------------------------------------------------------------------------
-- 不打扰你自己看货：暴雪的"某件物品的挂单列表"和我们后台的逐件查询共用同一份结果，我们一查，你正看的那页的行就空了，
-- 鼠标一划过去暴雪界面就报错（rowData 是 nil）。所以：
--   你的鼠标停在拍卖行窗口上、而且开着某件物品的挂单页时，后台查询先停着；
--   鼠标离开后我们照常查；等你把鼠标移回来，先把你那页重新查一遍，再让你看。
ForeverQuantView = { dirty = false }
function ForeverQuantView.Page()
    local f = AuctionHouseFrame and AuctionHouseFrame.ItemBuyFrame
    if type(f) == "table" and f.IsShown and f:IsShown() then return f end
end
function ForeverQuantView.Hover()
    return ForeverQuantView.Page() ~= nil and AuctionHouseFrame.IsMouseOver and AuctionHouseFrame:IsMouseOver() and true or false
end
function ForeverQuantView.Ready()
    return C_AuctionHouse.IsThrottledMessageSystemReady() and not ForeverQuantView.Hover() and not ForeverQuantView.restoring
end
function ForeverQuantView.Search(key, sorts, separate)
    if ForeverQuantView.Page() then ForeverQuantView.dirty = true end
    return C_AuctionHouse.SendSearchQuery(key, sorts, separate)
end
ForeverQuantView.frame = CreateFrame("Frame")
function ForeverQuantView.Tick()
    local V = ForeverQuantView
    if V.restoring and GetTime() - V.restoring > 1.5 then V.restoring = nil end
    if not V.dirty then return end
    local f = V.Page()
    if not f then V.dirty = false return end                 -- 你已经离开那一页了，不用恢复
    if not V.Hover() or not C_AuctionHouse.IsThrottledMessageSystemReady() then return end
    local P, Pl, T, Pr = ForeverQuantPeer, ForeverQuantPool, ForeverQuantTrade, ForeverQuantPricing
    if (P and P.cur) or (Pl and Pl.cur) or (T and T.state == "searching") or (Pr and Pr.cur) then return end      -- 等我们手上那一条查完
    local key = f.itemKey or (f.GetItemKey and f:GetItemKey())
    V.dirty = false
    if key then V.restoring = GetTime(); pcall(C_AuctionHouse.SendSearchQuery, key, {}, false) end
end
ForeverQuantView.frame:SetScript("OnUpdate", ForeverQuantView.Tick)

local Trade = { blue = { scan = false, buy = false, post = false }, queue = {}, done = {}, outcome = {}, state = "idle", spent = 0, on = false }
local Pricing = { cur = nil, since = 0 }       -- 上架前查同款挂价（实现在上架那一段）
ForeverQuantPricing = Pricing
local Pool = { queue = {}, cur = nil, since = 0, hits = 0, n = 0 }      -- 高概率池快扫（实现在同款印证后面）
ForeverQuantPool = Pool
local function Undercut(p) return math.max(100, math.floor((p - math.max(100, p * 0.03)) / 100) * 100) end
ForeverQuantTrade = Trade
-- 给电脑端程序的信号和自动分解共用左上角那一块：品红 = 分解（隔几秒按一次），蓝色 = 买入/上架（按一次就够）。
-- 绿色通道 = 键在 DE_KEYS 里的序号 x 30，所以买入键和上架键也从 DE_KEYS 里挑空闲的。
local buySignal = {}
function buySignal:Hide() if not auto then signal:Hide() end end
function buySignal:On() return not auto and signal:IsShown() end
function buySignal:ShowKey(idx)
    if auto or not idx then return end                 -- 正在自动分解时不抢信号
    signalTex:SetColorTexture(0, idx * 30 / 255, 1, 1)
    signal:Show()
end

local function TradeCfg()
    ForeverQuantDB.trade = ForeverQuantDB.trade or { minStars = 3, verifiedOnly = true, autoPress = false }
    ForeverQuantDB.holdings = ForeverQuantDB.holdings or {}
    ForeverQuantDB.tradeLog = ForeverQuantDB.tradeLog or {}
    return ForeverQuantDB.trade
end

local function TLog(kind, op, price)
    local lg = ForeverQuantDB.tradeLog
    lg[#lg + 1] = string.format("%d|%s|%d|%d|%d|%d|%s", time(), kind, op.item_id, op.suffix_id or 0, price or 0, op.target_unit_price or op.target or 0, op.name or "")
    if ForeverQuantWire and ForeverQuantWire.Note then pcall(ForeverQuantWire.Note, "TRADE", ((ForeverQuantDB.tradeBase or 0) + #lg) .. "\t" .. lg[#lg]) end      -- 记账本身不能被外发拖累
end

function Trade.Enqueue()            -- 把当前名单里够格的候选排进队列
    local cfg = TradeCfg()
    local added = 0
    for _, op in ipairs(gearAll) do
        if op.ikey and op.strategy ~= "BLUE" and Verdict(op) == "buy" and not Trade.done[op.key] and not op.peerPending then      -- 同款还没查的先不排，查完那一刻直接买
            Trade.done[op.key] = true
            Trade.queue[#Trade.queue + 1] = op
            added = added + 1
        end
    end
    return added
end

-- 你标了「要」：插到队首马上去买，不管「自动买入」开没开。价格核对、金币够不够的保险照旧。
function Trade.BuyNow(op)
    TradeCfg()
    if not op.ikey then
        print("|cff55ccffFQ|r 已标「要」。这条是旧数据，没法直接买：打开拍卖行点「现在重扫」，重扫后会自动去买。")
        Trade.wantAfterScan = true
        return
    end
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then
        print("|cff55ccffFQ|r 已标「要」。拍卖行没开，打开后会去买。")
    end
    if not ForeverQuantAction.key then ForeverQuantAction.Bind() end
    Trade.key, Trade.keyIdx = ForeverQuantAction.key, ForeverQuantAction.keyIdx
    for i = #Trade.queue, 1, -1 do if Trade.queue[i] == op then table.remove(Trade.queue, i) end end
    if op.key then Trade.done[op.key] = true end
    table.insert(Trade.queue, 1, op)
end
function Trade.Drop(op)             -- 你标了「不要」：排着队的拿掉，正在等按键的作废
    for i = #Trade.queue, 1, -1 do
        local q = Trade.queue[i]
        if q.item_id == op.item_id and (q.suffix_id or 0) == (op.suffix_id or 0) then table.remove(Trade.queue, i) end
    end
    local c = Trade.cur
    if c and c.item_id == op.item_id and (c.suffix_id or 0) == (op.suffix_id or 0) then
        Trade.cur, Trade.ready, Trade.state = nil, nil, "idle"
        if not auto then signal:Hide() end
    end
end

-- 你手动买的：按物品、名字、价格找到名单上那条
function Trade.MarkManual(id, name, price)
    for _, op in ipairs(gearAll) do
        if op.key and op.item_id == id and op.name == name and op.max_unit_price == price and not Trade.outcome[op.key] then
            Trade.outcome[op.key] = "yes"
            if frame:IsShown() then Refresh() end
            return true
        end
    end
end
-- 进入"待买"：亮信号请电脑端按键
-- 绿装买入的最后一道闸：价离谱就不买。2026-11-30 有人把「孤狼之吟游诗人护腕」（我们一直 50 银上下卖）别的后缀挂到 50 金，
-- 再挂一件 20 金的——"别的热门后缀贵三倍以上"那条规则就把 20 金当成便宜货买了；「猛虎之僧侣之靴」同样被喂了 2.5 / 5 / 3 金。
-- 我们卖出过的五千多件绿装里，99% 卖价不到 4 金，95% 买入价不到 55 银。所以：
--   超过 1 金的绿装，只有"这件货我们自己正常卖出过、且这个价不到自己成交价中位的六成"才买；没卖出过的一律不买。
-- 蓝紫装、配方（各有自己的预算和上限）和你亲手标「要」的不归这里管；保护性收货归这里管。
Trade.GREEN = { max = 10000, own = 0.6, up = 3 }
function Trade.Baited(op, price)
    if not op or op.strategy == "BLUE" or op.manual or (op.marked == "want" and not op.guard) then return false end
    if (price or 0) <= Trade.GREEN.max then return false end
    local own = ForeverQuantPricing and ForeverQuantPricing.OwnSold and ForeverQuantPricing.OwnSold(op.name)
    if own and price <= own * Trade.GREEN.own then return false end
    return true, own
end
function Trade.MakeReady(op, auctionID, price)
    local bait, own = Trade.Baited(op, price)
    if bait then
        if op.key then Trade.done[op.key] = true end
        if op.guard then Trade.GuardRelease(op, price) end
        for i = #Trade.queue, 1, -1 do if Trade.queue[i] == op then table.remove(Trade.queue, i) end end
        print(string.format("|cff55ccffFQ|r |cffff8040不买|r %s：要 %s，%s。绿装超过 1 金只认自己的成交价，别人挂多贵不算数。", op.name or "?", SilverText(price),
            own and ("我们自己卖出的中位才 " .. SilverText(own)) or "这件货我们没正常卖出过"))
        return
    end
    Trade.cur, Trade.ready = op, { op = op, auctionID = auctionID, price = price }
    Trade.state, Trade.since = "ready", GetTime()
    print(string.format("|cff55ccffFQ|r |cff40ff40待买|r %s %s  %s → 目标 %s。按 %s 买入。", Stars(op.stars), op.name or "?",
        SilverText(price), SilverText(op.target_unit_price), Trade.key or "买入键"))
    buySignal:ShowKey(Trade.keyIdx)        -- 进了"待买"的都是该买的（自动买入挑的，或你亲手标「要」的）：直接请电脑端按键
    if frame:IsShown() then Refresh() end
end
-- 刚查完这件的全部挂单（同款印证 / 快扫），手里就有最便宜那条的编号：该买的当场进"待买"，不再排队重查一遍
function Trade.Direct(op, best)
    if Trade.state ~= "idle" or not best or not op.ikey or (op.key and Trade.done[op.key]) then return false end
    -- 绿装听「自动买入」的，蓝武听「自动管理蓝装」的，互不相干；你亲手标「要」的两边都买
    local agent = ForeverQuantAgent and ForeverQuantAgent.Rule(op)
    local allowed = op.marked == "want" or op.bid or (op.strategy == "BLUE" and Trade.blue.buy) or (op.strategy ~= "BLUE" and Trade.on)
        or (agent and agent.action == "approve")
    if not allowed or Verdict(op) ~= "buy" then return false end
    if best.buyoutAmount > op.max_unit_price or best.buyoutAmount > GetMoney() then return false end
    if not ForeverQuantAction.key then ForeverQuantAction.Bind() end
    Trade.key, Trade.keyIdx = ForeverQuantAction.key, ForeverQuantAction.keyIdx
    if not Trade.keyIdx then return false end
    if op.key then Trade.done[op.key] = true end
    for i = #Trade.queue, 1, -1 do if Trade.queue[i] == op then table.remove(Trade.queue, i) end end
    Trade.MakeReady(op, best.auctionID, best.buyoutAmount)
    return true
end

local function TradeSkip(why)
    if Trade.cur and Trade.cur.guard then Trade.GuardRelease(Trade.cur, Trade.ready and Trade.ready.price) end
    if Trade.cur and Trade.cur.key then Trade.outcome[Trade.cur.key] = "no" end
    if Trade.cur then print(string.format("|cff55ccffFQ|r 跳过 %s：%s", Trade.cur.name or "?", why)) end
    Trade.cur, Trade.ready, Trade.state = nil, nil, "idle"
    buySignal:Hide()
end

--------------------------------------------------------------------------------
-- 同款印证：逐条去查候选的全部挂单，看"同一件装备、同一个后缀"别人挂多少。
--   一件 20s、另外三件 70s 起   -> 市场自己说它值 70s：算已验证，加一星
--   另外几件也只挂 20s 出头     -> 它就值这个价：取消验证，减一星
-- 另外，目标卖价不会高过同款里最便宜的那件（要卖得掉就得比它低）。
-- 扫描只给"最低价 + 件数"，所以这一步要每条单独查一次；结果按挂单缓存 10 分钟。
--------------------------------------------------------------------------------
local Peer = { queue = {}, cache = {}, cur = nil, since = 0 }
ForeverQuantPeer = Peer
local PEER_TTL, PEER_CLEAR, PEER_FLAT, PEER_MIN = 600, 2.0, 1.3, 2      -- 秒；贵多少倍算印证；多接近算"就值这个价"；至少几件同款
function Peer.Busy() return Peer.cur ~= nil or #Peer.queue > 0 end

local function PeerApply(op, p)
    if op.peer or p.n == 0 then return end
    if op.model_stars == nil then op.model_stars, op.model_verified = op.stars or 1, op.verified end
    local buy = op.max_unit_price
    local cap = Undercut(p.low)                                            -- 比同款最便宜的低一点
    -- 同款有两件以上：市场价很明确，目标价就贴着它定，模型估低了也跟着抬上去；只有一件同款时只往下压、不往上抬
    if cap < op.target_unit_price or p.n >= PEER_MIN then
        op.target_unit_price = cap
        op.expected_profit = math.floor(cap * (1 - AH_CUT)) - buy
    end
    local txt
    if p.n >= PEER_MIN and p.low >= buy * PEER_CLEAR and op.expected_profit > 0 then
        op.peer, op.model_verified, op.model_stars = "ok", true, math.min(3, op.model_stars + 1)
        txt = string.format("|cff40ff40同款另 %d 件挂 %s 起|r", p.n, SilverText(p.low))
    elseif p.low < buy * PEER_FLAT or op.expected_profit <= 0 then
        op.peer, op.model_verified, op.model_stars = "flat", false, math.max(1, op.model_stars - 1)
        txt = string.format("|cffff6060同款另 %d 件也只挂 %s|r", p.n, SilverText(p.low))
    else
        op.peer = "weak"                                                   -- 只有一件同款，或者贵得不够多：只列出来，不改判断
        txt = string.format("同款另 %d 件挂 %s 起", p.n, SilverText(p.low))
    end
    op.reason = txt .. " · " .. (op.reason or "")
    op.note = (op.note and (op.note .. "\n") or "") .. "同款挂价（从低到高）：" .. p.text
end

Peer.Apply = PeerApply          -- 给测试用
function Peer.Check(list)           -- 重扫之后调用：有缓存的直接套上，没有的排队去查
    local now = GetTime()
    Peer.queue = {}
    for _, op in ipairs(list) do
        if op.ikey and op.key and not op.peer then
            local c = Peer.cache[op.key]
            if c and now - c.t < PEER_TTL then PeerApply(op, c) else Peer.queue[#Peer.queue + 1] = op; op.peerPending = true end
        end
    end
    table.sort(Peer.queue, function(a, b)                                  -- 最可能要买的先查：标「要」的、星级高的、差价大的
        local wa, wb = a.marked == "want" and 1 or 0, b.marked == "want" and 1 or 0
        if wa ~= wb then return wa > wb end
        if (a.stars or 1) ~= (b.stars or 1) then return (a.stars or 1) > (b.stars or 1) end
        local ga, gb = Gap(a), Gap(b)
        if ga ~= gb then return ga > gb end
        return (a.key or "") < (b.key or "")
    end)
    for k, c in pairs(Peer.cache) do if now - c.t >= PEER_TTL then Peer.cache[k] = nil end end
    ApplyMarks(gearAll); ApplyMarks(gearBudget)
end

local function PeerDone()           -- 一轮查完：按新的星级重排保险，该撤的撤、该买的买
    ApplyMarks(gearAll); ApplyMarks(gearBudget)
    for _, op in ipairs(gearAll) do
        if op.peer == "flat" and op.marked ~= "want" then ForeverQuantTrade.Drop(op) end
    end
    if ForeverQuantTrade.on then
        local n = ForeverQuantTrade.Enqueue()
        if n > 0 then print(string.format("|cff55ccffFQ|r 同款印证后，又有 %d 条进了买入队列。", n)) end
    end
    if frame:IsShown() then Refresh() end
end

Peer.frame, Peer.tick = CreateFrame("Frame"), 0
pcall(Peer.frame.RegisterEvent, Peer.frame, "ITEM_SEARCH_RESULTS_UPDATED")
Peer.frame:SetScript("OnEvent", function()
    local op = Peer.cur
    if not op then return end
    local prices, best = {}, nil
    for i = 1, (C_AuctionHouse.GetNumItemSearchResults(op.ikey) or 0) do
        local info = C_AuctionHouse.GetItemSearchResultInfo(op.ikey, i)
        if info and (info.buyoutAmount or 0) > 0 and not info.containsOwnerItem and not info.containsAccountItem then
            prices[#prices + 1] = info.buyoutAmount
            if info.auctionID and (not best or info.buyoutAmount < best.buyoutAmount) then best = info end
        end
    end
    table.sort(prices)
    Peer.cur, op.peerPending = nil, nil
    if prices[1] and prices[1] <= op.max_unit_price then                   -- 便宜的那件还在，剩下的才是"同款别人的挂价"
        local show = {}
        for i = 1, math.min(#prices, 8) do show[i] = SilverText(prices[i]) end
        local p = { t = GetTime(), n = #prices - 1, low = prices[2] or 0, text = table.concat(show, " / ") .. (#prices > 8 and " …" or "") }
        Peer.cache[op.key] = p
        PeerApply(op, p)
        ApplyMarks(gearAll); ApplyMarks(gearBudget)
        if op.peer == "flat" and op.marked ~= "want" then ForeverQuantTrade.Drop(op)
        elseif not ForeverQuantTrade.Direct(op, best) and ForeverQuantTrade.on then ForeverQuantTrade.Enqueue() end      -- 查完一条就买一条，不等整轮
    end
    if #Peer.queue == 0 then PeerDone() end
end)
Peer.frame:SetScript("OnUpdate", function(_, elapsed)
    Peer.tick = Peer.tick + elapsed
    if Peer.tick < 0.1 then return end
    Peer.tick = 0
    if Peer.cur then
        if GetTime() - Peer.since > 6 then Peer.cur.peerPending = nil; Peer.cur = nil; if #Peer.queue == 0 then PeerDone() end end      -- 查询超时：跳过这条
        return
    end
    if #Peer.queue == 0 then return end
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then
        for _, q in ipairs(Peer.queue) do q.peerPending = nil end
        Peer.queue = {} return
    end
    if ForeverQuantScan.running or Trade.state ~= "idle" or #Trade.queue > 0 or Pricing.cur or Pool.cur or Pool.fav or (Pool.bq and Pool.bq.sent) or not ForeverQuantView.Ready() then return end
    Peer.cur, Peer.since = table.remove(Peer.queue, 1), GetTime()
    if not pcall(ForeverQuantView.Search, Peer.cur.ikey, {}, false) then Peer.cur = nil end
end)

--------------------------------------------------------------------------------
-- 高概率池快扫：不读整个拍卖行，只逐件去查"以前到过二星、三星的那些装备 + 后缀"（三星先查），
-- 加上你标过「要」的。查一件拿到的是它现在的全部挂单，所以同款印证顺手就做了。
-- 全量扫描只隔一段时间做一次，用来发现新面孔和刷新参照价。
--------------------------------------------------------------------------------
local POOL_MIN_STARS, POOL_GAP, POOL_MIN_PROFIT = 2, 2.0, 1500        -- 进池的最低历史星级；目标价至少是现价的几倍；最低净赚（铜）
-- 蓝武超低价扫货的预算：总共 30 金，按档分。档是电脑端按"需求指数 + 日销"定的（两样都算：指数高的值得多压，走量大的也值得）：
--   A 档：指数高或走量很大 —— 单把最多 8 金，价不超过其它挂单中位价的 60% 就收
--   B 档：中等              —— 单把最多 5 金，55%
--   C 档：一般              —— 单把最多 2.5 金，45%（只收特别便宜的）
-- 预算是累计封顶的：C 档合计不超过 5 金，B + C 不超过 15 金，全部加起来不超过 30 金。低档的额度用不完，高档可以用；反过来不行。
-- 只算插件自动扫进来、还没卖掉的蓝武（待上架、在售、去向不明）；你手动买的和控价的货不占这个预算。
Pool.BUDGET = { gold = -1, total = 0, cum = { C = 0, B = 0, A = 0 }, unit = { A = 80000, B = 50000, C = 25000 }, unitEpic = 500000, unitHigh = 500000, recipeCap = 200000, frac = { A = 0.65, B = 0.60, C = 0.50 } }
-- 预算是在「蓝装捡漏」页的输入框里填的（金），存盘里记着；默认 30 金。各档的累计上限按比例跟着变：C 占 1/6，B + C 占一半，其余归 A。
function Pool.SetBudget(gold)
    gold = math.max(0, math.floor(tonumber(gold) or 30))
    if ForeverQuantDB then ForeverQuantDB.blueBudget = gold end
    local B = Pool.BUDGET
    B.gold, B.total = gold, gold * 10000
    B.cum.A, B.cum.B, B.cum.C = B.total, math.floor(B.total / 2), math.floor(B.total / 6)
    -- 单件上限跟着总额走（玩家 2026-11-22：大件就是贵、利润也高，单件放到 100 金，总额 500 金）：
    -- 一件最多占总额的两成（A 档、紫装），B 档一成，C 档半成。500 金 = 100 / 50 / 25 金。
    B.unit.A, B.unit.B, B.unit.C = math.floor(B.total * 0.20), math.floor(B.total * 0.10), math.floor(B.total * 0.05)
    -- 配方收紧（玩家 2026-11-24：掉落配方降价很快，进货小心）：单张最多总额的半成、合计最多一成（500 金 = 25 金 / 50 金）。
    -- 高级防具（玩家 2026-12-01：可以买，要更谨慎，价格范围适当放宽）：单件最多总额的三成（500 金 = 150 金）；
    -- 谨慎体现在买入线上：不分档一律按最严的 C 档折扣（45%），而且要有 3 件以上别的同款可比（别的蓝装是 2 件）。
    B.unitHigh = math.floor(B.total * 0.30)
    B.unitEpic, B.unitRecipe, B.recipeCap = B.unit.A, math.floor(B.total * 0.02), math.floor(B.total * 0.06)    -- 2026-11-30 玩家：配方出货不好，不进贵的、不进多（原来 5% / 10%）
    return B
end
function Pool.Budget()
    local want = (ForeverQuantDB and ForeverQuantDB.blueBudget) or 30
    if Pool.BUDGET.gold ~= want then Pool.SetBudget(want) end
    return Pool.BUDGET
end
function Pool.TierOf(name)
    if not Pool.tiers then
        Pool.tiers = {}
        for _, r in ipairs(data.blue and data.blue.items or {}) do Pool.tiers[r.name] = r.tier or "C" end
    end
    return Pool.tiers[name] or "C"
end
function Pool.BlueSpent()               -- 各档现在压着多少：{ A = , B = , C = , all = }。几秒内重复问就用上次的数
    if Pool.blueHeldAt and GetTime() - Pool.blueHeldAt < 5 and Pool.blueSpent then return Pool.blueSpent end
    local sp, Lg = { A = 0, B = 0, C = 0, all = 0, recipe = 0 }, ForeverQuantLedger
    if Lg and Lg.Build then
        Lg.Build()
        if not Pool.recipeIds then
            Pool.recipeIds = {}
            for _, r in ipairs(recipes) do Pool.recipeIds[r.item_id] = true end
        end
        for _, r in ipairs(Lg.rows or {}) do
            if r.ab and (r.status == "held" or r.status == "open" or r.status == "unknown") then
                sp.all = sp.all + (r.cost or 0)
                if r.item_id and Pool.recipeIds[r.item_id] then sp.recipe = sp.recipe + (r.cost or 0)      -- 配方不分档，不占 C 档的份额
                else local t = Pool.TierOf(r.name); sp[t] = sp[t] + (r.cost or 0) end
            end
        end
    end
    Pool.blueSpent, Pool.blueHeldAt = sp, GetTime()
    return sp
end
function Pool.BlueHeld() return Pool.BlueSpent().all end
-- 这一档再花这么多钱行不行：返回 (行不行, 不行的原因)
function Pool.BudgetOk(tier, price, epic, recipe, careful)
    local B, sp = Pool.Budget(), Pool.BlueSpent()
    tier = B.unit[tier] and tier or "C"
    if recipe and (sp.recipe or 0) + price > B.recipeCap then
        return false, string.format("配方合计已压 %s，再买就超过 %s 的上限", SilverText(sp.recipe or 0), SilverText(B.recipeCap))
    end
    -- 紫武单把上限另算：50 金（玩家 2026-11-20 定的），不分档；总额还是和蓝装共用那一个预算
    if recipe then                                      -- 配方不分档：只看单张上限、配方合计（上面）和总额
        if price > B.unitRecipe then return false, string.format("超过配方单张 %s 的上限", SilverText(B.unitRecipe)) end
        if sp.all + price > B.total then return false, string.format("蓝装 / 配方预算不够了（已压 %s，上限 %s）", SilverText(sp.all), SilverText(B.total)) end
        return true
    elseif careful then                                  -- 高级防具（40 级以上的蓝甲、所有紫甲）：单件上限放宽，不分档
        if price > B.unitHigh then return false, string.format("超过高级防具单件 %s 的上限", SilverText(B.unitHigh)) end
    elseif epic then
        if price > B.unitEpic then return false, string.format("超过紫装单件 %s 的上限", SilverText(B.unitEpic)) end
    elseif price > B.unit[tier] then return false, string.format("超过 %s 档单把 %s 的上限", tier, SilverText(B.unit[tier])) end
    local used = { C = sp.C, B = sp.B + sp.C, A = sp.all }
    local order = { C = { "C", "B", "A" }, B = { "B", "A" }, A = { "A" } }
    for _, k in ipairs(order[tier]) do
        if used[k] + price > B.cum[k] then
            return false, string.format("蓝装预算不够了（%s 档及以下已压 %s，上限 %s）", k, SilverText(used[k]), SilverText(B.cum[k]))
        end
    end
    return true
end
local BLUE_FRAC = 0.6                                                -- 蓝武：现价不超过"其它挂单中位价"的几成才提醒
local POOL_MIN_TARGET, POOL_MAX = 3000, 100                          -- 能卖的价低于这个数的不进池（赚头太薄）；池子最多100件（玩家2026-12-21定的硬上限）
-- 快扫池动态目标：单轮从一批快扫的实测耗时反馈，快就小幅加，慢/超时就减。
-- 玩家要求突破实际偏好位（曾只有42/74）的上限：目标最高100；超出偏好位的部分用逐件轮查，不让 favCap 锁死池子总量。
Pool.CAP_MIN, Pool.CAP_STEP, Pool.CAP_FAST, Pool.CAP_SLOW = 24, 4, 1.5, 2.5
function Pool.HardCap()
    return POOL_MAX
end
function Pool.TargetCap()
    local db = ForeverQuantDB or {}
    local hard = Pool.HardCap()
    local cap = tonumber(db.quickPoolCap) or math.min(hard, 60)
    return math.max(Pool.CAP_MIN, math.min(hard, cap))
end
function Pool.TuneCap()
    if not ForeverQuantDB or Pool.how ~= "偏好批量" or not Pool.took then return end
    local old = Pool.TargetCap()
    local hard = Pool.HardCap()
    local ema = tonumber(ForeverQuantDB.quickPoolEma) or Pool.took
    ema = ema * 0.65 + Pool.took * 0.35
    ForeverQuantDB.quickPoolEma = ema
    local new = old
    if (Pool.timeouts or 0) > 0 then
        new = old - Pool.CAP_STEP * 2
    elseif ema > Pool.CAP_SLOW then
        new = old - Pool.CAP_STEP
    elseif ema < Pool.CAP_FAST and (Pool.n or 0) >= old then
        new = old + Pool.CAP_STEP
    end
    new = math.max(Pool.CAP_MIN, math.min(hard, new))
    if new ~= old then
        ForeverQuantDB.quickPoolCap = new
        print(string.format("|cff55ccffFQ|r 快扫池调节：%d → %d 件（本轮 %.1f 秒，平滑 %.1f 秒；上限 %d）。",
            old, new, Pool.took, ema, hard))
    elseif tonumber(ForeverQuantDB.quickPoolCap) ~= new then
        ForeverQuantDB.quickPoolCap = new                         -- 上限变小后也把存盘值钳回，不然下次会虚高
    end
end
function Pool.Busy() return Pool.cur ~= nil or Pool.fav ~= nil or Pool.bq ~= nil or #Pool.queue > 0 end
-- 打分规则换了（电脑端导出的规则版本号变了）：存盘里"以前到过几星"是按旧规则打的，不能再拿来决定进不进池、更不能拿来当买入的星级。
-- 做法：星级归到一星、"已验证"去掉，货本身留着（物品等级、你标的「要」都还在）；它下次被按新规则扫到并达标，自然回到池里。
-- 返回清掉了几件二星以上的。
function Pool.RuleReset()
    local db, ver = ForeverQuantDB, tostring(RULE and RULE.ver or "0")
    if db.ruleVer == ver then return 0 end
    local n = 0
    for _, v in pairs(db.known or {}) do
        if (v.best or v.stars or 1) >= 2 then n = n + 1 end
        v.best, v.stars, v.verified, v.si = nil, 1, false, nil
    end
    db.ruleVer, db.ruleAt = ver, time()
    return n
end
-- 返回这一轮要查的名单。池子有上限（偏好位，最多 100），所以排序就是去留。玩家 2026-11-17 定的：放最好卖的，蓝装也放进来。
--   好卖 = 我们自己卖出过的次数 × 卖出率（卖出 ÷ (卖出 + 最近一周流拍)，各加 1 垫底，免得卖过一次就算百分之百）。
--   绿装：你标「要」的、我们正挂着的最先（后者是为了看得见被压价）；其余按好卖程度排，一样好卖的看差价。
--         没卖出过的排在所有卖出过的后面，它们之间按差价排——位子有空才轮得到。
--   蓝装：要盯的那些（电脑端给了买入线的）按好卖程度排，一样的看档位（A > B > C），再看行情站的日销。
--   位子怎么分：蓝装最多占 Pool.BLUE_SLOTS 个；哪边不够用，空出来的给另一边。
Pool.BLUE_SLOTS = 40
function Pool.Sell(name)                 -- 好卖程度，和 (卖出过几次, 最近一周流拍几次)
    local st = Trade.Stock()[name]
    local ever, exp = st and st.ever or 0, st and st.exp or 0
    return ever * (ever + 1) / (ever + exp + 2), ever, exp
end
function Pool.Build()
    local list, blues, marks = {}, {}, ForeverQuantDB.marks or {}
    for _, kn in pairs(ForeverQuantDB.known or {}) do
        if kn.id and kn.name then
            local mark = MarkOf(marks[kn.id .. ":" .. (kn.suffix or 0)])
            local best = (mark == "want") and 4 or (kn.best or kn.stars or 1)
            local mine = Trade.Stock()[kn.name]
            local held = mine and (mine.open or 0) > 0                 -- 我们正挂着的货不看星级也盯着（保护性收货要看得见它被压价）
            if mark ~= "no" and (best >= POOL_MIN_STARS or held) and (kn.suffix or 0) ~= 0
                and (mark == "want" or held or (kn.target or 0) >= POOL_MIN_TARGET) then
                local ilvl = kn.ilvl or select(4, ItemInfo(kn.id))
                if ilvl then
                    local sell, ever = Pool.Sell(kn.name)
                    list[#list + 1] = { kn = kn, best = best, ilvl = ilvl, want = (mark == "want") and 1 or 0, mine = held and 1 or 0,
                                        sold = ever, sell = sell, margin = (kn.target or 0) - (kn.buy or 0) }
                end
            end
        end
    end
    table.sort(list, function(a, b)
        if a.mine ~= b.mine then return a.mine > b.mine end
        if a.want ~= b.want then return a.want > b.want end
        if a.sell ~= b.sell then return a.sell > b.sell end
        if a.margin ~= b.margin then return a.margin > b.margin end
        return a.kn.id < b.kn.id
    end)
    local TIER = { A = 3, B = 2, C = 1 }
    for id, e in pairs(Pool.BlueEntries and Pool.BlueEntries() or {}) do
        local seen = Pool.keys and Pool.keys[id .. ":0"]           -- 拍卖行给过的物品键里的物品等级，比行情站的可靠
        if seen and seen.itemLevel then e.ilvl = seen.itemLevel end
        if (e.ilvl or 0) > 0 then
            local sell, ever = Pool.Sell(e.kn.name)
            e.sell, e.sold, e.want, e.mine, e.margin = sell, ever, 0, 0, (e.kn.target or 0) - (e.kn.buy or 0)
            e.rank, e.spd = TIER[e.kn.tier or "C"] or (e.kn.ctl and 4) or 1, e.spd or 0
            blues[#blues + 1] = e
        end
    end
    table.sort(blues, function(a, b)
        if a.sell ~= b.sell then return a.sell > b.sell end
        if a.rank ~= b.rank then return a.rank > b.rank end
        if a.spd ~= b.spd then return a.spd > b.spd end
        return a.kn.id < b.kn.id
    end)
    local cap = Pool.TargetCap()
    Pool.cap = cap                                                         -- 给 /fq selfcheck 和面板读；随单轮耗时动态调整
    -- 正挂着的绿装必须在每一轮快扫里，保护性收货才能在日常被压价时也看得见。
    -- 以前蓝装先拿满40个位子；cap 降到42时绿装只剩2位，大多数在挂绿装永远轮不到。
    local must = 0
    for _, e in ipairs(list) do if e.mine > 0 then must = must + 1 end end
    local capacity = math.max(cap, must)
    local nb = math.min(#blues, math.max(0, capacity - must), math.max(Pool.BLUE_SLOTS, capacity - #list))
    local ng = math.min(#list, capacity - nb)
    for i = #list, ng + 1, -1 do list[i] = nil end
    for i = 1, nb do list[#list + 1] = blues[i] end
    Pool.nGreen, Pool.nBlue = ng, nb
    Pool.nHeld = must
    return list
end
function Pool.Size() return #Pool.Build() end
-- 批量查：把池里的物品设成拍卖行的"偏好"，一次查询拿回所有偏好物品的最低价；只有够便宜的才逐件细查（看同款挂价）。
-- 只管自己设进去的偏好（记在存盘的 favSet 里），你手动收藏的不动；池子里放不进偏好的（满了）照旧逐件查。
local function FavKey(id, suffix) return id .. ":" .. (suffix or 0) end
local function PoolCheap(kn, price)                         -- 这个价值不值得细查 / 做成候选
    if kn.blue then return price <= kn.line or kn.agentPrice ~= nil end -- 蓝色武器：低于实时买入线，或满足智能价格函数
    local own = price <= Trade.FAST.maxPrice and Trade.Fast(kn.name)                   -- 老主顾：按自己的成交价，1.6 倍就够
    if own and own >= price * Trade.FAST.gap and math.floor(own * (1 - AH_CUT)) - price >= POOL_MIN_PROFIT then return true end
    return price * POOL_GAP <= kn.target and math.floor(kn.target * (1 - AH_CUT)) - price >= POOL_MIN_PROFIT
end
local function FavUsable()
    local A = C_AuctionHouse
    if Pool.favBroken or not (A.SearchForFavorites and A.SetFavoriteItem and A.MakeItemKey) then return false end
    if A.FavoritesAreAvailable and not A.FavoritesAreAvailable() then return false end
    return true
end
local function FavSync(list)        -- 让"我设的偏好"和池子一致；返回没能放进偏好的条目
    ForeverQuantDB.favSet = ForeverQuantDB.favSet or {}
    local set, want, rest = ForeverQuantDB.favSet, {}, {}
    local cap = ForeverQuantDB.favCap                      -- 偏好位能放几件：第一次碰到"满了"时记下来
    if cap and cap < POOL_MAX and C_AuctionHouse.HasMaxFavorites and not C_AuctionHouse.HasMaxFavorites() then
        local n = 0
        for _ in pairs(set) do n = n + 1 end
        if n >= cap then                                   -- 我们的都放进去了、客户端还有空位：上限慢慢放回去
            cap = math.min(POOL_MAX, cap + 5)
            ForeverQuantDB.favCap = cap
        end
    end
    for i, e in ipairs(list) do
        if not cap or i <= cap then want[FavKey(e.kn.id, e.kn.suffix)] = e end      -- 只有排在前 cap 位的该占偏好位
    end
    for k, v in pairs(set) do                              -- 出了池子的：取消偏好
        if not want[k] then
            local ok, key = pcall(C_AuctionHouse.MakeItemKey, v.id, v.ilvl, v.suffix)
            if ok and key then pcall(C_AuctionHouse.SetFavoriteItem, key, false) end
            set[k] = nil
        end
    end
    for i, e in ipairs(list) do
        local k = FavKey(e.kn.id, e.kn.suffix)
        if not set[k] then
            local full = (cap and i > cap) or (C_AuctionHouse.HasMaxFavorites and C_AuctionHouse.HasMaxFavorites())
            local ok, key = pcall(C_AuctionHouse.MakeItemKey, e.kn.id, e.ilvl, e.kn.suffix or 0)
            if not full and ok and key and pcall(C_AuctionHouse.SetFavoriteItem, key, true) then
                set[k] = { id = e.kn.id, ilvl = e.ilvl, suffix = e.kn.suffix or 0 }
            else
                -- 客户端说偏好满了，而我们占的还不到上限：说明别的东西占着位（你自己收藏的，或以前没清干净的）。
                -- 把上限降到现在实际占到的数，下一轮起只按优先级在这个数以内换，不再往里硬塞。
                if full and not (cap and i > cap) then
                    local n = 0
                    for _ in pairs(set) do n = n + 1 end
                    if not cap or n < cap then
                        ForeverQuantDB.favCap = n
                        cap = n
                    end
                end
                rest[#rest + 1] = e
            end
        end
    end
    return rest
end
function Pool.Start()
    if Pool.Busy() then return false end
    local list = Pool.Build()
    Pool.queue, Pool.hits, Pool.timeouts, Pool.startedAt, Pool.n, Pool.detail, Pool.blueN = {}, 0, 0, GetTime(), #list, 0, nil
    if Pool.n == 0 then return false end
    -- 快扫就只做快扫：不在后面顺带扫蓝武。蓝武有自己的定时器（「自动管理蓝装」开着时每 30 秒一遍，插在两轮快扫之间）
    if FavUsable() then
        local rest = FavSync(list)
        Pool.list, Pool.rest, Pool.how = list, rest, "偏好批量"
        Pool.fav = { since = GetTime(), sent = false }     -- 查询在 OnUpdate 里发（要等限流放行）
    else
        Pool.queue, Pool.how, Pool.detail = list, "逐件", #list
    end
    return true
end
-- 偏好批量查的结果回来了：挑出够便宜的去细查
function Pool.FavResults(results)
    local low = {}
    for _, r in ipairs(results or {}) do
        local k = r.itemKey
        if k and (r.minPrice or 0) > 0 then
            local key = FavKey(k.itemID, k.itemSuffix or 0)
            if not low[key] or r.minPrice < low[key] then low[key] = r.minPrice end
            Pool.keys = Pool.keys or {}
            Pool.keys[key] = k                              -- 拍卖行自己给的物品键：细查时直接用，比自己拼的可靠
        end
    end
    local seen = 0
    for _ in pairs(low) do seen = seen + 1 end
    Pool.favSeen = seen                                     -- 批量查回来了几件有货的；一直是 0 说明这条路不通
    Pool.favEmpty = (seen == 0) and ((Pool.favEmpty or 0) + 1) or 0
    if Pool.favEmpty >= 3 then
        Pool.favBroken = true
        print("|cff55ccffFQ|r 偏好批量查连着三轮什么都没返回，快扫改回逐件查。")
    end
    local q, inFav, over = {}, ForeverQuantDB.favSet or {}, {}
    for _, e in ipairs(Pool.list or {}) do
        local kn = e.kn
        local key = FavKey(kn.id, kn.suffix)
        local price = low[key]
        if not inFav[key] then
            over[#over + 1] = e                             -- 没进偏好的：下面轮流查
        elseif Pool.favBroken then
            q[#q + 1] = e                                   -- 刚判定批量不可靠：这一轮就全部逐件查
        elseif price and PoolCheap(kn, price) then
            q[#q + 1] = e                                   -- 够便宜：细查同款
        elseif price and not kn.blue and Trade.GuardWant(kn.name, price, 0) then
            q[#q + 1] = e                                   -- 我们挂着的货被人压到收货线以下：细查，看要不要保护性收货
        end
        if price and not kn.blue then Trade.GuardSee(kn.name, kn.id, price); Trade.UnderSee(kn.name, kn.id, price) end
    end
    local TAKE = 6                                          -- 偏好位以外的，每轮轮流逐件查 6 件
    Pool.rot = Pool.rot or 0
    for i = 1, math.min(TAKE, #over) do q[#q + 1] = over[(Pool.rot + i - 1) % #over + 1] end
    if #over > 0 then Pool.rot = (Pool.rot + TAKE) % #over end
    Pool.over = #over
    Pool.fav, Pool.list, Pool.rest = nil, nil, nil
    Pool.queue, Pool.detail = q, #q
    return q
end
-- 查到了某件池内装备现在的挂单（已按价格从低到高排好）：够便宜就做成一条候选
-- 买断重挂（玩家 2026-12-06 定的新动作，起因是高尚斗篷）：一件蓝 / 紫装现在挂得比一周的参照价低很多，而整个拍卖行在售的没几件、
-- 日销又大、全买下来花不了多少——那就把低价的那几件全买断，按参照价重挂。和普通的蓝装捡漏不一样：捡漏要求"比别的挂单便宜得多"，
-- 所有人都挂得低的时候它一件不买；买断正是做这种时候。一轮扫货买最便宜的一件，下一轮接着买，直到低价的买完。
-- 条件（都满足才买，/fq corner 看、/fq corner off 关）：
--   · 低价单 = 挂价不超过参照价的 frac（七成）；买下来按重挂价卖、扣掉抽成，每一件都要净赚两成以上
--   · 全拍卖行别人挂的这件货不超过 maxListed 件（在售少）；行情站的日销不低于 minSpd（卖得动）
--   · 低价单 + 我们手里已有的，不超过 min(maxHold, 日销的一半)（半天卖得完）；合计本钱不超过蓝装预算的 capFrac（总价可控）
--   · 重挂价 = 参照价，上面还有别人的单子就比最便宜的那件低一点；重挂价要不低于参照价的 keep（上面那些也挂得低，说明行情就是低了，不做）
-- 参照价是电脑端按行情站一周的价给的（不是此刻的挂价）；配方、控价的货不走这条。归「蓝装买入」开关管，占蓝装预算的总额。
Pool.CORNER = { frac = 0.70, maxListed = 8, minSpd = 5, maxHold = 6, capFrac = 0.20, keep = 0.85, net = 0.20 }
function Pool.CornerOn() return not (ForeverQuantDB and ForeverQuantDB.cornerOff) end
function Pool.Corner(kn, spd, prices)                      -- 返回 计划 { target, n, cost, have }；或者 nil 加一句为什么不做
    local C = Pool.CORNER
    local ref = kn.ref0 or kn.target or 0
    if not Pool.CornerOn() or kn.recipe or kn.ctl or kn.bid or kn.nobuy or ref <= 0 then return nil, "不适用" end      -- nobuy：高价紫装只盯不买，也不买断
    if (spd or 0) < C.minSpd then return nil, "日销不够" end
    if #prices > C.maxListed then return nil, "在售太多" end
    local n, cost, rest = 0, 0, nil
    for _, p in ipairs(prices) do
        if p <= ref * C.frac then n, cost = n + 1, cost + p else rest = rest or p end
    end
    if n == 0 then return nil, "没有低价单" end
    local target = ref
    if rest then target = math.min(ref, Undercut(rest)) end
    if target < ref * C.keep then return nil, "上面的挂单也不高" end
    for i = 1, n do
        if math.floor(target * (1 - AH_CUT)) - prices[i] < prices[i] * C.net then return nil, "有的低价单赚不到两成" end
    end
    local have = (Trade.Stock()[kn.name] or {}).have or 0
    if have + n > math.min(C.maxHold, math.max(2, math.floor(spd / 2))) then return nil, "低价单太多，半天卖不完" end
    if cost + have * prices[1] > math.floor(Pool.Budget().total * C.capFrac) then return nil, "合计本钱超过上限" end
    return { target = target, n = n, cost = cost, have = have }
end
function Pool.Judge(e, prices)
    local kn, low = e.kn, prices[1]
    if not low then return nil end
    if kn.blue then
        -- 蓝武：光比历史价低不算便宜，要比"现在别人挂的价"低得多才算。别的挂单的中位价就是此刻的市价；
        -- 二十把都挂 1.3 金的时候，1.28 金那把不是漏，是行情（历史上卖过 2 金也没用）。
        local n, wall = #prices - 1, kn.ref0 or kn.target
        kn.ref0 = wall
        if n >= 1 then wall = math.min(wall, prices[1 + math.ceil(n / 2)]) end
        kn.target, kn.line, kn.wall, kn.others = wall, math.floor(wall * (Pool.BUDGET.frac[kn.careful and "C" or kn.tier or "C"] or BLUE_FRAC)), wall, n
        if kn.ctl then kn.target, kn.line = kn.ctl.ask, kn.ctl.bid end      -- 控价的货不看别人挂多少：低于收货线就提醒
        if kn.bid then kn.line = kn.bid end                                 -- 你定了收购价的配方：线就是你定的价，不看别人挂多少
        kn.agentPrice = ForeverQuantAgent and ForeverQuantAgent.PriceRule(
            { strategy = "BLUE", item_id = kn.id, max_unit_price = low, target_unit_price = kn.target,
              tier = kn.tier or "C", armor = kn.armor, epic = kn.epic, careful = kn.careful,
              spd = e.spd, others = kn.others }) or nil
    end
    if kn.blue then
        local cp = Pool.Corner(kn, e.spd, prices)
        if cp then
            local key = kn.id .. ":0:" .. low .. ":k" .. cp.n                  -- 同价的低价单不止一件：每买掉一件，键就换一个
            for _, op in ipairs(gearAll) do if op.key == key then return nil end end
            local op = { item_id = kn.id, suffix_id = 0, name = kn.name, strategy = "BLUE", ikey = e.ikey, key = key, corner = cp, peer = "weak",
                stars = 3, verified = true, isNew = true, tier = kn.tier or "C", epic = kn.epic, careful = kn.careful,
                max_unit_price = low, target_unit_price = cp.target, max_quantity = 1, expected_profit = math.floor(cp.target * (1 - AH_CUT)) - low, score = 0,
                reason = string.format("|cffff8000买断重挂|r 在售只有 %d 件、日销 %.0f；低价单 %d 件共 %s（这件 %s），买断后按 %s 重挂", #prices, e.spd or 0, cp.n, SilverText(cp.cost), SilverText(low), SilverText(cp.target)),
                note = "买断重挂：这件货现在挂得比一周的参照价低很多，在售少、日销大，把低价的全买下来按参照价重挂。一轮买一件，下一轮接着买。/fq corner off 关掉。" }
            Pool.blueOps = Pool.blueOps or {}
            Pool.blueOps[kn.id] = op
            if Pool.cornerSaid ~= key then
                Pool.cornerSaid = key
                print(string.format("|cff55ccffFQ|r |cffff8000买断重挂|r %s：在售 %d 件，其中 %d 件挂在 %s 以下（共 %s），买断后按 %s 重挂。%s", kn.name, #prices, cp.n,
                    SilverText(math.floor((kn.ref0 or 0) * Pool.CORNER.frac)), SilverText(cp.cost), SilverText(cp.target), Trade.blue.buy and "" or "「蓝装买入」没开，只提醒。"))
            end
            return op
        end
    end
    local profit = math.floor(kn.target * (1 - AH_CUT)) - low
    -- 我们正挂着这种货、对方压到了收货线以下：一律按保护性收货走，哪怕它便宜到本来也算"够便宜"。
    -- （以前是"够便宜的走普通候选"，2026-11-18 起普通候选手里有 1 件就算囤够了，结果压得越狠的反而被「囤够了」拦下不收。）
    local mineOpen = (Trade.Stock()[kn.name] or {}).open or 0          -- 查回来的挂单里有我们自己的那几件：数"别人的同款"时要去掉
    local guard = not kn.blue and Trade.GuardWant(kn.name, low, math.max(0, #prices - mineOpen))
    if not PoolCheap(kn, low) and not guard then return nil end
    local key = kn.id .. ":" .. (kn.suffix or 0) .. ":" .. low
    for _, op in ipairs(gearAll) do if op.key == key then return nil end end          -- 名单里已经有这条挂单了
    if guard then                                          -- 保护性收货（规则见 Trade.GUARD）：买下来按我们自己的挂价重挂
        local line, mine, nMine = Trade.GuardLine(kn.name)
        Trade.GuardCount(kn.name, low)
        return { item_id = kn.id, suffix_id = kn.suffix or 0, name = kn.name, strategy = "GEAR", ikey = e.ikey, key = key, guard = true,
            stars = 3, verified = true, marked = "want", wantGap = 0, isNew = true, peer = "ok",
            max_unit_price = low, target_unit_price = mine, max_quantity = 1, expected_profit = math.floor(mine * (1 - AH_CUT)) - low, score = 0,
            reason = string.format("保护性收货 · 我们挂着 %d 件 %s 起，这件只挂 %d%%", nMine, SilverText(mine), math.floor(low * 100 / mine + 0.5)) }
    end
    local op = { item_id = kn.id, suffix_id = kn.suffix or 0, name = kn.name, strategy = kn.blue and "BLUE" or "GEAR", ikey = e.ikey, key = key,
        stars = kn.best or kn.stars or 1, verified = kn.verified and true or false, isNew = true, si = kn.si,
        max_unit_price = low, target_unit_price = kn.target, max_quantity = 1, expected_profit = profit, score = 0,
        reason = string.format("高概率池 · 以前到过 %d 星", kn.best or kn.stars or 1),
        note = "这条是快扫查到的：目标价沿用它上次出现在名单里时的估价，没有重新按全市场算。" }
    local show = {}
    for i = 1, math.min(#prices, 8) do show[i] = SilverText(prices[i]) end
    if not kn.blue then
        Peer.Apply(op, { t = GetTime(), n = #prices - 1, low = prices[2] or 0, text = table.concat(show, " / ") })
    else
        -- 蓝武的价值看一周的价格记录，不看此刻的同款：两把都挂得便宜是两次机会，不是"它就值这个价"；挂价也不跟着同款往上抬
        op.peer = "weak"
        -- 高价紫装（电脑端标了 nobuy）：只提醒不买，预算够也不买（玩家 2026-12-11：「高价紫装盯住不买，我来定规则」）
        op.blueAuto = (kn.others or 0) >= (kn.careful and 2 or 2) and not kn.ctl and not kn.nobuy
        op.ctlBuy = kn.ctl and true or nil                           -- 控价的货：收货线以下的买掉（有件数上限）
        op.reason = string.format("|cff0070dd%s（%s）|r 另 %d 件的中位价 %s，这件只有它的 %d%%%s", kn.recipe and "掉落配方" or kn.armor and "蓝色防具" or "蓝色武器", kn.blue, kn.others or 0, SilverText(kn.target), math.floor(low * 100 / kn.target + 0.5),
            (kn.nobuy and " · 高价紫装，只提醒不买") or (not op.blueAuto and " · 可比的太少，只提醒") or (not kn.ctl and select(2, Pool.BudgetOk(kn.tier, low, kn.epic, kn.recipe, kn.careful)) and (" · " .. select(2, Pool.BudgetOk(kn.tier, low, kn.epic, kn.recipe, kn.careful)) .. "，只提醒")) or "")
        op.tier = kn.tier or "C"
        op.armor, op.spd, op.others = kn.armor and true or false, e.spd, kn.others
        op.epic, op.recipe, op.careful, op.nobuy = kn.epic, kn.recipe, kn.careful, kn.nobuy
        if kn.bid then                                               -- 你定的收购价：算你亲手买的，不看开关、不占蓝装预算、不要求有同款可比
            op.bid, op.manual, op.blueAuto = kn.bid, true, true
            op.reason = string.format("|cffffd040配方收购|r 你定的收购价 %s，这张 %s", SilverText(kn.bid), SilverText(low))
        end
        Pool.blueOps = Pool.blueOps or {}
        Pool.blueOps[kn.id] = op                                     -- 「蓝装捡漏」页那一行用它（目标卖价、理由、建议）
        op.note = "蓝色武器的超低价单：参照卖价是此刻其它挂单的中位价（不高于行情站一周的价）；没有其它挂单时才用行情站的价。另有两把以上同款可比时，「自动买入」开着就直接买；可比的不足两把时只提醒，要买点「要」。"
            .. "\n现在的挂价（从低到高）：" .. table.concat(show, " / ")
        if kn.ctl then
            local cheap = 0
            for _, pz in ipairs(prices) do if pz <= kn.ctl.bid then cheap = cheap + 1 end end
            op.reason = string.format("|cffff8000控价|r 有 %d 把挂在收货线 %s 以下（最低 %s）· 「自动买入」开着就收，手里加挂着满 %d 把为止", cheap, SilverText(kn.ctl.bid), SilverText(low), kn.ctl.maxUnits or 12)
            if kn.ctl.saidLow ~= low or time() - (kn.ctl.saidAt or 0) > 600 then      -- 同一个价十分钟内只说一次
                kn.ctl.saidLow, kn.ctl.saidAt = low, time()
                print(string.format("|cff55ccffFQ|r |cffff8000控价提醒|r %s：有 %d 把挂在 %s 以下，最低 %s。", kn.name, cheap, SilverText(kn.ctl.bid), SilverText(low)))
            end
        else
        print(string.format("|cff55ccffFQ|r |cff0070dd%s低价单|r %s：现在 %s，其它挂单中位 %s。%s", kn.recipe and "掉落配方" or kn.armor and "蓝色防具" or "蓝色武器", kn.name, SilverText(low), SilverText(kn.target),
            op.blueAuto and "「自动买入」开着会直接买。" or "可比的挂单太少，不自动买；要买在「绿装捡漏」里点「要」。"))
        end
    end
    return op
end
-- 蓝色武器单独扫一遍：每轮自动扫货（快扫或全量）之后做。一次浏览查询把 40 级以下的蓝色武器全拿回来（每把的最低价），
-- 和要盯的那些对一下，够便宜的再逐件细查。这一遍不占偏好位、不用自己拼物品键，所有要盯的蓝武都看得到；
-- 其中最好卖的那几十把另外也放进偏好池（见 Pool.Build），每轮快扫都查，不用等这一遍。
function Pool.BlueEntries()
    local out, marks = {}, ForeverQuantDB.marks or {}
    for _, r in ipairs(data.blue and data.blue.items or {}) do
        local ctl = Trade.Control(r.name)
        if ctl then                                         -- 控价的货：收货线和挂价都用你定的
            out[r.item_id] = { kn = { id = r.item_id, name = r.name, suffix = 0, target = ctl.ask, buy = ctl.bid, best = 2, stars = 2,
                                      blue = "控价", line = ctl.bid, ctl = ctl }, best = 2, ilvl = r.ilvl or 0, blue = 1 }
        elseif r.snipe and (r.line or 0) > 0 then
            out[r.item_id] = { kn = { id = r.item_id, name = r.name, suffix = 0, target = r.ref, buy = r.line, best = 2, stars = 2,
                                      blue = r.snipe .. "·" .. (r.tier or "C") .. "档", line = r.line, tier = r.tier or "C", armor = r.armor, epic = r.epic, careful = r.careful, nobuy = r.nobuy }, best = 2, ilvl = r.ilvl or 0, blue = 1, spd = r.spd }
        end
    end
    return out
end
function Pool.BlueResults(results)
    local ents, q, seen = Pool.BlueEntries(), {}, 0
    -- 这一遍把 40 级以下的蓝色武器全拿回来了：每把的最低价和在售件数都记下，「蓝色武器」页的现价用它（没出现的 = 现在没货）
    local livePx = {}
    for _, r in ipairs(results or {}) do
        local k = r.itemKey
        if k and k.itemID and (r.minPrice or 0) > 0 then
            local e = livePx[k.itemID]
            if not e then livePx[k.itemID] = { price = r.minPrice, qty = r.totalQuantity or 1 }
            else e.price, e.qty = math.min(e.price, r.minPrice), e.qty + (r.totalQuantity or 1) end
        end
    end
    Pool.blueLive, Pool.blueLiveAt = livePx, time()
    Pool.blueWatchN = 0
    for _ in pairs(ents) do Pool.blueWatchN = Pool.blueWatchN + 1 end
    if Pool.pull then
        Pool.pull = nil
        local n = 0
        for _ in pairs(livePx) do n = n + 1 end
        print(string.format("|cff55ccffFQ|r 蓝色武器现价已刷新：拍卖行现在有 %d 种在卖。", n))
    end
    if Pool.ctlScan then                                   -- 只为控价的货扫的这一遍：别的蓝武不看
        for id, e in pairs(ents) do if not e.kn.ctl then ents[id] = nil end end
        Pool.ctlScan = nil
    end
    Pool.keys = Pool.keys or {}
    for _, r in ipairs(results or {}) do
        local k = r.itemKey
        local e = k and (k.itemSuffix or 0) == 0 and ents[k.itemID]
        if e and (r.minPrice or 0) > 0 then
            seen = seen + 1
            if not e.low or r.minPrice < e.low then e.low, e.key = r.minPrice, k end
        end
    end
    for id, e in pairs(ents) do
        local lv = livePx[id]
        local maybe = Pool.CornerOn() and e.low and (e.spd or 0) >= Pool.CORNER.minSpd and lv and lv.qty <= Pool.CORNER.maxListed + 4
            and e.low <= (e.kn.target or 0) * Pool.CORNER.frac          -- 可能够得上「买断重挂」：也细查
        if e.low and (e.low <= e.kn.line or maybe) then    -- 比行情站的买入线便宜：细查它现在的全部挂单再定
            Pool.keys[id .. ":0"] = e.key
            e.ilvl = e.key.itemLevel or e.ilvl
            q[#q + 1] = e
        end
    end
    Pool.blueSeen, Pool.blueAt = seen, GetTime()
    return q
end
-- 掉落配方的超低价单（2026-11-20，玩家要的"配方也自己买，一开始谨慎些"）：走蓝装同一条路——
-- 一次浏览把拍卖行的配方全拿回来，比电脑端买入线便宜的再细查全部挂单，要低于"其它挂单中位价"的 45%（C 档的折扣，最严的一档）、
-- 另有两张以上同款可比才自动买。谨慎的地方：只盯电脑端点了名的（日销 5 张以上、平时 1 金以上、不在跌）；单张不超过 C 档上限（2 金 50 银）；
-- 配方合计压着的本钱不超过 Pool.BUDGET.recipeCap（总额的 6%），单张不超过总额的 2%；手里有一张同款就不再买。归「蓝装买入 / 蓝装上架」两个开关管，占蓝装预算。
function Pool.RecipeEntries()
    local out, marks = {}, ForeverQuantDB.marks or {}
    local bids, stock = ForeverQuantDB.recipeBid or {}, Trade.Stock()
    for _, r in ipairs(recipes) do
        local b = bids[r.item_id]
        if b and ((stock[r.name] or {}).have or 0) < (b.n or 1) then      -- 你定了收购价的：手里（待上架 + 挂着）不到你要的张数就一直收
            out[r.item_id] = { kn = { id = r.item_id, name = r.name, suffix = 0, target = r.ref or r.typ or b.price, buy = b.price, best = 2, stars = 2,
                                      blue = "配方·收购", line = b.price, tier = "C", recipe = true, bid = b.price }, best = 2, ilvl = 0, blue = 1, spd = r.sold_per_day }
        elseif b then                                                    -- 收够了：这一种先不看
        elseif r.snipe and (r.line or 0) > 0 then
            out[r.item_id] = { kn = { id = r.item_id, name = r.name, suffix = 0, target = r.ref, buy = r.line, best = 2, stars = 2,
                                      blue = "配方·C档", line = r.line, tier = "C", recipe = true }, best = 2, ilvl = 0, blue = 1, spd = r.sold_per_day }
        end
    end
    return out
end
function Pool.RecipeState()                -- 配方页底下那行字：自动买现在盯着多少、上一遍看到多少
    local n = 0
    for _ in pairs(Pool.RecipeEntries()) do n = n + 1 end
    local sp = Pool.BlueSpent()
    return string.format("自动买（归「蓝装买入」开关）：盯 %d 种，要低于其它挂单中位价的 45%%、另有两张同款可比；单张最多 %s，配方合计已压 %s / %s。%s",
        n, SilverText(Pool.Budget().unitRecipe), SilverText(sp.recipe or 0), SilverText(Pool.BUDGET.recipeCap),
        Pool.recipeAt and string.format("上一遍 %d 秒前，拍卖行有其中 %d 种在卖。", GetTime() - Pool.recipeAt, Pool.recipeSeen or 0) or "这次登录还没扫过配方。")
end
function Pool.RecipeResults(results)
    local ents, q, seen, live = Pool.RecipeEntries(), {}, 0, {}
    Pool.keys = Pool.keys or {}
    for _, r in ipairs(results or {}) do
        local k = r.itemKey
        local e = k and ents[k.itemID]
        if k and (r.minPrice or 0) > 0 then                 -- 每张配方的查询键和现价都记下：配方页手动买要用，页面上的现价也跟着这一遍更新
            Pool.keys[k.itemID .. ":0"] = k
            live[k.itemID] = { price = r.minPrice, qty = r.totalQuantity or 1 }
        end
        if e and (r.minPrice or 0) > 0 then
            seen = seen + 1
            if not e.low or r.minPrice < e.low then e.low, e.key = r.minPrice, k end
        end
    end
    for id, e in pairs(ents) do
        if e.low and e.low <= e.kn.line then
            Pool.keys[id .. ":0"] = e.key
            q[#q + 1] = e
        end
    end
    Pool.recipeSeen, Pool.recipeAt = seen, GetTime()
    if #(results or {}) > 0 then pcall(ApplyRecipePrices, live) end
    return q
end
function Pool.StartBlue(alone)           -- alone = 不是接在快扫后面（全量扫完之后单独来一遍）
    local hasBlue, hasRecipe = next(Pool.BlueEntries()) ~= nil, next(Pool.RecipeEntries()) ~= nil
    if Pool.bq or not (hasBlue or hasRecipe) then return false end
    Pool.bqTurn = not Pool.bqTurn                            -- 蓝装一遍、配方一遍，轮着来
    local recipePass = hasRecipe and (Pool.bqTurn or not hasBlue)
    if alone then
        if Pool.Busy() then return false end
        Pool.queue, Pool.hits, Pool.timeouts, Pool.startedAt, Pool.n, Pool.detail, Pool.how, Pool.blueN = {}, 0, 0, GetTime(), 0, 0, recipePass and "配方" or "蓝武", nil
    end
    Pool.bq = { since = GetTime(), sent = false, recipe = recipePass or nil }
    return true
end
local function PoolDone()
    if Pool.hits > 0 then
        ApplyMarks(gearAll); ApplyMarks(gearBudget)
        for _, op in ipairs(gearAll) do
            if op.marked == "want" and Verdict(op) == "buy" and op.ikey and not (op.key and Trade.done[op.key]) then Trade.BuyNow(op) end
        end
        if Trade.on then Trade.Enqueue() end
        print(string.format("|cff55ccffFQ|r |cff40ff40快扫发现 %d 条|r（查了池里 %d 件%s）。", Pool.hits, Pool.n,
            Pool.blueN and string.format("、蓝武 %d 把", Pool.blueN) or ""))
        if PlaySound then pcall(PlaySound, (SOUNDKIT and SOUNDKIT.RAID_WARNING) or 8959, "Master") end
    end
    Pool.doneAt = GetTime()
    Pool.took = Pool.doneAt - (Pool.startedAt or Pool.doneAt)
    Pool.TuneCap()
    Pool.wantBlue = nil
    -- 蓝装 / 配方这一遍占着拍卖行的时候绿装快扫、上架都得等：下一遍至少隔这一遍用时的 5 倍，最多占六分之一的时间
    if (Pool.how == "蓝武" or Pool.how == "配方") and Trade.ctlScanAt then Trade.ctlScanAt = math.max(Trade.ctlScanAt, Pool.doneAt + 5 * Pool.took) end
    if ForeverQuantDB then                                  -- 计时（2026-12-01 查"效率掉了三分之一"）：每一轮记一行，/fq perf 看汇总，最多留 600 行
        local L = ForeverQuantDB.perf or {}
        ForeverQuantDB.perf = L
        local i = Pool.bqInfo or {}
        L[#L + 1] = string.format("%d|%s|%.1f|%d|%d|%d|%d|%d|%.1f|%s", time(), Pool.how or "?", Pool.took, Pool.n or 0, Pool.detail or 0, Pool.hits or 0, Pool.timeouts or 0,
            i.results or 0, i.browse or 0, i.out or "")
        Pool.bqInfo = nil
        if #L > 600 then table.remove(L, 1) end
    end
    if frame:IsShown() then Refresh() end
end
function Pool.Finish()                   -- 这一段查完了：绿装那部分完了接着扫蓝武，蓝武也完了才算一轮结束
    if Pool.wantBlue then
        Pool.wantBlue = nil
        if Pool.StartBlue(false) then return end
    end
    PoolDone()
end
Pool.frame, Pool.tick = CreateFrame("Frame"), 0
pcall(Pool.frame.RegisterEvent, Pool.frame, "ITEM_SEARCH_RESULTS_UPDATED")
pcall(Pool.frame.RegisterEvent, Pool.frame, "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
pcall(Pool.frame.RegisterEvent, Pool.frame, "AUCTION_HOUSE_BROWSE_RESULTS_ADDED")
Pool.frame:SetScript("OnEvent", function(_, event)
    if event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" or event == "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" then
        -- 后面几页是用 ADDED 事件来的（2026-12-02 实测：以前只听 UPDATED，第二页之后没人接着要，等级放到 60 之后结果超过一页，
        -- 蓝装和配方这两遍每次都卡在五六百条、8 秒超时作废——既没扫到东西，又白占着拍卖行）。
        if Pool.bq and Pool.bq.sent and not ForeverQuantScan.running then          -- 蓝武那一遍的结果
            if C_AuctionHouse.HasFullBrowseResults and not C_AuctionHouse.HasFullBrowseResults() then
                Pool.bq.more, Pool.bq.since, Pool.bq.pages = true, GetTime(), (Pool.bq.pages or 0) + 1      -- 下一页在 OnUpdate 里等限流放行了再要
                return
            end
            local res = C_AuctionHouse.GetBrowseResults()
            Pool.bqInfo = { results = #(res or {}), browse = GetTime() - (Pool.bq.t0 or Pool.bq.since), out = "ok" .. (Pool.bq.pages or 0) }
            local q = Pool.bq.recipe and Pool.RecipeResults(res) or Pool.BlueResults(res)
            Pool.bq = nil
            Pool.blueN = Pool.blueSeen or 0                 -- 蓝武单独计数：这一遍浏览看到的蓝武件数（和偏好池里那几十把是两回事）
            Pool.queue, Pool.detail = q, (Pool.detail or 0) + #q
            if #q == 0 then PoolDone() end
            return
        end
        if not (Pool.fav and Pool.fav.sent) or ForeverQuantScan.running then return end
        if C_AuctionHouse.HasFullBrowseResults and not C_AuctionHouse.HasFullBrowseResults() then
            pcall(C_AuctionHouse.RequestMoreBrowseResults)          -- 一页放不下：接着要，等下一次事件
            return
        end
        Pool.favOk = true
        if #Pool.FavResults(C_AuctionHouse.GetBrowseResults()) == 0 then Pool.Finish() end
        return
    end
    local e = Pool.cur
    if not e then return end
    local prices, best = {}, nil
    for i = 1, (C_AuctionHouse.GetNumItemSearchResults(e.ikey) or 0) do
        local info = C_AuctionHouse.GetItemSearchResultInfo(e.ikey, i)
        if info and (info.buyoutAmount or 0) > 0 and not info.containsOwnerItem and not info.containsAccountItem then
            prices[#prices + 1] = info.buyoutAmount
            if info.auctionID and (not best or info.buyoutAmount < best.buyoutAmount) then best = info end
        end
    end
    table.sort(prices)
    Pool.cur = nil
    local op = Pool.Judge(e, prices)
    if op then
        Pool.hits = Pool.hits + 1
        if op.guard then op.guardReserved = true end                       -- Pool.Judge 已预约额度；真买到才保留，失败/超时释放
        table.insert(gearAll, 1, op)
        if gearBudget ~= gearAll then table.insert(gearBudget, 1, op) end
        ApplyMarks(gearAll); ApplyMarks(gearBudget)
        if Trade.Direct(op, best) then                              -- 挂单编号已经在手里：当场进待买，不重查
        elseif (op.marked == "want" or op.bid or (op.strategy == "BLUE" and Trade.blue.buy)
            or (ForeverQuantAgent and ForeverQuantAgent.Rule(op) and ForeverQuantAgent.Rule(op).action == "approve")) and Verdict(op) == "buy" then Trade.BuyNow(op)
        elseif Trade.on then Trade.Enqueue() end
    end
    if #Pool.queue == 0 then Pool.Finish() end
end)
Pool.frame:SetScript("OnUpdate", function(_, elapsed)
    Pool.tick = Pool.tick + elapsed
    if Pool.tick < 0.2 then return end
    Pool.tick = 0
    if Pool.bq then                                          -- 蓝武：一次浏览查询
        local b = Pool.bq
        if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then Pool.bq = nil return end
        if not b.sent then
            if ForeverQuantScan.running or Trade.state ~= "idle" or #Trade.queue > 0 or Peer.Busy() or Pricing.cur
                or not ForeverQuantView.Ready() then
                if GetTime() - b.since > 60 then Pool.bq = nil; Pool.bqInfo = { out = "blocked" }; PoolDone() end      -- 一直轮不上：这一轮不扫了
                return
            end
            local filters = {}
            if Enum and Enum.AuctionHouseFilter and Enum.AuctionHouseFilter.RareQuality then filters[1] = Enum.AuctionHouseFilter.RareQuality end
            if #filters == 1 and Enum.AuctionHouseFilter.EpicQuality then filters[2] = Enum.AuctionHouseFilter.EpicQuality end     -- 紫武也在蓝武名单里（2026-11-20）
            b.sent, b.since, b.t0 = true, GetTime(), GetTime()
            if b.recipe then                                 -- 配方那一遍：9 = 配方，不限品质和等级
                if not pcall(C_AuctionHouse.SendBrowseQuery, { searchString = "", sorts = {}, filters = {}, itemClassFilters = { { classID = 9 } } }) then b.since = 0 end
            elseif not pcall(C_AuctionHouse.SendBrowseQuery, { searchString = "", sorts = {}, filters = filters,
                                                           itemClassFilters = { { classID = 2 }, { classID = 4 } }, maxLevel = 60 }) then b.since = 0 end   -- 2 武器 4 护甲
        elseif b.more then                                  -- 还有下一页：限流放行了就要
            if C_AuctionHouse.IsThrottledMessageSystemReady() then
                b.more, b.since = nil, GetTime()
                pcall(C_AuctionHouse.RequestMoreBrowseResults)
            end
        elseif GetTime() - b.since > 8 or GetTime() - (b.t0 or b.since) > 45 then      -- 8 秒没有新的一页，或者总共拖了 45 秒：算了，下一轮再来
            Pool.bqInfo = { out = "timeout" .. (b.pages or 0), browse = GetTime() - (b.t0 or b.since), results = #(C_AuctionHouse.GetBrowseResults() or {}) }
            Pool.bq = nil
            PoolDone()
        end
        return
    end
    if Pool.fav then                                         -- 偏好批量查
        local f = Pool.fav
        if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then Pool.fav, Pool.list = nil, nil return end
        if not f.sent then
            if ForeverQuantScan.running or Trade.state ~= "idle" or #Trade.queue > 0 or Peer.Busy() or Pricing.cur
                or not C_AuctionHouse.IsThrottledMessageSystemReady() then return end
            f.sent, f.since = true, GetTime()
            if not pcall(C_AuctionHouse.SearchForFavorites, {}) then f.since = 0 end
        elseif GetTime() - f.since > 6 then                 -- 没回应：这一轮退回逐件查；连着两次都这样就整场不再用偏好
            Pool.favFails = (Pool.favFails or 0) + 1
            if Pool.favFails >= 2 and not Pool.favOk then
                Pool.favBroken = true
                print("|cff55ccffFQ|r 偏好批量查没有回应，快扫改回逐件查。")
            end
            Pool.queue, Pool.how, Pool.detail = Pool.list or {}, "逐件", #(Pool.list or {})
            Pool.fav, Pool.list = nil, nil
        end
        return
    end
    if Pool.cur then
        if GetTime() - Pool.since > 3 then                  -- 没回应：记一笔，跳过
            Pool.cur, Pool.timeouts = nil, (Pool.timeouts or 0) + 1
            if #Pool.queue == 0 then Pool.Finish() end
        end
        return
    end
    if #Pool.queue == 0 then return end
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then Pool.queue = {} return end
    if ForeverQuantScan.running or Trade.state ~= "idle" or #Trade.queue > 0 or Peer.Busy() or Pricing.cur
        or not ForeverQuantView.Ready() then return end           -- 买入、印证、定价都比快扫优先
    local e = table.remove(Pool.queue, 1)
    local ok, key = true, Pool.keys and Pool.keys[e.kn.id .. ":" .. (e.kn.suffix or 0)]
    if not key then ok, key = pcall(C_AuctionHouse.MakeItemKey, e.kn.id, e.ilvl, e.kn.suffix or 0) end
    if not ok or not key then return end
    e.ikey = key
    Pool.cur, Pool.since = e, GetTime()
    if not pcall(ForeverQuantView.Search, key, {}, false) then Pool.cur = nil end
end)

local tradeFrame = CreateFrame("Frame")
for _, ev in ipairs({ "ITEM_SEARCH_RESULTS_UPDATED", "AUCTION_HOUSE_CLOSED" }) do pcall(tradeFrame.RegisterEvent, tradeFrame, ev) end
tradeFrame:SetScript("OnEvent", function(_, event)
    if event == "AUCTION_HOUSE_CLOSED" then
        if Trade.state ~= "idle" then Trade.cur, Trade.ready, Trade.state = nil, nil, "idle" end
        buySignal:Hide()
        return
    end
    if Trade.state ~= "searching" or not Trade.cur then return end
    local op = Trade.cur
    local n = C_AuctionHouse.GetNumItemSearchResults(op.ikey) or 0
    local best
    for i = 1, n do
        local info = C_AuctionHouse.GetItemSearchResultInfo(op.ikey, i)
        if info and info.auctionID and (info.buyoutAmount or 0) > 0 and not info.containsOwnerItem and not info.containsAccountItem then
            if not best or info.buyoutAmount < best.buyoutAmount then best = info end
        end
    end
    if op.blueRow then                                     -- 从「蓝色武器」页点的：顺手把这一行的现价换成刚查到的
        local nxt, cnt = nil, 0
        for i = 1, n do
            local info = C_AuctionHouse.GetItemSearchResultInfo(op.ikey, i)
            if info and (info.buyoutAmount or 0) > 0 and not info.containsOwnerItem and not info.containsAccountItem then
                cnt = cnt + 1
                if best and info.auctionID ~= best.auctionID and (not nxt or info.buyoutAmount < nxt) then nxt = info.buyoutAmount end
            end
        end
        op.nextPrice, op.count = nxt, cnt
        local P = ForeverQuantPool
        if P then
            P.blueLive = P.blueLive or {}
            P.blueLive[op.item_id] = best and { price = best.buyoutAmount, qty = cnt } or nil
        end
        -- 计划挂价：贴着下一把的价挂；下一把贵得离谱时不超过这把平时的高位；没有下一把就按平时最低价
        local r = op.blueRow
        local ref = math.min(r.typ or 0, r.recent or r.typ or 0)
        if nxt then op.target_unit_price = math.min(Undercut(nxt), math.max(ref, r.high or ref)) else op.target_unit_price = ref end
    end
    if not best then return TradeSkip("已经没有了") end
    if best.buyoutAmount > op.max_unit_price then
        return TradeSkip(string.format("现在最低 %s，高于建议买价 %s", SilverText(best.buyoutAmount), SilverText(op.max_unit_price)))
    end
    if best.buyoutAmount > GetMoney() then return TradeSkip("金币不够") end
    Trade.MakeReady(op, best.auctionID, best.buyoutAmount)
end)

local tradeTick = 0
tradeFrame:SetScript("OnUpdate", function(_, elapsed)
    tradeTick = tradeTick + elapsed
    if tradeTick < 0.1 then return end
    tradeTick = 0
    if not Trade.on and #Trade.queue == 0 and Trade.state == "idle" then return end      -- 关着时只处理你亲手标「要」的那几条
    local now = GetTime()
    if Trade.state == "idle" then
        if #Trade.queue > 0 and AuctionHouseFrame and AuctionHouseFrame:IsShown() and not ForeverQuantScan.running
            and not Pricing.cur and not Pool.cur and not (Pool.fav and Pool.fav.sent) and not (Pool.bq and Pool.bq.sent) and not Peer.cur      -- 排进来的都已经查过同款了：插在剩下的印证前面买
            and ForeverQuantView.Ready() then
            Trade.cur = table.remove(Trade.queue, 1)
            Trade.state, Trade.since = "searching", now
            local ok = pcall(ForeverQuantView.Search, Trade.cur.ikey, {}, false)
            if not ok then TradeSkip("查询失败") end
        end
    elseif Trade.state == "searching" then
        if now - Trade.since > 8 then TradeSkip("查询超时") end
    elseif Trade.state == "ready" then
        if now - Trade.since > 60 then TradeSkip("一分钟没按买入键，放弃这一条") end
    elseif Trade.state == "buying" then
        local r = Trade.ready
        if GetMoney() <= Trade.moneyBefore - r.price then          -- 钱真的扣了才算买到
            Trade.spent = Trade.spent + r.price
            if r.op.floor and ForeverQuantFloor and ForeverQuantFloor.Spent then ForeverQuantFloor.Spent(r.price) end
            local h = { item_id = r.op.item_id, suffix_id = r.op.suffix_id or 0, name = r.op.name, cost = r.price,
                        target = r.op.target_unit_price, t = time() }
            if r.op.manual then
                h.manual = true                                                -- 你在「蓝色武器」页亲手买的：和自动管理的那一套分开，不归控价排班、不归蓝武开关
            else
                if Trade.Control(h.name) then h.ctl, h.hold = true, true end   -- 控价的货：什么时候挂、挂多少按排班来
                if r.op.strategy == "BLUE" then h.blue = true end              -- 蓝武：上架归「自动管理蓝装」管
            end
            Pricing.Remember(h)
            table.insert(ForeverQuantDB.holdings, h)
            TLog("BUY", r.op, r.price)
            print(string.format("|cff55ccffFQ|r |cff40ff40买到|r %s，花了 %s；这次开着以来共花 %s。东西在邮箱里。",
                r.op.name or "?", SilverText(r.price), SilverText(Trade.spent)))
            if r.op.key then Trade.outcome[r.op.key] = "yes" end
            if r.op.guard then
                print(string.format("|cff55ccffFQ|r |cffffd040保护性收购成交|r %s，花了 %s，按我们的最低挂价保护重挂。", r.op.name or "?", SilverText(r.price)))
                ForeverQuantDB.guardWins = ForeverQuantDB.guardWins or {}
                table.insert(ForeverQuantDB.guardWins, string.format("%d|%d|%d|%s", time(), r.op.item_id, r.price, r.op.name or "?"))
                if #ForeverQuantDB.guardWins > 100 then table.remove(ForeverQuantDB.guardWins, 1) end
            end
            if r.op.blueRow then                                     -- 这一行的现价换成下一把
                Pool.blueLive = Pool.blueLive or {}
                Pool.blueLive[r.op.item_id] = r.op.nextPrice and { price = r.op.nextPrice, qty = math.max(1, (r.op.count or 2) - 1) } or nil
                print(string.format("|cff55ccffFQ|r %s：计划挂 %s%s。", r.op.name or "?", SilverText(r.op.target_unit_price),
                    r.op.nextPrice and ("；下一把现在挂 " .. SilverText(r.op.nextPrice)) or "；拍卖行里已经没有别的了"))
            end
            Pool.blueHeldAt = nil                                    -- 刚买了东西：蓝武占用的本钱要重算
            Trade.stockAt = nil                                      -- 手里的件数也要重算
            Trade.cur, Trade.ready, Trade.state = nil, nil, "idle"
            if frame:IsShown() then Refresh() end
        elseif now - Trade.since > 6 then
            print("|cff55ccffFQ|r 没买到 " .. (r.op.name or "?") .. "（可能被别人抢先了）。")
            if r.op.guard then Trade.GuardRelease(r.op, r.price) end
            if r.op.key then Trade.outcome[r.op.key] = "no" end
            Trade.cur, Trade.ready, Trade.state = nil, nil, "idle"
            if frame:IsShown() then Refresh() end
        end
    end
end)

-- 买入：必须由真实按键/点击触发（由下面的"动作键"调用）
local function DoBuy()
    if Trade.state ~= "ready" or not Trade.ready then return end
    local r = Trade.ready
    buySignal:Hide()
    Trade.moneyBefore, Trade.state, Trade.since = GetMoney(), "buying", GetTime()
    local ok, err = pcall(C_AuctionHouse.PlaceBid, r.auctionID, r.price)
    if not ok then
        print("|cff55ccffFQ|r 买入出错：" .. tostring(err))
        Trade.cur, Trade.ready, Trade.state = nil, nil, "idle"
    end
end

-- 上架按钮：在背包里找一件持仓，按当时的目标价挂出去
-- 背包这一帧只翻一遍，按物品编号记下来：待上架有几百件时，每件都把背包从头翻一遍会把游戏拖卡（2026-12-06 并了旧号的货到 447 件，立刻卡了）
local FindInBags
do
local bagSnap = { at = -1, by = {} }
local function BagSnapshot()
    local now = GetTime()
    if bagSnap.at == now then return bagSnap.by end
    local getLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
    local getSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local by = {}
    for bag = 0, 4 do
        for slot = 1, (getSlots(bag) or 0) do
            local link = getLink(bag, slot)
            if link then
                local id, suffix = string.match(link, "item:(%d+):[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:(%-?%d*)")
                id = tonumber(id)
                if id then
                    local l = by[id]
                    if not l then l = {}; by[id] = l end
                    l[#l + 1] = { bag = bag, slot = slot, suffix = tonumber(suffix) or 0, name = string.match(link, "%[(.-)%]"), link = link }
                end
            end
        end
    end
    bagSnap.at, bagSnap.by = now, by
    return by
end
function FindInBags(itemId, suffixId, name)
    local l = BagSnapshot()[itemId]
    if not l then return end
    for _, e in ipairs(l) do
        -- 背包链接里的后缀编号和拍卖行给的不一定是同一套，所以名字对得上也算（名字里带后缀，足够区分）
        if e.suffix == (suffixId or 0) or (name and e.name == name) then return e.bag, e.slot end
        if ForeverQuantDB then ForeverQuantDB.debugLink = string.gsub(e.link, "|", "!") end      -- 排查用：没对上的那条链接
    end
end
end

-- 认领：你自己手动买的货不在持仓里。把背包里"和绿装捡漏名单对得上"的装备收进持仓，按名单上的目标价上架。
-- 只在你输入 /fq sell 时做，不会自己去翻背包。
-- 名单上出现过的货（不管几星、不管是不是插件买的）：返回当时的目标卖价等
function Trade.Known(itemId, name)
    return itemId and name and ForeverQuantDB.known and ForeverQuantDB.known[itemId .. ":" .. name]
end
-- 控价的货：插件按定好的规矩替你管——
--   收：别人挂到收货线（bid）以下的，买掉（「自动买入」开着时；手里和挂着的合计不超过 maxUnits 把）
--   挂：最多同时挂 maxListed 把：一把挂在前排价（front），其余挂计划价（ask）；多出来的留在包里，等挂着的卖掉再补
--   不跟别人压价，不打折，不参与"贴着同款最低价"那套定价
-- ForeverQuantDB.control = { [名字] = { ask, front, bid, maxListed, maxUnits } }
function Trade.Control(name)
    if not ForeverQuantDB then return nil end
    if ForeverQuantDB.control == nil then ForeverQuantDB.control = {} end
    -- 2026-11-13 仇杀的控价实验结束（流量太大，价扛不住）：删掉设置，按住的货放出来，走普通的"贴着同款最低价"上架
    if ForeverQuantDB.control["仇杀"] and not ForeverQuantDB.ctlEnded then
        ForeverQuantDB.control["仇杀"], ForeverQuantDB.ctlEnded = nil, true
        for _, h in ipairs(ForeverQuantDB.holdings or {}) do
            if h.name == "仇杀" then h.ctl, h.hold, h.blue, h.post, h.priced_at, h.fixed = nil, nil, nil, nil, nil, nil end
        end
        print("|cff55ccffFQ|r 仇杀的控价已取消：手里的按同款最低价压一点挂出去。")
    end
    local c = name and ForeverQuantDB.control[name] or nil
    if c then
        if c.ask == 80000 and not c.front then c.ask = 90000 end           -- 第一版写的是 8 金，后来你实际挂的是 7 / 9
        c.front, c.maxListed, c.maxUnits = c.front or 70000, c.maxListed or 3, c.maxUnits or 12
    end
    return c
end
-- 没挂上两次的货以前就永远不再试了，一直躺在包里（2026-11-30 有 8 件）。多半是当时卡了一下：半小时后再给两次机会，最多这样重来 6 轮。
function Trade.Retry(h)
    if h.vendor or (h.fail or 0) < 2 or (h.fail or 0) >= 9 or (h.failRounds or 0) >= 6 then return end
    if time() - (h.failAt or 0) < 1800 then return end
    h.fail, h.failRounds = 0, (h.failRounds or 0) + 1
end
function Trade.Postable(h)
    if ForeverQuantClearance then ForeverQuantClearance.Apply(h) end
    local thin = ForeverQuantThin and ForeverQuantThin.Decide(h)
    if thin == false then return false end
    Trade.Retry(h)
    if (h.fail or 0) >= 2 or h.hold or (h.wait and time() < h.wait) then return false end
    if thin == true then return true end
    return not Pricing.Behind(h)
end
-- 「蓝色武器」页每行的「买这把」：买下这把武器现在最便宜的那一件。是你亲手点的，所以不看开关、不看各种上限；
-- 只保留一条保险：实时最低价不能比这一行显示的现价贵。
function Trade.BuyBlueRow(r)
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then print("|cff55ccffFQ|r 要先打开拍卖行。") return false end
    if not r or (r.now or 0) <= 0 then return false end
    for _, q in ipairs(Trade.queue) do if q.blueRow == r then return false end end
    if Trade.cur and Trade.cur.blueRow == r then return false end
    local P = ForeverQuantPool
    local key = P and P.keys and P.keys[r.item_id .. ":0"]
    if not key then
        local lvl = (ForeverQuantDB.keyLvl and ForeverQuantDB.keyLvl[r.item_id]) or r.ilvl or 0
        local ok
        ok, key = pcall(C_AuctionHouse.MakeItemKey, r.item_id, lvl, 0)
        if not ok then key = nil end
    end
    if not key then print("|cff55ccffFQ|r 拼不出这把武器的查询键，先点一次「刷新现价」。") return false end
    local ref = math.min(r.typ or 0, r.recent or r.typ or 0)
    local op = { item_id = r.item_id, suffix_id = 0, name = r.name, strategy = "BLUE", ikey = key, key = r.item_id .. ":0:row:" .. tostring(GetTime()),
        stars = 2, verified = true, marked = "want", wantGap = 0, max_unit_price = r.now, target_unit_price = ref, blueRow = r,
        manual = true, reason = "蓝色武器页手动买" }
    Trade.BuyNow(op)
    return true
end
-- 配方页每行的按钮（玩家 2026-12-01：配方给一个和大宗一样的手动购买，另外允许手动指定收购价）。
-- 左键 = 买这张配方现在最便宜的那一张：和「蓝色武器」页的「买」同一条路，亲手点的，不看开关和上限，只保证不比页面上的现价贵。
function Trade.BuyRecipeRow(r)
    if not r or (r.min_price or 0) <= 0 then print("|cff55ccffFQ|r 这张配方现在没货（或者现价还没刷新：点「刷新配方价格」）。右键可以定个收购价等它出现。") return false end
    r.now, r.recent = r.min_price, r.typ
    return Trade.BuyBlueRow(r)
end
-- 收购价：这张配方挂到这个价（含）以下就买，手里（待上架 + 挂着）满 n 张为止。gold 是金，可以带小数；不给或 0 = 取消。
-- 价是你定的：不看别人挂多少、不看日销、不占蓝装预算，蓝装扫货开着（会扫配方那一遍）就生效。
function Trade.SetBid(id, gold, n)
    if not ForeverQuantDB then return end
    ForeverQuantDB.recipeBid = ForeverQuantDB.recipeBid or {}
    local bids, name = ForeverQuantDB.recipeBid, nil
    for _, r in ipairs(recipes) do if r.item_id == id then name = r.name end end
    if id and gold and gold > 0 then
        if not name then print("|cff55ccffFQ|r 配方名单上没有 " .. id .. "：只能给名单上的配方定收购价。") return end
        bids[id] = { price = math.floor(gold * 10000 + 0.5), n = math.max(1, math.floor(n or 1)), name = name }
        print(string.format("|cff55ccffFQ|r |cffffd040配方收购|r %s：%s 以下就买，手里满 %d 张为止。", name, SilverText(bids[id].price), bids[id].n))
    elseif id and bids[id] then
        print(string.format("|cff55ccffFQ|r |cffffd040配方收购|r %s 的收购价取消了。", bids[id].name or id))
        bids[id] = nil
    else
        local k = 0
        for bid, b in pairs(bids) do k = k + 1; print(string.format("|cff55ccffFQ|r |cffffd040配方收购|r %s（%d）：%s 以下，%d 张。", b.name or "?", bid, SilverText(b.price), b.n or 1)) end
        if k == 0 then print("|cff55ccffFQ|r 还没给哪张配方定收购价。配方页行尾按钮右键，或者 /fq bid 物品ID 金 [张数]；/fq bid 物品ID 0 取消。") end
    end
    if ForeverQuantPool then ForeverQuantPool.blueHeldAt = nil end
end
function Trade.AskBid(r)                                   -- 配方页右键：弹个框填收购价
    if not (r and r.item_id) then return end
    local ok = pcall(function()
        StaticPopupDialogs["FOREVERQUANT_BID"] = StaticPopupDialogs["FOREVERQUANT_BID"] or {
            text = "%s\n收购价（金，可以带小数；填 0 取消）。要收多张：价 空格 张数",
            button1 = "定", button2 = "算了", hasEditBox = true, timeout = 0, whileDead = true, hideOnEscape = true,
            OnAccept = function(self, d)
                local box = self.editBox or self.EditBox
                local g, n = string.match(box and box:GetText() or "", "^%s*([%d%.]+)%s*(%d*)")
                Trade.SetBid(d, tonumber(g) or 0, tonumber(n))
            end,
        }
        local dlg = StaticPopup_Show("FOREVERQUANT_BID", r.name or tostring(r.item_id))
        if dlg then dlg.data = r.item_id end
    end)
    if not ok then print("|cff55ccffFQ|r 弹不出输入框，用命令：/fq bid " .. r.item_id .. " 金 [张数]") end
end
-- 每种货（按名字）手里有几件（待上架 + 挂着的）、最近一天真卖出几件。翻账本比较费，五秒内重复问就用上次的
Trade.STOCK_MAX, Trade.STOCK_FAST = 2, 2
Trade.FLOP = { days = 7, cut = { [2] = 0.75, [3] = 0.5 }, stop = 4 }
function Trade.Stock()
    if Trade.stock and GetTime() - (Trade.stockAt or 0) < 5 then return Trade.stock end
    local st, Lg = {}, ForeverQuantLedger
    local function at(name) st[name] = st[name] or { have = 0, sold = 0, exp = 0, sold7 = 0, ever = 0, fast = 0 } return st[name] end
    for _, h in ipairs((ForeverQuantDB and ForeverQuantDB.holdings) or {}) do if h.name then at(h.name).have, at(h.name).seen = at(h.name).have + 1, true end end
    if Lg and Lg.Build then
        Lg.Build()
        local dayAgo, weekAgo = time() - 86400, time() - Trade.FLOP.days * 86400
        for _, r in ipairs(Lg.rows or {}) do
            -- 流拍惩罚用的两个数：最近几天这种货流拍了几次、真卖出了几次（定价出错那一晚贱卖掉的不算卖得动）
            if r.name and r.status == "expired" and (r.ended or 0) >= weekAgo then at(r.name).exp = at(r.name).exp + Trade.ExpUnit(r.dur) end
            -- 经手过：挂过（在挂、流拍、卖出都算）。定价出错那一晚贱卖掉的不算，免得那批货既不算卖出过、又被当成卖不动
            if r.name and not (r.status == "sold" and (r.posted or 0) >= Pricing.BAD_FROM and (r.posted or 0) <= Pricing.BAD_TO) then at(r.name).seen = true end
            if r.name and r.status == "sold" and not ((r.posted or 0) >= Pricing.BAD_FROM and (r.posted or 0) <= Pricing.BAD_TO) then
                at(r.name).ever = at(r.name).ever + 1                                 -- 正常卖出过几次（不限时间）：只接卖出过的货用
                if (r.sold or 0) >= weekAgo then
                    at(r.name).sold7 = at(r.name).sold7 + 1
                    if (r.took or 1e9) <= 3600 then at(r.name).fast = at(r.name).fast + 1 end      -- 挂出去一小时内卖掉的
                end
            end
            if r.name and r.price then
                if r.status == "open" then
                    local e = at(r.name)
                    e.have, e.open = e.have + (r.qty or 1), (e.open or 0) + (r.qty or 1)
                    if not e.low or r.price < e.low then e.low = r.price end              -- 我们自己挂着的这种货里最便宜的那件
                elseif r.status == "sold" and (r.sold or 0) >= dayAgo and (r.took or 0) < (r.dur or 8) * 3600 - 300 then
                    at(r.name).sold = at(r.name).sold + 1
                end
            end
        end
    end
    Trade.stock, Trade.stockAt = st, GetTime()
    return st
end
-- 压货的头号原因是同一件货买了好几件：自己已经挂着 1 件同款时，一次挂单卖掉的概率从 72% 掉到 48%，2 件 40%，3 件以上 27%。
-- 所以一件货手里能有几件，看它最近一天真卖出了几件：没卖出的只留 1 件，卖出 1 件的可以有 2 件……最多 STOCK_CAP 件。
-- （2026-11-18 以前是"有 2 件且一天卖不到 2 件才算囤够"，一天卖 2 件以上的不封顶——能量之强化腰带就这样囤到了 7 件。）
Trade.STOCK_CAP = 8
Trade.GAP_LIQ = 2.0                                        -- 实测明显好卖的类别（指数 114 以上）：差价 2 倍就买
function Trade.Overstocked(name)
    local e = name and Trade.Stock()[name]
    return e ~= nil and e.have >= math.min(Trade.STOCK_CAP, 1 + e.sold)
end
-- 老主顾：这件货（带后缀的全名）正常卖出过 minSold 次以上，而且 卖出 ÷ (卖出 + 最近一周流拍) 不低于 rate。
-- 对它们收得狠一些（玩家 2026-11-18 定的：收货再激进一些，但集中在好卖的东西上）：
--   现价 × gap 不超过自己成交价的中位就买（别的货要 2.5 ~ 3 倍，而且要星级够）；单件价可以到 maxPrice（别的货是 30 银）。
-- 囤货上限、流拍惩罚、你标的「不要」照旧管着。返回 自己成交价的中位, 卖出过几次；不够格返回 nil。
Trade.FAST = { minSold = 3, rate = 0.6, gap = 1.6, maxPrice = 6000 }
function Trade.Fast(name)
    local e = name and Trade.Stock()[name]
    if not e or e.ever < Trade.FAST.minSold or e.ever / (e.ever + e.exp) < Trade.FAST.rate then return nil end
    local own = Pricing.OwnSold(name)
    if not own then return nil end
    return own, e.ever
end
-- 快货慢货：一种货最近 7 天有结果的挂单（卖掉 + 流拍）里，一小时内卖掉的占几成。不足 4 次的不知道，返回 nil。
-- 实测这是货自己的脾气（前半段慢的后半段还是慢），而慢货每件赚的并不少，只是要多挂几次——所以只用来排上架的先后，不用来决定买不买。
function Trade.Speed(name)
    local e = name and Trade.Stock()[name]
    local n = e and (e.exp + e.sold7) or 0
    if n < 4 then return nil end
    return e.fast / n
end
-- 上架的先后：快货先挂，没数据的居中，慢货和流拍过的靠后。你上架的时间不够时，剩下没挂的是慢货
function Trade.PostOrder(holdings)
    local out = {}
    for i, h in ipairs(holdings) do out[i] = { h = h, i = i, k = (Trade.Speed(h.name) or 0.45) - 0.2 * math.min(h.relist or 0, 3) } end
    table.sort(out, function(a, b) if a.k ~= b.k then return a.k > b.k end return a.i < b.i end)
    for i, o in ipairs(out) do out[i] = o.h end
    return out
end
-- 保护性收货：我们正挂着某种货的时候，别人把同款压得很低 -> 买下来按我们的价重挂（本身要有得赚，顺便护住价）。
--   1. 只对我们正挂着的货；自己正常卖出过 3 次以上的照旧按下方比例收
--      尚未卖出过 3 次的：只保护“20银及以下的低价压单”，且不高于我们最低挂价的75% / 73% / 66%
--   2. 对方的价不高于我们最低挂价的 75% / 73% / 66%（买下后手里同款是 2 / 3 / 4 件以上）。这几个数是按实测算的：
--      自己多挂一件同款，一次挂单卖掉的概率降到 49% / 42% / 28%，算上流拍降价和抽成，低于这条线才有 15% 以上的赚头
--   3. 别人的同款挂单不超过 2 件（多了是行情在跌，不是个别压价）
--   4. 每种货每天最多收 2 件，每天总共最多花 Trade.GUARD.daily（/fq guard 金数 改；/fq guard off 关）
-- 跟「自动买入」的开关走。浅压价不管：它只抢走一个买家，买下来反而多压一件还不赚。
-- 2026-11-18 玩家要收得更狠、集中在好卖的货上：每天总额 10 金 -> 20 金；每种每天还是 2 件（多收同一种就是压货）（这里收的本来就只限卖出过 3 次以上的货）。
-- 2026-12-20 玩家：自己在卖的东西，别人挂出很低的、接近底价的压价单（主要是指20银以下），也应保护性收购。
Trade.GUARD = { frac = { 0.75, 0.73, 0.66 }, minSold = 3, lowPrice = 2000, maxOthers = 2, perName = 2, daily = 200000 }
function Trade.GuardBook()                                 -- 今天收了多少（跨天清零）
    local today = date("%Y%m%d")
    local b = ForeverQuantDB.guard
    if not b or b.day ~= today then b = { day = today, spent = 0, names = {}, off = b and b.off, daily = b and b.daily }; ForeverQuantDB.guard = b end
    return b
end
function Trade.GuardLine(name)                             -- 返回 收货线, 我们的最低挂价, 我们挂着几件；不适用返回 nil
    local e = name and Trade.Stock()[name]
    if not e or (e.open or 0) < 1 or not e.low then return nil end
    local f = Trade.GUARD.frac[math.min(3, math.max(1, e.have))]
    local line = math.floor(e.low * f)
    local controlled = ForeverQuantAgent and ForeverQuantAgent.Controls(name)
    if e.ever < Trade.GUARD.minSold and not controlled then
        -- 还没有历史成交验证的新品，只在压价本身已经很便宜时保护，不能让普通下跌也触发。
        line = math.min(line, Trade.GUARD.lowPrice)
    end
    line = math.max(line, math.floor(e.low / 3))               -- 2026-12-21：或低于我们最低挂价的三分之一（3倍差价）
    return line, e.low, e.open
end
function Trade.GuardWant(name, price, others)              -- 这个价、别人挂着 others 件：该不该收。返回 true 或 false, 原因
    local b = Trade.GuardBook()
    if b.off or not Trade.on then return false, "没开" end
    local line, mine = Trade.GuardLine(name)
    if not line or price > line then return false, "没压到收货线" end
    if (others or 0) > Trade.GUARD.maxOthers then return false, "同款太多，是行情不是个别压价" end
    -- 20银及以下的低价保护单也绕过「囤够了/每种每天2件」：否则收了两件就看着更低的压单继续挂着，
    -- 我们自己的价格反而被架在上面。低价盾只受每天总额硬上限约束；高价保护仍按每种2件。
    local lowTicket = price <= Trade.GUARD.lowPrice or (mine and price * 3 <= mine) or (ForeverQuantAgent and ForeverQuantAgent.Controls(name))
    if not lowTicket and (b.names[name] or 0) >= Trade.GUARD.perName then return false, "这种货今天收够了" end
    if b.spent + price > (b.daily or Trade.GUARD.daily) then return false, "今天的总额用完了" end
    if price > GetMoney() then return false, "金币不够" end
    return true
end
function Trade.GuardCount(name, price)
    local b = Trade.GuardBook()
    b.spent, b.names[name] = b.spent + price, (b.names[name] or 0) + 1
end
function Trade.GuardRelease(op, price)                    -- 没买到/超时：撤销候选阶段的额度预约，不把意向当已收购
    if not (op and op.guard and op.guardReserved) then return end
    op.guardReserved = nil
    local b = ForeverQuantDB and ForeverQuantDB.guard
    if not b or b.day ~= date("%Y%m%d") then return end
    price = tonumber(price or op.max_unit_price) or 0
    b.spent = math.max(0, (b.spent or 0) - price)
    local n = (b.names[op.name] or 0) - 1
    b.names[op.name] = n > 0 and n or nil
end
-- 记一笔"我们挂着的货被人压价了"（只读，送到电脑端：python -m quant guard 看被压得多频繁、多深）。同一种货同一个价半小时只记一次
function Trade.GuardSee(name, id, price)
    local e = name and Trade.Stock()[name]
    if not e or (e.open or 0) < 1 or not e.low or not price or price >= e.low then return end
    Trade.guardSeen = Trade.guardSeen or {}
    local k, was = name .. ":" .. price, nil
    was = Trade.guardSeen[k]
    if was and time() - was < 1800 then return end
    Trade.guardSeen[k] = time()
    local line = Trade.GuardLine(name)
    local msg = table.concat({ id or 0, name, price, e.low, e.open, e.have, e.ever, line or 0 }, "\t")
    pcall(function() ForeverQuantWire.Note("UNDER", msg) end)
end
-- 被压价的撤下来重挂（2026-11-19，走路取信通了之后才做得了：撤下来的货寄到信箱，要有人去取）。
-- 为什么：拍卖行按价格排，被人压着就排在后面。账本里 1187 笔有准确时刻的卖出，七成在挂出后 2 小时内成交，
--   4 小时以后每小时的成交只有头两小时的十分之一左右——挂了 3 小时还被压着的，等下去多半是流拍。
-- 规则（全部满足才撤）：
--   1. 快扫看到别人的同款挂得比我们最低的那件便宜；压得深到该买下来的归保护性收货，这里不管
--   2. 我们那件已经挂了 3 小时以上（剩余不到 5 小时），又不是快到期的（剩余 2.1 小时以上；快到期的等它自己流拍，省押金）。
--      绿装改挂 2 小时以后（Trade.PostDur），新挂的单永远够不上这一条，所以这套规则只管还挂着 8 小时的（蓝装、关了自动取信时挂的）
--   3. 贴着对方的价重挂还赚：扣完手续费不低于买入价的 1.1 倍；买入价不详的，不低于自己正常卖出价的六成
--   4. 「自动买入」和自动取信（/fq walk on）都开着；一种货一次只撤一件，同时排队的最多 3 件，一天最多 30 件
-- 代价：撤单不退押金（约挂价的 3.5%）。/fq under off 关掉。
Trade.UNDER = { minLeft = 2.1, maxLeft = 5, minProfit = 1.10, ownFrac = 0.6, queue = 3, daily = 30 }
function Trade.UnderBook()
    local today = date("%Y%m%d")
    local b = ForeverQuantDB.under
    if not b or b.day ~= today then b = { day = today, n = 0, off = b and b.off }; ForeverQuantDB.under = b end
    return b
end
function Trade.UnderSee(name, id, price)
    local U, b, w = Trade.UNDER, Trade.UnderBook(), ForeverQuantDB.walk
    if b.off or not Trade.on or not (w and w.on) or b.n >= U.daily then return false end
    local e = name and Trade.Stock()[name]
    if not e or (e.open or 0) < 1 or not e.low or not price or price >= e.low then return false end
    if Trade.Control(name) or Trade.GuardWant(name, price, 0) then return false end
    Trade.cancelQ, Trade.repriced = Trade.cancelQ or {}, Trade.repriced or {}
    local waiting = 0
    for _, c in ipairs(Trade.cancelQ) do
        if c.name == name then return false end
        if c.under then waiting = waiting + 1 end
    end
    if waiting >= U.queue then return false end
    local pick
    for i = 1, (C_AuctionHouse.GetNumOwnedAuctions() or 0) do
        local info = C_AuctionHouse.GetOwnedAuctionInfo(i)
        if info and (info.status or 0) == 0 and info.auctionID and info.itemLink and not Trade.repriced[info.auctionID]
            and string.match(info.itemLink, "%[(.-)%]") == name and (info.buyoutAmount or 0) > price then
            local left = (info.timeLeftSeconds or 0) / 3600
            if left >= U.minLeft and left <= U.maxLeft and (not pick or info.buyoutAmount < pick.buyoutAmount) then pick = info end
        end
    end
    if not pick then return false end
    local cost = 0
    for _, r in ipairs(ForeverQuantLedger.rows or {}) do
        if r.name == name and r.status == "open" and r.price == pick.buyoutAmount then cost = r.cost or 0 break end
    end
    if cost > 0 then
        if math.floor(price * (1 - AH_CUT)) < cost * U.minProfit then return false end
    else
        local own = Pricing.OwnSold(name)
        if not own or price < own * U.ownFrac then return false end
    end
    Trade.repriced[pick.auctionID] = true
    b.n = b.n + 1
    Trade.cancelQ[#Trade.cancelQ + 1] = { auctionID = pick.auctionID, name = name, was = pick.buyoutAmount, price = 0, ref = price,
                                          id = (pick.itemKey and pick.itemKey.itemID) or id or 0, under = true }
    if not ForeverQuantAction.key then ForeverQuantAction.Bind() end
    print(string.format("|cff55ccffFQ|r |cffffd040被压价|r %s：我们挂 %s 已经 3 小时以上，有人挂 %s。撤下来，取信后贴着同款最低价重挂（今天第 %d 件）。",
        name, SilverText(pick.buyoutAmount), SilverText(price), b.n))
    return true
end
function Trade.UnderReport(arg)
    local b = Trade.UnderBook()
    if arg == "on" or arg == "off" then b.off = (arg == "off") or nil end
    local w = ForeverQuantDB.walk
    print(string.format("|cff55ccffFQ|r 被压价撤单重挂：%s。今天撤了 %d 件（上限 %d）。只撤挂 8 小时那一档里挂了 3 小时以上、离到期还有 2 小时以上、贴着对方价重挂仍然赚的（挂 2 小时的不撤，等它自己流拍回来重挂）；撤单不退押金。%s",
        b.off and "关" or "开", b.n, Trade.UNDER.daily,
        (b.off and "") or (not Trade.on and "现在不会撤：「自动买入」没开。") or (not (w and w.on) and "现在不会撤：自动取信没开（/fq walk on），撤下来的货没人去取。") or ""))
end
function Trade.GuardReport(arg)
    local b = Trade.GuardBook()
    if arg == "on" or arg == "off" then b.off = (arg == "off") or nil
    elseif tonumber(arg) then b.daily = math.floor(tonumber(arg) * 10000) end
    local n = 0
    for _, c in pairs(b.names) do n = n + c end
    print(string.format("|cff55ccffFQ|r 保护性收购：%s。今天收了 %d 件，花了 %s（每天上限 %s）。只收：我们正挂着的同款，对方压到我们挂价 %d%% 以下（手里同款多了线更低）、别人同款不超过 %d 件；未卖出过 %d 次的新品要求压价不高于 %s；%s及以下的低价保护不受「同款仓位满」和每种%d件限制，只受每日总额限制；其余高价保护每种最多%d件。自己卖过 %d 次以上的高价货照旧保护。/fq guard on|off|金数",
        b.off and "|cffff6060关着|r" or (Trade.on and "|cff40ff40开着|r" or "跟着「自动买入」，现在没开"), n, SilverText(b.spent), SilverText(b.daily or Trade.GUARD.daily),
        math.floor(Trade.GUARD.frac[1] * 100 + 0.5), Trade.GUARD.maxOthers, Trade.GUARD.minSold,
        SilverText(Trade.GUARD.lowPrice), SilverText(Trade.GUARD.lowPrice), Trade.GUARD.perName, Trade.GUARD.perName, Trade.GUARD.minSold))
end
-- 进过货却一件没卖出去的不再加仓：经手过（手里有、挂过）而从没正常卖出过的货不算"验证过"；
-- 从没经手过的新货算通过（评分说该买就先买一件试，之后要等它卖掉才接着买）。ForeverQuantDB.buyNew = true 时不设这个限制。
function Trade.Proven(name)
    if ForeverQuantDB and ForeverQuantDB.buyNew then return true end
    local e = name and Trade.Stock()[name]
    return e == nil or e.ever > 0 or not e.seen
end
-- 流拍惩罚：一种货（按名字，带后缀）最近 7 天里「流拍次数 - 卖出次数」记作净流拍。
--   净流拍 2 次 -> 以后买它，目标卖价先按 75% 算；3 次 -> 按 50% 算；4 次及以上 -> 不买。
-- 卖出一件抵一次流拍，流拍满 7 天自动不算，所以罚得掉也回得来。只管买不买；已经在手里的那一件怎么降价重挂，见 PriceDecide。
-- 返回 系数（0 = 不买）, 净流拍, 流拍次数, 卖出次数；没到要罚的程度返回 nil
function Trade.Flop(name)
    local e = name and Trade.Stock()[name]
    if not e or e.exp < 2 then return nil end
    local net = e.exp - e.sold7
    if net < 2 then return nil end
    if net >= Trade.FLOP.stop then return 0, net, e.exp, e.sold7 end
    return Trade.FLOP.cut[math.floor(net)] or 0, net, e.exp, e.sold7
end
function Trade.FlopReport()
    Trade.stockAt = nil
    local rows = {}
    for name in pairs(Trade.Stock()) do
        local f, net, ex, sold = Trade.Flop(name)
        if f then rows[#rows + 1] = { name = name, f = f, net = net, ex = ex, sold = sold } end
    end
    table.sort(rows, function(a, b) if a.net ~= b.net then return a.net > b.net end return a.name < b.name end)
    print(string.format("|cff55ccffFQ|r 流拍惩罚（最近 %d 天，流拍次数 - 卖出次数：2 次目标价按 75%% 算，3 次按 50%%，%d 次起不买）：%s",
        Trade.FLOP.days, Trade.FLOP.stop, #rows == 0 and "现在没有被罚的货。" or ""))
    for _, r in ipairs(rows) do
        print(string.format("  %s：流拍 %d 次、卖出 %d 次 → %s", r.name, r.ex, r.sold,
            r.f <= 0 and "|cffff6060不买|r" or string.format("目标卖价按 %d%% 算", math.floor(r.f * 100 + 0.5))))
    end
end
-- 改价重挂：把我们挂着的某件货里最贵的 n 件撤下来，取回后按你指定的价重新挂。
-- 撤单要真实按键，所以排个队，一次按键撤一件（电脑端程序会接着按）。撤单会损失那一件的押金。
function Trade.Reprice(itemId, n, price)
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then print("|cff55ccffFQ|r 改价重挂要先打开拍卖行。") return 0 end
    local mine = {}
    for i = 1, (C_AuctionHouse.GetNumOwnedAuctions() or 0) do
        local info = C_AuctionHouse.GetOwnedAuctionInfo(i)
        if info and (info.status or 0) == 0 and info.itemKey and info.itemKey.itemID == itemId and (price == 0 or (info.buyoutAmount or 0) > price) then
            local name = info.itemLink and string.match(info.itemLink, "%[(.-)%]")
            mine[#mine + 1] = { auctionID = info.auctionID, name = name, was = info.buyoutAmount, price = price, id = itemId }
        end
    end
    table.sort(mine, function(a, b) return a.was > b.was end)
    Trade.cancelQ = Trade.cancelQ or {}
    local took = 0
    for i = 1, math.min(n, #mine) do Trade.cancelQ[#Trade.cancelQ + 1] = mine[i]; took = took + 1 end
    if not ForeverQuantAction.key then ForeverQuantAction.Bind() end
    if price == 0 then
        print(string.format("|cff55ccffFQ|r 改价重挂：我的拍卖里有 %d 件，排了 %d 件去撤。撤下来的会寄到邮箱，取回背包后贴着同款最低价重新挂。%s",
            #mine, took, #mine == 0 and "（没找到：先点开一次「拍卖」页签让列表刷新，再试）" or ""))
        return took
    end
    print(string.format("|cff55ccffFQ|r 改价重挂：我的拍卖里有 %d 件挂得比 %s 贵，排了 %d 件去撤。撤下来的会寄到邮箱，取回背包后按 %s 重新挂。%s",
        #mine, SilverText(price), took, SilverText(price), #mine == 0 and "（没找到：先点开一次「拍卖」页签让列表刷新，再试）" or ""))
    return took
end
-- 纠正标高的挂单。不自动做（压着等 8 小时到期再按合理的价重挂就行，犯不上赔押金去撤）；要立刻处理时输入 /fq reprice auto：
-- 挂价比这件货自己真实卖出价的中位数高一半以上的，撤下来，按卖出价中位的 1.1 倍重挂。
-- 没有两笔以上真实卖出的不动（没有依据）；控价的货不动；一遍最多排 6 件，免得一下子撤太多。
-- 撤下来之后就是普通的待上架：取回背包自动挂；再流拍就按流拍次数逐次打折，降到不如卖店时提示卖店。
function Trade.AutoReprice()
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then return 0 end
    Trade.cancelQ = Trade.cancelQ or {}
    local queued, n = {}, 0
    for _, c in ipairs(Trade.cancelQ) do queued[c.auctionID] = true end
    Trade.repriced = Trade.repriced or {}                   -- 这次上线已经处理过的挂单，不重复排
    for i = 1, (C_AuctionHouse.GetNumOwnedAuctions() or 0) do
        local info = C_AuctionHouse.GetOwnedAuctionInfo(i)
        if n < 6 and info and (info.status or 0) == 0 and info.auctionID and info.itemLink and not queued[info.auctionID] and not Trade.repriced[info.auctionID] then
            local name = string.match(info.itemLink, "%[(.-)%]")
            local own = name and not Trade.Control(name) and Pricing.OwnSold(name)
            local price = info.buyoutAmount or 0
            if own and price > own * 1.5 then
                local new = math.max(100, math.floor(own * 1.1 / 100) * 100)
                Trade.cancelQ[#Trade.cancelQ + 1] = { auctionID = info.auctionID, name = name, was = price, price = new,
                                                      id = info.itemKey and info.itemKey.itemID or 0, auto = true }
                Trade.repriced[info.auctionID] = true
                n = n + 1
            end
        end
    end
    if n > 0 then
        if not ForeverQuantAction.key then ForeverQuantAction.Bind() end
        print(string.format("|cff55ccffFQ|r 有 %d 件挂得比自己卖出价高一半以上，撤下来改价重挂（取回背包后自动挂）。", n))
    end
    return n
end
-- 把挂得明显偏低的撤回来重挂（/fq reprice low）：挂价扣完手续费连 15% 利润都不到的，或者不到自己正常卖出价中位数六成的。
-- 撤下来的不指定价：取回背包后贴着同款最低价挂；没有同款时按正常卖出价（没有就按名单上的目标价）。
function Trade.RepriceLow()
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then print("|cff55ccffFQ|r 要先打开拍卖行。") return 0 end
    Trade.cancelQ = Trade.cancelQ or {}
    local queued, n, Lg = {}, 0, ForeverQuantLedger
    for _, c in ipairs(Trade.cancelQ) do queued[c.auctionID] = true end
    if Lg and Lg.Build then Lg.Build() end
    for i = 1, (C_AuctionHouse.GetNumOwnedAuctions() or 0) do
        local info = C_AuctionHouse.GetOwnedAuctionInfo(i)
        if info and (info.status or 0) == 0 and info.auctionID and info.itemLink and not queued[info.auctionID] then
            local name = string.match(info.itemLink, "%[(.-)%]")
            local price, id = info.buyoutAmount or 0, info.itemKey and info.itemKey.itemID or 0
            local cost = 0
            for _, r in ipairs((Lg and Lg.rows) or {}) do
                if r.name == name and r.status == "open" and r.price == price then cost = r.cost or 0 break end
            end
            local own = name and Pricing.OwnSold(name)
            local kn = Trade.Known(id, name)
            local ref = own or (kn and kn.target) or 0
            local thin = cost > 0 and math.floor(price * (1 - AH_CUT)) < cost * 1.15
            if price > 0 and (thin or (ref > 0 and price < ref * 0.6)) and (ref == 0 or price < ref * 0.9) then
                Trade.cancelQ[#Trade.cancelQ + 1] = { auctionID = info.auctionID, name = name, was = price, price = 0, ref = ref > 0 and ref or nil, id = id }
                n = n + 1
                print(string.format("   %s  现挂 %s  买入 %s  正常卖 %s", name or "?", SilverText(price), SilverText(cost), ref > 0 and SilverText(ref) or "?"))
            end
        end
    end
    if n > 0 and not ForeverQuantAction.key then ForeverQuantAction.Bind() end
    print(string.format("|cff55ccffFQ|r 挂得明显偏低的有 %d 件%s", n, n > 0 and "，排队去撤。撤下来的寄到邮箱，取回背包后贴着同款最低价重挂。" or "（没找到：先点开一次「拍卖」页签让列表刷新，再试）。"))
    return n
end
function Trade.CancelOne()                                  -- 由动作键（真实按键）调用
    local q = Trade.cancelQ
    if not q or #q == 0 or GetTime() < (Trade.cancelAt or 0) then return false end
    local c = table.remove(q, 1)
    Trade.cancelAt = GetTime() + 1.5
    if C_AuctionHouse.CanCancelAuction and not C_AuctionHouse.CanCancelAuction(c.auctionID) then
        print(string.format("|cff55ccffFQ|r %s 现在撤不了（可能刚卖掉，或者有人出价了），跳过。", c.name or "?"))
        return true
    end
    local cost
    for _, r in ipairs(ForeverQuantLedger.rows or {}) do
        if r.name == c.name and r.status == "open" then cost = r.cost end
    end
    local ok, err = pcall(C_AuctionHouse.CancelAuction, c.auctionID)
    if not ok then print("|cff55ccffFQ|r 撤单出错：" .. tostring(err)) return true end
    ForeverQuantDB.holdings = ForeverQuantDB.holdings or {}
    local follow = c.price == 0                              -- 价填 0 = 不指定价，取回后贴着同款最低价挂
    local nh = { item_id = c.id, suffix_id = 0, name = c.name, cost = cost or 0, target = follow and (c.ref or c.was) or c.price,
                 fixed = (not follow) and c.price or nil, t = time() }
    if c.lowByUI and not follow then nh.lowByUI = true end
    table.insert(ForeverQuantDB.holdings, nh)
    Trade.stockAt = nil
    print(string.format("|cff55ccffFQ|r 已撤下 %s（原挂 %s），取回背包后按 %s 重挂。还要撤 %d 件。", c.name or "?", SilverText(c.was), follow and "同款最低价" or SilverText(c.price), #q))
    return true
end
-- 「自动管理蓝装」开着、拍卖行也开着时的定时器：每 30 秒把蓝武扫一遍（和绿装的快扫各走各的，插在两轮快扫之间的空档里）；
-- 每 20 秒核一次控价货的状态，有变化（卖了、挂了、收了）就在聊天栏报一句。挂和收在别处，这里只管定时。
function Trade.ControlTick(scanning)
    if not Trade.blue.scan then return end
    Trade.Control()
    local now = GetTime()
    local P = ForeverQuantPool
    if P and now >= (Trade.ctlScanAt or 0) and not ForeverQuantScan.running and not P.Busy() and Trade.state == "idle"
        and not (ForeverQuantPeer and ForeverQuantPeer.Busy()) and not Trade.backlog then
        Trade.ctlScanAt = now + 30
        if ForeverQuantAction and not ForeverQuantAction.key then ForeverQuantAction.Bind() end
        P.StartBlue(true)
    end
    if now < (Trade.ctlSayAt or 0) then return end
    Trade.ctlSayAt = now + 20
    for name, c in pairs(ForeverQuantDB.control) do
        local listed, held = Trade.ControlState(name)
        local bought, spent, sold, got = 0, 0, 0, 0
        for _, line in ipairs(ForeverQuantDB.ledger or {}) do
            local t, kind, total, n = string.match(line, "^(%d+)|(%u+)|%d+|%-?%d+|%d+|(%d+)|([^|]*)")
            if n == name and kind == "BUY" and tonumber(t) >= (c.since or 0) - 3600 then bought, spent = bought + 1, spent + tonumber(total) end
        end
        for _, r in ipairs(ForeverQuantLedger.rows or {}) do
            if r.name == name and r.status == "sold" and r.price and (r.sold or 0) >= (c.since or 0) - 3600 then
                sold, got = sold + 1, got + math.floor(r.price * (1 - AH_CUT))
            end
        end
        local show = {}
        for i, pz in ipairs(listed) do show[i] = SilverText(pz) end
        local sig = #listed .. ":" .. held .. ":" .. sold .. ":" .. bought
        if c.sig ~= sig then
            c.sig = sig
            print(string.format("|cff55ccffFQ|r |cffff8000控价|r %s：挂着 %d 把%s，包里待挂 %d 把 · 开始以来收 %d 把花 %s，卖 %d 把到手 %s，现金净 %s%s",
                name, #listed, #listed > 0 and ("（" .. table.concat(show, " / ") .. "）") or "", held, bought, SilverText(spent), sold, SilverText(got),
                (got - spent >= 0 and "+" or "-"), SilverText(math.abs(got - spent))))
        end
    end
end
-- 某个控价货现在的情况：挂着的价（从低到高）、手里待挂的件数
function Trade.ControlState(name)
    local listed, held = {}, 0
    local Lg = ForeverQuantLedger
    if Lg and Lg.Build then
        Lg.Build()
        for _, r in ipairs(Lg.rows or {}) do
            if r.name == name and r.status == "open" and r.price then listed[#listed + 1] = r.price end
        end
    end
    table.sort(listed)
    for _, h in ipairs(ForeverQuantDB.holdings or {}) do if h.name == name and not h.manual then held = held + 1 end end
    return listed, held
end
-- 给待上架里的控价货排班：轮到的那一把定好价、放行；其余的先按住
function Trade.ControlPlan()
    local hs, state, freed = ForeverQuantDB.holdings or {}, {}, {}
    for _, h in ipairs(hs) do
        local c = not h.manual and not h.lowByUI and Trade.Control(h.name)
        if c then
            h.ctl = true
            state[h.name] = state[h.name] or { Trade.ControlState(h.name) }
            local listed = state[h.name][1]
            local price
            if #listed < c.maxListed and not freed[h.name] then
                price = (listed[1] and listed[1] <= c.front) and c.ask or c.front      -- 前排没有我们的货就先补前排
            end
            if price then
                h.hold, h.post, h.priced_at, h.target = nil, price, time(), price
                freed[h.name] = true                                                  -- 一次只放一把，挂上了再排下一把
            else
                h.hold, h.priced_at = true, time()
            end
        end
    end
end
function Trade.AddHolding(itemId, suffixId, name, cost, target)
    ForeverQuantDB.holdings = ForeverQuantDB.holdings or {}
    table.insert(ForeverQuantDB.holdings, { item_id = itemId, suffix_id = suffixId or 0, name = name, cost = cost, target = target, t = time(),
                                            ctl = Trade.Control(name) and true or nil, hold = Trade.Control(name) and true or nil })
end
-- 掉落配方：名单上的配方，你在拍卖行买了、现在在背包里的，自动排进待上架（玩家 2026-11-20 要的；配方页本身不自动买，买是你手动买）。
-- 只认"账上是从拍卖行买的、还没挂过"的那几张（Ledger 里 status = held），不是凭背包里有就认：别处来的配方不动。
-- 目标卖价 = 电脑端给的"平时卖"；之后和别的货一样走查同款、定价、上架、流拍降价那一套，归「自动上架」开关管。
-- 买来是想自己学的：在「买卖记录」页点那一行的「不卖了」。
function Trade.AdoptRecipes()
    if not Trade.recipeById then
        Trade.recipeById = {}
        for _, r in ipairs(recipes) do Trade.recipeById[r.item_id] = r end
    end
    local Lg, by = ForeverQuantLedger, Trade.recipeById
    if not (Lg and Lg.Build) or next(by) == nil then return 0 end
    Lg.Build()
    ForeverQuantDB.holdings = ForeverQuantDB.holdings or {}
    local queued, n = {}, 0
    for _, h in ipairs(ForeverQuantDB.holdings) do queued[h.item_id] = (queued[h.item_id] or 0) + 1 end
    local held = {}                                        -- 账上买了还没挂的：每种配方几张、一共花了多少
    for _, r in ipairs(Lg.rows or {}) do
        local rec = r.status == "held" and r.item_id and by[r.item_id]
        if rec and (rec.typ or 0) > 0 then
            local e = held[r.item_id] or { qty = 0, cost = 0, name = r.name, typ = rec.typ }
            held[r.item_id] = e
            e.qty, e.cost = e.qty + (r.qty or 1), e.cost + (r.cost or 0)
        end
    end
    if next(held) == nil then return 0 end
    local inBag = {}                                       -- 每种配方在包里有几张
    local getLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
    local getSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    for bag = 0, 4 do
        for slot = 1, (getSlots(bag) or 0) do
            local link = getLink(bag, slot)
            local id = link and tonumber(string.match(link, "item:(%d+)"))
            if id and held[id] then inBag[id] = (inBag[id] or 0) + 1 end
        end
    end
    for id, e in pairs(held) do
        local unit = math.floor(e.cost / math.max(1, e.qty))
        for _ = 1, math.min(e.qty, inBag[id] or 0) - (queued[id] or 0) do
            Trade.AddHolding(id, 0, e.name, unit, e.typ)
            Pricing.Remember(ForeverQuantDB.holdings[#ForeverQuantDB.holdings])
            n = n + 1
            print(string.format("|cff55ccffFQ|r 掉落配方 %s 在背包里：买入 %s，按平时价 %s 排队上架（想自己留着：「买卖记录」页点「不卖了」）。", e.name or "?", SilverText(unit), SilverText(e.typ)))
        end
    end
    return n
end
-- 认领：翻一遍背包，凡是在「绿装捡漏」名单上出现过的装备（你自己手动买的也算），按当时的目标卖价排队上架。
-- 只在你点「上架背包里的货」时做。
function Trade.Adopt(quiet)
    ForeverQuantDB.holdings = ForeverQuantDB.holdings or {}
    local holdings, n = ForeverQuantDB.holdings, 0
    local have = {}                                         -- 同名的已经排了几件
    for _, h in ipairs(holdings) do local k = h.item_id .. ":" .. (h.name or "") have[k] = (have[k] or 0) + 1 end
    local getLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
    local getSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    for bag = 0, 4 do
        for slot = 1, (getSlots(bag) or 0) do
            local link = getLink(bag, slot)
            local id, name = link and tonumber(string.match(link, "item:(%d+)")), link and string.match(link, "%[(.-)%]")
            local kn = Trade.Known(id, name)
            if kn then
                local k = id .. ":" .. name
                if (have[k] or 0) > 0 then
                    have[k] = have[k] - 1                   -- 这一件已经在待上架名单里了
                else
                    n = n + 1
                    local cost = kn.buy
                    local Lg = ForeverQuantLedger
                    if Lg and Lg.Build then                      -- 之前清成"自用"的又拿出来卖：按当时的买入成本记回去
                        Lg.Build()
                        for _, r in ipairs(Lg.rows or {}) do
                            if r.status == "used" and r.name == name then
                                cost = r.cost or cost
                                Lg.Add("RESTOCK", id, 0, 1, cost, name)
                                break
                            end
                        end
                    end
                    Trade.AddHolding(id, kn.suffix, name, cost, kn.target)
                end
            end
        end
    end
    if quiet and n == 0 then return end
    print(string.format("|cff55ccffFQ|r 背包里找到 %d 件名单上出现过的货，待上架共 %d 件：", n, #holdings))
    for _, h in ipairs(holdings) do
        print(string.format("   %s  → 挂 %s%s", h.name or "?", SilverText(h.target), FindInBags(h.item_id, h.suffix_id, h.name) and "" or "  |cffff6060（不在背包里）|r"))
    end
    if #holdings == 0 then print("|cff55ccffFQ|r 背包里没有在「绿装捡漏」名单上出现过的装备。名单外的货要手动挂。") end
end
-- 历史货品：以前买的、旧名单里的、或者名单已经换掉的装备，不在当前 known 里也应当能卖。
-- 只认背包里未绑定的绿/蓝/紫装备（品质 2+、有商店回收价、不是灵魂绑定/任务物品）；
-- 不碰炉石、白色灰色垃圾、材料、消耗品。只会加进待上架，不会触发购买。
function Trade.LegacyEligible(info)
    if not info or info.bound or info.noValue then return false end
    local cls, q, bind, equip, sell = info.class, info.quality, info.bind, info.equip, info.sell
    if cls ~= 2 and cls ~= 4 then return false end
    if (q or 0) < 2 or (sell or 0) <= 0 then return false end
    if bind == 1 or bind == 4 then return false end                    -- 灵魂绑定 / 任务物品
    if not equip or equip == "INVTYPE_NON_EQUIP_IGNORE" then return false end
    return true
end
-- 把背包里尚未登记的可交易装备收进待上架（历史货品）。之后走正常查同款定价：
-- 没有历史模型目标价时，成本先用商店回收价做地板，参考价 = 商店价 × 3；
-- 实际上架时优先贴着同款最低价（见 PriceDecide 的 legacy 分支）。
function Trade.AdoptLegacy(quiet)
    ForeverQuantDB.holdings = ForeverQuantDB.holdings or {}
    local holdings, n = ForeverQuantDB.holdings, 0
    local have = {}
    for _, h in ipairs(holdings) do
        local k = (h.item_id or 0) .. ":" .. (h.name or "")
        have[k] = (have[k] or 0) + 1
    end
    local getLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
    local getSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local getItem = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    local getContainerInfo = C_Container and C_Container.GetContainerItemInfo
    for bag = 0, 4 do
        for slot = 1, (getSlots(bag) or 0) do
            local link = getLink(bag, slot)
            if link then
                local id = tonumber(string.match(link, "item:(%d+)")) or 0
                local name = string.match(link, "%[(.-)%]") or "?"
                local key = id .. ":" .. name
                if id > 0 and (have[key] or 0) > 0 then
                    have[key] = have[key] - 1                    -- 已经在待上架名单里的那几件
                elseif id > 0 and not Trade.Known(id, name) then
                    local base, _, quality, ilvl, req, itype, isub, _, equipLoc, _, sell, classID, subclassID, bindType = getItem(id)
                    local ci = getContainerInfo and getContainerInfo(bag, slot) or nil
                    local info = { class = classID, quality = quality or (ci and ci.quality), sell = sell or 0,
                        equip = equipLoc, bind = bindType, bound = ci and ci.isBound, noValue = ci and ci.hasNoValue }
                    if Trade.LegacyEligible(info) then
                        local vendor = sell or 0
                        local target = math.max(vendor * 3, 100)
                        Trade.AddHolding(id, 0, name, vendor, target)
                        holdings[#holdings].legacy = true
                        have[key] = 0
                        n = n + 1
                    end
                end
            end
        end
    end
    if not quiet or n > 0 then
        print(string.format("|cff55ccffFQ|r 历史货品：从背包认领 %d 件未绑定的绿/蓝装备进入待上架（现有待上架 %d 件）。没有历史目标价的按同款挂价定价、商店回收价当地板。", n, #holdings))
    end
    return n
end

-- 上架查同款时，最便宜的一两件是不是"明显标错的压价单"：返回 (要买几件, 参照价)。
--   它们和后面的同款之间要差一倍以上（MIS_GAP）；三件以上都这么便宜就是行情，不是标错。
--   后面有两件以上同款时拿同款最低价当参照；不足两件时拿原目标价当参照（一件孤零零的高价不可信）。
--   还要买来转手有赚头、钱够。
function Pricing.Mistakes(h, prices)
    if h and h.legacy then return 0 end                 -- 历史货品只查同款定自己的价，不顺带买别人的货
    local MIS_GAP = 2.0
    for k = 1, math.min(2, #prices) do
        local others = #prices - k
        local ref = (others >= 2) and prices[k + 1] or math.min(prices[k + 1] or h.target, h.target)
        if ref and prices[k] * MIS_GAP <= ref then
            local sell = Undercut(ref)
            if math.floor(sell * (1 - AH_CUT)) - prices[k] >= 1500 and prices[k] <= GetMoney() then return k, ref end
            return 0
        end
    end
    return 0
end
-- 这件货（按名字）我们自己最近的卖出价中位数。只认"没到期就卖掉"的，推断出来的不算；不足两笔返回 nil
Pricing.BAD_FROM, Pricing.BAD_TO = 1794620000, 1794642000
function Pricing.OwnSold(name)
    local Lg, ps = ForeverQuantLedger, {}
    if not name or not (Lg and Lg.rows) then return nil end
    for _, r in ipairs(Lg.rows) do                         -- rows 新的在前
        -- 2026-11-13 晚上流拍次数算错，一批货按几个银到几十银挂出去卖掉了：那一段挂的单不是正常价，不拿来当"自己的卖出价"
        local bad = (r.posted or 0) >= Pricing.BAD_FROM and (r.posted or 0) <= Pricing.BAD_TO
        if r.name == name and r.status == "sold" and r.price and not bad and (r.took or 0) < (r.dur or 8) * 3600 - 300 then
            ps[#ps + 1] = r.price
            if #ps >= 5 then break end
        end
    end
    if #ps < 2 then return nil end
    table.sort(ps)
    return ps[math.ceil(#ps / 2)]
end
Pricing.FAST_SEC = 900                                     -- 挂出去多久之内卖掉算"秒卖"
-- 这件货最近两次正常卖出是不是都秒卖：是就返回最近那次的成交价，否则 nil。
-- 补记的卖出时间是对账那一刻（只会偏晚），所以算出来 15 分钟内的一定是真的快
function Pricing.Fast(name)
    local Lg, last, n = ForeverQuantLedger, nil, 0
    if not name or not (Lg and Lg.rows) then return nil end
    for _, r in ipairs(Lg.rows) do                         -- rows 新的在前
        local bad = (r.posted or 0) >= Pricing.BAD_FROM and (r.posted or 0) <= Pricing.BAD_TO
        if r.name == name and r.status == "sold" and r.price and not bad then
            if (r.took or 1e9) > Pricing.FAST_SEC then return nil end
            n, last = n + 1, last or r.price
            if n >= 2 then return last end
        end
    end
    return nil
end
Pricing.DUMP_WAIT = 12 * 3600                              -- 同款被人按商店价抛货：最多等这么久不挂
Pricing.RELIST_KEEP = 0.85                                 -- 流拍一次，下次挂上次价的几成（电脑端 realized.py 的 RELIST_CUT 要跟它一致）
Pricing.SOLO_LIFT = 1.15                                   -- 独家提价的幅度（相对自己卖出价的中位）
Pricing.HOT, Pricing.HOT_BUMP = { "强盗之" }, 0.15         -- 好卖的词缀（名字开头）；没人压价时提多少
local HOT_BUMP = Pricing.HOT_BUMP
local function HotSuffix(name)
    for _, pre in ipairs(Pricing.HOT) do
        if name and string.sub(name, 1, #pre) == pre then return (string.gsub(pre, "之$", "")) end
    end
end
-- 上架前定价：挂之前先查一次这件装备现在的同款挂单，贴着同款最便宜的那件挂（低 3%）。
-- 买入时记下的目标价只是模型估的，常常偏低（挂上去一秒就被买走 = 挂便宜了）。结果两分钟内有效。
-- 两种货，两套做法（玩家 2026-11-22 定的）：
--   走量的（绿装、便宜货）：卖出去优先。贴着同款最低价挂、挂 2 小时、流拍就降价，一路降到不如卖店为止。这一套在下面 PriceDecide 的后半段。
--   走差价的（卖货点 5 金以上的任何货，不分品质和种类）：件数少，一件是一件，可以等。这类货的价差主要是一天里不同钟点造成的——
--   便宜的钟点是进货点，不是该出货的时候。做法：
--     1. 卖货点是个定住的锚（买的时候的目标价 / 配方的平时价），不跟着自己上一次的挂价往下走，流拍也不打折。
--        （2026-11-22 夜里四张 70~86 金买的「蓝图：铁炉」：每 2 小时流拍重挂一次，每次比上次低 3%，135 金一路挂到 93 金，押金烧了十来金。）
--     2. 同款最低价不到卖货点的八成、或者贴着挂连 15% 利润都没有：不上架，留在包里，半小时后再看。
--     3. 压价只压 1 银，不压 3%：几十金的货压 3% 就是几金，对面要是跟价的，等于自己带着行情往下走。
--     4. 同一种一次只挂一件：几件一起挂是自己跟自己抢，押金也是几份。卖掉一件再挂下一件。
--     5. 保护性收购（Pricing.Protect）：压在下面的只有一两件、每件都不超过卖货点的七成、买完后剩下的都在八成以上、预算够，才买。
Pricing.WAIT = { min = 20000, big = 50000, frac = 0.8, buy = 0.7, sec = 1800, maxBuy = 2 }
function Pricing.Anchor(h)                           -- 卖货点
    if not Trade.recipeById then
        Trade.recipeById = {}
        for _, r in ipairs(recipes) do Trade.recipeById[r.item_id] = r end
    end
    if h.anchor then return h.anchor end
    local a = ForeverQuantDB and ForeverQuantDB.anchor and ForeverQuantDB.anchor[h.name or ""]
    local rec = Trade.recipeById[h.item_id]
    return (a and a.p) or (rec and (rec.typ or 0) > 0 and rec.typ) or h.target or 0
end
function Pricing.Remember(h)                         -- 新买进 / 新认领的货：记下卖货点，流拍退回来时照这个数恢复
    if not (h and h.name and (h.target or 0) > 0) then return end
    ForeverQuantDB.anchor = ForeverQuantDB.anchor or {}
    ForeverQuantDB.anchor[h.name] = { p = h.target, blue = h.blue or nil, t = time() }
end
function Pricing.Restore(h)                          -- 流拍退回来重新排队的：卖货点、蓝装标记照原样
    local a = h and ForeverQuantDB.anchor and ForeverQuantDB.anchor[h.name or ""]
    if a then h.anchor, h.blue = a.p, a.blue or h.blue end
end
function Pricing.Slow(h)                             -- 这件是不是走差价的。第二个返回值：是配方
    if not h or h.ctl or h.fixed or h.legacy or Pricing.Dumping(h) then return false end
    local a = Pricing.Anchor(h)
    -- 只按卖货点分线：5 金以上才走差价。2026-11-22 我曾把 2 金以上的蓝装、配方也算进来，结果「公式：附魔手套 - 高级草药学」
    -- （2 金多一张、一天卖十几张，明明是走量的货）被按住不挂、一次只挂一张，两天攒了几十张在包里。玩家 11-24 指出后改回。
    if a < Pricing.WAIT.big then return false end
    local isRecipe = Trade.recipeById[h.item_id] and true or false
    -- 绿装的卖货点如果是别人的挂价带出来的（我们自己卖出的中位连它的三分之一都不到）：那不是走差价的货，是被带偏了。
    -- 卖货点作废，按自己的成交价回到走量那条线（2026-11-30：几件 50 银的绿装按 50 金、15 金挂着，一次只挂一件，根本卖不掉）。
    if not isRecipe and not h.blue then
        local q = select(3, ItemInfo(h.item_id))
        local own = (q == nil or q <= 2) and Pricing.OwnSold(h.name)
        if own and a > own * Trade.GREEN.up then
            h.anchor, h.target, h.relist, h.post, h.priced_at, h.wait, h.waitLow = nil, own, 0, nil, nil, nil, nil
            if ForeverQuantDB.anchor then ForeverQuantDB.anchor[h.name or ""] = nil end
            return false
        end
    end
    return true, isRecipe
end
function Pricing.Stocked(h)                          -- 这种货现在手里（待上架）加拍卖行里挂着的一共几件
    local n = 0
    for _, o in ipairs(ForeverQuantDB.holdings or {}) do
        if o.item_id == h.item_id and o.name == h.name then n = n + 1 end
    end
    local Lg = ForeverQuantLedger
    if Lg and Lg.Build then Lg.Build() end
    for _, r in ipairs((Lg and Lg.rows) or {}) do
        if r.status == "open" and r.name == h.name then n = n + (r.qty or 1) end
    end
    return n
end
-- 清仓：你说"这个不做了，低价出掉"的货（/fq dump 物品号）。贴着同款最低价挂，不守成本线；以后也不再自动买。
function Pricing.Dumping(h)
    local d = ForeverQuantDB and ForeverQuantDB.dump
    return (d and h and h.item_id and d[h.item_id]) and true or false
end
function Pricing.Behind(h)                           -- 走差价的货一次只挂一件：同名的已经有一件挂着，或者排在前面还有一件，这件先等
    if not h or not h.name or not Pricing.Slow(h) then return false end
    for _, o in ipairs(ForeverQuantDB.holdings or {}) do
        if o == h then break end
        if o.name == h.name and (o.fail or 0) < 2 and not o.hold then return true end
    end
    local now = GetTime()
    if not Pricing.openNames or now - (Pricing.openAt or 0) > 1 then
        Pricing.openNames, Pricing.openAt = {}, now
        local Lg = ForeverQuantLedger
        if Lg and Lg.Build then Lg.Build() end
        for _, r in ipairs((Lg and Lg.rows) or {}) do
            if r.status == "open" and r.name then Pricing.openNames[r.name] = true end
        end
    end
    return Pricing.openNames[h.name] or false
end
function Pricing.Protect(h, prices)                  -- 返回 该买下前几件, 买完后参照的价（没有同款了是 nil）；不该买返回 0
    local W = Pricing.WAIT
    local slow, recipe = Pricing.Slow(h)
    if not slow or not Trade.blue.buy then return 0 end
    local anchor = Pricing.Anchor(h)
    local line, k = anchor * W.frac, 0
    while prices[k + 1] and prices[k + 1] - 100 < line do k = k + 1 end
    if k == 0 or k > W.maxBuy then return 0 end
    local sum = 0
    for i = 1, k do
        if prices[i] > anchor * W.buy then return 0 end
        sum = sum + prices[i]
    end
    if sum > GetMoney() then return 0 end
    local tier = Pool.TierOf(h.name)
    local spent = 0
    for i = 1, k do
        if not Pool.BudgetOk(tier, prices[i] + spent, false, recipe) then return 0 end
        spent = spent + prices[i]
    end
    return k, prices[k + 1]
end
-- 标成"该卖店"的货里，自己的降价其实还没降到商店价的（被倾销误伤的）：放回待上架重新定价。
function Pricing.Unvendor()
    local n = 0
    for _, h in ipairs(ForeverQuantDB.holdings or {}) do
        if h.vendor and h.target then
            local vendor = select(11, ItemInfo(h.item_id))
            local cut = math.floor(h.target * (Pricing.RELIST_KEEP ^ (h.relist or 0)) / 100) * 100
            if vendor and math.floor(cut * (1 - AH_CUT)) > vendor then
                h.vendor, h.fail, h.wasInBag, h.post, h.priced_at = nil, nil, nil, nil, nil
                n = n + 1
            end
        end
    end
    if n > 0 then print(string.format("|cff55ccffFQ|r %d 件标成「该卖店」的货其实还没降到底（当时是同款被人按商店价抛货），放回待上架。", n)) end
    return n
end
local function PriceDecide(h, prices)
    local low, n = prices[1], #prices
    if h.legacy and (h.relist or 0) == 0 then
        -- 历史货品没有模型估价：第一次挂价直接跟当前同款市场走，不拿一个拍脑袋的目标价硬扛。
        local vendor = select(11, ItemInfo(h.item_id)) or 0
        local floorP, post, why = math.max(100, math.ceil(vendor / (1 - AH_CUT))), nil, nil
        if low then
            local cand = Undercut(low)
            if cand >= floorP then
                post, why = cand, string.format("历史货品跟同款：%d 件在售，最低 %s", n, SilverText(low))
            else
                post, why = math.max(floorP, h.target or 0), string.format("同款最低 %s 低于商店回收保底，按保底价挂", SilverText(low))
            end
        else
            post, why = math.max(floorP, h.target or 0), "历史货品没有同款在售，按商店价的 3 倍试挂"
        end
        local changed = h.post ~= post
        h.post, h.priced_at, h.wait, h.waitLow = post, time(), nil, nil
        if changed then
            print(string.format("|cff55ccffFQ|r 历史货品定价 %s：%s → 挂 %s（参考 %s，商店回收 %s）", h.name or "?", why, SilverText(post), SilverText(h.target or 0), SilverText(vendor)))
        end
        return
    end
    if Pricing.Slow(h) then                              -- 走差价的货：另一套，见上面的说明
        local a = Pricing.Anchor(h)
        h.target, h.relist = a, 0
        local floorP = math.ceil((h.cost or 0) * 1.15 / (1 - AH_CUT))
        if low and (low - 100 < a * Pricing.WAIT.frac or low - 100 < floorP) then
            h.post, h.priced_at, h.wait = nil, time(), time() + Pricing.WAIT.sec
            if h.waitLow ~= low then
                h.waitLow = low
                print(string.format("|cff55ccffFQ|r %s 先不上架：同款最低 %s，%s，贴着挂就是贱卖。留在包里，半小时后再看。", h.name or "?", SilverText(low),
                    low - 100 < a * Pricing.WAIT.frac and ("还不到卖货点 " .. SilverText(a) .. " 的八成") or ("贴着它挂不到 15% 利润（买入 " .. SilverText(h.cost or 0) .. "）")))
            end
            return
        end
        h.wait, h.waitLow = nil, nil
        local post, why
        if not low then post, why = a, "没有同款在售，按卖货点"
        elseif n == 1 and low > a then post, why = math.floor((low - 100 + a) / 2 / 100) * 100, string.format("只有 1 件同款挂 %s，取它和卖货点的中间", SilverText(low))
        else post, why = math.floor((low - 100) / 100) * 100, string.format("同款 %d 件，最低 %s，压 1 银", n, SilverText(low)) end
        local changed = h.post ~= post
        h.post, h.priced_at = post, time()
        if changed then print(string.format("|cff55ccffFQ|r 定价 %s（走差价）：%s → 挂 %s（卖货点 %s，买入 %s）", h.name or "?", why, SilverText(post), SilverText(a), SilverText(h.cost or 0))) end
        return
    end
    h.wait, h.waitLow = nil, nil
    if (h.relist or 0) > 5 then h.relist = 1 end           -- 老算法数出来的虚高次数：作废，按流拍一次算
    local floorPrice = math.ceil((h.cost or 0) * 1.15 / (1 - AH_CUT))      -- 低于这个价就不到 15% 利润了（历史货品的成本先按商店回收价做地板）
    local post, why
    if not low then
        post, why = h.target, "没有同款在售，按原目标价"
    else
        local cand = Undercut(low)
        if Pricing.Dumping(h) then
            post, why = cand, string.format("清仓，同款 %d 件，最低 %s，贴着挂", n, SilverText(low))
        elseif cand < floorPrice then
            post, why = math.max(h.target, floorPrice), string.format("同款最低只有 %s，贴着它挂就没利润了，按原目标价挂着等", SilverText(low))
        elseif n == 1 and cand > h.target then
            post = math.floor((cand + h.target) / 2 / 100) * 100          -- 只有一件同款，可能是乱标的：取它和模型估价的中间
            why = string.format("只有 1 件同款挂 %s，取它和原目标价的中间", SilverText(low))
        else
            post, why = cand, string.format("同款 %d 件，最低 %s", n, SilverText(low))
        end
    end
    -- 好卖的词缀：没有同款压在我们下面时（没同款，或唯一一件同款挂得比原目标价高），原目标价多半估低了，往上提一档。
    -- 有两件以上同款时本来就跟着市场价走，不用提；流拍过的不提。
    local hot = (h.relist or 0) < 1 and HotSuffix(h.name)
    if hot and (not low or (n == 1 and Undercut(low) > h.target)) then
        local up = math.floor(h.target * (1 + HOT_BUMP) / 100) * 100
        if low then up = math.min(up, Undercut(low)) end                    -- 不越过那一件同款
        if up > post then
            post, why = up, why .. string.format("；「%s」好卖又没人压价，提 %d%%", hot, math.floor(HOT_BUMP * 100 + 0.5))
        end
    end
    -- 独家提价：没有别人在卖同款（或只有一件、还比我们贵），而这件货我们自己卖出过两次以上 -> 按自己卖出价的中位提 15%。
    -- 依据是我们自己的成交：贴着中位挂的一次卖掉 84%，高出 5%-30% 的 79%，买家对这个幅度不敏感。有两件以上同款时照旧跟市场价。
    -- 秒卖的再往上走一档：最近两次都是挂出去 15 分钟内就被买走 = 标低了。这时不按中位、按最近那次的成交价再提 15%；
    -- 哪次卖得慢了（超过 15 分钟）就不再往上，回到按中位提。每一步仍受下面"不超过中位 1.3 倍"的限制，所以是一档一档爬的。
    local solo = (h.relist or 0) < 1 and (not low or n == 1) and Pricing.OwnSold(h.name)
    if solo then
        local fast = Pricing.Fast(h.name)
        local base = (fast and fast > solo) and fast or solo
        local up = math.floor(base * Pricing.SOLO_LIFT / 100 + 0.001) * 100
        if low then up = math.min(up, Undercut(low)) end
        if up > (post or 0) then
            post, why = up, why .. string.format("；%s，%s %s 提 %d%%", low and "只有一件同款还比我们贵" or "只有我们在卖",
                fast and "最近两次都是 15 分钟内卖掉（标低了），按上次成交价" or "按自己卖出价中位", SilverText(base), math.floor((Pricing.SOLO_LIFT - 1) * 100 + 0.5))
        end
    end
    -- 流拍后重新挂的：上次那个价没卖掉，这次要打折。每流拍一次降 15%（Pricing.RELIST_KEEP；2026-11-18 以前是一成，要流动性所以降得快些），一路降下去，不守成本；
    -- 同款有两件以上时跟市场价（哪怕低于成本）。降到"拍卖行到手还不如卖商店"时，就不再挂了，改成建议卖店。
    if (h.relist or 0) > 0 then
        local vendor = select(11, ItemInfo(h.item_id)) or 0
        local cut = math.floor(h.target * (Pricing.RELIST_KEEP ^ h.relist) / 100) * 100
        if low and n >= 2 then
            post, why = math.min(Undercut(low), h.target), string.format("同款 %d 件，最低 %s", n, SilverText(low))      -- 跟市场，但不比上次挂得高
        else
            post, why = cut, low and string.format("只有 1 件同款挂 %s，不参考", SilverText(low)) or "没有同款在售"
        end
        post = math.min(post, cut > 0 and math.max(cut, post) or post)
        why = why .. string.format("；已经挂过 %d 小时没卖掉（上次挂 %s）", h.relist * 8 + 0.5, SilverText(h.target))
        -- 卖店只认"自己一路降价降到底"。同款被人按商店价抛货时（跟市场会直接掉到商店价），我们自己的降价还没走完：
        -- 那不是这件货不值钱，是一时有人倾销。先不挂、半小时后再看；等满 12 小时还这样，就按自己的降价照挂。
        -- （2026-11-26 以前这里直接判卖店：只流拍过一次 2 小时的货也被卖店，最后挂价是商店价的 2~4 倍。）
        if post > 0 and math.floor(post * (1 - AH_CUT)) <= vendor and math.floor(cut * (1 - AH_CUT)) > vendor then
            h.lowSince = h.lowSince or time()
            if time() - h.lowSince < Pricing.DUMP_WAIT then
                h.post, h.priced_at, h.wait = nil, time(), time() + Pricing.WAIT.sec
                if h.waitLow ~= low then
                    h.waitLow = low
                    print(string.format("|cff55ccffFQ|r %s 先不上架：同款 %d 件按商店价在抛（最低 %s，商店收 %s），等它们被买走。本来该挂 %s。",
                        h.name or "?", n, SilverText(low), SilverText(vendor), SilverText(cut)))
                end
                return
            end
            post, why = cut, string.format("同款 %d 件按商店价抛了 12 小时还在，不等了，按自己的降价挂", n)
        end
        if post <= 0 or math.floor(post * (1 - AH_CUT)) <= vendor then
            h.vendor, h.fail = true, 9                          -- fail >= 2 的不会再被自动上架
            h.post, h.priced_at = nil, time()
            print(string.format("|cff55ccffFQ|r %s 流拍 %.1f 次，再降就不如卖商店了（商店收 %s）。不再上架，带去商人那里卖掉就行，账上会自动记。",
                h.name or "?", h.relist, SilverText(vendor)))
            return
        end
    end
    -- 别人的挂价不等于成交价：同款都挂 3 金，可我们自己前几件是 1 金上下卖掉的，那就不能跟着挂 3 金压货。
    -- 这件货自己卖出过两次以上的，挂价不超过"最近几次卖出价的中位数"的 1.3 倍。
    -- 流拍过的更要收着挂：第一次流拍后不超过卖出价中位，再流拍每次再降一成。
    local own = Pricing.OwnSold(h.name)
    local n = h.relist or 0
    local lim = own and math.floor(own * (n < 1 and (1.3 - 0.3 * n) or (0.9 ^ (n - 1))))          -- 没挂满 8 小时的在 1.3 和 1 之间按比例收
    if lim and post and post > lim then
        post = math.max(100, math.floor(lim / 100) * 100)
        why = (why or "") .. string.format("；自己最近卖出价中位 %s，%s", SilverText(own),
            n < 1 and string.format("不超过它的 %.2f 倍", 1.3 - 0.3 * n) or string.format("挂过 %d 小时后不超过它%s", n * 8 + 0.5, n > 1 and string.format("的 %d%%", math.floor(0.9 ^ (n - 1) * 100 + 0.5)) or ""))
    end
    local changed = h.post ~= post
    h.post, h.priced_at = post, time()
    if changed then print(string.format("|cff55ccffFQ|r 定价 %s：%s → 挂 %s（原目标 %s，买入 %s）", h.name or "?", why, SilverText(post), SilverText(h.target), SilverText(h.cost))) end
end
Pricing.Decide = PriceDecide
ForeverQuantPricingDecide = PriceDecide        -- 给测试用
local PRICE_TTL = 300               -- 定价多久算过期（秒）；过期了后台会自己重查
local function PriceFresh(h) return h.post and h.priced_at and time() - h.priced_at < PRICE_TTL end
local function PriceReady(h)        -- 这件有新鲜的定价了吗？没有就发起一次查询
    if ForeverQuantClearance then ForeverQuantClearance.Apply(h) end
    if h.fixed then h.post, h.priced_at = h.fixed, time() return true end      -- 你指定了价的：不查同款
    if ForeverQuantThin and ForeverQuantThin.Price(h) then return true end
    if PriceFresh(h) then return true end
    if h.ctl then return false end                       -- 控价的货不查同款、不跟价：价由排班给
    if Pricing.cur then Pricing.lastWhy = "busy:" .. tostring(Pricing.cur.h and Pricing.cur.h.name); return false end
    local bag, slot = FindInBags(h.item_id, h.suffix_id, h.name)
    if not bag then Pricing.lastWhy = "not_in_bag:" .. tostring(h.name); return false end
    local ok, key = pcall(C_AuctionHouse.GetItemKeyFromItem, ItemLocation:CreateFromBagAndSlot(bag, slot))
    if not ok or not key then h.post, h.priced_at = h.target, time() return true end      -- 查不了就用原目标价
    if ForeverQuantScan.running or Trade.state ~= "idle" or ForeverQuantPeer.cur or Pool.cur or Pool.fav or (Pool.bq and Pool.bq.sent) or not ForeverQuantView.Ready() then
        Pricing.lastWhy = string.format("blocked:%s scan=%s trade=%s peer=%s pool=%s fav=%s bq=%s ready=%s", tostring(h.name),
            tostring(ForeverQuantScan.running), tostring(Trade.state), tostring(ForeverQuantPeer.cur and true), tostring(Pool.cur and true),
            tostring(Pool.fav and true), tostring(Pool.bq and Pool.bq.sent), tostring(ForeverQuantView.Ready()))
        return false
    end
    Pricing.cur, Pricing.since = { h = h, key = key }, GetTime()
    Pricing.lastWhy = "querying:" .. tostring(h.name)
    if not pcall(ForeverQuantView.Search, key, {}, false) then Pricing.cur = nil; h.post, h.priced_at = h.target, time(); Pricing.lastWhy = "search_failed:" .. tostring(h.name); return true end
    return false
end
Pricing.frame = CreateFrame("Frame")
pcall(Pricing.frame.RegisterEvent, Pricing.frame, "ITEM_SEARCH_RESULTS_UPDATED")
Pricing.frame:SetScript("OnEvent", function()
    local c = Pricing.cur
    if not c then return end
    local prices, infos = {}, {}
    for i = 1, (C_AuctionHouse.GetNumItemSearchResults(c.key) or 0) do
        local info = C_AuctionHouse.GetItemSearchResultInfo(c.key, i)
        if info and (info.buyoutAmount or 0) > 0 and not info.containsOwnerItem and not info.containsAccountItem then
            prices[#prices + 1] = info.buyoutAmount
            infos[#infos + 1] = info
        end
    end
    table.sort(prices)
    table.sort(infos, function(a, b) return a.buyoutAmount < b.buyoutAmount end)
    Pricing.cur = nil
    -- 最便宜的一两件明显是标错的：不跟着它压价，直接买下来（买到的进待上架，之后一起挂），自己这件按剩下的同款定价
    local k, ref = 0, nil
    if ForeverQuantModes.sweeping() then k, ref = Pricing.Mistakes(c.h, prices) end
    local guard = false
    if k == 0 and ForeverQuantModes.sweeping() then
        k, ref = Pricing.Protect(c.h, prices)
        guard = k > 0
        if guard then ref = ref or Pricing.Anchor(c.h) end
    end
    -- 上架时顺手买压价单：普通“标错单”仍受每种3件限制，防止滚雪球（2026-11-22 曾 45 分钟买进45张同款配方）。
    -- 但保护性收购不受“手里已有3件”限制：已经压着货还放任更低的压价单留在场上，只会把我们的挂价架在上面。
    if k > 0 and (Pricing.Dumping(c.h) or (not guard and Pricing.Stocked(c.h) >= 3)) then k, guard = 0, false end
    if k > 0 then
        for i = 1, k do
            local info = infos[i]
            local op = { item_id = c.h.item_id, suffix_id = c.h.suffix_id or 0, name = c.h.name, strategy = (guard and c.h.blue) and "BLUE" or "GEAR", ikey = c.key,
                key = c.h.item_id .. ":" .. (c.h.suffix_id or 0) .. ":" .. info.buyoutAmount .. ":" .. tostring(info.auctionID or i),
                stars = 3, verified = true, marked = "want", wantGap = 0, max_unit_price = info.buyoutAmount, target_unit_price = guard and Pricing.Anchor(c.h) or Undercut(ref),
                expected_profit = math.floor((guard and Pricing.Anchor(c.h) or Undercut(ref)) * (1 - AH_CUT)) - info.buyoutAmount, reason = guard and "保护性收购" or "上架时发现的压价单" }
            if ForeverQuantVerdict(op) == "flop" then
                print(string.format("|cff55ccffFQ|r 上架 %s 时发现压价单 %s，但这种货最近流拍太多，不再加码。", c.h.name or "?", SilverText(info.buyoutAmount)))
            elseif not Trade.done[op.key] then
                if guard then print(string.format("|cff55ccffFQ|r 保护性收购 %s：压在下面的这件 %s，不到卖货点 %s 的七成，买下来按卖货点卖。", c.h.name or "?", SilverText(info.buyoutAmount), SilverText(Pricing.Anchor(c.h))))
                else print(string.format("|cff55ccffFQ|r 上架 %s 时发现压价单：%s，其余同款 %s 起。不跟它压价，直接买下来。", c.h.name or "?", SilverText(info.buyoutAmount), SilverText(ref))) end
                if not Trade.Direct(op, info) then Trade.BuyNow(op) end
            end
        end
        local rest = {}
        for i = k + 1, #prices do rest[#rest + 1] = prices[i] end
        prices = rest
    end
    PriceDecide(c.h, prices)
    Pricing.lastWhy = string.format("result:%s n=%d post=%s", tostring(c.h.name), #prices, tostring(c.h.post))
    -- 包里还有同名的：用这一次查到的同款价一起定，不再各查一遍（查询是限速的，和买入、扫货抢同一个额度）
    for _, o in ipairs(ForeverQuantDB.holdings or {}) do
        if o ~= c.h and o.item_id == c.h.item_id and o.name == c.h.name and not o.fixed and not o.ctl and not PriceFresh(o) then PriceDecide(o, prices) end
    end
end)
Pricing.frame:SetScript("OnUpdate", function()
    local c = Pricing.cur
    if c and GetTime() - Pricing.since > 6 then          -- 查询没回来：按"没有同款"处理
        Pricing.cur = nil
        PriceDecide(c.h, {})
        Pricing.lastWhy = "timeout:" .. tostring(c.h.name) .. " post=" .. tostring(c.h.post)
    end
end)

-- 挂多久。保证金三档是 1 : 4 : 12（2026-11-19 游戏里用 /fq dep 实测），2 小时只要 8 小时的四分之一；
-- 而我们卖掉的货 70% 是挂出去 2 小时内卖的，之后多半是被压价盖住了干等。自动取信跑起来以后，流拍的货会自己回来按新行情重挂，
-- 所以绿装改挂 2 小时：等于每 2 小时免费重新定一次价。蓝装买家少，下架的那段空档更亏，仍挂 8 小时。
-- /fq dur 2 | 8 改绿装的档；自动取信没开时退回 8 小时（没人取货，挂短了只会压在信箱里）。
function Trade.PostDur(h)
    if h and (h.blue or h.ctl) then return 2 end
    local w = ForeverQuantDB and ForeverQuantDB.walk
    if ForeverQuantDB and ForeverQuantDB.postDur == 2 then return 2 end
    if not (w and w.on) then return 2 end
    return 1
end
-- 这件待上架的货在不在背包里（不在 = 还在信箱，要去取）。取信那边用它判断有没有货要取
function Trade.InBags(h) return h and h.item_id and FindInBags(h.item_id, h.suffix_id, h.name) ~= nil or false end
-- 自检/自愈：只在信箱确认已空后调用。此时既不在背包、也不在信箱的待上架记录就是幽灵。
function Trade.PruneGhosts(reason, quiet)
    local hs = ForeverQuantDB and ForeverQuantDB.holdings or {}
    local names = {}
    for i = #hs, 1, -1 do
        local h = hs[i]
        if h and h.name and h.item_id and not Trade.InBags(h) then
            names[#names + 1] = h.name or "?"
            table.remove(hs, i)
        end
    end
    if #names > 0 then
        table.sort(names)
        ForeverQuantDB.ghostClean = { t = time(), n = #names, names = names, reason = reason or "selfcheck" }
        if not quiet then
            print(string.format("|cff55ccffFQ|r 自检：%s，清掉 %d 条不在背包也不在信箱的幽灵待上架：%s",
                tostring(reason or "selfcheck"), #names, table.concat(names, "、", 1, math.min(#names, 8)) .. (#names > 8 and " …" or "")))
        end
        if frame and frame:IsShown() then Refresh() end
    end
    return #names, names
end
-- /fq selfcheck：把关键循环状态一次显示并落盘，供人/电脑端核对是否真的在转。
function Trade.SelfCheck()
    local hs = ForeverQuantDB.holdings or {}
    local inBag, missing = 0, {}
    for _, h in ipairs(hs) do
        if Trade.InBags(h) then inBag = inBag + 1 else missing[#missing + 1] = tostring(h.name or "?") end
    end
    local free, get = 0, (C_Container and C_Container.GetContainerNumFreeSlots) or GetContainerNumFreeSlots
    if get then for bag = 0, 4 do free = free + (get(bag) or 0) end end
    local P, W = ForeverQuantPool, ForeverQuantWalk
    local poolN = (P and P.Build and #(P.Build())) or 0
    local pending = W and W.Pending and (W.Pending()) or -1
    local T = Trade.blue or {}
    local online = ForeverQuantAction and ForeverQuantAction.Online and ForeverQuantAction.Online() or false
    local hasMail = HasNewMail and HasNewMail() or false
    local c = { t = time(), holdings = #hs, inBag = inBag, missing = missing, freeSlots = free, pending = pending,
        pool = poolN, poolCap = P and P.TargetCap and P.TargetCap() or nil, poolEma = ForeverQuantDB.quickPoolEma,
        nGreen = P and P.nGreen or nil, nBlue = P and P.nBlue or nil,
        scan = autoOn and true or false, buy = Trade.on and true or false, post = TradeCfg().autoPress and true or false,
        blueScan = T.scan and true or false, blueBuy = T.buy and true or false, bluePost = T.post and true or false,
        online = online, hasMail = hasMail, scanHow = P and P.how or nil, scanN = P and P.n or nil,
        scanDoneAt = P and P.doneAt or nil, pools = poolN, cacheAt = ForeverQuantDB.blue_at }
    ForeverQuantDB.selfcheck = c
    print(string.format("|cff55ccffFQ|r 自检：待上架 %d（在包 %d / 不在包 %d），空位 %d，取信待取 %s；快扫池 %d / 目标 %s（绿 %s / 蓝 %s）；联网=%s 邮件=%s。",
        #hs, inBag, #hs - inBag, free, tostring(pending), poolN, tostring(P and P.TargetCap and P.TargetCap() or 0), tostring(P and P.nGreen or 0), tostring(P and P.nBlue or 0),
        online and "是" or "否", hasMail and "有" or "无"))
    print(string.format("|cff55ccffFQ|r 自检开关：扫货=%s 买入=%s 上架=%s；蓝装 扫货/买入/上架=%s/%s/%s；最近扫描=%s %s 件。",
        c.scan and "开" or "关", c.buy and "开" or "关", c.post and "开" or "关",
        c.blueScan and "开" or "关", c.blueBuy and "开" or "关", c.bluePost and "开" or "关",
        tostring(c.scanHow or "-"), tostring(c.scanN or 0)))
    if #missing > 0 then print("|cff55ccffFQ|r 自检：不在背包的待上架：" .. table.concat(missing, "、", 1, math.min(#missing, 12)) .. (#missing > 12 and " …" or "")) end
    return c
end
-- 同一个名字可以是两件不同的货：这个服「斥候外套」有 6584（25 级）和 15524（31 级）两个编号，手套、腰带也一样。
-- 流拍退回来的货是按名字认的，认回来时可能套上了另一个编号；待上架记录的编号和包里那件对不上，就永远"不在包里"、永远不挂
-- （2026-12-08 玩家发现外套和手套老是漏挂：包里 20 来件没人管，名单上 70 多条找不到货的记录）。
-- 这里对一遍：记录的编号在包里没货、而包里正好有同名、另一个编号、还没人认的货 → 把记录改到那个编号上，价重新查。
-- bagList 只给测试用：{ { id =, name = }, ... }
function Trade.FixIds(bagList)
    local hs = ForeverQuantDB and ForeverQuantDB.holdings
    if not hs or #hs == 0 then return 0 end
    if not bagList then
        bagList = {}
        local getLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
        local getSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
        for bag = 0, 4 do
            for slot = 1, (getSlots(bag) or 0) do
                local link = getLink(bag, slot)
                local id, name = link and tonumber(string.match(link, "item:(%d+)")), link and string.match(link, "%[(.-)%]")
                if id and name then bagList[#bagList + 1] = { id = id, name = name } end
            end
        end
    end
    local inBag, byName, have = {}, {}, {}
    for _, e in ipairs(bagList) do
        local k = e.id .. ":" .. e.name
        inBag[k] = (inBag[k] or 0) + 1
        byName[e.name] = byName[e.name] or {}
        byName[e.name][e.id] = true
    end
    for _, h in ipairs(hs) do local k = (h.item_id or 0) .. ":" .. (h.name or "") have[k] = (have[k] or 0) + 1 end
    local n = 0
    for _, h in ipairs(hs) do
        local k = (h.item_id or 0) .. ":" .. (h.name or "")
        if h.name and byName[h.name] and not h.ctl and (inBag[k] or 0) < have[k] then
            for id2 in pairs(byName[h.name]) do
                local k2 = id2 .. ":" .. h.name
                if id2 ~= h.item_id and inBag[k2] > (have[k2] or 0) then
                    have[k], have[k2] = have[k] - 1, (have[k2] or 0) + 1
                    h.item_id = id2
                    local kn = Trade.Known(id2, h.name)
                    if kn then h.suffix_id = kn.suffix or h.suffix_id; h.target = kn.target or h.target end
                    h.anchor, h.post, h.priced_at, h.wait, h.waitLow, h.lowSince, h.fail, h.failRounds, h.vendor = nil
                    n = n + 1
                    break
                end
            end
        end
    end
    return n
end
-- 排查"包里的货为什么没挂"：把背包里每件货对一遍待上架名单，说出卡在哪一条。/fq bagwhy。结果也存进 bagWhy，电脑端能读。
function Trade.BagWhy()
    local getLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
    local getSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local used, agg, order = {}, {}, {}
    for bag = 0, 4 do
        for slot = 1, (getSlots(bag) or 0) do
            local link = getLink(bag, slot)
            if link then
                local id, suffix = string.match(link, "item:(%d+):[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:(%-?%d*)")
                id, suffix = tonumber(id) or 0, tonumber(suffix) or 0
                local name = string.match(link, "%[(.-)%]") or "?"
                local why, hit
                for _, h in ipairs(ForeverQuantDB.holdings or {}) do
                    if not used[h] and h.item_id == id and (h.name == name or (h.suffix_id or 0) == suffix and suffix ~= 0) then hit = h break end
                end
                if not hit then
                    local same = 0
                    for _, h in ipairs(ForeverQuantDB.holdings or {}) do if h.item_id == id then same = same + 1 end end
                    why = "没有待上架记录" .. (Trade.Known(id, name) and "（名单上有这件，/fq sell 能认领）" or "（名单上也没有）")
                        .. (same > 0 and ("；同编号别的后缀有 " .. same .. " 条记录") or "")
                else
                    used[hit] = true
                    if hit.vendor then why = "标成卖店"
                    elseif (hit.fail or 0) >= 2 then why = "挂失败 " .. hit.fail .. " 次，轮 " .. (hit.failRounds or 0)
                    elseif hit.hold then why = "被按住（hold）"
                    elseif hit.wait and time() < hit.wait then why = "等价到 " .. date("%H:%M", hit.wait)
                    elseif Pricing.Behind(hit) then why = "同名一次只挂一件，前面还有"
                    elseif hit.name ~= name then why = "能挂，但记录上的名字是「" .. (hit.name or "?") .. "」"
                    else why = "能挂" .. (hit.priced_at and ("，上次查价 " .. date("%m-%d %H:%M", hit.priced_at)) or "，还没查过价") .. (hit.ctl and "，控价" or "") end
                end
                local k = name .. "\t" .. why
                if not agg[k] then agg[k] = 0; order[#order + 1] = k end
                agg[k] = agg[k] + 1
            end
        end
    end
    local out, ghosts = {}, 0
    for _, k in ipairs(order) do
        local name, why = string.match(k, "^(.-)\t(.*)$")
        out[#out + 1] = string.format("%s ×%d：%s", name, agg[k], why)
    end
    for _, h in ipairs(ForeverQuantDB.holdings or {}) do
        if not used[h] then ghosts = ghosts + 1; out[#out + 1] = string.format("（不在包里的记录）%s  fail=%s", h.name or "?", tostring(h.fail or 0)) end
    end
    ForeverQuantDB.bagWhy = { t = time(), lines = out }
    local shown = 0
    for _, l in ipairs(out) do
        if shown < 25 and not string.find(l, "：能挂，", 1, true) and not string.find(l, "^（不在包里") and not string.find(l, "名单上也没有", 1, true) then print("|cff55ccffFQ|r " .. l); shown = shown + 1 end
    end
    print(string.format("|cff55ccffFQ|r 背包对账：共 %d 行，不在包里的记录 %d 条。全部结果已存下。", #out, ghosts))
end
-- 只读导出背包里每件东西的元数据，给历史货品的定价/筛选做诊断（/fq bagdump）。
function Trade.BagDump()
    local getLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
    local getSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local getItem = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    local instant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
    local getContainerInfo = C_Container and C_Container.GetContainerItemInfo
    local out = {}
    for bag = 0, 4 do
        for slot = 1, (getSlots(bag) or 0) do
            local link = getLink(bag, slot)
            if link then
                local id, suffix = string.match(link, "item:(%d+):[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:(%-?%d*)")
                id, suffix = tonumber(id) or 0, tonumber(suffix) or 0
                local name = string.match(link, "%[(.-)%]") or "?"
                local base, _, quality, ilvl, req, itype, isub, _, equipLoc, _, sell, classID, subclassID, bindType = getItem(id)
                local _, _, _, iloc, _, icls, isubs = instant(id)
                local ci = getContainerInfo and getContainerInfo(bag, slot) or nil
                out[#out + 1] = { bag = bag, slot = slot, id = id, suffix = suffix, name = name, base = base or name,
                    quality = quality or (ci and ci.quality), ilvl = ilvl, req = req, type = itype, subtype = isub,
                    equip = equipLoc or iloc, class = classID or icls, subclass = subclassID or isubs, sell = sell or 0,
                    bind = bindType, stack = ci and ci.stackCount, count = ci and ci.count, bound = ci and ci.isBound,
                    noValue = ci and ci.hasNoValue }
            end
        end
    end
    ForeverQuantDB.bagDump = out
    print(string.format("|cff55ccffFQ|r 背包元数据：%d 件，已存 bagDump。", #out))
    return out
end
ForeverQuantTradeInBags = Trade.InBags
-- 流拍一次算几次：流拍惩罚、降价这些规矩都是按"挂满 8 小时没卖掉 = 1 次"定的，挂 2 小时流拍只算 1/4 次
function Trade.ExpUnit(durHours) return math.min(1, (durHours or 8) / 8) end
local function DoPost(quiet)
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then
        if not quiet then print("|cff55ccffFQ|r 请先打开拍卖行") end
        return
    end
    local holdings = ForeverQuantDB.holdings or {}
    for i, h in ipairs(Trade.PostOrder(holdings)) do
        local bag, slot = FindInBags(h.item_id, h.suffix_id, h.name)
        if bag then
            if Trade.Postable(h) and not Trade.posting and (not Trade.ctlOnly or h.ctl or h.blue) then
                if not PriceReady(h) then return end       -- 价还没查好：后台在查，查好后按钮会变成"挂出"
                local loc = ItemLocation:CreateFromBagAndSlot(bag, slot)
                buySignal:Hide()
                local ok, err = pcall(C_AuctionHouse.PostItem, loc, Trade.PostDur(h), 1, nil, h.post)
                if ok then
                    -- 等那个格子里的东西真的离开背包才算挂上。认格子不认名字：包里有两件同名的时候，
                    -- 挂掉一件、另一件还在，按名字找会以为没挂上，结果留下一条根本不存在的"待上架"
                    local getLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
                    Trade.posting = { h = h, since = GetTime(), bag = bag, slot = slot, link = getLink(bag, slot) }
                else
                    h.fail, h.failAt = (h.fail or 0) + 1, time()
                    print("|cff55ccffFQ|r 上架出错：" .. tostring(err))
                end
                return
            end
        end
    end
    if not Trade.posting and not quiet then
        print(#holdings > 0 and "|cff55ccffFQ|r 待上架的东西不在背包里（或上架失败过两次），先去邮箱取。" or "|cff55ccffFQ|r 没有待上架的东西。")
    end
end

-- 动作键：一个键管三件事。有待买的就买；否则有能上架的就上架；同时它也是电脑端程序的"在线心跳"——
-- 插件隔一会儿亮一下蓝色信号请 agent 按这个键，按了就说明 agent 活着，面板上显示"电脑端：在线"。
local Action = { seen = nil, nextPing = 0, pinging = false }
ForeverQuantAction = Action
local actionBtn = CreateFrame("Button", "ForeverQuantActionButton", UIParent)
actionBtn:SetScript("OnClick", function()
    -- 信号亮着时来的按键都算"电脑端在线"：以前只认心跳那一下，连着买货 / 上架超过两分半钟时心跳排不上，面板就误报"没连上"
    if buySignal:On() then Action.seen = GetTime() end
    if Action.pinging then
        Action.pinging = false
        buySignal:Hide()
    end
    Action.nextPing = GetTime() + 60
    if Trade.state == "ready" then
        DoBuy()
    elseif Trade.cancelQ and #Trade.cancelQ > 0 then
        Trade.CancelOne()
    elseif ForeverQuantGoods and ForeverQuantGoods.Wanted() then        -- 大宗捡漏：确认购买 / 上架（见 Scan.lua 的 GOODS 段）
        ForeverQuantGoods.Act()
    elseif ForeverQuantJunk and ForeverQuantJunk.Wanted() then
        ForeverQuantJunk.DeleteOne()
    elseif (Trade.on or #(ForeverQuantDB.holdings or {}) > 0) and Trade.state == "idle" and not Trade.posting then
        DoPost(true)
    end
end)
function Action.Online() return Action.seen and (GetTime() - Action.seen) < 150 end

-- 上架的后续：确认物品离开背包；需要的话给"按上架键"的信号
local postTick = 0
local postFrame = CreateFrame("Frame")
postFrame:SetScript("OnUpdate", function(_, elapsed)
    postTick = postTick + elapsed
    if postTick < 0.4 then return end
    postTick = 0
    if not ForeverQuantDB then return end
    local holdings = ForeverQuantDB.holdings or {}       -- 没有持仓也要往下走：后面还有心跳
    if not Trade.posting and GetTime() >= (Trade.planAt or 0) then      -- 排班要翻一遍账本，两秒做一次就够
        Trade.planAt = GetTime() + 2
        Trade.ControlPlan()
    end
    if Trade.posting then
        local h = Trade.posting.h
        local P = Trade.posting
        local getLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
        local gone
        if P.bag and P.link then gone = getLink(P.bag, P.slot) ~= P.link else gone = not FindInBags(h.item_id, h.suffix_id, h.name) end
        if gone then
            for i, x in ipairs(holdings) do if x == h then table.remove(holdings, i) break end end
            TLog("POST", h, h.post or h.target)
            print(string.format("|cff55ccffFQ|r |cff40ff40已上架|r %s  挂 %s  买 %s",
                h.name or "?", SilverText(h.post or h.target), SilverText(h.cost)))
            Trade.posting = nil
            if frame:IsShown() then Refresh() end
        elseif GetTime() - Trade.posting.since > 5 then
            h.fail, h.failAt = (h.fail or 0) + 1, time()
            print(string.format("|cff55ccffFQ|r %s 没挂上（第 %d 次）。%s", h.name or "?", h.fail, h.fail >= 2 and "半小时后再试。" or ""))
            Trade.posting = nil
        end
        return
    end
    if MerchantFrame and MerchantFrame:IsShown() then
        for i = #holdings, 1, -1 do
            local h = holdings[i]
            if h.vendor then
                local inBag = FindInBags(h.item_id, h.suffix_id, h.name) ~= nil
                if h.wasInBag and not inBag then
                    local vendor = select(11, ItemInfo(h.item_id)) or 0
                    ForeverQuantLedger.Add("VENDOR", h.item_id, 0, 1, vendor, h.name)
                    table.remove(holdings, i)
                    print(string.format("|cff55ccffFQ|r %s 卖给商人了，收回 %s（买入 %s）。", h.name or "?", SilverText(vendor), SilverText(h.cost or 0)))
                else
                    h.wasInBag = inBag
                end
            end
        end
    end
    -- 「自动上架」开着：掉落配方、以及取回/流拍/旧号留下来的未绑定历史装备，隔十秒认领一次。
    -- 不认领就会越攒越多把背包塞满；取信只留一个空位时，下一封会永远拿不出来，形成死循环。
    if AuctionHouseFrame and AuctionHouseFrame:IsShown() and TradeCfg().autoPress and GetTime() >= (Trade.recipeAt or 0) then
        Trade.recipeAt = GetTime() + 10
        Trade.AdoptRecipes()
        Trade.AdoptLegacy(true)
    end
    -- 后台定价：拍卖行开着、背包里有待上架的货，就主动把价查好（不用你点），按钮跟着变
    -- 先后要和真正上架的那一步（DoPost）一样，都按 Trade.PostOrder：以前这里按清单原顺序查价、请按键，上架却按快货优先挑，
    -- 货一多两边挑的不是同一件——查好价的那件不挂，要挂的那件没价，按键白按、查好的价放到过期（2026-12-06 待上架 447 件时上架慢到二十多秒一件）
    local ordered = holdings
    if AuctionHouseFrame and AuctionHouseFrame:IsShown() and #holdings > 0 then ordered = Trade.PostOrder(holdings) end
    if AuctionHouseFrame and AuctionHouseFrame:IsShown() then
        for _, h in ipairs(ordered) do
            if Trade.Postable(h) and not PriceFresh(h) and FindInBags(h.item_id, h.suffix_id, h.name) then PriceReady(h) break end
        end
    end
    if frame:IsShown() then
        local text = ForeverQuantModes.SellState()
        if text ~= Pricing.shown then Pricing.shown = text; Refresh() end
    end
    -- 自动上架：狙击开着、允许自动按键、拍卖行开着、当前没有待买的，而且背包里有持仓
    -- 集中上架：点一次按钮开一轮，把背包里待上架的一口气挂完就自己停（不用开着「自动上架」）
    if Trade.batch and not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then
        print(string.format("|cff55ccffFQ|r 拍卖行关了，集中上架停下：这一轮挂了 %d 件。", Trade.batch.total - Trade.batch.left))
        Trade.batch = nil
    end
    -- 改价重挂排着队要撤的：请电脑端按键，一次撤一件
    if Trade.cancelQ and #Trade.cancelQ > 0 and Action.keyIdx and Trade.state == "idle" and not Trade.posting
        and AuctionHouseFrame and AuctionHouseFrame:IsShown() and not auto then
        if GetTime() >= (Trade.cancelAt or 0) then
            Action.pinging = false
            buySignal:ShowKey(Action.keyIdx)
        end
        return
    end
    -- 蓝武（控价的货、自动买进的蓝武）听「自动管理蓝装」的：它开着、拍卖行开着、轮到了就挂，只挂蓝武，绿装的待上架不动
    local allowAll = TradeCfg().autoPress or Trade.batch
    -- 积压多了先上架（玩家 2026-12-06 同意）：包里能挂的攒到 20 件以上，绿装、蓝装的扫货先停，全部查询额度给上架；挂到剩 3 件以内再恢复。
    -- 只在真的在自动上架时才停（开着自动上架、拍卖行开着、电脑端在线），不然会变成既不扫也不挂。最多连停 10 分钟，之后至少放 5 分钟扫货。
    -- 已经排队要买的照买；大宗 / 囤货那一遍不停。/fq backlog off 关掉。
    if GetTime() >= (Trade.backlogAt or 0) then
        Trade.backlogAt = GetTime() + 2
        local n, now = 0, GetTime()
        if allowAll and not ForeverQuantDB.backlogOff and Action.keyIdx and Action.Online() and AuctionHouseFrame and AuctionHouseFrame:IsShown() then
            for _, h in ipairs(holdings) do
                if not h.ctl and Trade.Postable(h) and FindInBags(h.item_id, h.suffix_id, h.name) then n = n + 1 end
            end
        end
        if Trade.backlog then
            if n <= 3 or now - Trade.backlog > 600 then
                print(string.format("|cff55ccffFQ|r 积压%s，扫货恢复。", n <= 3 and "挂完了" or string.format("挂了 10 分钟还剩 %d 件，先放扫货跑 5 分钟", n)))
                if n > 3 then Trade.backlogRest = now + 300 end
                Trade.backlog = nil
            end
        elseif n >= 20 and now >= (Trade.backlogRest or 0) then
            Trade.backlog = now
            print(string.format("|cff55ccffFQ|r 包里有 %d 件等着上架：扫货先停，先把货挂完。", n))
        end
    end
    local ctlGo = false
    if not allowAll and Trade.blue.post then
        for _, h in ipairs(holdings) do
            if (h.ctl or h.blue) and Trade.Postable(h) and FindInBags(h.item_id, h.suffix_id, h.name) then ctlGo = true break end
        end
        if ctlGo and not Action.keyIdx then Action.Bind() end
    end
    if (Trade.on or #holdings > 0) and (allowAll or ctlGo) and Action.keyIdx and Trade.state == "idle"
        and AuctionHouseFrame and AuctionHouseFrame:IsShown() and not auto then
        local left = 0
        for _, h in ipairs(holdings) do
            if Trade.Postable(h) and FindInBags(h.item_id, h.suffix_id, h.name) then left = left + 1 end
        end
        if Trade.batch then
            Trade.batch.left = left
            if left == 0 then
                print(string.format("|cff55ccffFQ|r |cff40ff40集中上架完成|r：这一轮挂了 %d 件。", Trade.batch.total))
                Trade.batch = nil
                if frame:IsShown() then Refresh() end
            end
        end
        for _, h in ipairs(ordered) do
            if Trade.Postable(h) and (allowAll or h.ctl or h.blue) and FindInBags(h.item_id, h.suffix_id, h.name) then
                if not PriceReady(h) then return end       -- 先查同款定好价，再请电脑端按键
                Action.pinging = false
                Trade.ctlOnly = not allowAll               -- 告诉下面真正上架的那一步：这次只许挂控价的货
                buySignal:ShowKey(Action.keyIdx)
                return
            end
        end
    end
    -- 大宗捡漏：报价对上了等确认购买，或者货取回背包了等上架：请 agent 按动作键
    if Action.keyIdx and not auto and Trade.state ~= "ready" and ForeverQuantGoods and ForeverQuantGoods.Wanted() then
        Action.pinging = false
        buySignal:ShowKey(Action.keyIdx)
        return
    end
    -- 钓鱼时背包快满、包里有标记过的垃圾：请 agent 按动作键扔一堆
    if Action.keyIdx and not auto and Trade.state ~= "ready" and ForeverQuantJunk and ForeverQuantJunk.Wanted() then
        Action.pinging = false
        buySignal:ShowKey(Action.keyIdx)
        return
    end
    -- 心跳：没有别的信号在亮时，每分钟请 agent 按一次动作键
    local now = GetTime()
    if Action.pinging then
        if now > Action.pingUntil then Action.pinging = false; buySignal:Hide(); Action.nextPing = now + 60 end
    elseif Action.keyIdx and not auto and Trade.state ~= "ready" and now >= Action.nextPing and not signal:IsShown() then
        Action.pinging, Action.pingUntil = true, now + 3
        buySignal:ShowKey(Action.keyIdx)
    end
end)

local function BindFirstFree(keys, buttonName)
    local mine = "CLICK " .. buttonName .. ":LeftButton"
    for i, k in ipairs(keys) do if GetBindingAction(k) == mine then return k, i end end
    for i, k in ipairs(keys) do
        if GetBindingAction(k) == "" then
            SetBindingClick(k, buttonName)
            SaveBindings(GetCurrentBindingSet())
            return k, i
        end
    end
end

function Action.Bind()
    if Action.key then return Action.key end
    if InCombatLockdown and InCombatLockdown() then return end
    Action.key, Action.keyIdx = BindFirstFree(DE_KEYS, "ForeverQuantActionButton")
    return Action.key
end

function Trade.Toggle(arg)
    local cfg = TradeCfg()
    if InCombatLockdown and InCombatLockdown() then print("|cff55ccffFQ|r 战斗中不能改按键") return end
    if arg == "auto" then
        cfg.autoPress = not cfg.autoPress
        print("|cff55ccffFQ|r 自动上架：" .. (cfg.autoPress and "开（查好同款价就自动挂出去）" or "关（要你点「挂出」按钮）"))
        return
    end
    Trade.on = not Trade.on
    if not Trade.on then
        Trade.queue, Trade.cur, Trade.ready, Trade.state = {}, nil, nil, "idle"
        buySignal:Hide()
        print("|cff55ccffFQ|r 自动买入已关闭。")
        return
    end
    Action.Bind()
    Trade.key, Trade.keyIdx = Action.key, Action.keyIdx
    Trade.spent = 0
    local n = Trade.Enqueue()
    print(string.format("|cff55ccffFQ|r 自动买入已开启：只买「建议」一栏是「买」的；没有花费上限，金币够就买。动作键 %s（买入和上架都是它）。当前排队 %d 条。",
        Trade.key or "未绑定", n))
    if not Trade.key then print("|cff55ccffFQ|r 没有空闲的键可以绑定买入，请在按键设置里手动绑定。") end
end

--------------------------------------------------------------------------------
-- 账本：不管用什么方式买卖（本插件、Auctionator、游戏自带界面）都记。
-- 买入和上架：在游戏接口上挂钩子。卖出、流拍：靠系统消息。每条记一行，存在 ForeverQuantDB.ledger：
--   时间|类型|物品ID|后缀ID|数量|总价(铜)|名称|附加
-- 类型：BUY 买入 / POST 上架 / SOLD 卖出 / EXPIRED 流拍 / CANCEL 撤单
--------------------------------------------------------------------------------
local Ledger = {}
ForeverQuantLedger = Ledger

local function ParseLink(link)
    if not link then return 0, 0, "?" end
    local id, suffix = string.match(link, "item:(%d+):[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:(%-?%d*)")
    if not id then id = string.match(link, "item:(%d+)") end
    return tonumber(id) or 0, tonumber(suffix) or 0, string.match(link, "%[(.-)%]") or "?"
end

-- 两本只增不减的账要封顶。游戏读存盘文件有个硬限制：一个文件里不同的字符串和数字加起来不能超过 262143 个，
-- 超了整个文件拒读（constant table overflow），等于所有记录都没了。2026-12-07 流水 13 万行、操作日志 6 万行时撞上了。
-- 电脑端的数据库里每一条都有（按"第几条"记），所以游戏里只留近的：流水留最近 5 天、最多 7 万行；操作日志游戏里没人读，留 5000 行。
-- 裁掉了多少条记在 ledgerBase / tradeBase 里，"第几条"照旧往上数，电脑端对得上。登录和退出（存盘前）各裁一次。
function ForeverQuantTrimBooks(now)
    local db = ForeverQuantDB
    if type(db) ~= "table" then return 0, 0 end
    local function cut(key, baseKey, from)
        local lg = db[key]
        if from <= 1 then return 0 end
        local new = {}
        for i = from, #lg do new[#new + 1] = lg[i] end
        db[key], db[baseKey] = new, (db[baseKey] or 0) + from - 1
        return from - 1
    end
    local a, b = 0, 0
    local lg = db.ledger
    if type(lg) == "table" and #lg > 2000 then
        local cutoff, from = (now or time()) - 5 * 86400, #lg + 1
        for i = 1, #lg do
            if (tonumber(string.match(lg[i], "^(%d+)|")) or 0) >= cutoff then from = i break end
        end
        from = math.max(math.min(from, #lg - 1999), #lg - 69999)      -- 至少留 2000 行，最多留 7 万行
        if from > 1000 then a = cut("ledger", "ledgerBase", from) end -- 攒够一千行再裁，免得每次登录都换一张表
    end
    lg = db.tradeLog
    if type(lg) == "table" and #lg > 8000 then b = cut("tradeLog", "tradeBase", #lg - 4999) end
    return a, b
end
do
    local f = CreateFrame("Frame")
    f:RegisterEvent("PLAYER_LOGIN")
    f:RegisterEvent("PLAYER_LOGOUT")
    f:SetScript("OnEvent", function() pcall(ForeverQuantTrimBooks) end)
end

local function LAdd(kind, id, suffix, qty, total, name, extra)
    ForeverQuantDB.ledger = ForeverQuantDB.ledger or {}
    local lg = ForeverQuantDB.ledger
    lg[#lg + 1] = string.format("%d|%s|%d|%d|%d|%d|%s|%s", Ledger.stamp or time(), kind, id or 0, suffix or 0, qty or 1, total or 0,
        string.gsub(name or "?", "|", "/"), extra or "")
    if ForeverQuantWire and ForeverQuantWire.Note then pcall(ForeverQuantWire.Note, "LEDGER", ((ForeverQuantDB.ledgerBase or 0) + #lg) .. "\t" .. lg[#lg]) end      -- 不等重载，这一笔直接送到电脑上（"第几条<TAB>原始行"）
    if (kind == "POST" or kind == "SOLD" or kind == "EXPIRED" or kind == "CANCEL") and name and ForeverQuantThin then
        pcall(ForeverQuantThin.OnLedger, kind, name, total)
    end
    -- 蓝色武器卖出了：在聊天栏单独醒目地报一句（批量核对老账时推出来的不报）
    if (kind == "SOLD" or kind == "PAID") and extra ~= "按件数核对" and extra ~= "排除法" and Ledger.IsBlue(name) then
        Ledger.Build()
        local row
        for _, r in ipairs(Ledger.rows or {}) do                     -- rows 新的在前
            if r.name == name and r.status == "sold" then row = r break end
        end
        local got = row and row.price and math.floor(row.price * (1 - AH_CUT)) or nil
        print(string.format("|cff55ccffFQ|r |cff0070dd◆◆ 蓝武卖出 ◆◆|r |cff0070dd[%s]|r%s%s%s", name or "?",
            row and row.price and ("  卖 " .. SilverText(row.price)) or "",
            row and row.cost and ("  买 " .. SilverText(row.cost)) or "",
            row and row.net and ("  |cff40ff40净赚 " .. SilverText(row.net) .. "|r") or (got and ("  到手 " .. SilverText(got)) or "")))
        if PlaySound then pcall(PlaySound, (SOUNDKIT and SOUNDKIT.IG_QUEST_LIST_COMPLETE) or 878, "Master") end
    end
    if frame:IsShown() and mode == "ledger" then Refresh() end
end
-- 这个名字是不是蓝色武器（按电脑端给的蓝武名单认）
function Ledger.IsBlue(name)
    if not Ledger.blueNames then
        local t = {}
        for _, r in ipairs(data.blue and data.blue.items or {}) do t[r.name] = true end
        Ledger.blueNames = t
    end
    return name ~= nil and Ledger.blueNames[name] == true
end

Ledger.Add = LAdd
local pendingBuys = {}          -- 发出了购买请求、还没确认扣钱的
local ledgerFrame = CreateFrame("Frame")
pcall(function()
    hooksecurefunc(C_AuctionHouse, "PlaceBid", function(auctionID, amount)
        local info = C_AuctionHouse.GetAuctionInfoByID and C_AuctionHouse.GetAuctionInfoByID(auctionID)
        local id, suffix, name = ParseLink(info and info.itemLink)
        local op = Trade.state == "buying" and Trade.ready and Trade.ready.op
        local ab = op and op.strategy == "BLUE" and not op.manual and not op.ctlBuy and op.marked ~= "want"       -- 插件自动扫进来的蓝武：占扫货预算
        pendingBuys[#pendingBuys + 1] = { since = GetTime(), money = GetMoney(), amount = amount, id = id, suffix = suffix, name = name, qty = 1, ab = ab }
    end)
end)
pcall(function()
    hooksecurefunc(C_AuctionHouse, "ConfirmCommoditiesPurchase", function(itemID, quantity)
        pendingBuys[#pendingBuys + 1] = { since = GetTime(), money = GetMoney(), id = itemID, suffix = 0, name = ItemInfo(itemID) or ("物品" .. itemID), qty = quantity }
    end)
end)
pcall(function()
    hooksecurefunc(C_AuctionHouse, "PostItem", function(item, duration, quantity, bid, buyout)
        local link = C_Item and C_Item.GetItemLink and C_Item.DoesItemExist(item) and C_Item.GetItemLink(item)
        local id, suffix, name = ParseLink(link)
        local dep = 0
        pcall(function() dep = C_AuctionHouse.CalculateItemDeposit(item, duration, quantity or 1) or 0 end)
        local ph = Trade.posting and Trade.posting.h                    -- 这一件之前流拍过几次，跟着这笔挂单记下来（按件记，不按名字数）
        local re = (ph and ph.name == name and (ph.relist or 0) > 0) and (",re=" .. ph.relist) or ""
        LAdd("POST", id, suffix, quantity or 1, buyout or bid or 0, name, "dep=" .. dep .. ",dur=" .. tostring(duration or 2) .. re)
    end)
end)
pcall(function()
    hooksecurefunc(C_AuctionHouse, "PostCommodity", function(item, duration, quantity, unitPrice)
        local link = C_Item and C_Item.GetItemLink and C_Item.DoesItemExist(item) and C_Item.GetItemLink(item)
        local id, suffix, name = ParseLink(link)
        LAdd("POST", id, suffix, quantity or 1, (unitPrice or 0) * (quantity or 1), name, "commodity")
    end)
end)
ledgerFrame:SetScript("OnUpdate", function()
    if Ledger.askOwnedAt and GetTime() >= Ledger.askOwnedAt and not ForeverQuantScan.running then      -- 开拍卖行后要一次"我的拍卖"用来对账
        Ledger.askOwnedAt = nil
        pcall(C_AuctionHouse.QueryOwnedAuctions, {})
        if AuctionHouseFrame and AuctionHouseFrame:IsShown() then
            if (Trade.blue.post or Trade.blue.buy) and next(ForeverQuantDB.control or {}) then
                Ledger.askOwnedAt = GetTime() + 60       -- 有控价的货：每分钟对一次账，卖掉了才知道该补货
            end
            -- 拍卖行一直开着（机器挂着扫货）时每 10 分钟对一次账：卖出时间就能准到 10 分钟以内，才看得出一天里哪个钟点卖得动。
            -- 以前只在打开拍卖行那一下对账，夜里卖掉的货全记在第二天早上那一刻
            Ledger.askOwnedAt = Ledger.askOwnedAt or (GetTime() + 600)
        end
    end
    if Ledger.mailAt and GetTime() >= Ledger.mailAt then
        Ledger.mailAt = nil
        pcall(Ledger.MailScan)
        Ledger.quiet = nil
    end
    if Ledger.bagAt and GetTime() >= Ledger.bagAt and not Trade.posting and #pendingBuys == 0 then
        Ledger.bagAt = nil
        Ledger.BagCheck()
    end
    if #pendingBuys == 0 then return end
    local now = GetTime()
    for i = #pendingBuys, 1, -1 do
        local b = pendingBuys[i]
        local spent = b.money - GetMoney()
        if spent > 0 and (not b.amount or spent >= b.amount) then        -- 钱真的扣了才算买到
            LAdd("BUY", b.id, b.suffix, b.qty, b.amount or spent, b.name, b.ab and "ab" or nil)
            Trade.MarkManual(b.id, b.name, b.amount or spent)                -- 你自己在拍卖行点的：名单上对应那条也标成买到了
            local kn = Trade.state ~= "buying" and Trade.Known(b.id, b.name)      -- 插件排队买的那条路自己会记，别记两遍
            if kn then
                Trade.AddHolding(b.id, kn.suffix, b.name, b.amount or spent, kn.target)
                print(string.format("|cff55ccffFQ|r 你买的 %s 在捡漏名单上（当时 %d 星），已排进待上架：目标 %s。去邮箱取回后会挂出去。",
                    b.name, kn.stars or 1, SilverText(kn.target)))
            end
            table.remove(pendingBuys, i)
        elseif now - b.since > 8 then
            table.remove(pendingBuys, i)                                  -- 没扣钱：没买到
        end
    end
end)

-- 系统消息：把"你的拍卖品 %s 已售出"这类格式串变成能取出物品名的匹配式
local function MsgPattern(fmt)
    if not fmt or fmt == "" then return nil end
    local p = string.gsub(fmt, "([%^%$%(%)%.%[%]%*%+%-%?])", "%%%1")
    return "^" .. string.gsub(p, "%%s", "(.+)") .. "$"        -- 之前这里写成了匹配 "%%s"，永远对不上，所以卖出一条都没记
end
local SOLD_PAT, EXPIRED_PAT = MsgPattern(ERR_AUCTION_SOLD_S), MsgPattern(ERR_AUCTION_EXPIRED_S)
pcall(ledgerFrame.RegisterEvent, ledgerFrame, "CHAT_MSG_SYSTEM")
local function PlainName(n) return string.match(n, "%[(.-)%]") or n end       -- 消息里可能是带颜色的物品链接
local SOLD_PATS = { SOLD_PAT, "^你拍卖的(.+)已经售出。?$", "^你的拍卖品(.+)已售出。?$", "^A buyer has been found for your auction of (.+)%.$" }
local EXPIRED_PATS = { EXPIRED_PAT, "^你拍卖的(.+)已经过期。?$", "^你的拍卖品(.+)已过期。?$", "^Your auction of (.+) has expired%.$" }
-- 流拍（到期没卖掉）的货会退回邮箱：记一笔，并把它放回待上架，回到背包后照常重新定价、重新挂
function Ledger.Expired(name, note, mode)        -- mode: nil = 账上在售的；"fix" = 误记成卖出的；"unknown" = 去向不明的
    local fix = mode == "fix" or mode == true
    Ledger.Build()
    local row
    for i = #(Ledger.rows or {}), 1, -1 do                 -- 同名的取最早挂的那一件
        local r = Ledger.rows[i]
        if r.status == "open" and r.name == name then row = r break end
    end
    -- 这一件流拍过几次：只数它自己这条线（上一次挂的时候带着的次数 + 1）。
    -- 以前是数"同名的流拍一共多少条"，卖得多的货（强盗之超强外套）历史流拍十几二十次，新退回来的一件就被当成流拍了二十次，价一路打到几个银
    if fix then                                            -- 更正：之前对账时误记成"已卖出"的，其实是流拍退回来了
        row = nil
        for _, r in ipairs(Ledger.rows or {}) do           -- rows 新的在前：取最近一笔补记的卖出
            if r.status == "sold" and r.fix and r.name == name then row = r break end
        end
        if not row then return false end
        LAdd("UNSOLD", row.item_id or 0, 0, 1, 0, name, note)
    elseif mode == "unknown" then                          -- 去向不明的那一笔，现在确认是流拍退回来了
        row = nil
        for i = #(Ledger.rows or {}), 1, -1 do
            local r = Ledger.rows[i]
            if r.status == "unknown" and r.name == name then row = r break end
        end
        if not row then return false end
        LAdd("FOUND", row.item_id or 0, 0, 1, 0, name, note)
    else
        LAdd("EXPIRED", row and row.item_id or 0, 0, 1, 0, name, note)
    end
    -- 大宗货退回来不走装备这条线：这里的"待上架"是一件一件按装备挂的，拿它挂大宗货会把整批的总价当成一件的价
    -- （2026-11-19：黑铁矿石一件挂 40 金，挂不上、又被当成流拍、再降价再挂，账上刷出一串假的上架和卖出）。
    -- 历史装备自动认领会比系统到期消息先一步把回到背包的那件加进 holdings。
    -- 这时同一件货已有待上架记录，不要再加一条（否则其中一条会在另一条上架后变成永远“不在背包”的幽灵）。
    local already = false
    for _, h in ipairs(ForeverQuantDB.holdings or {}) do
        if h.name == name and not h.vendor then already = true break end
    end
    if row and row.item_id and row.item_id ~= 0 and not already and not (Ledger.bulk and Ledger.bulk[name]) then
        local kn = ForeverQuantTrade.Known(row.item_id, name)
        ForeverQuantTrade.AddHolding(row.item_id, kn and kn.suffix or 0, name, row.cost or 0, row.price or (kn and kn.target) or 0)
        local hs = ForeverQuantDB.holdings
        hs[#hs].relist = math.min((row.re or 0) + ForeverQuantTrade.ExpUnit(row.dur), 5)
        ForeverQuantPricing.Restore(hs[#hs])
        if not Ledger.quiet then
            print(string.format("|cff55ccffFQ|r %s 到期没卖掉，已放回待上架（上次挂 %s）。去邮箱取回后会按同款重新定价再挂。", name, SilverText(row.price or 0)))
        end
    end
    return row ~= nil
end

-- 以背包为准找流拍退回来的货：一件东西不可能既在背包里又挂在拍卖行。
-- 所以背包里某个名字的件数，超过"待上架 + 标成自用"的那几件，就是从拍卖行退回来的：
--   账上还标着在售的 -> 记流拍；账上被对账误记成已卖出的 -> 更正成流拍。两种都放回待上架，按流拍次数打折重挂。
-- 不依赖系统消息（这个客户端流拍时聊天栏不一定有字），也不依赖拍卖时长猜得对不对。
function Ledger.BagNames()
    local out = {}
    local getLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
    local getSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    if not getLink or not getSlots then return out end
    for bag = 0, 4 do
        for slot = 1, (getSlots(bag) or 0) do
            local link = getLink(bag, slot)
            local name = link and string.match(link, "%[(.-)%]")
            if name then out[name] = (out[name] or 0) + 1 end
        end
    end
    return out
end
function Ledger.BagCheck()
    if not (ForeverQuantDB and ForeverQuantDB.ledger) or (InCombatLockdown and InCombatLockdown()) then return 0 end
    local bags = Ledger.BagNames()
    if not next(bags) then return 0 end
    do
        local fixed = ForeverQuantTrade.FixIds()
        if fixed > 0 then print(string.format("|cff55ccffFQ|r %d 条待上架记录的物品编号和包里的货对不上（同名不同编号），已改正，会重新查价上架。", fixed)) end
    end
    Ledger.Build()
    local cover, back, open, unk = {}, {}, {}, {}           -- 名字 -> 已经有着落的件数 / 账上可能退回来的件数 / 其中还标着在售的 / 去向不明的
    for _, h in ipairs(ForeverQuantDB.holdings or {}) do if h.name then cover[h.name] = (cover[h.name] or 0) + 1 end end
    for _, r in ipairs(Ledger.rows or {}) do
        if r.name then
            if r.status == "used" then cover[r.name] = (cover[r.name] or 0) + 1
            elseif r.status == "open" or r.status == "unknown" or (r.status == "sold" and r.fix) then
                back[r.name] = (back[r.name] or 0) + 1
                if r.status == "open" and time() - (r.posted or 0) < 120 then back[r.name] = back[r.name] - 1      -- 刚挂出去的不可能已经退回来
                elseif r.status == "open" then open[r.name] = (open[r.name] or 0) + 1 end
                if r.status == "unknown" then unk[r.name] = (unk[r.name] or 0) + 1 end
            end
        end
    end
    local found = {}
    Ledger.quiet = true
    local hs, bulk = ForeverQuantDB.holdings or {}, Ledger.bulk or {}
    for i = #hs, 1, -1 do if hs[i].name and bulk[hs[i].name] then table.remove(hs, i) end end      -- 以前误放进待上架的大宗货：拿掉
    for name, n in pairs(bags) do
        local extra = bulk[name] and 0 or math.min(n - (cover[name] or 0), back[name] or 0)
        for i = 1, extra do                                 -- 先认去向不明的（挂得最早），再销还标着在售的，最后更正误记成卖出的
            local u, o = unk[name] or 0, open[name] or 0
            local m = "fix"
            if i <= u then m = "unknown" elseif i <= u + o then m = nil end
            if Ledger.Expired(name, "背包里找到", m) then found[#found + 1] = name else break end
        end
    end
    Ledger.quiet = nil
    if #found > 0 then ForeverQuantTrade.FixIds() end        -- 刚认回来的那几件，编号按包里的实物为准
    if #found > 0 then
        print(string.format("|cff55ccffFQ|r 背包里有 %d 件是拍卖行到期退回来的，已放回待上架，会降一点价重挂：%s", #found, table.concat(found, "、", 1, math.min(#found, 8)) .. (#found > 8 and " …" or "")))
        if frame:IsShown() then Refresh() end
    end
    return #found
end
function Ledger.OnSystemMessage(msg)
    if type(msg) ~= "string" then return end
    for i = 1, 4 do
        local name = SOLD_PATS[i] and string.match(msg, SOLD_PATS[i])
        if name then return LAdd("SOLD", 0, 0, 1, 0, PlainName(name)) end
    end
    for i = 1, 4 do
        local name = EXPIRED_PATS[i] and string.match(msg, EXPIRED_PATS[i])
        if name then return Ledger.Expired(PlainName(name)) end
    end
end
pcall(ledgerFrame.RegisterEvent, ledgerFrame, "OWNED_AUCTIONS_UPDATED")
pcall(ledgerFrame.RegisterEvent, ledgerFrame, "BAG_UPDATE_DELAYED")
pcall(ledgerFrame.RegisterEvent, ledgerFrame, "MAIL_INBOX_UPDATE")
pcall(ledgerFrame.RegisterEvent, ledgerFrame, "AUCTION_HOUSE_SHOW")
ledgerFrame:SetScript("OnEvent", function(_, event, msg)
    if event == "CHAT_MSG_SYSTEM" then return Ledger.OnSystemMessage(msg) end
    if event == "AUCTION_HOUSE_SHOW" then
        Pricing.Unvendor()
        Ledger.askOwnedAt = GetTime() + 3; Ledger.bagAt = GetTime() + 4
        -- 每次登录 / 重载后第一次打开拍卖行：自动「鬼子进村」（2026-11-19 玩家要的；/fq autoall off 关掉）。
        -- 只做这一次：之后你自己关掉的开关，不会因为再开拍卖行（比如取信回来）又被打开。
        if not Ledger.autoAllDone and not (ForeverQuantDB and ForeverQuantDB.noAutoAll) then
            C_Timer.After(2, function()
                local M = ForeverQuantModes
                if Ledger.autoAllDone or not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then return end
                Ledger.autoAllDone = true
                if M and M.All and M.AllOn and not M.AllOn() and not M.allFlag then M.All() end
            end)
        end
        return
    end
    if event == "BAG_UPDATE_DELAYED" then Ledger.bagAt = GetTime() + 1.5 return end           -- 等背包停下来再看（取信时一件件进来）
    if event == "MAIL_INBOX_UPDATE" then Ledger.mailAt = Ledger.mailAt or (GetTime() + 0.5) return end
    if event == "OWNED_AUCTIONS_UPDATED" then Ledger.Reconcile() end
end)
-- 撤单
pcall(function()
    hooksecurefunc(C_AuctionHouse, "CancelAuction", function(auctionID)
        for i = 1, (C_AuctionHouse.GetNumOwnedAuctions() or 0) do
            local info = C_AuctionHouse.GetOwnedAuctionInfo(i)
            if info and info.auctionID == auctionID then
                local id, suffix, name = ParseLink(info.itemLink)
                return LAdd("CANCEL", id, suffix, 1, 0, name)
            end
        end
    end)
end)
-- 补记：拿"我的拍卖"对账。账本里还标着在售、但我的拍卖里已经没有（或已标成售出）的，就是卖掉了而当时没记上
-- （比如你不在线时卖的，或者上面那个消息匹配出错的时候）。补记的卖出时间只能写成对账的时间。
-- 自检纠正：某些 SOLD 是旧版 Reconcile 仅因“本次我的拍卖结果里没看到”就推断出来的。
-- 如果拍卖行现在明确说同名货还在卖，就把等量的这些误补记撤回，恢复成 OPEN；只动 补记 的 SOLD，不碰系统售出消息和真实 soldAt。
function Ledger.RepairInferredSold(active)
    if not active or not next(active) then return 0 end
    local open, need = {}, {}
    for _, r in ipairs(Ledger.rows or {}) do
        if r.status == "open" and r.name then open[r.name] = (open[r.name] or 0) + 1 end
    end
    for name, n in pairs(active) do
        local missing = n - (open[name] or 0)
        if missing > 0 then need[name] = missing end
    end
    if not next(need) then return 0 end
    local lg, names, removed = ForeverQuantDB.ledger or {}, {}, 0
    for i = #lg, 1, -1 do
        local ts, kind, id, suffix, qty, total, name, extra = string.match(lg[i], "^(%-?%d+)|([^|]*)|([^|]*)|([^|]*)|([^|]*)|([^|]*)|([^|]*)|(.*)$")
        if kind == "SOLD" and extra == "补记" and name and (need[name] or 0) > 0 then
            table.remove(lg, i)
            need[name] = need[name] - 1
            removed = removed + 1
            names[#names + 1] = name
        end
    end
    if removed > 0 then
        Ledger.builtSig, Ledger.builtSum = nil, nil
        Ledger.Build()
        ForeverQuantDB.soldRepair = { t = time(), n = removed, names = names }
        print(string.format("|cff55ccffFQ|r 自检纠正：撤回 %d 条误补记的卖出（拍卖行仍在售），恢复待售：%s",
            removed, table.concat(names, "、", 1, math.min(#names, 8)) .. (#names > 8 and " …" or "")))
    end
    return removed
end
function Ledger.Reconcile()
    if not (C_AuctionHouse.HasFullOwnedAuctionResults and C_AuctionHouse.HasFullOwnedAuctionResults()) then return end
    local active, left, pend, soldAt = {}, {}, {}, {}
    local snapActive, snapSold = {}, {}
    for i = 1, (C_AuctionHouse.GetNumOwnedAuctions() or 0) do
        local info = C_AuctionHouse.GetOwnedAuctionInfo(i)
        if info and info.itemLink and (info.status or 0) == 0 then           -- 0 = 还在卖；1 = 已售出、钱在路上
            local _, _, name = ParseLink(info.itemLink)
            active[name] = (active[name] or 0) + 1
            left[name] = math.max(left[name] or 0, info.timeLeftSeconds or 0)
            snapActive[#snapActive + 1] = name
        elseif info and info.status == 1 then
            -- 已售出、钱还押在拍卖行：这是拍卖行自己报的，拿它当"没到账的钱"的准数（金额和还要等多久都有）
            local _, _, name = ParseLink(info.itemLink or "")
            snapSold[#snapSold + 1] = name
            local amount = info.buyoutAmount or info.bidAmount or 0
            local wait = info.timeLeftSeconds or Ledger.HOLD
            pend[#pend + 1] = { name = name, got = math.floor(amount * (1 - AH_CUT)), due = time() + wait }
            if name then
                soldAt[name] = soldAt[name] or {}
                table.insert(soldAt[name], time() - math.max(0, Ledger.HOLD - wait))      -- 真正卖出的时刻
            end
        end
    end
    ForeverQuantDB.ownedSnapshot = { t = time(), total = C_AuctionHouse.GetNumOwnedAuctions() or 0,
        active = snapActive, sold = snapSold }
    local activeAll = {}
    for _, name in ipairs(snapActive) do activeAll[name] = (activeAll[name] or 0) + 1 end
    Ledger.pend = { at = time(), list = pend }
    Ledger.Build()
    local newest = {}                                                        -- 每个名字最近挂的那一笔：它的剩余时间最长，拿来学时长
    for i = #(Ledger.rows or {}), 1, -1 do
        local r = Ledger.rows[i]
        if r.status == "open" and r.name then newest[r.name] = r end
    end
    for name, r in pairs(newest) do if (left[name] or 0) > 0 then Ledger.LearnDur(r.durIdx, r.posted, left[name]) end end
    Ledger.Build()                                                           -- 时长可能刚学到，重配一遍
    local n, unknown = 0, {}
    for i = #(Ledger.rows or {}), 1, -1 do                                   -- rows 是新的在前，倒着走 = 先挂的先算
        local r = Ledger.rows[i]
        -- 大宗货不在这里对账："我的拍卖"里按名字认不出它，一挂出去就会被当成"没到期就不见了 = 卖掉了"，
        -- 2026-11-19 以前就这样凭空补记了 700 多金的卖出（黑铁矿石一件 37 金卖了 8 件之类）。它的去向由大宗模块按背包件数结算。
        if r.status == "open" and r.name and not (Ledger.bulk and Ledger.bulk[r.name]) then
            if (active[r.name] or 0) > 0 then
                active[r.name] = active[r.name] - 1
            elseif soldAt[r.name] and #soldAt[r.name] > 0 then               -- 拍卖行明说它卖了（钱还押着）：准
                Ledger.stamp = table.remove(soldAt[r.name], 1)
                if Ledger.stamp < (r.posted or 0) then Ledger.stamp = nil end
                LAdd("SOLD", 0, 0, 1, 0, r.name, "拍卖行")
                Ledger.stamp = nil
                n = n + 1
            elseif time() - (r.posted or 0) >= (r.dur or 24) * 3600 - 300 then
                -- 挂满了时长才发现不见了，拍卖行也没报它卖出：可能中途卖了、钱早寄走了，也可能到期流拍了。分不清，先记去向不明
                unknown[#unknown + 1] = r.name
            -- 2026-12-20：单次“我的拍卖”结果里没看到不能推出已售。客户端结果可能不完整/被刷新替换，
            -- 原逻辑会批量把仍在挂的蓝武误记成 SOLD…补记。现在只认真正的售出消息、soldAt 或到账信，
            -- 不再凭缺席补记；未到期又暂时看不到的，记录留在 open，等下一次完整名单核对。
            end
        end
    end
    for _, name in ipairs(unknown) do LAdd("UNKNOWN", 0, 0, 1, 0, name, "") end
    if n > 0 or #unknown > 0 then
        print(string.format("|cff55ccffFQ|r 买卖记录对账：补记卖出 %d 笔%s。", n,
            #unknown > 0 and string.format("；另有 %d 件到期后不见了，分不清是卖了还是流拍，记成去向不明，取信后会自动判明", #unknown) or ""))
    end
    Ledger.RepairInferredSold(activeAll)
    Ledger.FixHistory()
    Ledger.bagAt = GetTime() + 0.5
end

-- 拍卖时长的三档各是几小时：不同版本的客户端不一样（12/24/48 或 2/8/24），所以从"我的拍卖"里的剩余时间学，学到之前按 12/24/48 算
function Ledger.DurHours(idx)
    local learned = ForeverQuantDB and ForeverQuantDB.durHours
    return (learned and learned[idx]) or ({ 2, 8, 24 })[idx] or 8
end
function Ledger.LearnDur(idx, posted, left)
    if not idx or not posted or not left or left <= 0 then return end
    local h, best = (time() - posted + left) / 3600, nil
    for _, c in ipairs({ 2, 8, 12, 24, 48 }) do if math.abs(h - c) <= c * 0.1 + 0.2 and (not best or math.abs(h - c) < math.abs(h - best)) then best = c end end
    if best then
        ForeverQuantDB.durHours = ForeverQuantDB.durHours or {}
        ForeverQuantDB.durHours[idx] = best
    end
end

-- 一次性更正老账：早先的版本把"挂满时长后不见了"的一律推断成卖出，流拍的也算进去了，卖出和净赚都虚高。
-- 学到真实的拍卖时长之后，把这些推断卖出里"拖到到期以后才记上"的改成去向不明（之后由信件 / 背包 / 重新上架判明）。
-- 货只有三个去处：在手里（背包 / 待上架）、挂在拍卖行、卖掉了。所以对每一种货（按名字）：
--     卖掉的件数 = 买进的件数 - 现在挂着的 - 自己留用的 - 手里的
-- 手里没有这种货的时候，拿这条等式去核「去向不明」的那几笔：等式说卖了几件，就有几笔算卖出（取最近的几笔），
-- 其余的是流拍后又重新挂上了（那一次上架没卖成）。等式说账上卖多了，就把推断出来的卖出改回流拍。
-- 这是推出来的，所以留着记号：以后货要是在背包或信箱里冒出来，还会再更正。
-- 不是买来的货（自己打的、做的）没有"买进几件"可对，去向不明的只能按卖出算。
function Ledger.SettleUnknown(why, only)
    Ledger.Build()
    local inBag = Ledger.BagNames()
    local hold, bought, cnt = {}, {}, {}
    for _, h in ipairs(ForeverQuantDB.holdings or {}) do if h.name then hold[h.name] = (hold[h.name] or 0) + 1 end end
    for _, line in ipairs(ForeverQuantDB.ledger or {}) do
        local kind, qty, name = string.match(line, "^%d+|(%u+)|%d+|%-?%d+|(%d+)|%d+|([^|]*)")
        if kind == "BUY" then bought[name] = (bought[name] or 0) + (tonumber(qty) or 1) end
    end
    for i = #(Ledger.rows or {}), 1, -1 do                 -- 旧的在前
        local r = Ledger.rows[i]
        if r.name then
            cnt[r.name] = cnt[r.name] or { open = 0, sold = 0, used = 0, unknown = {}, fix = 0 }
            local c = cnt[r.name]
            if r.status == "used" then c.used = c.used + 1
            elseif r.price and r.status == "open" then c.open = c.open + (r.qty or 1)
            elseif r.price and r.status == "sold" then c.sold = c.sold + (r.qty or 1); if r.fix then c.fix = c.fix + 1 end
            elseif r.status == "unknown" then c.unknown[#c.unknown + 1] = r end
        end
    end
    local nSold, nBack, nUndo = 0, 0, 0
    for name, c in pairs(cnt) do
        if (#c.unknown > 0 or c.fix > 0) and (not only or only[name]) and (inBag[name] or 0) == 0 and (hold[name] or 0) == 0 then
            local u, sell = #c.unknown, #c.unknown
            if bought[name] then
                local need = bought[name] - c.open - c.used - c.sold      -- 等式说还应该有几笔卖出
                sell = math.max(0, math.min(u, need))
                for _ = 1, math.min(c.fix, math.max(0, -need)) do          -- 账上卖多了：把推断的卖出改回流拍
                    LAdd("UNSOLD", 0, 0, 1, 0, name, "按件数核对")
                    nUndo = nUndo + 1
                end
            end
            for idx = 1, u - sell do                                       -- 较早的几笔：流拍后重挂了
                LAdd("FOUND", c.unknown[idx].item_id or 0, 0, 1, 0, name, "按件数核对")
                nBack = nBack + 1
            end
            for idx = u - sell + 1, u do                                   -- 最近的几笔：卖掉了
                Ledger.stamp = c.unknown[idx].ended
                LAdd("PAID", 0, 0, 1, 0, name, "按件数核对")
                Ledger.stamp = nil
                nSold = nSold + 1
            end
        end
    end
    if nSold + nBack + nUndo > 0 then
        print(string.format("|cff55ccffFQ|r %s：按「买进 - 挂着 = 卖掉」逐种核对，%d 笔去向不明的算卖出，%d 笔是流拍后重挂的%s。", why or "对账", nSold, nBack,
            nUndo > 0 and string.format("；另有 %d 笔以前推断的卖出其实没卖，改回流拍", nUndo) or ""))
        if frame:IsShown() then Refresh() end
    end
    return nSold + nBack + nUndo
end
function Ledger.FixHistory()
    if ForeverQuantDB and ForeverQuantDB.fixedUnknown and not ForeverQuantDB.settledOld then
        ForeverQuantDB.settledOld = true
        Ledger.SettleUnknown("老账")                       -- 之前那次更正留下的去向不明，一次性结掉
    end
    if not ForeverQuantDB or ForeverQuantDB.fixedUnknown or not ForeverQuantDB.durHours then return 0 end
    Ledger.Build()
    local names = {}
    for _, r in ipairs(Ledger.rows or {}) do
        if r.status == "sold" and r.fix and r.name and (r.took or 0) >= (r.dur or 24) * 3600 - 300 then names[#names + 1] = r.name end
    end
    for _, name in ipairs(names) do LAdd("UNKNOWN", 0, 0, 1, 0, name, "fix") end
    ForeverQuantDB.fixedUnknown, ForeverQuantDB.settledOld = true, true
    Ledger.SettleUnknown("老账")
    if #names > 0 then
        print(string.format("|cff55ccffFQ|r 更正老账：有 %d 笔以前记成「已卖出」的，其实是挂满 %d 小时后才不见的，分不清卖没卖，改成去向不明。经营总览里的卖出和净赚会相应减少。",
            #names, Ledger.DurHours(2)))
    end
    return #names
end

-- 信件给准信：拍卖成功的信带一张发票（卖了什么、卖了多少钱）；流拍的信是拍卖行寄回来的物品、没有发票。
-- 只用来判明「去向不明」的那些，别的不动。同一封信只认一次（按物品、金额、到期时间记）。
function Ledger.MailScan()
    if not (GetInboxNumItems and GetInboxHeaderInfo and ForeverQuantDB and ForeverQuantDB.ledger) then return 0, 0 end
    Ledger.Build()
    local unk = {}
    for _, r in ipairs(Ledger.rows or {}) do if r.status == "unknown" and r.name then unk[r.name] = (unk[r.name] or 0) + 1 end end
    if not next(unk) then return 0, 0 end
    ForeverQuantDB.mailSeen = ForeverQuantDB.mailSeen or {}
    local seen, paid, back = ForeverQuantDB.mailSeen, 0, 0
    local function fresh(kind, name, amount, daysLeft)
        local b = math.floor((time() + (daysLeft or 0) * 86400) / 900)
        for d = -1, 1 do if seen[kind .. "|" .. name .. "|" .. amount .. "|" .. (b + d)] then return false end end
        seen[kind .. "|" .. name .. "|" .. amount .. "|" .. b] = time()
        return true
    end
    Ledger.quiet = true
    for i = 1, (GetInboxNumItems() or 0) do
        local _, _, sender, _, _, _, daysLeft, itemCount = GetInboxHeaderInfo(i)
        local invoiceType, itemName, _, bid, buyout = nil, nil, nil, nil, nil
        if GetInboxInvoiceInfo then invoiceType, itemName, _, bid, buyout = GetInboxInvoiceInfo(i) end
        if invoiceType == "seller" and itemName and (unk[itemName] or 0) > 0 then
            if fresh("S", itemName, buyout or bid or 0, daysLeft) then
                local sent = time() + (daysLeft or 30) * 86400 - 30 * 86400      -- 拍卖行的信留 30 天：倒推寄出的时刻，再减去押的一小时
                Ledger.stamp = math.min(time(), sent - Ledger.HOLD)
                LAdd("PAID", 0, 0, 1, buyout or bid or 0, itemName, "信件")
                Ledger.stamp = nil
                unk[itemName], paid = unk[itemName] - 1, paid + 1
            end
        elseif not invoiceType and (itemCount or 0) > 0 and GetInboxItem and type(sender) == "string"
            and (string.find(sender, "拍卖", 1, true) or string.find(sender, "Auction", 1, true)) then
            local name = GetInboxItem(i, 1)
            if name and (unk[name] or 0) > 0 and fresh("E", name, 0, daysLeft) then
                if Ledger.Expired(name, "信件", "unknown") then unk[name], back = unk[name] - 1, back + 1 end
            end
        end
    end
    Ledger.quiet = nil
    if paid + back > 0 then
        print(string.format("|cff55ccffFQ|r 信箱里判明了去向不明的货：%d 件其实卖掉了，%d 件是流拍退回（取出来后会重新挂）。", paid, back))
        if frame:IsShown() then Refresh() end
    end
    -- 信箱里的信全都看得到（没有排在后面没显示的），而剩下这些去向不明的既没有退货信、也不在背包：只能是卖掉了
    local shown, total = GetInboxNumItems()
    if (total or shown or 0) <= (shown or 0) then
        local left = {}
        for name, n in pairs(unk) do if n > 0 then left[name] = true end end
        if next(left) then paid = paid + Ledger.SettleUnknown("信箱里没有退货", left) end
    end
    return paid, back
end

-- 把流水配成一笔笔交易：同名物品先挂的先卖；买入价取这件物品（同 ID 同后缀）最近一次还没用掉的买入
function Ledger.Build()
    -- 账本只会往后加行。行数、最后一行、各档拍卖时长都没变的话，结果和上次一样：直接用上次的（最多用 30 秒，页面上"最近一天"的范围要跟着时间走）。
    -- 2026-11-20 量过：账本五千多行时从头算一遍要 130-160 毫秒，一分钟十来次，游戏一顿一顿的就是它。
    local lg0 = (ForeverQuantDB and ForeverQuantDB.ledger) or {}
    local sig = tostring(lg0) .. "|" .. #lg0 .. "|" .. tostring(lg0[#lg0]) .. "|" .. Ledger.DurHours(1) .. "|" .. Ledger.DurHours(2) .. "|" .. Ledger.DurHours(3)
    if Ledger.builtSig == sig and Ledger.builtSum and GetTime() - (Ledger.builtAt or 0) < 30 then return Ledger.builtSum end
    Ledger.builtSig, Ledger.builtAt = sig, GetTime()
    -- 接着上次算（2026-11-20）：账本只往后加行，所以"逐行过一遍"的中间结果（买入批次、上架记录）留着，新来几行就只过这几行，
    -- 不再每次从第一行重来。老记录不用搬走，结果和从头算一模一样（测试里拿真实账本逐段对过）。
    -- 账本换了一张表、开头或上次算到的那一行对不上、拍卖时长变了：才从头来。
    local dsig = tostring(lg0) .. "|" .. Ledger.DurHours(1) .. "|" .. Ledger.DurHours(2) .. "|" .. Ledger.DurHours(3)
    local F = Ledger.fold
    if not F or F.dsig ~= dsig or F.n > #lg0 or F.first ~= lg0[1] or (F.n > 0 and F.last ~= lg0[F.n]) then
        F = { dsig = dsig, n = 0, first = lg0[1], lots = {}, posts = {}, out = {}, usedRows = {}, ghostUsed = 0, undo = {} }
        Ledger.fold = F
    end
    -- 上一次收尾时做的"补配"先撤回去：它是按"账尾现在的样子"临时配的，新行进来以后要重新配
    for i = #F.undo, 1, -1 do
        local u = F.undo[i]
        u.r.cost, u.r.net, u.lot.left = nil, u.net, u.lot.left + u.qty
    end
    F.undo = {}
    local lots, posts, out, usedRows = F.lots, F.posts, F.out, F.usedRows
    local sum = { sold = 0, net = 0, noCost = 0, open = 0, expired = 0, tookSum = 0, hours = {} }
    for i = F.n + 1, #lg0 do
        local line = lg0[i]
        local t, kind, id, suffix, qty, total, name, extra = string.match(line, "^(%d+)|(%u+)|(%d+)|(%-?%d+)|(%d+)|(%d+)|([^|]*)|?(.*)$")
        t, id, suffix, qty, total = tonumber(t), tonumber(id), tonumber(suffix), tonumber(qty), tonumber(total)
        -- 大宗货的账只认两样：买入（真花了钱）和按大宗方式的上架。老账里另有两种假记录，这里跳过：
        --   · 被当成单件装备去挂的那些（POST 不带 commodity，价是整批的总价）；
        --   · 对账时凭空补记的卖出（见 Ledger.Reconcile 里的说明）。大宗卖了多少钱没有逐笔记录，不计入卖货收回。
        if kind == "POST" and extra == "commodity" then Ledger.bulk = Ledger.bulk or {}; Ledger.bulk[name] = true end
        local isBulk = Ledger.bulk and Ledger.bulk[name]
        if isBulk and ((kind == "POST" and extra ~= "commodity") or kind == "UNSOLD" or kind == "FOUND" or kind == "UNKNOWN" or kind == "PAID") then kind = "SKIP" end
        if isBulk and kind == "SOLD" and extra == "补记" then kind = "BULKEND" end
        if kind == "BULKEND" or (isBulk and kind == "EXPIRED") then          -- 这一批下架了（卖了多少不知道）：不算卖出也不算流拍
            for _, r in ipairs(posts[name] or {}) do if r.status == "open" then r.status, r.ended = "bulk", t break end end
        elseif kind == "BUY" then
            local key = id .. ":" .. suffix
            lots[key] = lots[key] or {}
            table.insert(lots[key], { t = t, unit = total / math.max(1, qty), left = qty, name = name, ab = (extra == "ab") or nil })
        elseif kind == "POST" then
            local cost, abLot
            local ls = lots[id .. ":" .. suffix]
            if ls then
                for pass = 1, 2 do                          -- 同一个物品 ID 下有不同后缀的货：先配同名的批次，配不到再配别的
                  for _, lot in ipairs(ls) do
                    if lot.left > 0 and (pass == 2 or lot.name == name) then
                        local take = math.min(lot.left, qty)
                        lot.left = lot.left - take
                        cost = (cost or 0) + lot.unit * take
                        abLot = abLot or lot.ab
                        if take >= qty then break end
                    end
                  end
                  if cost then break end
                end
            end
            if not cost and usedRows[name] then
                -- 标成"自用"的那件其实后来挂出去了（自用的东西不会出现在拍卖行）：那条自用作废，成本接到这一笔
                for i = #usedRows[name], 1, -1 do
                    local ur = usedRows[name][i]
                    if ur.status == "used" then cost, ur.status = ur.cost, "restocked" break end
                end
            end
            if not cost and posts[name] then
                -- 没有买入批次可配，而同名的上一笔是"推断卖出"或"去向不明"、当初又确实是买来的：
                -- 那就是同一件东西流拍后又挂了一次（卖掉的东西不可能再挂）。把上一笔改成流拍，成本接过来。
                for i = #posts[name], 1, -1 do
                    local pr = posts[name][i]
                    if pr.cost and ((pr.status == "sold" and pr.fix) or pr.status == "unknown") then
                        cost = pr.cost
                        pr.status, pr.ended, pr.sold, pr.took, pr.net, pr.fix, pr.inferred = "expired", t, nil, nil, nil, nil, true
                        break
                    end
                end
            end
            local row = { name = name, item_id = id, suffix_id = suffix, qty = qty, price = total, cost = cost, posted = t, status = "open", ab = abLot,
                          durIdx = tonumber(string.match(extra or "", "dur=(%d+)")) or 2,
                          dep = tonumber(string.match(extra or "", "dep=(%d+)")) or 0,
                          re = tonumber(string.match(extra or "", "re=([%d%.]+)")) or 0,
                          dur = Ledger.DurHours(tonumber(string.match(extra or "", "dur=(%d+)")) or 2) }      -- 挂了多少小时到期
            posts[name] = posts[name] or {}
            table.insert(posts[name], row)
            out[#out + 1] = row
        elseif kind == "RESTOCK" then              -- 之前标成自用的，又拿出来卖：成本放回去（不算新花的钱）
            lots[id .. ":" .. suffix] = lots[id .. ":" .. suffix] or {}
            table.insert(lots[id .. ":" .. suffix], { t = t, unit = total, left = 1, name = name })
            for _, r in ipairs(out) do
                if r.status == "used" and r.name == name then r.status = "restocked" break end
            end
        elseif kind == "VENDOR" then               -- 卖给商人了：销掉买入批次，按商人收的钱算
            local cost
            for _, ls in pairs(lots) do
                for _, lot in ipairs(ls) do
                    if not cost and lot.left > 0 and lot.name == name then lot.left = lot.left - 1; cost = lot.unit end
                end
            end
            out[#out + 1] = { name = name, item_id = id, qty = 1, price = total, cost = cost, posted = t, sold = t, status = "vendor",
                              net = cost and (total - cost) or nil }
        elseif kind == "USED" then                 -- 不卖了：把对应的买入批次销掉，不再算压货
            local cost
            for _, ls in pairs(lots) do
                for _, lot in ipairs(ls) do
                    if not cost and lot.left > 0 and lot.name == name then
                        lot.left = lot.left - 1
                        cost = lot.unit
                    end
                end
            end
            -- 账上这件货没有"买了还没挂"的批次可销：说明它早就挂出去了，这条"自用"是清掉一条多记的待上架时误记的。不算数
            if cost then
                local ur = { name = name, item_id = id, qty = 1, cost = cost, posted = t, status = "used" }
                out[#out + 1] = ur
                usedRows[name] = usedRows[name] or {}
                table.insert(usedRows[name], ur)
            else
                F.ghostUsed = F.ghostUsed + 1
            end
        elseif kind == "UNKNOWN" or kind == "FOUND" or kind == "PAID" then
            -- 去向不明：挂满时长后不见了，拍卖行也没报它卖出——可能早卖了钱已寄出，也可能流拍退在邮箱里。不算卖出也不算流拍，
            -- 等信件或背包给出准信：FOUND = 是流拍（货回来了）；PAID = 是卖出（收到了货款信）。
            local q, row = posts[name], nil
            if kind == "UNKNOWN" and extra == "fix" then                    -- 把以前推断成卖出的改回去向不明：取拖得最久的那笔
                for _, r in ipairs(q or {}) do
                    if r.status == "sold" and r.fix and (not row or (r.took or 0) > (row.took or 0)) then row = r end
                end
            elseif kind == "UNKNOWN" then
                for _, r in ipairs(q or {}) do if r.status == "open" then row = r break end end
            else
                for _, r in ipairs(q or {}) do if r.status == "unknown" then row = r break end end
            end
            if row then
                if kind == "UNKNOWN" then
                    row.status, row.ended, row.sold, row.took, row.net, row.fix = "unknown", t, nil, nil, nil, nil
                elseif kind == "PAID" then
                    row.status, row.sold, row.took, row.ended = "sold", t, math.max(0, t - row.posted), nil
                    row.fix = (extra ~= "信件") or nil              -- 排除法推出来的卖出：以后货要是又冒出来，还能改回流拍
                    if row.price and row.cost then row.net = math.floor(row.price * (1 - AH_CUT)) - row.cost end
                else
                    row.status, row.ended = "expired", t
                    if row.cost and row.item_id and row.item_id ~= 0 then
                        local key = row.item_id .. ":" .. (row.suffix_id or 0)
                        lots[key] = lots[key] or {}
                        table.insert(lots[key], 1, { t = row.posted, unit = row.cost / math.max(1, row.qty or 1), left = row.qty or 1, name = row.name })
                    end
                end
            end
        elseif kind == "UNSOLD" then               -- 更正：最近一笔补记的"已卖出"其实是流拍
            local q, row = posts[name], nil
            for i = #(q or {}), 1, -1 do if q[i].status == "sold" and q[i].fix then row = q[i] break end end
            if row then
                row.status, row.ended, row.sold, row.took, row.net, row.fix = "expired", t, nil, nil, nil, nil
                if row.cost and row.item_id and row.item_id ~= 0 then
                    local key = row.item_id .. ":" .. (row.suffix_id or 0)
                    lots[key] = lots[key] or {}
                    table.insert(lots[key], 1, { t = row.posted, unit = row.cost / math.max(1, row.qty or 1), left = row.qty or 1, name = row.name })
                end
            end
        elseif kind == "SOLD" or kind == "EXPIRED" or kind == "CANCEL" then
            local q = posts[name]
            local row
            if q then
                for _, r in ipairs(q) do if r.status == "open" then row = r break end end
            end
            if not row then            -- 没有对应的上架记录（装插件之前挂的）
                row = { name = name, item_id = 0, posted = t }
                out[#out + 1] = row
            end
            if kind == "SOLD" then
                row.status, row.sold, row.took = "sold", t, t - row.posted
                row.fix = (extra == "补记") or nil                 -- 不是亲眼看到卖出消息，是对账时推断的
                if row.price and row.cost then row.net = math.floor(row.price * (1 - AH_CUT)) - row.cost end
            else
                row.status, row.ended = kind == "EXPIRED" and "expired" or "cancelled", t
                if row.cost and row.item_id and row.item_id ~= 0 then        -- 货退回来了，还在你手里：成本放回去，重新上架时接着用
                    local key = row.item_id .. ":" .. (row.suffix_id or 0)
                    lots[key] = lots[key] or {}
                    table.insert(lots[key], 1, { t = row.posted, unit = row.cost / math.max(1, row.qty or 1), left = row.qty or 1, name = row.name })
                end
            end
        end
    end
    F.n, F.last = #lg0, lg0[#lg0]
    if F.ghostUsed > 0 then sum.ghostUsed = F.ghostUsed end
    -- 以下是收尾：不动上面留着的中间结果（补配记进 F.undo，下次先撤回；"买了没挂"的行加在另一张表里）
    -- 补配：有的上架当时没配到买入成本（那一刻成本还挂在别的记录上，后来才更正回来）。
    -- 账尾还剩着同名的买入批次，就补给它，免得一边"缺买入价"、一边凭空多出一件"买了没挂"。
    for _, ls in pairs(lots) do
        for _, lot in ipairs(ls) do
            if lot.left > 0 and posts[lot.name] then
                for _, r in ipairs(posts[lot.name]) do
                    if lot.left > 0 and not r.cost and (r.qty or 1) <= lot.left
                        and (r.status == "open" or r.status == "sold" or r.status == "unknown") then
                        F.undo[#F.undo + 1] = { r = r, lot = lot, qty = r.qty or 1, net = r.net }
                        r.cost = lot.unit * (r.qty or 1)
                        lot.left = lot.left - (r.qty or 1)
                        if r.status == "sold" and r.price then r.net = math.floor(r.price * (1 - AH_CUT)) - r.cost end
                    end
                end
            end
        end
    end
    local kept = out
    out = {}
    for i = 1, #kept do out[i] = kept[i] end
    for key, ls in pairs(lots) do          -- 买了还没挂的
        for _, lot in ipairs(ls) do
            if lot.left > 0 then
                local id, suffix = string.match(key, "^(%d+):(%-?%d+)$")
                out[#out + 1] = { name = lot.name, item_id = tonumber(id), suffix_id = tonumber(suffix), qty = lot.left,
                                  cost = lot.unit * lot.left, posted = lot.t, status = "held", ab = lot.ab }
            end
        end
    end
    for _, r in ipairs(out) do
        if r.status == "sold" then
            sum.sold = sum.sold + 1
            if r.net then sum.net = sum.net + r.net else sum.noCost = sum.noCost + 1 end
            sum.tookSum = sum.tookSum + (r.took or 0)
            local h = tonumber(date("%H", r.sold))
            sum.hours[h] = (sum.hours[h] or 0) + 1
        elseif r.status == "open" then sum.open = sum.open + 1
        elseif r.status == "unknown" then sum.unknown = (sum.unknown or 0) + 1
        elseif r.status == "expired" then sum.expired = sum.expired + 1 end
    end
    sum.avgTook = sum.sold > 0 and sum.tookSum / sum.sold or nil
    for h, n in pairs(sum.hours) do
        if not sum.bestHourN or n > sum.bestHourN then sum.bestHour, sum.bestHourN = h, n end
    end
    local top = { held = 1, used = 2 }                     -- 手里没挂的、标成自用的排最前面：这两种是要你拿主意的
    -- 排序键先算成一个数再比（量过：八千行按原来那个比较函数排，占整个重算的三分之一）
    for _, r in ipairs(out) do r.sk = (9 - (top[r.status] or 9)) * 1e11 + (r.sold or r.posted or 0) end
    table.sort(out, function(a, b) return a.sk > b.sk end)
    ledgerRows = Ledger.View(out)
    Ledger.rows = out
    Ledger.builtSum = sum
    return sum
end

-- 页面上只显示还要管的（没挂的、自用的、在售的、去向不明的）和最近一天了结的（最多 40 笔）；统计和计算仍用全部记录
Ledger.SHOW = { hours = 24, max = 40, keep = { held = true, used = true, open = true, unknown = true } }
function Ledger.View(rows)
    local out, n, since = {}, 0, time() - Ledger.SHOW.hours * 3600
    for _, r in ipairs(rows) do
        if Ledger.SHOW.keep[r.status] then
            out[#out + 1] = r
        elseif n < Ledger.SHOW.max and (r.sold or r.ended or r.posted or 0) >= since then
            out[#out + 1] = r; n = n + 1
        end
    end
    return out
end

-- 经营总览：把账本看成一个小商户的账。存货按买入成本算（不按挂牌价，没卖出去的不算赚到）。
--   资产 = 现金 + 压在货上的钱 + 垫着的押金
--   现金流 = 卖货收回 - 买货花掉 - 流拍/撤单赔掉的押金
-- 只统计账本里记到的买卖：装插件之前的货、钓来的鱼、分解出来的材料都不在里面。
Ledger.HOLD = 3600        -- 卖出后拍卖行扣押货款的时间（秒）
function Ledger.Stats()
    Ledger.Build()
    local rows = Ledger.rows or {}
    local dayStart = time() - (tonumber(date("%H")) * 3600 + tonumber(date("%M")) * 60 + tonumber(date("%S")))
    local S = { cash = GetMoney(), listedN = 0, listedCost = 0, listedAsk = 0, listedNoCost = 0, heldN = 0, heldCost = 0, depHeld = 0,
                transit = 0, transitN = 0, transitNext = nil, unkN = 0, unkAsk = 0, unkCost = 0,
                used = { 0, 0 }, usedN = { 0, 0 }, vendorN = { 0, 0 }, buy = { 0, 0 }, back = { 0, 0 }, depLost = { 0, 0 }, profit = { 0, 0 }, sold = { 0, 0 }, failed = { 0, 0 }, tookSum = 0 }
    local function add(t, when, v) t[2] = t[2] + v; if when and when >= dayStart then t[1] = t[1] + v end end
    -- 没到账的钱：这次上线打开过拍卖行的话，用拍卖行"我的拍卖"里报的已售出条目（准）；没打开过只能按账本估
    -- 货值的底线：卖不掉时拿去卖商店能收回多少。买入成本是已经花出去的钱，不代表货还值那么多
    S.floor, S.floorUnknown = 0, 0
    local function floorOf(r)
        local v = r.item_id and r.item_id ~= 0 and select(11, ItemInfo(r.item_id))
        if v then S.floor = S.floor + v * (r.qty or 1) else S.floorUnknown = S.floorUnknown + (r.qty or 1) end
    end
    local inHand = Ledger.BagNames()                                -- 手里实际有的：背包里的 + 待上架名单上的（刚买还在邮箱的也在名单上）
    for _, h in ipairs(ForeverQuantDB.holdings or {}) do if h.name then inHand[h.name] = (inHand[h.name] or 0) + 1 end end
    S.goneN, S.goneCost = 0, 0
    local exact = Ledger.pend
    S.transitExact, S.transitAt = exact ~= nil, exact and exact.at
    for _, p in ipairs(exact and exact.list or {}) do
        if p.due > time() then
            S.transit, S.transitN = S.transit + p.got, S.transitN + 1
            if not S.transitNext or p.due < S.transitNext then S.transitNext = p.due end
        end
    end
    for _, line in ipairs((ForeverQuantDB and ForeverQuantDB.ledger) or {}) do          -- 买货的钱按流水算，最准
        local t, kind, total = string.match(line, "^(%d+)|(%u+)|%d+|%-?%d+|%d+|(%d+)|")
        if kind == "BUY" then add(S.buy, tonumber(t), tonumber(total)) end
    end
    for _, r in ipairs(rows) do
        if r.status == "open" then
            S.listedN = S.listedN + 1
            S.listedAsk = S.listedAsk + (r.price or 0)
            S.depHeld = S.depHeld + (r.dep or 0)
            if r.cost then S.listedCost = S.listedCost + r.cost else S.listedNoCost = S.listedNoCost + 1 end
            floorOf(r)
        elseif r.status == "bulk" then
            S.bulkN, S.bulkAsk = (S.bulkN or 0) + 1, (S.bulkAsk or 0) + (r.price or 0)
        elseif r.status == "unknown" then
            S.unkN, S.unkAsk, S.unkCost = S.unkN + 1, S.unkAsk + (r.price or 0), S.unkCost + (r.cost or 0)
        elseif r.status == "held" then
            -- 账上"买了没挂"，但背包里没有、也不在待上架里：货已经不在你手里了，只是怎么出去的没记到（分解、卖店、送人……）。单列，不算压货
            local q = r.qty or 1
            local have = math.min(q, (inHand[r.name or ""] or 0))
            inHand[r.name or ""] = (inHand[r.name or ""] or 0) - have
            if have < q then
                S.goneN, S.goneCost = S.goneN + (q - have), S.goneCost + math.floor((r.cost or 0) * (q - have) / q)
            end
            if have > 0 then
                S.heldN = S.heldN + have
                S.heldCost = S.heldCost + math.floor((r.cost or 0) * have / q)
                floorOf(r)
            end
        elseif r.status == "sold" then
            local got = math.floor((r.price or 0) * (1 - AH_CUT))
            local due = (r.sold or 0) + Ledger.HOLD                 -- 卖出后拍卖行押一小时，钱才寄到邮箱
            if exact then
                add(S.back, math.min(due, time()), got)             -- 没到账的另按拍卖行报的算（见下）；这里只管现金流
            elseif due > time() then
                S.transit, S.transitN = S.transit + got, S.transitN + 1
                if not S.transitNext or due < S.transitNext then S.transitNext = due end
            else
                add(S.back, due, got)                               -- 到账了才算收回
            end
            add(S.sold, r.sold, 1)
            if r.net then add(S.profit, r.sold, r.net) end
            S.tookSum = S.tookSum + (r.took or 0)
        elseif r.status == "vendor" then            -- 卖店的钱当场到手
            add(S.back, r.sold, r.price or 0)
            add(S.vendorN, r.sold, 1)
            if r.net then add(S.profit, r.sold, r.net) end
        elseif r.status == "used" then
            add(S.used, r.posted, r.cost or 0)
            add(S.usedN, r.posted, 1)
        elseif r.status == "expired" or r.status == "cancelled" then
            add(S.depLost, r.ended, r.dep or 0)
            add(S.failed, r.ended, 1)
        end
    end
    S.cost = S.listedCost + S.heldCost                              -- 买这些货花掉的钱
    S.stock = S.floor                                               -- 货值按底线（商店收购价）算
    S.assets = S.cash + S.stock + S.depHeld + S.transit
    S.ifSold = S.cash + math.floor(S.listedAsk * (1 - AH_CUT)) + S.depHeld + S.transit      -- 没挂出去的货没有挂牌价，不计
    S.flow = { S.back[1] - S.buy[1] - S.depLost[1], S.back[2] - S.buy[2] - S.depLost[2] }
    S.gave, S.bulkBuy = 0, 0                                        -- 你转给别人的现金（/fq gave 记的）；大宗货一共买了多少
    for _, x in ipairs(ForeverQuantDB.gave or {}) do S.gave = S.gave + (x.c or 0) end
    for _, line in ipairs((ForeverQuantDB and ForeverQuantDB.ledger) or {}) do
        local kind, total, name = string.match(line, "^%d+|(%u+)|%d+|%-?%d+|%d+|(%d+)|([^|]*)")
        if kind == "BUY" and Ledger.bulk and Ledger.bulk[name] then S.bulkBuy = S.bulkBuy + tonumber(total) end
    end
    -- 倒卖这门生意真正的成绩：卖出的净赚，减掉赔掉的押金。自用的货不算亏也不算赚，单列出来
    S.result = { S.profit[1] - S.depLost[1], S.profit[2] - S.depLost[2] }
    return S
end
local function Signed(c) return (c < 0 and "|cffff6060-" or "|cff40ff40+") .. SilverText(math.abs(c)) .. "|r" end
function Ledger.BizRows()
    local S = Ledger.Stats()
    local out = {}
    local function head(t) out[#out + 1] = { label = "|cffffd100" .. t .. "|r", a = "", b = "", note = "" } end
    local function row(label, a, b, note) out[#out + 1] = { label = "   " .. label, a = a or "", b = b or "", note = note or "" } end
    head("资产（现在）")
    row("现金", "", SilverText(S.cash), "背包里的金币")
    row("手里的货值（底线）", "", SilverText(S.stock), string.format("全卖给商店能收回的钱：在售 %d 件，没挂出去 %d 件%s",
        S.listedN, S.heldN, S.floorUnknown > 0 and string.format("（%d 件查不到商店价，按 0 算）", S.floorUnknown) or ""))
    row("这些货的买入成本", "", SilverText(S.cost), string.format("在售 %s，没挂出去 %s%s · 已经花出去的钱，不计入资产",
        SilverText(S.listedCost), SilverText(S.heldCost),
        S.listedNoCost > 0 and string.format("（另有 %d 件在售的没有买入记录）", S.listedNoCost) or ""))
    local src = S.transitExact and string.format("拍卖行 %s前报的数", Dur(math.max(0, time() - S.transitAt)))
        or "按账本估的，不准；打开一次拍卖行就换成拍卖行报的数"
    row("卖了还没到账的钱", "", SilverText(S.transit), (S.transitN > 0
        and string.format("%d 笔，最近一笔 %s 后到 · ", S.transitN, Dur(math.max(0, S.transitNext - time())))
        or "现在没有在路上的 · ") .. src)
    if S.goneN > 0 then
        row("账上有、手里没有的货", "", string.format("%d 件", S.goneN), string.format("买入成本 %s。买了没挂过、现在也不在背包：怎么出去的没记到（分解、卖店、送人？）。不算压货",
            SilverText(S.goneCost)))
    end
    if S.unkN > 0 then
        row("去向不明的货", "", string.format("%d 件", S.unkN), string.format("到期后不见了，分不清卖没卖：挂牌 %s、成本 %s。没算进资产也没算进净赚；开信箱或取回背包后自动判明",
            SilverText(S.unkAsk), SilverText(S.unkCost)))
    end
    row("垫着的押金", "", SilverText(S.depHeld), "在售的货的上架押金；卖掉退回，流拍就没了")
    row("资产合计", "", "|cffffffff" .. SilverText(S.assets) .. "|r", string.format("货占 %.0f%%", S.assets > 0 and S.stock / S.assets * 100 or 0))
    row("如果在售的全按挂牌价卖光", "", SilverText(S.ifSold), string.format("挂牌总价 %s，扣完抽成；比现在多 %s（没挂出去的货不计）", SilverText(S.listedAsk), SilverText(math.max(0, S.ifSold - S.assets))))
    head("现金流")
    row("买货花掉", "-" .. SilverText(S.buy[1]), "-" .. SilverText(S.buy[2]),
        S.usedN[2] > 0 and string.format("其中 %s 是后来转自用的 %d 件", SilverText(S.used[2]), S.usedN[2]) or "")
    row("卖货收回（已到账）", "+" .. SilverText(S.back[1]), "+" .. SilverText(S.back[2]), "扣完 5% 抽成；到账是指寄到了邮箱，要去取信才进背包")
    row("流拍 / 撤单赔掉的押金", "-" .. SilverText(S.depLost[1]), "-" .. SilverText(S.depLost[2]))
    row("垫着没退的押金", "", "-" .. SilverText(S.depHeld), "在售的货的押金，现在不在你手里")
    row("净现金流", Signed(S.flow[1]), Signed(S.flow[2] - S.depHeld), "累计这个数 ≈ 你的现金比开始倒卖时多了多少（还没取的信、修理学技能等别的收支不在内）")
    if (S.bulkN or 0) > 0 or S.bulkBuy > 0 then
        row("其中大宗货", "", "-" .. SilverText(S.bulkBuy), string.format("大宗货的买入已经算在「买货花掉」里；卖出没有逐笔记录（%d 批下架，挂牌合计 %s），一分没算进「卖货收回」——所以净现金流偏低，偏低的就是大宗实际卖回来的钱",
            S.bulkN or 0, SilverText(S.bulkAsk or 0)))
    end
    row("转给别人的现金", "", "-" .. SilverText(S.gave), "你自己记的：/fq gave 金数（记错了 /fq gave clear 重来）。不是倒卖的收支，只用来对账")
    row("对账：现金应该有", "", SilverText(math.max(0, S.flow[2] - S.depHeld - S.gave)), string.format("净现金流 - 转给别人的。实际现金 %s，差 %s：差的是开始时的本金、大宗卖回来的钱、还没取的信，减去修理学技能等别的花销",
        SilverText(S.cash), Signed(S.cash - (S.flow[2] - S.depHeld - S.gave))))
    head("经营")
    row("已实现净赚", Signed(S.profit[1]), Signed(S.profit[2]), "卖出到手 - 买入成本；只算有买入记录的")
    row("赔掉的押金", "-" .. SilverText(S.depLost[1]), "-" .. SilverText(S.depLost[2]))
    row("倒卖净成绩", Signed(S.result[1]), Signed(S.result[2]), "已实现净赚 - 赔掉的押金")
    row("转自用的货（按成本）", SilverText(S.used[1]) .. " / " .. S.usedN[1] .. " 件", SilverText(S.used[2]) .. " / " .. S.usedN[2] .. " 件",
        "买来没卖、自己留着用了：钱花了，但不算倒卖的亏损，也不算压货")
    row("卖不掉最后卖店的", S.vendorN[1] .. " 件", S.vendorN[2] .. " 件", "亏的部分已经算在上面的净赚里")
    row("卖出笔数", tostring(S.sold[1]), tostring(S.sold[2]), S.sold[2] > 0 and ("平均 " .. Dur(S.tookSum / S.sold[2]) .. " 卖掉") or "")
    row("流拍 / 撤单笔数", tostring(S.failed[1]), tostring(S.failed[2]),
        (S.sold[2] + S.failed[2]) > 0 and string.format("售出率 %.0f%%", S.sold[2] / (S.sold[2] + S.failed[2]) * 100) or "")
    return out, S
end

--------------------------------------------------------------------------------
-- 垃圾鱼：钓鱼时自动扔掉你标记过的东西，腾背包。销毁不可恢复，所以规矩很死：
--   只扔在钓鱼页里被你标成"会扔"的物品；只扔灰色和白色品质的；只在钓鱼开着、背包空位不多时扔。
-- 销毁必须由按键触发，所以走动作键：有东西要扔时亮信号，agent 按一下扔一堆。
--------------------------------------------------------------------------------
local Junk = { freeBelow = 4 }
ForeverQuantJunk = Junk
function Junk.Toggle(id)
    ForeverQuantDB.junk = ForeverQuantDB.junk or {}
    local name = ItemLink(id) or ("物品 " .. id)
    local _, _, quality = ItemInfo(id)
    if not ForeverQuantDB.junk[id] and (quality or 9) > 1 then
        print("|cff55ccffFQ|r " .. name .. " 不是灰色或白色品质，不允许标成自动扔。")
        return
    end
    ForeverQuantDB.junk[id] = not ForeverQuantDB.junk[id] or nil
    print("|cff55ccffFQ|r " .. name .. (ForeverQuantDB.junk[id] and " 已标记：钓鱼时背包快满会自动扔掉。" or " 已取消标记，会保留。"))
end
function Junk.Find()         -- 背包里第一堆该扔的：返回 背包, 格子, 物品ID, 数量
    local junk = ForeverQuantDB and ForeverQuantDB.junk
    if not junk or not next(junk) then return end
    local info = C_Container and C_Container.GetContainerItemInfo
    local slots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    if not info then return end
    for bag = 0, 4 do
        for slot = 1, (slots(bag) or 0) do
            local it = info(bag, slot)
            if it and junk[it.itemID] and (it.quality or 9) <= 1 and not it.isLocked then
                return bag, slot, it.itemID, it.stackCount or 1
            end
        end
    end
end
function Junk.Wanted() return fishingOn and FreeBagSlots() <= Junk.freeBelow and Junk.Find() ~= nil end
function Junk.DeleteOne()    -- 只能在按键回调里调用
    local bag, slot, id, n = Junk.Find()
    if not bag then return false end
    local name = ItemLink(id) or ("物品 " .. id)
    ClearCursor()
    C_Container.PickupContainerItem(bag, slot)
    if CursorHasItem() then
        DeleteCursorItem()
        ForeverQuantDB.junkLog = ForeverQuantDB.junkLog or {}
        table.insert(ForeverQuantDB.junkLog, string.format("%d|%d|%d", time(), id, n))
        print(string.format("|cff55ccffFQ|r 扔掉了 %s x%d（背包空位 %d）。", name, n, FreeBagSlots()))
        return true
    end
    ClearCursor()
    return false
end

ForeverQuantModes.Fish = function() SetFishing(not fishingOn) end
ForeverQuantModes.fishing = function() return fishingOn end
ForeverQuantModes.Snipe = function() Trade.Toggle(); if frame:IsShown() then Refresh() end end
ForeverQuantModes.sniping = function() return Trade.on end
ForeverQuantModes.Press = function() Trade.Toggle("auto"); if frame:IsShown() then Refresh() end end
ForeverQuantModes.pressing = function() return ForeverQuantDB and ForeverQuantDB.trade and ForeverQuantDB.trade.autoPress end
ForeverQuantModes.BlueToggle = function(which)
    Trade.blue[which] = not Trade.blue[which]
    if Trade.blue[which] and not ForeverQuantAction.key then ForeverQuantAction.Bind() end
    local NAME = { scan = "蓝装扫货", buy = "蓝装买入", post = "蓝装上架" }
    if which == "scan" then
        Trade.ctlScanAt, Trade.ctlSayAt = 0, 0
        for _, c in pairs(ForeverQuantDB.control or {}) do c.sig = nil end      -- 打开时先报一次控价货的现状
    end
    print("|cff55ccffFQ|r " .. NAME[which] .. "：" .. (Trade.blue[which] and "开" or "关") .. "（只管蓝装，和绿装的开关无关）")
    if which == "buy" and Trade.blue.buy then
        local sp, B = Pool.BlueSpent(), Pool.Budget()
        print(string.format("|cff55ccffFQ|r 蓝装预算 %s：已压 %s（A 档 %s / B 档 %s / C 档 %s）。单把上限 A %s、B %s、C %s。",
            SilverText(B.total), SilverText(sp.all), SilverText(sp.A), SilverText(sp.B), SilverText(sp.C), SilverText(B.unit.A), SilverText(B.unit.B), SilverText(B.unit.C)))
    end
    if frame:IsShown() then Refresh() end
end
-- 「鬼子进村」：所有自动开关一起开——绿装三个、蓝装三个、大宗、自动取信。全都开着的时候再点一次 = 全部关掉。
ForeverQuantModes.AllOn = function()
    local M, W = ForeverQuantModes, ForeverQuantWalk
    if not (M.scanning() and M.sniping() and M.pressing() and Trade.blue.scan and Trade.blue.buy and Trade.blue.post) then return false end
    if ForeverQuantGoods and not ForeverQuantGoods.On() then return false end
    if W and W.Ready() and not M.walking() then return false end          -- 路线没录的不算数，否则永远"没全开"
    return true
end
ForeverQuantModes.All = function()
    local M, W = ForeverQuantModes, ForeverQuantWalk
    if InCombatLockdown and InCombatLockdown() then print("|cff55ccffFQ|r 战斗中不能改按键") return end
    -- 全开着 -> 关。上一次是用它打开的、现在还有开着的 -> 也是关（哪怕中间有一个开关没开成，再点一次也得能全关）。
    local any = M.scanning() or M.sniping() or M.pressing() or Trade.blue.scan or Trade.blue.buy or Trade.blue.post
        or (ForeverQuantGoods and ForeverQuantGoods.On()) or M.walking()
    local on = not (M.AllOn() or (M.allFlag and any))
    M.allFlag = on
    if (M.scanning() and true or false) ~= on then M.autoBtn:GetScript("OnClick")(M.autoBtn) end
    if (M.sniping() and true or false) ~= on then M.Snipe() end
    if (M.pressing() and true or false) ~= on then M.Press() end
    for _, w in ipairs({ "scan", "buy", "post" }) do
        if (Trade.blue[w] and true or false) ~= on then M.BlueToggle(w) end
    end
    if ForeverQuantGoods and (ForeverQuantGoods.On() and true or false) ~= on then ForeverQuantGoods.Toggle() end
    local noRoute = W and not W.Ready()
    if W and not noRoute and M.walking() ~= on then W.Slash(on and "on" or "off") end
    if on then
        print("|cff55ccffFQ|r |cffff8000鬼子进村|r：绿装、蓝装的扫货 / 买入 / 上架，大宗，自动取信，全部打开。再点一次全部关掉。"
            .. (noRoute and "（自动取信没开：路线还没录，/fq walk rec）" or ""))
    else
        print("|cff55ccffFQ|r |cffff8000鬼子进村|r：所有自动开关全部关掉。正在走的取信那一趟会走完；已经挂出去的拍卖不动。")
    end
    if frame:IsShown() then Refresh() end
end
ForeverQuantModes.sweeping = function() return not (ForeverQuantDB and ForeverQuantDB.trade and ForeverQuantDB.trade.sweepUnder == false) end      -- 没设过 = 开
ForeverQuantModes.Sweep = function()
    local cfg = TradeCfg()
    cfg.sweepUnder = not ForeverQuantModes.sweeping()
    print("|cff55ccffFQ|r 买断压价单：" .. (cfg.sweepUnder and "开（上架时碰到明显标错的一两件同款，直接买下来）" or "关（只贴着同款最低价挂，不买）"))
    if frame:IsShown() then Refresh() end
end

SLASH_FOREVERQUANT1 = "/fq"
-- 聊天框开着中文输入时，"/fq 空格"会被输入法吃成汉字：留一个不带空格的写法给电脑端排查用
SLASH_FQBAGWHY1 = "/fqbagwhy"
SlashCmdList["FQBAGWHY"] = function() ForeverQuantTrade.BagWhy() end
-- 上架按钮现在该显示什么、能不能点
ForeverQuantModes.SellState = function()
    local hs = (ForeverQuantDB and ForeverQuantDB.holdings) or {}
    local inBag, nxt = 0, nil
    for _, h in ipairs(hs) do
        if Trade.Postable(h) and FindInBags(h.item_id, h.suffix_id, h.name) then
            inBag = inBag + 1
            nxt = nxt or h
        end
    end
    if Trade.batch then return string.format("集中上架中：还剩 %d 件（点这里停）", inBag), true end
    if #hs == 0 then return "上架背包里的货", true end
    if not nxt then return string.format("%d 件待上架：不在背包", #hs), true end       -- 还能点：再翻一遍背包找别的能上架的
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then return string.format("%d 件待上架：先开拍卖行", inBag), false end
    if Trade.posting then return "正在挂……", false end
    if not PriceFresh(nxt) then return string.format("查同款价中……（%d 件）", inBag), inBag > 1 end      -- 多件时可以先点：价查好就开始挂
    if inBag > 1 then return string.format("集中上架 %d 件（先挂 %s）", inBag, SilverText(nxt.post)), true end
    return string.format("挂出 %s（共 %d 件）", SilverText(nxt.post), inBag), true
end

-- 买卖记录里逐件拿主意：手里没挂的 -> 不卖了（记成自用，从待上架里拿掉）；标成自用的 -> 再上架（放回待上架）
ForeverQuantModes.Relist = function(row)
    if not row or not row.name then return end
    ForeverQuantDB.holdings = ForeverQuantDB.holdings or {}
    local hs = ForeverQuantDB.holdings
    if row.status == "held" then
        for i, h in ipairs(hs) do if h.name == row.name then table.remove(hs, i) break end end
        ForeverQuantLedger.Add("USED", row.item_id, 0, 1, math.floor((row.cost or 0) / math.max(1, row.qty or 1)), row.name)
        print("|cff55ccffFQ|r " .. row.name .. "：不卖了，记成自用。")
    elseif row.status == "used" then
        local kn = Trade.Known(row.item_id, row.name)
        local cost = row.cost or 0
        local target = (kn and kn.target) or cost * 3      -- 名单上找不到当时的目标价就先按成本的 3 倍；真正挂的时候还会按同款重新定价
        ForeverQuantLedger.Add("RESTOCK", row.item_id, 0, 1, cost, row.name)
        Trade.AddHolding(row.item_id, kn and kn.suffix or 0, row.name, cost, target)
        print(string.format("|cff55ccffFQ|r %s：放回待上架，暂定 %s（挂之前会按同款重新定价）。%s", row.name, SilverText(target),
            FindInBags(row.item_id, kn and kn.suffix or 0, row.name) and "" or "它现在不在背包里。"))
    end
    Refresh()
end

ForeverQuantModes.ClearPending = function()
    local hs = ForeverQuantDB.holdings or {}
    if #hs == 0 then print("|cff55ccffFQ|r 没有待上架的东西。") return end
    -- 只有东西真的在背包里、你决定不卖了，才算"自用"。背包里根本没有的，是账上多记的一条，直接删掉，不记自用。
    local names, ghost, inBag = {}, 0, ForeverQuantLedger.BagNames()
    for _, h in ipairs(hs) do
        if h.name and (inBag[h.name] or 0) > 0 then
            inBag[h.name] = inBag[h.name] - 1
            names[#names + 1] = h.name
            ForeverQuantLedger.Add("USED", h.item_id, 0, 1, h.cost or 0, h.name)
        else
            ghost = ghost + 1
        end
    end
    ForeverQuantDB.holdings = {}
    Pricing.cur = nil
    print(string.format("|cff55ccffFQ|r 已清空待上架：%d 件在背包里的记成自用%s；%d 件背包里根本没有，是账上多记的，直接删掉。",
        #names, #names > 0 and ("（" .. table.concat(names, "、") .. "）") or "", ghost))
    Refresh()
end

ForeverQuantModes.Sell = function()
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then print("|cff55ccffFQ|r 请先打开拍卖行，再点「上架背包里的货」。") return end
    if Trade.batch then                                    -- 正在集中上架：再点一次 = 停
        print(string.format("|cff55ccffFQ|r 集中上架已停：这一轮挂了 %d 件，还剩 %d 件。", Trade.batch.total - Trade.batch.left, Trade.batch.left))
        Trade.batch = nil
        Refresh()
        return
    end
    if Trade.posting then return end                       -- 上一件还在确认中
    local before = #(ForeverQuantDB.holdings or {})
    ForeverQuantLedger.BagCheck()                          -- 先把拍卖行退回来的认出来
    Trade.Adopt(before > 0)                                -- 第一次点才打印清单
    Trade.AdoptLegacy(before > 0)                          -- 旧名单/旧库存里没登记的装备也纳入，按同款市价上架
    local n = 0
    for _, h in ipairs(ForeverQuantDB.holdings or {}) do
        if Trade.Postable(h) and FindInBags(h.item_id, h.suffix_id, h.name) then n = n + 1 end
    end
    local A = ForeverQuantAction
    if n > 1 and A and A.Online and A.Online() and A.keyIdx then      -- 两件以上、电脑端连着：开一轮集中上架，后面的由电脑端接着按
        Trade.batch = { total = n, left = n }
        print(string.format("|cff55ccffFQ|r 集中上架：背包里 %d 件待挂，查好价就一件件挂出去，挂完自己停。再点一次按钮可以中途停下。", n))
    elseif n > 1 then
        print("|cff55ccffFQ|r 电脑端程序没连上，没法连着挂：这次点一下挂一件。")
    end
    Trade.ctlOnly = nil
    DoPost(Trade.batch ~= nil)
    Refresh()
end

SlashCmdList["FOREVERQUANT"] = function(msg)
    local cmd, arg = string.match(string.lower(msg or ""), "^(%a*)%s*(%d*)")
    if cmd == "snipe" then
        Trade.Toggle(string.match(string.lower(msg or ""), "^%a+%s+(%a+)"))
    elseif cmd == "walk" then                               -- /fq walk …… 自己走去信箱取信（见 Scan.lua 末尾）
        ForeverQuantWalk.Slash(string.match(msg or "", "^%a+%s+(.*)$") or "")
    elseif cmd == "reprice" then                            -- /fq reprice 物品ID 件数 新价(银)   例：/fq reprice 9809 3 115；/fq reprice auto = 标高的全撤下来改价
        local id, n, silver = string.match(msg or "", "^%a+%s+(%d+)%s+(%d+)%s+(%d+)")
        if string.match(string.lower(msg or ""), "^%a+%s+low") then
            Trade.RepriceLow()
        elseif string.match(string.lower(msg or ""), "^%a+%s+auto") then
            if Trade.AutoReprice() == 0 then print("|cff55ccffFQ|r 没有挂得比自己卖出价高一半以上的（或者「我的拍卖」还没刷新，点开一次「拍卖」页签再试）。") end
        elseif id then Trade.Reprice(tonumber(id), tonumber(n), tonumber(silver) * 100)
        else print("|cff55ccffFQ|r 用法：/fq reprice 物品ID 件数 新价（银）。例：/fq reprice 9809 3 115 = 把 9809 里挂得最贵的 3 件撤下来按 1 金 15 银重挂；新价填 0 = 贴着同款最低价挂。") end
    elseif cmd == "bagwhy" then
        Trade.BagWhy()
    elseif cmd == "bagdump" then
        Trade.BagDump()
    elseif cmd == "pricedbg" then
        local cur = Pricing.cur
        print(string.format("|cff55ccffFQ|r 定价排查：state=%s posting=%s cur=%s since=%s autoPress=%s tradeOn=%s key=%s online=%s lastWhy=%s",
            tostring(Trade.state), tostring(Trade.posting and Trade.posting.h and Trade.posting.h.name),
            tostring(cur and cur.h and cur.h.name), cur and string.format("%.1f", GetTime() - Pricing.since) or "-",
            tostring(TradeCfg().autoPress), tostring(Trade.on), tostring(Action.keyIdx), tostring(Action.Online()), tostring(Pricing.lastWhy)))
        local shown = 0
        for _, h in ipairs(ForeverQuantDB.holdings or {}) do
            if shown < 12 then
                shown = shown + 1
                print(string.format("   %s legacy=%s post=%s priced=%s fail=%s wait=%s", tostring(h.name), tostring(h.legacy and true),
                    tostring(h.post), tostring(h.priced_at), tostring(h.fail), tostring(h.wait)))
            end
        end
    elseif cmd == "selfcheck" then
        Trade.SelfCheck()
    elseif cmd == "adopt" then
        local n = Trade.AdoptLegacy(false)
        print(string.format("|cff55ccffFQ|r /fq adopt：认领了 %d 件历史装备；待上架共 %d 件。", n, #(ForeverQuantDB.holdings or {})))
        if frame:IsShown() then Refresh() end
    elseif cmd == "low" or cmd == "clearance" then
        mode, offset = "clearance", 0
        frame:Show(); Refresh()
    elseif cmd == "thin" then
        local sub = string.match(string.lower(msg or ""), "^%a+%s+(%a+)")
        if sub == "on" then
            ForeverQuantThin.Enable(true)
        elseif sub == "off" then
            ForeverQuantThin.Enable(false)
        elseif sub == "reset" then
            ForeverQuantThin.Reset()
        elseif sub == "deep" then
            for name, s in pairs(ForeverQuantThin.Cfg().states or {}) do
                print(string.format("   %s L=%s base=%s ask=%s sales=%d exp=%d list=%d awaiting=%s",
                    tostring(name), tostring(s.level or 0), tostring(s.base), tostring(s.lastAsk), s.sales or 0, s.expiries or 0,
                    s.listings or 0, tostring(s.awaiting and true or false)))
            end
        end
        print("|cff55ccffFQ|r " .. ForeverQuantThin.Status())
        if sub == "ui" or sub == "" then mode = "thin"; frame:Show(); Refresh() end
    elseif cmd == "sell" then
        ForeverQuantModes.Sell()
    elseif cmd == "unsell" then
        ForeverQuantModes.ClearPending()
    elseif cmd == "holdings" then
        local hs = ForeverQuantDB.holdings or {}
        print(string.format("|cff55ccffFQ|r 待上架的持仓 %d 件：", #hs))
        for _, h in ipairs(hs) do print(string.format("   %s  买入 %s → 目标 %s", h.name or "?", SilverText(h.cost), SilverText(h.target))) end
    elseif cmd == "fish" then
        SetFishing(not fishingOn)
    elseif cmd == "demacro" then
        SetupDisenchantMacro(arg)
    elseif cmd == "scan" then
        ForeverQuantScan.Start()
    elseif cmd == "stop" then
        ForeverQuantScan.Stop()
    elseif cmd == "autoall" then                            -- 登录后第一次开拍卖行自动「鬼子进村」：/fq autoall on | off
        local sub = string.match(string.lower(msg or ""), "^%a+%s+(%a+)")
        if sub == "on" or sub == "off" then ForeverQuantDB.noAutoAll = (sub == "off") or nil end
        print("|cff55ccffFQ|r 登录 / 重载后第一次打开拍卖行时自动「鬼子进村」：" .. (ForeverQuantDB.noAutoAll and "关" or "开") .. "。/fq autoall on | off")
    elseif cmd == "gave" then                               -- 记一笔转给别人的现金（对账用）：/fq gave 金数 · /fq gave clear
        local sub = string.match(string.lower(msg or ""), "^%a+%s+(%S+)")
        ForeverQuantDB.gave = ForeverQuantDB.gave or {}
        if sub == "clear" then ForeverQuantDB.gave = {}
        elseif tonumber(sub) then table.insert(ForeverQuantDB.gave, { t = time(), c = math.floor(tonumber(sub) * 10000) }) end
        local sum = 0
        for _, x in ipairs(ForeverQuantDB.gave) do sum = sum + x.c end
        print(string.format("|cff55ccffFQ|r 转给别人的现金：共 %d 笔 %s。/fq gave 金数 记一笔，/fq gave clear 清空。在「经营总览」的现金流里对账用。", #ForeverQuantDB.gave, SilverText(sum)))
    elseif cmd == "dur" then                                -- 绿装挂多久：/fq dur 2 | 8
        local sub = string.match(msg or "", "^%a+%s+(%d+)")
        if sub == "2" then ForeverQuantDB.postDur = nil elseif sub == "8" then ForeverQuantDB.postDur = 2 end
        print("|cff55ccffFQ|r 绿装上架时长：" .. (ForeverQuantTrade.PostDur({}) == 1 and "2 小时（流拍的靠自动取信拿回来按新行情重挂）" or "8 小时"
            .. ((ForeverQuantDB.postDur ~= 2) and "（自动取信没开，暂时退回 8 小时）" or "")) .. "；蓝装一律 8 小时。/fq dur 2 | 8")
    elseif cmd == "dep" then                                -- 背包里的货挂三档时长各要多少保证金（只算不挂）
        local getLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
        local getSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
        local n = 0
        ForeverQuantDB.depProbe = {}
        for bag = 0, 4 do
            for slot = 1, (getSlots(bag) or 0) do
                local link = n < 5 and getLink(bag, slot)
                if link then
                    local d = {}
                    for dur = 1, 3 do
                        local ok, v = pcall(function() return C_AuctionHouse.CalculateItemDeposit(ItemLocation:CreateFromBagAndSlot(bag, slot), dur, 1) end)
                        d[dur] = ok and tonumber(v) or -1
                    end
                    if d[2] > 0 then
                        n = n + 1
                        local nm = string.match(link, "%[(.-)%]") or "?"
                        ForeverQuantDB.depProbe[n] = nm .. " " .. d[1] .. " " .. d[2] .. " " .. d[3]
                        print(string.format("|cff55ccffFQ|r 保证金 %s：%d / %d / %d 铜", nm, d[1], d[2], d[3]))
                    end
                end
            end
        end
        if n == 0 then print("|cff55ccffFQ|r 背包里没有算得出保证金的货（要开着拍卖行）。") end
    elseif cmd == "under" then                              -- 被压价的撤下来重挂：看状态 / 开关
        ForeverQuantTrade.UnderReport(string.match(string.lower(msg or ""), "^%a+%s+(%S+)"))
    elseif cmd == "guard" then                              -- 保护性收货：看状态 / 开关 / 改每天的总额
        ForeverQuantTrade.GuardReport(string.match(string.lower(msg or ""), "^%a+%s+(%S+)"))
    elseif cmd == "new" then                                -- 进过货还没卖出过的要不要接着买：/fq new on 接着买，/fq new off 不买（默认）
        local sub = string.match(string.lower(msg or ""), "^%a+%s+(%a+)")
        if sub == "on" or sub == "off" then ForeverQuantDB.buyNew = (sub == "on") or nil; ForeverQuantTrade.stockAt = nil end
        print("|cff55ccffFQ|r 进过货但还一件没卖出去的：" .. (ForeverQuantDB.buyNew and "也接着买。" or "不再加仓，等卖出一件再说；从没进过的新货照评分买。你亲手标「要」的照买。") .. " /fq new on|off 切换。")
    elseif cmd == "flop" then                               -- 流拍惩罚：现在哪些货被罚着
        ForeverQuantTrade.FlopReport()
    elseif cmd == "goods" then                              -- 大宗捡漏：看状态 / 改上限（见 Scan.lua 的 GOODS 段）
        local sub, n = string.match(string.lower(msg or ""), "^%a+%s+(%a+)%s*(%w*)")
        ForeverQuantGoods.Command(sub, tonumber(n))
    elseif cmd == "bid" then                                -- 配方收购价：/fq bid 13493 60 = 这张配方 60 金以下就买 1 张；/fq bid 13493 60 2 收两张；/fq bid 13493 0 取消；/fq bid 看名单
        local id, gold, n = string.match(msg or "", "^%a+%s+(%d+)%s*([%d%.]*)%s*(%d*)")
        ForeverQuantTrade.SetBid(tonumber(id), tonumber(gold), tonumber(n))
    elseif cmd == "mat" then                                -- 高级材料名单：/fq mat 看名单，/fq mat 12363 加进 / 拿出（见 Scan.lua 的 G.Mat）
        ForeverQuantGoods.Mat(tonumber(arg))
    elseif cmd == "hoard" then                              -- 囤货：/fq hoard 248822 8.5 20 = 死亡莲花每件 8.5 金以下买，买够 20 件，不挂（见 Scan.lua 的 G.Hoard）
        local id, gold, want = string.match(msg or "", "^%a+%s+(%d+)%s*([%d%.]*)%s*(%d*)")
        ForeverQuantGoods.Hoard(tonumber(id), tonumber(gold), tonumber(want))
    elseif cmd == "wire" then                               -- 像素通道：重发 / 测试 / 换编码（见 Scan.lua 的 WIRE 段）
        ForeverQuantWire.Command(string.match(string.lower(msg or ""), "^%a+%s+(%w+)"))
    elseif cmd == "cal" then                                -- 像素通道的颜色校准：在左上角画一张色卡（见 Scan.lua 末尾）
        ForeverQuantWire.Cal()
    elseif cmd == "help" then
        print("|cff55ccffFQ|r /fq 打开列表 · /fq recipe 掉落配方 · /fq blue 蓝武 · /fq armor 蓝甲 · /fq de 今天划算的分解 · /fq watch 我常分解的货 · /fq demacro [物品ID] 生成分解宏 · /fq fish 开始/停止钓鱼 · /fq snipe 开关自动买入（/fq snipe auto 开关自动上架）· /fq sell 把背包里名单上的货排队上架 · /fq adopt 认领背包里未绑定的历史绿/蓝装备（按同款定价）· /fq unsell 清空 · /fq holdings 查看 · /fq scan 全量扫描（先打开拍卖行）· /fq stop 中断扫描")
    elseif cmd == "recipe" or cmd == "watch" or cmd == "de" then
        mode, offset = cmd, 0
        frame:Show(); Refresh()
    elseif cmd == "perf" then                               -- /fq perf [秒]：量一段时间里插件各个函数占了多少时间（查卡顿用）
        ForeverQuantPerf.Start(tonumber(arg) or 30)
    elseif cmd == "keep" then                               -- /fq keep 273115：这种货不卖了，留着自己用——从待上架里拿掉、账上记成自用、以后不再自动买
        local id = tonumber(string.match(msg or "", "%d+") or "")
        if id then
            local hs, n, name = ForeverQuantDB.holdings or {}, 0, nil
            for i = #hs, 1, -1 do
                local h = hs[i]
                if h.item_id == id then
                    ForeverQuantLedger.Add("USED", h.item_id, 0, 1, h.cost or 0, h.name)
                    name = h.name
                    table.remove(hs, i)
                    n = n + 1
                end
            end
            if n == 0 then                                  -- 待上架里没有（手动买来送人 / 自用的）：账上那一笔买入照样销掉
                name = ItemInfo(id)
                if not name and C_Item and C_Item.GetItemNameByID then name = C_Item.GetItemNameByID(id) end
                if not name then                            -- 某些材料客户端缓存还没读到中文名：从已有账本行回填，保证能记 USED 销账
                    local pat = "|BUY|" .. id .. "|[^|]*|[^|]*|[^|]*|([^|]+)|"
                    for i = #(ForeverQuantDB.ledger or {}), 1, -1 do
                        local nm = tostring(ForeverQuantDB.ledger[i]):match(pat)
                        if nm and nm ~= "" then name = nm break end
                    end
                end
                local already = false
                for i = 1, #(ForeverQuantDB.ledger or {}) do
                    if tostring(ForeverQuantDB.ledger[i]):find("|USED|" .. id .. "|", 1, true) then already = true break end
                end
                if name and not already then ForeverQuantLedger.Add("USED", id, 0, 1, 0, name) end
            end
            ForeverQuantDB.marks = ForeverQuantDB.marks or {}
            ForeverQuantDB.marks[id .. ":0"] = "no"
            ForeverQuantDB.selfUse = ForeverQuantDB.selfUse or {}
            ForeverQuantDB.selfUse[id] = true                       -- 当前用户明确自用：智能也不能approve推翻，直到用户解除
            print(string.format("|cff55ccffFQ|r %s：待上架里的 %d 件记成自用，不再上架；以后不再自动买。还挂在拍卖行里的不动，到期退回来会再问。", name or ("物品 " .. id), n))
        else
            print("|cff55ccffFQ|r 用法：/fq keep 物品号")
        end
    elseif cmd == "corner" then                             -- 买断重挂：/fq corner 看规则和开关；/fq corner on | off
        local sub = string.match(string.lower(msg or ""), "^%a+%s+(%a+)")
        if sub == "on" or sub == "off" then ForeverQuantDB.cornerOff = (sub == "off") or nil end
        local C, P = ForeverQuantPool.CORNER, ForeverQuantPool
        print(string.format("|cff55ccffFQ|r |cffff8000买断重挂|r：%s。蓝 / 紫装挂价不超过参照价的 %d%%、全行在售不超过 %d 件、日销 %d 以上、低价单加手里的不超过 %d 件（且不超过日销的一半）、合计本钱不超过 %s 时，把低价的全买下按参照价重挂。归「蓝装买入」开关管。/fq corner on | off",
            P.CornerOn() and "|cff40ff40开|r" or "|cffff6060关|r", C.frac * 100, C.maxListed, C.minSpd, C.maxHold, SilverText(math.floor(P.Budget().total * C.capFrac))))
    elseif cmd == "backlog" then                            -- 积压多了先上架：/fq backlog 看状态；/fq backlog on | off
        local sub = string.match(string.lower(msg or ""), "^%a+%s+(%a+)")
        if sub == "on" or sub == "off" then ForeverQuantDB.backlogOff = (sub == "off") or nil end
        if ForeverQuantDB.backlogOff then ForeverQuantTrade.backlog = nil end
        print(string.format("|cff55ccffFQ|r 积压先上架：%s%s。包里能挂的到 20 件就停扫货先上架，剩 3 件以内恢复；最多连停 10 分钟。/fq backlog on | off",
            ForeverQuantDB.backlogOff and "|cffff6060关|r" or "|cff40ff40开|r", ForeverQuantTrade.backlog and "，现在正停着扫货" or ""))
    elseif cmd == "char" then
        ForeverQuantChar.Command(string.match(string.lower(msg or ""), "^%a+%s+(%a+)%s*(%w*)"))
    elseif cmd == "drop" then                               -- /fq drop 16252：待上架里这种货其实已经不在手上了（卖掉了没销号）——只把不在背包里的拿掉，不记账
        local id = tonumber(string.match(msg or "", "%d+") or "")
        local hs, n, name = ForeverQuantDB.holdings or {}, 0, nil
        for i = #hs, 1, -1 do
            local h = hs[i]
            if id and h.item_id == id and not FindInBags(h.item_id, h.suffix_id, h.name) then
                name = h.name
                table.remove(hs, i)
                n = n + 1
            end
        end
        print(id and string.format("|cff55ccffFQ|r %s：待上架里不在背包的 %d 件拿掉了（没动账本）。", name or ("物品 " .. id), n) or "|cff55ccffFQ|r 用法：/fq drop 物品号")
        if frame:IsShown() then Refresh() end
    elseif cmd == "dump" then                               -- /fq dump 11205：这种货清仓、以后不再买；/fq dump 11205 off 取消；/fq dump 看名单
        local id, off = string.match(string.lower(msg or ""), "^%a+%s+(%d+)%s*(%a*)")
        id = tonumber(id)
        ForeverQuantDB.dump = ForeverQuantDB.dump or {}
        ForeverQuantDB.marks = ForeverQuantDB.marks or {}
        if id then
            ForeverQuantDB.dump[id] = (off ~= "off") or nil
            ForeverQuantDB.marks[id .. ":0"] = (off ~= "off") and "no" or nil
            local n = 0
            for _, h in ipairs(ForeverQuantDB.holdings or {}) do
                if h.item_id == id then n = n + 1; h.post, h.priced_at, h.wait, h.waitLow, h.anchor = nil, nil, nil, nil, nil end
            end
            print(string.format("|cff55ccffFQ|r 物品 %d：%s（待上架里有 %d 件）。", id, off == "off" and "取消清仓，恢复正常" or "清仓——贴着同款最低价挂，不守成本；以后不再自动买", n))
        else
            local t = {}
            for k in pairs(ForeverQuantDB.dump) do t[#t + 1] = tostring(k) end
            print("|cff55ccffFQ|r 清仓名单：" .. (#t > 0 and table.concat(t, "、") or "空") .. "。用法：/fq dump 物品号 [off]")
        end
    elseif cmd == "budget" then                             -- /fq budget 500：蓝装 / 配方的总预算（金）；单件上限跟着变
        local gold = tonumber(string.match(msg or "", "%d+") or "")
        if gold then ForeverQuantPool.SetBudget(gold); ForeverQuantPool.blueHeldAt = nil end
        local B = ForeverQuantPool.Budget()
        print(string.format("|cff55ccffFQ|r 蓝装 / 配方预算 %d 金：单件上限 A 档、紫装 %s，B 档 %s，C 档 %s；配方单张 %s、合计最多 %s。",
            B.gold, SilverText(B.unit.A), SilverText(B.unit.B), SilverText(B.unit.C), SilverText(B.unitRecipe), SilverText(B.recipeCap)))
    elseif cmd == "blue" or cmd == "armor" or cmd == "epic" then  -- /fq blue 蓝武页 · /fq armor 蓝甲页 · /fq epic 紫装合并页
        ForeverQuantDB.blueKind = (cmd == "armor" and "armor") or (cmd == "epic" and "epic") or nil
        mode, offset = "blue", 0
        frame:Show(); Refresh()
    else
        Toggle()
    end
end

--------------------------------------------------------------------------------
-- 蓝色武器的面板：把每把的提示文字（伤害、速度、附加属性、装备效果）原样存下来，电脑端拿它按职业的用法给武器分类
-- （圣骑要高白字的慢速双手、盗贼主手要慢速高伤单手 / 副手要快匕首、法师要明确加法伤或智力的杖和单手）。
-- 物品信息要等客户端从服务器取回来，所以登录后分几次慢慢读，读到的就不再读。
--------------------------------------------------------------------------------
do
    ForeverQuantBlueTips = { frame = CreateFrame("Frame"), tries = 0, nextAt = 0 }      -- 主文件的局部变量已经到上限了，状态放表里
    ForeverQuantBlueTips.frame:SetScript("OnUpdate", function()
        local T = ForeverQuantBlueTips
        if not ForeverQuantDB or GetTime() < T.nextAt then return end
        T.nextAt = GetTime() + 3
        T.tries = T.tries + 1
        ForeverQuantDB.blueTips = ForeverQuantDB.blueTips or {}
        local tips, missing = ForeverQuantDB.blueTips, 0
        local ids = data.blue and data.blue.ref_ids
        if not ids then
            ids = {}
            for _, r in ipairs(data.blue and data.blue.items or {}) do ids[#ids + 1] = r.item_id end
        end
        -- 读不出来的物品（测试物品、这个版本没有的，名单里有二十多个）：每问一次游戏要卡二十多毫秒。以前是每 3 秒把它们全问一遍、
        -- 连问 60 轮，所以每次重载之后有三分钟每 3 秒卡 0.6 秒（2026-11-20 量出来的）。现在一个物品最多问 3 次，
        -- 问不出来就记进存盘、以后不再问；一轮最多问 20 个。
        ForeverQuantDB.blueTipsBad = ForeverQuantDB.blueTipsBad or {}
        local bad = ForeverQuantDB.blueTipsBad
        local budget = 20
        for _, id in ipairs(ids) do
            local r = { item_id = id }
            if not tips[r.item_id] and budget > 0 and (bad[id] or 0) < 3 then
                bad[id] = (bad[id] or 0) + 1
                budget = budget - 1
                local parts = {}
                if C_TooltipInfo and C_TooltipInfo.GetItemByID then
                    local d = C_TooltipInfo.GetItemByID(r.item_id)
                    for _, line in ipairs(d and d.lines or {}) do
                        local t = (line.leftText or "") .. ((line.rightText and line.rightText ~= "") and (" ~ " .. line.rightText) or "")
                        if t ~= "" then parts[#parts + 1] = (string.gsub(t, "[|\n\r\"\\]", " ")) end
                    end
                end
                if #parts >= 3 then tips[r.item_id] = table.concat(parts, " // "); bad[id] = nil else
                    missing = missing + 1
                    if C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, r.item_id) end
                end
            end
        end
        if (missing == 0 and budget > 0) or T.tries >= 60 then T.frame:SetScript("OnUpdate", nil) end
    end)
end

--------------------------------------------------------------------------------
-- 查卡顿：/fq perf [秒]。量的时候把插件几张表里的函数临时包一层计时（量完恢复原样），
-- 同时数这段时间一共多少帧、最长的一帧多久。结果打在聊天框里，也存进 ForeverQuantDB.perf（重载后电脑端能看）。
-- 时间是"含它调用的别的函数"的，所以几行加起来会超过总数；看的是谁排在前面。
ForeverQuantPerf = { frame = CreateFrame("Frame") }
ForeverQuantPerf.Start = function(sec)
    local P = ForeverQuantPerf
    if P.on or not debugprofilestop then print("|cff55ccffFQ|r 已经在量了，或者这个客户端没有计时接口。") return end
    local tables = { Ledger = ForeverQuantLedger, Pool = ForeverQuantPool, Trade = ForeverQuantTrade, Peer = ForeverQuantPeer, Pricing = ForeverQuantPricing,
                     Action = ForeverQuantAction, Modes = ForeverQuantModes, View = ForeverQuantView, Walk = ForeverQuantWalk, Goods = ForeverQuantGoods,
                     Wire = ForeverQuantWire, Scan = ForeverQuantScan, Junk = ForeverQuantJunk, Live = ForeverQuantLive, Tod = ForeverQuantDebugTod, Blue = ForeverQuantDebugBlue }
    P.on, P.stat, P.saved, P.frames, P.maxFrame, P.slow, P.total, P.left = true, {}, {}, 0, 0, 0, 0, sec
    P.depth, P.frameMs, P.frameTop, P.frameTopMs, P.slowLog, P.lastAt, P.realMax, P.realSlow = 0, 0, "", 0, {}, nil, 0, 0
    for tn, t in pairs(tables) do
        for k, f in pairs(t) do
            if type(f) == "function" then
                local key = tn .. "." .. tostring(k)
                local st = { ms = 0, n = 0, max = 0 }
                P.stat[key] = st
                P.saved[#P.saved + 1] = { t = t, k = k, f = f }
                local function done(t0, ...)                 -- 返回值原样传回去，几个都行
                    local dt = debugprofilestop() - t0
                    st.ms, st.n = st.ms + dt, st.n + 1
                    if dt > st.max then st.max = dt end
                    P.depth = P.depth - 1
                    if P.depth == 0 then                     -- 最外层的调用：记到"这一帧里插件用了多久、谁最久"
                        P.frameMs = P.frameMs + dt
                        if dt > P.frameTopMs then P.frameTop, P.frameTopMs = key, dt end
                    end
                    return ...
                end
                t[k] = function(...) P.depth = P.depth + 1; return done(debugprofilestop(), f(...)) end
            end
        end
    end
    print(string.format("|cff55ccffFQ|r 开始量 %d 秒，量完自己报结果。", sec))
    P.frame:SetScript("OnUpdate", function(_, elapsed)
        P.frames, P.total, P.left = P.frames + 1, P.total + elapsed, P.left - elapsed
        if elapsed > P.maxFrame then P.maxFrame = elapsed end
        local real = debugprofilestop() - (P.lastAt or debugprofilestop())      -- 真实时钟量的这一帧（游戏给的 elapsed 最多报 0.6 秒）
        P.lastAt = debugprofilestop()
        if real > P.realMax then P.realMax = real end
        P.realSlow = P.realSlow + (real > 100 and real or 0)
        if elapsed > 0.1 then
            P.slow = P.slow + 1
            -- 这一帧（其实是上一帧到现在）里：插件记到的时间、最久的那个函数、当时在不在做蓝装那一遍浏览 / 全量扫描 / 取信
            if #P.slowLog < 40 then
                local T, Pl, Pr, Pe = ForeverQuantTrade, ForeverQuantPool, ForeverQuantPricing, ForeverQuantPeer
                P.slowLog[#P.slowLog + 1] = string.format("卡 %.0f 毫秒：插件占 %.0f（%s %.0f）%s%s%s 买=%s%s%s%s%s%s", real, P.frameMs, P.frameTop, P.frameTopMs,
                    Pl.bq and " 蓝装浏览中" or "", ForeverQuantScan.running and " 扫描中" or "", ForeverQuantWalk.Busy() and " 取信中" or "",
                    tostring(T.state), T.posting and " 上架中" or "", Pr.cur and " 查价中" or "", Pl.cur and " 细查中" or "", Pl.fav and " 偏好批查中" or "",
                    (Pe.Busy and Pe.Busy()) and " 查同款中" or "")
            end
        end
        P.frameMs, P.frameTop, P.frameTopMs = 0, "", 0
        if P.left > 0 then return end
        P.frame:SetScript("OnUpdate", nil)
        for _, sv in ipairs(P.saved) do sv.t[sv.k] = sv.f end
        local rows = {}
        for key, st in pairs(P.stat) do if st.n > 0 then rows[#rows + 1] = { key = key, ms = st.ms, n = st.n, max = st.max } end end
        table.sort(rows, function(x, y) return x.ms > y.ms end)
        local out = { string.format("%.0f 秒 %d 帧，平均 %.0f 帧/秒，最长一帧 %.0f 毫秒，超过 100 毫秒的帧 %d 个，这些帧合计 %.1f 秒", P.total, P.frames, P.frames / math.max(P.total, 0.001), P.realMax, P.slow, P.realSlow / 1000) }
        for i = 1, math.min(#rows, 12) do
            local r = rows[i]
            out[#out + 1] = string.format("%s  共 %.0f 毫秒（占 %.1f%%） %d 次  最长 %.0f 毫秒", r.key, r.ms, r.ms / (P.total * 10), r.n, r.max)
        end
        for _, line in ipairs(out) do print("|cff55ccffFQ|r " .. line) end
        ForeverQuantDB.perf = { at = time(), lines = out, slow = P.slowLog }
        P.on, P.saved, P.stat = false, nil, nil
    end)
end
