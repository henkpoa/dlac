-- Run from the addon root: lua tests/ascensionxi_catalog.lua
-- Mount and flatten through the same runtime seam used by the pack gate.
table.insert(package.searchers or package.loaders, 1, function(name)
    local rel = name:match('^dlac\\(.+)$');
    if rel == nil then return nil; end
    return loadfile((rel:gsub('\\', '/')) .. '.lua');
end);
local sp = require('dlac\\gear\\serverpack');
sp._configLoader = function() return { server = 'ascensionxi' }; end;
sp.init();
assert(sp.active() == 'ascensionxi');

local oracle = require('dlac\\gear\\gearoracle');
local mp = require('dlac\\gear\\nativemp');
local race = 1;
mp.selfIndex = function() return 12; end;
mp.readRace = function(idx) assert(idx == 12); return race; end;
local bodies = {12654, 12655, 12656, 12657, 12658, 12658, 12659, 12660};
local function piece(id, score)
    return { Id = id, Name = 'Body' .. id, Level = 1, Jobs = { 'All' }, Stats = { Accuracy = score } };
end
local gear = { Body = {} };
package.loaded['dlac\\gear'] = gear;
for i, id in ipairs(bodies) do gear.Body[id] = piece(id, 100 - i); end
gear.Body[1] = piece(1, 1);
ashita = { events = { register = function() end } };
local optim = require('dlac\\gear\\gearoptim');
local function best()
    return optim.buildBestSet({job = 'WAR', level = 75, weights = { Accuracy = { perUnit = 1 } }}).slots.Body;
end
for look, id in ipairs(bodies) do
    race = look;
    for _, other in ipairs(bodies) do
        assert(oracle.raceAllowed(piece(other)) == (other == id));
    end
    local male = look == 1 or look == 3 or look == 5 or look == 8;
    for _, base in ipairs({ 11302, 14578 }) do
        assert(oracle.raceAllowed(piece(base)) == male);
        assert(oracle.raceAllowed(piece(base + 1)) ~= male);
    end
    assert(best() == 'Body' .. id, 'wrong best pick for ' .. look .. ': ' .. tostring(best()));
end
race = nil;
assert(best() == 'Body1');
sp._reset();
assert(oracle.raceAllowed(piece(12654)));
print('Race masks and weighted builds passed for all eight looks, unknown look and unmounted pack.');
