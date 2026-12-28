-- Run from the addon root. Use the same require names as the Ashita runtime.
table.insert(package.searchers or package.loaders, 1, function(name)
    local rel = name:match('^dlac\\(.+)$');
    if rel then return loadfile((rel:gsub('\\', '/')) .. '.lua'); end
end);

ashita = { events = { register = function() end } };
local pack = require('dlac\\gear\\serverpack');
pack._configLoader = function() return { server = 'ascensionxi' }; end;
pack.init();
assert(pack.active() == 'ascensionxi');
local defs = require('dlac\\gear\\statdefs');
local optim = require('dlac\\gear\\gearoptim');

-- The data sign is independent of whether the label ends in "down".
local function direction(key, benefit)
    local lower = benefit < 0;
    local weights = { [key] = { perUnit = 2 } };
    local better = { stats = { [key] = benefit } };
    local worse = { stats = { [key] = -benefit } };
    assert(optim.score(better.stats, weights) == 10, key .. ' scores backwards');
    assert(optim.score(worse.stats, weights) == -10, key .. ' penalty');
    assert((defs.get(key).lowerBetter == true) == lower, key .. ' comparison colour');
    local result = optim.optimizePicks({ Head = { worse, better } }, weights);
    assert(result.total == 10 and result.picks.Head == 2, key .. ' set optimizer');
end

for _, key in ipairs({
    'DT', 'PDT', 'MDT', 'RDT', 'BDT', 'PDTII', 'MDTII', 'DelayPct', 'RangedDelayPct', 'Delay',
    'WaltzDelay', 'StepTPConsumed', 'ElementalMagicRecast', 'BlueMagicRecast', 'BlackMagicCast',
    'WhiteMagicCast', 'DarkMagicCast', 'GrimoireCastTime',
}) do
    direction(key, -5);
    direction('Pet:' .. key, -5);
end
for _, key in ipairs({
    'CureCastTime', 'SongCastTime', 'BloodPactDelay', 'BloodPactDelayII',
    'PerpetuationCost', 'SpiritCastReduction', 'WhiteMagicCost',
}) do
    direction(key, 5);
    direction('Pet:' .. key, 5);
end
assert(optim.score({ RDT = -10 }, { rdt = { perUnit = 3, cap = 4 } }) == 12);
assert(optim.score({ Delay = 180 }, { Delay = { perUnit = 1 } }) >
    optim.score({ Delay = 240 }, { Delay = { perUnit = 1 } }));
print('Planner directions OK (25 stats, player and pet)');

-- A large, finite computation is also a safe red case before the budget lands.
local groups = require('dlac\\gear\\groupimport');
local pasted = 'A = (function() local n=0 for i=1,1000000 do n=n+i end return {"A"} end)()';
local function previousHook() end
debug.sethook(previousHook, '', 1000000);
local bad, reason = groups.evalTable(pasted);
assert(not bad and reason:find('limit'), 'pasted chunk exceeded budget');
local hook, mask, count = debug.gethook();
assert(hook == previousHook and mask == '' and count == 1000000, 'restore caller hook');
debug.sethook();
assert(not groups.evalTable(string.rep(' ', 2 * 1024 * 1024) .. 'A = {}'));
assert(not groups.evalTable('B = unknown()') and debug.gethook() == nil);
assert(groups.parse('A = T{"still works"}').A[1] == 'still works');
assert(debug.gethook() == nil);
print('Paste budget OK');

local sets = require('dlac\\gear\\setmanager');
local compile = loadstring or load;
local function planned(slot, value)
    return { name = slot, items = { { path = string.format('%q', value) } } };
end
local edits = { planned('Head', "Warlock's Chapeau"), planned('Body', 'Duelist') };
local untouched = [==[Main = { { gear = "Blade }", mode = "Idle" } }, -- keep this
 Unknown = { [=[x]=] },]==];
local text = 'return { Dynamic = { -- Head = {ignored}\n'
    .. '    Idle = { Head = {"Wrong"} },\n    ["Head"] = { ' .. untouched
    .. ' Head={"old"}, }, } }';
local function splice(src, key)
    local result, reason = sets.splicePlannedSlots(src, key, edits);
    assert(result, reason);
    local data = assert(compile(result))().Dynamic;
    assert(data.Idle.Head[1] == 'Wrong' and data[key].Body[1] == 'Duelist');
    assert(data[key].Head[1] == "Warlock's Chapeau" and not data[key].Head[2]);
    assert(result:find(untouched, 1, true));
    return result;
end
local old = splice(text, 'Head');
assert(not old:find('"old"') and old == splice(old, 'Head'));
for _, key in ipairs({ 'end', 'Quoted "\\ ]]', ('s'):rep(80), 'Slayer\'s 5%' }) do
    local nextText = splice(text, key);
    assert(nextText == splice(nextText, key), 'repeat ' .. key);
end
assert(not sets.splicePlannedSlots('return {Dynamic={A={},A={}}}', 'A', edits));
assert(not sets.splicePlannedSlots('return {Dynamic={A={Head={},Head={}}}}', 'A', edits));
assert(not sets.splicePlannedSlots('return {Dynamic={A=fn()}}', 'A', edits));
print('Planner slot preservation OK');

local function tempFile()
    local name = os.tmpname();
    os.remove(name);
    return name;
end
local function write(path, data)
    local f = assert(io.open(path, 'w'));
    assert(f:write(data));
    assert(f:close());
end
local function read(path)
    local f = io.open(path, 'r');
    if not f then return nil; end
    local text = f:read('*a'); f:close();
    return text;
end
local weights = tempFile();
optim.weightsPath = function() return weights; end
local wal = require('dlac\\lib\\safewrite');
local key = 'WAR|A';
optim.bindSetWeights('WAR', 'A');
local active, mask = optim._weights, optim._slots;
active.HP = { perUnit = 5 };
mask.Main = true;
optim._modePerSet[key] = 'priority';
optim._typePerSet[key] = 'ws1';
local function import(job, map)
    return optim.importWeightsFor(job, 'A', map, assert(wal.snapshot(weights)));
end
assert(import('RDM', { Accuracy = { perUnit = 2, cap = 85 } }));
assert(optim._weights == active and active.HP and optim.weightsBoundTo() == key);
assert(optim._modePerSet[key] == 'priority' and optim._typePerSet[key] == 'ws1');
assert(assert(loadfile(weights))().perSet['RDM|A'].Accuracy.cap == 85);
assert(import('WAR', { haste = { perUnit = 4, cap = 25 }, Enmity = { perUnit = -1 } }));
assert(optim._weights == active and active.Haste.cap == 25 and not active.HP);
assert(optim._slots == mask and mask.Main and optim._typePerSet[key] == 'ws1');
assert(optim._modePerSet[key] == nil and optim.copyUndoAvailable());
assert(optim.revertCopiedWeights() and active.HP and not active.Haste);
assert(optim._modePerSet[key] == 'priority');
local stale = assert(wal.snapshot(weights));
write(weights, 'return { perSet = {} }');
assert(not optim.importWeightsFor('WAR', 'A', { MP = { perUnit = 1 } }, stale));
assert(optim._weights == active and active.HP and not active.MP and optim._modePerSet[key] == 'priority');
assert(read(weights) == 'return { perSet = {} }');
-- The first copy can predate the Planner paste in the same session.
optim.bindSetWeights('WAR', 'Mixed');
optim.setWeightsMode('priority');
optim._weights.STR = { perUnit = 3 };
assert(optim.clearAllWeights());
assert(optim.importWeightsFor('WAR', 'Mixed', { MP = { perUnit = 1 } }, assert(wal.snapshot(weights))));
assert(optim.weightsMode() == 'points' and optim._weights.MP);
assert(optim.revertCopiedWeights() and optim._weights.STR.perUnit == 3);
assert(optim.weightsMode() == 'priority', 'restore the mode before the first copy');
optim.bindSetWeights('WAR', 'A');
os.remove(weights);
print('Keyed points, save, stale file and undo OK');

local planner = require('dlac\\gear\\plannerimport');
local svc = { EQUIP_SLOTS = {} };
for label in ('Main Sub Range Ammo Head Neck Ear1 Ear2 Body Hands Ring1 Ring2 Back Waist Legs Feet'):gmatch('%S+') do
    svc.EQUIP_SLOTS[#svc.EQUIP_SLOTS + 1] = { label = label, gear = label:gsub('%d$', '') };
end
local paste = [==[GearPlanner = {
    format = 1, name = "Trial \"5%\" \\ ]]", job = "WAR", level = 75,
    slots = {
        Main = { 17946, "Maneater" },
        Sub = { 16801, "Sapara +1" },
        Range = { 17859, "Animator" },
        Ammo = { 17001, "Giant Shell Bug" },
        Ear1 = { 13313, "untrusted spelling" },
        Ear2 = { 13313, "Shell Earring" },
        Legs = { 65535, "Unknown" },
    },
    weights = { Haste = { 4, 25 }, Enmity = -0.5, ElementalMagicSkill = 2, MagicAccuracy = 1 },
    approximate = { "Haste rounded per piece." },
}]==];
local name = 'Trial "5%" \\ ]]';
local parsed, parseErr = planner.parse(paste, svc);
assert(parsed, parseErr);
assert(parsed.name == name and parsed.weights.Haste.cap == 25 and parsed.weights.Enmity.perUnit == -0.5);
assert(parsed.approximate[1]:find('rounded'));
local function refused(text, match)
    local p, err = planner.parse(text, svc);
    assert(not p and err:lower():find(match, 1, true), tostring(match) .. ' - ' .. tostring(err));
end
for _, test in ipairs({
    {'GearPlanner', 'Other', 'gearplanner'}, {'format = 1', 'format = 2', 'format'},
    {'WAR', 'WAT', 'job'}, {'Ear1', 'Earring1', 'earring1'}, {'17946', '"17946"', 'id'},
    {'17946', '0', 'id'}, {'17946', '0.5', 'id'}, {'17946', '1e500', 'id'},
    {'Trial', 'A|B', '|'}, {'Trial', ('z'):rep(82), 'name'}, {'level = 75', 'level = 0', 'level'},
    {'Enmity = %-0.5', 'Enmity = 1e500', 'weight'}, {'4, 25', '4, -1', 'cap'},
    {'4, 25', '4, 25, 30', 'cap'}, {'Haste =', 'Bogus =', 'bogus'}, {'Haste =', 'Haste = 5, haste =', 'duplicate'},
    {'Haste rounded per piece.', 'Haste\\nline', 'approximate'}, {'GearPlanner =', 'Extra = {}, GearPlanner =', 'gearplanner'},
}) do
    refused((paste:gsub(test[1], test[2], 1)), test[3]);
end
refused('GearPlanner={format=1, job="WAR",level=75,name="A",slots={}}', 'empty');
refused('GearPlanner={format=1, job="WAR",level=75,name="A",slots={},weights={HP=1}}', 'empty');
refused(paste:rep(5000), 'size');
refused('GearPlanner=(function() while true do end end)()', 'literal');
assert(not groups.evalTable('GearPlanner={name=("x"):rep(1)}', true));
assert(debug.gethook() == nil);
for _, other in ipairs({ 'cexi', '' }) do
    pack._reset();
    pack._configLoader = function() if other ~= '' then return { server = other }; end end;
    pack._bootReader = function() return nil; end;
    pack.init();
    assert(other == '' and not pack.active() or pack.active() == other);
    assert(not planner.available());
    refused(paste, 'ascensionxi');
end
pack._reset();
pack._configLoader = function() return { server = 'ascensionxi' }; end;
pack.init();
assert(planner.available());
print('Format, job, slots, input bounds and pack gates OK');

local prof = require('dlac\\profiles');
local wl = require('dlac\\feature\\wishlist');
local oc = require('dlac\\gear\\ownedcache');
local oracle = require('dlac\\gear\\gearoracle');
local jobFiles, wishlist, backups = { WAR = tempFile(), RDM = tempFile() }, tempFile(), {};
local created, dirty, rare = 0, nil, false;
sets.jobPath = function() return jobFiles.WAR .. '.legacy'; end
prof.setsPath = function(job) return jobFiles[job]; end
prof.activeName = function() return 'Local'; end
prof.ensureStorage = function() created = created + 1; end
wl.path = function() return wishlist; end
sets._backupWithRotation = function(before)
    local f = tempFile(); backups[#backups + 1] = f;
    write(f, before); return f;
end
svc.setsDirtyFor = function() if dirty then return dirty, name; end end
svc.lookupById = function(id)
    if id == 13313 then return { Id = id, Name = 'Shell Earring' }; end
end
AshitaCore = { GetResourceManager = function()
    return { GetItemById = function() return { Flags = rare and 0xC000 or 0x4000 }; end };
end };
local totals = { [13313] = 1, [17001] = 1, [16801] = 1 };
oc._splitOverride = { total = totals, avail = totals };
local initial = prof.frameSetsText('Dynamic = { [' .. string.format('%q', name) .. '] = { '
    .. 'Main = {"old main"}, Sub = {"old sub"}, Range = {"old range"}, Ear1 = {"replace me"}, '
    .. 'Weird = { {gear = "Keep", stance = "Hasso"} }, } }');
write(jobFiles.WAR, initial);
local seed = wl.serialize({ [17946] = { name = 'Maneater', note = 'keep me', links = { { job = 'THF' } } } });
write(wishlist, seed);
local function preview(s)
    local p, err = planner.preview(s or paste, svc);
    assert(p, err);
    return p;
end
local function noChange()
    assert(read(jobFiles.WAR) == initial and read(wishlist) == seed and not read(weights));
end

rare = true;
local refusedRare, whyRare = planner.preview(paste, svc);
assert(not refusedRare and whyRare:find('Rare'), 'reject duplicate Rare');
rare = false;
local p = preview();
assert(p.target.slots.Ear1 and #p.rows == 7 and #p.missing == 3);
assert(p.rows[5].owned and p.rows[5].name == 'Shell Earring');
assert(not p.rows[6].owned and p.rows[7].skip:find('65535'));
assert(not read(jobFiles.RDM) and created == 0 and not next(backups));
local offText = 'GearPlanner={format=1, job="RDM",level=75,name="end",slots={Head={12513,"Warlock"}}}';
local canRace = oracle.raceAllowed;
oracle.raceAllowed = function() return false; end
local off = preview(offText);
assert(not off.target.slots and off.rows[1].raceWarning and not off.rows[1].skip);
oracle.raceAllowed = canRace;
assert(not read(jobFiles.RDM) and created == 0 and not next(backups));
noChange();
assert(not planner.preview(offText:gsub('RDM', 'WAR'), svc), 'job mismatch');
assert(not planner.preview(offText:gsub('Head', 'Feet'), svc), 'slot mismatch');
assert(not planner.preview(offText:gsub('12513', '65535'), svc), 'no usable items');
dirty = 'WAR';
assert(not planner.confirm(p, false, svc), 'protect uncommitted changes');
dirty = nil;
totals[13313] = 2;
assert(not planner.confirm(p, false, svc), 'inventory changed');
totals[13313] = 1;
write(jobFiles.WAR, initial .. '\n');
assert(not planner.confirm(p, false, svc), 'sets file changed');
write(jobFiles.WAR, initial);
noChange();

-- Force errors at each of the three writes. Keep the existing set, notes,
-- priority mode and the open editor intact. No linked row may leak out.
local save = wal.replaceLua;
for _, path in ipairs({ jobFiles.WAR, wishlist, weights }) do
    local hit = false;
    wal.replaceLua = function(where, ...)
        if where == path then hit = true; return nil, 'simulated failure'; end
        return save(where, ...);
    end
    local result, reason = planner.confirm(preview(), false, svc);
    wal.replaceLua = save;
    assert(hit and not result, tostring(reason));
    noChange();
    assert(not wl.hasLink(17946, 'WAR', name) and not wl.get(13313));
end
write(wishlist, 'return { malformed ');
assert(not planner.preview(paste, svc), 'broken Wishlist');
write(wishlist, seed);
write(weights, 'return false');
assert(not planner.preview(paste, svc), 'broken weights');
os.remove(weights);

local function confirm(s, weapons)
    local plan = preview(s);
    local receipt, problem = planner.confirm(plan, weapons, svc);
    assert(receipt, problem);
    local data = assert(loadfile(jobFiles[plan.job]))();
    return data.Dynamic[plan.name], receipt;
end
dirty = 'RDM';
local data, receipt = confirm(paste, false);
assert(data.Main[1] == 'old main' and data.Sub[1] == 'old sub' and data.Range[1] == 'old range');
assert(data.Ammo[1] == 'Giant Shell Bug' and data.Weird[1].stance == 'Hasso');
assert(data.Ear1[1] == 'Shell Earring' and data.Ear2[1] == data.Ear1[1] and not data.Legs);
assert(read(receipt.backup) == initial and receipt.added == 2 and receipt.linked == 3);
assert(wl.count() == 3 and wl.hasLink(17946, 'WAR', name) and wl.hasLink(17859, 'WAR', name));
assert(wl.get(17946).note == 'keep me' and wl.hasLink(17946, 'THF'));
assert(wl.hasLink(13313, 'WAR', name) and not wl.get(17001) and not wl.get(65535));
assert(not wl.isOwned(13313), 'a single earring must not clear a pair');
assert(wl.get(13313).links[1].copies == 2 and wl.get(17946).links[1].copies == nil);
assert(wl.addLink(13313, 'RDM', 'Single') and not wl.isOwned(13313));
wl.load(true);
assert(not wl.isOwned(13313) and #wl.newlyOwned() == 0);
totals[13313] = 2;
local pair = wl.newlyOwned();
assert(#pair == 1 and pair[1].id == 13313 and #wl.newlyOwned() == 0 and wl.isOwned(13313));
totals[13313] = 1;
assert(not wl.isOwned(13313) and #wl.newlyOwned() == 0);
-- A partial import keeps the other ear. Replacing just the second
-- must update the original link even if both new pieces are owned.
local function partialPlan(slots)
    return ('GearPlanner={format=1, job="WAR",level=75,name=%q,slots={%s}}'):format(name, slots);
end
local changeOne = partialPlan('Ear2={13323,"Beetle"}');
local restorePair = partialPlan('Ear2={13313,"Shell"}');
totals[13323] = 1;
local stalePair = preview(changeOne);
assert(stalePair.adjusted[1].id == 13313 and stalePair.adjusted[1].copies == 1);
local beforeWish, beforeSet = read(wishlist), read(jobFiles.WAR);
write(wishlist, beforeWish .. '\n');
assert(not planner.confirm(stalePair, false, svc), 'protect quantity-only changes against stale files');
assert(read(jobFiles.WAR) == beforeSet);
write(wishlist, beforeWish);
local split, reduced = confirm(changeOne, false);
assert(split.Ear1[1] == 'Shell Earring' and split.Ear2[1] == 'Beetle Earring');
assert(wl.isOwned(13313), 'replacing one earring still requires the old pair');
assert(reduced.linked == 1 and not wl.get(13323), 'only update an existing quantity');
assert(wl.hasLink(13313, 'RDM', 'Single') and #wl.newlyOwned() == 0, 'editing is not an acquisition');
local partial = preview(restorePair);
assert(#partial.missing == 1 and partial.missing[1].copies == 2, 'retained ear counts towards the pair');
assert(partial.rows[1].copy == 2 and not partial.rows[1].owned);
rare = true;
assert(not planner.preview(restorePair, svc), 'a retained Rare cannot be imported a second time');
rare = false;
local restored = confirm(restorePair, false);
assert(restored.Ear1[1] == restored.Ear2[1] and not wl.isOwned(13313));
local skip = preview(partialPlan('Ear1={13313,"Shell"},Ear2={65535,"unknown"}'));
assert(skip.rows[2].skip and skip.rows[1].copy == 2 and #skip.missing == 1, 'skipped slots keep their gear');
totals[13313] = 2;
assert(#wl.newlyOwned() == 1 and #wl.newlyOwned() == 0, 'the restored second copy notifies once');
totals[13313], totals[13323] = 1, nil;
assert(#wl.newlyOwned() == 0);
local bothMissing = wl.planLinks({}, { { id = 13313, name = 'Shell Earring', copies = 2 } }, 'WAR', name);
assert(compile(bothMissing)()[13313].links[1].copies == 2);
do
    local oldSet, oldWish = read(jobFiles.WAR), read(wishlist);
    totals[13441], totals[13442] = 1, 2;
    local pairPlan = partialPlan('Ring1={13441,"Bone"},Ring2={13441,"Bone"}');
    local bothOwned = partialPlan('Ring1={13442,"Shell"},Ring2={13442,"Shell"}');
    confirm(pairPlan, false);
    assert(not wl.isOwned(13441) and not wl.isOwned(13313));
    local secondSet = wl.planLinks(assert(loadfile(wishlist))(), { { id = 13441, copies = 2 } }, 'WAR', 'Other');
    write(wishlist, secondSet);
    local other, receipt = confirm(bothOwned, false);
    assert(other.Ring1[1] == 'Shell Ring' and other.Ring2[1] == other.Ring1[1]);
    assert(receipt.linked == 1 and not wl.get(13442) and not wl.isOwned(13441), 'another set still needs two');
    assert(wl.removeLink(13441, 'WAR', 'Other') and wl.isOwned(13441));
    assert(not wl.isOwned(13313), 'ring edit changed an earring requirement');
    totals[13441] = 2;
    local _, tracked = confirm(pairPlan, false);
    assert(tracked.linked == 1 and wl.get(13441).links[1].copies == 2 and #wl.newlyOwned() == 0);
    totals[13441] = 1;
    assert(not wl.isOwned(13441) and #wl.newlyOwned() == 0);
    local raw = read(jobFiles.WAR);
    local function retained(value)
        local at = preview(pairPlan).target.slots.Ring2;
        write(jobFiles.WAR, raw:sub(1, at.start - 1) .. value .. raw:sub(at.finish + 1));
        local r = preview(partialPlan('Ring1={13441,"Bone"}')).rows[1];
        write(jobFiles.WAR, raw);
        return r;
    end
    assert(retained("{'Bone Ring'}").copy == 2, 'single-quoted name');
    assert(retained('{"Bone Ring","Shell Ring"}').copy == 1, 'alternatives are not a fixed pair');
    assert(retained('{ {gear="Bone Ring", stance="Hasso"} }').copy == 1, 'gated item');
    assert(retained('{ (function() _G.plannerExecuted = true; return "Bone Ring"; end)() }').copy == 1);
    assert(not _G.plannerExecuted, 'preview ran the retained rule');
    totals[13441], totals[13442] = nil, nil;
    write(jobFiles.WAR, oldSet);
    write(wishlist, oldWish);
    wl.load(true);
end
local keyed = 'WAR|' .. name;
assert(assert(loadfile(weights))().perSet[keyed].Enmity.perUnit == -0.5);
assert(optim.weightsBoundTo() == 'WAR|A');
local both, again = confirm(paste, true);
assert(both.Main[1] == 'Maneater' and both.Sub[1] == 'Sapara +1' and both.Range[1] == 'Animator');
assert(again.added == 0 and again.linked == 0 and #wl.get(17946).links == 2);
optim.bindSetWeights('WAR', name);
optim.setWeightsMode('priority');
assert(optim.saveWeights());
local tuned = read(weights);
local unweighted = paste:gsub('weights = .-\n', 'weights = {},\n');
confirm(unweighted, true);
assert(read(weights) == tuned and optim._modePerSet[keyed] == 'priority' and optim._weights.Haste.cap == 25);
local offJob = confirm(offText, false);
assert(offJob.Head[1] == "Warlock's Chapeau" and wl.hasLink(12513, 'RDM', 'end'));
assert(assert(loadfile(jobFiles.RDM))().Dynamic.Idle and created == 1 and read(weights) == tuned);
assert(#wl.newlyOwned() == 0);
totals[12513] = 1;
local arrived = wl.newlyOwned();
assert(#arrived == 1 and arrived[1].id == 12513 and #wl.newlyOwned() == 0);
assert(preview(offText).rows[1].owned);
-- The debounced packet check may run before the cached bag totals expire.
oc._splitOverride = nil;
local scans = 0;
package.loaded['dlac\\gear\\gearimport'] = { ownedSplit = function()
    scans = scans + 1;
    return { total = { [12513] = 1, [13313] = 1, [17859] = 1 }, avail = {} };
end };
assert(not wl.isOwned(17859));
local pickup = wl.newlyOwned();
assert(#pickup == 1 and pickup[1].id == 17859 and scans == 1, 'one fresh scan per arrival check');
oc._splitOverride = { total = totals, avail = totals };
assert(wl.removeLink(13313, 'WAR', name) and wl.isOwned(13313));
for _, path in ipairs({ jobFiles.WAR, jobFiles.RDM, wishlist, weights }) do os.remove(path); end
for _, path in ipairs(backups) do os.remove(path); end
print('Preview, slot merge, Wishlist links and arrival, off-job seeding, stale files, rollback and retry OK');

-- The real popup bodies with a scripted ImGui surface. Input never saves.
local clicks, popup, done, stack, lines = {}, false, false, 0, {};
local function clicked(id)
    local label = id:match('^[^#]+');
    local yes = clicks[label]; clicks[label] = nil; return yes;
end
local function seen(line) lines[#lines + 1] = line; end
local function nothing() end
package.loaded.imgui = {
    OpenPopup = function() popup = true; end, CloseCurrentPopup = function() popup = false; end,
    BeginPopup = function() if popup then stack = stack + 1; end; return popup; end,
    EndPopup = function() stack = stack - 1; end,
    BeginChild = function() stack = stack + 1; return true; end, EndChild = function() stack = stack - 1; end,
    Text = seen, TextWrapped = seen, TextColored = function(_, s) seen(s); end,
    Button = clicked, Checkbox = function(_, b) assert(not b[1]); end,
    InputTextMultiline = function(_, t) t[1] = paste; end,
    SameLine = nothing, Spacing = nothing, Separator = nothing,
};
svc.COL = { DIM = {}, WANT = {}, ERR = {}, GOOD = {} };
package.loaded['dlac\\ui\\uihost'] = { services = svc };
local dialog = require('dlac\\ui\\plannerimport');
local function frame(button)
    if button then clicks[button] = true; end
    dialog.render(function(plan, result) done = plan.name == name and result.added == 2; end);
    assert(stack == 0, 'unbalanced ImGui stack');
    assert(not next(clicks), button or 'unexpected button');
end
write(jobFiles.WAR, initial);
write(wishlist, seed);
dialog.open(); frame('Preview'); frame('Cancel');
assert(not popup and not done);
noChange();
dialog.open(); frame('Preview'); frame('Back');
noChange();
frame('Preview'); frame('Confirm import');
assert(not popup and done);
local printed = table.concat(lines, '\n');
assert(printed:find('5%%%%', 1, true) or printed:find('5%%', 1, true));
assert(printed:find('Haste') and printed:find('25') and printed:find('65535'));
assert(printed:find('Wishlist') and printed:find('Replace') and printed:find('owned'));
for _, path in ipairs({ jobFiles.WAR, wishlist, weights }) do os.remove(path); end
for _, path in ipairs(backups) do os.remove(path); end
print('Preview, Back, Cancel and Confirm popup OK');
