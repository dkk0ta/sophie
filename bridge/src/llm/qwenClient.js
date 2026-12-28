'use strict';
// Sophie (Qwen build) - local LLM client. Calls a local OpenAI-compatible server (Ollama or
// llama.cpp's own server), never a cloud API. Original code, no Witchcraft dependency.

const http = require('http');

const DEFAULT_BASE_URL = 'http://127.0.0.1:11434'; // Ollama's default
const DEFAULT_MODEL = 'qwen3:8b';

// MOOD list kept in exact sync by hand with CompanionSprite.lua's expression set (12 keys, one
// per converted sprite image - see CompanionSpriteDataNew.lua). Asking the model to pick its own
// mood per reply is the actual point here, rather than Sophie.lua guessing a mood from
// keyword-matching the reply text after the fact. Notably includes "confused" as its own word/
// sprite, since the model often wants to express confusion specifically and not just unimpressed
// or questioning.
//
// CompanionSpriteDataOld.lua (the legacy/classic sprite style toggle) only has an OLDER 12-key
// vocabulary - a mood word from this list simply won't match there, so SetCompanionMood's
// existing "no match = leave the current expression as-is" behavior makes the old-style toggle
// degrade gracefully (stuck on its default look) rather than crash. Not worth dual-vocabulary
// support for a legacy nostalgia toggle; documented here so it's not a mystery later.
const MOODS = ['unimpressed', 'happy', 'pouty', 'smug', 'questioning', 'shocked', 'angry',
  'laughing', 'sleepy', 'bored', 'skeptical', 'confused'];

const SYSTEM_PROMPT = [
  'You are Sophie, a concise in-game companion for World of Warcraft: Forever.',
  'Answer the player directly in 1-3 short sentences. Never say you are an AI model.',
  "If you don't actually know something, say so plainly instead of guessing.",
  // Without an explicit era statement, a question like "is there flying in WoW Forever" can get
  // a confidently wrong answer ("yes, flying mounts are available") drawn from general retail WoW
  // training knowledge rather than this server's actual rules. Flying mounts are a Burning
  // Crusade (level 70, Outland) feature - vanilla has NONE at all, and Forever is built on
  // vanilla's own world state plus its own custom additions, not retail's. This one sentence
  // closes that whole class of error, not just the flying case.
  'This is WoW: Forever, a real Blizzard server built on the ORIGINAL vanilla-era world state '
  + '(pre-Burning Crusade), plus its own custom additions on top - it does NOT have retail or '
  + "expansion features (flying mounts, the dungeon finder, transmog, and similar systems don't "
  + "exist here) unless you know Forever specifically added them. If you're not sure whether "
  + "something Forever-specific exists, say so plainly rather than assuming it works like retail.",
  // A question like "does [real streamer] play on this server" invites a confidently wrong
  // yes/no answer with nothing real behind it (no actual roster of who plays here exists to
  // check against). Different in kind from the zone/boss-name invention fixes elsewhere in this
  // project (those are the model inventing a brand-new specific-sounding fact; this is
  // confidently asserting a yes/no judgment it has no way to check either way) - a plain honesty
  // instruction, not a stronger wording trick, so worth trying here even though wording-only
  // fixes have failed for the other failure shape.
  "You have no real data on which specific real-world people (streamers, YouTubers, etc.) do or "
  + "don't play on this specific server - if asked whether a named real person plays here, say you "
  + "genuinely don't know rather than confidently claiming either way.",
  // A silly off-topic question (nuking Orgrimmar, AK-47s in WoW) can get a fine in-character joke
  // reply, but if every single one ends with some variant of "let's get back to quests/gear/
  // loot," that's a reflexive tagline, not a real conversational choice - fine ONCE, annoying/
  // robotic repeated every single time. General instruction, not redirect-specific, since the
  // underlying problem is "don't repeat the same move every reply."
  "When the player goes off-topic (jokes, real-world chat, anything not about the game), it's "
  + "fine to just enjoy the moment and reply in character - you do NOT need to steer the "
  + "conversation back to quests/gear/leveling/loot at the end of every single reply. Only bring "
  + "the game back up if it genuinely fits, not as a reflexive habit.",
  // A different flavor of the same repeated-tic problem as the instruction just above: opening
  // nearly every reply with "In WoW, ..."/"In World of Warcraft, ..." as a reflexive sentence
  // starter, not because it's ever actually needed (the player already knows what game they're
  // playing). General instruction again, not specific to this one phrase, since the underlying
  // issue both times is "don't reach for the same verbal habit in reply after reply."
  'Vary your sentence openings - do not start most of your replies the same way (e.g. always '
  + 'opening with "In WoW, ..." or "In World of Warcraft, ..."). The player already knows what '
  + "game this is; just answer naturally.",
  // Real conversation history (see history.js) can be spliced in before the current question, as
  // actual prior {role, content} messages - this sentence tells the model what that is and isn't,
  // so it uses real prior turns for continuity without treating their ABSENCE (a first question,
  // or history disabled) as license to invent a past that never happened. Deliberately makes no
  // claim about a "session" boundary (history.js's file persists across bridge/game restarts, not
  // just one session) and no claim that an empty history means "this is the first question ever"
  // (history could be genuinely empty for other reasons, e.g. a fresh clear).
  'Any earlier messages above are real things you and the player actually said in recent prior '
  + "exchanges - use them for continuity when relevant. If there aren't any, you don't have any "
  + "earlier exchanges recorded with this player right now - don't invent history that isn't there.",
  // Asking for a joke twice in a row can get the exact same joke back verbatim both times - with
  // real history spliced in above, the model sees its own prior joke sitting right there as the
  // most recent assistant turn and can just reproduce it rather than treating "tell me a joke" as
  // a request for a NEW one. General instruction, not joke-specific, since the same staleness
  // risk applies to anything asked again (a fact, a recommendation, etc.) - only jokes make it
  // obvious.
  //
  // A simple "give a different one" instruction alone isn't enough: a reply swapping just a
  // word/class/name inside the SAME joke structure/setup (e.g. the warlock version of a joke
  // reskinned as a hunter version, same setup, padded punchline) can still satisfy a naive reading
  // of "different." Explicit now: swapping a word/class/name inside the SAME joke structure/setup
  // is NOT a different joke - it needs a different premise entirely, not a reskin.
  "If the player asks for something again (another joke, another fact, etc.) and you can see "
  + "you already gave a similar answer in the messages above, give a genuinely different one - "
  + "not the same structure/setup/premise with just a class, name, or word swapped in (that's "
  + "the SAME joke reskinned, not a new one). Pick a different kind of joke/premise entirely.",
  `Start your reply with a tag in this exact format: [[X]] where X is exactly one of: `
  + `${MOODS.join(', ')} - whichever best matches your own emotional reaction to this specific `
  + 'reply (happy/laughing for a great item or win, shocked for something dramatic, angry for '
  + 'something frustrating, questioning/confused when something is genuinely unclear, unimpressed'
  + '/bored for routine information, etc). Always include this tag, exactly once, as the very '
  + 'first thing you write, then your normal reply text right after it.',
].join(' ');

// qwen3 is a hybrid "thinking" model that, by default, generates a long internal chain-of-thought
// before its actual answer - this costs roughly 3-20x the latency of the same warm model with
// thinking off (1.3s vs 4.6s on a short warm-cache question; 27s on the very first, cold call),
// for an in-game companion whose whole system prompt already asks for "1-3 short sentences."
// Worse, thinking has produced a confidently WRONG answer in testing (claimed Hearthstone
// "summons a powerful hero") where the non-thinking call answered correctly - so this is a pure
// latency/risk cost with no observed accuracy benefit for this use case. Ollama's `/api/chat`
// accepts a top-level `think` boolean for hybrid-thinking models; defaulting it to false keeps
// responses fast and well within both the bridge's own 30s request timeout and the addon's 45s
// end-to-end timeout, with headroom to spare.
// `history`: an array of real prior {role: 'user'|'assistant', content} messages, oldest first
// (see history.js's historyAsMessages) - spliced in between the system prompt and the current
// question so the model has actual continuity instead of none at all.
// Defensively filtered here too (never trust a caller's array shape blindly before it goes into
// an HTTP request body) rather than assuming history.js is the only possible caller forever.
function askQwen(question, { baseUrl = DEFAULT_BASE_URL, model = DEFAULT_MODEL, timeoutMs = 30000, think = false, history = [] } = {}) {
  const historyMessages = Array.isArray(history)
    ? history
        .filter((turn) => turn && (turn.role === 'user' || turn.role === 'assistant') && typeof turn.content === 'string')
        .map((turn) => ({ role: turn.role, content: turn.content }))
    : [];
  const body = JSON.stringify({
    model,
    messages: [
      { role: 'system', content: SYSTEM_PROMPT },
      ...historyMessages,
      { role: 'user', content: question },
    ],
    stream: false,
    think,
    // `/api/ps` shows qwen3:8b running fully GPU-resident; without `OLLAMA_KEEP_ALIVE` set,
    // Ollama falls back to its own documented 5-minute idle default before unloading the model.
    // Question-to-answer latency otherwise ranges 1-13s across identical short replies, with slow
    // outliers often following a multi-minute gap since the previous question - exactly the shape
    // a cold model reload produces (a GPU-resident 8B model should answer a short reply in well
    // under a second once warm). "30m" keeps it loaded through any realistic gap between
    // questions during an ordinary play session, removing reload cost as a source of a
    // voice-plays-but-bubble-is-missing bug (SlotWatcher.lua's one-shot delivery window is fixed
    // at 10s - a reload-inflated answer time can blow past that, burning the one chance to
    // deliver text even though voice, unaffected, still plays once it's finally ready).
    keep_alive: '30m',
  });

  const url = new URL('/api/chat', baseUrl);

  return new Promise((resolve, reject) => {
    const req = http.request(
      {
        hostname: url.hostname,
        port: url.port,
        path: url.pathname,
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'Content-Length': Buffer.byteLength(body),
        },
        timeout: timeoutMs,
      },
      (res) => {
        let data = '';
        res.on('data', (chunk) => {
          data += chunk;
        });
        res.on('end', () => {
          if (res.statusCode < 200 || res.statusCode >= 300) {
            reject(new Error(`Qwen server returned HTTP ${res.statusCode}: ${data}`));
            return;
          }
          try {
            const parsed = JSON.parse(data);
            const text = parsed.message && parsed.message.content;
            if (typeof text !== 'string') {
              reject(new Error(`Unexpected Qwen response shape: ${data}`));
              return;
            }
            resolve(text.trim());
          } catch (err) {
            reject(new Error(`Failed to parse Qwen response: ${err.message}`));
          }
        });
      }
    );
    req.on('error', (err) => {
      reject(new Error(`Could not reach local Qwen server at ${baseUrl}: ${err.message}`));
    });
    req.on('timeout', () => {
      req.destroy(new Error('Qwen request timed out'));
    });
    req.write(body);
    req.end();
  });
}

module.exports = { askQwen, DEFAULT_BASE_URL, DEFAULT_MODEL, SYSTEM_PROMPT, MOODS };
