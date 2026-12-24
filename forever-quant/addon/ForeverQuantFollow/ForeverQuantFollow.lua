-- ForeverQuant 智能跟随：给萨满跟任意队友用的独立小面板。
-- 仅做“插件被允许做的自动化”：/follow 恢复、任务/对话选单、拾取、以及给安全施法按钮发按键请求。
-- 治疗不让插件直接 CastSpell*：插件把保密血量曲线画成色块，电脑端 agent.py 看到粉红后按一次 SHIFT+F9，
-- 对选中的任意队友治疗；保留游戏要求的硬件事件，不替代游戏保护。

local ADDON, F = ...
F = F or {}
_G.ForeverQuantFollow = F

local HEAL_BINDING = "SHIFT-F9"
local HEAL_BINDING_ALT = "ALT-F9"
local SELF_HEAL_BINDING = "SHIFT-F6"
local SELF_HEAL_BINDING_ALT = "ALT-F8"
local HEAL_SIGNAL = { 1.0, 1.0, 1.0, 1.0 }   -- 白色底图；实际颜色由血量保密曲线 SetVertexColor 设置
local FOLLOW_BINDING = "SHIFT-F8"
local FOLLOW_MACRO = "FQ跟随"
local FOLLOW_SIGNAL = { 0.0, 1.0, 1.0, 1.0 }
local followSignal, followTex, makeFollowSignal, showFollowSignal
local INTERACT_KEY = "SHIFT-F10"
local INTERACT_SIGNAL = { 0.0, 0.0, 1.0, 1.0 }
local interactSignal, interactTex, makeInteractSignal, showInteractSignal
local CHAIN_BINDING = "SHIFT-F7"
local CHAIN_BINDING_ALT = "SHIFT-F6"
local CHAIN_SIGNAL = { 1.0, 1.0, 1.0, 1.0 }
local chainSignal, chainTex, makeChainSignal, showChainSignal
local DEFAULTS = {
    enabled = false,
    autoFollow = true, autoAccept = true, autoTurnIn = true, autoReward = true,
    autoLoot = true, autoHeal = true, autoCallBack = true,
    autoChest = true, autoQuestObj = true, autoGather = true,
    autoChain = true, chainManaPct = 60, chainSpell = "地震术",
    leader = "", healPct = 65, healSpell = "治疗波",
}

local db
local state = { status = "待启用", leaderUnit = nil, leaderName = "", leaderMode = "", pending = nil }

local function initDB()
    if type(ForeverQuantFollowDB) ~= "table" then ForeverQuantFollowDB = {} end
    db = ForeverQuantFollowDB
    for k, v in pairs(DEFAULTS) do if db[k] == nil then db[k] = v end end
    if type(db.leader) ~= "string" then db.leader = "" end
    if type(db.healPct) ~= "number" then db.healPct = 65 end
    db.healPct = math.max(5, math.min(95, math.floor(db.healPct)))
    if type(db.healSpell) ~= "string" or db.healSpell == "" then db.healSpell = "治疗波" end
    -- 旧版默认的读条闪电链改为瞬发地震术；只有仍在使用旧默认值时才迁移，保留用户手动指定的其它技能。
    if type(db.chainSpell) ~= "string" or db.chainSpell == "" or db.chainSpell == "闪电链" then db.chainSpell = "地震术" end
    if type(db.log) ~= "table" then db.log = {} end
    db.enabled = false        -- 总闸绝不从存档自动恢复：每次登录/重载默认关闭，必须手动打开
    return db
end
local function now() return GetTime and GetTime() or 0 end
local function combat() return InCombatLockdown and InCombatLockdown() and true or false end
local function secret(v) return issecretvalue ~= nil and issecretvalue(v) and true or false end
local function shiftDown()
    if not IsShiftKeyDown then return false end
    local ok, v = pcall(IsShiftKeyDown)
    return ok and v and true or false
end
local function shortName(name)
    name = tostring(name or "")
    return (name:match("^([^%-]+)") or name)
end
local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end
local function logLine(msg, chat)
    local row = (date and date("%H:%M:%S") or "") .. " " .. tostring(msg)
    table.insert(db.log, row)
    if #db.log > 240 then table.remove(db.log, 1) end
    state.lastEvent = row
    if chat then print("|cff55ccffFQ跟随|r " .. tostring(msg)) end
end
F.Log = logLine

local function setStatus(msg)
    state.status = tostring(msg or "")
    if state.statusText then state.statusText:SetText(state.status) end
end
F.SetStatus = setStatus

local function offCall(fn, ...)
    if type(fn) ~= "function" then return false, "接口不存在" end
    local r = { pcall(fn, ...) }
    if r[1] then return true, r[2], r[3], r[4] end
    return false, tostring(r[2])
end

-- ---------------------------------------------------------------------------
-- 面板
-- ---------------------------------------------------------------------------
local W, H = 610, 586
local CHECK_KEYS = {
    { "autoFollow", "自动恢复跟随" }, { "autoAccept", "自动接任务" },
    { "autoTurnIn", "自动交任务" }, { "autoReward", "任务奖励自动选第一个" },
    { "autoHeal", "自动治疗队友" }, { "autoLoot", "自动拾取" },
    { "autoCallBack", "跟丢时小队呼叫" }, { "autoChest", "自动开箱子" },
    { "autoQuestObj", "自动交互任务物品" }, { "autoGather", "自动采集（脱队/报备）" },
    { "autoChain", "蓝量够时补地震术" },
}
local function makeButton(parent, text, x, y, w, h, font, onClick)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetPoint("TOPLEFT", x, y); b:SetSize(w, h)
    if b.SetNormalFontObject then b:SetNormalFontObject(font or "GameFontNormalSmall") end
    b:SetText(text); b:SetScript("OnClick", onClick)
    return b
end

local function buildUI()
    local frame = CreateFrame("Frame", "ForeverQuantFollowFrame", UIParent, "BackdropTemplate")
    frame:SetSize(W, H); frame:SetPoint("CENTER", 0, 20)
    frame:SetBackdrop({ bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 14,
        insets = { left = 3, right = 3, top = 3, bottom = 3 } })
    frame:SetBackdropColor(0.02, 0.025, 0.03, 0.96)
    frame:SetFrameStrata("HIGH"); frame:SetMovable(true); frame:EnableMouse(true); frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving); frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    frame:SetClampedToScreen(true); frame:Hide()
    tinsert(UISpecialFrames, "ForeverQuantFollowFrame")
    local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -13); title:SetText("ForeverQuant 智能跟随")
    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton"); close:SetPoint("TOPRIGHT", -1, -1)
    local sub = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    sub:SetPoint("TOPLEFT", 18, -40); sub:SetWidth(W - 36); sub:SetJustifyH("LEFT")
    sub:SetText("跟队友：自动恢复跟随 / 面前任务交接 / 自动拾取 / 请求电脑端助手按安全键治疗。默认关闭，Shift 临时跳过。")

    -- 总开关用“独立状态标签 + 明确动作按钮”显示，不再把状态和动作混在一句按钮文字里。
    local enableState = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    enableState:SetPoint("TOPLEFT", 22, -77); enableState:SetWidth(292); enableState:SetJustifyH("LEFT")
    state.enableStatusText = enableState
    local enable = makeButton(frame, "", 320, -68, W - 338, 32, "GameFontNormal", function()
        db.enabled = not db.enabled; setStatus(db.enabled and "已启用" or "已停用"); logLine(db.enabled and "总开关开" or "总开关关", true); F.RefreshUI()
    end)
    state.enableButton = enable

    local colX = { 22, 306 }
    for i, it in ipairs(CHECK_KEYS) do
        local key, label = it[1], it[2]
        local x = colX[(i - 1) % 2 + 1]
        local y = -118 - math.floor((i - 1) / 2) * 34
        local b = CreateFrame("Button", nil, frame); b:SetPoint("TOPLEFT", x, y); b:SetSize(260, 26)
        local box = b:CreateTexture(nil, "ARTWORK"); box:SetSize(18, 18); box:SetPoint("LEFT", 0, 0)
        b.box = box
        local tx = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall"); tx:SetPoint("LEFT", 26, 0); tx:SetText(label)
        b:SetScript("OnClick", function()
            db[key] = not db[key]
            if key == "autoLoot" and not db[key] and state.autoLootOrig ~= nil then
                pcall(SetCVar, "autoLootDefault", state.autoLootOrig); state.autoLootOrig = nil
            end
            logLine((db[key] and "开 " or "关 ") .. label, true); F.RefreshUI()
        end)
        b.label = tx; state["check_" .. key] = b
    end

    local lf = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    lf:SetPoint("TOPLEFT", 22, -338); lf:SetText("跟随对象（队友名，留空=优先同小队最近的队友；可点“选队友”）")
    local eb = CreateFrame("EditBox", nil, frame, "InputBoxTemplate")
    eb:SetSize(330, 26); eb:SetPoint("TOPLEFT", 23, -364); eb:SetAutoFocus(false); eb:SetMaxLetters(80)
    eb:SetText(db.leader)
    local function saveLeader()
        local v = trim(eb:GetText()); db.leader = v; eb:SetText(v); eb:ClearFocus()
        state.lastLeaderScan = 0
        logLine(v == "" and "跟随对象改为自动选队友" or ("指定跟随对象：" .. v), true); F.RefreshUI()
    end
    eb:SetScript("OnEnterPressed", saveLeader); eb:SetScript("OnEscapePressed", function() eb:ClearFocus(); eb:SetText(db.leader) end)
    state.leaderEdit = eb
    local choose = makeButton(frame, "选队友", 365, -365, 76, 24, "GameFontNormalSmall", function() F.ShowLeaderPicker() end)
    local clear = makeButton(frame, "自动选", 447, -365, 70, 24, "GameFontNormalSmall", function() eb:SetText(""); saveLeader() end)
    local tip = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    tip:SetPoint("TOPLEFT", 524, -368); tip:SetText("任意队友")

    local healLabel = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    healLabel:SetPoint("TOPLEFT", 22, -406)
    local healBtn = makeButton(frame, "", 330, -395, 180, 24, "GameFontNormalSmall", function()
        local seq = { 50, 60, 65, 70, 75, 80 }
        local nxt = seq[1]
        for _, v in ipairs(seq) do if v > db.healPct then nxt = v; break end end
        db.healPct = nxt; logLine("治疗线改为 " .. tostring(nxt) .. "%", true); F.RefreshUI()
    end)
    state.healBtn = healBtn; state.healLabel = healLabel
    local spellInfo = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    spellInfo:SetPoint("TOPLEFT", 22, -432); spellInfo:SetWidth(W - 44); spellInfo:SetJustifyH("LEFT")
    spellInfo:SetText("治疗法术：" .. db.healSpell .. "（/fqfollow spell 次级治疗波 可换）。需电脑端助手在线。")
    state.spellInfo = spellInfo

    local statusTitle = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    statusTitle:SetPoint("TOPLEFT", 22, -460); statusTitle:SetText("最近状态（运行反馈）")
    local status = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    status:SetPoint("TOPLEFT", 22, -481); status:SetWidth(W - 44); status:SetHeight(48); status:SetJustifyH("LEFT"); status:SetJustifyV("TOP")
    status:SetText(state.status)
    state.statusText = status

    local diag = makeButton(frame, "写诊断（重载后可读）", 22, -537, 186, 24, "GameFontNormalSmall", function() F.WriteDiag() end)
    local foot = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    foot:SetPoint("TOPLEFT", 222, -544); foot:SetWidth(W - 240); foot:SetJustifyH("LEFT")
    foot:SetText("命令：/fqfollow on|off · status · diag · heal 65 · loot on|off · call on|off")
    F.frame = frame
end

function F.RefreshUI()
    if not F.frame then return end
    local e = state.enableButton
    if e then
        e:SetText(db.enabled and "停用智能跟随" or "启用智能跟随")
    end
    if state.enableStatusText then
        if db.enabled then
            state.enableStatusText:SetText("● 总开关：已启用（自动化运行中）")
            state.enableStatusText:SetTextColor(0.35, 1.0, 0.45)
        else
            state.enableStatusText:SetText("○ 总开关：已停用（自动化暂停）")
            state.enableStatusText:SetTextColor(0.68, 0.68, 0.68)
        end
    end
    for _, it in ipairs(CHECK_KEYS) do
        local key, label = it[1], it[2]
        local b = state["check_" .. key]
        if b then
            local on = db[key] and true or false
            b.box:SetTexture(on and "Interface\\Buttons\\UI-CheckBox-Check" or nil)
            b.box:SetShown(on)
            b.label:SetTextColor(on and 0.45 or 0.55, on and 0.95 or 0.55, on and 0.55 or 0.55)
            if key == "autoChain" then b.label:SetText(string.format("蓝≥%d%%时补地震术", tonumber(db.chainManaPct) or 60)) end
        end
    end
    if state.healLabel then state.healLabel:SetText("自动治疗阈值（点右按钮切换）：低于 " .. tostring(db.healPct) .. "%") end
    if state.healBtn then state.healBtn:SetText(tostring(db.healPct) .. "%  →  下一档") end
    if state.spellInfo then state.spellInfo:SetText("治疗法术：" .. db.healSpell .. "（/fqfollow spell 次级治疗波 可换）。需电脑端助手在线；Shift+F9 是安全治疗键。") end
    if state.statusText then state.statusText:SetText(state.status) end
end

-- 小地图按钮：不依赖新版“插件收纳菜单”，左键开面板，右键开关总闸，可沿小地图边缘拖动。
local function buildMinimapButton()
    if not Minimap then return end
    local mini = CreateFrame("Button", "ForeverQuantFollowMinimapButton", Minimap)
    mini:SetSize(31, 31); mini:SetFrameStrata("MEDIUM"); mini:SetFrameLevel(8)
    mini:RegisterForClicks("LeftButtonUp", "RightButtonUp"); mini:RegisterForDrag("LeftButton")
    mini:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
    local ic = mini:CreateTexture(nil, "BACKGROUND")
    ic:SetTexture("Interface\\Icons\\Spell_Nature_HealingWaveLesser")
    ic:SetSize(20, 20); ic:SetPoint("CENTER", 0, 1); ic:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    local border = mini:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetSize(53, 53); border:SetPoint("TOPLEFT")
    local function place()
        local angle = math.rad(tonumber(db.minimapAngle) or -50)
        local radius = Minimap:GetWidth() / 2 + 6
        mini:ClearAllPoints()
        mini:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
    end
    place()
    mini:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local sc = Minimap:GetEffectiveScale()
            db.minimapAngle = math.deg(math.atan2(cy / sc - my, cx / sc - mx))
            place()
        end)
    end)
    mini:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
    mini:SetScript("OnClick", function(_, button)
        if button == "RightButton" then
            db.enabled = not db.enabled
            logLine(db.enabled and "小地图右键：总开关开" or "小地图右键：总开关关", true)
            setStatus(db.enabled and "已启用" or "待启用：点插件小图标或输入 /fqfollow on")
            F.RefreshUI()
            if db.enabled then F.UpdateLeader() end
        else
            F.Toggle()
        end
    end)
    mini:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("ForeverQuant 智能跟随", 0.33, 0.8, 1)
        GameTooltip:AddDoubleLine("总开关", db.enabled and "已启用" or "已停用", 1, 1, 1, db.enabled and 0.3 or 0.7, db.enabled and 1 or 0.7, db.enabled and 0.3 or 0.7)
        GameTooltip:AddDoubleLine("跟随对象", state.leaderName ~= "" and (state.leaderName .. " · " .. state.leaderMode) or (state.leaderMode ~= "" and state.leaderMode or "尚未检测"), 1, 1, 1, 1, 0.82, 0)
        GameTooltip:AddLine("左键：打开/关闭智能跟随面板", 0.7, 0.7, 0.7)
        GameTooltip:AddLine("右键：开关总闸   拖动：沿小地图移动", 0.7, 0.7, 0.7)
        GameTooltip:Show()
    end)
    mini:SetScript("OnLeave", function() GameTooltip:Hide() end)
    state.minimapButton = mini
end

-- ---------------------------------------------------------------------------
-- 目标队友与跟随
-- ---------------------------------------------------------------------------
local function ownRaidSubgroup()
    if not (GetRaidRosterInfo and UnitName) then return nil end
    local me = shortName(UnitName("player"))
    for i = 1, 40 do
        local name, _, subgroup = GetRaidRosterInfo(i)
        if name and shortName(name) == me then return subgroup end
    end
    return nil
end

local function candidateUnits()
    -- 第一优先：自己所在的小队（普通队伍=同队；团队=同 subgroup）。第二：团里其他小队的队友。最后才看散人目标。
    local out, seen = {}, {}
    local function add(u, prio, label)
        if not UnitExists or not UnitExists(u) then return end
        if UnitIsUnit and UnitIsUnit(u, "player") then return end
        if UnitIsConnected and not UnitIsConnected(u) then return end
        local guid = UnitGUID and UnitGUID(u) or u
        if seen[guid] then return end
        seen[guid] = true
        out[#out + 1] = { unit = u, prio = prio or 2, label = label or "队友" }
    end
    local inRaid = (IsInRaid and IsInRaid()) or (GetNumRaidMembers and (tonumber(GetNumRaidMembers()) or 0) > 0)
    if inRaid then
        local mySub = ownRaidSubgroup()
        local n = GetNumRaidMembers and tonumber(GetNumRaidMembers()) or 40
        for i = 1, math.max(40, n or 40) do
            local name, _, subgroup = GetRaidRosterInfo and GetRaidRosterInfo(i) or nil
            if name then
                -- 界面/API 可能把个人所在的 raid 索引也列出，add() 会按 GUID 排除自己。
                local same = mySub ~= nil and subgroup ~= nil and subgroup == mySub
                add("raid" .. i, same and 1 or 2, same and "同小队" or "团内其他小队")
            end
        end
    else
        for i = 1, 4 do add("party" .. i, 1, "同队") end
    end
    if UnitExists and UnitExists("target") and UnitIsFriend and UnitIsFriend("player", "target") then
        add("target", inRaid and 3 or (#out > 0 and 2 or 1), "友方目标")
    end
    return out
end

local function unitDistance(u)
    if not UnitDistanceSquared then return nil end
    local ok, d = pcall(UnitDistanceSquared, u)
    if ok and not secret(d) and type(d) == "number" then return d end
    return nil
end

function F.ShowLeaderPicker()
    if not F.frame then return end
    local list = candidateUnits()
    table.sort(list, function(a, b)
        if a.prio ~= b.prio then return a.prio < b.prio end
        local ad, bd = unitDistance(a.unit) or 1e12, unitDistance(b.unit) or 1e12
        if ad ~= bd then return ad < bd end
        return tostring(UnitName(a.unit)) < tostring(UnitName(b.unit))
    end)
    local picker = F.leaderPicker
    if not picker then
        picker = CreateFrame("Frame", "ForeverQuantFollowLeaderPicker", F.frame, "BackdropTemplate")
        picker:SetWidth(270); picker:SetPoint("TOPLEFT", F.frame, "TOPRIGHT", 6, -35)
        picker:SetBackdrop({ bgFile = "Interface\\ChatFrame\\ChatFrameBackground", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 14, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
        picker:SetBackdropColor(0.02, 0.025, 0.03, 0.97); picker:SetFrameStrata("DIALOG")
        local title = picker:CreateFontString(nil, "OVERLAY", "GameFontNormal"); title:SetPoint("TOPLEFT", 12, -10); title:SetText("选择要跟随的队友（同小队优先）")
        picker.rows = {}; F.leaderPicker = picker
    end
    for _, b in ipairs(picker.rows) do b:Hide() end
    local chosen = shortName(db.leader)
    for i = 1, math.min(#list, 12) do
        local c = list[i]; local nm = UnitName(c.unit) or "?"
        local okc, loc = pcall(UnitClass, c.unit)
        local text = (chosen == shortName(nm) and "✓ " or "") .. nm .. (okc and loc and ("  ·  " .. tostring(loc)) or "") .. (c.prio == 1 and "  [同小队]" or "")
        local b = picker.rows[i]
        if not b then
            b = CreateFrame("Button", nil, picker, "UIPanelButtonTemplate")
            b:SetSize(246, 24); b:SetPoint("TOPLEFT", 12, -34 - (i - 1) * 27)
            if b.SetNormalFontObject then b:SetNormalFontObject("GameFontNormalSmall") end
            picker.rows[i] = b
        end
        b:SetText(text); b:Enable(); b:Show()
        local pickedName = nm
        b:SetScript("OnClick", function()
            db.leader = shortName(pickedName)
            if state.leaderEdit then state.leaderEdit:SetText(db.leader) end
            state.lastLeaderScan = 0
            logLine("选择了跟随队友：" .. pickedName, true)
            picker:Hide()
            F.UpdateLeader()
            F.RefreshUI()
        end)
    end
    local n = math.min(#list, 12)
    if n == 0 then
        local b = picker.rows[1]
        if not b then b = CreateFrame("Button", nil, picker, "UIPanelButtonTemplate"); b:SetSize(246, 24); b:SetPoint("TOPLEFT", 12, -34); picker.rows[1] = b end
        b:SetText("当前没有可选的队友"); b:Disable(); b:Show(); n = 1
    end
    picker:SetHeight(44 + n * 27)
    picker:Show()
end

local function findLeader()
    local units = candidateUnits()
    local want = shortName(db.leader)
    if want ~= "" then
        for _, c in ipairs(units) do
            local nm = UnitName and UnitName(c.unit) or ""
            if shortName(nm) == want then return c.unit, nm, "指定 · " .. c.label end
        end
        return nil, nil, "指定的 " .. db.leader .. " 不在队伍/目标里"
    end
    local best, bn, bmode, brank, bd
    for _, c in ipairs(units) do
        local u = c.unit
        -- 可为任意职业：不强制战士。同小队/团队优先级见 candidateUnits；手动“选队友”设置的名字最优先。
        local dead = UnitIsDeadOrGhost and UnitIsDeadOrGhost(u) and true or false
        local rank = c.prio + (dead and 100 or 0)
        local d = unitDistance(u) or 1e12
        if best == nil or rank < brank or (rank == brank and d < bd) then
            best, bn, bd, brank = u, UnitName(u), d, rank
            bmode = c.label .. (dead and "·已死亡" or "") .. "·自动"
        end
    end
    if best then return best, bn, bmode end
    return nil, nil, "同队/团队/友方目标里未找到队友"
end

local function updateLeader()
    local u, nm, why = findLeader()
    if state.leaderUnit ~= u then state.followFailureStreak = 0; state.followPending = nil end
    state.leaderUnit, state.leaderName, state.leaderMode = u, nm or "", why or ""
    state.lastLeaderScan = now()
    return u
end
F.UpdateLeader = function() state.lastLeaderScan = 0; return updateLeader() end

local function ensureFollowMacro(name)
    if combat() or type(name) ~= "string" or name == "" then return false, "战斗中或没有名字" end
    if state.followMacroFor == name and state.followMacroReady then return true end
    local body = "/follow " .. name
    local ok
    local idx = GetMacroIndexByName and GetMacroIndexByName(FOLLOW_MACRO) or 0
    if idx and idx > 0 then ok = pcall(EditMacro, idx, FOLLOW_MACRO, nil, body)
    else ok = pcall(CreateMacro, FOLLOW_MACRO, "Ability_Tracking", body) end
    if not ok then state.lastFollowErr = "宏创建/修改失败"; return false end
    local okb, bindAct = pcall(GetBindingAction, FOLLOW_BINDING)
    local before = okb and tostring(bindAct or "") or ""
    if before ~= "" and not before:find(FOLLOW_MACRO, 1, true) then
        state.lastFollowErr = FOLLOW_BINDING .. " 已被占用：" .. before; return false
    end
    local okS = pcall(SetBindingMacro, FOLLOW_BINDING, FOLLOW_MACRO)
    if not okS then state.lastFollowErr = FOLLOW_BINDING .. " 绑定宏失败"; return false end
    local okc, act = pcall(GetBindingAction, FOLLOW_BINDING)
    if not okc or type(act) ~= "string" or not act:find(FOLLOW_MACRO, 1, true) then
        state.lastFollowErr = FOLLOW_BINDING .. " 绑定校验失败：" .. tostring(act); return false
    end
    state.followMacroFor, state.followMacroReady = name, true
    state.followMacroBody = body
    return true
end

local function playerSpeed()
    local v = 0
    if GetUnitSpeed then
        local ok, s = pcall(GetUnitSpeed, "player")
        if ok and not secret(s) and type(s) == "number" then v = s end
    end
    return v
end

local function isFarEnough(u)
    local d2 = unitDistance(u)
    if d2 then return d2 > 10 * 10 end
    if CheckInteractDistance then
        local ok, v = pcall(CheckInteractDistance, u, 2)
        return ok and not v or false
    end
    return true
end

local function teammateChatChannel(u)
    if not u or not UnitExists or not UnitExists(u) then return nil end
    if UnitInRaid then local ok, v = pcall(UnitInRaid, u); if ok and v then return "RAID" end end
    if UnitInParty then local ok, v = pcall(UnitInParty, u); if ok and v then return "PARTY" end end
    return nil
end

local function callLeaderBack(t)
    if not db.autoCallBack then return false, "disabled" end
    if t - (state.lastComebackCall or -1e9) < 45 then return false, "cooldown" end
    local u = state.leaderUnit
    if not u or not UnitExists(u) or (UnitIsDeadOrGhost and UnitIsDeadOrGhost(u)) then return false, "target_gone" end
    local channel = teammateChatChannel(u)
    if not channel then return false, "not_in_group" end
    if type(SendChatMessage) ~= "function" then return false, "no_chat_api" end
    local nm = state.leaderName ~= "" and state.leaderName or (UnitName(u) or "队友")
    local msg = tostring(nm) .. "，我跟不上了，回来一下"
    if state.lastGatherFinishedAt and t - state.lastGatherFinishedAt <= 90 then
        msg = tostring(nm) .. "，我采完跟不上了，回来接我一下"
    end
    local ok, err = pcall(SendChatMessage, msg, channel)
    if not ok then state.lastComebackErr = tostring(err); return false, "send_failed" end
    state.lastComebackCall = t
    state.lastComebackMessage = msg
    state.lastComebackErr = nil
    logLine("跟随失败 → 已通过" .. (channel == "RAID" and "团队" or "小队") .. "呼叫 " .. tostring(nm) .. "：" .. msg, true)
    setStatus("跟随失败 → 已小队呼叫 " .. tostring(nm) .. " 回来")
    return true, channel
end

local function groupSay(msg)
    local channel = teammateChatChannel(state.leaderUnit)
    if not channel and IsInGroup then
        local okin, ing = pcall(IsInGroup)
        if okin and not secret(ing) and ing then
            local isr = false
            if IsInRaid then local okr, r = pcall(IsInRaid); if okr and not secret(r) then isr = r and true or false end end
            channel = isr and "RAID" or "PARTY"
        end
    end
    if not channel or type(SendChatMessage) ~= "function" then return false end
    local ok, err = pcall(SendChatMessage, tostring(msg), channel)
    if ok then state.lastGroupSay = tostring(msg) else state.lastGroupSayErr = tostring(err) end
    return ok, channel
end

local function isGatherSpellName(name)
    if type(name) ~= "string" then return false end
    for _, kw in ipairs({ "采药", "草药", "采矿", "剥皮", "采集", "伐木" }) do
        if name:find(kw, 1, true) then return true end
    end
    return false
end

local function currentGatherSpell()
    local funcs = {}
    if UnitCastingInfo then funcs[#funcs + 1] = UnitCastingInfo end
    if UnitChannelInfo then funcs[#funcs + 1] = UnitChannelInfo end
    for _, fn in ipairs(funcs) do
        local ok, nm = pcall(fn, "player")
        if ok and isGatherSpellName(nm) then return nm end
    end
    return nil
end

local function isGatherObjectName(name)
    if type(name) ~= "string" then return false end
    if name:find("矿", 1, true) or name:find("草药", 1, true) or name:find("采药", 1, true) or name:find("采矿", 1, true) or name:find("剥皮", 1, true) then return true end
    for _, suffix in ipairs({ "草", "花", "叶", "根", "须", "菇", "藻", "藤", "参", "莲", "苔", "血" }) do
        if #name > #suffix and name:sub(-#suffix) == suffix then return true end
    end
    return false
end

local function tooltipNameForSoftTarget(guid)
    local tip = state.scanTip
    if not tip and CreateFrame then
        local ok, t = pcall(CreateFrame, "GameTooltip", "ForeverQuantFollowScanTip", WorldFrame or UIParent, "GameTooltipTemplate")
        if ok and t then
            tip = t; state.scanTip = t
            pcall(t.SetOwner, t, WorldFrame or UIParent, "ANCHOR_NONE")
        end
    end
    if tip and tip.SetUnit then
        pcall(tip.ClearLines, tip)
        local oks = pcall(tip.SetUnit, tip, "softinteract")
        local n = 0
        if oks and tip.NumLines then local okn, num = pcall(tip.NumLines, tip); if okn and type(num) == "number" then n = num end end
        local tname = tip.GetName and tip:GetName()
        for i = 1, n do
            local fs = tname and _G[tname .. "TextLeft" .. i]
            if fs and fs.GetText then
                local okt, txt = pcall(fs.GetText, fs)
                if okt and type(txt) == "string" and not secret(txt) then
                    local clean = txt:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", "")
                    if clean ~= "" then return clean end
                end
            end
        end
        if oks and guid and tip.SetHyperlink then
            pcall(tip.ClearLines, tip)
            local okh = pcall(tip.SetHyperlink, tip, "unit:" .. tostring(guid))
            if okh and tip.NumLines then
                local okn, num = pcall(tip.NumLines, tip)
                if okn and type(num) == "number" and num > 0 then
                    for i = 1, num do
                        local fs = tname and _G[tname .. "TextLeft" .. i]
                        if fs and fs.GetText then
                            local okt, txt = pcall(fs.GetText, fs)
                            if okt and type(txt) == "string" and not secret(txt) then
                                local clean = txt:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", "")
                                if clean ~= "" then return clean end
                            end
                        end
                    end
                end
            end
        end
    end
    local cti = rawget(_G, "C_TooltipInfo")
    if type(cti) == "table" and type(cti.GetUnit) == "function" then
        local ok, data = pcall(cti.GetUnit, "softinteract")
        if ok and type(data) == "table" and type(data.lines) == "table" then
            for _, line in ipairs(data.lines) do
                local txt = line.leftText or line.text
                if type(txt) == "string" and not secret(txt) then
                    local clean = txt:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
                    if clean ~= "" then return clean end
                end
            end
        end
    end
    return nil
end

local function classifyGameObject(info)
    if type(info) ~= "table" then return nil end
    local name = info.name or ""
    if type(name) ~= "string" or secret(name) then name = "" end
    local typ = tonumber(info.type) or -1
    for _, skip in ipairs({ "邮箱", "邮筒", "邮件", "信件" }) do
        if name:find(skip, 1, true) then return nil, name, typ end
    end
    if typ == 3 or name:find("宝箱", 1, true) then return "chest", name, typ end
    if isGatherObjectName(name) then return "gather", name, typ end
    return "quest", name, typ
end

local function getSoftTarget()
    if type(UnitGUID) ~= "function" then return nil end
    local okg, guid = pcall(UnitGUID, "softinteract")
    if not okg or not guid or secret(guid) or type(guid) ~= "string" then return nil end
    local isgo = false
    if UnitIsGameObject then
        local ok, v = pcall(UnitIsGameObject, "softinteract")
        if ok and not secret(v) then isgo = v and true or false end
    end
    if not isgo and (guid:match("^GameObject%-") or guid:match("^Object%-")) then isgo = true end
    if isgo then
        local fields = {}
        for part in string.gmatch(guid, "[^-]+") do fields[#fields + 1] = part end
        local id = tonumber(fields[6]) or tonumber(fields[7])
        local api = rawget(_G, "C_GameObjectInfo")
        local info
        if id and type(api) == "table" and type(api.GetGameObjectInfoByID) == "function" then
            local oki, r = pcall(api.GetGameObjectInfoByID, id)
            if oki and type(r) == "table" then info = r end
        end
        if not info then
            -- 这台客户端没有 C_GameObjectInfo：退回 UnitName / 隐藏游戏提示框来取对象名。
            local name
            local okn, nm = pcall(UnitName, "softinteract")
            if okn and type(nm) == "string" and not secret(nm) and nm ~= "" then name = nm end
            if not name or name == "" then name = tooltipNameForSoftTarget(guid) end
            if name and name ~= "" then
                local kind, clean, typ = classifyGameObject({ name = name, type = -1 })
                return { guid = guid, id = id, kind = kind, name = clean, gotype = typ, nameVia = "unit/tooltip" }
            end
            if type(api) == "table" and type(api.GetGameObjectInfoByID) == "function" then
                state.goRequested = state.goRequested or {}
                if id and not state.goRequested[id] and type(api.RequestLoadGameObjectByID) == "function" then
                    state.goRequested[id] = true
                    pcall(api.RequestLoadGameObjectByID, id)
                end
                return { guid = guid, id = id, kind = "loading" }
            end
            -- 实在读不到名字：归入通用“任务物品/其他交互物”，由 autoQuestObj 开关控制。
            return { guid = guid, id = id, kind = "quest", name = "交互物", nameVia = "none" }
        end
        local kind, name, typ = classifyGameObject(info)
        return { guid = guid, id = id, kind = kind, name = name, gotype = typ }
    end
    -- 非 gameobject：只把可剥皮的尸体会归到“采集”，活着的 NPC/玩家一律不按交互。
    local okp, isplayer = pcall(UnitIsPlayer, "softinteract")
    if okp and not secret(isplayer) and isplayer then return nil end
    local okd, dead = pcall(UnitIsDeadOrGhost, "softinteract")
    if okd and not secret(dead) and dead then
        return { guid = guid, kind = "gather", name = (UnitName and UnitName("softinteract")) or "尸体", corpse = true }
    end
    return nil
end

local function startGather(spell, t)
    state.gatherActive = true; state.gatherSpell = spell; state.gatherStartedAt = t; state.gatherSeenAt = t
    state.gatherEndAt = nil; state.gatherLootWaitAt = nil; state.gatherInterrupted = false; state.gatherLootSeen = false
    state.gatherGuid = state.interactPressGuid
    state.followPending = nil; state.followFailureStreak = 0; state.interactHoldUntil = t + 2.0
    showInteractSignal(false); state.interactSignalUntil = nil
    local ok = groupSay("我去" .. tostring(spell) .. "了，先脱队一下，采完自己跟上～")
    state.lastGatherStart = spell; state.lastGatherStartNotified = ok
    logLine("开始采集：" .. tostring(spell) .. (ok and "，已通知小队" or "（未在队伍，未通知）"), false)
    setStatus("采集中：" .. tostring(spell) .. "（已脱队/暂停跟随，采完自动恢复）")
end

local function finishGather(t)
    local spell = state.gatherSpell or "采集"
    local interrupted = state.gatherInterrupted and true or false
    local guid = state.gatherGuid
    state.gatherActive = false; state.gatherSpell = nil; state.gatherEndAt = nil; state.gatherLootWaitAt = nil
    state.gatherStartedAt = nil; state.gatherGuid = nil
    state.lastGatherFinishedAt = t
    state.lastFollowTry = 0; state.followFailureStreak = 0
    state.interactSkip = state.interactSkip or {}
    if guid then state.interactSkip[guid] = t + 6 end
    local msg = interrupted and "采集被打断了，我继续跟上～" or (tostring(spell) .. "完了，我正在跟上～")
    local ok = groupSay(msg)
    state.lastGatherResult = msg; state.lastGatherNotified = ok
    logLine((ok and "已通知小队：" or "采集结束（未在队伍，未通知）：") .. msg, false)
    setStatus("采集结束，正在恢复跟随" .. (ok and "（已通知小队）" or ""))
end

local function gatherTick(t)
    if not db.enabled or not db.autoGather then
        if state.gatherActive then state.gatherActive = false; state.gatherSpell = nil; state.gatherEndAt = nil; state.gatherLootWaitAt = nil; state.gatherGuid = nil end
        return
    end
    local spell = currentGatherSpell()
    if spell then
        state.gatherSeenAt = t
        if not state.gatherActive then startGather(spell, t) end
        state.gatherEndAt = nil; state.gatherLootWaitAt = nil
        return
    end
    if not state.gatherActive then return end
    if LootFrame and LootFrame.IsShown and LootFrame:IsShown() then
        state.gatherLootSeen = true
        state.gatherLootWaitAt = state.gatherLootWaitAt or t
        if t - state.gatherLootWaitAt < 4.0 then state.gatherEndAt = nil; return end
    else
        state.gatherLootWaitAt = nil
    end
    if not state.gatherEndAt then state.gatherEndAt = t + 0.9 end
    if t >= state.gatherEndAt then finishGather(t) end
end

local function anyObjectAuto()
    return db.autoChest or db.autoQuestObj or db.autoGather
end

local function restoreSoftInteractCvars()
    local getv = (C_CVar and C_CVar.GetCVar) or GetCVar
    local setv = (C_CVar and C_CVar.SetCVar) or SetCVar
    if type(setv) ~= "function" or type(db.softCvarOriginal) ~= "table" then return end
    for name, val in pairs(db.softCvarOriginal) do pcall(setv, name, val) end
    db.softCvarOriginal = nil
    state.softInteractNoted = false
    logLine("自动交互：已恢复原来的游戏软目标设置", false)
end

local function ensureSoftInteractReady(t)
    local getv = (C_CVar and C_CVar.GetCVar) or GetCVar
    local setv = (C_CVar and C_CVar.SetCVar) or SetCVar
    if type(getv) == "function" and type(setv) == "function" then
        if type(db.softCvarOriginal) ~= "table" then
            db.softCvarOriginal = {}
            for _, name in ipairs({ "SoftTargetInteract", "SoftTargetInteractRange", "SoftTargetInteractArc" }) do
                local okv, v = pcall(getv, name)
                if okv and v ~= nil then db.softCvarOriginal[name] = tostring(v) end
            end
        end
        for name, want in pairs({ SoftTargetInteract = "3", SoftTargetInteractRange = "30", SoftTargetInteractArc = "2" }) do
            local okv, cur = pcall(getv, name)
            if okv and tostring(cur) ~= want then pcall(setv, name, want) end
        end
        if not state.softInteractNoted then
            state.softInteractNoted = true
            logLine("自动交互：启用游戏软目标（键盘交互、30码、屏幕弧内）", true)
        end
    end
    local ok, act = pcall(GetBindingAction, INTERACT_KEY)
    if ok and type(act) == "string" then
        if act == "" and SetBinding then
            pcall(SetBinding, INTERACT_KEY, "INTERACTTARGET")
            ok, act = pcall(GetBindingAction, INTERACT_KEY)
        end
        state.interactBindAction = ok and tostring(act or "") or nil
        if ok and act == "INTERACTTARGET" then state.interactBindErr = nil; return true end
    end
    state.interactBindErr = INTERACT_KEY .. " 必须绑定到“与目标互动”（INTERACTTARGET）"
    if not state.lastInteractBindWarn or t - state.lastInteractBindWarn > 10 then
        state.lastInteractBindWarn = t
        logLine("自动交互不可用：" .. state.interactBindErr, false)
    end
    return false
end

local function autoInteractTick(t)
    if state.gatherActive then return end
    if not anyObjectAuto() then restoreSoftInteractCvars(); return end
    if combat() then return end
    if UnitIsDeadOrGhost then local okd, dead = pcall(UnitIsDeadOrGhost, "player"); if okd and not secret(dead) and dead then return end end
    if UnitCastingInfo or UnitChannelInfo then
        if UnitCastingInfo then local okc, c = pcall(UnitCastingInfo, "player"); if okc and c then return end end
        if UnitChannelInfo then local okc, c = pcall(UnitChannelInfo, "player"); if okc and c then return end end
    end
    if LootFrame and LootFrame.IsShown and LootFrame:IsShown() then return end
    if QuestFrame and QuestFrame.IsShown and QuestFrame:IsShown() then return end
    if GossipFrame and GossipFrame.IsShown and GossipFrame:IsShown() then return end
    if MerchantFrame and MerchantFrame.IsShown and MerchantFrame:IsShown() then return end
    if t < (state.interactCooldownUntil or 0) then return end
    if not ensureSoftInteractReady(t) then return end
    local st = getSoftTarget()
    state.lastSoftTarget = st
    if not st or not st.kind or st.kind == "loading" then return end
    local allowed = (st.kind == "chest" and db.autoChest) or (st.kind == "quest" and db.autoQuestObj) or (st.kind == "gather" and db.autoGather)
    if not allowed then return end
    if UnitIsInInteractRange then
        local okr, inr = pcall(UnitIsInInteractRange, "softinteract")
        if okr and not secret(inr) and not inr then return end
    end
    state.interactSkip = state.interactSkip or {}
    if t < (state.interactSkip[st.guid] or 0) then return end
    state.interactSkip[st.guid] = t + 12
    state.interactCooldownUntil = t + 1.5
    state.interactHoldUntil = t + 1.5
    state.interactSignalUntil = t + 0.35
    state.interactPressGuid = st.guid
    state.interactLast = { guid = st.guid, kind = st.kind, name = st.name, id = st.id, gotype = st.gotype, corpse = st.corpse, at = t }
    state.interactCount = (state.interactCount or 0) + 1
    local label = st.kind == "chest" and "开箱子" or (st.kind == "gather" and "采集" or "任务物品")
    logLine("自动交互 → " .. label .. "：" .. tostring(st.name or "?") .. (st.gotype and (" [GO类型 " .. tostring(st.gotype) .. "]") or ""), false)
    setStatus("自动交互 → " .. label .. "：" .. tostring(st.name or "?"))
    showInteractSignal(true)
end

local function followTick()
    if not db.enabled or not db.autoFollow then state.followPending = nil; state.followFailureStreak = 0; return end
    if combat() then state.followPending = nil; state.followFailureStreak = 0; return end
    local t = now()
    local speed = playerSpeed()
    local pending = state.followPending
    if pending and t - pending.at >= 1.2 then
        local pu = pending.unit
        local stillThere = pu and UnitExists(pu) and not (UnitIsDeadOrGhost and UnitIsDeadOrGhost(pu)) and isFarEnough(pu)
        if stillThere and speed <= 0.01 then
            state.followFailureStreak = (state.followFailureStreak or 0) + 1
            state.followFailCount = (state.followFailCount or 0) + 1
            state.lastFollowFailAt = t
            if state.followFailureStreak <= 2 then logLine("跟随请求未生效（连续 " .. state.followFailureStreak .. " 次）", false) end
            if state.followFailureStreak >= 2 then
                local sent, why = callLeaderBack(t)
                if not sent and why == "cooldown" then setStatus("跟随仍未生效，小队呼叫冷却中") end
                if not sent and why == "not_in_group" then setStatus("跟随失败；目标不在队伍里，无法小队呼叫") end
                if not sent and (why == "no_chat_api" or why == "send_failed") then setStatus("跟随失败；小队信息发送失败") end
                state.followFailureStreak = 0
            else
                setStatus("跟随请求未生效，准备再试一次…")
            end
        else
            state.followFailureStreak = 0
        end
        state.followPending = nil
    end
    if state.gatherActive then state.followPending = nil; state.followFailureStreak = 0; return end
    if state.interactHoldUntil and t < state.interactHoldUntil then return end
    local u = state.leaderUnit
    if not u or not UnitExists(u) or (UnitIsDeadOrGhost and UnitIsDeadOrGhost(u)) then return end
    if UnitIsDeadOrGhost and UnitIsDeadOrGhost("player") then return end
    if LootFrame and LootFrame.IsShown and LootFrame:IsShown() then return end
    if QuestFrame and QuestFrame.IsShown and QuestFrame:IsShown() then return end
    if GossipFrame and GossipFrame.IsShown and GossipFrame:IsShown() then return end
    if UnitCastingInfo and UnitCastingInfo("player") then return end
    if UnitChannelInfo and UnitChannelInfo("player") then return end
    if speed > 0 then return end                        -- 正跟着/你正手动走，不去抢方向
    if not isFarEnough(u) then return end
    if t - (state.lastFollowTry or 0) < 3.0 then return end
    state.lastFollowTry = t
    local nm = state.leaderName ~= "" and state.leaderName or (UnitName(u) or "")
    local ok, err = ensureFollowMacro(nm)
    local how = "ShiftF8宏"
    if not ok then state.lastFollowErr = tostring(err or state.lastFollowErr or "宏准备失败") end
    state.followMethod = ok and how or "失败"
    state.followAt = t; state.followCount = (state.followCount or 0) + 1
    if ok then
        state.lastFollowErr = nil
        state.followSignalUntil = t + 0.55
        state.followPending = { at = t, unit = u }
        showFollowSignal(true)
        setStatus("跟随请求 → " .. tostring(nm) .. "（请电脑端助手按 Shift+F8；插件直调被客户端阻止）")
        if state.followLoggedAt == nil or t - state.followLoggedAt > 20 or state.lastFollowLoggedMethod ~= how then
            logLine("跟随请求 → " .. tostring(nm) .. "（宏 /follow，外部 Shift+F8）", false)
            state.followLoggedAt, state.lastFollowLoggedMethod = t, how
        end
    else
        setStatus("恢复跟随失败：" .. tostring(state.lastFollowErr or "接口不可用"))
    end
end

-- ---------------------------------------------------------------------------
-- 任务交接：只在“面前已经打开对话”时点任务项，不做自动寻路/自动交互NPC
-- ---------------------------------------------------------------------------
local function pending(name, fn, delay)
    if combat() then setStatus("战斗中，等脱战再自动交接"); return end
    state.pending = { name = name, fn = fn, at = now() + (delay or 0.22) }
    setStatus("准备自动" .. name .. "…")
end

local function availableGossip()
    local cg = rawget(_G, "C_GossipInfo")
    if cg and cg.GetAvailableQuests then
        local ok, list = pcall(cg.GetAvailableQuests)
        if ok and type(list) == "table" then
            for _, q in ipairs(list) do
                local qid = q.questID or q.id
                if qid and cg.SelectAvailableQuest then return qid, (q.title or q.name or ("任务" .. tostring(qid))) end
            end
        end
    end
    return nil
end

local function completeGossip()
    local cg = rawget(_G, "C_GossipInfo")
    if cg and cg.GetActiveQuests then
        local ok, list = pcall(cg.GetActiveQuests)
        if ok and type(list) == "table" then
            for _, q in ipairs(list) do
                local qid = q.questID or q.id
                if qid and q.isComplete and cg.SelectActiveQuest then return qid, (q.title or q.name or ("任务" .. tostring(qid))) end
            end
        end
    end
    return nil
end

local function handleGossip()
    if not db.enabled or shiftDown() then return end
    if db.autoTurnIn then
        local qid, title = completeGossip()
        if qid then
            pending("交任务", function()
                local ok, err = pcall(function() C_GossipInfo.SelectActiveQuest(qid) end)
                setStatus(ok and ("交任务 → " .. title) or ("选交任务失败：" .. tostring(err)))
            end)
            return
        end
    end
    if db.autoAccept then
        local qid, title = availableGossip()
        if qid then
            pending("接任务", function()
                local ok, err = pcall(function() C_GossipInfo.SelectAvailableQuest(qid) end)
                setStatus(ok and ("查看任务 → " .. title) or ("选可接任务失败：" .. tostring(err)))
            end)
            return
        end
    end
end

local function handleQuestGreeting()
    if not db.enabled or shiftDown() or combat() then return end
    if db.autoTurnIn and GetNumActiveQuests and SelectActiveQuest then
        local ok, n = pcall(GetNumActiveQuests); n = ok and tonumber(n) or 0
        if n > 0 then
            pending("交任务", function()
                local s, err = pcall(SelectActiveQuest, 1)
                setStatus(s and "在任务列表里选择交任务" or ("选交任务失败：" .. tostring(err)))
            end)
            return
        end
    end
    if db.autoAccept and GetNumAvailableQuests and SelectAvailableQuest then
        local ok, n = pcall(GetNumAvailableQuests); n = ok and tonumber(n) or 0
        if n > 0 then
            local title = ""
            if GetAvailableTitle then local ok2, t = pcall(GetAvailableTitle, 1); if ok2 then title = tostring(t or "") end end
            pending("接任务", function()
                local s, err = pcall(SelectAvailableQuest, 1)
                setStatus(s and ("选择可接任务 → " .. title) or ("选可接任务失败：" .. tostring(err)))
            end)
        end
    end
end

local function onQuestEvent(event)
    if not db.enabled or shiftDown() then return end
    if event == "GOSSIP_SHOW" then handleGossip()
    elseif event == "QUEST_GREETING" then handleQuestGreeting()
    elseif event == "QUEST_DETAIL" and db.autoAccept then
        local title = ""
        if GetTitleText then local ok, t = pcall(GetTitleText); if ok then title = tostring(t or "") end end
        pending("接受任务", function()
            local ok, err = pcall(AcceptQuest)
            setStatus(ok and ("接受任务 → " .. title) or ("接受任务失败：" .. tostring(err)))
        end)
    elseif event == "QUEST_PROGRESS" and db.autoTurnIn then
        local done = false
        if IsQuestCompletable then local ok, v = pcall(IsQuestCompletable); done = ok and v end
        if done then
            pending("完成任务", function()
                local ok, err = pcall(CompleteQuest)
                setStatus(ok and "完成并交任务" or ("完成交任务失败：" .. tostring(err)))
            end)
        end
    elseif event == "QUEST_COMPLETE" and db.autoTurnIn then
        if combat() then setStatus("战斗中有奖励框，脱战后处理"); return end
        if not db.autoReward then setStatus("任务完成：等你手动选奖励"); return end
        pending("领奖励", function()
            local ok, err = pcall(GetQuestReward, 1)
            setStatus(ok and "领取任务奖励（第1项）" or ("领奖励失败：" .. tostring(err)))
        end, 0.35)
    elseif event == "QUEST_ACCEPTED" then
        logLine("任务已接受")
    elseif event == "QUEST_TURNED_IN" then
        logLine("任务已交付")
    end
end

-- ---------------------------------------------------------------------------
-- 自动拾取
-- ---------------------------------------------------------------------------
local function sweepLoot()
    if not db.enabled or not db.autoLoot or not GetNumLootItems or not LootSlot then return end
    local ok, n = pcall(GetNumLootItems); n = ok and tonumber(n) or 0
    for i = n, 1, -1 do pcall(LootSlot, i) end
end

local function syncAutoLoot(want)
    pcall(function()
        if want then
            if state.autoLootOrig == nil then state.autoLootOrig = GetCVar("autoLootDefault") or "0" end
            if GetCVar("autoLootDefault") ~= "1" then SetCVar("autoLootDefault", "1") end
        elseif state.autoLootOrig ~= nil then
            SetCVar("autoLootDefault", state.autoLootOrig); state.autoLootOrig = nil
        end
    end)
end

-- ---------------------------------------------------------------------------
-- 自动治疗：插件用游戏保密颜色曲线显示低血，安全按钮只由外部 Shift+F9 触发施法
-- ---------------------------------------------------------------------------
local healButton, healIcon, healLabel
local healSignal, healTex
local selfHealButton, selfHealIcon, selfHealLabel
local selfHealSignal, selfHealTex
local function makeHealSignal()
    healSignal = CreateFrame("Frame", "ForeverQuantFollowHealSignal", UIParent)
    healSignal:SetSize(14, 14); healSignal:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, -84)
    healSignal:SetFrameStrata("TOOLTIP")
    healTex = healSignal:CreateTexture(nil, "OVERLAY"); healTex:SetAllPoints()
    healTex:SetColorTexture(unpack(HEAL_SIGNAL))
    healSignal:Hide()
    selfHealSignal = CreateFrame("Frame", "ForeverQuantFollowSelfHealSignal", UIParent)
    selfHealSignal:SetSize(14, 14); selfHealSignal:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, -132)
    selfHealSignal:SetFrameStrata("TOOLTIP")
    selfHealTex = selfHealSignal:CreateTexture(nil, "OVERLAY"); selfHealTex:SetAllPoints()
    selfHealTex:SetColorTexture(unpack(HEAL_SIGNAL))
    selfHealSignal:Hide()
end
local function showHealSignal(on)
    if on then if healSignal then healSignal:Show() end else if healSignal then healSignal:Hide() end end
end
local function showSelfHealSignal(on)
    if on then if selfHealSignal then selfHealSignal:Show() end else if selfHealSignal then selfHealSignal:Hide() end end
end

function makeFollowSignal()
    followSignal = CreateFrame("Frame", "ForeverQuantFollowFollowSignal", UIParent)
    followSignal:SetSize(14, 14); followSignal:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 24, -84)
    followSignal:SetFrameStrata("TOOLTIP")
    followTex = followSignal:CreateTexture(nil, "OVERLAY"); followTex:SetAllPoints()
    followTex:SetColorTexture(unpack(FOLLOW_SIGNAL))
    followSignal:Hide()
end
function showFollowSignal(on)
    if on then if followSignal then followSignal:Show() end else if followSignal then followSignal:Hide() end end
end
function makeInteractSignal()
    interactSignal = CreateFrame("Frame", "ForeverQuantFollowInteractSignal", UIParent)
    interactSignal:SetSize(14, 14); interactSignal:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 24, -108)
    interactSignal:SetFrameStrata("TOOLTIP")
    interactTex = interactSignal:CreateTexture(nil, "OVERLAY"); interactTex:SetAllPoints()
    interactTex:SetColorTexture(unpack(INTERACT_SIGNAL))
    interactSignal:Hide()
end
function showInteractSignal(on)
    if on then if interactSignal then interactSignal:Show() end else if interactSignal then interactSignal:Hide() end end
end
function makeChainSignal()
    chainSignal = CreateFrame("Frame", "ForeverQuantFollowChainSignal", UIParent)
    chainSignal:SetSize(14, 14); chainSignal:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, -108)
    chainSignal:SetFrameStrata("TOOLTIP")
    chainTex = chainSignal:CreateTexture(nil, "OVERLAY"); chainTex:SetAllPoints()
    chainTex:SetColorTexture(unpack(CHAIN_SIGNAL))
    chainSignal:Hide()
end
function showChainSignal(on)
    if on then if chainSignal then chainSignal:Show() end else if chainSignal then chainSignal:Hide() end end
end

local function makeHealButton()
    healButton = CreateFrame("Button", "ForeverQuantFollowHealButton", UIParent, "SecureActionButtonTemplate")
    healButton:SetSize(34, 34); healButton:SetPoint("CENTER", UIParent, "CENTER", 0, -230)
    healButton:SetFrameStrata("MEDIUM"); healButton:RegisterForClicks("AnyDown")
    healButton:SetAttribute("type", "spell"); healButton:SetAttribute("spell", db.healSpell)
    healIcon = healButton:CreateTexture(nil, "ARTWORK"); healIcon:SetAllPoints(); healIcon:SetTexture("Interface\\Icons\\Spell_Nature_HealingWaveLesser")
    healLabel = healButton:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"); healLabel:SetPoint("BOTTOM", 0, -15); healLabel:SetText("治疗")
    healButton:SetAlpha(0.92)
    if healButton.SetScript then
        healButton:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT"); GameTooltip:AddLine("智能跟随 · 安全治疗按钮", 1, 1, 1)
            GameTooltip:AddLine("Shift+F9（电脑端助手看到粉红低血色块会按）", 0.9, 0.9, 0.9); GameTooltip:Show()
        end)
        healButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end
    local function tryBind(key)
        local before = select(2, pcall(GetBindingAction, key))
        if before and tostring(before) ~= "" and not tostring(before):find("ForeverQuantFollowHealButton", 1, true) then
            return false, { key = key, before = tostring(before), after = tostring(before), ret = "conflict", pcallOK = false }
        end
        local s, r = pcall(SetBindingClick, key, "ForeverQuantFollowHealButton", "LeftButton")
        local ok2, act = pcall(GetBindingAction, key)
        local after = ok2 and tostring(act or "") or ""
        local good = s and after:find("ForeverQuantFollowHealButton", 1, true) ~= nil
        if good and GetCurrentBindingSet and SaveBindings then pcall(SaveBindings, GetCurrentBindingSet()) end
        return good, { key = key, before = tostring(before or ""), after = after, ret = tostring(r), pcallOK = s }
    end
    F.TryBindHeal = tryBind
    local okBind, info = tryBind(HEAL_BINDING)
    local infoAlt = nil
    if not okBind then local ok2, i2 = tryBind(HEAL_BINDING_ALT); okBind, infoAlt = ok2, i2 end
    state.bound = okBind and true or false
    state.boundKey = okBind and (infoAlt and infoAlt.key or info.key) or nil
    state.bindInfo = info; state.bindInfoAlt = infoAlt
    state.bindErr = okBind and "OK" or ("bind failed: " .. tostring(info.after))
end

local function updateHealButton()
    if not healButton then return end
    local want = db.enabled and db.autoHeal and state.leaderUnit and UnitExists(state.leaderUnit)
    if not combat() then
        if state.secAttrUnit ~= state.leaderUnit or state.secAttrSpell ~= db.healSpell then
            healButton:SetAttribute("type", "spell"); healButton:SetAttribute("spell", db.healSpell)
            healButton:SetAttribute("unit", state.leaderUnit or "")
            state.secAttrUnit, state.secAttrSpell = state.leaderUnit, db.healSpell
        end
        if state.healButtonShown ~= (want and true or false) then
            healButton:SetShown(want and true or false); state.healButtonShown = want and true or false
        end
    end
end

local function makeSelfHealButton()
    selfHealButton = CreateFrame("Button", "ForeverQuantFollowSelfHealButton", UIParent, "SecureActionButtonTemplate")
    selfHealButton:SetSize(34, 34); selfHealButton:SetPoint("CENTER", UIParent, "CENTER", -44, -230)
    selfHealButton:SetFrameStrata("MEDIUM"); selfHealButton:RegisterForClicks("AnyDown")
    selfHealButton:SetAttribute("type", "spell"); selfHealButton:SetAttribute("spell", db.healSpell)
    selfHealButton:SetAttribute("unit", "player")
    selfHealIcon = selfHealButton:CreateTexture(nil, "ARTWORK"); selfHealIcon:SetAllPoints(); selfHealIcon:SetTexture("Interface\\Icons\\Spell_Nature_HealingWaveLesser")
    selfHealLabel = selfHealButton:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"); selfHealLabel:SetPoint("BOTTOM", 0, -15); selfHealLabel:SetText("自疗")
    selfHealButton:SetAlpha(0.92)
    if selfHealButton.SetScript then
        selfHealButton:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT"); GameTooltip:AddLine("智能跟随 · 安全自疗按钮", 1, 1, 1)
            GameTooltip:AddLine("Shift+F6（自己低于治疗线时由助手按）", 0.9, 0.9, 0.9); GameTooltip:Show()
        end)
        selfHealButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end
    local function tryBindSelf(key)
        local before = select(2, pcall(GetBindingAction, key))
        if before and tostring(before) ~= "" and not tostring(before):find("ForeverQuantFollowSelfHealButton", 1, true) then
            return false, { key = key, before = tostring(before), after = tostring(before), ret = "conflict", pcallOK = false }
        end
        local s, r = pcall(SetBindingClick, key, "ForeverQuantFollowSelfHealButton", "LeftButton")
        local ok2, act = pcall(GetBindingAction, key)
        local after = ok2 and tostring(act or "") or ""
        local good = s and after:find("ForeverQuantFollowSelfHealButton", 1, true) ~= nil
        if good and GetCurrentBindingSet and SaveBindings then pcall(SaveBindings, GetCurrentBindingSet()) end
        return good, { key = key, before = tostring(before or ""), after = after, ret = tostring(r), pcallOK = s }
    end
    F.TryBindSelfHeal = tryBindSelf
    local okBind, info = tryBindSelf(SELF_HEAL_BINDING)
    local infoAlt = nil
    if not okBind then local ok2, i2 = tryBindSelf(SELF_HEAL_BINDING_ALT); okBind, infoAlt = ok2, i2 end
    state.selfBound = okBind and true or false
    state.selfBoundKey = okBind and (infoAlt and infoAlt.key or info.key) or nil
    state.selfBindInfo = info; state.selfBindInfoAlt = infoAlt
    state.selfBindErr = okBind and "OK" or ("bind failed: " .. tostring(info.after))
end

local function updateSelfHealButton()
    if not selfHealButton then return end
    local want = db.enabled and db.autoHeal
    if not combat() then
        if state.selfHealAttrSpell ~= db.healSpell then
            selfHealButton:SetAttribute("type", "spell"); selfHealButton:SetAttribute("spell", db.healSpell)
            selfHealButton:SetAttribute("unit", "player")
            state.selfHealAttrSpell = db.healSpell
        end
        if state.selfHealButtonShown ~= (want and true or false) then
            selfHealButton:SetShown(want and true or false); state.selfHealButtonShown = want and true or false
        end
    end
end

local function buildHealColorCurve()
    -- 12.x 的 UnitHealthPercent 是保密值，不能比较/减法；游戏允许把它交给曲线在 C 侧着色。
    -- Step 曲线：低于阈值返回 pastel red，达到阈值返回 pastel green；助手只读屏幕颜色，不读血量。
    local cu = rawget(_G, "C_CurveUtil")
    local cc = rawget(_G, "CreateColor")
    local en = rawget(_G, "Enum")
    if type(cu) ~= "table" or type(cu.CreateColorCurve) ~= "function" then return nil, "缺少 C_CurveUtil.CreateColorCurve" end
    if type(cc) ~= "function" then return nil, "缺少 CreateColor" end
    local ok, curve = pcall(function() return cu.CreateColorCurve() end)
    if not ok or not curve then return nil, "CreateColorCurve 失败: " .. tostring(curve) end
    if curve.SetType then
        local step = type(en) == "table" and type(en.LuaCurveType) == "table" and en.LuaCurveType.Step or 1
        local okt, err = pcall(curve.SetType, curve, step)
        if not okt then return nil, "SetType 失败: " .. tostring(err) end
    end
    local oka, err = pcall(function()
        curve:AddPoint(0, cc(1.0, 0.45, 0.45, 1.0))
        curve:AddPoint(db.healPct / 100, cc(0.45, 1.0, 0.45, 1.0))
    end)
    if not oka then return nil, "AddPoint 失败: " .. tostring(err) end
    return curve
end

local function healTick()
    if not db.enabled or not db.autoHeal then showHealSignal(false); state.healMeterShown = false; state.healMonitorMsg = nil; return end
    local function hideMeter() showHealSignal(false); state.healMeterShown = false end
    if not state.bound then setStatus("治疗键绑定失败：" .. tostring(state.bindErr or "未知")); hideMeter(); return end
    local u = state.leaderUnit
    if not u or not UnitExists(u) or state.secAttrUnit ~= u or state.secAttrSpell ~= db.healSpell then hideMeter(); return end
    if UnitIsDeadOrGhost and UnitIsDeadOrGhost(u) then hideMeter(); return end
    if UnitIsDeadOrGhost and UnitIsDeadOrGhost("player") then hideMeter(); return end
    if UnitCastingInfo then local okc, c = pcall(UnitCastingInfo, "player"); if okc and c then hideMeter(); return end end
    if UnitChannelInfo then local okc, c = pcall(UnitChannelInfo, "player"); if okc and c then hideMeter(); return end end
    local t = now()
    if t < (state.healRetryBlockUntil or 0) then hideMeter(); return end
    local d2 = unitDistance(u)
    if d2 and d2 > 45 * 45 then hideMeter(); return end
    if state.healCurvePct ~= db.healPct or not state.healCurve then
        local curve, err = buildHealColorCurve()
        state.healCurve, state.healCurvePct, state.healCurveErr = curve, db.healPct, err
        if not curve then
            hideMeter()
            logLine("自动治疗曲线构建失败：" .. tostring(err), false)
            setStatus("自动治疗不可用：" .. tostring(err))
            return
        end
    end
    if type(UnitHealthPercent) ~= "function" then hideMeter(); state.healBlocked = true; setStatus("自动治疗不可用：缺少 UnitHealthPercent"); return end
    local okh, color = pcall(UnitHealthPercent, u, true, state.healCurve)
    if not okh or not color or type(color.GetRGBA) ~= "function" then
        hideMeter(); state.healBlocked = true
        if not state.healBlockedLogged then state.healBlockedLogged = true; logLine("自动治疗：未能取得保密血量颜色：" .. tostring(color), false) end
        return
    end
    local okc, r, g, b, a = pcall(color.GetRGBA, color)
    if not okc or r == nil then hideMeter(); state.healBlocked = true; return end
    local okv, verr = pcall(healTex.SetVertexColor, healTex, r, g, b, a)
    if not okv then
        hideMeter(); state.healBlocked = true
        if not state.healBlockedLogged then state.healBlockedLogged = true; logLine("自动治疗：血量颜色上屏失败：" .. tostring(verr), false) end
        return
    end
    state.healBlocked = false
    showHealSignal(true); state.healMeterShown = true
    if state.healCurveLoggedPct ~= db.healPct then
        state.healCurveLoggedPct = db.healPct
        logLine(string.format("自动治疗就绪：低于 %d%% 时游戏安全曲线把左上色块变红，助手据此按 Shift+F9（%s）", db.healPct, db.healSpell), false)
    end
    local msg = string.format("自动治疗待命：自己或 %s 低于 %d%% 自动施放 %s", tostring(state.leaderName), db.healPct, db.healSpell)
    if state.healMonitorMsg ~= msg then state.healMonitorMsg = msg; setStatus(msg) end
end

local function selfHealTick()
    local function hideSelfMeter() showSelfHealSignal(false); state.selfHealMeterShown = false end
    if not db.enabled or not db.autoHeal then hideSelfMeter(); state.selfHealMonitorMsg = nil; return end
    if not state.selfBound then
        if not state.selfBindWarned then state.selfBindWarned = true; logLine("自疗键绑定失败：" .. tostring(state.selfBindErr or "未知"), false) end
        hideSelfMeter(); return
    end
    if UnitIsDeadOrGhost then local ok, d = pcall(UnitIsDeadOrGhost, "player"); if ok and not secret(d) and d then hideSelfMeter(); return end end
    if UnitCastingInfo then local ok, c = pcall(UnitCastingInfo, "player"); if ok and c then hideSelfMeter(); return end end
    if UnitChannelInfo then local ok, c = pcall(UnitChannelInfo, "player"); if ok and c then hideSelfMeter(); return end end
    local t = now()
    if t < (state.healRetryBlockUntil or 0) then hideSelfMeter(); return end
    if state.healCurvePct ~= db.healPct or not state.healCurve then
        local curve, err = buildHealColorCurve()
        state.healCurve, state.healCurvePct, state.healCurveErr = curve, db.healPct, err
        if not curve then hideSelfMeter(); logLine("自动治疗曲线构建失败：" .. tostring(err), false); return end
    end
    if type(UnitHealthPercent) ~= "function" then hideSelfMeter(); state.selfHealBlocked = true; return end
    local okh, color = pcall(UnitHealthPercent, "player", true, state.healCurve)
    if not okh or not color or type(color.GetRGBA) ~= "function" then
        hideSelfMeter(); state.selfHealBlocked = true
        if not state.selfHealBlockedLogged then state.selfHealBlockedLogged = true; logLine("自动自疗：未能取得自己的保密血量颜色", false) end
        return
    end
    local okc, r, g, b, a = pcall(color.GetRGBA, color)
    if not okc or r == nil then hideSelfMeter(); state.selfHealBlocked = true; return end
    local okv, verr = pcall(selfHealTex.SetVertexColor, selfHealTex, r, g, b, a)
    if not okv then
        hideSelfMeter(); state.selfHealBlocked = true
        if not state.selfHealBlockedLogged then state.selfHealBlockedLogged = true; logLine("自动自疗：血量颜色上屏失败：" .. tostring(verr), false) end
        return
    end
    state.selfHealBlocked = false
    showSelfHealSignal(true); state.selfHealMeterShown = true
    if state.selfHealLoggedPct ~= db.healPct then
        state.selfHealLoggedPct = db.healPct
        logLine(string.format("自动自疗就绪：自己低于 %d%% 时粉红色块 → 助手按 Shift+F6（%s）", db.healPct, db.healSpell), false)
    end
    local msg = string.format("自动治疗待命：自己或 %s 低于 %d%% 自动施放 %s", tostring(state.leaderName), db.healPct, db.healSpell)
    if state.selfHealMonitorMsg ~= msg then state.selfHealMonitorMsg = msg; if state.healMonitorMsg ~= msg then state.healMonitorMsg = msg; setStatus(msg) end end
end

-- ---------------------------------------------------------------------------
-- 自动地震术：只补战士正在战斗的目标；蓝量阈值由保密曲线着色，助手只看亮蓝色脉冲。
-- ---------------------------------------------------------------------------
local chainButton, chainIcon, chainLabel
local function makeChainButton()
    chainButton = CreateFrame("Button", "ForeverQuantFollowChainButton", UIParent, "SecureActionButtonTemplate")
    chainButton:SetSize(34, 34); chainButton:SetPoint("CENTER", UIParent, "CENTER", 44, -230)
    chainButton:SetFrameStrata("MEDIUM"); chainButton:RegisterForClicks("AnyDown")
    chainButton:SetAttribute("type", "spell"); chainButton:SetAttribute("spell", db.chainSpell)
    chainIcon = chainButton:CreateTexture(nil, "ARTWORK"); chainIcon:SetAllPoints(); chainIcon:SetTexture("Interface\\Icons\\Spell_Nature_EarthShock")
    chainLabel = chainButton:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"); chainLabel:SetPoint("BOTTOM", 0, -15); chainLabel:SetText("地震术")
    chainButton:SetAlpha(0.92)
    if chainButton.SetScript then
        chainButton:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT"); GameTooltip:AddLine("智能跟随 · 安全地震术按钮", 1, 1, 1)
            GameTooltip:AddLine("Shift+F7；目标=当前跟随队友的目标", 0.9, 0.9, 0.9); GameTooltip:Show()
        end)
        chainButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end
    local function tryBindChain(key)
        local before = select(2, pcall(GetBindingAction, key))
        if before and tostring(before) ~= "" and not tostring(before):find("ForeverQuantFollowChainButton", 1, true) then
            return false, { key = key, before = tostring(before), after = tostring(before), ret = "conflict", pcallOK = false }
        end
        local s, r = pcall(SetBindingClick, key, "ForeverQuantFollowChainButton", "LeftButton")
        local ok2, act = pcall(GetBindingAction, key)
        local after = ok2 and tostring(act or "") or ""
        local good = s and after:find("ForeverQuantFollowChainButton", 1, true) ~= nil
        if good and GetCurrentBindingSet and SaveBindings then pcall(SaveBindings, GetCurrentBindingSet()) end
        return good, { key = key, before = tostring(before or ""), after = after, ret = tostring(r), pcallOK = s }
    end
    F.TryBindChain = tryBindChain
    local okBind, info = tryBindChain(CHAIN_BINDING)
    local infoAlt = nil
    if not okBind then local ok2, i2 = tryBindChain(CHAIN_BINDING_ALT); okBind, infoAlt = ok2, i2 end
    state.chainBound = okBind and true or false
    state.chainBoundKey = okBind and (infoAlt and infoAlt.key or info.key) or nil
    state.chainBindInfo = info; state.chainBindInfoAlt = infoAlt
    state.chainBindErr = okBind and "OK" or ("bind failed: " .. tostring(info.after))
end

local function updateChainButton()
    if not chainButton then return end
    local want = db.enabled and db.autoChain and state.leaderUnit and UnitExists(state.leaderUnit)
    if not combat() then
        local targetToken = ""
        if state.leaderUnit then targetToken = (state.leaderUnit == "target") and "targettarget" or (state.leaderUnit .. "target") end
        if state.chainAttrUnit ~= targetToken or state.chainAttrSpell ~= db.chainSpell then
            chainButton:SetAttribute("type", "spell"); chainButton:SetAttribute("spell", db.chainSpell)
            chainButton:SetAttribute("unit", targetToken)
            state.chainAttrUnit, state.chainAttrSpell = targetToken, db.chainSpell
        end
        local wanted = want and targetToken ~= "" and true or false
        if state.chainButtonShown ~= wanted then chainButton:SetShown(wanted); state.chainButtonShown = wanted end
    end
end

local function buildChainManaCurve()
    local cu = rawget(_G, "C_CurveUtil")
    local cc = rawget(_G, "CreateColor")
    local en = rawget(_G, "Enum")
    if type(cu) ~= "table" or type(cu.CreateColorCurve) ~= "function" then return nil, "缺少 C_CurveUtil.CreateColorCurve" end
    if type(cc) ~= "function" then return nil, "缺少 CreateColor" end
    local ok, curve = pcall(function() return cu.CreateColorCurve() end)
    if not ok or not curve then return nil, "CreateColorCurve 失败: " .. tostring(curve) end
    if curve.SetType then
        local step = type(en) == "table" and type(en.LuaCurveType) == "table" and en.LuaCurveType.Step or 1
        local okt, err = pcall(curve.SetType, curve, step)
        if not okt then return nil, "SetType 失败: " .. tostring(err) end
    end
    local pct = tonumber(db.chainManaPct) or 60
    local oka, err = pcall(function()
        curve:AddPoint(0, cc(0.18, 0.25, 0.50, 1.0))
        curve:AddPoint(pct / 100, cc(0.45, 0.85, 1.00, 1.0))
    end)
    if not oka then return nil, "AddPoint 失败: " .. tostring(err) end
    return curve
end

local function chainTick(t)
    local function hideChain() showChainSignal(false); state.chainMeterShown = false end
    if not db.enabled or not db.autoChain then hideChain(); state.chainMonitorMsg = nil; return end
    if not state.chainBound then hideChain(); return end
    if UnitIsDeadOrGhost then local ok, d = pcall(UnitIsDeadOrGhost, "player"); if ok and not secret(d) and d then hideChain(); return end end
    if UnitCastingInfo then local ok, c = pcall(UnitCastingInfo, "player"); if ok and c then hideChain(); return end end
    if UnitChannelInfo then local ok, c = pcall(UnitChannelInfo, "player"); if ok and c then hideChain(); return end end
    local u = state.leaderUnit
    if not u or not UnitExists(u) then hideChain(); return end
    local okud, ud = pcall(UnitIsDeadOrGhost, u)
    if okud and not secret(ud) and ud then hideChain(); return end
    local lt = (u == "target") and "targettarget" or (u .. "target")
    if not lt or lt == "" or not UnitExists(lt) then hideChain(); return end
    local oktd, td = pcall(UnitIsDeadOrGhost, lt)
    if oktd and not secret(td) and td then hideChain(); return end
    local oka, attackable = pcall(UnitCanAttack, "player", lt)
    if not oka or secret(attackable) or not attackable then hideChain(); return end
    local okc, leaderFight = pcall(UnitAffectingCombat, u)
    if not okc or secret(leaderFight) or not leaderFight then hideChain(); return end
    local d2 = unitDistance(lt)
    if d2 and d2 > 30 * 30 then hideChain(); return end
    local pulseActive = state.chainPulseUntil and t < state.chainPulseUntil
    if not pulseActive then
        if t < (state.nextChainAt or -1e9) then hideChain(); return end
        state.chainPulseUntil = t + 0.6
        state.nextChainAt = t + 6.0
    end
    if state.chainCurvePct ~= db.chainManaPct or not state.chainCurve then
        local curve, err = buildChainManaCurve()
        state.chainCurve, state.chainCurvePct, state.chainCurveErr = curve, db.chainManaPct, err
        if not curve then
            hideChain(); logLine("自动地震术蓝量曲线构建失败：" .. tostring(err), false)
            setStatus("自动地震术不可用：" .. tostring(err)); return
        end
    end
    if type(UnitPowerPercent) ~= "function" then hideChain(); state.chainBlocked = true; setStatus("自动地震术不可用：缺少 UnitPowerPercent"); return end
    local okp, color = pcall(UnitPowerPercent, "player", 0, false, state.chainCurve)
    if not okp or not color or type(color.GetRGBA) ~= "function" then
        hideChain(); state.chainBlocked = true
        if not state.chainBlockedLogged then state.chainBlockedLogged = true; logLine("自动地震术：未能取得保密法力颜色：" .. tostring(color), false) end
        return
    end
    local okc2, r, g, b, a = pcall(color.GetRGBA, color)
    if not okc2 or r == nil then hideChain(); state.chainBlocked = true; return end
    local okv, verr = pcall(chainTex.SetVertexColor, chainTex, r, g, b, a)
    if not okv then
        hideChain(); state.chainBlocked = true
        if not state.chainBlockedLogged then state.chainBlockedLogged = true; logLine("自动地震术：法力颜色上屏失败：" .. tostring(verr), false) end
        return
    end
    state.chainBlocked = false
    showChainSignal(true); state.chainMeterShown = true
    state.chainTargetToken = lt; state.chainTargetName = UnitName(lt) or "?"
    if state.chainCurveLoggedPct ~= db.chainManaPct then
        state.chainCurveLoggedPct = db.chainManaPct
        logLine(string.format("自动地震术就绪：%s，蓝量≥%d%%时亮蓝脉冲 → Shift+F7 对 %s 施放", tostring(db.chainSpell), db.chainManaPct, tostring(state.chainTargetName)), false)
    end
    local msg = string.format("地震术待命：蓝≥%d%% → %s 的目标 %s", db.chainManaPct, tostring(state.leaderName), tostring(state.chainTargetName))
    if state.chainMonitorMsg ~= msg then state.chainMonitorMsg = msg; setStatus(msg) end
end

-- ---------------------------------------------------------------------------
-- 事件
-- ---------------------------------------------------------------------------
local events = CreateFrame("Frame", "ForeverQuantFollowEvents", UIParent)
local function onEvent(_, event, ...)
    if event == "LOOT_OPENED" and db.enabled and db.autoLoot then
        if C_Timer and C_Timer.After then C_Timer.After(0.22, sweepLoot) else sweepLoot() end
    elseif event == "LOOT_BIND_CONFIRM" and db.enabled and db.autoLoot then
        local a1 = ...
        if ConfirmLootSlot and a1 then pcall(ConfirmLootSlot, a1) end
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        local a1, a2 = ...
        if a1 == "player" and type(a2) == "string" and a2:find(db.healSpell, 1, true) then
            state.lastHealOk = now(); state.lastHealOkSpell = a2
            setStatus("已施放 " .. a2 .. "（自己或队友低血）")
            logLine("治疗成功施放：" .. a2 .. "（自己或队友低血）", false)
        end
        if a1 == "player" and type(a2) == "string" and a2:find(db.chainSpell, 1, true) then
            state.lastChainOk = now(); state.lastChainOkSpell = a2
            state.chainPulseUntil = now(); state.nextChainAt = now() + 6.0
            showChainSignal(false); state.chainMeterShown = false
            setStatus("已施放 " .. a2 .. " → " .. tostring(state.chainTargetName or "战士目标"))
            logLine("地震术成功施放：" .. a2 .. " → " .. tostring(state.chainTargetName or "?"), false)
        end
    elseif event == "UNIT_SPELLCAST_FAILED" or event == "UNIT_SPELLCAST_INTERRUPTED" then
        local a1, a2 = ...
        if a1 == "player" and type(a2) == "string" then
            if a2:find(db.healSpell, 1, true) then
                state.lastHealFail = now(); state.lastHealFailSpell = a2
                state.healRetryBlockUntil = now() + 1.5
                state.healMeterShown = false; showHealSignal(false)
                setStatus("治疗未成功：" .. a2 .. "（可能距离/视野/缺血/法力）")
            elseif isGatherSpellName(a2) and state.gatherActive then
                state.gatherInterrupted = true
                logLine("采集被打断：" .. a2, false)
            elseif a2:find(db.chainSpell, 1, true) then
                state.lastChainFail = now(); state.lastChainFailSpell = a2
                state.chainPulseUntil = now(); state.nextChainAt = now() + 4.0
                showChainSignal(false); state.chainMeterShown = false
                setStatus("地震术未成功：" .. a2 .. "（蓝量/射程/冷却）")
                logLine("地震术未成功施放：" .. a2, false)
            end
        end
    elseif event == "GROUP_ROSTER_UPDATE" or event == "PARTY_MEMBERS_CHANGED" or event == "PLAYER_TARGET_CHANGED" or event == "UNIT_CONNECTION" or event == "PLAYER_ENTERING_WORLD" or event == "PLAYER_REGEN_ENABLED" then
        state.lastLeaderScan = 0
    else
        onQuestEvent(event)
    end
end
for _, ev in ipairs({ "GOSSIP_SHOW", "QUEST_GREETING", "QUEST_DETAIL", "QUEST_PROGRESS", "QUEST_COMPLETE", "QUEST_ACCEPTED", "QUEST_TURNED_IN",
    "LOOT_OPENED", "LOOT_BIND_CONFIRM", "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_INTERRUPTED",
    "GROUP_ROSTER_UPDATE", "PARTY_MEMBERS_CHANGED", "PLAYER_TARGET_CHANGED", "UNIT_CONNECTION", "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED" }) do
    pcall(events.RegisterEvent, events, ev)
end
events:SetScript("OnEvent", function(...) pcall(onEvent, ...) end)

local function processPending()
    local p = state.pending
    if not p or now() < p.at then return end
    state.pending = nil
    local ok, err = pcall(p.fn)
    if not ok then setStatus(p.name .. "出错：" .. tostring(err)); logLine("自动" .. p.name .. "出错：" .. tostring(err)) end
end

local function updateLoop()
    local t = now()
    if state.followSignalUntil and t >= state.followSignalUntil then showFollowSignal(false); state.followSignalUntil = nil end
    if state.interactSignalUntil and t >= state.interactSignalUntil then showInteractSignal(false); state.interactSignalUntil = nil end
    if not combat() then
        local key = state.boundKey or HEAL_BINDING
        local okA, act = pcall(GetBindingAction, key)
        local action = okA and tostring(act or "") or ""
        state.bindingAction = action
        if not action:find("ForeverQuantFollowHealButton", 1, true) and t >= (state.bindRetryAt or 0) then
            state.bindRetryAt = t + 1.0
            local okB, info = F.TryBindHeal(HEAL_BINDING)
            local altInfo = nil
            if not okB then local okC, i2 = F.TryBindHeal(HEAL_BINDING_ALT); okB, altInfo = okC, i2 end
            state.bound = okB and true or false
            state.boundKey = okB and ((altInfo and altInfo.key) or info.key) or nil
            state.bindInfo, state.bindInfoAlt = info, altInfo
            state.bindErr = okB and "OK" or "bind failed"
            if okB then state.bindingAction = "CLICK ForeverQuantFollowHealButton:LeftButton" end
        end
        local ckey = state.chainBoundKey or CHAIN_BINDING
        local okCA, actCA = pcall(GetBindingAction, ckey)
        local caction = okCA and tostring(actCA or "") or ""
        state.chainBindingAction = caction
        if not caction:find("ForeverQuantFollowChainButton", 1, true) and t >= (state.chainBindRetryAt or 0) then
            state.chainBindRetryAt = t + 1.0
            local okCB, infoC = F.TryBindChain(CHAIN_BINDING)
            local altInfoC = nil
            if not okCB then local okCC, i2c = F.TryBindChain(CHAIN_BINDING_ALT); okCB, altInfoC = okCC, i2c end
            state.chainBound = okCB and true or false
            state.chainBoundKey = okCB and ((altInfoC and altInfoC.key) or infoC.key) or nil
            state.chainBindInfo, state.chainBindInfoAlt = infoC, altInfoC
            state.chainBindErr = okCB and "OK" or ("bind failed: " .. tostring(infoC.after))
            if okCB then state.chainBindingAction = "CLICK ForeverQuantFollowChainButton:LeftButton" end
        end
        local skey = state.selfBoundKey or SELF_HEAL_BINDING
        local okSA, actSA = pcall(GetBindingAction, skey)
        local saction = okSA and tostring(actSA or "") or ""
        state.selfBindingAction = saction
        if not saction:find("ForeverQuantFollowSelfHealButton", 1, true) and t >= (state.selfBindRetryAt or 0) then
            state.selfBindRetryAt = t + 1.0
            local okSB, infoS = F.TryBindSelfHeal(SELF_HEAL_BINDING)
            local altInfoS = nil
            if not okSB then local okSC, i2s = F.TryBindSelfHeal(SELF_HEAL_BINDING_ALT); okSB, altInfoS = okSC, i2s end
            state.selfBound = okSB and true or false
            state.selfBoundKey = okSB and ((altInfoS and altInfoS.key) or infoS.key) or nil
            state.selfBindInfo, state.selfBindInfoAlt = infoS, altInfoS
            state.selfBindErr = okSB and "OK" or ("bind failed: " .. tostring(infoS.after))
            if okSB then state.selfBindingAction = "CLICK ForeverQuantFollowSelfHealButton:LeftButton" end
        end
    end
    if t - (state.lastLeaderScan or 0) > 0.5 then updateLeader() end
    syncAutoLoot(db.enabled and db.autoLoot and true or false)
    if not db.enabled then
        showHealSignal(false); state.healSignalOn = false; showSelfHealSignal(false); state.selfHealMeterShown = false
        showFollowSignal(false); state.followSignalUntil = nil
        showInteractSignal(false); state.interactSignalUntil = nil
        showChainSignal(false); state.chainMeterShown = false; state.chainPulseUntil = nil; state.nextChainAt = nil
        state.followPending = nil; state.followFailureStreak = 0
        state.gatherActive = false; state.gatherSpell = nil; state.gatherEndAt = nil; state.gatherLootWaitAt = nil; state.gatherGuid = nil
        restoreSoftInteractCvars()
        updateHealButton(); updateSelfHealButton(); updateChainButton(); return
    end
    processPending()
    gatherTick(t)
    autoInteractTick(t)
    followTick()
    updateHealButton()
    healTick()
    updateSelfHealButton()
    selfHealTick()
    updateChainButton()
    chainTick(t)
end

-- ---------------------------------------------------------------------------
-- 诊断 & 命令
-- ---------------------------------------------------------------------------
function F.WriteDiag(quiet)
    local d = { at = time(), player = UnitName and UnitName("player") or "" }
    if UnitClass then local okc, _, cls = pcall(UnitClass, "player"); if okc then d.class = cls end end
    d.healthProbe = {}
    local hu = state.leaderUnit or "player"
    for _, fn in ipairs({ "UnitHealth", "UnitHealthMax", "UnitHealthPercent" }) do
        local f = _G[fn]
        if type(f) == "function" then
            local okh, v = pcall(f, hu)
            d.healthProbe[fn] = { ok = okh, kind = okh and type(v) or nil, secret = okh and secret(v) or nil, value = okh and not secret(v) and type(v) == "number" and string.format("%.4f", v) or nil }
        end
    end
    local ok, a,b,c,dv = pcall(GetBuildInfo); if ok then d.build = { a,b,c,dv } end
    local names = { "FollowUnit", "RunMacroText", "AcceptQuest", "CompleteQuest", "GetQuestReward", "GetNumQuestChoices", "IsQuestCompletable",
        "GetTitleText", "SelectGossipOption", "SelectGossipAvailableQuest", "SelectGossipActiveQuest", "GetNumActiveQuests", "GetNumAvailableQuests",
        "GetNumLootItems", "LootSlot", "ConfirmLootSlot", "SetBindingClick", "GetBindingAction", "UnitDistanceSquared", "CheckInteractDistance", "UnitHealthPercent", "issecretvalue",
        "UnitIsConnected", "UnitDistanceSquared", "IsSpellInRange", "UnitCastingInfo", "UnitChannelInfo", "UnitHealth", "UnitHealthMax", "GetUnitSpeed", "SendChatMessage", "UnitInParty", "UnitInRaid",
        "InCombatLockdown", "IsShiftKeyDown", "GetCVar", "SetCVar", "CastSpellByName", "CastSpellByID",
        "UnitGUID", "UnitIsGameObject", "UnitIsInteractable", "UnitIsInInteractRange", "InteractUnit", "SetBinding", "UnitIsPlayer", "UnitIsDeadOrGhost" }
    d.api = {}
    for _, n in ipairs(names) do d.api[n] = type(_G[n]) end
    d.gossip = {}
    local cg = rawget(_G, "C_GossipInfo")
    if type(cg) == "table" then for _, n in ipairs({ "GetActiveQuests", "GetAvailableQuests", "SelectActiveQuest", "SelectAvailableQuest", "GetOptions", "SelectOption" }) do d.gossip[n] = type(cg[n]) end end
    d.frames = { GossipFrame = GossipFrame ~= nil, QuestFrame = QuestFrame ~= nil, LootFrame = LootFrame ~= nil }
    d.cvarAutoLoot = GetCVar and GetCVar("autoLootDefault") or nil
    local ok2, act = pcall(GetBindingAction, HEAL_BINDING); d.binding = { key = HEAL_BINDING, action = ok2 and act or nil }
    local ok3, act3 = pcall(GetBindingAction, HEAL_BINDING_ALT); d.bindingAlt = { key = HEAL_BINDING_ALT, action = ok3 and act3 or nil }
    d.bindInfo = state.bindInfo; d.bindInfoAlt = state.bindInfoAlt
    local oks, acts = pcall(GetBindingAction, state.selfBoundKey or SELF_HEAL_BINDING)
    d.selfHealBinding = { key = state.selfBoundKey or SELF_HEAL_BINDING, action = oks and acts or nil }
    d.selfBound = state.selfBound; d.selfBoundKey = state.selfBoundKey; d.selfBindErr = state.selfBindErr
    d.selfBindInfo = state.selfBindInfo; d.selfBindInfoAlt = state.selfBindInfoAlt
    local okf, actf = pcall(GetBindingAction, FOLLOW_BINDING); d.followBinding = { key = FOLLOW_BINDING, action = okf and actf or nil }
    local oki, acti = pcall(GetBindingAction, INTERACT_KEY); d.interactBinding = { key = INTERACT_KEY, action = oki and acti or nil }
    d.bound = state.bound; d.boundKey = state.boundKey; d.bindErr = state.bindErr
    d.leaderUnit = state.leaderUnit; d.leaderName = state.leaderName; d.leaderMode = state.leaderMode
    d.status = state.status; d.lastEvent = state.lastEvent
    d.healSpell = db.healSpell; d.healPct = db.healPct; d.settings = {}
    d.follow = { at = state.followAt, count = state.followCount, method = state.followMethod, err = state.lastFollowErr, target = state.leaderName,
        pending = state.followPending ~= nil, failures = state.followFailCount, failAt = state.lastFollowFailAt,
        callbackAt = state.lastComebackCall, callbackMsg = state.lastComebackMessage, callbackErr = state.lastComebackErr }
    d.heal = { blocked = state.healBlocked, blockedLogged = state.healBlockedLogged, meterShown = state.healMeterShown,
        curvePct = state.healCurvePct, curveErr = state.healCurveErr, retryBlockUntil = state.healRetryBlockUntil,
        lastOk = state.lastHealOk, lastFail = state.lastHealFail, tries = state.healTryCount, monitor = state.healMonitorMsg }
    d.selfHeal = { blocked = state.selfHealBlocked, blockedLogged = state.selfHealBlockedLogged,
        meterShown = state.selfHealMeterShown, loggedPct = state.selfHealLoggedPct, monitor = state.selfHealMonitorMsg }
    local probe = state.lastSoftTarget
    if probe == nil then local okp, p = pcall(getSoftTarget); if okp then probe = p end end
    d.softTarget = probe or false
    d.softApi = { UnitIsGameObject = type(_G.UnitIsGameObject), UnitIsInteractable = type(_G.UnitIsInteractable),
        UnitIsInInteractRange = type(_G.UnitIsInInteractRange), C_GameObjectInfo = type(rawget(_G, "C_GameObjectInfo")),
        GetGameObjectInfoByID = type(rawget(_G, "C_GameObjectInfo") and C_GameObjectInfo.GetGameObjectInfoByID),
        RequestLoadGameObjectByID = type(rawget(_G, "C_GameObjectInfo") and C_GameObjectInfo.RequestLoadGameObjectByID),
        InteractUnit = type(_G.InteractUnit), C_PlayerInteractionManager = type(rawget(_G, "C_PlayerInteractionManager")),
        C_TooltipInfo = type(rawget(_G, "C_TooltipInfo")), tooltipGetUnit = type(rawget(_G, "C_TooltipInfo") and C_TooltipInfo.GetUnit) }
    d.interact = { count = state.interactCount, last = state.interactLast, bindErr = state.interactBindErr,
        bindAction = state.interactBindAction, signalUntil = state.interactSignalUntil, holdUntil = state.interactHoldUntil,
        cvarSoftTargetInteract = GetCVar and GetCVar("SoftTargetInteract") or nil }
    local okch, actch = pcall(GetBindingAction, state.chainBoundKey or CHAIN_BINDING)
    d.chainBinding = { key = state.chainBoundKey or CHAIN_BINDING, action = okch and actch or nil }
    d.chain = { bound = state.chainBound, boundKey = state.chainBoundKey, bindErr = state.chainBindErr, bindInfo = state.chainBindInfo,
        targetToken = state.chainTargetToken, target = state.chainTargetName, pulseUntil = state.chainPulseUntil,
        nextAt = state.nextChainAt, meterShown = state.chainMeterShown, curvePct = state.chainCurvePct,
        curveErr = state.chainCurveErr, blocked = state.chainBlocked, blockedLogged = state.chainBlockedLogged,
        lastOk = state.lastChainOk, lastOkSpell = state.lastChainOkSpell, lastFail = state.lastChainFail,
        lastFailSpell = state.lastChainFailSpell, monitor = state.chainMonitorMsg }
    d.chainApi = { UnitPower = type(_G.UnitPower), UnitPowerMax = type(_G.UnitPowerMax), UnitPowerPercent = type(_G.UnitPowerPercent),
        UnitCanAttack = type(_G.UnitCanAttack), UnitAffectingCombat = type(_G.UnitAffectingCombat), UnitIsDeadOrGhost = type(_G.UnitIsDeadOrGhost) }
    d.gather = { active = state.gatherActive, spell = state.gatherSpell, startedAt = state.gatherStartedAt,
        lastFinishedAt = state.lastGatherFinishedAt, start = state.lastGatherStart, startNotified = state.lastGatherStartNotified,
        result = state.lastGatherResult, notified = state.lastGatherNotified, interrupted = state.gatherInterrupted,
        lootSeen = state.gatherLootSeen, lastGroupSay = state.lastGroupSay, sayErr = state.lastGroupSayErr }
    for k, v in pairs(DEFAULTS) do d.settings[k] = db[k] end
    d.log = {}
    for i = math.max(1, #db.log - 39), #db.log do d.log[#d.log + 1] = db.log[i] end
    db.diag = d
    if not quiet then print("|cff55ccffFQ跟随|r 诊断已写入 ForeverQuantFollowDB.diag，重载存档后可在电脑端读取。") end
end

local function boolOnOff(s)
    s = string.lower(trim(s))
    if s == "on" or s == "1" or s == "true" or s == "开" then return true end
    if s == "off" or s == "0" or s == "false" or s == "关" then return false end
end

local function slash(msg)
    local cmd, rest = tostring(msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = string.lower(cmd or ""); rest = trim(rest or "")
    local v = boolOnOff(rest)
    if cmd == "" or cmd == "show" then F.Toggle()
    elseif cmd == "on" or cmd == "enable" then db.enabled = true; syncAutoLoot(db.autoLoot); logLine("命令：总开关开", true); setStatus("已启用"); F.RefreshUI()
    elseif cmd == "off" or cmd == "disable" then db.enabled = false; state.pending = nil; state.followPending = nil; state.followFailureStreak = 0; showHealSignal(false); syncAutoLoot(false); logLine("命令：总开关关", true); setStatus("已停用"); F.RefreshUI()
    elseif cmd == "follow" then if v == nil then db.autoFollow = not db.autoFollow else db.autoFollow = v end; logLine("自动恢复跟随：" .. (db.autoFollow and "开" or "关"), true); F.RefreshUI()
    elseif cmd == "chest" then if v == nil then db.autoChest = not db.autoChest else db.autoChest = v end; logLine("自动开箱子：" .. (db.autoChest and "开" or "关"), true); F.RefreshUI()
    elseif cmd == "questobj" or cmd == "qitem" then if v == nil then db.autoQuestObj = not db.autoQuestObj else db.autoQuestObj = v end; logLine("自动交互任务物品：" .. (db.autoQuestObj and "开" or "关"), true); F.RefreshUI()
    elseif cmd == "gather" then if v == nil then db.autoGather = not db.autoGather else db.autoGather = v end; logLine("自动采集：" .. (db.autoGather and "开" or "关"), true); F.RefreshUI()
    elseif cmd == "chain" then if v == nil then db.autoChain = not db.autoChain else db.autoChain = v end; logLine("自动地震术：" .. (db.autoChain and "开" or "关"), true); F.RefreshUI()
    elseif cmd == "chainmana" then local n = tonumber(rest); if n then db.chainManaPct = math.max(5, math.min(95, math.floor(n))); logLine("地震术蓝量阈值：" .. db.chainManaPct .. "%", true) else print("用法：/fqfollow chainmana 60") end; F.RefreshUI()
    elseif cmd == "chainspell" then if rest ~= "" then db.chainSpell = rest; state.chainAttrSpell = nil; logLine("地震术法术：" .. rest, true) else print("当前地震术法术：" .. db.chainSpell) end; F.RefreshUI()
    elseif cmd == "quest" or cmd == "quests" then if v == nil then db.autoAccept = not db.autoAccept; db.autoTurnIn = db.autoAccept else db.autoAccept = v; db.autoTurnIn = v end; logLine("自动任务交接：" .. ((db.autoAccept or db.autoTurnIn) and "开" or "关"), true); F.RefreshUI()
    elseif cmd == "accept" then if v == nil then db.autoAccept = not db.autoAccept else db.autoAccept = v end; F.RefreshUI()
    elseif cmd == "turnin" then if v == nil then db.autoTurnIn = not db.autoTurnIn else db.autoTurnIn = v end; F.RefreshUI()
    elseif cmd == "reward" then if v == nil then db.autoReward = not db.autoReward else db.autoReward = v end; logLine("自动选奖励：" .. (db.autoReward and "开" or "关"), true); F.RefreshUI()
    elseif cmd == "loot" then if v == nil then db.autoLoot = not db.autoLoot else db.autoLoot = v end; logLine("自动拾取：" .. (db.autoLoot and "开" or "关"), true); F.RefreshUI()
    elseif cmd == "call" or cmd == "callback" then if v == nil then db.autoCallBack = not db.autoCallBack else db.autoCallBack = v end; logLine("跟丢时小队呼叫：" .. (db.autoCallBack and "开" or "关"), true); F.RefreshUI()
    elseif cmd == "heal" then
        if rest == "on" or rest == "off" then if v == nil then db.autoHeal = not db.autoHeal else db.autoHeal = v end; logLine("自动治疗：" .. (db.autoHeal and "开" or "关"), true)
        else local n = tonumber(rest); if n then db.healPct = math.max(5, math.min(95, math.floor(n))); logLine("治疗阈值：" .. db.healPct .. "%", true) else print("用法：/fqfollow heal 65 | heal on|off") end end
        F.RefreshUI()
    elseif cmd == "spell" then if rest ~= "" then db.healSpell = rest; state.secAttrSpell = nil; logLine("治疗法术：" .. rest, true) else print("当前治疗法术：" .. db.healSpell) end; F.RefreshUI()
    elseif cmd == "leader" then db.leader = rest; if state.leaderEdit then state.leaderEdit:SetText(rest) end; state.lastLeaderScan = 0; logLine(rest == "" and "跟随对象：自动选队友" or ("跟随对象：" .. rest), true); F.RefreshUI()
    elseif cmd == "target" then F.UpdateLeader(); logLine("当前跟随对象：" .. tostring(state.leaderName) .. " (" .. tostring(state.leaderMode) .. ")", true); F.RefreshUI()
    elseif cmd == "status" then
        F.UpdateLeader(); local msg = string.format("enabled=%s follow=%s call=%s chest=%s questobj=%s gather=%s chain=%s(mana>=%d%%,%s) accept=%s turnin=%s reward=%s loot=%s heal=%s(%d%%,%s) leader=%s[%s] status=%s",
            tostring(db.enabled), tostring(db.autoFollow), tostring(db.autoCallBack), tostring(db.autoChest), tostring(db.autoQuestObj), tostring(db.autoGather), tostring(db.autoChain), tonumber(db.chainManaPct) or 60, tostring(db.chainSpell), tostring(db.autoAccept), tostring(db.autoTurnIn), tostring(db.autoReward), tostring(db.autoLoot), tostring(db.autoHeal), db.healPct, db.healSpell, tostring(state.leaderName), tostring(state.leaderMode), state.status)
        print("|cff55ccffFQ跟随|r " .. msg)
    elseif cmd == "diag" then F.WriteDiag()
    elseif cmd == "now" then followTick(); if state.lastFollowTry == now() then logLine("已发跟随请求：" .. tostring(state.followMethod or state.lastFollowErr), true) end
    else print("ForeverQuant 智能跟随：/fqfollow · on|off · follow [on|off] · call [on|off] · chest/questobj/gather [on|off] · chain [on|off] · chainmana 60 · chainspell 地震术 · quest [on|off] · accept/turnin/reward/loot/heal [on|off] · heal 65 · spell 治疗波 · leader 名字 · target · status · diag") end
end

-- ---------------------------------------------------------------------------
-- 初始化
-- ---------------------------------------------------------------------------
local function init()
    buildUI()
    buildMinimapButton()
    makeFollowSignal()
    makeInteractSignal()
    makeHealSignal()
    makeHealButton()
    makeSelfHealButton()
    makeChainSignal()
    makeChainButton()
    events:SetScript("OnUpdate", function(_, elapsed)
        state.acc = (state.acc or 0) + (elapsed or 0)
        if state.acc < 0.12 then return end
        state.acc = 0
        local ok, err = pcall(updateLoop)
        if not ok then state.status = "tick出错：" .. tostring(err); logLine(state.status) end
        F.RefreshUI()
    end)
    F.RefreshUI()
    state.status = db.enabled and "已启用" or "待启用：点上面的总开关或输入 /fqfollow on"
    F.RefreshUI()
    logLine("智能跟随插件已加载")
    if C_Timer and C_Timer.After then C_Timer.After(2.0, function() pcall(F.WriteDiag, true) end) end
end
F.Init = init

function F.Toggle()
    if not F.frame then return end
    if F.frame:IsShown() then F.frame:Hide(); return end
    F.UpdateLeader(); F.RefreshUI(); F.frame:Show()
end
function F.OnAddonCompartmentClick() F.Toggle() end
function ForeverQuantFollow_OnAddonCompartmentClick() F.Toggle() end

local loader = CreateFrame("Frame")
loader:RegisterEvent("ADDON_LOADED")
loader:SetScript("OnEvent", function(_, _, loadedName)
    if loadedName == ADDON and not F.loaded then
        initDB()
        F.db = db
        F.loaded = true
        init()
    end
end)
_G.FOREVERQUANT_FOLLOW_DEFAULTS = DEFAULTS
_G.FOREVERQUANT_FOLLOW = F

SLASH_FQFOLLOW1 = "/fqfollow"
SLASH_FQFOLLOW2 = "/fqf"
SLASH_FQFOLLOW3 = "/智能跟随"
function SlashCmdList.FQFOLLOW(msg) slash(msg) end
