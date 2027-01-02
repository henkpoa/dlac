-- Headless smoke-load of the UI chunk: gearui + uihost + itemicons + equippedui
-- (+ every module they pull in). Run from the dlac addon root:
--     lua tests\smoke_ui.lua
--
-- This is a LOAD test, not a render test: it catches the two failure classes
-- imgui-less CI can catch --
--   1. the LuaJIT/Lua 200-local-per-chunk cap (a load-time crash no parser warns
--      about; gearui used to sit at exactly 200/200), and
--   2. load-order breakage in the uihost registry (services provided after a
--      module captured them, tabs missing or out of order).
-- Render paths still need an in-game check (imgui is nil here by design).

-- ---------------------------------------------------------------------------
-- environment stubs (the run_tests.lua pattern; must exist BEFORE any require)
-- ---------------------------------------------------------------------------
-- Resolve require('dlac\\ui\\X') to .\ui\X.lua regardless of where the checkout lives
-- (a plain '..\?.lua' path only works when the repo sits at Ashita\addons\dlac --
-- it broke in a git-worktree verification run). The '\' -> '/' swap keeps the folder-
-- qualified module names loadable off Windows too, where '\' is not a separator.
table.insert(package.searchers or package.loaders, 1, function(name)
    local rel = name:match('^dlac\\(.+)$');
    if rel == nil then return nil; end
    local chunk = loadfile((rel:gsub('\\', '/')) .. '.lua');
    if chunk == nil then return nil; end
    return chunk;
end);

-- THE SERVER SEAM (ADR 0035), armed exactly as the live boot arms it: mounts
-- the active pack's data files into the virtual dlac\data\ namespace, so a
-- require('dlac\\data\\gearsets') below reaches servers\cexi\data\ through
-- the same searcher. This smoke suite therefore exercises the REAL mount.
-- The choice is EXPLICIT (the repo ships several packs; this suite is the
-- CEXI baseline -- pack_lint.lua is the per-pack gate).
do
    local __sp = require('dlac\\gear\\serverpack');
    __sp._configLoader = function() return { server = 'cexi' }; end;
    __sp.init();
end

-- The event stub RECORDS handlers rather than dropping them: floatgear's shift
-- tracking is a 'key' (WNDPROC) handler, and section 6 drives it directly -- the
-- transition-bit test in there is easy to get backwards and worth exercising.
local HANDLERS = {};
ashita = {
    events = {
        register = function(evt, name, fn)
            HANDLERS[evt] = HANDLERS[evt] or {};
            HANDLERS[evt][name] = fn;
        end,
        unregister = function(evt, name)
            if HANDLERS[evt] ~= nil then HANDLERS[evt][name] = nil; end
        end,
    },
};
gData = { GetPlayer = function() return nil; end };
AshitaCore = nil;                                        -- every load-time touch must be guarded

-- LuaJIT 'bit' shim for plain Lua 5.3+ (gearui hard-requires it)
package.loaded['bit'] = {
    band   = function(a, b) return a & b; end,
    bor    = function(a, b) return a | b; end,
    bxor   = function(a, b) return a ~ b; end,
    bnot   = function(a) return ~a; end,
    lshift = function(a, n) return a << n; end,
    rshift = function(a, n) return a >> n; end,
    arshift= function(a, n) return a >> n; end,
};

local failures, count = {}, 0;
local function check(name, got, want)
    count = count + 1;
    if got ~= want then
        failures[#failures + 1] = string.format('%s: got %s, want %s', name, tostring(got), tostring(want));
    end
end

-- ---------------------------------------------------------------------------
-- 1. the whole UI chunk must LOAD headlessly
-- ---------------------------------------------------------------------------
local ok, gearui = pcall(require, 'dlac\\ui\\gearui');
check('S1 gearui loads headless', ok, true);
if not ok then
    print('gearui load error: ' .. tostring(gearui));
    print(string.format('FAIL -- %d of %d checks failed', #failures, count));
    os.exit(1);
end
check('S2 gearui returns module table', type(gearui), 'table');

-- ---------------------------------------------------------------------------
-- 2. uihost registry: every tab present, in the canonical order
-- ---------------------------------------------------------------------------
local host = require('dlac\\ui\\uihost');
check('S3 equipped module registered', host.get('equipped') ~= nil, true);
check('S4 sets module registered',     host.get('sets') ~= nil, true);
check('S5 triggers module registered', host.get('triggers') ~= nil, true);
-- Groups is a SECTION inside the Triggers tab (under Modes), not a standalone tab:
-- no 'groups' host module, but triggersui exposes the section renderer.
check('S5b groups is a Triggers section, not a tab',
    host.get('groups') == nil and type(require('dlac\\ui\\triggersui').renderGroups) == 'function', true);
-- G4 (issue #30): the Import Lua Table(s) transform resolves under the addon require shim (the
-- same path triggersui uses) and parses a pasted table headlessly.
do
    local giok, gi = pcall(require, 'dlac\\gear\\groupimport');
    check('S5c groupimport resolves via require shim', giok and type(gi.parse), 'function');
    if giok then
        local g = gi.parse("STR_VIT = T{'Quad. Continuum', }");
        check('S5d groupimport parses a pasted table', type(g) == 'table' and g.STR_VIT and g.STR_VIT[1], 'Quad. Continuum');
    end
end
-- Blueprints (issue #65, slice 1): like Groups, a SECTION inside the Triggers tab, NOT a
-- standalone uihost tab -- no 'blueprints' host module; triggersui exposes the renderer.
check('S5e blueprints is a Triggers section, not a tab',
    host.get('blueprints') == nil and type(require('dlac\\ui\\triggersui').renderBlueprints) == 'function', true);
-- The pure core resolves under the addon require shim (the same path triggersui uses) and
-- runs headless: capture a rule, stamp it into a job's data, round-trip the library text.
do
    local bpok, bpm = pcall(require, 'dlac\\gear\\blueprintsmodel');
    check('S5f blueprintsmodel resolves via require shim', bpok and type(bpm.stamp), 'function');
    if bpok then
        local lib = {};
        bpm.add(lib, 'Midcast', { when = {}, whenAny = { { buff = 'Sleep' }, { buff = 'Lullaby' } },
                                  equip = { Ear1 = 'Toxic Earring' } });
        local out = bpm.stamp(lib[1], { Default = {} });
        check('S5g stamp lands the rule in its handler', out.Midcast[1].equip.Ear1, 'Toxic Earring');
        local lib2 = bpm.parse(bpm.serialize(lib));
        check('S5h library text round-trips', lib2 and lib2[1].name, 'Sleep or Lullaby');
        -- Slice 2 (issue #66): the text-sharing seams the Blueprints section draws -- View text
        -- (one-entry blob) and the paste-import live preview (parse + classify).
        check('S5i View text serializes one entry',
            type(bpm.serializeOne) == 'function' and bpm.serializeOne(lib[1]):find('blueprints = {', 1, true) ~= nil, true);
        local prev = bpm.previewImport(bpm.serialize(lib), {});
        check('S5j import preview lists entries before commit', prev and #prev.entries, 1);
        check('S5k import preview classifies against the library', prev and #prev.created, 1);
    end
end

local labels = {};
for _, name in ipairs({ 'equipped', 'sets', 'triggers', 'automations', 'groups', 'jobhelpers' }) do
    local m = host.get(name);
    if m ~= nil and type(m.tabs) == 'table' then
        for _, t in ipairs(m.tabs) do labels[#labels + 1] = t.label; end
    end
end
check('S6 tab count', #labels, 5);
check('S7 tab order 1', labels[1], 'Equipped');
check('S8 tab order 2', labels[2], 'All Equipment');
check('S9 tab order 3', labels[3], 'Sets');
check('S10 tab order 4', labels[4], 'Triggers');
check('S10b tab order 5 (Gear Helpers right of Triggers)', labels[5], 'Gear Helpers');
-- Job Helpers (issue #137): NO tab while zero modules are loaded. The loader
-- has not run here, so jobhelpersui never registered -- the acceptance case.
check('S10c Job Helpers tab ABSENT with zero modules', host.get('jobhelpers') == nil, true);

-- every registered tab render must be callable
for i, l in ipairs(labels) do
    local found = false;
    for _, name in ipairs({ 'equipped', 'sets', 'triggers', 'automations', 'groups', 'jobhelpers' }) do
        local m = host.get(name);
        if m ~= nil then
            for _, t in ipairs(m.tabs or {}) do
                if t.label == l and type(t.render) == 'function' then found = true; end
            end
        end
    end
    check('S11.' .. i .. ' tab "' .. l .. '" render is a function', found, true);
end

-- the sets module also carries the floating Stat-weights window
local setsMod = host.get('sets');
check('S13 weights window registered', setsMod ~= nil and type(setsMod.window) == 'table'
    and type(setsMod.window.render) == 'function', true);

-- The floating equipment window (floatgear). gearui requires it inside a pcall
-- that only PRINTS on failure, so without these checks a broken module would sail
-- through the whole suite as a silent no-op window.
--
-- It is deliberately NOT a uihost `window`: those render inside drawWindow, which
-- returns early when the main box is shut, and this window's whole purpose is to
-- stay up while you play. It renders from gearui's d3d_present instead (the
-- lockstyle pattern), so what must hold is that requiring it yields a render fn.
-- (S30+ -- the lockstyle section below already owns S14-S16)
local fgOk, fgMod = pcall(require, 'dlac\\ui\\floatgear');
check('S30 floatgear loads headless', fgOk, true);
check('S31 floatgear exposes render', fgOk and type(fgMod.render) == 'function', true);
check('S32 floatgear registers NO uihost window (it must outlive the main box)',
    host.get('floatgear'), nil);
-- the submenu probe must resolve to a boolean at load, never nil/error: it decides
-- cascade vs drill-down (BeginMenu itself is field-confirmed working, 07-15)
check('S33 floatgear probed the BeginMenu binding', type(fgMod.hasMenu), 'boolean');

-- Scale clamp. uiflags.lua is a plain Lua file a player can hand-edit, and the
-- loader stores gfscale RAW -- so scale() is the only thing standing between a
-- typo'd 0 and a window with no way back through the GUI.
check('S34 floatgear publishes itself for the size slider',
    host.services.floatgear ~= nil, true);
check('S35 default scale is 1.0 (matches the Equipped tab box size)', fgMod.scale(), 1.0);
host.services.ui._gfScale = 0;
check('S36 a zero scale clamps to the minimum', fgMod.scale(), fgMod.SCALE_MIN);
host.services.ui._gfScale = -5;
check('S37 a negative scale clamps to the minimum', fgMod.scale(), fgMod.SCALE_MIN);
host.services.ui._gfScale = 99;
check('S38 an absurd scale clamps to the maximum', fgMod.scale(), fgMod.SCALE_MAX);
host.services.ui._gfScale = 'wat';
check('S39 a non-number scale falls back to 1.0', fgMod.scale(), 1.0);
host.services.ui._gfScale = 1.75;
check('S40 an in-range scale passes through', fgMod.scale(), 1.75);
host.services.ui._gfScale = nil;

-- ---------------------------------------------------------------------------
-- 2b. The Wishlist (wishlistui, ADR 0026). Same contract as floatgear: gearui
--     requires it in a pcall that only PRINTS, and it is NOT a uihost window
--     (the Menu opens it and it stays up when the main box shuts). It also owns
--     the item context-menu BODY that equippedui's All Equipment right-click
--     draws, so a load failure would silently cost that menu too.
-- ---------------------------------------------------------------------------
local wlOk, wlMod = pcall(require, 'dlac\\ui\\wishlistui');
check('S60 wishlistui loads headless', wlOk, true);
check('S61 exposes render',            wlOk and type(wlMod.render) == 'function', true);
check('S62 exposes the shared item menu body',
    wlOk and type(wlMod.renderItemMenu) == 'function', true);
check('S63 exposes open/close/toggle',
    wlOk and type(wlMod.open) == 'function' and type(wlMod.close) == 'function'
        and type(wlMod.toggle) == 'function', true);
check('S64 registers NO uihost window (it must outlive the main box)',
    host.get('wishlist'), nil);
check('S65 starts hidden',             wlMod.visible, false);
check('S66 toggle flips it',           (function() wlMod.toggle(); local v = wlMod.visible; wlMod.close(); return v; end)(), true);
-- render must be a no-op without imgui rather than a crash (imgui is nil here).
check('S67 render is inert headless',  pcall(wlMod.render), true);
check('S68 the item menu is inert headless', pcall(wlMod.renderItemMenu, { Id = 1, Name = 'X' }, 'WHM'), true);

-- entryName: a set list element arrives in three shapes once the file has run.
check('S69 bare string element',   wlMod._entryName('Dalmatica'), 'Dalmatica');
check('S70 resolved record element', wlMod._entryName({ Name = 'Dalmatica', Level = 71 }), 'Dalmatica');
check('S71 wrapper around a record',
    wlMod._entryName({ gear = { Name = 'Dalmatica' }, minLevel = 10 }), 'Dalmatica');
check('S72 wrapper around a string',
    wlMod._entryName({ gear = 'Dalmatica', maxLevel = 50 }), 'Dalmatica');
check('S73 unrecognized element',  wlMod._entryName(42), nil);

-- The FACT half: membership is read from the set, and normalized on both sides
-- so the catalog's apostrophe-less spelling matches a set that has one.
wlMod._setDyn({ WHM = {
    Idle = { Body = { { Name = "Arhat's Gi" } }, Ring1 = { 'Rajas Ring' } },
    TP   = { Body = { 'Something Else' } },
} });
check('S74 finds the slot it sits in', wlMod.whereInSet('WHM', 'Idle', "Arhat's Gi"), 'Body');
check('S75 apostrophe-blind match',    wlMod.whereInSet('WHM', 'Idle', 'Arhats Gi'), 'Body');
check('S76 absent from the set',       wlMod.whereInSet('WHM', 'TP', 'Arhats Gi'), nil);
check('S77 unknown set',               wlMod.whereInSet('WHM', 'Nope', 'Arhats Gi'), nil);
check('S78 unknown job',               wlMod.whereInSet('BLM', 'Idle', 'Arhats Gi'), nil);
check('S79 jobs with sets listed',     #wlMod.jobsWithSets() >= 1, true);
check('S80 set names sorted',          table.concat(wlMod.setNames('WHM'), ','), 'Idle,TP');

-- linkFacts pairs each stored INTENTION with the live fact; they may disagree,
-- and a link naming a set that no longer exists says so rather than reading as
-- "not added yet".
local lf = wlMod.linkFacts({ name = 'Arhats Gi', links = {
    { job = 'WHM', set = 'Idle' }, { job = 'WHM', set = 'TP' },
    { job = 'WHM', set = 'Gone' }, { job = 'RDM' },
} });
check('S81 four facts back',        #lf, 4);
check('S82 in-set link resolved',   lf[1].inSlot, 'Body');
check('S83 linked-but-absent',      lf[2].inSlot, nil);
check('S84 ...and is not "gone"',   lf[2].gone, false);
check('S85 vanished set flagged',   lf[3].gone, true);
check('S86 job-only carries no set', lf[4].set, nil);

-- slotsFor rebuilds setmanager's ordered slots array, and appending puts the new
-- name in the right slot without disturbing the rest. EQUIP_SLOTS order, and a
-- slot the equipment model does not know is CARRIED, never dropped.
wlMod._setDyn({ WHM = { Idle = {
    Body  = { 'A' }, Ring1 = { 'B' }, Main = { 'C' }, Weird = { 'D' },
} } });
local sl = wlMod._slotsFor('WHM', 'Idle');
check('S87 four slots rebuilt', #sl, 4);
check('S88 Main comes first (EQUIP_SLOTS order)', sl[1].name, 'Main');
check('S89 unknown slot carried, last',
    sl[#sl].name, 'Weird');
local sl2 = wlMod._slotsFor('WHM', 'Idle', 'Body', 'Dalmatica');
check('S90 append lands in Body', (function()
    for _, s in ipairs(sl2) do
        if s.name == 'Body' then return #s.items == 2 and s.items[2].path == '"Dalmatica"'; end
    end
    return false;
end)(), true);
local sl3 = wlMod._slotsFor('WHM', 'Idle', 'Legs', 'New Pants');
check('S91 append can create a slot, in model order', (function()
    local names = {};
    for _, s in ipairs(sl3) do names[#names + 1] = s.name; end
    -- Legs sits after Ring1 and before the unknown tail in EQUIP_SLOTS order
    return table.concat(names, ',') == 'Main,Body,Ring1,Legs,Weird';
end)(), true);
check('S92 unknown set returns nil', wlMod._slotsFor('WHM', 'Nope'), nil);

-- The slot guard. A record whose Slot never resolved ('?') must never reach the
-- set file: it would parse, commit, and be ignored by everything forever.
check('S92a a real slot is valid',   wlMod._validSlot('Ring1'), true);
check('S92b Ring is NOT a set slot', wlMod._validSlot('Ring'),  false);   -- gear-model key
check('S92c unresolved slot refused',wlMod._validSlot('?'),     false);
check('S92d nil refused',            wlMod._validSlot(nil),     false);
check('S92e applyToSet refuses a bogus slot',
    select(1, wlMod.applyToSet({ id = 1, name = 'X' }, 'WHM', 'Idle', '?')), false);

-- Column widths are MEASURED, not hardcoded. First field report on this window
-- was "SAM / Tp_Default" printing straight through the status text beside it,
-- from a fixed SameLine(140). The label and the column that holds it must be
-- computed from the same string, and the column must grow with it.
check('S92f link label, job+set',  wlMod._linkLabel({ job = 'SAM', set = 'Tp_Default' }), 'SAM / Tp_Default');
check('S92g link label, job only', wlMod._linkLabel({ job = 'RDM' }), 'RDM');
check('S92h empty set reads as job-only', wlMod._linkLabel({ job = 'RDM', set = '' }), 'RDM');
local wideW  = wlMod._linkColW({ { job = 'SAM', set = 'Tp_Default' } });
local shortW = wlMod._linkColW({ { job = 'WHM' } });
check('S92i a long label widens the column past the old fixed 140', wideW > 140, true);
check('S92j ...and past a short one',      wideW > shortW, true);
check('S92k short labels keep the floor',  shortW, 180);
-- Field round 2 (Henrik): "twice the space... so we can handle longer set names".
-- The column must leave room for a name it has NOT been shown yet, so it clears
-- its own label by a wide margin rather than merely fitting it.
check('S92l the column DOUBLES its own label',
    wideW >= (#'SAM / Tp_Default' * 10) * 2, true);
check('S92m ...and is capped so buttons stay on screen',
    wlMod._linkColW({ { job = 'SAM', set = string.rep('x', 90) } }), 360);

-- Display order: owned first (the piece that just landed is what you came for),
-- then equipment-model slot order, then name.
local rows = wlMod._sortRows({
    { entry = { name = 'Zeta' },  own = false, slot = 'Body' },
    { entry = { name = 'Alpha' }, own = false, slot = 'Main' },
    { entry = { name = 'Beta' },  own = true,  slot = 'Feet' },
    { entry = { name = 'Aardvark' }, own = false, slot = 'Body' },
});
check('S93 owned sorts first',   rows[1].entry.name, 'Beta');
check('S94 then by slot order',  rows[2].entry.name, 'Alpha');
check('S95 then by name',        rows[3].entry.name, 'Aardvark');
wlMod._setDyn({});

-- ---------------------------------------------------------------------------
-- 3. services contract: what equippedui (and future modules) capture at load
-- ---------------------------------------------------------------------------
local S = host.services;
for _, k in ipairs({
    'ui', 'COL', 'EQUIP_SLOTS', 'GEAR_OF', 'SLOT_ORDER', 'SLOT_TREE_ORDER', 'CAT_ORDER',
    'effStats', 'isUsable', 'lookupById', 'lookupByName', 'displayName',
    'buildOwned', 'buildAllEquip', 'ownedAugMap',
    'candidatesForSlot', 'subCandidatePool', 'subFilter', 'sortForDisplay',
    'parseSearch', 'itemSearchMatch',
    'getEquippedId', 'equipToSlot', 'engineLocks', 'lacSlot', 'lockMirrorDirty',
    'wornSetTotals', 'renderStatsPanel', 'renderSlotGrid', 'renderSortCombo',
    'renderItemTooltip', 'setLabelOf',
    -- ADR 0021. Needed here and not only in NKU*: those checks install their OWN
    -- stubs onto host.services, so deleting these three from gearui's provide{}
    -- would leave both suites green while the Equipped tab's Naked switch (which
    -- guards on S.engineNaked ~= nil) silently vanished.
    'engineNaked', 'setEngineNaked', 'isNative',
    -- ADR 0022, same reasoning one row down: the Equipped tab's Lock gear switch
    -- and its LOCKED readout both guard on S.engineHeld ~= nil, so dropping it
    -- from gearui's provide{} would make them vanish in silence.
    'engineHeld',
    -- The locked-slot cross (2026-08-06). Both the Equipped tab and the floating
    -- bar hand the grid a crossOf hook and answer it from `encumbered`, and all
    -- of it lives on the render path inside a pcall -- an absent service would
    -- cost the cross in silence.
    'encumbered', 'ENCUMBERED_NOTE', 'drawSlotCross', 'crossGeom',
}) do
    check('S12 service ' .. k, S[k] ~= nil, true);
end

-- The service reads through equipengine -- the wiring both surfaces stub away
-- when they check their own hooks, so it is proven exactly once, here. Pinning
-- it to a stub also keeps the rest of the suite off whatever the real engine's
-- sixteen booleans happen to hold.
package.loaded['dlac\\feature\\equipengine'] = {
    isEncumbered = function(idx) return idx == 9; end,
};
check('S12e the encumbrance service reads through equipengine',
    S.encumbered(9) == true and S.encumbered(0) == false, true);

-- The X's arithmetic across the whole size slider (floatgear clamps scale to
-- 0.5..3.0 against a 40px box, so 20..120). Two ways it could be wrong and
-- neither would throw: a stroke that rounds to zero at the small end, and an
-- inset that meets in the middle and draws a dot instead of a cross.
for _, b in ipairs({ 12, 20, 40, 60, 120 }) do
    local m, w, box = S.crossGeom(b);
    check('S12x' .. b .. ' cross stays a cross', (m >= 1 and w >= 2 and m * 2 < box), true);
end
check('S12x default box is the tab\'s 40', select(3, S.crossGeom(nil)), 40);
check('S12x a sub-floor box clamps like the grid does', select(3, S.crossGeom(4)), 12);

-- ---------------------------------------------------------------------------
-- 4. lockstyle look preview: model-id resolution through the FULL live chain
--    (owned rec -> gearui catalogById -> flattenGear record -> catalog Model).
--    This is not a unit test on purpose: the field bug that blanked the preview
--    hid in flattenGear's record construction, which every unit-level test
--    bypassed. Uses the REAL repo catalog gearui just loaded.
-- ---------------------------------------------------------------------------
local lockstyle = require('dlac\\feature\\lockstyle');
check('S14 lockstyle _modelOf seam', type(lockstyle._modelOf), 'function');
-- an "owned" record the way gear.lua carries it: Name + Id, NO Model of its own
package.loaded['dlac\\gear'].NameToObject['Acantha Shavers'] =
    { Name = 'Acantha Shavers', Id = 18761 };
check('S15 owned item resolves a model via the catalog by Id',
    lockstyle._modelOf('Acantha Shavers'), 509);
check('S16 unknown item resolves to nil, no error', lockstyle._modelOf('No Such Thing'), nil);

-- ---------------------------------------------------------------------------
-- 4b. Reserved slots (RSlot) in the GUI, through the FULL live chain: the REAL
--     catalog -> gearimport.rslotFor -> dispatch.reservedDrops, called exactly
--     the way renderSetBuilder calls it. Same reasoning as S14-16 -- gearui runs
--     this inside a pcall on the render path, so a mis-referenced upvalue would
--     not crash: the builder would just quietly stop warning, which is the one
--     failure mode nobody would ever notice by playing.
--
--     Field cases, all four confirmed against the server's item_equipment.rslot:
--     Vermillion Cloak (Body) takes Head, Decennial Coat (Body) takes Hands,
--     Kupo Suit (Body) takes Legs, Decennial Hose (Legs) takes Feet.
-- ---------------------------------------------------------------------------
S.buildAllEquip();
check('S16a rsv service provided', type(S.rsv) == 'table' and type(S.rsv.dropsIn), 'function');

check('S16b Vermillion Cloak reserves Head', S.rsv.byName('Vermillion Cloak'), 16);
check('S16c Decennial Coat reserves Hands',  S.rsv.byName('Decennial Coat'), 64);
check('S16d Kupo Suit reserves Legs',        S.rsv.byName('Kupo Suit'), 128);
check('S16e Decennial Hose reserves Feet',   S.rsv.byName('Decennial Hose'), 256);
check('S16f an ordinary piece reserves nothing', S.rsv.byName('Silver Hairpin'), 0);
check('S16g an unknown name reserves nothing',   S.rsv.byName('No Such Thing'), 0);

-- the names the tooltip prints, resolved through dispatch (not a local copy)
check('S16h mask -> slot name',  S.rsv.text(16), 'Head');
check('S16i no reservation -> nil, so no line is drawn', S.rsv.text(0), nil);

-- and the builder's own call shape: pick(label) -> item name, drops keyed by slot.
local function drives(plan)
    return S.rsv.dropsIn(function(label) return plan[label]; end) or {};
end
check('S16j the reported bug: Cloak + hat -> Head is dropped',
    drives({ Body = 'Vermillion Cloak', Head = 'Silver Hairpin' }).Head, 'Vermillion Cloak');
check('S16k ... and the reserver itself still equips',
    drives({ Body = 'Vermillion Cloak', Head = 'Silver Hairpin' }).Body, nil);
check('S16l Decennial Coat takes the Hands piece',
    drives({ Body = 'Decennial Coat', Hands = 'Cotton Gloves' }).Hands, 'Decennial Coat');
check('S16m Kupo Suit takes the Legs piece',
    drives({ Body = 'Kupo Suit', Legs = 'Leather Trousers' }).Legs, 'Kupo Suit');
check('S16n Decennial Hose takes the Feet piece',
    drives({ Legs = 'Decennial Hose', Feet = 'Bronze Leggings' }).Feet, 'Decennial Hose');
-- an EMPTY reserved slot is not a conflict: nothing is being taken away.
check('S16o Cloak with no hat -> nothing to report',
    next(drives({ Body = 'Vermillion Cloak' })), nil);
check('S16p an ordinary set -> nothing to report',
    next(drives({ Head = 'Silver Hairpin', Hands = 'Cotton Gloves' })), nil);

-- ---------------------------------------------------------------------------
-- 4c. AVAILABILITY in the preview (2026-08-01, Henrik's report: the Sets tab
--     highlighted a Minstrel's Coat sitting in his Mog Locker as the chosen
--     piece while the engine was wearing the Royal Cloak below it -- and the
--     highlight colour hid the red that would have explained it).
--
--     Here for exactly the reason 4b is: this refusal runs on the RENDER path
--     inside a pcall, so getting it wrong does not crash a frame -- the panel
--     simply goes back to highlighting the unwearable piece, which is invisible
--     unless you already suspect it. The whole live chain is driven:
--     ownedcache's split seam -> gearui avail.have -> arbiter.availPick -> the
--     editor's own working entry.
-- ---------------------------------------------------------------------------
(function()
    local oc = package.loaded['dlac\\gear\\ownedcache'];
    check('S16q availability service provided', type(S.avail) == 'table' and type(S.avail.have), 'function');
    check('S16r worn-pick service provided', type(S.wornByLevel), 'function');
    if type(oc) ~= 'table' or type(oc.resetCache) ~= 'function' or type(S.wornByLevel) ~= 'function' then
        return;
    end
    local function setBags(availMap, totalMap)
        oc._splitOverride = { avail = availMap, total = totalMap or availMap, where = {} };
        oc.resetCache();
    end

    local A = S.lookupByName('Vermillion Cloak');
    local B = S.lookupByName('Kupo Suit');
    check('S16s the fixture records resolve',
        type(A) == 'table' and A.Id ~= nil and type(B) == 'table' and B.Id ~= nil, true);
    if type(A) ~= 'table' or type(B) ~= 'table' then oc._splitOverride = nil; oc.resetCache(); return; end

    -- The editor's working-model shape: one entry per row, rec + its rules.
    local list = { { rec = A }, { rec = B } };

    -- Everything held: the ladder head wins, exactly as before this existed.
    setBags({ [A.Id] = 1, [B.Id] = 1 });
    local head = S.wornByLevel(list, 75, 'Body');
    check('S16t with everything in your bags the ladder head is the pick', head ~= nil, true);

    -- Self-calibrating: whichever entry the comparator chose is the one we park,
    -- so this pins the BEHAVIOUR and never a level fact that could drift with
    -- the catalog.
    local parked = (head == list[1]) and A or B;
    local kept   = (head == list[1]) and B or A;
    local other  = (head == list[1]) and list[2] or list[1];
    setBags({ [kept.Id] = 1 }, { [A.Id] = 1, [B.Id] = 1 });
    check('S16u a piece owned but not in an equippable bag is refused',
        S.avail.have(parked.Name), false);
    check('S16v ...and the one still in your bags is not', S.avail.have(kept.Name), true);
    check('S16w THE BUG: the pick moves off the parked piece to the rung below it',
        S.wornByLevel(list, 75, 'Body'), other);

    -- Every rung parked -> no pick at all. The honest answer, and what the
    -- engine does with that slot too: it leaves it alone and keeps what is worn.
    -- (A bag map holding something UNRELATED, not an empty one -- empty is the
    -- not-ready leg below, which must never refuse.)
    setBags({ [999999] = 1 }, { [A.Id] = 1, [B.Id] = 1 });
    check('S16x a fully parked ladder picks nothing', S.wornByLevel(list, 75, 'Body'), nil);

    -- The fail-open legs. These are the ones that would blank a whole panel at
    -- char select / mid-zone if they ever flipped.
    setBags({}, {});
    check('S16y an EMPTY bag map never refuses (the scan beat the inventory)',
        S.avail.have(A.Name), nil);
    setBags({ [A.Id] = 1 });
    check('S16z a dlac: marker is never refused -- it resolves at equip time',
        S.avail.have('dlac:AutoStaff'), nil);
    check('S16z2 nor is a name with no record', S.avail.have('No Such Thing At All'), nil);
    check('S16z3 nor the remove literal', S.avail.have('remove'), nil);

    oc._splitOverride = nil;
    oc.resetCache();
end)();

-- ...and the SAME resolver wired into the optimizer, the way autoBuild wires it
-- (opts.reserves = rsv.maskOf). Henrik's field bug, end to end on real catalog
-- records: under MP + Refresh weights Royal Cloak out-scores Dalmatica alone,
-- and only counting the Head it eats can put Dalmatica back in the set. This
-- runs through gearui's OWN service, so a broken maskOf is a red test here
-- rather than a silently over-scored Cloak in a built set.
(function()
    local optim = require('dlac\\gear\\gearoptim');
    local function rec(nm) return S.lookupByName(nm); end
    local royal, dalma, hat = rec('Royal Cloak'), rec('Dalmatica'), rec('Errant Hat');
    check('S16q the field pieces resolve',
        (royal ~= nil and dalma ~= nil and hat ~= nil), true);
    check('S16r Royal Cloak reserves Head through maskOf', S.rsv.maskOf(royal), 16);
    if royal ~= nil and dalma ~= nil and hat ~= nil then
        -- Weights that reproduce the report: Refresh is the goal, MP the trickle.
        local W = { Refresh = { perUnit = 100 }, MP = { perUnit = 1 } };
        local pools = {
            Body = { { stats = { MP = 20, Refresh = 1 }, ref = royal },
                     { stats = { Refresh = 1 },          ref = dalma } },
            Head = { { stats = { Refresh = 1 },          ref = hat   } },
        };
        local blind = optim.optimizePicks(pools, W);
        local aware = optim.optimizePicks(pools, W, { reserves = S.rsv.maskOf });
        check('S16s reservation-blind picks the Cloak AND a hat', blind.picks.Body, 1);
        check('S16t the wired optimizer picks Dalmatica', aware.picks.Body, 2);
        check('S16u ... and keeps the head it paid for', aware.picks.Head, 1);
    end
end)();

-- ---------------------------------------------------------------------------
-- 5. lockstyle "Show gear I don't own" -- the two wires, through the REAL
--    gearui + REAL catalog. Same reason as S14-16: gearui hands these over
--    inside a pcall that prints NOTHING on failure, so a mis-referenced upvalue
--    would not crash -- the picker would just quietly never leave gear.lua and
--    every catalog row would read as "not owned". That is a silent no-op, which
--    is exactly the class this file exists to catch.
-- ---------------------------------------------------------------------------
check('S17 allEquip is wired: browse-all leaves gear.lua behind',
    #lockstyle._listFor('Body', '', true) > #lockstyle._listFor('Body', ''), true);
check('S18 browse-all still filters by slot', (function()
    for _, r in ipairs(lockstyle._listFor('Body', '', true)) do
        if r.Slot ~= 'Body' then return false; end
    end
    return true;
end)(), true);

-- Henrik's bug, pinned against the REAL shipped catalog (07-15): "you can see
-- hand, leg, feet, head pieces even though you are choosing a body piece."
--
-- CatsEyeXI's item DB carries 259 UNIMPLEMENTED rows -- jobs=0, MId=0, and `slot`
-- left at its default 32, which decodes to Body -- so 258 crossbows/bows/boots
-- landed in the Body bucket. It is fixed in BOTH layers, and both are tested
-- because they fail independently:
--   * DATA (S21): apicrawl.py now skips stub rows, so catalog.lua ships clean.
--     A re-crawl with an older apicrawl would silently put them back.
--   * PICKER (S22/S23): the look filter refuses modelless rows regardless. This
--     layer must hold even on a dirty catalog, and it also covers the 15 REAL
--     body items that have no model (Hexed gear) -- those legitimately stay in
--     the catalog for their stats but can never be styled.
local allEquip = S.buildAllEquip();
check('S21 DATA: the shipped catalog carries no unimplemented stub rows', (function()
    for _, r in ipairs(allEquip) do
        -- the stub signature: filed under Body, no model. A real modelless Body
        -- item (Hexed gear) is fine -- the giveaways are these known names.
        if r.Name == 'Gletis Crossbow' or r.Name == 'Mpacas Bow'
           or r.Name == 'Amini Bottillons +2' or r.Name == 'Pinaka' then
            return r.Name .. ' (' .. tostring(r.Slot) .. ') -- re-crawl with the current apicrawl.py';
        end
    end
    return true;
end)(), true);

-- Set display labels through the REAL catalog + shipped gearsets (the Salvage
-- field bug, Henrik 07-18: "Ares' Cuirass +4" -- the old first-piece "+N"
-- fallback read as an HQ item). Family labels must survive short-name /
-- possessive drift, +1 families must stay distinct from base, and NO label may
-- ever take the "<piece> +N" form again.
check('S41 base Salvage family label', S.setLabelOf(3), 'Ares set');
check('S42 +1 family keeps the quality mark', S.setLabelOf(81), 'Ares +1 set');
check('S43 short-name family resolves by majority', S.setLabelOf(78), 'Mdk. +1 set');
check('S44 every set label is a pair or a "... set" -- never an HQ-item shape', (function()
    local gsD = require('dlac\\data\\gearsets');
    for sid in pairs(gsD) do
        local l = S.setLabelOf(sid);
        if not (string.sub(l, -4) == ' set' or string.find(l, ' + ', 1, true) ~= nil) then
            return sid .. ': ' .. l;   -- name the offender
        end
    end
    return true;
end)(), true);

local bodyAll = lockstyle._listFor('Body', '', true);
check('S22 PICKER: every offered Body piece has a look (no no-op picks)', (function()
    for _, r in ipairs(bodyAll) do
        local m = tonumber(r.Model);
        if m == nil or m == 0 then return r.Name; end   -- name, so a failure says WHICH
    end
    return true;
end)(), true);
check('S23 PICKER: nothing the server mis-files under Body is offered', (function()
    for _, r in ipairs(bodyAll) do
        if r.Name == 'Gletis Crossbow' or r.Name == 'Amini Bottillons +2' then return r.Name; end
    end
    return true;
end)(), true);
check('S24 real body pieces survived the clean-up (Amini Caban has a genuine model)', (function()
    for _, r in ipairs(bodyAll) do if r.Name == 'Amini Caban' then return true; end end
    return false;
end)(), true);
check('S25 the Body bucket is still a real library, not gutted', #bodyAll > 1400, true);

-- THE APOSTROPHE BRIDGE, end to end on real data: the catalog spells it
-- "Arhats Gi" (the API drops apostrophes) and gear.lua spells it "Arhat's Gi".
-- Ids agree -- 13795 -- so ownership must be decided by Id, and the picker must
-- store YOUR spelling or the engine cannot resolve the saved set at apply time.
package.loaded['dlac\\gear'].Body = package.loaded['dlac\\gear'].Body or {};
package.loaded['dlac\\gear'].Body.Arhat = { Name = "Arhat's Gi", Id = 13795, Level = 60 };
check('S19 ownedById is wired: a catalog row resolves to YOUR record, by Id',
    (lockstyle._ownedRec({ Name = 'Arhats Gi', Id = 13795 }) or {}).Name, "Arhat's Gi");
check('S20 gear you really do not own stays unowned',
    lockstyle._ownedRec({ Name = 'Royal Cloak', Id = 13796 }), nil);

-- ---------------------------------------------------------------------------
-- 6. IMGUI STACK BALANCE for the floating window (S50+) -- a RENDER test.
--
--    Why this exists: dlac shipped an EXCEPTION_ACCESS_VIOLATION in Present
--    (e85cc43) from one PopStyleVar too many -- a push added without removing an
--    older pop. A style-stack underflow is not a Lua error; it is native UB
--    inside ImGui that no pcall catches and that takes the whole client down.
--    550 green checks could not see it, because nothing here ever rendered.
--
--    So: stub imgui, re-require floatgear so it captures the stub, and drive
--    M.render for real, counting pushes against pops. This does not prove the
--    window LOOKS right -- only that it cannot corrupt ImGui's stacks, which is
--    the failure that costs Henrik a crash instead of a bug report.
-- ---------------------------------------------------------------------------
;(function()
    local depth = { var = 0, col = 0, win = 0, child = 0, popup = 0, menu = 0 };
    local popupOpen = false;
    local function nop() end
    local IM = {};
    for _, n in ipairs({ 'SetNextWindowPos', 'SetNextWindowSize', 'SetNextWindowSizeConstraints',
        'Separator', 'Text', 'TextColored', 'TextWrapped', 'SameLine', 'Dummy', 'Image',
        'PushItemWidth', 'PopItemWidth', 'OpenPopup', 'CloseCurrentPopup', 'SetTooltip',
        'PushID', 'PopID', 'ResetMouseDragDelta', 'SetWindowPos', 'SetCursorScreenPos',
        'Spacing', 'InputText', 'SetScrollHereY', 'PushTextWrapPos', 'PopTextWrapPos' }) do
        IM[n] = nop;
    end
    IM.PushStyleVar   = function() depth.var = depth.var + 1; end
    IM.PopStyleVar    = function(n) depth.var = depth.var - (tonumber(n) or 1); end
    IM.PushStyleColor = function() depth.col = depth.col + 1; end
    IM.PopStyleColor  = function(n) depth.col = depth.col - (tonumber(n) or 1); end
    IM.Begin      = function() depth.win = depth.win + 1; return true; end
    IM['End']     = function() depth.win = depth.win - 1; end
    IM.BeginChild = function() depth.child = depth.child + 1; return true; end
    IM.EndChild   = function() depth.child = depth.child - 1; end
    IM.BeginPopup = function() if popupOpen then depth.popup = depth.popup + 1; end return popupOpen; end
    IM.EndPopup   = function() depth.popup = depth.popup - 1; end
    IM.BeginMenu  = function() return false; end          -- cascade shut: the common frame
    IM.EndMenu    = function() depth.menu = depth.menu - 1; end
    for _, n in ipairs({ 'Button', 'ImageButton', 'SmallButton', 'Selectable', 'MenuItem',
        'Checkbox', 'SliderFloat', 'IsItemHovered', 'IsWindowHovered', 'IsMouseDragging',
        'IsMouseClicked', 'IsItemClicked', 'IsItemActive', 'IsMouseDown', 'IsMouseReleased' }) do
        IM[n] = function() return false; end
    end
    IM.GetIO              = function() return { KeyShift = false }; end
    IM.GetWindowPos       = function() return 10, 20; end
    IM.GetCursorScreenPos = function() return 0, 0; end
    IM.GetItemRectMin     = function() return 0, 0; end
    IM.GetMouseDragDelta  = function() return 0, 0; end
    IM.GetColorU32        = function() return 0; end
    IM.CalcTextSize       = function() return 10, 10; end
    IM.GetContentRegionAvail       = function() return 400, 400; end
    IM.GetTextLineHeightWithSpacing = function() return 14; end
    IM.GetWindowDrawList  = function()
        return { AddCircleFilled = nop, AddRectFilled = nop, AddRect = nop, AddLine = nop };
    end

    package.loaded['imgui'] = IM;
    package.loaded['dlac\\ui\\floatgear'] = nil;
    local ok, fg = pcall(require, 'dlac\\ui\\floatgear');
    check('S50 floatgear re-requires against a stub imgui', ok and type(fg.render), 'function');
    if not ok then return; end

    -- The real gearui services touch AshitaCore / d3d; swap in the few floatgear
    -- reads for fakes. renderSlotGrid stays stubbed on purpose: gearui captured
    -- the REAL (nil) imgui at its own load, so the genuine grid cannot run here --
    -- what is under test is floatgear's OWN balance, which is where the bug was.
    local Sx = host.services;
    local keep = { Sx.getPlayerInfo, Sx.buildAllEquip, Sx.getEquippedId, Sx.lookupById,
                   Sx.displayName, Sx.renderSlotGrid, Sx.candidatesForSlot };
    Sx.getPlayerInfo     = function() return 'WHM', 75; end
    Sx.buildAllEquip     = nop;
    Sx.getEquippedId     = function() return nil; end
    Sx.lookupById        = function() return nil; end
    Sx.displayName       = function() return 'X'; end
    Sx.candidatesForSlot = function() return {}; end
    Sx.renderSlotGrid    = nop;
    Sx.ui._gearFloat = true;

    local function balanced(tag)
        check(tag .. ': style VAR stack balanced',   depth.var, 0);
        check(tag .. ': style COLOR stack balanced', depth.col, 0);
        check(tag .. ': Begin/End balanced',         depth.win, 0);
        check(tag .. ': BeginPopup/EndPopup balanced', depth.popup, 0);
    end

    -- the ordinary frame: window up, menu shut. THIS is the frame that crashed.
    local rok, rerr = pcall(fg.render);
    check('S51 render runs against the stub', rok, true);
    if not rok then print('   render error: ' .. tostring(rerr)); end
    balanced('S52 popup closed');

    -- and the frame with the pin menu open (the popup + its own early returns)
    popupOpen = true;
    local rok2 = pcall(fg.render);
    check('S53 render runs with the pin menu open', rok2, true);
    balanced('S54 popup open');

    -- SHIFT+DRAG. The key read itself is a Win32 GetKeyState call and cannot run
    -- headless, so drive it through fg.shiftHeld -- what these cover is the LATCH
    -- and the click suppression, which is the logic that actually broke.
    local heldShift = false;
    fg.shiftHeld = function() return heldShift; end
    check('S55 floatgear exposes the shift seam', type(fg.shiftHeld), 'function');

    -- THE bug that killed shift+drag for five rounds, guarded white-box because it
    -- cannot be caught behaviourally here (the test stubs renderSlotGrid, so there
    -- is no BeginChild and no child window to be hovered).
    --
    -- The real grid lives in a BeginChild, so ImGui's hovered window is the CHILD
    -- and IsWindowHovered() defaults to an EXACT window match -> false forever.
    -- ChildWindows is the only flag that fixes it (libs/imgui.lua:324). If someone
    -- "simplifies" these flags, the drag dies silently and looks like a dead key.
    local hoverFlags = nil;
    local moved = nil;
    IM.SetWindowPos = function(p) moved = p; end
    IM.IsWindowHovered = function(f) hoverFlags = f; return true; end
    IM.GetMouseDragDelta = function() return 5, 7; end
    popupOpen = false;

    local CHILDWINDOWS, ALLOWACTIVE = 1, 32;   -- libs/imgui.lua bits 0 and 5
    check('S72 the drag hover test asks about CHILD windows (the grid is a BeginChild)',
        fg._HOVER_FLAGS % (CHILDWINDOWS * 2) >= CHILDWINDOWS, true);
    check('S73 ...and allows a held button (you are dragging: an item IS active)',
        math.floor(fg._HOVER_FLAGS / ALLOWACTIVE) % 2, 1);

    -- shift NOT held: a click must not move the window
    heldShift = false;
    IM.IsMouseClicked = function() return true; end
    IM.IsMouseDown    = function() return true; end
    moved = nil;
    pcall(fg.render);
    check('S56 no shift: a click does not drag the window', moved, nil);
    balanced('S57 no-shift click');

    -- shift held + press: the drag latches and the window follows the delta
    heldShift = true;
    moved = nil;
    local rok3 = pcall(fg.render);
    check('S58 render runs while shift-dragging', rok3, true);
    check('S59 shift+press moves the window by the drag delta',
        type(moved) == 'table' and moved[1] == 15 and moved[2] == 27, true);  -- 10+5, 20+7
    balanced('S60 shift-drag');

    -- the latch outlives Shift: equipmon needs it only to START, and the button
    -- fires on RELEASE, by which time the key may already be back up
    heldShift = false;                               -- released mid-drag
    IM.IsMouseClicked = function() return false; end
    moved = nil;
    pcall(fg.render);
    check('S61 the drag survives Shift coming back up', type(moved), 'table');

    -- releasing the button ends it, and a later click no longer drags
    IM.IsMouseDown = function() return false; end
    pcall(fg.render);
    moved = nil;
    IM.IsMouseClicked = function() return true; end
    IM.IsMouseDown    = function() return true; end
    pcall(fg.render);
    check('S62 after release, a plain click does not drag', moved, nil);
    balanced('S63 drag ended');
    IM.IsMouseClicked = function() return false; end
    IM.IsMouseDown    = function() return false; end
    pcall(fg.render);

    -- KEYLESS MOVE MODE: drags with NO shift at all. This is the route that has to
    -- work when key detection does not, so it gets its own coverage -- including
    -- the trap it could easily introduce: right-click must stay live, or the menu
    -- that turns move mode OFF is unreachable and you are stranded in it.
    local rmb = nil;
    local gridOpts = nil;
    Sx.renderSlotGrid = function(_, _, _, _, _, onClick, _, _, opts)
        gridOpts = opts;
        if opts ~= nil and opts.onRightClick ~= nil then opts.onRightClick('Head'); end
        if onClick ~= nil then onClick('Head'); end     -- a LEFT click on a slot
    end
    -- turn move mode on the way the menu does
    popupOpen = true;
    IM.Selectable = function(label) return label == 'Move window'; end
    pcall(fg.render);
    IM.Selectable = function() return false; end
    popupOpen = false;

    heldShift = false;                                  -- NO shift from here on
    moved = nil; rmb = nil;
    IM.IsMouseDown = function() return true; end
    pcall(fg.render);
    check('S66 move mode drags with no shift held', type(moved), 'table');
    check('S67 move mode paints the boxes gold (the only "grabbable" cue there is)',
        type(gridOpts) == 'table' and type(gridOpts.boxColorOf) == 'function'
            and gridOpts.boxColorOf({ label = 'Head' }) ~= nil, true);
    balanced('S68 move mode');


    -- the strand test: right-click must still reach the menu while move mode is on
    Sx.renderSlotGrid = function(_, _, _, _, _, onClick, _, _, opts)
        if opts ~= nil and opts.onRightClick ~= nil then rmb = true; opts.onRightClick('Head'); end
    end
    rmb = nil;
    pcall(fg.render);
    check('S69 right-click stays live in move mode (or you cannot leave it)', rmb, true);

    -- and leaving it via "Done moving" restores normal dragging behaviour.
    -- Release first: you cannot click a menu item while still holding the button,
    -- and a latch left set here would keep dragging (which the code now also
    -- clears explicitly, belt and braces).
    IM.IsMouseDown = function() return false; end
    pcall(fg.render);
    popupOpen = true;
    IM.Selectable = function(label) return label == 'Done moving'; end
    pcall(fg.render);
    IM.Selectable = function() return false; end
    popupOpen = false;
    Sx.renderSlotGrid = function(_, _, _, _, _, onClick) if onClick then onClick('Head') end end
    moved = nil;
    IM.IsMouseDown = function() return true; end
    pcall(fg.render);
    check('S70 after "Done moving", a plain drag no longer moves the window', moved, nil);
    balanced('S71 move mode off');
    IM.IsMouseDown = function() return false; end
    pcall(fg.render);

    -- "yellow christmas lights" (Henrik): Shift is held constantly in normal play
    -- (running, macros), so it must NOT light the grid on its own -- only when it
    -- could ACTUALLY start a drag, i.e. the cursor is over the window.
    --
    -- Runs here, after S70/S71, precisely because move mode is off by then: dropped
    -- in earlier it would have had to turn move mode off itself, and S69's "right
    -- click stays live IN MOVE MODE" would then have passed while testing nothing.
    Sx.renderSlotGrid = function(_, _, _, _, _, _, _, _, opts) gridOpts = opts; end
    local function cueWith(shiftHeld, hovered)
        gridOpts = nil;
        heldShift = shiftHeld;
        IM.IsWindowHovered = function() return hovered; end
        pcall(fg.render);
        if type(gridOpts) ~= 'table' or type(gridOpts.boxColorOf) ~= 'function' then
            return 'NO-GRID';        -- distinct from nil: a stub that never ran would
        end                          -- otherwise make S74/S75 pass for free
        return gridOpts.boxColorOf({ label = 'Head' });
    end
    check('S74 shift away from the window lights NOTHING', cueWith(true, false), nil);
    check('S75 no shift over the window lights nothing',    cueWith(false, true), nil);
    check('S76 shift OVER the window shows the grab cue',   cueWith(true, true) ~= nil, true);
    heldShift = false;
    IM.IsWindowHovered = function(f) hoverFlags = f; return true; end

    -- THE LOCKED-SLOT CROSS (2026-08-06). The server's encumbrance bits reach
    -- the grid as opts.crossOf and the words reach it as opts.noteOf, so this
    -- stub engine is the entire world as far as the window is concerned. Both
    -- hooks are checked against a slot that IS locked and one that is not: a
    -- crossOf that answered true for everything would strike out all sixteen
    -- boxes and still pass a one-sided test.
    local savedEnc = Sx.encumbered;
    Sx.encumbered = function(idx) return idx == 4; end;         -- Head only
    gridOpts = nil;
    pcall(fg.render);
    check('FGX1 the grid is told which slots are locked',
        type(gridOpts) == 'table' and type(gridOpts.crossOf) == 'function'
            and type(gridOpts.noteOf) == 'function', true);
    check('FGX2 a locked slot crosses, a free one does not',
        gridOpts.crossOf({ label = 'Head', equip = 4 }) == true
            and gridOpts.crossOf({ label = 'Body', equip = 5 }) == false, true);
    check('FGX3 the hover says WHY, and only where the cross draws',
        gridOpts.noteOf({ label = 'Head', equip = 4 }) == Sx.ENCUMBERED_NOTE
            and gridOpts.noteOf({ label = 'Body', equip = 5 }) == nil, true);
    balanced('FGX4 cross overlay');
    Sx.encumbered = savedEnc;

    -- window off: must draw nothing at all and touch no stack
    Sx.ui._gearFloat = false;
    pcall(fg.render);
    check('S64 a closed window opens no imgui window', depth.win, 0);
    balanced('S65 window off');

    for i, f in ipairs({ 'getPlayerInfo', 'buildAllEquip', 'getEquippedId', 'lookupById',
                         'displayName', 'renderSlotGrid', 'candidatesForSlot' }) do
        Sx[f] = keep[i];
    end
    package.loaded['imgui'] = nil;
    package.loaded['dlac\\ui\\floatgear'] = nil;
end)();

-- ---------------------------------------------------------------------------
-- 6a2. WHAT THE PIN MENU ACTUALLY CONTAINS (FGP*, 2026-08-03) -- section 6
--      proves the window cannot corrupt ImGui's stacks; it stubs the rows away
--      and never looks at one. These three asks are all ABOUT the rows:
--
--        1. only gear you can put on right now (job, level AND bags)
--        2. an icon on every row
--        3. several pins on one slot, removable one at a time
--
--      So this section renders with the popup OPEN and a real candidate pool,
--      and reads back the labels the menu emitted. Same stub-imgui + re-require
--      trick as section 6 (the S50 lesson: floatgear captures imgui at LOAD).
-- ---------------------------------------------------------------------------
;(function()
    local function nop() end
    local menuLabels, selLabels, iconCalls = {}, {}, 0;
    local selectPrefix = nil;      -- the label prefix a "click" lands on
    -- Declared HERE, not down at the width checks: `frame()` below resets it, and
    -- a local declared after that closure would leave `caps` a global inside it.
    local caps = {};
    local IM = {};
    for _, n in ipairs({ 'SetNextWindowPos', 'SetNextWindowSize', 'SetNextWindowSizeConstraints',
        'Separator', 'Text', 'TextColored', 'TextWrapped', 'SameLine', 'Dummy', 'Image',
        'PushItemWidth', 'PopItemWidth', 'OpenPopup', 'CloseCurrentPopup', 'SetTooltip',
        'PushID', 'PopID', 'ResetMouseDragDelta', 'SetWindowPos', 'SetCursorScreenPos',
        'Spacing', 'InputText', 'SetScrollHereY', 'PushTextWrapPos', 'PopTextWrapPos',
        'PushStyleVar', 'PopStyleVar', 'PushStyleColor', 'PopStyleColor', 'EndPopup',
        'EndMenu', 'EndChild' }) do
        IM[n] = nop;
    end
    -- Windows are RECORDED, name + flags + the position asked for just before
    -- them: the facts panel is a second window this module opens, and where it
    -- lands (and whether it can eat the mouse) is the whole point of it.
    local begun, winDepth, nextPos = {}, 0, nil;
    local openMenu = nil;      -- the item whose cascade is "hovered open"
    IM.SetNextWindowPos = function(p) nextPos = p; end
    IM.Begin      = function(name, _, flags)
        begun[#begun + 1] = { name = name, flags = flags, pos = nextPos };
        nextPos = nil; winDepth = winDepth + 1;
        return true;
    end
    IM['End']     = function() winDepth = winDepth - 1; end
    IM.BeginChild = function() return true; end
    IM.BeginPopup = function() return true; end          -- the menu is OPEN all section
    IM.BeginMenu  = function(l)
        menuLabels[#menuLabels + 1] = l;
        return openMenu ~= nil and string.sub(tostring(l), 1, #openMenu) == openMenu;
    end
    IM.MenuItem   = function() return false; end
    IM.Selectable = function(l)
        selLabels[#selLabels + 1] = l;
        return selectPrefix ~= nil and string.sub(tostring(l), 1, #selectPrefix) == selectPrefix;
    end
    for _, n in ipairs({ 'Button', 'ImageButton', 'SmallButton', 'Checkbox', 'SliderFloat',
        'IsItemHovered', 'IsWindowHovered', 'IsMouseDragging', 'IsMouseClicked',
        'IsItemClicked', 'IsItemActive', 'IsMouseDown', 'IsMouseReleased' }) do
        IM[n] = function() return false; end
    end
    IM.GetIO              = function() return { KeyShift = false }; end
    -- Movable, because WHERE the popup sits is what decides which side the facts
    -- panel can go on.
    local winX, winY = 10, 20;
    IM.GetWindowPos       = function() return winX, winY; end
    IM.GetWindowSize      = function() return 300, 400; end
    IM.GetCursorScreenPos = function() return 0, 0; end
    IM.GetMouseDragDelta  = function() return 0, 0; end
    IM.GetColorU32        = function() return 0; end
    IM.CalcTextSize       = function() return 10, 10; end
    IM.GetContentRegionAvail        = function() return 400, 400; end
    IM.GetTextLineHeightWithSpacing = function() return 14; end
    IM.GetWindowDrawList  = function()
        return { AddCircleFilled = nop, AddRectFilled = nop, AddRect = nop, AddLine = nop };
    end

    -- The icon service, counted rather than drawn. The real module captured a nil
    -- imgui at ITS load and would silently draw nothing here -- which is exactly
    -- the shape of "the icons quietly stopped happening", so it gets a stub that
    -- can be seen instead.
    local savedIcons = package.loaded['dlac\\ui\\itemicons'];
    package.loaded['dlac\\ui\\itemicons'] = {
        renderIcon = function() iconCalls = iconCalls + 1; end,
        handleOf   = function() return nil; end,
    };
    package.loaded['imgui'] = IM;
    package.loaded['dlac\\ui\\floatgear'] = nil;
    local ok, fg = pcall(require, 'dlac\\ui\\floatgear');
    check('FGP1 floatgear re-requires for the pin-menu drive', ok and type(fg.render), 'function');
    if not ok then
        package.loaded['dlac\\ui\\itemicons'] = savedIcons;
        package.loaded['imgui'] = nil;
        return;
    end

    local Sx   = host.services;
    local keep = { getPlayerInfo = Sx.getPlayerInfo, buildAllEquip = Sx.buildAllEquip,
                   getEquippedId = Sx.getEquippedId, lookupById = Sx.lookupById,
                   lookupByName = Sx.lookupByName, displayName = Sx.displayName,
                   renderSlotGrid = Sx.renderSlotGrid, candidatesForSlot = Sx.candidatesForSlot,
                   avail = Sx.avail };
    -- Three pieces for the Head. Two are in your bags; the third is only in a
    -- Mog Locker, which is the one the menu must not offer -- a pin on it would
    -- never land, and a pin that never lands reads as a broken feature.
    local POOL = { { Name = 'Optical Hat',    Id = 1, Slot = 'Head', Level = 70 },
                   { Name = 'Walahra Turban', Id = 2, Slot = 'Head', Level = 71 },
                   { Name = 'Locker Hat',     Id = 3, Slot = 'Head', Level = 60 } };
    Sx.getPlayerInfo     = function() return 'WHM', 75; end
    Sx.buildAllEquip     = nop;
    Sx.getEquippedId     = function() return nil; end
    Sx.lookupById        = function() return nil; end
    Sx.lookupByName      = function(nm) return { Name = nm, Id = 7 }; end
    Sx.displayName       = function() return 'X'; end
    Sx.candidatesForSlot = function() return POOL; end
    -- The engine's own preview law, stubbed to its two real answers: false for a
    -- piece with no equippable copy, true otherwise.
    Sx.avail             = { have = function(nm) return nm ~= 'Locker Hat'; end };
    Sx.renderSlotGrid    = function(_, _, _, _, _, _, _, _, opts)
        if opts ~= nil and opts.onRightClick ~= nil then opts.onRightClick('Head'); end
    end
    Sx.ui._gearFloat = true;

    local pw = require('dlac\\feature\\pinwatch');
    pw.pins = {};

    local function seen(list, needle)
        for _, l in ipairs(list) do
            if string.find(tostring(l), needle, 1, true) ~= nil then return true; end
        end
        return false;
    end
    local function frame()
        menuLabels, selLabels, iconCalls, begun, caps = {}, {}, 0, {}, {};
        return pcall(fg.render);
    end
    local function windowNamed(n)
        for _, w in ipairs(begun) do
            if tostring(w.name or '') == n then return w; end
        end
        return nil;
    end

    check('FGP2 the pin menu renders with a real pool', frame(), true);
    check('FGP3 a piece in your bags is offered',       seen(menuLabels, 'Optical Hat'), true);
    check('FGP4 ...and so is the second one',           seen(menuLabels, 'Walahra Turban'), true);
    check('FGP5 a piece only in storage is NOT offered (it could never equip)',
        seen(menuLabels, 'Locker Hat'), false);
    check('FGP6 every offered row drew an icon', iconCalls, 2);

    -- The unknown answer must never hide a row: an empty bag scan (the panel
    -- opened before the scan landed) would otherwise empty the whole menu.
    Sx.avail = { have = function() return nil; end };
    frame();
    check('FGP7 "don\'t know yet" hides nothing', seen(menuLabels, 'Locker Hat'), true);
    Sx.avail = { have = function(nm) return nm ~= 'Locker Hat'; end };

    -- SEVERAL PINS ON ONE SLOT.
    local kTP, kMov = 'Default|mode=TP_Default', 'Default|moving=true';
    pw.setPin('Head', 'Optical Hat',    { kTP });
    pw.setPin('Head', 'Walahra Turban', { kMov });
    frame();
    check('FGP8 both pins on the slot are listed',
        seen(selLabels, 'Optical Hat   --') and seen(selLabels, 'Walahra Turban   --'), true);
    check('FGP9 ...each naming the trigger it belongs to', seen(selLabels, kMov), true);
    check('FGP10 ...with a per-SLOT remove row',
        seen(selLabels, 'Remove all 2 pins on Head'), true);
    check('FGP11 ...and a global one that counts pins AND slots',
        seen(selLabels, 'Remove all 2 pins (1 slot)'), true);
    check('FGP12 the pinned rows carry icons too (2 pins + 2 candidates)', iconCalls, 4);

    -- Clicking ONE pinned row removes THAT pin and leaves the rest -- "you should
    -- be able to choose all, or specific trigger pin mapping" (Henrik).
    selectPrefix = 'Walahra Turban';
    frame();
    selectPrefix = nil;
    check('FGP13 clicking a pinned row removes that pin only', #pw.pinsOf('Head'), 1);
    check('FGP14 ...and the one you did not click survives',
        pw.pinsOf('Head')[1].item, 'Optical Hat');

    -- The grid's cue. A scoped pin is NOT "this piece is stuck on", so it must
    -- not paint the same red as an All pin -- the colour is the only thing the
    -- chrome-less window can say without being opened.
    local gridOpts = nil;
    Sx.renderSlotGrid = function(_, _, _, _, _, _, _, _, opts) gridOpts = opts; end
    frame();
    local condCol = (type(gridOpts) == 'table' and type(gridOpts.boxColorOf) == 'function')
        and gridOpts.boxColorOf({ label = 'Head' }) or nil;
    pw.setPin('Head', 'Optical Hat', 'All');
    frame();
    local allCol = (type(gridOpts) == 'table' and type(gridOpts.boxColorOf) == 'function')
        and gridOpts.boxColorOf({ label = 'Head' }) or nil;
    check('FGP15 a scoped-only pin colours its box', type(condCol), 'table');
    check('FGP16 an All pin colours it too',         type(allCol), 'table');
    check('FGP17 ...and the two are different colours',
        (condCol or {})[1] ~= (allCol or {})[1], true);
    check('FGP18 pinning All replaced the scoped pin (one pin left)', #pw.pinsOf('Head'), 1);

    -- THE POPUP'S WIDTH. Henrik: "it grows with the equip names but not the pin
    -- list." Both lists were always inside ONE auto-sizing popup -- the
    -- difference was the ceiling, a flat 380 that an item name never reaches and
    -- a pinned row (a name AND a trigger) sails straight past, where the only
    -- thing a clamped popup can do is clip. The cap is measured now, so these
    -- drive CalcTextSize per-character and read the constraint back.
    IM.CalcTextSize = function(s) return #tostring(s or '') * 7, 14; end
    -- EVERY constraint of the frame, in order. The POPUP's is the first (it is
    -- set before BeginPopup); the cascade sets its own per row inside, and the
    -- facts panel sets one too -- so "the last one" is the wrong question.
    IM.SetNextWindowSizeConstraints = function(mn, mx) caps[#caps + 1] = { mn, mx }; end
    local function popupCap() return ((caps[1] or {})[2] or {})[1]; end
    local function popupMinW() return ((caps[1] or {})[1] or {})[1]; end

    pw.pins = {};
    frame();
    local bare = popupCap();
    check('FGP19 nothing pinned + short item names -> the floor', bare, 250);

    pw.setPin('Head', 'Optical Hat',    { 'Default|mode=TP_Default' });
    pw.setPin('Head', 'Walahra Turban', { 'Default|moving=true' });
    frame();
    local pinned = popupCap();
    check('FGP20 a pinned row WIDENS the popup (the bug: it used to clip)',
        type(pinned) == 'number' and pinned > bare, true);

    -- the cap TRACKS the text -- it is not a second constant one notch up
    pw.pins = {};
    pw.setPin('Head', 'Optical Hat', { 'Default|mode=' .. string.rep('x', 40) });
    frame();
    local longer = popupCap();
    check('FGP21 a longer trigger line widens it further',
        type(longer) == 'number' and longer > pinned, true);

    -- ...but not without limit: past the ceiling the honest answer is a
    -- scrollbar, not a window you cannot see around
    pw.pins = {};
    pw.setPin('Head', 'Optical Hat', { 'Default|mode=' .. string.rep('x', 400) });
    frame();
    check('FGP22 ...and it stops at the ceiling', popupCap(), 720);

    -- ----------------------------------------------------------------------
    -- THE FACTS BLOCK, INSIDE the popup (Henrik: "have the status window
    -- integrated in the right click window ... that way it doesn't have to
    -- adapt as an outside window to other two windows"). Two earlier shapes
    -- failed in the field and both are guarded against here by absence: no
    -- second window is opened at all, and the block's HEIGHT does not follow
    -- the hovered piece -- it is reserved for the tallest piece in the pool, so
    -- the popup keeps one size while the cursor moves down the list.
    -- ----------------------------------------------------------------------
    pw.pins = {};
    winX, winY = 900, 200;

    openMenu = nil;
    frame();
    check('FGP23 no second window is opened for the facts any more',
        windowNamed('##dlac_pinfacts'), nil);
    check('FGP24 ...and every window that WAS opened got closed', winDepth, 0);

    -- The line builder. Pure data, which is the whole reason the block can be
    -- measured before it is drawn -- an opaque card cannot be.
    local FL = fg._factsLines;
    local shortRec = { Name = 'Plain Ring', Slot = 'Ring1', Level = 1, Jobs = nil };
    local tallRec  = { Name = 'Bunzi\'s Robe', Slot = 'Body', Level = 75, Jobs = nil,
                       Stats = { DEF = 45, MP = 50, STR = 10 } };
    local nShort, nTall = #FL(shortRec, 75, 40), #FL(tallRec, 75, 40);
    check('FGP25 a piece yields at least a name and an identity line', nShort >= 2, true);
    check('FGP26 the block wraps to a WIDTH rather than running off the popup',
        #FL({ Name = string.rep('Ab ', 60), Slot = 'Body', Level = 1 }, 75, 40)
            >= nShort, true);

    -- RAC. Who may wear a piece (server mod EQUIPMENT_ONLY_RACE) rides with the
    -- slot, as on the game's own card ("[Body]H♂"), and ahead of the job list the
    -- line truncates. The raw mask used to print as a stat: "EQUIPMENT_ONLY_RACE+1".
    local rse = { Name = 'Custom Tunic', Slot = 'Body', Level = 30, Jobs = nil,
                  Stats = { DEF = 18, HP = 32, EQUIPMENT_ONLY_RACE = 1 } };
    local rl = FL(rse, 75, 60);
    check('RAC1 the facts say who may wear it, beside the slot',
        rl[2] and rl[2].text, 'Body   Hume male only   Lv.30   All Jobs');
    local rawMask = false;
    for _, ln in ipairs(rl) do if ln.text:find('RACE', 1, true) then rawMask = true; end end
    check('RAC2 ...and no facts line prints the raw mask', rawMask, false);
    check('RAC3 a narrow popup cuts the job list, never the race',
        FL(rse, 75, 30)[2].text, 'Body   Hume male only   Lv.3..');

    -- STN. Stance bonuses (gearfmt.stanceLines) ride in the facts like the pet
    -- lines, one line per stance. This suite is the CEXI baseline, where no
    -- piece has one; the AscensionXI pack is borrowed for the positive case.
    local gallant = { Name = 'Gallant Coronet', Id = 12515, Slot = 'Head', Level = 50,
                      Jobs = { 'PLD' }, Stats = { DEF = 25, HP = 20 } };
    local function factsText(rec)
        local t = {};
        for _, ln in ipairs(FL(rec, 75, 60)) do t[#t + 1] = ln.text; end
        return table.concat(t, '\n');
    end
    check('STN1 no stance line on a pack without stances',
        factsText(gallant):find('Divine', 1, true), nil);
    local stnPack = require('dlac\\gear\\serverpack');
    local stnActive = stnPack.active;
    stnPack.active = function() return 'ascensionxi'; end
    local stnText = factsText(gallant);
    stnPack.active = stnActive;
    check('STN2 ...and on AscensionXI, Divine Guard gets its own line',
        stnText:find('\nDivine Guard: VIT+3 Enmity+2', 1, true) ~= nil, true);
    check('STN3 ...and so does Divine Fury',
        stnText:find('\nDivine Fury: Accuracy+4 STR+3', 1, true) ~= nil, true);
    check('STN4 ...and the pack swap back leaves no line behind',
        factsText(gallant):find('Divine', 1, true), nil);
    check('RAC3b a piece every race wears keeps the line it had',
        FL(tallRec, 75, 60)[2].text, 'Body   Lv.75   All Jobs');

    -- THE RESERVATION. The pool's tallest piece sets the height for every piece,
    -- which is the difference between a popup that holds still and one that
    -- resizes under the cursor on every row.
    local ML = fg._factsMaxLines;
    local pool2 = { shortRec, tallRec };
    check('FGP27 the reserved height is the TALLEST piece in the pool, not the hovered one',
        ML(pool2, 75, 40) >= math.max(nShort, nTall), true);
    check('FGP28 ...and it is the same answer whichever end of the pool you ask from',
        ML(pool2, 75, 40), ML({ tallRec, shortRec }, 75, 40));
    check('FGP29 an empty pool still reserves a line (the "hover a piece" prompt)',
        ML({}, 75, 40) >= 1, true);

    -- THE PADDING IS LINES, NOT A DUMMY -- a field bug (Henrik: "Bunzi's hat has
    -- 5 rows, Windfall hat has 4, and the height INCREASES with Windfall").
    -- ImGui advances by `item height + ItemSpacing.y` after EVERY item, so four
    -- lines plus a one-line Dummy is SIX gaps where five lines is five: the
    -- shorter piece came out taller, by exactly one spacing, and only for pieces
    -- that needed padding at all. Padding with the same widget the content uses
    -- deletes the arithmetic -- so what this checks is that every piece emits the
    -- SAME NUMBER OF LINE ITEMS, and that no Dummy is involved.
    local RB = fg._renderFactsBlock;
    local lineItems, dummies = 0, 0;
    local keptTC, keptT, keptD = IM.TextColored, IM.Text, IM.Dummy;
    IM.TextColored = function() lineItems = lineItems + 1; end
    IM.Text        = function() lineItems = lineItems + 1; end
    IM.Dummy       = function() dummies = dummies + 1; end
    local tall = { Name = 'Bunzi\'s Hat', Id = 81, Slot = 'Head', Level = 75,
                   Stats = { DEF = 27, MP = 25, MND = 10, ACC = 20, ATT = 15 } };
    local short = { Name = 'Windfall Hat', Id = 82, Slot = 'Head', Level = 70 };
    local reserve = ML({ tall, short }, 75, 40);
    -- Guard against a vacuous test: if these two happened to build the same
    -- number of lines, nothing below would ever exercise the padding at all.
    check('FGP40b the two pieces really do differ in natural height',
        #FL(tall, 75, 40) > #FL(short, 75, 40), true);
    lineItems, dummies = 0, 0; RB(tall,  75, 40, reserve);
    local tallN = lineItems;
    lineItems, dummies = 0, 0; RB(short, 75, 40, reserve);
    local shortN = lineItems;
    check('FGP41 the tallest piece fills the reservation exactly', tallN, reserve);
    check('FGP42 ...and a SHORTER piece emits the same number of lines', shortN, reserve);
    check('FGP43 ...with no Dummy anywhere (its extra ItemSpacing was the bug)',
        dummies, 0);
    lineItems, dummies = 0, 0; RB(nil, 75, 40, reserve);
    check('FGP44 ...and so does an empty hover', lineItems, reserve);
    IM.TextColored, IM.Text, IM.Dummy = keptTC, keptT, keptD;

    -- THE ROW BUDGET. Field symptom (Henrik, with an arrow drawn on it): "scroll,
    -- but barely any, it is just outside the main window" -- the list came out
    -- ONE row over the cap, ImGui grew a scrollbar for that row, and the
    -- "+N more" footer sat half-clipped under it. The chrome above the list is
    -- measured now rather than estimated, and this is the arithmetic that turns
    -- the measurement into rows.
    local RBUD = fg._rowBudget;
    check('FGP45 a taller chrome leaves fewer rows',
        RBUD(560, 300, 51, 24) < RBUD(560, 200, 51, 24), true);
    check('FGP46 the footer is subtracted too, or its line clips under a scrollbar',
        RBUD(560, 200, 51, 24) < RBUD(560, 200, 0, 24), true);
    check('FGP47 a taller cap buys rows back',
        RBUD(640, 200, 51, 24) > RBUD(460, 200, 51, 24), true);
    check('FGP48 ...and a cramped popup still offers a floor of rows',
        RBUD(200, 400, 51, 24), 4);
    check('FGP49 a nonsense row height is refused rather than dividing by zero',
        RBUD(560, 200, 51, 0), 4);
    -- The exact arithmetic, pinned: cap 560 - chrome 200 - footer 51 = 309, and
    -- 309 / 24 = 12 rows with 21px to spare. A row more would overflow, which is
    -- the whole bug.
    check('FGP50 the budget floors rather than rounds (a rounded-up row overflows)',
        RBUD(560, 200, 51, 24), 12);

    -- The height cap takes what the screen offers instead of a constant.
    local MH = fg._maxPopupH;
    IM.GetIO = function() return { KeyShift = false, DisplaySize = { x = 1920, y = 1080 } }; end
    local bigScreen = MH();
    IM.GetIO = function() return { KeyShift = false, DisplaySize = { x = 800, y = 480 } }; end
    local smallScreen = MH();
    IM.GetIO = function() return { KeyShift = false }; end
    check('FGP51 a short display lowers the height cap', smallScreen < bigScreen, true);
    check('FGP52 ...to a share of the screen, not past its bottom edge',
        smallScreen <= 480, true);

    -- WIDTH BUYS HEIGHT (Henrik: "make it WIDER to adapt as well, so we get more
    -- space for gear"). The block wraps to whatever width the popup settles on,
    -- so a wider popup turns a four-line stat wrap into two and hands those two
    -- lines back to the gear list under the height cap. That is why the facts get
    -- a vote on the width at all -- and why it is a wish, not a demand.
    local rec93 = { Name = 'X', Id = 93, Slot = 'Head', Level = 1,
                    Stats = { DEF = 45, MP = 50, STR = 10, VIT = 10,
                              ACC = 20, ATT = 30, MND = 12, INT = 9 } };
    check('FGP30 a wider wrap needs FEWER reserved lines',
        ML({ rec93 }, 1, 240) < ML({ rec93 }, 1, 20), true);

    -- A piece whose FACTS line is long widens the popup even though its NAME is
    -- three characters -- the name alone would leave it at the floor.
    local LONGJOBS = { 'WAR','MNK','WHM','BLM','RDM','THF','PLD','DRK',
                       'BST','BRD','RNG','SAM','NIN','DRG','SMN','BLU' };
    -- (distinct Ids per pool: the width and height caches key on the pool's ends,
    -- so reusing an Id would serve the previous pool's answer)
    Sx.candidatesForSlot = function()
        return { { Name = 'Cap', Id = 92, Slot = 'Head', Level = 1, Jobs = { 'WHM' } } };
    end
    frame();
    local narrowCap = popupCap();
    check('FGP31 a short name and short facts leave the popup at the floor', narrowCap, 250);

    Sx.candidatesForSlot = function()
        return { { Name = 'Cap', Id = 91, Slot = 'Head', Level = 1, Jobs = LONGJOBS } };
    end
    frame();
    local wideCap = popupCap();
    check('FGP32 ...and a long FACTS line widens it, with the same short name',
        type(wideCap) == 'number' and wideCap > narrowCap, true);

    -- ...but the SCREEN outranks the wish: a popup wider than about half the
    -- display leaves its own cascade nowhere to open.
    IM.GetIO = function() return { KeyShift = false, DisplaySize = { x = 800, y = 600 } }; end
    frame();
    local clamped = popupCap();
    check('FGP33 a small display clamps the ceiling below what the facts asked for',
        type(clamped) == 'number' and clamped < wideCap, true);
    check('FGP34 ...to about half the screen, so the cascade still has room',
        type(clamped) == 'number' and clamped <= 440, true);
    IM.GetIO = function() return { KeyShift = false }; end

    -- THE WIDTH IS PINNED, not merely capped -- min.x == max.x. This is the half
    -- that was missing and the reason Henrik saw the window still moving: a popup
    -- is AlwaysAutoResize, so a MAX alone is not a width. The window shrinks to
    -- whatever it happens to be drawing, and the facts block draws a different
    -- piece every time the cursor moves -- so it breathed in and out under the
    -- mouse while every measurement here was already correct.
    check('FGP35 the popup width is PINNED (min.x == max.x), not just capped',
        popupMinW(), popupCap());
    -- ...and the HEIGHT deliberately stays a range: the block is padded to its
    -- reservation, so the content is identical every frame and a cap is the
    -- useful thing to say about it.
    check('FGP36 ...while the height stays a range', ((caps[1] or {})[1] or {})[2], 0);

    -- A PINNED piece is measured even when it is not a candidate. Pin something,
    -- then take it out of the pool the way a Mog Safe would: the reservation must
    -- still cover it, or hovering its row jumps the window for exactly the people
    -- who have moved gear since pinning it.
    Sx.candidatesForSlot = function()
        return { { Name = 'Cap', Id = 92, Slot = 'Head', Level = 1, Jobs = { 'WHM' } } };
    end
    pw.pins = {};
    frame();
    local noPin = popupCap();
    pw.setPin('Head', 'Storage Hat', { 'Default|moving=true' });
    Sx.lookupByName = function(nm)
        if nm == 'Storage Hat' then
            return { Name = nm, Id = 77, Slot = 'Head', Level = 75,
                     Jobs = { 'WAR','MNK','WHM','BLM','RDM','THF','PLD','DRK',
                              'BST','BRD','RNG','SAM','NIN','DRG','SMN','BLU' } };
        end
        return { Name = nm, Id = 7 };
    end
    frame();
    check('FGP37 a pinned piece that is NOT in the pool still gets measured',
        type(popupCap()) == 'number' and popupCap() > noPin, true);
    Sx.lookupByName = function(nm) return { Name = nm, Id = 7 }; end
    pw.pins = {};
    Sx.candidatesForSlot = function() return POOL; end

    -- ----------------------------------------------------------------------
    -- THE CASCADE'S WIDTH (field, 2026-08-03: popup ~245px + cascade ~750px on
    -- a ~1130px client left the facts panel nowhere to go). Rows spell the set
    -- instead of the conditions -- but only where that stays unambiguous, and
    -- the field screenshot is why: that job has TWO Default rules reading
    -- `status = Idle`, one feeding Idle and one feeding Weapon. Drop the set and
    -- they are the same row twice.
    -- ----------------------------------------------------------------------
    local D = fg.disambiguate;
    local uniq = D({
        { menu = 'Default  -> Tp_Default', text = 'Default  status = Engaged  -> Tp_Default' },
        { menu = 'Default  -> Movement',   text = 'Default  moving  -> Movement' },
    });
    check('FGP32 unique compact rows keep the SHORT spelling',
        uniq[1].menu, 'Default  -> Tp_Default');
    check('FGP33 ...and it is much shorter than the full line',
        #uniq[1].menu < #uniq[1].text, true);

    local dup = D({
        { menu = 'Default  -> Idle', text = 'Default  status = Idle  -> Idle' },
        { menu = 'Default  -> Idle', text = 'Default  status = Idle  -> Weapon' },
        { menu = 'Default  -> Toxin', text = 'Default  any  -> Toxin' },
    });
    -- (the SAME compact label twice is the case the screenshot caught -- both
    -- fall back, because falling back only the second would still read as a pair
    -- of rows where one is explained and one is not)
    check('FGP34 a compact label that would appear twice falls back to the full line',
        dup[1].menu, 'Default  status = Idle  -> Idle');
    check('FGP35 ...both of them, not just the second', dup[2].menu,
        'Default  status = Idle  -> Weapon');
    check('FGP36 ...and an unaffected row beside them stays short',
        dup[3].menu, 'Default  -> Toxin');
    check('FGP37 no two rows read alike afterwards',
        (dup[1].menu ~= dup[2].menu) and (dup[2].menu ~= dup[3].menu), true);

    -- The cascade is HEIGHT-capped so a job with thirty triggers scrolls rather
    -- than running off the screen. Set through a constraint, never a BeginChild:
    -- a child in the menu chain is what tore the whole popup down before.
    pw.pins = {};
    openMenu = nil;
    frame();
    local sawSubCap, sawClear = false, false;
    for i, c in ipairs(caps) do
        local mx = c[2];                                -- each entry is { min, max }
        if i > 1 then                                   -- caps[1] is the popup's
            if type(mx) == 'table' and mx[2] == 340 then sawSubCap = true; end
            if type(mx) == 'table' and mx[2] == 100000 then sawClear = true; end
        end
    end
    check('FGP38 every cascade is height-capped before it opens', sawSubCap, true);
    check('FGP39 ...and the last unconsumed one is neutralised, not left armed',
        sawClear, true);
    check('FGP40 ...with the popup\'s own cap untouched by all of it', popupCap(), 250);

    -- THE MENU'S REMEMBERED SPOT (2026-11-15): an offset from the click.
    openMenu = nil;
    do
        local x, y = fg._menuTarget({ 500, 300 }, { -190, -180 }, 250, 400, 1920, 1080);
        check('FGP41 the menu opens at click + offset', x == 310 and y == 120, true);
        check('FGP42 nothing remembered -> nil (ImGui places it at the click)',
            fg._menuTarget({ 500, 300 }, nil, 250, 400, 1920, 1080), nil);
        x, y = fg._menuTarget({ 1900, 1000 }, { 50, 50 }, 250, 400, 1920, 1080);
        check('FGP43 an offset that would leave the screen is pulled back', x == 1670 and y == 680, true);
        x, y = fg._menuTarget({ 20, 20 }, { -300, -300 }, 250, 400, 1920, 1080);
        check('FGP44 ...on the top/left edge as well', x == 0 and y == 0, true);
        check('FGP45 a move needs the button down', fg._menuMoved({ 1, 1 }, 5, 5, false, 9), false);
        check('FGP46 ...and is not ImGui\'s own second-frame reposition',
            fg._menuMoved({ 1, 1 }, 5, 5, true, 0.1), false);
        check('FGP47 ...and needs an actual change', fg._menuMoved({ 5, 5 }, 5, 5, true, 9), false);
        check('FGP48 a real drag counts', fg._menuMoved({ 1, 1 }, 5, 5, true, 9), true);

        -- Driven: open at a click, drag the popup, reopen.
        local realClock, now = os.clock, 100;
        os.clock = function() return now; end
        -- An explicit opener: the sections above leave the grid stub in
        -- whatever state their last check needed.
        local function opener(_, _, _, _, _, _, _, _, opts)
            if opts ~= nil and opts.onRightClick ~= nil then opts.onRightClick('Head'); end
        end
        Sx.renderSlotGrid = opener;
        local mouseDown = false;
        IM.GetMousePos = function() return 500, 300; end
        IM.IsMouseDown = function() return mouseDown; end
        Sx.ui._gfMenuOff, Sx.ui._gfPos, Sx.ui._flagsDirty = nil, nil, nil;
        winX, winY = 510, 310;
        local okA = frame();                          -- the opening frame
        Sx.renderSlotGrid = nop;                      -- ...then the menu just stays up
        now = 101;
        local okB = frame();
        check('FGP49 the menu stays where ImGui put it until you move it', Sx.ui._gfMenuOff, nil);
        winX, winY = 310, 120;                        -- ImGui moved it, button UP
        frame();
        check('FGP50 a reposition that was not a drag is not remembered', Sx.ui._gfMenuOff, nil);
        mouseDown = true;
        winX, winY = 300, 100;
        local okC = frame();
        check('FGP51 the drive rendered', okA and okB and okC, true);
        local off = Sx.ui._gfMenuOff;
        check('FGP52 a drag is remembered as an offset from the CLICK',
            type(off) == 'table' and off[1] == -200 and off[2] == -200, true);
        mouseDown = false;
        now = 103;
        frame();
        check('FGP53 ...and saved once the drag settles', Sx.ui._flagsDirty, true);

        -- Reopen from a different click: the same offset, new place.
        IM.GetMousePos = function() return 900, 700; end
        Sx.renderSlotGrid = opener;
        nextPos = nil;
        frame();
        check('FGP54 the next open lands at the new click + the same offset',
            type(nextPos) == 'table' and nextPos[1] == 700 and nextPos[2] == 500, true);

        -- The footer's Reset position.
        Sx.ui._flagsDirty = nil;
        IM.SmallButton = function(l) return l == 'Reset position##pinmenupos'; end
        frame();
        check('FGP55 Reset position forgets the offset', Sx.ui._gfMenuOff, nil);
        check('FGP56 ...and saves that', Sx.ui._flagsDirty, true);
        IM.SmallButton = function() return false; end
        nextPos = nil;
        frame();
        check('FGP57 after a reset nothing is asked of ImGui', nextPos, nil);

        os.clock = realClock;
        IM.IsMouseDown = function() return false; end
        Sx.ui._gfMenuOff, Sx.ui._gfPos, Sx.ui._gfMovedAt, Sx.ui._flagsDirty = nil, nil, nil, nil;
    end

    openMenu = nil;
    winX, winY = 10, 20;
    pw.pins = {};
    for k, v in pairs(keep) do Sx[k] = v; end
    package.loaded['dlac\\ui\\itemicons'] = savedIcons;
    package.loaded['imgui'] = nil;
    package.loaded['dlac\\ui\\floatgear'] = nil;
end)();

-- ---------------------------------------------------------------------------
-- 6b. IMGUI STACK BALANCE for the All Equipment tab + the Wishlist window
--     (S150+) -- the same RENDER test as section 6, for the surfaces the
--     wishlist added to (ADR 0026).
--
--     Worth its own section because both grew stack-discipline work this
--     session: renderBrowseRow pushes a colour per row and must pop it on every
--     path, and the tab now opens a POPUP after the tree's EndChild -- the
--     scope rule that, done wrong, leaves a popup open across frames. Neither is
--     a Lua error when it breaks; it is native UB inside ImGui.
-- ---------------------------------------------------------------------------
;(function()
    local depth = { var = 0, col = 0, win = 0, child = 0, popup = 0 };
    local drew = { checkbox = 0, popup = 0 };
    local popupOpen = true;                 -- exercise the popup body, not just the guard
    local function nop() end
    local IM = {};
    for _, n in ipairs({ 'SetNextWindowPos', 'SetNextWindowSize', 'SetNextWindowSizeConstraints',
        'Separator', 'Text', 'TextColored', 'TextWrapped', 'SameLine', 'Dummy', 'Image',
        'PushItemWidth', 'PopItemWidth', 'OpenPopup', 'CloseCurrentPopup', 'SetTooltip',
        'PushID', 'PopID', 'Spacing', 'InputText', 'SetNextItemOpen', 'TreePop',
        'Indent', 'Unindent', 'BeginGroup', 'EndGroup', 'PushTextWrapPos', 'PopTextWrapPos' }) do
        IM[n] = nop;
    end
    IM.PushStyleVar   = function() depth.var = depth.var + 1; end
    IM.PopStyleVar    = function(n) depth.var = depth.var - (tonumber(n) or 1); end
    IM.PushStyleColor = function() depth.col = depth.col + 1; end
    IM.PopStyleColor  = function(n) depth.col = depth.col - (tonumber(n) or 1); end
    IM.Begin      = function() depth.win = depth.win + 1; return true; end
    IM['End']     = function() depth.win = depth.win - 1; end
    IM.BeginChild = function() depth.child = depth.child + 1; return true; end
    IM.EndChild   = function() depth.child = depth.child - 1; end
    IM.BeginPopup = function()
        if popupOpen then depth.popup = depth.popup + 1; drew.popup = drew.popup + 1; end
        return popupOpen;
    end
    IM.EndPopup   = function() depth.popup = depth.popup - 1; end
    IM.BeginMenu  = function() return false; end          -- cascade shut: the common frame
    IM.EndMenu    = nop;
    IM.BeginCombo = function() return false; end
    IM.EndCombo   = nop;
    IM.CollapsingHeader = function() return true; end     -- OPEN, so the rows really render
    IM.TreeNode         = function() return true; end
    IM.Checkbox   = function() drew.checkbox = drew.checkbox + 1; return false; end
    for _, n in ipairs({ 'Button', 'ImageButton', 'SmallButton', 'Selectable', 'MenuItem',
        'SliderFloat', 'IsItemHovered', 'IsWindowHovered', 'IsMouseDragging',
        'IsMouseClicked', 'IsItemClicked', 'IsItemActive', 'IsMouseDown', 'IsMouseReleased' }) do
        IM[n] = function() return false; end
    end
    IM.GetIO              = function() return { KeyShift = false }; end
    IM.GetWindowPos       = function() return 10, 20; end
    IM.GetCursorScreenPos = function() return 0, 0; end
    IM.GetItemRectMin     = function() return 0, 0; end
    IM.GetColorU32        = function() return 0; end
    -- PROPORTIONAL, unlike the other sections' constant: this window derives every
    -- column from CalcTextSize, and a stub that answers 10 for everything cannot
    -- tell a working measurement from a hardcoded one. ~10px/char is the themed
    -- font's real order of magnitude.
    IM.CalcTextSize       = function(s) return #tostring(s or '') * 10, 14; end
    IM.GetContentRegionAvail        = function() return 400, 400; end
    IM.GetTextLineHeightWithSpacing = function() return 14; end
    IM.GetWindowDrawList  = function()
        return { AddCircleFilled = nop, AddRectFilled = nop, AddRect = nop, AddLine = nop };
    end

    package.loaded['imgui'] = IM;
    -- gearfmt binds imgui at ITS OWN load through pcall(require, 'imgui') -- which
    -- yields the ERROR STRING, not nil, when imgui is absent. fmt.textWrapped then
    -- indexes a string and throws, and the pcall'd drives below would swallow it.
    -- Re-require gearfmt against THIS stub (the section-9 precedent); restored at
    -- the end so later sections keep the module they were loaded with.
    local keepFmt = package.loaded['dlac\\gear\\gearfmt'];
    package.loaded['dlac\\gear\\gearfmt'] = nil;
    package.loaded['dlac\\ui\\wishlistui'] = nil;
    package.loaded['dlac\\ui\\equippedui'] = nil;
    local wok, wui = pcall(require, 'dlac\\ui\\wishlistui');
    local eok, eui = pcall(require, 'dlac\\ui\\equippedui');
    check('S150 wishlistui re-requires against a stub imgui', wok and type(wui.render), 'function');
    check('S151 equippedui re-requires against a stub imgui',
        eok and type(eui.renderAllEquipTab), 'function');
    if not (wok and eok) then
        package.loaded['imgui'] = nil;
        package.loaded['dlac\\gear\\gearfmt'] = keepFmt;
        return;
    end

    local Sx = host.services;
    local keep = { Sx.buildOwned, Sx.buildAllEquip, Sx.isUsable, Sx.renderItemTooltip };
    -- Two rows, one owned and one not, so BOTH colour branches of renderBrowseRow
    -- run in the same frame -- the unowned (grey) path pushes like the rest.
    local ROWS = {
        { Id = 13795, Name = "Arhat's Gi", Level = 71, Slot = 'Body' },
        { Id = 99991, Name = 'Dalmatica',  Level = 71, Slot = 'Body' },
        { Id = 99992, Name = 'Kraken Club', Level = 99, Slot = 'Main', Category = 'Club' },
    };
    Sx.buildOwned        = function() return ROWS; end
    Sx.buildAllEquip     = function() return ROWS; end
    Sx.isUsable          = function() return true; end
    Sx.renderItemTooltip = nop;

    local function balanced(tag)
        check(tag .. ': style VAR stack balanced',     depth.var, 0);
        check(tag .. ': style COLOR stack balanced',   depth.col, 0);
        check(tag .. ': Begin/End balanced',           depth.win, 0);
        check(tag .. ': BeginChild/EndChild balanced', depth.child, 0);
        check(tag .. ': BeginPopup/EndPopup balanced', depth.popup, 0);
    end

    -- Owned view (the default) -- and the popup body drawn, since BeginPopup is
    -- forced open: that is the frame where the item menu runs for real.
    Sx.ui.showAll[1] = false;
    Sx.ui.search[1]  = '';
    Sx.ui._itemMenuRec = ROWS[1];
    local okR = pcall(eui.renderAllEquipTab, 'WHM', 75);
    check('S152 All Equipment renders (owned view)', okR, true);
    balanced('S153 all-equip owned');
    check('S154 the item context menu was drawn', drew.popup > 0, true);
    -- Both ticks are on the filter row now: "Usable now" and the new one.
    check('S155 two filter checkboxes drawn', drew.checkbox >= 2, true);

    -- Unowned view: the greyed-out branch of every row, plus the legend change.
    drew.checkbox = 0;
    Sx.ui.showAll[1] = true;
    check('S156 All Equipment renders (unowned view)', pcall(eui.renderAllEquipTab, 'WHM', 75), true);
    balanced('S157 all-equip unowned');

    -- ...and while SEARCHING, which force-opens every section (a different path
    -- through the tree, and the one that draws the most rows).
    Sx.ui.search[1] = 'a';
    check('S158 All Equipment renders while searching',
        pcall(eui.renderAllEquipTab, 'WHM', 75), true);
    balanced('S159 all-equip searching');
    Sx.ui.search[1] = '';
    Sx.ui.showAll[1] = false;

    -- The Wishlist window, empty and populated (the populated frame runs the row
    -- renderer, the link rows and the selected-row editor).
    wui.visible = true;
    check('S160 Wishlist window renders empty', pcall(wui.render), true);
    balanced('S161 wishlist empty');
    local wl = require('dlac\\feature\\wishlist');
    wl._reset();
    wl.entries = wl.fromRaw({
        [13795] = { name = 'Arhats Gi', note = 'Sky drop', links = {
            { job = 'WHM', set = 'Idle' }, { job = 'WHM', set = 'Gone' }, { job = 'RDM' } } },
        [99991] = { name = 'Dalmatica', links = {} },
    });
    wui._setDyn({ WHM = { Idle = { Body = { { Name = 'Arhats Gi' } } } } });
    check('S162 Wishlist window renders populated', pcall(wui.render), true);
    balanced('S163 wishlist populated');
    wl._reset();
    wui._setDyn({});
    wui.visible = false;

    Sx.buildOwned, Sx.buildAllEquip, Sx.isUsable, Sx.renderItemTooltip =
        keep[1], keep[2], keep[3], keep[4];
    Sx.ui._itemMenuRec = nil;
    package.loaded['imgui'] = nil;
    package.loaded['dlac\\gear\\gearfmt'] = keepFmt;
    package.loaded['dlac\\ui\\wishlistui'] = nil;
    package.loaded['dlac\\ui\\equippedui'] = nil;
end)();

-- ---------------------------------------------------------------------------
-- 7. Fishing modules load headless (imgui-less: fishui/fishbar return their
--    pure stubs; fishui's coverage/status sit ABOVE the guard on purpose so
--    the Automations row works even before any render).
-- ---------------------------------------------------------------------------
(function()
    local ok1, fishui = pcall(require, 'dlac\\ui\\fishui');
    check('S130 fishui loads headless', ok1 and type(fishui) == 'table', true);
    check('S131 fishui.maxLevel', fishui and fishui.maxLevel, 4);
    check('S132 fishui.status callable without deps',
        ok1 and select(1, fishui.status(nil)), 0);
    local ok2, fishbar = pcall(require, 'dlac\\ui\\fishbar');
    check('S133 fishbar loads headless', ok2 and type(fishbar) == 'table', true);
    local ok3, fw = pcall(require, 'dlac\\feature\\fishwatch');
    check('S134 fishwatch loads under the ui tree', ok3 and type(fw) == 'table', true);
    -- AutoAmmo modules: the same imgui-less contract (ammoui's row status
    -- sits above its guard, ammowatch is pure file I/O + mutators).
    local ok4, ammoui = pcall(require, 'dlac\\ui\\ammoui');
    check('S135 ammoui loads headless', ok4 and type(ammoui) == 'table', true);
    check('S136 ammoui.maxLevel', ammoui and ammoui.maxLevel, 1);
    check('S137 ammoui.status callable without deps',
        ok4 and select(1, ammoui.status(nil)), 0);
    local ok5, amw = pcall(require, 'dlac\\feature\\ammowatch');
    check('S138 ammowatch loads under the ui tree', ok5 and type(amw) == 'table', true);
    -- feature/eboxammo was deleted 2026-07-27 with AutoAmmo's E-Box section, and
    -- its /dl ebox entity probe moved into eboxtrace as `/dl debug ebox scan`
    -- (auto-ammo.md Section 10.8). Pin the module that inherited it.
    local ok6, ebt = pcall(require, 'dlac\\servers\\cexi\\modules\\ebox\\eboxtrace');
    check('S139 eboxtrace loads headless', ok6 and type(ebt) == 'table', true);
    check('S139b the moved entity probe is reachable as "scan"',
        ok6 and ebt._word('ebox scan') == 'scan' and type(ebt.scan) == 'function', true);
    local ok7, entw = pcall(require, 'dlac\\lib\\entwatch');
    check('S139c entwatch loads headless', ok7 and type(entw) == 'table', true);
    check('S139d entwatch starts with an empty registry', ok7 and #entw.debugState(), 0);
    -- Chocobo modules: the same imgui-less contract (chocoui's row status +
    -- best-per-slot math sit above its guard; chocowatch is pure file I/O).
    local ok8, chocoui = pcall(require, 'dlac\\ui\\chocoui');
    check('S139e chocoui loads headless', ok8 and type(chocoui) == 'table', true);
    check('S139f chocoui.maxLevel', chocoui and chocoui.maxLevel, 3);
    check('S139g chocoui.status callable without deps',
        ok8 and select(1, chocoui.status(nil)), 0);
    check('S139h chocoui.totalMinutes headless is the 30-minute base',
        ok8 and select(1, chocoui.totalMinutes(nil)), 30);
    local ok9, chw = pcall(require, 'dlac\\feature\\chocowatch');
    check('S139i chocowatch loads under the ui tree', ok9 and type(chw) == 'table', true);
    -- Total riding time from OWNED pieces = 30 base + summed ChocoboRidingTime,
    -- best per slot; the reference CatsEye set (Wand 30 / Silks 10 / Torque 4 /
    -- Hose 4 / Gloves 3 / Boots 3) totals 30 + 54 = 84 minutes across the 6 slots.
    if ok8 then
        local REF = {
            { Name = 'Chocobo Wand',      Slot = 'Main',  Stats = { ChocoboRidingTime = 30 } },
            { Name = 'Orange Race Silks', Slot = 'Body',  Stats = { ChocoboRidingTime = 10 } },
            { Name = 'Chocobo Torque',    Slot = 'Neck',  Stats = { ChocoboRidingTime = 4 } },
            { Name = 'Riders Hose',       Slot = 'Legs',  Stats = { ChocoboRidingTime = 4 } },
            { Name = 'Riders Gloves',     Slot = 'Hands', Stats = { ChocoboRidingTime = 3 } },
            { Name = 'Riders Boots',      Slot = 'Feet',  Stats = { ChocoboRidingTime = 3 } },
            -- a lesser Body piece: best-per-slot must keep the Silks, not this
            { Name = 'Choc. Jack Coat',   Slot = 'Body',  Stats = { ChocoboRidingTime = 5 } },
            -- riding gear in an unlisted slot never counts (Ring is not dressed)
            { Name = 'Chocobo Ring',      Slot = 'Ring',  Stats = { ChocoboRidingTime = 5 } },
        };
        local depsRef = { ownedList = function() return REF; end, haveInBags = function() return true; end };
        local minutes, slots, best = chocoui.totalMinutes(depsRef);
        check('S139j reference set totals 84 minutes (30 base + 54)', minutes, 84);
        check('S139k all six slots covered', slots, 6);
        check('S139l best-per-slot keeps the higher Body piece', best.Body and best.Body.name, 'Orange Race Silks');
        check('S139m unlisted-slot riding gear is ignored (Ring absent)', best.Ring, nil);
        check('S139n coverage level for the full set is the max (3)', chocoui.level(depsRef), 3);
    end
    -- Dig-guide scaffold helpers (issue #97): the pure rank state + ladder +
    -- general-success seams sit ABOVE the imgui guard, so they answer headless
    -- (the tab views read rankState for grey-out even before any render).
    if ok8 then
        local rs = chocoui.rankState();
        check('S139o rankState is a well-formed table', type(rs) == 'table'
            and type(rs.rank) == 'number' and type(rs.exact) == 'boolean', true);
        check('S139p a fresh char reads as a manual estimate', rs.source == 'manual' and rs.exact, false);
        check('S139q rankLadder covers 0..10 (Amateur..Expert)', (function()
            local l = chocoui.rankLadder();
            return l[0] ~= nil and l[8] ~= nil and tostring(l[9]) == 'Veteran' and tostring(l[10]) == 'Expert';
        end)(), true);
        -- clock/generalSuccess must not error headless (no client memory).
        check('S139r clock() answers a table headless', type(chocoui.clock()), 'table');
        check('S139s generalSuccess nil without a moon read', chocoui.generalSuccess(0, nil), nil);
    end
    -- By-area tab seams (issue #98): the zone list + the composed by-area rows sit
    -- ABOVE the imgui guard too. Here digcalc.db() loads the SHIPPED digdata (26
    -- zones) through the require shim, so these exercise the real composition.
    if ok8 then
        local zl = chocoui.zoneList();
        check('S139t zoneList reads the 26 enabled zones', #zl, 26);
        -- pick a real zone (id 2 = Carpenters Landing) + a max rank so nothing is
        -- gated, and a New-moon clock so mu is defined.
        local rs = { rank = 8, exact = false, label = 'Adept' };
        local clk = { moon = { percent = 0 }, dayElement = 'Fire', weatherElement = 'Fire' };
        local rows = chocoui.areaRows(2, rs, clk);
        check('S139u areaRows returns a composed view', type(rows) == 'table'
            and type(rows.name) == 'string' and type(rows.pools) == 'table', true);
        check('S139v areaRows carries the conditional drops', type(rows.conditionals), 'table');
        check('S139w each pool row is sorted by per-dig descending', (function()
            for _, pe in ipairs(rows.pools) do
                for i = 2, #pe.items do
                    if (pe.items[i - 1].perDig or 0) < (pe.items[i].perDig or 0) then return false; end
                end
            end
            return true;
        end)(), true);
        check('S139x every row carries a grey-out gate verdict', (function()
            for _, pe in ipairs(rows.pools) do
                for _, it in ipairs(pe.items) do
                    if it.gate ~= 'ok' and it.gate ~= 'locked' and it.gate ~= 'dimmed' then return false; end
                end
            end
            return true;
        end)(), true);
        -- an unknown zone id fails soft to nil, never errors.
        check('S139y areaRows on an unknown zone -> nil', chocoui.areaRows(99999, rs, clk), nil);

        -- By-item tab seams (issue #99): the searchable item index + the composed
        -- per-item sources sit above the imgui guard too, exercised against the
        -- shipped digdata (pool items PLUS the synthesised conditionals).
        local il = chocoui.itemList();
        check('S139z itemList carries pool items + the 32 conditionals', #il, 152);
        local ilByKey = {}; for _, e in ipairs(il) do ilByKey[e.key] = e; end
        -- a pool item resolves to its zone/pool sources, priced + gated.
        local plate = ilByKey['pool:3509'];   -- Plate of Heavy Metal, 22 zones
        local iv = chocoui.itemRows(plate, rs, clk);
        check('S139aa1 itemRows returns a composed pool view with sources', type(iv) == 'table'
            and iv.kind == 'pool' and type(iv.sources) == 'table' and #iv.sources > 0, true);
        check('S139aa2 every by-item source carries a grey-out gate verdict', (function()
            for _, s in ipairs(iv.sources) do
                if s.gate ~= 'ok' and s.gate ~= 'locked' and s.gate ~= 'dimmed' then return false; end
            end
            return true;
        end)(), true);
        -- a conditional crystal resolves to an all-zone view, flagged against the clock.
        local fc = ilByKey['crystal:Fire'];
        local cv = chocoui.itemRows(fc, rs, clk);
        check('S139aa3 conditional itemRows is all-zone + active under matching weather',
            cv and cv.kind == 'conditional' and cv.allZones == true and cv.active, true);
        -- a nil selection fails soft to nil, never errors.
        check('S139aa4 itemRows(nil) -> nil', chocoui.itemRows(nil, rs, clk), nil);
    end
    -- Timing rank detection (issue #100): chocowatch inverts the first-dig zone
    -- cooldown into a rank and raises the PERSISTED one-way floor, latching at
    -- max. charDir() is nil headless, so loadState/saveState are inert no-ops (the
    -- existing S139o rankState path proves that), and these exercise the wiring on
    -- the in-memory floor.
    local cwok2, cw2 = pcall(require, 'dlac\\feature\\chocowatch');
    if cwok2 and type(cw2) == 'table' and type(cw2.recordDigTiming) == 'function' then
        cw2.rankFloor = 0;
        check('CW-T1 a 20s first dig reads Adept and raises the floor',
            cw2.recordDigTiming(20) and cw2.rankFloor, 8);
        check('CW-T2 a slower (45s) dig never lowers the floor', (function()
            local r = cw2.recordDigTiming(45); return (r == false) and cw2.rankFloor;
        end)(), 8);
        check('CW-T3 reaching Expert (10s) latches max', (function()
            local r = cw2.recordDigTiming(10);
            return r == true and cw2.rankFloor == 10 and cw2._rankMaxed() == true;
        end)(), true);
        check('CW-T4 a maxed char stops detecting', cw2.recordDigTiming(15), false);
        cw2.rankFloor = 0;   -- leave module state clean for any later reader
        -- Risk-3 gate: the timing read only trusts a REAL dig this zone visit
        -- (0x063), never a foreign chat line that merely matches a dig phrase.
        if type(cw2._digGateOpen) == 'function' then
            cw2._zoneInAt, cw2._digThisZone = nil, false;
            check('CW-T5 gate shut with no zone-in', cw2._digGateOpen(), false);
            cw2._zoneInAt = 1;   -- zoned in, but no dig yet (foreign chat scenario)
            check('CW-T6 gate shut on zone-in without a dig', cw2._digGateOpen(), false);
            cw2._digThisZone = true;   -- a real 0x063 dig completed this visit
            check('CW-T7 gate opens only after a real dig', cw2._digGateOpen(), true);
            cw2._zoneInAt, cw2._digThisZone = nil, false;   -- clean up
        end
        -- resetRank (the secret /dl choco reset): wipes manual + floor + gate.
        if type(cw2.resetRank) == 'function' then
            cw2.rankManual, cw2.rankFloor = 7, 10;   -- pretend a detected/maxed state
            cw2._zoneInAt, cw2._digThisZone = 5, true;
            cw2.resetRank();
            check('CW-T8 reset wipes manual+floor and un-latches', (function()
                return cw2.rankManual == 0 and cw2.rankFloor == 0
                    and cw2._rankMaxed() == false and cw2._digGateOpen() == false;
            end)(), true);
        end
        -- Packet-based item ratchet: the 0x02D dig-obtained packet stashes an item
        -- id; the main-thread pump ratchets it against the shipped data by id (the
        -- fix for "dug an item, rank didn't move" -- text_in never saw the line).
        if type(cw2.pumpObtains) == 'function' and type(cw2.recordObtainedById) == 'function' then
            cw2.rankManual, cw2.rankFloor = 0, 0;
            -- Bag of Fruit Seeds (id 574) is diggable (rank 2 cheapest / 4 in-zone).
            check('CW-T9 recordObtainedById raises off a diggable id', (function()
                return cw2.recordObtainedById(574) and cw2.rankFloor >= 2;
            end)(), true);
            cw2.rankFloor = 0;
            check('CW-T10 a non-diggable id never ratchets', cw2.recordObtainedById(999999), false);
            -- the pump drains the queue the packet handler fills and applies it
            cw2.rankFloor = 0; cw2._obtainQueue = { 574 };
            cw2.pumpObtains();
            check('CW-T11 pumpObtains drains the queue and ratchets', (function()
                return cw2.rankFloor >= 2 and #cw2._obtainQueue == 0;
            end)(), true);
            cw2.rankManual, cw2.rankFloor = 0, 0;
        end
        -- the packet offset: item id (param0 = num[0]) = LE u16 at 0x08 (1-based
        -- 0x09/0x0A) of a 0x02A TALKNUMWORK body; id 574 must decode back to 574.
        if type(cw2._obtainIdFromPacket) == 'function' then
            local pkt = string.rep('\0', 0x08) .. string.char(574 % 256, math.floor(574 / 256));
            check('CW-T12 _obtainIdFromPacket reads param0 @ 0x08', cw2._obtainIdFromPacket(pkt), 574);
            check('CW-T13 a too-short packet -> nil', cw2._obtainIdFromPacket('\0\0'), nil);
            check('CW-T14 non-string -> nil', cw2._obtainIdFromPacket(nil), nil);
        end
    end
end)();

-- uistyle.helpLabel: the underline+hover panel-text standard (Henrik 2026-07-24)
-- -- an underlined key label that reveals its explanation on hover instead of an
-- inline paragraph. Driven by a recording mock imgui (the caller's imgui is a
-- parameter, so the helper is binding-agnostic and headless-testable).
(function()
    local usok, us = pcall(require, 'dlac\\ui\\uistyle');
    if not usok or type(us) ~= 'table' or type(us.helpLabel) ~= 'function' then
        check('US0 uistyle.helpLabel exists', false, true);
        return;
    end
    local rec = { text = nil, tip = nil, line = false };
    local dl = { AddLine = function() rec.line = true; end };
    local IM = {
        TextColored       = function(_, t) rec.text = t; end,
        GetItemRectMin    = function() return 0, 0; end,
        GetItemRectMax    = function() return 20, 10; end,
        GetWindowDrawList = function() return dl; end,
        GetColorU32       = function() return 0xFFFFFFFF; end,
        IsItemHovered     = function() return true; end,
        SetTooltip        = function(t) rec.tip = t; end,
    };
    us.helpLabel(IM, 'Total riding time:', 'Every point adds 1 minute.', { 1, 1, 1, 1 });
    check('US1 helpLabel renders the label text', rec.text, 'Total riding time:');
    check('US2 helpLabel draws the underline',    rec.line, true);
    check('US3 helpLabel shows the tip on hover',  rec.tip, 'Every point adds 1 minute.');
    -- not hovered -> no tooltip
    rec.tip = nil; IM.IsItemHovered = function() return false; end;
    us.helpLabel(IM, 'x', 'hidden', { 1, 1, 1, 1 });
    check('US4 no tooltip when not hovered', rec.tip, nil);
    -- crash-safe on a minimal binding (only TextColored -- no draw-list/hover)
    check('US5 helpLabel is crash-safe on a minimal binding',
        pcall(us.helpLabel, { TextColored = function() end }, 'y', 'z'), true);
    -- crash-safe on a nil/garbage imgui handle
    check('US6 helpLabel no-ops on a bad imgui handle',
        pcall(us.helpLabel, nil, 'y', 'z'), true);
end)();

-- ---------------------------------------------------------------------------
-- 7b. chocoui RENDER stack balance (issue #98) -- the by-area tab introduces
--     new BeginCombo/BeginTabBar/BeginTabItem pairs, exactly the class of
--     imgui-stack imbalance that crashes the client with no Lua error (the
--     floatgear S50 lesson). Stub imgui, re-require chocoui against it, drive
--     M.render with a zone SELECTED (Selectable returns true) so the pool +
--     conditional rows actually render -- AND the By item tab's item search
--     filled (issue #99) so its source rows + cross-link buttons render too --
--     and assert every stack came back to 0.
-- ---------------------------------------------------------------------------
;(function()
    local depth = { combo = 0, bar = 0, item = 0, win = 0 };
    local function nop() end
    local IM = {};
    for _, n in ipairs({ 'TextColored', 'Text', 'TextWrapped', 'SameLine', 'Spacing', 'Separator',
        'Dummy', 'Image', 'PushItemWidth', 'PopItemWidth', 'InputText', 'SetTooltip' }) do
        IM[n] = nop;
    end
    IM.BeginCombo   = function() return true; end
    IM.EndCombo     = function() depth.combo = depth.combo - 1; end
    IM.BeginTabBar  = function() depth.bar = depth.bar + 1; return true; end
    IM.EndTabBar    = function() depth.bar = depth.bar - 1; end
    IM.BeginTabItem = function() depth.item = depth.item + 1; return true; end
    IM.EndTabItem   = function() depth.item = depth.item - 1; end
    -- BeginCombo balance is only tallied when it opens; count the open here.
    local realBeginCombo = IM.BeginCombo;
    IM.BeginCombo = function(...) depth.combo = depth.combo + 1; return realBeginCombo(...); end
    IM.Button    = function() return false; end
    IM.Selectable = function() return true; end          -- pick a zone / rank / item each frame
    IM.IsItemHovered = function() return false; end
    -- fill the By item search buffer (only that field) so the match list yields
    -- a selection and the per-item source rows + cross-link buttons render.
    IM.InputText = function(label, buf)
        if label == '##chocoitemsearch' and type(buf) == 'table' then buf[1] = 'a'; end
    end
    -- floating-window API for renderSearch (the Area / Item windows)
    IM.Begin             = function() depth.win = depth.win + 1; return true; end
    IM.End               = function() depth.win = depth.win - 1; end
    IM.SetNextWindowSize = nop;

    package.loaded['imgui'] = IM;
    -- stub the two optional collaborators so render never touches files/real imgui
    package.loaded['dlac\\ui\\craftbar'] = {};            -- no onOffSwitch -> Button fallback
    package.loaded['dlac\\feature\\chocowatch'] = {
        isEnabled = function() return false; end, setEnabled = nop,
        rankManual = 0, setManualRank = nop,
        rankState = function()
            return { rank = 8, source = 'manual', exact = false, label = 'Adept', sourceLabel = 'manual' };
        end,
    };
    package.loaded['dlac\\ui\\chocoui'] = nil;
    local ok, cui = pcall(require, 'dlac\\ui\\chocoui');
    check('S139aa chocoui re-requires against a stub imgui', ok and type(cui.render), 'function');
    if ok then
        local deps = { renderIcon = nop, lookupById = function() return nil; end, itemTooltip = nop,
                       ownedList = function() return {}; end, haveInBags = function() return true; end };
        local rok, rerr = pcall(cui.render, deps, 400);
        check('S139bb render runs against the stub (zone selected)', rok, true);
        if not rok then print('   chocoui render error: ' .. tostring(rerr)); end
        check('S139cc BeginCombo/EndCombo balanced',   depth.combo, 0);
        check('S139dd BeginTabBar/EndTabBar balanced', depth.bar, 0);
        check('S139ee BeginTabItem/EndTabItem balanced', depth.item, 0);
        -- The floating search windows (Henrik 07-24): Area + Item open as separate
        -- imgui.Begin windows; every Begin must pair with an End (the floatgear
        -- rule), and both by-area/by-item content renders inside without crashing.
        if type(cui.renderSearch) == 'function' and type(cui._search) == 'table' then
            cui._search.area.open[1] = true;   -- Area window, real zone -> rows render
            cui._search.area.zoneId  = 2;      -- Carpenters' Landing
            cui._search.area.fromItem = true;  -- exercise the Back button too
            local sok1 = pcall(cui.renderSearch, deps);
            check('S139ff renderSearch runs the Area window', sok1, true);
            check('S139gg Area window Begin/End balanced', depth.win, 0);
            cui._search.area.open[1] = false;
            cui._search.item.open[1] = true;   -- Item window, search filled -> sources render
            cui._search.item.q[1]    = 'a';
            local sok2 = pcall(cui.renderSearch, deps);
            check('S139hh renderSearch runs the Item window', sok2, true);
            check('S139ii Item window Begin/End balanced', depth.win, 0);
            cui._search.item.open[1] = false;
            check('S139jj closed windows draw nothing (Begin count 0)', (function()
                depth.win = 0; pcall(cui.renderSearch, deps); return depth.win;
            end)(), 0);
            -- The OPENERS (2026-07-27). Public because the hobby bar's Chocobo tab
            -- opens these windows too -- one behaviour for both surfaces, so a
            -- bar-opened search cannot differ from a panel-opened one. The
            -- mutual exclusion is the part worth pinning: opening one search
            -- closes the other, or you get two dig windows arguing on screen.
            check('S139kk openAreaSearch opens Area', (function()
                cui._search.item.open[1] = true;
                cui.openAreaSearch();
                return cui._search.area.open[1] and not cui._search.item.open[1];
            end)(), true);
            check('S139ll openAreaSearch clears the from-Item back button',
                cui._search.area.fromItem, false);
            check('S139mm openItemSearch opens Item and closes Area', (function()
                cui.openItemSearch();
                return cui._search.item.open[1] and not cui._search.area.open[1];
            end)(), true);
            cui._search.item.open[1] = false;
            cui._search.area.open[1] = false;
        end
    end
    -- restore the real modules for any later section
    package.loaded['imgui'] = nil;
    package.loaded['dlac\\ui\\craftbar'] = nil;
    package.loaded['dlac\\feature\\chocowatch'] = nil;
    package.loaded['dlac\\ui\\chocoui'] = nil;
    require('dlac\\ui\\chocoui');
end)();

-- ---------------------------------------------------------------------------
-- 8. Automations machinery: its own module since 2026-07-18 (the noted
--    triggersui 200-local relief, extraction complete). The seams that
--    craftwatch/helmwatch/fishwatch and gearui's sync hook call must live on
--    automationsui -- and must be GONE from triggersui: a zombie forwarder
--    would split the manifest cache into two modules' copies, and the two
--    could disagree about staleness.
-- ---------------------------------------------------------------------------
(function()
    local ok, aui = pcall(require, 'dlac\\ui\\automationsui');
    check('S140 automationsui loads headless', ok and type(aui) == 'table', true);
    if not ok then return; end
    check('S141 rescanAutogear seam', type(aui.rescanAutogear), 'function');
    check('S142 manifestStale seam', type(aui.manifestStale), 'function');
    check('S143 currentFmt seam', type(aui.currentFmt), 'function');
    check('S144 manifest fmt is current (>= 8: fish ladders)',
        type(aui.currentFmt()) == 'number' and aui.currentFmt() >= 8, true);
    check('S145 renderTab entry point', type(aui.renderTab), 'function');
    -- headless no-deps safety: every entry point is a safe no-op before init/login
    check('S146 rescanAutogear is a safe no-op headless', pcall(aui.rescanAutogear), true);
    check('S147 manifestStale headless says stale (no manifest readable)',
        select(2, pcall(aui.manifestStale)), true);
    check('S148 renderTab is a safe no-op headless', pcall(aui.renderTab), true);
    -- the migration is COMPLETE: no automation seams left behind on triggersui
    local tui = require('dlac\\ui\\triggersui');
    check('S149 triggersui no longer carries rescanAutogear', tui.rescanAutogear, nil);
    check('S150 triggersui no longer carries manifestStale', tui.manifestStale, nil);
    check('S151 triggersui no longer carries renderAutomationsTab', tui.renderAutomationsTab, nil);
end)();

-- ---------------------------------------------------------------------------
-- 9. The manifest WRITER, end to end (headless): fake bags in -> autogear.lua
--    out -> re-read and assert every automation family's decisive rule. This
--    is the coverage the extraction unlocked: autoCommit lived buried in
--    triggersui behind gearui's live deps, so the fmtver-5 class of bug (the
--    writer silently aborting inside its pcall and the manifest never
--    regenerating) had no net under it. automationsui.init takes ANY deps
--    table -- so feed it a curated inventory where each pick is hand-checkable.
-- ---------------------------------------------------------------------------
(function()
    local ok, aui = pcall(require, 'dlac\\ui\\automationsui');
    if not ok then return; end   -- S140 already failed loudly
    local sep = package.config:sub(1, 1);
    local root = 'tests' .. sep .. 'tmp_autogear' .. sep;
    if sep == '\\' then os.execute('mkdir "tests\\tmp_autogear\\dlac" >nul 2>&1');
    else os.execute('mkdir -p "tests/tmp_autogear" >/dev/null 2>&1'); end

    -- One decisive case per family. We play BLM at 99 (mainLevel headless = 99).
    local INV = {
        -- iridescence: HQ beats NQ (Fire); NQ-only = tier 1 (Ice); the JOB GATE
        -- (Terra's is WHM-only on a BLM manifest -- the Foreshadow field case);
        -- universal pecking order (owned Chatoyant +2 outranks owned Iridal +1).
        { Name = 'Fire Staff',        Id = 90001, Level = 51, Slot = 'Main',  Jobs = { 'All' } },
        { Name = "Vulcan's Staff",    Id = 90002, Level = 51, Slot = 'Main',  Jobs = { 'All' } },
        { Name = 'Ice Staff',         Id = 90003, Level = 51, Slot = 'Main',  Jobs = { 'All' } },
        { Name = "Terra's Staff",     Id = 90004, Level = 51, Slot = 'Main',  Jobs = { 'WHM' } },
        { Name = 'Chatoyant Staff',   Id = 90005, Level = 75, Slot = 'Main',  Jobs = { 'All' } },
        { Name = 'Iridal Staff',      Id = 90006, Level = 71, Slot = 'Main',  Jobs = { 'All' } },
        { Name = 'Karin Obi',         Id = 90007, Level = 71, Slot = 'Waist', Jobs = { 'All' } },
        { Name = 'Hachirin-no-obi',   Id = 90008, Level = 71, Slot = 'Waist', Jobs = { 'All' } },
        -- maxmp: paired-slot dup (x2 -> BOTH ring ladders), ConvertHPtoMP
        -- counted, and a weapon battery (hold map yes, mpBest NO -- TP rule).
        { Name = 'Astral Ring',       Id = 90010, Level = 10, Slot = 'Ring',  Jobs = { 'All' },
          Stats = { MP = 12 } },
        { Name = 'Uggalepih Pendant', Id = 90011, Level = 70, Slot = 'Neck',  Jobs = { 'All' },
          Stats = { ConvertHPtoMP = 25 } },
        { Name = 'Mana Club',         Id = 90012, Level = 40, Slot = 'Main',  Jobs = { 'All' },
          Stats = { MP = 10 } },
        -- maxmp augments (fmt 12, field 07-21): the OWNED copy's augment MP
        -- and Refresh fold into mp/rf -- Hlr. Bliaut +1 reads 35+18=53 MP
        -- (and beats a flat 50), Clr. Bliaut +1 reads Refresh 1+1=2.
        { Name = 'Hlr. Bliaut +1',    Id = 90013, Level = 70, Slot = 'Body',  Jobs = { 'All' },
          Stats = { MP = 35 } },
        { Name = 'Clr. Bliaut +1',    Id = 90014, Level = 74, Slot = 'Body',  Jobs = { 'All' },
          Stats = { MP = 29, Refresh = 1 } },
        { Name = "Bunzi's Robe",      Id = 90015, Level = 74, Slot = 'Body',  Jobs = { 'All' },
          Stats = { MP = 50 } },
        -- maxmp movement yield (fmt 14): Movement+ pieces ride the mv map so
        -- the engine can let them beat a battery while MOVING.
        { Name = 'Pegasus Collar',    Id = 90016, Level = 60, Slot = 'Neck',  Jobs = { 'All' },
          Stats = { MovementSpeed = 12 } },
        -- craft: a real skill item, an anti-HQ item (BLOCKS the hq goal, tops
        -- nq), and a skill-up item (fills hq at gainFill, tops skillup).
        { Name = 'Chefs Hat',         Id = 90020, Level = 1,  Slot = 'Head',  Jobs = { 'All' },
          Stats = { CookingSkill = 1 } },
        { Name = 'Chefs Ring',        Id = 90021, Level = 1,  Slot = 'Ring',  Jobs = { 'All' },
          Stats = { AntiHQCooking = 1 } },
        { Name = 'Bonze Cape',        Id = 90022, Level = 1,  Slot = 'Back',  Jobs = { 'All' },
          Stats = { SynthSkillGain = 4 } },
        -- a main-hand latent: the Debahocho +1's Cooking +3 lives only in
        -- latentstats on AscensionXI (injected below), not in Stats.
        { Name = 'Debahocho +1',      Id = 21924, Level = 1,  Slot = 'Main',  Jobs = { 'All' },
          OneHanded = true, Type = 'Katana', Stats = { DMG = 2, Delay = 222 } },
        -- helm: Surveyor-major scoring + the semantic hat map. The hat rides
        -- its REAL id: the map is id-PINNED (the Laevateinn rule below),
        -- because the CLIENT name carries an apostrophe the catalog drops --
        -- a name-only lookup would land the catalog spelling in the manifest
        -- and LAC could never equip it (the 07-22 Mining field bug).
        { Name = 'Field Tunica',      Id = 90030, Level = 1,  Slot = 'Body',  Jobs = { 'All' },
          Stats = { HELM = 2, Surveyor = 1 } },
        { Name = "Miner's Helmet",    Id = 25560, Level = 1,  Slot = 'Head',  Jobs = { 'All' },
          Stats = { Surveyor = 1 } },
        -- fish: FishingSkill-major; Main deliberately IN (fishing weapons);
        -- Range/Ammo deliberately OUT (rod and bait are fishstate picks).
        { Name = 'Fishermans Tunica', Id = 90040, Level = 1,  Slot = 'Body',  Jobs = { 'All' },
          Stats = { FishingSkill = 1 } },
        -- The live owned record omits Stats for gear with only a fishing bonus.
        { Name = "Fisher's Rope",     Id = 11768, Level = 1,  Slot = 'Waist', Jobs = { 'All' } },
        { Name = 'Halieutica',        Id = 90041, Level = 49, Slot = 'Main',  Jobs = { 'All' },
          Stats = { FishingSkill = 2 } },
        { Name = 'Halcyon Rod',       Id = 90042, Level = 1,  Slot = 'Range', Jobs = { 'All' },
          Stats = { FishingSkill = 10 } },
        -- choco: ChocoboRidingTime-scored; Main IS in (the Chocobo Wand takes
        -- the weapon slot and is included); Range/Ammo/Ring/Waist/Head OUT.
        { Name = 'Chocobo Wand',      Id = 90060, Level = 1,  Slot = 'Main',  Jobs = { 'All' },
          Stats = { ChocoboRidingTime = 30 } },
        { Name = 'Chocobo Torque',    Id = 90061, Level = 1,  Slot = 'Neck',  Jobs = { 'All' },
          Stats = { ChocoboRidingTime = 4 } },
    };
    local byName, byId, counts = {}, {}, {};
    for _, r in ipairs(INV) do
        byName[r.Name] = r;
        byId[r.Id] = r;
        counts[r.Id] = (r.Name == 'Astral Ring') and 2 or 1;
    end
    -- The id-PIN trap (Henrik 07-21): relic stages share one display name.
    -- byName resolves 'Laevateinn' to the BASE stage (18974, NOT owned); the
    -- owned copy is the Lv75 stage 18994, reachable only through lookupById.
    -- The pinned UNIVERSAL entry must adopt it (tier 3 tops the ladder) --
    -- an unpinned name lookup would test ownership of 18974 and miss.
    local LAEV_BASE = { Name = 'Laevateinn', Id = 18974, Level = 73, Slot = 'Main', Jobs = { 'BLM' } };
    local LAEV_75   = { Name = 'Laevateinn', Id = 18994, Level = 75, Slot = 'Main', Jobs = { 'BLM' } };
    byName[LAEV_BASE.Name] = LAEV_BASE;
    byId[LAEV_BASE.Id] = LAEV_BASE; byId[LAEV_75.Id] = LAEV_75;
    counts[LAEV_75.Id] = 1;
    aui.init({
        charBase = function() return root; end,
        lookupByName = function(n) return byName[n]; end,
        lookupById = function(id) return byId[id]; end,
        ownedCounts = function() return counts; end,
        ownedList = function() return INV; end,
        allEquipList = function() return INV; end,
        haveInBags = function() return true; end,
        playerJob = function() return 'BLM'; end,
    });
    -- Private augments on the OWNED copies (fmt 12): the builder folds these
    -- through augments.ownedAugStats -- stubbed here keyed by item id.
    package.loaded['dlac\\feature\\augments'] = {
        ownedAugStats = function()
            return { [90013] = { MP = 18 }, [90014] = { Refresh = 1 } };
        end,
    };
    -- The AscensionXI pack's Debahocho +1 row (servers/ascensionxi/data/latentstats.lua).
    local savedGfx = package.loaded['dlac\\gear\\geareffects'];
    local gfx = dofile('gear/geareffects.lua');
    gfx.configure({ latents = {
        [21924] = { { stat = 'CookingSkill', add = 3, cond = 'EQUIPPED_IN_SLOT', param = 0 } },
    } });
    package.loaded['dlac\\gear\\geareffects'] = gfx;
    local fc = require('dlac\\feature\\fishcalc');
    local previousFish = fc.db();
    fc._setDb(dofile('servers/ascensionxi/data/fishdb.lua'));
    aui.rescanAutogear();
    fc._setDb(previousFish);
    package.loaded['dlac\\gear\\geareffects'] = savedGfx;

    local mpath = root .. 'dlac\\autogear.lua';
    local chunk = loadfile(mpath);
    check('S160 rescan wrote a loadable manifest', chunk ~= nil, true);
    if chunk == nil then return; end
    local m = chunk();
    check('S161 fmtver matches currentFmt', m.fmtver, aui.currentFmt());
    check('S162 manifestStale is false right after the write', aui.manifestStale(), false);
    check('S163 HQ staff beats NQ', m.staff and m.staff.Fire and m.staff.Fire.name .. '/' .. m.staff.Fire.tier,
        "Vulcan's Staff/2");
    check('S164 NQ-only element is tier 1', m.staff.Ice and m.staff.Ice.tier, 1);
    check('S165 JOB GATE: a WHM-only staff stays OFF a BLM manifest (the Foreshadow case)',
        m.staff.Earth, nil);
    check('S166 universal pecking order: the id-PINNED +3 relic tops +2',
        type(m.universal) == 'table' and m.universal.name .. '/' .. m.universal.tier, 'Laevateinn/3');
    check('S166b universals LADDER rides the manifest in preference order (v82/fmt 10)',
        type(m.universals) == 'table' and #m.universals == 3
        and table.concat({ m.universals[1].name, m.universals[2].name, m.universals[3].name }, '>'),
        'Laevateinn>Chatoyant Staff>Iridal Staff');
    check('S166c id-PIN adopts the OWNED Lv75 stage, not the byName base (Level proves the record)',
        m.universals[1].level, 75);
    check('S167 elemental obi picked', m.obi and m.obi.Fire and m.obi.Fire.name, 'Karin Obi');
    check('S168 universal obi picked', type(m.obiUniversal) == 'table' and m.obiUniversal.name,
        'Hachirin-no-obi');
    check('S169 mp hold map: lowercased + ConvertHPtoMP counted',
        (m.mp['uggalepih pendant'] or 0) .. '/' .. (m.mp['astral ring'] or 0) .. '/' .. (m.mp['mana club'] or 0),
        '25/12/10');
    check('S169b augment MP folds into the hold map (35+18)',
        m.mp['hlr. bliaut +1'], 53);
    check('S169c augment Refresh folds into rf (1 native + 1 aug)',
        m.rf and m.rf['clr. bliaut +1'], 2);
    check('S169d the augmented copy TOPS the body ladder (53 beats the flat 50)',
        m.mpBest.body and m.mpBest.body[1].name .. '/' .. m.mpBest.body[1].mp, 'Hlr. Bliaut +1/53');
    check('S169e the rung carries its refresh',
        (function()
            for _, r in ipairs(m.mpBest.body or {}) do
                if r.name == 'Clr. Bliaut +1' then return r.rf; end
            end
        end)(), 2);
    check('S169f movement map built (fmt 14)', m.mv and m.mv['pegasus collar'], 12);
    check('S169g movement piece with no MP stays OUT of the ladders',
        (function()
            for _, r in ipairs(m.mpBest.neck or {}) do
                if r.name == 'Pegasus Collar' then return 'in ladder'; end
            end
            return 'out';
        end)(), 'out');
    check('S169h movement-yield setting defaults off and serializes', m.mpMoveYield, false);
    check('S170 an x2 battery fills BOTH ring ladders',
        m.mpBest.ring1 and m.mpBest.ring1[1].name == 'Astral Ring'
        and m.mpBest.ring2 and m.mpBest.ring2[1].name == 'Astral Ring', true);
    check('S171 weapon batteries stay OUT of mpBest (TP preservation)', m.mpBest.main, nil);
    check('S172 craft skill gear tops its slot hq ladder',
        m.craft.head and m.craft.head.Cooking and m.craft.head.Cooking.hq
        and m.craft.head.Cooking.hq[1].name .. '/' .. m.craft.head.Cooking.hq[1].score, 'Chefs Hat/10');
    check('S173a anti-HQ gear tops the nq goal',
        m.craft.ring1 and m.craft.ring1.Cooking and m.craft.ring1.Cooking.nq
        and m.craft.ring1.Cooking.nq[1].name .. '/' .. m.craft.ring1.Cooking.nq[1].score, 'Chefs Ring/100');
    check('S173b ...and is BLOCKED from the hq goal', m.craft.ring1.Cooking.hq, nil);
    check('S174a skill-up gear fills hq at gainFill (never beats real skill gear)',
        m.craft.back and m.craft.back.Cooking and m.craft.back.Cooking.hq
        and m.craft.back.Cooking.hq[1].name .. '/' .. m.craft.back.Cooking.hq[1].score, 'Bonze Cape/1');
    check('S174b ...and tops the skillup goal at full weight',
        m.craft.back.Cooking.skillup and m.craft.back.Cooking.skillup[1].score, 40);
    local deba = nil;
    for _, ci in ipairs(m.craftItems or {}) do
        if ci.name == 'Debahocho +1' then deba = ci; end
    end
    check('S174c a main-hand latent reaches Nexus\'s craft list (Debahocho +1, Cooking +3)',
        deba and deba.slot .. '/' .. tostring(deba.sk.Cooking) .. '/' .. tostring(deba.twoHand), 'main/3/false');
    check('S174d ...and tops the Main cooking ladder',
        m.craft.main and m.craft.main.Cooking and m.craft.main.Cooking.hq
        and m.craft.main.Cooking.hq[1].name .. '/' .. m.craft.main.Cooking.hq[1].score, 'Debahocho +1/30');
    check('S175 helm ladder is Surveyor-major (surv*10 + helm)',
        m.helm and m.helm.body and m.helm.body[1].name .. '/' .. m.helm.body[1].score, 'Field Tunica/12');
    check('S176 helm hat map: id-PIN adopts the DB record -- the CLIENT spelling, not the catalog\'s',
        m.helm.hats and m.helm.hats.Mining and m.helm.hats.Mining.name .. '/' .. m.helm.hats.Mining.surv,
        "Miner's Helmet/1");
    check('S177 fish ladder is FishingSkill-major (x1000)',
        m.fish and m.fish.body and m.fish.body[1].name .. '/' .. m.fish.body[1].score,
        'Fishermans Tunica/1000');
    check('S177b bite-time gear reaches the waist ladder without fishing skill',
        m.fish.waist and m.fish.waist[1].name, "Fisher's Rope");
    local dispatch = require('dlac\\dispatch');
    local oldManifest = dispatch._autoOverride;
    dispatch._autoOverride = m;
    local function outfit(enabled, status)
        return dispatch._fishOverlayFor({ enabled = enabled }, { player = { MainJobSync = 1, Status = status } });
    end
    check('S177c a level 1 fisher wears the rope while idle', (outfit(true, 'Idle') or {}).Waist, "Fisher's Rope");
    check('S177d fishing releases the waist in combat', outfit(true, 'Engaged'), nil);
    check('S177e fishing releases the waist when off', outfit(false, 'Idle'), nil);
    dispatch._autoOverride = oldManifest;
    check('S178 fishing WEAPONS ride the Main fish ladder',
        m.fish.main and m.fish.main[1].name, 'Halieutica');
    check('S179 rods stay OUT of the fish ladders (fishstate owns rod+bait)', m.fish.range, nil);
    check('S179b choco ladder is ChocoboRidingTime-scored (the Wand tops Main)',
        m.choco and m.choco.main and m.choco.main[1].name .. '/' .. m.choco.main[1].score, 'Chocobo Wand/30');
    check('S179c choco Neck ladder carries the ride value on the rung',
        m.choco and m.choco.neck and m.choco.neck[1].ride, 4);
    check('S179d riding gear in an unlisted slot stays OUT (Range/Ammo/Head/Ring/Waist)',
        m.choco and m.choco.range, nil);
    check('S180 craftGoal is always one of the three goals',
        m.craftGoal == 'hq' or m.craftGoal == 'nq' or m.craftGoal == 'skillup', true);

    -- Numeric gathering uses the real writer, including job/bag eligibility.
    local constants = require('dlac\\gear\\serverpack').manifest().const;
    local oldModel, oldBase = constants.helmModel, constants.helmBreakBase;
    constants.helmModel, constants.helmBreakBase = 'extra-rolls', 50;
    for _, rec in ipairs({
        { Name = 'Numeric Field', Id = 91001, Level = 1, Slot = 'Body', Jobs = { 'All' }, Stats = { MiningExtraRoll = 10, HelmBreakReduction = 5 } },
        { Name = 'Numeric Worker', Id = 91002, Level = 1, Slot = 'Body', Jobs = { 'All' }, Stats = { MiningExtraRoll = 20, HelmBreakReduction = 10 } },
        { Name = 'Numeric Worker +1', Id = 91003, Level = 1, Slot = 'Body', Jobs = { 'All' }, Stats = { MiningExtraRoll = 40, HelmBreakReduction = 10 } },
        { Name = 'Stored upgrade', Id = 91004, Level = 1, Slot = 'Body', Jobs = { 'All' }, Stats = { MiningExtraRoll = 100 } },
        { Name = 'Wrong job', Id = 91005, Level = 1, Slot = 'Head', Jobs = { 'WAR' }, Stats = { MiningExtraRoll = 100 } },
        { Name = 'Numeric Cap', Id = 91006, Level = 1, Slot = 'Head', Jobs = { 'All' }, Stats = { MiningExtraRoll = 20, HelmBreakReduction = 10 } },
    }) do
        INV[#INV + 1] = rec; byId[rec.Id] = rec; byName[rec.Name] = rec; counts[rec.Id] = 1;
    end
    local numericDeps = {
        charBase = function() return root; end,
        lookupByName = function(n) return byName[n]; end,
        lookupById = function(id) return byId[id]; end,
        ownedCounts = function() return counts; end,
        ownedList = function() return INV; end,
        allEquipList = function() return INV; end,
        haveInBags = function(rec) return rec.Id ~= 91004; end,
        playerJob = function() return 'BLM'; end,
    };
    aui.init(numericDeps);
    aui.rescanAutogear();
    local numeric = assert(loadfile(mpath))();
    check('AXS1 writer emits numeric model', numeric.helm.model, 'extra-rolls');
    local mining = numeric.helm.categories and numeric.helm.categories.Mining or {};
    check('AXS2 Worker +1 outranks Worker and Field; stored upgrade excluded', mining.body and mining.body[1].name, 'Numeric Worker +1');
    check('AXS3 head excludes wrong job', mining.head and mining.head[1].name, 'Numeric Cap');
    check('AXS4 no CEXI category hat map', numeric.helm.hats, nil);
    check('AXS5 numeric value survives serialization', mining.body and mining.body[1].roll, 40);

    local oldImgui = package.loaded.imgui;
    local oldHelmui = package.loaded['dlac\\ui\\helmui'];
    local text = {};
    local IM = setmetatable({}, { __index = function() return function() return false; end; end });
    IM.TextColored = function(_, value) text[#text + 1] = string.format(value); end;
    IM.TextWrapped = function(value) text[#text + 1] = string.format(value); end;
    IM.TextUnformatted = function(value) text[#text + 1] = value; end;
    IM.CalcTextSize = function() return 10; end;
    local boxes = {};
    IM.Checkbox = function(label) boxes[#boxes + 1] = label; return false; end;
    package.loaded.imgui = IM;
    local hw = require('dlac\\feature\\helmwatch');
    local previousCategory = hw.getGather();
    hw.selectGather('Mining'); hw._setManifest(numeric);
    local numericUi = dofile('ui/helmui.lua');
    package.loaded['dlac\\ui\\helmui'] = numericUi;
    check('AXS6 numeric panel renders', pcall(numericUi.render, numericDeps, 900), true);
    local numericBar = dofile('ui/helmbar.lua');
    check('AXS7 numeric bar renders', pcall(numericBar.renderContent, 600), true);
    -- The AscensionXI HELM settings (2026-10-12) render on AXI only.
    local boxText = table.concat(boxes, '\n');
    check('AXS23 AXI panel offers Always on', boxText:find('Always on##helmalwayson', 1, true) ~= nil, true);
    check('AXS24 AXI panel offers Show HELM badge', boxText:find('Show HELM badge##helmbadge', 1, true) ~= nil, true);
    constants.helmModel = oldModel;
    boxes = {};
    local keptText = text;
    text = {};
    check('AXS25 the CEXI panel still renders', pcall(numericUi.render, numericDeps, 900), true);
    text = keptText;
    check('AXS26 other servers do not show the AXI settings',
        table.concat(boxes, '\n'):find('helmalwayson', 1, true) or table.concat(boxes, '\n'):find('helmbadge', 1, true), nil);
    constants.helmModel = 'extra-rolls';
    local rendered = table.concat(text, '\n');
    check('AXS8 displays numeric planned bonuses', rendered:find('Extra rolls +60%', 1, true) ~= nil, true);
    check('AXS9 removes CEXI claims', rendered:find('Surveyor') or rendered:find('VP:') or rendered:find('Plain') or rendered:find('tools break anyway'), nil);
    local sp = require('dlac\\gear\\serverpack');
    local oldService = sp.service('gathering');
    local service = dofile('servers/ascensionxi/modules/helm/init.lua');
    local points = service.points;
    local oldSend = points._send;
    local request;
    local requests = 0;
    points.reset();
    points._send = function(packet) request = packet; requests = requests + 1; return true; end;
    IM.CollapsingHeader = function() return true; end;
    text = {};
    check('AXS10 AXI progression renders before balance is known', pcall(numericUi.render, numericDeps, 900), true);
    check('AXS19 unknown skill row is blank', table.concat(text, '\n'):find('Mining\n \n--', 1, true) ~= nil, true);
    local function p16(n) return string.char(n % 256, math.floor(n / 256)); end;
    local payload = p16(1) .. p16(0) .. string.char(request[13], request[14], request[15], request[16])
        .. p16(12345) .. p16(0) .. p16(200) .. p16(630) .. p16(1000) .. p16(169);
    points.onPacket('\224\15\0\0' .. string.char(0x80, request[6], 0, 0) .. payload
        .. string.rep('\0', 484)); -- Ashita backing buffer, 28-byte wire frame
    check('AXS11 AXI narrow progression renders', pcall(numericUi.render, numericDeps, 600), true);
    local buttons, positions = {}, {};
    IM.Button = function(label) buttons[#buttons + 1] = label; return false; end;
    IM.SameLine = function(x) positions[#positions + 1] = x; end;
    local barStart = #text;
    check('AXS12 AXI bar renders balance', pcall(numericBar.renderContent, 600), true);
    check('AXS20 AXI switch centered without category buttons', positions[1], 277);
    check('AXS21 no category or refresh buttons', table.concat(buttons, '\n'):find('##hb_')
        or table.concat(buttons, '\n'):find('Refresh'), nil);
    local barText = {}; for i = barStart + 1, #text do barText[#barText + 1] = text[i]; end;
    check('AXS22 compact AXI bar shows points, two bonuses and the storage switches', table.concat(barText, '\n'),
        'HELM points: 12345\nExtra rolls: +60%\nTool break: -20 pp\nMove gathered items into:');
    rendered = table.concat(text, '\n');
    for _, label in ipairs({ 'HELM points: unknown', 'HELM points: 12345', '2500 points', '10000 points',
        'Field Cap', 'Worker Cap', 'Worker +1 (reserved)', 'Unavailable', 'Rock Bottom', 'Branch Manager', 'Grass Roots' }) do
        check('AXS13 progression shows ' .. label, rendered:find(label, 1, true) ~= nil, true);
    end
    check('AXS14 shared points refresh is debounced', requests, 1);
    check('AXS15 AXI progression excludes CEXI gear and currency', rendered:find('Surveyor') or rendered:find('Venture') or rendered:find('Plain'), nil);
    for _, label in ipairs({ 'Extra roll chance: 60%', 'Success chance per band', 'Skill', 'Band 5', '75.4%', '54.5%', 'Locked' }) do
        check('AXS17 skill table shows ' .. label, rendered:find(label, 1, true) ~= nil, true);
    end
    check('AXS27 skill table sits above the gear grid',
        (rendered:find('Success chance per band', 1, true) or math.huge) < (rendered:find('Field Gear', 1, true) or 0), true);
    for _, label in ipairs({ 'Planned gathering outfit', 'Purchases and upgrades:', 'Green =', 'Each 100%', 'These totals describe',
        'pick a category (on the hobby bar)', 'Field gear quests', 'WEARING', '%%' }) do
        check('AXS18 removed explanation ' .. label, rendered:find(label, 1, true), nil);
    end
    local gate = require('dlac\\lib\\featuregate');
    local oldFeatures = gate._packFeatures;
    gate._packFeatures = dofile('servers/ascensionxi/features.lua');
    local filtered = aui.listRows();
    local keys = {};
    for _, row in ipairs(filtered) do keys[#keys + 1] = row.key; end
    table.sort(keys);
    check('AXS16 AXI helper list contains only gathering, digging, fishing and MaxMP', table.concat(keys, ','), 'choco,fish,helm,maxmp');
    gate._packFeatures = oldFeatures;
    points._send = oldSend; points.reset();
    sp.provide('gathering', oldService);
    hw.selectGather(previousCategory); hw._setManifest(m);
    package.loaded.imgui = oldImgui;
    package.loaded['dlac\\ui\\helmui'] = oldHelmui;
    constants.helmModel, constants.helmBreakBase = oldModel, oldBase;

    os.remove(mpath);
    if sep == '\\' then
        os.execute('rmdir "tests\\tmp_autogear\\dlac" >nul 2>&1');
        os.execute('rmdir "tests\\tmp_autogear" >nul 2>&1');
    else
        os.execute('rm -rf "tests/tmp_autogear" >/dev/null 2>&1');
    end
end)();

-- ---------------------------------------------------------------------------
-- 10. The Arbiter Priority section (ADR 0012, step 2 / issue #49): priorityui is
--     its OWN module (the helmui/fishui pattern -- keeps automationsui's local
--     budget clear), rendered from the Automations list view. Same imgui-less
--     contract: the pure display seams (SOURCE/HINT/statusText/buildRows) sit
--     above the render guard, and arbwatch (the arbstate writer) loads headless.
-- ---------------------------------------------------------------------------
(function()
    local ok, pui = pcall(require, 'dlac\\ui\\priorityui');
    check('S190 priorityui loads headless', ok and type(pui) == 'table', true);
    if not ok then return; end
    -- render lives BELOW the imgui guard (nil headless, like fishui/ammoui); the
    -- pure display seams above it are what the smoke can exercise.
    check('S191 priorityui exposes the pure display seams', type(pui.buildRows), 'function');
    -- source/control hints exist for EVERY row the engine can rank -- driven off
    -- the real default order, so a new claimant cannot ship with a blank hover.
    local aw = require('dlac\\feature\\arbwatch');
    check('S192 every row has a source/control hint', (function()
        for _, n in ipairs(aw.defaultOrder()) do
            if type(pui.SOURCE[n]) ~= 'string' or pui.SOURCE[n] == '' then return n; end
            if type(pui.HINT[n]) ~= 'string' or pui.HINT[n] == '' then return n .. ' (hint)'; end
        end
        return true;
    end)(), true);
    -- statusText reflects live claim state (a claiming row is not "idle/off").
    check('S193 armed craft reads as claiming', pui.statusText('Craft', { craft = true }), 'claiming: armed');
    check('S194 AutoAmmo stands down while fishing is live',
        pui.statusText('AutoAmmo', { ammo = { on = true }, fishing = true }), 'standing down: fishing live');
    check('S195 the Triggers floor is always on', pui.statusText('Triggers', {}), 'floor -- always on');
    -- DISPLAY LABELS (2026-07-28, Henrik: "I don't mind its name being that
    -- internally, but not in the GUI"). buildRows still yields the IDENTITY as
    -- r.name -- it keys the imgui id, the drag, SOURCE/HINT and arbstate's saved
    -- order -- and the renderer draws pui.label(r.name) instead. One map, in
    -- gear/arbiter, shared with the Arbiter Monitor and /dl prio + /dl why.
    check('S195b the Priority list LABELS the ammo claimant, never its identity',
        pui.label('AutoAmmo'), 'Ammo rule');
    check('S195c an unmapped claimant labels as itself', pui.label('MaxMP'), 'MaxMP');
    check('S195d buildRows still carries the IDENTITY (SOURCE/HINT/arbstate key on it)', (function()
        for _, r in ipairs(pui.buildRows(aw.defaultOrder(), {})) do
            if r.name == 'AutoAmmo' then return true; end
        end
        return false;
    end)(), true);
    -- The Arbiter Monitor names claimants in its legend chips and slot hovers --
    -- same map, so the two windows can never disagree.
    check('S195e the Arbiter Monitor shares the map', (function()
        local oka, amu = pcall(require, 'dlac\\ui\\arbmonui');
        if not oka or type(amu) ~= 'table' then return 'arbmonui failed to load'; end
        local okb, arb = pcall(require, 'dlac\\gear\\arbiter');
        return okb and arb.claimantLabel('AutoAmmo') == pui.label('AutoAmmo');
    end)(), true);
    -- buildRows: only the Triggers floor is non-draggable now (step 3 folded the
    -- Locks veto into the list). Locks drags but stays a SPECIAL row (distinct
    -- color); the six claimants drag.
    local rows = pui.buildRows(aw.defaultOrder(), {});
    check('S196 buildRows yields a row per rank', #rows, #aw.defaultOrder());
    -- Naked (ADR 0021) is an ordinary draggable row: "naked except my pins" is a
    -- drag, so the day it becomes fixed the feature loses its escape hatch.
    check('S196b Naked leads the CLAIMANTS and drags (row 1 is the ADR 0024 ceiling)', (function()
        return rows[1].name == 'Disabled' and rows[1].draggable == false
           and rows[2].name == 'Naked' and rows[2].draggable == true;
    end)(), true);
    -- The ceiling: a fixed, special row that reports how many slots it holds.
    check('S196b2 the Disabled ceiling is fixed, special, and reports its count', (function()
        local off = pui.buildRows({ 'Disabled' }, { disabled = 0 })[1];
        local on  = pui.buildRows({ 'Disabled' }, { disabled = 3 })[1];
        return off.active == false and on.active == true
           and on.special == true and on.draggable == false
           and on.status ~= off.status and on.status ~= '?' and off.status ~= '?';
    end)(), true);
    check('S196c the Naked row reports its live state', (function()
        local on  = pui.buildRows({ 'Naked' }, { naked = true })[1];
        local off = pui.buildRows({ 'Naked' }, { naked = false })[1];
        return on.active == true and off.active == false
           and on.status ~= off.status and on.status ~= '?' and off.status ~= '?';
    end)(), true);
    check('S197 Locks is a draggable veto row; only Triggers is fixed', (function()
        local byName = {};
        for _, r in ipairs(rows) do byName[r.name] = r; end
        return byName.Locks.draggable == true and byName.Locks.special == true
           and byName.Triggers.draggable == false and byName.Triggers.special == true
           and byName.AutoAmmo.draggable == true;
    end)(), true);
    -- arbwatch loads under the ui tree and its pure move rule holds headless.
    check('S198 arbwatch loads headless', type(aw), 'table');
    -- Indices follow the live default order, so they move when a row is added --
    -- find the floor rather than hardcode its position.
    local function idxOf(name)
        for i, n in ipairs(aw.defaultOrder()) do if n == name then return i; end end
    end
    check('S199 arbwatch.moveClaimant refuses to drag the Triggers floor',
        aw.moveClaimant(aw.defaultOrder(), idxOf('Triggers'), -1), nil);
    -- S199b: the Locks veto drags -- raising it one step swaps it above Pins, and
    -- it never displaces the floor. (Naked sits above both since v122.)
    check('S199b Locks drags up past Pins', (function()
        local moved = aw.moveClaimant(aw.defaultOrder(), idxOf('Locks'), -1);
        if moved == nil then return false; end
        local li, pi;
        for i, n in ipairs(moved) do if n == 'Locks' then li = i; elseif n == 'Pins' then pi = i; end end
        return li == pi - 1;
    end)(), true);
    check('S199c Locks drags down under AutoAmmo', (function()
        local moved = aw.moveClaimant(aw.defaultOrder(), idxOf('Locks'), 1);
        if moved == nil then return false; end
        local li, ai;
        for i, n in ipairs(moved) do if n == 'Locks' then li = i; elseif n == 'AutoAmmo' then ai = i; end end
        return li == ai + 1;
    end)(), true);
end)();

-- ---------------------------------------------------------------------------
-- 11. ENGINE-NATIVE SLOT LOCKS (issue #58 / PRD #57): the lock path is engine-
--     native only -- it no longer sabotages the slot at the LAC layer with
--     /lac disable, which was defeating the Arbiter's punch-through (a pin that
--     outranks Locks could never dress a /lac-disabled slot). These pin the
--     retirement at the queued-command seam -- assert the EXACT command strings
--     each UI action queues -- so the legacy dependency cannot silently return.
-- ---------------------------------------------------------------------------
(function()
    -- (a) THE LOCK ACTION -- equipToSlot's lock mode runs through the cmdqueue.
    --     gearui captured the cmdqueue MODULE TABLE at load, so mutating its
    --     enqueue records exactly what the lock action queues (the auto-equip
    --     queued-/lac-command prior art). Must queue the ENGINE lock + native
    --     /equip and NOTHING at the /lac layer.
    local cmdq = require('dlac\\lib\\cmdqueue');
    local realEnqueue = cmdq.enqueue;
    local rec = {};
    cmdq.enqueue = function(_, c) rec[#rec + 1] = c; end
    S.equipToSlot('Head', "Genbu's Kabuto", true, false, false);   -- lock, not free, not already locked
    cmdq.enqueue = realEnqueue;
    local joined = table.concat(rec, ' | ');
    check('S200 lock action queues the engine lock', string.find(joined, '/dl lock head on', 1, true) ~= nil, true);
    check('S201 lock action equips via native /equip', string.find(joined, '/equip head', 1, true) ~= nil, true);
    check('S202 lock action queues NO /lac disable (engine-native only)',
        string.find(joined, '/lac disable', 1, true), nil);
    check('S203 lock action touches the /lac layer not at all',
        string.find(joined, '/lac ', 1, true), nil);

    -- already-locked lock action: re-equips only (no re-lock spam), still no /lac.
    rec = {};
    cmdq.enqueue = function(_, c) rec[#rec + 1] = c; end
    S.equipToSlot('Head', "Genbu's Kabuto", true, false, true);
    cmdq.enqueue = realEnqueue;
    check('S204 already-locked lock re-equips only, no /lac',
        #rec == 1 and string.find(rec[1], '/equip head', 1, true) ~= nil, true);

    -- (b) FREE EQUIP + UNLOCK go through equippedui's render + AshitaCore's
    --     command queue (not the cmdqueue). Drive renderEquippedTab against a
    --     stub imgui + a recording AshitaCore -- the floatgear section's
    --     re-require pattern -- and read back the exact commands. Free equip
    --     KEEPS its global /lac pair (the scope boundary this change must not
    --     cross); unlock KEEPS /lac enable (the legacy heal).
    local nop = function() end
    local IM = setmetatable({}, { __index = function() return nop; end });
    IM.GetContentRegionAvail = function() return 620; end
    IM.BeginChild = function() return true; end
    IM.Button     = function() return false; end
    IM.Checkbox   = function() return false; end
    IM.IsItemHovered = function() return false; end
    IM.InputText  = function() return false; end
    IM.SliderFloat = function() return false; end

    local queued = {};
    local recAshita = { GetChatManager = function()
        return { QueueCommand = function(_, _, c) queued[#queued + 1] = c; end };
    end };

    -- re-require equippedui so its captured imgui is the stub (host.register
    -- replaces in place -- tab order is untouched). Stub the services its render
    -- touches (the real ones captured the nil imgui at load).
    package.loaded['imgui'] = IM;
    -- gearfmt captured an EARLIER section's stub (a fixed field list), so its
    -- wrapped-text helper dies mid-render on a name that list never had -- and the
    -- pcall'd drives below would swallow it. Re-require gearfmt against THIS
    -- block's catch-all stub so the render runs to completion; without that, an
    -- "ok" assertion on the render can never be true and the NKU* checks below
    -- (the only thing that catches a nil global in the toolbar) are untestable.
    package.loaded['dlac\\gear\\gearfmt'] = nil;
    package.loaded['dlac\\ui\\equippedui'] = nil;
    local eqOk = pcall(require, 'dlac\\ui\\equippedui');
    check('S205 equippedui re-requires against a stub imgui', eqOk, true);
    local eqmod = host.get('equipped');
    local render = eqmod and eqmod.tabs and eqmod.tabs[1] and eqmod.tabs[1].render;
    check('S206 the Equipped tab render is reachable', type(render), 'function');

    if eqOk and type(render) == 'function' then
        local Sx = host.services;
        local keep = { Sx.renderSlotGrid, Sx.renderStatsPanel, Sx.renderSortCombo,
            Sx.candidatesForSlot, Sx.sortForDisplay, Sx.getEquippedId, Sx.displayName,
            Sx.lookupById, Sx.engineLocks };
        Sx.renderSlotGrid  = nop;  Sx.renderStatsPanel = nop;  Sx.renderSortCombo = nop;
        Sx.candidatesForSlot = function() return {}; end
        Sx.sortForDisplay  = function(l) return l or {}; end
        Sx.getEquippedId   = function() return nil; end
        Sx.displayName     = function() return 'X'; end
        Sx.lookupById      = function() return nil; end
        Sx.engineLocks     = function() return {}; end

        local realAshita = AshitaCore;
        AshitaCore = recAshita;
        local u = Sx.ui;
        u.showStats = false;  u._gearFloat = false;  u.altSearch = { '' };

        -- THE LOCKED-SLOT CROSS on the TAB (2026-08-06). Checked here and not
        -- only on the floating bar, because the point of the shared service is
        -- that the two views agree -- and a tab that quietly stopped passing
        -- the hook would leave "they agree" true and worthless.
        local keptEnc, keptGrid = Sx.encumbered, Sx.renderSlotGrid;
        local tabOpts = nil;
        Sx.encumbered = function(idx) return idx == 4; end;     -- Head only
        Sx.renderSlotGrid = function(_, _, _, _, _, _, _, _, opts) tabOpts = opts; end
        pcall(render, 'WHM', 75);
        check('EQX1 the tab hands the grid a cross hook',
            type(tabOpts) == 'table' and type(tabOpts.crossOf) == 'function'
                and type(tabOpts.noteOf) == 'function', true);
        check('EQX2 it crosses the locked slot and only that one',
            tabOpts.crossOf({ label = 'Head', equip = 4 }) == true
                and tabOpts.crossOf({ label = 'Body', equip = 5 }) == false, true);
        check('EQX3 the tab and the bar say the SAME words',
            tabOpts.noteOf({ label = 'Head', equip = 4 }) == Sx.ENCUMBERED_NOTE
                and tabOpts.noteOf({ label = 'Body', equip = 5 }) == nil, true);
        Sx.encumbered, Sx.renderSlotGrid = keptEnc, keptGrid;

        -- FREE EQUIP (ADR 0024). It used to fire the global /lac disable, which
        -- under the NATIVE engine talks to a LuaAshitacast that is no longer
        -- doing the equipping -- the switch did nothing at all in the mode we
        -- ship. It now drives dlac's own ceiling through S.setEngineFreeEquip,
        -- and the box is drawn from the ENGINE MIRROR, so these drive a click
        -- rather than the retired ui._freePrev edge.
        local keptFE = { Sx.engineDisabled, Sx.setEngineFreeEquip };
        local dzState, feCalls = {}, {};
        Sx.engineDisabled     = function() return dzState; end
        Sx.setEngineFreeEquip = function(on) feCalls[#feCalls + 1] = (on == true); end
        local keptCb0 = IM.Checkbox;
        IM.Checkbox = function(label, t)
            if label == 'Free equip' then t[1] = not t[1]; return true; end
            return false;
        end
        u.eqSelected = nil;
        u.lockEquipped = { false };  u._lockPrev = false;
        queued, feCalls = {}, {};
        local okFE = pcall(render, 'WHM', 75);          -- nothing disabled -> the click ARMS
        check('S207 Free equip ON arms dlac\'s own ceiling', okFE and #feCalls == 1 and feCalls[1] == true, true);
        check('S207b and no /lac disable goes out any more (it was inert in native mode)',
            string.find(table.concat(queued, ' | '), '/lac disable', 1, true), nil);

        -- FREE EQUIP off: releases the ceiling AND the engine locks (unchanged).
        dzState = { main = true, head = true };         -- armed -> the box draws checked
        queued, feCalls = {}, {};
        pcall(render, 'WHM', 75);
        check('S208 Free equip OFF releases it', #feCalls == 1 and feCalls[1] == false, true);
        check('S209 Free equip OFF releases engine locks',
            string.find(table.concat(queued, ' | '), '/dl lock all off', 1, true) ~= nil, true);

        IM.Checkbox = keptCb0;
        dzState = {};
        Sx.engineDisabled, Sx.setEngineFreeEquip = keptFE[1], keptFE[2];

        -- THE UNLOCK ACTION: unchecking "Lock when equipped" queues the engine
        -- unlock AND the legacy /lac enable heal (a no-op for clean users, a
        -- cleanup for anyone carrying a stale disable from the old lock path).
        u.eqSelected = 'Head';
        u.freeEquip = { false };  u._freePrev = false;      -- no free-equip edge
        u.lockEquipped = { false };  u._lockPrev = true;    -- the unlock edge
        queued = {};
        pcall(render, 'WHM', 75);
        local ujoin = table.concat(queued, ' | ');
        check('S210 unlock queues the engine unlock', string.find(ujoin, '/dl lock head off', 1, true) ~= nil, true);
        check('S211 unlock queues NO /lac command (the legacy heal died in the purge)',
            string.find(ujoin, '/lac ', 1, true), nil);

        -- NKU. The Naked switch (ADR 0021), driven through the REAL render.
        -- This is the only thing that catches an unknown Lua name in that block:
        -- an unknown name is a silent nil GLOBAL, invisible to a load test, and
        -- the renders above are pcall'd -- so these assert the pcall RESULT.
        local keptN = { Sx.engineNaked, Sx.setEngineNaked, Sx.isNative };
        local nakedState, setCalls = false, {};
        Sx.engineNaked    = function() return nakedState; end
        Sx.setEngineNaked = function(on) setCalls[#setCalls + 1] = (on == true); end
        Sx.isNative       = function() return false; end
        u.eqSelected = nil;
        u.freeEquip = { false };  u._freePrev = false;
        u.lockEquipped = { false };  u._lockPrev = false;

        local okN = pcall(render, 'WHM', 75);
        check('NKU1 the Equipped toolbar renders with the Naked switch present', okN, true);

        nakedState = true;                                  -- armed: the red state line draws
        local reds = 0;
        local keptTC = IM.TextColored;
        IM.TextColored = function(_, t)
            if type(t) == 'string' and string.find(t, 'NAKED', 1, true) then reds = reds + 1; end
        end
        local okN2 = pcall(render, 'WHM', 75);
        check('NKU2 it renders while ARMED too', okN2, true);
        check('NKU2b and says so on the toolbar', reds >= 1, true);

        -- Clicking it calls the ONE door (only the naked checkbox reports a click,
        -- so Free equip and Floating equipment are not disturbed).
        local keptCb = IM.Checkbox;
        IM.Checkbox = function(label, t)
            if type(label) == 'string' and string.find(label, 'eqnaked', 1, true) then
                t[1] = false; return true;                  -- unchecking an armed switch
            end
            return false;
        end
        setCalls = {};
        local okN3 = pcall(render, 'WHM', 75);
        check('NKU3 clicking the switch renders cleanly', okN3, true);
        check('NKU3b and calls setEngineNaked(false)',
            #setCalls == 1 and setCalls[1] == false, true);

        -- Free equip owning ALL SIXTEEN slots is the state where stripping would
        -- silently do nothing -- dlac cannot unequip a slot it has been told not
        -- to touch -- so the switch must not be clickable there. Since ADR 0024
        -- this is a stated rule in BOTH engines, not LuaAshitacast's accident, and
        -- it is read from the engine mirror rather than an addon-side flag.
        setCalls = {};
        local keptDz = Sx.engineDisabled;
        Sx.engineDisabled = function()
            local all = {};
            for _, s in ipairs({ 'main', 'sub', 'range', 'ammo', 'head', 'neck', 'ear1', 'ear2',
                                 'body', 'hands', 'ring1', 'ring2', 'back', 'waist', 'legs', 'feet' }) do
                all[s] = true;
            end
            return all;
        end
        local okN4 = pcall(render, 'WHM', 75);
        check('NKU4 Free equip owning all 16 renders the switch as unavailable', okN4, true);
        check('NKU4b and it cannot be clicked into a silent no-op', #setCalls, 0);
        Sx.engineDisabled = keptDz;

        IM.Checkbox = keptCb;  IM.TextColored = keptTC;
        Sx.engineNaked, Sx.setEngineNaked, Sx.isNative = keptN[1], keptN[2], keptN[3];
        u.freeEquip = { false };  u._freePrev = false;
        nakedState = false;

        -- LSU. The Lock gear switch + LOCKED readout (ADR 0022), driven through
        -- the REAL render for the same reason NKU* exists: an unknown Lua name in
        -- that block is a silent nil GLOBAL that no load test can see, and every
        -- render above is pcall'd, so these assert the pcall RESULT.
        local keptHeld = Sx.engineHeld;
        local heldState = nil;
        Sx.engineHeld = function() return heldState; end
        u.eqSelected = nil;
        u.freeEquip = { false };  u._freePrev = false;
        u.lockEquipped = { false };  u._lockPrev = false;

        local okL = pcall(render, 'WHM', 75);
        check('LSU1 the toolbar renders with nothing locked', okL, true);

        -- Held: the readout draws. It goes through uistyle.helpLabel (underline +
        -- hover), which falls back to TextColored when the binding has no
        -- draw-list -- as this stub does -- so counting TextColored catches both.
        heldState = { name = 'Incursion T3', mode = 'set', n = 13 };
        local lockedLines = 0;
        local keptTC2 = IM.TextColored;
        IM.TextColored = function(_, t)
            if type(t) == 'string' and string.find(t, 'LOCKED:', 1, true) then
                lockedLines = lockedLines + 1;
            end
        end
        local okL2 = pcall(render, 'WHM', 75);
        IM.TextColored = keptTC2;
        check('LSU2 it renders while a set is LOCKED', okL2, true);
        check('LSU2b and names the set on the toolbar', lockedLines >= 1, true);

        -- Clicking it: armed -> release goes through the narrow door, NOT
        -- /dl lock all off (which would take the player's slot locks with it).
        local keptCb2 = IM.Checkbox;
        IM.Checkbox = function(label, t)
            if type(label) == 'string' and string.find(label, 'eqheld', 1, true) then
                t[1] = false; return true;                  -- unchecking a held switch
            end
            return false;
        end
        queued = {};
        local okL3 = pcall(render, 'WHM', 75);
        local ljoin = table.concat(queued, ' | ');
        check('LSU3 unchecking Lock gear renders cleanly', okL3, true);
        check('LSU3b ...and releases only the set',
            string.find(ljoin, '/dl lock set off', 1, true) ~= nil, true);
        check('LSU3c ...never taking the slot locks with it',
            string.find(ljoin, '/dl lock all off', 1, true), nil);

        -- Unheld -> checking it locks what you are wearing right now.
        heldState = nil;
        IM.Checkbox = function(label, t)
            if type(label) == 'string' and string.find(label, 'eqheld', 1, true) then
                t[1] = true; return true;
            end
            return false;
        end
        queued = {};
        local okL4 = pcall(render, 'WHM', 75);
        check('LSU4 checking it renders cleanly', okL4, true);
        check('LSU4b ...and queues set-current',
            string.find(table.concat(queued, ' | '), '/dl lock set-current', 1, true) ~= nil, true);

        IM.Checkbox = keptCb2;
        Sx.engineHeld = keptHeld;
        heldState = nil;

        -- RAC (continued). The compare cards say who may wear each piece, in
        -- words, and the stat delta under them never subtracts one race mask
        -- from another ("+127 EQUIPMENT_ONLY_RACE" before).
        local cmdqm = require('dlac\\lib\\cmdqueue');
        local tunicR = { Name = 'Custom Tunic', Id = 12654, Slot = 'Body', Level = 30,
                         Stats = { DEF = 18, HP = 32, EQUIPMENT_ONLY_RACE = 1 } };
        local galkaR = { Name = 'Galka Coat', Id = 99001, Slot = 'Body', Level = 30,
                         Stats = { DEF = 20, HP = 32, EQUIPMENT_ONLY_RACE = 128 } };
        Sx.getEquippedId = function() return 12654; end
        Sx.lookupById    = function(id) return (id == 12654) and tunicR or nil; end
        u.eqSelected = 'Body';
        u._cmpHover, u._cmpFrame = galkaR, cmdqm.frame();
        local drawn = {};
        local keptTC3 = IM.TextColored;
        IM.TextColored = function(_, t) drawn[#drawn + 1] = tostring(t); end
        local okR = pcall(render, 'WHM', 75);
        IM.TextColored = keptTC3;
        local cmp = table.concat(drawn, '\n');
        check('RAC4 the compare panel renders two race-restricted cards', okR, true);
        check('RAC5 the equipped card says who may wear it', cmp:find('Hume male only', 1, true) ~= nil, true);
        check('RAC6 ...and so does the hovered one', cmp:find('Galka only', 1, true) ~= nil, true);
        check('RAC7 the delta still shows the real stat change', cmp:find('+2 DEF', 1, true) ~= nil, true);
        check('RAC8 no line prints the raw mask', cmp:find('RACE', 1, true), nil);
        u._cmpHover, u._cmpFrame, u.eqSelected = nil, nil, nil;

        AshitaCore = realAshita;
        for i, f in ipairs({ 'renderSlotGrid', 'renderStatsPanel', 'renderSortCombo',
            'candidatesForSlot', 'sortForDisplay', 'getEquippedId', 'displayName',
            'lookupById', 'engineLocks' }) do
            Sx[f] = keep[i];
        end
        u.eqSelected = nil;  u._lockPrev = nil;  u._freePrev = nil;
    end

    -- restore the real (nil) imgui binding for anything downstream
    package.loaded['imgui'] = nil;
    package.loaded['dlac\\gear\\gearfmt'] = nil;
    package.loaded['dlac\\ui\\equippedui'] = nil;
    pcall(require, 'dlac\\gear\\gearfmt');
    pcall(require, 'dlac\\ui\\equippedui');
end)();

-- ---------------------------------------------------------------------------
-- RAC (gearui). The item tooltip and the worn/working totals panel draw through
-- gearui's own imgui, which loaded against the real (nil) binding and has no
-- smoke drive -- so they are pinned as SOURCE. The words are gearfmt's
-- (tests/gearfmt_effects.lua); the facts block and the compare cards are driven
-- above (RAC1-RAC8).
-- ---------------------------------------------------------------------------
(function()
    local f = io.open('ui/gearui.lua', 'r');
    check('RAC9 gearui is readable', f ~= nil, true);
    if f == nil then return; end
    local src = f:read('*a'):gsub('\r', ''); f:close();
    local tip = src:match('local function renderItemTooltip%(rec, note%)(.-)\nend\n');
    check('RAC10 the item tooltip asks gearfmt who may wear the piece',
        tip ~= nil and tip:find('local race = fmt.raceText(rec);', 1, true) ~= nil, true);
    check('RAC11 ...and draws the answer escaped, in the jobs colour',
        tip ~= nil and tip:find('imgui.TextColored(COL.JOBS, fmt.esc(race));', 1, true) ~= nil, true);
    check('STN5 the item tooltip lists the stance bonuses gearfmt names, escaped',
        tip ~= nil and tip:find('local stl = fmt.stanceLines(rec);', 1, true) ~= nil
            and tip:find("imgui.TextColored(COL.STATS, '  ' .. fmt.esc(ln));", 1, true) ~= nil, true);
    local panel = src:match('local function renderStatsPanel%(title, totals, setBonuses%)(.-)\nend\n');
    check('RAC12 the totals panel keeps the race mask out of Other',
        panel ~= nil and panel:find('k ~= fmt.RACE_KEY', 1, true) ~= nil, true);
    -- The Pet section (2026-11-03). gearui loads here without imgui, so the
    -- panel cannot render; pin the seams instead: Pet: keys stay out of Other,
    -- the section's rows come from gearfmt.petPanelKeys (tested in PM18e/f),
    -- and both totals feed it the oracle's pet sum.
    check('PSP1 the totals panel keeps Pet: keys out of Other and lists them under Pet',
        panel ~= nil and panel:find("string.sub(k, 1, 4) ~= 'Pet:'", 1, true) ~= nil
            and panel:find("local pets = fmt.petPanelKeys(resolved);", 1, true) ~= nil
            and panel:find("section('Pet', pets)", 1, true) ~= nil, true);
    local wst = src:match('local function workingSetTotals%(mainLevel%)(.-)\nend\n');
    local wrn = src:match('local function wornSetTotals%(%)(.-)\nend\n');
    check('PSP2 Set totals and Worn totals both add the oracle\'s pet sum',
        wst ~= nil and wst:find('gearOracle.petSetStats(comp)', 1, true) ~= nil
            and wrn ~= nil and wrn:find('gearOracle.petSetStats(comp)', 1, true) ~= nil, true);
end)();

-- ---------------------------------------------------------------------------
-- 12. GOLDEN-OUTPUT HARNESS (issue #72 / PRD #69 Phase 2 gate). THE safety gate
--     for the coming stat-glue migration (Oracle step 5): capture every manifest
--     stat-glue builder's EXACT output -- the MaxMP battery ladder (incl. the
--     augment fold), the HELM ladders, the fishing ladders + the fishcalc rod-
--     ranking reads, and the per-craft owned-gear walk -- from deterministic
--     synthetic fixtures, and assert it reproduces the committed goldens
--     BYTE-IDENTICALLY. When Phase 2 lands, the same fixtures must produce the
--     same goldens, so a later field failure can never be misattributed to the
--     migration. The fixtures + capture live in tests/goldenfixtures.lua; the
--     goldens in tests/golden/; (re)generate with `lua5.4 tests/gen_goldens.lua`.
-- ---------------------------------------------------------------------------
(function()
    local ok, fixtures = pcall(dofile, 'tests/goldenfixtures.lua');
    check('S220 golden harness loads', ok and type(fixtures) == 'table', true);
    if not ok then print('  goldenfixtures error: ' .. tostring(fixtures)); return; end

    local goldens = fixtures.capture();
    for _, name in ipairs({ 'autogear.golden', 'fishcalc.golden' }) do
        local got = goldens[name];
        check('S221 ' .. name .. ' captured (builder ran headless)', type(got), 'string');
        local f = io.open(fixtures.pathFor(name), 'rb');
        check('S222 ' .. name .. ' golden is committed', f ~= nil, true);
        if f ~= nil and type(got) == 'string' then
            local want = f:read('*a'); f:close();
            local same = (got == want);
            check('S223 ' .. name .. ' reproduced byte-identically', same, true);
            if not same then
                -- Name the first differing line so the failure has an address.
                local gl, wl = {}, {};
                for line in (got .. '\n'):gmatch('([^\n]*)\n') do gl[#gl + 1] = line; end
                for line in (want .. '\n'):gmatch('([^\n]*)\n') do wl[#wl + 1] = line; end
                for i = 1, math.max(#gl, #wl) do
                    if gl[i] ~= wl[i] then
                        print(string.format('  %s: first diff at line %d', name, i));
                        print('    committed: ' .. tostring(wl[i]));
                        print('    captured : ' .. tostring(gl[i]));
                        break;
                    end
                end
                print('  A stat-glue builder output MOVED. Phase 2 must be byte-identical --');
                print('  if this change is intentional, run: lua5.4 tests/gen_goldens.lua (review the diff).');
            end
        end
    end
end)();

-- ---------------------------------------------------------------------------
-- 7c. hobbybar RENDER stack balance (ADR 0017) -- the shared hobby window's
--     selector does PushStyleColor/PopStyleColor per tab (active = Button colour,
--     locked = Text colour) plus the always-paired Begin/End. A mismatch is the
--     floatgear S50 crash class: native UB inside ImGui, no Lua error, whole
--     client down. Stub imgui + idleexcl, drive M.render for each selected tab in
--     BOTH the idle and the active-lock branch, and assert every stack returns to 0.
-- ---------------------------------------------------------------------------
;(function()
    local depth = { win = 0, col = 0 };
    local btns, smalls, imgs = {}, {}, {};
    local frames = 0;   -- armed-marker rects drawn by iconTab
    local function nop() end
    local IM = {};
    for _, n in ipairs({ 'Separator', 'Text', 'TextColored', 'SameLine',
        'Dummy', 'SetTooltip', 'Spacing' }) do IM[n] = nop; end
    -- Every size this window asks for, so HB21 can prove it never asks for a
    -- ZERO one. See the LAW in hobbybar.render: a zero component re-arms ImGui's
    -- AutoFitFrames counters every frame, which keeps Begin() returning true
    -- while the window is COLLAPSED -- the minimize bug that ate the Teleports
    -- float and the main window. AlwaysAutoResize already does the sizing.
    local sizes = {};
    IM.SetNextWindowSize = function(sz) sizes[#sizes + 1] = sz; end
    IM.Begin          = function() depth.win = depth.win + 1; return true; end
    IM['End']         = function() depth.win = depth.win - 1; end
    IM.PushStyleColor = function() depth.col = depth.col + 1; end
    IM.PopStyleColor  = function(n) depth.col = depth.col - (tonumber(n) or 1); end
    IM.Button         = function(l) btns[#btns + 1] = tostring(l); return false; end
    -- The Chocobo tab's dig/panel buttons (2026-07-27) are SmallButtons; every
    -- label drawn this frame is recorded so HB14 can prove they reach the tab.
    IM.SmallButton    = function(l) smalls[#smalls + 1] = tostring(l); return false; end
    -- The icon path (2026-07-27): an ART tab draws an Image INSTEAD of a text
    -- Button, and the armed one gets a draw-list frame rather than a colour.
    IM.Image          = function(h) imgs[#imgs + 1] = h; end
    IM.IsItemClicked  = function() return false; end
    IM.GetCursorScreenPos = function() return 10, 20; end
    IM.GetWindowDrawList  = function() return { AddRect = function() frames = frames + 1; end }; end
    IM.IsItemHovered  = function() return false; end
    IM.GetContentRegionAvail = function() return 400, 400; end

    -- save what we stub, so later smoke sections see the real modules
    local NAMES = { 'dlac\\ui\\craftbar', 'dlac\\ui\\helmbar', 'dlac\\ui\\fishbar',
                    'dlac\\ui\\hobbybar', 'dlac\\feature\\chocowatch',
                    'dlac\\feature\\idleexcl', 'dlac\\ui\\filetex', 'imgui' };
    local saved = {};
    for _, k in ipairs(NAMES) do saved[k] = package.loaded[k]; end

    package.loaded['imgui'] = IM;
    for _, m in ipairs({ 'craftbar', 'helmbar', 'fishbar' }) do
        package.loaded['dlac\\ui\\' .. m] = { renderContent = nop, onOffSwitch = function() return false; end };
    end
    package.loaded['dlac\\feature\\chocowatch'] = { isEnabled = function() return false; end, setEnabled = nop };
    local activeStub = nil;   -- nil = idle; a table = that hobby is armed (lock branch)
    package.loaded['dlac\\feature\\idleexcl'] = { getActive = function() return activeStub; end };

    package.loaded['dlac\\ui\\hobbybar'] = nil;
    local ok, hb = pcall(require, 'dlac\\ui\\hobbybar');
    check('HB1 hobbybar re-requires against a stub imgui', ok and type(hb.render), 'function');
    if ok then
        local ui = host.services.ui;

        ui._hobbyBar = false;                       -- closed: draws nothing
        pcall(hb.render);
        check('HB2 closed hobby bar opens no window', depth.win, 0);

        ui._hobbyBar = true;
        activeStub = nil;                           -- idle: every tab selectable
        for _, k in ipairs({ 'craft', 'helm', 'fish', 'choco' }) do
            ui._hobbySel = k;
            smalls = {};
            check('HB3.' .. k .. ' renders selection ' .. k, pcall(hb.render), true);
            if k == 'choco' then
                -- 2026-07-27: the Chocobo tab used to end in a grey sentence
                -- telling you to go to Automations > Chocobo. These three buttons
                -- replaced the sentence -- Area/Item open chocoui's floating dig
                -- searches, Panel opens the detail view that owns the dig RANK
                -- every odds figure in those windows is computed from.
                local seen = table.concat(smalls, ' ');
                check('HB14 choco tab offers Area / Item / Panel',
                    (seen:find('Area##', 1, true) ~= nil)
                    and (seen:find('Item##', 1, true) ~= nil)
                    and (seen:find('Panel##', 1, true) ~= nil), true);
            end
        end
        check('HB4 idle: Begin/End balanced',   depth.win, 0);
        check('HB5 idle: colour stack balanced', depth.col, 0);

        -- HB21: the MINIMIZE law. A zero size here (any component) re-arms
        -- ImGui's AutoFitFrames every frame, so a COLLAPSED hobby bar keeps
        -- returning true from Begin() and keeps drawing its body -- which is
        -- what made minimizing this one window swallow the Teleports float and
        -- the main /dl window. The window is AlwaysAutoResize; it needs no size
        -- request at all, and a zero one is never correct.
        local zero = false;
        for _, sz in ipairs(sizes) do
            if type(sz) == 'table' and ((tonumber(sz[1]) or 1) <= 0 or (tonumber(sz[2]) or 1) <= 0) then
                zero = true;
            end
        end
        check('HB21 hobby bar never requests a zero window size', zero, false);

        activeStub = { key = 'helm', name = 'HELM' };   -- HELM armed...
        ui._hobbySel = 'craft';                        -- ...and we are LOOKING at Craft
        check('HB6 renders with an active hobby', pcall(hb.render), true);
        check('HB7 active: Begin/End balanced',   depth.win, 0);
        check('HB8 active: colour stack balanced', depth.col, 0);
        -- REGRESSION GUARD (2026-07-25). render used to pin the selector to the
        -- armed hobby EVERY FRAME and grey out the rest, so with Auto HELM or
        -- Chocobo on -- both persist across relogs -- the Craft tab was never
        -- drawn and the Last Synth button did not exist on screen. Exclusivity
        -- is an ARMING rule (idleexcl.guardActivate), never a LOOKING rule.
        check('HB9 render leaves the selection alone while another hobby is armed', ui._hobbySel, 'craft');
        check('HB10 isShown reports the tab you are on, not the armed one', hb.isShown('craft'), true);
        -- ART TABS (2026-07-27). Headless there is no d3d, so filetex.handle is
        -- always nil and every tab takes the TEXT path -- meaning the icon branch
        -- would ship with zero coverage. Stub the loader so exactly ONE tab has
        -- art. All four tabs SHIP art now, but the mixed row must keep working:
        -- it is what a missing or failed-to-load PNG produces, and it is how a
        -- fifth hobby would arrive. Which tab the stub hands art to is
        -- deliberately independent of what is on disk -- this asserts the
        -- BRANCH, not the asset list.
        do
            package.loaded['dlac\\ui\\filetex'] = {
                handle = function(n) return (n == 'hobby\\Chocobo') and 4242 or nil; end,
            };
            activeStub = nil;
            ui._hobbySel = 'choco';
            btns, imgs, frames = {}, {}, 0;
            check('HB15 an art tab renders', pcall(hb.render), true);
            check('HB15b art tab draws its icon', imgs[1], 4242);
            local labels = table.concat(btns, ' ');
            check('HB16 the art tab draws NO text button',
                labels:find('##hbtabchoco', 1, true), nil);
            check('HB16b the three artless tabs keep theirs', (labels:find('##hbtabcraft', 1, true) ~= nil)
                and (labels:find('##hbtabhelm', 1, true) ~= nil)
                and (labels:find('##hbtabfish', 1, true) ~= nil), true);
            check('HB17 an unarmed art tab draws no armed frame', frames, 0);
            -- Armed-ness cannot ride the button colour on an art tab (tinting art
            -- recolours the art), so it is a draw-list frame. If this stops being
            -- drawn, the armed hobby becomes invisible -- which is the one thing
            -- ADR 0017's selector exists to say.
            activeStub = { key = 'choco', name = 'Chocobo' };
            frames = 0;
            check('HB18 an ARMED art tab renders', pcall(hb.render), true);
            check('HB18b armed art tab draws its green frame', frames, 1);
            check('HB19 stacks still balanced through the icon path',
                depth.win + depth.col, 0);
            -- The hover is now the ONLY thing naming an icon tab, and Henrik
            -- asked for one plain word each ("just show simple terms"). Pin the
            -- exact four: this is the kind of string that grows a sentence back.
            local tips = {};
            IM.SetTooltip = function(t) tips[#tips + 1] = tostring(t); end
            IM.IsItemHovered = function() return true; end
            activeStub = nil;
            pcall(hb.render);
            IM.IsItemHovered = function() return false; end
            IM.SetTooltip = nop;
            check('HB20 tab hovers are the four plain terms',
                table.concat({ tips[1], tips[2], tips[3], tips[4] }, '/'),
                'Crafting/HELM/Fishing/Digging');
            package.loaded['dlac\\ui\\filetex'] = nil;
            activeStub = { key = 'helm', name = 'HELM' };
            ui._hobbySel = 'craft';
        end
        check('HB11 isShown is false for an armed-but-unviewed hobby', hb.isShown('helm'), false);
        -- The escape hatches (/dl craft bar, Automations "Show bar") route
        -- through the same seam: they used to be unable to close the bar, and
        -- craftwatch printed a false "hobby bar hidden." while opening it.
        hb.toggle('craft');
        check('HB12 toggle closes the bar it is already showing', ui._hobbyBar, false);
        hb.toggle('craft');
        check('HB13 toggle re-opens onto craft while HELM is armed', ui._hobbyBar and ui._hobbySel, 'craft');

        local gate = require('dlac\\lib\\featuregate');
        local oldFeatures = gate._packFeatures;
        gate._packFeatures = dofile('servers/ascensionxi/features.lua');
        btns = {};
        hb.open('craft');
        check('HB22 AXI stale/disabled selection falls back to HELM', ui._hobbySel, 'helm');
        check('HB23 AXI hobby bar renders', pcall(hb.render), true);
        local labels = table.concat(btns, '/');
        check('HB24 AXI hides the Crafting tab', labels:find('##hbtabcraft', 1, true), nil);
        check('HB25 AXI retains HELM tab', labels:find('##hbtabhelm', 1, true) ~= nil, true);
        check('HB26 AXI shows the Digging tab', labels:find('##hbtabchoco', 1, true) ~= nil, true);
        check('HB26b AXI shows the Fishing tab', labels:find('##hbtabfish', 1, true) ~= nil, true);
        -- On a server that reports digging, the tab carries its status block.
        local spx = require('dlac\\gear\\serverpack');
        local keptDig = spx.service('digging');
        spx.provide('digging', { exactRank = true, status = { touch = function() end,
            value = function() return nil; end, rank = function() return nil; end } });
        -- chocoui loaded headless here, so its drawing functions are stand-ins.
        local cu = require('dlac\\ui\\chocoui');
        local keptStatus, keptMoves, drawnStatus = cu.renderDigStatus, cu.renderMoveDestinations, 0;
        cu.renderDigStatus = function() drawnStatus = drawnStatus + 1; end;
        cu.renderMoveDestinations = nop;
        ui._hobbySel = 'choco';
        local barDrawn = pcall(hb.render);
        cu.renderDigStatus, cu.renderMoveDestinations = keptStatus, keptMoves;
        spx.provide('digging', keptDig);
        check('HB27 AXI Digging tab shows the server status', barDrawn and drawnStatus, 1);
        gate._packFeatures = oldFeatures;

        ui._hobbyBar = false;

        -- The idle badge (ui/idlefloat) stands aside when the armed hobby says
        -- badge = false: HELM's AscensionXI "Show HELM badge" setting (10-12).
        local keptFloat = package.loaded['dlac\\ui\\idlefloat'];
        package.loaded['dlac\\ui\\idlefloat'] = nil;
        local fok, badgeUi = pcall(require, 'dlac\\ui\\idlefloat');
        check('HB28 idlefloat loads against the stub imgui', fok and type(badgeUi.render), 'function');
        if fok then
            local opened, keptBegin = 0, IM.Begin;
            IM.Begin = function() opened = opened + 1; return keptBegin(); end
            IM.GetWindowPos = function() return 5, 5; end
            IM.SetNextWindowPos = nop;   -- the 2nd render restores the remembered position
            activeStub = { key = 'helm', name = 'HELM', badge = true };
            pcall(badgeUi.render);
            check('HB29 an armed hobby shows the badge', opened, 1);
            activeStub = { key = 'helm', name = 'HELM', badge = false };
            pcall(badgeUi.render);
            check('HB30 a hidden HELM badge opens no window', opened, 1);
            check('HB31 badge Begin/End balanced', depth.win, 0);
            IM.Begin, activeStub = keptBegin, nil;
        end
        package.loaded['dlac\\ui\\idlefloat'] = keptFloat;
        if keptFloat ~= nil then host.provide({ idlefloat = keptFloat }); end
    end

    for _, k in ipairs(NAMES) do package.loaded[k] = saved[k]; end
end)();

-- ---------------------------------------------------------------------------
-- 7c2. THE FLOATING ICON TRAY (ui\tray.lua, 2026-08-03). The Teleports button
--      and the E-Box crates were two separate always-on-screen windows; they are
--      now slots in ONE. Two things have to hold, and neither is visible from
--      reading a single module:
--
--      (a) NOTHING WANTED -> NO WINDOW. The tray must ask every member BEFORE it
--          begins anything. Begin an AlwaysAutoResize window with an empty body
--          and you do not get nothing -- you get a little grey box parked on the
--          player's screen that eats clicks. This is the invariant that replaced
--          "the E-Box float self-gates", and it is the whole reason the contract
--          is two functions instead of one.
--      (b) ORDER IS THE RULING (Henrik). The tray is a COLUMN -- it expands top
--          to bottom, so NOTHING in it may call SameLine except a badge sitting
--          beside its own icon. Constant members first, volatile last, because a
--          crate that comes and goes shifts everything BELOW it. Store is one
--          click, no confirm, and deposits your whole Inventory -- so it may
--          never drift under a cursor aimed at a fetch.
--
--      Both are asserted against a stub imgui, plus the stack balance that the
--      floatgear S50 lesson demands of every render path (a Begin without its
--      End is native UB inside ImGui: no Lua error, whole client down).
-- ---------------------------------------------------------------------------
;(function()
    local depth = { win = 0, id = 0, tip = 0 };
    local function nop() end
    local IM = {};
    for _, n in ipairs({ 'Separator', 'Text', 'TextColored',
        'SetTooltip', 'Spacing', 'Image' }) do IM[n] = nop; end
    -- `ops` is the interleaved draw log: it is the only way to prove that no icon
    -- is preceded by a SameLine (a badge beside its own icon is legal, an icon
    -- glued to the previous icon is not) -- a bare SameLine count cannot tell the
    -- two apart.
    local sameLines, sizes, dummies, ops = 0, {}, {}, {};
    IM.Begin             = function() depth.win = depth.win + 1; return true; end
    IM['End']            = function() depth.win = depth.win - 1; end
    IM.SameLine          = function() sameLines = sameLines + 1; ops[#ops + 1] = 'sameline'; end
    IM.Dummy             = function(sz) dummies[#dummies + 1] = sz; end
    IM.SetNextWindowSize = function(sz) sizes[#sizes + 1] = sz; end
    IM.SetNextWindowPos  = nop;
    IM.GetWindowPos      = function() return 120, 340; end
    IM.PushID            = function() depth.id = depth.id + 1; end
    IM.PopID             = function() depth.id = depth.id - 1; end
    IM.BeginTooltip      = function() depth.tip = depth.tip + 1; end
    IM.EndTooltip        = function() depth.tip = depth.tip - 1; end
    IM.Button            = function() return false; end
    IM.SmallButton       = function() return false; end
    IM.ImageButton       = function() return false; end
    IM.IsItemHovered     = function() return true; end     -- exercise every tooltip
    IM.IsItemClicked     = function() return false; end

    local NAMES = { 'dlac\\ui\\tray', 'dlac\\ui\\gearui', 'dlac\\servers\\cexi\\modules\\ebox\\restockui',
                    'dlac\\servers\\cexi\\modules\\giftbox\\giftboxui', 'dlac\\servers\\cexi\\modules\\giftbox\\giftbox',
                    'dlac\\servers\\cexi\\modules\\ebox\\restockwatch', 'dlac\\servers\\cexi\\modules\\ebox\\eboxclient',
                    'dlac\\servers\\cexi\\modules\\gamemode\\init', 'dlac\\feature\\location',
                    'dlac\\ui\\filetex', 'imgui' };
    local saved = {};
    for _, k in ipairs(NAMES) do saved[k] = package.loaded[k]; end

    package.loaded['imgui'] = IM;

    -- ---- (a) the host window, against two stub members --------------------
    local drew = {};
    local wantsA, wantsB, wantsC, blowUp = false, false, false, false;
    package.loaded['dlac\\ui\\gearui'] = {
        trayTeleportsWants = function()
            if blowUp then error('gate exploded'); end
            return wantsA;
        end,
        trayTeleportsDraw  = function() drew[#drew + 1] = 'tp'; end,
    };
    package.loaded['dlac\\servers\\cexi\\modules\\ebox\\restockui'] = {
        trayWants = function() return wantsB; end,
        trayDraw  = function() drew[#drew + 1] = 'ebox'; end,
    };
    package.loaded['dlac\\servers\\cexi\\modules\\giftbox\\giftboxui'] = {
        trayWants = function() return wantsC; end,
        trayDraw  = function() drew[#drew + 1] = 'gift'; end,
    };

    package.loaded['dlac\\ui\\tray'] = nil;
    local ok, tr = pcall(require, 'dlac\\ui\\tray');
    check('TR1 tray re-requires against a stub imgui', ok and type(tr.render), 'function');
    if ok then
        -- The pack rows, registered exactly as the CEXI modules register them
        -- at mount (ADR 0035; manifest order = ebox then giftbox): the tray
        -- ships only the pinned Teleports row now.
        tr.register({ mod = 'dlac\\servers\\cexi\\modules\\ebox\\restockui',    wants = 'trayWants', draw = 'trayDraw' });
        tr.register({ mod = 'dlac\\servers\\cexi\\modules\\giftbox\\giftboxui', wants = 'trayWants', draw = 'trayDraw' });
        -- THE invariant. Both members quiet -> the tray must not Begin at all.
        wantsA, wantsB, drew = false, false, {};
        pcall(tr.render, {});
        check('TR2 nothing wanted opens NO window', depth.win, 0);
        check('TR3 nothing wanted draws no member', #drew, 0);

        -- One member.
        wantsA, wantsB, drew, sameLines = true, false, {}, 0;
        check('TR4 one member renders', pcall(tr.render, {}), true);
        check('TR5 one member: Begin/End balanced', depth.win, 0);
        check('TR6 one member draws alone', table.concat(drew, ','), 'tp');
        check('TR7 one member opens no SameLine', sameLines, 0);

        -- Both. ORDER IS THE RULING: Teleports (pinned, constant) ABOVE the
        -- crates, and the tray is a COLUMN -- the gap between slots is vertical
        -- (a Dummy), never a SameLine, or the tray creeps sideways across the
        -- screen as icons appear instead of hanging off the corner you dragged.
        wantsA, wantsB, drew, sameLines, dummies = true, true, {}, 0, {};
        check('TR8 both members render', pcall(tr.render, {}), true);
        check('TR9 both: Begin/End balanced', depth.win, 0);
        check('TR10 Teleports draws ABOVE the E-Box crates', table.concat(drew, ','), 'tp,ebox');
        check('TR11 the tray never calls SameLine between slots', sameLines, 0);
        check('TR11b the slot gap is VERTICAL (one zero-width Dummy)',
            (#dummies == 1) and (dummies[1][1] == 0) and (dummies[1][2] > 0), true);
        check('TR12 SLOTS is ordered Teleports-then-restock',
            tr.SLOTS[1].mod .. '|' .. tr.SLOTS[2].mod,
            'dlac\\ui\\gearui|dlac\\servers\\cexi\\modules\\ebox\\restockui');

        -- All three, and the giftbox icon is LAST (Henrik: "under the e-box
        -- stocker icons"). Not cosmetic: Store is the crate directly above it,
        -- one click and no confirm, and giftboxes are the most volatile member
        -- in the tray -- they appear and vanish with your bag. Any order that
        -- put them above Store would slide Store under a waiting cursor.
        wantsA, wantsB, wantsC, drew, sameLines, dummies = true, true, true, {}, 0, {};
        check('TR12b all three members render', pcall(tr.render, {}), true);
        check('TR12c giftboxes draw UNDER the crates',
            table.concat(drew, ','), 'tp,ebox,gift');
        check('TR12d three: Begin/End balanced', depth.win, 0);
        check('TR12e still a COLUMN -- no SameLine between slots', sameLines, 0);
        check('TR12f ...with a vertical gap per extra slot', #dummies, 2);
        check('TR12g SLOTS puts giftboxui last',
            tr.SLOTS[#tr.SLOTS].mod, 'dlac\\servers\\cexi\\modules\\giftbox\\giftboxui');
        -- Boxes in the bag with the other two quiet: the tray still opens for it
        -- alone (it is a full member, not a decoration on the crates).
        wantsA, wantsB, drew = false, false, {};
        check('TR12h giftboxes alone still open the tray', pcall(tr.render, {}), true);
        check('TR12i ...drawing by themselves', table.concat(drew, ','), 'gift');
        wantsC = false;

        -- ---- the REAL giftboxui gate ------------------------------------
        -- Everything above stubs giftboxui out, so none of it can see the place
        -- gate. Drive the actual module. It is NOT a mode gate (it was, for one
        -- day) -- it asks the mode WHICH PLACE, per Henrik 2026-08-06: "For
        -- non-CW, you can have that icon once you're in town. CW is only
        -- interested in using this close to an e-box."
        local MODE, NEAR, TOWN, PEEKED = nil, false, false, 0;
        package.loaded['dlac\\servers\\cexi\\modules\\gamemode\\init']  = { get = function() return MODE; end };
        package.loaded['dlac\\feature\\location']  = { inTown = function() return TOWN; end };
        package.loaded['dlac\\servers\\cexi\\modules\\ebox\\eboxclient'] = { nearBox = function() return NEAR; end };
        package.loaded['dlac\\servers\\cexi\\modules\\giftbox\\giftbox']  = {
            peek = function() PEEKED = PEEKED + 1; return { have = true, total = 3, free = 20 }; end,
            running = function() return false; end,
            NEED_FREE = 6,
        };
        package.loaded['dlac\\servers\\cexi\\modules\\giftbox\\giftboxui'] = nil;
        local gok, gui = pcall(require, 'dlac\\servers\\cexi\\modules\\giftbox\\giftboxui');
        check('TR18 giftboxui loads against the stubs', gok and type(gui.trayWants), 'function');
        if gok then
            -- A Crystal Warrior is asked about the BOX, never the town: he wants
            -- the payout going straight into the Ephemeral Box he is stood at.
            MODE, NEAR, TOWN = 'CW', true, false;
            check('TR19 a Crystal Warrior at an E-Box wants the tray', gui.trayWants(), true);
            NEAR, TOWN = false, true;
            check('TR19b ...and in town away from one does NOT', gui.trayWants(), false);

            -- Everyone else has no box to stand at, so the question is the town.
            MODE, NEAR, TOWN = 'Wings', false, true;
            check('TR20 Wings in town wants it now (it used to be refused)', gui.trayWants(), true);
            TOWN = false;
            check('TR20b ...and out in the field does not', gui.trayWants(), false);
            MODE, TOWN = 'ACE', true;
            check('TR21 ACE in town too', gui.trayWants(), true);

            -- The reversal worth spelling out: an unreadable mode falls to the
            -- TOWN rule. "Unknown is not permission" guarded a CW-ONLY icon and
            -- there is no such icon any more -- so the choice is which of two
            -- conditions to apply, and the strict one silently costs a non-CW
            -- player the feature outright.
            MODE, NEAR, TOWN = nil, false, true;
            check('TR22 an UNREADABLE mode falls to the town rule', gui.trayWants(), true);
            TOWN = false;
            check('TR22b ...which still says no outside a town', gui.trayWants(), false);
            -- inTown answers nil for an unreadable zone. Mid-zone is not a town.
            MODE, TOWN = 'ACE', nil;
            check('TR22c an unknown ZONE is not a town', gui.trayWants(), false);

            -- Place is asked BEFORE the bag snapshot, so nobody out in the field
            -- pays for the scan -- not even the throttled one.
            MODE, NEAR, TOWN, PEEKED = 'ACE', false, false, 0;
            gui.trayWants(); gui.trayWants();
            check('TR23 a refused place never reaches the bag scan', PEEKED, 0);
            MODE, NEAR, PEEKED = 'CW', true, 0;
            gui.trayWants();
            check('TR23b ...and an allowed one does', PEEKED, 1);
            -- trayDraw re-checks independently (restockui's belt-and-braces).
            MODE, NEAR, TOWN = 'CW', false, true;
            check('TR24 draw refuses on its own too', pcall(gui.trayDraw), true);
        end

        -- A member whose GATE throws is absent for a frame; it must not cost the
        -- other member its window (nor take down d3d_present with it).
        blowUp, wantsB, drew = true, true, {};
        check('TR13 a throwing gate does not break the tray', pcall(tr.render, {}), true);
        check('TR14 the surviving member still draws', table.concat(drew, ','), 'ebox');
        check('TR15 throwing gate: Begin/End balanced', depth.win, 0);
        blowUp = false;

        -- The drag position is the TP float's own saved slot (tpx/tpy), inherited
        -- so the button you pinned stays where you put it.
        check('TR16 the tray remembers where it was dragged',
            type(host.services.ui._tpPos) == 'table'
            and host.services.ui._tpPos[1] == 120 and host.services.ui._tpPos[2] == 340, true);

        -- The collapse law (hobbybar's HB21): AlwaysAutoResize does the sizing,
        -- and a zero-component request re-arms AutoFitFrames every frame.
        check('TR17 the tray never requests a window size at all', #sizes, 0);
    end

    -- ---- (b) the E-Box slot's own icon order ------------------------------
    -- Drives the REAL restockui.trayDraw: the ruling lives in that function, not
    -- in the tray, so asserting it here is the only place it is actually proven.
    local pushed = {};
    IM.PushID = function(id)
        depth.id = depth.id + 1;
        pushed[#pushed + 1] = tostring(id);
        ops[#ops + 1] = 'icon:' .. tostring(id);
    end
    -- Buttons go in the ops log too, or the glued-icon check below reads a
    -- SameLine that a BUTTON consumed as if the next icon had eaten it. The P
    -- (open panel) button sits on the Store line for exactly that reason, and an
    -- incomplete log would have failed it while the column was in fact intact.
    IM.Button = function(l)
        ops[#ops + 1] = 'btn:' .. tostring(l);
        return tostring(l) == CLICK;
    end
    local PLAN = { pulls = {}, fetches = {}, remainder = {}, badge = 0 };
    package.loaded['dlac\\servers\\cexi\\modules\\ebox\\restockwatch'] = {
        loadState = nop, master = true, showNudge = true, onlyWhenNeeded = false,
        character = {}, jobs = {},
        effectiveList  = function() return {}; end,
        categoriesOf   = function() return {}; end,
        plan           = function() return PLAN; end,
        -- non-empty -> the YELLOW crate exists this frame
        homeStockNeed  = function()
            return { { id = 1, name = 'Blind Bolt', held = 0, target = 99, want = 99 } };
        end,
    };
    package.loaded['dlac\\servers\\cexi\\modules\\ebox\\eboxclient'] = {
        BOX_RANGE = 6,
        boxDistance = function() return 2.0; end,
        verifyCategories = nop, boxCount = function() return 0; end,
        isBusy = function() return false; end,
        categoryCounts = function() return nil; end,
        withdrawBatch = nop, boxStore = nop,
        searchBusy = function() return false; end,
        canQuery = function() return true; end,
        clearSearch = nop,
    };
    package.loaded['dlac\\servers\\cexi\\modules\\gamemode\\init'] = { get = function() return 'CW'; end };
    package.loaded['dlac\\ui\\filetex'] = { handle = function() return nil; end };

    package.loaded['dlac\\servers\\cexi\\modules\\ebox\\restockui'] = nil;
    local rok, rs = pcall(require, 'dlac\\servers\\cexi\\modules\\ebox\\restockui');
    check('TR18 restockui re-requires against a stub imgui', rok and type(rs.trayDraw), 'function');
    if rok then
        check('TR19 the E-Box slot answers the cheap gate near a box', rs.trayWants(), true);
        pushed, sameLines, ops = {}, 0, {};
        check('TR20 the E-Box slot draws', pcall(rs.trayDraw, {}), true);
        -- THE ORDER RULING: Store first (always present once in range, one click,
        -- no confirm), then the two that come and go.
        check('TR21 Store is the anchored crate, drawn FIRST',
            table.concat(pushed, ','), 'rsnudge_red,rsnudge_green,rsnudge_yellow');
        -- THE AXIS: the crates STACK. A badge may sit beside its own icon, so a
        -- bare SameLine count proves nothing -- what must hold is that no icon is
        -- ever glued to the previous one, i.e. no 'sameline' immediately precedes
        -- an 'icon:'. Get this wrong and the column silently becomes a row again.
        local glued = nil;
        for i = 2, #ops do
            if ops[i]:sub(1, 5) == 'icon:' and ops[i - 1] == 'sameline' then glued = ops[i]; end
        end
        check('TR21b the crates stack -- no icon opens with a SameLine', glued, nil);
        -- P (open panel) rides the STORE line: Store is the one crate that is
        -- unconditional past the proximity gate, so P has a fixed position while
        -- green and yellow come and go under it. Assert BOTH halves -- that it is
        -- drawn, and that it sits between Store and the next crate rather than on
        -- a line of its own.
        local pAt, redAt, greenAt = nil, nil, nil;
        for i, o in ipairs(ops) do
            if o == 'btn:P##rsnudge_panel' then pAt = i; end
            if o == 'icon:rsnudge_red'   then redAt = i; end
            if o == 'icon:rsnudge_green' then greenAt = i; end
        end
        check('TR21c the P button is drawn at all', type(pAt), 'number');
        check('TR21d ...on the Store line, above the crates that come and go',
            (pAt ~= nil and redAt ~= nil and greenAt ~= nil)
            and (pAt > redAt) and (pAt < greenAt), true);
        check('TR21e ...taking the SameLine itself, so the column holds',
            (pAt ~= nil) and ops[pAt - 1] == 'sameline', true);
        -- And that it actually opens the panel. openPanel queues the command, so
        -- a stub chat manager is the only way to see it -- without this the button
        -- could be wired to nothing and every check above would still pass.
        local savedAshita, queued = AshitaCore, nil;
        AshitaCore = { GetChatManager = function()
            return { QueueCommand = function(_, _, c) queued = c; end };
        end };
        CLICK = 'P##rsnudge_panel';
        pcall(rs.trayDraw, {});
        CLICK = nil;
        AshitaCore = savedAshita;
        check('TR21f clicking P opens the Restock panel', queued, '/dl restock');
        check('TR22 the E-Box slot balances PushID/PopID', depth.id, 0);
        check('TR23 the E-Box slot balances its tooltips', depth.tip, 0);
        check('TR24 the E-Box slot begins NO window of its own', depth.win, 0);
        -- Away from a box the gate says no, and the tray asks nothing further --
        -- which is what keeps the feature free when you are not standing at one.
        package.loaded['dlac\\servers\\cexi\\modules\\ebox\\eboxclient'].boxDistance = function() return 40.0; end
        check('TR25 out of range the E-Box slot wants nothing', rs.trayWants(), false);
    end

    for _, k in ipairs(NAMES) do package.loaded[k] = saved[k]; end
end)();

-- ---------------------------------------------------------------------------
-- 7d. craftbar RENDER for real (the repeat-synth row, 2026-07-25). Every other
--     suite STUBS craftbar.renderContent with a no-op -- including 7c above --
--     so nothing has ever executed this file's body. That is the bit-three
--     trap: an unknown Lua name is a silent nil GLOBAL, and a load-only test
--     cannot see it. So: stub imgui + craftwatch + synthrun, drive the REAL
--     renderContent in both the idle and the running branch, and assert both
--     the stack balance and that the buttons reach synthrun.
-- ---------------------------------------------------------------------------
;(function()
    local depth = { col = 0, item = 0, group = 0 };
    local function nop() end
    local IM = {};
    for _, n in ipairs({ 'Separator', 'Text', 'SameLine', 'Dummy',
        'SetTooltip', 'Spacing', 'Image', 'InvisibleButton' }) do IM[n] = nop; end
    IM.PushStyleColor = function() depth.col = depth.col + 1; end
    IM.PopStyleColor  = function(n) depth.col = depth.col - (tonumber(n) or 1); end
    IM.PushItemWidth  = function() depth.item = depth.item + 1; end
    IM.PopItemWidth   = function() depth.item = depth.item - 1; end
    IM.BeginGroup     = function() depth.group = depth.group + 1; end
    IM.EndGroup       = function() depth.group = depth.group - 1; end
    IM.CalcTextSize   = function(s) return #tostring(s) * 8; end
    IM.IsItemHovered  = function() return true; end        -- exercise every tooltip
    IM.IsItemClicked  = function() return false; end
    IM.GetCursorScreenPos  = function() return 0, 0; end
    IM.GetWindowDrawList   = function()
        return { AddRectFilled = nop, AddCircleFilled = nop };
    end
    -- Cursor + coloured text are RECORDED, not no-op'd: the craft-skill row
    -- (2026-08-03) is the first thing in this file whose whole point is a
    -- COLOUR, so the test has to be able to read the colour back.
    local curX, drawn = 0, {};
    IM.GetCursorPosX = function() return curX; end
    IM.SetCursorPosX = function(x) curX = x; end
    IM.TextColored   = function(c, s) drawn[#drawn + 1] = { col = c, txt = tostring(s) }; end
    local function drawnColor(txt)
        for _, d in ipairs(drawn) do if d.txt == txt then return d.col; end end
        return nil;
    end

    local clickId, editId, editVal, itemActive = nil, nil, nil, false;
    IM.Button       = function(label) return clickId ~= nil and label:find(clickId, 1, true) ~= nil; end
    IM.IsItemActive = function() return itemActive; end
    IM.InputInt     = function(label, buf)
        if editId ~= nil and label:find(editId, 1, true) ~= nil then buf[1] = editVal; return true; end
        return false;
    end

    -- craftwatch stand-in: records what the bar writes back.
    local waitVal, wrote = 30, {};
    local CW = {
        WAIT_MIN = 20, WAIT_MAX = 120,
        getCraft = function() return 'Alchemy'; end,
        isEnabled = function() return false; end,
        setEnabled = function(v) wrote.enabled = v; end,
        selectCraft = function(c) wrote.craft = c; end,
        getGoal = function() return 'hq'; end,
        setGoal = function(g) wrote.goal = g; end,
        getSynthWait = function() return waitVal; end,
        setSynthWait = function(n) waitVal = n; wrote.wait = n; return n; end,
        lastSynth = function() return { name = 'Bronze Ingot', skill = 'Smithing', lv = 8 }; end,
        -- The skill row: one capped craft, one with room, one never joined and
        -- one unreadable, so all four colour branches are drawn in a single
        -- render. The real reader is craftwatch.craftSkillInfo (headless-tested
        -- in run_tests T24h..T24v); this stub only has to feed the bar.
        craftRankName  = function(r) return ({ [5] = 'Journeyman', [9] = 'Veteran' })[r]; end,
        craftSkillInfo = function(cr)
            if cr == 'Woodworking'  then return { skill = 100, rank = 9, cap = 100, capped = true  }; end
            if cr == 'Smithing'     then return { skill = 58,  rank = 5, cap = 60,  capped = false }; end
            if cr == 'Goldsmithing' then return { skill = 0,   rank = 0, cap = 10,  capped = false }; end
            if cr == 'Clothcraft'   then return nil; end
            return { skill = 12, rank = 1, cap = 20, capped = false };
        end,
    };
    -- synthrun stand-in: status drives the branch, start/stop record the click.
    local runStatus, calls = nil, {};
    local SR = {
        status = function() return runStatus; end,
        start  = function(n) calls[#calls + 1] = 'start:' .. tostring(n); return true; end,
        stop   = function() calls[#calls + 1] = 'stop'; return true; end,
    };

    local NAMES = { 'imgui', 'dlac\\feature\\craftwatch', 'dlac\\feature\\synthrun', 'dlac\\ui\\craftbar' };
    local saved = {};
    for _, k in ipairs(NAMES) do saved[k] = package.loaded[k]; end
    package.loaded['imgui'] = IM;
    package.loaded['dlac\\feature\\craftwatch'] = CW;
    package.loaded['dlac\\feature\\synthrun'] = SR;
    package.loaded['dlac\\ui\\craftbar'] = nil;

    local ok, cb = pcall(require, 'dlac\\ui\\craftbar');
    check('CB1 craftbar re-requires against a stub imgui', ok and type(cb.renderContent), 'function');
    if ok then
        -- IDLE. This single call is the whole point of the section: it executes
        -- every line of the new row, so a typo'd imgui name or a nil global
        -- fails HERE instead of in the field.
        local ran, err = pcall(cb.renderContent, 460);
        check('CB2 idle renderContent runs clean', ran, true);
        if not ran then print('  CB2 error: ' .. tostring(err)); end
        check('CB3 idle: colour stack balanced', depth.col, 0);
        check('CB4 idle: item-width stack balanced', depth.item, 0);
        check('CB4a idle: group stack balanced', depth.group, 0);

        -- The skill row (2026-08-03). BLUE is the whole feature, so assert the
        -- colour and not just that the number was drawn: capped reads blue
        -- (B > R), uncapped reads the neutral grey, and an unreadable craft
        -- prints '--' rather than a made-up number.
        drawn = {}; curX = 0;
        pcall(cb.renderContent, 460);
        local capped, plain = drawnColor('100'), drawnColor('58');
        check('CB4b a capped skill is drawn', type(capped), 'table');
        check('CB4c ...in blue, not grey',    (capped ~= nil) and (capped[3] > capped[1] + 0.2), true);
        check('CB4d an uncapped skill is grey', (plain ~= nil) and (plain[1] == plain[3]), true);
        check('CB4e a never-joined guild shows 0', type(drawnColor('0')), 'table');
        check('CB4f an unreadable craft shows --', type(drawnColor('--')), 'table');
        check('CB4g ...and 0 is dimmed, not blue',
              (function() local c = drawnColor('0'); return c ~= nil and c[3] < 0.5; end)(), true);

        -- The repeat buttons reach synthrun with the right count.
        calls = {}; clickId = '##cbrep3';
        pcall(cb.renderContent, 460);
        check('CB5 the 3 button starts a batch of 3', calls[1], 'start:3');
        calls = {}; clickId = '##cbrep6';
        pcall(cb.renderContent, 460);
        check('CB6 the 6 button starts a batch of 6', calls[1], 'start:6');
        clickId = nil;

        -- RUNNING: Last Synth becomes Stop, and the number buttons go dead.
        runStatus = { done = 2, total = 6, stage = 'cool', nextIn = 12 };
        depth.col, depth.item = 0, 0;
        local ran2 = pcall(cb.renderContent, 460);
        check('CB7 running renderContent runs clean', ran2, true);
        check('CB8 running: colour stack balanced', depth.col, 0);
        check('CB9 running: item-width stack balanced', depth.item, 0);

        calls = {}; clickId = '##cblast';
        pcall(cb.renderContent, 460);
        check('CB10 Last Synth is the Stop button mid-run', calls[1], 'stop');

        -- Locked, not merely discouraged: the click is DROPPED, so a double
        -- click can never stack a second batch on the first (Henrik).
        calls = {}; clickId = '##cbrep4';
        pcall(cb.renderContent, 460);
        check('CB11 number buttons are dead while a batch runs', #calls, 0);
        clickId = nil;

        -- The wait box is not editable mid-run either.
        wrote.wait = nil; editId = '##cbwait'; editVal = 55;
        pcall(cb.renderContent, 460);
        check('CB12 the wait box is not editable mid-run', wrote.wait, nil);

        -- IDLE again: editing commits through craftwatch.
        runStatus = nil;
        pcall(cb.renderContent, 460);
        check('CB13 editing the wait box persists it', wrote.wait, 55);

        -- Top clamps on every keystroke; the FLOOR only on blur, or typing "45"
        -- would be unreachable (you would pass 4 on the way).
        wrote.wait = nil; editVal = 999;
        pcall(cb.renderContent, 460);
        check('CB14 an over-range wait clamps to the ceiling', wrote.wait, 120);
        editId = nil; itemActive = true; waitVal = 120;
        -- simulate a half-typed value sitting in the buffer while still focused
        editId = '##cbwait'; editVal = 4; wrote.wait = nil;
        pcall(cb.renderContent, 460);
        check('CB15 a low value is NOT clamped while you are still typing', wrote.wait, nil);
        editId = nil; itemActive = false;
        pcall(cb.renderContent, 460);
        check('CB16 ...and clamps up to the floor on blur', wrote.wait, 20);
    end

    for _, k in ipairs(NAMES) do package.loaded[k] = saved[k]; end
end)();

-- ---------------------------------------------------------------------------
-- 7d. menuui RENDER stack balance (2026-07-24) -- the header Menu, the level
--     override and the Settings panel are three window-scope popups drawn in one
--     pass, and Settings pushes a style colour for the SELECTED open-mode button.
--     Same crash class as HB/S50: an unpaired EndPopup or PopStyleColor is native
--     UB inside ImGui that no pcall catches. Drive renderPopups with every popup
--     shut AND with them open, and assert every stack returns to 0.
--
--     Also pins the thing the icon column exists for: with filetex handing back nil
--     (which is exactly what it does headlessly -- no d3d, no ffi), every row must
--     STILL reserve its icon cell, so dropping the PNGs in later shifts nothing.
-- ---------------------------------------------------------------------------
;(function()
    local depth = { popup = 0, col = 0, win = 0 };
    local drew  = { dummy = 0, image = 0, selectable = 0, checkbox = 0, input = 0, imagebutton = 0 };
    local popupOpen = false;
    local repairClick, repairCalls = false, 0;
    local function nop() end
    local IM = setmetatable({}, { __index = function() return nop; end });
    IM.BeginPopup     = function() if popupOpen then depth.popup = depth.popup + 1; end return popupOpen; end
    IM.EndPopup       = function() depth.popup = depth.popup - 1; end
    IM.PushStyleColor = function() depth.col = depth.col + 1; end
    IM.PopStyleColor  = function(n) depth.col = depth.col - (tonumber(n) or 1); end
    IM.Begin          = function() depth.win = depth.win + 1; return true; end
    IM['End']         = function() depth.win = depth.win - 1; end
    IM.Selectable     = function() drew.selectable = drew.selectable + 1; return false; end
    IM.Dummy          = function() drew.dummy = drew.dummy + 1; end
    IM.Image          = function() drew.image = drew.image + 1; end
    IM.ImageButton    = function() drew.imagebutton = drew.imagebutton + 1; return false; end
    IM.Button         = function(label) return repairClick and label == 'Repair gear data##dlac_catalogrepair'; end
    IM.SmallButton    = function() return false; end
    IM.Checkbox       = function() drew.checkbox = drew.checkbox + 1; return false; end
    IM.InputText      = function() drew.input = drew.input + 1; return false; end
    IM.IsItemHovered  = function() return false; end
    IM.GetWindowWidth = function() return 900; end
    -- Settings is tabbed (2026-11-13). `tabPick` = which tab the stub shows:
    -- nil = every page (the count below covers them all), a label = that one.
    local tabs, tabPick, tabsSeen = { bar = 0, item = 0 }, nil, {};
    IM.BeginTabBar  = function() tabs.bar = tabs.bar + 1; return true; end
    IM.EndTabBar    = function() tabs.bar = tabs.bar - 1; end
    IM.BeginTabItem = function(label)
        local name = tostring(label):match('^(.-)###') or tostring(label);
        tabsSeen[#tabsSeen + 1] = name;
        if tabPick ~= nil and name ~= tabPick then return false; end
        tabs.item = tabs.item + 1; return true;
    end
    IM.EndTabItem   = function() tabs.item = tabs.item - 1; end

    local NAMES = { 'dlac\\ui\\menuui', 'dlac\\ui\\filetex', 'dlac\\ui\\uistyle', 'imgui' };
    local saved = {};
    for _, k in ipairs(NAMES) do saved[k] = package.loaded[k]; end

    package.loaded['imgui'] = IM;
    -- filetex returns nil headless anyway; stubbing it makes that explicit and keeps
    -- the section honest if the real one ever gains a headless path.
    package.loaded['dlac\\ui\\filetex'] = { handle = function() return nil; end };
    package.loaded['dlac\\ui\\menuui'] = nil;
    local ok, mn = pcall(require, 'dlac\\ui\\menuui');
    check('MN1 menuui re-requires against a stub imgui', ok and type(mn.renderPopups), 'function');
    if ok then
        local ui = { showAll = { false } };
        local flags = { debug = false, autosync = true, viewids = false, autobuildimport = true,
                        gearwarn = true, buildstored = true };
        mn.configure({
            ui = ui, COL = host.services.COL, sf = { flags = flags,
                repairGear = function() repairCalls = repairCalls + 1; return 1; end },
            optim = { buildAtMaxLevel = true },
            callImport = nop, dumpAugs = nop, refreshGear = nop, refreshOwnedCounts = nop,
            setVisible = nop, mainJob = function() return 5; end,
        });

        -- every popup shut: the common frame
        popupOpen = false;
        check('MN2 renders with every popup shut', pcall(mn.renderPopups), true);
        check('MN3 shut: popup stack balanced', depth.popup, 0);
        check('MN4 shut: colour stack balanced', depth.col, 0);
        check('MN5 shut: no rows drawn', drew.selectable, 0);

        -- popups open, not debugging: 6 rows, each reserving an icon cell
        popupOpen = true;
        drew.selectable, drew.dummy, drew.image = 0, 0, 0;
        check('MN6 renders with popups open', pcall(mn.renderPopups), true);
        check('MN7 open: popup stack balanced', depth.popup, 0);
        check('MN8 open: colour stack balanced', depth.col, 0);
        check('MN9 open: Begin/End balanced',   depth.win, 0);
        check('MN10 eight menu rows drawn', drew.selectable, 8);   -- +wishlist (2026-07-27), +NM Compendium (2026-08-04)
        check('MN11 every row reserved an icon cell (no PNG -> Dummy)', drew.dummy >= 6, true);
        check('MN12 no texture drawn when filetex has none', drew.image, 0);
        -- The bodies run GUARDED, so an exception inside one would otherwise be
        -- invisible to this section and ship as a blank panel. Count what each body
        -- draws LAST-ish and assert it: the Settings panel owns 8 checkboxes, the
        -- level panel owns the typed-number InputText. If either body dies early,
        -- these drop and the section fails instead of lying.
        -- 14 Settings + 12 Features (6 tabs + 6 menu rows, lib\featuregate,
        -- 2026-08-26): the gate section renders whenever featuregate loads,
        -- which headless it always does.
        check('MN12a CEXI Settings body ran to completion (26 checkboxes, no Stable)', drew.checkbox, 26);
        check('MN12b level body drew its typed-number box', drew.input, 1);

        -- Settings in tabs: four pages, every Begin closed, and each page a
        -- SHORT one -- the point of the split is that no page is the old column.
        check('MN12f Settings tab stack balanced', tabs.bar + tabs.item, 0);
        check('MN12g the five Settings tabs, in order', table.concat(tabsSeen, ','), 'Display,Gear,Controller,Features,Advanced');
        local perTab, total = {}, 0;
        for _, name in ipairs({ 'Display', 'Gear', 'Controller', 'Features', 'Advanced' }) do
            tabPick = name; drew.checkbox = 0;
            check('MN12h ' .. name .. ' page renders alone', pcall(mn.renderPopups), true);
            perTab[name] = drew.checkbox; total = total + drew.checkbox;
            check('MN12i ' .. name .. ' page leaves the tab stack balanced', tabs.bar + tabs.item, 0);
        end
        check('MN12j the pages together hold every setting, once', total, 26);
        check('MN12k Display: the four window ticks', perTab.Display, 4);
        check('MN12l Gear: library + Auto-build ticks', perTab.Gear, 7);
        check('MN12m Features: tabs + menu rows', perTab.Features, 12);
        -- Headless the binding is the old one, so the Controller page says
        -- "not available" and offers no switch (feature\padnav.supported).
        check('MN12q Controller: no switch on a binding that cannot do it', perTab.Controller, 0);
        check('MN12n Advanced: debug + the two addon switches', perTab.Advanced, 3);
        -- A page that throws must still close its tab item and bar.
        tabPick = 'Gear';
        local realCheckbox = IM.Checkbox;
        IM.Checkbox = function() error('injected Settings page failure'); end
        pcall(mn.renderPopups);
        IM.Checkbox = realCheckbox;
        check('MN12o a page that throws still closes its tab', tabs.bar + tabs.item, 0);
        check('MN12p ...and the popup', depth.popup, 0);
        tabPick = nil;
        -- A binding without tabs: the same pages, one under the other.
        local bar = IM.BeginTabBar; IM.BeginTabBar = nil; rawset(IM, 'BeginTabBar', false);
        drew.checkbox = 0;
        check('MN12q renders without a tab API', pcall(mn.renderPopups), true);
        check('MN12r ...with every setting still there', drew.checkbox, 26);
        rawset(IM, 'BeginTabBar', bar);

        repairClick = true;
        check('MN12c gear repair action renders', pcall(mn.renderPopups), true);
        check('MN12d gear repair action uses the shared repair flow', repairCalls, 1);
        check('MN12e repair action leaves popup stack balanced', depth.popup, 0);
        repairClick = false;

        -- debug on: the developer quartet appears
        flags.debug = true;
        drew.selectable = 0;
        check('MN13 renders under debug', pcall(mn.renderPopups), true);
        check('MN14 debug adds the four developer rows', drew.selectable, 12);
        check('MN15 debug: popup stack balanced', depth.popup, 0);
        check('MN16 debug: colour stack balanced', depth.col, 0);
        flags.debug = false;

        -- the Settings open-mode row tints the SELECTED button: push must be popped
        ui._openMode = 'job';
        check('MN17 renders with an open-mode selected', pcall(mn.renderPopups), true);
        check('MN18 selected-mode tint balanced', depth.col, 0);

        -- The FOOD section (2026-07-30): rows drawn INSIDE the menu popup from
        -- feature\foodwatch -- a Selectable, the item's own texture and two coloured
        -- labels each. Same crash class as everything else here, and the real module
        -- draws nothing headlessly (no character, no bags), so it is driven with a
        -- stub or it would never be rendered by this suite at all.
        local savedFW = package.loaded['dlac\\feature\\foodwatch'];
        local savedIC = package.loaded['dlac\\ui\\itemicons'];
        local stubFW = {
            _fmtAgo = function() return '5m ago'; end,
            menu = function()
                return { { id = 1, name = 'Sole Sushi',     count = 11, at = 0, cmd = '/item "Sole Sushi" <me>' },
                         { id = 2, name = 'Meat Mithkabob', count = 3,  at = 0, cmd = '/item "Meat Mithkabob" <me>' } };
            end,
        };
        package.loaded['dlac\\feature\\foodwatch'] = stubFW;
        package.loaded['dlac\\ui\\itemicons'] = { handleOf = function() return 4242; end };
        drew.selectable, drew.image = 0, 0;
        check('MN18a renders with food to eat', pcall(mn.renderPopups), true);
        check('MN18b food adds its two rows', drew.selectable, 10);
        check('MN18c ...each with the item\'s own icon', drew.image, 2);
        check('MN18d food: popup stack balanced', depth.popup, 0);
        check('MN18e food: colour stack balanced', depth.col, 0);
        -- Out of everything: the section must draw NOTHING -- an empty heading would
        -- be a permanent reminder that you have no food.
        stubFW.menu = function() return {}; end
        drew.selectable = 0;
        check('MN18f renders with nothing to eat', pcall(mn.renderPopups), true);
        check('MN18g ...and the whole section vanishes', drew.selectable, 8);
        -- A foodwatch that THROWS must cost its own rows, never the menu (guarded).
        stubFW.menu = function() error('food boom'); end
        drew.selectable = 0;
        check('MN18h a throwing food section does not take the menu down',
              pcall(mn.renderPopups), true);
        check('MN18i ...the roster still drew', drew.selectable, 8);
        check('MN18j ...and the popup stack survived it', depth.popup, 0);

        -- THE ACTIVE-FOOD ROW (2026-08-01). Its empty case is the OPPOSITE of the
        -- eat rows': the moment you most need to be told what you are under is
        -- after a relog with nothing left to eat, so it MUST draw when menu() is
        -- empty. MN18g proves the eat rows vanish there; this proves the naming
        -- row does not vanish with them.
        stubFW.menu     = function() return {}; end
        stubFW.status   = function()
            return { active = true, current = { id = 7, name = 'Pork Cutlet', at = 0 }, recent = {} };
        end
        stubFW.statsFor = function()
            return { lines = { 'HP +40', 'Attack +20% (cap 120)' }, dur = 10800, src = 'server' };
        end
        -- These two ECHO their argument instead of returning a fixed string: the
        -- tooltip now chooses between two durations and two elapsed times, and a
        -- stub that ignored its input would let either choice pass.
        stubFW._fmtDur  = function(s) return (tonumber(s) ~= nil) and ('DUR' .. tostring(s)) or nil; end
        stubFW._fmtAgo  = function(s) return 'AGO' .. tostring(math.floor(tonumber(s) or -1)); end
        stubFW._fmtLeft = function(s) return (tonumber(s) ~= nil) and ('LEFT' .. tostring(s)) or nil; end
        drew.selectable, drew.image = 0, 0;
        check('MN18k the active food draws with nothing left to eat', pcall(mn.renderPopups), true);
        check('MN18l ...as one row on top of the roster', drew.selectable, 9);
        check('MN18m ...carrying the food\'s own icon', drew.image, 1);

        -- The hover IS the feature: the row names the food, the tooltip says what
        -- it does. Those lines are the server's own text and are full of literal
        -- '%' -- unescaped, imgui's printf would print a heap address instead
        -- (the panelkit law, 2026-07-30).
        local function hoverTip()
            local tips = {};
            IM.IsItemHovered = function() return true; end
            IM.SetTooltip    = function(t) tips[#tips + 1] = tostring(t); end
            pcall(mn.renderPopups);
            IM.IsItemHovered = function() return false; end
            IM.SetTooltip    = nil;
            for _, t in ipairs(tips) do
                if t:find('Pork Cutlet', 1, true) then return t; end
            end
            return nil;
        end

        -- The MEASURED meal wins over the food's book value, and time SPENT UNDER
        -- the food wins over wall clock. Both matter for the same reason: the book
        -- says 3 hr for a Pork Cutlet that ran 6 under Sigil, and wall clock counts
        -- the hours you were logged out, when the food was paused.
        stubFW.status = function()
            return { active = true, current = { id = 7, name = 'Pork Cutlet', at = 0 },
                     recent = {}, dur = 21597, left = 20997, used = 600 };
        end
        local foodTip = hoverTip();
        check('MN18n the hover names the food', foodTip ~= nil, true);
        check('MN18o ...says how long the MEASURED meal lasts',
              (foodTip or ''):find('DUR21597', 1, true) ~= nil, true);
        check('MN18o2 ...not the food\'s book value',
              (foodTip or ''):find('DUR10800', 1, true), nil);
        check('MN18o3 ...and counts only time spent UNDER it',
              (foodTip or ''):find('AGO600', 1, true) ~= nil, true);
        check('MN18p ...and lists what it gives', (foodTip or ''):find('HP +40', 1, true) ~= nil, true);
        check('MN18q ...with every percent sign escaped',
              (foodTip or ''):find('+20%% (cap 120)', 1, true) ~= nil, true);
        check('MN18q1 ...and counts down beside the length',
              (foodTip or ''):find('DUR21597 food -- LEFT20997.', 1, true) ~= nil, true);

        -- A meal recorded before the duration was measured: the length and the
        -- elapsed both fall back, and neither falls over. The countdown does NOT
        -- fall back -- `left` never depended on the measurement -- so an old row
        -- still counts down even though it cannot say how much is spent.
        stubFW.status = function()
            return { active = true, current = { id = 7, name = 'Pork Cutlet', at = 0 },
                     recent = {}, dur = nil, left = 20997, used = nil };
        end
        local oldTip = hoverTip();
        check('MN18q2 an unmeasured meal falls back to the book duration',
              (oldTip or ''):find('DUR10800', 1, true) ~= nil, true);
        check('MN18q3 ...and to wall clock for the elapsed',
              (oldTip or ''):find('AGO600', 1, true), nil);
        check('MN18q4 ...but still counts down', (oldTip or ''):find('LEFT20997', 1, true) ~= nil, true);

        -- Nothing decodable at all: no countdown, and the line does not go blank.
        stubFW.status = function()
            return { active = true, current = { id = 7, name = 'Pork Cutlet', at = 0 },
                     recent = {}, dur = nil, left = nil, used = nil };
        end
        local bareTip = hoverTip();
        check('MN18q5 an undecodable timer drops the countdown, keeps the length',
              (bareTip or ''):find('DUR10800 food.', 1, true) ~= nil, true);
        check('MN18q6 ...and says nothing about time left',
              (bareTip or ''):find('LEFT', 1, true), nil);
        stubFW.status = function()
            return { active = true, current = { id = 7, name = 'Pork Cutlet', at = 0 }, recent = {} };
        end

        -- Effect up but NOT nameable (nothing eaten on dlac's watch): the row says
        -- no more than the game's own icon already does, so it draws nothing.
        stubFW.status = function() return { active = true, current = nil, recent = {} }; end
        drew.selectable = 0;
        check('MN18r an unnameable food draws no row at all', pcall(mn.renderPopups), true);
        check('MN18s ...leaving just the roster', drew.selectable, 8);
        -- A throwing status() costs the row, never the menu.
        stubFW.status = function() error('status boom'); end
        drew.selectable = 0;
        check('MN18t a throwing status does not take the menu down',
              pcall(mn.renderPopups), true);
        check('MN18u ...and the roster still drew', drew.selectable, 8);

        package.loaded['dlac\\feature\\foodwatch'] = savedFW;
        package.loaded['dlac\\ui\\itemicons'] = savedIC;

        -- activate() routes without imgui, and arms popups by flag (never nests)
        check('MN19 teleports row arms the existing popup',
            (function() mn.activate('teleports'); return ui._tpOpen; end)(), true);
        check('MN20 level row arms the level popup',
            (function() mn.activate('level'); return ui._lvlOpen; end)(), true);
        check('MN21 settings row arms the settings popup',
            (function() mn.activate('settings'); return ui._setOpen; end)(), true);

        -- The NM Compendium row must reach the SAME entry point `/dl nm window`
        -- uses (Henrik, 2026-08-04: "I want this to point to the same window as
        -- /dl nm window"). Pinned by capturing nmlookup.openWindow rather than
        -- by watching nmui, because the requirement is that the two surfaces
        -- share ONE door -- a row that opened the window some other way would
        -- still look right on screen and drift the moment the door changes.
        do
            local savedNML = package.loaded['dlac\\feature\\nmlookup'];
            local seen = nil;
            package.loaded['dlac\\feature\\nmlookup'] = {
                openWindow = function(q, zid) seen = { q = q, zid = zid }; return true; end,
            };
            local routed = mn.activate('nm');
            package.loaded['dlac\\feature\\nmlookup'] = savedNML;
            check('MN21a the NM Compendium row routes',            routed, true);
            check('MN21b ...through nmlookup.openWindow',          seen ~= nil, true);
            check('MN21c ...with no query, so it opens on the area', seen and seen.q, '');
            check('MN21d ...and no zone, so openWindow reads it',  seen and seen.zid, nil);
        end

        -- the header button entry gearui's btns loop consumes. With filetex handing
        -- back nil (the headless case) it is the labelled wide text button.
        local hb = mn.headerButton();
        check('MN22 header button is declarative', type(hb.fn), 'function');
        check('MN23 header button is labelled Menu', hb.l, 'Menu');
        check('MN24 header button click arms the menu',
            (function() hb.fn(); return ui._menuOpen; end)(), true);

        -- ...and with art present it becomes a 26px SELF-DRAWN icon button. The
        -- declared width must match what is actually drawn: gearui right-aligns the
        -- header by summing b.w, so a lying width shifts the whole row.
        package.loaded['dlac\\ui\\filetex'] = { handle = function() return 4242; end };
        local hbi = mn.headerButton();
        check('MN27 art present -> self-drawn entry', type(hbi.render), 'function');
        check('MN28 art present -> icon width', hbi.w, mn._MENU_BTN_W);
        check('MN29 art present -> no text label', hbi.l, nil);
        check('MN30 icon entry still carries the tooltip', type(hbi.tip), 'string');
        drew.imagebutton = 0;
        check('MN31 icon entry renders', pcall(hbi.render), true);
        check('MN32 icon entry drew an ImageButton', drew.imagebutton, 1);
        -- the Developer heading draws its icon once, not once per row
        ui._openMode = 'never';
        flags.debug = true;
        drew.image = 0;
        check('MN33 renders debug section with art', pcall(mn.renderPopups), true);
        check('MN34 debug heading drew one icon per row + one heading', drew.image, 9);
        check('MN35 debug section: popup stack balanced', depth.popup, 0);
        flags.debug = false;
        package.loaded['dlac\\ui\\filetex'] = { handle = function() return nil; end };

        -- auto-open: fires once for 'login', and drives gearui's visibility
        local opened = 0;
        mn.configure({
            ui = ui, COL = host.services.COL, sf = { flags = flags },
            setVisible = function(v) if v then opened = opened + 1; end end,
            mainJob = function() return 5; end,
        });
        ui._openMode, ui._autoOpened, ui._autoOpenJob = 'login', nil, nil;
        mn.autoOpenTick(); mn.autoOpenTick(); mn.autoOpenTick();
        check('MN25 login mode opens exactly once', opened, 1);
        check('MN26 auto-open remembered the job', ui._autoOpenJob, 5);
    end

    for _, k in ipairs(NAMES) do package.loaded[k] = saved[k]; end
    package.loaded['imgui'] = nil;
end)();

-- ---------------------------------------------------------------------------
-- 7e. Mode library section RENDER (ADR 0019, 2026-07-25).
--
-- This section exists because of a bug it would have caught: the first draft called
-- a helper `helpLine()` that does not exist anywhere in the repo. Loading the module
-- proves nothing about that -- an undefined global is only an error when the line
-- actually RUNS -- and S1 merely requires triggersui. So drive the real render path
-- against a stub imgui and assert it completes AND leaves every stack balanced.
-- ---------------------------------------------------------------------------
;(function()
    local depth = { popup = 0, col = 0, win = 0, child = 0 };
    local function nop() end
    local IM = setmetatable({}, { __index = function() return nop; end });
    IM.BeginPopup     = function() return false; end     -- popups shut: the common frame
    IM.EndPopup       = function() depth.popup = depth.popup - 1; end
    IM.PushStyleColor = function() depth.col = depth.col + 1; end
    IM.PopStyleColor  = function(n) depth.col = depth.col - (tonumber(n) or 1); end
    IM.Begin          = function() depth.win = depth.win + 1; return true; end
    IM['End']         = function() depth.win = depth.win - 1; end
    IM.BeginChild     = function() depth.child = depth.child + 1; return true; end
    IM.EndChild       = function() depth.child = depth.child - 1; end
    IM.Button         = function() return false; end
    IM.SmallButton    = function() return false; end
    IM.Selectable     = function() return false; end
    IM.IsItemHovered  = function() return false; end
    IM.InputText      = function() return false; end
    IM.InputTextMultiline = function() return false; end
    IM.GetContentRegionAvail = function() return 700, 400; end
    IM.CalcTextSize   = function() return 60, 14; end

    local NAMES = { 'dlac\\ui\\triggersui', 'dlac\\gear\\modeslibrary', 'imgui' };
    local saved = {};
    for _, k in ipairs(NAMES) do saved[k] = package.loaded[k]; end

    package.loaded['imgui'] = IM;
    package.loaded['dlac\\ui\\triggersui'] = nil;
    local ok, tg = pcall(require, 'dlac\\ui\\triggersui');
    check('MLU1 triggersui re-requires against a stub imgui', ok and type(tg), 'table');
    if ok then
        check('MLU2 the Mode library section is exposed', type(tg.renderModeLibrary), 'function');
        -- Unconfigured: no deps, no character, no library file. It must still render
        -- (the empty-library case) rather than error -- this is the exact call that
        -- caught the undefined helper.
        local rok, rerr = pcall(tg.renderModeLibrary, 'WAR', 75);
        check('MLU3 renders with no deps and no library', rok, true);
        if not rok then
            check('MLU3a ...error was', tostring(rerr), '(none)');
        end
        check('MLU4 colour stack balanced', depth.col, 0);
        check('MLU5 Begin/End balanced',    depth.win, 0);
        check('MLU6 child stack balanced',  depth.child, 0);
        -- Twice in a row: the second pass exercises the cached-library path.
        check('MLU7 renders again (cached path)', pcall(tg.renderModeLibrary, 'WAR', 75), true);
        check('MLU8 still balanced', depth.col + depth.win + depth.child, 0);

        -- The per-mode "save to library" entry point. It is exposed on M ON PURPOSE:
        -- renderModeBox is defined ABOVE the library code in the chunk, so calling the
        -- local directly would resolve to a nil GLOBAL -- silent until the button is
        -- pressed. Pinning that it exists on M is pinning the fix.
        check('MLU9 per-mode capture is reachable from the mode box',
            type(tg.captureModeToLibrary), 'function');
        -- Unconfigured (no character, no data dir) it must REPORT, not throw: the mode
        -- box calls it straight from a click handler inside the render pass.
        local cok, cres = pcall(tg.captureModeToLibrary, 'DT', false);
        check('MLU10 capture never throws unconfigured', cok, true);
        check('MLU11 ...it returns a status instead', (cres == 'error' or cres == 'exists' or cres == 'added'), true);

        -- TC. Trigger CASES, read-side (issue #125, slice 1/5). The rule list is
        -- now case-aware over the EXISTING schema: a multi-condition `|` entry
        -- renders as a bordered `| case` box, single-condition entries stay
        -- standalone `|` lines, and a rule with neither renders as before.
        check('TC1 caseSplit is exposed', type(tg.caseSplit), 'function');
        if type(tg.caseSplit) == 'function' then
            local singles, cases = tg.caseSplit({ { buff = 'Sleep' }, { buff = 'Lullaby' } });
            check('TC2 single-condition entries are standalones, zero cases',
                #singles == 2 and #cases == 0, true);
            local s2, c2 = tg.caseSplit({ { buff = 'Sleep' }, { buff = 'Burst', tpabove = 1000 } });
            check('TC3 a multi-condition entry becomes a | case',
                #s2 == 1 and #c2 == 1, true);
            check('TC4 keys are lowercased for standalones',
                tg.caseSplit({ { Buff = 'Sleep' } })[1].key, 'buff');
            local a0, b0 = tg.caseSplit(nil);
            check('TC5 no whenAny -> no singles, no cases', #a0 == 0 and #b0 == 0, true);
        end
        -- Drive the REAL rule-box render: the case path only RUNS on a
        -- multi-condition rule, so a load test would never catch a nil helper.
        check('TC6 renderTrigRuleBox is exposed', type(tg.renderTrigRuleBox), 'function');
        if type(tg.renderTrigRuleBox) == 'function' then
            check('TC7 renders a case-less rule (the old path)',
                pcall(tg.renderTrigRuleBox, 'Precast', 1,
                    { when = { name = 'Cure IV' }, set = 'CureSet' }, { 'CureSet' }, 190), true);
            check('TC8 renders a rule with a standalone | condition',
                pcall(tg.renderTrigRuleBox, 'Precast', 2,
                    { when = { status = 'Engaged' }, whenAny = { { tpabove = 1000 } }, set = 'TpSet' },
                    { 'TpSet' }, 190), true);
            check('TC9 renders a rule bearing a | case box',
                pcall(tg.renderTrigRuleBox, 'Precast', 3,
                    { when = { status = 'Engaged' },
                      whenAny = { { buff = 'Burst', tpabove = 1000 }, { buff = 'Sleep' } },
                      set = 'CaseSet' }, { 'CaseSet' }, 190), true);
            check('TC10 stacks stay balanced through the case boxes',
                depth.col + depth.win + depth.child, 0);
            -- issue #126: the read-side display extends to `cases`-list rules --
            -- an `& case` (together-block member) and a `| case` with an internal
            -- OR leg, both rendered with the same bordered-box visual language.
            check('TC11 renders a rule bearing an & case (internal OR rows)',
                pcall(tg.renderTrigRuleBox, 'Precast', 4,
                    { when = { magictype = 'Black Magic' },
                      cases = { { op = '&', when = {}, whenAny = { { element = 'Fire' }, { element = 'Ice' } } } },
                      set = 'NukeSet' }, { 'NukeSet' }, 190), true);
            check('TC12 renders a | case that carries an internal OR leg',
                pcall(tg.renderTrigRuleBox, 'Precast', 5,
                    { when = { status = 'Engaged' },
                      cases = { { op = '|', when = { magictype = 'Black Magic' }, whenAny = { { element = 'Fire' } } } },
                      set = 'MixSet' }, { 'MixSet' }, 190), true);
            check('TC13 renders body + | leg + & case + | case all at once',
                pcall(tg.renderTrigRuleBox, 'Precast', 6,
                    { when = { magictype = 'Black Magic' }, whenAny = { { buff = 'Sleep' } },
                      cases = { { op = '&', when = {}, whenAny = { { element = 'Fire' } } },
                                { op = '|', when = { status = 'Engaged', tpabove = 1000 } } },
                      set = 'MaxSet' }, { 'MaxSet' }, 190), true);
            check('TC14 stacks stay balanced through the cases-list boxes',
                depth.col + depth.win + depth.child, 0);
        end

        -- MLK. MODE LOCKS (2026-08-03). The window body only RUNS when a player
        -- opens it on a real job, so a load test proves nothing about it -- the
        -- same reason renderTrigRuleBox is exposed. Driven here with a real mode
        -- definition against the stub imgui: an undefined helper or an
        -- unbalanced child would otherwise stay invisible until the first click.
        check('MLK1 the Mode Locks body is exposed', type(tg.renderModeLocksBody), 'function');
        if type(tg.renderModeLocksBody) == 'function' then
            -- A CYCLE with locks on one of its values: the value strip, the 16
            -- rows, the live line and the buttons all render.
            local cyc = { values = { 'Melee', 'Caster' },
                          locks = { ['Weapon:Melee'] = { Main = 'MeleeWpn', Sub = 'MeleeWpn' } } };
            local rok, rcond = pcall(tg.renderModeLocksBody, 'Weapon', cyc, 'Weapon:Melee');
            check('MLK2 renders a cycle mode with locks', rok, true);
            check('MLK3 the edited condition survives the pass', rok and rcond, 'Weapon:Melee');
            check('MLK4 stacks balanced through the locks window',
                depth.col + depth.win + depth.child, 0);
            -- A value with NO locks yet -- the empty case, which is what every
            -- player sees first.
            check('MLK5 renders a value with no locks at all',
                pcall(tg.renderModeLocksBody, 'Weapon', cyc, 'Weapon:Caster'), true);
            -- A bare TOGGLE: no values, so no value strip -- the branch the
            -- cycle path never touches.
            check('MLK6 renders a bare toggle (no value strip)',
                pcall(tg.renderModeLocksBody, 'DT', { locks = { ['DT'] = { Body = 'DTSet' } } }, 'DT'), true);
            -- A definition with NOTHING on it: a toggle created a minute ago.
            check('MLK7 renders an empty definition', pcall(tg.renderModeLocksBody, 'New', {}, 'New'), true);
            check('MLK8 still balanced after every shape',
                depth.col + depth.win + depth.child, 0);
        end

        -- The addon-state door to the live plan. Unconfigured (no character, no
        -- modestate) it must answer an EMPTY plan rather than throw: the Priority
        -- row and the Trigger Monitor both call it every frame.
        check('MLK9 modeLockLive is exposed', type(tg.modeLockLive), 'function');
        if type(tg.modeLockLive) == 'function' then
            local pok, plan = pcall(tg.modeLockLive);
            check('MLK10 it answers unconfigured instead of throwing', pok, true);
            check('MLK11 ...with a table', pok and type(plan), 'table');
        end

        -- The Trigger Monitor itself now carries a locks line + the queue count.
        -- It is a floating window rendered from the present hook, so nothing
        -- else in the suite would ever run it.
        check('MLK12 renders the Trigger Monitor with the locks line',
            pcall(tg.renderMonitor, { _tgMon = true }), true);
        check('MLK13 monitor leaves the stacks balanced',
            depth.col + depth.win + depth.child, 0);
        -- MLK14-MLK16. THE QUEUE COUNT ON THE FACE. The hover carries the
        -- detail, but the count is the prompt -- nobody hovers a line that looks
        -- correct, which is the whole reason the queue was invisible until
        -- Henrik asked where to find it. Driven through the real planner with
        -- two modes contesting one slot.
        local dspQ = package.loaded['dlac\\dispatch'];
        if dspQ ~= nil and type(dspQ.modeLockPlan) == 'function' then
            local qDefs = {
                weapon = { name = 'Weapon', values = { 'Melee' },
                           locks = { ['Weapon:Melee'] = { Main = 'MeleeWpn' } } },
                dt     = { name = 'DT', locks = { ['DT'] = { Main = 'DTWpn' } } },
            };
            local qPlan, qConf = dspQ.modeLockPlan(qDefs, { weapon = 'Melee', dt = true },
                                                   { dt = 1, weapon = 2 });
            check('MLK14 the planner produces a queue for the monitor to show',
                (qConf ~= nil) and #qConf, 1);
            check('MLK15 ...with the first arrival holding the slot',
                (qPlan.Main or {}).by, 'DT');
            check('MLK16 ...and the later one named as waiting',
                (qConf ~= nil) and qConf[1].lost.by or nil, 'Weapon:Melee');
        end
    end

    for _, k in ipairs(NAMES) do package.loaded[k] = saved[k]; end
    package.loaded['imgui'] = nil;
end)();

-- ---------------------------------------------------------------------------
-- CP. "copy this rule to..." -- the per-rule copy window (Henrik 2026-08-02). Its
--     pure core is pinned headless (run_tests RC*); what only a RENDER can catch
--     is what the craftbar lesson is about -- the popup BODY runs only while the
--     window is open, so an undefined name in there stays a silent nil global
--     until a player clicks the button.
--
--     BOTH axes are driven, because they share one classifier and one writer and
--     the crossing of them is the bug worth pinning: the JOBS list (other jobs of
--     this profile -- the ask) and the PROFILES list (the same job elsewhere).
--     Every row shape renders (source / create / add / unreadable), All ticks each
--     list separately, and the two Copy buttons run the whole write path.
--
--     The writes are aimed at a directory that does not exist and at a file that
--     cannot be backed up, ON PURPOSE: each destination must be reported by NAME
--     rather than throw or lie, the refused one must be left byte-identical, and
--     the suite must not litter the tree with files.
-- ---------------------------------------------------------------------------
;(function()
    local depth = { popup = 0, col = 0, win = 0, child = 0 };
    local CLICK, REC = nil, {};
    local function nop() end
    local function saw(text)
        for _, t in ipairs(REC) do if t:find(text, 1, true) ~= nil then return true; end end
        return false;
    end
    local function idxOf(text)
        for i, t in ipairs(REC) do if t:find(text, 1, true) ~= nil then return i; end end
        return math.huge;
    end
    local IM = setmetatable({}, { __index = function() return nop; end });
    IM.BeginPopup = function(id)
        if tostring(id) == '##dlac_trigcopy' then depth.popup = depth.popup + 1; return true; end
        return false;
    end
    IM.EndPopup       = function() depth.popup = depth.popup - 1; end
    IM.PushStyleColor = function() depth.col = depth.col + 1; end
    IM.PopStyleColor  = function(n) depth.col = depth.col - (tonumber(n) or 1); end
    IM.Begin          = function() depth.win = depth.win + 1; return true; end
    IM['End']         = function() depth.win = depth.win - 1; end
    IM.BeginChild     = function() depth.child = depth.child + 1; return true; end
    IM.EndChild       = function() depth.child = depth.child - 1; end
    IM.Button      = function(l) REC[#REC + 1] = tostring(l); return tostring(l) == CLICK; end
    IM.SmallButton = function(l) REC[#REC + 1] = tostring(l); return tostring(l) == CLICK; end
    IM.Checkbox    = function(l, b)
        REC[#REC + 1] = tostring(l);
        if tostring(l) == CLICK then b[1] = not b[1]; return true; end
        return false;
    end
    IM.Text          = function(t) REC[#REC + 1] = tostring(t); end
    IM.TextColored   = function(_, t) REC[#REC + 1] = tostring(t); end
    IM.IsItemHovered = function() return false; end
    IM.InputText     = function() return false; end
    IM.GetContentRegionAvail = function() return 700, 400; end
    IM.CalcTextSize  = function() return 60, 14; end

    -- A real, parseable trigger file standing in for a destination that already HAS one
    -- -- the destructive case, reached on BOTH axes (job BLM of this profile, and the
    -- 'Held' profile at this job). It lives in the OS temp dir (never the repo tree) and
    -- is removed at the end; charRoot is nil below, so no safety backup can be written
    -- and the copy must refuse BEFORE touching it. Its bytes are compared afterwards.
    local HELD = ((os.getenv('TEMP') or os.getenv('TMPDIR') or '/tmp'):gsub('\\', '/'))
        .. '/dlac-cp-smoke-held.lua';
    local HELDTEXT = 'return { Midcast = { { when = { name = "Cure III" }, set = "OldSet" } } };\n';
    do
        local fh = io.open(HELD, 'w');
        if fh ~= nil then fh:write(HELDTEXT); fh:close(); end
    end

    -- The one destination that really lands (a trigger file dlac may create), so the
    -- set half runs at all -- sets only follow a rule that actually arrived.
    local TRIG = ((os.getenv('TEMP') or os.getenv('TMPDIR') or '/tmp'):gsub('\\', '/'))
        .. '/dlac-cp-smoke-rdm.lua';
    os.remove(TRIG);

    -- The source job's sets file, holding the set the copied rule names -- the
    -- "Include the set if it isn't there" half reads it and carries the block along.
    local SETS = ((os.getenv('TEMP') or os.getenv('TMPDIR') or '/tmp'):gsub('\\', '/'))
        .. '/dlac-cp-smoke-sets.lua';
    do
        local fh = io.open(SETS, 'w');
        if fh ~= nil then
            fh:write('local sets = {\n    Dynamic = {\n        CureSet = {\n'
                .. '            Head = {\n                gear.Head.X,\n            },\n        },\n    },\n};\nreturn sets;\n');
            fh:close();
        end
    end

    -- Four jobs (WHM is the one being played) and four profiles (Default is active):
    -- between them every row shape appears on both axes.
    local FAKEPROF = {
        JOBS          = { 'WAR', 'WHM', 'BLM', 'RDM' },
        sanitizeName  = function(n) return n; end,
        listProfiles  = function() return { 'Default', 'Fresh', 'Broken', 'Held' }; end,
        activeName    = function() return 'Default'; end,
        storageExists = function() return false; end,
        charRoot      = function() return nil; end,        -- -> no backup is possible
        frameSetsText = function() return 'local sets = {\n    Dynamic = {\n    },\n};\nreturn sets;\n'; end,
        triggersPath  = function(job, name)
            if name == 'Broken' then return nil; end                 -- unresolvable -> refused row
            if name == 'Held' or (name == 'Default' and job == 'BLM') then return HELD; end
            -- ONE destination that really lands, so the set half runs at all: sets
            -- only follow a rule that actually arrived.
            if name == 'Default' and job == 'RDM' then return TRIG; end
            return 'tests/no-such-dir/' .. tostring(name) .. '-' .. tostring(job) .. '.lua';
        end,
        -- The job being played reads its real sets file; every destination's is
        -- aimed at a directory that does not exist, so the set copy REPORTS rather
        -- than writes (and the suite litters nothing).
        setsPath      = function(job, name)
            if name == 'Default' and job == 'WHM' then return SETS; end
            return 'tests/no-such-dir/sets-' .. tostring(name) .. '-' .. tostring(job) .. '.lua';
        end,
    };

    local NAMES = { 'dlac\\ui\\triggersui', 'dlac\\profiles', 'imgui' };
    local saved = {};
    for _, k in ipairs(NAMES) do saved[k] = package.loaded[k]; end
    package.loaded['imgui'] = IM;
    package.loaded['dlac\\profiles'] = FAKEPROF;
    package.loaded['dlac\\ui\\triggersui'] = nil;
    local ok, tg = pcall(require, 'dlac\\ui\\triggersui');
    check('CP1 triggersui re-requires against a stub imgui', ok and type(tg), 'table');
    if ok then
        check('CP2 the copy window is exposed',  type(tg.renderTrigCopyPopup), 'function');
        check('CP3 the capture entry point is exposed', type(tg._cpOpen), 'function');

        -- Unconfigured (no deps -> no job): it must REPORT, never throw, and the
        -- window must still render its own error rather than an empty box.
        check('CP4 capture never throws unconfigured', pcall(tg._cpOpen, 'Midcast', { when = { name = 'Cure IV' }, set = 'CureSet' }), true);
        REC = {};
        check('CP5 the window renders the unconfigured error', pcall(tg.renderTrigCopyPopup), true);
        check('CP6 ...and says why', saw('not logged in'), true);

        -- Configured: deps give it a job, the stub profiles module gives it both axes.
        tg.init({ dataDir = function() return 'tests/no-such-dir/'; end,
                  jobFile = function() return 'tests/no-such-dir/WHM.lua', 'WHM'; end });
        check('CP7 capture with a job, jobs and profiles', pcall(tg._cpOpen, 'Midcast', { when = { name = 'Cure IV' }, set = 'CureSet' }), true);
        REC = {};
        check('CP8 the window renders both lists', pcall(tg.renderTrigCopyPopup), true);
        -- The JOB axis (the ask). The FIRST thing drawn is a job row -- there is no
        -- title, subtitle or rule text above the list any more.
        check('CP9 the window opens straight onto the job list', REC[1], 'WAR##trgcpm_jobs_WAR');
        check('CP10 jobs are listed in the game\'s job order, not alphabetically',
            (idxOf('WAR##') < idxOf('BLM##')) and (idxOf('BLM##') < idxOf('RDM##')), true);
        check('CP11 the job you are on is shown, not offered', saw('the job you are on -- the rule lives here'), true);
        check('CP12 another job is a tickable target', saw('RDM##trgcpm_jobs_RDM'), true);
        -- A job dlac has never used is INSTANTIATED by the copy (2026-08-06), not
        -- handed a one-rule trigger file -- the row has to say so before the tick.
        check('CP13 a job dlac has never used says it is set up first',
            saw('dlac has never used this job -- it is set up with the default rules first'), true);
        check('CP14 one button ticks every job', saw('All jobs##trgcpall_jobs'), true);
        -- The PROFILE axis, still there, its own everything.
        check('CP15 the profiles list is its own section', saw('Other profiles (same job)'), true);
        check('CP16 the active profile is shown, not offered', saw('this profile -- the rule lives here'), true);
        check('CP17 a profile is a tickable target', saw('Fresh##trgcpm_profiles_Fresh'), true);
        check('CP18 an unresolvable destination is refused, never overwritten', saw('never overwritten'), true);
        check('CP19 nothing ticked -> a nudge per list, no Copy button',
            saw('Tick the jobs to copy into.') and saw('Tick the profiles to copy into.'), true);
        -- The window opens STRAIGHT onto the list: no title, no subtitle, no rule
        -- text above it ("Please remove all the text above the job list").
        check('CP19a no header text above the job list',
            saw('Copy this rule to...') or saw('it lands in the same job entry')
            or saw('when = { name = "Cure IV" }'), false);
        check('CP19b the include-the-set tick is in the window itself',
            saw('Include the set if it isn\'t there##trgcpsets'), true);

        -- All jobs ticks the job rows ONLY -- the two lists never cross.
        CLICK = 'All jobs##trgcpall_jobs';
        check('CP20 the All-jobs tick renders', pcall(tg.renderTrigCopyPopup), true);
        CLICK = nil; REC = {};
        check('CP21 renders with ticked jobs', pcall(tg.renderTrigCopyPopup), true);
        check('CP22 the jobs button counts its own ticks', saw('Copy to 3 jobs##trgcpgo_jobs'), true);
        check('CP23 ...and the profiles list stayed untouched', saw('Tick the profiles to copy into.'), true);

        -- The write path, end to end, on the job axis. Every destination must FAIL for
        -- its own reason and be NAMED (the receipt law) instead of thrown or hidden:
        -- WAR/RDM have no directory, BLM has a file that cannot be backed up.
        CLICK = 'Copy to 3 jobs##trgcpgo_jobs'; REC = {};
        check('CP24 the copy click runs the write path', pcall(tg.renderTrigCopyPopup), true);
        CLICK = nil; REC = {};
        check('CP25 renders the receipt', pcall(tg.renderTrigCopyPopup), true);
        check('CP26 a job that could not be written is named', saw('WAR (could not write'), true);
        check('CP27 ...and so is the one that could not be backed up',
            saw('BLM (could not write the safety backup'), true);
        check('CP28 the receipt names the axis it varied', saw('Midcast rules, profile Default'), true);
        check('CP28a the job that landed is named as copied', saw('Copied to RDM.'), true);
        -- The set half ran BECAUSE that one landed, and could not write its own
        -- destination -- which the receipt must say, or the rule reads as fully
        -- copied while pointing at a set that never followed it.
        check('CP28b a set that could not follow is named', saw('Sets NOT brought: CureSet -> RDM'), true);
        -- THE destructive-half guarantee: the refusal happens BEFORE the file is touched.
        local after = nil;
        do
            local fh = io.open(HELD, 'r');
            if fh ~= nil then after = fh:read('*a'); fh:close(); end
        end
        check('CP29 a target with no safety backup is left byte-identical', after, HELDTEXT);

        -- The other axis writes through the same door: tick and fire the profile list.
        CLICK = 'All profiles##trgcpall_profiles'; tg.renderTrigCopyPopup();
        CLICK = nil; REC = {};
        tg.renderTrigCopyPopup();
        check('CP30 the profiles button counts its own ticks', saw('Copy to 2 profiles##trgcpgo_profiles'), true);
        CLICK = 'Copy to 2 profiles##trgcpgo_profiles'; REC = {};
        check('CP31 the profile copy runs too', pcall(tg.renderTrigCopyPopup), true);
        CLICK = nil; REC = {};
        tg.renderTrigCopyPopup();
        check('CP32 its receipt names the other axis', saw('WHM Midcast'), true);
        check('CP33 stacks stay balanced through the whole window',
            depth.popup + depth.col + depth.win + depth.child, 0);
    end
    os.remove(HELD); os.remove(SETS); os.remove(TRIG);

    for _, k in ipairs(NAMES) do package.loaded[k] = saved[k]; end
    package.loaded['imgui'] = nil;
end)();

-- ---------------------------------------------------------------------------
-- Trigger rule builder: the & leg never eats a value in silence.
--
-- Field case (Henrik, 2026-07-25): Item rule -> name = test [+ &] -> name =
-- testar [+ &]. The second REPLACED the first with nothing said, which reads as
-- "I cannot add & conditions any more, only |". The & leg is a MAP -- one value
-- per condition type -- and two names can never both hold, so the replace is
-- right; being silent about it was not. It now reports, and offers the one-click
-- move of BOTH values into the | leg (which is the rule he actually wanted).
--
-- Both halves are covered: the pure seams, AND the real popup driven frame by
-- frame (the craftbar lesson -- a render path no test executes is a render path
-- nobody has proven; an undefined name in it stays a silent nil global).
-- ---------------------------------------------------------------------------
;(function()
    local depth = { popup = 0, col = 0 };
    local CLICK, REC = nil, {};
    local function nop() end
    local IM = setmetatable({}, { __index = function() return nop; end });
    IM.BeginPopup = function(id)
        if tostring(id) == '##dlac_trigadd' then depth.popup = depth.popup + 1; return true; end
        return false;
    end
    IM.EndPopup   = function() depth.popup = depth.popup - 1; end
    IM.PushStyleColor = function() depth.col = depth.col + 1; end
    IM.PopStyleColor  = function(n) depth.col = depth.col - (tonumber(n) or 1); end
    IM.Begin      = function() return true; end
    IM['End']     = nop;
    IM.BeginChild = function() return true; end
    IM.EndChild   = nop;
    IM.BeginCombo = function() return false; end
    IM.BeginMenu  = function() return false; end
    IM.Button      = function(l) REC[#REC + 1] = tostring(l); return tostring(l) == CLICK; end
    IM.SmallButton = function(l) REC[#REC + 1] = tostring(l); return tostring(l) == CLICK; end
    IM.Selectable  = function(l) REC[#REC + 1] = tostring(l); return tostring(l) == CLICK; end
    IM.Text        = function(t) REC[#REC + 1] = tostring(t); end
    IM.TextColored = function(_, t) REC[#REC + 1] = tostring(t); end
    IM.IsItemHovered = function() return false; end
    IM.InputText   = function() return false; end
    IM.InputInt    = function() return false; end
    IM.GetContentRegionAvail = function() return 700, 400; end
    IM.CalcTextSize = function() return 60, 14; end

    local NAMES = { 'dlac\\ui\\triggersui', 'imgui' };
    local saved = {};
    for _, k in ipairs(NAMES) do saved[k] = package.loaded[k]; end
    package.loaded['imgui'] = IM;
    package.loaded['dlac\\ui\\triggersui'] = nil;
    local ok, tg = pcall(require, 'dlac\\ui\\triggersui');
    check('TB1 triggersui re-requires against a stub imgui', ok and type(tg), 'table');
    if ok then
        check('TB2 the condition-push core is exposed', type(tg._pushCond), 'function');
        check('TB3 the OR escape is exposed',           type(tg._orBothToAny), 'function');

        local conds = {};
        check('TB4 the first & condition lands', (function()
            local note = tg._pushCond(conds, 'name', 'test', false);
            return tostring(#conds) .. '/' .. tostring(note);
        end)(), '1/nil');
        local note = tg._pushCond(conds, 'name', 'testar', false);
        check('TB5 a second value of the same type replaces (the map shape)', #conds, 1);
        check('TB6 ...and never in silence', type(note), 'string');
        check('TB7 ...naming the swap it made', note:find('test -> testar', 1, true) ~= nil, true);
        check('TB8 ...keeping the newest value', conds[1].value, 'testar');

        -- Re-adding the SAME value is a no-op, not an alarm.
        local same = { { key = 'name', value = 'test' } };
        check('TB9 re-adding an identical value says nothing', tg._pushCond(same, 'name', 'test', false), nil);

        -- An EDITED rule loads its keys lowercased off the file while the pickers
        -- spell them as the def does; the save lowercases both. A case-sensitive
        -- test let two rows of one type stack, of which the save kept one -- silently.
        local drift = { { key = 'magictype', value = 'White Magic' } };
        tg._pushCond(drift, 'magicType', 'Black Magic', false);
        check('TB10 a case-drifted key is the SAME condition type', #drift, 1);

        local ors = {};
        tg._pushCond(ors, 'buff', 'Sleep', true);
        tg._pushCond(ors, 'buff', 'Lullaby', true);
        check('TB11 the | leg still stacks duplicates', #ors, 2);

        local swapped = { { key = 'name', value = 'testar' } };
        check('TB12 the OR escape reports the move',
            tg._orBothToAny(swapped, { key = 'name', prev = 'test', cur = 'testar' }), true);
        check('TB13 ...both values survive it', #swapped, 2);
        check('TB14 ...on the | leg, in order',
            string.format('%s%s/%s%s', tostring(swapped[1].value), swapped[1].any and '|' or '&',
                                       tostring(swapped[2].value), swapped[2].any and '|' or '&'),
            'test|/testar|');
        check('TB15 a junk swap is refused', tg._orBothToAny({}, nil), false);

        -- ---- the REAL popup, frame by frame ----
        local UP = {};
        for i = 1, 250 do
            local n, v = debug.getupvalue(tg.render, i);
            if n == nil then break; end
            UP[n] = v;
        end
        local trig, popup = UP.trig, UP.renderTrigAddPopup;
        check('TB16 the builder state and its popup are reachable',
            (type(trig) == 'table') and type(popup), 'function');
        if type(trig) == 'table' and type(popup) == 'function' then
            local function frame(click)
                CLICK, REC = click, {};
                local fok, ferr = pcall(popup);
                if not fok then print('   (TB popup error: ' .. tostring(ferr) .. ')'); end
                return fok;
            end
            trig.data = {};                    -- a loaded model, as M.render guarantees
            trig.addFor, trig.addConds, trig._addDef = 'Item', {}, 1;
            trig.addValText[1] = ''; trig._addValSel = nil; trig.addValNum[1] = 0;
            trig.addSet, trig.addPrio[1] = 'Bait', 0;
            trig.addNote, trig.addSwap = nil, nil;
            trig.editIdx, trig._editEquip, trig._bpEdit = nil, nil, nil;

            trig.addValText[1] = 'test';
            check('TB17 the popup renders and the & click lands', frame('+ & condition##trgac'), true);
            check('TB18 ...one pending condition', #trig.addConds, 1);
            trig.addValText[1] = 'testar';
            check('TB19 the second & click renders', frame('+ & condition##trgac'), true);
            check('TB20 ...still one (replaced, not stacked)', #trig.addConds, 1);
            check('TB21 ...carrying a note to show', type(trig.addNote), 'string');

            check('TB22 the note frame renders', frame(nil), true);
            local sawNote, sawSwap = false, false;
            for _, l in ipairs(REC) do
                if l:find('replaced', 1, true) then sawNote = true; end
                if l:find('trgorboth', 1, true) then sawSwap = true; end
            end
            check('TB23 ...the note is on screen', sawNote, true);
            check('TB24 ...beside its escape button', sawSwap, true);

            check('TB25 the escape click renders', frame('Match either instead##trgorboth'), true);
            check('TB26 ...both values move to the | leg', #trig.addConds, 2);
            check('TB27 ...and the note is spent', trig.addNote, nil);
            trig.addKey[1] = '2';
            frame('Add rule###trgaddgo');
            check('Key1 numeric keys reserved', #(trig.data.Item or {}), 0);
            trig.addKey[1] = 'bait';

            frame('Add rule###trgaddgo');
            local r = trig.data.Item and trig.data.Item[1];
            check('Key2 builder saves the key', r and r.key, 'bait');
            trig.addSet, trig.addValText[1] = 'Bait', 'test';
            frame('+ & condition##trgac');
            trig.addKey[1] = 'BAIT';
            frame('Add rule###trgaddgo');
            check('Key3 duplicate refused regardless of case', #trig.data.Item, 1);
            trig.editIdx, trig.addKey[1], r.set = 1, 'lure', { 'Bait', 'Extra' };
            frame('Save rule###trgaddgo');
            check('Key4 rename in place', trig.data.Item[1].key, 'lure');
            check('Key5 editing preserves overlays', trig.data.Item[1].set[2], 'Extra');
            trig.addKey[1] = '';
            check('TB28 Save writes the rule',        type(r), 'table');
            check('TB29 ...as an either-name rule',   (type(r) == 'table') and #(r.whenAny or {}), 2);
            check('TB30 ...with an empty & leg',      (type(r) == 'table') and next(r.when or {}), nil);
            check('TB31 the popup stack stayed balanced', depth.popup, 0);
            check('TB32 the colour stack stayed balanced', depth.col, 0);

            -- TB33-37. The `mode` condition is a PICKER, not a text box
            -- (2026-08-05). The value therefore arrives on _addValSel like every
            -- other dropdown -- the bug this guards is the plumbing one: leave
            -- 'mode' out of addCond's list-valued branch and the combo renders
            -- perfectly, picks fine, and silently adds NOTHING.
            trig.data = { Modes = { DT = {}, Weapon = { values = { 'Melee', 'Caster' } } } };
            trig.addFor, trig.addConds = 'Item', {};
            trig._addDef = 4;                        -- COND_DEFS.Item: name, contains, group, mode
            trig.addValText[1] = 'ignored'; trig._addValSel = nil; trig.addValNum[1] = 0;
            trig.addSet, trig.addPrio[1] = 'Bait', 0;
            trig.addNote, trig.addSwap = nil, nil;
            trig.editIdx, trig._editEquip, trig._bpEdit = nil, nil, nil;

            check('TB33 the mode picker frame renders', frame(nil), true);

            -- Nothing picked, and a leftover in the text box: that text must NOT
            -- become a mode. This is what proves the widget actually moved off
            -- addValText -- this block's stub does not record BeginCombo, so the
            -- behaviour is the evidence, not the draw call.
            check('TB34 the & click with no pick renders', frame('+ & condition##trgac'), true);
            check('TB35 ...and adds nothing', #trig.addConds, 0);

            trig._addValSel = 'Weapon:Melee';        -- what clicking the combo row does
            frame('+ & condition##trgac');
            check('TB36 a picked cycle value lands whole',
                (trig.addConds[1] ~= nil) and trig.addConds[1].value, 'Weapon:Melee');

            -- A boolean condition needs a real false picker, not the flag
            -- widget (which can only author true). Drive the actual combo.
            trig.data = {};
            trig.addFor, trig.addConds, trig._addDef = 'Default', {}, 2;
            trig._addValSel = nil; trig.addSet = 'TH';
            IM.BeginCombo = function(id) return id == '##trgcondval'; end;
            frame('+ & condition##trgac');
            check('TB37 mobTagged without a choice adds nothing', #trig.addConds, 0);
            frame('false##trgcv1');
            frame('+ & condition##trgac');
            check('TB38 mobTagged false is a boolean', trig.addConds[1].value, false);
            check('TB39 mobTagged key survives the picker', trig.addConds[1].key, 'mobTagged');
            frame('Add rule###trgaddgo');
            check('TB40 saving the TH rule preserves false', trig.data.Default[1].when.mobtagged, false);

            trig.addFor, trig.addConds, trig._addDef = 'Default', {}, 2;
            trig._addValSel = nil;
            frame('true##trgcv2'); frame('+ & condition##trgac');
            check('TB41 mobTagged true also works', trig.addConds[1].value, true);
            check('TB42 boolean picker popup balanced', depth.popup, 0);

            -- TB43-47. The Pet cascade's element tests (engine v172), driven
            -- through the real popup on the two handlers they were asked for:
            -- Default (the perpetuation set) and Ability (Blood Pacts, Elemental
            -- Siphon). Each must save as `key = true` AND load in the engine --
            -- a key the GUI can author but TIER does not know drops the whole
            -- rule at load, the trap the dispatch registries warn about.
            local PUP = {};
            for i = 1, 250 do
                local n, v = debug.getupvalue(popup, i);
                if n == nil then break; end
                PUP[n] = v;
            end
            -- The cascades live in one table since engine v175 (Player, Pet,
            -- Avatar-Rage): kind -> { title, params, slot }.
            local CAS, DEFS = PUP.CASCADES, PUP.COND_DEFS;
            do
                local sp = require('dlac\\gear\\serverpack');
                local saved, beginPopup = sp.service('arcaneResonance'), IM.BeginPopup;
                local index;
                for i, d in ipairs(DEFS.Default) do
                    if d.key == 'arcaneResonance' then index = i; end
                end
                IM.BeginPopup = function(id)
                    if id == '##dlac_trigadd' or id == '##trgcondmenu' then depth.popup = depth.popup + 1; return true; end
                    return false;
                end;
                trig.data, trig.addFor, trig.addConds, trig._addDef, trig.addSet = {}, 'Default', {}, 1, 'MaxMP';
                sp.provide('arcaneResonance', nil);
                frame('Arcane Resonance##trgct' .. index);
                check('AR hidden without the service', trig._addDef, 1);
                sp.provide('arcaneResonance', { active = function() return false; end });
                frame('Arcane Resonance##trgct' .. index);
                check('AR appears on AscensionXI', trig._addDef, index);
                IM.BeginPopup = beginPopup;
                frame('+ & condition##trgac');
                frame('Add rule###trgaddgo');
                check('AR saves a boolean', trig.data.Default[1].when.arcaneresonance, true);
                sp.provide('arcaneResonance', saved);
            end
            local PET = (type(CAS) == 'table' and type(CAS.pet) == 'table') and CAS.pet.params or nil;
            check('TB43 the Pet parameters and handler defs are reachable',
                type(PET) == 'table' and type(DEFS) == 'table', true);
            if type(PET) == 'table' and type(DEFS) == 'table' then
                local D = require('dlac\\dispatch');
                local KEYS = { 'petDayWeatherBonus', 'petWeatherMatch', 'petDayMatch' };
                local function idxOf(list, pred)
                    for i, x in ipairs(list or {}) do if pred(x) then return i; end end
                    return nil;
                end
                local missing = {};
                for _, k in ipairs(KEYS) do
                    if idxOf(PET, function(p) return p.key == k; end) == nil then missing[#missing + 1] = k; end
                end
                check('TB44 the Pet cascade offers all three', table.concat(missing, ','), '');
                for hi, h in ipairs({ 'Default', 'Ability' }) do
                    local petDef = idxOf(DEFS[h], function(d) return d.kind == 'pet'; end);
                    local bad, dropped = {}, {};
                    for _, k in ipairs(KEYS) do
                        trig.data = {};
                        trig.addFor, trig.addConds, trig._addDef = h, {}, petDef;
                        trig._addPet = idxOf(PET, function(p) return p.key == k; end);
                        trig._addValSel = nil; trig.addSet = 'Perp';
                        trig.addNote, trig.addSwap = nil, nil;
                        frame('+ & condition##trgac');
                        frame('Add rule###trgaddgo');
                        local r = trig.data[h] and trig.data[h][1];
                        local got = (type(r) == 'table') and (r.when or {})[string.lower(k)] or nil;
                        if got ~= true then bad[#bad + 1] = k .. '=' .. tostring(got); end
                        local norm, warns = D._normalize({ [h] = { r } });
                        if #((norm or {})[h] or {}) ~= 1 or #(warns or {}) ~= 0 then dropped[#dropped + 1] = k; end
                    end
                    check(string.format('TB%d %s: each saves as key = true', 44 + hi, h), table.concat(bad, ','), '');
                    check(string.format('TB%d %s: ...and the engine loads it', 46 + hi, h), table.concat(dropped, ','), '');
                end
                check('TB49 the pet element popup stayed balanced', depth.popup, 0);
            end

            -- TB50-56. The Avatar-Rage cascade (engine v175), PetAction only:
            -- the REAL condition menu opened, the cascade entered, a Rage entry
            -- clicked; then saved, loaded by the engine, and edited back.
            local RAGE = (type(CAS) == 'table' and type(CAS.rage) == 'table') and CAS.rage.params or nil;
            if type(RAGE) == 'table' and type(DEFS) == 'table' then
                local D = require('dlac\\dispatch');
                local function rageDef(h)
                    for i, d in ipairs(DEFS[h] or {}) do if d.kind == 'rage' then return i; end end
                    return nil;
                end
                local elsewhere = {};
                for h, _ in pairs(DEFS) do
                    if h ~= 'PetAction' and rageDef(h) ~= nil then elsewhere[#elsewhere + 1] = h; end
                end
                check('TB50 PetAction offers Avatar-Rage, no other handler does',
                    tostring(rageDef('PetAction') ~= nil) .. '/' .. table.concat(elsewhere, ','), 'true/');

                -- Open the chooser and the cascade; record the menu items.
                local savedBP, savedBM, savedMI = IM.BeginPopup, IM.BeginMenu, IM.MenuItem;
                IM.BeginPopup = function(id)
                    local s = tostring(id);
                    if s == '##dlac_trigadd' or s == '##trgcondmenu' then depth.popup = depth.popup + 1; return true; end
                    return false;
                end
                IM.BeginMenu = function(l) REC[#REC + 1] = 'menu:' .. tostring(l); return tostring(l) == 'Avatar-Rage##trgcrage'; end
                IM.MenuItem  = function(l) REC[#REC + 1] = 'item:' .. tostring(l); return tostring(l) == CLICK; end
                trig.data = {};
                trig.addFor, trig.addConds, trig._addDef = 'PetAction', {}, 1;
                trig._addValSel = nil; trig.addValText[1] = ''; trig.addSet = 'BP_Hybrid';
                trig.addNote, trig.addSwap = nil, nil;
                trig.editIdx, trig._editEquip, trig._bpEdit = nil, nil, nil;
                frame('Rage: Hybrid##trgcrage3');
                local items = {};
                for _, l in ipairs(REC) do
                    local it = l:match('^item:(Rage: [^#]+)##trgcrage');
                    if it then items[#items + 1] = it; end
                end
                check('TB51 the cascade lists the four, in order', table.concat(items, ','),
                    'Rage: Physical,Rage: Magic,Rage: Hybrid,Rage: Breath');
                local cur = DEFS.PetAction[trig._addDef];
                check('TB52 clicking Rage: Hybrid lands the cascade and the entry',
                    tostring(cur and cur.kind) .. '/' .. tostring(trig._addRage), 'rage/3');
                IM.BeginPopup, IM.BeginMenu, IM.MenuItem = savedBP, savedBM, savedMI;
                frame(nil);
                local btn = false;
                for _, l in ipairs(REC) do if l == 'Rage: Hybrid###trgcondbtn' then btn = true; end end
                check('TB53 ...and the condition button names it', btn, true);

                -- Each entry saves as rageType = <its value>, and the engine loads it.
                local bad, dropped = {}, {};
                for ri, p in ipairs(RAGE) do
                    trig.data = {};
                    trig.addFor, trig.addConds, trig._addDef = 'PetAction', {}, rageDef('PetAction');
                    trig._addRage = ri;
                    trig._addValSel = nil; trig.addSet = 'BP';
                    trig.addNote, trig.addSwap = nil, nil;
                    frame('+ & condition##trgac');
                    frame('Add rule###trgaddgo');
                    local r = trig.data.PetAction and trig.data.PetAction[1];
                    local got = (type(r) == 'table') and (r.when or {}).ragetype or nil;
                    if got ~= p.value then bad[#bad + 1] = tostring(p.value) .. '=' .. tostring(got); end
                    local norm, warns = D._normalize({ PetAction = { r } });
                    if #((norm or {}).PetAction or {}) ~= 1 or #(warns or {}) ~= 0 then dropped[#dropped + 1] = tostring(p.value); end
                end
                check('TB54 each Rage entry saves as rageType = its value', table.concat(bad, ','), '');
                check('TB55 ...and the engine loads every one', table.concat(dropped, ','), '');

                -- 'e' on a pending Rage row loads the RIGHT entry back (one key,
                -- four values: the value picks it, the NoPet lesson).
                trig.data = {};
                trig.addFor, trig._addDef, trig._addRage = 'PetAction', 1, 1;
                trig.addConds = { { key = 'ragetype', value = 'Breath' } };
                trig.addNote, trig.addSwap = nil, nil;
                frame('e##trgce1');
                cur = DEFS.PetAction[trig._addDef];
                check('TB56 editing rageType = Breath reloads Rage: Breath',
                    tostring(cur and cur.kind) .. '/' .. tostring(trig._addRage) .. '/' .. tostring(#trig.addConds), 'rage/4/0');
                check('TB57 the Avatar-Rage popups stayed balanced', depth.popup, 0);
            else
                check('TB50 the Avatar-Rage parameters are reachable', type(RAGE), 'table');
            end

            -- TRD1-8. The Pet-Ready cascade (engine v179, AXI-155), PetAction
            -- only, the Avatar-Rage shape -- and listed only where a server
            -- pack answers what a Ready move does (service 'petMoveTypes').
            local READY = (type(CAS) == 'table' and type(CAS.ready) == 'table') and CAS.ready.params or nil;
            if type(READY) == 'table' and type(DEFS) == 'table' then
                local D = require('dlac\\dispatch');
                local sp = require('dlac\\gear\\serverpack');
                local savedSvc = sp.service('petMoveTypes');
                local function readyDef(h)
                    for i, d in ipairs(DEFS[h] or {}) do if d.kind == 'ready' then return i; end end
                    return nil;
                end
                local elsewhere = {};
                for h, _ in pairs(DEFS) do
                    if h ~= 'PetAction' and readyDef(h) ~= nil then elsewhere[#elsewhere + 1] = h; end
                end
                check('TRD1 PetAction offers Pet-Ready, no other handler does',
                    tostring(readyDef('PetAction') ~= nil) .. '/' .. table.concat(elsewhere, ','), 'true/');

                local savedBP, savedBM, savedMI = IM.BeginPopup, IM.BeginMenu, IM.MenuItem;
                IM.BeginPopup = function(id)
                    local s = tostring(id);
                    if s == '##dlac_trigadd' or s == '##trgcondmenu' then depth.popup = depth.popup + 1; return true; end
                    return false;
                end
                IM.BeginMenu = function(l) REC[#REC + 1] = 'menu:' .. tostring(l); return tostring(l) == 'Pet-Ready##trgcready'; end
                IM.MenuItem  = function(l) REC[#REC + 1] = 'item:' .. tostring(l); return tostring(l) == CLICK; end
                local function openMenu(click)
                    trig.data = {};
                    trig.addFor, trig.addConds, trig._addDef = 'PetAction', {}, 1;
                    trig._addValSel = nil; trig.addValText[1] = ''; trig.addSet = 'Ready_MACC';
                    trig.addNote, trig.addSwap = nil, nil;
                    trig.editIdx, trig._editEquip, trig._bpEdit = nil, nil, nil;
                    frame(click);
                    local menus, items = {}, {};
                    for _, l in ipairs(REC) do
                        local m = l:match('^menu:([^#]+)##trgc');
                        if m then menus[m] = true; end
                        local it = l:match('^item:(Ready: [^#]+)##trgcready');
                        if it then items[#items + 1] = it; end
                    end
                    return menus, items;
                end
                -- No pack answers: the menu leaves the cascade out, Avatar-Rage stays.
                sp.provide('petMoveTypes', nil);
                local menus0 = openMenu(nil);
                check('TRD2 with no pack answering, the menu leaves Pet-Ready out',
                    tostring(menus0['Pet-Ready']) .. '/' .. tostring(menus0['Avatar-Rage']), 'nil/true');
                sp.provide('petMoveTypes', { typeOf = function() return nil; end });
                local menus1, items = openMenu('Ready: Effect##trgcready4');
                check('TRD3 with a pack, the cascade lists the six, in order',
                    tostring(menus1['Pet-Ready']) .. '/' .. table.concat(items, ','),
                    'true/Ready: Physical,Ready: Magic,Ready: Breath,Ready: Effect,Ready: Buff,Ready: Heal');
                local cur = DEFS.PetAction[trig._addDef];
                check('TRD4 clicking Ready: Effect lands the cascade and the entry',
                    tostring(cur and cur.kind) .. '/' .. tostring(trig._addReady), 'ready/4');
                IM.BeginPopup, IM.BeginMenu, IM.MenuItem = savedBP, savedBM, savedMI;
                frame(nil);
                local btn = false;
                for _, l in ipairs(REC) do if l == 'Ready: Effect###trgcondbtn' then btn = true; end end
                check('TRD5 ...and the condition button names it', btn, true);

                local bad, dropped = {}, {};
                for ri, p in ipairs(READY) do
                    trig.data = {};
                    trig.addFor, trig.addConds, trig._addDef = 'PetAction', {}, readyDef('PetAction');
                    trig._addReady = ri;
                    trig._addValSel = nil; trig.addSet = 'Ready';
                    trig.addNote, trig.addSwap = nil, nil;
                    frame('+ & condition##trgac');
                    frame('Add rule###trgaddgo');
                    local r = trig.data.PetAction and trig.data.PetAction[1];
                    local got = (type(r) == 'table') and (r.when or {}).readytype or nil;
                    if got ~= p.value then bad[#bad + 1] = tostring(p.value) .. '=' .. tostring(got); end
                    local norm, warns = D._normalize({ PetAction = { r } });
                    if #((norm or {}).PetAction or {}) ~= 1 or #(warns or {}) ~= 0 then dropped[#dropped + 1] = tostring(p.value); end
                end
                check('TRD6 each Ready entry saves as readyType = its value', table.concat(bad, ','), '');
                check('TRD7 ...and the engine loads every one', table.concat(dropped, ','), '');

                trig.data = {};
                trig.addFor, trig._addDef, trig._addReady = 'PetAction', 1, 1;
                trig.addConds = { { key = 'readytype', value = 'Heal' } };
                trig.addNote, trig.addSwap = nil, nil;
                frame('e##trgce1');
                cur = DEFS.PetAction[trig._addDef];
                check('TRD8 editing readyType = Heal reloads Ready: Heal',
                    tostring(cur and cur.kind) .. '/' .. tostring(trig._addReady) .. '/' .. tostring(#trig.addConds), 'ready/6/0');
                check('TRD9 the Pet-Ready popups stayed balanced', depth.popup, 0);
                sp.provide('petMoveTypes', savedSvc);
            else
                check('TRD1 the Pet-Ready parameters are reachable', type(READY), 'table');
            end

            -- TB58-64. Avatar-Ward, PetAction only: ONE plain entry (no
            -- cascade) that saves abilityType = Blood Pact: Ward -- the type
            -- the client gives every ward -- so the engine needs nothing new.
            if type(DEFS) == 'table' then
                local D = require('dlac\\dispatch');
                local function wardDef(h)
                    for i, d in ipairs(DEFS[h] or {}) do
                        if d.label == 'Avatar-Ward' then return i, d; end
                    end
                    return nil;
                end
                local wi, wd = wardDef('PetAction');
                local elsewhere = {};
                for h, _ in pairs(DEFS) do
                    if h ~= 'PetAction' and wardDef(h) ~= nil then elsewhere[#elsewhere + 1] = h; end
                end
                check('TB58 PetAction offers Avatar-Ward, no other handler does',
                    tostring(wi ~= nil) .. '/' .. table.concat(elsewhere, ','), 'true/');
                check('TB59 ...as abilityType = Blood Pact: Ward, a fixed entry',
                    string.format('%s/%s/%s', tostring(wd and wd.key), tostring(wd and wd.kind), tostring(wd and wd.value)),
                    'abilityType/fixed/Blood Pact: Ward');
                if wi ~= nil then
                    -- The REAL chooser: Avatar-Ward is a Selectable, not a menu.
                    local savedBP, savedBM = IM.BeginPopup, IM.BeginMenu;
                    IM.BeginPopup = function(id)
                        local s = tostring(id);
                        if s == '##dlac_trigadd' or s == '##trgcondmenu' then depth.popup = depth.popup + 1; return true; end
                        return false;
                    end
                    IM.BeginMenu = function(l) REC[#REC + 1] = 'menu:' .. tostring(l); return false; end
                    trig.data = {};
                    trig.addFor, trig.addConds, trig._addDef = 'PetAction', {}, 1;
                    trig._addValSel = nil; trig.addValText[1] = ''; trig.addSet = 'BP_Ward';
                    trig.addNote, trig.addSwap = nil, nil;
                    trig.editIdx, trig._editEquip, trig._bpEdit = nil, nil, nil;
                    frame('Avatar-Ward##trgct' .. wi);
                    local asMenu = false;
                    for _, l in ipairs(REC) do if l:find('Avatar-Ward', 1, true) and l:sub(1, 5) == 'menu:' then asMenu = true; end end
                    check('TB60 clicking Avatar-Ward lands it (no cascade)',
                        tostring(trig._addDef == wi) .. '/' .. tostring(asMenu), 'true/false');
                    IM.BeginPopup, IM.BeginMenu = savedBP, savedBM;
                    frame(nil);
                    local btn = false;
                    for _, l in ipairs(REC) do if l == 'Avatar-Ward###trgcondbtn' then btn = true; end end
                    check('TB61 ...and the condition button names it', btn, true);

                    -- Saved as abilityType = Blood Pact: Ward; the engine loads it
                    -- and fires it on a ward, never on a rage or a jug pet's move.
                    trig.data = {};
                    trig.addFor, trig.addConds, trig._addDef = 'PetAction', {}, wi;
                    trig._addValSel = nil; trig.addSet = 'BP_Ward';
                    trig.addNote, trig.addSwap = nil, nil;
                    frame('+ & condition##trgac');
                    frame('Add rule###trgaddgo');
                    local r = trig.data.PetAction and trig.data.PetAction[1];
                    local got = (type(r) == 'table') and (r.when or {}).abilitytype or nil;
                    local norm, warns = D._normalize({ PetAction = { r } });
                    check('TB62 it saves as abilityType = Blood Pact: Ward, and the engine loads it',
                        tostring(got) .. '/' .. tostring(#((norm or {}).PetAction or {})) .. '/' .. tostring(#(warns or {})),
                        'Blood Pact: Ward/1/0');
                    local mm = D._matchers;
                    local function pact(name, typ) return { action = { ActionType = 'Ability', Name = name, Type = typ } }; end
                    check('TB63 it fires on Healing Ruby, not on Searing Light or a MobSkill',
                        string.format('%s/%s/%s',
                            tostring(mm.abilitytype(got, pact('Healing Ruby', 'Blood Pact: Ward'))),
                            tostring(mm.abilitytype(got, pact('Searing Light', 'Blood Pact: Rage'))),
                            tostring(mm.abilitytype(got, { action = { ActionType = 'MobSkill', Name = 'Tail Whip' } }))),
                        'true/false/false');

                    -- 'e' reloads it as Avatar-Ward; a hand-written abilityType of
                    -- another value stays put (it is not the Avatar-Ward entry).
                    trig.data = {};
                    trig.addFor, trig._addDef = 'PetAction', 1;
                    trig.addConds = { { key = 'abilitytype', value = 'blood pact: ward' } };
                    frame('e##trgce1');
                    local back = (trig._addDef == wi) and #trig.addConds == 0;
                    trig._addDef = 1;
                    trig.addConds = { { key = 'abilitytype', value = 'Blood Pact: Rage' } };
                    frame('e##trgce1');
                    check('TB64 editing reloads Avatar-Ward; another value stays a row',
                        tostring(back) .. '/' .. tostring(trig._addDef) .. '/' .. tostring(#trig.addConds), 'true/1/1');
                    check('TB64b the Avatar-Ward popups stayed balanced', depth.popup, 0);
                end
            end

            -- TB65-70. inNationControl (engine v177) on EVERY handler (Henrik:
            -- "add a condition to all categories"): a true/false dropdown,
            -- picked through the real chooser, saved, loaded by the engine,
            -- and edited back -- false included, the value a flag cannot hold.
            if type(DEFS) == 'table' then
                local D = require('dlac\\dispatch');
                local function ncDef(h)
                    for i, d in ipairs(DEFS[h] or {}) do
                        if d.key == 'inNationControl' then return i, d; end
                    end
                    return nil;
                end
                local missing = {};
                for _, h in ipairs({ 'Default', 'Precast', 'Midcast', 'Ability', 'Item',
                                     'Weaponskill', 'Preshot', 'Midshot', 'PetAction' }) do
                    local _, d = ncDef(h);
                    if d == nil or d.kind ~= 'boolean' or table.concat(d.items or {}, ',') ~= 'false,true' then
                        missing[#missing + 1] = h;
                    end
                end
                check('TB65 every handler offers inNationControl = false / true', table.concat(missing, ','), '');

                local savedBP, savedBC = IM.BeginPopup, IM.BeginCombo;
                local bad, dropped = {}, {};
                for _, case in ipairs({ { 'Precast', 'false', false }, { 'Default', 'true', true } }) do
                    local h, label, want = case[1], case[2], case[3];
                    local ni = ncDef(h);
                    -- the chooser: the entry is a plain Selectable
                    IM.BeginPopup = function(id)
                        local s = tostring(id);
                        if s == '##dlac_trigadd' or s == '##trgcondmenu' then depth.popup = depth.popup + 1; return true; end
                        return false;
                    end
                    trig.data = {};
                    trig.addFor, trig.addConds, trig._addDef = h, {}, 1;
                    trig._addValSel = nil; trig.addValText[1] = ''; trig.addSet = 'Signet';
                    trig.addNote, trig.addSwap = nil, nil;
                    trig.editIdx, trig._editEquip, trig._bpEdit = nil, nil, nil;
                    frame('inNationControl##trgct' .. tostring(ni));
                    IM.BeginPopup = savedBP;
                    if trig._addDef ~= ni then bad[#bad + 1] = h .. ' not picked'; end
                    -- the value: the true/false combo, then + & and Add rule
                    IM.BeginCombo = function(id) return id == '##trgcondval'; end;
                    frame(label .. '##trgcv' .. (want and 2 or 1));
                    IM.BeginCombo = savedBC;
                    frame('+ & condition##trgac');
                    frame('Add rule###trgaddgo');
                    local r = trig.data[h] and trig.data[h][1];
                    local got = (type(r) == 'table') and (r.when or {}).innationcontrol;
                    if got ~= want then bad[#bad + 1] = h .. '=' .. tostring(got); end
                    local norm, warns = D._normalize({ [h] = { r } });
                    local nr = ((norm or {})[h] or {})[1];
                    if nr == nil or #(warns or {}) ~= 0 or nr.prio ~= 95 then dropped[#dropped + 1] = h; end
                end
                check('TB66 picked through the chooser, saved as a boolean', table.concat(bad, ','), '');
                check('TB67 ...and the engine loads it at 95', table.concat(dropped, ','), '');

                -- 'e' on a pending row reloads the entry with its value.
                local ni = ncDef('Midshot');
                trig.data = {};
                trig.addFor, trig._addDef = 'Midshot', 1;
                trig.addConds = { { key = 'innationcontrol', value = false } };
                trig.addNote, trig.addSwap = nil, nil;
                frame('e##trgce1');
                check('TB68 editing inNationControl = false reloads it',
                    tostring(trig._addDef == ni) .. '/' .. tostring(trig._addValSel) .. '/' .. tostring(#trig.addConds),
                    'true/false/0');
                check('TB69 the inNationControl popups stayed balanced', depth.popup, 0);
                local _, nd = ncDef('Default');
                check('TB70 its hint names the Signet the latent needs',
                    (nd and nd.hint or ''):find('Signet', 1, true) ~= nil, true);
            end

            -- TB71-76. subJob (engine v178) in the Player cascade of EVERY
            -- handler: a dropdown of the 22 jobs, picked through the real
            -- value combo, saved, loaded by the engine, and edited back.
            local PLY = (type(CAS) == 'table' and type(CAS.player) == 'table') and CAS.player.params or nil;
            if type(PLY) == 'table' and type(DEFS) == 'table' then
                local D = require('dlac\\dispatch');
                local sjIdx, sjP = nil, nil;
                for i, p in ipairs(PLY) do if p.key == 'subJob' then sjIdx, sjP = i, p; end end
                check('TB71 the Player cascade offers SubJob as a list of the 22 jobs',
                    tostring(sjP and sjP.kind) .. '/' .. tostring(sjP and #(sjP.items or {})) .. '/'
                        .. tostring(sjP and sjP.items and sjP.items[1]) .. '/' .. tostring(sjP and sjP.items and sjP.items[22]),
                    'list/22/WAR/RUN');
                local function plyDef(h)
                    for i, d in ipairs(DEFS[h] or {}) do if d.kind == 'player' then return i; end end
                    return nil;
                end
                local missing = {};
                for _, h in ipairs({ 'Default', 'Precast', 'Midcast', 'Ability', 'Item',
                                     'Weaponskill', 'Preshot', 'Midshot', 'PetAction' }) do
                    if plyDef(h) == nil then missing[#missing + 1] = h; end
                end
                check('TB72 every handler carries the Player cascade', table.concat(missing, ','), '');
                if sjIdx ~= nil then
                    local savedBC = IM.BeginCombo;
                    local bad, dropped = {}, {};
                    for _, case in ipairs({ { 'Default', 'NIN', 13 }, { 'Weaponskill', 'SAM', 12 }, { 'Midcast', 'WHM', 3 } }) do
                        local h, job, ji = case[1], case[2], case[3];
                        trig.data = {};
                        trig.addFor, trig.addConds, trig._addDef = h, {}, plyDef(h);
                        trig._addPlayer = sjIdx;
                        trig._addValSel = nil; trig.addValText[1] = ''; trig.addSet = 'Sub';
                        trig.addNote, trig.addSwap = nil, nil;
                        trig.editIdx, trig._editEquip, trig._bpEdit = nil, nil, nil;
                        IM.BeginCombo = function(id) return id == '##trgcondval'; end;
                        frame(job .. '##trgcpv' .. ji);
                        IM.BeginCombo = savedBC;
                        frame('+ & condition##trgac');
                        frame('Add rule###trgaddgo');
                        local r = trig.data[h] and trig.data[h][1];
                        local got = (type(r) == 'table') and (r.when or {}).subjob;
                        if got ~= job then bad[#bad + 1] = h .. '=' .. tostring(got); end
                        local norm, warns = D._normalize({ [h] = { r } });
                        local nr = ((norm or {})[h] or {})[1];
                        if nr == nil or #(warns or {}) ~= 0 or nr.prio ~= 95 then dropped[#dropped + 1] = h; end
                    end
                    check('TB73 picked from the job dropdown, saved as the abbreviation', table.concat(bad, ','), '');
                    check('TB74 ...and the engine loads it at 95', table.concat(dropped, ','), '');

                    -- 'e' on a pending row reloads the cascade entry with its job.
                    trig.data = {};
                    trig.addFor, trig._addDef, trig._addPlayer = 'Ability', 1, 1;
                    trig.addConds = { { key = 'subjob', value = 'DNC' } };
                    trig.addNote, trig.addSwap = nil, nil;
                    frame('e##trgce1');
                    check('TB75 editing subJob = DNC reloads it',
                        tostring(trig._addDef == plyDef('Ability')) .. '/' .. tostring(trig._addPlayer == sjIdx) .. '/'
                            .. tostring(trig._addValSel) .. '/' .. tostring(#trig.addConds),
                        'true/true/DNC/0');
                    check('TB76 the subJob popups stayed balanced', depth.popup, 0);
                end
            end
        end
    end

    for _, k in ipairs(NAMES) do package.loaded[k] = saved[k]; end
    package.loaded['imgui'] = nil;
end)();

-- ---------------------------------------------------------------------------
-- TGM. The Triggers tab's missing-set banner and its Create button.
--
-- The banner lives inside M.render, which has no smoke drive, so the risk here
-- is the seam BETWEEN two files: triggersui calls deps.createEmptySets and
-- gearui puts it in the deps table. A rename on either side is a nil field --
-- which in Lua is not an error, it is a button that does nothing, silently
-- (the whole reason S149-151 exist). Pin both ends and the name they share.
-- ---------------------------------------------------------------------------
(function()
    local tg = require('dlac\\ui\\triggersui');
    check('TGM-S1 the missing-set list is a pure exported seam',
        type(tg._missingSetNames), 'function');

    local f = io.open('ui/triggersui.lua', 'r');
    check('TGM-S2 triggersui is readable', f ~= nil, true);
    if f == nil then return; end
    local src = f:read('*a'); f:close();
    check('TGM-S3 the banner ends in a Create button',
        src:find("SmallButton('Create##trgmkmiss')", 1, true) ~= nil, true);
    check('TGM-S4 ...which calls the deps seam by name',
        src:find('deps.createEmptySets(job, miss)', 1, true) ~= nil, true);
    -- The old paragraph is GONE: it ran off the panel edge unwrapped, and the
    -- consequence now lives in the hover instead (Henrik 2026-08-02).
    check('TGM-S5 the banner no longer explains itself inline',
        src:find('those rules equip NOTHING (red [missing] below). Create them in the Sets tab.', 1, true), nil);

    -- gearui's end of the same wire. _deps is the LIVE table triggersui was
    -- handed at init, so a missing key here IS the dead button.
    if type(gearui) == 'table' and type(gearui._deps) == 'table' then
        check('TGM-S6 gearui hands over createEmptySets',
            type(gearui._deps.createEmptySets), 'function');
        -- No job, no setmanager, nothing to do: it must report the failure,
        -- never throw inside a render frame.
        local ok2, made, failed = pcall(gearui._deps.createEmptySets, nil, { 'A', 'B' });
        check('TGM-S7 ...refusing a job-less call without throwing', ok2, true);
        check('TGM-S8 ...and saying nothing was made', (made == 0) and failed, 2);
    end
end)();

-- ---------------------------------------------------------------------------
-- LSP. The Sets tab's Equip & Lock popup (Strict / Loose), pinned as SOURCE.
--
-- The Sets tab render has no smoke drive -- only its tab LABEL is checked (S9) --
-- so this block is the one thing standing between a typo and a button that opens
-- nothing in the field. An OpenPopup id that does not match its BeginPopup id
-- fails SILENTLY: the click registers, no menu appears, and nothing is logged.
-- A source pin cannot tell you the popup renders; it can tell you the two ids
-- agree and that both variants are still wired to a real command word.
-- ---------------------------------------------------------------------------
(function()
    local f = io.open('ui/gearui.lua', 'r');
    check('LSP0 gearui is readable', f ~= nil, true);
    if f == nil then return; end
    local src = f:read('*a'); f:close();

    local opened = src:match("OpenPopup%('(##dlac_lockmode[%w_]*)'%)");
    local begun  = src:match("BeginPopup%('(##dlac_lockmode[%w_]*)'%)");
    check('LSP1 Equip & Lock opens a popup',        opened ~= nil, true);
    check('LSP2 ...and something begins it',        begun ~= nil, true);
    check('LSP3 ...under the SAME id (a mismatch opens nothing, silently)', opened, begun);
    check('LSP4 the popup is closed',               src:find('imgui.EndPopup();', 1, true) ~= nil, true);

    -- Both variants, and the exact command words the engine whitelists. A
    -- renamed word here would queue a command /dl lock falls through in silence.
    check('LSP5 Strict is offered', src:find("Selectable('Strict##lockstrict')", 1, true) ~= nil, true);
    check('LSP6 Loose is offered',  src:find("Selectable('Loose##lockloose')", 1, true) ~= nil, true);
    check('LSP7 Strict fires the strict word', src:find("lockAs('set', 'strict')", 1, true) ~= nil, true);
    check('LSP8 Loose fires the loose word',   src:find("lockAs('set-loose', 'loose')", 1, true) ~= nil, true);
    local D = require('dlac\\dispatch');
    check('LSP9 ...and both words are real lock-set modes',
        D._lockSetModes['set'] ~= nil and D._lockSetModes['set-loose'] ~= nil, true);

    -- The hover is three lines and stays three lines (Henrik, 2026-07-26: "there
    -- is TOOOOO much text... this is minimalistic and every word matters").
    local tip = src:match("SetTooltip%('(Locks current set[^\n]-)'%s*%.%.");
    check('LSP10 the hover opens with the one-line what-it-does', tip ~= nil, true);

    -- The Copy from picker's ASHITACAST column (2026-07-31). Same reasoning as
    -- above -- the Sets tab render has no smoke drive, so these are the pins
    -- standing between a rename and a column that lists nothing, silently.
    check('LSP11 the picker asks for the Ashitacast names',
          src:find('profsets.acSetNames()', 1, true) ~= nil, true);
    check('LSP12 ...and passes them as mergeLegacySources\' THIRD argument',
          src:find('profsets%.lacSetNames%(%),%s*profsets%.acSetNames%(%)') ~= nil, true);
    check('LSP13 the group is drawn under its own heading',
          src:find("{ kind = 'ac',     title = 'Ashitacast sets' }", 1, true) ~= nil, true);

    -- LSP13a-e: ONE list of legacy kinds, and every kind on it survives the whole
    -- round trip. FIELD BUG (Henrik, 2026-07-31): the popup walks the kinds TWICE
    -- -- once to draw rows, once to gather what was marked -- and those were two
    -- separate literals. 'ac' went into the render only, so an Ashitacast set
    -- ticked on screen gathered as nothing and Create answered "Mark at least one
    -- set on the left first" over a visibly-marked set. Unfalsifiable by eye, so
    -- it is pinned by construction: the kinds are read OUT of LEGACY_GROUPS and
    -- each is required to be resolvable and nameable.
    local groupsSrc = src:match('local LEGACY_GROUPS = {(.-)\n};');
    check('LSP13a LEGACY_GROUPS exists', groupsSrc ~= nil, true);
    local kinds = {};
    if groupsSrc ~= nil then
        for k in groupsSrc:gmatch("kind%s*=%s*'([%w_]+)'") do kinds[#kinds + 1] = k; end
    end
    check('LSP13b ...and lists all three legacy kinds', table.concat(kinds, ','), 'lac,static,ac');
    -- The gather loop must read that same list -- not a literal of its own. This
    -- exact line is what was missing.
    check('LSP13c the mark GATHER iterates LEGACY_GROUPS',
          src:find('for _, grp in ipairs(LEGACY_GROUPS) do', 1, true) ~= nil, true);
    check('LSP13d ...and no second hardcoded kind list survives',
          src:find("ipairs({ 'lac', 'static' })", 1, true), nil);
    -- A kind you can MARK must be a kind that can be RESOLVED and NAMED, or the
    -- mark turns into a silent no-op somewhere downstream instead.
    check('LSP13e every markable kind resolves and has a player-facing word', (function()
        if #kinds == 0 then return 'no kinds parsed'; end
        local bad = {};
        for _, k in ipairs(kinds) do
            local resolvable = (k == 'static')          -- the fallthrough in workingForSource
                or src:find("if kind == '" .. k .. "'", 1, true) ~= nil;
            local nameable = src:find('KIND_WORD = {', 1, true) ~= nil
                and src:match('KIND_WORD = {(.-)}'):find(k .. ' =', 1, true) ~= nil;
            if not (resolvable and nameable) then bad[#bad + 1] = k; end
        end
        return table.concat(bad, ',');
    end)(), '');
    check('LSP14 the resolver seam knows the kind',
          src:find("if kind == 'ac'      then return workingFromAc(name); end", 1, true) ~= nil, true);
    check('LSP15 ...and the kind has a player-facing word',
          src:find("ac = 'Ashitacast'", 1, true) ~= nil, true);
    -- The drop note is the one thing that must never go quiet: without it an
    -- augment-only set arrives looking like a pointless one-piece set.
    check('LSP16 both copy paths report what could not be carried',
          select(2, src:gsub('acDropNote%(', '')), 3);   -- 1 definition + 2 call sites
    check('LSP17 the notes readers are wired',
          src:find('profsets.acNotes()', 1, true) ~= nil
          and src:find('profsets.acSetInfo()', 1, true) ~= nil, true);
    -- Every profilesets accessor the render path names must actually exist on the
    -- module -- a typo here is a nil call inside a render pass.
    local ps = require('dlac\\gear\\profilesets');
    check('LSP18 acSetNames exists', type(ps.acSetNames), 'function');
    check('LSP19 acSetInfo exists',  type(ps.acSetInfo),  'function');
    check('LSP20 acNotes exists',    type(ps.acNotes),    'function');
    check('LSP21 getAcSets exists',  type(ps.getAcSets),  'function');
    check('LSP21a acSource exists',  type(ps.acSource),   'function');

    -- LSP25-29: MISSING GEAR IS NEVER A REFUSAL (Henrik 2026-07-31). Both copy
    -- paths used to bail when nothing resolved -- doCopyFrom left the target
    -- "unchanged", copyAsNewSets skipped the set -- so importing someone else's
    -- job file reported "Created 0 new sets" and read as a broken importer when
    -- the honest answer was "you don't own this gear yet". Source pins, because
    -- the Sets tab render has no smoke drive (see LSP0).
    check('LSP25 the "left unchanged" refusal is GONE',
          src:find('left unchanged', 1, true), nil);
    check('LSP26 ...and so is the skip-instead-of-create',
          src:find('skipped: no owned/known gear', 1, true), nil);
    check('LSP27 the batch commits regardless of slot count',
          src:find('-- CREATE IT EITHER WAY', 1, true) ~= nil, true);
    check('LSP28 an all-unowned copy still lands, flagged as EMPTY',
          src:find('is now EMPTY', 1, true) ~= nil, true);
    -- ...and the drops are actually REPORTED on both paths, not just counted --
    -- each in the shape that path needs. A single copy names what THAT set lost
    -- (reportMissing, per set); the migrate-many pools the batch into ONE line,
    -- because 23 sets would otherwise print 23 lines of chat.
    check('LSP29 the single-copy path names what the set lost',
          select(2, src:gsub('reportMissing%(', '')), 2);   -- 1 definition + 1 call site
    check('LSP29a the batch pools its drops into one line',
          src:find('simport.missingNote(missAll, skipped', 1, true) ~= nil, true);
    check('LSP29b ...deduped across the whole batch',
          src:find('missSeen[k] = true;', 1, true) ~= nil, true);
    -- Every kind routes through the ONE transform, so the accounting cannot
    -- exist for three kinds and quietly not for the fourth.
    check('LSP30 all four source kinds share one import walk',
          select(2, src:gsub('importVia%(', '')), 5);       -- 1 definition + 4 kinds
    local simp = require('dlac\\gear\\setimport');
    check('LSP31 the transform reports what it dropped', type(simp.missingNote), 'function');
    check('LSP32 ...and can name a bare-string candidate', type(simp.elemName), 'function');
    -- The picker must NAME the file it read: the home is a search across three
    -- folder conventions, and silence about which one answered is what cost a
    -- field round (2026-07-31).
    check('LSP21b the picker names the file it read',
          src:find('profsets.acSource()', 1, true) ~= nil, true);
    -- ...and unconfigured (no Ashita, no character) every one answers empty rather
    -- than nil: the popup iterates these directly with ipairs.
    check('LSP22 acSetNames is empty, not nil, unconfigured', #ps.acSetNames(), 0);
    check('LSP23 acNotes is empty, not nil, unconfigured',    #ps.acNotes(), 0);
    check('LSP24 acSetInfo is a table, not nil, unconfigured', type(ps.acSetInfo()), 'table');
end)();

-- ---------------------------------------------------------------------------
-- MSA. A mode section's Add more must be CLICKABLE (field report 2026-10-12:
-- the header took every click and only toggled). The header needs the overlap
-- tree-node flag; ImGui 1.89.7 renamed it AllowItemOverlap -> AllowOverlap,
-- and AscensionXI's 1.92 libs\imgui.lua defines ONLY the new name -- reading
-- the old one alone gave 0 there. The Sets render has no smoke drive (LSP0),
-- so the header's flag EXPRESSION is lifted from the source and evaluated
-- against each lib generation's globals.
-- ---------------------------------------------------------------------------
(function()
    local f = io.open('ui/gearui.lua', 'r');
    check('MSA0 gearui is readable', f ~= nil, true);
    if f == nil then return; end
    local src = f:read('*a'); f:close();
    local expr = src:match('imgui%.CollapsingHeader%(label,%s*([^\n]-)%);');
    check('MSA1 the mode-section header passes a flag', expr ~= nil, true);
    local function flagUnder(env)
        local fn = expr and load('return ' .. expr, 'msa', 't', env) or nil;
        return fn and fn() or nil;
    end
    check('MSA2 a 1.92 lib (AllowOverlap only) -> the overlap bit',
          flagUnder({ ImGuiTreeNodeFlags_AllowOverlap = 4 }), 4);
    check('MSA3 a 1.80 lib (AllowItemOverlap only) -> the overlap bit',
          flagUnder({ ImGuiTreeNodeFlags_AllowItemOverlap = 4 }), 4);
    check('MSA4 neither name -> 0, never an error', flagUnder({}), 0);
    -- The section you just put rows into opens once: a gate added under
    -- Behaviour, or the section's own Add more.
    check('MSA5 the header opens on request',
          src:find('if ui._openModeSec == sec.key then imgui.SetNextItemOpen(true); ui._openModeSec = nil; end', 1, true) ~= nil, true);
    check('MSA6 ...requested by a new gate', src:find('ui._openModeSec = string.lower(c);', 1, true) ~= nil, true);
    check('MSA7 ...and by Add more',         src:find('ui._openModeSec = sec.key;', 1, true) ~= nil, true);
end)();

-- ---------------------------------------------------------------------------
-- TE. Trigger CASES, edit-side (issue #127, slice 3/5). The rule builder gains
-- two buttons (+ & case / + | case) and renders added cases as bordered boxes,
-- each hosting the IDENTICAL picker flow. Two halves, both proven: the pure
-- model seams (loadCases / buildLegs / buildCases -- the flatten-fix and the
-- oldest-form round-trip), AND the real popup driven frame by frame (add a case,
-- add conditions inside it, save, assert widget labels + stack balance -- the
-- craftbar lesson: an unrun render path is an unproven one).
-- ---------------------------------------------------------------------------
;(function()
    local depth = { popup = 0, col = 0, child = 0, win = 0 };
    local CLICK, REC = nil, {};
    local function nop() end
    local IM = setmetatable({}, { __index = function() return nop; end });
    IM.BeginPopup = function(id)
        if tostring(id) == '##dlac_trigadd' then depth.popup = depth.popup + 1; return true; end
        return false;
    end
    IM.EndPopup   = function() depth.popup = depth.popup - 1; end
    IM.PushStyleColor = function() depth.col = depth.col + 1; end
    IM.PopStyleColor  = function(n) depth.col = depth.col - (tonumber(n) or 1); end
    IM.Begin      = function() depth.win = depth.win + 1; return true; end
    IM['End']     = function() depth.win = depth.win - 1; end
    IM.BeginChild = function() depth.child = depth.child + 1; return true; end
    IM.EndChild   = function() depth.child = depth.child - 1; end
    IM.BeginCombo = function(l) REC[#REC + 1] = tostring(l); return false; end
    IM.BeginMenu  = function() return false; end
    IM.Button      = function(l) REC[#REC + 1] = tostring(l); return tostring(l) == CLICK; end
    IM.SmallButton = function(l) REC[#REC + 1] = tostring(l); return tostring(l) == CLICK; end
    IM.Selectable  = function(l) REC[#REC + 1] = tostring(l); return tostring(l) == CLICK; end
    IM.Text        = function(t) REC[#REC + 1] = tostring(t); end
    IM.TextColored = function(_, t) REC[#REC + 1] = tostring(t); end
    IM.IsItemHovered = function() return false; end
    IM.InputText   = function() return false; end
    IM.InputInt    = function() return false; end
    IM.GetContentRegionAvail = function() return 700, 400; end
    IM.CalcTextSize = function() return 60, 14; end

    local NAMES = { 'dlac\\ui\\triggersui', 'imgui' };
    local saved = {};
    for _, k in ipairs(NAMES) do saved[k] = package.loaded[k]; end
    package.loaded['imgui'] = IM;
    package.loaded['dlac\\ui\\triggersui'] = nil;
    local ok, tg = pcall(require, 'dlac\\ui\\triggersui');
    check('TE1 triggersui re-requires against a stub imgui', ok and type(tg), 'table');
    local D = require('dlac\\dispatch');
    if ok then
        check('TE2 the load seam is exposed',  type(tg._loadCases),  'function');
        check('TE3 the leg builder is exposed', type(tg._buildLegs),  'function');
        check('TE4 the case builder is exposed', type(tg._buildCases), 'function');
        check('TE5 the empty-case guard is exposed', type(tg._hasEmptyCase), 'function');

        -- ---- LOAD: the flatten-corruption fix ----
        -- A single-condition | entry stays a body | row; a MULTI-condition entry
        -- (AND-within-OR) loads as a `| case` box instead of flattening.
        local conds, cases = tg._loadCases({
            when = { name = 'Slow' },
            whenAny = { { mode = 'DT' }, { mode = 'Refresh', hpbelow = 50 } } });
        check('TE6 the & body condition loads', #conds, 2);   -- name + single-| DT row
        local sawSingle = false;
        for _, c in ipairs(conds) do if c.any and c.key == 'mode' and c.value == 'DT' then sawSingle = true; end end
        check('TE7 a single-condition | entry stays a body | row', sawSingle, true);
        check('TE8 a multi-condition | entry becomes ONE | case (not two flat rows)',
            #cases == 1 and cases[1].op, '|');
        check('TE9 ...carrying BOTH its conditions as & rows', #cases[1].conds, 2);

        -- ---- BUILD + SERIALIZE: byte-identical round-trip (the flatten fix) ----
        -- A hand-written multi-condition | rule, loaded then rebuilt through the
        -- editor's seams, must re-serialize byte-for-byte (oldest-form-first: the
        -- | case of only & rows folds back to a whenAny multi-entry, no guard).
        local orig = { Item = { { when = { name = 'Slow' },
            whenAny = { { mode = 'DT', hpbelow = 50 } }, set = 'X' } } };
        local text0 = D.serializeTriggers(orig);
        local c2, cs2 = tg._loadCases(orig.Item[1]);
        local when2, wa2 = tg._buildLegs(c2);
        local rebuilt = { Item = { { when = when2, whenAny = wa2,
            cases = tg._buildCases(cs2), set = 'X' } } };
        local text1 = D.serializeTriggers(rebuilt);
        check('TE10 a multi-condition | rule re-saves BYTE-IDENTICALLY (flatten fix)', text1, text0);
        check('TE11 ...still the oldest form -- no cases list, no guard',
            text1:find('cases', 1, true) == nil and text1:find('hasCases', 1, true) == nil, true);

        -- ---- BUILD: (A & B) | (C & D) fires per the semantics ----
        -- Body = case 1 = (Engaged & TP>1000); a | case = (BlackMagic & Fire).
        local when3, wa3 = tg._buildLegs({ { key = 'status', value = 'Engaged' },
                                           { key = 'tpabove', value = 1000 } });
        local rule3 = { when = when3, whenAny = wa3, cases = tg._buildCases({
            { op = '|', conds = { { key = 'magictype', value = 'Black Magic' },
                                  { key = 'element', value = 'Fire' } } } }) };
        check('TE12 (A&B)|(C&D): body leg fires alone',
            D._matches(rule3, { player = { Status = 'Engaged', TP = 1500 } }), true);
        check('TE13 ...the | case fires alone',
            D._matches(rule3, { action = { Type = 'Black Magic', Element = 'Fire' },
                                player = { Status = 'Idle', TP = 0 } }), true);
        check('TE14 ...neither -> no fire',
            D._matches(rule3, { action = { Type = 'Black Magic', Element = 'Ice' },
                                player = { Status = 'Idle', TP = 0 } }), false);

        -- ---- BUILD: (A | B) & (C | D) gates per the semantics ----
        -- BlackMagic & (Fire|Ice) & (Sleep|Lullaby): two & cases, each internal OR.
        local when4, wa4 = tg._buildLegs({ { key = 'magictype', value = 'Black Magic' } });
        local rule4 = { when = when4, whenAny = wa4, cases = tg._buildCases({
            { op = '&', conds = { { key = 'element', value = 'Fire', any = true },
                                  { key = 'element', value = 'Ice', any = true } } },
            { op = '&', conds = { { key = 'buff', value = 'Sleep', any = true },
                                  { key = 'buff', value = 'Lullaby', any = true } } } }) };
        check('TE15 (A|B)&(C|D): all three groups hold -> fire',
            D._matches(rule4, { action = { Type = 'Black Magic', Element = 'Fire' },
                                buffs = { sleep = true } }), true);
        check('TE16 ...one & case misses -> no fire (AND gates)',
            D._matches(rule4, { action = { Type = 'Black Magic', Element = 'Fire' },
                                buffs = {} }), false);

        -- ---- the empty-case guard (never saved silently) ----
        check('TE17 an empty case is flagged', tg._hasEmptyCase({ { op = '&', conds = {} } }), true);
        check('TE18 a filled case is not', tg._hasEmptyCase({ { op = '&', conds = { { key = 'x', value = 1 } } } }), false);
        check('TE19 buildCases drops an empty case as a last defense',
            tg._buildCases({ { op = '|', conds = {} } }), nil);

        -- ---- a combined | entry INSIDE a case splits LOUDLY ----
        -- The engine honors { whenAny = { { a, b } } } inside a case as
        -- AND-within-OR; the editor cannot represent that depth (one-tier cap)
        -- and splits it to standalone singles -- which WIDENS the rule. The & leg's
        -- law applies one tier down: the split is fine, silence would be the bug.
        local c4, cs4 = tg._loadCases({ when = { name = 'X' },
            cases = { { op = '&', whenAny = { { buff = 'Sleep', hpbelow = 25 } } } } });
        check('TE43 the combined entry splits to standalone | rows', (#cs4 == 1) and #cs4[1].conds, 2);
        check('TE44 ...and the case carries a note, never silence',
            (#cs4 == 1) and (cs4[1].note ~= nil) and (c4 ~= nil), true);

        -- ---- case 1's own op (Henrik's field read 2026-07-26) ----
        -- An empty-body rule (pure-OR) seats its first case as case 1, op and
        -- all, so the editor never shows an empty un-savable body box.
        local c5, cs5, op5 = tg._loadCases({ when = {},
            cases = { { op = '|', when = { name = 'a', hpbelow = 10 } },
                      { op = '&', when = { status = 'Engaged' } } } });
        check('TE45 an empty-body rule seats its first case as case 1 (op rides along)',
            (op5 == '|') and (#c5 == 2) and (#cs5 == 1) and cs5[1].op, '&');

        -- buildRuleShape: case 1 flipped to OR saves an EMPTY body, its rows
        -- riding the cases list as the leading | case.
        local w6, a6, cl6 = tg._buildRuleShape(
            { { key = 'name', value = 'x' }, { key = 'element', value = 'Fire', any = true } }, '|',
            { { op = '&', conds = { { key = 'status', value = 'Engaged' } } } });
        check('TE46 case 1 = OR: the saved body empties and case 1 leads the list',
            (next(w6) == nil) and (a6 == nil) and (#cl6 == 2) and cl6[1].op == '|'
            and cl6[1].when.name == 'x' and (#(cl6[1].whenAny or {}) == 1) and cl6[2].op, '&');

        -- A pure-OR rule (old whenAny-only form) must survive the case-1 seat
        -- byte-for-byte: promoted on load, re-folded oldest-form on save.
        local orig2 = { Item = { { when = {}, whenAny = { { mode = 'DT', hpbelow = 50 } }, set = 'X' } } };
        local t0 = D.serializeTriggers(orig2);
        local c7, cs7, op7 = tg._loadCases(orig2.Item[1]);
        local w7, a7, cl7 = tg._buildRuleShape(c7, op7, cs7);
        local rb7 = { Item = { { when = w7, whenAny = a7, cases = cl7, set = 'X' } } };
        check('TE47 a pure-OR rule round-trips BYTE-IDENTICALLY through the case-1 seat',
            D.serializeTriggers(rb7), t0);

        -- The engine law the OR-flip leans on: an empty together-block never
        -- fires the rule (OR-only is never always-on) -- matches() nAnd gate.
        check('TE48 the OR-only law: an empty together-block never fires the rule',
            D._matches({ when = {}, cases = { { op = '|', when = { name = 'zzz' } } } },
                { action = { Type = 'Black Magic', Element = 'Fire' },
                  player = { Status = 'Idle', TP = 0 } }), false);

        -- ---- canonical case legs (field round 2 -- Henrik's /dl why screen) ----
        -- A lone `+ |` condition inside a case must not save an empty-&-leg case
        -- ({ when = {}, whenAny = { {..} } }): identical meaning, noisier label
        -- ('any|'), a 'case (x)' /dl why name instead of 'standalone x', and a
        -- version guard the rule does not need.
        local clF = tg._buildCases({ { op = '|',
            conds = { { key = 'status', value = 'Resting', any = true } } } });
        check('TE54 a lone | condition folds into the case & leg',
            (#clF == 1) and (clF[1].whenAny == nil) and clF[1].when.status, 'Resting');
        -- Henrik's exact field rule: case 1 = OR (status=Engaged via + |), plus
        -- a | case (status=Resting via + |). Must serialize as the OLD pure-OR
        -- form -- no cases list, no guard.
        local wH, aH, clH = tg._buildRuleShape(
            { { key = 'status', value = 'Engaged', any = true } }, '|',
            { { op = '|', conds = { { key = 'status', value = 'Resting', any = true } } } });
        local tH = D.serializeTriggers({ Item = { { when = wH, whenAny = aH, cases = clH, set = 'T' } } });
        local tCanon = D.serializeTriggers({ Item = { { when = {},
            whenAny = { { status = 'Engaged' }, { status = 'Resting' } }, set = 'T' } } });
        check('TE55 the field rule (both conds via + |) folds to the old pure-OR form', tH, tCanon);
        check('TE56 ...and carries no version guard', tH:find('hasCases', 1, true) == nil, true);

        -- copyConds (issue #128): an EDITABLE duplicate. Editing the copy must
        -- never reach back into the original -- rows AND a table value (mode list)
        -- are both cloned.
        local src = { { key = 'name', value = 'test' },
                      { key = 'element', value = 'Fire', any = true },
                      { key = 'mode', value = { 'DT', 'Idle' } } };
        local dup = tg._copyConds(src);
        check('TE57 copyConds duplicates every row, op flags and all',
            (#dup == 3) and dup[1].key == 'name' and dup[1].value == 'test'
            and dup[2].any == true and dup[3].key == 'mode', true);
        dup[1].value = 'CHANGED'; dup[3].value[1] = 'GONE';
        check('TE58 the duplicate is independent -- editing it never touches the original',
            (src[1].value == 'test') and (src[3].value[1] == 'DT'), true);

        -- ---- the REAL popup, frame by frame ----
        local UP = {};
        for i = 1, 250 do
            local n, v = debug.getupvalue(tg.render, i);
            if n == nil then break; end
            UP[n] = v;
        end
        local trig, popup = UP.trig, UP.renderTrigAddPopup;
        check('TE20 the builder state and its popup are reachable',
            (type(trig) == 'table') and type(popup), 'function');
        if type(trig) == 'table' and type(popup) == 'function' then
            local function frame(click)
                CLICK, REC = click, {};
                local fok, ferr = pcall(popup);
                if not fok then print('   (TE popup error: ' .. tostring(ferr) .. ')'); end
                return fok, REC;
            end
            local function fresh()
                trig.data = {};
                trig.addFor, trig.addConds, trig.addCases, trig._addDef = 'Item', {}, {}, 1;
                trig.addBodyOp = '&';
                trig.addValText[1] = ''; trig._addValSel = nil; trig.addValNum[1] = 0;
                trig.addSet, trig.addPrio[1] = 'Bait', 0;
                trig.addNote, trig.addSwap = nil, nil;
                trig.editIdx, trig._editEquip, trig._bpEdit = nil, nil, nil;
            end
            local function sawIn(rec, needle)
                for _, l in ipairs(rec) do if l:find(needle, 1, true) then return true; end end
                return false;
            end

            -- Scenario A: build a | case with an internal OR, end to end.
            fresh();
            trig.addValText[1] = 'test';
            check('TE21 the popup renders; the body & click lands', (frame('+ & condition##trgac')), true);
            check('TE22 ...one body condition', #trig.addConds, 1);
            local _, rec2 = frame(nil);
            check('TE23 both case buttons are on screen', sawIn(rec2, '+ & case##trgaddandcase') and sawIn(rec2, '+ | case##trgaddorcase'), true);
            frame('+ | case##trgaddorcase');
            check('TE24 + | case creates a box', #trig.addCases, 1);
            check('TE25 ...of the right kind', trig.addCases[1].op, '|');
            local _, rec3 = frame(nil);
            check('TE26 the case box header + delete render', sawIn(rec3, '| case') and sawIn(rec3, 'x##trgdelcase1'), true);
            trig.addValText[1] = 'alpha';
            frame('+ & condition##trgaccase1');
            check('TE27 a condition adds INSIDE the case', #trig.addCases[1].conds, 1);
            trig.addValText[1] = 'beta';
            frame('+ | condition##trgoccase1');
            check('TE28 ...and stacks a second on the | leg', #trig.addCases[1].conds, 2);
            frame('Add rule###trgaddgo');
            local r = trig.data.Item and trig.data.Item[1];
            check('TE29 Save writes the rule',        type(r), 'table');
            check('TE30 ...body & leg is the together-block', (type(r) == 'table') and r.when.name, 'test');
            check('TE31 ...with one case', (type(r) == 'table') and r.cases and #r.cases, 1);
            check('TE32 ...a | case carrying an internal OR',
                (type(r) == 'table' and r.cases) and (r.cases[1].op == '|'
                    and r.cases[1].when.name == 'alpha' and #(r.cases[1].whenAny or {}) == 1), true);

            -- Scenario B: an empty case is refused, then saved once filled.
            fresh();
            trig.addValText[1] = 'anchor'; frame('+ & condition##trgac');
            frame('+ & case##trgaddandcase');
            check('TE33 an empty & case exists', #trig.addCases, 1);
            local _, recB = frame('Add rule###trgaddgo');
            check('TE34 Save is refused while a case is empty', trig.data.Item, nil);
            check('TE35 ...with a notice, not silence', sawIn(recB, 'A case has no conditions'), true);
            trig.addValText[1] = 'filled'; frame('+ & condition##trgaccase1');
            frame('Add rule###trgaddgo');
            check('TE36 ...once filled, it saves', (trig.data.Item and #trig.data.Item), 1);

            -- Scenario C: delete removes the box; deleting the last clears all chrome.
            fresh();
            trig.addValText[1] = 'anchor'; frame('+ & condition##trgac');
            frame('+ | case##trgaddorcase');
            check('TE37 a case exists to delete', #trig.addCases, 1);
            frame('x##trgdelcase1');
            check('TE38 delete removes the case', #trig.addCases, 0);
            local _, recC = frame(nil);
            -- The per-box delete affordance exists ONLY inside a case box, so its
            -- absence proves the box chrome is gone (the two add buttons remain,
            -- and their labels contain "| case" -- which is why we test the delete).
            check('TE39 ...and all case chrome is gone (only the two buttons remain)',
                sawIn(recC, 'x##trgdelcase') == false, true);

            -- Scenario D: the shared picker sits at the TOP, outside every
            -- container (Henrik's field read 2026-07-26: rendered between the
            -- body rows and the boxes it read as owned by case 1 forever) --
            -- picker first, then the body rows, then the body's own buttons.
            local function idxOf(rec, needle)
                for i, l in ipairs(rec) do if l:find(needle, 1, true) then return i; end end
                return nil;
            end
            fresh();
            trig.addValText[1] = 'anchor'; frame('+ & condition##trgac');
            local _, recD = frame(nil);
            local iPick = idxOf(recD, '###trgcondbtn');
            local iRow  = idxOf(recD, '= anchor');
            local iBtn  = idxOf(recD, '+ & condition##trgac');
            check('TE49 the picker renders on top, body rows next, the body buttons after',
                (iPick ~= nil and iRow ~= nil and iBtn ~= nil)
                and (iPick < iRow) and (iRow < iBtn), true);

            -- Scenario E: once boxes exist the body renders as CASE 1 -- a box
            -- with the same top-right AND/OR selection every case has -- and
            -- flipping case 1 to OR saves an empty body (the engine's OR-only
            -- law keeps it from being always-on). The stub's combos never open,
            -- so the flip itself is driven by setting the state the combo sets.
            fresh();
            trig.addValText[1] = 'anchor'; frame('+ & condition##trgac');
            frame('+ & case##trgaddandcase');
            trig.addValText[1] = 'other'; frame('+ & condition##trgaccase1');
            local _, recE = frame(nil);
            check('TE50 every box carries the AND/OR selection, case 1 included',
                sawIn(recE, '##trgcaseopbody') and sawIn(recE, '##trgcaseopcase1'), true);
            local flatBtn = false;
            for _, l in ipairs(recE) do if l == '+ & condition##trgac' then flatBtn = true; end end
            check('TE51 the flat body chrome is gone in box mode (case 1 owns its buttons)',
                (not flatBtn) and sawIn(recE, '+ & condition##trgacbody'), true);
            trig.addBodyOp = '|';
            frame('Add rule###trgaddgo');
            local rE = trig.data.Item and trig.data.Item[1];
            check('TE52 case 1 = OR saves an EMPTY body with case 1 riding the | tier',
                (type(rE) == 'table') and (next(rE.when or { x = 1 }) == nil)
                and rE.cases and #rE.cases == 2 and rE.cases[1].op == '|'
                and rE.cases[1].when.name == 'anchor' and rE.cases[2].op, '&');

            -- Scenario F: deleting case 1 promotes the next case into the seat.
            fresh();
            trig.addValText[1] = 'anchor'; frame('+ & condition##trgac');
            frame('+ | case##trgaddorcase');
            trig.addValText[1] = 'alt'; frame('+ & condition##trgaccase1');
            frame('x##trgdelbody');
            check('TE53 deleting case 1 promotes the next case into the seat, op and all',
                (#trig.addCases == 0) and (#trig.addConds == 1)
                and (trig.addConds[1].value == 'alt') and trig.addBodyOp, '|');

            -- Scenario G: copy case (issue #128). In box mode the body is case 1
            -- with its own copy affordance, so "copy the rule body into a new
            -- case" is just copying case 1; copying an added case duplicates it.
            fresh();
            trig.addValText[1] = 'anchor'; frame('+ & condition##trgac');
            frame('+ | case##trgaddorcase');            -- body becomes case 1 (a box)
            trig.addValText[1] = 'alt'; frame('+ & condition##trgaccase1');
            local _, recG = frame(nil);
            check('TE59 every box has a copy affordance, case 1 (the body) included',
                sawIn(recG, 'copy##trgcopybody') and sawIn(recG, 'copy##trgcopycase1'), true);
            frame('copy##trgcopybody');                  -- copy the rule body into a new case
            local dupB = trig.addCases[2];
            check('TE60 copying case 1 appends a new case duplicating the body',
                (#trig.addCases == 2) and (dupB ~= nil) and (dupB.op == '&')
                and (type(dupB.conds) == 'table') and (#dupB.conds == 1)
                and (dupB.conds[1].value == 'anchor'), true);
            trig.addConds[1].value = 'edited';           -- mutate the body...
            check('TE61 the duplicate is independent of the body it was copied from',
                (dupB and dupB.conds and dupB.conds[1] and dupB.conds[1].value) or nil, 'anchor');
            frame('copy##trgcopycase1');                 -- copy an added case
            local dupC = trig.addCases[3];
            check('TE62 copying an added case appends a duplicate of the right kind',
                (#trig.addCases == 3) and (dupC ~= nil) and (dupC.op == '|')
                and (type(dupC.conds) == 'table') and (dupC.conds[1] ~= nil)
                and (dupC.conds[1].value == 'alt'), true);

            -- Scenario H: the repeat-replaces note and "Match either instead"
            -- escape behave INSIDE a case exactly as in the body (issue #128).
            fresh();
            trig.addValText[1] = 'anchor'; frame('+ & condition##trgac');
            frame('+ & case##trgaddandcase');            -- body -> case 1; a fresh & case
            trig.addValText[1] = 'foo'; frame('+ & condition##trgaccase1');
            trig.addValText[1] = 'bar'; frame('+ & condition##trgaccase1');   -- same type: replaces
            check('TE63 a repeated & type inside a case replaces, and says so (not silent)',
                (#trig.addCases[1].conds == 1) and (trig.addCases[1].conds[1].value == 'bar')
                and (trig.addCases[1].note ~= nil) and (trig.addCases[1].swap ~= nil), true);
            local _, recH = frame(nil);
            check('TE64 the "Match either instead" escape renders on the case box',
                sawIn(recH, 'Match either instead##trgorbothcase1'), true);
            frame('Match either instead##trgorbothcase1');
            local hc = trig.addCases[1];
            check('TE65 the escape moves BOTH values to the case | leg, note cleared',
                (hc ~= nil) and (#hc.conds == 2) and hc.conds[1].any
                and hc.conds[2].any and (hc.note == nil), true);

            -- Scenario I: a case-bearing rule captured as a Blueprint carries its
            -- cases verbatim (issue #128 edge case: blueprint capture from the
            -- editor's case-bearing state). Build the rule, then round-trip its
            -- saved shape through loadCases -> buildRuleShape and byte-compare the
            -- serialized form -- the path a Blueprint stamp/share takes.
            fresh();
            trig.addValText[1] = 'body'; frame('+ & condition##trgac');
            frame('+ & case##trgaddandcase');
            trig.addValText[1] = 'inside'; frame('+ | condition##trgoccase1');
            trig.addValText[1] = 'more';   frame('+ | condition##trgoccase1');
            frame('Add rule###trgaddgo');
            local rI = trig.data.Item and trig.data.Item[1];
            check('TE66a the case-bearing rule saved (a Blueprint would capture this shape)',
                (type(rI) == 'table') and (type(rI.cases) == 'table') and (#rI.cases == 1), true);
            if type(rI) == 'table' then
                local before = D.serializeTriggers({ Item = { rI } });
                local cI, csI, opI = tg._loadCases(rI);
                local wI, aI, clI = tg._buildRuleShape(cI, opI, csI);
                local rebuilt = { when = wI, whenAny = aI, cases = clI, set = rI.set };
                check('TE66 a case-bearing rule round-trips byte-identically (the Blueprint path)',
                    D.serializeTriggers({ Item = { rebuilt } }), before);
            end

            check('TE40 the popup stack stayed balanced', depth.popup, 0);
            check('TE41 the colour stack stayed balanced', depth.col, 0);
            check('TE42 the child stack stayed balanced', depth.child, 0);
        end
    end

    for _, k in ipairs(NAMES) do package.loaded[k] = saved[k]; end
    package.loaded['imgui'] = nil;
end)();

-- ---------------------------------------------------------------------------
-- AU. ammoui RENDER for real (the Range-aware type tabs, v128). Until now this
--     file's render half had NEVER been executed by any test -- S135-S137 only
--     touch the headless status contract above the imgui guard -- which is the
--     craftbar/bit-three trap exactly: an unknown Lua name is a silent nil
--     GLOBAL and a load-only test cannot see it. The tab strip pushes a style
--     colour INSIDE a loop, the S50 crash class (unbalanced push = native UB in
--     ImGui, no Lua error, whole client down), so drive the real render once per
--     weapon branch and assert every stack lands back on zero.
-- ---------------------------------------------------------------------------
;(function()
    local depth = { col = 0, id = 0, width = 0 };
    local function nop() end
    local IM = {};
    for _, n in ipairs({ 'Separator', 'Text', 'SameLine', 'Dummy',
        'SetTooltip', 'Spacing', 'Image', 'InvisibleButton' }) do IM[n] = nop; end
    -- RECORDED, not a no-op (v134): the level column and the live row say what
    -- they say in COLOUR, so a harness that throws the colour away cannot see
    -- either of them.
    local painted = {};   -- { { c = <colour>, t = <text> }, ... }
    IM.TextColored = function(c, t) painted[#painted + 1] = { c = c, t = tostring(t) }; end
    -- Which colour did this exact string come out in? ammoui's palette, by hue.
    local function hueOf(txt)
        for _, e in ipairs(painted) do
            if e.t == txt and type(e.c) == 'table' then
                local r, g = e.c[1] or 0, e.c[2] or 0;
                if r > 0.9 and g < 0.6 then return 'red'; end
                if g > 0.85 and r < 0.6 then return 'green'; end
                if r > 0.5 and r < 0.6 and g > 0.5 and g < 0.6 then return 'dim'; end
                return 'other';
            end
        end
        return nil;
    end
    IM.PushStyleColor  = function() depth.col = depth.col + 1; end
    IM.PopStyleColor   = function(n) depth.col = depth.col - (tonumber(n) or 1); end
    IM.PushID          = function() depth.id = depth.id + 1; end
    IM.PopID           = function() depth.id = depth.id - 1; end
    IM.PushItemWidth   = function() depth.width = depth.width + 1; end
    IM.PopItemWidth    = function() depth.width = depth.width - 1; end
    local btns = {};   -- every Button label this render drew
    IM.Button          = function(l) btns[#btns + 1] = tostring(l); return false; end
    IM.SmallButton     = function(l) btns[#btns + 1] = tostring(l); return false; end
    IM.Checkbox        = function(_, v) return false, v; end
    IM.InputInt        = function(_, v) return false, v; end
    IM.IsItemHovered   = function() return true; end   -- ALWAYS hovered: forces every
                                                       -- tooltip string to be built
    local function drewTab(c)
        for _, l in ipairs(btns) do
            if l:find('##ammocat_' .. c, 1, true) ~= nil then return true; end
        end
        return false;
    end

    local NAMES = { 'dlac\\ui\\ammoui', 'dlac\\gear\\gearoracle', 'imgui' };
    local saved = {};
    for _, k in ipairs(NAMES) do saved[k] = package.loaded[k]; end

    -- The worn ranged weapon is the ONE input the tab strip's green depends on.
    local worn = nil;      -- nil = empty Range slot
    local wornAmmo = nil;  -- nil = empty Ammo slot (slot 3, the green row's input)
    package.loaded['dlac\\gear\\gearoracle'] = {
        wornItem = function(slot)
            if slot == 2 then return worn; end
            if slot == 3 then return wornAmmo; end
            return nil;
        end,
    };
    package.loaded['imgui'] = IM;
    package.loaded['dlac\\ui\\ammoui'] = nil;
    local ok, aui = pcall(require, 'dlac\\ui\\ammoui');
    check('AU1 ammoui re-requires against a stub imgui', ok and type(aui.render), 'function');

    local amw = require('dlac\\feature\\ammowatch');
    if ok then
        -- A list spanning three types, so every tab is populated and the filter
        -- has something to include AND something to exclude in each branch.
        amw.jobsData = { COR = { enabled = true, at = 0, ammo = {
            { name = 'Gold Arrow',  id = 10, type = 'Archery',      pair = '25:0', ranged = true, ws = false, special = false },
            { name = 'Rusty Bolt',  id = 11, type = 'Marksmanship', pair = '26:0', ranged = true, ws = false, special = false },
            { name = 'Gold Bullet', id = 12, type = 'Marksmanship', pair = '26:1', ranged = true, ws = false,
              special = false },
            { name = 'Yoru Shuriken', id = 13, type = 'Throwing',   pair = '27:3', ranged = false, ws = false,
              special = { unlimited = true, quickdraw = false, freews = false } },
        } } };
        amw.selectJob('COR');
        local deps = { playerJob = function() return 'COR'; end,
                       ownedCounts = function() return { [10] = 99, [11] = 99, [12] = 99, [13] = 1 }; end,
                       renderIcon = nop, itemTooltip = nop,
                       lookupByName = function() return nil; end };

        local CASES = {
            { what = 'nothing equipped',      rec = nil,                                          want = nil },
            { what = 'a gun',                 rec = { Name = 'Hexagun',   Pair = '26:1' },        want = 'Bullets' },
            { what = 'a crossbow',            rec = { Name = 'Crossbow',  Pair = '26:0' },        want = 'Bolts' },
            { what = 'a bow',                 rec = { Name = 'Longbow',   Pair = '25:4' },        want = 'Arrows' },
            { what = 'a culverin',            rec = { Name = 'Culverin',  Pair = '26:2' },        want = 'Other' },
            { what = 'a harp (fires nothing)',rec = { Name = 'Maple Harp',Pair = '41:0' },        want = nil },
            { what = 'a pre-Pair manifest',   rec = { Name = 'Hexagun' },                          want = nil },
        };
        for _, c in ipairs(CASES) do
            worn = (c.rec ~= nil) and { id = 1, rec = c.rec } or nil;
            aui._resetCatSel();   -- re-derive the default selection per case
            btns = {};
            check('AU2 render survives ' .. c.what, pcall(aui.render, deps, 700), true);
            check('AU3 colour stack balanced with ' .. c.what, depth.col, 0);
            check('AU4 id stack balanced with ' .. c.what,     depth.id, 0);
            check('AU5 width stack balanced with ' .. c.what,  depth.width, 0);
            check('AU6 live tab for ' .. c.what, amw.categoryForPair(c.rec and c.rec.Pair), c.want);
            -- Proof the STRIP actually drew -- a pcall that merely returns true
            -- would also pass if render bailed before reaching the tabs at all.
            check('AU9 the three populated tabs drew with ' .. c.what,
                drewTab('Bullets') and drewTab('Bolts') and drewTab('Arrows'), true);
            -- A live type is always offered, even 'Other', or a culverin user would
            -- see no green tab anywhere.
            if c.want ~= nil then
                check('AU10 the live tab is on screen with ' .. c.what, drewTab(c.want), true);
            end
        end

        -- First open lands on what you are holding; after that the choice is YOURS
        -- even when the weapon changes (the green tab reports the change instead).
        worn = { id = 1, rec = { Name = 'Longbow', Pair = '25:4' } };
        aui._resetCatSel();
        pcall(aui.render, deps, 700);
        check('AU7 first open selects the type the worn weapon fires', aui._catSel(), 'Arrows');
        worn = { id = 1, rec = { Name = 'Hexagun', Pair = '26:1' } };
        pcall(aui.render, deps, 700);
        check('AU8 swapping weapons does NOT yank the selection', aui._catSel(), 'Arrows');

        -- AU11+. The level column and the live row (v134). Henrik's own list --
        -- Acid 15 / Blind 10 / Crossbow 1 -- read at an OVERRIDDEN level of 10,
        -- which is exactly how he found the bug. The panel must agree with the
        -- engine about which rungs are reachable, or it lies about the pick.
        amw.jobsData = { DRK = { enabled = true, at = 0, ammo = {
            { name = 'Acid Bolt',     id = 18148, type = 'Marksmanship', pair = '26:0', level = 15, ranged = true, ws = true, special = false },
            { name = 'Blind Bolt',    id = 18150, type = 'Marksmanship', pair = '26:0', level = 10, ranged = true, ws = true, special = false },
            { name = 'Crossbow Bolt', id = 17336, type = 'Marksmanship', pair = '26:0', level =  1, ranged = true, ws = true, special = false },
        } } };
        amw.selectJob('DRK');
        local ddeps = { playerJob = function() return 'DRK'; end,
                        ownedCounts = function() return { [18148] = 99, [18150] = 99, [17336] = 99 }; end,
                        renderIcon = nop, itemTooltip = nop,
                        lookupByName = function() return nil; end };
        worn     = { id = 1, rec = { Name = 'Light Crossbow +1', Pair = '26:0' } };
        wornAmmo = { id = 18150, rec = { Name = 'Blind Bolt' } };
        local savedOvr = rawget(_G, 'staticMainLevel');
        rawset(_G, 'staticMainLevel', 10);
        aui._resetCatSel();
        painted = {};
        check('AU11 render survives the level column', pcall(aui.render, ddeps, 700), true);
        check('AU12 colour stack still balanced', depth.col, 0);
        check('AU13 a rung above your level is RED', hueOf('Lv 15'), 'red');
        check('AU13b one you can wear is not', hueOf('Lv 10'), 'dim');
        check('AU13c and neither is the bottom rung', hueOf('Lv 1'), 'dim');
        check('AU14 the ammo actually in your slot is GREEN', hueOf('Blind Bolt'), 'green');
        check('AU14b a row you are not wearing is not', hueOf('Acid Bolt'), 'other');
        -- The override is the whole point: drop it and Acid Bolt is reachable again.
        rawset(_G, 'staticMainLevel', 0);
        painted = {};
        pcall(aui.render, ddeps, 700);
        check('AU15 with no override the same rung reads normal', hueOf('Lv 15'), 'dim');
        -- An entry whose level nobody can answer for must not read as blocked.
        amw.jobsData.DRK.ammo[1].level = nil;
        rawset(_G, 'staticMainLevel', 10);
        painted = {};
        pcall(aui.render, ddeps, 700);
        check('AU16 an unknown level shows as unknown, never as too high', hueOf('Lv ?'), 'dim');
        rawset(_G, 'staticMainLevel', savedOvr);

        amw.jobsData = {};
        amw.selectJob('COR');
    end

    for _, k in ipairs(NAMES) do package.loaded[k] = saved[k]; end
    package.loaded['imgui'] = nil;
end)();

-- ---------------------------------------------------------------------------
-- 7f. FISHING RENDER for real (2026-07-27). The target picker moved out of the
--     fish panel into a floating window (fishui.renderSearch -> renderTargetBody)
--     and the hobby bar's Fishing tab became one of its openers -- the target
--     NAME is the button now. Neither body had ever been EXECUTED by a test: 7c
--     stubs fishbar.renderContent with a no-op and section 7 only reaches
--     fishui's pure status half, so ~180 moved lines had no coverage at all.
--     That is precisely the craftbar lesson of 7d. Stub imgui + fishwatch, drive
--     the REAL window and the REAL bar content, and assert the stacks balance
--     and that clicking the target name reaches the opener.
-- ---------------------------------------------------------------------------
;(function()
    local depth = { win = 0, col = 0, item = 0, id = 0, pop = 0 };
    local function nop() end
    local IM = {};
    for _, n in ipairs({ 'TextColored', 'Text', 'TextWrapped', 'SameLine', 'Spacing',
        'Separator', 'Dummy', 'Image', 'SetTooltip', 'InvisibleButton', 'TextDisabled',
        'OpenPopup' }) do IM[n] = nop; end
    -- The bar's rod/bait override popups: opened so their bodies run too (they
    -- read fishcalc's rod ranking, which is where a rename would go unnoticed).
    IM.BeginPopup = function() depth.pop = depth.pop + 1; return true; end
    IM.EndPopup   = function() depth.pop = depth.pop - 1; end
    IM.Begin             = function() depth.win = depth.win + 1; return true; end
    IM['End']            = function() depth.win = depth.win - 1; end
    IM.SetNextWindowSize = nop;
    IM.PushStyleColor    = function() depth.col = depth.col + 1; end
    IM.PopStyleColor     = function(n) depth.col = depth.col - (tonumber(n) or 1); end
    IM.PushItemWidth     = function() depth.item = depth.item + 1; end
    IM.PopItemWidth      = function() depth.item = depth.item - 1; end
    IM.PushID            = function() depth.id = depth.id + 1; end
    IM.PopID             = function() depth.id = depth.id - 1; end
    IM.CalcTextSize      = function(s) return #tostring(s) * 8; end
    IM.GetContentRegionAvail = function() return 720, 400; end
    IM.CollapsingHeader  = function() return true; end
    -- Drawn text and tooltips are recorded too (2026-08-06): the gear matrix is
    -- pure TextColored, so a row that stops being drawn -- or a tooltip that
    -- promises a stat the piece has no line for -- is otherwise invisible here.
    local texts, tips = {}, {};
    IM.TextColored = function(_, s) texts[#texts + 1] = tostring(s); end
    IM.SetTooltip  = function(s) tips[#tips + 1] = tostring(s); end
    -- Every Selectable label this frame is recorded, so FS9b can prove the spot
    -- rows offer a FULL-ROW hit target rather than a bait-sized one.
    local sels = {};
    IM.Selectable = function(l) sels[#sels + 1] = tostring(l); return true; end   -- pick a match / a spot each frame
    IM.IsItemHovered     = function() return true; end     -- exercise every tooltip
    IM.Button            = function() return false; end
    local smalls, clickLabel = {}, nil;
    IM.SmallButton = function(l)
        smalls[#smalls + 1] = tostring(l);
        return clickLabel ~= nil and tostring(l) == clickLabel;
    end
    -- Record what the search box was handed, THEN drive it, so the seeded query
    -- from openTarget('carp') is observable.
    local seenQuery = nil;
    IM.InputText = function(label, buf)
        if label == '##fishsearch' and type(buf) == 'table' then
            seenQuery = buf[1];
            buf[1] = 'carp';
        end
    end

    local NAMES = { 'imgui', 'dlac\\ui\\fishui', 'dlac\\ui\\fishbar', 'dlac\\ui\\craftbar',
                    'dlac\\ui\\itemicons', 'dlac\\gear\\ownedcache',
                    'dlac\\feature\\fishwatch' };
    local saved = {};
    for _, k in ipairs(NAMES) do saved[k] = package.loaded[k]; end

    local fwTarget, fwEnabled = nil, false;
    package.loaded['imgui'] = IM;
    package.loaded['dlac\\ui\\craftbar'] = {};          -- no onOffSwitch -> Button fallback
    package.loaded['dlac\\ui\\itemicons'] = { renderIcon = nop };
    package.loaded['dlac\\gear\\ownedcache'] = { counts = function() return {}; end };
    package.loaded['dlac\\feature\\fishwatch'] = {
        isEnabled = function() return fwEnabled; end,
        setEnabled = function(v) fwEnabled = v; end,
        getTarget = function() return fwTarget, fwTarget and 'Moat Carp' or nil; end,
        setTarget = function(id) fwTarget = id; end,
        getRod  = function() return 17386, "Lu Shang's Fishing Rod"; end,
        getBait = function() return 17403, 'Little Worm'; end,
        rodPinned = function() return false; end, baitPinned = function() return false; end,
        playerFishSkill = function() return 40; end, playerFishRank = function() return 3; end,
        venturePoints = function() return 120; end, guildPoints = function() return 500; end,
        requestPoints = nop, requestGuildPoints = nop, openCapture = nop,
        setRod = nop, setBait = nop,
        venturesFor = function() return nil, false, nil; end,
        _clientName = function() return nil; end,
    };
    package.loaded['dlac\\ui\\fishui'] = nil;
    local ok, fui = pcall(require, 'dlac\\ui\\fishui');
    check('FS1 fishui re-requires against a stub imgui', ok and type(fui.renderSearch), 'function');
    if ok and type(fui._target) == 'table' then
        -- renderIcon records the ids it is asked for: the Sinister Stash rows
        -- are keyed by LIVE ids that dlac's catalog does not carry, so "did
        -- this row ask for an icon at all" is the only way to see them.
        local iconIds = {};
        local deps = { ownedCounts = function() return { [17386] = 1, [17403] = 12 }; end,
                       renderIcon = function(id) iconIds[#iconIds + 1] = id or 'none'; end,
                       itemTooltip = nop,
                       lookupByName = function() return nil; end };

        check('FS2 a closed target window draws nothing', (function()
            depth.win = 0; pcall(fui.renderSearch, deps); return depth.win;
        end)(), 0);

        fui.openTarget('carp');
        check('FS3 openTarget opens the window', fui._target.open[1], true);
        local sok, serr = pcall(fui.renderSearch, deps);
        check('FS4 renderSearch runs the real target body', sok, true);
        if not sok then print('   fishui.renderSearch error: ' .. tostring(serr)); end
        check('FS5 target window Begin/End balanced', depth.win, 0);
        check('FS6 openTarget seeded the search box', seenQuery, 'carp');
        check('FS7 target window id stack balanced', depth.id, 0);
        check('FS8 target window item-width stack balanced', depth.item, 0);

        -- Second pass with a target set: the "current target" line, the rod
        -- verdicts and the ISOLATION rows are a different branch entirely.
        fwTarget = 4434;   -- Moat Carp
        local sok2 = pcall(fui.renderSearch, deps);
        check('FS9 renderSearch runs with an active target', sok2, true);
        -- 2026-07-27, Henrik: "I cannot target the end result without clicking on
        -- the bait, I would like to be able to click on the whole row." The row's
        -- hit target is now a full-width Selectable with a bare id, drawn BEFORE
        -- the columns; a bait-labelled one would mean the hit box shrank back to
        -- ~6 characters on a row you read left to right.
        local sawRow, sawBaitHit = false, false;
        for _, l in ipairs(sels) do
            if l == '##isorow' then sawRow = true; end
            if l:find('##bait', 1, true) then sawBaitHit = true; end
        end
        check('FS9b spot rows are clickable across the WHOLE row', sawRow, true);
        check('FS9c the bait cell is no longer the only hit target', sawBaitHit, false);
        check('FS10 stacks still balanced with a target', depth.win + depth.id + depth.item, 0);

        -- The PANEL keeps "what I own" and must no longer draw the picker.
        depth.win = 0;
        texts, tips = {}, {};
        local pok, perr = pcall(fui.render, deps, 800);
        check('FS11 the panel still renders without the target section', pok, true);
        if not pok then print('   fishui.render error: ' .. tostring(perr)); end
        check('FS12 the panel opens no window of its own', depth.win, 0);
        -- Brigands Eyepatch: Henrik reversed the undisplayed ruling 2026-08-06
        -- ("I was wrong about the eyepatch"), so it draws -- in its OWN
        -- Crooked Jones section, NOT the Mariners column (doubloons are a
        -- third currency; the round-2 "hat analog" reading was id adjacency,
        -- not an acquisition path). It draws owned or not.
        local function patchTipHas(list, needle)
            for _, t in ipairs(list) do
                if t:find(needle, 1, true) then return true; end
            end
            return false;
        end
        local sawPatch, sawJones, patchTip = false, false, nil;
        for _, t in ipairs(texts) do
            if t == 'Brigands Eyepatch' then sawPatch = true; end
            if t == 'CROOKED JONES (doubloons)' then sawJones = true; end
        end
        for _, t in ipairs(tips) do
            if t:find('Fatigue Limit +20%', 1, true) then patchTip = t; end
        end
        check('FS12b the panel draws the Eyepatch', sawPatch, true);
        check('FS12b2 ...under its own doubloon header', sawJones, true);
        check('FS12b3 ...priced in the currency it actually costs',
              patchTipHas(texts, '12,000'), true);
        -- The whole Stash, not just the fishing piece (Henrik, 2026-08-06):
        -- seven rows, three of which have no id to draw an icon for.
        local shopSeen = 0;
        for _, want in ipairs({ '5,000', '8,000', '10,000', '12,000',
                                '15,000', '20,000' }) do
            if patchTipHas(texts, want) then shopSeen = shopSeen + 1; end
        end
        check('FS12b4 every Sinister Stash price is on the panel', shopSeen, 6);
        check('FS12b5 ...including the items dlac\'s catalog does not carry',
              patchTipHas(texts, 'Rusty Fishing Hook')
              and patchTipHas(texts, 'Red Crab Mount')
              and patchTipHas(texts, "Buccaneer's Chart"), true);
        -- Chart 9426 / Hook 9420 are LIVE ids (Henrik, 2026-08-06): absent from
        -- the catalog, so the ONLY visible sign they are wired is that the row
        -- asks the icon service for them. The mount asks for nil -- it has no
        -- id to ask with, and its art comes from assets\redcrab.png instead.
        local askedChart, askedHook, reservedBlank = false, false, false;
        for _, id in ipairs(iconIds) do
            if id == 9426 then askedChart = true; end
            if id == 9420 then askedHook = true; end
            if id == 'none' then reservedBlank = true; end
        end
        check('FS12b5a the Chart draws from its live id', askedChart, true);
        check('FS12b5b the Hook draws from its live id',  askedHook, true);
        check('FS12b5c the mount still reserves the icon column', reservedBlank, true);
        -- and the tooltip stops calling it venture gear
        check('FS12b6 the Eyepatch note names the right economy',
              patchTip and patchTip:find('Crooked Jones gear', 1, true) ~= nil, true);
        check('FS12b7 ...and no longer says venture',
              patchTip and patchTip:find('venture', 1, true), nil);
        check('FS12c ...with the Expert Angler note', patchTip ~= nil, true);
        -- The one carrier with NO Fish mod: the note must not promise skill.
        check('FS12d ...that does not claim a Fishing skill line',
              patchTip and patchTip:find('no Fishing skill of its own', 1, true) ~= nil, true);
        -- Halieutica + the legendary +1s stay invisible -- Henrik reversed ONE
        -- item, not the ruling.
        local sawHalieutica = false;
        for _, t in ipairs(texts) do if t:find('Halieutica', 1, true) then sawHalieutica = true; end end
        check('FS12e the rest of the undisplayed ruling still holds', sawHalieutica, false);
        -- ...and it still counts as a currency-tier piece: base four dressed
        -- plus the Eyepatch alone = coverage 3. Level 3's LABEL says
        -- "guild/venture"; what it means is "past the craftable set, into a
        -- shop", and doubloons are a shop.
        check('FS12f the Eyepatch is currency-tier coverage', fui.coverage({
            ownedCounts = function()
                return { [13808] = 1, [14070] = 1, [14292] = 1, [14171] = 1, [28443] = 1 };
            end }), 3);

        fui._target.open[1] = false;
    end

    -- The BAR: the target name IS the opener (2026-07-27). Every other suite
    -- no-ops fishbar.renderContent, so this is the first execution of its body.
    local opened = false;
    package.loaded['dlac\\ui\\fishui'] = { openTarget = function() opened = true; end };
    package.loaded['dlac\\ui\\fishbar'] = nil;
    local bok, fbar = pcall(require, 'dlac\\ui\\fishbar');
    check('FS13 fishbar re-requires against a stub imgui', bok and type(fbar.renderContent), 'function');
    if bok then
        fwTarget = 4434;
        smalls, clickLabel = {}, nil;
        local rok, rerr = pcall(fbar.renderContent, 400);
        check('FS14 fishbar renderContent runs for real', rok, true);
        if not rok then print('   fishbar.renderContent error: ' .. tostring(rerr)); end
        check('FS15 colour stack balanced (the gold target button pushes one)', depth.col, 0);
        check('FS15b rod/bait popup stack balanced', depth.pop, 0);
        local seen = table.concat(smalls, ' ');
        check('FS16 the target NAME is a button, not a label',
            seen:find('Moat Carp##fbtgtbtn', 1, true) ~= nil, true);
        check('FS17 the bar offers the panel jump', seen:find('Panel##fbpanel', 1, true) ~= nil, true);
        -- The wire that matters: clicking the name reaches the opener. Without
        -- this the name is just a button that does nothing -- which is what the
        -- label it replaced effectively was.
        clickLabel = 'Moat Carp##fbtgtbtn';
        pcall(fbar.renderContent, 400);
        check('FS18 clicking the target name opens the target window', opened, true);
        clickLabel = nil;

        -- No target: the placeholder must be clickable too, or a fresh character
        -- has no way in from the bar at all.
        fwTarget = nil;
        smalls = {};
        pcall(fbar.renderContent, 400);
        check('FS19 "no target fish" is clickable as well',
            table.concat(smalls, ' '):find('no target fish##fbtgtbtn', 1, true) ~= nil, true);
    end

    for _, k in ipairs(NAMES) do package.loaded[k] = saved[k]; end
    package.loaded['imgui'] = nil;
end)();

-- ---------------------------------------------------------------------------
-- 7g. ARBITER MONITOR render for real (v152, 2026-07-28). A new floating
--     window over the decision ring -- the craftbar/fishui lesson: a window
--     body must be EXECUTED once headless (the nil-global + stack-balance
--     failure class), not just loaded. Stub imgui with hover ON so every
--     tooltip builder runs, seed the REAL dispatch ring through its test seam,
--     and drive all four frames: closed, empty, live, pinned.
-- ---------------------------------------------------------------------------
;(function()
    local depth = { win = 0, col = 0, child = 0 };
    local function nop() end
    local IM = {};
    for _, n in ipairs({ 'SetNextWindowSize', 'Separator', 'Spacing', 'Text', 'TextColored',
        'SameLine', 'Dummy', 'BeginGroup', 'EndGroup' }) do IM[n] = nop; end
    -- Tooltips are CAPTURED, not discarded: this window's whole job is the
    -- explanation, so "it rendered without throwing" is a weak assertion --
    -- what a cell actually SAYS is the thing worth pinning (AM8e).
    local tips = {};
    IM.SetTooltip = function(t) tips[#tips + 1] = tostring(t); end
    IM.Begin      = function() depth.win = depth.win + 1; return true; end
    IM['End']     = function() depth.win = depth.win - 1; end
    IM.BeginChild = function() depth.child = depth.child + 1; return true; end
    IM.EndChild   = function() depth.child = depth.child - 1; end
    IM.PushStyleColor = function() depth.col = depth.col + 1; end
    IM.PopStyleColor  = function(n) depth.col = depth.col - (tonumber(n) or 1); end
    IM.IsItemHovered  = function() return true; end       -- exercise EVERY tooltip builder
    local smalls = {};
    IM.SmallButton    = function(l) smalls[#smalls + 1] = tostring(l); return false; end
    IM.Selectable     = function() return false; end
    -- the recorder bar's note field (2026-08-03)
    IM.PushItemWidth  = function() depth.item = (depth.item or 0) + 1; end
    IM.PopItemWidth   = function() depth.item = (depth.item or 0) - 1; end
    IM.InputText      = function() return false; end
    IM.GetItemRectMin = function() return 0, 0; end
    IM.GetColorU32    = function() return 0; end
    IM.GetWindowDrawList = function() return { AddRectFilled = nop }; end
    -- Responsive grid: the stub's width picks the MODE (narrow = icon-only,
    -- wide = names). Both frames are driven below.
    local availStub = 400;
    IM.GetContentRegionAvail = function() return availStub, 400; end

    local saved = { imgui = package.loaded['imgui'],
                    icons = package.loaded['dlac\\ui\\itemicons'],
                    am = package.loaded['dlac\\ui\\arbmonui'],
                    serverpack = package.loaded['dlac\\gear\\serverpack'] };
    local autoAccDiagnostic = { mismatch = 'server totals differ', unverified = { [1] = 'item' } };
    package.loaded['dlac\\gear\\serverpack'] = {
        service = function(name) return name == 'autoacc' and { report = function() return autoAccDiagnostic; end } or nil; end,
    };
    package.loaded['imgui'] = IM;
    package.loaded['dlac\\ui\\itemicons'] = { renderIcon = nop };
    package.loaded['dlac\\ui\\arbmonui'] = nil;
    local ok, am = pcall(require, 'dlac\\ui\\arbmonui');
    check('AM1 arbmonui re-requires against a stub imgui', ok and type(am.renderMonitor), 'function');
    if ok then
        local ui = { _arbMon = false };
        depth.win = 0;
        pcall(am.renderMonitor, ui);
        check('AM2 a closed monitor opens no window', depth.win, 0);

        ui._arbMon = true;
        local dspS = package.loaded['dlac\\dispatch'];
        check('AM3 the dispatch ring is reachable', dspS ~= nil and type(dspS.getDecisions) == 'function', true);
        local rok = pcall(am.renderMonitor, ui);
        check('AM4 a ring-less/empty frame renders', rok, true);
        check('AM4b Begin/End balanced', depth.win, 0);
        smalls = {};
        local dok = pcall(am.renderAutoAccDiagnostic, ui);
        check('AM4c AutoAcc diagnostic renders', dok, true);
        check('AM4d diagnostic offers one-click report capture',
            table.concat(smalls, ' '):find('Capture AutoAcc issue##arbmon_autoacc', 1, true) ~= nil, true);
        check('AM4e diagnostic is not an Arbiter decision', #dspS.getDecisions(), 0);

        -- Seed the REAL ring through the engine's own test seam, then drive the
        -- full grid + legend + log with hover on everywhere. Shapes mirror the
        -- stash: explain ops, verdict maps, src, ladders ride separately.
        if dspS ~= nil and type(dspS._recordDecision) == 'function' then
            local wsCtx = { player = { MainJob = 'THF', SubJob = 'NIN', MainJobSync = 75,
                                       SubJobSync = 37, HPP = 100, MPP = 50, TP = 1000,
                                       Status = 'Engaged', IsMoving = false } };
            dspS._recordDecision('Default', {}, { Main = 'Bee Spatha', Body = 'Royal Cloak' }, {
                explain = { Main = { { name = 'Triggers', rank = 11, item = 'Bee Spatha' } },
                            Body = { { name = 'Triggers', rank = 11, item = 'Royal Cloak' } } },
                order = { 'Locks', 'Triggers' }, src = { Main = 'IdleSet', Body = 'IdleSet' },
            });
            dspS._recordDecision('Weaponskill', wsCtx, { Main = 'Rune Chopper', Ammo = 'Fire Bomblet' }, {
                explain = {
                    Main = { { name = 'Triggers', rank = 11, item = 'Rune Chopper' } },
                    Ammo = { { name = 'AutoAmmo', rank = 5, item = 'Fire Bomblet' },
                             { name = 'MaxMP',    rank = 6, item = 'nothing' } },
                    Head = { { name = 'Locks',    rank = 4, item = dspS.LOCK_HELD } },
                },
                order = { 'Locks', 'AutoAmmo', 'MaxMP', 'Triggers' },
                rep = { Body = { from = 'Royal Cloak', to = 'Scorpion Harness +1', by = 'Head' } },
                sup = {}, inel = {},
                src = { Main = 'WS_Default' },
            });
            local ring = dspS.getDecisions();
            check('AM5 the seeded ring holds records', #ring >= 2, true);

            local lok, lerr = pcall(am.renderMonitor, ui);
            check('AM6 the live grid + log frame renders (hover on, icon mode)', lok, true);
            if not lok then print('   arbmonui error: ' .. tostring(lerr)); end
            check('AM6b Begin/End balanced', depth.win, 0);
            check('AM6c child (log) balanced', depth.child, 0);

            -- wide window: the NAME-mode branch (double-space cells, names on)
            availStub = 990;
            local wok, werr = pcall(am.renderMonitor, ui);
            check('AM6d the name-mode frame renders (wide)', wok, true);
            if not wok then print('   arbmonui wide error: ' .. tostring(werr)); end
            check('AM6e stacks balanced wide', depth.win + depth.child, 0);

            ui._arbPin = ring[#ring - 1].seq;
            local pok2, perr2 = pcall(am.renderMonitor, ui);
            check('AM7 a pinned frame renders', pok2, true);
            if not pok2 then print('   arbmonui pinned error: ' .. tostring(perr2)); end
            check('AM7b stacks balanced pinned', depth.win + depth.child, 0);

            -- a pin that fell off the ring must self-heal to Live, never stick
            ui._arbPin = -999;
            pcall(am.renderMonitor, ui);
            check('AM8 a pruned pin self-heals to Live', ui._arbPin, nil);

            -- AM8a-AM8e. THE MODE LOCK QUEUE in the grid (2026-08-03). A record
            -- carrying `mlq` must draw the 'q' marker and name the waiting mode
            -- in the hover -- and it renders from the RECORD, so a pinned
            -- decision shows the queue that was in force THEN. Neither branch
            -- runs on a record without a queue, which is every other record in
            -- this suite.
            dspS._recordDecision('Default', {}, { Main = 'DT Sword' }, {
                explain = { Main = { { name = 'ModeLock', rank = 11, item = 'DT Sword' } } },
                order = { 'ModeLock', 'Triggers' },
                mlq = { { slot = 'Main', kept = { by = 'DT', set = 'DTWpn' },
                          lost = { by = 'Weapon:Melee', set = 'MeleeWpn' } } },
            });
            local qok, qerr = pcall(am.renderMonitor, ui);
            check('AM8a a record with a queue renders (name mode)', qok, true);
            if not qok then print('   arbmonui queue error: ' .. tostring(qerr)); end
            check('AM8b stacks balanced with the queue marker', depth.win + depth.child, 0);
            availStub = 300;                      -- icon mode: the marker draws in BOTH
            local qok2 = pcall(am.renderMonitor, ui);
            check('AM8c ...and in icon mode too', qok2, true);
            check('AM8d stacks still balanced', depth.win + depth.child, 0);
            availStub = 990;
            -- The hover text itself: renderRecord is the public seam, but the
            -- tooltip is what carries the answer, so assert on what was set.
            check('AM8e the hover names the holder and the waiter',
                (function()
                    local seen = table.concat(tips or {}, '\n');
                    return seen:find('mode lock QUEUE', 1, true) ~= nil
                       and seen:find('waiting: Weapon:Melee', 1, true) ~= nil;
                end)(), true);
        end

        -- THE SUPPORT RECORDER BAR (2026-08-03). Both states executed, not
        -- just loaded -- the craftbar lesson: an unknown Lua name in a branch
        -- nobody ran is a silent nil GLOBAL until a player clicks it, and this
        -- particular button is one a player only ever finds when something is
        -- ALREADY going wrong.
        local rok2, RP = pcall(require, 'dlac\\feature\\report');
        check('AM9 the recorder module is reachable from the monitor',
            rok2 and type(RP.status), 'function');
        if rok2 then
            smalls = {};
            depth.item = 0;
            local iok = pcall(am.renderRecorder, ui);
            check('AM9a the idle bar renders', iok, true);
            check('AM9b ...and offers the record button',
                table.concat(smalls, ' '):find('Record a report##arbmon_rec', 1, true) ~= nil, true);
            check('AM9c item-width stack balanced idle', depth.item, 0);

            -- the RECORDING branch: inject the state the live start() would
            -- build (start() itself needs a real install path). lastSeq vs the
            -- mark's seq is what decides Mark / Un-mark, so both are driven.
            RP.st = { startedClk = os.clock(), endsClk = os.clock() + 120,
                      nDec = 3, nAct = 0, nSend = 0, nChat = 0, nErr = 0,
                      lastSeq = 7, lastASeq = 0,
                      marks = { { at = 5, note = 'here', seq = 6 } }, q = {}, names = {},
                      full = false, path = nil };
            smalls = {};
            local rrok = pcall(am.renderRecorder, ui);
            check('AM10 the recording bar renders', rrok, true);
            local sj = table.concat(smalls, ' ');
            check('AM10a an UNMARKED moment offers Mark',
                sj:find('Mark##arbmon_mark', 1, true) ~= nil, true);
            check('AM10b ...and Stop & write', sj:find('Stop & write##arbmon_recstop', 1, true) ~= nil, true);
            check('AM10c item-width stack balanced recording', depth.item, 0);

            -- the MARKED branch (field round 1): the same moment already has a
            -- mark, so the control must offer to take it away, not add a twin
            RP.st.marks[1].seq = RP.st.lastSeq;
            smalls = {};
            depth.item = 0;
            local mok = pcall(am.renderRecorder, ui);
            check('AM10d the marked bar renders', mok, true);
            local sj2 = table.concat(smalls, ' ');
            check('AM10e a marked moment offers Un-mark',
                sj2:find('Un-mark##arbmon_unmark', 1, true) ~= nil, true);
            check('AM10f ...and NOT a second Mark',
                sj2:find('Mark##arbmon_mark', 1, true) == nil, true);
            check('AM10g the note field is gone with it, so the stack still balances',
                depth.item, 0);
            RP.st = nil;

            -- the "wrote:" line after a finished run
            ui._arbRepPath = 'C:\\x\\dlac-report-Mindie.txt';
            check('AM10d the finished-run line renders', pcall(am.renderRecorder, ui), true);
            ui._arbRepPath = nil;

            -- and the whole window with the bar in it, still balanced
            depth.win, depth.child = 0, 0;
            pcall(am.renderMonitor, ui);
            check('AM11 the monitor with the recorder bar stays balanced',
                depth.win + depth.child + (depth.item or 0), 0);
        end
    end
    package.loaded['imgui'] = saved.imgui;
    package.loaded['dlac\\ui\\itemicons'] = saved.icons;
    package.loaded['dlac\\ui\\arbmonui'] = saved.am;
    package.loaded['dlac\\gear\\serverpack'] = saved.serverpack;
end)();

-- ---------------------------------------------------------------------------
-- 7h. WARDROBE CLEANUP window (/dl unused, 2026-08-03). Same lesson as the
--     Arbiter Monitor: a window body must be EXECUTED headless, not just
--     loaded. Three frames matter and all three are driven -- no report yet
--     (the Generate pitch), a report with rows in all three sections, and the
--     filtered frame (a search that matches nothing). Hover is ON so every
--     tooltip builder runs.
-- ---------------------------------------------------------------------------
;(function()
    local depth = { win = 0, child = 0, item = 0, combo = 0 };
    local drawn = {};
    local function nop() end
    local IM = {};
    for _, n in ipairs({ 'SetNextWindowSize', 'Separator', 'Spacing', 'Text',
        'SameLine', 'NewLine', 'Dummy', 'SetTooltip', 'BeginGroup', 'EndGroup', 'Image',
        'PushTextWrapPos', 'PopTextWrapPos' }) do
        IM[n] = nop;
    end
    -- Every drawn string is recorded: the window catches its own throws now (so
    -- the stacks always balance), which means a real render bug would otherwise
    -- pass as a green frame. The recorded text is what proves it did not.
    IM.TextColored = function(_, t) drawn[#drawn + 1] = tostring(t); end
    IM.Begin      = function() depth.win = depth.win + 1; return true; end
    IM['End']     = function() depth.win = depth.win - 1; end
    IM.BeginChild = function() depth.child = depth.child + 1; return true; end
    IM.EndChild   = function() depth.child = depth.child - 1; end
    IM.PushItemWidth = function() depth.item = depth.item + 1; end
    IM.PopItemWidth  = function() depth.item = depth.item - 1; end
    IM.BeginCombo = function() depth.combo = depth.combo + 1; return true; end
    IM.EndCombo   = function() depth.combo = depth.combo - 1; end
    IM.CollapsingHeader = function() return true; end     -- OPEN, so the rows really render
    IM.IsItemHovered    = function() return true; end     -- exercise EVERY tooltip builder
    IM.Selectable = function() return false; end
    IM.InputText  = function() return false; end
    local smalls = {};
    IM.SmallButton = function(l) smalls[#smalls + 1] = tostring(l); return false; end
    IM.CalcTextSize = function(s) return #tostring(s or '') * 10, 14; end
    IM.GetItemRectMin = function() return 0, 0; end
    IM.GetItemRectMax = function() return 100, 14; end
    IM.GetColorU32 = function() return 0; end
    IM.GetWindowDrawList = function() return { AddLine = nop, AddRectFilled = nop }; end

    local saved = { imgui = package.loaded['imgui'],
                    icons = package.loaded['dlac\\ui\\itemicons'],
                    fmt   = package.loaded['dlac\\gear\\gearfmt'],
                    ug    = package.loaded['dlac\\gear\\unusedgear'],
                    uu    = package.loaded['dlac\\ui\\unusedui'] };
    package.loaded['imgui'] = IM;
    package.loaded['dlac\\ui\\itemicons'] = { renderIcon = nop };
    package.loaded['dlac\\gear\\gearfmt'] = nil;          -- re-bind it to THIS stub (section-9 precedent)
    -- The audit core, stubbed at the one seam the window uses.
    local REPORT = nil;
    package.loaded['dlac\\gear\\unusedgear'] = {
        load = function() return REPORT; end,
        refresh = function() return REPORT, nil; end,
        MAX_WHY = 6,
    };
    package.loaded['dlac\\ui\\unusedui'] = nil;
    local ok, uu = pcall(require, 'dlac\\ui\\unusedui');
    check('UW1 unusedui re-requires against a stub imgui', ok and type(uu.render), 'function');
    if ok then
        uu.visible = false;
        pcall(uu.render);
        check('UW2 a closed window opens nothing', depth.win, 0);

        check('UW3 toggle opens it', uu.toggle(), true);
        smalls, drawn = {}, {};
        local eok, eerr = pcall(uu.render);
        check('UW4 the no-report frame renders', eok, true);
        if not eok then print('   unusedui empty error: ' .. tostring(eerr)); end
        check('UW4b ...offering Generate', table.concat(smalls, ' '):find('Generate##unuref', 1, true) ~= nil, true);
        check('UW4c Begin/End balanced', depth.win, 0);
        check('UW4d ...and nothing threw inside the body',
              table.concat(drawn, ' '):find('error', 1, true), nil);

        REPORT = {
            v = 1, at = 1, stamp = '2026-08-03 12:00:00', char = 'Mindie',
            stats = { profiles = 1, entries = 3, sets = 12, usedSets = 9, orphanSets = 3 },
            counts = { total = 6, used = 3, unused = 1, orphan = 1, style = 1 },
            wardrobes = { { cid = 8, name = 'Wardrobe', items = 4, flagged = 2 },
                          { cid = 10, name = 'Wardrobe 2', items = 2, flagged = 1 } },
            rows = {
                { id = 1, name = 'Bronze Harness', cls = 'unused', lv = 1, jobs = 'WAR,MNK',
                  where = { { cid = 8, n = 1 } }, why = {} },
                { id = 2, name = 'Peacock Charm', cls = 'orphan', lv = 30, jobs = 'ALL',
                  where = { { cid = 8, n = 1 } }, why = { 'Default/BLU set Spare' } },
                { id = 3, name = "Agwu's Cap", cls = 'style', lv = 99,
                  where = { { cid = 10, n = 2 } }, why = { 'Default/BLU lockstyle box 2' } },
            },
        };
        smalls, drawn = {}, {};
        local rok, rerr = pcall(uu.render);
        check('UW5 the populated frame renders (all three sections)', rok, true);
        if not rok then print('   unusedui populated error: ' .. tostring(rerr)); end
        check('UW5b ...offering Refresh', table.concat(smalls, ' '):find('Refresh##unuref', 1, true) ~= nil, true);
        check('UW5c Begin/End balanced',   depth.win, 0);
        check('UW5d BeginChild balanced',  depth.child, 0);
        check('UW5e item-width balanced',  depth.item, 0);
        check('UW5f combo balanced',       depth.combo, 0);
        local text = table.concat(drawn, ' | ');
        check('UW5g nothing threw inside the body', text:find('error', 1, true), nil);
        check('UW5h the rows reached the screen', text:find('Bronze Harness', 1, true) ~= nil, true);
        check('UW5i ...with where they sit',      text:find('Wardrobe 2 x2', 1, true) ~= nil, true);
        check('UW5j ...and the lockstyle reassurance',
              text:find('works from any container', 1, true) ~= nil, true);

        -- a filter that matches nothing: the other branch of the empty line
        drawn = {};
        uu._setSearch('zzzz');
        pcall(uu.render);
        uu._setSearch('');
        check('UW5k a no-match filter says so',
              table.concat(drawn, ' | '):find('Nothing matches the filters', 1, true) ~= nil, true);

        uu.close();
        check('UW6 close hides it', uu.visible, false);
    end
    package.loaded['imgui'] = saved.imgui;
    package.loaded['dlac\\ui\\itemicons'] = saved.icons;
    package.loaded['dlac\\gear\\gearfmt'] = saved.fmt;
    package.loaded['dlac\\gear\\unusedgear'] = saved.ug;
    package.loaded['dlac\\ui\\unusedui'] = saved.uu;
end)();

-- ---------------------------------------------------------------------------
-- 7i. NM COMPENDIUM window (issue #156, PRD #151). The shell, the list, and the
--     two filter modes -- by name and by area -- driven headlessly through the
--     exported state seam (nmui._state), the way the dig search is.
--
--     WHY A RENDER TEST AT ALL, when the answers are pinned in run_tests: an
--     unknown Lua name is a silent nil GLOBAL, not an error, so a typo'd
--     function fails at render time and only at render time. The pure core can
--     be perfect and the window still blank. So the body is EXECUTED, every
--     drawn string is recorded, and the recorded text is what proves the rows
--     reached the screen rather than a caught throw quietly balancing the stack.
--
--     Against a FIXTURE, not the shipped table: this is the UI suite, and the
--     shipped rows already have their tripwires in run_tests (NM6*). The fixture
--     is built to hold the three cases that must show on screen -- an exact hit,
--     a weak match that has to be LABELLED a guess, and a same-name tie the
--     placeholder copy has to win.
-- ---------------------------------------------------------------------------
;(function()
    local depth = { win = 0, child = 0, item = 0, combo = 0, style = 0 };
    local drawn, buttons, selects, begun = {}, {}, {}, 0;
    local hitButton = nil;      -- a label the stub reports a CLICK on, once
    local function nop() end
    local IM = {};
    for _, n in ipairs({ 'SetNextWindowSize', 'Separator', 'Spacing', 'Text',
        'SameLine', 'NewLine', 'Dummy', 'SetTooltip', 'BeginGroup', 'EndGroup',
        'PushTextWrapPos', 'PopTextWrapPos' }) do
        IM[n] = nop;
    end
    IM.TextColored = function(_, t) drawn[#drawn + 1] = tostring(t); end
    IM.Begin      = function() depth.win = depth.win + 1; begun = begun + 1; return true; end
    IM['End']     = function() depth.win = depth.win - 1; end
    IM.BeginChild = function() depth.child = depth.child + 1; return true; end
    IM.EndChild   = function() depth.child = depth.child - 1; end
    IM.PushItemWidth = function() depth.item = depth.item + 1; end
    IM.PopItemWidth  = function() depth.item = depth.item - 1; end
    IM.PushStyleColor = function() depth.style = depth.style + 1; end
    IM.PopStyleColor  = function(n) depth.style = depth.style - (n or 1); end
    IM.BeginCombo = function() depth.combo = depth.combo + 1; return true; end
    IM.EndCombo   = function() depth.combo = depth.combo - 1; end
    IM.IsItemHovered = function() return true; end     -- exercise EVERY tooltip builder
    IM.InputText  = function() return false; end
    IM.CalcTextSize = function(s) return #tostring(s or '') * 10, 14; end
    IM.GetContentRegionAvail = function() return 700, 400; end
    local function btn(l)
        buttons[#buttons + 1] = tostring(l);
        if hitButton ~= nil and tostring(l) == hitButton then hitButton = nil; return true; end
        return false;
    end
    IM.Button      = btn;
    IM.SmallButton = btn;
    IM.Selectable  = function(l) selects[#selects + 1] = tostring(l); return false; end

    -- Which drawn line was it? The card stacks several readouts, and "the text
    -- somewhere on screen has no percent sign in it" is not the claim -- the
    -- drops section is nothing but percentages. The claims below are about ONE
    -- line, so the line is what they read.
    local function drawnLine(prefix)
        for _, t in ipairs(drawn) do
            if t:sub(1, #prefix) == prefix then return t; end
        end
        return nil;
    end

    -- The fixture. Zone ids are real (5 = Uleguerand Range, 112 = Xarcabard) so
    -- the zone NAMES resolve through the same table the window uses.
    local FIX = {
        [5] = {
            { n = 'Bonnacon', nm = { 360 }, ph = { 354, 355, 356 }, p = 'Buffalo',
              c = 5, w = { 3600, 86400 }, kind = { 'lottery' }, pool = { 500 } },
            -- no `pool` at all: the card must say the drops cannot be LOOKED UP
            -- rather than that there are none (hard rule 12)
            { n = 'Jormungand', nm = { 361 }, ph = {}, kind = { 'scripted' } },
            -- the LOSING half of the tie: same name, no placeholders, LOWER zone
            -- id, so a missing tie-break would sort it first
            { n = 'Twinned Opo-opo', nm = { 900 }, ph = {}, kind = { 'scripted' } },
        },
        [112] = {
            { n = 'Shadow Eye', nm = { 212 }, ph = { 206 }, p = 'Evil Eye',
              c = 5, kind = { 'lottery' }, pool = { 777 } },
            { n = 'Twinned Opo-opo', nm = { 901 }, ph = { 899 }, p = 'Opo-opo',
              c = 5, kind = { 'lottery' } },
        },
    };
    -- The drop fixture, built on the two cases the design session verified
    -- against live data (PRD #151, issue #154): a common ungrouped drop that
    -- reads 15% at TH0 and 45% at TH4, and a signature item sitting at a 10%
    -- share inside a group that always drops, which no amount of TH can move.
    -- Both NMs give Leaping Boots, so the by-drop mode has two sources to list.
    local DROPS = {
        [500] = {
            { i = 13014, r = 150 },
            { i = 16703, r = 900, t = 1, g = 1, gr = 1000 },
            { i = 13952, r = 100, t = 1, g = 1, gr = 1000 },
            { i = 656,   r = 0,   t = 2 },
            -- an OFF-TIER rate: 75% is not one of the server's eight tiers, so
            -- it only selects a bracket and reads back at that bracket's value
            -- (24% at TH0). The 68 shipped rows at gr = 750 are this shape, and
            -- unsaid it reads as "TH lowered my drop rate".
            { i = 1234,  r = 750 },
        },
        [777] = { { i = 13014, r = 50 } },
    };
    local NAMES = { [13014] = 'Leaping Boots', [16703] = 'Impact Knuckles',
                    [13952] = 'Ochiudo\'s Kote', [656] = 'Beastcoin',
                    [1234]  = 'Bronze Sword' };

    local saved = { imgui = package.loaded['imgui'],
                    fmt   = package.loaded['dlac\\gear\\gearfmt'],
                    data  = package.loaded['dlac\\data\\nmdata'],
                    drops = package.loaded['dlac\\data\\nmdrops'],
                    nml   = package.loaded['dlac\\feature\\nmlookup'],
                    nlt   = package.loaded['dlac\\feature\\nmloot'],
                    ntr   = package.loaded['dlac\\feature\\nmtrack'],
                    cmdq  = package.loaded['dlac\\lib\\cmdqueue'],
                    nu    = package.loaded['dlac\\ui\\nmui'] };
    package.loaded['imgui'] = IM;
    package.loaded['dlac\\gear\\gearfmt'] = nil;         -- re-bind it to THIS stub
    package.loaded['dlac\\data\\nmdata'] = FIX;
    package.loaded['dlac\\data\\nmdrops'] = DROPS;
    package.loaded['dlac\\feature\\nmlookup'] = nil;     -- re-read the fixture at load
    package.loaded['dlac\\feature\\nmloot'] = nil;
    package.loaded['dlac\\feature\\nmtrack'] = nil;
    package.loaded['dlac\\ui\\nmui'] = nil;

    -- The three modules the card reads, loaded HERE rather than left to the
    -- window's call-time reach, so the fixtures are in place before any of them
    -- builds an index or a name cache off the shipped tables.
    local LT = require('dlac\\feature\\nmloot');
    LT._clientName  = function(id) return NAMES[id]; end
    LT.NAME_RETRY_S = 0;
    LT._resetIndex();
    local TR = require('dlac\\feature\\nmtrack');
    local NOW = 1000000;
    TR.reads.now = function() return NOW; end
    local issued = nil;
    package.loaded['dlac\\lib\\cmdqueue'] = {
        issue = function(c) issued = c; return true; end,
        tick = function() end, frame = function() return 0; end,
        enqueue = function() end,
    };

    local ok, nu = pcall(require, 'dlac\\ui\\nmui');
    check('NW1 nmui re-requires against a stub imgui', ok and type(nu.render), 'function');
    check('NW1b ...and is not degraded (the shared palette reached it)',
        ok and nu.degraded, nil);
    if ok then
        local st = nu._state;
        check('NW1c the state seam is exported', type(st), 'table');

        nu.visible = false;
        pcall(nu.render);
        check('NW2 a closed window opens nothing', begun, 0);

        -- ---- the window opens, and on the zone you are standing in ---------
        nu.openArea(5);
        check('NW3 openArea opens the window',   nu.visible, true);
        check('NW3b ...in the area mode',        st.mode, 'area');
        check('NW3c ...on that zone',            st.zid, 5);
        drawn, buttons, selects, begun = {}, {}, {}, 0;
        local aok, aerr = pcall(nu.render);
        check('NW4 the by-area frame renders', aok, true);
        if not aok then print('   nmui area error: ' .. tostring(aerr)); end
        check('NW4b exactly ONE window is begun', begun, 1);
        check('NW4c Begin/End balanced',    depth.win, 0);
        check('NW4d BeginChild balanced',   depth.child, 0);
        check('NW4e item-width balanced',   depth.item, 0);
        check('NW4f style-colour balanced', depth.style, 0);
        check('NW4g combo balanced',        depth.combo, 0);
        local text = table.concat(drawn, ' | ');
        check('NW4h nothing threw inside the body', text:find('error', 1, true), nil);
        check('NW4i the zone\'s NMs reached the screen', text:find('Bonnacon', 1, true) ~= nil, true);
        check('NW4j ...with what pops them',             text:find('Buffalo x3', 1, true) ~= nil, true);
        check('NW4k ...including the ones with no placeholders',
            text:find('Jormungand', 1, true) ~= nil, true);
        -- The campable ones first, so a camper reads the list top-down.
        check('NW4l the placeholder NM is listed before the scripted one',
            text:find('Bonnacon', 1, true) < text:find('Jormungand', 1, true), true);
        -- The list is a CHILD, so a 61-NM zone scrolls instead of running off
        -- the bottom of the window: two panes plus the list = three children.
        check('NW4m the list sits in its own scrolling child', depth.child, 0);
        check('NW4n the detail pane says it is waiting for a pick',
            text:find('Pick one on the left', 1, true) ~= nil, true);

        -- ---- the right pane, with a row picked --------------------------
        st.sel = '5/Bonnacon/360';               -- zone / name / first NM index
        drawn, buttons = {}, {};
        local sok = pcall(nu.render);
        check('NW4o the picked-row frame renders', sok, true);
        local dtext = table.concat(drawn, ' | ');
        check('NW4p the detail pane names the NM', dtext:find('Bonnacon', 1, true) ~= nil, true);
        check('NW4q ...and what pops it',          dtext:find('Buffalo x3', 1, true) ~= nil, true);
        check('NW4r ...as a real card, not a promise of one',
            dtext:find('next slice', 1, true), nil);
        check('NW4s ...offering the zone as a pivot there too',
            table.concat(buttons, ' | '):find('##dlacnmdetzone', 1, true) ~= nil, true);
        check('NW4t ...and Begin/End still balanced', depth.win, 0);
        st.sel = nil;

        -- ---- filter mode: by name -----------------------------------------
        nu.openName('bonnacon');
        check('NW5 openName switches the mode', st.mode, 'name');
        drawn, buttons, selects, begun = {}, {}, {}, 0;
        local nok2, nerr2 = pcall(nu.render);
        check('NW5a the by-name frame renders', nok2, true);
        if not nok2 then print('   nmui name error: ' .. tostring(nerr2)); end
        check('NW5b still exactly one window',  begun, 1);
        check('NW5c Begin/End balanced',        depth.win, 0);
        check('NW5d BeginChild balanced',       depth.child, 0);
        local ntext = table.concat(drawn, ' | ');
        check('NW5e nothing threw inside the body', ntext:find('error', 1, true), nil);
        check('NW5f the match reached the screen',  ntext:find('Bonnacon', 1, true) ~= nil, true);
        check('NW5g an exact hit is not hedged',    ntext:find('(guess)', 1, true), nil);
        -- In name mode a row's zone is news, and it is a BUTTON -- the pivot.
        check('NW5h ...and its zone is offered as a jump',
            table.concat(buttons, ' | '):find('Uleguerand Range##dlacnmzj', 1, true) ~= nil, true);

        -- ---- a weak match is SHOWN, and labelled ---------------------------
        nu.openName('bonacon');
        drawn = {};
        pcall(nu.render);
        local gtext = table.concat(drawn, ' | ');
        check('NW6a a typo still finds the NM',   gtext:find('Bonnacon', 1, true) ~= nil, true);
        check('NW6b ...and the row says it is a guess',
            gtext:find('(guess)', 1, true) ~= nil, true);
        check('NW6c ...with the list saying so above it',
            gtext:find('none of them is an exact name', 1, true) ~= nil, true);

        -- ---- gibberish is REFUSED, not answered ---------------------------
        nu.openName('zzzznothing');
        drawn, selects = {}, {};
        pcall(nu.render);
        local xtext = table.concat(drawn, ' | ');
        check('NW7a gibberish is refused in words',
            xtext:find('Nothing resembling', 1, true) ~= nil, true);
        check('NW7b ...and no row is offered',    #selects, 0);
        check('NW7c ...naming what was typed',    xtext:find('zzzznothing', 1, true) ~= nil, true);

        -- ---- the tie-break, ON SCREEN -------------------------------------
        nu.openName('Twinned Opo-opo');
        drawn = {};
        pcall(nu.render);
        local ttext = table.concat(drawn, ' | ');
        check('NW8a both copies are listed',
            select(2, ttext:gsub('Twinned Opo%-opo', '')), 2);
        check('NW8b the one WITH placeholders is listed first',
            ttext:find('Opo%-opo x1') ~= nil
                and ttext:find('Opo%-opo x1') < (ttext:find('no placeholders') or math.huge), true);

        -- ---- clicking a zone RE-FILTERS, it never opens a second window ----
        nu.openName('Shadow Eye');
        drawn, buttons, begun = {}, {}, 0;
        hitButton = 'Xarcabard##dlacnmzj1';
        local cok = pcall(nu.render);
        check('NW9a the frame with the zone click renders', cok, true);
        check('NW9b the click re-filtered to that area',    st.mode, 'area');
        check('NW9c ...on the clicked zone',                st.zid, 112);
        check('NW9d ...and only ever ONE window was begun', begun, 1);
        drawn, begun = {}, 0;
        pcall(nu.render);
        local ztext = table.concat(drawn, ' | ');
        check('NW9e the list now holds that zone',  ztext:find('Shadow Eye', 1, true) ~= nil, true);
        check('NW9f ...and not the other one\'s',   ztext:find('Bonnacon', 1, true), nil);
        check('NW9g still one window',              begun, 1);

        -- ---- THE DETAIL CARD (issue #157) ---------------------------------
        --
        --   The payoff pane. Every figure on it is computed somewhere else --
        --   nmlookup's pop lines, nmtrack's count, nmloot's drop table -- so
        --   what is pinned here is that each of them REACHED THE SCREEN, and
        --   that the honesty rules survived the trip. A render check is the
        --   only thing that can say so: an unknown Lua name is a silent nil
        --   global, so a typo'd helper leaves the pane blank and nothing else.
        -- -------------------------------------------------------------------
        nu.openArea(5);
        st.sel = '5/Bonnacon/360';
        st.th  = 0;
        TR.state = {};
        drawn, buttons, begun = {}, {}, 0;
        local cok, cerr = pcall(nu.render);
        check('NW14 the detail card renders', cok, true);
        if not cok then print('   nmui card error: ' .. tostring(cerr)); end
        check('NW14a still exactly one window', begun, 1);
        check('NW14b Begin/End balanced',    depth.win, 0);
        check('NW14c BeginChild balanced',   depth.child, 0);
        check('NW14d item-width balanced',   depth.item, 0);
        check('NW14e combo balanced',        depth.combo, 0);
        local card = table.concat(drawn, ' | ');
        local cbtn = table.concat(buttons, ' | ');
        check('NW14f nothing threw inside the card', card:find('render error', 1, true), nil);
        -- the placeholders: their name, their count, and the indexes to watch
        check('NW14g the card names the placeholder and counts it',
            card:find('Buffalo x3', 1, true) ~= nil, true);
        check('NW14h ...with the spawn indexes to watch',
            card:find('indexes 354-356', 1, true) ~= nil, true);
        check('NW14i ...and the NM\'s own index',
            card:find('index 360', 1, true) ~= nil, true);
        -- how it pops: the kind, the window, the base, the rounds to guaranteed
        check('NW14j the pop kind reaches the card',
            card:find('lottery pop', 1, true) ~= nil, true);
        check('NW14k ...with the repop window',
            card:find('repop 1h-24h', 1, true) ~= nil, true);
        -- the base is stated as a FLOOR, never as a flat rate: that distinction
        -- is the whole of issue #152 and it must not be lost in the window.
        check('NW14l ...the base chance, said not to be flat',
            card:find('5%% base, and not flat', 1, true) ~= nil, true);
        check('NW14m ...and the rounds to a guaranteed pop',
            card:find('40 rounds is a guaranteed pop', 1, true) ~= nil, true);
        -- the action
        check('NW14n the FilterScan filter is offered as one click',
            cbtn:find('Apply FilterScan filter##dlacnmapply', 1, true) ~= nil, true);
        check('NW14o ...over this NM\'s own spawn points',
            card:find('/filterscan 354,355,356,360', 1, true) ~= nil, true);
        check('NW14p a camp with no count says so rather than sitting empty',
            card:find('no count here yet', 1, true) ~= nil, true);

        -- ---- the count, and the three states it must not be trusted in ----
        local KEY = TR.campKey(5, { n = 'Bonnacon' });
        TR.state = { [KEY] = { zone = 5, nm = 'Bonnacon', kills = 14, void = 0,
                               ph = 3, at = NOW, since = NOW - 3000 } };
        drawn = {};
        pcall(nu.render);
        local live = drawnLine('your count:') or '';
        check('NW15a a live count reaches the card',
            live:find('14 placeholder kills', 1, true) ~= nil, true);
        -- A ROUND IS NOT A KILL: three placeholders make 14 kills 4.7 rounds,
        -- and feeding raw kills to the curve would overstate the odds threefold.
        check('NW15b ...as ROUNDS, not as raw kills',
            live:find('4.7 rounds', 1, true) ~= nil, true);
        -- ...and the CURRENT chance, not the 5% base it started from.
        check('NW15c ...with the current chance, not the base',
            live:find('5.6%% now', 1, true) ~= nil, true);
        check('NW15d ...and the floor caveat beside the number',
            table.concat(drawn, ' | '):find('a FLOOR', 1, true) ~= nil, true);

        TR.state = { [KEY] = { zone = 5, nm = 'Bonnacon', kills = 14, void = 0, ph = 3,
                               at = NOW - 1200, since = NOW - 4000, stale = true, why = 'zone' } };
        drawn = {};
        pcall(nu.render);
        local stale = drawnLine('your count:') or '';
        check('NW15e a stale record still shows its raw count',
            stale:find('14 placeholder kills', 1, true) ~= nil, true);
        check('NW15f ...and when it was last vouched for',
            stale:find('20m ago', 1, true) ~= nil, true);
        check('NW15g ...naming the break in observation',
            stale:find('STALE (you left the zone)', 1, true) ~= nil, true);
        -- THE rule the whole feature stands on. Asserted on the LINE and not on
        -- the pane, because the drop table beside it is nothing but percentages
        -- -- "no percentage on screen" would be the wrong claim and would pass
        -- for the wrong reason.
        check('NW15h ...and NO percentage anywhere on that line',
            stale:find('%%', 1, true), nil);

        TR.state = { [KEY] = { zone = 5, nm = 'Bonnacon', kills = 2, void = 0, ph = 3,
                               at = NOW - 60, since = NOW - 600, saw = 'dead', sawAt = NOW - 60 } };
        drawn = {};
        pcall(nu.render);
        check('NW15i a post-kill cooldown says kills cannot roll',
            (drawnLine('kills cannot roll right now') or ''):find('saw it die', 1, true) ~= nil, true);
        TR.state = { [KEY] = { zone = 5, nm = 'Bonnacon', kills = 2, void = 0, ph = 3,
                               at = NOW - 60, since = NOW - 600, saw = 'alive', sawAt = NOW - 60 } };
        drawn = {};
        pcall(nu.render);
        check('NW15j a primed camp says the same, for the other reason',
            (drawnLine('kills cannot roll right now') or ''):find('saw it alive', 1, true) ~= nil, true);
        TR.state = {};

        -- ---- the drop table, and the Treasure Hunter verdict ---------------
        drawn, buttons = {}, {};
        pcall(nu.render);
        local dcard, dbtn = table.concat(drawn, ' | '), table.concat(buttons, ' | ');
        check('NW16a the drop table reaches the card, with the server\'s tier name',
            dcard:find('common (15%%)', 1, true) ~= nil, true);
        check('NW16b ...and every drop is a click target',
            dbtn:find('Leaping Boots##dlacnmdrop', 1, true) ~= nil, true);
        check('NW16c a group renders AS a group',
            dcard:find('one of these, always (100%%):', 1, true) ~= nil, true);
        check('NW16d ...with each member\'s share of it',
            dcard:find('90%%', 1, true) ~= nil and dcard:find('10%%', 1, true) ~= nil, true);
        check('NW16e ...its members clickable too',
            dbtn:find('Ochiudo\'s Kote##dlacnmdrop', 1, true) ~= nil, true);
        check('NW16f Steal is kept out of the kill loot',
            dcard:find('Not kill loot -- Steal only', 1, true) ~= nil, true);
        check('NW16g ...with the stolen item still named',
            dbtn:find('Beastcoin##dlacnmdrop', 1, true) ~= nil, true);
        -- THE VERDICT IS THE FEATURE, NOT THE NUMBER: a group already at 100%
        -- gains nothing from any TH level, and an unchanged number could never
        -- have said so. It is printed with NO level asked for, because that is
        -- the answer a player needs before they know to ask.
        check('NW16h a 100%% group says in words that TH cannot help it',
            dcard:find('no gain -- the group already drops every time', 1, true) ~= nil, true);
        -- An off-tier rate does NOT read back as itself, because the rate only
        -- selects a bracket. Shown at TH0 (where the tier rates' figures are
        -- held back as noise) precisely because it is the one that would
        -- otherwise read as "TH lowered my drop rate".
        check('NW16h2 an off-tier rate states its own value',
            dcard:find('75%%', 1, true) ~= nil, true);
        check('NW16h3 ...and the bracket it actually reads at',
            dcard:find('TH0 24%%', 1, true) ~= nil, true);
        check('NW16h4 ...saying why, so it cannot read as TH lowering a rate',
            dcard:find('the stated rate only picks the bracket', 1, true) ~= nil, true);
        -- ...while a tier rate repeats nothing: "TH0 15%" beside "common (15%)"
        -- is noise, and the card is long enough already.
        check('NW16h5 a tier rate carries no redundant TH0 figure',
            dcard:find('TH0 15%%', 1, true), nil);
        st.th = 4;
        drawn = {};
        pcall(nu.render);
        local th4 = table.concat(drawn, ' | ');
        check('NW16i a selectable level lifts the ungrouped drop: 15%% becomes 45%%',
            th4:find('TH4 45%%', 1, true) ~= nil, true);
        check('NW16j ...while the 100%% group still gains nothing',
            th4:find('no gain -- the group already drops every time', 1, true) ~= nil, true);
        -- TH applies to the GROUP's rate, never to a member's weight. Ochiudo's
        -- Kote's weight of 100 would read 18% if the wrong rate were looked up;
        -- that number is pinned ABSENT.
        check('NW16k ...and TH never reaches a member\'s weight', th4:find('18%%', 1, true), nil);
        check('NW16l ...with the lookup said out loud, so it cannot read as a multiplier',
            th4:find('not a multiplier', 1, true) ~= nil, true);
        st.th = 0;

        -- ---- an NM with no placeholders still gets a card ------------------
        st.sel = '5/Jormungand/361';
        drawn = {};
        pcall(nu.render);
        local jcard = table.concat(drawn, ' | ');
        check('NW17a an NM with no placeholders is not an empty card',
            jcard:find('None in the table', 1, true) ~= nil, true);
        check('NW17b ...it shows its pop conditions instead',
            jcard:find('a pop item, a quest, or a forced spawn', 1, true) ~= nil, true);
        check('NW17c ...and borrows no lottery curve from the ones that have them',
            jcard:find('guaranteed pop', 1, true), nil);
        -- Three absences must not look alike (hard rule 12): this one cannot be
        -- LOOKED UP, which is not the same as dropping nothing.
        check('NW17d an NM carrying no pool id says the drops cannot be looked up',
            jcard:find('carries no pool id', 1, true) ~= nil, true);

        -- ---- the one-click FilterScan action actually issues ---------------
        st.sel = '5/Bonnacon/360';
        issued = nil;
        hitButton = 'Apply FilterScan filter##dlacnmapply';
        drawn = {};
        local aok = pcall(nu.render);
        check('NW18a the apply frame renders', aok, true);
        check('NW18b ...and one click queued the filter through the central door',
            issued, '/filterscan 354,355,356,360');
        -- A button that says nothing back is indistinguishable from a broken
        -- one (hard rule 12).
        check('NW18c ...with the card saying it went',
            table.concat(drawn, ' | '):find('Applied', 1, true) ~= nil, true);

        -- ---- filter mode: BY DROP, and the pivot that reaches it -----------
        drawn, buttons, begun = {}, {}, 0;
        hitButton = 'Leaping Boots##dlacnmdrop1';
        local pok = pcall(nu.render);
        check('NW19a the frame with the drop click renders', pok, true);
        check('NW19b clicking a drop pivots the list to that item', st.mode, 'drop');
        check('NW19c ...on the item that was clicked', st.dq[1], 'Leaping Boots');
        check('NW19d ...and only ever ONE window was begun', begun, 1);
        drawn, selects, begun = {}, {}, 0;
        pcall(nu.render);
        local drop = table.concat(drawn, ' | ');
        check('NW19e the by-drop frame renders', begun, 1);
        check('NW19f ...saying what the list is OF',
            drop:find('Every NM that drops Leaping Boots', 1, true) ~= nil, true);
        check('NW19g ...holding every NM that gives it',
            drop:find('Bonnacon', 1, true) ~= nil and drop:find('Shadow Eye', 1, true) ~= nil, true);
        check('NW19h ...and naming the drop that answered on each row',
            select(2, drop:gsub('Leaping Boots', '')) >= 2, true);
        check('NW19i Begin/End still balanced',  depth.win, 0);
        check('NW19j BeginChild still balanced', depth.child, 0);
        -- Refused, not answered with something close: across 2183 items a
        -- near-miss is noise, not a hedge.
        nu.showDrop('zzzznothing');
        drawn, selects, buttons = {}, {}, {};
        pcall(nu.render);
        check('NW19k an item nothing drops is refused in words',
            table.concat(drawn, ' | '):find('No NM in the drop table drops anything called',
                1, true) ~= nil, true);
        check('NW19l ...and no row is offered', #selects, 0);
        check('NW19m the by-drop mode is a filter button, not only a click target',
            table.concat(buttons, ' | '):find('By drop##dlacnmmodedrop', 1, true) ~= nil, true);

        -- A CLIENT THAT CANNOT NAME ANYTHING YET IS NOT AN ANSWER (ADR 0007).
        -- Item names come from the client's own resources and it answers with
        -- nothing before the player is in the world -- so "no NM drops that"
        -- must not be CACHED off a read that never happened, or the window
        -- keeps saying it long after the client caught up.
        LT._clientName = function() return nil; end
        LT._names = {};            -- a fresh session: nothing resolved yet
        LT._resetIndex();
        nu.showDrop('Leaping Boots');
        drawn = {};
        pcall(nu.render);
        check('NW19n a client that can name nothing answers nothing',
            table.concat(drawn, ' | '):find('No NM in the drop table drops', 1, true) ~= nil, true);
        LT._clientName = function(id) return NAMES[id]; end
        drawn = {};
        pcall(nu.render);          -- the SAME query, nothing reset, nobody retyped
        check('NW19o ...and the miss never latched: the next frame answers properly',
            table.concat(drawn, ' | '):find('Every NM that drops Leaping Boots', 1, true) ~= nil, true);
        st.sel = nil;

        -- ---- the truncation notice is never silent ------------------------
        local savedCap = nu.CAP;
        nu.CAP = 1;
        nu.openName('o');                        -- matches several fixture names
        drawn = {};
        pcall(nu.render);
        check('NW10 a capped list SAYS what it cut',
            table.concat(drawn, ' | '):find('more %-%- narrow the search') ~= nil, true);
        nu.CAP = savedCap;

        -- ---- a missing table degrades to words, never an error ------------
        local realData = require('dlac\\feature\\nmlookup').data;
        require('dlac\\feature\\nmlookup').data = {};
        nu.openArea(5);
        drawn = {};
        local dok = pcall(nu.render);
        check('NW11a an empty table still renders', dok, true);
        check('NW11b ...as a plain warning',
            table.concat(drawn, ' | '):find('missing or empty', 1, true) ~= nil, true);
        require('dlac\\feature\\nmlookup').data = realData;

        -- ---- and it closes cleanly ----------------------------------------
        nu.close();
        check('NW12 close hides it', nu.visible, false);
        begun = 0;
        pcall(nu.render);
        check('NW12b ...and a closed window draws nothing', begun, 0);
    end

    -- EXACTLY ONE DRAW SITE. Two Begin() calls on one window name in a frame
    -- merge both bodies into it -- content twice, ids colliding -- so this is
    -- pinned as SOURCE, not as behaviour: the check above can only see the
    -- window this module draws, never a second site somewhere else calling it.
    do
        local src = io.open('ui/nmui.lua', 'r');
        local body = (src ~= nil) and src:read('*a') or '';
        if src ~= nil then src:close(); end
        check('NW13 nmui begins its window exactly once',
            select(2, body:gsub('imgui%.Begin%(', '')), 1);
        local g = io.open('ui/gearui.lua', 'r');
        local gbody = (g ~= nil) and g:read('*a') or '';
        if g ~= nil then g:close(); end
        check('NW13b ...and gearui renders it from exactly one site',
            select(2, gbody:gsub('nmMod%.render', '')), 1);
        check('NW13c ...which is the only place that requires it for drawing',
            select(2, gbody:gsub("require%('dlac\\\\ui\\\\nmui'%)", '')), 1);
    end

    package.loaded['imgui'] = saved.imgui;
    package.loaded['dlac\\gear\\gearfmt'] = saved.fmt;
    package.loaded['dlac\\data\\nmdata'] = saved.data;
    package.loaded['dlac\\data\\nmdrops'] = saved.drops;
    package.loaded['dlac\\feature\\nmlookup'] = saved.nml;
    package.loaded['dlac\\feature\\nmloot'] = saved.nlt;
    package.loaded['dlac\\feature\\nmtrack'] = saved.ntr;
    package.loaded['dlac\\lib\\cmdqueue'] = saved.cmdq;
    package.loaded['dlac\\ui\\nmui'] = saved.nu;
end)();

-- ---------------------------------------------------------------------------
-- Crafting Gear panel: the Ventures block (2026-07-28). The craft DETAIL view
-- had no render coverage at all -- section 8 only exercises the manifest
-- ladders -- and renderTab wraps renderAutomations in a pcall, so a fresh
-- typo'd upvalue (the silent-nil-global class) would blank the panel in the
-- field and pass every load test. So: stub imgui, re-require automationsui
-- against it, drive the REAL craft view and assert the rows/prices/hovers
-- actually reached the screen.
-- ---------------------------------------------------------------------------
;(function()
    -- craftbar rides along in the save set: the craft view lazily requires it
    -- (the on/off pill, and since 2026-08-03 the skill cell under each glyph),
    -- and earlier sections leave a partial STUB of it in package.loaded. Left
    -- there, the panel's guards would quietly find no craftSkillCell and this
    -- section would prove nothing while passing.
    local saved = { imgui = package.loaded['imgui'], aui = package.loaded['dlac\\ui\\automationsui'],
                    cbar = package.loaded['dlac\\ui\\craftbar'] };
    local log = {};
    local function nop() end
    local IM = {};
    for _, n in ipairs({ 'Text', 'TextWrapped', 'SameLine', 'Spacing', 'Separator', 'Dummy',
        'Image', 'PushItemWidth', 'PopItemWidth', 'NewLine',
        'PushID', 'PopID', 'PushStyleColor', 'PopStyleColor', 'PushStyleVar', 'PopStyleVar',
        'InputText', 'EndCombo', 'Indent', 'Unindent' }) do
        IM[n] = nop;
    end
    -- The craft glyph row wraps each icon in a GROUP so the skill can sit under
    -- it (2026-08-03), and it moves the cursor to center that number. Both are
    -- REAL here rather than no-ops: craftbar guards the cursor calls in a pcall,
    -- so a stub missing them would silently skip the very code this drives.
    local gdepth, curX = 0, 0;
    IM.BeginGroup    = function() gdepth = gdepth + 1; end
    IM.EndGroup      = function() gdepth = gdepth - 1; end
    IM.GetCursorPosX = function() return curX; end
    IM.SetCursorPosX = function(x) curX = x; end
    IM.CalcTextSize  = function(s) return #tostring(s) * 8; end
    IM.TextColored   = function(_, t) log[#log + 1] = tostring(t); end
    IM.SetTooltip    = function(t) log[#log + 1] = tostring(t); end
    IM.Button        = function() return false; end
    IM.Selectable    = function() return false; end
    IM.Checkbox      = function() return false; end
    IM.InputInt      = function() return false; end
    IM.BeginCombo    = function() return false; end
    IM.IsItemHovered = function() return true; end     -- reveal every helpLabel tip
    IM.IsItemClicked = function() return false; end
    IM.GetWindowWidth        = function() return 900; end
    IM.GetContentRegionAvail = function() return 860; end
    IM.GetCursorScreenPos    = function() return 0, 0; end
    IM.GetItemRectMin        = function() return 0, 0; end
    IM.GetItemRectMax        = function() return 20, 10; end
    IM.GetWindowDrawList     = function() return { AddLine = nop }; end
    IM.GetColorU32           = function() return 0xFFFFFFFF; end

    -- Just enough catalog for the Ventures column. A directory that does not
    -- exist keeps autoPath() non-nil (the render gate) while the manifest read
    -- fails harmlessly inside the module's own pcalls. The WRITE is stubbed out
    -- below rather than trusted to fail: rendering a stale-fmtver manifest
    -- triggers a self-healing rescan, and on a POSIX runner (the WSL lua5.4 CI
    -- parity run) this backslash path is a legal FILENAME -- the first version
    -- of this test dropped a literal `.\tests\__no_such_dir__\autogear.lua` in
    -- the repo root. A test may not write outside its own fixtures.
    local TMP = '.\\tests\\__no_such_dir__\\';
    local realOpen = io.open;
    io.open = function(p, mode)                        -- luacheck: ignore
        if type(mode) == 'string' and mode:find('[wa+]') then return nil; end
        return realOpen(p, mode);
    end;
    local CAT = {
        { Name = 'Craftkeepers Ring',    Id = 28585, Level = 1, Slot = 'Ring', Type = 'Ring',
          Jobs = { 'All' }, Stats = { SynthMaterialLoss = 1 } },
        { Name = 'Artificers Ring',      Id = 28587, Level = 1, Slot = 'Ring', Type = 'Ring',
          Jobs = { 'All' }, Stats = { SynthSuccessRate = 1 } },
        { Name = 'Craftmasters Ring',    Id = 28586, Level = 1, Slot = 'Ring', Type = 'Ring',
          Jobs = { 'All' }, Stats = { SynthHQRate = 1 } },
        { Name = 'Craftmasters Ring +1', Id = 26171, Level = 1, Slot = 'Ring', Type = 'Ring',
          Jobs = { 'All' }, Stats = { SynthHQRate = 2 } },
        { Name = 'Midrass Helm +1',      Id = 27000, Level = 1, Slot = 'Head', Type = 'Head',
          Jobs = { 'All' }, Stats = { SynthSkillGain = 3 } },
    };
    local ownedIds = { [28586] = 1 };                  -- ONLY Craftmaster's Ring
    local deps = {
        dataDir      = function() return TMP; end,
        charBase     = function() return TMP; end,
        lookupByName = function(n) for _, r in ipairs(CAT) do if r.Name == n then return r; end end return nil; end,
        lookupById   = function(id) for _, r in ipairs(CAT) do if r.Id == id then return r; end end return nil; end,
        ownedCounts  = function() return ownedIds; end,
        ownedList    = function()
            local o = {};
            for _, r in ipairs(CAT) do if (ownedIds[r.Id] or 0) > 0 then o[#o + 1] = r; end end
            return o;
        end,
        allEquipList = function() return CAT; end,
        haveInBags   = function() return true; end,
        playerJob    = function() return 'WHM'; end,
        renderIcon   = nop,
        itemTooltip  = nop,
    };

    package.loaded['imgui'] = IM;
    package.loaded['dlac\\ui\\automationsui'] = nil;
    package.loaded['dlac\\ui\\craftbar'] = nil;        -- rebuilt against IM by the view's own require
    local ok, aui = pcall(require, 'dlac\\ui\\automationsui');
    check('CV0 automationsui re-requires against a stub imgui', ok and type(aui) == 'table', true);
    if ok and type(aui) == 'table' then
        aui.init(deps);
        aui.openDetail('craft');
        local rok = pcall(aui.renderTab, 'WHM', 99);
        check('CV1 the Crafting Gear detail view renders', rok, true);
        local text = table.concat(log, '\n');
        local function said(s) return text:find(s, 1, true) ~= nil; end
        -- The view got all the way to the third column (renderTab swallows
        -- errors, so reaching the LAST row is the only honest liveness proof).
        check('CV2 the matrix headers render', said('Torques') and said('Rings') and said('Universals'), true);
        check('CV3 the Ventures section renders', said('Ventures'), true);
        for _, n in ipairs({ 'Craftkeepers Ring', 'Artificers Ring', 'Craftmasters Ring',
                             'Midrass Helm +1', 'Craftmasters Ring +1' }) do
            check('CV4 Ventures row: ' .. n, said(n), true);
        end
        -- Prices are the whole point of the block -- a row without its tag is
        -- an item the player cannot find.
        check('CV5 the 1,000-point rows are priced', said('1,000 pts'), true);
        check('CV6 Craftmaster\'s Ring is priced',   said('2,000 pts'), true);
        check('CV7 Midras\'s Helm +1 is priced',     said('3,000 pts'), true);
        check('CV8 the +1 reads as a synergy upgrade', said('synergy'), true);
        -- The hovers: where you buy them, and what the furnace wants.
        check('CV9 the Ventures hover names Populox', said('Populox, Upper Jeuno (I-11)'), true);
        check('CV10 the +1 hover names the token cost', said('3x Guild Token'), true);
        -- The column headers carry the Artisan's upgrade note, and the Rings
        -- header is the Torque text re-worded (the gsub must not leak "Torque").
        check('CV11 the Torques header explains its +1', said('Artisan\'s Torque +1: the Synergy furnace'), true);
        check('CV12 the Rings header is re-worded, not copied', said('Artisan\'s Ring +1: the Synergy furnace'), true);
        -- Coverage light: owning a Populox ring is owning craft gear. Before
        -- 2026-07-28 this read "nothing applicable" while the ladders were
        -- already equipping the ring.
        local function craftTxt()
            for _, r in ipairs(aui.listRows() or {}) do
                if r.key == 'craft' then return r.txt; end
            end
            return nil;
        end
        check('CV13 a Craftmaster\'s-only character reads as owning craft gear',
            craftTxt(), 'basic craft gear');
        ownedIds = {};
        check('CV14 ...and an empty bag still reads nothing applicable',
            craftTxt(), 'nothing applicable');

        -- The skill under each glyph (2026-08-03) reached THIS surface too, and
        -- through craftbar's shared cell -- the wording below is written in
        -- craftbar and nowhere else, so seeing it here proves the wiring rather
        -- than a second copy of the feature. (Headless there is no AshitaCore to
        -- read a skill from, so every craft takes the unreadable branch; the
        -- COLOUR rule itself is asserted where it lives, section 7d.)
        check('CV15 the craft glyphs carry a skill label',
              said('Skill not readable yet'), true);
        check('CV16 ...and the glyph row closed every group it opened', gdepth, 0);
    end
    io.open = realOpen;
    package.loaded['imgui'] = saved.imgui;
    package.loaded['dlac\\ui\\automationsui'] = saved.aui;
    package.loaded['dlac\\ui\\craftbar'] = saved.cbar;
end)();

-- ---------------------------------------------------------------------------
-- HP. Gear Helpers LIST view: the four idle hobbies answer Status with the
--     SHARED on/off pill, everything else keeps its status sentence (Henrik
--     2026-07-28). The list view had no render coverage at all -- renderTab
--     pcalls renderAutomations, so a nil-global here blanks the whole tab in the
--     field and passes every load test. Drive the real render against a stub
--     imgui and assert: which rows got a pill, that its ON state follows the
--     ARMED hobby (not the row's own coverage), that the coverage line survived
--     into the hover, and that a click reaches idleexcl.setOn.
-- ---------------------------------------------------------------------------
;(function()
    local saved = {
        imgui = package.loaded['imgui'], aui = package.loaded['dlac\\ui\\automationsui'],
        cb = package.loaded['dlac\\ui\\craftbar'], ie = package.loaded['dlac\\feature\\idleexcl'],
    };
    local log, pills, setOnLog = {}, {}, {};
    local function nop() end
    local IM = {};
    for _, n in ipairs({ 'Text', 'TextWrapped', 'SameLine', 'Spacing', 'Separator', 'Dummy',
        'Image', 'PushItemWidth', 'PopItemWidth', 'BeginGroup', 'EndGroup', 'NewLine',
        'PushID', 'PopID', 'PushStyleColor', 'PopStyleColor', 'PushStyleVar', 'PopStyleVar',
        'InputText', 'EndCombo', 'Indent', 'Unindent', 'InvisibleButton' }) do
        IM[n] = nop;
    end
    IM.TextColored   = function(_, t) log[#log + 1] = tostring(t); end
    IM.SetTooltip    = function(t) log[#log + 1] = tostring(t); end
    IM.Button        = function() return false; end
    IM.Checkbox      = function() return false; end
    IM.BeginCombo    = function() return false; end
    IM.CollapsingHeader = function() return true; end   -- every section OPEN
    IM.IsItemHovered = function() return false; end
    IM.IsItemClicked = function() return false; end
    IM.GetWindowWidth        = function() return 900; end
    IM.GetContentRegionAvail = function() return 860; end
    IM.GetCursorScreenPos    = function() return 0, 0; end
    IM.GetWindowDrawList     = function() return { AddLine = nop, AddRect = nop,
                                                   AddRectFilled = nop, AddCircleFilled = nop }; end
    IM.GetColorU32           = function() return 0xFFFFFFFF; end
    -- Selectable records the WIDTH it was asked for: the pill rows must end
    -- their click target before the switch (the overlap rule in autoRow).
    local selW = {};
    IM.Selectable = function(_, _, _, size)
        selW[#selW + 1] = (type(size) == 'table') and size[1] or nil;
        return false;
    end

    -- The pill: record every call, and "click" whichever id the test wants.
    local clickId = nil;
    package.loaded['dlac\\ui\\craftbar'] = {
        onOffSwitch = function(on, id, tipOn, tipOff)
            pills[id] = { on = on, tipOn = tostring(tipOn), tipOff = tostring(tipOff) };
            return id == clickId;
        end,
    };
    local activeStub = nil;
    package.loaded['dlac\\feature\\idleexcl'] = {
        getActive = function() return activeStub; end,
        setOn     = function(k, v) setOnLog[#setOnLog + 1] = tostring(k) .. '=' .. tostring(v); return false; end,
    };

    local TMP = '.\\tests\\__no_such_dir__\\';
    local realOpen = io.open;
    io.open = function(p, mode)                        -- luacheck: ignore
        if type(mode) == 'string' and mode:find('[wa+]') then return nil; end
        return realOpen(p, mode);
    end;
    local deps = {
        dataDir      = function() return TMP; end,
        charBase     = function() return TMP; end,
        lookupByName = function() return nil; end,
        lookupById   = function() return nil; end,
        ownedCounts  = function() return {}; end,
        ownedList    = function() return {}; end,
        allEquipList = function() return {}; end,
        haveInBags   = function() return true; end,
        playerJob    = function() return 'WHM'; end,
        renderIcon   = nop,
        itemTooltip  = nop,
        ui           = {},
    };

    package.loaded['imgui'] = IM;
    package.loaded['dlac\\ui\\automationsui'] = nil;
    local ok, aui = pcall(require, 'dlac\\ui\\automationsui');
    check('HP0 automationsui re-requires for the list view', ok and type(aui) == 'table', true);
    if ok and type(aui) == 'table' then
        aui.init(deps);
        aui.openDetail(nil);                            -- the LIST view
        local rok = pcall(aui.renderTab, 'WHM', 99);
        check('HP1 the Gear Helpers list renders', rok, true);
        -- Exactly the four idle hobbies get a switch...
        for _, k in ipairs({ 'craft', 'helm', 'fish', 'choco' }) do
            check('HP2 ' .. k .. ' Status is a pill', pills['autorow_' .. k] ~= nil, true);
        end
        -- ...and nothing else does (the three "don't touch" rows + the ammo /
        -- MaxMP rules keep their status sentence).
        for _, k in ipairs({ 'iridescence', 'obi', 'oneiros', 'ammo', 'maxmp', 'restock' }) do
            check('HP3 ' .. k .. ' Status is NOT a pill', pills['autorow_' .. k], nil);
        end
        check('HP4 nothing armed -> every pill reads off',
            (pills['autorow_craft'].on == false) and (pills['autorow_fish'].on == false), true);
        -- The status sentence the pills replaced still reaches the screen on the
        -- untouched rows.
        local text = table.concat(log, '\n');
        check('HP5 the untouched rows still print a status',
            text:find('Elemental Staff', 1, true) ~= nil, true);
        -- ...and the hobby rows' coverage moved into the hover, not the bin.
        check('HP6 the coverage line rides the pill hover',
            pills['autorow_craft'].tipOff:find('Your gear:', 1, true) ~= nil, true);
        check('HP7 the off hover says what turning it on WEARS',
            pills['autorow_fish'].tipOff:find('fishing kit', 1, true) ~= nil, true);
        -- The click target stops short of the Status column on a pill row (570),
        -- and stays full-width (0) on the others.
        local narrow, full = 0, 0;
        for _, w in ipairs(selW) do
            if w == 570 then narrow = narrow + 1; elseif w == 0 then full = full + 1; end
        end
        check('HP8 four rows shorten their click target', narrow, 4);
        check('HP9 the other rows keep the full-width one', full > 0, true);

        -- ARMED: the pill follows idleexcl, and the other three say who blocks.
        log, pills, selW = {}, {}, {};
        activeStub = { key = 'helm', name = 'HELM' };
        pcall(aui.renderTab, 'WHM', 99);
        check('HP10 the armed hobby reads ON',  pills['autorow_helm'].on, true);
        check('HP11 the others read off',       pills['autorow_craft'].on, false);
        check('HP12 the armed hover offers OFF',
            pills['autorow_helm'].tipOn:find('Click to turn off', 1, true) ~= nil, true);
        check('HP13 a blocked hover NAMES the blocker',
            pills['autorow_craft'].tipOff:find('HELM is on', 1, true) ~= nil, true);
        check('HP14 ...and says only one at a time',
            pills['autorow_craft'].tipOff:find('only one hobby at a time', 1, true) ~= nil, true);

        -- A click on an off pill asks idleexcl to arm THAT hobby (the guard --
        -- and the refusal -- stay inside the watcher; the row never bypasses it).
        log, pills = {}, {};
        clickId, activeStub = 'autorow_choco', nil;
        pcall(aui.renderTab, 'WHM', 99);
        check('HP15 clicking an off pill arms that hobby', setOnLog[#setOnLog], 'choco=true');
        -- ...and a click on the ARMED one turns it off.
        setOnLog = {};
        clickId, activeStub = 'autorow_helm', { key = 'helm', name = 'HELM' };
        pcall(aui.renderTab, 'WHM', 99);
        check('HP16 clicking the armed pill turns it off', setOnLog[#setOnLog], 'helm=false');

        -- AscensionXI's MaxMP row (2026-10-15): under that pack's features the
        -- panel opens all the way down, and a Battle rule the pack still hides
        -- lands on the list instead of a blank detail.
        local gate = require('dlac\\lib\\featuregate');
        local keptFeatures = gate._packFeatures;
        gate._packFeatures = dofile('servers/ascensionxi/features.lua');
        IM.BeginChild = function() return true; end
        IM.EndChild = nop;
        clickId, activeStub, log = nil, nil, {};
        aui.openDetail('maxmp');
        pcall(aui.renderTab, 'WHM', 99);
        check('HP17 AXI opens the MaxMP panel',
            table.concat(log, '\n'):find('Ear/ring positions follow the idle set', 1, true) ~= nil, true);
        log = {};
        aui.openDetail('oneiros');
        pcall(aui.renderTab, 'WHM', 99);
        check('HP18 ...while a rule AXI hides lands on the list',
            table.concat(log, '\n'):find('It never acts for you', 1, true) ~= nil, true);
        local opened = false;
        aui.registerHelper({ key = 'autoacc', panel = function() opened = true; end });
        aui.openDetail('autoacc');
        pcall(aui.renderTab, 'WAR', 75);
        check('HP19 AXI can open its registered AutoAcc editor', opened, true);
        table.remove(aui.extraHelpers());
        IM.BeginChild, IM.EndChild = nil, nil;
        gate._packFeatures = keptFeatures;
        aui.openDetail(nil);
    end
    io.open = realOpen;
    package.loaded['imgui'] = saved.imgui;
    package.loaded['dlac\\ui\\automationsui'] = saved.aui;
    package.loaded['dlac\\ui\\craftbar'] = saved.cb;
    package.loaded['dlac\\feature\\idleexcl'] = saved.ie;
end)();

-- ---------------------------------------------------------------------------
-- Job Helpers tab (issue #137): tab appears once a module loads, to the right of
-- Gear Helpers; the real BST skeleton loads through the loader; the tab + the
-- selected module's Panel render with a BALANCED imgui stack (the crash class the
-- floatgear block guards -- a module's Panel must not corrupt ImGui's stacks).
-- ---------------------------------------------------------------------------
;(function()
    local saved = {
        imgui = package.loaded['imgui'],
        jh    = package.loaded['dlac\\feature\\jobhelpers'],
        jhui  = package.loaded['dlac\\ui\\jobhelpersui'],
        cb    = package.loaded['dlac\\ui\\craftbar'],
    };

    local depth = { var = 0, col = 0, win = 0, child = 0, combo = 0 };
    local function nop() end
    local IM = {};
    for _, n in ipairs({ 'SetNextWindowPos', 'SetNextWindowSize', 'Separator', 'Text',
        'TextColored', 'TextWrapped', 'TextDisabled', 'SameLine', 'Dummy', 'Spacing',
        'Indent', 'Unindent', 'PushID', 'PopID', 'SetTooltip', 'PushItemWidth',
        'PopItemWidth', 'InvisibleButton', 'SetCursorScreenPos' }) do
        IM[n] = nop;
    end
    IM.PushStyleVar   = function() depth.var = depth.var + 1; end
    IM.PopStyleVar    = function(n) depth.var = depth.var - (tonumber(n) or 1); end
    IM.PushStyleColor = function() depth.col = depth.col + 1; end
    IM.PopStyleColor  = function(n) depth.col = depth.col - (tonumber(n) or 1); end
    IM.Begin      = function() depth.win = depth.win + 1; return true; end
    IM['End']     = function() depth.win = depth.win - 1; end
    IM.BeginChild = function() depth.child = depth.child + 1; return true; end
    IM.EndChild   = function() depth.child = depth.child - 1; end
    IM.CollapsingHeader = function() return true; end        -- sections open so rows draw
    -- Selectables are RECORDED, and click either EVERYTHING (the default: the
    -- module row selects, so its Panel draws) or exactly one id -- which is how
    -- the Resummon jug picker's rows (issue #141) are driven precisely. By then
    -- jobhelpersui already holds the selected module, so pinning the click to a
    -- combo row does not un-select the Panel.
    -- selPick matches from POSITION 1, not anywhere: the jug list holds both
    -- 'Carrot Broth' and 'L. Carrot Broth', so an unanchored substring would click
    -- the wrong row and quietly assert the wrong thing.
    local selectables, selPick = {}, nil;
    IM.Selectable = function(label)
        selectables[#selectables + 1] = tostring(label);
        if selPick == nil then return true; end
        return type(label) == 'string' and label:find(selPick, 1, true) == 1;
    end
    -- The jug picker is a combo; its Begin/End pair joins the balance assertions
    -- (an unbalanced combo corrupts ImGui exactly like an unbalanced child).
    IM.BeginCombo = function() depth.combo = depth.combo + 1; return true; end
    IM.EndCombo   = function() depth.combo = depth.combo - 1; end
    for _, n in ipairs({ 'Button', 'IsItemHovered', 'IsItemClicked', 'IsItemActive' }) do
        IM[n] = function() return false; end
    end
    -- Buttons are RECORDED (and one can be clicked by id): the BST Panel's Fight
    -- switch (issue #139) is three of them, drawn inside jobhelpersui's render
    -- pcall -- a typo there would blank the switch in-game and pass a load test.
    local buttons, clickId = {}, nil;
    IM.Button = function(label)
        buttons[#buttons + 1] = tostring(label);
        return clickId ~= nil and type(label) == 'string' and label:find(clickId, 1, true) ~= nil;
    end
    -- The Reward rule's two controls (issue #140) are recorded the same way: a
    -- Checkbox (the rule switch) and a SliderFloat (the pet-HP% threshold), both
    -- drivable by id so the click/drag is proven to reach the setter and not
    -- just to draw.
    local checks, sliders, tickId, dragId, dragTo = {}, {}, nil, nil, 0;
    IM.Checkbox = function(label, t)
        checks[#checks + 1] = tostring(label);
        if tickId ~= nil and type(label) == 'string' and label:find(tickId, 1, true) ~= nil then
            if type(t) == 'table' then t[1] = not t[1]; end
            return true;
        end
        return false;
    end
    IM.SliderFloat = function(label, t)
        sliders[#sliders + 1] = tostring(label);
        if dragId ~= nil and type(label) == 'string' and label:find(dragId, 1, true) ~= nil then
            if type(t) == 'table' then t[1] = dragTo; end
            return true;
        end
        return false;
    end
    -- The kit's text field (panelkit.input -- the Summon key, 2026-07-30). It is
    -- HERE and not merely guarded away because the whole point of this suite is
    -- that a Panel's real render runs: a binding this stub does not carry is a
    -- widget whose code path never executes, and an unknown Lua name is a silent
    -- nil global that no load test can catch (ADR 0019's lesson). `typeId` types
    -- into a field and commits it, the way Enter would.
    -- `typeId` fills the field's buffer the way typing does; `typeEnter` is the
    -- separate act of pressing Enter, so the Enter path and the Set-button path
    -- can each be proven alone.
    local inputs, typeId, typeText, typeEnter = {}, nil, '', false;
    IM.InputText = function(label, t)
        inputs[#inputs + 1] = tostring(label);
        if typeId ~= nil and type(label) == 'string' and label:find(typeId, 1, true) ~= nil then
            if type(t) == 'table' then t[1] = typeText; end
            return typeEnter == true;
        end
        return false;
    end
    IM.GetCursorScreenPos    = function() return 0, 0; end
    IM.GetContentRegionAvail = function() return 400, 400; end
    IM.GetWindowDrawList = function()
        return { AddCircleFilled = nop, AddRectFilled = nop, AddRect = nop, AddLine = nop };
    end

    package.loaded['imgui'] = IM;
    package.loaded['dlac\\feature\\jobhelpers'] = nil;   -- re-require against the stub
    package.loaded['dlac\\ui\\jobhelpersui']    = nil;
    package.loaded['dlac\\ui\\craftbar']        = nil;

    local jhok, jhui = pcall(require, 'dlac\\ui\\jobhelpersui');
    check('S320 jobhelpersui re-requires against a stub imgui', jhok and type(jhui.renderTab), 'function');
    if jhok then
        local jh = require('dlac\\feature\\jobhelpers');
        jh.modules = {};

        -- zero modules: maybeRegister is a no-op and the tab stays absent.
        check('S321 maybeRegister no-ops with zero modules', jhui.maybeRegister(host), false);
        check('S322 tab still absent', host.get('jobhelpers') == nil, true);

        -- load the REAL BST module through the loader (proves the drop-in path).
        -- The layout is jobhelpers\<job>\<module>\ (Henrik's ruling 2026-07-29),
        -- so the require seam needs the job folder seeded, as M.load does live.
        jh._jobOf = { ['bst-helper'] = 'bst' };
        jh.loadAll({ names = { 'bst-helper' }, loadModule = jh._requireModule });
        check('S323 the BST module loads as one module', jh.count(), 1);
        check('S324 identity is the MODULE folder name', jh.list()[1].id, 'bst-helper');
        check('S325 its display label', jh.list()[1].label, 'BST Helper');
        check('S326 it declares BST', table.concat(jh.list()[1].jobs, ','), 'BST');

        -- now the tab registers, to the RIGHT of Gear Helpers.
        jhui.init({});
        check('S327 maybeRegister now registers the tab', jhui.maybeRegister(host), true);
        check('S328 Job Helpers tab now present', host.get('jobhelpers') ~= nil, true);
        local labels2 = {};
        for _, name in ipairs({ 'equipped', 'sets', 'triggers', 'automations', 'groups', 'jobhelpers' }) do
            local m = host.get(name);
            if m ~= nil and type(m.tabs) == 'table' then
                for _, t in ipairs(m.tabs) do labels2[#labels2 + 1] = t.label; end
            end
        end
        check('S329 tab count is now 6', #labels2, 6);
        check('S330 Job Helpers sits right of Gear Helpers', labels2[6], 'Job Helpers');

        -- render the tab (sections + rows + the selected module's Panel) and prove
        -- the imgui stack came back balanced. gData/AshitaCore are the smoke stubs
        -- (GetPlayer -> nil), so the activity predicate reads unknown -> active.
        local function balanced(tag)
            check(tag .. ': style VAR stack balanced',   depth.var, 0);
            check(tag .. ': style COLOR stack balanced', depth.col, 0);
            check(tag .. ': Begin/End balanced',         depth.win, 0);
            check(tag .. ': BeginChild/EndChild balanced', depth.child, 0);
            check(tag .. ': BeginCombo/EndCombo balanced', depth.combo, 0);
        end
        local rok, rerr = pcall(jhui.renderTab, 'BST', 99);
        check('S331 tab render runs against the stub', rok, true);
        if not rok then print('   jobhelpers render error: ' .. tostring(rerr)); end
        balanced('S332 tab + BST Panel');

        -- the BST Panel's three-way Fight switch actually reaches the screen
        -- (issue #139), and a click on one of its ways reaches the setter.
        local drawn = table.concat(buttons, '|');
        -- Widget ids are the PANEL KIT's now (`<group>_<value>`, ui\panelkit.choice)
        -- rather than each Panel's own hand-rolled composition -- one scheme for
        -- every module's exclusive choices.
        check('S336 the Fight switch draws its three ways',
              drawn:find('Off##bstfight_bst-helper_off', 1, true) ~= nil
              and drawn:find('When I attack##bstfight_bst-helper_attack', 1, true) ~= nil
              and drawn:find('Follow my target##bstfight_bst-helper_follow', 1, true) ~= nil, true);
        check('S337 the Reward button is still there beside it',
              drawn:find('Reward now##bstreward_bst', 1, true) ~= nil, true);
        local fightOk, fight = pcall(require, 'dlac\\jobhelpers\\bst\\bst-helper\\fight');
        check('S338 the Fight core loads as a module-folder sibling', fightOk and type(fight), 'table');
        if fightOk then
            local realSet, setLog = fight.setMode, {};
            fight.setMode = function(m) setLog[#setLog + 1] = m; return true; end
            clickId = 'bstfight_bst-helper_follow';
            pcall(jhui.renderTab, 'BST', 99);
            clickId = nil;
            check('S339 clicking a way sets that mode', setLog[#setLog], 'follow');
            fight.setMode = realSet;
        end

        -- the Reward RULE's two controls actually reach the screen (issue #140),
        -- and a tick / a drag reaches its setter. Same reasoning as S336-S339:
        -- the Panel draws inside a render pcall, so a typo here would silently
        -- blank the switch in-game and still pass every load test.
        check('S340 the Reward rule switch draws',
              table.concat(checks, '|'):find('bstrewardauto_bst', 1, true) ~= nil, true);
        check('S341 the pet-HP threshold slider draws beside it',
              table.concat(sliders, '|'):find('bstrewardthr_bst', 1, true) ~= nil, true);
        local rwOk, reward = pcall(require, 'dlac\\jobhelpers\\bst\\bst-helper\\reward');
        check('S342 the Reward rule loads as a module-folder sibling', rwOk and type(reward), 'table');
        if rwOk then
            local realArm, realThr = reward.setArmed, reward.setThreshold;
            local armLog, thrLog = {}, {};
            reward.setArmed     = function(v) armLog[#armLog + 1] = v; return true; end
            reward.setThreshold = function(v) thrLog[#thrLog + 1] = v; return true; end
            tickId = 'bstrewardauto_bst';
            pcall(jhui.renderTab, 'BST', 99);
            tickId = nil;
            check('S343 ticking the switch reaches the setter', armLog[#armLog], true);
            dragId, dragTo = 'bstrewardthr_bst', 35;
            pcall(jhui.renderTab, 'BST', 99);
            dragId = nil;
            check('S344 dragging the slider reaches the setter', thrLog[#thrLog], 35);
            reward.setArmed, reward.setThreshold = realArm, realThr;
        end

        -- the RESUMMON section's four controls (issue #141) reach the screen,
        -- and each one's click/tick reaches its setter. Same reasoning as
        -- S336-S344: the Panel draws inside a render pcall, so a typo here
        -- would silently blank the section in-game and pass every load test.
        buttons, checks, selectables = {}, {}, {};
        pcall(jhui.renderTab, 'BST', 99);
        local rdrawn, cdrawn = table.concat(buttons, '|'), table.concat(checks, '|');
        check('S345 the Resummon rule switch draws',
              cdrawn:find('bstresumauto_bst', 1, true) ~= nil, true);
        check('S346 the binary method choice draws BOTH ways',
              rdrawn:find('Call Beast##bstresum_bst-helper_call', 1, true) ~= nil
              and rdrawn:find('Bestial Loyalty##bstresum_bst-helper_loyalty', 1, true) ~= nil, true);
        check('S347 the cooldown-fallback checkbox draws beside them',
              cdrawn:find('bstresumfb_bst', 1, true) ~= nil, true);
        check('S348 the jug picker draws its combo',
              table.concat(selectables, '|'):find('bstresumjug', 1, true) ~= nil
              or table.concat(selectables, '|'):find('None', 1, true) ~= nil, true);
        local rsOk, resummon = pcall(require, 'dlac\\jobhelpers\\bst\\bst-helper\\resummon');
        check('S349 the Resummon rule loads as a module-folder sibling', rsOk and type(resummon), 'table');
        if rsOk then
            local realA, realM, realF, realJ =
                resummon.setArmed, resummon.setMethod, resummon.setFallback, resummon.setJug;
            local aLog, mLog, fLog, jLog = {}, {}, {}, {};
            resummon.setArmed    = function(v) aLog[#aLog + 1] = v; return true; end
            resummon.setMethod   = function(v) mLog[#mLog + 1] = v; return true; end
            resummon.setFallback = function(v) fLog[#fLog + 1] = v; return true; end
            resummon.setJug      = function(v) jLog[#jLog + 1] = v; return true; end

            tickId = 'bstresumauto_bst';
            pcall(jhui.renderTab, 'BST', 99);
            tickId = nil;
            check('S350 ticking the Resummon switch reaches the setter', aLog[#aLog], true);

            clickId = 'bstresum_bst-helper_loyalty';
            pcall(jhui.renderTab, 'BST', 99);
            clickId = nil;
            check('S351 clicking a method sets it', mLog[#mLog], 'loyalty');

            tickId = 'bstresumfb_bst';
            pcall(jhui.renderTab, 'BST', 99);
            tickId = nil;
            check('S352 ticking the fallback checkbox reaches the setter', #fLog >= 1, true);

            -- one picker row, driven precisely: the label carries the jug, its
            -- level and the pet it calls, and clicking it stores the JUG NAME
            -- (never the label) -- that name is what the claim and the config
            -- both carry.
            jLog, selectables = {}, {};
            local jugsOk, jugs = pcall(require, 'dlac\\jobhelpers\\bst\\bst-helper\\jugs');
            check('S353 the jug data loads as a module-folder sibling', jugsOk and type(jugs), 'table');
            if jugsOk then
                local rows = jugs.list();
                check('S354 the catalog yields a real jug list', #rows > 0, true);
                if #rows > 0 then
                    -- Pinned by the jug's NAME, not by the kit's row index: the
                    -- harness matches ids as substrings, and '..._1' is also a
                    -- substring of '..._1x' -- so an index would click the last
                    -- row that happens to share the prefix.
                    selPick = rows[1].name;
                    pcall(jhui.renderTab, 'BST', 99);
                    selPick = nil;
                    check('S355 clicking a jug row stores the JUG NAME', jLog[#jLog], rows[1].name);
                    check('S356 ...and the row it drew names the pet it calls', (function()
                        local all = table.concat(selectables, '|');
                        if rows[1].pet == nil then return true; end       -- unmapped: nothing to claim
                        return all:find(rows[1].pet, 1, true) ~= nil;
                    end)(), true);
                end
            end
            balanced('S357 tab + BST Panel with Resummon');

            -- --- the Summon section (2026-07-30): the CHR set, its one
            -- exception, the bindable key and the button. Rendered REAL, because
            -- a nil global in a Panel is invisible to every other suite.
            buttons, checks, selectables, inputs = {}, {}, {}, {};
            pcall(jhui.renderTab, 'BST', 99);
            check('S357a the Summon set picker draws',
                  table.concat(selectables, '|'):find('None', 1, true) ~= nil, true);
            check('S357b the weapon-slot exception draws',
                  table.concat(checks, '|'):find('bstsummonwep_bst', 1, true) ~= nil, true);
            check('S357c the key field draws',
                  table.concat(inputs, '|'):find('bstsummonkey_bst', 1, true) ~= nil, true);
            check('S357d the Summon now button draws beside it',
                  table.concat(buttons, '|'):find('Summon now', 1, true) ~= nil, true);

            local realW, realK, realN =
                resummon.setWeapons, resummon.setKey, resummon.summonNow;
            local wLog, kLog, nLog = {}, {}, 0;
            resummon.setWeapons = function(v) wLog[#wLog + 1] = v; return true; end
            resummon.setKey     = function(v) kLog[#kLog + 1] = v; return true; end
            resummon.summonNow  = function() nLog = nLog + 1; return true; end

            tickId = 'bstsummonwep_bst';
            pcall(jhui.renderTab, 'BST', 99);
            tickId = nil;
            check('S357e ticking the weapon exception reaches the setter', wLog[#wLog], true);

            -- Enter-to-commit needs the flag GLOBAL a real Ashita binding
            -- carries; the kit nil-checks it and falls back to the Set button
            -- alone (hard rule 2). Both paths are driven here, because "the
            -- binding has no flags" is a live install, not a hypothetical.
            -- Enter-to-commit needs the flag GLOBAL a real Ashita binding
            -- carries; the kit nil-checks it and falls back to the Set button
            -- alone (hard rule 2). Both paths are driven, because "the binding
            -- has no flags" is a live install, not a hypothetical -- and typing
            -- WITHOUT committing must write nothing, which is what keeps a key
            -- field from claiming '^', then '^f', then '^f3'.
            typeId, typeText, typeEnter = 'bstsummonkey_bst', '^F3', true;
            pcall(jhui.renderTab, 'BST', 99);
            check('S357f0 no flag global: even Enter cannot commit, only the button', #kLog, 0);
            ImGuiInputTextFlags_EnterReturnsTrue = 32;
            pcall(jhui.renderTab, 'BST', 99);
            check('S357f committing with Enter reaches the setter', kLog[#kLog], '^F3');
            ImGuiInputTextFlags_EnterReturnsTrue = nil;

            kLog, typeEnter = {}, false;
            pcall(jhui.renderTab, 'BST', 99);
            check('S357f1 typing without committing writes NOTHING', #kLog, 0);
            clickId = 'bstsummonkey_bst-helperset';
            pcall(jhui.renderTab, 'BST', 99);
            clickId, typeId = nil, nil;
            check('S357f2 ...and the Set button commits what was typed',
                  kLog[#kLog], '^F3');

            clickId = 'bstsummonnow_bst';
            pcall(jhui.renderTab, 'BST', 99);
            clickId = nil;
            check('S357g clicking Summon now reaches the act', nLog >= 1, true);
            balanced('S357h tab + BST Panel with Summon');

            -- --- the dropdown SEARCH: drawn inside the open popup, and it
            -- narrows what the popup offers. Driven on the JUG picker because
            -- that is the list with 33 rows and the one that has to be findable
            -- by the familiar as well as by the broth.
            selectables, inputs = {}, {};
            pcall(jhui.renderTab, 'BST', 99);
            check('S357i the jug popup carries a search box',
                  table.concat(inputs, '|'):find('bstresumjug_bst-helper_search', 1, true) ~= nil, true);
            local allRows = #selectables;
            check('S357j ...and with it empty the whole list is offered', allRows > 5, true);

            selectables = {};
            typeId, typeText, typeEnter = 'bstresumjug_bst-helper_search', 'hare', false;
            pcall(jhui.renderTab, 'BST', 99);
            typeId = nil;
            local hits = table.concat(selectables, '|');
            check('S357k typing narrows the list', #selectables < allRows, true);
            check('S357l ...and finds the jug by the FAMILIAR it calls, not just its own name',
                  hits:find('Hare Familiar', 1, true) ~= nil, true);
            check('S357m ...leaving the broths that call something else out',
                  hits:find('Herbal Broth', 1, true), nil);
            balanced('S357n tab + BST Panel with a filtered jug popup');

            resummon.setWeapons, resummon.setKey, resummon.summonNow = realW, realK, realN;

            resummon.setArmed, resummon.setMethod = realA, realM;
            resummon.setFallback, resummon.setJug = realF, realJ;
        end

        -- the optional row-status hook is actually invoked during a row render.
        local statusCalls = 0;
        jh.modules[1].mod.status = function() statusCalls = statusCalls + 1; end
        pcall(jhui.renderTab, 'BST', 99);
        check('S335 the module row-status hook is called', statusCalls >= 1, true);

        -- a module whose Panel THROWS is contained: the render still returns and the
        -- stack stays balanced (the tab and other rows are unharmed).
        jh.modules[1].mod.panel = function() error('panel boom'); end
        local rok2 = pcall(jhui.renderTab, 'BST', 99);
        check('S333 a throwing Panel does not break the tab render', rok2, true);
        balanced('S334 after a throwing Panel');

        -- --- the WINDOW hook (ADR 0028 amendment 2026-08-04): renderFloats is
        -- the ONE draw site for module floats. Driven synthetically so the
        -- call, the ctx shape, the pill gate and the throw containment are
        -- all pinned here, where a regression is cheapest to see.
        local winCalls, winCtx = 0, nil;
        jh.modules[1].mod.panel  = function() end;          -- back to a sane panel
        jh.modules[1].mod.window = function(c) winCalls = winCalls + 1; winCtx = c; end
        local wok = pcall(jhui.renderFloats);
        check('S358 the window hook is called from the float site', wok and winCalls, 1);
        check('S358a ...with the panel ctx shape (same S, an imgui handle)',
              winCtx ~= nil and winCtx.S == jh.modules[1].S and winCtx.imgui ~= nil, true);
        balanced('S358b after a module float render');

        -- pill OFF: a silenced module draws no window.
        local realEnabled = jh.isEnabled;
        jh.isEnabled = function() return false; end
        pcall(jhui.renderFloats);
        check('S358c a silenced module draws no window', winCalls, 1);
        jh.isEnabled = realEnabled;

        -- a THROWING window hook is blamed once and SILENCED for the session:
        -- the frame survives, and the next frame does not call it again (a
        -- float has no container for a red notice, and a torn Begin/End must
        -- not be handed a second frame to tear another).
        jh.modules[1].mod.window = function() error('window boom'); end
        local fok = pcall(jhui.renderFloats);
        check('S358d a throwing window hook does not break the frame', fok, true);
        balanced('S358e after the throwing window hook');
        local before = winCalls;
        jh.modules[1].mod.window = function() winCalls = winCalls + 1; end
        pcall(jhui.renderFloats);
        check('S358f ...and the hook is silenced for the session', winCalls, before);

        -- clean the shared host so the verdict-time state matches a normal run.
        jh.modules = {};
    end

    package.loaded['imgui'] = saved.imgui;
    package.loaded['dlac\\feature\\jobhelpers'] = saved.jh;
    package.loaded['dlac\\ui\\jobhelpersui']    = saved.jhui;
    package.loaded['dlac\\ui\\craftbar']        = saved.cb;
end)();

-- ---------------------------------------------------------------------------
-- TAB. uihost.selectTab -- the forced tab jump, driven against FOUR bindings.
--
-- Field 2026-07-30 (Henrik), round one: every cross-link that jumps to a tab --
-- the Teleports quick menu's E-Box Restock row, the hobby bars' "open my panel",
-- the restock nudge -- landed on the right PANEL and left the tab bar where it
-- was: "in the gear helper tab it directs me to the correct menu, but when I open
-- the GUI I am still on the job helpers tab". The old one-shot handed the
-- selection flag to exactly ONE pass and forgot; ImGui applies a forced selection
-- at the NEXT frame's TabBarLayout, so there was never anything to observe and an
-- ignored flag looked exactly like an honoured one (hard rule 12).
--
-- Round two, with the hold in place, printed the give-up line: THIS BUILD'S IMGUI
-- BINDING IGNORES THE FLAG, in both argument shapes. So the host stops asking and
-- takes the selection -- rung 3, the REBUILD: a tab bar ImGui has never seen has
-- no selection and adopts the FIRST tab submitted to it, so the bar's ID gets a
-- new generation (`host.tabBarId`, which gearui must ask for) and the wanted tab
-- is submitted first until it opens.
--
-- The stub models real ImGui, all of it: a bar is identified by the ID passed to
-- BeginTabBar; an unseen ID resets the selection; a flag sets a pending selection
-- that lands at the NEXT layout; and a bar with nothing selected adopts the tab
-- submitted at index 0. Four bindings, since nothing on disk proves which one any
-- given Ashita ships:
--   TABLE   -- honours (label, {p_open}, flags); rejects a non-table p_open
--   NILP    -- honours (label, nil, flags), the SDK header's own signature
--   BLIND   -- takes anything, ignores flags entirely  <- THIS INSTALL
--   DEADBAR -- flag-blind AND never adopts a first tab: the paranoid case, where
--              even the rebuild fails and the only honest move is to say so
-- Every binding returns a TRUTHY 1 rather than `true` for an open tab: the old
-- code tested `== true`, which would have skipped the content AND EndTabItem on
-- the one pass that mattered -- an unbalanced tab item tearing the very bar it
-- was steering. `unclosed` pins that.
-- ---------------------------------------------------------------------------
;(function()
    local saved = { imgui = package.loaded['imgui'],
                    host  = package.loaded['dlac\\ui\\uihost'],
                    fmt   = package.loaded['dlac\\chatfmt'] };
    local SETSEL = 2;        -- ImGuiTabItemFlags_SetSelected (plugins\sdk\imgui.h)
    local said   = {};       -- chat lines the host emitted

    -- One fake ImGui + one fake tab bar. `mode` picks which binding it pretends
    -- to be. S.layout() is what BeginTabBar does at the top of a frame.
    local function fakeImgui(mode)
        -- `unclosed` is ImGui's real invariant, not a counter of our own calls: a
        -- tab item that OPENED must be ended, whatever the caller thought the
        -- return value meant. This is what catches `o == true` dropping a truthy 1.
        local S = { barId = false, selected = nil, pending = nil, order = {},
                    unclosed = 0, adopts = (mode ~= 'DEADBAR') };
        -- What BeginTabBar does at the top of a frame, given the ID gearui passes.
        S.layout = function(id)
            if id ~= S.barId then
                S.barId, S.selected, S.pending = id, nil, nil;   -- a bar never seen
            elseif S.pending ~= nil then
                S.selected, S.pending = S.pending, nil;          -- a flag honoured
            elseif S.selected == nil and S.adopts then
                S.selected = S.order[1];                         -- nothing selected: tab 0
            end
            S.order = {};
        end
        S.imgui = {
            EndTabItem = function() S.unclosed = S.unclosed - 1; end,
            BeginTabItem = function(label, a, b)
                local flags = 0;
                if mode == 'TABLE' then
                    if a ~= nil and type(a) ~= 'table' then error('p_open must be a table'); end
                    if b ~= nil then flags = b; end
                elseif mode == 'NILP' then
                    if type(a) == 'table' then error('p_open must be a pointer'); end
                    if b ~= nil then flags = b; end
                end                       -- BLIND / DEADBAR: never look at a flag
                S.order[#S.order + 1] = label;                   -- submitted
                if flags == SETSEL and S.selected ~= label then S.pending = label; end
                if S.selected == label then
                    S.unclosed = S.unclosed + 1;
                    return 1;                                    -- TRUTHY, not `true`
                end
                return false;
            end,
        };
        return S;
    end

    -- A fresh uihost bound to that stub, with two tabs registered.
    local function freshHost(S)
        package.loaded['imgui'] = S.imgui;
        package.loaded['dlac\\ui\\uihost'] = nil;
        local h = require('dlac\\ui\\uihost');
        h.register({ name = 'a', tabs = { { label = 'A', render = function() end } } });
        h.register({ name = 'b', tabs = { { label = 'B', render = function() end } } });
        return h;
    end

    package.loaded['dlac\\chatfmt'] = { print = function(s) said[#said + 1] = tostring(s); end };

    local drawn, S, h = {}, nil, nil;
    local guard = function(label) drawn[#drawn + 1] = label; end
    local function pass() S.layout(h.tabBarId('##t')); h.renderTabs(guard); end
    local function warm()      -- two passes = a fresh bar settling onto its first tab
        pass(); pass();
    end

    -- --- TABLE: rung 1 (p_open as a table) lands it, and no rebuild is needed.
    S = fakeImgui('TABLE'); h = freshHost(S);
    warm();
    check('TAB1 a fresh bar settles on its first tab', S.selected, 'A');
    local id0 = h.tabBarId('##t');
    h.selectTab('B');
    check('TAB2 the request is pending',         h.pendingTab(), 'B');
    pass();
    check('TAB3 pass one still draws A',         drawn[#drawn], 'A');
    check('TAB4 the request is HELD, not spent', h.pendingTab(), 'B');
    pass();
    check('TAB5 pass two draws B',               drawn[#drawn], 'B');
    check('TAB6 and the request clears itself',  h.pendingTab(), nil);
    -- Pass two FORCED a tab that was already selected -- the exact call that
    -- returns truthy while the flag is still riding. Nothing may be left open.
    check('TAB7 every opened tab was ended',     S.unclosed, 0);
    check('TAB8 a working flag never rebuilds the bar', h.tabBarId('##t'), id0);
    -- Held only until it takes: the next click must not be dragged back to B.
    S.selected = 'A'; pass();
    check('TAB9 a cleared request never forces again', S.selected, 'A');
    -- A jump asked for while the main window is SHUT waits for it to open -- the
    -- budget counts renderTabs PASSES, so nothing expires unseen.
    h.selectTab('B');
    check('TAB10 pending survives frames that never render', h.pendingTab(), 'B');

    -- --- NILP: rung 1 throws, so the header's own shape (rung 2) must land it --
    -- still with no rebuild, because rung 2 takes before the budget runs out.
    S = fakeImgui('NILP'); h = freshHost(S); drawn = {};
    warm();
    id0 = h.tabBarId('##t');
    h.selectTab('B');
    for _ = 1, 4 do pass(); end
    check('TAB11 the header shape lands it',      S.selected, 'B');
    check('TAB12 and the request clears',         h.pendingTab(), nil);
    check('TAB13 no rebuild was needed',          h.tabBarId('##t'), id0);
    check('TAB14 balanced through the escalation', S.unclosed, 0);

    -- --- BLIND (this install): no flag shape works, so the REBUILD has to do it.
    S = fakeImgui('BLIND'); h = freshHost(S); drawn = {}; said = {};
    warm();
    id0 = h.tabBarId('##t');
    h.selectTab('B');
    for _ = 1, 6 do pass(); end
    check('TAB15 a flag-blind binding still lands the jump', S.selected, 'B');
    check('TAB16 by giving the bar a new identity', h.tabBarId('##t') ~= id0, true);
    check('TAB17 the request clears once it takes', h.pendingTab(), nil);
    check('TAB18 and it never had to say a word',   #said, 0);
    check('TAB19 balanced across the rebuild',      S.unclosed, 0);
    -- The reorder is for the rebuild only: once the jump has landed, the tabs are
    -- back in registration order.
    drawn = {}; pass();
    check('TAB20 submission order restored', table.concat(S.order, ','), 'A,B');

    -- --- DEADBAR: not even the rebuild takes. It must give up, say so ONCE, and
    -- leave the frame balanced rather than fighting on forever.
    S = fakeImgui('DEADBAR'); h = freshHost(S); drawn = {}; said = {};
    h.selectTab('B');
    for _ = 1, 40 do pass(); end
    check('TAB21 a hopeless jump is given up on', h.pendingTab(), nil);
    check('TAB22 it says so exactly once',        #said, 1);
    check('TAB23 naming the tab it could not reach',
        (said[1] or ''):find('"B"', 1, true) ~= nil, true);
    check('TAB24 still balanced after giving up', S.unclosed, 0);

    -- gearui must ASK for the bar ID. Hardcoding '##ffxilac_tabs' again would
    -- silently disable rung 3 -- the tab bar would keep its old identity and its
    -- old selection, which is exactly the bug this section exists for.
    do
        local f = io.open('ui/gearui.lua', 'r');
        local src = (f ~= nil) and f:read('*a') or '';
        if f ~= nil then f:close(); end
        check('TAB25 gearui asks the host for its tab-bar id',
            src:find('BeginTabBar(host.tabBarId(', 1, true) ~= nil, true);
    end

    -- THE BASE TAB ORDER (2026-08-30): however load order registered them,
    -- ranked labels submit Gear Vault > Sets > Triggers > All Equipment >
    -- Equipped, and unranked labels keep registration order AFTER them.
    do
        local seen = {};
        local OIM = {
            BeginTabItem = function(label) seen[#seen + 1] = tostring(label); return false; end,
            EndTabItem = function() end,
        };
        package.loaded['imgui'] = OIM;
        package.loaded['dlac\\ui\\uihost'] = nil;
        local oh = require('dlac\\ui\\uihost');
        -- the historical LOAD order: equippedui first, the vault module last
        oh.register({ name = 'equipped', tabs = {
            { label = 'Equipped', render = function() end },
            { label = 'All Equipment', render = function() end } } });
        oh.register({ name = 'sets', tabs = { { label = 'Sets', render = function() end } } });
        oh.register({ name = 'triggers', tabs = { { label = 'Triggers', render = function() end } } });
        oh.register({ name = 'automations', tabs = { { label = 'Gear Helpers', render = function() end } } });
        oh.register({ name = 'gearvault', tabs = { { label = 'Gear Vault', render = function() end } } });
        oh.renderTabs(function() end);
        check('TAB26 ranked labels render in the base order, unranked after',
            table.concat(seen, ','), 'Gear Vault,Sets,Triggers,All Equipment,Equipped,Gear Helpers');
        -- ...and the ORDER is part of the bar's identity (field-caught
        -- 2026-08-30: this ImGui build keeps a known bar's tab order in its
        -- persistent state, and its context outlives an /addon reload -- only
        -- a new ID rebuilds in submission order).
        local idBefore = oh.tabBarId('##t');
        oh.register({ name = 'late', tabs = { { label = 'Late Tab', render = function() end } } });
        check('TAB27 an order change changes the bar id', oh.tabBarId('##t') ~= idBefore, true);
        check('TAB27b ...and a stable order keeps it stable', oh.tabBarId('##t'), oh.tabBarId('##t'));
    end

    package.loaded['imgui'] = saved.imgui;
    package.loaded['dlac\\ui\\uihost'] = saved.host;
    package.loaded['dlac\\chatfmt'] = saved.fmt;
end)();

-- ---------------------------------------------------------------------------
-- JBU. Job browsing, RENDERED (2026-08-06). The state core is pinned headlessly
-- (run_tests JB*); what only an in-game frame could catch is the render side --
-- an unbalanced PushItemWidth/BeginCombo (native UB no pcall sees, the S50
-- lesson), and the Equipped tab's new off-job branch, which is a code path that
-- otherwise never runs outside the client.
--
-- Both are driven against a stub imgui, re-requiring the modules so they capture
-- it (the floatgear precedent -- the real gearui captured the REAL nil imgui at
-- its own load, so only re-required modules can render here).
-- ---------------------------------------------------------------------------
;(function()
    local said, depth = {}, { item = 0, combo = 0 };
    local function nop() end
    local IM = {};
    for _, n in ipairs({ 'Separator', 'Text', 'TextWrapped', 'SameLine', 'Spacing',
                         'SetTooltip', 'Dummy', 'PushID', 'PopID' }) do IM[n] = nop; end
    IM.TextColored   = function(_, s) said[#said + 1] = tostring(s); end
    IM.PushItemWidth = function() depth.item = depth.item + 1; end
    IM.PopItemWidth  = function() depth.item = depth.item - 1; end
    IM.BeginCombo    = function() depth.combo = depth.combo + 1; return true; end
    IM.EndCombo      = function() depth.combo = depth.combo - 1; end
    IM.CalcTextSize  = function() return 10, 10; end
    for _, n in ipairs({ 'Button', 'SmallButton', 'Selectable', 'IsItemHovered' }) do
        IM[n] = function() return false; end
    end
    local savedIM, savedCore = package.loaded['imgui'], AshitaCore;
    package.loaded['imgui'] = IM;
    AshitaCore = { GetMemoryManager = function()
        return { GetPlayer = function() return { GetMainJob = function() return 3; end }; end };  -- WHM
    end };

    package.loaded['dlac\\ui\\jobbrowse'] = nil;
    local jok, jb = pcall(require, 'dlac\\ui\\jobbrowse');
    check('JBU1 jobbrowse re-requires against a stub imgui', jok and type(jb.render), 'function');
    if jok then
        local COLX = { DIM = { 0, 0, 0, 1 }, WANT = { 1, 0.55, 0.3, 1 } };

        -- The picker, with the combo OPEN: the 22-row list builds and draws.
        said = {};
        local rok = pcall(jb.render, COLX);
        check('JBU2a the picker renders', rok, true);
        check('JBU2b ...leaving no item-width push behind', depth.item, 0);
        check('JBU2c ...and no open combo', depth.combo, 0);
        local onRows, newRows = 0, 0;
        for _, s in ipairs(said) do
            if s == '(on)'  then onRows  = onRows + 1; end
            if s == '(new)' then newRows = newRows + 1; end
        end
        check('JBU2d the live job is marked exactly once', onRows, 1);
        check('JBU2e ...and every other job reads as having no entry yet', newRows, 21);

        -- The banner, while browsing a job we are not on.
        jb.set('WAR');
        said = {};
        local bok = pcall(jb.renderBanner, COLX, nil);
        local banner = said[1] or '';
        check('JBU3a the banner renders while browsing', bok, true);
        check('JBU3b ...naming the job being viewed', banner:find('Viewing WAR', 1, true) ~= nil, true);
        check('JBU3c ...the job you are actually on', banner:find('you are on WHM', 1, true) ~= nil, true);
        check('JBU3d ...and that nothing equips', banner:find('nothing equips', 1, true) ~= nil, true);
        said = {};
        jb.clear();
        pcall(jb.renderBanner, COLX, nil);
        check('JBU3e ...and says nothing at all when not browsing', #said, 0);

        -- The Equipped tab's off-job branch. It must return BEFORE it touches a
        -- single gearui service: the guard is what stops a tab about your body
        -- from drawing another job's gear (and from equipping it on click).
        package.loaded['dlac\\ui\\equippedui'] = nil;
        local eok, eq = pcall(require, 'dlac\\ui\\equippedui');
        check('JBU4a equippedui re-requires against the stub', eok and type(eq.renderEquippedTab), 'function');
        if eok then
            jb.set('WAR');
            said = {};
            local tok = pcall(eq.renderEquippedTab, 'WAR', 75);
            check('JBU4b the Equipped tab renders off-job', tok, true);
            local body = table.concat(said, '\n');
            check('JBU4c ...saying it is unavailable',
                body:find('Not available while browsing WAR', 1, true) ~= nil, true);
            check('JBU4d ...naming the job you are on',
                body:find('you are on WHM', 1, true) ~= nil, true);
            check('JBU4e ...and refusing to guess',
                body:find('will not guess', 1, true) ~= nil, true);
            -- The hover line the LIVE tab opens with must NOT be there: that is
            -- the proof the guard returned rather than falling through.
            check('JBU4f ...and never reaching the live grid',
                body:find('click for alternatives', 1, true), nil);
            jb.clear();
        end
    end

    package.loaded['imgui'] = savedIM;
    package.loaded['dlac\\ui\\jobbrowse'] = nil;
    package.loaded['dlac\\ui\\equippedui'] = nil;
    AshitaCore = savedCore;
end)();

-- ---------------------------------------------------------------------------
-- MBU. Macro book/page popup + pump (2026-08-11) -- feature\macrobook.lua had
--      NO render coverage at all, and this change rewrote the body: the "Manage
--      this job's macro book" gate is gone (picking a book IS the opt-in) and
--      there are now page rows, one per subjob.
--
--      Two failure classes only an imgui-shaped stub catches: an unpaired
--      EndPopup / PopStyleColor / PopStyleVar / EndCombo (native UB in game, no
--      pcall catches it), and a body that dies half way -- which looks like a
--      short panel, not an error. Both are asserted by counting what the body
--      draws LAST and pinning every stack back to 0.
--
--      The pump drives on a stubbed os.clock, because the whole point of the
--      feature is that a SUBJOB change re-applies while the main job never moved.
-- ---------------------------------------------------------------------------
;(function()
    local depth = { popup = 0, col = 0, var = 0, group = 0, combo = 0, itemw = 0 };
    local drew  = { book = 0, page = 0, small = 0, sel = 0 };
    local popupOpen, clickLabel, hoverLabel = false, nil, nil;
    local function nop() end
    local IM = setmetatable({}, { __index = function() return nop; end });
    local lastLabel = nil;
    IM.BeginPopup     = function() if popupOpen then depth.popup = depth.popup + 1; end return popupOpen; end
    IM.EndPopup       = function() depth.popup = depth.popup - 1; end
    IM.PushStyleColor = function() depth.col = depth.col + 1; end
    IM.PopStyleColor  = function(n) depth.col = depth.col - (tonumber(n) or 1); end
    IM.PushStyleVar   = function() depth.var = depth.var + 1; end
    IM.PopStyleVar    = function(n) depth.var = depth.var - (tonumber(n) or 1); end
    IM.BeginGroup     = function() depth.group = depth.group + 1; end
    IM.EndGroup       = function() depth.group = depth.group - 1; end
    IM.PushItemWidth  = function() depth.itemw = depth.itemw + 1; end
    IM.PopItemWidth   = function() depth.itemw = depth.itemw - 1; end
    IM.BeginCombo     = function() depth.combo = depth.combo + 1; return true; end
    IM.EndCombo       = function() depth.combo = depth.combo - 1; end
    IM.GetCursorPosX  = function() return 8; end
    IM.Button         = function(label)
        lastLabel = label;
        if label:find('##mbk', 1, true) then drew.book = drew.book + 1;
        elseif label:find('##mpg', 1, true) then drew.page = drew.page + 1; end
        return label == clickLabel;
    end
    IM.SmallButton    = function(label) lastLabel = label; drew.small = drew.small + 1; return label == clickLabel; end
    IM.Selectable     = function(label) lastLabel = label; drew.sel = drew.sel + 1; return label == clickLabel; end
    IM.Text           = function(label) lastLabel = label; end
    IM.TextColored    = function(_, label) lastLabel = label; end
    IM.IsItemHovered  = function() return hoverLabel ~= nil and lastLabel == hoverLabel; end
    local tips = {};
    IM.SetTooltip     = function(s) tips[#tips + 1] = s; end

    -- Every line the feature prints. The field bug this section grew for was a
    -- WRONG LINE, not a wrong command: setting BLU/WHM's page while on BLU/NIN
    -- announced "book 5, page 2 (BLU/NIN)". A stub that only counts commands
    -- cannot see that, so capture the chat too.
    local said = {};
    local savedPrint = print;
    print = function(...)
        local parts = {};
        for i = 1, select('#', ...) do parts[i] = tostring((select(i, ...))); end
        said[#said + 1] = table.concat(parts, '\t');
        savedPrint(...);
    end

    -- A controllable clock: the pump's whole contract is "wait, THEN apply".
    local savedClock, now = os.clock, 0;
    os.clock = function() return now; end

    local sent = {};   -- every frame-spaced command the feature issued
    local NAMES = { 'imgui', 'dlac\\profiles', 'dlac\\lib\\cmdqueue', 'dlac\\feature\\macrobook' };
    local saved = {};
    for _, k in ipairs(NAMES) do saved[k] = package.loaded[k]; end

    local MBFILE = 'tests/macrobooks.lua';
    os.remove(MBFILE);
    package.loaded['imgui'] = IM;
    package.loaded['dlac\\profiles'] = { dataDir = function() return 'tests/'; end };
    package.loaded['dlac\\lib\\cmdqueue'] = {
        enqueue = function(d, c) sent[#sent + 1] = { d = d, c = c }; end,
    };
    package.loaded['dlac\\feature\\macrobook'] = nil;

    local savedCore = AshitaCore;
    local mainId, subId = 1, 13;                            -- WAR / NIN
    local ABBR = { [1] = 'WAR', [12] = 'SAM', [13] = 'NIN' };
    AshitaCore = {
        GetMemoryManager = function()
            return {
                GetPlayer = function() return {
                    GetMainJob = function() return mainId; end,
                    GetSubJob  = function() return subId; end,
                }; end,
                GetParty = function() return { GetMemberServerId = function() return 0; end }; end,
            };
        end,
        GetResourceManager = function()
            return { GetString = function(_, _, id) return ABBR[id] or 'NON'; end };
        end,
        GetInstallPath = function() return 'no-such-path/'; end,
    };
    ImGuiCol_Button, ImGuiStyleVar_ItemSpacing = 21, 13;    -- exercise the styled path

    local ok, mb = pcall(require, 'dlac\\feature\\macrobook');
    check('MBU1 macrobook re-requires against a stub imgui', ok and type(mb.renderPopup), 'function');
    if ok then
        -- shut: draws nothing, touches nothing
        popupOpen = false;
        check('MBU2a renders with the popup shut', pcall(mb.renderPopup), true);
        check('MBU2b shut: nothing drawn', drew.book + drew.page, 0);

        -- open, job not managed yet. The old body stopped here at a "Manage
        -- <job>'s macro book" button; the books must be RIGHT THERE now.
        popupOpen = true;
        check('MBU3a renders open + unmanaged', pcall(mb.renderPopup), true);
        check('MBU3b all 40 books offered straight away', drew.book, 40);
        check('MBU3c no page rows before a book is picked', drew.page, 0);
        check('MBU3d popup stack balanced', depth.popup, 0);
        check('MBU3e colour stack balanced', depth.col, 0);
        check('MBU3f style-var stack balanced', depth.var, 0);
        check('MBU3g group stack balanced', depth.group, 0);
        local sawManage = false;
        for _, t in ipairs(tips) do if tostring(t):find('Manage', 1, true) then sawManage = true; end end
        check('MBU3h the "manage this job" step is gone', sawManage, false);

        -- pick book 5: that IS the opt-in, and it applies on the spot
        drew.book, drew.page, sent = 0, 0, {};
        clickLabel = 'Book 5##mbk5';
        check('MBU4a renders while a book is clicked', pcall(mb.renderPopup), true);
        clickLabel = nil;
        check('MBU4b the book went out first',      (sent[1] or {}).c, '/macro book 5');
        check('MBU4c ...and the page after it',     (sent[2] or {}).c, '/macro set 1');
        check('MBU4d ...FRAME-SPACED, never same-frame', (sent[1] or {}).d ~= (sent[2] or {}).d, true);
        check('MBU4e nothing else was issued',      #sent, 2);
        check('MBU4f the file was written',         (function()
            local f = io.open(MBFILE, 'r'); if f == nil then return false; end
            local s = f:read('*a'); f:close(); return s:find('book = 5', 1, true) ~= nil; end)(), true);

        -- managed: page rows appear -- the fallback plus a row for the sub you
        -- are ON (that is the row people actually want), and the combo to add more.
        drew.page, drew.sel = 0, 0;
        check('MBU5a renders open + managed', pcall(mb.renderPopup), true);
        check('MBU5b two page rows: the fallback and the live sub', drew.page, 20);
        check('MBU5c the combo opened and closed', depth.combo, 0);
        -- The combo offers what has no row yet: every job except the main job
        -- (you cannot sub it) and except the live sub (its row is already there).
        check('MBU5d ...offering every job that has no row yet',
              drew.sel, #require('dlac\\gear\\jobgate').JOBS - 2);
        check('MBU5e item-width stack balanced', depth.itemw, 0);
        check('MBU5f popup stack balanced', depth.popup, 0);
        check('MBU5g colour stack balanced', depth.col, 0);

        -- give NIN page 4. The base page must NOT move.
        sent = {};
        clickLabel = '4##mpgNIN4';
        check('MBU6a renders while a sub page is clicked', pcall(mb.renderPopup), true);
        clickLabel = nil;
        check('MBU6b the sub page applied immediately', (sent[2] or {}).c, '/macro set 4');
        check('MBU6c the file carries the override', (function()
            local f = io.open(MBFILE, 'r'); local s = f:read('*a'); f:close();
            return s:find('subs = { NIN = 4 }', 1, true) ~= nil; end)(), true);
        check('MBU6d ...and the fallback page is untouched', (function()
            local f = io.open(MBFILE, 'r'); local s = f:read('*a'); f:close();
            return s:find('page = 1', 1, true) ~= nil; end)(), true);

        -- The ONLY button in the body is the per-subjob 'x' -- "Stop managing"
        -- was cut (2026-08-11): a job you never pick a book for is never
        -- touched, and that is the whole of "off". If a second SmallButton ever
        -- reappears here, this fails rather than quietly re-growing the panel.
        drew.small = 0;
        check('MBU7a renders with an override set', pcall(mb.renderPopup), true);
        check('MBU7b exactly one x, and nothing else', drew.small, 1);

        -- ...and it removes the override. NIN is the LIVE sub, so its row stays
        -- (an offer, not something you added) -- but unhighlighted and with no x.
        sent = {};
        clickLabel = 'x##mpgxNIN';
        check('MBU7c renders while the x is clicked', pcall(mb.renderPopup), true);
        clickLabel = nil;
        check('MBU7d clearing re-applies the fallback page', (sent[2] or {}).c, '/macro set 1');
        check('MBU7e ...and the override is gone from the file', (function()
            local f = io.open(MBFILE, 'r'); local s = f:read('*a'); f:close();
            return s:find('subs = {', 1, true); end)(), nil);   -- the file's own header says "subs" too
        drew.small, drew.page = 0, 0;
        check('MBU7f renders after the clear', pcall(mb.renderPopup), true);
        check('MBU7g the live sub keeps its row', drew.page, 20);
        check('MBU7h ...with nothing left to remove', drew.small, 0);

        -- A row added from the combo has an x too, or there would be no way back
        -- out of a mis-click: it is the row itself that goes, nothing is saved.
        drew.small, drew.page = 0, 0;
        clickLabel = 'DRK##mbsaDRK';
        check('MBU7i renders while a subjob is added', pcall(mb.renderPopup), true);
        clickLabel = nil;
        drew.small, drew.page = 0, 0;
        check('MBU7j renders with the added row', pcall(mb.renderPopup), true);
        check('MBU7k three page rows now', drew.page, 30);
        check('MBU7l the added row can be removed', drew.small, 1);
        drew.small, drew.page = 0, 0;
        clickLabel = 'x##mpgxDRK';
        check('MBU7m renders while it is removed', pcall(mb.renderPopup), true);
        clickLabel = nil;
        drew.page = 0;
        check('MBU7n renders after the removal', pcall(mb.renderPopup), true);
        check('MBU7o ...and the row is gone', drew.page, 20);

        -- --- THE FIELD BUG (2026-08-11): editing a row for a subjob you are NOT
        --     on must not touch the palette you are wearing, and must not report
        --     as though it had. On BLU/NIN, setting WHM to page 3 printed
        --     "book 5, page 2 (BLU/NIN)" -- the live pair, not the edit. Here the
        --     stub sits on WAR/NIN and the row edited is DRK's.
        local function lastLine() return said[#said]; end
        clickLabel = 'DRK##mbsaDRK';                     -- give DRK a row again
        pcall(mb.renderPopup);
        clickLabel = nil;
        sent, said = {}, {};
        clickLabel = '3##mpgDRK3';
        check('MBU9a renders while another sub is configured', pcall(mb.renderPopup), true);
        clickLabel = nil;
        check('MBU9b nothing was sent -- your palette did not move', #sent, 0);
        check('MBU9c ...and the line names the pair you EDITED',
              (lastLine() or ''):find('WAR/DRK', 1, true) ~= nil, true);
        check('MBU9d ...with the page you gave it',
              (lastLine() or ''):find('page 3', 1, true) ~= nil, true);
        check('MBU9e ...and never claims the live pair changed',
              (lastLine() or ''):find('macro book', 1, true), nil);
        check('MBU9f the override really was saved', (function()
            local f = io.open(MBFILE, 'r'); local s = f:read('*a'); f:close();
            return s:find('DRK = 3', 1, true) ~= nil; end)(), true);

        -- ...and clearing it is the same story from the other side
        sent, said = {}, {};
        clickLabel = 'x##mpgxDRK';
        check('MBU9g renders while another sub is cleared', pcall(mb.renderPopup), true);
        clickLabel = nil;
        check('MBU9h clearing another sub sends nothing', #sent, 0);
        check('MBU9i ...and says so about THAT sub',
              (lastLine() or ''):find('WAR/DRK', 1, true) ~= nil, true);

        -- The same rule for the FALLBACK page while the live sub has its own:
        -- editing it is a save, not a change to what you are wearing.
        clickLabel = '4##mpgNIN4';                       -- NIN (live) takes page 4
        pcall(mb.renderPopup);
        clickLabel = nil;
        sent, said = {}, {};
        clickLabel = '7##mpg7';                          -- ...now move the fallback
        check('MBU9j renders while the masked fallback is edited', pcall(mb.renderPopup), true);
        clickLabel = nil;
        check('MBU9k a masked fallback sends nothing', #sent, 0);
        check('MBU9l ...and says which sub is masking it',
              (lastLine() or ''):find('NIN is on its own page 4', 1, true) ~= nil, true);
        check('MBU9m the fallback was still saved', (function()
            local f = io.open(MBFILE, 'r'); local s = f:read('*a'); f:close();
            return s:find('page = 7', 1, true) ~= nil; end)(), true);

        -- ...while an UNMASKED fallback is your palette, and does apply.
        sent, said = {}, {};
        clickLabel = 'x##mpgxNIN';                       -- drop NIN's own page
        pcall(mb.renderPopup);
        clickLabel = '1##mpg1';
        check('MBU9n renders while an unmasked fallback is edited', pcall(mb.renderPopup), true);
        clickLabel = nil;
        check('MBU9o an unmasked fallback DOES apply', (sent[#sent] or {}).c, '/macro set 1');

        -- put NIN's page back for the pump section below
        clickLabel = '4##mpgNIN4';
        pcall(mb.renderPopup);
        clickLabel = nil;

        -- --- the pump: a SUBJOB change re-applies, with the main job never moving
        popupOpen = false;
        sent = {}; now = 0;
        pcall(mb.pump);                                  -- login: schedules, does not fire
        check('MBU8a nothing applies before the login grace', #sent, 0);
        now = 6; pcall(mb.pump);
        check('MBU8b then WAR/NIN gets the sub page',    (sent[2] or {}).c, '/macro set 4');
        sent = {};
        now = 7; pcall(mb.pump);
        check('MBU8c a settled job re-applies nothing',  #sent, 0);
        subId = 12;                                      -- WAR/SAM: main job unchanged
        pcall(mb.pump);
        check('MBU8d a subjob swap alone does not fire instantly', #sent, 0);
        now = 10; pcall(mb.pump);
        check('MBU8e ...and then falls back to the job page', (sent[2] or {}).c, '/macro set 1');
        check('MBU8f ...on the same book',                (sent[1] or {}).c, '/macro book 5');
    end

    os.clock = savedClock;
    print = savedPrint;
    os.remove(MBFILE);
    AshitaCore = savedCore;
    ImGuiCol_Button, ImGuiStyleVar_ItemSpacing = nil, nil;
    for _, k in ipairs(NAMES) do package.loaded[k] = saved[k]; end
end)();

-- ---------------------------------------------------------------------------
-- SM. Server-pack modules mount FOR REAL (ADR 0035): feature\servermods over
--     the live CEXI manifest, through the same searcher the whole suite uses.
--     This is the load test for the four module folders -- a broken init.lua,
--     a bad cross-require after a move, or a failed registration surfaces
--     HERE, not at a player's login.
-- ---------------------------------------------------------------------------
;(function()
    local ok, sm = pcall(require, 'dlac\\feature\\servermods');
    check('SM0 servermods loads headless', ok and type(sm), 'table');
    if not ok then return; end
    local mok = pcall(sm.load, {});
    check('SM1 load survives headless', mok, true);
    check('SM2 all four CEXI modules mounted', table.concat(sm.list(), ','),
          'gamemode,prestige,ebox,giftbox');
    local sp = require('dlac\\gear\\serverpack');
    check('SM3 gamemode service provided',  type(sp.service('gamemode')), 'table');
    check('SM4 prestige service provided',  type(sp.service('prestige')), 'table');
    check('SM5 eboxtrace service provided', type(sp.service('eboxtrace')), 'table');
    check('SM6 headless game mode reads nil-unknown', sp.service('gamemode').get(), nil);
    -- the ebox module's helper registration landed (row hidden headless: the
    -- CW want() gate reads nil-unknown -> NO).
    local auto = require('dlac\\ui\\automationsui');
    local found = false;
    for _, s in ipairs(auto.extraHelpers()) do
        if s.key == 'restock' then found = true; end
    end
    check('SM7 the restock helper is registered', found, true);
end)();

-- ---------------------------------------------------------------------------
-- GVU. The Gear Vault tab (servers/ascensionxi/modules/gearvault/vaultui.lua,
--      slice 2): renders whole against an imgui-shaped stub -- stack balance,
--      the browser draws the mirror's rows, the search filters, and a
--      Withdraw click queues exactly one wire request. The ascensionxi module
--      is not mounted by this CEXI-baseline suite, so the harness stands the
--      stubs up itself (the tray-section idiom).
-- ---------------------------------------------------------------------------
(function()
    local depth = { child = 0, item = 0, tree = 0, tip = 0, col = 0 };
    local texts, smallHits, headers = {}, {}, {};
    local pressWithdraw = false;
    local pressUnequip = false;
    local pressStore = false;
    local pressLayout = false;
    local pressLabel = nil;   -- any SmallButton whose label contains this text is clicked
    local pressCheck = nil;   -- a Checkbox whose label contains this text is ticked
    local nop = function() end;
    local IM = {
        TextColored   = function(_, s) texts[#texts + 1] = tostring(s); end,
        SameLine      = nop, Separator = nop, SetTooltip = nop,
        SetNextItemOpen = nop, Dummy = nop,
        Selectable    = function() return false; end,
        GetCursorPosY = function() return 0; end,
        SetCursorPosY = nop,
        GetWindowWidth = function() return 800; end,
        PushStyleColor = function() depth.col = depth.col + 1; end,
        PopStyleColor  = function(n) depth.col = depth.col - (n or 1); end,
        GetContentRegionAvail = function() return 800, 500; end,
        IsItemHovered = function() return true; end,
        SmallButton   = function(label)
            smallHits[#smallHits + 1] = tostring(label);
            if pressLabel ~= nil and tostring(label):find(pressLabel, 1, true) ~= nil then return true; end
            if pressLayout then return label == 'Add to Mog Wardrobe##gvl' .. tostring(pressLayout == true and 1 or pressLayout); end;
            if pressStore then return tostring(label):match('^Store##') ~= nil; end
            if pressUnequip then return tostring(label):match('^Unequip & Store') ~= nil; end
            return pressWithdraw and tostring(label):match('^Withdraw') ~= nil;
        end,
        CollapsingHeader = function(label) headers[#headers + 1] = tostring(label); return true; end,
        IsMouseClicked = function() return false; end,
        CloseCurrentPopup = nop,
        -- the Vault-options COG popup (2026-08-30): open always "succeeds" so
        -- the settings rows render and GVU6d keeps its coverage
        OpenPopup     = nop,
        BeginPopup    = function() depth.pop = (depth.pop or 0) + 1; return true; end,
        EndPopup      = function() depth.pop = depth.pop - 1; end,
        TreeNode      = function() depth.tree = depth.tree + 1; return true; end,
        TreePop       = function() depth.tree = depth.tree - 1; end,
        BeginTabBar   = function() depth.bar = (depth.bar or 0) + 1; return true; end,
        EndTabBar     = function() depth.bar = depth.bar - 1; end,
        BeginTabItem  = function(label) headers[#headers + 1] = tostring(label); depth.tab = (depth.tab or 0) + 1; return true; end,
        EndTabItem    = function() depth.tab = depth.tab - 1; end,
        BeginTooltip  = function() depth.tip = depth.tip + 1; end,
        EndTooltip    = function() depth.tip = depth.tip - 1; end,
        PushItemWidth = function() depth.item = depth.item + 1; end,
        PopItemWidth  = function() depth.item = depth.item - 1; end,
        InputText     = function() return false; end,
        -- the Filters dropdown's two checkboxes (ticket AXI-103)
        Checkbox      = function(label, buf)
            if pressCheck ~= nil and tostring(label):find(pressCheck, 1, true) ~= nil then
                buf[1] = not buf[1];
                return true;
            end
            return false;
        end,
        BeginChild    = function() depth.child = depth.child + 1; return true; end,
        EndChild      = function() depth.child = depth.child - 1; end,
    };

    local NAMES = { 'imgui', 'dlac\\ui\\uihost', 'dlac\\ui\\itemicons', 'dlac\\ui\\uistyle',
                    'dlac\\servers\\ascensionxi\\modules\\gearvault\\vaultclient',
                    'dlac\\servers\\ascensionxi\\modules\\gearvault\\vaultui' };
    local saved = {};
    for _, k in ipairs(NAMES) do saved[k] = package.loaded[k]; end

    local oracleName = 'dlac\\gear\\gearoracle';
    NAMES[#NAMES + 1] = oracleName; saved[oracleName] = package.loaded[oracleName];
    local oracleCopy = {}; for k, v in pairs(saved[oracleName] or {}) do oracleCopy[k] = v; end
    oracleCopy.describeAugments = dofile('feature/augments.lua').describe;
    package.loaded[oracleName] = oracleCopy;

    package.loaded['imgui'] = IM;
    package.loaded['dlac\\ui\\itemicons'] = { renderIcon = nop };
    package.loaded['dlac\\ui\\uistyle'] = {};   -- no helpLabel: the plain-text path
    package.loaded['dlac\\ui\\uihost'] = {
        services = {
            COL = { ERR = {1,0,0,1}, DIM = {1,1,1,1}, HEADER = {1,1,1,1},
                    USABLE = {1,1,1,1}, SCORE = {1,1,1,1}, VAULT = {1,1,1,1},
                    LEVEL = {1,1,1,1}, STATS = {1,1,1,1} },
            displayName = function(id) return 'Item' .. tostring(id); end,
            -- Body rows exercise the slot-section path; a Main row exercises
            -- the nested weapon-category path; id 300 stays UNKNOWN so the
            -- 'Other' fallback bucket renders too.
            lookupById = function(id)
                if id == 300 then return nil; end
                if id == 200 then return { Id = id, Name = 'Item' .. id, Slot = 'Main', Category = 'Sword', Level = 10 }; end
                return { Id = id, Name = 'Item' .. id, Slot = 'Body', Level = 10 };
            end,
            itemTooltip = function() IM.BeginTooltip(); IM.EndTooltip(); end,
            SLOT_TREE_ORDER = { 'Main', 'Body' },
            CAT_ORDER = { Main = { 'Sword' } },
        },
    };
    package.loaded['dlac\\servers\\ascensionxi\\modules\\gearvault\\vaultclient'] = nil;
    package.loaded['dlac\\servers\\ascensionxi\\modules\\gearvault\\vaultui'] = nil;

    local vc = require('dlac\\servers\\ascensionxi\\modules\\gearvault\\vaultclient');
    vc._reset();
    vc._say = nop;
    -- a fresh two-row mirror + a fresh one-entry layout, straight into state
    vc.mirror.rows = {
        { rowId = 1, itemId = 100, qty = 1, identity = string.rep('\0', 24) },
        { rowId = 2, itemId = 200, qty = 3, identity = string.char(2, 0, 1, 0) .. string.rep('\0', 20) },
    };
    vc.mirror.counts = { [100] = 1, [200] = 3 };
    vc.mirror.fresh  = true;
    vc.mirror.stamp  = 1;
    -- the layout's item is DISTINCT from the browser's (300): the layout
    -- section ignores the browser search, so a shared id would fog GVU8
    vc.layoutCache = { job = 1, fresh = true, stamp = 1,
                       entries = { { ordinal = 1, itemId = 300, count = 2, hint = nil, pinned = true } } };

    local vui = require('dlac\\servers\\ascensionxi\\modules\\gearvault\\vaultui');
    -- The category fence mirrors the server's gv.isKeptOutOfVault (2026-09-27):
    -- trinkets store; fired ammo, rods and bait stay in the bags.
    check('GVUF1 a trinket (no AmmoType) is storable',
          vui.keptOutOfVault({ Slot = 'Ammo', Type = 'Ammo', Pair = '0:0' }), false);
    check('GVUF2 an arrow stays out',
          vui.keptOutOfVault({ Slot = 'Ammo', Type = 'Ammo', AmmoType = 'Archery', Pair = '25:0' }), true);
    check('GVUF3 a bolt stays out',
          vui.keptOutOfVault({ Slot = 'Ammo', Type = 'Ammo', AmmoType = 'Marksmanship', Pair = '26:0' }), true);
    check('GVUF4 thrown ammo stays out',
          vui.keptOutOfVault({ Slot = 'Ammo', Type = 'Ammo', AmmoType = 'Throwing', Pair = '27:0' }), true);
    check('GVUF5 a fishing rod stays out',
          vui.keptOutOfVault({ Slot = 'Range', Type = 'FishingRod', Pair = '48:0' }), true);
    check('GVUF6 bait stays out',
          vui.keptOutOfVault({ Slot = 'Ammo', Type = 'Ammo', AmmoType = 'FishingRod', Pair = '48:0' }), true);
    check('GVUF7 a rod known only by its skill stays out',
          vui.keptOutOfVault({ Slot = 'Range', Pair = '48:0' }), true);
    check('GVUF8 a bow is gear', vui.keptOutOfVault({ Slot = 'Range', Type = 'Archery', Pair = '25:0' }), false);
    check('GVUF9 a body piece is gear', vui.keptOutOfVault({ Slot = 'Body' }), false);
    -- two storable pieces in the bag (the _invOverride seam): the Inventory
    -- sub-tab must light up with the count and offer Store / Store all
    vui._invOverride = {
        { container = 0, slot = 3, itemId = 100, qty = 1, sortKey = 3,
          rec = { Id = 100, Name = 'Item100', Slot = 'Body', Level = 10 }, name = 'Item100' },
        { container = 0, slot = 5, itemId = 400, qty = 1, sortKey = 5,
          rec = { Id = 400, Name = 'Item400', Slot = 'Head', Level = 5 }, name = 'Item400' },
    };
    -- ...and the second one is ON THE BODY (the _wornOverride seam: bag 0
    -- slot 5 = equipment slot 4, Head): its row must offer Unequip & Store
    -- instead of Store and say which slot it is worn in (2026-09-09)
    vui._wornOverride = { [5] = { equip = 4, label = 'Head' } };
    check('GVU1 the tab renders whole', pcall(vui.render, 1, 75), true);
    check('GVU1a tab-bar/tab stacks balanced', (depth.bar or 0) == 0 and (depth.tab or 0) == 0, true);
    check('GVU1b the Inventory sub-tab carries its count',
          table.concat(headers, '|'):find('Inventory (2)', 1, true) ~= nil, true);
    check('GVU1d the Vault sub-tab carries the stored count (the old header sentence)',
          table.concat(headers, '|'):find('Vault (4)', 1, true) ~= nil, true);
    check('GVU1e a fresh mirror shows no state badge and no header sentence', (function()
        local blob0 = table.concat(texts, '|');
        return blob0:find('pieces stored', 1, true) == nil and blob0:find('[fresh]', 1, true) == nil;
    end)(), true);
    check('GVU1c Store and Store all are offered', (function()
        local h = table.concat(smallHits, '|');
        return h:find('Store all (2)', 1, true) ~= nil and h:find('Store##', 1, true) ~= nil;
    end)(), true);
    check('GVU1f the worn row offers Unequip & Store, the free row plain Store', (function()
        local h = table.concat(smallHits, '|');
        return h:find('Unequip & Store##gvus5', 1, true) ~= nil and h:find('Store##gvs3', 1, true) ~= nil
           and h:find('Store##gvs5', 1, true) == nil;
    end)(), true);
    check('GVU1g the worn row names its slot',
          table.concat(texts, '|'):find('[worn: Head]', 1, true) ~= nil, true);
    check('GVU2 child stack balanced',  depth.child, 0);
    check('GVU3 item-width stack balanced', depth.item, 0);
    check('GVU3a tree stack balanced',  depth.tree, 0);
    check('GVU3b tooltip stack balanced (the standard hover card ran)', depth.tip, 0);
    check('GVU3c style-colour stack balanced', depth.col, 0);
    check('GVU3d popup stack balanced (the options cog)', depth.pop or 0, 0);
    local blob = table.concat(texts, '|');
    check('GVU4 the browser drew both rows',
          blob:find('Item100', 1, true) ~= nil and blob:find('Item200', 1, true) ~= nil, true);
    check('GVU5 the augmented copy is tagged', blob:find('[aug]', 1, true) ~= nil, true);
    local hits = table.concat(smallHits, '|');
    check('GVU6 the pinned layout entry offers Unpin + Remove',
          hits:find('Unpin##', 1, true) ~= nil and hits:find('Remove##', 1, true) ~= nil, true);
    check('GVU6c vault rows offer Add to Mog Wardrobe',
          hits:find('Add to Mog Wardrobe##', 1, true) ~= nil, true);
    check('GVU6e no [wanted] tag and no Store-wanted shortcut remain (2026-08-30)',
          table.concat(texts, '|'):find('[wanted]', 1, true) == nil
          and hits:find('Store wanted', 1, true) == nil, true);
    check('GVU6d the Vault options rows render (slice 4 settings)',
          hits:find('gvset_additions', 1, true) ~= nil and hits:find('gvset_removals', 1, true) ~= nil, true);
    local heads = table.concat(headers, '|');
    check('GVU6a slot sections drew with counts',
          heads:find('Body (1)', 1, true) ~= nil and heads:find('Main (1)', 1, true) ~= nil, true);
    check('GVU6b the unknown id fell to the Other bucket', heads:find('Other (', 1, true) ~= nil, true);

    -- A saved layout can ask for two copies of a single-slot piece even
    -- though the wardrobe only holds one (Leaping Boots field report).
    -- Exercise the actual row renderer, keeping legitimate pairs visible.
    do
        local svc = package.loaded['dlac\\ui\\uihost'].services;
        local oldLookup, oldNames = svc.lookupById, svc.displayName;
        local oldEntries = vc.layoutCache.entries;
        svc.displayName = function() return 'Leaping Boots'; end;
        for _, slot in ipairs({ 'Feet', 'Ring', 'Ear', 'Main', 'Ammo', 'Body', 'Range' }) do
            svc.lookupById = function(id)
                return { Id = id, Name = 'Leaping Boots', Slot = slot, Level = 7 };
            end;
            vc.layoutCache.entries = {
                { ordinal = 1, itemId = 13014, count = 2, pinned = false },
            };
            vc.layoutCache.stamp = vc.layoutCache.stamp + 1;
            texts = {};
            check('GVU quantity row renders ' .. slot, pcall(vui.render, 1, 75), true);
            check('GVU quantity badge respects slot ' .. slot,
                table.concat(texts, '|'):find('|x2', 1, true) ~= nil,
                slot == 'Ring' or slot == 'Ear' or slot == 'Main' or slot == 'Ammo');
            check('GVU display preserves saved count ' .. slot, vc.layoutCache.entries[1].count, 2);
        end
        svc.lookupById, svc.displayName = oldLookup, oldNames;
        vc.layoutCache.entries = oldEntries;
        vc.layoutCache.stamp = vc.layoutCache.stamp + 1;
    end

    -- Repeated clicks on a vault row cannot enqueue repeated increments,
    -- either before the first reply or after the item joined the layout.
    do
        vc.noteJob(1);
        local oldEntries = vc.layoutCache.entries;
        vc.layoutCache.entries = {};
        vc.layoutCache.fresh = true;
        vc._st().layoutSetQ = {};
        pressLayout = true;
        vui.render(1, 75); vui.render(1, 75);
        check('GVU repeated add queues once while pending', #vc._st().layoutSetQ, 1);
        check('GVU manual add requests a pin', vc._st().layoutSetQ[1].e.pinned, true);
        local added = table.remove(vc._st().layoutSetQ, 1);
        added.onDone(vc.code.OK);
        check('GVU successful manual add queues explicit pin', vc._st().layoutSetQ[1].e.verb, vc.verb.PIN);
        check('GVU pin keeps the added item and job',
            vc._st().layoutSetQ[1].e.itemId == added.e.itemId and vc._st().layoutSetQ[1].e.job == added.e.job, true);
        vc.layoutCache.fresh = false; vc.mirror.fresh = false;
        pressLayout = 2;
        smallHits = {};
        vui.render(1, 75); vui.render(1, 75);
        check('GVU another item queues during sync', #vc._st().layoutSetQ, 2);
        check('GVU the first item stays locked during sync',
            table.concat(smallHits, '|'):find('Add to Mog Wardrobe##gvl1', 1, true) == nil, true);
        vc.mirror.fresh = true;
        pressLayout = true;
        vc._st().layoutSetQ = {};
        vc.layoutCache.entries = { { ordinal = 1, itemId = 100, count = 1, identity = vc.ZERO24 } };
        vc.layoutCache.fresh = true;
        vui.render(1, 75);
        check('GVU existing body piece cannot be added again', #vc._st().layoutSetQ, 0);
        vc.layoutCache.entries = oldEntries;
        vc.layoutCache.stamp = vc.layoutCache.stamp + 1;
        pressLayout = false;
    end

    -- 2026-09-30 (Henrik: "the 8 second sync is confusing", "can dlac assume
    -- happy cases more"): the layout header names WORK, never a clock; your
    -- own edits show at once -- a remove as a row gone -- and a refusal puts
    -- the row back; a Store says "Storing..." from the click.
    do
        vc.noteJob(1);
        local oldEntries = vc.layoutCache.entries;
        vc.layoutCache.job = 1;
        vc.layoutCache.entries = { { ordinal = 1, itemId = 300, count = 1, pinned = false, identity = vc.ZERO24 } };
        vc.layoutCache.fresh = true; vc.layoutCache.stamp = vc.layoutCache.stamp + 1;
        vc._st().layoutSetQ = {};
        texts = {};
        vui.render(1, 75);
        check('GVU20 no countdown in the layout header', table.concat(texts, '|'):find('sync in', 1, true), nil);
        check('GVU21 the laid-out row is there', table.concat(texts, '|'):find('Item300', 1, true) ~= nil, true);
        pressLabel = 'Remove##gvr';
        vui.render(1, 75);
        pressLabel = nil;
        check('GVU22 Remove queues one edit', #vc._st().layoutSetQ, 1);
        texts = {};
        vui.render(1, 75);
        check('GVU23 ...and the row is gone at once (before any answer)',
            table.concat(texts, '|'):find('Item300', 1, true), nil);
        check('GVU24 ...with the pane saying the change is on its way',
            table.concat(texts, '|'):find('saving your changes...', 1, true) ~= nil, true);
        local req = table.remove(vc._st().layoutSetQ, 1);
        req.onDone(vc.code.NOT_IN_CITY);
        texts = {};
        vui.render(1, 75);
        check('GVU25 a refusal puts the row back', table.concat(texts, '|'):find('Item300', 1, true) ~= nil, true);
        -- Store: the row says Storing... from the click until the answer
        pressStore = true;
        vc._st().depositQ = {};
        vui.render(1, 75);
        pressStore = false;
        texts = {};
        vui.render(1, 75);
        check('GVU26 a stored row says Storing... from the click',
            table.concat(texts, '|'):find('Storing...', 1, true) ~= nil, true);
        local dq = vc._st().depositQ;
        if dq[1] ~= nil then dq[1].onDone(nil, 'too_far'); end
        vc._st().depositQ = {};
        texts = {};
        vui.render(1, 75);
        check('GVU27 ...and stops saying it once answered',
            table.concat(texts, '|'):find('Storing...', 1, true), nil);
        -- #230: Remove refuses a WORN copy on the wardrobe (the apply cannot
        -- move it), but not a worn copy in your BAGS: only its entry goes.
        local recMod = require('dlac\\servers\\ascensionxi\\modules\\gearvault\\reconcile');
        local oldWorn, oldLimits = recMod.wornNow, vc.limits;
        recMod.wornNow = function() return { [300] = true }; end;
        vc.limits = { instances = true };
        vc.layoutCache.entries = { { ordinal = 1, itemId = 300, instanceId = 31, count = 1, kind = 0,
            state = 1, location = 8, pinned = false, identity = vc.ZERO24 } };
        vc.layoutCache.fresh = true; vc.layoutCache.stamp = vc.layoutCache.stamp + 1;
        vc._st().layoutSetQ = {};
        pressLabel = 'Remove##gvr'; vui.render(1, 75); pressLabel = nil;
        check('GVU28 a worn copy on the wardrobe is not removed', #vc._st().layoutSetQ == 0
            and vui._lastResult().text == 'Item300 is equipped right now -- unequip it first, then remove', true);
        vc.layoutCache.entries[1].state, vc.layoutCache.entries[1].location = 2, 0;
        vc.layoutCache.stamp = vc.layoutCache.stamp + 1;
        pressLabel = 'Remove##gvr'; vui.render(1, 75); pressLabel = nil;
        check('GVU28a a worn copy in the bags is: its entry goes', #vc._st().layoutSetQ, 1);
        vc._st().layoutSetQ = {};
        recMod.wornNow, vc.limits = oldWorn, oldLimits;
        vc.layoutCache.entries = oldEntries;
        vc.layoutCache.stamp = vc.layoutCache.stamp + 1;
    end

    -- the search filters BOTH panes
    vui._search[1] = 'item200';
    texts = {};
    check('GVU7 renders under a search', pcall(vui.render, 1, 75), true);
    blob = table.concat(texts, '|');
    check('GVU8 the filtered row is gone', blob:find('Item100', 1, true), nil);
    check('GVU9 the match remains',        blob:find('Item200', 1, true) ~= nil, true);
    vui._search[1] = '';

    -- Decode real reply bytes, deliver the queued Store callback, and
    -- assert the exact user-facing message (including legacy replies).
    pressStore = true;
    for location, words in pairs({
        [0] = 'Already in gear vault', [1] = 'Already in gear vault',
        [2] = 'Already Equipped', [3] = 'Already in Mog Wardrobe',
        [99] = 'Already in gear vault',
    }) do
        vc._st().depositQ = {};
        vui.render(1, 75);
        local queued = vc._st().depositQ;
        check('GVU duplicate Store queued ' .. location, #queued, 1);
        local ack = vc.parseDepositAck(vc._wu16(1) .. vc._wu16(location)
            .. string.char(0, 3) .. vc._wu16(vc.code.DUPLICATE) .. vc._wu32(0));
        queued[1].onDone(ack.entries);
        check('GVU duplicate wording ' .. location, vui._lastResult().text, 'Item100: ' .. words);
    end
    vc._st().depositQ = {};
    pressStore = false;

    -- an Unequip & Store click arms ONE leased strip on the engine's Naked
    -- row for the worn slot (field round 2, 2026-09-09: a raw unequip lasted
    -- one tick before Default dressed the slot back) -- and NOTHING else
    -- yet: the deposit waits until the client shows the piece off (field
    -- round 1: a deposit behind the unequip left the client a ghost copy).
    -- The raw-unequip door must NOT be used when the registry is there.
    local savedEng = package.loaded['dlac\\feature\\equipengine'];
    local savedDsp = package.loaded['dlac\\dispatch'];
    local unequips, strips, releases = {}, {}, {};
    package.loaded['dlac\\feature\\equipengine'] = {
        unequipSlot = function(slot, cont, why) unequips[#unequips + 1] = { slot, cont, why }; return true; end,
    };
    package.loaded['dlac\\dispatch'] = {
        stripBlocked = function() return nil; end,
        stripSlot = function(slot, ttl) strips[#strips + 1] = { slot, ttl }; return slot; end,
        stripRelease = function(slot) releases[#releases + 1] = slot; end,
    };
    vc._st().depositQ = {};
    pressUnequip = true;
    check('GVU9a renders through the Unequip & Store click', pcall(vui.render, 1, 75), true);
    pressUnequip = false;
    check('GVU9b exactly one strip armed, for Head, with a lease -- and no raw unequip',
          #strips == 1 and strips[1][1] == 'Head' and strips[1][2] == vui.LEASE and #unequips == 0, true);
    check('GVU9c ...and NO deposit is queued yet -- the store is pending on the client',
          #(vc._st().depositQ or {}) == 0 and vui._pendingStore ~= nil and vui._pendingStore.e.slot == 5, true);
    smallHits = {};
    check('GVU9d the pending row shows Storing... and takes no click', (function()
        pressUnequip = true;
        local ok = pcall(vui.render, 1, 75);
        pressUnequip = false;
        local h = table.concat(smallHits, '|');
        return ok and h:find('Storing...##gvus5', 1, true) ~= nil and h:find('Unequip & Store##gvus5', 1, true) == nil
           and #strips == 1 and #unequips == 0;
    end)(), true);
    -- the client still shows it worn: the beat waits, nothing leaves
    vui._pendingStore.at = 100;
    vui._clientViewOverride = function() return true, 5, 400; end;
    vui.pumpPending(100.5);
    check('GVU9e still worn on the client = still pending, no deposit',
          vui._pendingStore ~= nil and #(vc._st().depositQ or {}) == 0, true);
    -- the client shows it off: the settle runs, THEN exactly one deposit leaves
    vui._clientViewOverride = function() return false, 0, 400; end;
    vui.pumpPending(101.0);
    check('GVU9f off on the client but inside the settle = still pending',
          vui._pendingStore ~= nil and #(vc._st().depositQ or {}) == 0, true);
    vui.pumpPending(101.0 + vui.SETTLE + 0.01);   -- (+0.01: float slack on the settle edge)
    check('GVU9g after the settle exactly one deposit for bag 0 slot 5 leaves', (function()
        local q = vc._st().depositQ or {};
        return vui._pendingStore == nil and #q == 1 and #q[1].entries == 1
           and q[1].entries[1].container == 0 and q[1].entries[1].slot == 5;
    end)(), true);
    check('GVU9g2 the strip HOLDS through the deposit (no release until the answer)', #releases, 0);
    -- a never-applied unequip times out, stores nothing and lets the slot go
    vc._st().depositQ = {};
    vui._pendingStore = { e = vui._invOverride[2], worn = { equip = 4, label = 'Head' }, at = 200, strip = 'Head' };
    vui._clientViewOverride = function() return true, 5, 400; end;
    vui.pumpPending(200 + vui.TIMEOUT);
    check('GVU9h the client never showing it off = timeout, nothing stored, strip released',
          vui._pendingStore == nil and #(vc._st().depositQ or {}) == 0 and #releases == 1 and releases[1] == 'Head', true);
    -- the bag slot changing under it (another id) aborts, nothing stored
    vui._pendingStore = { e = vui._invOverride[2], worn = { equip = 4, label = 'Head' }, at = 300, strip = 'Head' };
    vui._clientViewOverride = function() return false, 0, 999; end;
    vui.pumpPending(300.1);
    check('GVU9i a different item in the bag slot = abort, nothing stored, strip released',
          vui._pendingStore == nil and #(vc._st().depositQ or {}) == 0 and #releases == 2, true);
    -- a LOCKED slot is refused in words, nothing armed
    package.loaded['dlac\\dispatch'].stripBlocked = function() return 'locked'; end;
    pressUnequip = true;
    pcall(vui.render, 1, 75);
    pressUnequip = false;
    check('GVU9j a locked slot arms nothing (refused in words)', #strips == 1 and vui._pendingStore == nil, true);
    package.loaded['dlac\\dispatch'] = savedDsp;
    package.loaded['dlac\\feature\\equipengine'] = savedEng;
    vui._clientViewOverride = nil;
    vui._wornOverride = nil;

    -- a Withdraw click queues exactly one wire request (nothing sends here:
    -- the pump is never called)
    pressWithdraw = true;
    check('GVU10 renders through the click', pcall(vui.render, 1, 75), true);
    pressWithdraw = false;
    check('GVU11 the click queued withdraw requests', #(vc._st().withdrawQ or {}) >= 1, true);

    -- WARDROBE PRESSURE, 2026-08-30 wording: a stubbed reconcile puts the
    -- pane under pressure (in "town" -- location resolves nothing here, and
    -- unknown reads as town), so the red words, the marking dialog and the
    -- Waiting-for-room section all render -- and no player-facing string
    -- says "shelf" any more.
    local savedFmt = package.loaded['dlac\\gear\\gearfmt'];
    local savedRec = package.loaded['dlac\\servers\\ascensionxi\\modules\\gearvault\\reconcile'];
    package.loaded['dlac\\gear\\gearfmt'] = {
        esc = function(s) return tostring(s or ''); end,
        textWrapped = function(col, s) IM.TextColored(col, s); end,
    };
    package.loaded['dlac\\servers\\ascensionxi\\modules\\gearvault\\reconcile'] = {
        pressure = function() return {
            over = 2, waiting = 1,
            waitingItems = { { itemId = 100, need = 1 } },
            mode = 'ask',
            candidates = { { key = 'k1', itemId = 100, count = 1, assigned = false,
                             identity = string.rep('\0', 24) } },
            pinned = {},
        }; end,
        cityBlocked = function() return false; end,
        freeSlots = function() return 0; end,
        wornNow = function() return {}; end,
        derivedIds = function() return {}; end,
    };
    package.loaded['dlac\\servers\\ascensionxi\\modules\\gearvault\\vaultui'] = nil;
    local vui2 = require('dlac\\servers\\ascensionxi\\modules\\gearvault\\vaultui');
    texts, smallHits, headers = {}, {}, {};
    check('GVU12 renders under wardrobe pressure', pcall(vui2.render, 1, 75), true);
    blob = table.concat(texts, '|');
    check('GVU13 the full-wardrobe words carry the count',
          blob:find('Mog Wardrobe is full: 3 equipment pieces cannot fit in.', 1, true) ~= nil, true);
    check('GVU13b ...and the withdraw advice', blob:find('Void Storage Warden', 1, true) ~= nil, true);
    check('GVU13c the marking dialog is offered',
          table.concat(smallHits, '|'):find('Choose what to remove', 1, true) ~= nil, true);
    check('GVU13d Waiting for room renders as a header',
          table.concat(headers, '|'):find('Waiting for room (1)', 1, true) ~= nil, true);
    check('GVU14 no player-facing "shelf" remains', (function()
        local all = (blob .. '|' .. table.concat(headers, '|') .. '|' .. table.concat(smallHits, '|')):lower();
        return all:find('shelf', 1, true) == nil;
    end)(), true);
    check('GVU14b the advice no longer says to keep using withdrawn gear from your bags',
          blob:find('keep using it from your bags', 1, true), nil);
    check('GVU14c ...it says a withdrawal alone frees no slot, and names the one-click way',
          blob:find('does not free its slot', 1, true) ~= nil
          and blob:find('Remove from layout and withdraw', 1, true) ~= nil, true);

    -- henkpoa/dlac#230, the reported shape: THF, Wardrobes 1-4 sized 29, 13,
    -- 17 and 6 holding 62, a 65-entry layout of which 3 are copies in the
    -- bags, and 2 set pieces waiting in the vault. "Mog Wardrobe is full"
    -- over "62/65" read as a lie: the words now say the LAYOUT is full and
    -- name the bag pieces; "full" stays only when the wardrobes really are.
    local NM = { [101] = 'Traveler\'s Mantle +1', [102] = 'Leaping Boots +1', [103] = 'Bastokan Ring' };
    local function nm(id) return NM[id] or ('Item' .. id); end
    local function bagEntry(i, id, loc)
        return { ordinal = 900 + i, itemId = id, instanceId = 6000 + i, count = 1,
                 kind = 0, state = 2, location = loc or 0, identity = string.rep('\0', 24) };
    end
    local liftBag = { bagEntry(1, 101), bagEntry(2, 102), bagEntry(3, 103) };
    check('GVU15 the reported case: the layout is full, the bag pieces are named',
          vui2.pressureWords({ over = 0, waiting = 2, units = 65, capacity = 65, bagHeld = liftBag }, 'THF', 3, nm),
          'Your THF layout fills all 65 wardrobe slots. 3 slots are kept for gear in your bags: '
          .. 'Traveler\'s Mantle +1, Leaping Boots +1, Bastokan Ring. '
          .. 'Remove those or other pieces from the layout to make room for 2 more from your sets.');
    check('GVU15b wardrobes physically full, nothing in the bags: "full" is the truth',
          vui2.pressureWords({ over = 0, waiting = 2, units = 65, capacity = 65, bagHeld = {} }, 'THF', 0, nm),
          'Mog Wardrobe is full: 2 equipment pieces cannot fit in.');
    check('GVU15c free slots and nothing in the bags: never "full"',
          vui2.pressureWords({ over = 0, waiting = 2, units = 65, capacity = 65, bagHeld = {} }, 'THF', 3, nm),
          'Your THF layout fills all 65 wardrobe slots. Remove pieces from the layout to make room for 2 more from your sets.');
    check('GVU15d wardrobes unreadable and nothing in the bags: the old words',
          vui2.pressureWords({ over = 0, waiting = 1, units = 65, capacity = 65 }, 'THF', nil, nm),
          'Mog Wardrobe is full: 1 equipment piece cannot fit in.');
    check('GVU15e the WAR "over" case: bag pieces named even with the wardrobes full',
          vui2.pressureWords({ over = 4, waiting = 0, units = 69, capacity = 65, bagHeld = liftBag }, 'WAR', 0, nm),
          'Your WAR layout holds 69 pieces for 65 wardrobe slots. 3 slots are kept for gear in your bags: '
          .. 'Traveler\'s Mantle +1, Leaping Boots +1, Bastokan Ring. '
          .. 'Remove 4 of those or other pieces from the layout to make it fit.');
    check('GVU15f singulars, the Recycle Bin, waiting on top of over, and no job name',
          vui2.pressureWords({ over = 1, waiting = 1, units = 66, capacity = 65, bagHeld = { bagEntry(1, 103, 17) } }, nil, 0, nm),
          'This job\'s layout holds 66 pieces for 65 wardrobe slots. 1 slot is kept for gear in your bags: '
          .. 'Bastokan Ring (Recycle Bin). Remove 1 of those or other pieces from the layout to make it fit. '
          .. '1 more from your sets is waiting for room.');
    check('GVU15g a long list names five and counts the rest', (function()
        local many = {};
        for i = 1, 7 do many[i] = bagEntry(i, 200 + i); end
        local w = vui2.pressureWords({ over = 0, waiting = 1, units = 64, capacity = 65, bagHeld = many }, 'THF', 1, nm);
        return w:find('fills 64 of your 65 wardrobe slots. 7 slots are kept for gear in your bags: '
            .. 'Item201, Item202, Item203, Item204, Item205 and 2 more.', 1, true) ~= nil;
    end)(), true);

    -- ...and the same in the tab: a readable wardrobe count (62/65), the THF
    -- layout on hand with its 3 bag entries, and the Lift-shaped verdict.
    local savedCore = AshitaCore;
    local function wardrobes(used)
        local max = { [8] = 29, [10] = 13, [11] = 17, [12] = 6 };
        AshitaCore = { GetMemoryManager = function() return {
            GetInventory = function() return {
                GetContainerCountMax = function(_, cid) return max[cid] or 0; end,
                GetContainerCount = function(_, cid) return used[cid] or 0; end,
            }; end,
        }; end };
    end
    local function bagCand(i, id) return { key = 'b' .. i, itemId = id, count = 1, assigned = true,
        bagHeld = true, location = 0, identity = string.rep('\0', 24) }; end
    local function shelfCand(i) return { key = 'w' .. i, itemId = 300 + i, count = 1, assigned = false,
        identity = string.rep('\0', 24) }; end
    local liftPressure = { over = 0, waiting = 2, units = 65, capacity = 65, bagHeld = liftBag,
        waitingItems = { { itemId = 104, need = 1 }, { itemId = 105, need = 1 } }, mode = 'ask',
        candidates = { bagCand(1, 101), bagCand(2, 102), bagCand(3, 103), shelfCand(1), shelfCand(2) },
        pinned = {} };
    package.loaded['dlac\\servers\\ascensionxi\\modules\\gearvault\\reconcile'].pressure = function() return liftPressure; end;
    vc.noteJob(6);
    vc.layoutCache = { job = 6, fresh = true, stamp = 901, entries = {
        { ordinal = 1, itemId = 300, instanceId = 5001, count = 1, kind = 0, state = 1, identity = string.rep('\0', 24) },
        liftBag[1], liftBag[2], liftBag[3] } };
    wardrobes({ [8] = 29, [10] = 13, [11] = 17, [12] = 3 });
    package.loaded['dlac\\servers\\ascensionxi\\modules\\gearvault\\vaultui'] = nil;
    local vui3 = require('dlac\\servers\\ascensionxi\\modules\\gearvault\\vaultui');
    local ticks = {};
    IM.Checkbox = function(label, buf) ticks[label] = buf[1]; return false; end;
    texts, smallHits, headers = {}, {}, {};
    pressLabel = 'Choose what to remove';
    check('GVU16 renders the reported case', pcall(vui3.render, 'THF', 75), true);
    pressLabel = nil;
    blob = table.concat(texts, '|');
    check('GVU16a the counter says what the empty slots are kept for',
          blob:find('Wardrobes 1-8: 62/65 -- 3 kept for gear in your bags', 1, true) ~= nil, true);
    check('GVU16b the banner names the bag pieces under THF', blob:find('Your THF layout fills all 65 wardrobe slots. '
          .. '3 slots are kept for gear in your bags: Item101, Item102, Item103.', 1, true) ~= nil, true);
    check('GVU16c ...and never says the wardrobe is full', blob:find('Mog Wardrobe is full', 1, true), nil);
    check('GVU16d the dialog pre-ticks the bag pieces first, and only what is needed', (function()
        local m = vui3._marks or {};
        return m.b1 and m.b1[1] == true and m.b2 and m.b2[1] == true and m.b3 and m.b3[1] == false
           and m.w1 and m.w1[1] == false and m.w2 and m.w2[1] == false;
    end)(), true);
    check('GVU16e the dialog tags a bag piece [In bags]', blob:find('Item101  [In bags]', 1, true) ~= nil, true);
    check('GVU16f ...and a wardrobe piece carries no tag', blob:find('Item301  [', 1, true), nil);
    vui3._evictOpen, vui3._marks = false, {};
    -- the wardrobes really full and nothing in the bags: "full" is the truth
    liftPressure.bagHeld = {};
    vc.layoutCache.entries = { vc.layoutCache.entries[1] };
    vc.layoutCache.stamp = 902;
    wardrobes({ [8] = 29, [10] = 13, [11] = 17, [12] = 6 });
    package.loaded['dlac\\servers\\ascensionxi\\modules\\gearvault\\vaultui'] = nil;
    vui3 = require('dlac\\servers\\ascensionxi\\modules\\gearvault\\vaultui');
    texts = {};
    check('GVU17 renders the physically full case', pcall(vui3.render, 'THF', 75), true);
    blob = table.concat(texts, '|');
    check('GVU17a no suffix on the counter without bag pieces', blob:find('Wardrobes 1-8: 65/65|', 1, true) ~= nil, true);
    check('GVU17b "full" when the wardrobes are', blob:find('Mog Wardrobe is full: 2 equipment pieces cannot fit in.', 1, true) ~= nil, true);
    IM.Checkbox = nil;
    AshitaCore = savedCore;
    vc.noteJob(1);
    package.loaded['dlac\\gear\\gearfmt'] = savedFmt;
    package.loaded['dlac\\servers\\ascensionxi\\modules\\gearvault\\reconcile'] = savedRec;

    IM.TextWrapped = function(s) texts[#texts + 1] = tostring(s); end;
    -- Instance review controls target the old row and the selected copy.
    vc._reset(); vc.noteJob(1);
    vc.limits = { instances = true, maxLookup = 41 };
    vc.mirror = { rows = { { rowId = 77, itemId = 100, instanceId = 55, qty = 1,
        identity = string.char(1) .. string.rep('\0', 11) .. '1200' .. string.rep('\0', 8) } },
        counts = { [100] = 1 }, fresh = true, stamp = 55 };
    vc.layoutCache = { job = 1, fresh = true, stamp = 55, entries = {
        { ordinal = 8, itemId = 100, count = 0, kind = 2, state = 2, identity = string.rep('\0', 24) } } };
    vc.lost = { entries = { { itemId = 100, instanceId = 54, state = 3 } }, fresh = true };
    texts, smallHits = {}, {};
    IM.SmallButton = function(label) smallHits[#smallHits + 1] = label; return false; end;
    check('GVI1 review and lost panels render', pcall(vui.render, 1, 75), true);
    check('GVI2 EXP signature is not labelled as augments', table.concat(texts, '|'):find('[aug]', 1, true), nil);
    check('GVI3 missing row offers explicit bind', table.concat(smallHits, '|'):find('##gvbind8:55', 1, true) ~= nil, true);
    check('GVI4 missing row offers dismiss', table.concat(smallHits, '|'):find('##gvdismiss8', 1, true) ~= nil, true);
    local oldSet = vc.requestLayoutSet; local edit;
    vc.requestLayoutSet = function(e) edit = e; return true; end;
    IM.SmallButton = function(label) return label:find('##gvbind8:55', 1, true) ~= nil; end;
    check('GVI5 binding click renders', pcall(vui.render, 1, 75), true);
    check('GVI6 bind targets ordinal and selected instance', edit and edit.ordinal == 8 and edit.instanceId == 55 and edit.verb == vc.verb.BIND, true);
    edit = nil;
    IM.SmallButton = function(label) return label:find('##gvdismiss8', 1, true) ~= nil; end;
    vui.render(1, 75);
    check('GVI7 dismiss targets only the legacy row', edit and edit.ordinal == 8 and edit.selector == 2 and edit.verb == vc.verb.REMOVE, true);
    vc.requestLayoutSet = oldSet;
    check('GVI8 review tree is balanced', depth.tree, 0);
    -- A retained instance outside the vault must be visibly distinct from
    -- available copies; returning it to the shelf removes the warning.
    vc.layoutCache = { job = 1, fresh = true, stamp = 56, entries = {
        { ordinal = 9, itemId = 100, instanceId = 55, kind = 0, state = 2, count = 1, identity = vc.ZERO24 } } };
    texts = {}; local warnings = {};
    local oldTooltip = IM.SetTooltip;
    IM.SetTooltip = function(s) warnings[#warnings + 1] = s; end;
    IM.SmallButton = function() return false; end;
    vui.render(1, 75);
    check('GVI9 outside layout copy is marked In bags', table.concat(texts, '|'):find('[In bags]', 1, true) ~= nil, true);
    check('GVI10 outside hover explains recovery', table.concat(warnings, '|'):find('Store this copy at a Void Storage Warden', 1, true) ~= nil, true);
    check('GVI10b ...and that it keeps an empty slot until the entry goes (#230)', (function()
        local w = table.concat(warnings, '|');
        return w:find('keeps a wardrobe slot, which stays', 1, true) ~= nil
           and w:find('Remove the entry to free its slot', 1, true) ~= nil;
    end)(), true);
    vc.layoutCache.entries[1].location = 17; vc.layoutCache.stamp = 56.5;
    texts, warnings = {}, {}; vui.render(1, 75);
    check('GVI discarded recoverable copy is marked Recycle Bin', table.concat(texts, '|'):find('[Recycle Bin]', 1, true) ~= nil, true);
    check('GVI discarded copy is not described as In bags', table.concat(texts, '|'):find('[In bags]', 1, true), nil);
    check('GVI discarded hover explains recovery', table.concat(warnings, '|'):find('Recover it', 1, true) ~= nil, true);
    vc.layoutCache.entries[1].state = 1; vc.layoutCache.stamp = 57;
    texts = {}; vui.render(1, 75);
    check('GVI11 returning the copy clears In bags', table.concat(texts, '|'):find('[In bags]', 1, true), nil);
    IM.SetTooltip = oldTooltip;

    -- Right click opens at parent scope, and sets must be activated before
    -- the layout write. A failed set edit must never move the item.
    local rec = require('dlac\\servers\\ascensionxi\\modules\\gearvault\\reconcile');
    local oldBlocked = rec.retireBlocked;
    rec.retireBlocked = function() return nil; end;
    local svc = package.loaded['dlac\\ui\\uihost'].services;
    local sequence = {};
    svc.removeGearFromSets = function() sequence[#sequence + 1] = 'sets'; return true; end;
    vc.layoutCache.entries[1].state = 0; vc.layoutCache.stamp = 58;
    local oldBusy, oldReq = vc.layoutBusy, vc.requestLayoutSet;
    vc.noteJob(1);
    vc.layoutBusy = function() return false; end;
    vc.requestLayoutSet = function(e, cb)
        sequence[#sequence + 1] = 'remove:' .. tostring(e.instanceId);
        cb(vc.code.OK); return true;
    end;
    IM.IsMouseClicked = function(button) return button == 1; end;
    local oldOpen, oldSelect = IM.OpenPopup, IM.Selectable;
    local popupAtParent = false;
    IM.OpenPopup = function(id) if id == '##gv-layout-actions' then popupAtParent = depth.child == 0; end end;
    IM.Selectable = function(label) return label == 'Remove from sets and send to gear vault'; end;
    vui.render(1, 75);
    check('GVI12 context popup is opened outside children', popupAtParent, true);
    check('GVI13 set update precedes exact-copy removal', table.concat(sequence, ','), 'sets,remove:55');
    local oldWithdraw = vc.requestWithdraw;
    local withdrawn;
    vc.requestWithdraw = function(rows) withdrawn = rows; return true; end;
    sequence = {};
    vui.retireLayoutEntry(vc.layoutCache.entries[1], true);
    check('GVI withdrawal waits for fresh vault', vui._pendingWithdraw ~= nil and withdrawn == nil, true);
    local oldRows, oldFresh = vc.mirror.rows, vc.mirror.fresh;
    vc.mirror.rows = { { instanceId = 56, itemId = 100, rowId = 800, qty = 1 },
        { instanceId = 55, itemId = 100, rowId = 801, qty = 1 } };
    vc.mirror.fresh = true;
    vui.pumpPending();
    check('GVI withdrawal selects exact retired copy', withdrawn and withdrawn[1].rowId, 801);
    check('GVI withdrawal moves one copy', withdrawn and withdrawn[1].qty, 1);
    vc.requestWithdraw = oldWithdraw;
    vc.mirror.rows, vc.mirror.fresh = oldRows, oldFresh;
    sequence = {};
    svc.removeGearFromSets = function() return false, 'save failed'; end;
    vui.retireLayoutEntry(vc.layoutCache.entries[1]);
    check('GVI14 failed set update sends no vault edit', #sequence, 0);
    check('GVI15 set failure is visible', vui._lastResult().text, 'save failed');
    local oldAt, oldLookup, oldDeposit = vc.instanceAt, vc.requestLookup, vc.requestDeposit;
    local oldDispatch = package.loaded['dlac\\dispatch'];
    local released = 0;
    package.loaded['dlac\\dispatch'] = {
        stripBlocked = function() return nil; end,
        stripSlot = function() return 'Head'; end,
        stripRelease = function() released = released + 1; end,
    };
    vc.instanceAt = function() return { instanceId = 55 }; end;
    svc.removeGearFromSets = function() sequence[#sequence + 1] = 'sets'; return true; end;
    local entry = vc.layoutCache.entries[1];
    entry.state, entry.location, entry.slot = 1, 8, 1;
    vui._wornOverride = { [8 * 256 + 1] = { equip = 4, label = 'Head' } };
    vui._clientViewOverride = function() return false, 0, 100; end;
    sequence = {};
    vui.retireLayoutEntry(entry);
    local pendingAt = vui._pendingStore and vui._pendingStore.at or 0;
    check('GVI16 worn retirement waits for unequip', vui._pendingStore ~= nil, true);
    vc.noteJob(2); -- old cached job is still 1: this was the race
    vui.pumpPending(pendingAt + 1); vui.pumpPending(pendingAt + 2);
    check('GVI17 job edge cancels delayed removal', table.concat(sequence, ','), 'sets');
    check('GVI18 cancellation releases the strip lease', released, 1);
    vc.noteJob(1); vc.layoutCache.fresh = true;
    entry.state, entry.location, entry.slot = 2, 0, 2;
    vui._wornOverride = {};
    local lookupReply, deposited;
    vc.requestLookup = function(_, cb) lookupReply = cb; return true; end;
    vc.requestDeposit = function(entries) deposited = entries; return true; end;
    sequence = {}; vui.retireLayoutEntry(entry);
    check('GVI19 outside retirement waits for verified lookup', lookupReply ~= nil and deposited == nil, true);
    lookupReply({ { instanceId = 55 } });
    check('GVI20 deposit carries copy guard', deposited and deposited[1].expectedInstanceId, 55);
    -- The first right-click acts (Henrik, 2026-10-12: it stopped once and
    -- wanted a second click while the layout re-read or the slot's lookup
    -- was out). It waits for those answers, then carries on by itself.
    local known, asked, relaid = nil, {}, 0;
    vc.instanceAt = function(c, s, id) asked[#asked + 1] = c .. ':' .. s .. ':' .. id; return known; end;
    local oldRelay = vc.requestLayout;
    vc.requestLayout = function() relaid = relaid + 1; return true; end;
    entry.state, entry.location, entry.slot = 1, 8, 3;
    vc.layoutCache.fresh = false;
    sequence = {}; vui.retireLayoutEntry(entry, true);
    check('GVI21 a re-reading layout makes the click wait, not refuse',
        vui._pendingRetire ~= nil and #sequence == 0 and relaid > 0, true);
    check('GVI21b the wait is a quiet tab line',
        vui._lastResult().text == 'checking where this copy is...' and not vui._lastResult().err, true);
    vc.layoutCache.fresh = true;
    vui.pumpPending();
    check('GVI22 an unknown slot keeps waiting and asks for it',
        vui._pendingRetire ~= nil and #sequence == 0 and asked[#asked] == '8:3:100', true);
    vui.retireLayoutEntry(entry, true);
    check('GVI23 a second click while waiting does not double the move',
        vui._lastResult().text, 'wait for the current gear move to finish');
    known = { instanceId = 55 };
    vc.layoutBusy = function() return true; end;
    vui.pumpPending();
    check('GVI24 another gear move goes first', vui._pendingRetire ~= nil and #sequence == 0, true);
    vc.layoutBusy = function() return false; end;
    local withdrawn2;
    vc.requestWithdraw = function(rows) withdrawn2 = rows; return true; end;
    vui.pumpPending();
    check('GVI25 the answer in, the same click carries on', table.concat(sequence, ','), 'sets,remove:55');
    check('GVI25b ...on into the withdraw',
        vui._pendingRetire == nil and (vui._pendingWithdraw ~= nil or withdrawn2 ~= nil), true);
    vui._pendingWithdraw = nil; vc.requestWithdraw = oldWithdraw;
    known = nil; sequence = {};
    vui.retireLayoutEntry(entry, true);
    vui._pendingRetire.at = os.clock() - vui.RETIRE_WAIT - 1;
    vui.pumpPending();
    check('GVI26 a wait with no answer gives up in words', vui._pendingRetire == nil and #sequence == 0
        and vui._lastResult().text == 'no answer from the vault; nothing moved -- try again', true);
    vui.retireLayoutEntry(entry, true);
    vc.noteJob(2); vui.pumpPending();
    check('GVI27 a job change cancels the wait', vui._pendingRetire == nil and #sequence == 0
        and vui._lastResult().text == 'job, profile or zone changed; gear move cancelled', true);
    vc.noteJob(1); vc.layoutCache.fresh = true;
    asked = {}; vc.layoutCache.stamp = 59;
    IM.Selectable = function() return false; end;
    vui.render(1, 75);
    check('GVI28 the menu asks for the slot as it opens', asked[1], '8:3:100');
    entry.state = 0; vc.layoutCache.stamp = 60; asked = {};
    vui.render(1, 75);
    check('GVI28b a copy in the vault asks nothing', #asked, 0);
    -- Remove from layout and withdraw (#230): the sets keep the piece, only
    -- this job's entry goes. A copy already in the bags moves nothing: no
    -- lookup, no strip (worn from the bags or not), no withdraw.
    local reasons, withdrawn3 = {}, nil;
    vc.requestLayoutSet = function(e, cb)
        sequence[#sequence + 1] = 'remove:' .. tostring(e.instanceId);
        reasons[#reasons + 1] = e.reason;
        cb(vc.code.OK); return true;
    end;
    vc.requestWithdraw = function(rows) withdrawn3 = rows; return true; end;
    local oldDerived = rec.derivedIds;
    rec.derivedIds = function() return { [100] = true }; end;
    local usgMod = require('dlac\\servers\\ascensionxi\\modules\\gearvault\\usage');
    usgMod.unexclude(usgMod.keyOf(100, nil));
    local strips = 0;
    package.loaded['dlac\\dispatch'].stripSlot = function() strips = strips + 1; return 'Head'; end;
    entry.state, entry.location, entry.slot = 2, 0, 4;
    vui._wornOverride = { [4] = { equip = 4, label = 'Head' } };   -- worn, from the bags
    known, asked, sequence = nil, {}, {};
    vc.layoutCache.fresh = true;
    vui.retireLayoutEntry(entry, true, true);
    check('GVI29 a bag copy, sets kept: only its entry goes, at once', table.concat(sequence, ','), 'remove:55');
    check('GVI29a ...with no lookup, no strip and no withdraw',
        #asked == 0 and strips == 0 and withdrawn3 == nil and vui._pendingWithdraw == nil, true);
    check('GVI29b ...sent as a layout removal', reasons[1], 'remove-from-layout');
    check('GVI29c ...tombstoned, since the sets still name it', usgMod.isExcluded(usgMod.keyOf(100, nil)), true);
    check('GVI29d ...and said plainly', vui._lastResult().text,
        'Item100 removed from the layout; it stays in your bags and its slot is free');
    -- a copy in the wardrobe: the entry goes, then the vault hands it over
    usgMod.unexclude(usgMod.keyOf(100, nil));
    local setsEdits = 0;
    svc.removeGearFromSets = function() setsEdits = setsEdits + 1; return true; end;
    entry.state, entry.location, entry.slot = 1, 8, 3;
    vui._wornOverride = {};
    known, sequence, reasons = { instanceId = 55 }, {}, {};
    vui.retireLayoutEntry(entry, true, true);
    check('GVI30 a wardrobe copy, sets kept: no set edit, the entry goes',
        setsEdits == 0 and table.concat(sequence, ','), 'remove:55');
    check('GVI30a ...then the withdraw waits for the vault', vui._pendingWithdraw ~= nil and withdrawn3 == nil, true);
    check('GVI30b ...in words', vui._lastResult().text, 'Item100 removed from the layout; waiting for the vault before withdrawing');
    local oldRows2, oldFresh2 = vc.mirror.rows, vc.mirror.fresh;
    vc.mirror.rows = { { instanceId = 55, itemId = 100, rowId = 801, qty = 1 } };
    vc.mirror.fresh = true;
    vui.pumpPending();
    check('GVI30c ...and withdraws that exact copy', withdrawn3 and withdrawn3[1].rowId, 801);
    vc.mirror.rows, vc.mirror.fresh = oldRows2, oldFresh2;
    vui._pendingWithdraw = nil;
    -- the menu offers it, and it keeps the sets
    usgMod.unexclude(usgMod.keyOf(100, nil));
    entry.state, entry.location, entry.slot = 2, 0, 4;
    IM.Selectable = function(label) return label == 'Remove from layout and withdraw'; end;
    sequence, reasons = {}, {}; vc.layoutCache.stamp = 61;
    vui.render(1, 75);
    check('GVI31 the menu\'s Remove from layout and withdraw keeps the sets',
        setsEdits == 0 and reasons[1], 'remove-from-layout');
    IM.Selectable = function() return false; end;
    usgMod.unexclude(usgMod.keyOf(100, nil));
    rec.derivedIds = oldDerived;
    vc.requestWithdraw = oldWithdraw;
    vc.requestLayout = oldRelay;
    vui._wornOverride, vui._clientViewOverride = nil, nil;
    package.loaded['dlac\\dispatch'] = oldDispatch;
    vc.instanceAt, vc.requestLookup, vc.requestDeposit = oldAt, oldLookup, oldDeposit;
    svc.removeGearFromSets = nil;
    rec.retireBlocked = oldBlocked;
    vc.layoutBusy, vc.requestLayoutSet = oldBusy, oldReq;
    IM.OpenPopup, IM.Selectable = oldOpen, oldSelect;
    IM.IsMouseClicked = function() return false; end;

    -- THE VAULT LIST'S FILTERS (ticket AXI-103): the button, the dropdown,
    -- the hidden-rows line and Show all, through the real tab. The rules
    -- themselves are tests/gearvault_filters.lua.
    do
        usgMod._reset();
        local oldLookup3 = svc.lookupById;
        svc.lookupById = function(id)
            if id == 200 then
                return { Id = id, Name = 'Item' .. id, Slot = 'Main', Category = 'Sword', Level = 60, Jobs = { 'BLM' } };
            end
            return { Id = id, Name = 'Item' .. id, Slot = 'Body', Level = 10, Jobs = { 'WAR' } };
        end;
        -- earlier sections left their own button and checkbox stubs behind
        local oldSmall3, oldCheck3 = IM.SmallButton, IM.Checkbox;
        IM.SmallButton = function(label)
            smallHits[#smallHits + 1] = tostring(label);
            return pressLabel ~= nil and tostring(label):find(pressLabel, 1, true) ~= nil;
        end;
        IM.Checkbox = function(label, buf)
            if pressCheck ~= nil and tostring(label):find(pressCheck, 1, true) ~= nil then
                buf[1] = not buf[1];
                return true;
            end
            return false;
        end;
        vc.noteJob(1);   -- WAR
        vc.mirror.rows = {
            { rowId = 1, itemId = 100, qty = 1, identity = string.rep('\0', 24) },
            { rowId = 2, itemId = 200, qty = 1, identity = string.rep('\0', 24) },
        };
        vc.mirror.fresh = true;
        vc.mirror.stamp = (vc.mirror.stamp or 0) + 100;
        local function frame()
            texts, smallHits = {}, {};
            local ok, err = pcall(vui.render, 1, 75);
            return ok, table.concat(smallHits, '|'), table.concat(texts, '|'), err;
        end
        vui._setFilters({ job = false, hq = false, hobby = 'show', lvMin = 1, lvMax = 75 });
        local okF, hits, said = frame();
        check('GVF1 the tab renders with the Filters dropdown open', okF, true);
        check('GVF1a the button is plain while no filter is on', ('|' .. hits):find('|Filters###gvfilt', 1, true) ~= nil, true);
        check('GVF1b both vault rows show',
            hits:find('Withdraw##gvw1', 1, true) ~= nil and hits:find('Withdraw##gvw2', 1, true) ~= nil, true);
        check('GVF1c nothing is called hidden', said:find('hidden by filters', 1, true), nil);
        check('GVF1d no Clear button while nothing is on', hits:find('Clear filters', 1, true), nil);

        vui._setFilters({ job = false, hq = false, hobby = 'show', lvMin = 1, lvMax = 20 });
        okF, hits, said = frame();
        check('GVF2 a level range renders', okF, true);
        check('GVF2a the button counts the filter', hits:find('Filters (1)###gvfilt', 1, true) ~= nil, true);
        check('GVF2b the Lv60 sword is held back, the Lv10 body stays',
            hits:find('Withdraw##gvw1', 1, true) ~= nil and hits:find('Withdraw##gvw2', 1, true) == nil, true);
        check('GVF2c the list says how many it hides', said:find('1 hidden by filters', 1, true) ~= nil, true);
        check('GVF2d the choice is stored for the character', usgMod.filters().lvMax, 20);

        pressLabel = 'Show all##gvfallV';
        frame();
        pressLabel = nil;
        check('GVF3 Show all turns every filter off', usgMod.filters().lvMax, 75);
        okF, hits, said = frame();
        check('GVF3a and the sword is back', hits:find('Withdraw##gvw2', 1, true) ~= nil, true);

        pressCheck = 'gvfjob';
        frame();
        pressCheck = nil;
        check('GVF4 ticking the job box sets the filter', vui._filters().job, true);
        okF, hits, said = frame();
        check('GVF4a a BLM sword is hidden from a WAR',
            hits:find('Withdraw##gvw1', 1, true) ~= nil and hits:find('Withdraw##gvw2', 1, true) == nil, true);
        vc.noteJob(4);   -- BLM: the filter follows the job
        okF, hits, said = frame();
        check('GVF4b and the WAR body from a BLM',
            hits:find('Withdraw##gvw2', 1, true) ~= nil and hits:find('Withdraw##gvw1', 1, true) == nil, true);
        vc.noteJob(1);

        pressLabel = 'Hide###gvfhob_hide';
        frame();
        pressLabel = nil;
        check('GVF5 the crafting gear buttons set their mode', vui._filters().hobby, 'hide');
        pressLabel = 'Clear filters##gvfclr';
        frame();
        pressLabel = nil;
        check('GVF6 Clear filters turns them all off',
            vui._filters().job == false and vui._filters().hobby == 'show', true);

        svc.lookupById = oldLookup3;
        IM.SmallButton, IM.Checkbox = oldSmall3, oldCheck3;
        usgMod._reset();
    end

    -- ADD TO MOG WARDROBE ON ALL MW LAYOUTS, OR ON THE JOBS THAT CAN USE IT
    -- (AXI-258, "Scale mail is usable on 10 jobs"): the vault row's menu
    -- offers both, each asks its own layouts, the active job's request is left
    -- to the layout engine, and a piece whose jobs are unknown goes nowhere.
    do
        usgMod._reset();
        local oldLookup4, oldSet4, oldSave4, oldMode4 = svc.lookupById, vc.requestLayoutSet, usgMod.save, vc.instanceMode;
        local oldSelect4, oldClick4, oldTip4, oldCache4 = IM.Selectable, IM.IsMouseClicked, IM.SetTooltip, vc.layoutCache;
        local records = {
            [12560] = { Id = 12560, Name = 'Scale Mail', Slot = 'Body', Level = 10,
                Jobs = { 'WAR', 'RDM', 'PLD', 'DRK', 'BST', 'RNG', 'SAM', 'DRG', 'BLU', 'RUN' } },
            [13112] = { Id = 13112, Name = 'Rabbit Charm', Slot = 'Body', Level = 7, Jobs = { 'All' } },
            [16000] = { Id = 16000, Name = 'Black Robe', Slot = 'Body', Level = 1, Jobs = { 'BLM' } },
            [12345] = { Id = 12345, Name = 'Old Record', Slot = 'Body', Level = 1 },   -- no job list
        };
        svc.lookupById = function(id) return records[id]; end;
        local sent, replies = {}, {};
        vc.requestLayoutSet = function(edit, cb) sent[#sent + 1] = edit; replies[#replies + 1] = cb; return true; end;
        vc.instanceMode = function() return true; end;
        local saves = true;
        usgMod.save = function() return saves; end;
        vc.layoutCache = { job = 7, fresh = true, stamp = 900, entries = {} };
        local function piece(itemId, instanceId)
            local r = { rowId = instanceId, itemId = itemId, instanceId = instanceId, qty = 1, identity = string.rep('\0', 24) };
            vc.mirror.rows = { r };
            vc.mirror.fresh = true;
            vc.mirror.stamp = (vc.mirror.stamp or 0) + 1;
            sent, replies = {}, {};
            usgMod._reset();
            return r;
        end
        local function jobsSent(verb)
            local out = {};
            for _, e in ipairs(sent) do
                if e.verb == (verb or vc.verb.ADD) then out[#out + 1] = tostring(e.job); end
            end
            return table.concat(out, ',');
        end
        local function jobsQueued()
            local out = {};
            for job = 1, 22 do
                if next(usgMod.manualFor(job)) ~= nil then out[#out + 1] = tostring(job); end
            end
            return table.concat(out, ',');
        end
        local SCALE = '1,5,7,8,9,11,12,14,16,22';
        local ALL22 = '1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22';

        -- the menu, through the real tab: a right-click on the one vault row
        vc.noteJob(7);   -- PLD, one of Scale Mail's jobs
        piece(12560, 501);
        usgMod.exclude({ usgMod.keyOf(12560, nil) });
        local offered, tips = {}, {};
        IM.Selectable = function(label)
            offered[#offered + 1] = tostring(label);
            return label == 'Add to Mog Wardrobe on MW Layouts of jobs that can use it';
        end;
        IM.SetTooltip = function(s) tips[#tips + 1] = tostring(s); end;
        IM.IsMouseClicked = function(button) return button == 1; end;
        check('GVA1 the tab renders with the vault menu open', pcall(vui.render, 7, 75), true);
        IM.IsMouseClicked = oldClick4;
        local menu = table.concat(offered, '|');
        check('GVA1a the menu keeps Add to Mog Wardrobe on all MW Layouts',
            menu:find('Add to Mog Wardrobe on all MW Layouts', 1, true) ~= nil, true);
        check('GVA1b ...and offers the jobs that can use it beside it',
            menu:find('Add to Mog Wardrobe on MW Layouts of jobs that can use it', 1, true) ~= nil, true);
        check('GVA1c its hover names those jobs', table.concat(tips, '|'):find(
            'Pin this copy in the layout of each job that can use it:\nWAR, RDM, PLD, DRK, BST, RNG, SAM, DRG, BLU, RUN.', 1, true) ~= nil, true);
        local doneLine = vui._lastResult();
        local doneSent = jobsSent();
        local function hoverOn(itemId, instanceId)
            local saveRows, saveSent, saveReplies = vc.mirror.rows, sent, replies;
            vc.mirror.rows = { { rowId = instanceId, itemId = itemId, instanceId = instanceId, qty = 1,
                identity = string.rep('\0', 24) } };
            vc.mirror.stamp = (vc.mirror.stamp or 0) + 1;
            tips = {};
            IM.Selectable = function() return false; end;
            IM.IsMouseClicked = function(button) return button == 1; end;
            pcall(vui.render, 7, 75);
            IM.IsMouseClicked = oldClick4;
            vc.mirror.rows, sent, replies = saveRows, saveSent, saveReplies;
            return table.concat(tips, '|');
        end
        check('GVA1d an all-jobs piece\'s hover says it matches all MW Layouts', hoverOn(13112, 601):find(
            'Every job can use this piece, so this is the same as all MW Layouts.', 1, true) ~= nil, true);
        check('GVA1e a piece without a job list says it goes nowhere', hoverOn(12345, 602):find(
            'dlac does not know which jobs can use this piece, so this adds it nowhere.', 1, true) ~= nil, true);
        check('GVA1f hovering sends nothing and changes no line', jobsSent() == doneSent and vui._lastResult() == doneLine, true);
        check('GVA2 the pick asks the other nine layouts now, the active job\'s not',
            jobsSent(), '1,5,8,9,11,12,14,16,22');
        check('GVA2a ...each an add of that copy, pinned', (function()
            for _, e in ipairs(sent) do
                if e.instanceId ~= 501 or e.itemId ~= 12560 or e.count ~= 1 or e.pinned ~= true then return false; end
            end
            return #sent == 9;
        end)(), true);
        check('GVA2b all ten are remembered, PLD\'s for the layout engine', jobsQueued(), SCALE);
        check('GVA2c the piece leaves the bench', usgMod.isExcluded(usgMod.keyOf(12560, nil)), false);
        check('GVA2d the line says how many layouts', vui._lastResult().text,
            'Item12560 requested and pinned for 10 MW layouts (every job that can use it). Full layouts wait for room');
        check('GVA2e ...as a result, not an error', vui._lastResult().err, false);
        -- the answers: an add clears that job's request, a copy already
        -- there is pinned instead, and its pin clears the request
        local function answer(i, code) if replies[i] ~= nil then replies[i](code); end end
        answer(1, vc.code.OK);
        answer(2, vc.code.ALREADY_BOUND);
        check('GVA3 an accepted add forgets WAR\'s request', jobsQueued(), '5,7,8,9,11,12,14,16,22');
        check('GVA3a a copy already in RDM\'s layout is pinned', jobsSent(vc.verb.PIN), '5');
        answer(#replies, vc.code.OK);
        check('GVA3b ...and the pin forgets RDM\'s request', jobsQueued(), '7,8,9,11,12,14,16,22');

        -- the active job cannot use it: every usable layout is asked now
        vc.noteJob(4);   -- BLM
        vui.addToUsableLayouts(piece(12560, 502));
        check('GVA4 on BLM all ten layouts are asked', jobsSent(), SCALE);
        check('GVA4a ...and BLM is neither asked nor remembered', jobsQueued(), SCALE);

        -- one job: the line says layout
        vc.noteJob(1);
        vui.addToUsableLayouts(piece(16000, 503));
        check('GVA5 a BLM-only piece goes to the BLM layout alone', jobsSent() .. '/' .. jobsQueued(), '4/4');
        check('GVA5a the line counts one layout', vui._lastResult().text,
            'Item16000 requested and pinned for 1 MW layout (every job that can use it). Full layouts wait for room');

        -- every job: the same layouts as all MW Layouts
        vui.addToUsableLayouts(piece(13112, 504));
        check('GVA6 an all-jobs piece asks every layout but the active job\'s',
            jobsSent(), '2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22');
        check('GVA6a ...and remembers all 22', jobsQueued(), ALL22);
        check('GVA6b ...counted', vui._lastResult().text,
            'Item13112 requested and pinned for 22 MW layouts (every job that can use it). Full layouts wait for room');

        -- the existing action is unchanged: all 22, whatever the jobs
        vc.noteJob(7);
        vui.addToAllLayouts(piece(12560, 505));
        check('GVA7 all MW Layouts still asks every layout but the active job\'s',
            jobsSent(), '1,2,3,4,5,6,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22');
        check('GVA7a ...remembers all 22', jobsQueued(), ALL22);
        check('GVA7b ...and says so as before', vui._lastResult().text,
            'Item12560 requested and pinned for all MW layouts; full layouts wait for room');

        -- refusals: nothing is sent and nothing is remembered
        vui.addToUsableLayouts(piece(12345, 506));
        check('GVA8 a record without a job list goes nowhere', jobsSent() .. '/' .. jobsQueued(), '/');
        check('GVA8a ...in words', vui._lastResult().text,
            'Item12345: dlac does not know which jobs can use it, so nothing was added');
        check('GVA8b ...as an error', vui._lastResult().err, true);
        vui.addToUsableLayouts(piece(999, 507));
        check('GVA8c no record at all goes nowhere either', jobsSent() .. '/' .. jobsQueued(), '/');
        check('GVA8d ...in the same words', vui._lastResult().text,
            'Item999: dlac does not know which jobs can use it, so nothing was added');
        local stale = piece(12560, 508);
        vc.mirror.fresh = false;
        vui.addToUsableLayouts(stale);
        check('GVA9 a vault being re-read is refused', jobsSent() .. '/' .. jobsQueued(), '/');
        check('GVA9a ...naming these layouts', vui._lastResult().text,
            'refresh the vault before adding this copy to the layouts of the jobs that can use it');
        saves = false;
        vui.addToUsableLayouts(piece(12560, 509));
        check('GVA10 an unsaved request sends nothing', jobsSent(), '');
        check('GVA10a ...and says so', vui._lastResult().text, 'could not save the pending layout additions');
        saves = true;

        svc.lookupById, vc.requestLayoutSet, usgMod.save, vc.instanceMode = oldLookup4, oldSet4, oldSave4, oldMode4;
        IM.Selectable, IM.SetTooltip, vc.layoutCache = oldSelect4, oldTip4, oldCache4;
        vc.noteJob(1);
        usgMod._reset();
    end

    vc._reset();
    for _, k in ipairs(NAMES) do package.loaded[k] = saved[k]; end
end)();

-- ---------------------------------------------------------------------------
-- SCH. The first-run server chooser (ui/serverchoose.lua, 2026-08-30):
--      renders only while serverpack.needsChoice() holds, offers every
--      installed pack, and a click writes the choice + queues the reload.
-- ---------------------------------------------------------------------------
(function()
    local texts, buttons, press = {}, {}, nil;
    local began = 0;
    local IM = {
        Begin = function() began = began + 1; return true; end,
        End = function() end,
        Text = function(s) texts[#texts + 1] = tostring(s); end,
        TextColored = function(_, s) texts[#texts + 1] = tostring(s); end,
        Separator = function() end,
        SetNextWindowPos = function() end,
        Button = function(label)
            buttons[#buttons + 1] = tostring(label);
            return press ~= nil and tostring(label):find(press, 1, true) ~= nil;
        end,
    };
    local wrote, queued = nil, {};
    local SP = {
        needsChoice = function() return true; end,
        installed = function() return { { id = 'cexi', name = 'CatsEyeXI' },
                                        { id = 'ascensionxi', name = 'AscensionXI' } }; end,
        writeChoice = function(id) wrote = id; return true; end,
    };
    local savedIM = package.loaded['imgui'];
    local savedSP = package.loaded['dlac\\gear\\serverpack'];
    local savedCore = AshitaCore;
    package.loaded['imgui'] = IM;
    package.loaded['dlac\\gear\\serverpack'] = SP;
    package.loaded['dlac\\ui\\serverchoose'] = nil;
    AshitaCore = { GetChatManager = function()
        return { QueueCommand = function(_, _mode, c) queued[#queued + 1] = tostring(c); end };
    end };

    local sc = require('dlac\\ui\\serverchoose');
    check('SCH1 the chooser renders while a choice is owed', pcall(sc.render), true);
    check('SCH2 ...opening its window', began >= 1, true);
    check('SCH3 ...offering every installed pack',
          table.concat(buttons, '|'):find('CatsEyeXI', 1, true) ~= nil
          and table.concat(buttons, '|'):find('AscensionXI', 1, true) ~= nil, true);
    press = 'AscensionXI';
    check('SCH4 a click renders whole', pcall(sc.render), true);
    press = nil;
    check('SCH5 ...writes the chosen id', wrote, 'ascensionxi');
    check('SCH6 ...and queues the reload', queued[1], '/addon reload dlac');
    texts = {};
    check('SCH7 after the click it says it is reloading', (function()
        pcall(sc.render);
        return table.concat(texts, '|'):find('reloading', 1, true) ~= nil;
    end)(), true);
    SP.needsChoice = function() return false; end;
    package.loaded['dlac\\ui\\serverchoose'] = nil;
    local sc2 = require('dlac\\ui\\serverchoose');
    began = 0;
    check('SCH8 no choice owed -> nothing renders', (function()
        pcall(sc2.render);
        return began;
    end)(), 0);

    package.loaded['imgui'] = savedIM;
    package.loaded['dlac\\gear\\serverpack'] = savedSP;
    package.loaded['dlac\\ui\\serverchoose'] = nil;
    AshitaCore = savedCore;
end)();

-- ---------------------------------------------------------------------------
-- GR. The Gear Rule combo's choices (gearui M._gearRuleOptions, v170): AutoAcc
--     only where a pack provides the 'autoacc' service, or on a piece that
--     already carries the type; and each choice's effect on the entry.
-- ---------------------------------------------------------------------------
(function()
    local function labels(it)
        local out = {};
        for _, o in ipairs(gearui._gearRuleOptions(it)) do out[#out + 1] = o.label; end
        return table.concat(out, ',');
    end
    local SP = require('dlac\\gear\\serverpack');
    check('GR1 no autoacc service: None and Dual Wield', labels({}), 'None,Dual Wield');
    check('GR2 a typed piece keeps AutoAcc offered', labels({ autoType = 'AutoAcc' }), 'None,Dual Wield,AutoAcc');
    SP.provide('autoacc', { decide = function() return {}; end });
    check('GR3 the service offers AutoAcc', labels({}), 'None,Dual Wield,AutoAcc');
    local tip = gearui._gearRuleOptions({})[3].tip;
    check('GR4 the tip says the engine is disarmed (headless)', tip:find('engine is disarmed', 1, true) ~= nil, true);
    check('GR5 no percent in the tip', tip:find('%', 1, true), nil);
    SP.provide('autoacc', nil);
    local it = { dw = true };
    gearui._applyGearRule(it, 'AutoAcc');
    check('GR6 AutoAcc types the piece', it.autoType, 'AutoAcc');
    check('GR7 with removal priority 1', it.removePrio, 1);
    check('GR8 and clears Dual Wield', it.dw, nil);
    it.removePrio = 4;
    gearui._applyGearRule(it, 'AutoAcc');
    check('GR9 a set priority stays', it.removePrio, 4);
    gearui._applyGearRule(it, 'Dual Wield');
    check('GR10 Dual Wield clears the type', it.autoType == nil and it.removePrio == nil and it.dw == true, true);
    gearui._applyGearRule(it, 'None');
    check('GR11 None clears everything', it.autoType == nil and it.dw == nil and it.acc == nil, true);
end)();

-- The single and whole-job builds share this last step.
(function()
    local finish = gearui._finishAutoBuild;
    check('GR12 Auto-build can keep AutoAcc rows', type(finish), 'function');
    if not finish then return; end
    local tag = { rec = { Name = 'Acc', AugKey = 'exact' }, autoType = 'AutoAcc',
                  removePrio = 6, acc = 7, minLevel = 42, maxLevel = 70,
                  mode = { 'Sword', 'Sword2' }, stance = 'Hasso' };
    local tag2 = { rec = { Name = 'Second' }, autoType = 'AutoAcc', removePrio = 2 };
    local plain, new = { rec = { Name = 'Old' } }, { rec = { Name = 'New' } };
    local mask = { Head = true, Hands = true, Feet = true };
    local old = { Head = { plain, tag, tag2 }, Hands = { tag2 }, Body = { tag }, Feet = { plain } };
    local result = { Head = { new }, Body = old.Body, Feet = { new } };
    check('GR13 scored picks accepted', finish(result, old, mask, true), true);
    check('GR14 whole wrapper and gates survive in order',
        result.Head[1] == new and result.Head[2] == tag and result.Head[3] == tag2, true);
    check('GR15 tag survives even where no fallback scored', result.Hands[1], tag2);
    check('GR16 untouched mask entries remain identical', result.Body == old.Body and #old.Body == 1, true);
    check('GR17 ordinary old gear replaced', #result.Feet == 1 and result.Feet[1] == new, true);
    local again = { Head = { { rec = tag.rec } }, Body = old.Body };
    finish(again, result, mask, true);
    check('GR18 same item can be both normal and conditional without growing',
        #again.Head == 3 and again.Head[1].autoType == nil and again.Head[2] == tag, true);
    local cleared = { Head = { new }, Body = old.Body };
    finish(cleared, old, mask, false);
    check('GR19 switch off rebuilds marked slots only',
        #cleared.Head == 1 and cleared.Hands == nil and cleared.Body[1] == tag, true);
    check('GR20 retained rows alone never trigger a whole-job commit',
        finish({ Body = old.Body }, old, mask, true), false);
    check('GR21 safe load for protected tags', type(gearui._loadBuildRows), 'function');
    if gearui._loadBuildRows then
        local read = gearui._loadBuildRows;
        local function resolve(v) return v.working; end
        local canSave = function(r) return r and r.Name; end
        local ref = { autoType = 'AutoAcc', gear = tag.rec, working = tag };
        local kept, lost = read({ [3] = ref, [2] = { working = plain } }, resolve, canSave);
        check('GR22 a missing regular item cannot hide a later tag',
            kept[1] == plain and kept[2] == tag and not lost, true);
        local _, missing = read({ { autoType = 'AutoAcc' } }, resolve, canSave);
        check('GR23 missing tag protected', missing, true);
        local _, changed = read({ { autoType = 'AutoAcc', gear = { AugKey = 'other' }, working = tag } }, resolve, canSave);
        check('GR24 missing augment protected', changed, true);
        local _, noPath = read({ ref }, resolve, function() return nil; end);
        check('GR25 no serializable path protected', noPath, true);
    end
end)();

-- ---------------------------------------------------------------------------
-- SG. Stance Gates in the Behaviour popup (2026-11-03, AscensionXI). The
--     choices come from the pack (stancestats.gates); the live judge reads
--     utils' packet-invalidated buffs and is false while browsing another
--     job. gearui captured the real (nil) imgui at load, so the popup and the
--     row tag are source pins; the load/commit round trip is pinned the same
--     way, beside the mode gate it copies.
-- ---------------------------------------------------------------------------
(function()
    local savedSS, savedU = package.loaded['dlac\\gear\\stancestats'], package.loaded['dlac\\utils'];
    package.loaded['dlac\\gear\\stancestats'] = { gates = function(job)
        return (job == 'RDM') and { 'Composure', "Duelist's Focus", "Duelist's Trance" } or nil;
    end };
    check('SG1 the job\'s stances are offered', table.concat(gearui._stanceGateOptions('RDM'), ','),
        "Composure,Duelist's Focus,Duelist's Trance");
    check('SG2 a job without stances gets none', #gearui._stanceGateOptions('BLM'), 0);
    package.loaded['dlac\\gear\\stancestats'] = { gates = function() error('pack unreadable'); end };
    check('SG3 a failing pack read offers none', #gearui._stanceGateOptions('RDM'), 0);
    package.loaded['dlac\\gear\\stancestats'] = savedSS;
    local realU = require('dlac\\utils');
    package.loaded['dlac\\utils'] = { stanceActive = realU.stanceActive,
        buffNamesNow = function() return { ["duelist's trance"] = true }, 1; end };
    check('SG4 the live judge: up / down / any of a list',
        string.format('%s/%s/%s', tostring(gearui._entryStanceOk("Duelist's Trance")),
            tostring(gearui._entryStanceOk('Composure')),
            tostring(gearui._entryStanceOk({ 'Composure', "Duelist's Trance" }))), 'true/false/true');
    package.loaded['dlac\\utils'] = savedU;

    local f = io.open('ui/gearui.lua', 'r');
    check('SG5 gearui is readable', f ~= nil, true);
    if f == nil then return; end
    local src = f:read('*a'):gsub('\r', ''); f:close();
    local pop = src:match('local function renderEntryEditPopup%(%)(.-)\nend\n') or '';
    check('SG6 the popup offers the job\'s stances, not on a virtual row',
        pop:find("local stOpts = (it.rec.Virtual ~= true) and M._stanceGateOptions(ui._editJob) or {};", 1, true) ~= nil
            and pop:find("BeginCombo('##eestanceadd', '+ add stance gate')", 1, true) ~= nil
            and pop:find('imgui.EndCombo();', pop:find('##eestanceadd', 1, true), true) ~= nil, true);
    check('SG7 one stance stays a string, several a list, none clears',
        pop:find('if #sts == 0 then it.stance = nil;', 1, true) ~= nil
            and pop:find('elseif #sts == 1 then it.stance = sts[1];', 1, true) ~= nil, true);
    check('SG8 the B button names whose stances to offer', src:find('ui._editJob = job;', 1, true) ~= nil, true);
    check('SG9 the row tag is escaped (imgui text is printf)',
        src:find("'[' .. fmt.esc(modeTagText(it.stance)) .. ']'", 1, true) ~= nil, true);
    local res = src:match('local function resolveSetItem%(elem%)(.-)\nend\n') or '';
    check('SG10 a saved stance loads back onto the row',
        res:find('stG = elem.stance', 1, true) ~= nil and select(2, res:gsub('stance = stG', '')) == 2, true);
    check('SG11 ...and commits with it', src:find('if it.stance ~= nil then entry.stance = it.stance; end', 1, true) ~= nil, true);
    check('SG12 the preview judges stances live', select(2, src:gsub('stanceOk = M._entryStanceOk', '')), 2);
end)();

-- ---------------------------------------------------------------------------
-- SET TYPE (2026-10-18): the Sets tab's dropdown replaced the Stance Set
-- checkbox. gearui captured the real (nil) imgui at load, so these are source
-- pins; the menu and the store behind it are tests/stance_sets.lua's.
-- ---------------------------------------------------------------------------
(function()
    local f = io.open('ui/gearui.lua', 'r');
    check('ST0 gearui is readable', f ~= nil, true);
    if f == nil then return; end
    local src = f:read('*a'); f:close();
    check('ST1 the checkbox is gone', src:find("Checkbox('Stance Set'", 1, true), nil);
    check('ST2 the dropdown is drawn', src:find("BeginCombo('##settype', curLabel)", 1, true) ~= nil, true);
    check('ST3 ...from the job\'s menu', src:find('optim.setTypeOptions(job, cur)', 1, true) ~= nil, true);
    check('ST4 a pick stores the type', src:find('optim.setSetType(o.id)', 1, true) ~= nil, true);
    check('ST5 ...and saves it',
        src:find('optim%.setSetType%(o%.id%);%s*if ok then ok, err = optim%.saveWeights%(%); end') ~= nil, true);
    check('ST6 the combo is closed', src:find('imgui.EndCombo();', 1, true) ~= nil, true);
end)();

-- ---------------------------------------------------------------------------
-- verdict
-- ---------------------------------------------------------------------------
if #failures > 0 then
    for _, f in ipairs(failures) do print('FAIL ' .. f); end
    print(string.format('FAIL -- %d of %d checks failed', #failures, count));
    os.exit(1);
end
print(string.format('OK -- %d checks passed', count));
