local _, ns = ...

-- A lightweight cross-player relay - each player's Sophie bridge only exists on their own machine, with no
-- network path to anyone else's, so a real in-game message between two players' own clients is the
-- only transport available between two different players today.
--
-- Deliberately WHISPER-only by default (PARTY/RAID as an explicit fallback, never GUILD) and
-- allowlist-gated on the RECEIVING side - a relay is only ever accepted from a character name
-- you've explicitly added yourself. The sender name shown is the REAL one CHAT_MSG_WHISPER/PARTY/
-- RAID reports (server-verified, can't be spoofed), not anything self-reported in the payload.
--
-- WoW's own hidden "addon message" channel (C_ChatInfo.SendAddonMessage/CHAT_MSG_ADDON - the same
-- mechanism DBM/WeakAuras/raid tools use) is NOT used here, deliberately: it fails completely
-- silently between two real clients on WoW: Forever, even with addon-message prefix registration
-- done correctly and proactively (C_ChatInfo.RegisterAddonMessagePrefix called on load, a real
-- documented requirement for RECEIVING addon messages too, not just sending). A diagnostic that
-- logged every CHAT_MSG_ADDON event regardless of prefix/channel showed well-known third-party
-- addon prefixes (Zygor Guides' "zygor7sync" over PARTY; a stranger's "LayerSwap" over WHISPER)
-- being received completely normally on the very same clients, while an invented custom prefix
-- was never received at all, on either channel, by either side - even though the local
-- SendAddonMessage call itself never errored. The most consistent explanation: this server's
-- addon-message relay filters by a prefix allowlist (a known pattern on some private-server
-- cores, meant to block bot/exploit traffic on arbitrary custom channels) that only lets
-- known/popular addon prefixes through - a server-side wall no amount of client-side registration
-- fixes can get around. Uses a REAL, plain, visible whisper (SendChatMessage + CHAT_MSG_WHISPER)
-- instead, which works on this exact server.
--
-- Party/raid chat is kept as an explicit fallback transport alongside whisper: a Free Trial WoW
-- account is blocked by Blizzard from whispering any player not already on that account's friends
-- list, and friending fails too when both accounts are alts of the same Battle.net account. Trial
-- accounts can still use PARTY/RAID chat normally (required for grouping up at all), so a
-- party/raid send covers that case - both players must be grouped together first. The receiving
-- side gates on the trusted-sender list regardless of which channel the message arrived on, so
-- this is just an alternate transport, not a trust bypass.
--
-- This file exposes a small reusable envelope protocol (ns.RelaySend/ns.RelaySendParty/
-- ns.RelayRegisterHandler/ns.RelayRegisterCommand) so other feature files can piggyback on this
-- same transport (whisper+party/raid fallback, trust list, chat-frame filtering) for their own
-- structured cross-player messages, instead of each reimplementing the same thing. The
-- player-facing /sophierelay "send" command is just the first (and still default) consumer of
-- this envelope, tagged "CHAT".

local RELAY_TAG = "[SQRelay] "

-- Lets other feature files cheaply recognize a relay envelope without duplicating RELAY_TAG - a
-- relay message is already trusted-contact/allowlist-gated by this file, so other whisper-handling
-- code shouldn't re-judge it.
function ns.IsRelayMessage(msg)
    return type(msg) == "string" and msg:sub(1, #RELAY_TAG) == RELAY_TAG
end
-- TYPE_SEP can't be "\31" (the ASCII unit separator): WoW's own SendChatMessage rejects that with
-- a real client-side Lua error ("Chat message must be UTF-8 text") even though a lone byte < 0x80
-- is technically valid UTF-8 - the client disallows non-printable control bytes in chat text, not
-- just invalid UTF-8 sequences. A plain space works just as well as a separator: every msgType
-- this project defines (CHAT, AHWATCH_REQ, AHWATCH_FOUND, and any future
-- ns.RelayRegisterHandler key) is a single space-free identifier, so splitting on the FIRST space
-- after the tag is unambiguous.
local TYPE_SEP = " "
local MAX_MESSAGE_LENGTH = 200 -- stay well under a real whisper's ~255-char cap, tag+type included
local SEND_COOLDOWN = 10

local lastSentAt = 0
local handlers = {} -- msgType -> function(sender, data)
local commands = {} -- slash verb -> function(rest) - lets other files add /sophierelay <verb> ... without a new slash command

local function store()
    local db = _G.SophieDB
    if type(db) ~= "table" then return nil end
    db.relay = type(db.relay) == "table" and db.relay or {}
    db.relay.trusted = type(db.relay.trusted) == "table" and db.relay.trusted or {}
    return db.relay
end

local function say(message)
    if type(ns.ShowToast) == "function" then ns.ShowToast("Sophie: Relay", message)
    else print("|cff66ccffSophie:|r " .. message) end
end

local function normalizeName(name)
    if type(name) ~= "string" then return nil end
    name = name:match("^%s*(.-)%s*$")
    if name == "" then return nil end
    return name
end

local function listTrusted()
    local relay = store()
    local names = {}
    if relay then for name in pairs(relay.trusted) do names[#names + 1] = name end end
    table.sort(names)
    return names
end

local function isTrusted(sender)
    local relay = store()
    if not relay then return false end
    local senderShortName = sender and sender:match("^[^%-]+")
    return relay.trusted[sender] or (senderShortName and relay.trusted[senderShortName]) or false
end

-- WoW fires CHAT_MSG_PARTY/RAID for the SENDER's own message too, not just other party/raid
-- members - that's how your own chat frame shows what you just typed. ns.RelaySendAny's
-- party/raid broadcast means every relay sent while grouped echoes straight back to the sender's
-- own client, which would then run it through the same trusted-sender check as any incoming relay
-- - and of course a player isn't on their OWN trusted list, producing a confusing "got a relay
-- from <your own name>, but they're not trusted" notice to the very player who just sent it.
-- Whispers never have this problem. Fixed by ignoring any incoming relay whose sender is the
-- player's own name.
--
-- A plain name comparison is not reliable enough on its own: on a Free Trial account, both
-- UnitName("player") AND UnitFullName("player") can return just the character's first word,
-- truncated, even though the real character name is two words (the same two-word name
-- CHAT_MSG_PARTY correctly reports as the sender). Separately, on this server a two-word
-- character's SECOND word can come back from UnitFullName as its "realm," joined with a hyphen by
-- convention, while the chat event reports the two words joined by a plain SPACE. So no single
-- name-based comparison can catch every shape this takes.
--
-- CHAT_MSG_WHISPER/PARTY/RAID's own event args already include that message's GUID, which
-- identifies the real character regardless of what any name function returns - compared against
-- UnitGUID("player"), which is never truncated or reshuffled. This is the PRIMARY check. The
-- name-based checks (including the "second word is actually the realm" shape) are kept only as a
-- fallback for the case a guid somehow isn't available.
-- `guid` is this same event's 12th positional arg, from the same CHAT_MSG_WHISPER/PARTY/RAID
-- payload whose text/sender can come through secret-protected mid-raid - a plain type() check
-- doesn't catch that, and comparing a secret value with `==` throws exactly like indexing one
-- does.
local function isSelf(sender, guid)
    if type(guid) == "string" and guid ~= "" and not (issecretvalue and issecretvalue(guid)) then
        local ok, selfGuid = pcall(UnitGUID, "player")
        if ok and type(selfGuid) == "string" and selfGuid ~= "" then
            return guid == selfGuid
        end
    end

    if type(sender) ~= "string" or sender == "" then return false end
    local senderShort = sender:match("^[^%-]+")

    local ok, selfName = pcall(UnitName, "player")
    if ok and type(selfName) == "string" then
        if sender == selfName or senderShort == selfName then return true end
    end

    local okFull, fullName, fullRealm = pcall(UnitFullName, "player")
    if okFull and type(fullName) == "string" and fullName ~= "" then
        if sender == fullName or senderShort == fullName then return true end
        if type(fullRealm) == "string" and fullRealm ~= "" then
            if sender == (fullName .. "-" .. fullRealm) then return true end
            -- The "second word reported as realm" shape: the chat event joins the two real name
            -- words with a SPACE, not the hyphen UnitFullName's realm slot implies.
            if sender == (fullName .. " " .. fullRealm) then return true end
        end
    end

    return false
end

-- tostring() throws on a secret value exactly like indexing/comparing one does - `guid` can go
-- secret-tainted mid-raid, so it needs the same guard before this debug string gets built, not
-- just before isSelf()'s own comparison.
local function safeGuidForDebug(guid)
    if issecretvalue and issecretvalue(guid) then return "?(secret)" end
    return tostring(guid)
end

local function describeSelfCheck(guid)
    local okGuid, selfGuid = pcall(UnitGUID, "player")
    local ok, selfName = pcall(UnitName, "player")
    local okFull, fullName, fullRealm = pcall(UnitFullName, "player")
    return string.format("guid=%s selfGuid=%s UnitName=%s UnitFullName=%s realm=%s",
        safeGuidForDebug(guid), okGuid and type(selfGuid) == "string" and string.format("%q", selfGuid) or tostring(selfGuid),
        ok and type(selfName) == "string" and string.format("%q", selfName) or tostring(selfName),
        okFull and type(fullName) == "string" and string.format("%q", fullName) or tostring(fullName),
        okFull and type(fullRealm) == "string" and string.format("%q", fullRealm) or tostring(fullRealm))
end

local function addTrusted(name)
    name = normalizeName(name)
    if not name then
        print("|cff66ccffSophie:|r usage: /sophierelay add <CharacterName[-Realm]>")
        return
    end
    local relay = store()
    if not relay then return end
    relay.trusted[name] = true
    print(string.format("|cff66ccffSophie:|r added \"%s\" - you can now send/receive relays with them.", name))
end

local function removeTrusted(name)
    name = normalizeName(name)
    if not name then return end
    local relay = store()
    if not relay then return end
    relay.trusted[name] = nil
    print(string.format("|cff66ccffSophie:|r removed \"%s\".", name))
end

-- Public envelope API for other feature files -----------------------------------------------

-- ns.RelayRegisterHandler("AHWATCH_FOUND", function(sender, data) ... end) - called only once the
-- raw sender string has passed the same trusted-list check every relay message goes through.
function ns.RelayRegisterHandler(msgType, fn)
    if type(msgType) == "string" and type(fn) == "function" then handlers[msgType] = fn end
end

-- ns.RelayRegisterCommand("watchah", function(rest) ... end) - adds a new /sophierelay <verb>
-- without a new top-level slash command. `rest` is everything after the verb, unparsed.
function ns.RelayRegisterCommand(verb, fn)
    if type(verb) == "string" and type(fn) == "function" then commands[verb:lower()] = fn end
end

-- Read-only trust-list helpers for other feature files - the trusted list itself stays owned here
-- (one source of truth), but a feature like an AH-watch request needs to parse "<trusted friend
-- name> <item name>" out of free text the exact same way `send` does (a trusted TWO-WORD name
-- matched as a whole unit, not split on the first space) rather than reinventing that parsing.
function ns.RelayTrustedNames()
    return listTrusted()
end

function ns.RelayIsTrusted(sender)
    return isTrusted(sender)
end

-- No delivery confirmation exists for this (same limitation as any WoW whisper) - "ok" means the
-- local SendChatMessage call didn't error, not that the other person actually received it.
-- msgType defaults to "CHAT" (a plain player-typed message, shown directly in Sophie's bubble).
function ns.RelaySend(name, msgTypeOrMessage, maybeData)
    local msgType, data
    if maybeData == nil then msgType, data = "CHAT", msgTypeOrMessage
    else msgType, data = msgTypeOrMessage, maybeData end
    name = normalizeName(name)
    data = (type(data) == "string" and data or ""):match("^%s*(.-)%s*$")
    if not name or data == "" then return false, "usage: name and a message are both required" end
    if not ns.FeatureEnabled("sophieRelay") then
        return false, "the relay is turned off (Esc > Options > AddOns > Sophie Qwen)."
    end
    if GetTime() - lastSentAt < SEND_COOLDOWN then
        return false, string.format("one relay every %ds - wait a bit.", SEND_COOLDOWN)
    end
    local payload = (RELAY_TAG .. msgType .. TYPE_SEP .. data):sub(1, MAX_MESSAGE_LENGTH)
    local ok = pcall(SendChatMessage, payload, "WHISPER", nil, name)
    if ok then lastSentAt = GetTime() end
    return ok
end

-- Same as ns.RelaySend but broadcasts to your current party/raid instead of a specific whisper
-- target - see the PARTY-CHAT FALLBACK header comment above for why this exists.
function ns.RelaySendParty(msgTypeOrMessage, maybeData)
    local msgType, data
    if maybeData == nil then msgType, data = "CHAT", msgTypeOrMessage
    else msgType, data = msgTypeOrMessage, maybeData end
    data = (type(data) == "string" and data or ""):match("^%s*(.-)%s*$")
    if data == "" then return false, "nothing to send" end
    if not ns.FeatureEnabled("sophieRelay") then
        return false, "the relay is turned off (Esc > Options > AddOns > Sophie Qwen)."
    end
    if type(IsInGroup) == "function" and not IsInGroup() then
        return false, "you're not in a group - this only reaches party/raid members."
    end
    if GetTime() - lastSentAt < SEND_COOLDOWN then
        return false, string.format("one relay every %ds - wait a bit.", SEND_COOLDOWN)
    end
    local payload = (RELAY_TAG .. msgType .. TYPE_SEP .. data):sub(1, MAX_MESSAGE_LENGTH)
    local channel = (type(IsInRaid) == "function" and IsInRaid()) and "RAID" or "PARTY"
    local ok = pcall(SendChatMessage, payload, channel)
    if ok then lastSentAt = GetTime() end
    return ok, channel
end

-- A whisper's local SendChatMessage call reports success even when the Free Trial restriction (or
-- any other server-side whisper rejection) silently blocks it - WoW reports that as a separate
-- system message this addon can't see, not a Lua error ns.RelaySend's own pcall would catch. So a
-- "whisper, fall back to party only if the whisper call itself errored" design can never actually
-- recover from this specific failure - the whisper call never errors, it just doesn't arrive.
-- ns.RelaySendAny sidesteps that by ALWAYS also broadcasting to the party/raid when currently
-- grouped, instead of trying to detect a failure that's invisible from here. Harmless extra noise
-- to the rest of the group (anyone who doesn't have you trusted just gets the same honest
-- not-trusted notice any relay already shows), worth it for a feature whose whole point is
-- reaching a specific trusted friend even when one side is a Free Trial account. Both sends share
-- ONE cooldown check/update (not two), so back-to-back whisper+party doesn't trip the file's own
-- 10s SEND_COOLDOWN against itself.
function ns.RelaySendAny(name, msgTypeOrMessage, maybeData)
    local msgType, data
    if maybeData == nil then msgType, data = "CHAT", msgTypeOrMessage
    else msgType, data = msgTypeOrMessage, maybeData end
    name = normalizeName(name)
    data = (type(data) == "string" and data or ""):match("^%s*(.-)%s*$")
    if not name or data == "" then return false, "usage: name and a message are both required" end
    if not ns.FeatureEnabled("sophieRelay") then
        return false, "the relay is turned off (Esc > Options > AddOns > Sophie Qwen)."
    end
    if GetTime() - lastSentAt < SEND_COOLDOWN then
        return false, string.format("one relay every %ds - wait a bit.", SEND_COOLDOWN)
    end
    local payload = (RELAY_TAG .. msgType .. TYPE_SEP .. data):sub(1, MAX_MESSAGE_LENGTH)
    -- Returns (ok, reasonString), matching the shape ns.RelaySend/ns.RelaySendParty use, so every
    -- caller (cmdWatchAh included) can show the player an actionable reason instead of just a bare
    -- "false". Also captures pcall's own error value so a genuine local SendChatMessage error is
    -- visible, not silently swallowed.
    local okWhisper, whisperErr = pcall(SendChatMessage, payload, "WHISPER", nil, name)
    local okParty, partyErr = false, nil
    local grouped = type(IsInGroup) == "function" and IsInGroup()
    if grouped then
        local channel = (type(IsInRaid) == "function" and IsInRaid()) and "RAID" or "PARTY"
        okParty, partyErr = pcall(SendChatMessage, payload, channel)
    end
    local ok = okWhisper or okParty
    if ok then lastSentAt = GetTime() end
    local reason
    if not ok then
        if grouped then
            reason = string.format("both the whisper and the party/raid broadcast failed locally (%s / %s) - try again in a moment.",
                tostring(whisperErr), tostring(partyErr))
        else
            reason = string.format("the whisper failed locally (%s), and you're not grouped for a party/raid fallback - try again, or group up first.",
                tostring(whisperErr))
        end
    end
    return ok, reason, okWhisper, okParty
end

--- Thin wrapper around ns.RelaySendAny that also prints the same honest feedback the player sees
--- from /sophierelay send, so a natural-language trigger (NaturalLanguageCommand.lua's
--- tryRelaySend) can send a relay message without duplicating this print copy a second time.
function ns.RelaySendAnyWithFeedback(name, message)
    local ok, reasonOrNil = ns.RelaySendAny(name, "CHAT", message)
    if ok then
        print(string.format(
            "|cff66ccffSophie:|r tried to relay to %s: \"%s\" - no delivery confirmation is possible "
            .. "(same limitation as any whisper).", tostring(name), tostring(message)))
    else
        print("|cff66ccffSophie:|r " .. tostring(reasonOrNil or "couldn't send - check the name/realm is right and they're online."))
    end
    return ok
end

-- Player-facing wrapper for ns.RelaySend, with the honest chat-visible caveats that are actually
-- necessary: trial-account/offline/typo failures all look identical from here - WoW validates a
-- whisper target asynchronously and reports any problem as its own separate system message this
-- addon has no way to see or catch.
local function sendRelay(name, message)
    local ok, reasonOrNil = ns.RelaySend(name, "CHAT", message)
    if ok then
        print(string.format("|cff66ccffSophie:|r tried to send to %s - if that name's wrong, "
            .. "they're offline, or this is a Free Trial account whispering a non-friend, WoW will "
            .. "print its own error below this one; there's no way for an addon to confirm delivery "
            .. "either way. If whispers are blocked, try /sophierelay sendparty instead (both of "
            .. "you grouped together).", tostring(name)))
    else
        print("|cff66ccffSophie:|r " .. tostring(reasonOrNil or "couldn't send - check the name/realm is right and they're online."))
    end
end

local function sendRelayParty(message)
    local ok, channelOrReason = ns.RelaySendParty("CHAT", message)
    if ok then
        print(string.format("|cff66ccffSophie:|r sent to your %s - anyone there who has you trusted will see it.",
            channelOrReason == "RAID" and "raid" or "party"))
    else
        print("|cff66ccffSophie:|r " .. tostring(channelOrReason or "couldn't send to the group."))
    end
end

-- the
-- receiving side used to just `return` silently when the sender wasn't on the trusted list -
-- indistinguishable from the message never arriving at all. Now says so plainly, showing the exact
-- raw sender string so a name-format mismatch (realm suffix, capitalization, spacing) is visible.
-- ns.RelaySendAny
-- deliberately sends the SAME payload over both whisper and party/raid when grouped (see its own
-- comment above) - so a trusted sender who is actually reachable on either channel now legitimately
-- delivers the identical message twice. Harmless for CHAT (a repeated toast is mildly annoying but
-- not wrong), but any handler with a real side effect (storing a request, triggering a reply) would
-- double-run. A short (sender, msgType, data) dedupe window, keyed on wall-clock time() (not
-- GetTime() - this only needs to survive a few real seconds, not a relog, but time() is already the
-- project's standing choice for anything persisted/time-windowed, see the GetTime()-vs-relog rule).
local DEDUPE_WINDOW_SECONDS = 5
local lastSeenKey, lastSeenAt = nil, 0

local function dispatchIncoming(sender, msgType, data, guid)
    if not ns.FeatureEnabled("sophieRelay") then return end
    if not isTrusted(sender) then
        print(string.format(
            "|cff66ccffSophie:|r got a relay from \"%s\", but they're not (exactly) on your trusted "
            .. "list - add them with /sophierelay add %s to receive relays from them. (debug: %s)",
            sender, sender, describeSelfCheck(guid)))
        return
    end
    -- The dedupe key can't use the raw `sender` string: WHISPER and PARTY/RAID deliveries of the
    -- SAME send can report the sender's name differently (e.g. one with a "-Realm" suffix, one
    -- without) - isTrusted() already strips that suffix before comparing, so this key is
    -- normalized the same way, or the whisper copy and the party copy would hash to two different
    -- keys and neither would look like a duplicate of the other.
    local senderKey = sender and sender:match("^[^%-]+") or sender
    local key = senderKey .. "\0" .. msgType .. "\0" .. tostring(data)
    local now = time()
    if key == lastSeenKey and (now - lastSeenAt) < DEDUPE_WINDOW_SECONDS then return end
    lastSeenKey, lastSeenAt = key, now
    local handler = handlers[msgType]
    if handler then
        ns.SafeCall("sophieRelay", handler, nil, sender, data)
    else
        -- with TYPE_SEP now a plain space,
        -- an older v3/v4-build sender's untyped "[SQRelay] hello" parses as msgType="hello" with no
        -- registered handler - already hidden from the default chat frame by the filter, so it used
        -- to vanish with zero trace on either side. A trusted sender getting silently dropped is
        -- Same honest-feedback treatment as the not-trusted case above, for an unrecognized
        -- message TYPE.
        print(string.format(
            "|cff66ccffSophie:|r got a relay from \"%s\" with an unrecognized type (\"%s\") - probably "
            .. "a mismatched addon version between you two, not a real message.", sender, msgType))
    end
end

handlers.CHAT = function(sender, data)
    say(string.format("%s's Sophie: %s", sender, data))
end

-- Hides the raw tagged line from the default chat frame (both the one you receive and the one you
-- yourself just sent) so it doesn't show twice - once as a plain "[Whisper] [SQRelay] CHAT ..."
-- line, once as the restyled toast/print above (or whatever the matching handler shows instead).
local function relayChatFilter(_, _, msg, ...)
    return type(msg) == "string" and msg:sub(1, #RELAY_TAG) == RELAY_TAG
end
if type(ChatFrame_AddMessageEventFilter) == "function" then
    ChatFrame_AddMessageEventFilter("CHAT_MSG_WHISPER", relayChatFilter)
    ChatFrame_AddMessageEventFilter("CHAT_MSG_WHISPER_INFORM", relayChatFilter)
    ChatFrame_AddMessageEventFilter("CHAT_MSG_PARTY", relayChatFilter)
    ChatFrame_AddMessageEventFilter("CHAT_MSG_PARTY_LEADER", relayChatFilter)
    ChatFrame_AddMessageEventFilter("CHAT_MSG_RAID", relayChatFilter)
    ChatFrame_AddMessageEventFilter("CHAT_MSG_RAID_LEADER", relayChatFilter)
end

-- WoW fires CHAT_MSG_PARTY/RAID for the SENDER's own message too (see isSelf's own comment above
-- for the full explanation and the GUID-based fix) - ignoring any incoming relay whose sender is
-- the player's own name/guid avoids a confusing "got a relay from <your own name>, but they're
-- not trusted" notice.
local frame = CreateFrame("Frame")
frame:RegisterEvent("CHAT_MSG_WHISPER")
frame:RegisterEvent("CHAT_MSG_PARTY")
frame:RegisterEvent("CHAT_MSG_PARTY_LEADER")
frame:RegisterEvent("CHAT_MSG_RAID")
frame:RegisterEvent("CHAT_MSG_RAID_LEADER")
-- A sender-NAME-based isSelf() check alone can miss a genuine self-echo, because UnitName()/
-- UnitFullName() can truncate a two-word character name to its first word only (see isSelf's own
-- comment). CHAT_MSG_WHISPER/PARTY/RAID's event args already include that message's GUID (12th
-- positional arg after the event name) well before `sender`'s own name-format quirks enter the
-- picture, so it's captured here and passed through to isSelf()/describeSelfCheck() as the
-- primary, reliable check.
--
-- `type(text) == "string"` is true for a secret-protected string too (same bug class guarded in
-- DungeonBossBriefing.lua's isUsableString) - raid chat text/sender can come through
-- secret-tainted, and indexing one with `:sub()` throws instead of just being unreadable. A relay
-- message we can't read is nothing to act on anyway, so bail out quietly rather than crash.
local function isUsableString(value)
    return type(value) == "string" and not (issecretvalue and issecretvalue(value))
end

frame:SetScript("OnEvent", function(_, _, text, sender, _, _, _, _, _, _, _, _, guid)
    if not isUsableString(text) or text:sub(1, #RELAY_TAG) ~= RELAY_TAG then return end
    local guidUsable = type(guid) == "string" and guid ~= "" and not (issecretvalue and issecretvalue(guid))
    if not isUsableString(sender) and not guidUsable then return end
    if isSelf(sender, guid) then return end
    local rest = text:sub(#RELAY_TAG + 1)
    local sepIndex = rest:find(TYPE_SEP, 1, true)
    if not sepIndex then return end -- malformed/older envelope shape - ignore rather than guess
    dispatchIncoming(sender, rest:sub(1, sepIndex - 1), rest:sub(sepIndex + 1), guid)
end)

-- WoW: Forever character names can be TWO WORDS
-- (a first name + a surname - "not like normal wow or classic", confirmed by the user and by
-- successfully /w-ing a real online character using both words). The old parser below assumed the
-- target name was always exactly one word (`rest:match("^(%S+)%s+(.*)$")`), so "send Jane Doe
-- hello" was split into name="Sophie", message="Test hello" - silently mangling the name and
-- producing WoW's own "no player named 'Sophie'" error, even though "Jane Doe" was a real,
-- online, already-trusted contact. `add`/`remove`/`list` never had this bug (they pass the whole
-- remainder through unsplit), so trusting a two-word contact already worked - only `send`'s own
-- extra re-split broke. Fixed by preferring the LONGEST already-trusted name that is a whole-word
-- prefix of the remainder (so a known two-word contact is matched as one unit), falling back to
-- the old single-word split only when nothing trusted matches (keeps the existing honest-failure
-- behavior for a typo'd/never-added name).
local function matchTrustedPrefix(rest)
    local relay = store()
    if not relay then return nil, nil end
    local names = {}
    for name in pairs(relay.trusted) do names[#names + 1] = name end
    table.sort(names, function(a, b) return #a > #b end)
    for _, name in ipairs(names) do
        if rest == name then return name, "" end
        if rest:sub(1, #name + 1) == name .. " " then
            return name, rest:sub(#name + 2)
        end
    end
    return nil, nil
end

-- Used by the natural-language relay trigger (NaturalLanguageCommand.lua's
-- tryRelaySend): unlike ns.RelayMatchTrustedName below, this NEVER falls back to a blind
-- single-word split - a false "name" guessed out of an ordinary sentence (e.g. "tell me our
-- story" splitting to name="me") would try to whisper a nonexistent player instead of safely
-- doing nothing. Only ever returns a match that is a REAL trusted contact.
--
-- matchTrustedPrefix
-- compares case-SENSITIVELY, which is exactly right for the player-TYPED /sophierelay send
-- command (a typo'd case there is the player's own mistake to notice), but wrong for a natural
-- sentence - "tell jane doe hello" (ordinary lowercase typing) would never match a contact
-- stored as "Jane Doe", silently falling through to AI chat with no explanation, the exact
-- original symptom this whole feature exists to fix. Matches case-INSENSITIVELY here while still
-- returning the contact's real stored-case name (needed for the actual whisper target) and the
-- remainder sliced from the ORIGINAL (not lowercased) text, so the player's own message casing
-- survives untouched.
function ns.RelayMatchTrustedNameStrict(rest)
    local relay = store()
    if not relay then return nil, nil end
    rest = rest or ""
    local loweredRest = rest:lower()
    local names = {}
    for name in pairs(relay.trusted) do names[#names + 1] = name end
    table.sort(names, function(a, b) return #a > #b end)
    for _, name in ipairs(names) do
        local loweredName = name:lower()
        if loweredRest == loweredName then return name, "" end
        if loweredRest:sub(1, #loweredName + 1) == loweredName .. " " then
            return name, rest:sub(#loweredName + 2)
        end
    end
    return nil, nil
end

-- Same longest-trusted-whole-word-prefix matching `send` uses, exposed for other feature files
-- (e.g. "watchah <trusted friend> <item name>") that need to parse a trusted name out of free text
-- the same correct way, without reimplementing it. Falls back to a plain single-word split only
-- when nothing trusted matches, same honest-failure behavior as `send`.
function ns.RelayMatchTrustedName(rest)
    local name, remainder = matchTrustedPrefix(rest)
    if name then return name, remainder end
    return (rest or ""):match("^(%S+)%s+(.*)$")
end

local function requestRelay(input)
    local word, rest = (input or ""):match("^%s*(%S*)%s*(.-)$")
    word = (word or ""):lower()
    if word == "add" then addTrusted(rest); return end
    if word == "remove" then removeTrusted(rest); return end
    if word == "list" then
        local names = listTrusted()
        print("|cff66ccffSophie:|r trusted relay contacts: " .. (#names > 0 and table.concat(names, ", ") or "none yet"))
        return
    end
    if word == "send" then
        local name, message = matchTrustedPrefix(rest)
        if not name then
            name, message = rest:match("^(%S+)%s+(.*)$")
        end
        sendRelay(name, message)
        return
    end
    if word == "sendparty" then
        sendRelayParty(rest)
        return
    end
    local custom = word ~= "" and commands[word]
    if custom then custom(rest); return end
    print("|cff66ccffSophie:|r usage: /sophierelay add|remove|list|send <name> [message]|sendparty [message]")
end

SLASH_SOPHIERELAY1 = "/sophierelay"
SlashCmdList.SOPHIERELAY = function(input) pcall(requestRelay, input) end

if type(ns.StatusProviders) == "table" then
    table.insert(ns.StatusProviders, function()
        return string.format("Sophie relay (EXPERIMENTAL, will be replaced): %s | trusted contacts: %d | transport: whisper or party/raid",
            tostring(ns.FeatureEnabled("sophieRelay")), #listTrusted())
    end)
end

-- this slash command's SlashCmdList handler
-- existed but the required SLASH_SOPHIERELAYDEBUG1 global was never set, so WoW never
-- recognized `/sophierelaydebug` as a real command at all ("Type '/help' for a listing of a
-- few commands" - WoW's own unknown-command message). Every other slash command in this file
-- correctly pairs a SLASH_x1 assignment with its SlashCmdList entry; this one was simply missed.
SLASH_SOPHIERELAYDEBUG1 = "/sophierelaydebug"
SlashCmdList.SOPHIERELAYDEBUG = function()
    local verbs = {}
    for verb in pairs(commands) do verbs[#verbs + 1] = verb end
    table.sort(verbs)
    print(string.format("|cff66ccffSophie (relay debug):|r feature=%s transport=whisper-or-party-raid trustedContacts=%d extraCommands=%s",
        tostring(ns.FeatureEnabled("sophieRelay")), #listTrusted(), #verbs > 0 and table.concat(verbs, ",") or "none"))
end
