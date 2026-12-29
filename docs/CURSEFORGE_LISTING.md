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

> ## ⚠️ IMPORTANT: 2 steps to install, not 1
>
> Sophie needs **two downloads**, not just this addon. If you only install this and nothing else,
> Sophie will do nothing at all. Here's why, and what to do:
>
> 1. **This CurseForge page** installs the in-game part (the chat bubble, the avatar, all the
>    features).
> 2. You also need to download and run **[SophieSetup.exe](https://github.com/dkk0ta/sophie/releases/latest/download/SophieSetup.exe)**
>    one time. This sets up the free AI brain Sophie uses, running on your own PC.
>
> That's it — do both once, and Sophie just works every time you play after that.
>
> ## What is Sophie?
>
> Sophie is a friendly AI companion that lives in your WoW: Forever chat window. She talks to you,
> reacts to what you're doing — quests, loot, deaths, nearby world bosses, auction house prices,
> and a lot more — and you can just ask her questions like you're talking to a friend.
>
> The AI part runs completely **on your own computer**, for free, forever. No account, no sign-up,
> no monthly fee, nothing sent over the internet to any company. Your conversations with Sophie
> stay on your PC.
>
> ## What she does
> - Shows up as a cute animated avatar with a speech bubble, right in your UI
> - Reacts on her own to quests, loot, deaths, bosses, and tons of other moments
> - Answers in plain English — ask her about your character, your zone, your gear, anything
> - Checks auction house prices, gives gear/talent advice, points you toward quest objectives, and
>   a long list of other small helpful things (see the in-game Options menu for the full list)
> - 100% free, 100% private — nothing you say to her leaves your computer
>
> ## Everything Sophie can do
>
> Sophie has a LOT of features — here's the real list, grouped by type. Every one of these can be
> turned on/off individually in the in-game Options menu.
>
> **Your companion**
> - Chats with you, remembers facts about your character, keeps a running diary/story of your
>   adventures, and gives her honest opinion of how you play
> - Reacts on her own to holidays, rare spawns, milestones, and quiet moments
> - Answers "what do you know about me", and learns your habits (like how you usually get rid of
>   junk loot) over time
> - Plays a WoW lore trivia game and takes friendly bets with you
> - Lets you review/clear/export your whole chat history with her anytime
>
> **Leveling & quests**
> - Gives you a one-time overview of a new zone, plus ambient atmosphere lines while you're there
> - Summarizes a quest's lore and practical details the moment you accept it, and flags elite/group
>   quests
> - Points you toward a place with an on-screen direction arrow
> - Tells you what you can learn next time you open a trainer
> - Pings you about nearby quest NPCs, and nearby herb/ore nodes for your professions
> - Nudges you about durability, rested XP, new mounts/pets, and reputation milestones
> - Greets you back after time away, and recaps your whole play session on request
>
> **Combat & PvP**
> - Warns you about nearby elites, enemy players, and big player gatherings
> - Tracks your biggest hit/heal and your kills, and reacts when you survive (or don't) a close call
> - Recaps your last fight's damage after it's over
> - Tracks PvP flag status, Arathi Basin flags, and world-PvP zones
> - Remembers rivals (players and tough mobs) and can write a dramatic "wanted poster" for one
> - Comments on your PvP rank progress
> - Shows a small threat meter for your current target
>
> **Dungeons & raids**
> - Reacts to bosses, breaks down dungeon quests, suggests a dungeon to run, and advises on group
>   loot rolls
> - Checks profession cooldowns, world buffs, and raid lockouts before a pull
> - Recaps your run when you leave, including any world boss sightings
>
> **Gear, gold & professions**
> - Checks your empty gear slots, rates upgrades, and rates your whole gearset
> - Shows what your bag junk is worth and can auto-sell/auto-repair for you
> - Scans the Auction House for prices, market demand, and tracks gold earned/incoming
> - Advises what's worth crafting with your professions
> - Alerts you when an item you asked about shows up in your bags
>
> **Things she can write for you**
> - Custom macros or one-off scripts (always shown to you first, before anything runs)
> - A keybind layout for your empty action bar slots
> - Battle pet names, or a /say or /emote line for a moment you describe
>
> **Extras**
> - Controls Spotify (play/pause/skip, now-playing, sharing with a friend) right from the game
> - Switches between your saved Edit Mode UI layouts by name
> - Optional: connect with other Sophie users to share music, watch an item on their Auction House,
>   or check what's in their bags (all consent-based, nobody shares anything automatically)
>
> ## What you need
> - The WoW: Forever client (this doesn't work on Retail, Classic, or any other version)
> - 5 minutes to run the one-time setup tool above
> - A reasonably modern PC (the setup tool checks for you and tells you if something's missing)
>
> ## Good to know
> - This is still early and actively being improved — you might run into the occasional hiccup
> - If you ever update this addon, also re-run the setup tool so both sides stay in sync
>
> ---
>
> ## For the curious: how it actually works
>
> A WoW addon can't make network calls and can't load new code once the game is running — so
> Sophie can't just phone out to an AI service directly from inside the client. Instead, the setup
> tool installs **[Ollama](https://ollama.com)**, a local LLM runtime, and pulls a small open-weight
> model (Qwen) that runs entirely on your own hardware. A lightweight background program (the
> "bridge") hosts that model and exchanges messages with the addon through a private on-screen
> pixel channel rendered into the game's own UI — a workaround for the fact that addons have no
> real IPC or networking access at all.
>
> **Qwen** is an open-source model family — one of the strongest free, openly-downloadable options
> for running a capable chat model on consumer hardware. The setup tool checks your hardware and
> pulls **Qwen3 8B** on a capable PC, or falls back to the much smaller **Qwen2.5 1.5B** on a weaker
> one, so it keeps working whether you've got a modest laptop or a beefy gaming rig.
>
> Because it's a genuinely local, fairly small model (not a frontier cloud model), it's good but
> not perfect. Like any LLM, it can occasionally:
> - **Hallucinate** — confidently state something made up, especially about very specific facts
>   (exact lore details, whether a specific real person plays this server, etc.). A lot of effort
>   has gone into grounding her answers in real game data and having her say "I don't know" instead
>   of guessing, but no LLM-based system eliminates this entirely.
> - Misread an unusual phrasing of a request, or occasionally repeat a phrase/tic more than it
>   should
> - Take a few seconds to reply depending on how fast your PC can run the model
>
> None of this is dangerous or game-breaking — worst case, she says something slightly wrong or
> takes a beat to respond. If you notice a clear mistake, bug reports are welcome on the
> [GitHub repo](https://github.com/dkk0ta/sophie).
>
> ---
>
> ## Questions people usually ask
>
> **Why do I need to download an AI model? Why not just make it smart out of the box?**
> Because "out of the box" would mean sending everything you type to a company's servers over the
> internet — which costs real money per message (companies like OpenAI/Anthropic charge for this),
> needs an account and an API key, and means your messages leave your PC. Running a model locally
> with Ollama means it's completely free forever and completely private, at the cost of needing a
> one-time download first.
>
> **Could you use a smarter AI instead, like ChatGPT/Claude?**
> Technically yes — those are much smarter models. But they're not free: every single message would
> cost money, charged to whoever's running the bridge. Sophie uses a free local model specifically
> so nobody has to pay anything, ever, to use her.
>
> **Why isn't the local model as smart as ChatGPT, then?**
> Size. The really smart cloud models are enormous — too big to download or run on a normal gaming
> PC. Sophie uses a small model on purpose, so the download stays reasonable and it can actually run
> well on an average PC, instead of needing a 30GB+ download and a high-end graphics card just to
> get a reply.
>
> **Sophie said something that was just wrong. Is that a bug?**
> Not really a "bug" in the usual sense — it's a known limitation of using a small, free, local AI
> model instead of a giant cloud one. Smaller models are more prone to confidently making things up
> sometimes. It's been tuned a lot to minimize this, but it's not perfect, and probably never will
> be 100%, with this kind of model.
>
> **Is my data safe? Is this spying on me?**
> No. The AI model runs on your own PC. Nothing you type to Sophie, and nothing about your account
> or character, gets sent anywhere outside your own machine.
>
> **Does this cost anything, ever?**
> No. The addon is free, the installer is free, Ollama is free, and the model is free. There's no
> subscription, no in-app purchase, no catch.
>
> **Will this work on Retail / Classic / [some other server]?**
> As of right now, no — only WoW: Forever. It hasn't been built or tested for any other
> client/server.

## Changelog (CurseForge "changelog" field for this version)

### 1.0

Initial public packaging. Addon-only — see project description for the required separate bridge
setup. No functional changes from internal development; this is the first version packaged for
external distribution.

## Author / contact fields

- **Author**: [dkk0ta](https://github.com/dkk0ta) (GitHub profile, per explicit user instruction
  2026-12-17 — no GitHub display name is set, so the login itself is the identity to use)
- **Project links**: https://github.com/dkk0ta/sophie (public as of 2026-12-29)
