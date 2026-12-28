local _, ns = ...

-- Pure local computation from counters already exposed by other features for session-recap-style
-- reporting (ns.RareSpawnsThisSession, ns.NewCreaturesThisSession,
-- ns.AchievementPointsGainedThisSession, ns.DeathsThisSession) - no new AI calls, no new polling of
-- game state beyond what already exists elsewhere.
--
-- Exposed as ns.SessionMoodDescriptor() for other AI-bridge features (a future CompanionChat.lua,
-- etc.) to fold into their prompts as context, so the AI's tone can naturally reflect how the
-- session's actually gone without a dedicated AI call just to figure that out. Deliberately coarse
-- (4 buckets, not a precise score) - "a good session" vs "a rough one" is the distinction that
-- matters for tone, not exact point totals.

local function getCount(fnName)
    local fn = ns[fnName]
    if type(fn) ~= "function" then return 0 end
    local ok, value = pcall(fn)
    return (ok and type(value) == "number") and value or 0
end

local function moodBuckets()
    local positive = getCount("RareSpawnsThisSession") + getCount("NewCreaturesThisSession")
        + math.max(0, getCount("AchievementPointsGainedThisSession"))
    local negative = getCount("DeathsThisSession")
    return positive, negative
end

function ns.SessionMoodDescriptor()
    local positive, negative = moodBuckets()
    if positive == 0 and negative == 0 then return "a pretty uneventful session so far" end
    if negative == 0 or positive > negative * 2 then return "a good session so far - lots to be happy about" end
    if positive == 0 or negative > positive * 2 then return "a rough session so far - a few deaths, careful out there" end
    return "a mixed session so far - some good, some rough"
end

-- "Prosody tied to mood" - a future AI Voice pipeline would run as a separate Node process with no
-- access to Lua functions, only to whatever's written into SophieDB's SavedVariables file on
-- disk. Writes a plain category string there every poll so that process could read it the same
-- way it reads other settings (a simple regex scan) and adjust generation parameters accordingly -
-- same 4 coarse buckets as the descriptor above, not a new scoring scheme.
local function moodCategory()
    local positive, negative = moodBuckets()
    if positive == 0 and negative == 0 then return "neutral" end
    if negative == 0 or positive > negative * 2 then return "good" end
    if positive == 0 or negative > positive * 2 then return "rough" end
    return "mixed"
end

-- The tracked mood category reflects this character's own session, not an account-wide value
-- shared across alts.
local function writeMoodCategory()
    local db = ns.CharacterStore()
    if type(db) ~= "table" then return end
    db.sessionMoodCategory = moodCategory()
end

C_Timer.NewTicker(30, function() ns.SafeCall("sessionMood", writeMoodCategory, nil) end)
C_Timer.After(2, function() ns.SafeCall("sessionMood", writeMoodCategory, nil) end)

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Session mood: %s", ns.SessionMoodDescriptor())
    end)
end

-- /sophiemood: lets the user check the computed descriptor directly without needing a trigger
-- to fire, and shows the raw counters it's built from so a weird-seeming mood call is explainable.
SLASH_SOPHIEMOOD1 = "/sophiemood"
SlashCmdList.SOPHIEMOOD = function()
    print(string.format("|cff66ccffSophie (mood):|r %s", ns.SessionMoodDescriptor()))
    print(string.format("  rares: %d | new creatures: %d | achievement points: %d | deaths: %d",
        getCount("RareSpawnsThisSession"), getCount("NewCreaturesThisSession"),
        getCount("AchievementPointsGainedThisSession"), getCount("DeathsThisSession")))
end
