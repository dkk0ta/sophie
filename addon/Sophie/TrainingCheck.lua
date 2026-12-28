local _, ns = ...

-- "What can I train right now" - said instead of shown, same companion-commentary framing as
-- everything else here. Confirmed API (warcraft.wiki.gg API:GetTrainerServiceInfo, Classic-era
-- signature): GetNumTrainerServices() and name, rank, category, expanded =
-- GetTrainerServiceInfo(index), where category is one of "used"/"unavailable"/"available"/
-- "header". Only "available" entries are things you could train right now but haven't.
--
-- Fires when the trainer window opens, via polling TrainerFrame:IsShown() rather than registering
-- TRAINER_SHOW - this project avoids any new event registration after a genuine
-- ADDON_ACTION_FORBIDDEN incident on a different event, so every feature sticks to the same safe
-- poll-only convention even where a dedicated event would likely be fine.

local POLL_SECONDS = 1

local wasShown = false

local function trainerFrameShown()
    local frame = _G.TrainerFrame or _G.ClassTrainerFrame
    return type(frame) == "table" and frame.IsShown and frame:IsShown() == true
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Trainer", message)
    else print("|cff66ccffSophie (trainer):|r " .. message) end
end

-- A trainer window full of obviously-trainable ranks (gold-bordered rows, "Train" button active)
-- can still report "nothing new to train" if the exact string match on category == "available" is
-- never true for a single row - either this client's category values differ from what the wiki
-- documents, or Forever's build returns something else at that position entirely. Rather than
-- guess a replacement exact string (which would just trade one wrong assumption for another), this
-- INVERTS the check: treat anything that ISN'T explicitly "used" or "header" as available-to-
-- train. "unavailable" (can't train yet - wrong level/missing prereq) is the only other documented
-- category, and excluding it by name rather than requiring "available" by name is the safer
-- direction to be wrong in - worst case is UNDER-filtering (showing something not really
-- trainable), not a silent "nothing to train" failure.
-- A further wrinkle found live: the inverted filter on the position documented as "category" (3rd
-- return) still let every row through, including ones literally suffixed "(unavailable)" in the
-- displayed text. That suffix comes from the "rank" variable (2nd return), which proves this
-- client's build puts the category word THERE, not in the 3rd position commonly assumed. Detect
-- whichever of the two middle fields is actually one of the known category words, instead of
-- trusting either fixed position.
local CATEGORY_WORDS = { available = true, unavailable = true, used = true, header = true }
local function classify(rank, category)
    if type(rank) == "string" and CATEGORY_WORDS[rank:lower()] then return rank:lower(), category end
    if type(category) == "string" and CATEGORY_WORDS[category:lower()] then return category:lower(), rank end
    return category, rank -- neither matched a known word - fall back to the documented assumption
end

local function availableTraining()
    if type(GetNumTrainerServices) ~= "function" or type(GetTrainerServiceInfo) ~= "function" then
        return nil, "GetNumTrainerServices/GetTrainerServiceInfo missing on this client"
    end
    local okCount, count = pcall(GetNumTrainerServices)
    if not okCount or type(count) ~= "number" then return nil, "couldn't read trainer service count" end
    if count == 0 then return nil, "no trainer services listed (window not open?)" end
    local available = {}
    for i = 1, count do
        local okInfo, name, rank, category = pcall(GetTrainerServiceInfo, i)
        if okInfo and type(name) == "string" and name ~= "" then
            local realCategory, realRank = classify(rank, category)
            if realCategory ~= "used" and realCategory ~= "header" and realCategory ~= "unavailable" then
                available[#available + 1] = (type(realRank) == "string" and realRank ~= "" and not CATEGORY_WORDS[realRank:lower()])
                    and (name .. " (" .. realRank .. ")") or name
            end
        end
    end
    return available
end

-- Diagnostic-only: dumps the raw (name, rank, category) triple for every row the trainer API
-- currently exposes, so a live mismatch like the one above can be root-caused from chat instead of
-- guessed at again.
local function dumpRawRows()
    if type(GetNumTrainerServices) ~= "function" or type(GetTrainerServiceInfo) ~= "function" then return nil end
    local okCount, count = pcall(GetNumTrainerServices)
    if not okCount or type(count) ~= "number" then return nil end
    local rows = {}
    for i = 1, count do
        local okInfo, name, rank, category = pcall(GetTrainerServiceInfo, i)
        rows[#rows + 1] = string.format("[%d] ok=%s name=%s rank=%s category=%s",
            i, tostring(okInfo), tostring(name), tostring(rank), tostring(category))
    end
    return rows
end

-- Looks up ns.TRAINER_LEVEL_REFERENCE (TrainerLevelReference.lua) for entries within the last
-- RECENT_LEVEL_WINDOW levels - "likely already available to train" rather than the character's
-- entire leveling history, since a fresh "what can I train" ask almost always means "what's new
-- for me lately", not a full-career dump. Returns nil if that data file isn't loaded, the class
-- has no entries, or nothing falls in the window.
local RECENT_LEVEL_WINDOW = 6

-- An Artisan-tier trainer with a real backlog of untrained recipes (dozens of genuinely
-- "available" rows) could get table.concat'd into ONE unbounded chat line/toast - flooding the
-- entire screen. Cap the spoken list; say the count plus a short sample instead of every single
-- entry every time.
local MAX_LISTED = 6
local function summarizeList(list)
    if #list <= MAX_LISTED then return table.concat(list, ", ") end
    local sample = {}
    for i = 1, MAX_LISTED do sample[i] = list[i] end
    return string.format("%s, and %d more", table.concat(sample, ", "), #list - MAX_LISTED)
end

local function offlineHint(classToken, level)
    local list = type(ns.TRAINER_LEVEL_REFERENCE) == "table" and ns.TRAINER_LEVEL_REFERENCE[classToken]
    if type(list) ~= "table" or type(level) ~= "number" then return nil end
    local matches = {}
    for _, entry in ipairs(list) do
        if type(entry.level) == "number" and entry.level <= level and entry.level >= (level - RECENT_LEVEL_WINDOW) then
            local rankPart = (type(entry.rank) == "number" and entry.rank > 1) and string.format(" (rank %d)", entry.rank) or ""
            matches[#matches + 1] = string.format("%s%s ~lvl %d", tostring(entry.spell), rankPart, entry.level)
        end
    end
    if #matches == 0 then return nil end
    return matches
end

-- Re-opening the same trainer repeatedly in one session (closing the window to scroll, tabbing
-- back in, etc) would otherwise re-announce the identical list every single time with no debounce
-- at all. Automatic trigger only - an explicit on-demand ask (ns.ReportTrainingOnDemand) always
-- answers immediately regardless of this.
local COOLDOWN_SECONDS = 300
local lastAutoReportAt

local function report(bypassCooldown)
    if not ns.FeatureEnabled("trainerCheck") then return end
    if not bypassCooldown and lastAutoReportAt and (GetTime() - lastAutoReportAt) < COOLDOWN_SECONDS then return end
    local available, reason = availableTraining()
    if not available then return end -- silent no-op, same as every other diagnostic-first feature
    lastAutoReportAt = GetTime()
    if #available == 0 then
        say("Nothing new to train right now - you're all caught up here.")
    elseif #available > MAX_LISTED then
        say(string.format("You can train %d things right now - %s. Open the trainer window to see the full list.",
            #available, summarizeList(available)))
    else
        say("You can train: " .. table.concat(available, ", ") .. ".")
    end
end

local function check()
    local shown = trainerFrameShown()
    if shown and not wasShown then
        -- The trainer service list is populated from a server response right as the window opens,
        -- so a brief delay avoids reading it empty.
        C_Timer.After(0.3, function() ns.SafeCall("trainerCheck", report, nil) end)
    end
    wasShown = shown
end

C_Timer.NewTicker(POLL_SECONDS, function() ns.SafeCall("trainerCheck", check, nil) end)

-- GetTrainerServiceInfo is a genuine client-side limitation, not something a webhook or alternate
-- data source works around - it only returns anything while the trainer window is physically
-- open, there is no way to query it remotely. Exposed here so NaturalLanguageCommand.lua can
-- intercept the question LOCALLY once ported (same as every other action in that file) and give
-- the honest answer instead of letting the AI improvise plausible-sounding but made-up advice.
function ns.ReportTrainingOnDemand()
    if not ns.FeatureEnabled("trainerCheck") then
        print("|cff66ccffSophie:|r trainer check is turned off (Esc > Options > AddOns > Sophie).")
        return
    end
    if not trainerFrameShown() then
        -- TrainerLevelReference.lua's static vanilla-baseline table, used ONLY here as a fallback
        -- guess when the live window isn't open - never treated as more trustworthy than a real
        -- trainer read, and always caveated as unconfirmed against Forever's own leveling pace
        -- (nothing here was tuned against it specifically).
        local okClass, _, classToken = pcall(UnitClass, "player")
        local okLevel, level = pcall(UnitLevel, "player")
        local hint = (okClass and okLevel) and offlineHint(classToken, level) or nil
        if hint then
            print("|cff66ccffSophie:|r can't read the live trainer without the window open, but based on "
                .. "vanilla-baseline data (not confirmed against Forever's own pacing) you'd typically have "
                .. "access to by now: " .. table.concat(hint, ", ") .. " - check at an actual trainer to be sure.")
        else
            print("|cff66ccffSophie:|r I can only read what's trainable while the trainer window is actually "
                .. "open - the game doesn't expose that data otherwise. Open one up and I'll tell you "
                .. "automatically, or ask again once it's open.")
        end
        return
    end
    local available = availableTraining()
    if not available then
        print("|cff66ccffSophie:|r the trainer window's open but I couldn't read anything from it just now - try again in a second.")
        return
    end
    if #available == 0 then
        print("|cff66ccffSophie:|r nothing new to train right now - you're all caught up here.")
    elseif #available > MAX_LISTED then
        print(string.format("|cff66ccffSophie:|r you can train %d things right now - %s. Open the trainer window to see the full list.",
            #available, summarizeList(available)))
    else
        print("|cff66ccffSophie:|r you can train: " .. table.concat(available, ", ") .. ".")
    end
end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Trainer check: %s | trainer window open: %s",
            tostring(ns.FeatureEnabled("trainerCheck")), tostring(trainerFrameShown()))
    end)
end

SlashCmdList.SOPHIETRAINDEBUG = function(msg)
    if msg == "test" then
        local available, reason = availableTraining()
        print(string.format("|cff66ccffSophie (train debug):|r forced check - available=%s reason=%s",
            available and table.concat(available, ", ") or "nil", tostring(reason)))
        if available then report(true) end
        return
    end
    if msg == "raw" then
        local rows = dumpRawRows()
        if not rows then print("|cff66ccffSophie (train debug):|r couldn't read any rows - is the trainer window open?"); return end
        print(string.format("|cff66ccffSophie (train debug):|r %d row(s):", #rows))
        for _, row in ipairs(rows) do print("  " .. row) end
        return
    end
    print(string.format("|cff66ccffSophie (train debug):|r feature=%s trainerOpen=%s (run '/sophiedebug train test' to fire, '/sophiedebug train raw' to see raw rows)",
        tostring(ns.FeatureEnabled("trainerCheck")), tostring(trainerFrameShown())))
end
