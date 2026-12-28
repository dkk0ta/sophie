'use strict';
// talentAdvisorModernProbe.test.js -- real Lua-VM regression coverage (luaVm.js/fengari) for the
// 2026-12-10 extension to TalentAdvisor.lua's /sophiedebug talents probe. This project
// confirmed live (2026-12-07) that this server has NO classic talent API at all - only the modern,
// post-Dragonflight C_Traits trait-tree API exists - leaving 5 files (GearBisEnrichment.lua,
// LootRollAdvisor.lua, TalentAdvisor.lua, TalentCritique.lua, TalentTooltipReader.lua) quietly
// non-functional. Before rewriting any of them, this probe walks the real documented C_Traits
// chain (GetActiveConfigID -> GetConfigInfo -> GetTreeNodes -> GetNodeInfo -> GetEntryInfo ->
// GetDefinitionInfo -> GetSpellInfo) so the next real probe run gives real data to build from -
// same verify-before-building discipline as every other API migration in this project.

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
  run(L, [
    'ns = ns or {}',
    'ns.FeatureEnabled = function() return true end',
    'ns.Ask = function() return true end',
    'ns.EnqueueAutomaticAsk = function() end',
    'ns.SafeCall = function(_, fn) local ok, err = pcall(fn); if not ok then print(err) end end',
    'SlashCmdList = {}',
    'SLASH_SOPHIETALENTS1 = nil',
    '_G.__printed = {}',
    'print = function(...)',
    '  local parts = {}',
    '  for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end',
    '  table.insert(_G.__printed, table.concat(parts, " "))',
    'end',
  ].join('\n'));
  loadAddonFiles(L, ['TalentAdvisor.lua']);
  return L;
}

function runDebug(L) {
  run(L, '_G.__printed = {}');
  run(L, 'SlashCmdList.SOPHIETALENTSDEBUG()');
  run(L, '_RESULT = table.concat(_G.__printed, "\\n")');
  return getGlobal(L, '_RESULT', 'string');
}

function main() {
  test('the debug dump never errors when NONE of the modern talent API exists on this client', () => {
    const L = freshState();
    const output = runDebug(L);
    assert.ok(output.includes('C_Traits (modern talent-tree API): false'), `expected an honest false, got: ${output}`);
    assert.ok(!output.toLowerCase().includes('attempt to call'), `expected no Lua crash/error leaking into the output, got: ${output}`);
  });

  test('when C_ClassTalents.GetActiveConfigID exists but C_Traits does not, the probe reports honestly and stops rather than crashing', () => {
    const L = freshState();
    run(L, 'C_ClassTalents = { GetActiveConfigID = function() return 1 end }');
    const output = runDebug(L);
    assert.ok(output.includes("GetActiveConfigID() -> 1"), `expected the real configID reported, got: ${output}`);
    assert.ok(!output.toLowerCase().includes('attempt to call'), `expected no crash, got: ${output}`);
  });

  test('a full real chain (configID -> treeIDs -> nodes -> purchased node -> real spell name) resolves and prints the real talent name, never a guess', () => {
    const L = freshState();
    run(L, [
      'C_ClassTalents = { GetActiveConfigID = function() return 101 end }',
      'C_Traits = {',
      '  GetConfigInfo = function(configID)',
      '    if configID ~= 101 then return nil end',
      '    return { name = "Shadow", type = 1, treeIDs = { 55 } }',
      '  end,',
      '  GetTreeNodes = function(treeID) if treeID == 55 then return { 7001, 7002 } end return {} end,',
      '  GetNodeInfo = function(configID, nodeID)',
      '    if nodeID == 7001 then',
      '      return { ranksPurchased = 1, maxRanks = 1, entryIDs = { 9001 } }',
      '    elseif nodeID == 7002 then',
      '      return { ranksPurchased = 0, maxRanks = 1, entryIDs = { 9002 } }', // never spent - must be skipped
      '    end',
      '    return nil',
      '  end,',
      '  GetEntryInfo = function(configID, entryID)',
      '    if entryID == 9001 then return { definitionID = 555, isAvailable = true } end',
      '    return nil',
      '  end,',
      '  GetDefinitionInfo = function(definitionID)',
      '    if definitionID == 555 then return { spellID = 15407 } end', // 15407 = real Mind Flay spellID
      '    return nil',
      '  end,',
      '}',
      'GetSpellInfo = function(spellID) if spellID == 15407 then return "Mind Flay" end return nil end',
    ].join('\n'));
    const output = runDebug(L);
    assert.ok(output.includes('name=Shadow'), `expected the real config/spec name surfaced, got: ${output}`);
    assert.ok(output.includes('tree 55: 2 node(s)'), `expected the real tree node count, got: ${output}`);
    assert.ok(output.includes('Mind Flay'), `expected the real resolved spell name for the purchased node, got: ${output}`);
    assert.ok(!output.includes('node 7002'), `expected the UN-purchased node (ranksPurchased=0) skipped entirely, got: ${output}`);
  });

  test('REGRESSION (2026-12-11 live bug): when the legacy global GetSpellInfo does not exist on this client, C_Spell.GetSpellName resolves the real name instead', () => {
    const L = freshState();
    run(L, [
      'C_ClassTalents = { GetActiveConfigID = function() return 101 end }',
      'C_Traits = {',
      '  GetConfigInfo = function() return { name = "Shadow", type = 1, treeIDs = { 55 } } end,',
      '  GetTreeNodes = function() return { 7001 } end,',
      '  GetNodeInfo = function() return { ranksPurchased = 1, maxRanks = 1, entryIDs = { 9001 } } end,',
      '  GetEntryInfo = function(_, entryID) if entryID == 9001 then return { definitionID = 555 } end return nil end,',
      '  GetDefinitionInfo = function(definitionID) if definitionID == 555 then return { spellID = 15407 } end return nil end,',
      '}',
      'GetSpellInfo = nil', // confirmed live: this client has no such global at all
      'C_Spell = { GetSpellName = function(spellID) if spellID == 15407 then return "Mind Flay" end return nil end }',
    ].join('\n'));
    const output = runDebug(L);
    assert.ok(output.includes('name=Mind Flay'), `expected C_Spell.GetSpellName to resolve the real name with no legacy global present, got: ${output}`);
    assert.ok(!output.includes('failed at'), `expected a clean resolution, no failure annotation, got: ${output}`);
  });

  test('a node with ranksPurchased>0 but no resolvable spellID/name degrades to "?" rather than guessing a name', () => {
    const L = freshState();
    run(L, [
      'C_ClassTalents = { GetActiveConfigID = function() return 101 end }',
      'C_Traits = {',
      '  GetConfigInfo = function() return { name = "Shadow", type = 1, treeIDs = { 55 } } end,',
      '  GetTreeNodes = function() return { 7001 } end,',
      '  GetNodeInfo = function() return { ranksPurchased = 1, maxRanks = 1, entryIDs = {} } end,', // no entryIDs to resolve
      '}',
    ].join('\n'));
    const output = runDebug(L);
    assert.ok(output.includes('name=?'), `expected an honest "?" when nothing resolves, got: ${output}`);
  });

  test('a pcall error anywhere in the real chain (e.g. GetTreeNodes throwing) is caught and reported, never crashes the whole debug command', () => {
    const L = freshState();
    run(L, [
      'C_ClassTalents = { GetActiveConfigID = function() return 101 end }',
      'C_Traits = {',
      '  GetConfigInfo = function() return { name = "Shadow", type = 1, treeIDs = { 55 } } end,',
      '  GetTreeNodes = function() error("boom") end,',
      '}',
    ].join('\n'));
    const output = runDebug(L);
    assert.ok(output.includes('name=Shadow'), `expected the config info still printed before the error, got: ${output}`);
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
