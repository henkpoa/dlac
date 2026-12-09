--[[
    ascensionxi/rdmgauge/draw -- the Red Mage blade gauge's art, drawn with
    the imgui draw list (no textures to ship). draw.panel(dl, u32, x, y,
    scale, view, measure) paints one gauge whose top-left corner is (x, y);
    draw.size(scale) is the box it fills, which init.lua reserves with a
    Dummy. draw.tooltip(view) is the hover text.

    Two boxes, one above the other:

      The blade   row 1: what the sword holds. A skillchain Skyward Edge
                  gathered (a sword inside a turning ring in the chain's
                  colours, and a gold sword, gold ring and gold name once
                  Chain Blade is on it), or the element of the nuke cast on yourself (a
                  sword on a glow in that element's colour), with the seconds
                  it still waits and a bar that runs out with them.
                  row 2: Enspell III, with its element, the level of the
                  chain it was made from, and a bar for the time it has left.
      In the air  the skillchain Skyward Edge would gather now, with the
                  seconds it stays gatherable. The ability cannot be used
                  while this box is empty.

    An empty row shows its greyed title and nothing else.

    The panel has no fixed width. Text does not scale with the gauge and
    every client has its own font, so the panel is as wide as the longest
    label and the longest time it can ever show, measured in the font in use
    (draw.width). A label and its time can then never run into each other.

    Text is pure (draw.text) and so is the geometry (draw.width, draw.layout,
    draw.swordPoints), so the suite checks both without imgui; painting goes
    through the dl handed in.
]]--

local M = {};

local PI = math.pi;

-- Base layout at scale 1. The width comes from the text (draw.width).
M.MIN_W, M.H = 150, 106;
M.MAIN_H = 70;         -- the blade box
M.GAP = 6;             -- between the two boxes
local ICON_X = 22;
local TEXT_X = 42;
local RIGHT_PAD = 10;
local TEXT_GAP = 12;   -- pixels between a label and its time
local ROWS = {
    blade   = { y = 6,  icon = 19, bar = 27, r = 12 },
    enspell = { y = 38, icon = 51, bar = 59, r = 10 },
    gather  = { y = 80, icon = 91, bar = 99, r = 9 },
};
local BAR_H = 4;

-- Elements 1-8 as the game numbers them.
M.ELEMENT = {
    { name = 'Fire',    colour = { 1.00, 0.38, 0.22 } },
    { name = 'Ice',     colour = { 0.56, 0.86, 1.00 } },
    { name = 'Wind',    colour = { 0.46, 0.90, 0.52 } },
    { name = 'Earth',   colour = { 0.88, 0.72, 0.36 } },
    { name = 'Thunder', colour = { 0.80, 0.52, 1.00 } },
    { name = 'Water',   colour = { 0.34, 0.56, 1.00 } },
    { name = 'Light',   colour = { 1.00, 0.96, 0.78 } },
    { name = 'Dark',    colour = { 0.62, 0.42, 0.82 } },
};
M.ENSPELL = { 'Enfire', 'Enblizzard', 'Enaero', 'Enstone', 'Enthunder', 'Enwater' };

-- Skillchains 1-16 as the game numbers them: the name, and the two elements
-- that colour the ring (the same twice for a level 1 chain).
M.CHAIN = {
    { name = 'Transfixion',   a = 7, b = 7 },
    { name = 'Compression',   a = 8, b = 8 },
    { name = 'Liquefaction',  a = 1, b = 1 },
    { name = 'Scission',      a = 4, b = 4 },
    { name = 'Reverberation', a = 6, b = 6 },
    { name = 'Detonation',    a = 3, b = 3 },
    { name = 'Induration',    a = 2, b = 2 },
    { name = 'Impaction',     a = 5, b = 5 },
    { name = 'Gravitation',   a = 8, b = 4 },
    { name = 'Distortion',    a = 6, b = 2 },
    { name = 'Fusion',        a = 1, b = 7 },
    { name = 'Fragmentation', a = 3, b = 5 },
    { name = 'Light',         a = 7, b = 1 },
    { name = 'Darkness',      a = 8, b = 2 },
    { name = 'Light',         a = 7, b = 5 },
    { name = 'Darkness',      a = 8, b = 6 },
};

local WHITE, GREY, STEEL = { 1, 1, 1 }, { 0.46, 0.48, 0.54 }, { 0.86, 0.89, 0.95 };
local GOLD = { 1.00, 0.82, 0.30 };
local BG, TRACK = { 0.05, 0.06, 0.10, 0.74 }, { 0.16, 0.18, 0.24, 0.95 };
local EDGE = { 0.86, 0.36, 0.44 };   -- Red Mage's frame

-- Text size when no measure is handed in: about the game font's.
local function guessSize(text) return #tostring(text) * 7, 14; end

-- Every label a row can show, at its longest.
function M.longestLabels()
    local out = { 'Blade', 'Enspell III', 'In the air' };
    for _, chain in ipairs(M.CHAIN) do out[#out + 1] = chain.name .. ' Lv 4'; end
    for i = 1, #M.ENSPELL do
        out[#out + 1] = M.ELEMENT[i].name .. ' charge Lv 4';
        out[#out + 1] = M.ENSPELL[i] .. ' III Lv 4';
    end
    return out;
end

-- The panel's width in pixels at `scale`: the icon, the longest label, a
-- gap and the longest time, in the font `measure` sizes text in.
local widths = {};
function M.width(scale, measure)
    scale = scale or 1;
    measure = measure or guessSize;
    local key = string.format('%.2f:%d', scale, math.floor((measure('Fragmentation Lv 4 10:00'))));
    if widths[key] ~= nil then return widths[key]; end
    local label = 0;
    for _, text in ipairs(M.longestLabels()) do label = math.max(label, (measure(text))); end
    local time = math.max((measure('10:00')), (measure('59s')));
    local w = math.ceil((TEXT_X + RIGHT_PAD) * scale + label + TEXT_GAP + time);
    w = math.max(w, math.floor(M.MIN_W * scale + 0.5));
    widths[key] = w;
    return w;
end

function M.size(scale, measure)
    scale = scale or 1;
    return M.width(scale, measure), math.floor(M.H * scale + 0.5);
end

-- The two boxes, each row's icon centre, text origin and bar, and the x the
-- times end at, in pixels from the panel's top-left, for a panel `w` pixels
-- wide at `scale`.
function M.layout(scale, w)
    scale = scale or 1;
    w = w or M.width(scale);
    local L = {
        main  = { 0, 0, w, M.MAIN_H * scale },
        air   = { 0, (M.MAIN_H + M.GAP) * scale, w, M.H * scale },
        right = w - RIGHT_PAD * scale,
        rows  = {},
    };
    for name, row in pairs(ROWS) do
        L.rows[name] = {
            icon = { ICON_X * scale, row.icon * scale },
            r    = row.r * scale,
            text = { TEXT_X * scale, row.y * scale },
            bar  = { TEXT_X * scale, row.bar * scale, L.right, (row.bar + BAR_H) * scale },
        };
    end
    return L;
end

-- ---------------------------------------------------------------------------
-- Text (pure)
-- ---------------------------------------------------------------------------

-- 42 -> "42s", 522 -> "8:42".
function M.clock(seconds)
    seconds = math.max(0, math.ceil(seconds or 0));
    if seconds < 60 then return string.format('%ds', seconds); end
    return string.format('%d:%02d', math.floor(seconds / 60), seconds % 60);
end

local function chainName(id) local c = M.CHAIN[id]; return c and c.name or '?'; end
local function elementName(id) local e = M.ELEMENT[id]; return e and e.name or '?'; end

-- What each row says: { label, right, lit, gold }. An empty row is its
-- greyed title: grey already says "nothing here" (owner, 2026-12-10). A
-- held chain with Chain Blade on it is gold.
function M.text(v)
    local out = {};
    local b = v.blade;
    if b == nil then
        out.blade = { label = 'Blade', right = '', lit = false };
    elseif b.chain ~= nil then
        out.blade = { label = string.format('%s Lv %d', chainName(b.chain), b.level or 0),
                      right = M.clock(b.left), lit = true, gold = b.armed == true };
    else
        out.blade = { label = string.format('%s charge Lv %d', elementName(b.element), b.level or 0),
                      right = M.clock(b.left), lit = true };
    end
    local e = v.enspell;
    if e == nil then
        out.enspell = { label = 'Enspell III', right = '', lit = false };
    else
        out.enspell = { label = string.format('%s III Lv %d', M.ENSPELL[e.element] or 'Enspell', e.level or 0),
                        right = M.clock(e.left), lit = true };
    end
    local g = v.gather;
    if g == nil then
        out.gather = { label = 'In the air', right = '', lit = false };
    else
        out.gather = { label = string.format('%s Lv %d', chainName(g.chain), g.level or 0),
                       right = M.clock(g.left), lit = true };
    end
    return out;
end

-- ---------------------------------------------------------------------------
-- Geometry (pure)
-- ---------------------------------------------------------------------------

-- Local axes of a sword lying along `angle` (u toward the tip, v across).
local function axis(cx, cy, angle)
    local ca, sa = math.cos(angle), math.sin(angle);
    return function(u, v) return { cx + u * ca - v * sa, cy + u * sa + v * ca }; end
end

-- A sword's blade centred on (cx, cy), pointing up and to the right, `r` its
-- half length: from the crossguard to the point. Convex.
function M.swordPoints(cx, cy, r)
    local at = axis(cx, cy, -PI / 4);
    local len, w = r * 2, r * 0.16;
    local u0, tip = -len * 0.14, len * 0.5;
    return { at(u0, -w), at(tip - w * 2, -w), at(tip, 0), at(tip - w * 2, w), at(u0, w) };
end

-- ---------------------------------------------------------------------------
-- Painting
-- ---------------------------------------------------------------------------

local function rgba(c, a) return { c[1], c[2], c[3], a or c[4] or 1 }; end

local function mix(a, b, t)
    return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t };
end

-- The painter: imgui's draw list behind a tiny surface, so the art code
-- reads as shapes and the binding quirks stay here (pldgauge/draw.lua).
local function painter(dl, u32)
    local P = {};
    local usePath = nil;
    function P.poly(pts, c)
        local col = u32(c);
        if usePath ~= false then
            local ok = pcall(function()
                dl:PathClear();
                for i = 1, #pts do dl:PathLineTo(pts[i]); end
                dl:PathFillConvex(col);
            end);
            if ok then usePath = true; return; end
            usePath = false;
            pcall(function() dl:PathClear(); end);
        end
        local cx, cy = 0, 0;
        for i = 1, #pts do cx, cy = cx + pts[i][1], cy + pts[i][2]; end
        local mid = { cx / #pts, cy / #pts };
        for i = 1, #pts do
            local a, b = pts[i], pts[(i % #pts) + 1];
            pcall(function() dl:AddTriangleFilled(mid, a, b, col); end);
        end
    end
    function P.circle(x, y, r, c, seg)
        pcall(function() dl:AddCircleFilled({ x, y }, r, u32(c), seg or 24); end);
    end
    function P.ring(x, y, r, c, th, seg)
        pcall(function() dl:AddCircle({ x, y }, r, u32(c), seg or 32, th or 1); end);
    end
    function P.line(x1, y1, x2, y2, c, th)
        pcall(function() dl:AddLine({ x1, y1 }, { x2, y2 }, u32(c), th or 1); end);
    end
    function P.rect(x1, y1, x2, y2, c, rounding)
        pcall(function() dl:AddRectFilled({ x1, y1 }, { x2, y2 }, u32(c), rounding or 0); end);
    end
    function P.frame(x1, y1, x2, y2, c, rounding, th)
        pcall(function() dl:AddRect({ x1, y1 }, { x2, y2 }, u32(c), rounding or 0, 0, th or 1); end);
    end
    function P.text(x, y, c, s)
        pcall(function() dl:AddText({ x, y }, u32(c), s); end);
    end
    return P;
end

-- Soft glow: concentric discs, faint at the rim.
local function glow(P, x, y, r, c, a)
    for k = 4, 1, -1 do
        P.circle(x, y, r * (0.45 + 0.14 * k), rgba(c, a * (0.22 + 0.10 * (4 - k)) / 1.6), 28);
    end
end

-- An arc from angle a0 to a1 as short lines.
local function arc(P, x, y, r, a0, a1, c, th)
    local steps = math.max(3, math.floor(math.abs(a1 - a0) / (PI / 12)));
    for k = 0, steps - 1 do
        local p0 = a0 + (a1 - a0) * k / steps;
        local p1 = a0 + (a1 - a0) * (k + 1) / steps;
        P.line(x + math.cos(p0) * r, y + math.sin(p0) * r, x + math.cos(p1) * r, y + math.sin(p1) * r, c, th);
    end
end

-- A skillchain's turning ring: two arcs in its two colours, chasing each
-- other. `spin` is the turn in radians.
function M.chainRing(P, x, y, r, chain, alpha, spin, th)
    local c = M.CHAIN[chain];
    if c == nil then return; end
    local a, b = M.ELEMENT[c.a].colour, M.ELEMENT[c.b].colour;
    arc(P, x, y, r, spin, spin + PI * 0.82, rgba(a, alpha), th);
    arc(P, x, y, r, spin + PI, spin + PI * 1.82, rgba(b, alpha), th);
end

-- One sword, tip up and to the right. `tint` colours the blade (steel when
-- nil); unlit draws it grey and faint.
function M.sword(P, x, y, r, tint, alpha, lit)
    local at = axis(x, y, -PI / 4);
    local len = r * 2;
    local steel = lit and (tint and mix(STEEL, tint, 0.45) or STEEL) or mix(STEEL, GREY, 0.7);
    local gold = lit and GOLD or mix(GOLD, GREY, 0.7);
    P.poly(M.swordPoints(x, y, r), rgba(steel, alpha));
    local g, t = len * 0.17, len * 0.04;
    local u0 = -len * 0.14;
    P.poly({ at(u0 - t, -g), at(u0 + t, -g), at(u0 + t, g), at(u0 - t, g) }, rgba(gold, alpha));
    local gw = len * 0.035;
    P.poly({ at(-len * 0.38, -gw), at(u0, -gw), at(u0, gw), at(-len * 0.38, gw) },
        rgba(mix(gold, { 0.35, 0.20, 0.10 }, 0.55), alpha));
    local pm = at(-len * 0.42, 0);
    P.circle(pm[1], pm[2], math.max(1.2, len * 0.05), rgba(gold, alpha), 12);
end

-- A bar that runs out: the track, the part left, and a bright end.
local function bar(P, x1, y1, x2, y2, fraction, colour, s)
    P.rect(x1, y1, x2, y2, TRACK, 2 * s);
    if fraction ~= nil and fraction > 0 then
        local xe = x1 + (x2 - x1) * math.min(1, fraction);
        P.rect(x1, y1, xe, y2, rgba(colour, 0.95), 2 * s);
        P.rect(math.max(x1, xe - 2 * s), y1, xe, y2, rgba(WHITE, 0.75), 1 * s);
    end
end

-- The moment a part appears: an expanding ring.
local function flash(P, x, y, r, colour, f, s)
    if f == nil then return; end
    P.ring(x, y, r + 9 * f * s, rgba(colour, 0.9 * (1 - f)), 2.2 * s, 32);
    glow(P, x, y, r + 5 * f * s, WHITE, 0.5 * (1 - f));
end

local function chainColour(chain)
    local c = M.CHAIN[chain];
    return c and M.ELEMENT[c.a].colour or GREY;
end

-- One row's text: the label on the left, the time ending at `right`.
local function rowText(P, x0, y0, right, row, t, measure)
    local colour = t.lit and (t.gold and GOLD or WHITE) or GREY;
    P.text(x0 + row.text[1], y0 + row.text[2], rgba(colour, t.lit and 1 or 0.85), t.label);
    if t.right ~= '' then
        local tw = measure(t.right);
        P.text(x0 + right - tw, y0 + row.text[2], rgba(WHITE, 0.9), t.right);
    end
end

-- One whole gauge. `u32` turns {r,g,b,a} into the draw list's colour;
-- `measure(text) -> w, h` sizes text in the real font (imgui.CalcTextSize),
-- because the font does not scale with the gauge.
function M.panel(dl, u32, x0, y0, s, v, measure)
    measure = measure or guessSize;
    local P = painter(dl, u32);
    local L = M.layout(s, M.width(s, measure));
    local text = M.text(v);
    local now = v.now or 0;
    local spin = now * 1.6;

    local function box(b, edgeAlpha)
        P.rect(x0 + b[1], y0 + b[2], x0 + b[3], y0 + b[4], BG, 8 * s);
        P.frame(x0 + b[1], y0 + b[2], x0 + b[3], y0 + b[4], rgba(EDGE, edgeAlpha), 8 * s, 1);
    end
    local function barOf(row, fraction, colour)
        local b = row.bar;
        bar(P, x0 + b[1], y0 + b[2], x0 + b[3], y0 + b[4], fraction, colour, s);
    end

    box(L.main, 0.45);

    -- Row 1: what the blade holds.
    local row = L.rows.blade;
    local ix, iy, r = x0 + row.icon[1], y0 + row.icon[2], row.r;
    local b = v.blade;
    if b == nil then
        M.sword(P, ix, iy, r, nil, 0.5, false);
        barOf(row, nil, GREY);
    elseif b.chain ~= nil then
        local colour = chainColour(b.chain);
        glow(P, ix, iy, r * 1.2, colour, 0.28);
        M.chainRing(P, ix, iy, r * 1.25, b.chain, 0.95, spin, 2.2 * s);
        if b.armed then
            P.ring(ix, iy, r * 1.55, rgba(GOLD, 0.9), 1.6 * s, 32);
        end
        M.sword(P, ix, iy, r * 0.9, b.armed and GOLD or nil, 1, true);
        flash(P, ix, iy, r * 1.25, colour, b.flash, s);
        barOf(row, b.fraction, colour);
    else
        local colour = (M.ELEMENT[b.element] or {}).colour or GREY;
        local beat = 0.85 + 0.15 * math.sin(now * 5);
        glow(P, ix, iy, r * 1.45 * beat, colour, 0.6);
        M.sword(P, ix, iy, r, colour, 1, true);
        flash(P, ix, iy, r * 1.25, colour, b.flash, s);
        barOf(row, b.fraction, colour);
    end
    rowText(P, x0, y0, L.right, row, text.blade, measure);

    -- Row 2: Enspell III.
    row = L.rows.enspell;
    ix, iy, r = x0 + row.icon[1], y0 + row.icon[2], row.r;
    local e = v.enspell;
    if e == nil then
        P.ring(ix, iy, r, rgba(GREY, 0.45), 1.2 * s, 28);
        barOf(row, nil, GREY);
    else
        local colour = (M.ELEMENT[e.element] or {}).colour or GREY;
        glow(P, ix, iy, r * 1.3, colour, 0.5);
        P.ring(ix, iy, r, rgba(colour, 0.95), 1.6 * s, 28);
        M.sword(P, ix, iy, r * 0.8, colour, 1, true);
        flash(P, ix, iy, r, colour, e.flash, s);
        barOf(row, e.fraction, colour);
    end
    rowText(P, x0, y0, L.right, row, text.enspell, measure);

    -- The second box: what Skyward Edge would gather now.
    local g = v.gather;
    box(L.air, g ~= nil and 0.75 or 0.3);
    row = L.rows.gather;
    ix, iy, r = x0 + row.icon[1], y0 + row.icon[2], row.r;
    if g == nil then
        P.ring(ix, iy, r, rgba(GREY, 0.4), 1.2 * s, 28);
        barOf(row, nil, GREY);
    else
        local colour = chainColour(g.chain);
        glow(P, ix, iy, r * 1.2, colour, 0.35);
        M.chainRing(P, ix, iy, r, g.chain, 0.95, -spin, 2.2 * s);
        M.chainRing(P, ix, iy, r * 0.55, g.chain, 0.8, spin * 1.4, 1.6 * s);
        flash(P, ix, iy, r, colour, g.flash, s);
        barOf(row, g.fraction, colour);
    end
    rowText(P, x0, y0, L.right, row, text.gather, measure);
end

-- ---------------------------------------------------------------------------
-- Hover text
-- ---------------------------------------------------------------------------

function M.tooltip(v)
    local lines = {};
    local b = v.blade;
    if b == nil then
        lines[#lines + 1] = 'Your blade holds nothing.';
    elseif b.chain ~= nil then
        lines[#lines + 1] = string.format('Holding %s (level %d) for %s.', chainName(b.chain), b.level or 0, M.clock(b.left));
        if b.armed then
            lines[#lines + 1] = 'Chain Blade is on it: your next weapon skill takes the piece of it that closes a higher skillchain.';
        else
            lines[#lines + 1] = 'Chain Blade readies it for a weapon skill, or cast a matching nuke on yourself.';
        end
    else
        lines[#lines + 1] = string.format('Charged with %s%s (level %d) for %s.', elementName(b.element),
            b.spell and (', ' .. b.spell) or '', b.level or 0, M.clock(b.left));
        lines[#lines + 1] = 'Spellblade makes Enspell III, or close a matching skillchain for a Bladeburst.';
    end
    local e = v.enspell;
    if e ~= nil then
        lines[#lines + 1] = string.format('%s III (level %d): %s left.', M.ENSPELL[e.element] or 'Enspell', e.level or 0, M.clock(e.left));
    else
        lines[#lines + 1] = 'No Enspell III.';
    end
    local g = v.gather;
    if g ~= nil then
        lines[#lines + 1] = string.format('Skyward Edge would gather %s (level %d). %s left.', chainName(g.chain), g.level or 0, M.clock(g.left));
    else
        lines[#lines + 1] = 'No skillchain to gather: Skyward Edge cannot be used.';
    end
    return table.concat(lines, '\n');
end

return M;
