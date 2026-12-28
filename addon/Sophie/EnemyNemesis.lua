local _, ns = ...

-- "Could she also remember the horde/alliance player names who killed you or had a fight with
-- you?" - exact kill attribution needs COMBAT_LOG_EVENT_UNFILTERED/PLAYER_DEAD, events in the same
-- risk category as past ADDON_ACTION_FORBIDDEN incidents on this server.
--
-- This is deliberately an honest approximation, not a confirmed kill-credit: pure polling, no new
-- RegisterEvent at all.
--   - "had a fight with": EnemyPlayerAlert.lua's scan (once ported) would flag when BOTH you and a
--     nearby opposing-faction player are fighting at the same moment (ns.RecordNemesisContact
--     called from there directly) - a meaningfully stronger signal than just standing nearby,
--     though still not proof you two are fighting EACH OTHER specifically rather than separate
--     targets.
--   - "killed you": this file polls UnitIsDeadOrGhost("player") (not an event) and, the moment it
--     notices you've died, looks at who was seen nearby in the last SIGHTING_WINDOW seconds (via
--     a future EnemyPlayerAlert.lua's ns.RecentEnemySightings) and records them as a POSSIBLE
--     cause - not a confirmed killer, since without the combat log there's no way to be certain.
--
-- Persisted forever per character in SophieDB.enemyNemesis.contacts, keyed by guid, so Sophie
-- can recall a player who's crossed paths with you before. /sophienemesis lists what's
-- remembered.
--
-- Camping detector: tracks a trimmed list of recent death timestamps per guid (entry.deathTimes);
-- if the same guid is nearby for CAMP_THRESHOLD deaths within CAMP_WINDOW, fires a separate "might
-- be camping you" warning on its own cooldown, independent of the normal per-kind announce
-- cooldown (RECORD_COOLDOWN).
--
-- Rivalry line: once the same guid has accumulated RIVALRY_THRESHOLD genuine encounters
-- (entry.timesSeen), fires a one-off flavor remark on its own long cooldown.

local SIGHTING_WINDOW = 15 -- a sighting counts as "around" your death if within this many seconds
local DEATH_POLL_SECONDS = 1
local RECORD_COOLDOWN = 300 -- don't re-announce the same guid+kind within this long
local CAMP_WINDOW = 1200 -- deaths from the same guid within 20 minutes count toward "camping"
local CAMP_THRESHOLD = 2 -- this many deaths from the same guid within CAMP_WINDOW triggers the warning
local CAMP_WARN_COOLDOWN = 600 -- don't repeat the camping warning itself more often than this
local RIVALRY_THRESHOLD = 3 -- this many genuine encounters with the same guid reads as a pattern
local RIVALRY_COOLDOWN = 1800 -- don't repeat the rivalry line itself more often than this

-- Reads the real live state at load instead of assuming false - a /reload while still dead/ghost
-- (isDead stays true the whole time) would otherwise double-count the SAME unresolved death.
-- Blizzard's own UnitIsDeadOrGhost is always live ground truth, so just read the REAL current
-- state once at load.
local function currentlyDeadOrGhost()
    local ok, isDead = pcall(UnitIsDeadOrGhost, "player")
    return ok and isDead == true
end
local wasDead = currentlyDeadOrGhost()

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.enemyNemesis = type(db.enemyNemesis) == "table" and db.enemyNemesis or {}
    local s = db.enemyNemesis
    s.contacts = type(s.contacts) == "table" and s.contacts or {}
    -- nemesisEventsThisSession/deathsThisSession persisted so "session" means "since you logged
    -- in," not "since the last reload" - see resetSessionCountersIfFreshLogin() below for where
    -- these actually get cleared.
    s.nemesisEventsThisSession = type(s.nemesisEventsThisSession) == "number" and s.nemesisEventsThisSession or 0
    s.deathsThisSession = type(s.deathsThisSession) == "number" and s.deathsThisSession or 0
    return s
end

-- Only a genuine fresh login clears these, never a /reload.
--
-- Running this at bare file-load time would not work reliably: store() -> ns.CharacterStore() ->
-- UnitName("player") isn't reliably populated that early (same issue SessionRecap.lua's own
-- baseline has), so a one-shot reset at load time could silently no-op for an entire play
-- session, letting nemesisEventsThisSession/deathsThisSession accumulate across many logins.
-- Waiting for PLAYER_ENTERING_WORLD instead, exactly like SessionRecap.lua does, avoids that.
local function resetSessionCountersIfFreshLogin()
    local s = store()
    if not s then return end
    if type(IsReloadingUi) == "function" and IsReloadingUi() then return end
    s.nemesisEventsThisSession, s.deathsThisSession = 0, 0
end
do
    local initFrame = CreateFrame("Frame")
    initFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
    initFrame:SetScript("OnEvent", function(self, event)
        if event ~= "PLAYER_ENTERING_WORLD" then return end
        resetSessionCountersIfFreshLogin()
        self:UnregisterEvent("PLAYER_ENTERING_WORLD")
    end)
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Nemesis", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

-- kind: "death" (possibly involved when you died) or "fight" (both of you fighting at once, close
-- by, at the same moment). class is optional (may be nil if UnitClass couldn't be read). Exposed
-- on ns so a future EnemyPlayerAlert.lua can call it directly.
--
-- announce (default true): pass false to update the persisted bookkeeping (timesSeen, deathTimes,
-- cooldown timestamps) WITHOUT this function's own say() calls, returning a result table instead
-- describing what it WOULD have said - lets checkDeath's death-correlation pass combine multiple
-- suspects nearby at once into ONE message per category, instead of one "might've been them" and
-- one "might be camping you" PER suspect (two different suspects both nearby at the same death
-- would otherwise produce several separate chat lines for what was one death). Returns nil if this
-- guid had nothing new to report at all.
function ns.RecordNemesisContact(guid, name, faction, kind, class, announce)
    if announce == nil then announce = true end
    if not ns.FeatureEnabled("enemyNemesis") then return nil end
    if type(guid) ~= "string" or type(name) ~= "string" or type(faction) ~= "string" then return nil end
    local remembered = store()
    if not remembered then return nil end
    -- time(), not GetTime(): every use of `now` below only ever feeds PERSISTED fields
    -- (entry.lastAt/lastCampWarnAt/lastRivalryAt/deathTimes, all saved to SophieDB) that are
    -- meant to survive a full relog, not just a /reload. GetTime() resets to ~0 on a real relog
    -- (new client process) - a previous long session's stored value could then read as AHEAD of
    -- the new session's clock, silently blocking every one of these cooldowns for hours into the
    -- new session.
    -- (announceProximityGuess/ConfirmNemesisKill's own `now` vars are correctly left as GetTime()
    -- - those compare against ns.RecentEnemySightings, which is in-memory/GetTime()-based too.)
    local now = time()
    local entry = remembered.contacts[guid]
    if not entry then
        entry = { timesSeen = 0, deathTimes = {} }
        remembered.contacts[guid] = entry
    end
    entry.name, entry.faction = name, faction
    if type(class) == "string" and class ~= "" then entry.class = class end
    entry.deathTimes = entry.deathTimes or {}

    if kind == "death" then
        table.insert(entry.deathTimes, now)
        local trimmed = {}
        for _, deathAt in ipairs(entry.deathTimes) do
            if (now - deathAt) <= CAMP_WINDOW then trimmed[#trimmed + 1] = deathAt end
        end
        entry.deathTimes = trimmed
    end

    local descriptor = entry.class and (faction .. " " .. entry.class) or faction
    local result = { name = name, descriptor = descriptor, main = false, camping = false, rivalry = false }

    local recentlyAnnounced = entry.lastKind == kind and entry.lastAt and (now - entry.lastAt) < RECORD_COOLDOWN
    if not recentlyAnnounced then
        entry.lastKind, entry.lastAt = kind, now
        entry.timesSeen = (entry.timesSeen or 0) + 1
        remembered.nemesisEventsThisSession = remembered.nemesisEventsThisSession + 1
        result.main = true
        if announce then
            if kind == "death" then
                say(string.format("%s (%s) was nearby when you died - might've been them.", name, descriptor))
            else
                say(string.format("Fighting near %s (%s) - noted.", name, descriptor))
            end
        end
    end

    if kind == "death" and #entry.deathTimes >= CAMP_THRESHOLD then
        local recentlyWarned = entry.lastCampWarnAt and (now - entry.lastCampWarnAt) < CAMP_WARN_COOLDOWN
        if not recentlyWarned then
            entry.lastCampWarnAt = now
            result.camping = true
            result.deathCount = #entry.deathTimes
            if announce then
                say(string.format("%s has been nearby for your last %d deaths - might be camping you.",
                    name, #entry.deathTimes))
            end
        end
    end

    -- "Keeps showing up" rivalry flavor line, uses data already tracked here (entry.timesSeen), no
    -- new scanning needed. Only considers genuinely counted encounters (timesSeen, bumped only
    -- when not recentlyAnnounced above), not every raw sighting.
    if entry.timesSeen >= RIVALRY_THRESHOLD then
        local recentlyAnnouncedRivalry = entry.lastRivalryAt and (now - entry.lastRivalryAt) < RIVALRY_COOLDOWN
        if not recentlyAnnouncedRivalry then
            entry.lastRivalryAt = now
            result.rivalry = true
            if announce then
                say(string.format("You and %s keep running into each other. Rivals?", name))
            end
        end
    end

    if not (result.main or result.camping or result.rivalry) then return nil end
    return result
end

-- Upgrades a nemesis contact's last death record from "possibly involved" guesswork to a real
-- confirmation, now that DeathFlavorReaction.lua's deathRecap() can name the actual killing-blow
-- attacker via C_DamageMeter (the old COMBAT_LOG_EVENT_UNFILTERED-based exact attribution is still
-- blocked, but this is a real Blizzard API giving a real name, not a guess). Silent - never
-- announces again for the same death, just corrects the stored record so /sophienemesis
-- recall is accurate. Falls back to doing nothing if the named attacker isn't a currently-known
-- nearby sighting (could be a mob, or a player this scan never caught) - never invents a guid to
-- attach the confirmation to.
-- ns.LastConfirmedKill is a short-lived, non-persisted signal (read by checkDeath below, which
-- waits a bit longer than DeathFlavorReaction.lua's own combat-end wait before checking it) - lets
-- a death with a REAL confirmed attacker skip the vague multi-suspect proximity guessing entirely
-- and state the actual killer instead.
function ns.ConfirmNemesisKill(attackerName)
    if not ns.FeatureEnabled("enemyNemesis") then return end
    if type(attackerName) ~= "string" or attackerName == "" then return end
    local sightings = ns.RecentEnemySightings
    if type(sightings) ~= "table" then return end
    local now = GetTime()
    for guid, info in pairs(sightings) do
        if type(info) == "table" and info.name == attackerName and (now - (info.lastSeenAt or 0)) <= SIGHTING_WINDOW then
            local remembered = store()
            local entry = remembered and remembered.contacts[guid]
            if entry then
                -- time(), not `now` (GetTime(), only valid for comparing against the in-memory
                -- sightings table above) - entry.lastAt is the SAME persisted field
                -- RecordNemesisContact writes with time(), so it must use the same clock here too.
                entry.lastKind, entry.lastAt = "death-confirmed", time()
                entry.confirmedKills = (entry.confirmedKills or 0) + 1
                ns.LastConfirmedKill = { name = attackerName, faction = info.faction, class = info.class, at = GetTime() }
                -- Feeds a future PvpSummary.lua's long-term class-breakdown log - only CONFIRMED
                -- kills reach this point at all, never the proximity guess, to keep that stat
                -- honest rather than padded with guesses.
                if type(ns.RecordConfirmedPvpDeath) == "function" then
                    local context = type(ns.CurrentPvpContext) == "function" and ns.CurrentPvpContext() or nil
                    ns.RecordConfirmedPvpDeath(info.class, info.faction, attackerName, context)
                end
            end
            return
        end
    end
end

-- deathsThisSession (in the persisted store) is exposed for SessionMood.lua, counted regardless of
-- this feature's own toggle (it's just "did you die", not a nemesis-specific fact).
--
-- UnitIsDeadOrGhost has no debounce here at all - a brief flicker during the real death/corpse-
-- release/resurrect sequence (false for one 1s poll, true again the next) would otherwise count as
-- a BRAND NEW death every single time it flips back to true, even though it's still the same one
-- real death playing out. No real sequence of genuinely separate deaths happens faster than a few
-- seconds apart, so a minimum gap between COUNTED deaths catches the flicker without needing to
-- understand why UnitIsDeadOrGhost flickers on this server in the first place.
local MIN_DEATH_COUNT_GAP = 10
local lastDeathCountedAt = 0

-- Same "wait for combat to truly end" wait DeathFlavorReaction.lua uses before reading
-- C_DamageMeter, PLUS an extra buffer (COMBAT_END_BUFFER) on top - this file's own ticker could
-- run before DeathFlavorReaction.lua's own synchronous ns.ConfirmNemesisKill call has had a chance
-- to fire, depending on .toc load order. The buffer makes that ordering irrelevant - by the time
-- this file actually checks ns.LastConfirmedKill, DeathFlavorReaction.lua has certainly already
-- resolved (or failed to resolve) its own recap.
local DEATH_RESOLVE_TIMEOUT = 6
local COMBAT_END_BUFFER = 2
local CONFIRMED_KILL_FRESHNESS = DEATH_RESOLVE_TIMEOUT + COMBAT_END_BUFFER + 3

local function inCombatNow()
    local ok, combat = pcall(InCombatLockdown)
    return ok and combat == true
end

local function freshConfirmedKill()
    local kill = ns.LastConfirmedKill
    if type(kill) ~= "table" then return nil end
    if (GetTime() - (kill.at or 0)) > CONFIRMED_KILL_FRESHNESS then return nil end
    return kill
end

-- Combines every still-eligible nearby sighting into ONE message per category, instead of
-- ns.RecordNemesisContact's own say() firing once per suspect.
local function announceProximityGuess()
    local sightings = ns.RecentEnemySightings
    if type(sightings) ~= "table" then return end
    local now = GetTime()
    local mainNames, campingNames, rivalryNames = {}, {}, {}
    for guid, info in pairs(sightings) do
        if type(info) == "table" and (now - (info.lastSeenAt or 0)) <= SIGHTING_WINDOW then
            local result = ns.RecordNemesisContact(guid, info.name, info.faction, "death", info.class, false)
            if result then
                if result.main then mainNames[#mainNames + 1] = string.format("%s (%s)", result.name, result.descriptor) end
                if result.camping then campingNames[#campingNames + 1] = result.name end
                if result.rivalry then rivalryNames[#rivalryNames + 1] = result.name end
            end
        end
    end
    if #mainNames > 0 then
        say(string.format("%s %s nearby when you died - might've been one of them.",
            table.concat(mainNames, ", "), #mainNames == 1 and "was" or "were"))
    end
    if #campingNames > 0 then
        say(string.format("%s %s been nearby for your recent deaths - might be camping you.",
            table.concat(campingNames, " and "), #campingNames == 1 and "has" or "have"))
    end
    if #rivalryNames > 0 then
        say(string.format("You keep running into %s. Rivals?", table.concat(rivalryNames, " and ")))
    end
end

local deathPendingSince
local deathCombatEndedAt

local function resolveDeath()
    local remembered = store()
    if remembered then remembered.deathsThisSession = remembered.deathsThisSession + 1 end
    if not ns.FeatureEnabled("enemyNemesis") then return end
    local kill = freshConfirmedKill()
    if kill then
        -- Real, named attribution beats vague multi-suspect guessing - state who actually killed
        -- her, not hedge about everyone who happened to be standing nearby.
        local descriptor = kill.class and string.format("%s %s", tostring(kill.faction), tostring(kill.class)) or tostring(kill.faction)
        say(string.format("%s (%s) killed you - confirmed.", kill.name, descriptor))
        return
    end
    announceProximityGuess()
end

-- `UnitIsDeadOrGhost("player")` also returns true while the
-- player is using Feign Death (a Hunter ability that mimics death to the game's own unit-state
-- API, specifically so mobs lose aggro) - a classic, well-documented WoW addon pitfall this file
-- never excluded. Reported live: "32 deaths" in one dungeon run with zero real deaths, which lines
-- up almost exactly with MIN_DEATH_COUNT_GAP (10s) over a ~6 minute run (max ~36 possible counts)
-- - strong evidence this was counting Feign Death uses, not real deaths, for a Hunter kiting
-- during combat. `UnitIsFeignDeath` is the real, documented API to distinguish the two.
local function checkDeath()
    local okDead, isDead = pcall(UnitIsDeadOrGhost, "player")
    if not okDead then return end
    local okFeign, isFeigning = pcall(UnitIsFeignDeath, "player")
    if isDead and (okFeign and isFeigning) then
        -- Don't count it, and don't let a feign hold wasDead/pending state either - the moment
        -- the feign ends, isDead naturally goes back to false on its own with nothing left
        -- pending, so a REAL death starting right after is still detected fresh.
        wasDead = false
        return
    end
    if isDead and not wasDead and (GetTime() - lastDeathCountedAt) >= MIN_DEATH_COUNT_GAP then
        lastDeathCountedAt = GetTime()
        deathPendingSince, deathCombatEndedAt = GetTime(), nil
    end
    if deathPendingSince then
        if inCombatNow() then
            deathCombatEndedAt = nil -- still fighting (or back in it) - not actually over yet
        else
            deathCombatEndedAt = deathCombatEndedAt or GetTime()
        end
        local bufferSatisfied = deathCombatEndedAt and (GetTime() - deathCombatEndedAt) >= COMBAT_END_BUFFER
        local timedOut = (GetTime() - deathPendingSince) >= DEATH_RESOLVE_TIMEOUT
        if bufferSatisfied or timedOut then
            deathPendingSince, deathCombatEndedAt = nil, nil
            resolveDeath()
        end
    end
    wasDead = isDead and true or false
end

C_Timer.NewTicker(DEATH_POLL_SECONDS, function() ns.SafeCall("enemyNemesis", checkDeath, nil) end)

-- Exposed for SessionRecap.lua / SessionMood.lua. Both persisted now.
ns.NemesisEventsThisSession = function() local s = store(); return s and s.nemesisEventsThisSession or 0 end
ns.DeathsThisSession = function() local s = store(); return s and s.deathsThisSession or 0 end

-- Exposed for a future NemesisWantedPoster.lua - read-only, callers must not mutate this table.
ns.NemesisContacts = function()
    local remembered = store()
    return (remembered and remembered.contacts) or {}
end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local remembered = store()
        local count = 0
        if remembered then for _ in pairs(remembered.contacts) do count = count + 1 end end
        return string.format("Enemy nemesis: %s | remembered contacts: %d | this session: %d | deaths: %d",
            tostring(ns.FeatureEnabled("enemyNemesis")), count,
            (remembered and remembered.nemesisEventsThisSession) or 0, (remembered and remembered.deathsThisSession) or 0)
    end)
end

-- /sophienemesis: lists everyone remembered so far - this is recall, not a live diagnostic, so
-- it doesn't follow the usual /sophiedebug naming pattern used for silent automatic features.
SLASH_SOPHIENEMESIS1 = "/sophienemesis"
SlashCmdList.SOPHIENEMESIS = function()
    local remembered = store()
    if not remembered or not next(remembered.contacts) then
        print("|cff66ccffSophie:|r no remembered enemy contacts yet.")
        return
    end
    print("|cff66ccffSophie (remembered contacts):|r")
    for _, info in pairs(remembered.contacts) do
        local descriptor = info.class and (tostring(info.faction) .. " " .. tostring(info.class)) or tostring(info.faction)
        local campNote = (#(info.deathTimes or {}) >= CAMP_THRESHOLD)
            and string.format(" [%d recent deaths nearby]", #info.deathTimes) or ""
        -- "death-confirmed" (ns.ConfirmNemesisKill) means C_DamageMeter actually named this player
        -- as the killing blow - a real confirmation, not the usual proximity guess.
        local kindLabel = info.lastKind == "death-confirmed" and "CONFIRMED kill" or tostring(info.lastKind)
        print(string.format("  %s (%s) - %s, seen %d time(s), last %.0fs ago%s",
            tostring(info.name), descriptor, kindLabel,
            info.timesSeen or 1, time() - (info.lastAt or time()), campNote))
    end
end
