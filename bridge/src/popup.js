'use strict';
// Sophie (Qwen build) - blocking native Windows message box, with an OK button, shown without any
// terminal window. Backs the tray menu's "Calibrate Sophie" flow, which needs to prompt
// "press Enter once you've run the in-game command" without a visible terminal to type into.
// Original code, no new dependency: PowerShell's own System.Windows.Forms.MessageBox ships on
// every Windows install.

const { spawnSync } = require('child_process');

// PowerShell single-quoted strings: the only special case is an embedded single quote, escaped by
// doubling it ('' inside '...'). This is the one substitution needed for safety here.
function escapeForPowerShellSingleQuoted(text) {
  return String(text).replace(/'/g, "''");
}

function showMessageBox(message, title = 'Sophie', spawnSyncFn = spawnSync) {
  const psScript = [
    'Add-Type -AssemblyName System.Windows.Forms;',
    `[System.Windows.Forms.MessageBox]::Show('${escapeForPowerShellSingleQuoted(message)}', '${escapeForPowerShellSingleQuoted(title)}') | Out-Null`,
  ].join(' ');
  spawnSyncFn('powershell', ['-NoProfile', '-WindowStyle', 'Hidden', '-Command', psScript]);
}

module.exports = { showMessageBox, escapeForPowerShellSingleQuoted };
