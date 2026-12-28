'use strict';
// mailboxGoldSplit.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// 2026-12-08 feature: splitting SessionRecap.lua's single gold-this-session number into
// "everything else" vs "from mailbox" (MailboxGoldTracker.lua), after live feedback that an AH
// sale payout landing mid-session made the combined net-worth delta read confusingly.
//
// MailboxGoldTracker.lua tracks real GetMoney() before/after the mailbox UI is open (MAIL_SHOW /
// MAIL_CLOSED), not a guessed mail-sender string match - this test drives that real event pair via
// a small CreateFrame/RegisterEvent/SetScript stub shared by both loaded files.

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
    'ns.FeatureEnabled = function() return true end',
    'local DB = {}',
    'ns.CharacterStore = function() return DB end',
    '_G.__said = {}',
    'ns.ShowToast = function(_, message) table.insert(_G.__said, message) end',
    '_G.__money = 100000', // 10g starting gold, controllable
    'GetMoney = function() return _G.__money end',
    // Minimal real event dispatch: CreateFrame() returns a frame any file can RegisterEvent/
    // SetScript("OnEvent", ...) on; _G.__fireEvent(name) invokes every registered frame's handler -
    // same real event-driven wiring the live addon uses (PLAYER_ENTERING_WORLD, MAIL_SHOW/CLOSED).
    [
      '_G.__eventHandlers = {}',
      'CreateFrame = function()',
      '  local frame = {}',
      '  function frame:RegisterEvent(event)',
      '    _G.__eventHandlers[event] = _G.__eventHandlers[event] or {}',
      '    table.insert(_G.__eventHandlers[event], self)',
      '  end',
      '  function frame:UnregisterEvent(event)',
      '    local list = _G.__eventHandlers[event]',
      '    if list then',
      '      for i = #list, 1, -1 do if list[i] == self then table.remove(list, i) end end',
      '    end',
      '  end',
      '  function frame:SetScript(_, cb) self.onEvent = cb end',
      '  return frame',
      'end',
      '_G.__fireEvent = function(event)',
      '  local list = _G.__eventHandlers[event]',
      '  if list then',
      // Snapshot before iterating - a real handler may UnregisterEvent(event) itself (removing
      // itself from this same list), which would otherwise skip the NEXT registered frame if
      // iterated live via ipairs (a test-harness-only pitfall, not a real Blizzard dispatch issue).
      '    local snapshot = {}',
      '    for i, frame in ipairs(list) do snapshot[i] = frame end',
      '    for _, frame in ipairs(snapshot) do',
      '      if frame.onEvent then frame.onEvent(frame, event) end',
      '    end',
      '  end',
      'end',
    ].join('\n'),
  ].join('\n'));
  loadAddonFiles(L, ['MailboxGoldTracker.lua', 'SessionRecap.lua']);
  run(L, '_G.__fireEvent("PLAYER_ENTERING_WORLD")'); // captures the real baseline (startMoney = 100000)
  return L;
}

function fire(L, event) {
  run(L, `_G.__fireEvent(${JSON.stringify(event)})`);
}

function setMoney(L, copper) {
  run(L, `_G.__money = ${copper}`);
}

function recap(L) {
  run(L, 'SlashCmdList.SOPHIERECAP()');
  run(L, '_RESULT = __said[#__said]');
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('no mailbox activity this session: the gold line is a single plain number, unchanged from before', () => {
    const L = freshState();
    setMoney(L, 150000); // +5g, entirely from combat/vendoring, no mailbox involved
    const line = recap(L);
    assert.ok(line.includes('+5g 0s 0c'), `expected the old plain single-number format, got: ${line}`);
    assert.ok(!line.includes('mailbox'), `must not mention mailbox when none was ever opened, got: ${line}`);
  });

  test('REGRESSION (real live feedback): a mailbox gold payout mid-session is split out from everything else', () => {
    const L = freshState();
    setMoney(L, 105000); // +50s from ordinary combat/vendoring BEFORE the mailbox is ever opened
    fire(L, 'MAIL_SHOW');
    setMoney(L, 125000); // +2g arrives while the mailbox is open (a real AH sale payout)
    fire(L, 'MAIL_CLOSED');
    const line = recap(L);
    assert.ok(line.includes('+50s 0c (+2g 0s 0c from mailbox)'),
      `expected the non-mailbox gold (+50s) split from the mailbox gold (+2g), got: ${line}`);
  });

  test('money spent while the mailbox is open (postage/COD) stays in the "everything else" bucket, not subtracted from mailbox gold', () => {
    const L = freshState();
    fire(L, 'MAIL_SHOW');
    setMoney(L, 99970); // spent 30c on postage while the mailbox was open - a DECREASE, not income
    fire(L, 'MAIL_CLOSED');
    const line = recap(L);
    assert.ok(!line.includes('from mailbox'), 'a pure expense while the mailbox is open must not count as mailbox income at all');
    assert.ok(line.includes('-30c'), `expected the postage expense to show up in the plain total, got: ${line}`);
  });

  test('ns.MailboxGoldThisSession() reads 0 before any mailbox visit, and the real total after one', () => {
    const L = freshState();
    run(L, '_RESULT = ns.MailboxGoldThisSession()');
    assert.strictEqual(getGlobal(L, '_RESULT', 'number'), 0, 'expected 0 before any mailbox activity');
    fire(L, 'MAIL_SHOW');
    setMoney(L, 130000); // +3g
    fire(L, 'MAIL_CLOSED');
    run(L, '_RESULT = ns.MailboxGoldThisSession()');
    assert.strictEqual(getGlobal(L, '_RESULT', 'number'), 30000, 'expected the real copper amount gained while the mailbox was open');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
