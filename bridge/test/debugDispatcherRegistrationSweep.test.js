'use strict';
// debugDispatcherRegistrationSweep.test.js -- standing regression lock, built 2026-12-08 after a
// real live bug: WeaponDropFinder.lua defined SlashCmdList.SOPHIEWEAPONDROPDEBUG (following
// every other feature file's convention), but its name was never added to
// DebugDispatcher.lua's ns.DEBUG_NAMES table - so /sophiedebug weapondrop answered "no debug
// check named weapondrop" even though the handler existed and worked fine standalone. Same bug
// class as hallucinationBaitSweep.test.js: a real, repeatable mistake this project can make again
// the next time a feature file is added, caught automatically instead of only by a live report.
//
// Scans every addon .lua file for a `SlashCmdList.SOPHIE..DEBUG = ` definition (comment-aware,
// same convention as hallucinationBaitSweep.test.js) and asserts each one's handler name appears
// somewhere in DebugDispatcher.lua's own DEBUG_NAMES value list.

const assert = require('assert');
const fs = require('fs');
const path = require('path');

const ADDON_DIR = path.join(__dirname, '..', '..', 'addon', 'Sophie');
const DISPATCHER_FILE = path.join(ADDON_DIR, 'DebugDispatcher.lua');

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

function listLuaFiles(dir) {
  const out = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) out.push(...listLuaFiles(full));
    else if (entry.name.endsWith('.lua')) out.push(full);
  }
  return out;
}

// Matches a real debug-handler DEFINITION ("SlashCmdList.SOPHIEXDEBUG = function" or
// "= ..."), not merely a reference to one (e.g. DebugDispatcher.lua's own
// `SlashCmdList[handlerKey]` lookup, or a comment documenting one).
const HANDLER_DEFINITION = /SlashCmdList\.(SOPHIE\w*DEBUG)\s*=/;

function findHandlerDefinitions(file) {
  const lines = fs.readFileSync(file, 'utf8').split('\n');
  const names = [];
  for (const line of lines) {
    const trimmed = line.trim();
    if (trimmed.startsWith('--')) continue;
    const match = line.match(HANDLER_DEFINITION);
    if (match) names.push(match[1]);
  }
  return names;
}

function main() {
  test('every SlashCmdList.SOPHIE*DEBUG handler defined in the addon is registered in DebugDispatcher.lua\'s ns.DEBUG_NAMES', () => {
    const dispatcherText = fs.readFileSync(DISPATCHER_FILE, 'utf8');

    const allDefined = [];
    for (const file of listLuaFiles(ADDON_DIR)) {
      if (file === DISPATCHER_FILE) continue; // its own lookup table isn't a definition
      for (const name of findHandlerDefinitions(file)) {
        allDefined.push({ file: path.relative(ADDON_DIR, file), name });
      }
    }

    const missing = allDefined.filter(({ name }) => !dispatcherText.includes(`"${name}"`));
    if (missing.length > 0) {
      const detail = missing.map((m) => `${m.file}: ${m.name}`).join('\n');
      assert.fail(
        `Found ${missing.length} debug handler(s) defined but never registered in ` +
        `DebugDispatcher.lua's ns.DEBUG_NAMES - /sophiedebug <name> would silently answer ` +
        `"no debug check named" for these even though the handler itself works fine:\n${detail}`
      );
    }
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
