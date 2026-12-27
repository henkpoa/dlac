--[[
    dlac/feature/equipengine.lua -- the native equip pipeline, part 2: action
    interception + the equip state machine. feature/native-engine: dlac
    absorbing LuaAshitacast.

    THE TIMING SERVICE (LuaAshitacast packethandlers.lua is the reference --
    this is the part of LAC that was never optional): the client's outgoing
    action packets (0x01A spell/WS/ability/ranged, 0x037 item use) are BLOCKED,
    the precast dispatch fires and its gear goes out FIRST, the action packet
    is re-injected behind it, and the midcast dispatch follows -- so precast
    gear is on when the action leaves and midcast gear lands after. Completion
    timers (cast time, fast cast, snapshot, fixed delays) + the incoming 0x028
    action stream decide when the player is idle again and Default resumes.

    LAYERING: the PURE half (byte readers, chunk parser, the action ROUTE
    table, completion math, 0x028 decode, augment header decode) is offline-
    tested (EQE* in tests\run_tests.lua). The Ashita-facing half (snapshot
    building, packet send/inject, event registration) guards every touch and
    only ACTS when the native-engine flag is on (profiles.nativeMode) -- flag
    off, every hook returns immediately and LuaAshitacast stays the engine.

    THE DISPATCH SEAM: this module does not know about triggers. It calls
    M.onEvent('<Handler>', ctx) at each timing point; the native dispatch
    backend (dispatch.lua, wired separately) evaluates rules and feeds gear
    back through M.equipSet(set) into the per-event buffer; bufferFlush
    resolves ONCE through gear\equipcore and sends. That mirrors LAC's
    ClearBuffer -> Handle* -> ProcessBuffer exactly -- overlays merge in the
    buffer, later writes win per slot.

    ADDING A DISPATCH POINT LATER (the reason this is table-driven): a new
    action category -- or a wholly new signal -- becomes one ACTION_ROUTES row
    (or one explicit M.fireEvent call site), and trigger files can carry the
    new handler name with no pipeline surgery. The handler-name vocabulary
    lives in the trigger files; nothing here enumerates it.

    COEXISTENCE TRIPWIRE: two interceptors on the same client is a feedback
    hazard (both block + re-inject 0x01A). Every packet this module injects is
    fingerprinted; a FOREIGN injected action packet matching a fresh
    fingerprint of ours means another engine (LuaAshitacast) re-emitted it --
    interception disarms for the session and says so, loudly. Foreign injected
    actions that are NOT echoes are treated as new actions, LAC-parity.
]]--

local M = {};

local _eqok, eqc = pcall(require, 'dlac\\gear\\equipcore');
_eqok = _eqok and type(eqc) == 'table';

-- What the equip bags hold, kept between passes and re-read only where an
-- inventory packet says something changed (2026-10-13). Guarded: without it
-- the engine reads the bags live, as it always did.
local _bok, bagidx = pcall(require, 'dlac\\feature\\bagindex');
_bok = _bok and type(bagidx) == 'table';

-- The send counter (/dl sends). Guarded like every other peer require: an
-- absent counter must never cost an equip.
local _slok, slog = pcall(require, 'dlac\\feature\\sendlog');
_slok = _slok and type(slog) == 'table';
local function noteSend(id, why, pass)
    if _slok then slog.note(id, why, pass); end
end

-- The wire-shape override (/dl gearpackets). Required at CALL time and cached
-- on success, not at load: gearpackets sits after modcfg in dlac.lua's list
-- and therefore after this module, so a load-time require would resolve to
-- nothing and silently pin today's shape forever -- the same load-order trap
-- that bare package.loaded lookups fall into.
local _gp = nil;
local function gearpackets()
    if _gp ~= nil then return _gp; end
    local ok, m = pcall(require, 'dlac\\feature\\gearpackets');
    if ok and type(m) == 'table' and type(m.styleFor) == 'function' then _gp = m; end
    return _gp;
end

-- ---------------------------------------------------------------------------
-- settings (LuaAshitacast timing defaults, verbatim)
-- ---------------------------------------------------------------------------

M.SETTINGS = {
    AllowSyncEquip   = true,
    PetskillDelay    = 4.0,
    WeaponskillDelay = 3.0,
    AbilityDelay     = 2.5,
    SpellOffset      = 1.0,
    RangedBase       = 10.0,
    RangedOffset     = 0.5,
    ItemBase         = 8,
    ItemOffset       = 1.0,
    FastCast         = 0,
    Snapshot         = 0,
    EquipBags        = nil,   -- nil = equipcore.DEFAULT_EQUIP_BAGS
};

-- ---------------------------------------------------------------------------
-- pure byte readers (little-endian bitstream, the FFXI packing)
-- ---------------------------------------------------------------------------

-- Bits [bitOff, bitOff+nbits) of a raw byte string, LSB-first within bytes,
-- starting at 0-based byteOff. Mirrors ashita.bits.unpack_be as the game data
-- actually uses it. Returns 0 past the end (short packets read as zeros).
function M.bitsAt(str, byteOff, bitOff, nbits)
    local v, place = 0, 1;
    for i = 0, nbits - 1 do
        local bitpos = bitOff + i;
        local byte = string.byte(str, byteOff + math.floor(bitpos / 8) + 1) or 0;
        local bit = math.floor(byte / (2 ^ (bitpos % 8))) % 2;
        v = v + bit * place;
        place = place * 2;
    end
    return v;
end

function M.u16at(str, byteOff)   -- 0-based offset
    local a = string.byte(str, byteOff + 1) or 0;
    local b = string.byte(str, byteOff + 2) or 0;
    return a + b * 256;
end

function M.u32at(str, byteOff)
    return M.u16at(str, byteOff) + M.u16at(str, byteOff + 2) * 65536;
end

-- An outgoing chunk into its packets: { { id, size, off } ... } (off 0-based).
-- FFXI header u16: id = low 9 bits, size = next 7 bits, in 4-byte units.
function M.parseChunk(str)
    local out, off, n = {}, 0, #str;
    while off < n do
        local w = M.u16at(str, off);
        local id = w % 512;
        local size = (math.floor(w / 512) % 128) * 4;
        if size <= 0 then break; end   -- torn header: stop, never spin
        out[#out + 1] = { id = id, size = size, off = off };
        off = off + size;
    end
    return out;
end

-- ---------------------------------------------------------------------------
-- the action routes -- THE dispatch-point table
-- ---------------------------------------------------------------------------

-- One row per handled outgoing 0x01A category. `pre` fires before the action
-- re-injects (its gear must beat the action out the door), `mid` after.
-- Styles are LAC's, verbatim: Precast/Preshot want one 0x051 ('set'),
-- Midcast/Midshot singles, the rest 'auto'. LAC records no reason for that
-- split and the intuitive one does not survive reading handleAction below --
-- pre, the re-inject and mid are three synchronous calls inside ONE outgoing
-- chunk, so midcast is microseconds behind precast, not a cast-time later.
-- They stay as LAC set them because parity is the contract; /dl gearpackets
-- overrides them all at once so the field can price the difference.
-- A future dispatch point = a new row (or a fireEvent call site elsewhere).
M.ACTION_ROUTES = {
    [0x03] = { type = 'Spell',       pre = 'Precast',     preStyle = 'set',
               mid = 'Midcast',      midStyle = 'single', timing = 'cast' },
    [0x07] = { type = 'Weaponskill', pre = 'Weaponskill', preStyle = 'auto',
               timing = 'fixed',     delayKey = 'WeaponskillDelay' },
    [0x09] = { type = 'Ability',     pre = 'Ability',     preStyle = 'auto',
               timing = 'fixed',     delayKey = 'AbilityDelay' },
    [0x10] = { type = 'Ranged',      pre = 'Preshot',     preStyle = 'set',
               mid = 'Midshot',      midStyle = 'single', timing = 'ranged' },
};

function M.routeOf(category) return M.ACTION_ROUTES[category]; end

-- Action-packet fields (outgoing 0x01A): target index, category, action id.
function M.parseAction(str)
    return {
        target   = M.u16at(str, 0x08),
        category = M.u16at(str, 0x0A),
        actionId = M.u16at(str, 0x0C),
    };
end

-- Item-use packet fields (outgoing 0x037).
function M.parseItemUse(str)
    return {
        target    = M.u16at(str, 0x0C),
        itemIndex = M.bitsAt(str, 0x0E, 0, 8),
        container = M.bitsAt(str, 0x10, 0, 8),
    };
end

-- Completion clock for an action: when Default may resume if no 0x028 says
-- otherwise first. castTime is the resource's raw CastTime (quarter-seconds).
function M.completionOf(route, castTime, settings, now)
    local s = settings or M.SETTINGS;
    if route == nil then return now; end
    if route.timing == 'cast' then
        local base = (castTime or 0) * 0.25;
        base = (base * (100 - (s.FastCast or 0))) / 100;
        return now + base + (s.SpellOffset or 0);
    elseif route.timing == 'ranged' then
        local base = ((s.RangedBase or 0) * (100 - (s.Snapshot or 0))) / 100;
        return now + base + (s.RangedOffset or 0);
    elseif route.timing == 'fixed' then
        return now + (s[route.delayKey] or 0);
    end
    return now;
end

function M.itemCompletionOf(castTime, settings, now)
    local s = settings or M.SETTINGS;
    if castTime ~= nil then
        return now + castTime * 0.25 + (s.ItemOffset or 0);
    end
    return now + (s.ItemBase or 0) + (s.ItemOffset or 0);
end

-- ---------------------------------------------------------------------------
-- incoming 0x028 (action) decode -- action/pet completion + interrupts
-- ---------------------------------------------------------------------------

M.ACTION_COMPLETE_TYPES     = { [2]=true, [3]=true, [4]=true, [5]=true, [6]=true, [14]=true, [15]=true };
M.PET_ACTION_COMPLETE_TYPES = { [4]=true, [11]=true, [13]=true };

-- The fields the state machine consumes. `interrupted` decodes LAC's magic:
-- ranged/magic types 8 and 12 carry param 28787 when the action was cut.
function M.parse0x28(str)
    local userId = M.u32at(str, 0x05);
    local actionType = M.bitsAt(str, 10, 2, 4);
    local interrupted = false;
    if actionType == 8 or actionType == 12 then
        interrupted = (M.bitsAt(str, 10, 6, 16) == 28787);
    end
    return { userId = userId, actionType = actionType, interrupted = interrupted };
end

-- ---------------------------------------------------------------------------
-- augment header decode (pure; the pin fields planSet matches on)
-- ---------------------------------------------------------------------------

M.AUGMENT_PATHS = { [0] = 'A', [1] = 'B', [2] = 'C', [3] = 'D' };

-- Path / Rank / Trial out of an item's Extra bytes (LAC data.GetAugment's
-- header logic; the per-stat Augs strings need the augment resource tables and
-- ride in via M.augmentStringsOf below). nil for unaugmented items.
function M.parseAugmentHeader(extra)
    if type(extra) ~= 'string' or #extra < 2 then return nil; end
    local augType = string.byte(extra, 1);
    if augType ~= 2 and augType ~= 3 then return nil; end
    local augFlag = string.byte(extra, 2);
    local aug = {};
    if (math.floor(augFlag / 0x20) % 2) == 1 then
        -- Delve style
        aug.Type = 'Delve';
        aug.Path = M.AUGMENT_PATHS[M.bitsAt(extra, 0, 16, 2)];
        aug.Rank = M.bitsAt(extra, 0, 18, 4);
        return aug;
    end
    if augFlag == 131 then
        -- Dynamis style
        aug.Type = 'Dynamis';
        aug.Path = M.AUGMENT_PATHS[M.bitsAt(extra, 0, 32, 2)];
        aug.Rank = M.bitsAt(extra, 0, 50, 5);
        return aug;
    end
    if (math.floor(augFlag / 0x08) % 2) == 1 then return nil; end   -- synth shields
    if (math.floor(augFlag / 0x80) % 2) == 1 then return nil; end   -- Evolith
    if (math.floor(augFlag / 0x40) % 2) == 1 then
        -- Magian trial
        aug.Type = 'Magian';
        aug.Trial = M.bitsAt(extra, 0, 80, 15);
        return aug;
    end
    aug.Type = 'Oseem';
    return aug;
end

-- Optional richer decode: the addon's augment module can supply the per-stat
-- strings ('STR+5', ...) an Augment pin matches against. Absent, pins on Augs
-- strings simply never match -- the safe direction (a wrong-augment piece is
-- never equipped by mistake).
M.augmentStringsOf = nil;   -- function(item) -> { 'STR+5', ... } | nil

-- The canonical CatsEyeXI private-augment signature of an Extra byte-string
-- (feature\augments.signature) -- injected by the ADDON state at boot, exactly
-- like augmentStringsOf above (this module must load in the LAC state too,
-- where feature\augments cannot -- ADR 0002's require wall, hence a hook and
-- never a require). It feeds item.augment.Key, the value an entry's AugKey pin
-- exact-matches in equipcore.checkAugments. Absent, augmented items carry no
-- Key and non-'' AugKey pins never match -- the same safe direction.
M.augmentKeyOf = nil;       -- function(extra) -> canonical signature ('' = none)

-- The augment view of one container item's Extra bytes: the LAC-parity header
-- decode (Path/Rank/Trial) PLUS the private-augment signature when the addon
-- state wired the reader. ONE builder for the three snapshot sites (worn view,
-- bag scan, trust stamps) -- a site that forgot the Key would make the worn
-- copy look wrong and re-equip it every dispatch.
local function augmentView(extra)
    local aug = M.parseAugmentHeader(extra);
    if type(M.augmentKeyOf) == 'function' then
        local ok, key = pcall(M.augmentKeyOf, extra);
        if ok and type(key) == 'string' and key ~= '' then
            aug = aug or {};
            aug.Key = key;
        end
    end
    return aug;
end

-- ---------------------------------------------------------------------------
-- state
-- ---------------------------------------------------------------------------

M.state = {
    action     = nil,    -- { Type, Resource, Target, Completion, route }
    spellRequest = nil, -- AXI spell waiting for native start, then for finish or interruption
    rangedRequest = nil, -- request context survives the fallback until native start/cancel
    rangedInFlight = false, -- a finish belongs to the current shot, not its queued successor
    petAction  = nil,    -- pet timing (0x028-driven)
    encumbered = {},     -- [slot]=true (incoming 0x1B bits)
    disabled   = {},     -- [slot]=true (/dl-level slot disable, future surface)
    tripped    = false,  -- coexistence tripwire fired this session
};

local _trust = {};        -- [slot] = { Item = {..}|nil, Timer = clock }  (0.2s window)
local _buffer = {};       -- per-event equip buffer: [slot] = raw entry
local _injectedFP = {};   -- fingerprints of packets WE injected: fp -> clock
local _lastActionFP = nil;-- resend dedup (the client re-sends 0x01A on lag)
local _curEvent = nil;    -- the dispatch point being flushed, for /dl sends' cause column

M.onEvent = nil;          -- the dispatch seam: function(handlerName, ctx)
M.say = nil;              -- chat printer (wired by the command surface)

local function say(s)
    if type(M.say) == 'function' then pcall(M.say, s);
    else pcall(print, '[dlac] ' .. s); end
end

-- Native flag, throttled via profiles (the one authority). Tripwire wins.
-- NEVER arms inside LuaAshitacast's Lua state: dispatch.lua is seeded there
-- and requires this module too -- two armed interceptors (one per state) is
-- exactly the double-engine hazard. The addon state is the only home.
local function nativeOn()
    if M.state.tripped then return false; end
    if rawget(_G, 'gFunc') ~= nil then return false; end   -- LAC state: refuse
    local ok, prof = pcall(require, 'dlac\\profiles');
    if not ok or type(prof) ~= 'table' then return false; end
    local ok2, on = pcall(prof.nativeMode);
    return ok2 and on == true;
end
M.nativeOn = nativeOn;

-- Only AscensionXI uses the spell and ranged queues.
local function axiQueuesOn()
    local ok, pack = pcall(require, 'dlac\\gear\\serverpack');
    return ok and type(pack) == 'table' and type(pack.active) == 'function' and pack.active() == 'ascensionxi';
end

-- ---------------------------------------------------------------------------
-- snapshot building (Ashita-facing)
-- ---------------------------------------------------------------------------

local function equipmentFacts(id, res)
    local ci = require('dlac\\gear\\catalogindex');
    local records = require('dlac\\gear\\gearrecord');
    local _, catalog = ci.flat();
    return records.equipMetadata(catalog[id], res);
end

-- Item id -> the gates planSet reads. Resources and the shipped catalog are
-- immutable for the session, so an id pays GetItemById and the catalog merge
-- once, ever. A nil resource is not remembered.
local _factsById = {};
local function factsOf(id, resMgr)
    local f = _factsById[id];
    if f ~= nil then return f; end
    local res = resMgr:GetItemById(id);
    if res == nil then return nil; end
    local facts = equipmentFacts(id, res);
    f = { Level = facts.Level, Jobs = facts.Jobs, Slots = facts.Slots, ResFlags = facts.ResFlags };
    _factsById[id] = f;
    return f;
end

-- The planSet item for one bag-index entry, built once and kept ON the entry:
-- the index hands out a new entry when its slot changes, so a kept view is
-- never stale, and planSet never mutates its snapshot, so the worn view and
-- the bag scan can share it. Rebuilt if the augment reader was wired after,
-- or if another copy of this module built it (its own facts memo).
local function viewOf(entry, resMgr)
    local v = entry.view;
    if v ~= nil and entry.viewKeyOf == M.augmentKeyOf and entry.viewFacts == _factsById then return v; end
    if entry.Name == nil then return nil; end
    local f = factsOf(entry.Id, resMgr);
    if f == nil then return nil; end
    v = {
        Container = entry.Container, Index = entry.Index, Id = entry.Id,
        Count = entry.Count, Flags = entry.Flags, Name = entry.Name,
        Level = f.Level, Jobs = f.Jobs, Slots = f.Slots, ResFlags = f.ResFlags,
        augment = augmentView(entry.Extra),
    };
    entry.view, entry.viewKeyOf, entry.viewFacts = v, M.augmentKeyOf, _factsById;
    return v;
end

-- The worn view for one slot: the trust window first (packets we just sent
-- outrun the memory view by ~0.2s), then live equipment memory -- WHERE the
-- piece sits is read every time (one call), WHAT sits there comes from the
-- bag index, which already knows.
local function currentEquip(slot, invMgr, resMgr)
    local t = _trust[slot];
    if t ~= nil then
        if os.clock() < t.Timer then return t.Item; end
        _trust[slot] = nil;
    end
    local item = nil;
    pcall(function()
        local eq = invMgr:GetEquippedItem(slot - 1);
        if eq == nil then return; end
        local index = eq.Index % 256;
        if index == 0 then return; end
        local container = math.floor(eq.Index / 256) % 256;
        if _bok then
            local entry = bagidx.entryAt(container, index);
            if entry ~= nil then
                item = viewOf(entry, resMgr);
                return;
            end
            -- Worn from a slot the index holds as empty: a packet it has not
            -- seen applied yet. Read it live below, and have the index look.
            bagidx.touch(container, index);
        end
        local ci = invMgr:GetContainerItem(container, index);
        if ci == nil or ci.Id == 0 or ci.Count == 0 then return; end
        local res = resMgr:GetItemById(ci.Id);
        if res == nil then return; end
        local facts = equipmentFacts(ci.Id, res);
        item = {
            Container = container, Index = index, Id = ci.Id,
            Count = ci.Count, Flags = ci.Flags,
            Name = string.lower(res.Name[1] or ''),
            Level = facts.Level, Jobs = facts.Jobs, Slots = facts.Slots,
            ResFlags = facts.ResFlags,
            augment = augmentView(ci.Extra),
        };
    end);
    return item;
end

-- The worn view for one slot, for OTHER modules (nativedata's GetEquipment):
-- same trust-window-first read the resolver uses.
function M.currentEquipView(slot)
    local item = nil;
    pcall(function()
        local mm = AshitaCore:GetMemoryManager();
        item = currentEquip(slot, mm:GetInventory(), AshitaCore:GetResourceManager());
    end);
    return item;
end

-- The worn half of an equipcore snapshot: job, level and the 16 worn slots
-- (trust window first). This is everything equipcore.planSet reads to decide
-- "already satisfied" -- its items list is only consulted to LOCATE what is
-- not worn yet. nil when live memory cannot be read.
local function wornSnapshot()
    local snap = { job = 0, level = 0, disabled = M.state.disabled,
                   encumbered = M.state.encumbered, equipped = {}, items = {} };
    local ok = pcall(function()
        local mm = AshitaCore:GetMemoryManager();
        local invMgr, resMgr = mm:GetInventory(), AshitaCore:GetResourceManager();
        local player = mm:GetPlayer();
        snap.job = player:GetMainJob();
        if M.SETTINGS.AllowSyncEquip then
            snap.level = player:GetJobLevel(snap.job);
        else
            snap.level = player:GetMainJobLevel();
        end
        for slot = 1, 16 do
            snap.equipped[slot] = currentEquip(slot, invMgr, resMgr);
        end
    end);
    if not ok then return nil; end
    return snap;
end

-- Item id -> lowercased client name, for the fallback walk below (the bag
-- index keeps its own). Resources are immutable for the session, so a walk
-- pays GetItemById -- and the Name table the binding builds on every access
-- -- once per item ID, ever, instead of once per bag slot per walk. A nil
-- resource is NOT remembered: it is asked again on the next walk.
local _nameById = {};
local function itemName(resMgr, id)
    local nm = _nameById[id];
    if nm ~= nil then return nm, nil; end
    local res = resMgr:GetItemById(id);
    if res == nil then return nil, nil; end
    nm = string.lower(res.Name[1] or '');
    _nameById[id] = nm;
    return nm, res;
end

-- The bag half: append every bag item whose name `wantNames` (set of
-- lowercased names) asks for to snap.items, in scan order -- only names the
-- buffer actually asks for are collected, so a cast never pays for the whole
-- inventory. false when memory cannot be read.
--
-- From the bag index (feature\bagindex): a lookup per wanted name, no bag
-- walk -- the index re-reads only the slots inventory packets named. The live
-- walk below is the fallback: no index, or an EquipBags override the index
-- does not scan in.
local function scanBags(snap, wantNames)
    if _bok and M.SETTINGS.EquipBags == nil then
        return pcall(function()
            local resMgr = AshitaCore:GetResourceManager();
            local entries = bagidx.named(wantNames);
            if entries == nil then error('bags unreadable'); end
            for _, entry in ipairs(entries) do
                local v = viewOf(entry, resMgr);
                if v ~= nil then snap.items[#snap.items + 1] = v; end
            end
        end);
    end
    return pcall(function()
        local mm = AshitaCore:GetMemoryManager();
        local invMgr, resMgr = mm:GetInventory(), AshitaCore:GetResourceManager();
        -- Bag availability: LAC gates wardrobes 3+ behind retail account-flag
        -- sig-scans -- checks its own comments say "do not work on topaz".
        -- CatsEye is Topaz-lineage: an unavailable container reports max 0 and
        -- skips itself, so the scan needs no flag reads here. (If a field
        -- round ever shows an equip FROM a locked wardrobe being refused
        -- server-side, that is where an availability gate goes.)
        local bags = M.SETTINGS.EquipBags or (_eqok and eqc.DEFAULT_EQUIP_BAGS) or {};
        for _, container in ipairs(bags) do
            local max = invMgr:GetContainerCountMax(container);
            for index = 1, max do
                local ci = invMgr:GetContainerItem(container, index);
                local id = (ci ~= nil) and ci.Id or 0;
                if id ~= 0 and ci.Count > 0 then
                    local nm, res = itemName(resMgr, id);
                    if nm ~= nil and (wantNames == nil or wantNames[nm]) then
                        res = res or resMgr:GetItemById(id);
                        if res ~= nil then
                            local facts = equipmentFacts(id, res);
                            snap.items[#snap.items + 1] = {
                                Container = container, Index = index, Id = id,
                                Count = ci.Count, Flags = ci.Flags,
                                Name = nm, Level = facts.Level, Jobs = facts.Jobs,
                                Slots = facts.Slots, ResFlags = facts.ResFlags,
                                augment = augmentView(ci.Extra),
                            };
                        end
                    end
                end
            end
        end
    end);
end

-- THE SAFETY NET under the bag index: before a plan goes out on the index's
-- word, every slot it equips FROM is read once more -- a handful of calls,
-- and only when something is sent. A piece that is not where the index put it
-- means a packet the index never saw: the caller re-walks and re-plans, so a
-- missed packet costs one walk, never a wrong piece.
local function planHolds(plan, snap, invMgr)
    if not _bok or invMgr == nil then return true; end
    for _, eq in ipairs(plan.equips) do
        if eq.Index ~= 0 then
            local want = nil;
            for _, it in ipairs(snap.items) do
                if it.Container == eq.Container and it.Index == eq.Index then want = it.Id; break; end
            end
            local ok, holds = pcall(function()
                local ci = invMgr:GetContainerItem(eq.Container, eq.Index);
                return ci ~= nil and want ~= nil and ci.Id == want and (tonumber(ci.Count) or 0) > 0;
            end);
            if not ok or not holds then return false; end
        end
    end
    return true;
end

-- ---------------------------------------------------------------------------
-- packet send + fingerprints
-- ---------------------------------------------------------------------------

local function fingerprint(id, str)
    return tostring(id) .. ':' .. str;
end

-- EVERY packet this engine sends leaves through here, which is why the
-- /dl sends counter hangs off this one function instead of the four call
-- sites. `why` is the cause the CALLER knows (the dispatch point, 'reinject')
-- -- a count alone says how much, the cause says whether it is a flap.
-- `pass` marks a packet that is the PLAYER'S, merely handed back to the wire.
-- Counted on success only: this answers "what went on the wire".
local function injectPacket(id, bytes, why, pass)
    local ok = pcall(function()
        AshitaCore:GetPacketManager():AddOutgoingPacket(id, bytes);
    end);
    if ok then noteSend(id, why, pass); end
    return ok;
end

-- Re-inject a BLOCKED action/item packet (string form -> byte table), leaving
-- a fingerprint so the tripwire can recognize an echo from another engine.
-- Counted as a PASS-THROUGH: the packet is the player's own, blocked only so
-- the gear could land ahead of it, and returned byte-identical -- one in, one
-- out. It is dlac's AddOutgoingPacket call, so the invariant counts it; it is
-- not traffic dlac added, so the readout must not bill dlac for it.
local function reinject(id, str)
    local bytes = {};
    for i = 1, #str do bytes[i] = string.byte(str, i); end
    _injectedFP[fingerprint(id, str)] = os.clock();
    injectPacket(id, bytes, 'passed through (your own action)', true);
end

local function stampTrust(stamps, invMgr)
    local now = os.clock();
    for _, s in ipairs(stamps or {}) do
        local entry = { Timer = now + 0.2, Item = nil };
        -- What was just sent sits where the bag index says (the safety net read
        -- those very slots a moment ago); the live read is the fallback.
        local kept = (_bok and s.Index ~= nil and s.Index > 0)
            and bagidx.entryAt(s.Container, s.Index) or nil;
        if kept ~= nil then
            pcall(function() entry.Item = viewOf(kept, AshitaCore:GetResourceManager()); end);
        elseif s.Index ~= nil and s.Index > 0 then
            pcall(function()
                local ci = invMgr:GetContainerItem(s.Container, s.Index);
                if ci ~= nil and ci.Id ~= 0 then
                    local res = AshitaCore:GetResourceManager():GetItemById(ci.Id);
                    local facts = equipmentFacts(ci.Id, res);
                    entry.Item = {
                        Container = s.Container, Index = s.Index, Id = ci.Id,
                        Count = ci.Count, Flags = ci.Flags,
                        Name = res ~= nil and string.lower(res.Name[1] or '') or '',
                        Level = facts.Level or 0,
                        Jobs = facts.Jobs or 0,
                        Slots = facts.Slots or 0,
                        ResFlags = facts.ResFlags or 0,
                        augment = augmentView(ci.Extra),
                    };
                end
            end);
        end
        _trust[s.Slot + 1] = entry;
    end
end

-- ---------------------------------------------------------------------------
-- the equip buffer (LAC ClearBuffer / EquipItemToBuffer / ProcessBuffer)
-- ---------------------------------------------------------------------------

function M.bufferClear() _buffer = {}; end

-- ONE slot off the body, now, outside any dispatch: the Gear Vault's
-- "Unequip & Store" (2026-09-09). The same 0x050 the conflict-strip sends,
-- through the same injector, so /dl sends bills it to the cause the caller
-- names ('Gear Vault (unequip & store)') instead of hiding it in a raw
-- AddOutgoingPacket somewhere in a pack module. The trust window is stamped
-- empty exactly as a conflict-strip's is, so the engine's own worn view
-- agrees with the wire for the ~0.2s the memory read lags. No claim, no
-- lock, no plan: the next dispatch is free to dress the slot -- which it
-- cannot do with THIS piece once the deposit behind it lands. `equipSlot`
-- is the 0-15 equipment index, `container` the bag the item sits in.
-- Returns true when the packet left.
function M.unequipSlot(equipSlot, container, why)
    if type(equipSlot) ~= 'number' or equipSlot < 0 or equipSlot > 15 then return false; end
    local ok = injectPacket(0x50, eqc.buildUnequip0x50(equipSlot, container or 0),
        tostring(why or 'unequip'));
    if ok then _trust[equipSlot + 1] = { Timer = os.clock() + 0.2, Item = nil }; end
    return ok;
end

-- Headless test seam: a shallow copy of the current buffer (EQE pins the
-- merge semantics through the real equipSet door).
function M._bufferPeek()
    local out = {};
    for k, v in pairs(_buffer) do out[k] = v; end
    return out;
end

-- Merge a set into the current event's buffer. Slot keys are 1..16 or proper
-- case names; later writes win per slot; 'ignore' clears a slot.
function M.equipSet(set)
    if type(set) ~= 'table' or not _eqok then return; end
    for k, v in pairs(set) do
        local slot = (type(k) == 'number') and k or eqc.SLOT_ID[k];
        if slot ~= nil and slot >= 1 and slot <= 16 then
            if type(v) == 'string' and string.lower(v) == 'ignore' then
                _buffer[slot] = nil;
            else
                _buffer[slot] = v;
            end
        end
    end
end

-- Resolve + send the buffered set. One resolution per event, LAC-parity.
function M.bufferFlush(style)
    if not _eqok then return; end
    local buf = _buffer;
    if next(buf) == nil then return; end

    -- prefilter: only names the buffer references get looked up in the bags
    local wantNames = {};
    for _, v in pairs(buf) do
        local e = eqc.normalizeEntry(v);
        if e ~= nil and e.Name ~= 'remove' and e.Name ~= 'displaced' then
            wantNames[e.Name] = true;
        end
    end

    -- WORN FIRST (2026-10-13, the stutter report). A settled Default -- every
    -- outgoing chunk plus the 0.4s tick, ~6 a second -- asks for what is
    -- already on, and planSet's allWorn answer comes from the 16 worn slots
    -- alone (never plain `satisfied`: that is also what an EMPTY item list
    -- says when nothing could be located). Only a pass with something to
    -- move looks in the bags -- and that is the bag index's lookup, not the
    -- walk over every slot of nine bags that every pass used to pay.
    local snap = wornSnapshot();
    if snap == nil then return; end
    local plan = eqc.planSet(buf, snap);
    if plan.allWorn ~= true then
        if not scanBags(snap, wantNames) then return; end
        plan = eqc.planSet(buf, snap);
    end
    M.bufferClear();
    if plan.satisfied then return; end

    local invMgr;
    pcall(function() invMgr = AshitaCore:GetMemoryManager():GetInventory(); end);

    if not planHolds(plan, snap, invMgr) then
        bagidx.invalidateAll();
        snap.items = {};
        if not scanBags(snap, wantNames) then return; end
        plan = eqc.planSet(buf, snap);
        if plan.satisfied then return; end
    end

    -- The cause every send in this flush is stamped with (/dl sends). The
    -- dispatch point alone answers the field question a raw count cannot:
    -- one burst named 'Default' is a re-dress, 'Default' repeating at the
    -- 0.4s tick is a flap.
    local ev = tostring(_curEvent or 'Default');

    for _, c in ipairs(plan.conflicts) do
        injectPacket(0x50, eqc.buildUnequip0x50(c.Slot, c.Container),
            ev .. ' (conflict-strip)');
        _trust[c.Slot + 1] = { Timer = os.clock() + 0.2, Item = nil };
    end

    -- The wire shape, in three steps: the dispatch point ASKS (route styles
    -- below), /dl gearpackets may OVERRIDE, and equipcore decides what 'auto'
    -- means at this many slots. Wrapped because a readout knob must never be
    -- able to cost an equip -- a broken override falls back to LAC parity.
    local wantStyle, threshold = style, nil;
    local gp = gearpackets();
    if gp ~= nil then
        pcall(function()
            wantStyle = gp.styleFor(style);
            threshold = gp.threshold();
        end);
    end
    local chosen = eqc.chooseStyle(#plan.equips, wantStyle, threshold);
    if #plan.equips > 0 then
        if chosen == 'set' then
            injectPacket(0x51, eqc.build0x51(plan.equips),
                string.format('%s (set, %d slot%s)', ev, #plan.equips,
                    (#plan.equips == 1) and '' or 's'));
        else
            for _, eq in ipairs(plan.equips) do
                injectPacket(0x50, eqc.build0x50(eq.Index, eq.Slot, eq.Container),
                    ev .. ' (single slot)');
            end
        end
    end
    if invMgr ~= nil then stampTrust(plan.stamps, invMgr); end
end

-- Fire one dispatch point: clear the buffer, let the backend fill it, flush.
-- This is the call every current AND future dispatch source rides through.
-- Always flushes: unlike LAC's HandleEquipEvent (whose action-in-flight gate
-- guards against stale shim calls), every fireEvent here has a live cause --
-- an action, the Default pump, or a synthesized point like PetAction.
function M.fireEvent(name, style, ctx)
    if type(M.onEvent) ~= 'function' then return; end
    M.bufferClear();
    _curEvent = name;   -- the cause bufferFlush stamps on whatever it sends
    local ok, err = pcall(M.onEvent, name, ctx);
    if not ok then say('native engine: ' .. tostring(name) .. ' handler error: ' .. tostring(err)); end
    M.bufferFlush(style);
    _curEvent = nil;
end

-- ---------------------------------------------------------------------------
-- the action pipeline (outgoing)
-- ---------------------------------------------------------------------------

-- Resource lookup for an action id, guarded (nil headless / unknown).
local function actionResource(route, actionId)
    local res = nil;
    pcall(function()
        local rm = AshitaCore:GetResourceManager();
        if route.type == 'Spell' then
            res = rm:GetSpellById(actionId);
        elseif route.type == 'Ability' then
            res = rm:GetAbilityById(actionId + 0x200);
        elseif route.type == 'Weaponskill' then
            res = rm:GetAbilityById(actionId);
        end
    end);
    return res;
end

-- A queued spell can start after the resource-based fallback has expired.
-- Keep its context separately for a bounded wait behind a job ability.
-- A confirmed cast ends on the player's matching 0x028. Its longer timeout
-- is only a safeguard against losing the result.
local function currentSpell(now)
    local spell = M.state.spellRequest;
    if spell and (now > spell.expires or not axiQueuesOn()) then
        M.state.spellRequest = nil;
        if M.state.action == spell then M.state.action = nil; end
        return nil;
    end
    return spell;
end

local function handleSpellResult(a, data)
    local now = os.clock();
    local spell = currentSpell(now);
    if not spell then return false; end

    -- MagicStart (including interrupts) carries the id in the first
    -- target result. MagicFinish carries it in the command argument.
    local start = a.actionType == 8 and M.bitsAt(data, 0, 213, 17) == spell.spellId;
    local finish = a.actionType == 4 and M.bitsAt(data, 10, 6, 16) == spell.spellId;
    if finish or (start and a.interrupted) then
        M.state.spellRequest = nil;
        if M.state.action == spell then M.state.action = nil; end
        return true;
    end
    if start and not spell.casting then
        spell.casting = true;
        local base = (spell.Resource and spell.Resource.CastTime or 0) * 0.25;
        spell.expires = now + math.max(30, 2 * base + 5);
        spell.Completion = spell.expires;
        if M.state.action ~= spell then
            M.state.action = spell;
            M.fireEvent(spell.route.mid, spell.route.midStyle, spell);
        end
    end
    -- An earlier action can finish while this spell is still queued.
    return M.state.action == spell;
end

-- One blocked 0x01A, as a string. Fires pre -> reinject -> mid.
function M.handleAction(str)
    local a = M.parseAction(str);
    local route = M.routeOf(a.category);
    if route == nil then
        reinject(0x1A, str);   -- not ours to manage: pass it through
        return;
    end
    local now = os.clock();
    local spell = currentSpell(now);
    if spell and spell.casting then
        -- AXI rejects other actions during an active cast. Pass the input
        -- through, but do not replace the gear the spell will land in.
        reinject(0x1A, str);
        return;
    end
    local previous = M.state.action;
    if route.type ~= 'Ability' then M.state.spellRequest = nil; end
    local res = actionResource(route, a.actionId);
    M.state.action = {
        Type = route.type, route = route, Resource = res, Target = a.target,
        Completion = M.completionOf(route, res ~= nil and res.CastTime or nil, M.SETTINGS, now),
    };
    M.state.rangedRequest = axiQueuesOn() and route.type == 'Ranged' and M.state.action or nil;
    M.fireEvent(route.pre, route.preStyle, M.state.action);
    reinject(0x1A, str);
    if route.mid ~= nil then
        M.state.action.Completion = M.completionOf(route, res ~= nil and res.CastTime or nil, M.SETTINGS, os.clock());
        if route.type == 'Spell' and axiQueuesOn() then
            local request = M.state.action;
            request.spellId = a.actionId;
            -- Two seconds of queue time plus a tick and transit. A job
            -- ability ahead gets its own three-second window and animation.
            local behindAbility = previous and previous.Type == 'Ability';
            request.Completion = math.max(request.Completion, now + (behindAbility and 7 or 3));
            request.expires = math.max(request.Completion, now + 12);
            M.state.spellRequest = request;
        end
        M.fireEvent(route.mid, route.midStyle, M.state.action);
    elseif route.type == 'Ability' and spell and previous == spell then
        -- An ability pressed after a queued spell waits behind it. Restore
        -- Midcast now, since Quick Magic can finish on the start tick.
        M.state.action = spell;
        M.fireEvent(spell.route.mid, spell.route.midStyle, spell);
    end
end

-- One blocked 0x037 (item use).
function M.handleItemUse(str)
    local spell = currentSpell(os.clock());
    if spell and spell.casting then
        reinject(0x37, str);
        return;
    end
    M.state.spellRequest = nil;
    M.state.rangedRequest = nil;
    local u = M.parseItemUse(str);
    local now = os.clock();
    local res, castTime = nil, nil;
    pcall(function()
        local ci = AshitaCore:GetMemoryManager():GetInventory()
            :GetContainerItem(u.container, u.itemIndex);
        if ci ~= nil and ci.Id ~= 0 and ci.Count > 0 then
            res = AshitaCore:GetResourceManager():GetItemById(ci.Id);
            if res ~= nil then castTime = res.CastTime; end
        end
    end);
    M.state.action = {
        Type = 'Item', Resource = res, Target = u.target,
        Completion = M.itemCompletionOf(castTime, M.SETTINGS, now),
    };
    M.fireEvent('Item', 'auto', M.state.action);
    reinject(0x37, str);
end

-- The per-chunk pump: expire actions, walk the chunk's packets for actions
-- (resend-deduped), then run Default when idle. Mirrors HandleOutgoingChunk.
function M.handleOutgoingChunk(e)
    local now = os.clock();
    currentSpell(now);
    if M.state.action ~= nil and M.state.action.Completion < now then
        M.state.action = nil;
    end
    if M.state.petAction ~= nil and M.state.petAction.Completion < now then
        M.state.petAction = nil;
    end

    -- prune stale inject fingerprints (tripwire memory, ~2s)
    for fp, at in pairs(_injectedFP) do
        if now - at > 2.0 then _injectedFP[fp] = nil; end
    end

    local chunk = e.chunk_data;
    for _, p in ipairs(M.parseChunk(chunk)) do
        if p.id == 0x1A then
            local body = string.sub(chunk, p.off + 1, p.off + p.size);
            local fp = fingerprint(0x1A, body);
            if fp ~= _lastActionFP then
                _lastActionFP = fp;
                local a = M.parseAction(body);
                if M.routeOf(a.category) ~= nil then
                    M.handleAction(body);
                end
            end
        elseif p.id == 0x37 then
            local body = string.sub(chunk, p.off + 1, p.off + p.size);
            local fp = fingerprint(0x37, body);
            if fp ~= _lastActionFP then
                _lastActionFP = fp;
                M.handleItemUse(body);
            end
        end
    end

    if M.state.action == nil then
        M.fireEvent('Default', 'auto');
    end
end

-- The packet_out event. Blocks handled actions (the chunk pump re-injects),
-- watches for foreign injections (tripwire), runs the pump once per chunk.
function M.handleOutgoing(e)
    if not nativeOn() then return; end

    if e.injected == true then
        if e.id == 0x1A or e.id == 0x37 then
            local body = string.sub(e.data, 1, e.size);
            local fp = fingerprint(e.id, body);
            if _injectedFP[fp] ~= nil then
                _injectedFP[fp] = nil;   -- our own re-injection coming back through
                return;
            end
            -- a foreign injection: another engine echoing us = coexistence trip
            if _lastActionFP == fp then
                M.state.tripped = true;
                say('NATIVE ENGINE DISARMED: another equip engine is re-injecting action packets (LuaAshitacast still loaded?). Unload it (/addon unload luashitacast) and /addon reload dlac.');
                return;
            end
            -- a genuinely new injected action (another addon casting): manage it
            if e.id == 0x1A then
                local a = M.parseAction(body);
                if M.routeOf(a.category) ~= nil then
                    M.handleAction(body);
                    e.blocked = true;
                end
            else
                M.handleItemUse(body);
                e.blocked = true;
            end
        end
        return;
    end

    -- run the chunk pump once per chunk (this packet IS the chunk's head)
    if e.data_raw ~= nil and e.chunk_data_raw ~= nil then
        local head = string.sub(e.chunk_data, 1, e.size);
        if head == string.sub(e.data, 1, e.size) then
            M.handleOutgoingChunk(e);
        end
    end

    -- block what the pump manages; it has already re-injected the keepers
    if e.id == 0x1A then
        local a = M.parseAction(e.data);
        if M.routeOf(a.category) ~= nil then e.blocked = true; end
    elseif e.id == 0x37 then
        e.blocked = true;
    end
end

-- ---------------------------------------------------------------------------
-- incoming (0x028 completion stream, 0x1B encumbrance)
-- ---------------------------------------------------------------------------

-- Pet-action fields out of a 0x028 the PET authored (LAC parity: type 7 =
-- ability/mobskill -- message 43 marks the mobskill -- type 8 = spell).
function M.parse0x28Pet(str)
    return {
        actionId = M.bitsAt(str, 0, 213, 17),
        message  = M.bitsAt(str, 28, 6, 10),
    };
end

-- The server's "You are unable to equip certain weapons or armor." bits: a u32
-- at 0x60 of the job-info packet, one bit per equip slot, LSB = Main. Pure and
-- exported so the tests can drive a wire body through it instead of a packet
-- event. (equipmon reads the same word the same way -- the two agree by
-- construction, which is what makes the cross the floating bar draws from these
-- bits trustworthy.)
function M.readEncumbrance(data)
    for i = 1, 16 do
        M.state.encumbered[i] = (M.bitsAt(data, 0x60, i - 1, 1) == 1);
    end
end

-- One slot's answer, keyed by the 0-BASED equip index the UI's slot table
-- carries (Main = 0). state.encumbered is 1-based because the resolver keys it
-- on the same 1..16 slot ids equipcore uses; the +1 lives here so that
-- off-by-one has exactly one home.
function M.isEncumbered(equipIdx)
    local i = tonumber(equipIdx);
    if i == nil then return false; end
    return M.state.encumbered[i + 1] == true;
end

function M.handleIncoming(e)
    if (e.id == 0x00A or e.id == 0x00B) and axiQueuesOn() then
        M.state.spellRequest = nil;
        M.state.rangedRequest = nil;
        M.state.rangedInFlight = false;
        M.state.action = nil;
    end
    -- 0x01B is handled AHEAD of the engine gate, unlike everything below it.
    -- These bits are a pure READ of server state -- nothing is sent, nothing is
    -- blocked -- and the floating bar's cross draws from them, so they have to
    -- be current whether or not the native engine is armed. A player on the
    -- legacy engine is exactly as encumbered as one on this one, and before
    -- this they simply never saw a bit set.
    if e.id == 0x01B then
        pcall(function() M.readEncumbrance(e.data); end);
        return;
    end
    if not nativeOn() then return; end
    if e.id == 0x028 then
        local a = M.parse0x28(e.data);
        local myId = nil;
        pcall(function()
            myId = AshitaCore:GetMemoryManager():GetParty():GetMemberServerId(0);
        end);
        if myId ~= nil and a.userId == myId then
            if handleSpellResult(a, e.data) then return; end
            local queuedRanged = axiQueuesOn();
            if not queuedRanged then
                M.state.rangedRequest = nil;
                M.state.rangedInFlight = false;
            end
            if queuedRanged and a.actionType == 2 and M.state.rangedInFlight then
                if M.state.rangedRequest == nil then M.state.action = nil; end
                M.state.rangedInFlight = false;
                -- A second /ra may already be queued. Its context must survive
                -- the FIRST shot's result, ready for the next native start.
            elseif M.ACTION_COMPLETE_TYPES[a.actionType] or a.interrupted then
                M.state.action = nil;
                M.state.rangedRequest = nil;
                M.state.rangedInFlight = false;
            elseif queuedRanged and a.actionType == 12 then
                M.state.rangedInFlight = true;
                -- The server may queue /ra behind melee recovery. The request's
                -- fallback can expire before aim starts; restore Midshot using
                -- the native start, without repeating Preshot or sending /ra.
                local request = M.state.rangedRequest;
                if request == nil then return; end
                M.state.rangedRequest = nil;
                M.state.action = request;
                request.Completion = M.completionOf(request.route, nil, M.SETTINGS, os.clock());
                M.fireEvent(request.route.mid, request.route.midStyle, request);
            end
            return;
        end
        -- the pet's stream: track its action for the PetAction dispatch hold
        pcall(function()
            local mm = AshitaCore:GetMemoryManager();
            local myIndex = mm:GetParty():GetMemberTargetIndex(0);
            local petIndex = mm:GetEntity():GetPetTargetIndex(myIndex);
            if petIndex == 0 then return; end
            if a.userId ~= mm:GetEntity():GetServerId(petIndex) then return; end
            if M.PET_ACTION_COMPLETE_TYPES[a.actionType] or a.interrupted then
                M.state.petAction = nil;
                return;
            end
            if a.actionType ~= 7 and a.actionType ~= 8 then return; end
            local p = M.parse0x28Pet(e.data);
            if p.actionId == 0 then return; end
            local now = os.clock();
            local pa = { Id = p.actionId };
            if a.actionType == 7 then
                pa.Completion = now + (M.SETTINGS.PetskillDelay or 4.0);
                if p.message == 43 then
                    pa.Type = 'MobSkill';
                    local nm = AshitaCore:GetResourceManager():GetString('monsters.abilities', p.actionId - 256);
                    -- the resource hands the name back NUL-terminated
                    -- ("Razor Fang\0"): strip it, or no rule matching the
                    -- move by its name ever fires (AXI-139)
                    pa.Name = (type(nm) == 'string') and (nm:gsub('%z+$', '')) or nil;
                    -- a server pack may know a move the client table has no
                    -- real name for (AscensionXI's Defensive Shell is ".")
                    pcall(function()
                        local svc = require('dlac\\gear\\serverpack').service('petMoveNames');
                        local better = svc and svc.nameOf and svc.nameOf(p.actionId, pa.Name) or nil;
                        if type(better) == 'string' and better ~= '' then pa.Name = better; end
                    end);
                    -- ...and what the move does (the readyType condition):
                    -- the client has no such field, so only a pack answers
                    pcall(function()
                        local svc = require('dlac\\gear\\serverpack').service('petMoveTypes');
                        local kind = svc and svc.typeOf and svc.typeOf(p.actionId, pa.Name) or nil;
                        if type(kind) == 'string' and kind ~= '' then pa.MoveType = kind; end
                    end);
                else
                    pa.Type = 'Ability';
                    pa.Resource = AshitaCore:GetResourceManager():GetAbilityById(p.actionId + 512);
                end
            else
                pa.Type = 'Spell';
                pa.Resource = AshitaCore:GetResourceManager():GetSpellById(p.actionId);
                local ct = (pa.Resource ~= nil) and pa.Resource.CastTime or 0;
                pa.Completion = now + ct * 0.25 + (M.SETTINGS.SpellOffset or 1.0);
            end
            M.state.petAction = pa;
            M.fireEvent('PetAction', 'auto', pa);   -- the dispatch point pet rules ride
        end);
    end
end

-- ---------------------------------------------------------------------------
-- registration (no-ops until the native flag is on)
-- ---------------------------------------------------------------------------

pcall(function()
    ashita.events.register('packet_out', 'dlac-equipengine-out', function(e)
        M.handleOutgoing(e);
    end);
    ashita.events.register('packet_in', 'dlac-equipengine-in', function(e)
        M.handleIncoming(e);
    end);
end);

return M;
