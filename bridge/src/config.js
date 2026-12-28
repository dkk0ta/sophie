'use strict';
// Sophie (Qwen build) - bridge configuration. Reads overrides from %APPDATA%\Sophie\config.json
// if present, otherwise falls back to sensible defaults. Original code.

const fs = require('fs');
const os = require('os');
const path = require('path');

const CONFIG_DIR = path.join(process.env.APPDATA || os.homedir(), 'Sophie');
const CONFIG_PATH = path.join(CONFIG_DIR, 'config.json');

const DEFAULTS = {
  // Where the WoW client's Interface/AddOns folder lives. Must be filled in by the installer
  // (it can be auto-detected from the registry / common install paths) - null until then.
  addonsDir: null,
  // Pixel-channel capture geometry. anchorX/anchorY/cellPx are the Lua side's REQUESTED values
  // (addon/Sophie/Core.lua's grid constants) - kept for reference, but capture.js no longer
  // trusts them directly. `calibration` holds the MEASURED real screen values, which differ from
  // the requested ones even with WoW's "Pixel Perfect" enabled (see capture.js's revision note).
  // `installer/calibrate.js` fills this in automatically (run it while /sophie calibrate's marker
  // pattern is showing in-game) - see bridge/src/calibrate.js for the detection logic. The values
  // below are the fallback DEFAULT only, from one hand measurement at 2560x1440 - they are NOT
  // universal; a different resolution/UI-scale setup should just run the calibration script
  // rather than trust these numbers.
  pixel: {
    anchorX: 4,
    anchorY: 4,
    cellPx: 6,
    gridSize: 8,
    calibration: { originX: 5, originY: 5, cellPitch: 57 / 8 },
  },
  // Top-left corner of the WoW window's client area, in real screen pixels. Defaults to (0,0),
  // i.e. assumes fullscreen/borderless-fullscreen on the primary monitor - see capture.js's
  // documented limitation. Set this manually if running windowed.
  windowOffset: { x: 0, y: 0 },
  // Must stay meaningfully faster than Core.lua's own CHUNK_DISPLAY_SECONDS (how often the addon
  // switches to the next outbound pixel chunk, currently 150ms) - polling at the same rate is a
  // 1:1 race with zero margin. Any single missed/corrupted capture tick (this project's own
  // bridge.log shows real, if infrequent, "CopyFromScreen ... invalid handle" capture failures)
  // then permanently costs the bridge a whole chunk-display window it can't get back, and a
  // longer message (more unique chunks needed) has far less slack to absorb that before Core.lua's
  // MESSAGE_DISPLAY_SECONDS runs out and the addon reverts to idle, silently abandoning the
  // partially-assembled message - see test/pollTimingDriftRegression.test.js for a deterministic
  // repro of this failure mode and the fix. 50ms gives a ~3x sampling margin over the addon's
  // 150ms switch rate, so one noisy/missed tick no longer costs a whole chunk window. Capture is
  // cheap (no per-poll process spawn, see persistentCapture.js), so polling 3x more often has
  // negligible cost. An existing config.json on disk that pins an older value is NOT silently
  // overridden by this default (see loadConfig's `{...DEFAULTS, ...fromDisk}` merge) - it needs
  // updating by hand too.
  pollIntervalMs: 50,
  llm: {
    mode: 'ollama', // 'ollama' = real local model call, 'echo' = transport-only test, no model needed
    baseUrl: 'http://127.0.0.1:11434',
    model: 'qwen3:8b',
  },
  // Real wowtbc.gg talent/BiS/loot/profession/attunement grounding (src/wowtbc/*.js) - the
  // BRIDGE fetches real community-site data when a question explicitly names a class/spec/
  // dungeon/profession, and hands it to the model as grounding. Default on since it only ever
  // adds real data, never replaces the model's own answer; set enabled: false here to turn it off
  // entirely (e.g. for offline use, or if the player doesn't want a third-party site queried on
  // their behalf).
  wowtbc: {
    enabled: true,
  },
  // Slot addressing is derived from each question's own sequence number (see main.js's
  // slotForSequence), not an independent persisted counter - a leftover `nextSlot` key in an old
  // config.json on disk is simply ignored, not an error.

  // per-machine Spotify Web API credentials for "play a shared song" - each
  // player registers their OWN Spotify Developer app (free, no shared-quota 5-user cap issue since
  // each app only ever has its own owner as a user) and runs installer/spotifyLogin.js once to
  // fill clientId/clientSecret/refreshToken in here. null until that setup runs - every caller
  // checks for that and fails honestly rather than guessing/erroring. config.json lives entirely
  // outside the repo (%APPDATA%\Sophie\config.json), so these credentials are never committed.
  spotify: {
    clientId: null,
    clientSecret: null,
    redirectUri: 'http://127.0.0.1:8732/callback',
    refreshToken: null,
  },
};

function loadConfig() {
  let fromDisk = {};
  if (fs.existsSync(CONFIG_PATH)) {
    try {
      fromDisk = JSON.parse(fs.readFileSync(CONFIG_PATH, 'utf8'));
    } catch (err) {
      console.error(`Warning: config.json at ${CONFIG_PATH} is invalid JSON, using defaults. (${err.message})`);
    }
  }
  return {
    ...DEFAULTS,
    ...fromDisk,
    pixel: {
      ...DEFAULTS.pixel,
      ...fromDisk.pixel,
      calibration: { ...DEFAULTS.pixel.calibration, ...(fromDisk.pixel && fromDisk.pixel.calibration) },
    },
    llm: { ...DEFAULTS.llm, ...fromDisk.llm },
    wowtbc: { ...DEFAULTS.wowtbc, ...fromDisk.wowtbc },
    spotify: { ...DEFAULTS.spotify, ...fromDisk.spotify },
  };
}

function saveConfig(config) {
  fs.mkdirSync(CONFIG_DIR, { recursive: true });
  fs.writeFileSync(CONFIG_PATH, JSON.stringify(config, null, 2), 'utf8');
}

module.exports = { loadConfig, saveConfig, CONFIG_DIR, CONFIG_PATH, DEFAULTS };
