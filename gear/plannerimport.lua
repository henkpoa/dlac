-- AscensionXI's one-way Gear Planner clipboard format. Only explicit
-- confirmation can write to a character folder. No ImGui or clipboard here.
local M = {};
local pack = require('dlac\\gear\\serverpack');
local groups = require('dlac\\gear\\groupimport');
local profiles = require('dlac\\profiles');
local optim = require('dlac\\gear\\gearoptim');
local defs = require('dlac\\gear\\statdefs');
local catalog = require('dlac\\gear\\catalogindex');
local owned = require('dlac\\gear\\ownedcache');
local oracle = require('dlac\\gear\\gearoracle');
local jobs = require('dlac\\gear\\jobgate');
local sets = require('dlac\\gear\\setmanager');
local wishlist = require('dlac\\feature\\wishlist');
local safe = require('dlac\\lib\\safewrite');

function M.available() return pack.cap('gearPlanner') == true; end

local function label(s, max)
    return type(s) == 'string' and #s <= max and s:find('%S') and not s:find('%c');
end

local function integer(x, max)
    return type(x) == 'number' and x >= 1 and x <= max and x == math.floor(x);
end

local function pair(t)
    if type(t) ~= 'table' or t[1] == nil or t[2] == nil then return false; end
    for k in pairs(t) do if k ~= 1 and k ~= 2 then return false; end end
    return true;
end

local function points(raw)
    if type(raw) ~= 'table' then return nil, 'expected a weights table'; end
    local weights, n = {}, 0;
    for key, value in pairs(raw) do
        if not label(key, 64) or not defs.byKey[defs.canon(key)] then
            return nil, 'unknown weight: ' .. tostring(key);
        end
        local canon = optim.canonStat(key);
        if weights[canon] then return nil, 'duplicate weight: ' .. key; end
        local cap;
        if type(value) == 'table' then
            if not pair(value) or type(value[2]) ~= 'number' or not (value[2] > 0 and value[2] <= 100) then
                return nil, 'invalid cap for ' .. key;
            end
            value, cap = value[1], value[2];
        end
        if type(value) ~= 'number' or not (math.abs(value) <= 100) or value == 0 then
            return nil, 'invalid weight for ' .. key;
        end
        n = n + 1;
        if n > 20 then return nil, 'too many weights (maximum 20)'; end
        weights[canon] = { perUnit = value, cap = cap };
    end
    return weights;
end

function M.parse(text, services)
    if not M.available() then return nil, 'Gear Planner requires the AscensionXI pack.'; end
    if type(text) ~= 'string' or #text > 32768 then return nil, 'plan size limit is 32 KiB'; end
    local root, err = groups.evalTable(text, true);
    if not root then return nil, err; end
    local plan = root.GearPlanner;
    if type(plan) ~= 'table' or next(root) ~= 'GearPlanner' or next(root, 'GearPlanner') ~= nil then
        return nil, 'paste one GearPlanner table from Copy for DLAC';
    end
    if plan.format ~= 1 then return nil, 'unsupported Gear Planner format (expected 1)'; end
    local known = false;
    for _, job in ipairs(profiles.JOBS) do if plan.job == job then known = true; break; end end
    if not known then return nil, 'unknown job: ' .. tostring(plan.job); end
    if not integer(plan.level, pack.maxLevel()) then return nil, 'invalid plan level'; end
    -- Up to 80 Unicode characters in the browser, up to 4 bytes apiece here.
    if not label(plan.name, 320) or select(2, plan.name:gsub('[^\128-\191]', '')) > 80 then
        return nil, 'expected a set name of 1 to 80 characters';
    end
    if plan.name:find('|', 1, true) then return nil, 'set names cannot contain |'; end
    if type(plan.slots) ~= 'table' or not next(plan.slots) then return nil, 'empty plan. Equip at least one piece.'; end
    local labels = {};
    for _, slot in ipairs(services.EQUIP_SLOTS) do labels[slot.label] = true; end
    for slot, item in pairs(plan.slots) do
        if not labels[slot] then return nil, 'unknown slot: ' .. tostring(slot); end
        if not pair(item) or not integer(item[1], 65535) or not label(item[2], 256) then
            return nil, slot .. ' needs an item id and name';
        end
    end
    local weights, why = points(plan.weights == nil and {} or plan.weights);
    if not weights then return nil, why; end
    plan.weights = weights;
    if plan.approximate == nil then plan.approximate = {}; end
    if type(plan.approximate) ~= 'table' then return nil, 'expected approximate as a list'; end
    local n = 0;
    for i, line in pairs(plan.approximate) do
        if not integer(i, 8) or not label(line, 320) then return nil, 'invalid approximate line'; end
        n = n + 1;
    end
    for i = 1, n do if not plan.approximate[i] then return nil, 'invalid approximate list'; end end
    return { name = plan.name, job = plan.job, level = plan.level, slots = plan.slots,
             weights = weights, approximate = plan.approximate };
end

local function duplicateAllowed(id)
    -- The pack's equipment records have no Rare flag. The client's item
    -- resource has it, regardless of whether a copy is currently owned.
    local ok, flags = pcall(function()
        return tonumber(AshitaCore:GetResourceManager():GetItemById(id).Flags);
    end);
    if not ok or not flags then return false, 'could not check Rare flag'; end
    return math.floor(flags / 32768) % 2 == 0, 'cannot use two copies of a Rare item';
end

local opposite = { Ear1 = 'Ear2', Ear2 = 'Ear1', Ring1 = 'Ring2', Ring2 = 'Ring1' };

-- A partial plan can complete a pair with a piece already in the set.
-- Only count an unconditional, single name. Never run retained set rules.
local function retainedName(p, other, index)
    local incoming = p.slots[other];
    if incoming and index[incoming[1]] then return nil; end
    local field = p.target.slots and p.target.slots[other];
    if not field then return nil; end
    local t = groups.evalTable(p.target.text:sub(field.start, field.finish), true);
    if t and type(t[1]) == 'string' and next(t) == 1 and next(t, 1) == nil then return t[1]; end
end

local function resolve(p, services)
    owned.resetCache();
    local counts, used, wished = owned.totals(), {}, {};
    if not counts or not next(counts) then
        local ok, size = pcall(function() return AshitaCore:GetMemoryManager():GetInventory():GetContainerCountMax(0); end);
        if not counts or not ok or not size or size < 1 then
            return nil, 'Inventory is unavailable. Try again after your bags load.';
        end
    end
    local _, index = catalog.flat();
    local rows, missing, touched, usable = {}, {}, {}, 0;
    for _, slot in ipairs(services.EQUIP_SLOTS) do
        local item = p.slots[slot.label];
        if item then
            local id = item[1];
            local rec = index[id];
            local r = { label = slot.label, id = id, weapon = slot.gear == 'Main' or slot.gear == 'Sub' or slot.gear == 'Range' };
            if not rec then
                r.skip = 'unknown item #' .. id;
            elseif rec.Slot ~= slot.gear and not (slot.gear == 'Sub' and rec.Slot == 'Main' and rec.OneHanded) then
                return nil, rec.Name .. ' does not fit ' .. slot.label;
            elseif not jobs.canEquip(rec, { [p.job] = math.huge }) then
                return nil, p.job .. ' cannot wear ' .. rec.Name;
            else
                local known = (counts[id] or 0) > 0 and services.lookupById(id);
                local ownedName = known and known.Id == id and known.Name;
                local other = opposite[slot.label];
                if other then
                    touched[slot.gear] = true;
                    local kept = retainedName(p, other, index);
                    if kept and (kept == rec.Name or kept == ownedName) then used[id] = 1; end
                end
                if used[id] then
                    local allowed, err = duplicateAllowed(id);
                    if not allowed then return nil, rec.Name .. ' - ' .. err; end
                end
                used[id] = (used[id] or 0) + 1;
                usable = usable + 1;
                -- Never trust the pasted spelling. Prefer gear.lua's exact
                -- name for an owned piece and the pack's name otherwise.
                r.owned = (counts[id] or 0) >= used[id] and owned.haveInBags(rec);
                r.copy = used[id];
                r.name = (r.owned and ownedName) or rec.Name;
                r.raceWarning = not oracle.raceAllowed(rec);
                if not r.owned and not wished[id] then
                    missing[#missing + 1], wished[id] = r, true;
                end
            end
            rows[#rows + 1] = r;
        end
    end
    if usable == 0 then return nil, 'No usable items. ' .. rows[1].skip; end
    for _, row in ipairs(rows) do row.copies = used[row.id]; end
    local function copiesFor(id)
        local rec = index[id];
        if rec and touched[rec.Slot] then return used[id] or 1; end
    end
    return rows, missing, next(touched) and copiesFor;
end

-- These are DLAC's own local data files, never the clipboard text.
local function localTable(path)
    local before, err = safe.snapshot(path);
    if not before then return nil, err; end
    if not before.text then return before, {}; end
    local chunk = (loadstring or load)(before.text, '@' .. path);
    local ok, data = pcall(chunk);
    if not ok or type(data) ~= 'table' then return nil, 'cannot read ' .. path .. '. Repair the file first.'; end
    return before, data;
end

function M.preview(text, services)
    local p, err = M.parse(text, services);
    if not p then return nil, err; end
    local target, issue = sets.previewPlan(p.job, p.name);
    if not target then return nil, issue; end
    p.target = target;
    local rows, missing, copiesFor = resolve(p, services);
    if not rows then return nil, missing; end
    p.rows, p.missing = rows, missing;
    p.added, p.linked = 0, 0;
    if #missing > 0 or copiesFor then
        local before, data = localTable(wishlist.path());
        if not before then return nil, data; end
        p.wishBefore = before;
        p.wishText, p.added, p.linked, p.adjusted = wishlist.planLinks(data, missing, p.job, p.name, copiesFor);
    end
    if next(p.weights) then
        local before, problem = localTable(optim.weightsPath());
        if not before then return nil, problem; end
        p.weightBefore = before;
    end
    return p;
end

function M.includes(row, weapons)
    return not row.skip and (not row.weapon or weapons == true);
end

function M.blocked(p, weapons, services)
    local job, name = services.setsDirtyFor();
    if (job == p.job or not job) and name == p.name then
        return 'Commit or discard your unsaved changes to this set first.';
    end
    for _, r in ipairs(p.rows) do if M.includes(r, weapons) then return nil; end end
    if #p.missing == 0 and not p.weightBefore then return 'All planned slots are weapons. Select Include weapons to import them.'; end
end

function M.confirm(p, weapons, services)
    if not M.available() then return nil, 'Gear Planner is no longer available.'; end
    local blocked = M.blocked(p, weapons, services);
    if blocked then return nil, blocked; end
    local rows, why = resolve(p, services);
    if not rows then return nil, why; end
    local slots = {};
    for i, r in ipairs(rows) do
        local old = p.rows[i];
        if r.owned ~= old.owned or r.name ~= old.name or r.copy ~= old.copy or r.copies ~= old.copies
                or r.skip ~= old.skip or r.raceWarning ~= old.raceWarning then
            return nil, 'Inventory changed. Preview the plan again.';
        end
        if M.includes(r, weapons) then
            slots[#slots + 1] = { name = r.label, items = { { path = string.format('%q', r.name) } } };
        end
    end
    if p.wishBefore then
        local same, err = safe.unchanged(p.wishBefore, wishlist.path());
        if not same then return nil, err; end
    end
    if p.weightBefore then
        local same, err = safe.unchanged(p.weightBefore, optim.weightsPath());
        if not same then return nil, err; end
    end

    local saved, action, backup, updated = sets.commitSet(p.job, p.name, slots, p.target);
    if not saved then return nil, action; end
    local linked = false;
    local function finish()
        if p.linked > 0 then
            local ok, err = safe.replaceSnapshot(p.wishBefore, wishlist.path(), p.wishText);
            if not ok then return nil, err; end
            linked = true;
        end
        if p.weightBefore then return optim.importWeightsFor(p.job, p.name, p.weights, p.weightBefore); end
        return true;
    end
    local called, ok, reason = pcall(finish);
    if not called or not ok then
        local message = tostring(called and reason or ok);
        local function undo(before, written)
            local restored, err = safe.restore(before, written);
            if not restored then message = message .. ' Could not restore ' .. before.path .. ': ' .. tostring(err); end
        end
        if linked then undo(p.wishBefore, p.wishText); end
        local original = { path = p.target.path };
        if not p.target.seed then original.text = p.target.text; end
        undo(original, updated);
        return nil, message .. ' Set backup: ' .. tostring(backup);
    end
    if linked then wishlist.afterImport(p.missing, p.adjusted); end
    return { backup = backup, added = p.added, linked = p.linked, slots = #slots, weapons = weapons == true };
end

return M;
