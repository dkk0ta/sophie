local _, ns = ...

-- Shared ask-routing layer. Calls Sophie_Ask() from Core.lua as its transport primitive. Exists
-- to prevent two problems:
--
-- 1. Starvation: several independent automatic/ambient features each firing their own AI question
--    on their own timer, with zero coordination, let a manual question get stuck behind a
--    backlog of automatic ones (or vice versa) once the original build grew past a couple of
--    AI-driven features. Fixed with ONE shared FIFO queue every automatic feature enqueues into
--    instead of asking directly - fair (nobody starves), bounded (never more than one ask in
--    flight at once).
-- 2. Cross-talk: a manual ask and an automatic one both trying to use the single-question-at-a-
--    time transport at once corrupts whichever one is actually in flight (this build's pixel-grid/
--    slot-reply channel has no concept of "two outstanding questions" at all). Fixed by routing
--    EVERY caller, manual or automatic, through the same single-flight gate
--    (Sophie_IsAskPending/Sophie_Ask), so a second ask while one is outstanding always
--    waits rather than silently colliding.

local AUTOMATIC_QUEUE_TIMEOUT = 120   -- give up waiting on one queued ask's reply after this long
local AUTOMATIC_QUEUE_STALE_AFTER = 300 -- a queued ask this old is discarded, not finally answered
-- late (a stale answer to a stale question, read aloud minutes/hours after it stopped mattering,
-- is worse than just never answering it - same lesson the original build paid for live when a
-- long AI outage let a backlog build up and then dumped it all at once on reconnect).

local automaticAskQueue = {}
local deferredManualAsks = {}

-- ~20 automatic/ambient features all queue into automaticAskQueue on their own timers with zero
-- awareness of whether the transport is actually working. drainQueue fires the next queued one
-- the INSTANT the single-flight gate clears - including when it clears via Core.lua's own 100s
-- "no response" timeout, not just via a real reply. If the transport is genuinely broken (bridge
-- down, screen/window moved after a client restart miscalibrating the pixel-capture grid, etc.),
-- every automatic ask in the backlog fails the same way, each taking exactly
-- REPLY_TIMEOUT_SECONDS before the next one fires - a steady drumbeat of "(no response after
-- 100s...)" with the player never having asked anything, which reads as spam. Manual questions
-- are never the problem - only the automatic backlog compounds this way. Fix: track a
-- consecutive-failure streak (Core.lua calls RecordAskFailure/RecordAskSuccess at the real
-- fail/success points) and pause draining the AUTOMATIC queue for a cooldown once it's clear the
-- channel isn't working - manual /sophie questions are untouched by this and always still go
-- through immediately.
--
-- Pausing on the very first failure (CONSECUTIVE_FAILURE_THRESHOLD = 1), for a longer cooldown
-- (AUTOMATIC_PAUSE_SECONDS = 600), trades a slightly higher false-positive-pause rate (one
-- genuinely slow reply could trigger it) for actually stopping the spam the moment the channel
-- shows ANY sign of trouble - a higher threshold would let the queue fire one more automatic ask
-- first (re-arming SlotWatcher.lua's active polling window again, re-triggering ITS OWN "ran out
-- of slots" warning too), which still looks like continuous spam in practice during an exhausted
-- session.
local CONSECUTIVE_FAILURE_THRESHOLD = 1
local AUTOMATIC_PAUSE_SECONDS = 600
local consecutiveFailures = 0
local automaticPausedUntil = 0

-- The failure-pause above only reacts AFTER the transport has already shown trouble - it does
-- nothing to stop a perfectly HEALTHY transport from burning through the whole one-time slot pool
-- just from normal play. Each reply permanently consumes one of SLOT_COUNT (400) addon slots for
-- the rest of this login - a hard WoW client limit (a LoadOnDemand addon's Lua only ever executes
-- once per real login), NOT something any Lua-side trick can undo without a real relog. With ~20
-- automatic/ambient features each firing independently whenever their own trigger condition
-- happens, a single busy multi-hour session can genuinely ask Sophie something automatically
-- every few seconds, which exhausts 400 slots in well under an hour even with the transport
-- working perfectly. Reloading to reset capacity is a workaround, not a fix - the goal is no
-- reload needed at all.
--
-- Real fix: a single GLOBAL minimum spacing between AUTOMATIC asks, enforced here regardless of
-- how many features want to fire or whether any of them have failed - this is the one seam every
-- automatic feature already goes through (EnqueueAutomaticAsk), so gating it here caps the total
-- automatic-ask RATE for the whole build in one place, rather than needing ~20 individual files
-- each hand-tuned. 240s (4 minutes) between automatic asks means the 400-slot pool lasts roughly
-- 26 hours of continuous automatic chatter alone - comfortably longer than any single play
-- session - while manual /sophie questions remain completely unrestricted (the player
-- controls that rate themselves, and it's a far smaller volume in practice). This is in addition
-- to, not instead of, the failure-pause above: a working-but-overeager transport is now capped by
-- this; an actually-broken transport is still caught and paused longer by that.
local AUTOMATIC_MIN_SPACING_SECONDS = 240
local lastAutomaticSentAt = -math.huge

function ns.RecordAskFailure()
  consecutiveFailures = consecutiveFailures + 1
  if consecutiveFailures >= CONSECUTIVE_FAILURE_THRESHOLD and GetTime() >= automaticPausedUntil then
    automaticPausedUntil = GetTime() + AUTOMATIC_PAUSE_SECONDS
    print(string.format(
      "|cff66ccffSophie:|r (pausing automatic questions for a few minutes - the last %d in a row "
      .. "got no reply. Manual /sophie questions still go through right away.)", consecutiveFailures))
  end
end

function ns.RecordAskSuccess()
  consecutiveFailures = 0
  automaticPausedUntil = 0
  -- persisted account-wide so the "bridge never
  -- installed at all" popup (Core.lua's reply-timeout handler) knows the difference between "this
  -- player has NEVER once gotten a real reply" (genuinely missing bridge - show the download
  -- popup) and "this player's bridge usually works, this is just one timeout" (don't nag someone
  -- who's already set up over an ordinary blip). Never cleared once set - a bridge that worked once
  -- has been successfully installed; it going down later isn't a setup problem.
  if _G.SophieDB then
    _G.SophieDB.everReceivedBridgeReply = true
  end
end

-- Exposed read-only for /sophiestatus and Console.lua's debug view.
function ns.IsAutomaticQueuePaused()
  return GetTime() < automaticPausedUntil
end

-- prompt: text to send. onSent(ok, reason), optional: called once this specific ask actually goes
-- out (not once it's answered).
function ns.EnqueueAutomaticAsk(prompt, onSent)
  if type(prompt) ~= "string" or prompt == "" then return end
  table.insert(automaticAskQueue, { prompt = prompt, onSent = onSent, queuedAt = GetTime() })
end

-- Manual entrypoint (the player's own /sophie <question>, and every manual slash command once
-- those files are ported). Sends immediately if the gate is clear; otherwise defers and is retried
-- automatically, ahead of the automatic queue, the moment the gate clears - a manual question
-- should jump the automatic line once it's safe to send, not wait behind background features too.
function ns.Ask(prompt)
  if type(prompt) ~= "string" or prompt == "" then return false, "nothing to ask" end
  if Sophie_IsAskPending() then
    -- Wrapped in a table (not a bare string) so drainQueue's own retry-cap hardening below can
    -- track failures per-prompt - see that code's own note for why.
    table.insert(deferredManualAsks, { prompt = prompt, failCount = 0 })
    return false, "Sophie's still waiting on a reply - this will send automatically in a few seconds"
  end
  local ok, reason = Sophie_Ask(prompt)
  if ok then ns.MarkAskSent() end
  return ok, reason
end

-- Shared "is a reply still outstanding" bookkeeping, independent of the hard single-flight
-- transport gate above - used by automatic/ambient features to decide whether to even bother
-- enqueuing another question while an earlier one of theirs hasn't come back yet.
local PENDING_TIMEOUT = 90
function ns.MarkAskSent() ns.PendingAskAt = GetTime() end
function ns.MarkReplySeen() ns.LastReplyAt = GetTime() end
function ns.IsReplyPending()
  if not ns.PendingAskAt then return false end
  if ns.LastReplyAt and ns.LastReplyAt >= ns.PendingAskAt then return false end
  return (GetTime() - ns.PendingAskAt) < PENDING_TIMEOUT
end
-- Exposed read-only for a future status/console display - true single-flight gate, shared by
-- every manual or automatic caller.
function ns.IsAskInFlight()
  return Sophie_IsAskPending() == true
end

local function pruneStaleAutomaticAsks()
  while automaticAskQueue[1] and automaticAskQueue[1].queuedAt
    and (GetTime() - automaticAskQueue[1].queuedAt) > AUTOMATIC_QUEUE_STALE_AFTER do
    local stale = table.remove(automaticAskQueue, 1)
    if stale.onSent then pcall(stale.onSent, false, "discarded - too stale to still be relevant") end
  end
end

local function drainQueue()
  pruneStaleAutomaticAsks()
  if Sophie_IsAskPending() then return end

  if #deferredManualAsks > 0 then
    local entry = table.remove(deferredManualAsks, 1)
    local ok = Sophie_Ask(entry.prompt)
    if ok then
      ns.MarkAskSent()
    else
      -- This branch is genuinely unreachable today - the top-level `Sophie_IsAskPending()` check
      -- just above already guarantees `Sophie_Ask` can't fail here (its only failure condition is
      -- that exact same flag, and nothing yields in between in this single-threaded Lua). Still
      -- handled rather than assumed-safe: discarding a deferred prompt unconditionally on failure
      -- would mean that if `Sophie_Ask` ever grows a SECOND failure condition later, a manual
      -- question would silently vanish with zero feedback - the same class of silent loss this
      -- file exists to prevent elsewhere.
      -- Re-queue at the front (retried next tick, ahead of anything newer) rather than discard -
      -- but CAPPED, not unconditional: an unconditional requeue would risk a NEW failure mode
      -- (a prompt that genuinely always fails blocking this whole deferred queue, and therefore
      -- every later manual ask behind it, forever, every 2s tick). Three attempts, then an
      -- honest give-up message, same "never silent, never stuck forever" posture as the rest of
      -- this project's error handling.
      entry.failCount = entry.failCount + 1
      if entry.failCount < 3 then
        table.insert(deferredManualAsks, 1, entry)
      else
        print("|cff66ccffSophie:|r (couldn't send a deferred question after 3 tries - try asking again.)")
      end
    end
    return
  end

  -- See RecordAskFailure's header comment - deliberately only gates the AUTOMATIC backlog, never
  -- a manual ask (handled above, already returned by this point).
  if ns.IsAutomaticQueuePaused() then return end

  -- See AUTOMATIC_MIN_SPACING_SECONDS's header comment above - the real fix for slot exhaustion
  -- from normal (non-failing) play. Checked AFTER the failure-pause (that one's a longer, harder
  -- stop) but applies even when the transport is perfectly healthy. Queued items are left in
  -- place, not dropped, while waiting out the spacing - pruneStaleAutomaticAsks (above) still
  -- discards any that go stale either way.
  if (GetTime() - lastAutomaticSentAt) < AUTOMATIC_MIN_SPACING_SECONDS then return end

  local next_ = table.remove(automaticAskQueue, 1)
  if not next_ then return end
  if next_.queuedAt and (GetTime() - next_.queuedAt) > AUTOMATIC_QUEUE_STALE_AFTER then
    if next_.onSent then pcall(next_.onSent, false, "discarded - too stale to still be relevant") end
    return
  end
  local ok, reason = Sophie_Ask(next_.prompt, true) -- isAutomatic=true - see Core.lua's note
  if ok then
    ns.MarkAskSent()
    lastAutomaticSentAt = GetTime()
  end
  if next_.onSent then pcall(next_.onSent, ok, reason) end
end

C_Timer.NewTicker(2, function()
  if ns.SafeCall then
    ns.SafeCall("askQueue", drainQueue, nil)
  else
    pcall(drainQueue)
  end
end)

-- Shared "recently mentioned this unit" tracker, ported for later ambient features (rare-spawn/
-- new-creature flavor pings) that need to avoid double-pinging the same thing from two independent
-- scanners within moments of each other.
local MENTION_COOLDOWN = 120
local recentlyMentioned = {}
function ns.WasRecentlyMentioned(guid)
  local last = recentlyMentioned[guid]
  return last ~= nil and (GetTime() - last) < MENTION_COOLDOWN
end
function ns.MarkMentioned(guid)
  recentlyMentioned[guid] = GetTime()
end

-- Self-registering status providers - each ported feature file can append a function here that
-- returns one status line; /sophiestatus (UI.lua) calls them all. Declared here (not only in
-- UI.lua) since this file's own ticker/queue state is itself one of the first things worth
-- reporting.
ns.StatusProviders = ns.StatusProviders or {}
table.insert(ns.StatusProviders, function()
  local pausedNote = ns.IsAutomaticQueuePaused() and " | AUTOMATIC QUEUE PAUSED (transport failing)" or ""
  return string.format("Ask queue: %d automatic waiting | %d manual deferred | one in flight: %s%s",
    #automaticAskQueue, #deferredManualAsks, tostring(ns.IsAskInFlight()), pausedNote)
end)
