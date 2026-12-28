'use strict';
// Sophie (Qwen build) - bridge entry point. Runs invisibly (tray icon only, no console window
// once packaged - see installer/README.md) and wires together:
//   screen capture -> pixel decode -> message assembly -> local Qwen call -> slot-pool reply
// Original code. No Witchcraft/Geraldlol dependency anywhere in this pipeline.

const { loadConfig, saveConfig } = require('./config');
const { acquireLock } = require('./instanceLock');
const { capturePixelGrid } = require('./capture');
const { createPersistentCapture } = require('./persistentCapture');
const { decodeFrame, createAssembler } = require('./codec');
const { SLOT_COUNT, GROUP_SIZE, ensureSlotsExist, writeReply, clearSlot } = require('./slotPool');
const { askQwen, MOODS } = require('./llm/qwenClient');
const { groundQuestion } = require('./wowtbc/ground');
const { speak, stopPlayback } = require('./voice');
const { createProcessWatch } = require('./wowProcessWatch');
const {
  historyAsMessages, appendTurn, setHistoryEnabled, clearHistory, formatHistoryForDisplay, exportHistory,
} = require('./history');
const { getNowPlaying, controlPlayback, launchTrackUri } = require('./spotify');
const { refreshAccessToken } = require('./spotifyAuth');
const { searchTrack, playTrackUri } = require('./spotifyWebApi');
const fs = require('fs');

// the addon now prefixes every outbound question with this tag (Core.lua's
// SendMessage) so the bridge knows WHICH character is asking, without ever re-sending that
// character's conversation history over the slow pixel channel - only this short tag crosses it,
// the real history lives bridge-side (history.js) keyed by the same value. Stripped before the
// question ever reaches groundQuestion/askQwen or gets spoken/displayed - the model and the
// player never see the tag itself.
const CHARACTER_TAG_RE = /^\[\[sophiechar:([^\]]*)\]\]/;
// an automatic/ambient feature's own engineered prompt
// (DeathFlavorReaction.lua's "your reaction MUST name the actual attack...", zone overviews,
// quest-lore commentary, etc.) used to be recorded into conversation history identically to a
// real player-typed question - confirmed live via a genuinely confusing /sophiehistory show
// result. Core.lua's SendMessage now tags every AUTOMATIC ask (never a manual one) with this,
// checked AFTER the character tag is stripped (see parseCharacterTag below).
const AUTOMATIC_TAG_RE = /^\[\[sophieauto:1\]\]/;
// A controlled experiment, not a permanent feature - qwen3:8b runs with `think: false` by default
// for every question (see qwenClient.js's own header: a latency decision), but this model has
// repeatedly fabricated a confident-sounding but false specific fact despite an explicit "only
// state this if you are CERTAIN" instruction in the same prompt (CompanionReactions.lua's
// creature-sighting flavor line) - the working theory is that WITHOUT chain-of-thought reasoning,
// the model has no real mechanism to introspect on its own certainty before answering, so an
// honesty instruction alone can't reliably work. This marker lets ONE specific, low-frequency,
// non-latency-critical prompt opt into `think: true` to test that theory, without touching the
// global default or any other question's behavior. Stripped here, before the question ever
// reaches grounding/the model - the model never sees the marker itself.
const REQUEST_THINKING_RE = /\s*\[\[sophiethink:1\]\]\s*$/;
function parseCharacterTag(message) {
  const match = typeof message === 'string' && message.match(CHARACTER_TAG_RE);
  if (!match) return { characterKey: null, question: message, isAutomatic: false };
  const rest = message.slice(match[0].length);
  const autoMatch = rest.match(AUTOMATIC_TAG_RE);
  if (autoMatch) {
    return { characterKey: match[1] || null, question: rest.slice(autoMatch[0].length), isAutomatic: true };
  }
  return { characterKey: match[1] || null, question: rest, isAutomatic: false };
}

// player-facing conversation-history controls (HistoryControl.lua), long
// flagged by Codex's review as missing - there was no in-game way to inspect, clear, export or
// turn off the per-character history this bridge keeps. The addon sends one of these exact,
// unmistakable control strings (never typed by a real player by accident) instead of a free-text
// question; handled HERE, before grounding/the LLM call, so it's instant, free, and never shows up
// as a real exchange in the history it's controlling.
const HISTORY_CONTROL_RE = /^\[\[sophiehistory:(show|clear|export|off|on)\]\]$/;

function handleHistoryControl(question, characterKey, historyDir) {
  const match = typeof question === 'string' && question.match(HISTORY_CONTROL_RE);
  if (!match || !characterKey) return null;
  const command = match[1];
  if (command === 'show') return formatHistoryForDisplay(characterKey, historyDir);
  if (command === 'clear') {
    clearHistory(characterKey, historyDir);
    return "Done - I've cleared our stored conversation history for this character.";
  }
  if (command === 'export') {
    const filePath = exportHistory(characterKey, historyDir);
    return `Exported our conversation history to: ${filePath}`;
  }
  if (command === 'off') {
    setHistoryEnabled(characterKey, false, historyDir);
    return "Conversation history is now OFF for this character - I won't remember or store anything said from here, until you turn it back on.";
  }
  if (command === 'on') {
    setHistoryEnabled(characterKey, true, historyDir);
    return 'Conversation history is back ON for this character.';
  }
  return null;
}

// a fun, low-stakes flavor feature - "what's playing," skip/
// pause/previous for the desktop Spotify app, read/controlled from the BRIDGE (an OS-level
// process - see spotify.js's own header for why this has to live here, not in Lua at all). Same
// exact-control-string convention as handleHistoryControl above: SpotifyControl.lua sends one of
// these through the normal ask pipeline, intercepted here BEFORE grounding/the LLM, so it's never
// itself treated as a real conversational exchange (not grounded, not recorded into history, no
// AI Voice - same posture as a history control answer, see historyControlAnswer's own use below).
const SPOTIFY_CONTROL_RE = /^\[\[sophiespotify:(nowplaying|playpause|next|previous)\]\]$/;
// Connection-system share: SpotifyControl.lua's `/sophiespotify share <name>`
// sends this instead of a plain control word. The name is whatever CHAT_MSG_ADDON reports for
// a real character (can contain spaces for a two-word name, and a "-Realm" suffix) - matched
// permissively (anything up to the closing `]]`) rather than whitelisting characters, since this
// bridge never acts on the name itself beyond embedding it back into the reply marker below for
// the ADDON side to deliver; Connections.lua (Lua-side) is what actually validates it's a real,
// already-accepted connection before sending anything.
const SPOTIFY_SHARE_RE = /^\[\[sophiespotify:share:(.+)\]\]$/;
// A share's receiving side can ask the bridge to actually try to PLAY the shared track, not just
// show the toast - Connections.lua sends this right after delivering a SPOTIFY message (see its
// own handleIncoming). `text` is the exact same `Right now: "<track>" by <artist>.` string the
// SHARE side built above.
const SPOTIFY_PLAY_SHARED_RE = /^\[\[sophiespotify:playshared:(.+)\]\]$/;
const SPOTIFY_SHARE_TEXT_RE = /^Right now: "(.+)"(?: by (.+))?\.$/;

// A real Spotify Web API (OAuth, search, remote play) is viable here specifically because
// Spotify's per-app user cap (5 authorized users in Development Mode, and Extended Quota Mode -
// the only way past that - requires a registered business with 250k+ monthly active users) applies
// PER APP, not globally: each player registers their OWN free Spotify Developer app and only ever
// authenticates THEMSELVES against it, so it only ever has one user, trivially under any per-app
// cap. `spotifyAuth.js` (OAuth token exchange/refresh) and `spotifyWebApi.js` (search + remote
// play) hold this; `config.js`'s `spotify` section holds each player's own clientId/clientSecret/
// refreshToken, set up once via `installer/spotifyLogin.js`, never committed to the repo. The
// original window-title/media-key approach in spotify.js is untouched and still the only thing
// used for "what's playing"/play-pause/next/previous - this only adds remote-play-a-shared-track,
// with spotify.js's own launchTrackUri (opens `spotify:track:<id>` locally, no login needed) as
// the fallback when the Web API's direct play call fails (no Premium, no active device, or the
// player hasn't run the one-time login at all yet).
//
// `spotifyOpts` forwards injectable test doubles through to spotify.js (execFileFn)/spotifyAuth.js
// and spotifyWebApi.js (httpsRequestFn)/config.js (loadConfigFn) - lets a test exercise every real
// branch below without ever shelling out to `powershell.exe` or making a real HTTPS call.
async function handlePlaySharedTrack(shareText, spotifyOpts = {}) {
  const loadConfigFn = spotifyOpts.loadConfigFn || loadConfig;
  const config = loadConfigFn();
  const creds = (config && config.spotify) || {};
  if (!creds.clientId || !creds.clientSecret || !creds.refreshToken) {
    return "I can't play shared songs automatically yet - Spotify login hasn't been set up on this computer (run the one-time Spotify login step first).";
  }

  const parsed = typeof shareText === 'string' && shareText.match(SPOTIFY_SHARE_TEXT_RE);
  if (!parsed) return "Couldn't tell what song that was from the message, so I can't try to play it.";
  const [, track, artist] = parsed;
  const query = artist ? `${track} ${artist}` : track;

  const refreshed = await refreshAccessToken({
    refreshToken: creds.refreshToken,
    clientId: creds.clientId,
    clientSecret: creds.clientSecret,
    httpsRequestFn: spotifyOpts.httpsRequestFn,
  });
  if (!refreshed.ok) return `Couldn't refresh my Spotify login (${refreshed.error}), so I can't play that right now.`;

  const found = await searchTrack(query, { accessToken: refreshed.accessToken, httpsRequestFn: spotifyOpts.httpsRequestFn });
  if (!found.ok) return `Couldn't find "${track}" on Spotify to play it.`;

  const played = await playTrackUri(found.uri, { accessToken: refreshed.accessToken, httpsRequestFn: spotifyOpts.httpsRequestFn });
  if (played.ok) return `Started playing "${found.trackName}"${found.artistName ? ` by ${found.artistName}` : ''} on Spotify.`;

  const launched = await launchTrackUri(found.trackId, spotifyOpts);
  if (launched) return `Opened "${found.trackName}"${found.artistName ? ` by ${found.artistName}` : ''} in Spotify (${played.error}, so I opened it locally instead).`;

  return `Found "${found.trackName}" on Spotify but couldn't start playback (${played.error}).`;
}

async function handleSpotifyControl(question, spotifyOpts = {}) {
  const playSharedMatch = typeof question === 'string' && question.match(SPOTIFY_PLAY_SHARED_RE);
  if (playSharedMatch) return handlePlaySharedTrack(playSharedMatch[1], spotifyOpts);

  const shareMatch = typeof question === 'string' && question.match(SPOTIFY_SHARE_RE);
  if (shareMatch) {
    const name = shareMatch[1];
    const nowPlaying = await getNowPlaying(spotifyOpts);
    if (!nowPlaying) return "Nothing's playing on Spotify right now, so there's nothing to share.";
    const text = nowPlaying.artist
      ? `Right now: "${nowPlaying.track}" by ${nowPlaying.artist}.`
      : `Right now: "${nowPlaying.track}".`;
    // Only the bridge can read Spotify's state; only the addon (Lua) can actually send a WHISPER
    // addon message. This marker is how the real text crosses that boundary - UI.lua's reply
    // pipeline (ns.ExtractSpotifyShareMarker) strips it and hands the name+text to
    // ns.SendSpotifyShare, which re-checks the connection is real before delivering anything.
    return `[[SOPHIE_SHARE name="${name}"]]${text}`;
  }

  const match = typeof question === 'string' && question.match(SPOTIFY_CONTROL_RE);
  if (!match) return null;
  const command = match[1];

  if (command === 'nowplaying') {
    const nowPlaying = await getNowPlaying(spotifyOpts);
    if (!nowPlaying) return "Nothing's playing on Spotify right now, as far as I can tell.";
    return nowPlaying.artist
      ? `Right now: "${nowPlaying.track}" by ${nowPlaying.artist}.`
      : `Right now: "${nowPlaying.track}".`;
  }

  // These can't actually confirm Spotify itself received the key (Windows routes media keys to
  // whichever app holds the active media session, not necessarily Spotify) - worded to describe
  // only what was sent, not a result the bridge has no way to verify.
  // this used to claim a result ("Skipped to the next
  // track.") the bridge can't verify, directly contradicting this very comment.
  const ok = await controlPlayback(command, spotifyOpts);
  if (!ok) return "Couldn't reach the media controls just now.";
  if (command === 'playpause') return 'Sent play/pause to Windows media controls.';
  if (command === 'next') return 'Sent next-track to Windows media controls.';
  return 'Sent previous-track to Windows media controls.';
}

// UI.lua's own stripMarkdown() only ever ran on the text shown in
// the speech bubble - this bridge's voice text was always the raw model output, so Kokoro read
// "**Spellpower**" aloud as the literal word "asterisk" twice. Ported the same strip here (JS
// equivalent of UI.lua's Lua patterns) so voice and history never carry Markdown either, not just
// the bubble.
function stripMarkdownForSpeech(text) {
  if (typeof text !== 'string') return text;
  return text
    .replace(/\[([^\]\n]+)\]\(\S+?\)/g, '$1')
    .replace(/\*\*([^*\n]+)\*\*/g, '$1')
    .replace(/__([^_\n]+)__/g, '$1')
    .replace(/\*([^*\n]+)\*/g, '$1')
    .replace(/_([^_\n]+)_/g, '$1')
    .replace(/`([^`\n]+)`/g, '$1')
    .replace(/^[-*]\s+/gm, '');
}

// Strips the model's own leading mood tag (CompanionSprite.lua's "[[mood]]" convention) from the
// text voice.js speaks aloud. Kept as its own function (not inlined at the one call site) so the
// bare-word fallback's branching logic is unit-testable without mocking kokoro-js or PowerShell.
//
// Strips emoji from the model's reply. A player asking for a joke once got a punchline ending in
// several emoji - WoW's own chat/bubble font has no glyphs for them at all, so they rendered as
// visible
// "tofu" boxes in the speech bubble (and would read as nothing useful if Kokoro tried to speak
// them either). Stripped unconditionally, as early as possible (right after the LLM call,
// before mood-tag extraction or anything else touches `answer`), so the bubble text, voice text,
// AND history all end up clean from one place - there's no legitimate reason for an emoji to
// reach any of those three. `\p{Extended_Pictographic}` is the real Unicode property for emoji-
// style glyphs (deliberately not the broader `\p{Emoji}`, which also matches plain digits/
// ordinary punctuation that have an emoji PRESENTATION variant - stripping those would mangle
// real text); `‍`/`️` (zero-width joiner, variation selector-16) are cleaned up too so
// a multi-codepoint emoji sequence doesn't leave an orphaned invisible joiner behind.
function stripEmoji(text) {
  if (typeof text !== 'string') return text;
  return text
    .replace(/\p{Extended_Pictographic}/gu, '')
    .replace(/[‍️]/g, '')
    .replace(/[ \t]+([.,!?;:])/g, '$1') // an emoji right before punctuation would otherwise
    // leave a dangling space ("drop !" instead of "drop!")
    .replace(/[ \t]{2,}/g, ' ')
    .replace(/[ \t]+\n/g, '\n')
    .replace(/\n[ \t]*\n+/g, '\n') // a whole line that was ONLY an emoji leaves a blank line
    // behind once the emoji itself is gone - collapse it rather than leaving a gap
    .trim();
}

// qwenClient.js's SYSTEM_PROMPT asks the model to avoid two reflexive tics (opening with "In
// WoW, ..."; redirecting every off-topic reply back to gear/loot/leveling), but wording-only
// instructions aren't reliable against qwen3:8b (think:false, no self-check) - both tics kept
// reappearing even with the instruction present, so they're stripped here in post-processing
// instead of relying on the prompt alone.
function stripReflexiveTics(text) {
  if (typeof text !== 'string') return text;
  let result = text;
  // "In WoW, ..."/"In World of Warcraft, ..." reflexive sentence opener - can appear as the first
  // sentence or any later one, so matched after any sentence boundary (string start or
  // ./!/? + whitespace), not just at index 0. Capitalizes whatever word used to follow it so the
  // remaining sentence still reads naturally.
  result = result.replace(
    /(^|[.!?]\s+)in (?:the game(?: of)? )?(?:wow|world of warcraft)\b[:,]?\s*([a-z])/gi,
    (_match, boundary, firstLetter) => boundary + firstLetter.toUpperCase()
  );
  // Reflexive "let's talk about/get back to gear/loot/leveling/..." redirect tacked onto the end
  // of an off-topic reply - only strips it when it's the LAST sentence, since the instruction was
  // never "never mention gear," only "don't do this as a reflex every single reply."
  result = result.replace(
    /\s*(?:[-–—]\s*)?let'?s (?:talk about|get back to|focus on)[^.!?]*\b(?:gear|loot|leveling|levelling|quests?|dungeons?|xp|experience)\b[^.!?]*[.!?]?\s*$/i,
    ''
  );
  return result.trim();
}

// Prompt-wording attempts at stopping verbatim/near-verbatim repeats (see qwenClient.js's
// SYSTEM_PROMPT) are not reliable on their own - qwen3:8b has a strong attractor toward certain
// joke templates for a given prompt shape, repeating the same setup across multiple asks with
// only the class name swapped. Same shape as voice.js's silence-retry fix: detect the bad case
// mechanically, then retry ONCE with an explicit, concrete callout instead of hoping a general
// instruction works. Class names are stripped before comparing so a reskin (same joke, different
// class) is still caught - that's exactly the loophole the wording alone didn't close.
const WOW_CLASS_WORDS = new Set([
  'warlock', 'hunter', 'rogue', 'priest', 'mage', 'warrior', 'paladin', 'druid', 'shaman',
  'deathknight', 'monk', 'demonhunter', 'evoker',
]);
const STOPWORDS = new Set([
  'the', 'a', 'an', 'to', 'and', 'of', 'in', 'on', 'for', 'is', 'it', 'this', 'that', 'i', 'you',
  'your', 'my', 'me', 'was', 'be', 'at', 'with', 'but', 'or', 'so', 'just',
]);
const NEAR_REPEAT_SIMILARITY_THRESHOLD = 0.5; // Jaccard overlap of content words (0-1) - the real
// ladder-joke reskins measured well above this; two genuinely different informational answers on
// the same WoW topic (e.g. two different Warlock-lore questions) don't typically share this much
// non-stopword vocabulary by chance.
const NEAR_REPEAT_HISTORY_LOOKBACK = 3; // only the most recent few replies - an old reply from
// much earlier in a long conversation coincidentally sharing vocabulary shouldn't block a new one.
const REPEAT_RETRY_MAX_ATTEMPTS = 2; // a single retry can still come back matching the same stale
// template - bounded to 2 extra calls (3 total attempts) rather than 1, still finite either way so
// a genuinely stubborn attractor can never loop forever.

// QuestSummary.lua's objectives-grounded prompt has a very distinctive, fixed shape (see that
// file's askAbout()) - used below to pull out the real quest title + real objectives text so a
// reply can be checked against them, without this touching any other feature's prompts at all.
const QUEST_OBJECTIVES_PROMPT_RE = /I just accepted the quest "([^"]+)"\. My quest log's real objectives for it are: (.+?)\. Using ONLY that text/;
const GROUNDING_RETRY_MAX_ATTEMPTS = 2; // same bounded-retry posture as REPEAT_RETRY_MAX_ATTEMPTS above.

// Connector words allowed INSIDE a multi-word proper-noun-looking run ("Temple of Atal'Hakkar")
// without themselves needing to appear in the grounded text - only the run's actual content words
// are checked in findFabricatedProperNoun below.
const PROPER_NOUN_CONNECTORS = new Set(['of', 'the', 'in', 'from', 'to', 'for', 'a', 'an', 'and', '&']);

// QuestSummary.lua's objectives-grounded prompt already tells the model, in plain language, not to
// invent a turn-in NPC/level/location/faction/item-source - but prompt wording alone isn't
// reliable against this failure mode either (same lesson the near-repeat retry loop above already
// learned for a different failure mode): a quest with sparse real objectives can still come back
// with a specific invented location or NPC name stated as fact. This finds the first run of 2+
// capitalized content words in the answer that isn't actually present anywhere in the quest's real
// grounded text (title + objectives), so the caller can retry with an explicit, specific callout
// naming exactly what was invented. Deliberately narrow: only catches named-entity fabrication (a
// specific location/NPC/zone name stated as fact), not vaguer unverifiable framing like "defeating
// enemies that drop them" - that softer failure mode has no safe generic detector without a much
// higher false-positive risk on legitimate rephrasing.
function findFabricatedProperNoun(answer, groundedText) {
  if (typeof answer !== 'string' || typeof groundedText !== 'string') return null;
  const lowerGrounded = groundedText.toLowerCase();
  const tokenRe = /[A-Za-z][A-Za-z']*/g;
  const matches = [...answer.matchAll(tokenRe)];
  let run = [];
  let prevEnd = 0;
  const flush = () => {
    while (run.length && PROPER_NOUN_CONNECTORS.has(run[0].toLowerCase())) run.shift();
    while (run.length && PROPER_NOUN_CONNECTORS.has(run[run.length - 1].toLowerCase())) run.pop();
    const contentWords = run.filter((w) => !PROPER_NOUN_CONNECTORS.has(w.toLowerCase()));
    const result = contentWords.length >= 2 && contentWords.some((w) => !lowerGrounded.includes(w.toLowerCase()))
      ? run.join(' ')
      : null;
    run = [];
    return result;
  };
  for (const match of matches) {
    const word = match[0];
    const gap = answer.slice(prevEnd, match.index);
    prevEnd = match.index + word.length;
    const isCapitalized = /^[A-Z]/.test(word);
    const isConnector = PROPER_NOUN_CONNECTORS.has(word.toLowerCase());
    if (/[.!?]/.test(gap)) {
      const found = flush();
      if (found) return found;
      if (isCapitalized) run = [word];
      continue;
    }
    if (isCapitalized || (isConnector && run.length > 0)) {
      run.push(word);
    } else {
      const found = flush();
      if (found) return found;
    }
  }
  return flush();
}

function fingerprint(text) {
  if (typeof text !== 'string') return new Set();
  return new Set(
    text.toLowerCase()
      .replace(/[^a-z0-9'\s]/g, ' ')
      .split(/\s+/)
      .filter((word) => word && !STOPWORDS.has(word) && !WOW_CLASS_WORDS.has(word))
  );
}

function jaccardSimilarity(setA, setB) {
  if (setA.size === 0 || setB.size === 0) return 0;
  let intersection = 0;
  for (const word of setA) { if (setB.has(word)) intersection++; }
  const union = setA.size + setB.size - intersection;
  return union === 0 ? 0 : intersection / union;
}

// The Jaccard check above can still miss a reskin where the model varies the PUNCHLINE enough that
// overall bag-of-words overlap drops below the similarity threshold, even though the SETUP phrase
// is still character-for-character identical. Bag-of-words similarity can't see that - it treats
// word ORDER as irrelevant, so a reused setup phrase gets diluted by enough different punchline
// words. This is a second, complementary check: does the new answer share a long (5+ word)
// CONTIGUOUS run with a recent reply, regardless of overall similarity? A reused specific phrase
// is a much stronger repeat signal than word-set overlap, and survives the model inventing a
// fresh punchline around the same stale setup. Deliberately NOT using `fingerprint` here (which
// strips stopwords/class names) - an exact phrase match needs the real word sequence, including
// "a"/"to"/"the", or "bring a ladder to the" wouldn't match itself.
const LONG_PHRASE_OVERLAP_MIN_WORDS = 5;

function rawWords(text) {
  if (typeof text !== 'string') return [];
  return text.toLowerCase().replace(/[^a-z0-9'\s]/g, ' ').split(/\s+/).filter(Boolean);
}

// Returns the actual shared phrase text (so a retry prompt can name and ban it specifically,
// rather than only knowing "yes/no") or null if no run of `minWords` consecutive words is shared.
function findSharedPhrase(wordsA, wordsB, minWords) {
  if (wordsA.length < minWords || wordsB.length < minWords) return null;
  const windowsB = new Set();
  for (let i = 0; i + minWords <= wordsB.length; i++) {
    windowsB.add(wordsB.slice(i, i + minWords).join(' '));
  }
  for (let i = 0; i + minWords <= wordsA.length; i++) {
    const phrase = wordsA.slice(i, i + minWords).join(' ');
    if (windowsB.has(phrase)) return phrase;
  }
  return null;
}

// The long-phrase check above can still miss a repeat where the model varies BOTH the prop and
// the punchline, leaving no long word-run in common with a prior reply at all - only the
// grammatical SKELETON ("did [class] bring [item] to the auction house") survives unchanged.
// No amount of lexical overlap/n-gram matching can keep up with the model inventing new nouns
// forever around a fixed skeleton, so this hard-codes detection of that specific skeleton
// directly, as a known/named stale template, rather than trying to generalize further. This is a
// deliberate point-fix for the one template actually observed looping, not a general "detect any
// joke template" solver - if a different template starts looping later, that needs its own regex
// added here, not a change to this one.
const STALE_JOKE_TEMPLATES = [
  // "did the/a/an <anything> bring <anything> to the auction house" - the constant across every
  // reported reskin of this template, regardless of class, item, or punchline.
  /\bdid\b[^?.!]*\bbring\b[^?.!]*\bto the auction house\b/i,
];

function matchesAnyStaleTemplate(text) {
  if (typeof text !== 'string') return false;
  return STALE_JOKE_TEMPLATES.some((pattern) => pattern.test(text));
}

function isNearRepeatOfHistory(answer, history) {
  const answerWords = fingerprint(answer);
  const answerRawWords = rawWords(answer);
  if (answerWords.size === 0 && answerRawWords.length === 0) return false;
  const assistantTurns = Array.isArray(history) ? history.filter((turn) => turn && turn.role === 'assistant') : [];
  const recent = assistantTurns.slice(-NEAR_REPEAT_HISTORY_LOOKBACK);
  const answerMatchesStaleTemplate = matchesAnyStaleTemplate(answer);
  for (const turn of recent) {
    if (jaccardSimilarity(answerWords, fingerprint(turn.content)) >= NEAR_REPEAT_SIMILARITY_THRESHOLD) {
      return true;
    }
    if (findSharedPhrase(answerRawWords, rawWords(turn.content), LONG_PHRASE_OVERLAP_MIN_WORDS)) {
      return true;
    }
    if (answerMatchesStaleTemplate && matchesAnyStaleTemplate(turn.content)) {
      return true;
    }
  }
  return false;
}

// Used only to make the RETRY prompt more specific (name the actual stale phrase instead of only
// a generic "be different") - a concrete banned phrase is a much harder instruction to route
// around than a vague one, same reasoning as the earlier prompt-wording escalation.
function findRepeatedPhraseInHistory(answer, history) {
  const answerRawWords = rawWords(answer);
  const assistantTurns = Array.isArray(history) ? history.filter((turn) => turn && turn.role === 'assistant') : [];
  const recent = assistantTurns.slice(-NEAR_REPEAT_HISTORY_LOOKBACK);
  for (const turn of recent) {
    const phrase = findSharedPhrase(answerRawWords, rawWords(turn.content), LONG_PHRASE_OVERLAP_MIN_WORDS);
    if (phrase) return phrase;
  }
  // No literal shared phrase (the stale-template detector caught this one instead, by skeleton
  // alone - see STALE_JOKE_TEMPLATES's header note) - still give the retry prompt something
  // concrete to ban rather than nothing.
  if (matchesAnyStaleTemplate(answer) && recent.some((turn) => matchesAnyStaleTemplate(turn.content))) {
    return 'any joke about a class/character bringing an item to the auction house for the bidders';
  }
  return null;
}

function stripMoodTag(answer) {
  const bracketMatch = answer.match(/^\[\[(?:mood:)?([a-z]+)\]\]\s*/i);
  if (bracketMatch) return answer.slice(bracketMatch[0].length);
  // The model sometimes writes an unbalanced single closing bracket instead of "]]" (e.g.
  // "[[bored] You're still asking..."), which the strict match above misses. Bracket-COUNT-
  // tolerant fallback: still requires the reply to open with one or more "[", a bare word, then
  // one or more "]", just doesn't demand exactly two of each like the strict pattern does. This
  // must be gated against MOODS, unlike the strict double-bracket match above (which the model
  // only ever produces for an actual mood attempt, per its own prompt contract): an ambient/side
  // comment that genuinely opens with a single-bracketed word (e.g. a zone name like "[Durotar]
  // is lovely this time of year") would otherwise be misread as a mood tag and have its opening
  // word silently eaten.
  const looseBracketMatch = answer.match(/^\[+(?:mood:)?([a-z]+)\]+\s*/i);
  if (looseBracketMatch && MOODS.includes(looseBracketMatch[1].toLowerCase())) {
    return answer.slice(looseBracketMatch[0].length);
  }
  const bareMoodMatch = answer.match(/^([a-z]+)[ \t]*\n/i);
  if (bareMoodMatch && MOODS.includes(bareMoodMatch[1].toLowerCase())) {
    return answer.slice(bareMoodMatch[0].length);
  }
  return answer;
}

// same tag the sprite already reads (see stripMoodTag's own header note for the
// live history of its two accepted shapes) - this just returns the matched mood INSTEAD OF
// discarding it, so voice.js can nudge its speed per mood (a free prosody proxy - Kokoro's npm
// wrapper has no real pitch/emotion control, see that research thread). Deliberately a separate
// function rather than changing stripMoodTag's own return shape - that function already has full
// regression coverage asserting it returns a bare string; changing it to return an object would
// ripple into every existing caller/test for no benefit here.
function extractMoodTag(answer) {
  const bracketMatch = answer.match(/^\[\[(?:mood:)?([a-z]+)\]\]\s*/i);
  if (bracketMatch) return bracketMatch[1].toLowerCase();
  // Same bracket-count-tolerant, MOODS-gated fallback as stripMoodTag above - keeps this in sync
  // with it so a malformed tag's mood is never spoken while also being stripped from display, or
  // vice versa, and so an ambient comment's real single-bracketed opening word (e.g. a zone name)
  // is never misread as a mood either.
  const looseBracketMatch = answer.match(/^\[+(?:mood:)?([a-z]+)\]+\s*/i);
  if (looseBracketMatch && MOODS.includes(looseBracketMatch[1].toLowerCase())) {
    return looseBracketMatch[1].toLowerCase();
  }
  const bareMoodMatch = answer.match(/^([a-z]+)[ \t]*\n/i);
  if (bareMoodMatch && MOODS.includes(bareMoodMatch[1].toLowerCase())) {
    return bareMoodMatch[1].toLowerCase();
  }
  return null;
}

// `CompanionMacro.lua`'s macro-generation prompt - and 12 other real `[[SOPHIE_X ...]]` action
// markers (waypoints, scripts, trade/LFG ads, MOTD, pet names, keybinds, emotes, trivia results,
// scam-check verdicts) - all go through the completely ordinary `ns.Ask`/LLM pipeline, same as any
// conversational question. `UI.lua`'s own marker extractors already strip these out of what's
// DISPLAYED in the bubble before a feature file ever creates the macro/script/ad/etc., so the
// voice pipeline needs a matching step: without it, a macro's raw body (real slash commands,
// `%t`-style placeholders) would be read aloud verbatim by Kokoro - the LLM reply's CONTENT is
// structured data, not prose, and shouldn't be spoken as such.
// Handles both block markers (`[[SOPHIE_MACRO ...]]...[[/SOPHIE_MACRO]]`) and single-line ones
// (`[[SOPHIE_ACTION name="X"]]`) generically by marker name (via a backreference on the closing
// tag, so one marker's open can never match a different marker's close) rather than hardcoding
// each of the 13 real marker names individually - a new marker type added later needs no change
// here. A reply that's ONLY a marker (SOPHIE_ACTION/SCAMCHECK/TRIVIA, never any surrounding
// prose) correctly ends up as empty text afterward, which `speak()`'s own `!cleaned` check
// already no-ops on - exactly right, since those never have real conversational content to speak.
function stripSophieMarkers(text) {
  return text
    .replace(/\[\[SOPHIE_([A-Z_]+)\b[^\]]*\]\][\s\S]*?\[\[\/SOPHIE_\1\]\]/g, '')
    .replace(/\[\[SOPHIE_[A-Z_]+\b[^\]]*\]\]/g, '')
    .replace(/[ \t]{2,}/g, ' ') // a removed mid-sentence marker leaves a double space behind - collapse it
    .trim();
}

// Reply delivery design (see slotPool.js/SlotWatcher.lua's matching notes for the full story): a
// brand-new addon folder per reply doesn't work, since WoW only discovers new AddOns-folder
// entries during an actual /reload, never automatically mid-session - so every reply must reuse a
// name that already existed at the player's last /reload, addressed from a pre-created pool
// (SLOT_COUNT in slotPool.js). ready.wav/PlaySoundFile is not used as a readiness signal, since it
// only ever checks file existence, never content, in favor of SlotWatcher.lua's own timing
// heuristic.
//
// A single-slot-per-question addressing scheme gives a question's reply exactly ONE scheduled
// delivery attempt, at one guessed delay - if the LLM takes longer than that guess, the reply is
// lost for good. `C_AddOns.LoadAddOn` is destiny-determining (executes whatever a slot holds the
// instant it's called, and a given slot name can never be successfully re-attempted this login),
// so the fix isn't "poll the same slot" - it's reserving a small GROUP of slots per question and
// giving the addon several staggered attempts, each against a DIFFERENT, still-fresh slot in that
// question's own group. This function returns the whole group, not one slot - the addon computes the
// identical group from the same sequence number it already has, same "deterministic function of
// data both sides already share" shape as the original single-slot design, just widened.
function slotGroupForSequence(sequence) {
  const groupCount = SLOT_COUNT / GROUP_SIZE;
  const groupIndex = sequence % groupCount;
  const base = groupIndex * GROUP_SIZE;
  const slots = [];
  for (let i = 1; i <= GROUP_SIZE; i++) {
    slots.push(base + i);
  }
  return slots;
}

// A written reply must eventually be reset back to idle content - not just hygiene this time (see
// slotPool.js's clearSlot note): a stale old reply left sitting in a slot could be re-executed if
// a LATER /reload resets that slot's "already loaded" state and a later question's sequence ever
// maps back to the same slot number. Guards against a rare race the same way the original design
// did: if the SAME slot gets reused again before its previous expiry timer fires, a stale timer
// must not clear out a reply that's since been legitimately overwritten.
const SLOT_EXPIRY_MS = 5 * 60 * 1000;
const slotWriteTokens = new Map();

function scheduleSlotExpiry(addonsDir, slotN, expiryMs = SLOT_EXPIRY_MS) {
  const token = Symbol('slot-write');
  slotWriteTokens.set(slotN, token);
  setTimeout(() => {
    if (slotWriteTokens.get(slotN) === token) {
      clearSlot(addonsDir, slotN);
      slotWriteTokens.delete(slotN);
    }
  }, expiryMs);
}

// On startup, any slot whose Payload.lua isn't the idle placeholder was left non-idle by a
// previous bridge process (e.g. this session's own earlier restarts) - schedule a fresh expiry for
// it so it can't survive indefinitely into a later /reload. Pure safety net, not expected to find
// anything in normal operation (SLOT_EXPIRY_MS is short relative to a restart cadence).
function reconcileOrphanedSlots(config, expiryMs = SLOT_EXPIRY_MS) {
  const idleContent = '-- idle: no reply currently assigned to this slot\n';
  for (let n = 1; n <= SLOT_COUNT; n++) {
    const payloadPath = `${config.addonsDir}/SophieSlot${String(n).padStart(4, '0')}/Payload.lua`;
    let content;
    try {
      content = fs.readFileSync(payloadPath, 'utf8');
    } catch (err) {
      continue;
    }
    if (content !== idleContent) {
      console.log(`[sophie-bridge] slot ${n} was left non-idle by a previous process - scheduling its expiry.`);
      scheduleSlotExpiry(config.addonsDir, n, expiryMs);
    }
  }
}

// this used
// to call the real saveConfig() unconditionally - but a TEST calling handleQuestion with a fake,
// sandboxed config object would still write that fake object straight into the real, live
// %APPDATA%\Sophie\config.json on this machine, clobbering the real addonsDir with a
// temp-folder path from the test, which then got deleted when the test cleaned up. This silently
// broke the live bridge (writing replies into a directory that no longer existed) the next time it
// started up after a test run. Fixed by making the save function injectable, defaulting to the
// real one for actual bridge use; tests now pass a no-op so they can never touch the real file.

// This must stay in sync with SlotWatcher.lua's real first-attempt delay (currently 15s/24s
// across up to 3 staggered attempts) - the text bubble can genuinely appear at any of several
// different times depending on which attempt lands. This was always only a best-effort estimate
// for voice/bubble sync, never an exact guarantee, and stays one: synced to the FIRST
// (earliest-possible) attempt delay in SlotWatcher.lua's NORMAL_ATTEMPT_DELAYS_SECONDS table.
const TEXT_DELIVERY_DELAY_MS = 12 * 1000;

// `historyDir`, trailing/optional like expiryMs/saveConfigFn above: lets a test exercise the real
// non-echo history read/write path against a temp directory instead of ever touching the real
// %APPDATA%\Sophie\history folder - same injection posture this function already uses for
// expiryMs/saveConfigFn, and history.js's own cacheDir-style pattern.
// `questionReceivedAtOverride`, optional trailing param: lets the caller (pollOnce, via the
// assembler's lastMessageFirstFrameSeenAt()) pass in the REAL moment this question's first pixel
// frame arrived, instead of defaulting to "right now" - which would otherwise mean "once the whole
// multi-chunk question finished assembling," systematically later than when the player actually
// sent it. Defaults to Date.now() so every existing direct call to handleQuestion (tests, etc.)
// behaves exactly as before.
async function handleQuestion(config, rawQuestion, questionSequence, expiryMs = SLOT_EXPIRY_MS, saveConfigFn = saveConfig, historyDir = undefined, questionReceivedAtOverride = undefined) {
  const questionReceivedAt = questionReceivedAtOverride || Date.now();
  const { characterKey, question: taggedQuestion, isAutomatic } = parseCharacterTag(rawQuestion);
  // See REQUEST_THINKING_RE's own header above - stripped before the question is logged, grounded,
  // or ever reaches the model itself.
  const requestThinking = REQUEST_THINKING_RE.test(taggedQuestion);
  const question = requestThinking ? taggedQuestion.replace(REQUEST_THINKING_RE, '') : taggedQuestion;
  console.log(`[sophie-bridge] question (character=${characterKey || 'unknown'}): ${question}`);
  let answer;
  let realExchange = false; // only a genuine LLM round-trip gets remembered - never echo-mode test traffic or a failed call's placeholder text
  const historyControlAnswer = handleHistoryControl(question, characterKey, historyDir);
  // Checked only if the history-control check above didn't already match - cheap, since that one
  // never does OS-level work, while Spotify control always does (a real child_process call).
  const spotifyControlAnswer = historyControlAnswer === null ? await handleSpotifyControl(question) : null;
  const controlAnswer = historyControlAnswer !== null ? historyControlAnswer : spotifyControlAnswer;
  if (controlAnswer !== null) {
    answer = controlAnswer;
  } else if (config.llm.mode === 'echo') {
    // Live-wire test mode: no Ollama required. Proves the pixel-capture -> decode -> slot-write
    // path works end-to-end in a real WoW client before the LLM is even in the picture, so a
    // failure can't be misattributed to "the model isn't running" vs. "the transport is broken."
    answer = `Echo test - I heard: "${question}"`;
  } else {
    try {
      // Grounds the question in REAL wowtbc.gg talent/BiS/loot/profession/attunement data when
      // the question explicitly names a class/spec/dungeon/profession - see wowtbc/ground.js's
      // own header for why this is safe (the BRIDGE fetches, not the model) and deliberately
      // conservative about when it fires. Never throws; degrades to the original question.
      // Config-gated (config.wowtbc.enabled, default true) so it can be turned off entirely.
      const groundedQuestion = (config.wowtbc && config.wowtbc.enabled === false)
        ? question
        : await groundQuestion(question);
      // real per-character conversation history (history.js), so the model has
      // actual continuity instead of none - see qwenClient.js's SYSTEM_PROMPT addition for how
      // it's told to treat this. No characterKey (an old addon build, or a message that somehow
      // lost its tag) just means no history is available, same as a brand-new character.
      const history = characterKey ? historyAsMessages(characterKey, historyDir) : [];
      const llmOptions = requestThinking ? { ...config.llm, history, think: true } : { ...config.llm, history };
      answer = await askQwen(groundedQuestion, llmOptions);
      realExchange = true;
      // See isNearRepeatOfHistory's header note above: prompt-wording-only attempts at stopping
      // this aren't reliable (qwen3:8b keeps reskinning the same joke template). A bounded LOOP
      // (up to REPEAT_RETRY_MAX_ATTEMPTS extra calls) is needed rather than a single retry, since
      // even a retry can come back matching the same stale template (the model doesn't always
      // take the callout on the first try). Same posture as voice.js's silence-retry ladder
      // either way: bounded, never infinite, and accepts whatever the LAST attempt produced if
      // every retry still matches.
      for (let attempt = 0; attempt < REPEAT_RETRY_MAX_ATTEMPTS && isNearRepeatOfHistory(answer, history); attempt++) {
        console.log(`[sophie-bridge] answer near-duplicates a recent reply (same structure, class swapped) - retry attempt ${attempt + 1}/${REPEAT_RETRY_MAX_ATTEMPTS} with an explicit callout`);
        try {
          const repeatedPhrase = findRepeatedPhraseInHistory(answer, history);
          const banClause = repeatedPhrase
            ? ` Specifically, do NOT reuse the premise/phrase "${repeatedPhrase}" or anything `
              + 'built around it, with ANY word swapped in - pick a totally unrelated setup.'
            : '';
          const retryQuestion = groundedQuestion
            + ' (Important: you just gave an answer that\'s basically the same thing you already '
            + 'said recently, just with a word or two changed - that does NOT count as different. '
            + 'Give a genuinely different answer this time, a completely different structure/'
            + 'premise, not a reskin.' + banClause + ')';
          answer = await askQwen(retryQuestion, llmOptions);
        } catch (err) {
          // Keep the prior (repetitive but real) answer if this retry attempt itself fails - a
          // near-repeat is a quality annoyance, not a reason to fall back to the generic error
          // text - and stop retrying rather than hammering a server that just failed.
          console.error(`[sophie-bridge] repeat-retry LLM call failed: ${err.message}`);
          break;
        }
      }

      // See findFabricatedProperNoun's own header above: only fires for QuestSummary.lua's
      // distinctive objectives-grounded prompt shape, detected via QUEST_OBJECTIVES_PROMPT_RE - a
      // no-op for every other feature's prompt.
      const groundingMatch = QUEST_OBJECTIVES_PROMPT_RE.exec(question);
      if (groundingMatch) {
        const groundedFactsText = `${groundingMatch[1]} ${groundingMatch[2]}`;
        for (let attempt = 0; attempt < GROUNDING_RETRY_MAX_ATTEMPTS; attempt++) {
          const fabricated = findFabricatedProperNoun(answer, groundedFactsText);
          if (!fabricated) break;
          console.log(`[sophie-bridge] answer invents an ungrounded detail ("${fabricated}") not present in the quest's real objectives - retry attempt ${attempt + 1}/${GROUNDING_RETRY_MAX_ATTEMPTS} with an explicit callout`);
          try {
            const retryQuestion = groundedQuestion
              + ` (Important: your last answer stated "${fabricated}" - that specific detail is NOT `
              + 'anywhere in the real objectives text I gave you, you invented it. Give the summary '
              + 'again using ONLY the exact objectives text above, with that invented detail and any '
              + 'other guessed specifics removed entirely.)';
            answer = await askQwen(retryQuestion, llmOptions);
          } catch (err) {
            console.error(`[sophie-bridge] grounding-retry LLM call failed: ${err.message}`);
            break;
          }
        }
      }
    } catch (err) {
      answer = "I couldn't reach my local model just now - is it running?";
      console.error(`[sophie-bridge] LLM call failed: ${err.message}`);
    }
  }
  answer = stripEmoji(answer);
  answer = stripReflexiveTics(answer);
  console.log(`[sophie-bridge] answer: ${answer}`);

  // CompanionSprite.lua: the system prompt (qwenClient.js) asks the model to prefix its own reply
  // with "[[X]]" - a plain text convention, not a new slot-protocol field, so writeReply's own
  // arguments below are untouched. The TAGGED text (answer, unmodified) still goes to the slot -
  // Core.lua's Sophie_OnReplyChunk strips the tag there and sets the sprite's mood. Voice must NOT
  // speak the tag aloud, so it gets the already-stripped text instead - echo mode and a failed LLM
  // call never produce a tag at all, so this is a no-op then.
  //
  // The prompt asks for the simpler "[[X]]" form (not "[[mood:X]]") since the model reliably drops
  // the "mood:" part anyway; the extraction regex still tolerates either form, as a safety net
  // against the model reverting under a future prompt tweak.
  //
  // The tag is stripped unconditionally rather than only when the captured word is a recognized
  // mood name - a reply tagged with an unlisted synonym (e.g. "[[cheerful]]" instead of "happy")
  // would otherwise leave the raw bracket tag in what voice.js speaks aloud. Since the system
  // prompt always asks for this exact tag as the very first thing in every reply, a leading
  // "[[word]]" match is for all practical purposes always an attempted mood tag, never
  // coincidental unrelated bracketed text.
  //
  // The model doesn't always include the bracket tag at all - many replies arrive with no
  // brackets, just the bare mood word as the first token ("confused  \nSubmarines are..."). When
  // that happens the bracket-only regex doesn't match, so voice.js would otherwise speak the bare
  // mood word aloud as the first word of the reply (and Core.lua's matching Lua-side strip would
  // show it as a visible first line in the bubble). `stripMoodTag` below adds a bare-word fallback
  // for this, gated strictly against the real MOODS list so a genuine reply that happens to start
  // with one of these 12 words as real content is never mistakenly stripped.
  const voiceText = stripMarkdownForSpeech(stripSophieMarkers(stripMoodTag(answer)));
  const voiceMood = extractMoodTag(answer);

  // Records the real exchange (plain question text, mood-tag-stripped answer - never the wire
  // artifacts) for next time, AFTER a genuine round-trip, never speculatively. Best-effort: a
  // history write failing must never break reply delivery, which has already fully happened by
  // the time this runs further down. `!isAutomatic`: an ambient feature's own engineered prompt
  // is not something the player said, and must never show up in THEIR OWN /sophiehistory show as
  // if it were.
  if (realExchange && characterKey && !isAutomatic) {
    try { appendTurn(characterKey, question, voiceText, historyDir); } catch (err) {
      console.error(`[sophie-bridge] history write failed: ${err.message}`);
    }
  }

  // Writes the SAME finished answer into every slot in the group - cheap (a few extra small file
  // writes), and necessary because the bridge has no way to know in advance which of the addon's
  // staggered attempts will be the one that actually lands on real content (see
  // slotGroupForSequence's header above). Each slot gets its own independent expiry timer.
  const slots = slotGroupForSequence(questionSequence);
  console.log(`[sophie-bridge] writing reply to slots ${slots.join(',')} (question sequence ${questionSequence})`);
  for (const slotN of slots) {
    writeReply(config.addonsDir, slotN, answer, questionSequence, 0, 1);
    scheduleSlotExpiry(config.addonsDir, slotN, expiryMs);
  }
  // This deliberately does NOT call saveConfigFn here. `config` is the SAME object loaded once in
  // main() at process startup and reused for the life of the process - nothing in handleQuestion
  // mutates it, so there is no live field to persist from this path. Calling
  // `saveConfigFn(config)` directly would rewrite config.json from that stale startup snapshot on
  // every answered question, silently clobbering any edit made to it on disk while the bridge
  // keeps running (e.g. freshly-entered Spotify credentials). Re-reading fresh and writing it
  // straight back isn't safe either: if config.json is transiently invalid JSON at the exact
  // moment a question gets answered (e.g. mid-hand-edit), loadConfig() logs a warning and returns
  // pure DEFAULTS, which would then overwrite the real file, wiping addonsDir/pixel calibration/
  // llm permanently. The DI parameter stays (tests below still pass a no-op) in case a real
  // mutable field is ever added back here.
  // delays the real text reply above, which has already been written to the slot by now. speak()
  // itself checks the player's own opt-in setting and no-ops immediately if it's off.
  // this used to fire unconditionally, so `/sophiehistory
  // show`'s own data dump (which can be several real exchanges long) got read aloud in full -
  // that's a raw data display, not a conversational reply, and was never meant to be spoken.
  // `controlAnswer !== null` means this answer came from handleHistoryControl/handleSpotifyControl
  // above, not a real LLM round-trip - skip voice entirely for those.
  if (controlAnswer === null) {
    speak(voiceText, config, questionReceivedAt + TEXT_DELIVERY_DELAY_MS, voiceMood, isAutomatic)
      .catch((err) => console.error(`[sophie-bridge] voice error: ${err.message}`));
  }
}

function buildCaptureOpts(config) {
  const calib = config.pixel.calibration;
  const captureOpts = { ...config.pixel, windowOffset: config.windowOffset };
  if (calib && calib.originX != null) {
    captureOpts.origin = { x: calib.originX, y: calib.originY };
    captureOpts.cellPitch = calib.cellPitch;
  }
  return captureOpts;
}

// `captureFn` is either persistentCapture.capture (preferred) or the old per-call
// capturePixelGrid (fallback) - see main()'s revision note for why both exist.
async function pollOnce(config, assembler, state, captureFn) {
  let cells;
  try {
    cells = await captureFn(buildCaptureOpts(config));
  } catch (err) {
    // Capture can transiently fail (e.g. the game minimized) - log sparsely, keep polling.
    if (!state.lastCaptureErrorLogged || Date.now() - state.lastCaptureErrorLogged > 30000) {
      console.error(`[sophie-bridge] capture error: ${err.message}`);
      state.lastCaptureErrorLogged = Date.now();
    }
    return;
  }

  const decoded = decodeFrame(cells);
  const message = assembler.feed(decoded);
  if (message) {
    // A "same question answered twice" symptom traces back to a second, forgotten bridge process -
    // see instanceLock.js's revision note. Each process's assembler dedups correctly within itself;
    // the problem is ever having two independent assemblers (and two independent slot-number
    // counters) alive on the same screen at once. acquireLock() in main() prevents that at the
    // source.
    // Fire-and-forget: don't block the polling loop on the LLM round-trip. `decoded.sequence` is
    // the QUESTION's own sequence number (every frame of a multi-chunk message shares one - see
    // codec.js's assembler), not to be confused with the unrelated per-reply chunking sequence
    // writeReply's own 4th argument further down uses - this one determines WHICH SLOT the reply
    // goes in (see slotForSequence's header comment).
    // See codec.js's lastMessageFirstFrameSeenAt() note, and handleQuestion's
    // questionReceivedAtOverride param - anchors voice sync to when this question's FIRST pixel
    // frame actually arrived, not whenever this particular poll happened to finish assembling it.
    const questionReceivedAt = assembler.lastMessageFirstFrameSeenAt() || Date.now();
    handleQuestion(config, message, decoded.sequence, undefined, undefined, undefined, questionReceivedAt).catch((err) => {
      console.error(`[sophie-bridge] unhandled error in handleQuestion: ${err.message}`);
    });
  }
}

// Drives polling by self-rescheduling with setTimeout after each tick fully completes, rather
// than `setInterval`, which does NOT wait for one tick's own async work (capture + decode) to
// finish before firing the next one. If a capture ever takes longer than pollIntervalMs -
// plausible under system load - ticks could otherwise pile up and run concurrently;
// persistentCapture.capture()'s internal FIFO queue would keep that from corrupting anything, but
// it's still needless overlap.
function startPollingLoop(config, captureFn) {
  const assembler = createAssembler();
  const state = {};

  const tick = async () => {
    await pollOnce(config, assembler, state, captureFn);
    setTimeout(tick, config.pollIntervalMs);
  };

  console.log(`[sophie-bridge] polling every ${config.pollIntervalMs}ms for pixel-channel messages.`);
  tick();
}

function main() {
  // Mirrors every console.log/console.error to %APPDATA%\Sophie\bridge.log from here on,
  // since this process normally runs with no visible console at all. Deliberately installed
  // inside main() (the REAL bridge entry point, only called when this file is run directly - see
  // the require.main check at the bottom), not at module-load time: test files
  // `require('../src/main')` to reuse handleQuestion/parseCharacterTag without ever calling
  // main() itself, and installing eagerly at the top of this file would make every test run
  // silently mirror its own console output into the real production log file.
  require('./fileLog').install();

  // Without a top-level uncaughtException/unhandledRejection handler, any exception escaping the
  // per-call try/catches already elsewhere in this file (or any unhandled promise rejection
  // ANYWHERE in the require graph - e.g. trayApp.js's systray2 dependency, see its own note) kills
  // the whole Node process outright with NO tray icon, NO bridge.log entry (a crash bypasses the
  // console.log mirroring fileLog.install() just set up), and no trace for the user - looking
  // identical to "no response after 60s, is the bridge running?" but with a completely different,
  // invisible root cause. Logging here at least gets a real trace into bridge.log before exiting,
  // instead of the process just vanishing.
  process.on('uncaughtException', (err) => {
    console.error(`[sophie-bridge] FATAL uncaught exception, bridge is stopping: ${err && err.stack || err}`);
    process.exitCode = 1;
    process.exit();
  });
  process.on('unhandledRejection', (reason) => {
    console.error(`[sophie-bridge] FATAL unhandled promise rejection, bridge is stopping: ${reason && reason.stack || reason}`);
    process.exitCode = 1;
    process.exit();
  });

  // this must
  // run FIRST, before anything touches config.json or the slot pool, so a second accidental
  // instance can never get far enough to race the first one's slot-numbering state.
  let releaseLock;
  try {
    releaseLock = acquireLock();
  } catch (err) {
    console.error(`[sophie-bridge] refusing to start: ${err.message}`);
    process.exitCode = 1;
    return;
  }
  process.on('exit', releaseLock);

  const config = loadConfig();

  if (!config.addonsDir) {
    console.error(
      '[sophie-bridge] addonsDir is not configured. Run the installer first ' +
        '(installer/install.js), which detects your WoW: Forever AddOns folder and writes it ' +
        'to %APPDATA%\\Sophie\\config.json.'
    );
    process.exitCode = 1;
    return;
  }

  ensureSlotsExist(config.addonsDir);
  reconcileOrphanedSlots(config);

  // Spawning a brand-new powershell.exe per poll tick is wasteful (PowerShell's own cold-start
  // routinely exceeds a realistic poll interval) and can cause capture failures under load. Uses
  // one persistent capture process for the whole bridge lifetime instead; only falls back to the
  // old spawn-per-call model (capture.js) if the persistent process fails to start at all. Created
  // here (inside main()), not at module load, so merely requiring this file for testing doesn't
  // have the side effect of spawning a real process.
  let persistentCapture = null;
  let captureFn = capturePixelGrid;
  try {
    persistentCapture = createPersistentCapture();
    captureFn = persistentCapture.capture;
    console.log('[sophie-bridge] using a persistent capture process (no per-poll spawn).');
  } catch (err) {
    console.error(
      `[sophie-bridge] persistent capture unavailable (${err.message}), falling back to per-call capture.`
    );
  }

  startPollingLoop(config, captureFn);

  // closes a diagnosed-not-fixed gap - voice plays via this bridge's own OS
  // process, fully decoupled from WoW's client, so quitting the game mid-line used to never stop
  // it. Watches the real Wow.exe process (not any in-game event - see wowProcessWatch.js's own
  // header for why) and stops playback the moment it disappears.
  const wowWatch = createProcessWatch({
    onExit: () => {
      console.log('[sophie-bridge] WoW process exited - stopping any in-progress voice playback.');
      stopPlayback();
    },
  });
  wowWatch.start();

  if (persistentCapture) {
    const cleanup = () => {
      wowWatch.stop();
      persistentCapture.stop();
      process.exit(0);
    };
    process.on('SIGINT', cleanup);
    process.on('SIGTERM', cleanup);
  }

  // Tray icon wiring lives in trayApp.js, loaded lazily so `node src/main.js` still works
  // headless (e.g. in CI / this base's own smoke test) without a desktop session.
  try {
    require('./trayApp').start(config, releaseLock);
  } catch (err) {
    console.error(`[sophie-bridge] tray icon unavailable, continuing without it: ${err.message}`);
  }
}

if (require.main === module) {
  main();
}

module.exports = { main, handleQuestion, pollOnce, startPollingLoop, buildCaptureOpts, reconcileOrphanedSlots, parseCharacterTag, stripMarkdownForSpeech, stripMoodTag, extractMoodTag, stripSophieMarkers, stripEmoji, isNearRepeatOfHistory, fingerprint, jaccardSimilarity, findSharedPhrase, findRepeatedPhraseInHistory, rawWords, matchesAnyStaleTemplate, handleSpotifyControl, handlePlaySharedTrack, slotGroupForSequence, findFabricatedProperNoun };
