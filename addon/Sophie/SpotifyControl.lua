local _, ns = ...

-- A fun, low-stakes flavor feature: "what's playing," play/pause, skip, previous - for the
-- desktop Spotify app. WoW's Lua sandbox has no way to reach another
-- application at all, so this follows the EXACT same pattern as HistoryControl.lua: send one
-- exact, unmistakable control string through the normal ask pipeline (ns.Ask), and main.js's
-- handleSpotifyControl (bridge/src/spotify.js) intercepts it BEFORE grounding/the LLM, does the
-- real OS-level work (reading Spotify's window title, sending a Windows media key), and returns a
-- real answer - never an AI guess, since Sophie has no actual way to "know" what's playing other
-- than this real lookup.

local function sendControl(command)
    if not ns.FeatureEnabled("spotifyControl") then return end
    local ok, reason = ns.Ask("[[sophiespotify:" .. command .. "]]")
    if not ok and reason then
        print("|cff66ccffSophie:|r " .. tostring(reason))
    end
end

-- "Share what's playing with X" checks the REAL connection list (Connections.lua) rather than any
-- manual allowlist edit. The actual track lookup still has to happen bridge-side (this Lua
-- sandbox has no way to read Spotify's window title itself) - so this sends the SAME
-- "[[sophiespotify:share:<name>]]" control marker through
-- the normal ask pipeline; main.js's handleSpotifyControl does the real lookup and replies with a
-- [[SOPHIE_SHARE name="..."]] marker wrapping the share text, which UI.lua's showReply extracts
-- (ns.ExtractSpotifyShareMarker below) and hands to ns.SendSpotifyShare to actually deliver.
local function shareNowPlayingWith(name)
    name = (type(name) == "string" and name or ""):match("^%s*(.-)%s*$")
    if name == "" then
        print("|cff66ccffSophie:|r usage: /sophiespotify share <CharacterName[-Realm]>")
        return
    end
    if not ns.FeatureEnabled("spotifyControl") then return end
    if type(ns.IsConnected) == "function" and not ns.IsConnected(name) then
        print(string.format(
            "|cff66ccffSophie:|r you're not connected to \"%s\" yet - say \"connect with %s\" first.",
            name, name))
        return
    end
    local ok, reason = ns.Ask("[[sophiespotify:share:" .. name .. "]]")
    if not ok and reason then
        print("|cff66ccffSophie:|r " .. tostring(reason))
    end
end

-- Called from UI.lua's reply pipeline once the bridge's reply has been parsed (see UI.lua/
-- ns.ExtractSpotifyShareMarker) - at this point the real track text is already known, this just
-- has to actually deliver it over Connections.lua's channel.
function ns.SendSpotifyShare(name, text)
    if type(ns.SendConnectionMessage) ~= "function" then return end
    ns.SendConnectionMessage(name, "SPOTIFY", text)
end

-- Extracts `[[SOPHIE_SHARE name="X"]]<message>` the same way ns.ExtractActionMarker extracts its
-- own `[[SOPHIE_ACTION name="X"]]` marker - returns the clean remaining text plus the recipient
-- name, or (text, nil) if there's no marker. The remaining text after the marker IS the share
-- message (what to actually send), so the clean text returned here is deliberately what gets
-- delivered, not just display text with the marker stripped out.
function ns.ExtractSpotifyShareMarker(text)
    if type(text) ~= "string" then return text, nil end
    local name = text:match('%[%[SOPHIE_SHARE name="([^"]*)"%]%]')
    if not name then return text, nil end
    local clean = text:gsub('%[%[SOPHIE_SHARE.-%]%]', ''):gsub('^%s+', ''):gsub('%s+$', '')
    return clean, name
end

SLASH_SOPHIESPOTIFY1 = "/sophiespotify"
SlashCmdList.SOPHIESPOTIFY = function(input)
    -- `rest` keeps its original casing (not lowered) - a character name/search query/client ID's
    -- real casing matters downstream, only `sub` itself needs lowering to match the keywords.
    local sub, rest = (input or ""):match("^%s*(%S*)%s*(.-)$")
    sub = sub:lower()
    if sub == "" or sub == "nowplaying" or sub == "playing" then
        sendControl("nowplaying")
    elseif sub == "playpause" or sub == "pause" or sub == "play" then
        sendControl("playpause")
    elseif sub == "next" or sub == "skip" then
        sendControl("next")
    elseif sub == "previous" or sub == "prev" or sub == "back" then
        sendControl("previous")
    elseif sub == "share" then
        shareNowPlayingWith(rest)
    else
        print("|cff66ccffSophie:|r usage: /sophiespotify nowplaying|playpause|next|previous|share <name>")
    end
end

-- Exposed so NaturalLanguageCommand.lua's PASSTHROUGH_COMMANDS can route "share this song with X"
-- to the same real path, same convention as every other argument-taking action there.
ns.SpotifyShareWith = shareNowPlayingWith

-- Exposed so NaturalLanguageCommand.lua's ACTIONS table can route plain phrases ("what's playing,"
-- "skip this song") to the same real control path, same convention as every other instant action
-- there (e.g. GOLD/WHEREAMI) - no dedicated new slash command needed for the common case, per this
-- project's standing rule to route new features through the natural-language layer.
ns.SpotifyNowPlaying = function() sendControl("nowplaying") end
ns.SpotifyPlayPause = function() sendControl("playpause") end
ns.SpotifyNext = function() sendControl("next") end
ns.SpotifyPrevious = function() sendControl("previous") end
