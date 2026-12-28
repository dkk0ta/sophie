'use strict';
// Sophie (Qwen build) - AI Voice: a real synthesized voice (Kokoro, local, no API key) read aloud
// after each reply. Ported from the original build's tools/sophie-voice (speak.js/on-stop.js) +
// tools/witchcraft-daemon's playVoiceLocally, but collapsed into ONE step that runs inside this
// already-persistent bridge process, instead of three cooperating processes talking through a
// cross-process queue file:
//   - The original split work this way because speak.js was invoked by a short-lived per-reply
//     process (gone once that reply finished) that had no access to the long-running daemon's
//     own live state, and the daemon had no access to the reply text directly - a queue file
//     was the only way to hand data across that boundary.
//   - This bridge (bridge/src/main.js) is ALREADY one single long-running process that both
//     produces the answer text (askQwen) and lives for the whole session - there's no process
//     boundary to cross, so the queue/lock-file/supersede-by-shared-text-file machinery the
//     original needed has no reason to exist here. A plain in-memory "is this still the latest
//     request" counter (requestSeq below) does the same job the original's shared
//     .last-spoken.txt / lock-file dance did, with far less code.
//
// WoW's own PlaySoundFile/
// PlaySound/C_VoiceChat.SpeakText produce NO audio at all on this Forever server - sandboxed
// server-side, proven even against a stock unmodified Blizzard sound. So this does NOT attempt
// in-game playback via Lua at all; it plays directly on the player's PC via PowerShell's
// Media.SoundPlayer, exactly like the original daemon's playVoiceLocally. This also means the wav
// file never needs to live under the WoW AddOns folder - it's written under this build's own
// %APPDATA%\Sophie\voice folder instead.

const fs = require('fs');
const path = require('path');
const os = require('os');
const { spawn } = require('child_process');
const { CONFIG_DIR } = require('./config');
const { getNowPlaying, controlPlayback } = require('./spotify');

const VOICE_DIR = path.join(CONFIG_DIR, 'voice');
const KEEP_RECENT_VOICE_FILES = 5; // old numbered wavs are pure disk clutter once superseded
const MAX_CHUNK_CHARS = 220; // comfortably under Kokoro's real internal per-call limit
const SILENCE_GAP_SECONDS = 0.12;
const DEFAULT_VOICE = 'af_bella';

let requestSeq = 0; // bumped on every speak() call; synthesis checks this is still the newest
// request before writing/playing, so a burst of quick replies doesn't play several stale lines
// in sequence after the player has already moved on to a newer one.
let ttsPromise = null; // the KokoroTTS model is loaded once and reused - loading it fresh per
// reply would add many extra seconds to every single line.

// Two text-cleanup rules before speech synthesis:
// (1) "WoW" (the exact mixed-case initialism the model/system prompt both use constantly - "WoW
// Forever", "is there flying in WoW") gets spelled out letter-by-letter by Kokoro instead of
// pronounced as a word. Expanded to the full name it already stands for. Matched by EXACT case
// via a word boundary so a genuine lowercase "wow!" (an excited interjection, which Kokoro
// already pronounces correctly as a word) is never touched.
// (2) a spell/ability name containing a colon (e.g. "Shadow Word: Death") is audibly read with
// the colon itself, not sounding fluent. Colons are rare in ordinary prose in this companion's
// replies (almost always either this exact spell-name shape or occasionally a "TL;DR:" line) and
// Kokoro has no good way to render one naturally either way - replaced with a comma, which reads
// as a natural pause instead.
function cleanForSpeech(text) {
  return text
    .replace(/\s*\/\s*/g, ' or ')
    .replace(/\bWoW\b/g, 'World of Warcraft')
    .replace(/\s*:\s*/g, ', ')
    .trim();
}

// Sentence-aware chunking with a hard fallback for a run-on sentence with no punctuation - same
// approach as the original speak.js, which found Kokoro silently truncates anything longer than
// its internal limit rather than erroring.
function splitIntoChunks(text) {
  const sentences = text.split(/(?<=[.!?])\s+/);
  const chunks = [];
  let current = '';
  for (const sentence of sentences) {
    if (sentence.length > MAX_CHUNK_CHARS) {
      if (current) { chunks.push(current.trim()); current = ''; }
      let rest = sentence;
      while (rest.length > MAX_CHUNK_CHARS) {
        let cut = rest.lastIndexOf(' ', MAX_CHUNK_CHARS);
        if (cut <= 0) cut = MAX_CHUNK_CHARS;
        chunks.push(rest.slice(0, cut).trim());
        rest = rest.slice(cut).trim();
      }
      current = rest;
      continue;
    }
    const candidate = current ? `${current} ${sentence}` : sentence;
    if (candidate.length > MAX_CHUNK_CHARS) {
      if (current) chunks.push(current.trim());
      current = sentence;
    } else {
      current = candidate;
    }
  }
  if (current) chunks.push(current.trim());
  return chunks.filter(Boolean);
}

function writeWav(float32Audio, sampleRate, filePath, gain = 1) {
  const numSamples = float32Audio.length;
  const dataSize = numSamples * 2; // 16-bit mono
  const buffer = Buffer.alloc(44 + dataSize);
  buffer.write('RIFF', 0);
  buffer.writeUInt32LE(36 + dataSize, 4);
  buffer.write('WAVE', 8);
  buffer.write('fmt ', 12);
  buffer.writeUInt32LE(16, 16);
  buffer.writeUInt16LE(1, 20); // PCM
  buffer.writeUInt16LE(1, 22); // mono
  buffer.writeUInt32LE(sampleRate, 24);
  buffer.writeUInt32LE(sampleRate * 2, 28); // byte rate
  buffer.writeUInt16LE(2, 32); // block align
  buffer.writeUInt16LE(16, 34); // bits per sample
  buffer.write('data', 36);
  buffer.writeUInt32LE(dataSize, 40);
  for (let i = 0; i < numSamples; i++) {
    const clamped = Math.max(-1, Math.min(1, float32Audio[i] * gain));
    buffer.writeInt16LE(Math.round(clamped * (clamped < 0 ? 0x8000 : 0x7fff)), 44 + i * 2);
  }
  fs.writeFileSync(filePath, buffer);
}

function pruneOldVoiceFiles(justWrittenPath) {
  let entries;
  try { entries = fs.readdirSync(VOICE_DIR); } catch { return; }
  const candidates = entries
    .filter((name) => /^voice-\d+\.wav$/.test(name) && path.join(VOICE_DIR, name) !== justWrittenPath)
    .map((name) => {
      const full = path.join(VOICE_DIR, name);
      let mtimeMs = 0;
      try { mtimeMs = fs.statSync(full).mtimeMs; } catch { /* already gone - ignore */ }
      return { full, mtimeMs };
    })
    .sort((a, b) => b.mtimeMs - a.mtimeMs);
  for (const { full } of candidates.slice(KEEP_RECENT_VOICE_FILES - 1)) {
    try { fs.unlinkSync(full); } catch { /* best-effort cleanup only */ }
  }
}

// Finds the most recently written Sophie.lua SavedVariables file - mirrors the original
// build's findSophieSavedVariables, renamed for this addon's own name. There can be more than one
// account folder on the same PC, same reasoning used elsewhere in this project.
function findSavedVariables(addonsDir) {
  if (!addonsDir) return null;
  const clientRoot = path.resolve(addonsDir, '..', '..');
  const accountsDir = path.join(clientRoot, 'WTF', 'Account');
  if (!fs.existsSync(accountsDir)) return null;
  let newest = null;
  for (const accountName of fs.readdirSync(accountsDir)) {
    const candidate = path.join(accountsDir, accountName, 'SavedVariables', 'Sophie.lua');
    if (!fs.existsSync(candidate)) continue;
    const mtime = fs.statSync(candidate).mtimeMs;
    if (!newest || mtime > newest.mtime) newest = { path: candidate, mtime };
  }
  return newest ? newest.path : null;
}

// Plain regex scan, not a real Lua parser - SophieDB only ever stores these as simple
// top-level ["key"] = true/false/number literals.
function readBoolSetting(text, key) {
  const match = text.match(new RegExp(`\\["${key}"\\]\\s*=\\s*(true|false)`));
  return match ? match[1] === 'true' : false;
}

function readVolumeGain(text) {
  const match = text.match(/\["aiVoiceVolume"\]\s*=\s*(-?[\d.]+)/);
  const percent = match ? parseFloat(match[1]) : 70;
  if (!Number.isFinite(percent)) return 0.7;
  return Math.max(0, Math.min(1.5, percent / 100));
}

// "she talks over herself" - two replies' voice lines playing
// at once. `requestSeq` (above) only stops a STALE reply's voice from ever STARTING once a newer
// one has already superseded it - it does nothing to stop an OLDER reply's voice that already
// started playing by the time a NEWER one is ready. Each call used to spawn its own independent,
// untracked PowerShell `PlaySync()` process, so if reply A's audio was still playing when reply
// B's synthesis finished, both processes played audio simultaneously. Fixed by tracking the one
// currently-playing process at module scope and killing it (if still alive) right before
// starting a new one - at most one line plays at a time, always the newest.
let currentPlaybackProcess = null;

// Fire-and-forget: plays a wav directly on the PC via PowerShell's Media.SoundPlayer, bypassing
// WoW's sound engine entirely (confirmed dead on this server - see this file's header). Safe to
// run detached/unref'd here specifically because this function lives inside the bridge's own
// long-running process, not a short-lived script - nothing reaps this child early the way the
// original speak.js's own attempt at this got killed by its caller's process-tree cleanup.
// `onDone`, optional (for Spotify ducking, see duckSpotifyIfEnabled below): fires
// once THIS child's playback actually ends (real exit, or error) - but only if this child is
// still the current one at that moment. If a newer playLocally() call supersedes this one first
// (kills it, becomes the new currentPlaybackProcess), this child's `onDone` deliberately never
// fires - a superseded reply in a quick burst must never trigger an early resume while a NEWER
// reply's audio is still playing; only the burst's LAST reply's own onDone ever actually runs.
function playLocally(filePath, onDone) {
  if (currentPlaybackProcess && currentPlaybackProcess.exitCode === null && !currentPlaybackProcess.killed) {
    try { currentPlaybackProcess.kill(); } catch { /* best-effort - it may already be exiting on its own */ }
  }
  const escaped = filePath.replace(/'/g, "''");
  const psCommand = `(New-Object Media.SoundPlayer '${escaped}').PlaySync()`;
  try {
    const child = spawn('powershell.exe', ['-NoProfile', '-Command', psCommand], { stdio: 'ignore', windowsHide: true });
    currentPlaybackProcess = child;
    const finish = () => {
      if (currentPlaybackProcess !== child) return; // superseded - see header note above
      currentPlaybackProcess = null;
      if (typeof onDone === 'function') onDone();
    };
    child.on('exit', finish);
    child.on('error', finish); // missing powershell.exe or similar - still resolve onDone, never hang
    child.unref();
  } catch {
    if (typeof onDone === 'function') onDone(); // spawn itself threw - never leave onDone uncalled
  }
}

// pauses the desktop Spotify
// app while Sophie's voice line plays, resumes it after. Built on `spotify.js`'s existing window-
// title/media-key approach (the real Spotify Web API was tried and removed the same day - see
// `main.js`'s header note - so there is no verified play/pause STATE to check here, only the
// blind media-key toggle `controlPlayback` already uses elsewhere). `getNowPlaying()` doubles as
// an honest-enough "is it actually playing" check though (it returns null unless Spotify reports a
// real "Artist - Track" title, i.e. actively playing, never paused/idle) - so this only sends a
// pause if music is confirmed genuinely playing first, rather than blindly toggling regardless.
// KNOWN LIMITATION (told to the user up front): if Spotify was ALREADY paused independently right
// as this starts, there's no way to tell that apart from "we paused it" - the resume afterward
// would incorrectly start it playing. Acceptable for the common case (music playing, duck, resume)
// this feature is actually for; not pretending otherwise.
let duckPauseActive = false; // true only while THIS feature is responsible for an outstanding
// pause - guards against a burst of quick replies re-pausing/early-resuming into each other (see
// playLocally's onDone note above for how the "only the last reply in a burst resumes" part works).

// `getNowPlayingFn`/`controlPlaybackFn`, optional (same injectable-dependency convention used
// throughout this project): let a test exercise the real duck/resume branching logic without ever
// shelling out to a real PowerShell/Spotify process.
async function duckSpotifyIfEnabled(enabled, getNowPlayingFn = getNowPlaying, controlPlaybackFn = controlPlayback) {
  if (!enabled || duckPauseActive) return;
  try {
    const nowPlaying = await getNowPlayingFn();
    if (!nowPlaying) return; // nothing really playing - nothing to duck, never send a key blind
    duckPauseActive = true;
    await controlPlaybackFn('playpause');
  } catch (err) {
    console.error(`[sophie-bridge] Spotify duck (pause) failed: ${err.message}`);
  }
}

async function resumeSpotifyIfDucked(controlPlaybackFn = controlPlayback) {
  if (!duckPauseActive) return;
  duckPauseActive = false; // clear first - never leave this stuck true if the resume call itself fails
  try {
    await controlPlaybackFn('playpause');
  } catch (err) {
    console.error(`[sophie-bridge] Spotify duck (resume) failed: ${err.message}`);
  }
}

// Exported for direct testing only (voiceSpotifyDucking.test.js) - resets the module-scope flag a
// previous test may have left true, so tests don't leak state into each other.
function _resetDuckStateForTests() { duckPauseActive = false; }

// Extracted so the gating logic itself (independent checkboxes, isAutomatic interaction) is
// directly unit-testable without needing a real TTS/synthesis pipeline - see
// voiceSpotifyDucking.test.js's "shouldDuckForReply" tests.
function shouldDuckForReply(savedVariablesText, isAutomatic) {
  const duckOnlyForQuestions = readBoolSetting(savedVariablesText, 'duckSpotifyOnlyForQuestions');
  return readBoolSetting(savedVariablesText, 'duckSpotifyOnVoice')
    && !(duckOnlyForQuestions && isAutomatic);
}

// Closes the "audio keeps playing after WoW logout" gap. Called by wowProcessWatch.js's onExit
// callback once it detects the WoW process itself has exited - stops whatever's currently
// playing immediately, and invalidates any in-flight speak() call still synthesizing or waiting
// on readyAtMs (same requestSeq staleness check those already use, see speak() below) so it
// won't start playing into an empty desktop a few seconds later either.
function stopPlayback() {
  requestSeq++;
  if (currentPlaybackProcess && currentPlaybackProcess.exitCode === null && !currentPlaybackProcess.killed) {
    try { currentPlaybackProcess.kill(); } catch { /* best-effort - it may already be exiting on its own */ }
  }
  // Closes the same gap this function already closes for audio-after-logout: if WoW exits while
  // this feature is mid-duck, Spotify would otherwise stay paused forever with nothing left to
  // resume it. Fire-and-forget (this function is sync, called from a process-exit watcher).
  resumeSpotifyIfDucked().catch(() => {});
}

// Kokoro/StyleTTS2 can synthesize a chunk as genuine audio-shaped output (correct length, correct
// sample rate) that is ENTIRELY ZERO AMPLITUDE - true silence, not an error, nothing throws,
// nothing logs. This is deterministic for a given (text, speed) pair, not a race or randomness:
// certain speed values can combine with certain text to land on a bad case, while a nearby speed
// value for the exact same text produces real audio. Best working theory: `speed` scales the
// model's predicted per-token frame count, and for certain resulting frame counts some downstream
// lookup (most likely a style-vector bucket) lands on untrained/zeroed weights - a numeric edge
// case in the model itself, not a timing bug. Fix: a tiny speed nudge (+-0.01 to 0.03) reliably
// escapes the bad bucket - a nudge of only 0.001 was observed NOT enough (still silent), so the
// retry ladder below starts at a nudge clearly past that non-working size. Without a check that
// synthesized audio isn't silent before playing it, a reply hitting this case would play as
// genuine dead air in-game with nothing in bridge.log to explain why.
const SILENCE_AMPLITUDE_THRESHOLD = 0.01; // real speech samples observed well above this (0.5-0.9
// peak); every reproduced silent case measured exactly 0 - a generous margin, not a tight cutoff.
const SPEED_RETRY_NUDGES = [0.03, -0.03, 0.06]; // applied to the caller's own requested speed, in
// order, only if the previous attempt (the original speed, then each nudge in turn) came back
// silent; stops and uses the last attempt's result either way after this many retries rather than
// looping forever on a case no nudge happens to fix.

// Kokoro's npm wrapper exposes only `voice` and `speed` - no real pitch/prosody/
// emotion control (confirmed by reading its actual .d.ts). `speed` is the only free lever left, so
// this maps each of the 12 moods the LLM already tags every reply with (see main.js's
// extractMoodTag) onto an offset from the neutral 1.0 default - a crude but zero-cost proxy for
// "sound a bit more like how this line is supposed to feel."
// An offset of <=0.10 is too subtle to actually perceive by ear - a 2% slowdown on "confused"
// reads as no different from normal. Widened to <=0.20 (0.80-1.20 range) to be clearly audible.
// Still within territory this model has already been exercised at: `speed: 1.15` is confirmed to
// produce real, undistorted audio for real reply-length text, and benchmarking ran plenty of
// speeds in this neighborhood with no quality complaints - not a blind guess at a safe ceiling.
const MOOD_SPEED_OFFSETS = {
  shocked: 0.20,
  angry: 0.16,
  laughing: 0.12,
  happy: 0.08,
  smug: 0.04,
  questioning: 0.04,
  skeptical: -0.04,
  confused: -0.04,
  pouty: -0.08,
  unimpressed: -0.06,
  bored: -0.12,
  sleepy: -0.20,
};

function moodToSpeed(mood) {
  if (typeof mood !== 'string') return 1.0;
  const offset = MOOD_SPEED_OFFSETS[mood.toLowerCase()];
  return typeof offset === 'number' ? 1.0 + offset : 1.0;
}

function isEffectivelySilent(float32Audio) {
  for (let i = 0; i < float32Audio.length; i++) {
    if (Math.abs(float32Audio[i]) > SILENCE_AMPLITUDE_THRESHOLD) return false;
  }
  return true;
}

async function generateChunkWithSilenceRetry(tts, chunk, voice, speed) {
  let result = await tts.generate(chunk, { voice, speed });
  if (!isEffectivelySilent(result.audio)) return result;
  for (const nudge of SPEED_RETRY_NUDGES) {
    console.log(`[sophie-bridge] voice: chunk synthesized as pure silence at speed=${speed} - retrying at speed=${speed + nudge} (see this file's silence-retry note above)`);
    result = await tts.generate(chunk, { voice, speed: speed + nudge });
    if (!isEffectivelySilent(result.audio)) return result;
  }
  console.log('[sophie-bridge] voice: chunk still silent after every speed retry - playing it anyway rather than dropping the reply');
  return result;
}

async function synthesizeFull(tts, text, voice, speed = 1.0) {
  const chunks = splitIntoChunks(text);
  const parts = [];
  let sampleRate = 24000;
  for (const chunk of chunks) {
    const result = await generateChunkWithSilenceRetry(tts, chunk, voice, speed);
    sampleRate = result.sampling_rate;
    parts.push(result.audio);
    parts.push(new Float32Array(Math.round(sampleRate * SILENCE_GAP_SECONDS)));
  }
  const totalLength = parts.reduce((sum, p) => sum + p.length, 0);
  const combined = new Float32Array(totalLength);
  let offset = 0;
  for (const p of parts) { combined.set(p, offset); offset += p.length; }
  return { audio: combined, sampling_rate: sampleRate };
}

// ttsPromise used to be set unconditionally on the FIRST call,
// success or failure - once it held a REJECTED promise (e.g. `kokoro-js` was genuinely missing
// from node_modules that day), `if (!ttsPromise)` never ran again for the rest of this process's
// life, since a rejected promise is still a truthy value. Every later reply's voice silently kept
// failing with the SAME stale error, with no way to recover short of restarting the whole bridge
// - confirmed live (fixing the actual missing-package problem on disk did nothing until the
// bridge was restarted). Fixed: a failed attempt clears ttsPromise back to null so the NEXT
// speak() call gets a fresh retry, instead of being poisoned for the process's whole lifetime.
// Uses the `q4f16` quantization rather than `q8`: a direct, isolated benchmark (no WoW/Ollama
// contention, model fully cached, repeated runs) measured q8 at ~7-12s vs q4-family at ~2-4s for
// real reply-length text on this machine's CPU, a consistent ~3x speedup - the voice/bubble sync
// gap was synthesis itself simply being too slow, not a timing-logic bug, and at q8 speed
// synthesis consistently missed the 10s readyAtMs window. Plain int4 (`q4`) is known to risk
// mispronouncing uncommon words/proper nouns more than q8 - exactly WoW's own NPC/zone/item
// names - but the mixed-precision `q4f16` variant, which generally degrades more gracefully than
// pure int4, benchmarked identically fast to plain `q4` (~2.2s vs ~2.3s for the same
// WoW-proper-noun-heavy sentence) - no speed cost for the better-behaved variant. Still a more
// aggressive quantization than q8, which can cost some voice naturalness/quality - listen
// (especially to in-game proper nouns) and revert to 'q8' here if it's noticeably worse.
async function loadTts() {
  if (!ttsPromise) {
    ttsPromise = (async () => {
      const { KokoroTTS } = await import('kokoro-js');
      return KokoroTTS.from_pretrained('onnx-community/Kokoro-82M-v1.0-ONNX', { dtype: 'q4f16', device: 'cpu' });
    })().catch((err) => {
      ttsPromise = null;
      throw err;
    });
  }
  return ttsPromise;
}

// Entry point, called fire-and-forget from main.js right after a reply's text is computed - never
// awaited there, so a 10-40s synthesis never delays the text reply reaching the game. Reads the
// opt-in toggle straight off the live SavedVariables file every single call (cheap - it's one
// regex over a file the game already writes) rather than caching it, so turning the checkbox off
// mid-session takes effect on the very next reply, not just after a reload.
// `readyAtMs`, optional: an absolute Date.now()-style timestamp speak() will not play audio
// before, even if synthesis finishes earlier - lets a caller sync voice playback to roughly when
// the text bubble will actually appear (see main.js's call site). Synthesis itself is NEVER
// delayed by this, only the final playLocally() call, so a slow synthesis never waits twice.
// `mood`, optional: one of the 12 real mood names (see main.js's extractMoodTag), used only to
// pick a small `speed` offset via moodToSpeed above - never changes anything else about
// synthesis.
// `isAutomatic`, optional: true for an unprompted ambient reply (CompanionChat remarks, proactive
// nudges, etc), false/omitted for a question the player actually asked - see main.js's own
// `parseCharacterTag`, which already makes this exact distinction. An unprompted ambient reply
// can be disruptive to Spotify ducking in a way a real question isn't ("stops with random
// comments"), so this is only read when `duckSpotifyOnlyForQuestions` is also on (see below) -
// otherwise behaves identically to before.
async function speak(text, config, readyAtMs, mood, isAutomatic) {
  if (typeof text !== 'string' || !text.trim()) return;
  const savedVariablesPath = findSavedVariables(config.addonsDir);
  const savedVariablesText = savedVariablesPath ? fs.readFileSync(savedVariablesPath, 'utf8') : '';
  if (!readBoolSetting(savedVariablesText, 'aiVoiceEnabled')) return; // off by default - the cheap
  // no-op path every ordinary reply takes until the player opts in via the Options checkbox.

  const mySeq = ++requestSeq;
  const gain = readVolumeGain(savedVariablesText);
  const cleaned = cleanForSpeech(text);
  if (!cleaned) return;

  // Timing instrumentation for diagnosing voice/bubble sync. Anchoring questionReceivedAt to the
  // first pixel frame helps but isn't sufficient on its own; the bridge has NO signal for when
  // the bubble actually becomes visible, so this logs every stage this process CAN observe -
  // entry, whether the TTS model needed a cold load, synthesis duration, and how far synthesis
  // finished from its `readyAtMs` target - so a session can tell failure mode (a) "synthesis
  // missed its deadline" apart from failure mode (b) "the addon's real display time differs from
  // the assumed delay."
  const entryAt = Date.now();
  const wasAlreadyWarm = ttsPromise !== null;

  try {
    const tts = await loadTts();
    if (mySeq !== requestSeq) return; // a newer reply has already arrived - this one is stale,
    // skip the expensive synthesis entirely so a burst of quick replies catches up instead of
    // playing a backlog of now-irrelevant lines in order.
    const ttsReadyAt = Date.now();
    const speed = moodToSpeed(mood);
    const { audio, sampling_rate } = await synthesizeFull(tts, cleaned, DEFAULT_VOICE, speed);
    const synthEndAt = Date.now();
    if (mySeq !== requestSeq) return; // re-check - synthesis itself can take many seconds

    fs.mkdirSync(VOICE_DIR, { recursive: true });
    const fileName = `voice-${Date.now()}.wav`;
    const targetPath = path.join(VOICE_DIR, fileName);
    const tempPath = path.join(VOICE_DIR, `.${fileName}.tmp`);
    writeWav(audio, sampling_rate, tempPath, gain);
    fs.renameSync(tempPath, targetPath); // same-volume rename is atomic
    pruneOldVoiceFiles(targetPath);

    // synthesis
    // routinely finishes BEFORE SlotWatcher.lua's own fixed delivery delay elapses (text delivery
    // is deliberately held back ~10s - see SlotWatcher.lua's header note for why), so voice was
    // consistently starting a couple seconds before the bubble appeared. Holding playback (not
    // synthesis) until the same target moment fixes the sync without wasting the time synthesis
    // already spent.
    let waitedMs = 0;
    if (readyAtMs) {
      const waitMs = readyAtMs - Date.now();
      if (waitMs > 0) {
        waitedMs = waitMs;
        await new Promise((resolve) => setTimeout(resolve, waitMs));
      }
      if (mySeq !== requestSeq) return; // re-check once more - a newer reply may have arrived during the wait
    }

    const playbackStartAt = Date.now();
    // One consolidated line (not scattered per-stage logs) so a single grep finds everything
    // needed to diagnose one reply's timing. `msEarlyAtSynthEnd`: positive means synthesis beat
    // its readyAtMs target by that much (failure mode (a) ruled out for THIS reply - the gap, if
    // any, is downstream of this process); negative means synthesis missed the deadline by that
    // much and playback started immediately, late (failure mode (a) confirmed for THIS reply).
    const msEarlyAtSynthEnd = readyAtMs ? readyAtMs - synthEndAt : null;
    console.log(
      `[sophie-bridge] voice timing: entryAt=${entryAt} ttsWasWarm=${wasAlreadyWarm} ` +
      `ttsLoadMs=${ttsReadyAt - entryAt} synthMs=${synthEndAt - ttsReadyAt} ` +
      `msEarlyAtSynthEnd=${msEarlyAtSynthEnd} waitedMs=${waitedMs} ` +
      `playbackStartAt=${playbackStartAt} totalEntryToPlaybackMs=${playbackStartAt - entryAt} ` +
      `mood=${mood || 'none'} speed=${speed}`
    );

    await duckSpotifyIfEnabled(shouldDuckForReply(savedVariablesText, isAutomatic));
    playLocally(targetPath, () => { resumeSpotifyIfDucked().catch(() => {}); });
  } catch (err) {
    // Never let a voice failure look like Sophie herself failed to answer - this is a
    // supplementary nice-to-have on top of the real text reply, which has already been delivered
    // by the time this runs.
    console.error(`[sophie-bridge] AI Voice failed: ${err.message}`);
  }
}

module.exports = {
  speak, stopPlayback, cleanForSpeech, VOICE_DIR,
  isEffectivelySilent, generateChunkWithSilenceRetry, // exported for direct behavioral testing
  // (see voiceSilenceRetry.test.js) without needing the real Kokoro model
  moodToSpeed, MOOD_SPEED_OFFSETS, // exported for direct testing (see moodVoiceSpeed.test.js)
  duckSpotifyIfEnabled, resumeSpotifyIfDucked, _resetDuckStateForTests, shouldDuckForReply, //
  // exported for direct testing (see voiceSpotifyDucking.test.js) without a real PowerShell/
  // Spotify process
};
