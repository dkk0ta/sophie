local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 29) - builds on
-- EnemyNemesis.lua's EXISTING real rivalry tracking (ns.NemesisContacts, not a new detection
-- system) to write a dramatic "wanted poster" bounty text for a real remembered rival. Pure
-- creative writing grounded in real tracked history (name, faction, class, times seen) - the
-- opposite failure mode of pure invention, same honest spirit as every other feature here that
-- draws on real session data.

local function wantedPoster(input)
    if not ns.FeatureEnabled("enemyNemesis") then return end
    if type(ns.NemesisContacts) ~= "function" then
        print("|cff66ccffSophie:|r nemesis tracking isn't available.")
        return
    end
    local contacts = ns.NemesisContacts()
    local query = (input or ""):match("^%s*(.-)%s*$"):lower()
    local target
    if query ~= "" then
        for _, info in pairs(contacts) do
            if type(info.name) == "string" and info.name:lower():find(query, 1, true) then
                target = info
                break
            end
        end
    else
        -- No name given - pick whoever's been seen the most, the most "significant" rival.
        for _, info in pairs(contacts) do
            if not target or (info.timesSeen or 0) > (target.timesSeen or 0) then target = info end
        end
    end
    if not target then
        print("|cff66ccffSophie:|r no remembered rival"
            .. (query ~= "" and (" matching \"" .. query .. "\"") or "") .. " yet - /sophienemesis to see who's tracked.")
        return
    end
    local descriptor = target.class and (tostring(target.faction) .. " " .. tostring(target.class)) or tostring(target.faction)
    -- only checked for "death" (the proximity GUESS
    -- kind) - EnemyNemesis.lua's ConfirmNemesisKill can also set lastKind to "death-confirmed"
    -- (a REAL C_DamageMeter-confirmed kill, not a guess), which this fell through to the generic
    -- "fought near you" for, understating an actual confirmed kill as a mere nearby encounter -
    -- directly against this file's own stated goal of "keep the real facts accurate."
    local framing
    if target.lastKind == "death-confirmed" then
        framing = "confirmed to have killed you"
    elseif target.lastKind == "death" then
        framing = "possibly involved in your death"
    else
        framing = "fought near you"
    end
    local prompt = string.format(
        'Write a short, dramatic "WANTED" bounty-poster-style blurb for my real WoW rival: %s, '
        .. 'a %s, who I\'ve crossed paths with %d time(s) (%s). Have fun with the tone - a '
        .. "western bounty poster or a pulpy wanted-dead-or-alive style works great - but keep "
        .. "the real facts (name, faction, class) accurate, just dramatize the framing. 2-4 "
        .. "short lines for my speech bubble.",
        target.name, descriptor, target.timesSeen or 1, framing)
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

SLASH_SOPHIEWANTED1 = "/sophiewanted"
SlashCmdList.SOPHIEWANTED = function(input) pcall(wantedPoster, input) end
