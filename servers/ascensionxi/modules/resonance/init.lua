-- Slot 6 of AscensionXI's job gauge channel. The server decides who earned
-- a share and when to read max MP. No action, target or gear goes upstream.
local transport = require('dlac\\servers\\ascensionxi\\transport');
local dispatch = require('dlac\\dispatch');
local SUB, CUE = 0xD6, 0xDE;
local seq, pending, sentAt, misses = 0, nil, 0, 0;
local nextCheck, renewAt, untilAt = 0, 0, 0;
local subscribed, away, unsupported = false, false, false;

local function active()
    return untilAt > os.clock();
end
require('dlac\\gear\\serverpack').provide('arcaneResonance', { active = active });

local function request(on)
    return { 0, 0, 0, 0, SUB, seq % 255 + 1, 0, 0, 1, on and 1 or 0, 0, 0 };
end

local function reset(zoning)
    if pending ~= nil then transport.abandon(SUB, seq); end
    pending, subscribed, away, unsupported = nil, false, zoning, false;
    nextCheck, renewAt, untilAt, misses = os.clock() + 1, 0, 0, 0;
end

local function pump()
    local now = os.clock();
    if away or unsupported or now < nextCheck then return; end
    if pending ~= nil then
        if now - sentAt < 3 then return; end
        transport.abandon(SUB, seq);
        -- Either request may have landed. Retry a stop too, and back off
        -- on a silent server. The server expires abandoned subscriptions.
        subscribed, pending, renewAt = true, nil, 0;
        misses = math.min(misses + 1, 5);
        nextCheck = now + 2 ^ misses;
        return;
    end
    local want = dispatch.usesDefaultFlag('arcaneresonance');
    nextCheck = now + 0.5;
    if not want then untilAt = 0; end
    if want == subscribed and (not want or now < renewAt) then return; end
    local packet = request(want);
    if transport.send(packet, 'arcane resonance') then
        seq, pending, sentAt = packet[6], want, now;
    else
        nextCheck = now + 0.1;
    end
end

local function receive(e)
    if e.id == 0x00A then reset(false); return; end
    if e.id == 0x00B then reset(true); return; end
    if e.id ~= 0x1E0 then return; end
    local data = e.data_modified or e.data;
    if type(data) ~= 'string' then return; end
    local op, reply, status, flags = data:byte(5, 8);
    if op ~= SUB and op ~= CUE then return; end
    e.blocked = true;
    if away or flags ~= 0 then return; end
    local now = os.clock();
    if op == SUB then
        if pending == nil or reply ~= seq then return; end
        transport.received(SUB, seq);
        if status == 0 then
            subscribed, renewAt = pending, now + 30;
        elseif status == 3 then
            nextCheck = now + 1;
        else
            unsupported = true;
        end
        pending, misses = nil, 0;
        return;
    end

    -- A cue is a private push, never a reply to another module's request.
    if reply ~= 0 or status ~= 0 or #data ~= 12 or pending == false or (not subscribed and not pending) then return; end
    local proto, percent, lo, hi = data:byte(9, 12);
    local ms = lo + 256 * hi;
    if proto ~= 1 or percent < 1 or percent > 20 or ms < 1 or ms > 5000 then return; end
    transport.notePush(CUE, 'arcane resonance');
    -- Spellchain and Bladeburst can arrive together in either order. Allow
    -- one server tick for timer rounding. Default resumes on its normal beat
    -- so a cue never tears down a cast or a pet action's equipment.
    untilAt = math.max(untilAt, now + ms / 1000 + 0.4);
end

ashita.events.register('packet_in', 'dlac_axi_resonance', receive);
ashita.events.register('unload', 'dlac_axi_resonance_stop', function()
    if subscribed or pending then
        pcall(function() AshitaCore:GetPacketManager():AddOutgoingPacket(0x1E0, request(false)); end);
    end
    reset(true);
end);
return { pump = pump };
