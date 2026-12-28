local _, ns = ...

-- Unlike every passive nudge that reacts to generic conditions, this tracks a goal the PLAYER
-- THEMSELVES stated for this specific session and checks in against THAT. Set via plain
-- /sophie natural language ("my goal for today is to hit level 40", "today i want to finish
-- Darkshore") - no new dedicated command. Asked once, automatically, near the start of a fresh
-- session if nothing's been set yet; never re-nags if the player just doesn't answer - same "ask
-- once, respect silence" discipline as every other automatic asker here.

local ASK_DELAY = 120 -- wait a bit after login before the one-time "what's your goal" prompt
local CHECKIN_INTERVAL = 2400 -- 40 min between check-ins against a real stated goal

local askedForGoalThisSession = false
local pendingAskAt
local lastCheckinAt = 0

local function store()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return nil end
    db.sessionGoal = type(db.sessionGoal) == "table" and db.sessionGoal or {}
    return db.sessionGoal
end

-- askedForGoalThisSession/pendingAskAt are persisted - a /reload mid-wait should correctly look
-- like "already asked, still waiting" instead of "never asked" (which would otherwise re-fire a
-- duplicate ask every reload). "Once per session" means once across a login, reloads included.
local restoredAskedState = false
local function restoreAskedState()
    local goal = store()
    if not goal then return end
    if goal.askedForGoalThisSession then askedForGoalThisSession = true end
    if type(goal.pendingAskAt) == "number" then pendingAskAt = goal.pendingAskAt end
end

-- Called from NaturalLanguageCommand.lua's passthrough ("my goal is...", etc).
function ns.SetSessionGoal(input)
    local text = (type(input) == "string" and input or ""):match("^%s*(.-)%s*$")
    if text == "" then
        print("|cff66ccffSophie:|r tell me what you're going for, e.g. \"/sophie my goal is to reach level 40\".")
        return
    end
    local goal = store()
    if not goal then return end
    goal.text, goal.setAt = text, time()
    lastCheckinAt = GetTime() -- don't immediately check in on a goal that was JUST set
    print(string.format("|cff66ccffSophie:|r got it - \"%s\". I'll check in on that as we go.", text))
end

local function askForGoal()
    local prompt = "Ask me, in character as my companion, what I'm going for this play session - "
        .. "a level, a zone, gold, a specific quest, whatever. ONE short casual question, not a "
        .. "list of options to pick from."
    pendingAskAt = GetTime()
    local goal = store()
    if goal then goal.pendingAskAt = pendingAskAt end
    ns.EnqueueAutomaticAsk(prompt, function(ok)
        if not ok then
            pendingAskAt = nil
            if goal then goal.pendingAskAt = nil end
        end
    end)
end

local function checkIn()
    if not restoredAskedState then restoredAskedState = true; restoreAskedState() end
    if not ns.FeatureEnabled("sessionGoal") then return end
    local goal = store()
    if not goal then return end
    if pendingAskAt then
        if ns.LastReplyAt and ns.LastReplyAt >= pendingAskAt then
            pendingAskAt = nil
            goal.pendingAskAt = nil
        else return end
    end
    if not goal.text then
        if not askedForGoalThisSession and GetTime() >= ASK_DELAY then
            askedForGoalThisSession = true
            goal.askedForGoalThisSession = true
            askForGoal()
        end
        return
    end
    if GetTime() - lastCheckinAt < CHECKIN_INTERVAL then return end
    lastCheckinAt = GetTime()
    local okLevel, level = pcall(UnitLevel, "player")
    local okZone, zone = pcall(GetZoneText)
    local prompt = string.format(
        'My stated goal for this session is: "%s". Right now I\'m level %s in "%s". Give me a '
        .. "brief, honest check-in on whether I'm making real progress toward that - 1-2 short "
        .. "sentences for my speech bubble, not a lecture.",
        goal.text, okLevel and tostring(level) or "?",
        (okZone and type(zone) == "string" and zone ~= "") and zone or "the field")
    pendingAskAt = GetTime()
    ns.EnqueueAutomaticAsk(prompt, function(ok) if not ok then pendingAskAt = nil end end)
end

C_Timer.NewTicker(60, function() ns.SafeCall("sessionGoal", checkIn, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        local goal = store()
        return string.format("Session goal: %s | goal set: %s | last check-in: %s",
            tostring(ns.FeatureEnabled("sessionGoal")), tostring(goal and goal.text or "none"),
            lastCheckinAt > 0 and string.format("%.0fs ago", GetTime() - lastCheckinAt) or "never")
    end)
end

-- Reachable via /sophiedebug goal (see DebugDispatcher.lua).
SlashCmdList.SOPHIEGOALDEBUG = function()
    local goal = store()
    print(string.format("|cff66ccffSophie (goal debug):|r feature=%s goal=%s askedThisSession=%s",
        tostring(ns.FeatureEnabled("sessionGoal")), tostring(goal and goal.text), tostring(askedForGoalThisSession)))
end
