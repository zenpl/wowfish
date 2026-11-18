-- ForeverQuant 绿装扫描：玩家在拍卖行里手动输入 /fq scan 发起，只读取挂单汇总，不出价、不购买。
-- 用新版拍卖行接口的"浏览"结果：每个（物品, 后缀, 物品等级）一行，带最低一口价和在售数量。
-- 结果写进 ForeverQuantDB.log（一维字符串数组，方便 Python 解析）：
--   "#SCAN|时间|阵营|服务器|0|0"
--   "物品ID|后缀ID|0|在售数量|最低一口价|需求等级|物品等级|0|类别ID|子类ID|部位|特效文字|名称"
--   "#SUFFIX|后缀ID|属性"、"#VENDOR|物品ID|后缀ID|物品等级|在售数量|最低一口价|商人收购价|名称"（最低价不高于收购价 1.2 倍的）
--   "#RECIPE|物品ID|子类ID|在售数量|最低一口价|商人收购价|名称"（所有配方）
--   "#VSTAT|比对过的条数|查不到收购价的条数"
--   "#END|时间|complete 或 partial|批次数|条数"
-- 扫描分两遍：第 1 遍只看绿色武器护甲（分析后缀），第 2 遍看全品类（找低于商人收购价的）。
local KEEP_SCANS = 3
local S = { running = false }
ForeverQuantScan = S

local function Say(msg) print("|cff55ccffFQ|r " .. msg) end
local function Ready() return C_AuctionHouse.IsThrottledMessageSystemReady() end

local function Trim()   -- 只保留最近 KEEP_SCANS 次扫描，防止存盘文件无限变大
    local log, starts = ForeverQuantDB.log, {}
    for i, line in ipairs(log) do
        if string.sub(line, 1, 6) == "#SCAN|" then starts[#starts + 1] = i end
    end
    if #starts < KEEP_SCANS then return end
    local from, new = starts[#starts - KEEP_SCANS + 2], {}
    for i = from, #log do new[#new + 1] = log[i] end
    ForeverQuantDB.log = new
end

local function NameOf(e)
    -- 拍卖行自己的物品信息里，名称带后缀（例如"野熊之七彩戒指"）；没缓存时会触发加载，稍后再取
    local info = C_AuctionHouse.GetItemKeyInfo(e.key)
    if info and info.itemName and info.itemName ~= "" then return info.itemName end
    return nil
end

-- 读一个带后缀物品的鼠标提示，取出 "+数字 属性名" 这类行里的属性名，例如 "敏捷+耐力"
local scanTip
local function SuffixStats(e)
    local link = string.format("item:%d:0:0:0:0:0:%d", e.id, e.suffix)
    local texts = {}
    if C_TooltipInfo and C_TooltipInfo.GetHyperlink then
        local data = C_TooltipInfo.GetHyperlink(link)
        if not data or not data.lines then return nil end
        for _, line in ipairs(data.lines) do texts[#texts + 1] = line.leftText or "" end
    else
        scanTip = scanTip or CreateFrame("GameTooltip", "ForeverQuantScanTip", nil, "GameTooltipTemplate")
        scanTip:SetOwner(WorldFrame, "ANCHOR_NONE")
        scanTip:SetHyperlink(link)
        for i = 1, scanTip:NumLines() do
            local fs = _G["ForeverQuantScanTipTextLeft" .. i]
            texts[#texts + 1] = fs and fs:GetText() or ""
        end
    end
    if #texts < 2 then return nil end           -- 物品信息还没加载
    local stats = {}
    for _, t in ipairs(texts) do
        local name = string.match(t, "^%+%d+%s*(.+)$")
        if name then stats[#stats + 1] = name end
    end
    return table.concat(stats, "+")
end

-- 装备的特效文字（"装备：……""击中时可能：……""使用：……"），没有返回 ""。同一物品只读一次。
local effectCache = {}
local function EffectText(itemId)
    if effectCache[itemId] ~= nil then return effectCache[itemId] end
    local texts = {}
    if C_TooltipInfo and C_TooltipInfo.GetItemByID then
        local data = C_TooltipInfo.GetItemByID(itemId)
        for _, line in ipairs(data and data.lines or {}) do texts[#texts + 1] = line.leftText or "" end
    else
        scanTip = scanTip or CreateFrame("GameTooltip", "ForeverQuantScanTip", nil, "GameTooltipTemplate")
        scanTip:SetOwner(WorldFrame, "ANCHOR_NONE")
        scanTip:SetHyperlink("item:" .. itemId)
        for i = 1, scanTip:NumLines() do
            local fs = _G["ForeverQuantScanTipTextLeft" .. i]
            texts[#texts + 1] = fs and fs:GetText() or ""
        end
    end
    local found = ""
    local triggers = { ITEM_SPELL_TRIGGER_ONEQUIP, ITEM_SPELL_TRIGGER_ONPROC, ITEM_SPELL_TRIGGER_ONUSE }
    for _, t in ipairs(texts) do
        for _, trig in ipairs(triggers) do
            if trig and trig ~= "" and string.sub(t, 1, #trig) == trig then
                found = string.sub(string.gsub(t, "[|\n\r\"]", " "), 1, 90)
                break
            end
        end
        if found ~= "" then break end
    end
    if #texts >= 2 then effectCache[itemId] = found end      -- 提示还没加载出来时先不缓存
    return found
end

S.EffectText = EffectText

local function Write(status)
    local log, n = ForeverQuantDB.log, 0
    local instant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
    for _, e in ipairs(S.list) do
        local _, _, _, equipLoc, _, classID, subclassID = instant(e.id)
        log[#log + 1] = table.concat({ e.id, e.suffix, 0, e.qty, e.price, S.minLevel[e.id] or 0, e.ilvl, 0,
            classID or -1, subclassID or -1, equipLoc or "", EffectText(e.id), e.name or "" }, "|")
        n = n + 1
    end
    for sid, e in pairs(S.suffixItem) do
        log[#log + 1] = string.format("#SUFFIX|%d|%s", sid, S.suffixStats[sid] or "")
    end
    local checked, unknown, hits, below = 0, 0, 0, 0
    for _, e in ipairs(S.all) do
        local sell = S.vendor[e.id]
        if sell == nil then
            unknown = unknown + 1
        else
            checked = checked + 1
            local _, _, _, _, _, classID, subclassID = instant(e.id)
            if classID == 9 then            -- 配方：全部记下来，Python 里和商人售价比
                log[#log + 1] = string.format("#RECIPE|%d|%d|%d|%d|%d|%s", e.id, subclassID or -1, e.qty, e.price, sell,
                    S.vname[e.id] or "")
            end
            if sell > 0 and e.price < sell then below = below + 1 end
            if sell > 0 and e.price <= sell * 1.2 then
                hits = hits + 1
                local info = C_AuctionHouse.GetItemKeyInfo(e.key)
                log[#log + 1] = string.format("#VENDOR|%d|%d|%d|%d|%d|%d|%s", e.id, e.suffix, e.ilvl, e.qty, e.price, sell,
                    (info and info.itemName) or S.vname[e.id] or "")
            end
        end
    end
    log[#log + 1] = string.format("#VSTAT|%d|%d", checked, unknown)
    log[#log + 1] = string.format("#END|%d|%s|%d|%d", time(), status, S.batches, n)
    if ForeverQuantWire and ForeverQuantWire.Send and status == "complete" then        -- 不等重载：整次扫描直接送到电脑上分析
        local from = #log
        while from > 1 and string.sub(log[from], 1, 6) ~= "#SCAN|" do from = from - 1 end
        local okw, err = pcall(ForeverQuantWire.Send, "SCAN", table.concat(log, "\n", from, #log), { replace = true })
        if not okw then Say("像素通道没发出去（不影响扫描结果，重载时照常存盘）：" .. tostring(err)) end
    end
    S.running = false
    -- 记扫描的"开始时间"：电脑端分析结果里的行情时间用的也是它，两边才对得上
    if status == "complete" then ForeverQuantDB.lastScanAt = S.startedAt or time() end
    if S.onFullDone then S.onFullDone(status, n) end
    Say(string.format("扫描%s：绿装 %d 条，全品类 %d 条（其中 %d 条查不到商人价），低于商人收购价 %d 条。输入 /reload 存盘后，在电脑上运行 python3 -m quant gear",
        status == "complete" and "完成" or "中断（数据不完整）", n, #S.all, unknown, below))
end

local function Add(results)
    for _, r in ipairs(results or {}) do
        local k = r.itemKey
        if k and k.itemID and (k.battlePetSpeciesID or 0) == 0 and (r.minPrice or 0) > 0 then
            local id = S.pass .. ":" .. k.itemID .. ":" .. (k.itemSuffix or 0) .. ":" .. (k.itemLevel or 0)
            if S.pass == 2 then
                if not S.seen[id] then
                    S.seen[id] = true
                    S.all[#S.all + 1] = { key = k, id = k.itemID, suffix = k.itemSuffix or 0, ilvl = k.itemLevel or 0,
                                          qty = r.totalQuantity or 1, price = r.minPrice }
                end
            elseif not S.seen[id] then
                S.seen[id] = true
                local sid = k.itemSuffix or 0
                if sid ~= 0 and not S.suffixItem[sid] then S.suffixItem[sid] = { id = k.itemID, suffix = sid } end
                S.list[#S.list + 1] = { key = k, id = k.itemID, suffix = k.itemSuffix or 0, ilvl = k.itemLevel or 0,
                                        qty = r.totalQuantity or 1, price = r.minPrice }
            end
        end
    end
    S.batches = S.batches + 1
    if S.mode == "items" then
        -- 按名字逐个查：只留物品 ID 对得上的，取最低价、数量相加
        local want = S.queue[S.qi]
        for _, e in ipairs(S.all) do
            if e.id == want.id then
                local p = S.found[e.id]
                if not p then S.found[e.id] = { price = e.price, qty = e.qty }
                else p.price, p.qty = math.min(p.price, e.price), p.qty + e.qty end
            end
        end
        S.all, S.seen = {}, {}
        if not C_AuctionHouse.HasFullBrowseResults() then
            S.state = "more"
        elseif S.qi < #S.queue then
            S.qi, S.state = S.qi + 1, "query"
        else
            S.running = false
            if S.onItems then S.onItems(S.found) end
        end
        return
    end
    if S.mode == "goods" then
        if C_AuctionHouse.HasFullBrowseResults() then S.GoodsBrowsed() else S.state = "more" end
        return
    end
    if S.mode == "recipes" then
        if C_AuctionHouse.HasFullBrowseResults() then
            local prices, count = {}, 0          -- 同一物品可能有多条，取最低价、数量相加
            for _, e in ipairs(S.all) do
                local p = prices[e.id]
                if not p then
                    prices[e.id] = { price = e.price, qty = e.qty }; count = count + 1
                else
                    p.price, p.qty = math.min(p.price, e.price), p.qty + e.qty
                end
            end
            S.running = false
            if S.onRecipes then S.onRecipes(prices, count) end
        else
            S.state = "more"
        end
        return
    end
    if S.batches % 20 == 0 then Say(string.format("已读取 绿装 %d 条 / 全品类 %d 条……", #S.list, #S.all)) end
    if C_AuctionHouse.HasFullBrowseResults() then
        if S.mode == "gear" then                  -- 轻量模式：只要绿装这一遍，接着取名字
            S.state, S.namesUntil, S.nextPoll = "names", GetTime() + 20, 0
        elseif S.pass == 1 then
            S.pass, S.state = 2, "query"          -- 第 2 遍：全品类
        else
            S.state, S.namesUntil, S.nextPoll = "names", GetTime() + 40, 0
        end
    else
        S.state = "more"
    end
end

local f = CreateFrame("Frame")
for _, ev in ipairs({ "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_RESULTS_ADDED", "AUCTION_HOUSE_CLOSED", "COMMODITY_SEARCH_RESULTS_UPDATED" }) do
    pcall(f.RegisterEvent, f, ev)
end
f:SetScript("OnEvent", function(_, event, added)
    if not S.running then return end
    if event == "AUCTION_HOUSE_CLOSED" then
        if S.mode ~= "full" then S.running = false else Write("partial") end
    elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
        if S.mode == "goods" and S.state == "depth" then S.GoodsDepth(added) end
    elseif S.state == "wait" then
        if event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" then
            Add(C_AuctionHouse.GetBrowseResults())
        else
            Add(added)
        end
    end
end)
f:SetScript("OnUpdate", function()
    if not S.running then return end
    local now = GetTime()
    if S.state == "query" and Ready() then
        local filters, classes, search = {}, {}, ""
        if S.mode == "items" then
            search = S.queue[S.qi].name
        elseif S.mode == "goods" then
            classes = { { classID = 7 } }                    -- 7=商品（布、矿、皮、草药、元素……）
        elseif S.mode == "recipes" then
            classes = { { classID = 9 } }                    -- 9=配方
        elseif S.pass == 1 then
            if Enum and Enum.AuctionHouseFilter and Enum.AuctionHouseFilter.UncommonQuality then
                filters[1] = Enum.AuctionHouseFilter.UncommonQuality
            end
            classes = { { classID = 2 }, { classID = 4 } }   -- 2=武器 4=护甲
        end
        S.state, S.sentAt = "wait", now
        local q = { searchString = search, sorts = {}, filters = filters, itemClassFilters = classes }
        if S.mode == "gear" then q.maxLevel = 39 end          -- 绿装捡漏只看 40 级以下能穿的；全量扫描（分解等要用）不限
        C_AuctionHouse.SendBrowseQuery(q)
    elseif S.state == "depth" then
        local d = S.dq[S.di]
        if not d then
            S.GoodsDone()
        elseif not S.dSent and Ready() then
            S.dSent = now
            local ok = pcall(C_AuctionHouse.SendSearchQuery, d.key, {}, false)
            if not ok then S.di, S.dSent = S.di + 1, nil end
        elseif S.dSent and now - S.dSent > 3 then            -- 没回应（不是按"商品"卖的，或者网络慢）：跳过这一件
            S.di, S.dSent = S.di + 1, nil
        end
    elseif S.state == "more" and Ready() then
        S.state, S.sentAt = "wait", now
        C_AuctionHouse.RequestMoreBrowseResults()
    elseif S.state == "wait" and now - S.sentAt > 20 then
        if not C_AuctionHouse.HasFullBrowseResults() or (S.mode ~= "full" and S.mode ~= "gear") then
            S.state = "more"       -- 超时，再要一次
        elseif S.mode == "gear" then
            S.state, S.namesUntil, S.nextPoll = "names", now + 20, 0
        elseif S.pass == 1 then
            S.pass, S.state = 2, "query"
        else
            S.state, S.namesUntil, S.nextPoll = "names", now + 40, 0
        end
    elseif S.state == "names" and now >= S.nextPoll then
        S.nextPoll = now + 0.5
        local missing = 0
        for _, e in ipairs(S.list) do
            if not e.name then
                e.name = NameOf(e)
                if not e.name then missing = missing + 1 end
            end
        end
        local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
        for _, e in ipairs(S.all) do              -- 商人收购价：GetItemInfo 的第 11 个返回值，没缓存时返回 nil 并触发加载
            if S.vendor[e.id] == nil then
                local name, _, _, _, minLevel, _, _, _, _, _, sell = getInfo(e.id)
                if name then
                    S.vendor[e.id], S.vname[e.id], S.minLevel[e.id] = sell or 0, name, minLevel or 0
                else
                    missing = missing + 1
                end
            end
        end
        if S.mode == "gear" then
            if missing == 0 or now > S.namesUntil then
                S.running = false
                if S.onGear then S.onGear(S.list) end
            end
            return
        end
        for sid, e in pairs(S.suffixItem) do
            if not S.suffixStats[sid] or S.suffixStats[sid] == "" then
                S.suffixStats[sid] = SuffixStats(e)
                if not S.suffixStats[sid] then missing = missing + 1 end
            end
        end
        if missing == 0 or now > S.namesUntil then
            local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
            for _, e in ipairs(S.list) do          -- 实在取不到的，退回用不带后缀的基础名
                if not e.name then e.name = get(e.id) end
            end
            Write("complete")
        end
    end
end)

function S.Start()
    if S.running then Say("已经在扫描了，/fq stop 可以中断") return end
    if not (C_AuctionHouse and C_AuctionHouse.SendBrowseQuery) then Say("这个客户端没有新版拍卖行接口") return end
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then Say("请先打开拍卖行") return end
    ForeverQuantDB.log = ForeverQuantDB.log or {}
    Trim()
    S.mode = "full"
    S.minLevel = {}
    S.running, S.state, S.list, S.seen, S.batches = true, "query", {}, {}, 0
    S.suffixItem, S.suffixStats = {}, {}
    S.pass, S.all, S.vendor, S.vname = 1, {}, {}, {}
    local log = ForeverQuantDB.log
    S.startedAt = time()
    log[#log + 1] = string.format("#SCAN|%d|%s|%s|0|0", S.startedAt, UnitFactionGroup("player") or "?", GetRealmName() or "?")
    Say("开始扫描：先绿色武器护甲，再全品类比对商人收购价。扫描期间请不要在拍卖行里搜索。")
end

-- 只扫绿色武器护甲这一遍（约十秒），结果交给回调在游戏内直接筛，不写存盘
function S.StartGear(callback, quiet)
    if S.running then return false end
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then
        if not quiet then Say("请先打开拍卖行") end
        return false
    end
    S.mode, S.onGear = "gear", callback
    S.running, S.state, S.list, S.seen, S.batches = true, "query", {}, {}, 0
    S.pass, S.all, S.suffixItem, S.suffixStats, S.vendor, S.vname, S.minLevel = 1, {}, {}, {}, {}, {}, {}
    if not quiet then Say("正在读取绿装行情……") end
    return true
end

-- 只读配方这一类的当前最低价（几秒钟），结果交给回调，不写存盘
function S.StartRecipes(callback)
    if S.running then Say("正在扫描中，稍等") return end
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then Say("请先打开拍卖行") return end
    S.mode, S.onRecipes = "recipes", callback
    S.running, S.state, S.list, S.seen, S.batches = true, "query", {}, {}, 0
    S.pass, S.all, S.suffixItem, S.suffixStats, S.vendor, S.vname, S.minLevel = 2, {}, {}, {}, {}, {}, {}
    Say("正在读取配方当前价格……")
end

-- 按名字逐个查几件物品的当前最低价和在售量（每件一次查询），结果 {物品ID = {price, qty}} 交给回调
function S.StartItems(items, callback)
    if S.running then Say("正在扫描中，稍等") return end
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then Say("请先打开拍卖行") return end
    if #items == 0 then return end
    S.mode, S.onItems, S.queue, S.qi, S.found = "items", callback, items, 1, {}
    S.running, S.state, S.list, S.seen, S.batches = true, "query", {}, {}, 0
    S.pass, S.all, S.suffixItem, S.suffixStats, S.vendor, S.vname, S.minLevel = 2, {}, {}, {}, {}, {}, {}
    Say(string.format("正在读取 %d 件物品的当前价格……", #items))
end

-- 大宗货行情（给电脑端的价格波动模型用）：一次浏览把"商品"这一大类的最低价、在售量全读回来；
-- 再对挂单总值最大的 DEPTH_N 种逐个看挂单明细，记下"最低价那一档有几件、买 20 件 / 200 件的均价"。只读，不买。
-- 写进 ForeverQuantDB.wave："#WAVE|时间|物品ID|最低价|在售量|最低价档件数|买20件均价|买200件均价"（后三项没查的是 0）
local GOODS_MIN_QTY, DEPTH_N, WAVE_KEEP, WAVE_EVERY = 100, 30, 20000, 1800
function S.StartGoods()
    if S.running or not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then return false end
    S.mode = "goods"
    S.running, S.state, S.list, S.seen, S.batches = true, "query", {}, {}, 0
    S.pass, S.all, S.suffixItem, S.suffixStats, S.vendor, S.vname, S.minLevel = 2, {}, {}, {}, {}, {}, {}
    return true
end
function S.GoodsBrowsed()
    local by, t = {}, time()
    for _, e in ipairs(S.all) do
        local g = by[e.id]
        if not g then by[e.id] = { id = e.id, key = e.key, price = e.price, qty = e.qty }
        else
            if e.price < g.price then g.price, g.key = e.price, e.key end
            g.qty = g.qty + e.qty
        end
    end
    ForeverQuantDB.wave = ForeverQuantDB.wave or {}
    local log, big = ForeverQuantDB.wave, {}
    S.wline, S.wn = {}, 0
    for id, g in pairs(by) do
        if g.qty >= GOODS_MIN_QTY then
            log[#log + 1] = string.format("#WAVE|%d|%d|%d|%d|0|0|0", t, id, g.price, g.qty)
            S.wline[id], S.wn = #log, S.wn + 1
            ForeverQuantDB.waveLast = ForeverQuantDB.waveLast or {}        -- 每种货最近一次扫到的价，「大宗套利」页直接读
            ForeverQuantDB.waveLast[id] = { t = t, min = g.price, qty = g.qty }
            g.t = t
            big[#big + 1] = g
        end
    end
    table.sort(big, function(a, b) return a.price * a.qty > b.price * b.qty end)
    S.dq, S.di, S.dSent = {}, 1, nil
    local want, R = {}, ForeverQuantRecommendations and ForeverQuantRecommendations.wave
    for _, r in ipairs(R and R.items or {}) do want[r.item_id] = true end        -- 电脑端建了模型的货优先看明细（捡漏只做这些）
    -- 现价在估值附近或者比估值高的不用看明细（玩家 2026-11-17 定的）：只有比估值便宜 5% 以上、或者还估不出价值的才逐个看。
    -- 要看哪一件的明细，在「大宗套利」页点它就单独查。
    local G = ForeverQuantGoods
    local function cheap(g)
        local v = G and G.Value and G.Value(g.id)
        return not v or g.price <= v * 0.95
    end
    if G then
        G.keys = G.keys or {}
        for _, g in ipairs(big) do G.keys[g.id] = g.key end
    end
    for _, g in ipairs(big) do if want[g.id] and cheap(g) and #S.dq < DEPTH_N + 20 then S.dq[#S.dq + 1] = g end end
    for _, g in ipairs(big) do if not want[g.id] and cheap(g) and #S.dq < DEPTH_N then S.dq[#S.dq + 1] = g end end
    ForeverQuantDB.waveAt = t
    S.state = "depth"
end
function S.GoodsDepth(itemID)
    local d = S.dq and S.dq[S.di]
    if not d or (itemID and itemID ~= d.id) then return end
    local n = C_AuctionHouse.GetNumCommoditySearchResults(d.id) or 0
    local q0, p0, took20, cost20, took200, cost200 = 0, nil, 0, 0, 0, 0
    local tiers = {}
    for i = 1, n do
        local r = C_AuctionHouse.GetCommoditySearchResultInfo(d.id, i)
        if r and (r.unitPrice or 0) > 0 and (r.quantity or 0) > 0 then
            if #tiers > 0 and tiers[#tiers].price == r.unitPrice then tiers[#tiers].qty = tiers[#tiers].qty + r.quantity
            else tiers[#tiers + 1] = { price = r.unitPrice, qty = r.quantity } end
            -- 这一档里有几件是我们自己挂的（这个客户端给不给 numOwnerItems 还没实测；不给就是 nil，买断那边按"不知道"处理）
            if r.numOwnerItems ~= nil then tiers[#tiers].own = (tiers[#tiers].own or 0) + (r.numOwnerItems or 0) end
            p0 = p0 or r.unitPrice
            if r.unitPrice == p0 then q0 = q0 + r.quantity end
            local a = math.min(r.quantity, 20 - took20)
            took20, cost20 = took20 + a, cost20 + a * r.unitPrice
            local b = math.min(r.quantity, 200 - took200)
            took200, cost200 = took200 + b, cost200 + b * r.unitPrice
            if took200 >= 200 and #tiers >= 2 and tiers[#tiers].price > p0 then break end      -- 看够 200 件、且最低那一档看全了
        end
    end
    if ForeverQuantGoods and #tiers > 0 then pcall(ForeverQuantGoods.Consider, d.id, tiers) end       -- 大宗捡漏：有没有明显标错价的
    if p0 and S.wline[d.id] then
        ForeverQuantDB.wave[S.wline[d.id]] = string.format("#WAVE|%d|%d|%d|%d|%d|%d|%d", d.t, d.id, p0, d.qty, q0,
            took20 >= 20 and math.floor(cost20 / 20) or 0, took200 >= 200 and math.floor(cost200 / 200) or 0)
        local wl = ForeverQuantDB.waveLast and ForeverQuantDB.waveLast[d.id]
        if wl then
            wl.min, wl.q0, wl.d20, wl.other = p0, q0, took20 >= 20 and math.floor(cost20 / 20) or nil, nil
            wl.tiers = {}                                      -- 最便宜的 40 档留着，「大宗套利」页按段显示、点了能收
            for i = 1, math.min(#tiers, 40) do wl.tiers[i] = { price = tiers[i].price, qty = tiers[i].qty, own = tiers[i].own } end
            for _, t in ipairs(tiers) do                       -- 别人挂的里最便宜的那一档（客户端不告诉我们哪些是自己的，就没有这一项）
                if t.own ~= nil and t.qty > t.own then wl.other = t.price break end
            end
        end
        S.depthN = (S.depthN or 0) + 1
    end
    S.di, S.dSent = S.di + 1, nil
end
function S.GoodsDone()
    S.running = false
    local log = ForeverQuantDB.wave
    if ForeverQuantWire and ForeverQuantWire.Send then      -- 不等重载：画成数据条让电脑端直接读走
        local t, rows = ForeverQuantDB.waveAt or 0, {}
        for _, i in pairs(S.wline or {}) do
            local id, low, qty, q0, d20, d200 = string.match(log[i] or "", "^#WAVE|%d+|(%d+)|(%d+)|(%d+)|(%d+)|(%d+)|(%d+)$")
            if id then rows[#rows + 1] = (q0 == "0") and (id .. "," .. low .. "," .. qty) or table.concat({ id, low, qty, q0, d20, d200 }, ",") end
        end
        if #rows > 0 then pcall(ForeverQuantWire.Send, "WAVE", t .. "\n" .. table.concat(rows, "\n"), { replace = true }) end
    end
    if #log > WAVE_KEEP then
        local new = {}
        for i = #log - WAVE_KEEP + 1, #log do new[#new + 1] = log[i] end
        ForeverQuantDB.wave = new
    end
    Say(string.format("大宗货行情已记：%d 种，其中 %d 种看了挂单明细。半小时后再记一次；已经发给电脑端了。", S.wn or 0, S.depthN or 0))
    S.depthN = nil
end
-- 拍卖行开着、别的扫描没在跑时，每半小时自己记一次
local wf, wNext = CreateFrame("Frame"), 0
wf:SetScript("OnUpdate", function()
    local now = GetTime()
    if now < wNext then return end
    wNext = now + 5
    if not ForeverQuantDB or S.running or not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then return end
    -- S.goodsWanted：你在「大宗套利」页点了"更新行情"，不等半小时，排在手头这一步后面马上扫
    local every = (ForeverQuantGoods and ForeverQuantGoods.On()) and 600 or WAVE_EVERY      -- 开着大宗捡漏：10 分钟扫一次（标错的单子留不了多久）
    if not S.goodsWanted and (ForeverQuantDB.waveOff or time() - (ForeverQuantDB.waveAt or 0) < every) then return end
    local T = ForeverQuantTrade
    if T and T.state and T.state ~= "idle" then return end                 -- 正在买东西：等它买完
    if S.StartGoods() then S.goodsWanted = nil end
end)

function S.Stop()
    if not S.running then return end
    if S.mode ~= "full" then S.running = false else Write("partial") end
end

do
-- 像素通道：插件不能写文件、不能联网，但可以在屏幕角落画色块，电脑端截图读回来。
-- （放在这个文件里而不是单独一个文件：游戏只在启动时认新文件，重载界面不认。）
-- 目前只有第一步——颜色校准（/fq cal）：画一张已知的色卡，电脑端 tools/wire_cal.py 读回来，
-- 看每个颜色通道能稳定分辨多少档、色块最小能做到几个像素，再据此定正式传数据时每块装多少。
-- 色卡布局（单位是屏幕物理像素，左上角在游戏画面的 (48, 0)）必须和 wire_cal.py 里的 LAYOUT 一致。
local W = {}
ForeverQuantWire = W
local X0, COLS = 48, 64

local function Rand(seed)                    -- 两边都能精确复现的小随机数（Lua 5.1 的数是双精度，乘积不能超过 2^53）
    local x = seed
    return function() x = (x * 75 + 74) % 65537; return x % 256 end
end

-- WIRE-BEGIN  像素通道发送端：插件 → 电脑的通用消息通道（ForeverQuantWire.Send，用法见下面 W.Send 上方的说明）。
-- 这一段只管"把一段文本可靠地送出去"，不关心内容；布局常数、帧格式必须和电脑端 ~/wow-fisher/wire.py 一致（那边有完整的协议说明）。
-- 左上角原有的几个信号块（按键请求、钓鱼请求、状态）是另一回事：它们是要电脑立刻反应的实时状态，不是消息，没有搬进来。
local WPAD, WX0, WHEAD, WFRAME_SEC = 4, 64, 16, 0.4
local WFINDER = { 1, 0, 1, 1, 1, 0, 1 }
-- 两种规格：small 平时用（格子大、容错好，一帧约 5.7 KB）；bulk 给全量扫描这种近 1 MB 的大消息（格子小、面积大，一帧约 48 KB）。
local WPROF = {
    small = { cols = 128, rows = 16, cell = 4 },
    bulk = { cols = 256, rows = 64, cell = 3 },       -- 校准时 1 像素的格子也读得准，这里保守用 3 像素
}
local function Adler(s)
    local a, b = 1, 0
    for i = 1, #s do
        a = (a + string.byte(s, i)) % 65521
        b = (b + a) % 65521
    end
    return b * 65536 + a
end
local function Bits() return (ForeverQuantDB and ForeverQuantDB.wireBits == 4) and 4 or 8 end
function W.Capacity(bits, prof)
    local p = WPROF[prof or "small"]
    local n = ((p.rows - 1) * p.cols - #WFINDER) * 3
    return (bits == 8 and n or math.floor(n / 2)) - WHEAD
end
function W.Frames(payload, msgid, bits, prof)       -- 一条消息 -> 若干帧（每帧是一个字节串：16 字节头 + 数据）
    local cap, out = W.Capacity(bits, prof), {}
    local count = math.max(1, math.ceil(#payload / cap))
    local total = #payload
    for i = 0, count - 1 do
        local ch = string.sub(payload, i * cap + 1, (i + 1) * cap)
        local head = string.char(70, 81, 1, i, count, math.floor(msgid / 256), msgid % 256, math.floor(#ch / 256), #ch % 256,
            math.floor(total / 65536) % 256, math.floor(total / 256) % 256, total % 256)
        local sum = Adler(head .. ch)
        out[#out + 1] = head .. string.char(math.floor(sum / 16777216) % 256, math.floor(sum / 65536) % 256, math.floor(sum / 256) % 256, sum % 256) .. ch
    end
    return out
end
W.strips = {}
local function Tick(self, dt)                        -- 两种规格的数据条共用：按节奏换帧，一条播完接下一条
    local q = W.playing
    if not q or q.strip ~= self then self:Hide() return end
    q.t = q.t + dt
    if q.t < WFRAME_SEC then return end
    q.t, q.shown = 0, q.shown + 1
    if q.shown >= q.plays then
        W.playing = table.remove(W.queue, 1)             -- 这条播完了：队列里还有就接着播下一条，没有就收起
        if not W.playing then self:Hide() return end
        W.Start(W.playing)
        return
    end
    W.Draw(q.frames[q.shown % #q.frames + 1], q.bits, q.prof)
end
local function Strip(prof)                           -- 数据条的框和所有小格，第一次用的时候才建
    if W.strips[prof] then return W.strips[prof] end
    local p = WPROF[prof]
    local f = CreateFrame("Frame", "ForeverQuantWireStrip" .. prof, UIParent)
    local _, physH = GetPhysicalScreenSize()
    f:SetScale((768 / physH) / UIParent:GetEffectiveScale())        -- 框里 1 个单位 = 屏幕上 1 个像素
    f:SetFrameStrata("TOOLTIP"); f:SetFrameLevel(190)
    f:SetPoint("TOPLEFT", UIParent, "TOPLEFT", WX0, 0)
    f:SetSize(p.cols * p.cell + 2 * WPAD, p.rows * p.cell + 2 * WPAD)
    local bg = f:CreateTexture(nil, "BACKGROUND"); bg:SetAllPoints(); bg:SetColorTexture(0, 0, 0, 1)
    local function Cell(r, c)
        local t = f:CreateTexture(nil, "OVERLAY")
        t:SetSize(p.cell, p.cell); t:SetPoint("TOPLEFT", f, "TOPLEFT", WPAD + c * p.cell, -(WPAD + r * p.cell))
        return t
    end
    for i, v in ipairs(WFINDER) do                   -- 定位行：左右各一个 白黑白白白黑白
        if v == 1 then
            Cell(0, i - 1):SetColorTexture(1, 1, 1, 1)
            Cell(0, p.cols - #WFINDER + i - 1):SetColorTexture(1, 1, 1, 1)
        end
    end
    f.cells = {}
    for r = 1, p.rows - 1 do
        for c = 0, p.cols - 1 do
            if not (r == 1 and c < #WFINDER) then f.cells[#f.cells + 1] = Cell(r, c) end       -- 第 1 行最左 7 格留黑
        end
    end
    f:Hide()
    f:SetScript("OnUpdate", Tick)
    W.strips[prof] = f
    return f
end
function W.Draw(frame, bits, prof)
    local cells, n = Strip(prof or "small").cells, #frame
    if bits == 8 then
        for i, t in ipairs(cells) do
            local j = (i - 1) * 3
            if j < n then
                local r, g, b = string.byte(frame, j + 1, j + 3)
                t:SetColorTexture(r / 255, (g or 0) / 255, (b or 0) / 255, 1)
            elseif t.used ~= false then
                t:SetColorTexture(0, 0, 0, 1)
            end
            t.used = j < n                           -- 上一帧就是黑的空格不用重涂（最后一帧往往大半是空的）
        end
    else                                             -- 4 位模式：一个字节拆成两个半字节，每格三个，每个通道只用 16 档（0、17、34…255）
        local function Nib(k)                        -- 第 k 个半字节（从 0 数）
            local byte = string.byte(frame, math.floor(k / 2) + 1)
            if not byte then return 0 end
            return (k % 2 == 0) and math.floor(byte / 16) or (byte % 16)
        end
        for i, t in ipairs(cells) do
            local k = (i - 1) * 3
            if k < n * 2 then t:SetColorTexture(Nib(k) / 15, Nib(k + 1) / 15, Nib(k + 2) / 15, 1) else t:SetColorTexture(0, 0, 0, 1) end
            t.used = true
        end
    end
end
function W.Start(item)                               -- 开始播一条：切到它那种规格的数据条
    for name, f in pairs(W.strips) do if name ~= item.prof then f:Hide() end end
    local f = Strip(item.prof)
    item.strip = f
    W.Draw(item.frames[1], item.bits, item.prof)
    f:Show()
end
-- 对外只有这一个入口。插件里任何想"不等重载就让电脑知道"的东西都走这里：
--   ForeverQuantWire.Send(kind, text [, { replace = true }])
--   kind  消息类型，大写字母，电脑端按它分发（quant/inbox.py 里登记了谁来收）。新加一种类型：这边 Send，那边登记一个处理函数，传输不用动。
--   text  正文，任意文本（含换行），长了自动分帧。
--   replace  队列里还没播的同类型消息作废，只留这条最新的（适合"当前状态"这种只有最新才有用的）。
-- 消息排队一条条播：数据条在左上角闪几秒，每条循环播至少 4 遍、至少 6 秒。每条带类型内的流水号和发送时间，电脑端能看出漏没漏。
-- 这是单向的，游戏里不知道电脑端收没收到；重要的东西照样要存盘，电脑端两头都收到时自己去重。
W.queue = {}
function W.Send(kind, text, opts)
    if ForeverQuantDB and ForeverQuantDB.wireOff then return 0 end
    local bits = Bits()
    local seqs = ForeverQuantDB and ForeverQuantDB.wireSeq
    if ForeverQuantDB and not seqs then seqs = {}; ForeverQuantDB.wireSeq = seqs end
    local seq = ((seqs and seqs[kind]) or 0) + 1
    if seqs then seqs[kind] = seq end
    local payload = kind .. "|" .. seq .. "|" .. time() .. "\n" .. text
    local prof = (#payload > 4 * W.Capacity(bits, "small")) and "bulk" or "small"        -- 小条要播 4 帧以上的，换大容量的
    local frames = W.Frames(payload, math.random(0, 65535), bits, prof)
    local plays = math.max(#frames * 4, math.ceil(6 / WFRAME_SEC))       -- 每条循环播至少 4 遍、至少 6 秒
    local item = { kind = kind, frames = frames, bits = bits, prof = prof, t = 0, shown = 0, plays = plays }
    if #payload < 200000 then W.last = { kind = kind, text = text } end
    if opts and opts.replace then
        for i = #W.queue, 1, -1 do if W.queue[i].kind == kind then table.remove(W.queue, i) end end
    end
    if W.playing then
        W.queue[#W.queue + 1] = item
    else
        W.playing = item
        W.Start(item)
    end
    return #frames
end
function W.Pending() return (W.playing and 1 or 0) + #W.queue end       -- 还有几条没播完
function W.Showing() local q = W.playing return q and q.strip and q.strip:IsShown() and q.strip or nil end
-- 零碎的小东西（一笔流水、一条操作日志）不值得每条单独发：先攒着，2 秒内没有新的再一起发一条消息。
--   ForeverQuantWire.Note(kind, line)
W.notes = {}
function W.Note(kind, line)
    if ForeverQuantDB and ForeverQuantDB.wireOff then return end
    local n = W.notes[kind]
    if not n then n = { lines = {} }; W.notes[kind] = n end
    n.lines[#n.lines + 1] = line
    n.due = GetTime() + 2
end
function W.Flush(force)
    local now = GetTime()
    for kind, n in pairs(W.notes) do
        if force or now >= n.due then
            W.notes[kind] = nil
            W.Send(kind, table.concat(n.lines, "\n"))
        end
    end
end
do
    local f, acc = CreateFrame("Frame"), 0
    f:SetScript("OnUpdate", function(_, dt)
        acc = acc + dt
        if acc < 0.5 then return end
        acc = 0
        if next(W.notes) then
            local okw = pcall(W.Flush)
            if not okw then W.notes = {} end         -- 发送出了岔子：这批不发了（存盘里都有），别每半秒报一次错
        end
    end)
end
function W.Command(arg)                              -- /fq wire [4|8|off|on|test]
    if arg == "4" or arg == "8" then
        ForeverQuantDB.wireBits = tonumber(arg)
        Say("像素通道改用 " .. arg .. " 位模式" .. (arg == "4" and "（每个颜色只用 16 档，颜色读不准时用；一帧装的少一半）。" or "（默认）。"))
    elseif arg == "off" or arg == "on" then
        ForeverQuantDB.wireOff = (arg == "off") or nil
        if arg == "off" then W.queue, W.playing, W.notes = {}, nil, {} end
        Say(arg == "off" and "像素通道已关：扫到的行情只在重载界面时写到电脑上。" or "像素通道已开。")
    elseif arg == "big" then                         -- 大容量规格的测试：约 300 KB，和一次全量扫描一个量级
        local lines = {}
        for i = 1, 9000 do lines[i] = "测试行 " .. i .. " " .. string.rep("y", i % 29) end
        Say("像素通道大容量测试：发一条 " .. W.Send("TEST", table.concat(lines, "\n")) .. " 帧的消息，左上角会闪十来秒。")
    elseif arg == "test" then
        local lines = {}
        for i = 1, 400 do lines[i] = "测试行 " .. i .. " " .. string.rep("x", i % 23) end
        Say("像素通道测试：发一条 " .. W.Send("TEST", table.concat(lines, "\n")) .. " 帧的消息，左上角会闪几秒。")
    elseif W.last then
        Say("像素通道：把上一条 " .. W.last.kind .. " 再发一遍（" .. W.Send(W.last.kind, W.last.text) .. " 帧）。")
    else
        Say("像素通道：还没有发过东西。/fq wire test 发一条测试（/fq wire big 发大的）；/fq wire 4 | 8 换编码；/fq wire off | on 开关。")
    end
end
-- WIRE-END

function W.Cal()
    if W.card then
        if W.card:IsShown() then W.card:Hide(); print("|cff55ccffFQ|r 色卡已收起。") else W.card:Show() end
        return
    end
    local f = CreateFrame("Frame", "ForeverQuantWireCard", UIParent)
    local _, physH = GetPhysicalScreenSize()
    f:SetScale((768 / physH) / UIParent:GetEffectiveScale())        -- 这样框里的 1 个单位正好是屏幕上 1 个像素
    f:SetFrameStrata("TOOLTIP"); f:SetFrameLevel(200)
    f:SetPoint("TOPLEFT", UIParent, "TOPLEFT", X0, 0)
    f:SetSize(COLS * 8, 220)
    local bg = f:CreateTexture(nil, "BACKGROUND"); bg:SetAllPoints(); bg:SetColorTexture(0, 0, 0, 1)
    local n = 0
    local function Block(x, y, size, r, g, b)
        local t = f:CreateTexture(nil, "OVERLAY")
        t:SetSize(size, size); t:SetPoint("TOPLEFT", f, "TOPLEFT", x, -y)
        t:SetColorTexture(r / 255, g / 255, b / 255, 1)
        n = n + 1
    end
    local y = 0
    -- A：三个通道各自的 0..255 色阶，8 像素方块，每行 64 个
    for ch = 1, 3 do
        for v = 0, 255 do
            Block((v % COLS) * 8, y + math.floor(v / COLS) * 8, 8, ch == 1 and v or 0, ch == 2 and v or 0, ch == 3 and v or 0)
        end
        y = y + 32
    end
    -- B：256 个三通道都随机的颜色，8 像素方块
    local rnd = Rand(1)
    for i = 0, 255 do Block((i % COLS) * 8, y + math.floor(i / COLS) * 8, 8, rnd(), rnd(), rnd()) end
    y = y + 32
    -- C：越来越小的方块（6、4、3、2、1 像素），每种两行、每行 64 个随机色，看最小能用到多小
    for si, size in ipairs({ 6, 4, 3, 2, 1 }) do
        local r2 = Rand(100 + si)
        for row = 0, 1 do
            for i = 0, COLS - 1 do Block(i * size, y + row * size, size, r2(), r2(), r2()) end
        end
        y = y + size * 2 + 2
    end
    W.card = f
    local w, h = GetPhysicalScreenSize()
    print(string.format("|cff55ccffFQ|r 色卡已画在左上角（%d 块，屏幕 %dx%d，界面缩放 %.3f）。别挡住它，跟 Claude 说一声；再输一次 /fq cal 收起。",
        n, w, h, UIParent:GetEffectiveScale()))
end
end


-- GOODS-BEGIN  大宗捡漏：大宗货里明显标错价的那几件，自动买下来、按正常价挂回去。默认关，「大宗套利」页右下角单独一个开关。
-- 只做确定性高的一种情况，宁可少做：
--   1 每次大宗货扫描看挂单明细时顺手判断（G.Plan）：最便宜的那一小批（不超过 100 件）比"第 200 件所在的价位"便宜四成以上，
--     而且买下来之后按"剩下的最低价 - 1 铜"挂出去，扣掉抽成还净赚三成以上。一路缓缓走低的阶梯价不算（那是行情，不是标错）。
--   2 电脑端的模型要认得这件货、结论不超过 6 小时、没在跌势里，而且那个"正常价位"和平时价对得上（0.7~1.6 倍）。
--   3 花钱有三道上限：单次不超过 perBuy（默认 5 金），压在手里没卖掉的合计不超过 budget（默认 20 金），身上至少留 1 金。
--   4 买断低价段（G.Sweep，2026-11-16 加的）：见 G.Sweep 上面的说明。不看电脑端模型、跌势里也做；同样受三道上限管。
--     压货上限现在把"挂出去还没卖掉的"也算进去（按挂了 8 小时到期，或者扫描时看到自己的挂单变少来减）。
-- 买和挂都要真实按键：先向游戏要报价，报价和预期对得上才亮信号请电脑端按动作键确认；对不上（被人抢了）就取消。
-- 买到的货走邮箱，你取回背包后才会挂。只挂这次买的件数：背包里原来就有的同种货不动（按买之前的数量算）。
-- 2026-11-14 写成时这个客户端的商品购买 / 上架接口还没实测过，所有调用都包了保护：哪一步报错就整体停手（G.broken），不影响别的功能。
do
    local G = { state = "idle", queue = {} }
    ForeverQuantGoods = G
    local CUT, CHEAP, MAX_CHEAP_QTY, WALL_AT, MIN_NET, MIN_PROFIT = 0.05, 0.6, 100, 200, 0.30, 1000
    local function Say(msg) print("|cff55ccffFQ|r |cffffd200大宗捡漏|r " .. msg) end
    local function Coin(c)
        c = math.floor(c or 0)
        local g, s, k = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
        if g > 0 then return string.format("%dg%ds", g, s) end
        if s > 0 then return k > 0 and string.format("%ds%dc", s, k) or (s .. "s") end
        return k .. "c"
    end
    function G.Cfg()
        ForeverQuantDB.goods = ForeverQuantDB.goods or {}
        local c = ForeverQuantDB.goods
        if not c.v2 then c.v2, c.budget, c.perBuy = true, 1000000, 400000 end       -- 2026-11-16 玩家定的：压货上限 100 金，单次 40 金
        c.budget, c.perBuy, c.lots, c.posted = c.budget or 1000000, c.perBuy or 400000, c.lots or {}, c.posted or {}
        return c
    end
    function G.On() return ForeverQuantDB and ForeverQuantDB.goods and ForeverQuantDB.goods.on and not G.broken or false end
    function G.Held()                                   -- 买了还没挂出去的货，压着多少钱
        local sum = 0
        for _, lot in ipairs(G.Cfg().lots) do sum = sum + (lot.cost or 0) end
        return sum + G.Listed()
    end
    function G.Listed(id, ownQty)                       -- 挂出去还没卖掉的压着多少钱。挂满 8 小时算到期；给了 id 和扫到的自己挂单件数，就按它核减
        local posted, sum, left = G.Cfg().posted, 0, ownQty
        for i = #posted, 1, -1 do
            local e = posted[i]
            if time() - (e.t or 0) > 8 * 3600 then table.remove(posted, i)
            elseif left and e.id == id then
                local keep = math.min(e.qty, left)
                left = left - keep
                if keep <= 0 then table.remove(posted, i) else e.cost, e.qty = e.cost * keep / e.qty, keep end
            end
        end
        for _, e in ipairs(posted) do sum = sum + (e.cost or 0) end
        return math.floor(sum)
    end
    function G.Model(id)                                -- 电脑端对这件货的结论（Recommendations.lua 里的 wave 段）
        local w = ForeverQuantRecommendations and ForeverQuantRecommendations.wave
        for _, r in ipairs(w and w.items or {}) do
            if r.item_id == id then return r, w.at end
        end
    end
    -- 纯判断，不碰游戏接口。tiers：挂单从便宜到贵 { { price = 单价, qty = 件数 }, ... }；model：电脑端的那一行；
    -- lim：{ afford = 这次最多花多少, age = 电脑端结论多少秒前算的 }。返回计划，或者 nil 加一句为什么不做。
    function G.Plan(id, tiers, model, lim)
        if not model then return nil, "电脑端的模型里没有这件货" end
        if (lim.age or 0) > 6 * 3600 then return nil, "电脑端的结论太旧" end
        if (model.trend or 0) < -0.10 then return nil, "在跌势里" end
        local cum, wall = 0, nil
        for _, t in ipairs(tiers) do
            cum = cum + t.qty
            if cum >= WALL_AT then wall = t.price break end
        end
        if not wall then return nil, "挂单不到 " .. WALL_AT .. " 件，看不出正常价位" end
        if wall < model.level * 0.7 or wall > model.level * 1.6 then return nil, "现在的价位和平时价对不上" end
        local cheapQty, cheapCost, nextp = 0, 0, nil
        for _, t in ipairs(tiers) do
            if t.price <= wall * CHEAP then cheapQty, cheapCost = cheapQty + t.qty, cheapCost + t.qty * t.price else nextp = t.price break end
        end
        if cheapQty == 0 then return nil, "没有明显便宜的" end
        if cheapQty > MAX_CHEAP_QTY then return nil, "便宜的有 " .. cheapQty .. " 件，像是真跌不是标错" end
        local sell = nextp - 1
        local qty, cost = 0, 0
        for _, t in ipairs(tiers) do                    -- 从最便宜的买起，买到钱的上限为止
            if t.price > wall * CHEAP then break end
            local n = math.min(t.qty, math.floor(((lim.afford or 0) - cost) / t.price))
            if n <= 0 then break end
            qty, cost = qty + n, cost + n * t.price
            if n < t.qty then break end
        end
        if qty == 0 then return nil, "钱的上限不够买一件" end
        local net = math.floor(sell * (1 - CUT)) * qty - cost
        if net < cost * MIN_NET then return nil, "按剩下的最低价挂，扣抽成赚不到三成" end
        if net < MIN_PROFIT then return nil, "总共赚不到 10 银，不值得" end
        return { id = id, qty = qty, cost = cost, sell = sell, wall = wall, net = net }
    end
    -- 买断低价段（玩家 2026-11-16 手动拿纯水之球做成过：40 银以下 42 个全买，挂 50 银）。
    -- 找一个"厚价位"当靠山：从某一档起、往上 5% 以内合计至少 15 件（或者那一档就是我们自己挂的）。把它下面的全买断，挂在它下面 1 铜
    -- （靠的是我们自己的挂单就挂同价）。要求：
    --   · 买的货主体够低：单价不超过挂价的八成。夹在中间、没那么低的零星货也一起买掉，但件数不超过主体的 15%（最少允许 5 件）；
    --   · 整段必须买得起（买一半没用，剩下的便宜货还压在我们前面）；
    --   · 扣抽成净赚三成以上、至少 30 银；
    --   · 挂价不超过这件货最近一天的平时价（lim.typical：我们自己每十分钟扫到的最低价的中位数，G.Typical）。
    --     上面那个"厚价位"可能只是一堆没人买的高价挂单（2026-11-16 的 Frilled Lichen：一天都在 25 银成交，70 银挂着 38 件），
    --     不拿真实行情卡一下，就会把正常价的货当成"低价段"整段买下来。厚价位比平时价高时，按平时价挂、按平时价算够不够低。
    --     没有足够的历史（不到 12 次扫描）不做。
    -- 有好几个厚价位都满足时取净赚最多的那个——低价段量够大时，会连上面零星的货一起买掉，把价提到更高、更厚的那一档。
    -- 不看电脑端模型，也不管是不是跌势：只看这一刻的挂单。自己挂单所在的档不买（买不了），最多拿它当靠山。
    local SW = { low = 0.8, thick = 15, band = 1.05, spare = 0.15, spareMin = 5, minProfit = 3000 }
    function G.Sweep(id, tiers, lim)
        local n, best, why, ownAt = #tiers, nil, nil, nil
        for i, t in ipairs(tiers) do if (t.own or 0) > 0 then ownAt = i break end end
        if ownAt == 1 then return nil, "最便宜的就是我们自己挂的" end
        if not lim.typical then return nil, "这件货扫到的次数还不够，不知道平时价" end
        local qty, cost = 0, 0
        for j = 2, (ownAt or n) do
            qty, cost = qty + tiers[j - 1].qty, cost + tiers[j - 1].qty * tiers[j - 1].price
            local wall, mine, thick = tiers[j].price, ownAt == j, 0
            for k = j, n do
                if tiers[k].price > wall * SW.band then break end
                thick = thick + tiers[k].qty
            end
            if mine or thick >= SW.thick then
                local sell, lowQ, spareQ = math.min(mine and wall or wall - 1, lim.typical), 0, 0
                for k = 1, j - 1 do
                    if tiers[k].price <= sell * SW.low then lowQ = lowQ + tiers[k].qty else spareQ = spareQ + tiers[k].qty end
                end
                local net, bad = math.floor(sell * (1 - CUT)) * qty - cost, nil
                if lowQ == 0 then bad = "没有够低的一段（要比上面的厚价位便宜两成以上）"
                elseif spareQ > math.max(SW.spareMin, lowQ * SW.spare) then bad = "低价段和厚价位之间夹的货太多，是阶梯不是断层"
                elseif cost > (lim.afford or 0) then bad = "钱的上限不够把这一段买断（要 " .. Coin(cost) .. "）"
                elseif net < cost * MIN_NET then bad = "买断后挂在厚价位下面，扣抽成赚不到三成"
                elseif net < SW.minProfit then bad = "总共赚不到 30 银，不值得"
                elseif not best or net > best.net then
                    best = { id = id, qty = qty, cost = cost, sell = sell, wall = wall, net = net, sweep = true }
                end
                why = why or bad
            end
        end
        if best then return best end
        return nil, why or "上面没有够厚的价位可以靠"
    end
    -- 一件货最近一天的平时价：我们自己扫到的最低价（ForeverQuantDB.wave，每十分钟一行）的中位数。每轮扫描只翻一遍记录。
    function G.Typical(id)
        local at = ForeverQuantDB.waveAt or 0
        if not G.hist or G.histAt ~= at then
            G.hist, G.histAt = {}, at
            local from = time() - 86400
            for _, line in ipairs(ForeverQuantDB.wave or {}) do
                local t, i, low = string.match(line, "^#WAVE|(%d+)|(%d+)|(%d+)")
                if t and tonumber(t) >= from then
                    i = tonumber(i)
                    G.hist[i] = G.hist[i] or { seq = {} }
                    table.insert(G.hist[i], tonumber(low))
                    table.insert(G.hist[i].seq, { t = tonumber(t), low = tonumber(low) })       -- 按时间的原样留一份，看跌势用
                end
            end
        end
        local h = G.hist[id]
        if not h or #h < 12 then return nil end
        if not h.sorted then table.sort(h) h.sorted = true end
        return h[math.ceil(#h / 2)]
    end
    -- 这件货是不是在跌：最新这一次扫描之前的一小时里，最低价的中位数已经不到平时价的 95%。
    -- 便宜分两种：一直在平时价附近、这次突然冒出一批便宜的 = 有人砸了一小批，买断了价会回去；
    -- 已经便宜了一阵（还越来越多人挂）= 价格本身在往下走，"平时价"是过去的事，照它买就是接飞刀。
    -- 2026-11-17 的教训：地精火箭燃油 61s → 56s → 54s 慢慢滑了一小时后跳到 30s，看着是平时价的一半，35s 均价收了 89 件，五小时后只值 16s。
    -- 拿当天的扫描记录回测（386 次"比平时价低两成以上"）：不分的话之后四小时回到平时价九成的只有 39%；
    -- 只留"之前一小时还在平时价附近"的，回到九成的是 62%，亏的比例从 43% 降到 17% 上下。只有一天的数据，门槛以后要再核。
    -- 返回 在跌吗, 之前一小时的中位价, 平时价
    G.FALL = 0.95
    function G.Falling(id)
        local typ = G.Typical(id)
        local h = G.hist and G.hist[id]
        local seq = h and h.seq
        if not typ or not seq or #seq < 4 then return false end
        if not h.seqSorted then table.sort(seq, function(a, b) return a.t < b.t end) h.seqSorted = true end
        local last, rec = seq[#seq].t, {}
        for k = #seq - 1, 1, -1 do
            if last - seq[k].t > 3600 then break end
            rec[#rec + 1] = seq[k].low
        end
        if #rec < 3 then return false end
        table.sort(rec)
        local med = rec[math.ceil(#rec / 2)]
        return med < typ * G.FALL, med, typ
    end
    -- ---- 给「大宗套利」页用的三样：估值、挂单分段、点一段手动收 ----
    -- 估计当下价值：最近一天我们自己扫到的最低价的中位数；在跌的货改用之前一小时的中位价（仍然可能偏高，所以另外标"在跌"）；
    -- 扫得还不够多就用电脑端模型的平时价。返回 价值, 来源说明, 在跌吗
    function G.Value(id)
        local v = G.Typical(id)
        local fall, rec = G.Falling(id)
        if fall then return rec, string.format("价格在跌：用的是之前一小时的中位价（最近一天的中位数是 %s，已经回不去了）", Coin(v)), true end
        if v then return v, "最近一天扫到的最低价的中位数" end
        local m = G.Model(id)
        if m and (m.level or 0) > 0 then return math.floor(m.level), "电脑端算的平时价（游戏里扫的次数还不够）" end
    end
    -- 把一档档挂单并成段：价格在这一段起始价 5% 以内的算同一段。每段记：起止价、件数、花费、从最便宜买到这一段为止的累计件数和花费、
    -- 里面有几件是我们自己的。最多 6 段。
    function G.Segments(tiers)
        local segs, cumQ, cumC = {}, 0, 0
        for _, t in ipairs(tiers or {}) do
            local sg = segs[#segs]
            if not sg or t.price > sg.lo * 1.05 then
                if #segs >= 6 then break end
                sg = { lo = t.price, hi = t.price, qty = 0, cost = 0, own = 0 }
                segs[#segs + 1] = sg
            end
            sg.hi, sg.qty, sg.cost, sg.own = t.price, sg.qty + t.qty, sg.cost + t.qty * t.price, sg.own + (t.own or 0)
            cumQ, cumC = cumQ + t.qty, cumC + t.qty * t.price
            sg.cumQty, sg.cumCost = cumQ, cumC
        end
        for i, sg in ipairs(segs) do sg.next = segs[i + 1] and segs[i + 1].lo or nil end
        return segs
    end
    -- 读游戏里这件货现在的挂单（刚查完才有）：从便宜到贵并成一档档，看够 200 件为止
    function G.ReadTiers(id)
        local tiers, seen = {}, 0
        for i = 1, (C_AuctionHouse.GetNumCommoditySearchResults(id) or 0) do
            local r = C_AuctionHouse.GetCommoditySearchResultInfo(id, i)
            if r and (r.unitPrice or 0) > 0 and (r.quantity or 0) > 0 then
                if seen >= 200 and tiers[#tiers].price ~= r.unitPrice then break end
                if #tiers > 0 and tiers[#tiers].price == r.unitPrice then tiers[#tiers].qty = tiers[#tiers].qty + r.quantity
                else tiers[#tiers + 1] = { price = r.unitPrice, qty = r.quantity } end
                if r.numOwnerItems ~= nil then tiers[#tiers].own = (tiers[#tiers].own or 0) + (r.numOwnerItems or 0) end
                seen = seen + r.quantity
            end
        end
        return tiers
    end
    -- 单独查一件货现在的挂单（不用等整轮扫描）。查到后更新这件货的现价和分段，再调 cb(挂单)；查不到调 cb(nil, 原因)。
    -- 买之前也先走这一步：游戏的报价接口要求这件货的挂单是刚查过的（2026-11-17 实测：不先查，报价一直不回来）。
    function G.Refresh(id, cb)
        if G.look then return nil, "正在查另一件货，等一两秒" end
        if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then return nil, "先打开拍卖行" end
        G.look = { id = id, cb = cb, since = GetTime() }
        return true
    end
    local function LookDone(tiers, why)
        local lk = G.look
        G.look = nil
        if tiers and #tiers > 0 then
            ForeverQuantDB.waveLast = ForeverQuantDB.waveLast or {}
            local w = ForeverQuantDB.waveLast[lk.id] or {}
            ForeverQuantDB.waveLast[lk.id] = w
            local total = 0
            for _, t in ipairs(tiers) do total = total + t.qty end
            w.t, w.min, w.q0, w.qty, w.other, w.tiers = time(), tiers[1].price, tiers[1].qty, math.max(w.qty or 0, total), nil, {}
            for i = 1, math.min(#tiers, 40) do w.tiers[i] = tiers[i] end
            for _, t in ipairs(tiers) do if t.own ~= nil and t.qty > t.own then w.other = t.price break end end
        elseif tiers then tiers, why = nil, "这件货现在没有挂单" end
        if lk.cb then lk.cb(tiers, why) end
    end
    -- 手动收：从最便宜的一直买到第 k 段为止（你在页面上点的）。不受单次 / 压货上限管（那两道是给自动买的），只看身上的钱（留 1 金）；
    -- 照样先要报价，报价和页面上算的对不上（挂单变了）就取消。买到后和自动买的一样：取回背包，到了卖点才挂（捡漏开关要开着才会自动挂）。
    -- 返回 true，或者 nil 加一句为什么不行。
    function G.Take(id, k)
        if G.broken then return nil, "大宗买卖之前出过错停手了，点一下「大宗捡漏」开关重新打开" end
        if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then return nil, "先打开拍卖行" end
        local w = ForeverQuantDB.waveLast and ForeverQuantDB.waveLast[id]
        local sg = w and G.Segments(w.tiers)[k]
        if not sg then return nil, "没有这一段的挂单明细，先点「扫描存盘」" end
        for i = 1, k do if G.Segments(w.tiers)[i].own > 0 then return nil, "这几段里有我们自己挂的货，买不了自己的" end end
        for _, lot in ipairs(G.Cfg().lots) do if lot.id == id then return nil, "这种货上一批还没挂出去，等它挂出去再收" end end
        for _, p in ipairs(G.queue) do if p.id == id then return nil, "这种货已经在排队买了" end end
        if G.cur and G.cur.id == id then return nil, "这种货正在买" end
        if sg.cumCost > (GetMoney() or 0) - 10000 then return nil, "钱不够（要 " .. Coin(sg.cumCost) .. "，身上留 1 金）" end
        local name = (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) or ("物品" .. id)
        local val = G.Value(id)                                 -- 挂价不超过估值：上面那一段可能只是一两件挂得离谱的
        local sell = sg.next and sg.next - 1 or (val or sg.hi)
        if val and sell > val then sell = val end
        table.insert(G.queue, 1, { id = id, name = name, qty = sg.cumQty, cost = sg.cumCost, sell = sell, wall = sg.next or sell, net = 0, manual = true })
        Say(string.format("手动收 %s：%d 件共 %s，排队买入。", name, sg.cumQty, Coin(sg.cumCost)))
        return true
    end
    -- 扫描读到一件货的挂单明细时调（Scan.lua 的 S.GoodsDepth）
    function G.Consider(id, tiers)
        if not G.On() then return end
        local cfg = G.Cfg()
        if tiers[1] and tiers[1].own ~= nil then                                       -- 客户端告诉我们哪些是自己挂的：顺手核一下还挂着几件
            local own = 0
            for _, t in ipairs(tiers) do own = own + (t.own or 0) end
            G.Listed(id, own)
        end
        -- 这件货手里还有没挂出去的：等它挂出去再买下一批（挂的时候按"背包里比买之前多出来的"认货，两批混在一起就认不清了）
        for _, lot in ipairs(cfg.lots) do if lot.id == id then return end end
        for _, p in ipairs(G.queue) do if p.id == id then return end end
        if G.cur and G.cur.id == id then return end
        local model, at = G.Model(id)
        -- 流拍惩罚（Core.lua 的 Trade.Flop）：这种货最近流拍比卖出多两次以上，就不算"确定性高"了，不买
        local T, nm = ForeverQuantTrade, C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)
        local ok, f, _, ex, sold = pcall(function() return T.Flop(nm) end)
        if ok and f then
            G.lastWhy = G.lastWhy or {}
            G.lastWhy[id] = string.format("最近流拍 %d 次、只卖出 %d 次，先不碰", ex, sold)
            return
        end
        local queued = 0
        for _, p in ipairs(G.queue) do queued = queued + p.cost end
        local afford = math.min(cfg.perBuy, cfg.budget - G.Held() - queued, (GetMoney() or 0) - 10000 - queued)
        local plan, why = G.Plan(id, tiers, model, { afford = afford, age = time() - (at or 0) })
        if not plan then
            local why2
            if G.Falling(id) then why2 = "价格在跌（之前一小时就已经低于平时价），便宜是因为在跌，不买断"
            else plan, why2 = G.Sweep(id, tiers, { afford = afford, typical = G.Typical(id) }) end
            if not plan then why = why .. "；买断：" .. why2 end
        end
        if not plan then
            G.lastWhy = G.lastWhy or {}
            G.lastWhy[id] = why
            -- 没买的原因连同当时最便宜的几档挂单送到电脑（python -m quant goods 汇总），用来看规则卡在哪、差多远
            local cum, wall, show = 0, 0, {}
            for i, t in ipairs(tiers) do
                cum = cum + t.qty
                if i <= 8 then show[i] = t.price .. ":" .. t.qty end
                if cum >= WALL_AT then wall = t.price break end
            end
            local line = table.concat({ id, why, wall, model and model.level or 0, table.concat(show, ",") }, "\t")
            pcall(function() ForeverQuantWire.Note("GOODS", line) end)
            return
        end
        plan.name = (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) or (model and model.name) or ("物品" .. id)
        G.queue[#G.queue + 1] = plan
        Say(string.format(plan.sweep and "买断低价段 %s：%d 件共 %s（上面的厚价位 %s），买下来按 %s 挂，扣抽成净赚约 %s。"
            or "发现标错价的 %s：%d 件共 %s（正常价位 %s），买下来按 %s 挂，扣抽成净赚约 %s。", plan.name, plan.qty, Coin(plan.cost),
            Coin(plan.wall), Coin(plan.sell), Coin(plan.net)))
    end
    local function Fail(what, err)                       -- 接口报错：整体停手，等人来看
        G.broken, G.state, G.cur, G.queue = true, "idle", nil, {}
        Say("|cffff4040" .. what .. "出错，已自动停手（其他功能不受影响）：|r" .. tostring(err))
    end
    local function Abort(why)
        pcall(C_AuctionHouse.CancelCommoditiesPurchase)
        if G.cur then Say(string.format("%s 这次不买了：%s。", G.cur.name or "?", why)) end
        G.state, G.cur = "idle", nil
    end
    -- 要电脑端按动作键吗。"发起购买（要报价）"也得在真实按键里做：2026-11-17 实测，从定时器里调会被游戏拦下来
    -- （提示"插件导致界面行为失效"），报价自然一直不回。所以买一笔要按两次键：一次要报价，一次确认。
    function G.Wanted() return G.state == "start" or G.state == "confirm" or G.state == "post" end
    local function BagSlot(id)
        for bag = 0, 4 do
            for slot = 1, (C_Container.GetContainerNumSlots(bag) or 0) do
                if C_Container.GetContainerItemID(bag, slot) == id then return bag, slot end
            end
        end
    end
    local function Count(id) return ((C_Item and C_Item.GetItemCount) or GetItemCount)(id) or 0 end
    -- 卖点（玩家 2026-11-16 定的）：不是货一到手就挂。现在挂（压别人最低价 1 铜）扣掉抽成能赚到"要求的利润"才算到了卖点，否则捂着。
    -- 要求的利润随捂的时间往下放，在等好价和周转之间取平衡：刚买时 30%，匀速降到 24 小时的 10%，再降到 48 小时的 5%，之后一直 5%。
    -- 所以买得够低的货（比如刚买断的低价段）当场就是卖点；买得不那么低的要等价回来，等得越久越肯让利，但不会自动亏本卖。
    -- 行情比计划的挂价高就按高的挂。返回 价格；或者 nil、现在挂能赚的比例、要求的比例。
    local HOLD = { start = 0.30, day = 0.10, floor = 0.05 }
    function G.Need(lot)
        local h = (time() - (lot.t or time())) / 3600
        if h <= 24 then return HOLD.start - (HOLD.start - HOLD.day) * h / 24 end
        if h <= 48 then return HOLD.day - (HOLD.day - HOLD.floor) * (h - 24) / 24 end
        return HOLD.floor
    end
    function G.PostPrice(lot)
        local p
        local w = ForeverQuantDB.waveLast and ForeverQuantDB.waveLast[lot.id]
        if w and time() - (w.t or 0) < 2400 then p = (w.other or w.min) - 1              -- 贴着现在别人的最低价挂
        elseif time() - (lot.t or 0) < 3600 then p = lot.sell                            -- 刚买的、手头没有新行情：按买的时候算好的价
        else return nil end                                                              -- 行情太旧：等下一轮扫描再说
        local margin, need = math.floor(p * (1 - CUT)) * lot.qty / lot.cost - 1, G.Need(lot)
        if margin < need - 1e-9 then return nil, margin, need end
        return p
    end
    function G.Act()                                     -- 只能在动作键（真实按键）的回调里调用
        local c = G.cur
        if G.state == "start" and c then
            local ok, err = pcall(C_AuctionHouse.StartCommoditiesPurchase, c.id, c.qty)
            if not ok then return Fail("发起购买", err) end
            G.state, G.since = "quote", GetTime()
        elseif G.state == "confirm" and c then
            c.base, c.money = Count(c.id), GetMoney()
            local ok, err = pcall(C_AuctionHouse.ConfirmCommoditiesPurchase, c.id, c.qty)
            if not ok then return Fail("确认购买", err) end
            G.state, G.since = "buying", GetTime()
        elseif G.state == "post" and c then
            local bag, slot = BagSlot(c.id)
            if not bag then G.state, G.cur = "idle", nil return end
            local ok, err = pcall(function()
                C_AuctionHouse.PostCommodity(ItemLocation:CreateFromBagAndSlot(bag, slot), 2, c.qty, c.price)
            end)
            if not ok then return Fail("上架", err) end
            c.before = Count(c.id)
            G.state, G.since = "posting", GetTime()
        end
    end
    local function Bought(total)
        local c, cfg = G.cur, G.Cfg()
        local cost = total or c.quote or c.cost
        cfg.lots[#cfg.lots + 1] = { id = c.id, name = c.name, qty = c.qty, cost = cost, sell = c.sell, t = time(), base = c.base or 0 }
        local w = ForeverQuantDB.waveLast and ForeverQuantDB.waveLast[c.id]              -- 比挂价便宜的刚被我们买光了：别再拿买之前的最低价去压自己的挂价
        if w and w.min <= c.sell then w.min, w.other = c.sell + 1, w.other and c.sell + 1 end
        Say(string.format("|cff40ff40买到|r %s ×%d，花了 %s。去邮箱取回来，会按 %s 一件自动挂出去。", c.name, c.qty, Coin(cost), Coin(c.sell)))
        G.state, G.cur = "idle", nil
    end
    local ev = CreateFrame("Frame")
    for _, e in ipairs({ "COMMODITY_PRICE_UPDATED", "COMMODITY_PRICE_UNAVAILABLE", "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED", "COMMODITY_SEARCH_RESULTS_UPDATED" }) do
        pcall(ev.RegisterEvent, ev, e)
    end
    ev:SetScript("OnEvent", function(_, event, unit, total)
        if event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
            if G.look and G.look.sent and unit == G.look.id then LookDone(G.ReadTiers(unit)) end
            return
        end
        if not G.cur then return end                     -- 不是我们发起的（你自己在手动买）：不管
        if event == "COMMODITY_PRICE_UPDATED" and G.state == "quote" then
            if (total or 0) <= 0 or total > G.cur.cost * 1.02 then return Abort("报价 " .. Coin(total) .. " 比预期的 " .. Coin(G.cur.cost) .. " 高，便宜的已经被人买走了") end
            G.cur.quote = total
            G.state, G.since = "confirm", GetTime()
        elseif event == "COMMODITY_PRICE_UNAVAILABLE" and (G.state == "quote" or G.state == "confirm") then
            Abort("拿不到报价")
        elseif event == "COMMODITY_PURCHASE_SUCCEEDED" and G.state == "buying" then
            Bought(G.cur.quote)
        elseif event == "COMMODITY_PURCHASE_FAILED" and G.state == "buying" then
            Say(string.format("%s 没买到（被人抢先了，或者钱不够）。", G.cur.name or "?"))
            G.state, G.cur = "idle", nil
        end
    end)
    local acc = 0
    ev:SetScript("OnUpdate", function(_, dt)
        acc = acc + dt
        if acc < 0.3 then return end
        acc = 0
        if not ForeverQuantDB or G.broken then return end
        local now, ahOpen = GetTime(), AuctionHouseFrame and AuctionHouseFrame:IsShown()
        if G.look then                                   -- 单独查一件货的挂单
            local lk, S = G.look, ForeverQuantScan
            if not ahOpen then LookDone(nil, "拍卖行关了")
            elseif not lk.sent then
                local ready = not C_AuctionHouse.IsThrottledMessageSystemReady or C_AuctionHouse.IsThrottledMessageSystemReady()
                if not (S and S.running) and ready then
                    lk.sent = now
                    local key = (G.keys and G.keys[lk.id]) or (C_AuctionHouse.MakeItemKey and C_AuctionHouse.MakeItemKey(lk.id)) or { itemID = lk.id }
                    if not pcall(C_AuctionHouse.SendSearchQuery, key, {}, false) then LookDone(nil, "查询发不出去") end
                elseif now - lk.since > 90 then LookDone(nil, "拍卖行一直在忙（在扫描？）") end
            elseif now - lk.sent > 5 then LookDone(nil, "没等到这件货的挂单") end
            return
        end
        if G.state == "quote" and now - G.since > 6 then return Abort("等报价超时（这件货的挂单刚查过，游戏还是没回报价）") end
        if (G.state == "start" or G.state == "confirm") and (now - G.since > 12 or not ahOpen) then
            return Abort(ahOpen and "电脑端没按键（agent 没开？没开的话要你自己按两次动作键：一次要报价，一次确认）" or "拍卖行关了")
        end
        if G.state == "buying" and now - G.since > 10 then                                -- 没等到成败的消息：看钱少没少
            if (GetMoney() or 0) < (G.cur.money or 0) then return Bought((G.cur.money or 0) - GetMoney()) end
            Say(string.format("%s 没等到购买结果，按没买到算。", G.cur.name or "?"))
            G.state, G.cur = "idle", nil
            return
        end
        if G.state == "posting" then
            local c = G.cur
            if Count(c.id) <= c.before - c.qty then
                local lots = G.Cfg().lots
                for i, lot in ipairs(lots) do if lot == c.lot then table.remove(lots, i) break end end
                local posted = G.Cfg().posted
                posted[#posted + 1] = { id = c.id, qty = c.qty, cost = c.lot.cost, t = time() }
                Say(string.format("|cff40ff40已上架|r %s ×%d，每件 %s（买入均价 %s）。", c.name, c.qty, Coin(c.price), Coin(c.lot.cost / c.qty)))
                G.state, G.cur = "idle", nil
            elseif now - G.since > 6 then
                c.lot.fail = (c.lot.fail or 0) + 1
                Say(string.format("%s 没挂上（第 %d 次）。%s", c.name, c.lot.fail, c.lot.fail >= 2 and "不再自动重试，请手动挂。" or ""))
                G.state, G.cur = "idle", nil
            end
            return
        end
        local manual = G.queue[1] and G.queue[1].manual                                   -- 你在页面上点的：捡漏开关没开也买
        if G.state ~= "idle" or not ahOpen or G.broken or not (G.On() or manual) then return end
        local S, T = ForeverQuantScan, ForeverQuantTrade
        if (S and S.running) or (T and T.state and T.state ~= "idle") or (T and T.posting) then return end       -- 别的买卖、扫描在忙：让它先
        local plan = table.remove(G.queue, 1)
        if plan then                                     -- 先买
            -- 自动的计划：三分钟前的挂单算的就过期了，丢掉等下一轮扫描。手动点的不丢，靠报价核对（挂单变了报价对不上会取消）
            if not plan.manual and time() - (ForeverQuantDB.waveAt or 0) > 180 then return end
            -- 先单独查一遍这件货现在的挂单：一是报价接口要求刚查过，二是拿最新的挂单核一遍要买的这些还在不在、还是不是这个价
            G.cur, G.state, G.since = plan, "look", now
            G.Refresh(plan.id, function(tiers, why)
                if G.cur ~= plan or G.state ~= "look" then return end
                if not tiers then return Abort(why) end
                local need, cost = plan.qty, 0
                for _, t in ipairs(tiers) do
                    if need <= 0 then break end
                    if (t.own or 0) > 0 then return Abort("要买的这几档里有我们自己挂的") end
                    local n = math.min(need, t.qty)
                    need, cost = need - n, cost + n * t.price
                end
                if need > 0 then return Abort("挂单不够 " .. plan.qty .. " 件了") end
                if cost > plan.cost * 1.02 then return Abort("挂单变了：现在买这 " .. plan.qty .. " 件要 " .. Coin(cost) .. "，比算的 " .. Coin(plan.cost) .. " 贵") end
                plan.cost = cost
                G.state, G.since = "start", GetTime()              -- 等动作键：在按键里向游戏要报价（G.Act）
            end)
            return
        end
        if not G.On() then return end
        for _, lot in ipairs(G.Cfg().lots) do            -- 再挂：货已经取回背包的
            if (lot.fail or 0) < 2 and Count(lot.id) >= (lot.base or 0) + lot.qty and BagSlot(lot.id) then
                local price, margin, need = G.PostPrice(lot)
                if price then
                    G.cur = { id = lot.id, name = lot.name, qty = lot.qty, price = price, lot = lot }
                    G.state, G.since = "post", now
                    return
                elseif not lot.saidLow then
                    lot.saidLow = true
                    Say(margin and string.format("%s 还不到卖点：现在挂只能赚 %d%%，要 %d%% 才挂（捂得越久要求越低，最低 5%%，不亏本卖）。先捂着。",
                        lot.name, math.floor(margin * 100), math.ceil(need * 100)) or string.format("%s 手头的行情太旧，等下一轮扫描再决定挂不挂。", lot.name))
                end
            end
        end
    end)
    function G.Toggle()
        local cfg = G.Cfg()
        cfg.on = not cfg.on
        if cfg.on then
            G.broken = nil
            if ForeverQuantAction and not ForeverQuantAction.key then ForeverQuantAction.Bind() end
            Say(string.format("开。两种买法：明显标错价的（比正常价位便宜四成以上、不超过 100 件）；买断低价段（下面一段比上面的厚价位便宜两成以上，整段买下挂到厚价位下面）。都要转手净赚三成以上，单次最多 %s，压货（没挂的 + 挂着没卖的）合计最多 %s（现在压着 %s）。开着拍卖行时每 10 分钟扫一次大宗货。",
                Coin(cfg.perBuy), Coin(cfg.budget), Coin(G.Held())))
        else
            for i = #G.queue, 1, -1 do if not G.queue[i].manual then table.remove(G.queue, i) end end
            Say("关。已经买到手的货不会再自动挂，要挂请再打开，或者手动挂。")
        end
    end
    function G.Summary()                                 -- 给「大宗套利」页的说明行
        local cfg = G.Cfg()
        return string.format("捡漏%s · 没挂的 %d 批 + 挂着的 %d 批，共压 %s / 上限 %s", G.broken and "出错停手了" or (cfg.on and "开" or "关"), #cfg.lots, #cfg.posted, Coin(G.Held()), Coin(cfg.budget))
    end
    function G.Command(sub, n)                           -- /fq goods [budget 金 | per 金 | drop]
        local cfg = G.Cfg()
        if sub == "budget" and n then cfg.budget = n * 10000
        elseif sub == "per" and n then cfg.perBuy = n * 10000
        elseif sub == "drop" then cfg.lots = {}; Say("手里的货都不管了（不会再自动挂）。") end
        Say(G.Summary() .. " · 单次最多 " .. Coin(cfg.perBuy) .. (G.state ~= "idle" and (" · 正在：" .. G.state) or ""))
        for _, lot in ipairs(cfg.lots) do
            local price, margin, need = G.PostPrice(lot)
            Say(string.format("  %s ×%d 花了 %s，计划每件挂 %s%s · %s", lot.name or lot.id, lot.qty, Coin(lot.cost), Coin(lot.sell),
                Count(lot.id) >= (lot.base or 0) + lot.qty and "" or "（还没取回背包）",
                price and ("到卖点了，挂 " .. Coin(price)) or (margin and string.format("捂着：现在挂赚 %d%%，要 %d%%", math.floor(margin * 100), math.ceil(need * 100)) or "等行情")))
        end
        for id, why in pairs(G.lastWhy or {}) do
            if why ~= "没有明显便宜的" then Say("  没买 " .. ((C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) or id) .. "：" .. why) end
        end
        Say("用法：/fq goods budget 100（压货上限 100 金）· /fq goods per 40（单次上限）· /fq goods drop（忘掉手里的货）")
    end
end
-- GOODS-END
