-- The spell being started is the first target's action parameter in 0x028.
-- Keep casts separate so one caster finishing cannot clear another's cue.
local engine = require('dlac\\feature\\equipengine');
local casts = {};
local function active()
    local now = os.clock();
    for actor, deadline in pairs(casts) do
        if deadline > now then return true; end
        casts[actor] = nil;
    end
    return false;
end
local service = { active = active };
require('dlac\\gear\\serverpack').provide('incomingProtection', service);

local function affectsMe(actor, target, spell)
    local mm = AshitaCore:GetMemoryManager();
    local party = mm:GetParty();
    local me = party:GetMemberServerId(0);
    if not me or me == 0 then return false; end
    if spell >= 43 and spell <= 52 then return target == me; end
    if spell < 125 or spell > 134 or target ~= actor then return false; end
    if actor == me then return true; end
    for i = 1, 5 do
        if party:GetMemberIsActive(i) == 1 and party:GetMemberServerId(i) == actor then
            local index = party:GetMemberTargetIndex(i);
            local entity = mm:GetEntity();
            return index and index > 0 and entity:GetServerId(index) == actor and entity:GetDistance(index) <= 100;
        end
    end
    return false;
end

ashita.events.register('packet_in', 'dlac_axi_protection', function(e)
    if e.id == 0x00A or e.id == 0x00B then casts = {}; return; end
    if e.id ~= 0x028 or e.injected then return; end
    local data = e.data_modified or e.data;
    if type(data) ~= 'string' or #data < 19 then return; end
    local action = engine.parse0x28(data);
    local actor = action.userId;
    if action.actionType == 4 or action.interrupted then casts[actor] = nil; return; end
    if action.actionType ~= 8 or actor == 0 then return; end
    casts[actor] = nil;
    if #data < 30 or engine.bitsAt(data, 9, 0, 10) ~= 1 or engine.bitsAt(data, 22, 6, 4) == 0 then return; end
    local spell = engine.bitsAt(data, 26, 5, 17);
    if spell < 43 or (spell > 52 and spell < 125) or spell > 134 then return; end
    local ok, applies = pcall(affectsMe, actor, engine.bitsAt(data, 18, 6, 32), spell);
    -- A lost finish must never leave the swap latched.
    if ok and applies then casts[actor] = os.clock() + 5; end
end);

return service;
