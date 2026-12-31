--[[
    dlac/syncflags.lua

    Gear auto-sync + UI-flag persistence, extracted from gearui (the LuaJIT
    200-local chunk cap). Two jobs that share one flags file:

    * auto-sync -- keep gear.lua current: a quiet add-only scan ~2s after a job
      change (the LAC profile reload) and ~5s after the LAST inventory-changing
      packet (debounced, so zone-in floods run one scan). Toggle: /dl autosync.
    * ui-flags -- debug / autosync / view_ids / auto-build-on-import / gear
      warnings / auto-build-with-stored-gear / "Build as lv.75" / teleport-button
      state survive reloads via <char>\dlac\uiflags.lua.

    The module OWNS the flag state (sf.flags.debug / sf.flags.autosync /
    sf.flags.viewids / sf.flags.autobuildimport / sf.flags.gearwarn /
    sf.flags.buildstored);
    gearui's /dl handler and header buttons read/write those fields directly.
    gearui keeps the actual Ashita event hooks and calls sf.loadUiFlags /
    sf.tick / sf.invDirty from them -- hook ORDER is load-bearing (loadUiFlags
    swaps the real <char> gear.lua in BEFORE the first sync can run; see below).

    Deps arrive once via sf.configure{} (the profilesets.configure precedent):
        charBase, writeFileText, callImport, refreshGear, rescanAutogear, ui
]]--

local sf = {};

local cmdq = require("dlac\\lib\\cmdqueue");
local function try(name)
    local ok, m = pcall(require, name);
    return (ok and type(m) == 'table') and m or nil;
end
local optim = try("dlac\\gear\\gearoptim");
local print = (function()
    local m = try('dlac\\chatfmt');
    return (m ~= nil and type(m.print) == 'function') and m.print or print;
end)();

-- Defaults stay debug=false / autosync=true; a /dl command or checkbox updates
-- the field AND re-saves, and wins over the on-disk value.
-- viewids (/dl view_ids): append the item id + appearance model id to every
-- equipment hover tooltip -- the two numbers you need when reasoning about a
-- lockstyle (the look is the MODEL id, not the item id).
-- autobuildimport (/dl autobuildimport, 2026-07-27): a weights-bearing job
-- import re-solves every weighted set from the IMPORTER's own gear the moment
-- it lands (gearui's afterImport hook). That is right when the sets arrived as
-- the EMPTY shells an export ships by default -- and wrong when the exporter
-- ticked "Set equipment" and the gear travelled on purpose, because the
-- re-solve overwrites exactly what was sent. Field report 2026-07-27 (a
-- friend of Henrik's, round-tripping his own profiles to compare them):
-- "I'm importing dlac how I want them, and it's just changing it every time."
-- Default true = the long-standing behavior; false makes an import land
-- verbatim and leaves the re-solve to Auto-Build All on the Sets tab.
-- gearwarn (/dl gearwarn, 2026-08-01): the chat half of the trigger-gear audit
-- -- "set X uses Y -- it is in Mog Safe, please retrieve if needed". It rides
-- the auto-sync cadence, so it is the one Setting that can speak on its own;
-- off silences the automatic report only (the Triggers tab's Gear warnings
-- section and /dl gearcheck still answer when asked). Default true.
-- buildstored (/dl buildstored, 2026-08-01): may Auto-build PLAN around gear that
-- is Owned but not Available -- parked in the Mog Safe, a Locker, a Satchel
-- (CONTEXT.md "Owned vs Available")? Default true: that is the long-standing
-- behavior and the right one for building a set you mean to wear later, because a
-- set is a plan (ADR 0006) and a stored piece can be retrieved. Off narrows
-- Auto-build's candidate pools to what you could equip right now (Inventory + the
-- 8 Mog Wardrobes) -- for the player who builds in the field and wants an answer
-- that is wearable on the spot. It narrows the POOL and nothing else: no set is
-- rewritten, and the manual + Add picker still offers everything you own.
sf.flags = { debug = false, autosync = true, viewids = false, autobuildimport = true,
             gearwarn = true, buildstored = true };

local D = nil;   -- deps from gearui; sync/persistence no-op until configured
sf.configure = function(deps)
    if type(deps) == 'table' then D = deps; end
end

local _syncedJob, _syncDueFrame = nil, nil;
local _invSyncAt = nil;   -- debounced: ~5s after the LAST inventory-changing packet
local _flagsLoaded = false;
local _repairReloadPending = false;

sf.repairGear = function()
    if D == nil or _repairReloadPending or type(D.callImport) ~= 'function' then return 0; end
    if type(D.hasUnsavedGearEdits) == 'function' and D.hasUnsavedGearEdits() then
        print('[dlac] commit or discard your pending set edits before using Repair gear data.');
        return 0;
    end
    local repaired = D.callImport('repairCatalog');
    if type(repaired) == 'number' and repaired > 0 then
        _repairReloadPending = true;
        cmdq.issue('/addon reload dlac');
        return repaired;
    end
    return 0;
end

-- The native data home, or nothing. The `D.charBase() .. 'dlac\\'` fallback that
-- used to sit here died with gearui's twin on 2026-07-27: it was unreachable
-- (dataDir and charBase go nil together -- NE30) and its only possible effect
-- was to write a dlac-owned file into the read-only import tree. nil = not
-- logged in yet; the caller retries next frame, which is what it always did.
local function uiFlagsPath()
    if type(D.dataDir) ~= 'function' then return nil; end
    local d = D.dataDir();
    return d and (d .. 'uiflags.lua') or nil;
end

sf.saveUiFlags = function()
    if D == nil then return; end
    local p = uiFlagsPath(); if p == nil then return; end   -- pre-login: can't persist yet
    _flagsLoaded = true;                                    -- command is now authoritative
    pcall(function()
        local ui = D.ui;
        -- "Build as lv.75": default ON; an UNTICK is remembered across reloads
        -- (Henrik's 2026-07-17 morning revision of the session-only ruling).
        local bm = optim ~= nil and (optim.buildAtMaxLevel == true) or false;
        local tpx, tpy = 0, 0;
        if type(ui._tpPos) == 'table' then
            tpx, tpy = tonumber(ui._tpPos[1]) or 0, tonumber(ui._tpPos[2]) or 0;
        end
        -- The Teleports MENU's dragged spot (2026-08-10) -- distinct from the
        -- floating BUTTON's tray above. 0,0 = never dragged / reset: the menu
        -- opens beside the click (the loader skips it, same rule as tpx/tpy).
        local tmx, tmy = 0, 0;
        if type(ui._tpMenuPos) == 'table' then
            tmx, tmy = tonumber(ui._tpMenuPos[1]) or 0, tonumber(ui._tpMenuPos[2]) or 0;
        end
        local gfx, gfy = 0, 0;
        if type(ui._gfPos) == 'table' then
            gfx, gfy = tonumber(ui._gfPos[1]) or 0, tonumber(ui._gfPos[2]) or 0;
        end
        -- The equipment viewer's PIN MENU (2026-11-15): an OFFSET from the click
        -- that opened it, so it can be negative. 0,0 = never dragged / reset.
        local pmx, pmy = 0, 0;
        if type(ui._gfMenuOff) == 'table' then
            pmx, pmy = tonumber(ui._gfMenuOff[1]) or 0, tonumber(ui._gfMenuOff[2]) or 0;
        end
        -- The idle-hobby badge (ui/idlefloat.lua) remembers only WHERE it sat --
        -- its visibility is driven by which hobby is armed, not a stored flag.
        local ifx, ify = 0, 0;
        if type(ui._idlePos) == 'table' then
            ifx, ify = tonumber(ui._idlePos[1]) or 0, tonumber(ui._idlePos[2]) or 0;
        end
        -- "Open the dlac window" (Menu > Settings): the one Setting that is a STRING,
        -- not a boolean -- never / login / job. %q quotes and escapes it, so a
        -- hand-edited garbage value still parses (and reads back as 'never', the
        -- conservative end: a window that pops up uninvited is the surprising failure).
        local openui = tostring(ui._openMode or 'never');
        -- "Show all" became a Setting when it moved out of the header, so it is
        -- remembered now like every other one.
        local showall = (type(ui.showAll) == 'table' and ui.showAll[1] == true);
        -- The character's feature flips (lib\featuregate -- Menu > Settings >
        -- Features): two csv token lists, explicit ONs and explicit OFFs.
        -- Empty strings when the character never flipped anything, which is
        -- also what every uiflags.lua written before 2026-08-26 reads as.
        local fOn, fOff = '', '';
        pcall(function() fOn, fOff = require('dlac\\lib\\featuregate').export(); end);
        -- The UI scale (ui\uiscale, AXI-24): the player's SAVED choice, which
        -- an Ashita that cannot honour it still keeps for the day it can.
        local uisc = 1.0;
        pcall(function() uisc = require('dlac\\ui\\uiscale').saved(); end);
        -- Controller navigation (feature\padnav, AXI-119): on/off and the
        -- captured buttons, as one token string the module reads back.
        local pad = '';
        pcall(function() pad = require('dlac\\feature\\padnav').export(); end);
        D.writeFileText(p, string.format('return { debug = %s, autosync = %s, viewids = %s, buildmax = %s, tgmon = %s, arbmon = %s, tpfloat = %s, tpx = %d, tpy = %d, tmx = %d, tmy = %d, gearfloat = %s, gfx = %d, gfy = %d, gfscale = %.2f, gftransparency = %.2f, pmx = %d, pmy = %d, ifx = %d, ify = %d, modevertical = %s, mfx = %d, mfy = %d, openui = %q, showall = %s, autobuildimport = %s, gearwarn = %s, buildstored = %s, featson = %q, featsoff = %q, uiscale = %.2f, padnav = %q }\n',
            tostring(sf.flags.debug), tostring(sf.flags.autosync), tostring(sf.flags.viewids), tostring(bm),
            tostring(ui._tgMon == true),
            tostring(ui._arbMon == true),
            tostring(ui._tpFloat == true), tpx, tpy, tmx, tmy,
            tostring(ui._gearFloat == true), gfx, gfy,
            tonumber(ui._gfScale) or 1.0, tonumber(ui._gfTransparency) or 0, pmx, pmy, ifx, ify,
            tostring(ui._modeVertical ~= false), ui._modePos and ui._modePos[1] or -1, ui._modePos and ui._modePos[2] or -1,
            openui, tostring(showall), tostring(sf.flags.autobuildimport ~= false),
            tostring(sf.flags.gearwarn ~= false),
            tostring(sf.flags.buildstored ~= false),
            tostring(fOn), tostring(fOff), tonumber(uisc) or 1.0, tostring(pad)));
    end);
end

sf.loadUiFlags = function()
    if _flagsLoaded or D == nil then return; end
    local p = uiFlagsPath(); if p == nil then return; end   -- pre-login: retry next frame
    _flagsLoaded = true;
    -- Repair before any import compares against the saved library, even when
    -- auto-import is disabled. One reload applies repaired active-set objects;
    -- the next load is a no-op because the persisted metadata now matches.
    if sf.repairGear() > 0 then return; end
    -- First frame the character is known -- also the moment to swap the REAL gear.lua in.
    -- The addon usually loads at Ashita boot, BEFORE login, so dlac.lua's load-time preload
    -- found no character and every require("dlac\\gear") resolved to the bundled EMPTY
    -- template. Left alone, the first auto-sync would compare the wardrobe against that
    -- template, call everything "new", and commit hundreds of duplicate entries into
    -- gear.lua. refreshGear() re-reads <char>\dlac\gear.lua into the shared table (in
    -- place, so every capture sees it) BEFORE any sync can run -- gearui's d3d_present
    -- handler calls sf.loadUiFlags ahead of sf.tick.
    D.refreshGear();
    pcall(function()
        local ui = D.ui;
        local chunk = loadfile(p);
        if chunk == nil then return; end                    -- no file yet -> keep defaults
        local ok, t = pcall(chunk);
        if ok and type(t) == 'table' then
            if type(t.debug)    == 'boolean' then sf.flags.debug    = t.debug;    end
            if type(t.autosync) == 'boolean' then sf.flags.autosync = t.autosync; end
            if type(t.viewids)  == 'boolean' then sf.flags.viewids  = t.viewids;  end
            -- "Auto-build sets on import": absent key = the ON default (every
            -- uiflags.lua written before 2026-07-27 lacks it, and those installs
            -- must keep the behavior they have); a saved false is the opt-out.
            if type(t.autobuildimport) == 'boolean' then sf.flags.autobuildimport = t.autobuildimport; end
            -- "Warn about gear in storage": same absent-key rule -- ON unless an
            -- explicit false was saved (every uiflags.lua written before
            -- 2026-08-01 lacks the key and must keep the behavior it has).
            if type(t.gearwarn) == 'boolean' then sf.flags.gearwarn = t.gearwarn; end
            -- "Auto-build with gear in storage": same absent-key rule again --
            -- ON unless an explicit false was saved, so every uiflags.lua
            -- written before 2026-08-01 keeps building from everything owned.
            if type(t.buildstored) == 'boolean' then sf.flags.buildstored = t.buildstored; end
            -- "Build as lv.75": absent key = the ON default; a saved false is an
            -- explicit untick and is honored (remembered across reloads).
            if type(t.buildmax) == 'boolean' and optim ~= nil then optim.buildAtMaxLevel = t.buildmax; end
            if type(t.tpfloat)  == 'boolean' then ui._tpFloat = t.tpfloat; end
            if type(t.tgmon)    == 'boolean' then ui._tgMon   = t.tgmon;   end
            if type(t.arbmon)   == 'boolean' then ui._arbMon  = t.arbmon;  end
            if type(t.tpx) == 'number' and type(t.tpy) == 'number' and (t.tpx ~= 0 or t.tpy ~= 0) then
                ui._tpPos = { t.tpx, t.tpy };
            end
            -- The Teleports MENU's remembered spot (2026-08-10): absent or 0,0
            -- (never dragged / reset) leaves the default at-click placement.
            if type(t.tmx) == 'number' and type(t.tmy) == 'number' and (t.tmx ~= 0 or t.tmy ~= 0) then
                ui._tpMenuPos = { t.tmx, t.tmy };
            end
            -- The floating equipment window remembers open/closed + where it sat.
            -- (The PINS it edits do not persist -- pinwatch clears them on load.)
            if type(t.gearfloat) == 'boolean' then ui._gearFloat = t.gearfloat; end
            if type(t.gfx) == 'number' and type(t.gfy) == 'number' and (t.gfx ~= 0 or t.gfy ~= 0) then
                ui._gfPos = { t.gfx, t.gfy };
            end
            -- Stored raw; floatgear.scale() clamps on read, so a hand-edited 0 or
            -- a negative here cannot collapse the window past rescuing.
            if type(t.gfscale) == 'number' then ui._gfScale = t.gfscale; end
            if type(t.gftransparency) == 'number' then ui._gfTransparency = t.gftransparency; end
            -- The pin menu's remembered offset from the click: absent or 0,0
            -- leaves the default at-click placement.
            if type(t.pmx) == 'number' and type(t.pmy) == 'number' and (t.pmx ~= 0 or t.pmy ~= 0) then
                ui._gfMenuOff = { t.pmx, t.pmy };
            end
            ui._modeVertical = t.modevertical ~= false;
            ui._modePos = nil;
            if type(t.mfx) == 'number' and type(t.mfy) == 'number' and t.mfx >= 0 and t.mfy >= 0 then
                ui._modePos = { t.mfx, t.mfy };
            end
            -- The idle-hobby badge's remembered position (visibility is not stored).
            if type(t.ifx) == 'number' and type(t.ify) == 'number' and (t.ifx ~= 0 or t.ify ~= 0) then
                ui._idlePos = { t.ifx, t.ify };
            end
            -- "Open the dlac window": absent key = 'never' (the ON-by-default rule
            -- would be wrong here -- nobody's install should start popping windows
            -- because they updated). menuui normalizes anything unrecognised.
            if type(t.openui) == 'string' then ui._openMode = t.openui; end
            -- "Show all" -- absent key = OFF, its long-standing default.
            if type(t.showall) == 'boolean' and type(ui.showAll) == 'table' then
                ui.showAll[1] = t.showall;
            end
            -- The UI scale: absent key (every uiflags.lua before 2026-11-13) =
            -- 100%, the size those installs had. Quiet -- a load moves nothing.
            if type(t.uiscale) == 'number' then
                pcall(function() require('dlac\\ui\\uiscale').set(t.uiscale, true); end);
            end
            -- Controller navigation: absent key (every uiflags.lua before
            -- 2026-11-17) = off and nothing bound.
            if type(t.padnav) == 'string' then
                pcall(function() require('dlac\\feature\\padnav').applySaved(t.padnav); end);
            end
            -- The character's feature flips (Menu > Settings > Features).
            -- Absent keys (every pre-2026-08-26 uiflags.lua) = no flips: the
            -- server pack's defaults stand, which is the behavior those
            -- installs had.
            if type(t.featson) == 'string' or type(t.featsoff) == 'string' then
                pcall(function()
                    require('dlac\\lib\\featuregate').applySaved(t.featson, t.featsoff);
                end);
            end
        end
    end);
end

-- Quiet add-only scan; also refreshes the automations manifest (new gear may
-- change the best staff/obi picks). Returns the number of items added.
sf.doSync = function()
    if D == nil or _repairReloadPending then return 0; end
    local added = D.callImport('sync');
    added = (type(added) == 'number') and added or 0;
    if added > 0 then D.refreshGear(); end
    pcall(D.rescanAutogear);
    return added;
end

-- A just-confirmed plan can use a pickup before the normal debounce.
-- Consume only an already scheduled scan and respect the player's opt-out.
sf.flushInventorySync = function()
    if not _invSyncAt or not sf.flags.autosync or D == nil or _repairReloadPending then return 0; end
    _invSyncAt = nil;
    return sf.doSync();
end

-- Per-frame: fire the due syncs (job-change delay + inventory debounce).
sf.tick = function()
    if not sf.flags.autosync or D == nil or _repairReloadPending then return; end
    local j = nil;
    pcall(function() j = AshitaCore:GetMemoryManager():GetPlayer():GetMainJob(); end);
    if j ~= nil and j ~= 0 and j ~= _syncedJob then
        _syncedJob    = j;
        _syncDueFrame = cmdq.frame() + 120;   -- ~2s after the change, so inventory has loaded
    end
    if _syncDueFrame ~= nil and cmdq.frame() >= _syncDueFrame then
        _syncDueFrame = nil;
        local added = sf.doSync();
        if added > 0 and sf.flags.debug then   -- routine indexing runs silent; /dl debug on shows it
            pcall(function() print(string.format('[dlac] gear library: +%d new item(s).', added)); end);
        end
    end
    -- Zero-step indexing: a new item schedules the same quiet sync itself (the
    -- packet hook in gearui calls sf.invDirty) -- no command, no job change needed.
    if _invSyncAt ~= nil and os.clock() >= _invSyncAt then
        local added = sf.flushInventorySync();
        if added > 0 and sf.flags.debug then   -- same rule: dev-only chatter
            pcall(function() print(string.format('[dlac] gear library: +%d new item(s).', added)); end);
        end
    end
end

-- An inventory-changing packet arrived: slide the sync deadline ~5s out. While
-- packets keep arriving the deadline keeps sliding, so the scan runs once, in
-- the first quiet moment after a zone-in flood / combat swap chatter.
-- `delay` (optional) is a caller that KNOWS its change has landed -- the Gear
-- Vault's mirror commit -- and wants the scan sooner than the packet debounce.
sf.invDirty = function(delay)
    if not sf.flags.autosync then return; end
    _invSyncAt = os.clock() + (type(delay) == 'number' and delay or 5);
end

return sf;
