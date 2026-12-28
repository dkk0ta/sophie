'use strict';
// slotsDebugCommand.test.js -- behavioral test for SlotWatcher.lua's `/sophieslotsdebug`
// command (SOPHIESLOTSDEBUG), the diagnostic built 2026-12-02 to settle the long-open "all N
// slots loaded" mystery (CURRENT.md item 3) for real on this build, instead of just reasoning
// about it from log evidence.
//
// CODEX REVIEW 2026-12-02 (round 1) found a real gap in the first version: comparing loadedCount
// against the PLAYER'S OWN memory of "how many questions have I asked" was a false-alarm risk,
// and the old code never checked whether loaded slots formed one contiguous run - a scattered
// false positive (a partial mystery reproduction) would read identically to plain exhaustion.
//
// LIVE TEST RIGHT AFTER THAT FIX FOUND A SECOND REAL BUG (same day): the fix used
// `SophieDB.lastSequence` as "real questions asked this login" - a real login showed
// lastSequence=448 with 0 slots loaded, proving it's a LIFETIME total (never reset anywhere),
// not a per-login count. Fixed for real this time: Core.lua now maintains a genuine
// non-persisted `ns.sessionQuestionsSent`, and this test file mirrors that (NOT
// SophieDB.lastSequence) - plus a new case for "fewer loaded than expected," a real distinct
// finding the old catch-all "else" branch would have silently misreported as a match.
//
// REWRITTEN 2026-12-06 (group-of-3 redesign - see SlotWatcher.lua's own header note): SLOT_COUNT
// is now 300 (was 1000) and each question reserves a GROUP_SIZE=3 slot block instead of one, with
// a variable 1-3 slots actually consumed depending on real LLM latency (ConsumeSlot's new
// already-delivered guard skips an attempt once an earlier one in the same group already
// succeeded). That makes the OLD exact-match + contiguous-run checks actively wrong: a fast
// question legitimately consumes only 1 of its 3 reserved slots, which the old contiguity check
// would have misread as a "scattered false positive." The command now compares loadedCount
// against a RANGE (realQuestionsAsked to realQuestionsAsked * GROUP_SIZE) and no longer checks
// contiguity at all - these tests reflect that.

const assert = require('assert');
const { lua, to_luastring, to_jsstring } = require('fengari');
const { newWowLuaState, createState, run, loadAddonFiles } = require('./luaVm');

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

function pushJs(L, fn) {
  lua.lua_pushjsfunction(L, fn);
}

// Stubs C_AddOns with a JS-backed IsAddOnLoaded reading from `loadedSlots` (a plain JS Set of
// slot numbers) - EnableAddOn/LoadAddOn/DisableAddOn are never exercised by this command (it only
// ever reads IsAddOnLoaded, see ConsumeSlot vs. this command), so they're harmless no-ops.
function stubCAddOns(L, loadedSlots) {
  lua.lua_newtable(L);
  pushJs(L, (L) => {
    const name = to_jsstring(lua.lua_tostring(L, 1));
    const num = parseInt(name.replace('SophieSlot', ''), 10);
    lua.lua_pushboolean(L, loadedSlots.has(num));
    return 1;
  });
  lua.lua_setfield(L, -2, to_luastring('IsAddOnLoaded'));
  pushJs(L, () => 0);
  lua.lua_setfield(L, -2, to_luastring('EnableAddOn'));
  pushJs(L, (L) => { lua.lua_pushboolean(L, true); return 1; });
  lua.lua_setfield(L, -2, to_luastring('LoadAddOn'));
  pushJs(L, () => 0);
  lua.lua_setfield(L, -2, to_luastring('DisableAddOn'));
  lua.lua_setglobal(L, to_luastring('C_AddOns'));
}

// Overrides the harness's default print-swallowing stub so a test can actually see what the
// command said - without this, newWowLuaState's own print is deliberately a no-op.
function capturePrint(L) {
  const calls = [];
  pushJs(L, (L) => {
    calls.push(to_jsstring(lua.lua_tostring(L, 1)));
    return 0;
  });
  lua.lua_setglobal(L, to_luastring('print'));
  return calls;
}

// `sessionQuestionsSent` mirrors Core.lua's own ns.sessionQuestionsSent - a plain, non-persisted
// per-session counter (NOT SophieDB.lastSequence, which a real live test on 2026-12-02 proved
// is a lifetime total across every login, never reset - see this file's own header note on the
// bug that live result found in the FIRST fix).
function setup(loadedSlotNumbers, sessionQuestionsSent) {
  const L = newWowLuaState(createState());
  stubCAddOns(L, new Set(loadedSlotNumbers));
  const calls = capturePrint(L);
  loadAddonFiles(L, ['SlotWatcher.lua']);
  run(L, `ns.sessionQuestionsSent = ${sessionQuestionsSent}`);
  run(L, 'SlashCmdList.SOPHIESLOTSDEBUG()');
  return calls;
}

function main() {
  test('fresh login, nothing loaded, nothing asked - reports healthy', () => {
    const calls = setup([], 0);
    assert.ok(calls.some((c) => c.includes('none loaded, none asked - healthy')), calls.join('\n'));
  });

  test('REGRESSION (the actual fix): real matching use - 5 real questions, loadedCount within [5,15] (group-of-3 range) - reports "matches real use", not a false alarm', () => {
    // A question can legitimately consume 1-3 of its reserved 3-slot group depending on real
    // latency - this picks a count (7) that's neither "exactly 1 each" nor "every group maxed
    // out," deliberately NOT a contiguous run (consuming slot 1 of one question's group and
    // slots 1+2 of another's is completely normal now), to prove the contiguity assumption is
    // genuinely gone.
    const calls = setup([2, 3, 4, 8, 11, 14, 20], 5);
    const summary = calls.join('\n');
    assert.ok(summary.includes('matches real use'), summary);
    assert.ok(!summary.includes('MORE slots report loaded'), 'must not falsely flag an excess for honest, non-contiguous group-based use: ' + summary);
  });

  test('more slots loaded than possible for any real question count is flagged', () => {
    const allSlots = Array.from({ length: 300 }, (_, i) => i + 1);
    const calls = setup(allSlots, 0); // fresh login, zero real questions, but everything loaded
    const summary = calls.join('\n');
    assert.ok(summary.includes('MORE slots report loaded'), summary);
  });

  test('a fast session where every question resolved on its FIRST attempt (loadedCount == realQuestionsAsked, nothing contiguous) is NOT flagged', () => {
    // Each of 5 questions only ever consumed the first slot of its own 3-slot group - the old
    // contiguity check would have called this "SCATTERED" since the loaded slots aren't one
    // run; under the group-based range check it's exactly the healthy minimum.
    const calls = setup([1, 4, 7, 10, 13], 5);
    const summary = calls.join('\n');
    assert.ok(summary.includes('matches real use'), summary);
    assert.ok(!summary.includes('FEWER') && !summary.includes('MORE'), summary);
  });

  test('REGRESSION (the live-found bug, the actual fix in this round): FEWER slots loaded than the minimum possible for real questions asked is its own distinct finding, never silently read as "matches real use"', () => {
    // This is exactly the live result that exposed the lastSequence bug: real questions asked
    // (448 live, 5 here) but only a couple of slots actually loaded - the old code's catch-all
    // "else" branch would have called this a match; it must not. minExpected for 5 questions is 5
    // (even in the best case, every question consumes at least 1 slot), so 2 loaded is below it.
    const calls = setup([2, 3], 5);
    const summary = calls.join('\n');
    assert.ok(summary.includes('FEWER slots report loaded'), summary);
    assert.ok(!summary.includes('matches real use'), 'must not silently call this a match: ' + summary);
  });

  test('a wrapped session (more than groupCount=100 real questions) skips the range check instead of risking a false mismatch', () => {
    const allSlots = Array.from({ length: 300 }, (_, i) => i + 1); // all 300 loaded
    const calls = setup(allSlots, 150); // past groupCount (100) - range check skipped, matches
    const summary = calls.join('\n');
    assert.ok(summary.includes('matches real use'), summary);
    assert.ok(summary.includes('wrapped'), 'should explicitly note the range was not checked: ' + summary);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
