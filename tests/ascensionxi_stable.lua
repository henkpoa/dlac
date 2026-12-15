-- Run from a clean DLAC checkout: lua tests/ascensionxi_stable.lua
-- No server checkout, installed addon or player configuration is required.
table.insert(package.searchers or package.loaders, 1, function(name)
    local rel = name:match('^dlac\\(.+)$');
    if rel then return loadfile((rel:gsub('\\', '/')) .. '.lua'); end
end);
local sp = require('dlac\\gear\\serverpack');
sp._configLoader = function() return { server = 'ascensionxi' }; end;
sp.init();
local mounted = {};
for _, name in ipairs(sp.modules()) do mounted[name] = true; end
assert(mounted.stable and mounted.gearvault and mounted.pldgauge and mounted.telemetry);
local catalog = require('dlac\\servers\\ascensionxi\\modules\\stable\\catalog');
assert(#catalog == 67);
local traits, moves, traitCount, moveCount = {}, {}, 0, 0;
for _, entry in ipairs(catalog) do
    assert(entry.name and #entry.moves > 0 and entry.catchMinLevel <= entry.catchMaxLevel);
    local guide = entry.guide;
    assert(guide.trait ~= '' and guide.role ~= '' and guide.effect ~= '' and guide.tip ~= '');
    if guide.trait == 'Opportunist' then assert(guide.effect:find('Double Attack +5%', 1, true)); end
    assert(guide.swings >= 1 and guide.swings <= 3 and #guide.baseHp == 3);
    assert(#guide.attributes == 7 and #guide.combat == 6);
    for i, hp in ipairs(guide.baseHp) do
        assert(hp.level == 25 * i and hp.shiny == hp.normal + math.floor(hp.normal / 10));
    end
    for _, rows in ipairs({ guide.attributes, guide.combat }) do
        for _, row in ipairs(rows) do
            assert(row.stat ~= '' and row.rank:match('^[A-G]$'));
            assert(row.shiny == row.normal + math.floor(row.normal / 10));
        end
    end
    if not traits[guide.trait] then
        traits[guide.trait] = entry.family;
        traitCount = traitCount + 1;
    end
    assert(traits[guide.trait] == entry.family);
    for _, move in ipairs(entry.moves) do
        assert(move.chain and move.area and move.description ~= '');
        if not moves[move.name] then moves[move.name], moveCount = move, moveCount + 1; end
    end
    for _, suffix in ipairs({ '', '-shiny' }) do
        local f = assert(io.open('servers/ascensionxi/assets/stable/' .. entry.key .. suffix .. '.png', 'rb'));
        assert(f:read(8) == '\137PNG\13\10\26\10'); f:close();
    end
end
assert(traitCount == 37 and moveCount == 120);
assert(not moves.Spoil and not moves.Obfuscate);
assert(moves.Roar.charges == 1 and moves['Palsy Pollen'].charges == 1 and moves['Fuscous Ooze'].charges == 1);
assert(moves['Dream Flower'].level == 25 and moves['Dream Flower'].charges == 2);
assert(moves['Leaf Dagger'].level == 55 and moves['Leaf Dagger'].chain == 'Scission');
assert(moves['Random Needles'].chain == 'Scission');
assert(moves['Chomp Rush'].chain == 'Impaction');
local picker = {};
for _, ability in ipairs(require('dlac\\servers\\ascensionxi\\data\\abilities')) do
    picker[ability.Name] = ability.Jobs.BST;
end
for name, move in pairs(moves) do
    assert(picker[name] == move.level, 'Ready picker level mismatch for ' .. name);
end
assert(moves['Wing Cutter'].area:find('80% to two', 1, true));
local handlers, tab = {}, nil;
ashita = { events = { register = function(_, name, fn) handlers[name] = fn; end } };
package.loaded.imgui = {};
package.loaded['dlac\\ui\\filetex'] = {};
package.loaded['dlac\\ui\\uihost'] = { register = function(spec) tab = spec.tabs[1]; end };
local job, now, sends = 1, 10, {};
AshitaCore = { GetMemoryManager = function() return { GetPlayer = function() return {
    GetMainJob = function() return job; end,
}; end }; end };
local transport = require('dlac\\servers\\ascensionxi\\transport');
transport._clock = function() return now; end;
transport._send = function(packet) sends[#sends + 1] = packet; return true; end;
local stable = require('dlac\\servers\\ascensionxi\\modules\\stable\\init');
assert(tab and tab.label == 'Stable', 'Stable browsing is available off main-job BST');
assert(handlers.dlac_bst_stable and handlers.dlac_bst_ready_gauge);
stable.pump(); handlers.dlac_bst_ready_gauge();
assert(#sends == 0 and stable._cooldownView() == nil, 'non-BST must not poll or draw');
job = 9; now = 13; stable.pump();
assert(tab.label == 'Stable' and type(tab.render) == 'function');
assert(#sends == 1 and sends[1][5] == 0xF6, 'BST must use the real shared transport');
local op, seq = sends[1][5], sends[1][6];
handlers.dlac_bst_stable({ id = 0x00B });
now = 17; stable.pump();
assert(#sends == 1 and stable._cooldownView() == nil, 'zone-out must suspend requests and clear the gauge');
handlers.dlac_bst_stable({ id = 0x00A });
now = 21; stable.pump();
assert(#sends == 2 and sends[2][5] == 0xF6, 'zone-in must resume through the transport');
handlers.dlac_bst_stable({ id = 0x00B });
job = 1; handlers.dlac_bst_stable({ id = 0x00A }); now = 25; stable.pump();
assert(#sends == 2, 'changing jobs must stop gauge requests');
print('Stable clean-install checks passed: pack mount, 67 entries, 134 PNGs, UI registration, real transport and job/zone lifecycle.');
