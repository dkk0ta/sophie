local _, ns = ...

-- "Gather all the data in pvp... make a summarize out of the data weeks later... about classes
-- too, like 32% of your deaths were from shamans." Builds on top of EnemyNemesis.lua's real
-- per-player contact tracking (already persisted forever) plus ns.ConfirmNemesisKill (real
-- C_DamageMeter attacker confirmation, not the old proximity guess) - this file adds a running,
-- timestamped log of CONFIRMED PvP deaths by class, so a real percentage breakdown can be computed
-- later.
--
-- Confirmed-only, not proximity guesses too - a smaller, honest sample ("32% of your CONFIRMED
-- deaths") beats a fuzzier one padded with guesses. Never computes a percentage the AI could
-- mistake for more certain than it is - the real counts/percentages are computed HERE in Lua and
-- handed to the AI as already-true numbers to phrase naturally, the same "never let the AI invent
-- data it should be reading" principle as every other summary feature in this addon.

local MAX_STORED_DEATHS = 500
local WEEK_SECONDS = 7 * 24 * 60 * 60
local AUTO_CHECK_SECONDS = 1800 -- how often to check whether a weekly auto-summary is due

local MAX_STORED_DAMAGE_EVENTS = 500

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.pvpSummary = type(db.pvpSummary) == "table" and db.pvpSummary or {}
    local s = db.pvpSummary
    s.confirmedDeaths = type(s.confirmedDeaths) == "table" and s.confirmedDeaths or {}
    -- Same shape/cap/confirmed-only discipline as confirmedDeaths, just the other direction:
    -- players YOU killed.
    s.confirmedKills = type(s.confirmedKills) == "table" and s.confirmedKills or {}
    -- Unlike confirmedDeaths (only the killing blow), this logs damage from ANY known enemy
    -- player across EVERY fight, survived or not - fed by PvpDamageByClass.lua after each fight
    -- ends. Answers "who hits you hardest overall", a bigger and different question than "who's
    -- actually killed you".
    s.damageEvents = type(s.damageEvents) == "table" and s.damageEvents or {}
    -- defaulting this to 0 made
    -- checkAutoSummary() below treat a BRAND NEW install as immediately "overdue" for its weekly
    -- summary (now - 0 is always >= WEEK_SECONDS), firing on the very first 30-minute tick after
    -- install with sinceEpoch=0 - pulling ALL-TIME confirmed deaths/kills/damage but still
    -- labeling the result "for this past week." A new player with weeks of prior PvP history
    -- would get a misleadingly-labeled summary the first time this ever runs. Defaulting to
    -- time() instead means the clock only starts now - the first real automatic summary won't
    -- fire until a genuine week has passed, and its window will then actually BE that week.
    s.lastAutoSummaryAt = type(s.lastAutoSummaryAt) == "number" and s.lastAutoSummaryAt or time()
    return s
end

-- Both confirmedDeaths and confirmedKills entries carry one of these, computed at the moment
-- they're recorded - "every kill or death, open world or BG" needs this distinction to mean
-- anything. A plain IsInInstance() check, same convention as KillTracker.lua's own inPvpInstance.
function ns.CurrentPvpContext()
    local okInstance, inInstance, instanceType = pcall(IsInInstance)
    if not okInstance or not inInstance then return "openworld" end
    if instanceType == "arena" then return "arena" end
    if instanceType == "pvp" then return "battleground" end
    return "openworld"
end

-- Called from EnemyNemesis.lua's ns.ConfirmNemesisKill once C_DamageMeter has actually named the
-- real attacker (never from the old "possibly involved" proximity guess - that path never calls
-- this). class/faction may be nil if they weren't known for that sighting; still recorded (just
-- won't contribute to the class breakdown specifically).
function ns.RecordConfirmedPvpDeath(class, faction, name, context)
    local s = store()
    if not s then return end
    table.insert(s.confirmedDeaths, 1, {
        class = (type(class) == "string" and class ~= "") and class or nil,
        faction = (type(faction) == "string" and faction ~= "") and faction or nil,
        context = (type(context) == "string" and context ~= "") and context or nil,
        name = name, at = time(),
    })
    while #s.confirmedDeaths > MAX_STORED_DEATHS do table.remove(s.confirmedDeaths) end
end

-- Called from KillTracker.lua's recordKill once its target-polling alive->dead detection confirms
-- a real enemy-player kill - same honest-approximate class as that file's own kill detection
-- (polling, not combat-log), but a genuinely tracked permanent event rather than its own 20-entry,
-- reset-on-login recentKills list.
function ns.RecordConfirmedPvpKill(class, faction, name, context)
    local s = store()
    if not s then return end
    table.insert(s.confirmedKills, 1, {
        class = (type(class) == "string" and class ~= "") and class or nil,
        faction = (type(faction) == "string" and faction ~= "") and faction or nil,
        context = (type(context) == "string" and context ~= "") and context or nil,
        name = name, at = time(),
    })
    while #s.confirmedKills > MAX_STORED_DEATHS do table.remove(s.confirmedKills) end
end

-- Called from PvpDamageByClass.lua after each fight ends (survived or not), once per enemy player
-- whose damage-to-you was identifiable. amount is that fight's total from that one attacker.
function ns.RecordDamageTakenFromPlayer(class, faction, amount)
    local s = store()
    if not s or type(amount) ~= "number" or amount <= 0 then return end
    table.insert(s.damageEvents, 1, {
        class = (type(class) == "string" and class ~= "") and class or nil,
        faction = (type(faction) == "string" and faction ~= "") and faction or nil,
        amount = amount, at = time(),
    })
    while #s.damageEvents > MAX_STORED_DAMAGE_EVENTS do table.remove(s.damageEvents) end
end

-- Same shape as classBreakdown but sums AMOUNT rather than counting occurrences - "32% of your
-- deaths" is a kill-count question, "who hits you hardest overall" is a damage-volume question,
-- genuinely different stats even though both are "class breakdowns".
local function damageBreakdown(sinceEpoch)
    local s = store()
    if not s then return 0, {} end
    local total, byClass = 0, {}
    for _, entry in ipairs(s.damageEvents) do
        if not sinceEpoch or entry.at >= sinceEpoch then
            total = total + entry.amount
            if entry.class then byClass[entry.class] = (byClass[entry.class] or 0) + entry.amount end
        end
    end
    return total, byClass
end

local function describeDamageBreakdown(total, byClass)
    if total <= 0 then return "no damage-from-known-players recorded yet" end
    local classNames = {}
    for class in pairs(byClass) do classNames[#classNames + 1] = class end
    table.sort(classNames, function(a, b) return byClass[a] > byClass[b] end)
    local parts = {}
    for _, class in ipairs(classNames) do
        local pct = math.floor((byClass[class] / total) * 100 + 0.5)
        parts[#parts + 1] = string.format("%d%% from %s", pct, class)
    end
    if #parts == 0 then return string.format("%d total damage taken, but none with a known attacker class", math.floor(total)) end
    return string.format("%d total damage taken from identifiable enemy players: %s", math.floor(total), table.concat(parts, "; "))
end

-- Returns total count + a class->count table, filtered to entries at or after sinceEpoch (nil
-- means all-time). Class-less entries still count toward the total (so a percentage denominator
-- is always honest) but don't add to any class's bucket. Takes the entry LIST (confirmedDeaths or
-- confirmedKills) rather than being hardcoded to deaths, so kills get the exact same real
-- breakdown instead of a separate near-duplicate function.
local function classBreakdown(entries, sinceEpoch)
    local total, byClass = 0, {}
    for _, entry in ipairs(entries) do
        if not sinceEpoch or entry.at >= sinceEpoch then
            total = total + 1
            if entry.class then byClass[entry.class] = (byClass[entry.class] or 0) + 1 end
        end
    end
    return total, byClass
end

-- Also counts entries by context (openworld/battleground/arena) - "open world pvp or bg" was the
-- explicit ask, so the breakdown should actually say which was which, not just a flat total.
local function contextBreakdown(entries, sinceEpoch)
    local byContext = {}
    for _, entry in ipairs(entries) do
        if (not sinceEpoch or entry.at >= sinceEpoch) and entry.context then
            byContext[entry.context] = (byContext[entry.context] or 0) + 1
        end
    end
    return byContext
end

-- Formats the real counts into plain sentences the AI is told to use VERBATIM for the numbers
-- (never asked to compute or estimate a percentage itself) - only the phrasing/tone is its job.
-- noun is "death"/"kill" so one function serves both directions.
local function describeBreakdown(noun, total, byClass, byContext)
    if total == 0 then return string.format("no confirmed PvP %ss recorded yet", noun) end
    local classNames = {}
    for class in pairs(byClass) do classNames[#classNames + 1] = class end
    table.sort(classNames, function(a, b) return byClass[a] > byClass[b] end)
    local parts = {}
    for _, class in ipairs(classNames) do
        local pct = math.floor((byClass[class] / total) * 100 + 0.5)
        parts[#parts + 1] = string.format("%d%% to %s (%d of %d)", pct, class, byClass[class], total)
    end
    local classPart = (#parts == 0)
        and string.format("%d confirmed %s(s), but none with a known class", total, noun)
        or string.format("%d confirmed %s(s) total: %s", total, noun, table.concat(parts, "; "))
    local contextParts = {}
    for _, ctx in ipairs({ "openworld", "battleground", "arena" }) do
        if byContext[ctx] then contextParts[#contextParts + 1] = string.format("%d in %s", byContext[ctx], ctx) end
    end
    if #contextParts > 0 then
        return string.format("%s (by location: %s)", classPart, table.concat(contextParts, ", "))
    end
    return classPart
end

local function askForSummary(windowLabel, total, byClass, byContext, killTotal, killByClass, killByContext, enqueue, sinceEpoch)
    local dmgTotal, dmgByClass = damageBreakdown(sinceEpoch)
    local prompt = string.format(
        'Give me a short PvP summary %s, in your own voice - dry, not a lecture. The REAL data '
        .. '(use these exact numbers/percentages, don\'t recompute or guess): confirmed deaths by '
        .. "class: %s. Confirmed kills (players I killed) by class: %s. Overall damage taken from "
        .. "enemy players (not just deaths): %s. If there's "
        .. "nothing meaningful yet, just say so plainly instead of padding it out. 1-3 sentences "
        .. "for my speech bubble.",
        windowLabel, describeBreakdown("death", total, byClass, byContext),
        describeBreakdown("kill", killTotal, killByClass, killByContext),
        describeDamageBreakdown(dmgTotal, dmgByClass))
    if enqueue then
        ns.EnqueueAutomaticAsk(prompt)
    else
        local ok, reason = ns.Ask(prompt)
        if not ok then
            print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
        end
    end
end

-- On-demand: "give me a pvp summary" etc, routed through NaturalLanguageCommand.lua's PVP_SUMMARY
-- action. All-time stats, since the player explicitly asked.
function ns.AskPvpSummary()
    if not ns.FeatureEnabled("pvpRatingAdvisor") then
        print("|cff66ccffSophie:|r PvP summary is turned off (Esc > Options > AddOns > Sophie).")
        return
    end
    local s = store()
    local total, byClass = classBreakdown(s and s.confirmedDeaths or {}, nil)
    local byContext = contextBreakdown(s and s.confirmedDeaths or {}, nil)
    local killTotal, killByClass = classBreakdown(s and s.confirmedKills or {}, nil)
    local killByContext = contextBreakdown(s and s.confirmedKills or {}, nil)
    askForSummary("covering everything I've got on record", total, byClass, byContext,
        killTotal, killByClass, killByContext, false, nil)
end

-- Automatic weekly check - only fires if genuinely due (7+ days since the last one) AND there's at
-- least one new confirmed death/kill since then, so a quiet week stays quiet rather than repeating
-- "nothing to report" every 30 minutes forever.
local function checkAutoSummary()
    if not ns.FeatureEnabled("pvpRatingAdvisor") then return end
    local s = store()
    if not s then return end
    local now = time()
    if (now - s.lastAutoSummaryAt) < WEEK_SECONDS then return end
    local sinceEpoch = s.lastAutoSummaryAt
    local total, byClass = classBreakdown(s.confirmedDeaths, sinceEpoch)
    local byContext = contextBreakdown(s.confirmedDeaths, sinceEpoch)
    local killTotal, killByClass = classBreakdown(s.confirmedKills, sinceEpoch)
    local killByContext = contextBreakdown(s.confirmedKills, sinceEpoch)
    local dmgTotal = damageBreakdown(sinceEpoch)
    if total == 0 and killTotal == 0 and dmgTotal <= 0 then return end -- nothing new - don't reset the timer, just wait for real data
    s.lastAutoSummaryAt = now
    askForSummary("for this past week", total, byClass, byContext, killTotal, killByClass, killByContext, true, sinceEpoch)
end

C_Timer.NewTicker(AUTO_CHECK_SECONDS, function() ns.SafeCall("pvpSummary", checkAutoSummary, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local s = store()
        local total = classBreakdown(s and s.confirmedDeaths or {}, nil)
        local killTotal = classBreakdown(s and s.confirmedKills or {}, nil)
        return string.format("PvP summary: %s | confirmed deaths on record: %d | confirmed kills on record: %d | last weekly summary: %s",
            tostring(ns.FeatureEnabled("pvpRatingAdvisor")), total, killTotal,
            (s and s.lastAutoSummaryAt and s.lastAutoSummaryAt > 0)
                and string.format("%.0f day(s) ago", (time() - s.lastAutoSummaryAt) / 86400) or "never")
    end)
end

-- Diagnostic-first, same pattern as every other automatic feature here.
SlashCmdList.SOPHIEPVPSUMMARYDEBUG = function(msg)
    local s = store()
    if msg == "test" then
        local total, byClass = classBreakdown(s and s.confirmedDeaths or {}, nil)
        local byContext = contextBreakdown(s and s.confirmedDeaths or {}, nil)
        local killTotal, killByClass = classBreakdown(s and s.confirmedKills or {}, nil)
        local killByContext = contextBreakdown(s and s.confirmedKills or {}, nil)
        print("|cff66ccffSophie (pvp summary debug):|r firing on-demand summary now")
        askForSummary("covering everything I've got on record", total, byClass, byContext, killTotal, killByClass, killByContext, false)
        return
    end
    local total = classBreakdown(s and s.confirmedDeaths or {}, nil)
    local killTotal = classBreakdown(s and s.confirmedKills or {}, nil)
    print(string.format(
        "|cff66ccffSophie (pvp summary debug):|r feature=%s confirmedDeathsStored=%d confirmedKillsStored=%d lastAutoSummaryDaysAgo=%s",
        tostring(ns.FeatureEnabled("pvpRatingAdvisor")), total, killTotal,
        (s and s.lastAutoSummaryAt and s.lastAutoSummaryAt > 0)
            and string.format("%.1f", (time() - s.lastAutoSummaryAt) / 86400) or "never"))
    print("  (run '/sophiedebug pvpsummary test' to fire a real on-demand summary now)")
end
