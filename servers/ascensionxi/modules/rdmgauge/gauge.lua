--[[
    ascensionxi/rdmgauge/gauge -- the Red Mage blade gauge's client state,
    pure: every Ashita touch is an injected seam, so the suite drives it with
    a fake clock and fake frames (tests/ascensionxi_rdmgauge.lua).

        gauge.pump()        once a frame: subscribes when it should
        gauge.onFrame(f)    a decoded frame of slot 5 (wire.incoming)
        gauge.view()        what the renderer draws, or nil (draw nothing)

    The server owns the blade: which skillchain Skyward Edge gathered, which
    element the blade is charged with, the Enspell III on it and the
    skillchain in the air (server documentation/custom/rdm-blade-gauge.md).
    The client owns what it can see for itself: its job and the two Duelist
    stance buffs. The gauge shows only while the main job is RDM and Duelist's
    Focus or Duelist's Trance is up, because the whole loop needs a stance.

    Every timer is counted down here from the seconds the last STATE
    carried: the server pushes only when something changes. A timer that
    reaches zero empties its part of the gauge at once, without waiting for
    the server's push.

    It shows only once the server has sent a STATE, and never on a dormant
    channel: a server without the slot would otherwise draw an empty gauge
    for every Red Mage.

    Requests: ONE subscribe per zone while the main job is RDM (the server
    forgets subscriptions at every zone-out, so nothing has to stop them),
    sent SETTLE seconds after the zone-in. A server without the slot answers
    BAD_OP or nothing; after BAD_OP the gauge asks no more this session, and
    silence backs off 5, 15, then 60 seconds before it stops asking for the
    session too.
]]--

local wire = require('dlac\\servers\\ascensionxi\\modules\\rdmgauge\\wire');

local M = { SETTLE = 3, REPLY_WAIT = 5, BUSY_WAIT = 2, BACKOFF = { 5, 15, 60 }, JOB_RECHECK = 1, FLASH = 0.8 };

-- Client buff (icon) ids of the two Duelist stances (ascensionxi
-- rdm_abilities.lua tuning.stanceIcon).
M.BUFF = { FOCUS = 520, TRANCE = 521 };

-- What a timer starts from when the server's first frame for it is already
-- running (ascensionxi xi.rdm.tuning: heldChainSeconds, chargedBladeSeconds,
-- chainMemorySeconds). Only the bars' full width reads them.
M.FULL = { blade = 180, gather = 30 };   -- the blade's states last 3 minutes since 2026-12-10

-- Seams (init.lua wires them; the suite replaces them).
M._clock     = os.clock;
M._send      = function() return false; end   -- (packet) -> true when it went out
M._received  = function() return true; end    -- transport.received(op, seq)
M._abandon   = function() end                 -- transport.abandon(op, seq)
M._notePush  = function() end                 -- transport.notePush(op, why)
M._direct    = function() end                 -- straight to the packet manager (unload)
M._player    = function() return nil; end     -- { job, level, buffs = { [id] = true } } or nil
M._shown     = function() return true; end    -- the player's show/hide choice
M._spellName = function() return nil; end     -- (spell id) -> its name, or nil

local sub, due, pendingSeq, pendingAt, misses, dormant;
local seq = 0;
local state, stateAt;      -- the last server STATE and when it landed
local full = {};           -- part -> the seconds its bar counts as full
local changedAt = {};      -- part -> when it last changed (the flash)
local demo = nil;          -- a demo source replaces the server while set

function M.reset()
    sub, due, pendingSeq, pendingAt, misses, dormant = nil, M._clock(), nil, nil, 0, false;
    state, stateAt, full, changedAt = nil, nil, {}, {};
end
M.reset();

local function isRdm(p) return type(p) == 'table' and p.job == wire.JOB_RDM; end
M.isRdm = isRdm;

local function inStance(p)
    return type(p) == 'table' and type(p.buffs) == 'table'
        and (p.buffs[M.BUFF.FOCUS] == true or p.buffs[M.BUFF.TRANCE] == true);
end

-- A zone-in (0x00A): subscribe again once the zone settles.
function M.zoneIn()
    if sub == 'pending' and pendingSeq ~= nil then pcall(M._abandon, wire.op.SUBSCRIBE, pendingSeq); end
    if not dormant then sub = nil; end
    pendingSeq, pendingAt, misses = nil, nil, 0;
    due = M._clock() + M.SETTLE;
end

-- A zone-out (0x00B): the blade's state and every enspell end at a zone
-- line, and the server drops the subscription. Forget the last state and ask
-- nothing until the next zone-in.
function M.zoneOut()
    if sub == 'pending' and pendingSeq ~= nil then pcall(M._abandon, wire.op.SUBSCRIBE, pendingSeq); end
    if not dormant then sub = nil; end
    pendingSeq, pendingAt, due = nil, nil, nil;
    state, stateAt, full, changedAt = nil, nil, {}, {};
end

-- What identifies each part: when it differs from the last state's, the
-- part is new (its bar starts over and it flashes).
local function identity(s)
    return {
        blade   = s.blade * 100000 + s.bladeChain * 1000 + s.bladeElement * 10 + s.bladeLevel,
        enspell = s.enspellElement * 10 + s.enspellLevel,
        gather  = s.gatherChain * 10 + s.gatherLevel,
    };
end

local function apply(s)
    local now = M._clock();
    local was = state and identity(state) or { blade = 0, enspell = 0, gather = 0 };
    local is  = identity(s);
    local seconds = { blade = s.bladeSeconds, enspell = s.enspellSeconds, gather = s.gatherSeconds };
    for part, id in pairs(is) do
        if id ~= was[part] then
            changedAt[part] = (id ~= 0) and now or nil;
            full[part] = nil;
        end
        -- The bar's full width: the server's total for the enspell, else the
        -- tuned length, or more if a frame ever carries more.
        local known = (part == 'enspell') and s.enspellTotal or M.FULL[part] or 0;
        full[part] = math.max(full[part] or 0, known, seconds[part]);
    end
    state, stateAt = s, now;
end

-- Once a frame.
function M.pump()
    if demo ~= nil then return; end
    local now = M._clock();
    if sub == 'pending' then
        if now - (pendingAt or now) < M.REPLY_WAIT then return; end
        pcall(M._abandon, wire.op.SUBSCRIBE, pendingSeq);
        misses = misses + 1;
        sub, pendingSeq = nil, nil;
        local wait = M.BACKOFF[misses];
        if wait == nil then dormant, sub, due = true, 'dormant', nil; return; end   -- a silent server: stop asking
        due = now + wait;
        return;
    end
    if sub ~= nil or dormant or due == nil or now < due then return; end
    if not M._shown() then return; end
    local p = M._player();
    -- Not a RDM: look again in a second, not next frame.
    if not isRdm(p) then due = now + M.JOB_RECHECK; return; end
    seq = (seq % 255) + 1;
    local ok, went = pcall(M._send, wire.subscribe(seq, true));
    if ok and went == true then
        sub, pendingSeq, pendingAt = 'pending', seq, now;
    end
end

-- A decoded frame of slot 5 (the init's tap passes nothing else, but other
-- ops are ignored here too).
function M.onFrame(f)
    if type(f) ~= 'table' then return; end
    if f.op == wire.op.SUBSCRIBE then
        if f.seq ~= pendingSeq then return; end
        pcall(M._received, f.op, f.seq);
        pendingSeq, pendingAt = nil, nil;
        if f.status == wire.status.BUSY then   -- throttled: ask again shortly
            sub, due = nil, M._clock() + M.BUSY_WAIT;
            return;
        end
        if f.status ~= wire.status.OK then
            dormant, sub = true, 'dormant';   -- a server without the slot: no more asking
            return;
        end
        sub, misses = 'live', 0;
        local s = wire.state(f.payload);
        if s ~= nil then apply(s); end
        return;
    end
    if f.op == wire.op.STATE then
        pcall(M._notePush, f.op, 'rdm gauge');
        local s = wire.state(f.payload);
        if s == nil then return; end
        if state ~= nil and not wire.newer(s.rev, state.rev) then return; end
        apply(s);
    end
end

-- Unloading: tell the server to stop pushing frames nothing would block.
function M.unload()
    if sub == 'live' then
        seq = (seq % 255) + 1;
        pcall(M._direct, wire.subscribe(seq, false));
    end
    sub = nil;
end

-- The demo: a source table with :at(now) -> { state, stance }. Ending it
-- drops the demo's state, so ask the server for its own again (one
-- subscribe; pushes come only on a change).
function M.setDemo(src)
    demo = src;
    full, changedAt = {}, {};
    if src == nil then
        state, stateAt = nil, nil;
        if not dormant and sub ~= 'pending' then sub, due = nil, M._clock(); end
    end
end
function M.demoOn() return demo ~= nil; end

-- One timed part of the view: seconds left now, its bar's fraction and its
-- flash (0-1 while it is new), or nil once it has run out.
local function part(name, seconds, now)
    local left = seconds - (now - stateAt);
    if left <= 0 then return nil; end
    local whole = math.max(full[name] or 0, seconds, 1);
    local t = { left = left, fraction = math.max(0, math.min(1, left / whole)) };
    local at = changedAt[name];
    if at ~= nil and now - at < M.FLASH then t.flash = (now - at) / M.FLASH; end
    return t;
end

-- What the renderer draws, or nil. Plain data: the renderer decides nothing.
function M.view()
    local now = M._clock();
    local stanceUp;
    if demo ~= nil then
        local d = demo.at(now);
        if d == nil then return nil; end
        if d.state ~= nil and (state == nil or d.state.rev ~= state.rev) then apply(d.state); end
        stanceUp = d.stance ~= false;
    else
        if not M._shown() or dormant or state == nil then return nil; end
        local p = M._player();
        if not isRdm(p) then return nil; end
        stanceUp = inStance(p);
    end
    if not stanceUp or state == nil then return nil; end

    local s = state;
    local v = { now = now, live = sub == 'live' or demo ~= nil };

    local blade = (s.blade ~= wire.blade.NONE) and part('blade', s.bladeSeconds, now) or nil;
    if blade ~= nil then
        blade.state, blade.level = s.blade, s.bladeLevel;
        if s.blade == wire.blade.CHAIN_HELD then
            blade.chain = s.bladeChain;
            blade.armed = wire.hasFlag(s.flags, wire.flag.CHAIN_BLADE);
        else
            blade.element = s.bladeElement;
            local ok, name = pcall(M._spellName, s.bladeSpell);
            blade.spell = (ok and type(name) == 'string' and name ~= '') and name or nil;
        end
    end
    v.blade = blade;

    local enspell = (s.enspellElement ~= 0) and part('enspell', s.enspellSeconds, now) or nil;
    if enspell ~= nil then enspell.element, enspell.level = s.enspellElement, s.enspellLevel; end
    v.enspell = enspell;

    local gather = (s.gatherChain ~= 0) and part('gather', s.gatherSeconds, now) or nil;
    if gather ~= nil then gather.chain, gather.level = s.gatherChain, s.gatherLevel; end
    v.gather = gather;

    return v;
end

-- For /dl gauge status and the suite.
function M.debugState()
    return { sub = sub, dormant = dormant, misses = misses, pendingSeq = pendingSeq, state = state };
end

return M;
