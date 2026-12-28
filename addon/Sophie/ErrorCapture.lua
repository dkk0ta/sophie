local _, ns = ...

-- Self-healing Tier 0: catches and contains a feature that throws instead of surfacing a raw Lua
-- error popup or silently going dead, and auto-disables a feature that keeps throwing (via the
-- same toggle the options panel uses).

local MAX_LOG_ENTRIES = 100
local DISABLE_AFTER = 3     -- consecutive failures (within the window below) before auto-disable
local FAILURE_WINDOW = 300  -- seconds - failures older than this don't count toward the streak

local function store()
    local db = _G.SophieDB
    if type(db) ~= "table" then return nil end
    db.errorLog = type(db.errorLog) == "table" and db.errorLog or {}
    db.errorStreaks = type(db.errorStreaks) == "table" and db.errorStreaks or {}
    return db
end

local function buildLabel()
    local ok, build, _, _, toc = pcall(GetBuildInfo)
    if not ok or type(build) ~= "string" then return "unknown build" end
    return toc and (build .. " (interface " .. tostring(toc) .. ")") or build
end

local function logError(key, err)
    local db = store()
    if not db then return end
    table.insert(db.errorLog, {
        key = key,
        err = tostring(err),
        time = date("%Y-%m-%d %H:%M:%S"),
        build = buildLabel(),
    })
    while #db.errorLog > MAX_LOG_ENTRIES do table.remove(db.errorLog, 1) end
end

local function recordFailure(key)
    local db = store()
    if not db then return false end
    local now = time()
    local streak = db.errorStreaks[key]
    if type(streak) ~= "table" or (now - (streak.last or 0)) > FAILURE_WINDOW then
        streak = { count = 0 }
        db.errorStreaks[key] = streak
    end
    streak.count = streak.count + 1
    streak.last = now
    return streak.count >= DISABLE_AFTER
end

local function clearStreak(key)
    local db = store()
    if db then db.errorStreaks[key] = nil end
end

local featureKeys
local function isRealToggle(key)
    if not featureKeys then
        featureKeys = {}
        if type(ns.FEATURES) == "table" then
            for _, f in ipairs(ns.FEATURES) do featureKeys[f.key] = true end
        end
    end
    return featureKeys[key] == true
end

local featureLabels
local function featureLabel(key)
    if not featureLabels then
        featureLabels = {}
        if type(ns.FEATURES) == "table" then
            for _, f in ipairs(ns.FEATURES) do featureLabels[f.key] = f.label end
        end
    end
    return featureLabels[key] or key
end

local function autoDisabledSet()
    local db = _G.SophieDB
    if type(db) ~= "table" then return nil end
    db.autoDisabledFeatures = type(db.autoDisabledFeatures) == "table" and db.autoDisabledFeatures or {}
    return db.autoDisabledFeatures
end

-- ns.SafeCall("featureKey", someFunction, fallbackReturnValue, ...). `fallback` is returned if
-- someFunction throws; on success every real return value passes through unchanged and any prior
-- failure streak resets. Auto-disabling only happens for a key that's an actual ns.FEATURES entry.
function ns.SafeCall(key, fn, fallback, ...)
    local ok, a, b = pcall(fn, ...)
    if ok then
        clearStreak(key)
        return a, b
    end

    logError(key, a)
    if recordFailure(key) and isRealToggle(key) then
        clearStreak(key)
        if ns.FeatureEnabled(key) then
            ns.SetFeatureEnabled(key, false)
            local disabled = autoDisabledSet()
            if disabled then disabled[key] = true end
            if type(ns.ShowToast) == "function" then
                ns.ShowToast("Sophie: Self-Check",
                    string.format('"%s" kept breaking so I turned it off - check /sophiedebug errors or Esc > Options > AddOns > Sophie (Qwen) to turn it back on.',
                        featureLabel(key)))
            end
        end
    end
    return fallback
end

function ns.ReenableAutoDisabledFeatures()
    local disabled = autoDisabledSet()
    if not disabled or not next(disabled) then
        print("|cff66ccffSophie:|r nothing is currently turned off by self-healing.")
        return
    end
    local names = {}
    for key in pairs(disabled) do
        ns.SetFeatureEnabled(key, true)
        names[#names + 1] = featureLabel(key)
    end
    for key in pairs(disabled) do disabled[key] = nil end
    print(string.format(
        '|cff66ccffSophie:|r turned these back on: "%s". If one\'s genuinely still broken, I\'ll say its name specifically when it turns itself off again, same as this time.',
        table.concat(names, '", "')))
end

SLASH_SOPHIEERRORSDEBUG1 = "/sophiedebugerrors"
SlashCmdList.SOPHIEERRORSDEBUG = function(msg)
    if msg == "reenable" then ns.ReenableAutoDisabledFeatures(); return end
    local db = store()
    if not db or #db.errorLog == 0 then
        print("|cff66ccffSophie (errors debug):|r no caught errors logged this SavedVariables file.")
        return
    end
    print(string.format("|cff66ccffSophie (errors debug):|r last %d caught error(s), current build %s:",
        math.min(#db.errorLog, 10), buildLabel()))
    for i = math.max(1, #db.errorLog - 9), #db.errorLog do
        local e = db.errorLog[i]
        print(string.format("  [%s] %s (%s): %s", e.time, e.key, e.build, e.err))
    end
    for key, streak in pairs(db.errorStreaks) do
        print(string.format('  streak: "%s" has failed %d time(s) since %s, not yet disabled',
            featureLabel(key), streak.count, date("%Y-%m-%d %H:%M:%S", streak.last)))
    end
    local disabled = autoDisabledSet()
    if disabled and next(disabled) then
        local names = {}
        for key in pairs(disabled) do names[#names + 1] = featureLabel(key) end
        print(string.format("  currently self-disabled: %s (run '/sophiedebugerrors reenable' to turn them back on)",
            table.concat(names, ", ")))
    end
end
