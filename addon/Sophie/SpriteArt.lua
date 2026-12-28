local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 35) - companion avatar art data:
-- a run-length-encoded pixel grid (generated from a reference image via a one-off Python script,
-- not hand-typed - see the original build's own history for the exact generation process).
--
-- DATA ONLY, NOT YET RENDERED ON THIS BUILD: this file only defines ns.SPRITE_GRID/
-- ns.SPRITE_PALETTE/ns.SPRITE_RECTS - the original build's createSprite() function (in its old
-- Sophie.lua monolith, fully superseded here by Core.lua/AskQueue.lua/UI.lua) actually turned this
-- data into on-screen CreateTexture rectangles and wired it to open Console.lua. This build's
-- UI.lua has no equivalent renderer yet - porting that is real new UI work, not a plain data port,
-- and is intentionally left for a future batch rather than guessed at here. Harmless to carry the
-- data now so nothing blocks building the renderer later.

ns.SPRITE_GRID = 64
ns.SPRITE_PALETTE = {
    black = { 0.04, 0.03, 0.02 },
    orange = { 1.0, 0.33, 0.03 },
    cream = { 0.878, 0.816, 0.714 },
}
-- Background ("orange") runs are intentionally omitted - those grid cells render as transparent.
ns.SPRITE_RECTS = {
    {39,0,2,"black"}, {37,1,2,"black"}, {35,2,2,"black"}, {10,3,10,"black"}, {33,3,2,"black"}, {43,3,9,"black"},
    {63,3,1,"black"}, {10,4,10,"black"}, {28,4,1,"black"}, {31,4,3,"black"}, {35,4,1,"black"}, {43,4,9,"black"},
    {61,4,2,"black"}, {9,5,11,"black"}, {24,5,15,"black"}, {43,5,10,"black"}, {59,5,2,"black"}, {9,6,11,"black"},
    {23,6,18,"black"}, {42,6,11,"black"}, {58,6,5,"black"}, {9,7,34,"black"}, {44,7,9,"black"}, {59,7,1,"black"},
    {9,8,10,"black"}, {20,8,33,"black"}, {9,9,36,"black"}, {46,9,7,"black"}, {9,10,9,"black"}, {19,10,34,"black"},
    {8,11,8,"black"}, {17,11,36,"black"}, {8,12,8,"black"}, {17,12,31,"black"}, {49,12,3,"black"}, {8,13,1,"black"},
    {10,13,5,"black"}, {16,13,33,"black"}, {8,14,1,"black"}, {11,14,11,"black"}, {22,14,4,"cream"}, {26,14,23,"black"},
    {9,15,11,"black"}, {21,15,6,"cream"}, {28,15,22,"black"}, {9,16,10,"black"}, {20,16,8,"cream"}, {29,16,16,"black"},
    {47,16,3,"black"}, {7,17,2,"black"}, {14,17,4,"black"}, {19,17,10,"cream"}, {29,17,14,"black"}, {46,17,1,"cream"},
    {47,17,3,"black"}, {5,18,2,"black"}, {14,18,3,"black"}, {19,18,2,"cream"}, {22,18,4,"cream"}, {27,18,2,"cream"},
    {29,18,14,"black"}, {44,18,4,"cream"}, {49,18,2,"black"}, {3,19,2,"black"}, {14,19,3,"black"}, {20,19,1,"cream"},
    {21,19,1,"black"}, {23,19,2,"cream"}, {26,19,1,"black"}, {27,19,1,"cream"}, {28,19,16,"black"}, {45,19,2,"cream"},
    {49,19,2,"black"}, {1,20,2,"black"}, {13,20,7,"black"}, {21,20,6,"cream"}, {28,20,17,"black"}, {46,20,1,"cream"},
    {48,20,3,"black"}, {13,21,8,"black"}, {22,21,5,"cream"}, {28,21,18,"black"}, {47,21,3,"black"}, {13,22,9,"black"},
    {22,22,1,"cream"}, {25,22,1,"cream"}, {28,22,15,"black"}, {44,22,7,"black"}, {13,23,13,"black"}, {28,23,15,"black"},
    {44,23,7,"black"}, {13,24,13,"black"}, {30,24,11,"black"}, {45,24,6,"black"}, {13,25,12,"black"}, {30,25,11,"black"},
    {46,25,6,"black"}, {13,26,11,"black"}, {31,26,9,"black"}, {47,26,4,"black"}, {13,27,10,"black"}, {24,27,2,"cream"},
    {47,27,4,"black"}, {13,28,4,"black"}, {19,28,4,"black"}, {23,28,2,"cream"}, {25,28,3,"black"}, {30,28,10,"cream"},
    {43,28,2,"black"}, {46,28,1,"cream"}, {47,28,4,"black"}, {5,29,2,"black"}, {13,29,3,"black"}, {19,29,4,"black"},
    {23,29,1,"cream"}, {24,29,1,"black"}, {26,29,5,"black"}, {32,29,8,"cream"}, {40,29,4,"black"}, {44,29,1,"cream"},
    {47,29,3,"black"}, {3,30,4,"black"}, {14,30,2,"black"}, {19,30,4,"black"}, {25,30,1,"cream"}, {26,30,5,"black"},
    {32,30,7,"cream"}, {40,30,4,"black"}, {44,30,2,"cream"}, {47,30,1,"black"}, {49,30,1,"black"}, {1,31,5,"black"},
    {15,31,1,"black"}, {19,31,4,"black"}, {25,31,1,"cream"}, {26,31,2,"black"}, {29,31,2,"black"}, {32,31,7,"cream"},
    {40,31,1,"black"}, {42,31,1,"black"}, {44,31,3,"cream"}, {47,31,1,"black"}, {0,32,1,"black"}, {3,32,2,"black"},
    {15,32,1,"black"}, {19,32,4,"black"}, {23,32,3,"cream"}, {27,32,4,"black"}, {31,32,9,"cream"}, {41,32,1,"black"},
    {43,32,4,"cream"}, {2,33,2,"black"}, {15,33,2,"black"}, {20,33,3,"black"}, {23,33,24,"cream"}, {1,34,2,"black"},
    {15,34,3,"black"}, {20,34,3,"black"}, {23,34,23,"cream"}, {47,34,1,"black"}, {0,35,2,"black"}, {19,35,1,"cream"},
    {21,35,2,"black"}, {23,35,23,"cream"}, {47,35,1,"black"}, {0,36,1,"black"}, {20,36,3,"black"}, {24,36,14,"cream"},
    {39,36,7,"cream"}, {46,36,2,"black"}, {20,37,4,"black"}, {24,37,21,"cream"}, {46,37,1,"black"}, {20,38,4,"black"},
    {24,38,21,"cream"}, {45,38,2,"black"}, {21,39,3,"black"}, {25,39,19,"cream"}, {46,39,1,"black"}, {21,40,2,"black"},
    {25,40,19,"cream"}, {46,40,1,"black"}, {53,40,1,"cream"}, {21,41,2,"black"}, {24,41,1,"black"}, {26,41,17,"cream"},
    {46,41,1,"black"}, {52,41,1,"cream"}, {21,42,2,"black"}, {27,42,15,"cream"}, {46,42,1,"black"}, {51,42,2,"cream"},
    {21,43,2,"black"}, {27,43,1,"black"}, {29,43,12,"cream"}, {46,43,1,"black"}, {51,43,1,"cream"}, {58,43,2,"cream"},
    {21,44,2,"black"}, {28,44,2,"black"}, {31,44,9,"cream"}, {46,44,1,"black"}, {50,44,2,"cream"}, {57,44,3,"cream"},
    {21,45,2,"black"}, {29,45,3,"black"}, {33,45,4,"cream"}, {40,45,1,"black"}, {46,45,1,"black"}, {50,45,2,"cream"},
    {56,45,3,"cream"}, {22,46,1,"black"}, {30,46,5,"black"}, {40,46,1,"black"}, {45,46,1,"black"}, {50,46,1,"cream"},
    {55,46,3,"cream"}, {22,47,2,"black"}, {31,47,5,"black"}, {41,47,2,"cream"}, {49,47,2,"black"}, {54,47,3,"cream"},
    {27,48,1,"cream"}, {33,48,2,"black"}, {42,48,2,"cream"}, {49,48,2,"cream"}, {53,48,3,"cream"}, {26,49,2,"black"},
    {42,49,2,"cream"}, {49,49,6,"cream"}, {27,50,4,"black"}, {31,50,3,"cream"}, {34,50,2,"black"}, {43,50,2,"cream"},
    {48,50,6,"cream"}, {60,50,3,"cream"}, {25,51,4,"cream"}, {31,51,3,"cream"}, {43,51,11,"cream"}, {58,51,3,"cream"},
    {20,52,2,"black"}, {23,52,13,"cream"}, {43,52,12,"cream"}, {57,52,3,"cream"}, {18,53,3,"black"}, {22,53,16,"cream"},
    {43,53,15,"cream"}, {16,54,6,"black"}, {22,54,17,"cream"}, {40,54,1,"black"}, {43,54,14,"cream"}, {14,55,9,"black"},
    {24,55,15,"cream"}, {39,55,4,"black"}, {43,55,13,"cream"}, {10,56,2,"cream"}, {13,56,4,"cream"}, {19,56,5,"black"},
    {26,56,12,"cream"}, {38,56,5,"black"}, {44,56,12,"cream"}, {57,56,1,"black"}, {11,57,10,"cream"}, {22,57,3,"black"},
    {26,57,11,"cream"}, {37,57,2,"black"}, {40,57,1,"cream"}, {42,57,1,"black"}, {44,57,13,"cream"}, {57,57,1,"black"},
    {59,57,2,"cream"}, {10,58,11,"cream"}, {21,58,5,"black"}, {27,58,8,"cream"}, {36,58,4,"black"}, {41,58,15,"cream"},
    {57,58,1,"black"}, {9,59,11,"cream"}, {20,59,8,"black"}, {29,59,6,"cream"}, {35,59,7,"black"}, {43,59,1,"cream"},
    {45,59,9,"cream"}, {9,60,10,"cream"}, {19,60,7,"black"}, {29,60,1,"black"}, {32,60,2,"cream"}, {34,60,10,"black"},
    {46,60,7,"cream"}, {8,61,8,"cream"}, {17,61,1,"cream"}, {18,61,5,"black"}, {24,61,5,"cream"}, {30,61,5,"black"},
    {35,61,9,"cream"}, {46,61,6,"cream"}, {8,62,9,"cream"}, {18,62,1,"black"}, {20,62,10,"cream"}, {31,62,4,"black"},
    {35,62,10,"cream"}, {46,62,5,"cream"}, {8,63,9,"cream"}, {18,63,13,"cream"}, {32,63,2,"black"}, {34,63,11,"cream"},
    {46,63,6,"cream"},
}
