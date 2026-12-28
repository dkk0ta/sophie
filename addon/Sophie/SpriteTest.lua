local _, ns = ...

-- Ported from the original Sophie build (user's own work, batch 35) - THROWAWAY DIAGNOSTIC, not a
-- real feature: pushes the same flat-color-rectangle-grid technique SpriteArt.lua's data uses to a
-- much finer, procedurally-computed grid (circle/ellipse math, not hand-typed per pixel) so the
-- shape/outline/color quality this technique can actually produce in-game is visible. NOT
-- registered in Features.lua/the roadmap, NOT in the normal load path's feature list - just
-- /sophiespritetest. No RegisterEvent, same standing caution as every other file here.
--
-- What this technique can do: smooth-ish round silhouettes (ellipse math), flat color blocking,
-- outlines, multiple palette colors - all achievable, and CreateTexture count (one per cell) is
-- cheap for WoW's UI even at a few hundred cells.
-- What it canNOT do: anti-aliased/soft edges (every cell is a hard-edged flat rectangle), and it
-- does NOT scale to hand-authoring real detailed art - the realistic path for real pixel-art
-- fidelity is a bundled texture file (.tga/.blp) read via CreateTexture(path) instead.

local GRID_W, GRID_H = 28, 26
local CELL = 5 -- on-screen pixels per grid cell

local PALETTE = {
    skin = { 1.0, 0.85, 0.25 },
    outline = { 0.05, 0.05, 0.05 },
    white = { 0.98, 0.98, 0.98 },
    pupil = { 0.05, 0.05, 0.08 },
    bill = { 0.97, 0.80, 0.55 },
}

-- Procedural, not literal per-cell data: a head ellipse, a bill ellipse (drawn after, so it can
-- overlap the head's lower edge), and two small eye circles with a pupil.
local function cellColor(col, row)
    local cx, cy, rx, ry = GRID_W / 2, GRID_H * 0.45, GRID_W * 0.42, GRID_H * 0.44
    local dx, dy = (col - cx) / rx, (row - cy) / ry
    local headDist = dx * dx + dy * dy

    local bcx, bcy, brx, bry = GRID_W / 2, GRID_H * 0.74, GRID_W * 0.3, GRID_H * 0.18
    local bdx, bdy = (col - bcx) / brx, (row - bcy) / bry
    local billDist = bdx * bdx + bdy * bdy

    local eyeR = GRID_W * 0.07
    for _, ex in ipairs({ cx - GRID_W * 0.18, cx + GRID_W * 0.18 }) do
        local ey = cy - GRID_H * 0.05
        local edx, edy = col - ex, row - ey
        local eyeDistSq = edx * edx + edy * edy
        if eyeDistSq <= eyeR * eyeR then
            local pr = eyeR * 0.45
            if eyeDistSq <= pr * pr then return PALETTE.pupil end
            return PALETTE.white
        end
    end

    if billDist <= 1 then
        if billDist > 0.82 then return PALETTE.outline end
        return PALETTE.bill
    end
    if headDist <= 1 then
        if headDist > 0.88 then return PALETTE.outline end
        return PALETTE.skin
    end
    return nil -- transparent: draw nothing for this cell
end

local function pixelRect(parent, x, y, w, h, color)
    local tex = parent:CreateTexture(nil, "ARTWORK")
    tex:SetTexture("Interface\\Buttons\\WHITE8x8")
    tex:SetVertexColor(color[1], color[2], color[3], 1)
    tex:SetSize(w, h)
    tex:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -y)
    return tex
end

local frame

local function buildTestSprite()
    frame = CreateFrame("Frame", "SophieSpriteTestFrame", UIParent, "BackdropTemplate")
    frame:SetSize(GRID_W * CELL + 10, GRID_H * CELL + 10)
    frame:SetPoint("CENTER", UIParent, "CENTER", 0, 100)
    frame:SetFrameStrata("HIGH")
    frame:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8" })
    frame:SetBackdropColor(0.5, 0.5, 0.5, 0.3)
    frame:SetMovable(true); frame:EnableMouse(true); frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", function(self) self:StartMoving() end)
    frame:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)

    local count = 0
    for row = 0, GRID_H - 1 do
        for col = 0, GRID_W - 1 do
            local color = cellColor(col, row)
            if color then
                pixelRect(frame, 5 + col * CELL, 5 + row * CELL, CELL, CELL, color)
                count = count + 1
            end
        end
    end
    print(string.format(
        "|cff66ccffSophie (sprite test):|r %d rectangles drawn (%dx%d grid, %dpx cells, %dx%d on screen). "
        .. "Drag to move. /sophiespritetest again to hide.",
        count, GRID_W, GRID_H, CELL, GRID_W * CELL, GRID_H * CELL))
end

SLASH_SOPHIESPRITETEST1 = "/sophiespritetest"
SlashCmdList.SOPHIESPRITETEST = function()
    if frame then
        frame:Hide()
        frame = nil
        print("|cff66ccffSophie (sprite test):|r hidden.")
        return
    end
    local ok, err = pcall(buildTestSprite)
    if not ok then print("|cff66ccffSophie (sprite test) ERROR:|r " .. tostring(err)) end
end
