local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 29) - GENUINELY UNVERIFIED which
-- PvP progression APIs this server's client actually exposes (classic-era honor currency vs
-- retail-style rated arena/RBG). Tries the most likely classic-era honor API (GetHonorCurrency, a
-- real long-standing global) and the most likely rated-bracket API (GetPersonalRatedInfo, retail-
-- era) and uses whichever actually returns something real; if neither does, says so honestly
-- rather than guessing. Run /sophiedebug pvpstats to see what's actually available here.
--
-- Confirmed live (on the original build, carries over): (1) bare GetHonorCurrency doesn't exist
-- on this client (same missing-bare-global pattern as GetItemInfo etc elsewhere) - the obvious
-- namespaced replacement, C_CurrencyInfo.GetCurrencyInfo(1901) (Honor's known currency ID in
-- retail since Legion), genuinely returns nil here too (the call works, the ID just isn't Honor on
-- this server) - no further ID guessed past that one check. (2) Forever has NO arena or rated
-- battlegrounds at all, so GetPersonalRatedInfo working correctly was never going to matter -
-- every bracket stays empty forever here, not just "not yet." Net result: this feature currently
-- has no real data source on this server at all for honor/rated brackets specifically. Left in
-- place rather than deleted (the detection code is cheap and correct, just has nothing to find),
-- but the player-facing message says so plainly instead of implying "check back after more PvP."
--
-- The classic-era PvP RANK TITLE ladder (Private up through Grand Marshal/High Warlord) is a
-- genuinely different, older mechanic that doesn't work as a currency - UnitPVPName("player") is
-- the real, documented Classic-era API for this (returns the unit's name with their current rank
-- title prepended, if any) - unverified on Forever specifically until this actually runs live on
-- THIS build, hence included but not assumed working.

local BRACKET_NAMES = { "2v2", "3v3", "5v5", "Rated Battleground" }

local function honorCurrency()
    if type(GetHonorCurrency) ~= "function" then return nil end
    local ok, amount = pcall(GetHonorCurrency)
    return (ok and type(amount) == "number") and amount or nil
end

local function pvpRankTitle()
    if type(UnitPVPName) ~= "function" then return nil end
    local ok, name = pcall(UnitPVPName, "player")
    return (ok and type(name) == "string" and name ~= "") and name or nil
end

local function ratedBracketSummary()
    if type(GetPersonalRatedInfo) ~= "function" then return nil end
    local lines = {}
    for bracketIndex, bracketName in ipairs(BRACKET_NAMES) do
        local ok, rating, _, _, _, seasonPlayed, seasonWon = pcall(GetPersonalRatedInfo, bracketIndex)
        if ok and type(rating) == "number" and rating > 0 then
            lines[#lines + 1] = string.format("%s: %d rating (%d/%d this season)",
                bracketName, rating, seasonWon or 0, seasonPlayed or 0)
        end
    end
    return #lines > 0 and lines or nil
end

SLASH_SOPHIEPVPSTATS1 = "/sophiepvpstats"
SlashCmdList.SOPHIEPVPSTATS = function()
    if not ns.FeatureEnabled("pvpRatingAdvisor") then
        print("|cff66ccffSophie:|r PvP stats commentary is turned off (Esc > Options > AddOns > Sophie Qwen).")
        return
    end
    local honor = honorCurrency()
    local brackets = ratedBracketSummary()
    local rankTitle = pvpRankTitle()
    if not honor and not brackets and not rankTitle then
        print("|cff66ccffSophie:|r no PvP progression data to read here - Forever has no rated "
            .. "arena/battlegrounds, and I don't have a working way to read your honor total "
            .. "on this client either (confirmed, not just missing data). Haven't confirmed "
            .. "whether a PvP rank title is readable yet either - run /sophiedebug pvpstats to check.")
        return
    end
    local parts = {}
    if honor then parts[#parts + 1] = string.format("honor currency: %d", honor) end
    if brackets then parts[#parts + 1] = table.concat(brackets, "; ") end
    if rankTitle then parts[#parts + 1] = string.format("PvP rank title: %s", rankTitle) end
    local prompt = string.format(
        "Here's my real PvP progress: %s. Give me a genuine read on how this looks - not just "
        .. "repeating the numbers back, an actual honest take. 2-3 short sentences for my speech "
        .. "bubble.", table.concat(parts, " | "))
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

SlashCmdList.SOPHIEPVPSTATSDEBUG = function()
    print(string.format(
        "|cff66ccffSophie (PvP stats debug):|r feature=%s GetHonorCurrency=%s GetPersonalRatedInfo=%s UnitPVPName=%s",
        tostring(ns.FeatureEnabled("pvpRatingAdvisor")), tostring(type(GetHonorCurrency) == "function"),
        tostring(type(GetPersonalRatedInfo) == "function"), tostring(type(UnitPVPName) == "function")))
    print("  honor currency: " .. tostring(honorCurrency()))
    local brackets = ratedBracketSummary()
    print("  rated brackets: " .. (brackets and table.concat(brackets, "; ") or "none found"))
    print("  PvP rank title (UnitPVPName): " .. tostring(pvpRankTitle()))
    if type(C_CurrencyInfo) == "table" and type(C_CurrencyInfo.GetCurrencyInfo) == "function" then
        local okCur, info = pcall(C_CurrencyInfo.GetCurrencyInfo, 1901)
        print("  C_CurrencyInfo.GetCurrencyInfo(1901): ok=" .. tostring(okCur) .. " "
            .. (okCur and type(info) == "table" and ("name=" .. tostring(info.name) .. " quantity=" .. tostring(info.quantity))
                or tostring(info)))
    else
        print("  C_CurrencyInfo.GetCurrencyInfo not available on this client either")
    end
end
