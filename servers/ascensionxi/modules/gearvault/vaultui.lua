--[[
    ascensionxi/gearvault/vaultui.lua -- the Gear Vault TAB (slice 2; layout
    reworked to Henrik's field notes, 2026-08-26: "slice the sections
    vertically... adapt to All Equipment look... know the stats").

    Two PANES side by side, splitting VERTICALLY so both scale to hundreds
    of rows: THIS JOB'S LAYOUT on the left, THE VAULT on the right. Both
    panes wear the All Equipment look -- collapsible per-slot sections
    (Main/Range nest their weapon categories), counts on every header,
    search force-opens the tree -- and every row shows Lv + the stat
    summary inline and the STANDARD item hover card (host.services
    .itemTooltip, the same renderer every other gear line uses), so vault
    gear reads like gear, not like a name list.

    Registered on the uihost by this pack module's init: the tab exists
    only where the pack mounts, and shows through the gear-only surface
    default because the gate never hides a label it cannot name (ADR 0037).

    Withdraw (the slice's one write verb) rides each vault row. dlac does
    not know the Gear Vaults' coordinates (server data, deliberately not
    in the pack), so the button is always live and a TOO_FAR refusal says
    in words where to stand.

    Everything is read at CALL time from host.services (the uihost law)
    and every text sink goes through fmt.esc (SetTooltip/TextColored are
    printf -- the imgui geometry law).
]]--

local M = {};

local function try(name)
    local ok, m = pcall(require, name);
    return (ok and type(m) == 'table') and m or nil;
end

local imgui  = try('imgui');
local host   = try('dlac\\ui\\uihost');
local icons  = try('dlac\\ui\\itemicons');
local fmt    = try('dlac\\gear\\gearfmt');
local uistyl = try('dlac\\ui\\uistyle');
local vc     = require('dlac\\servers\\ascensionxi\\modules\\gearvault\\vaultclient');
local counts = require('dlac\\servers\\ascensionxi\\modules\\gearvault\\layoutcounts');
local recon  = try('dlac\\servers\\ascensionxi\\modules\\gearvault\\reconcile');
local usg    = try('dlac\\servers\\ascensionxi\\modules\\gearvault\\usage');
local svm    = try('dlac\\servers\\ascensionxi\\modules\\gearvault\\sharedvault');
local vf     = try('dlac\\servers\\ascensionxi\\modules\\gearvault\\vaultfilters');
local pk     = try('dlac\\ui\\panelkit');

-- Tell the layout engine its inputs changed (a setting, the Bench): it runs
-- a moment later instead of on its quiet beat.
local function kickEngine(why)
    if recon ~= nil and type(recon.kick) == 'function' then pcall(recon.kick, why); end
end

-- CatsEyeXI's old binding still needs percent escapes; keep these at text call sites.
local esc = (fmt ~= nil and type(fmt.esc) == 'function') and fmt.esc or function(s) return (tostring(s or ''):gsub('%%', '%%%%')); end

local function chat(msg)
    local cf = try('dlac\\chatfmt');
    if cf ~= nil and type(cf.print) == 'function' then pcall(cf.print, '[dlac] ' .. tostring(msg));
    else print('[dlac] ' .. tostring(msg)); end
end

-- ---------------------------------------------------------------------------
-- Small readers
-- ---------------------------------------------------------------------------

local function services()
    return (host ~= nil) and host.services or {};
end

-- Item display name: the shared service first (client-spelling), '#id' last.
local function nameOf(id)
    local S = services();
    if type(S.displayName) == 'function' then
        local ok, n = pcall(S.displayName, id);
        if ok and type(n) == 'string' and n ~= '' then return n; end
    end
    return '#' .. tostring(id);
end

local function recOf(id)
    local S = services();
    if type(S.lookupById) == 'function' then
        local ok, r = pcall(S.lookupById, id);
        if ok and type(r) == 'table' then return r; end
    end
    return nil;
end

local ZERO24 = string.rep('\0', 24);

local function isAugmented(identity)
    if type(identity) ~= 'string' or identity == ZERO24 then return false; end
    local ok, text = pcall(function() return require('dlac\\gear\\gearoracle').describeAugments(identity); end);
    return ok and type(text) == 'string' and text ~= '';
end

-- The augments ON a vault instance, readable: the identity blob IS the raw
-- exdata for standard augmented gear (every byte of AugmentStandard is
-- stable -- gear-vault.md §4.6), so the oracle's augment passthrough (the
-- one door, ADR 0013 -- never feature\augments directly) decodes it as it
-- would a bag copy's Extra. nil when the blob carries no decodable augments
-- (a signature-only copy, an exotic exdata kind, headless).
local function augTextOf(identity)
    local txt = nil;
    pcall(function()
        local t = require('dlac\\gear\\gearoracle').describeAugments(identity);
        if type(t) == 'string' and t ~= '' then txt = t; end
    end);
    return txt;
end

-- The standard item card, unconditionally -- callers decide WHAT was hovered
-- (a name, or a whole row). `augText` (a vault copy's decoded augments)
-- rides IN as the record's AugText, so the card prints it gold in its own
-- Aug: seat right under the stats -- never a second tooltip stacked on top
-- (Henrik's screenshot round, 2026-08-26). Falls to a plain name tooltip
-- when the record or the service is missing: a hover must never answer
-- NOTHING.
local function showCard(rec, name, augText)
    local S = services();
    if rec ~= nil and type(S.itemTooltip) == 'function' then
        local r = rec;
        if type(augText) == 'string' and augText ~= '' then
            r = {};
            for k, v in pairs(rec) do r[k] = v; end
            r.AugText = augText;
        end
        local ok = pcall(S.itemTooltip, r);
        if ok then return; end
    end
    pcall(imgui.SetTooltip, esc(name));
end

-- ...and the common shape: the card when the LAST item is hovered.
local function hoverCard(rec, name)
    if not imgui.IsItemHovered() then return; end
    showCard(rec, name);
end

-- Shelf occupancy: used/max over Wardrobes 1-8 (cids 8, 10-16 -- NOT
-- contiguous, 9 is Mog Safe 2). Live client read, cached a beat.
local WARDROBES = { 8, 10, 11, 12, 13, 14, 15, 16 };
local _occ = nil;
local _occAt = 0;
local function shelfOccupancy()
    local now = os.clock();
    if _occ ~= nil and now - _occAt < 2.0 then return _occ; end
    _occAt = now;
    local used, max = 0, 0;
    local ok = pcall(function()
        local inv = AshitaCore:GetMemoryManager():GetInventory();
        for _, cid in ipairs(WARDROBES) do
            local m = inv:GetContainerCountMax(cid) or 0;
            if m > 0 then
                max = max + m;
                used = used + (inv:GetContainerCount(cid) or 0);
            end
        end
    end);
    _occ = ok and { used = used, max = max } or { used = 0, max = 0 };
    return _occ;
end

-- The active job's layout entries for copies in your bags: each keeps a
-- wardrobe slot that stays empty (#230). Empty while the layout on hand is
-- another job's or not read yet.
local function bagHeldNow()
    local lc = vc.layoutCache;
    local cur = vc.currentJob();
    if lc.stamp == nil or lc.job == nil or (cur ~= nil and lc.job ~= cur) then return {}; end
    return counts.bagHeld(lc.entries);
end

local function jobAbbr(id)
    local ok, jg = pcall(require, 'dlac\\gear\\jobgate');
    return (ok and type(jg) == 'table' and type(jg.JOBS) == 'table') and jg.JOBS[id] or nil;
end

-- THE PRESSURE BANNER'S WORDS (henkpoa/dlac#230). A player saw "Mog Wardrobe
-- is full" right under "Wardrobes 1-8: 62/65": three layout entries were for
-- pieces in their bags, and each kept its slot. "Full" now stays for the one
-- case where it is true: no entry is held for a bag copy and the wardrobes
-- show no free slot (or cannot be read). Otherwise the LAYOUT is what is
-- full, and the words name what holds the gap. Pure, so the suite reads it.
--   pr      the reconcile verdict ({ over, waiting, units, capacity, bagHeld })
--   job     the active job's abbreviation, or nil
--   free    wardrobe slots physically free (nil = unknown)
--   name    itemId -> display name
M.BAG_NAMES_MAX = 5;
function M.pressureWords(pr, job, free, name)
    local over, waiting = pr.over or 0, pr.waiting or 0;
    local want = over + waiting;
    local bag = pr.bagHeld or {};
    local function s(n) return (n == 1) and '' or 's'; end
    if #bag == 0 and (free == nil or free <= 0) then
        return string.format('Mog Wardrobe is full: %d equipment piece%s cannot fit in.', want, s(want));
    end
    local whose = (job ~= nil) and ('Your ' .. job .. ' layout') or 'This job\'s layout';
    local units, cap = pr.units or 0, pr.capacity or 0;
    local out = {};
    if over > 0 then
        out[#out + 1] = string.format('%s holds %d pieces for %d wardrobe slots.', whose, units, cap);
    elseif units >= cap then
        out[#out + 1] = string.format('%s fills all %d wardrobe slots.', whose, cap);
    else
        out[#out + 1] = string.format('%s fills %d of your %d wardrobe slots.', whose, units, cap);
    end
    if #bag > 0 then
        local names = {};
        for i = 1, math.min(#bag, M.BAG_NAMES_MAX) do
            names[i] = name(bag[i].itemId) .. ((bag[i].location == 17) and ' (Recycle Bin)' or '');
        end
        local list = table.concat(names, ', ');
        if #bag > M.BAG_NAMES_MAX then list = list .. string.format(' and %d more', #bag - M.BAG_NAMES_MAX); end
        out[#out + 1] = string.format('%d slot%s %s kept for gear in your bags: %s.',
            #bag, s(#bag), (#bag == 1) and 'is' or 'are', list);
    end
    if over > 0 then
        out[#out + 1] = (#bag > 0)
            and string.format('Remove %d of those or other pieces from the layout to make it fit.', over)
            or string.format('Remove %d piece%s from the layout to make it fit.', over, s(over));
        if waiting > 0 then
            out[#out + 1] = string.format('%d more from your sets %s waiting for room.',
                waiting, (waiting == 1) and 'is' or 'are');
        end
    else
        out[#out + 1] = string.format('Remove %s from the layout to make room for %d more from your sets.',
            (#bag > 0) and 'those or other pieces' or 'pieces', waiting);
    end
    return table.concat(out, ' ');
end

-- ---------------------------------------------------------------------------
-- Withdraw feedback -- one remembered line under the panes, plus chat (the
-- field is where withdraws happen to fail, and the tab may be closed by then).
-- ---------------------------------------------------------------------------
local _lastMsg = nil;      -- { text, err = bool }

local WITHDRAW_WORDS = {
    [1] = 'partly withdrawn -- your bags filled up',
    [2] = 'nothing to withdraw',
    [4] = 'that item is busy',
    [5] = 'the vault no longer holds that -- re-syncing',
    [6] = 'your bags are full -- nothing withdrawn',
    [7] = 'you already hold that RARE item',
    [8] = 'the server is busy -- try again',
    [9] = 'the vault store errored -- nothing moved',
};

local ERR_WORDS = {
    too_far     = 'stand at a Gear Vault to withdraw',
    busy        = 'the server is busy -- try again',
    unavailable = 'the vault is unavailable right now',
    not_attuned = 'finish The Deeper Room first -- the vault does not know you yet',
    timeout     = 'no answer -- outcome unknown, re-syncing the mirror',
    malformed   = 'the reply did not parse -- please report this',
};

local function noteResult(text, isErr)
    _lastMsg = { text = text, err = (isErr == true) };
    chat('gear vault: ' .. text);
end

-- The Shared Vault's results land on the same line, named as its own.
if svm ~= nil then
    svm._note = function(text, isErr)
        _lastMsg = { text = text, err = (isErr == true) };
        chat('shared vault: ' .. text);
    end;
end

-- One queued layout edit from a tab button. `okText` is the success line;
-- the refusal vocabulary is shared. Every accepted edit re-asks the layout
-- so the pane catches up.
local LAYOUT_CODE_WORDS = {
    [17] = 'that copy no longer exists -- sync the layout',
    [18] = 'store that copy in the vault first',
    [19] = 'that copy is already in this job\'s layout',
    [12] = 'edits to your ACTIVE job\'s layout need a city (or your Mog House)',
    [15] = 'that entry is no longer in the layout -- re-syncing the view',
    [13] = 'the server did not recognise that item',
    [9]  = 'the vault store errored -- nothing changed',
};

-- YOUR EDITS SHOW AT ONCE (Henrik, 2026-09-30: "can dlac assume happy cases
-- more"). A click on Add / Remove / Pin paints its result in the layout pane
-- the moment it is queued -- an add as a dim "adding..." row, a remove as a
-- row that is simply gone, a pin as the new pin -- and the server's answer
-- only confirms it. A refusal takes the overlay back and says why. An
-- accepted edit's overlay stays until a layout read NEWER than its answer
-- shows the real row, so the pane never flickers back in between.
M._overlay = {};         -- entryKey -> { verb, e, ackStamp = layout stamp at the answer | nil }
local _overlayGen = 0;
local function overlaySet(key, v)
    M._overlay[key] = v;
    _overlayGen = _overlayGen + 1;
end
local function overlayPrune()
    local lc = vc.layoutCache;
    local job = vc.currentJob();
    for key, o in pairs(M._overlay) do
        if (o.e.job ~= nil and job ~= nil and o.e.job ~= job)
            or (o.ackStamp ~= nil and lc.fresh and lc.stamp ~= nil and lc.stamp ~= o.ackStamp) then
            overlaySet(key, nil);
        end
    end
end
function M.overlayOf(key) return M._overlay[key]; end

local function layoutEdit(e, okText)
    e.reason = e.reason or 'manual-layout';
    if (e.job or 0) == 0 then e.job = vc.currentJob() or vc.layoutCache.job or 0; end
    local key = vc.entryKey(e);
    local mine = (e.job == vc.currentJob())
        and (e.verb == vc.verb.ADD or e.verb == vc.verb.REMOVE or e.verb == vc.verb.PIN);
    if mine then
        local copy = {};
        for k, v in pairs(e) do copy[k] = v; end
        overlaySet(key, { verb = e.verb, e = copy });
    end
    local queued = vc.requestLayoutSet(e, function(code, err)
        if code == vc.code.OK or code == vc.code.PARTIAL then
            if mine and M._overlay[key] ~= nil then
                M._overlay[key].ackStamp = vc.layoutCache.stamp or 0;
                _overlayGen = _overlayGen + 1;
            end
            noteResult(code == vc.code.PARTIAL and (okText .. ' (partly applied; refreshing)') or okText, false);
            vc.requestLayout(0);
        elseif code ~= nil then
            overlaySet(key, nil);
            noteResult(LAYOUT_CODE_WORDS[code] or ('layout edit refused (code ' .. tostring(code) .. ')'), true);
            if code == vc.code.NOT_IN_LAYOUT then vc.requestLayout(0); end
        else
            overlaySet(key, nil);
            noteResult(ERR_WORDS[err] or ('layout edit failed (' .. tostring(err) .. ')'), true);
        end
    end);
    if not queued then
        if mine then overlaySet(key, nil); end
        noteResult('could not queue the layout edit (client dormant)', true);
    end
end

-- The pinned-remove confirmation: first click arms, second click within the
-- window sends. Keyed on the entry so two rows can never confirm each other.
local _confirm = nil;     -- { key, at }
local function confirmArmed(key)
    return _confirm ~= nil and _confirm.key == key and (os.clock() - _confirm.at) < 5.0;
end

local function withdrawRow(row)
    local nm = nameOf(row.itemId);
    local okQueued = vc.requestWithdraw({ { rowId = row.rowId, qty = row.qty } }, function(acks, err)
        if acks == nil then
            noteResult(ERR_WORDS[err] or ('withdraw failed (' .. tostring(err) .. ')'), true);
            return;
        end
        local a = acks[1];
        if a == nil then return; end
        if a.moved > 0 and (a.code == 0 or a.code == vc.code.PARTIAL) then
            local tail = (a.code == vc.code.PARTIAL) and ('  (' .. WITHDRAW_WORDS[1] .. ')') or '';
            noteResult('withdrew ' .. nm .. ((a.moved > 1) and (' x' .. a.moved) or '') .. tail,
                       a.code ~= 0);
        else
            noteResult(nm .. ': ' .. (WITHDRAW_WORDS[a.code] or ('refused (code ' .. tostring(a.code) .. ')')), true);
        end
    end);
    if not okQueued then
        noteResult('could not queue the withdraw (client dormant or busy)', true);
    end
end

-- The vault copy `e`, requested and pinned in the layout of every job that
-- `wanted(job)` accepts. Every job's request is remembered in the usage file.
-- The active job's waits there for the layout engine, which knows when the
-- server takes an edit to it, and every other job's is sent now. Returns the
-- fresh vault row and how many layouts were asked, or nil after a refusal note
-- that names `where`.
local function addToLayouts(e, wanted, where, why)
    if not vc.instanceMode() or (e.instanceId or 0) == 0 or not usg then
        noteResult('refresh the vault before adding this copy to ' .. where, true);
        return nil;
    end
    local fresh;
    if vc.mirror.fresh then
        for _, row in ipairs(vc.mirror.rows or {}) do
            if row.instanceId == e.instanceId then fresh = row; break; end
        end
    end
    if not fresh then
        noteResult('refresh the vault before adding this copy to ' .. where, true);
        return nil;
    end
    e = fresh;
    local jobs = {};
    for job = 1, 22 do
        if wanted(job) then jobs[#jobs + 1] = job; end
    end
    usg.load();
    for _, job in ipairs(jobs) do usg.queueManual(job, e); end
    if not usg.save() then
        noteResult('could not save the pending layout additions', true);
        return nil;
    end
    usg.unexclude(usg.keyOf(e.itemId, nil));
    for _, job in ipairs(jobs) do
        if job ~= vc.currentJob() then
            local target = job;
            vc.requestLayoutSet({ job = target, verb = vc.verb.ADD, itemId = e.itemId,
                instanceId = e.instanceId, identity = e.identity, count = 1, pinned = true }, function(code)
                if code == vc.code.ALREADY_BOUND then
                    vc.requestLayoutSet({ job = target, verb = vc.verb.PIN, itemId = e.itemId,
                        instanceId = e.instanceId, identity = e.identity, pinned = true }, function(pinCode)
                        if pinCode == vc.code.OK then usg.clearManual(target, e); end
                    end);
                elseif code == vc.code.OK then usg.clearManual(target, e); end
            end);
        end
    end
    kickEngine(why);
    return e, #jobs;
end

function M.addToAllLayouts(e)
    local row = addToLayouts(e, function() return true; end, 'all layouts', 'manual-all-layouts');
    if row == nil then return; end
    noteResult(nameOf(row.itemId) .. ' requested and pinned for all MW layouts; full layouts wait for room');
end

-- The jobs whose layouts `addToUsableLayouts` fills, as ids, or nil when the
-- piece's record names none.
function M.usableJobIds(itemId)
    return (vf ~= nil) and vf.jobIdsThatWear(recOf(itemId)) or nil;
end

-- AXI-258: "Scale mail is usable on 10 jobs. I want to add it to all of those
-- profiles". The all-layouts action, for those jobs only. A job's level is not
-- asked: it grows into the piece. A piece whose jobs are unknown is refused,
-- never sent to every layout.
function M.addToUsableLayouts(e)
    local ids = M.usableJobIds(e.itemId);
    if ids == nil then
        return noteResult(nameOf(e.itemId) .. ': dlac does not know which jobs can use it, so nothing was added', true);
    end
    local usable = {};
    for _, id in ipairs(ids) do usable[id] = true; end
    local row, n = addToLayouts(e, function(job) return usable[job] == true; end,
        'the layouts of the jobs that can use it', 'manual-usable-layouts');
    if row == nil then return; end
    noteResult(string.format('%s requested and pinned for %d MW layout%s (every job that can use it). Full layouts wait for room',
        nameOf(row.itemId), n, (n == 1) and '' or 's'));
end

-- ---------------------------------------------------------------------------
-- Grouping -- the All Equipment shape: rows bucketed by the record's Slot
-- (Main/Range nest their weapon Category), unknown ids under 'Other'. Views
-- are rebuilt only when their source stamp moves.
-- ---------------------------------------------------------------------------
local function bucket(grouped, rec, entry)
    local slot = (rec ~= nil and rec.Slot) or 'Other';
    if slot == 'Main' or slot == 'Range' then
        grouped[slot] = grouped[slot] or { _cats = {} };
        local cat = (rec ~= nil and rec.Category) or '?';
        grouped[slot]._cats[cat] = grouped[slot]._cats[cat] or {};
        table.insert(grouped[slot]._cats[cat], entry);
    else
        grouped[slot] = grouped[slot] or {};
        table.insert(grouped[slot], entry);
    end
end

local function byLevel(a, b)
    local al = (a.rec and a.rec.Level) or 0;
    local bl = (b.rec and b.rec.Level) or 0;
    if al ~= bl then return al > bl; end
    if a.name == b.name then return (a.sortKey or 0) < (b.sortKey or 0); end
    return a.name < b.name;
end

local function sortGroups(grouped)
    for _, data in pairs(grouped) do
        if data._cats ~= nil then
            for _, list in pairs(data._cats) do table.sort(list, byLevel); end
        else
            table.sort(data, byLevel);
        end
    end
end

-- The vault browser's view: mirror rows enriched with rec/name.
local _vView, _vStamp = nil, nil;
local function vaultView()
    if _vView ~= nil and _vStamp == vc.mirror.stamp then return _vView; end
    _vStamp = vc.mirror.stamp;
    local grouped, total = {}, 0;
    for _, r in ipairs(vc.mirror.rows) do
        local rec = recOf(r.itemId);
        total = total + 1;
        bucket(grouped, rec, {
            rowId = r.rowId, itemId = r.itemId, qty = r.qty, identity = r.identity, instanceId = r.instanceId,
            rec = rec, name = nameOf(r.itemId), sortKey = r.rowId,
        });
    end
    sortGroups(grouped);
    _vView = { grouped = grouped, total = total };
    return _vView;
end

-- The Shared Vault's view: the shelf's rows the same way, each with who
-- shared it. Rebuilt when the shelf or the member list is read again.
local _sView, _sStamp, _sMembers = nil, nil, nil;
local function shelfView()
    local sh = vc.shelf or {};
    if _sView ~= nil and _sStamp == sh.stamp and _sMembers == sh.membersStamp then return _sView; end
    _sStamp, _sMembers = sh.stamp, sh.membersStamp;
    local grouped, total = {}, 0;
    for _, r in ipairs(sh.rows or {}) do
        local rec = recOf(r.itemId);
        total = total + 1;
        bucket(grouped, rec, {
            rowId = r.rowId, itemId = r.itemId, qty = 1, identity = r.identity, instanceId = r.instanceId,
            sharer = svm ~= nil and svm.sharerName(r.sharedBy) or nil,
            rec = rec, name = nameOf(r.itemId), sortKey = r.rowId,
        });
    end
    sortGroups(grouped);
    _sView = { grouped = grouped, total = total };
    return _sView;
end

-- The layout pane's view: layout entries enriched the same way, with YOUR
-- queued edits laid over them (see layoutEdit): a pending remove hides its
-- row, a pending pin shows the new pin, a pending add shows a dim row.
local _lView, _lStamp, _lGen = nil, nil, nil;
local function layoutView()
    overlayPrune();
    if _lView ~= nil and _lStamp == vc.layoutCache.stamp and _lGen == _overlayGen then return _lView; end
    _lStamp, _lGen = vc.layoutCache.stamp, _overlayGen;
    local job = vc.layoutCache.job;
    local grouped, total, seen = {}, 0, {};
    for _, e in ipairs(vc.layoutCache.entries or {}) do
        if e.kind ~= 2 then
            local key = vc.entryKey(e);
            seen[key] = true;
            local o = M._overlay[key];
            if o ~= nil and o.e.job ~= job then o = nil; end
            if not (o ~= nil and o.verb == vc.verb.REMOVE) then
                local pinned = e.pinned;
                if o ~= nil and o.verb == vc.verb.PIN then pinned = (o.e.pinned == true); end
                local rec = recOf(e.itemId);
                total = total + 1;
                bucket(grouped, rec, {
                    itemId = e.itemId, count = e.count, hint = e.hint, pinned = pinned,
                    identity = e.identity, instanceId = e.instanceId, ordinal = e.ordinal, kind = e.kind, state = e.state,
                    location = e.location, slot = e.slot,
                    rec = rec, name = nameOf(e.itemId), sortKey = e.ordinal,
                    pendingPin = (o ~= nil and o.verb == vc.verb.PIN) or nil,
                });
            end
        end
    end
    for key, o in pairs(M._overlay) do
        if o.verb == vc.verb.ADD and o.e.job == job and not seen[key] then
            local rec = recOf(o.e.itemId);
            total = total + 1;
            bucket(grouped, rec, {
                itemId = o.e.itemId, count = o.e.count or 1, pinned = (o.e.pinned == true),
                identity = o.e.identity, instanceId = o.e.instanceId, kind = 0, state = 0,
                rec = rec, name = nameOf(o.e.itemId), sortKey = 1000000 + (o.e.itemId or 0),
                pendingAdd = true,
            });
        end
    end
    sortGroups(grouped);
    _lView = { grouped = grouped, total = total };
    return _lView;
end

-- ---------------------------------------------------------------------------
-- Row + tree renderers (the All Equipment look)
-- ---------------------------------------------------------------------------

-- One gear piece = ONE row (Henrik's ruling, 2026-08-26: "stats are mostly
-- relevant when building the sets anyway, we want a quick overview"): icon +
-- name + Lv + the caller's tags, with the two action buttons in FIXED
-- COLUMNS against the right edge so every row's buttons line up. The stats
-- live in the hover card. The whole row -- buttons included -- highlights
-- as one (a full-width Selectable underneath, lit from LAST frame's hot row
-- so a button hover keeps it glowing -- the one-frame lag no eye can see),
-- and hovering anywhere on it shows the standard item card; the buttons
-- keep their own tooltips.
--
-- deco = { key = unique row id, tags = fn() inline after the name,
--          buttons = fn(hot, b1, b2) -- draws at the columns, calls hot()
--          after any hovered button,
--          b1w = optional first-column width (default 84 -- the vault pane
--          widens it for its Add to Mog Wardrobe button) }.
-- Overlay mechanics: remember Y, lay the Selectable, rewind, draw content
-- over it, then normalize Y.
local _hotKey, _hotNext = nil, nil;
local _openLayoutMenu, _layoutMenu = nil, nil;
local _openVaultMenu, _vaultMenu = nil, nil;
local function renderRow(e, level, COL, deco)
    deco = deco or {};
    local rowH = 19;
    local w = 420;
    pcall(function()
        local ww = imgui.GetWindowWidth();
        if type(ww) == 'number' and ww > 200 then w = ww; end
    end);
    local b2 = w - 84;          -- second button column (Withdraw / Remove)
    local b1 = b2 - (deco.b1w or 84);   -- first button column (Pin, or the vault
                                        -- pane's wider Add to Mog Wardrobe)

    local y0 = imgui.GetCursorPosY();
    pcall(function() imgui.SetNextItemAllowOverlap(); end);
    imgui.Selectable('##gvrow' .. tostring(deco.key or e.name), _hotKey ~= nil and _hotKey == deco.key,
        ImGuiSelectableFlags_None or 0, { math.max(60, w - 24), rowH });
    local rowHovered = imgui.IsItemHovered();
    if rowHovered and deco.context and imgui.IsMouseClicked(1) then
        if deco.context == 'vault' then _openVaultMenu = e; else _openLayoutMenu = e; end
    end
    imgui.SetCursorPosY(y0);

    if icons ~= nil and type(icons.renderIcon) == 'function' then
        pcall(icons.renderIcon, e.itemId, 18);
        imgui.SameLine(0, 6);
    end
    imgui.TextColored(deco.nameColor or COL.USABLE or { 1, 1, 1, 1 }, esc(e.name));
    local warningHovered = deco.warning ~= nil and imgui.IsItemHovered();
    if e.rec ~= nil then
        imgui.SameLine(0, 8);
        imgui.TextColored(COL.LEVEL or COL.DIM, string.format('Lv%d', e.rec.Level or 0));
    end
    if type(deco.tags) == 'function' then deco.tags(); end
    if deco.warning ~= nil then
        imgui.SameLine(0, 8);
        imgui.TextColored(deco.nameColor or COL.DIM, deco.warningTag or '[In bags]');
        warningHovered = imgui.IsItemHovered() or warningHovered;
    end
    if type(deco.buttons) == 'function' then
        deco.buttons(function()
            if deco.key ~= nil then _hotNext = deco.key; end
        end, b1, b2);
    end
    -- No trailing SetCursorPosY: the content line's own advance matches the
    -- one-line Selectable's, and the newer ImGui ASSERTS on a cursor moved
    -- past the last submitted item ("please submit an item e.g. Dummy()") --
    -- Henrik's screenshot, 2026-08-26.

    if warningHovered then
        if deco.key ~= nil then _hotNext = deco.key; end
        imgui.SetTooltip(deco.warning);
    elseif rowHovered then
        if deco.key ~= nil then _hotNext = deco.key; end
        showCard(e.rec, e.name, (type(deco.augOf) == 'function') and deco.augOf() or nil);
    end
end

-- The slot order the All Equipment tree walks, from the shared services --
-- falling back to alphabetical pairs() order only when the service is absent.
local function slotOrder(grouped)
    local S = services();
    local order = {};
    local seen = {};
    for _, slot in ipairs(S.SLOT_TREE_ORDER or {}) do
        if grouped[slot] ~= nil then order[#order + 1] = slot; seen[slot] = true; end
    end
    local extra = {};
    for slot in pairs(grouped) do
        if not seen[slot] then extra[#extra + 1] = slot; end
    end
    table.sort(extra);
    for _, slot in ipairs(extra) do order[#order + 1] = slot; end
    return order;
end

-- One pane's tree: collapsible slot sections, Main/Range nesting categories.
-- `idp` keeps the two panes' imgui ids apart. Searching force-opens every
-- section; clearing the search collapses them once (the All Equipment
-- idiom, so the tree does not stay sprawled after a lookup).
local function renderTree(view, idp, searching, forceClose, level, COL, rowTail)
    local S = services();
    local function renderList(list)
        for _, e in ipairs(list) do renderRow(e, level, COL, rowTail and rowTail(e) or nil); end
    end
    local function arm()
        if searching then imgui.SetNextItemOpen(true);
        elseif forceClose then imgui.SetNextItemOpen(false); end
    end
    for _, slot in ipairs(slotOrder(view.grouped)) do
        local data = view.grouped[slot];
        local cnt = 0;
        if data._cats ~= nil then
            for _, list in pairs(data._cats) do cnt = cnt + #list; end
        else
            cnt = #data;
        end
        if cnt > 0 then
            arm();
            if imgui.CollapsingHeader(string.format('%s (%d)###gvh%s_%s', slot, cnt, idp, slot)) then
                if data._cats ~= nil then
                    local seen = {};
                    local function renderCat(cat)
                        local list = data._cats[cat];
                        if list == nil or #list == 0 then return; end
                        seen[cat] = true;
                        arm();
                        if imgui.TreeNode(string.format('%s (%d)###gvc%s_%s_%s', cat, #list, idp, slot, cat)) then
                            renderList(list);
                            imgui.TreePop();
                        end
                    end
                    for _, cat in ipairs((S.CAT_ORDER or {})[slot] or {}) do renderCat(cat); end
                    local extra = {};
                    for cat in pairs(data._cats) do if not seen[cat] then extra[#extra + 1] = cat; end end
                    table.sort(extra);
                    for _, cat in ipairs(extra) do renderCat(cat); end
                else
                    renderList(data);
                end
            end
        end
    end
end

-- A filtered COPY of a view for the search needle (name substring).
local function filterView(view, needle)
    if needle == '' then return view; end
    local out = { grouped = {}, total = 0 };
    for slot, data in pairs(view.grouped) do
        if data._cats ~= nil then
            for cat, list in pairs(data._cats) do
                for _, e in ipairs(list) do
                    if string.find(string.lower(e.name), needle, 1, true) ~= nil then
                        out.grouped[slot] = out.grouped[slot] or { _cats = {} };
                        out.grouped[slot]._cats[cat] = out.grouped[slot]._cats[cat] or {};
                        table.insert(out.grouped[slot]._cats[cat], e);
                        out.total = out.total + 1;
                    end
                end
            end
        else
            for _, e in ipairs(data) do
                if string.find(string.lower(e.name), needle, 1, true) ~= nil then
                    out.grouped[slot] = out.grouped[slot] or {};
                    table.insert(out.grouped[slot], e);
                    out.total = out.total + 1;
                end
            end
        end
    end
    return out;
end

local _search = { '' };

-- ---------------------------------------------------------------------------
-- THE VAULT LIST'S FILTERS (ticket AXI-103; rules in vaultfilters.lua). They
-- hold rows back in the Vault and Shared Vault lists only: this job's layout
-- and the Inventory list always show everything. Remembered per character in
-- the usage file; read back whenever that file's table changes (a first
-- load, another character).
-- ---------------------------------------------------------------------------
local function levelCap()
    local n = nil;
    pcall(function() n = require('dlac\\gear\\serverpack').maxLevel(); end);
    return tonumber(n) or 75;
end

local _filters, _filtersRaw, _filtersGen = nil, nil, 0;
local function filters()
    local raw = (usg ~= nil and type(usg.filters) == 'function') and usg.filters() or nil;
    if _filters == nil or (usg ~= nil and raw ~= _filtersRaw) then
        _filtersRaw = raw;
        _filters = vf.clean(raw, levelCap());
        _filtersGen = _filtersGen + 1;
    end
    return _filters;
end

local function setFilters(f)
    f = vf.clean(f, levelCap());
    if usg ~= nil and type(usg.setFilters) == 'function' and usg.setFilters(f) then
        filters();
    else
        _filters = f;
        _filtersGen = _filtersGen + 1;
    end
end

local function setFilter(key, value)
    local f = {};
    for k, v in pairs(filters()) do f[k] = v; end
    f[key] = value;
    setFilters(f);
end

-- What the high-quality filter reads: the copies your vault holds, by item
-- id, and the pack's NQ -> HQ table. Rebuilt when the vault is read again.
local _held, _heldStamp = {}, false;
local function heldCounts()
    if _heldStamp == vc.mirror.stamp then return _held; end
    _heldStamp = vc.mirror.stamp;
    _held = {};
    for _, r in ipairs(vc.mirror.rows or {}) do
        _held[r.itemId] = (_held[r.itemId] or 0) + math.max(1, r.qty or 1);
    end
    return _held;
end

local function hqPairs()
    local t = nil;
    pcall(function() t = require('dlac\\data\\hqpairs'); end);
    return (type(t) == 'table') and t or nil;
end

-- One list's view with the name search AND the filters applied, kept until
-- the list, the search, the filters, the job or the vault changes (so an
-- open tab does not rebuild it every frame). out.hidden = rows the filters
-- hold back.
local _fMemo = {};
local function filteredView(idp, view, needle)
    if vf == nil then return filterView(view, needle); end
    local f = filters();
    local job = jobAbbr(vc.currentJob());
    local m = _fMemo[idp];
    if m ~= nil and m.view == view and m.needle == needle and m.gen == _filtersGen
        and m.job == job and m.stamp == vc.mirror.stamp then
        return m.out;
    end
    local out;
    if vf.activeCount(f, levelCap()) == 0 then
        out = filterView(view, needle);
    else
        out = vf.apply(view, needle, f, {
            job = job, held = heldCounts(), better = hqPairs(), recOf = recOf,
            augmented = function(e) return isAugmented(e.identity); end,
        });
    end
    _fMemo[idp] = { view = view, needle = needle, gen = _filtersGen, job = job,
                    stamp = vc.mirror.stamp, out = out };
    return out;
end

-- Layout ask throttle: the tab re-asks a stale layout at most this often.
local _layoutAskAt = 0;
local LAYOUT_ASK_GAP = 3.0;

-- The server's category fence (ascensionxi gv.isKeptOutOfVault, 2026-09-27):
-- fishing rods and bait (skill 48) stay in the bags, and ammunition a weapon
-- fires or throws belongs to void storage. An ammo-slot trinket (no AmmoType:
-- Bomb Core, Morion Tathlum) is gear and stores. Stricter than the server in
-- one place: a Rare/Ex arrow the server files under no category would store,
-- but dlac cannot see the category and keeps it off the list.
local FIRED_AMMO = { Archery = true, Marksmanship = true, Throwing = true };
function M.keptOutOfVault(rec)
    local skill = tonumber(tostring(rec.Pair or ''):match('^(%d+):'));
    if skill == 48 or rec.Type == 'FishingRod' or rec.AmmoType == 'FishingRod' then return true; end
    return rec.Slot == 'Ammo' and FIRED_AMMO[rec.AmmoType] == true;
end

-- ---------------------------------------------------------------------------
-- The Inventory sub-tab's list: storable gear sitting in the INVENTORY bag
-- (container 0) right now. dlac's own filter mirrors the server's structural
-- rules where it can: known equipment only (the catalog is gear-only, which
-- IS the equipment test) and the category fence above.
-- Equipped/busy pieces stay listed -- the server refuses those per row with
-- its own words. Cached a beat; a deposit ack drops the cache.
-- ---------------------------------------------------------------------------
local _inv, _invAt = nil, 0;
M._invOverride = nil;   -- test seam
local function inventoryStorable()
    if M._invOverride ~= nil then return M._invOverride; end
    local now = os.clock();
    if _inv ~= nil and now - _invAt < 2.0 then return _inv; end
    _invAt = now;
    local out = {};
    pcall(function()
        local inv = AshitaCore:GetMemoryManager():GetInventory();
        local max = inv:GetContainerCountMax(0) or 0;
        for idx = 0, max do
            local entry = inv:GetContainerItem(0, idx);
            if entry ~= nil and entry.Id ~= nil and entry.Id ~= 0 and entry.Id ~= 65535 then
                local rec = recOf(entry.Id);
                if rec ~= nil and not M.keptOutOfVault(rec) then
                    out[#out + 1] = {
                        container = 0, slot = idx, itemId = entry.Id,
                        qty = math.max(1, entry.Count or 1),
                        rec = rec, name = rec.Name or nameOf(entry.Id),
                        sortKey = idx,
                    };
                end
            end
        end
    end);
    _inv = out;
    return out;
end

local function invalidateInv() _invAt = 0; end

-- WHICH bag slots are on the body right now: (container*256 + slot) ->
-- { equip = equipment slot 0-15, label = 'Head' }. Read through the shared
-- EQUIP_SLOTS list and the oracle's location door (GRD1 -- never a raw
-- GetEquippedItem in a pack module). Cached a beat; the unequip path drops
-- the cache so the row re-reads the body right after its packet left.
local _worn, _wornAt = nil, 0;
M._wornOverride = nil;   -- test seam: { [container*256+slot] = { equip=, label= } }
local function wornAtSlot()
    if M._wornOverride ~= nil then return M._wornOverride; end
    local now = os.clock();
    if _worn ~= nil and now - _wornAt < 0.5 then return _worn; end
    _wornAt = now;
    local out = {};
    pcall(function()
        local S = services();
        local oracle = require('dlac\\gear\\gearoracle');
        if type(S.EQUIP_SLOTS) ~= 'table' or type(oracle.wornLocation) ~= 'function' then return; end
        for _, sl in ipairs(S.EQUIP_SLOTS) do
            local cont, idx = oracle.wornLocation(sl.equip);
            if cont ~= nil and idx ~= nil then
                out[cont * 256 + idx] = { equip = sl.equip, label = sl.label };
            end
        end
    end);
    _worn = out;
    return out;
end
local function invalidateWorn() _wornAt = 0; end

-- The unworn gear in the Mog Wardrobes, for the Shared Vault tab's share list
-- (S12 rule 2: a wardrobe piece you are not wearing can be shared). Known
-- equipment only, single pieces, nothing the vault keeps out and nothing on
-- the body; the server refuses anything else per piece, in its own words.
-- Cached a beat.
local _wd, _wdAt = nil, 0;
M._wardrobeOverride = nil;   -- test seam: the list itself
local function wardrobeShareable()
    if M._wardrobeOverride ~= nil then return M._wardrobeOverride; end
    local now = os.clock();
    if _wd ~= nil and now - _wdAt < 2.0 then return _wd; end
    _wdAt = now;
    local out = {};
    pcall(function()
        local inv = AshitaCore:GetMemoryManager():GetInventory();
        local worn = wornAtSlot();
        for _, cid in ipairs(WARDROBES) do
            for idx = 1, inv:GetContainerCountMax(cid) or 0 do
                local entry = inv:GetContainerItem(cid, idx);
                if entry ~= nil and entry.Id ~= nil and entry.Id ~= 0 and entry.Id ~= 65535
                    and entry.Flags ~= 5 and worn[cid * 256 + idx] == nil and (entry.Count or 1) <= 1 then
                    local rec = recOf(entry.Id);
                    if rec ~= nil and not M.keptOutOfVault(rec) then
                        out[#out + 1] = { container = cid, slot = idx, itemId = entry.Id, qty = 1,
                            identity = entry.Extra,   -- the raw exdata: its augments read as a vault row's
                            rec = rec, name = rec.Name or nameOf(entry.Id), sortKey = cid * 256 + idx };
                    end
                end
            end
        end
    end);
    _wd = out;
    return out;
end

-- Text width for right-aligning a wider button against the Store column;
-- the codebase's ~9.5px/char estimate when the binding has no CalcTextSize.
local function textW(s)
    local w = #tostring(s) * 9.5;
    pcall(function()
        local m = imgui.CalcTextSize(s);
        if type(m) == 'number' then w = m; end
    end);
    return w;
end

-- One deposit run (Store / Store all): entries from the inventory list.
local DEPOSIT_WORDS = {
    [3]  = 'not vault gear',
    [4]  = 'equipped or busy',
    [10] = 'Already in gear vault',
    [9]  = 'the vault store errored',
};
local DUPLICATE_WORDS = {
    [1] = 'Already in gear vault',
    [2] = 'Already Equipped',
    [3] = 'Already in Mog Wardrobe',
};
-- Rows whose deposit is on its way: the Inventory list shows them as
-- "Storing..." from the click (they leave the bag when the server answers).
M._storing = {};         -- container * 256 + slot -> true

-- One Store / Store all. A long run goes out in several requests of at most
-- vc.depositCap() entries (a longer ack does not fit one frame -- the server
-- stored everything and the reply vanished, 2026-09-30 audit); the player
-- still hears ONE line when the last answer is in.
local function storeRows(rows, afterUnequip, onDone)
    if type(rows) ~= 'table' or #rows == 0 then
        if type(onDone) == 'function' then pcall(onDone); end
        return;
    end
    local cap = (type(vc.depositCap) == 'function') and vc.depositCap() or 62;
    local chunks = {};
    for i, r in ipairs(rows) do
        local c = math.floor((i - 1) / cap) + 1;
        chunks[c] = chunks[c] or {};
        chunks[c][#chunks[c] + 1] = { container = r.container, slot = r.slot, expectedInstanceId = r.expectedInstanceId };
    end
    local left, acksAll, firstErr = #chunks, {}, nil;
    local function finish()
        invalidateInv();
        if type(onDone) == 'function' then pcall(onDone); end
        if #acksAll == 0 then
            local err = firstErr;
            noteResult((err == 'too_far') and 'stand at a Gear Vault to store'
                or (ERR_WORDS[err] or ('store failed (' .. tostring(err) .. ')')), true);
            return;
        end
        local stored, dupes, refused = 0, 0, 0;
        for _, a in ipairs(acksAll) do
            if a.code == vc.code.OK or a.code == vc.code.PARTIAL then stored = stored + 1;
            elseif a.code == vc.code.DUPLICATE then dupes = dupes + 1;
            else refused = refused + 1; end
        end
        if #acksAll == 1 and stored == 0 then
            local words = DEPOSIT_WORDS[acksAll[1].code] or ('refused (code ' .. tostring(acksAll[1].code) .. ')');
            if acksAll[1].code == vc.code.DUPLICATE then
                words = DUPLICATE_WORDS[acksAll[1].duplicateLocation] or DEPOSIT_WORDS[vc.code.DUPLICATE];
            end
            if afterUnequip and acksAll[1].code == 4 then
                -- the deposit outran the unequip (or something dressed the
                -- slot again in between): say which race, not just "busy"
                words = 'still equipped when the store arrived -- try again';
            end
            noteResult((rows[1] and rows[1].name or 'that piece') .. ': ' .. words, true);
        else
            noteResult(string.format('stored %d piece%s%s%s%s', stored, (stored == 1) and '' or 's',
                (dupes > 0) and (' -- ' .. dupes .. ' duplicate(s) kept in your bags') or '',
                (refused > 0) and (' -- ' .. refused .. ' refused') or '',
                (firstErr ~= nil) and (' -- part of the run failed (' .. tostring(firstErr) .. ')') or ''), stored == 0);
        end
    end
    for _, list in ipairs(chunks) do
        for _, r in ipairs(list) do M._storing[r.container * 256 + r.slot] = true; end
        local queued = vc.requestDeposit(list, function(acks, err)
            for _, r in ipairs(list) do M._storing[r.container * 256 + r.slot] = nil; end
            if acks == nil then firstErr = firstErr or err;
            else for _, a in ipairs(acks) do acksAll[#acksAll + 1] = a; end end
            left = left - 1;
            if left == 0 then finish(); end
        end);
        if not queued then
            for _, r in ipairs(list) do M._storing[r.container * 256 + r.slot] = nil; end
            firstErr = firstErr or 'unavailable';
            left = left - 1;
            if left == 0 then
                if #acksAll == 0 then
                    if type(onDone) == 'function' then pcall(onDone); end
                    noteResult('could not queue the store (client dormant, or too many at once)', true);
                else
                    finish();
                end
            end
        end
    end
end

-- UNEQUIP & STORE (Henrik, 2026-09-09: "this doesn't work for equipped
-- items"). The store refuses a worn piece per item (code 4), so a worn
-- row's button takes it off first.
--
-- THE STRIP IS A CLAIM (field round 2, the same day). Round 1's raw 0x050
-- unequip left the body for exactly one 0.4s tick: the engine's Default
-- pass, whose set still named the piece, dressed the slot straight back
-- ("I don't see the item being unequipped either") -- the Naked argument,
-- relived. So the button now arms a LEASED STRIP on the engine's Naked row
-- (dispatch.stripSlot: the slot claims 'remove' on every dispatch until
-- released or the lease runs out), and the engine itself takes the piece
-- off and HOLDS the slot bare. A locked or Free-equip slot cannot be
-- stripped; the button says so instead of timing out. The raw unequip
-- (equipengine.unequipSlot) stays as the fallback where the engine's
-- registry is not there to ask.
--
-- THE DEPOSIT WAITS FOR THE CLIENT (field round 1, the same day). The first
-- cut queued the deposit straight behind the unequip -- the outgoing stream
-- keeps the order, so the SERVER was fine: the piece landed in the vault.
-- The CLIENT was not: its inventory kept a ghost copy of the piece (could
-- not be equipped or sold; zoning resynced it away). The server's answer to
-- the unequip and its answer to the deposit both touch the same bag slot,
-- and when they leave in the same tick the client applies them in an order
-- that resurrects the item. So the store is now a PENDING step: the deposit
-- leaves only after the client ITSELF shows the equipment slot empty AND
-- the bag item no longer flagged equipped (5 = worn), then a short settle
-- so any trailing item update has landed; a timeout says so in words and
-- stores nothing. Driven from the module pump, so a closed tab still
-- finishes it. Nothing is claimed or locked: the set that names the piece
-- keeps naming it, and the vault layout engine brings it back by its rules.
M._pendingStore = nil;     -- { e, worn, at, seenAt, strip }
M.SETTLE  = 0.35;          -- seconds the client must show it off before the deposit leaves
M.TIMEOUT = 4.0;           -- seconds before a never-applied unequip gives up
M.LEASE   = 10;            -- the strip's lease: outlives TIMEOUT + settle + the deposit's round trip

local function dispatchMod()
    local d = nil;
    pcall(function() d = require('dlac\\dispatch'); end);
    return (type(d) == 'table') and d or nil;
end

-- Let the slot go: the engine's next pass dresses it again (with whatever is
-- left -- the piece is in the vault by then, or never left the bags).
local function releaseStrip(p)
    if p == nil or p.strip == nil then return; end
    local d = dispatchMod();
    if d ~= nil and type(d.stripRelease) == 'function' then pcall(d.stripRelease, p.strip); end
    p.strip = nil;
end

-- What the CLIENT shows for the pending piece: is the equipment slot still
-- pointing at its bag slot; the bag item's Flags and Id right now.
M._clientViewOverride = nil;   -- test seam: function(e, worn) -> stillWorn, flags, id
local function clientView(e, worn)
    if M._clientViewOverride ~= nil then return M._clientViewOverride(e, worn); end
    local stillWorn, flags, id = true, nil, nil;
    pcall(function()
        local oracle = require('dlac\\gear\\gearoracle');
        local cont, idx = oracle.wornLocation(worn.equip);
        stillWorn = (cont == e.container and idx == e.slot);
        local ci = AshitaCore:GetMemoryManager():GetInventory():GetContainerItem(e.container, e.slot);
        if ci ~= nil then flags = ci.Flags; id = ci.Id; end
    end);
    return stillWorn, flags, id;
end

-- THE RIGHT-CLICK WAITS FOR ITS ANSWERS (Henrik, 2026-10-12: the layout's
-- withdraw "always stops me first attempt ... second attempt always works").
-- Moving a copy out of the layout needs two facts this client may not hold
-- yet: a fresh layout (it re-reads after every move) and, for a copy in the
-- bags, the server's word on which copy sits in that slot (only worn gear is
-- looked up in the background, and every vault write clears those answers).
-- The first click used to ask for them and refuse; it now waits here and
-- carries on by itself once they are in. The menu asks for the slot as it
-- opens, so the wait is usually over before the pick.
M._pendingRetire = nil;    -- { selected, withdraw, keepSets, at, job, profile }
M.RETIRE_WAIT = 10;        -- seconds before that wait gives up
local retirePass;          -- defined with retireLayoutEntry below

local function activeProfile()
    local ok, name = pcall(function() return require('dlac\\profiles').activeName(); end);
    return ok and name or nil;
end

-- The pending step's beat (every frame from the module pump; `now` is a
-- test seam). One pending store at a time: the row shows 'Storing...'.
function M.pumpPending(now)
    local r = M._pendingRetire;
    if r then
        M._pendingRetire = nil;
        if vc.currentJob() ~= r.job or activeProfile() ~= r.profile or vc.zoning() then
            noteResult('job, profile or zone changed; gear move cancelled', true);
        elseif os.clock() - r.at > M.RETIRE_WAIT then
            noteResult('no answer from the vault; nothing moved -- try again', true);
        elseif M._pendingStore or M._pendingWithdraw or vc.layoutBusy() or retirePass(r.selected, r.withdraw, r.keepSets) then
            M._pendingRetire = r;   -- another gear move first, or still waiting
        end
    end
    local w = M._pendingWithdraw;
    if w then
        if not w.sameContext() or os.clock() - w.at > 30 then
            M._pendingWithdraw = nil;
            noteResult('sets and layout updated; withdrawal cancelled -- use Withdraw in the Vault tab', true);
        elseif vc.mirror.fresh then
            for _, row in ipairs(vc.mirror.rows or {}) do
                if row.instanceId == w.instanceId then
                    M._pendingWithdraw = nil;
                    withdrawRow({ rowId = row.rowId, itemId = row.itemId, qty = 1 });
                    break;
                end
            end
        end
    end
    local p = M._pendingStore;
    if p == nil then return; end
    now = now or os.clock();
    local stillWorn, flags, id = clientView(p.e, p.worn);
    if id ~= nil and id ~= p.e.itemId then
        M._pendingStore = nil;
        releaseStrip(p);
        noteResult(p.e.name .. ': the bag slot changed under it -- nothing stored', true);
        return;
    end
    if (not stillWorn) and flags ~= 5 then
        if p.seenAt == nil then p.seenAt = now; end
        if now - p.seenAt >= M.SETTLE then
            M._pendingStore = nil;
            invalidateWorn();
            -- the strip holds through the deposit's round trip and lets go
            -- on the answer, whatever it was
            if p.after then p.after(function() releaseStrip(p); end);
            else storeRows({ p.e }, true, function() releaseStrip(p); end); end
        end
        return;
    end
    p.seenAt = nil;
    if now - p.at >= M.TIMEOUT then
        M._pendingStore = nil;
        releaseStrip(p);
        noteResult(p.e.name .. ': the client never showed it unequipped -- nothing stored, try again', true);
    end
end

local function unequipAndStore(e, worn, after)
    if M._pendingStore ~= nil then return; end   -- one at a time
    local d = dispatchMod();
    if d ~= nil and type(d.stripSlot) == 'function' then
        local why = (type(d.stripBlocked) == 'function') and d.stripBlocked(worn.label) or nil;
        if why == 'locked' then
            noteResult(e.name .. ': the ' .. tostring(worn.label) .. ' slot is locked -- /dl lock '
                .. string.lower(tostring(worn.label)) .. ' off first, then try again', true);
            return;
        elseif why == 'disabled' then
            noteResult(e.name .. ': the ' .. tostring(worn.label) .. ' slot is under Free equip -- '
                .. 'dlac may not take it off; unequip it by hand, then Store', true);
            return;
        end
        local canon = d.stripSlot(worn.label, M.LEASE);
        if canon ~= nil then
            invalidateWorn();
            M._pendingStore = { e = e, worn = worn, at = os.clock(), seenAt = nil, strip = canon, after = after };
            return;
        end
    end
    -- no registry to ask (the legacy engine's state): the raw unequip, and
    -- hope nothing dresses the slot back before the client shows it off
    local sent = false;
    pcall(function()
        local eng = require('dlac\\feature\\equipengine');
        if type(eng.unequipSlot) == 'function' then
            sent = eng.unequipSlot(worn.equip, e.container, 'Gear Vault (unequip & store)') == true;
        end
    end);
    if not sent then
        noteResult(e.name .. ': could not send the unequip -- take it off by hand, then Store', true);
        return;
    end
    invalidateWorn();
    M._pendingStore = { e = e, worn = worn, at = os.clock(), seenAt = nil, after = after };
end

-- keepSets (with withdraw): Remove from layout and withdraw (#230) -- the
-- copy leaves this job's layout and lands in your bags, and your sets keep
-- naming it, so dlac still equips it from there. A Warden withdrawal alone
-- leaves the entry, and its slot, in place.
function M.retireLayoutEntry(selected, withdraw, keepSets)
    if M._pendingStore or M._pendingWithdraw or M._pendingRetire or vc.layoutBusy() then return noteResult('wait for the current gear move to finish', true); end
    if retirePass(selected, withdraw, keepSets) then
        M._pendingRetire = { selected = selected, withdraw = withdraw, keepSets = keepSets, at = os.clock(),
            job = vc.currentJob(), profile = activeProfile() };
        _lastMsg = { text = 'checking where this copy is...', err = false };   -- the tab only: the result follows
    end
end

-- One go at moving the selected copy out of this job's layout. Returns true
-- while an answer it needs is still on its way (the pump runs it again);
-- otherwise it has acted, or said why not.
function retirePass(selected, withdraw, keepSets)
    if not (vc.layoutCache.fresh and vc.currentJob() == vc.layoutCache.job) then
        vc.requestLayout(0); return true;
    end
    local e;
    for _, row in ipairs(vc.layoutCache.entries or {}) do
        if row.instanceId == selected.instanceId and row.ordinal == selected.ordinal then e = row; break; end
    end
    if not e or (e.instanceId or 0) == 0 then
        vc.requestLayout(0); noteResult('refreshing this copy; try again once the layout is fresh', true); return false;
    end
    keepSets = keepSets == true and withdraw == true;
    local blocked = recon.retireBlocked(e.itemId, keepSets);
    if blocked then noteResult(blocked, true); return false; end
    local name = nameOf(e.itemId);
    local bag = { itemId = e.itemId, name = name, container = e.location, slot = e.slot };
    -- A copy already in your bags, sets kept: only its entry goes, so there
    -- is nothing to find, take off or move.
    local entryOnly = keepSets and e.state == 2;
    if e.state ~= 0 and not entryOnly then
        local mapping = vc.instanceAt(e.location, e.slot, e.itemId);
        if not mapping then return true; end   -- the slot's lookup is out
        if mapping.instanceId ~= e.instanceId then
            noteResult('checking this copy\'s location; try again in a moment', true); return false;
        end
        if e.state == 2 and e.location ~= 0 then
            noteResult('move this copy to Inventory before sending it to the Gear Vault', true); return false;
        end
    end
    local worn = e.state ~= 0 and not entryOnly and wornAtSlot()[e.location * 256 + e.slot] or nil;
    if worn then
        local disp = dispatchMod();
        local why = disp and disp.stripBlocked and disp.stripBlocked(worn.label);
        if why then return noteResult('release the ' .. worn.label .. ' slot lock / Free equip first', true); end
    end
    if not keepSets then
        local edit = services().removeGearFromSets;
        if not edit then return noteResult('set editor is unavailable', true); end
        local ok, err = edit(e.itemId, e.identity);
        if not ok then return noteResult(err or 'could not update sets', true); end
    end
    local setsNote = keepSets and '' or 'sets updated; ';
    local job = vc.currentJob();
    if usg and usg.clearManual then usg.clearManual(job, e); end
    local profile = require('dlac\\profiles');
    local profileName = profile.activeName();
    local usageState = usg and usg._st();
    local function sameContext()
        return vc.currentJob() == job and profile.activeName() == profileName
            and (not usg or usg._st() == usageState);
    end
    local function move(done)
        done = done or function() end;
        if not sameContext() then done(); return noteResult('job or profile changed; gear move cancelled', true); end
        -- the sets still name it: tombstone it, or the engine adds the copy
        -- straight back while it waits in the vault for the withdraw (the
        -- Remove button's rule)
        if keepSets and usg ~= nil and recon ~= nil and type(recon.derivedIds) == 'function'
            and recon.derivedIds()[e.itemId] then
            pcall(usg.exclude, { usg.keyOf(e.itemId, nil) });
        end
        local queued = vc.requestLayoutSet({ job = job, verb = vc.verb.REMOVE,
            itemId = e.itemId, instanceId = e.instanceId, ordinal = e.ordinal, count = 0,
            reason = keepSets and 'remove-from-layout' or 'remove-from-sets' }, function(code, why)
                if code ~= vc.code.OK then
                    done(); return noteResult(setsNote .. 'vault move failed: ' .. tostring(why or code), true);
                end
                vc.requestLayout(0);
                if withdraw then
                    done();
                    if e.state == 2 then
                        noteResult(keepSets and (name .. ' removed from the layout; it stays in your bags and its slot is free')
                            or (name .. ' removed from sets and layout; already in Inventory'));
                    elseif sameContext() then
                        M._pendingWithdraw = { instanceId = e.instanceId, job = job, at = os.clock(), sameContext = sameContext };
                        vc.markStale(0, 'withdraw retired copy');
                        noteResult(name .. (keepSets and ' removed from the layout' or ' removed from sets')
                            .. '; waiting for the vault before withdrawing');
                    else noteResult((keepSets and 'layout' or 'sets and layout')
                        .. ' updated; job or profile changed, withdrawal cancelled', true); end
                elseif e.state == 2 then
                    local lookup = vc.requestLookup({ { container = bag.container, slot = bag.slot } }, function(rows)
                        local at = rows and rows[1];
                        if not sameContext() or not at or at.instanceId ~= e.instanceId then
                            done(); return noteResult('sets and layout updated; could not verify this copy for deposit, use Store', true);
                        end
                        bag.expectedInstanceId = e.instanceId;
                        storeRows({ bag }, worn ~= nil, done);
                    end);
                    if not lookup then done(); noteResult('sets updated; could not verify the deposit location', true); end
                else
                    done(); noteResult(name .. ' removed from sets and returned to Gear Vault');
                end
            end);
        if not queued then done(); noteResult(setsNote .. 'could not queue the vault move', true); end
    end
    if worn then unequipAndStore(bag, worn, move); else move(); end
end

-- Sub-tab selection. The order is FIXED -- Vault, then Inventory (Henrik:
-- "keep it to the right of Vault") -- so the ADR 0033 rebuild trick is out
-- (it selects by submitting first). On re-entering the Gear Vault tab with
-- storable gear, the SetSelected flag rides Inventory's BeginTabItem for a
-- few passes instead: this build's newer binding may honour it (the old
-- one demonstrably dropped it -- ADR 0033), and when it does not, the gold
-- label still points the way. Either way the order never moves.
local _sub = { want = 0, lastSeen = 0 };

-- THE SHARED VAULT'S QUESTION (S12 rules 1 and 2): a piece in your job
-- layouts, or in a Mog Wardrobe, comes back NEEDS_CONFIRM with the layouts it
-- is in. Asked over whichever sub-tab is showing (a share can start from the
-- Vault tab's menu); only Share anyway sends it again, with the confirm flag.
-- Cancel, a click elsewhere, or a minute without an answer sends nothing.
local _confirmShown = nil;   -- the question the popup was opened for
local function renderShareConfirm(cGOLD, cDIM)
    local c = (svm ~= nil) and svm.pendingConfirm() or nil;
    if c == nil then _confirmShown = nil; return; end
    if _confirmShown ~= c then
        _confirmShown = c;
        imgui.OpenPopup('##gv-share-confirm');
    end
    if imgui.BeginPopup('##gv-share-confirm') then
        for i, line in ipairs(svm.confirmLines(c)) do
            imgui.TextColored((i == 1) and cGOLD or cDIM, esc(line));
        end
        if imgui.SmallButton('Share anyway##gvsvyes') then
            svm.confirm(true);
            imgui.CloseCurrentPopup();
        end
        imgui.SameLine(0, 10);
        if imgui.SmallButton('Cancel##gvsvno') then
            svm.confirm(false);
            imgui.CloseCurrentPopup();
        end
        imgui.EndPopup();
    else
        svm.confirm(false);   -- clicked away: that is a no
        _confirmShown = nil;
    end
end

-- ---------------------------------------------------------------------------
-- The tab
-- ---------------------------------------------------------------------------
function M.render(job, level)
    if imgui == nil then return; end
    local S   = services();
    local COL = S.COL or {};
    local cERR   = COL.ERR    or { 1.00, 0.45, 0.40, 1.00 };
    local cDIM   = COL.DIM    or { 0.70, 0.70, 0.70, 1.00 };
    local cHEAD  = COL.HEADER or { 0.60, 0.75, 1.00, 1.00 };
    local cGOLD  = COL.SCORE  or { 0.95, 0.85, 0.45, 1.00 };
    -- ---- status header (full width). The vault COUNT rides the Vault
    -- sub-tab's label instead of a sentence here (Henrik, 2026-08-30:
    -- "needless space... just add the total number of equips to the vault
    -- tab like we do with inventory"), and the sync state keeps a seat only
    -- when it has something to say -- fresh is silence.
    local state = vc.state();
    if state == 'dormant' then
        imgui.TextColored(cDIM, 'The Gear Vault is not available on this server (or the addon was refused).');
        return;
    end
    if state == 'unattuned' then
        -- The server refuses every vault op until The Deeper Room is done
        -- (D14). Say so where the player is looking, and stop -- the panes
        -- below would only describe a vault that does not exist yet.
        imgui.TextColored(cGOLD, 'The Gear Vault does not know you yet.');
        imgui.TextColored(cDIM, string.format('Finish the quest %s to open it: %s.', vc.ATTUNE_QUEST, vc.ATTUNE_HINT));
        imgui.TextColored(cDIM, 'Once it is done, dlac notices on its own (or press Check now).');
        if imgui.IsItemHovered() then imgui.SetTooltip('Quest page: ' .. vc.ATTUNE_WIKI); end
        if imgui.SmallButton('Check now##gvattune') then vc.refresh(); end
        if imgui.IsItemHovered() then imgui.SetTooltip('Ask the server again right now.'); end
        return;
    end
    -- Group Ironman's Shared Vault: offered by the server, and in a group
    local shelfOn = svm ~= nil and type(vc.shelfAvailable) == 'function' and vc.shelfAvailable();
    local vaultN = 0;
    for _, r in ipairs(vc.mirror.rows) do vaultN = vaultN + math.max(1, r.qty); end
    -- The header speaks only when something is WRONG (2026-09-30: routine
    -- re-reads flashed [stale]/[syncing] on every gear swap). A re-read in
    -- progress is a dim word; a failing one, or none landed yet, is gold.
    local health = (type(vc.health) == 'function') and vc.health() or nil;
    local busy = (type(vc.activity) == 'function') and vc.activity() or nil;
    if health == 'failing' then
        imgui.TextColored(cGOLD, '[vault unreachable]');
        if imgui.IsItemHovered() then
            imgui.SetTooltip('The last reads of the Gear Vault got no answer; dlac keeps retrying.\nThe lists below show the last known state. /dl vault says why.');
        end
        imgui.SameLine(0, 12);
    elseif health == 'never' and state ~= 'syncing' then
        imgui.TextColored(cGOLD, '[not read yet]');
        if imgui.IsItemHovered() then imgui.SetTooltip('The Gear Vault has not been read this session yet.'); end
        imgui.SameLine(0, 12);
    elseif busy == 'vault' or state == 'syncing' then
        imgui.TextColored(cDIM, 'updating...');
        if imgui.IsItemHovered() then imgui.SetTooltip('Reading the Gear Vault from the server.'); end
        imgui.SameLine(0, 12);
    end
    local occ = shelfOccupancy();
    if occ.max > 0 then
        -- the layout's slots for copies in your bags stay empty (#230): say
        -- so beside the count, or 62/65 reads as three slots free to fill
        local bagN = #bagHeldNow();
        imgui.TextColored(cDIM, string.format('Wardrobes 1-8: %d/%d', occ.used, occ.max)
            .. ((bagN > 0) and string.format(' -- %d kept for gear in your bags', bagN) or ''));
        if imgui.IsItemHovered() then
            imgui.SetTooltip('The wardrobes are the vault\'s CACHE on this server: the active job\'s\nworking set, swapped automatically at job change. dlac never writes them.'
                .. ((bagN > 0) and string.format('\n\n%d of this job\'s layout piece%s %s in your bags. Each keeps its wardrobe slot,\nand the slot stays empty: the vault cannot fetch from your bags.\nStore the piece at a Void Storage Warden, or remove it from the layout.',
                    bagN, (bagN == 1) and '' or 's', (bagN == 1) and 'is' or 'are') or ''));
        end
        imgui.SameLine(0, 12);
    end
    if imgui.SmallButton('Sync##gvsync') then
        vc.refresh();
        vc.invalidateLayout();
        vc.requestLayout(0);
        if recon ~= nil and type(recon.kick) == 'function' then recon.kick('sync'); end
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip((type(vc.live) == 'function' and vc.live())
            and 'dlac keeps this tab up to date by itself: the server tells it when\nsomething changes. Sync re-reads the vault and the layout anyway.'
            or 'Re-read the vault and the layout from the server now.');
    end
    imgui.SameLine(0, 12);
    imgui.TextColored(cDIM, 'Search:');
    imgui.SameLine(0, 4);
    imgui.PushItemWidth(160);
    imgui.InputText('##gvsearch', _search, 64);
    imgui.PopItemWidth();
    if imgui.IsItemHovered() then imgui.SetTooltip('Filter BOTH panes by name.'); end

    -- FILTERS: a dropdown beside the search (ticket AXI-103). The button
    -- counts the filters that are on and turns gold, so a short list never
    -- reads as missing gear.
    if vf ~= nil and type(imgui.BeginPopup) == 'function' and type(imgui.OpenPopup) == 'function'
        and type(imgui.Checkbox) == 'function' then
        local f = filters();
        local cap = levelCap();
        local nOn = vf.activeCount(f, cap);
        imgui.SameLine(0, 8);
        if nOn > 0 then imgui.PushStyleColor(ImGuiCol_Button, { 0.55, 0.45, 0.15, 1.0 }); end
        if imgui.SmallButton(((nOn > 0) and string.format('Filters (%d)', nOn) or 'Filters') .. '###gvfilt') then
            imgui.OpenPopup('##gvfiltpop');
        end
        if nOn > 0 then imgui.PopStyleColor(1); end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Choose what the Vault and Shared Vault lists show.\nNothing is moved or removed: a filter only hides rows, and the list\nsays how many it hides.');
        end
        if imgui.BeginPopup('##gvfiltpop') then
            imgui.TextColored(cDIM, 'Show in the Vault and Shared Vault lists:');

            local jobName = jobAbbr(vc.currentJob());
            local jb = { f.job };
            if imgui.Checkbox('Only gear my job can wear##gvfjob', jb) then setFilter('job', jb[1] == true); end
            if imgui.IsItemHovered() then
                imgui.SetTooltip('Hide gear your current main job cannot wear at any level.\nFollows your job when you change it.');
            end
            if jobName ~= nil then
                imgui.SameLine(0, 6);
                imgui.TextColored(cDIM, esc('(' .. jobName .. ')'));
            end

            local hqKnown = (hqPairs() ~= nil);
            local hb = { f.hq };
            if imgui.Checkbox('Hide NQ gear when I own the HQ##gvfhq', hb) then setFilter('hq', hb[1] == true); end
            if imgui.IsItemHovered() then
                imgui.SetTooltip(hqKnown
                    and 'Hide a crafted piece once your vault holds its high-quality version,\nfor example Haubergeon when you own Haubergeon +1.\n\nRings, earrings and one-handed weapons can be worn two at a time, so those\nhide only when you own TWO of the HQ. Augmented copies are never hidden.'
                    or 'This server pack has no list of high-quality pairs, so this filter hides nothing.');
            end

            imgui.TextColored(cDIM, 'Crafting and gathering gear:');
            if imgui.IsItemHovered() then
                imgui.SetTooltip('Gear for synthesis, fishing, harvesting, logging, mining, excavation and\nchocobo digging: guild aprons and rings, the Field and HELM sets and the like.');
            end
            local HOBBY_WORDS = { show = 'Show', hide = 'Hide', only = 'Only' };
            for _, v in ipairs(vf.HOBBY) do
                imgui.SameLine(0, 4);
                local on = (f.hobby == v);
                if on then imgui.PushStyleColor(ImGuiCol_Button, { 0.55, 0.45, 0.15, 1.0 }); end
                if imgui.SmallButton(HOBBY_WORDS[v] .. '###gvfhob_' .. v) then setFilter('hobby', v); end
                if on then imgui.PopStyleColor(1); end
            end

            if pk ~= nil and type(pk.slider) == 'function' then
                imgui.TextColored(cDIM, 'Level from');
                imgui.SameLine(0, 6);
                local lo = pk.slider(imgui, 'gvflo', f.lvMin, 1, cap, '%.0f', 'Hide gear below this level.', 120);
                if lo ~= nil then
                    lo = math.max(1, math.min(cap, math.floor(lo + 0.5)));
                    if lo ~= f.lvMin then
                        setFilters({ job = f.job, hq = f.hq, hobby = f.hobby, lvMin = lo, lvMax = math.max(lo, f.lvMax) });
                    end
                end
                imgui.SameLine(0, 6);
                imgui.TextColored(cDIM, 'to');
                imgui.SameLine(0, 6);
                f = filters();
                local hi = pk.slider(imgui, 'gvfhi', f.lvMax, 1, cap, '%.0f', 'Hide gear above this level.', 120);
                if hi ~= nil then
                    hi = math.max(1, math.min(cap, math.floor(hi + 0.5)));
                    if hi ~= f.lvMax then
                        setFilters({ job = f.job, hq = f.hq, hobby = f.hobby, lvMin = math.min(hi, f.lvMin), lvMax = hi });
                    end
                end
            end

            if vf.activeCount(filters(), cap) > 0 then
                if imgui.SmallButton('Clear filters##gvfclr') then setFilters(vf.defaults(cap)); end
            end
            imgui.EndPopup();
        end
    end

    -- Vault options live behind the COG at the row's right edge (Henrik,
    -- 2026-08-30: "move Vault options to a cog wheel icon right of the
    -- search bar -- edge right if possible"). The settings.png the header
    -- menu already ships; no texture (headless, or a failed load) degrades
    -- to a plain Options button so the popup is never lost.
    do
        local winW = nil;
        pcall(function() winW = imgui.GetWindowWidth(); end);
        if type(winW) == 'number' and winW > 260 then imgui.SameLine(winW - 34);
        else imgui.SameLine(0, 12); end
        local cogClicked = false;
        local tex = nil;
        pcall(function() tex = require('dlac\\ui\\filetex').handle('settings'); end);
        if tex ~= nil and type(imgui.ImageButton) == 'function' then
            cogClicked = imgui.ImageButton(tex, { 16, 16 });
        else
            cogClicked = imgui.SmallButton('Options##gvcog');
        end
        if imgui.IsItemHovered() then imgui.SetTooltip('Vault options.'); end
        if cogClicked and type(imgui.OpenPopup) == 'function' then imgui.OpenPopup('##gvoptpop'); end
        if usg ~= nil and type(imgui.BeginPopup) == 'function' and imgui.BeginPopup('##gvoptpop') then
            local s = usg.settings();
            local function settingRow(label, tip, key, options)
                imgui.TextColored(cDIM, label);
                if imgui.IsItemHovered() then imgui.SetTooltip(tip); end
                imgui.SameLine(0, 8);
                for i, o in ipairs(options) do
                    if i > 1 then imgui.SameLine(0, 4); end
                    local on = (s[key] == o.v);
                    if on then imgui.PushStyleColor(ImGuiCol_Button, { 0.55, 0.45, 0.15, 1.0 }); end
                    if imgui.SmallButton(o.l .. '###gvset_' .. key .. '_' .. o.v) then
                        usg.setSetting(key, o.v);
                        kickEngine('settings');
                    end
                    if on then imgui.PopStyleColor(1); end
                end
            end
            settingRow('Additions from sets:',
                'Auto (default): dlac pushes every VAULTED piece your sets and triggers name\ninto this job\'s layout by itself (gear in your bags never moves -- store it\nwith a Gear Vault first).\nOff: layouts change only by your own hand (the buttons here, !vault).',
                'additions', { { v = 'auto', l = 'Auto' }, { v = 'off', l = 'Off' } });
            settingRow('Removals when the wardrobes are full:',
                'Ask (default): dlac presents a list of least-used entries for you to mark.\nAuto: dlac removes least-used UNPINNED entries by itself -- pinned entries\nstill always ask.\nOff: dlac never removes; trim the layout by hand.',
                'removals', { { v = 'ask', l = 'Ask' }, { v = 'auto', l = 'Auto' }, { v = 'off', l = 'Off' } });
            imgui.EndPopup();
        end
    end

    imgui.Separator();

    local needle = string.lower(tostring(_search[1] or ''));
    local searching = (needle ~= '');
    local forceClose = (not searching) and (M._wasSearching == true);
    M._wasSearching = searching;

    -- ---- left pane: this job's layout ----
    local lc = vc.layoutCache;
    if not lc.fresh and os.clock() - _layoutAskAt > LAYOUT_ASK_GAP then
        _layoutAskAt = os.clock();
        vc.requestLayout(0);
    end
    -- What this pane KNOWS about the current job: a layout read for it,
    -- fresh or being re-read. Only an unknown job shows "(fetching...)" --
    -- a re-read keeps the last rows on screen (2026-09-30: every gear swap
    -- used to blank the pane while the layout was read again).
    local curJob = vc.currentJob();
    local knownJob = lc.stamp ~= nil and lc.job ~= nil and (curJob == nil or lc.job == curJob);
    -- HALF the window each (Henrik: "take 50% of the space, not a set
    -- amount"), split live from the available width so a resized window
    -- keeps the ratio. GetContentRegionAvail's first return is the width.
    local availW = 700;
    pcall(function()
        local w = imgui.GetContentRegionAvail();
        if type(w) == 'number' and w > 0 then availW = w; end
    end);
    imgui.BeginChild('##gvleft', { math.floor(availW * 0.5) - 6, -24 }, false);
    if uistyl ~= nil and type(uistyl.helpLabel) == 'function' then
        uistyl.helpLabel(imgui, 'Mog Wardrobe Layout', 'This is what you have in your current Mog Wardrobe for this job.\nThe Mog Wardrobe is fed gear from the Gear Vault per job, to fully\nutilize your wardrobe slots.\nGear can only move between your Gear Vault and wardrobe when you\nare in a city.\nTo add gear into the Gear Vault, stand near a Void Storage Warden NPC.', cHEAD);
    else
        imgui.TextColored(cHEAD, 'Mog Wardrobe Layout');
    end
    -- Right of the header: what is actually HAPPENING, or nothing. The 8 s
    -- countdown that sat here (2026-09-10) ran whether or not anything was
    -- pending and read as "a sync that never came" (Henrik, 2026-09-30:
    -- "the 8 second sync is confusing"); the engine is event-driven now, so
    -- the words name the work: adding, removing, saving your edits, reading.
    do
        local ra = (recon ~= nil and type(recon.activity) == 'function') and recon.activity() or nil;
        local va = (type(vc.activity) == 'function') and vc.activity() or nil;
        local words, gold = nil, false;
        if not knownJob then
            words, gold = '(fetching...)', true;
        elseif ra ~= nil and ra.adding then
            words = string.format('adding %d from your sets...', ra.adding);
        elseif ra ~= nil and ra.removing then
            words = string.format('releasing %d unused...', ra.removing);
        elseif va == 'edits' then
            words = 'saving your changes...';
        elseif va == 'layout' or not lc.fresh then
            words = 'updating...';
        end
        if words ~= nil then
            imgui.SameLine(0, 8);
            imgui.TextColored(gold and cGOLD or cDIM, words);
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('dlac keeps this layout in step with your sets and triggers by itself:\nwhen a vaulted piece your sets use is missing, it is added right away\n(gear in your bags never moves -- store it at a Gear Vault counter first).\nChanges to your ACTIVE job apply in a city; elsewhere they wait for one.');
        end
    end

    -- Where are we? The town service PREDICTS what the server's city gate
    -- will say; the evidence (a NOT_IN_CITY refusal -> cityBlocked) can only
    -- confirm it. Prediction never gates the wire -- only what this pane
    -- COMPLAINS about (Henrik's 2026-08-30 field round: "shelf is full"
    -- fired at him in the field when the real blocker was the city gate).
    local inField = false;
    pcall(function() inField = require('dlac\\feature\\location').inTown() == false; end);

    -- ---- wardrobe pressure (GV3): the banner + the marking dialog ----
    local pr = (recon ~= nil and type(recon.pressure) == 'function') and recon.pressure() or nil;
    local prWant = (pr ~= nil) and ((pr.over or 0) + (pr.waiting or 0)) or 0;

    -- OUT IN THE FIELD nothing can transfer whatever the space situation,
    -- so a full wardrobe is not a complaint and the eviction dialog would
    -- only queue refusals: one calm gold notice covers everything pending.
    local cityHeld = (recon ~= nil and type(recon.cityBlocked) == 'function' and recon.cityBlocked());
    if cityHeld or (inField and prWant > 0) then
        local wrapped = (fmt ~= nil and type(fmt.textWrapped) == 'function')
            and fmt.textWrapped or function(col, s) imgui.TextColored(col, s); end;
        wrapped(cGOLD, (prWant > 0)
            and string.format('%d piece%s from your sets %s waiting to move into your wardrobes.',
                prWant, (prWant == 1) and '' or 's', (prWant == 1) and 'is' or 'are')
            or 'Additions from your sets are waiting for a city.');
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Gear only moves between the Gear Vault and your wardrobes in a city\n(or your Mog House) -- everything pending transfers by itself when\nyou arrive. Other jobs\' layouts save from anywhere.');
        end
    end

    -- Several differently augmented copies of something your sets want, and
    -- fewer places for them: dlac does not guess which roll you meant.
    local choose = (recon ~= nil and type(recon.chooseCopy) == 'function') and recon.chooseCopy() or {};
    if #choose > 0 then
        local wrapped = (fmt ~= nil and type(fmt.textWrapped) == 'function')
            and fmt.textWrapped or function(col, s) imgui.TextColored(col, s); end;
        for _, c in ipairs(choose) do
            wrapped(cGOLD, string.format('%s: your sets want %d, and the vault holds %d copies with different augments. Choose with Add to Mog Wardrobe below.',
                nameOf(c.itemId), c.need, c.copies));
        end
    end

    if pr ~= nil and prWant > 0 and not inField then
        -- BUTTON FIRST, text wrapped under it (Henrik's screenshot: the
        -- button rode the end of a long line and clipped off the pane edge).
        -- No "shelf" in player-facing words (Henrik, 2026-08-30: "people
        -- don't know what shelf means").
        local wrapped = (fmt ~= nil and type(fmt.textWrapped) == 'function')
            and fmt.textWrapped or function(col, s) imgui.TextColored(col, s); end;
        local free = (occ.max > 0) and (occ.max - occ.used) or nil;
        local words = esc(M.pressureWords(pr, jobAbbr(vc.currentJob()), free, nameOf));
        if pr.mode == 'off' then
            wrapped(cERR, words);
            wrapped(cDIM, 'Removals are Off -- trim the layout with the Remove buttons below.');
        else
            if imgui.SmallButton((M._evictOpen and 'Hide' or 'Choose what to remove') .. '###gvevb') then
                if not M._evictOpen then
                    -- pre-tick greedily in the ranking's order (copies in
                    -- your bags first: removing one moves nothing, #230),
                    -- until BOTH the overflow and the waiting derived pieces
                    -- have room; pinned entries are NEVER pre-ticked
                    M._marks = {};
                    local freed = 0;
                    local target = (pr.over or 0) + (pr.waiting or 0);
                    for _, c in ipairs(pr.candidates) do
                        local tick = freed < target;
                        M._marks[c.key] = { tick };
                        if tick then freed = freed + c.count; end
                    end
                    for _, c in ipairs(pr.pinned) do M._marks[c.key] = { false }; end
                end
                M._evictOpen = not M._evictOpen;
            end
            wrapped(cERR, words);
        end
        -- The old advice here ("withdraw gear ... and keep using it from your
        -- bags") is what filled the reporter's layout with bag copies (#230):
        -- a Warden withdrawal never edits a layout, so the piece keeps its slot.
        wrapped(cDIM, 'Withdrawing a piece at a Void Storage Warden does not free its slot while\nthis layout still names it. To use a piece from your bags instead, right-click\nit below and choose Remove from layout and withdraw.');
        if M._evictOpen and pr.mode ~= 'off' then
            local marked, frees = 0, 0;
            local function evictRow(c, isPinned)
                local buf = M._marks[c.key] or { false };
                M._marks[c.key] = buf;
                imgui.Checkbox('##gvem' .. c.key, buf);
                imgui.SameLine(0, 6);
                imgui.TextColored(isPinned and cGOLD or (COL.USABLE or { 1, 1, 1, 1 }),
                    esc(nameOf(c.itemId)) .. (isPinned and '  [pin]' or '')
                    .. (c.bagHeld and ((c.location == 17) and '  [Recycle Bin]' or '  [In bags]') or ''));
                if imgui.IsItemHovered() then
                    local age = (usg ~= nil and usg.lastUsed(c.key)) or nil;
                    imgui.SetTooltip((c.bagHeld and 'This copy is in your bags, so its wardrobe slot sits empty.\nRemoving the entry moves nothing and frees that slot at once.\n' or '')
                        .. (c.assigned and 'Your sets still name this piece.\n' or 'Nothing in your sets names this piece.\n')
                        .. (age ~= nil and os.date('Last seen worn: %Y-%m-%d', age) or 'Never seen worn.')
                        .. (isPinned and '\nPINNED: only you may remove it -- ticking it here is that permission.' or ''));
                end
                if buf[1] then marked = marked + 1; frees = frees + c.count; end
            end
            for _, c in ipairs(pr.candidates) do evictRow(c, false); end
            for _, c in ipairs(pr.pinned) do evictRow(c, true); end
            if marked > 0 then
                if imgui.SmallButton(string.format('Remove marked (%d, frees %d)###gvevgo', marked, frees)) then
                    local all = {};
                    for _, c in ipairs(pr.candidates) do all[#all + 1] = c; end
                    for _, c in ipairs(pr.pinned) do all[#all + 1] = c; end
                    local tomb = {};
                    for _, c in ipairs(all) do
                        local buf = M._marks[c.key];
                        if buf ~= nil and buf[1] then
                            -- a removed SET-WANTED entry is tombstoned, or the
                            -- additions engine re-adds it on the next beat
                            -- (the 2026-08-27 tug-of-war field round)
                            if c.assigned and usg ~= nil then
                                tomb[#tomb + 1] = usg.keyOf(c.itemId, nil);
                            end
                            layoutEdit({ job = 0, verb = vc.verb.REMOVE, itemId = c.itemId, instanceId = c.instanceId, ordinal = c.ordinal,
                                         count = 0, hint = 0, pinned = false, identity = c.identity },
                                nameOf(c.itemId) .. ' removed from the layout');
                        end
                    end
                    if #tomb > 0 and usg ~= nil then pcall(usg.exclude, tomb); end
                    kickEngine('bench');
                    M._evictOpen = false;
                    M._marks = {};
                end
            else
                imgui.TextColored(cDIM, 'Mark entries to remove; least-used come pre-marked.');
            end
        end
        imgui.Separator();
    elseif M._evictOpen then
        M._evictOpen = false;   -- pressure resolved: the dialog closes itself
        M._marks = {};
    end

    if type(vc.instanceMode) == 'function' and vc.instanceMode() then
        local reviewCount = 0;
        for _, e in ipairs(lc.entries or {}) do if e.kind == 2 then reviewCount = reviewCount + 1; end end
        if reviewCount > 0 and imgui.TreeNode('Needs review (' .. reviewCount .. ')##gvreview') then
            imgui.TextWrapped('Choose the copy this job should use, or dismiss the old entry. Missing entries use no wardrobe space.');
            for _, e in ipairs(lc.entries or {}) do
                if e.kind == 2 then
                    local title = nameOf(e.itemId) .. (e.state == 2 and ' -- missing' or ' -- choose a copy');
                    if e.pinned then title = title .. ' [pinned]'; end
                    if imgui.TreeNode(title .. '##gvreview' .. e.ordinal) then
                        local aug = augTextOf(e.identity);
                        if aug then imgui.TextWrapped('Saved augments: ' .. esc(aug)); end
                        local candidates = vc.bindingCandidates(e.itemId);
                        for _, candidate in ipairs(candidates) do
                            local label = candidate.where .. ' copy #' .. candidate.instanceId;
                            local currentAug = augTextOf(candidate.identity);
                            if currentAug then imgui.TextWrapped(esc(currentAug)); end
                            if lc.fresh and vc.mirror.fresh and not vc.layoutBusy()
                                and imgui.SmallButton('Use ' .. label .. '##gvbind' .. e.ordinal .. ':' .. candidate.instanceId) then
                                layoutEdit({ job = lc.job, verb = vc.verb.BIND, selector = 2,
                                    itemId = e.itemId, ordinal = e.ordinal, instanceId = candidate.instanceId },
                                    nameOf(e.itemId) .. ' linked to the selected copy');
                            end
                        end
                        if #candidates == 0 then imgui.TextWrapped('No available copy yet. Store it in the vault, or wait for wardrobe lookup.'); end
                        local key = 'review' .. e.ordinal;
                        local armed = e.pinned and confirmArmed(key);
                        if lc.fresh and not vc.layoutBusy() and imgui.SmallButton((armed and 'Sure?' or 'Dismiss entry') .. '##gvdismiss' .. e.ordinal) then
                            if e.pinned and not armed then _confirm = { key = key, at = os.clock() };
                            else
                                layoutEdit({ job = lc.job, verb = vc.verb.REMOVE, selector = 2,
                                    itemId = e.itemId, ordinal = e.ordinal }, nameOf(e.itemId) .. ' old entry dismissed');
                            end
                        end
                        imgui.TreePop();
                    end
                end
            end
            imgui.TreePop();
        end
        if vc.lost and #vc.lost.entries > 0 and imgui.TreeNode('Removed or replaced copies##gvlost') then
            for _, e in ipairs(vc.lost.entries) do
                local reason = e.state == 2 and ('replaced by copy #' .. e.replacedBy)
                    or (e.state == 3 and 'identity needs review after rebuild' or 'no longer owned');
                imgui.TextWrapped(nameOf(e.itemId) .. ' #' .. e.instanceId .. ': ' .. reason);
            end
            imgui.TreePop();
        end
    end

    local lv = knownJob and filterView(layoutView(), needle) or { grouped = {}, total = 0 };
    if lv.total > 0 then
        renderTree(lv, 'L', searching, forceClose, level, COL, function(e)
            if e.pendingAdd then
                -- YOUR add, on its way: shown now, confirmed by the next read
                return {
                    key = 'Lp' .. tostring(e.sortKey),
                    nameColor = cDIM,
                    augOf = function() return isAugmented(e.identity) and augTextOf(e.identity) or nil; end,
                    tags = function()
                        imgui.SameLine(0, 8);
                        imgui.TextColored(cDIM, 'adding...');
                    end,
                };
            end
            local outside = (e.instanceId or 0) > 0 and e.kind == 0 and e.state == 2;
            local recycled = outside and e.location == 17;
            return {
                key = 'L' .. tostring(e.sortKey),
                context = true,
                nameColor = outside and cGOLD or nil,
                warningTag = recycled and '[Recycle Bin]' or nil,
                warning = recycled and ('You discarded this copy, but it is still recoverable from the Recycle Bin.\n'
                    .. 'It remains assigned to this job\'s layout and cannot be fetched by the vault.\n'
                    .. 'Recover it to Inventory, then Store it at a Void Storage Warden to use it again.\n'
                    .. 'Remove the layout entry if you no longer want it assigned.')
                    or outside and ('This copy is in your bags, outside the Gear Vault and Mog Wardrobes.\n'
                    .. 'It is still assigned to this job\'s layout and keeps a wardrobe slot, which stays\n'
                    .. 'empty: the vault cannot fetch it from your bags.\n'
                    .. 'Store this copy at a Void Storage Warden to make it available again;\n'
                    .. 'you do not need to add it again.\n'
                    .. 'To keep using it from your bags instead, Remove the entry to free its slot.') or nil,
                augOf = function() return isAugmented(e.identity) and augTextOf(e.identity) or nil; end,
                tags = function()
                    local count = counts.count(e, e.rec);
                    if count > 1 then
                        imgui.SameLine(0, 6);
                        imgui.TextColored(cDIM, 'x' .. count);
                    end
                    if isAugmented(e.identity) then
                        imgui.SameLine(0, 8);
                        imgui.TextColored(cGOLD, '[aug]');
                        -- no tooltip of its own: the ROW hover already shows
                        -- the card with the Aug: line (a second card doubled
                        -- the box -- Henrik's screenshot)
                    end
                end,
                buttons = function(hot, b1, b2)
                    imgui.SameLine(b1);
                    local pinLabel = (e.pinned and 'Unpin' or 'Pin') .. '##gvp' .. tostring(e.sortKey);
                    if e.pinned then imgui.PushStyleColor(ImGuiCol_Button, { 0.55, 0.45, 0.15, 1.0 }); end
                    if imgui.SmallButton(pinLabel) then
                        layoutEdit({ job = 0, verb = vc.verb.PIN, instanceId = e.instanceId, ordinal = e.ordinal, itemId = e.itemId, count = e.count,
                                     hint = e.hint or 0, pinned = not e.pinned, identity = e.identity },
                            e.pinned and (e.name .. ' unpinned') or (e.name .. ' pinned -- automations must ask before touching it'));
                    end
                    if e.pinned then imgui.PopStyleColor(1); end
                    if imgui.IsItemHovered() then
                        hot();
                        imgui.SetTooltip(e.pinned
                            and 'Pinned (soft-locked): no automation may remove this entry without asking.\nClick to release the pin.'
                            or  'Pin (soft-lock) this entry: dlac\'s own automation must ask you before\nremoving it, even in space-pressure cleanups.');
                    end
                    imgui.SameLine(b2);
                    local rkey = 'rm' .. tostring(e.sortKey);
                    local armed = e.pinned and confirmArmed(rkey);
                    if armed then imgui.PushStyleColor(ImGuiCol_Button, { 0.75, 0.25, 0.20, 1.0 }); end
                    if imgui.SmallButton((armed and 'Sure?' or 'Remove') .. '##gvr' .. tostring(e.sortKey)) then
                        local wornNow = (recon ~= nil and type(recon.wornNow) == 'function') and recon.wornNow() or {};
                        if not counts.isBagHeld(e)
                            and (wornNow[e.itemId] or wornNow['i:' .. tostring(e.instanceId)]) then
                            -- an equipped piece cannot leave the shelf: the
                            -- apply skips ITEM_LOCKED, so removing its entry
                            -- only desyncs the layout (Henrik's field round).
                            -- A copy in your bags is not on it: its entry
                            -- goes, worn or not, and nothing moves (#230).
                            noteResult(e.name .. ' is equipped right now -- unequip it first, then remove', true);
                        elseif e.pinned and not armed then
                            _confirm = { key = rkey, at = os.clock() };
                        else
                            _confirm = nil;
                            if usg and usg.clearManual then usg.clearManual(lc.job, e); end
                            -- removing the plain copy of a SET-WANTED id is
                            -- tombstoned, or the engine re-adds it next beat
                            if usg ~= nil and ((e.instanceId or 0) > 0 or e.identity == ZERO24) then
                                local der = (recon ~= nil and type(recon.derivedIds) == 'function')
                                    and recon.derivedIds() or {};
                                if der[e.itemId] then
                                    pcall(usg.exclude, { usg.keyOf(e.itemId, nil) });
                                end
                            end
                            layoutEdit({ job = 0, verb = vc.verb.REMOVE, instanceId = e.instanceId, ordinal = e.ordinal, itemId = e.itemId, count = 0,
                                         hint = 0, pinned = false, identity = e.identity },
                                e.name .. ' removed from the layout');
                        end
                    end
                    if armed then imgui.PopStyleColor(1); end
                    if imgui.IsItemHovered() then
                        hot();
                        imgui.SetTooltip(e.pinned
                            and 'Remove this PINNED entry -- takes a second click to confirm.\nThe piece itself stays in the vault; only the layout forgets it.'
                            or  'Remove from this job\'s layout. The piece stays in the vault;\nyour wardrobes drop it at the next job change or live edit.');
                    end
                end,
            };
        end);
    elseif knownJob then
        imgui.TextColored(cDIM, searching and 'Nothing in the layout matches.'
            or 'Nothing here yet -- add gear to your Mog Wardrobe layout:\neither from the Vault tab (Add to Mog Wardrobe),\nor let dlac add automatically based on your built sets\n(see settings, the cog wheel).');
    end

    -- WAITING FOR ROOM (Henrik's 2026-08-27 "limbo" round: pieces the
    -- engine holds back for space were invisible until they materialised
    -- after a removal). Named here, gold: they belong to the layout the
    -- moment room appears; Bench one to stop wanting it instead.
    if pr ~= nil and pr.waitingItems ~= nil and #pr.waitingItems > 0 then
        imgui.PushStyleColor(ImGuiCol_Text, cGOLD);
        local wOpen = imgui.CollapsingHeader(string.format('Waiting for room (%d)###gvwait', #pr.waitingItems));
        imgui.PopStyleColor(1);
        -- the explanation is a HOVER, not free text (Henrik, 2026-08-30)
        if imgui.IsItemHovered() then
            imgui.SetTooltip('These items are queued up to be added to your wardrobe layout.\nIf space is available and you enter a city, these will automatically\nbe added.');
        end
        if wOpen then
            for _, wI in ipairs(pr.waitingItems) do
                imgui.TextColored(COL.USABLE or { 1, 1, 1, 1 }, esc(nameOf(wI.itemId))
                    .. ((wI.need or 1) > 1 and (' x' .. wI.need) or ''));
                imgui.SameLine(0, 10);
                if imgui.SmallButton('Bench##gvwb' .. tostring(wI.itemId)) then
                    if usg ~= nil then
                        if wI.instanceId then usg.clearManual(lc.job, wI); end
                        pcall(usg.exclude, { usg.keyOf(wI.itemId, nil) });
                        kickEngine('bench');
                        noteResult(nameOf(wI.itemId) .. ' benched -- dlac stops trying to shelve it', false);
                    end
                end
                if imgui.IsItemHovered() then
                    imgui.SetTooltip('Stop wanting this in your wardrobes -- it moves to the Bench below,\nand Restore brings it back any time.');
                end
            end
        end
    end

    -- THE BENCH (Henrik's 2026-08-27 design round: exclusions must be
    -- visible and one click from coming back). Set-wanted pieces the player
    -- removed sit here BY NAME; Restore clears the tombstone and the
    -- engine re-adds the piece the moment the shelf has room -- his "only
    -- re-add when space is available", with the CHOICE remembered.
    if usg ~= nil and usg.excludedCount() > 0 then
        -- The header carries the ACTIONABLE fact -- free shelf slots mean a
        -- Restore would land right now -- and lights GOLD when that is true
        -- (the Inventory tab's lights-up language; Henrik's 2026-08-27 note:
        -- "clearly show something should be done").
        local free = (recon ~= nil and type(recon.freeSlots) == 'function') and recon.freeSlots() or nil;
        local actionable = (free ~= nil and free > 0);
        local benchLabel = string.format('Benched (%d)%s###gvbench', usg.excludedCount(),
            (free ~= nil) and string.format(' -- %d wardrobe slot%s free', free, (free == 1) and '' or 's') or '');
        if actionable then imgui.PushStyleColor(ImGuiCol_Text, cGOLD); end
        local benchOpen = imgui.CollapsingHeader(benchLabel);
        if actionable then imgui.PopStyleColor(1); end
        if benchOpen then
            imgui.TextColored(cDIM, 'Removed by you; dlac will not re-add these by itself.');
            for _, b in ipairs(usg.excludedList()) do
                imgui.TextColored(COL.USABLE or { 1, 1, 1, 1 }, esc(nameOf(b.itemId)));
                imgui.SameLine(0, 10);
                if imgui.SmallButton('Restore##gvrb' .. b.key) then
                    usg.unexclude(b.key);
                    kickEngine('restore');
                    noteResult(nameOf(b.itemId) .. ' restored -- it rejoins the layout when your wardrobes have room', false);
                end
                if imgui.IsItemHovered() then
                    imgui.SetTooltip('Let dlac add this back -- it returns to the layout on the next\nbeat if your wardrobes have room, and waits (visibly) if not.');
                end
                -- Exclusions can cover an item type or one specific copy.
                -- Offer each matching vault row separately so augmented
                -- copies retain their identity through the normal withdraw.
                if vc.mirror.fresh then
                    for _, row in ipairs(vc.mirror.rows) do
                        if row.itemId == b.itemId and (b.key == usg.keyOf(b.itemId, nil)
                            or b.key == usg.keyOf(row.itemId, row.identity, row.instanceId)
                            or b.key == usg.keyOf(row.itemId, row.identity)) then
                            imgui.SameLine(0, 10);
                            if imgui.SmallButton('To inventory##gvbi' .. b.key .. ':' .. tostring(row.rowId)) then
                                withdrawRow(row);
                            end
                            if imgui.IsItemHovered() then
                                local aug = augTextOf(row.identity);
                                imgui.SetTooltip(esc('Move this copy to your inventory (at a Gear Vault).\n'
                                    .. 'It stays benched; dlac will not re-add it to your wardrobes.'
                                    .. ((aug ~= nil) and ('\n' .. aug) or '')));
                            end
                        end
                    end
                end
            end
        end
    end
    imgui.EndChild();

    imgui.SameLine(0, 10);

    -- ---- right pane: Vault | Inventory sub-tabs (Henrik, 2026-08-26) ----
    imgui.BeginChild('##gvright', { -1, -24 }, false);

    local invList = inventoryStorable();
    local nowClock = os.clock();
    local reentered = (nowClock - _sub.lastSeen) > 1.0;
    _sub.lastSeen = nowClock;
    if reentered and #invList > 0 then
        -- auto-switch attempt: opening the Gear Vault tab with storable gear
        -- lands you on Inventory, ready to Store (see _sub's comment)
        _sub.want = 3;
    end

    -- "12 hidden by filters [Show all]" above a filtered list: what a filter
    -- holds back is always named and one click away.
    local function hiddenLine(v, idp)
        local n = v.hidden or 0;
        if n <= 0 then return; end
        imgui.TextColored(cGOLD, string.format('%d hidden by filters', n));
        imgui.SameLine(0, 8);
        if imgui.SmallButton('Show all##gvfall' .. idp) then setFilters(vf.defaults(levelCap())); end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Turn every filter off. The Filters button beside the search sets them again.');
        end
    end

    local function renderVaultTab()
        local vv = filteredView('V', vaultView(), needle);
        hiddenLine(vv, 'V');
        if vv.total > 0 then
            renderTree(vv, 'V', searching, forceClose, level, COL, function(e)
                return {
                    key = 'V' .. tostring(e.rowId),
                    context = 'vault',
                    augOf = function() return isAugmented(e.identity) and augTextOf(e.identity) or nil; end,
                    tags = function()
                        if e.qty > 1 then
                            imgui.SameLine(0, 6);
                            imgui.TextColored(cDIM, 'x' .. e.qty);
                        end
                        if isAugmented(e.identity) then
                            imgui.SameLine(0, 8);
                            imgui.TextColored(cGOLD, '[aug]');
                            -- no tooltip of its own: the row hover carries it
                        end
                        if usg ~= nil and usg.isExcluded(usg.keyOf(e.itemId, nil)) then
                            imgui.SameLine(0, 8);
                            imgui.TextColored(cDIM, '[excluded]');
                            if imgui.IsItemHovered() then
                                imgui.SetTooltip('You removed this from the layout, so dlac will not add it back\nby itself. Add to Mog Wardrobe puts it back and clears this.');
                            end
                        end
                        if svm ~= nil and svm.isSharingRow(e.rowId) then
                            imgui.SameLine(0, 8);
                            imgui.TextColored(cDIM, 'sharing...');
                        end
                    end,
                    b1w = 210,   -- room for the named action (was 'Layout' -- jargon)
                    buttons = function(hot, b1, b2)
                        imgui.SameLine(b1);
                        local admission = vc.layoutAddState(e.itemId, e.identity, e.instanceId);
                        local have, units = 0, admission.reserved;
                        for _, entry in ipairs(admission.entries or {}) do
                            units = units + counts.count(entry, recOf(entry.itemId));
                            if ((e.instanceId or 0) > 0 and entry.instanceId == e.instanceId)
                                or ((e.instanceId or 0) == 0 and entry.itemId == e.itemId and (entry.identity or ZERO24) == (e.identity or ZERO24)) then
                                have = have + (entry.count or 1);
                            end
                        end
                        local present = have >= ((e.instanceId or 0) > 0 and 1 or (counts.limit(e.rec) or math.huge));
                        local full = occ.max > 0 and units >= occ.max;
                        if admission.pending or M._overlay[vc.entryKey(e)] ~= nil then
                            imgui.TextColored(cDIM, 'Adding...');
                        elseif not admission.ready then
                            imgui.TextColored(cDIM, 'Reading layout...');
                        elseif present then
                            imgui.TextColored(cDIM, 'In Mog Wardrobe');
                        elseif full then
                            imgui.TextColored(cDIM, 'Mog Wardrobe full');
                        elseif imgui.SmallButton('Add to Mog Wardrobe##gvl' .. tostring(e.rowId)) then
                            -- a manual add is the player overruling their own
                            -- removal: clear the tombstone first
                            if usg ~= nil then pcall(usg.unexclude, usg.keyOf(e.itemId, nil)); end
                            layoutEdit({ job = 0, verb = vc.verb.ADD, instanceId = e.instanceId, itemId = e.itemId, count = 1,
                                         hint = 0, pinned = true, identity = e.identity },
                                e.name .. ' added and pinned to this job\'s layout');
                        end
                        if imgui.IsItemHovered() then
                            hot();
                            imgui.SetTooltip('Add and pin THIS copy (augments included) to your current main job\'s\nMog Wardrobe layout. The pin keeps automatic cleanup from returning it.\nLive in a city (or your Mog House); refused in the field.');
                        end
                        imgui.SameLine(b2);
                        if imgui.SmallButton('Withdraw##gvw' .. tostring(e.rowId)) then
                            withdrawRow(e);
                        end
                        if imgui.IsItemHovered() then
                            hot();
                            imgui.SetTooltip('Move this to your inventory (at a Gear Vault).');
                        end
                    end,
                };
            end);
        elseif (vv.hidden or 0) == 0 then
            imgui.TextColored(cDIM, (vc.mirror.stamp == nil) and 'The vault has not synced yet -- try Sync.'
                or (searching and 'Nothing in the vault matches.' or 'The vault is empty.'));
        end
    end

    local function renderInvTab()
        -- FLAT list, no category tree (Henrik: "skip the categories in
        -- Inventory, it can't hold that much anyway") -- highest level first,
        -- the same two-row rows as everywhere else.
        local shown = {};
        for _, r in ipairs(invList) do
            if needle == '' or string.find(string.lower(r.name), needle, 1, true) ~= nil then
                shown[#shown + 1] = r;
            end
        end
        table.sort(shown, byLevel);
        -- No [wanted] tags and no Store-wanted shortcut any more (Henrik,
        -- 2026-08-30: "it's confusing, people need to realize themselves
        -- that they need to add gear into vault for mog wardrobe usage") --
        -- the pane just lists what is storable and lets the player curate.
        if #shown > 0 then
            if imgui.SmallButton(string.format('Store all (%d)##gvsa', #shown)) then
                storeRows(shown);
            end
            if imgui.IsItemHovered() then
                imgui.SetTooltip('Deposit every listed piece into the Gear Vault.\nWorks at a Gear Vault. Equipped pieces and\nduplicates are refused per item and stay in your bags\n(a worn piece has its own Unequip & Store button).');
            end
            imgui.SameLine(0, 10);
            imgui.TextColored(cDIM, 'Storable gear in your inventory:');
            -- ONE row per piece here (the hover card carries the stats), with
            -- every Store button flush against the right edge so they line up
            -- in a clean column.
            local btnCol = 340;
            pcall(function()
                local w = imgui.GetWindowWidth();
                if type(w) == 'number' and w > 120 then btnCol = w - 62; end
            end);
            -- Each row rides an invisible full-row Selectable (the Sets-tab /
            -- alternatives idiom): hovering ANYWHERE on the row -- the Store
            -- button included -- highlights the whole line, so the eye can
            -- pair a name with its far-right button without aiming at the
            -- text. The button sits OUTSIDE the Selectable (the automationsui
            -- law: two click targets never share a pixel), so its hover
            -- cannot light the Selectable natively -- instead LAST frame's
            -- hot row renders selected=true (the Header fill), a one-frame
            -- lag no eye can see. Row hover shows the item card; button
            -- hover keeps its own words.
            local hotNow = nil;
            -- a WORN row's button is 'Unequip & Store' (right-aligned to the
            -- same edge as the plain Store column) and the row says which
            -- slot it is on, so the eye knows why the button differs
            local wornMap = wornAtSlot();
            local unequipLabel = 'Unequip & Store';
            local unequipCol = math.max(60, btnCol - (textW(unequipLabel) - textW('Store')));
            for _, e in ipairs(shown) do
                local worn = wornMap[e.container * 256 + e.slot];
                if icons ~= nil and type(icons.renderIcon) == 'function' then
                    pcall(icons.renderIcon, e.itemId, 18);
                    imgui.SameLine(0, 6);
                end
                -- explicit width: Selectable does NOT speak the child-window
                -- "-1 = fill" convention -- a negative collapses it to a stub
                -- (the sliver Henrik's screenshot caught)
                pcall(function() imgui.SetNextItemAllowOverlap(); end);
                imgui.Selectable('##gvirow' .. tostring(e.slot), M._hotRow == e.slot,
                    ImGuiSelectableFlags_None or 0, { math.max(60, btnCol + 20), 18 });
                local rowHovered = imgui.IsItemHovered();
                imgui.SameLine(26);
                imgui.TextColored(COL.USABLE or { 1, 1, 1, 1 }, esc(e.name));
                if e.rec ~= nil then
                    imgui.SameLine(0, 8);
                    imgui.TextColored(COL.LEVEL or cDIM, string.format('Lv%d', e.rec.Level or 0));
                end
                if e.qty > 1 then
                    imgui.SameLine(0, 6);
                    imgui.TextColored(cDIM, 'x' .. e.qty);
                end
                local pend = M._pendingStore;
                local pendingHere = (pend ~= nil and pend.e.container == e.container and pend.e.slot == e.slot);
                if pendingHere then
                    -- the unequip is out; the deposit leaves once the client
                    -- shows the piece off (pumpPending) -- the button says so
                    -- and takes no click
                    imgui.SameLine(0, 6);
                    imgui.TextColored(cDIM, esc('[worn: ' .. tostring(worn and worn.label or '?') .. ']'));
                    imgui.SameLine(unequipCol);
                    imgui.SmallButton('Storing...##gvus' .. tostring(e.slot));
                elseif M._storing[e.container * 256 + e.slot] then
                    -- the deposit is out: say so from the click, not after
                    -- the answer (the row leaves when the server has it)
                    imgui.SameLine(btnCol);
                    imgui.TextColored(cDIM, 'Storing...');
                elseif worn ~= nil then
                    imgui.SameLine(0, 6);
                    imgui.TextColored(cDIM, esc('[worn: ' .. tostring(worn.label) .. ']'));
                    imgui.SameLine(unequipCol);
                    if imgui.SmallButton(unequipLabel .. '##gvus' .. tostring(e.slot)) then
                        unequipAndStore(e, worn);
                    end
                else
                    imgui.SameLine(btnCol);
                    if imgui.SmallButton('Store##gvs' .. tostring(e.slot)) then
                        storeRows({ e });
                    end
                end
                local btnHovered = imgui.IsItemHovered();
                if rowHovered or btnHovered then hotNow = e.slot; end
                if btnHovered then
                    imgui.SetTooltip(pendingHere and 'Taking it off -- the deposit follows once the game shows it unequipped.'
                        or (worn ~= nil)
                        and 'Take this off, then deposit it into the Gear Vault (at a Gear Vault).\nThe deposit waits until the game itself shows the piece unequipped.'
                        or  'Deposit this into the Gear Vault (at a Gear Vault).');
                elseif rowHovered then
                    showCard(e.rec, e.name);
                end
            end
            M._hotRow = hotNow;
        else
            imgui.TextColored(cDIM, searching and 'Nothing in your inventory matches.'
                or 'No storable gear in your inventory.');
        end
    end

    -- THE SHARED VAULT (Group Ironman): what your group shares, each piece
    -- with who shared it and a Take button, then the unworn wardrobe gear you
    -- can share; a piece in your Gear Vault is shared from the Vault tab's
    -- right-click menu. One piece per click. Drawing this tab is what reads
    -- the shelf: once when it opens, again when the server says it moved
    -- (vaultclient's Shared Vault section) -- never on a clock.
    local function idleTip()
        if imgui.IsItemHovered() then
            imgui.SetTooltip('One piece at a time: wait for the last one to finish (or answer its question).');
        end
    end
    local function renderSharedTab()
        vc.noteShelfView();
        local addOnly = type(vc.shelfAddOnly) == 'function' and vc.shelfAddOnly();
        if addOnly then
            imgui.TextColored(cGOLD, 'You\'ve left this group.');
            imgui.SameLine(0, 8);
            imgui.TextColored(cDIM, 'For now you can still share gear with it, but you can\'t take any.');
        end
        local members = svm.memberLine();
        if members ~= '' then
            imgui.TextColored(cDIM, esc('Your group: ' .. members));
            if imgui.IsItemHovered() then
                imgui.SetTooltip('Gear any member shares waits here for the whole group.\nTake moves a piece into your own Gear Vault; Share moves one of yours here.\nBoth work at a Gear Vault, one piece at a time.');
            end
        end
        if type(vc.shelfFailed) == 'function' and vc.shelfFailed() then
            if members ~= '' then imgui.SameLine(0, 12); end
            imgui.TextColored(cGOLD, '[Shared Vault unreachable]');
            if imgui.IsItemHovered() then
                imgui.SetTooltip('The last read of the Shared Vault got no answer. The list shows the last one\nthat did; reopening this tab asks again. /dl vault says why.');
            end
        elseif type(vc.shelfReading) == 'function' and vc.shelfReading() and (vc.shelf or {}).stamp ~= nil then
            if members ~= '' then imgui.SameLine(0, 12); end
            imgui.TextColored(cDIM, 'updating...');
        end
        local sv = filteredView('S', shelfView(), needle);
        hiddenLine(sv, 'S');
        if sv.total > 0 then
            renderTree(sv, 'S', searching, forceClose, level, COL, function(e)
                return {
                    key = 'S' .. tostring(e.rowId),
                    augOf = function() return isAugmented(e.identity) and augTextOf(e.identity) or nil; end,
                    tags = function()
                        if isAugmented(e.identity) then
                            imgui.SameLine(0, 8);
                            imgui.TextColored(cGOLD, '[aug]');
                        end
                        if e.sharer ~= nil then
                            imgui.SameLine(0, 8);
                            imgui.TextColored(cDIM, esc('from ' .. e.sharer));
                        end
                    end,
                    buttons = function(hot, b1, b2)
                        imgui.SameLine(b2);
                        if addOnly then
                            imgui.TextColored(cDIM, 'Take');
                            if imgui.IsItemHovered() then
                                hot();
                                imgui.SetTooltip('You left this group: you can share with it for a while, but not take.');
                            end
                            return;
                        end
                        if svm.isTaking(e.rowId) then
                            imgui.TextColored(cDIM, 'Taking...');
                        elseif svm.busy() then
                            imgui.TextColored(cDIM, 'Take');
                            idleTip();
                        elseif imgui.SmallButton('Take##gvst' .. tostring(e.rowId)) then
                            svm.take(e);
                        end
                        if imgui.IsItemHovered() then
                            hot();
                            if not svm.busy() then
                                imgui.SetTooltip('Move this piece into your own Gear Vault (at a Gear Vault).');
                            end
                        end
                    end,
                };
            end);
        elseif (sv.hidden or 0) == 0 then
            imgui.TextColored(cDIM, ((vc.shelf or {}).stamp == nil) and 'Reading the Shared Vault...'
                or (searching and 'Nothing in the Shared Vault matches.' or 'Nothing is shared yet.'));
        end

        local wd = {};
        for _, p in ipairs(wardrobeShareable()) do
            if needle == '' or string.find(string.lower(p.name), needle, 1, true) ~= nil then wd[#wd + 1] = p; end
        end
        if #wd > 0 then
            table.sort(wd, byLevel);
            if imgui.CollapsingHeader(string.format('Share from your Mog Wardrobes (%d)###gvsvw', #wd)) then
                for _, p in ipairs(wd) do
                    renderRow(p, level, COL, {
                        key = 'W' .. tostring(p.sortKey),
                        -- two copies of one piece can differ: say which one this is
                        augOf = function() return isAugmented(p.identity) and augTextOf(p.identity) or nil; end,
                        tags = function()
                            if isAugmented(p.identity) then
                                imgui.SameLine(0, 8);
                                imgui.TextColored(cGOLD, '[aug]');
                            end
                        end,
                        buttons = function(hot, b1, b2)
                            imgui.SameLine(b2);
                            if svm.isSharingSlot(p.container, p.slot) then
                                imgui.TextColored(cDIM, 'Sharing...');
                            elseif svm.busy() then
                                imgui.TextColored(cDIM, 'Share');
                                idleTip();
                            elseif imgui.SmallButton('Share##gvsw' .. tostring(p.sortKey)) then
                                svm.shareWardrobe(p);
                            end
                            if imgui.IsItemHovered() then
                                hot();
                                if not svm.busy() then
                                    imgui.SetTooltip('Share this piece with your group (at a Gear Vault). It leaves your\nMog Wardrobe and any job layout that uses it; you are asked first.');
                                end
                            end
                        end,
                    });
                end
            end
        end
        imgui.TextColored(cDIM, 'To share a piece from your Gear Vault, right-click it in the Vault tab.');
    end

    -- Fixed order: Vault, then Inventory. The auto-switch is a held
    -- SetSelected flag on Inventory (see _sub's comment); a binding that
    -- drops the flag simply leaves the player one click from the gold tab.
    if imgui.BeginTabBar('##gvsub') then
        -- the count is the header's old "N pieces stored" sentence, demoted
        -- to the fun-stat seat the Inventory tab already uses
        if imgui.BeginTabItem(string.format('Vault (%d)###gvtv', vaultN)) then
            renderVaultTab();
            imgui.EndTabItem();
        end
        local n = #invList;
        if n > 0 then imgui.PushStyleColor(ImGuiCol_Text, cGOLD); end
        local label = string.format('Inventory (%d)###gvti', n);
        local open;
        if _sub.want > 0 then
            _sub.want = _sub.want - 1;
            local ok, o = pcall(imgui.BeginTabItem, label, nil, ImGuiTabItemFlags_SetSelected or 2);
            if ok then
                open = (o and true or false);
            else
                open = (imgui.BeginTabItem(label) and true or false);
                _sub.want = 0;   -- the shape is refused on this binding: stop asking
            end
            if open then _sub.want = 0; end
        else
            open = (imgui.BeginTabItem(label) and true or false);
        end
        if n > 0 then imgui.PopStyleColor(1); end
        if open then
            renderInvTab();
            imgui.EndTabItem();
        end
        -- Group Ironman's Shared Vault: only while the server offers it and
        -- the character is in a group (S12 rule 7) -- hidden on older servers.
        if shelfOn and imgui.BeginTabItem(string.format('Shared Vault (%d)###gvtsv', svm.count())) then
            renderSharedTab();
            imgui.EndTabItem();
        end
        imgui.EndTabBar();
    end
    imgui.EndChild();

    -- Both popup calls share the parent window scope, like the floating menus.
    if _openLayoutMenu then
        _layoutMenu, _openLayoutMenu = _openLayoutMenu, nil;
        -- ask which copy sits in that bag slot now: the answer is usually in
        -- before the pick, so the pick acts at once
        local m = _layoutMenu;
        if (m.instanceId or 0) > 0 and (m.state or 0) ~= 0 and m.location ~= nil and m.slot ~= nil then
            vc.instanceAt(m.location, m.slot, m.itemId);
        end
        imgui.OpenPopup('##gv-layout-actions');
    end
    if imgui.BeginPopup('##gv-layout-actions') then
        if imgui.Selectable('Remove from layout and withdraw') and _layoutMenu then
            M.retireLayoutEntry(_layoutMenu, true, true);
            imgui.CloseCurrentPopup();
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Take this copy out of this job\'s layout and withdraw it to Inventory, which\nfrees its wardrobe slot. Your sets keep it, so dlac still equips it from your bags.\nStand at a Gear Vault. Other jobs\' layouts still name it and keep a slot for it.');
        end
        if imgui.Selectable('Remove from sets and withdraw from gear vault') and _layoutMenu then
            M.retireLayoutEntry(_layoutMenu, true);
            imgui.CloseCurrentPopup();
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Remove this copy from this job\'s sets and layout, then withdraw it to Inventory.\nStand at a Gear Vault. Other jobs are unchanged.');
        end
        if imgui.Selectable('Remove from sets and send to gear vault') and _layoutMenu then
            M.retireLayoutEntry(_layoutMenu);
            imgui.CloseCurrentPopup();
        end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('Remove this copy\'s references from the current job\'s sets and release its layout assignment.\nOther jobs are unchanged. Generic references to this item are removed too.');
        end
        imgui.EndPopup();
    end
    if _openVaultMenu then
        _vaultMenu, _openVaultMenu = _openVaultMenu, nil;
        imgui.OpenPopup('##gv-vault-actions');
    end
    if imgui.BeginPopup('##gv-vault-actions') then
        if imgui.Selectable('Add to Mog Wardrobe on all MW Layouts') and _vaultMenu then
            M.addToAllLayouts(_vaultMenu);
            imgui.CloseCurrentPopup();
        end
        if imgui.Selectable('Add to Mog Wardrobe on MW Layouts of jobs that can use it') and _vaultMenu then
            M.addToUsableLayouts(_vaultMenu);
            imgui.CloseCurrentPopup();
        end
        if imgui.IsItemHovered() and _vaultMenu then
            local ids = M.usableJobIds(_vaultMenu.itemId);
            if ids == nil then
                imgui.SetTooltip('dlac does not know which jobs can use this piece, so this adds it nowhere.');
            elseif #ids == 22 then
                imgui.SetTooltip('Every job can use this piece, so this is the same as all MW Layouts.');
            else
                local names = {};
                for i, id in ipairs(ids) do names[i] = jobAbbr(id) or tostring(id); end
                imgui.SetTooltip(esc('Pin this copy in the layout of each job that can use it:\n'
                    .. table.concat(names, ', ') .. '.'));
            end
        end
        -- Group Ironman: this one piece to the group's Shared Vault (a stack
        -- never goes: materials belong in the group pool)
        if shelfOn and _vaultMenu ~= nil and (_vaultMenu.qty or 1) <= 1 then
            if imgui.Selectable('Share with your group') then
                svm.shareVaultRow(_vaultMenu);
                imgui.CloseCurrentPopup();
            end
            if imgui.IsItemHovered() then
                imgui.SetTooltip('Move this piece to your group\'s Shared Vault (at a Gear Vault),\nwhere any member can take it. If a job layout uses it, you are asked first.');
            end
        end
        imgui.EndPopup();
    end
    renderShareConfirm(cGOLD, cDIM);

    if _lastMsg ~= nil then
        imgui.TextColored(_lastMsg.err and cERR or cDIM, esc(_lastMsg.text));
    end

    -- commit the hot row for next frame's highlight (the one-frame lag)
    _hotKey = _hotNext;
    _hotNext = nil;
end

-- test seams
M._search = _search;
M._filterView = filterView;
M._filteredView = filteredView;
M._setFilters = setFilters;
M._filters = filters;
function M._lastResult() return _lastMsg; end

return M;
