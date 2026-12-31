--[[
    dlac/lockstyleapply.lua -- the LOCKSTYLE EXECUTOR, resident in the ADDON state.

    THE PIVOT (issue #81, PRD #80): lockstyle is becoming 100% addon-resident.
    Apply -- the 0x053 build + inject -- was an Engine accident, not a necessity:
    it went engine-side when it called gFunc.LockStyle, but since v42 the packet
    is BUILT here and injected via AshitaCore, the process-wide SDK available in
    every addon state. Every other input (boxes file, Profiles resolver, Owned-gear
    name->id map, job levels, worn equipment) is addon-native already. This module
    is the executor the GUI Apply button calls DIRECTLY -- no queueCmd, no
    request-file, no command bus. The Engine's own copy of the pure core
    (dispatch._lockstyleFrom / _lockstylePacket) is UNTOUCHED this slice; the two
    are pinned byte-identical by the AG parity tests until the Engine's is deleted
    (phase 2). See docs/design/lockstyle-engine-move.md (superseded) and issue #80.

    Bookkeeping is at the CALL SITE, not here: an addon state never hears its own
    queued commands, and same-state visibility of its OWN injected packets is
    unproven -- so feature/lockstyle.lua arms the zone guard and notes lastBox
    directly when it calls apply(), never off observing its own packet_out.

    Divergences from the Engine's copy, all deliberate (PRD #80):
      * the SILENT job gate is predicted through the Gear Oracle's ONE door
        (oracle.anyJobCanWear) -- the GRD guards forbid a second eligibility home,
        so there is no _lsStyleGate twin here.
      * the weapon-category warning and the freeze-current read come from the
        Addon state's own worn-gear source (oracle.wornItem), never gData
        (the addon's gData shim carries no GetEquipment).
    Player-facing chat lines are preserved VERBATIM from the Engine's apply.
]]--

local M = {};
local hasRecord, record = pcall(require, 'dlac\\gear\\gearrecord');

M.weaponSlots = { 'Main', 'Sub', 'Range' };
function M.weaponType(kind, name)
    if type(kind) ~= 'string' or not hasRecord then return nil; end
    kind = record.canonType(kind);
    if kind == 'Sub' then return record.subTypeFromName(name); end
    for _, v in ipairs(record.TYPES) do if kind == v then return v; end end
end

-- Keep this data separate from set, whose values must all be item names.
function M.copyLooks(src)
    local result = {};
    for _, slot in ipairs(M.weaponSlots) do
        local choices = type(src) == 'table' and src[slot] or nil;
        if type(choices) == 'table' then
            for kind, name in pairs(choices) do
                if type(name) == 'string' and name ~= '' and M.weaponType(kind, name) == kind then
                    result[slot] = result[slot] or {};
                    result[slot][kind] = name;
                end
            end
        end
    end
    return result;
end

local _cfok, _cfmt = pcall(require, 'dlac\\chatfmt');
local print = (_cfok and type(_cfmt) == 'table' and type(_cfmt.print) == 'function') and _cfmt.print or print;
local _gok, gear = pcall(require, 'dlac\\gear');
_gok = _gok and type(gear) == 'table';
local _orok, oracle = pcall(require, 'dlac\\gear\\gearoracle');
_orok = _orok and type(oracle) == 'table';
-- jobgate's live level READER (abbr -> current level); oracle.anyJobCanWear
-- fronts the GATE but not the reader, so jobgate stays required for levels().
local _jgok, jobgate = pcall(require, 'dlac\\gear\\jobgate');
_jgok = _jgok and type(jobgate) == 'table';

-- ---------------------------------------------------------------------------
-- The PURE CORE, relocated from the Engine BYTE-FOR-BYTE (dispatch.lua v42).
-- Do not "improve" it: the AG-suite parity tests pin these against the Engine's
-- surviving copy, and the Engine builds the identical wire today. Change one,
-- change both, or the parity pins fail (until phase 2 deletes the Engine's).
-- ---------------------------------------------------------------------------

-- Visual slots in EquipKind order (server c2s 0x053 reads ItemNo + EquipKind
-- only; container/index are ignored, so no bag scan belongs here).
local LS_KINDS = { { k = 0, s = 'Main' },  { k = 1, s = 'Sub' },  { k = 2, s = 'Range' },
                   { k = 3, s = 'Ammo' },  { k = 4, s = 'Head' }, { k = 5, s = 'Body' },
                   { k = 6, s = 'Hands' }, { k = 7, s = 'Legs' }, { k = 8, s = 'Feet' } };

-- Lockstyle box selection (pure): parsed lockstyles.lua table + optional box
-- number -> (slot->name table, box name, box index), or (nil, why). Explicit n
-- wins; else the file's marked box (active); else 1. Only string values ride.
function M._lockstyleFrom(t, n)
    if type(t) ~= 'table' or type(t.slots) ~= 'table' then return nil, 'no lockstyle sets saved yet'; end
    n = tonumber(n) or tonumber(t.active) or 1;
    local e = t.slots[n];
    if type(e) ~= 'table' or type(e.set) ~= 'table' then return nil, string.format('lockstyle box %d is empty', n); end
    local out, any = {}, false;
    for slot, v in pairs(e.set) do
        if type(v) == 'string' and v ~= '' then out[slot] = v; any = true; end
    end
    if not any and not next(M.copyLooks(e.byType)) then return nil, string.format('lockstyle box %d has no items', n); end
    return out, ((type(e.name) == 'string' and e.name ~= '') and e.name or ('box ' .. n)), n;
end

-- The 0x053 bytes (pure). resolveId(name) -> item id or nil; equippedId(slot) ->
-- the worn item's id (freeze-current for unnamed slots). styleItems PERSIST per
-- slot server-side, so all nine visual slots ride every time: named -> id,
-- 'remove' -> 0 (renders EMPTY), unnamed -> the worn item's id. Returns the
-- packet table plus what happened per slot.
function M._lockstylePacket(set, resolveId, equippedId)
    local pkt = {};
    for i = 1, 136 do pkt[i] = 0; end
    pkt[1] = 0x53; pkt[2] = 0x88;   -- header u16 = id | (size/2) << 9
    pkt[5] = 9;                     -- Count: all visual slots, every time
    pkt[6] = 3;                     -- Mode: Set
    pkt[7] = 1;                     -- Flags (what the client sends)
    local sent, frozen, missing = {}, {}, {};
    for n, e in ipairs(LS_KINDS) do
        local o = 0x08 + (n - 1) * 8;   -- lockstyleitem_t: ItemIndex, EquipKind,
        pkt[o + 2] = e.k;               -- Category, pad, ItemNo u16 -- index and
                                        -- category are ignored server-side
        local nm = (type(set) == 'table') and set[e.s] or nil;
        local id = 0;
        if type(nm) == 'string' and nm ~= '' and nm ~= 'remove' then
            id = tonumber(resolveId ~= nil and resolveId(nm) or nil) or 0;
            if id > 0 then sent[e.s] = nm; else missing[#missing + 1] = nm; end
        elseif nm == nil then
            id = tonumber(equippedId ~= nil and equippedId(e.s) or nil) or 0;
            if id > 0 then frozen[e.s] = id; end
        end
        pkt[o + 5] = id % 256;
        pkt[o + 6] = math.floor(id / 256) % 256;
    end
    return pkt, { sent = sent, frozen = frozen, missing = missing };
end

-- ---------------------------------------------------------------------------
-- Live reads (the addon-native inputs the Engine reached for via gData / gFunc).
-- All injectable through the deps table so the executor is headless-testable.
-- ---------------------------------------------------------------------------

-- Addon equipment-slot index for the oracle's worn read (FFXI order: Main 0 ..
-- Feet 8; ui/gearui.lua EQUIP_SLOTS is the authority). Only the visual slots.
local EQUIP_SLOT = { Main = 0, Sub = 1, Range = 2, Ammo = 3, Head = 4,
                     Body = 5, Hands = 6, Legs = 7, Feet = 8 };

-- name -> item id, via the char's REAL gear.lua reverse map (the boxes' names
-- came from it) with a resource-manager fallback -- IDENTICAL to the Engine's
-- _lsResolvers resolveId, because dlac\gear resolves to the same char file in
-- both states.
local function liveResolveId(name)
    local id = nil;
    pcall(function()
        local rec = _gok and gear.NameToObject and gear.NameToObject[name] or nil;
        if rec ~= nil then id = tonumber(rec.Id); end
    end);
    if id == nil then
        pcall(function()
            local r = AshitaCore:GetResourceManager():GetItemByName(name, 2)
                   or AshitaCore:GetResourceManager():GetItemByName(name, 0);
            if r ~= nil then id = tonumber(r.Id); end
        end);
    end
    return id;
end

-- Worn item in a visual slot, through the Gear Oracle's ONE door (never gData:
-- the addon's shim has no GetEquipment). Returns the { id, rec, ... } record.
local function liveWorn(slot)
    local idx = EQUIP_SLOT[slot];
    if idx == nil or not _orok then return nil; end
    local w = nil;
    pcall(function() w = oracle.wornItem(idx); end);
    return w;
end

-- slot -> the worn item's id (freeze-current for unnamed slots).
local function liveEquippedId(slot)
    local w = liveWorn(slot);
    return w ~= nil and tonumber(w.id) or nil;
end

-- A style piece's weapon category (Type), from the char's gear record.
local function liveRecType(name)
    local rec = _gok and gear.NameToObject and gear.NameToObject[name] or nil;
    return (type(rec) == 'table') and rec.Type or nil;
end

-- The worn item's weapon category (Type) for the same-category warning.
local function liveWornType(slot)
    local w = liveWorn(slot);
    if w and type(w.rec) == 'table' then return M.weaponType(w.rec.Type, w.rec.Name); end
end

-- The character's live job levels (abbr -> current level) for the silent
-- job-gate prediction. nil pre-login -> the caller fails open (no warnings).
local function liveJobLevels()
    return _jgok and jobgate.levels() or nil;
end

-- A style piece's record (Jobs + Level) for the job-gate warning wording.
local function liveRec(name)
    return _gok and gear.NameToObject and gear.NameToObject[name] or nil;
end

-- A type selection overrides only its own slot. A compatible fixed look
-- still works as fallback. Otherwise use the weapon the character is wearing.
local function selection(entry, slot, kind, deps)
    if not kind then return nil; end
    local name = entry.byType[slot][kind];
    local function usable(n)
        if not n or M.weaponType((deps.recType or liveRecType)(n), n) ~= kind then return false; end
        if deps.owned and not deps.owned(n) then return false; end
        local rec = (deps.rec or liveRec)(n);
        local levels = (deps.jobLevels or liveJobLevels)();
        return not (rec and levels and _orok) or oracle.anyJobCanWear(rec, levels);
    end
    if usable(name) then return name; end
    name = entry.set[slot];
    if name == 'remove' or usable(name) then return name; end
end

function M.forWorn(entry, deps)
    deps = deps or {};
    local set, types = {}, {};
    for slot, name in pairs(entry.set) do set[slot] = name; end
    for slot in pairs(entry.byType) do
        local kind = M.weaponType((deps.wornType or liveWornType)(slot));
        types[slot] = kind;
        set[slot] = selection(entry, slot, kind, deps);
    end
    return set, types;
end

-- AXI reads the unused seven entries of a full Set. Other packs get the
-- original packet and follow settled swaps locally. The server independently
-- validates slot, ownership, job and actual weapon skill for every candidate.
local function serverChoices(w, pkt, resolveId)
    local pack = w.deps.server;
    if not pack then
        local ok, packs = pcall(require, 'dlac\\gear\\serverpack');
        if ok and packs.active then pack = packs.active(); end
    end
    if pack ~= 'ascensionxi' then return; end
    local offset = 85;
    for _, slot in ipairs(M.weaponSlots) do
        local limit = offset + (slot == 'Main' and 24 or 14);
        local choices = w.byType[slot];
        if choices then
            local kinds = {};
            for k in pairs(choices) do kinds[#kinds + 1] = k; end
            table.sort(kinds);
            local fixed = w.set[slot];
            if fixed and fixed ~= 'remove' then
                local k = M.weaponType((w.deps.recType or liveRecType)(fixed), fixed);
                if k and not choices[k] then kinds[#kinds + 1] = k; end
            end
            for _, kind in ipairs(kinds) do
                local name = selection(w, slot, kind, w.deps);
                local id = name and name ~= 'remove' and tonumber(resolveId(name));
                if id and id > 0 and id <= 65535 and id % 1 == 0 then
                    pkt[offset], pkt[offset + 1] = id % 256, math.floor(id / 256);
                    offset = offset + 2;
                    if offset == limit then break; end
                end
            end
        end
        offset = limit;
    end
    pkt[8] = 0xA7;
    pkt[81], pkt[82], pkt[83], pkt[84] = string.byte('AXW1', 1, 4);
    w.server = true;
end

-- The 0x053 injection -- the process-wide SDK, from THIS state. Returns ok.
local function liveInject(pkt)
    local ok = pcall(function() AshitaCore:GetPacketManager():AddOutgoingPacket(0x053, pkt); end);
    if ok then   -- counted for /dl sends (feature\sendlog); guarded, never costs the apply
        pcall(function() require('dlac\\feature\\sendlog').note(0x053, 'lockstyle apply'); end);
    end
    return ok;
end

-- ---------------------------------------------------------------------------
-- The executor. apply(boxTable, box, deps) reads the SAVED boxes table (never a
-- working copy -- the caller passes the loaded file's content), builds and
-- INJECTS the 0x053 from this state, predicts the server's silent gates so
-- "nothing changed" has a name, and stamps the sender-side send witness.
-- Returns a result table: { ok, box, name, styled, missing } | { ok = false, why }.
--
-- deps (all optional; live defaults): resolveId / equippedId / jobLevels /
-- wornType / recType / rec / inject / emit -- the seam the headless tests drive.
-- ---------------------------------------------------------------------------
function M.apply(boxTable, box, deps)
    deps = deps or {};
    local emit       = deps.emit       or print;
    local resolveId  = deps.resolveId  or liveResolveId;
    local equippedId = deps.equippedId or liveEquippedId;
    local jobLevels  = deps.jobLevels  or liveJobLevels;
    local wornType   = deps.wornType   or liveWornType;
    local recType    = deps.recType    or liveRecType;
    local recOf      = deps.rec        or liveRec;
    local inject     = deps.inject     or liveInject;

    local set, why, boxN = M._lockstyleFrom(boxTable, box);
    if set == nil then
        emit('[dlac] lockstyle: ' .. tostring(why));
        return { ok = false, why = why };
    end

    local looks = M.copyLooks(boxTable.slots[boxN].byType);
    local watch;
    if next(looks) then
        watch = { byType = looks, set = set, deps = deps, box = boxN };
        set, watch.types = M.forWorn(watch, deps);
        if not next(set) then
            emit('[dlac] lockstyle: no compatible weapon equipped for this box.');
            return { ok = false, why = 'no compatible weapon' };
        end
    end
    local pkt, r = M._lockstylePacket(set, resolveId, equippedId);

    -- Predict the server's SILENT job gate (canEquipItemOnAnyJob) through the
    -- Gear Oracle's one door: a piece no job of yours can wear at level keeps
    -- the OLD style on that slot, with no message from the server at all.
    local lv = jobLevels();
    if lv ~= nil then
        for slot, nm in pairs(r.sent) do
            local rec = recOf(nm);
            if rec ~= nil and _orok and not oracle.anyJobCanWear(rec, lv) then
                emit(string.format('[dlac] lockstyle: %s will KEEP ITS OLD LOOK -- "%s" needs %s Lv%d,'
                    .. ' and no job of yours is there yet (server: one of YOUR jobs must be able to wear it).',
                    slot, nm, table.concat(type(rec.Jobs) == 'table' and rec.Jobs or { '?' }, '/'),
                    tonumber(rec.Level) or 0));
            end
        end
    end

    -- Weapon styles only take over the same category (hasValidStyle); warn when
    -- the style's type visibly disagrees with what is worn (Addon-state reads).
    for _, ws in ipairs({ 'Main', 'Range' }) do
        local nm = r.sent[ws];
        if nm ~= nil then
            local st, et = recType(nm), wornType(ws);
            if st ~= nil and et ~= nil and st ~= et then
                emit(string.format('[dlac] lockstyle: %s style "%s" (%s) will NOT show over your'
                    .. ' equipped %s -- weapon styles need the same category (server rule).',
                    ws, nm, tostring(st), tostring(et)));
            end
        end
    end

    for _, nm in ipairs(r.missing) do
        emit(string.format('[dlac] lockstyle: "%s" did not resolve to an item id -- its slot will show EMPTY.', nm));
    end

    if watch then serverChoices(watch, pkt, resolveId); end
    if not inject(pkt) then
        emit('[dlac] lockstyle: packet send failed.');
        return { ok = false, why = 'packet send failed' };
    end

    local n = 0;
    for _ in pairs(r.sent) do n = n + 1; end
    -- Sender-side send witness: the last REAL apply that reached the SDK this
    -- addon session (the Engine keeps its own M._lsLastSend for its own applies).
    M._lsLastSend = { at = os.clock(), box = boxN, n = n, name = why };
    emit(string.format('[dlac] lockstyle "%s" (box %d) sent -- %d styled slot%s; unnamed slots hold your'
        .. ' current gear\'s look.', tostring(why), boxN, n, n == 1 and '' or 's'));
    if watch then watch.packet = pkt; end
    return { ok = true, box = boxN, name = why, styled = n, missing = r.missing, watch = watch };
end

-- Sender-side witness accessor (parallels the Engine's debug ls readout; the
-- '/dl debug ls' addon-half integration is a later slice).
-- Poll only a box explicitly applied with type choices. Wait for the
-- equipment to settle and keep the original snapshot of unrelated slots,
-- including the armor frozen on Apply. Never turn a transient empty read
-- into a request to hide a weapon.
function M.follow(w, now)
    if now < (w.poll or 0) then return; end
    if w.server then
        -- A fresh zone can have a fresh character entity. Replay the applied
        -- snapshot once, without picking up edits or changing frozen armor.
        if w.resync then
            w.resync = nil;
            local set = M.forWorn(w, w.deps);
            local packet = M._lockstylePacket(set, w.deps.resolveId or liveResolveId, w.deps.equippedId or liveEquippedId);
            for i = 9, 32 do w.packet[i] = packet[i]; end
            if (w.deps.inject or liveInject)(w.packet) then M._lsLastSend = now; end
        end
        return;
    end
    w.poll = now + 0.15;
    local deps, pending, changed = w.deps, {}, false;
    for slot in pairs(w.byType) do
        local k = M.weaponType((deps.wornType or liveWornType)(slot));
        if k and k ~= w.types[slot] then pending[slot] = k; end
        if (w.pending or {})[slot] ~= pending[slot] then changed = true; end
    end
    if changed then w.pending, w.due = pending, now + 0.45; return; end
    if not next(pending) or now < w.due or now < (w.cooldown or 0) then return; end
    local pkt = {};
    for i, v in ipairs(w.packet) do pkt[i] = v; end
    local changes = {};
    for slot, kind in pairs(pending) do
        local name = selection(w, slot, kind, deps);
        local id;
        if name == 'remove' then id = 0;
        elseif name then id = (deps.resolveId or liveResolveId)(name);
        else id = (deps.equippedId or liveEquippedId)(slot); end
        if not id or id < 0 or id >= 65535 or (id == 0 and name ~= 'remove') then return; end
        local i = 13 + EQUIP_SLOT[slot] * 8;
        if id ~= pkt[i] + pkt[i + 1] * 256 then changes[slot] = true; end
        pkt[i], pkt[i + 1] = id % 256, math.floor(id / 256);
    end
    local send = next(changes) ~= nil;
    if send then
        -- The server keeps unaffected slots. Send only changed weapon slots,
        -- in EquipKind order, so a now-empty offhand never gets a stale id.
        local delta = {};
        for i = 1, #pkt do delta[i] = i <= 8 and pkt[i] or 0; end
        delta[5] = 0;
        for _, slot in ipairs(M.weaponSlots) do
            if changes[slot] then
                local src, dst = 8 + EQUIP_SLOT[slot] * 8, 8 + delta[5] * 8;
                for i = 1, 8 do delta[dst + i] = pkt[src + i]; end
                delta[5] = delta[5] + 1;
            end
        end
        w.cooldown = now + 2;
        if not (deps.inject or liveInject)(delta) then return; end
        w.packet = pkt;
    end
    for slot, k in pairs(pending) do w.types[slot] = k; end
    w.pending = nil;
    return send;
end

function M.lastSend() return M._lsLastSend; end

return M;
