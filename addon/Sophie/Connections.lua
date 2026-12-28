local _, ns = ...

-- "Connection" system: a friend-request-style handshake layer so sharing something with another
-- player ("share this song with X") can check a real, mutually-agreed connection list instead of
-- either side having to manually hand-edit an allowlist first. A separate channel/tag from
-- SophieRelay.lua, not a rebuild of it - SophieRelay.lua itself is left untouched.
--
-- Uses a plain, visible, tagged WHISPER (SendChatMessage + CHAT_MSG_WHISPER), same as
-- SophieRelay.lua, rather than WoW's hidden "addon message" channel
-- (C_ChatInfo.SendAddonMessage/CHAT_MSG_ADDON): that channel is silently filtered on this server
-- by a server-side prefix allowlist that blocks any custom prefix (see SophieRelay.lua's own
-- transport-history comment). Kept as Connections' own distinct tag rather than merged into
-- SophieRelay's dispatch table, because a connection REQUEST deliberately must be accepted from a
-- sender NOT YET trusted (the one chicken-and-egg exception a friend request needs) -
-- SophieRelay's own incoming-message gate rejects anything from an untrusted sender before a
-- handler ever runs, so piggybacking on it would break that exact requirement.
--
-- Design:
--   - Character-wide scope, NOT account-wide - a connection is between two specific characters.
--     Stored in ns.CharacterStore(), same per-character discipline as everything else that's
--     specific to "this character" (see CharacterStore.lua's own header for why).
--   - "Sophie, connect with X" sends a connection request over this addon's own WHISPER channel.
--     Unlike every OTHER message this channel carries, a REQUEST is accepted from a sender not
--     yet on the allowlist - the one deliberate chicken-and-egg exception, same as a real friend
--     request has to reach a stranger before you're friends. The sender name is the one
--     CHAT_MSG_WHISPER itself reports (server-verified), never anything self-reported in the
--     payload, so it can't be spoofed.
--   - Receiver gets a Yes/No confirmation (StaticPopup, same pattern QualityOfLife.lua's existing
--     popups and wow-ai's own custom StaticPopupDialogs entries already use on this client).
--   - On accept, BOTH sides end up with each other on their own local allowlist: the receiver adds
--     the requester immediately on accept, then whispers back an ACCEPT confirmation so the
--     ORIGINAL requester's own side adds them too - neither side has any shared/server registry,
--     purely peer-to-peer.
--   - Persistence: lasts indefinitely until explicitly disconnected by either side - no auto-
--     expiry, same discipline as every other persisted field in this project (GetTime() would be
--     the wrong clock for this across a relog - see time()-based cooldown below).
--   - "Share with several people" is just N individual sends, never a broadcast concept.
--
-- EXPLICITLY SCOPED OUT for later (not built here): true proximity/"Bluetooth-style" discovery
-- (announcing "I have Sophie" to anyone nearby) - raises real privacy/spam questions the
-- whisper-only design has deliberately avoided so far.
--
-- Also doubles as a small GENERIC peer-to-peer message channel for other features (not just the
-- handshake itself) - see ns.SendConnectionMessage below - so the Spotify-sharing feature (and any
-- future one) can piggyback on the same accepted-contacts list instead of each needing its own.

local CONN_TAG = "[SQConn] " -- visible tag, same convention as SophieRelay.lua's own RELAY_TAG
local MAX_MESSAGE_LENGTH = 200 -- stay well under a real whisper's ~255-char cap, tag included
local SEND_COOLDOWN = 5
local REQUEST_COOLDOWN = 10 -- separate, slightly longer cooldown for outgoing connection requests

local lastSentAt = 0
local lastRequestAt = 0

local function store()
    local char = type(ns.CharacterStore) == "function" and ns.CharacterStore()
    if not char then return nil end
    char.connections = type(char.connections) == "table" and char.connections or {}
    char.connections.accepted = type(char.connections.accepted) == "table" and char.connections.accepted or {}
    -- pendingOutgoing[name] = time() a request was sent, cleared on ACCEPT/DECLINE or removal -
    -- not persisted across a relog on purpose (a stale half-finished handshake surviving a relog
    -- has no real benefit and would just be confusing state to carry around); re-derived fresh
    -- each session as an in-memory-only table instead.
    return char.connections
end

-- In-memory only (see note above) - keyed by normalized name, value is the real time() it was sent.
local pendingOutgoing = {}

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Connections", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function normalizeName(name)
    if type(name) ~= "string" then return nil end
    name = name:match("^%s*(.-)%s*$")
    if name == "" then return nil end
    return name
end

-- Used elsewhere to recognize a [SQConn] envelope without duplicating the tag string.
function ns.IsConnectionMessage(msg)
    return type(msg) == "string" and msg:sub(1, #CONN_TAG) == CONN_TAG
end

-- A whisper sender/target name may or may not carry "-Realm" depending on context (same-realm
-- whispers often omit it) - matches by either the full "Name-Realm" or the bare "Name" so a
-- connection made one way still recognizes the other, same convention SophieRelay.lua's own
-- allowlist check already uses.
local function namesMatch(stored, candidate)
    if stored == candidate then return true end
    local storedShort = stored:match("^[^%-]+")
    local candidateShort = candidate:match("^[^%-]+")
    return storedShort ~= nil and storedShort == candidateShort
end

function ns.IsConnected(name)
    name = normalizeName(name)
    if not name then return false end
    local conn = store()
    if not conn then return false end
    for stored in pairs(conn.accepted) do
        if namesMatch(stored, name) then return true end
    end
    return false
end

function ns.ListConnections()
    local conn = store()
    local names = {}
    if conn then for name in pairs(conn.accepted) do names[#names + 1] = name end end
    table.sort(names)
    return names
end

local function addAccepted(name)
    local conn = store()
    if not conn then return end
    conn.accepted[name] = true
    if type(ns.RefreshConnectionsPopout) == "function" then ns.RefreshConnectionsPopout() end
end

function ns.RemoveConnection(name)
    name = normalizeName(name)
    if not name then
        print("|cff66ccffSophie:|r usage: /sophieconnect remove <CharacterName[-Realm]>")
        return
    end
    local conn = store()
    if not conn then return end
    local removedAny = false
    for stored in pairs(conn.accepted) do
        if namesMatch(stored, name) then conn.accepted[stored] = nil; removedAny = true end
    end
    pendingOutgoing[name] = nil
    if removedAny then
        print(string.format("|cff66ccffSophie:|r disconnected from \"%s\".", name))
    else
        print(string.format("|cff66ccffSophie:|r you weren't connected to \"%s\".", name))
    end
    if type(ns.RefreshConnectionsPopout) == "function" then ns.RefreshConnectionsPopout() end
end

local function sendRaw(target, payload)
    local ok = pcall(SendChatMessage, (CONN_TAG .. payload):sub(1, MAX_MESSAGE_LENGTH), "WHISPER", nil, target)
    return ok
end

function ns.RequestConnection(name)
    name = normalizeName(name)
    if not name then
        print("|cff66ccffSophie:|r usage: say \"connect with <CharacterName>\" or /sophieconnect connect <CharacterName>")
        return
    end
    if not ns.FeatureEnabled("sophieConnections") then
        print("|cff66ccffSophie:|r connections are turned off (Esc > Options > AddOns > Sophie Qwen).")
        return
    end
    if ns.IsConnected(name) then
        print(string.format("|cff66ccffSophie:|r you're already connected to \"%s\".", name))
        return
    end
    if GetTime() - lastRequestAt < REQUEST_COOLDOWN then
        print(string.format("|cff66ccffSophie:|r one connection request every %ds - wait a bit.", REQUEST_COOLDOWN))
        return
    end
    local ok = sendRaw(name, "REQUEST ")
    if ok then
        lastRequestAt = GetTime()
        pendingOutgoing[name] = time()
        print(string.format(
            "|cff66ccffSophie:|r sent a connection request to %s - if that name's wrong or they're "
            .. "offline, WoW will print its own error below; there's no way for an addon to confirm "
            .. "delivery either way.", name))
    else
        print("|cff66ccffSophie:|r couldn't send - check the name/realm is right and they're online.")
    end
end

-- Exposed for other feature files (e.g. SpotifyControl.lua's share action) to piggyback a short,
-- already-accepted-contacts-only message on this same channel instead of building their own.
-- `kind` is a short tag the receiver uses to format the toast (e.g. "SPOTIFY") - lets future
-- features share this one transport without needing a brand-new addon message prefix each time.
function ns.SendConnectionMessage(name, kind, text)
    name = normalizeName(name)
    kind = type(kind) == "string" and kind:upper() or "MSG"
    text = type(text) == "string" and text or ""
    if not name then return false end
    if not ns.FeatureEnabled("sophieConnections") then
        print("|cff66ccffSophie:|r connections are turned off (Esc > Options > AddOns > Sophie Qwen).")
        return false
    end
    if not ns.IsConnected(name) then
        print(string.format(
            "|cff66ccffSophie:|r you're not connected to \"%s\" yet - say \"connect with %s\" first.",
            name, name))
        return false
    end
    if GetTime() - lastSentAt < SEND_COOLDOWN then
        print(string.format("|cff66ccffSophie:|r one shared message every %ds - wait a bit.", SEND_COOLDOWN))
        return false
    end
    local ok = sendRaw(name, "MSG " .. kind .. ":" .. text)
    if ok then lastSentAt = GetTime() end
    return ok
end

local function handleIncoming(sender, body)
    -- the wire format used to be
    -- "TYPE|data", but "|" is WoW's own reserved escape-sequence character (color codes,
    -- hyperlinks) - exactly the class of "an unusual character breaks SendChatMessage/display"
    -- problem SophieRelay.lua already hit once with a literal control byte. Switched to a plain
    -- space, the same separator SophieRelay.lua's own TYPE_SEP already proved safe on this server.
    --
    -- REQUEST/
    -- ACCEPT/DECLINE all send with EMPTY data, so the wire text is "TYPE " with nothing but a
    -- trailing space after it - and WoW is known to trim trailing whitespace from a sent chat
    -- message (client- or server-side). If that happens here, the receiver gets a bare "TYPE" with
    -- no space at all, the old `"^(%u+) (.*)$"` pattern (which REQUIRES a literal space) fails to
    -- match, and the whole handshake drops silently - no popup, no error, nothing. SophieRelay.lua
    -- never hit this because its own CHAT messages always have real, non-empty data. Fixed with
    -- `%s*` (zero or more) instead of a single required space - matches whether or not the
    -- trailing space survived the trip.
    local type_, data = body:match("^(%u+)%s*(.*)$")
    if not type_ then return end
    local conn = store()
    if not conn then return end

    if type_ == "REQUEST" then
        -- THE one exception: accepted regardless of whether sender is already on the allowlist.
        if not ns.FeatureEnabled("sophieConnections") then return end
        StaticPopup_Show("SOPHIE_CONNECTION_REQUEST", sender, nil, { sender = sender })
        return
    end

    -- Every other message type requires an already-accepted connection, or (for ACCEPT/DECLINE
    -- only) a connection request THIS character itself actually sent - never trust an unsolicited
    -- ACCEPT from a name that was never asked, that would let a stranger add themselves for free.
    if type_ == "ACCEPT" then
        if not pendingOutgoing[sender] then
            local short = sender:match("^[^%-]+")
            if not (short and pendingOutgoing[short]) then return end
        end
        pendingOutgoing[sender] = nil
        addAccepted(sender)
        say(string.format("connected with %s.", sender))
        return
    end
    if type_ == "DECLINE" then
        pendingOutgoing[sender] = nil
        say(string.format("%s declined your connection request.", sender))
        return
    end
    if type_ == "MSG" then
        if not ns.FeatureEnabled("sophieConnections") then return end
        if not ns.IsConnected(sender) then return end
        local kind, text = data:match("^([%u]+):(.*)$")
        kind = kind or "MSG"
        text = text or data
        if kind == "SPOTIFY" then
            say(string.format("%s shared what's playing: %s", sender, text))
            -- Beyond just showing the toast, this asks the bridge to actually try to PLAY the
            -- shared track on the receiving player's own Spotify, via their own Web API login
            -- (main.js's handlePlaySharedTrack/spotifyWebApi.js) - gated on the same
            -- "spotifyControl" feature flag SpotifyControl.lua itself uses, since this is still
            -- part of the overall Spotify feature, not the base connections one. Honest failure
            -- (no login set up yet, track not found, no Premium/active device) comes back as a
            -- normal reply through the same pipeline as every other Spotify control answer - see
            -- SpotifyControl.lua's own sendControl for that exact convention.
            --
            -- ALSO gated on its own separate "spotifyShareAutoplay" toggle (default ON, matching
            -- the decision to keep auto-play as the default behavior) so a player can turn off
            -- just this one behavior - without touching "spotifyControl" itself, which also
            -- covers unrelated manual /sophiespotify commands - and without losing the toast
            -- above, which always still shows either way.
            if ns.FeatureEnabled("spotifyControl") and ns.FeatureEnabled("spotifyShareAutoplay")
                and type(ns.Ask) == "function" then
                local ok, reason = ns.Ask("[[sophiespotify:playshared:" .. text .. "]]")
                if not ok and reason then
                    print("|cff66ccffSophie:|r " .. tostring(reason))
                end
            end
        else
            say(string.format("%s shared: %s", sender, text))
        end
        return
    end
end

-- Hides the raw tagged whisper line from the default chat frame, same reason/pattern as
-- SophieRelay.lua's own relayChatFilter - otherwise every connection message would print twice
-- (once as a raw "[Whisper] [SQConn] REQUEST|" line, once as the real toast/popup below).
-- CHAT_MSG_WHISPER's text/sender can come through secret-protected during tainted moments - same
-- crash class guarded in SophieRelay.lua's CHAT_MSG_RAID handler: type() still reports "string"
-- for a secret value, so a plain type() check lets one through and :sub() throws.
local function isUsableString(value)
    return type(value) == "string" and not (issecretvalue and issecretvalue(value))
end

local function connChatFilter(_, _, msg)
    return isUsableString(msg) and msg:sub(1, #CONN_TAG) == CONN_TAG
end
if type(ChatFrame_AddMessageEventFilter) == "function" then
    ChatFrame_AddMessageEventFilter("CHAT_MSG_WHISPER", connChatFilter)
    ChatFrame_AddMessageEventFilter("CHAT_MSG_WHISPER_INFORM", connChatFilter)
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("CHAT_MSG_WHISPER")
frame:SetScript("OnEvent", function(_, _, text, sender)
    if not isUsableString(text) or text:sub(1, #CONN_TAG) ~= CONN_TAG then return end
    if not isUsableString(sender) or sender == "" then return end
    pcall(handleIncoming, sender, text:sub(#CONN_TAG + 1))
end)

StaticPopupDialogs["SOPHIE_CONNECTION_REQUEST"] = {
    text = "%s wants to connect with your Sophie - accept?",
    -- Hardcoded text rather than the YES/NO globals - this build avoids relying on an unverified
    -- FrameXML global existing on this client when a plain literal works just as well (same
    -- caution CLAUDE.md asks for elsewhere about unverified APIs on this particular client).
    button1 = "Yes",
    button2 = "No",
    timeout = 60,
    whileDead = true,
    hideOnEscape = true,
    OnAccept = function(_, data)
        local sender = data and data.sender
        if not sender then return end
        addAccepted(sender)
        sendRaw(sender, "ACCEPT ")
        say(string.format("connected with %s.", sender))
    end,
    OnCancel = function(_, data)
        local sender = data and data.sender
        if not sender then return end
        sendRaw(sender, "DECLINE ")
    end,
}

local function requestConnect(input)
    local word, rest = (input or ""):match("^%s*(%S*)%s*(.-)$")
    word = (word or ""):lower()
    if word == "connect" or word == "add" or word == "request" then ns.RequestConnection(rest); return end
    if word == "remove" or word == "disconnect" then ns.RemoveConnection(rest); return end
    if word == "list" then
        local names = ns.ListConnections()
        print("|cff66ccffSophie:|r connected characters: " .. (#names > 0 and table.concat(names, ", ") or "none yet"))
        return
    end
    print("|cff66ccffSophie:|r usage: /sophieconnect connect|remove|list <name>")
end

SLASH_SOPHIECONNECT1 = "/sophieconnect"
SlashCmdList.SOPHIECONNECT = function(input) pcall(requestConnect, input) end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Sophie connections: %s | connected: %d | transport: whisper",
            tostring(ns.FeatureEnabled("sophieConnections")), #ns.ListConnections())
    end)
end

-- Looked up by name through DebugDispatcher.lua's ns.DEBUG_NAMES ("/sophiedebug connections")
-- rather than its own dedicated SLASH_ registration, per this project's standing rule to route new
-- debug commands through the single consolidated dispatcher instead of adding another slash command.
if type(ns.DEBUG_NAMES) == "table" then ns.DEBUG_NAMES.connections = "SOPHIECONNECTIONSDEBUG" end
SlashCmdList.SOPHIECONNECTIONSDEBUG = function()
    local pendingCount = 0
    for _ in pairs(pendingOutgoing) do pendingCount = pendingCount + 1 end
    print(string.format(
        "|cff66ccffSophie (connections debug):|r feature=%s transport=whisper connected=%d pendingOutgoing=%d",
        tostring(ns.FeatureEnabled("sophieConnections")),
        #ns.ListConnections(), pendingCount))
end
