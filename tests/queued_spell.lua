-- lua tests/queued_spell.lua
-- Drive the native engine with the same fields as AscensionXI's 0x01A and 0x028.
package.loaded['dlac\\profiles'] = { nativeMode = function() return true; end };
local pack = 'ascensionxi';
package.loaded['dlac\\gear\\serverpack'] = { active = function() return pack; end };
local eng = dofile('feature/equipengine.lua');
local now, events, sends = 0, {}, 0;
os.clock = function() return now; end;
AshitaCore = {
    GetMemoryManager = function() return {
        GetParty = function() return { GetMemberServerId = function() return 1001; end }; end,
    }; end,
    GetResourceManager = function() return {
        GetSpellById = function(_, id) return { Index = id, CastTime = id == 54 and 28 or 6 }; end,
    }; end,
    GetPacketManager = function() return {
        AddOutgoingPacket = function() sends = sends + 1; end,
    }; end,
};
eng.fireEvent = function(name, style, ctx)
    if name == 'Midcast' then
        assert(ctx == eng.state.action and ctx.Target == 42 and style == 'single');
    end
    events[#events + 1] = name;
end;

local function packet(fields)
    local bytes = {};
    for i = 1, 40 do bytes[i] = 0; end
    for _, f in ipairs(fields) do
        for bit = 0, f[2] - 1 do
            local index = math.floor((f[1] + bit) / 8) + 1;
            bytes[index] = bytes[index] + math.floor(f[3] / 2^bit) % 2 * 2^((f[1] + bit) % 8);
        end
    end
    return string.char((table.unpack or unpack)(bytes));
end
local function press(id, category)
    eng.handleAction(packet({ { 64, 16, 42 }, { 80, 16, category or 3 }, { 96, 16, id } }));
    return eng.state.action;
end
local function item()
    eng.handleItemUse(string.rep(string.char(0), 40));
end
local function receive(category, id, actor, interrupted)
    local arg = category == 8 and (interrupted and 0x68777073 or 0x68776163) or id;
    eng.handleIncoming({ id = 0x028, data = packet({
        { 40, 32, actor or 1001 }, { 72, 6, 1 }, { 82, 4, category }, { 86, 32, arg },
        { 213, 17, category == 8 and id or 0 },
    }) });
end
local function advance(dt)
    now = now + dt;
    eng.handleOutgoingChunk({ chunk_data = '' });
end

-- Two seconds in queue, then a seven-second Stoneskin. The old timeout was t=8.
local spell = press(54);
assert(events[1] == 'Precast' and events[2] == 'Midcast' and sends == 1);
advance(2);
receive(8, 54);
advance(6.5);
assert(eng.state.action == spell and #events == 2, 'Default interrupted the queued Stoneskin before landing');
receive(8, 54);
receive(4, 54, 9999);
receive(4, 1);
receive(6, 17);
receive(8, 1, nil, true);
advance(2);
assert(eng.state.action == spell and #events == 2 and sends == 1, 'only our spell can finish the hold');
receive(4, 54);
advance(0);
assert(eng.state.action == nil and events[3] == 'Default');

-- Late native start after fallback must recover Midcast without repeating the cast.
spell = press(1033);
advance(5);
assert(eng.state.action == nil, 'an unacknowledged short spell must time out');
local before, sent = #events, sends;
receive(8, 1033, 9999);
receive(8, 9);
assert(eng.state.action == nil);
receive(8, 1033);
assert(eng.state.action == spell and events[before+1] == 'Midcast');
receive(8, 1033);
assert(#events == before + 1 and sends == sent, 'duplicate start or repeated spell');
receive(8, 1033, nil, true);
assert(eng.state.action == nil);
receive(8, 1033);
assert(eng.state.action == nil, 'interrupted spell restored');

-- A job ability can finish ahead of a queued spell. The latest pending spell wins.
press(1);
spell = press(54);
receive(6, 77);
receive(8, 1);
receive(4, 1);
assert(eng.state.action == spell);
receive(8, 54);
before, sent = #events, sends;
press(1);
press(9, 9);
item();
assert(eng.state.action == spell and #events == before and sends == sent + 3,
    'an input refused during casting must pass through without changing gear');
receive(4, 54);
assert(eng.state.action == nil);

-- A short spell can wait for an earlier ability AND its own queue window.
press(9, 9);
spell = press(1);
advance(2.7);
receive(6, 9);
advance(2);
assert(eng.state.action == spell and events[#events] == 'Midcast', 'lost Midcast behind an ability');
receive(8, 1);
receive(4, 1);

-- An ability pressed second waits behind the spell. Keep Midcast ready even
-- for a Quick Magic proc that starts and finishes in the same server tick.
spell = press(1);
advance(2.7);
assert(eng.state.action == spell, 'short spell timed out before normal queue release');
press(9, 9);
assert(eng.state.action == spell and events[#events] == 'Midcast', 'ability displaced queued Midcast');
receive(8, 1);
advance(12);
assert(eng.state.action == spell, 'a confirmed slow cast must outlive the resource estimate');
advance(90);
assert(eng.state.action == nil, 'missing result must not lock equipment permanently');

-- These actions cancel a pending spell. A stale start cannot displace them.
for _, replace in ipairs({ item, function() press(1, 7); end, function() press(0, 16); end }) do
    press(1);
    replace();
    local replacement = eng.state.action;
    before = #events;
    receive(8, 1);
    assert(replacement.Type ~= 'Spell' and eng.state.action == replacement and #events == before);
end
for _, zonePacket in ipairs({ 0x00A, 0x00B }) do
    press(54);
    if zonePacket == 0x00B then receive(8, 54); end
    eng.handleIncoming({ id = zonePacket });
    receive(8, 54);
    assert(eng.state.action == nil, 'zoning must clear pending and active casts');
end
press(1);
advance(90);
receive(8, 1);
assert(eng.state.action == nil, 'stale start restored expired context');
press(1);
receive(4, 1);
assert(eng.state.action == nil, 'instant finish without start must release');
press(54);
receive(8, 54);
pack = 'cexi';
advance(0.1);
assert(eng.state.action == nil and eng.state.spellRequest == nil, 'pack switch retained an AXI hold');
for _, other in ipairs({ 'cexi', 'unknown', false }) do
    pack = other or nil;
    press(54);
    receive(8, 54);
    advance(8.5);
    assert(eng.state.action == nil, 'non-AXI spell timing changed');
end
print('Queued spell lifecycle: passed');
