local _, ns = ...

-- Holiday/seasonal event lore commentary. UNVERIFIED on this server: uses C_Calendar.OpenCalendar
-- + GetNumDayEvents/GetDayEvent (the common technique several holiday-tracking addons use),
-- checking today's calendar events for one flagged calendarType == "HOLIDAY". Degrades to doing
-- nothing at all if this client's calendar API doesn't behave as expected - run
-- /sophiedebug holiday to check before trusting this live.

local POLL_SECONDS = 1800 -- holidays don't change minute to minute, no need to poll often
local ANNOUNCE_COOLDOWN = 86400 -- once per holiday per day is plenty

-- lastAnnouncedHoliday/lastAnnouncedAt are persisted - since ANNOUNCE_COOLDOWN is a full day, a
-- plain in-memory local would reset the cooldown to "never announced" on every /reload and re-fire
-- the same holiday announcement again the same day. This is a plain date-based cooldown, not a
-- "this session" counter, so it intentionally survives a genuine fresh login too (no
-- IsReloadingUi() gate needed or wanted - the whole point is "once per day per holiday", across
-- any number of logins/reloads that day).
--
-- Uses time() (real wall clock), not GetTime() - this is exactly the case GetTime() breaks
-- worst: it only counts up from when the CURRENT client process started, so after a real relog a
-- previous day-long session's stored value would read as AHEAD of the new session's clock,
-- silently blocking the announcement for up to a full extra day, defeating this file's own
-- stated intent (survive ANY login that day).
local function store()
    local db = _G.SophieDB
    if type(db) ~= "table" then return nil end
    db.holidayLore = type(db.holidayLore) == "table" and db.holidayLore or {}
    return db.holidayLore
end

-- Not read at file-load time (SophieDB may not be populated from SavedVariables yet this
-- early) - lazily pulled from store() on first real use below.
local lastAnnouncedHoliday
local lastAnnouncedAt = 0
local loadedFromStore = false

local function loadPersistedOnce()
    if loadedFromStore then return end
    local s = store()
    if not s then return end
    loadedFromStore = true
    lastAnnouncedHoliday = s.lastAnnouncedHoliday
    lastAnnouncedAt = type(s.lastAnnouncedAt) == "number" and s.lastAnnouncedAt or 0
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Holiday", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function todaysHoliday()
    if type(C_Calendar) ~= "table" or type(C_Calendar.OpenCalendar) ~= "function"
        or type(C_Calendar.GetNumDayEvents) ~= "function" or type(C_Calendar.GetDayEvent) ~= "function" then
        return nil
    end
    local okOpen = pcall(C_Calendar.OpenCalendar, {})
    if not okOpen then return nil end
    local okCount, count = pcall(C_Calendar.GetNumDayEvents, 0, 0)
    if not okCount or type(count) ~= "number" then return nil end
    for index = 1, count do
        local okEvent, event = pcall(C_Calendar.GetDayEvent, 0, 0, index)
        if okEvent and type(event) == "table" and event.calendarType == "HOLIDAY" and type(event.title) == "string" then
            return event.title
        end
    end
    return nil
end

local function checkHoliday()
    if not ns.FeatureEnabled("companionChat") then return end
    loadPersistedOnce()
    if time() - lastAnnouncedAt < ANNOUNCE_COOLDOWN then return end
    local holiday = todaysHoliday()
    if not holiday or holiday == lastAnnouncedHoliday then return end
    -- "Share one genuine bit of lore... but only if confident" is a wording-only pattern that
    -- has proven unreliable project-wide (see ZoneFactDropper.lua's/QuestLoreCommentary.lua's
    -- matching fixes). No real local data exists for holiday lore, so there's nothing to ground
    -- this on - the lore invitation is removed entirely, same root-cause-removal fix as
    -- elsewhere. The holiday's real name (from the real Blizzard calendar API) is still the one
    -- fact handed over, since that part is never guessed.
    local prompt = string.format(
        'It\'s currently "%s" in the game world. Give a brief, warm or festive reaction to this '
        .. 'event for my speech bubble - do NOT state any specific lore fact, history, or detail '
        .. 'about it (even one you think you recognize), just react to it being this event right '
        .. 'now. 1-2 sentences.', holiday)
    lastAnnouncedHoliday, lastAnnouncedAt = holiday, time()
    local s = store()
    if s then s.lastAnnouncedHoliday, s.lastAnnouncedAt = lastAnnouncedHoliday, lastAnnouncedAt end
    ns.EnqueueAutomaticAsk(prompt)
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("holidayLore", checkHoliday, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Holiday lore: %s | last announced: %s",
            tostring(ns.FeatureEnabled("companionChat")), tostring(lastAnnouncedHoliday))
    end)
end

-- Confirms whether the calendar API actually works this way on this server before the feature is
-- trusted - same diagnostic-first pattern as other genuinely-unverified APIs in this addon.
SlashCmdList.SOPHIEHOLIDAYDEBUG = function()
    print(string.format("|cff66ccffSophie (holiday debug):|r C_Calendar present=%s",
        tostring(type(C_Calendar) == "table")))
    print("  detected holiday today: " .. tostring(todaysHoliday()))
end
