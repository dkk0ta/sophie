'use strict';
// Sophie (Qwen build) - the single packaged entry point a real end user actually runs
// ("SophieSetup.exe"). Added 2026-12-14 as part of the "idiot-proof install" redesign.
//
// Unlike installer/install.js (the dev-only, terminal-based installer used while working on this
// repo, which also copies the addon folder itself), this file assumes the addon already came from
// CurseForge separately - CurseForge can only ever distribute addon files (Lua/XML/TOC), never a
// companion desktop program, so the real distribution split is: addon via CurseForge, this exe via
// a separate download link (GitHub Releases or similar). This file's only job is the bridge-side
// setup (find the AddOns folder so the bridge knows where to read/write - NOT to copy anything
// into it; set up Ollama/the model; configure autostart) - then it BECOMES the bridge, in the same
// process, so there is exactly one program to ever double-click, both the first time and forever
// after (the tray menu's "Restart Bridge" just runs this same exe again via the autostart launcher
// this writes). A normal restart/login run takes a fast path straight into the bridge once setup
// has completed once - see setupAndRun's own note below for why the full provisioning pass used to
// run every single time, and why that was a real bug, not just wasted work.
//
// bridge/src/main.js's own main() already self-heals the one thing that actually needs creating at
// runtime (the reply-slot pool, via ensureSlotsExist) as long as config.addonsDir is set - so
// finding/saving that path is the one truly required step here; Ollama/model setup is best-effort
// (an honest manual fallback if it can't be automated, same as install.js).

const fs = require('fs');
const path = require('path');
const os = require('os');
const readline = require('readline');
const { loadConfig, saveConfig, CONFIG_PATH } = require('../bridge/src/config');
const { ensureOllamaAndModel } = require('./ollamaSetup');
const { showMessageBox } = require('../bridge/src/popup');

function ask(question) {
  const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
  return new Promise((resolve) => {
    rl.question(question, (answer) => {
      rl.close();
      resolve(answer.trim());
    });
  });
}

// Mirrors install.js's own detectAddonsDir exactly (same real install layouts this project has
// already confirmed) - duplicated rather than required from install.js so this file never pulls
// in install.js's addon-copying code path (ADDON_SOURCE/copyAddonFolder) at all, which assumes a
// repo checkout this packaged exe won't have.
const COMMON_SUFFIX_PATHS = [
  ['World of Warcraft', '_forever_', 'Interface', 'AddOns'],
  ['Games', 'World of Warcraft', '_forever_', 'Interface', 'AddOns'],
  ['Program Files', 'World of Warcraft', '_forever_', 'Interface', 'AddOns'],
  ['Program Files (x86)', 'World of Warcraft', '_forever_', 'Interface', 'AddOns'],
  ['Battle.net', 'World of Warcraft', '_forever_', 'Interface', 'AddOns'],
  ['Blizzard', 'World of Warcraft', '_forever_', 'Interface', 'AddOns'],
  ['Spiele', 'blizzard', 'World of Warcraft', '_forever_', 'Interface', 'AddOns'],
];

function availableDriveLetters() {
  const drives = [];
  for (let code = 'C'.charCodeAt(0); code <= 'Z'.charCodeAt(0); code++) {
    const letter = String.fromCharCode(code);
    if (fs.existsSync(`${letter}:\\`)) {
      drives.push(letter);
    }
  }
  return drives;
}

function detectAddonsDir() {
  const userHomeCandidate = path.join(os.homedir(), 'World of Warcraft', '_forever_', 'Interface', 'AddOns');
  if (fs.existsSync(userHomeCandidate)) {
    return userHomeCandidate;
  }
  for (const letter of availableDriveLetters()) {
    for (const suffix of COMMON_SUFFIX_PATHS) {
      const candidate = `${letter}:\\${suffix.join('\\')}`;
      if (fs.existsSync(candidate)) {
        return candidate;
      }
    }
  }
  return null;
}

// Packaged (`pkg`) builds set process.pkg - point the autostart launcher at THIS exe directly
// (process.execPath), since a packaged install has no separate node.exe/project checkout to run
// `node src/main.js` against. Falls back to the dev node-based launch line when run unpackaged
// (e.g. `node installer/sophieSetupEntry.js` during development) - same launcher install.js's own
// writeStartupLauncher already writes, kept in sync by hand since they serve the same two real
// run modes this project has.
function writeSelfStartupLauncher({
  homedir = os.homedir(),
  existsSyncFn = fs.existsSync,
  writeFileSyncFn = fs.writeFileSync,
  isPackaged = !!process.pkg,
  execPath = process.execPath,
} = {}) {
  const startupDir = path.join(
    homedir, 'AppData', 'Roaming', 'Microsoft', 'Windows', 'Start Menu', 'Programs', 'Startup'
  );
  if (!existsSyncFn(startupDir)) {
    console.warn(`Startup folder not found at ${startupDir} - skipping autostart setup.`);
    return null;
  }
  const vbsPath = path.join(startupDir, 'SophieBridge.vbs');
  const runLine = isPackaged
    ? `WshShell.Run """${execPath}""", 0, False`
    : `WshShell.Run "node.exe ""${path.join(__dirname, '..', 'bridge', 'src', 'main.js')}""", 0, False`;
  const vbsContent = ['Set WshShell = CreateObject("WScript.Shell")', runLine].join('\r\n');
  writeFileSyncFn(vbsPath, vbsContent, 'utf8');
  return vbsPath;
}

// A real end user's install is "done" once an addonsDir has actually been saved to disk - that
// only ever happens at the end of a full setup pass below. Checked BEFORE this run touches
// anything, so a prior successful setup is never confused with this run's own in-memory defaults
// (config.js's loadConfig always fills in DEFAULTS.llm.model etc. even with no config.json on disk
// at all, so "config.addonsDir is set" alone isn't enough - it could just be this run's own
// not-yet-saved default object).
function hasCompletedSetupBefore(config, { configPathExistsFn = fs.existsSync, existsSyncFn = fs.existsSync } = {}) {
  return configPathExistsFn(CONFIG_PATH) && !!config.addonsDir && existsSyncFn(config.addonsDir);
}

// Separated from the one-time provisioning below (2026-12-15, fixing a bug Codex's source review
// caught): every previous version of this file ran the FULL setup pass - hardware-based model
// pick, `ollama pull`, AddOns re-detection - on every single launch, because this same exe is also
// what Windows autostart and the tray's "Restart Bridge" run on every login/restart, forever. Two
// concrete real problems with that: (1) the hardware auto-picker had no way to know the player
// already had a deliberately-configured model, so a normal restart could silently pull and switch
// to a different model than the one actually in config.json; (2) if AddOns-folder detection ever
// failed, this fell back to `readline`'s terminal prompt - but the autostart `.vbs` launches fully
// hidden with no terminal attached, so that prompt would wait on stdin forever with nothing ever
// shown to the player, who'd just see "Sophie never starts" with no explanation.
//
// Normal login/restart now takes the fast path straight into the bridge whenever setup has
// already completed once. Re-running the full provisioning pass is now something only an explicit
// "Run Setup Again" action asks for (forceSetup: true) - see trayActions.js's runSetupAgain and the
// `--setup` CLI flag below.
async function setupAndRun({
  loadConfigFn = loadConfig,
  saveConfigFn = saveConfig,
  ensureOllamaAndModelFn = ensureOllamaAndModel,
  detectAddonsDirFn = detectAddonsDir,
  writeSelfStartupLauncherFn = writeSelfStartupLauncher,
  existsSyncFn = fs.existsSync,
  askFn = ask,
  showMessageBoxFn = showMessageBox,
  mainFn,
  forceSetup = false,
  // Hidden autostart/tray-relaunch runs have no attached console - never block those on stdin.
  isInteractive = process.stdin.isTTY === true,
} = {}) {
  const config = loadConfigFn();
  // Captured before anything in THIS run saves config.json, so it reflects whether a previous run
  // ever completed - see hasCompletedSetupBefore's own note on why this can't just be inferred
  // from the in-memory config object alone.
  const configPathExisted = existsSyncFn(CONFIG_PATH);

  if (!forceSetup && hasCompletedSetupBefore(config, { configPathExistsFn: () => configPathExisted, existsSyncFn })) {
    console.log(`Sophie - using saved AddOns folder: ${config.addonsDir}`);
    // Idempotent and cheap (no process spawn, no network) - still fine to run every time, unlike
    // the provisioning below. Recreates the launcher if the player ever deleted it by hand.
    const vbsPath = writeSelfStartupLauncherFn();
    if (vbsPath) console.log(`Autostart launcher: ${vbsPath}`);
    console.log('Starting...\n');
    (mainFn || require('../bridge/src/main').main)();
    return;
  }

  console.log('Sophie - setting up...\n');

  if (!config.addonsDir || !existsSyncFn(config.addonsDir)) {
    let addonsDir = detectAddonsDirFn();
    if (!addonsDir) {
      if (isInteractive) {
        console.log("Couldn't auto-detect your WoW: Forever AddOns folder.");
        addonsDir = await askFn('Paste the full path to Interface\\AddOns: ');
      } else {
        const message =
          "Sophie couldn't find your WoW: Forever AddOns folder automatically, and this is a " +
          'hidden background run with nowhere to ask you for it.\n\n' +
          'Double-click SophieSetup.exe directly (not through Windows login) to enter the path by hand.';
        console.error(message);
        showMessageBoxFn(message, 'Sophie - setup needed');
        return; // never block a hidden run on stdin forever - and never start the bridge with no addonsDir
      }
    } else {
      console.log(`Found AddOns folder: ${addonsDir}`);
    }
    config.addonsDir = addonsDir;
    saveConfigFn(config);
  } else {
    console.log(`Using AddOns folder: ${config.addonsDir}`);
  }

  console.log("\nSetting up the local AI (near-instant if it's already installed)...");
  // If this is a REPAIR run on top of a config that already completed setup before, keep the
  // player's already-configured model instead of letting the hardware heuristic silently pick a
  // different one - that heuristic should only ever decide on a genuine first-ever setup.
  const ollamaOptions = (configPathExisted && config.llm && config.llm.model)
    ? { modelName: config.llm.model }
    : {};
  const ollamaStatus = await ensureOllamaAndModelFn(ollamaOptions);
  if (ollamaStatus.modelName) {
    const latestConfig = loadConfigFn();
    latestConfig.llm = latestConfig.llm || {};
    latestConfig.llm.model = ollamaStatus.modelName;
    saveConfigFn(latestConfig);
  }
  if (ollamaStatus.manualStepsNeeded.length > 0) {
    console.log('\nA few things need your own attention before Sophie can actually answer:');
    for (const step of ollamaStatus.manualStepsNeeded) console.log(`  - ${step}`);
    // FOUND LIVE 2026-12-12 (laptop): this used to be console.log-only, same gap the AddOns-folder
    // detection failure above already got fixed for - a hidden autostart/tray-relaunch run has no
    // attached console, so these lines went nowhere anyone could see, and the model silently never
    // got pulled with no visible explanation. Mirrors that same showMessageBoxFn treatment here,
    // unconditionally (not just the non-interactive case) - even a VISIBLE console window closes
    // once setup finishes and the bridge takes over in the same process, so a popup is the only
    // reliably-seen channel either way.
    showMessageBoxFn(
      'Sophie needs a little help before she can actually answer questions:\n\n'
        + ollamaStatus.manualStepsNeeded.map((step) => `- ${step}`).join('\n'),
      'Sophie - setup needed'
    );
  } else {
    const versionNote = ollamaStatus.ollamaVersion ? ` (version ${ollamaStatus.ollamaVersion})` : '';
    console.log(`  -> Ollama${versionNote} and ${ollamaStatus.modelName} ready.`);
  }

  const vbsPath = writeSelfStartupLauncherFn();
  if (vbsPath) console.log(`\nAutostart configured: ${vbsPath}`);

  console.log('\nSetup complete. Sophie is starting now - you can close this window.\n');
  (mainFn || require('../bridge/src/main').main)();
}

if (require.main === module) {
  // `--setup` is what trayActions.js's runSetupAgain relaunches this exe with to force a full
  // repair pass on demand - see that file's own note for why a plain relaunch can't do this (a
  // normal run now deliberately takes the fast path once setup has completed once).
  const forceSetup = process.argv.includes('--setup');
  setupAndRun({ forceSetup });
}

module.exports = {
  setupAndRun, writeSelfStartupLauncher, detectAddonsDir, availableDriveLetters,
  hasCompletedSetupBefore,
};
