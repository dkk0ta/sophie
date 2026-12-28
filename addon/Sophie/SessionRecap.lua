local _, ns = ...

-- /sophierecap: elapsed time, level, and gold change since this addon loaded (login or
-- /reload) - a quick "what did I get done" summary. Baseline captured once PLAYER_ENTERING_WORLD
-- first fires (see the real bug note below - NOT at bare file-load time).
--
-- "Richer end-of-session recap": each contributing file exposes its own small session-scoped
-- getter function on ns (e.g. ns.ZonesDescribedThisSession) rather than this file reaching into
-- their SavedVariables directly - keeps each feature responsible for its own counting/baseline
-- logic. Every getter call is defensively type-checked since load order between files isn't
-- guaranteed and a feature could be toggled off entirely (and several referenced below aren't
-- ported yet - they'll just read as 0 until they are, same honest degrade as everywhere else).
-- Only non-zero parts are included in the line, so a quiet session still reads clean instead of
-- "0 zones, 0 quests, 0 creatures...".
--
-- The time/level/gold baseline is persisted, gated by IsReloadingUi() so only a genuine fresh
-- login resets it - otherwise a /reload mid-session would glue two different timeframes together
-- in one sentence (a short "since reload" duration next to a "since real login" death count).

-- Session baseline (startTime/startLevel/startMoney) is tied to whichever character is actually
-- logged in - account-wide storage would let one alt's baseline leak into another's "since
-- login" recap after a character switch.
local function sessionRecapStore()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.sessionRecap = type(db.sessionRecap) == "table" and db.sessionRecap or {}
    return db.sessionRecap
end

local function freshBaseline()
    return { startTime = time(), startLevel = UnitLevel("player"), startMoney = GetMoney() }
end

local function resetBaselineIfFreshLogin()
    local s = sessionRecapStore()
    if not s then return freshBaseline() end
    if type(IsReloadingUi) == "function" and IsReloadingUi() and type(s.startTime) == "number"
        and type(s.startLevel) == "number" and type(s.startMoney) == "number" then
        return s
    end
    local fresh = freshBaseline()
    s.startTime, s.startLevel, s.startMoney = fresh.startTime, fresh.startLevel, fresh.startMoney
    return s
end

-- baseline used to be captured unconditionally at bare file-load
-- time, same risky timing as the earlier-fixed highestLevelSeen bug - GetMoney() can still return
-- a stale/unsynced value (often 0) this early, before the client has finished syncing real data
-- from the server. Live symptom: a character recapped "0m played this session, +86g 75s 53c"
-- immediately after logging in - the WHOLE current gold total, not session earnings, because
-- startMoney got captured as 0. Fixed by waiting for PLAYER_ENTERING_WORLD (the standard "world
-- data is actually ready" signal) before capturing/confirming the baseline, instead of trusting
-- whatever GetMoney()/UnitLevel() happen to return at file-load time.
local startTime, startLevel, startMoney

local function captureBaseline()
    local baseline = resetBaselineIfFreshLogin()
    startTime, startLevel, startMoney = baseline.startTime, baseline.startLevel, baseline.startMoney
end

local initFrame = CreateFrame("Frame")
initFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
initFrame:SetScript("OnEvent", function(self, event)
    if event ~= "PLAYER_ENTERING_WORLD" then return end
    captureBaseline()
    self:UnregisterEvent("PLAYER_ENTERING_WORLD")
end)

local function getCount(fnName)
    local fn = ns[fnName]
    if type(fn) ~= "function" then return 0 end
    local ok, value = pcall(fn)
    return (ok and type(value) == "number") and value or 0
end

local function formatMoney(copper)
    local sign = copper < 0 and "-" or ""
    copper = math.abs(copper)
    local gold, silver, bronze = math.floor(copper / 10000), math.floor((copper % 10000) / 100), copper % 100
    if gold > 0 then return string.format("%s%dg %ds %dc", sign, gold, silver, bronze) end
    if silver > 0 then return string.format("%s%ds %dc", sign, silver, bronze) end
    return string.format("%s%dc", sign, bronze)
end

local function formatDuration(seconds)
    local hours = math.floor(seconds / 3600)
    local minutes = math.floor((seconds % 3600) / 60)
    if hours > 0 then return string.format("%dh %dm", hours, minutes) end
    return string.format("%dm", minutes)
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Session", message)
    else print("|cff66ccffSophie (session):|r " .. message) end
end

local function recap()
    if not ns.FeatureEnabled("sessionRecap") then return end
    -- Defensive only - PLAYER_ENTERING_WORLD fires almost immediately on login, long before a
    -- player could realistically type a command, but a nil baseline here must never error out.
    if type(startTime) ~= "number" or type(startLevel) ~= "number" or type(startMoney) ~= "number" then
        say("still getting my bearings - try again in a moment.")
        return
    end
    local elapsed = time() - startTime
    local level = UnitLevel("player")
    local moneyDelta = GetMoney() - startMoney
    local levelPart = level > startLevel and string.format(", level %d -> %d", startLevel, level) or ""

    -- A mailbox gold payout (almost always an Auction House sale) landing mid-session can make
    -- this one combined number read confusingly ("why does it say I lost gold when I just sold
    -- stuff"). MailboxGoldTracker.lua's number is not part of this total's correctness -
    -- GetMoney()'s raw delta is always a true net-worth change - it's split out here purely for
    -- readability, so combat/vendoring/repairs and mailbox income don't
    -- get glued into one ambiguous figure.
    local mailboxGold = getCount("MailboxGoldThisSession")
    local goldPart
    if mailboxGold ~= 0 then
        local otherGold = moneyDelta - mailboxGold
        goldPart = string.format("%s%s (%s%s from mailbox)",
            otherGold >= 0 and "+" or "", formatMoney(otherGold),
            mailboxGold >= 0 and "+" or "", formatMoney(mailboxGold))
    else
        goldPart = string.format("%s%s", moneyDelta >= 0 and "+" or "", formatMoney(moneyDelta))
    end
    local headline = string.format("%s played this session%s, %s.", formatDuration(elapsed), levelPart, goldPart)

    local zones = getCount("ZonesDescribedThisSession")
    local facts = getCount("ZoneFactsAskedThisSession")
    local lore = getCount("QuestLoreAskedThisSession")
    local summaries = getCount("QuestSummaryAskedThisSession")
    local creatures = getCount("NewCreaturesThisSession")
    local rares = getCount("RareSpawnsThisSession")
    local achievements = getCount("AchievementPointsGainedThisSession")
    local enemies = getCount("EnemyPlayersSeenThisSession")
    local nemesisEvents = getCount("NemesisEventsThisSession")
    local deaths = getCount("DeathsThisSession")
    local itemsLooted = getCount("ItemsLootedThisSession")

    local parts = {}
    if zones > 0 then parts[#parts + 1] = string.format("%d new zone%s described", zones, zones == 1 and "" or "s") end
    if facts > 0 then parts[#parts + 1] = string.format("%d zone fact%s", facts, facts == 1 and "" or "s") end
    if lore > 0 or summaries > 0 then
        parts[#parts + 1] = string.format("%d quest%s commented on", lore + summaries, (lore + summaries) == 1 and "" or "s")
    end
    if creatures > 0 then parts[#parts + 1] = string.format("%d new creature type%s met", creatures, creatures == 1 and "" or "s") end
    if rares > 0 then parts[#parts + 1] = string.format("%d rare spawn%s spotted", rares, rares == 1 and "" or "s") end
    if achievements > 0 then parts[#parts + 1] = string.format("%d achievement point%s", achievements, achievements == 1 and "" or "s") end
    if enemies > 0 then parts[#parts + 1] = string.format("%d enemy player%s crossed paths", enemies, enemies == 1 and "" or "s") end
    if nemesisEvents > 0 then parts[#parts + 1] = string.format("%d nemesis encounter%s", nemesisEvents, nemesisEvents == 1 and "" or "s") end
    if deaths > 0 then parts[#parts + 1] = string.format("%d death%s", deaths, deaths == 1 and "" or "s") end
    if itemsLooted > 0 then parts[#parts + 1] = string.format("%d item%s looted", itemsLooted, itemsLooted == 1 and "" or "s") end

    if #parts > 0 then
        say(headline .. " Also: " .. table.concat(parts, ", ") .. ".")
    else
        say(headline)
    end
end

SLASH_SOPHIERECAP1 = "/sophierecap"
SlashCmdList.SOPHIERECAP = function() pcall(recap) end
