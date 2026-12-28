'use strict';
// consoleQuickAskPopup.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// 2026-12-09 live Lua errors reported by the user while adding/removing a quick-ask button:
//   1. "Console.lua:247: attempt to index field 'editBox' (a nil value)" in OnAccept - this
//      client's StaticPopup uses the newer GameDialog template, where the edit box is exposed as
//      `self.EditBox` (capital), not the classic lowercase `self.editBox` the code assumed.
//   2. "Console.lua:259: attempt to index field 'button1' (a nil value)" in
//      EditBoxOnEnterPressed - on this same template neither the edit box's parent nor its
//      `owningDialog` exposes a `button1` region at all.
// Both confirmed directly from the real error's own Locals dump pasted by the user. Fixed by
// reading `self.EditBox` (with a lowercase fallback) and by calling the dialog's own registered
// OnAccept directly via `self.owningDialog`, instead of depending on an internal button-region
// name that varies by client/template version.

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
    '_G.__db = { console = {} }',
    'SophieDB = _G.__db',
    'StaticPopupDialogs = {}',
    '_G.__popupsShown = {}',
    'StaticPopup_Show = function(name, text, data) table.insert(_G.__popupsShown, { name = name, text = text, data = data }) end',
    'StaticPopup_Hide = function(name) table.insert(_G.__popupsShown, { hide = name }) end',
    'wipe = function(t) for k in pairs(t) do t[k] = nil end return t end',
    'SlashCmdList = SlashCmdList or {}',
    // Generic self-stubbing frame: any method called on it that was never defined just becomes a
    // no-op returning the frame itself, cheap enough to cover createConsole's full widget tree
    // without hand-stubbing every single Frame/FontString/Button method individually.
    'local stubFrame',
    'stubFrame = function()',
    '  local frame = { GetStringWidth = function() return 10 end }',
    '  frame.CreateFontString = function() return stubFrame() end',
    '  setmetatable(frame, { __index = function(t, k)',
    '    local v = function(...) return frame end',
    '    rawset(t, k, v)',
    '    return v',
    '  end })',
    '  return frame',
    'end',
    'CreateFrame = function(...) return stubFrame() end',
  ].join('\n'));
  loadAddonFiles(L, ['Console.lua']);
  return L;
}

function popupsShown(L) {
  run(L, '_RESULT = #__popupsShown');
  return getGlobal(L, '_RESULT', 'number');
}

function main() {
  test('REGRESSION (real live bug 2026-12-09): adding a quick-ask button reads the edit box via the real `self.EditBox` field (GameDialog template), not the nonexistent lowercase `self.editBox`', () => {
    const L = freshState();
    run(L, [
      'local fakeEditBox = { GetText = function() return "Playtime, how long have I played" end }',
      'local fakeDialog = { EditBox = fakeEditBox }',
      'StaticPopupDialogs.SOPHIE_ADD_QUICKASK.OnAccept(fakeDialog)',
    ].join('\n'));
    run(L, '_RESULT = __db.console.quickAsks and __db.console.quickAsks[#__db.console.quickAsks] and __db.console.quickAsks[#__db.console.quickAsks].label');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), 'Playtime', 'expected the new button to be saved from self.EditBox, not silently fail on a nil field');
    run(L, '_RESULT2 = __db.console.quickAsks[#__db.console.quickAsks].phrase');
    assert.strictEqual(getGlobal(L, '_RESULT2', 'string'), 'how long have I played', 'expected the real phrase half to be saved too');
  });

  test('REGRESSION (real live bug 2026-12-09): pressing Enter in the add-button edit box calls the dialog\'s own OnAccept via self.owningDialog, never a nonexistent self.button1/GetParent().button1', () => {
    const L = freshState();
    run(L, [
      'local fakeEditBox = { GetText = function() return "Status, status" end }',
      'local fakeDialog = { EditBox = fakeEditBox, which = "SOPHIE_ADD_QUICKASK" }',
      'fakeEditBox.owningDialog = fakeDialog',
      // must not throw - this is exactly the live crash site (indexing a nil button1)
      'StaticPopupDialogs.SOPHIE_ADD_QUICKASK.EditBoxOnEnterPressed(fakeEditBox)',
    ].join('\n'));
    run(L, '_RESULT = __db.console.quickAsks and __db.console.quickAsks[#__db.console.quickAsks] and __db.console.quickAsks[#__db.console.quickAsks].label');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), 'Status', 'expected Enter in the edit box to actually add the button via the dialog\'s own OnAccept');
  });

  test('removing a quick-ask button via its popup still works (OnAccept, no edit box involved)', () => {
    const L = freshState();
    run(L, '__db.console.quickAsks = { { label = "Check gear", phrase = "check my gear" }, { label = "Status", phrase = "status" } }');
    run(L, [
      'local toRemove = __db.console.quickAsks[1]',
      'StaticPopupDialogs.SOPHIE_REMOVE_QUICKASK.OnAccept(nil, toRemove)',
    ].join('\n'));
    run(L, '_RESULT = #__db.console.quickAsks');
    assert.strictEqual(getGlobal(L, '_RESULT', 'number'), 1, 'expected exactly one entry left after removing the first');
    run(L, '_RESULT2 = __db.console.quickAsks[1].label');
    assert.strictEqual(getGlobal(L, '_RESULT2', 'string'), 'Status', 'expected the remaining entry to be the one not removed');
  });

  test('REGRESSION (real live bug, 2026-12-15, user report): a quick-ask phrase starting with "/" runs as a real slash command via ChatEdit_SendText, instead of being asked to Sophie as a literal question', () => {
    const L = freshState();
    run(L, [
      '_G.__sentTexts = {}',
      'ChatFrame1EditBox = { SetText = function(self, text) _G.__lastSetText = text end }',
      'ChatEdit_SendText = function(editBox, addHistory) table.insert(_G.__sentTexts, __lastSetText) end',
      '_G.__asked = {}',
      'SlashCmdList.SOPHIE = function(msg) table.insert(_G.__asked, msg) end',
      'ns.DispatchQuickAsk("/reload")',
    ].join('\n'));
    run(L, '_RESULT = #__sentTexts > 0 and __sentTexts[1] or nil');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), '/reload', 'a "/"-prefixed phrase must run as a real slash command');
    run(L, '_RESULT2 = #__asked');
    assert.strictEqual(getGlobal(L, '_RESULT2', 'number'), 0, 'a real slash command must never also be asked to Sophie as a question');
  });

  test('a quick-ask phrase with no leading "/" still asks Sophie as a question, unchanged', () => {
    const L = freshState();
    run(L, [
      '_G.__sentTexts = {}',
      'ChatFrame1EditBox = { SetText = function(self, text) _G.__lastSetText = text end }',
      'ChatEdit_SendText = function(editBox, addHistory) table.insert(_G.__sentTexts, __lastSetText) end',
      '_G.__asked = {}',
      'SlashCmdList.SOPHIE = function(msg) table.insert(_G.__asked, msg) end',
      'ns.DispatchQuickAsk("status")',
    ].join('\n'));
    run(L, '_RESULT = #__asked > 0 and __asked[1] or nil');
    assert.strictEqual(getGlobal(L, '_RESULT', 'string'), 'status', 'an ordinary phrase must still be asked to Sophie');
    run(L, '_RESULT2 = #__sentTexts');
    assert.strictEqual(getGlobal(L, '_RESULT2', 'number'), 0, 'an ordinary phrase must never be run as a slash command');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
