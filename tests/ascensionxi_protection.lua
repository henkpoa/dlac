-- lua tests/ascensionxi_protection.lua
table.insert(package.searchers or package.loaders, 1, function(name)
    local rel = name:match('^dlac\\(.+)$');
    if rel then return loadfile((rel:gsub('\\', '/')) .. '.lua'); end
end);
local handlers, now, distance = {}, 0, 81;
ashita = { events = { register = function(_, k, fn) handlers[k] = fn; end } };
os.clock = function() return now; end;
local party = {
    GetMemberServerId = function(_, i) return ({ [0] = 100, 200, 300 })[i] or 0; end,
    GetMemberTargetIndex = function(_, i) return 10 + i; end,
    GetMemberIsActive = function(_, i) return i < 3 and 1 or 0; end,
};
local entity = {
    GetDistance = function() return distance; end,
    GetServerId = function(_, i) return (i - 9) * 100; end,
};
AshitaCore = { GetMemoryManager = function() return {
    GetParty = function() return party; end, GetEntity = function() return entity; end,
} end };
local worn = {};
gData = { GetPlayer = function() return { MainJob = 'RDM', MainJobLevel = 75, Status = 'Engaged' }; end };
package.loaded['dlac\\gear'] = { NameToObject = {} };
local engine = require('dlac\\feature\\equipengine');
engine.nativeOn = function() return true; end;
engine.equipSet = function(plan) worn = plan; end;
local sp = require('dlac\\gear\\serverpack');
sp._configLoader = function() return { server = 'ascensionxi' }; end;
sp.init();
assert(table.concat(sp.modules(), ','):find('protection'));
-- Use the same loader as a client. A bare require can register a handler
-- and still fail the module contract by returning Lua's default true.
local mods, allModules = require('dlac\\feature\\servermods'), sp.modules;
sp.modules = function() return { 'protection' }; end;
mods.load();
sp.modules = allModules;
assert(type(mods.get('protection')) == 'table', 'Protection must mount in the server pack');
assert(mods.get('protection') == sp.service('incomingProtection'));
local dispatch = require('dlac\\dispatch');
dispatch._charDirOverride = 'mock\\';
local body;
io.open = function(path)
    if path == 'mock\\triggers\\RDM.lua' then
        return { read = function() return body; end, close = function() end };
    end
end
dispatch._nativeSets = { Dynamic = {}, Guard = { Ear1 = 'Brachyura Earring' }, TP = { Ear1 = 'Suppanomimi' } };
body = dispatch.serializeTriggers({ Default = {
    { when = { status = 'Engaged' }, set = 'TP' },
    { when = { incomingProtection = true }, set = 'Guard' },
} });
dispatch.reloadTriggers();
local function expectEar(name)
    worn = {};
    dispatch.dispatch('Default');
    assert(worn.Ear1 == name, 'expected ' .. name .. ', got ' .. tostring(worn.Ear1));
end
expectEar('Suppanomimi');
assert(dispatch.usesDefaultFlag('incomingprotection'));
local active = sp.service('incomingProtection').active;
local receive = handlers.dlac_axi_protection;
local function cast(actor, target, spell, category, param)
    local bytes = {};
    for i = 1, 40 do bytes[i] = 0; end
    local function put(offset, n)
        while n > 0 do
            local at = math.floor(offset / 8) + 1;
            bytes[at] = bytes[at] + n % 2 * 2 ^ (offset % 8);
            offset, n = offset + 1, math.floor(n / 2);
        end
    end
    put(40, actor); put(72, 1); put(82, category or 8); put(86, param or 24931);
    put(150, target); put(182, 1); put(213, spell);
    receive({ id = 0x028, data = string.char(table.unpack(bytes)) });
end
for id = 43, 52 do
    cast(200, 300, id); assert(not active());
    cast(200, 100, id); assert(active());
    cast(200, 100, id, 4); assert(not active());
end
for id = 125, 134 do
    cast(400, 400, id); assert(not active());
    distance = 144; cast(200, 200, id); assert(not active());
    distance = 81; cast(200, 200, id); assert(active());
    cast(300, 300, id); cast(200, 200, id, 8, 28787); assert(active());
    cast(300, 300, id, 4); assert(not active());
end
cast(100, 100, 125); assert(active());
expectEar('Brachyura Earring');
receive({ id = 0x00B }); assert(not active());
expectEar('Suppanomimi');
cast(200, 100, 1); assert(not active());
cast(200, 100, 48); now = now + 6; assert(not active());
print('Incoming Protection passed');
