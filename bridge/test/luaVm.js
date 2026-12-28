'use strict';
// luaVm.js -- a minimal, real Lua 5.1-ish VM harness for behavioral-testing addon .lua files,
// using fengari (a pure-JS Lua VM, see package.json). Closes a standing gap flagged repeatedly in
// this project's own status docs: luaSyntax.test.js only parses Lua (catches syntax errors), it
// can never catch a real LOGIC bug (e.g. CharacterStore.lua actually isolating two characters'
// data) without something that can execute the Lua and fake just enough of the WoW API.
//
// Deliberately minimal - only stubs the exact WoW globals a given file actually calls (UnitName,
// GetRealmName, etc.), each backed by a plain mutable JS object (`state`) a test can edit between
// calls to simulate e.g. "the player relogged as a different character." Anything a loaded file
// calls that isn't stubbed here will throw a clear "attempt to call a nil value" Lua error rather
// than silently doing nothing - tests should add the stub they need, not work around a silent gap.

const fs = require('fs');
const path = require('path');
const { lua, lauxlib, lualib, to_luastring, to_jsstring } = require('fengari');

const ADDON_DIR = path.join(__dirname, '..', '..', 'addon', 'Sophie');

// Shared mutable "current unit" state every stub below reads from - tests mutate this object
// directly (e.g. `state.name = 'Jaina'`) to simulate a different character being logged in.
function createState() {
  return {
    name: 'Thrall', realm: 'Forever', classToken: 'WARRIOR', raceToken: 'Orc',
    faction: 'Horde', level: 10, now: 1000,
  };
}

function pushJs(L, fn) {
  lua.lua_pushjsfunction(L, fn);
}

function newWowLuaState(state) {
  const L = lauxlib.luaL_newstate();
  lualib.luaL_openlibs(L);

  pushJs(L, (L) => { lua.lua_pushstring(L, to_luastring(state.name)); return 1; });
  lua.lua_setglobal(L, to_luastring('UnitName'));

  pushJs(L, (L) => { lua.lua_pushstring(L, to_luastring(state.realm)); return 1; });
  lua.lua_setglobal(L, to_luastring('GetRealmName'));

  pushJs(L, (L) => {
    lua.lua_pushnil(L); // localized display name - unused by this project's own code
    lua.lua_pushstring(L, to_luastring(state.classToken));
    return 2;
  });
  lua.lua_setglobal(L, to_luastring('UnitClass'));

  pushJs(L, (L) => {
    lua.lua_pushnil(L);
    lua.lua_pushstring(L, to_luastring(state.raceToken));
    return 2;
  });
  lua.lua_setglobal(L, to_luastring('UnitRace'));

  pushJs(L, (L) => { lua.lua_pushstring(L, to_luastring(state.faction)); return 1; });
  lua.lua_setglobal(L, to_luastring('UnitFactionGroup'));

  pushJs(L, (L) => { lua.lua_pushnumber(L, state.level); return 1; });
  lua.lua_setglobal(L, to_luastring('UnitLevel'));

  pushJs(L, (L) => { lua.lua_pushnumber(L, state.now); return 1; });
  lua.lua_setglobal(L, to_luastring('time'));

  pushJs(L, () => 0); // print - swallowed, never needed by assertions
  lua.lua_setglobal(L, to_luastring('print'));

  // C_Timer.NewTicker/After - never actually invoked by these tests (no event loop here), so both
  // just accept and ignore the callback rather than calling it.
  lua.lua_newtable(L);
  pushJs(L, () => 0);
  lua.lua_setfield(L, -2, to_luastring('NewTicker'));
  pushJs(L, () => 0);
  lua.lua_setfield(L, -2, to_luastring('After'));
  lua.lua_setglobal(L, to_luastring('C_Timer'));

  // SlashCmdList - a real plain table every addon file writes command handlers into
  // (SlashCmdList.SOMENAME = function(...) ... end); none of this harness's tests actually
  // invoke a slash command, so a bare table (not a function) is enough to satisfy the assignment.
  lua.lua_newtable(L);
  lua.lua_setglobal(L, to_luastring('SlashCmdList'));

  return L;
}

function run(L, code) {
  const rc = lauxlib.luaL_dostring(L, to_luastring(code));
  if (rc !== lua.LUA_OK) {
    const msg = to_jsstring(lua.lua_tostring(L, -1));
    throw new Error(`Lua error: ${msg}\n--- code ---\n${code}`);
  }
}

// Loads one or more addon .lua files (relative to the real addon source dir) into this state,
// each as its own chunk receiving ("<filename>", ns) as its `...` varargs - exactly how
// Sophie.toc's real load order calls every file (`local _, ns = ...`). All files loaded into
// the same `L` share the SAME `ns` table, same as the real addon.
function loadAddonFiles(L, relativePaths) {
  run(L, 'ns = ns or {}');
  for (const relativePath of relativePaths) {
    const source = fs.readFileSync(path.join(ADDON_DIR, relativePath), 'utf8');
    lauxlib.luaL_loadstring(L, to_luastring(source));
    lua.lua_pushstring(L, to_luastring(relativePath));
    lua.lua_getglobal(L, to_luastring('ns'));
    const rc = lua.lua_pcall(L, 2, 0, 0);
    if (rc !== lua.LUA_OK) {
      const msg = to_jsstring(lua.lua_tostring(L, -1));
      throw new Error(`Lua error loading ${relativePath}: ${msg}`);
    }
  }
}

// Reads a global as a JS value after `run`-ing a snippet that assigns it - the simplest reliable
// way to pull a result back out of Lua for an assertion, without hand-rolling stack-based return
// value extraction for every call site. `kind` is 'string' | 'boolean' | 'number'.
function getGlobal(L, name, kind) {
  lua.lua_getglobal(L, to_luastring(name));
  let value;
  if (lua.lua_isnil(L, -1)) {
    value = undefined;
  } else if (kind === 'boolean') {
    value = lua.lua_toboolean(L, -1);
  } else if (kind === 'number') {
    value = lua.lua_tonumber(L, -1);
  } else {
    value = to_jsstring(lua.lua_tostring(L, -1));
  }
  lua.lua_pop(L, 1);
  return value;
}

module.exports = { createState, newWowLuaState, run, loadAddonFiles, getGlobal, ADDON_DIR };
