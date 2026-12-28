'use strict';
// Sophie (Qwen build) - builds the single distributable SophieSetup.exe from
// installer/sophieSetupEntry.js. Run with `node installer/buildExe.js`.
//
// A repeatable, reviewable build script, rather than retyping the right `npx @yao-pkg/pkg ...`
// flags from memory each time.
//
// Packages the entry point (and everything it requires: the installer's own detect/ollama-setup
// code, and the WHOLE bridge - config/capture/codec/llm/voice/etc. - since sophieSetupEntry.js
// hands off into bridge/src/main.js's own main() once setup is done) into one real .exe. Uses
// `@yao-pkg/pkg` (the actively maintained fork of the now-unmaintained `vercel/pkg`) - already a
// bridge devDependency, and produces a working packaged exe including a real system tray icon
// (see trayApp.js's copyDir setting, needed for exactly this).
//
// `pkg.assets` in bridge/package.json is the OTHER half of that proof: pkg's static analysis only
// auto-bundles files it can trace through require()/literal fs paths - it does NOT auto-detect the
// systray2 helper binary, kokoro-js's voice data, or onnxruntime-node's native binding, all of
// which are loaded via dynamic fs calls with computed paths. Those are listed explicitly there.

const path = require('path');
const fs = require('fs');

const BRIDGE_DIR = path.join(__dirname, '..', 'bridge');
const ENTRY = path.join(__dirname, 'sophieSetupEntry.js');
const OUT_DIR = path.join(__dirname, '..', 'dist');
const OUT_NAME = 'SophieSetup.exe';

// Injectable so a test can confirm the exact command this builds without actually invoking pkg
// (a real build takes minutes and produces a multi-hundred-MB file - not something to run in the
// normal test suite).
function buildExe({ execFn = require('child_process').execFileSync, target = 'node22-win-x64' } = {}) {
  if (!fs.existsSync(OUT_DIR)) fs.mkdirSync(OUT_DIR, { recursive: true });

  // Runs pkg's own JS entry point directly with `node`, rather than its .bin/pkg.cmd shim - a
  // .cmd file isn't directly spawnable (EINVAL) without shell:true, and passing an args array
  // with shell:true is a real (if low-risk here, since every arg is our own controlled path, never
  // user input) footgun Node's own docs warn against - this sidesteps both at once.
  const pkgEntry = path.join(BRIDGE_DIR, 'node_modules', '@yao-pkg', 'pkg', 'lib-es5', 'bin.js');
  const args = [
    pkgEntry,
    '-c', path.join(BRIDGE_DIR, 'package.json'), // pkg.assets (systray2/kokoro-js/onnxruntime-node) lives here
    '-t', target,
    '--output', path.join(OUT_DIR, OUT_NAME), // pkg wants ONE of --output/--out-path, not both
    ENTRY,
  ];

  console.log(`Building ${OUT_NAME} (this can take a minute or two)...`);
  // cwd MUST be bridge/ (not this file's own directory) - pkg.assets in bridge/package.json are
  // relative globs ("node_modules/systray2/..."), resolved against the process's cwd, not against
  // -c's path or the entry file's location. Running pkg from the wrong cwd is exactly how the
  // systray/voice/onnx assets would silently fail to bundle at all.
  execFn(process.execPath, args, { stdio: 'inherit', cwd: BRIDGE_DIR });

  const outPath = path.join(OUT_DIR, OUT_NAME);
  console.log(`\nBuilt: ${outPath}`);
  return outPath;
}

if (require.main === module) {
  buildExe();
}

module.exports = { buildExe, BRIDGE_DIR, ENTRY, OUT_DIR, OUT_NAME };
