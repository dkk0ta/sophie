'use strict';
// itemEffectReader.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the live
// hallucination reported 2026-12-04: asked what "Flask of Natural Accuracy" does, Sophie invented
// a flat "10% chance to hit" bonus - the real item (confirmed against wowhead.com/forever and the
// Nov 17 hotfix archive) grants +30 Stamina and only +2% Hit, zone-restricted. This drives the
// real ItemEffectReader.lua against a fake GameTooltip (same shape WoW's own tooltip frame has:
// SetHyperlink/ClearLines/NumLines/Hide + numbered TextLeft FontStrings), proving the REAL
// tooltip text reaches the prompt verbatim, and that an unresolvable item degrades honestly
// instead of ever fabricating an answer.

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

// Minimal JS -> Lua table-literal serializer, just enough for this test's own fixture shapes
// (strings, arrays of strings, nested objects, null) - JSON.stringify's output isn't valid Lua
// (bare "null", `{"k":v}` object syntax), so a real conversion is needed, not a format reuse.
function toLua(value) {
  if (value === null || value === undefined) return 'nil';
  if (typeof value === 'string') return JSON.stringify(value);
  if (Array.isArray(value)) return `{${value.map(toLua).join(', ')}}`;
  if (typeof value === 'object') {
    const parts = Object.keys(value).map((k) => `[${JSON.stringify(k)}] = ${toLua(value[k])}`);
    return `{${parts.join(', ')}}`;
  }
  return String(value);
}

// itemsByQuery: { [queryText]: { name, link, tooltipLines: [...] } | null } - null simulates the
// client having no cached data for that query at all (ns.GetItemInfo returning nil).
function freshState(itemsByQuery) {
  const L = newWowLuaState(createState());
  run(L, [
    'ns = ns or {}',
    `local ITEMS = ${toLua(itemsByQuery)}`,
    // ns.GetItemInfo (BagItemCache.lua's real shim) - this test fakes it directly rather than
    // loading BagItemCache.lua, since only the shim's OWN return shape matters here.
    'ns.GetItemInfo = function(query) local item = ITEMS[query]; '
      + 'if not item then return nil end; return item.name, item.link end',
    '_G.__capturedPrompt = nil',
    'ns.Ask = function(prompt) _G.__capturedPrompt = prompt; return true end',
    // A fake GameTooltip frame - SetHyperlink looks up the real tooltip lines for whatever link
    // was resolved above and populates the numbered TextLeft FontStrings the same way the real
    // client would, so readItemTooltipText's own NumLines/TextLeft-scan loop exercises real logic.
    'local LINK_TO_LINES = {}',
    'for _, item in pairs(ITEMS) do if item then LINK_TO_LINES[item.link] = item.tooltipLines end end',
    'CreateFrame = function(_, name)',
    '  local lines = {}',
    '  return {',
    '    SetOwner = function() end,',
    '    ClearLines = function() lines = {} end,',
    '    Hide = function() end,',
    '    SetHyperlink = function(_, link)',
    '      local real = LINK_TO_LINES[link]',
    '      if not real then return false end',
    '      lines = real',
    '      for i, text in ipairs(real) do',
    `        _G[name .. "TextLeft" .. i] = { GetText = function() return text end }`,
    '      end',
    '      return true',
    '    end,',
    '    NumLines = function() return #lines end,',
    '  }',
    'end',
  ].join('\n'));
  loadAddonFiles(L, ['ItemEffectReader.lua']);
  return L;
}

function explain(L, query) {
  run(L, `ns.ExplainItemEffect(${JSON.stringify(query)})`);
  run(L, '_RESULT = __capturedPrompt');
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('REGRESSION (the exact live bug): the REAL tooltip text reaches the prompt, not a guessed effect', () => {
    const L = freshState({
      'Flask of Natural Accuracy': {
        name: 'Flask of Natural Accuracy',
        link: '|cffa335ee|Hitem:274273::::::::60:::::::::|h[Flask of Natural Accuracy]|h|r',
        tooltipLines: [
          'Flask of Natural Accuracy',
          '+30 Stamina',
          '+2% Hit Chance only in Mount Hyjal, Hyjal Summit, and the Barrow Deeps',
          'Duration: 2 hrs',
        ],
      },
    });
    const prompt = explain(L, 'Flask of Natural Accuracy');
    assert.ok(prompt, 'a real prompt must have been sent');
    assert.ok(prompt.includes('+30 Stamina'), `expected the real stat line, got: ${prompt}`);
    assert.ok(prompt.includes('+2% Hit Chance only in Mount Hyjal'), `expected the real zone-restricted hit line, got: ${prompt}`);
    assert.ok(!prompt.includes('10%'), 'the fabricated "10% hit" number must never appear anywhere in the real data handed to the model');
    assert.ok(prompt.toLowerCase().includes("don't recompute or guess"), 'must instruct the model not to override the real numbers');
    assert.ok(prompt.toLowerCase().includes('do not know where it drops'), `expected an explicit scope caveat about not knowing the drop source, got: ${prompt}`);
  });

  test('an item the client has never cached (ns.GetItemInfo returns nil) degrades to "couldn\'t find," never fabricates', () => {
    const L = freshState({ 'Flask of Natural Accuracy': null });
    run(L, 'ns.ExplainItemEffect("Totally Made Up Item")');
    run(L, '_RESULT = __capturedPrompt');
    const prompt = getGlobal(L, '_RESULT', 'string');
    assert.strictEqual(prompt, undefined, 'no AI ask should ever be sent for an item the client has no real data for');
  });

  test('an empty query is rejected locally, never sent to the AI as an empty/guessed ask', () => {
    const L = freshState({});
    run(L, 'ns.ExplainItemEffect("")');
    run(L, '_RESULT = __capturedPrompt');
    const prompt = getGlobal(L, '_RESULT', 'string');
    assert.strictEqual(prompt, undefined);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
