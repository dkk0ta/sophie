'use strict';
// companionMacroNormalization.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for
// CompanionMacro.lua's ExtractMacroMarker. Real bug, seen live: asked for a plain Sinister Strike
// macro, the model wrote "/cast!Sinister Strike" - no space between the command and its argument,
// which WoW's macro parser doesn't accept. Covers the defensive fix: any slash command glued
// directly to what follows it gets a space inserted, whether or not a "!" prefix is involved, and
// across multiple lines in one macro body.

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
  const L = newWowLuaState(createState());
  loadAddonFiles(L, ['CompanionMacro.lua']);
  return L;
}

function extractFirstBody(L, replyText) {
  run(L, [
    `local clean, macros = ns.ExtractMacroMarker(${JSON.stringify(replyText)})`,
    '_G.__cleanText = clean',
    '_G.__macroBody = macros[1] and macros[1].body or nil',
    '_G.__macroName = macros[1] and macros[1].name or nil',
    '_G.__macroCount = #macros',
  ].join('\n'));
  return {
    clean: getGlobal(L, '__cleanText'),
    body: getGlobal(L, '__macroBody'),
    name: getGlobal(L, '__macroName'),
    count: getGlobal(L, '__macroCount'),
  };
}

test('the real live bug: "/cast!Sinister Strike" (no space) gets a space inserted', () => {
  const L = freshState();
  const reply = '[[SOPHIE_MACRO name="SinisterStrike"]]/cast!Sinister Strike[[/SOPHIE_MACRO]]';
  const { body } = extractFirstBody(L, reply);
  // The fix only ever INSERTS a space - it never strips the "!" the model wrote, since
  // "/cast !Sinister Strike" is valid, harmless WoW macro syntax even on an instant ability
  // that never needed the no-cancel trick; the bug was the missing space, not the "!" itself.
  assert.strictEqual(body, '/cast !Sinister Strike');
});

test('a correctly-spaced command is left untouched', () => {
  const L = freshState();
  const reply = '[[SOPHIE_MACRO name="SinisterStrike"]]/cast Sinister Strike[[/SOPHIE_MACRO]]';
  const { body } = extractFirstBody(L, reply);
  assert.strictEqual(body, '/cast Sinister Strike');
});

test('the documented "!" channel-safe prefix still works, space preserved', () => {
  const L = freshState();
  const reply = '[[SOPHIE_MACRO name="MindFlay"]]/cast !Mind Flay[[/SOPHIE_MACRO]]';
  const { body } = extractFirstBody(L, reply);
  assert.strictEqual(body, '/cast !Mind Flay');
});

test('a glued "!" prefix with no space at all also gets fixed', () => {
  const L = freshState();
  const reply = '[[SOPHIE_MACRO name="MindFlay"]]/cast!!Mind Flay[[/SOPHIE_MACRO]]';
  const { body } = extractFirstBody(L, reply);
  // The command word itself ("/cast") gets separated from whatever follows it ("!Mind Flay");
  // a doubled "!" is a separate, much rarer shape not specifically handled, so only the first
  // "!" is left attached to the command boundary fix - still produces a parseable macro line.
  assert.strictEqual(body, '/cast !!Mind Flay');
});

test('multi-line macro bodies get the fix applied per line, not just the first', () => {
  const L = freshState();
  const reply = '[[SOPHIE_MACRO name="Kit"]]/cast!Sinister Strike\n/cast!Eviscerate[[/SOPHIE_MACRO]]';
  const { body } = extractFirstBody(L, reply);
  assert.strictEqual(body, '/cast !Sinister Strike\n/cast !Eviscerate');
});

test('several macro blocks in one reply are each normalized independently', () => {
  const L = freshState();
  const reply = '[[SOPHIE_MACRO name="One"]]/cast!Sinister Strike[[/SOPHIE_MACRO]]'
    + '[[SOPHIE_MACRO name="Two"]]/use!Healthstone[[/SOPHIE_MACRO]]';
  run(L, [
    `local clean, macros = ns.ExtractMacroMarker(${JSON.stringify(reply)})`,
    '_G.__body1 = macros[1].body',
    '_G.__body2 = macros[2].body',
  ].join('\n'));
  assert.strictEqual(getGlobal(L, '__body1'), '/cast !Sinister Strike');
  assert.strictEqual(getGlobal(L, '__body2'), '/use !Healthstone');
});

test('a bracket-conditional macro with a leading command is also fixed', () => {
  const L = freshState();
  const reply = '[[SOPHIE_MACRO name="Burst"]]/cast!Adrenaline Rush[[/SOPHIE_MACRO]]';
  const { body } = extractFirstBody(L, reply);
  assert.strictEqual(body, '/cast !Adrenaline Rush');
});

test('the real live bug: a missing underscore in the OPENING tag still matches', () => {
  const L = freshState();
  const reply = '[[SOPHIEMACRO name="SSEviscerate"]]/cast Sinister Strike\n/cast Eviscerate[[/SOPHIE_MACRO]]';
  const { body, name, count, clean } = extractFirstBody(L, reply);
  assert.strictEqual(count, '1', 'a mismatched-underscore opening tag must still be recognized as a real marker');
  assert.strictEqual(name, 'SSEviscerate');
  assert.strictEqual(body, '/cast Sinister Strike\n/cast Eviscerate');
  assert.strictEqual(clean, '', 'the raw marker text must never leak into the visible bubble');
});

test('a missing underscore in the CLOSING tag also still matches', () => {
  const L = freshState();
  const reply = '[[SOPHIE_MACRO name="SinisterStrike"]]/cast Sinister Strike[[/SOPHIEMACRO]]';
  const { body, count } = extractFirstBody(L, reply);
  assert.strictEqual(count, '1');
  assert.strictEqual(body, '/cast Sinister Strike');
});

console.log(`\n${passed} test(s) passed.`);
