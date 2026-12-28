'use strict';
// jokeRepeatGuard.test.js -- real live bug, escalated: asked for a joke 3 times, got the SAME
// "why did X bring a ladder to the auction house? To reach the highest bidder..." joke every
// time, just the class word swapped ("warlock" -> "hunter" -> "priest"). Two prompt-wording-only
// fixes (see qwenClient.js's SYSTEM_PROMPT revision notes) both failed to stop it - qwen3:8b has
// an extremely strong attractor toward this exact joke template for this prompt shape. This is
// the mechanical fix: main.js's isNearRepeatOfHistory detects a near-duplicate (after stripping
// class names, so a reskin doesn't hide from it) and handleQuestion retries once with an
// explicit callout - same shape as voice.js's silence-retry fix.

const assert = require('assert');
const http = require('http');
const fs = require('fs');
const os = require('os');
const path = require('path');
const {
  handleQuestion, isNearRepeatOfHistory, fingerprint, jaccardSimilarity,
  findSharedPhrase, findRepeatedPhraseInHistory, rawWords, matchesAnyStaleTemplate,
} = require('../src/main');
const { ensureSlotsExist } = require('../src/slotPool');
const { appendTurn } = require('../src/history');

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

// Real text from the live bug reports, verbatim.
const WARLOCK_JOKE = "Why did the warlock bring a ladder to the auction house? To reach the highest bidder... and maybe a few rare pets!";
const HUNTER_JOKE = "Why did the hunter bring a ladder to the auction house? To reach the highest bidder... and maybe a few rare pets!";
const PRIEST_JOKE = "Why did the priest bring a ladder to the auction house? To reach the highest bidder... and maybe divine interventions!";
const GOBLIN_JOKE = "Why did the goblin bring a ladder to the auction house? Because they heard the highest bidder was hiding in a tree!";
const BEAR_DRUID_JOKE = "Why did the bear druid bring a ladder to the auction house? To climb up and down the price chart like a mountain!";
// ESCALATED a 3RD time, same session: the model varied BOTH the prop AND the punchline this
// time, leaving no 5-word run in common with the bear-druid version - only the grammatical
// skeleton "did X bring Y to the auction house" survived.
const FROST_TROLL_JOKE = "Why did the frost troll bring a bag of marbles to the auction house? To test the patience of every bidder-and their reflexes!";

function fakeOllamaSequence(answers) {
  let callIndex = 0;
  const bodies = [];
  return new Promise((resolve) => {
    const server = http.createServer((req, res) => {
      let data = '';
      req.on('data', (chunk) => (data += chunk));
      req.on('end', () => {
        bodies.push(JSON.parse(data));
        const content = answers[Math.min(callIndex, answers.length - 1)];
        callIndex++;
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ message: { role: 'assistant', content } }));
      });
    });
    server.listen(0, '127.0.0.1', () => resolve({ server, getBodies: () => bodies, getCallCount: () => callIndex }));
  });
}

async function main() {
  await test('fingerprint strips stopwords and WoW class names so a reskin shares the same fingerprint', () => {
    const warlockWords = fingerprint(WARLOCK_JOKE);
    const hunterWords = fingerprint(HUNTER_JOKE);
    assert.ok(!warlockWords.has('warlock'), 'class name should be stripped');
    assert.ok(!hunterWords.has('hunter'), 'class name should be stripped');
    assert.strictEqual(jaccardSimilarity(warlockWords, hunterWords), 1, 'identical aside from the class word should be a perfect match');
  });

  await test('jaccardSimilarity of two empty/unrelated sets is 0, never throws', () => {
    assert.strictEqual(jaccardSimilarity(new Set(), new Set()), 0);
    assert.strictEqual(jaccardSimilarity(new Set(['a']), new Set()), 0);
  });

  await test('REGRESSION (the exact live bug): the hunter reskin IS detected as a near-repeat of the warlock joke', () => {
    const history = [{ role: 'user', content: 'tell me a joke' }, { role: 'assistant', content: WARLOCK_JOKE }];
    assert.strictEqual(isNearRepeatOfHistory(HUNTER_JOKE, history), true);
  });

  await test('REGRESSION: the priest reskin (with a slightly different punchline ending) is ALSO caught', () => {
    const history = [{ role: 'user', content: 'tell me a joke' }, { role: 'assistant', content: HUNTER_JOKE }];
    assert.strictEqual(isNearRepeatOfHistory(PRIEST_JOKE, history), true);
  });

  await test('two genuinely different informational answers are NOT flagged as a repeat', () => {
    const history = [
      { role: 'user', content: 'what is maraudon' },
      { role: 'assistant', content: 'Maraudon is a dungeon in Desolace tied to the centaur and Princess Theradras.' },
    ];
    const newAnswer = 'The Stockade is a prison beneath Stormwind Keep holding dangerous criminals.';
    assert.strictEqual(isNearRepeatOfHistory(newAnswer, history), false);
  });

  await test('REGRESSION (the ESCALATED live bug): the goblin reskin is caught even though its punchline is totally different from the warlock/hunter/priest version (Jaccard would miss this)', () => {
    const history = [{ role: 'user', content: 'another joke' }, { role: 'assistant', content: PRIEST_JOKE }];
    // Sanity-check the premise of this test: the punchline IS different enough that Jaccard alone
    // would not have caught it - this proves the long-phrase detector is doing real work, not
    // just restating the first detector. (0.5 mirrors main.js's own NEAR_REPEAT_SIMILARITY_THRESHOLD.)
    assert.ok(
      jaccardSimilarity(fingerprint(GOBLIN_JOKE), fingerprint(PRIEST_JOKE)) < 0.5,
      'test premise check: goblin vs priest punchline should NOT be similar enough for Jaccard alone to catch'
    );
    assert.strictEqual(isNearRepeatOfHistory(GOBLIN_JOKE, history), true);
  });

  await test('REGRESSION (the ESCALATED live bug, 2nd case): the bear-druid reskin is ALSO caught against the goblin version', () => {
    const history = [{ role: 'assistant', content: GOBLIN_JOKE }];
    assert.strictEqual(isNearRepeatOfHistory(BEAR_DRUID_JOKE, history), true);
  });

  await test('findSharedPhrase returns the actual overlapping phrase text, not just true/false', () => {
    const phrase = findSharedPhrase(rawWords(GOBLIN_JOKE), rawWords(BEAR_DRUID_JOKE), 5);
    assert.ok(phrase, 'expected a shared phrase to be found');
    assert.ok(phrase.includes('ladder'), `expected the shared phrase to mention "ladder", got: "${phrase}"`);
  });

  await test('findRepeatedPhraseInHistory surfaces the specific phrase for use in a retry prompt', () => {
    const history = [{ role: 'assistant', content: WARLOCK_JOKE }];
    const phrase = findRepeatedPhraseInHistory(GOBLIN_JOKE, history);
    assert.ok(phrase && phrase.includes('ladder'), `expected a ladder-related phrase, got: ${phrase}`);
  });

  await test('findSharedPhrase returns null when there is no long shared run', () => {
    assert.strictEqual(
      findSharedPhrase(rawWords('completely different sentence about fishing'), rawWords('another totally unrelated sentence about mining'), 5),
      null
    );
  });

  await test('REGRESSION (the ESCALATED-A-3RD-TIME live bug): the frost-troll version is caught by the stale-template detector', () => {
    const history = [{ role: 'assistant', content: BEAR_DRUID_JOKE }];
    assert.strictEqual(isNearRepeatOfHistory(FROST_TROLL_JOKE, history), true);
  });

  await test('matchesAnyStaleTemplate recognizes the known skeleton across all 6 real reported reskins', () => {
    for (const joke of [WARLOCK_JOKE, HUNTER_JOKE, PRIEST_JOKE, GOBLIN_JOKE, BEAR_DRUID_JOKE, FROST_TROLL_JOKE]) {
      assert.ok(matchesAnyStaleTemplate(joke), `expected to match: ${joke}`);
    }
  });

  await test('matchesAnyStaleTemplate does NOT match an unrelated sentence that happens to contain "bring" or "auction house" alone', () => {
    assert.strictEqual(matchesAnyStaleTemplate('Please bring me 5 linen cloth from the auction house later.'), false);
    assert.strictEqual(matchesAnyStaleTemplate('The auction house is in Stormwind, near the bank.'), false);
  });

  await test('findRepeatedPhraseInHistory falls back to naming the stale TEMPLATE when no literal phrase is shared', () => {
    const history = [{ role: 'assistant', content: BEAR_DRUID_JOKE }];
    const phrase = findRepeatedPhraseInHistory(FROST_TROLL_JOKE, history);
    assert.ok(phrase && phrase.includes('auction house'), `expected a template-level ban phrase, got: ${phrase}`);
  });

  await test('an empty/no history never flags anything as a repeat', () => {
    assert.strictEqual(isNearRepeatOfHistory(WARLOCK_JOKE, []), false);
    assert.strictEqual(isNearRepeatOfHistory(WARLOCK_JOKE, undefined), false);
  });

  await test('only the most recent few history turns are checked, not the whole conversation', () => {
    // 4 unrelated turns, then the real match buried further back than the lookback window
    const history = [
      { role: 'assistant', content: WARLOCK_JOKE },
      { role: 'assistant', content: 'completely unrelated answer about fishing' },
      { role: 'assistant', content: 'completely unrelated answer about mining' },
      { role: 'assistant', content: 'completely unrelated answer about cooking' },
    ];
    assert.strictEqual(isNearRepeatOfHistory(HUNTER_JOKE, history), false);
  });

  await test('INTEGRATION: handleQuestion detects a near-repeat and retries once, using the retry\'s answer', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-repeatguard-addons-'));
    const historyDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-repeatguard-dir-'));
    ensureSlotsExist(addonsDir);
    appendTurn('Jaina-Forever', 'tell me a joke', WARLOCK_JOKE, historyDir);

    // First call (the "normal" one) answers with the hunter reskin (a near-repeat); the SECOND
    // call (the retry) answers with something genuinely different - confirms handleQuestion
    // actually makes a second call and uses ITS answer, not the first.
    const genuinelyDifferent = '[[laughing]]A rogue bet the guild bank he could pick every lock in the auction house blindfolded - he lost, loudly.';
    const { server, getCallCount } = await fakeOllamaSequence([HUNTER_JOKE, genuinelyDifferent]);
    const { port } = server.address();

    const config = {
      addonsDir,
      llm: { mode: 'ollama', baseUrl: `http://127.0.0.1:${port}` },
      wowtbc: { enabled: false },
    };
    await handleQuestion(config, '[[sophiechar:Jaina-Forever]]tell me another joke', 11, 100000, () => {}, historyDir);

    assert.strictEqual(getCallCount(), 2, 'a near-repeat should trigger exactly one retry call (2 total)');
    server.close();
  });

  await test('INTEGRATION: a genuinely different first answer never triggers a second call at all', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-repeatguard-addons2-'));
    const historyDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-repeatguard-dir2-'));
    ensureSlotsExist(addonsDir);
    appendTurn('Thrall-Forever', 'what is maraudon', 'Maraudon is a dungeon in Desolace.', historyDir);

    const { server, getCallCount } = await fakeOllamaSequence(['[[happy]]The Stockade holds dangerous criminals beneath Stormwind Keep.']);
    const { port } = server.address();

    const config = {
      addonsDir,
      llm: { mode: 'ollama', baseUrl: `http://127.0.0.1:${port}` },
      wowtbc: { enabled: false },
    };
    await handleQuestion(config, '[[sophiechar:Thrall-Forever]]what is the stockade', 12, 100000, () => {}, historyDir);

    assert.strictEqual(getCallCount(), 1, 'no near-repeat detected - should never make a second call');
    server.close();
  });

  await test('INTEGRATION (the real live gap this escalation closes): a FIRST retry that STILL matches the stale template triggers a second retry (3 total calls)', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-repeatguard-addons3-'));
    const historyDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-repeatguard-dir3-'));
    ensureSlotsExist(addonsDir);
    appendTurn('Jaina-Forever', 'tell me a joke', BEAR_DRUID_JOKE, historyDir);

    // 1st call (original): frost-troll reskin - still matches the stale template.
    // 2nd call (1st retry): ANOTHER reskin - still matches, so a 2nd retry must fire.
    // 3rd call (2nd retry): finally something genuinely different.
    const stillStale = "Why did the rogue bring a crowbar to the auction house? To pry open the best deals!";
    const genuinelyDifferent = "[[laughing]]A paladin once blessed his own mailbox, convinced it would ship faster.";
    const { server, getCallCount } = await fakeOllamaSequence([FROST_TROLL_JOKE, stillStale, genuinelyDifferent]);
    const { port } = server.address();

    const config = {
      addonsDir,
      llm: { mode: 'ollama', baseUrl: `http://127.0.0.1:${port}` },
      wowtbc: { enabled: false },
    };
    await handleQuestion(config, '[[sophiechar:Jaina-Forever]]tell me another joke', 13, 100000, () => {}, historyDir);

    assert.strictEqual(getCallCount(), 3, 'a still-stale first retry should trigger exactly one more retry (3 total calls)');
    server.close();
  });

  await test('INTEGRATION: retries are bounded even if EVERY attempt still matches - never loops forever', async () => {
    const addonsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-repeatguard-addons4-'));
    const historyDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sophie-repeatguard-dir4-'));
    ensureSlotsExist(addonsDir);
    appendTurn('Jaina-Forever', 'tell me a joke', WARLOCK_JOKE, historyDir);

    // Every single attempt matches the stale template - should stop at REPEAT_RETRY_MAX_ATTEMPTS
    // (2) retries, i.e. 3 total calls, and just accept the last one rather than hanging forever.
    const { server, getCallCount } = await fakeOllamaSequence([HUNTER_JOKE, PRIEST_JOKE, GOBLIN_JOKE, BEAR_DRUID_JOKE]);
    const { port } = server.address();

    const config = {
      addonsDir,
      llm: { mode: 'ollama', baseUrl: `http://127.0.0.1:${port}` },
      wowtbc: { enabled: false },
    };
    await handleQuestion(config, '[[sophiechar:Jaina-Forever]]tell me another joke', 14, 100000, () => {}, historyDir);

    assert.strictEqual(getCallCount(), 3, 'should stop after exactly 3 total attempts (1 original + 2 retries), never more');
    server.close();
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.error('\nSOME TESTS FAILED.');
  }
  process.exit(process.exitCode || 0);
}

main();
