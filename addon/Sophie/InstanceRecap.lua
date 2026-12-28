local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 33) - a genuine "how'd that go"
-- recap plus a lighthearted MVP-style callout when you LEAVE a dungeon/raid, built entirely from
-- real session data already being tracked (deaths via EnemyNemesis.lua's ns.DeathsThisSession,
-- real loot via CHAT_MSG_LOOT self-loot messages, time spent) - zero new risk, no new combat-log/
-- death-event registration.
--
-- Self-loot detection: CHAT_MSG_LOOT fires for everyone's loot in the group, not just yours - this
-- server's English client phrases your own loot as "You receive loot: ..." so messages are only
-- counted if they start with "You " - a simple, honest heuristic, not a guaranteed-exact parse.

local POLL_SECONDS = 3
local MIN_RUN_SECONDS = 60 -- a trivial zone-in-and-out shouldn't trigger a recap

local inInstanceNow = false
local runStartedAt, runStartDeaths
local lootThisRun = {}
local pendingRecapAt

-- This run-in-progress state is persisted so a /reload mid-dungeon resumes the same run instead
-- of silently restarting the clock/loot list from scratch (same reload-wipe bug class fixed
-- elsewhere in this project) - a genuine fresh login intentionally does NOT resume a stale run
-- from last time.
local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.instanceRecap = type(db.instanceRecap) == "table" and db.instanceRecap or {}
    return db.instanceRecap
end

local function loadPersistedRunState()
    local s = store()
    if not s then return end
    if type(IsReloadingUi) == "function" and IsReloadingUi() and s.inInstanceNow then
        inInstanceNow = true
        runStartedAt = type(s.runStartedAt) == "number" and s.runStartedAt or GetTime()
        runStartDeaths = type(s.runStartDeaths) == "number" and s.runStartDeaths or 0
        lootThisRun = type(s.lootThisRun) == "table" and s.lootThisRun or {}
    else
        s.inInstanceNow, s.runStartedAt, s.runStartDeaths, s.lootThisRun = false, nil, nil, nil
    end
end
loadPersistedRunState()

local function persistRunState()
    local s = store()
    if not s then return end
    s.inInstanceNow = inInstanceNow
    s.runStartedAt = runStartedAt
    s.runStartDeaths = runStartDeaths
    s.lootThisRun = lootThisRun
end

-- This server doesn't always use the standard 8-hex-digit color code - match the color segment
-- permissively instead of assuming a fixed hex format.
local function extractItemLink(message)
    return message:match("(|c.-|Hitem:.-|h%[.-%]|h|r)")
end

-- every self-looted item got added here regardless of quality, so
-- a run's actual blue drop ended up read aloud in the SAME breath as Fish Oil, Murloc Eye, Murloc
-- Fin and similar vendor-trash fishing junk - reported live as Sophie "mentioning" trash loot
-- right alongside the real highlight. Filtered to Uncommon (green, quality 2) and above - common
-- (white) and poor (gray) items were never the point of a loot recap.
local MIN_RECAP_QUALITY = 2
local lootFrame = CreateFrame("Frame")
lootFrame:RegisterEvent("CHAT_MSG_LOOT")
lootFrame:SetScript("OnEvent", function(_, _, message)
    -- CHAT_MSG_LOOT's message arg can come through secret-protected during tainted moments -
    -- same crash class guarded in SophieRelay.lua's CHAT_MSG_RAID handler: type() still reports
    -- "string" for a secret value, so a plain type() check lets one through and :match() throws.
    if type(message) ~= "string" or (issecretvalue and issecretvalue(message)) then return end
    if not message:match("^You ") then return end
    local link = extractItemLink(message)
    if not link then return end
    local okInfo, _, _, quality = pcall(ns.GetItemInfo, link)
    if okInfo and type(quality) == "number" and quality < MIN_RECAP_QUALITY then return end
    lootThisRun[#lootThisRun + 1] = link
    persistRunState()
end)

local function inDungeonOrRaid()
    local okInstance, inInstance, instanceType = pcall(IsInInstance)
    return okInstance and inInstance and (instanceType == "party" or instanceType == "raid")
end

local function askRecap(elapsedSeconds, deathCount, loot)
    local minutes = math.floor(elapsedSeconds / 60)
    local prompt = string.format(
        "I just left a dungeon/raid run. Time spent: about %d minutes. Deaths: %d. Items looted: "
        .. "%s. Give me a genuine, fun \"how'd that go\" recap plus a lighthearted MVP-style "
        .. "callout (even if the MVP is just me, or there's nothing dramatic to call out) - 2-3 "
        .. "short sentences for my speech bubble, not a dry stat dump.",
        minutes, deathCount, #loot > 0 and table.concat(loot, ", ") or "nothing notable")
    pendingRecapAt = GetTime()
    ns.EnqueueAutomaticAsk(prompt, function(ok) if not ok then pendingRecapAt = nil end end)
end

local function poll()
    if not ns.FeatureEnabled("dungeonBossBriefing") then return end
    local nowIn = inDungeonOrRaid()
    if nowIn and not inInstanceNow then
        runStartedAt = GetTime()
        runStartDeaths = type(ns.DeathsThisSession) == "function" and ns.DeathsThisSession() or 0
        lootThisRun = {}
    elseif not nowIn and inInstanceNow and runStartedAt then
        local elapsed = GetTime() - runStartedAt
        local deathCount = (type(ns.DeathsThisSession) == "function" and ns.DeathsThisSession() or 0) - (runStartDeaths or 0)
        if elapsed >= MIN_RUN_SECONDS then
            askRecap(elapsed, math.max(deathCount, 0), lootThisRun)
        end
        runStartedAt = nil
    end
    inInstanceNow = nowIn
    persistRunState()
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("instanceRecap", poll, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Instance recap: %s | currently in dungeon/raid: %s | loot tracked this run: %d",
            tostring(ns.FeatureEnabled("dungeonBossBriefing")), tostring(inInstanceNow), #lootThisRun)
    end)
end

SlashCmdList.SOPHIEINSTANCEDEBUG = function()
    print(string.format("|cff66ccffSophie (instance debug):|r feature=%s inDungeonOrRaid=%s lootTrackedThisRun=%d",
        tostring(ns.FeatureEnabled("dungeonBossBriefing")), tostring(inInstanceNow), #lootThisRun))
end
