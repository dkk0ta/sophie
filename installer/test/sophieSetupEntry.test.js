'use strict';
// Tests for installer/sophieSetupEntry.js (the single packaged entry point, added 2026-12-14).
// Run with `node installer/test/sophieSetupEntry.test.js`.

const assert = require('assert');
const {
  writeSelfStartupLauncher, availableDriveLetters, detectAddonsDir,
  hasCompletedSetupBefore, setupAndRun,
} = require('../sophieSetupEntry');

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

async function testAsync(name, fn) {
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

test('writeSelfStartupLauncher points at the exe itself (process.execPath) when packaged', () => {
  let written = null;
  const result = writeSelfStartupLauncher({
    homedir: 'C:\\fake',
    existsSyncFn: () => true,
    writeFileSyncFn: (p, content) => { written = { path: p, content }; },
    isPackaged: true,
    execPath: 'C:\\Program Files\\Sophie\\SophieSetup.exe',
  });
  assert.strictEqual(result, 'C:\\fake\\AppData\\Roaming\\Microsoft\\Windows\\Start Menu\\Programs\\Startup\\SophieBridge.vbs');
  assert.ok(written.content.includes('C:\\Program Files\\Sophie\\SophieSetup.exe'));
  assert.ok(!written.content.includes('node.exe'), 'a packaged launcher must never depend on a separate node.exe install');
});

test('writeSelfStartupLauncher falls back to node.exe + main.js when run unpackaged (dev mode)', () => {
  let written = null;
  writeSelfStartupLauncher({
    homedir: 'C:\\fake',
    existsSyncFn: () => true,
    writeFileSyncFn: (p, content) => { written = { path: p, content }; },
    isPackaged: false,
    execPath: 'C:\\nope\\this\\should\\be\\ignored.exe',
  });
  assert.ok(written.content.includes('node.exe'));
  assert.ok(written.content.includes('main.js'));
  assert.ok(!written.content.includes('ignored.exe'));
});

test('writeSelfStartupLauncher returns null (and never writes) when the Startup folder is missing', () => {
  let writeCalled = false;
  const result = writeSelfStartupLauncher({
    homedir: 'C:\\fake',
    existsSyncFn: () => false,
    writeFileSyncFn: () => { writeCalled = true; },
    isPackaged: true,
    execPath: 'C:\\x.exe',
  });
  assert.strictEqual(result, null);
  assert.strictEqual(writeCalled, false);
});

test('detectAddonsDir and availableDriveLetters are exported and callable (real-filesystem smoke check)', () => {
  // Not mocked - these two genuinely touch the real filesystem (same as install.js's own
  // equivalents, which also have no DI for this). Only asserting they run without throwing and
  // return the right shape, not asserting a specific real result (that depends on this machine).
  const drives = availableDriveLetters();
  assert.ok(Array.isArray(drives));
  const result = detectAddonsDir();
  assert.ok(result === null || typeof result === 'string');
});

test('hasCompletedSetupBefore is false with no config.json on disk, even if addonsDir is set in memory', () => {
  // Regression guard: config.js's loadConfig fills in DEFAULTS even with nothing saved yet, so
  // checking config.addonsDir alone (without also checking CONFIG_PATH itself exists) would wrongly
  // treat a never-saved default object as "setup already ran".
  const result = hasCompletedSetupBefore(
    { addonsDir: 'C:\\some\\AddOns' },
    { configPathExistsFn: () => false, existsSyncFn: () => true }
  );
  assert.strictEqual(result, false);
});

test('hasCompletedSetupBefore is true only when config.json exists AND addonsDir is set AND still exists', () => {
  assert.strictEqual(
    hasCompletedSetupBefore({ addonsDir: 'C:\\AddOns' }, { configPathExistsFn: () => true, existsSyncFn: () => true }),
    true
  );
  assert.strictEqual(
    hasCompletedSetupBefore({ addonsDir: null }, { configPathExistsFn: () => true, existsSyncFn: () => true }),
    false
  );
  assert.strictEqual(
    // AddOns folder was moved/deleted since the saved config was written.
    hasCompletedSetupBefore({ addonsDir: 'C:\\gone' }, { configPathExistsFn: () => true, existsSyncFn: () => false }),
    false
  );
});

(async () => {
  await testAsync('setupAndRun takes the fast path (no Ollama check, no readline) once setup has completed before', async () => {
    let ollamaCalled = false;
    let askCalled = false;
    let mainCalled = false;
    await setupAndRun({
      loadConfigFn: () => ({ addonsDir: 'C:\\AddOns', llm: { model: 'qwen2.5:1.5b' } }),
      existsSyncFn: () => true, // config.json "exists" and addonsDir "exists"
      ensureOllamaAndModelFn: async () => { ollamaCalled = true; },
      askFn: async () => { askCalled = true; return ''; },
      writeSelfStartupLauncherFn: () => 'C:\\fake.vbs',
      mainFn: () => { mainCalled = true; },
    });
    assert.strictEqual(ollamaCalled, false, 'a normal restart must never re-check/re-pull Ollama');
    assert.strictEqual(askCalled, false);
    assert.strictEqual(mainCalled, true, 'the bridge must still start on the fast path');
  });

  await testAsync('setupAndRun with forceSetup:true re-runs provisioning even though setup completed before', async () => {
    let ollamaCalled = false;
    let mainCalled = false;
    await setupAndRun({
      loadConfigFn: () => ({ addonsDir: 'C:\\AddOns', llm: { model: 'qwen2.5:1.5b' } }),
      existsSyncFn: () => true,
      ensureOllamaAndModelFn: async () => { ollamaCalled = true; return { modelName: 'qwen2.5:1.5b', manualStepsNeeded: [] }; },
      saveConfigFn: () => {},
      writeSelfStartupLauncherFn: () => 'C:\\fake.vbs',
      mainFn: () => { mainCalled = true; },
      forceSetup: true,
    });
    assert.strictEqual(ollamaCalled, true, 'an explicit "Run Setup Again" must re-check Ollama/model');
    assert.strictEqual(mainCalled, true);
  });

  await testAsync('setupAndRun keeps the player\'s already-configured model on a repair run instead of letting hardware pick a different one', async () => {
    let passedOptions = null;
    await setupAndRun({
      loadConfigFn: () => ({ addonsDir: 'C:\\AddOns', llm: { model: 'qwen2.5:1.5b' } }),
      existsSyncFn: () => true, // config.json already existed - this is a REPAIR run, not a first-ever setup
      ensureOllamaAndModelFn: async (opts) => { passedOptions = opts; return { modelName: 'qwen2.5:1.5b', manualStepsNeeded: [] }; },
      saveConfigFn: () => {},
      writeSelfStartupLauncherFn: () => null,
      mainFn: () => {},
      forceSetup: true,
    });
    assert.strictEqual(passedOptions.modelName, 'qwen2.5:1.5b', 'must pass the saved model so the hardware heuristic never overrides it');
  });

  await testAsync('setupAndRun lets the hardware heuristic decide freely on a genuine first-ever setup', async () => {
    let passedOptions = null;
    await setupAndRun({
      loadConfigFn: () => ({ addonsDir: 'C:\\AddOns', llm: { model: 'qwen3:8b' } }), // in-memory DEFAULT, never saved
      // addonsDir path itself happens to already exist on disk, but config.json never has -
      // this is the real signature of a never-before-configured machine with a pre-existing
      // AddOns folder, not a repaired/relaunched one.
      existsSyncFn: (p) => !String(p).includes('config.json'),
      ensureOllamaAndModelFn: async (opts) => { passedOptions = opts; return { modelName: 'qwen2.5:1.5b', manualStepsNeeded: [] }; },
      saveConfigFn: () => {},
      writeSelfStartupLauncherFn: () => null,
      mainFn: () => {},
    });
    assert.deepStrictEqual(passedOptions, {}, 'first-ever setup must not force a model - let pickModelForHardware decide');
  });

  await testAsync('setupAndRun never blocks on readline when non-interactive and AddOns folder cannot be auto-detected', async () => {
    let askCalled = false;
    let shownMessage = null;
    let mainCalled = false;
    await setupAndRun({
      loadConfigFn: () => ({ addonsDir: null }),
      existsSyncFn: () => false,
      detectAddonsDirFn: () => null,
      askFn: async () => { askCalled = true; return 'C:\\typed\\path'; },
      showMessageBoxFn: (msg) => { shownMessage = msg; },
      mainFn: () => { mainCalled = true; },
      isInteractive: false,
    });
    assert.strictEqual(askCalled, false, 'a hidden/non-interactive run must never wait on stdin');
    assert.ok(shownMessage, 'should surface a message box instead of hanging silently');
    assert.strictEqual(mainCalled, false, 'must not start the bridge with no addonsDir ever configured');
  });

  // FOUND LIVE 2026-12-12 (laptop): ensureOllamaAndModel's manual-fallback steps (e.g. "run ollama
  // pull yourself") used to only reach console.log - invisible on a hidden autostart/tray-relaunch
  // run, and easy to miss even in a visible window that closes once the bridge takes over. Fixed
  // 2026-12-16 to mirror the addonsDir-detection failure's own showMessageBoxFn treatment.
  await testAsync('setupAndRun surfaces an Ollama/model manual-fallback step via a visible popup, not just console.log', async () => {
    let shownMessage = null;
    let mainCalled = false;
    await setupAndRun({
      loadConfigFn: () => ({ addonsDir: 'C:\\AddOns' }),
      existsSyncFn: (p) => !String(p).includes('config.json'), // first-ever setup, AddOns folder already exists
      ensureOllamaAndModelFn: async () => ({
        modelName: 'qwen2.5:1.5b',
        manualStepsNeeded: ['Run `ollama pull qwen2.5:1.5b` yourself once Ollama is installed.'],
      }),
      saveConfigFn: () => {},
      writeSelfStartupLauncherFn: () => null,
      showMessageBoxFn: (msg) => { shownMessage = msg; },
      mainFn: () => { mainCalled = true; },
    });
    assert.ok(shownMessage, 'a manual Ollama/model fallback must show a popup, not just log to a console nobody may see');
    assert.ok(shownMessage.includes('ollama pull qwen2.5:1.5b'));
    assert.strictEqual(mainCalled, true, 'the bridge should still start even when Ollama/model setup needs manual follow-up');
  });

  console.log(`\n${passed} test(s) passed.`);
  if (process.exitCode) {
    console.log('SOME TESTS FAILED');
  }
})();
