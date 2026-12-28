# Sophie (Qwen build) — Addon ↔ Bridge Protocol v1

Original design, 2026-11-24. No Witchcraft/Geraldlol code or wire format reused. Written after
researching three independent real-world projects (see `.sophie_1.0/sophie_memo/SOPHIE_MEMO.md`'s
research trail) to confirm there is no way around WoW's two hard sandbox limits:

1. An addon cannot make a network call or write an arbitrary file at an arbitrary moment — it can
   only persist via SavedVariables, and those are only flushed to disk at logout/`/reload`.
2. An addon cannot load a *new* addon folder created after the client launched — `LoadAddOn` only
   works on folders that were already on disk, marked `## LoadOnDemand: 1`, when the client scanned
   `Interface/AddOns` at launch.

This protocol works within both limits. Nothing here is Qwen-specific except the final LLM call —
everything up to that point is just "how bytes get in and out of the WoW sandbox," and is identical
in spirit (not in code) to the Claude build's own copy of this same document.

**STATUS NOTE, 2026-12-02**: §2 below was rewritten today to match the real 2026-11-27/28 slot-
delivery redesign (it previously described a superseded 256-slot/`ready.wav` design that no longer
matches the actual code — found while writing `Sophie/docs/ARCHITECTURE.md`, which now also exists
as the up-to-date map of the WHOLE system, not just this wire protocol; start there for anything
beyond "exactly how bytes cross the sandbox"). §3 and §4 are left as originally written below — they
still describe v1's real wire-level behavior accurately, but predate several real features built
since (per-character conversation history, `wowtbc.gg` grounding, the history-control intercept) —
see `ARCHITECTURE.md`'s §3 for the current full bridge→LLM pipeline order, and don't read §4's
"Non-goals of this v1 base" as still-current limitations; most of that list has since been built.

---

## 1. Outbound: Pixel Channel (addon → bridge)

Since the addon can't write a file the bridge can read live, it instead **draws the message as
color**, and the bridge reads it by capturing a tiny fixed region of the screen. This is not a
visible terminal and not OCR of readable text — it's an 8×8 grid of solid-color 6×6px squares in
the extreme top-left corner of the screen (a region vanilla UI leaves empty by default), each
square encoding one byte.

### 1.1 Grid layout

- 8 rows × 8 columns = **64 cells**, each a 6×6px `SetColorTexture` square.
- Anchored at absolute screen position `(4, 4)` (4px padding from the true corner), so the whole
  grid occupies a 52×52px region. Configurable via `SophieDB.pixelAnchor` if that corner is ever
  found to collide with another addon's UI.
- Drawn by a single `CreateFrame` with 64 child textures, strata `TOOLTIP` (always on top, but a
  52×52px block in the dead corner is not something a player will consciously notice).

### 1.2 Per-cell byte encoding

Each cell encodes exactly one byte using only the **R and G** channels (B is intentionally unused,
to avoid blue-channel gamma/color-management inconsistencies some capture backends apply):

```
value = (R_level << 4) | G_level
R_level, G_level ∈ [0, 15]   (4 bits each = 1 byte total)
R_channel_0..255 = R_level * 17   (0, 17, 34, ... 255 — 16 evenly spaced steps)
G_channel_0..255 = G_level * 17
```

Spacing values 17 apart (not 16) means decode just needs `round(channel / 17.0)` and clamp to
`[0,15]` — tolerant of several % of capture noise/compression without ambiguity between levels.

### 1.3 Frame layout (one on-screen "snapshot" = 64 bytes)

**UPDATED 2026-12-02 to match the real current layout** (`PixelCodec.lua`'s `BuildFrame`) — the
table below originally had a single 1-byte `SEQUENCE` at cell 1 and 57 payload bytes; the sequence
field was widened to 2 bytes on 2026-11-28 (see the revision note under §1.4), which shifted every
later cell index by one and cost one payload byte (57 → 56). This is exactly the kind of drift that
made §2 go stale too — caught together in the same pass.

| Cell index | Field          | Meaning                                                             |
|-----------:|----------------|----------------------------------------------------------------------|
| 0          | `MAGIC`        | constant `0xA5` — lets the bridge confirm it's reading a real frame, not noise |
| 1          | `SEQUENCE_LO`  | low byte of a 16-bit sequence (mod 256) — increments every genuinely new message |
| 2          | `SEQUENCE_HI`  | high byte of that same 16-bit sequence (`floor(sequence / 256) % 256`) |
| 3          | `FRAME_INDEX`  | which chunk of a multi-frame message this is (0-based)              |
| 4          | `FRAME_TOTAL`  | how many chunks this message was split into                         |
| 5          | `PAYLOAD_LEN`  | number of valid payload bytes in this frame (0–56)                  |
| 6..61      | `PAYLOAD`      | up to 56 bytes of UTF-8 text (the question, or a slice of it)       |
| 62         | `CHECKSUM_HI`  | CRC-16/ARC of cells 0..61, high byte                                 |
| 63         | `CHECKSUM_LO`  | CRC-16/ARC of cells 0..61, low byte                                  |

**Revision note (2026-11-24):** v1 of this spec used Fletcher-16 here. A bridge-side unit test
caught a real blind spot before any of this was built against it: Fletcher-16's mod-255 arithmetic
makes a single byte flipping between `0x00` and `0xFF` invisible to the checksum, since
`255 % 255 == 0`. Switched to CRC-16/ARC (poly `0xA001`, reflected), which doesn't have that
aliasing — confirmed by a regression test (`bridge/test/codec.test.js`). Still a trivial, well-known,
public algorithm — not anyone's proprietary code — implementable in ~15 lines of Lua (using WoW's
built-in `bit` library) and ~12 lines of JS.

### 1.4 Message vs. frame

A player's question can be longer than 56 bytes. The addon splits the UTF-8 question into chunks of
up to 56 bytes, assigns all chunks the **same `SEQUENCE`** value (now 16 bits — see the revision
note right below), and cycles through drawing each chunk's frame for ~150ms before advancing to the
next (so the bridge, polling at ~10Hz, reliably samples every chunk at least once). Once all
`FRAME_TOTAL` chunks for a `SEQUENCE` have been seen and pass their checksums, the bridge
concatenates `PAYLOAD` bytes in `FRAME_INDEX` order and decodes UTF-8.

The bridge ignores any frame whose `SEQUENCE` it has already fully assembled, so a repeated/static
grid (nothing new to say) costs it nothing beyond one failed-checksum-free comparison per poll.

**Revision note (2026-11-28): `SEQUENCE` widened from 1 byte (0–255) to 2 bytes (0–65535)**,
costing one payload byte per frame (57 → 56, negligible — chunking already absorbs any message
length). This was the real fix underlying the 2026-11-27/28 slot-delivery redesign (§2 below): a
sequence space wide enough to never realistically repeat within one login is what let delivery stop
depending on `ready.wav`/`PlaySoundFile` for a "has the real content landed yet" signal at all —
see §2's own revision history for the full story.

**The `SEQUENCE` counter must survive `/reload`, not reset to 0.** The bridge's "already handled
this sequence" memory lives for its whole process lifetime, not scoped to one addon-load
generation — if the counter restarted from small numbers (1, 2, 3...) after every reload, a
genuinely new message could collide with an old sequence the bridge already processed and get
silently dropped, with no error anywhere. Persisted in SavedVariables (`SophieDB.
lastSequence`), read back inside the `ADDON_LOADED` handler (not at raw file-load time — see
§2.2's note on why that distinction matters). **This is a LIFETIME counter, not scoped to "this
login"** (confirmed live 2026-12-02, documented in `Sophie/docs/DECISIONS.md` — a real live test
showed `lastSequence` far exceeding any plausible same-login question count) — that's fine for
this field's own purpose here (picking up where a 65536-wide counter left off so two different
logins' messages never collide on the same sequence number within one bridge-memory lifetime),
it just isn't a "how many questions this session" answer for anything else that might want one.

### 1.5 Idle state

When there's nothing to send, the addon draws `SEQUENCE = 0, FRAME_TOTAL = 0, PAYLOAD_LEN = 0` (a
valid, checksummed "idle" frame) — the bridge treats `FRAME_TOTAL == 0` as "nothing to do," not as
an error.

---

## 2. Inbound: Slot-Addon Pool (bridge → addon)

**REWRITTEN 2026-12-02 — this whole section described a superseded design** (a 256-slot pool, a
`ready.wav`/`PlaySoundFile` readiness signal, mentions of a round-robin sweep already removed by
the time of writing). Found stale while writing `Sophie/docs/ARCHITECTURE.md`; rewritten here from
the actual current code (`SlotWatcher.lua`, `Core.lua`, `bridge/src/main.js`/`slotPool.js`). The
underlying sandbox limit this section works around is unchanged from the original design below —
only the mechanism changed.

**REWRITTEN AGAIN 2026-12-06** — §2.2/§2.3 below described a single-slot-per-question design (one
scheduled attempt, one guessed delay) that was real through 2026-12-05's two-tier-delay mitigation,
but is now superseded by a group-of-3-slots-per-question redesign (see §2.2/§2.3's own rewritten
text below for why). `SLOT_COUNT` also dropped **1000 → 300** the same day, alongside a new
`GROUP_SIZE` (3) — a live `bridge.log` usage audit (342 real question/answer pairs, 6 days) found
the worst real continuous session (no relog in between) was 88 questions, so a ~100-question-per-
login capacity (`SLOT_COUNT / GROUP_SIZE`) has comfortable margin while meaningfully speeding up
`/reload`'s addon-folder scan and the addon-sync step.

This direction has no sandbox restriction on *reading* a file — only on a *newly created* folder
being loadable without a client restart. So the installer pre-creates a fixed pool of **300**
empty, already-declared addon folders before the player ever logs in. At runtime the bridge only
ever *rewrites* files inside slots that already exist — it never creates a new folder.

### 2.1 Slot folder shape

```
Interface/AddOns/SophieSlot0001/
  SophieSlot0001.toc      (## LoadOnDemand: 1, ## SavedVariables: none)
  Payload.lua                  (rewritten by the bridge before each use)
Interface/AddOns/SophieSlot0002/
  ...
... through SophieSlot0300/
```

`Payload.lua`'s content, once rewritten by the bridge, is just:

```lua
if Sophie_OnReplyChunk then
  Sophie_OnReplyChunk([==[<escaped reply text>]==], <sequence>, <chunkIndex>, <chunkTotal>)
end
```

`Sophie_OnReplyChunk` is a global function the main addon defines at load time. Loading the slot
simply *runs* this file live — `LoadAddOn("SophieSlot0042")` executes `Payload.lua` the instant
it's called, no reload needed, because the folder (and its `## LoadOnDemand: 1` declaration) already
existed when the client launched. The bridge also schedules each written reply to self-expire back
to idle content after a safe delay (`main.js`'s `scheduleSlotExpiry`), so a stale write can never be
resurrected by a later `/reload` re-running old content.

Long replies are split across consecutive slots the same way outbound messages are split across
pixel frames (`chunkIndex`/`chunkTotal`), reassembled by `Sophie_OnReplyChunk` before display.

### 2.2 Slot addressing — deterministic, a pure function of the question's sequence number

- The reply slot **group** (not a single slot) is **a pure function of the question's own
  sequence number**, computed independently by both sides from data each already has — no new
  message type, no handshake:
  ```
  groupCount = SLOT_COUNT / GROUP_SIZE          -- 300 / 3 = 100
  groupIndex = sequence mod groupCount
  base       = groupIndex * GROUP_SIZE
  slots      = { base + 1, base + 2, base + 3 } -- GROUP_SIZE slots, this question's own
  ```
  `Core.lua`'s `SlotGroupForSequence` computes this the instant a question is sent and passes the
  whole 3-slot table straight to `Sophie_StartSlotPolling(expectedSlots)`. The bridge computes
  the identical formula (`slotGroupForSequence` in `main.js`) from the same sequence number it
  already decoded off the incoming pixel frame (§1.3's `SEQUENCE_LO`/`SEQUENCE_HI`), and writes the
  **same finished answer into every slot in the group** (it can't know in advance which of the
  addon's staggered attempts will actually land).
- **`SLOT_COUNT` is 300, `GROUP_SIZE` is 3`** (`bridge/src/slotPool.js`) — giving a ~100-question
  capacity per login. Not tied one-to-one to the wire sequence field's own width the way the
  original 256-slot design was (that field is now 16 bits, 65536 values — see §1.4's revision
  note). Exhaustion (a group index wrapping all the way around `groupCount` within one login) is
  fought mainly by `AskQueue.lua`'s automatic-ask rate limiting, not raw pool size.
- `outbox.sequence` itself — the value this formula is derived from — is persisted in
  `SophieDB.lastSequence` and survives every login, not just `/reload` (see §1.4's own note on
  this being a LIFETIME counter). Read back inside the `ADDON_LOADED` handler specifically, never
  at raw file-load time — `SophieDB` (declared `## SavedVariables: SophieDB` in the `.toc`)
  is only populated from disk by the client right before `ADDON_LOADED` fires for this addon;
  reading it any earlier would just see `nil`.

### 2.3 Delivery — GROUP_SIZE staggered attempts, never a poll loop, no readiness signal at all

**There is no "is a new slot ready yet" signal in the current design** — the `ready.wav`/
`PlaySoundFile` disk-presence probe the original design used for this is gone entirely. Live
testing (2026-11-24) found it fundamentally couldn't do the job: `PlaySoundFile` only ever checks
that a file EXISTS, never its content, so it returned `true` for every slot from the moment it was
created, regardless of whether the bridge had written a real reply yet. Once that's accepted, there
is no reliable "peek without consuming" signal available through any Lua-sandboxed file API on this
client — so the design stopped trying to have one.

**Why not just retry the same slot?** `LoadAddOn` on a given slot name is **destiny-determining** —
it can only ever be attempted once per slot per login, succeed or fail, with no way to "peek" at
content first. A single-slot-per-question design (used through 2026-12-05) therefore got exactly
one scheduled attempt at one guessed delay — if the real answer took longer than that guess, the
reply was lost for good. A 2026-12-05 `bridge.log` latency audit (334 real question/answer pairs)
found the guessed delay was simply too short often enough to matter (13.5% of replies), and that
ordinary vs. `[[sophiethink:1]]`-tagged questions need very different delays (14.5s vs. 21s
observed max) — fixed *that day* with a two-tier single delay, which only narrowed the miss window,
since it was still exactly one shot per question.

**2026-12-06 redesign**: since a slot can't be retried, give each question a *group* of
`GROUP_SIZE` (3) slots instead of one, and make `GROUP_SIZE` staggered attempts — each against a
DIFFERENT, still-fresh slot in that question's own group, never the same slot twice.
`SlotWatcher.lua`'s `Sophie_StartSlotPolling` schedules `GROUP_SIZE` separate
`C_Timer.After(delay, ...)` calls from one of two tables (`NORMAL_ATTEMPT_DELAYS_SECONDS` =
`{12, 20, 30}`, `THINKING_ATTEMPT_DELAYS_SECONDS` = `{20, 28, 38}` — both leave real margin above
their own category's 2026-12-05-measured max at the LAST attempt). Each attempt (`ConsumeSlot`):

1. **Checks `ns.LastCompletedSequence` first** (set by `Core.lua`'s `Sophie_OnReplyChunk`) —
   if it already equals this question's own sequence, an EARLIER attempt in this same group
   already delivered the real answer, so this attempt is skipped entirely, no `LoadAddOn` call at
   all. This is a correctness guard, not just a slot-saving nicety: the bridge wrote the same real
   answer into every slot in the group, so without this check a later attempt would call
   `LoadAddOn` on a slot that ALSO holds real content and re-run `Sophie_OnReplyChunk` a second
   time for an already-displayed reply — a genuine duplicate bubble/voice trigger.
2. Checks `C_AddOns.IsAddOnLoaded(slotName)` — `true` here means this exact slot number was
   already used earlier THIS LOGIN (the group index wrapped all the way around `groupCount`), an
   honest "ran out of one-time addon slots this session" message, never a retry.
3. `C_AddOns.EnableAddOn(slotName)` immediately before `C_AddOns.LoadAddOn(slotName)` — freshly
   discovered `LoadOnDemand` folders sit disabled until something enables them; WoW does not
   auto-enable them the way it does for a single ordinary new addon (confirmed live 2026-11-24).
4. If `LoadAddOn` succeeds, it has already *run* `Payload.lua` live — `Sophie_OnReplyChunk`
   either received the real reply (if the bridge had written it by then) or silently ran an idle
   placeholder (if not — this particular attempt missed; a later attempt in the same group, or
   `Core.lua`'s own `REPLY_TIMEOUT_SECONDS`, is what still catches it or tells the player it never
   arrived).
5. Immediately `C_AddOns.DisableAddOn(slotName)` via `C_Timer.After(0, ...)` — plain post-use
   hygiene, not a state reset. **`DisableAddOn` does NOT clear `IsAddOnLoaded`** — that flag
   stays `true` for the rest of the login regardless of enabled/disabled state (confirmed against
   `ConsumeSlot`'s own comment, caught by review 2026-12-02 after an earlier draft of this
   section wrongly implied otherwise). If a group index ever wraps all the way around `groupCount`
   within the same login, step 2 above genuinely does hit the honest exhaustion message for any
   already-used slot in the recurring group — a full relog, not `/reload`, is the only thing that
   actually resets it.

In practice, most questions only ever consume the FIRST slot of their 3-slot group (guard #1 above
skips the rest once the first lands), so the ~100-question capacity figure is a worst case, not a
typical one. Text delivery can still be lost (voice always plays regardless — synthesis is entirely
bridge-side and never depended on this delivery path at all) if an answer takes longer than even
the LAST attempt's delay; this redesign narrows that window further than the 2026-12-05 mitigation
did, it does not claim to close it to zero.

---

## 3. Bridge → LLM (Qwen-specific; everything above is backend-agnostic)

The bridge decodes the question, builds a plain-text prompt (game-state context, once wired, is
plain text appended here — no tool-calling), and calls a **local OpenAI-compatible HTTP endpoint**
(Ollama or llama.cpp's server, default `http://127.0.0.1:11434`). The response text is then split
back into slot-sized chunks per §2.1. No cloud call, no API key, fully offline after model download.

---

## 4. Non-goals of this v1 base

- No live WoW game-state context yet (character/quest/item data) — v1 proves the transport with
  plain Q&A. Context enrichment is a separate, later piece (read-only Blizzard API calls in Lua,
  appended to the outbound message or a future second pixel-channel for structured state).
- No speech bubble polish, no sprite art — a plain chat-frame line is enough to prove the pipe works.
- No encryption on the pixel channel — the data crossing it is exactly what's already visible in the
  player's own chat window (their own question, the AI's own reply to them), so there's no new
  information exposure versus the player simply typing it normally.
