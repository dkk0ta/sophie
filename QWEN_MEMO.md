# Sophie — Qwen Build Memo

Status as of 2026-11-27 (bubble-empty-text bug - ROOT CAUSE FOUND, NOT YET FIXED): what looked all
night like "reply text goes empty somewhere" turned out to be something far more fundamental.
Direct live instrumentation - setting a plain global as the literal first line of a generated
reply-slot's Payload.lua, checked immediately after with `/run print(tostring(...))`, no print()
involved at all - proved that **`C_AddOns.LoadAddOn()` on this Forever client can return success
without actually executing the addon's Lua code.** `SlotWatcher.lua`'s own "delivered from slot N"
print fired every time (meaning LoadAddOn returned true, no error) while the payload's own code -
not even its first line - never ran, confirmed repeatedly.

This means the ENTIRE "deliver a reply by generating a new LoadOnDemand addon file and calling
LoadAddOn on it mid-session" transport, built since the 2026-11-24 slot-delivery redesign, has
likely never actually delivered content. Every earlier "confirmed working" claim (2026-11-24's
live-pipeline-confirmed milestone, this morning's redesign handoff) was based only on
SlotWatcher.lua's own "watching"/"delivered" prints, which only prove LoadAddOn succeeded - nobody
had instrumented INSIDE the delivered file itself until tonight. Voice worked throughout this
whole saga because `voice.js` runs bridge-side, independent of this addon chain - it never proved
delivery worked.

Ruled out tonight (don't re-investigate): the new mood-tag stripping/CompanionSprite code (never
even reached), the 12 marker extractors in UI.lua (never reached), a global-visibility quirk like
the old GetItemInfo gap (the global is confirmed reachable via `/run`), an immediate
`DisableAddOn()` racing a deferred load (tried delaying it a frame, no change), a sticky
already-loaded-this-session state (tested right after a confirmed fresh relog, still failed), and
a bridge/addon slot-number mismatch (logs matched exactly every time).

**Full writeup, including real options for the actual fix (none implemented, needs a real
decision, not a blind patch): `sophie_changelogs/2026-11-27-part3.txt`.** Picking this up
tomorrow. Temporary diagnostic prints are still live in Core.lua, UI.lua, SlotWatcher.lua, and
bridge/src/slotPool.js - see that file for the exact list to clean up once a real fix lands.

---

Status as of 2026-11-26 (slot pool 200 -> 400, later same session): **real capacity fix, not a
bug fix.** Live-confirmed cause of the repeated slot exhaustion: ~20 automatic AI-driven features
got ported today, all sharing the same fixed per-session pool sized back when far fewer existed -
a normal loot/quest-heavy session now exhausts 200 well before a relog. Raised `SLOT_COUNT` in
both `bridge/src/slotPool.js` and `addon/SophieQwen/SlotWatcher.lua` (no shared source of truth -
kept in sync by hand). **Caught a real regression before shipping it**: doubling the slot count
doubles the worst-case catch-up time (~80s) - `Core.lua`'s `REPLY_TIMEOUT_SECONDS` (45s) and
`SlotWatcher.lua`'s `ACTIVE_WINDOW_SECONDS` (90s) were both still sized for 200 slots and would
have reintroduced the exact "reply arrived, reported as broken" bug this project already paid for
once. Raised to 100s/110s respectively. Updated every doc/comment reference including correcting
`docs/PROTOCOL.md`'s own now-disproven "200 slots can't be exhausted in normal play" claim.
400 slot folders now generated in the live AddOns folder (confirmed idempotent, old 200
untouched). Full suite still 211 green. **User action still needed, not yet confirmed**: WoW only
scans `Interface/AddOns` at launch - a full close-and-reopen of the client (not just relog) is
required before slots 201-400 become usable.

Also discussed openly with the user: what growing the pool costs (installer re-run + full client
restart, more entries in the AddOns list - mitigated by the existing `## Category: Sophie Qwen`
grouping tag, though whether this non-standard Interface-16001 client actually renders that
grouping is genuinely unverified) and that tightening automatic-feature cooldowns would have been
the lower-cost alternative; user chose to grow the pool anyway.

---

Status as of 2026-11-26 (wowtbc.gg grounding): **new bridge-side capability,
not a Lua port** - `bridge/src/wowtbc/*.js` (client.js/slugs.js/lookup.js/ground.js). The BRIDGE
(plain Node, full internet access) now fetches REAL wowtbc.gg data - confirmed live by direct
fetch, not assumed - when a question explicitly names a class/spec/dungeon/profession, and hands
it to qwen3:8b as grounding text before the model answers. This is categorically different from
"the AI fetches a URL" (which qwen3:8b cannot do at all in this simple chat-completion setup,
no tool-calling) - the distinction that makes this safe where `BlizzardTracker.lua` (ask-the-AI-
to-fetch) was correctly left unported.

Covers all 6 real data categories wowtbc.gg's Forever section has (confirmed by directly
enumerating every landing page's real `<a href>` links, not guessed): talent builds/names (via
class-guides, NOT raw numeric talent data - see below), BiS gear lists, class-guide rotations,
dungeon loot tables, profession recipes, and the Onyxia attunement chain (the only real quest-
chain data the site has - no quest-guide, lore, leveling, or PvP section exists anywhere on
wowtbc.gg, confirmed by direct 404s, not a gap in the search).

Deliberately does NOT surface exact talent percentages/numbers from wowtbc.gg - `TalentTooltipReader.lua`
already reads the real live client tooltip for this server's own tuning, which is "strictly more
reliable than any website" per that file's own header; this new grounding only surfaces real
BUILD NAMES/PATHS a guide recommends, not numbers that could drift from the live client's own
truth. Also deliberately conservative about WHEN it fires: only on an EXPLICIT class/spec/
dungeon/profession name in the question text, never a guessed one (e.g. "infer my likely spec
from this gear" stays unmatched on purpose - a wrong-spec BiS list would be actively misleading).

Config-gated (`config.wowtbc.enabled`, default true, in `%APPDATA%\SophieQwen\config.json`) and
disk-cached (24h TTL) so it doesn't hit the third-party site on every matching question. 36 new
tests (9 client + 12 lookup + 15 ground, including 1 real live integration fetch), full suite now
211 tests green. **The live bridge process was running when this was built - needs a restart to
pick this up**, not yet live-tested in-game.

---

Status as of 2026-11-26 (batches 31-35): **PORT COMPLETE - 105 of 108 original
Sophie feature files ported**, on the user's explicit "finish it" request. The 3 not ported are
deliberate, documented exclusions, not oversights:
1. `BlizzardTracker.lua` - needs real web-fetch, which this build's local `qwen3:8b` model
   structurally does not have; porting it would make Sophie hallucinate fake patch notes.
2. `GuildReputationSynthesis.lua` - flagged policy risk, same as always.
3. `Sophie.lua` - the original monolith; every function it still defines is already replaced by
   this build's own `AskQueue.lua` (confirmed by audit, not assumed).

Also built the previously-missing per-feature options-panel checkbox list (`UI.lua`'s
`registerFeatureSettings`, ~85 toggles). Full detail in `docs/PORT_PROGRESS.md`'s "Batches 31-35"
section - read that for the two real adaptations worth knowing (`FeedbackCorrection.lua`'s honest
"no actual memory write happens here" rewrite, and `Console.lua`'s biggest adaptation of the whole
project). **Not yet live-tested in-game** - this final push covers triggers (merchant windows,
dungeon bosses, guild banks, trades, whispers, Edit Mode) that need real play to exercise. Full
175-test bridge suite green, all consistency sweeps clean, synced to the live AddOns folder.

---

Status as of 2026-11-26 (batch 30): **87 of ~108 original Sophie feature files ported** - added `PlayerFactIndex.lua` (structured per-character fact store), `ItemAdvisor.lua`
(real-stats item advice), `LootRollAdvisor.lua`, `TradeFairnessCheck.lua`, `QuestAdvisor.lua`
(real-stats quest reward comparison + an AI-free automatic turn-in offer). Full detail in
`docs/PORT_PROGRESS.md`'s "Batch 30" section. Required a second new `Core.lua` wiring point (a
`TryAnswerQuestOffer` hook, after batch 29's trivia-answer one) plus a new
`EnrichFactQuestion` outgoing-message enrichment. Not yet live-tested in-game this batch
(several of these need specific contexts - a loot roll, an open trade, a quest turn-in - to
exercise). ~21 feature files remain.

---

Status as of 2026-11-26 (batch 29): **82 of ~108 original Sophie feature files ported** - added `NemesisWantedPoster.lua`, `LoreTriviaGame.lua`, `BetChallenge.lua`,
`AuctionDealFinder.lua`, `PvpRatingAdvisor.lua`. Full detail in `docs/PORT_PROGRESS.md`'s
"Batch 29" section. One genuinely new wiring point: added a `TriviaAwaitingAnswer`/
`SubmitTriviaAnswer` hook to `Core.lua`'s main `/sophieqwen` handler for the trivia game's
"next message is the answer" pattern. One real adaptation: `AuctionDealFinder.lua`'s AH-scan call
swapped to this build's own `ns.AuctionScan.Scan(...)`, not a 1:1 rename of the original's
Witchcraft call. Not yet live-tested in-game this batch. ~26 feature files remain.

---

Status as of 2026-11-26 (batch 28): **77 of ~108 original Sophie feature files ported** - added the "AI writes real public/guild content" family: `TradeChatAdvisor.lua`,
`LfgAdvisor.lua`, `GuildMotdAdvisor.lua`, `RoleplayEmoteWriter.lua`, `ItemFlavorText.lua`. Full
detail in `docs/PORT_PROGRESS.md`'s "Batch 28" section. **One real bug caught before it ever went
live** (self-caught, not found live): `ItemFlavorText.lua`'s ambient path was first written
calling the manual `ns.Ask()` instead of `ns.EnqueueAutomaticAsk()` - would have reintroduced the
exact starvation/cross-talk bug class `AskQueue.lua` exists to prevent; caught by checking how
other already-ported ambient features actually call the AI before syncing. Not yet live-tested
in-game this batch. ~31 feature files remain - see `docs/PORT_PROGRESS.md`'s "Not yet started"
for the full named list.

---

Status as of 2026-11-26 (batch 27): **72 of ~108 original Sophie feature files ported** - added
`GearsetAdvisor.lua`, `TalentAdvisor.lua`, `TalentCritique.lua`, `TalentTooltipReader.lua`.
**Live-confirmed**: `GearsetAdvisor.lua` correctly read a real Hunter's gear and named a real
weakest-slot upgrade. **One real bug found live and fixed same session**: `TalentAdvisor.lua`'s
prompt had no reply-length cap (unlike every other advisor so far) - the model's unbounded "list
every talent, one per line" answer overflowed the bubble even after word-boundary truncation,
in both the bubble and chat. Fixed with the same capped-count + hard-character-limit pattern
`GearsetAdvisor.lua` already used; not yet re-tested live after the fix. Also hit (but didn't need
to fix) the known 200-slot-per-session limit - Sophie's own self-diagnostic message explained it
correctly, a full relog (not `/reload`) resets it.

---

Status as of 2026-11-25 (end of session, feature-port phase): **70 of ~110 original Sophie
feature files ported onto this build**, on top of everything below from earlier the same day.
See `docs/PORT_PROGRESS.md` for the full, batch-by-batch record (26 batches, exact file lists,
rewiring notes per file) - this section is a summary, not the source of truth for port details.

Built the foundation from scratch first (this build had only 4 bare-bones files before today):
`Features.lua`/`ErrorCapture.lua` (feature flags + self-heal), `AskQueue.lua` (single-flight ask
gate + automatic-feature FIFO queue), a full `UI.lua` (bubble/toast/typewriter/markdown-strip/
reply-pipeline), `DebugDispatcher.lua`. Then ported 70 feature files in 26 batches: the whole
economy stack (auction scan -> market demand -> profession advice -> loot/upgrade watching), the
whole combat-nemesis/PvP-tracking stack (enemy sightings -> confirmed kills/deaths -> permanent
class-breakdown log), `NaturalLanguageCommand.lua`'s full routing table, zone/quest storytelling,
companion flavor/ambient chat, and the AI-written-actions family (macro/script/keybind/pet name).
**131 bridge tests pass, zero regressions found across 4 full consistency sweeps this session**
(stray SavedVariables refs, un-prefixed slash commands, `.toc`-vs-disk, duplicate command
definitions, debug-handler completeness, feature-key usage - all checked, all clean).

**Live-confirmed in-game, same session**: the ask-gate fix (see below), `ZoneMapAutoDiscovery.lua`,
`CompanionOrigin.lua` (a real AI-written backstory), and `NaturalLanguageCommand.lua`'s instant
local-command routing (`/sophieqwen my gold` resolving with no AI round-trip). Most of the 70
ported files are NOT yet individually live-tested - syntax-valid and internally consistent is not
the same as confirmed-working in every case; test opportunistically as they come up in play.

**One real bug found and fixed this phase, directly caused by this phase's own first new feature**:
`AskQueue.lua`'s single-flight gate (new today) exposed that `Core.lua`'s `waitingForReply` flag
had no real reset path on a lost reply - harmless before anything gated on it, but a permanent
wedge once something did. Fixed with a sequence-guarded timeout reset; a tempting instant-reset
alternative was tried and deliberately reverted after reasoning through a worse race it would have
introduced (documented directly in `SlotWatcher.lua`'s own comment so it isn't re-attempted).

**Remaining for a future session**: ~40 feature files (endgame/raid: gearset/loot-roll/instance-
recap/dungeon-briefing; remaining economy: item advisor/trade fairness; AI actions: trade ad/guild
MOTD/LFG ad/emote; talent advisor/critique/tooltip; the console window, sprite art, and the full
per-feature options-panel checkbox list that mirrors `Features.lua`). `GuildReputationSynthesis.lua`
carries a flagged policy risk (see `witchcraft/CLAUDE.md`) - don't port it without addressing that
first, or at all.

---

Status as of 2026-11-25 (end of session, transport/bridge phase, same day, earlier): **the whole
pipeline now runs on a real local LLM
(`qwen3:8b` via Ollama), not just echo mode, confirmed live multiple times.** Found and fixed a
real latency bug first: qwen3's hybrid "thinking" mode defaults ON and costs 3-20x the latency
with no accuracy benefit (confirmed live - one thinking-enabled answer was even factually wrong
where the non-thinking one was correct) - fixed by sending `think: false` by default in
`qwenClient.js`. Also built and live-confirmed real pixel-grid **auto-calibration**:
`/sophieqwen calibrate` draws 4 pure-blue corner markers (a color the protocol's own encoding can
never produce for real data) and `installer/calibrate.js` measures the grid's real position from
them - replacing the single hand-measured constant from 2026-11-24. Also fixed a real
double-bridge-instance race (PID lock, `instanceLock.js`) and a calibration-breaking false-
positive from ordinary blue chat text (anti-aliased item-link text matching the marker-color
threshold - fixed with a minimum-blob-size filter). **64 tests pass.**

One thing from 2026-11-24 ("a never-before-used slot shows as already-loaded") was revisited this
session on the sibling Claude build with a definitive, controlled test (genuinely regenerated,
never-loaded addon folders) - the leading theory from that investigation was DISPROVEN, and no
confirmed alternative was found; see `sophie_calibration_noise_and_all_200_loaded_mystery_2026_11_25`
and `sophie_claude_grid_overlap_2026_11_25` in the shared memory store. The SAME underlying
mechanism likely affects this build too, not yet specifically retested here.

**Real, confirmed, fixable bug found on the sibling Claude build that ALSO affects this one**:
both builds draw their outbound pixel grid at the IDENTICAL screen position (same anchor, same
size, same strata) - with one build's main addon disabled, the other's bridge captures the wrong
build's grid and fails checksum (the two builds use different CRC conventions). Claude's build
has since moved its own anchor to a different screen position to fix this - **this build's own
anchor is unchanged (still the original `(4,4)`)**, which is correct (it doesn't need to move,
Claude moved instead) but means: never run this build with "Sophie (Claude)" ALSO enabled unless
Claude's build is confirmed to be using its new, moved anchor.

Earlier (2026-11-24): the real root cause of that whole day's intermittent "replies never arrive"
was found and fixed - WoW's `PlaySoundFile` file-existence check is a one-time snapshot at client
launch, not a live scan; `ready.wav` now always exists, only its content changes. See
`BASE_STATUS.md`'s dated sections and the shared memory store for the full history.

## Hard rule — REVISED 2026-11-25, user override (read this before touching Sophie/*.lua)

The previous version of this rule banned reuse of anything from the Sophie 1.0 / Witchcraft
checkout, full stop. **The user explicitly overrode that today, with an important correction to
the premise it was based on**: `witchcraft/Sophie/*.lua` (the ~110 feature files - QuestAdvisor,
GearsetAdvisor, KillTracker, the bubble/toast/ask-queue infrastructure in Sophie.lua, etc.) is
the user's OWN original work, built and tested over 2-3 weeks - not "Witchcraft." Witchcraft was
only ever the bridge/transport underneath it. The old rule conflated the two; it shouldn't have.

**Revised rule, going forward:**
- `witchcraft/Sophie/*.lua` — real source material. Full port: logic, behavior, UX decisions,
  and the many hard-won bugfixes documented in its own comments all carry over. Only the plumbing
  calls that reached into Witchcraft's bridge (`witchcraft:Ask(...)`,
  `LibStub("AceAddon-3.0"):GetAddon("Witchcraft")`) get rewired to this build's own transport
  (`SendMessage`/the slot-reply mechanism) - same behavior, different wire.
- `witchcraft/Witchcraft/*.lua` (`Core.lua`, `Pixel.lua`, `Ring.lua`, `View.lua`, `Context.lua`,
  `Options.lua`, `AddonsState.lua`, `Errors.lua`, `Evidence.lua`, `CooldownCarrier.lua`,
  `Binding.lua`/`Bindings.xml`, `Libs/`, `Media/`, `Witchcraft.toc`) — the user's explicit words:
  **"treat witchcraft/Witchcraft/ as if it doesn't exist."** Zero reuse, not opened, not
  referenced, not adapted. This build already has its own independently-built replacement for
  everything that folder did (`PixelCodec.lua`/`Core.lua`/`SlotWatcher.lua`).
- No Witchcraft naming/terminology anywhere in the ported result - comments, variable names,
  slash commands, SavedVariables keys all get this build's own branding, even where the
  underlying logic is a straight port.

The "independence rule" below (own pixel-grid transport, not copied from Witchcraft's) is
unaffected by this - it was always about the TRANSPORT, which this rule still never touches.

## Independence rule (unchanged)
Independent from `.sophie_claude` — no shared code, state, or transport. The Claude build was
scaffolded in a separate agent session from the same written protocol spec, not by sharing files.

## Architecture (built, 2026-11-24)

Two hard WoW sandbox limits forced this shape: an addon can't make a network call or do live file
I/O (only SavedVariables, flushed at logout/reload), and it can't load an addon folder created
after the client launched (`LoadAddOn` only works on folders already on disk when the client
scanned `Interface/AddOns`). So:

- **Outbound** (addon → bridge): an 8x8 grid of colored pixels in the screen's top-left corner
  encodes the player's question (not a visible terminal, not OCR) — see `docs/PROTOCOL.md`.
- **Inbound** (bridge → addon): a pre-created pool of 200 `## LoadOnDemand: 1` addon folders; the
  bridge rewrites one's files and the addon calls `LoadAddOn` on it instantly, no reload.
- **Backend**: a local Ollama/llama.cpp server (`qwen3:8b` by default) called via plain HTTP from
  the bridge — no CLI session, no tool-calling, no agentic loop.
- **Delivery to the end user**: bridge runs invisibly (tray icon via `systray2`, silent `.vbs`
  autostart launcher) — no console window ever shown, matching the "no terminal" requirement.

## Seven real bugs found and fixed (2 pre-live, 5 during live testing) - see BASE_STATUS.md for full detail

Pre-live (unit tests): Fletcher-16 checksum blind spot (0x00<->0xFF flips invisible, switched to
CRC-16/ARC) and a hand-built `.ico`'s undoubled `biHeight` (loaded as 16x8, fixed).

During live testing, in order found: (1) pixel-grid calibration wrong - assumed 6px/cell at (4,4),
real was 7.125px/cell at (5,5), measured and fixed; (2) a 0-byte file still read as "ready" via
`PlaySoundFile` - switched "not ready" to mean file-absent, not file-empty; (3) **the big one** -
`C_AddOns.LoadAddOn` was returning `false, "DISABLED"` for every slot, because ~200 new addon
folders appearing at once don't get auto-enabled like a single new addon would - fixed with
`C_AddOns.EnableAddOn(slotName)` immediately before every `LoadAddOn` call; (4) the outbound
sequence counter reset to small numbers on every `/reload` while the bridge's dedup memory is
process-lifetime long, causing a genuine new message to collide with an old sequence and get
silently dropped - fixed by persisting the counter in SavedVariables; (5) the bridge spawned a new
PowerShell process every 150ms poll, causing an observed capture failure - slowed to 600ms
(documented as a mitigation, not the real fix - a persistent capture process still needs building).

## What's genuinely unverified (be honest about this before building further)

Auto-calibration (built 2026-11-25) replaces the old hand-measured constant, but window-position
auto-detection is still not built - `capture.js` still assumes WoW is fullscreen/borderless at
screen `(0,0)`. The "all N slots loaded" mechanism is still genuinely not understood (see above).
See `BASE_STATUS.md` for the full, current list.

## Next step
1. Continue the feature-file port (see `docs/PORT_PROGRESS.md`'s "Not yet started" section) -
   batch 27 onward, same verified-batch discipline (syntax-check + full test suite + consistency
   sweep + sync, every batch).
2. Live-test more of the 70 already-ported files as they come up in normal play - most are
   syntax-valid and wired correctly but not individually confirmed live yet.
3. Give this build's grid a distinct screen anchor check/confirmation relative to Claude's new
   `(80,4)` position - this build's own `(4,4)` anchor is fine as-is, but re-verify after any
   future change to either build's `PixelCodec.lua`.
4. Retest the "all N slots loaded" mechanism on THIS build specifically (it was only directly
   retested on the sibling Claude build this session) - see
   `sophie_calibration_noise_and_all_200_loaded_mystery_2026_11_25` for the exact bounded-test
   method that disproved the leading theory there.
5. Build window-position auto-detection (currently assumes fullscreen at screen `(0,0)`).
6. A proactive low-capacity warning before a player wastes a 45s wait on an exhausted slot
   budget - noted as a nice-to-have in `docs/PORT_PROGRESS.md`, not built, to avoid scope creep.
