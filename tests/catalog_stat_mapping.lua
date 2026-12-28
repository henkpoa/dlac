table.insert(package.searchers or package.loaders, 1, function(name)
 local rel = name:match('^dlac\\(.+)$'); if rel then return loadfile((rel:gsub('\\', '/')) .. '.lua'); end
end)
local sp = require('dlac\\gear\\serverpack'); sp._configLoader = function() return {server='ascensionxi'} end; sp.init()
local ci = require('dlac\\gear\\catalogindex')
package.loaded['dlac\\gear'] = {NameToObject={}}
ashita = {events={register=function() end}}
local optim = require('dlac\\gear\\gearoptim')
local fmt = require('dlac\\gear\\gearfmt'); fmt.configure({effStats=function(r) return r.Stats end})
-- Duelist's Chapeau +1: the Warlock's Tabard lost its Enfeebling +15 in
-- AscensionXI's artifact rework (2026-10-20 pack).
local r = ci.rawById(15249)
local score = optim.score(r.Stats, {EnfeeblingMagicSkill={perUnit=2}})
print('tooltip: '..fmt.fullStatList(r.Stats))
print('list: '..fmt.statSummary(r))
print('score: '..score)
assert(score == 30, 'Duelist chapeau +1 must score 15 enfeebling skill x 2 = 30')
assert(fmt.fullStatList(r.Stats):find('Enfeebling',1,true), 'tooltip must name enfeebling skill')
assert(fmt.statSummary(r):find('Enfeebling',1,true), 'list must include enfeebling skill')
assert(fmt.statSummary(r):find('%(%+%d+ more%)'), 'summary must disclose omitted stats')
local aliases = require('dlac\\gear\\modaliases')
local sd = require('dlac\\gear\\statdefs')
local checked, found = 0, {}
for _, rec in pairs(ci.rawIndex()) do
 for key, value in pairs(rec.Stats or {}) do
  assert(not aliases[key], rec.Name .. ': raw server modifier ' .. key)
  found[key] = true
 end
end
-- The latent rows too: a stance set plans with them (servers\ascensionxi\stances.lua).
local latentsChecked = 0
for id, rows in pairs(dofile('servers/ascensionxi/data/latentstats.lua')) do
 for _, row in ipairs(rows) do
  assert(not aliases[row.stat], 'latent of item ' .. id .. ': raw server modifier ' .. row.stat)
  found[row.stat] = true
  latentsChecked = latentsChecked + 1
 end
end
for raw, canonical in pairs(aliases) do
 assert(sd.byKey[canonical], 'unregistered canonical stat: ' .. canonical)
 assert(sd.canon(raw) == canonical, 'stat metadata alias: ' .. raw)
 assert(found[canonical], 'catalog lost stat: ' .. canonical)
 local benefit = sd.byKey[canonical].lowerBetter and -15 or 15
 assert(optim.score({[canonical]=benefit}, {[raw]={perUnit=2}}) == 30,
  'legacy weight must still score: ' .. raw)
 assert(optim.score({[raw]=benefit}, {[canonical]={perUnit=2}}) == 30,
  'old stat table must still score: ' .. raw)
 checked = checked + 1
end
assert(optim.score({BlueMagicRecast=-14}, {BLUE_MAGIC_RECAST={perUnit=2}}) == 28)
assert(optim.score(r.Stats, {EnfeeblingMagicSkill={perUnit=2,cap=10}}) == 20)
assert(optim.score({EvasionSkill=5}, {Evasion={perUnit=2}}) == 0,
 'evasion skill must not be conflated with evasion')
assert(sd.canon('EVASION') == 'EvasionSkill' and sd.canon('evasion') == 'Evasion')
assert(optim.score({Evasion=7,EvasionSkill=5}, {evasion={perUnit=2}}) == 14)
assert(optim.score({Evasion=7,EvasionSkill=5}, {EVASION={perUnit=2}}) == 10)
assert(optim.score({WindInstrumentSkill=5}, {WindResistance={perUnit=2}}) == 0,
 'wind instrument skill must not be conflated with elemental resistance')
print('OK -- ' .. checked .. ' modifier aliases, ' .. latentsChecked .. ' latent rows, catalog vocabulary, display and scoring')
