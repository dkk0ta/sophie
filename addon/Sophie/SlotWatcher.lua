-- Sophie (Qwen build) - Inbound reply slot watcher (bridge -> addon).
-- Original code implementing docs/PROTOCOL.md section 2. No Witchcraft/Geraldlol dependency.
local _, ns = ... -- needed for ns.sessionQuestionsSent (see SOPHIESLOTSDEBUG below)

-- Reply delivery design and why it's shaped this way:
--
-- A brand-new addon folder per reply (never reused) doesn't work: WoW only rescans the AddOns
-- directory during an actual /reload - a plain relog does NOT discover a folder created since the
-- client's last rescan, no matter how long you wait. A bridge cannot make the player /reload after
-- every question, so every reply must be addressed by a name that already existed at the player's
-- LAST /reload - a pre-created pool (slotPool.js's SLOT_COUNT).
--
-- This file does not use ready.wav/PlaySoundFile as a "reply is ready" signal: PlaySoundFile on
-- this client only checks whether a file EXISTS, never whether its content is valid - so it
-- returns `true` for every slot from the moment it's first created, regardless of whether the
-- bridge had written anything. There is no reliable "has the bridge's real answer landed yet"
-- signal available through any Lua-sandboxed file API on this client.
--
-- The real consequence of that: C_AddOns.LoadAddOn on a given slot name is "destiny-determining" -
-- it executes WHATEVER Payload.lua currently holds at the exact moment it's called, and can never
-- be called again for that name this login, succeed or fail. There is no way to "peek" at
-- readiness without risking permanently burning the slot on stale idle content. So this file makes
-- exactly ONE scheduled attempt per question, after a fixed minimum delay generous enough to make
-- that one attempt very likely to land on the real answer - not a sweep, not a poll loop, just a
-- single C_Timer.After. Getting this delay WRONG in the eager direction silently loses that one
-- reply forever (text-only - voice still plays, independently, bridge-side); getting it wrong in
-- the cautious direction only costs the player a few extra seconds of waiting. Lean generous.
--
-- SLOT_COUNT/GROUP_SIZE must match Core.lua's SLOT_COUNT/GROUP_SIZE and bridge/src/slotPool.js's
-- SLOT_COUNT/GROUP_SIZE exactly.
local SLOT_COUNT = 300
local GROUP_SIZE = 3
local SLOT_NAME_FORMAT = "SophieSlot%04d"

-- A single-slot-per-question design (one guessed delay, one scheduled attempt) means a reply
-- slower than the guess is lost for good, since `LoadAddOn` can never be safely retried against
-- the SAME slot (see this file's own header note above - it's destiny-determining, not a "peek").
-- The fix: reserve a GROUP of GROUP_SIZE slots per question (Core.lua's SlotGroupForSequence)
-- instead of one, and make GROUP_SIZE staggered attempts, each against a DIFFERENT, still-fresh
-- slot in that question's own group - never the same slot twice.
-- The bridge writes the SAME finished answer into every slot in the group (it can't know in
-- advance which attempt will land), so ConsumeSlot below also gained a real correctness guard:
-- skip entirely (no LoadAddOn call at all) if an EARLIER attempt in this same group already
-- delivered this exact sequence (via Core.lua's ns.LastCompletedSequence) - without that guard, a
-- later attempt would re-run Sophie_OnReplyChunk a second time for an already-displayed reply,
-- a real duplicate bubble/voice trigger, not just a wasted slot.
--
-- Two delay tables (not one shared schedule) because `[[sophiethink:1]]`-tagged questions run
-- measurably slower across the board (Qwen's own reasoning step adds real time), not just in rare
-- outliers - starting the FIRST attempt as late as that category typically needs avoids wasting an
-- attempt on a near-certain miss every single time. Numbers are real-latency-informed, not
-- arbitrary: a bridge.log audit (334 samples) found ordinary questions maxed at 14.5s and
-- thinking-tagged questions maxed at 21s - both tables' LAST attempt leaves real margin above its
-- own category's observed max (30s vs 14.5s; 38s vs 21s), while the EARLIER attempts give the
-- common fast case a chance to land well before that.
local NORMAL_ATTEMPT_DELAYS_SECONDS = { 12, 20, 30 }
local THINKING_ATTEMPT_DELAYS_SECONDS = { 20, 28, 38 }

local function SlotFolderName(n)
  return string.format(SLOT_NAME_FORMAT, n)
end

-- WoW does NOT auto-enable a
-- freshly-discovered addon folder; it sits disabled until something enables it. EnableAddOn
-- immediately before LoadAddOn makes LoadAddOn succeed and actually execute the slot's
-- Payload.lua, no relog/reload needed for an ALREADY-POOL-CREATED slot like this one.
-- `expectedSequence` (optional) + the opt-in SophieDB.voiceSyncTimingDebug toggle together
-- give a live repro for delivery timing: attempt time, outcome, and (via ns.LastCompletedSequence,
-- set by Core.lua's Sophie_OnReplyChunk) whether this exact question's real content had
-- already landed by the time this one-shot attempt fired, vs. the slot still being idle.
-- Cross-reference against bridge.log's own "writing reply to slot" epoch timestamp to see the real
-- ordering. Purely additional prints - no change to delivery behavior itself, on or off.
local function ConsumeSlot(n, expectedSequence)
  local slotName = SlotFolderName(n)
  local debugOn = SophieDB and SophieDB.voiceSyncTimingDebug
  if debugOn then
    print(string.format(
      "|cff66ccffSophie (timing):|r delivery ATTEMPT firing, epoch=%d sequence=%s slot=%d",
      time(), tostring(expectedSequence), n))
  end
  -- Real correctness guard, not just a slot-saving nicety: an EARLIER, faster attempt in this
  -- same question's group may have already delivered
  -- the real answer. The bridge writes that same answer into every slot in the group (it can't
  -- know in advance which attempt will land), so without this check a later attempt would call
  -- LoadAddOn on a slot that ALSO holds real content and re-run Sophie_OnReplyChunk a second
  -- time for an already-displayed reply - a genuine duplicate bubble/voice trigger.
  -- ns.LastCompletedSequence (set by Core.lua's Sophie_OnReplyChunk) is the single source of
  -- truth for "which sequence last actually completed," already relied on by this file's own
  -- timing-debug print below.
  if expectedSequence and ns.LastCompletedSequence == expectedSequence then
    if debugOn then
      print(string.format(
        "|cff66ccffSophie (timing):|r delivery ATTEMPT skipped, epoch=%d sequence=%s slot=%d -> already delivered by an earlier attempt in this group",
        time(), tostring(expectedSequence), n))
    end
    return
  end
  -- An already-loaded slot here means this exact slot number was already used earlier THIS LOGIN
  -- (sequence wrapped all the way around SLOT_COUNT) - a real, honest "you've sent SLOT_COUNT
  -- questions this login" exhaustion. A full relog (not /reload) resets capacity.
  if C_AddOns.IsAddOnLoaded(slotName) then
    print("|cff66ccffSophie:|r (a reply was lost - ran out of one-time addon slots for this play session. A full relog - not just /reload - resets capacity.)")
    return
  end
  C_AddOns.EnableAddOn(slotName)
  local loaded, reason = C_AddOns.LoadAddOn(slotName)
  if not loaded then
    print("|cff66ccffSophie:|r (a reply could not be delivered - LoadAddOn failed for " .. slotName .. ", reason=" .. tostring(reason) .. ")")
    return
  end
  -- Payload.lua's own top-level code already called Sophie_OnReplyChunk by this point, if the
  -- bridge's real answer had landed by now - otherwise this just silently ran the idle placeholder
  -- (no code at all), and the reply is lost. Core.lua's own REPLY_TIMEOUT_SECONDS is what tells the
  -- player that happened, not this file.
  if debugOn then
    local delivered = expectedSequence ~= nil and ns.LastCompletedSequence == expectedSequence
    print(string.format(
      "|cff66ccffSophie (timing):|r delivery ATTEMPT result, epoch=%d sequence=%s slot=%d -> %s",
      time(), tostring(expectedSequence), n, delivered and "SUCCESS (real content landed)" or "MISS (slot was still idle)"))
  end
  C_Timer.After(0, function() C_AddOns.DisableAddOn(slotName) end)
end

-- Called by Core.lua's SendMessage() every time the player actually asks a question, with the
-- GROUP_SIZE slot numbers this question's reply group occupies (Core.lua already owns
-- outbox.sequence, so the addressing formula lives in exactly one place - SlotGroupForSequence).
-- Schedules GROUP_SIZE staggered delivery attempts, one per slot in the group, and nothing else.
-- `useThinkingDelay` (optional, default false): Core.lua passes true when the outgoing question
-- text itself carries the `[[sophiethink:1]]` marker - see THINKING_ATTEMPT_DELAYS_SECONDS's own
-- note above for why that category needs a later-shifted schedule. `expectedSequence`
-- (optional): purely for the timing-debug prints and ConsumeSlot's already-delivered guard, never
-- affects WHICH slots are attempted.
function Sophie_StartSlotPolling(expectedSlots, useThinkingDelay, expectedSequence)
  local delays = useThinkingDelay and THINKING_ATTEMPT_DELAYS_SECONDS or NORMAL_ATTEMPT_DELAYS_SECONDS
  for i = 1, GROUP_SIZE do
    local slotN = expectedSlots[i]
    local delay = delays[i]
    if SophieDB and SophieDB.voiceSyncTimingDebug then
      print(string.format(
        "|cff66ccffSophie (timing):|r delivery SCHEDULED, epoch=%d sequence=%s slot=%d delay=%ds (attempt %d/%d)",
        time(), tostring(expectedSequence), slotN, delay, i, GROUP_SIZE))
    end
    C_Timer.After(delay, function()
      ConsumeSlot(slotN, expectedSequence)
    end)
  end
end

-- Kept for backward compatibility with anything that still calls this at load time; this file no
-- longer runs a per-frame watcher at all, so there is nothing to initialize.
function Sophie_InitSlotWatcher()
end

-- Diagnostic for the "all N slots show loaded" scenario: ConsumeSlot above depends on
-- IsAddOnLoaded(slotName) being an honest signal (an already-loaded slot is treated as "used
-- earlier this login," never re-attempted) - if slots were ever loaded without a real question
-- behind them, this command is how you'd see it: a high loaded count right after a fresh login,
-- before any real question has been asked yet.
--
-- The comparison can't use the player's own recollection of "how many questions have I asked" -
-- too unreliable - nor `SophieDB.lastSequence`, which is written every question and never
-- reset, making it a LIFETIME total across every login this character has ever had, not a
-- per-login count. Core.lua instead maintains `ns.sessionQuestionsSent`, a plain non-persisted
-- counter that starts fresh every time this addon's Lua environment loads - the actual right
-- comparison.
--
-- Because of the group-of-3 slot design, neither "exactly 1 slot consumed per question" nor
-- "loaded slots form one contiguous run" holds as a healthy-state check any more: thanks to
-- ConsumeSlot's already-delivered guard, a question now consumes anywhere from 1 (answered before
-- its first attempt fires) to GROUP_SIZE (answered too slowly for every attempt but the last)
-- slots - a genuinely variable number depending on real LLM latency - and a question that
-- resolves fast only consumes the FIRST slot of its 3-slot block, leaving the other two idle in
-- between, which is normal, not scattered. So this compares loadedCount against a RANGE
-- (realQuestionsAsked to realQuestionsAsked * GROUP_SIZE) instead of one exact number, with no
-- contiguity check - contiguity no longer means anything under this addressing scheme.
SLASH_SOPHIESLOTSDEBUG1 = "/sophieslotsdebug"
SlashCmdList.SOPHIESLOTSDEBUG = function()
  local loadedCount = 0
  for n = 1, SLOT_COUNT do
    if C_AddOns.IsAddOnLoaded(SlotFolderName(n)) then
      loadedCount = loadedCount + 1
    end
  end
  local realQuestionsAsked = (ns and ns.sessionQuestionsSent) or 0
  local groupCount = SLOT_COUNT / GROUP_SIZE
  -- Slot numbers only wrap back around past groupCount real questions in one login (see
  -- SlotGroupForSequence's modulo in Core.lua) - past that point the range below is no longer a
  -- meaningful bound, so it's skipped rather than risking a false "mismatch" on an honestly
  -- wrapped-around session.
  local wrapped = realQuestionsAsked > groupCount
  local minExpected = math.min(realQuestionsAsked, SLOT_COUNT)
  local maxExpected = math.min(realQuestionsAsked * GROUP_SIZE, SLOT_COUNT)

  print(string.format(
    "|cff66ccffSophie (slot check):|r %d/%d reply slots report loaded=true. Real questions asked THIS SESSION (not a lifetime total): %d.",
    loadedCount, SLOT_COUNT, realQuestionsAsked
  ))

  if loadedCount == 0 and realQuestionsAsked == 0 then
    print("|cff66ccffSophie:|r none loaded, none asked - healthy, matches a fresh login.")
  elseif not wrapped and loadedCount > maxExpected then
    print(string.format(
      "|cff66ccffSophie:|r MORE slots report loaded (%d) than possible even if every one of %d real questions needed all %d attempts (%d) - something is marking slots loaded without a real question behind them.",
      loadedCount, realQuestionsAsked, GROUP_SIZE, maxExpected
    ))
  elseif not wrapped and loadedCount < minExpected then
    print(string.format(
      "|cff66ccffSophie:|r FEWER slots report loaded (%d) than the minimum possible for %d real questions (%d, if every one landed on its very first attempt) - either some delivery attempts never actually ran LoadAddOn, or IsAddOnLoaded isn't staying true for an already-consumed slot, which would mean ConsumeSlot's own re-use guard above isn't reliable either.",
      loadedCount, realQuestionsAsked, minExpected
    ))
  else
    print(string.format(
      "|cff66ccffSophie:|r matches real use - honest same-session state.%s",
      wrapped and " (past this login's group capacity, so slot numbers have wrapped - range not checked.)" or ""
    ))
  end
end
