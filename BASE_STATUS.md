# Sophie (Qwen build) — base status

Written 2026-11-24, built and then **live-tested against a real WoW: Forever client the same
day**. This file exists so nobody (including a future session) mistakes "has code" for "is
proven," and vice versa. Read this before building on top of it.

## 🎉 LIVE CONFIRMED 2026-11-24: the full pipeline works, end to end, in the real game

Typing `/sophieqwen <anything>` in a real, running WoW: Forever client produces an automatic
speech-bubble reply within a few seconds — **no terminal, no `/reload`, no manual `/run` commands,
no Witchcraft.** Confirmed multiple times with genuinely fresh, never-before-seen message text
(not a stale/leftover reply), so there's no ambiguity about whether it was real.

This was NOT first-try. Getting here required finding and fixing **five real bugs**, every one of
them found by actually testing against the real client, not by code review — several of them
contradicted explicit assumptions this base's own docs had stated as fact before live testing. The
honest list, in the order found:

### Bug 1 — pixel-grid calibration was simply wrong
Assumed 1 "UI pixel" (the unit `Core.lua`'s `CELL_PX=6` is specified in) maps to exactly 1 real
screen pixel, even with WoW's "Pixel Perfect" option enabled. **Wrong.** Measured live at 2560x1440:
the real grid spans 57 physical pixels for 8 cells (7.125px/cell, not 6), starting at screen
position (5,5), not the requested (4,4). Confirmed by reading raw screen pixels directly and
manually decoding a real message byte-for-byte before touching any code. Fixed by making
`capture.js` take a measured `origin`/`cellPitch` instead of trusting the Lua side's requested
values - see its revision-note comment. **This value is specific to this resolution/UI-scale setup
and is not universal** - a real per-install auto-calibration step is still not built (see below).

### Bug 2 — a 0-byte file still reads as "ready"
The signal design assumed `PlaySoundFile` would reject a genuinely empty (0-byte) WAV file as
invalid, making "file exists but empty" a safe "not ready" state. **Wrong** - confirmed live:
`PlaySoundFile` returned `true` for every single slot's 0-byte placeholder, including ones that
were never touched, causing the watcher to treat all 200 slots as "ready" simultaneously. Fixed by
making "not ready" mean the file doesn't exist at all (`fs.unlinkSync`, not a 0-byte write) - see
`slotPool.js`'s revision notes and its dedicated regression test.

### Bug 3 — THE big one: new addon folders default to disabled
`C_AddOns.LoadAddOn(slotName)` was silently returning `false, "DISABLED"` for every slot, every
time, confirmed via `C_AddOns.GetAddOnInfo`. When ~200 new addon folders appear in `Interface/
AddOns` at once, WoW does **not** auto-enable them the way it does for a single ordinary new addon
— they sit disabled until something enables them, and a disabled `LoadOnDemand` addon's
`LoadAddOn` call simply refuses. This is the bug that made the entire inbound half look completely
broken for most of this testing session, despite every other piece (pixel capture, slot file
writes, `PlaySoundFile` detection) working correctly. **Fixed with one line:**
`C_AddOns.EnableAddOn(slotName)` called immediately before `C_AddOns.LoadAddOn(slotName)`, every
time - confirmed live, same session, no relog needed. See `SlotWatcher.lua`'s `ConsumeSlot`.

### Bug 4 — sequence counter collision across `/reload`
`outbox.sequence` reset to 0 on every file load, so it restarted from small numbers (1, 2, 3...)
after every single `/reload`. The bridge's "have I already handled this sequence" memory lives for
its whole process lifetime, not scoped to one addon-load generation. During repeated
testing-reload cycles, a brand-new message could get assigned the same sequence number as an old
one the bridge had already handled, and got **silently ignored as a duplicate** — this is exactly
why one genuine new test message ("final test") produced no reply at all, right after a reload.
Same bug class as this project's other, previously-documented "assumed fresh state on reload,
should only reset on fresh login" mistakes. Fixed by persisting the sequence counter in
`SophieDB` (SavedVariables), read back at `ADDON_LOADED` instead of reset to 0 - see
`Core.lua`'s `SendMessage`/`ADDON_LOADED` handler.

### Bug 5 — screen-capture polling too aggressive
The bridge spawned a brand-new `powershell.exe` process every single poll tick (150ms), but a
PowerShell cold-start plus GDI+ capture routinely takes longer than that, causing overlapping
processes and one observed real capture failure. Mitigated by slowing the poll interval to 600ms.
**Not a real fix** - spawning a new process per poll at all is the wrong architecture long-term;
a persistent capture process (or a compiled helper) is the right fix, not yet built (see below).

## What's now genuinely verified live (not just unit-tested)

- The full outbound path: addon draws pixel grid → bridge captures real screen → decodes real
  message text correctly (confirmed byte-for-byte against manually-read raw screen pixels before
  any bug fixes, and automatically after).
- The full inbound path: bridge writes a slot → addon's `SlotWatcher` polls, finds it ready,
  enables + loads it, the reply text reaches `Sophie_OnReplyChunk`, and displays in the bubble
  — all automatically, no manual intervention, confirmed with fresh message content.
- `EnableAddOn`+`LoadAddOn` together successfully load a `LoadOnDemand` addon's fresh file content
  within the same running session, no relog required.
- The 600ms bridge poll interval is stable enough for normal interactive use (no further capture
  errors observed after slowing it down).

## 🔧 OPTIMIZATION + FULL AUDIT PASS 2026-11-24 (same day, after the live-confirm above)

Went back through every file deliberately looking for bugs and improvements, found and fixed 10
more - including one in the fix for bug 5 above, and 3 more found in a second, even more careful
audit pass after the first optimization round. **39 tests now pass total**, including real
integration tests (screen capture, a real persistent PowerShell process) run on this machine.

**Bug 5 (above) actually fixed, not just mitigated:** replaced the per-poll PowerShell spawn with
one persistent process (`persistentCapture.js`) that stays alive for the bridge's whole lifetime.
Building this surfaced its own real bug, caught by its own test hanging forever: the first attempt
used `powershell.exe -Command -`, which buffers all of stdin until EOF before running anything -
so the "wait for the next request" loop never started. Fixed by loading the server script via
`-File` instead of through stdin, confirmed by a real integration test that captures the screen
twice through the same process.

**7 more real bugs/improvements, found by code review (not live testing) this time:**
1. `SlotWatcher.lua`'s `nextSlot` reset to 1 on every `/reload` (same bug class as the sequence
   counter) - could add up to ~30s of latency if the bridge was far ahead. Fixed by persisting it
   in SavedVariables too.
2. The outbound pixel grid showed the last message forever - a bridge restart would silently
   re-process stale content as if new. Fixed: reverts to idle 5s after sending.
3. No feedback if the bridge never responds - player saw "(thinking...)" forever. Added a 15s
   client-side timeout with a visible message.
4. The reply bubble was a fixed 280x70 box with no clipping - a real (longer) LLM reply would
   visually overflow past its edges. Fixed: auto-sizes to the text, clamped to a sane range.
5. The installer only ever checked the C: drive - would have missed this exact machine's real
   install (on D:). Fixed: scans every available drive letter; verified it now finds the real
   install automatically.
6. `PixelCodec.lua` had 3 dead, duplicated constants (`GRID_SIZE`/`CELL_PX`/`PAD_PX`) never
   actually used in that file - a maintenance trap. Removed.
7. `installer/install.js` ran its entire destructive installer unconditionally on module load -
   merely `require`-ing it for testing would silently run the real thing. Fixed to match the safe
   `require.main === module` pattern already used in `bridge/src/main.js`.

**3 more found in a careful second audit pass, after the above was already deployed:**
1. A stale code comment in `config.js` pointed at `installer/calibrate.js` for how pixel
   calibration gets filled in - that file was never actually built (the values were hand-measured
   once, live, not by any automated step). Fixed the comment to say so honestly.
2. `persistentCapture.capture()` had no fallback for `anchorX`/`anchorY`/`windowOffset` the way
   `capture.js` does - would throw a cryptic crash if `origin` were ever missing from config.
   Fixed to match `capture.js`'s own fallback math.
3. **A real race condition**: if the persistent PowerShell process died *before* any capture
   request was ever in flight, the `error`/`exit` handlers fired into an empty queue and silently
   discarded the failure - every future `capture()` call would then hang forever with nothing to
   ever reject or resolve it. Fixed by remembering the failure and having new calls check for it
   immediately, with a dedicated regression test.

Also added a Lua syntax checker (`luaparse`) to the test suite, so a typo in any `.lua` file is
caught before it's ever deployed to the real game as a silent failure.

## What's still genuinely unverified or unsolved (be honest about this)

- **The measured pixel calibration (origin (5,5), 7.125px/cell) is specific to this one
  resolution/UI-scale setup.** No auto-calibration exists - a different resolution or UI scale
  setting would need re-measuring by hand, exactly like this session did. This is the single
  biggest real gap left before this could work for an arbitrary end user.
- **`capture.js`'s window-offset assumption (fullscreen/borderless-fullscreen at (0,0)) is
  unchanged and still real** - windowed mode or a secondary monitor will misalign capture.
- **No real Qwen/Ollama server was ever called** - all live testing used `llm.mode: "echo"`
  specifically to isolate "does the transport work" from "does the model work." Installing Ollama
  and testing a real `qwen3:8b` response is the next real milestone.
- The installer's addon-folder auto-detection logic was unit-tested directly (confirmed it finds
  the real install on this machine), but the interactive `main()` flow itself (readline prompts,
  actually running end to end) has still never been run start to finish.
- **Minor, cosmetic**: a forcefully-killed bridge process (not a graceful shutdown) leaves one
  small leftover `.ps1` temp file per occurrence - harmless disk litter, not a functional issue,
  noticed and cleaned up once during this audit, not worth engineering around for a v1 base.
- The reply-timeout mechanism (improvement 3 above) isn't a strict per-question correlation - if
  two questions are in flight at once and only one gets answered, the timeout warning can be
  incorrectly suppressed for the other. Documented, acceptable tradeoff for the common
  one-question-at-a-time usage pattern, not fixed.

## 🔍 FINAL CROSS-BUILD REVIEW PASS 2026-11-24 (found after the Claude build's own live testing)

Two more real bugs, found by comparing this build against the sibling Claude build after ITS live
testing surfaced things this build's own testing hadn't:

1. **The SavedVariables load-order bug** (see `.sophie_1.0`'s
   `sophie_savedvariables_load_order_bug_2026_11_24` memory entry for the full story): the fix
   that persists `nextSlot` across `/reload` was added during this build's own optimization pass
   but never actually live-retested with a real reload cycle. The Claude build's live testing
   found the exact same bug in its own equivalent code, which prompted checking here too - and it
   was present, unfixed, the whole time. Fixed by moving the read from file-load time
   (`SlotWatcher.lua`, 3rd of 4 files) into `Sophie_InitSlotWatcher()`, called from
   `ADDON_LOADED` - a point already proven safe (this build's own sequence-counter read had
   always lived there, by original design, which is exactly why it never showed this bug).
2. **The polling loop used `setInterval`**, which doesn't wait for one tick's async capture+decode
   work to finish before firing the next one - found by comparing against the Claude build's own
   loop, which already self-reschedules with `setTimeout` only after each tick completes. Fixed to
   match; added a regression test (`pollingLoop.test.js`) proving neither build's loop ever runs
   two capture calls concurrently, even when capture is deliberately slow.

Also: the reply timeout was raised from 15s to 45s (a live Claude-build finding: after an
independent restart, the addon and bridge can start far apart in the 200-slot rotation, needing
up to ~40s to resync - a real reply was arriving late and being misreported as "not running").
And `docs/PROTOCOL.md` was found significantly stale - it never mentioned the `EnableAddOn` fix
(the single biggest bug found this whole session) at all, and still described the original
(confirmed-wrong) 0-byte-`ready.wav` design with an inconsistent `ready.ogg`/`ready.wav` filename
in different sections. Rewritten to accurately describe the real, live-confirmed mechanism.

**Test count after this pass: 43 (bridge 40 + installer 3).**

## Explicit non-goals of this base (see `docs/PROTOCOL.md` section 4)

No game-state context (character/quests/items) yet, no speech-bubble polish/sprite art, no
encryption (none needed — see PROTOCOL.md for why).

## 🔥 THE REAL ROOT CAUSE, FOUND 2026-11-24 NIGHT: WoW's file-existence check is a launch-time SNAPSHOT

A very long live-debugging marathon the same night (after Ollama was installed and real-model
testing began) found something far more fundamental than anything above: **WoW's
`PlaySoundFile`-based "does this file exist" check is a ONE-TIME SNAPSHOT taken at client LAUNCH,
not a live directory scan.** A file that did not exist at that exact snapshot moment is **never**
recognized afterward, no matter what gets written to that path later - not with a different file
format, not after a fresh restart that itself creates the file anew. But a file that **did** exist
at launch (even with placeholder/garbage content) **can** have its content changed live during the
session, and content changes to an already-known file **are** picked up immediately.

This was proven with a precise, controlled experiment: pre-created a placeholder file, had the
player do a full WoW restart, then overwrote that EXACT SAME file's content in place (same path,
no delete, no rename) AFTER the restart - `PlaySoundFile` immediately returned `true`. A brand-new
file created mid-session (tested with both a real WAV and a real ffmpeg-generated OGG, multiple
sizes, multiple slot numbers, multiple fresh restarts, in and out of combat) **never** worked.

**This retroactively explains why Bug 2 above's fix ("not ready = file absent, markReady/
markNotReady delete+recreate it") was itself the root cause of nearly every confusing live-testing
result from the entire project, not just this session** - every single ready/not-ready transition
was, from WoW's point of view, a brand-new file appearing, invisible to its launch-time-cached
index for the rest of that session. Before tonight, this looked like a pile of separate, smaller
timing/architecture problems (self-expiry tuning, polling rate, `/reload` vs relog confusion,
sound-engine exhaustion from excessive polling - see the dated memory files for those, they're
real, still-correct fixes) - but none of them could have ever reliably worked while this was the
actual detection mechanism underneath.

**Real fix, in `slotPool.js`**: `ready.wav` is now created ONCE by `ensureSlotsExist` and **never
deleted again** for the lifetime of the installation. "Ready" vs "not ready" is now a CONTENT check
(`isReady` reads the first 4 bytes, checks for the `RIFF` magic vs a deliberately-invalid
placeholder string) - toggled only by overwriting the file's bytes in place
(`overwriteInPlace`: open existing file, write, truncate, close - never delete, never rename).
Confirmed working live, repeatedly, through the real automatic pipeline after the fix (not just
the controlled experiment) - multiple genuinely fresh questions delivered correctly end-to-end with
zero manual intervention.

**Also fixed the same night, real secondary bugs, all confirmed live**:
- The slot-watcher polled continuously forever regardless of activity (5 `PlaySoundFile` calls/sec,
  every second, for the whole session) - confirmed this eventually exhausts WoW's sound engine
  entirely (a totally unrelated built-in game sound also stopped playing). Fixed to be
  event-driven: only actively polls for a 90s window after a real question is sent
  (`Sophie_StartSlotPolling`, called from `Core.lua`'s `SendMessage`).
- `SlotWatcher.lua`'s `OnUpdate` timer reset to 0 on every check instead of subtracting the
  interval, silently discarding surplus time under any frame lag - confirmed this made the
  watcher fall far behind its intended 0.2s/slot rate under real dungeon-combat conditions. Fixed
  with a capped catch-up `while` loop (5 slots/frame max, to avoid its own regression - an
  uncapped burst was confirmed live to itself skip over a genuinely ready slot, likely by
  exhausting sound channels within one single frame).
- `UI.lua`'s `Sophie_ShowReply` scheduled an independent hide-timer on every call instead of
  cancelling/rescheduling one - a later reply's bubble could get hidden early by an earlier
  reply's stale timer. Fixed with `C_Timer.NewTimer`'s `:Cancel()`.
- `/reload` does **not** reset a `LoadOnDemand` addon's loaded status once ever loaded this login
  (WoW auto-reloads previously-loaded demand addons across `/reload` to preserve continuity) - only
  a full relog does. The in-game warning text and code comments were corrected; this is a real,
  permanent WoW behavior to remember, not a bug to fix further.

**UPDATE 2026-11-25: root-caused and fixed.** The mystery was never a WoW-side slot-budget quirk -
nothing stopped two bridge processes from running at once. 2026-11-24's "detached process" fix
(see memory `sophie_bridge_detached_process_lesson_2026_11_24`) made the bridge survive a Claude
Code session restart by launching it as a genuinely detached OS process - but added no guard
against a later debugging session launching a SECOND detached copy on top of a first one nobody
remembered was still alive. Two live bridges both capture the same screen, both decode the same
pixel message, and each holds its own in-memory `nextSlot` counter (loaded from `config.json` once
at its own startup) - each writes its reply into whichever slot ITS OWN counter believes is free,
then saves that counter back over the other's. From either process's point of view, a slot its own
round-robin logic never touched can still have been loaded by WoW this login, because the *other*,
forgotten process used that number first. This also explains the separate "same question answered
twice" symptom the removed temporary diagnostics were chasing - two independent per-process
assemblers, each correctly deduping only within itself, both saw the one real message as new.

**Fix**: new `bridge/src/instanceLock.js` - a PID lock file (`%APPDATA%\Sophie\bridge.lock`)
claimed at the very top of `main()`, before anything touches `config.json` or the slot pool. A
second launch now refuses to start, printing the PID already holding the lock, instead of silently
racing it. A lock left by a crashed/killed process (dead PID) is safely reclaimed, not treated as a
permanent jam. 5 new tests in `instanceLock.test.js` use real spawned child processes (not fakes)
to prove both the "still alive, refuse" and "dead, reclaim" paths. Both now-diagnosed temporary
debug prints (`Core.lua`'s `OnReplyChunk` trace, `main.js`'s pixel-sequence log) have been removed.

**Honest caveat (as first written, same day)**: found and fixed by code review, not live
reproduction - no WoW client or second real bridge instance was run when this was written. The fix
itself WAS proven (real spawned processes, real dead-vs-alive PID checks), but whether
double-launching was truly the exact mechanism behind every past occurrence of this symptom was
not yet confirmed by a live before/after.

**UPDATE, later the same day**: live-confirmed against the real WoW: Forever client. With the
bridge genuinely running (detached, polling real screen pixels), a second `node src/main.js`
launch refused to start with the exact expected message, naming the real first process's PID. The
pixel-channel round trip was then re-confirmed working end-to-end with the fix in place - a
genuinely fresh in-game message was decoded, answered, and shown correctly in the speech bubble
(screenshot-verified against the bridge's own log). What's still not re-confirmed is the ORIGINAL
double-instance symptom itself recurring and then being prevented - this proves the lock mechanism
works correctly against a real second process, not that the original mystery is now provably gone
forever, since it was never reliably reproduced on demand in the first place.

**Test count after this pass: 53 (bridge 50 + installer 3).** See
`sophie_THE_actual_root_cause_2026_11_24` and `sophie_sound_exhaustion_root_cause_2026_11_24` in
the shared memory store for the full investigation narrative, and
`sophie_qwen_double_instance_root_cause_2026_11_25` for this fix.

## 🎉 LIVE CONFIRMED 2026-11-25: a real qwen3:8b response, end-to-end, through the full pipeline

Switched `llm.mode` from `"echo"` to `"ollama"` and tested against the real, already-installed
Ollama server with `qwen3:8b` pulled. Found and fixed one real bug before the first test, then
confirmed success live:

**Real bug found (before live testing)**: qwen3 is a hybrid "thinking" model that defaults to
generating a long internal chain-of-thought before its actual answer. Confirmed via direct `curl`
benchmarking against the live server: 1.3s warm with thinking off vs 4.6s warm / 27s cold with it
on - a 3-20x latency cost with no accuracy benefit (one live comparison even showed the
thinking-enabled call hallucinate a wrong answer the non-thinking call got right). Fixed in
`qwenClient.js` by sending Ollama's `think: false` flag by default (confirmed via Ollama's own
`/api/chat` docs for hybrid-thinking models), with a 3-test unit suite plus one real integration
test against the live server (`qwenClient.test.js`, 4 tests). Full suite now 57 tests.

**One real failure during live testing, not fully root-caused**: the very first `ollama`-mode
question (right after switching modes and restarting the bridge mid-session) never produced a
bubble, even though the chat log showed "ran out of one-time addon slots" and the 45s
no-response timeout both fired, and a direct `/run` probe confirmed
`C_AddOns.IsAddOnLoaded("SophieSlot0109")` was genuinely `true` - meaning the slot WAS
consumed, but by the time it was, its content had already been checked and found reverted to the
idle placeholder (the bridge's 5-minute self-expiry had fired). Ruled out via direct, live testing
before concluding this: text content/encoding (pure ASCII, confirmed via `xxd`), Lua syntax
(parsed clean via `luaparse` against the exact literal text that was written), and the
`OnReplyChunk`/`ShowReply` display path itself (a direct `/run Sophie_OnReplyChunk(...)` call
showed a bubble instantly). The likely explanation is that the addon-side sweep/active-window
state had gone idle for several minutes during the investigation itself (bridge restart + an
extended multi-step live-debugging conversation in between the two tests), which is a genuine but
narrow timing edge case this build's 90s active-window design doesn't fully protect against - not
a bug in the current code that could be pinpointed and fixed today. **Two immediate retests under
normal, back-to-back conditions (no restart, no long gap) both succeeded cleanly** - same
question text, real model, 8 seconds end-to-end each time, bubble shown correctly both times,
confirmed via screenshot.

**What this means**: the real qwen3:8b path is proven to work, repeatably, under normal play. The
one failure is a known-unexplained edge case specifically tied to "long idle gap between bridge
restart and the next question," not something hit in ordinary continuous use. Worth keeping an
eye on if it recurs during a real, longer play session - if it does, the next investigation should
instrument `isActive`/`activeUntil`/`nextSlot` directly (not just `lastSlot`) at the moment of
failure, which wasn't captured this time before the state had already moved on.

## Next real steps, in the order they'd actually retire risk

1. ✅ DONE 2026-11-25: **live-confirmed the instance-lock fix** - with the bridge running live
   against the real WoW: Forever client, a second `node src/main.js` launch refused to start with
   the exact expected message naming the first process's real PID. Then re-confirmed the pixel-
   channel round trip still works end-to-end with the fix in place: `/sophieqwen testing the
   double-instance fix 2026-11-25` in-game produced the matching bridge log
   (`question:`/`answer:`) AND the correct speech bubble on screen, screenshot-verified. The
   instance-lock fix is no longer "proactive/unverified" - it's live-proven on this build.
2. Confirm the full fix holds up across a genuinely long, fresh play session (new login, not a
   session that's already burned through a chunk of the 200-slot budget from earlier testing).
3. ✅ DONE 2026-11-25: **switched `llm.mode` to `"ollama"` and confirmed a real `qwen3:8b`
   response end-to-end**, live, through the full pipeline - see the section above.
4. Investigate the one-off idle-gap failure noted above if it recurs during real play.
5. ✅ DONE 2026-11-25: **built and live-confirmed real auto-calibration** - see the section
   below. The hand-measured constants are now only the fallback default, not the only option.
6. Window-position auto-detection, context enrichment, UI/sprite polish.
7. Port auto-calibration to the sibling Claude build (same gap exists there, not yet fixed).

## 🎯 LIVE CONFIRMED 2026-11-25: real auto-calibration, replacing the hand-measured constants

The biggest documented fragility in the whole transport was that origin/cellPitch were measured
once, by hand, live, for this one machine's exact resolution/UI-scale (see `config.js`'s old
comment and the file-detection section above) - a different setup needed the identical manual
re-measurement to work at all. Built a real fix:

- **Addon side**: `/sophieqwen calibrate` draws 4 pure-BLUE corner markers for 30 seconds.
  `ByteToColor` can never produce a blue channel above 0 for real data (see `PixelCodec.lua`), so
  a pure-blue pixel is unambiguous - the bridge can find it with zero risk of confusing it with
  real message content.
- **Bridge side**: new `bridge/src/calibrate.js` scans a captured screen region (via a new
  `capture.js` function, `captureRawRegion`, reading every pixel in a rectangle rather than just
  the 64 per-cell samples the normal polling path uses) for 4 connected blue blobs, computes their
  centroids, and derives the exact origin and cell pitch from their geometry - no hand-measurement,
  no assumption about UI scale. 11 unit tests, all against synthetic pixel data (fast,
  deterministic, no screen or WoW client needed).
- **CLI entry point**: `installer/calibrate.js` - the file `config.js`'s own comment had referenced
  as "never actually built" for a full day. Prompts the player to run `/sophieqwen calibrate`,
  waits for Enter, scans, and saves the result straight into `config.json`.

**Live-confirmed end to end, twice** (the raw function directly, then the full CLI wrapper): both
runs measured origin `(4.43, 4.43)` and cell pitch `7.143 x 7.143` - matching the OLD hand-measured
values `(5, 5)` / `7.125` to within half a pixel, which is strong cross-validation that the
detection math is genuinely correct, not a fluke. After saving the new values and restarting the
bridge, a normal real question was sent and answered correctly end-to-end (8s round trip, bubble
shown with the right text, screenshot-verified) - confirming the auto-measured values work for
real message decoding, not just finding the calibration markers themselves.

**One real bug found and fixed during this same live test**: the CLI script's printed
instructions said "10 seconds" while the addon's actual calibration window had been bumped to 30
seconds for this live-testing session's own turn-based timing - a stale/mismatched-text bug, same
class flagged elsewhere in this project's history. Fixed before the second (successful) CLI test.

**Test count now: 64** (bridge 61 + installer 3).
