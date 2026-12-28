local _, ns = ...

-- Lightweight personality reactions in Sophie's speech bubble - rare spawn nearby, leveling up,
-- earning achievement points, meeting a never-before-seen creature type - distinct from every
-- other file here, which is all *useful* advice. This is just flavor.
--
-- All timer-polled, no new RegisterEvent - same caution as every other passive feature.
--
-- Rare-spawn detection reuses NearbyQuestNpc.lua's nameplate1..40 unit-token scan, but pings on
-- classification alone, regardless of quest log - so a rare mob tied to a quest objective could
-- ping once from NearbyQuestNpc.lua (practical) and once from here (flavor). Guarded with a shared
-- cross-file cooldown (ns.WasRecentlyMentioned/ns.MarkMentioned) so the same mob can't double-ping
-- within moments - each feature's own toggle and longer-term re-ping cooldown are untouched.
--
-- Achievement reactions are deliberately generic ("you just earned an achievement!") rather than
-- naming which one - there is no safe way to identify *which* achievement just completed without
-- the ACHIEVEMENT_EARNED event, which is deliberately avoided; comparing
-- GetTotalAchievementPoints() before/after at least tells us *that* one did.

local POLL_SECONDS = 5
local RARE_PING_COOLDOWN = 600
local RARE_CLASSIFICATIONS = { rare = true, rareelite = true, worldboss = true }
local MAX_NAMEPLATE_UNITS = 40

local lastLevel

local function say(title, message)
    if type(ns.ShowToast) == "function" then ns.ShowToast(title, message)
    else print("|cff66ccffSophie:|r " .. message) end
end

-- "Never seen this creature before" is persisted forever per character, same once-ever philosophy
-- as ZoneOverview.lua, via SophieDB rather than an in-memory set. Deliberately nothing related
-- to player death/combat log.
local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.companionReactions = type(db.companionReactions) == "table" and db.companionReactions or {}
    local s = db.companionReactions
    s.seenCreatureIds = type(s.seenCreatureIds) == "table" and s.seenCreatureIds or {}
    -- rarePings/newCreaturesThisSession/achievementBaseline/lastAchievementPoints persisted so
    -- "session" means "since you logged in," not "since the last reload" - see
    -- resetSessionCountersIfFreshLogin() below for where these actually get cleared.
    s.rarePings = type(s.rarePings) == "table" and s.rarePings or {}
    s.newCreaturesThisSession = type(s.newCreaturesThisSession) == "number" and s.newCreaturesThisSession or 0
    return s
end

-- IsReloadingUi() is the real Blizzard API for telling a /reload apart from a genuine fresh login -
-- only a fresh login clears these, so a /reload mid-session no longer silently zeroes the counters.
--
-- Running this at bare file-load time is unreliable: store() -> ns.CharacterStore() ->
-- UnitName("player") isn't reliably populated that early (same issue SessionRecap.lua's own
-- baseline addresses), so a one-shot reset at load time could silently no-op forever for an
-- entire real play session, letting newCreaturesThisSession etc. accumulate across many logins.
-- Waiting for PLAYER_ENTERING_WORLD instead, exactly like SessionRecap.lua does, avoids that.
local function resetSessionCountersIfFreshLogin()
    local s = store()
    if not s then return end
    if type(IsReloadingUi) == "function" and IsReloadingUi() then return end
    s.rarePings, s.newCreaturesThisSession = {}, 0
    s.achievementBaseline, s.lastAchievementPoints = nil, nil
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

local function visibleNameplateUnits()
    local units = {}
    for index = 1, MAX_NAMEPLATE_UNITS do
        local unit = "nameplate" .. index
        local okExists, exists = pcall(UnitExists, unit)
        if okExists and exists then units[#units + 1] = unit end
    end
    return units
end

-- GENUINE technical limit: no WoW addon API exposes a mob's loot table, so "does THIS rare drop a
-- specific mount/pet" is not something this file can ever look up directly - a hardcoded drop
-- database would be guessing for Forever's own rares anyway. What's actually honest: ask
-- the AI, which may happen to know (common on well-known rares, openly uncertain on
-- Forever-specific ones) - it's told explicitly to say so rather than invent a drop. Purely
-- additive to the instant local ping above, never a replacement.
local MIN_SECONDS_BETWEEN_COLLECTIBLE_ASKS = 120
local lastCollectibleAskAt = 0
local pendingCollectibleAskAt

local function askAboutCollectible(name)
    if pendingCollectibleAskAt then
        if ns.LastReplyAt and ns.LastReplyAt >= pendingCollectibleAskAt then pendingCollectibleAskAt = nil
        else return end
    end
    if GetTime() - lastCollectibleAskAt < MIN_SECONDS_BETWEEN_COLLECTIBLE_ASKS then return end
    local prompt = string.format(
        'A rare-classified mob called "%s" just appeared nearby. If you happen to actually know '
        .. "this specific mob drops a notable mount, pet, or toy, mention it in one short "
        .. "sentence. If you genuinely don't know - this could easily be custom content specific "
        .. "to this server - just say you're not sure rather than guessing.", name)
    lastCollectibleAskAt = GetTime()
    pendingCollectibleAskAt = lastCollectibleAskAt
    ns.EnqueueAutomaticAsk(prompt, function(ok) if not ok then pendingCollectibleAskAt = nil end end)
end

local function checkRareSpawns()
    if not ns.FeatureEnabled("companionChat") then return end
    local remembered = store()
    if not remembered then return end
    for _, unit in ipairs(visibleNameplateUnits()) do
        local okPlayer, isPlayer = pcall(UnitIsPlayer, unit)
        if not (okPlayer and isPlayer) then
            local okClass, classification = pcall(UnitClassification, unit)
            -- Using a secret classification as a table key throws exactly like a secret GUID does
            -- (same crash class as everywhere else in this sweep).
            if okClass and type(classification) == "string" and not (issecretvalue and issecretvalue(classification))
                and RARE_CLASSIFICATIONS[classification] == true then
                local okGuid, guid = pcall(UnitGUID, unit)
                -- UnitGUID can return a "secret" string during tainted moments - using it as a
                -- table key or passing it to strsplit both need to read its real content, which
                -- throws for a secret value.
                if okGuid and type(guid) == "string" and not (issecretvalue and issecretvalue(guid)) then
                    local last = remembered.rarePings[guid]
                    -- Shared with NearbyQuestNpc.lua's own rare-mob ping.
                    local recentlyMentionedElsewhere = type(ns.WasRecentlyMentioned) == "function"
                        and ns.WasRecentlyMentioned(guid)
                    -- time(), not GetTime(): remembered.rarePings is PERSISTED and this
                    -- cooldown is meant to survive a full relog, not just a /reload - GetTime()
                    -- resets to ~0 on a real relog, which can leave a previous session's stored
                    -- value reading as AHEAD of the new session's clock, silently blocking a
                    -- re-ping for the same rare spawn for hours.
                    if not recentlyMentionedElsewhere and (not last or (time() - last) >= RARE_PING_COOLDOWN) then
                        local okName, name = pcall(UnitName, unit)
                        if okName and type(name) == "string" then
                            remembered.rarePings[guid] = time()
                            if type(ns.MarkMentioned) == "function" then ns.MarkMentioned(guid) end
                            say("Sophie: Rare Spawn", "Ooh, " .. name .. " is nearby!")
                            askAboutCollectible(name)
                        end
                    end
                end
            end
        end
    end
end

local function checkLevel()
    if not ns.FeatureEnabled("companionChat") then return end
    local okLevel, level = pcall(UnitLevel, "player")
    if not okLevel or type(level) ~= "number" then return end
    if lastLevel and level > lastLevel then
        say("Sophie: Level Up", "Level " .. level .. " - nice work!")
    end
    lastLevel = level
end

local function checkAchievements()
    if not ns.FeatureEnabled("companionChat") then return end
    if type(GetTotalAchievementPoints) ~= "function" then return end
    local okPoints, points = pcall(GetTotalAchievementPoints)
    if not okPoints or type(points) ~= "number" then return end
    local remembered = store()
    if not remembered then return end
    local lastAchievementPoints = remembered.lastAchievementPoints
    if lastAchievementPoints and points > lastAchievementPoints then
        say("Sophie: Achievement", "You just earned an achievement!")
    end
    if not remembered.achievementBaseline then remembered.achievementBaseline = points end
    remembered.lastAchievementPoints = points
end

-- Flags a creature type (by the GUID's NPC-ID segment, not its display name - two different mobs
-- can share a name, but never an NPC ID) this character has never encountered before, persisted
-- forever rather than per-session. The very first ever scan (freshly empty seenCreatureIds) fills
-- the set silently instead of announcing - otherwise every mob already visible the moment this
-- ships would all ping as "new" in one burst. GUID layout confirmed via warcraft.wiki.gg's
-- UnitGUID page: Creature-0-serverID-instanceID-zoneUID-npcID-spawnUID, strsplit("-", guid) - NPC
-- ID is the 6th field.
--
-- Tries the AI for a genuine PERSONALITY reaction and only falls back to a random local line if
-- the AI is busy with its own pending ask or on cooldown - deliberately a SHORT 60s-between-asks
-- cooldown (not per-creature tracking) since a burst of several genuinely-new creatures at once
-- (walking into a new area) must not queue up several unanswered asks.
local MIN_SECONDS_BETWEEN_CREATURE_ASKS = 60
local lastCreatureAskAt = 0
local pendingCreatureAskAt

-- Asking the model to supply "a specific fact ...
-- if and only if CERTAIN" is unreliable: it can invent a fabricated crafting reagent/recipe for a
-- creature, even with an explicit
-- certainty-gate plus real chain-of-thought reasoning (`[[sophiethink:1]]`). The underlying
-- signal: qwen3:8b cannot be trusted to self-police a specific-fact claim from pure recall, no
-- matter how the prompt is worded. The fix addresses the root cause instead of re-wording again: this ask no
-- longer solicits ANY specific fact at all (no reagent/drop/recipe/faction/lore invitation of any
-- kind) - it is now purely a personality reaction to the sighting itself, nothing to fabricate.
-- Real, verified facts for the NPCs this project has actually researched now come from the
-- separate NpcLoreData.lua table (checkNewCreatures below uses it directly, no AI call, zero risk)
-- - this ask exists only for creatures NOT in that curated table, where "no specific fact offered,
-- ever" is the only honest option until that table grows.
local function askAboutCreature(name)
    if pendingCreatureAskAt then
        if ns.LastReplyAt and ns.LastReplyAt >= pendingCreatureAskAt then
            pendingCreatureAskAt = nil
        else
            return false -- still waiting on our own last ask; fall back to a local line instead
        end
    end
    if GetTime() - lastCreatureAskAt < MIN_SECONDS_BETWEEN_CREATURE_ASKS then return false end
    local prompt = string.format(
        'I just saw a creature called "%s" for the first time. Give me a genuine, upbeat or '
        .. 'curious one-sentence reaction to spotting it for the first time, for my speech '
        .. 'bubble. Do NOT mention any specific fact, drop, reagent, recipe, faction, or lore '
        .. 'detail about it, even if you think you might know one - just react to the sighting '
        .. 'itself, nothing more specific than that.', name)
    -- Treated as a success immediately (the caller skips the local fallback line) since enqueuing
    -- is effectively a reservation; if it later turns out to have failed to actually send,
    -- pendingCreatureAskAt is cleared so the next sighting can retry.
    lastCreatureAskAt = GetTime()
    pendingCreatureAskAt = lastCreatureAskAt
    ns.EnqueueAutomaticAsk(prompt, function(ok)
        if not ok then pendingCreatureAskAt = nil end
    end)
    return true
end

-- Picked randomly per sighting instead of rotating in order, so two new creatures in a row can't
-- make the pattern obvious either. Used as a fallback when askAboutCreature() above can't ask
-- right now (busy/cooldown), so she still reacts immediately instead of staying silent.
local NEW_CREATURE_LINES = {
    "Huh, never seen a %s before!",
    "Oh - a %s. New one for me.",
    "Wait, is that a %s? Never ran into one of those.",
    "A %s! First time seeing one of those.",
    "Huh. A %s. That's a new one.",
    "I don't think I've met a %s before now.",
    "Ooh, %s - never crossed paths with one of those.",
    "Well that's new - a %s I've never seen before.",
    "First %s I've ever laid eyes on.",
    "Huh, a %s. Noted - never seen that before.",
}

local function checkNewCreatures()
    if not ns.FeatureEnabled("companionChat") then return end
    local remembered = store()
    if not remembered then return end
    local firstRunEver = not remembered.haveSeenAnyCreature
    for _, unit in ipairs(visibleNameplateUnits()) do
        local okPlayer, isPlayer = pcall(UnitIsPlayer, unit)
        if not (okPlayer and isPlayer) then
            local okGuid, guid = pcall(UnitGUID, unit)
            if okGuid and type(guid) == "string" and not (issecretvalue and issecretvalue(guid)) then
                local unitType, _, _, _, _, npcId = strsplit("-", guid)
                if (unitType == "Creature" or unitType == "Vehicle") and npcId
                    and not remembered.seenCreatureIds[npcId] then
                    remembered.seenCreatureIds[npcId] = true
                    if not firstRunEver then
                        local okName, name = pcall(UnitName, unit)
                        if okName and type(name) == "string" then
                            remembered.newCreaturesThisSession = remembered.newCreaturesThisSession + 1
                            -- A curated, WebSearch-verified real fact (NpcLoreData.lua) beats any
                            -- AI call for this specific NPC - no invention possible, since the
                            -- text said here is exactly what was hand-verified, nothing more.
                            local curated = type(ns.NPC_LORE_FACTS) == "table" and ns.NPC_LORE_FACTS[name]
                            if curated and type(curated.fact) == "string" then
                                say("Sophie: New Creature", string.format("Huh, a %s! %s", name, curated.fact))
                            elseif not askAboutCreature(name) then
                                local line = NEW_CREATURE_LINES[math.random(#NEW_CREATURE_LINES)]
                                say("Sophie: New Creature", string.format(line, name))
                            end
                        end
                    end
                end
            end
        end
    end
    remembered.haveSeenAnyCreature = true
end

local function scan()
    pcall(checkRareSpawns)
    pcall(checkLevel)
    pcall(checkAchievements)
    pcall(checkNewCreatures)
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("companionReactions", scan, nil) end)

-- Exposed for SessionRecap.lua/SessionMood.lua/CompanionOpinion.lua. All three read from the
-- persisted store so a /reload mid-session no longer zeroes them.
ns.NewCreaturesThisSession = function() local s = store(); return s and s.newCreaturesThisSession or 0 end
ns.RareSpawnsThisSession = function()
    local s = store()
    if not s then return 0 end
    local count = 0
    for _ in pairs(s.rarePings) do count = count + 1 end
    return count
end
ns.AchievementPointsGainedThisSession = function()
    local s = store()
    if not s or not s.achievementBaseline or not s.lastAchievementPoints then return 0 end
    return s.lastAchievementPoints - s.achievementBaseline
end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local remembered = store()
        local seenCount = 0
        if remembered then for _ in pairs(remembered.seenCreatureIds) do seenCount = seenCount + 1 end end
        return string.format("Companion reactions: %s | creatures known: %d | fact ask pending: %s",
            tostring(ns.FeatureEnabled("companionChat")), seenCount, tostring(pendingCreatureAskAt ~= nil))
    end)
end

-- Same diagnostic-first pattern as every other automatic feature's debug command here - this
-- fires silently and automatically by design, so a no-op is otherwise indistinguishable from
-- "nothing new seen" vs "something's actually broken".
SlashCmdList.SOPHIECREATUREDEBUG = function()
    local remembered = store()
    local seenCount = 0
    if remembered then for _ in pairs(remembered.seenCreatureIds) do seenCount = seenCount + 1 end end
    print(string.format(
        "|cff66ccffSophie (creature debug):|r feature=%s creaturesKnown=%d",
        tostring(ns.FeatureEnabled("companionChat")), seenCount))
    print(string.format("  seconds since last fact ask: %.0f (cooldown is %ds)",
        GetTime() - lastCreatureAskAt, MIN_SECONDS_BETWEEN_CREATURE_ASKS))
    print(string.format("  own ask still unanswered?: %s", tostring(pendingCreatureAskAt ~= nil)))
end
