'use strict';
// Sophie (Qwen build) - one-time installer. Run with `node installer/install.js`.
// Original code. Does four things:
//   1. Finds (or asks for) the WoW: Forever Interface/AddOns folder.
//   2. Copies the Sophie addon into it.
//   3. Generates the inbound reply-slot pool (400 as of 2026-11-26, see slotPool.js's
//      SLOT_COUNT - see docs/PROTOCOL.md section 2).
//   4. Writes the bridge's config.json and sets up silent autostart (hidden .vbs in the
//      Windows Startup folder - no visible window, consistent with the "no terminal" goal).

const fs = require('fs');
const os = require('os');
const path = require('path');
const readline = require('readline');
const { saveConfig, loadConfig } = require('../bridge/src/config');
const { ensureSlotsExist } = require('../bridge/src/slotPool');
const { ensureOllamaAndModel } = require('./ollamaSetup');

const REPO_ROOT = path.join(__dirname, '..');
const ADDON_SOURCE = path.join(REPO_ROOT, 'addon', 'Sophie');

// this only ever checked the C: drive, under a short list of
// common folder names. The real install this whole project was live-tested against was at
// `D:\Spiele\blizzard\World of Warcraft\_forever_\...` - a perfectly normal custom install
// location (different drive, different folder names entirely) that this function would have
// completely missed, silently falling through to the manual-path prompt for most real users with
// a non-default install. Fixed by checking every available drive letter for the suffix path
// `World of Warcraft\_forever_\Interface\AddOns` at its root AND a few one-level-deeper common
// publisher folder names, instead of hardcoding full paths on C: only.
const COMMON_SUFFIX_PATHS = [
  ['World of Warcraft', '_forever_', 'Interface', 'AddOns'],
  ['Games', 'World of Warcraft', '_forever_', 'Interface', 'AddOns'],
  ['Program Files', 'World of Warcraft', '_forever_', 'Interface', 'AddOns'],
  ['Program Files (x86)', 'World of Warcraft', '_forever_', 'Interface', 'AddOns'],
  ['Battle.net', 'World of Warcraft', '_forever_', 'Interface', 'AddOns'],
  ['Blizzard', 'World of Warcraft', '_forever_', 'Interface', 'AddOns'],
  ['Spiele', 'blizzard', 'World of Warcraft', '_forever_', 'Interface', 'AddOns'], // confirmed real install layout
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

// this used to copy only top-level
// files via fs.copyFileSync, which throws (EPERM/EISDIR) the moment it reaches a subdirectory -
// and the addon source genuinely has one the .toc file itself requires at runtime
// (DungeonFallback/*.lua, loaded as DungeonRecommendation.lua's offline fallback data - see the
// .toc's own DungeonFallback\ lines). A fresh install on a new machine would have crashed outright
// during this exact step, never even reaching config/autostart setup - confirmed by calling this
// function directly against a throwaway temp directory, which failed with
// "EPERM: operation not permitted, copyfile ...DungeonFallback -> ...DungeonFallback" every time.
// Switched to fs.cpSync's own recursive copy, which handles subdirectories (and any future one)
// correctly without this function needing to know which specific folders exist. The other two
// existing subdirectories (sprite_src_new/sprite_src_shadow) are dev-only source PNGs for
// generating in-game textures elsewhere - never referenced by the .toc or any runtime Lua file -
// so copying them too is harmless, just a few extra KB the addon folder never actually loads.
function copyAddonFolder(addonsDir) {
  const dest = path.join(addonsDir, 'Sophie');
  fs.cpSync(ADDON_SOURCE, dest, { recursive: true });
  return dest;
}

function writeStartupLauncher() {
  const startupDir = path.join(
    os.homedir(),
    'AppData',
    'Roaming',
    'Microsoft',
    'Windows',
    'Start Menu',
    'Programs',
    'Startup'
  );
  if (!fs.existsSync(startupDir)) {
    console.warn(`Startup folder not found at ${startupDir} - skipping autostart setup.`);
    return null;
  }
  const bridgeMain = path.join(REPO_ROOT, 'bridge', 'src', 'main.js');
  const vbsPath = path.join(startupDir, 'SophieBridge.vbs');
  // WScript.Shell.Run with windowStyle=0 launches node.exe with NO visible console window.
  const vbsContent = [
    'Set WshShell = CreateObject("WScript.Shell")',
    `WshShell.Run "node.exe ""${bridgeMain}""", 0, False`,
  ].join('\r\n');
  fs.writeFileSync(vbsPath, vbsContent, 'utf8');
  return vbsPath;
}

function ask(question) {
  const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
  return new Promise((resolve) => {
    rl.question(question, (answer) => {
      rl.close();
      resolve(answer.trim());
    });
  });
}

async function main() {
  console.log('Sophie - installer\n');

  let addonsDir = detectAddonsDir();
  if (!addonsDir) {
    console.log("Couldn't auto-detect your WoW: Forever AddOns folder.");
    addonsDir = await ask('Paste the full path to Interface\\AddOns: ');
  } else {
    console.log(`Found AddOns folder: ${addonsDir}`);
  }

  if (!fs.existsSync(addonsDir)) {
    console.error(`That folder does not exist: ${addonsDir}`);
    process.exit(1);
  }

  console.log('Installing the Sophie addon...');
  const dest = copyAddonFolder(addonsDir);
  console.log(`  -> ${dest}`);

  console.log('Generating the inbound reply-slot pool (first run may take a few seconds)...');
  ensureSlotsExist(addonsDir);
  console.log('  -> done');

  const config = loadConfig();
  config.addonsDir = addonsDir;
  saveConfig(config);
  console.log('Saved bridge config.');

  const vbsPath = writeStartupLauncher();
  if (vbsPath) {
    console.log(`Autostart configured: ${vbsPath}`);
  }

  console.log('\nSetting up the local AI model (picking a size based on this machine\'s RAM/CPU)...');
  const ollamaStatus = await ensureOllamaAndModel();
  // ensureOllamaAndModel can pick a different model than config.js's
  // hardcoded default (qwen3:8b) based on real hardware - without this, the bridge would still try
  // to call whatever model config.js defaults to, not the one actually pulled. Persist the real
  // pick so the two stay in sync.
  if (ollamaStatus.modelName) {
    const latestConfig = loadConfig();
    latestConfig.llm = latestConfig.llm || {};
    latestConfig.llm.model = ollamaStatus.modelName;
    saveConfig(latestConfig);
    console.log(`Using model: ${ollamaStatus.modelName}`);
  }

  // the installer used to
  // only ever write the autostart .vbs, never actually launch it - so a first-time user finished
  // the install with no bridge running at all, and nothing would work until their next login
  // (when the Startup folder entry finally fires). From a stranger's point of view that reads as
  // "the install is broken," not "restart your computer." Launch it immediately too, the same way
  // this project's own sessions restart the bridge by hand (wscript.exe running the .vbs
  // launches node.exe with no visible window, per writeStartupLauncher's own header above).
  // this used to launch the
  // bridge BEFORE the model pick above was persisted to config.json. The bridge reads config.json
  // once at its own startup - launching it here, before the hardware-based model gets saved, would
  // start it on config.js's hardcoded default (qwen3:8b) rather than the real pick, on a machine
  // that may have been specifically given the SMALL model to avoid exactly that model being too
  // slow for the bridge's own timeout. Moved to after the model/config write above so the bridge
  // only ever starts with the real, already-persisted model choice in place.
  if (vbsPath) {
    try {
      require('child_process').spawn('wscript.exe', [vbsPath], { detached: true, stdio: 'ignore' }).unref();
      console.log('Bridge started.');
    } catch (err) {
      console.log(`Couldn't start the bridge automatically (${err.message}) - it will start at your next login instead.`);
    }
  }

  console.log('\nInstall complete.');
  console.log('IMPORTANT: this generates the slot pool now, but WoW only scans Interface/AddOns');
  console.log('for new addon folders at launch - so fully restart the WoW client (not just');
  console.log('/reload) at least once after this install before using Sophie in-game.');
  console.log('\nONE MORE REQUIRED STEP - pixel-grid calibration (every machine needs its own,');
  console.log('screen resolution/window position differ):');
  console.log('  1. After restarting WoW, log in and make sure the game window is visible on screen.');
  console.log('  2. In WoW, run:  /sophie calibrate   (shows a pattern for ~30 seconds)');
  console.log('  3. Within that window, in a terminal run:  node installer/calibrate.js');
  console.log('     and press Enter when it prompts you.');
  console.log('  4. Restart the bridge afterward (end the node.exe process, then relaunch it from');
  console.log('     the Windows Startup folder shortcut) so it picks up the new calibration.');
  console.log('Skipping this step means Sophie will never be able to reply - the bridge reads her');
  console.log('replies off exact screen pixel coordinates, which are different on every machine.');
  if (ollamaStatus.manualStepsNeeded.length > 0) {
    console.log('\nA few things need your own attention before Sophie can actually answer:');
    for (const step of ollamaStatus.manualStepsNeeded) console.log(`  - ${step}`);
  } else {
    // "be transparent" about exactly what got installed,
    // with real version numbers, not vague language) - names the real Ollama version and exact
    // model tag that just got set up, not just "the AI stuff."
    const versionNote = ollamaStatus.ollamaVersion ? ` (version ${ollamaStatus.ollamaVersion})` : '';
    console.log(`\nInstalled: Ollama${versionNote}, and the ${ollamaStatus.modelName} model - both `
      + 'free, open-source, and running entirely on this computer. No manual AI setup needed.');
  }
}

// this used to call main() unconditionally at module load,
// meaning merely `require`-ing this file for testing (or from any other script) would silently
// run the ENTIRE installer - copying files, generating the slot pool, writing config, setting up
// autostart - with no way to just import its helper functions. Matches the safe pattern already
// used in bridge/src/main.js.
if (require.main === module) {
  main();
}

module.exports = { detectAddonsDir, availableDriveLetters, copyAddonFolder, writeStartupLauncher };
