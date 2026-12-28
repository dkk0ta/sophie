local _, ns = ...

-- "If a character enters a new zone like Ashenvale, Sophie gives an explanation about the zone -
-- lore, level range and dungeons." Lore/level-range/dungeons are stable, well-known facts for any
-- real WoW zone (not server-specific data needing live verification the way an NPC name or item
-- price would be), so one request covering all three in prose is simpler than stitching an
-- AI-written lore paragraph together with separately-sourced mechanical data - routes through the
-- AI, same seam as a future QuestLoreCommentary.lua and /sophie itself.
--
-- Design choice, not a silent default: this announces each zone only ONCE EVER (persisted,
-- survives /reload) - this is a real AI turn, not a free local string, so re-describing a zone
-- you've already heard about every time you wander back through it would be wasteful and
-- repetitive.
--
-- Uses only its OWN pendingZoneAskAt tracking (ns.LastReplyAt), not any shared "is anything
-- pending" flag - any OTHER feature's ask in flight at the moment zone entry is confirmed would
-- otherwise silently block this one with no second chance for that zone without leaving and
-- re-entering. Retried every poll (pendingAskZone) until it actually goes out.
--
-- A zone is only marked seen once ns.LastReplyAt confirms a reply arrived after the ask - if a
-- reply gets lost, the zone stays correctly un-marked rather than being permanently "described"
-- with nothing ever shown.
--
-- Reacts IMMEDIATELY and locally the moment she notices a new zone (same instant as the ask going
-- out), with the real lore/level/dungeon answer still following later via the normal reply
-- pipeline once the AI gets to it - "react now, elaborate later."

local ZONE_REACTION_LINES = {
    "Huh, never been to %s before. Let me think about this place...",
    "First time in %s. Give me a second to recall what I know.",
    "Oh, %s! Haven't set foot here before - let me think.",
    "New ground - %s. One moment.",
    "%s, huh. Haven't explored here yet.",
}

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Zone", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local POLL_SECONDS = 5
local CONFIRM_POLLS = 2 -- stops border flicker from counting as a real zone entry

-- Without a delay, the very-first-zone-observed branch below would ask immediately (within one
-- POLL_SECONDS tick of login, ~5s) - too fast, before things have settled, same reasoning as
-- WelcomeBack.lua. Captured once, at file load (= login/reload time), so the branch below can
-- gate on the same shared ns.LOGIN_FIRST_SPEAK_DELAY_SECONDS without touching normal zone-to-zone
-- transition detection later in the session at all.
local loadedAt = GetTime()

local lastZone
local pendingZone
local pendingCount = 0
-- When this file's own last ask was sent, and which zone it was about - cleared (and that zone
-- marked seen) ONLY once a reply has genuinely arrived since then (ns.LastReplyAt advances past
-- this). Deliberately NO stale-timeout fallback - that would be fine for a ONE-TIME lost reply,
-- but actively harmful when NOTHING is replying to anything for an extended stretch (a deeper
-- bridge/AI problem): it would re-queue a duplicate ask for the same zone forever. Stays blocked
-- until a reply genuinely arrives; /sophiezoneforget is the manual escape hatch if a reply
-- truly never comes, not an automatic timer.
local pendingZoneAskAt
local pendingZoneName
-- A zone whose overview ask hasn't gone out yet (skipped because our own last ask was still
-- unanswered) - retried every poll while still in this same zone, instead of only getting one
-- shot at the moment entry was confirmed.
local pendingAskZone

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.zoneOverview = type(db.zoneOverview) == "table" and db.zoneOverview or {}
    db.zoneOverview.seenZones = type(db.zoneOverview.seenZones) == "table" and db.zoneOverview.seenZones or {}
    return db.zoneOverview
end

-- pendingZoneAskAt/pendingZoneName are persisted - a /reload wipes plain Lua locals to nil, but
-- the ask already sent is NOT wiped, it's still out there. If its reply hadn't arrived yet by the
-- time of the reload, the very next poll would otherwise see "no ask in flight" and send a SECOND
-- brand new ask for the same zone, complete with its own fresh random instant line - repeat across
-- enough reloads before any one reply lands and you get several different lines for one zone.
-- Restored once at the first real poll after load, so a reload mid-wait looks like "already
-- asked, still waiting" instead of "never asked."
local restoredOutstandingAsk = false
local function restoreOutstandingAsk()
    local remembered = store()
    if not remembered then return end
    if type(remembered.outstandingZone) == "string" and type(remembered.outstandingAskAt) == "number" then
        pendingZoneName = remembered.outstandingZone
        pendingZoneAskAt = remembered.outstandingAskAt
    end
end

local sessionDescribedCount = 0 -- exposed for a future SessionRecap.lua

local function askAboutZone(zone)
    local remembered = store()
    if not remembered then return end
    if remembered.seenZones[zone] then pendingAskZone = nil; return end -- already described, ever
    if pendingZoneAskAt then
        if ns.LastReplyAt and ns.LastReplyAt >= pendingZoneAskAt then
            -- A reply arrived since our ask went out - trust it was the answer and mark that
            -- zone (not necessarily this one, if the player has since moved on) described.
            if pendingZoneName and not remembered.seenZones[pendingZoneName] then
                remembered.seenZones[pendingZoneName] = true
                sessionDescribedCount = sessionDescribedCount + 1
            end
            pendingZoneAskAt, pendingZoneName = nil, nil
            remembered.outstandingAskAt, remembered.outstandingZone = nil, nil
            if remembered.seenZones[zone] then pendingAskZone = nil; return end
        else
            pendingAskZone = zone
            return
        end
    end
    -- A wording-only "only state a specific NPC name/event if genuinely confident" instruction is
    -- not reliable here (see QuestLoreCommentary.lua's/ZoneFactDropper.lua's matching fixes) -
    -- qwen3:8b runs think:false for every call and has no real mechanism to check its own
    -- certainty before answering. The level-range part is real, grounded data (ground.js's
    -- ZONE_OVERVIEW_KEYWORDS path, zoneData.js) appended server-side - but zoneData.js has NO
    -- dungeon-association data for any zone at all, so a "mention any dungeons in or near it ONLY
    -- if given real data" wording could never actually be satisfied by real data, and the model
    -- would guess one anyway (e.g. claiming a dungeon in the wrong zone entirely). Dungeon mention
    -- is removed entirely, same root-cause-removal pattern as everywhere else - no half-measure
    -- wording fix, since there is no real source this project has for zone-to-dungeon association
    -- at all. The model still reacts to the real grounded level-range fact once it's appended;
    -- this local prompt no longer asks for anything beyond that.
    local prompt = string.format(
        'I just entered the zone "%s". Give a short, warm or curious reaction for my speech '
        .. 'bubble to arriving here - mention its level range ONLY if you have been given real '
        .. 'data for it below; do NOT state any specific NPC name, historical event, lore/history '
        .. 'detail, or nearby dungeon about this zone, even one you think you recognize - you have '
        .. 'no verified source for anything beyond its real name and whatever real data is given '
        .. 'to you. This is vanilla/Classic-era WoW ONLY - before even the Burning Crusade '
        .. 'expansion; no Outland, Burning Crusade, Wrath of the Lich King, or any later content. '
        .. 'Keep the whole thing skimmable.', zone)
    pendingZoneAskAt = GetTime()
    pendingZoneName = zone
    pendingAskZone = nil
    remembered.outstandingAskAt = pendingZoneAskAt
    remembered.outstandingZone = zone
    -- Deliberately NOT marked seenZones[zone] = true here anymore - only once the reply is
    -- actually confirmed, above.
    local line = ZONE_REACTION_LINES[math.random(#ZONE_REACTION_LINES)]
    say(string.format(line, zone))
    ns.EnqueueAutomaticAsk(prompt, function(ok)
        if not ok then
            -- Failed to actually send (bridge down, outbox full, etc.) - treat like it never
            -- happened so the next poll retries instead of permanently skipping a zone.
            pendingZoneAskAt, pendingZoneName = nil, nil
            remembered.outstandingAskAt, remembered.outstandingZone = nil, nil
            pendingAskZone = zone
        end
    end)
end

-- GetZoneText() returns the instance's own name while inside a dungeon/raid, same as any
-- open-world zone - so entering a raid for the first time would fire this file's ordinary AI
-- zone-overview ask. A wording-only "do NOT state any specific NPC name... even one you think you
-- recognize" instruction is not a reliable defense against the model inventing a boss that
-- doesn't exist in the real roster (same wording-only failure mode as DungeonBossBriefing.lua's
-- own fix). A dungeon/raid is never sent through the free-lore AI ask at all -
-- DungeonBossBriefing.lua/DungeonQuestOverview.lua already own "you just entered a dungeon/raid"
-- with real-data-only reactions, so this feature has nothing useful left to add there anyway.
-- Marked seen locally (no AI round trip, nothing to wait for) so it's a true no-op, not a silent
-- retry loop.
local function inDungeonOrRaid()
    local okInstance, inInstance, instanceType = pcall(IsInInstance)
    return okInstance and inInstance and (instanceType == "party" or instanceType == "raid")
end

local function check()
    if not restoredOutstandingAsk then restoredOutstandingAsk = true; restoreOutstandingAsk() end
    if not ns.FeatureEnabled("zoneOverview") then
        lastZone, pendingZone, pendingCount, pendingAskZone = nil, nil, 0, nil
        pendingZoneAskAt, pendingZoneName = nil, nil
        return
    end
    local zone = GetZoneText()
    if type(zone) ~= "string" or zone == "" then return end
    if inDungeonOrRaid() then
        local remembered = store()
        if remembered and not remembered.seenZones[zone] then remembered.seenZones[zone] = true end
        lastZone, pendingZone, pendingCount, pendingAskZone = zone, nil, 0, nil
        return
    end
    if pendingAskZone and pendingAskZone == zone then
        askAboutZone(zone) -- retry a stalled ask for the zone we're still standing in
    end
    if lastZone == nil then
        if (GetTime() - loadedAt) < (ns.LOGIN_FIRST_SPEAK_DELAY_SECONDS or 90) then
            return -- still inside the login grace period - leave lastZone nil, try again next poll
        end
        -- The very first zone observed gets the same chance as any zone walked into (not treated
        -- as an untouchable baseline) - seenZones still correctly skips it if it was already
        -- described in a past session.
        lastZone, pendingZone, pendingCount = zone, nil, 0
        askAboutZone(zone)
        return
    end
    if zone == lastZone then pendingZone, pendingCount = nil, 0; return end

    if zone == pendingZone then
        pendingCount = pendingCount + 1
    else
        pendingZone, pendingCount = zone, 1
    end
    if pendingCount < CONFIRM_POLLS then return end

    lastZone, pendingZone, pendingCount = zone, nil, 0
    askAboutZone(zone)
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("zoneOverview", check, nil) end)

ns.ZonesDescribedThisSession = function() return sessionDescribedCount end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local remembered = store()
        local seenCount = 0
        if remembered then for _ in pairs(remembered.seenZones) do seenCount = seenCount + 1 end end
        return string.format("Zone overview: %s | zones described: %d | pending: %s | retry queued: %s",
            tostring(ns.FeatureEnabled("zoneOverview")), seenCount, tostring(pendingZoneAskAt ~= nil),
            tostring(pendingAskZone))
    end)
end

-- This fires silently and automatically by design, so a no-op is otherwise indistinguishable from
-- "already described this zone" vs "something's actually broken". Optional zone-name argument -
-- checking whether a PAST zone (already left) got silently marked "described" despite no reply
-- ever showing up needs a way to check a zone without physically standing in it.
SlashCmdList.SOPHIEZONEDEBUG = function(input)
    local remembered = store()
    local seenCount = 0
    if remembered then for _ in pairs(remembered.seenZones) do seenCount = seenCount + 1 end end
    print(string.format(
        "|cff66ccffSophie (zone debug):|r feature=%s currentZone=%s lastConfirmedZone=%s zonesDescribedSoFar=%d",
        tostring(ns.FeatureEnabled("zoneOverview")), tostring(GetZoneText()), tostring(lastZone), seenCount))
    print(string.format("  alreadyDescribedThisZone=%s",
        tostring(remembered and remembered.seenZones[GetZoneText() or ""] == true)))
    print(string.format("  own ask still unanswered?: %s | retry queued for zone: %s",
        tostring(pendingZoneAskAt ~= nil), tostring(pendingAskZone)))
    local queried = (input or ""):match("^%s*(.-)%s*$")
    if queried ~= "" then
        print(string.format("  queried zone \"%s\": alreadyDescribed=%s", queried,
            tostring(remembered and remembered.seenZones[queried] == true)))
    end
end

-- Manual recovery for a zone that got stuck marked "described" under the old bug above (ask sent
-- but reply lost) - un-marks it so the normal retry path will ask about it again next time you're
-- confirmed standing in it (walk out and back in, or just wait if you're already there - the next
-- poll re-checks pendingAskZone/lastZone state).
SLASH_SOPHIEZONEFORGET1 = "/sophiezoneforget"
SlashCmdList.SOPHIEZONEFORGET = function(input)
    local zone = (input or ""):match("^%s*(.-)%s*$")
    if zone == "" then
        print("|cff66ccffSophie:|r usage: /sophiezoneforget <exact zone name>")
        return
    end
    local remembered = store()
    if not remembered or not remembered.seenZones[zone] then
        print(string.format("|cff66ccffSophie:|r \"%s\" wasn't marked described - nothing to forget.", zone))
        return
    end
    remembered.seenZones[zone] = nil
    if zone == lastZone then lastZone = nil end -- forces a fresh "first zone observed" ask if still here
    print(string.format("|cff66ccffSophie:|r forgot \"%s\" - she'll describe it again next time you're confirmed there.", zone))
end
