-- lua tests/ascensionxi_resonance.lua
-- Use the real trigger file loader, packet tap, transport and Default dispatch.
table.insert(package.searchers or package.loaders, 1, function(name)
    local rel = name:match('^dlac\\(.+)$');
    if rel then return loadfile((rel:gsub('\\', '/')) .. '.lua'); end
end);
local handlers, sent, now, armed, worn = {}, {}, 0, true, {};
ashita = { events = { register = function(_, key, fn) handlers[key] = fn; end } };
os.clock = function() return now; end;
gData = { GetPlayer = function() return { MainJob = 'RDM', MainJobLevel = 75, Status = 'Engaged' }; end };
package.loaded['dlac\\gear'] = { NameToObject = {} };
package.loaded['dlac\\feature\\equipengine'] = {
    nativeOn = function() return armed; end,
    equipSet = function(plan) worn = plan; end,
    state = {},
};
local sp = require('dlac\\gear\\serverpack');
sp._configLoader = function() return { server = 'ascensionxi' }; end;
sp.init();
assert(table.concat(sp.modules(), ','):find('resonance'));
local dispatch = require('dlac\\dispatch');
dispatch._charDirOverride = 'mock\\';
local transport = require('dlac\\servers\\ascensionxi\\transport');
transport._clock = os.clock;
transport._send = function(packet) sent[#sent + 1] = packet; return true; end;
local mod = require('dlac\\servers\\ascensionxi\\modules\\resonance\\init');
local receive = assert(handlers.dlac_axi_resonance);
local body;
io.open = function(path)
    if path == 'mock\\triggers\\RDM.lua' then
        return { read = function() return body; end, close = function() end };
    end
end
local mp = { when = { arcaneResonance = true }, set = 'MP' };
local tp = { when = { status = 'Engaged' }, set = 'TP' };
dispatch._nativeSets = { Dynamic = {}, MP = { Ring1 = 'Electrum Ring' }, TP = { Ring1 = 'Sniper Ring' } };
local function profile(rule)
    body = dispatch.serializeTriggers({ Default = { tp, rule } });
    dispatch.reloadTriggers();
    dispatch.dispatch('Default');
end
local function packet(...)
    local e = { id = 0x1E0, data = string.char(0,0,0,0, ...) };
    receive(e);
    return e.blocked;
end
local function step(seconds)
    now = now + seconds;
    mod.pump();
end
local function expectRing(name)
    worn = {};
    dispatch.dispatch('Default');
    assert(worn.Ring1 == name, 'expected ' .. name .. ', got ' .. tostring(worn.Ring1));
end
profile()
step(1)
assert(#sent == 0, 'opt-in only')
profile(mp)
assert(dispatch.usesDefaultFlag('arcaneresonance'), 'normalized profile')
expectRing('Sniper Ring')
step(1)
assert(#sent == 1 and sent[1][5] == 0xD6 and sent[1][10] == 1)
assert(packet(0xD6, sent[1][6], 0, 0))
assert(not packet(0xDD,0,0,0))
assert(packet(0xDE,0,0,0,1,10))
assert(packet(0xDE,0,0,0,2,10,176,4))
assert(packet(0xDE,1,0,0,1,10,176,4))
assert(packet(0xDE,0,0,0,1,10,255,255))
expectRing('Sniper Ring')
assert(packet(0xDE,0,0,0,1,10,176,4)) -- 1200 ms
local engine = package.loaded['dlac\\feature\\equipengine']
engine.state.petAction = { Completion = now + 1 }
worn = {}
dispatch.dispatch('Default')
assert(next(worn) == nil, 'pet action gear stays on')
engine.state.petAction = nil
expectRing('Electrum Ring')
step(1.2)
expectRing('Electrum Ring')
step(0.5)
expectRing('Sniper Ring')
assert(packet(0xDE,0,0,0,1,10,208,7)) -- 2000 ms
assert(packet(0xDE,0,0,0,1,10,176,4))
step(1.8)
expectRing('Electrum Ring')
receive({ id = 0x00B })
expectRing('Sniper Ring')
step(5)
assert(#sent == 1)
receive({ id = 0x00A })
step(2)
assert(#sent == 2 and packet(0xD6,sent[2][6],0,0))
step(31)
assert(#sent == 3 and packet(0xD6,sent[3][6],0,0))
profile({ when = {}, cases = { { op = '|', when = {}, whenAny = { mp.when } } }, set = 'MP' })
assert(dispatch.usesDefaultFlag('arcaneresonance'), 'nested case')
armed = false
step(1)
assert(#sent == 4 and sent[4][10] == 0 and packet(0xD6,sent[4][6],0,0))
armed = true
profile()
step(1)
assert(#sent == 4)
profile(mp)
step(1)
assert(#sent == 5 and packet(0xD6,sent[5][6],3,0))
step(1)
assert(#sent == 6 and packet(0xD6,sent[6][6],0,0))
profile()
step(1)
assert(#sent == 7 and sent[7][10] == 0)
step(3)
step(2)
assert(#sent == 8 and sent[8][10] == 0 and packet(0xD6,sent[8][6],0,0))
profile(mp)
step(1)
assert(#sent == 9 and packet(0xD6,sent[9][6],1,0))
step(60)
assert(#sent == 9, 'older server')
sp.provide('arcaneResonance', nil)
assert(not dispatch._matchers.arcaneresonance(true, {}))
print('Arcane Resonance trigger and subscription passed')
