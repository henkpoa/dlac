-- lua tests/fishing_movement.lua
-- Use the full Default dispatch so a missing Fishing claim, a stale plan
-- or an ignored lock cannot pass just by producing the right helper value.
table.insert(package.searchers or package.loaders, 1, function(name)
    local rel = name:match('^dlac\\(.+)$');
    if rel then return loadfile((rel:gsub('\\', '/')) .. '.lua'); end
end);
local player = { MainJob = 'WAR', SubJob = 'SAM', MainJobLevel = 75, MainJobSync = 75,
                 SubJobSync = 37, Status = 'Idle', IsMoving = false };
gData = { GetPlayer = function() return player; end };
ashita = { events = { register = function() end } };
gState = { CurrentCall = 'N/A', Disabled = {} };
local plan, sends;
package.loaded['dlac\\feature\\equipengine'] = {
    nativeOn = function() return true; end, state = { tripped = false },
    equipSet = function(t) plan = t; sends = sends + 1; end,
};
local bags = { ['dune boots'] = 1, ['trails'] = 1, ['angler boots'] = 1,
               ["fisher's rope"] = 1, ['angler ring'] = 1, ['idle boots'] = 1 };
package.loaded['dlac\\feature\\bagindex'] = { counts = function() return {}, bags, 1; end };
package.loaded['dlac\\gear'] = { NameToObject = {} };
package.loaded['dlac\\utils'] = {};
package.loaded['dlac\\profiles'] = { triggersPath = function() end };
local d = require('dlac\\dispatch');
d._charDirOverride = 'fishing-test/';
local files = {
    ['triggers\\WAR.lua'] = [[return {Default={
        { when={status='Idle'}, set='Idle' },
        { when={moving=true}, set='Travel' },
    }}]],
    ['fishstate.lua'] = [[return {enabled=true, at=1}]],
};
local realOpen = io.open;
io.open = function(path, mode)
    if path:sub(1,13) ~= 'fishing-test/' then return realOpen(path, mode); end
    local text = files[path:sub(14)];
    if text then return { read = function() return text; end, close = function() end }; end
end;
local function rung(name) return { { name = name, score = 1, level = 1 } }; end
d._autoOverride = {
    fish = { feet = rung('Angler Boots'), waist = rung("Fisher's Rope"), ring1 = rung('Angler Ring') },
    mv = { trails = 12, ['dune boots'] = 0, ['idle boots'] = 8, ['fast ring'] = 10 },
    mpMoveYield = false,
};
d._nativeSets = { Idle = { Feet = 'Idle Boots' }, Travel = { Feet = 'Trails', Ring1 = 'Fast Ring' } };
local function check(label, moving, want)
    player.IsMoving, sends, plan = moving, 0, nil;
    d.dispatch('Default');
    assert(sends == 1, label .. ': expected one equip plan, got ' .. sends);
    local feet = type(plan.Feet) == 'table' and plan.Feet.Name or plan.Feet;
    assert(feet == want, label .. ': expected ' .. tostring(want) .. ', got ' .. tostring(feet));
    assert(plan.Ring1 == 'Angler Ring' and plan.Waist == "Fisher's Rope", label .. ': other fishing slots changed');
end
check('still', false, 'Angler Boots');
check('running with movement boots', true, 'Trails');
check('stopped', false, 'Angler Boots');
d._nativeSets.Travel.Feet = nil;
check('no configured movement pair, despite speed gear in Idle', true, 'Angler Boots');
d._nativeSets.Travel.Feet = 'Dune Boots';
check('no speed bonus', true, 'Angler Boots');
d._nativeSets.Travel.Feet = { Name = 'Trails' };
check('table form', true, 'Trails');
bags.trails = nil;
check('boots gone from bags', true, 'Angler Boots');
bags.trails = 1;
d.locks.feet = true;
check('locked', true, nil);
d.locks.feet = nil;
d._nativeSets.Travel.Feet = 'Trails';
d._autoOverride.mpMoveYield = true;
check('independent of MaxMP checkbox', true, 'Trails');
d._nativeSets.Travel.Feet = 'dlac:AutoAcc:3:8:Accuracy Boots|Trails';
check('running uses the idle AutoAcc fallback', true, 'Trails');
d._nativeSets.Travel.Feet = 'dlac:AutoAcc:3:8:Trails|Dune Boots';
check('tag alone gives no speed while idle', true, 'Angler Boots');
d._nativeSets.Travel.Feet = 'Trails';
local ctx = { event = 'Default', player = player };
local moving = { when = { moving = true }, sets = { 'Travel' } };
local other = { when = { status = 'Idle' }, equip = { Feet = 'Dune Boots' } };
assert(d._fishYieldsFeet({ other, moving }, ctx));
assert(not d._fishYieldsFeet({ moving, other }, ctx));
local compound = { whenAny = { { moving = true } }, equip = { Feet = 'Trails' } };
assert(d._fishYieldsFeet({ compound }, ctx));
compound.whenAny[2] = { status = 'Idle' };
assert(not d._fishYieldsFeet({ compound }, ctx), 'a rule also active while stationary');
compound = { when = { status = 'Idle' }, cases = { { op = '&', when = { moving = true } } }, sets = { 'Travel' } };
assert(d._fishYieldsFeet({ compound }, ctx));
compound.cases[1].op = '|';
assert(not d._fishYieldsFeet({ compound }, ctx));
assert(player.IsMoving, 'the stationary comparison changed the player');
local mv = d._autoOverride.mv;
d._autoOverride.mv = 7;
assert(not d._fishYieldsFeet({ moving }, ctx), 'malformed speed data');
d._autoOverride.mv = mv;
check('stationary again', false, 'Angler Boots');
io.open = realOpen;
print('Fishing movement dispatch passed.');
