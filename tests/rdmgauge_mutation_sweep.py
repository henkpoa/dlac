"""Mutation sweep for the AscensionXI Red Mage blade gauge (the rdmgauge
server-pack module, slot 5 of the job gauge channel; server contract in the
ascensionxi repo, documentation/custom/rdm-blade-gauge.md): the codec, the
client state and its request budget, the text and art, the demo and the
Ashita glue. Every rule is broken once, tests/ascensionxi_rdmgauge.lua,
tests/run_tests.lua and tests/smoke_ui.lua run, and at least one must go
red. The file is always restored from the bytes it read.

    python tests/rdmgauge_mutation_sweep.py            every mutant
    python tests/rdmgauge_mutation_sweep.py W05 G12    only these

Run from the repo root on a clean tree, with Lua 5.4 as `lua`. Exits 1 when
a mutant survives that is not in ACCEPTED (each with the reason it changes
nothing a test can see), or when its pattern no longer matches exactly once.
Written for the AscensionXI stage 8 pass of December 10, 2026 (group d).
"""
import subprocess, sys, pathlib

ROOT = pathlib.Path('.')
WI = 'servers/ascensionxi/modules/rdmgauge/wire.lua'
GA = 'servers/ascensionxi/modules/rdmgauge/gauge.lua'
DR = 'servers/ascensionxi/modules/rdmgauge/draw.lua'
DE = 'servers/ascensionxi/modules/rdmgauge/demo.lua'
IN = 'servers/ascensionxi/modules/rdmgauge/init.lua'
TR = 'servers/ascensionxi/transport.lua'
MO = 'servers/ascensionxi/modules.lua'

M = [
    # wire.lua: the codec
    ('W01 subscribe op', WI, "M.op = { SUBSCRIBE = 0xD5, STATE = 0xDD };", "M.op = { SUBSCRIBE = 0xD4, STATE = 0xDD };"),
    ('W02 state op', WI, "M.op = { SUBSCRIBE = 0xD5, STATE = 0xDD };", "M.op = { SUBSCRIBE = 0xD5, STATE = 0xDC };"),
    ('W03 proto', WI, "M.PROTO = 1;", "M.PROTO = 2;"),
    ('W04 size', WI, "M.STATE_SIZE = 22;", "M.STATE_SIZE = 23;"),
    ('W05 last chain', WI, "M.MAX_CHAIN = 16;", "M.MAX_CHAIN = 15;"),
    ('W06 last element', WI, "M.MAX_ELEMENT = 6;", "M.MAX_ELEMENT = 5;"),
    ('W07 last level', WI, "M.MAX_LEVEL = 4;", "M.MAX_LEVEL = 3;"),
    ('W08 flag test', WI, "return (flags or 0) % (bit * 2) >= bit;", "return (flags or 0) % (bit * 2) > bit;"),
    ('W09 flag CHAIN_BLADE', WI, "CHAIN_BLADE = 0x02,", "CHAIN_BLADE = 0x04,"),
    ('W10 flag IN_STANCE', WI, "IN_STANCE = 0x01,", "IN_STANCE = 0x04,"),
    ('W11 blade enum', WI, "M.blade = { NONE = 0, CHAIN_HELD = 1, CHARGED = 2 };", "M.blade = { NONE = 0, CHAIN_HELD = 2, CHARGED = 1 };"),
    ('W12 seq wraps', WI, "M.op.SUBSCRIBE, seq % 256,", "M.op.SUBSCRIBE, seq,"),
    ('W13 frame size', WI, "local size = math.floor(u16(data, 0) / 512) * 4;", "local size = math.floor(u16(data, 0) / 256) * 4;"),
    ('W14 any size refused', WI, "if type(p) ~= 'string' or #p < M.STATE_SIZE then return nil; end", "if type(p) ~= 'string' or #p ~= M.STATE_SIZE then return nil; end"),
    ('W15 any proto read', WI, "    if p:byte(1) ~= M.PROTO then return nil; end\n", ""),
    ('W16 unknown state kept', WI, "    if blade > 2 then blade = 0; end\n", ""),
    ('W17 cap clamps', WI, "local function capped(value, max) value = value or 0; return value > max and 0 or value; end",
     "local function capped(value, max) value = value or 0; return math.min(value, max); end"),
    ('W18 level unclamped', WI, "bladeLevel     = math.min(p:byte(5) or 0, M.MAX_LEVEL),", "bladeLevel     = p:byte(5) or 0,"),
    ('W19 spell offset', WI, "bladeSpell     = u16(p, 6),", "bladeSpell     = u16(p, 8),"),
    ('W20 gather seconds offset', WI, "gatherSeconds  = p:byte(19) or 0,", "gatherSeconds  = p:byte(20) or 0,"),
    ('W21 held with no chain', WI, "    if s.blade == M.blade.CHAIN_HELD and s.bladeChain == 0 then s.blade = M.blade.NONE; end\n", ""),
    ('W22 charge with no element', WI, "    if s.blade == M.blade.CHARGED and s.bladeElement == 0 then s.blade = M.blade.NONE; end\n", ""),
    ('W23 total below seconds', WI, "    if s.enspellTotal < s.enspellSeconds then s.enspellTotal = s.enspellSeconds; end\n", ""),
    ('W24 equal rev is newer', WI, "return d ~= 0 and d < 32768;", "return d < 32768;"),
    ('W25 newer ignores the wrap', WI, "local d = (a - b) % 65536;", "local d = a - b;"),
    ('W26 enspell level unclamped', WI, "enspellLevel   = math.min(p:byte(12) or 0, M.MAX_LEVEL),", "enspellLevel   = p:byte(12) or 0,"),
    ('W27 gather chain uncapped', WI, "gatherChain    = capped(p:byte(17), M.MAX_CHAIN),", "gatherChain    = p:byte(17) or 0,"),
    ('W28 element uncapped', WI, "bladeElement   = capped(p:byte(6), M.MAX_ELEMENT),", "bladeElement   = p:byte(6) or 0,"),
    # gauge.lua: the client state and its requests
    ('G01 no settle', GA, "SETTLE = 3,", "SETTLE = 0,"),
    ('G02 reply wait', GA, "REPLY_WAIT = 5,", "REPLY_WAIT = 30,"),
    ('G03 busy wait', GA, "BUSY_WAIT = 2,", "BUSY_WAIT = 0,"),
    ('G04 backoff short', GA, "BACKOFF = { 5, 15, 60 },", "BACKOFF = { 5, 15 },"),
    ('G05 backoff values', GA, "BACKOFF = { 5, 15, 60 },", "BACKOFF = { 1, 1, 1 },"),
    ('G06 job recheck every frame', GA, "JOB_RECHECK = 1,", "JOB_RECHECK = 0,"),
    ('G07 no flash', GA, "FLASH = 0.8 };", "FLASH = 0 };"),
    ('G08 focus icon', GA, "M.BUFF = { FOCUS = 520, TRANCE = 521 };", "M.BUFF = { FOCUS = 519, TRANCE = 521 };"),
    ('G09 blade full', GA, "M.FULL = { blade = 180, gather = 30 };", "M.FULL = { blade = 60, gather = 30 };"),
    ('G10 gather full', GA, "M.FULL = { blade = 180, gather = 30 };", "M.FULL = { blade = 180, gather = 20 };"),
    ('G11 zone-out keeps the state', GA, "    pendingSeq, pendingAt, due = nil, nil, nil;\n    state, stateAt, full, changedAt = nil, nil, {}, {};\n",
     "    pendingSeq, pendingAt, due = nil, nil, nil;\n"),
    ('G12 zone-out asks again', GA, "    pendingSeq, pendingAt, due = nil, nil, nil;", "    pendingSeq, pendingAt, due = nil, nil, M._clock();"),
    ('G13 zone-in keeps a pending request', GA, "function M.zoneIn()\n    if sub == 'pending' and pendingSeq ~= nil then pcall(M._abandon, wire.op.SUBSCRIBE, pendingSeq); end\n",
     "function M.zoneIn()\n"),
    ('G14 zone-in wakes a dormant channel', GA, "function M.zoneIn()\n    if sub == 'pending' and pendingSeq ~= nil then pcall(M._abandon, wire.op.SUBSCRIBE, pendingSeq); end\n    if not dormant then sub = nil; end",
     "function M.zoneIn()\n    if sub == 'pending' and pendingSeq ~= nil then pcall(M._abandon, wire.op.SUBSCRIBE, pendingSeq); end\n    sub, dormant = nil, false;"),
    ('G15 identity without level', GA, "blade   = s.blade * 100000 + s.bladeChain * 1000 + s.bladeElement * 10 + s.bladeLevel,",
     "blade   = s.blade * 100000 + s.bladeChain * 1000 + s.bladeElement * 10,"),
    ('G16 identity without element', GA, "enspell = s.enspellElement * 10 + s.enspellLevel,", "enspell = s.enspellLevel,"),
    ('G17 identity gather', GA, "gather  = s.gatherChain * 10 + s.gatherLevel,", "gather  = s.gatherLevel,"),
    ('G18 full kept across parts', GA, "            changedAt[part] = (id ~= 0) and now or nil;\n            full[part] = nil;\n",
     "            changedAt[part] = (id ~= 0) and now or nil;\n"),
    ('G19 enspell bar from the tuned length', GA, "local known = (part == 'enspell') and s.enspellTotal or M.FULL[part] or 0;",
     "local known = M.FULL[part] or 0;"),
    ('G20 full ignores longer frames', GA, "full[part] = math.max(full[part] or 0, known, seconds[part]);", "full[part] = math.max(full[part] or 0, known);"),
    ('G21 pump during the demo', GA, "function M.pump()\n    if demo ~= nil then return; end\n", "function M.pump()\n"),
    ('G22 no reply wait', GA, "        if now - (pendingAt or now) < M.REPLY_WAIT then return; end\n", ""),
    ('G23 silence not abandoned', GA, "        pcall(M._abandon, wire.op.SUBSCRIBE, pendingSeq);\n        misses = misses + 1;", "        misses = misses + 1;"),
    ('G24 misses not counted', GA, "        misses = misses + 1;\n", ""),
    ('G25 silence never dormant', GA, "if wait == nil then dormant, sub, due = true, 'dormant', nil; return; end", "if wait == nil then wait = 60; end"),
    ('G26 hidden still asks', GA, "    if not M._shown() then return; end\n    local p = M._player();", "    local p = M._player();"),
    ('G27 any job asks', GA, "    if not isRdm(p) then due = now + M.JOB_RECHECK; return; end\n", ""),
    ('G28 a refused send is pending', GA, "    if ok and went == true then", "    if ok then"),
    ('G29 any seq answers', GA, "        if f.seq ~= pendingSeq then return; end\n", ""),
    ('G30 gate not freed', GA, "        pcall(M._received, f.op, f.seq);\n", ""),
    ('G31 BUSY goes dormant', GA, "        if f.status == wire.status.BUSY then", "        if false then"),
    ('G32 BUSY retried at once', GA, "            sub, due = nil, M._clock() + M.BUSY_WAIT;", "            sub, due = nil, M._clock();"),
    ('G33 a refusal keeps asking', GA, "            dormant, sub = true, 'dormant';   -- a server", "            sub = nil;   -- a server"),
    ('G34 misses kept after an answer', GA, "        sub, misses = 'live', 0;", "        sub = 'live';"),
    ('G35 reply state ignored', GA, "        if s ~= nil then apply(s); end\n        return;\n    end\n    if f.op == wire.op.STATE then",
     "        return;\n    end\n    if f.op == wire.op.STATE then"),
    ('G36 push not noted', GA, "        pcall(M._notePush, f.op, 'rdm gauge');\n", ""),
    ('G37 older pushes applied', GA, "        if state ~= nil and not wire.newer(s.rev, state.rev) then return; end\n", ""),
    ('G38 unload always stops', GA, "    if sub == 'live' then\n        seq = (seq % 255) + 1;", "    if true then\n        seq = (seq % 255) + 1;"),
    ('G39 unload sends no stop', GA, "        pcall(M._direct, wire.subscribe(seq, false));\n", ""),
    ('G40 demo off asks nothing', GA, "        if not dormant and sub ~= 'pending' then sub, due = nil, M._clock(); end\n", ""),
    ('G41 demo off wakes a dormant channel', GA, "        if not dormant and sub ~= 'pending' then sub, due = nil, M._clock(); end",
     "        if sub ~= 'pending' then sub, due = nil, M._clock(); end"),
    ('G42 the end is drawn', GA, "    if left <= 0 then return nil; end", "    if left < 0 then return nil; end"),
    ('G43 bar of the seconds', GA, "    local whole = math.max(full[name] or 0, seconds, 1);", "    local whole = math.max(seconds, 1);"),
    ('G44 view while dormant', GA, "if not M._shown() or dormant or state == nil then return nil; end", "if not M._shown() or state == nil then return nil; end"),
    ('G45 view for any job', GA, "        if not isRdm(p) then return nil; end\n        stanceUp = inStance(p);", "        stanceUp = inStance(p);"),
    ('G46 view while hidden', GA, "if not M._shown() or dormant or state == nil then return nil; end", "if dormant or state == nil then return nil; end"),
    ('G47 no stance needed', GA, "        stanceUp = inStance(p);", "        stanceUp = true;"),
    ('G48 Trance not a stance', GA, "and (p.buffs[M.BUFF.FOCUS] == true or p.buffs[M.BUFF.TRANCE] == true);", "and p.buffs[M.BUFF.FOCUS] == true;"),
    ('G49 armed not read', GA, "blade.armed = wire.hasFlag(s.flags, wire.flag.CHAIN_BLADE);", "blade.armed = false;"),
    ('G50 held and charged swapped', GA, "        if s.blade == wire.blade.CHAIN_HELD then\n            blade.chain = s.bladeChain;",
     "        if s.blade ~= wire.blade.CHAIN_HELD then\n            blade.chain = s.bladeChain;"),
    ('G51 spell name kept when empty', GA, "blade.spell = (ok and type(name) == 'string' and name ~= '') and name or nil;", "blade.spell = ok and name or nil;"),
    ('G52 enspell level', GA, "enspell.element, enspell.level = s.enspellElement, s.enspellLevel;", "enspell.element, enspell.level = s.enspellElement, 0;"),
    ('G53 gather level', GA, "gather.chain, gather.level = s.gatherChain, s.gatherLevel;", "gather.chain, gather.level = s.gatherChain, 0;"),
    ('G54 no countdown', GA, "    local left = seconds - (now - stateAt);", "    local left = seconds;"),
    ('G55 reset keeps dormant', GA, "    sub, due, pendingSeq, pendingAt, misses, dormant = nil, M._clock(), nil, nil, 0, false;",
     "    sub, due, pendingSeq, pendingAt, misses = nil, M._clock(), nil, nil, 0;"),
    ('G56 empty enspell shown', GA, "local enspell = (s.enspellElement ~= 0) and part('enspell', s.enspellSeconds, now) or nil;",
     "local enspell = part('enspell', s.enspellSeconds, now);"),
    ('G57 empty gather shown', GA, "local gather = (s.gatherChain ~= 0) and part('gather', s.gatherSeconds, now) or nil;",
     "local gather = part('gather', s.gatherSeconds, now);"),
    # draw.lua: text and art
    ('D01 minutes from 60', DR, "if seconds < 60 then return string.format('%ds', seconds); end", "if seconds <= 60 then return string.format('%ds', seconds); end"),
    ('D02 seconds rounded down', DR, "seconds = math.max(0, math.ceil(seconds or 0));", "seconds = math.max(0, math.floor(seconds or 0));"),
    ('D03 gold ignored', DR, "right = M.clock(b.left), lit = true, gold = b.armed == true };", "right = M.clock(b.left), lit = true, gold = false };"),
    ('D04 gold sword tint', DR, "M.sword(P, ix, iy, r * 0.9, b.armed and GOLD or nil, 1, true);", "M.sword(P, ix, iy, r * 0.9, nil, 1, true);"),
    ('D05 gold ring', DR, "        if b.armed then\n            P.ring(ix, iy, r * 1.55, rgba(GOLD, 0.9), 1.6 * s, 32);\n        end\n", ""),
    ('D06 gold text colour', DR, "local colour = t.lit and (t.gold and GOLD or WHITE) or GREY;", "local colour = t.lit and WHITE or GREY;"),
    ('D07 charge label', DR, "string.format('%s charge Lv %d', elementName(b.element), b.level or 0)", "string.format('%s Lv %d', elementName(b.element), b.level or 0)"),
    ('D08 gather label', DR, "out.gather = { label = string.format('%s Lv %d', chainName(g.chain), g.level or 0),", "out.gather = { label = string.format('%s', chainName(g.chain)),"),
    ('D09 enspell time', DR, "right = M.clock(e.left), lit = true };\n    end\n    local g = v.gather;", "right = '', lit = true };\n    end\n    local g = v.gather;"),
    ('D10 text gap', DR, "local TEXT_GAP = 12;", "local TEXT_GAP = 0;"),
    ('D11 right pad', DR, "local RIGHT_PAD = 10;", "local RIGHT_PAD = 8;"),
    ('D12 longest labels without enspells', DR, "        out[#out + 1] = M.ENSPELL[i] .. ' III Lv 4';\n", ""),
    ('D13 width floor', DR, "w = math.max(w, math.floor(M.MIN_W * scale + 0.5));", "w = math.floor(M.MIN_W * scale + 0.5);"),
    ('D14 gravitation name', DR, "{ name = 'Gravitation',   a = 8, b = 4 },", "{ name = 'Gravity',   a = 8, b = 4 },"),
    ('D15 darkness ii name', DR, "    { name = 'Darkness',      a = 8, b = 6 },\n};", "    { name = 'Darkness II',      a = 8, b = 6 },\n};"),
    ('D16 enspell names', DR, "M.ENSPELL = { 'Enfire', 'Enblizzard', 'Enaero', 'Enstone', 'Enthunder', 'Enwater' };",
     "M.ENSPELL = { 'Enfire', 'Enblizzard', 'Enaero', 'Enstone', 'Enthunder', 'Enwater II' };"),
    ('D17 element names', DR, "    { name = 'Wind',    colour = { 0.46, 0.90, 0.52 } },", "    { name = 'Aero',    colour = { 0.46, 0.90, 0.52 } },"),
    ('D18 tooltip enspell line', DR, "lines[#lines + 1] = string.format('%s III (level %d): %s left.', M.ENSPELL[e.element] or 'Enspell', e.level or 0, M.clock(e.left));",
     "lines[#lines + 1] = 'Enspell III.';"),
    ('D19 tooltip gather line', DR, "lines[#lines + 1] = string.format('Skyward Edge would gather %s (level %d). %s left.', chainName(g.chain), g.level or 0, M.clock(g.left));",
     "lines[#lines + 1] = 'Skyward Edge would gather a skillchain.';"),
    ('D20 empty enspell row lit', DR, "out.enspell = { label = 'Enspell III', right = '', lit = false };", "out.enspell = { label = 'Enspell III', right = '', lit = true };"),
    ('D21 air box always faint', DR, "box(L.air, g ~= nil and 0.75 or 0.3);", "box(L.air, 0.3);"),
    # demo.lua
    ('M01 loop length', DE, "local M = { LOOP = 40 };", "local M = { LOOP = 30 };"),
    ('M02 demo gather level', DE, "st.gatherChain, st.gatherLevel, st.gatherSeconds = DISTORTION, 2, math.ceil(30 - (e - 3));",
     "st.gatherChain, st.gatherLevel, st.gatherSeconds = DISTORTION, 3, math.ceil(30 - (e - 3));"),
    ('M03 demo rev per loop', DE, "st.rev = (math.floor(elapsed / M.LOOP) * 8 + step) % 65536;", "st.rev = step;"),
    ('M04 demo enspell total', DE, "st.enspellElement, st.enspellLevel, st.enspellTotal = ICE, 2, 540;", "st.enspellElement, st.enspellLevel, st.enspellTotal = ICE, 2, 180;"),
    ('M05 demo stance', DE, "return { state = st, stance = true };", "return { state = st, stance = false };"),
    # init.lua: the Ashita glue
    ('I01 command on any job', IN, "local function ownsCommand(job) return job == wire.JOB_RDM; end", "local function ownsCommand(job) return true; end"),
    ('I02 every 0x1E0 tapped', IN, "            if not wire.ours(data:byte(5)) then return; end\n", ""),
    ('I03 zone edges swapped', IN, "if e.id == 0x00A then pcall(gauge.zoneIn); return; end", "if e.id == 0x00A then pcall(gauge.zoneOut); return; end"),
    ('I04 frames not blocked', IN, "            e.blocked = true;\n            pcall(function() gauge.onFrame(wire.incoming(data)); end);", "            pcall(function() gauge.onFrame(wire.incoming(data)); end);"),
    ('I05 hud ignored', IN, "    if hidden then return; end\n", ""),
    ('I06 lock ignored', IN, "    if cfg.locked then fl = fl + flag('ImGuiWindowFlags_NoMove'); end\n", ""),
    ('I07 scale unclamped', IN, "        cfg.scale = math.max(0.6, math.min(3, n));", "        cfg.scale = n;"),
    ('I08 hide ignored', IN, "if word == 'show' then cfg.shown = true; elseif word == 'hide' then cfg.shown = false;", "if word == 'show' then cfg.shown = true; elseif word == 'hide' then cfg.shown = true;"),
    ('I09 buffs for any job', IN, "        if job == wire.JOB_RDM then\n            buffs = {};", "        if true then\n            buffs = {};"),
    ('I10 buff ids unfiltered', IN, "if type(id) == 'number' and id > 0 and id < 1024 then buffs[id] = true; end", "if type(id) == 'number' then buffs[id] = true; end"),
    ('I11 spell name', IN, "if spell ~= nil then name = spell.Name[1]; end", "if spell ~= nil then name = spell.Name[2]; end"),
    ('I12 send producer', IN, "gauge._send     = function(packet) return transport.send(packet, 'rdm gauge'); end;", "gauge._send     = function(packet) return transport.send(packet, 'whm gauge'); end;"),
    ('I13 gauge command prefix', IN, "if args ~= '' and not args:match('^%s') then return; end   -- /dl gauges...: not ours", "-- /dl gauges...: not ours"),
    ('I14 tooltip only when hovered', IN, "        if hovered then pcall(imgui.SetTooltip, esc(draw.tooltip(v))); end", "        pcall(imgui.SetTooltip, esc(draw.tooltip(v)));"),
    ('I15 not provided', IN, "    require('dlac\\\\gear\\\\serverpack').provide('rdmGauge', gauge);", "    require('dlac\\\\gear\\\\serverpack').provide('rdmGaugeX', gauge);"),
    ('T01 slot 5 producer', TR, "        if slot == 5 then return 'rdm gauge'; end\n", ""),
    ('P01 module not mounted', MO, "'stable', 'rnggauge', 'rdmgauge' };", "'stable', 'rnggauge' };"),
]

# Survivors that change nothing a test (or a player) can see today, with why.
ACCEPTED = {
    'G41': 'pump() checks dormant itself, so a demo ending never asks a dormant server, whatever setDemo resets',
    'M03': 'every demo step differs from the one before it, so a rev of the step alone is applied the same way',
    'D21': 'open, presentation: the air box edge is brighter while a chain is in the air; no ruling names it',
}

SUITES = [['lua', 'tests/ascensionxi_rdmgauge.lua'], ['lua', 'tests/run_tests.lua'], ['lua', 'tests/smoke_ui.lua']]

def run():
    for cmd in SUITES:
        r = subprocess.run(cmd, capture_output=True, text=True, errors='replace')
        if r.returncode != 0 or 'FAIL' in r.stdout:
            return False, cmd[1]
    return True, None

only = sys.argv[1:]
caught = missed = accepted = 0
for mid, path, old, new in M:
    if only and mid.split()[0] not in only:
        continue
    p = ROOT / path
    raw = p.read_bytes()
    crlf = b'\r\n' in raw
    text = raw.decode('utf-8')
    o, n = old, new
    if crlf:
        o, n = old.replace('\n', '\r\n'), new.replace('\n', '\r\n')
    if text.count(o) != 1:
        print(f'{mid}: PATTERN NOT FOUND ONCE ({text.count(o)})')
        missed += 1
        continue
    p.write_bytes(text.replace(o, n).encode('utf-8'))
    try:
        ok, where = run()
    finally:
        p.write_bytes(raw)
    key = mid.split()[0]
    if ok and key in ACCEPTED:
        print(f'{mid}: survived, accepted: {ACCEPTED[key]}')
        accepted += 1
    elif ok:
        print(f'{mid}: SURVIVED')
        missed += 1
    else:
        print(f'{mid}: caught by {where}')
        caught += 1
print(f'{caught} caught, {accepted} accepted, {missed} survived or missing')
sys.exit(1 if missed else 0)
