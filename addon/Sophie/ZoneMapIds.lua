local _, ns = ...

-- Zone name -> Blizzard's numeric uiMapID, used by the direction-arrow/waypoint system (ask
-- Sophie "point me to X", DirectionArrow.lua). Built only from live, in-game-verified readings
-- (/sophiewhereami or /sophiemapid), never guessed from an external wiki/guide - a wrong
-- ID silently points the player at the wrong map.
--
-- The key insight that makes this scale: uiMapID is per ZONE, not per point. Verifying one spot
-- anywhere inside a zone confirms its ID for every point inside that zone forever.
--
-- ZoneMapAutoDiscovery.lua fills this table in automatically the first time the player enters a
-- zone (same real C_Map API, just run on a timer instead of typed by hand) - manually running
-- /sophiewhereami is not required, this file just stays the hand-verified seed plus whatever's
-- been auto-discovered since.
ns.ZONE_MAP_IDS = {
    ["Duskwood"] = 1431, -- verified near Darkshire
}
