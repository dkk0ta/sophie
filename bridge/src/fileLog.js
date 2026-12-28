'use strict';
// Sophie (Qwen build) - mirrors console.log/console.error to a real file on disk. The bridge runs
// with no visible console window (launched silently via the Startup .vbs), so a silent failure
// deep in a fire-and-forget path like voice.js's speak() (caught by its own try/catch, logged
// only via console.error) would otherwise have nowhere for its error message to go - not even a
// trace of it would exist anywhere, in-game or on disk. This writes it to a .txt someone can
// actually read instead.
//
// Deliberately wraps console.log/console.error themselves (install() below), rather than adding
// a separate logging call at every call site across the whole bridge - every existing
// console.log/console.error call in this codebase (main.js, voice.js, etc.) gets mirrored for
// free, with no other file needing to change.
//
// A simple size-based rotation (not a real log library) keeps this from growing forever across a
// long-running bridge process that could stay up for days.
//
// PRIVACY NOTE: this file mirrors EVERY console.log/console.error call verbatim, which means
// main.js's own question/answer logging lines end up here with the full real text of every
// question asked and every reply Sophie gives - including internal prompts from automatic/
// ambient features, not just what the player typed. This is NOT a privacy concern, since the
// file never leaves this PC (stays at %APPDATA%\Sophie\bridge.log, written by a bridge process
// that only ever talks to localhost Ollama - nothing here is sent anywhere). Kept AS-IS,
// intentionally, for its real debugging value. Documented here specifically because
// `/sophiehistory off` does NOT reach this file - that command only touches the separate
// per-character history store (history.js), never this one - so don't assume turning history
// off hides anything written here.

const fs = require('fs');
const path = require('path');
const { CONFIG_DIR } = require('./config');

const DEFAULT_LOG_PATH = path.join(CONFIG_DIR, 'bridge.log');
const MAX_LOG_BYTES = 2 * 1024 * 1024; // 2 MiB - generous for a text log, trivial on disk

function timestamp() {
  return new Date().toISOString();
}

// `logPath` injectable (defaults to the real DEFAULT_LOG_PATH), same pattern this project
// already uses for historyDir/cacheDir - lets a test exercise real file I/O against a temp path
// instead of ever touching the real %APPDATA%\Sophie\bridge.log.
function appendLine(line, logPath = DEFAULT_LOG_PATH) {
  try {
    fs.mkdirSync(path.dirname(logPath), { recursive: true });
    fs.appendFileSync(logPath, `[${timestamp()}] ${line}\n`, 'utf8');
    const stat = fs.statSync(logPath);
    if (stat.size > MAX_LOG_BYTES) {
      // Keeps the most RECENT half rather than wiping the whole file - a mid-investigation
      // restart should never lose everything that was just captured.
      const content = fs.readFileSync(logPath, 'utf8');
      fs.writeFileSync(logPath, content.slice(Math.floor(content.length / 2)), 'utf8');
    }
  } catch (err) {
    // A logging failure must never crash or further break the bridge it's trying to help debug -
    // degrade to doing nothing rather than throwing.
  }
}

let installed = false;

// Idempotent - safe to call more than once (e.g. from a test), only wraps the real console
// methods the first time. `logPath` injectable for tests, same as appendLine above.
function install(logPath = DEFAULT_LOG_PATH) {
  if (installed) return;
  installed = true;
  const realLog = console.log.bind(console);
  const realError = console.error.bind(console);
  console.log = (...args) => {
    realLog(...args);
    appendLine(args.map(String).join(' '), logPath);
  };
  console.error = (...args) => {
    realError(...args);
    appendLine(`ERROR: ${args.map(String).join(' ')}`, logPath);
  };
}

module.exports = { install, appendLine, DEFAULT_LOG_PATH, MAX_LOG_BYTES };
