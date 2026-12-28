'use strict';
// slotWatcherTimingDebug.test.js -- regression coverage for the 2026-12-05 timing-debug
// instrumentation added to SlotWatcher.lua/Core.lua, in response to Codex's review
// (`.agent/codex_slot_delivery_review_2026-12-05.txt`) asking for one precise live repro
// comparing send time, bridge write time (already in bridge.log), delivery-attempt time, and
// whether the reply actually landed. Reuses the EXISTING opt-in `SophieDB.voiceSyncTimingDebug`
// toggle (`/sophiedebug timing`) rather than a new command - purely additional print() calls,
// gated off by default, no change to delivery behavior itself.
//
// REWRITTEN 2026-12-06 (group-of-3 redesign - see SlotWatcher.lua's own header note):
// `Sophie_StartSlotPolling` now takes a table of GROUP_SIZE (3) slot numbers and schedules 3
// staggered attempts, not one. `stubCAddOns` below gained a `realContentSlots` set: in the real
// addon, a successful `LoadAddOn` on a slot HOLDING REAL CONTENT is what makes the slot's own
// Payload.lua call `Sophie_OnReplyChunk` (which sets `ns.LastCompletedSequence`) - a slot
// holding only the idle placeholder never does. This stub simulates exactly that distinction (not
// just "LoadAddOn succeeded without erroring") so these tests can exercise the real SUCCESS/MISS/
// already-delivered-skip behavior across a 3-attempt group, the same way the real client would.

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

function stubCapturingPrint(L, lines) {
  pushJs(L, (L) => {
    const n = lua.lua_gettop(L);
    const parts = [];
    for (let i = 1; i <= n; i++) parts.push(to_jsstring(lua.lua_tostring(L, i)));
    lines.push(parts.join(' '));
    return 0;
  });
  lua.lua_setglobal(L, to_luastring('print'));
}

// Unlike luaVm.js's own default C_Timer stub (which never invokes the callback at all - no event
// loop in that harness), this one calls the callback SYNCHRONOUSLY and immediately - needed here
// because the very behavior under test (ConsumeSlot's prints) only runs inside that callback.
// Attempts fire in registration order, i.e. attempt 1 fully completes (including any simulated
// content-landing side effect) before attempt 2 is even scheduled.
function stubImmediateTimer(L) {
  lua.lua_newtable(L);
  pushJs(L, (L) => {
    lua.lua_pushvalue(L, 2);
    lua.lua_call(L, 0, 0);
    return 0;
  });
  lua.lua_setfield(L, -2, to_luastring('After'));
  pushJs(L, () => 0);
  lua.lua_setfield(L, -2, to_luastring('NewTicker'));
  lua.lua_setglobal(L, to_luastring('C_Timer'));
}

// `realContentSlots` (Set of slot numbers, default empty): which slots' LoadAddOn call should
// simulate real content landing (setting ns.LastCompletedSequence = sequenceOnRealContent) - the
// same thing the real Payload.lua's own OnReplyChunk call would do, never faked for an idle slot.
function stubCAddOns(L, { loaded = true, reason = null, realContentSlots = new Set(), sequenceOnRealContent = 42 } = {}) {
  lua.lua_newtable(L);
  pushJs(L, (L) => { lua.lua_pushboolean(L, false); return 1; }); // IsAddOnLoaded: never already-loaded
  lua.lua_setfield(L, -2, to_luastring('IsAddOnLoaded'));
  pushJs(L, () => 0);
  lua.lua_setfield(L, -2, to_luastring('EnableAddOn'));
  pushJs(L, (L) => {
    const slotName = to_jsstring(lua.lua_tostring(L, 1));
    const num = parseInt(slotName.replace('SophieSlot', ''), 10);
    if (loaded && realContentSlots.has(num)) {
      lua.lua_getglobal(L, to_luastring('ns'));
      lua.lua_pushnumber(L, sequenceOnRealContent);
      lua.lua_setfield(L, -2, to_luastring('LastCompletedSequence'));
      lua.lua_pop(L, 1);
    }
    lua.lua_pushboolean(L, loaded);
    if (reason) lua.lua_pushstring(L, to_luastring(reason)); else lua.lua_pushnil(L);
    return 2;
  });
  lua.lua_setfield(L, -2, to_luastring('LoadAddOn'));
  pushJs(L, () => 0);
  lua.lua_setfield(L, -2, to_luastring('DisableAddOn'));
  lua.lua_setglobal(L, to_luastring('C_AddOns'));
}

function freshState(printLines, { debugOn = true, lastCompletedSequence = undefined, caddonsOpts = {} } = {}) {
  const L = newWowLuaState(createState());
  stubCapturingPrint(L, printLines);
  stubImmediateTimer(L);
  stubCAddOns(L, caddonsOpts);
  run(L, [
    'ns = ns or {}',
    `ns.LastCompletedSequence = ${lastCompletedSequence === undefined ? 'nil' : lastCompletedSequence}`,
    `SophieDB = { voiceSyncTimingDebug = ${debugOn ? 'true' : 'false'} }`,
  ].join('\n'));
  loadAddonFiles(L, ['SlotWatcher.lua']);
  return L;
}

function main() {
  test('REGRESSION: the timing-debug toggle off produces no debug prints at all', () => {
    const lines = [];
    const L = freshState(lines, { debugOn: false, lastCompletedSequence: 42 });
    run(L, 'Sophie_StartSlotPolling({5, 6, 7}, false, 42)');
    assert.strictEqual(lines.length, 0, `expected zero debug prints when the toggle is off, got: ${JSON.stringify(lines)}`);
  });

  test('REGRESSION: the FIRST attempt to land on real content reports SUCCESS', () => {
    const lines = [];
    // Only slot 5 (the first attempt) simulates real content landing - matches the common case of
    // the fastest attempt being the one that actually catches the answer.
    const L = freshState(lines, { debugOn: true, lastCompletedSequence: undefined, caddonsOpts: { loaded: true, realContentSlots: new Set([5]) } });
    run(L, 'Sophie_StartSlotPolling({5, 6, 7}, false, 42)');
    const resultLine = lines.find((l) => l.includes('delivery ATTEMPT result') && l.includes('slot=5'));
    assert.ok(resultLine, `expected a result line for slot 5, got: ${JSON.stringify(lines)}`);
    assert.ok(resultLine.includes('SUCCESS'), `expected SUCCESS, got: ${resultLine}`);
  });

  test('REGRESSION (the real correctness fix): once an earlier attempt succeeds, LATER attempts in the same group are SKIPPED, not re-delivered', () => {
    const lines = [];
    const L = freshState(lines, { debugOn: true, lastCompletedSequence: undefined, caddonsOpts: { loaded: true, realContentSlots: new Set([5]) } });
    run(L, 'Sophie_StartSlotPolling({5, 6, 7}, false, 42)');
    const slot6SkippedLine = lines.find((l) => l.includes('slot=6') && l.includes('ATTEMPT skipped'));
    const slot7SkippedLine = lines.find((l) => l.includes('slot=7') && l.includes('ATTEMPT skipped'));
    assert.ok(slot6SkippedLine, `expected slot 6's attempt to be skipped (already delivered), got: ${JSON.stringify(lines)}`);
    assert.ok(slot7SkippedLine, `expected slot 7's attempt to be skipped (already delivered), got: ${JSON.stringify(lines)}`);
    // Never a second "result: SUCCESS" line - that would mean Sophie_OnReplyChunk-equivalent
    // content ran twice for the same sequence (a real duplicate bubble/voice bug).
    const resultLines = lines.filter((l) => l.includes('delivery ATTEMPT result'));
    assert.strictEqual(resultLines.length, 1, `expected exactly one real delivery result for this question, got: ${JSON.stringify(resultLines)}`);
  });

  test('REGRESSION (the actual real-world case): every attempt reports MISS when the sequence never completed (every slot stays idle)', () => {
    const lines = [];
    const L = freshState(lines, { debugOn: true, lastCompletedSequence: undefined, caddonsOpts: { loaded: true, realContentSlots: new Set() } });
    run(L, 'Sophie_StartSlotPolling({5, 6, 7}, false, 42)');
    const resultLines = lines.filter((l) => l.includes('delivery ATTEMPT result'));
    assert.strictEqual(resultLines.length, 3, `expected all 3 attempts to actually run (none skipped) when nothing ever lands, got: ${JSON.stringify(lines)}`);
    resultLines.forEach((l) => assert.ok(l.includes('MISS'), `expected MISS, got: ${l}`));
  });

  test('reports MISS when a DIFFERENT sequence completed (a later question overwrote the flag first)', () => {
    const lines = [];
    const L = freshState(lines, { debugOn: true, lastCompletedSequence: 99, caddonsOpts: { loaded: true, realContentSlots: new Set() } });
    run(L, 'Sophie_StartSlotPolling({5, 6, 7}, false, 42)');
    const resultLine = lines.find((l) => l.includes('delivery ATTEMPT result'));
    assert.ok(resultLine && resultLine.includes('MISS'), `expected MISS (mismatched sequence), got: ${JSON.stringify(lines)}`);
  });

  test('the scheduled-print reports the real delay value for each of the 3 attempts, distinct from Core.lua\'s own send-time print', () => {
    const lines = [];
    const L = freshState(lines, { debugOn: true, lastCompletedSequence: 42, caddonsOpts: { loaded: true, realContentSlots: new Set() } });
    run(L, 'Sophie_StartSlotPolling({5, 6, 7}, true, 42)'); // thinking-mode schedule
    const scheduledLines = lines.filter((l) => l.includes('delivery SCHEDULED'));
    assert.strictEqual(scheduledLines.length, 3, `expected 3 SCHEDULED lines, got: ${JSON.stringify(lines)}`);
    assert.ok(scheduledLines[0].includes('delay=20s'), `expected the first thinking-mode attempt's delay reported, got: ${scheduledLines[0]}`);
    assert.ok(scheduledLines[2].includes('delay=38s'), `expected the last thinking-mode attempt's delay reported, got: ${scheduledLines[2]}`);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
