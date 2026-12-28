local _, ns = ...

-- The bare global `GetItemInfo` doesn't exist at all on this client - only the namespaced
-- `C_Item.GetItemInfo` does. Calling the bare global throws a Lua error (pcall's first return is
-- false, not a real "ok but nil" result), which a naive caller can silently swallow as "info not
-- available yet" rather than "that function isn't callable." ns.GetItemInfo is the one shared fix
-- point - every feature file that needs item info calls this instead of the bare global, which
-- doesn't exist on this server build at all.
ns.GetItemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
-- Same missing-global pattern applies to GetItemInfoInstant on this client - its bare global
-- form is also nil here.
ns.GetItemInfoInstant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant

local pending = {}
local listenerFrame

local function ensureListener()
    if listenerFrame then return end
    listenerFrame = CreateFrame("Frame")
    listenerFrame:RegisterEvent("GET_ITEM_INFO_RECEIVED")
    listenerFrame:SetScript("OnEvent", function(_, _, itemId)
        local callbacks = pending[itemId]
        if not callbacks then return end
        pending[itemId] = nil
        for _, cb in ipairs(callbacks) do pcall(cb) end
    end)
end

-- Calls onReady() once every itemId in the list either has real cached GetItemInfo data or
-- timeoutSeconds (default 3) has elapsed, whichever comes first - so one permanently-unresolvable
-- id (e.g. the player mid-combat-lockdown, or a genuinely bad id) can't hang the caller forever.
-- Safe to call with already-cached items too - those just call back on the next frame.
function ns.AwaitItemInfo(itemIds, onReady, timeoutSeconds)
    ensureListener()
    local awaiting, done = 0, false
    local function finish()
        if done then return end
        done = true
        pcall(onReady)
    end
    for _, itemId in ipairs(itemIds) do
        local okInfo, name = pcall(ns.GetItemInfo, itemId)
        if not (okInfo and type(name) == "string") then
            awaiting = awaiting + 1
            pending[itemId] = pending[itemId] or {}
            table.insert(pending[itemId], function()
                awaiting = awaiting - 1
                if awaiting <= 0 then finish() end
            end)
        end
    end
    if awaiting == 0 then finish() else C_Timer.After(timeoutSeconds or 3, finish) end
end
