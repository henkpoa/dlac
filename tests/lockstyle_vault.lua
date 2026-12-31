-- Run from the addon root: lua tests/lockstyle_vault.lua
ashita = { events = { register = function() end } };
table.insert(package.searchers or package.loaders, 1, function(name)
    local rel = name:match('^dlac\\(.+)$');
    if rel then return loadfile((rel:gsub('\\', '/')) .. '.lua'); end
end);
local bag = { Name = 'Bag Cap', Id = 100, Level = 1 };
local vault = { Name = 'Vault Cap', Id = 200, Level = 1, AugKey = 'old-roll' };
local gone = { Name = 'Gone Cap', Id = 300, Level = 1 };
package.loaded['dlac\\gear'] = {
    Head = { bag, vault, gone },
    NameToObject = { [bag.Name] = bag, [vault.Name] = vault, [gone.Name] = gone },
};
local owned = require('dlac\\gear\\ownedcache');
local importer = require('dlac\\gear\\gearimport');
local ls = require('dlac\\feature\\lockstyle');
local split = { avail = { [100] = 1 }, total = { [100] = 1 }, where = {}, aug = {} };
importer.foldVault(split, { [200] = 1 });
owned._splitOverride = split;
ls.wire({ ownsLook = owned.haveAppearance,
    ownedById = function(id) return ({ [100] = bag, [200] = vault, [300] = gone })[id]; end,
    allEquip = function() return {
        { Name = bag.Name, Id = 100, Slot = 'Head', Model = 1 },
        { Name = vault.Name, Id = 200, Slot = 'Head', Model = 2 },
        { Name = gone.Name, Id = 300, Slot = 'Head', Model = 3 },
    }; end,
});
assert(dofile('servers/ascensionxi/features.lua').menu.lockstyle == true);
assert(#ls._listFor('Head', '') == 2, 'bag and vault pieces appear; removed piece does not');
assert(#ls._listFor('Head', 'vault') == 1, 'vault-only appearance is searchable');
assert(ls._nameOwned(vault.Name), 'vault-only appearance can be saved');
assert(ls._ownedRec({ Id = 200 }) == vault, 'catalog picks recognize vault ownership');
assert(not ls._nameOwned(gone.Name), 'saved gear membership is not ownership');
assert(ls._ownedRec({ Id = 300 }) == nil, 'removed catalog piece is preview-only');
assert(#ls._listFor('Head', '', true) == 3, 'unowned preview remains available');
assert(split.avail[200] == nil, 'appearance ownership does not make vault gear equippable');
assert(ls._nameOwned('remove'), 'empty appearance is always allowed');
split.total[200] = nil;
assert(not ls._nameOwned(vault.Name), 'vault removal updates save eligibility');
assert(#ls._listFor('Head', '') == 1, 'vault removal updates picker');
owned._splitOverride = { avail = {}, total = {} };
assert(ls._nameOwned(vault.Name), 'unknown ownership preserves startup fallback');
-- AXI-428. Round trip a multi-weapon box and use the real apply executor
-- against an injected equipment reader and a recording packet sink.
local apply = require('dlac\\feature\\lockstyleapply');
local box = { active = 1, slots = { [1] = {
    name = 'RDM', set = { Head = bag.Name },
    byType = { Main = { Sword = 'Blade', Club = 'Hammer', Staff = 'Rod' },
               Sub = { Shield = 'Aegis', Dagger = 'Knife' },
               Range = { Archery = 'Bow', Marksmanship = 'Gun' } },
} } };
local text = ls._serialize(box);
local saved = assert((loadstring or load)(text))();
assert(ls._serialize(saved) == text and saved.slots[1].byType.Sub.Shield == 'Aegis');
assert(apply.weaponType('Sub','Aegis') == 'Shield' and apply.weaponType('Sub','Pole Grip') == 'Grip');
assert(apply.weaponType('Great Sword') == 'GreatSword');
local worn = { Main = 'Sword', Sub = 'Shield', Range = 'Archery' };
local types = { Blade='Sword', Hammer='Club', Rod='Staff', Knife='Dagger', Aegis='Shield', Bow='Archery', Gun='Marksmanship' };
local ids = { Blade=101, Hammer=102, Rod=103, Knife=104, Aegis=105, Bow=106, Gun=107, [bag.Name]=100 };
local sends, lost = {}, {};
local deps = {
    server = 'cexi',
    wornType = function(slot) return worn[slot]; end,
    recType = function(n) return types[n]; end,
    equippedId = function(slot) return worn[slot] and 42 or 0; end,
    resolveId = function(n) return ids[n]; end,
    owned = function(n) return not lost[n]; end,
    jobLevels = function() return nil; end,
    inject = function(p) sends[#sends + 1] = p; return true; end,
    emit = function() end,
};
local result = apply.apply(saved,1,deps);
local w = assert(result.watch);
assert(result.ok and sends[1][5] == 9 and sends[1][13] == 101 and sends[1][21] == 105 and sends[1][29] == 106);
worn.Main = 'Club';
apply.follow(w, 1);
worn.Main = 'Sword';
apply.follow(w, 1.25);
apply.follow(w, 2);
assert(#sends == 1, 'short swaps must not spam style changes');
worn.Main, worn.Sub = 'Club', 'Dagger';
apply.follow(w, 3);
apply.follow(w, 3.2);
assert(#sends == 1, 'wait for settle');
apply.follow(w, 3.6);
assert(#sends == 2 and sends[2][5] == 2 and sends[2][13] == 102 and sends[2][21] == 104, 'dual wield');
worn.Main, worn.Sub = 'Staff', nil;
apply.follow(w, 6);
apply.follow(w, 6.6);
assert(sends[3][5] == 1 and sends[3][10] == 0 and sends[3][13] == 103, 'two-handed only');
worn.Sub, worn.Main, worn.Range = 'Shield', 'Sword', 'Marksmanship';
lost.Aegis = true;
apply.follow(w, 9);
apply.follow(w, 9.6);
assert(sends[4][5] == 3 and sends[4][13] == 101 and sends[4][21] == 42 and sends[4][29] == 107,
       'lost ownership falls back to actual equipment');
apply.follow(w, 10);
apply.follow(w, 14);
assert(#sends == 4, 'unchanged type sends nothing');
worn.Range = 'Throwing';
apply.follow(w, 16);
apply.follow(w, 16.6);
assert(sends[5][5] == 1 and sends[5][10] == 2 and sends[5][13] == 42, 'range-only fallback');
assert(not apply.apply({slots={{set={Head=bag.Name}}}},1,deps).watch, 'legacy boxes have no watcher');
deps.server = 'ascensionxi';
local prior = #sends;
local axi = assert(apply.apply(saved,1,deps).watch);
local p = sends[prior+1];
assert(axi.server and p[8] == 0xA7 and string.char(p[81],p[82],p[83],p[84]) == 'AXW1');
assert(p[85] == 102 and p[87] == 103 and p[89] == 101 and p[109] == 104 and p[111] == 0);
assert(p[123] == 106 and p[125] == 107 and p[136] == 0);
worn.Main = 'Club';
apply.follow(axi,20);
apply.follow(axi,21);
assert(#sends == prior+1, 'AXI resolves swaps in the original appearance update');
axi.resync, axi.poll = true, 25;
apply.follow(axi,24);
assert(#sends == prior+1);
apply.follow(axi,25);
apply.follow(axi,30);
assert(#sends == prior+2 and sends[#sends][13] == 102 and sends[#sends][45] == 100);
print('lockstyle vault and weapon appearance tests passed');
