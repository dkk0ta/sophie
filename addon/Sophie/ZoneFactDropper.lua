local _, ns = ...

-- A recurring ambient "drop random facts about this zone" dropper while you're actually in a
-- zone - distinct from a one-time zone-entry overview: that would be zone-CHANGE-triggered and
-- fire once ever per zone; this one is purely a timer interval, keeps going the whole time you're
-- in a zone, and deliberately asks for something DIFFERENT each time rather than repeating an
-- intro. Needs real judgment (an actual interesting fact, not a rule table), so routes through the
-- AI - uses ns.IsReplyPending()/ns.MarkAskSent() so it doesn't pile onto a backlog alongside
-- anything else.

local POLL_SECONDS = 30
local FACT_INTERVAL = 300 -- 5 minutes between ambient facts while in a zone

local lastFactAt = 0
-- When this file's own last ask was sent, cleared only once a reply has genuinely arrived since
-- then - the SHARED ns.IsReplyPending() check times out after 90s, far shorter than this file's
-- own 300s interval, so it alone was never actually preventing anything here - that flag exists to
-- stop a DIFFERENT ask from colliding with a fresh one, not to confirm THIS specific ask ever got
-- answered. Without this, a live session that never replied could pile up duplicate "drop a fact"
-- prompts, one every 5 minutes, because the interval alone kept allowing a new one regardless.
-- This tracks its own outstanding ask separately: no new one goes out until ns.LastReplyAt proves
-- a reply arrived after THIS ask was sent, however long that takes.
local pendingFactAskAt
local pendingFactZone
local factsAskedThisSession = 0
local MAX_TOLD_FACTS_PER_ZONE = 6 -- bounded, oldest dropped first

-- lastFactAt/pendingFactAskAt are persisted so a /reload doesn't lose them. lastFactAt uses
-- time() (real wall clock), NOT GetTime() - GetTime() only counts up from when the CURRENT
-- client process started, so a value saved by a previous session can read as AHEAD of a new
-- session's clock after a real relog, silently blocking this for hours. pendingFactAskAt deliberately
-- stays GetTime()-based (NOT switched) - it's compared against ns.LastReplyAt (AskQueue.lua),
-- which is itself a non-persisted, GetTime()-based, same-session-only signal; the two clocks
-- have to match. That leaves a narrower, pre-existing edge case unfixed (a relog while THIS
-- file's own ask is still outstanding can delay noticing the reply for a while) - not touched
-- here since fixing it properly means changing ns.LastReplyAt's clock everywhere it's used.
--
-- unlike most other cooldown-only
-- stores left account-wide on purpose this session, toldFacts below is real content memory - "what
-- have I already told THIS character about zone X" - not just a timestamp. Account-wide, a second
-- character would silently inherit character A's already-told-facts list for a zone it has never
-- even visited, suppressing facts it's never actually heard. Switched to ns.CharacterStore() for
-- the whole file (the cooldown fields riding along in the same table is harmless/more correct too).
local function store()
    local char = ns.CharacterStore()
    if not char then return nil end
    char.zoneFactDropper = type(char.zoneFactDropper) == "table" and char.zoneFactDropper or {}
    return char.zoneFactDropper
end

local restoredFactState = false
local function restoreFactState()
    local saved = store()
    if not saved then return end
    if type(saved.lastFactAt) == "number" then lastFactAt = saved.lastFactAt end
    if type(saved.pendingFactAskAt) == "number" then pendingFactAskAt = saved.pendingFactAskAt end
    if type(saved.pendingFactZone) == "string" then pendingFactZone = saved.pendingFactZone end
end

-- "Don't repeat yourself" (semantic dedup) - this file only ever tracked WHETHER a fact had been
-- asked about a zone, never WHAT was actually said, so two different sessions (or two visits weeks
-- apart) could easily get near-identical facts about the same zone. Captures the actual reply text
-- once confirmed (ns.LastReplyText, set by UI.lua's reply pipeline the moment ANY reply displays)
-- and remembers it per zone, fed back into the next ask for that same zone as "don't repeat these."
local function recordToldFact(zone, factText)
    if type(zone) ~= "string" or zone == "" or type(factText) ~= "string" or factText == "" then return end
    local saved = store()
    if not saved then return end
    saved.toldFacts = type(saved.toldFacts) == "table" and saved.toldFacts or {}
    saved.toldFacts[zone] = type(saved.toldFacts[zone]) == "table" and saved.toldFacts[zone] or {}
    local list = saved.toldFacts[zone]
    if #list >= MAX_TOLD_FACTS_PER_ZONE then table.remove(list, 1) end
    list[#list + 1] = factText
end

-- Zone facts are vulnerable to the same fact-fabrication failure mode as CompanionReactions.lua:
-- qwen3:8b runs `think: false` for every question by default (see qwenClient.js), so an "only if
-- genuinely confident" instruction has no real self-check behind it, and the model can confidently
-- cite real facts about the WRONG zone, or falsely hedge on whether a real zone even exists. This
-- ask is low-frequency (every 5 minutes) and not latency-critical, so it opts into the same
-- `think: true` marker (see main.js's REQUEST_THINKING_RE) used elsewhere to reduce both failure
-- modes - false uncertainty about a real zone, and wrong-zone fact-mixing.
local function dropFact()
    if not restoredFactState then restoredFactState = true; restoreFactState() end
    if not ns.FeatureEnabled("zoneOverview") then return end
    if pendingFactAskAt then
        if ns.LastReplyAt and ns.LastReplyAt >= pendingFactAskAt then
            recordToldFact(pendingFactZone, ns.LastReplyText)
            pendingFactAskAt, pendingFactZone = nil, nil -- confirmed answered - free to consider asking again
            local saved = store()
            if saved then saved.pendingFactAskAt, saved.pendingFactZone = nil, nil end
        else
            return -- still waiting on our own last ask; don't pile another on top of it
        end
    end
    if time() - lastFactAt < FACT_INTERVAL then return end
    -- Deliberately does NOT also check the shared ns.IsReplyPending() flag - that flag is set by
    -- ANY feature's ask, and checking it here would starve this file behind other ambient askers.
    -- pendingFactAskAt above already stops this file from piling onto itself.
    local okZone, zone = pcall(GetZoneText)
    if not okZone or type(zone) ~= "string" or zone == "" then return end
    local saved = store()
    -- A prompt asking for "a hidden detail, anything NOT generic" is the strongest possible
    -- invitation to invent something specific-sounding, and gating that only by wording ("ONLY if
    -- you're genuinely confident") doesn't work: qwen3:8b runs think:false for every call, so it
    -- has no real mechanism to check its own certainty - an instruction to only speak when certain
    -- has nothing to verify against. The fix proven to work (see QuestLoreCommentary.lua's own
    -- matching fix) is to stop inviting ANY specific fact at all. This feature still exists (an
    -- ambient zone reaction, not removed), it just doesn't claim to know anything specific about
    -- the zone beyond its real name.
    local prompt = string.format(
        'Give a short, genuinely different-sounding atmospheric or in-character reaction to still '
        .. 'being in "%s" right now, for a small speech bubble - a passing thought, mood, or '
        .. 'curiosity about the place, NOT a fact. Do NOT state any specific NPC name, historical '
        .. 'event, or lore detail about this zone, even one you think you recognize - you have no '
        .. 'verified source for anything beyond its real name. 1-2 sentences.', zone)
    lastFactAt = time()
    pendingFactAskAt, pendingFactZone = GetTime(), zone
    if saved then
        saved.lastFactAt, saved.pendingFactAskAt, saved.pendingFactZone = lastFactAt, pendingFactAskAt, zone
    end
    ns.EnqueueAutomaticAsk(prompt, function(ok)
        if ok then factsAskedThisSession = factsAskedThisSession + 1 end
    end)
end

ns.ZoneFactsAskedThisSession = function() return factsAskedThisSession end -- exposed for a future SessionRecap.lua

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("zoneFactDropper", dropFact, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Zone facts: %s | since last: %.0fs (interval %ds) | pending: %s",
            tostring(ns.FeatureEnabled("zoneOverview")), time() - lastFactAt, FACT_INTERVAL,
            tostring(pendingFactAskAt ~= nil))
    end)
end

-- Fires silently and automatically by design, same diagnostic-first pattern as every other
-- automatic feature's debug command in this addon.
SlashCmdList.SOPHIEFACTDEBUG = function()
    print(string.format(
        "|cff66ccffSophie (fact debug):|r feature=%s currentZone=%s replyPending=%s",
        tostring(ns.FeatureEnabled("zoneOverview")), tostring(GetZoneText()),
        tostring(type(ns.IsReplyPending) == "function" and ns.IsReplyPending())))
    print(string.format("  seconds since last fact: %.0f (interval is %ds)", time() - lastFactAt, FACT_INTERVAL))
    print(string.format("  own ask still unanswered?: %s", tostring(pendingFactAskAt ~= nil)))
end
