'use strict';
// debugDispatcherConsoleCapture.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for
// the 2026-12-07 feature (user request): /sophiedebug <name> output was getting cut off in the
// narrow in-game chat frame (profession cooldown's recipe list needed multiple screenshots to
// read). DebugDispatcher.lua now also captures every print() line the handler emits and pushes the
// full transcript into the Console's "history" tab via ns.AppendConsoleHistory, in addition to the
// normal chat print (never a replacement for it).

const assert = require('assert');
const { createState, newWowLuaState, run, loadAddonFiles, getGlobal } = require('./luaVm');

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

function freshState() {
  const state = createState();
  const L = newWowLuaState(state);
  run(L, [
    'ns = ns or {}',
    '_G.__printed = {}',
    'print = function(...)',
    '  local parts = {}',
    '  for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end',
    '  table.insert(_G.__printed, table.concat(parts, " "))',
    'end',
    '_G.__history = {}',
    'ns.AppendConsoleHistory = function(role, text) table.insert(_G.__history, { role = role, text = text }) end',
    'SlashCmdList = SlashCmdList or {}',
    'SlashCmdList.SOPHIESOMEDEBUG = function(rest)',
    '  print("line one")',
    '  print("line two", rest)',
    'end',
    'SlashCmdList.SOPHIEERRORDEBUG = function()',
    '  print("before the error")',
    '  error("boom")',
    'end',
  ].join('\n'));
  loadAddonFiles(L, ['DebugDispatcher.lua']);
  run(L, 'ns.DEBUG_NAMES.somedebug = "SOPHIESOMEDEBUG"');
  run(L, 'ns.DEBUG_NAMES.errordebug = "SOPHIEERRORDEBUG"');
  return L;
}

function printed(L) {
  run(L, '_RESULT = table.concat(__printed, "||")');
  const joined = getGlobal(L, '_RESULT', 'string');
  return joined ? joined.split('||') : [];
}

function historyEntries(L) {
  run(L, '_RESULT = #__history');
  return getGlobal(L, '_RESULT', 'number');
}

function lastHistoryText(L) {
  run(L, '_RESULT = __history[#__history] and __history[#__history].text');
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('REGRESSION (user request 2026-12-07): a debug command\'s print() output still reaches chat as before', () => {
    const L = freshState();
    run(L, 'SlashCmdList.SOPHIEDEBUG("somedebug extra")');
    const lines = printed(L);
    assert.ok(lines.includes('line one'), `expected real chat output preserved, got: ${JSON.stringify(lines)}`);
    assert.ok(lines.includes('line two extra'), `expected real chat output preserved, got: ${JSON.stringify(lines)}`);
  });

  test('REGRESSION: the same output is ALSO captured into the Console history tab, not just chat', () => {
    const L = freshState();
    run(L, 'SlashCmdList.SOPHIEDEBUG("somedebug extra")');
    assert.strictEqual(historyEntries(L), 1, 'expected exactly one new history entry for one debug command');
    const text = lastHistoryText(L);
    assert.ok(text.includes('line one'), `expected captured transcript in history, got: ${text}`);
    assert.ok(text.includes('line two extra'), `expected captured transcript in history, got: ${text}`);
    assert.ok(text.includes('[debug:somedebug]'), `expected the debug name tagged in the history entry, got: ${text}`);
  });

  test('REGRESSION: print() is restored to normal even when the debug handler errors, and the error still propagates', () => {
    const L = freshState();
    run(L, '_G.__ok, _G.__err = pcall(SlashCmdList.SOPHIEDEBUG, "errordebug")');
    run(L, '_RESULT = __ok');
    assert.strictEqual(getGlobal(L, '_RESULT', 'boolean'), false, 'expected the handler\'s error to still propagate out of the dispatcher');
    // print() must be back to the real one - proven by a plain call afterward still reaching chat.
    run(L, 'print("after the error, print still works")');
    const lines = printed(L);
    assert.ok(lines.includes('after the error, print still works'), `expected print() restored after an error, got: ${JSON.stringify(lines)}`);
    assert.ok(lines.includes('before the error'), `expected the pre-error line still captured to chat, got: ${JSON.stringify(lines)}`);
  });

  test('a debug command with no print() output at all does not add an empty history entry', () => {
    const L = freshState();
    run(L, 'SlashCmdList.SOPHIESILENTDEBUG = function() end');
    run(L, 'ns.DEBUG_NAMES.silentdebug = "SOPHIESILENTDEBUG"');
    run(L, 'SlashCmdList.SOPHIEDEBUG("silentdebug")');
    assert.strictEqual(historyEntries(L), 0, 'expected no history entry when the handler printed nothing');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
