'use strict';
// questSummaryGroundingGuard.test.js -- real live bug, 2026-12-28: QuestSummary.lua's
// objectives-grounded prompt already told the model, in plain language, not to invent a turn-in
// NPC/level/location/faction/item-source - and a live test with that EXACT tightened wording
// still came back inventing one: quest "Retrieval for Mauren", real objectives only "0/8
// Crystalized Scales" (no location anywhere), model answered "...likely from the enemies in The
// Temple of Atal'Hakkar." (see bridge.log 2026-12-28T15:25:16.945Z for the verbatim exchange).
// Prompt wording alone wasn't enough - this is the mechanical fix: main.js's
// findFabricatedProperNoun detects a named-entity invention not present in the quest's real
// title+objectives text, and handleQuestion retries with an explicit callout naming exactly what
// was invented - same shape as the near-repeat retry fix in jokeRepeatGuard.test.js.

const assert = require('assert');
const http = require('http');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { handleQuestion, findFabricatedProperNoun } = require('../src/main');
const { ensureSlotsExist } = require('../src/slotPool');

let passed = 0;
async function test(name, fn) {
  try {
    await fn();
    passed++;
    console.log(`ok   - ${name}`);
  } catch (err) {
    console.error(`FAIL - ${name}`);
    console.error(err);
    process.exitCode = 1;
  }
}

function fakeOllamaSequence(answers) {
  let callIndex = 0;
  return new Promise((resolve) => {
    const server = http.createServer((req, res) => {
      let data = '';
      req.on('data', (chunk) => (data += chunk));
      req.on('end', () => {
        const content = answers[Math.min(callIndex, answers.length - 1)];
        callIndex++;
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ message: { role: 'assistant', content } }));
      });
    });
    server.listen(0, '127.0.0.1', () => resolve({ server, getCallCount: () => callIndex }));
  });
}

// The real, verbatim prompt shape QuestSummary.lua builds (2026-12-28 tightened version).
function buildObjectivesPrompt(title, objectives) {
  return `I just accepted the quest "${title}". My quest log's real objectives for it are: ${objectives}. `
    + 'Using ONLY that text (no lookup needed, you already have it), give me a quick PRACTICAL '
    + 'summary for my speech bubble: what I actually need to do and roughly how many. Do NOT '
    + 'add a turn-in NPC, level, elite/rarity status, faction, specific location, or HOW/WHERE '
    + 'to obtain an item (e.g. which enemy drops it, whether it\'s a monster drop vs. a '
    + 'gathered/vendor/quest-given item) unless that exact detail is literally present in the '
    + 'objectives text above - if it is not there, leave it out rather than guessing or '
    + 'inventing a plausible-sounding one, even a generic-sounding "defeat enemies that drop '
    + 'it" guess. Skip lore and history entirely - just the practical steps, 1-2 short sentences.';
}

async function main() {
  const groundedText = 'Retrieval for Mauren 0/8 Crystalized Scales';

  await test('REGRESSION (the exact live bug): a fabricated zone name not in the grounded text is detected', () => {
    const answer = "You need 8 Crystalized Scales, likely from the enemies in The Temple of Atal'Hakkar. "
      + 'Focus on killing the bosses and looting their drops for the best chance.';
    const fabricated = findFabricatedProperNoun(answer, groundedText);
    assert.ok(fabricated, 'expected a fabricated detail to be found');
    assert.ok(fabricated.includes('Atal') && fabricated.includes('Temple'), `expected the Temple of Atal'Hakkar phrase, got: "${fabricated}"`);
  });

  await test('a legitimate answer that only reuses words already present in the objectives is NOT flagged', () => {
    const answer = 'You need to collect 8 Crystalized Scales. Gather as many as you can find.';
    assert.strictEqual(findFabricatedProperNoun(answer, groundedText), null);
  });

  await test('the quest title itself being echoed back is NOT flagged', () => {
    const answer = 'For Retrieval for Mauren, you need 8 Crystalized Scales.';
    assert.strictEqual(findFabricatedProperNoun(answer, groundedText), null);
  });

  await test('a single capitalized sentence-starting word alone is never flagged (needs 2+ content words)', () => {
    const answer = 'Focus on gathering them quickly. Stay alert out there.';
    assert.strictEqual(findFabricatedProperNoun(answer, groundedText), null);
  });

  await test('a different fabricated multi-word NPC name is also caught', () => {
    const answer = 'Bring the scales to Captain Thaldrin Ironforge once you have them all.';
    const fabricated = findFabricatedProperNoun(answer, groundedText);
    assert.ok(fabricated && fabricated.includes('Thaldrin'), `expected a fabricated NPC name, got: ${fabricated}`);
  });

  await test('an answer with no grounded-objectives prompt marker never runs the check (null/undefined safe)', () => {
    assert.strictEqual(findFabricatedProperNoun(null, groundedText), null);
    assert.strictEqual(findFabricatedProperNoun('Some answer', null), null);
  });

  await test('INTEGRATION: handleQuestion detects the fabricated location and retries once, using the retry\'s cleaned answer', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-groundguard-addons-'));
    const historyDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-groundguard-dir-'));
    ensureSlotsExist(addonsDir);

    const hallucinated = "You need 8 Crystalized Scales, likely from the enemies in The Temple of Atal'Hakkar. "
      + 'Focus on killing the bosses and looting their drops for the best chance.';
    const cleaned = '[[confused]]You need to collect 8 Crystalized Scales. Gather as many as you can find.';
    const { server, getCallCount } = await fakeOllamaSequence([hallucinated, cleaned]);
    const { port } = server.address();

    const config = {
      addonsDir,
      llm: { mode: 'ollama', baseUrl: `http://127.0.0.1:${port}` },
      wowtbc: { enabled: false },
    };
    const question = `[[sophiechar:Jaina-Forever]]${buildObjectivesPrompt('Retrieval for Mauren', '0/8 Crystalized Scales')}`;
    await handleQuestion(config, question, 21, 100000, () => {}, historyDir);

    assert.strictEqual(getCallCount(), 2, 'a fabricated detail should trigger exactly one retry call (2 total)');
    server.close();
  });

  await test('INTEGRATION: a clean, grounded-only answer never triggers a retry call at all', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-groundguard-addons2-'));
    const historyDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-groundguard-dir2-'));
    ensureSlotsExist(addonsDir);

    const clean = '[[happy]]You need to collect 8 Crystalized Scales. Gather as many as you can find.';
    const { server, getCallCount } = await fakeOllamaSequence([clean]);
    const { port } = server.address();

    const config = {
      addonsDir,
      llm: { mode: 'ollama', baseUrl: `http://127.0.0.1:${port}` },
      wowtbc: { enabled: false },
    };
    const question = `[[sophiechar:Thrall-Forever]]${buildObjectivesPrompt('Retrieval for Mauren', '0/8 Crystalized Scales')}`;
    await handleQuestion(config, question, 22, 100000, () => {}, historyDir);

    assert.strictEqual(getCallCount(), 1, 'a clean answer should never trigger a retry call');
    server.close();
  });

  await test('INTEGRATION: an unrelated prompt (no objectives-grounding marker) never runs this check at all', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-groundguard-addons3-'));
    const historyDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-groundguard-dir3-'));
    ensureSlotsExist(addonsDir);

    // Deliberately contains a plausible "fabricated-looking" proper noun, to prove the guard is
    // gated strictly on the QuestSummary prompt shape and never fires for ordinary questions.
    const { server, getCallCount } = await fakeOllamaSequence(["[[happy]]You'd find that in The Temple of Atal'Hakkar."]);
    const { port } = server.address();

    const config = {
      addonsDir,
      llm: { mode: 'ollama', baseUrl: `http://127.0.0.1:${port}` },
      wowtbc: { enabled: false },
    };
    await handleQuestion(config, '[[sophiechar:Thrall-Forever]]where can I find silk cloth', 23, 100000, () => {}, historyDir);

    assert.strictEqual(getCallCount(), 1, 'a non-grounded-prompt question should never trigger this guard\'s retry');
    server.close();
  });

  console.log(`\n${passed} test(s) passed.`);
}

main().catch((err) => {
  console.error(err);
  process.exitCode = 1;
});
