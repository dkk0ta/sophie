local _, ns = ...

-- Hand-curated, verified vanilla/Classic-era WoW lore trivia bank - replaces letting the model
-- invent its own trivia Q&A from scratch, the same "no real data behind the claim" pattern
-- guarded against in CompanionReactions.lua/QuestLoreCommentary.lua (see those files' own
-- headers). Both the QUESTION and its real ANSWER are fixed,
-- verified content here - the model's only job each round is phrasing the question aloud and
-- grading the player's free-text answer against the REAL answer it's handed directly, never
-- inventing either one from its own recall. Quality over quantity, same discipline as
-- NpcLoreData.lua: kept to facts simple and well-established enough to be confidently correct
-- (mostly leadership/location facts - the same category already verified for that file), not
-- obscure trivia at real risk of being subtly wrong. Not exhaustive - grows over time rather than
-- forced to a target count.
ns.TRIVIA_QUESTIONS = {
  { question = "Who is the Warchief of the Horde, ruling from Orgrimmar?", answer = "Thrall" },
  { question = "Which city is the capital of the night elves?", answer = "Darnassus" },
  { question = "Who rules Theramore Isle in Dustwallow Marsh?", answer = "Jaina Proudmoore" },
  { question = "Which dwarf is King of Ironforge?", answer = "Magni Bronzebeard" },
  { question = "Who is the chieftain of the tauren, based in Thunder Bluff?", answer = "Cairne Bloodhoof" },
  { question = "Who leads the Forsaken from the Undercity?", answer = "Sylvanas Windrunner, the Banshee Queen" },
  { question = "What is the name of the portal the Horde's orcs originally came through from Draenor?", answer = "The Dark Portal" },
  { question = "What was Deathwing's original name before he was corrupted by the Old Gods?", answer = "Neltharion" },
  { question = "Which black dragon is fought in her own lair beneath Dustwallow Marsh?", answer = "Onyxia" },
  { question = "Which Old God is the final boss of the Ahn'Qiraj raid?", answer = "C'Thun" },
  { question = "Who is the Firelord, the final boss of Molten Core?", answer = "Ragnaros" },
  { question = "Which gnoll is a notorious early troublemaker near Elwynn Forest's Echo Ridge?", answer = "Hogger" },
  { question = "Who leads the Defias Brotherhood in Westfall?", answer = "Edwin VanCleef" },
  { question = "Which high elf ranger became the Banshee Queen of the Forsaken?", answer = "Sylvanas Windrunner" },
  { question = "What race are the tauren's traditional homeland, the Barrens, mostly shared with?", answer = "Orcs and trolls (Horde territory)" },
  { question = "Who is the High Priestess of Elune, a leader of the night elves?", answer = "Tyrande Whisperwind" },
  { question = "Which NPC in the Barrens is famously searching for his missing wife?", answer = "Mankrik" },
  { question = "What is the name of the goblin ruler of Booty Bay?", answer = "Baron Revilgaz" },
  { question = "Which big-game hunter runs an expedition camp in Stranglethorn Vale?", answer = "Hemet Nesingwary" },
  { question = "What is the undead faction called that broke away from the Lich King's control?", answer = "The Forsaken" },
}
