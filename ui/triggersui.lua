--[[
    dlac/triggersui.lua -- the Triggers tab (GUI editor for the dispatch engine's data)
    plus the Groups section it hosts. The Automations tab and its manifest machinery
    moved to ui\automationsui.lua (2026-07-18).

    Split out of gearui.lua: LuaJIT caps a chunk at 200 local variables, and gearui's
    main chunk was already near it -- new tabs get their own module from now on.

    gearui injects its file/profile helpers once via M.init{...} (charBase, jobFile,
    seedTriggersFile, dynamicSetNames, staticSetNames) and calls M.render(job, level)
    from its Triggers tab. Everything here is defensive: no deps / no imgui / no
    dispatch module just renders a notice instead of erroring.

    Nothing in this tab requires touching a Lua file (product rule, design doc):
    rules are added/edited/removed in-tab, modes get live toggle buttons, and Commit
    rewrites <char>\dlac\triggers\<JOB>.lua via dispatch.serializeTriggers, then pings
    the LAC-state engine (/dl triggers reload) -- live immediately, no /lac reload.
]]--

local M = {};

local _iok, imgui = pcall(require, 'imgui');
local _dpok, dsp  = pcall(require, "dlac\\dispatch");
local _gmok, gm   = pcall(require, "dlac\\gear\\groupsmodel");
local _tmok, tmodel = pcall(require, "dlac\\gear\\triggermodel");
local _giok, gimp = pcall(require, "dlac\\gear\\groupimport");
local _gsok, gscan = pcall(require, "dlac\\gear\\groupscan");   -- Item 1: auto-import from the Lua file
-- Searchable spell/ability browse-list for the Groups member picker (G3, issue #26):
-- the pure list/search core + the two picker-DB data files it filters. Addon-state only
-- (a UI module -- never seeded into LAC), so requiring the data here is fine; all guarded,
-- a missing piece only loses the browse button (free-name entry still works).
local _apok, ap   = pcall(require, "dlac\\gear\\actionpicker");
local _spok, spellDB   = pcall(require, "dlac\\data\\spells");
local _abok, abilityDB = pcall(require, "dlac\\data\\abilities");
-- Blueprints (issue #65, slice 1): the per-character library of reusable trigger rules.
-- Pure core (CRUD / stamp transform / serialize) here; the file IO + section render below.
-- Guarded like the others: a missing module only loses the Blueprints section.
local _bpok, bp   = pcall(require, "dlac\\gear\\blueprintsmodel");
-- "copy this rule to..." (Henrik 2026-08-02): one rule spread across this character's
-- other Profiles, same job entry. Pure core (rows / selection / receipt) here, the file
-- ladder below. Guarded: a missing module only loses the per-rule copy button.
local _rcok, rc   = pcall(require, "dlac\\gear\\rulecopy");
local hasImgui    = _iok and imgui ~= nil;
local hasDispatch = _dpok and type(dsp) == 'table';
local hasGroups   = _gmok and type(gm) == 'table';
local hasTrigModel = _tmok and type(tmodel) == 'table';
local hasGroupImport = _giok and type(gimp) == 'table';
local hasGroupScan   = _gsok and type(gscan) == 'table';
-- InputTextMultiline is the right widget for a paste box, but it is not used anywhere else in
-- this install -- probe it (hard rule 2: presence proves nothing, but absence is certain), and
-- degrade to a single-line box with a visible note rather than silently disabling the feature.
local hasMultiline = hasImgui and type(imgui.InputTextMultiline) == 'function';
-- Clipboard for View text / Copy / Copy all (issue #66; the profilesmenu "Copy all" precedent).
-- Probe it (hard rule 2); degrade to a selectable box + a note when the build lacks it.
local hasClipboard = hasImgui and type(imgui.SetClipboardText) == 'function';
local hasBrowse   = _apok and type(ap) == 'table'
    and _spok and type(spellDB) == 'table' and _abok and type(abilityDB) == 'table';
local hasBlueprints = _bpok and type(bp) == 'table';
local hasRuleCopy = _rcok and type(rc) == 'table' and rc.usable ~= nil and rc.usable();

local function mainLevel()
    local lv = nil;
    pcall(function() lv = AshitaCore:GetMemoryManager():GetPlayer():GetMainJobLevel(); end);
    return (type(lv) == 'number' and lv > 0) and lv or 99;
end

-- Injected by gearui (M.init): charBase, jobFile, seedTriggersFile,
-- dynamicSetNames, staticSetNames, lookupByName, ownedCounts.
local deps = nil;
function M.init(d)
    deps = d;
    -- Wire the trigger-gear audit (gearcheck): it needs set contents, the gear
    -- library lookup, and our trigger model. Guarded: a missing module only
    -- loses the warnings feature.
    pcall(function()
        local gc = require("dlac\\gear\\gearcheck");
        gc.configure({ setsRoot = d.setsRoot, lookupByName = d.lookupByName,
                       model = M.currentModel,
                       -- the engine's ladder door (stage 5): the audit reads
                       -- each slot's head rung instead of raw store entries
                       candidatesFor = (hasDispatch and type(dsp.candidatesFor) == 'function')
                           and function(s, sl) return dsp.candidatesFor(s, sl); end or nil,
                       -- the "Warn about gear in storage" Setting (/dl gearwarn),
                       -- read live: it gates the automatic chat report only
                       warnEnabled = d.gearWarnEnabled });
    end);
end

-- Colors (match gearui's palette).
local COL_HEADER = { 0.60, 0.75, 1.00, 1.00 };
local COL_USABLE = { 1.00, 1.00, 1.00, 1.00 };
local COL_DIM    = { 0.70, 0.70, 0.70, 1.00 };
local COL_SCORE  = { 0.95, 0.85, 0.45, 1.00 };
local COL_ERR    = { 1.00, 0.45, 0.40, 1.00 };

-- CatsEyeXI's old binding still needs percent escapes; keep these at text call sites.
local function esc(s) return (tostring(s):gsub('%%', '%%%%')); end
local function writeFileText(p, t)
    local f = io.open(p, 'w'); if f == nil then return false; end
    f:write(t); f:close(); return true;
end
local function readFileText(p)
    if p == nil then return nil; end
    local f = io.open(p, 'r'); if f == nil then return nil; end
    local t = f:read('*a'); f:close(); return t;
end

local TRIG_HANDLERS = { 'Default', 'Precast', 'Midcast', 'Ability', 'Item', 'Weaponskill', 'Preshot', 'Midshot', 'PetAction' };

-- Condition metadata for the add-rule builder: per handler, the choosable condition
-- types and their value widgets. kind: 'list' = fixed dropdown, 'text' = free text,
-- 'flag' = boolean true. Vocabulary mirrors dispatch.lua's MATCHERS (v1).

-- Target condition (engine v81): WHO the action is aimed at. ONE value today --
-- the dropdown shape is the point (new answers slot in as the engine grows them).
local TARGET_ITEMS = { 'Self' };
local TARGET_HINT = 'who the action is aimed at. Self = the action targets YOU --\n'
    .. 'a self-waltz can wear VIT+CHR together (waltz potency reads the TARGET\'s\n'
    .. 'VIT beside your CHR) while waltzing someone else keeps the plain CHR set.\n'
    .. 'Stack it with contains/name: the self rule overlays the base rule.';

-- The `mode` condition, shared by every handler that offers it -- ONE table
-- referenced by all eight, the way SPELL_CONDS is shared by Precast/Midcast,
-- rather than eight copies of a hint to keep in step.
--
-- kind 'mode' (2026-08-05) = a DROPDOWN of this job's defined mode conditions,
-- in the vocabulary the Modes section authors and the engine stores: a toggle's
-- bare name, or one cycle value as 'Name:Value'. It was free text until Henrik
-- said so (*"having to write em manually is not a good way to do it"*), and the
-- failure that removes is the worst kind this tab can produce -- a mistyped mode
-- leaves a rule that is still VALID, matches nothing, and says nothing about it.
local MODE_COND = { key = 'mode', kind = 'mode',
    hint = 'a player-toggled mode must be ON. Pick from the modes defined for this\n'
        .. 'job: a cycle offers one entry per value (Weapon:Melee), a toggle its bare\n'
        .. 'name (DT). Define them in the Modes section.\n'
        .. 'Stack with other conditions to make a rule mode-dependent.' };

local MOB_TAGGED_COND = { key = 'mobTagged', kind = 'boolean', items = { 'false', 'true' },
    hint = 'you have landed a successful hostile action on the current mob,\nincluding hits, debuffs and abilities. Misses, resists, aggro and other\nplayers do not count. Use mobTagged = false for TH gear on an untagged mob.\nRemembers target switches; clears on death, disappearance, zoning or reload.\nTracks observed actions, not the server\'s actual TH level.' };

-- inNationControl (engine v177), offered on EVERY handler (Henrik: "add a
-- condition to all categories"), appended below beside Player and Pet.
local NATION_CONTROL_COND = { key = 'inNationControl', kind = 'boolean', items = { 'false', 'true' },
    hint = 'true = you stand in a conquest region your nation holds (Ronfaure to\nthe Tavnazian Archipelago). false = a region it does not hold, and the\ncities, Jeuno, Dynamis and the Safehold, which no nation ever holds.\nThe server\'s gear latent "in areas under / outside own nation\'s\ncontrol". That latent also needs Signet (or Sanction / Sigil) on you:\nadd Player > Has(De)Buff = Signet to the rule. Aht Urhgan, Adoulin,\nAbyssea and the past match neither. Who holds each region comes from\nthe game\'s own conquest update, so right after a login or a reload it\nmatches neither until that arrives.' };

local SPELL_CONDS = {
    { key = 'skill',     kind = 'list', items = { 'Divine Magic', 'Healing Magic', 'Enhancing Magic', 'Enfeebling Magic', 'Elemental Magic', 'Dark Magic', 'Summoning', 'Ninjutsu', 'Singing', 'Blue Magic', 'Geomancy' } },
    { key = 'magicType', kind = 'list', items = { 'White Magic', 'Black Magic', 'Bard Song', 'Ninjutsu', 'Summoning', 'Blue Magic' } },
    { key = 'element',   kind = 'list', items = { 'Fire', 'Ice', 'Wind', 'Earth', 'Thunder', 'Water', 'Light', 'Dark', 'Non-Elemental' } },
    { key = 'songType',  kind = 'list', items = { 'Buff', 'Debuff' } },
    { key = 'contains',  kind = 'text', hint = 'name contains this text: "Madrigal" matches Blade + Sword\nMadrigal; "Stone" matches every Stone tier. Stack it with skill\nvia [+ condition] for AND logic (e.g. skill=Elemental + contains=Stone).' },
    { key = 'group',     kind = 'group', hint = 'match every action in a named group -- one rule gears many\nspells that share gear. Build groups in the Groups section; a per-spell\nname rule still overrides the group.' },
    { key = 'name',      kind = 'text', hint = 'exact spell name, e.g. Slow II' },
    { key = 'target',    kind = 'list', items = TARGET_ITEMS, hint = TARGET_HINT },
    { key = 'dayWeatherBonus', kind = 'flag', hint = 'the day + weather NET favours the spell you are casting\n(+1 per matching day/weather, -1 per the opposing element; fires when\nthe net is positive) -- the obi rule. For a plain one-sided match,\nuse weatherMatch or dayMatch below.' },
    { key = 'weatherMatch', kind = 'flag', hint = 'the CURRENT weather element matches the spell you are casting\n(single or double weather, and your own storm counts) -- NOT the\nday+weather net, a plain weather match. Stack with a buff condition\n(Celerity / Alacrity) to gate a Scholar cast-time set.' },
    { key = 'dayMatch', kind = 'flag', hint = 'TODAY\'S day element matches the spell you are casting --\nFire spells on Firesday. Weather is not part of it, and the opposing\nelement costs nothing: for gear that pays out on the DAY alone. The\nnet (dayWeatherBonus) would miss it in opposing weather.' },
    MODE_COND,
    { key = 'any',       kind = 'flag' },
};
-- Midcast adds the tag gate without adding it to Precast's picker.
local MIDCAST_CONDS = {};
for i, def in ipairs(SPELL_CONDS) do MIDCAST_CONDS[i] = def; end
MIDCAST_CONDS[#MIDCAST_CONDS + 1] = MOB_TAGGED_COND;

local COND_DEFS = {
    Default = {
        { key = 'status', kind = 'list', items = { 'Engaged', 'Resting', 'Idle' } },
        MOB_TAGGED_COND,
        { key = 'incomingProtection', label = 'Incoming Protect / Shell', service = 'incomingProtection', kind = 'fixed', value = true,
          hint = 'Use a set with Brachyura Earring when Protect or Shell targets you,\nor you or a nearby party member start Protectra or Shellra.\nDefault waits for action gear.' },
        { key = 'arcaneResonance', label = 'Arcane Resonance', service = 'arcaneResonance', kind = 'fixed', value = true,
          hint = 'Wear this set just before you recover MP. Adding this condition gives you\n1.2 seconds to swap. Bladeburst keeps its two-second delay.\nDefault waits for action gear. Set up your usual gear for when it ends.' },
        { key = 'moving', kind = 'flag' },
        { key = 'inTown', kind = 'flag',
          hint = 'you are standing in a town -- pair with status = Idle to show off\nyour gear in the cities. The town list is server-derived (data/zones.lua):\nevery city plus Nashmau, Celennia Memorial Library, Mog Garden.' },
        MODE_COND,
    },
    Precast = SPELL_CONDS,
    Midcast = MIDCAST_CONDS,
    Ability = {
        { key = 'abilityType', kind = 'list', items = { 'Blood Pact: Rage', 'Blood Pact: Ward', 'Corsair Roll', 'Quick Draw', 'Ready', 'Rune Enchantment' } },
        { key = 'contains', kind = 'text', hint = 'name contains this text' },
        { key = 'group',    kind = 'group', hint = 'match every ability in a named group (Groups section)' },
        { key = 'name',     kind = 'text', hint = 'exact ability name, e.g. Repair' },
        { key = 'target',   kind = 'list', items = TARGET_ITEMS, hint = TARGET_HINT },
        MODE_COND,
        { key = 'any',      kind = 'flag' },
    },
    Item = {
        { key = 'name',     kind = 'text', hint = 'exact item name, e.g. Holy Water' },
        { key = 'contains', kind = 'text', hint = 'name contains this text' },
        { key = 'group',    kind = 'group', hint = 'match every item in a named group (Groups section)' },
        MODE_COND,
    },
    Weaponskill = {
        { key = 'name', kind = 'text', hint = 'exact weaponskill name' },
        { key = 'group', kind = 'group', hint = 'match every weaponskill in a named group (Groups section)' },
        MODE_COND,
        { key = 'any',  kind = 'flag' },
    },
    Preshot = { { key = 'any', kind = 'flag' }, MODE_COND },
    Midshot = { { key = 'any', kind = 'flag' }, MODE_COND, MOB_TAGGED_COND },
    -- Fires when YOUR PET starts an action (Blood Pact, Ready move, pet spell).
    -- NO LAC version calls a pet handler -- the upstream tutorial's
    -- HandlePetAction is a call-it-yourself pattern; dlac's engine tick does
    -- the calling, centrally. Default holds until the action completes, so
    -- Pet: stat gear stays on through it.
    PetAction = {
        { key = 'contains', kind = 'text', hint = 'pet action name contains this text, e.g. "Predator" for\nPredator Claws' },
        { key = 'name',     kind = 'text', hint = 'exact pet action name, e.g. Volt Strike' },
        { key = 'element',  kind = 'list', items = { 'Fire', 'Ice', 'Wind', 'Earth', 'Thunder', 'Water', 'Light', 'Dark', 'Non-Elemental' } },
        -- engine v175: a cascade of its own, PetAction only (RAGE_PARAMS below)
        { key = 'rageType', kind = 'rage', label = 'Avatar-Rage' },
        -- engine v179: the same shape for a companion's Ready move
        -- (READY_PARAMS below); listed only where a server pack answers
        { key = 'readyType', kind = 'ready', label = 'Pet-Ready' },
        -- Any Blood Pact: Ward, one entry, no cascade. The client files every
        -- ward under the Blood Pact: Ward recast timer, so this is the
        -- abilityType the engine already reads off the pet's action -- no
        -- table to keep, the same on every server. 'fixed' at the top level:
        -- the entry IS the value, like HasPet inside the Pet cascade.
        { key = 'abilityType', kind = 'fixed', value = 'Blood Pact: Ward', label = 'Avatar-Ward',
          hint = 'your avatar uses a Blood Pact: Ward -- any of them: Healing Ruby,\nShining Ruby, Aerial Armor, Frost Armor, Ecliptic Growl and the rest.\nGear summoning magic skill here: a ward\'s effect is worked out as the\navatar uses it. Fires as the avatar readies the ward.' },
        MODE_COND,
        { key = 'any',      kind = 'flag' },
    },
};

-- Player-state gates (engine v54): ONE 'Player' entry per handler that
-- CASCADES into a second parameter combo (Henrik's cascading-menu revision) --
-- 13 parameters: raw + percent vitals variants, TP, the buff pickers and the
-- sub job. kind 'list' = a fixed dropdown.
-- kind 'number' = an InputInt threshold; kind 'buff' = the searchable picker.
local PLAYER_PARAMS = {
    { key = 'playerHPBelow',        kind = 'number', hint = 'raw HP under this' },
    { key = 'playerHPAbove',        kind = 'number', hint = 'raw HP over this' },
    { key = 'playerHPPercentBelow', kind = 'number', hint = 'HP percent under this (0-100)' },
    { key = 'playerHPPercentAbove', kind = 'number', hint = 'HP percent over this (0-100)' },
    { key = 'playerMPBelow',        kind = 'number', hint = 'raw MP under this' },
    { key = 'playerMPAbove',        kind = 'number', hint = 'raw MP over this' },
    { key = 'playerMPPercentBelow', kind = 'number', hint = 'MP percent under this (0-100)' },
    { key = 'playerMPPercentAbove', kind = 'number', hint = 'MP percent over this (0-100)' },
    { key = 'tpBelow',              kind = 'number', hint = 'raw TP under this (1000 = one full shot)' },
    { key = 'tpAbove',              kind = 'number', hint = 'raw TP over this (1000 = one full shot)' },
    { key = 'buff',    label = 'Has(De)Buff',    kind = 'buff', hint = 'a status effect (buff OR debuff) must be ON you --\ngear up while Asleep, or only while Refresh is active' },
    { key = 'buffNot', label = 'HasNot(De)Buff', kind = 'buff', hint = 'a status effect must NOT be on you' },
    -- subJob (engine v178): a dropdown of the 22 jobs, the client's job order.
    { key = 'subJob',  label = 'SubJob', kind = 'list', items = require('dlac\\gear\\jobgate').JOBS,
      hint = 'your SUB job is this one: SubJob = NIN for a dual-wield set, SubJob = WHM\nfor a cure set. Stack it with any other condition. With no sub job it\nmatches none of them.' },
};

-- Pet conditions (engine v63): a second cascading entry, the Player shape --
-- one 'Pet' row that cascades into these parameters. kind 'fixed' = the
-- parameter IS the value (HasPet/NoPet are two spellings of ONE key, pet =
-- true/false), so no value widget shows. The engine reads gData.GetPet(),
-- which is nil with NO pet and when the pet's HPP is 0: a dead pet counts as
-- none, and PetStatus/PetName never match petless.
local PET_PARAMS = {
    { key = 'pet',       label = 'HasPet',    kind = 'fixed', value = true,
      hint = 'a living pet is out -- avatar, jug pet, automaton, wyvern, luopan.\n(a dead pet counts as NO pet)' },
    { key = 'pet',       label = 'NoPet',     kind = 'fixed', value = false,
      hint = 'no living pet out (a dead pet counts as none)' },
    { key = 'petStatus', label = 'PetStatus', kind = 'list', items = { 'Idle', 'Engaged' },
      hint = 'what the PET is doing. status = Idle + petStatus = Engaged is the classic\n"master stands back while the pet fights" posture. Never matches petless.' },
    { key = 'petName',   label = 'PetName',   kind = 'text',
      hint = 'exact pet name, case-insensitive -- Garuda, FireSpirit (a spirit\'s name has no\nspace), a jug pet\'s name -- for avatar-specific perpetuation gear and the like.\nNever matches petless.' },
    -- The pet ELEMENT against the day and weather (engine v172): the three
    -- environment tests of Precast/Midcast, asked about the avatar's or
    -- spirit's element instead of a spell's -- so they work in Default too.
    -- Flags: the parameter carries its value (true), like HasPet.
    { key = 'petDayWeatherBonus', label = 'PetDayWeatherBonus', kind = 'fixed', value = true,
      hint = 'the day + weather NET favours your pet\'s element -- the obi rule over the\navatar\'s or spirit\'s element (+1 per matching day/weather, -1 per the\nopposing element). Elemental Siphon\'s drain follows the same day and\nweather. Never matches without an avatar or spirit out.' },
    { key = 'petWeatherMatch',    label = 'PetWeatherMatch',    kind = 'fixed', value = true,
      hint = 'the CURRENT weather is your pet\'s element (single or double; your own\nstorm counts) -- Summoner\'s Horn: perpetuation -3 in the avatar\'s weather.\nNo day, no opposition. Never matches without an avatar or spirit out.' },
    { key = 'petDayMatch',        label = 'PetDayMatch',        kind = 'fixed', value = true,
      hint = 'TODAY is your pet\'s element day -- Ifrit on Firesday -- Summoner\'s\nDoublet: perpetuation -3 on the avatar\'s day. No weather, no opposition.\nNever matches without an avatar or spirit out.' },
};

-- The Avatar-Rage cascade (engine v175), PetAction only: what the avatar's
-- Blood Pact: Rage deals, off dispatch.RAGE_TYPE (the server's pact scripts).
-- ONE key, four 'fixed' values -- the HasPet/NoPet shape, so the parameter IS
-- the value.
local RAGE_PARAMS = {
    { key = 'rageType', label = 'Rage: Physical', kind = 'fixed', value = 'Physical',
      hint = 'your avatar\'s Blood Pact: Rage deals PHYSICAL damage -- Predator Claws,\nRock Buster, Spinning Dive and the rest. Fires as the avatar readies it.' },
    { key = 'rageType', label = 'Rage: Magic',    kind = 'fixed', value = 'Magic',
      hint = 'the Blood Pact: Rage deals MAGIC damage -- the II / IV nukes, Inferno,\nMeteor Strike and the rest. Fires as the avatar readies it.' },
    { key = 'rageType', label = 'Rage: Hybrid',   kind = 'fixed', value = 'Hybrid',
      hint = 'the Blood Pact: Rage deals physical AND magic damage -- Burning Strike,\nFlaming Crush. Fires as the avatar readies it.' },
    { key = 'rageType', label = 'Rage: Breath',   kind = 'fixed', value = 'Breath',
      hint = 'the Blood Pact: Rage deals BREATH damage -- Nether Blast.\nFires as the avatar readies it.' },
};

-- The Pet-Ready cascade (engine v179), PetAction only: what the companion's
-- Ready move does. ONE key, six 'fixed' values, the Avatar-Rage shape. The
-- answer is a server pack's (service 'petMoveTypes'), so the cascade is
-- listed only where one answers.
local READY_PARAMS = {
    { key = 'readyType', label = 'Ready: Physical', kind = 'fixed', value = 'Physical',
      hint = 'your pet\'s Ready move deals PHYSICAL damage -- Razor Fang, Claw Cyclone,\nSheep Charge and the rest, the ranged moves (Needleshot, Leaf Dagger)\nincluded. Fires as the pet readies it.' },
    { key = 'readyType', label = 'Ready: Magic',    kind = 'fixed', value = 'Magic',
      hint = 'the Ready move deals MAGIC damage -- Fireball, Cursed Sphere, Wing\nCutter, the drains (Blood Drain, Digest, Drainkiss) and the rest.\nFires as the pet readies it.' },
    { key = 'readyType', label = 'Ready: Breath',   kind = 'fixed', value = 'Breath',
      hint = 'the Ready move deals BREATH damage -- Cold Breath, Poison Breath,\nSand Breath and the rest. Fires as the pet readies it.' },
    { key = 'readyType', label = 'Ready: Effect',   kind = 'fixed', value = 'Effect',
      hint = 'the Ready move lands a status effect and deals NO damage -- Roar,\nSheep Song, Spore, Sandpit and the rest: the place for pet magic\naccuracy. Fires as the pet readies it.' },
    { key = 'readyType', label = 'Ready: Buff',     kind = 'fixed', value = 'Buff',
      hint = 'the Ready move is a buff on the pet itself -- Rage, Scissor Guard,\nMetallic Body and the rest. Fires as the pet readies it.' },
    { key = 'readyType', label = 'Ready: Heal',     kind = 'fixed', value = 'Heal',
      hint = 'the Ready move heals the pet -- Wild Carrot, Pollen, Magic Fruit,\nCatharsis, Healing Breeze. Fires as the pet readies it.' },
};

-- The cascading rows of the condition chooser: def kind -> its menu title, its
-- parameters and the trig field holding the picked one. Player and Pet ride
-- every handler (appended below); Avatar-Rage and Pet-Ready are PetAction's
-- own. `service` names the server pack service a cascade's answers come from:
-- without it the condition could never match, so the menu leaves it out.
local CASCADES = {
    player = { title = 'Player',      params = PLAYER_PARAMS, slot = '_addPlayer' },
    pet    = { title = 'Pet',         params = PET_PARAMS,    slot = '_addPet' },
    rage   = { title = 'Avatar-Rage', params = RAGE_PARAMS,   slot = '_addRage' },
    ready  = { title = 'Pet-Ready',   params = READY_PARAMS,  slot = '_addReady', service = 'petMoveTypes' },
};
local function cascadeListed(cs)
    if cs == nil or cs.service == nil then return true; end
    local ok, svc = pcall(function() return require('dlac\\gear\\serverpack').service(cs.service); end);
    return ok and svc ~= nil;
end
do
    -- Append the shared nation-control/player/pet pickers once per defs table.
    local seenDef = {};
    for _, defs in pairs(COND_DEFS) do
        if not seenDef[defs] then
            seenDef[defs] = true;
            defs[#defs + 1] = NATION_CONTROL_COND;   -- engine v177
            defs[#defs + 1] = { key = 'player', kind = 'player', label = 'Player' };
            defs[#defs + 1] = { key = 'pet', kind = 'pet', label = 'Pet' };   -- engine v63
        end
    end
end

-- Every status-effect name in the client string table (buffs.names), for the
-- buff/buffNot picker. Built once per session; ids 1..999, empties skipped.
local _buffList = nil;
local function buffChoices()
    if _buffList ~= nil then return _buffList; end
    _buffList = {};
    pcall(function()
        local resx = AshitaCore:GetResourceManager();
        local seen = {};
        for id = 1, 999 do
            local nm = resx:GetString('buffs.names', id);
            if type(nm) == 'string' then
                nm = string.gsub(nm, '%z+$', '');
                if #nm > 0 and not seen[string.lower(nm)] then
                    seen[string.lower(nm)] = true;
                    _buffList[#_buffList + 1] = nm;
                end
            end
        end
        table.sort(_buffList);
    end);
    return _buffList;
end

-- Cascading submenus for the condition chooser: probe the binding, never
-- assume (hard rule 2). floatgear field-proved BeginMenu/EndMenu in this
-- install; when absent, the drill-down fallback uses only proven APIs
-- (floatgear's own fallback shape).
local hasMenu = (imgui ~= nil)
    and (type(imgui.BeginMenu) == 'function') and (type(imgui.EndMenu) == 'function');

-- Searchable status-effect picker: the setPickCombo shape (button -> plain
-- popup with a filter box + rows -- NOT InputText-inside-BeginCombo, which
-- this imgui build mishandles). Returns the clicked name, nil otherwise.
local _buffPickQ = { '' };
local function buffPickCombo(comboId, label)
    local picked = nil;
    if imgui.Button(label .. '###' .. comboId .. '_btn', { require('dlac\\ui\\uiscale').px(170), 0 }) then
        _buffPickQ[1] = '';
        imgui.OpenPopup(comboId .. '_pop');
    end
    -- Bound height: unconstrained, ~600 effects auto-size the popup to the
    -- whole window. The constraint grows a scrollbar by itself (floatgear's
    -- rule -- never a child window in a popup chain), and is safe to call
    -- even on shut frames in this binding (>= 1.77, see floatgear).
    imgui.SetNextWindowSizeConstraints({ 210, 0 }, { 280, 240 });
    if imgui.BeginPopup(comboId .. '_pop') then
        -- Cursor straight into the filter: start typing immediately
        -- (the weights add-stat picker's pattern).
        if imgui.IsWindowAppearing ~= nil and imgui.IsWindowAppearing()
           and imgui.SetKeyboardFocusHere ~= nil then imgui.SetKeyboardFocusHere(0); end
        imgui.PushItemWidth(190);
        imgui.InputText('##' .. comboId .. '_q', _buffPickQ, 48);
        imgui.PopItemWidth();
        if imgui.IsItemHovered() then imgui.SetTooltip('Type to filter the status effects.'); end
        local q = string.lower(_buffPickQ[1] or '');
        local ok, names = pcall(buffChoices);
        local shown = 0;
        for _, nm in ipairs((ok and names) or {}) do
            if q == '' or string.find(string.lower(nm), q, 1, true) ~= nil then
                -- id carries the NAME (the '_o' shared-suffix click bug, see setPickCombo)
                if imgui.Selectable(nm .. '##' .. comboId .. '_o_' .. nm, false) then
                    picked = nm;
                    imgui.CloseCurrentPopup();
                end
                shown = shown + 1;
                if shown >= 200 and q == '' then
                    imgui.TextColored(COL_DIM, '(type to narrow the list...)');
                    break;
                end
            end
        end
        if shown == 0 then imgui.TextColored(COL_DIM, '(no match)'); end
        imgui.EndPopup();
    end
    return picked;
end

local trig = {
    data = nil, job = nil, err = nil, dirty = false,
    path = nil, rawText = nil,    -- the file (and its bytes) the model was loaded from
    _watchAt = -1, _drift = false,-- 1s content-follow throttle + "disk changed under edits" flag
    status = '', statusErr = false,
    addFor = nil, addConds = {}, _addDef = 1, _addValSel = nil, _addPlayer = 1,
    _addPet = 1,          -- the Pet cascade's picked parameter (engine v63)
    _addRage = 1,         -- the Avatar-Rage cascade's (engine v175)
    _addReady = 1,        -- the Pet-Ready cascade's (engine v179)
    _condDrill = false,   -- no-BeginMenu fallback: which drill-down is open --
                          -- false closed, else its CASCADES kind (truthy = open)
    addValText = { '' }, addValNum = { 0 }, addSet = nil, addPrio = { 0 }, addKey = { '' }, _openAdd = false,
    addNote = nil, addSwap = nil,   -- "the & leg replaced X with Y" + the swap behind it,
                                    -- so the replace is never silent (see pushCond)
    addCases = {},   -- the rule builder's second tier (issue #127): a list of
                     -- { op = '&'|'|', conds = { {key,value,any}, ... }, note, swap }.
                     -- Empty for the 99% -- a rule with none renders as before.
    addBodyOp = '&', -- case 1's own op (field iteration 07-26): '&' = the body
                     -- anchors the together-block (the classic rule); '|' = case 1
                     -- stands alone and the saved body empties (buildRuleShape).
    editIdx = nil, _editEquip = nil,   -- rule-builder edit mode (replace in place)
    _bpEdit = nil,   -- when set, the rule builder edits Blueprint library entry #_bpEdit
                     -- (Save writes back to the library, not trig.data) -- issue #65
    _openModePopup = false,
    _prioBuf = {},
    _modeState = {}, _modeStateAt = -1,
    _fired = {}, _firedBoot = false,   -- last session's fired lines (monitor bootstrap, read once)
};

-- Mode builder popup state (create or edit one mode: toggle / cycle, values, bind).
local modeUI = {
    name = { '' }, kind = 'toggle', values = {}, valInput = { '' },
    bind = { '' }, floating = { false }, set = nil, editing = nil,
    -- Mode Locks window (2026-08-03): { mode = '<name>', cond = '<Name>'|'<Name:Value>' }
    -- while open. Its own movable window, independent of the editor popup.
    locks = nil,
};

-- The 16 slots in LAC display order, for the Mode Locks window and the Trigger
-- Monitor's locks line. Declared HERE, above every reader: a local declared
-- below the function that uses it is not an upvalue at all -- it silently reads
-- a nil GLOBAL instead, and the row just never draws.
local LOCK_SLOTS = { 'Main', 'Sub', 'Range', 'Ammo', 'Head', 'Neck', 'Ear1', 'Ear2',
                     'Body', 'Hands', 'Ring1', 'Ring2', 'Back', 'Waist', 'Legs', 'Feet' };

-- Groups section state (issue #25, ADR 0009). newName = the create-popup buffer;
-- memberInput = a per-group typed-member buffer (keyed by group name); renaming =
-- the group whose rename popup is open, with renameBuf its buffer. status/statusErr
-- are the Groups section's own status line (independent of the Triggers tab's).
local groupUI = {
    newName = { '' }, memberInput = {}, renaming = nil, renameBuf = { '' },
    status = '', statusErr = false, _openAdd = false, _openRename = false,
    -- Import window (G4, issue #30; 07-20: a top-row button + popup, no longer a collapsible
    -- section): the paste box + a pending plan awaiting the overwrite confirmation. `plan` holds
    -- the parsed groups + the created/overwritten/skipped split between the Import click and the
    -- (Overwrite &) Import Groups click. _openImport defers the OpenPopup (the section pattern).
    importText = { '' }, plan = nil, _openImport = false,
    -- Auto-Import window (Item 1; 07-20: its top-row button RUNS the scan, then opens the picker):
    -- the scanned candidates + their tick state (name -> bool) + notes for the skipped tables + a
    -- pending plan awaiting the overwrite confirmation.
    autoCands = nil, autoNotes = nil, autoMarks = {}, autoPlan = nil, autoScanned = false,
    _openAuto = false,
    -- Browse-list picker (G3, issue #26): browseFor = the group the picker targets;
    -- browseSearch = its search box; browseMarks = a set of MARKED entries
    -- (lowercased name -> the proper-cased name to add); _list / _listJob cache the
    -- built job list so the ~1000-row scan runs once per job, not per frame.
    browseFor = nil, browseSearch = { '' }, browseMarks = {}, _openBrowse = false,
    _list = nil, _listJob = nil,
};

-- Profile-aware, and it MUST agree with the engine's triggersPath() rule
-- (dispatch.lua) or the GUI would edit one file while the engine reads another:
-- the active profile's file when it exists, else the legacy one, else wherever
-- writes should land (profile storage once it exists, legacy before).
-- The dlac data home (mode-aware -- feature/native-engine): deps.dataDir when
-- gearui passes it, else the legacy composition off charBase.
local function dlacDataDir()
    if deps and type(deps.dataDir) == 'function' then
        local d = deps.dataDir();
        if d ~= nil then return d; end
    end
    -- (the `deps.charBase() .. 'dlac\\'` fallback is GONE, 2026-08-05: deps.dataDir
    -- and deps.charBase both resolve off the same character identity, so this
    -- only ever fired when it was about to return nil anyway -- and on the one
    -- path where it did not, it aimed the TRIGGER EDITOR at the legacy tree.)
    return nil;
end

local function trigFilePath()
    local base = dlacDataDir();
    local abbr = nil;
    if deps and deps.jobFile then local _; _, abbr = deps.jobFile(); end
    if base == nil or abbr == nil then return nil, nil; end
    local lp = base .. 'triggers\\' .. abbr .. '.lua';
    local pok, prof = pcall(require, 'dlac\\profiles');
    if pok and type(prof) == 'table' then
        local pp = prof.triggersPath(abbr);
        if pp ~= nil then
            if readFileText(pp) ~= nil then return pp, abbr; end
            if readFileText(lp) ~= nil then return lp, abbr; end
            return (prof.storageExists() and pp or lp), abbr;
        end
    end
    return lp, abbr;
end

-- Raw file table -> edit model lives in gear\triggermodel.lua (pure, tests TM* pin
-- the full serialize round-trip -- the wipe contract). This tab only draws it.

local function trigSetStatus(msg, isErr) trig.status = msg or ''; trig.statusErr = (isErr == true); trig.statusAt = os.clock(); end

-- Content-follow decision, pure (tests TGW*): the model was loaded from
-- loadedRaw bytes; the file now holds diskRaw. Should the tab keep its model,
-- reload from disk, or flag drift? An import / profile switch / the LAC state /
-- a hand edit can all rewrite the file while this tab shows it (field case,
-- 2026-07-22: importing a job export while ON that job left the tab on the
-- PREVIOUS profile's rules -- every target set read [missing]). A clean model
-- follows the disk; a DIRTY one is never clobbered (and never silently
-- clobbers the disk either): 'drift' renders a red banner -- Commit means your
-- rules win, Revert means the disk wins. The engine's own content-keyed
-- watches (triggers ensureLoaded, the v102 self-swap) are the precedent.
function M._followTriggers(diskRaw, loadedRaw, dirty)
    if diskRaw == loadedRaw then return 'keep'; end
    if dirty then return 'drift'; end
    return 'reload';
end

-- Load the trigger file into the edit model (triggermodel.fromRaw).
local function trigLoad(force)
    local path, abbr = trigFilePath();
    if path == nil then trig.data, trig.job, trig.err = nil, nil, 'not logged in / unknown job'; return; end
    if not force and trig.job == abbr and trig.data ~= nil then
        if trig.path == path then
            -- Same file: follow its CONTENT (throttled to one disk read per
            -- second -- the engine's ensureLoaded cadence).
            local now = os.time();
            if trig._watchAt == now then return; end
            trig._watchAt = now;
            local act = M._followTriggers(readFileText(path), trig.rawText, trig.dirty);
            if act ~= 'reload' then trig._drift = (act == 'drift'); return; end
            trigSetStatus('Trigger file changed on disk -- reloaded (import / another session / hand edit).', false);
            -- fall through to the re-read below
        else
            -- The resolved file MOVED (profile switch): the model belongs to
            -- another profile's file -- carrying it over would splice old-
            -- profile rules into the new one. Unsaved edits are lost; say so.
            if trig.dirty then
                trigSetStatus('Profile switched -- unsaved trigger edits for the previous profile were DISCARDED (Commit before switching next time).', true);
            end
        end
    end
    trig.job, trig.data, trig.err, trig.dirty, trig._prioBuf = abbr, nil, nil, false, {};
    trig.path, trig.rawText, trig._drift = path, nil, false;
    if not hasDispatch then trig.err = 'dispatch module unavailable'; return; end
    if not hasTrigModel then trig.err = 'triggermodel module unavailable'; return; end
    local raw, err = dsp.readTriggersRaw(path);
    trig.rawText = readFileText(path);   -- the bytes the model mirrors (nil = no file)
    if raw == nil then trig.err = err; return; end
    trig.data = tmodel.fromRaw(raw, dsp.canonEvent);
end

-- Current trigger model + job, loading on demand (for gearcheck and other consumers).
function M.currentModel()
    pcall(trigLoad, false);
    if type(trig) ~= 'table' then return nil, nil; end
    return trig.data, trig.job;
end

-- Serialize + write the trigger file, then ping the LAC-state engine to hot-reload.
local function trigCommit()
    local path, abbr = trigFilePath();
    if path == nil or trig.data == nil or not hasDispatch then trigSetStatus('Nothing to commit.', true); return; end
    local text;
    local ok = pcall(function() text = dsp.serializeTriggers(trig.data); end);
    if not ok or type(text) ~= 'string' then trigSetStatus('Serialize failed.', true); return; end
    pcall(function()
        if ashita and ashita.fs and ashita.fs.create_directory then
            ashita.fs.create_directory(dlacDataDir() .. 'triggers\\');
        end
    end);
    pcall(function()   -- the commit target may be profile storage: ensure its dirs too
        local pok, prof = pcall(require, 'dlac\\profiles');
        if pok and type(prof) == 'table' and prof.storageExists() then prof.ensureStorage(); end
    end);
    if not writeFileText(path, text) then trigSetStatus('Could not write ' .. path, true); return; end
    trig.dirty = false;
    -- Our own write is the new baseline for the content-follow (trigLoad):
    -- without this, every Commit reads as "changed on disk" a second later.
    trig.path, trig.rawText, trig._drift = path, text, false;
    -- The engine reloads the job it is ON. Committing another job's file while
    -- browsing has nothing to hot-reload, so say what actually happened instead
    -- of claiming "live now" about a file the engine will not read until you
    -- change to that job (hard rule 12: the two outcomes must not read alike).
    if deps ~= nil and type(deps.browsing) == 'function' and deps.browsing() == true then
        trigSetStatus('Committed to ' .. tostring(abbr) .. '\'s trigger file. You are not on '
            .. tostring(abbr) .. ' -- these rules go live when you change to it.', false);
        return;
    end
    pcall(function() AshitaCore:GetChatManager():QueueCommand(1, '/dl triggers reload'); end);
    trigSetStatus('Committed -- live now (hot-reloaded; no /lac reload needed).', false);
end

-- ---------------------------------------------------------------------------
-- Blueprints (issue #65, slice 1). The library is ONE per-character file OUTSIDE
-- Profiles (<char>\dlac\blueprints.lua) -- addon-state only, the engine never reads
-- it. bp is the pure core (CRUD / stamp / serialize); this block owns the file IO
-- (the backup->temp->validate->swap ladder, hard rule 7) and the section render.
-- Stamp routes through trigCommit -- the SAME commit path the Triggers tab uses.
-- ---------------------------------------------------------------------------
local bpUI = {
    lib = nil, path = nil, err = nil,
    status = '', statusErr = false, statusAt = 0,
    renaming = nil, renameBuf = { '' }, _openRename = false,
    delArm = nil,
    -- Text sharing (issue #66, slice 2). View text: the popup shows ONE entry's blob (viewIdx set)
    -- or the WHOLE library (viewIdx == 'all', Copy all); viewText is the cached blob. Import: a
    -- paste box with a live-parsed plan (created/collided split) awaiting the overwrite confirm.
    viewIdx = nil, viewText = '', viewBuf = { '' }, _openView = false,
    importText = { '' }, importPlan = nil, importParsedLen = -1, _openImport = false,
};
local function bpSetStatus(msg, isErr)
    bpUI.status = msg or ''; bpUI.statusErr = (isErr == true); bpUI.statusAt = os.clock();
end

-- The per-character library path (NOT profile-scoped -- a Blueprint is job- AND
-- profile-independent). nil before login / known char dir; retry, never cache the nil.
local function bpFilePath()
    local base = dlacDataDir();
    if base == nil then return nil; end
    return base .. 'blueprints.lua';
end

-- Load (or reload) the library. Caches by path; a char change re-reads. A missing
-- file is an empty library; a torn file loses the library (reported) until the next
-- good save self-heals it -- never a crash (the sandboxed parse).
local function bpLoad(force)
    local path = bpFilePath();
    if path == nil then return; end
    if not force and bpUI.lib ~= nil and bpUI.path == path then return; end
    bpUI.path, bpUI.err = path, nil;
    if not hasBlueprints then bpUI.lib = {}; bpUI.err = 'blueprintsmodel module unavailable'; return; end
    local text = readFileText(path);
    if text == nil then bpUI.lib = {}; return; end        -- no library yet
    local list, perr = bp.parse(text);
    if list == nil then bpUI.lib = {}; bpUI.err = perr; return; end
    bpUI.lib = list;
end

-- Persist the library through the safe-replace ladder (backup -> temp -> parse/validate
-- -> atomic swap -> restore on failure). Falls back to a guarded plain write only when
-- lib\safewrite is unreachable. Returns ok.
local function bpSave()
    local path = bpFilePath();
    if path == nil or bpUI.lib == nil then bpSetStatus('Not logged in -- cannot save Blueprints.', true); return false; end
    local text;
    local ok = pcall(function() text = bp.serialize(bpUI.lib, hasDispatch and dsp.PRETTY_KEY or nil); end);
    if not ok or type(text) ~= 'string' then bpSetStatus('Serialize failed.', true); return false; end
    local base = (deps and type(deps.charRoot) == 'function') and deps.charRoot() or deps.charBase();
    local prev = readFileText(path);
    local swok, sw = pcall(require, 'dlac\\lib\\safewrite');
    if swok and type(sw) == 'table' and type(sw.replaceLua) == 'function' then
        if prev ~= nil then                                -- back up an existing library first
            pcall(function() sw.timestampBackup(base .. 'backups\\', 'blueprints-', prev); end);
        end
        local rok, rerr = sw.replaceLua(path, text, {
            origText = prev,
            validate = function(chunk)
                local vok, ret = pcall(chunk);
                return vok and type(ret) == 'table', 'library did not return a table';
            end,
        });
        if rok ~= true then bpSetStatus('Could not save Blueprints: ' .. tostring(rerr), true); return false; end
        return true;
    end
    -- fallback: ensure the data dir, then plain write
    pcall(function()
        if ashita and ashita.fs and ashita.fs.create_directory then
            ashita.fs.create_directory(dlacDataDir());
        end
    end);
    if not writeFileText(path, text) then bpSetStatus('Could not write ' .. path, true); return false; end
    return true;
end

-- Capture a live trigger rule into the library (Save-as-Blueprint, one click). The rule
-- is deep-copied + sanitized by the pure core, so the Blueprint detaches immediately.
local function bpCapture(handler, rule)
    if not hasBlueprints then bpSetStatus('Blueprints unavailable.', true); return; end
    bpLoad(false);
    if bpUI.lib == nil then bpSetStatus('Log in before saving a Blueprint.', true); return; end
    local okA, errA = bp.add(bpUI.lib, handler, rule);
    if not okA then bpSetStatus('Could not save Blueprint: ' .. tostring(errA), true); return; end
    if bpSave() then
        local nm = bpUI.lib[#bpUI.lib].name;
        bpSetStatus(string.format('Saved as Blueprint "%s" -- rename or stamp it in the Blueprints section.', nm), false);
    else
        table.remove(bpUI.lib);                            -- write failed: don't keep a phantom entry
    end
end

-- ---------------------------------------------------------------------------
-- Mode deletion. Field lesson (T1_Inc_Wpn on WAR): removing just the DEFINITION
-- leaves the mode alive -- rules and set-entry gates still reference it, and the
-- engine's live flag keeps it in the modestate mirror. Deleting now (a) finds
-- every reference first and offers a one-click cleanup, (b) commits immediately,
-- and (c) clears the live flag ('/dl mode X off' + the engine's stale-cycle
-- purge on trigger reload).
-- ---------------------------------------------------------------------------
local function modeCondText(mc)
    if type(mc) == 'table' then return table.concat(mc, ' | '); end
    return tostring(mc);
end

-- Rule references to a dead mode CONDITION in `data` (the trigger model):
-- `name` is a whole mode ('X' -- matches 'X' and every 'X:Value') or one exact
-- cycle value ('X:Value'). strip=true edits the model in place, honouring the
-- v54 shape -- a rule fires on (ALL of `when`) OR (ANY whenAny entry):
--   * a mode list just loses the dead name when other modes remain;
--   * a leg whose mode list EMPTIES was load-bearing on it: an & leg collapses
--     to {} (the rule lives on as OR-only), a dead | entry is removed whole;
--   * a rule with no live leg left is removed.
-- Takes the model explicitly (callers pass trig.data) so the offline tests can
-- drive it on a built table; only strip marks trig.dirty.
local function modeCondRefs(data, name, strip)
    local out = { rules = {}, removedRules = 0, editedRules = 0 };
    local target = string.lower(tostring(name or ''));
    if target == '' or type(data) ~= 'table' then return out; end
    local function matches(m)
        local s = string.lower(tostring(m));
        return s == target or string.sub(s, 1, #target + 1) == (target .. ':');
    end
    local function split(mc)   -- mode cond (string | list | nil) -> hit, kept[]
        if mc == nil then return false, nil; end
        local gates = (type(mc) == 'table') and mc or { mc };
        local kept, hit = {}, false;
        for _, m in ipairs(gates) do
            if matches(m) then hit = true; else kept[#kept + 1] = m; end
        end
        return hit, kept;
    end
    -- Walk a `|` leg (a whenAny list): narrow a dead-name mode list, drop an
    -- entry whose mode list empties -- only when strip. Returns anyHit, hitCount.
    -- Shared by the body and by every case (issue #126).
    local function sweepAny(whenAny)
        local hit, hitCount = false, 0;
        if type(whenAny) == 'table' then
            for j = #whenAny, 1, -1 do
                local e = whenAny[j];
                local eHit, eKept = split((type(e) == 'table') and e.mode or nil);
                if eHit then
                    hit = true; hitCount = hitCount + 1;
                    if strip then
                        if #eKept == 0 then table.remove(whenAny, j);
                        else e.mode = (#eKept == 1) and eKept[1] or eKept; end
                    end
                end
            end
        end
        return hit, hitCount;
    end
    -- Apply the & leg / | leg / remove ladder to ONE case (mirrors the body):
    -- returns hit (referenced the dead mode) and dead (no live leg left, so the
    -- caller removes the case). Only mutates when strip.
    local function sweepCase(c)
        local whenHit, whenKept = split(c.when and c.when.mode);
        local anyHit = sweepAny(c.whenAny);
        if not (whenHit or anyHit) then return false, false; end
        if not strip then return true, false; end
        local hadAny = (type(c.whenAny) == 'table');
        local anyLeft = hadAny and #c.whenAny or 0;
        local whenLegDead = whenHit and #whenKept == 0;
        local orOnly = (not whenHit) and (c.when == nil or next(c.when) == nil) and hadAny;
        if (whenLegDead and (not hadAny or anyLeft == 0)) or (orOnly and anyLeft == 0) then
            return true, true;                              -- case has no live leg -> drop it
        end
        if whenLegDead then c.when = {};
        elseif whenHit then c.when.mode = (#whenKept == 1) and whenKept[1] or whenKept; end
        if hadAny and anyLeft == 0 then c.whenAny = nil; end
        return true, false;
    end
    for _, sec in ipairs(TRIG_HANDLERS) do
        local list = data[sec];
        if type(list) == 'table' then
            for i = #list, 1, -1 do
                local r = list[i];
                if type(r) == 'table' and type(r.when) == 'table' then
                    local whenHit, whenKept = split(r.when.mode);
                    local anyHit, hitEntries = sweepAny(r.whenAny);
                    -- Cases (issue #126): the same narrow/empty/remove ladder walks
                    -- every case; an emptied case is removed here, and the rule's
                    -- own removal below then factors whether ANY case survives.
                    local caseHit, caseHitCount = false, 0;
                    if type(r.cases) == 'table' then
                        for cj = #r.cases, 1, -1 do
                            local c = r.cases[cj];
                            if type(c) == 'table' then
                                local cHit, cDead = sweepCase(c);
                                if cHit then
                                    caseHit = true; caseHitCount = caseHitCount + 1;
                                    if cDead then table.remove(r.cases, cj); end
                                end
                            end
                        end
                        if strip and #r.cases == 0 then r.cases = nil; end
                    end
                    if whenHit or anyHit or caseHit then
                        local what = {};   -- described BEFORE the body narrowing below
                        if whenHit then what[#what + 1] = 'mode ' .. modeCondText(r.when.mode); end
                        if anyHit then
                            what[#what + 1] = string.format('%d OR-group entr%s',
                                hitEntries, (hitEntries == 1) and 'y' or 'ies');
                        end
                        if caseHit then
                            what[#what + 1] = string.format('%d case%s',
                                caseHitCount, (caseHitCount == 1) and '' or 's');
                        end
                        out.rules[#out.rules + 1] = string.format('%s:  %s  ->  %s',
                            sec, table.concat(what, ' + '),
                            (r.set ~= nil) and ('set ' .. ((type(r.set) == 'table') and table.concat(r.set, ' + ') or tostring(r.set)))
                            or 'equip { ... }');
                        if strip then
                            local hadAny = (type(r.whenAny) == 'table');
                            local anyLeft = hadAny and #r.whenAny or 0;
                            local whenLegDead = whenHit and #whenKept == 0;
                            if whenLegDead then r.when = {};        -- & leg's mode was load-bearing -> collapse it
                            elseif whenHit then
                                r.when.mode = (#whenKept == 1) and whenKept[1] or whenKept;
                            end
                            if hadAny and anyLeft == 0 then r.whenAny = nil; end
                            -- A rule with NOTHING left is removed; a surviving case
                            -- (or | leg, or & leg) keeps it alive (the OR-only law).
                            local alive = (next(r.when) ~= nil)
                                or (type(r.whenAny) == 'table' and #r.whenAny > 0)
                                or (type(r.cases) == 'table' and #r.cases > 0);
                            if not alive then
                                table.remove(list, i);
                                out.removedRules = out.removedRules + 1;
                            else
                                out.editedRules = out.editedRules + 1;
                            end
                            trig.dirty = true;
                        end
                    end
                end
            end
        end
    end
    return out;
end
M._modeCondRefs = modeCondRefs;   -- headless test seam (dispatch's _matches idiom)

-- Set RENAME references (Henrik 2026-07-20: rename a set once, every rule
-- follows): rewrite every rule whose `set` action names `old` to `new` --
-- plain strings and multi-set lists, across every handler section including
-- Default's mode overlays. EXACT match: the engine's gProfile.Sets lookup is
-- exact, so only exact references ever worked; a case-drifted one is already
-- broken and stays visibly broken ([missing set]) instead of silently
-- changing meaning. Pure on `data` for the headless tests (RS*).
local function renameSetRefsIn(data, old, new)
    local edited = 0;
    if type(data) ~= 'table' then return edited; end
    for _, sec in ipairs(TRIG_HANDLERS) do
        local list = data[sec];
        if type(list) == 'table' then
            for _, r in ipairs(list) do
                if type(r) == 'table' then
                    if r.set == old then
                        r.set = new;
                        edited = edited + 1;
                    elseif type(r.set) == 'table' then
                        local hit = false;
                        for i, s in ipairs(r.set) do
                            if s == old then r.set[i] = new; hit = true; end
                        end
                        if hit then edited = edited + 1; end
                    end
                end
            end
        end
    end
    return edited;
end
M._renameSetRefsIn = renameSetRefsIn;   -- headless test seam

-- The Sets tab calls this right after renaming the set on disk. Returns the
-- number of rules rewritten; commits (and hot-reloads the engine's triggers)
-- only when something changed.
function M.renameSetRefs(old, new)
    pcall(trigLoad, false);
    if trig.data == nil then return 0; end
    local edited = renameSetRefsIn(trig.data, old, new);
    if edited > 0 then
        trig.dirty = true;
        trigCommit();
    end
    return edited;
end

-- Remove the definition, write the file NOW, and kill the live flag. The commit's
-- '/dl triggers reload' makes the engine purge a stale cycle value; the queued
-- 'off' (processed after the reload) clears a live toggle flag.
local function deleteModeNow(name)
    local old = trig.data and trig.data.Modes and trig.data.Modes[name];
    if trig.data ~= nil and trig.data.Modes ~= nil then trig.data.Modes[name] = nil; end
    trig.dirty = true;
    trigCommit();
    -- A job-local definition releases its override on reload. An extra Off
    -- here would clear the underlying shared value or another job's mode.
    if not (old and old.startOn ~= nil) and not (deps.browsing and deps.browsing()) then
        pcall(function() AshitaCore:GetChatManager():QueueCommand(1, '/dl mode ' .. name .. ' off'); end);
    end
end

-- Mode display state: the LAC-state engine mirrors its session flags to
-- <char>\dlac\modestate.lua on every change; re-read at most once per second.
local function trigModeState()
    local now = os.time();
    if now == trig._modeStateAt then return trig._modeState; end
    trig._modeStateAt = now;
    local st = {};
    trig._modeStateExists = false;
    pcall(function()
        local base = dlacDataDir();
        if base == nil then return; end
        local chunk = loadfile(base .. 'modestate.lua');
        if chunk == nil then return; end
        trig._modeStateExists = true;
        local ok, t = pcall(chunk);
        if ok and type(t) == 'table' then st = t; end
    end);
    trig._modeState = st;
    return st;
end

-- THE ADDON-STATE DOOR to the live mode-lock plan (2026-08-03): which slots an
-- active mode has frozen to a named set, right now. Three surfaces ask -- the
-- Mode Locks window, the Trigger Monitor and the Priority row -- and all three
-- come here, which comes to the ENGINE's planner (dispatch.modeLockPlan) with
-- this state's two reads: the trigger edit model (so an uncommitted edit shows)
-- and the modestate mirror. One planner, one answer; a second copy of "who holds
-- this slot" is exactly how two windows start disagreeing.
-- Returns plan = { [Slot] = { set, by } }, conflicts | nil.
function M.modeLockLive()
    if not hasDispatch or type(dsp.modeLockPlan) ~= 'function' then return {}, nil; end
    local plan, conflicts = {}, nil;
    pcall(function()
        local model = select(1, M.currentModel());
        if type(model) ~= 'table' or type(model.Modes) ~= 'table' then return; end
        local defs = {};
        for nm, d2 in pairs(model.Modes) do
            if type(d2) == 'table' then
                defs[string.lower(nm)] = { name = nm, values = d2.values, locks = d2.locks };
            end
        end
        -- The ACTIVATION CLOCK rides the mirror as `__seq` (Henrik's
        -- first-come-first-serve ruling): without it this state would order a
        -- contested slot alphabetically while the engine ordered it by who took
        -- it first, and the window would name the wrong winner.
        local st = trigModeState();
        plan, conflicts = dsp.modeLockPlan(defs, st, (type(st) == 'table') and st.__seq or nil);
    end);
    return plan, conflicts;
end

-- What fired, for the monitor: the ENGINE's own ring, read in memory (one Lua
-- state -- the '/dlacmonev' command-bus stream of the two-state era is gone,
-- 2026-10-13). Until something fires this session, the last session's lines
-- from firedstate.lua (written at unload), read ONCE -- the reload bootstrap.
local function trigFiredState()
    if hasDispatch and type(dsp.getFired) == 'function' then
        local live = dsp.getFired();
        if type(live) == 'table' and #live > 0 then return live; end
    end
    if trig._firedBoot == true then return trig._fired; end
    trig._firedBoot = true;
    local out = {};
    pcall(function()
        local base = dlacDataDir();
        if base == nil then return; end
        local chunk = loadfile(base .. 'firedstate.lua');
        if chunk == nil then return; end
        local ok, t = pcall(chunk);
        if ok and type(t) == 'table' then
            for _, s in ipairs(t) do
                if type(s) == 'string' then out[#out + 1] = s; end
            end
        end
    end);
    trig._fired = out;
    return out;
end

-- The floating Trigger Monitor (Henrik): active modes + the last 5 rules that
-- fired, newest first, STREAMED over the command bus the moment they change --
-- field-testing triggers without chasing /dl why while Precast/Midcast flash
-- past. A titled window (imgui.ini remembers where you drag it); its [X]
-- clears the toggle. Rendered from the present hook, so it survives closing
-- the main dlac window (the lockstyle/floatgear rule).
function M.renderMonitor(ui)
    if not hasImgui or ui == nil or ui._tgMon ~= true then return; end
    imgui.SetNextWindowSize({ 400, 190 }, ImGuiCond_FirstUseEver);
    local open = { true };
    if imgui.Begin('dlac Trigger Monitor##dlac_tgmon', open) then
        local st = trigModeState();
        local ms = {};
        for k, v in pairs(st) do
            if type(k) == 'string' and string.sub(k, 1, 2) ~= '__' then
                ms[#ms + 1] = (v == true) and k or (k .. ':' .. tostring(v));
            end
        end
        table.sort(ms);
        imgui.TextColored(COL_HEADER, 'modes');
        imgui.SameLine(0, 8);
        if #ms > 0 then imgui.TextColored(COL_USABLE, esc(table.concat(ms, '   ')));
        else imgui.TextColored(COL_DIM, '(none active)'); end
        -- MODE LOCKS (2026-08-03). This monitor's altitude is what the TRIGGER
        -- layer proposed -- and a locked slot is precisely a proposal that will
        -- not be honoured, so it belongs here rather than only in the Arbiter
        -- Monitor. Answered by the engine's own planner (dispatch.modeLockPlan)
        -- against the same two reads it uses, so the two windows cannot disagree
        -- about who holds a slot. Silent when nothing is locked.
        local mlPlan, mlQ = M.modeLockLive();
        if type(mlPlan) == 'table' and next(mlPlan) ~= nil then
            local held = {};
            for _, slot in ipairs(LOCK_SLOTS) do
                local e = mlPlan[slot];
                if e ~= nil then held[#held + 1] = slot .. '=' .. tostring(e.set); end
            end
            imgui.TextColored(COL_HEADER, 'locks');
            imgui.SameLine(0, 8);
            imgui.TextColored({ 0.95, 0.78, 0.35, 1.0 }, esc(table.concat(held, '   ')));
            -- Taken BEFORE the suffix is drawn: IsItemHovered answers about the
            -- LAST item, so asking after the '(n queued)' text would have moved
            -- the whole tooltip onto the suffix and silently taken it off the
            -- held list -- the one people actually point at.
            local hov = imgui.IsItemHovered();
            -- THE QUEUE ON THE FACE, not only in the hover (2026-08-03): a mode
            -- waiting behind the winner is the reason turning a mode off changes
            -- gear, and nobody hovers a line that looks correct. The count is the
            -- prompt; the hover is the detail.
            local nq = (type(mlQ) == 'table') and #mlQ or 0;
            if nq > 0 then
                imgui.SameLine(0, 8);
                imgui.TextColored(COL_SCORE, string.format('(%d queued)', nq));
                hov = hov or imgui.IsItemHovered();
            end
            if hov then
                local lines = { 'These slots are held by an active mode lock.',
                                'No trigger rule can move them while the mode is on.', '' };
                for _, slot in ipairs(LOCK_SLOTS) do
                    local e = mlPlan[slot];
                    if e ~= nil then
                        lines[#lines + 1] = string.format('  %-6s <- set %s   (mode = %s)',
                            slot, tostring(e.set), tostring(e.by));
                    end
                end
                if nq > 0 then
                    lines[#lines + 1] = '';
                    lines[#lines + 1] = 'QUEUED -- first come, first serve:';
                    for _, c in ipairs(mlQ) do
                        lines[#lines + 1] = string.format('  %-6s %s (%s) waits behind %s',
                            c.slot, tostring(c.lost.set), tostring(c.lost.by), tostring(c.kept.by));
                    end
                    lines[#lines + 1] = 'Turn the holder off and the next one takes the slot.';
                end
                imgui.SetTooltip(esc(table.concat(lines, '\n')));
            end
        end
        imgui.Separator();
        local fired = trigFiredState();
        if #fired == 0 then
            imgui.TextColored(COL_DIM, 'nothing fired yet -- do something and watch.');
        else
            for i, s in ipairs(fired) do
                imgui.TextColored((i == 1) and COL_USABLE or COL_DIM, esc(s));
            end
        end
    end
    imgui.End();
    if not open[1] then
        ui._tgMon = false;
        ui._flagsDirty = true;
    end
end

-- Is a set-entry mode condition ('Name' / 'Name:Value') active RIGHT NOW, judged
-- against the LAC-state mirror (display truth in the addon state)? Used by the
-- Sets tab preview so mode-gated slot entries light up with the live mode.
function M.entryModeActive(cond)
    if not hasDispatch or type(dsp.modeActive) ~= 'function' then return false; end
    local ok, r = pcall(dsp.modeActive, cond, trigModeState());
    return ok and r == true;
end

-- Known mode conditions for pickers: every cycle value as 'Name:Value', plus each
-- toggle name seen in the Modes section or referenced by any rule's mode condition.
function M.modeConditions()
    local seen, out = {}, {};
    local function add(s)
        if type(s) == 'string' and s ~= '' and not seen[string.lower(s)] then
            seen[string.lower(s)] = true; out[#out + 1] = s;
        end
    end
    local data = select(1, M.currentModel());
    if type(data) ~= 'table' then return out; end
    if type(data.Modes) == 'table' then
        for nm, def in pairs(data.Modes) do
            if type(def.values) == 'table' and #def.values > 0 then
                for _, v in ipairs(def.values) do add(nm .. ':' .. v); end
            else
                add(nm);
            end
        end
    end
    for ev, list in pairs(data) do
        if ev ~= 'Modes' and type(list) == 'table' then
            for _, r in ipairs(list) do
                if type(r) == 'table' and type(r.when) == 'table' and r.when.mode ~= nil then
                    add(tostring(r.when.mode));
                end
            end
        end
    end
    table.sort(out, function(a, b) return string.lower(a) < string.lower(b); end);
    return out;
end

-- The current job's defined group names (sorted) -- the `group` condition dropdown
-- and the stale-reference check read this. Loads the model on demand.
function M.groupNames()
    local data = select(1, M.currentModel());
    if type(data) ~= 'table' or type(data.Groups) ~= 'table' then return {}; end
    if hasGroups then return gm.names(data.Groups); end
    local out = {};
    for nm in pairs(data.Groups) do if type(nm) == 'string' then out[#out + 1] = nm; end end
    table.sort(out);
    return out;
end

-- Is `name` a defined group in the current model (case-insensitive)? Drives the
-- stale-reference surfacing (a rule pointing at a missing group is marked, never a
-- silent no-op -- parity with a missing set; hard rule 12).
local function groupDefined(name)
    local data = select(1, M.currentModel());
    if type(data) ~= 'table' or type(data.Groups) ~= 'table' then return false; end
    if hasGroups then return gm.hasGroup(data.Groups, name); end
    for nm in pairs(data.Groups) do
        if type(nm) == 'string' and string.lower(nm) == string.lower(tostring(name)) then return true; end
    end
    return false;
end

-- Is `cond` a mode condition this job actually defines? Same vocabulary as
-- everything else here: 'Name' (a toggle, or a cycle matched on any value) or
-- 'Name:Value' (one exact cycle value). Case-insensitive, like groupDefined.
--
-- Deliberately reads data.Modes and NOT M.modeConditions() -- that one also
-- harvests names REFERENCED by rules, so asking it "is this defined" would
-- answer yes for every stale reference by construction. The picker wants the
-- wider list; the marker wants the narrower one. (2026-08-05)
local function modeDefined(cond)
    local data = select(1, M.currentModel());
    if type(data) ~= 'table' or type(data.Modes) ~= 'table' then return false; end
    local s = tostring(cond or '');
    local name, value = s:match('^([^:]+):(.+)$');
    if name == nil then name = s; end
    local def = nil;
    for nm, d in pairs(data.Modes) do
        if type(nm) == 'string' and string.lower(nm) == string.lower(name) then def = d; break; end
    end
    if def == nil then return false; end
    if value == nil then return true; end          -- bare name: matches the mode, any value
    if type(def.values) ~= 'table' then return false; end   -- a VALUE named on a toggle
    for _, v in ipairs(def.values) do
        if string.lower(tostring(v)) == string.lower(value) then return true; end
    end
    return false;                                   -- the cycle lost that value
end

local function trigPrettyKey(k)
    if hasDispatch and type(dsp.PRETTY_KEY) == 'table' and dsp.PRETTY_KEY[k] ~= nil then return dsp.PRETTY_KEY[k]; end
    return k;
end

local function condSummary(when)
    local parts = {};
    for k, v in pairs(when or {}) do
        if v == true then parts[#parts + 1] = trigPrettyKey(k);
        else parts[#parts + 1] = trigPrettyKey(k) .. '=' .. tostring(v); end
    end
    table.sort(parts);
    return (#parts > 0) and table.concat(parts, ' + ') or 'any';
end

-- A rule's CONDITION identity -- WHAT IT FIRES ON, with no regard to what it
-- equips. `when` (sorted), the whenAny legs (each sorted, then the legs sorted
-- so authoring order can never matter) and the `cases` legs the same way. Two
-- rules with the same signature in the same handler are interchangeable
-- triggers: whatever one covers, the other covers.
-- Raw keys on purpose -- a signature must not move when a PRETTY_KEY label does.
local function ruleCondSig(r)
    local function legSig(w)
        local parts = {};
        for k, v in pairs((type(w) == 'table') and w or {}) do
            local val = v;
            if type(v) == 'table' then                    -- a list-valued matcher (mode)
                local ms = {};
                for _, m in ipairs(v) do ms[#ms + 1] = tostring(m); end
                table.sort(ms);
                val = table.concat(ms, '|');
            end
            parts[#parts + 1] = string.lower(tostring(k)) .. '=' .. tostring(val);
        end
        table.sort(parts);
        return table.concat(parts, '&');
    end
    local function anySig(list)
        local legs = {};
        for _, e in ipairs((type(list) == 'table') and list or {}) do legs[#legs + 1] = legSig(e); end
        table.sort(legs);
        return table.concat(legs, '/');
    end
    local cases = {};
    for _, c in ipairs((type(r.cases) == 'table') and r.cases or {}) do
        cases[#cases + 1] = tostring(c.op) .. ':' .. legSig(c.when) .. ':' .. anySig(c.whenAny);
    end
    table.sort(cases);
    return legSig(r.when) .. '||' .. anySig(r.whenAny) .. '||' .. table.concat(cases, ',');
end

-- The trigger target sets this profile does NOT define: the banner's list, and
-- the exact list its Create button writes. `have` = the live set names.
--
-- COVERED conditions are left out (Henrik 2026-08-02). When ANOTHER rule with
-- the same conditions in the same handler already lands on real gear -- a set
-- that exists, or a direct `equip` -- this profile plainly does that job under
-- a different name, and telling the player to create the seeded name would only
-- add a second, empty set that does nothing. The classic starter rules are
-- exactly where this bites: keep `moving = true -> Speed`, and nothing should
-- still be nagging about a `Movement` set.
--
-- The per-row [missing] marker is NOT suppressed -- that is a fact about one
-- rule and stays true. This banner is the "you must act" signal, and here there
-- is nothing to act on.
function M._missingSetNames(data, have)
    local known = {};
    for _, n in ipairs(have or {}) do known[tostring(n)] = true; end
    local function targets(r)
        if type(r.set) == 'table' then return r.set; end
        return (r.set ~= nil) and { r.set } or {};
    end
    local miss, seen = {}, {};
    for _, ev in ipairs(TRIG_HANDLERS) do
        -- Bucket this handler's rules by condition signature, and mark the
        -- bucket ANCHORED when any rule in it lands on something real.
        local bucket, anchored = {}, {};
        for _, r in ipairs((data or {})[ev] or {}) do
            local sig = ruleCondSig(r);
            bucket[sig] = bucket[sig] or {};
            table.insert(bucket[sig], r);
            local slist = targets(r);
            if #slist == 0 then
                if type(r.equip) == 'table' then anchored[sig] = true; end
            else
                local all = true;
                for _, sn in ipairs(slist) do if not known[tostring(sn)] then all = false; break; end end
                if all then anchored[sig] = true; end
            end
        end
        for sig, rules in pairs(bucket) do
            if not anchored[sig] then
                for _, r in ipairs(rules) do
                    for _, sn in ipairs(targets(r)) do
                        sn = tostring(sn);
                        if not known[sn] and not seen[sn] then seen[sn] = true; miss[#miss + 1] = sn; end
                    end
                end
            end
        end
    end
    table.sort(miss);
    return miss;
end

-- Every set name a trigger may TARGET: the LIVE profile's names (Dynamic +
-- the job file's own statics). Backup-only statics are excluded on purpose --
-- they exist for "Copy from" in the Sets tab, but the engine's gProfile never
-- holds them, so targeting one equips nothing (and marks [missing] here).
local function allSetNames()
    if deps.liveSetNames ~= nil then
        local ok, live = pcall(deps.liveSetNames);
        if ok and type(live) == 'table' then return live; end
    end
    local names = deps.dynamicSetNames();
    local seen = {};
    for _, n in ipairs(names) do seen[n] = true; end
    for _, n in ipairs(deps.staticSetNames()) do
        if not seen[n] then names[#names + 1] = n; seen[n] = true; end
    end
    table.sort(names);
    return names;
end

-- A SEARCHABLE set-name picker (profiles collect many sets): a button opening
-- a plain popup with a filter box + the names -- the field-proven '+ Add'
-- pattern, NOT an InputText inside BeginCombo (this imgui build mishandled
-- that, killing clicks: field case 'can't add an overlay set'). Returns the
-- clicked name (nil otherwise). exclude = names to hide (already picked);
-- includeNone adds a '(none)' row that returns the string '(none)'.
local _setPickQ = { '' };
local function setPickCombo(comboId, label, exclude, includeNone)
    local picked = nil;
    if imgui.Button(label .. '###' .. comboId .. '_btn', { require('dlac\\ui\\uiscale').px(170), 0 }) then
        _setPickQ[1] = '';
        imgui.OpenPopup(comboId .. '_pop');
    end
    if imgui.BeginPopup(comboId .. '_pop') then
        imgui.PushItemWidth(190);
        imgui.InputText('##' .. comboId .. '_q', _setPickQ, 48);
        imgui.PopItemWidth();
        if imgui.IsItemHovered() then imgui.SetTooltip('Type to filter the sets.'); end
        local q = string.lower(_setPickQ[1] or '');
        if includeNone and (q == '' or string.find('(none)', q, 1, true) ~= nil) then
            if imgui.Selectable('(none)##' .. comboId .. '_none', false) then
                picked = '(none)';
                imgui.CloseCurrentPopup();
            end
        end
        -- guarded: an error mid-popup tears the frame and kills every click.
        -- NOTE the id: everything after '##' IS the imgui id, so it must carry
        -- the NAME -- a shared '_o' suffix gave every row the same id and only
        -- the first one took clicks (field case: 'only Ballad works').
        local ok, names = pcall(allSetNames);
        local shown = 0;
        for _, nm in ipairs((ok and names) or {}) do
            local hide = false;
            if exclude ~= nil then
                for _, x in ipairs(exclude) do if x == nm then hide = true; break; end end
            end
            if not hide and (q == '' or string.find(string.lower(nm), q, 1, true) ~= nil) then
                if imgui.Selectable(nm .. '##' .. comboId .. '_o_' .. nm, false) then
                    picked = nm;
                    imgui.CloseCurrentPopup();
                end
                shown = shown + 1;
            end
        end
        if shown == 0 then imgui.TextColored(COL_DIM, '(no match)'); end
        imgui.EndPopup();
    end
    return picked;
end

-- ---------------------------------------------------------------------------
-- Automations moved OUT (2026-07-18): the whole manifest machinery (ADR 0004 --
-- staves/obis, MaxMP batteries, craft/HELM/fish ladders) plus the Automations
-- MAIN tab now live in ui\automationsui.lua (same deps table, injected by
-- gearui). The rescan seams (rescanAutogear / manifestStale / currentFmt) went
-- with it -- craftwatch/helmwatch/fishwatch and gearui's sync hook call THAT
-- module now; nothing in this file references the automation machinery.
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- Gear warnings section: trigger-referenced sets whose pieces are not in an
-- equippable bag right now (gearcheck audit; cached ~2s -- ownedSplit walks
-- every container).
-- ---------------------------------------------------------------------------
local function renderGearWarnings(noHeader)
    local gc = nil;
    pcall(function() gc = require("dlac\\gear\\gearcheck"); end);
    if type(gc) ~= 'table' or type(gc.auditCached) ~= 'function' then return; end
    local warns = {};
    pcall(function() warns = gc.auditCached(2) or {}; end);
    local n = #warns;
    if noHeader ~= true then
        local flags = (n > 0 and ImGuiTreeNodeFlags_DefaultOpen ~= nil) and ImGuiTreeNodeFlags_DefaultOpen or 0;
        if not imgui.CollapsingHeader(string.format('Gear warnings (%d)###trgsec_warn', n), flags) then return; end
    end
    if imgui.Button('Re-check now##trgwarnrefresh', { 0, require('dlac\\ui\\uiscale').px(20) }) then
        pcall(gc.invalidate);
        pcall(gc.chatWarn, true);
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Re-audit every trigger-referenced set against your bags and print the result to chat.');
    end
    if n == 0 then
        imgui.TextColored(COL_DIM, 'Everything your triggers reference is equippable. (checked against your bags)');
        return;
    end
    imgui.PushTextWrapPos(0.0);
    for _, w in ipairs(warns) do
        local col = (w.kind == 'stored' or w.kind == 'missing') and COL_ERR or { 0.95, 0.80, 0.35, 1.0 };
        imgui.TextColored(col, '[!] ' .. esc(gc.describe(w)));
    end
    imgui.PopTextWrapPos();
end

-- ---------------------------------------------------------------------------
-- Mode builder popup: create/edit one mode with labelled fields -- toggle vs
-- cycle chosen explicitly, cycle values added ONE AT A TIME into a visible,
-- removable ordered list (no comma strings).
-- ---------------------------------------------------------------------------
-- The one Default rule a toggle's "Overlay set" owns: when = { mode = <name> }
-- and NOTHING else. Multi-condition hand-made rules never match this shape, so
-- the editor can sync its rule without touching theirs.
local function findOverlayRule(name)
    local lnm = string.lower(tostring(name or ''));
    for i, r in ipairs((trig.data and trig.data.Default) or {}) do
        -- STRING set only: a multi-set rule is not the editor-owned overlay shape
        if type(r) == 'table' and type(r.when) == 'table' and type(r.set) == 'string' then
            local mc, extra = nil, false;
            for k, v in pairs(r.when) do
                if string.lower(tostring(k)) == 'mode' then mc = v; else extra = true; end
            end
            if not extra and type(mc) == 'string' and string.lower(mc) == lnm then
                return i, r;
            end
        end
    end
    return nil, nil;
end

local function openModeEditor(m, def)
    modeUI.editing = m;
    modeUI.startOn = nil;
    if def and type(def.startOn) == 'boolean' then modeUI.startOn = def.startOn; end
    modeUI.floating[1] = def ~= nil and def.floating == true;
    modeUI.name[1] = m;
    modeUI.bind[1] = (def ~= nil and def.bind ~= nil) and def.bind or '';
    modeUI.set = nil;
    modeUI.valInput[1] = '';
    modeUI.values = {};
    if def ~= nil and def.values ~= nil then
        modeUI.kind = 'cycle';
        for _, v in ipairs(def.values) do modeUI.values[#modeUI.values + 1] = v; end
    else
        modeUI.kind = 'toggle';
        -- Prefill the overlay from the toggle's existing rule, so editing shows
        -- (and can change/clear) what is actually wired -- picking a set while
        -- EDITING used to be silently ignored (field report).
        local _, r = findOverlayRule(m);
        if r ~= nil then modeUI.set = r.set; end
    end
    trig._openModePopup = true;
end

local function renderModePopup()
    if not imgui.BeginPopup('##dlac_modeadd') then return; end
    local editing = (modeUI.editing ~= nil);
    imgui.TextColored(COL_HEADER, editing and ('Edit mode: ' .. modeUI.editing) or 'New mode');
    imgui.Separator();

    if not editing then
        imgui.TextColored(COL_DIM, 'Name'); imgui.SameLine(0, 8);
        imgui.PushItemWidth(140); imgui.InputText('##modenm', modeUI.name, 24); imgui.PopItemWidth();
        if imgui.IsItemHovered() then imgui.SetTooltip('e.g. DT, TH, Weapon, IdleSet'); end

        -- kind chooser: two buttons, the active one highlighted (works on every binding).
        imgui.TextColored(COL_DIM, 'Kind'); imgui.SameLine(0, 8);
        local styled = (ImGuiCol_Button ~= nil);
        local function kindBtn(label, kind)
            if styled then
                local on = (modeUI.kind == kind);
                imgui.PushStyleColor(ImGuiCol_Button, on and { 0.20, 0.42, 0.58, 1.0 } or { 0.30, 0.30, 0.34, 1.0 });
            end
            if imgui.Button(label, { 0, 0 }) then modeUI.kind = kind; end
            if styled then imgui.PopStyleColor(1); end
        end
        kindBtn('Toggle (on / off)##modekt', 'toggle');
        imgui.SameLine(0, 6);
        kindBtn('Cycle (list of values)##modekc', 'cycle');
    end

    if modeUI.kind == 'cycle' then
        imgui.TextColored(COL_DIM, 'Values -- cycles in this order; the FIRST is active at login:');
        local removeAt = nil;
        for i, v in ipairs(modeUI.values) do
            imgui.TextColored(COL_USABLE, string.format('   %d.  %s', i, esc(v)));
            imgui.SameLine(0, 10);
            if imgui.SmallButton('x##modevx' .. i) then removeAt = i; end
        end
        if removeAt ~= nil then table.remove(modeUI.values, removeAt); end
        imgui.PushItemWidth(140); imgui.InputText('##modevin', modeUI.valInput, 32); imgui.PopItemWidth();
        imgui.SameLine(0, 4);
        if imgui.Button('+ value##modevadd', { 0, 0 }) then
            local v = modeUI.valInput[1];
            if v ~= nil and v ~= '' then
                modeUI.values[#modeUI.values + 1] = v;
                modeUI.valInput[1] = '';
            end
        end
        if imgui.IsItemHovered() then imgui.SetTooltip('Type one value (e.g. Melee) and click + value. Repeat for each\n(Ranged, Caster, ...).'); end
    else
        imgui.TextColored(COL_DIM, 'Overlay set (optional)'); imgui.SameLine(0, 8);
        imgui.PushItemWidth(150);
        local ovrPick = setPickCombo('##modeset', modeUI.set or '(none)', nil, true);
        if ovrPick == '(none)' then modeUI.set = nil;
        elseif ovrPick ~= nil then modeUI.set = ovrPick; end
        imgui.PopItemWidth();
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Wires the classic overlay for you: a rule  mode = <name>  ->  this set\nin the DEFAULT trigger at priority 100 -- while the mode is ON it applies\nLAST, overlaying only the slots the set fills. Other events (Precast,\nMidcast, WS...) are untouched. Pick (none) to remove the rule again.');
        end
    end

    if modeUI.kind == 'toggle' then
        local selected = modeUI.startOn;
        local label = selected == nil and 'Shared' or (selected and 'Start ON' or 'Start OFF');
        imgui.PushItemWidth(125);
        if imgui.BeginCombo('Default state##modestart', label) then
            if imgui.Selectable('Shared##mshared', selected == nil) then modeUI.startOn = nil; end
            if imgui.Selectable('Start ON##mon', selected == true) then modeUI.startOn = true; end
            if imgui.Selectable('Start OFF##moff', selected == false) then modeUI.startOn = false; end
            imgui.EndCombo();
        end
        imgui.PopItemWidth();
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Shared follows the same toggle across jobs. Start ON or OFF applies on login and when switching to this job. You can still flip it.');
        end
    end
    imgui.Checkbox('Show in floating menu##modefloat', modeUI.floating);
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Save and Commit to show this mode while playing this job. Click it to cycle or toggle.');
    end
    imgui.TextColored(COL_DIM, 'Keybind (optional)'); imgui.SameLine(0, 8);
    imgui.PushItemWidth(70); imgui.InputText('##modebind', modeUI.bind, 16); imgui.PopItemWidth();
    if imgui.IsItemHovered() then
        imgui.SetTooltip('e.g. F9, ^F3 (Ctrl+F3), !F3 (Alt+F3). Applied automatically at\nprofile load -- no OnLoad code needed.');
    end
    imgui.Separator();

    local nm = editing and modeUI.editing or modeUI.name[1];
    local can = (nm ~= nil and nm ~= '') and (modeUI.kind == 'toggle' or #modeUI.values >= 2);
    if imgui.Button((editing and 'Save mode' or 'Create mode') .. '###modego', { 0, 0 }) and can then
        local bind = (modeUI.bind[1] ~= nil and modeUI.bind[1] ~= '') and modeUI.bind[1] or nil;
        trig.data.Modes = trig.data.Modes or {};
        local old = trig.data.Modes[nm];
        local updated = { bind = bind, floating = modeUI.floating[1] or nil, locks = old and old.locks };
        if modeUI.kind == 'cycle' then
            -- Values removed by this edit kill their 'Name:Value' condition
            -- everywhere it is applied (Henrik 2026-07-18: a changed cycle left
            -- dead gates on the weapons). Diff BEFORE the overwrite lands.
            local removed = {};
            if editing then
                local keep = {};
                for _, v in ipairs(modeUI.values) do keep[string.lower(v)] = true; end
                for _, v in ipairs((old ~= nil and type(old.values) == 'table') and old.values or {}) do
                    if not keep[string.lower(v)] then removed[#removed + 1] = v; end
                end
            end
            updated.values = modeUI.values;
            if updated.locks and #removed > 0 then
                local dead = {};
                for _, v in ipairs(removed) do dead[string.lower(nm .. ':' .. v)] = true; end
                for cond in pairs(updated.locks) do
                    if dead[string.lower(cond)] then updated.locks[cond] = nil; end
                end
            end
            trig.data.Modes[nm] = updated;
            if #removed > 0 then
                -- Same cleanup + commit-now discipline as mode deletion: the
                -- reload also purges a removed value that is active right now
                -- (the engine's stale-cycle purge).
                local rem, trm, touched = 0, 0, {};
                for _, v in ipairs(removed) do
                    local rr = modeCondRefs(trig.data, nm .. ':' .. v, true);
                    rem = rem + rr.removedRules; trm = trm + rr.editedRules;
                    local sr = (deps ~= nil and type(deps.modeSetRefs) == 'function')
                        and deps.modeSetRefs(nm .. ':' .. v, true) or { touched = {} };
                    for _, s in ipairs(sr.touched or {}) do
                        local dup = false;
                        for _, t in ipairs(touched) do if t == s then dup = true; break; end end
                        if not dup then touched[#touched + 1] = s; end
                    end
                end
                table.sort(touched);
                trigCommit();
                trigSetStatus(string.format(
                    'Cycle "%s" saved; dead value gate(s) %s swept: %d rule(s) removed, %d trimmed; sets rewritten: %s%s',
                    nm, table.concat(removed, ', '), rem, trm,
                    (#touched > 0) and table.concat(touched, ', ') or '(none)',
                    (#touched > 0) and '  -- /dl reload to apply the set changes.' or ''), false);
            else
                trigSetStatus(string.format('Cycle mode "%s": wire values with the rule condition  mode = %s:<value>,  then Commit.', nm, nm), false);
            end
        else
            updated.startOn = modeUI.startOn;
            -- A bind-less toggle keeps an EXPLICIT empty definition (Henrik
            -- 2026-07-20, Mindie BLU: created a plain toggle and it never
            -- showed in the Modes list -- it used to store nothing, so only a
            -- rule referencing it made it visible). serializeTriggers and
            -- triggermodel.fromRaw carry the {} through (TM20-22).
            trig.data.Modes[nm] = updated;
            -- Overlay-set sync, on CREATE and EDIT alike: own the exact-shape
            -- rule (see findOverlayRule) -- picking a set writes/updates it,
            -- (none) removes it. Editing used to ignore the pick entirely.
            trig.data.Default = trig.data.Default or {};
            local ri, orule = findOverlayRule(nm);
            if modeUI.set == nil then
                if ri ~= nil then table.remove(trig.data.Default, ri); end
            elseif orule ~= nil then
                orule.set = modeUI.set;
            else
                table.insert(trig.data.Default, { when = { mode = nm }, set = modeUI.set });
            end
        end
        trig.dirty = true;
        modeUI.editing = nil;
        imgui.CloseCurrentPopup();
    end
    if not can then
        imgui.TextColored(COL_DIM, (modeUI.kind == 'cycle')
            and 'Needs a name and at least two values.' or 'Needs a name.');
    end
    if editing then
        imgui.SameLine(0, 12);
        if imgui.Button('Delete mode###modedel', { 0, 0 }) then
            local nmDel = modeUI.editing;
            local rr = modeCondRefs(trig.data, nmDel, false);
            local sr = (deps ~= nil and type(deps.modeSetRefs) == 'function')
                and deps.modeSetRefs(nmDel, false) or { refs = {} };
            if #rr.rules == 0 and #(sr.refs or {}) == 0 then
                deleteModeNow(nmDel);
                trigSetStatus(string.format('Deleted mode "%s" (nothing referenced it) -- live now.', nmDel), false);
            else
                -- references exist: open the movable reference window instead
                modeUI.del = { name = nmDel, rules = rr.rules, sets = sr.refs or {} };
            end
            modeUI.editing = nil;
            imgui.CloseCurrentPopup();
        end
        if imgui.IsItemHovered() then imgui.SetTooltip('Deletes the mode. If rules or set entries still reference it, a small\nwindow lists every reference first -- with a one-click "delete all".'); end
    end
    imgui.EndPopup();
end

-- The movable reference window a Delete-with-references opens. Small on purpose;
-- drag it aside and work through the list, or take the one-click cleanup:
-- rules gated ONLY on this mode are removed, list gates lose the dead name;
-- set entries gated only on it are deleted, list gates keep their other modes.
local function renderModeDeleteWindow()
    if modeUI.del == nil then return; end
    local d = modeUI.del;
    local open = { true };
    if imgui.Begin('Delete mode: ' .. d.name .. '###dlacmodedel', open, ImGuiWindowFlags_AlwaysAutoResize or 0) then
        imgui.TextColored(COL_ERR, string.format('"%s" is still referenced:', d.name));
        if #d.rules > 0 then
            imgui.TextColored(COL_HEADER, string.format('Trigger rules (%d)', #d.rules));
            for _, s in ipairs(d.rules) do imgui.TextColored(COL_DIM, '  ' .. esc(s)); end
        end
        if #d.sets > 0 then
            imgui.TextColored(COL_HEADER, string.format('Set entries (%d)', #d.sets));
            for _, r in ipairs(d.sets) do
                imgui.TextColored(COL_DIM, string.format('  %s / %s / %s%s',
                    esc(tostring(r.set)), esc(tostring(r.slot)), esc(tostring(r.item)),
                    r.gone and '' or '  (list gate: keeps its other modes)'));
            end
        end
        imgui.Spacing();
        if imgui.Button('Delete mode + ALL references##modedelall', { 0, require('dlac\\ui\\uiscale').px(22) }) then
            local rr = modeCondRefs(trig.data, d.name, true);
            local sr = (deps ~= nil and type(deps.modeSetRefs) == 'function')
                and deps.modeSetRefs(d.name, true) or { touched = {} };
            deleteModeNow(d.name);
            local touched = sr.touched or {};
            trigSetStatus(string.format('Deleted "%s": %d rule(s) removed, %d trimmed; sets rewritten: %s%s',
                d.name, rr.removedRules, rr.editedRules,
                (#touched > 0) and table.concat(touched, ', ') or '(none)',
                (#touched > 0) and '  -- /dl reload to apply the set changes.' or ''), false);
            modeUI.del = nil;
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Rules gated only on this mode are removed; a mode-list rule just loses the name.\nSet entries gated only on it are deleted; list gates keep their other modes.\nTrigger changes are live immediately; set changes need /dl reload.');
        end
        imgui.SameLine(0, 8);
        if imgui.Button('Delete mode only##modedelonly', { 0, require('dlac\\ui\\uiscale').px(22) }) then
            deleteModeNow(d.name);
            trigSetStatus(string.format('Deleted mode "%s" -- its references remain as listed.', d.name), false);
            modeUI.del = nil;
        end
        imgui.SameLine(0, 8);
        if imgui.Button('Cancel##modedelcancel', { 0, require('dlac\\ui\\uiscale').px(22) }) then modeUI.del = nil; end
    end
    imgui.End();
    if not open[1] then modeUI.del = nil; end
end

-- ---------------------------------------------------------------------------
-- MODE LOCKS (2026-08-03, Henrik). One movable window per mode: the 16 slots,
-- each with a set picker. Pick a set for a slot and -- while that mode is active
-- -- that slot is answered by THAT set, and no trigger rule can move it.
--
-- "I have a caster mode where I switch weapons all the time... but when I am in
-- melee mode, I NEVER want the weapons to be touched." Today the only way to say
-- that is to teach every rule in the file to keep its hands off Main/Sub.
--
-- A window, not a popup: 16 rows with pickers is not popup-shaped, and the
-- player needs to drag it aside and look at the Sets tab while deciding -- the
-- same reasoning that made the delete-with-references window movable. Locks are
-- stored per MODE CONDITION, so a cycle picks its value at the top: Weapon:Melee
-- and Weapon:Caster hold different slots from different sets.
-- ---------------------------------------------------------------------------

-- The conditions one mode definition can lock on: each cycle value as
-- 'Name:Value', or the bare toggle name. Same vocabulary as the rule condition
-- and as the engine's stored keys -- one dialect, everywhere.
local function modeLockConds(m, def)
    local out = {};
    if type(def) == 'table' and type(def.values) == 'table' and #def.values > 0 then
        for _, v in ipairs(def.values) do out[#out + 1] = m .. ':' .. v; end
    else
        out[1] = m;
    end
    return out;
end

local function openModeLocks(m, def)
    modeUI.locks = { mode = m, cond = modeLockConds(m, def)[1] };
end

-- Which slots a named set actually FILLS, from the authored set table (the
-- gearcheck door). A lock naming a set with no entry for its slot claims
-- NOTHING -- the engine has no answer to give, so the trigger keeps the slot --
-- and that is a lock which silently does nothing, this feature's whole failure
-- mode. So the picker says so in red, here, where it can still be fixed.
local function setFillsSlots(name)
    local S = nil;
    pcall(function() if deps ~= nil and type(deps.setsRoot) == 'function' then S = deps.setsRoot(); end end);
    if type(S) ~= 'table' then return nil; end          -- no answer != "empty"
    local t = (type(S.Dynamic) == 'table') and S.Dynamic[name] or nil;
    if type(t) ~= 'table' then t = (type(S[name]) == 'table') and S[name] or nil; end
    if type(t) ~= 'table' then return {}; end           -- the set itself is gone
    local out = {};
    for slot in pairs(t) do out[string.lower(tostring(slot))] = true; end
    return out;
end

-- The window's CONTENTS, with the mode definition passed IN (the
-- renderTrigRuleBox seam, and for the same reason): none of this runs until a
-- player opens the window on a real job, so a load test proves nothing about it
-- and an undefined helper stays invisible until the click. Driven headless by
-- smoke_ui ML*. Returns the (possibly re-picked) condition; `close` true when
-- the Close button was pressed.
-- ---------------------------------------------------------------------------
local function renderModeLocksBody(mode, def, cond)
    local close = false;
    do
        local L = { mode = mode, cond = cond };
        imgui.TextColored(COL_HEADER, 'Locked slots');
        if imgui.IsItemHovered() then
            imgui.SetTooltip('While this mode is active, each slot you give a set here is answered by\n'
                .. 'THAT set and nothing else -- every trigger rule, on every event, is\n'
                .. 'overruled for that slot. Leave a slot empty and it behaves normally.\n\n'
                .. 'Use it for the pieces that must never move: DT gear, and the weapons a\n'
                .. 'melee mode should keep while a caster mode swaps them every pull.\n\n'
                .. 'It is a rank ROW (Priority list: "Mode lock"), shipping just above your\n'
                .. 'triggers -- so an armed craft/HELM/fishing overlay still wins its slots.\n'
                .. 'Drag the row higher to beat those too.');
        end

        -- A cycle locks PER VALUE: Weapon:Melee and Weapon:Caster are different
        -- locks. One button per value, the selected one highlighted.
        local conds = modeLockConds(L.mode, def);
        if #conds > 1 then
            imgui.TextColored(COL_DIM, 'Value');
            local styled = (ImGuiCol_Button ~= nil);
            for i, c in ipairs(conds) do
                if i > 1 then imgui.SameLine(0, 6); end
                local on = (L.cond == c);
                if styled then
                    imgui.PushStyleColor(ImGuiCol_Button, on and { 0.20, 0.42, 0.58, 1.0 }
                                                              or { 0.28, 0.28, 0.32, 1.0 });
                end
                if imgui.Button(tostring(def.values[i]) .. '##mlval' .. i, { 0, 0 }) then L.cond = c; end
                if styled then imgui.PopStyleColor(1); end
            end
            imgui.TextColored(COL_DIM, 'Editing:  mode = ' .. esc(tostring(L.cond)));
        end
        imgui.Separator();

        local cur = (type(def.locks) == 'table') and def.locks[L.cond] or nil;
        -- One setFillsSlots read per set named on screen, not per row.
        local fills, nLocked = {}, 0;
        for _, slot in ipairs(LOCK_SLOTS) do
            local sn = (cur ~= nil) and cur[slot] or nil;
            if sn ~= nil then
                nLocked = nLocked + 1;
                if fills[sn] == nil then fills[sn] = setFillsSlots(sn) or false; end
            end
        end

        imgui.BeginChild('##dlac_mlrows', { 0, -require('dlac\\ui\\uiscale').px(58) }, false);
        for _, slot in ipairs(LOCK_SLOTS) do
            local sn = (cur ~= nil) and cur[slot] or nil;
            imgui.TextColored(sn and COL_SCORE or COL_DIM, string.format('%-6s', slot));
            imgui.SameLine(64);
            local picked = setPickCombo('##mlset_' .. slot, sn or '(not locked)', nil, true);
            if picked ~= nil then
                def.locks = def.locks or {};
                def.locks[L.cond] = def.locks[L.cond] or {};
                if picked == '(none)' then
                    def.locks[L.cond][slot] = nil;
                    if next(def.locks[L.cond]) == nil then def.locks[L.cond] = nil; end
                    if next(def.locks) == nil then def.locks = nil; end
                else
                    def.locks[L.cond][slot] = picked;
                end
                trig.dirty = true;
            end
            if sn ~= nil then
                local f = fills[sn];
                if type(f) == 'table' and not f[string.lower(slot)] then
                    imgui.SameLine(0, 8);
                    imgui.TextColored(COL_ERR, '[!] no ' .. slot .. ' in this set');
                    if imgui.IsItemHovered() then
                        -- esc: imgui text is printf -- an unescaped '%' in a set
                        -- name prints a heap address.
                        imgui.SetTooltip(esc(string.format('"%s" has no %s entry, so this lock holds nothing:\n'
                            .. 'the slot keeps following your trigger rules. Give the set a %s piece,\n'
                            .. 'or lock the slot to a set that has one.', sn, slot, slot)));
                    end
                end
            end
        end
        imgui.EndChild();

        imgui.Separator();
        -- What is live RIGHT NOW, across every mode -- computed by the ENGINE's
        -- own planner (dispatch.modeLockPlan) against the modestate mirror, so
        -- this window and the arbiter can never disagree about who holds a slot.
        local plan, conflicts = M.modeLockLive();
        if type(plan) == 'table' then
            local live = {};
            for _, slot in ipairs(LOCK_SLOTS) do
                if plan[slot] ~= nil then
                    live[#live + 1] = slot .. '=' .. tostring(plan[slot].set);
                end
            end
            imgui.TextColored(COL_DIM, 'live now:');
            imgui.SameLine(0, 6);
            if #live > 0 then imgui.TextColored(COL_USABLE, esc(table.concat(live, '  ')));
            else imgui.TextColored(COL_DIM, '(no active mode locks a slot)'); end
        end
        -- Two active modes CAN name one slot. FIRST COME, FIRST SERVE (Henrik):
        -- whoever took it first holds it and the rest queue -- so this is a
        -- QUEUE, not an error, and it says so. A lock that silently lost would
        -- look exactly like a lock that does not work, which is why the losers
        -- are named at all.
        if conflicts ~= nil and #conflicts > 0 then
            imgui.TextColored(COL_SCORE, 'queued (first come, first serve):');
            for _, c in ipairs(conflicts) do
                imgui.TextColored(COL_DIM, string.format('   %s is held by "%s" (%s) -- "%s" (%s) waits',
                    c.slot, esc(tostring(c.kept.set)), esc(tostring(c.kept.by)),
                    esc(tostring(c.lost.set)), esc(tostring(c.lost.by))));
                if imgui.IsItemHovered() then
                    imgui.SetTooltip(esc(string.format(
                        'Both modes are active and both lock %s. The one that became active FIRST\n'
                        .. 'keeps it; turn "%s" off and "%s" takes the slot on the next dispatch --\n'
                        .. 'nothing to re-arm, the queue is worked out fresh every time.',
                        c.slot, tostring(c.kept.by), tostring(c.lost.set))));
                end
            end
        end

        if imgui.Button('Save & apply##mlsave', { 0, require('dlac\\ui\\uiscale').px(22) }) then
            trigCommit();
            trigSetStatus(string.format('Mode locks saved for %s (%d slot%s).',
                tostring(L.cond), nLocked, (nLocked == 1) and '' or 's'), false);
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Writes the trigger file and reloads it -- live immediately.');
        end
        imgui.SameLine(0, 8);
        if imgui.Button('Clear this value##mlclear', { 0, require('dlac\\ui\\uiscale').px(22) }) then
            if type(def.locks) == 'table' then
                def.locks[L.cond] = nil;
                if next(def.locks) == nil then def.locks = nil; end
            end
            trig.dirty = true;
        end
        if imgui.IsItemHovered() then imgui.SetTooltip(esc('Remove every lock for  mode = ' .. tostring(L.cond))); end
        imgui.SameLine(0, 8);
        if imgui.Button('Close##mlclose', { 0, require('dlac\\ui\\uiscale').px(22) }) then close = true; end
        if trig.dirty then
            imgui.SameLine(0, 10);
            imgui.TextColored(COL_ERR, 'uncommitted');
        end
        cond = L.cond;
    end
    return cond, close;
end
M.renderModeLocksBody = renderModeLocksBody;   -- headless render seam (smoke_ui ML*)

local function renderModeLocksWindow()
    if modeUI.locks == nil then return; end
    if trig.data == nil then modeUI.locks = nil; return; end
    local L = modeUI.locks;
    -- The Modes list also shows modes that exist ONLY as a rule reference (see
    -- the `modes` walk in the tab render) -- those have no entry in
    -- `trig.data.Modes` at all, and looking one up here and bailing made the
    -- button open a window that shut itself in the same frame. So an undefined
    -- mode gets a SCRATCH definition to edit, materialized into the file only
    -- when a lock is actually picked: opening a window must not write anything,
    -- and a mode that now carries locks genuinely does need a definition (the
    -- bare `{}` shape the mode editor already stores for a plain toggle).
    local defined = (type(trig.data.Modes) == 'table') and trig.data.Modes[L.mode] or nil;
    local def = defined or L.scratch;
    if def == nil then def = {}; L.scratch = def; end
    local open = { true };
    imgui.SetNextWindowSize({ 470, 520 }, ImGuiCond_FirstUseEver);
    if imgui.Begin('Mode locks: ' .. L.mode .. '###dlacmodelocks', open) then
        if defined == nil then
            imgui.TextColored(COL_DIM, 'This mode has no definition yet (your rules just refer to it).');
            imgui.TextColored(COL_DIM, 'Locking a slot here creates one.');
        end
        local cond, close = renderModeLocksBody(L.mode, def, L.cond);
        L.cond = cond;
        if defined == nil and type(def.locks) == 'table' and next(def.locks) ~= nil then
            trig.data.Modes = trig.data.Modes or {};
            trig.data.Modes[L.mode] = def;
            L.scratch = nil;
        end
        if close then modeUI.locks = nil; end
    end
    imgui.End();
    if modeUI.locks ~= nil and not open[1] then modeUI.locks = nil; end
end

-- ---------------------------------------------------------------------------
-- Rule boxes. Each Trigger renders in its OWN bordered box: conditions on the
-- left, ONE PER LINE, coloured by condition type ("method"); controls in a fixed
-- right-hand column whose X is computed per section from the longest condition
-- line, so every box in a section aligns.
-- ---------------------------------------------------------------------------

-- Distinct colour per condition type, so a rule's methods read at a glance.
local COND_COLORS = {
    status = { 0.55, 0.75, 1.00, 1.0 },  moving = { 0.55, 0.75, 1.00, 1.0 },
    intown = { 0.50, 0.82, 0.92, 1.0 },   -- location gate (v84): a teal-blue beside status/moving
    innationcontrol = { 0.50, 0.82, 0.92, 1.0 },   -- the other location gate (v177): inTown's colour
    mobtagged = { 0.95, 0.78, 0.35, 1.0 },
    incomingprotection = { 0.50, 0.82, 0.92, 1.0 },
    arcaneresonance = { 0.50, 0.82, 0.92, 1.0 },
    mode = { 0.80, 0.60, 1.00, 1.0 },
    skill = { 0.55, 0.85, 0.55, 1.0 },
    magictype = { 0.45, 0.80, 0.75, 1.0 }, abilitytype = { 0.45, 0.80, 0.75, 1.0 },
    ragetype = { 0.45, 0.80, 0.75, 1.0 },   -- a class of pact (v175), abilityType's colour
    readytype = { 0.45, 0.80, 0.75, 1.0 },  -- a class of Ready move (v179), the same
    element = { 0.95, 0.70, 0.45, 1.0 },  songtype = { 0.80, 0.85, 0.50, 1.0 },
    dayweatherbonus = { 0.60, 0.90, 0.90, 1.0 },
    weathermatch = { 0.55, 0.80, 0.95, 1.0 },
    -- dayMatch is weatherMatch's sibling but must not LOOK like it: the two fire on
    -- different worlds and a rule box that reads them as one colour hides that. The
    -- warm rose is the map's one free band (element/contains own the golds).
    daymatch = { 1.00, 0.70, 0.85, 1.0 },
    contains = { 0.95, 0.85, 0.45, 1.0 }, family = { 0.95, 0.85, 0.45, 1.0 },
    group = { 0.55, 0.80, 1.00, 1.0 },
    name = { 1.00, 0.95, 0.75, 1.0 },
    any = { 0.60, 0.60, 0.65, 1.0 },
    -- Player-state gates (v54 + v53 aliases): vitals warm red / blue / gold,
    -- buffs violet.
    playerhpbelow = { 1.00, 0.60, 0.55, 1.0 }, playerhpabove = { 1.00, 0.60, 0.55, 1.0 },
    playerhppercentbelow = { 1.00, 0.60, 0.55, 1.0 }, playerhppercentabove = { 1.00, 0.60, 0.55, 1.0 },
    playermpbelow = { 0.55, 0.70, 1.00, 1.0 }, playermpabove = { 0.55, 0.70, 1.00, 1.0 },
    playermppercentbelow = { 0.55, 0.70, 1.00, 1.0 }, playermppercentabove = { 0.55, 0.70, 1.00, 1.0 },
    hpbelow = { 1.00, 0.60, 0.55, 1.0 }, hpabove = { 1.00, 0.60, 0.55, 1.0 },
    mpbelow = { 0.55, 0.70, 1.00, 1.0 }, mpabove = { 0.55, 0.70, 1.00, 1.0 },
    tpbelow = { 0.95, 0.85, 0.50, 1.0 }, tpabove = { 0.95, 0.85, 0.50, 1.0 },
    buff = { 0.85, 0.65, 1.00, 1.0 },    buffnot = { 0.85, 0.65, 1.00, 1.0 },
    subjob = { 0.95, 0.80, 0.65, 1.0 },   -- engine v178: who you are, not how you are doing
    -- Pet conditions (engine v63): the pet family reads green; petName a shade
    -- lighter (identity, like `name` vs `skill`).
    pet = { 0.50, 0.90, 0.60, 1.0 }, petstatus = { 0.50, 0.90, 0.60, 1.0 },
    petname = { 0.75, 0.95, 0.60, 1.0 },
    -- The pet element tests (engine v172) wear their environment siblings'
    -- colours: the colour says WHICH test (net / weather / day -- the reason
    -- dayMatch got its own), the 'pet' in the name says whose element.
    petdayweatherbonus = { 0.60, 0.90, 0.90, 1.0 },
    petweathermatch = { 0.55, 0.80, 0.95, 1.0 },
    petdaymatch = { 1.00, 0.70, 0.85, 1.0 },
};

-- A rule's conditions as display lines (sorted, one per line; 'any' when empty).
local function condLines(when)
    local out = {};
    for k, v in pairs(when or {}) do
        local txt = (v == true) and trigPrettyKey(k) or (trigPrettyKey(k) .. ' = ' .. tostring(v));
        out[#out + 1] = { key = k, text = txt };
    end
    table.sort(out, function(a, b) return a.key < b.key; end);
    if #out == 0 then out[1] = { key = 'any', text = 'any' }; end
    return out;
end

local function textW(s)
    local ok, w = pcall(imgui.CalcTextSize, s);
    if ok and type(w) == 'number' then return w; end
    return #tostring(s) * 7;
end

-- Width of the reserved [on now]/[off now] marker column (widest marker + gap).
local function markW() return textW('[off now]') + 14; end

-- Live readout for the v53 player-state gates: an ADDON-state ctx the ENGINE's
-- own matchers run against (dsp._matchers -- the exact dispatch logic, never a
-- re-implementation). 1s throttle; the buff matcher memoizes its buff set on
-- the ctx, so buffs also read once per second. nil when unreadable
-- (pre-login) -> no marker rather than a wrong one.
local PSTATE_KEYS = {
    playerhpbelow = true, playerhpabove = true,
    playerhppercentbelow = true, playerhppercentabove = true,
    playermpbelow = true, playermpabove = true,
    playermppercentbelow = true, playermppercentabove = true,
    tpbelow = true, tpabove = true, buff = true, buffnot = true,
    subjob = true,   -- engine v178: pstateCtx reads the sub job beside the vitals
    -- v53 alias spellings (percent semantics) stay markable too
    hpbelow = true, hpabove = true, mpbelow = true, mpabove = true,
    -- Pet conditions (engine v63) light too: pet-out is exactly the kind of
    -- state you want to SEE holding while you build the rule.
    pet = true, petstatus = true, petname = true,
    -- ...and the pet element tests (engine v172): the matcher reads the day
    -- and weather through gData (nativedata, this state's own), so the marker
    -- lights the moment the avatar's day or weather comes round.
    petdayweatherbonus = true, petweathermatch = true, petdaymatch = true,
    -- inTown (engine v84): the [on now] marker reads your live zone through the
    -- engine's own matcher (zoneOf does GetMemberZone on the addon side), so you
    -- can watch it light up as you walk into a city while building the rule.
    intown = true,
    -- inNationControl (engine v177) the same way: its matcher reads the zone,
    -- your nation and feature\conquest's region owners on this side too.
    innationcontrol = true,
    mobtagged = true,
    incomingprotection = true,
    arcaneresonance = true,
};
-- LAC's EntityStatus resolution (constants.lua:236 via ResolveString's +1):
-- raw entity status 0 Idle / 1 Engaged / 2-3 Dead / 4 Zoning / 33 Resting.
local PET_STATUS_OF = { [0] = 'Idle', [1] = 'Engaged', [2] = 'Dead', [3] = 'Dead',
                        [4] = 'Zoning', [33] = 'Resting' };
local _psAt, _psCtx = -1, nil;
local function pstateCtx()
    if os.clock() < _psAt then return _psCtx; end
    _psAt = os.clock() + 1.0;
    _psCtx = nil;
    pcall(function()
        local party = AshitaCore:GetMemoryManager():GetParty();
        local hpp = party:GetMemberHPPercent(0);
        if hpp ~= nil then
            _psCtx = { player = { HPP = hpp, MPP = party:GetMemberMPPercent(0),
                                  HP = party:GetMemberHP(0), MP = party:GetMemberMP(0),
                                  TP = party:GetMemberTP(0) } };
            -- The sub job for the subJob marker (v178): the job id through
            -- jobgate's index -> abbreviation list; id 0 (none) stays nil.
            -- Inner pcall, like the pet read below.
            pcall(function()
                local sj = AshitaCore:GetMemoryManager():GetPlayer():GetSubJob();
                _psCtx.player.SubJob = require('dlac\\gear\\jobgate').JOBS[sj];
            end);
            -- ctx.pet for the pet markers (v63): the same read LAC's
            -- gData.GetPet does (data.lua:534) -- pet index 0 or pet HPP 0 is
            -- NO pet, so a dead pet reads as none here exactly like in the
            -- engine. Inner pcall: a pet read must never cost the vitals.
            pcall(function()
                local ent = AshitaCore:GetMemoryManager():GetEntity();
                local petIndex = ent:GetPetTargetIndex(party:GetMemberTargetIndex(0));
                if petIndex ~= 0 and ent:GetHPPercent(petIndex) ~= 0 then
                    _psCtx.pet = { Name = ent:GetName(petIndex),
                                   Status = PET_STATUS_OF[ent:GetStatus(petIndex)] or 'Unknown',
                                   HPP = ent:GetHPPercent(petIndex) };
                end
            end);
        end
    end);
    return _psCtx;
end
local function pstateHolds(key, v)
    local ctx = pstateCtx();
    if ctx == nil or dsp == nil or type(dsp._matchers) ~= 'table'
       or dsp._matchers[key] == nil then return nil; end
    local ok, res = pcall(dsp._matchers[key], v, ctx);
    if not ok then return nil; end
    return res == true;
end

-- Trigger CASES, read-side (issue #125). Over the EXISTING schema the `|` leg
-- (whenAny) already carries two shapes: a SINGLE-condition entry is a plain
-- standalone `|` condition (renders one line, exactly as today), and a
-- MULTI-condition entry (AND-within-OR) is a `| case` -- its own bordered box.
-- Splitting them here is the whole feature: a rule whose `|` leg holds only
-- single-condition entries yields ZERO cases and renders pixel-identical to
-- before (no new chrome for the 99%). Keys arrive lowercased from the model;
-- lowercased again defensively so a hand-written file loads the same.
local function caseSplit(whenAny)
    local singles, cases = {}, {};
    for _, e in ipairs(whenAny or {}) do
        local n, onlyKey, onlyVal = 0, nil, nil;
        for k, v in pairs(e) do n = n + 1; onlyKey, onlyVal = k, v; end
        if n == 1 then
            singles[#singles + 1] = { key = string.lower(tostring(onlyKey)), val = onlyVal };
        elseif n >= 2 then
            cases[#cases + 1] = e;
        end
    end
    return singles, cases;
end
M.caseSplit = caseSplit;   -- headless render-test seam (smoke_ui TC*)

-- The display lines for a full case leg (issue #126): its `&` conditions (first
-- plain, the rest prefixed '& '), then each internal `|` alternative as a '| ...'
-- line (a multi-condition alternative reads 'x & y'). This is the same visual
-- language the slice-1 whenAny `| case` boxes used (conditions sorted, first
-- plain, the rest '& '-prefixed), now the ONE renderer for every case box --
-- extended to `& cases` and `| cases` that carry an internal OR.
local function caseLegLines(when, whenAny)
    local lines = {};
    local andCls = {};
    for k, v in pairs(when or {}) do
        local lk = string.lower(tostring(k));
        andCls[#andCls + 1] = { key = lk,
            text = trigPrettyKey(lk) .. ((v == true) and '' or (' = ' .. tostring(v))) };
    end
    table.sort(andCls, function(a, b) return a.key < b.key; end);
    for i, cl in ipairs(andCls) do
        lines[#lines + 1] = { key = cl.key, text = ((i == 1) and '' or '& ') .. cl.text };
    end
    for _, e in ipairs(whenAny or {}) do
        local ep = {};
        for k, v in pairs(e) do
            local lk = string.lower(tostring(k));
            ep[#ep + 1] = { key = lk,
                text = trigPrettyKey(lk) .. ((v == true) and '' or (' = ' .. tostring(v))) };
        end
        table.sort(ep, function(a, b) return a.key < b.key; end);
        local txts = {};
        for _, x in ipairs(ep) do txts[#txts + 1] = x.text; end
        lines[#lines + 1] = { key = ep[1] and ep[1].key or 'any', text = '| ' .. table.concat(txts, ' & ') };
    end
    return lines;
end

-- Does a whole case leg hold RIGHT NOW? (ALL of `&`) OR (ANY internal `|`),
-- computed with the engine's own matcher per condition: nil (no marker) unless
-- EVERY condition is a live-evaluable player-state gate, since an action
-- condition cannot be judged at idle (it needs a real cast).
local function caseLegHolds(when, whenAny)
    local andAll, nAnd = true, 0;
    for k, v in pairs(when or {}) do
        local lk = string.lower(tostring(k));
        if PSTATE_KEYS[lk] == nil then return nil; end
        nAnd = nAnd + 1;
        local h = pstateHolds(lk, v);
        if h == nil then return nil; end
        if h == false then andAll = false; end
    end
    if whenAny == nil or #whenAny == 0 then
        -- NOT `(nAnd > 0) and andAll or nil`: with andAll == false that Lua
        -- ternary collapses to nil and [off now] would never show (maintainer
        -- fix at merge). nil is only for an EMPTY leg.
        if nAnd == 0 then return nil; end
        return andAll;
    end
    if nAnd > 0 and andAll then return true; end
    for _, e in ipairs(whenAny) do
        local ok = true;
        for k, v in pairs(e) do
            local lk = string.lower(tostring(k));
            if PSTATE_KEYS[lk] == nil then return nil; end
            local h = pstateHolds(lk, v);
            if h == nil then return nil; end
            if h == false then ok = false; end
        end
        if ok then return true; end
    end
    return false;
end

-- One rule box. colX = the section's aligned controls column. Returns 'remove'/'edit'/nil.
-- Bordered content boxes must never grow their own scrollbar: we size them to
-- their content and suppress the bar (a 1px estimate miss otherwise shows an
-- ugly full-height slider inside every box).
local BOX_FLAGS = ImGuiWindowFlags_NoScrollbar or 0;

-- Real per-line height (font + item spacing) -- hardcoded estimates clipped the
-- last line of taller boxes (a 4-value cycle lost its 4th value).
local function lineH()
    local lh = 21;
    pcall(function()
        local v = imgui.GetTextLineHeightWithSpacing();
        if type(v) == 'number' and v > 0 then lh = v; end
    end);
    return lh;
end

local function renderTrigRuleBox(h, i, r, setNames, colX)
    local id = h .. '_' .. tostring(i);
    local act = nil;
    local lines = condLines(r.when);
    -- | leg: split into standalone `|` conditions (single-condition entries --
    -- one line each, exactly as v54) and `| case` boxes (multi-condition
    -- entries -- rendered below). Only single-condition entries become orLines,
    -- so a rule with no multi-condition entries is byte-identical to before.
    local singles, cases = caseSplit(r.whenAny);
    local orLines = {};
    for _, s in ipairs(singles) do
        orLines[#orLines + 1] = { key = s.key, val = s.val,
            text = '| ' .. trigPrettyKey(s.key) .. ((s.val == true) and '' or (' = ' .. tostring(s.val))) };
    end
    -- Unified case boxes (issue #126): the together-block `& cases` first, then
    -- the standalone `| cases` -- BOTH the new-schema cases (r.cases) and the
    -- multi-condition whenAny entries (which ARE `| cases` with only `&` rows,
    -- from slice 1). Each descriptor carries pre-built display lines and a live
    -- marker; a rule with none of these renders pixel-identical to before.
    local caseBoxes = {};
    for _, c in ipairs(r.cases or {}) do
        if c.op == '&' then
            caseBoxes[#caseBoxes + 1] = { op = '& case',
                lines = caseLegLines(c.when, c.whenAny), holds = caseLegHolds(c.when, c.whenAny) };
        end
    end
    for _, case in ipairs(cases) do
        caseBoxes[#caseBoxes + 1] = { op = '| case',
            lines = caseLegLines(case, nil), holds = caseLegHolds(case, nil) };
    end
    for _, c in ipairs(r.cases or {}) do
        if c.op == '|' then
            caseBoxes[#caseBoxes + 1] = { op = '| case',
                lines = caseLegLines(c.when, c.whenAny), holds = caseLegHolds(c.when, c.whenAny) };
        end
    end
    -- The box takes exactly the height its TALLER column needs: conditions on the
    -- left; on the right the target (an inline equip payload gets one line per
    -- slot) plus the controls row. Nothing is clipped to a cap anymore.
    local parts = nil;
    if r.equip ~= nil then
        parts = {};
        for slot, item in pairs(r.equip) do parts[#parts + 1] = tostring(slot) .. ' = ' .. tostring(item); end
        table.sort(parts);
    end
    local lh = lineH();
    local leftH  = (#lines + #orLines) * lh;
    local rightH;
    if parts ~= nil then
        rightH = #parts * lh + 30;                     -- inline equip: one line per slot + controls
    else
        -- one line per TARGET SET (multi-set rules stack them, with reorder
        -- buttons riding each line) + the '+ overlay set' picker + controls row
        local nsets = (type(r.set) == 'table') and #r.set or ((r.set ~= nil) and 1 or 0);
        rightH = nsets * 22 + 26 + 30;
    end
    -- `| case` boxes stack below the together-block/target row, full width. Each
    -- box is a header line + one line per condition + border padding; the outer
    -- rule box grows to hold them (nothing is clipped -- the lineH() lesson).
    local caseH = {};
    local casesH = 0;
    for ci, box in ipairs(caseBoxes) do
        local hh = (1 + #box.lines) * lh + 14;         -- header + one line per row
        caseH[ci] = hh;
        casesH = casesH + hh + 4;                      -- +4 spacing between boxes
    end
    local boxH = math.max(leftH, rightH, 56) + 18 + casesH;
    imgui.BeginChild('##trgbox' .. id, { -1, boxH }, true, BOX_FLAGS);

    imgui.BeginGroup();                                -- left column: the methods
    -- The together-block carries the '& ' prefix whenever a `|` leg exists at
    -- all -- standalone conditions OR `| case` boxes (issue #125).
    local andPrefix = (#orLines > 0 or #caseBoxes > 0) and '& ' or '';
    for _, ln in ipairs(lines) do
        imgui.TextColored(COND_COLORS[ln.key] or COL_USABLE, esc(andPrefix .. ln.text));
        -- Stale group reference: a rule pointing at a missing / renamed group
        -- matches nothing -- mark it in place (parity with a set's [missing];
        -- hard rule 12, never a silent no-op).
        if ln.key == 'group' then
            local gv = r.when and r.when.group;
            local refs = (type(gv) == 'table') and gv or ((gv ~= nil) and { gv } or {});
            local miss = false;
            for _, gnm in ipairs(refs) do if not groupDefined(gnm) then miss = true; break; end end
            if miss then
                imgui.SameLine(0, 6);
                imgui.TextColored(COL_ERR, '[missing group]');
                if imgui.IsItemHovered() then
                    imgui.SetTooltip('No group with this name exists for this job -- the rule matches\nnothing and equips nothing. Create it in the Groups section (or fix the name).');
                end
            end
        end
        -- Same treatment for a stale MODE reference (2026-08-05). The picker means
        -- you can no longer AUTHOR one of these, but a hand-edited file, a
        -- blueprint import or a deleted cycle value can still carry one -- and a
        -- rule gated on a mode that does not exist is exactly the silent no-op
        -- hard rule 12 exists to forbid. Covers a whole missing mode AND a cycle
        -- value that was removed from a mode that still exists.
        if ln.key == 'mode' then
            local mv = r.when and r.when.mode;
            local refs = (type(mv) == 'table') and mv or ((mv ~= nil) and { mv } or {});
            local miss = false;
            for _, mnm in ipairs(refs) do if not modeDefined(mnm) then miss = true; break; end end
            if miss then
                imgui.SameLine(0, 6);
                imgui.TextColored(COL_ERR, '[missing mode]');
                if imgui.IsItemHovered() then
                    imgui.SetTooltip('No mode with this name (or this cycle value) is defined for this job --\nthe rule matches nothing and equips nothing. Create it in the Modes section,\nor pick a live one with the mode condition\'s dropdown.');
                end
            end
        end
        -- Player-state gate (v53): a live holds-right-now marker, so you can
        -- dial a threshold and watch it flip without leaving the tab (the
        -- [missing group] in-place-marker precedent). Display only -- the
        -- engine re-evaluates for real at every dispatch.
        if PSTATE_KEYS[ln.key] ~= nil then
            local holds = pstateHolds(ln.key, r.when and r.when[ln.key]);
            if holds ~= nil then
                -- RESERVED column at the left edge of the controls column: the
                -- markers sit straight under each other and can never clip
                -- into the set/controls side (field case: Henrik's screenshot,
                -- '[on now]' overlapping 'Default x').
                imgui.SameLine(colX - markW());
                imgui.TextColored(holds and COL_USABLE or COL_DIM,
                    holds and '[on now]' or '[off now]');
                if imgui.IsItemHovered() then
                    imgui.SetTooltip('Checked against your CURRENT vitals/buffs/sub job/pet/zone (refreshes every second)\nwith the engine\'s own matcher. The engine re-evaluates at every dispatch.');
                end
            end
        end
    end
    for _, ln in ipairs(orLines) do
        imgui.TextColored(COND_COLORS[ln.key] or COL_USABLE, esc(ln.text));
        -- The | leg gets the same live marker as the & leg: each OR condition
        -- is a single engine-matcher call, so it lights independently.
        if PSTATE_KEYS[ln.key] ~= nil then
            local holds = pstateHolds(ln.key, ln.val);
            if holds ~= nil then
                imgui.SameLine(colX - markW());   -- the reserved marker column
                imgui.TextColored(holds and COL_USABLE or COL_DIM,
                    holds and '[on now]' or '[off now]');
                if imgui.IsItemHovered() then
                    imgui.SetTooltip('Checked against your CURRENT vitals/buffs/sub job/pet/zone (refreshes every second)\nwith the engine\'s own matcher. The engine re-evaluates at every dispatch.');
                end
            end
        end
    end
    imgui.EndGroup();

    imgui.SameLine(colX);
    imgui.BeginGroup();                                -- right column: target + controls
    if parts ~= nil then
        for pi, p in ipairs(parts) do                  -- one slot per line
            imgui.TextColored(COL_DIM, (pi == 1) and '->' or '  ');
            imgui.SameLine(0, 6);
            imgui.TextColored(COL_SCORE, esc(p));
        end
    else
        -- Target sets, IN ORDER: one rule may wear several, later overlaying
        -- earlier per slot (field case: cast Madrigal -> the WindSkill base set,
        -- then the Madrigal overlay). ^ / v reorder; x removes; the combo adds.
        local slist = (type(r.set) == 'table') and r.set or ((r.set ~= nil) and { r.set } or {});
        local function writeBack()
            if #slist == 0 then r.set = nil;
            elseif #slist == 1 then r.set = slist[1];
            else r.set = slist; end
            trig.dirty = true;
        end
        local moveUp, moveDown, dropAt = nil, nil, nil;
        for si, sn in ipairs(slist) do
            imgui.TextColored(COL_DIM, (si == 1) and '->' or ' +');
            imgui.SameLine(0, 6);
            imgui.TextColored(COL_SCORE, esc(sn));
            local known = false;
            for _, nm in ipairs(setNames) do if nm == sn then known = true; break; end end
            if not known then
                -- the rule targets a set this profile doesn't define: the dispatch
                -- would match and then equip NOTHING -- say so where the rule lives
                imgui.SameLine(0, 6);
                imgui.TextColored(COL_ERR, '[missing]');
                if imgui.IsItemHovered() then
                    imgui.SetTooltip('No set with this name exists in the profile -- the trigger will\nmatch but this entry equips nothing. Create it in the Sets tab.');
                end
            end
            if #slist > 1 then
                imgui.SameLine(0, 10);
                if imgui.SmallButton('^##trgsu' .. id .. '_' .. si) and si > 1 then moveUp = si; end
                imgui.SameLine(0, 2);
                if imgui.SmallButton('v##trgsd' .. id .. '_' .. si) and si < #slist then moveDown = si; end
                if imgui.IsItemHovered() then
                    imgui.SetTooltip('Order matters: LATER sets overlay earlier ones per slot.');
                end
            end
            imgui.SameLine(0, 4);
            if imgui.SmallButton('x##trgsx' .. id .. '_' .. si) then dropAt = si; end
        end
        if moveUp ~= nil then slist[moveUp], slist[moveUp - 1] = slist[moveUp - 1], slist[moveUp]; writeBack(); end
        if moveDown ~= nil then slist[moveDown], slist[moveDown + 1] = slist[moveDown + 1], slist[moveDown]; writeBack(); end
        if dropAt ~= nil then table.remove(slist, dropAt); writeBack(); end
        imgui.TextColored(COL_DIM, (#slist == 0) and '->' or '  ');
        imgui.SameLine(0, 6);
        imgui.PushItemWidth(170);
        local addPick = setPickCombo('##trgset' .. id, (#slist == 0) and '(pick set)' or '+ overlay set', slist);
        if addPick ~= nil then
            slist[#slist + 1] = addPick;
            writeBack();
        end
        imgui.PopItemWidth();
        if imgui.IsItemHovered() then
            imgui.SetTooltip('One rule can wear SEVERAL sets: they apply in order, later overlaying\nearlier per slot (cast Madrigal -> WindSkill base, Madrigal on top).');
        end
    end

    if r.key then imgui.TextColored(COL_DIM, 'Key: ' .. r.key); end
    -- controls row: prio (dim = automatic, gold = custom) + edit + remove.
    -- The auto-priority chip must show the number the ENGINE derives: it scans
    -- BOTH legs (`when` AND `whenAny`), so a rule whose highest-tier condition
    -- lives on the `|` leg (or in a `| case`) displayed a lower number than the
    -- engine assigned. Pass whenAny too (issue #125 priority-chip fix).
    local defP = (hasDispatch and type(dsp.defaultPriority) == 'function') and dsp.defaultPriority(r.when, r.whenAny, r.cases) or 10;
    local isAuto = (r.priority == nil);
    local eff = r.priority or defP;
    imgui.TextColored(isAuto and COL_DIM or COL_SCORE, isAuto and 'prio (auto)' or 'prio');
    imgui.SameLine(0, 4);
    local b = trig._prioBuf[id];
    if b == nil or b.was ~= eff then b = { v = { eff }, was = eff }; trig._prioBuf[id] = b; end
    imgui.PushItemWidth(52);
    if imgui.InputInt('##trgprio' .. id, b.v, 0) then
        local nv = tonumber(b.v[1]);
        if nv ~= nil and nv ~= eff then
            r.priority = (nv ~= defP) and nv or nil;   -- typing the automatic value returns to auto
            b.was = nv;
            trig.dirty = true;
        end
    end
    imgui.PopItemWidth();
    if imgui.IsItemHovered() then
        imgui.SetTooltip(string.format('Priority: higher overlays lower; every matching rule applies.\nAutomatic from specificity = %d. Type another number to override;\ntype %d again to go back to automatic.', defP, defP));
    end
    imgui.SameLine(0, 10);
    if imgui.SmallButton('edit##trgedit' .. id) then act = 'edit'; end
    if imgui.IsItemHovered() then imgui.SetTooltip('Edit this rule in the rule builder.'); end
    if hasBlueprints then
        imgui.SameLine(0, 4);
        if imgui.SmallButton('bp##trgbp' .. id) then act = 'blueprint'; end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Save as Blueprint: capture this rule into your per-character library,\nready to stamp onto any job (Blueprints section).');
        end
    end
    if hasRuleCopy then
        imgui.SameLine(0, 4);
        if imgui.SmallButton('copy to...##trgcp' .. id) then act = 'copyto'; end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Copy this rule into OTHER JOBS -- tick them in the window that opens\n(All jobs is one click), and the rule lands in the same handler there.\nYour other profiles are offered too. A Blueprint stamps onto the one\njob you are standing in; this reaches all of them at once.');
        end
    end
    imgui.SameLine(0, 4);
    if imgui.SmallButton('x##trgdel' .. id) then act = 'remove'; end
    if imgui.IsItemHovered() then imgui.SetTooltip('Remove this rule.'); end
    imgui.EndGroup();

    -- Case boxes: the together-block `& cases` then the standalone `| cases`
    -- (issue #126), plus the slice-1 multi-condition whenAny `| cases` -- each a
    -- bordered, indented box below the rule body, the same visual language the
    -- editor slice will reuse. A live [on now]/[off now] rides the header when the
    -- whole leg is player-state-evaluable; a case with an action condition shows
    -- no marker (it cannot be judged at idle -- caseLegHolds returns nil).
    if #caseBoxes > 0 then
        imgui.Indent(12);
        for ci, box in ipairs(caseBoxes) do
            imgui.BeginChild('##trgcase' .. id .. '_' .. ci, { -1, caseH[ci] }, true, BOX_FLAGS);
            imgui.TextColored(COL_HEADER, box.op);      -- '& case' or '| case'
            if box.holds ~= nil then
                imgui.SameLine(0, 8);
                imgui.TextColored(box.holds and COL_USABLE or COL_DIM,
                    box.holds and '[on now]' or '[off now]');
                if imgui.IsItemHovered() then
                    imgui.SetTooltip('The whole case holds only when ALL its conditions do (checked against your\nCURRENT state every second with the engine\'s own matcher). The engine\nre-evaluates at every dispatch.');
                end
            end
            for _, cl in ipairs(box.lines) do
                imgui.TextColored(COND_COLORS[cl.key] or COL_USABLE, esc(cl.text));
            end
            imgui.EndChild();
        end
        imgui.Unindent(12);
    end

    imgui.EndChild();
    return act;
end
-- Exposed as a headless render-test seam ON PURPOSE (the captureModeToLibrary
-- precedent): the case path -- caseLegLines / caseLegHolds / the indented case
-- BeginChild boxes -- only RUNS when a case-bearing rule renders, so a load test
-- proves nothing about it. smoke_ui TC* drives it against a stub imgui.
M.renderTrigRuleBox = renderTrigRuleBox;

-- This window stays independent of the Triggers editor and its draft.
function M.renderModeMenu(ui)
    if not hasDispatch or not hasImgui then return; end
    local names, defs, live = dsp.floatingModes();
    if not names then return; end

    local flags = (ImGuiWindowFlags_NoTitleBar or 0) + (ImGuiWindowFlags_AlwaysAutoResize or 0)
                + (ImGuiWindowFlags_NoCollapse or 0) + (ImGuiWindowFlags_NoFocusOnAppearing or 0)
                + (ImGuiWindowFlags_NoSavedSettings or 0);
    if ui._modePos then imgui.SetNextWindowPos(ui._modePos, ImGuiCond_Once or 0); end
    ui._modeOpenT = ui._modeOpenT or { true };
    local clicked;
    if imgui.Begin('##dlac_modefloat', ui._modeOpenT, flags) then
        for i, key in ipairs(names) do
            if i > 1 and ui._modeVertical == false then imgui.SameLine(); end
            local name, value = defs[key].name, live[key];
            local label = name .. ': ' .. (value == true and 'ON' or value or 'off');
            if imgui.SmallButton(label .. '###modefloat_' .. key) then
                clicked = name;
            end
            if imgui.IsItemHovered() then
                imgui.SetTooltip(defs[key].values and 'Click for next value' or 'Click to toggle');
            end
        end
        local x, y = imgui.GetWindowPos();
        if type(x) == 'table' then y = x[2] or x.y; x = x[1] or x.x; end
        if type(x) == 'number' and type(y) == 'number' then
            x, y = math.floor(x), math.floor(y);
            if not ui._modePos or ui._modePos[1] ~= x or ui._modePos[2] ~= y then
                ui._modePos = { x, y };
                ui._modeMovedAt = os.clock() + 1;
            end
        end
    end
    imgui.End();
    if clicked then
        dsp.changeMode(clicked);
        trig._modeStateAt = -1;
    end
    if ui._modeMovedAt and os.clock() >= ui._modeMovedAt then
        ui._modeMovedAt, ui._flagsDirty = nil, true;
    end
end

-- One mode box (rule-box language, content-fit height): identity + cycle values
-- on the left (current value highlighted), live button + bind + edit on the right.
local function renderModeBox(m, def, cur, colX)
    local isCycle = (def ~= nil and def.values ~= nil);
    local lh = lineH();
    local leftH  = (1 + (isCycle and #def.values or 0)) * lh;   -- name line + one per value
    local rightH = 26 + 24;                            -- action button + bind/edit row
    local boxH = math.max(leftH, rightH, 56) + 18;
    imgui.BeginChild('##trgmbox' .. m, { -1, boxH }, true, BOX_FLAGS);

    imgui.BeginGroup();                                -- left: identity + cycle values
    imgui.TextColored(COND_COLORS.mode, esc(m));
    imgui.SameLine(0, 10);
    imgui.TextColored(COL_DIM, isCycle and 'cycle' or 'toggle');
    if isCycle then
        for i, v in ipairs(def.values) do
            local active = ((type(cur) == 'string') and (string.lower(cur) == string.lower(v)))
                           or (cur == nil and i == 1);          -- engine defaults to the first
            imgui.TextColored(active and COL_SCORE or COL_DIM,
                string.format('  %d. %s%s', i, esc(v), active and '   <' or ''));
        end
    end
    imgui.EndGroup();

    imgui.SameLine(colX);
    imgui.BeginGroup();                                -- right: live button + bind + edit
    local styled = (ImGuiCol_Button ~= nil);
    if isCycle then
        local shown = (type(cur) == 'string') and cur or (def.values[1] or '?');
        if styled then imgui.PushStyleColor(ImGuiCol_Button, { 0.20, 0.42, 0.58, 1.0 }); end
        if imgui.Button(string.format('%s: %s##trgmode_%s', m, shown, m), { 0, require('dlac\\ui\\uiscale').px(24) }) then
            pcall(function() AshitaCore:GetChatManager():QueueCommand(1, '/dl mode ' .. m); end);
            trig._modeStateAt = -1;
        end
        if styled then imgui.PopStyleColor(1); end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Advance the cycle (also: /dl mode ' .. esc(m) .. ', or the keybind).\nRules match a value with  mode = ' .. esc(m) .. ':<value>');
        end
    else
        local on = (cur ~= nil);
        if styled then
            imgui.PushStyleColor(ImGuiCol_Button, on and { 0.15, 0.55, 0.20, 1.0 } or { 0.22, 0.22, 0.27, 1.0 });
        end
        if imgui.Button(string.format('%s: %s##trgmode_%s', m, on and 'ON' or 'off', m), { 0, require('dlac\\ui\\uiscale').px(24) }) then
            pcall(function() AshitaCore:GetChatManager():QueueCommand(1, '/dl mode ' .. m .. ' toggle'); end);
            trig._modeStateAt = -1;
        end
        if styled then imgui.PopStyleColor(1); end
        if imgui.IsItemHovered() then imgui.SetTooltip('Toggle on/off (also macro-able: /dl mode ' .. esc(m) .. ').'); end
    end
    imgui.TextColored(COL_DIM, (def ~= nil and def.bind ~= nil) and ('bind: ' .. def.bind) or 'bind: (none)');
    imgui.SameLine(0, 12);
    if imgui.SmallButton('edit##trgmedit_' .. m) then openModeEditor(m, def); end
    if imgui.IsItemHovered() then imgui.SetTooltip('Edit this mode (values / keybind / delete).'); end
    -- MODE LOCKS (2026-08-03): the slots this mode freezes to one named set.
    -- The count sits ON the button, because a mode that overrules every trigger
    -- rule for four slots must not look identical to one that does nothing.
    imgui.SameLine(0, 6);
    local nLk = 0;
    for _, slots in pairs((def ~= nil and type(def.locks) == 'table') and def.locks or {}) do
        for _ in pairs(slots) do nLk = nLk + 1; end
    end
    if nLk > 0 then
        local gold = (ImGuiCol_Button ~= nil);
        if gold then imgui.PushStyleColor(ImGuiCol_Button, { 0.42, 0.34, 0.12, 1.0 }); end
        if imgui.SmallButton(string.format('locks (%d)##trgmlk_%s', nLk, m)) then openModeLocks(m, def); end
        if gold then imgui.PopStyleColor(1); end
    else
        if imgui.SmallButton('locks##trgmlk_' .. m) then openModeLocks(m, def); end
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Mode locks: pin slots to ONE set while this mode is active.\n'
            .. 'Those slots stop following your trigger rules entirely -- for weapons a\n'
            .. 'melee mode must never swap, or DT pieces that have to stay on no matter\n'
            .. 'what fires. Opens a window with all 16 slots.');
    end
    -- Save THIS ONE mode to the Mode library (Henrik 2026-07-25). The section-level
    -- "Save this job's modes..." takes all of them; this is the per-mode twin, and the
    -- sibling of the Blueprints "save this rule" button. A name already in the library
    -- arms a gold "replace?" second click rather than silently updating it -- the
    -- library is shared text, so overwriting an entry is never a one-click accident.
    imgui.SameLine(0, 6);
    if trig._modeCapArm == m then
        local gold = (ImGuiCol_Button ~= nil);
        if gold then imgui.PushStyleColor(ImGuiCol_Button, { 0.55, 0.45, 0.15, 1.0 }); end
        if imgui.SmallButton('replace?##trgmlib_' .. m) then
            trig._modeCapArm = nil;
            M.captureModeToLibrary(m, true);
        end
        if gold then imgui.PopStyleColor(1); end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Overwrite the library entry of this name with THIS job\'s version.');
        end
    else
        if imgui.SmallButton('lib##trgmlib_' .. m) then
            if M.captureModeToLibrary(m, false) == 'exists' then trig._modeCapArm = m; end
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Save this mode to your Mode library, so you can stamp it onto any other job.\nAlready in the library? The button turns into a "replace?" confirm.');
        end
    end
    -- x: delete without opening the editor (Henrik 2026-07-20). Same flow as
    -- the editor's Delete mode -- unreferenced deletes (and commits) at once,
    -- references open the cleanup window -- behind the red second-click
    -- confirm, because the delete writes the file immediately.
    imgui.SameLine(0, 6);
    if trig._modeDelArm == m then
        local red = (ImGuiCol_Button ~= nil);
        if red then imgui.PushStyleColor(ImGuiCol_Button, { 0.72, 0.18, 0.18, 1.0 }); end
        if imgui.SmallButton('sure?##trgmdel_' .. m) then
            trig._modeDelArm = nil;
            local rr = modeCondRefs(trig.data, m, false);
            local sr = (deps ~= nil and type(deps.modeSetRefs) == 'function')
                and deps.modeSetRefs(m, false) or { refs = {} };
            if #rr.rules == 0 and #(sr.refs or {}) == 0 then
                deleteModeNow(m);
                trigSetStatus(string.format('Deleted mode "%s" (nothing referenced it) -- live now.', m), false);
            else
                modeUI.del = { name = m, rules = rr.rules, sets = sr.refs or {} };
            end
        end
        if red then imgui.PopStyleColor(1); end
    else
        if imgui.SmallButton('x##trgmdel_' .. m) then trig._modeDelArm = m; end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Delete this mode -- the second (red) click confirms.\nIf rules or set entries still reference it, the reference window\nopens first (with its one-click "delete all").');
        end
    end
    imgui.EndGroup();

    imgui.EndChild();
end

local function renderModesSection(defs, modes)
    if deps.ui ~= nil then
        local vertical = deps.ui._modeVertical ~= false;
        imgui.PushItemWidth(require('dlac\\ui\\uiscale').px(120));
        if imgui.BeginCombo('Floating menu layout##modelayout', vertical and 'Vertical' or 'Horizontal') then
            if imgui.Selectable('Vertical##modevertical', vertical) then vertical = true; end
            if imgui.Selectable('Horizontal##modehorizontal', not vertical) then vertical = false; end
            imgui.EndCombo();
            if vertical ~= (deps.ui._modeVertical ~= false) then
                deps.ui._modeVertical = vertical;
                deps.ui._flagsDirty = true;
            end
        end
        imgui.PopItemWidth();
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Vertical puts each mode on its own row. Horizontal places them side by side.');
        end
    end
    local mstate = trigModeState();
    local toggles, cycles = {}, {};
    for _, m in ipairs(modes) do
        local def = defs[m];
        if def ~= nil and def.values ~= nil then cycles[#cycles + 1] = m; else toggles[#toggles + 1] = m; end
    end

    -- aligned controls column shared by both groups (longest left line wins)
    local colX = 200;
    for _, m in ipairs(modes) do
        local w = textW(m) + 84;
        if w > colX then colX = w; end
        local def = defs[m];
        if def ~= nil and def.values ~= nil then
            for _, v in ipairs(def.values) do
                local w2 = textW('  9. ' .. v .. '   <') + 40;
                if w2 > colX then colX = w2; end
            end
        end
    end
    local avail = imgui.GetContentRegionAvail();
    if type(avail) == 'number' and colX > avail * 0.55 then colX = avail * 0.55; end

    imgui.TextColored(COL_HEADER, 'Toggles');
    imgui.SameLine(0, 10);
    imgui.TextColored(COL_DIM, 'on/off switches; rules match them with  mode = Name');
    if #toggles == 0 then imgui.TextColored(COL_DIM, '(none)'); end
    for _, m in ipairs(toggles) do renderModeBox(m, defs[m], mstate[string.lower(m)], colX); end

    imgui.Spacing();
    imgui.TextColored(COL_HEADER, 'Cycles');
    imgui.SameLine(0, 10);
    imgui.TextColored(COL_DIM, 'one active value from a list; rules match with  mode = Name:Value');
    if #cycles == 0 then imgui.TextColored(COL_DIM, '(none)'); end
    for _, m in ipairs(cycles) do renderModeBox(m, defs[m], mstate[string.lower(m)], colX); end

    imgui.Spacing();
    if imgui.Button('+ Mode...##trgaddmode', { 0, require('dlac\\ui\\uiscale').px(26) }) then
        modeUI.startOn = nil;
        modeUI.floating[1] = false;
        modeUI.name[1] = ''; modeUI.kind = 'toggle'; modeUI.values = {};
        modeUI.valInput[1] = ''; modeUI.bind[1] = ''; modeUI.set = nil; modeUI.editing = nil;
        trig._openModePopup = true;
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Create a mode: a simple ON/OFF toggle, or a cycle list (weapon sets etc.).');
    end
end

-- Adding ONE condition to the pending list -- the pure rule behind the two
-- [+ &] / [+ |] buttons, lifted out so it can be tested without imgui.
--
-- The & leg is a MAP (`when = { k = v }`): one value per condition type. So a
-- repeat of the same type cannot stack -- and stacking would be meaningless
-- anyway (name = "test" AND name = "testar" can never both hold; the engine's
-- `ci` matcher compares ONE string). It therefore replaces.
--
-- Replacing is right when you are correcting a value and wrong when you meant
-- "either" -- Henrik's field case: name = test, then name = testar silently ate
-- the first with no word said. So the replace now REPORTS: it returns the note
-- to show and the swap that produced it, and the caller offers the one-click
-- move of BOTH values into the | leg (orBothToAny below).
--
-- The | leg stacks freely: duplicates there are the whole point.
-- Returns note (string|nil), swap ({ key, prev, cur }|nil). Mutates `conds`.
local function pushCond(conds, key, val, isOr)
    if type(conds) ~= 'table' or key == nil or val == nil then return nil, nil; end
    -- Same-type test is CASE-INSENSITIVE: the pickers spell a key as the def does
    -- (magicType, playerHPBelow) while an edited rule loads its keys lowercased off
    -- the file, and saving lowercases both. A case-sensitive test let an edit stack
    -- two rows of one type, of which the save kept exactly one -- silently.
    local lkey = string.lower(tostring(key));
    if not isOr then
        for _, c in ipairs(conds) do
            if string.lower(tostring(c.key)) == lkey and not c.any then
                local prev = c.value;
                c.value = val;
                if tostring(prev) == tostring(val) then return nil, nil; end   -- same value: nothing happened
                local pretty = trigPrettyKey(lkey);
                return string.format('%s replaced: %s -> %s. The & leg holds ONE value per condition type.',
                    pretty, tostring(prev), tostring(val)), { key = key, prev = prev, cur = val };
            end
        end
    end
    conds[#conds + 1] = { key = key, value = val, any = isOr or nil };
    return nil, nil;
end
M._pushCond = pushCond;   -- headless test seam (the _modeCondRefs idiom)

-- The escape hatch offered beside a replace note: "I meant either, not both".
-- Drops every & row of that condition type and puts BOTH values in the | leg,
-- so the rule fires on either one. Returns true when it changed something.
local function orBothToAny(conds, swap)
    if type(conds) ~= 'table' or type(swap) ~= 'table' or swap.key == nil then return false; end
    local lkey = string.lower(tostring(swap.key));
    for i = #conds, 1, -1 do
        local c = conds[i];
        if string.lower(tostring(c.key)) == lkey and not c.any then table.remove(conds, i); end
    end
    conds[#conds + 1] = { key = swap.key, value = swap.prev, any = true };
    conds[#conds + 1] = { key = swap.key, value = swap.cur,  any = true };
    return true;
end
M._orBothToAny = orBothToAny;   -- headless test seam

-- ---------------------------------------------------------------------------
-- Trigger CASES, edit-side (issue #127). The rule builder gains a second tier:
-- besides the body (case 1), a rule may carry extra `& cases` and `| cases`,
-- each built with the IDENTICAL flat-rows shape the body uses. These three pure
-- seams own the model translation both directions and are tested headless
-- (smoke_ui) -- the render code below only wires the picker into them.
-- ---------------------------------------------------------------------------

-- One condition MAP -> sorted `&` builder rows ({ key, value }). Shared by the
-- body & leg and by every case's & leg on load.
local function condRowsAnd(map)
    local rows = {};
    for k, v in pairs(map or {}) do rows[#rows + 1] = { key = k, value = v }; end
    table.sort(rows, function(a, b) return tostring(a.key) < tostring(b.key); end);
    return rows;
end

-- Load a rule into the builder's flat shape (issue #127). The body & leg and the
-- SINGLE-condition `|` entries become addConds rows exactly as before; a
-- MULTI-condition `|` entry (AND-within-OR) loads as a `| case` box instead of
-- flattening into separate `|` rows -- THE fix for the editor's flatten
-- corruption. Each `cases`-list entry loads as its own box. Returns
-- (conds, cases): conds are body rows, cases are { op, conds } builder cases.
local function loadCases(rule)
    local conds, cases = {}, {};
    if type(rule) ~= 'table' then return conds, cases; end
    for _, row in ipairs(condRowsAnd(rule.when)) do conds[#conds + 1] = row; end
    for _, e in ipairs(rule.whenAny or {}) do
        if type(e) == 'table' then
            local n, ok, ov = 0, nil, nil;
            for k, v in pairs(e) do n = n + 1; ok, ov = k, v; end
            if n == 1 then
                conds[#conds + 1] = { key = ok, value = ov, any = true };
            elseif n >= 2 then
                cases[#cases + 1] = { op = '|', conds = condRowsAnd(e) };
            end
        end
    end
    for _, c in ipairs(rule.cases or {}) do
        if type(c) == 'table' and (c.op == '&' or c.op == '|') then
            local cc = condRowsAnd(c.when);
            -- A case's own `|` leg loads as its `|` rows. A hand-written
            -- multi-condition internal alternative -- a depth the editor cannot
            -- represent (one-tier cap) but the ENGINE honors as AND-within-OR --
            -- splits to standalone singles here, and the split is SAID on the
            -- case box (the & leg's law, both tiers: the change was right, the
            -- silence was the bug). Cancel keeps the file as written.
            local split = false;
            for _, e in ipairs(c.whenAny or {}) do
                if type(e) == 'table' then
                    local n = 0;
                    for k, v in pairs(e) do
                        n = n + 1;
                        cc[#cc + 1] = { key = k, value = v, any = true };
                    end
                    if n >= 2 then split = true; end
                end
            end
            cases[#cases + 1] = { op = c.op, conds = cc,
                note = split and 'combined | entry split: each condition now stands alone (Save keeps the split)' or nil };
        end
    end
    -- Case 1's op (field iteration 2026-07-26). A rule with a body is anchored
    -- by it: case 1 = the body, op '&'. A rule whose body is EMPTY (a pure-OR
    -- rule -- when = {} with cases, or the old whenAny-only form) promotes its
    -- first case into the case-1 seat, op and all, so the editor never shows
    -- an empty un-savable body box.
    local bodyOp, bodyNote = '&', nil;
    if #conds == 0 and #cases > 0 then
        local nb = table.remove(cases, 1);
        conds, bodyOp, bodyNote = nb.conds, nb.op, nb.note;   -- a split note rides along
    end
    return conds, cases, bodyOp, bodyNote;
end
M._loadCases = loadCases;   -- headless test seam

-- Flat builder rows -> (when map, whenAny list). The & leg is a map (one value
-- per type); the | leg is a list of single-condition entries. Keys lowercased,
-- exactly as the body save has always written them.
local function buildLegs(conds)
    local when, whenAny = {}, nil;
    for _, c in ipairs(conds or {}) do
        if c.any then
            whenAny = whenAny or {};
            whenAny[#whenAny + 1] = { [string.lower(tostring(c.key))] = c.value };
        else
            when[string.lower(tostring(c.key))] = c.value;
        end
    end
    return when, whenAny;
end
M._buildLegs = buildLegs;   -- headless test seam

-- CANONICAL case legs (field round 2, 2026-07-26 -- Henrik's /dl why screen).
-- A case whose `&` leg is EMPTY and whose `|` leg holds exactly ONE entry means
-- just that entry -- fold it into the `&` leg. Identical semantics (a case holds
-- iff its & leg holds or any | entry does; with one lone entry the two legs say
-- the same thing), but without the fold a lone `+ |` click inside a case saves
-- { when = {}, whenAny = { {..} } }: the label grows an 'any|', the /dl why name
-- reads 'case (x)' instead of 'standalone x', and the serializer's oldest-form
-- fold misses it -- stamping the version guard on a rule the old schema can
-- express. The BODY never folds (case-less labels stay byte-for-byte stable).
local function foldLoneAny(when, whenAny)
    if next(when) == nil and whenAny ~= nil and #whenAny == 1 then
        return whenAny[1], nil;
    end
    return when, whenAny;
end

-- Builder cases -> the rule's `cases` list (issue #127). Each case's flat rows
-- become its own { op, when, whenAny }; an EMPTY case (no live leg) is dropped
-- here as a last defense -- the popup already refuses to save while one exists,
-- so nothing is lost silently. Canonical form is the SERIALIZER's job: a `| case`
-- of only `&` rows folds back to a whenAny multi-entry (oldest-form-first), so a
-- hand-written AND-within-OR re-saves byte-identically. Returns the list or nil.
local function buildCases(addCases)
    local cases = nil;
    for _, cs in ipairs(addCases or {}) do
        if type(cs) == 'table' and (cs.op == '&' or cs.op == '|') then
            local when, whenAny = buildLegs(cs.conds);
            when, whenAny = foldLoneAny(when, whenAny);
            if next(when) ~= nil or (whenAny ~= nil and #whenAny > 0) then
                cases = cases or {};
                cases[#cases + 1] = { op = cs.op, when = when, whenAny = whenAny };
            end
        end
    end
    return cases;
end
M._buildCases = buildCases;   -- headless test seam

-- The whole rule shape from the builder's three fields (field iteration
-- 2026-07-26). Case 1 anchored ('&', the default) saves exactly as always:
-- its rows are the body. Case 1 flipped to OR ('|') stands alone -- its rows
-- ride the cases list as a leading | case and the saved body EMPTIES; the
-- engine's OR-only law (matches(): nAnd > 0) keeps such a rule from being
-- always-on, and the serializer folds it oldest-form when it can (a plain
-- | case becomes a whenAny entry -- no cases list, no guard).
local function buildRuleShape(conds, bodyOp, addCases)
    local when, whenAny = buildLegs(conds);
    local cases = buildCases(addCases);
    if bodyOp == '|' and (next(when) ~= nil or whenAny ~= nil) then
        -- Case 1 rides the cases list, so it takes the canonical case legs too.
        when, whenAny = foldLoneAny(when, whenAny);
        local list = { { op = '|', when = when, whenAny = whenAny } };
        for _, c in ipairs(cases or {}) do list[#list + 1] = c; end
        when, whenAny, cases = {}, nil, list;
    end
    return when, whenAny, cases;
end
M._buildRuleShape = buildRuleShape;   -- headless test seam

-- Is there a case with no conditions at all? The popup refuses to save while one
-- exists (an empty case is never saved silently -- acceptance criterion).
local function hasEmptyCase(addCases)
    for _, cs in ipairs(addCases or {}) do
        if type(cs) == 'table' and (type(cs.conds) ~= 'table' or #cs.conds == 0) then return true; end
    end
    return false;
end
M._hasEmptyCase = hasEmptyCase;   -- headless test seam

-- Deep-copy a builder conds list (issue #128, copy-case). Every row is cloned,
-- including a table VALUE (a mode list), so editing the duplicate can never reach
-- back into the original -- an EDITABLE duplicate, not a shared reference. Copying
-- a box's rows into a fresh case is the whole of "copy case" and "copy the rule
-- body into a new case"; the op rides along at the call site. Pure seam, tested
-- headless for independence (TE54-TE55).
local function copyConds(conds)
    local out = {};
    for _, c in ipairs(conds or {}) do
        if type(c) == 'table' then
            local v = c.value;
            if type(v) == 'table' then
                local vv = {};
                for i, x in ipairs(v) do vv[i] = x; end
                v = vv;
            end
            out[#out + 1] = { key = c.key, value = v, any = c.any };
        end
    end
    return out;
end
M._copyConds = copyConds;   -- headless test seam

-- Add-rule popup: build conditions (type + value, [+ condition] to AND more), pick the
-- target set, optional priority, Add.
local function renderTrigAddPopup()
    if not imgui.BeginPopup('##dlac_trigadd') then return; end
    local h = trig.addFor;
    if h == nil then imgui.EndPopup(); return; end
    local bpEditing = (trig._bpEdit ~= nil);   -- editing a Blueprint library entry, not a job rule
    local editing = (trig.editIdx ~= nil) or bpEditing;
    local title = bpEditing and ('Edit Blueprint (' .. h .. ' rule)')
                  or ((editing and 'Edit ' or 'New ') .. h .. ' rule');
    imgui.TextColored(COL_HEADER, title);
    imgui.Separator();

    local defs = COND_DEFS[h] or {};
    -- Panel-text standard (issue #128): the case-box header carries its
    -- one-sentence semantics in a HOVER off an underlined label, not an inline
    -- paragraph. helpLabel takes the caller's imgui handle and degrades to plain
    -- coloured text when the binding lacks the draw-list, so it is never
    -- load-bearing (the Mode-library precedent below).
    local _usok, ust = pcall(require, 'dlac\\ui\\uistyle');
    local hasHelp = _usok and type(ust) == 'table' and type(ust.helpLabel) == 'function';

    -- 'e' on a pending row: load the condition back into the pickers and lift
    -- the row out, so a small tweak never means retype-from-scratch (Henrik).
    -- Re-add with + & or + | -- moving a condition between legs is the same
    -- motion. v53 alias spellings edit into their canonical percent params.
    local KEY_ALIAS = { hpbelow = 'playerhppercentbelow', hpabove = 'playerhppercentabove',
                        mpbelow = 'playermppercentbelow', mpabove = 'playermppercentabove' };
    -- editCond/condRowButtons/renderCondList take the target `conds` list so the
    -- body AND every case reuse the IDENTICAL flow (issue #127): the picker is
    -- shared, the +&/+| buttons and the pending-row edit/x route to whichever
    -- container owns them.
    local function editCond(conds, ci)
        local c = conds[ci];
        if c == nil or type(c.value) == 'table' then return; end   -- list values: delete + re-add
        local key = string.lower(tostring(c.key));
        key = KEY_ALIAS[key] or key;
        -- A cascade parameter: find the cascade carrying this key. A key can
        -- repeat inside one (HasPet/NoPet are ONE key, pet = true/false; the
        -- four Rage entries are ONE key, rageType), so a 'fixed' entry whose
        -- VALUE matches beats the first entry with the key (case-blind, as the
        -- engine compares: a hand-written 'magic' is Rage: Magic).
        local function sameVal(a, b)
            if type(a) == 'string' and type(b) == 'string' then return string.lower(a) == string.lower(b); end
            return a == b;
        end
        local cKind, cIdx = nil, nil;
        for k, cs in pairs(CASCADES) do
            for pi, p in ipairs(cs.params) do
                if string.lower(p.key) == key
                   and (cIdx == nil or (p.kind == 'fixed' and sameVal(p.value, c.value))) then
                    cKind, cIdx = k, pi;
                end
            end
        end
        local defIdx, kind = nil, nil;
        if cKind ~= nil then
            for di, d in ipairs(defs) do
                if d.kind == cKind then defIdx = di; break; end
            end
            if defIdx ~= nil then
                trig[CASCADES[cKind].slot] = cIdx;
                kind = CASCADES[cKind].params[cIdx].kind;
            end
        else
            -- A top-level 'fixed' entry stands for ONE value of its key
            -- (Avatar-Ward is abilityType = Blood Pact: Ward): a hand-written
            -- abilityType = Blood Pact: Rage on PetAction is not it, so it
            -- stays an exotic row rather than reloading as Avatar-Ward.
            for di, d in ipairs(defs) do
                if string.lower(d.key) == key and (d.kind ~= 'fixed' or sameVal(d.value, c.value)) then
                    defIdx = di; kind = d.kind; break;
                end
            end
        end
        if defIdx == nil then return; end              -- exotic key: leave the row alone
        trig._addDef = defIdx;
        trig.addValText[1] = ''; trig._addValSel = nil; trig.addValNum[1] = 0;
        if kind == 'number' then trig.addValNum[1] = tonumber(c.value) or 0;
        elseif kind == 'text' then trig.addValText[1] = tostring(c.value);
        elseif kind == 'boolean' then trig._addValSel = tostring(c.value);
        elseif kind == 'list' or kind == 'group' or kind == 'buff' then trig._addValSel = c.value;
        elseif kind == 'mode' then
            -- `mode` is the one LIST-VALUED matcher (a rule may gate on several).
            -- The picker holds one, so editing a multi-mode condition loads the
            -- FIRST and re-adding narrows the rule to it -- visible in the combo
            -- before you commit, and the rest of the leg is untouched until you do.
            -- The free-text box this replaced ran tostring() on that list and put
            -- `table: 0x...` in the box, which then got STORED as the mode name.
            trig._addValSel = (type(c.value) == 'table') and c.value[1] or c.value;
        end
        table.remove(conds, ci);
    end
    local function condRowButtons(conds, ci, idsfx, clearNote)
        if imgui.SmallButton('e##trgce' .. idsfx .. ci) then
            editCond(conds, ci); clearNote();   -- the rows moved: a stale swap no longer applies
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Edit: loads this condition back into the pickers --\nadjust it, then re-add with + & or + |.');
        end
        imgui.SameLine(0, 4);
        if imgui.SmallButton('x##trgcx' .. idsfx .. ci) then
            table.remove(conds, ci); clearNote();
        end
    end

    -- Pending conditions, GROUPED: the & leg first, then the | leg (Henrik:
    -- keep them visibly separate). Prefixes only appear once both legs exist.
    -- Reused verbatim by the body and by every case box (issue #127).
    local function renderCondList(conds, idsfx, clearNote)
        local nOr = 0;
        for _, c in ipairs(conds) do if c.any then nOr = nOr + 1; end end
        for ci, c in ipairs(conds) do
            if not c.any then
                local txt = ((nOr > 0) and '& ' or '')
                    .. trigPrettyKey(string.lower(c.key)) .. ((c.value == true) and '' or (' = ' .. tostring(c.value)));
                imgui.TextColored(COL_USABLE, esc(txt));
                imgui.SameLine(0, 6);
                condRowButtons(conds, ci, idsfx, clearNote);
            end
        end
        for ci, c in ipairs(conds) do
            if c.any then
                local txt = '| ' .. trigPrettyKey(string.lower(c.key)) .. ((c.value == true) and '' or (' = ' .. tostring(c.value)));
                imgui.TextColored({ 0.85, 0.65, 1.00, 1.0 }, esc(txt));
                imgui.SameLine(0, 6);
                condRowButtons(conds, ci, idsfx, clearNote);
            end
        end
    end
    local function clearBodyNote() trig.addNote, trig.addSwap = nil, nil; end

    -- The shared condition picker lives at the TOP, outside every container
    -- (Henrik's field read of the case skeleton, 2026-07-26: sitting between
    -- the body rows and the case boxes it read as owned by case 1 forever).
    -- Pick a type + value here once; each container below -- the body AND
    -- every case box -- owns the + & / + | buttons that pull the selection in.
    if trig._addDef > #defs then trig._addDef = 1; end
    local cur = defs[trig._addDef];
    -- Forward-declared so the CASE boxes below (rendered after the picker block)
    -- can push the shared picker's current selection into their own leg -- the
    -- identical +&/+| flow the body uses (issue #127).
    local addCond = nil;
    -- ONE cascading condition chooser (Henrik: like the floating equipment
    -- window's pin menu, not two boxes): a 200px button opens a popup menu;
    -- the Player row CASCADES into the parameter list -- BeginMenu when the
    -- binding has it (floatgear proved it), the drill-down fallback otherwise.
    -- Picking a Player parameter lands the def AND the parameter in one click,
    -- so the value widget follows the button directly. Menu labels are raw,
    -- never esc'd (they are not format strings -- the floatgear rule).
    local curLabel;
    local curCs = (cur ~= nil) and CASCADES[cur.kind] or nil;
    if curCs ~= nil then
        local pp = curCs.params[trig[curCs.slot]] or curCs.params[1];
        curLabel = pp.label or pp.key;
    else
        curLabel = (cur and (cur.label or trigPrettyKey(string.lower(cur.key)))) or '?';
    end
    imgui.TextColored(COL_DIM, 'condition:'); imgui.SameLine(0, 4);
    if imgui.Button(curLabel .. '###trgcondbtn', { require('dlac\\ui\\uiscale').px(200), 0 }) then
        trig._condDrill = false;
        imgui.OpenPopup('##trgcondmenu');
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Pick the condition type. Player and Pet cascade into their\nparameter lists (HP / MP / TP / buffs / sub job; pet out / status / name /\nthe pet\'s element against the day and weather). On PetAction,\nAvatar-Rage cascades into what a Blood Pact: Rage deals,\nAvatar-Ward matches any Blood Pact: Ward, and Pet-Ready (where the\nserver tells dlac its moves) cascades into what a Ready move does.');
    end
    if imgui.BeginPopup('##trgcondmenu') then
        local function pickDef(di)
            trig._addDef = di; trig.addValText[1] = ''; trig._addValSel = nil; trig.addValNum[1] = 0;
        end
        if trig._condDrill and not hasMenu then
            -- Drill-down fallback: the parameter list in place, with a way
            -- back. _condDrill names the cascade (its CASCADES kind).
            local dk = CASCADES[trig._condDrill] and trig._condDrill or 'player';
            local cs = CASCADES[dk];
            imgui.TextColored(COL_HEADER, cs.title);
            if imgui.Selectable('< back##trgcback') then
                trig._condDrill = false;
            else
                imgui.Separator();
                for pi, p in ipairs(cs.params) do
                    if imgui.Selectable((p.label or p.key) .. '##trgcpp' .. pi) then
                        for di, d in ipairs(defs) do
                            if d.kind == dk then pickDef(di); break; end
                        end
                        trig[cs.slot] = pi;
                        trig._condDrill = false;
                        imgui.CloseCurrentPopup();
                    end
                    if p.hint ~= nil and imgui.IsItemHovered() then imgui.SetTooltip(p.hint); end
                end
            end
        else
            for di, d in ipairs(defs) do
                local cs = CASCADES[d.kind];
                if not cascadeListed(cs or d) then
                    -- The active pack does not provide this condition.
                elseif cs ~= nil then
                    -- Every cascade shares one shape; only the parameter list
                    -- and the picked-index slot differ (v63, v175).
                    if hasMenu then
                        if imgui.BeginMenu(cs.title .. '##trgc' .. d.kind) then
                            for pi, p in ipairs(cs.params) do
                                if imgui.MenuItem((p.label or p.key) .. '##trgc' .. d.kind .. pi) then
                                    pickDef(di);
                                    trig[cs.slot] = pi;
                                    pcall(function() imgui.CloseCurrentPopup(); end);
                                end
                                if p.hint ~= nil and imgui.IsItemHovered() then imgui.SetTooltip(p.hint); end
                            end
                            imgui.EndMenu();
                        end
                    else
                        if imgui.Selectable(cs.title .. '  >##trgc' .. d.kind) then trig._condDrill = d.kind; end
                    end
                else
                    local disp = d.label or trigPrettyKey(string.lower(d.key));
                    if imgui.Selectable(disp .. '##trgct' .. di) then
                        pickDef(di);
                        imgui.CloseCurrentPopup();
                    end
                    if d.hint ~= nil and imgui.IsItemHovered() then imgui.SetTooltip(d.hint); end
                end
            end
        end
        imgui.EndPopup();
    end
    cur = defs[trig._addDef];
    if cur ~= nil then
        imgui.SameLine(0, 6);
        if cur.kind == 'list' or cur.kind == 'boolean' then
            imgui.PushItemWidth(170);
            if imgui.BeginCombo('##trgcondval', trig._addValSel or '(pick)') then
                for vi, it in ipairs(cur.items) do
                    if imgui.Selectable(it .. '##trgcv' .. vi, trig._addValSel == it) then trig._addValSel = it; end
                end
                imgui.EndCombo();
            end
            imgui.PopItemWidth();
            if cur.hint ~= nil and imgui.IsItemHovered() then imgui.SetTooltip(cur.hint); end
        elseif cur.kind == 'group' then
            -- Value = a dropdown of the current job's defined groups (ADR 0009).
            -- Picking one writes  when = { group = '<name>' }. Build groups in the
            -- Groups section; with none defined the combo says so instead of a dead pick.
            local gnames = M.groupNames();
            imgui.PushItemWidth(170);
            if imgui.BeginCombo('##trgcondgrp', trig._addValSel or '(pick group)') then
                if #gnames == 0 then imgui.TextColored(COL_DIM, '(no groups yet -- create one in the Groups section)'); end
                for vi, it in ipairs(gnames) do
                    if imgui.Selectable(tostring(it) .. '##trgcg' .. vi, trig._addValSel == it) then trig._addValSel = it; end
                end
                imgui.EndCombo();
            end
            imgui.PopItemWidth();
            if #gnames == 0 and imgui.IsItemHovered() then
                imgui.SetTooltip('No groups defined for this job yet. Open the Groups section to create one.');
            end
        elseif cur.kind == 'mode' then
            -- Value = a dropdown of this job's mode conditions, read from
            -- M.modeConditions() -- the SAME list the Sets tab's mode gate offers,
            -- so the two tabs can never disagree about what a mode is called.
            -- Built exactly like the group combo above, including the empty state:
            -- with none defined the combo says where to make one instead of
            -- offering a dead pick.
            local mnames = M.modeConditions();
            imgui.PushItemWidth(170);
            if imgui.BeginCombo('##trgcondmode', trig._addValSel or '(pick mode)') then
                if #mnames == 0 then imgui.TextColored(COL_DIM, '(no modes yet -- create one in the Modes section)'); end
                for vi, it in ipairs(mnames) do
                    if imgui.Selectable(tostring(it) .. '##trgcm' .. vi, trig._addValSel == it) then trig._addValSel = it; end
                end
                imgui.EndCombo();
            end
            imgui.PopItemWidth();
            if #mnames == 0 and imgui.IsItemHovered() then
                imgui.SetTooltip('No modes defined for this job yet. Open the Modes section to create one.');
            elseif cur.hint ~= nil and imgui.IsItemHovered() then
                imgui.SetTooltip(cur.hint);
            end
        elseif CASCADES[cur.kind] ~= nil then
            -- Value widget ONLY: the parameter itself was picked in the
            -- cascading condition menu (one box, not two -- Henrik's revision).
            -- 'fixed' parameters (HasPet/NoPet, the four Rage entries) carry
            -- their value -- nothing to type.
            local cs = CASCADES[cur.kind];
            local pp = cs.params[trig[cs.slot]] or cs.params[1];
            if pp.kind == 'buff' then
                local pick = buffPickCombo('##trgcondbuff', trig._addValSel or '(pick effect)');
                if pick ~= nil then trig._addValSel = pick; end
            elseif pp.kind == 'number' then
                imgui.PushItemWidth(90);
                imgui.InputInt('##trgcondnum', trig.addValNum, 0);
                imgui.PopItemWidth();
                if pp.hint ~= nil and imgui.IsItemHovered() then imgui.SetTooltip(pp.hint); end
            elseif pp.kind == 'list' then
                imgui.PushItemWidth(170);
                if imgui.BeginCombo('##trgcondval', trig._addValSel or '(pick)') then
                    for vi, it in ipairs(pp.items) do
                        if imgui.Selectable(it .. '##trgcpv' .. vi, trig._addValSel == it) then trig._addValSel = it; end
                    end
                    imgui.EndCombo();
                end
                imgui.PopItemWidth();
                if pp.hint ~= nil and imgui.IsItemHovered() then imgui.SetTooltip(pp.hint); end
            elseif pp.kind == 'text' then
                imgui.PushItemWidth(170);
                imgui.InputText('##trgcondtext', trig.addValText, 48);
                imgui.PopItemWidth();
                if pp.hint ~= nil and imgui.IsItemHovered() then imgui.SetTooltip(pp.hint); end
            else
                -- 'fixed': true/false reads as a flag; a Rage entry's value is
                -- already on the condition button.
                imgui.TextColored(COL_DIM, (type(pp.value) == 'boolean') and '(flag)' or '(fixed)');
                if pp.hint ~= nil and imgui.IsItemHovered() then imgui.SetTooltip(pp.hint); end
            end
        elseif cur.kind == 'number' then
            imgui.PushItemWidth(90);
            imgui.InputInt('##trgcondnum', trig.addValNum, 0);
            imgui.PopItemWidth();
            if cur.hint ~= nil and imgui.IsItemHovered() then imgui.SetTooltip(cur.hint); end
        elseif cur.kind == 'buff' then
            local pick = buffPickCombo('##trgcondbuff', trig._addValSel or '(pick effect)');
            if pick ~= nil then trig._addValSel = pick; end
            if cur.hint ~= nil and imgui.IsItemHovered() then imgui.SetTooltip(cur.hint); end
        elseif cur.kind == 'text' then
            imgui.PushItemWidth(170);
            imgui.InputText('##trgcondtext', trig.addValText, 48);
            imgui.PopItemWidth();
            if cur.hint ~= nil and imgui.IsItemHovered() then imgui.SetTooltip(cur.hint); end
        else
            -- a flag, or a top-level 'fixed' entry (Avatar-Ward): nothing to type
            imgui.TextColored(COL_DIM, '(flag)');
            if cur.kind == 'fixed' and cur.hint ~= nil and imgui.IsItemHovered() then imgui.SetTooltip(cur.hint); end
        end
        -- Capture the current widget's key + value; a cascade resolves to the
        -- SELECTED parameter's key and widget kind. `conds` is the target
        -- leg (the body's or a case's) and `applyNote(note, swap)` stores the
        -- replace report on that same container -- the picker is shared, the
        -- destination is not (issue #127).
        addCond = function(isOr, conds, applyNote)
            if cur == nil then return; end
            local ckey, ck = cur.key, cur.kind;
            local fixedVal = cur.value;   -- a top-level 'fixed' entry (Avatar-Ward) carries one
            local cs = CASCADES[ck];
            if cs ~= nil then
                local pp = cs.params[trig[cs.slot]] or cs.params[1];
                ckey, ck = pp.key, pp.kind;
                fixedVal = pp.value;   -- only the 'fixed' parameters carry one
            end
            local val;
            if ck == 'fixed' then val = fixedVal;   -- pet = true/false: false is a real value
            elseif ck == 'boolean' then
                if trig._addValSel == 'true' then val = true;
                elseif trig._addValSel == 'false' then val = false; end
            elseif ck == 'list' or ck == 'group' or ck == 'buff' or ck == 'mode' then val = trig._addValSel;
            elseif ck == 'text' then val = (trig.addValText[1] ~= '') and trig.addValText[1] or nil;
            elseif ck == 'number' then
                val = ((tonumber(trig.addValNum[1]) or 0) > 0) and trig.addValNum[1] or nil;
            else val = true; end
            if val == nil then return; end
            -- The & leg is a map (one value per type, so a repeat replaces) and the
            -- | leg stacks -- pushCond owns that rule and hands back what to say.
            applyNote(pushCond(conds, ckey, val, isOr));
            trig.addValText[1] = ''; trig._addValSel = nil;
        end
    end
    imgui.Separator();

    -- Cases (issue #127, field-iterated 2026-07-26): the rule's second tier.
    -- The shared picker above is the only selection surface; every container
    -- below owns the + & / + | buttons that pull the selection in. With NO
    -- added cases the body renders flat -- the 99% see nothing new. Once a
    -- case exists, the body renders as CASE 1: a box like every other, with
    -- the same top-right AND/OR selection (Henrik's field read -- case 1 used
    -- to be the one case whose type only the system could set). Together-block
    -- (AND) boxes first, an "-- or --" divider, then standalone (OR) boxes.
    local delCase, delBody = nil, false;
    local copyReq = nil;   -- a deferred copy-case request (applied after the render loop)
    local caseLh = lineH();
    local bop = (trig.addBodyOp == '|') and '|' or '&';
    -- ONE renderer for every box -- case 1 and added cases alike; only where
    -- the values live differs, so callers hand in the accessors.
    local function renderBox(cs, sfx, setOp, delSelf, clearNote, applyNote)
        -- content-fit height: header + one line per condition + the button row +
        -- an optional note (and its escape row) -- nothing clips (lineH lesson).
        local nLines = 2 + #(cs.conds or {});
        if cs.note ~= nil then nLines = nLines + ((cs.swap ~= nil) and 2 or 1); end
        imgui.BeginChild('##trg' .. sfx, { -1, nLines * caseLh + 20 }, true, BOX_FLAGS);
        local availW = imgui.GetContentRegionAvail();
        -- Header (issue #128): an underlined help-label carrying the one-sentence
        -- semantics in its hover (panel-text standard), then a copy affordance on
        -- the LEFT -- the short header leaves room, so the fixed-width right
        -- cluster (AND/OR selection + delete) never grows and clips under a wide
        -- themed font.
        local hdr = (cs.op == '&') and '& case' or '| case';
        local hdrTip = (cs.op == '&')
            and 'Together-block case: it binds with the other AND cases -- all of them must hold together for the rule to fire.'
            or  'Standalone alternative: the rule fires if this case holds on its own, regardless of the together-block.';
        if hasHelp then ust.helpLabel(imgui, hdr, hdrTip, COL_HEADER);
        else
            imgui.TextColored(COL_HEADER, hdr);
            if imgui.IsItemHovered() then imgui.SetTooltip(hdrTip); end
        end
        imgui.SameLine(0, 8);
        if imgui.SmallButton('copy##trgcopy' .. sfx) then
            copyReq = { op = cs.op, conds = copyConds(cs.conds) };
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Copy this case into a new one -- the starting point for a near-identical alternative.\nThe copy is fully editable and never touches this case.');
        end
        -- The AND/OR selection, top right on EVERY box -- flip a case's type on
        -- the fly; the box moves across the "-- or --" divider as it changes.
        imgui.SameLine(availW - 96);
        imgui.PushItemWidth(64);
        if imgui.BeginCombo('##trgcaseop' .. sfx, (cs.op == '&') and 'AND' or 'OR') then
            if imgui.Selectable('AND##trgcopa' .. sfx, cs.op == '&') then setOp('&'); end
            if imgui.Selectable('OR##trgcopo' .. sfx, cs.op == '|') then setOp('|'); end
            imgui.EndCombo();
        end
        imgui.PopItemWidth();
        if imgui.IsItemHovered() then
            imgui.SetTooltip('AND: binds into the together-block -- every AND case must hold together.\n'
                .. 'OR: stands alone -- the rule fires if this case holds by itself.');
        end
        imgui.SameLine(0, 4);
        if imgui.SmallButton('x##trgdel' .. sfx) then delSelf(); end
        if imgui.IsItemHovered() then imgui.SetTooltip('Delete this case.'); end
        renderCondList(cs.conds, sfx, clearNote);
        if imgui.Button('+ & condition##trgac' .. sfx, { 0, 0 }) then
            if addCond then addCond(false, cs.conds, applyNote); end
        end
        if imgui.IsItemHovered() then imgui.SetTooltip('AND condition inside this case (all bind together).'); end
        imgui.SameLine(0, 4);
        if imgui.Button('+ | condition##trgoc' .. sfx, { 0, 0 }) then
            if addCond then addCond(true, cs.conds, applyNote); end
        end
        if imgui.IsItemHovered() then imgui.SetTooltip('OR condition inside this case (any one stands alone).'); end
        -- The replace report, per case (Henrik's "never silent" rule, both tiers).
        if cs.note ~= nil then
            imgui.TextColored(COL_SCORE, esc(tostring(cs.note)));
            if cs.swap ~= nil then
                if imgui.SmallButton('Match either instead##trgorboth' .. sfx) then
                    orBothToAny(cs.conds, cs.swap); clearNote();
                end
                imgui.SameLine(0, 6);
                if imgui.SmallButton('dismiss##trgordismiss' .. sfx) then clearNote(); end
            end
        end
        imgui.EndChild();
    end
    local function renderBodyBox()
        -- Case 1's rows live in trig.addConds (same table, shared reference) --
        -- the proxy only carries the accessors renderBox needs.
        renderBox({ op = bop, conds = trig.addConds, note = trig.addNote, swap = trig.addSwap },
            'body',
            function(o) trig.addBodyOp = o; end,
            function() delBody = true; end,
            clearBodyNote,
            function(n, s) trig.addNote, trig.addSwap = n, s; end);
    end
    local function renderCaseBox(idx)
        local cs = trig.addCases[idx];
        if type(cs) ~= 'table' then return; end
        renderBox(cs, 'case' .. idx,
            function(o) cs.op = o; end,
            function() delCase = idx; end,
            function() cs.note, cs.swap = nil, nil; end,
            function(n, s) cs.note, cs.swap = n, s; end);
    end
    if #trig.addCases == 0 then
        -- Flat body, exactly as before cases existed -- rows, then ITS buttons.
        renderCondList(trig.addConds, '', clearBodyNote);
        if imgui.Button('+ & condition##trgac', { 0, 0 }) then
            if addCond then addCond(false, trig.addConds, function(n, s) trig.addNote, trig.addSwap = n, s; end); end
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('AND condition, all AND conditions must be true to be a match.\n'
                .. 'ONE value per condition type: adding the same type again replaces it\n'
                .. '(two names can never both be true) -- use [+ |] to match either.');
        end
        imgui.SameLine(0, 4);
        if imgui.Button('+ | condition##trgoc', { 0, 0 }) then
            if addCond then addCond(true, trig.addConds, function(n, s) trig.addNote, trig.addSwap = n, s; end); end
        end
        if imgui.IsItemHovered() then imgui.SetTooltip('OR condition, if ANY OR condition is true, it will be a match.'); end
        -- A replaced & condition is never silent (Henrik's field case: name = test
        -- then name = testar overwrote with no word said). Say what was swapped, and
        -- offer the one-click "I meant either" -- both values move to the | leg.
        if trig.addNote ~= nil then
            imgui.TextColored(COL_SCORE, esc(tostring(trig.addNote)));
            if trig.addSwap ~= nil then
                if imgui.SmallButton('Match either instead##trgorboth') then
                    orBothToAny(trig.addConds, trig.addSwap);
                    trig.addNote, trig.addSwap = nil, nil;
                end
                if imgui.IsItemHovered() then
                    imgui.SetTooltip('Moves BOTH values into the | leg, so the rule fires on either one.\n'
                        .. 'To keep the replacement instead, just carry on.');
                end
                imgui.SameLine(0, 6);
                if imgui.SmallButton('dismiss##trgordismiss') then trig.addNote, trig.addSwap = nil, nil; end
            end
        end
    else
        local hasAnd, hasOr = (bop == '&'), (bop == '|');
        for _, cs in ipairs(trig.addCases) do
            if cs.op == '&' then hasAnd = true; else hasOr = true; end
        end
        if bop == '&' then renderBodyBox(); end
        for idx, cs in ipairs(trig.addCases) do
            if cs.op == '&' then renderCaseBox(idx); end
        end
        if hasAnd and hasOr then imgui.TextColored(COL_DIM, '-- or --'); end
        if bop == '|' then renderBodyBox(); end
        for idx, cs in ipairs(trig.addCases) do
            if cs.op == '|' then renderCaseBox(idx); end
        end
    end
    if delBody then
        -- Deleting case 1 promotes the next case into its place -- the boxes
        -- stay symmetric; there is no un-deletable one.
        local nb = table.remove(trig.addCases, 1);
        if nb ~= nil then
            trig.addConds, trig.addBodyOp = nb.conds, nb.op;
            trig.addNote, trig.addSwap = nb.note, nb.swap;
        end
    elseif delCase ~= nil then
        table.remove(trig.addCases, delCase);
    end
    if copyReq ~= nil then
        -- Copy case (issue #128): append the duplicate. Deferred out of the
        -- render loop -- appending mid-ipairs over trig.addCases is the mutate-
        -- while-iterating trap. Copying case 1 (the body box) drops a duplicate
        -- of the rule body in as a new case -- "copy the rule body into a new
        -- case" falls straight out of case 1 being a real box.
        trig.addCases[#trig.addCases + 1] = copyReq;
    end
    -- The two new buttons -- the ONLY new chrome a case-less rule shows.
    if imgui.Button('+ & case##trgaddandcase', { 0, 0 }) then
        trig.addCases[#trig.addCases + 1] = { op = '&', conds = {} };
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Add an & case -- a together-block that must ALSO hold.\n'
            .. 'The rule fires when the body holds AND this case holds. Build it with\n'
            .. 'the same picker: its & conditions all bind, its | conditions stand alone.');
    end
    imgui.SameLine(0, 6);
    if imgui.Button('+ | case##trgaddorcase', { 0, 0 }) then
        trig.addCases[#trig.addCases + 1] = { op = '|', conds = {} };
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Add a | case -- a standalone alternative.\n'
            .. 'The rule fires when the body holds, OR this case holds on its own.');
    end

    imgui.Separator();
    imgui.TextColored(COL_DIM, 'equip set:'); imgui.SameLine(0, 4);
    imgui.PushItemWidth(150);
    local addSetPick = setPickCombo('##trgaddset', trig.addSet or '(pick set)');
    if addSetPick ~= nil then trig.addSet = addSetPick; end
    imgui.PopItemWidth();
    if editing and trig.addSet == nil and trig._editEquip ~= nil then
        imgui.SameLine(0, 6);
        imgui.TextColored(COL_DIM, '(keeps its inline equip)');
    end
    imgui.TextColored(COL_DIM, 'Key (optional)');
    imgui.SameLine(0, 4);
    imgui.PushItemWidth(130); imgui.InputText('##trgkey', trig.addKey, 48); imgui.PopItemWidth();
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Use this rule in a macro: /dl pin ' .. h .. ':mykey Head "Optical Hat"');
    end
    local key = trig.addKey[1];
    local keyError;
    if key ~= '' then
        if not key:match('^[%a_][%w_%-]*$') then
            keyError = 'Start the key with a letter or underscore. Use letters, numbers, underscores or hyphens.';
        elseif not bpEditing then
            for i, other in ipairs(trig.data[h] or {}) do
                if i ~= trig.editIdx and other.key and other.key:lower() == key:lower() then
                    keyError = 'That key is already in use in ' .. h .. '.';
                end
            end
        end
    end
    imgui.SameLine(0, 8); imgui.TextColored(COL_DIM, 'prio (0 = auto)'); imgui.SameLine(0, 3);
    imgui.PushItemWidth(52); imgui.InputInt('##trgaddprio', trig.addPrio, 0); imgui.PopItemWidth();
    imgui.SameLine(0, 8);
    -- An empty case is never saved silently (acceptance criterion): the Save is
    -- refused while one exists, and the notice below says which blocker it is.
    -- Case 1 counts: in box mode an empty body box is an empty case like any other.
    local emptyCase = hasEmptyCase(trig.addCases)
        or (#trig.addCases > 0 and #trig.addConds == 0);
    local can = (#trig.addConds > 0) and (trig.addSet ~= nil or trig._editEquip ~= nil) and not emptyCase and not keyError;
    if imgui.Button((editing and 'Save rule' or 'Add rule') .. '###trgaddgo', { 0, 0 }) and can then
        local when, whenAny, cases = buildRuleShape(trig.addConds, trig.addBodyOp, trig.addCases);
        local rule = { when = when };                   -- serializer canonicalizes (oldest-form-first + guard)
        if whenAny ~= nil then rule.whenAny = whenAny; end
        if cases ~= nil then rule.cases = cases; end
        if key ~= '' then rule.key = key; end
        if trig.addSet ~= nil then
            local prior = bpEditing and bpUI.lib[trig._bpEdit].rule or (trig.data[h] or {})[trig.editIdx];
            if prior and type(prior.set) == 'table' then
                rule.set = {};
                for i, name in ipairs(prior.set) do rule.set[i] = name; end
                rule.set[1] = trig.addSet;
            else
                rule.set = trig.addSet;
            end
        else rule.equip = trig._editEquip; end         -- editing an inline-equip rule: keep its payload
        if (tonumber(trig.addPrio[1]) or 0) > 0 then rule.priority = trig.addPrio[1]; end
        if bpEditing then
            -- Editing a Blueprint: the SAME rule editor, bound to the library entry.
            -- Writes back to the library file (never retro-edits already-stamped Triggers).
            local e = bpUI.lib and bpUI.lib[trig._bpEdit] or nil;
            if e ~= nil then
                e.rule = rule;                         -- handler + name unchanged; the rule is replaced
                if bpSave() then bpSetStatus(string.format('Blueprint "%s" updated.', e.name), false); end
            end
        else
            trig.data[h] = trig.data[h] or {};
            if trig.editIdx ~= nil and trig.data[h][trig.editIdx] ~= nil then
                trig.data[h][trig.editIdx] = rule;     -- replace in place (keeps file order / tie-breaks)
            else
                table.insert(trig.data[h], rule);
            end
            trig.dirty = true;
        end
        trig.addConds = {}; trig.addCases = {}; trig.addBodyOp = '&'; trig.addSet = nil; trig.addPrio[1] = 0;
        trig.addNote, trig.addSwap = nil, nil;
        trig.editIdx, trig._editEquip, trig._bpEdit = nil, nil, nil;
        trig._prioBuf = {};                            -- rule objects changed; rebuild priority buffers
        imgui.CloseCurrentPopup();
    end
    if not can then
        if keyError then imgui.TextColored(COL_DIM, keyError);
        elseif emptyCase then
            imgui.TextColored(COL_DIM, 'A case has no conditions yet -- add one, or delete the case.');
        else
            imgui.TextColored(COL_DIM, 'Add at least one condition and pick a set.');
        end
    end
    imgui.EndPopup();
end

-- ---------------------------------------------------------------------------
-- Groups section (issue #25, ADR 0009). A section inside the Triggers tab, under
-- Modes, that edits the shared trigger model's Groups section: create / rename /
-- delete groups and add / remove typed members. Member entry is free-name typing
-- (the searchable browse-list picker is a later slice -- issue #12); a group NAME
-- is then referenced by a `group` trigger condition (Triggers tab). Commit writes
-- the SAME file as the Triggers tab (dispatch.serializeTriggers carries Groups),
-- so the two tabs share trig.data / trig.dirty and never stomp each other.
-- ---------------------------------------------------------------------------
local function groupSetStatus(msg, isErr) groupUI.status = msg or ''; groupUI.statusErr = (isErr == true); end

local function renderGroupAddPopup()
    if not imgui.BeginPopup('##dlac_groupadd') then return; end
    imgui.TextColored(COL_HEADER, 'New group');
    imgui.Separator();
    imgui.TextColored(COL_DIM, 'Name'); imgui.SameLine(0, 8);
    imgui.PushItemWidth(200); imgui.InputText('##grpnm', groupUI.newName, 48); imgui.PopItemWidth();
    if imgui.IsItemHovered() then imgui.SetTooltip('e.g. "STR Spells", "Cures", "Enfeebles"'); end
    imgui.Separator();
    if imgui.Button('Create group###grpaddgo', { 0, 0 }) then
        trig.data.Groups = trig.data.Groups or {};
        local ok, err = gm.add(trig.data.Groups, groupUI.newName[1]);
        if ok then
            trig.dirty = true;
            groupSetStatus('Group created -- add members by typing, then Commit.', false);
            groupUI.newName[1] = '';
            imgui.CloseCurrentPopup();
        else
            groupSetStatus(err or 'Invalid name.', true);
        end
    end
    imgui.EndPopup();
end

local function renderGroupRenamePopup()
    if not imgui.BeginPopup('##dlac_grouprename') then return; end
    imgui.TextColored(COL_HEADER, 'Rename group: ' .. esc(tostring(groupUI.renaming)));
    imgui.Separator();
    imgui.PushItemWidth(200); imgui.InputText('##grprn', groupUI.renameBuf, 48); imgui.PopItemWidth();
    imgui.Separator();
    if imgui.Button('Rename###grprngo', { 0, 0 }) then
        local ok, err = gm.rename(trig.data.Groups or {}, groupUI.renaming, groupUI.renameBuf[1]);
        if ok then
            trig.dirty = true;
            groupSetStatus('Renamed -- Commit to save. A rule still on the OLD name now shows [missing group] (Triggers tab); repoint it.', false);
            groupUI.renaming = nil;
            imgui.CloseCurrentPopup();
        else
            groupSetStatus(err or 'Invalid name.', true);
        end
    end
    imgui.SameLine(0, 8);
    if imgui.Button('Cancel###grprncancel', { 0, 0 }) then groupUI.renaming = nil; imgui.CloseCurrentPopup(); end
    imgui.EndPopup();
end

-- One group box (rule-box language): name + members on the left; typed-member
-- input + rename / delete on the right.
local function renderGroupBox(nm, groups, colX)
    local members = groups[nm];
    local lh = lineH();
    local leftH  = (1 + math.max(#members, 1)) * lh;   -- name line + one per member (>=1 for the empty note)
    local rightH = hasBrowse and (26 + 24 + 24) or (26 + 24);   -- +1 row for the Browse... button
    local boxH = math.max(leftH, rightH, 56) + 18;
    imgui.BeginChild('##grpbox_' .. nm, { -1, boxH }, true, BOX_FLAGS);

    imgui.BeginGroup();                                -- left: identity + members
    imgui.TextColored(COND_COLORS.group, esc(nm));
    imgui.SameLine(0, 10);
    imgui.TextColored(COL_DIM, string.format('%d member%s', #members, (#members == 1) and '' or 's'));
    local removeAt = nil;
    for i, mbr in ipairs(members) do
        imgui.TextColored(COL_USABLE, '   ' .. esc(mbr));
        imgui.SameLine(0, 8);
        if imgui.SmallButton('x##grpmx_' .. nm .. '_' .. i) then removeAt = i; end
    end
    imgui.EndGroup();

    imgui.SameLine(colX);
    imgui.BeginGroup();                                -- right: add member + rename/delete
    local buf = groupUI.memberInput[nm];
    if buf == nil then buf = { '' }; groupUI.memberInput[nm] = buf; end
    imgui.PushItemWidth(160);
    imgui.InputText('##grpmin_' .. nm, buf, 48);
    imgui.PopItemWidth();
    if imgui.IsItemHovered() then imgui.SetTooltip('Type an action name (spell / ability / weaponskill / item), then + member.'); end
    imgui.SameLine(0, 4);
    if imgui.Button('+ member##grpmadd_' .. nm, { 0, 0 }) then
        local ok, err = gm.addMember(groups, nm, buf[1]);
        if ok then buf[1] = ''; trig.dirty = true; groupSetStatus('', false);
        else groupSetStatus(err or 'Could not add member.', true); end
    end
    -- Searchable browse-list picker (G3, issue #26): opens the shared popup targeting
    -- THIS group. Free typing above stays -- the picker only adds a faster path for the
    -- job's known spells/abilities. Hidden when the browse core / data is unavailable.
    if hasBrowse then
        if imgui.Button('Browse...##grpbrowseopen_' .. nm, { 0, 0 }) then
            groupUI.browseFor = nm;
            groupUI.browseSearch[1] = '';
            groupUI.browseMarks = {};
            groupUI._openBrowse = true;
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip("Search this job's spells & abilities and mark several to add at once.\n(The list is not level-gated -- build ahead. Free typing above still works\nfor anything the data is missing.)");
        end
    end
    if imgui.SmallButton('rename##grprn_' .. nm) then
        groupUI.renaming = nm; groupUI.renameBuf[1] = nm; groupUI._openRename = true;
    end
    if imgui.IsItemHovered() then imgui.SetTooltip('Rename this group (members are kept).'); end
    imgui.SameLine(0, 6);
    if imgui.SmallButton('delete##grpdel_' .. nm) then
        gm.remove(groups, nm);
        groupUI.memberInput[nm] = nil;
        trig.dirty = true;
        groupSetStatus(string.format('Deleted group "%s" -- Commit to save. Rules on it now show [missing group] (Triggers tab).', nm), false);
    end
    if imgui.IsItemHovered() then imgui.SetTooltip('Delete this group. Any rule still referencing it is surfaced on the\nTriggers tab as [missing group] -- never a silent no-op.'); end
    imgui.EndGroup();

    if removeAt ~= nil then table.remove(members, removeAt); trig.dirty = true; end
    imgui.EndChild();
end

-- Write a parsed import plan into the live Groups map and report a summary. Marks the model dirty
-- (Commit still writes the file); leaves the plan on screen as the "Imported" receipt.
local function applyImportPlan(plan, groups)
    local sum = gimp.apply(groups, plan.groups);
    trig.dirty = true;
    plan.pending = false;
    local parts = {};
    if sum.created > 0 then parts[#parts + 1] = sum.created .. ' created'; end
    if sum.updated > 0 then parts[#parts + 1] = sum.updated .. ' overwritten'; end
    parts[#parts + 1] = sum.members .. ' member' .. ((sum.members == 1) and '' or 's');
    if #plan.errors > 0 then parts[#parts + 1] = #plan.errors .. ' skipped'; end
    groupSetStatus('Imported: ' .. table.concat(parts, ', ') .. ' -- Commit to save.', false);
end

-- The Import window (G4, issue #30; 07-20: opened from the top-row Import button instead of a
-- collapsible bottom section): a paste box that bulk-creates one group per top-level key of a
-- pasted `Name = T{...}` table. Parsing is the sandboxed pure transform (groupimport.parse);
-- collisions with an existing group require an explicit confirm before overwriting (parity with
-- "Copy from static"); a pre-import summary shows created / overwritten / skipped. `groups` is
-- the live trig.data.Groups map.
local function renderGroupImportPopup(groups)
    if not hasGroupImport then return; end
    imgui.SetNextWindowSizeConstraints({ 500, 0 }, { 660, 520 });
    if not imgui.BeginPopup('##dlac_grpimport') then return; end
    imgui.TextColored(COL_HEADER, 'Import Lua Table(s)');
    imgui.TextColored(COL_DIM, 'Already keep your spells grouped in a Lua table? Paste it -- one group per name.');
    imgui.TextColored(COL_DIM, "e.g.   STR_DEX = T{'Foot Kick', 'Wild Oats'},   VIT = {'Cannonball', 'Tail Slap'},");
    imgui.TextColored(COL_DIM, 'The  T  is optional; plain  {...}  works too. A nested / non-list value skips just that name.');

    if hasMultiline then
        imgui.InputTextMultiline('##grpimptext', groupUI.importText, 8192, { 490, 120 });
    else
        imgui.TextColored(COL_SCORE, '(this build has no multiline box -- keep it on ONE line; names are comma-separated)');
        imgui.PushItemWidth(490);
        imgui.InputText('##grpimptext', groupUI.importText, 8192);
        imgui.PopItemWidth();
    end

    if imgui.Button('Import##grpimpgo', { 0, require('dlac\\ui\\uiscale').px(24) }) then
        local parsed, errs = gimp.parse(groupUI.importText[1]);
        if parsed == nil then
            groupUI.plan = nil;
            groupSetStatus((errs and errs[1]) or 'Could not parse the pasted text.', true);
        else
            local created, overwritten = gimp.classify(parsed, groups);
            groupUI.plan = { groups = parsed, errors = errs or {},
                             created = created, overwritten = overwritten, pending = true };
            -- No collisions -> import immediately (confirmation is only for overwrites).
            if #overwritten == 0 then applyImportPlan(groupUI.plan, groups); end
        end
    end
    if imgui.IsItemHovered() then imgui.SetTooltip('Parse the pasted table and preview what would be created / overwritten.'); end
    imgui.SameLine(0, 6);
    if imgui.Button('Clear##grpimpclr', { 0, require('dlac\\ui\\uiscale').px(24) }) then
        groupUI.importText[1] = ''; groupUI.plan = nil; groupSetStatus('', false);
    end

    local plan = groupUI.plan;
    if plan ~= nil then
        imgui.Spacing();
        imgui.TextColored(COL_HEADER, plan.pending and 'Preview' or 'Imported');
        if #plan.created > 0 then
            imgui.TextColored(COL_SCORE, string.format('  create %d: %s', #plan.created, esc(table.concat(plan.created, ', '))));
        end
        if #plan.overwritten > 0 then
            imgui.TextColored(COL_ERR, string.format('  overwrite %d existing: %s', #plan.overwritten, esc(table.concat(plan.overwritten, ', '))));
        end
        if #plan.errors > 0 then
            imgui.TextColored(COL_DIM, string.format('  skip %d:', #plan.errors));
            for _, e in ipairs(plan.errors) do imgui.TextColored(COL_DIM, '     ' .. esc(e)); end
        end
        if #plan.created == 0 and #plan.overwritten == 0 then
            imgui.TextColored(COL_DIM, '  (nothing to import)');
        end
        if plan.pending then
            if ImGuiCol_Button ~= nil then imgui.PushStyleColor(ImGuiCol_Button, { 0.72, 0.18, 0.18, 1.0 }); end
            if imgui.Button(string.format('Overwrite %d & import###grpimpconfirm', #plan.overwritten), { 0, require('dlac\\ui\\uiscale').px(24) }) then
                applyImportPlan(plan, groups);
            end
            if ImGuiCol_Button ~= nil then imgui.PopStyleColor(1); end
            if imgui.IsItemHovered() then imgui.SetTooltip('Replaces the named existing group(s) with the pasted members. Commit still saves to disk.'); end
            imgui.SameLine(0, 6);
            if imgui.Button('Cancel##grpimpcancel', { 0, require('dlac\\ui\\uiscale').px(24) }) then
                groupUI.plan = nil; groupSetStatus('Import cancelled -- nothing changed.', false);
            end
        end
    end
    imgui.EndPopup();
end

-- Names that read like config/variant tables rather than spell groups -- pre-UNticked so the
-- scan's false positives (IdleVariantTable, Settings) don't import unless the player opts in.
local function looksLikeConfig(name)
    local n = tostring(name);
    return n:find('[Vv]ariant') ~= nil or n:find('[Ss]etting') ~= nil
        or n:find('[Cc]onfig') ~= nil or n:find('[Oo]ption') ~= nil or n:find('Table$') ~= nil;
end

-- The Auto-Import scan (Item 1; 07-20: fired straight from the top-row Auto-Import button, and
-- from the picker window's Rescan): read the character's live LuaAshitacast <JOB>.lua (and its
-- pre-profiles backup, since migration shims the live file) and list every group-shaped table as
-- a tick-able candidate -- pre-ticked except obvious config tables.
local function groupAutoScan()
    local text, srcs, abbr = '', 0, nil;
    if deps and deps.jobFile then
        local live; live, abbr = deps.jobFile();
        local t1 = live and readFileText(live) or nil;
        if t1 ~= nil then text = text .. '\n' .. t1; srcs = srcs + 1; end
    end
    if abbr ~= nil and deps and deps.charBase then
        local croot = (type(deps.charRoot) == 'function') and deps.charRoot() or deps.charBase();
        local t2 = readFileText(croot .. 'backups\\pre-profiles\\' .. abbr .. '.lua');
        if t2 ~= nil then text = text .. '\n' .. t2; srcs = srcs + 1; end
    end
    if srcs == 0 then
        groupUI.autoCands, groupUI.autoNotes, groupUI.autoPlan = nil, nil, nil;
        groupUI.autoScanned = true;
        groupSetStatus('No Lua file found to scan (looked for your job file + its pre-profiles backup).', true);
    else
        local cands, notes = gscan.scan(text);
        groupUI.autoCands, groupUI.autoNotes, groupUI.autoPlan = cands, notes, nil;
        groupUI.autoMarks, groupUI.autoScanned = {}, true;
        for _, c in ipairs(cands) do groupUI.autoMarks[c.name] = not looksLikeConfig(c.name); end
    end
end

-- The Auto-Import picker window (Item 1; 07-20: a popup, no longer a collapsible section with
-- its own Scan button -- the top-row button already scanned). The scan is the pure
-- groupscan.scan; import reuses the same classify / overwrite-confirm / apply as the paste flow.
-- `groups` is the live trig.data.Groups map.
local function renderGroupAutoImportPopup(groups)
    if not hasGroupScan then return; end
    imgui.SetNextWindowSizeConstraints({ 460, 0 }, { 640, 560 });
    if not imgui.BeginPopup('##dlac_grpautoimp') then return; end
    imgui.TextColored(COL_HEADER, 'Auto-Import from my Lua file');
    imgui.SameLine(0, 10);
    if imgui.SmallButton('Rescan##grpautoscan') then groupAutoScan(); end
    if imgui.IsItemHovered() then imgui.SetTooltip('Read your live <JOB>.lua (and its pre-profiles backup) again.'); end

    local cands = groupUI.autoCands;
    if cands == nil then
        imgui.TextColored(COL_DIM, 'No Lua file found to scan (looked for your job file + its pre-profiles backup).');
    end
    if cands ~= nil and #cands > 0 then
        imgui.Spacing();
        imgui.TextColored(COL_HEADER, string.format('Found %d table%s -- tick the ones to import:', #cands, (#cands == 1) and '' or 's'));
        local nMarked = 0;
        for i, c in ipairs(cands) do
            local ref = { groupUI.autoMarks[c.name] == true };
            if imgui.Checkbox('##grpauto_' .. i, ref) then groupUI.autoMarks[c.name] = ref[1]; end
            local marked = groupUI.autoMarks[c.name] == true;
            if marked then nMarked = nMarked + 1; end
            imgui.SameLine(0, 6);
            imgui.TextColored(marked and COL_USABLE or COL_DIM,
                string.format('%s  (%d member%s)', esc(c.name), #c.members, (#c.members == 1) and '' or 's'));
        end
        if groupUI.autoNotes ~= nil and #groupUI.autoNotes > 0 then
            imgui.Spacing();
            imgui.TextColored(COL_DIM, string.format('skipped %d:', #groupUI.autoNotes));
            for _, nt in ipairs(groupUI.autoNotes) do imgui.TextColored(COL_DIM, '   ' .. esc(nt)); end
        end
        imgui.Spacing();
        if imgui.Button(string.format('Import %d selected##grpautogo', nMarked), { 0, require('dlac\\ui\\uiscale').px(24) }) then
            local picked = {};
            for _, c in ipairs(cands) do
                if groupUI.autoMarks[c.name] == true then picked[c.name] = c.members; end
            end
            if next(picked) == nil then
                groupSetStatus('Nothing ticked -- select at least one table to import.', true);
            else
                local created, overwritten = gimp.classify(picked, groups);
                groupUI.autoPlan = { groups = picked, errors = {}, created = created, overwritten = overwritten, pending = true };
                if #overwritten == 0 then applyImportPlan(groupUI.autoPlan, groups); end
            end
        end
    elseif groupUI.autoScanned and cands ~= nil then
        imgui.TextColored(COL_DIM, '  (no group-shaped tables found in your Lua file)');
    end

    -- The overwrite-confirm preview, mirroring renderGroupImportPopup.
    local plan = groupUI.autoPlan;
    if plan ~= nil then
        imgui.Spacing();
        imgui.TextColored(COL_HEADER, plan.pending and 'Preview' or 'Imported');
        if #plan.created > 0 then
            imgui.TextColored(COL_SCORE, string.format('  create %d: %s', #plan.created, esc(table.concat(plan.created, ', '))));
        end
        if #plan.overwritten > 0 then
            imgui.TextColored(COL_ERR, string.format('  overwrite %d existing: %s', #plan.overwritten, esc(table.concat(plan.overwritten, ', '))));
        end
        if plan.pending then
            if ImGuiCol_Button ~= nil then imgui.PushStyleColor(ImGuiCol_Button, { 0.72, 0.18, 0.18, 1.0 }); end
            if imgui.Button(string.format('Overwrite %d & import###grpautoconfirm', #plan.overwritten), { 0, require('dlac\\ui\\uiscale').px(24) }) then
                applyImportPlan(plan, groups);
            end
            if ImGuiCol_Button ~= nil then imgui.PopStyleColor(1); end
            imgui.SameLine(0, 6);
            if imgui.Button('Cancel##grpautocancel', { 0, require('dlac\\ui\\uiscale').px(24) }) then
                groupUI.autoPlan = nil; groupSetStatus('Auto-import cancelled -- nothing changed.', false);
            end
        end
    end
    imgui.EndPopup();
end

-- The shared spell/ability browse-list popup (G3, issue #26). ONE popup for the whole
-- Groups section, retargeted per group via groupUI.browseFor. Search narrows a combined,
-- job-filtered, UNGATED list; each row is a checkbox mark + a spell/ability marker + name.
-- A CHECKBOX (not a Selectable) keeps the popup open across marks -- the field-proven
-- multi-pick idiom (gearui's weapon-type filter), so this never depends on a
-- DontClosePopups flag. "Add N marked" commits every mark through gm.addMember (which
-- dedups case-insensitively), then closes so the section status + member list show the
-- result. Free typing in the box above stays the fallback for anything the data misses.
local function renderGroupBrowsePopup(job)
    if not imgui.BeginPopup('##dlac_groupbrowse') then return; end
    local nm = groupUI.browseFor;
    local groups = trig.data and trig.data.Groups;
    if nm == nil or type(groups) ~= 'table' or groups[nm] == nil then
        imgui.TextColored(COL_DIM, 'This group no longer exists.');
        imgui.EndPopup();
        return;
    end
    imgui.TextColored(COL_HEADER, 'Add spells / abilities to:');
    imgui.SameLine(0, 6);
    imgui.TextColored(COND_COLORS.group, esc(nm));
    imgui.SameLine(0, 12);
    imgui.TextColored(COL_DIM, string.format('(%s -- not level-gated)', tostring(job or '?')));
    imgui.Separator();

    imgui.PushItemWidth(260);
    imgui.InputText('##grpbrowsesearch', groupUI.browseSearch, 64);
    imgui.PopItemWidth();
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Filter by name. Commas = AND: "stone, ii" shows names carrying both.');
    end

    local list  = groupUI._list or {};
    local terms = ap.parseQuery(groupUI.browseSearch[1]);
    local inGroup = {};
    for _, m in ipairs(groups[nm]) do inGroup[string.lower(tostring(m))] = true; end

    imgui.BeginChild('##grpbrowselist', { require('dlac\\ui\\uiscale').px(380), require('dlac\\ui\\uiscale').px(300) }, true);
    local shown = 0;
    for _, e in ipairs(list) do
        if ap.matches(e, terms) then
            shown = shown + 1;
            local key   = string.lower(e.name);
            local label = string.format('[%s] %s', (e.kind == 'ability') and 'A' or 'S', e.name);
            if e.level and e.level > 0 then label = label .. '   Lv' .. tostring(e.level); end
            if inGroup[key] then
                imgui.TextColored(COL_DIM, '  ' .. esc(label) .. '   (in group)');
            else
                -- Mark keyed by NAME (an untyped group stores the bare name once, so the
                -- rare spell+ability twin is one mark); widget ID by ROW so the twin's two
                -- checkboxes never collide on the ImGui id stack.
                local ref = { groupUI.browseMarks[key] ~= nil };
                if imgui.Checkbox('##grpbmk_' .. shown, ref) then
                    groupUI.browseMarks[key] = ref[1] and e.name or nil;
                end
                imgui.SameLine(0, 6);
                imgui.TextColored((e.kind == 'ability') and COL_SCORE or COL_USABLE, esc(label));
            end
        end
    end
    if shown == 0 then
        imgui.TextColored(COL_DIM, (#list == 0)
            and 'No learnable spells or abilities for this job in the picker data.'
            or 'Nothing matches the search.');
    end
    imgui.EndChild();

    local n = 0; for _ in pairs(groupUI.browseMarks) do n = n + 1; end
    local canAdd = n > 0;
    if canAdd and ImGuiCol_Button ~= nil then imgui.PushStyleColor(ImGuiCol_Button, { 0.20, 0.45, 0.20, 1.0 }); end
    if imgui.Button(string.format('Add %d marked##grpbadd', n), { 0, require('dlac\\ui\\uiscale').px(24) }) and canAdd then
        local added = 0;
        for _, name in pairs(groupUI.browseMarks) do
            if gm.addMember(groups, nm, name) then added = added + 1; end
        end
        groupUI.browseMarks = {};
        if added > 0 then trig.dirty = true; end
        groupSetStatus(string.format('Added %d spell/ability name(s) to "%s" -- Commit to save.', added, nm), false);
        imgui.CloseCurrentPopup();
    end
    if canAdd and ImGuiCol_Button ~= nil then imgui.PopStyleColor(1); end
    imgui.SameLine(0, 8);
    if imgui.Button('Close##grpbclose', { 0, require('dlac\\ui\\uiscale').px(24) }) then imgui.CloseCurrentPopup(); end
    imgui.SameLine(0, 10);
    imgui.TextColored(COL_DIM, string.format('%d marked', n));
    imgui.EndPopup();
end

function M.renderGroups(job, level)
    if not hasImgui then return; end
    if deps == nil then
        imgui.TextColored(COL_ERR, 'Groups section not initialized (gearui deps missing).');
        return;
    end
    if not hasDispatch then
        imgui.TextColored(COL_ERR, 'dispatch module unavailable -- the Groups section is disabled.');
        return;
    end
    if not hasGroups then
        imgui.TextColored(COL_ERR, 'groupsmodel module unavailable -- the Groups section is disabled.');
        return;
    end
    local path, abbr = trigFilePath();
    if path == nil then
        imgui.TextColored(COL_DIM, 'Log in (with a known job) to edit groups.');
        return;
    end
    trigLoad(false);
    if trig.data == nil then
        imgui.TextColored(COL_DIM, 'No trigger file for ' .. tostring(abbr) .. ' yet.');
        imgui.TextColored(COL_DIM, 'Create starter triggers on the Triggers tab first -- groups live in the same file.');
        return;
    end
    trig.data.Groups = trig.data.Groups or {};
    local groups = trig.data.Groups;

    imgui.TextColored(COL_HEADER, 'Groups');
    imgui.SameLine(0, 10);
    imgui.TextColored(COL_DIM, 'named action lists; a rule matches them with  group = Name  (Triggers tab)');

    -- Commit / Revert row (the SAME file the Triggers tab writes).
    local dirty = trig.dirty and ImGuiCol_Button ~= nil;
    if dirty then imgui.PushStyleColor(ImGuiCol_Button, { 0.72, 0.18, 0.18, 1.0 }); end
    if imgui.Button('Commit##grpcommit', { 0, require('dlac\\ui\\uiscale').px(22) }) then trigCommit(); end
    if dirty then imgui.PopStyleColor(1); end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Writes triggers\\' .. tostring(abbr) .. '.lua and hot-reloads the engine -- live immediately.');
    end
    imgui.SameLine(0, 6);
    if imgui.Button('Revert##grprevert', { 0, require('dlac\\ui\\uiscale').px(22) }) then trigLoad(true); groupSetStatus('Reverted to the on-disk groups.', false); end
    local st  = (groupUI.status ~= '') and groupUI.status or trig.status;
    local se  = (groupUI.status ~= '') and groupUI.statusErr or trig.statusErr;
    if st ~= '' then
        imgui.SameLine(0, 10);
        imgui.TextColored(se and COL_ERR or COL_SCORE, esc(st));
    end

    -- Bulk fast-paths, promoted to the top row (Henrik 07-20: the collapsible
    -- sections at the bottom were easy to miss). Import opens the paste window
    -- (issue #30's flow); Auto-Import runs the Lua-file scan right away (Item
    -- 1's flow) and opens its picker.
    imgui.Spacing();
    if hasGroupImport then
        if imgui.Button('Import##grpimptop', { 0, require('dlac\\ui\\uiscale').px(24) }) then
            groupUI.plan = nil;
            groupUI._openImport = true;
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Paste a Lua table of groups -- one group per  Name = {...}.');
        end
    end
    if hasGroupScan then
        if hasGroupImport then imgui.SameLine(0, 6); end
        if imgui.Button('Auto-Import##grpautotop', { 0, require('dlac\\ui\\uiscale').px(24) }) then
            groupAutoScan();
            groupUI._openAuto = true;
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Scan your LuaAshitacast job file for spell tables and pick which to\nimport as groups -- no copy-paste.');
        end
    end

    imgui.Spacing();
    imgui.TextColored(COL_DIM, 'One trigger can gear many spells that share stats: build a group here, then add a');
    imgui.TextColored(COL_DIM, '"group" condition to a Precast / Midcast / Ability / Item / Weaponskill rule.');
    imgui.Spacing();

    local names = gm.names(groups);
    if #names == 0 then imgui.TextColored(COL_DIM, '(no groups yet)'); end

    -- aligned controls column shared by every box (longest left line wins)
    local colX = 220;
    for _, nm in ipairs(names) do
        local w = textW(nm) + 70;
        if w > colX then colX = w; end
        for _, mbr in ipairs(groups[nm]) do
            local w2 = textW('   ' .. mbr) + 46;
            if w2 > colX then colX = w2; end
        end
    end
    local avail = imgui.GetContentRegionAvail();
    if type(avail) == 'number' and colX > avail * 0.55 then colX = avail * 0.55; end

    for _, nm in ipairs(names) do renderGroupBox(nm, groups, colX); end

    imgui.Spacing();
    if imgui.Button('+ Group...##grpadd', { 0, require('dlac\\ui\\uiscale').px(26) }) then
        groupUI.newName[1] = ''; groupUI._openAdd = true;
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Create a named group, then add member action names by typing them.');
    end

    -- The Import / Auto-Import windows (opened from the top row).
    if groupUI._openImport then imgui.OpenPopup('##dlac_grpimport'); groupUI._openImport = false; end
    renderGroupImportPopup(groups);
    if groupUI._openAuto then imgui.OpenPopup('##dlac_grpautoimp'); groupUI._openAuto = false; end
    renderGroupAutoImportPopup(groups);

    if groupUI._openAdd then imgui.OpenPopup('##dlac_groupadd'); groupUI._openAdd = false; end
    renderGroupAddPopup();
    if groupUI._openRename then imgui.OpenPopup('##dlac_grouprename'); groupUI._openRename = false; end
    renderGroupRenamePopup();

    -- Browse-list picker (G3, issue #26): cache the combined job list once per job (the
    -- ~1000-row scan must not run per frame), then open/render the shared popup.
    if hasBrowse then
        if groupUI._listJob ~= job then
            groupUI._list = ap.buildList(job, spellDB, abilityDB);
            groupUI._listJob = job;
        end
        if groupUI._openBrowse then imgui.OpenPopup('##dlac_groupbrowse'); groupUI._openBrowse = false; end
        renderGroupBrowsePopup(job);
    end
end

-- ---------------------------------------------------------------------------
-- Blueprints section (issue #65, slice 1). A nav section inside the Triggers tab
-- (the Groups precedent -- NOT a uihost tab; smoke_ui asserts non-registration).
-- Lists the per-character library with per-entry Stamp / Edit / Delete. Stamp routes
-- through trigCommit (the normal trigger commit + hot-reload); Edit reuses the
-- existing rule editor (renderTrigAddPopup), bound to the library entry.
-- ---------------------------------------------------------------------------

-- Insert the entry's rule into the CURRENT job's trigger data in its Handler and commit
-- through the normal path -- the engine hot-reloads it, no Reload LAC. Warn-but-allow when
-- an identical rule already exists (double-stamp caught, never forbidden). Dangling set /
-- Mode / Group references stamp verbatim -- the existing missing-* banners cover them.
local function bpStamp(entry)
    local _, abbr = trigFilePath();
    if abbr == nil then bpSetStatus('Log in (with a known job) to stamp.', true); return; end
    trigLoad(false);
    trig.data = trig.data or {};
    local dup = bp.identicalExists(entry, trig.data);
    trig.data = bp.stamp(entry, trig.data);            -- NEW table (detached); rule appended
    trig.dirty = true;
    trig._prioBuf = {};                                -- rule objects changed identity
    trigCommit();                                      -- serialize + /dl triggers reload
    if dup then
        bpSetStatus(string.format('Stamped "%s" onto %s %s -- an identical rule already existed there (added anyway).',
            entry.name, abbr, entry.handler), true);
    else
        bpSetStatus(string.format('Stamped "%s" onto %s %s -- live now (hot-reloaded).',
            entry.name, abbr, entry.handler), false);
    end
end

-- Bind the EXISTING rule editor to library entry #index (no second editor). Loads the rule's
-- conditions/set/priority into the builder exactly as a job-rule edit does; Save writes back
-- to the library (renderTrigAddPopup, bpEditing branch). Never retro-edits stamped Triggers.
local function bpEdit(index)
    local e = bpUI.lib and bpUI.lib[index] or nil;
    if e == nil then return; end
    trig.addFor, trig._bpEdit, trig.editIdx, trig._editEquip = e.handler, index, nil, e.rule.equip;
    -- loadCases splits the | leg: single-condition entries stay body rows, a
    -- multi-condition entry loads as a `| case` box, and the cases list loads as
    -- boxes -- the flatten-corruption fix (issue #127). 4th return = a promoted
    -- case's split note (an empty-body rule seats its first case as case 1).
    trig.addConds, trig.addCases, trig.addBodyOp, trig.addNote = loadCases(e.rule);
    trig.addSet = (type(e.rule.set) == 'table') and e.rule.set[1] or e.rule.set;
    trig.addKey[1] = e.rule.key or '';
    trig.addPrio[1] = e.rule.priority or 0;
    trig.addSwap = nil;
    trig._addDef = 1; trig.addValText[1] = ''; trig._addValSel = nil;
    trig._addPlayer = 1; trig._addPet = 1; trig._addRage = 1; trig._addReady = 1; trig.addValNum[1] = 0;
    trig._openAdd = true;
end

local function renderBpRenamePopup()
    if not imgui.BeginPopup('##dlac_bprename') then return; end
    local e = bpUI.lib and bpUI.lib[bpUI.renaming] or nil;
    if e == nil then imgui.EndPopup(); return; end
    imgui.TextColored(COL_HEADER, 'Rename Blueprint');
    imgui.PushItemWidth(240);
    imgui.InputText('##bprenamebuf', bpUI.renameBuf, 96);
    imgui.PopItemWidth();
    if imgui.Button('Rename##bprenamego', { 0, 0 }) then
        local ok, err = bp.rename(bpUI.lib, bpUI.renaming, bpUI.renameBuf[1]);
        if not ok then bpSetStatus(err, true);
        elseif bpSave() then bpSetStatus('Renamed.', false); bpUI.renaming = nil; imgui.CloseCurrentPopup(); end
    end
    imgui.SameLine(0, 6);
    if imgui.Button('Cancel##bprenamex', { 0, 0 }) then bpUI.renaming = nil; imgui.CloseCurrentPopup(); end
    imgui.EndPopup();
end

-- ---------------------------------------------------------------------------
-- Text sharing (issue #66, slice 2). View text / Copy (one entry), Copy all (the whole
-- library), and paste-import -- the profilesmenu "view text + Copy all" and Groups-import
-- classify/apply precedents. The shareable text is the SAME `blueprints v1` blob the library
-- file uses (bp.serialize), so a single Blueprint and the whole library render one way.
-- ---------------------------------------------------------------------------

-- Open the View-text popup for entry #idx (a one-entry blob) or the whole library (idx == 'all',
-- Copy all). Serializes ONCE, into bpUI.viewText; the popup rebuilds a copy buffer each frame.
local function bpOpenView(idx)
    local pretty = hasDispatch and dsp.PRETTY_KEY or nil;
    local text = '';
    local ok = pcall(function()
        if idx == 'all' then text = bp.serialize(bpUI.lib or {}, pretty);
        else text = bp.serializeOne((bpUI.lib or {})[idx], pretty); end
    end);
    if not ok then bpSetStatus('Could not render the Blueprint text.', true); return; end
    bpUI.viewIdx, bpUI.viewText, bpUI._openView = idx, text, true;
end

-- Put `text` on the clipboard (guarded), report via the section status line.
local function bpCopyToClipboard(text, receipt)
    if not hasClipboard then bpSetStatus('No clipboard API in this build -- select the text and Ctrl+C.', true); return; end
    pcall(function() imgui.SetClipboardText(text or ''); end);
    bpSetStatus(receipt, false);
end

-- The View-text popup: a selectable box of the blob (one entry or the whole library) with a
-- one-click Copy. A copy source, never an editor -- the buffer is rebuilt every frame.
local function renderBpViewPopup()
    if not imgui.BeginPopup('##dlac_bpview') then return; end
    local all = (bpUI.viewIdx == 'all');
    imgui.TextColored(COL_HEADER, all and 'Copy all -- the whole Blueprint library' or 'Blueprint text');
    imgui.TextColored(COL_DIM, 'Send this text to a friend -- they paste it under Blueprints > Import from text.');
    imgui.Separator();
    local txt = bpUI.viewText or '';
    bpUI.viewBuf[1] = txt;                                 -- rebuilt each frame: a copy source
    if hasMultiline then
        imgui.InputTextMultiline('##bpviewtext', bpUI.viewBuf, #txt + 64, { 540, 220 });
    else
        imgui.PushItemWidth(540);
        imgui.InputText('##bpviewtext', bpUI.viewBuf, #txt + 64);
        imgui.PopItemWidth();
    end
    if hasClipboard then
        if imgui.Button(all and 'Copy all to clipboard##bpviewcopy' or 'Copy to clipboard##bpviewcopy', { 0, require('dlac\\ui\\uiscale').px(24) }) then
            bpCopyToClipboard(txt, all and 'Copied the whole library to the clipboard.' or 'Copied the Blueprint to the clipboard.');
        end
        if imgui.IsItemHovered() then imgui.SetTooltip('Puts the text on the clipboard in one click.'); end
        imgui.SameLine(0, 8);
    else
        imgui.TextColored(COL_DIM, '(no clipboard API -- select the text and Ctrl+C)');
    end
    if imgui.Button('Close##bpviewclose', { require('dlac\\ui\\uiscale').px(90), require('dlac\\ui\\uiscale').px(24) }) then imgui.CloseCurrentPopup(); end
    imgui.EndPopup();
end

-- Apply the pending import plan into the live library and save. Overwrite happens only on the
-- confirm path (overwrite == true); the default refuses collisions. Mirrors applyImportPlan.
local function bpApplyImport(overwrite)
    local plan = bpUI.importPlan;
    if plan == nil or bpUI.lib == nil then return; end
    local sum = bp.applyImport(bpUI.lib, plan.entries, overwrite);
    plan.pending = false;
    local parts = {};
    if sum.created > 0 then parts[#parts + 1] = sum.created .. ' created'; end
    if sum.updated > 0 then parts[#parts + 1] = sum.updated .. ' overwritten'; end
    if sum.refused > 0 then parts[#parts + 1] = sum.refused .. ' skipped (name already in your library)'; end
    if #parts == 0 then parts[#parts + 1] = 'nothing changed'; end
    if (sum.created + sum.updated) > 0 then
        if bpSave() then bpSetStatus('Imported: ' .. table.concat(parts, ', ') .. '.', false);
        else bpLoad(true); end                             -- save failed: reload the on-disk truth
    else
        bpSetStatus('Import: ' .. table.concat(parts, ', ') .. '.', sum.refused > 0);
    end
end

-- The paste-import popup: a box for a friend's Blueprint blob, live-parsed to a preview (entries
-- listed with handler + condition summary, created vs collide split) BEFORE commit. A collision
-- requires the explicit overwrite confirm (the Groups-import law); no collisions -> import at once.
local function renderBpImportPopup()
    imgui.SetNextWindowSizeConstraints({ 520, 0 }, { 680, 560 });
    if not imgui.BeginPopup('##dlac_bpimport') then return; end
    imgui.TextColored(COL_HEADER, 'Import Blueprints from text');
    imgui.TextColored(COL_DIM, 'Paste a friend\'s Blueprint text (one entry or a whole library). It parses live below.');
    imgui.TextColored(COL_DIM, 'Referenced sets / Modes / Groups you lack import fine -- the warning appears when you Stamp.');

    if hasMultiline then
        imgui.InputTextMultiline('##bpimptext', bpUI.importText, 262144, { 540, 130 });
    else
        imgui.TextColored(COL_SCORE, '(this build has no multiline box -- paste as ONE line)');
        imgui.PushItemWidth(540);
        imgui.InputText('##bpimptext', bpUI.importText, 262144);
        imgui.PopItemWidth();
    end

    -- Live parse: re-run only when the text length changed (cheap frame-to-frame).
    if bpUI.importParsedLen ~= #(bpUI.importText[1] or '') then
        bpUI.importParsedLen = #(bpUI.importText[1] or '');
        bpUI.importPlan = nil;
        local text = bpUI.importText[1] or '';
        if text:gsub('%s+', '') ~= '' then
            local prev, perr = bp.previewImport(text, bpUI.lib or {});
            if prev == nil then
                bpUI.importPlan = { err = perr or 'could not parse the pasted text' };
            else
                bpUI.importPlan = { entries = prev.entries, created = prev.created,
                                    collided = prev.collided, pending = true };
            end
        end
    end

    local plan = bpUI.importPlan;
    if plan ~= nil and plan.err ~= nil then
        imgui.Separator();
        imgui.TextColored(COL_ERR, esc('Not a Blueprint blob (yet): ' .. tostring(plan.err)));
    elseif plan ~= nil and plan.entries ~= nil then
        imgui.Separator();
        imgui.TextColored(COL_HEADER, plan.pending and string.format('Preview -- %d entr%s', #plan.entries, (#plan.entries == 1) and 'y' or 'ies') or 'Imported');
        for _, e in ipairs(plan.entries) do
            local summary = '';
            pcall(function() summary = bp.emitRule(e.rule, hasDispatch and dsp.PRETTY_KEY or nil); end);
            imgui.TextColored(COL_SCORE, esc('  ' .. tostring(e.name)));
            imgui.SameLine(0, 8);
            imgui.TextColored(COND_COLORS.mode or COL_HEADER, esc(tostring(e.handler)));
            imgui.TextColored(COL_DIM, esc('      ' .. summary));
        end
        if #plan.created > 0 then
            imgui.TextColored(COL_USABLE, string.format('create %d: %s', #plan.created, esc(table.concat(plan.created, ', '))));
        end
        if #plan.collided > 0 then
            imgui.TextColored(COL_ERR, string.format('collide %d (name already in your library): %s', #plan.collided, esc(table.concat(plan.collided, ', '))));
        end
        if plan.pending then
            if #plan.collided == 0 then
                if imgui.Button('Import##bpimpgo', { 0, require('dlac\\ui\\uiscale').px(24) }) then bpApplyImport(false); end
                if imgui.IsItemHovered() then imgui.SetTooltip('Add these Blueprints to your library and save.'); end
            else
                if imgui.Button('Import new only##bpimpnew', { 0, require('dlac\\ui\\uiscale').px(24) }) then bpApplyImport(false); end
                if imgui.IsItemHovered() then imgui.SetTooltip('Add only the non-colliding Blueprints; keep your existing ones.'); end
                imgui.SameLine(0, 6);
                if ImGuiCol_Button ~= nil then imgui.PushStyleColor(ImGuiCol_Button, { 0.72, 0.18, 0.18, 1.0 }); end
                if imgui.Button(string.format('Overwrite %d & import##bpimpover', #plan.collided), { 0, require('dlac\\ui\\uiscale').px(24) }) then bpApplyImport(true); end
                if ImGuiCol_Button ~= nil then imgui.PopStyleColor(1); end
                if imgui.IsItemHovered() then imgui.SetTooltip('Replace the named existing Blueprint(s) with the pasted ones, and import the rest.'); end
            end
            imgui.SameLine(0, 6);
        end
        if imgui.Button('Clear##bpimpclr', { 0, require('dlac\\ui\\uiscale').px(24) }) then
            bpUI.importText[1] = ''; bpUI.importPlan = nil; bpUI.importParsedLen = -1;
        end
    else
        imgui.Separator();
        if imgui.Button('Close##bpimpclose', { require('dlac\\ui\\uiscale').px(90), require('dlac\\ui\\uiscale').px(24) }) then imgui.CloseCurrentPopup(); end
    end
    imgui.EndPopup();
end

-- One library entry box: name + handler on the left, the rule text dim below; Stamp / Edit /
-- rename / delete on the right. Returns nothing (actions fire in place).
-- One Blueprint box's height: the identity/button line plus the WRAPPED rule
-- text (long inline payloads used to run off the box edge). The line count is
-- an estimate from CalcTextSize -- the real wrap is PushTextWrapPos(0.0) at the
-- box's live width; the estimate only sizes the child.
local function bpBoxHeight(ruleText, availW)
    local lh = lineH();
    local tw = nil;
    pcall(function()
        local w = imgui.CalcTextSize(ruleText);
        if type(w) == 'number' then tw = w; end
    end);
    tw = tw or (#tostring(ruleText or '') * 7);
    local wrapW = math.max(200, (availW or 740) - 18);
    local nLines = math.max(1, math.ceil(tw / wrapW));
    return math.max(lh + nLines * lh + 28, 56);
end

local function renderBlueprintBox(i, e, ruleText, boxH)
    local id = 'bp_' .. tostring(i);
    imgui.BeginChild('##bpbox' .. id, { -1, boxH }, true, BOX_FLAGS);

    -- Top line: identity, then the actions on the same line (the rule text gets
    -- the full box width below, so it can wrap instead of fighting the buttons).
    imgui.TextColored(COL_SCORE, esc(e.name));
    imgui.SameLine(0, 8);
    imgui.TextColored(COND_COLORS.mode or COL_HEADER, esc(e.handler));
    imgui.SameLine(0, 14);
    if imgui.SmallButton('Stamp onto this job##bpstamp' .. id) then bpStamp(e); end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Insert this rule into the current job\'s ' .. e.handler .. ' handler\nand commit -- live immediately. The stamped Trigger\nis ordinary afterwards; editing this Blueprint will not change it.');
    end
    imgui.SameLine(0, 6);
    if imgui.SmallButton('Edit##bpedit' .. id) then bpEdit(i); end
    if imgui.IsItemHovered() then imgui.SetTooltip('Edit this Blueprint in the rule builder (the same editor as the Triggers tab).'); end
    imgui.SameLine(0, 6);
    if imgui.SmallButton('View text##bpview' .. id) then bpOpenView(i); end
    if imgui.IsItemHovered() then imgui.SetTooltip('Show this Blueprint\'s shareable text with a one-click Copy --\npaste it to a friend (they use Import from text).'); end
    if hasClipboard then
        imgui.SameLine(0, 6);
        if imgui.SmallButton('Copy##bpcopy' .. id) then
            local pretty = hasDispatch and dsp.PRETTY_KEY or nil;
            local text = '';
            pcall(function() text = bp.serializeOne(e, pretty); end);
            bpCopyToClipboard(text, string.format('Copied "%s" to the clipboard.', e.name));
        end
        if imgui.IsItemHovered() then imgui.SetTooltip('Copy this Blueprint\'s text straight to the clipboard.'); end
    end
    imgui.SameLine(0, 6);
    if imgui.SmallButton('rename##bpren' .. id) then
        bpUI.renaming = i; bpUI.renameBuf[1] = e.name; bpUI._openRename = true;
    end
    imgui.SameLine(0, 6);
    if bpUI.delArm == i then
        local red = (ImGuiCol_Button ~= nil);
        if red then imgui.PushStyleColor(ImGuiCol_Button, { 0.72, 0.18, 0.18, 1.0 }); end
        if imgui.SmallButton('confirm delete##bpdel' .. id) then
            bp.remove(bpUI.lib, i); bpUI.delArm = nil;
            if bpSave() then bpSetStatus('Blueprint deleted.', false); end
        end
        if red then imgui.PopStyleColor(1); end
        imgui.SameLine(0, 4);
        if imgui.SmallButton('keep##bpkeep' .. id) then bpUI.delArm = nil; end
    else
        if imgui.SmallButton('x##bpdel' .. id) then bpUI.delArm = i; end
        if imgui.IsItemHovered() then imgui.SetTooltip('Delete this Blueprint from your library (click again to confirm).'); end
    end

    -- The rule, wrapped at the live box edge (the gearcheck-warnings pattern).
    imgui.PushTextWrapPos(0.0);
    imgui.TextColored(COL_DIM, esc(ruleText));
    imgui.PopTextWrapPos();

    imgui.EndChild();
end

-- ===========================================================================
-- MODE LIBRARY (ADR 0019) -- the Blueprints sibling for Modes.
--
-- Modes live PER JOB ENTRY and this tab only ever sees the CURRENT job's trigger
-- file, so reusing one toggle across ten jobs meant retyping it ten times. The
-- library is per CHARACTER, outside Profiles (<char>\dlac\modes.lua), addon-state
-- only -- the engine never reads it -- and you STAMP an entry into whichever job
-- you happen to be on.
--
-- The dangerous half is stamping onto a name that already exists: a Modes section
-- is a MAP KEYED BY NAME, so it is an overwrite, not a duplicate. Append (default)
-- merges values and can never strand a reference; Overwrite replaces them and
-- strands every reference to a value that disappeared -- in the triggers AND in the
-- set-entry mode gates, which are a separate file. So Overwrite never applies
-- directly: it opens the same reference window a mode Delete opens, listing every
-- rule and every set entry it will edit, first.
-- ===========================================================================
local mlUI = {
    lib = nil, path = nil, err = nil,
    status = '', statusErr = false, statusAt = 0,
    renaming = nil, renameBuf = { '' }, _openRename = false,
    delArm = nil,
    viewIdx = nil, viewText = '', viewBuf = { '' }, _openView = false,
    importText = { '' }, importPlan = nil, importParsedLen = -1, _openImport = false,
    stamp = nil,   -- a pending Overwrite awaiting confirmation (the pre-commit list)
};
local _mlok, mlib = pcall(require, "dlac\\gear\\modeslibrary");
local hasModeLib = _mlok and type(mlib) == 'table';

local function mlSetStatus(msg, isErr)
    mlUI.status = msg or ''; mlUI.statusErr = (isErr == true); mlUI.statusAt = os.clock();
end

local function mlFilePath()
    local base = dlacDataDir();
    if base == nil then return nil; end
    return base .. 'modes.lua';
end

local function mlLoad(force)
    local path = mlFilePath();
    if path == nil then return; end
    if not force and mlUI.lib ~= nil and mlUI.path == path then return; end
    mlUI.path, mlUI.err = path, nil;
    if not hasModeLib then mlUI.lib = {}; mlUI.err = 'modeslibrary module unavailable'; return; end
    local text = readFileText(path);
    if text == nil then mlUI.lib = {}; return; end          -- no library yet
    local list, perr = mlib.parse(text);
    if list == nil then mlUI.lib = {}; mlUI.err = perr; return; end
    mlUI.lib = list;
end

-- Same safe-replace ladder the Blueprints library uses: timestamped backup, then
-- backup -> temp -> parse-validate -> atomic swap, with a guarded plain write only
-- when lib\safewrite is unreachable.
local function mlSave()
    local path = mlFilePath();
    if path == nil or mlUI.lib == nil then mlSetStatus('Not logged in -- cannot save the Mode library.', true); return false; end
    local text;
    local ok = pcall(function() text = mlib.serialize(mlUI.lib); end);
    if not ok or type(text) ~= 'string' then mlSetStatus('Serialize failed.', true); return false; end
    local base = (deps and type(deps.charRoot) == 'function') and deps.charRoot() or deps.charBase();
    local prev = readFileText(path);
    local swok, sw = pcall(require, 'dlac\\lib\\safewrite');
    if swok and type(sw) == 'table' and type(sw.replaceLua) == 'function' then
        if prev ~= nil then
            pcall(function() sw.timestampBackup(base .. 'backups\\', 'modes-', prev); end);
        end
        local rok, rerr = sw.replaceLua(path, text, {
            origText = prev,
            validate = function(chunk)
                local vok, ret = pcall(chunk);
                return vok and type(ret) == 'table', 'library did not return a table';
            end,
        });
        if rok ~= true then mlSetStatus('Could not save the Mode library: ' .. tostring(rerr), true); return false; end
        return true;
    end
    pcall(function()
        if ashita and ashita.fs and ashita.fs.create_directory then
            ashita.fs.create_directory(dlacDataDir());
        end
    end);
    if not writeFileText(path, text) then mlSetStatus('Could not write ' .. path, true); return false; end
    return true;
end

-- Capture ONE of the current job's modes into the library (replace = overwrite the
-- library entry of the same name; the library is keyed by name too).
-- Returns 'added' | 'exists' | 'error' so a caller can offer a replace confirmation
-- instead of just reporting failure.
local function mlCapture(name, replace)
    if not hasModeLib then mlSetStatus('Mode library unavailable.', true); return 'error'; end
    mlLoad(false);
    if mlUI.lib == nil then mlSetStatus('Log in before saving to the library.', true); return 'error'; end
    local def = (trig.data ~= nil and trig.data.Modes ~= nil) and trig.data.Modes[name] or nil;
    local entry, err = mlib.captureOne(name, def);
    if entry == nil then mlSetStatus('Could not save: ' .. tostring(err), true); return 'error'; end
    local existed = (mlib.findEntryCI(mlUI.lib, entry.name) ~= nil);
    local okA, errA = mlib.add(mlUI.lib, entry, replace);
    if not okA then
        if existed then return 'exists'; end            -- caller offers "replace?"
        mlSetStatus(tostring(errA), true);
        return 'error';
    end
    if mlSave() then
        mlSetStatus(string.format('%s "%s" %s your Mode library.',
            existed and 'Updated' or 'Saved', entry.name, existed and 'in' or 'to'), false);
        return 'added';
    end
    mlLoad(true);                                       -- write failed: drop the phantom
    return 'error';
end

-- Exposed on M because renderModeBox is defined ABOVE this point in the chunk: a
-- direct call to the local would resolve to a nil GLOBAL instead (Lua scoping), which
-- is silent until the button is actually pressed. Going through M sidesteps that
-- entirely, and the arm state rides `trig` (declared near the top) for the same reason.
function M.captureModeToLibrary(name, replace)
    return mlCapture(name, replace);
end

-- Perform the stamp. Dead values are stripped FIRST, while the rules and gates still
-- name them; only then does the new definition land.
local function mlStampNow(entry, how)
    local newMap, plan = mlib.applyStamp(entry, (trig.data ~= nil and trig.data.Modes) or {}, how);
    local dead = mlib.deadTargets(plan);
    local rulesRemoved, rulesEdited, touched = 0, 0, {};
    for _, target in ipairs(dead) do
        local rr = modeCondRefs(trig.data, target, true);
        rulesRemoved = rulesRemoved + (rr.removedRules or 0);
        rulesEdited  = rulesEdited  + (rr.editedRules  or 0);
        if deps ~= nil and type(deps.modeSetRefs) == 'function' then
            local sr = deps.modeSetRefs(target, true);
            for _, s in ipairs(sr.touched or {}) do touched[#touched + 1] = s; end
        end
    end
    trig.data.Modes = newMap;
    trig.dirty = true;
    trigCommit();
    -- The live flag. A CYCLE re-seats itself: the commit's trigger reload runs the
    -- engine's stale-cycle purge, which resets it to values[1]. Only a DEMOTION to a
    -- toggle leaves the engine holding a string value that no longer means anything,
    -- so that is the one case worth an explicit clear. (ADR 0019, corrected.)
    if plan.kind == 'toggle' and plan.collides then
        pcall(function() AshitaCore:GetChatManager():QueueCommand(1, '/dl mode ' .. plan.name .. ' off'); end);
    end
    local bits = { string.format('Stamped "%s" onto this job', plan.name) };
    if #dead > 0 then
        bits[#bits + 1] = string.format('%d value(s) dropped, %d rule(s) removed, %d trimmed',
            #dead, rulesRemoved, rulesEdited);
    end
    if #touched > 0 then
        bits[#bits + 1] = 'sets rewritten: ' .. table.concat(touched, ', ') .. ' -- /dl reload to apply those';
    end
    mlSetStatus(table.concat(bits, '; ') .. '.', false);
    mlUI.stamp = nil;
end

-- Stamp with a plan first. Nothing that strands a reference is ever applied straight:
-- if values would die, build the FULL reference list and hand it to the confirmation
-- window instead.
local function mlStamp(entry, how)
    if not hasModeLib or trig.data == nil then return; end
    trig.data.Modes = trig.data.Modes or {};
    local plan = mlib.stampPlan(entry, trig.data.Modes, how);
    if plan == nil then mlSetStatus('Could not stamp that entry.', true); return; end
    local dead = mlib.deadTargets(plan);
    if #dead == 0 then mlStampNow(entry, how); return; end
    local rules, sets = {}, {};
    for _, target in ipairs(dead) do
        local rr = modeCondRefs(trig.data, target, false);
        for _, s in ipairs(rr.rules or {}) do rules[#rules + 1] = s; end
        if deps ~= nil and type(deps.modeSetRefs) == 'function' then
            local sr = deps.modeSetRefs(target, false);
            for _, r in ipairs(sr.refs or {}) do sets[#sets + 1] = r; end
        end
    end
    mlUI.stamp = { entry = entry, how = how, plan = plan, rules = rules, sets = sets, dead = dead };
end

-- The pre-commit list. Deliberately the same movable window a mode Delete opens, so
-- "something is about to be deleted" always looks the same. Nothing has happened yet
-- when this is on screen.
local function renderModeStampWindow()
    if mlUI.stamp == nil then return; end
    local s = mlUI.stamp;
    local open = { true };
    if imgui.Begin('Stamp mode: ' .. tostring(s.plan.name) .. '###dlacmodestamp', open, ImGuiWindowFlags_AlwaysAutoResize or 0) then
        imgui.TextColored(COL_ERR, string.format('Overwriting "%s" drops %d value(s): %s',
            tostring(s.plan.name), #s.dead, esc(table.concat(s.plan.dead, ', '))));
        imgui.TextColored(COL_DIM, 'Nothing has been changed yet.');
        if #s.rules == 0 and #s.sets == 0 then
            imgui.TextColored(COL_DIM, 'Nothing references those values.');
        end
        if #s.rules > 0 then
            imgui.TextColored(COL_HEADER, string.format('Trigger rules (%d)', #s.rules));
            for _, t in ipairs(s.rules) do imgui.TextColored(COL_DIM, '  ' .. esc(t)); end
        end
        if #s.sets > 0 then
            imgui.TextColored(COL_HEADER, string.format('Set entries (%d)', #s.sets));
            for _, r in ipairs(s.sets) do
                imgui.TextColored(COL_DIM, string.format('  %s / %s / %s%s',
                    esc(tostring(r.set)), esc(tostring(r.slot)), esc(tostring(r.item)),
                    r.gone and '' or '  (list gate: keeps its other modes)'));
            end
        end
        imgui.Spacing();
        if imgui.Button('Overwrite + clean up references##mlstampgo', { 0, require('dlac\\ui\\uiscale').px(22) }) then
            mlStampNow(s.entry, 'overwrite');
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Rules gated only on a dropped value are removed; a mode-list rule just loses it.\nSet entries gated only on it are deleted; list gates keep their other modes.\nTrigger changes are live immediately; set changes need /dl reload.');
        end
        imgui.SameLine(0, 8);
        if imgui.Button('Append instead (keep everything)##mlstampapp', { 0, require('dlac\\ui\\uiscale').px(22) }) then
            mlStampNow(s.entry, 'append');
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Merge the values instead of replacing them. Nothing is dropped, so nothing\nis referenced-and-dead afterwards.');
        end
        imgui.SameLine(0, 8);
        if imgui.Button('Cancel##mlstampno', { 0, require('dlac\\ui\\uiscale').px(22) }) then mlUI.stamp = nil; end
    end
    imgui.End();
    if not open[1] then mlUI.stamp = nil; end
end

function M.renderModeLibrary(job, level)
    if not hasModeLib then
        imgui.TextColored(COL_ERR, 'modeslibrary module unavailable.');
        return;
    end
    mlLoad(false);
    imgui.TextColored(COL_HEADER, 'Mode library');
    -- Panel-text standard: the key phrase carries the explanation in a HOVER rather
    -- than an inline paragraph (uistyle.helpLabel takes the caller's imgui handle, so
    -- it needs no import here; it degrades to plain text if unavailable).
    local _usok, ust = pcall(require, 'dlac\\ui\\uistyle');
    local mlTip = 'Modes are stored per job, and this tab only ever sees the job you are on.\nThe library is per CHARACTER: save a mode once, then stamp it onto whichever\njob you happen to be playing. Shareable as text, like Blueprints.';
    if _usok and type(ust) == 'table' and type(ust.helpLabel) == 'function' then
        ust.helpLabel(imgui, 'Saved modes you can stamp onto ANY job', mlTip, COL_DIM);
    else
        imgui.TextColored(COL_DIM, 'Saved modes you can stamp onto ANY job');
        if imgui.IsItemHovered() then imgui.SetTooltip(mlTip); end
    end
    if mlUI.err ~= nil then
        imgui.TextColored(COL_ERR, 'Library problem: ' .. esc(tostring(mlUI.err)));
    end

    -- Top row: capture from this job + share/import.
    if imgui.Button('Save this job\'s modes...##mlsaveall', { 0, require('dlac\\ui\\uiscale').px(22) }) then
        local caps, refused = mlib.captureAll((trig.data ~= nil and trig.data.Modes) or {});
        local added, skipped = 0, 0;
        mlLoad(false);
        for _, e in ipairs(caps) do
            if mlib.add(mlUI.lib, e, false) then added = added + 1; else skipped = skipped + 1; end
        end
        if added > 0 then mlSave(); end
        mlSetStatus(string.format('Saved %d mode(s); %d already in the library%s.', added, skipped,
            (#refused > 0) and string.format(', %d reserved name(s) skipped', #refused) or ''), false);
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Copy every mode defined on THIS job into your library.\nModes already in the library are left alone -- use Replace on a row to update one.');
    end
    imgui.SameLine(0, 6);
    if imgui.Button('Copy all##mlcopyall', { 0, require('dlac\\ui\\uiscale').px(22) }) then
        mlUI.viewIdx = 'all';
        mlUI.viewText = mlib.serialize(mlUI.lib or {});
        mlUI.viewBuf[1] = mlUI.viewText;
        mlUI._openView = true;
    end
    imgui.SameLine(0, 6);
    if imgui.Button('Import...##mlimport', { 0, require('dlac\\ui\\uiscale').px(22) }) then
        mlUI.importText[1] = ''; mlUI.importPlan = nil; mlUI.importParsedLen = -1;
        mlUI._openImport = true;
    end

    if mlUI.status ~= '' then
        imgui.TextColored(mlUI.statusErr and COL_ERR or COL_DIM, esc(mlUI.status));
    end
    imgui.Separator();

    local lib = mlUI.lib or {};
    if #lib == 0 then
        imgui.TextColored(COL_DIM, '(empty -- save a mode from this job, or import someone else\'s)');
    end
    for i, e in ipairs(lib) do
        imgui.PushID('mlrow_' .. tostring(i));
        imgui.TextColored(COND_COLORS.mode or COL_HEADER, esc(e.name));
        imgui.SameLine(0, 8);
        if e.kind == 'cycle' then
            imgui.TextColored(COL_DIM, string.format('cycle: %s', esc(table.concat(e.values, ' > '))));
        else
            imgui.TextColored(COL_DIM, 'toggle');
        end
        if e.bind ~= nil then
            imgui.SameLine(0, 8);
            imgui.TextColored(COL_DIM, 'bind: ' .. esc(e.bind));
        end
        -- Stamp. Append is the plain button because it can never strand anything;
        -- Overwrite always goes through the reference list.
        if imgui.SmallButton('stamp##mlst') then mlStamp(e, 'append'); end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Add this mode to the CURRENT job.\nIf the job already has a mode of this name, its values are MERGED --\nnothing you already had is removed.');
        end
        imgui.SameLine(0, 6);
        if imgui.SmallButton('replace##mlrep') then mlStamp(e, 'overwrite'); end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Replace this job\'s mode of the same name outright.\nIf that drops values, you get a list of every rule and set entry that\nreferences them BEFORE anything changes.');
        end
        imgui.SameLine(0, 6);
        if imgui.SmallButton('text##mlview') then
            mlUI.viewIdx = i;
            mlUI.viewText = mlib.serializeOne(e);
            mlUI.viewBuf[1] = mlUI.viewText;
            mlUI._openView = true;
        end
        imgui.SameLine(0, 6);
        if imgui.SmallButton('rename##mlren') then
            mlUI.renaming = i; mlUI.renameBuf[1] = e.name; mlUI._openRename = true;
        end
        imgui.SameLine(0, 6);
        if mlUI.delArm == i then
            imgui.PushStyleColor(ImGuiCol_Button, { 0.72, 0.18, 0.18, 1.0 });
            if imgui.SmallButton('sure?##mldel') then
                mlib.remove(mlUI.lib, i); mlSave(); mlUI.delArm = nil;
                mlSetStatus('Removed from the library (this job keeps its mode).', false);
            end
            imgui.PopStyleColor(1);
        else
            if imgui.SmallButton('x##mldel') then mlUI.delArm = i; end
            if imgui.IsItemHovered() then
                imgui.SetTooltip('Remove it from the LIBRARY. Jobs you already stamped it onto keep theirs.');
            end
        end
        imgui.PopID();
    end

    -- rename popup
    if mlUI._openRename then imgui.OpenPopup('##dlac_mlrename'); mlUI._openRename = false; end
    if imgui.BeginPopup('##dlac_mlrename') then
        imgui.TextColored(COL_HEADER, 'Rename library mode');
        imgui.PushItemWidth(220);
        imgui.InputText('##mlrenbuf', mlUI.renameBuf, 24);
        imgui.PopItemWidth();
        if imgui.Button('Rename##mlrengo', { 0, require('dlac\\ui\\uiscale').px(22) }) then
            local ok, err = mlib.rename(mlUI.lib, mlUI.renaming, mlUI.renameBuf[1]);
            if ok then mlSave(); mlSetStatus('Renamed.', false); else mlSetStatus(tostring(err), true); end
            mlUI.renaming = nil; imgui.CloseCurrentPopup();
        end
        imgui.EndPopup();
    end

    -- view/share popup
    if mlUI._openView then imgui.OpenPopup('##dlac_mlview'); mlUI._openView = false; end
    if imgui.BeginPopup('##dlac_mlview') then
        imgui.TextColored(COL_HEADER, (mlUI.viewIdx == 'all') and 'Your whole Mode library' or 'Share this mode');
        imgui.TextColored(COL_DIM, 'Select the text and copy it. Paste it into someone else\'s Import box.');
        if hasMultiline then
            imgui.InputTextMultiline('##mlviewtext', mlUI.viewBuf, 16384, { 520, 220 });
        else
            imgui.InputText('##mlviewtext1', mlUI.viewBuf, 16384);
        end
        if imgui.Button('Close##mlviewclose', { 0, require('dlac\\ui\\uiscale').px(22) }) then imgui.CloseCurrentPopup(); end
        imgui.EndPopup();
    end

    -- import popup: live preview, then an explicit overwrite confirmation
    if mlUI._openImport then imgui.OpenPopup('##dlac_mlimport'); mlUI._openImport = false; end
    if imgui.BeginPopup('##dlac_mlimport') then
        imgui.TextColored(COL_HEADER, 'Import modes');
        imgui.TextColored(COL_DIM, 'Paste a Mode library blob. This only fills your LIBRARY --\nnothing reaches a job until you stamp it.');
        if hasMultiline then
            imgui.InputTextMultiline('##mlimptext', mlUI.importText, 16384, { 520, 160 });
        else
            imgui.InputText('##mlimptext1', mlUI.importText, 16384);
        end
        local txt = mlUI.importText[1] or '';
        if #txt ~= mlUI.importParsedLen then           -- re-parse only when the text changed
            mlUI.importParsedLen = #txt;
            mlUI.importPlan = nil;
            if txt ~= '' then
                local prev, perr = mlib.previewImport(txt, mlUI.lib or {});
                mlUI.importPlan = prev or { err = perr };
            end
        end
        local plan = mlUI.importPlan;
        if plan ~= nil and plan.err ~= nil then
            imgui.TextColored(COL_ERR, 'Cannot read that: ' .. esc(tostring(plan.err)));
        elseif plan ~= nil then
            imgui.TextColored(COL_DIM, string.format('%d new, %d already in your library',
                #plan.created, #plan.collided));
            if #plan.collided > 0 then
                imgui.TextColored(COL_ERR, 'Would overwrite: ' .. esc(table.concat(plan.collided, ', ')));
            end
            if imgui.Button('Import new only##mlimpnew', { 0, require('dlac\\ui\\uiscale').px(22) }) then
                local r = mlib.applyImport(mlUI.lib, plan.entries, false);
                mlSave();
                mlSetStatus(string.format('Imported %d; skipped %d.', r.created, r.refused), false);
                imgui.CloseCurrentPopup();
            end
            if #plan.collided > 0 then
                imgui.SameLine(0, 8);
                if imgui.Button('Overwrite + import##mlimpall', { 0, require('dlac\\ui\\uiscale').px(22) }) then
                    local r = mlib.applyImport(mlUI.lib, plan.entries, true);
                    mlSave();
                    mlSetStatus(string.format('Imported %d, updated %d.', r.created, r.updated), false);
                    imgui.CloseCurrentPopup();
                end
            end
        end
        imgui.SameLine(0, 8);
        if imgui.Button('Cancel##mlimpno', { 0, require('dlac\\ui\\uiscale').px(22) }) then imgui.CloseCurrentPopup(); end
        imgui.EndPopup();
    end
end

function M.renderBlueprints(job, level)
    if not hasImgui then return; end
    if deps == nil then
        imgui.TextColored(COL_ERR, 'Blueprints section not initialized (gearui deps missing).');
        return;
    end
    if not hasBlueprints then
        imgui.TextColored(COL_ERR, 'blueprintsmodel module unavailable -- the Blueprints section is disabled.');
        return;
    end
    if bpFilePath() == nil then
        imgui.TextColored(COL_DIM, 'Log in to use Blueprints (your reusable rule library).');
        return;
    end
    bpLoad(false);

    imgui.TextColored(COL_HEADER, 'Blueprints');
    imgui.SameLine(0, 10);
    imgui.TextColored(COL_DIM, 'reusable trigger rules -- job-independent, saved once, stamped onto any job');

    -- Auto-expire the status line so a lingering receipt never reads as a fresh action.
    if bpUI.status ~= '' and os.clock() - (bpUI.statusAt or 0) > 6 then bpUI.status = ''; end
    if bpUI.status ~= '' then
        imgui.TextColored(bpUI.statusErr and COL_ERR or COL_SCORE, esc(bpUI.status));
    end
    if bpUI.err ~= nil then
        imgui.TextColored(COL_ERR, esc('Library problem: ' .. tostring(bpUI.err)));
    end

    imgui.Spacing();
    imgui.TextColored(COL_DIM, 'Save any rule as a Blueprint with the "bp" button on its row (any handler).');
    imgui.TextColored(COL_DIM, 'Then Stamp it onto whatever job you are on -- the rule arrives without rebuilding it.');

    -- Section-level text sharing (issue #66): Copy all (the whole library) + Import from text.
    local lib = bpUI.lib or {};
    imgui.Spacing();
    if #lib > 0 then
        if imgui.SmallButton('Copy all (view text)##bpcopyall') then bpOpenView('all'); end
        if imgui.IsItemHovered() then imgui.SetTooltip('View the whole library as one blob with a one-click Copy all --\nshare your entire protection kit in a single paste.'); end
        if hasClipboard then
            imgui.SameLine(0, 6);
            if imgui.SmallButton('Copy all to clipboard##bpcopyallclip') then
                local pretty = hasDispatch and dsp.PRETTY_KEY or nil;
                local text = '';
                pcall(function() text = bp.serialize(lib, pretty); end);
                bpCopyToClipboard(text, string.format('Copied all %d Blueprint%s to the clipboard.', #lib, (#lib == 1) and '' or 's'));
            end
            if imgui.IsItemHovered() then imgui.SetTooltip('Put the whole library on the clipboard in one click.'); end
        end
        imgui.SameLine(0, 12);
    end
    if imgui.SmallButton('Import from text...##bpimport') then
        bpUI.importText[1] = ''; bpUI.importPlan = nil; bpUI.importParsedLen = -1; bpUI._openImport = true;
    end
    if imgui.IsItemHovered() then imgui.SetTooltip('Paste a friend\'s Blueprint text -- see what it contains before importing.'); end
    imgui.Spacing();

    if #lib == 0 then
        imgui.TextColored(COL_DIM, '(no Blueprints yet -- save a rule with its "bp" button)');
    end
    if #lib > 0 then
        -- The library scrolls in a capped child (the Sets-list pattern) so a
        -- grown collection stops eating the tab. Rule text is emitted ONCE per
        -- entry per frame and shared with the box renderer.
        local availW = 740;
        pcall(function()
            local v = imgui.GetContentRegionAvail();
            if type(v) == 'table' then v = v[1] or v.x; end
            if type(v) == 'number' and v > 100 then availW = v; end
        end);
        local texts, listH = {}, 8;
        for i, e in ipairs(lib) do
            local rt = '';
            pcall(function() rt = bp.emitRule(e.rule, hasDispatch and dsp.PRETTY_KEY or nil); end);
            texts[i] = rt;
            listH = listH + bpBoxHeight(rt, availW - 24) + 6;
        end
        imgui.BeginChild('##bplist', { -1, math.min(math.max(listH, 60), 320) }, false);
        for i, e in ipairs(lib) do
            renderBlueprintBox(i, e, texts[i], bpBoxHeight(texts[i], availW - 24));
        end
        imgui.EndChild();
    end

    if bpUI._openRename then imgui.OpenPopup('##dlac_bprename'); bpUI._openRename = false; end
    renderBpRenamePopup();
    if bpUI._openView then imgui.OpenPopup('##dlac_bpview'); bpUI._openView = false; end
    renderBpViewPopup();
    if bpUI._openImport then imgui.OpenPopup('##dlac_bpimport'); bpUI._openImport = false; end
    renderBpImportPopup();
end

-- ---------------------------------------------------------------------------
-- "copy this rule to..." (Henrik 2026-08-02) -- one Trigger, landed in the JOB
-- ENTRIES you tick. The Blueprint's one-shot sibling and the thing a Blueprint
-- structurally cannot do: a Blueprint stamps onto the ONE job you are standing
-- in, so reaching five jobs with it costs five job changes. Here you tick them.
--
-- A trigger file is addressed by TWO coordinates -- profiles\<Prof>\triggers\
-- <JOB>.lua -- so the window has two lists and each varies one of them:
--   * Jobs (the main event): other jobs of the profile you are in.
--   * Profiles: the same job entry in this character's other profiles.
-- Neither list can target where the rule already lives; that row is shown, dim
-- and untickable, because "it already has this rule" is the reason.
--
-- gear\rulecopy is the pure core (capture, per-target verdict, receipt); the file
-- ladder is here: re-read at write time (the rows are a snapshot and both Lua
-- states plus a parallel session share this disk), timestamped backup, then
-- safewrite's replace-with-restore, then a read-back verify. TWO refusals guard
-- the destructive half -- a target whose trigger file does not PARSE, and one
-- whose safety backup could not be written -- and both are named in the receipt
-- rather than worked around.
--
-- A destination dlac has NEVER USED is instantiated first (2026-08-06): the
-- default rules and the base sets they target, with the copied rule on top. This
-- window is the only place a player can address a job entry that was never
-- seeded, and it used to write the copied rule alone -- after which the file
-- existed, so every seeder read it as user data and the job never got its
-- Engaged/Resting/Movement/Idle at all.
--
-- Nothing here touches the live job entry, so nothing needs a hot-reload: the
-- copies are already there when the player changes job (or profile).
-- ---------------------------------------------------------------------------
local cpUI = {
    entry = nil, handler = nil, job = nil, profile = nil,
    jobRows = nil, profRows = nil, err = nil,
    marks = { jobs = {}, profiles = {} },       -- kind -> name -> { bool } (imgui buffer)
    -- "Include the set if it isn't there" (Henrik 2026-08-02): a tick in THIS
    -- window, not a Setting -- it belongs to the copy you are about to make, not
    -- to the character. On by default: a rule that lands pointing at a set the
    -- job does not have is a dud, and bringing it is the completion of the intent.
    -- It only ever ADDS a set that is absent; an existing name is never touched.
    withSets = { true },
    status = '', statusErr = false, statusAt = 0,
    _open = false,
};

-- Per-state note, shown beside each row. Every row says what WOULD happen, in the
-- words of the axis it belongs to (a job list and a profile list disagree about
-- what "this one" means, and a wrong-axis note is how a player copies blind).
local CP_NOTE = {
    jobs = {
        create     = 'dlac has never used this job -- it is set up with the default rules first',
        dup        = 'already has an identical rule -- copying adds a second',
        source     = 'the job you are on -- the rule lives here',
        unreadable = 'its trigger file does not parse -- skipped, never overwritten',
    },
    profiles = {
        create     = 'this job is unused there -- it is set up with the default rules first',
        dup        = 'already has an identical rule -- copying adds a second',
        source     = 'this profile -- the rule lives here',
        unreadable = 'its trigger file does not parse -- skipped, never overwritten',
    },
};

local function cpSetStatus(msg, isErr)
    cpUI.status = msg or ''; cpUI.statusErr = (isErr == true); cpUI.statusAt = os.clock();
end

local function cpProfiles()
    local ok, prof = pcall(require, 'dlac\\profiles');
    return (ok and type(prof) == 'table') and prof or nil;
end

-- One profile's <JOB> trigger file -> the edit model. data, err: BOTH nil means
-- "no file yet" (a copy creates it); err set means the file is there and torn.
local function cpReadProfile(prof, profName, job)
    local path = prof.triggersPath(job, profName);
    if path == nil then return nil, 'no path'; end
    local raw, rerr = dsp.readTriggersRaw(path);
    if raw == nil then
        if rerr == 'no file' then return nil, nil; end
        return nil, rerr or 'unreadable';
    end
    return tmodel.fromRaw(raw, dsp.canonEvent), nil;
end

-- Ask every destination on BOTH axes what a copy would do there, filling
-- cpUI.jobRows / cpUI.profRows. true | nil, err (the profile list alone failing
-- is not an error: the job list is the feature, and a listing API that returns
-- nothing must not cost him the window).
local function cpScan(entry)
    local _, abbr = trigFilePath();
    if abbr == nil then return nil, 'not logged in (or the job is unknown)'; end
    cpUI.job = abbr;
    local prof = cpProfiles();
    if prof == nil then return nil, 'profiles module unavailable'; end
    local active = prof.activeName();
    cpUI.profile = active;

    -- Jobs: every job entry of THIS profile, in the game's job order. All 22 are
    -- offered -- a job with no rules yet is exactly the one worth seeding, and its
    -- row says a file will be created.
    local jobs, order = {}, {};
    for i, j in ipairs(prof.JOBS or {}) do
        order[j] = i;
        local t = { name = j, source = (j == abbr) };
        if not t.source then t.data, t.err = cpReadProfile(prof, active, j); end
        jobs[#jobs + 1] = t;
    end
    cpUI.jobRows = rc.rows(entry, jobs, order);

    -- Profiles: the same job entry in this character's other profiles.
    cpUI.profRows = nil;
    local names = prof.listProfiles();
    if names ~= nil then
        local targets = {};
        for _, nm in ipairs(names) do
            -- get_dir mixes files into a listing: only sanitize-clean names are folders
            if prof.sanitizeName(nm) ~= nil then
                local t = { name = nm, source = (nm == active) };
                if not t.source then t.data, t.err = cpReadProfile(prof, nm, abbr); end
                targets[#targets + 1] = t;
            end
        end
        cpUI.profRows = rc.rows(entry, targets);
    end
    return true, nil;
end

-- Open the window for one rule: capture it (detached the moment it is captured),
-- render its canonical text, scan the profiles. Only the write is deferred.
local function cpOpen(handler, rule)
    cpUI.entry, cpUI.handler, cpUI.err = nil, handler, nil;
    cpUI.jobRows, cpUI.profRows = nil, nil;
    cpUI.marks = { jobs = {}, profiles = {} };
    cpUI.status, cpUI.statusErr = '', false;
    cpUI._open = true;
    if not hasRuleCopy then cpUI.err = 'rulecopy module unavailable -- the copy is disabled.'; return; end
    if not hasDispatch or not hasTrigModel then cpUI.err = 'the trigger modules are unavailable.'; return; end
    local entry, eerr = rc.entryFor(handler, rule);
    if entry == nil then cpUI.err = 'this rule cannot be copied: ' .. tostring(eerr); return; end
    cpUI.entry = entry;
    local _, serr = cpScan(entry);
    cpUI.err = serr;
end

-- Bring the sets the rule NAMES into one destination job entry, when they are not
-- already there ("Include the set if it isn't there"). Never overwrites an existing
-- name -- copySetText refuses that outright -- and copies the block VERBATIM, so a
-- hand-written entry shape or comment survives the trip. Returns okCount, failures
-- (each a "SetName -> WHERE (why)" string, so the receipt can name it).
local function cpBringSets(prof, entry, tJob, tProf, srcText, label)
    local names = rc.setNames(entry);
    if #names == 0 then return 0, {}; end
    local sm = nil;
    pcall(function() sm = require('dlac\\gear\\setmanager'); end);
    if type(sm) ~= 'table' or type(sm.copySetText) ~= 'function' then
        return 0, { 'setmanager unavailable -> ' .. label };
    end
    if srcText == nil then
        return 0, { table.concat(names, '/') .. ' -> ' .. label .. ' (this job\'s own sets file could not be read)' };
    end
    local dstPath, frame = nil, nil;
    pcall(function() dstPath = prof.setsPath(tJob, tProf); end);
    pcall(function() frame = prof.frameSetsText(nil); end);   -- the empty sets skeleton
    if dstPath == nil or type(frame) ~= 'string' then
        return 0, { table.concat(names, '/') .. ' -> ' .. label .. ' (no sets path)' };
    end
    local okN, bad = 0, {};
    for _, nm in ipairs(names) do
        local text = readFileText(dstPath);
        local fresh = (text == nil);
        if fresh then text = frame; end                      -- no sets file there yet: start one
        local newText, err = sm.copySetText(srcText, text, nm);
        if newText == nil then
            -- 'already there' is the no-op this option is named for, never a failure.
            if err ~= 'already there' then
                bad[#bad + 1] = nm .. ' -> ' .. label .. ' (' .. tostring(err) .. ')';
            end
        elseif (loadstring or load)(newText) == nil then
            bad[#bad + 1] = nm .. ' -> ' .. label .. ' (the result would not parse -- file untouched)';
        else
            local wrote = false;
            if fresh then
                pcall(function()
                    if prof.storageExists() then prof.ensureStorage(tProf); end
                end);
                wrote = writeFileText(dstPath, newText);
            else
                -- same house rule as the trigger half: a safety copy lands first or
                -- the file is not touched at all.
                local sw = nil;
                pcall(function() sw = require('dlac\\lib\\safewrite'); end);
                local backed = false;
                if type(sw) == 'table' then
                    pcall(function()
                        local root = prof.charRoot();
                        if root == nil then return; end
                        if ashita and ashita.fs and ashita.fs.create_directory then
                            ashita.fs.create_directory(root .. 'backups\\');
                            ashita.fs.create_directory(root .. 'backups\\rule-copy\\');
                        end
                        backed = sw.timestampBackup(root .. 'backups\\rule-copy\\',
                            tProf .. '-' .. tJob .. '-sets-', text) ~= nil;
                    end);
                    if backed then wrote = (sw.replaceLua(dstPath, newText, { origText = text }) == true); end
                end
                if not backed then
                    bad[#bad + 1] = nm .. ' -> ' .. label .. ' (could not write the safety backup -- refused)';
                    wrote = nil;   -- already reported
                end
            end
            if wrote == true and readFileText(dstPath) == newText then okN = okN + 1;
            elseif wrote == false then
                bad[#bad + 1] = nm .. ' -> ' .. label .. ' (could not write ' .. dstPath .. ')';
            end
        end
    end
    return okN, bad;
end

-- The default rules as a model -- what every job entry dlac creates starts with.
-- Read from dispatch's starter TEXT (the one source of truth Setup writes verbatim)
-- and parsed through the same model the tab edits, so the file this produces is
-- byte-identical to seeding the job and then adding the rule by hand.
local function cpStarterData()
    if not hasDispatch or not hasTrigModel then return nil; end
    if type(dsp.starterTriggersRaw) ~= 'function' then return nil; end
    local raw = nil;
    pcall(function() raw = dsp.starterTriggersRaw(); end);
    if type(raw) ~= 'table' then return nil; end
    local data = nil;
    pcall(function() data = tmodel.fromRaw(raw, dsp.canonEvent); end);
    return (type(data) == 'table') and data or nil;
end

-- The other half of instantiating a job entry: the four base sets the default rules
-- target (Idle / Tp_Default / Resting / Movement), EMPTY -- exactly what Setup's
-- seedSetsFile writes, and the reason a freshly created entry does not read
-- [missing] on all four. Never touches an existing file. Returns nil, or a "why"
-- string for the receipt's Sets-NOT-brought clause.
local function cpSeedStarterSets(prof, job, profName, label)
    local why = function(s) return 'the default sets -> ' .. tostring(label or job) .. ' (' .. s .. ')'; end
    local path = nil;
    pcall(function() path = prof.setsPath(job, profName); end);
    if path == nil then return why('no sets path'); end
    if readFileText(path) ~= nil then return nil; end          -- user data: never overwrite
    local text = nil;
    pcall(function() text = prof.frameSetsText(prof.starterDynText); end);
    if type(text) ~= 'string' then return why('profiles has no starter sets text'); end
    if (loadstring or load)(text) == nil then return why('the starter sets text would not parse'); end
    -- Same guard as the trigger half: ensureStorage would ADOPT profName as ACTIVE if
    -- the pointer file were missing, and a copy must never switch profiles.
    pcall(function()
        if prof.storageExists() then prof.ensureStorage(profName); end
    end);
    if not writeFileText(path, text) then return why('could not write ' .. path); end
    return nil;
end

-- Write ONE target profile's <JOB> trigger file with the rule appended.
-- Returns ok, dup, err, created -- `created` meaning the job entry did not exist and
-- this copy INSTANTIATED it (Henrik, 2026-08-06: "just instantiate the whole job if
-- it has not been used by DLAC yet, the moment you try to copy something to it").
-- This is the only door in dlac that can address a job entry that was never seeded,
-- and it used to write the copied rule alone into a brand-new file -- which then
-- looked like user data to every seeder, so the job never got its default rules at
-- all. The rule now lands ON TOP of them, in ONE write.
local function cpCopyOne(prof, entry, job, profName)
    local path = prof.triggersPath(job, profName);
    if path == nil then return false, false, 'no path'; end
    local data, derr = cpReadProfile(prof, profName, job);
    if derr ~= nil then return false, false, derr; end   -- torn file: refused, not overwritten
    local starter, created = nil, false;
    if data == nil then
        starter = cpStarterData();
        -- Refused, not worked around: falling back to an empty entry IS the bug.
        if starter == nil then
            return false, false, 'could not build the default rules for a new job entry (dispatch/triggermodel mismatch?)';
        end
        created = true;
    end
    local dup = rc.holdsIdentical(entry, data);
    local text;
    local sok = pcall(function() text = dsp.serializeTriggers(rc.applyTo(entry, data, starter)); end);
    if not sok or type(text) ~= 'string' then return false, dup, 'serialize failed'; end
    -- The profile may have no triggers\ folder yet. ensureStorage would ADOPT the
    -- named profile as ACTIVE if the pointer file were missing -- a copy must never
    -- switch profiles -- so it is only called where a pointer already exists.
    pcall(function()
        if prof.storageExists() then prof.ensureStorage(profName); end
    end);
    local prev = readFileText(path);
    if prev == nil then
        if not writeFileText(path, text) then return false, dup, 'could not write ' .. path; end
    else
        local sw = nil;
        pcall(function() sw = require('dlac\\lib\\safewrite'); end);
        if type(sw) ~= 'table' then return false, dup, 'safewrite unavailable -- refused to overwrite'; end
        -- The house rule (profiles' deleters): nothing overwrites a player's file
        -- without a safety copy landing FIRST. A backup we could not write means the
        -- profile is skipped and NAMED, never written to. Each level of the backup
        -- path is created in turn (the ensureDirChain convention).
        local backed = false;
        pcall(function()
            local root = prof.charRoot();
            if root == nil then return; end
            if ashita and ashita.fs and ashita.fs.create_directory then
                ashita.fs.create_directory(root .. 'backups\\');
                ashita.fs.create_directory(root .. 'backups\\rule-copy\\');
            end
            backed = sw.timestampBackup(root .. 'backups\\rule-copy\\', profName .. '-' .. job .. '-', prev) ~= nil;
        end);
        if not backed then return false, dup, 'could not write the safety backup -- refused to overwrite'; end
        local wok, werr = sw.replaceLua(path, text, { origText = prev });
        if not wok then return false, dup, tostring(werr); end
    end
    if readFileText(path) ~= text then return false, dup, 'write verify failed'; end
    return true, dup, nil, created;
end

-- Copy into every ticked destination of ONE axis ('jobs' | 'profiles'), then
-- re-scan so the rows show the NEW truth (a destination just written now reads
-- 'dup' -- which is what stops a second click from doubling the rule unnoticed).
local function cpApply(kind)
    local entry, job = cpUI.entry, cpUI.job;
    if entry == nil or job == nil then cpSetStatus('Nothing to copy.', true); return; end
    local prof = cpProfiles();
    if prof == nil then cpSetStatus('profiles module unavailable.', true); return; end
    local rows = (kind == 'jobs') and cpUI.jobRows or cpUI.profRows;
    local marks = cpUI.marks[kind] or {};
    -- The source sets file, read ONCE: every destination copies out of the same
    -- job entry the rule came from.
    local wantSets = (cpUI.withSets[1] == true) and (#rc.setNames(entry) > 0);
    local srcSets = nil;
    if wantSets then
        pcall(function() srcSets = readFileText(prof.setsPath(job, cpUI.profile)); end);
    end
    local results = {};
    for _, row in ipairs(rows or {}) do
        local b = marks[row.name];
        if b ~= nil and b[1] == true and rc.copyable(row.state) then
            -- The axis decides which coordinate the row NAMES; the other is where
            -- we already are. One writer, two axes.
            local tJob  = (kind == 'jobs') and row.name or job;
            local tProf = (kind == 'jobs') and cpUI.profile or row.name;
            local ok, dup, err, created = cpCopyOne(prof, entry, tJob, tProf);
            local res = { name = row.name, ok = ok, dup = dup, err = err, created = created };
            -- Both sets writers report through ONE channel, so the receipt cannot
            -- name one and swallow the other.
            local bad = {};
            -- Finish instantiating a job entry this copy just started: its trigger
            -- file now holds the default rules, which target four base sets that do
            -- not exist yet. Only after the rule landed -- a sets file for a job whose
            -- trigger write we refused is gear for rules that are not there.
            if ok and created then
                local sErr = cpSeedStarterSets(prof, tJob, tProf, row.name);
                if sErr ~= nil then bad[#bad + 1] = sErr; end
            end
            -- Sets follow only a rule that actually LANDED: bringing a set to a job
            -- whose trigger file we just refused to touch would leave the profile
            -- carrying gear for a rule that is not there.
            if ok and wantSets then
                local n, b = cpBringSets(prof, entry, tJob, tProf, srcSets, row.name);
                res.setsOk = n;
                for _, x in ipairs(b or {}) do bad[#bad + 1] = x; end
            end
            if #bad > 0 then res.setsBad = bad; end
            results[#results + 1] = res;
        end
    end
    local where = (kind == 'jobs')
        and string.format('%s rules, profile %s', entry.handler, tostring(cpUI.profile or '?'))
        or  string.format('%s %s', tostring(job), entry.handler);
    cpSetStatus(rc.receipt(results, where));
    local _, serr = cpScan(entry);
    cpUI.err = serr;
    cpUI.marks[kind] = {};
end

-- The tick buffer for one row, created on demand.
local function cpMark(kind, name)
    local m = cpUI.marks[kind];
    if m == nil then m = {}; cpUI.marks[kind] = m; end
    local b = m[name];
    if b == nil then b = { false }; m[name] = b; end
    return b;
end

-- One destination axis: its rows, All / None, and its own Copy button. Self-
-- contained so the two lists cannot get their ticks, counts or receipts crossed --
-- the one bug a shared "copy everything ticked" button would invite.
-- `unit` = the singular noun for this axis ('job' / 'profile'), `empty` = what to
-- say when the axis offers nothing.
local function cpSection(kind, title, unit, empty)
    local rows = (kind == 'jobs') and cpUI.jobRows or cpUI.profRows;
    if title ~= nil then imgui.TextColored(COL_HEADER, title); end
    if rows == nil then
        imgui.TextColored(COL_DIM, esc(empty));
        return;
    end
    local others, picked = 0, {};
    for _, r in ipairs(rows) do if r.state ~= 'source' then others = others + 1; end end
    if others == 0 then imgui.TextColored(COL_DIM, esc(empty)); return; end

    -- A long list scrolls in a capped child (the Blueprints-list pattern) rather
    -- than pushing the Copy button off the bottom of a size-capped popup.
    local notes = CP_NOTE[kind] or {};
    local scroll = (#rows > 12);
    if scroll then imgui.BeginChild('##trgcplist_' .. kind, { -1, 12 * (lineH() + 4) + 8 }, false); end
    for _, r in ipairs(rows) do
        if rc.copyable(r.state) then
            local b = cpMark(kind, r.name);
            imgui.Checkbox(tostring(r.name) .. '##trgcpm_' .. kind .. '_' .. r.name, b);
            if b[1] == true then picked[r.name] = true; end
        else
            imgui.TextColored(COL_DIM, esc('    ' .. r.name));
        end
        local note = notes[r.state];
        if note ~= nil then
            imgui.SameLine(0, 8);
            imgui.TextColored((r.state == 'unreadable') and COL_ERR
                or ((r.state == 'dup') and COL_SCORE or COL_DIM), esc('(' .. note .. ')'));
        end
    end
    if scroll then imgui.EndChild(); end

    if imgui.SmallButton('All ' .. unit .. 's##trgcpall_' .. kind) then
        for _, nm in ipairs(rc.allNames(rows)) do cpMark(kind, nm)[1] = true; end
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Tick every ' .. unit .. ' that does not already have this rule.\nOne already holding it stays unticked -- tick it by hand if you\nreally want a second copy.');
    end
    imgui.SameLine(0, 6);
    if imgui.SmallButton('None##trgcpnone_' .. kind) then
        for _, b in pairs(cpUI.marks[kind] or {}) do b[1] = false; end
    end
    imgui.SameLine(0, 12);

    local n, dups = rc.selection(rows, picked);
    if n > 0 then
        if imgui.Button(string.format('Copy to %d %s%s##trgcpgo_%s', n, unit, (n == 1) and '' or 's', kind), { 0, require('dlac\\ui\\uiscale').px(24) }) then
            cpApply(kind);
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Writes each ticked ' .. unit .. '\'s trigger file (timestamped backup first).\nWhat you are on now is untouched and nothing needs reloading --\nthe rule is simply there when you get there.');
        end
    else
        imgui.TextColored(COL_DIM, 'Tick the ' .. unit .. 's to copy into.');
    end
    if dups > 0 then
        imgui.TextColored(COL_SCORE, string.format('%d ticked %s%s already hold%s an identical rule -- copying adds a second.',
            dups, unit, (dups == 1) and '' or 's', (dups == 1) and 's' or ''));
    end
end

-- The window opens STRAIGHT onto the job ticks. There was a title, a subtitle, the
-- rule's canonical text and an uncommitted-edits banner above them; Henrik, seeing
-- it: "Please remove all the text above the job list, it's bloating." He clicked
-- the button on the rule -- he knows which rule it is and what a job list is for.
-- What survives above the list is the error line, which only exists when something
-- is actually wrong, and what explaining remains lives in HOVERS (the panel-text
-- standard: label the control, explain on hover, never paragraph at the player).
local function renderTrigCopyPopup()
    imgui.SetNextWindowSizeConstraints({ 440, 0 }, { 660, 560 });
    if not imgui.BeginPopup('##dlac_trigcopy') then return; end

    if cpUI.err ~= nil then imgui.TextColored(COL_ERR, esc(tostring(cpUI.err))); end

    cpSection('jobs', nil, 'job', 'No other job to copy to.');
    imgui.Spacing();
    imgui.Separator();
    cpSection('profiles', 'Other profiles (same job)', 'profile',
        'This character has no other profile yet -- create one in the Profiles menu.');

    imgui.Separator();
    imgui.Checkbox('Include the set if it isn\'t there##trgcpsets', cpUI.withSets);
    if imgui.IsItemHovered() then
        imgui.SetTooltip('On: any set this rule names that the destination does not have is copied\n'
            .. 'across with it, exactly as written here -- otherwise the rule lands and\n'
            .. 'equips nothing, reading [missing] there.\n'
            .. 'A set of that name already there is NEVER touched, and the rule\'s Modes\n'
            .. 'and Groups do not travel either way.');
    end
    imgui.SameLine(0, 12);
    if imgui.Button('Close##trgcpclose', { require('dlac\\ui\\uiscale').px(90), require('dlac\\ui\\uiscale').px(24) }) then imgui.CloseCurrentPopup(); end
    if cpUI.status ~= '' then
        imgui.PushTextWrapPos(0.0);
        imgui.TextColored(cpUI.statusErr and COL_ERR or COL_SCORE, esc(cpUI.status));
        imgui.PopTextWrapPos();
    end
    imgui.EndPopup();
end
-- Headless render seams (the renderTrigRuleBox / captureModeToLibrary precedent): the
-- popup BODY only runs while the window is open, so a load test proves nothing about
-- it -- an undefined name in there stays a silent nil global until a player clicks.
-- smoke_ui CP* drives both against a stub imgui, unconfigured (no login, no profiles).
M.renderTrigCopyPopup = renderTrigCopyPopup;
M._cpOpen = cpOpen;

function M.render(job, level)
    if not hasImgui then return; end
    if deps == nil then
        imgui.TextColored(COL_ERR, 'Triggers tab not initialized (gearui deps missing).');
        return;
    end
    if not hasDispatch then
        imgui.TextColored(COL_ERR, 'dispatch module unavailable -- the Triggers tab is disabled.');
        return;
    end
    local path, abbr = trigFilePath();
    if path == nil then
        imgui.TextColored(COL_DIM, 'Log in (with a known job) to edit triggers.');
        return;
    end
    trigLoad(false);
    renderModeDeleteWindow();   -- its own movable window; independent of any section state
    pcall(renderModeLocksWindow);   -- same: the Mode Locks window must survive navigating away
    -- The stamp pre-commit list, same shape and same independence: it must survive the
    -- player navigating away from the Mode library section while deciding.
    pcall(renderModeStampWindow);

    -- Floating Trigger Monitor toggle (engine v55): live modes + the last 5
    -- fired rules. Visibility persists via uiflags; the window itself
    -- remembers where you dragged it (imgui.ini).
    if deps.ui ~= nil then
        local mb = { deps.ui._tgMon == true };
        if imgui.Checkbox('Trigger monitor##tgmon', mb) then
            deps.ui._tgMon = (mb[1] == true);
            deps.ui._flagsDirty = true;
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('A small floating window: your active modes and the last 5 trigger\nrules that fired, newest first -- STREAMED live as they change.\nInvaluable when field-testing: Precast/Midcast land as history lines\nfaster than chat can scroll. Stays up when the main window closes.');
        end
    end

    if trig.data == nil then
        imgui.TextColored(COL_DIM, 'No trigger file for ' .. tostring(abbr) .. ' yet.');
        if trig.err ~= nil and trig.err ~= 'no file' then imgui.TextColored(COL_ERR, esc(tostring(trig.err))); end
        if imgui.Button('Create starter triggers##trginit', { 0, require('dlac\\ui\\uiscale').px(24) }) then
            deps.seedTriggersFile(deps.charBase(), abbr);
            trigLoad(true);
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Writes the classic status rules (Engaged/Resting/Movement/Idle) as a starting point.');
        end
        return;
    end

    -- Engine staleness banner: the LAC-state engine stamps its VERSION into the
    -- modestate mirror. When it lags the addon's copy, every confusing symptom
    -- ("unknown handler section", dead keybinds, missing features) traces here --
    -- say it loudly instead of letting the user chase ghosts.
    if hasDispatch and type(dsp.VERSION) == 'number' then
        local mv = trigModeState()['__version'];
        if type(mv) == 'number' and mv < dsp.VERSION then
            imgui.TextColored(COL_ERR, string.format(
                '[!] the running engine is OUTDATED (stamped v%d; this file is v%d) -- /dl reload.',
                mv, dsp.VERSION));
        elseif mv == nil and trig._modeStateExists == true then
            imgui.TextColored(COL_ERR,
                '[!] the running engine looks OUTDATED (no version stamp) -- /dl reload.');
        end
    end

    -- Disk-drift banner: the trigger file changed UNDER unsaved edits (an
    -- import, another session, a hand edit). A clean tab follows the disk on
    -- its own (trigLoad's content-follow); a dirty one holds and says so here
    -- instead of silently clobbering either side (hard rule 12 energy).
    if trig._drift then
        imgui.TextColored(COL_ERR,
            '[!] The trigger file on disk CHANGED under this tab (import / another session) while you have UNSAVED edits'
            .. ' -- Commit writes YOUR rules over it; Revert discards them and loads the disk version.');
    end

    -- Missing-set banner: rules that would MATCH and then equip NOTHING. The
    -- engine no longer chat-warns about these (inform by printing as little as
    -- possible) -- this red line + the per-row [missing] markers ARE the signal.
    --
    -- SHORT, and it ends in the fix (Henrik 2026-08-02: "the message is way too
    -- long and isn't word wrapped"). The old sentence explained the consequence,
    -- the marker AND the cure, unwrapped, and ran off the panel edge. Now: the
    -- names, then the button that creates them. The why lives in the hover --
    -- panel-text standard, and nobody reads a paragraph they can act on instead.
    do
        local miss = M._missingSetNames(trig.data, allSetNames());
        if #miss > 0 then
            -- Long lists still have to fit one line: name a few, count the rest.
            -- Create takes ALL of them either way -- it is the list, not the label.
            local shown = miss;
            if #miss > 6 then
                shown = {};
                for i = 1, 6 do shown[i] = miss[i]; end
                shown[7] = string.format('+%d more', #miss - 6);
            end
            imgui.TextColored(COL_ERR, string.format('[!] %d set(s) missing: %s',
                #miss, esc(table.concat(shown, ', '))));
            if imgui.IsItemHovered() then
                imgui.SetTooltip('Rules below name these sets, and this profile has none of them --\n'
                    .. 'they match and then equip NOTHING (each one is marked [missing]).\n'
                    .. 'A rule whose conditions are ALREADY covered by another rule pointing\n'
                    .. 'at a set you DO have is not listed: that job is done under another name.');
            end
            imgui.SameLine(0, 10);
            if imgui.SmallButton('Create##trgmkmiss') then
                local made, failed = 0, 0;
                if deps.createEmptySets ~= nil then
                    pcall(function() made, failed = deps.createEmptySets(job, miss); end);
                end
                -- The receipt is short too: which names is answered by the
                -- banner vanishing and the [missing] markers below going out.
                if made > 0 then
                    trigSetStatus(string.format('Created %d empty set%s -- fill them in the Sets tab.%s',
                        made, (made == 1) and '' or 's',
                        (failed > 0) and string.format('  %d FAILED.', failed) or ''), false);
                else
                    trigSetStatus('Could not create the missing set(s) -- make them in the Sets tab.', true);
                end
            end
            if imgui.IsItemHovered() then
                imgui.SetTooltip('Creates EVERY missing set your rules name (all of them, not just the\n'
                    .. 'ones listed) as an empty set in this profile, and commits -- one backup\n'
                    .. 'per set, the same rails as any Sets-tab commit. An empty set is a real\n'
                    .. 'target that changes no gear, so the rules stop being dead ends right\n'
                    .. 'away; fill them in the Sets tab whenever you like.');
            end
        end
    end

    -- Missing-GROUP banner: rules whose `group` condition names a group this job
    -- doesn't define (deleted / renamed / typo'd) -- they match nothing. Parity
    -- with the missing-set banner above (ADR 0009; hard rule 12).
    do
        local gmiss, gseen = {}, {};
        for _, ev in ipairs(TRIG_HANDLERS) do
            for _, r in ipairs(trig.data[ev] or {}) do
                local gv = r.when and r.when.group;
                local refs = (type(gv) == 'table') and gv or ((gv ~= nil) and { gv } or {});
                for _, gnm in ipairs(refs) do
                    gnm = tostring(gnm);
                    if not groupDefined(gnm) and not gseen[string.lower(gnm)] then
                        gseen[string.lower(gnm)] = true; gmiss[#gmiss + 1] = gnm;
                    end
                end
            end
        end
        if #gmiss > 0 then
            table.sort(gmiss);
            imgui.TextColored(COL_ERR, string.format(
                '[!] %d trigger group reference(s) not defined for this job: %s -- those rules match NOTHING (red [missing group] below). Create them in the Groups section.',
                #gmiss, esc(table.concat(gmiss, ', '))));
        end
    end

    -- Missing-MODE banner: the same thing for `mode` (2026-08-05). The marker
    -- alone would only be found by scrolling past every rule -- the group
    -- precedent is a banner AND a marker, and this is the pair, not one of them.
    -- Walks the same shape (the & leg's condition) for the same reason: one
    -- surface, one coverage, so the two banners can never mean different things.
    do
        local mmiss, mseen = {}, {};
        for _, ev in ipairs(TRIG_HANDLERS) do
            for _, r in ipairs(trig.data[ev] or {}) do
                local mv = r.when and r.when.mode;
                local refs = (type(mv) == 'table') and mv or ((mv ~= nil) and { mv } or {});
                for _, mnm in ipairs(refs) do
                    mnm = tostring(mnm);
                    if not modeDefined(mnm) and not mseen[string.lower(mnm)] then
                        mseen[string.lower(mnm)] = true; mmiss[#mmiss + 1] = mnm;
                    end
                end
            end
        end
        if #mmiss > 0 then
            table.sort(mmiss);
            imgui.TextColored(COL_ERR, string.format(
                '[!] %d trigger mode reference(s) not defined for this job: %s -- those rules match NOTHING (red [missing mode] below). Create them in the Modes section.',
                #mmiss, esc(table.concat(mmiss, ', '))));
        end
    end

    -- Controls row: Commit (red when dirty) / Revert / Explain + status.
    local dirty = trig.dirty and ImGuiCol_Button ~= nil;
    if dirty then imgui.PushStyleColor(ImGuiCol_Button, { 0.72, 0.18, 0.18, 1.0 }); end
    if imgui.Button('Commit##trgcommit', { 0, require('dlac\\ui\\uiscale').px(22) }) then trigCommit(); end
    if dirty then imgui.PopStyleColor(1); end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Writes triggers\\' .. tostring(abbr) .. '.lua and hot-reloads the engine -- live immediately, no /lac reload.');
    end
    imgui.SameLine(0, 6);
    if imgui.Button('Revert##trgrevert', { 0, require('dlac\\ui\\uiscale').px(22) }) then trigLoad(true); trigSetStatus('Reverted to the on-disk rules.', false); end
    imgui.SameLine(0, 6);
    if imgui.Button('Explain last action##trgwhy', { 0, require('dlac\\ui\\uiscale').px(22) }) then
        pcall(function() AshitaCore:GetChatManager():QueueCommand(1, '/dl why'); end);
    end
    if imgui.IsItemHovered() then imgui.SetTooltip('Prints which triggers fired for the last actions to the chat log (/dl why).'); end
    -- Auto-expire after 5s so a lingering "Committed -- live now" never reads as a fresh
    -- commit on the next click (otherwise you can't tell the new commit took).
    if trig.status ~= '' and os.clock() - (trig.statusAt or 0) > 5 then trig.status = ''; end
    if trig.status ~= '' then
        imgui.SameLine(0, 10);
        imgui.TextColored(trig.statusErr and COL_ERR or COL_SCORE, esc(trig.status));
    end

    -- Section inventory (counts drive the nav labels).
    local defs = trig.data.Modes or {};
    local modes, mseen = {}, {};
    for nm in pairs(defs) do
        if not mseen[string.lower(nm)] then mseen[string.lower(nm)] = true; modes[#modes + 1] = nm; end
    end
    for _, hh in ipairs(TRIG_HANDLERS) do
        for _, r in ipairs(trig.data[hh] or {}) do
            local m = r.when and r.when.mode;
            if type(m) == 'string' then
                m = m:match('^([^:]+)') or m;                  -- 'Weapon:Melee' -> 'Weapon'
                if not mseen[string.lower(m)] then
                    mseen[string.lower(m)] = true; modes[#modes + 1] = m;
                end
            end
        end
    end
    table.sort(modes);
    local groupCount = 0;
    if type(trig.data.Groups) == 'table' then
        for _ in pairs(trig.data.Groups) do groupCount = groupCount + 1; end
    end
    local warnCount = 0;
    pcall(function()
        local gc = require("dlac\\gear\\gearcheck");
        if type(gc) == 'table' and type(gc.auditCached) == 'function' then
            warnCount = #(gc.auditCached(2) or {});
        end
    end);
    -- Blueprints library count for the nav label (per-character, loaded on demand).
    local bpCount = 0;
    if hasBlueprints then pcall(bpLoad, false); bpCount = bpUI.lib and #bpUI.lib or 0; end

    -- ONE section at a time: a slim nav column picks what fills the big main
    -- area -- no stacked collapsibles, no permanently-scrolling sidebar.
    trig.section = trig.section or 'Modes';
    -- Automations moved to its own MAIN tab (right of Triggers); a stale section
    -- value would fall through to the handler branch below and render an empty
    -- "Automations rules" list.
    if trig.section == 'Automations' then trig.section = 'Modes'; end
    imgui.BeginChild('##trgnav', { require('dlac\\ui\\uiscale').px(148), -1 }, false);
    local function navItem(id, label)
        imgui.PushID('trgnav_' .. id);
        if imgui.Selectable(label, trig.section == id, ImGuiSelectableFlags_None, { 0, require('dlac\\ui\\uiscale').px(19) }) then
            trig.section = id;
        end
        imgui.PopID();
    end
    navItem('Modes', string.format('Modes (%d)', #modes));
    navItem('Groups', string.format('Groups (%d)', groupCount));
    if hasBlueprints then navItem('Blueprints', string.format('Blueprints (%d)', bpCount)); end
    if hasModeLib then
        mlLoad(false);
        navItem('Mode library', string.format('Mode library (%d)', #(mlUI.lib or {})));
    end
    for _, h in ipairs(TRIG_HANDLERS) do
        navItem(h, string.format('%s (%d)', h, #(trig.data[h] or {})));
    end
    navItem('Warnings', string.format('Warnings (%d)', warnCount));
    imgui.EndChild();
    imgui.SameLine(0, 10);

    imgui.BeginChild('##trgmain', { -1, -1 }, false);
    if trig.section == 'Modes' then
        renderModesSection(defs, modes);
    elseif trig.section == 'Groups' then
        M.renderGroups(job, level);
    elseif trig.section == 'Blueprints' then
        M.renderBlueprints(job, level);
    elseif trig.section == 'Mode library' then
        M.renderModeLibrary(job, level);
    elseif trig.section == 'Warnings' then
        pcall(renderGearWarnings, true);
    else
        local h = trig.section;
        local list = trig.data[h] or {};
        local setNames = allSetNames();
        imgui.TextColored(COL_HEADER, h .. ' rules');
        imgui.Spacing();
        -- aligned controls column for THIS section: longest condition line wins
        local colX = 190;
        for _, r in ipairs(list) do
            for _, ln in ipairs(condLines(r.when)) do
                local w = textW(ln.text) + 28;
                -- player-state lines reserve the [on now]/[off now] column, so
                -- the marker can never clip into the set/controls side
                if PSTATE_KEYS[ln.key] ~= nil then w = w + markW(); end
                if w > colX then colX = w; end
            end
            -- Only standalone `|` conditions ride the aligned controls column;
            -- `| case` boxes are full-width below the row and never widen it
            -- (issue #125). Multi-condition entries drop out of caseSplit here.
            for _, s in ipairs((caseSplit(r.whenAny))) do
                local w = textW('| ' .. trigPrettyKey(s.key)
                    .. ((s.val == true) and '' or (' = ' .. tostring(s.val)))) + 28;
                if PSTATE_KEYS[s.key] ~= nil then w = w + markW(); end
                if w > colX then colX = w; end
            end
        end
        local availW = imgui.GetContentRegionAvail();
        if type(availW) == 'number' and colX > availW * 0.55 then colX = availW * 0.55; end
        local removeAt, editAt = nil, nil;
        for i, r in ipairs(list) do
            local act = renderTrigRuleBox(h, i, r, setNames, colX);
            if act == 'remove' then removeAt = i;
            elseif act == 'edit' then editAt = i;
            elseif act == 'blueprint' then bpCapture(h, r);       -- Save as Blueprint (one click)
            elseif act == 'copyto' then cpOpen(h, r); end         -- Copy to other profiles (a window)
        end
        if removeAt ~= nil then
            table.remove(list, removeAt);
            trig.data[h] = list;
            trig.dirty = true;
            trig._prioBuf = {};   -- row ids shifted; rebuild the priority buffers
        end
        if editAt ~= nil then
            -- Pre-load the rule builder with this rule and open it in edit mode.
            local r = list[editAt];
            trig.addFor, trig.editIdx, trig._editEquip, trig._bpEdit = h, editAt, r.equip, nil;
            -- loadCases splits the | leg: single-condition entries stay body
            -- rows, a MULTI-condition entry (AND-within-OR) loads as a `| case`
            -- box instead of flattening to single-key rows -- THE flatten-
            -- corruption fix -- and the cases list loads as boxes (issue #127).
            -- 4th return = a promoted case's split note (empty-body rules).
            trig.addConds, trig.addCases, trig.addBodyOp, trig.addNote = loadCases(r);
            trig.addSet = (type(r.set) == 'table') and r.set[1] or r.set;   -- builder edits ONE set; extras stay on the rule
            trig.addKey[1] = r.key or '';
            trig.addPrio[1] = r.priority or 0;
            trig.addSwap = nil;
            trig._addDef = 1; trig.addValText[1] = ''; trig._addValSel = nil;
            trig._addPlayer = 1; trig._addPet = 1; trig._addRage = 1; trig._addReady = 1; trig.addValNum[1] = 0;
            trig._openAdd = true;
        end
        if imgui.Button('+ Add rule##trgadd_' .. h, { 0, require('dlac\\ui\\uiscale').px(28) }) then
            trig.addKey[1] = '';
            trig.addFor = h; trig.addConds = {}; trig.addCases = {}; trig.addBodyOp = '&'; trig._addDef = 1;
            trig.addNote, trig.addSwap = nil, nil;
            trig.addValText[1] = ''; trig._addValSel = nil; trig.addSet = nil; trig.addPrio[1] = 0;
            trig._addPlayer = 1; trig._addPet = 1; trig._addRage = 1; trig._addReady = 1; trig.addValNum[1] = 0;
            trig.editIdx, trig._editEquip, trig._bpEdit = nil, nil, nil;   -- fresh add, not an edit
            trig._openAdd = true;
        end
    end
    imgui.EndChild();

    if trig._openAdd then imgui.OpenPopup('##dlac_trigadd'); trig._openAdd = false; end
    renderTrigAddPopup();
    if cpUI._open then imgui.OpenPopup('##dlac_trigcopy'); cpUI._open = false; end
    renderTrigCopyPopup();
    if trig._openModePopup then imgui.OpenPopup('##dlac_modeadd'); trig._openModePopup = false; end
    renderModePopup();
end

return M;
