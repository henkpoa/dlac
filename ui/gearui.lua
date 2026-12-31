--[[
    dlac/gearui.lua

    Gear browser + set builder UI  --  a Trove-style tabbed ImGui window over the
    gear.lua database, the catalog.lua CatsEyeXI reference, the gearimport
    (/dl scan|stage|commit) pipeline, and the gearoptim stat-weight optimizer.

    Header (shown on every tab): job/level + owned count + Reload LAC/Scan/Stage/Commit/Setup.
    Tabs:
      * Equipped     -- equipmon-style 16-slot grid of what you're wearing (hover a
                        tile for an FFXI-style tooltip), the summed stats of the worn
                        set, and per-slot alternatives you can equip / lock.
      * All Equipment-- the full CatsEyeXI reference (catalog.lua) as a collapsible
                        tree in gear.lua slot/category order, with search + icons.
      * Sets         -- build/view/edit a set, Auto-fill from the optimizer, live score.

    Reused trove/equipmon patterns: item icons via D3DXCreateTextureFromFileInMemoryEx
    on the resource Bitmap; equipped-item lookup via GetEquippedItem -> GetContainerItem;
    BeginTabBar tabbing; BeginTooltip on IsItemHovered; CollapsingHeader/TreeNode tree.

    Open it in-game with:  /dl ui  (or /dlac ui)  -- toggle;  /dl ui on|off.

    Loaded through a guarded require in utils.lua, so anything that goes wrong in here
    can never break profile loading. Every Ashita / imgui / d3d / optimizer call is
    wrapped defensively so a nil can never crash the render loop.
]]--

local gear = require("dlac\\gear");
local bit  = require('bit');
local host = require("dlac\\ui\\uihost");   -- UI module registry: tabs/windows/services
local sf   = require("dlac\\gear\\syncflags");-- auto-sync + persisted flags (sf.flags.debug/.autosync)
local wui  = require("dlac\\ui\\weightsui");-- stat-weights editor (Sets panel + floating window)
local pmenu = require("dlac\\ui\\profilesmenu");   -- Profiles popup (tree + clone/rename/delete forms)

-- Guarded require: the module table, or nil when the lib is missing (or not a
-- table). A missing lib degrades gracefully (no window / no icons) instead of
-- erroring. ONE local per module, no pcall-ok temps: the 200-local chunk cap.
local function try(name)
    local ok, m = pcall(require, name);
    return (ok and type(m) == 'table') and m or nil;
end

-- Colored [dlac] chat output (chatfmt): the shadowed `print` re-heads
-- "[dlac] ..."-prefixed lines with the colored header; plain when unavailable.
local print = (function()
    local m = try('dlac\\chatfmt');
    return (m ~= nil and type(m.print) == 'function') and m.print or print;
end)();

-- Shared libs live in Ashita\addons\libs and are require-able from a profile the
-- same way gearimport requires 'encoding'.
local imgui = try('imgui');
local optim = try("dlac\\gear\\gearoptim");
-- Full CatsEyeXI equipment reference access (gear\catalogindex): the lazy 5MB
-- load, the raw id index and the flattened browse records all live THERE now --
-- one walker for every consumer. Powers the All Equipment tab + item lookups.
local ci = require("dlac\\gear\\catalogindex");
-- THE equipped-item resolution (packed-index decode) + equip-bag list (issue #70).
local gearOracle = require("dlac\\gear\\gearoracle");
-- Dynamic-set writer (commit/delete a set into the <JOB>.lua file). Sets tab only.
local setmgr = try("dlac\\gear\\setmanager");
-- Stat interpreters -- augments (worn-stat totals), level-scaling (effective
-- stats per level) and gear-set bonuses (membership, tier ladders, THE whole-
-- composition evaluator) -- are ALL fronted by the Gear Oracle now (issue #74,
-- PRD #69): this module asks gearOracle.stats/setStats/setsOf/augStats/... and
-- never requires the interpreters itself (the GRD5 rule is absolute since #74).
-- Owned-gear record rules (Type heal, enrichment precedence) -- one home, REC*.
local grec = try("dlac\\gear\\gearrecord");
-- Window theme (partyfinder-matched palette), pushed around the whole draw.
local style = try("dlac\\ui\\uistyle");
-- Per-job macro book/set (header "Macro" button; applied on login/job change)
-- and enchanted travel items (header "Teleports" dropdown; same module the
-- /dl w|p|t commands live in -- require returns the already-loaded instance).
local macrob = try("dlac\\feature\\macrobook");
local useit = (function()
    local m = try("dlac\\feature\\useitem");
    return (m ~= nil and type(m.menu) == 'function') and m or nil;
end)();
-- (The game-mode read left this file with ADR 0035: the quick menu's CW-only
-- row is a server-pack registration now -- see the extraHelpers loop in the
-- quick menu, and servers\cexi\modules\ebox\init.lua for the row itself.)
-- The job selector above the tabs (2026-08-06): browse and BUILD another job's
-- sets/triggers as if you were on it at level 75. Editing only -- the module's
-- header explains why that separation is structural. It backs BOTH job seams in
-- this file: jobFile() (which job's FILES) and drawWindow's (job, level) pair
-- (which job the TABS draw).
local jbrowse = try("dlac\\ui\\jobbrowse");

-- Capability flags in ONE table (each was its own local; the 200-cap again).
-- has.statdefs is assigned where that module loads, further down.
local has = {
    imgui    = imgui ~= nil,
    optim    = optim ~= nil,
    catalog  = ci.available(),
    setmgr   = setmgr ~= nil,
    aug      = gearOracle.hasAugments(),
    lscale   = gearOracle.hasLevelScaling(),
    gfx      = gearOracle.hasSetStats(),
};
-- Effective stats of a record at a level -- delegates to THE Gear Oracle
-- (oracle.stats, level-scaled via levelstats.effective; no augStats here, so the
-- fold is left to candidateStats) so every section values scaling items identically.
local function effStats(rec, level)
    if rec == nil then return nil; end
    return gearOracle.stats(rec, { level = level });
end

local M = {};
M.visible        = false;    -- window visibility flag, toggled by /dl ui

-- Controller navigation (feature\padnav), or a stand-in that does nothing: a
-- draw path may call M._pad() between a Begin and its End, so it can never
-- throw. An M. field, not a chunk local (hard rule 1).
M._padStub = { active = function() return false; end, pressAllowed = function() return true; end,
               focusHere = function() end, defaultFocusHere = function() end };
M._pad = function()
    local ok, p = pcall(require, 'dlac\\feature\\padnav');
    if ok and type(p) == 'table' and type(p.pressAllowed) == 'function' then return p; end
    return M._padStub;
end
M.working        = {};       -- Sets tab: slotLabel -> ordered list of { rec, minLevel, maxLevel }
M.workingSetName = nil;      -- selected dynamic set name

-- ---------------------------------------------------------------------------
-- UI state (imgui widgets read/write single-element tables in place).
-- ---------------------------------------------------------------------------
local ui = {
    -- All Equipment (browse) tab
    usableNow = { false },
    showAll   = { false },    -- header toggle: browse the full catalog vs only gear you own (default: owned)
    search    = { '' },
    slot      = nil,          -- slot filter, or nil for "All slots"
    -- Equipped tab
    eqSelected  = nil,        -- selected slot label
    lockEquipped = { false }, -- "Lock when equipped" toggle
    freeEquip    = { false },  -- "Free equip" (ADR 0024): mirrors the engine's disabled slots each
                               -- frame; read by the equip path to send native /equip. NOT the state.
    _freePrev    = nil,        -- (retired with ADR 0024's mirror-driven checkbox; the engine can drop
                               -- free equip on its own, so a remembered previous value went stale)
    -- Shared (Equipped + Sets)
    showStats = false,        -- left "Diablo-style" stats panel toggle
    sortMode  = 'Level',      -- gear-list sort: 'Name' | 'Level' (Level default -- Henrik:
                              -- slot lists read naturally as a level progression)
    -- Sets tab
    setSelected = nil,
    newSetName  = { '' },
    setsDynamic = { true },   -- Auto-build "Dynamic" (level-scaling list) mode, default ON
    keepAutoAcc = { true },   -- one switch for Auto-build and Auto-Build All
    buildMax    = { true },   -- optimizer "build as lv.75" toggle (mirrors optim.buildAtMaxLevel; default ON)
    showWeights = false,      -- right-side weights panel toggle
    addStat     = { '' },
    addPer      = { 0 },
    addCap      = { 0 },
    _wbuf       = {},         -- per-stat input buffers for the weights editor
    setsStatus    = '',
    setsStatusErr = false,
};

-- Slot order for the browse filter dropdown.
local SLOT_ORDER = {
    'Main', 'Sub', 'Range', 'Ammo', 'Head', 'Body', 'Hands', 'Legs',
    'Feet', 'Neck', 'Waist', 'Ear', 'Ring', 'Back',
};

-- Collapsible-tree order for the All Equipment tab (gear.lua order).
local SLOT_TREE_ORDER = {
    'Main', 'Sub', 'Range', 'Ammo', 'Head', 'Neck', 'Ear', 'Body',
    'Hands', 'Ring', 'Back', 'Waist', 'Legs', 'Feet',
};
-- Nested weapon-category order under Main / Range (gear.lua order).
local CAT_ORDER = {
    Main  = { 'HandToHand', 'Dagger', 'Sword', 'GreatSword', 'Axe', 'GreatAxe',
              'Scythe', 'Polearm', 'Katana', 'GreatKatana', 'Club', 'Staff' },
    Range = { 'Archery', 'Marksmanship', 'Throwing', 'StringInstrument',
              'WindInstrument', 'Handbell', 'FishingRod', 'PUP' },
};

-- The 16 equipment slots. `equip` is the GetEquippedItem index (equipmon), `gear`
-- is the gear.lua top-level slot key, `label` is the optimizer / working-set label
-- (Ear/Ring split into Ear1/Ear2 & Ring1/Ring2 -- also the /lac slot name lowercased),
-- `short` is a compact tile tag. Order mirrors equipmon's 4x4 visual (row-major).
local EQUIP_SLOTS = {
    { equip = 0x00, gear = 'Main',  label = 'Main',  short = 'Main' },
    { equip = 0x01, gear = 'Sub',   label = 'Sub',   short = 'Sub'  },
    { equip = 0x02, gear = 'Range', label = 'Range', short = 'Rng'  },
    { equip = 0x03, gear = 'Ammo',  label = 'Ammo',  short = 'Ammo' },
    { equip = 0x04, gear = 'Head',  label = 'Head',  short = 'Head' },
    { equip = 0x09, gear = 'Neck',  label = 'Neck',  short = 'Neck' },
    { equip = 0x0B, gear = 'Ear',   label = 'Ear1',  short = 'Ear1' },
    { equip = 0x0C, gear = 'Ear',   label = 'Ear2',  short = 'Ear2' },
    { equip = 0x05, gear = 'Body',  label = 'Body',  short = 'Body' },
    { equip = 0x06, gear = 'Hands', label = 'Hands', short = 'Hand' },
    { equip = 0x0D, gear = 'Ring',  label = 'Ring1', short = 'Rng1' },
    { equip = 0x0E, gear = 'Ring',  label = 'Ring2', short = 'Rng2' },
    { equip = 0x0F, gear = 'Back',  label = 'Back',  short = 'Back' },
    { equip = 0x0A, gear = 'Waist', label = 'Waist', short = 'Wst'  },
    { equip = 0x07, gear = 'Legs',  label = 'Legs',  short = 'Legs' },
    { equip = 0x08, gear = 'Feet',  label = 'Feet',  short = 'Feet' },
};

local GEAR_OF = {};   -- label -> gear.lua slot key
for _, s in ipairs(EQUIP_SLOTS) do GEAR_OF[s.label] = s.gear; end

-- Colors.
local COL = {   -- ONE table, not ten locals: the 200-local chunk cap
    HEADER = { 0.60, 0.75, 1.00, 1.00 },
    USABLE = { 1.00, 1.00, 1.00, 1.00 },
    LOCKED = { 0.55, 0.55, 0.60, 1.00 },
    LEVEL  = { 0.70, 0.70, 0.78, 1.00 },
    JOBS   = { 0.55, 0.78, 0.55, 1.00 },
    STATS  = { 0.62, 0.62, 0.70, 1.00 },
    DIM    = { 0.70, 0.70, 0.70, 1.00 },
    SCORE  = { 0.95, 0.85, 0.45, 1.00 },
    DMG    = { 0.90, 0.80, 0.45, 1.00 },
    ERR    = { 1.00, 0.45, 0.40, 1.00 },
    -- Orange. It USED to mean "you do not own this" everywhere; COL.UNOWN took
    -- that job on 2026-08-04 (below). What is left is the other reading orange
    -- always had -- "this row is a guess / an approximation, not a fact" (the NM
    -- compendium's inferred rows, the wardrobe audit's flagged count).
    WANT   = { 1.00, 0.55, 0.30, 1.00 },
    -- The green for a wishlisted piece that has since landed in your bags. Now the
    -- only saturated colour on a wishlist row, which is the point: the ARRIVAL is
    -- the event worth seeing, and it stopped competing with an equally loud orange.
    HAVE   = { 0.45, 0.90, 0.45, 1.00 },
    -- GEAR YOU DO NOT OWN -- the one shade, every surface (Henrik 2026-08-04): the
    -- + Add picker, the All Equipment tab, the Wishlist window. Greyed out, the
    -- universal "not available to you" read, and the same treatment the Gear
    -- Helpers detail and the teleports menu have always given an unowned row.
    -- Grey, not the dark red also on the table: red already means "in storage" in
    -- those same lists, and two reds one shade apart is a worse read than no
    -- colour at all. Dimmer than COL.DIM so it does not land on the same note as
    -- a panel's own helper text. It replaced a literal "(not owned)" tag on the
    -- picker's rows -- with the tick on, a third of the list wore one, and a tag
    -- repeated that often stops being read. The hover briefly carried the fact in
    -- words instead; that came out on 08-05 for the same reason the tag did --
    -- on a list where nothing is owned, saying so on every row is noise.
    -- NOT the lockstyle picker, which keeps its orange: there an unowned piece is
    -- PREVIEW ONLY (the server will not render it on you), a warning about what
    -- the game will do, not a note about what you have.
    UNOWN  = { 0.56, 0.56, 0.56, 1.00 },
    -- GEAR IN THE VAULT (AscensionXI's Gear Vault, docs/design/
    -- gear-vault-integration.md). Violet, deliberately NOT the storage red
    -- (Henrik's field ruling, 2026-08-26: "use another color instead of red,
    -- since it is technically easily available") -- in a city a layout add
    -- puts it straight on your shelf, where a red Mog Safe piece always
    -- means a bag trip. Violet is void-flavoured and the one saturated lane
    -- no other surface uses.
    VAULT  = { 0.72, 0.55, 0.95, 1.00 },
};
pmenu.configure({ ui = ui, COL = COL });   -- Profiles popup state lives in the shared ui table

-- ---------------------------------------------------------------------------
-- Item icons: own module (dlac\itemicons.lua -- the trove/equipmon texture
-- loader). icons.renderIcon / icons.handleOf / icons.drawElementWheel /
-- icons.release; every entry point degrades to a no-op without d3d/imgui.
-- ---------------------------------------------------------------------------
local icons = require("dlac\\ui\\itemicons");

-- ---------------------------------------------------------------------------
-- Flattening (any gear-shaped table -> sorted records + by-Id/by-Name indexes)
-- lives in gear\catalogindex now (M.flatten -- the one walker); the owned table
-- flattens through the same code the catalog does.
-- ---------------------------------------------------------------------------
local function flattenGear(src)
    return ci.flatten(src);
end

-- Full CatsEyeXI reference (catalogindex.flat) for the All Equipment tab + item
-- lookups. Falls back to gear.lua if catalog failed to load, so the tab always works.
local _allEquip, _allEquipById, _allEquipByName;
local function buildAllEquip()
    if _allEquip == nil then
        if has.catalog then _allEquip, _allEquipById, _allEquipByName = ci.flat();
        else _allEquip, _allEquipById, _allEquipByName = flattenGear(gear); end
    end
    return _allEquip;
end

-- Fill the RAW gear table with catalog stats, in place, once. A Phase-2 gear.lua carries no
-- Stats (owned is a thin ownership record); the catalog has stats for every item by Id. We
-- mutate the shared `gear` table so BOTH the GUI (flattenGear copies e.Stats) and the
-- optimizer (gearoptim reads the same table) see stats. catalog is the base; a stat already
-- on the entry wins (owned overrides, catalog only fills gaps).
local _gearEnriched = false;
local function enrichGearFromCatalog()
    if _gearEnriched or not has.catalog then return; end
    buildAllEquip();   -- ensure the catalog id-index (_allEquipById) exists
    local function walk(container)
        for _, v in pairs(container) do
            if type(v) == 'table' then
                if v.Id ~= nil and v.Name ~= nil then                       -- an item entry
                    local c = _allEquipById[v.Id];
                    if c ~= nil and grec ~= nil then
                        -- Per-record fill (Type + legacy-spelling heal, OneHanded,
                        -- AmmoType, Model, Stats -- owned overrides, catalog fills)
                        -- is a RECORD RULE: gearrecord.enrich, tested REC*. Only
                        -- the container walk lives here.
                        grec.enrich(v, c);
                    end
                else                                                        -- a slot/category table
                    walk(v);
                end
            end
        end
    end
    for _, sv in pairs(gear) do   -- includes NameToObject, so gearoptim's name-keyed reads see stats too
        if type(sv) == 'table' then walk(sv); end
    end
    _gearEnriched = true;
end

-- Owned gear (gear.lua): Equipped alternatives, Sets candidates, equipped-item lookups.
local _owned, _ownedById, _ownedByName;
local function buildOwned()
    if _owned == nil then
        enrichGearFromCatalog();   -- raw gear gets catalog stats before we flatten / score
        _owned, _ownedById, _ownedByName = flattenGear(gear);
    end
    return _owned;
end
pcall(enrichGearFromCatalog);   -- eager: gearui loads last, so raw gear is stat-ready before any use

-- Resolve an item to a record (for tooltips / worn-set stats): owned first, then
-- the full catalog. Id is authoritative; name is the fallback. THE join recipe now
-- lives in the Gear Oracle (issue #71) -- gearui owns only the enriched indexes and
-- hands the oracle four accessors; lookupById/lookupByName are thin adapters over the
-- one door (kept because ~15 sites + the deps table spell the pair). Registered once
-- at load, the closures capture the lazy _owned*/_allEquip* upvalues buildOwned /
-- buildAllEquip fill (enriched BEFORE the flatten -- the reason the oracle can't just
-- flatten raw gear.lua itself: a Phase-2 owned record carries no stats until enrich).
-- READ-ONLY accessors (they never trigger a build -- exactly the old lookup pair's
-- semantics: the render paths own when _owned/_allEquip get flattened; a lookup only
-- reads whatever is built, so this migration adds no eager flatten).
gearOracle.setLookupSource({
    ownedById     = function(id) return _ownedById     and _ownedById[id]      or nil; end,
    ownedByName   = function(ln) return _ownedByName   and _ownedByName[ln]    or nil; end,
    catalogById   = function(id) return _allEquipById  and _allEquipById[id]   or nil; end,
    catalogByName = function(ln) return _allEquipByName and _allEquipByName[ln] or nil; end,
});
local function lookupById(id)   return gearOracle.lookup(id);   end
local function lookupByName(name) return gearOracle.lookup(name); end

-- ---------------------------------------------------------------------------
-- Small display / eligibility helpers. The display formatters (esc/truncate/
-- textWrapped/sortedKeys/jobsText/statSummary/fullStatList/qtyTag/nameWidthOf)
-- live in dlac\\gearfmt.lua (the 200-local cap again); the eligibility helpers
-- stay here. gearfmt's live deps (effStats, owned.counts) are injected further
-- down, next to the owned-cache refresh helper.
-- ---------------------------------------------------------------------------
local fmt = require("dlac\\gear\\gearfmt");

-- Eligibility (the single source of truth for every candidate / alternatives /
-- "usable now" list): Jobs contains the current MAIN or SUPPORT job -- or Jobs is
-- {"All"} / unrestricted -- AND Level <= the current main-job level.
local JOB_ABBR = {
    [1]='WAR',[2]='MNK',[3]='WHM',[4]='BLM',[5]='RDM',[6]='THF',[7]='PLD',[8]='DRK',
    [9]='BST',[10]='BRD',[11]='RNG',[12]='SAM',[13]='NIN',[14]='DRG',[15]='SMN',[16]='BLU',
    [17]='COR',[18]='PUP',[19]='DNC',[20]='SCH',[21]='GEO',[22]='RUN',
};

-- Sub job abbreviation + effective level (honours the staticSubLevel override).
-- gData when available (LAC context); Ashita player memory as the fallback.
local function getSubInfo()
    local sj, slv = nil, 0;
    pcall(function()
        if gData ~= nil and gData.GetPlayer ~= nil then
            local p = (gData.GetPlayerFrame or gData.GetPlayer)();
            if p ~= nil then
                sj  = p.SubJob;
                slv = p.SubJobSync or 0;
            end
        end
        if sj == nil then
            local mp = AshitaCore:GetMemoryManager():GetPlayer();
            local id = mp and mp:GetSubJob() or 0;
            if id > 0 then
                sj  = JOB_ABBR[id];
                slv = mp:GetSubJobLevel() or 0;
            end
        end
        if type(staticSubLevel) == 'number' and staticSubLevel > 0 then slv = staticSubLevel; end
    end);
    return sj, slv;
end

-- Equip legality lives in ONE place: the Gear Oracle's canWear (issue #71), which
-- fronts the engine module's addon-visible rule (dispatch.canWear -- main job only,
-- level gated on main level; field-verified on CatsEyeXI: RDM/WHM cannot wear Hlr.
-- Bliaut +1). The old inline fallback is DELETED: a private re-statement of "no job
-- list means wearable" is the exact deduction drift issue #71 ends. `_dsp` stays only
-- for virtualMinLevel (further down); wearability never touches it directly.
local _dsp = try("dlac\\dispatch");

local function isUsable(rec, playerJob, playerLevel)
    return gearOracle.canWear(rec, playerJob, playerLevel);
end

-- ---------------------------------------------------------------------------
-- Reserved slots (RSlot) for the GUI -- "this Body takes your Head away".
-- ---------------------------------------------------------------------------
-- A Vermillion Cloak reserves Head, a Decennial Coat reserves Hands, a Kupo Suit
-- reserves Legs: while the piece is worn the server keeps that slot EMPTY, so the
-- engine drops it from the resolved set (dispatch.reservedDrops) rather than flap
-- against the server forever. That drop was invisible here -- a set could name a
-- Cloak and a hat and look perfectly fine right up until dispatch ate the hat.
--
-- ONE chunk local (the 200-local cap), and NO local copy of the two rules: the
-- mask comes from gearimport.rslotFor (the same resolver the scan stamps gear.lua
-- with, ADR 0010 completion included) and the slot names from dispatch.rslotText.
-- Both are resolved lazily and degrade to "no reservation", so a headless or
-- catalog-less load renders exactly as it did before.
local rsv = { fn = nil };

function rsv.maskOf(rec)
    if type(rec) ~= 'table' or rec.Id == nil then return 0; end
    if rsv.fn == nil then
        local ok, mod = pcall(require, "dlac\\gear\\gearimport");
        rsv.fn = (ok and type(mod) == 'table' and type(mod.rslotFor) == 'function') and mod.rslotFor or false;
    end
    if rsv.fn == false then return 0; end
    local ok, m = pcall(rsv.fn, rec.Id);
    return (ok and tonumber(m)) or 0;
end

-- By NAME, the shape dispatch.reservedDrops wants for its lookup argument.
function rsv.byName(nm)
    if type(nm) ~= 'string' then return 0; end
    return rsv.maskOf(lookupByName(nm));
end

-- Level and pair key by NAME -- the other two readers the Range/Ammo pair law
-- takes (v159). Level rides the owned record (it is what the ladder already
-- sorted on); the pair key rides the CATALOG by id, exactly as the mask does,
-- because a gear.lua written before v128 carries no Pair and reading that would
-- show a bolt and a bow as a fine couple. Both degrade to nil = "unknown", which
-- the law reads as "do not constrain" -- so a catalog-less load previews exactly
-- as it did before.
function rsv.levelByName(nm)
    if type(nm) ~= 'string' then return nil; end
    local rec = lookupByName(nm);
    return (type(rec) == 'table') and tonumber(rec.Level) or nil;
end

function rsv.pairByName(nm)
    if type(nm) ~= 'string' then return nil; end
    local rec = lookupByName(nm);
    if type(rec) ~= 'table' or rec.Id == nil then return nil; end
    if rsv.pfn == nil then
        local ok, mod = pcall(require, "dlac\\gear\\gearimport");
        rsv.pfn = (ok and type(mod) == 'table' and type(mod.pairFor) == 'function') and mod.pairFor or false;
    end
    if rsv.pfn == false then return nil; end
    local ok, p = pcall(rsv.pfn, rec.Id);
    return (ok and type(p) == 'string' and p ~= '') and p or nil;
end

function rsv.text(mask)
    if _dsp == nil or type(_dsp.rslotText) ~= 'function' then return nil; end
    local ok, t = pcall(_dsp.rslotText, mask);
    return ok and t or nil;
end

-- Which slots of a set get reserved out from under it. The LAW is the engine's --
-- this only previews what dispatch will do. `pick(label) -> item name or nil` is
-- injected because bestByLevel is defined further down the chunk.
-- Deliberately NO `worn` argument: the builder shows the SET, not the character.
-- Returns (drops, pair): the reserved-slot map as ever, plus the Range/Ammo
-- PAIR verdict when one fired -- { slot, loser, keep, why } (v159).
function rsv.dropsIn(pick)
    if _dsp == nil or type(_dsp.reservedDrops) ~= 'function' then return nil; end
    local named = {};
    for _, sl in ipairs(EQUIP_SLOTS) do
        local nm = pick(sl.label);
        if type(nm) == 'string' then named[sl.label] = nm; end
    end
    -- The Range/Ammo pair law runs FIRST and in the engine's own order (v159):
    -- the loser leaves the composition before the reserved-slot pass, so it
    -- cannot reserve anything and the preview can never drop BOTH halves of a
    -- pair. This is also what makes the numbers honest about the Level contest
    -- ADR 0010 actually runs: reservedDrops alone dropped Range whenever ANY
    -- stat stick sat in Ammo, so a Lv75 crossbow beside a Lv60 Cinderstone read
    -- as "no weapon" in Set totals when the engine equips the weapon and drops
    -- the stick. Deliberately NO worn ammo -- the builder shows the SET, not the
    -- character (dropsIn has never taken a `worn`) -- so only the
    -- both-slots-named leg can fire here.
    local pv = nil;
    if type(_dsp.pairVerdict) == 'function' then
        local floor = {};
        for slot, nm in pairs(named) do floor[slot] = { name = nm }; end
        local pok, got = pcall(_dsp.pairVerdict, floor, rsv.byName, rsv.levelByName, rsv.pairByName);
        if pok and type(got) == 'table' and got.remove ~= true and got.slot ~= nil then
            pv = got;
            named[pv.slot] = nil;
        end
    end
    local ok, drops = pcall(_dsp.reservedDrops, named, rsv.byName);
    return (ok and drops or nil), pv;
end

-- ---------------------------------------------------------------------------
-- Player info + equipped-item lookup.
-- ---------------------------------------------------------------------------
local function getPlayerInfo()
    local job, level = nil, 0;
    pcall(function()
        if gData == nil or gData.GetPlayer == nil then return; end
        local p = (gData.GetPlayerFrame or gData.GetPlayer)();
        if p == nil then return; end
        job = p.MainJob;
        if type(staticMainLevel) == 'number' and staticMainLevel > 0 then
            level = staticMainLevel;
        else
            level = p.MainJobSync or 0;
        end
    end);
    return job, level;
end

-- "SCH31/WHM15" (or "SCH31" with no sub). Honours static level overrides.
local function jobHeader()
    local s = '?';
    pcall(function()
        if gData == nil or gData.GetPlayer == nil then return; end
        local p = (gData.GetPlayerFrame or gData.GetPlayer)();
        if p == nil then return; end
        local mj  = p.MainJob or '?';
        local mjl = (type(staticMainLevel) == 'number' and staticMainLevel > 0) and staticMainLevel or (p.MainJobSync or 0);
        local sj  = p.SubJob;
        local sjl = (type(staticSubLevel) == 'number' and staticSubLevel > 0) and staticSubLevel or (p.SubJobSync or 0);
        if sj ~= nil and sj ~= '' and sj ~= 'NON' and sj ~= 'None' then
            s = string.format('%s%s/%s%s', tostring(mj), tostring(mjl), tostring(sj), tostring(sjl));
        else
            s = string.format('%s%s', tostring(mj), tostring(mjl));
        end
    end);
    return s;
end

-- Equipped item id for an equipment slot (equipmon's method), or nil. The
-- packed-index decode lives in gearoracle (issue #70) -- this is just the id guard.
local function getEquippedId(equipSlot)
    local w = gearOracle.wornItem(equipSlot);
    if w == nil then return nil; end
    local iid = w.id;
    if iid == nil or iid == 0 or iid == 65535 then return nil; end
    return iid;
end

-- Clean display name: prefer our data (gear.lua/catalog), fall back to the resource.
local nameCache = {};
local function displayName(itemId)
    if itemId == nil then return nil; end
    if nameCache[itemId] ~= nil then
        local v = nameCache[itemId];
        return (v ~= false) and v or nil;
    end
    local nm = nil;
    local rec = lookupById(itemId);
    if rec ~= nil then
        nm = rec.Name;
    else
        pcall(function()
            local res = AshitaCore:GetResourceManager():GetItemById(itemId);
            if res ~= nil and res.Name ~= nil then nm = res.Name[1]; end
        end);
    end
    nameCache[itemId] = nm or false;
    return nm;
end

-- Human label for a gear set (the data carries only ids): two-piece sets read
-- as the pair ("Lava's Ring + Kusha's Ring"); larger sets take their FAMILY
-- word -- the most common first word across the piece names, matched through a
-- stem that survives possessive/short-name drift ("Ares's" vs "Ares", "Skadi's"
-- vs "Skadis"; "Marduks" vs "Mdk." resolves by majority) -- extended while the
-- family shares further words ("Iron Ram set") and keeping a shared quality
-- mark visible ("Ares +1 set" = Salvage II, distinct from base "Ares set").
-- NEVER "<piece> +N": that reads as an HQ item name (the Salvage field bug --
-- "Ares' Cuirass +4" -- Henrik, 2026-07-18). Cached once every name resolves.
local setLabelCache = {};
local function setLabelOf(setId)
    if setLabelCache[setId] ~= nil then return setLabelCache[setId]; end
    local e = gearOracle.setInfo(setId);
    if e == nil then return 'set #' .. tostring(setId); end
    local names, resolved = {}, true;
    for i, pid in ipairs(e.pieces) do
        local nm = displayName(pid);
        if nm == nil then nm = '#' .. tostring(pid); resolved = false; end
        names[i] = nm;
    end
    local lbl;
    if #names == 2 then
        lbl = names[1] .. ' + ' .. names[2];
    else
        local words = {};
        for i, nm in ipairs(names) do
            local w = {};
            for t in string.gmatch(nm, '%S+') do w[#w + 1] = t; end
            words[i] = w;
        end
        -- drift-tolerant stem: lowercase, punctuation out, trailing s off --
        -- "Ares's"/"Ares" -> "are", "Skadi's"/"Skadis" -> "skadi"
        local function stem(w)
            w = string.gsub(string.lower(w or ''), '[^%w]', '');
            return (string.gsub(w, 's+$', ''));
        end
        -- majority first-word family (ties -> earliest piece order)
        local counts, order = {}, {};
        for _, w in ipairs(words) do
            local k = stem(w[1]);
            if k ~= '' then
                if counts[k] == nil then order[#order + 1] = k; end
                counts[k] = (counts[k] or 0) + 1;
            end
        end
        local famKey, famN = nil, 0;
        for _, k in ipairs(order) do
            if counts[k] > famN then famKey, famN = k, counts[k]; end
        end
        if famKey ~= nil then
            local fam, raw = {}, nil;
            for _, w in ipairs(words) do
                if stem(w[1]) == famKey then
                    fam[#fam + 1] = w;
                    if raw == nil then raw = w[1]; end
                end
            end
            -- extend while EVERY family member shares the next word
            local parts, wi = { raw }, 2;
            while true do
                local nxt = fam[1][wi];
                if nxt == nil or string.match(nxt, '^%+%d+$') ~= nil then break; end
                local allSame = true;
                for _, w in ipairs(fam) do
                    if w[wi] == nil or stem(w[wi]) ~= stem(nxt) then allSame = false; break; end
                end
                if not allSame then break; end
                parts[#parts + 1] = nxt;
                wi = wi + 1;
            end
            -- a quality mark carried by EVERY family piece stays visible
            local q = string.match(fam[1][#fam[1]] or '', '^%+%d+$');
            if q ~= nil then
                for _, w in ipairs(fam) do
                    if w[#w] ~= q then q = nil; break; end
                end
            end
            lbl = table.concat(parts, ' ') .. ((q ~= nil) and (' ' .. q) or '') .. ' set';
        else
            lbl = tostring(#names) .. '-piece set';
        end
    end
    if resolved then setLabelCache[setId] = lbl; end   -- don't cache '#id' fallbacks
    return lbl;
end

-- ---------------------------------------------------------------------------
-- Candidate lists (eligible OWNED gear per slot), memoized per job/level.
-- Re-sorted by weighted score when weights exist; invalidate on weight edits.
-- ---------------------------------------------------------------------------
local candCache = { key = nil, data = {} };
local function invalidateCandidates() candCache.key = nil; end

-- Live owned quantities -- own module now (dlac\\ownedcache.lua, the 200-local cap
-- again): owned.counts (avail: Inventory+Wardrobes) / owned.totals (owned ANYWHERE)
-- / owned.whereOf / owned.haveInBags / owned.isStored, over gearimport.ownedSplit().
-- Candidate lists filter to gear that is actually in your bags -- gear.lua is a
-- curated DB and can list items you no longer own (e.g. a base "Garrison Sallet"
-- when you only have the +1). Safe fallback: if the live scan returns nothing
-- (inventory manager unavailable / char select), nothing is hidden.
local owned = require("dlac\\gear\\ownedcache");

-- AVAILABILITY, THE PREVIEW SIDE (Henrik, 2026-08-01: the Sets tab highlighted a
-- Minstrel's Coat sitting in his Mog Locker as the chosen piece while the engine
-- was actually wearing the Royal Cloak below it -- and the highlight colour hid
-- the red that would have explained it). The engine refuses an unequippable rung
-- in gear\arbiter and falls to the next; this is the same rule, asked by the
-- panel, through the SAME function -- rsv's pattern exactly: the LAW is the
-- engine's, this only previews what it will do.
--
-- The read is ownedcache.counts (the avail map: Inventory + Wardrobes), which is
-- already what paints these rows red, so the colour and the highlight can never
-- disagree. Three-valued like the engine's twin, and for the same reasons: a
-- dlac: marker resolves at equip time and cannot be judged here, and an EMPTY
-- count map means the scan beat the inventory rather than "you own nothing" --
-- refusing on either would blank a set the moment the panel opened at the wrong
-- moment. A name with no record is unknown, never absent.
local avail = {};
function avail.have(nm)
    if type(nm) ~= 'string' or nm == '' then return nil; end
    local low = string.lower(nm);
    if low == 'remove' or low == 'ignore' then return nil; end
    if string.sub(low, 1, 5) == 'dlac:' then return nil; end
    local rec = lookupByName(nm);
    if type(rec) ~= 'table' or rec.Id == nil then return nil; end
    local oc = owned.counts();
    if type(oc) ~= 'table' or next(oc) == nil then return nil; end
    return (oc[rec.Id] or 0) >= 1;
end

-- The working entry a ladder actually lands on once unequippable rungs are
-- refused: arbiter.availPick over the ladder, mapped back through each rung's
-- `ord` to the editor's own list entry (the same index alignment workingPick
-- returns its pick by). nil when nothing on the ladder can be worn -- which is
-- the honest answer, and the one the engine acts on too: it leaves the slot
-- alone. Degrades to the authored pick if the arbiter module is unreachable, so
-- a headless or partial load renders exactly as it did before.
function avail.pickIn(list, lad, authored)
    if type(lad) ~= 'table' or type(lad.items) ~= 'table' or lad.items[1] == nil then
        return authored;
    end
    local ok, arb = pcall(require, 'dlac\\gear\\arbiter');
    if not ok or type(arb) ~= 'table' or type(arb.availPick) ~= 'function' then return authored; end
    local iok, idx = pcall(arb.availPick, lad.items, avail.have);
    if not iok then return authored; end
    if idx == nil then return nil; end
    local rung = lad.items[idx];
    local ord = (type(rung) == 'table') and tonumber(rung.ord) or nil;
    if ord == nil or type(list) ~= 'table' then return authored; end
    return list[ord];
end

local function weightsActive()
    if not has.optim or optim.getWeights == nil then return false; end
    local ok, ws = pcall(optim.getWeights);
    if not ok or type(ws) ~= 'table' then return false; end
    -- A weight ZEROED in the editor leaves its entry behind ({ perUnit = 0 });
    -- an all-zero table must count as "no weights" -- otherwise the optimizer
    -- runs, everything scores 0, and Auto-build silently builds nothing
    -- (field case: a dead-looking Auto-build button).
    for _, w in pairs(ws) do
        if (tonumber(type(w) == 'table' and w.perUnit or w) or 0) ~= 0 then return true; end
    end
    return false;
end

local function scoreOf(stats)
    if not has.optim or optim.score == nil then return 0; end
    local ok, sc = pcall(optim.score, stats or {});
    if ok and type(sc) == 'number' then return sc; end
    return 0;
end

-- Per-id owned augment stat deltas { id -> {stat->delta} }, cached (reset with the owned
-- caches). Lets set scoring weigh BASE + your private augments, matching the worn panel.
local _ownedAugStats = nil;
local function ownedAugStatsMap()
    if _ownedAugStats ~= nil then return _ownedAugStats; end
    local m = {};
    if has.aug then pcall(function() m = gearOracle.augStats() or {}; end); end
    _ownedAugStats = m;
    return _ownedAugStats;
end

-- THE candidate-stats seam: effective stats at level PLUS the augment deltas on
-- the copy you own (by Id) PLUS the 'Pet:'-namespaced pet channel
-- (oracle.petScoreStats) -- namespaced keys, so a Pet:Haste weight prices pet
-- gear while master Haste stays untouched. Every scoring consumer -- scoreOfItem,
-- the joint Auto-build pools, the Sub marginal call -- reads candidates through
-- this one helper, so augmented and pet gear are weighed identically everywhere.
-- Zero-copy when the item has neither augments nor pet stats.
local function candidateStats(rec, level)
    if rec == nil then return nil; end
    local base = optim.stanceContext and gearOracle.stats(rec, optim.stanceContext(level)) or effStats(rec, level);
    local a = (rec.Id ~= nil) and ownedAugStatsMap()[rec.Id] or nil;
    local p = (type(gearOracle.petScoreStats) == 'function') and gearOracle.petScoreStats(rec) or nil;
    if a == nil and p == nil then return base; end
    local combined = {};
    if type(base) == 'table' then for k, v in pairs(base) do combined[k] = v; end end
    if a ~= nil then for k, v in pairs(a) do combined[k] = (combined[k] or 0) + v; end end
    if p ~= nil then for k, v in pairs(p) do combined[k] = (combined[k] or 0) + v; end end
    return combined;
end

-- Weighted score of an ITEM (per-item: gear-set bonuses deliberately do NOT
-- enter here -- a single item has no combination; set credit lives in the
-- optimizePicks paths and the composition-level workingWeightedScore).
local function scoreOfItem(rec, level)
    if rec == nil then return 0; end
    if level == nil then local _, l = getPlayerInfo(); level = l; end
    return scoreOf(candidateStats(rec, level));
end

-- Effective item-Level cap for SET BUILDING (Auto-build + the manual + Add picker): the
-- "Build as lv.75" toggle (optim.buildAtMaxLevel) lifts the cap to 75 so you can assemble
-- over-level sets; the job restriction is unaffected. The Equipped tab keeps the real level.
local function setBuildLevel(level)
    if has.optim and optim.buildAtMaxLevel == true then return optim.MAX_LEVEL or 75; end
    return level;
end

-- `all` (the + Add picker's "Show gear I don't own" tick, ADR 0026): ALSO offer
-- catalog pieces you do not own, so a set can be built ahead of the hunt. It
-- LIFTS the ownership filter, it never adds a new one -- the job/level gate is
-- untouched, because a set for WHM should not start offering PLD gear. Owned
-- records always win their Id: they carry your augments, counts and enrichment,
-- which the catalog row does not.
local function candidatesForSlot(gearSlotKey, job, level, all)
    -- `all` is part of the cache key: the two pools are different answers to the
    -- same question and must never be served for one another.
    local gen = (type(owned.generation) == 'function') and owned.generation() or 0;
    local key = tostring(job) .. '|' .. tostring(level) .. '|' .. tostring(all == true) .. '|' .. tostring(gen);
    key = key .. '|' .. tostring(gearOracle.currentRace());
    if candCache.key ~= key then candCache.key = key; candCache.data = {}; end
    if candCache.data[gearSlotKey] ~= nil then return candCache.data[gearSlotKey]; end

    local out, seen = {}, {};
    for _, rec in ipairs(buildOwned()) do
        if rec.Slot == gearSlotKey and isUsable(rec, job, level) and owned.haveInBags(rec) then
            out[#out + 1] = rec;
            if rec.Id ~= nil then seen[rec.Id] = true; end
        end
    end
    if all == true then
        for _, rec in ipairs(buildAllEquip()) do
            if rec.Slot == gearSlotKey and isUsable(rec, job, level)
               and (rec.Id == nil or not seen[rec.Id]) and not owned.haveInBags(rec) then
                out[#out + 1] = rec;
            end
        end
    end

    local useScore = weightsActive();
    table.sort(out, function(a, b)
        if useScore then
            local sa, sb = scoreOfItem(a, level), scoreOfItem(b, level);
            if sa ~= sb then return sa > sb; end
        end
        if (a.Level or 0) ~= (b.Level or 0) then return (a.Level or 0) > (b.Level or 0); end
        return tostring(a.Name) < tostring(b.Name);
    end);

    candCache.data[gearSlotKey] = out;
    return out;
end

-- Sub-slot candidate pool: the native Sub records (shields / grips) PLUS the 1H
-- records that live under Main -- off-hand weapons are Main-slot items in
-- gear.lua, so a plain candidatesForSlot('Sub') can never offer them.
-- subFilter applies the pairing rule on top.
local function subCandidatePool(job, level, all)
    local pool = {};
    for _, r in ipairs(candidatesForSlot('Sub', job, level, all)) do pool[#pool + 1] = r; end
    for _, r in ipairs(candidatesForSlot('Main', job, level, all)) do
        if r.OneHanded == true then pool[#pool + 1] = r; end
    end
    return pool;
end

-- ---------------------------------------------------------------------------
-- Worn-set stat totals (our data only): sum the Stats of the 16 equipped items.
-- ---------------------------------------------------------------------------
-- Returns (totals, setBonuses): totals through geareffects.comboStats -- the
-- whole worn COMPOSITION evaluated at once, so active gear-set bonuses land in
-- the numbers (worn Lava's + Kusha's finally shows ATT+6/ACC+12/DEF+6) -- and
-- setBonuses is the attribution list renderStatsPanel captions from (partial
-- sets included, so "one more piece lights this up" is visible). Counting is
-- per SLOT: two worn copies of one piece count twice (server-verified).
local function wornSetTotals()
    local totals = {};
    local _, _wlvl = getPlayerInfo();
    local comp = {};
    for _, sl in ipairs(EQUIP_SLOTS) do
        local id  = getEquippedId(sl.equip);
        local rec = lookupById(id);
        if rec == nil and id ~= nil then rec = lookupByName(displayName(id)); end
        if rec ~= nil then comp[sl.label] = rec; end
    end
    local bonuses = nil;
    if has.gfx then
        local ok, res = pcall(gearOracle.setStats, comp, { level = _wlvl });
        if ok and type(res) == 'table' and type(res.stats) == 'table' then
            for k, v in pairs(res.stats) do
                if k ~= 'DMG' and k ~= 'Delay' then totals[k] = v; end
            end
            bonuses = res.setBonuses;
        end
    end
    if bonuses == nil then   -- geareffects missing/failed: the pre-P1 per-item sum
        for _, rec in pairs(comp) do
            local _st = effStats(rec, _wlvl);
            if type(_st) == 'table' then
                for k, v in pairs(_st) do
                    if type(v) == 'number' and k ~= 'DMG' and k ~= 'Delay' then
                        totals[k] = (totals[k] or 0) + v;
                    end
                end
            end
        end
    end
    -- Fold in live augment deltas so worn totals reflect base + your private augments.
    if has.aug then
        local ok, augTotals = pcall(gearOracle.wornAugStats);
        if ok and type(augTotals) == 'table' then
            for k, v in pairs(augTotals) do
                if k ~= 'DMG' and k ~= 'Delay' then totals[k] = (totals[k] or 0) + v; end
            end
        end
    end
    -- ...and what the worn pieces give your pet (the panel's Pet section).
    local pet = (type(gearOracle.petSetStats) == 'function') and gearOracle.petSetStats(comp) or nil;
    for k, v in pairs(pet or {}) do totals[k] = (totals[k] or 0) + v; end
    return totals, bonuses;
end

-- ---------------------------------------------------------------------------
-- Frame-delayed command queue + frame clock (for the "Lock when equipped"
-- lock/equip sequence) -- own module now (dlac\\cmdqueue.lua, the
-- 200-local cap again). cmdq.tick() runs every d3d_present so it never blocks;
-- cmdq.frame() is the shared frame clock the per-frame logic below reads.
-- ---------------------------------------------------------------------------
local cmdq = require("dlac\\lib\\cmdqueue");

local function lacSlot(label) return string.lower(tostring(label or '')); end

-- The game's native /equip uses the SAME slot names as LAC: ear1/ear2/ring1/
-- ring2 (field-verified 2026-07-11 -- /equip lring etc. simply fails; that
-- lear/rear/lring/rring vocabulary is Windower-tool naming, not the client's).
-- No translation table: one slot name everywhere.

-- Equip an item into a slot. Three modes:
--   freeEquip -- LAC is globally disabled (Free-equip mode); send the *native* game
--                /equip command so it bypasses LAC entirely and sticks (LAC won't
--                re-override while disabled). This is the "equip outside LAC" path.
--   lock      -- lock the slot ENGINE-SIDE (/dl lock: the dispatch engine strips it
--                from every set it equips -- this is what actually holds, it's what
--                the mirror displays, and it's the state the Locks veto row governs
--                (ADR 0012). The lock is engine-native ONLY: it deliberately does NOT
--                /lac disable the slot, because that blocks the slot BELOW the engine
--                and defeats the punch-through the Priority list promises (a pin that
--                outranks Locks could never dress a /lac-disabled slot -- issue #58).
--                Then native /equip. alreadyLocked (from the engine's mirror, so it
--                resets correctly when LAC reloads) skips the re-lock spam.
--   default   -- /lac equip temp-swap (LAC may re-override on the next action).
local function equipToSlot(slotLabel, itemName, lock, freeEquip, alreadyLocked)
    if slotLabel == nil or itemName == nil then return; end
    local slot = lacSlot(slotLabel);
    local nm   = tostring(itemName);
    if freeEquip then
        pcall(function()
            AshitaCore:GetChatManager():QueueCommand(1, string.format('/equip %s "%s"', slot, nm));
        end);
    elseif lock then
        if alreadyLocked then
            cmdq.enqueue(2, string.format('/equip %s "%s"', slot, nm));          -- locked; just equip
        else
            cmdq.enqueue(2,  string.format('/dl lock %s on', slot));             -- engine lock (the real hold, engine-native only -- no /lac disable, issue #58)
            cmdq.enqueue(26, string.format('/equip %s "%s"', slot, nm));         -- then equip after it settles
        end
    else
        -- The game's native /equip (purge Phase 3: '/lac equip' talked to an
        -- engine that is gone; the lock branch above already used /equip).
        pcall(function()
            AshitaCore:GetChatManager():QueueCommand(1, string.format('/equip %s "%s"', slot, nm));
        end);
    end
end

-- ---------------------------------------------------------------------------
-- Owned quantities, sub-job info, and Sub-slot / paired-slot rules (Phase 3).
-- ---------------------------------------------------------------------------

-- The owned-split cache itself lives in dlac\\ownedcache.lua (see the require up
-- with the candidate helpers); refreshed on Scan / Reload here and on the ~4s
-- d3d_present heartbeat (so container moves -- Safe -> Wardrobe and back --
-- change availability live).
local _ownedAug = nil;   -- cached { itemId -> {augment-desc, ...} } for owned gear
local function refreshOwnedCounts() owned.resetCache(); _ownedAug = nil; _ownedAugStats = nil; invalidateCandidates(); end

-- Re-read <char>\dlac\gear.lua and rebuild the owned view after a Commit, so the GUI
-- reflects newly-imported gear WITHOUT an addon reload. Mutates the shared `gear` table in
-- place (so every capture sees the new data) and drops the owned caches -- buildOwned then
-- rebuilds, re-deriving stats from the catalog.
local function refreshGear()
    pcall(function()
        -- mode-aware data home (feature/native-engine); legacy fallback inline
        local path = nil;
        pcall(function()
            local prof = require('dlac\\profiles');
            local d = prof.dataDir();
            if d ~= nil then path = d .. 'gear.lua'; end
        end);
        if path == nil then return; end   -- purge Phase 4: native home only
        -- No file yet is a brand-new character, not a broken one: first-run
        -- setup seeds it on the next storage beat, and until then the bundled
        -- empty template IS the inventory. Only a file that exists and will not
        -- parse is worth a line.
        local fh = io.open(path, 'r');
        if fh == nil then return; end
        fh:close();
        local chunk, lerr = loadfile(path);
        if chunk == nil then print('[dlac] reload: gear.lua will not parse: ' .. tostring(lerr)); return; end
        local ok, g = pcall(chunk);
        if not ok then
            -- Same silence as the boot preload used to have: the GUI would keep
            -- showing the PREVIOUS gear table and give no hint the file on disk
            -- is broken. The Commit that just ran is the likeliest cause.
            print('[dlac] reload: gear.lua failed to load: ' .. tostring(g));
        end
        if ok and type(g) == 'table' then
            for k in pairs(gear) do gear[k] = nil; end   -- refresh the shared gear table in place
            for k, v in pairs(g)  do gear[k] = v;   end
            package.loaded['dlac\\gear'] = gear;
            _gearEnriched = false;             -- new (statless) entries -> re-enrich raw gear
            enrichGearFromCatalog();
            _owned, _ownedById, _ownedByName = nil, nil, nil;   -- force rebuild off the enriched gear
            refreshOwnedCounts();
            pcall(function() if has.optim and type(optim.invalidate) == 'function' then optim.invalidate(); end end);
        end
    end);
end

-- Owned augments per item id (from the live bag scan), cached; refreshed on Reload/Scan.
local function ownedAugMap()
    if _ownedAug ~= nil then return _ownedAug; end
    local m = {};
    if has.aug then pcall(function() m = gearOracle.augLabels() or {}; end); end
    _ownedAug = m;
    return _ownedAug;
end

-- gearfmt's live deps (effStats is defined up top, owned.counts is the live
-- owned-quantity map, ownedAugs feeds the gold "Aug:" row tags). Configured HERE,
-- below ownedAugMap's declaration -- a forward reference would capture a nil
-- global, not the local (hard rule 8).
fmt.configure({ effStats = effStats, ownedCounts = owned.counts,
                ownedAugs = function() return ownedAugMap(); end,
                augCounts = owned.augCounts });   -- per-roll counts for augment-split records

-- Dual-wield availability. Prefer utils.isDualWieldAvailable (required lazily to
-- avoid a load-time circular require); else mirror it (THF>=20 / NIN>=10 / DNC>=20).
local function isDualWieldAvailable(mj, mjLevel, sj, sjLevel)
    local ok, utils = pcall(require, "dlac\\utils");
    if ok and type(utils) == 'table' and type(utils.isDualWieldAvailable) == 'function' then
        local r; local pok = pcall(function() r = utils.isDualWieldAvailable(mj, mjLevel, sj, sjLevel); end);
        if pok and r ~= nil then return r == true; end
    end
    if (mj == 'THF' and (mjLevel or 0) >= 20) or (sj == 'THF' and (sjLevel or 0) >= 20) then return true; end
    if (mj == 'NIN' and (mjLevel or 0) >= 10) or (sj == 'NIN' and (sjLevel or 0) >= 10) then return true; end
    if (mj == 'DNC' and (mjLevel or 0) >= 20) or (sj == 'DNC' and (sjLevel or 0) >= 20) then return true; end
    return false;
end

-- Is a Sub-slot record valid given the current Main record? The rule lives in
-- utils.subSlotAllowed (shared with BuildDynamicSets); mirrored below as the
-- fallback, like isDualWieldAvailable.
--
-- HARD RULE (see utils.subSlotAllowed -- reverted three times, never again):
-- `building` = composing a set (a plan, not an equip) -> the Sub offer NEVER
-- adapts to the Main pick or the Dual Wield trait; every shield/grip/1H weapon
-- passes (same-name still needs a real second copy). Equip-now paths (the
-- Equipped tab's alternatives) leave `building` unset and stay strictly gated.
local function subCandidateOk(subRec, mainRec, mainJob, mainLevel, subJob, subLevel, oc, building)
    if mainRec == nil and building ~= true then return false; end   -- equip-now needs a Main
    local dw = isDualWieldAvailable(mainJob, mainLevel, subJob, subLevel);
    local copies = (((oc and subRec.Id) and oc[subRec.Id]) or 0);
    local ok, utils = pcall(require, "dlac\\utils");
    if ok and type(utils) == 'table' and type(utils.subSlotAllowed) == 'function' then
        local r; local pok = pcall(function()
            r = utils.subSlotAllowed(subRec, mainRec, { dw = dw, building = building, copies = copies, mainJob = mainJob });
        end);
        if pok and type(r) == 'boolean' then return r; end
    end
    -- fallback mirror of utils.subSlotAllowed (incl. classifySub: the catalog
    -- labels shields AND grips Type="Sub"; grips/straps are all named that way)
    local kind = subRec.Type;
    if kind == 'Sub' then
        local n = string.lower(tostring(subRec.Name or ''));
        kind = (n:find('grip', 1, true) ~= nil or n:find('strap', 1, true) ~= nil) and 'Grip' or 'Shield';
    elseif kind ~= 'Grip' and kind ~= 'Shield' then
        kind = nil;   -- a weapon type ('Sword', 'Axe', ...) or no metadata
    end
    -- H2H by TYPE (the OneHanded flag is a lie for H2H -- the catalog said
    -- true; see the isH2H note in utils.lua): an H2H item never sits in Sub,
    -- and an H2H main pairs with NOTHING, grips included.
    local function h2h(r)
        local t = type(r) == 'table' and r.Type or nil;
        if type(t) ~= 'string' then return false; end
        t = string.lower((t:gsub('%W', '')));
        return t == 'handtohand' or t == 'h2h';
    end
    if h2h(subRec) then return false; end
    if building == true then                          -- mirror of the utils HARD RULE branch
        if kind ~= nil then return true; end
        if subRec.OneHanded ~= true then return false; end
        if mainRec ~= nil and subRec.Name == mainRec.Name then
            return copies >= 2 or (tonumber(subRec.Count) or 0) >= 2;
        end
        return true;
    end
    if h2h(mainRec) then return false; end
    if mainRec.OneHanded == false then return kind == 'Grip'; end
    if mainRec.OneHanded ~= true then return false; end
    if kind == 'Shield' then return true; end
    if kind ~= nil then return false; end
    if subRec.OneHanded ~= true then return false; end
    if dw ~= true then return false; end
    if subRec.Name == mainRec.Name then
        return copies >= 2 or (tonumber(subRec.Count) or 0) >= 2;
    end
    return true;
end

-- Filter a Sub candidate list against the current Main record.
local function subFilter(cands, mainRec, job, level, building)
    if mainRec == nil then return {}; end
    local sj, slv = getSubInfo();
    local oc = owned.counts();
    local out = {};
    for _, r in ipairs(cands) do
        if subCandidateOk(r, mainRec, job, level, sj, slv, oc, building) then out[#out + 1] = r; end
    end
    return out;
end

-- Planning surface (the set builder's + Add popup). HARD RULE (see
-- utils.subSlotAllowed): while BUILDING, every Sub-capable item is offered --
-- shields, grips, and one-handers alike -- regardless of the Main plans, the
-- current Dual Wield state, or anything else live. BuildDynamicSets enforces
-- the real pairing per cast; the builder never pre-empts it. The only Main
-- interaction left is the same-name second-copy rule (checked against each
-- Main plan; an empty Main list checks against none and offers everything).
local function subFilterAnyMain(cands, mainList, job, level, availOnly)
    local mains = {};
    if type(mainList) == 'table' then
        for _, it in ipairs(mainList) do
            if it.rec ~= nil then
                if it.rec.Virtual == true then
                    if string.lower(tostring(it.rec.Name or '')):find('autostaff', 1, true) ~= nil then
                        mains[#mains + 1] = { Name = it.rec.Name, OneHanded = false };
                    end
                else
                    mains[#mains + 1] = it.rec;
                end
            end
        end
    end
    local sj, slv = getSubInfo();
    -- planning: a twin in storage is a second copy, unless "Available only"
    local oc = availOnly and owned.counts() or owned.totals();
    local out = {};
    for _, r in ipairs(cands) do
        if #mains == 0 then
            -- No Main planned yet: the Sub list must NOT be empty because of
            -- the Main column (Sub-only sets are legitimate plans).
            if subCandidateOk(r, nil, job, level, sj, slv, oc, true) then out[#out + 1] = r; end
        else
            for _, m in ipairs(mains) do
                if subCandidateOk(r, m, job, level, sj, slv, oc, true) then
                    out[#out + 1] = r;
                    break;
                end
            end
        end
    end
    return out;
end

-- Paired slots that fight over the same physical copies.
local PAIR_OF = { Ring1 = 'Ring2', Ring2 = 'Ring1', Ear1 = 'Ear2', Ear2 = 'Ear1' };

-- Ids the paired slot already uses that we own only ONE of (so the current slot must
-- not reuse them). fromSets = read the working set; else read the equipped slot.
-- A set is a PLAN, so the builder counts copies owned ANYWHERE: the second Beetle
-- Ring +1 sitting in the Gear Vault is still a second copy (Henrik 2026-10-14 --
-- Ring2's list hid it, so the vault engine derived one ring and pulled one).
-- The equipped path counts bag copies: it equips now. So does the builder when
-- "Available only" is ticked (availOnly): a twin in storage cannot be worn yet.
local function pairedBlockedIds(slotLabel, fromSets, availOnly)
    local blocked = {};
    local other = PAIR_OF[slotLabel];
    if other == nil then return blocked; end
    local oc = (fromSets and not availOnly) and owned.totals() or owned.counts();
    if fromSets then
        local list = M.working[other];
        if type(list) == 'table' then
            for _, it in ipairs(list) do
                local id = it.rec and it.rec.Id;
                if id and (oc[id] or 0) < 2 then blocked[id] = true; end
            end
        end
    else
        for _, s in ipairs(EQUIP_SLOTS) do
            if s.label == other then
                local id = getEquippedId(s.equip);
                if id and (oc[id] or 0) < 2 then blocked[id] = true; end
                break;
            end
        end
    end
    return blocked;
end

-- ---------------------------------------------------------------------------
-- FFXI-style hover tooltip (our gear data only).
-- ---------------------------------------------------------------------------
-- `note` is an optional caller-supplied warning line (the set builder passes the
-- reserved-slot conflict for THIS slot -- a fact about the set, which the item
-- record alone cannot know). Rendered last, so it never pushes the item's own
-- facts down; the item's own reservation rides right under the type, because it
-- is the reason half the slot is missing and belongs where the eye lands first.
--
-- (A `bare` argument lived here for one round on 2026-08-03, so floatgear's pin
-- menu could host this card in a window of its own. That panel is gone -- the
-- facts moved INSIDE the pin popup, where they must be reserved to a fixed size
-- and therefore have to be built as data before they are drawn, which an opaque
-- card cannot be. The argument went with it rather than sit here unused.)
local function renderItemTooltip(rec, note)
    imgui.BeginTooltip();
    pcall(function()
        imgui.TextColored(COL.HEADER, fmt.esc(rec.Name or '?'));
        local typeStr = rec.Type or rec.Category or rec.Slot;
        if typeStr ~= nil then imgui.TextColored(COL.DIM, '(' .. fmt.esc(tostring(typeStr)) .. ')'); end
        -- Who may wear it, beside the slot as on the game's own card ("[Body]H♂"),
        -- in the jobs colour: it is a wear requirement like the job list.
        local race = fmt.raceText(rec);
        if race ~= nil then
            if typeStr ~= nil then imgui.SameLine(); end
            imgui.TextColored(COL.JOBS, fmt.esc(race));
        end
        -- Reserved slots: the piece takes another slot away while worn (server
        -- item_equipment.rslot). Not a dlac rule and not optional -- the slot is
        -- empty on the character no matter what any set says.
        -- COL.SCORE (amber), NOT the red the builder uses for a set conflict: the
        -- item's own reservation is a neutral FACT about the piece, while red means
        -- "something in the set you are looking at is wrong". Two different claims.
        local _rs = rsv.text(rsv.maskOf(rec));
        if _rs ~= nil then
            imgui.TextColored(COL.SCORE, 'Takes ' .. fmt.esc(_rs)
                .. ((_rs:find(',') ~= nil) and ' -- those slots stay empty while this is worn'
                                            or ' -- that slot stays empty while this is worn'));
        end
        local _, _lvl = getPlayerInfo();
        local stats = effStats(rec, _lvl);
        if has.lscale and rec.Id ~= nil and gearOracle.scales(rec.Id) then
            imgui.TextColored(COL.DIM, string.format('(scales with level -- shown for Lv%d)', _lvl or 0));
        end
        if type(stats) == 'table' and type(stats.DMG) == 'number' and type(stats.Delay) == 'number' then
            imgui.TextColored(COL.DMG, string.format('DMG:%s Delay:%s', tostring(stats.DMG), tostring(stats.Delay)));
        end
        local sl = fmt.fullStatList(stats);
        if sl ~= '' then imgui.TextColored(COL.STATS, fmt.esc(sl)); end
        -- Pet-channel stats (petmods.lua): one line per pet type, e.g.
        -- "Wyvern: HPP+10" -- these live outside catalog Stats (API-invisible).
        for _, pl in ipairs(fmt.petLines(rec)) do
            imgui.TextColored(COL.STATS, fmt.esc(pl));
        end
        local jt = fmt.jobsText(rec.Jobs);
        if jt == 'All' then jt = 'All Jobs'; end
        imgui.TextColored(COL.JOBS, string.format('Lv.%s %s', tostring(rec.Level or 0), jt));
        -- Stance bonuses: what the piece adds while a stance is up (Divine Guard,
        -- Duelist Stance). The stat line above stays the piece's own; a set whose
        -- Set Type is that stance is where these count.
        local stl = fmt.stanceLines(rec);
        if #stl > 0 then
            imgui.Separator();
            imgui.TextColored(COL.SCORE, 'Stance bonus:');
            for _, ln in ipairs(stl) do
                imgui.TextColored(COL.STATS, '  ' .. fmt.esc(ln));
            end
        end
        -- Gear-set membership: the bonus tier ladder + the partner pieces, so an
        -- item's set potential reads off the item itself. * marks pieces you own
        -- (anywhere). Multi-set items show one block per set.
        if has.gfx and rec.Id ~= nil then
            local sids = gearOracle.setsOf(rec.Id);
            if sids ~= nil then
                local tot = owned.totals();
                if type(tot) ~= 'table' then tot = {}; end
                for _, sid in ipairs(sids) do
                    local e = gearOracle.setInfo(sid);
                    if e ~= nil then
                        local ownedN = 0;
                        for _, pid in ipairs(e.pieces) do
                            if (tot[pid] or 0) > 0 then ownedN = ownedN + 1; end
                        end
                        imgui.Separator();
                        imgui.TextColored(COL.SCORE, string.format('Set bonus -- %s (own %d of %d, active at %d):',
                            setLabelOf(sid), ownedN, #e.pieces, e.min or 2));
                        for c = (e.min or 2), (e.max or 2) do   -- the tier ladder, value AT each count
                            local d = e.tiers[c];
                            if d ~= nil then
                                local line = fmt.fullStatList(d);
                                if line ~= '' then
                                    imgui.TextColored(COL.STATS, string.format('  %d pc: %s', c, fmt.esc(line)));
                                end
                            end
                        end
                        local parts = {};
                        for _, pid in ipairs(e.pieces) do
                            if pid ~= rec.Id then
                                local nm = displayName(pid) or ('#' .. tostring(pid));
                                parts[#parts + 1] = nm .. (((tot[pid] or 0) > 0) and '*' or '');
                            end
                        end
                        for i = 1, #parts, 3 do   -- 3 partner names per line, tooltip-width friendly
                            local chunk = table.concat(parts, ', ', i, math.min(i + 2, #parts));
                            imgui.TextColored(COL.DIM, ((i == 1) and 'With: ' or '      ') .. fmt.esc(chunk));
                        end
                    end
                end
            end
        end
        -- WHERE the item lives (every owned copy): red when only in storage, dim when
        -- equippable -- so "which wardrobe is it in" never needs a bag hunt. The
        -- container aggregation is ownedcache.whereText (one builder); a stored item
        -- with no location detail still warns ('?') rather than staying silent.
        if rec.Id ~= nil then
            local locs = owned.whereText(rec);         -- populates the split cache too
            -- No "not owned yet" line here (Henrik, 2026-08-05: "that text gives
            -- us nothing"). It was added the day before as a hedge -- the picker
            -- had just dropped its "(not owned)" tag and I wanted the fact stated
            -- in words somewhere. It is not worth stating: the row is already
            -- grey, and on the surfaces where the card is read most (the E-Box
            -- Restock picker, browsing what is in the BOX) every single row is
            -- gear you do not own, so the sentence appeared on all of them and
            -- told you nothing you had not just typed a search for.
            -- The colour carries it, which is what was asked for originally.
            if owned.isVaulted ~= nil and owned.isVaulted(rec) then
                imgui.TextColored(COL.VAULT,
                    'IN THE GEAR VAULT  (in a city: add it to a layout; or withdraw at a Gear Vault)');
            elseif owned.isStored(rec) then
                imgui.TextColored(COL.ERR, 'IN STORAGE: ' .. fmt.esc((locs ~= '') and locs or '?')
                    .. '  (move to Inventory/Wardrobe to equip)');
            elseif locs ~= '' then
                imgui.TextColored(COL.DIM, 'Held: ' .. fmt.esc(locs));
            end
        end
        if type(rec.AugText) == 'string' and rec.AugText ~= '' then
            -- an augment-split record IS one specific roll: show exactly it
            imgui.TextColored(COL.SCORE, 'Aug: ' .. fmt.esc(rec.AugText));
        elseif type(rec.AugKey) == 'string' and rec.AugKey == '' then
            imgui.TextColored(COL.SCORE, 'The unaugmented copy (an augmented twin has its own row).');
        elseif rec.Id ~= nil then                      -- private augments on your owned copy
            local al = ownedAugMap()[rec.Id];
            if al ~= nil and #al > 0 then
                local more = (#al > 1) and string.format('   (+%d more copies)', #al - 1) or '';
                imgui.TextColored(COL.SCORE, 'Aug: ' .. fmt.esc(al[1]) .. more);
            end
        end
        -- /dl view_ids: the two numbers, last so they never push the item's own
        -- facts down. They are DIFFERENT numbers and the difference matters --
        -- a lockstyle shows the MODEL id; the item id is what the packet names.
        -- Model resolves like lockstyle's modelOf: the record's own field first,
        -- then the catalog BY ID (an owned record only carries Model once the
        -- enrichment pass has run). nil model = the item has no look slot.
        if sf.flags.viewids then
            local mid = tonumber(rec.Model);
            if mid == nil and rec.Id ~= nil then
                buildAllEquip();
                local c = _allEquipById and _allEquipById[rec.Id] or nil;
                if type(c) == 'table' then mid = tonumber(c.Model); end
            end
            imgui.Separator();
            imgui.TextColored(COL.DIM, string.format('Item id: %s      Model id: %s',
                (rec.Id ~= nil) and tostring(rec.Id) or '?',
                (mid ~= nil and mid ~= 0) and tostring(mid) or 'none (no look)'));
        end
        if type(note) == 'string' and note ~= '' then
            imgui.Separator();
            imgui.TextColored(COL.ERR, fmt.esc(note));
        end
    end);
    imgui.EndTooltip();
end

-- ---------------------------------------------------------------------------
-- gearimport module (header Stage / Commit / Scan buttons).
-- ---------------------------------------------------------------------------
local function callImport(fn)
    local ok, mod = pcall(require, "dlac\\gear\\gearimport");
    if ok and mod ~= nil and type(mod[fn]) == 'function' then
        local ok2, ret = pcall(mod[fn]);
        return ok2 and ret or nil;
    end
    print('[dlac] gear UI: gearimport.' .. tostring(fn) .. ' is unavailable.');
    return nil;
end

-- Augment dump: write all augmented gear to augdump.txt (share to identify unknown ids).
local _augStatus = nil;
local function dumpAugs()
    if not has.aug then _augStatus = 'Augment reader unavailable.'; return; end
    local ok, path, count, unk = pcall(gearOracle.dumpAugments);
    if ok and path ~= nil then
        _augStatus = string.format('Wrote %d augmented items to %s', count or 0, tostring(path));
        if unk ~= nil and #unk > 0 then
            _augStatus = _augStatus .. string.format('   |  %d UNKNOWN id(s): %s', #unk, table.concat(unk, ', '));
        end
        pcall(function() print('[dlac] ' .. _augStatus); end);
    else
        _augStatus = 'Aug dump failed (could not resolve char folder / write file).';
    end
end

-- ---------------------------------------------------------------------------
-- Profile migration: convert a LuaAshitacast <JOB>.lua from ffxi-lac to dlac.
-- (JOB_ABBR is defined up with the usability helpers.)
-- ---------------------------------------------------------------------------
local function readFileText(p) local f=io.open(p,'r'); if f==nil then return nil; end local t=f:read('*a'); f:close(); return t; end
local function writeFileText(p,t) local f=io.open(p,'w'); if f==nil then return false; end f:write(t); f:close(); return true; end

-- The LEGACY char base -- old <JOB>.lua files live here; the importers' door.
-- Delegates to profiles.charBase, the ONE sanctioned composer of that path
-- (purge Phase 4: the allowlist test pins it there and nowhere else).
local function charBase()
    local base = nil;
    pcall(function()
        local prof = require('dlac\\profiles');
        base = prof.charBase();
    end);
    return base;
end

-- The dlac data home: profiles.dataDir(), or NOTHING.
--
-- Both of these ended in `charBase()` until 2026-07-27 -- a legacy fallback
-- from the days when the engine flag decided where storage lived. Post-purge
-- it was not just wrong, it was UNREACHABLE: profiles.dataDir (nativeCharBase)
-- and profiles.charBase are the same charFolder() behind two roots, so they go
-- nil together and non-nil together. The fallback could only ever have fired
-- in a world where they diverge -- and in that world it would have pointed
-- dlac's writes at the read-only import tree. Nil is the honest answer: every
-- caller already treats it as "not logged in yet" and retries. (NE30 pins the
-- nil-together invariant this deletion rests on.)
local function dataDir()
    local ok, prof = pcall(require, 'dlac\\profiles');
    if ok and type(prof) == 'table' and type(prof.dataDir) == 'function' then
        local ok2, d = pcall(prof.dataDir);
        if ok2 and d ~= nil then return d; end
    end
    return nil;
end

-- The per-char home backups\ composes off. Same rule, same reason.
local function charRoot()
    local ok, prof = pcall(require, 'dlac\\profiles');
    if ok and type(prof) == 'table' and type(prof.charRoot) == 'function' then
        local ok2, r = pcall(prof.charRoot);
        if ok2 and r ~= nil then return r; end
    end
    return nil;
end

-- Engine-owned slot locks, read from the modestate mirror (__locks). The ENGINE is
-- the source of truth -- its session resets on LAC reload, so this view (unlike the
-- old addon-side _disabledSlots table, which outlived LAC reloads and made "Lock when
-- equipped" silently skip re-locking) can never go stale. Throttled to ~1 read/second.
-- ONE parse of the mirror per second, shared by every engine-owned display flag
-- it carries (__locks, and __naked since v122). Widened rather than copied: this
-- file is already the third reader of modestate.lua (priorityui and the engine's
-- own loadModeState are the others) and a fourth would be one throttle too many.
local _lockMirror = { at = -1, locks = {}, disabled = {}, naked = false, held = nil };
local function engineModestate()
    local now = os.time();
    if now == _lockMirror.at then return _lockMirror; end
    _lockMirror.at = now;
    local locks, disabled, naked, held = {}, {}, false, nil;
    pcall(function()
        local base = dataDir();
        if base == nil then return; end
        local chunk = loadfile(base .. 'modestate.lua');
        if chunk == nil then return; end
        local ok, t = pcall(chunk);
        if not ok or type(t) ~= 'table' then return; end
        if type(t.__locks) == 'table' then locks = t.__locks; end
        -- __disabled: free equip (ADR 0024). Same display-only contract as
        -- __locks -- the ENGINE owns the state, this is only a view of it.
        if type(t.__disabled) == 'table' then disabled = t.__disabled; end
        naked = (t.__naked == true);
        -- __held: the locked set (ADR 0022). Present only while one is held, so
        -- nil IS the "nothing locked" answer -- there is no lock COUNT to read
        -- any more, which is why the Sets tab button stopped being a toggle.
        if type(t.__held) == 'table' and type(t.__held.name) == 'string' then held = t.__held; end
    end);
    _lockMirror.locks, _lockMirror.disabled = locks, disabled;
    _lockMirror.naked, _lockMirror.held = naked, held;
    return _lockMirror;
end
local function engineLocks() return engineModestate().locks; end
local function engineDisabled() return engineModestate().disabled; end
local function engineNaked() return engineModestate().naked; end
local function engineHeld()  return engineModestate().held;  end

-- The job file of the job you are actually ON: <JOB>.lua path + its abbr (or
-- nil, nil). Setup, migration, shim repair and auto-seed take THIS one -- they
-- are about the job you are standing on, never the one you are reading (job
-- browsing, 2026-08-06). It also stays the "job not ready" gate: nil until
-- GetMainJob settles, which is what keeps id-0 'NON' from ever seeding.
local function liveJobFile()
    local base = charBase();
    if base == nil then return nil, nil; end
    local abbr = nil;
    pcall(function() abbr = JOB_ABBR[AshitaCore:GetMemoryManager():GetPlayer():GetMainJob()]; end);
    if abbr == nil then return nil, nil; end
    return base .. abbr .. '.lua', abbr;
end

-- The job file the EDITORS read and write: the BROWSED job when one is picked,
-- otherwise the live one. THE seam -- every file-shaped consumer already
-- resolves through this one injected helper (profilesets.loadRoot, triggersui's
-- trigFilePath and its group scan), which is why browsing costs them nothing.
-- profilesets even caches on jobFile() .. activeName(), so the key moves with
-- the selection and the browsed job's files re-parse on their own.
--
-- A browsed job still needs a character folder: with no base there is no file to
-- edit, browsing or not.
local function jobFile()
    local abbr = (jbrowse ~= nil) and jbrowse.selected() or nil;
    if abbr == nil then return liveJobFile(); end
    local base = charBase();
    if base == nil then return nil, nil; end
    return base .. abbr .. '.lua', abbr;
end

-- Setup / migration machinery: own module (dlac\setupui.lua). It gets the
-- file/profile helpers once (the profilesets.configure precedent); the Setup
-- button + plan popup below still render here and call setup.*.
local setup = require("dlac\\ui\\setupui");
setup.configure({
    -- LIVE, not browsed: shim state, auto-seed and migration all answer for the
    -- job you are standing on. Handing setupui the browsed job would let reading
    -- WAR's sets decide whether your WHM needs setting up.
    charBase = charBase, jobFile = liveJobFile, dataDir = dataDir, charRoot = charRoot,
    readFileText = readFileText, writeFileText = writeFileText,
    ui = ui,
    status = function(s) _augStatus = s; end,   -- the header status line
});

-- Arm/disarm the strip from the GUI (ADR 0021). Defined HERE, below the `setup`
-- local it calls -- placed any earlier it would capture a nil GLOBAL of that
-- name and throw inside the render path, the one failure a load test cannot see.
--
-- WHICH STATE OWNS THE ENGINE decides how it is sent: under the native flag the
-- engine lives in THIS Lua state, and a state never hears its own QueueCommand'd
-- commands -- a queued '/dl naked' would reach nobody. So call the module
-- directly there, and ONLY there: in legacy mode this state's dispatch copy is an
-- inert duplicate, and its saveModeState would clobber the LIVE engine's mirror
-- with an empty one.
local function setEngineNaked(on)
    if setup.isNative() then
        pcall(function() require('dlac\\dispatch').setNaked(on == true); end);
    else
        pcall(function()
            AshitaCore:GetChatManager():QueueCommand(1, (on == true) and '/dl naked' or '/dl dress');
        end);
    end
    _lockMirror.at = -1;                               -- re-read the mirror on the next frame
end

-- Free equip (ADR 0024) -- the Equipped tab's switch, all 16 slots. Same
-- which-state-owns-the-engine split as setEngineNaked directly above, and for
-- the same hard reason: a state never hears its OWN QueueCommand'd commands, so
-- under the native flag a queued '/dl disable' would reach nobody.
--
-- This REPLACED '/lac disable' on that checkbox. The old wiring was not merely
-- redundant: under the native engine LuaAshitacast is not the thing equipping
-- you, so the switch that says "stop auto-swapping my gear" did nothing at all.
local function setEngineFreeEquip(on)
    if setup.isNative() then
        pcall(function() require('dlac\\dispatch').setDisabled('all', on == true); end);
    else
        pcall(function()
            AshitaCore:GetChatManager():QueueCommand(1, (on == true) and '/dl disable all' or '/dl enable all');
        end);
    end
    _lockMirror.at = -1;                               -- re-read the mirror on the next frame
end

-- Reload LAC / Scan / Stage / Commit / Augs / Setup, right-aligned on the header row.

-- The "Teleports" header dropdown, tiered (Henrik, 2026-07-19): the
-- instant/panic strip on top (owned-only -- useitem.menu() already dropped the
-- rest), then "Teleport Earrings" / "Teleport Rings" cascading submenus (every
-- destination listed, dim when unowned), then "Other Teleports" (the utility
-- family, 2026-07-23 -- owned rows only, so the cascade hides itself until
-- you have one; Nexus Cape and the Shadow Lord Shirt joined it 2026-07-26,
-- leaving only the instant options up top), then the exp rings, then the two
-- quick windows (Hobby bar / Lockstyle). Fixed columns
-- (destination / item / charges / state) so the rows line up; colors follow
-- the house rules -- lit = equippable now, red = owned but stored, dim = not
-- owned -- plus an amber countdown while the enchant recharges (out of
-- charges). charges = "2/7" for charge-tracked items (Henrik: know at a
-- glance how much is left on the exp bands), red at 0.
--
-- Cascades: probe the BeginMenu binding, never assume (hard rule 2; floatgear
-- field-proved it in this install). Without it the groups fall back to flat
-- sections under dim headers -- the pre-revamp look.
local tpHasMenu = (imgui ~= nil)
    and (type(imgui.BeginMenu) == 'function') and (type(imgui.EndMenu) == 'function');

-- One menu row. key makes the invisible Selectable id unique across the
-- popup's sections and submenus.
local function renderTeleportRow(r, key)
    local id = r.id;
    if id == nil then                              -- not owned: the catalog still knows the icon
        local rec = lookupByName(r.name);
        id = rec and rec.Id or nil;
    end
    icons.renderIcon(id, 18);
    local clickable = (r.owned and r.avail);
    if imgui.Selectable('##tprow' .. key, false) and clickable then
        pcall(function() AshitaCore:GetChatManager():QueueCommand(1, r.cmd); end);
        imgui.CloseCurrentPopup();
    end
    -- ", 2/7 charges" tooltip suffix -- only for owned, charge-tracked items
    local chinfo = (r.owned and (r.maxch or 0) > 0 and r.charges ~= nil)
        and string.format(', %d/%d charges', r.charges, r.maxch) or '';
    if imgui.IsItemHovered() then
        if not r.owned then
            imgui.SetTooltip(r.name .. ' -- not owned.');
        elseif not r.avail then
            imgui.SetTooltip(string.format('%s is in %s -- move it to Inventory/Wardrobe to use it.', r.name, tostring(r.where)));
        elseif r.rem > 0 then
            imgui.SetTooltip(string.format('%s: recharging%s -- clicking now equips it and fires the moment it\'s ready  (%s).', r.name, chinfo, r.cmd));
        else
            imgui.SetTooltip(string.format('%s: ready%s  (%s).', r.name, chinfo, r.cmd));
        end
    end
    if r.grp == 'xp' then
        require('dlac\\ui\\rechargeui').render(r, key);
    end
    local col = COL.DIM;                           -- not owned
    if r.owned and r.avail then col = COL.USABLE;  -- lit
    elseif r.owned then col = COL.ERR; end         -- stored: red, as usual
    imgui.SameLine(30);
    imgui.TextColored(col, fmt.esc(r.label));
    imgui.SameLine(150);
    imgui.TextColored(COL.DIM, fmt.esc(r.name));
    -- The util tier's names run longer than the rest ("Federation Stables
    -- Scarf", 24 chars) -- its charges/state columns sit further right so the
    -- name never bleeds into them. Everything else keeps the original grid.
    local cCol = (r.grp == 'util') and 390 or 340;
    local sCol = (r.grp == 'util') and 455 or 400;
    if chinfo ~= '' then
        -- charges column: red at 0 -- the reuse countdown alone can't say
        -- "spent"; what 0 means (NPC recharge etc.) is the server's business,
        -- so the number just shows red without claiming a remedy.
        imgui.SameLine(cCol);   -- clear of the longest names (Federation/Republic Earring) + breathing room
        imgui.TextColored((r.charges > 0) and COL.DIM or COL.ERR,
            string.format('%d/%d', r.charges, r.maxch));
    elseif r.owned and (r.count or 0) > 1 then
        -- stackables (Instant Warp scrolls): the stack size rides the same
        -- column, so you know when you're down to your last one.
        imgui.SameLine(cCol);
        imgui.TextColored(COL.DIM, 'x' .. tostring(r.count));
    end
    imgui.SameLine(sCol);   -- state column, past the widest charges text (e.g. "30/30")
    if not r.owned then
        imgui.TextColored(COL.DIM, 'not owned');
    elseif not r.avail then
        imgui.TextColored(COL.ERR, fmt.esc(tostring(r.where)));
    elseif r.rem > 0 then
        local t = math.floor(r.rem);
        imgui.TextColored({ 1.0, 0.72, 0.25, 1.0 }, (t >= 3600)
            and string.format('%d:%02d:%02d', math.floor(t / 3600), math.floor(t / 60) % 60, t % 60)
            or  string.format('%d:%02d', math.floor(t / 60), t % 60));
    else
        imgui.TextColored(COL.USABLE, 'ready');
    end
end

-- A cascading group ("Teleport Earrings" / "Teleport Rings"). No fmt.esc on
-- the menu label -- menu labels are not format strings (floatgear's rule).
-- NO BeginChild anywhere in this chain: a child under a submenu makes ImGui
-- tear the whole popup down when the mouse travels (floatgear, field).
local function renderTeleportGroup(title, list, key)
    if #list == 0 then return; end
    if tpHasMenu then
        if imgui.BeginMenu(title .. '##tp' .. key) then
            for i, r in ipairs(list) do renderTeleportRow(r, key .. i); end
            imgui.EndMenu();
        end
    else
        imgui.TextColored(COL.HEADER, title);
        for i, r in ipairs(list) do renderTeleportRow(r, key .. i); end
    end
end

-- Open one gear helper's panel from ANYWHERE (/dl restock, the restock nudge):
-- show the window, one-shot select the Gear Helpers tab (uihost), land on the
-- detail view. automationsui is pcall-required, not captured (the autoui local
-- is declared far below -- hard rule 8: a forward reference here would be a
-- silent nil global).
function M.openAutomation(key)
    pcall(function()
        local au = require('dlac\\ui\\automationsui');
        if type(au.openDetail) == 'function' then au.openDetail(key); end
    end);
    pcall(host.selectTab, 'Gear Helpers');
    M.visible = true;
end

-- Quick WINDOWS (Henrik, 2026-07-26). The popup doubles as the floating quick
-- menu, so under the travel tiers ride the surfaces worth reaching for mid-play:
-- E-Box Restock (2026-07-30, Crystal Warriors only), the Hobby bar and
-- Lockstyle. One row each -- click opens it and closes the popup.
--
-- WHAT WAS HERE (2026-07-20 -> 2026-07-26): "Automations", "HELM" and "Fishing"
-- cascades -- the automations list with right-click toggles, the four gathering
-- categories, the fishing rod/bait readout. Removed on Henrik's call. The hobby
-- bar IS Craft/HELM/Fishing/Chocobo in one window (ADR 0017), so two of those
-- three cascades were a second drawing of controls that already live one click
-- away, and the third belongs on the Automations tab it linked to.
--
-- Rows, not cascades: there is nothing to fold: the window is the content. The
-- ACTION goes through menuui.activate by DEFAULT -- the same seam the Menu rows
-- use -- so "what the Lockstyle row does" has exactly one definition (menuui is
-- configured at gearui load, and the call is pcall'd, so a headless frame just
-- no-ops).
--
-- `icon` and `fn` are the OPT-OUTS, both nil for a plain Menu row: a row whose
-- art is not named after its key passes the asset basename, and a row that opens
-- something menuui does not own (the Gear Helpers panels) passes its own action.
-- Defaulting both to the key keeps the common case one argument long, and keeps
-- "the Lockstyle row" a single definition.
local function renderQuickWindowRow(key, label, tip, icon, fn)
    -- The Menu's own art, at teleport-row size, through filetex.handle (it
    -- retains the texture OBJECT -- storing a bare handle is the dangling-pointer
    -- crash). Missing PNG -> a Dummy of the same size, so the label column holds.
    local drew = false;
    pcall(function()
        local h = require('dlac\\ui\\filetex').handle(icon or key);
        if h == nil then return; end
        imgui.Image(h, { 18, 18 });
        drew = true;
    end);
    if not drew then imgui.Dummy({ 18, 18 }); end
    imgui.SameLine(0, 6);
    if imgui.Selectable('##tpqw' .. key) then
        if fn ~= nil then pcall(fn);
        else pcall(function() require('dlac\\ui\\menuui').activate(key); end); end
        imgui.CloseCurrentPopup();
    end
    if imgui.IsItemHovered() then imgui.SetTooltip(tip); end
    imgui.SameLine(30);
    imgui.TextColored(COL.USABLE, label);
end

local function renderTeleportsPopup()
    -- Position memory (Henrik, 2026-08-10): a menu you DRAGGED reopens where you
    -- left it -- both doors, kept across logons (uiflags tmx/tmy) -- while one
    -- you never moved keeps the default at-click placement. Appearing-cond, so
    -- a live drag always wins over the pin.
    if type(ui._tpMenuPos) == 'table' then
        imgui.SetNextWindowPos({ ui._tpMenuPos[1], ui._tpMenuPos[2] }, ImGuiCond_Appearing or 8);
    end
    -- The drag-settle debounce (idlefloat's _MovedAt trick: one uiflags write per
    -- settled drag, not 60/s) -- checked OUTSIDE the open gate, so the save still
    -- lands when the drag ended by closing the menu.
    if ui._tpMenuMovedAt ~= nil and os.clock() >= ui._tpMenuMovedAt then
        ui._tpMenuMovedAt = nil;
        ui._flagsDirty = true;
    end
    if not imgui.BeginPopup('##dlac_teleports') then return; end
    -- The controller's close combo (feature\padnav): a popup can only be
    -- closed from inside itself, so the request arrives as a flag.
    if ui._tpClose ~= nil then imgui.CloseCurrentPopup(); end
    ui._tpDrawn = true;   -- padnav's host reads this: its quick menu is on screen
    -- Only a MOVE pins the menu. The baseline is wherever this open APPEARED
    -- (the click spot, or the pin), so "position differs from baseline" can
    -- never turn the default placement into an accidental pin. Fresh opens are
    -- detected by the render gap -- an open popup draws every frame.
    pcall(function()
        local px, py = imgui.GetWindowPos();
        if type(px) == 'table' then py = (px[2] or px.y); px = (px[1] or px.x); end
        if type(px) ~= 'number' or type(py) ~= 'number' then return; end
        px, py = math.floor(px), math.floor(py);
        local now = os.clock();
        if now - (ui._tpMenuSeenAt or -10) > 0.25 then ui._tpMenuBase = { px, py }; end
        ui._tpMenuSeenAt = now;
        local b = ui._tpMenuBase;
        if type(b) == 'table' and (b[1] ~= px or b[2] ~= py)
           and (type(ui._tpMenuPos) ~= 'table' or ui._tpMenuPos[1] ~= px or ui._tpMenuPos[2] ~= py) then
            ui._tpMenuPos = { px, py };
            ui._tpMenuMovedAt = now + 1;
        end
    end);
    -- (The "click: equip + use when the game says ready" helper line lived beside
    -- this header until 2026-08-10 -- Henrik: gone; the footer's Reset position
    -- button took its place, and every row explains itself on hover.)
    imgui.TextColored(COL.HEADER, 'Teleports');
    -- DLAC UI (Henrik, 2026-11-15): the main window, from the header's right
    -- end -- the floating button is on screen when the window is not, so this
    -- is the shortcut to it. Same toggle as /dl.
    --
    -- Right-aligned off the LIVE width, which in an AlwaysAutoResize popup can
    -- feed back on itself (profilesmenu's crawl). It cannot here: the button
    -- ends 12px short of the edge and the window pads only 8, so the width this
    -- row asks for is always under the width it measured.
    do
        local bw, x = 70, 110;      -- 110: clear of the 'Teleports' header text
        pcall(function()
            local tw = imgui.CalcTextSize('DLAC UI');
            if type(tw) == 'number' and tw > 0 then bw = tw + 16; end
        end);
        pcall(function()
            local ww = imgui.GetWindowWidth();
            if type(ww) == 'number' and ww - bw - 12 > x then x = ww - bw - 12; end
        end);
        imgui.SameLine(x);
        if imgui.SmallButton('DLAC UI##tpdlacui') then
            M.visible = not M.visible;
            imgui.CloseCurrentPopup();
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Open or close the dlac window (the same as typing /dl).');
        end
    end
    imgui.Separator();
    local rows = {};
    pcall(function() rows = useit.menu() or {}; end);
    -- Split into the popup's tiers by the rows' grp tag (useitem owns the tag).
    local top, ears, rings, utils, xps = {}, {}, {}, {}, {};
    for _, r in ipairs(rows) do
        if     r.grp == 'ear'  then ears[#ears + 1]   = r;
        elseif r.grp == 'ring' then rings[#rings + 1] = r;
        elseif r.grp == 'util' then utils[#utils + 1] = r;
        elseif r.grp == 'xp'   then xps[#xps + 1]     = r;
        else                        top[#top + 1]     = r; end
    end
    for i, r in ipairs(top) do renderTeleportRow(r, 't' .. i); end
    if #top > 0 then imgui.Separator(); end
    renderTeleportGroup('Teleport Earrings', ears, 'e');
    renderTeleportGroup('Teleport Rings', rings, 'r');
    -- The utility family (Maat's Cap, Ducal Guard's Ring, stables gear, the
    -- seasonal suits...): owned rows only, so the whole cascade vanishes when
    -- you have none (renderTeleportGroup skips empty lists).
    renderTeleportGroup('Other Teleports', utils, 'u');
    if #xps > 0 then
        -- Exp rings stay a flat section under the teleports (Henrik);
        -- useitem.menu() already dropped the unowned ones.
        imgui.Separator();
        imgui.TextColored(COL.HEADER, 'Exp rings');
        for i, r in ipairs(xps) do renderTeleportRow(r, 'x' .. i); end
    end
    -- Quick windows (Henrik, 2026-07-26): the popup is the floating quick menu,
    -- not just travel, so E-Box Restock, the Hobby bar and Lockstyle ride under
    -- the travel tiers. No cascade and no BeginMenu fallback to think about --
    -- these are plain rows that open something and close the popup.
    imgui.Separator();
    -- Server-pack quick rows ride ABOVE the Hobby bar (the E-Box Restock
    -- row's old seat, Henrik 2026-07-30; ADR 0035 moved the row itself into
    -- the CEXI pack): each helper a pack module registered that carries a
    -- quick spec and passes its own want() gate. Not windows like the two
    -- below: each panel lives on the Gear Helpers tab, so the row opens it
    -- through openAutomation -- the one door the /dl jumps already use.
    pcall(function()
        local auto = require('dlac\\ui\\automationsui');
        if type(auto.extraHelpers) ~= 'function' then return; end
        for _, spec in ipairs(auto.extraHelpers()) do
            local wantOk = true;
            if type(spec.want) == 'function' then
                local wok, w = pcall(spec.want);
                wantOk = wok and w == true;
            end
            if wantOk and type(spec.quick) == 'table' then
                renderQuickWindowRow(spec.key, spec.quick.label or spec.key,
                    spec.quick.tip or '', spec.quick.icon,
                    function() M.openAutomation(spec.key); end);
            end
        end
    end);
    renderQuickWindowRow('hobbybar', 'Hobby bar',
        'Show/hide the hobby bar -- Craft, HELM, Fishing and Chocobo controls in\none window (one hobby active at a time).');
    renderQuickWindowRow('lockstyle', 'Lockstyle',
        'Open the Lockstyle window -- your 30 saved looks for this job: apply one,\nsave the marked box, set the town style.');
    -- Job helpers for the CURRENT jobs (Henrik, 2026-08-04): a cascade under
    -- the quick windows -- the main job's helpers first, then the sub job's
    -- for helpers left sub-applicable (the framework's per-helper switch on
    -- the Job Helpers tab, default include). Choosing one OPENS it: a module
    -- with an `open` hook opens its own surface (Bludex pops its window); a
    -- panel-only helper jumps to its Panel -- the openAutomation shape. The
    -- whole cascade vanishes when nothing is installed for these jobs, and a
    -- silenced (pill-off) helper is not offered. Function-scoped requires
    -- inside one pcall (hard rule 1; a headless frame no-ops).
    pcall(function()
        local jh = require('dlac\\feature\\jobhelpers');
        local entries = jh.menuEntries();
        if #entries == 0 then return; end
        local function jhRow(e, key)
            imgui.Dummy({ 18, 18 });        -- no per-helper art; the column holds
            imgui.SameLine(0, 6);
            if imgui.Selectable('##tpjh' .. key) then
                if not jh.openHelper(e.id) then
                    pcall(function() require('dlac\\ui\\jobhelpersui').select(e.id); end);
                    pcall(host.selectTab, 'Job Helpers');
                    M.visible = true;
                end
                imgui.CloseCurrentPopup();
            end
            if imgui.IsItemHovered() then
                imgui.SetTooltip('Open ' .. fmt.esc(e.label)
                    .. ((e.via == 'sub') and (' (' .. e.job .. ' is your sub job).') or '.'));
            end
            imgui.SameLine(30);
            imgui.TextColored(COL.USABLE, fmt.esc(e.label));
            if e.via == 'sub' then
                imgui.SameLine(150);
                imgui.TextColored(COL.DIM, fmt.esc(e.job .. ' sub'));
            end
        end
        if tpHasMenu then
            if imgui.BeginMenu('Job helpers##tpjh') then
                for i, e in ipairs(entries) do jhRow(e, i); end
                imgui.EndMenu();
            end
        else
            imgui.Separator();
            imgui.TextColored(COL.HEADER, 'Job helpers');
            for i, e in ipairs(entries) do jhRow(e, i); end
        end
    end);
    -- The most recently eaten foods you still carry (2026-07-30). They belong
    -- HERE more than anywhere: this popup is the floating quick menu, and "my food
    -- just wore off" happens mid-fight with the main window shut. ONE definition,
    -- shared with the Menu's own food section (ui\menuui.renderFoodSection) -- only
    -- the row geometry differs, to match the quick rows above. Draws nothing when
    -- there is nothing to eat, so the popup is unchanged for a player who never has.
    pcall(function()
        require('dlac\\ui\\menuui').renderFoodSection({
            iconW = 18, labelX = 30, rowH = 0, col = COL.USABLE, dim = COL.DIM });
    end);
    -- Footer: pin/unpin the PF-style floating button. The same menu renders from
    -- the floating button itself, so it is removable from EITHER place.
    imgui.Separator();
    ui._tpFloatBox = ui._tpFloatBox or { false };
    ui._tpFloatBox[1] = (ui._tpFloat == true);
    if imgui.Checkbox('Floating button##tpfloat', ui._tpFloatBox) then
        ui._tpFloat = (ui._tpFloatBox[1] == true);
        ui._flagsDirty = true;
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Pin a small always-on-screen Teleports button (PartyFinder-style).\nIt shares one draggable tray with the E-Box crates -- drag the tray\'s\nedge to move them together. Untick -- here or in the floating menu\nitself -- to remove it. Remembered across sessions.');
    end
    -- Reset position (Henrik, 2026-08-10 -- the header helper text's successor):
    -- forget the remembered spot, back to opening beside the click. Closes the
    -- menu so the very next open demonstrates the answer.
    imgui.SameLine(0, 14);
    if imgui.SmallButton('Reset position##tpmenupos') then
        ui._tpMenuPos = nil; ui._tpMenuBase = nil; ui._tpMenuMovedAt = nil;
        ui._flagsDirty = true;
        imgui.CloseCurrentPopup();
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Forget the remembered menu spot -- it opens beside your click again.\nDrag the menu anywhere and it remembers the new spot (kept across logons).');
    end
    imgui.EndPopup();
end

-- Header buttons, right-aligned. Reload LAC is always shown. Scan/Stage/Commit/Augs are
-- dev-only now that auto-sync keeps gear.lua current, so they appear only in debug mode.
-- Setup shows only while the current job still needs it (or in debug mode). The visible set
-- is measured each frame so the row stays right-aligned no matter which buttons are present.
local function renderHeaderButtons()
    local gap = 4;
    -- Native (ADR 0015): setup need = storage not yet created (no shim to judge).
    -- Legacy: the job shim is not the clean managed shim, or storage is missing
    -- (a dlac-wired job with no profile storage yet -- migration pending; a
    -- veteran keeping a hand-written job file ALONGSIDE storage is a supported
    -- choice, not a warning state). setupui.needsSetup encapsulates both.
    local needSetup = setup.needsSetup();

    -- (The Reload-LAC watcher lived here until 2026-07-24. It existed only to turn
    -- the "Reload LAC" button red, and that button is gone: legacy LuaAshitacast is
    -- no longer a design consideration, and under the native engine the red state
    -- could never arm -- both of its arm sites are legacy-only setupui paths.)

    local btns = {};
    do   -- THE MENU (2026-07-24). Stands exactly where "Reload LAC" stood. Everything
         -- that used to sit LEFT of it -- Lockstyle, Macro book, Hobby bar, Teleports,
         -- the level override -- now lives inside it, along with Settings and the
         -- debug-only developer rows. Profiles and Migrate deliberately stay outside.
         -- The rows, their popups and the Settings panel all live in ui\menuui.lua
         -- (hard rule 1: new UI is a module, gearui gains no chunk locals).
        -- Guarded: renderHeaderButtons runs UNGUARDED inside imgui.Begin, so a module
        -- that failed to load must cost its own button, never the whole frame.
        local mn = nil;
        pcall(function() mn = require('dlac\\ui\\menuui'); end);
        if mn ~= nil and type(mn.headerButton) == 'function' then
            btns[#btns+1] = mn.headerButton();
        end
    end
    -- Lockstyle / Macro book / Hobby bar / Teleports / Level override moved INTO the
    -- Menu on 2026-07-24, and so did the debug quartet (Scan/Stage/Commit/Augs).
    -- "Reload LAC" was deleted outright with them.
    --
    -- The ONE thing that stays out here is the in-flight ABORT: while a teleport /
    -- ring use is pending, the header grows a red STOP button. That is transient
    -- STATE, and state must not hide behind a click -- the same reasoning that
    -- killed Reload LAC keeps this visible. It costs nothing when idle: no pending
    -- use, no button.
    if useit ~= nil then
        local pend = nil;
        pcall(function() pend = (type(useit.pending) == 'function') and useit.pending() or nil; end);
        if pend ~= nil then
            btns[#btns+1] = { w = 26,
              render = function()
                  local clicked = imgui.Button('##hdrtpstop', { require('dlac\\ui\\uiscale').px(26), require('dlac\\ui\\uiscale').px(22) });
                  pcall(function()
                      local x, y = imgui.GetItemRectMin();
                      if type(x) == 'table' then y = (x[2] or x.y); x = (x[1] or x.x); end
                      local dl = imgui.GetWindowDrawList();
                      dl:AddCircleFilled({ x + 13, y + 11 }, 8, imgui.GetColorU32({ 0.85, 0.20, 0.20, 1.0 }), 12);
                      dl:AddRectFilled({ x + 9, y + 9 }, { x + 17, y + 13 }, imgui.GetColorU32({ 1, 1, 1, 0.95 }));
                  end);
                  if imgui.IsItemHovered() then
                      imgui.SetTooltip(string.format('ABORT %s  (%s)', tostring(pend.name), tostring(pend.cancel)));
                  end
                  if clicked and pend.cancel ~= nil then
                      pcall(function() AshitaCore:GetChatManager():QueueCommand(1, pend.cancel); end);
                  end
              end };
        end
    end
    -- Same law as the ABORT above, and a stronger case for it: while naked you
    -- are wearing nothing and may not be able to SEE it -- the server keeps a
    -- lockstyle per slot and styles survive having no armor, so a styled
    -- character looks fully dressed while stripped. A standing claim you cannot
    -- see and did not remember arming is how you lose a fight. Costs nothing when
    -- off: not naked, no button.
    if engineNaked() then
        btns[#btns+1] = { l = 'NAKED', w = 74, red = true,
            tip = 'Every slot is being held EMPTY (/dl naked). Click to get dressed.',
            fn = function() setEngineNaked(false); end };
    end
    if needSetup or sf.flags.debug then
        -- 'Migrate', not 'Setup' (Henrik's ruling, 07-23): the button only ever
        -- shows for a legacy-mode user with dlac data, and migration IS its one
        -- job. Width per the themed-font law (~9.5px/char + 16px, or it clips).
        btns[#btns+1] = { l = 'Migrate', w = 84, red = needSetup,
            tip = 'Migrate to dlac\'s native engine. Clicking only shows what will happen,\nin plain words -- nothing is touched until you press Commit in the popup.',
            fn = function()
                -- THE MIGRATION BOX (issue #91). The Setup button exists for exactly
                -- ONE reason now: migrate a legacy-mode user with dlac data to the
                -- native engine. Fresh installs are auto-set-up and never see it.
                -- Function-scoped throughout (gearui's chunk is at the 200-local cap).
                local base = charBase();
                local jf, abbr = liveJobFile();   -- migration is about the job you are ON
                if base == nil or jf == nil then _augStatus = 'Setup: log in first (no character/job).'; return; end
                local plan = { mode = 'migrate', abbr = abbr, title = 'Migrate to the native engine', lines = {} };
                local L = plan.lines;
                local function add(c, t) L[#L + 1] = { c = c, t = t }; end
                -- NATIVE (debug-only reach -- needsSetup is false under the flag):
                -- dlac already equips your gear, so there is nothing to migrate.
                if setup.isNative() then
                    plan.mode = 'noop';
                    plan.title = 'Native engine is on';
                    add('txt', 'dlac already equips your gear itself. There is nothing to set up or migrate --');
                    add('dim', 'a fresh job auto-seeds its starter sets and triggers on its own.');
                    ui._setupPlan = plan;
                    ui._setupOpen = true;
                    return;
                end
                -- THE MIGRATION BOX: three parts + the hard rule, verbatim-clear.
                add('head', 'Migrate to the native engine -- dlac equips your gear itself now.');
                add('txt', 'WHAT YOU SHOULD DO');
                add('txt', '  Migrate to the native engine. After Commit:  /addon unload luashitacast  and');
                add('txt', '  remove LuaAshitacast from your autoload -- dlac equips your gear itself now.');
                add('txt', 'WHAT COMMIT WILL DO');
                add('txt', '  Copy ALL your dlac data (profiles, sets, triggers, gear, lockstyles, weights)');
                add('txt', '  to dlac\'s own home under config\\addons\\dlac\\.');
                add('head', '  COPY-ONLY: nothing under luashitacast\\ is moved, changed, or deleted, and you');
                add('head', '  can flip back any time with  /dl engine native off.');
                add('txt', '  Your old job files and backups stay where they are and remain importable');
                add('dim', '   ("Copy from" in the Sets tab, "Scan my Lua" in Groups -- both keep reading them).');
                add('txt', '  Then write the Engine flag native = true. On the next reload dlac\'s native');
                add('txt', '  engine takes over equipping.');
                add('txt', 'WHY');
                add('txt', '  dlac no longer depends on LuaAshitacast; one engine must own your gear.');
                add('txt', '  Running both makes them fight over your equipment.');
                add('err', 'It\'s either LAC or DLAC -- never both at once. Once migrated, do NOT run LuaAshitacast.');
                ui._setupPlan = plan;
                ui._setupOpen = true;
            end };
    end

    local total = 0;
    for i, b in ipairs(btns) do total = total + b.w + (i > 1 and gap or 0); end
    local x = imgui.GetWindowWidth() - total - 12;
    if x < 4 then x = 4; end
    for i, b in ipairs(btns) do
        if i == 1 then imgui.SameLine(x); else imgui.SameLine(0, gap); end
        local red = b.red and ImGuiCol_Button ~= nil;
        if red then imgui.PushStyleColor(ImGuiCol_Button, { 0.72, 0.18, 0.18, 1.0 }); end
        if b.render ~= nil then
            b.render();                                -- self-drawn (icon buttons)
        elseif imgui.Button(b.l .. '##hdr', { b.w, 22 }) then
            b.fn();
        end
        if red then imgui.PopStyleColor(1); end
        if b.tip ~= nil and imgui.IsItemHovered() then imgui.SetTooltip(b.tip); end
    end
    if macrob ~= nil then pcall(macrob.renderPopup); end
    if useit ~= nil then
        if ui._tpOpen then imgui.OpenPopup('##dlac_teleports'); ui._tpOpen = nil; end
        pcall(renderTeleportsPopup);
    end
    -- The Menu itself, the level override (now a TYPED number, committed once) and
    -- the Settings panel. All three are ordinary window-scope popups drawn by
    -- ui\menuui.lua; picking a Menu row CLOSES the menu and arms its target, so no
    -- popup is ever nested inside another (the Teleports cascade below would tear
    -- down the whole chain if it were).
    pcall(function() require('dlac\\ui\\menuui').renderPopups(); end);

    -- Setup plan popup: what WILL happen, in plain words; nothing runs until
    -- Commit at the bottom. (BeginPopup, not Modal: clicking outside cancels.)
    if ui._setupOpen then imgui.OpenPopup('##dlac_setupplan'); ui._setupOpen = nil; end
    if imgui.BeginPopup('##dlac_setupplan') then
        local p = ui._setupPlan;
        if p == nil then imgui.CloseCurrentPopup(); imgui.EndPopup(); return; end
        imgui.TextColored(COL.HEADER, tostring(p.title));
        imgui.Separator();
        imgui.BeginChild('##dlac_setupplanbody', { 810, math.min(400, 24 + #p.lines * 20) }, false);
        for _, ln in ipairs(p.lines) do
            local col = (ln.c == 'dim' and COL.DIM) or (ln.c == 'head' and COL.SCORE)
                     or (ln.c == 'err' and COL.ERR) or COL.USABLE;
            fmt.textWrapped(col, ln.t);   -- wrapped: the popup stays narrow, lines reflow
        end
        imgui.EndChild();
        imgui.Separator();
        -- 'noop' (native, debug-only): nothing to do -- just a Close button.
        if p.mode == 'noop' then
            if imgui.Button('Close##dlac_setupno', { require('dlac\\ui\\uiscale').px(90), require('dlac\\ui\\uiscale').px(26) }) then
                ui._setupPlan = nil;
                imgui.CloseCurrentPopup();
            end
            imgui.EndPopup();
            return;
        end
        fmt.textWrapped(COL.DIM, 'Nothing has been touched yet. Commit copies your data and flips the engine flag; Cancel closes.');
        if imgui.Button('Commit (migrate to native)##dlac_setupgo', { require('dlac\\ui\\uiscale').px(240), require('dlac\\ui\\uiscale').px(26) }) then
            ui._setupPlan = nil;
            imgui.CloseCurrentPopup();
            -- The migration Commit (setupui): copy-only storage move + flag write +
            -- the unload/reload checklist. The GUI twin of /dl engine native on.
            pcall(function() setup.migrateToNative(); end);
        end
        imgui.SameLine(0, 8);
        if imgui.Button('Cancel##dlac_setupno', { require('dlac\\ui\\uiscale').px(90), require('dlac\\ui\\uiscale').px(26) }) then
            ui._setupPlan = nil;
            imgui.CloseCurrentPopup();
        end
        imgui.EndPopup();
    end
end

-- ---------------------------------------------------------------------------
-- Row renderers.
-- ---------------------------------------------------------------------------

-- (qtyTag / nameWidthOf moved to dlac\\gearfmt.lua with the other formatters.)

-- (renderAltRow / renderBrowseRow moved to dlac\equippedui.lua.)

-- The classic 4x4 equipment grid (Main/Sub/Range/Ammo // Head/Neck/Ear1/Ear2 //
-- Body/Hands/Ring1/Ring2 // Back/Waist/Legs/Feet -- EQUIP_SLOTS is already in
-- this order), icon-only boxes like the game's own equip window. Each box is a
-- BUTTON that selects the slot for editing; the item's full info stays on hover.
-- Empty slots show the slot's short name; the selected slot gets a gold box.
-- getText(sl) feeds only the hover line now (the boxes carry no inline text).
local SLOT_BOX = 40;                  -- outer box; the icon fills it minus the frame pad
-- opts (all optional, added for the floating gear window -- old callers pass nothing
-- and keep the exact previous behavior):
--   boxColorOf(sl) -> {r,g,b,a} to override the box color for that slot (pins go red)
--   noteOf(sl) -> a warning line appended to that slot's hover card. Slot-scoped
--     rather than item-scoped on purpose: "the Head is reserved by your Body" is a
--     fact about THIS set, which the Head item's own record cannot possibly know.
--   onRightClick(label) -> called on RMB over a slot. It only REPORTS: OpenPopup and
--     BeginPopup have to share a window scope, and this grid lives inside its own
--     BeginChild, so the caller raises a flag here and opens the popup at ITS level.
--   tight -> boxes touch (equipmon's look): no spacing between them and no padding
--     inside the child, so the grid measures EXACTLY 4*box square and the caller
--     can auto-size a chrome-less window to it.
--   box -> outer box size in px (default SLOT_BOX). The icon and the frame pad
--     scale WITH it, so the grid is one knob wide; at the default it reproduces
--     the old 40/32/4 numbers exactly.
--   crossOf(sl) -> true to strike that slot out with a red X. A fact about the
--     SLOT and not about the piece in it, which is why it is here and not in
--     the item card: the server's encumbrance says nothing can go in, whatever
--     is currently sitting there.
--   countOf(sl) -> remaining stack count to draw in the slot's bottom-right corner.

-- The strike-out itself: equipmon's encumber overlay, drawn in lines rather
-- than from a texture (dlac ships no image assets, and a cross is four lines).
-- Two strokes per diagonal -- a near-black one, then the red on top -- so it
-- stays readable over a pale icon as well as a dark one.
--
-- AddLine, four arguments, a TABLE per point: the call shape uistyle's
-- underline has already field-proven in this binding. Nothing here invents a
-- signature -- an AddRect with six arguments drew nothing in this client and
-- did it silently (see floatgear's note), and a silent indicator is worse than
-- no indicator at all.
--
-- The ARITHMETIC is split out and exported (crossGeom) while the four draw
-- calls are not, because those are the two different kinds of wrong: the call
-- shape is borrowed verbatim from a proven site and is either right everywhere
-- or nowhere, whereas the inset and stroke are new, scale with the size slider
-- from 20px to 120px, and can be quietly off at one end of that range.
-- IS THE SERVER HOLDING THIS SLOT SHUT? The encumbrance bits off the job-info
-- packet, which equipengine reads and the resolver already obeys. Lives here
-- rather than in either window because BOTH ask now (the floating bar and the
-- Equipped tab), and two copies of this could drift into striking out different
-- boxes on two surfaces showing the same character.
--
-- ONE chunk local, via the IIFE (the floatgear ffi pattern): this file is the
-- one with a 200-local ceiling to respect, and a bare `local _eng` beside it
-- would spend two for no gain. The module is resolved at CALL time and cached
-- -- the feature modules load on their own schedule, so a load-time capture
-- would be a load-order contract for nothing. false on every failure: a missing
-- engine means no cross, never a dead grid.
local encumbered = (function()
    local eng = nil;
    return function(equipIdx)
        if eng == nil then
            local ok, m = pcall(require, "dlac\\feature\\equipengine");
            if not ok or type(m) ~= 'table' or type(m.isEncumbered) ~= 'function' then return false; end
            eng = m;
        end
        local ok, v = pcall(eng.isEncumbered, equipIdx);
        return ok and v == true;
    end;
end)();

local function crossGeom(box)
    local b = math.floor(tonumber(box) or SLOT_BOX);
    if b < 12 then b = 12; end                                 -- renderSlotGrid's own floor
    local m = math.max(2, math.floor(b * 0.16));               -- inset from the frame
    local w = math.max(2, math.floor(b * 0.09 + 0.5));         -- stroke
    if m * 2 >= b - 2 then m = math.max(1, math.floor(b / 4)); end   -- never inside out
    return m, w, b;
end

local function drawSlotCross(box)
    pcall(function()
        local x, y = imgui.GetItemRectMin();
        if type(x) == 'table' then y = (x[2] or x.y); x = (x[1] or x.x); end
        if type(x) ~= 'number' or type(y) ~= 'number' then return; end
        local dl = imgui.GetWindowDrawList();
        if dl == nil or type(dl.AddLine) ~= 'function' then return; end
        local m, w, b = crossGeom(box);
        local x1, y1, x2, y2 = x + m, y + m, x + b - m, y + b - m;
        local dark = imgui.GetColorU32({ 0.06, 0.0, 0.0, 0.85 });
        local red  = imgui.GetColorU32({ 0.90, 0.13, 0.13, 1.0 });
        dl:AddLine({ x1, y1 }, { x2, y2 }, dark, w + 2);
        dl:AddLine({ x2, y1 }, { x1, y2 }, dark, w + 2);
        dl:AddLine({ x1, y1 }, { x2, y2 }, red, w);
        dl:AddLine({ x2, y1 }, { x1, y2 }, red, w);
    end);
end

local function renderSlotGrid(idPrefix, gridHeight, selectedLabel, getItemId, getText, onClick, hoverRec, gridW, opts)
    opts = opts or {};
    local gap = opts.tight and 0 or 4;
    -- No explicit box = a tab's grid (Sets, Equipped): it follows the UI scale,
    -- height included, so a slot's text label fits its box at 150%. The floating
    -- window passes its own box and is left alone.
    if opts.box == nil then gridHeight = require('dlac\\ui\\uiscale').px(gridHeight); end
    local BOX = math.floor(tonumber(opts.box) or require('dlac\\ui\\uiscale').px(SLOT_BOX));
    if BOX < 12 then BOX = 12; end                 -- below this the icon vanishes
    local PAD = math.max(1, math.floor(BOX * 0.1 + 0.5));   -- 4 at BOX=40
    local IMG = BOX - PAD * 2;                              -- 32 at BOX=40
    -- Both vars must be pushed BEFORE BeginChild: WindowPadding is read when the
    -- child window opens, and it is what would otherwise inset the 4x4 inside its
    -- own box and clip the last row.
    if opts.tight then
        imgui.PushStyleVar(ImGuiStyleVar_WindowPadding, { 0, 0 });
        imgui.PushStyleVar(ImGuiStyleVar_ItemSpacing, { 0, 0 });
    end
    if opts.backgroundAlpha ~= nil then
        imgui.PushStyleColor(ImGuiCol_ChildBg, { 0, 0, 0, 0 });
    end
    imgui.BeginChild('##' .. idPrefix .. '_grid', { gridW or -1, gridHeight }, false);
    if opts.backgroundAlpha ~= nil then imgui.PopStyleColor(); end
    local boxBg = { 0.10, 0.10, 0.13, 1.0 };
    local boxSel = { 0.42, 0.36, 0.16, 1.0 };          -- gold: the slot being edited
    -- Once per grid, not once per slot (13e): the faded button surfaces are the
    -- same for all sixteen -- three colours and a border pushed sixteen times a
    -- frame were ~60 ImGui calls for one look. Same for the icon geometry.
    local imgSz, uv0, uv1, tint = { IMG, IMG }, { 0, 0 }, { 1, 1 }, { 1, 1, 1, 1 };
    local boxSz = { BOX, BOX };
    if opts.backgroundAlpha ~= nil then
        local alpha = opts.backgroundAlpha;
        imgui.PushStyleColor(ImGuiCol_Button, { 0.18, 0.18, 0.22, alpha });
        imgui.PushStyleColor(ImGuiCol_ButtonHovered, { 0.28, 0.28, 0.35, alpha });
        imgui.PushStyleColor(ImGuiCol_ButtonActive, { 0.35, 0.35, 0.42, alpha });
        imgui.PushStyleVar(ImGuiStyleVar_FrameBorderSize, 0);
    end
    for i, sl in ipairs(EQUIP_SLOTS) do
        local selected = (selectedLabel == sl.label);
        local clicked = false;
        imgui.PushID(idPrefix .. '_' .. sl.label);
        local id = getItemId(sl);
        local handle = icons.handleOf(id);
        local box = (opts.boxColorOf ~= nil) and opts.boxColorOf(sl) or nil;
        if box == nil then box = selected and boxSel or boxBg; end
        -- Fade only the button surfaces. Global style alpha would fade the gear
        -- textures and tooltips too. The faded button colours are pushed once
        -- around the whole grid (above); the box itself fades per slot.
        if opts.backgroundAlpha ~= nil then
            box = { box[1], box[2], box[3], box[4] * opts.backgroundAlpha };
        end
        if handle ~= nil then
            clicked = imgui.ImageButton(handle, imgSz, uv0, uv1, PAD, box, tint);
        else
            local vrec = (hoverRec ~= nil) and hoverRec(sl) or nil;
            local isVirt = (vrec ~= nil and vrec.Virtual == true);
            local wheel = math.floor(BOX * 0.7);          -- 28 at BOX=40
            imgui.PushStyleColor(ImGuiCol_Button, box);
            local textColor = COL.LOCKED;
            if opts.backgroundAlpha ~= nil then
                textColor = { textColor[1], textColor[2], textColor[3], textColor[4] * opts.backgroundAlpha };
            end
            imgui.PushStyleColor(ImGuiCol_Text, textColor);
            clicked = imgui.Button(isVirt and ('##vbox' .. sl.label) or sl.short, boxSz);
            imgui.PopStyleColor(2);
            if isVirt then   -- the element wheel over the button (virtuals have no texture)
                pcall(function()
                    local x, y = imgui.GetItemRectMin();
                    if type(x) == 'table' then y = (x[2] or x.y); x = (x[1] or x.x); end
                    icons.drawElementWheel(wheel, x + (BOX - wheel) / 2, y + (BOX - wheel) / 2);
                end);
            end
        end
        -- The X goes on AFTER the button, so it lands over the icon: within one
        -- draw list, later is on top. Same order drawElementWheel relies on.
        if opts.crossOf ~= nil and opts.crossOf(sl) == true then drawSlotCross(BOX); end
        local count = opts.countOf and opts.countOf(sl);
        if count ~= nil then
            local text = tostring(count);
            local x, y = imgui.GetItemRectMin();
            if type(x) == 'table' then y = (x[2] or x.y); x = (x[1] or x.x); end
            local tw, th = imgui.CalcTextSize(text);
            if type(tw) == 'table' then th = (tw[2] or tw.y); tw = (tw[1] or tw.x); end
            local dl = imgui.GetWindowDrawList();
            local tx, ty = x + math.max(0, BOX - tw - 2), y + BOX - th - 2;
            local dark = imgui.GetColorU32({ 0, 0, 0, 1 });
            for _, offset in ipairs({ { -1, 0 }, { 1, 0 }, { 0, -1 }, { 0, 1 } }) do
                dl:AddText({ tx + offset[1], ty + offset[2] }, dark, text);
            end
            dl:AddText({ tx, ty }, imgui.GetColorU32({ 1, 1, 1, 1 }), text);
        end
        if clicked then onClick(sl.label); end
        if imgui.IsItemHovered() then
            -- RMB: the gearmove pattern, field-confirmed in this client --
            -- IsMouseClicked(1) + IsItemHovered, NOT BeginPopupContextItem (that
            -- one is what failed twice and put right-click on the dead-end list).
            if opts.onRightClick ~= nil and imgui.IsMouseClicked(1) then
                opts.onRightClick(sl.label);
            end
            local r = (hoverRec ~= nil) and hoverRec(sl) or nil;
            local nt = (opts.noteOf ~= nil) and opts.noteOf(sl) or nil;
            if r ~= nil then
                renderItemTooltip(r, nt);
            else
                local extra = (getText ~= nil) and tostring(getText(sl) or '') or '';
                imgui.SetTooltip(sl.label .. ((extra ~= '') and ('  ' .. extra) or '')
                    .. ((nt ~= nil) and ('\n' .. nt) or '') .. '\nClick to edit this slot.');
            end
        end
        imgui.PopID();
        if i % 4 ~= 0 then imgui.SameLine(0, gap); end
    end
    if opts.backgroundAlpha ~= nil then
        imgui.PopStyleVar();
        imgui.PopStyleColor(3);
    end
    imgui.EndChild();
    if opts.tight then imgui.PopStyleVar(2); end
end

-- Lockstyle window (own module, hard rule 1): inject the helpers it renders
-- with -- the 4x4 grid above, item icons/tooltips, and the catalog lookup.
-- Function-scoped require: no new chunk local.
pcall(function()
    require('dlac\\feature\\lockstyle').wire{
        slotGrid = renderSlotGrid,
        icon     = icons.renderIcon,
        tooltip  = renderItemTooltip,
        catalog  = lookupByName,
        -- By ID, for the look preview's model lookup. Name can NOT do this job:
        -- the API drops apostrophes, so the catalog says "Arhats Gi" where the
        -- client says "Arhat's Gi". Ids always agree. Builds the index on demand,
        -- so the preview never depends on the enrichment pass having run first.
        catalogById = function(id)
            if id == nil then return nil; end
            buildAllEquip();
            return _allEquipById and _allEquipById[id] or nil;
        end,
        -- "Show gear I don't own" in the picker: the flat catalog list. Already
        -- carries .Slot (flattenGear), so lockstyle filters by slot without
        -- re-walking the Main/Range category nesting.
        allEquip = buildAllEquip,
        ownsLook = owned.haveAppearance,
        -- Owned lookup BY ID, for the same apostrophe reason as catalogById: the
        -- picker must decide "do you own this catalog row" and hand back YOUR
        -- spelling of the name. Matching "Arhats Gi" (catalog) against gear.lua's
        -- "Arhat's Gi" by name would call an owned item unowned.
        ownedById = function(id)
            if id == nil then return nil; end
            buildOwned();
            return _ownedById and _ownedById[id] or nil;
        end,
    };
end);

-- ---------------------------------------------------------------------------
-- Diablo-style Stats panel + shared Name/Level sort control (Phase 3).
-- ---------------------------------------------------------------------------
local STATS_W   = 250;   -- left stats panel width (name column + value column)

-- Fixed grouped stat order. Every stat always renders (0 if absent); present-but-
-- unlisted stats fall under "Other".
-- statdefs: the central stat registry (label / section / aliases). Used by the weights
-- picker (so aliases are searchable) and, over time, the other stat tables below. Guarded.
local statdefs = try("dlac\\gear\\statdefs");
has.statdefs = statdefs ~= nil and type(statdefs.list) == 'table';

-- Item-search matching shared by the pickers: comma-separated terms, ALL required
-- ('hmp, refresh' = pieces carrying both). Each term hits on the NAME or on the
-- item's STATS; statdefs resolves aliases per term ('matk' also finds MAB gear).
local function searchCanon(q)
    if q == '' or not has.statdefs or type(statdefs.get) ~= 'function' then return nil; end
    local ok, e = pcall(statdefs.get, q);
    if ok and type(e) == 'table' and type(e.key) == 'string' then
        local c = string.lower(e.key);
        if c ~= q then return c; end
    end
    return nil;
end
local function parseSearch(q)
    local terms = {};
    for t in string.gmatch(q or '', '[^,]+') do
        t = t:match('^%s*(.-)%s*$');
        if t ~= '' then terms[#terms + 1] = { q = t, qc = searchCanon(t) }; end
    end
    return terms;
end
local function itemSearchMatch(rec, terms, level)
    if #terms == 0 then return true; end
    local name = string.lower(tostring(rec.Name or ''));
    local ss = string.lower(fmt.statSummary(rec, level) or '');
    for _, t in ipairs(terms) do
        local hit = string.find(name, t.q, 1, true) ~= nil
            or string.find(ss, t.q, 1, true) ~= nil
            or (t.qc ~= nil and string.find(ss, t.qc, 1, true) ~= nil);
        if not hit then return false; end
    end
    return true;
end

local STAT_GROUPS = {
    { name = 'Attributes', stats = { 'STR', 'DEX', 'VIT', 'AGI', 'INT', 'MND', 'CHR' } },
    { name = 'HP/MP',      stats = { 'HP', 'MP', 'HPP', 'MPP', 'Refresh', 'Regen', 'HMP', 'ConserveMP' } },
    { name = 'Offense',    stats = { 'Accuracy', 'Attack', 'RangedAccuracy', 'RangedAttack', 'CriticalHitRate', 'DoubleAttack', 'TripleAttack', 'StoreTP', 'SubtleBlow', 'Haste', 'DualWield' } },
    { name = 'Magic',      stats = { 'MagicAccuracy', 'MagicAttackBonus', 'MagicDefenseBonus', 'FastCast', 'CurePotency', 'Enmity' } },
    { name = 'Defense',    stats = { 'DEF', 'Evasion', 'MagicEvasion' } },
};

-- Stat-weights editor: own module (dlac\weightsui.lua); the Sets weight panel
-- embeds it via wui.editor(). Scoring (weightsActive/scoreOf) stays here.
wui.configure({
    ui = ui, COL = COL, STAT_GROUPS = STAT_GROUPS,
    invalidateCandidates = invalidateCandidates,
    EQUIP_SLOTS = EQUIP_SLOTS,   -- the 4x4 build-slot grid draws from the canonical order
});

-- Data spelling -> canonical listed name, so gear.lua's MATK/MACC land in the right
-- row rather than "Other".
local STAT_ALIAS = {
    MATK = 'MagicAttackBonus', MAB = 'MagicAttackBonus', MagicAttack = 'MagicAttackBonus',
    MACC = 'MagicAccuracy',
    MDB  = 'MagicDefenseBonus', MagicDefense = 'MagicDefenseBonus',
};

local STAT_LISTED = {};
for _, g in ipairs(STAT_GROUPS) do for _, s in ipairs(g.stats) do STAT_LISTED[s] = true; end end

-- Fold a totals table onto canonical (aliased) keys.
local function resolveTotals(totals)
    local out = {};
    for k, v in pairs(totals) do
        local canon = STAT_ALIAS[k] or k;
        out[canon] = (out[canon] or 0) + v;
    end
    return out;
end

-- Grouped stat panel: collapsible sections (open by default, state persisted by
-- imgui), each a two-column list (name | right-aligned value in a fixed value column),
-- fixed order, 0 when absent, then "Other". Zeros are dimmed so real values pop.
-- Optional setBonuses (comboStats' attribution list) captions the gear sets
-- under the groups: active bonuses gold with their deltas (already inside the
-- totals above -- the caption ATTRIBUTES them), partial sets dim with the count
-- still needed. Callers pass it by forwarding wornSetTotals/workingSetTotals'
-- second return value.
local function renderStatsPanel(title, totals, setBonuses)
    imgui.BeginChild('##ffxilac_stats', { require('dlac\\ui\\uiscale').px(STATS_W), -1 }, true);
    imgui.TextColored(COL.HEADER, title);
    imgui.Separator();
    local resolved = resolveTotals(totals);
    local function statLine(name)
        local v = resolved[name] or 0;
        local col = (v ~= 0) and COL.USABLE or COL.DIM;
        imgui.TextColored(col, (string.gsub(name, '^Pet:', '')));   -- under Pet, the plain name
        local vs = tostring(v);
        imgui.SameLine(require('dlac\\ui\\uiscale').px(STATS_W) - require('dlac\\ui\\uiscale').px(30) - imgui.CalcTextSize(vs));   -- right-aligned value column
        imgui.TextColored(col, vs);
    end
    local function section(name, stats)
        if imgui.CollapsingHeader(name, ImGuiTreeNodeFlags_DefaultOpen) then
            for _, s in ipairs(stats) do statLine(s); end
        end
        imgui.Spacing();   -- blank line between sections
    end
    for _, g in ipairs(STAT_GROUPS) do
        section(g.name, g.stats);
    end
    local others = {};
    for k in pairs(resolved) do
        -- the race mask is no stat: summed over the worn pieces it is a meaningless
        -- number; 'Pet:' keys are what the set gives your pet (the Pet section)
        if not STAT_LISTED[k] and k ~= fmt.RACE_KEY and string.sub(k, 1, 4) ~= 'Pet:' then
            others[#others + 1] = k;
        end
    end
    table.sort(others);
    if #others > 0 then
        section('Other', others);
    end
    local pets = fmt.petPanelKeys(resolved);   -- nil unless a piece gives the pet something
    if pets ~= nil then section('Pet', pets); end
    if type(setBonuses) == 'table' and #setBonuses > 0 then
        imgui.Separator();
        for _, sb in ipairs(setBonuses) do
            if sb.active then
                imgui.TextColored(COL.SCORE, string.format('Set: %s (%d/%d)',
                    setLabelOf(sb.setId), math.min(sb.count, sb.max or sb.count), sb.max or sb.count));
                local dl = (sb.deltas ~= nil) and fmt.fullStatList(sb.deltas) or '';
                if dl ~= '' then imgui.TextColored(COL.STATS, '  ' .. fmt.esc(dl)); end
            else
                imgui.TextColored(COL.DIM, string.format('Set: %s (%d/%d -- bonus at %d)',
                    setLabelOf(sb.setId), sb.count, sb.max or 0, sb.min or 2));
            end
        end
    end
    imgui.EndChild();
end

-- Shared Name/Level sort combo (default Name; Level = highest first). idSuffix keeps
-- the id unique when two combos can render in one frame (builder + open add-popup).
local function renderSortCombo(idSuffix)
    imgui.TextColored(COL.DIM, 'Sort:'); imgui.SameLine(0, 3);
    imgui.PushItemWidth(84);   -- 70 clipped "Level" under the arrow (themed font, 10-12)
    if imgui.BeginCombo('##ffxilac_sort' .. tostring(idSuffix or ''), ui.sortMode or 'Name') then
        if imgui.Selectable('Name',  ui.sortMode == 'Name')  then ui.sortMode = 'Name';  end
        if imgui.Selectable('Level', ui.sortMode == 'Level') then ui.sortMode = 'Level'; end
        imgui.EndCombo();
    end
    imgui.PopItemWidth();
end

-- Display-sorted copy of a record list (candidate lists).
local function sortForDisplay(list)
    local out = {};
    for _, r in ipairs(list) do out[#out + 1] = r; end
    if ui.sortMode == 'Level' then
        table.sort(out, function(a, b)
            if (a.Level or 0) ~= (b.Level or 0) then return (a.Level or 0) > (b.Level or 0); end
            return tostring(a.Name) < tostring(b.Name);
        end);
    else
        table.sort(out, function(a, b) return tostring(a.Name) < tostring(b.Name); end);
    end
    return out;
end

-- Display-sorted copy of a working-set item list ({rec,minLevel,maxLevel} wrappers).
local function sortItemsForDisplay(items)
    local out = {};
    for _, it in ipairs(items) do out[#out + 1] = it; end
    if ui.sortMode == 'Level' then
        table.sort(out, function(a, b)
            local la, lb = (a.rec and a.rec.Level) or 0, (b.rec and b.rec.Level) or 0;
            if la ~= lb then return la > lb; end
            return tostring(a.rec and a.rec.Name) < tostring(b.rec and b.rec.Name);
        end);
    else
        table.sort(out, function(a, b)
            return tostring(a.rec and a.rec.Name) < tostring(b.rec and b.rec.Name);
        end);
    end
    return out;
end

-- (Compare panel + Equipped / All Equipment tabs moved to dlac\equippedui.lua;
--  registered as uihost tabs after the services are provided, below.)

-- ---------------------------------------------------------------------------
-- Tab: Sets  --  read/build/edit a dynamic set (ordered list per slot) and commit
-- it to the job file via setmanager. Working model:
--     M.working[slotLabel] = { { rec=<ownedRecord>, minLevel=N, maxLevel=M }, ... }
-- The "current" pick mimics BuildDynamicSets: highest Level <= mainLevel, honouring
-- per-item min/maxLevel.
-- ---------------------------------------------------------------------------

-- gear.lua path for an owned record: gear.<Slot>[.<Category>].<Key>. nil if the
-- record didn't come from gear.lua (no Key) -> such an item can't be committed.
-- Virtual entries (dlac:AutoStaff / dlac:AutoObi) commit as quoted string literals --
-- BuildDynamicSets passes them through and the engine resolves them at equip time.
local function recordPath(rec)
    if rec == nil then return nil; end
    if rec.Virtual == true and type(rec.Name) == 'string' then return string.format('%q', rec.Name); end
    if rec.Key == nil or rec.Slot == nil then return nil; end
    -- A piece you do NOT own serializes as a quoted NAME, never a gear.* path
    -- (ADR 0026). Catalog records carry a Key just like owned ones do -- it is
    -- catalog.lua's table key -- so the path form would happily render
    -- `gear.Body.Dalmatica`, an expression that evaluates to nil in the set file
    -- and makes the entry vanish without a word. The quoted name is the form
    -- BuildDynamicSets resolves through resolveGearName: unresolvable (and so
    -- skipped) while you lack the piece, and live the moment you own it -- which
    -- is the entire promise of parking a wishlisted piece in a set.
    --
    -- haveInBags fails OPEN, so pre-login and headless this branch is never
    -- taken and every existing commit renders exactly as it always has.
    if not owned.haveInBags(rec) and type(rec.Name) == 'string' then
        return string.format('%q', rec.Name);
    end
    local p = 'gear.' .. rec.Slot;
    if rec.Category ~= nil then p = p .. '.' .. rec.Category; end
    return p .. '.' .. rec.Key;
end

-- A virtual marker's ladder level: the lowest level it can resolve to, from
-- the automations manifest (dispatch.virtualMinLevel -- AutoIridescence with
-- Chatoyant Staff as best owned reads Lv51, not Lv0). 0 = unknown (no
-- manifest / craft-helm-acc families): the old wildcard display, and
-- bestByLevel's old take-the-slot-outright behavior.
local function virtualLevel(name)
    if _dsp ~= nil and type(_dsp.virtualMinLevel) == 'function' then
        local ok, lv = pcall(_dsp.virtualMinLevel, name);
        if ok and type(lv) == 'number' then return lv; end
    end
    return 0;
end

-- Resolve one sets.Dynamic list element (a gear ref, a { gear=ref, minLevel, maxLevel }
-- wrapper, or a Name string) to a working entry. A genuine wrapper has .gear but no
-- .Name -- a plain ref that BuildDynamicSets mutated to carry a stray .gear still has
-- its .Name, so we don't mistake it for a wrapper (and we ignore its stale min/max).
local function resolveSetItem(elem)
    if type(elem) == 'string' then
        if string.lower(string.sub(elem, 1, 5)) == 'dlac:' then   -- virtual slot entry
            return { rec = { Name = elem, Level = virtualLevel(elem), Virtual = true } };
        end
        local rec = _ownedByName and _ownedByName[string.lower(elem)] or nil;
        if rec == nil and type(gear) == 'table' and gear.NameToObject then
            local g = gear.NameToObject[elem];
            if type(g) == 'table' and g.Id ~= nil then rec = _ownedById[g.Id]; end
        end
        return rec and { rec = rec } or nil;
    end
    if type(elem) ~= 'table' then return nil; end
    -- A legacy import's unresolvable reference: profilesets' MISSING sentinel (a
    -- piece this character has no record of) or its require STUB (a whole library
    -- the old file wanted and this install hasn't got). Both answer truthy here by
    -- construction. Skip it and move on, exactly as if the piece were not owned
    -- (Henrik 2026-07-28) -- before this, one of them reached string.lower() as a
    -- TABLE and the error took the entire set down as "no owned/known gear".
    if elem.__dlacMissing then return nil; end

    local ref, minL, maxL, modeC = elem, nil, nil, nil;
    local autoT, remP, accV = nil, nil, nil;   -- Type automation fields (AutoAcc)
    local dwG = nil;                           -- Dual Wield gear rule (dw = true)
    local stG = nil;                           -- stance gate (a name, or a list = any)
    if elem.gear ~= nil and elem.Name == nil then
        ref = elem.gear; minL = elem.minLevel; maxL = elem.maxLevel; modeC = elem.mode;
        autoT = elem.autoType; remP = elem.removePrio; accV = elem.acc;
        dwG = (elem.dw == true) and true or nil;
        if type(elem.stance) == 'string' or type(elem.stance) == 'table' then stG = elem.stance; end
    end
    -- Wrapper around a STRING gear ref: a gated VIRTUAL entry, exactly how the
    -- Sets tab commits one ({ gear = "dlac:AutoIridescence", mode = "..." }).
    -- Field case: the row VANISHED from the GUI after a reload -- and a commit
    -- from that view would then drop it from the file.
    if type(ref) == 'string' then
        if string.lower(string.sub(ref, 1, 5)) == 'dlac:' then
            return { rec = { Name = ref, Level = virtualLevel(ref), Virtual = true },
                     minLevel = minL, maxLevel = maxL, mode = modeC };
        end
        local rec = _ownedByName and _ownedByName[string.lower(ref)] or nil;
        return rec and { rec = rec, minLevel = minL, maxLevel = maxL, mode = modeC, stance = stG,
                         dw = dwG, autoType = autoT, removePrio = remP, acc = accV } or nil;
    end
    if type(ref) ~= 'table' then return nil; end

    -- Name/Id are read TYPED, never merely non-nil: a sentinel or a foreign table
    -- answers every key with something, and `string.lower(<table>)` is an error,
    -- not a miss (see the __dlacMissing note above -- this is the same lesson
    -- applied where the value is finally used).
    local rec = nil;
    local refName = (type(ref.Name) == 'string') and ref.Name or nil;
    -- An augment-pinned ref must land on ITS flattened record, not whichever
    -- same-Id row won the byId seat: two rolls of one item share Id and Name,
    -- and collapsing them here re-creates the very ambiguity the split ended
    -- (both set entries would edit -- and commit -- as one record).
    if type(ref.AugKey) == 'string' and type(_owned) == 'table' then
        for _, r in ipairs(_owned) do
            if r.AugKey == ref.AugKey
               and ((type(ref.Id) == 'number' and r.Id == ref.Id)
                    or (refName ~= nil and r.Name == refName)) then
                rec = r;
                break;
            end
        end
    end
    if rec == nil and type(ref.Id) == 'number' then rec = _ownedById[ref.Id]; end
    if rec == nil and refName ~= nil then rec = _ownedByName[string.lower(refName)]; end
    if rec == nil and refName ~= nil then     -- not in gear.lua: display-only, no path
        rec = { Name = refName, Level = tonumber(ref.Level) or 0, Id = tonumber(ref.Id),
                Jobs = (type(ref.Jobs) == 'table') and ref.Jobs or nil,
                Stats = (type(ref.Stats) == 'table') and ref.Stats or nil };
    end
    if rec == nil then return nil; end
    return { rec = rec, minLevel = minL, maxLevel = maxL, mode = modeC, stance = stG,
             dw = dwG, autoType = autoT, removePrio = remP, acc = accV };
end

-- The profile's raw `sets` table lives in its OWN module (dlac\\profilesets.lua) --
-- gearui's main chunk is at LuaJIT's 200-local cap, so cohesive clusters get their
-- own module (same pattern as triggersui). It reads gProfile.Sets / a global `sets`,
-- falling back to sandbox-running the job file on disk; jobFile is injected once.
local profsets = require("dlac\\gear\\profilesets");
-- `browsing` travels as a READER, not a value: the picker can move long after
-- this table is built, and getSetsRoot has to know at CALL time whether the live
-- `gProfile.Sets` shortcut is still the right answer (gearWarnEnabled sets the
-- precedent).
profsets.configure({
    jobFile  = jobFile,
    browsing = function() return jbrowse ~= nil and jbrowse.active(); end,
});

-- ---------------------------------------------------------------------------
-- Tab: Triggers -- lives in its OWN module (dlac\\triggersui.lua). LuaJIT caps a
-- chunk at 200 LOCAL VARIABLES and gearui's main chunk is close to that cap --
-- add new tabs/features as modules, not as more top-level locals in this file.
-- gearui hands the module its profile/file helpers once, then renders it. Declared
-- HERE (before renderSetsTab) so the Sets tab can call trigui.renderSetOptions.
-- ---------------------------------------------------------------------------
local trigui;
local autoui;         -- ui\automationsui.lua: the Automations tab + manifest machinery
local _modeSetRefs;   -- assigned after modeSetRefs (defined with the Sets machinery below);
                      -- the trigui deps closure above it must not capture a global
do
    -- ONE deps table for both modules: triggersui (Triggers/Groups editor) and
    -- automationsui (the extracted Automations machinery) -- helmui/fishui take
    -- the whole table per call from automationsui, so sharing keeps every
    -- downstream contract identical to the pre-extraction shape.
    local d = {
        ui = ui,   -- the Trigger Monitor toggle rides gearui's persisted view-state
        charBase = charBase, jobFile = jobFile, dataDir = dataDir, charRoot = charRoot,
        -- Are the editors pointed at a job we are not on? A READER, for the same
        -- reason gearWarnEnabled is one -- the picker moves while this table
        -- lives. triggersui asks at commit time: the engine only ever reloads the
        -- job it is ON, so an off-job commit must not claim "live now".
        browsing = function() return jbrowse ~= nil and jbrowse.active(); end,
        seedTriggersFile = setup.seedTriggersFile,
        dynamicSetNames = profsets.dynamicSetNames, staticSetNames = profsets.staticSetNames,
        sharedAutoAccPanel = function()
            local _, job = jobFile();
            require('dlac\\ui\\autoaccsets').panel(job, jbrowse and jbrowse.active());
        end,
        liveSetNames = profsets.liveSetNames,   -- Dynamic + LIVE-file statics (no backup): trigger-target authority
        lookupByName = lookupByName, ownedCounts = owned.counts,  -- automations manifest (owned staves/obis)
        lookupById = lookupById,   -- id-PINNED automation entries (relic stages share one name)
        ownedList = buildOwned,                                   -- max-MP manifest (piece MP values)
        allEquipList = buildAllEquip,                             -- AutoCraft panel: full catalog (owned OR not)
        -- Automation ladders plan equips for RIGHT NOW, so owned-somewhere is
        -- not enough: a stored piece (no copy in Inventory/Wardrobes) is
        -- invisible to LAC's equip, which drops it SILENTLY -- and a staged
        -- winner that never lands blocks every candidate behind it (field
        -- round 3: Radiant Lantern, stored, froze the whole equip queue).
        haveInBags = function(rec)
            return owned.haveInBags(rec) and not owned.isStored(rec);
        end,
        playerJob = function()                                    -- battery job-eligibility (no gData in this state)
            local abbr = nil;
            pcall(function() abbr = JOB_ABBR[AshitaCore:GetMemoryManager():GetPlayer():GetMainJob()]; end);
            return abbr;
        end,
        modeSetRefs = function(n, s)                              -- mode delete: set-entry references (scan / strip)
            if _modeSetRefs == nil then return { refs = {}, touched = {} }; end
            return _modeSetRefs(n, s);
        end,
        renderIcon = icons.renderIcon,                            -- automation detail views (item icons)
        itemTooltip = renderItemTooltip,                          -- hover cards on automation gear lines
        setsRoot = profsets.getSetsRoot,                          -- gearcheck: set contents for the audit
        -- gearcheck's chat half is a Setting ("Warn about gear in storage",
        -- /dl gearwarn). It travels as a READER, not a value: the flag can flip
        -- from the command or the Settings panel long after this table is built.
        gearWarnEnabled = function() return sf.flags.gearwarn ~= false; end,
        -- Create named sets EMPTY and commit them -- the Triggers tab's
        -- missing-set banner turning "those rules equip NOTHING" into real,
        -- fillable targets in one click. Empty is a legitimate set (Sets-tab
        -- Commit ships one on purpose): dispatching it changes no gear, so the
        -- rule stops being a dead end today and the gear arrives later. Rides
        -- setmanager's ordinary rails -- parse-check, a backup per commit --
        -- then ONE '/dl sets reload' for the batch. Returns made, failed.
        createEmptySets = function(job, names)
            if not has.setmgr or job == nil or job == '' or type(names) ~= 'table' then
                return 0, (type(names) == 'table') and #names or 0;
            end
            local made, failed = 0, 0;
            for _, nm in ipairs(names) do
                local ok = nil;
                pcall(function() ok = setmgr.commitSet(job, tostring(nm), {}); end);
                if ok == true then made = made + 1; else failed = failed + 1; end
            end
            if made > 0 then
                profsets.invalidate();
                pcall(function() AshitaCore:GetChatManager():QueueCommand(1, '/dl sets reload'); end);
            end
            return made, failed;
        end,
    };
    M._deps = d;   -- exposed for the restock nudge (the d3d_present hook is outside this do-block)
    local ok, m = pcall(require, "dlac\\ui\\triggersui");
    if ok and type(m) == 'table' then
        trigui = m;
        pcall(trigui.init, d);
    else
        pcall(function() print('[dlac] triggersui failed to load: ' .. tostring(m)); end);
    end
    local aok, am = pcall(require, "dlac\\ui\\automationsui");
    if aok and type(am) == 'table' then
        autoui = am;
        pcall(autoui.init, d);
    else
        pcall(function() print('[dlac] automationsui failed to load: ' .. tostring(am)); end);
    end
end

-- Sets-tab "unsaved changes" flag: set true whenever the working set is modified (Auto-build,
-- add/remove/reorder an item, or a copy-from-static seed); cleared when it's committed,
-- (re)loaded from the saved list, deleted, or a fresh New set is started. Drives the red
-- Commit button in renderSetsTab.
local _setDirty = false;

-- Main job the gear window was last drawn for. A set belongs to the job that
-- built it, so when this moves the Sets-tab selection is dropped -- see the latch
-- in drawWindow.
local _setsJob = nil;

-- Load a dynamic set into the working model (by our 16 slot labels).
-- The profile reader leaves holes for missing items. A plain ipairs walk
-- then loses later tags. Keep the saved order and remember an exact copy
-- we cannot serialize, so a bulk rebuild cannot silently discard it.
function M._loadBuildRows(slotList, resolve, path)
    local keys, items, lost = {}, {}, false;
    for k in pairs(slotList) do if type(k) == 'number' then keys[#keys + 1] = k; end end
    table.sort(keys);
    for _, k in ipairs(keys) do
        local elem = slotList[k];
        local it = resolve(elem);
        if type(elem) == 'table' and string.lower(tostring(elem.autoType)) == 'autoacc' then
            local pin = type(elem.gear) == 'table' and elem.gear.AugKey or nil;
            if not it or not it.autoType or not path(it.rec)
               or (pin and pin ~= '' and it.rec.AugKey ~= pin) then lost = true; end
        end
        if it then items[#items + 1] = it; end
    end
    return items, lost;
end

local function loadSet(setName)
    M.working = {};
    M.workingSetName = setName;
    ui.setSelected = nil;
    _setDirty = false;              -- freshly (re)loaded from the saved list -> no unsaved changes
    ui.lostAccRows = nil;
    local loaded = pcall(function()
        local dyn = profsets.getDynamicSets();
        if type(dyn) ~= 'table' then return; end
        local setT = dyn[setName];
        if type(setT) ~= 'table' then return; end
        for _, sl in ipairs(EQUIP_SLOTS) do
            local slotList = setT[sl.label];
            if type(slotList) == 'table' then
                local items, lost = M._loadBuildRows(slotList, resolveSetItem, recordPath);
                if lost then ui.lostAccRows = M.working; end
                if #items > 0 then M.working[sl.label] = items; end
            end
        end
    end);
    if not loaded then ui.lostAccRows = M.working; end
end

-- The item LAC would wear from a slot's list at mainLevel -- answered by THE
-- evaluator (utils.workingPick -> slotLadder; ADR 0027 stage 5). The preview
-- and the flatten cannot drift: same comparator, same virtual-adoption law,
-- same Sub pairing against this set's own planned Main. Mode gates keep the
-- preview-side judge (entryModeOk -- display truth) via cctx.modeOk. The
-- hand-mirrored comparator lived here until stage 5 retired it.

-- Preview-side mode check for mode-gated entries: triggersui judges the condition
-- against the LAC-state modestate mirror. Without triggersui, gated entries
-- preview as inactive -- the conservative default.
local entryModeOk = function(mode) return false; end
if trigui ~= nil and type(trigui.entryModeActive) == 'function' then
    entryModeOk = function(mode)
        local ok, r = pcall(trigui.entryModeActive, mode);
        return ok and r == true;
    end
end

-- An entry's mode gate is a string or a LIST (OR). Display form: 'A | B'.
local function modeTagText(m)
    if type(m) == 'table' then return table.concat(m, ' | '); end
    return tostring(m);
end

-- Preview-side stance check: the buffs on you now, through utils'
-- packet-invalidated read (the flatten's own). Browsing another job it is
-- always false -- you cannot be in that job's stance -- so its stance pieces
-- preview as dormant, still listed.
function M._entryStanceOk(stance)
    if jbrowse ~= nil and jbrowse.active() then return false; end
    local ok, r = pcall(function()
        local u = require("dlac\\utils");
        return u.stanceActive(stance, (u.buffNamesNow()));
    end);
    return ok and r == true;
end

local function previewCctx(mainLevel)
    -- BROWSING ANOTHER JOB (2026-08-06): Dual Wield is a fact about the character
    -- you are ON -- utils.isDualWieldAvailable reads the live trait bit
    -- (HasAbility 1554), and there is no honest way to ask "would WAR/NIN have
    -- it". FAIL OPEN off-job: assume it, so a `dw = true` entry is SHOWN in the
    -- preview rather than silently dropped. The lockstyle jobgate mirror is the
    -- precedent -- offering a little more than you could wear is recoverable,
    -- hiding gear you own is the failure that costs an evening. (The Sub picker
    -- needed nothing: while BUILDING it never adapts to Dual Wield at all -- the
    -- hard rule in subCandidateOk, reverted three times.)
    if jbrowse ~= nil and jbrowse.active() then
        return { mjLevel = tonumber(mainLevel) or 0, isDW = true, modeOk = entryModeOk,
                 stanceOk = M._entryStanceOk };
    end
    local isDW, job = false, nil;
    pcall(function()
        local utils = require("dlac\\utils");
        local p = (gData.GetPlayerFrame or gData.GetPlayer)();
        local _, sjL = utils.determineLevels();
        job = p.MainJob;
        isDW = utils.isDualWieldAvailable(p.MainJob, tonumber(mainLevel) or 0, p.SubJob, sjL) == true;
    end);
    return { mjLevel = tonumber(mainLevel) or 0, mainJob = job, isDW = isDW, modeOk = entryModeOk,
             stanceOk = M._entryStanceOk };
end

local function bestByLevel(list, mainLevel, slotName)
    local ok, utils = pcall(require, "dlac\\utils");
    if not ok or type(utils) ~= 'table' or type(utils.workingPick) ~= 'function' then return nil; end
    local cctx = previewCctx(mainLevel);
    local currentMain = nil;
    if slotName == 'Sub' and type(M.working['Main']) == 'table' then
        -- Sub pairs against this set's own planned Main, exactly as the
        -- flatten walks Main first (a staff MARKER synthesizes its 2H object
        -- through flattenHead, so the grip that belongs with it previews too).
        local _, mlad = utils.workingPick(M.working['Main'], 'Main', nil, cctx);
        if mlad ~= nil and type(utils.flattenHead) == 'function' then
            local _, mo = utils.flattenHead(mlad, 'Main');
            currentMain = mo;
        end
    end
    -- The LADDER rides out too (second return): the availability refusal needs
    -- the rungs below the pick, and re-deriving them at each call site would be
    -- the same "ask twice, get two answers" the receipt exists to stop.
    return utils.workingPick(list, slotName or 'Body', currentMain, cctx);
end

-- What the slot will ACTUALLY wear: the authored pick unless it cannot be
-- equipped, in which case the first rung below it that can. One call, so the
-- row highlight and the Set totals can never tell different stories.
local function wornByLevel(list, mainLevel, slotName)
    local pick, lad = bestByLevel(list, mainLevel, slotName);
    return avail.pickIn(list, lad, pick), pick, lad;
end

-- The PLANNED composition: best-by-level pick per slot (plan data only, nothing
-- live). Shared by the Set-totals panel and the weighted score below.
local function workingComposition(mainLevel)
    local comp = {};
    for _, sl in ipairs(EQUIP_SLOTS) do
        -- The piece that will actually be WORN, not merely the one authored
        -- (Henrik, 2026-08-01: "It is VERY important that set totals are
        -- correct"). A rung in the Mog Safe cannot contribute stats to a set
        -- you are standing in, so it must not contribute them to the numbers
        -- either -- the same reason the reserved-slot drop below exists, one
        -- refusal further along.
        local pick = wornByLevel(M.working[sl.label], mainLevel, sl.label);
        if pick ~= nil and pick.rec ~= nil then comp[sl.label] = pick.rec; end
    end
    -- Drop exactly what the engine drops: a piece standing in a slot another
    -- pick RESERVES is never worn, so it must not weigh into Set totals or into
    -- the weighted score Auto-build is judged against. The red RESERVED box on
    -- the grid and this share one law (arbiter.reservedDrops) -- what the panel
    -- warns about is what the numbers now say.
    local drops, pairDrop = rsv.dropsIn(function(label)
        return (comp[label] ~= nil) and comp[label].Name or nil;
    end);
    if type(drops) == 'table' then
        for label in pairs(drops) do comp[label] = nil; end
    end
    -- ...and exactly what the pair law drops (v159): a bolt the set's bow
    -- cannot fire is never worn beside it -- the server strips one of the two --
    -- so it must not add its stats to a set you are standing in either.
    if pairDrop ~= nil then comp[pairDrop.slot] = nil; end
    return comp;
end

-- Returns (totals, setBonuses) -- the planned composition through comboStats,
-- so a planned Lava's + Kusha's pair shows its bonus in Set totals (the
-- wornSetTotals twin; same caption plumbing via renderStatsPanel's third arg).
-- Your copies' augments ride ctx.augStats (Henrik's field case: Refresh+1 body
-- native + Refresh+1 legs augment read "+1" here while the score saw +2).
local function workingSetTotals(mainLevel)
    local totals = {};
    local comp = workingComposition(mainLevel);
    if has.gfx then
        local ctx = optim.stanceContext and optim.stanceContext(mainLevel) or { level = mainLevel };
        ctx.augStats = ownedAugStatsMap();
        local ok, res = pcall(gearOracle.setStats, comp, ctx);
        if ok and type(res) == 'table' and type(res.stats) == 'table' then
            for k, v in pairs(res.stats) do
                if k ~= 'DMG' and k ~= 'Delay' then totals[k] = v; end
            end
            -- What the set gives YOUR PET ('Pet:' keys, the Pet section),
            -- beside setStats rather than in it: the weighted score below
            -- adds the same numbers, so the panel and the score agree.
            local pet = (type(gearOracle.petSetStats) == 'function') and gearOracle.petSetStats(comp) or nil;
            for k, v in pairs(pet or {}) do totals[k] = (totals[k] or 0) + v; end
            return totals, res.setBonuses;
        end
    end
    for _, rec in pairs(comp) do   -- fallback: the pre-P1 per-item sum
        local _st = candidateStats(rec, mainLevel);
        if type(_st) == 'table' then
            for k, v in pairs(_st) do
                if type(v) == 'number' and k ~= 'DMG' and k ~= 'Delay' then
                    totals[k] = (totals[k] or 0) + v;
                end
            end
        end
    end
    return totals;
end

-- Weighted score of the working set: ONE whole-composition evaluation -- caps
-- applied to the summed stats, active set bonuses included, augments folded
-- (ctx.augStats, same fold Set totals displays) -- the same objective
-- Auto-build's optimizer maximizes (design #6: one function, one number, zero
-- drift). Falls back to the per-item sum without geareffects.
local function workingWeightedScore(mainLevel)
    local comp = workingComposition(mainLevel);
    if has.gfx then
        local ctx = optim.stanceContext and optim.stanceContext(mainLevel) or { level = mainLevel };
        ctx.augStats = ownedAugStatsMap();
        local ok, res = pcall(gearOracle.setStats, comp, ctx);
        if ok and type(res) == 'table' and type(res.stats) == 'table' then
            -- Pet channel on top (COPY -- res.stats is the evaluator's): 'Pet:'
            -- keys summed per piece, so this number stays THE one objective
            -- Auto-build maximizes (its pools carry candidateStats' pet keys).
            -- setStats itself stays pet-blind: the goldens pin it byte-identical.
            local stats = res.stats;
            local pet = (type(gearOracle.petSetStats) == 'function') and gearOracle.petSetStats(comp) or nil;
            if pet ~= nil then
                local c = {};
                for k, v in pairs(stats) do c[k] = v; end
                for k, v in pairs(pet) do c[k] = (c[k] or 0) + v; end
                stats = c;
            end
            return scoreOf(stats);
        end
    end
    local total = 0;
    for _, rec in pairs(comp) do total = total + scoreOfItem(rec, mainLevel); end
    return total;
end

-- Build setmanager's ORDERED slots array from the working model (non-empty slots only).
-- `working` defaults to the Sets tab's own; "Copy to" passes each job's filtered copy.
local function buildCommitSlots(working)
    working = working or M.working;
    local slots = {};
    for _, sl in ipairs(EQUIP_SLOTS) do
        local list = working[sl.label];
        if type(list) == 'table' and #list > 0 then
            local items = {};
            for _, it in ipairs(list) do
                local path = recordPath(it.rec);
                if path ~= nil then
                    local entry = { path = path };
                    if it.minLevel ~= nil then entry.minLevel = it.minLevel; end
                    if it.maxLevel ~= nil then entry.maxLevel = it.maxLevel; end
                    if it.mode ~= nil then entry.mode = it.mode; end
                    if it.stance ~= nil then entry.stance = it.stance; end
                    if it.dw == true then entry.dw = true; end
                    if it.autoType ~= nil then
                        -- Type automation: bake the piece's ACC (base stats +
                        -- your copy's augments) into the wrapper -- the seeded
                        -- engine has no catalog to look it up at equip time.
                        entry.autoType = it.autoType;
                        entry.removePrio = it.removePrio or 1;
                        local st = effStats(it.rec, nil);
                        local ag = (it.rec ~= nil and it.rec.Id ~= nil) and ownedAugStatsMap()[it.rec.Id] or nil;
                        entry.acc = math.floor(((type(st) == 'table' and tonumber(st.Accuracy)) or 0)
                                             + ((type(ag) == 'table' and tonumber(ag.Accuracy)) or 0));
                    end
                    items[#items + 1] = entry;
                end
            end
            if #items > 0 then slots[#slots + 1] = { name = sl.label, items = items }; end
        end
    end
    return slots;
end

-- A deleted mode's SET references (triggersui's delete-with-references window).
-- Scans every dynamic set for entries gated on the mode ('X' or 'X:Value', alone
-- or in a mode list). strip=true rewrites the touched sets through the normal
-- commit path: an entry gated ONLY on this mode is deleted (it existed for it);
-- a list gate just loses the dead name. The Sets-tab working state is borrowed
-- for the scan and restored, so an in-progress edit survives.
-- The gate WALK itself now lives in gear\modeslibrary (M.gateRefsInSet) so the half
-- that DELETES gear rows is headless-testable; everything left here is the impure rim
-- -- loading each set, committing the rewrite, and putting the builder back exactly as
-- it was. Behaviour is unchanged (tests MG* pin the walk, and it produces the same
-- refs/gone shape this function always returned).
local function modeSetRefs(modeName, strip)
    local out = { refs = {}, touched = {} };
    local target = string.lower(tostring(modeName or ''));
    if target == '' then return out; end
    local mlib = nil;
    pcall(function() mlib = require('dlac\\gear\\modeslibrary'); end);
    if mlib == nil then return out; end       -- no walker, no strip: never a partial cascade
    local _, job = jobFile();
    local keepW, keepN, keepSel, keepDirty, keepLost = M.working, M.workingSetName, ui.setSelected, _setDirty, ui.lostAccRows;
    pcall(function()
        for _, setName in ipairs(profsets.dynamicSetNames()) do
            loadSet(setName);
            local r = mlib.gateRefsInSet(setName, M.working, target, strip);
            for _, ref in ipairs(r.refs) do out.refs[#out.refs + 1] = ref; end
            local changed = r.changed;
            if strip and changed and job ~= nil and has.setmgr then
                local ok = nil;
                pcall(function() ok = setmgr.commitSet(job, setName, buildCommitSlots()); end);
                if ok == true then out.touched[#out.touched + 1] = setName; end
            end
        end
    end);
    if strip and #out.touched > 0 then profsets.invalidate(); end
    M.working, M.workingSetName, ui.setSelected, _setDirty, ui.lostAccRows = keepW, keepN, keepSel, keepDirty, keepLost;
    table.sort(out.touched);
    -- A stripped set that is ALSO loaded in the builder (with no unsaved edits)
    -- would keep showing the dead gates: re-load it from the rewritten file. A
    -- dirty working copy is the user's -- left alone.
    if strip and keepN ~= nil and not keepDirty then
        for _, s in ipairs(out.touched) do
            if s == keepN then loadSet(keepN); ui.setSelected = keepSel; break; end
        end
    end
    return out;
end
_modeSetRefs = modeSetRefs;

-- Remove references that could select this copy from the current job's
-- committed sets. Generic references select any copy; another augment-pinned
-- copy remains intact. Borrowing the builder preserves its serialization rules.
function M.removeGearFromSets(itemId, identity)
    if _setDirty then return false, 'commit or discard the open set edits first'; end
    if require('dlac\\ui\\jobbrowse').active() then return false, 'return to your current job first'; end
    local _, job = jobFile();
    if not job then return false, 'current job unavailable'; end
    local root = profsets.getSetsRoot();
    if profsets.diag() then return false, 'fix the set file error before editing gear'; end
    if type(root) ~= 'table' or type(root.Dynamic) ~= 'table' then return false, 'committed sets unavailable'; end
    buildOwned();
    local aug = gearOracle.augmentKey(identity or '');
    if aug == nil then return false, 'augment information is unavailable'; end
    local keepW, keepN, keepSel = M.working, M.workingSetName, ui.setSelected;
    local edits = {};
    local ok, err = pcall(function()
        for _, name in ipairs(profsets.dynamicSetNames()) do
            loadSet(name);
            local changed, why = setmgr.removeItemCandidates(M.working, root.Dynamic[name], itemId, aug, recordPath);
            if changed == nil then error('set ' .. name .. ': ' .. tostring(why)); end
            if changed then edits[#edits + 1] = { name = name, slots = buildCommitSlots() }; end
        end
    end);
    M.working, M.workingSetName, ui.setSelected = keepW, keepN, keepSel;
    _setDirty = false;
    if not ok then return false, tostring(err); end
    local saved, why = setmgr.commitSets(job, edits);
    if not saved then return false, why; end
    profsets.invalidate();
    if keepN then loadSet(keepN); ui.setSelected = keepSel; end
    local live, reason = require('dlac\\dispatch').reloadSets();
    if not live then return false, 'sets saved but could not activate: ' .. tostring(reason); end
    return true;
end

-- Unmarked slots already alias the working list. Append ONLY to rebuilt
-- lists, keeping each original wrapper intact. A normal pick of the same
-- item is a legitimate fallback and does not inherit the AutoAcc gates.
function M._finishAutoBuild(built, working, mask, keep)
    local scored = false;
    for label, list in pairs(built) do
        if mask[label] == true and #list > 0 then scored = true; break; end
    end
    if not scored then return false; end  -- preserved rows alone must not trigger a commit
    if keep then
        for label, list in pairs(working) do
            if mask[label] == true then
                for _, it in ipairs(list) do
                    if string.lower(tostring(it.autoType)) == 'autoacc' then
                        built[label] = built[label] or {};
                        table.insert(built[label], it);
                    end
                end
            end
        end
    end
    return true;
end

function M._keepAutoAccControl(id)
    local pack = try('dlac\\gear\\serverpack');
    if not pack or not pack.service or not pack.service('autoacc') then return; end
    if imgui.Checkbox('Keep AutoAcc##' .. id, ui.keepAutoAcc) then ui._buildAllArm = nil; end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Keep tagged pieces, priorities and conditions while rebuilding normal gear.\n'
            .. 'Applies to Auto-build and Auto-Build All. Uncheck to replace all rows in marked slots.');
    end
    return true;
end

-- Auto-build the working set from stat weights. Dynamic ON = a level-scaling list per
-- slot (keep an item only if it out-scores every kept lower-Level item; order Level
-- asc). OFF = the single best scorer usable now. Paired slots (Ear/Ring) ladder as a
-- PAIR in dynamic mode: one running top-2 walk (gearoptim.pairLadders) fills both
-- physical slots with disjoint chains, so the second-best piece is worn, not benched.
local function autoBuild(job, level)
    if ui.keepAutoAcc[1] and ui.lostAccRows == M.working then
        return 0, 0, 'Set unchanged. An AutoAcc item could not be loaded exactly. Scan gear and try again.';
    end
    local dyn = (ui.setsDynamic[1] == true);
    -- "Build as lv.75" must actually reach Auto-build: when the optimizer flag is set, pick
    -- candidates as if at MAX_LEVEL (item level cap lifted; the JOB restriction inside
    -- candidatesForSlot still applies). Otherwise use the character's real level.
    local useLevel = setBuildLevel(level);   -- "Build as lv.75" lifts the item-level cap
    local built = {};

    -- "Auto-build with gear in storage" (Setting, /dl buildstored, default ON).
    -- OFF narrows every candidate pool below to gear you could equip RIGHT NOW --
    -- Inventory + the 8 Mog Wardrobes, CONTEXT.md's AVAILABLE half -- so a build
    -- made in the field never plans around a piece sitting in the Mog Safe.
    --
    -- This is deliberately the one place set BUILDING consults a live bag fact
    -- (hard rule 6 says building is never gated on game state, and it still is
    -- not by default): the player asked for it, it is opt-in, and it narrows the
    -- POOL only -- slots outside the build mask keep exactly what they have, and
    -- the + Add picker still offers everything you own. Do not "fix" it back.
    -- owned.isStored fails CLOSED-to-nothing (an empty scan reports nothing
    -- stored), so at char select / headless this is a no-op rather than a set
    -- that suddenly builds empty.
    local storedOK = (sf.flags.buildstored ~= false);
    -- Copies for the pair rules (Ring1+Ring2 of one Id) follow the same pool:
    -- a build that plans with stored gear counts the twin in the Gear Vault too.
    local oc = storedOK and owned.totals() or owned.counts();
    local function inField(cands)
        if storedOK or type(cands) ~= 'table' then return cands; end
        local out = {};
        for _, r in ipairs(cands) do
            if not owned.isStored(r) then out[#out + 1] = r; end
        end
        return out;
    end

    -- Which slots to FILL: the per-set build-slot mask (the weights window's 4x4
    -- grid). Unmarked slots are left exactly as the working set has them --
    -- weapons default unmarked, so Auto-build never resets TP unless asked to.
    -- Fallback (optimizer missing): the same weapons-off default, inline.
    local mask = nil;
    if has.optim and type(optim.getSlotMask) == 'function' then
        local okm, m = pcall(optim.getSlotMask);
        if okm and type(m) == 'table' then mask = m; end
    end
    if mask == nil then
        mask = {};
        for _, sl in ipairs(EQUIP_SLOTS) do
            if sl.gear ~= 'Main' and sl.gear ~= 'Sub' and sl.gear ~= 'Range' then
                mask[sl.label] = true;
            end
        end
    end

    -- Stage 1: candidate pools per label. Sub is resolved later (its pool needs
    -- the built Main for the pairing rule).
    local pools = {};
    for _, sl in ipairs(EQUIP_SLOTS) do
        if mask[sl.label] == true and sl.gear ~= 'Sub' then
            pools[sl.label] = inField(candidatesForSlot(sl.gear, job, useLevel));   -- job+level filtered
        end
    end

    -- Stage 2: JOINT pick per label. The optimizer maximizes the SET total with
    -- the weight caps applied to the summed stats (gearoptim.optimizePicks), so
    -- cap budget goes to the pieces that bring the most alongside it, and a slot
    -- whose candidates only duplicate already-capped stats stays empty. Paired
    -- slots may reuse an Id only when you own two copies.
    local jointPick = nil;
    -- label -> the joint pick that RESERVES it (a Royal Cloak eating the Head).
    -- The optimizer leaves those slots empty; the dynamic ladders below have to
    -- be told, or they would keep laddering a slot the set can never wear.
    local jointResv = nil;
    -- Gear-set crediting for the joint pick + the Sub marginal call (P3): the
    -- optimizer counts set pieces across its assignment and folds active tier
    -- bonuses into the capped objective, with seeded restarts so a pair whose
    -- pieces are individually worthless still gets found.
    local fx = has.gfx and { setsOf = gearOracle.setsOf, setTier = gearOracle.setTier } or nil;
    if has.optim and type(optim.optimizePicks) == 'function' and weightsActive() then
        local op = {};
        for label, cands in pairs(pools) do
            local arr = {};
            for _, r in ipairs(cands) do
                -- candidateStats, not bare effStats: your copy's augments weigh
                -- in here exactly as they do in scoreOfItem's per-item sorts.
                arr[#arr + 1] = { stats = candidateStats(r, useLevel) or {}, ref = r };
            end
            if #arr > 0 then op[label] = arr; end
        end
        local ok, res = pcall(optim.optimizePicks, op, nil, {
            -- Two picks are the SAME physical item when they are the same record,
            -- share an Id, or share a NAME (legacy gear.lua duplicates -- /dl dedupe
            -- fodder -- must not double a ring you own once). Coexisting then needs
            -- two owned copies; unknown Id counts as one copy (conservative).
            conflict = function(a, b)
                if a == b or (a.Id ~= nil and a.Id == b.Id)
                   or string.lower(tostring(a.Name or '?')) == string.lower(tostring(b.Name or '??')) then
                    local copies = (a.Id ~= nil) and (oc[a.Id] or 0) or 1;
                    return copies < 2;
                end
                return false;
            end,
            effects = fx,
            -- Reserved slots (RSlot): a piece that takes another slot away is
            -- worth that slot too. Without this the set-level pick double-counts
            -- -- Henrik's field case, a Royal Cloak (MP+20, Refresh+1) beating
            -- Dalmatica because the Refresh head it eats was still being added
            -- on top of it. Same resolver the builder's red "RESERVED" box uses.
            reserves = rsv.maskOf,
        });
        if ok and type(res) == 'table' and type(res.picks) == 'table' then
            jointPick = {};
            for label, ci in pairs(res.picks) do jointPick[label] = op[label][ci].ref; end
            if type(res.reserved) == 'table' then
                jointResv = {};
                for label, ref in pairs(res.reserved) do jointResv[label] = ref; end
            end
        end
    end

    -- Stage 3: build each slot's list in EQUIP_SLOTS order (Main before Sub).
    -- Unmarked slots are preserved FIRST (not in loop order), so a paired slot
    -- being rebuilt sees its partner's kept list no matter which of the two
    -- labels EQUIP_SLOTS visits first.
    for _, sl in ipairs(EQUIP_SLOTS) do
        if mask[sl.label] ~= true and M.working[sl.label] ~= nil then
            built[sl.label] = M.working[sl.label];
        end
    end
    local pairDone = {};   -- labels the pair-aware dynamic builder already filled
    for _, sl in ipairs(EQUIP_SLOTS) do
        if mask[sl.label] ~= true or pairDone[sl.label] == true then goto continue; end
        -- Dynamic PAIRED slots with BOTH halves being rebuilt: one running top-2
        -- walk (gearoptim.pairLadders) fills both chains. Building slot 1's full
        -- ladder and then barring slot 2 from everything in it starved slot 2
        -- whenever each upgrade beat the last (field case: Curates' + Roundel
        -- earrings under Cure Potency weights both queued on Ear1, Ear2 empty).
        local pairWith = PAIR_OF[sl.label];
        if dyn and pairWith ~= nil and mask[pairWith] == true
           and has.optim and type(optim.pairLadders) == 'function' then
            local ds = {};
            for _, r in ipairs(pools[sl.label] or {}) do
                ds[#ds + 1] = { ref = r, score = scoreOfItem(r, useLevel), level = r.Level or 0,
                                copies = (r.Id ~= nil) and (oc[r.Id] or 0) or 1,
                                id = r.Id, name = r.Name,
                                breaks = has.lscale and gearOracle.levelThresholds(r.Id) or nil };
            end
            local pins = {};
            if jointPick ~= nil then
                for _, lbl in ipairs({ sl.label, pairWith }) do
                    local j = jointPick[lbl];
                    if j ~= nil then
                        for _, d in ipairs(ds) do
                            if d.ref == j then pins[#pins + 1] = d; break; end
                        end
                    end
                end
            end
            -- Banded pair ladders first (the levelLadder twin: value re-scored at
            -- every band edge, between-level windows at breakpoints); the classic
            -- static top-2 walk stays as the fallback.
            local okp, cA, cB;
            if type(optim.pairLevelLadders) == 'function' then
                okp, cA, cB = pcall(optim.pairLevelLadders, ds, {
                    cap = useLevel,
                    scoreAt = function(ref, L) return scoreOfItem(ref, L); end,
                    pins = pins,
                });
            end
            if not (okp and type(cA) == 'table' and type(cB) == 'table') then
                okp, cA, cB = pcall(optim.pairLadders, ds, { pins = pins });
            end
            if okp and type(cA) == 'table' and type(cB) == 'table' then
                local lA, lB = {}, {};
                for _, d in ipairs(cA) do lA[#lA + 1] = { rec = d.ref, minLevel = d.minLevel, maxLevel = d.maxLevel }; end
                for _, d in ipairs(cB) do lB[#lB + 1] = { rec = d.ref, minLevel = d.minLevel, maxLevel = d.maxLevel }; end
                if #lA > 0 then built[sl.label] = lA; end
                if #lB > 0 then built[pairWith] = lB; end
                pairDone[sl.label] = true;
                pairDone[pairWith] = true;
                goto continue;
            end
        end
        local cands = pools[sl.label];
        -- Sub: full pool (shields/grips + 1H weapons), then keep only picks legal
        -- with the Main we already built (Main precedes Sub). Equip-correct: the
        -- auto-build answers "best usable now", so the DW gate applies.
        if sl.gear == 'Sub' then
            local mp = bestByLevel(built['Main'], useLevel, 'Main');
            cands = subFilter(inField(subCandidatePool(job, useLevel)), mp and mp.rec or nil, job, useLevel);
            -- Joint marginal pick for Sub: everything already chosen is the fixed
            -- background, so a Sub that only re-adds capped stats stays home --
            -- while baseComposition pre-loads the chosen pieces' SET counts, so a
            -- grip/shield that completes a set is credited its bonus (credit
            -- added, the offered pool never narrowed -- the Sub HARD RULE).
            if jointPick ~= nil and #cands > 0 then
                local arr, bg = {}, {};
                for _, r in ipairs(cands) do arr[#arr + 1] = { stats = candidateStats(r, useLevel) or {}, ref = r }; end
                for _, rec in pairs(jointPick) do bg[#bg + 1] = candidateStats(rec, useLevel) or {}; end
                local sfx = nil;
                if fx ~= nil then
                    sfx = { setsOf = fx.setsOf, setTier = fx.setTier, baseComposition = jointPick };
                end
                local ok, res = pcall(optim.optimizePicks, { Sub = arr }, nil, { baseStats = bg, effects = sfx });
                if ok and type(res) == 'table' and type(res.picks) == 'table' then
                    jointPick.Sub = (res.picks.Sub ~= nil) and arr[res.picks.Sub].ref or nil;
                end
            end
        end
        -- Paired slot whose partner is NOT being rebuilt alongside it (partner
        -- unmasked, or non-dynamic mode): a single-copy item anywhere in the
        -- partner's FINAL list must not appear anywhere in THIS slot's list --
        -- the level flatten walks each chain independently, so only DISJOINT
        -- chains can never resolve both slots to the same piece. Matched by Id
        -- AND name (legacy duplicate entries). Both-halves-dynamic pairs never
        -- reach this: pairLadders above builds them disjoint by construction.
        if cands ~= nil then
            local other = PAIR_OF[sl.label];
            if other ~= nil and built[other] ~= nil then
                local blkId, blkName = {}, {};
                for _, it in ipairs(built[other]) do
                    local r = it.rec;
                    if r ~= nil and (r.Id == nil or (oc[r.Id] or 0) < 2) then
                        if r.Id ~= nil then blkId[r.Id] = true; end
                        blkName[string.lower(tostring(r.Name or '?'))] = true;
                    end
                end
                if next(blkId) ~= nil or next(blkName) ~= nil then
                    local f = {};
                    for _, r in ipairs(cands) do
                        if not (r.Id and blkId[r.Id])
                           and not blkName[string.lower(tostring(r.Name or '?'))] then
                            f[#f + 1] = r;
                        end
                    end
                    cands = f;
                end
            end
        end
        if cands ~= nil and #cands > 0 then
            local jp = (jointPick ~= nil) and jointPick[sl.label] or nil;
            -- Reserved away by another of the set's picks: this slot is yours
            -- only BELOW the reserver's own level, so the ladder is cut there and
            -- nothing takes over above it. Same law the engine applies at equip
            -- time (arbiter.reservedDrops) -- the set just stops lying about it.
            local resvFrom = nil;
            if jointResv ~= nil and jointResv[sl.label] ~= nil then
                resvFrom = math.max(tonumber(jointResv[sl.label].Level) or 1, 1);
            end
            -- The pair's chain may have claimed the joint pick (it sat as one of
            -- the pair's fallback rungs): the filtered pool is authoritative, so
            -- the pick yields and this slot keeps its own untrimmed ladder.
            if jp ~= nil then
                local inPool = false;
                for _, r in ipairs(cands) do if r == jp then inPool = true; break; end end
                if not inPool then jp = nil; end
            end
            if dyn then
                -- Banded ladder (gearoptim.levelLadder): candidates are re-scored at
                -- every level where value can change (adoption + levelstats
                -- thresholds), so a piece whose worth DECAYS mid-ladder (Garrison
                -- Tunica +1: Refresh+1 dies past Lv.50) gets an explicit
                -- between-level window and the next-best piece takes over. Monotone
                -- slots come back as the classic unranged chain. Joint rule
                -- unchanged: rungs at/above the joint pick's level give way.
                local ladder = nil;
                if has.optim and type(optim.levelLadder) == 'function' then
                    local litems = {};
                    for _, r in ipairs(cands) do
                        litems[#litems + 1] = { ref = r, level = r.Level or 0,
                            breaks = has.lscale and gearOracle.levelThresholds(r.Id) or nil };
                    end
                    local okl, lad = pcall(optim.levelLadder, litems, {
                        cap = useLevel,
                        scoreAt = function(ref, L) return scoreOfItem(ref, L); end,
                        joint = jp,
                        emptyFrom = resvFrom,
                    });
                    if okl and type(lad) == 'table' then
                        ladder = {};
                        for _, e in ipairs(lad) do
                            ladder[#ladder + 1] = { rec = e.ref, minLevel = e.minLevel, maxLevel = e.maxLevel };
                        end
                    end
                end
                if ladder ~= nil then
                    if #ladder > 0 then built[sl.label] = ladder; end
                else
                    -- Fallback (gearoptim absent): the classic single-level chain.
                    local byLevel = {};
                    for _, r in ipairs(cands) do byLevel[#byLevel + 1] = r; end
                    table.sort(byLevel, function(a, b)
                        if (a.Level or 0) ~= (b.Level or 0) then return (a.Level or 0) < (b.Level or 0); end
                        return scoreOfItem(a, useLevel) > scoreOfItem(b, useLevel);
                    end);
                    -- Seed at 0 (not -inf): keep an item only when it actually scores > 0 on the
                    -- weighted stats, so a 0-value item is never kept just for being the lowest level.
                    local kept, bestScore = {}, 0;
                    for _, r in ipairs(byLevel) do
                        local sc = scoreOfItem(r, useLevel);
                        if sc > bestScore then kept[#kept + 1] = { rec = r }; bestScore = sc; end
                    end
                    -- Reserved away: every surviving rung is closed BELOW the
                    -- reserver's level (each one, not just the top -- the flatten
                    -- takes the highest live rung, so a single window would just
                    -- hand the slot to the rung underneath).
                    if resvFrom ~= nil then
                        local trimmed = {};
                        for _, it in ipairs(kept) do
                            if (it.rec.Level or 0) < resvFrom then
                                trimmed[#trimmed + 1] = { rec = it.rec, maxLevel = resvFrom - 1 };
                            end
                        end
                        kept = trimmed;
                    -- The JOINT pick caps the ladder: rungs at/above its level give way
                    -- (they would win the level flatten and undo the set-level choice);
                    -- lower rungs stay as leveling fallbacks. A joint EMPTY leaves the
                    -- ladder alone -- it still earns its keep below the build level.
                    elseif jp ~= nil then
                        local trimmed = {};
                        for _, it in ipairs(kept) do
                            if (it.rec.Level or 0) < (jp.Level or 0) and it.rec ~= jp then trimmed[#trimmed + 1] = it; end
                        end
                        trimmed[#trimmed + 1] = { rec = jp };
                        kept = trimmed;
                    end
                    if #kept > 0 then built[sl.label] = kept; end
                end
            else
                if jointPick ~= nil then
                    -- Set-level choice: fill only what the joint optimizer chose.
                    if jp ~= nil then built[sl.label] = { { rec = jp } }; end
                else
                    -- No weights active: per-item greedy (score > 0 to fill).
                    local best, bestSc = nil, 0;
                    for _, r in ipairs(cands) do
                        local sc = scoreOfItem(r, useLevel);
                        if sc > bestSc then bestSc = sc; best = r; end
                    end
                    if best ~= nil then built[sl.label] = { { rec = best } }; end
                end
            end
        end
        ::continue::
    end
    if not M._finishAutoBuild(built, M.working, mask, ui.keepAutoAcc[1]) then return 0, 0; end
    M.working = built;
    _setDirty = true;   -- Auto-build modified the working set -> unsaved changes
    -- Report counts to the caller (the button formats the status line -- setStatus
    -- is defined further down, out of this function's scope).
    local nSlots, nRows = 0, 0;
    for _, list in pairs(built) do nSlots = nSlots + 1; nRows = nRows + #list; end
    return nSlots, nRows;
end

local function setStatus(msg, isErr)
    msg = msg or '';
    -- OFF-JOB COMMITS ARE NOT LIVE (2026-08-06). Every Sets-tab receipt funnels
    -- through here, and several of them end in "-- live now (hot-swapped)" /
    -- "committed and live" because a commit normally fires '/dl sets reload'.
    -- That reload re-reads the job the ENGINE is on, so while browsing it is a
    -- no-op and the claim is false -- a receipt contradicting the banner two
    -- lines above it is worse than saying nothing. Correct it at the ONE sink
    -- rather than in seven call sites: the file was still written, only its
    -- liveness changed.
    if jbrowse ~= nil and jbrowse.active() and msg ~= '' and not (isErr == true) then
        msg = msg:gsub(' %-%- live now %(hot%-swapped%)%.?$', '.')
                 :gsub(' %-%- committed and live%.?$', ' -- committed.')
                 :gsub(' %-%- live now[^%.]*%.?$', '.')
            .. '  (' .. tostring(jbrowse.selected()) .. ' is not your live job -- it takes effect when you change to it.)';
    end
    ui.setsStatus = msg;
    ui.setsStatusErr = (isErr == true);
    ui.setsStatusAt = os.clock();   -- stamp for the 5s auto-expiry (see the render site)
end

-- Resolve a source set into the working model (slotLabel -> { entry, ... }), owned/known
-- gear only -- the shared core of every "Copy from" flow. No side effects: the callers
-- decide whether to load the result into M.working (single copy) or feed it straight to
-- buildCommitSlots for a new set (the "New set(s)" batch). Three source kinds:
--
--   workingFromDynamic(name)  -> working                 (another Dynamic set)
--   workingFromStatic(name)   -> working, notBestFirst   (a legacy static set)
--   workingFromLac(name)      -> working                 (an old FFXI-LAC Dynamic set)
--
-- The legacy paths route through the pinned pure transform in dlac\gear\setimport (the
-- headless suite covers its ordering / best-first rules); notBestFirst names the slots
-- whose candidate order diverges from LAC's first-in-list (ADR 0008), for the caller's
-- per-slot chat warning.
-- ALL FOUR source kinds run the ONE transform (dlac\gear\setimport) now. The
-- dynamic path used to hand-roll the same slot walk, which meant the drop
-- accounting Henrik asked for (2026-07-31: skip what you don't own, SAY so, never
-- refuse the set) would have had to exist in two places that must agree -- the
-- exact shape that produced the vanished-mark bug hours earlier. One walk, one
-- set of counts, every kind.
local function importVia(setT, wantBestFirst)
    local simport = require('dlac\\gear\\setimport');   -- function-scoped: gearui is near the 200-local cap
    local r = simport.importStaticSet(setT, EQUIP_SLOTS, resolveSetItem);
    return r.working, (wantBestFirst and r.notBestFirst or {}),
           { names = r.missing, count = r.missingCount };
end

local NO_MISS = { names = {}, count = 0 };

local function workingFromDynamic(srcName)
    local built, miss = {}, NO_MISS;
    pcall(function()
        local dyn = profsets.getDynamicSets();
        local setT = (type(dyn) == 'table') and dyn[srcName] or nil;
        if type(setT) ~= 'table' then return; end
        local w, _nb, m = importVia(setT, false);   -- locals: a bare `_` here writes a GLOBAL
        built, miss = w, m;
    end);
    return built, {}, miss;
end

local function workingFromStatic(srcName)
    local working, notBest, miss = {}, {}, NO_MISS;
    pcall(function()
        local S = profsets.getSetsRoot();
        if type(S) ~= 'table' then return; end
        local setT = S[srcName];
        if type(setT) ~= 'table' then return; end
        working, notBest, miss = importVia(setT, true);
    end);
    return working, notBest, miss;
end

-- An old FFXI-LAC Dynamic set: the `sets.Dynamic` block inside a legacy <JOB>.lua
-- (or its pre-profiles backup) -- dlac's own sets from before profile storage.
-- Same per-slot candidate shape as a Dynamic set, so it rides the same transform
-- as the statics -- but NOT their best-first warning: those lists were already
-- read by dlac's highest-item-Level rule, so importing one reproduces exactly
-- what it did. The ADR 0008 divergence is a LuaAshitacast-static fact only.
local function workingFromLac(srcName)
    local working, miss = {}, NO_MISS;
    pcall(function()
        local sets = profsets.getLacSets();
        local setT = (type(sets) == 'table') and sets[srcName] or nil;
        if type(setT) ~= 'table' then return; end
        local w, _nb, m = importVia(setT, false);
        working, miss = w, m;
    end);
    return working, {}, miss;
end

-- An ASHITACAST (LegacyAC) set, out of config\legacyac\<Char>_<JOB>.xml. Rides
-- the SAME transform as the other two: gear\acimport hands back a plain
-- `label -> "Item Name"` table, importStaticSet wraps each single item as a
-- one-candidate list, and resolveSetItem's string path matches it against this
-- character's owned gear (case-insensitively -- the format says names are not
-- case sensitive, and real files write `hlr. cap +1`). One candidate per slot,
-- so the ADR 0008 best-first warning cannot apply: there is no order to diverge
-- from.
local function workingFromAc(srcName)
    local working, miss = {}, NO_MISS;
    pcall(function()
        local sets = profsets.getAcSets();
        local setT = (type(sets) == 'table') and sets[srcName] or nil;
        if type(setT) ~= 'table' then return; end
        local w, _nb, m = importVia(setT, false);
        working, miss = w, m;
    end);
    return working, {}, miss;
end

-- What an Ashitacast source could NOT carry into dlac (augment fingerprints,
-- lock attributes), as one sentence -- or nil. Printed, never swallowed: two
-- sets in the file that drove this exist ONLY to pin an augment, and would
-- otherwise arrive looking like pointless one-piece sets (hard rule 12).
local function acDropNote(srcName)
    local note = nil;
    pcall(function()
        local acimp = require('dlac\\gear\\acimport');
        note = acimp.dropNote(profsets.acSetInfo()[srcName]);
    end);
    return note;
end

-- #(a working table): count filled slots (working is keyed by label, not an array).
local function countFilledSlots(working)
    local n = 0;
    for _, list in pairs(working) do
        if type(list) == 'table' and #list > 0 then n = n + 1; end
    end
    return n;
end

-- What each source kind is CALLED, everywhere the player is told about it (status
-- lines, the replace confirmation, the chat warning). One table, so a fourth kind
-- can never end up named two different things in two places.
local KIND_WORD = { dynamic = 'dynamic', static = 'static', lac = 'FFXI-LAC', ac = 'Ashitacast' };

-- The legacy column's groups, in display order -- and THE one list, because the
-- Copy-from popup walks these kinds TWICE: once to draw the rows, once to gather
-- what was marked. Those were two separate literals until 2026-07-31, when the
-- Ashitacast group was added to the render and not to the gather: marking one
-- stored the mark, the gather never looked for that kind, and Create answered
-- "Mark at least one set on the left first" over a set the player could see
-- ticked (field, Henrik). A kind that exists in one loop and not the other is
-- unfalsifiable by eye -- so there is one list now, and both loops read it.
local LEGACY_GROUPS = {
    { kind = 'lac',    title = 'Old FFXI-LAC sets' },
    { kind = 'static', title = 'Old Static Sets' },
    { kind = 'ac',     title = 'Ashitacast sets' },
};

-- The one resolver seam: kind -> working, notBestFirst, missing { names, count }.
local function workingForSource(kind, name)
    if kind == 'dynamic' then return workingFromDynamic(name); end
    if kind == 'lac'     then return workingFromLac(name); end
    if kind == 'ac'      then return workingFromAc(name); end
    return workingFromStatic(name);
end

-- Say what an import left behind, in chat, once. Returns the short clause for
-- the (auto-expiring) status line, or nil when nothing was dropped. Henrik
-- 2026-07-31: "if the gear wasn't found, just ignore it, inform (temporarily)
-- and move on instead of not importing it at all" -- so the NAMES go to chat
-- (a 15-piece list does not belong on a status line) and the status line gets
-- the count and a pointer.
local function reportMissing(what, srcName, miss)
    if type(miss) ~= 'table' or (miss.count or 0) <= 0 then return nil; end
    local note = nil;
    pcall(function()
        local simport = require('dlac\\gear\\setimport');
        note = simport.missingNote(miss.names, miss.count, 10);
    end);
    if note == nil then return nil; end
    pcall(print, string.format('[dlac] %s "%s": %s.', what, srcName, note));
    return string.format('  %d piece%s you do not own were skipped -- see chat.',
        miss.count, (miss.count == 1) and '' or 's');
end

-- Copy a source set's slots INTO the currently-selected dynamic set, keeping that
-- set's name (issue #15 / ADR 0008). Never spawns a set named after the source.
-- FULL-REPLACE: the target becomes the source's contents; slots the source doesn't
-- define are cleared. Candidate ORDER is carried verbatim, so a priority list keeps
-- its order; dlac still equips the highest-item-Level candidate (ADR 0008), which
-- diverges from LAC's first-in-list only for a not-best-first slot -- those are named
-- in a per-slot chat warning (statics only; see workingFromLac). The pure transform
-- lives in dlac\gear\setimport so the headless suite can pin it.
local function doCopyFrom(kind, srcName)
    local target = M.workingSetName;
    local working, notBest, miss = workingForSource(kind, srcName);
    local word = KIND_WORD[kind] or 'static';
    local nSlots = countFilledSlots(working);

    -- THE IMPORT ALWAYS HAPPENS (Henrik 2026-07-31). Gear you do not own is
    -- skipped, named and moved past -- never a reason to refuse the set. This
    -- used to bail out entirely when nothing resolved, and that reads as "the
    -- import is broken" when the honest answer is "you don't own this gear yet"
    -- (it cost a field round on the Ashitacast column). Nothing is written to
    -- disk here either way: doCopyFrom fills the WORKING buffer, so an
    -- unwelcome result is undone by re-selecting the set, and the overwrite
    -- confirmation already gated a non-empty target.
    M.working = working;   -- FULL-REPLACE: undefined slots are gone
    ui.setSelected = nil;
    _setDirty = true;      -- copied into the set -> unsaved changes to commit

    -- Per-slot warning for any slot NOT ordered best-first (highest item-Level
    -- first) -- the one case dlac's highest-Level pick diverges from LAC's
    -- first-in-list (ADR 0008). Loud, per hard rule 12: a silent behaviour change
    -- is the failure mode, not the divergence itself.
    for _, label in ipairs(notBest) do
        pcall(print, string.format('[dlac] Copy from %s "%s": slot %s is not ordered best-first (highest item-Level first) -- dlac equips the highest-Level candidate, so its pick may differ from the first in your list. Reorder the slot if you meant strict priority.', word, srcName, label));
    end
    local warnNote = (#notBest > 0)
        and string.format('  %d slot(s) not best-first -- see chat.', #notBest) or '';
    local missNote = reportMissing('Copy from ' .. word, srcName, miss) or '';
    -- Ashitacast carries two things a dlac set cannot (per-piece augment
    -- fingerprints, lock attributes). Say what was dropped rather than let
    -- the set arrive quietly diminished.
    local dropped = (kind == 'ac') and acDropNote(srcName) or nil;
    if dropped ~= nil then
        pcall(print, string.format('[dlac] Copy from Ashitacast "%s": %s', srcName, dropped));
    end
    local augNote = (dropped ~= nil) and '  Some attributes could not be carried -- see chat.' or '';

    if nSlots > 0 then
        setStatus(string.format('Copied %s "%s" into "%s" (%d slots -- whole set replaced). Edit, then Commit.%s%s%s',
            word, srcName, target, nSlots, missNote, warnNote, augNote), false);
    else
        -- Empty is a legitimate outcome, not a failure: an empty set commits on
        -- purpose (a trigger can point at it today and gear can come later --
        -- see commitCurrentSet). Flagged, not refused.
        setStatus(string.format('Copied %s "%s" into "%s" -- but NONE of its gear is in your gear.lua, so "%s" is now EMPTY.%s Add gear (or /dl sync if you just got some), then Commit.',
            word, srcName, target, target, missNote), true);
    end
end

-- Entry point from the Copy from window: refuse without a target, confirm an
-- overwrite, else copy straight in. The overwrite modal is rendered in renderSetsTab.
local function copyFromSet(kind, srcName)
    if M.workingSetName == nil or M.workingSetName == '' then
        setStatus('Create or pick a set first, then copy into it.', true);
        return;
    end
    if kind == 'dynamic' and srcName == M.workingSetName then
        setStatus('That IS the selected set -- pick a different source.', true);
        return;
    end
    -- Non-empty target -> confirm before anything changes (cancel / click-away aborts).
    local filled = 0;
    for _, list in pairs(M.working) do
        if type(list) == 'table' and #list > 0 then filled = filled + 1; end
    end
    if filled > 0 then
        ui._copyConfirm = { src = srcName, target = M.workingSetName, filled = filled, kind = kind };
        ui._copyConfirmOpen = true;   -- one-shot OpenPopup (see renderSetsTab)
        return;
    end
    doCopyFrom(kind, srcName);
end

-- "Copy from" > "New set(s)" mode: create a fresh dynamic set for EACH marked source,
-- kept under its source name -- migrate many legacy statics (or duplicate dynamics) in
-- one click, no naming a set by hand for each. A name already in use gains a '_Copy'
-- suffix (dlac\gear\setimport.resolveNewSetNames -- the same plan the popup warns from).
-- Each source is resolved with YOUR owned gear and committed straight into <JOB>.lua
-- (a backup per commit), then ONE '/dl sets reload'. The panel's
-- in-progress working set is borrowed for the build and restored, so an uncommitted edit
-- survives untouched. `sources` = ordered array of { name, kind } -- every kind
-- workingForSource resolves ('dynamic', 'static', 'lac', 'ac').
local function copyAsNewSets(job, sources)
    if not has.setmgr then setStatus('setmanager unavailable.', true); return; end
    if job == nil or job == '' then setStatus('Unknown job (are you logged in?).', true); return; end
    if type(sources) ~= 'table' or #sources == 0 then
        setStatus('Mark at least one set to import first.', true); return;
    end
    local simport = require('dlac\\gear\\setimport');
    local plan = simport.resolveNewSetNames(sources, profsets.dynamicSetNames());
    -- Borrow the panel's working state (mirror autoBuildAll / modeSetRefs) so a commit
    -- loop that overwrites M.working leaves the user's in-progress edit intact.
    local keepW, keepN, keepSel, keepDirty = M.working, M.workingSetName, ui.setSelected, _setDirty;
    local made, blank, failed, renamed, dropped, skipped = 0, 0, 0, 0, 0, 0;
    -- Missing pieces are pooled across the WHOLE batch and reported ONCE. A line
    -- per set is right for a single copy (you want to know what THAT set lost) and
    -- wrong here: migrating a 23-set job file would print 23 lines of chat. The
    -- question a batch actually asks is "what do I still need to acquire", which
    -- is one distinct list.
    local missAll, missSeen = {}, {};
    for _, p in ipairs(plan) do
        local built, _, miss = workingForSource(p.kind, p.name);
        M.working = built;
        local slots = buildCommitSlots();
        -- CREATE IT EITHER WAY (Henrik 2026-07-31). A set whose gear this
        -- character does not own used to be silently skipped, so a migrate of
        -- someone else's job file could report "Created 0 new sets" and look
        -- broken. An empty set is a legitimate placeholder here -- the structure
        -- is what you asked to migrate, and the gear can arrive later -- so it
        -- is created and COUNTED, never dropped on the floor.
        local ok = nil;
        pcall(function() ok = setmgr.commitSet(job, p.finalName, slots); end);
        if ok == true then
            made = made + 1;
            if p.renamed then renamed = renamed + 1; end
            if #slots == 0 then blank = blank + 1; end
            if type(miss) == 'table' and (miss.count or 0) > 0 then
                skipped = skipped + miss.count;
                for _, nm in ipairs(miss.names or {}) do
                    local k = string.lower(tostring(nm));
                    if not missSeen[k] then
                        missSeen[k] = true;
                        missAll[#missAll + 1] = nm;
                    end
                end
            end
            -- Per set in chat (each one names a different piece), counted
            -- once for the status line: a migrate-many is exactly where a
            -- silently-dropped augment filter would never be noticed.
            local note = (p.kind == 'ac') and acDropNote(p.name) or nil;
            if note ~= nil then
                dropped = dropped + 1;
                pcall(print, string.format('[dlac] Imported Ashitacast "%s": %s', p.name, note));
            end
        else
            failed = failed + 1;
        end
    end
    M.working, M.workingSetName, ui.setSelected, _setDirty = keepW, keepN, keepSel, keepDirty;
    -- ONE line for the whole batch: the distinct gear this character is short of.
    if skipped > 0 then
        pcall(function()
            local note = simport.missingNote(missAll, skipped, 20);
            if note ~= nil then
                pcall(print, string.format('[dlac] Imported %d set%s. %s.',
                    made, (made == 1) and '' or 's', note));
            end
        end);
    end
    if made > 0 then
        profsets.invalidate();
        pcall(function() AshitaCore:GetChatManager():QueueCommand(1, '/dl sets reload'); end);
    end
    setStatus(string.format('Created %d new set%s%s%s%s%s%s%s',
        made, (made == 1) and '' or 's',
        (made > 0) and ' -- committed and live (hot-swapped).' or ' -- nothing created.',
        (renamed > 0) and string.format('  %d renamed _Copy (name already existed).', renamed) or '',
        (blank > 0) and string.format('  %d came out EMPTY (none of their gear is yours yet) -- kept as placeholders.', blank) or '',
        (skipped > 0) and string.format('  %d piece%s skipped: not in your gear.lua -- see chat.', skipped, (skipped == 1) and '' or 's') or '',
        (dropped > 0) and string.format('  %d had augment/lock attributes dlac cannot carry -- see chat.', dropped) or '',
        (failed > 0) and string.format('  %d FAILED to commit -- try one by hand for the reason.', failed) or ''),
        (made == 0));
end

-- "Copy to" (Manage... > Copy to): the selected set into other jobs. Its own
-- module (ui\setcopyto -- this chunk sits at the 200-local cap), handed what it
-- needs once. The wear gate is the JOB half only: a set is a level ladder, so a
-- piece above the job's level is the ladder's business, not the copy's.
pcall(function()
    require('dlac\\ui\\setcopyto').configure({
        working    = function() return M.working; end,
        dirty      = function() return _setDirty; end,
        slotsFor   = buildCommitSlots,
        slotLabels = EQUIP_SLOTS,
        canWear    = function(rec, job) return gearOracle.canWear(rec, job, math.huge); end,
        setStatus  = setStatus,
        setmgr     = setmgr,
        invalidate = profsets.invalidate,
        esc        = fmt.esc,
        COL        = COL,
    });
end);

-- quiet=true (a batch edit, Henrik 07-20: "just state how many sets
-- you've rebuilt, not one line for each"): no per-set status and no per-set
-- '/dl sets reload' -- the caller queues ONE reload and one summary at the
-- end. Returns true on a successful commit either way.
local function commitCurrentSet(job, quiet)
    if not has.setmgr then setStatus('setmanager unavailable.', true); return false; end
    if M.workingSetName == nil or M.workingSetName == '' then setStatus('No set selected (pick one, or type a name + New).', true); return false; end
    if job == nil or job == '' then setStatus('Unknown job (are you logged in?).', true); return false; end
    local slots = buildCommitSlots();
    -- An EMPTY set commits on purpose: it's a valid placeholder -- a trigger can
    -- point at it today and gear can come later; dispatching it changes nothing
    -- and leaves worn gear alone (maxmp batteries still cover its slots).
    local emptyNote = (#slots == 0) and '  (EMPTY set: dispatching it changes no gear)' or '';
    local ok, action, backup = nil, nil, nil;
    local pok = pcall(function() ok, action, backup = setmgr.commitSet(job, M.workingSetName, slots); end);
    if pok and ok == true then
        _setDirty = false;         -- committed -> the working set now matches what's saved
        profsets.invalidate();     -- re-read the job file so the Sets list reflects the change
        if not quiet then
            -- Hot-swap the running engine's copy: gProfile.Sets is a live table in the
            -- LAC state, so no LAC reload -- the engine confirms (or refuses) in chat.
            pcall(function() AshitaCore:GetChatManager():QueueCommand(1, '/dl sets reload'); end);
            setStatus(string.format('%s "%s" for %s -- live now (hot-swapped).  backup: %s%s',
                tostring(action), tostring(M.workingSetName), tostring(job), tostring(backup), emptyNote), false);
        end
        return true;
    end
    if not quiet then setStatus('Commit failed: ' .. tostring(action), true); end
    return false;
end

local function deleteCurrentSet(job)
    if not has.setmgr then setStatus('setmanager unavailable.', true); return; end
    if M.workingSetName == nil or M.workingSetName == '' then setStatus('No set selected.', true); return; end
    if job == nil or job == '' then setStatus('Unknown job (are you logged in?).', true); return; end
    local ok, action, backup = nil, nil, nil;
    local pok = pcall(function() ok, action, backup = setmgr.deleteSet(job, M.workingSetName); end);
    if pok and ok ~= true then
        -- Copy-from seeds a STATIC set into the panel under its own name; Delete
        -- then looks in sets.Dynamic and misses (field confusion). Point at the
        -- right tool instead of a bare failure.
        local isStatic = false;
        pcall(function()
            for _, nm in ipairs(profsets.staticSetNames()) do
                if nm == M.workingSetName then isStatic = true; break; end
            end
        end);
        if isStatic then
            setStatus(string.format('"%s" is a STATIC set (Delete removes Dynamic ones). Use the "Delete static" picker next to Copy from.',
                tostring(M.workingSetName)), true);
            return;
        end
        -- Not on disk and not static: a working set that never committed (e.g. its
        -- commit failed). There is nothing to delete -- discard the working copy so
        -- the name doesn't haunt the panel until a reload (field bug: Midcast_STR-VIT).
        if tostring(action):find('set not found', 1, true) ~= nil then
            local nm = tostring(M.workingSetName);
            M.working = {}; M.workingSetName = nil; ui.setSelected = nil; _setDirty = false;
            setStatus(string.format('"%s" was never committed -- discarded the unsaved working set (nothing on disk to delete).', nm), false);
            return;
        end
    end
    if pok and ok == true then
        profsets.invalidate();
        pcall(function() AshitaCore:GetChatManager():QueueCommand(1, '/dl sets reload'); end);
        setStatus(string.format('deleted "%s" for %s -- live now (hot-swapped).  backup: %s',
            tostring(M.workingSetName), tostring(job), tostring(backup)), false);
        M.working = {}; M.workingSetName = nil; ui.setSelected = nil; _setDirty = false;
    else
        setStatus('Delete failed: ' .. tostring(action), true);
    end
end

-- Rename the selected set EVERYWHERE it is referenced (Henrik 2026-07-20: "I
-- don't want to look for everywhere it is used"): the sets file re-keys the
-- block (content untouched, setmgr.renameSet's backup/parse-check rails),
-- every trigger rule pointing at the old name is rewritten (triggersui
-- commits -- live at once), and the per-set weight stores (points / slot
-- marks / priority / mode + undo snapshots) move along. The panel follows
-- under the new name and the engine hot-swaps sets like Commit. A set that
-- was never committed just renames in the panel.
local function renameCurrentSet(job, newName)
    if not has.setmgr then setStatus('setmanager unavailable.', true); return false; end
    local old = M.workingSetName;
    if old == nil or old == '' then setStatus('No set selected.', true); return false; end
    if job == nil or job == '' then setStatus('Unknown job (are you logged in?).', true); return false; end
    newName = tostring(newName or ''):gsub('^%s+', ''):gsub('%s+$', '');
    if newName == '' then setStatus('Type the new name first.', true); return false; end
    if newName == old then setStatus('That is already the name.', true); return false; end
    for _, nm in ipairs(profsets.dynamicSetNames()) do
        if string.lower(nm) == string.lower(newName) then
            setStatus(string.format('A set named "%s" already exists -- pick another name.', nm), true);
            return false;
        end
    end
    local ok, action = nil, nil;
    local pok = pcall(function() ok, action = setmgr.renameSet(job, old, newName); end);
    if not pok then setStatus('Rename failed: ' .. tostring(action or 'internal error'), true); return false; end
    local onDisk = (ok == true);
    if not onDisk and tostring(action):find('set not found', 1, true) == nil then
        setStatus('Rename failed: ' .. tostring(action), true);
        return false;
    end
    local rules = 0;
    pcall(function() rules = require('dlac\\ui\\triggersui').renameSetRefs(old, newName) or 0; end);
    if has.optim and optim.renameSetKey ~= nil then
        pcall(optim.renameSetKey, job, old, newName);
        pcall(optim.saveWeights);
    end
    M.workingSetName = newName;
    profsets.invalidate();
    pcall(function() AshitaCore:GetChatManager():QueueCommand(1, '/dl sets reload'); end);
    setStatus(string.format('Renamed "%s" -> "%s"%s; %d trigger rule%s updated; weights moved along -- live now (hot-swapped).',
        old, newName,
        onDisk and '' or ' (never committed -- panel renamed, nothing on disk to re-key)',
        rules, (rules == 1) and '' or 's'), false);
    return true;
end

-- Auto-Build All (Henrik 2026-07-20): build and COMMIT every dynamic set of
-- this job that has stat weights set (per-set points or a priority list) --
-- Load, bind and solve each set. Write the job once with a single complete
-- pre-build backup. The panel returns to the set it showed.
-- The receiving half of a weights-bearing profile import (exports carry
-- weights and EMPTY set shells, never equipment -- the importer's own gear
-- fills them here), and the controls row's "Auto-Build All" button. A set
-- whose weights score nothing keeps its current contents (no empty commit).
-- Returns built, skippedNoWeights, scoredNothing, failed, unresolved.
local function autoBuildAll(job, level)
    if not has.setmgr then setStatus('setmanager unavailable.', true); return 0, 0, 0; end
    if job == nil or job == '' then setStatus('Unknown job (are you logged in?).', true); return 0, 0, 0; end
    profsets.invalidate();          -- an import may have just written the sets file
    local names = profsets.dynamicSetNames();
    local weighted = {};
    if has.optim then
        pcall(function()
            for _, k in ipairs(optim.perSetKeys() or {}) do weighted[k] = true; end
            for _, k in ipairs(optim.prioPerSetKeys() or {}) do weighted[k] = true; end
        end);
    end
    local todo = {};
    for _, nm in ipairs(names) do
        if weighted[tostring(job) .. '|' .. nm] == true then todo[#todo + 1] = nm; end
    end
    if #todo == 0 then
        setStatus('No set of this job has stat weights set -- nothing to auto-build.', true);
        return 0, #names, 0;
    end
    local prevName = M.workingSetName;
    local built, empty, failed, protected = 0, 0, 0, {};
    local edits = {};
    for _, nm in ipairs(todo) do
        loadSet(nm);
        if has.optim and optim.bindSetWeights ~= nil then pcall(optim.bindSetWeights, job, nm); end
        ui._wbuf = {};
        invalidateCandidates();
        local ok, nSlots, _, why = pcall(autoBuild, job, level);
        if not ok then
            failed = failed + 1;
        elseif why then
            protected[#protected + 1] = nm;
        elseif (nSlots or 0) > 0 then
            edits[#edits + 1] = { name = nm, slots = buildCommitSlots() };
        else
            empty = empty + 1;
            _setDirty = false;      -- untouched set: no unsaved-changes flag
        end
    end
    local problem;
    if #edits > 0 then
        local ok, saved, why = pcall(setmgr.commitSets, job, edits);
        if ok and saved then
            built = #edits;
            profsets.invalidate();
        else
            failed = failed + #edits;
            problem = tostring(ok and why or saved);
        end
    end
    -- Put the panel back on the set it showed before the sweep, then ONE
    -- engine hot-swap for everything the loop committed.
    if prevName ~= nil then
        loadSet(prevName);
        if has.optim and optim.bindSetWeights then pcall(optim.bindSetWeights, job, prevName); end
        ui._wbuf = {};
        invalidateCandidates();
    else
        M.working = {}; M.workingSetName = nil; ui.setSelected = nil; _setDirty = false;
        ui.lostAccRows = nil;
    end
    if built > 0 then
        pcall(function() AshitaCore:GetChatManager():QueueCommand(1, '/dl sets reload'); end);
    end
    local skipped = #names - #todo;
    setStatus(string.format('Auto-built %d set%s%s%s%s%s%s',
        built, (built == 1) and '' or 's',
        (empty > 0) and string.format(' (%d scored nothing and kept their contents)', empty) or '',
        (#protected > 0) and (' (unresolved AutoAcc pieces, kept unchanged: ' .. table.concat(protected, ', ') .. ')') or '',
        (failed > 0) and string.format(' (%d failed: %s)', failed, problem or 'could not build') or '',
        (skipped > 0) and string.format(' (%d without weights untouched)', skipped) or '',
        (built > 0) and ' -- committed and live.' or ' -- no changes.'), failed > 0 or #protected > 0);
    return built, skipped, empty, failed, #protected;
end

-- A weights-bearing job import auto-builds its sets the moment it lands
-- (profilesmenu calls back; configure MERGES, so this late wiring keeps the
-- ui/COL deps from line ~194). Only possible when the import targeted THIS
-- character's ACTIVE profile under the CURRENT job -- the candidate pools
-- (owned gear, job/level usability) are the current job's; anything else
-- gets a pointer to the Sets tab's Auto-Build All instead.
pmenu.configure({ afterImport = function(dstChar, dstProf, jobName)
    local prof = require('dlac\\profiles');
    if dstChar ~= prof.currentCharFolder() or dstProf ~= prof.activeName() then
        return '  (sets not auto-built: they landed outside this character\'s active profile -- switch there and click Auto-Build All on the Sets tab)';
    end
    local job, level = getPlayerInfo();
    if job == nil or tostring(job) ~= tostring(jobName) then
        return string.format('  (sets not auto-built: you are on %s and the import is %s -- switch job and click Auto-Build All on the Sets tab)',
            tostring(job or '?'), tostring(jobName));
    end
    -- The opt-out (Menu > Settings > "Auto-build sets on import", /dl
    -- autobuildimport). Checked LAST, after the two "we couldn't anyway"
    -- gates, so turning it off never changes which reason you are told.
    -- Off = the import lands verbatim: an export that carried its gear keeps
    -- that gear, which is the whole point of ticking "Set equipment".
    if sf.flags.autobuildimport == false then
        return '  (sets not auto-built: "Auto-build sets on import" is off -- they landed exactly as exported. Auto-Build All on the Sets tab re-solves them with your own gear.)';
    end
    if _setDirty then
        return '  (sets not auto-built: the open set has unsaved edits. Review them before using Auto-Build All.)';
    end
    local built, _, empty, failed, protected = autoBuildAll(job, level);
    return string.format('  Auto-built %d imported set%s from their stat weights with YOUR gear%s%s%s.',
        built, (built == 1) and '' or 's',
        (empty > 0) and string.format(' (%d scored nothing you own)', empty) or '',
        ((protected or 0) > 0) and string.format(' (%d kept for unresolved AutoAcc pieces)', protected) or '',
        ((failed or 0) > 0) and string.format(' (%d failed to commit)', failed) or '');
end });

-- (the stat-weights editor body moved to dlac\weightsui.lua -- wui.editor().)

-- Add-item popup: usable owned items for the selected slot not already in its list.
-- One row of the + Add list: browse-row treatment -- alternating bg, reserved
-- name column, Lv / stats columns, red = stored. Returns true when clicked.
local function renderAddRow(rec, ordinal, level, nameW)
    local bg = (ordinal % 2 == 0) and { 1, 1, 1, 0.03 } or { 1, 1, 1, 0.07 };
    imgui.PushStyleColor(ImGuiCol_ChildBg, bg);
    imgui.BeginChild('##addrow_' .. tostring(rec.Id or ordinal) .. '_' .. ordinal, { -1, 22 }, false);
    icons.renderIcon(rec.Id, 18, rec);   -- virtuals (dlac:*) get the element wheel
    -- Controller: the piece just added leaves the list, so the cursor goes to
    -- the row that takes its place and the next piece is one press away
    -- (Henrik, 2026-11-17 -- it used to jump to the top).
    if ui._padAddRow == ordinal then
        ui._padAddRow = nil;
        M._pad().focusHere();
    end
    local clicked = imgui.Selectable('##addsel_' .. ordinal, false) and M._pad().pressAllowed();
    if clicked and M._pad().active() then ui._padAddRow = ordinal; end
    -- On a controller the list is what you came for: the first piece is under
    -- the cursor the moment the picker opens (a no-op with the pad at rest).
    if ordinal == 1 then M._pad().defaultFocusHere(); end
    if imgui.IsItemHovered() then renderItemTooltip(rec); end
    local nameCol = 26;
    imgui.SameLine(nameCol);
    -- Greyed out = you do not own it (ADR 0026): addable on purpose, and the engine
    -- skips it until the day it lands in your bags. It outranks the in-storage red
    -- for the same reason it always did -- not having it at all is the more basic
    -- fact. The literal "(not owned)" tag is gone (Henrik 2026-08-04): with the tick
    -- on, a third of the list wore it, and a tag repeated that often stops being
    -- read. The colour carries it alone now -- the hover line that briefly said
    -- so as well came out on 08-05 (it fired on every row of an unowned list).
    local mine = (rec.Virtual == true) or owned.haveInBags(rec);
    local nameColr = (not mine) and COL.UNOWN
        or (owned.isVaulted ~= nil and owned.isVaulted(rec) and COL.VAULT)
        or (owned.isStored(rec) and COL.ERR or COL.USABLE);
    imgui.TextColored(nameColr, fmt.esc(rec.Name or '?') .. fmt.qtyTag(rec));
    imgui.SameLine(nameCol + (nameW or 200));
    imgui.TextColored(COL.LEVEL, string.format('Lv%2d', rec.Level or 0));
    local ss = fmt.statSummary(rec, level);
    if ss ~= '' then
        imgui.SameLine(nameCol + (nameW or 200) + 46);
        imgui.TextColored(COL.STATS, fmt.esc(ss));
    end
    local at = fmt.augTag(rec);                        -- your copy's augments, gold
    if at ~= '' then
        imgui.SameLine(0, 10);
        imgui.TextColored(COL.SCORE, fmt.esc(at));
    end
    imgui.EndChild();
    imgui.PopStyleColor(1);
    return clicked;
end

local function renderAddPopup(job, level)
    if not imgui.BeginPopup('##ffxilac_addpick') then return; end
    if ui.setSelected == nil then
        imgui.TextColored(COL.DIM, 'No slot selected.');
    else
        -- Gated add (a section's "Add more"): say so loudly -- every click below
        -- stamps this mode gate on the new row.
        if ui._addGate ~= nil then
            imgui.TextColored(COL.JOBS, '@' .. fmt.esc(tostring(ui._addGate)) .. '  -- every piece added is gated on this mode');
        end
        -- No title and no usage line (Henrik 2026-11-06): the slot is the row you
        -- clicked + Add on, and the two stretched the popup to nearly twice the
        -- list's width. Row 1 = Sort, "Show gear I don't own" and Type; row 2 =
        -- Search and the two hide ticks. Nothing between the sort combo and the
        -- SameLine after the pool submits a widget, so the pool is built in between.
        renderSortCombo('add');
        -- Candidate pool first (the weapon-type filter's buckets derive from it, so it
        -- has to exist before row 1's Type combo renders). Sub takes the full paired pool.
        local gearKey = GEAR_OF[ui.setSelected] or ui.setSelected;
        local list = M.working[ui.setSelected] or {};
        -- Keyed Name + AugKey, not Name alone: adding one roll of an augment-
        -- split pair must not hide its twin from the picker (they share a Name
        -- on purpose -- the pin is the difference).
        local inList = {};
        for _, it in ipairs(list) do
            if it.rec and it.rec.Name then
                inList[it.rec.Name .. '\1' .. (it.rec.AugKey or '')] = true;
            end
        end
        local useLevel = setBuildLevel(level);   -- "Build as lv.75" lifts the cap for + Add too
        -- "Show gear I don't own" (ADR 0026). Sticky across opens (ui state), NOT
        -- persisted: like the lockstyle picker's tick, it is a way of looking at
        -- the list, not a setting. ANDed with the catalog actually being present,
        -- so `wantAll` means "this list IS the wider pool" and never merely "the
        -- box is ticked" -- otherwise rows would be painted as gear you don't own
        -- on an install with no catalog to have offered them.
        ui.addShowAll = ui.addShowAll or { false };
        local wantAll = (ui.addShowAll[1] == true) and has.catalog;
        local cands = candidatesForSlot(gearKey, job, useLevel, wantAll);
        -- "Available only" (the filter row below) also decides whether a twin in
        -- storage counts as the second copy of a pair.
        local availOnly = ui.addAvail ~= nil and ui.addAvail[1] == true;
        if gearKey == 'Sub' then
            -- Full pool (shields/grips + 1H weapons), paired against EVERY Main
            -- plan -- not just the current pick: that pick is mode/level-dependent,
            -- and a mode-gated staff pick would wrongly hide all 1H weapons. Sets
            -- are plans: a 1H off-hand is addable without the DW trait;
            -- BuildDynamicSets decides at equip time (shield = fallback).
            cands = subFilterAnyMain(subCandidatePool(job, useLevel, wantAll), M.working['Main'], job, useLevel, availOnly);
        end
        local blocked = pairedBlockedIds(ui.setSelected, true, availOnly);
        cands = sortForDisplay(cands);

        ui.addTypeFilter = ui.addTypeFilter or {};   -- weapon-type marks (F2a/F2b); {} = "All"
        imgui.SameLine(0, 14);
        imgui.Checkbox("Show gear I don't own##addall", ui.addShowAll);
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Also offer gear you do not have yet, so a set can be built ahead of the hunt.\n'
                .. 'Those rows are GREYED OUT (the red ones are gear you own but have in storage).\n\n'
                .. 'A piece you do not own is SKIPPED by the engine -- the slot keeps its normal\n'
                .. 'best-by-level pick, and set totals do not count it. The day it reaches your\n'
                .. 'bags it starts being worn, with nothing to change.\n\n'
                .. 'Adding one also puts it on your Wishlist, linked to this job and set.');
        end
        -- Weapon-type filter (F2a/F2b, PRD #14): a multiselect narrowing the VISIBLE
        -- candidates by weapon type -- view-only, never eligibility (HARD RULE 6 /
        -- ADR 0006). Shown only for slots weaponfilter knows (Main / Range / Ammo / Sub)
        -- and only offers the types present in this slot's owned pool. Sub's pool is the
        -- full paired offer (subFilterAnyMain, above) -- the filter hides rows from it,
        -- never re-gating what the picker offers (HARD RULE 6).
        local wf = require('dlac\\gear\\weaponfilter');   -- function-scoped: gearui is near the 200-local cap
        local wfBuckets = wf.presentBuckets(cands, gearKey);
        if #wfBuckets > 0 then
            local nMarked = 0; for _ in pairs(ui.addTypeFilter) do nMarked = nMarked + 1; end
            imgui.SameLine(0, 14);
            imgui.TextColored(COL.DIM, 'Type:'); imgui.SameLine(0, 4);
            imgui.PushItemWidth(150);
            local preview = (nMarked == 0) and 'All'
                or (nMarked == 1 and '1 type' or (nMarked .. ' types'));
            if imgui.BeginCombo('##addtypefilter', preview) then
                -- "All" clears every mark. Marking a specific type auto-deselects All
                -- (nMarked > 0). Checkboxes (not Selectable) keep the dropdown open for
                -- multi-pick without depending on a DontClosePopups flag.
                local allRef = { nMarked == 0 };
                if imgui.Checkbox('All##wf_all', allRef) then ui.addTypeFilter = {}; end
                imgui.Separator();
                for _, b in ipairs(wfBuckets) do
                    local ref = { ui.addTypeFilter[b.key] == true };
                    if imgui.Checkbox(b.label .. '##wf_' .. b.key, ref) then
                        ui.addTypeFilter[b.key] = ref[1] and true or nil;
                    end
                end
                imgui.EndCombo();
            end
            imgui.PopItemWidth();
            if imgui.IsItemHovered() then
                imgui.SetTooltip('Show only the marked weapon types. "All" (default) shows everything;\nmark one or more types to narrow the list. Resets to "All" each open.\nView only -- what is eligible never changes.');
            end
        end

        -- Filter row: name search + hide gear parked in unavailable containers
        -- + hide the Teleports-menu utility items (ON by default -- Henrik: they
        -- bloat the Ear/Ring lists without adding set value).
        ui.addSearch = ui.addSearch or { '' };
        ui.addAvail  = ui.addAvail  or { false };
        ui.addHideTravel = ui.addHideTravel or { true };
        imgui.TextColored(COL.DIM, 'Search:'); imgui.SameLine(0, 4);
        imgui.PushItemWidth(240);
        imgui.InputText('##addsearch', ui.addSearch, 48);
        imgui.PopItemWidth();
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Matches item names AND stats -- try HMP, Refresh, FastCast\n(aliases work: matk finds MAB gear). Comma = AND:\n"hmp, refresh" shows only pieces carrying BOTH.');
        end
        imgui.SameLine(0, 14);
        imgui.Checkbox('Available only', ui.addAvail);
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Hide gear parked in a container you cannot equip from\n(the red names -- Safe, Storage, Locker, Satchel...).\nA piece its partner slot already uses (Ring1/Ring2, Ear1/Ear2,\nMain/Sub) is offered only when the second copy is in your bags too.');
        end
        imgui.SameLine(0, 14);
        imgui.Checkbox('Hide teleport/exp items', ui.addHideTravel);
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Hide the Teleports-menu utility items (Warp / Provenance Ring, Shadow\nLord Shirt, teleport earrings/rings, exp rings) -- no combat stats, they\nonly bloat the Ear/Ring lists. Untick to add one to a set deliberately.');
        end

        -- Apply the popup filters up front so the name column sizes to what shows.
        local q = string.lower(ui.addSearch[1] or '');
        local qTerms = parseSearch(q);
        local travelSet = (ui.addHideTravel[1] == true and useit ~= nil
            and type(useit.menuNames) == 'function') and useit.menuNames() or nil;
        local travelHidden = 0;   -- so the empty-list message can blame the filter
        local typeHidden = 0;     -- ditto, for the weapon-type filter
        local shown = {};
        for _, rec in ipairs(cands) do
            if not inList[(rec.Name or '?') .. '\1' .. (rec.AugKey or '')] and not (rec.Id and blocked[rec.Id])
               and itemSearchMatch(rec, qTerms, useLevel)
               and (ui.addAvail[1] ~= true or not owned.isStored(rec)) then
                if travelSet ~= nil and rec.Name ~= nil and travelSet[string.lower(rec.Name)] then
                    travelHidden = travelHidden + 1;
                elseif not wf.visible(rec, ui.addTypeFilter, gearKey) then
                    typeHidden = typeHidden + 1;
                else
                    shown[#shown + 1] = rec;
                end
            end
        end
        local nW = fmt.nameWidthOf(shown);
        imgui.BeginChild('##ffxilac_addlist', { 620, 460 }, false);
        local any = false;
        -- Virtual entries ("slot functions", ADR 0004): resolved by the engine at equip
        -- time from your owned gear. Offered per slot, pinned above the item list.
        local vlist = {};
        if ui.setSelected == 'Main' then
            vlist[#vlist + 1] = { name = 'dlac:AutoIridescence', tip = 'Equips your best USABLE Iridescence staff for the cast (level-checked):\nHQ elemental +2 / NQ +1 (own element) vs a universal weapon\n(Foreshadow +1/Chatoyant = +2 all elements, Iridal = +1); ties go to the\nuniversal, which also covers elementless actions. When nothing usable\nexists (e.g. under-leveled), the OTHER items in this slot\'s list are\nthe fallback -- best-by-level as usual.\n(Sets written as dlac:AutoStaff keep working.)' };
        elseif ui.setSelected == 'Waist' then
            vlist[#vlist + 1] = { name = 'dlac:ElementalObi', tip = 'Equips the matching elemental obi when the net day/weather bonus for\nthe spell\'s element is positive (level-checked). Other items in this\nslot\'s list are the fallback.\n(Sets written as dlac:AutoObi keep working.)' };
        elseif ui.setSelected == 'Sub' then
            -- level = 75: the grip is one fixed Lv75 item, so the marker IS a
            -- Lv75 rung -- the editor row shows it (AutoStaff/Obi stay level 0:
            -- their rung varies with owned gear, virtualMinLevel derives it).
            vlist[#vlist + 1] = { name = 'dlac:AutoOneiros', level = 75, tip = 'Equips Oneiros Grip while its latent Refresh +1 is LIVE: current MP at\nor below 50%% of your BASE pool -- the race/job/sub formula plus Max MP\nmerits, gear excluded (set your merit count on the Gear Helpers tab;\nthe threshold re-aims itself on job change and level sync). Needs a\ntwo-handed main; other items in this slot\'s list are the fallback.' };
        end
        -- NOTE: dlac:AutoCraft is deliberately NOT offered here. Craft gear is a SET
        -- automation -- the engine overlays the whole craft set (dispatch.craftOverlay)
        -- when a craft is active -- not a per-slot pick. It is still configured under
        -- the Automations tab, and the engine's per-slot resolveVirtual('dlac:AutoCraft')
        -- (used by the overlay) and any set that still carries the marker keep working.
        if vlist ~= nil then
            for vi, vd in ipairs(vlist) do
                if not inList[vd.name]
                   and (q == '' or string.find(string.lower(vd.name), q, 1, true) ~= nil) then
                    any = true;
                    imgui.TextColored(COL.SCORE, '*');
                    imgui.SameLine(0, 6);
                    if imgui.Selectable(vd.name .. '   (auto -- resolved at equip time)##vadd' .. vi, false) then
                        -- No CloseCurrentPopup (Henrik): the popup stays open so several
                        -- pieces can be added in a row; the added entry drops out of the
                        -- pick list next frame (inList), which is the click feedback.
                        list[#list + 1] = { rec = { Name = vd.name, Level = vd.level or 0, Virtual = true },
                                            mode = ui._addGate };   -- nil unless a section's gated add
                        M.working[ui.setSelected] = list;
                        _setDirty = true;
                    end
                    if imgui.IsItemHovered() then imgui.SetTooltip(vd.tip); end
                end
            end
            imgui.Separator();
        end
        -- With the wider pool on, a slot can offer well over a thousand catalog
        -- rows (Body alone is ~1485) and this list is not virtualised. Cap the
        -- DRAW and say what was dropped -- never truncate quietly (the lockstyle
        -- picker's BROWSE_CAP rule).
        local drawn, capped = #shown, false;
        if wantAll and drawn > 300 then drawn, capped = 300, true; end
        for i = 1, drawn do
            local rec = shown[i];
            any = true;
            if renderAddRow(rec, i, useLevel, nW) then
                -- No CloseCurrentPopup (Henrik): stay open for multi-add; the row
                -- vanishes from the list next frame (now inList) as feedback.
                list[#list + 1] = { rec = rec, mode = ui._addGate };   -- gate nil unless a section's gated add
                M.working[ui.setSelected] = list;
                _setDirty = true;   -- added an item to the slot -> unsaved changes
                -- Putting a piece you do not own into a set IS wishing for it
                -- (ADR 0026) -- the strongest possible signal, so you never have
                -- to say it twice. The link records which set wanted it; both are
                -- yours to edit or delete in the Wishlist window afterwards.
                if rec.Virtual ~= true and rec.Id ~= nil and not owned.haveInBags(rec) then
                    pcall(function()
                        local wl = require('dlac\\feature\\wishlist');
                        wl.add(rec.Id, rec.Name);
                        local _, jb = jobFile();
                        if jb ~= nil then wl.addLink(rec.Id, jb, M.workingSetName); end
                    end);
                end
            end
        end
        -- The added piece was the last row: the cursor goes to the new last
        -- (drawn still counts the row that leaves next frame).
        if ui._padAddRow ~= nil and ui._padAddRow >= drawn then
            ui._padAddRow = (drawn > 1) and (drawn - 1) or nil;
        end
        if capped then
            imgui.TextColored(COL.DIM, string.format(
                '... and %d more not drawn -- search to narrow the list.', #shown - drawn));
        end
        if not any then
            imgui.TextColored(COL.DIM, (q ~= '' or ui.addAvail[1] == true or travelHidden > 0 or typeHidden > 0)
                and 'Nothing matches the search / filter.'
                or 'No addable items (check Main for Sub, or you own only one).');
        end
        imgui.EndChild();
    end
    imgui.EndPopup();
end

-- Right-side panel: Dynamic toggle + Auto-build + the stat-weights editor.
local function renderSetsWeightPanel(job, level)
    -- Per-set weight memory: keep the optimizer's ACTIVE weights bound to the
    -- selected set (this window can be open while another tab is up, so it binds
    -- too, not just the Sets tab). A swap stales the editor's number buffers and
    -- the weighted candidate order.
    if has.optim and optim.bindSetWeights ~= nil then
        local okb, changed = pcall(optim.bindSetWeights, job, M.workingSetName);
        if okb and changed then ui._wbuf = {}; invalidateCandidates(); end
    end
    -- Weights are per set only (the shared/no-set table is gone, Henrik 07-17):
    -- with nothing selected there is nothing to tune or build into.
    if M.workingSetName == nil then
        fmt.textWrapped(COL.DIM, 'No set selected -- every set carries its own weights, priority list and build-slot marks. Pick or create a set on the Sets tab.');
        return;
    end
    imgui.Checkbox('Dynamic', ui.setsDynamic);
    if imgui.IsItemHovered() then
        imgui.SetTooltip("When off, builds only ONE item per slot for the set (won't scale with level).");
    end
    M._keepAutoAccControl('weights');
    -- Build-slot grid (replaces the Skip-weapons checkbox): per-set marks for
    -- which slots Auto-build fills; weapons just default unmarked.
    pcall(wui.slotGrid);
    if imgui.Button('Auto-build##setauto', { -1, require('dlac\\ui\\uiscale').px(24) }) then
        local nSlots, nRows, reason = autoBuild(job, level);
        -- ALWAYS say what happened: a silent empty result reads as a dead button.
        if reason then
            setStatus(reason, true);
        elseif (nSlots or 0) > 0 then
            setStatus(string.format('Auto-built %d slot(s), %d row(s) -- Commit to save.', nSlots, nRows), false);
        elseif not weightsActive() then
            if has.optim and type(optim.weightsMode) == 'function'
               and select(2, pcall(optim.weightsMode)) == 'priority' then
                setStatus('Auto-build chose nothing: the priority list is empty. Add stats on the Priority tab below, then build again.', true);
            else
                setStatus('Auto-build chose nothing: no stat weights are set (zeroed weights don\'t count). Weight some stats below, then build again.', true);
            end
        else
            setStatus('Auto-build chose nothing: no owned, equippable item scored above 0 with the current weights.', true);
        end
    end
    imgui.Separator();
    wui.editor();
end

-- Per-entry rules popup (the '~' button on a slot-list row): min/max level bounds
-- and a mode gate. Edits write straight into the working entry (Commit serializes
-- them as the { gear = ..., minLevel/maxLevel/mode } wrapper form).
local function renderEntryEditPopup()
    if not imgui.BeginPopup('##dlac_entryedit') then return; end
    local it = ui._editIt;
    if it == nil or it.rec == nil then imgui.EndPopup(); return; end
    imgui.TextColored(COL.HEADER, fmt.esc(it.rec.Name or '?'));
    imgui.Separator();
    imgui.TextColored(COL.DIM, 'Use only between these main-job levels (0 = no bound):');
    imgui.PushItemWidth(90);
    if imgui.InputInt('min##eemin', ui._editMin) then
        local v = math.max(0, math.floor(ui._editMin[1] or 0)); ui._editMin[1] = v;
        it.minLevel = (v > 0) and v or nil; _setDirty = true;
    end
    imgui.SameLine(0, 10);
    if imgui.InputInt('max##eemax', ui._editMax) then
        local v = math.max(0, math.floor(ui._editMax[1] or 0)); ui._editMax[1] = v;
        it.maxLevel = (v > 0) and v or nil; _setDirty = true;
    end
    imgui.PopItemWidth();
    imgui.Separator();
    -- Compact labels + hover tooltips (Henrik 07-14: "no need for so much blatant text")
    imgui.TextColored(COL.DIM, 'Mode Gates:');
    if imgui.IsItemHovered() then
        imgui.SetTooltip('When enabled, this piece is equipped only while ANY of these\nmodes is active -- and then it beats the unconditional entries\nin this list. Define modes under Triggers > Modes.');
    end

    -- Current gates as a removable list (string or table on the entry).
    local modes = {};
    if type(it.mode) == 'table' then
        for _, m in ipairs(it.mode) do modes[#modes + 1] = tostring(m); end
    elseif it.mode ~= nil then
        modes[1] = tostring(it.mode);
    end
    local changed, removeAt = false, nil;
    for mi, m in ipairs(modes) do
        imgui.TextColored(entryModeOk(m) and COL.JOBS or COL.USABLE, '@' .. fmt.esc(m));
        if imgui.IsItemHovered() then imgui.SetTooltip('Green = active right now.'); end
        imgui.SameLine(0, 8);
        if imgui.SmallButton('x##eemrm_' .. mi) then removeAt = mi; end
    end
    if removeAt ~= nil then table.remove(modes, removeAt); changed = true; end
    if #modes == 0 then imgui.TextColored(COL.DIM, '(always -- no mode gate)'); end

    imgui.PushItemWidth(220);
    if imgui.BeginCombo('##eemodeadd', '+ add mode gate') then
        local opts = {};
        if trigui ~= nil and type(trigui.modeConditions) == 'function' then
            local ok, r = pcall(trigui.modeConditions);
            if ok and type(r) == 'table' then opts = r; end
        end
        local shown = 0;
        for _, c in ipairs(opts) do
            local dup = false;
            for _, m in ipairs(modes) do
                if string.lower(m) == string.lower(c) then dup = true; break; end
            end
            if not dup then
                shown = shown + 1;
                if imgui.Selectable(c, false) then
                    modes[#modes + 1] = c; changed = true;
                    ui._openModeSec = string.lower(c);   -- the row moves into this section: show it open
                end
            end
        end
        if shown == 0 then imgui.TextColored(COL.DIM, (#opts == 0) and '(no modes yet -- define them on the Triggers tab)' or '(all defined modes already added)'); end
        imgui.EndCombo();
    end
    imgui.PopItemWidth();

    if changed then
        if #modes == 0 then it.mode = nil;
        elseif #modes == 1 then it.mode = modes[1];      -- single gate stays a plain string
        else it.mode = modes; end
        _setDirty = true;
    end

    -- Stance Gates (AscensionXI, 2026-11-03): worn only while one of these
    -- stances is on you -- the mode gate's shape, switched by the game's own
    -- buff. Offered where the server pack names the job's stances
    -- (stancestats.gates); a piece that already carries one keeps the section,
    -- so it can be cleared anywhere. Not on virtual rows.
    local stOpts = (it.rec.Virtual ~= true) and M._stanceGateOptions(ui._editJob) or {};
    if #stOpts > 0 or it.stance ~= nil then
        imgui.Separator();
        imgui.TextColored(COL.DIM, 'Stance Gates:');
        if imgui.IsItemHovered() then
            imgui.SetTooltip('When enabled, this piece is equipped only while ANY of these\nstances is on you -- and then it beats the pieces without one\nin this list. A mode gate still wins over a stance gate.');
        end
        local sts = {};
        if type(it.stance) == 'table' then
            for _, s in ipairs(it.stance) do sts[#sts + 1] = tostring(s); end
        elseif it.stance ~= nil then
            sts[1] = tostring(it.stance);
        end
        local stChanged, stRemove = false, nil;
        for si, s in ipairs(sts) do
            imgui.TextColored(M._entryStanceOk(s) and COL.JOBS or COL.USABLE, fmt.esc(s));
            if imgui.IsItemHovered() then imgui.SetTooltip('Green = on you right now.'); end
            imgui.SameLine(0, 8);
            if imgui.SmallButton('x##eestrm_' .. si) then stRemove = si; end
        end
        if stRemove ~= nil then table.remove(sts, stRemove); stChanged = true; end
        if #sts == 0 then imgui.TextColored(COL.DIM, '(any stance -- no stance gate)'); end
        if #stOpts > 0 then
            imgui.PushItemWidth(220);
            if imgui.BeginCombo('##eestanceadd', '+ add stance gate') then
                local shown = 0;
                for _, c in ipairs(stOpts) do
                    local dup = false;
                    for _, s in ipairs(sts) do
                        if string.lower(s) == string.lower(c) then dup = true; break; end
                    end
                    if not dup then
                        shown = shown + 1;
                        if imgui.Selectable(c, false) then sts[#sts + 1] = c; stChanged = true; end
                    end
                end
                if shown == 0 then imgui.TextColored(COL.DIM, '(all of this job\'s stances already added)'); end
                imgui.EndCombo();
            end
            imgui.PopItemWidth();
        end
        if stChanged then
            if #sts == 0 then it.stance = nil;
            elseif #sts == 1 then it.stance = sts[1];    -- single gate stays a plain string
            else it.stance = sts; end
            _setDirty = true;
        end
    end

    -- Auto Type (Type automations): hand the piece to an equip automation that
    -- decides at equip time whether to wear it or the slot's next-best pick.
    -- AutoAcc is offered where a server pack provides the 'autoacc' service
    -- (AscensionXI's combat telemetry, dispatch v170); elsewhere a piece that
    -- already carries a type still displays it and can be cleared
    -- (M._gearRuleOptions). Not offered on virtual rows (they are already
    -- automations).
    if it.rec == nil or it.rec.Virtual ~= true then
        imgui.Separator();
        imgui.TextColored(COL.DIM, 'Gear Rule');
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Give this piece a gear rule: it is then worn only while the rule\nholds, otherwise the slot\'s next-best piece takes the slot.\nDual Wield: a candidate only while the Dual Wield job trait is up\n(e.g. Suppanomimi -- without the trait it does nothing for you).');
        end
        local curType = (it.autoType ~= nil) and tostring(it.autoType)
                     or (it.dw == true) and 'Dual Wield' or 'None';
        imgui.PushItemWidth(120);
        if imgui.BeginCombo('##eeautotype', curType) then
            for _, opt in ipairs(M._gearRuleOptions(it)) do
                if imgui.Selectable(opt.label, curType == opt.label) and curType ~= opt.label then
                    M._applyGearRule(it, opt.label);
                    _setDirty = true;
                end
                if opt.tip ~= nil and imgui.IsItemHovered() then imgui.SetTooltip(opt.tip); end
            end
            imgui.EndCombo();
        end
        imgui.PopItemWidth();
        if it.autoType ~= nil then
            imgui.SameLine(0, 10);
            imgui.PushItemWidth(90);
            if ui._editPrio == nil then ui._editPrio = { it.removePrio or 1 }; end
            if imgui.InputInt('Removal Priority##eeprio', ui._editPrio) then
                local v = math.floor(ui._editPrio[1] or 1); ui._editPrio[1] = v;
                it.removePrio = v; _setDirty = true;
            end
            imgui.PopItemWidth();
            if imgui.IsItemHovered() then
                imgui.SetTooltip('When several typed pieces compete for release,\nHIGHER priority is released first.');
            end
        end
    end
    imgui.EndPopup();
end

-- The Stance Gates combo's choices for a job: the stances its server pack
-- names (AscensionXI's Composure, Duelist's Focus ... -- stancestats.gates),
-- or {} -- CatsEyeXI, and every job without stances.
function M._stanceGateOptions(job)
    local list = nil;
    pcall(function() list = require('dlac\\gear\\stancestats').gates(job); end);
    return (type(list) == 'table') and list or {};
end

-- The Gear Rule combo's choices, in order. AutoAcc exists where a server pack
-- provides the 'autoacc' service; a piece already typed AutoAcc keeps the
-- choice offered, so it shows and can be cleared on any server.
function M._gearRuleOptions(it)
    local opts = {
        { label = 'None' },
        { label = 'Dual Wield',
          tip = 'This piece is a candidate only while the Dual Wield trait\nis available (main/sub job, or a BLU trait set). Read from\nthe server\'s own trait list, so it follows this server\'s rules.' },
    };
    local svc = nil;
    pcall(function() svc = require('dlac\\gear\\serverpack').service('autoacc'); end);
    if svc ~= nil or (type(it) == 'table' and it.autoType == 'AutoAcc') then
        local native = false;
        pcall(function() native = require('dlac\\feature\\equipengine').nativeOn() == true; end);
        opts[#opts + 1] = { label = 'AutoAcc',
            tip = 'Worn only while the hit cap needs it. The server tells dlac your accuracy\n'
               .. 'against the mob you fight; when the rest of the set still reaches the cap\n'
               .. 'without this piece, dlac wears the slot\'s next-best piece instead.\n'
               .. 'Armour only (Head to Back), the standing set only. /dl autoacc shows\n'
               .. 'what it sees.'
               .. (native and '' or '\n\ndlac\'s engine is disarmed this session, so AutoAcc decides nothing.') };
    end
    return opts;
end

-- One Gear Rule choice onto a working entry (the wrapper fields Commit bakes).
function M._applyGearRule(it, label)
    if label == 'None' then
        it.autoType, it.removePrio, it.acc, it.dw = nil, nil, nil, nil;
    elseif label == 'Dual Wield' then
        it.dw = true;
        it.autoType, it.removePrio, it.acc = nil, nil, nil;
    elseif label == 'AutoAcc' then
        it.autoType, it.removePrio, it.dw = 'AutoAcc', it.removePrio or 1, nil;
    end
end

-- Show the conditional alternative without inserting an editable duplicate
-- or counting it in the fallback's stats. Judge the working rows so that a
-- local tag or a level edit changes the explanation before Commit.
function M._sharedChoice(list, slot, level)
    local plan = profsets.sharedAutoAcc();
    local name = M.workingSetName;
    if not plan or not plan.enabled[name] or #list == 0 then return; end
    local u = try('dlac\\utils');
    if not u or not u.sharedAccPool then return; end
    local ctx = previewCctx(level);
    local _, ladder = u.workingPick(list, slot, nil, ctx);
    if not ladder or ladder.virt then return; end
    local shared = u.sharedAccPool(profsets.getDynamicSets(), plan, name, slot, ladder, ctx);
    local candidate = ladder.accs[1] or (shared and shared[1]);
    if not candidate or u.autoAccYields(ladder.items[1], candidate) then return; end
    local from = ladder.accs[1] and 'this set' or plan.source;
    return string.format('AutoAcc can use %s from %s (priority %d)', candidate.name, from, candidate.prio);
end

-- Left builder: 16 slot tiles + the expanded ordered list for the selected slot.
local function renderSetBuilder(job, level)
    if M.workingSetName == nil then
        fmt.textWrapped(COL.DIM, 'Pick a set above, or type a name and click New, then Auto-build or + Add items.');
        return;
    end

    -- Reserved-slot preview, once per frame: which of this set's OWN best-by-level
    -- picks the engine will drop because another pick takes that slot away. Not a
    -- warning the builder invents -- it is dispatch.reservedDrops, the same pass
    -- that runs at equip time, so what the grid marks is exactly what happens.
    -- Every preview below reads the WORN pick (wornByLevel), never the merely
    -- authored one: the grid and the slot list must not tell different stories
    -- about the same slot, and a reservation is judged on the piece that will
    -- actually be there -- a Body rotting in the Mog Safe reserves nothing.
    -- The Range/Ammo pair verdict rides the same call (v159) and gets its OWN
    -- sentence: "RESERVED by" is the wrong thing to print over a bolt beside a
    -- bow -- neither piece reserves anything, they simply cannot be fired
    -- together, and the server answers by stripping one of the two.
    local resvDrops, pairDrop = rsv.dropsIn(function(label)
        local pick = wornByLevel(M.working[label], level, label);
        return pick and pick.rec and pick.rec.Name or nil;
    end);
    resvDrops = resvDrops or {};
    local pairNote = nil;
    if pairDrop ~= nil then
        if pairDrop.why == 'mismatch' then
            pairNote = string.format('%s cannot be fired by %s -- this piece will NOT be equipped.',
                tostring(pairDrop.loser), tostring(pairDrop.keep));
        else
            pairNote = string.format('%s cannot sit beside %s -- %s is the higher Level, so this piece will NOT be equipped.',
                tostring(pairDrop.loser), tostring(pairDrop.keep), tostring(pairDrop.keep));
        end
    end

    renderSlotGrid('set', 182, ui.setSelected,
        function(sl)
            local pick = wornByLevel(M.working[sl.label], level, sl.label);
            return pick and pick.rec and pick.rec.Id or nil;
        end,
        function(sl)
            local list = M.working[sl.label];
            local pick = wornByLevel(list, level, sl.label);
            local nm = (pick and pick.rec and pick.rec.Name) or '(empty)';
            return string.format('%s (%d)', fmt.truncate(nm, 12), (list and #list) or 0);
        end,
        function(labelKey)
            ui.setSelected = labelKey;
            -- Controller: picking a slot is nearly always followed by + Add,
            -- so the cursor goes there (Henrik, 2026-11-17).
            if M._pad().active() then ui._padAddFocus = true; end
        end,
        function(sl)
            local pick = wornByLevel(M.working[sl.label], level, sl.label);
            return pick and pick.rec or nil;
        end,
        nil,
        {
            -- Dim red box: this slot is spoken for. nil while the slot is being
            -- edited so the gold selection box still wins -- selection is the
            -- affordance you are steering with, the warning keeps on hovering.
            boxColorOf = function(sl)
                if ui.setSelected == sl.label then return nil; end
                if resvDrops[sl.label] == nil
                   and not (pairDrop ~= nil and pairDrop.slot == sl.label) then return nil; end
                return { 0.38, 0.14, 0.14, 1.0 };
            end,
            noteOf = function(sl)
                if pairDrop ~= nil and pairDrop.slot == sl.label then return pairNote; end
                local by = resvDrops[sl.label];
                if by == nil then return nil; end
                return string.format('%s is RESERVED by %s -- this piece will NOT be equipped.',
                    sl.label, tostring(by));
            end,
        });

    -- One line, only when it applies: a red tile alone is a symptom, and the
    -- whole point of this is that the dropped slot USED to be silent. The
    -- explanation stays in the hover (panel-text standard) -- this just says
    -- which slots, so the set reads correctly without hunting for the red box.
    do
        local names = {};
        for _, sl in ipairs(EQUIP_SLOTS) do
            if resvDrops[sl.label] ~= nil then names[#names + 1] = sl.label; end
        end
        if #names > 0 then
            imgui.TextColored(COL.ERR, string.format('%s reserved by another piece -- hover for which.',
                table.concat(names, ', ')));
        end
        if pairDrop ~= nil then
            imgui.TextColored(COL.ERR, string.format('%s and %s cannot be worn together -- hover %s.',
                tostring(pairDrop.loser), tostring(pairDrop.keep), tostring(pairDrop.slot)));
        end
    end

    imgui.Separator();
    if ui.setSelected == nil then
        fmt.textWrapped(COL.DIM, 'Select a slot above to edit its ordered list. Yellow = current best-by-level pick.');
        return;
    end

    local list = M.working[ui.setSelected] or {};
    imgui.TextColored(COL.HEADER, string.format('%s list (%d):', ui.setSelected, #list));
    imgui.SameLine();
    if ui._padAddFocus then ui._padAddFocus = nil; M._pad().focusHere(); end   -- a slot was just picked with the controller
    if imgui.Button('+ Add##setadd', { require('dlac\\ui\\uiscale').px(60), 0 }) and M._pad().pressAllowed() then ui._openAddPopup = true; ui.addSearch = { '' }; ui.addTypeFilter = {}; ui._addGate = nil; end   -- weapon-type filter resets to "All" each open (F2a/F2b); no mode gate (that's the sections' Add more)
    imgui.SameLine(0, 8); renderSortCombo('setlist');
    if _dsp and _dsp._autoAccService and _dsp._autoAccService() then
        local choice = M._sharedChoice(list, ui.setSelected, level);
        if choice then fmt.textWrapped(COL.SCORE, fmt.esc(choice)); end
    end

    -- The highlight follows what will actually be WORN, not what was authored
    -- (Henrik's report, 2026-08-01: the Coat in his Mog Locker lit up as the
    -- chosen piece while the Royal Cloak below it -- the one being equipped --
    -- carried no marking at all). Losing the highlight is also what lets the
    -- Coat go back to reading RED: the picked-row colour is checked first
    -- below, so it was painting over the very warning that explained it.
    local pick = wornByLevel(list, level, ui.setSelected);
    local pickRec = pick and pick.rec or nil;
    local disp = sortItemsForDisplay(list);
    -- The Dual Wield rule tag's live answer, once per frame (same judge the
    -- preview cctx hands the evaluator, so tag and pick cannot disagree).
    local dwLive = previewCctx(level).isDW == true;

    local action = nil;   -- { kind, it }  (by identity, so it maps back to the data list)
    imgui.BeginChild('##ffxilac_slotlist', { -1, -1 }, false);
    if #list == 0 then
        ui._padRowFocus = nil;      -- no row left for the controller's cursor
        imgui.TextColored(COL.DIM, 'Empty -- click + Add (usable owned items) or Auto-build.');
    else
        -- One BLOCK per item (alternating bg per block, never inside one): line 1 =
        -- name + Lv + rule tags with the buttons pinned right; line 2 = the stats.
        -- No up/down reordering -- list order doesn't matter (best-by-level + rules
        -- decide the pick).
        local openEdit = false;
        local rowN = 0;   -- running render counter: row ids + bg alternation across root + sections
        -- sec = the mode section this copy renders under (nil = the root list).
        -- It only changes what x means: root x removes the ROW (root is the
        -- data list); section x removes THIS GATE (sections are views).
        local function renderRow(it, sec)
            rowN = rowN + 1;
            local di = rowN;
            local rec = it.rec;
            local ss = rec and fmt.statSummary(rec, level) or '';
            local at = fmt.augTag(rec);                -- your copy's augments (line 2, gold)
            local bg = (di % 2 == 0) and { 1, 1, 1, 0.03 } or { 1, 1, 1, 0.07 };
            imgui.PushStyleColor(ImGuiCol_ChildBg, bg);
            imgui.BeginChild('##setrow_' .. tostring(rec and rec.Id or ('n' .. di)) .. '_' .. di,
                { -1, (ss ~= '' or at ~= '') and 42 or 26 }, false);
            icons.renderIcon(rec and rec.Id or nil, 18, rec);   -- virtuals get the element wheel
            -- Picked-row highlight compares the WRAPPER (it == pick), not the record:
            -- one item may appear as several rows with different level ranges, and
            -- only the row the engine would actually use should light up.
            imgui.TextColored((pick ~= nil and it == pick) and COL.SCORE
                or (owned.isVaulted ~= nil and owned.isVaulted(rec) and COL.VAULT)
                or (owned.isStored(rec) and COL.ERR or COL.USABLE),
                fmt.esc((rec and rec.Name) or '?') .. fmt.qtyTag(rec));
            if rec ~= nil and imgui.IsItemHovered() then renderItemTooltip(rec); end
            imgui.SameLine(0, 10);
            imgui.TextColored(COL.LEVEL, string.format('Lv%2d', rec and rec.Level or 0));
            -- Level-range badge: the whole plan must be readable at a glance when one
            -- item spans several rows ([Lv 30-54] ... [Lv 75+]). Green = the rule
            -- matches your current level, dim = this row is dormant right now.
            if it.minLevel ~= nil or it.maxLevel ~= nil then
                imgui.SameLine(0, 8);
                local rng = (it.minLevel ~= nil and it.maxLevel ~= nil)
                        and (tostring(it.minLevel) .. '-' .. tostring(it.maxLevel))
                    or (it.minLevel ~= nil) and (tostring(it.minLevel) .. '+')
                    or ('-' .. tostring(it.maxLevel));
                local inRange = (it.minLevel == nil or level >= it.minLevel)
                            and (it.maxLevel == nil or level <= it.maxLevel);
                imgui.TextColored(inRange and COL.JOBS or COL.DIM, '[Lv ' .. rng .. ']');
                if imgui.IsItemHovered() then
                    imgui.SetTooltip(inRange
                        and 'Behaviour level rule -- matches your current level, so this row is in play.'
                        or  'Behaviour level rule -- outside your current level; this row is dormant until then.');
                end
            end
            if it.mode ~= nil then
                imgui.SameLine(0, 8);
                imgui.TextColored(entryModeOk(it.mode) and COL.JOBS or COL.DIM, '@' .. fmt.esc(modeTagText(it.mode)));
                if imgui.IsItemHovered() then
                    imgui.SetTooltip('Mode-gated: used while ANY of these modes is active\n(and then it beats the unconditional entries).\nGreen = active right now.');
                end
            end
            if it.stance ~= nil then
                imgui.SameLine(0, 8);
                imgui.TextColored(M._entryStanceOk(it.stance) and COL.JOBS or COL.DIM,
                    '[' .. fmt.esc(modeTagText(it.stance)) .. ']');
                if imgui.IsItemHovered() then
                    imgui.SetTooltip('Stance-gated: used while ANY of these stances is on you\n(and then it beats the entries without one).\nGreen = on you right now.');
                end
            end
            if it.autoType ~= nil then
                imgui.SameLine(0, 8);
                imgui.TextColored(COL.SCORE, string.format('[%s p%d]', fmt.esc(tostring(it.autoType)), it.removePrio or 1));
                if imgui.IsItemHovered() then
                    imgui.SetTooltip('Type automation: the engine decides at equip time whether this piece\nor the slot\'s next-best is worn. p = Removal Priority (higher first).');
                end
            end
            if it.dw == true then
                imgui.SameLine(0, 8);
                imgui.TextColored(dwLive and COL.JOBS or COL.DIM, '[DW]');
                if imgui.IsItemHovered() then
                    imgui.SetTooltip('Dual Wield gear rule: a candidate only while the Dual Wield\njob trait is available. Green = you have the trait right now.');
                end
            end
            imgui.SameLine(imgui.GetWindowWidth() - 86);   -- buttons at the right edge
            if imgui.Button('B##ed_' .. di, { require('dlac\\ui\\uiscale').px(24), require('dlac\\ui\\uiscale').px(20) }) then
                ui._editIt = it;
                ui._editJob = job;   -- whose stances the Stance Gates offer
                ui._editMin = { it.minLevel or 0 };
                ui._editMax = { it.maxLevel or 0 };
                ui._editPrio = { it.removePrio or 1 };
                openEdit = true;
            end
            if imgui.IsItemHovered() then
                imgui.SetTooltip('Behaviour rules for this piece:\nlimit it to a level range, gate it on a mode or a stance, or give\nit a gear rule (e.g. Dual Wield: only while the trait is up).\nNeed the same item in two ranges? Duplicate the row (D)\nand give each row its own range.');
            end
            imgui.SameLine(0, 4);
            if imgui.Button('D##dup_' .. di, { require('dlac\\ui\\uiscale').px(24), require('dlac\\ui\\uiscale').px(20) }) then action = { kind = 'dup', it = it }; end
            if imgui.IsItemHovered() then
                imgui.SetTooltip('Duplicate this row: same item, its own Behaviour rules.\nUse it to run one item in several level ranges, e.g.\nRajas Ring min30 max54 on one row, min75 on the other.');
            end
            imgui.SameLine(0, 4);
            -- Controller: a removed row's x hands the cursor to the x that
            -- takes its place, so several pieces go with repeated presses
            -- (Henrik, 2026-11-17 -- it used to jump up to Commit). padnav's
            -- focusHere / pressAllowed pair: see its header for the gate.
            if ui._padRowFocus == di then
                ui._padRowFocus = nil;
                M._pad().focusHere();
            end
            if imgui.Button('x##rm_' .. di, { require('dlac\\ui\\uiscale').px(24), require('dlac\\ui\\uiscale').px(20) })
               and M._pad().pressAllowed() then
                -- Section x = leave THIS mode only (Henrik: a Harpoon gated
                -- Base + Polearm lost the whole row to one Polearm x).
                if sec ~= nil then action = { kind = 'ungate', it = it, gateKey = sec.key };
                else action = { kind = 'remove', it = it, pos = di }; end
            end
            if imgui.IsItemHovered() then
                imgui.SetTooltip((sec ~= nil)
                    and ('Remove from this mode only: the row loses its @' .. fmt.esc(sec.name) .. ' gate.\nOther mode gates keep it in their sections; with no gate left\nit becomes unconditional and moves to the main list.')
                    or 'Remove from this list.');
            end
            if ss ~= '' or at ~= '' then               -- line 2: stats + your augments
                imgui.SetCursorPosX(26);
                if ss ~= '' then
                    imgui.TextColored(COL.STATS, fmt.esc(ss));
                    if at ~= '' then imgui.SameLine(0, 10); end
                end
                if at ~= '' then imgui.TextColored(COL.SCORE, fmt.esc(at)); end
            end
            imgui.EndChild();
            imgui.PopStyleColor(1);
        end
        -- Mode sections (Henrik, 2026-07-18): a mode's gated rows collapse
        -- under one header -- mode name + the level ladder inside -- so a
        -- slot bloated with per-mode ladders (Caster rungs + Club rungs on WHM)
        -- stays readable. Gated rows live only there; ungated rows stay in the
        -- root list. The FIRST gated row opens the section (10-12: it used to
        -- take two, so the Add more that grows a mode was missing exactly
        -- when the mode was new). Default collapsed; the id
        -- is set+slot+mode so a toggled-open header survives re-sorts but never
        -- leaks its state across sets or slots.
        local rootRows, modeSecs = fmt.modeSections(disp);
        for _, it in ipairs(rootRows) do renderRow(it); end
        for _, sec in ipairs(modeSecs) do
            local act = entryModeOk(sec.name);
            local label = string.format('@%s  (%d)  Lv %s###msec_%s_%s_%s',
                sec.name, #sec.items, table.concat(sec.levels, ', '),
                tostring(M.workingSetName), tostring(ui.setSelected), sec.key);
            if act then imgui.PushStyleColor(ImGuiCol_Text, COL.JOBS); end
            -- A section you just put rows into opens once (a gate added under
            -- Behaviour, or its own Add more): what you touched stays in view
            -- instead of vanishing into a collapsed header.
            if ui._openModeSec == sec.key then imgui.SetNextItemOpen(true); ui._openModeSec = nil; end
            -- The overlap flag is LOAD-BEARING for the Add more button: without
            -- it the header owns the whole row's hit box and the button only
            -- toggles the section (field report, 07-18). ImGui 1.89.7 renamed
            -- it AllowItemOverlap -> AllowOverlap (same bit), and AscensionXI's
            -- 1.92 libs\imgui.lua defines only the new name -- reading just the
            -- old one gave 0 there and the button went dead again (field
            -- report, 10-12). Either name, whichever the lib file defines.
            local open = imgui.CollapsingHeader(label,
                ImGuiTreeNodeFlags_AllowOverlap or ImGuiTreeNodeFlags_AllowItemOverlap or 0);
            if act then imgui.PopStyleColor(1); end
            if imgui.IsItemHovered() then
                imgui.SetTooltip('All rows in this list gated on this mode; the numbers are\ntheir item levels, so you can see the ladder at a glance.\nGreen = the mode is active right now (these rows beat the\nunconditional ones). A row gated on several modes appears\nunder each of its sections.');
            end
            -- "Add more" (Henrik 2026-07-18): the picker opens GATED -- every
            -- piece added lands straight in this mode, no Behaviour round-trip
            -- per item. Wins the hover because it is submitted after a header
            -- that passes AllowItemOverlap; themed font: ~9.5px/char + padding.
            imgui.SameLine(imgui.GetWindowWidth() - 104);
            if imgui.SmallButton('Add more##msadd_' .. sec.key) then
                ui._openAddPopup = true; ui.addSearch = { '' };
                ui.addTypeFilter = {};                  -- same All reset as + Add
                ui._addGate = sec.name;
                ui._openModeSec = sec.key;
            end
            if imgui.IsItemHovered() then
                imgui.SetTooltip('Add gear straight into this mode: every piece added in the picker\ngets the @' .. fmt.esc(sec.name) .. ' gate automatically.');
            end
            if open then
                imgui.Indent(10);
                for _, it in ipairs(sec.items) do renderRow(it, sec); end
                imgui.Unindent(10);
            end
        end
        -- The popup must open in THIS window's scope, not inside a row child --
        -- OpenPopup/BeginPopup resolve ids per window, so the button only sets a flag.
        if openEdit then imgui.OpenPopup('##dlac_entryedit'); end
        renderEntryEditPopup();
        -- The removed row was the last one: the cursor goes to the new last.
        if ui._padRowFocus ~= nil and ui._padRowFocus > rowN then
            ui._padRowFocus = (rowN >= 1) and rowN or nil;
        end
    end
    imgui.EndChild();

    if action ~= nil then
        local di = nil;
        for k, v in ipairs(list) do if v == action.it then di = k; break; end end
        if di ~= nil then
            if action.kind == 'remove' then
                table.remove(list, di);
                -- Only with the controller in hand; a mouse keeps its place.
                if M._pad().active() then ui._padRowFocus = action.pos; end
            elseif action.kind == 'ungate' then
                -- The row stays; it just leaves the clicked section. No gate
                -- left -> unconditional, so it reappears in the root list --
                -- visible, never silently gone.
                action.it.mode = fmt.stripGate(action.it.mode, action.gateKey);
            elseif action.kind == 'dup' then
                -- Fresh rules on the clone: the point of a second row is a DIFFERENT
                -- range/mode, so start blank and let Behaviour set it. Same rec
                -- reference is fine -- rows never mutate their record.
                table.insert(list, di + 1, { rec = action.it.rec });
            end
            if #list == 0 then M.working[ui.setSelected] = nil; else M.working[ui.setSelected] = list; end
            _setDirty = true;   -- list changed -> unsaved changes
        end
    end
end

function M._plannerSaved(plan, result)
    -- The preview reads the bags immediately. The engine resolves
    -- names through gear.lua, which can still be one pickup behind.
    buildOwned();
    for _, row in ipairs(plan.rows) do
        if row.owned and (not row.weapon or result.weapons) and not _ownedById[row.id] then
            sf.flushInventorySync();
            break;
        end
    end
    profsets.invalidate();
    pcall(function() require('dlac\\ui\\wishlistui').refresh(); end);
    local _, shown = jobFile();
    if shown == plan.job and M.workingSetName == plan.name and not _setDirty then
        loadSet(plan.name);
        ui._wbuf = {};
        invalidateCandidates();
    end
    local _, live = liveJobFile();
    if live == plan.job then
        local ok, reason = require('dlac\\dispatch').reloadSets();
        if not ok then
            setStatus('Set saved. Could not reload: ' .. tostring(reason), true);
            print('[dlac] Set saved. Could not reload: ' .. tostring(reason));
            return;
        end
    end
    setStatus(string.format('Imported %s / %s. See chat for the receipt.', plan.job, plan.name), false);
end

local function renderSetsTab(job, level)
    if not has.setmgr then
        fmt.textWrapped(COL.ERR, 'setmanager unavailable -- commit/delete disabled (view/build still works).');
    end

    -- Per-set weight memory: one choke point covers the picker, New, Delete and
    -- job changes -- + Add scoring and the stats panel read the active weights
    -- even with the Weights window closed, so the binding can't wait for it.
    if has.optim and optim.bindSetWeights ~= nil then
        local okb, changed = pcall(optim.bindSetWeights, job, M.workingSetName);
        if okb and changed then ui._wbuf = {}; invalidateCandidates(); end
    end

    -- Controls row (compacted 2026-07-20, Henrik: "much more compact, less
    -- bloaty"): set picker + ONE Manage... menu (New / Rename / Delete /
    -- Copy from / Delete static) + the Stats toggle. Commit, Weights and
    -- Auto-Build All moved below the build-level checkbox; the free-text
    -- new-set box, the Profile: line and the Copy from / Delete static row
    -- are gone -- their flows live in the Manage popups now (the Profiles
    -- window covers profile naming/switching).
    imgui.TextColored(COL.DIM, 'Set:'); imgui.SameLine(0, 4);
    imgui.PushItemWidth(240);
    if imgui.BeginCombo('##ffxilac_setpick', M.workingSetName or '(select)') then
        local names = profsets.dynamicSetNames();
        if #names == 0 then
            imgui.TextColored(COL.DIM, '(no sets.Dynamic -- reload the profile?)');
            local _sd = profsets.diag();
            if _sd ~= nil and _sd ~= '' then imgui.TextColored(COL.ERR, fmt.esc(_sd)); end
        end
        for _, nm in ipairs(names) do
            if imgui.Selectable(nm, M.workingSetName == nm) then
                if M.workingSetName ~= nm then loadSet(nm); end
            end
        end
        imgui.EndCombo();
    end
    imgui.PopItemWidth();
    imgui.SameLine();
    -- The Manage... menu: selectables only SET one-shot flags -- the popups
    -- must OpenPopup in the window scope, never inside the combo's own popup.
    imgui.PushItemWidth(140);
    if imgui.BeginCombo('##ffxilac_setmanage', 'Manage...') then
        if imgui.Selectable('New...##smg_new') then
            ui.newSetName[1] = '';
            ui._newSetOpen = true;
        end
        if imgui.Selectable('Rename...##smg_ren') then
            if M.workingSetName == nil or M.workingSetName == '' then
                setStatus('No set selected (pick one first).', true);
            else
                ui._renameBuf = { M.workingSetName };
                ui._renameOpen = true;
            end
        end
        if imgui.Selectable('Delete...##smg_del') then
            if M.workingSetName == nil or M.workingSetName == '' then
                setStatus('No set selected (pick one first).', true);
            else
                ui._delSetOpen = true;
            end
        end
        if imgui.Selectable('Copy from...##smg_copy') then
            -- Opens with no set selected too: the "New set(s)" destination needs no
            -- target (that IS the migrate-many case). Default to replacing the marked
            -- set when there is one, else straight to new-set mode.
            local hasCur = (M.workingSetName ~= nil and M.workingSetName ~= '');
            ui._copyMode  = hasCur and 'current' or 'new';
            ui._copyMarks = {};
            ui._copyFromOpen = true;
        end
        if require('dlac\\gear\\serverpack').cap('gearPlanner')
            and imgui.Selectable('Import from Gear Planner...##smg_planner') then
            require('dlac\\ui\\plannerimport').open();
        end
        if imgui.Selectable('Copy to...##smg_copyto') then
            if M.workingSetName == nil or M.workingSetName == '' then
                setStatus('No set selected (pick one first).', true);
            elseif not has.setmgr then
                setStatus('setmanager unavailable.', true);
            else
                local nm = M.workingSetName;
                pcall(function() require('dlac\\ui\\setcopyto').open(job, nm); end);
            end
        end
        if #profsets.staticSetNames() > 0 then
            if imgui.Selectable('Delete static...##smg_dstat') then
                ui._delStatic = nil;
                ui._delStaticOpen = true;
            end
        end
        imgui.EndCombo();
    end
    imgui.PopItemWidth();
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Everything that manages the selected set: New, Rename (propagates\neverywhere), Delete, Copy from another set or a legacy one -- old\nFFXI-LAC (Dynamic and static alike) and Ashitacast/LegacyAC XML\n-- Copy to other jobs, and Delete static when legacy static sets are present.');
    end

    imgui.SameLine();
    if imgui.Button((ui.showStats and 'Stats v' or 'Stats >') .. '##setstats', { require('dlac\\ui\\uiscale').px(72), require('dlac\\ui\\uiscale').px(22) }) then ui.showStats = not ui.showStats; end

    -- Build-level override (general set management): lifts the item level cap for BOTH
    -- Auto-build and the manual + Add picker, so you can assemble over-level sets.
    if has.optim then
        local axi = require('dlac\\gear\\serverpack').active() == 'ascensionxi';
        ui.buildMax[1] = (optim.buildAtMaxLevel == true);
        imgui.Checkbox(axi and 'Ignore Level Cap' or 'Build as lv.75 (ignore level cap)', ui.buildMax);
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Build sets as if you were level 75, ignoring level caps.');
        end
        if (ui.buildMax[1] == true) ~= (optim.buildAtMaxLevel == true) then
            optim.buildAtMaxLevel = (ui.buildMax[1] == true);
            ui._flagsDirty = true;              -- persist via the render hook (sf.saveUiFlags
                                                -- is defined below this function)
        end
        if axi then
            -- The Set Type (2026-10-18; it replaced the Stance Set checkbox).
            imgui.SameLine(0, 14);
            imgui.TextColored(COL.DIM, 'Set Type'); imgui.SameLine(0, 4);
            local cur = optim.setType();
            local opts = optim.setTypeOptions(job, cur);
            local curLabel, w = 'Normal', 0;
            for _, o in ipairs(opts) do
                if o.id == cur then curLabel = o.label; end
                w = math.max(w, (imgui.CalcTextSize(o.label)));
            end
            imgui.PushItemWidth(w + 44);   -- frame padding plus the arrow
            if imgui.BeginCombo('##settype', curLabel) then
                for _, o in ipairs(opts) do
                    if imgui.Selectable(o.label .. '##settype_' .. o.id, o.id == cur) and o.id ~= cur then
                        local ok, err = optim.setSetType(o.id);
                        if ok then ok, err = optim.saveWeights(); end
                        if not ok then setStatus(tostring(err)); end
                        invalidateCandidates();
                    end
                    if imgui.IsItemHovered() then imgui.SetTooltip(o.tip); end
                end
                imgui.EndCombo();
            end
            imgui.PopItemWidth();
            if imgui.IsItemHovered() then
                imgui.SetTooltip('What this set is for. Remembered for each job and set.');
            end
        end
    end

    -- Commit / Weights / Auto-Build All (moved under the level checkbox,
    -- Henrik 07-20 -- the top row keeps only selection + management).
    -- Commit lights red while the working set has unsaved changes (the header
    -- 'Setup' pattern); guarded on ImGuiCol_Button.
    local _cdirty = _setDirty and ImGuiCol_Button ~= nil;
    if _cdirty then imgui.PushStyleColor(ImGuiCol_Button, { 0.72, 0.18, 0.18, 1.0 }); end
    if imgui.Button('Commit##setcommit', { require('dlac\\ui\\uiscale').px(62), require('dlac\\ui\\uiscale').px(22) }) then commitCurrentSet(job); end
    if _cdirty then imgui.PopStyleColor(1); end
    if imgui.IsItemHovered() then imgui.SetTooltip('Saves your working set into the active profile (sets\\<JOB>.lua) -- live on the next dispatch.'); end
    imgui.SameLine();
    if imgui.Button((ui.showWeights and 'Weights v' or 'Weights >') .. '##setwtoggle', { require('dlac\\ui\\uiscale').px(84), require('dlac\\ui\\uiscale').px(22) }) then ui.showWeights = not ui.showWeights; end
    if imgui.IsItemHovered() then imgui.SetTooltip('Toggle the Stat Weights editor -- opens in its own resizable, movable window.'); end
    imgui.SameLine();
    -- TWO clicks, on purpose (Henrik 2026-08-01: "it can be highly impacting
    -- accidentally pressing it, so let's give some leeway just in case"). The
    -- first click only ARMS -- the button turns red and reads "Sure?" -- and the
    -- second one rebuilds and COMMITS every weighted set of this job. The arm
    -- expires by itself after a few seconds, so a stray click never leaves a live
    -- trigger sitting under the cursor for the next one. Not the copy-confirm
    -- POPUP: this is a whole-job action with nothing to name in a dialog, and
    -- click-twice keeps the deliberate path one gesture longer, not two windows.
    -- The width is FIXED because the two labels differ in length and an
    -- auto-width button would shuffle the rest of the controls row as it flips.
    local abArmed = (ui._buildAllArm ~= nil) and (os.clock() < ui._buildAllArm);
    if ui._buildAllArm ~= nil and not abArmed then ui._buildAllArm = nil; end   -- expired
    local abRed = abArmed and (ImGuiCol_Button ~= nil);
    if abRed then imgui.PushStyleColor(ImGuiCol_Button, { 0.72, 0.18, 0.18, 1.0 }); end
    if imgui.Button((abArmed and 'Sure?' or 'Auto-Build All') .. '##setbuildall', { require('dlac\\ui\\uiscale').px(150), require('dlac\\ui\\uiscale').px(22) }) then
        if _setDirty then
            ui._buildAllArm = nil;
            setStatus('Commit or discard the open set edits before Auto-Build All.', true);
        elseif abArmed then
            ui._buildAllArm = nil;
            autoBuildAll(job, level);
        else
            ui._buildAllArm = os.clock() + 5;
            setStatus('Auto-Build All re-solves and COMMITS every set of this job that has stat weights. Click "Sure?" to confirm.', true);
        end
    end
    if abRed then imgui.PopStyleColor(1); end
    if imgui.IsItemHovered() then
        imgui.SetTooltip(abArmed
            and 'Click again to re-solve and commit every set of this job that has stat weights.\nIt un-arms itself after a few seconds.'
            or  'Will auto-build all gear-sets with stat weights set.\nAsks once first -- the opening click only arms the button.');
    end

    -- Equip & Lock (Henrik, 07-20: Incursion T3 locks your equipment server-side
    -- on entry -- land a set, then stop the engine fighting the server lock).
    -- ONE engine command, '/dl lock set <name>'.
    --
    -- A PLAIN ACTION since ADR 0022, no longer a toggle. It used to flip to
    -- "Unlock" when the mirror showed 16 locked slots -- but the command stopped
    -- locking slots at all (it freezes a Claim instead), so that counter is
    -- permanently 0 and the toggle would have jammed on "Equip & Lock" forever.
    -- The held STATE and its release live on the Equipped tab, where what you
    -- are wearing is already shown; this tab BUILDS sets (Henrik, 2026-07-26:
    -- "Set tab is only to build sets that may or may not be equipped").
    -- Strict or Loose, on click. The two differ only in what happens to the slots
    -- the set does not name, which is the one thing the hover has to say -- the
    -- rest (what outranks a lock, how to release, what happens to a piece you
    -- don't have) is either in Claim Priority, on the Equipped tab, or in chat at
    -- the moment it matters. OpenPopup/BeginPopup/Selectable, the field-proven
    -- trio this binding uses for the Teleports cascades.
    imgui.SameLine();
    if imgui.Button('Equip & Lock##seteqlock', { 0, require('dlac\\ui\\uiscale').px(22) }) then
        if M.workingSetName == nil or M.workingSetName == '' then
            setStatus('Pick a set first.', true);
        else
            imgui.OpenPopup('##dlac_lockmode');
        end
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Locks current set so most things cannot override it (see Claim Priority under the Gear Helpers tab).\n'
            .. 'Strict: Lock all 16 slots, empty slots will be empty.\n'
            .. 'Loose: Lock only the populated slots.');
    end
    if imgui.BeginPopup('##dlac_lockmode') then
        local function lockAs(word, label)
            local nm = M.workingSetName;
            if nm == nil or nm == '' then return; end
            pcall(function()
                AshitaCore:GetChatManager():QueueCommand(1, '/dl lock ' .. word .. ' ' .. nm);
            end);
            _lockMirror.at = -1;
            if _setDirty then
                setStatus(string.format('"%s" locked (%s) -- your uncommitted edits are NOT in it.', nm, label), true);
            else
                setStatus(string.format('"%s" locked (%s).', nm, label));
            end
        end
        if imgui.Selectable('Strict##lockstrict') then lockAs('set', 'strict'); end
        if imgui.Selectable('Loose##lockloose')  then lockAs('set-loose', 'loose'); end
        imgui.EndPopup();
    end

    if M._keepAutoAccControl('allsets') then
        require('dlac\\ui\\autoaccsets').toggle(job, jbrowse and jbrowse.active(), M.workingSetName);
    end
    -- Automation is a SLOT entry now (ADR 0004, 4th revision): + Add on the Main slot
    -- offers dlac:AutoStaff, on Waist dlac:AutoObi -- no per-set flags anymore.

    -- Auto-expire after 5s: a lingering "... live now" line would otherwise read as a fresh
    -- commit the next time, hiding whether the new one actually took.
    if ui.setsStatus ~= nil and ui.setsStatus ~= '' and os.clock() - (ui.setsStatusAt or 0) > 5 then
        ui.setsStatus = '';
    end
    if ui.setsStatus ~= nil and ui.setsStatus ~= '' then
        fmt.textWrapped(ui.setsStatusErr and COL.ERR or COL.SCORE, fmt.esc(ui.setsStatus));
    end
    imgui.Separator();

    -- Split: [stats panel] | builder.  Stat weights are now their OWN resizable window
    -- (renderWeightsWindow), toggled by the "Weights" button above, so they get real space.
    local availW = imgui.GetContentRegionAvail();
    local statsUsed = ui.showStats and (require('dlac\\ui\\uiscale').px(STATS_W) + 8) or 0;

    if ui.showStats then
        -- Priority mode scores with dominance-derived weights -- huge numbers
        -- that mean nothing to a reader, so the header says the mode instead.
        local wHdr = 'Set totals';
        if has.optim and type(optim.weightsMode) == 'function'
           and select(2, pcall(optim.weightsMode)) == 'priority' then
            wHdr = 'Set totals (priority)';
        else
            wHdr = string.format('Set totals (w %g)', workingWeightedScore(level));
        end
        renderStatsPanel(wHdr, workingSetTotals(level));
        imgui.SameLine();
    end

    local builderW = availW - statsUsed;
    if builderW < require('dlac\\ui\\uiscale').px(190) then builderW = require('dlac\\ui\\uiscale').px(190); end
    imgui.BeginChild('##ffxilac_setleft', { builderW, -1 }, false);
    renderSetBuilder(job, level);
    imgui.EndChild();

    -- Open + render the add-item popup at window level (vault pattern).
    if ui._openAddPopup then imgui.OpenPopup('##ffxilac_addpick'); ui._openAddPopup = false; ui._padAddRow = nil; end
    renderAddPopup(job, level);

    -- "Copy from static" overwrite confirmation (issue #15). BeginPopup, not Modal:
    -- clicking outside cancels, which IS the "click-away aborts" requirement.
    -- ui._copyConfirmOpen is the one-shot OpenPopup flag; the data in ui._copyConfirm
    -- persists while the popup lives and only drives an import on the Replace button.
    if ui._copyConfirmOpen then imgui.OpenPopup('##dlac_copyconfirm'); ui._copyConfirmOpen = false; end
    if imgui.BeginPopup('##dlac_copyconfirm') then
        local c = ui._copyConfirm;
        if c == nil then imgui.CloseCurrentPopup(); imgui.EndPopup(); return; end
        imgui.TextColored(COL.HEADER, 'Replace set contents?');
        imgui.Separator();
        fmt.textWrapped(COL.USABLE, string.format('Replace "%s" (%d filled slot%s) with %s set "%s"?',
            tostring(c.target), c.filled, (c.filled == 1) and '' or 's',
            KIND_WORD[c.kind] or 'static', tostring(c.src)));
        fmt.textWrapped(COL.DIM, 'The whole set is replaced: slots the source does not define are cleared. Nothing is committed until you press Commit.');
        imgui.Separator();
        local red = (ImGuiCol_Button ~= nil);
        if red then imgui.PushStyleColor(ImGuiCol_Button, { 0.72, 0.18, 0.18, 1.0 }); end
        if imgui.Button('Replace##copyconfirmgo', { require('dlac\\ui\\uiscale').px(120), require('dlac\\ui\\uiscale').px(24) }) then
            local src, kind = c.src, c.kind;
            ui._copyConfirm = nil;
            imgui.CloseCurrentPopup();
            doCopyFrom(kind, src);
        end
        if red then imgui.PopStyleColor(1); end
        imgui.SameLine(0, 8);
        if imgui.Button('Cancel##copyconfirmno', { require('dlac\\ui\\uiscale').px(90), require('dlac\\ui\\uiscale').px(24) }) then
            ui._copyConfirm = nil;
            imgui.CloseCurrentPopup();
        end
        imgui.EndPopup();
    end

    -- New set (Manage... > New): name it, Enter (or Create) starts editing.
    if ui._newSetOpen then imgui.OpenPopup('##dlac_setnew'); ui._newSetOpen = false; end
    if imgui.BeginPopup('##dlac_setnew') then
        imgui.TextColored(COL.HEADER, 'New set');
        if imgui.IsWindowAppearing ~= nil and imgui.IsWindowAppearing()
           and imgui.SetKeyboardFocusHere ~= nil then imgui.SetKeyboardFocusHere(0); end
        imgui.PushItemWidth(200);
        local entered = false;
        if ImGuiInputTextFlags_EnterReturnsTrue ~= nil then
            entered = imgui.InputText('##setnewname', ui.newSetName, 32, ImGuiInputTextFlags_EnterReturnsTrue);
        else
            imgui.InputText('##setnewname', ui.newSetName, 32);
        end
        imgui.PopItemWidth();
        imgui.SameLine(0, 6);
        if imgui.Button('Create##setnewgo', { 0, require('dlac\\ui\\uiscale').px(22) }) or entered then
            local nm = tostring(ui.newSetName[1] or ''):gsub('^%s+', ''):gsub('%s+$', '');
            if nm ~= '' then
                M.workingSetName = nm; M.working = {}; ui.setSelected = nil; ui.newSetName[1] = '';
                _setDirty = false;   -- brand-new empty set -> nothing unsaved yet
                setStatus('New empty set "' .. nm .. '" -- add items, then Commit.', false);
                imgui.CloseCurrentPopup();
            end
        end
        imgui.TextColored(COL.DIM, 'Enter creates the set and starts editing it.');
        imgui.EndPopup();
    end

    -- Delete set (Manage... > Delete): the warning Henrik asked for verbatim.
    if ui._delSetOpen then imgui.OpenPopup('##dlac_setdelconfirm'); ui._delSetOpen = false; end
    if imgui.BeginPopup('##dlac_setdelconfirm') then
        fmt.textWrapped(COL.USABLE, string.format('Are you sure you want to delete this set?  ("%s")',
            tostring(M.workingSetName)));
        imgui.Separator();
        local red = (ImGuiCol_Button ~= nil);
        if red then imgui.PushStyleColor(ImGuiCol_Button, { 0.72, 0.18, 0.18, 1.0 }); end
        if imgui.Button('Delete##setdelgo', { require('dlac\\ui\\uiscale').px(100), require('dlac\\ui\\uiscale').px(24) }) then
            deleteCurrentSet(job);
            imgui.CloseCurrentPopup();
        end
        if red then imgui.PopStyleColor(1); end
        imgui.SameLine(0, 8);
        if imgui.Button('Cancel##setdelno', { require('dlac\\ui\\uiscale').px(90), require('dlac\\ui\\uiscale').px(24) }) then imgui.CloseCurrentPopup(); end
        imgui.EndPopup();
    end

    -- Copy from (Manage... > Copy from): this profile's Dynamic sets on the left,
    -- everything the old FFXI-LAC files still hold on the right -- their `sets.Dynamic`
    -- block (dlac's own sets from before profile storage) above their LuaAshitacast
    -- statics, one name kept per set (the dynamic wins a collision -- setimport
    -- .mergeLegacySources). A destination selector at the top picks WHERE they land:
    --   Current set : the marked set is REPLACED by the one source you click (legacy
    --                 behaviour -- a filled target still goes through the Replace confirm).
    --   New set(s)  : mark ANY number of sources; each becomes a fresh set kept under
    --                 its own name (a name already taken -> _Copy). This is the migrate-
    --                 many path -- no naming a set by hand for each one.
    -- Picks/marks are gathered and dispatched AFTER the children: a Selectable inside a
    -- child never auto-closes the popup, so the close is always explicit.
    if ui._copyFromOpen then imgui.OpenPopup('##dlac_setcopyfrom'); ui._copyFromOpen = false; end
    if imgui.BeginPopup('##dlac_setcopyfrom') then
        local hasCur = (M.workingSetName ~= nil and M.workingSetName ~= '');
        if ui._copyMode == nil then ui._copyMode = hasCur and 'current' or 'new'; end
        if not hasCur then ui._copyMode = 'new'; end   -- nothing marked -> new-set is the only home
        ui._copyMarks = ui._copyMarks or {};
        local newMode = (ui._copyMode == 'new');

        -- Destination selector.
        local curLabel = hasCur and ('Current set: ' .. tostring(M.workingSetName)) or '(no set selected)';
        imgui.TextColored(COL.DIM, 'Copy into:'); imgui.SameLine(0, 6);
        imgui.PushItemWidth(300);
        if imgui.BeginCombo('##dlac_cfdest', newMode and 'New set(s) -- keep source name' or curLabel) then
            if hasCur then
                if imgui.Selectable(curLabel, not newMode) then ui._copyMode = 'current'; end
            end
            if imgui.Selectable('New set(s) -- keep source name', newMode) then ui._copyMode = 'new'; end
            imgui.EndCombo();
        end
        imgui.PopItemWidth();
        newMode = (ui._copyMode == 'new');   -- re-read: the combo may have just flipped it

        if newMode then
            imgui.TextColored(COL.DIM, 'Mark one or more sources -- each becomes a NEW set under its own name, built with your gear.');
        else
            imgui.TextColored(COL.DIM, 'Pick a source -- its slots replace "' .. fmt.esc(tostring(M.workingSetName)) .. '".');
        end
        imgui.Separator();

        -- The legacy column: old FFXI-LAC Dynamic sets and LuaAshitacast statics in
        -- ONE deduped list (dynamic wins a shared name), split by kind for the eye.
        local simport = require('dlac\\gear\\setimport');
        local legacy = simport.mergeLegacySources(profsets.staticSetNames(), profsets.lacSetNames(),
                                                  profsets.acSetNames());
        local pick = nil;   -- 'current' mode: single immediate pick

        imgui.BeginChild('##setcf_dyn', { 210, 240 }, true);
        imgui.TextColored(COL.HEADER, 'Dynamic sets');
        local anyD = false;
        for _, nm in ipairs(profsets.dynamicSetNames()) do
            -- 'current' hides the marked set (can't copy onto itself); 'new' shows all
            -- (marking the current set duplicates it as <name>_Copy).
            if newMode or nm ~= M.workingSetName then
                anyD = true;
                if newMode then
                    local key = 'dynamic\0' .. nm;
                    local on = ui._copyMarks[key] == true;
                    if imgui.Selectable(nm .. '##cfd_' .. nm, on) then ui._copyMarks[key] = (not on) or nil; end
                else
                    if imgui.Selectable(nm .. '##cfd_' .. nm, false) then pick = { kind = 'dynamic', nm = nm }; end
                end
            end
        end
        if not anyD then imgui.TextColored(COL.DIM, newMode and '(no dynamic sets)' or '(no other dynamic sets)'); end
        imgui.EndChild();
        imgui.SameLine(0, 8);
        imgui.BeginChild('##setcf_stat', { 240, 240 }, true);
        -- THREE headings, all in the list-header blue (Henrik 2026-07-28: a dim
        -- sub-header under a blue one reads as one list with noise in it -- "even I
        -- got confused"). Old dynamic sets first, then the statics, then a whole
        -- different engine's file (Ashitacast/LegacyAC), each group named by what
        -- it IS; a group with nothing in it draws no heading at all.
        if #legacy == 0 then
            imgui.TextColored(COL.HEADER, 'Old FFXI-LAC sets');
            imgui.TextColored(COL.DIM, '(none found for this job)');
        end
        local firstGroup = true;
        for _, grp in ipairs(LEGACY_GROUPS) do
            local shown = false;
            for _, s in ipairs(legacy) do
                if s.kind == grp.kind then
                    if not shown then
                        shown = true;
                        if not firstGroup then imgui.Spacing(); end
                        firstGroup = false;
                        imgui.TextColored(COL.HEADER, grp.title);
                    end
                    local key = s.kind .. '\0' .. s.name;
                    if newMode then
                        local on = ui._copyMarks[key] == true;
                        if imgui.Selectable(s.name .. '##cfs_' .. key, on) then ui._copyMarks[key] = (not on) or nil; end
                    else
                        if imgui.Selectable(s.name .. '##cfs_' .. key, false) then pick = { kind = s.kind, nm = s.name }; end
                    end
                end
            end
        end
        imgui.EndChild();
        -- A legacy file that is ON DISK and unreadable is named here, in red, with
        -- the reason. It is the difference between "you have no old sets" and "your
        -- old file has a typo on line 267" -- the same silence until a tester lost
        -- an evening to one missing comma (hard rule 12).
        for _, d in ipairs(profsets.legacyDiag()) do
            fmt.textWrapped(COL.ERR, string.format('%s %s', tostring(d.file), tostring(d.why)));
        end
        -- The explainer only when there IS something to explain: a player with no
        -- legacy files at all gets the empty column and no paragraph about files
        -- they have never had. The Ashitacast sentence is likewise conditional --
        -- most characters have never had that plugin, and naming a file they do
        -- not own is noise.
        local anyAc = false;
        for _, s in ipairs(legacy) do if s.kind == 'ac' then anyAc = true; break; end end
        if #legacy > 0 then
            fmt.textWrapped(COL.DIM, 'Every list here is read (never written) from this job\'s old files: FFXI-LAC sets are dlac\'s own from before profiles, Static sets are LuaAshitacast\'s. A name in both is listed once, as the FFXI-LAC one.');
        end
        if anyAc then
            fmt.textWrapped(COL.DIM, 'Ashitacast sets come from the LegacyAC plugin\'s own file -- a different engine, so a name it shares with the lists above is a DIFFERENT set and is listed separately. Augment filters and lock attributes cannot come across; the copy says so in chat.');
            -- NAME THE FILE. Its home is a search across three folder conventions,
            -- and a player who dropped one in by hand must be able to SEE that dlac
            -- read the one they meant instead of guessing at the folder (field
            -- 2026-07-31: the file went to config\addons\legacyac\, dlac looked only
            -- in config\legacyac\, and the column was empty with nothing said).
            local acSrc = profsets.acSource();
            if acSrc ~= nil then
                fmt.textWrapped(COL.DIM, 'Read from: ' .. fmt.esc(acSrc));
            end
            -- What the XML said that dlac read past (a baseset naming a set that
            -- isn't in the file, a duplicate name, a loop). Dim, not red: the
            -- file was readable -- an unreadable one is named above, in red.
            -- fmt.esc is NOT optional here: these notes quote SET NAMES out of a
            -- foreign file, imgui text is printf, and one bare '%' prints a heap
            -- address instead (field round, 2026-07-30).
            for _, n in ipairs(profsets.acNotes()) do
                fmt.textWrapped(COL.DIM, 'Ashitacast: ' .. fmt.esc(n));
            end
        end

        if newMode then
            -- Gather marks in display order (dynamic list, then the legacy column in
            -- its own order) so the create plan / duplicate warning line up with what
            -- the eye sees.
            local sources = {};
            for _, nm in ipairs(profsets.dynamicSetNames()) do
                if ui._copyMarks['dynamic\0' .. nm] then sources[#sources + 1] = { name = nm, kind = 'dynamic' }; end
            end
            -- SAME list the rows were drawn from (LEGACY_GROUPS) -- see its comment:
            -- a kind drawn here and missing there is a mark that vanishes on Create.
            for _, grp in ipairs(LEGACY_GROUPS) do
                for _, s in ipairs(legacy) do
                    if s.kind == grp.kind and ui._copyMarks[s.kind .. '\0' .. s.name] then
                        sources[#sources + 1] = { name = s.name, kind = s.kind };
                    end
                end
            end
            -- Duplicate warning: run the SAME plan the commit will, so the names shown
            -- are exactly what gets created (existing names, and in-batch collisions).
            local plan = simport.resolveNewSetNames(sources, profsets.dynamicSetNames());
            local dups = {};
            for _, p in ipairs(plan) do
                if p.renamed then dups[#dups + 1] = p.name .. ' -> ' .. p.finalName; end
            end
            if #dups > 0 then
                fmt.textWrapped(COL.ERR, string.format('%d name%s already exist%s -- will be created as _Copy: %s',
                    #dups, (#dups == 1) and '' or 's', (#dups == 1) and 's' or '', table.concat(dups, ', ')));
            end
            local n = #sources;
            if imgui.Button((n > 0) and string.format('Create %d new set%s##cfnewgo', n, (n == 1) and '' or 's')
                                     or 'Create new set(s)##cfnewgo', { 0, 24 }) then
                if n > 0 then
                    imgui.CloseCurrentPopup();
                    copyAsNewSets(job, sources);
                    ui._copyMarks = {};
                else
                    setStatus('Mark at least one set on the left first.', true);
                end
            end
            imgui.SameLine(0, 8);
            if imgui.Button('Cancel##cfnewcancel', { require('dlac\\ui\\uiscale').px(90), require('dlac\\ui\\uiscale').px(24) }) then imgui.CloseCurrentPopup(); ui._copyMarks = {}; end
        else
            if pick ~= nil then
                imgui.CloseCurrentPopup();
                copyFromSet(pick.kind, pick.nm);
            end
        end
        imgui.EndPopup();
    end

    -- Copy to (Manage... > Copy to): the job list lives in ui\setcopyto, which
    -- reaches its own EndPopup whatever its body does. No closure: this runs every
    -- frame the tab is drawn.
    do
        local okc, sct = pcall(require, 'dlac\\ui\\setcopyto');
        if okc and type(sct) == 'table' then sct.render(); end
        if require('dlac\\gear\\serverpack').cap('gearPlanner') then
            require('dlac\\ui\\plannerimport').render(M._plannerSaved);
        end
    end

    -- Delete static (Manage... > Delete static): pick a row to arm it, then
    -- the red DELETE confirms -- same backup + Reload-LAC contract as before.
    if ui._delStaticOpen then imgui.OpenPopup('##dlac_delstaticpop'); ui._delStaticOpen = false; end
    if imgui.BeginPopup('##dlac_delstaticpop') then
        imgui.TextColored(COL.HEADER, 'Delete a static set');
        fmt.textWrapped(COL.DIM, 'Legacy sets at the root of <JOB>.lua. READ-ONLY since the purge: old job files stay untouched and importable -- copy what you need instead of deleting.');
        imgui.Separator();
        imgui.BeginChild('##dstatlist', { 260, 200 }, true);
        local statics = profsets.staticSetNames();
        if #statics == 0 then imgui.TextColored(COL.DIM, '(none left)'); end
        for _, nm in ipairs(statics) do
            if imgui.Selectable(nm .. '##dst_' .. nm, ui._delStatic == nm) then ui._delStatic = nm; end
        end
        imgui.EndChild();
        if ui._delStatic ~= nil then
            local red = (ImGuiCol_Button ~= nil);
            if red then imgui.PushStyleColor(ImGuiCol_Button, { 0.72, 0.18, 0.18, 1.0 }); end
            if imgui.Button('DELETE ' .. tostring(ui._delStatic) .. '##dstatgo', { 0, require('dlac\\ui\\uiscale').px(24) }) then
                -- Purge law: nothing writes under luashitacast\ -- old job
                -- files are read-only import territory now.
                setStatus('legacy job files are READ-ONLY since the purge -- nothing was deleted (statics stay importable via "Copy from static").', true);
                ui._delStatic = nil;
                imgui.CloseCurrentPopup();
            end
            if red then imgui.PopStyleColor(1); end
        else
            imgui.TextColored(COL.DIM, '(pick a set above to arm the delete)');
        end
        imgui.EndPopup();
    end

    -- Rename popup (2026-07-20): type the new name, one click renames the set
    -- everywhere (sets file + trigger rules + weights). Click-away aborts.
    if ui._renameOpen then imgui.OpenPopup('##dlac_setrename'); ui._renameOpen = false; end
    if imgui.BeginPopup('##dlac_setrename') then
        imgui.TextColored(COL.HEADER, 'Rename set: ' .. fmt.esc(tostring(M.workingSetName)));
        if imgui.IsWindowAppearing ~= nil and imgui.IsWindowAppearing()
           and imgui.SetKeyboardFocusHere ~= nil then imgui.SetKeyboardFocusHere(0); end
        ui._renameBuf = ui._renameBuf or { '' };
        imgui.PushItemWidth(200);
        imgui.InputText('##setrenname', ui._renameBuf, 32);
        imgui.PopItemWidth();
        imgui.SameLine(0, 6);
        if imgui.Button('Rename##setrengo', { 0, require('dlac\\ui\\uiscale').px(22) }) then
            if renameCurrentSet(job, ui._renameBuf[1]) then imgui.CloseCurrentPopup(); end
        end
        fmt.textWrapped(COL.DIM, 'Renames the set and every reference to it: the sets file block, trigger rules (live at once) and its weights/build-slot marks. Sets hot-swap like Commit.');
        imgui.EndPopup();
    end
end

-- Stat weights in their OWN resizable, movable window (was a cramped right-side panel).
-- Shown while ui.showWeights is set (toggled by the Sets-tab "Weights" button); its own
-- [X] clears the toggle. Rendered as a top-level window, so it must be OUTSIDE the main
-- window's Begin/End (see drawWindow).
local function renderWeightsWindow(job, level)
    if not ui.showWeights then return; end
    imgui.SetNextWindowSize({ 480, 520 }, ImGuiCond_FirstUseEver);
    imgui.SetNextWindowSizeConstraints({ 320, 240 }, { 1000, 1200 });
    local open = { true };
    if imgui.Begin('dlac Stat Weights###dlac_setweights', open, ImGuiWindowFlags_None) then
        pcall(renderSetsWeightPanel, job, level);
    end
    imgui.End();
    if open[1] == false then ui.showWeights = false; end
end

-- ---------------------------------------------------------------------------
-- Window + tab bar.
-- ---------------------------------------------------------------------------
-- ---------------------------------------------------------------------------
-- Tab registration (uihost): registration order = tab order. Every tab --
-- including gearui's own -- goes through the registry, so future modules can
-- contribute tabs/windows without touching this file (Trove's plugin model).
-- ---------------------------------------------------------------------------
-- Shared services first (modules capture these at require time), then the tab
-- modules -- each guarded so a broken module costs its tabs, never the window.
host.provide({
    removeGearFromSets = M.removeGearFromSets,
    -- shared state + palette + layout constants
    ui = ui, COL = COL, STATS_W = STATS_W,
    EQUIP_SLOTS = EQUIP_SLOTS, GEAR_OF = GEAR_OF,
    SLOT_ORDER = SLOT_ORDER, SLOT_TREE_ORDER = SLOT_TREE_ORDER, CAT_ORDER = CAT_ORDER,
    hasCatalog = has.catalog,
    -- Reserved slots (RSlot). Provided rather than kept private for ONE reason:
    -- rsv.dropsIn runs inside a pcall on the render path (a warning must never
    -- crash a frame), so a typo in it fails SILENTLY -- and the failure mode of a
    -- warning that never fires is invisible by definition. Exported, smoke drives
    -- it directly and a dead resolver is a red test instead of a quiet nothing.
    rsv = rsv,
    -- Availability (2026-08-01), exported for exactly the reason rsv is: the
    -- preview refusal runs on the render path, so getting it wrong does not
    -- crash a frame -- the panel just goes on highlighting a piece that is
    -- sitting in a Mog Locker, which is the bug this exists to fix and is
    -- invisible unless you happen to be looking for it. Exported, smoke drives
    -- the real chain and a dead resolver is a red test instead of a quiet
    -- return to the old behaviour.
    avail = avail, wornByLevel = wornByLevel,
    -- gear data + candidate machinery
    effStats = effStats, isUsable = isUsable,
    -- The standard item hover card (BeginTooltip + name/type/stats/set bonus),
    -- the same renderer automationsui gets by injection -- published so a pack
    -- module's surface (the Gear Vault tab) shows the SAME card as every other
    -- gear line instead of inventing a lesser one.
    itemTooltip = renderItemTooltip,
    lookupById = lookupById, lookupByName = lookupByName, displayName = displayName,
    buildOwned = buildOwned, buildAllEquip = buildAllEquip, ownedAugMap = ownedAugMap,
    candidatesForSlot = candidatesForSlot, subCandidatePool = subCandidatePool,
    subFilter = subFilter, sortForDisplay = sortForDisplay,
    parseSearch = parseSearch, itemSearchMatch = itemSearchMatch,
    -- equip / lock plumbing
    getPlayerInfo = getPlayerInfo,
    getEquippedId = getEquippedId, equipToSlot = equipToSlot,
    getEquippedCount = function(equipSlot)
        local worn = gearOracle.wornItem(equipSlot);
        if worn == nil or worn.id == nil or worn.id == 0 or worn.id == 65535 then return nil; end
        return worn.item and tonumber(worn.item.Count) or nil;
    end,
    engineLocks = engineLocks, lacSlot = lacSlot,
    engineNaked = engineNaked, setEngineNaked = setEngineNaked,
    engineDisabled = engineDisabled,           -- free equip (ADR 0024): the disabled-slot set
    setEngineFreeEquip = setEngineFreeEquip,
    engineHeld = engineHeld,                   -- the locked set (ADR 0022); Equipped tab owns its state
    isNative = setup.isNative,                 -- native => no LuaAshitacast, so no /lac disable fence
    lockMirrorDirty = function() _lockMirror.at = -1; end,
    -- Which set the Sets tab is holding UNCOMMITTED edits to (nil, nil when
    -- clean). The Wishlist's "apply to set" refuses to write that exact set:
    -- it edits the committed file, and the next Commit here would silently
    -- stomp whatever it wrote (ADR 0026).
    setsDirtyFor = function()
        if not _setDirty then return nil, nil; end
        local j = nil;
        pcall(function() local _; _, j = jobFile(); end);
        return j, M.workingSetName;
    end,
    wornSetTotals = wornSetTotals, setLabelOf = setLabelOf,
    -- shared render helpers
    renderStatsPanel = renderStatsPanel, renderSlotGrid = renderSlotGrid,
    renderSortCombo = renderSortCombo, renderItemTooltip = renderItemTooltip,
    -- The locked-slot X. `encumbered` is the one door the surfaces ask through
    -- (a central service, not a per-window helper -- the tab and the floating
    -- bar must never disagree about which boxes are struck out). drawSlotCross
    -- is exported for the reason rsv and avail are: it runs inside a pcall on
    -- the render path, so getting it wrong is SILENT. crossGeom is exported
    -- because it is the half a test can pin down without an imgui.
    encumbered = encumbered, drawSlotCross = drawSlotCross, crossGeom = crossGeom,
    -- ...and the WORDS, beside the fact, because a cross tells you THAT and
    -- never why. A string rather than each surface writing its own: two
    -- explanations of one server state is one explanation too many.
    ENCUMBERED_NOTE = 'LOCKED by the server (encumbrance) -- nothing can be '
        .. 'equipped here until it lifts. dlac will not try.',
});
do
    -- The Wishlist window + the shared item context-menu BODY. FIRST on purpose:
    -- equippedui captures it at its own require time (for the All Equipment
    -- right-click), and loading it here means a failure prints once, here,
    -- rather than silently costing the menu inside another module's try().
    local wok, werr = pcall(require, "dlac\\ui\\wishlistui");
    if not wok then
        pcall(function() print('[dlac] wishlistui failed to load: ' .. tostring(werr)); end);
    end
    -- The Wardrobe cleanup window (/dl unused): loaded here for the same reason
    -- the Wishlist is -- it needs the shared services this file provides, and a
    -- load failure should print once, here.
    local uok, uerr = pcall(require, "dlac\\ui\\unusedui");
    if not uok then
        pcall(function() print('[dlac] unusedui failed to load: ' .. tostring(uerr)); end);
    end
    -- The NM Compendium window (/dl nm window): same reason again -- it reads
    -- the shared palette this file provides, and a load failure prints once,
    -- here, rather than costing the `window` verb silently.
    local nok, nerr = pcall(require, "dlac\\ui\\nmui");
    if not nok then
        pcall(function() print('[dlac] nmui failed to load: ' .. tostring(nerr)); end);
    end
    local ok, err = pcall(require, "dlac\\ui\\equippedui");   -- self-registers its two tabs
    if not ok then
        pcall(function() print('[dlac] equippedui failed to load: ' .. tostring(err)); end);
    end
    -- the floating equipment window + the pin menu (self-registers its window)
    local fok, ferr = pcall(require, "dlac\\ui\\floatgear");
    if not fok then
        pcall(function() print('[dlac] floatgear failed to load: ' .. tostring(ferr)); end);
    end
end
host.register({ name = 'sets', tabs = {
    { label = 'Sets', render = renderSetsTab },
}, window = {
    -- the separate, resizable Stat-weights window (Sets "Weights" toggle);
    -- rendered by host.renderWindows at the end of drawWindow
    render = renderWeightsWindow,
} });
host.register({ name = 'triggers', tabs = {
    { label = 'Triggers', render = function(job, level)
        if trigui ~= nil then trigui.render(job, level);
        else imgui.TextColored(COL.ERR, 'triggersui module unavailable.'); end
    end },
} });
-- Automations: its own MAIN tab (was a nav section inside Triggers), rendered by
-- its own module since 2026-07-18 -- ui\automationsui.lua owns the whole manifest
-- machinery (the extraction architecture.md used to note as "later").
host.register({ name = 'automations', tabs = {
    { label = 'Gear Helpers', render = function(job, level)
        if autoui ~= nil and type(autoui.renderTab) == 'function' then
            autoui.renderTab(job, level);
        else imgui.TextColored(COL.ERR, 'automationsui module unavailable.'); end
    end },
} });
-- Groups is NOT a standalone tab -- it's a section inside the Triggers tab (under
-- Modes), rendered by triggersui.renderGroups against the same trigger model.

local function drawWindow()
    if not M.visible or not has.imgui then return; end

    local owned = buildOwned();
    buildAllEquip();   -- populate catalog indexes for tooltips / worn-set totals
    local job, level = getPlayerInfo();

    -- JOB BROWSING (2026-08-06). From here down, `job`/`level` are the job the
    -- EDITORS are pointed at -- the browsed one at a flat 75 when a job is
    -- picked, the live pair otherwise. getPlayerInfo() stays the live truth for
    -- anything that must not follow (the Equipped tab reads it through the
    -- services table rather than trusting these two).
    if jbrowse ~= nil and jbrowse.active() then
        job, level = jbrowse.job(), jbrowse.level();
    end

    -- A set belongs to the job that built it. The picker's LIST already follows
    -- main job (profilesets caches on the job file), but the SELECTION is only a
    -- name and the working copy is only a table -- neither moved, so changing job
    -- left the previous job's set selected, on screen, and still editable. Drop it
    -- here rather than inside renderSetsTab: this is the one point above every tab
    -- AND the Weights window, and both the tab and that window bind per-set weights
    -- off the name (bindSetWeights mints a blank NEWJOB|OldSetName record for a
    -- name the new job never had). Nil/empty job = zoning or character select, not
    -- a change: latch only what we can trust, so the drop lands on the real switch.
    --
    -- Browsing rides the SAME guard, which is why it needed no second one: switch
    -- the picker from WAR to BLM and the half-built WAR set drops exactly as it
    -- would on a real job change. The converse falls out too -- change job in game
    -- while browsing WAR and `job` does NOT move, so the WAR set you are building
    -- survives (it is still a valid WAR set; only the header changes).
    if job ~= nil and job ~= '' then
        if _setsJob ~= nil and _setsJob ~= job then
            M.working = {}; M.workingSetName = nil; ui.setSelected = nil; _setDirty = false;
        end
        _setsJob = job;
    end

    -- THE UI SCALE (AXI-24): the default size and the floor follow it, and a
    -- CHANGE of scale resizes the window by the same factor once -- smaller
    -- text inside a window that kept its old pixel size has not got smaller.
    -- Function-scoped require (hard rule 1); absent, every number is as before.
    local scaler = nil;
    pcall(function() scaler = require('dlac\\ui\\uiscale'); end);
    local function spx(n) return (scaler ~= nil) and scaler.px(n) or n; end
    local refit = (scaler ~= nil) and scaler.takeResize() or nil;
    if refit ~= nil and type(ui._mainSize) == 'table' then
        imgui.SetNextWindowSize({ math.floor(ui._mainSize[1] * refit + 0.5), math.floor(ui._mainSize[2] * refit + 0.5) }, ImGuiCond_Always or 1);
    else
        imgui.SetNextWindowSize({ spx(940), spx(680) }, ImGuiCond_FirstUseEver);
    end
    imgui.SetNextWindowSizeConstraints({ spx(480), spx(340) }, { 1300, 1300 });

    local isOpen = { M.visible };
    -- The controller took the pad with this window up: give it the focus, or
    -- the d-pad has nothing to walk (feature\padnav).
    if ui._padFocus then ui._padFocus = nil; pcall(imgui.SetNextWindowFocus); end
    if imgui.Begin('dlac Gear###ffxi_lac_gearui', isOpen, ImGuiWindowFlags_None) then
        -- Remembered for the refit above (only while the body is open: a
        -- collapsed window would report just its title bar).
        pcall(function()
            local w, h = imgui.GetWindowSize();
            if type(w) == 'table' then h = w[2] or w.y; w = w[1] or w.x; end
            if type(w) == 'number' and type(h) == 'number' then ui._mainSize = { w, h }; end
        end);
        -- Header line: Profiles menu (top-left), job/level + owned count + "Show
        -- all" toggle, then right-aligned buttons.
        if imgui.SmallButton('Profiles##dlac_pm_btn') then
            ui._profMenuBuild = true;   -- snapshot is (re)built on open, never per frame
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Every dlac profile on this install -- character > profile > jobs.\nSwitch or clone your own; import another character\'s profile into this one.');
        end
        imgui.SameLine(0, 10);
        -- THE JOB SELECTOR (2026-08-06). Deliberately LEFT of the job/level
        -- readout it does not replace: that readout stays the live truth (what
        -- you are actually on), and the banner below is what says the editors are
        -- pointed somewhere else. Guarded like every optional module here -- a
        -- broken picker must cost its own widget, never the header row.
        if jbrowse ~= nil then
            pcall(jbrowse.render, COL);
            imgui.SameLine(0, 10);
        end
        imgui.TextColored(COL.HEADER, jobHeader());
        imgui.SameLine();
        imgui.TextColored(COL.DIM, string.format('|  %d owned%s', #owned, has.optim and '' or '  |  optimizer OFF'));
        -- ("Show all" moved to Menu > Settings on 2026-07-24 -- it is a preference,
        -- and it was the only checkbox squatting in the header.)
        renderHeaderButtons();
        -- BROWSING ANOTHER JOB: say so, loudly, above everything else in the
        -- window. This is persistent state rather than a transient status line,
        -- so it goes first -- half of what makes browsing safe is that it can
        -- never be mistaken for being on the job.
        if jbrowse ~= nil then pcall(jbrowse.renderBanner, COL, fmt.textWrapped); end
        if _augStatus ~= nil and _augStatus ~= '' then
            fmt.textWrapped(COL.SCORE, fmt.esc(_augStatus));
        end
        do  -- LEGACY-MODE MIGRATION NUDGE (issue #91 -- ADR 0015 Phase-C banner, early)
            -- Native: dlac never touches <JOB>.lua and auto-sets-up fresh installs,
            -- so there is nothing to nag about -- the banner stays silent under the
            -- flag. Legacy with dlac data: the standing nudge to migrate (present
            -- all session until they flip), matching the red Migrate button.
            if not setup.isNative() and setup.needsSetup() then
                fmt.textWrapped(COL.ERR, '  [!]  You are running the LEGACY engine -- LuaAshitacast equips your gear. Migrate to dlac\'s native engine: click the red "Migrate" button (top-right). It COPIES your data (nothing under luashitacast\\ is touched, and you can flip back any time) and then dlac equips your gear itself. It\'s either LAC or DLAC -- never both at once.');
            end
        end

        imgui.Separator();

        -- The bar's ID comes from the host, and must NOT be cached: a forced tab
        -- jump whose flag went nowhere lands by giving the bar a new identity (a
        -- bar ImGui has never seen has no selection and adopts the first tab
        -- submitted). uihost owns that generation; see host.tabBarId.
        if imgui.BeginTabBar(host.tabBarId('##ffxilac_tabs'), ImGuiTabBarFlags_None) then
            -- A tab renderer that errors mid-frame leaves the imgui stack torn for
            -- the rest of the frame -- which presents as "buttons do nothing" with
            -- no trace. Surface every tab error LOUDLY: one chat line per distinct
            -- error and a sticky red banner in the tab (clears on a clean frame).
            local function tabGuard(name, fn, a, b)
                if ui._tabErr ~= nil and ui._tabErr[name] ~= nil then
                    fmt.textWrapped(COL.ERR, '[!] ' .. name .. ' tab error: ' .. fmt.esc(ui._tabErr[name]));
                end
                local ok, err = pcall(fn, a, b);
                ui._tabErr = ui._tabErr or {};
                if ok then
                    ui._tabErr[name] = nil;
                else
                    err = tostring(err);
                    if err ~= ui._tabErr[name] then
                        ui._tabErr[name] = err;
                        pcall(function() print('[dlac] ' .. name .. ' tab error: ' .. err); end);
                    end
                end
            end
            host.renderTabs(tabGuard, job, level);
            imgui.EndTabBar();
        end
    end
    imgui.End();

    -- Registered floating windows (each owns its visibility; the weights window
    -- is the first). A broken window costs itself, never the frame.
    host.renderWindows(function(name, fn, a, b) pcall(fn, a, b); end, job, level);

    -- Profiles menu: its own movable, RESIZABLE window since 2026-07-20 (was a
    -- BeginPopup inside the main Begin). The header button sets
    -- ui._profMenuBuild; render() snapshots, opens and draws it.
    pcall(pmenu.render);

    M.visible = (isOpen[1] == true);
end

-- ---------------------------------------------------------------------------
-- Render event: process the command queue every frame (even while hidden, so a
-- lock sequence completes), then draw while visible. Wrapped so a transient imgui
-- error can never take down the d3d_present hook.
-- ---------------------------------------------------------------------------
-- Gear auto-sync + UI-flag persistence: own module (dlac\syncflags.lua) -- the
-- flag state lives there (sf.flags.debug / sf.flags.autosync); the Ashita event
-- hooks stay HERE and call into it. Hook order is load-bearing: sf.loadUiFlags
-- runs before sf.tick in the d3d_present handler below, so the real <char>
-- gear.lua is swapped in before the first sync can run.
sf.configure({
    charBase = charBase, dataDir = dataDir, writeFileText = writeFileText,
    callImport = callImport, refreshGear = refreshGear,
    hasUnsavedGearEdits = function() return _setDirty; end,
    ui = ui,
    -- Regenerate the automations manifest (autogear.lua) at the sync cadence, so
    -- staves/obis/Iridescence detection never needs a manual Rescan. Builds the
    -- name indexes first: the UI may never have been opened.
    rescanAutogear = function()
        if autoui == nil or type(autoui.rescanAutogear) ~= 'function' then return; end
        buildOwned();
        buildAllEquip();
        autoui.rescanAutogear();
    end,
});

-- The header Menu + Settings panel (ui\menuui.lua). Dependency injection, not
-- requires: the module never reaches into this chunk, and everything it can DO to
-- the addon arrives through this one table -- which is also what makes it drivable
-- headlessly. Note dumpAugs is passed rather than required: GRD5 forbids a ui\
-- module from requiring feature\augments.
pcall(function()
    require('dlac\\ui\\menuui').configure({
        ui = ui, COL = COL, sf = sf, optim = has.optim and optim or nil,
        callImport = callImport, dumpAugs = dumpAugs,
        refreshGear = refreshGear, refreshOwnedCounts = refreshOwnedCounts,
        setVisible = function(v) M.visible = (v == true); end,
        mainJob = function()
            local j = nil;
            pcall(function() j = AshitaCore:GetMemoryManager():GetPlayer():GetMainJob(); end);
            return j;
        end,
    });
end);

-- An item arriving, leaving or moving (loot, buy, trade, move: 0x020 ITEM_ATTR,
-- which names the item) schedules the debounced sync (see syncflags.lua).
-- NOT 0x01D ITEM_SAME (2026-10-13, 13d): it carries nothing, and the server
-- sends it after EVERY equip (AscensionXI flushEquipChanges; LSB the same), so
-- a fight's gear swaps kept re-running the whole sync -- every container walked
-- plus the automations rebuild and an autogear.lua write: 21-55 ms frames in
-- Abraxis's /dl perf. Equipping never changes what you own.
ashita.events.register('packet_in', 'dlac-gearui-invdirty', function(e)
    if e.id == 0x020 then
        sf.invDirty();
        -- ...and arm the Wishlist's "you got it" check. Hung off THIS signal
        -- rather than a timer: an item landing in your bags is exactly the event
        -- that can flip a wishlisted piece to owned, so away from a pickup the
        -- feature costs nothing at all. ~2s of slack lets a multi-packet loot or
        -- a zone-in flood settle into one check (sf.invDirty's own reason for
        -- debouncing), and re-arming just pushes the deadline out.
        ui._wishCheckAt = cmdq.frame() + 120;
    end
end);

-- ---------------------------------------------------------------------------
-- THE TELEPORTS TRAY SLOT (2026-08-03). This used to be its own floating window
-- begun inside d3d_present; it is now the leftmost member of the ONE icon tray
-- (ui\tray.lua -- read its header for the slot contract). The button, the abort
-- state and the popup are unchanged; what left is the Begin/End, the window
-- flags and the drag-position bookkeeping, which the tray now owns for every
-- member at once.
--
-- These are M. functions rather than chunk locals on purpose: this chunk sits at
-- the 200-local cap (hard rule 1), and the tray has to be able to reach them by
-- name anyway.
--
-- CHEAP GATE. trayWants runs every frame for every slot before anything is
-- drawn, so it may only read flags -- never scan bags or build a plan.
-- ---------------------------------------------------------------------------
function M.trayTeleportsWants()
    return ui._tpFloat == true and useit ~= nil and has.imgui == true;
end

function M.trayTeleportsDraw()
    -- ONE size drives BOTH states. The tray is AlwaysAutoResize, so if the
    -- abort button and the icon button differed the tray would visibly jump
    -- size the moment a use went in flight. The abort's hand-drawn circle and
    -- bar therefore DERIVE from it instead of carrying magic numbers -- the
    -- ratios below reproduce the original 26px artwork exactly (radius 10,
    -- a 10x4 bar), so this stays correct at any size.
    -- Henrik 2026-07-24: 20px art was too small out on the screen -> 30.
    -- These 30/3 are also the crates' size (restockui's NUDGE_SZ / NUDGE_PAD):
    -- the icons share a row now, so a mismatch is visible side by side.
    local TPF_ICON = 30;
    local TPF_PAD  = 3;
    local TPF_BTN  = TPF_ICON + TPF_PAD * 2;
    local pend = nil;
    pcall(function() pend = (type(useit.pending) == 'function') and useit.pending() or nil; end);
    local clicked = false;
    if pend ~= nil then
        -- a use is in flight: the button IS the abort now
        clicked = imgui.Button('##tpflstop', { TPF_BTN, TPF_BTN });
        pcall(function()
            local x, y = imgui.GetItemRectMin();
            if type(x) == 'table' then y = (x[2] or x.y); x = (x[1] or x.x); end
            local dl = imgui.GetWindowDrawList();
            local cx, cy = x + TPF_BTN / 2, y + TPF_BTN / 2;
            local bw, bh = TPF_BTN * 0.192, TPF_BTN * 0.077;
            dl:AddCircleFilled({ cx, cy }, TPF_BTN * 0.385, imgui.GetColorU32({ 0.85, 0.20, 0.20, 1.0 }), 12);
            dl:AddRectFilled({ cx - bw, cy - bh }, { cx + bw, cy + bh }, imgui.GetColorU32({ 1, 1, 1, 0.95 }));
        end);
        if imgui.IsItemHovered() then
            imgui.SetTooltip(string.format('ABORT %s  (%s)', tostring(pend.name), tostring(pend.cancel)));
        end
        if clicked and pend.cancel ~= nil then
            pcall(function() AshitaCore:GetChatManager():QueueCommand(1, pend.cancel); end);
            clicked = false;
        end
    else
        -- The Teleports ICON, on an explicit OPAQUE dark backing (same one
        -- the slot grid uses). The earlier "always red" was never the art:
        -- the window rendered unthemed, and its semi-transparent button let
        -- the game world bleed through the icon.
        -- 2026-07-24: this used to borrow the in-game Warp Ring ITEM icon,
        -- which was a different visual language from the hand-drawn set.
        -- It now uses the same assets\teleports.png the Menu row does, and
        -- falls back to the old item icon if the PNG ever fails to load.
        local h = nil;
        pcall(function() h = require('dlac\\ui\\filetex').handle('teleports'); end);
        if h == nil then
            local rec = lookupByName('Warp Ring');
            h = icons.handleOf(rec and rec.Id or nil);
        end
        if h ~= nil then
            pcall(function()
                clicked = imgui.ImageButton(h, { TPF_ICON, TPF_ICON },
                    { 0, 0 }, { 1, 1 }, TPF_PAD, { 0.10, 0.10, 0.13, 1.0 }, { 1, 1, 1, 1 });
            end);
        else
            -- Text fallback (both the PNG and the item icon failed). Width per
            -- the themed-font law: ~9.5px/char + 16 padding, or 'Tele' clips.
            clicked = imgui.Button('Tele##tpfl', { 54, TPF_BTN });
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Teleports  --  drag the tray edge to move; unpin from the menu.');
        end
    end
    if clicked then imgui.OpenPopup('##dlac_teleports'); end
    pcall(renderTeleportsPopup);
end

-- What controller navigation (feature\padnav) needs of this chunk: the quick
-- menu's body, and the main window's visibility. An M. field, not a chunk
-- local (hard rule 1).
M._padHost = {
    ui = ui,
    popup = renderTeleportsPopup,
    visible = function() return M.visible == true; end,
    setVisible = function(v) M.visible = (v == true); end,
};

-- The frame's body. An M. field, not a chunk local (hard rule 1: this chunk
-- sits at the 200-local cap); the hook below wraps it in uistyle's FRAME
-- BRACKET, so the dozen windows it draws push the theme once, not a dozen
-- times (2026-10-13, 13e).
M._renderFrame = function()
    cmdq.tick();   -- advance the frame clock, flush due commands
    if (cmdq.frame() % 240) == 0 then owned.resetCache(); end   -- availability heartbeat (~4s):
                                                                -- container moves recolour live
    -- Wishlist "you got it" check, armed by the inventory packet hook below and
    -- fired once the bags have settled. Runs whether or not any window is open --
    -- the whole point is that it finds you while you play.
    if ui._wishCheckAt ~= nil and cmdq.frame() >= ui._wishCheckAt then
        ui._wishCheckAt = nil;
        pcall(function() require('dlac\\ui\\wishlistui').checkObtained(); end);
    end
    pcall(sf.loadUiFlags);
    if ui._flagsDirty then ui._flagsDirty = nil; pcall(sf.saveUiFlags); end
    pcall(sf.tick);
    -- "Open the dlac window" (Menu > Settings). There is no shared login/job-change
    -- event in this addon -- every feature polls off this same handler -- so this is
    -- one more poller. It runs AFTER loadUiFlags, because the setting it reads only
    -- exists once the character is known and uiflags have landed.
    pcall(function() require('dlac\\ui\\menuui').autoOpenTick(); end);
    if macrob ~= nil then pcall(macrob.pump); end   -- per-job macro book/set (login + job change)
    pcall(function() require('dlac\\feature\\lockstyle').pump(); end);   -- OnLoad lockstyle (login + job change)
    -- Pins are session-only, and the clear has to reach DISK: the engine reads
    -- pinstate.lua from LAC's own state on its own schedule, so a file left over
    -- from last session would glue gear on at login. This must run whether or not
    -- the floating window is open -- it is the only thing that clears it.
    pcall(function() require('dlac\\feature\\pinwatch').loadPinState(); end);
    -- Controller navigation's beat. Above the hide gate on purpose: with the
    -- interface hidden nothing is focused, and this is what hands the pad back.
    pcall(function() require('dlac\\feature\\padnav').tick(M._padHost); end);
    -- SCROLL LOCK -- the game's own hide-the-interface key (Henrik's field report
    -- 2026-07-28: "the addon windows don't disappear"). The game's HUD blinks out
    -- for a clean screenshot; ours has to go with it, or every picture the player
    -- takes has dlac pasted across it.
    --
    -- The gate sits exactly HERE for a reason. Everything ABOVE this line is work
    -- dlac DOES every frame -- the command queue, the uiflags load/save, the gear
    -- auto-sync tick, the macro-book / lockstyle / pin pumps, the wishlist check --
    -- and none of it may pause while you take a picture. Everything BELOW is what
    -- dlac DRAWS, and every window down there is already skipped whenever its own
    -- flag is off, so skipping them together costs no state: hiding is exactly
    -- "closed for a moment", and each reappears where it was.
    --
    -- Fails open (see feature\gamehud): an unmatched signature draws as before.
    -- Function-scoped require -- no new chunk local (hard rule 1).
    local hudHidden = false;
    pcall(function() hudHidden = require('dlac\\feature\\gamehud').hidden(); end);
    if hudHidden then return; end
    -- FIRST-RUN SERVER CHOICE (2026-08-30): several packs ship and neither
    -- the flag file nor detection answered -- serverpack holds NEUTRAL until
    -- the player says which server this install plays. Independent of the
    -- main window: it must find a brand-new player at first login. Gated on
    -- needsChoice before the module is even required, so a healthy install
    -- pays one boolean per frame. Function-scoped requires (hard rule 1).
    if has.imgui then
        local spNeeds = false;
        pcall(function() spNeeds = require('dlac\\gear\\serverpack').needsChoice(); end);
        if spNeeds then
            local scThemed = style ~= nil and style.push();
            pcall(function() require('dlac\\ui\\serverchoose').render(); end);
            if scThemed then style.pop(); end
        end
    end
    if ui.showMetrics == true and has.imgui then       -- /dl metrics: overlay hunter
        pcall(function() imgui.ShowMetricsWindow(ui.metricsOpen); end);
        if ui.metricsOpen ~= nil and ui.metricsOpen[1] == false then ui.showMetrics = false; end
    end
    -- THE FLOATING ICON TRAY (2026-08-03): the Teleports button and the E-Box
    -- Restock crates, ONE window, drawn left to right with the constant members
    -- first (ui\tray.lua). Both used to Begin their own window here -- two little
    -- boxes on the same screen, each remembering its own position. The tray
    -- self-gates: it asks each member whether it has anything to show and does
    -- not open a window at all when none does, so an unpinned Teleports button
    -- away from a box still costs exactly nothing. THEMED like the main window --
    -- unthemed, the semi-transparent defaults let the game world bleed through
    -- and recolor the icons. Function-scoped require (hard rule 1).
    if has.imgui then
        local trMod = nil;
        pcall(function() trMod = require('dlac\\ui\\tray'); end);
        if trMod ~= nil and type(trMod.render) == 'function' then
            local trThemed = style ~= nil and style.push();
            pcall(trMod.render, M._deps);
            if trThemed then style.pop(); end
        end
    end
    -- The controller's quick-menu host (feature\padnav): the window the quick
    -- menu opens under when neither the main window nor the floating button
    -- is on screen. Draws nothing unless controller navigation is switched on.
    if has.imgui then
        local pnThemed = style ~= nil and style.push();
        pcall(function() require('dlac\\feature\\padnav').drawHost(M._padHost); end);
        -- Share this theme bracket. The mode menu survives closing the editor.
        if trigui ~= nil then pcall(trigui.renderModeMenu, ui); end
        if pnThemed then style.pop(); end
    end
    -- Floating Trigger Monitor: INDEPENDENT of the main box, like the lockstyle
    -- and floating-equipment windows (Henrik: it must survive closing dlac's
    -- main window). Own theme bracket.
    if ui._tgMon == true and trigui ~= nil and has.imgui then
        local tgThemed = style ~= nil and style.push();
        pcall(trigui.renderMonitor, ui);
        if tgThemed then style.pop(); end
    end
    -- Floating Arbiter Monitor (v152): the decision-ring renderer -- same
    -- independence, own theme bracket. Function-scoped require, no new chunk
    -- local (hard rule 1 -- this chunk sits at the 200-local cap).
    if ui._arbMon == true and has.imgui then
        local amMod = nil;
        pcall(function() amMod = require('dlac\\ui\\arbmonui'); end);
        if amMod ~= nil then
            local amThemed = style ~= nil and style.push();
            pcall(amMod.renderMonitor, ui);
            if amThemed then style.pop(); end
        end
    end
    -- The AutoAcc readout (/dl autoacc, or its Gear Helpers panel): INDEPENDENT
    -- of the main box like the monitors above. It belongs to AscensionXI's
    -- telemetry pack module, which provides it as the serverpack service
    -- 'autoaccMonitor' -- core never requires a servers\ path. Own theme
    -- bracket, function-scoped require -- no new chunk local (hard rule 1).
    if has.imgui then
        local aaMon = nil;
        pcall(function() aaMon = require('dlac\\gear\\serverpack').service('autoaccMonitor'); end);
        if type(aaMon) == 'table' and aaMon.visible == true and type(aaMon.render) == 'function' then
            local aaThemed = style ~= nil and style.push();
            pcall(aaMon.render);
            if aaThemed then style.pop(); end
        end
    end
    -- Lockstyle window: INDEPENDENT of the main box (the header armor button
    -- opens it; it stays up if the main window closes). Own theme bracket,
    -- function-scoped require -- no new chunk local (hard rule 1).
    if has.imgui then
        local lsMod = nil;
        pcall(function() lsMod = require('dlac\\feature\\lockstyle'); end);
        if lsMod ~= nil and lsMod.visible == true then
            local lsThemed = style ~= nil and style.push();
            pcall(lsMod.render);
            if lsThemed then style.pop(); end
        end
    end
    -- Floating equipment window: INDEPENDENT of the main box, like the lockstyle
    -- window above -- the whole point is that it stays up while you play, so it
    -- CANNOT go through uihost's window contract (those render inside drawWindow,
    -- which returns early when the main window is shut). Own theme bracket,
    -- function-scoped require -- no new chunk local (hard rule 1).
    if has.imgui and ui._gearFloat == true then
        local fgMod = nil;
        pcall(function() fgMod = require('dlac\\ui\\floatgear'); end);
        if fgMod ~= nil then
            local fgThemed = style ~= nil and style.push();
            -- It carries its OWN scale slider (Equipped tab), so the UI scale
            -- steps aside for this one draw -- two scales multiplied would
            -- make the slider lie about its number (ui\uiscale, AXI-24).
            local fgScale, fgTok = nil, false;
            pcall(function() fgScale = require('dlac\\ui\\uiscale'); fgTok = fgScale.suspend(); end);
            pcall(fgMod.render);
            if fgScale ~= nil then pcall(fgScale.resume, fgTok); end
            if fgThemed then style.pop(); end
        end
    end
    -- Wishlist window: INDEPENDENT of the main box, same reason as the two above
    -- (the Menu row opens it and it stays up while you play). Own theme bracket,
    -- function-scoped require -- no new chunk local (hard rule 1).
    if has.imgui then
        local wlMod = nil;
        pcall(function() wlMod = require('dlac\\ui\\wishlistui'); end);
        if wlMod ~= nil and wlMod.visible == true then
            local wlThemed = style ~= nil and style.push();
            pcall(wlMod.render);
            if wlThemed then style.pop(); end
        end
    end
    -- Wardrobe cleanup window (/dl unused): INDEPENDENT of the main box, same
    -- reason as the three above. Own theme bracket, function-scoped require --
    -- no new chunk local (hard rule 1).
    if has.imgui then
        local unMod = nil;
        pcall(function() unMod = require('dlac\\ui\\unusedui'); end);
        if unMod ~= nil and unMod.visible == true then
            local unThemed = style ~= nil and style.push();
            pcall(unMod.render);
            if unThemed then style.pop(); end
        end
    end
    -- NM Compendium window (/dl nm window): INDEPENDENT of the main box, same
    -- reason as the four above -- a camper keeps it up while they play. THIS IS
    -- ITS ONE DRAW SITE: any surface may open the window, exactly one may draw
    -- it, or two Begin() calls on the name merge both bodies into it. Own theme
    -- bracket, function-scoped require -- no new chunk local (hard rule 1).
    if has.imgui then
        local nmMod = nil;
        pcall(function() nmMod = require('dlac\\ui\\nmui'); end);
        if nmMod ~= nil and nmMod.visible == true then
            local nmThemed = style ~= nil and style.push();
            pcall(nmMod.render);
            if nmThemed then style.pop(); end
        end
    end
    -- (The E-Box Restock crates used to Begin their own window here. They are now
    -- a tray slot -- restockui.trayWants / trayDraw -- drawn above with the
    -- Teleports button. Same self-gating on CW + master + Show-nudge + proximity;
    -- it is the tray that asks.)
    -- The Chocobo dig-search windows: also INDEPENDENT of the main box (the Area /
    -- Item buttons in the Chocobo panel open floating windows so item search is
    -- never buried at the bottom). Self-gates -- renderSearch draws nothing unless
    -- a window is open.
    if has.imgui then
        local cuMod = nil;
        pcall(function() cuMod = require('dlac\\ui\\chocoui'); end);
        if cuMod ~= nil and type(cuMod.renderSearch) == 'function' then
            local cuThemed = style ~= nil and style.push();
            pcall(cuMod.renderSearch, M._deps);
            if cuThemed then style.pop(); end
        end
    end
    -- The fishing target window: chocoui's twin (2026-07-27). The TARGET FISH
    -- section moved out of the fish panel into a floating window so the hobby bar
    -- could reach it -- this is its ONE draw site, and every surface that "opens"
    -- it only sets a flag via fishui.openTarget. Self-gates: renderSearch draws
    -- nothing unless the window is open.
    if has.imgui then
        local fuMod = nil;
        pcall(function() fuMod = require('dlac\\ui\\fishui'); end);
        if fuMod ~= nil and type(fuMod.renderSearch) == 'function' then
            local fuThemed = style ~= nil and style.push();
            pcall(fuMod.renderSearch, M._deps);
            if fuThemed then style.pop(); end
        end
    end
    -- The shared hobby bar: ONE window for Craft / HELM / Fishing / Chocobo, with a
    -- selector that marks the active hobby and locks while it runs (ADR 0017). It
    -- replaced the three separate craft/helm/fish bar windows; self-gates on
    -- ui._hobbyBar. Own theme bracket, function-scoped require.
    if has.imgui then
        local hbMod = nil;
        pcall(function() hbMod = require('dlac\\ui\\hobbybar'); end);
        if hbMod ~= nil and type(hbMod.render) == 'function' then
            local hbThemed = style ~= nil and style.push();
            pcall(hbMod.render);
            if hbThemed then style.pop(); end
        end
    end
    -- The idle-hobby badge: INDEPENDENT of the main box (it names the one armed
    -- hobby -- Craft / HELM / Fishing / Chocobo -- while you play). Self-gates on
    -- idleexcl.getActive(), so it draws nothing when none is armed and appears the
    -- instant one is (ADR 0017). Own theme bracket, function-scoped require.
    if has.imgui then
        local ifMod = nil;
        pcall(function() ifMod = require('dlac\\ui\\idlefloat'); end);
        if ifMod ~= nil and type(ifMod.render) == 'function' then
            local ifThemed = style ~= nil and style.push();
            pcall(ifMod.render);
            if ifThemed then style.pop(); end
        end
    end
    -- Job helper module WINDOWS (ADR 0028 amendment 2026-08-04): every loaded
    -- module's optional `window` hook -- INDEPENDENT of the main box like every
    -- float above, so a helper's window survives closing dlac's main window.
    -- THIS IS THE ONE DRAW SITE for all of them; jobhelpersui.renderFloats
    -- walks the registry, gates each on its row pill, and contains a throw to
    -- the one module (blamed once, silenced for the session). Each hook
    -- self-gates on its module's own open flag, so zero open windows cost a
    -- registry walk and nothing else. Own theme bracket, function-scoped
    -- require -- no new chunk local (hard rule 1).
    if has.imgui then
        local jhwMod = nil;
        pcall(function() jhwMod = require('dlac\\ui\\jobhelpersui'); end);
        if jhwMod ~= nil and type(jhwMod.renderFloats) == 'function' then
            local jhwThemed = style ~= nil and style.push();
            pcall(jhwMod.renderFloats);
            if jhwThemed then style.pop(); end
        end
    end
    if not M.visible or not has.imgui then return; end
    -- Theme push/pop brackets the pcall so an imgui error mid-draw can never
    -- leak the style stack (that would corrupt every OTHER addon's UI too).
    local themed = style ~= nil and style.push();
    pcall(drawWindow);
    if themed then style.pop(); end
end;

ashita.events.register('d3d_present', 'dlac-gearui-render', function()
    local bracket = style ~= nil and type(style.frameBegin) == 'function';
    if bracket then style.frameBegin(); end
    -- THE UI SCALE (AXI-24): a resized font around everything dlac draws this
    -- frame. Function-scoped require -- no new chunk local (hard rule 1).
    local scaler = nil;
    pcall(function() scaler = require('dlac\\ui\\uiscale'); scaler.frameBegin(); end);
    local ok, err = pcall(M._renderFrame);
    -- Closed on every path, an error included: the style AND font stacks are shared.
    if scaler ~= nil then pcall(scaler.frameEnd); end
    if bracket then style.frameEnd(); end
    if not ok then error(err, 0); end
end);

-- ---------------------------------------------------------------------------
-- Command hook:  /dl ui [on|off|show|hide|toggle]   (also /dlac ui ...)
-- Additive -- only acts on the `ui` subcommand; mirrors gearimport's argStart.
-- ---------------------------------------------------------------------------
local function argStart(raw)
    if raw == '/dlac' or string.sub(raw, 1, 6) == '/dlac ' then return 7; end
    if raw == '/dl'       or string.sub(raw, 1, 4)  == '/dl '       then return 5;  end
    return nil;
end

ashita.events.register('command', 'dlac-ui', function(e)
    local raw   = string.lower(e.command);
    local start = argStart(raw);
    if start == nil then return; end

    local args = {};
    for a in string.gmatch(string.sub(raw, start), '[^%s]+') do
        table.insert(args, a);
    end
    local sub = args[1];
    -- '/dl debug' is TWO things now: bare / on / off = the dev-buttons
    -- toggle (this handler, historical); 'debug <topic>' = the diagnostics
    -- SECTION (feature/debug.lua + the engine's branch). Field collision
    -- 2026-07-23: a player's '/dl debug ls' flipped the buttons and blocked
    -- the command instead of running the lockstyle report -- the toggle now
    -- claims only its own three forms and lets topics pass untouched.
    if sub == 'debug' and args[2] ~= nil and args[2] ~= 'on' and args[2] ~= 'off' then return; end
    if sub ~= 'ui' and sub ~= 'sync' and sub ~= 'repair' and sub ~= 'autosync' and sub ~= 'debug'
       and sub ~= 'metrics' and sub ~= 'view_ids' and sub ~= 'autobuildimport'
       and sub ~= 'gearwarn' and sub ~= 'buildstored' and sub ~= 'uiscale' then return; end
    e.blocked = true;

    if sub == 'uiscale' then        -- the size of dlac's windows (Menu > Settings; AXI-24)
        local sc = require('dlac\\ui\\uiscale');
        if args[2] ~= nil then
            local v = sc.parse(args[2]);
            if v == nil then
                print('[dlac] UI scale: "' .. tostring(args[2]) .. '" is not a size. Try /dl uiscale 80 (60 to 150), or /dl uiscale reset.');
                return;
            end
            sc.set(v);
            sf.saveUiFlags();          -- persist; command wins over the on-disk value
        end
        if not sc.supported() then
            print('[dlac] UI scale ' .. sc.label(sc.saved()) .. ' is saved, but this Ashita cannot resize the font per addon -- dlac draws at 100% here.');
        else
            print('[dlac] UI scale ' .. sc.label(sc.saved()) .. '.  (/dl uiscale 60-150, or /dl uiscale reset)');
        end
        return;
    end

    if sub == 'repair' then
        local n = sf.repairGear();
        if n == 0 then print('[dlac] gear data check finished. Any repair errors are shown in chat.'); end
        return;
    end

    if sub == 'metrics' then        -- imgui metrics window: names the window under the
                                    -- mouse ("Internal state" section) -- the tool for
                                    -- hunting invisible click-eating overlays
        ui.showMetrics = not (ui.showMetrics == true);
        ui.metricsOpen = { true };
        print('[dlac] imgui metrics ' .. (ui.showMetrics and 'ON -- hover the dead spot and read "HoveredWindow" under Internal state.' or 'OFF.'));
        return;
    end

    if sub == 'sync' then          -- manual one-shot: scan + import new gear now
        local n = sf.doSync();
        print(string.format('[dlac] sync: %s', (n > 0) and ('added ' .. n .. ' new item(s) to gear.lua.') or 'nothing new.'));
        return;
    end
    if sub == 'autosync' then       -- toggle the on-job-change auto-sync
        if     args[2] == 'off' then sf.flags.autosync = false;
        elseif args[2] == 'on'  then sf.flags.autosync = true; end
        sf.saveUiFlags();              -- persist; command wins over the on-disk value
        print('[dlac] auto-sync ' .. (sf.flags.autosync and 'ON' or 'OFF')
            .. ' -- indexes new gear on pickup, login and job change.  (/dl autosync on|off)');
        return;
    end
    if sub == 'view_ids' then       -- append item id + model id to every equipment tooltip
        if     args[2] == 'off' then sf.flags.viewids = false;
        elseif args[2] == 'on'  then sf.flags.viewids = true;
        else                         sf.flags.viewids = not sf.flags.viewids; end
        sf.saveUiFlags();              -- persist; command wins over the on-disk value
        print('[dlac] view_ids ' .. (sf.flags.viewids
            and 'ON -- hover any equipment: the tooltip now ends with its item id and its model id (the model is what a lockstyle shows).'
            or  'OFF -- ids hidden again.  (/dl view_ids on)'));
        return;
    end
    if sub == 'autobuildimport' then   -- re-solve an imported job's weighted sets, or land it verbatim
        if     args[2] == 'off' then sf.flags.autobuildimport = false;
        elseif args[2] == 'on'  then sf.flags.autobuildimport = true;
        else                         sf.flags.autobuildimport = (sf.flags.autobuildimport == false); end
        sf.saveUiFlags();              -- persist; command wins over the on-disk value
        print('[dlac] auto-build on import ' .. ((sf.flags.autobuildimport ~= false)
            and 'ON -- importing a job with stat weights rebuilds its sets from YOUR gear straight away.'
            or  'OFF -- an import lands exactly as exported; use Auto-Build All on the Sets tab when you want the re-solve.  (/dl autobuildimport on)'));
        return;
    end
    if sub == 'gearwarn' then       -- the trigger-gear audit's automatic chat report
        if     args[2] == 'off' then sf.flags.gearwarn = false;
        elseif args[2] == 'on'  then sf.flags.gearwarn = true;
        else                         sf.flags.gearwarn = (sf.flags.gearwarn == false); end
        sf.saveUiFlags();              -- persist; command wins over the on-disk value
        -- Turning it back ON re-arms the once-per-job gate, so you hear it on
        -- THIS job instead of waiting for the next job change to prove it works.
        if sf.flags.gearwarn then pcall(function() require("dlac\\gear\\gearcheck").rearm(); end); end
        print('[dlac] gear warnings ' .. (sf.flags.gearwarn
            and 'ON -- once per main job, dlac names any trigger-referenced gear that is not in an equippable bag.'
            or  'OFF -- no automatic warnings; /dl gearcheck and the Triggers tab still answer on demand.  (/dl gearwarn on)'));
        return;
    end
    if sub == 'buildstored' then    -- may Auto-build plan around gear parked in storage?
        if     args[2] == 'off' then sf.flags.buildstored = false;
        elseif args[2] == 'on'  then sf.flags.buildstored = true;
        else                         sf.flags.buildstored = (sf.flags.buildstored == false); end
        sf.saveUiFlags();              -- persist; command wins over the on-disk value
        print('[dlac] auto-build with stored gear ' .. ((sf.flags.buildstored ~= false)
            and 'ON -- Auto-build picks from everything you own, wherever it sits; a piece still in storage shows red until you retrieve it.'
            or  'OFF -- Auto-build only offers gear you could equip now: Inventory and your Mog Wardrobes.  (/dl buildstored on)'));
        return;
    end
    if sub == 'debug' then          -- reveal/hide the dev-only Scan/Stage/Commit/Augs buttons
        if     args[2] == 'off' then sf.flags.debug = false;
        elseif args[2] == 'on'  then sf.flags.debug = true;
        else                          sf.flags.debug = not sf.flags.debug; end
        sf.saveUiFlags();              -- persist; command wins over the on-disk value
        print('[dlac] debug ' .. (sf.flags.debug and 'ON -- Scan/Stage/Commit/Augs buttons shown.'
            or 'OFF -- header tidied; auto-sync keeps gear.lua current.  (/dl debug on)'));
        return;
    end

    -- sub == 'ui'
    local mode = args[2];
    if mode == 'on' or mode == 'show' then
        M.visible = true;
    elseif mode == 'off' or mode == 'hide' then
        M.visible = false;
    else
        M.visible = not M.visible;
    end

    -- No routine chat line on toggle (inform by printing as little as
    -- possible) -- the window appearing/disappearing IS the feedback. Only
    -- the can't-show failure case still speaks.
    if M.visible and not has.imgui then
        print('[dlac] gear UI: imgui is unavailable in this context; nothing to show.');
    end
end);

-- ---------------------------------------------------------------------------
-- Cleanup on addon unload: drop our callbacks and free the icon textures.
-- ---------------------------------------------------------------------------
ashita.events.register('unload', 'dlac-gearui-unload', function()
    pcall(function() ashita.events.unregister('d3d_present', 'dlac-gearui-render'); end);
    pcall(function() ashita.events.unregister('command', 'dlac-ui'); end);
    pcall(function() ashita.events.unregister('packet_in', 'dlac-gearui-invdirty'); end);
    pcall(icons.release);
end);

return M;
