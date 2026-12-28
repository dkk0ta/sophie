local _, ns = ...

-- Ambient unprompted banter: every other AI-bridge feature here is purely reactive (fires because
-- something specific just happened - new zone, new quest, new creature). This is the first one
-- with NO specific trigger at all - just an occasional remark about the general moment, the way a
-- real companion riding along would comment on nothing in particular. Also explicitly invites the
-- AI to sometimes end its remark with a short question - the player can just answer with the
-- existing /sophie <anything> command, no new reply mechanism needed.
--
-- Folds in ns.SessionMoodDescriptor() as context so tone naturally reflects how the session's
-- gone.
--
-- "Smarter proactive check-ins": a flat timer only knows time has passed, not that anything's
-- actually TRUE. Also tracks two concrete conditions - standing in roughly the same spot a long
-- time (STUCK_THRESHOLD), and bags nearly full (BAGS_FULL) - and when one is actually true, fires
-- sooner (CONDITION_MIN_GAP, much shorter than the flat CHAT_INTERVAL) with the SPECIFIC noticed
-- fact folded into the prompt, instead of generic ambient filler. Each condition has its OWN
-- announce cooldown so a genuinely long stuck spell doesn't get mentioned every single poll. The
-- flat-timer path still exists underneath as a fallback for "nothing specific is true, but it's
-- been a while."
--
-- Long interval (15 min) + this file's own pending-ask tracking against ns.LastReplyAt directly -
-- a shorter re-fire interval than a shared timeout flag could let duplicate unanswered asks pile
-- up otherwise. Skipped entirely in combat (InCombatLockdown()) - an unprompted remark landing
-- mid-fight would be actively disruptive, not charming.

local POLL_SECONDS = 60
local CHAT_INTERVAL = 900 -- 15 minutes between ambient remarks when nothing specific is true
local STUCK_THRESHOLD = 300 -- 5 min roughly stationary counts as "stuck"
local STUCK_EPSILON = 0.01 -- normalized map-unit distance, same rough scale as DirectionArrow.lua's ARRIVE_DISTANCE
local CONDITION_MIN_GAP = 120 -- a real condition can fire this much sooner than the flat interval
local CONDITION_COOLDOWN = 1200 -- don't re-mention the SAME condition more often than this

local lastChatAt = 0
local pendingChatAskAt
local conditionLastAnnouncedAt = {} -- condition name -> time()
local lastPos -- { mapId, x, y, since } for stuck-detection

-- lastChatAt/conditionLastAnnouncedAt would reset to 0/nil on every reload as plain Lua locals,
-- always reading as past the interval on the very next poll tick - persisted instead, using
-- time() (real wall clock), NOT GetTime(). GetTime() only counts up from when the CURRENT client
-- process started, so a value saved by a previous (possibly long) session can read as AHEAD of a
-- new session's clock after a real relog, silently blocking ambient remarks/condition callouts
-- for hours.
-- pendingChatAskAt deliberately stays a SEPARATE GetTime()-based value (not reused from
-- lastChatAt) - it's compared against ns.LastReplyAt (AskQueue.lua), a non-persisted, same-
-- session-only, GetTime()-based signal; the two clocks have to match.
local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.companionChat = type(db.companionChat) == "table" and db.companionChat or {}
    return db.companionChat
end

local restoredChatState = false
local function restoreChatState()
    local saved = store()
    if not saved then return end
    if type(saved.lastChatAt) == "number" then lastChatAt = saved.lastChatAt end
    if type(saved.pendingChatAskAt) == "number" then pendingChatAskAt = saved.pendingChatAskAt end
    if type(saved.conditionLastAnnouncedAt) == "table" then
        for name, at in pairs(saved.conditionLastAnnouncedAt) do conditionLastAnnouncedAt[name] = at end
    end
end

local function checkStuck()
    if type(C_Map) ~= "table" or type(C_Map.GetBestMapForUnit) ~= "function"
        or type(C_Map.GetPlayerMapPosition) ~= "function" then return false end
    local okMap, mapId = pcall(C_Map.GetBestMapForUnit, "player")
    if not okMap or type(mapId) ~= "number" then lastPos = nil; return false end
    local okPos, pos = pcall(C_Map.GetPlayerMapPosition, mapId, "player")
    if not okPos or type(pos) ~= "table" or type(pos.x) ~= "number" then lastPos = nil; return false end
    if not lastPos or lastPos.mapId ~= mapId then
        lastPos = { mapId = mapId, x = pos.x, y = pos.y, since = GetTime() }
        return false
    end
    local dx, dy = pos.x - lastPos.x, pos.y - lastPos.y
    if (dx * dx + dy * dy) > (STUCK_EPSILON * STUCK_EPSILON) then
        lastPos = { mapId = mapId, x = pos.x, y = pos.y, since = GetTime() }
        return false
    end
    return (GetTime() - lastPos.since) >= STUCK_THRESHOLD
end

local function checkBagsFull()
    local getNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local getFreeSlots = (C_Container and C_Container.GetContainerNumFreeSlots) or GetContainerNumFreeSlots
    if type(getNumSlots) ~= "function" or type(getFreeSlots) ~= "function" then return false end
    local totalSlots, totalFree = 0, 0
    for bag = 0, 4 do
        local okSlots, slots = pcall(getNumSlots, bag)
        if okSlots and type(slots) == "number" and slots > 0 then
            totalSlots = totalSlots + slots
            local okFree, free = pcall(getFreeSlots, bag)
            if okFree and type(free) == "number" then totalFree = totalFree + free end
        end
    end
    -- "Rising bag-space warning" - lowered from ==0 (completely full) to <=2, so there's time to
    -- react instead of only finding out once it's too late to loot anything new.
    return totalSlots > 0 and totalFree <= 2
end

-- Returns a noticed-fact phrase if some real condition is true and hasn't been mentioned
-- recently, else nil. Checked in a fixed order - only one condition is ever folded into a single
-- remark at a time.
local function activeCondition()
    local okTaxi, onTaxi = pcall(UnitOnTaxi, "player")
    if okTaxi and onTaxi then return nil end -- nothing meaningful to notice mid-flight
    local now = time() -- matches conditionLastAnnouncedAt's persisted, time()-based clock
    if checkStuck() then
        local last = conditionLastAnnouncedAt["stuck"]
        if not last or (now - last) >= CONDITION_COOLDOWN then
            return "stuck", "I've noticed you've been standing in roughly the same spot for a while"
        end
    end
    if checkBagsFull() then
        local last = conditionLastAnnouncedAt["bagsFull"]
        if not last or (now - last) >= CONDITION_COOLDOWN then
            -- with just "your bags are nearly full" and no real
            -- item list, the model invented specific item names (e.g. "Enchanted Leathers and
            -- Thoriums") that weren't actually in the bags - this file has no bag-contents reader,
            -- so any named item here would be a pure guess. The explicit "don't name items"
            -- caveat below is folded directly into the noticed fact (not just the general system
            -- instruction further down, which clearly wasn't enough to stop this on its own).
            return "bagsFull", "your bags are nearly full (you don't have real bag-contents data, "
                .. "so mention this generally and never name specific items)"
        end
    end
    return nil
end

local function chat()
    if not restoredChatState then restoredChatState = true; restoreChatState() end
    if not ns.FeatureEnabled("companionChat") then return end
    if InCombatLockdown() then return end
    if pendingChatAskAt then
        if ns.LastReplyAt and ns.LastReplyAt >= pendingChatAskAt then
            pendingChatAskAt = nil
            local saved = store()
            if saved then saved.pendingChatAskAt = nil end
        else
            return -- still waiting on our own last remark; don't pile another on top of it
        end
    end
    local conditionName, conditionFact = activeCondition()
    local sinceLast = time() - lastChatAt
    if conditionName then
        if sinceLast < CONDITION_MIN_GAP then return end
    else
        if sinceLast < CHAT_INTERVAL then return end
    end
    local okZone, zone = pcall(GetZoneText)
    local okLevel, level = pcall(UnitLevel, "player")
    local mood = type(ns.SessionMoodDescriptor) == "function" and ns.SessionMoodDescriptor() or "an ordinary session"
    local noticedPart = conditionFact and (" Specifically, " .. conditionFact .. ".") or ""
    -- Class/pet-aware personalization (mention an active hunter-style pet by name if one exists,
    -- real data not a guess) and cross-session "remember when" callbacks (explicitly invited, not
    -- just available if asked via /sophiestory) - both just prompt additions, no new
    -- mechanism needed.
    local okPet, petName = pcall(UnitName, "pet")
    local petPart = (okPet and type(petName) == "string" and petName ~= "" and petName ~= UNKNOWN)
        and (" My pet, " .. petName .. ", is with me.") or ""
    -- Never frame this as "if something from this character's memory files genuinely connects" -
    -- qwenClient.js never attaches any memory/history, so that framing would invite a fabricated
    -- "remember when" callback dressed up as real recall. Offers the real structured facts this
    -- character actually has instead (ns.FactSummaryText(), PlayerFactIndex.lua).
    local facts = type(ns.FactSummaryText) == "function" and ns.FactSummaryText()
    local factsPart = facts and (" Real facts I've tracked about this character: " .. facts .. ".") or ""
    local prompt = string.format(
        "You're Sophie, my WoW companion riding along with me - make ONE short, in-character "
        .. "remark about the current moment, not a lore fact or a summary of anything. I'm level "
        .. "%s in \"%s\" right now, and it's been %s.%s%s%s Notice something only a companion "
        .. "actually there with me would - not a canned line. If one of the real facts above "
        .. "genuinely connects to right now, a brief real callback is great - but only use what's "
        .. "actually given, never invent detail you don't have. "
        .. "1-2 sentences for a small speech bubble. If it feels natural, end with a short casual "
        .. "question for me - but don't force one every time.",
        okLevel and tostring(level) or "?", (okZone and type(zone) == "string" and zone ~= "") and zone or "the field",
        mood, noticedPart, petPart, factsPart)
    lastChatAt = time()
    pendingChatAskAt = GetTime()
    if conditionName then conditionLastAnnouncedAt[conditionName] = lastChatAt end
    local saved = store()
    if saved then
        saved.lastChatAt = lastChatAt
        saved.pendingChatAskAt = pendingChatAskAt
        if conditionName then
            saved.conditionLastAnnouncedAt = type(saved.conditionLastAnnouncedAt) == "table" and saved.conditionLastAnnouncedAt or {}
            saved.conditionLastAnnouncedAt[conditionName] = lastChatAt
        end
    end
    ns.EnqueueAutomaticAsk(prompt, function(ok)
        if not ok then
            pendingChatAskAt = nil
            if saved then saved.pendingChatAskAt = nil end
        end
    end)
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("companionChat", chat, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local conditionName = activeCondition()
        return string.format("Companion chat: %s | since last remark: %.0fs | active condition: %s | pending: %s",
            tostring(ns.FeatureEnabled("companionChat")), time() - lastChatAt, tostring(conditionName),
            tostring(pendingChatAskAt ~= nil))
    end)
end

-- Fires silently and automatically by design, same diagnostic-first pattern as every other
-- automatic feature's debug command in this addon.
SlashCmdList.SOPHIECHATDEBUG = function()
    local conditionName = activeCondition()
    print(string.format(
        "|cff66ccffSophie (chat debug):|r feature=%s inCombat=%s activeCondition=%s",
        tostring(ns.FeatureEnabled("companionChat")), tostring(InCombatLockdown()),
        tostring(conditionName)))
    print(string.format("  seconds since last remark: %.0f (flat interval %ds, condition gap %ds)",
        time() - lastChatAt, CHAT_INTERVAL, CONDITION_MIN_GAP))
    print(string.format("  own ask still unanswered?: %s", tostring(pendingChatAskAt ~= nil)))
end
