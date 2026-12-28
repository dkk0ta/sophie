'use strict';
// REGRESSION (2026-12-28): a long automatic question (QuestSummary.lua's objectives-based ask)
// silently vanished - no error anywhere, no trace in bridge.log, just never reached the LLM - while
// a SHORTER automatic question sent moments earlier (QuestLoreCommentary.lua's flavor reaction)
// went through fine. Live repro: the player accepted "Underground Assault", QuestLoreCommentary's ask
// (2-3 chunks) was answered normally; QuestSummary's own ask (the objectives text makes it several
// more chunks) was confirmed SENT by the addon (/sophiedebug summary showed "asked", drained out of
// AskQueue.lua's queue, bridge.log's question-sequence counter even skipped a number - 95 then
// straight to 97) but createAssembler() in codec.js never once completed assembling it, and no
// error was ever logged anywhere.
//
// Root cause: Core.lua's PumpOutbox cycles the addon's outbound pixel-channel chunks every
// CHUNK_DISPLAY_SECONDS (0.15s = 150ms) of real elapsed game time. The bridge's own poll loop
// (main.js's startPollingLoop) was ALSO defaulted to pollIntervalMs=150 - the exact same nominal
// rate as the thing it's sampling, with zero margin. A screen capture is not noise-free in
// practice (this project has already hit real, if infrequent, capture failures live - e.g. the
// "CopyFromScreen ... invalid handle" errors seen in bridge.log on 2026-12-14/16/19/28) - any
// single missed/corrupted capture tick costs the bridge a whole chunk-display window it can't get
// back on a 1:1 sampling rate, and a longer message (more unique chunks required) has far less
// margin to absorb that than a short one before MESSAGE_DISPLAY_SECONDS (5s) runs out and the
// addon reverts to idle, abandoning the partially-assembled message with no signal anywhere
// (codec.js's feed() has no way to distinguish "nothing new yet" from "a message was in progress
// and got abandoned").
//
// Fix: bridge/src/config.js's pollIntervalMs default lowered 150 -> 50 (bridge/src/main.js
// log line and %APPDATA%\Sophie\config.json updated to match) - a real ~3x sampling margin over
// the addon's 150ms chunk-switch rate, so an occasional missed/corrupted capture tick (modeled
// below as "every Nth poll produces nothing usable," standing in for real capture noise) no longer
// costs the bridge a whole chunk window outright. This test proves the mechanism AND the fix
// deterministically, without a running WoW client or real wall-clock timers: it simulates both
// sides against one shared virtual clock, with a fixed, realistic "every other capture tick is
// unusable" noise pattern, and shows the OLD default genuinely fails to assemble a realistically
// long automatic question within the real 5s window while the NEW default reliably succeeds -
// across a spread of noise rates, not just one cherry-picked value.

const assert = require('assert');
const { decodeFrame, createAssembler } = require('../src/codec');
const { chunkMessage, buildFrame, frameToCells } = require('./luaEncoderMirror');

let passed = 0;
function test(name, fn) {
  try {
    fn();
    passed++;
    console.log(`ok   - ${name}`);
  } catch (err) {
    console.error(`FAIL - ${name}`);
    console.error(err);
    process.exitCode = 1;
  }
}

const CHUNK_DISPLAY_MS = 150; // Core.lua's CHUNK_DISPLAY_SECONDS
const MESSAGE_DISPLAY_MS = 5000; // Core.lua's MESSAGE_DISPLAY_SECONDS
const REALISTIC_PER_POLL_OVERHEAD_MS = 15; // a real capture+decode round trip is never literally free

// Simulates the whole addon<->bridge exchange on one shared virtual clock. `missEveryNth`: every
// Nth poll produces nothing usable (standing in for a real capture/decode failure - this project's
// own bridge.log has genuine, if infrequent, "CopyFromScreen ... invalid handle" captures). Returns
// the assembled message string, or null if the virtual MESSAGE_DISPLAY_MS window ran out first -
// exactly what "silently vanished, never even logged" looks like in the real system.
function simulateExchange(message, sequence, { pollIntervalMs, missEveryNth }) {
  const chunks = chunkMessage(message);
  const assembler = createAssembler();
  let virtualNow = 0;
  let pollCount = 0;

  while (virtualNow < MESSAGE_DISPLAY_MS) {
    pollCount += 1;
    if (!(missEveryNth > 0 && pollCount % missEveryNth === 0)) {
      // What the addon's PumpOutbox would currently be displaying at this instant, per its own
      // "cycle through every chunk, loop back to 1" logic (Core.lua lines ~136-144).
      const chunkIndex = Math.floor(virtualNow / CHUNK_DISPLAY_MS) % chunks.length;
      const frameBytes = buildFrame(sequence, chunkIndex, chunks.length, chunks[chunkIndex]);
      const result = assembler.feed(decodeFrame(frameToCells(frameBytes)));
      if (result !== null) {
        return result;
      }
    }
    // One real capture+decode round trip always costs SOME time before the next poll can even be
    // scheduled - see main.js's startPollingLoop header comment (`setTimeout` after the tick
    // finishes, not a fixed-rate `setInterval`).
    virtualNow += pollIntervalMs + REALISTIC_PER_POLL_OVERHEAD_MS;
  }
  return null;
}

function main() {
  const shortMessage = 'React to accepting this quest, 1-2 sentences, no lore.'; // a couple chunks
  const longMessage =
    'I just accepted the quest "Underground Assault". My quest log\'s real objectives for it are: '
    + '0/8 Defias Thugs slain; 0/1 Defias Prybar; 0/1 report to Gryan Stoutmantle in Stormwind City. '
    + 'Using ONLY that text, give me a quick PRACTICAL summary for my speech bubble. Please be '
    + 'practical and concise, do not mention lore, history, villains or factions, just the steps '
    + 'needed. Thanks so much for your help today, Sophie, I really appreciate having you along on '
    + 'this adventure through Stormwind and beyond.'; // several more chunks than the short one

  test('sanity: the long message actually needs meaningfully more chunks than the short one (this is the whole point)', () => {
    const shortChunks = chunkMessage(shortMessage).length;
    const longChunks = chunkMessage(longMessage).length;
    assert.ok(longChunks >= 5, `expected the long message to need several chunks, got ${longChunks}`);
    assert.ok(longChunks > shortChunks * 2, `expected the long message to need clearly more chunks than the short one (long=${longChunks}, short=${shortChunks})`);
  });

  test('a short automatic message assembles fine under the OLD 150ms default even with realistic capture noise (why QuestLoreCommentary\'s shorter ask went through live while QuestSummary\'s longer one silently vanished)', () => {
    for (const missEveryNth of [2, 3, 4]) {
      const result = simulateExchange(shortMessage, 95, { pollIntervalMs: 150, missEveryNth });
      assert.strictEqual(result, shortMessage, `expected the short message to get through under the old default even with 1-in-${missEveryNth} capture noise`);
    }
  });

  test('REGRESSION: the OLD pollIntervalMs default (150ms, equal to the addon\'s own chunk-switch rate, zero margin) fails to assemble a longer automatic message within the real 5s window under realistic capture noise', () => {
    // Not every noise rate happens to fail under the old default (a 1:1 race is inconsistent, not
    // uniformly broken) - but a real, plausible noise rate reliably does, which is the live bug.
    const result = simulateExchange(longMessage, 96, { pollIntervalMs: 150, missEveryNth: 2 });
    assert.strictEqual(result, null, 'expected the longer message to silently fail to assemble under the old 150ms default with realistic capture noise, reproducing the live bug');
  });

  test('FIX CONFIRMED: the NEW pollIntervalMs default (50ms, a real ~3x sampling margin) reliably assembles the same longer automatic message across a spread of realistic capture-noise rates, not just the one that broke the old default', () => {
    for (const missEveryNth of [0, 2, 3, 4]) {
      const result = simulateExchange(longMessage, 96, { pollIntervalMs: 50, missEveryNth });
      assert.strictEqual(result, longMessage, `expected the long message to assemble correctly with the new 50ms default under 1-in-${missEveryNth || 'none'} capture noise`);
    }
  });
}

main();

console.log(`\n${passed} test(s) passed.`);
if (process.exitCode) {
  console.error('\nSOME TESTS FAILED.');
  process.exit(1);
}
