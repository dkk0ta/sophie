# Sophie

An AI companion addon for **World of Warcraft: Forever**. Sophie talks back in a chat bubble with
an animated avatar, reacts to what you're doing in the game (quests, loot, deaths, nearby world
bosses, auction prices, and more), and answers natural-language questions about your character,
your zone, and the game world — all powered by a **local AI model running on your own machine**.
No API key, no cloud account, no per-message cost, nothing you say ever leaves your computer.

## Read this before installing — Sophie is two separate pieces

A WoW addon can't make network calls or run outside the game client. So Sophie is built from two
parts that have to be installed separately:

1. **The addon** (this repo / the CurseForge listing) — goes in your `Interface/AddOns` folder,
   like any other addon.
2. **The bridge** — a small background program that runs on your own PC and talks to a local AI
   model via [Ollama](https://ollama.com). The addon and the bridge talk to each other through a
   private on-screen pixel channel baked into the game's own UI.

**Installing only the addon does nothing by itself.** You also need to run the one-time bridge
installer below — it sets up the bridge and pulls the local AI model for you.

## Installing

1. Install the addon into `Interface/AddOns` (via CurseForge/WowUp, or by downloading this repo).
2. Download and run `SophieSetup.exe` from this repo's
   [Releases](../../releases) page. It installs Ollama if you don't already have it, pulls the
   local model, and starts the bridge. Leave it running in the background while you play.
3. Launch WoW: Forever. Sophie's avatar and bubble should appear in-game.

## What it does

- Chat-style companion with a speech bubble and an animated avatar with mood expressions
- Reacts automatically to quests, loot, deaths, dungeon/raid bosses, world bosses, and more
- Natural-language questions about your character, zone, gear, talents, and the game world
- Auction house price checks, gear/talent advice, a waypoint/direction system, and a large set of
  smaller situational call-outs (full list: the addon's own in-game Options panel)
- Runs entirely on a local model — nothing you say to Sophie leaves your machine

## Requirements

- WoW: Forever client (this has only ever been built and tested against Forever — not
  Retail/Classic/Cata-Classic)
- A one-time bridge + Ollama setup (see Installing above)
- A machine that can run a small local LLM reasonably well

## Known limitations

- No version-mismatch detection yet between the addon and the bridge — if you update one, update
  the other too
- Still early / actively developed — expect occasional rough edges

## License

Free to use, modify, and share for personal/non-commercial purposes — no reselling. See
[LICENSE](LICENSE) for the full terms.
