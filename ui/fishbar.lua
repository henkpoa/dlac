--[[
    dlac/fishbar.lua -- floating fishing control bar (craftbar/helmbar's third
    sibling; docs/design/fishing-gear.md).

    A small always-available window: the on/off pill ("Set Fish Idle" -- the
    engine wears the fishing kit while idle, combat gear always wins), the
    target fish, and the resolved rod + bait with the bait count left. No
    category glyphs -- fishing is one activity; the rod's own item icon is
    the identity (itemicons -- zero new assets). Clicking the target name opens
    the floating target window (fishui.renderSearch) -- picking a fish no longer
    means a trip to the Automations panel (2026-07-27).

    Toggle: /dl fish bar  (or the button in the Automations panel).
]]--

local M = {};

local _iok, imgui = pcall(require, 'imgui');
if not _iok then return M; end
local fw = require('dlac\\feature\\fishwatch');
local _fcok, fcalc = pcall(require, 'dlac\\feature\\fishcalc');
_fcok = _fcok and type(fcalc) == 'table';
local _uok, uistyle = pcall(require, 'dlac\\ui\\uistyle');
_uok = _uok and type(uistyle) == 'table';
local _icok, icons = pcall(require, 'dlac\\ui\\itemicons');
_icok = _icok and type(icons) == 'table' and type(icons.renderIcon) == 'function';

local COL_TEXT = { 0.70, 0.70, 0.70, 1 };
local COL_DIM  = { 0.55, 0.55, 0.55, 1 };
local COL_GOLD = { 0.95, 0.85, 0.45, 1 };
local COL_GREEN = { 0.45, 0.90, 0.45, 1 };
local COL_WARN = { 1.00, 0.60, 0.30, 1 };

-- The on/off pill is craftbar's (one implementation, three bars now).
local function onOffSwitch(on, id, tipOn, tipOff)
    local ok, cb = pcall(require, 'dlac\\ui\\craftbar');
    if ok and type(cb) == 'table' and type(cb.onOffSwitch) == 'function' then
        return cb.onOffSwitch(on, id, tipOn, tipOff);
    end
    if imgui.Button((on and 'ON' or 'OFF') .. '##fbonoff_' .. id, { 46, 22 }) then return true; end
    return false;
end

-- Equippable-bag counts, ~1s cached (bait count + the dropdown lists).
local _cnt = { at = 0, v = nil };
local function bagCounts()
    if os.clock() > _cnt.at then
        _cnt.at = os.clock() + 1;
        _cnt.v = nil;
        pcall(function()
            local oc = require('dlac\\gear\\ownedcache');
            local t = oc.counts();
            if type(t) == 'table' then _cnt.v = t; end
        end);
    end
    return _cnt.v;
end
local function baitCount(id)
    if id == nil then return nil; end
    local t = bagCounts();
    return (t ~= nil) and (t[id] or 0) or nil;
end

-- A line with no printf in the way (a '%' prints as itself).
local function plainLine(color, text)
    if ImGuiCol_Text ~= nil and type(imgui.TextUnformatted) == 'function' then
        imgui.PushStyleColor(ImGuiCol_Text, color);
        imgui.TextUnformatted(tostring(text));
        imgui.PopStyleColor();
    else
        imgui.TextColored(color, (tostring(text):gsub('%%', '%%%%')));
    end
end

-- ---------------------------------------------------------------------------
-- Manual override dropdowns (Henrik, field round 5: "manual overrides beat
-- automation, every day"). Clicking the rod or bait name opens a popup of
-- what the bags actually hold; a pick PINS (fishwatch holds it until the
-- target changes or the item vanishes), AUTO hands the slot back.
-- ---------------------------------------------------------------------------
local function riskTag(v)
    if v.itemExcluded then return 'item excluded'; end
    if v.needs then return string.format('need +%d Fishing', v.needs); end
    if v.ok then return 'SAFE'; end
    if v.warning and v.snap == 0 and v.brk == 0 and v.lose == 0 then return v.warning; end
    local parts = {};
    if (v.lose or 0) > 0 then parts[#parts + 1] = string.format('lose %d%%', v.lose); end
    if (v.snap or 0) > 0 then parts[#parts + 1] = string.format('snap %d%%', v.snap); end
    if (v.brk or 0) > 0 then parts[#parts + 1] = string.format('break %d%%', v.brk); end
    return table.concat(parts, ', ');
end
local function itemName(id, fallback)
    local n = type(fw._clientName) == 'function' and fw._clientName(id) or nil;
    return n or fallback or ('item ' .. tostring(id));
end

local function rodPopup()
    if not imgui.BeginPopup('##fbrodpop') then return; end
    if imgui.Selectable('AUTO -- best rod for the target##fbrodauto') then fw.setRod(nil); end
    if imgui.IsItemHovered() then
        imgui.SetTooltip(_fcok and fcalc.db() and fcalc.db().shop
            and "Picks an owned rod that can hook the target, then minimizes risk.\nAt equal risk, Ebisu +1 comes first, then Ebisu and Lu Shang's."
            or 'Back to automatic: the server\'s own fail math picks the\nsafest owned rod (Ebisu > Lu Shang\'s > the field).');
    end
    local db = _fcok and fcalc.db() or nil;
    local counts = bagCounts();
    if db ~= nil and counts ~= nil then
        imgui.Separator();
        local ownedSet, any = {}, false;
        for id in pairs(db.rods) do
            if (counts[id] or 0) > 0 then ownedSet[id] = true; any = true; end
        end
        if not any then
            imgui.TextDisabled('no rods in your bags');
        else
            local tid = fw.getTarget();
            local f = tid ~= nil and db.fish[tid] or nil;
            if f ~= nil then
                local eff = (fw.playerFishSkill() or 0) + (fcalc.wornFishTotal ~= nil and fcalc.wornFishTotal(counts, nil, false) or 0);
                if db.shop then
                    local snap = fw.serverStatus();
                    if snap then eff = math.floor(snap.skill) + fcalc.wornFishTotal(counts, nil, false); end
                end
                for _, r in ipairs(fcalc.rodsFor(f, eff, ownedSet)) do
                    if r.owned then
                        local lbl = string.format('%s  --  %s##fbrod%d',
                            itemName(r.id, (r.rod or {}).n), riskTag(r.v), r.id);
                        if imgui.Selectable(lbl) then fw.setRod(r.id); end
                    end
                end
            else
                local rows = {};
                for id in pairs(ownedSet) do
                    rows[#rows + 1] = { id = id, rod = db.rods[id] };
                end
                table.sort(rows, function(a, b)
                    local ar = fcalc.legRank ~= nil and fcalc.legRank(a.id) or 0;
                    local br = fcalc.legRank ~= nil and fcalc.legRank(b.id) or 0;
                    if ar ~= br then return ar > br; end
                    if ((a.rod or {}).rating or 0) ~= ((b.rod or {}).rating or 0) then
                        return ((a.rod or {}).rating or 0) > ((b.rod or {}).rating or 0);
                    end
                    return ((a.rod or {}).n or '') < ((b.rod or {}).n or '');
                end);
                for _, r in ipairs(rows) do
                    if imgui.Selectable(string.format('%s##fbrod%d', itemName(r.id, (r.rod or {}).n), r.id)) then
                        fw.setRod(r.id);
                    end
                end
            end
        end
    end
    imgui.EndPopup();
end

local function baitPopup()
    if not imgui.BeginPopup('##fbbaitpop') then return; end
    local tid = fw.getTarget();
    if imgui.Selectable('AUTO -- best bait for the target##fbbaitauto') then fw.setBait(nil); end
    if imgui.IsItemHovered() then
        imgui.SetTooltip(tid ~= nil
            and 'Back to automatic: best owned bait for the target\n(an isolation-row pick stays while its stack lasts).'
            or 'Back to automatic. Without a target fish, auto equips NO bait.');
    end
    local db = _fcok and fcalc.db() or nil;
    local counts = bagCounts();
    if db ~= nil and counts ~= nil then
        imgui.Separator();
        local affine, shownAffine = {}, 0;   -- baits the target actually bites, popup top
        local any = db.curves and fcalc.anyBait(tid, fw.getRod());
        if any then imgui.TextDisabled('Item draw: any bait');
        elseif tid ~= nil then
            local choices = db.curves and fw.rankedBaits(tid, counts) or fcalc.baitsFor(tid);
            for _, e in ipairs(choices) do
                if (counts[e.id] or 0) > 0 then
                    affine[e.id] = true;
                    shownAffine = shownAffine + 1;
                    local note = e.share and string.format('%.1f%% fish share%s', e.share,
                        e.quantity > 1 and (' / 1-' .. e.quantity) or '') or ('power ' .. (e.power or 0));
                    if imgui.Selectable(string.format('%s x%d  (%s)##fbbait%d',
                            itemName(e.id, (e.bait or {}).n), counts[e.id], note, e.id)) then
                        fw.setBait(e.id);
                    end
                end
            end
        end
        local rest = {};
        for id, b in pairs(db.baits) do
            if (counts[id] or 0) > 0 and not affine[id] then
                rest[#rest + 1] = { id = id, bait = b };
            end
        end
        table.sort(rest, function(a, b) return ((a.bait or {}).n or '') < ((b.bait or {}).n or ''); end);
        if #rest > 0 and shownAffine > 0 then imgui.Separator(); end
        for _, e in ipairs(rest) do
            local warn = (tid ~= nil and not any) and '  -- target will NOT bite this' or '';
            if imgui.Selectable(string.format('%s x%d%s##fbbait%d',
                    itemName(e.id, (e.bait or {}).n), counts[e.id], warn, e.id)) then
                fw.setBait(e.id);
            end
        end
        if shownAffine == 0 and #rest == 0 then imgui.TextDisabled('no bait in your bags'); end
    end
    imgui.EndPopup();
end

local isOpen = { true };
local BAR_MIN_W = 280;

-- The fishing bar's CONTENT (no window chrome). Drawn by ui/hobbybar.lua inside the
-- one shared hobby window. (Was M.render + its own d3d_present window until the bars
-- were unified into hobbybar, ADR 0017.)
function M.renderContent(availW)
    local on = fw.isEnabled();
    local _, tname = fw.getTarget();
    local rodId, rodName = fw.getRod();
    local baitId, baitName = fw.getBait();
    -- Row 1: pill + target.
    if onOffSwitch(on, 'fishbar',
        'Fishing is on. While running, your movement set can supply speed boots.\nFishing boots return when you stop. Click to turn fishing off.',
        'Set Fish Idle: wears your best fishing kit whenever idle, until turned off.\nRod and bait follow the target fish (Gear Helpers > Fishing Gear).')
    then fw.setEnabled(not on); end
    imgui.SameLine(0, 10);
    -- The target name IS the picker (2026-07-27). Both names on row 2 have worked
    -- this way since field round 5 -- click the thing to change the thing -- while
    -- this one was a LABEL whose tooltip told you to go to the Automations panel.
    -- Now it opens the floating target window: search, rod verdicts, spots+baits.
    -- Kept gold (or dim when unset) so the row reads exactly as it did.
    local tgtPushed = false;
    if ImGuiCol_Text ~= nil then
        imgui.PushStyleColor(ImGuiCol_Text, (tname ~= nil) and COL_GOLD or COL_DIM);
        tgtPushed = true;
    end
    if imgui.SmallButton((tname ~= nil and tostring(tname) or 'no target fish') .. '##fbtgtbtn') then
        pcall(function() require('dlac\\ui\\fishui').openTarget(); end);
    end
    if tgtPushed then imgui.PopStyleColor(1); end
    if imgui.IsItemHovered() then
        imgui.SetTooltip(tname ~= nil
            and 'Target fish -- rod and bait follow it.\nClick: search, rod verdicts, spots + baits (also /dl fish find).'
            or 'No target fish. Click to search one -- rod and bait then follow it.\nWithout one you still get the gear and your best rod.');
    end
    imgui.SameLine(0, 12);
    -- The panel is still the home of everything this bar deliberately does not
    -- carry: the gear matrix, today's ventures, the guild corner.
    if imgui.SmallButton('Panel##fbpanel') then
        pcall(function()
            local g = require('dlac\\ui\\gearui');
            if type(g.openAutomation) == 'function' then g.openAutomation('fish'); end
        end);
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Open Gear Helpers > Fishing Gear: your fishing gear and where\nthe next piece comes from, rods, baits and the guild corner.');
    end
    imgui.Separator();
    -- Row 2: rod + bait, icons first (the identity); the names are BUTTONS --
    -- click for the manual-override dropdown (* marks a manual pick holding the slot).
    if _icok then icons.renderIcon(rodId, 18); end
    local rodLbl = (rodName ~= nil and tostring(rodName) or 'no rod picked')
                   .. (fw.rodPinned() and ' *' or '');
    if imgui.SmallButton(rodLbl .. '##fbrodbtn') then imgui.OpenPopup('##fbrodpop'); end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Click: pick the rod yourself. A manual pick (*) beats auto\nuntil the target changes or the rod leaves your bags.');
    end
    rodPopup();
    imgui.SameLine(0, 12);
    if _icok and baitId ~= nil then icons.renderIcon(baitId, 18); end
    local n = baitCount(baitId);
    local baitLbl = (baitName ~= nil
            and (tostring(baitName) .. (n ~= nil and (' x' .. n) or ''))
            or 'no bait')
            .. (fw.baitPinned() and ' *' or '');
    if imgui.SmallButton(baitLbl .. '##fbbaitbtn') then imgui.OpenPopup('##fbbaitpop'); end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Bait in your equippable bags -- a used-up stack re-equips\nitself; the LAST one gone auto-switches (chat line says so).\nClick: pick the bait yourself. A manual pick (*) beats auto\nwhile its stack lasts.');
    end
    baitPopup();
    -- A server that reports fishing (AscensionXI): its Fishing points and the
    -- skill in tenths, a warning while the target fish cannot bite yet, and
    -- where catches go. Same blocks and the same poll as the panel.
    local fu = nil;
    pcall(function() fu = require('dlac\\ui\\fishui'); end);
    if fu ~= nil and type(fu.packFishing) == 'function' and fu.packFishing() ~= nil then
        imgui.Separator();
        local counts = bagCounts();
        local lines = fu.serverStatusLines(fw.serverStatus(), _fcok and fcalc.wornFishTotal(counts, nil, rodId) or 0,
            fw.playerFishSkill(), fw.playerFishRank());
        for i = 1, math.min(2, #lines) do
            plainLine(i == 1 and COL_GOLD or COL_TEXT, lines[i]);
        end
        local warn = fu.targetHookWarning(counts);
        if warn ~= nil then plainLine(COL_WARN, warn); end
        if on then plainLine(COL_GREEN, 'dressed while idle'); end
        fu.renderMoveDestinations('bar');
        imgui.Dummy({ BAR_MIN_W, 1 });
        return;
    end
    -- Row 3: skill + VP breadcrumb (VP only where the pack has ventures).
    local sk = fw.playerFishSkill();
    local ventOn = true;
    if type(fw.venturesOn) == 'function' then pcall(function() ventOn = fw.venturesOn() == true; end); end
    local vp = ventOn and fw.venturePoints() or nil;
    if ventOn and (sk ~= nil or vp ~= nil) then
        imgui.TextColored(COL_DIM, string.format('skill %s   VP %s',
            sk ~= nil and tostring(sk) or '?', vp ~= nil and tostring(vp) or '?'));
    elseif sk ~= nil then
        imgui.TextColored(COL_DIM, string.format('skill %s', tostring(sk)));
    end
    if on then
        imgui.SameLine(0, 10);
        imgui.TextColored(COL_GREEN, 'dressed while idle');
    end
    imgui.Dummy({ BAR_MIN_W, 1 });   -- enforces the min width under AlwaysAutoResize
end

return M;
