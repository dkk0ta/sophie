-- Sophie (Qwen build) - Core bootstrap, outbound pixel-grid driver, slash command.
-- Original code. No Witchcraft/Geraldlol dependency of any kind.

local _, ns = ...

SophieDB = SophieDB or {}

local Codec = nil -- set in ADDON_LOADED, once PixelCodec.lua has run
local gridFrame = nil
local cellTextures = {}

local CELL_PX = 6
local PAD_PX = 4
local GRID_SIZE = 8

-- Several automatic "first thing after login" features (companion origin story, welcome-back)
-- firing within 8-20 real seconds of login reads as too fast - often still mid-addon-load/
-- settling, and jarring rather than a companion actually noticing the player. Shared so every
-- such feature uses the same number instead of each picking its own - kept in sync by hand across
-- files the same way this project already does for other cross-file numeric constants (e.g. the
-- voice/text delivery delay).
ns.LOGIN_FIRST_SPEAK_DELAY_SECONDS = 90

-- GitHub Releases is the one real download location for the packaged exe (CurseForge can only
-- host the addon's Lua, not the Node/Ollama bridge installer) - the CurseForge listing itself
-- links back here for the bridge. Deliberately a single named constant, not inlined below, so
-- there is exactly one place to edit if the repo ever moves.
ns.BRIDGE_DOWNLOAD_URL = "https://github.com/dkk0ta/sophie/releases"

local outbox = {
  sequence = 0,
  chunks = nil,     -- array of byte-arrays for the current message
  chunkIndex = 1,
  lastSwitch = 0,
  sinceSent = 0,    -- seconds since SendMessage was last called
}

local CHUNK_DISPLAY_SECONDS = 0.15

-- Without this, the outbound grid would keep showing the last message's content FOREVER after it
-- was sent - there was no concept of "this has definitely been seen, go idle." That meant
-- restarting the bridge mid-session would immediately re-decode whatever was still on screen and
-- treat it as a brand-new question, generating an unwanted duplicate reply. Fixed by reverting to
-- the idle frame a few seconds after sending - comfortably longer than the bridge's slowest
-- realistic poll interval, so it's virtually guaranteed to have been seen and handled by then.
local MESSAGE_DISPLAY_SECONDS = 5

local function CreatePixelGrid()
  gridFrame = CreateFrame("Frame", "SophiePixelGrid", UIParent)
  gridFrame:SetFrameStrata("TOOLTIP")
  gridFrame:SetSize(GRID_SIZE * CELL_PX, GRID_SIZE * CELL_PX)
  gridFrame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", PAD_PX, -PAD_PX)

  for row = 0, GRID_SIZE - 1 do
    for col = 0, GRID_SIZE - 1 do
      local index = row * GRID_SIZE + col + 1
      local tex = gridFrame:CreateTexture(nil, "OVERLAY")
      tex:SetSize(CELL_PX, CELL_PX)
      tex:SetPoint("TOPLEFT", gridFrame, "TOPLEFT", col * CELL_PX, -row * CELL_PX)
      tex:SetColorTexture(0, 0, 0, 1)
      cellTextures[index] = tex
    end
  end
end

local function DrawFrame(frameBytes)
  for i = 1, 64 do
    local r, g, b = Codec.ByteToColor(frameBytes[i])
    cellTextures[i]:SetColorTexture(r, g, b, 1)
  end
end

-- Automatic pixel-grid calibration: without it, origin/cellPitch would need to be hand-measured
-- once, live, for this one machine's exact resolution/UI-scale, and a different setup would need
-- the same manual re-measurement to work at all. Solved by having the addon draw 4 pure-BLUE
-- corner markers:
-- Codec.ByteToColor's blue channel is ALWAYS 0 for any real data frame (see PixelCodec.lua), so a
-- pure-blue pixel can never be confused with real message content - the bridge can scan for it
-- completely unambiguously. From the 4 markers' real on-screen positions it can compute the exact
-- origin and cell pitch directly (see bridge/src/calibrate.js), no hand-measurement needed.
local CALIBRATION_SECONDS = 30
local calibrating = false
local calibrationTimer = nil

local function CellIndex(row, col)
  return row * GRID_SIZE + col + 1
end

local function DrawCalibrationPattern()
  for i = 1, GRID_SIZE * GRID_SIZE do
    cellTextures[i]:SetColorTexture(0, 0, 0, 1)
  end
  local corners = {
    CellIndex(0, 0),
    CellIndex(0, GRID_SIZE - 1),
    CellIndex(GRID_SIZE - 1, 0),
    CellIndex(GRID_SIZE - 1, GRID_SIZE - 1),
  }
  for _, index in ipairs(corners) do
    cellTextures[index]:SetColorTexture(0, 0, 1, 1) -- pure blue - see note above
  end
end

local function StartCalibration()
  calibrating = true
  DrawCalibrationPattern()
  if calibrationTimer then
    calibrationTimer:Cancel()
  end
  calibrationTimer = C_Timer.NewTimer(CALIBRATION_SECONDS, function()
    calibrationTimer = nil
    calibrating = false
  end)
  print("|cff66ccffSophie:|r Calibration pattern shown for " .. CALIBRATION_SECONDS ..
    "s - run the bridge's calibration step now (node installer/calibrate.js).")
end

-- Call this every OnUpdate tick; advances through the current message's chunks,
-- or draws the idle frame if there's nothing queued.
local function PumpOutbox(elapsed)
  if calibrating then
    return -- pattern stays frozen on screen for the bridge to find; see StartCalibration
  end
  if not outbox.chunks then
    DrawFrame(Codec.BuildIdleFrame())
    return
  end

  outbox.sinceSent = outbox.sinceSent + elapsed
  if outbox.sinceSent >= MESSAGE_DISPLAY_SECONDS then
    outbox.chunks = nil -- revert to idle; see MESSAGE_DISPLAY_SECONDS note above
    DrawFrame(Codec.BuildIdleFrame())
    return
  end

  outbox.lastSwitch = outbox.lastSwitch + elapsed
  if outbox.lastSwitch >= CHUNK_DISPLAY_SECONDS then
    outbox.lastSwitch = 0
    outbox.chunkIndex = outbox.chunkIndex + 1
    if outbox.chunkIndex > #outbox.chunks then
      -- Finished showing every chunk at least once this cycle; keep looping until
      -- SendMessage() replaces outbox.chunks with the next question (or nil).
      outbox.chunkIndex = 1
    end
  end

  local payload = outbox.chunks[outbox.chunkIndex]
  local frame = Codec.BuildFrame(outbox.sequence, outbox.chunkIndex - 1, #outbox.chunks, payload)
  DrawFrame(frame)
end

-- Queues a new outbound message. Bumps the sequence number so the bridge treats
-- this as genuinely new, even if the text happens to repeat a previous question.
--
-- outbox.sequence used to start at 0 on
-- every file load, meaning it restarted from small numbers (1, 2, 3...) after every single
-- /reload. The bridge's "have I already handled this sequence" memory lives for its whole
-- process lifetime, not scoped to one addon-load generation - so after a few reloads during
-- testing, a BRAND NEW message could get the same sequence number as an old one the bridge
-- already handled, and get silently ignored as a duplicate. Same bug class as this project's
-- recurring "assumed fresh state on reload, should only reset on fresh login" mistake. Fixed by
-- persisting the counter in SavedVariables so it only resets at a genuine new login, not /reload.
-- Without this, there would be no feedback at all if the bridge never responded - the player
-- would just see "(thinking...)" forever with no clue whether the bridge crashed, isn't running,
-- or is just slow. Not a strict per-question correlation (the bridge's reply sequence numbers
-- aren't tied to the original question's), just a simple "did any reply arrive since I last asked
-- something" flag - good enough for the common one-question-at-a-time usage pattern.
--
-- This timeout does not need to cover a worst-case SWEEP across the whole slot pool: the reply
-- slot is `sequence + 1`, a pure function both sides compute independently, so SlotWatcher.lua
-- checks exactly ONE known slot, never a sweep across SLOT_COUNT. It only needs to cover a REAL
-- round trip (screen capture + Ollama generation + delivery).
local REPLY_TIMEOUT_SECONDS = 60
local waitingForReply = false

-- Must match bridge/src/main.js's own SLOT_COUNT/GROUP_SIZE exactly - both sides compute this
-- independently from data they already share, no coordination needed.
-- 300, with GROUP_SIZE (see SlotWatcher.lua's own header note for
-- the full redesign story): a bridge.log usage audit found the worst real continuous session
-- was well under 100 questions, so a 100-question-per-login capacity (SLOT_COUNT / GROUP_SIZE) has comfortable
-- margin while being small enough to meaningfully speed up /reload's addon-folder scan and the
-- addon-sync step.
local SLOT_COUNT = 300
local GROUP_SIZE = 3
-- Returns the GROUP_SIZE slot numbers reserved for this question's reply (not just one) - lets
-- SlotWatcher.lua make several staggered delivery attempts instead of a single guessed-delay
-- one-shot. See SlotWatcher.lua's own header for why a single slot can't simply be retried.
local function SlotGroupForSequence(sequence)
  local groupCount = SLOT_COUNT / GROUP_SIZE
  local groupIndex = sequence % groupCount
  local base = groupIndex * GROUP_SIZE
  local slots = {}
  for i = 1, GROUP_SIZE do
    slots[i] = base + i
  end
  return slots
end

-- `isAutomatic`, optional: see Sophie_Ask's own note above.
local function SendMessage(text, isAutomatic)
  -- Sequence wraps at 65536, matching the wire protocol's sequence field (see PixelCodec.lua) -
  -- wide enough that the modulo-1000 slot number collides rarely across a long session. The slot
  -- pool itself (SLOT_COUNT) is still finite and pre-created (see SlotWatcher.lua's redesign
  -- history for why new folders mid-session are not viable on this client), so slot reuse across
  -- a long enough login is still possible, just rare.
  outbox.sequence = (outbox.sequence + 1) % 65536
  SophieDB.lastSequence = outbox.sequence
  -- A genuine PER-SESSION counter, never persisted, for SlotWatcher.lua's `/sophieslotsdebug` to
  -- compare against the real loaded-slot count. `SophieDB.lastSequence` just above does NOT serve
  -- this purpose - it's written every question and never reset, so it's a LIFETIME total across
  -- every login this character has ever had. This field resets to nil (then starts counting from
  -- 1) every time this addon's Lua environment loads fresh - exactly the same scope
  -- IsAddOnLoaded's own loaded-state has, which is what actually needs comparing against.
  ns.sessionQuestionsSent = (ns.sessionQuestionsSent or 0) + 1
  -- tags every outbound question with this character's identity so the bridge
  -- can keep real per-character conversation history (history.js) without ever re-sending that
  -- history back over this same slow pixel channel - only this short tag crosses it, once, per
  -- question. main.js's parseCharacterTag strips it before the model or the player ever sees it.
  -- Falls back to "unknown" if CharacterStore.lua's key somehow isn't available yet (never
  -- expected at the point a player can actually type something) rather than sending no tag at
  -- all, which main.js would otherwise read as "no history available" - a safe, honest default.
  local charKey = (type(ns.CharacterKey) == "function" and ns.CharacterKey()) or "unknown"
  -- an automatic/ambient feature's own engineered prompt
  -- (zone overviews, death-reaction flavor text, quest-lore commentary, etc. - anything sent via
  -- ns.EnqueueAutomaticAsk, never something the player typed) is now tagged the same way the
  -- character identity already is, so main.js's history.js can skip recording it as a real
  -- conversation turn. Omitted entirely (not even an empty tag) for a normal manual ask, so the
  -- wire format is unchanged for the overwhelmingly common case.
  local autoTag = isAutomatic and "[[sophieauto:1]]" or ""
  outbox.chunks = Codec.ChunkMessage(string.format("[[sophiechar:%s]]%s%s", charKey, autoTag, text))
  outbox.chunkIndex = 1
  outbox.lastSwitch = 0
  outbox.sinceSent = 0

  -- the
  -- slot-watcher used to poll continuously forever regardless of activity, which confirmed live
  -- to eventually exhaust WoW's sound engine entirely (broke the player's actual game audio, not
  -- just our own detection). Fixed by making polling event-driven: only actively poll for a
  -- limited window after a question is actually sent, not nonstop from login to logout.
  --
  -- passes the exact slot this question's
  -- reply will land in - computed here, the one place that already owns outbox.sequence, rather
  -- than SlotWatcher.lua maintaining its own independent position. SlotWatcher.lua no longer polls
  -- at all - it just schedules one delivery attempt after a fixed delay (see its own header note
  -- for why a real "ready" signal isn't possible on this client).
  if Sophie_StartSlotPolling then
    -- detects the SAME `[[sophiethink:1]]` marker main.js strips before the
    -- model ever sees it (still present in `text` here, before any tagging/stripping) - see
    -- SlotWatcher.lua's own MIN_DELAY_BEFORE_ATTEMPT_SECONDS note for the real measured latency
    -- data behind why this category needs a longer delivery-attempt delay than normal questions.
    local usesThinkingMode = text:find("%[%[sophiethink:1%]%]") ~= nil
    -- Reuses the EXISTING opt-in `/sophiedebug timing` toggle (see Sophie_OnReplyChunk's own note
    -- below) rather than a new debug command or SavedVariable, for comparing send time, bridge
    -- write time (already in bridge.log), attempt time, and whether the reply actually landed -
    -- this is the "send time" half of that. Zero behavior change when the toggle is off.
    if SophieDB.voiceSyncTimingDebug then
      -- Delay value itself is NOT duplicated here - SlotWatcher.lua's own matching debug print
      -- (ConsumeSlot) reports the real delay it used, since it's the single owner of those
      -- constants; printing a second, easy-to-drift copy here would risk the two silently
      -- disagreeing later.
      local slots = SlotGroupForSequence(outbox.sequence)
      print(string.format(
        "|cff66ccffSophie (timing):|r question SENT, epoch=%d sequence=%d slots=%d,%d,%d thinkingMode=%s",
        time(), outbox.sequence, slots[1], slots[2], slots[3], tostring(usesThinkingMode)))
    end
    Sophie_StartSlotPolling(SlotGroupForSequence(outbox.sequence), usesThinkingMode, outbox.sequence)
  end

  -- A reply that gets LOST (SlotWatcher.lua's own "ran out of one-time
  -- addon slots" case, or a genuine bridge hang) never calls Sophie_OnReplyChunk, so nothing
  -- ever resets waitingForReply back to false. Without AskQueue.lua checking the flag before calling SendMessage again, a stuck flag would be silently ignored. Since
  -- AskQueue.lua gates every ask on Sophie_IsAskPending(), a single lost reply
  -- permanently wedged every future question behind it (confirmed live: status stayed "one in
  -- flight: true" forever, every later question just deferred and never actually sent). The
  -- 45s timeout below used to only PRINT a warning - it now actually clears the flag too, so the
  -- gate self-heals instead of staying stuck for the rest of the login. Guarded by comparing
  -- outbox.sequence: if a NEWER question was already sent by the time this old timer fires, this
  -- must NOT clear ITS pending flag - only reset when this timer's own question is still the
  -- current one.
  local mySequence = outbox.sequence
  waitingForReply = true
  C_Timer.After(REPLY_TIMEOUT_SECONDS, function()
    if waitingForReply and outbox.sequence == mySequence then
      waitingForReply = false
      print("|cff66ccffSophie:|r (no response after " .. REPLY_TIMEOUT_SECONDS .. "s - is the bridge running?)")
      if ns.RecordAskFailure then ns.RecordAskFailure() end
      ns.MaybeShowBridgeMissingPopup()
    end
  end)
end

-- a brand-new player who has never installed the
-- companion program at all gets nothing today but one easy-to-miss chat line on the FIRST timeout,
-- then the same line repeated every automatic retry - not remotely "can't miss" for someone who
-- doesn't know a second program is even expected. Shows one hard-to-miss popup with a copyable
-- download link, but ONLY the first time this ever happens for THIS account, and never again once
-- ns.RecordAskSuccess (AskQueue.lua) proves the bridge has worked at least once - an account whose
-- bridge already works shouldn't get nagged over one later blip.
local shownBridgeMissingPopupThisSession = false
function ns.MaybeShowBridgeMissingPopup()
  if shownBridgeMissingPopupThisSession then return end
  if SophieDB.everReceivedBridgeReply then return end
  shownBridgeMissingPopupThisSession = true
  StaticPopup_Show("SOPHIE_BRIDGE_MISSING")
end

-- Blizzard UI only, never chat, and
-- spell out each step rather than assuming "copy this link" is self-explanatory to someone who
-- has never done this before.
StaticPopupDialogs["SOPHIE_BRIDGE_MISSING"] = {
  text = "|cffffd200Sophie needs one more step to work.|r\n\n"
    .. "Sophie's AI runs locally on YOUR computer, not a paid service in the cloud - that's what "
    .. "makes her free, with no account, subscription or API key needed. The tradeoff: that AI has "
    .. "to actually run somewhere, so a small helper program needs to run on your computer "
    .. "(separate from WoW itself) for her to think and reply at all.\n\n"
    .. "To be fully upfront about what that installs - two well-known, free, open-source "
    .. "projects, nothing custom or hidden:\n"
    .. "  - |cff33ff99Ollama|r (ollama.com) - runs AI models locally. Always grabs its latest "
    .. "stable release.\n"
    .. "  - |cff33ff99Qwen|r, an open AI model from Alibaba - either the 8B or 1.5B size, chosen "
    .. "automatically based on your computer's RAM/CPU so it actually runs well.\n\n"
    .. "It only takes a minute, once:\n\n"
    .. "1. Copy the link below (it's already selected - just press Ctrl+C).\n"
    .. "2. Open your web browser and paste it into the address bar.\n"
    .. "3. Download the file and double-click it to run it.\n"
    .. "4. Come back to WoW - Sophie will start working within a minute, no restart needed.\n\n"
    .. "Link:",
  button1 = "Got it",
  hasEditBox = true,
  maxLetters = 300,
  editBoxWidth = 350,
  timeout = 0,
  whileDead = true,
  hideOnEscape = true,
  OnShow = function(self)
    local box = self.EditBox or self.editBox
    if not box then return end
    box:SetText(ns.BRIDGE_DOWNLOAD_URL)
    box:HighlightText()
    box:SetFocus()
  end,
  EditBoxOnEnterPressed = function(self)
    local dialog = self.owningDialog or self:GetParent()
    if dialog then
      if type(StaticPopup_Hide) == "function" then StaticPopup_Hide(dialog.which) else dialog:Hide() end
    end
  end,
  EditBoxOnEscapePressed = function(self)
    local dialog = self.owningDialog or self:GetParent()
    if dialog then
      if type(StaticPopup_Hide) == "function" then StaticPopup_Hide(dialog.which) else dialog:Hide() end
    end
  end,
}

-- Gated ask primitive - the one seam every manual slash command and every automatic/ambient
-- feature file goes through (via AskQueue.lua's ns.Ask/ns.EnqueueAutomaticAsk, never this
-- directly), mirroring the original build's witchcraft:Ask(prompt) ok/reason contract so that
-- queue code ports over unchanged. Returns false without touching the outbox at all if a reply
-- is already outstanding - this build's transport is strictly single-question-at-a-time (one
-- pixel grid, one slot-reply channel), so a second concurrent SendMessage would corrupt whichever
-- question is currently in flight, not politely queue behind it.
-- `isAutomatic`, optional (default false/manual): threaded through to SendMessage so the bridge
-- can tell an ambient/automatic feature's own engineered prompt (e.g. DeathFlavorReaction.lua's
-- "your reaction MUST name the actual attack...") apart from something the PLAYER actually typed
-- - see SendMessage's own note on the [[sophieauto:1]] tag below. Without this,
-- conversation history would record EVERY ask identically, so a player's own
-- /sophiehistory show could surface an internal prompt-engineering instruction as if it were
-- something they'd said.
function Sophie_Ask(text, isAutomatic)
  if waitingForReply then
    return false, "Sophie's still waiting on a reply"
  end
  SendMessage(text, isAutomatic)
  return true
end

function Sophie_IsAskPending()
  return waitingForReply
end

-- Called by a freshly-loaded slot addon (see SlotWatcher.lua / docs/PROTOCOL.md section 2.1).
local replyBuffer = {}
function Sophie_OnReplyChunk(text, sequence, chunkIndex, chunkTotal)
  if replyBuffer.sequence ~= sequence then
    replyBuffer = { sequence = sequence, parts = {} }
  end
  replyBuffer.parts[chunkIndex + 1] = text

  local complete = true
  for i = 1, chunkTotal do
    if not replyBuffer.parts[i] then
      complete = false
      break
    end
  end

  -- Real bug, seen live: a question sent right before a /reload (or one whose 45s timeout
  -- already fired, freeing the player to ask something else) can still have its reply land
  -- LATE, on this client's one-shot delivery attempt (see SlotWatcher.lua). Before this check,
  -- ANY completed reply got displayed and recorded as "the" answer, no matter how old - so a
  -- late-arriving reply to an earlier question (e.g. a macro request) could silently overwrite
  -- the bubble/chat with stale content right after asking something completely unrelated (e.g.
  -- "hi"), with no indication anything was wrong. outbox.sequence is always the MOST RECENTLY
  -- SENT question (restored from SophieDB.lastSequence across reload too - see ADDON_LOADED
  -- below), so a completed reply whose sequence doesn't match it is, by definition, an answer to
  -- a question that's no longer the current one - drop it instead of showing it.
  if complete and sequence ~= outbox.sequence then
    replyBuffer = {}
    return
  end

  if complete then
    waitingForReply = false
    if ns.MarkReplySeen then ns.MarkReplySeen() end
    if ns.RecordAskSuccess then ns.RecordAskSuccess() end
    -- exposes which sequence just actually landed, read-only, so
    -- SlotWatcher.lua's ConsumeSlot can report (under the same opt-in timing-debug toggle) whether
    -- its one-shot delivery attempt for a given sequence really did deliver real content or just
    -- ran the idle placeholder - the exact "did Sophie_OnReplyChunk get called" check Codex's
    -- review asked for, without SlotWatcher.lua needing to know anything about replyBuffer's
    -- internals.
    ns.LastCompletedSequence = sequence
    -- Timing instrumentation for diagnosing voice/bubble sync - opt-in only
    -- (SophieDB.voiceSyncTimingDebug, toggled via /sophiedebug timing) so an ordinary session's
    -- chat isn't spammed. `time()` returns whole-second Unix epoch time - the SAME OS clock the
    -- bridge's own Date.now() uses (same PC), so this number is directly comparable to a
    -- bridge.log "voice timing" line's playbackStartAt (divide by 1000) without any new
    -- addon->bridge channel - cross-referencing the two tells a live session the real
    -- direction/size of any voice/bubble gap.
    if SophieDB.voiceSyncTimingDebug then
      print("|cff66ccffSophie (timing):|r bubble about to show, epoch=" .. time() .. " (sequence=" .. sequence .. ")")
    end
    local fullText = table.concat(replyBuffer.parts, "", 1, chunkTotal)
    -- The bridge's system prompt asks the model to prefix every reply with "[[mood]]" - a plain
    -- text convention, not a new wire-protocol field, so CompanionSprite.lua's mood-driven sprite
    -- needed no changes to slot addressing (see SlotWatcher.lua). Stripped here, the one place
    -- every assembled reply passes through regardless of whether it came from a manual ask or an
    -- automatic/ambient feature, so mood-setting covers both without each of the ~20 automatic
    -- feature files needing their own copy of this logic.
    --
    -- The prompt's documented form is "[[mood:excited]]", but the model reliably writes
    -- "[[excited]]" instead (drops "mood:"). The prompt (qwenClient.js) matches what it actually
    -- produces; this still tries the old longer form FIRST as a harmless safety net in case a
    -- future prompt tweak brings it back. Kept in sync by hand with bridge/src/llm/qwenClient.js's
    -- own MOODS array, same convention already used elsewhere in this project for a value that
    -- exists independently on both sides.
    local KNOWN_MOODS = {
      unimpressed = true, happy = true, pouty = true, smug = true, questioning = true,
      shocked = true, angry = true, laughing = true, sleepy = true, bored = true,
      skeptical = true, confused = true,
    }
    local mood, rest = fullText:match("^%[%[mood:(%a+)%]%](.*)$")
    if not mood then
      mood, rest = fullText:match("^%[%[(%a+)%]%](.*)$")
    end
    -- a live screenshot showed "[[bored] You're still asking..."
    -- reaching the bubble with the tag un-stripped - the model wrote an unbalanced single closing
    -- bracket instead of the expected "]]", so the strict %]%] match just above silently failed
    -- and the raw "[[bored]" sat in the visible/spoken text. Bracket-COUNT-tolerant fallback:
    -- still requires the reply to OPEN with one or more "[", a bare word, then one or more "]" -
    -- just doesn't demand exactly two of each like the strict pattern above does. An earlier, UNGATED version of this
    -- fallback had a real problem: an ambient/side comment that genuinely opens with a single-bracketed word (e.g. a
    -- zone name like "[Durotar] is lovely this time of year") got misread as a mood tag and had
    -- its opening word silently eaten, leaving the rest looking like (or literally being) an empty
    -- bubble. Gated against KNOWN_MOODS below for exactly that reason - the strict double-bracket
    -- pattern above stays ungated (the model only ever double-brackets an actual mood attempt, by
    -- its own prompt contract), but this looser one is common enough shape for real content too.
    if not mood then
      local candidate, looseRest = fullText:match("^%[+(%a+)%]+(.*)$")
      if candidate and KNOWN_MOODS[candidate:lower()] then
        mood, rest = candidate:lower(), looseRest
      end
    end
    -- real live screenshots and bridge.log both confirm the model
    -- has drifted to almost ALWAYS dropping the brackets entirely now ("confused  \nSubmarines
    -- are..." with no brackets at all, in the overwhelming majority of recent replies) - neither
    -- bracket pattern above matches any more in practice, so the bare mood word was showing up as
    -- a visible, un-stripped first line of the bubble. Bare-word fallback below, gated strictly
    -- against this known mood list (not ANY leading word) so a genuine reply that happens to start
    -- with one of these 12 words as real content is never mistakenly stripped.
    if not mood then
      local candidate, bareRest = fullText:match("^(%a+)[ \t]*\n(.*)$")
      if candidate and KNOWN_MOODS[candidate:lower()] then
        mood, rest = candidate:lower(), bareRest
      end
    end
    -- the tag used to only be stripped when
    -- CompanionSprite.lua recognized the word as one of the 12 real moods - so a reply tagged
    -- with a synonym the model invented instead of sticking to the given list (e.g. "[[cheerful]]"
    -- instead of "happy") left the raw bracket tag sitting in the visible bubble text. The
    -- system prompt ALWAYS asks for this exact tag shape as the very first thing in every single
    -- reply, so a leading "[[word]]" match is for all practical purposes always an attempted mood
    -- tag, never coincidental unrelated bracketed text - strip it from what's shown/spoken
    -- unconditionally, and separately let SetCompanionMood decide (no-op if unrecognized) whether
    -- it's also a real mood change.
    if mood then
      fullText = rest:match("^%s*(.-)%s*$") -- trim the leading space the tag's own close bracket leaves
      if ns.SetCompanionMood then ns.SetCompanionMood(mood) end
    end
    if Sophie_ShowReply then
      Sophie_ShowReply(fullText)
    else
      print("|cff66ccffSophie:|r " .. fullText)
    end
    replyBuffer = {}
  end
end

-- toggles the opt-in timing print above, routed through DebugDispatcher.lua as
-- `/sophiedebug timing` per this project's "minimize new slash commands" standing rule rather
-- than a dedicated SLASH_ registration.
SlashCmdList.SOPHIETIMINGDEBUG = function()
  SophieDB.voiceSyncTimingDebug = not SophieDB.voiceSyncTimingDebug
  if SophieDB.voiceSyncTimingDebug then
    print("|cff66ccffSophie (timing debug):|r ON - every reply will print a bubble-about-to-show epoch timestamp, to cross-reference against bridge.log's 'voice timing' lines (see CURRENT.md item 1).")
  else
    print("|cff66ccffSophie (timing debug):|r OFF.")
  end
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:SetScript("OnEvent", function(self, event, addonName)
  if addonName == "Sophie" then
    Codec = Sophie_PixelCodec
    -- `lastSequence` is written every question (right above) and never cleared anywhere in this
    -- file, so it survives EVERY login, not just a /reload - a true lifetime total. That's fine
    -- for THIS line's own purpose (picking up where the modulo-65536 counter left off, so two
    -- different logins' messages don't collide on the SAME slot number within one bridge-memory
    -- lifetime) - just don't read it anywhere as "this session's count" (see
    -- ns.sessionQuestionsSent above for that instead).
    outbox.sequence = SophieDB.lastSequence or 0
    CreatePixelGrid()
    self:SetScript("OnUpdate", function(_, elapsed)
      PumpOutbox(elapsed)
    end)
    if Sophie_InitSlotWatcher then
      Sophie_InitSlotWatcher()
    end
  end
end)

-- Bulk enable/disable for this build's main addon + all 400 slot addons, since WoW's AddOn List
-- only offers one GLOBAL Enable All/Disable All (not scoped to a category), even though the
-- Category tag groups them visually. Real fix: do it via the API instead of relying on a UI
-- feature that doesn't exist. Requires a /reload to take effect, same as any AddOn List change.
local function SetAllSophieAddOns(enable)
  local count = C_AddOns.GetNumAddOns()
  local changed = 0
  for i = 1, count do
    local name = C_AddOns.GetAddOnInfo(i)
    if name == "Sophie" or name:match("^SophieSlot%d+$") then
      if enable then
        C_AddOns.EnableAddOn(name)
      else
        C_AddOns.DisableAddOn(name)
      end
      changed = changed + 1
    end
  end
  print(("|cff66ccffSophie:|r %s %d Sophie (Qwen) addon(s). /reload to apply."):format(
    enable and "Enabled" or "Disabled", changed))
  if not enable then
    print("|cff66ccffSophie:|r Note: this also disables THIS addon, so to turn it back on later")
    print("|cff66ccffSophie:|r you'll need to manually recheck \"Sophie\" once in the AddOn")
    print("|cff66ccffSophie:|r List (just 1 box), reload, then run /sophie enableall for the rest.")
  end
end

SLASH_SOPHIE1 = "/sophie"
SlashCmdList["SOPHIE"] = function(msg)
  msg = msg and msg:trim() or ""
  if msg == "" then
    print("|cff66ccffSophie:|r Ask me something - /sophie <question>")
    print("|cff66ccffSophie:|r /sophie lock|unlock - reposition the speech bubble/avatar")
    print("|cff66ccffSophie:|r /sophie threatlock|threatunlock - reposition the threat meter bar")
    print("|cff66ccffSophie:|r /sophie setup      - show the bridge/Ollama setup instructions + download link again")
    print("|cff66ccffSophie:|r /sophie calibrate  - show the bridge where the pixel grid really is")
    print("|cff66ccffSophie:|r /sophie enableall  - enable this whole build in one click (then /reload)")
    print("|cff66ccffSophie:|r /sophie disableall - disable this whole build in one click (then /reload)")
    return
  end
  -- LoreTriviaGame.lua's /sophiequiz leaves a question outstanding - while one is, the next
  -- /sophie message IS the answer, not a new question, so this is checked before even the
  -- lock/calibrate/local-command handling below (answering "status" to a trivia question should
  -- be graded as a literal answer attempt, not accidentally dispatched as that command).
  if type(ns.TriviaAwaitingAnswer) == "function" and ns.TriviaAwaitingAnswer()
      and type(ns.SubmitTriviaAnswer) == "function" then
    ns.SubmitTriviaAnswer(msg)
    return
  end
  -- QuestAdvisor.lua's automatic turn-in offer ("got reward items, want me to compare them?") -
  -- unlike trivia above, this does NOT always consume the next message: only a real yes answers
  -- the offer, anything else just lets the offer quietly expire and the message proceeds normally
  -- below, since the player might be saying something unrelated.
  if type(ns.TryAnswerQuestOffer) == "function" and ns.TryAnswerQuestOffer(msg) then
    return
  end
  local lower = msg:lower()
  if lower == "setup" then
    -- Bypasses ns.MaybeShowBridgeMissingPopup's once-per-account gating (SophieDB.everReceivedBridgeReply /
    -- shownBridgeMissingPopupThisSession) - this is an explicit on-demand request to see it again, not the
    -- automatic first-timeout nag, so it should always show regardless of whether the bridge has ever worked.
    StaticPopup_Show("SOPHIE_BRIDGE_MISSING")
    return
  elseif lower == "calibrate" then
    StartCalibration()
    return
  elseif lower == "enableall" then
    SetAllSophieAddOns(true)
    return
  elseif lower == "disableall" then
    SetAllSophieAddOns(false)
    return
  elseif lower == "lock" then
    if ns.SetBubbleUnlocked then ns.SetBubbleUnlocked(false) end
    return
  elseif lower == "unlock" then
    if ns.SetBubbleUnlocked then ns.SetBubbleUnlocked(true) end
    return
  -- "lock"/"unlock" silently toggling the threat meter too, alongside the bubble it's named
  -- after, would be confusing in practice - dedicated subcommands instead.
  elseif lower == "threatlock" then
    if ns.SetThreatMeterUnlocked then ns.SetThreatMeterUnlocked(false) end
    return
  elseif lower == "threatunlock" then
    if ns.SetThreatMeterUnlocked then ns.SetThreatMeterUnlocked(true) end
    return
  end
  -- Tried FIRST, before ever reaching the AI - NaturalLanguageCommand.lua's fast local keyword
  -- match, so an instant action (e.g. "my gold", "where am i") doesn't pay a multi-second AI
  -- round-trip just to run a command that already exists. Falls through to a normal AI ask
  -- untouched if nothing local matched, or if that file isn't loaded yet.
  if ns.TryLocalCommand and ns.TryLocalCommand(msg) then
    return
  end
  -- Enriches a quest-related question with the real quest-log objectives already sitting in
  -- memory, if NaturalLanguageCommand.lua is loaded and the question names a logged quest -
  -- grounds the AI's answer in real data instead of it needing a lookup tool or guessing.
  local outgoing = msg
  if ns.EnrichQuestQuestion then outgoing = ns.EnrichQuestQuestion(outgoing) end
  -- Same idea for PlayerFactIndex.lua's structured fact store - only attaches when the question
  -- actually sounds like it's asking Sophie to recall something about the player, keyword-gated
  -- the same way, so normal prompts stay small.
  if ns.EnrichFactQuestion then outgoing = ns.EnrichFactQuestion(outgoing) end
  -- Same idea for DungeonLookup.lua's real dungeon description/location/level data - only
  -- attaches when the question sounds like it's asking about dungeon LORE (not loot/recommend,
  -- which already have their own dedicated paths) and names a real dungeon. See
  -- EnrichDungeonLoreQuestion's own header note for the real live hallucination this fixes.
  if ns.EnrichDungeonLoreQuestion then outgoing = ns.EnrichDungeonLoreQuestion(outgoing) end
  -- Same idea for GearBisEnrichment.lua's real talent-tab reading - a natural "what's the BIS for
  -- my chest" question never names a spec itself, so attaches the player's own real likely spec
  -- (most-points talent tab) in the same plain "shadow priest"-shaped phrase a player who DID name
  -- it would have typed, letting the bridge's existing wowtbc.gg BiS grounding fire without a
  -- dedicated command. See that file's own header note for the real gap this closes.
  if ns.EnrichGearBisQuestion then outgoing = ns.EnrichGearBisQuestion(outgoing) end
  -- Routed through ns.Ask (AskQueue.lua) rather than SendMessage directly, once that file has
  -- loaded - same single-flight gate automatic/ambient features share, so a manual question never
  -- silently corrupts an in-flight automatic one or vice versa (the exact bug class the original
  -- build hit live before its ask-gate existed - see Sophie.lua's own history on this). Falls back
  -- to the ungated primitive only if AskQueue.lua somehow isn't loaded yet.
  local ok, reason
  if ns.Ask then
    ok, reason = ns.Ask(outgoing)
  else
    ok, reason = Sophie_Ask(outgoing)
  end
  if ok then
    -- Gated the same as every other reply/notice print (db().toastChat) - the user wants the
    -- "Also show notices in chat" box to mean NO Sophie chat text at all when unchecked, not just
    -- the final reply.
    if SophieDB and SophieDB.toastChat then
      print("|cff66ccffSophie:|r (thinking...)")
    end
  else
    print("|cff66ccffSophie:|r " .. tostring(reason))
  end
end
