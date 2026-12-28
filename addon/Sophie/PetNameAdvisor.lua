local _, ns = ...

-- AI-suggested, AI-applied pet rename. Scoped to BATTLE/companion pets (C_PetJournal)
-- specifically, not the active hunter combat pet - C_PetJournal.SetCustomName is a well-documented,
-- confirmed-real modern API (added with Pet Battles); a dedicated rename call for a hunter's
-- permanent combat pet was NOT confirmed to exist on this server and isn't attempted here rather
-- than guessing. Mounts are not covered at all - WoW does not support custom mount names, full
-- stop, not a missing feature here.
--
-- Cosmetic only, trivially reversible (rename again, or back, anytime) - the lowest-stakes real
-- action in this whole "AI writes real content" family.

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Pet Name", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

-- Parses [[SOPHIE_PETNAME name="X"]] out of a reply. Exposed on ns for UI.lua's reply pipeline.
function ns.ExtractPetNameMarker(text)
    if type(text) ~= "string" then return text, nil end
    local name = text:match('%[%[SOPHIE_PETNAME name="([^"]*)"%]%]')
    if not name then return text, nil end
    local clean = text:gsub('%[%[SOPHIE_PETNAME.-%]%]', ''):gsub('^%s+', ''):gsub('%s+$', '')
    return clean, name
end

function ns.ApplySophiePetName(name)
    if type(name) ~= "string" or name == "" then return end
    if type(C_PetJournal) ~= "table" or type(C_PetJournal.GetSummonedPetGUID) ~= "function"
        or type(C_PetJournal.SetCustomName) ~= "function" then
        say("Can't rename pets on this client - the pet journal API isn't available.")
        return
    end
    local okGuid, guid = pcall(C_PetJournal.GetSummonedPetGUID)
    if not okGuid or type(guid) ~= "string" or guid == "" then
        say("No battle pet is currently summoned to rename.")
        return
    end
    local shortName = name:sub(1, 20) -- real WoW pet-name limit
    local ok = pcall(C_PetJournal.SetCustomName, guid, shortName)
    if ok then
        say(string.format("Renamed your pet to \"%s\".", shortName))
    else
        say("Couldn't rename the pet - not sure why.")
    end
end

local function requestPetName()
    if not ns.FeatureEnabled("keybindAdvisor") then return end
    if type(C_PetJournal) ~= "table" or type(C_PetJournal.GetSummonedPetGUID) ~= "function" then
        print("|cff66ccffSophie:|r can't read the pet journal on this client.")
        return
    end
    local okGuid, guid = pcall(C_PetJournal.GetSummonedPetGUID)
    if not okGuid or type(guid) ~= "string" or guid == "" then
        print("|cff66ccffSophie:|r summon a battle pet first.")
        return
    end
    local okInfo, _, customName, _, _, _, _, speciesName = pcall(C_PetJournal.GetPetInfoByPetID, guid)
    local okClass, _, classToken = pcall(UnitClass, "player")
    local prompt = string.format(
        'Suggest a fitting, characterful name for my battle pet - a %s%s. I\'m a %s. Reply with '
        .. 'ONLY this marker, nothing else: [[SOPHIE_PETNAME name="X"]] where X is 20 characters '
        .. 'or fewer.', (okInfo and type(speciesName) == "string" and speciesName ~= "") and speciesName or "pet",
        (okInfo and type(customName) == "string" and customName ~= "") and (", currently named " .. customName) or "",
        okClass and tostring(classToken) or "adventurer")
    local ok, reason = ns.Ask(prompt)
    if not ok then
        print("|cff66ccffSophie:|r couldn't ask - " .. tostring(reason))
    end
end

SLASH_SOPHIEPETNAME1 = "/sophiepetname"
SlashCmdList.SOPHIEPETNAME = function() pcall(requestPetName) end
