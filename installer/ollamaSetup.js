'use strict';
// Sophie (Qwen build) - automates the local-AI dependency for a public release install.
//
// install.js got a stranger as far as "the addon is copied and the
// bridge autostarts," then printed a single line telling them to go install Ollama and pull a
// multi-gigabyte model BY HAND before anything would actually work. For "just me" that's a
// one-time annoyance; for "anyone on Forever" it's the single biggest reason a stranger's install
// would silently never work and they'd never know why. This closes that gap: detect, download,
// silently install, and pull the model, with an honest manual fallback at every step that can't
// be fully automated (a GUI installer run elevated, a flaky download, no GPU at all).
//
// Researched, not guessed (Ollama ships no official "silent install" docs page as of this
// writing): the Windows installer is Inno Setup-based, confirmed via its own community Chocolatey
// package (community.chocolatey.org/packages/Ollama) and a third-party silent-install catalog,
// both independently listing the same standard Inno Setup silent switches. Ollama's own docs
// confirm the installer runs per-user, no admin rights required, and supports a `/DIR=` install
// path override. `https://github.com/ollama/ollama/releases/latest/download/OllamaSetup.exe` is
// GitHub's own documented "always the newest release's asset" redirect pattern - not Ollama-
// specific, a general GitHub Releases feature - so this never needs hand-updating for a new
// Ollama version.
//
// Every external call is injectable (spawnSync-shaped / https.get-shaped), same DI convention as
// bridge/src/spotify.js and wowProcessWatch.js, so tests never actually download ~5GB or run a
// real Windows installer.

const { spawnSync } = require('child_process');
const https = require('https');
const fs = require('fs');
const os = require('os');
const path = require('path');

const MODEL_NAME = 'qwen3:8b';
// SMALLER FALLBACK MODEL - added 2026-12-14 (real live gap found on a second machine, not a
// guess): the installer used to ALWAYS pull qwen3:8b regardless of hardware. On a laptop with a
// weaker CPU and no GPU, an 8B model running on a stock `ollama run` config is slow enough on a
// cold load that a single ask can approach or exceed the bridge's 60s timeout (observed live,
// 2026-12-14 session) - the actual fix that session was a hand-edited config.json switching to
// `qwen2.5:1.5b`, which nothing in this installer would ever have suggested to a stranger hitting
// the same thing. Giving every first-time install the same hardware-based choice instead of
// leaving it undiscoverable.
const SMALL_MODEL_NAME = 'qwen2.5:1.5b';
// Rough, deliberately conservative thresholds - RAM and core count are both real, cheap-to-read
// signals (os.totalmem()/os.cpus().length) that correlate with whether an 8B model will run at a
// usable speed on CPU alone; this is a heuristic to avoid the worst case (an unusably slow first
// run with no explanation), not a precise capability benchmark. A machine just under the line
// still gets a model that works, just a smaller one - never a hard failure either way.
const MIN_RAM_BYTES_FOR_LARGE_MODEL = 16 * 1024 * 1024 * 1024; // 16 GB
const MIN_CPU_CORES_FOR_LARGE_MODEL = 6;

// Picks which model to install based on real hardware signals, injectable so tests never touch
// the real machine's os.totalmem()/os.cpus().
function pickModelForHardware({ totalMemBytes, cpuCount }) {
    if (typeof totalMemBytes === 'number' && typeof cpuCount === 'number'
        && totalMemBytes >= MIN_RAM_BYTES_FOR_LARGE_MODEL && cpuCount >= MIN_CPU_CORES_FOR_LARGE_MODEL) {
        return MODEL_NAME;
    }
    return SMALL_MODEL_NAME;
}

const OLLAMA_INSTALLER_URL = 'https://github.com/ollama/ollama/releases/latest/download/OllamaSetup.exe';
// Standard Inno Setup silent switches (see header note): /VERYSILENT suppresses the whole wizard,
// /SUPPRESSMSGBOXES avoids any "already installed"/reboot prompt blocking unattended use,
// /NORESTART never reboots the player's PC out from under them, /SP- skips the "this will install
// ... are you sure" confirmation dialog Inno Setup shows by default.
const SILENT_INSTALL_ARGS = ['/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/SP-'];

function isOllamaInstalled(spawnSyncFn = spawnSync) {
    const result = spawnSyncFn('ollama', ['--version'], { windowsHide: true });
    return !result.error && result.status === 0;
}

// "be transparent" about exactly what's being installed,
// with real version numbers, not vague language). `ollama --version` prints a line like
// "ollama version is 0.40.22" (confirmed live on this machine) - this pulls just the number out
// so the installer can log precisely what got installed, not just that something did.
const OLLAMA_VERSION_RE = /(\d+\.\d+\.\d+)/;
function getOllamaVersion(spawnSyncFn = spawnSync) {
    const result = spawnSyncFn('ollama', ['--version'], { windowsHide: true, encoding: 'utf8' });
    if (result.error || typeof result.stdout !== 'string') return null;
    const match = result.stdout.match(OLLAMA_VERSION_RE);
    return match ? match[1] : null;
}

// this
// used to gate the whole pull step - if `ollama list` showed the model name at all, the pull was
// skipped entirely. A leftover manifest from an earlier INTERRUPTED pull (confirmed live: `ollama
// list` reported qwen3:8b present and 5.2GB, but its blob on disk was only a `.partial` file)
// still matches this check, so a prior failed/cancelled pull would make every future install
// silently skip re-pulling it, and the bridge would fail at runtime trying to actually use it.
// Fixed by never trusting `ollama list` to gate the pull at all - `ollama pull` is itself
// idempotent (Ollama resumes/verifies already-complete layers and finishes near-instantly if
// truly already present), so always calling it is strictly safer than trying to out-guess its own
// state with a separate, less reliable check. `isModelPulled` stays exported (still useful as an
// informational check elsewhere / in tests) but no longer gates anything in ensureOllamaAndModel.
function isModelPulled(modelName, spawnSyncFn = spawnSync) {
    const result = spawnSyncFn('ollama', ['list'], { windowsHide: true, encoding: 'utf8' });
    if (result.error || result.status !== 0 || typeof result.stdout !== 'string') return false;
    return result.stdout.toLowerCase().includes(modelName.toLowerCase());
}

// Follows one redirect hop (GitHub's /releases/latest/download/... is itself a 302 to the real
// asset URL) - httpsGetFn is a thin (url, callback) wrapper around https.get so a test can fake
// the whole network round-trip instead of hitting GitHub for real.
function downloadFile(url, destPath, httpsGetFn, onProgress) {
    return new Promise((resolve, reject) => {
        const request = httpsGetFn(url, (response) => {
            if (response.statusCode >= 300 && response.statusCode < 400 && response.headers.location) {
                downloadFile(response.headers.location, destPath, httpsGetFn, onProgress).then(resolve, reject);
                return;
            }
            if (response.statusCode !== 200) {
                reject(new Error(`download failed: HTTP ${response.statusCode} from ${url}`));
                return;
            }
            const total = parseInt(response.headers['content-length'], 10) || 0;
            let received = 0;
            const fileStream = fs.createWriteStream(destPath);
            response.on('data', (chunk) => {
                received += chunk.length;
                if (onProgress && total > 0) onProgress(received, total);
            });
            response.pipe(fileStream);
            fileStream.on('finish', () => fileStream.close(() => resolve(destPath)));
            fileStream.on('error', reject);
        });
        request.on('error', reject);
    });
}

function runOllamaInstallerSilently(installerPath, spawnSyncFn = spawnSync) {
    const result = spawnSyncFn(installerPath, SILENT_INSTALL_ARGS, { windowsHide: true });
    return !result.error && (result.status === 0 || result.status === null);
}

// Streams `ollama pull`'s own progress output to onProgress rather than buffering silently for
// several minutes with no feedback - a multi-GB download with zero visible progress reads as a
// hung installer to a first-time user.
// this used to forward every
// raw stdout/stderr chunk straight to the log. `ollama pull` redraws its own progress bar in place
// using carriage returns (`\r`) and ANSI codes rather than printing a new line per update, so this
// flooded the terminal with thousands of "pulling manifest"/partial-bar lines instead of a few
// clean updates - confirmed live, not guessed. Fixed the same way downloadFile's own progress
// callback already does it above: parse the percentage out of Ollama's own text and only log once
// per new 10% step, so a first-time user sees occasional real progress instead of a scroll of
// noise (or, on a narrow terminal, what reads as a hang).
const PULL_PERCENT_RE = /(\d{1,3})%/;
function pullModel(modelName, spawnFn, onProgress) {
    return new Promise((resolve) => {
        const child = spawnFn('ollama', ['pull', modelName], { windowsHide: true });
        let lastLoggedPercent = -1;
        const handleChunk = (chunk) => {
            if (!onProgress) return;
            const text = chunk.toString();
            const match = text.match(PULL_PERCENT_RE);
            if (match) {
                const percent = parseInt(match[1], 10);
                if (percent !== lastLoggedPercent && percent % 10 === 0) {
                    onProgress(`${percent}%`);
                    lastLoggedPercent = percent;
                }
                return;
            }
            // A non-percentage line (e.g. "pulling manifest", "success") is real, infrequent
            // status text, not a redrawn progress bar - always worth showing as-is.
            const trimmed = text.trim();
            if (trimmed) onProgress(trimmed);
        };
        child.stdout.on('data', handleChunk);
        child.stderr.on('data', handleChunk);
        child.on('close', (code) => resolve(code === 0));
        child.on('error', () => resolve(false));
    });
}

// The one real entry point install.js calls. Every network/process dependency is injectable so
// the test suite can exercise every branch (already-installed, download failure, silent-install
// failure, model-pull failure) without touching the real network or filesystem outside a temp dir.
// Returns a plain status object rather than throwing - a failure here must never abort the rest of
// the install (the addon/bridge/autostart steps are still worth completing even if this fails),
// matching this project's standing "degrade honestly, never block on a non-critical step" pattern.
async function ensureOllamaAndModel({
    spawnSyncFn = spawnSync,
    spawnFn = require('child_process').spawn,
    httpsGetFn = https.get,
    log = console.log,
    tempDir = os.tmpdir(),
    // Hardware-based pick (2026-12-14) - caller may override with an explicit modelName (e.g. the
    // player's own config.json already names one) to skip the heuristic entirely.
    modelName = pickModelForHardware({ totalMemBytes: os.totalmem(), cpuCount: os.cpus().length }),
} = {}) {
    const status = { ollamaInstalled: false, modelPulled: false, modelName, manualStepsNeeded: [] };

    if (isOllamaInstalled(spawnSyncFn)) {
        status.ollamaInstalled = true;
        const version = getOllamaVersion(spawnSyncFn);
        status.ollamaVersion = version;
        log(version ? `Ollama is already installed (version ${version}).` : 'Ollama is already installed.');
    } else {
        log('Ollama not found - downloading the installer (this can take a minute)...');
        const installerPath = path.join(tempDir, 'OllamaSetup.exe');
        try {
            let lastPercent = -1;
            await downloadFile(OLLAMA_INSTALLER_URL, installerPath, httpsGetFn, (received, total) => {
                const percent = Math.floor((received / total) * 100);
                if (percent !== lastPercent && percent % 10 === 0) {
                    log(`  downloading... ${percent}%`);
                    lastPercent = percent;
                }
            });
        } catch (err) {
            log(`  download failed: ${err.message}`);
            status.manualStepsNeeded.push('Download and install Ollama yourself from https://ollama.com/download/windows');
            return status;
        }
        log('Installing Ollama silently (no window should appear)...');
        if (runOllamaInstallerSilently(installerPath, spawnSyncFn) && isOllamaInstalled(spawnSyncFn)) {
            status.ollamaInstalled = true;
            const version = getOllamaVersion(spawnSyncFn);
            status.ollamaVersion = version;
            log(version ? `  -> Ollama installed (version ${version}).` : '  -> Ollama installed.');
        } else {
            log('  silent install did not confirm success.');
            status.manualStepsNeeded.push(
                `Run the downloaded installer yourself: ${installerPath}`
            );
            return status;
        }
    }

    // Deliberately NOT gated on isModelPulled anymore - see that function's own 2026-12-15 header
    // note. `ollama pull` is idempotent: it finishes almost instantly (with a clean "success") if
    // the model is genuinely already fully present, and otherwise resumes/completes it - so always
    // calling it is strictly safer than trusting `ollama list` to prove the model is usable.
    log(`Pulling ${modelName} (near-instant if already present; this can take a while otherwise)...`);
    // Tracks the last real (non-percentage) status line `ollama pull` printed, purely so a FAILED
    // pull's manual-fallback message can say something more useful than "it failed" - found live
    // 2026-12-12 (laptop): a pull silently never completed and the only diagnostic available
    // afterward was an empty `ollama list`, with no record anywhere of what `ollama pull` itself
    // had actually said (network error? disk space? killed mid-download?). Captured here instead of
    // changing pullModel's own return shape, so its existing plain-boolean contract (and the tests
    // that depend on it) stays untouched.
    let lastStatusLine = null;
    const pulled = await pullModel(modelName, spawnFn, (line) => {
        const trimmed = line.trim();
        if (!trimmed) return;
        // pullModel's own onProgress calls this with either a bare "NN%" (a real percentage step)
        // or an arbitrary trimmed status line ("pulling manifest", "success", an error message) -
        // only the latter is useful as a human-readable "what happened last" summary.
        if (!/^\d{1,3}%$/.test(trimmed)) lastStatusLine = trimmed;
        log(`  ${trimmed}`);
    });
    if (pulled) {
        status.modelPulled = true;
        log(`  -> ${modelName} ready.`);
    } else {
        const detail = lastStatusLine ? ` (last message seen: "${lastStatusLine}")` : ' (no output was captured at all - process may have been killed or never started)';
        status.manualStepsNeeded.push(`Run \`ollama pull ${modelName}\` yourself once Ollama is installed.${detail}`);
    }
    return status;
}

module.exports = {
    MODEL_NAME, SMALL_MODEL_NAME, OLLAMA_INSTALLER_URL, SILENT_INSTALL_ARGS,
    MIN_RAM_BYTES_FOR_LARGE_MODEL, MIN_CPU_CORES_FOR_LARGE_MODEL,
    isOllamaInstalled, getOllamaVersion, isModelPulled, pickModelForHardware, downloadFile,
    runOllamaInstallerSilently, pullModel, ensureOllamaAndModel,
};
