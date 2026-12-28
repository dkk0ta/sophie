'use strict';
// slotWatcherThinkingDelay.test.js -- regression coverage for SlotWatcher.lua's delivery-attempt
// delay schedule.
//
// ORIGINALLY (2026-12-05): a two-tier SINGLE delay, added after a real `bridge.log` latency audit
// (334 real question/answer pairs) confirmed Codex's review (`.agent/codex_slot_delivery_review_
// 2026-12-05.txt`): the old fixed 10s one-shot delivery delay was too short for real Qwen latency,
// not a frame-lag/polling issue - 45 of 334 real replies (13.5%) took longer than 10s to arrive,
// guaranteeing those exact replies were silently lost. `[[sophiethink:1]]`-tagged questions
// (CompanionReactions.lua/ZoneFactDropper.lua's own chain-of-thought opt-in) were measured far
// slower (max 21s) than ordinary ones (max 14.5s).
//
// REWRITTEN 2026-12-06 (group-of-3 redesign - see SlotWatcher.lua's own header note): a single
// guessed delay could still miss an unusually slow reply with no recourse (LoadAddOn can't be
// safely retried against the same slot). Now each question reserves a GROUP_SIZE=3 slot group and
// gets GROUP_SIZE STAGGERED attempts, each against a different slot - `Sophie_StartSlotPolling`
// now takes a table of GROUP_SIZE slot numbers, not one number.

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

// Captures every delay C_Timer.After is called with, into the given JS array - never invokes the
// callback (matches luaVm.js's own default C_Timer stub behavior: no event loop in this harness).
function stubCapturingTimer(L, capturedDelays) {
  lua.lua_newtable(L);
  pushJs(L, (L) => {
    capturedDelays.push(lua.lua_tonumber(L, 1));
    return 0;
  });
  lua.lua_setfield(L, -2, to_luastring('After'));
  pushJs(L, () => 0);
  lua.lua_setfield(L, -2, to_luastring('NewTicker'));
  lua.lua_setglobal(L, to_luastring('C_Timer'));
}

function freshState(capturedDelays) {
  const L = newWowLuaState(createState());
  stubCapturingTimer(L, capturedDelays);
  run(L, [
    'ns = ns or {}',
    'ns.sessionQuestionsSent = 0',
  ].join('\n'));
  loadAddonFiles(L, ['SlotWatcher.lua']);
  return L;
}

function main() {
  test('REGRESSION (the actual live bug): an ordinary question\'s delays are all longer than the old too-short 10s', () => {
    const delays = [];
    const L = freshState(delays);
    run(L, 'Sophie_StartSlotPolling({5, 6, 7})');
    assert.strictEqual(delays.length, 3, 'expected exactly GROUP_SIZE (3) C_Timer.After calls');
    delays.forEach((d) => assert.ok(d > 10, `expected every delay to exceed the old 10s, got: ${delays}`));
  });

  test('an ordinary question\'s 3 attempts are staggered in strictly increasing order', () => {
    const delays = [];
    const L = freshState(delays);
    run(L, 'Sophie_StartSlotPolling({5, 6, 7})');
    assert.ok(delays[0] < delays[1] && delays[1] < delays[2], `expected strictly increasing delays, got: ${delays}`);
  });

  test('REGRESSION: a thinking-mode question\'s schedule is shifted later than an ordinary one\'s', () => {
    const normalDelays = [];
    run(freshState(normalDelays), 'Sophie_StartSlotPolling({5, 6, 7})');

    const thinkingDelays = [];
    const L2 = freshState(thinkingDelays);
    run(L2, 'Sophie_StartSlotPolling({5, 6, 7}, true)');

    assert.ok(thinkingDelays[0] > normalDelays[0],
      `expected the thinking-mode FIRST attempt to be later than the ordinary FIRST attempt, got thinking=${thinkingDelays} normal=${normalDelays}`);
  });

  test('the ordinary schedule\'s LAST attempt comfortably covers the measured real-world ordinary max (14.5s)', () => {
    const delays = [];
    const L = freshState(delays);
    run(L, 'Sophie_StartSlotPolling({5, 6, 7})');
    assert.ok(delays[delays.length - 1] >= 14.5, `expected the last ordinary attempt to cover the observed 14.5s max, got: ${delays}`);
  });

  test('the thinking-mode schedule\'s LAST attempt comfortably covers the measured real-world thinking-mode max (21s)', () => {
    const delays = [];
    const L = freshState(delays);
    run(L, 'Sophie_StartSlotPolling({5, 6, 7}, true)');
    assert.ok(delays[delays.length - 1] >= 21, `expected the last thinking-mode attempt to cover the observed 21s max, got: ${delays}`);
  });

  test('an explicit false for useThinkingDelay behaves the same as omitting it', () => {
    const delaysOmitted = [];
    run(freshState(delaysOmitted), 'Sophie_StartSlotPolling({5, 6, 7})');
    const delaysFalse = [];
    run(freshState(delaysFalse), 'Sophie_StartSlotPolling({5, 6, 7}, false)');
    assert.deepStrictEqual(delaysOmitted, delaysFalse);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
