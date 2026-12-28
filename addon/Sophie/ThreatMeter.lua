local _, ns = ...

-- "Threat meters" (Omen, KTM, etc) aren't built into Blizzard's own Recount/damage-meter addon,
-- so Sophie has a small one of her own. Deliberately minimal: a single draggable bar
-- showing YOUR OWN standing on your current target, nothing more - not a full raid threat list,
-- not a DPS-race meter. Reads Blizzard's own UnitDetailedThreatSituation(unit, targetUnit), the
-- same public API every Classic-era threat addon already uses - this is NOT combat-log parsing
-- (no CombatLogGetCurrentEventInfo involved anywhere), so none of DeathRecap.lua's own
-- ADDON_ACTION_FORBIDDEN history applies here.
--
-- UnitDetailedThreatSituation returns: isTanking, status, scaledPercent, rawPercent, threatValue.
-- status: 0 = not a real threat to this target at all: 1 = NOT tanking, but higher threat than
-- whoever is - you are about to pull it off them; 2 = tanking, but insecurely (someone else is
-- catching up); 3 = tanking securely (clear lead). That status is the whole feature - a bar fill +
-- color, plus a once-in-a-while spoken warning only on 1/2, never a running threat-per-second race.
--
-- Same simple poll pattern as every other local (non-AI) feature in this addon (EnemyPlayerAlert.lua,
-- NearbyPlayerActivity.lua, etc) rather than hand-wiring UNIT_THREAT_LIST_UPDATE/PLAYER_TARGET_
-- CHANGED event lifecycles - half a second is plenty responsive for a UI bar, and this avoids this
-- file needing its own register/unregister bookkeeping.
--
-- A second display mode, "group", ranks every grouped unit Blizzard will share threat data for on
-- the current target (via the same UnitDetailedThreatSituation call, just against party/raid unit
-- tokens instead of only "player") and shows the top 3 plus your own row if you're not already in
-- it. "solo" (the original single-bar-on-yourself behavior) stays the default - this is purely
-- additive. Not confirmed: whether Blizzard shares full-detail threat info for OTHER units' unit
-- tokens the same way it does for "player" on this server. If group mode's ranking looks wrong or
-- empty with other group members clearly fighting the same target, that assumption is the first
-- thing to check.

local POLL_SECONDS = 0.5
local WARNING_COOLDOWN = 20 -- don't re-warn on every single poll while status stays bad
local BAR_WIDTH, BAR_HEIGHT = 130, 15
local ROW_HEIGHT = 14
local MAX_RANK_ROWS = 4 -- top 3 + a separate "you" row if you're not already in the top 3
local LOCKED_BORDER, UNLOCKED_BORDER = { 1, 1, 1, 0.8 }, { 0.3, 0.7, 1, 1 } -- same accent as UI.lua's bubble unlock color

local STATUS_COLOR = {
    [0] = { 0.45, 0.45, 0.45 }, -- not a real threat to this target
    [1] = { 0.90, 0.15, 0.15 }, -- pulling aggro off whoever's tanking
    [2] = { 1.00, 0.65, 0.00 }, -- tanking, but insecurely
    [3] = { 0.20, 0.85, 0.20 }, -- tanking securely / clear lead
}

local STATUS_WARNING = {
    [1] = "You're pulling aggro! Ease off or let the tank catch up.",
    [2] = "Your threat lead is slipping - someone's catching up.",
}

local function db()
    local raw = _G.SophieDB
    if type(raw) ~= "table" then raw = {}; _G.SophieDB = raw end
    return raw
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Threat", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

-- a 100%-full bright green bar read
-- as too loud/flashy - "maybe i could be black or normal blizz ui"): a style dropdown, same
-- mutually-exclusive-dropdown convention as Console.lua's own consoleStyleName/UI.lua's
-- SophieConsoleStyle setting. "black" keeps the fill neutral/dark and moves the status color
-- onto the TEXT instead, so the bar itself stops flashing bright red/green at a glance; "blizzard"
-- uses Blizzard's own real status-bar texture and tooltip-style panel look instead of a flat
-- color fill, for a more familiar/muted in-game appearance.
local BLIZZARD_FILL_TEXTURE = "Interface\\TargetingFrame\\UI-StatusBar"
local BLIZZARD_PANEL_BACKDROP = { bgFile = "Interface\\Tooltips\\UI-Tooltip-Background", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", tile = true, tileSize = 16, edgeSize = 16, insets = { left = 4, right = 4, top = 4, bottom = 4 } }
local PIXEL_PANEL_BACKDROP = { bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Buttons\\WHITE8x8", edgeSize = 1 }
local BLACK_FILL_COLOR = { 0.12, 0.12, 0.12 }

local function threatMeterStyle()
    local v = db().threatMeterStyle
    if v == "blizzard" then return v end
    return "black"
end

-- "solo" (default): the original single bar, your own standing only. "group": ranked top 3 +
-- your own row, see the file-header note above.
local function threatMeterMode()
    local v = db().threatMeterMode
    if v == "group" then return v end
    return "solo"
end

local frame, fill, label
local rankLabels = {}
local lastStatus = 0
local lastWarnedAt = 0
local unlocked = false -- resets to locked every session, same convention as UI.lua's speech bubble
local builtStyle = "black" -- which style the live frame was actually built with - see update()'s rebuild check
local builtMode = "solo" -- which mode the live frame was actually built with - see update()'s rebuild check
local createFrame -- forward declaration: setUnlocked (below) needs to call this before it's defined

local function savePosition()
    if not frame then return end
    local point, _, relativePoint, x, y = frame:GetPoint(1)
    db().threatMeterPosition = { point = point, relativePoint = relativePoint, x = x, y = y }
end

-- the bar used to be draggable at any
-- time, with no way to tell by looking at it - same lock/unlock convention UI.lua's speech bubble
-- already uses (border color is the only visual cue either element needs).
local function setUnlocked(value)
    unlocked = value == true
    if not frame then createFrame() end
    local color = unlocked and UNLOCKED_BORDER or LOCKED_BORDER
    if type(frame.SetBackdropBorderColor) == "function" then
        frame:SetBackdropBorderColor(color[1], color[2], color[3], color[4])
    end
    if unlocked then
        if builtMode == "group" then
            for i = 2, MAX_RANK_ROWS do rankLabels[i]:SetText("") end
            rankLabels[1]:SetTextColor(0.8, 0.8, 0.8, 1)
            rankLabels[1]:SetText("Threat meter (drag me)")
        else
            fill:SetVertexColor(0.5, 0.5, 0.5, 1)
            fill:SetWidth(BAR_WIDTH - 2)
            label:SetText("Threat meter (drag me)")
        end
        frame:Show()
    end
end
ns.SetThreatMeterUnlocked = setUnlocked

createFrame = function()
    local mode = threatMeterMode()
    local style = threatMeterStyle()
    local height = (mode == "group") and (ROW_HEIGHT * MAX_RANK_ROWS + 2) or BAR_HEIGHT

    local f = CreateFrame("Frame", "SophieThreatMeter", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    f:SetSize(BAR_WIDTH, height)
    f:SetFrameStrata("MEDIUM")
    if type(f.SetBackdrop) == "function" then
        if style == "blizzard" then
            f:SetBackdrop(BLIZZARD_PANEL_BACKDROP)
            f:SetBackdropColor(0, 0, 0, 0.85)
        else
            f:SetBackdrop(PIXEL_PANEL_BACKDROP)
            f:SetBackdropColor(0, 0, 0, 0.6)
        end
        f:SetBackdropBorderColor(LOCKED_BORDER[1], LOCKED_BORDER[2], LOCKED_BORDER[3], LOCKED_BORDER[4])
    end

    local saved = db().threatMeterPosition
    local okPoint = type(saved) == "table" and type(saved.point) == "string"
    if okPoint then
        local ok = pcall(f.SetPoint, f, saved.point, UIParent,
            type(saved.relativePoint) == "string" and saved.relativePoint or saved.point,
            type(saved.x) == "number" and saved.x or 0, type(saved.y) == "number" and saved.y or 0)
        if not ok then f:SetPoint("CENTER", UIParent, "CENTER", 0, -200) end
    else
        f:SetPoint("CENTER", UIParent, "CENTER", 0, -200)
    end

    rankLabels = {}
    if mode == "group" then
        fill = nil
        label = nil
        -- Rank #1 sits at the BOTTOM, with #2/#3/you rising above it, so the list grows away from
        -- whatever UI sits below the meter instead of into it. Anchored from the frame's BOTTOM,
        -- not TOP, so row 1 (index i=1, always the highest-ranked real contender) sits closest to
        -- the frame's bottom edge and higher indices stack upward.
        for i = 1, MAX_RANK_ROWS do
            local rowLabel = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            rowLabel:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 3, 2 + (i - 1) * ROW_HEIGHT)
            rowLabel:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -3, 2 + (i - 1) * ROW_HEIGHT)
            rowLabel:SetJustifyH("LEFT")
            rowLabel:SetText("")
            rankLabels[i] = rowLabel
        end
    else
        fill = f:CreateTexture(nil, "ARTWORK")
        fill:SetTexture(style == "blizzard" and BLIZZARD_FILL_TEXTURE or "Interface\\Buttons\\WHITE8x8")
        fill:SetPoint("TOPLEFT", f, "TOPLEFT", 1, -1)
        fill:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 1, 1)
        fill:SetWidth(1)

        label = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        label:SetPoint("CENTER", f, "CENTER", 0, 0)
        label:SetText("")
    end

    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function() if unlocked then f:StartMoving() end end)
    f:SetScript("OnDragStop", function() f:StopMovingOrSizing(); savePosition() end)

    f:Hide()
    frame = f
    builtStyle = style
    builtMode = mode
    setUnlocked(unlocked)
end

local function targetIsThreatRelevant()
    local okExists, exists = pcall(UnitExists, "target")
    if not okExists or not exists then return false end
    local okIsPlayer, isPlayer = pcall(UnitIsPlayer, "target")
    if okIsPlayer and isPlayer then return false end -- threat is a PvE concept, not vs. real players
    local okCanAttack, canAttack = pcall(UnitCanAttack, "player", "target")
    return okCanAttack and canAttack == true
end

-- Every unit token Blizzard might share threat data for: the player plus their party/raid, using
-- "player" + "partyN" when grouped normally (party tokens never include the player) or "raidN"
-- for everyone (raid tokens DO include the player) once actually in a raid.
local function groupUnits()
    local units = { "player" }
    local okInRaid, inRaid = pcall(IsInRaid)
    if okInRaid and inRaid then
        local okNum, n = pcall(GetNumGroupMembers)
        if okNum and type(n) == "number" then
            units = {}
            for i = 1, n do units[#units + 1] = "raid" .. i end
        end
        return units
    end
    local okInGroup, inGroup = pcall(IsInGroup)
    if okInGroup and inGroup then
        local okNum, n = pcall(GetNumGroupMembers)
        if okNum and type(n) == "number" then
            for i = 1, (n - 1) do units[#units + 1] = "party" .. i end
        end
    end
    return units
end

-- Every grouped unit with REAL threat data on the current target (UnitDetailedThreatSituation
-- returning a non-nil status), unsorted. See the file-header note: not confirmed that this
-- returns meaningful data for units other than "player" on this server.
local function rankedThreatList()
    local list = {}
    for _, unit in ipairs(groupUnits()) do
        local okExists, exists = pcall(UnitExists, unit)
        if okExists and exists then
            local okSituation, isTanking, status, scaledPercent = pcall(UnitDetailedThreatSituation, unit, "target")
            if okSituation and type(status) == "number" then
                local okName, name = pcall(UnitName, unit)
                local okIsPlayer, isPlayerUnit = pcall(UnitIsUnit, unit, "player")
                list[#list + 1] = {
                    unit = unit,
                    name = (okName and type(name) == "string" and name) or unit,
                    isPlayer = okIsPlayer and isPlayerUnit == true,
                    isTanking = isTanking == true,
                    status = status,
                    scaledPercent = (type(scaledPercent) == "number") and scaledPercent or 0,
                }
            end
        end
    end
    return list
end

-- A unit only counts as a real contender for the ranked top 3 if it's actually generating threat
-- (or tanking) on this target - a 40-man raid full of unrelated zero-threat entries would
-- otherwise bury the real ranking in noise. Your OWN row is always a candidate regardless, so
-- "and then you" always has something to show if you have any threat data at all on this target.
local function isRealThreatEntry(entry)
    return entry.isPlayer or entry.isTanking or entry.status > 0 or entry.scaledPercent > 0
end

-- Returns up to MAX_RANK_ROWS { entry = <rankedThreatList entry>, rank = <1-based real rank> }
-- rows: the top 3 real contenders, plus the player's own row appended separately if they didn't
-- already make the top 3.
local function buildRankRows()
    local filtered = {}
    for _, entry in ipairs(rankedThreatList()) do
        if isRealThreatEntry(entry) then filtered[#filtered + 1] = entry end
    end
    table.sort(filtered, function(a, b) return a.scaledPercent > b.scaledPercent end)

    local rows = {}
    for i = 1, math.min(3, #filtered) do
        rows[#rows + 1] = { entry = filtered[i], rank = i }
    end
    local youShown = false
    for _, row in ipairs(rows) do if row.entry.isPlayer then youShown = true end end
    if not youShown then
        for i, entry in ipairs(filtered) do
            if entry.isPlayer then
                rows[#rows + 1] = { entry = entry, rank = i }
                break
            end
        end
    end
    return rows
end

local function updateSoloDisplay()
    local okSituation, isTanking, status, scaledPercent = pcall(UnitDetailedThreatSituation, "player", "target")
    if not okSituation or type(status) ~= "number" then
        if not unlocked then frame:Hide() end
        return
    end

    local color = STATUS_COLOR[status] or STATUS_COLOR[0]
    local style = threatMeterStyle()
    if style == "black" then
        fill:SetVertexColor(BLACK_FILL_COLOR[1], BLACK_FILL_COLOR[2], BLACK_FILL_COLOR[3], 1)
        label:SetTextColor(color[1], color[2], color[3], 1)
    else
        fill:SetVertexColor(color[1], color[2], color[3], 1)
        label:SetTextColor(1, 1, 1, 1)
    end
    local percent = (type(scaledPercent) == "number" and scaledPercent >= 0 and scaledPercent <= 100)
        and scaledPercent or 0
    fill:SetWidth(math.max(1, (BAR_WIDTH - 2) * (percent / 100)))

    local okName, targetName = pcall(UnitName, "target")
    label:SetText(string.format("%s - %d%%", (okName and type(targetName) == "string") and targetName or "target",
        math.floor(percent)))
    frame:Show()

    local warning = STATUS_WARNING[status]
    if warning and status ~= lastStatus and (GetTime() - lastWarnedAt) >= WARNING_COOLDOWN then
        lastWarnedAt = GetTime()
        say(warning)
    end
    lastStatus = status
end

local function updateGroupDisplay()
    local rows = buildRankRows()
    if #rows == 0 then
        if not unlocked then frame:Hide() end
        return
    end

    for i, row in ipairs(rows) do
        local entry = row.entry
        local color = STATUS_COLOR[entry.status] or STATUS_COLOR[0]
        local prefix
        if entry.isPlayer and row.rank <= 3 then
            prefix = string.format("#%d You", row.rank)
        elseif entry.isPlayer then
            prefix = string.format("You (#%d)", row.rank)
        else
            prefix = string.format("#%d %s", row.rank, entry.name)
        end
        rankLabels[i]:SetTextColor(color[1], color[2], color[3], 1)
        rankLabels[i]:SetText(string.format("%s - %d%%", prefix, math.floor(entry.scaledPercent)))
    end
    for i = #rows + 1, MAX_RANK_ROWS do
        rankLabels[i]:SetText("")
    end
    frame:Show()

    -- the spoken warning only ever concerns the player's OWN status, same as solo mode.
    local youEntry
    for _, row in ipairs(rows) do if row.entry.isPlayer then youEntry = row.entry end end
    if youEntry then
        local warning = STATUS_WARNING[youEntry.status]
        if warning and youEntry.status ~= lastStatus and (GetTime() - lastWarnedAt) >= WARNING_COOLDOWN then
            lastWarnedAt = GetTime()
            say(warning)
        end
        lastStatus = youEntry.status
    end
end

local function update()
    if not ns.FeatureEnabled("threatMeter") then
        if frame then frame:Hide() end
        return
    end
    local mode = threatMeterMode()
    local style = threatMeterStyle()
    if not frame or style ~= builtStyle or mode ~= builtMode then
        local wasShown = frame and frame:IsShown()
        if frame then frame:Hide(); frame:SetParent(nil) end
        frame = nil
        createFrame()
        if wasShown then frame:Show() end
    end
    if not targetIsThreatRelevant() then
        if not unlocked then frame:Hide() end
        return
    end

    if mode == "group" then
        updateGroupDisplay()
    else
        updateSoloDisplay()
    end
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("threatMeter", update, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Threat meter: %s | mode: %s | shown: %s | last status: %d",
            tostring(ns.FeatureEnabled("threatMeter")), threatMeterMode(),
            tostring(frame ~= nil and frame:IsShown()), lastStatus)
    end)
end

-- Same diagnostic-first pattern as every other automatic feature's debug command in this addon -
-- this fires silently, so a no-op is otherwise indistinguishable from "no valid target" vs.
-- "something's actually broken."
SlashCmdList.SOPHIETHREATDEBUG = function()
    local okExists, exists = pcall(UnitExists, "target")
    print(string.format("|cff66ccffSophie (threat debug):|r feature=%s mode=%s hasTarget=%s relevant=%s",
        tostring(ns.FeatureEnabled("threatMeter")), threatMeterMode(), tostring(okExists and exists),
        tostring(targetIsThreatRelevant())))
    if targetIsThreatRelevant() then
        local okSituation, isTanking, status, scaledPercent, rawPercent, threatValue =
            pcall(UnitDetailedThreatSituation, "player", "target")
        print(string.format("  isTanking=%s status=%s scaledPercent=%s rawPercent=%s threatValue=%s",
            tostring(okSituation and isTanking), tostring(okSituation and status),
            tostring(okSituation and scaledPercent), tostring(okSituation and rawPercent),
            tostring(okSituation and threatValue)))
        if threatMeterMode() == "group" then
            print("  group ranking:")
            for _, row in ipairs(buildRankRows()) do
                print(string.format("    #%d %s%s status=%d %d%%", row.rank, row.entry.name,
                    row.entry.isPlayer and " (you)" or "", row.entry.status, math.floor(row.entry.scaledPercent)))
            end
        end
    end
    print(string.format("  frame shown: %s", tostring(frame ~= nil and frame:IsShown())))
end
