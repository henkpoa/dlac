-- lua tests/ascensionxi_rdmgauge.lua   (from the dlac repo root)
-- The AscensionXI Red Mage blade gauge: the 0x1E0 slot-5 client (ops 0xD5,
-- 0xDD), its packet budget (one subscribe per zone, nothing more), the
-- stance check, the timers it counts down itself, the text and art (drawn
-- into a recording draw list), the shared /dl gauge command and the demo
-- loop. Server contract: ascensionxi repo,
-- documentation/custom/rdm-blade-gauge.md (modules/custom/lua/job_gauge_wire.lua).
table.insert(package.searchers or package.loaders, 1, function(name)
    local rel = name:match('^dlac\\(.+)$');
    if rel then return loadfile((rel:gsub('\\', '/')) .. '.lua'); end
end);

local checks = 0;
local function check(cond, msg)
    checks = checks + 1;
    if not cond then error('FAIL: ' .. msg, 2); end
end

local sp = require('dlac\\gear\\serverpack');
sp._configLoader = function() return { server = 'ascensionxi' }; end;
sp.init();
local mounted, order = false, {};
for i, name in ipairs(sp.modules()) do
    order[name] = i;
    if name == 'rdmgauge' then mounted = true; end
end
check(mounted, 'the AscensionXI pack mounts the rdmgauge module');
check(order.whmgauge ~= nil and order.dncstatus ~= nil and order.pldgauge ~= nil and order.rnggauge ~= nil,
      'beside the other job gauge slots');

local handlers = {};
ashita = { events = { register = function(kind, name, callback) handlers[name] = { kind = kind, fn = callback }; end } };

-- A stub imgui, loaded the way every dlac file loads it (require, never a global).
local ui = { begins = 0, draws = 0, texts = {}, dummy = nil, tooltip = nil };
local stubDl = setmetatable({}, { __index = function(_, method)
    return function(_, _, _, text)
        ui.draws = ui.draws + 1;
        if method == 'AddText' then ui.texts[#ui.texts + 1] = text; end
    end;
end });
local hovered = false;
package.loaded['imgui'] = {
    SetNextWindowPos = function() end,
    PushStyleVar = function() end,
    PopStyleVar = function() end,
    Begin = function(name) ui.begins = ui.begins + 1; ui.name = name; return true; end,
    End = function() end,
    GetCursorScreenPos = function() return 100, 200; end,
    Dummy = function(size) ui.dummy = size; end,
    IsItemHovered = function() return hovered; end,
    GetWindowDrawList = function() return stubDl; end,
    GetColorU32 = function() return 0xFFFFFFFF; end,
    SetTooltip = function(text) ui.tooltip = text; end,
    TextColored = function() end,
    GetWindowPos = function() return 100, 200; end,
};
local mod   = require('dlac\\servers\\ascensionxi\\modules\\rdmgauge\\init');
local gauge = require('dlac\\servers\\ascensionxi\\modules\\rdmgauge\\gauge');
local wire  = require('dlac\\servers\\ascensionxi\\modules\\rdmgauge\\wire');
local draw  = require('dlac\\servers\\ascensionxi\\modules\\rdmgauge\\draw');
local demo  = require('dlac\\servers\\ascensionxi\\modules\\rdmgauge\\demo');
local transport = require('dlac\\servers\\ascensionxi\\transport');
-- init.lua's own seams, before the suite replaces them (stage 8 checks them below).
local initPlayer, initSpellName, initSend, initShown = gauge._player, gauge._spellName, gauge._send, gauge._shown;
check(sp.service('rdmGauge') == gauge, 'the module provides the rdmGauge service');
check(type(mod.pump) == 'function', 'the module hands its beat to the servermods pump');
check(transport.producerOf(0xD5) == 'rdm gauge' and transport.producerOf(0xDD) == 'rdm gauge',
      'the shared gate knows slot 5 as its own producer');
check(transport.producerOf(0xD0) == 'whm gauge' and transport.producerOf(0xD1) == 'dnc status'
      and transport.producerOf(0xD2) == 'pld gauge' and transport.producerOf(0xD3) == 'rng gauge',
      'slots 0 to 3 keep their producers');

-- ---------------------------------------------------------------------------
-- wire
-- ---------------------------------------------------------------------------
local DISTORTION, LIGHT, ICE, THUNDER, BLIZZARD_II = 10, 13, 2, 5, 150;
local S0 = { blade = 2, bladeChain = 0, bladeLevel = 2, bladeElement = ICE, bladeSpell = BLIZZARD_II, bladeSeconds = 47,
             enspellElement = THUNDER, enspellLevel = 3, enspellSeconds = 312, enspellTotal = 540,
             gatherChain = DISTORTION, gatherLevel = 2, gatherSeconds = 21, flags = 1, rev = 258 };
-- The shared vector: the server's tools/tests/job_gauge_wire.lua encodes
-- these same 22 bytes.
local VECTOR = '01 05 02 00 02 02 96 00 2F 00 05 03 38 01 1C 02 0A 02 15 01 02 01';
local function hex(s)
    local out = {};
    for i = 1, #s do out[#out + 1] = string.format('%02X', s:byte(i)); end
    return table.concat(out, ' ');
end
local bytes = wire.encodeState(S0);
check(hex(bytes) == VECTOR, 'STATE matches the server test vector: ' .. hex(bytes));
check(#bytes == wire.STATE_SIZE, 'STATE is 22 bytes');
local back = wire.state(bytes);
for field, value in pairs(S0) do
    check(back[field] == value, 'STATE round-trips ' .. field);
end
check(back.job == 5, 'the Red Mage frame');
check(wire.hasFlag(back.flags, wire.flag.IN_STANCE), 'IN_STANCE decodes');
check(wire.state(bytes:sub(1, 21)) == nil, 'a short STATE is refused');
check(wire.state('\2' .. bytes:sub(2)) == nil, 'another protocol is refused');
local odd = wire.state(wire.encodeState({ blade = 9, bladeChain = 40, bladeLevel = 9, bladeElement = 7,
      enspellElement = 9, enspellLevel = 7, enspellSeconds = 600, enspellTotal = 540, gatherChain = 17, gatherLevel = 8 }));
check(odd.blade == 0 and odd.bladeChain == 0 and odd.bladeLevel == 4 and odd.bladeElement == 0,
      'an unknown blade state, chain and element read as none, and a level clamps to 4');
check(odd.enspellElement == 0 and odd.enspellLevel == 4 and odd.gatherChain == 0 and odd.gatherLevel == 4,
      'the same for the enspell and the chain in the air');
check(odd.enspellTotal == 600, 'a total shorter than the seconds left grows to them');
check(wire.state(wire.encodeState({ blade = 1, bladeChain = 0 })).blade == 0, 'a held chain with no chain is an empty blade');
check(wire.state(wire.encodeState({ blade = 2, bladeElement = 0 })).blade == 0, 'a charge with no element is an empty blade');
check(wire.newer(0, 65535) and wire.newer(5, 4) and not wire.newer(4, 5) and not wire.newer(7, 7),
      'rev comparison survives the wrap');
check(wire.ours(0xD5) and wire.ours(0xDD) and not wire.ours(0xD0) and not wire.ours(0xD2)
      and not wire.ours(0xDA) and not wire.ours(0xD3) and not wire.ours(0xD4) and not wire.ours(0xDC), 'only slot 5 is ours');
local sub = wire.subscribe(300, true);
check(#sub == 12 and sub[5] == 0xD5 and sub[6] == 300 % 256 and sub[9] == 1 and sub[10] == 1,
      'SUBSCRIBE: op 0xD5, seq, protocol 1, mode 1');
check(wire.subscribe(1, false)[10] == 0, 'stop = mode 0');
local f = wire.incoming(wire.s2cFrame(0xDD, 0, 0, bytes) .. string.rep('\0', 400));
-- 4 + 4 + 22 bytes, padded to whole words: the payload carries 2 bytes of
-- padding, which the STATE decode ignores.
check(f.op == 0xDD and f.seq == 0 and #f.payload == 24 and f.payload:sub(1, 22) == bytes
      and wire.state(f.payload).rev == 258, 'incoming trims to the declared size');

-- ---------------------------------------------------------------------------
-- gauge: requests
-- ---------------------------------------------------------------------------
local time, sent, last, direct = 1000, 0, nil, nil;
local received, abandoned = {}, {};
local player = { job = 1, level = 75, buffs = {} };
local shown = true;
gauge._clock     = function() return time; end;
gauge._send      = function(p) sent = sent + 1; last = p; return true; end;
gauge._received  = function(op, seq) received[#received + 1] = { op, seq }; return true; end;
gauge._abandon   = function(op, seq) abandoned[#abandoned + 1] = { op, seq }; end;
gauge._direct    = function(p) direct = p; end;
gauge._player    = function() return player; end;
gauge._shown     = function() return shown; end;
gauge._spellName = function(id) return id == BLIZZARD_II and 'Blizzard II' or nil; end;
gauge.setDemo(nil);
gauge.reset();

local FOCUS, TRANCE = gauge.BUFF.FOCUS, gauge.BUFF.TRANCE;
check(FOCUS == 520 and TRANCE == 521, 'the Duelist stance buff icons the server sends');

local receive = assert(handlers.dlac_axi_rdmgauge).fn;
local function deliver(data)
    local e = { id = 0x1E0, data = data .. string.rep('\0', 64) };
    receive(e);
    return e.blocked == true;
end
local function st(over)
    local base = { blade = 0, bladeChain = 0, bladeLevel = 0, bladeElement = 0, bladeSpell = 0, bladeSeconds = 0,
                   enspellElement = 0, enspellLevel = 0, enspellSeconds = 0, enspellTotal = 0,
                   gatherChain = 0, gatherLevel = 0, gatherSeconds = 0, flags = 1, rev = 1 };
    for k, val in pairs(over or {}) do base[k] = val; end
    return base;
end
local function reply(seq, status, state)
    return deliver(wire.s2cFrame(0xD5, seq, status, state and wire.encodeState(state) or ''));
end
local function push(state) return deliver(wire.s2cFrame(0xDD, 0, 0, wire.encodeState(state))); end
local function zoneIn() receive({ id = 0x00A, data = string.rep('\0', 16) }); end
local function zoneOut() receive({ id = 0x00B, data = '' }); end

zoneIn();
time = 1010; mod.pump(); mod.pump();
check(sent == 0, 'a Warrior never subscribes');
check(gauge.view() == nil, 'and draws nothing');

player = { job = 5, level = 75, buffs = {} };
zoneIn();
time = 1012; mod.pump();
check(sent == 0, 'nothing asked while the zone settles');
time = 1013.5; mod.pump(); mod.pump(); mod.pump();
check(sent == 1 and last[5] == 0xD5 and last[10] == 1, 'a RDM subscribes once the zone settles: one request');
local seq1 = last[6];
player.buffs = { [FOCUS] = true };
check(gauge.view() == nil, 'a stance up before the server has answered: nothing drawn');

check(not deliver('\0\0\0\0' .. string.char(0x80, 1, 0, 0)), 'another partition is left alone');
check(not deliver(wire.s2cFrame(0xD8, 0, 0, string.rep('\1', 16))), 'the White Mage slot is left to its tap');
check(not deliver(wire.s2cFrame(0xDA, 0, 0, string.rep('\1', 14))), 'the Paladin slot is left to its tap');
check(reply((seq1 + 1) % 256, 0, S0), 'a reply to another seq is still blocked');
check(gauge.debugState().sub == 'pending', 'but it does not answer the request');
check(reply(seq1, 0, st({ rev = 10 })), 'the reply is blocked');
check(#received == 1 and received[1][1] == 0xD5 and received[1][2] == seq1, 'the reply frees the shared gate');
check(gauge.debugState().sub == 'live', 'subscribed');
time = 1100; for _ = 1, 50 do mod.pump(); end
check(sent == 1, 'no polling: a live subscription asks nothing more');

-- ---------------------------------------------------------------------------
-- gauge: what is drawn
-- ---------------------------------------------------------------------------
local v = gauge.view();
check(v ~= nil and v.blade == nil and v.enspell == nil and v.gather == nil, 'in a stance with nothing held: an empty gauge');
player.buffs = {};
check(gauge.view() == nil, 'no Duelist stance: nothing drawn');
player.buffs = { [419] = true };
check(gauge.view() == nil, 'Composure is not a Duelist stance');
player.buffs = { [TRANCE] = true };
check(gauge.view() ~= nil, 'Duelist\'s Trance shows it too');

-- A chain lands and can be gathered.
push(st({ gatherChain = DISTORTION, gatherLevel = 2, gatherSeconds = 30, rev = 11 }));
v = gauge.view();
check(v.gather ~= nil and v.gather.chain == DISTORTION and v.gather.level == 2, 'the chain in the air');
check(v.gather.left == 30 and v.gather.fraction == 1, 'thirty seconds, a full bar');
check(v.gather.flash == 0, 'a new part flashes');
time = 1110;
v = gauge.view();
check(v.gather.left == 20 and math.abs(v.gather.fraction - 20 / 30) < 1e-9, 'counted down by the client, with no push');
check(v.gather.flash == nil, 'the flash is over');
check(sent == 1, 'and no request was sent for it');
time = 1131;
check(gauge.view().gather == nil, 'out of time: the box empties without waiting for the server');

-- Skyward Edge: the blade holds the chain.
time = 1200;
push(st({ blade = 1, bladeChain = DISTORTION, bladeLevel = 2, bladeSeconds = 180, rev = 12 }));
v = gauge.view();
check(v.blade ~= nil and v.blade.chain == DISTORTION and v.blade.level == 2 and v.blade.element == nil, 'a chain held');
check(v.blade.left == 180 and v.blade.fraction == 1, 'three minutes, a full bar');
check(v.gather == nil, 'nothing more in the air');

-- A push that arrives late with the timer already running keeps the bar honest.
push(st({ blade = 1, bladeChain = DISTORTION, bladeLevel = 2, bladeSeconds = 135, rev = 13 }));
check(math.abs(gauge.view().blade.fraction - 135 / 180) < 1e-9, 'the same chain, re-sent with 135 s: three quarters of the bar');

-- The nuke cast on yourself: a charged blade.
push(st({ blade = 2, bladeElement = ICE, bladeSpell = BLIZZARD_II, bladeLevel = 2, bladeSeconds = 180, rev = 14 }));
v = gauge.view();
check(v.blade.element == ICE and v.blade.chain == nil and v.blade.level == 2, 'a charged blade');
check(v.blade.spell == 'Blizzard II', 'with the nuke\'s name for the hover text');
check(v.blade.fraction == 1 and v.blade.flash == 0, 'a new part: its bar starts full and it flashes');

-- Spellblade: Enspell III.
push(st({ enspellElement = ICE, enspellLevel = 2, enspellSeconds = 540, enspellTotal = 540, rev = 15 }));
v = gauge.view();
check(v.blade == nil, 'the blade is spent');
check(v.enspell ~= nil and v.enspell.element == ICE and v.enspell.level == 2 and v.enspell.left == 540, 'Enspell III');
time = 1470;
v = gauge.view();
check(v.enspell.left == 270 and v.enspell.fraction == 0.5, 'half of nine minutes left, half a bar');

-- An older push is ignored; a newer one is taken.
push(st({ rev = 9 }));
check(gauge.view().enspell ~= nil, 'a push older than the last state is ignored');
push(st({ rev = 16 }));
check(gauge.view().enspell == nil, 'a newer one empties the gauge');

-- ---------------------------------------------------------------------------
-- draw: text and geometry
-- ---------------------------------------------------------------------------
check(draw.clock(42) == '42s' and draw.clock(59.2) == '1:00' and draw.clock(522) == '8:42' and draw.clock(0) == '0s',
      'seconds below a minute, minutes and seconds above');
local t = draw.text({});
check(t.blade.label == 'Blade' and not t.blade.lit and t.blade.right == '', 'an empty blade is its greyed title');
check(t.enspell.label == 'Enspell III' and not t.enspell.lit, 'no Enspell III: the greyed title, with no "No"');
check(t.gather.label == 'In the air' and not t.gather.lit, 'nothing in the air: the greyed title');
t = draw.text({ blade = { chain = DISTORTION, level = 2, left = 41.2 } });
check(t.blade.label == 'Distortion Lv 2' and t.blade.right == '42s' and t.blade.lit, 'a held chain, by name');
check(not t.blade.gold, 'a held chain without Chain Blade is not gold');
t = draw.text({ blade = { chain = DISTORTION, level = 2, left = 41.2, armed = true } });
check(t.blade.label == 'Distortion Lv 2' and t.blade.gold == true, 'Chain Blade turns the held chain gold and keeps its label');
check(draw.tooltip({ blade = { chain = DISTORTION, level = 2, left = 41, armed = true } }):find('Chain Blade is on it', 1, true) ~= nil,
      'the tooltip says Chain Blade is on it');
check(draw.tooltip({ blade = { chain = DISTORTION, level = 2, left = 41 } }):find('Chain Blade readies it', 1, true) ~= nil,
      'and what Chain Blade would do while it is not');
check(wire.flag.CHAIN_BLADE == 0x02 and wire.hasFlag(0x03, wire.flag.CHAIN_BLADE) and not wire.hasFlag(0x01, wire.flag.CHAIN_BLADE),
      'the Chain Blade flag is bit 1');
t = draw.text({ blade = { element = ICE, level = 3, left = 9 }, enspell = { element = THUNDER, level = 4, left = 522 },
                gather = { chain = 15, level = 4, left = 12 } });
check(t.blade.label == 'Ice charge Lv 3', 'a charge, by element');
check(t.enspell.label == 'Enthunder III Lv 4' and t.enspell.right == '8:42', 'Enspell III, by name, with its time');
check(t.gather.label == 'Light Lv 4', 'a level 4 Light reads as Light');
check(#draw.CHAIN == 16 and #draw.ELEMENT == 8 and #draw.ENSPELL == 6, 'sixteen skillchains, eight elements, six enspells');
for id, chain in ipairs(draw.CHAIN) do
    check(draw.ELEMENT[chain.a] ~= nil and draw.ELEMENT[chain.b] ~= nil, 'skillchain ' .. id .. ' has two colours');
end
-- The panel is as wide as its longest label and time, in the font in use:
-- a label never runs into its time (owner's screenshots, 2026-12-10).
local w, h = draw.size(1);
check(w == 232 and h == 106, 'the panel\'s size in the default 7 px font: ' .. w);
local w2, h2 = draw.size(1.5);
check(w2 == 258 and h2 == 159, 'at scale 1.5 only the icon column and the edge grow: ' .. w2);
local function wide(text) return #tostring(text) * 11, 18; end
local wWide = draw.size(1, wide);
check(wWide == 52 + 19 * 11 + 12 + 5 * 11, 'a wider font makes a wider panel: ' .. wWide);
for _, measure in ipairs({ function(text) return #tostring(text) * 7, 14; end, wide }) do
    local width = draw.width(1, measure);
    local layout = draw.layout(1, width);
    for _, label in ipairs(draw.longestLabels()) do
        for _, time in ipairs({ '59s', '9:59', '10:00' }) do
            local labelEnd = layout.rows.blade.text[1] + measure(label);
            local timeStart = layout.right - measure(time);
            check(labelEnd < timeStart, 'no overlap: "' .. label .. '" and "' .. time .. '"');
        end
    end
end
local longest = 0;
for _, label in ipairs(draw.longestLabels()) do longest = math.max(longest, #label); end
check(longest == 19, 'the longest label is 19 characters: ' .. longest);
local L = draw.layout(1, w);
check(L.main[4] < L.air[2] and L.air[4] == draw.H and L.main[3] == w and L.air[3] == w, 'two boxes, one above the other');
check(L.rows.blade.bar[3] == L.right and L.right == w - 10, 'bars and times end ten pixels inside the edge');
check(L.rows.blade.bar[2] < L.rows.enspell.text[2] and L.rows.enspell.bar[4] < L.main[4], 'both blade rows inside the first box');
check(L.rows.gather.text[2] > L.air[2] and L.rows.gather.bar[4] < L.air[4], 'the gather row inside the second');
check(#draw.swordPoints(0, 0, 10) == 5, 'a sword blade is one convex shape');
local tip = draw.swordPoints(0, 0, 10)[3];
check(tip[1] > 0 and tip[2] < 0, 'pointing up and to the right');
local tooltip = draw.tooltip({ blade = { element = ICE, level = 2, left = 30, spell = 'Blizzard II' } });
check(tooltip:find('Blizzard II', 1, true) and tooltip:find('Skyward Edge cannot be used', 1, true),
      'the hover text names the nuke and says when Skyward Edge cannot be used');

-- ---------------------------------------------------------------------------
-- the window
-- ---------------------------------------------------------------------------
push(st({ blade = 1, bladeChain = LIGHT, bladeLevel = 3, bladeSeconds = 60, gatherChain = DISTORTION, gatherLevel = 2,
          gatherSeconds = 30, rev = 17 }));
ui.begins, ui.draws, ui.texts = 0, 0, {};
hovered = true;
mod._render();
check(ui.begins == 1 and ui.name == '##dlac_rdmgauge', 'one window');
check(ui.dummy[1] == 232 and ui.dummy[2] == 106, 'reserving the panel');
check(ui.draws > 20, 'the art is painted');
local seen = table.concat(ui.texts, '|');
check(seen:find('Light Lv 3', 1, true) and seen:find('|Enspell III', 1, true)
      and not seen:find('No Enspell', 1, true) and seen:find('Distortion Lv 2', 1, true),
      'with the three rows\' text: ' .. seen);
check(type(ui.tooltip) == 'string' and ui.tooltip:find('Holding Light', 1, true), 'and the hover text');
hovered = false;
player.buffs = {};
ui.begins = 0;
mod._render();
check(ui.begins == 0, 'no stance: no window at all');
player.buffs = { [FOCUS] = true };

-- ---------------------------------------------------------------------------
-- zones, hiding, unloading
-- ---------------------------------------------------------------------------
zoneOut();
check(gauge.view() == nil, 'a zone-out forgets the last state');
zoneIn();
time = time + 2; mod.pump();
check(sent == 1, 'the new zone settles first');
time = time + 2; mod.pump();
check(sent == 2, 'then one subscribe for the new zone');
check(gauge.view() == nil, 'and nothing is drawn before it is answered');
reply(last[6], 0, st({ rev = 18 }));
check(gauge.view() ~= nil, 'the new zone\'s state is drawn');

shown = false;
check(gauge.view() == nil, 'hidden by the player: nothing drawn');
shown = true;

gauge.unload();
check(direct ~= nil and direct[5] == 0xD5 and direct[10] == 0, 'unloading tells the server to stop');

-- A server without the slot: no asking after BAD_OP.
gauge.reset();
zoneIn();
time = time + 4; mod.pump();
local asked = sent;
reply(last[6], wire.status.BAD_OP);
check(gauge.debugState().dormant == true, 'BAD_OP: the channel is dormant');
time = time + 600; for _ = 1, 20 do mod.pump(); end
check(sent == asked, 'and nothing more is asked this session');
check(gauge.view() == nil, 'a dormant channel draws nothing');

-- ---------------------------------------------------------------------------
-- the demo and the shared command
-- ---------------------------------------------------------------------------
check(mod.ownsCommand(5) and not mod.ownsCommand(7) and not mod.ownsCommand(3), '/dl gauge is this module\'s on a Red Mage only');
local st3 = demo.stateAt(4);
check(st3.gatherChain == DISTORTION and st3.blade == 0, 'demo: a chain in the air first');
check(demo.stateAt(8).blade == 1 and demo.stateAt(14).blade == 2, 'demo: held, then charged');
local late = demo.stateAt(20);
check(late.enspellElement == ICE and late.blade == 0 and late.enspellTotal == 540, 'demo: then Enspell III');
check(demo.stateAt(30).bladeChain == LIGHT and demo.stateAt(36).blade == 0, 'demo: a second chain, held and spent');

player = { job = 5, level = 75, buffs = {} };
mod._command(' demo');
check(gauge.demoOn(), '/dl gauge demo starts the demo');
time = time + 8;
v = gauge.view();
check(v ~= nil and v.blade ~= nil and v.blade.chain == DISTORTION, 'the demo draws with no stance and no server');
mod._command(' demo');
check(not gauge.demoOn() and gauge.view() == nil, 'and stops again');

-- ---------------------------------------------------------------------------
-- Stage 8 (AscensionXI pass of December 10, 2026, group d). Each check below
-- failed under a mutant of tests/rdmgauge_mutation_sweep.py.
-- ---------------------------------------------------------------------------
-- Silence: abandoned after REPLY_WAIT, asked again after 5, 15 and 60
-- seconds, then never again this session.
gauge._shown = function() return shown; end;
player = { job = 5, level = 75, buffs = { [FOCUS] = true } };
gauge.setDemo(nil);
gauge.reset();
abandoned = {};
zoneIn();
time = time + 3; mod.pump();
local asked0 = sent;
check(gauge.debugState().sub == 'pending', 'silence: a subscribe is out');
local function silence(wait, label)
    local before = #abandoned;
    time = time + 4.5; mod.pump();
    check(#abandoned == before, label .. ': still waiting at 4.5 s');
    time = time + 0.5; mod.pump();
    check(#abandoned == before + 1 and abandoned[#abandoned][1] == 0xD5, label .. ': abandoned at 5 s, freeing the gate');
    if wait == nil then return; end
    local s = sent;
    time = time + wait - 0.5; mod.pump();
    check(sent == s, label .. ': nothing asked before ' .. wait .. ' s');
    time = time + 0.5; mod.pump();
    check(sent == s + 1, label .. ': asked again after ' .. wait .. ' s');
end
silence(5, 'first silence');
silence(15, 'second silence');
silence(60, 'third silence');
silence(nil, 'fourth silence');
check(gauge.debugState().dormant == true, 'silence four times: dormant');
local asked4 = sent;
time = time + 600; for _ = 1, 20 do mod.pump(); end
zoneIn(); time = time + 10; mod.pump();
check(sent == asked4 and sent == asked0 + 3, 'and nothing more is asked, not even after a zone-in');

-- An answer clears the count: the next silence waits 5 seconds again.
gauge.reset();
zoneIn();
time = time + 3; mod.pump();
silence(5, 'before an answer');
reply(last[6], 0, st({ rev = 30 }));
check(gauge.debugState().sub == 'live', 'answered on the second try');
gauge.setDemo({ at = function() return nil; end });
gauge.setDemo(nil);
mod.pump();
silence(5, 'after an answer');

-- BUSY: ask again after BUSY_WAIT, not before, and never go dormant.
gauge.reset();
zoneIn();
time = time + 3; mod.pump();
local busyAsked = sent;
reply(last[6], wire.status.BUSY);
check(gauge.debugState().dormant == false and gauge.debugState().sub == nil, 'BUSY: not dormant, not pending');
time = time + 1.5; mod.pump();
check(sent == busyAsked, 'BUSY: nothing asked within two seconds');
time = time + 0.5; mod.pump();
check(sent == busyAsked + 1, 'BUSY: asked again after two seconds');
reply(last[6], 0, st({ rev = 31 }));
check(gauge.debugState().sub == 'live', 'and answered');

-- A send the shared gate refuses is not pending: the next frame tries again.
gauge.reset();
zoneIn();
time = time + 3;
local realSend = gauge._send;
gauge._send = function() return false; end;
mod.pump();
check(gauge.debugState().sub == nil, 'a refused send is not pending');
gauge._send = realSend;
local before = sent;
mod.pump();
check(sent == before + 1 and gauge.debugState().sub == 'pending', 'the next frame sends it');
reply(last[6], 0, st({ rev = 32 }));

-- Hidden asks nothing; neither does a demo; neither does a zone-out.
local s0 = sent;
shown = false;
gauge.reset(); zoneIn(); time = time + 10; mod.pump();
check(sent == s0, 'hidden: nothing asked');
shown = true;
gauge.reset(); zoneIn();
gauge.setDemo(demo.make(gauge._clock));
time = time + 10; mod.pump();
check(sent == s0, 'during the demo: nothing asked');
gauge.setDemo(nil);
mod.pump();
check(sent == s0 + 1, 'the demo ends: one subscribe at once');
reply(last[6], 0, st({ rev = 33 }));
zoneOut();
time = time + 30; for _ = 1, 5 do mod.pump(); end
check(sent == s0 + 1, 'between a zone-out and the zone-in: nothing asked');

-- A zone-in while a subscribe is out frees the gate for it.
abandoned = {};
zoneIn(); time = time + 3; mod.pump();
local pendingSeq = last[6];
zoneIn();
check(#abandoned == 1 and abandoned[1][2] == pendingSeq, 'a zone-in abandons the pending subscribe');

-- A dormant channel stays dormant through a zone-in and the demo.
gauge.reset(); zoneIn(); time = time + 3; mod.pump();
reply(last[6], wire.status.BAD_OP);
local d0 = sent;
zoneIn(); time = time + 10; mod.pump();
gauge.setDemo(demo.make(gauge._clock)); gauge.setDemo(nil); mod.pump();
check(sent == d0 and gauge.debugState().dormant == true, 'dormant through a zone-in and the demo');

-- Unloading a channel that never went live sends no stop.
direct = nil;
gauge.unload();
check(direct == nil, 'unloading a dormant channel sends nothing');

-- A state left from before a zone-in is not drawn once the channel is dormant.
gauge.reset(); zoneIn(); time = time + 3; mod.pump();
reply(last[6], 0, st({ blade = 1, bladeChain = LIGHT, bladeLevel = 3, bladeSeconds = 120, rev = 40 }));
check(gauge.view() ~= nil, 'precondition: drawn');
zoneIn(); time = time + 3; mod.pump();
reply(last[6], wire.status.BAD_OP);
check(gauge.view() == nil, 'dormant: nothing drawn, not even the old state');

-- Only a Red Mage is drawn.
gauge.reset(); zoneIn(); time = time + 3; mod.pump();
reply(last[6], 0, st({ blade = 1, bladeChain = LIGHT, bladeLevel = 3, bladeSeconds = 120, rev = 41 }));
player = { job = 1, level = 75, buffs = { [FOCUS] = true } };
check(gauge.view() == nil, 'a Warrior with the old state draws nothing');
player = { job = 5, level = 75, buffs = { [FOCUS] = true } };

-- A Warrior's job is read once a second, not every frame.
gauge.reset();
local reads = 0;
local realPlayer = gauge._player;
gauge._player = function() reads = reads + 1; return { job = 1, level = 75, buffs = {} }; end;
zoneIn(); time = time + 3;
for _ = 1, 30 do mod.pump(); end
check(reads == 1, 'one read of the job per second: ' .. reads);
time = time + 1; mod.pump();
check(reads == 2, 'and the next a second later');
gauge._player = realPlayer;

-- Every push is noted for the packet budget.
local noted = {};
local realNote = gauge._notePush;
gauge._notePush = function(op, why) noted[#noted + 1] = { op, why }; end;
gauge.reset(); zoneIn(); time = time + 3; mod.pump();
reply(last[6], 0, st({ rev = 50 }));
push(st({ gatherChain = DISTORTION, gatherLevel = 2, gatherSeconds = 30, rev = 51 }));
check(#noted == 1 and noted[1][1] == 0xDD and noted[1][2] == 'rdm gauge', 'a push is noted as the rdm gauge\'s');
gauge._notePush = realNote;

-- The bars: a part that first arrives already running, and a new part.
time = 5000;
push(st({ blade = 1, bladeChain = LIGHT, bladeLevel = 3, bladeSeconds = 90, rev = 52 }));
check(math.abs(gauge.view().blade.fraction - 0.5) < 1e-9, 'a held chain with 90 s left: half of the 3 minute bar');
push(st({ gatherChain = DISTORTION, gatherLevel = 2, gatherSeconds = 21, rev = 53 }));
check(math.abs(gauge.view().gather.fraction - 21 / 30) < 1e-9, 'a chain in the air with 21 s left: of 30');
push(st({ enspellElement = ICE, enspellLevel = 2, enspellSeconds = 300, enspellTotal = 540, rev = 54 }));
check(math.abs(gauge.view().enspell.fraction - 300 / 540) < 1e-9, 'an Enspell III with 300 of 540 s: the server\'s total');
push(st({ enspellElement = THUNDER, enspellLevel = 2, enspellSeconds = 120, enspellTotal = 120, rev = 55 }));
check(gauge.view().enspell.fraction == 1, 'a new, shorter Enspell III starts a full bar');
push(st({ blade = 1, bladeChain = LIGHT, bladeLevel = 3, bladeSeconds = 200, rev = 56 }));
time = time + 100;
check(math.abs(gauge.view().blade.fraction - 0.5) < 1e-9, 'a frame longer than 3 minutes makes the bar that long');
push(st({ blade = 1, bladeChain = LIGHT, bladeLevel = 3, bladeSeconds = 90, rev = 57 }));
check(math.abs(gauge.view().blade.fraction - 90 / 200) < 1e-9, 'and keeps that length when the same chain is sent again');

-- What makes a part new (its flash): the level, the element, the chain.
time = 6000;
push(st({ blade = 1, bladeChain = LIGHT, bladeLevel = 3, bladeSeconds = 120,
          enspellElement = ICE, enspellLevel = 2, enspellSeconds = 300, enspellTotal = 540,
          gatherChain = DISTORTION, gatherLevel = 2, gatherSeconds = 20, rev = 60 }));
time = 6010;
push(st({ blade = 1, bladeChain = LIGHT, bladeLevel = 4, bladeSeconds = 110,
          enspellElement = THUNDER, enspellLevel = 2, enspellSeconds = 290, enspellTotal = 540,
          gatherChain = 12, gatherLevel = 2, gatherSeconds = 10, rev = 61 }));
v = gauge.view();
check(v.blade.flash == 0, 'a held chain of another level is new');
check(v.enspell.flash == 0, 'an Enspell III of another element is new');
check(v.gather.flash == 0, 'another chain in the air is new');

-- The end: a part is gone the moment its time is up.
time = 7000;
push(st({ gatherChain = DISTORTION, gatherLevel = 2, gatherSeconds = 30, rev = 62 }));
time = 7030;
check(gauge.view().gather == nil, 'thirty seconds later the chain in the air is gone');

-- A part with nothing in it draws nothing, whatever its seconds say.
push(st({ enspellElement = 0, enspellSeconds = 30, gatherChain = 0, gatherSeconds = 30, rev = 63 }));
v = gauge.view();
check(v.enspell == nil and v.gather == nil, 'no element or chain: nothing drawn');

-- Chain Blade on the held chain reaches the view, and an empty spell name is none.
push(st({ blade = 1, bladeChain = LIGHT, bladeLevel = 3, bladeSeconds = 60, flags = 3, rev = 64 }));
check(gauge.view().blade.armed == true, 'flag 0x02: Chain Blade on it');
push(st({ blade = 1, bladeChain = LIGHT, bladeLevel = 3, bladeSeconds = 60, flags = 1, rev = 65 }));
check(gauge.view().blade.armed == false, 'without it: not');
local realName = gauge._spellName;
gauge._spellName = function() return ''; end;
push(st({ blade = 2, bladeElement = ICE, bladeSpell = 999, bladeLevel = 2, bladeSeconds = 60, rev = 66 }));
check(gauge.view().blade.spell == nil, 'an empty spell name is no name');
gauge._spellName = realName;

-- The codec keeps the last chain (Darkness at level 4) and the last element (Water).
local edges = wire.state(wire.encodeState({ blade = 2, bladeElement = 6, gatherChain = 16, gatherLevel = 4 }));
check(edges.gatherChain == 16 and edges.bladeElement == 6 and edges.blade == 2, 'chain 16 and element 6 are read');

-- The names the server's ids stand for (ascensionxi xi.skillchainType, xi.element).
local chainNames = { 'Transfixion', 'Compression', 'Liquefaction', 'Scission', 'Reverberation', 'Detonation',
    'Induration', 'Impaction', 'Gravitation', 'Distortion', 'Fusion', 'Fragmentation', 'Light', 'Darkness', 'Light', 'Darkness' };
for id, name in ipairs(chainNames) do
    check(draw.text({ gather = { chain = id, level = 2, left = 5 } }).gather.label == name .. ' Lv 2', 'skillchain ' .. id .. ' is ' .. name);
end
local elementNames = { 'Fire', 'Ice', 'Wind', 'Earth', 'Thunder', 'Water' };
local enspellNames = { 'Enfire', 'Enblizzard', 'Enaero', 'Enstone', 'Enthunder', 'Enwater' };
for id = 1, 6 do
    check(draw.text({ blade = { element = id, level = 1, left = 5 } }).blade.label == elementNames[id] .. ' charge Lv 1', 'element ' .. id);
    check(draw.text({ enspell = { element = id, level = 1, left = 5 } }).enspell.label == enspellNames[id] .. ' III Lv 1', 'enspell ' .. id);
end

-- The hover text names Enspell III and the chain in the air with their times.
tooltip = draw.tooltip({ enspell = { element = THUNDER, level = 4, left = 522 }, gather = { chain = 15, level = 4, left = 12 } });
check(tooltip:find('Enthunder III (level 4): 8:42 left.', 1, true) ~= nil, 'the tooltip\'s Enspell III line: ' .. tooltip);
check(tooltip:find('Skyward Edge would gather Light (level 4). 12s left.', 1, true) ~= nil, 'the tooltip\'s gather line: ' .. tooltip);

-- No label can run into its time, in a font whose letters differ in width:
-- every label the gauge can show, not only the list the width is taken from.
local function uneven(text)
    local w = 0;
    for c in tostring(text):gmatch('.') do w = w + ((c == 'z' or c == 'E' or c == 'I' or c == 'F') and 14 or 7); end
    return w, 14;
end
local unevenWidth = draw.width(1, uneven);
local unevenLayout = draw.layout(1, unevenWidth);
local labels = {};
for id = 1, 16 do labels[#labels + 1] = draw.text({ blade = { chain = id, level = 4, left = 600 } }).blade.label; end
for id = 1, 6 do
    labels[#labels + 1] = draw.text({ blade = { element = id, level = 4, left = 600 } }).blade.label;
    labels[#labels + 1] = draw.text({ enspell = { element = id, level = 4, left = 600 } }).enspell.label;
end
for _, label in ipairs(labels) do
    check(unevenLayout.rows.blade.text[1] + uneven(label) < unevenLayout.right - uneven('10:00'), 'room for "' .. label .. '" and its time');
end

-- Chain Blade paints gold: the label, a gold ring, and a gold-tinted sword.
local function paint(view)
    local calls = {};
    local dl = setmetatable({}, { __index = function(_, method)
        return function(_, ...) calls[#calls + 1] = { method = method, args = { ... } }; end;
    end });
    draw.panel(dl, function(c) return c; end, 0, 0, 1, view);
    return calls;
end
local function isGold(c, a) return type(c) == 'table' and c[1] == 1.00 and c[2] == 0.82 and c[3] == 0.30 and (a == nil or c[4] == a); end
local function goldCalls(calls, method)
    local n = 0;
    for _, call in ipairs(calls) do
        if call.method == method then
            for _, arg in ipairs(call.args) do if isGold(arg) then n = n + 1; break; end end
        end
    end
    return n;
end
local armedCalls = paint({ now = 0, blade = { chain = LIGHT, level = 3, left = 60, fraction = 1, armed = true } });
local plainCalls = paint({ now = 0, blade = { chain = LIGHT, level = 3, left = 60, fraction = 1 } });
check(goldCalls(armedCalls, 'AddText') == 1 and goldCalls(plainCalls, 'AddText') == 0, 'Chain Blade: the label in gold');
check(goldCalls(armedCalls, 'AddCircle') == 1 and goldCalls(plainCalls, 'AddCircle') == 0, 'Chain Blade: a gold ring');
local function bladeColour(calls)
    for _, call in ipairs(calls) do
        if call.method == 'PathFillConvex' then return call.args[1]; end
    end
end
local tinted, steel = bladeColour(armedCalls), bladeColour(plainCalls);
check(tinted ~= nil and steel ~= nil and tinted[1] > steel[1] and tinted[3] < steel[3], 'Chain Blade: the sword is tinted gold');

-- The demo: a 40 second loop that starts over empty; Distortion and Light at their levels.
check(demo.stateAt(4).gatherLevel == 2 and demo.stateAt(26).gatherChain == LIGHT and demo.stateAt(26).gatherLevel == 3, 'demo levels');
local src = demo.make(function() return 0; end);
check(src.at(41).state.gatherChain == 0 and src.at(41).state.blade == 0, 'demo: at 41 s the loop has started over');

-- ---------------------------------------------------------------------------
-- The Ashita glue (init.lua), with a stub AshitaCore
-- ---------------------------------------------------------------------------
local ashitaJob, ashitaBuffs = 5, { FOCUS, 0, 2000, -1, 255 };
AshitaCore = {
    GetMemoryManager = function() return { GetPlayer = function() return {
        GetMainJob = function() return ashitaJob; end,
        GetMainJobLevel = function() return 75; end,
        GetBuffs = function() return ashitaBuffs; end,
    }; end }; end,
    GetResourceManager = function() return { GetSpellById = function(_, id)
        return id == BLIZZARD_II and { Name = { 'Blizzard II', 'ja' } } or nil;
    end }; end,
};
local rdmSeen = initPlayer();
check(rdmSeen.job == 5 and rdmSeen.buffs[FOCUS] == true and rdmSeen.buffs[255] == true, 'a Red Mage\'s buffs are read');
check(rdmSeen.buffs[2000] == nil and rdmSeen.buffs[0] == nil and rdmSeen.buffs[-1] == nil, 'only buff ids 1 to 1023');
ashitaJob = 1;
check(next(initPlayer().buffs) == nil, 'another job\'s buffs are not read');
ashitaJob = 5;
check(initSpellName(BLIZZARD_II) == 'Blizzard II', 'the spell\'s English name');

local producer = nil;
local realTransportSend = transport.send;
transport.send = function(_, who) producer = who; return true; end;
initSend(wire.subscribe(1, true));
transport.send = realTransportSend;
check(producer == 'rdm gauge', 'sent through the shared gate as the rdm gauge');

local cmd = assert(handlers.dlac_axi_rdmgauge_cmd).fn;
local e = { command = '/dl gauges' }; cmd(e);
check(not e.blocked, '/dl gauges is not this command');
e = { command = '/dl gauge status' }; cmd(e);
check(e.blocked == true, '/dl gauge status is, on a Red Mage');

-- /dl gauge hide and show, lock and scale, through the real settings.
gauge._shown = initShown;
gauge.reset(); zoneIn(); time = time + 3;
mod._command('hide');
local h0 = sent;
mod.pump();
check(sent == h0, '/dl gauge hide: nothing asked');
mod._command('show');
mod.pump();
check(sent == h0 + 1, '/dl gauge show: asked');
reply(last[6], 0, st({ blade = 1, bladeChain = LIGHT, bladeLevel = 3, bladeSeconds = 60, rev = 70 }));
check(gauge.view() ~= nil, 'and drawn');
mod._command('hide');
check(gauge.view() == nil, '/dl gauge hide: nothing drawn');
mod._command('show');

local imguiStub = package.loaded['imgui'];
local realBegin, beginFlags = imguiStub.Begin, nil;
imguiStub.Begin = function(name, _, flags) ui.begins = ui.begins + 1; ui.name = name; beginFlags = flags; return true; end;
ImGuiWindowFlags_NoMove = 4096;
mod._command('lock'); mod._render();
check(beginFlags ~= nil and beginFlags % 8192 >= 4096, '/dl gauge lock: the window does not move');
mod._command('unlock'); mod._render();
check(beginFlags % 8192 < 4096, '/dl gauge unlock: it moves again');
ImGuiWindowFlags_NoMove = nil;
mod._command('scale 9'); mod._render();
check(ui.dummy[2] == 318, '/dl gauge scale 9 is 3: ' .. tostring(ui.dummy[2]));
mod._command('scale 0.1'); mod._render();
check(ui.dummy[2] == math.floor(106 * 0.6 + 0.5), '/dl gauge scale 0.1 is 0.6');
mod._command('scale 1');

ui.tooltip = nil; hovered = false;
mod._render();
check(ui.tooltip == nil, 'no hover, no tooltip');
package.loaded['dlac\\feature\\gamehud'] = { hidden = function() return true; end };
ui.begins = 0;
mod._render();
check(ui.begins == 0, 'the game HUD hidden: no window');
package.loaded['dlac\\feature\\gamehud'] = nil;
imguiStub.Begin = realBegin;
gauge._shown = function() return shown; end;

print(string.format('ascensionxi_rdmgauge: %d checks passed', checks));
