-- AscensionXI's ordinary FishHookPool. A draw produces a candidate before
-- the server decides fish vs item vs monster vs no bite. No cast odds here.
local M = {};
local moon = require('dlac\\feature\\vanamoon');
local phases = { 'New Moon', 'Waxing Crescent', 'First Quarter', 'Waxing Gibbous',
                 'Full Moon', 'Waning Gibbous', 'Last Quarter', 'Waning Crescent' };

-- GetMoonPhase has asymmetric waxing and waning thresholds. The generic
-- clock's quarter labels do not match these switches.
function M.clock(ts)
    if not ts or not ts.day or not ts.hour then return nil; end
    local p, wax = moon.percent(ts.day), moon.waxing(ts.day);
    local phase = 0;
    if p <= 5 or (p <= 10 and not wax) then phase = 0;
    elseif wax and p <= 38 then phase = 1;
    elseif wax and p <= 55 then phase = 2;
    elseif wax and p <= 88 then phase = 3;
    elseif p >= 95 or (wax and p >= 90) then phase = 4;
    elseif p >= 62 and p <= 93 then phase = 5;
    elseif p >= 45 and p <= 60 then phase = 6;
    elseif p >= 12 and p < 43 then phase = 7; end
    return { hour = ts.hour, month = math.floor(ts.day / 30) % 12 + 1, moon = phase, phase = phases[phase + 1] };
end

-- Preserve C++ float rounding before integer floors. Lua 5.4 has pack;
-- Ashita's LuaJIT has frexp/ldexp. For positive normal numbers the offset
-- sets a double's last place to exactly the step between adjacent floats.
local function single(x)
    if string.pack and string.unpack then return (string.unpack('f', string.pack('f', x))); end
    local _, e = math.frexp(x);
    local offset = math.ldexp(1.5, e + 28);
    return (offset + x) - offset;
end

local lure, food = { 30, 60, 75 }, { 35, 65, 80 };

-- Inputs are already gated by bait affinity, skill and key item.
function M.weight(curves, f, bait, power, setup)
    local time, rod = setup.time, setup.rod;
    local m = single(curves.mp[f.mp or 0][time.moon + 1] * 3);
    local h = curves.hp[f.hp or 0][time.hour + 1] * 2;
    local season = curves.mo[f.mo or 0][time.month];
    local modifier = single(single(single(m + h) + season) / 3);
    local w = math.floor(single(25 * modifier)) + ((bait.t == 1 and lure or food)[power] or 0);
    local margin = setup.skill - (f.sk or 0);
    if margin < 0 then w = w - math.floor(-margin / 4);
    elseif margin > 10 then w = w - math.floor((margin - 10) * 0.15); end
    local size = f.sz or 0;
    if (rod.leg or 0) == 0 then
        if size < (rod.sz or 0) then w = w - 3;
        elseif size > (rod.sz or 0) then w = w - 5; end
    end
    w = math.max(0, w);
    if f.shellfish and math.floor((bait.fl or 0) / 64) % 2 == 1 then w = w + 50; end
    if (f.rar or 0) < 1000 then w = math.floor(single(w * single((f.rar or 0) / 1000))); end
    return math.min(120, math.max(20, w)) * (setup.puffin and (size == 1 and 5 or 4) or 1);
end

function M.puffin(rank, readSlot)
    if not rank or rank < 5 or not readSlot then return false; end
    for slot = 14, 15 do
        local ring = readSlot(slot);
        if ring and ring.Id == 11654 then return true; end
    end
    return false;
end

function M.setup(db, skill, rodId, rank, hasKey, ts, readSlot)
    local keys = {};
    for _, book in ipairs(db.shop.books or {}) do keys[book.ki] = hasKey(book.ki); end
    return { skill = skill, rodId = rodId, rod = db.rods[rodId], time = M.clock(ts),
             puffin = M.puffin(rank, readSlot), keys = keys };
end

function M.live(db, skill, rodId, rank, hasKey)
    local native = require('dlac\\feature\\nativedata');
    local engine = require('dlac\\feature\\equipengine');
    local ok, ts = pcall(native.timestamp);
    return M.setup(db, skill, rodId, rank, hasKey, ok and ts or nil, engine.currentEquipView);
end

function M.itemNote(id, fish, rodId)
    if fish.quest then return 'Any bait with the quest active: ' .. fish.quest; end
    if id == 5329 or id == 5330 then return "Pirate's Chart event only in Valkurm Dunes."; end
    if id == 4443 or id == 5447 then
        return 'Fishing Log item. Any bait normally. Ebisu +1 guarantee needs compatible bait.';
    end
    if rodId == 19321 then return 'Switch rods: the Ebisu +1 guaranteed bite excludes this item.'; end
    return 'Item draw. Any bait on ordinary casts.';
end

local function eligible(fc, f, setup)
    if f.item then return false; end
    if not setup.skill then return nil; end
    if not fc.canHook(f, setup.skill) then return false; end
    if f.ki then return setup.keys[f.ki]; end
    return true;
end

local function draw(db, fc, target, pool, baitId, setup)
    local rivals, total, own = {}, 0, 0;
    local complete = setup.time and setup.rod and setup.skill;
    local affinity = db.aff[baitId];
    for _, id in ipairs(pool) do
        local f, power = db.fish[id], affinity[id];
        if power and not f.item then
            local known = eligible(fc, f, setup);
            if known == nil then complete = false; end
            if known ~= false then
                if id ~= target then rivals[#rivals + 1] = id; end
                if complete then
                    local w = M.weight(db.curves, f, db.baits[baitId], power, setup);
                    if id == target then own = w; end
                    total = total + w;
                end
            end
        end
    end
    if complete and own > 0 then return rivals, 100 * own / total, own; end
    return rivals;
end

-- maxhook is an exclusive upper bound. Both the bait and the species
-- must allow multiples. A rig with maxhook 3 can land one or two.
local function quantity(f, bait)
    if not bait or (f.mh or 0) <= 1 then return 1; end
    return math.max(1, (bait.mh or 1) - 1);
end

-- Only this pack uses these rows. Keep targeting the whole row and never
-- mistake a catch on the item path for the only eligible fish.
local cached;
function M.rows(db, fc, id, setup)
    -- Sorting and evaluating all baits belongs on a change, not every UI frame.
    local t = setup.time or {};
    local key = table.concat({ id, setup.skill or -1, setup.rodId or -1, t.hour or -1, t.month or -1,
        t.moon or -1, tostring(setup.puffin) }, '/');
    for _, book in ipairs(db.shop.books or {}) do key = key .. '/' .. tostring(setup.keys[book.ki]); end
    if cached and cached.db == db and cached.key == key then return cached.rows; end
    local f, out = db.fish[id], {};
    local item = f.item == 1;
    local blocked = not item and eligible(fc, f, setup) == false;
    local baits = fc.baitsFor(id);
    if fc.anyBait(id, setup.rodId) then
        baits = { { power = 0 } };
    end
    for _, spot in ipairs(fc.watersFor(id)) do
        local z, a = spot.z, spot.a;
        for _, b in ipairs(baits) do
            local rivals, share, weight = {}, nil, nil;
            if not item and not blocked then
                rivals, share, weight = draw(db, fc, id, db.pools[z][a], b.id, setup);
            end
            out[#out + 1] = {
                z = z, a = a, zoneName = db.zones[z].n, areaName = (db.areaNames[z] or {})[a],
                bait = b.id, power = b.power, baitName = b.bait and b.bait.n or 'Any bait',
                others = rivals, share = share, item = item, blocked = blocked,
                quantity = quantity(f, b.bait), weight = weight,
                mob = b.id and fc.mobRisk(z, a, b.id) or nil,
                url = 'https://www.ascensionffxi.com/wiki/Fishing?tab=waters&zone=' .. z .. '#water-' .. a,
            };
        end
    end
    table.sort(out, function(a, b)
        if a.share ~= b.share then return (a.share or -1) > (b.share or -1); end
        if a.share then
            if a.quantity ~= b.quantity then return a.quantity > b.quantity; end
            if a.weight ~= b.weight then return a.weight > b.weight; end
            if a.bait ~= b.bait then return a.bait < b.bait; end
        end
        if #a.others ~= #b.others then return #a.others < #b.others; end
        if a.power ~= b.power then return a.power > b.power; end
        if a.zoneName ~= b.zoneName then return a.zoneName < b.zoneName; end
        if a.a ~= b.a then return a.a < b.a; end
        return (a.bait or 0) < (b.bait or 0);
    end);
    cached = { db = db, key = key, rows = out };
    return out;
end

-- Use this zone when the target lives here. There is no reliable water
-- ID on the client, so keep each bait's best water within the zone.
function M.baits(db, fc, id, setup, zone)
    local rows = M.rows(db, fc, id, setup);
    if not rows[1] or not rows[1].share then return fc.baitsFor(id); end
    local here = false;
    for _, row in ipairs(rows) do
        if row.z == zone then here = true; break; end
    end
    local out, seen = {}, {};
    for _, row in ipairs(rows) do
        if (not here or row.z == zone) and not seen[row.bait] then
            seen[row.bait] = true;
            out[#out + 1] = { id = row.bait, bait = db.baits[row.bait], power = row.power,
                share = row.share, quantity = row.quantity };
        end
    end
    return out;
end

return M;
