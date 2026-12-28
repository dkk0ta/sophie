# Scope: replace the round-robin slot sweep with a deterministic/acked handshake

> **STALE, PRESERVED AS HISTORY ONLY (flagged by Codex 2026-12-05, see
> `.agent/codex_slot_delivery_review_2026-12-05.txt`): everything below describes the design as of
> 2026-11-27 (256 slots, a round-robin sweep problem that was already fixed by that point). It does
> NOT describe the current implementation.**
>
> **What's actually true today** (confirmed by reading `bridge/src/slotPool.js` and
> `addon/Sophie/SlotWatcher.lua` directly, 2026-12-05): the design below WAS implemented, then
> redesigned AGAIN the very same night (2026-11-28, see `SlotWatcher.lua`'s own header) once a
> different hard client limit was found live - a brand-new addon folder created mid-session is
> never discovered without an actual `/reload` (a plain relog isn't enough). That forced a return
> to a pre-created slot pool, now `SLOT_COUNT = 1000` (not 256), with `Sophie_StartSlotPolling`
> scheduling exactly ONE `C_Timer.After` delivery attempt per question (no sweep, no polling loop)
> at a fixed delay after the question is sent - `expectedSlot = (sequence % 1000) + 1`.
>
> **The real, CURRENT unresolved limitation**: this one-shot attempt has no retry and no
> acknowledgement. If the bridge hasn't written the real answer to that slot by the time the single
> scheduled attempt fires, the text reply is lost forever for that question (voice still plays
> independently, since it never depends on this mechanism). A 2026-12-05 live-log latency audit
> (334 real question/answer pairs) found the fixed single delay was simply too short for real Qwen
> response times in a meaningful fraction of cases - not frame lag, not a sweep/timing-window issue.
> Fixed for now by splitting into two delay constants based on measured real latency (ordinary vs.
> `[[sophiethink:1]]`-tagged questions, which run far slower) - see `SlotWatcher.lua`'s own
> 2026-12-05 comment for the exact numbers. This is a mitigation, not the real fix: a genuine
> resend/acknowledgement protocol is still open work, and per Codex's own review, a naive multi-slot
> write is NOT safe to bolt on directly - the current `slot = f(sequence)` mapping is sequential and
> collision-prone with the very next question's own slot, so any fallback-slot scheme needs its own
> disjoint allocation design first, not just "write to a few more slots."
>
> Everything from here down describes the OLD (2026-11-27) design and its OLD problem - read it for
> history/context only, never as a description of current behavior.
>
> **UPDATE 2026-12-06: the "genuine resend/acknowledgement protocol is still open work" line above
> is now PARTIALLY addressed** - not via a Design A/B full handshake port (still not built), but via
> a smaller, lower-risk middle ground: each question now reserves a GROUP of 3 slots
> (`GROUP_SIZE`) instead of 1, with 3 staggered delivery attempts instead of 1 (see
> `docs/PROTOCOL.md` §2.3, current). `SLOT_COUNT` also dropped 1000 -> 300 the same day (a real
> `bridge.log` usage audit found the worst real continuous session was 88 questions, so ~100
> capacity has comfortable margin). A true resend/ack protocol (this doc's Design A/B) is still not
> built and remains the eventual real fix if the group-of-3 mitigation still loses replies too
> often in practice.

Status: **IMPLEMENTED on `.sophie_qwen`, 2026-11-27, same session.** Design B below was built as
scoped (not Design A) - deterministic `slot = (sequence % SLOT_COUNT) + 1`, no new wire-protocol
field needed (reused the existing 1-byte sequence already in `PixelCodec.lua`'s frame[2]).
`SLOT_COUNT` dropped 400 -> 256 as a direct, required consequence (the sequence field is one
byte). `REPLY_TIMEOUT_SECONDS` 100->60, `ACTIVE_WINDOW_SECONDS` 110->70 as a benefit of removing
the sweep entirely. All 211 bridge tests green (updated 3 call sites in slotExpiry.test.js to the
new `handleQuestion(config, question, sequence, ...)` signature). Both sides' formulas
cross-checked programmatically for all 256 sequence values - identical. `docs/PROTOCOL.md`
section 2 rewritten in the same pass, not left stale. Bridge restarted live with the new code; not
yet exercised against a real in-game question (next session should confirm that, then port to
`.sophie_claude` per the rollout order below).

**NOT done in this pass (unchanged from the original scope):** widening the sequence field past
one byte to support >256 slots, and batching multiple automatic comments into one slot. Both still
open, lower priority now that the core correctness/latency problem is fixed.

## The problem, precisely

Reply delivery (bridge -> addon) requires loading a never-before-loaded `LoadOnDemand` addon
folder - a hard WoW client limit (confirmed: no documented API resets a loaded addon's state
without a relog; researched, no project anywhere does better). Today's design:

- `SlotWatcher.lua` round-robins through ALL `SLOT_COUNT` (400) slots, checking one every 0.2s,
  looking for whichever one the bridge happened to write the reply into.
- The bridge (`main.js`/`slotPool.js`) picks the next slot via its own independent rotating
  counter, with no coordination with where the addon's sweep currently is.

Two consequences of this mismatch, not two separate bugs:
1. **Worst-case latency scales with pool size** (`0.2s x SLOT_COUNT`) - 80s at 400, would be ~800s
   at 4000. Raising pool size alone makes this worse, not better.
2. **Slots get "lost"**: if the bridge writes ahead of where the addon's sweep has reached, and the
   sweep later arrives at that slot number but it's *already consumed from an earlier cycle*
   (`IsAddOnLoaded` true), the reply for THIS cycle is gone - permanently, for the rest of the login.

## What Witchcraft (the original build) does differently

`Witchcraft/Ring.lua` + `tools/witchcraft-daemon/src/ring.js`: strict sequential delivery.
- The addon tracks exactly one expected number, `nextSeq`.
- A chunk is only accepted if `payload.seq == nextSeq` exactly (`Reject("sequence")` otherwise).
- The daemon is paced by a heartbeat acknowledgment so it never writes further ahead than the
  addon has confirmed consuming.
- Result: always an O(1) check ("is slot #nextSeq ready?"), never a sweep, never an orphaned
  out-of-order chunk. Default ring size 3000 (supports up to 9999) with none of our latency/loss
  problems, because size was never the bottleneck once the handshake existed.

## Two candidate designs

### Design A - full port of Witchcraft's Ring.lua/ring.js handshake
Faithful port of the heartbeat-acked sequential protocol. Pro: proven, battle-tested in this
project's own history. Con: Witchcraft's ring also coordinates *multiple concurrent agent
sessions* (claude + codex) sharing one ring - real complexity the Qwen/Claude builds don't need,
since each only ever has ONE ask in flight at a time (the existing single-flight gate). Porting the
full generality is more work than our use case requires.

### Design B (recommended) - deterministic slot number, no separate handshake
Because this build's transport is already strictly single-flight (never more than one outstanding
ask), the reply slot number can be a **deterministic function of the question's own sequence
number** that both sides already compute independently, instead of two independent rotating
counters that can drift apart:

- `replySlot = (outbox.sequence mod SLOT_COUNT) + 1`
- The addon, the instant it sends a question with sequence N, computes this SAME formula locally
  and checks ONLY that one slot - no sweep, no round-robin, no separate ack message needed at all
  (the "ack" is implicit: the existing single-flight gate already waits for exactly one reply
  before sending the next question).
- The bridge computes the identical formula from the question it decoded and writes there.

This needs no new wire-protocol message type (unlike Design A's heartbeat), just changing what
"next slot" means on both sides from "an independent incrementing counter" to "a function of the
sequence number already in hand." Meaningfully less work than Design A for the same result, because
it leans on single-flight semantics we already guarantee elsewhere.

**One real constraint to resolve during implementation, not guessed here:** `outbox.sequence` is
currently `% 256` (one byte) in the existing pixel-grid wire protocol (`Core.lua`/`codec.js`). A
deterministic-slot scheme needs the sequence space to be at least as large as `SLOT_COUNT`, or
collisions reappear. Either widen the sequence field's bit-width in the outbound protocol (a real
protocol change, needs both `Codec.lua` and `codec.js` touched and re-tested), or derive the slot
number from a SEPARATE larger counter not tied to the 1-byte wire sequence. Pick one after reading
the actual current encoding, not before.

## Files touched (both builds - `.sophie_qwen` and `.sophie_claude`, kept in sync by hand same as
`SLOT_COUNT` already is)

- `addon/Sophie{Qwen,Claude}/SlotWatcher.lua` - replace round-robin `PollNextSlot`/`nextSlot` sweep
  with single deterministic-slot check (Design B) or seq-ack handshake (Design A).
- `addon/Sophie{Qwen,Claude}/Core.lua` - if Design B, expose/derive the slot number alongside
  `outbox.sequence` at send time; if sequence width needs widening, touches `Codec.lua` too.
- `bridge/src/slotPool.js` - replace independent `nextSlot` counter with the same deterministic
  formula (Design B) or heartbeat pacing (Design A).
- `bridge/src/main.js` - `nextSlotNumber(config)` call site changes to the new scheme.
- `bridge/test/slotPool.test.js` - needs new/changed tests for the new addressing scheme
  (replacing or supplementing the existing "creates exactly SLOT_COUNT folders" style tests).
- `docs/PROTOCOL.md` (both builds) - update to describe the new scheme; this doc already has a
  history of being left stale after a past protocol change (2026-11-24's cross-build review found
  this), so updating it IN THE SAME CHANGE is part of this scope, not a follow-up.

## Also worth doing in the same pass (smaller, same theme)

- **Batch multiple pending automatic comments into one slot** when more than one is ready to
  deliver at once, instead of one slot per comment - directly cuts consumption rate further,
  independent of the handshake fix. Lower priority than the correctness fix above; can be deferred
  to a later pass without blocking this one.
- Raise `SLOT_COUNT` as a separate, much lower-risk step once the above ships (no longer trades
  against latency) - 2000-3000 is reasonable once Design B/A is in place and tested.

## Rollout/testing plan (don't skip, given this touches the core transport both builds depend on)

1. Unit-test the new slot-addressing formula in isolation (bridge-side, pure function, no live
   client needed) before touching any Lua.
2. Full bridge test suite must stay green (currently 211 tests on Qwen) - add new tests for the
   changed addressing, don't just delete the old ones.
3. Live-test on ONE build first (Qwen, since it's had more recent live exercise this project) with
   `llm.mode: 'echo'` (no Ollama round-trip latency in the way) before testing with the real model.
4. Only port to `.sophie_claude` once Qwen's live-confirmed working, same sequencing this project
   already follows for every other port (Qwen first, Claude mirrored after).
5. Explicitly test the exhaustion/wraparound case (what happens at `outbox.sequence` or slot-space
   wraparound) before calling this done - that edge case is exactly what bit the original design.

## Effort estimate

Design B: a substantial single session's work (comparable to a half-day+), not a quick patch -
touches the core transport on both sides, needs real protocol-level care (same caution this
project already applies to `REPLY_TIMEOUT_SECONDS`-style constants), and needs genuine live
testing, not just syntax-checking. Should be its own dedicated session, not squeezed into a live
play session like tonight's fixes were.
