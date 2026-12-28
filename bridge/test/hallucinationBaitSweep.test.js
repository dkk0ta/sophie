'use strict';
// hallucinationBaitSweep.test.js -- standing regression lock, built 2026-12-08 per the user's own
// explicit request ("Sophie should always check if real data exists before asking the model to
// guess... run automatically") after a second real instance of this project's single most-repeated
// bug class turned up (DungeonQuestOverview.lua, missed by the earlier manual 2026-12-07 sweep).
// Scans every real addon .lua file for the "ask the model to recall/guess a specific fact, gated
// only by its own unreliable self-confidence" phrasing - qwen3:8b runs think:false, so it has no
// mechanism to introspect on its own certainty, and this exact pattern has now caused a real,
// user-reported hallucination at least 6 times in this project's history (CompanionReactions.lua,
// ZoneFactDropper.lua, QuestLoreCommentary.lua, ZoneOverview.lua, DungeonBossBriefing.lua,
// DungeonQuestOverview.lua). The only fix that has ever actually held is removing the invitation
// entirely, never rewording it - this test makes that a standing, automatic rule instead of
// something only ever caught by a live screenshot after the fact.
//
// Deliberately line-based and comment-aware (skips lines whose trimmed text starts with "--") so
// it flags live prompt text actually sent to the model, not this project's own historical
// documentation of past fixes (which legitimately quotes the banned phrasing while explaining why
// it was removed).

const assert = require('assert');
const fs = require('fs');
const path = require('path');

const ADDON_DIR = path.join(__dirname, '..', '..', 'addon', 'Sophie');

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

// Each pattern is the exact bait shape already proven to fail live in this project - a
// confidence-gated invitation to recall a specific, unverified fact. Matched case-insensitively.
const BAIT_PATTERNS = [
  /if you (genuinely )?(know|'re confident|are confident)/i,
  /only if (you'?re )?(genuinely )?confident/i,
  /genuinely confident/i,
  /if you don'?t actually know/i, // the "else, be honest" half of the same bait shape
];

function listLuaFiles(dir) {
  const out = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) out.push(...listLuaFiles(full));
    else if (entry.name.endsWith('.lua')) out.push(full);
  }
  return out;
}

function findLiveBaitHits(file) {
  const lines = fs.readFileSync(file, 'utf8').split('\n');
  const hits = [];
  for (let i = 0; i < lines.length; i++) {
    const trimmed = lines[i].trim();
    if (trimmed.startsWith('--')) continue; // a comment, not text ever sent to the model
    for (const pattern of BAIT_PATTERNS) {
      if (pattern.test(lines[i])) hits.push({ line: i + 1, text: lines[i].trim() });
    }
  }
  return hits;
}

function main() {
  test('no live (non-comment) prompt text anywhere in the addon invites the model to recall a specific fact gated only by its own confidence', () => {
    const offenders = [];
    for (const file of listLuaFiles(ADDON_DIR)) {
      const hits = findLiveBaitHits(file);
      if (hits.length > 0) offenders.push({ file: path.relative(ADDON_DIR, file), hits });
    }
    if (offenders.length > 0) {
      const detail = offenders
        .map((o) => `${o.file}: ${o.hits.map((h) => `line ${h.line}: "${h.text}"`).join('; ')}`)
        .join('\n');
      assert.fail(
        `Found ${offenders.length} file(s) with the confidence-gated hallucination-bait pattern ` +
        `(this exact pattern has already caused a real live hallucination 6 separate times in this ` +
        `project - never reword it, remove the invitation entirely):\n${detail}`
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
