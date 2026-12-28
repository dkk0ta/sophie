local _, ns = ...

-- When a reply names a real item with a known itemID, turn it into an actual clickable WoW item
-- link instead of plain text. Hand-built rather than waiting on GetItemInfo's async cache fill:
-- this is exactly how a link from another player for an item you've never seen already behaves -
-- the client resolves the real tooltip from the server on hover/click regardless of what quality
-- color the link string itself carries - so a synchronous hand-built string is safe and needs no
-- round trip. A wrong/outdated itemID just degrades to a link with the wrong tooltip, never a
-- crash or an unclickable string.
--
-- The link used to render white regardless of the item's actual quality (rare/epic/etc all looked
-- the same, unlike a normal in-game item link's color border). Root cause: GetItemQualityColor's
-- `hex` return isn't confirmed 8-digit ARGB on this client - it may come back as a bare 6-digit
-- RGB, which makes "|c" .. hex a malformed color code (WoW's |c escape needs exactly 8 hex digits)
-- and silently renders as plain/default text. Normalize both possible lengths rather than assuming
-- one, and fall back to the ITEM_QUALITY_COLORS table (same data, different accessor) if the
-- function itself isn't available on this client.
local function qualityColorHex(quality)
    local q = tonumber(quality)
    if not q then return nil end
    local okFn, _, _, _, hexFn = pcall(GetItemQualityColor, q)
    local hex = (okFn and type(hexFn) == "string") and hexFn or nil
    if not hex and type(ITEM_QUALITY_COLORS) == "table" and ITEM_QUALITY_COLORS[q] then
        hex = ITEM_QUALITY_COLORS[q].hex
    end
    if type(hex) ~= "string" then return nil end
    hex = hex:gsub("^|c", ""):gsub("^#", "")
    if #hex == 6 then return "ff" .. hex end
    if #hex == 8 then return hex end
    return nil
end

local function buildLink(id, name, quality)
    local itemId = tonumber(id)
    if not itemId or type(name) ~= "string" or name == "" then return nil end
    local colorHex = qualityColorHex(quality) or "ffffffff"
    return string.format("|c%s|Hitem:%d:0:0:0:0:0:0:0:0:0:0:0|h[%s]|h|r", colorHex, itemId, name)
end

-- Parses every [[SOPHIE_ITEM id="123" name="Item Name" quality="3"]] marker out of a reply
-- (quality is optional) and replaces each with a real hyperlink. Exposed for UI.lua's reply
-- pipeline, same spot as every other [[SOPHIE_*]] marker extraction.
function ns.ExtractItemLinkMarkers(text)
    if type(text) ~= "string" then return text end
    return (text:gsub('%[%[SOPHIE_ITEM id="(%d+)" name="([^"]*)"%s*(.-)%]%]', function(id, name, rest)
        local quality = rest:match('quality="(%d+)"')
        return buildLink(id, name, quality) or name
    end))
end

-- /sophiedebug itemlink: confirms what GetItemQualityColor/ITEM_QUALITY_COLORS actually return
-- on this client for a rare (quality 3) item, and shows the resulting color code/link - settles
-- the white-link bug by inspection instead of guessing again.
SlashCmdList.SOPHIEITEMLINKDEBUG = function()
    local okFn, r, g, b, hexFn = pcall(GetItemQualityColor, 3)
    print(string.format("|cff66ccffSophie (itemlink debug):|r GetItemQualityColor(3) ok=%s r=%s g=%s b=%s hex=%s",
        tostring(okFn), tostring(r), tostring(g), tostring(b), tostring(hexFn)))
    local tableHex = type(ITEM_QUALITY_COLORS) == "table" and ITEM_QUALITY_COLORS[3] and ITEM_QUALITY_COLORS[3].hex
    print("  ITEM_QUALITY_COLORS[3].hex = " .. tostring(tableHex))
    print("  resolved colorHex = " .. tostring(qualityColorHex(3)))
    print("  sample link: " .. (buildLink(22267, "Spellweaver's Turban", 3) or "nil"))
end
