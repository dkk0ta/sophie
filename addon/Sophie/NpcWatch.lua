local _, ns = ...

-- "Look out for <NPC name>" - alerts the moment a named NPC shows up on a visible nameplate
-- nearby, stays active until the player says stop OR doesn't confirm a 1-hour check-in. Same
-- nameplate-scan polling as EnemyPlayerAlert.lua (never a new combat-log event registration -
-- this project's standing caution after past ADDON_ACTION_FORBIDDEN trouble), and the same
-- StaticPopupDialogs confirm convention Connections.lua already uses successfully on this client
-- (hardcoded Yes/No text, not the YES/NO globals).

local POLL_SECONDS = 2
local CHECKIN_POLL_SECONDS = 30
local MAX_NAMEPLATE_UNITS = 40
local CHECKIN_SECONDS = 3600 -- 1 hour

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.npcWatch = type(db.npcWatch) == "table" and db.npcWatch or {}
    db.npcWatch.names = type(db.npcWatch.names) == "table" and db.npcWatch.names or {}
    -- time(), never GetTime() - a persisted "started watching at" timestamp must survive a real
    -- relog correctly (this project's standing GetTime()-vs-relog rule), not just a /reload.
    db.npcWatch.startedAt = type(db.npcWatch.startedAt) == "table" and db.npcWatch.startedAt or {}
    return db.npcWatch
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Watching For", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

function ns.AddNpcWatch(name)
    name = type(name) == "string" and name:match("^%s*(.-)%s*$") or ""
    if name == "" then say("Watch for which NPC, exactly?"); return end
    local s = store()
    if not s then return end
    local key = name:lower()
    s.names[key] = name
    s.startedAt[key] = time()
    say(string.format('Looking out for "%s" - I\'ll say something when they\'re nearby.', name))
end

function ns.RemoveNpcWatch(name)
    name = type(name) == "string" and name:match("^%s*(.-)%s*$") or ""
    local s = store()
    if not s then return end
    if name == "" then
        s.names, s.startedAt = {}, {}
        say("Stopped looking out for everyone.")
        return
    end
    local key = name:lower()
    if s.names[key] then
        s.names[key] = nil
        s.startedAt[key] = nil
        say(string.format('Stopped looking out for "%s".', name))
    else
        say(string.format('Wasn\'t looking out for "%s".', name))
    end
end

function ns.ListNpcWatch()
    local s = store()
    local names = {}
    if s then for _, display in pairs(s.names) do names[#names + 1] = display end end
    if #names == 0 then
        print("|cff66ccffSophie:|r not looking out for anyone - say \"look out for <NPC name>\" to start.")
        return
    end
    print("|cff66ccffSophie:|r looking out for: " .. table.concat(names, ", "))
end

local function visibleNameplateUnits()
    local units = {}
    for index = 1, MAX_NAMEPLATE_UNITS do
        local unit = "nameplate" .. index
        local okExists, exists = pcall(UnitExists, unit)
        if okExists and exists then units[#units + 1] = unit end
    end
    return units
end

-- Same two-part-name handling as EnemyPlayerAlert.lua's fullUnitName - a unit's name can come
-- back as "first, surname" on this server; an NPC title suffix would too, handled the same way.
-- `first` itself can come through secret-protected during tainted moments, same as the boss-name
-- gap guarded against in DungeonBossBriefing.lua - type() alone doesn't catch that, and this
-- function's caller concatenates/lower()s the result on every nameplate-scan poll, exactly the
-- circumstance where a nameplate's UnitName goes secret.
local function fullUnitName(unit)
    local okName, first, surname = pcall(UnitName, unit)
    if not okName or type(first) ~= "string" or first == "" then return false, nil end
    if issecretvalue and issecretvalue(first) then return false, nil end
    if type(surname) == "string" and surname ~= "" and not (issecretvalue and issecretvalue(surname)) then
        return true, first .. " " .. surname
    end
    return true, first
end

local currentlyVisible = {} -- lowered name -> true, in-memory only, rebuilt fresh every poll -
-- intentionally NOT persisted, so a /reload while an NPC happens to be standing there re-alerts
-- once rather than silently remembering a stale "already alerted" state forever.

local function scan()
    if not ns.FeatureEnabled("npcWatch") then return end
    local s = store()
    if not s or not next(s.names) then return end
    local seenThisPoll = {}
    for _, unit in ipairs(visibleNameplateUnits()) do
        local okName, name = fullUnitName(unit)
        if okName and type(name) == "string" then
            local key = name:lower()
            if s.names[key] then
                seenThisPoll[key] = true
                if not currentlyVisible[key] then
                    say(string.format('"%s" is nearby!', s.names[key]))
                end
            end
        end
    end
    currentlyVisible = seenThisPoll
end

-- 1-hour check-in: ignoring it for its own `timeout` auto-cancels (WoW calls OnCancel when a
-- popup times out on its own), which stops the watch - this is the "ask, and deactivate for the
-- user if they don't respond" behavior the feature was requested with.
StaticPopupDialogs["SOPHIE_NPCWATCH_CHECKIN"] = {
    text = "Still looking out for %s? I'll stop watching if you don't confirm.",
    button1 = "Yes, keep watching",
    button2 = "No, stop",
    timeout = 60,
    whileDead = true,
    hideOnEscape = true,
    OnAccept = function(_, data)
        local key = data and data.key
        if not key then return end
        local s = store()
        if s and s.names[key] then s.startedAt[key] = time() end
    end,
    OnCancel = function(_, data)
        local key = data and data.key
        local display = data and data.display
        if not key then return end
        ns.RemoveNpcWatch(display or key)
    end,
}

local function checkInPoll()
    if not ns.FeatureEnabled("npcWatch") then return end
    local s = store()
    if not s or not next(s.names) then return end
    local now = time()
    for key, display in pairs(s.names) do
        local startedAt = s.startedAt[key]
        if type(startedAt) == "number" and now - startedAt >= CHECKIN_SECONDS then
            -- Reset immediately so the popup's own open duration (or a slow player response)
            -- doesn't cause this to fire again on the very next poll while it's still up.
            s.startedAt[key] = now
            StaticPopup_Show("SOPHIE_NPCWATCH_CHECKIN", display, nil, { key = key, display = display })
        end
    end
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("npcWatch", scan, nil) end)
C_Timer.NewTicker(CHECKIN_POLL_SECONDS, function() ns.SafeCall("npcWatch", checkInPoll, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local s = store()
        local count = 0
        if s then for _ in pairs(s.names) do count = count + 1 end end
        return string.format("NPC watch: %s | looking out for: %d name(s)",
            tostring(ns.FeatureEnabled("npcWatch")), count)
    end)
end

-- "/sophiedebug npcwatch list" doubles as the actual recall command, same diagnostic-first
-- shape as every other debug entry (e.g. ItemWatchlist.lua's own watchlist debug).
SlashCmdList.SOPHIENPCWATCHDEBUG = function(msg)
    if msg == "list" then ns.ListNpcWatch(); return end
    print(string.format("|cff66ccffSophie (npc watch debug):|r feature=%s (run '/sophiedebug npcwatch list' to see tracked names)",
        tostring(ns.FeatureEnabled("npcWatch"))))
end
