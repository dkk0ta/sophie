'use strict';
// Sophie (Qwen build) - per-character conversation history, local-only, bridge-side.
//
// qwenClient.js's askQwen sends one fixed system+user message per call with no memory of
// anything said before - confirmed the real cause behind live reports of Sophie "forgetting what
// was just asked" and free-associating instead of recalling. Keeps a small, bounded, per-
// character rolling history on disk and feeds the last few real turns back to the model as actual
// prior messages - not a claimed "memory file" the model can't read (that exact anti-pattern was
// already found and fixed elsewhere this session - CompanionOpinion.lua/CompanionStory.lua/etc).
//
// Lives bridge-side, not addon-side: the pixel channel only ever needs to carry ONE question's
// worth of bytes per round trip (see PixelCodec.lua) - re-sending the whole history over it every
// single question would slow down every outbound message for no real benefit, when the bridge can
// just keep its own local file and only needs the addon to say WHICH character is asking.
//
// Keyed by the same per-character key the addon now uses for its own SavedVariables isolation
// (CharacterStore.lua's ns.CharacterKey() - "Name-Realm") so two characters on one account never
// share or overwrite each other's conversation history either.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { CONFIG_DIR } = require('./config');

const HISTORY_DIR = path.join(CONFIG_DIR, 'history');
const MAX_TURNS = 6; // a handful of recent exchanges, not a full transcript - keeps the prompt small and bounded
const MAX_FIELD_CHARS = 400; // hard per-message cap so one unusually long question/answer can't blow the context budget

// the old version replaced every character outside
// a-zA-Z0-9_- with "_", so two DIFFERENT character keys could sanitize to the SAME filename (e.g.
// "Jean!Luc-Forever" and "Jean?Luc-Forever" both become "Jean_Luc-Forever.json") and silently
// share/overwrite each other's history - the exact cross-character bug class this whole session
// has been fixing elsewhere. Fixed by appending a short hash of the RAW (pre-sanitize) key, so two
// keys that sanitize identically still get distinct files. The human-readable sanitized prefix is
// kept purely so the folder stays browsable/debuggable; only the hash suffix needs to be unique.
function safeFileName(characterKey) {
  const raw = String(characterKey || 'unknown');
  const cleaned = raw.replace(/[^a-zA-Z0-9_-]/g, '_') || 'unknown';
  const hash = crypto.createHash('sha1').update(raw).digest('hex').slice(0, 8);
  return `${cleaned}-${hash}.json`;
}

// `historyDir` is injectable (defaults to the real HISTORY_DIR) - same pattern
// wowtbc/client.js's cacheFilePath/fetchPageContext already use for `cacheDir`, so tests can
// exercise real file I/O against a temp directory instead of ever touching the real
// %APPDATA%\Sophie\history folder.
function historyPath(characterKey, historyDir = HISTORY_DIR) {
  return path.join(historyDir, safeFileName(characterKey));
}

function truncate(text) {
  const s = String(text == null ? '' : text);
  return s.length > MAX_FIELD_CHARS ? `${s.slice(0, MAX_FIELD_CHARS - 3)}...` : s;
}

function loadFile(characterKey, historyDir = HISTORY_DIR) {
  try {
    const raw = fs.readFileSync(historyPath(characterKey, historyDir), 'utf8');
    const parsed = JSON.parse(raw);
    return (parsed && typeof parsed === 'object') ? parsed : {};
  } catch (err) {
    return {}; // no history yet, or a corrupt/unreadable file - degrade to "nothing remembered" honestly, never throw
  }
}

function writeFile(characterKey, data, historyDir = HISTORY_DIR) {
  fs.mkdirSync(historyDir, { recursive: true });
  const finalPath = historyPath(characterKey, historyDir);
  const tempPath = `${finalPath}.${process.pid}.${Date.now()}.tmp`;
  fs.writeFileSync(tempPath, JSON.stringify(data), 'utf8');
  fs.renameSync(tempPath, finalPath); // atomic on both Windows and POSIX - see appendTurn's own note below
}

function loadTurns(characterKey, historyDir = HISTORY_DIR) {
  const turns = loadFile(characterKey, historyDir).turns;
  return Array.isArray(turns) ? turns : [];
}

// Player-facing on/off switch (HistoryControl.lua) - defaults to true (missing field = never
// explicitly turned off) so every existing history file keeps working unchanged.
function isHistoryEnabled(characterKey, historyDir = HISTORY_DIR) {
  const data = loadFile(characterKey, historyDir);
  return data.enabled !== false;
}

function setHistoryEnabled(characterKey, enabled, historyDir = HISTORY_DIR) {
  const data = loadFile(characterKey, historyDir);
  data.enabled = !!enabled;
  data.turns = Array.isArray(data.turns) ? data.turns : [];
  writeFile(characterKey, data, historyDir);
}

// Wipes a character's stored turns (the player's own "clear my history" / "forget our
// conversations") - deliberately keeps the `enabled` flag as-is rather than resetting it, so
// clearing history doesn't silently re-enable it for someone who'd already turned it off.
function clearHistory(characterKey, historyDir = HISTORY_DIR) {
  const data = loadFile(characterKey, historyDir);
  data.turns = [];
  writeFile(characterKey, data, historyDir);
}

// Plain-text rendering of a character's own stored turns - used both for the in-game "show my
// history" reply and as the body of the exported file (exportHistory below), so the two always
// agree on what's actually stored.
function formatHistoryForDisplay(characterKey, historyDir = HISTORY_DIR) {
  const turns = loadTurns(characterKey, historyDir);
  if (turns.length === 0) return 'No conversation history stored yet for this character.';
  const lines = turns.map((turn, i) => `${i + 1}. You: ${turn.question}\n   Me: ${turn.answer}`);
  return `Here's what I have stored from our last ${turns.length} exchange(s):\n${lines.join('\n')}`;
}

const EXPORT_DIR_NAME = 'history-exports';

// Writes the same plain-text rendering to a dated .txt file on disk and returns its path, so the
// player (who's on this same PC - the bridge only ever runs locally) has a real file to keep, open
// or send to someone else, not just a chat bubble that scrolls away.
function exportHistory(characterKey, historyDir = HISTORY_DIR) {
  const turns = loadTurns(characterKey, historyDir);
  const exportDir = path.join(historyDir, EXPORT_DIR_NAME);
  fs.mkdirSync(exportDir, { recursive: true });
  const stamp = new Date().toISOString().replace(/[:.]/g, '-');
  const filePath = path.join(exportDir, `${safeFileName(characterKey).replace(/\.json$/, '')}-${stamp}.txt`);
  const body = turns.length === 0
    ? 'No conversation history stored yet for this character.'
    : turns.map((turn, i) => `${i + 1}. You: ${turn.question}\nMe: ${turn.answer}\n`).join('\n');
  fs.writeFileSync(filePath, body, 'utf8');
  return filePath;
}

// Returns the stored turns as plain {role, content} chat messages, oldest first - exactly the
// shape askQwen's `history` option expects, spliced between the system prompt and the new
// question.
function historyAsMessages(characterKey, historyDir = HISTORY_DIR) {
  if (!isHistoryEnabled(characterKey, historyDir)) return [];
  const turns = loadTurns(characterKey, historyDir);
  const messages = [];
  for (const turn of turns) {
    if (turn && typeof turn.question === 'string' && turn.question) messages.push({ role: 'user', content: turn.question });
    if (turn && typeof turn.answer === 'string' && turn.answer) messages.push({ role: 'assistant', content: turn.answer });
  }
  return messages;
}

// Appends one real exchange and trims to MAX_TURNS - call this AFTER a real answer comes back,
// never speculatively, so a failed call or echo-mode test traffic can never pollute a character's
// real history with fabricated/placeholder content.
//
// Writes via a temp-file-then-rename: a process interruption mid-`writeFileSync` could otherwise
// leave a half-written, corrupt JSON file - loadTurns() degrades that to empty history (never
// crashes), but it would still silently lose real history. `fs.renameSync` on the same volume is
// atomic on both Windows and POSIX, so a crash can only ever leave the OLD complete file or the
// NEW complete file, never a half-written one.
function appendTurn(characterKey, question, answer, historyDir = HISTORY_DIR) {
  // Respects the player's own "turn off history" switch (HistoryControl.lua) - a disabled
  // character must never silently accumulate turns in the background that "show"/export could
  // later surface, which would make the off switch a lie.
  if (!isHistoryEnabled(characterKey, historyDir)) return;
  const data = loadFile(characterKey, historyDir);
  const turns = Array.isArray(data.turns) ? data.turns : [];
  turns.push({ question: truncate(question), answer: truncate(answer), at: Date.now() });
  while (turns.length > MAX_TURNS) turns.shift();
  data.turns = turns;
  writeFile(characterKey, data, historyDir);
}

module.exports = {
  historyAsMessages, appendTurn, loadTurns, historyPath, HISTORY_DIR, MAX_TURNS, MAX_FIELD_CHARS,
  isHistoryEnabled, setHistoryEnabled, clearHistory, formatHistoryForDisplay, exportHistory,
};
