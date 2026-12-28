# CurseForge project page — draft content

Not submitted anywhere yet. This is text to paste into CurseForge's project-creation form when
the user is ready to actually create the project; nothing here has gone out.

## Project name

Sophie

## Short summary (CurseForge's one-line summary field, ~150 char limit)

AI companion addon for WoW: Forever, powered by a local Qwen model. Requires a separate one-time
bridge + Ollama setup — the addon alone does nothing. See description.

## Categories

Suggested: General / Combat / Professions / Companion (CurseForge's own closest-fit categories —
pick whichever the submission form actually offers; "companion"/"AI" isn't a standard WoW addon
category).

## Client / game version

**WoW: Forever only.** Do not list this as Retail/Classic/Cata-Classic unless and until it's been
confirmed to actually load and work there — it has only ever been built and tested against
Forever. Mislabeling the supported client is the single fastest way to get bad reviews from people
it was never going to work for.

## Full description (main project page body)

> **Read this before installing — Sophie is two separate pieces, and CurseForge only gives you
> one of them.**
>
> Sophie is an AI companion for World of Warcraft (WoW: Forever server) that talks back in the
> chat/bubble UI, reacts to what you're doing (quests, loot, deaths, nearby world bosses, auction
> prices, and dozens more), and can answer natural-language questions about your character,
> zone, and the game.
>
> Because a WoW addon can't make network calls and can't load new code after the client has
> already launched, Sophie is built around a small local background program (the "bridge") that
> talks to a **local AI model running on your own machine via [Ollama](https://ollama.com)** — no
> API key, no cloud account, no per-message cost, no internet dependency for the AI itself. The
> addon and the bridge talk to each other through a private on-screen pixel channel baked into the
> UI.
>
> **This CurseForge listing only installs the in-game addon half.** CurseForge (and WoWUp, and
> every other addon manager) can only ever touch your `Interface/AddOns` folder — it has no way to
> install, run, or update the separate bridge process or Ollama itself. Installing *only* this addon
> and nothing else will show you nothing happening — Sophie needs the bridge running to have anyone
> to talk to.
>
> **To actually use Sophie, after installing this addon you still need to run the one-time
> installer** that sets up the bridge and pulls the local AI model:
> `<installer link / instructions go here once decided>`
>
> ### What it does
> - Chat-style companion with a visible speech bubble and an animated avatar with mood expressions
> - Reacts automatically to quests, loot, deaths, dungeon/raid bosses, world bosses, and more
> - Natural-language questions about your character, zone, gear, talents, and the game world
> - Auction house price checks, gear/talent advice, a waypoint/direction system, and a large set of
>   smaller situational call-outs (full list: see the addon's own in-game Options panel)
> - Runs entirely on a local model — nothing you say to Sophie leaves your machine
>
> ### Requirements
> - WoW: Forever client
> - A one-time bridge + Ollama setup (separate from this CurseForge download — see link above)
> - A machine that can run a small local LLM reasonably (exact spec guidance: installer docs)
>
> ### Known limitations
> - No version-mismatch detection yet between this addon and the bridge — if you update the addon
>   here on CurseForge, make sure your bridge install is also current (see changelog)
> - Still early / actively developed — expect occasional rough edges

## Changelog (CurseForge "changelog" field for this version)

### 0.1.0-base

Initial public packaging. Addon-only — see project description for the required separate bridge
setup. No functional changes from internal development; this is the first version packaged for
external distribution.

## Author / contact fields

- **Author**: [dkk0ta](https://github.com/dkk0ta) (GitHub profile, per explicit user instruction
  2026-12-17 — no GitHub display name is set, so the login itself is the identity to use)
- **Project links**: link to the GitHub repo here once it's public (see `CURRENT.md` — repo is
  still private as of this writing, do not link a private repo from a public CurseForge page)
