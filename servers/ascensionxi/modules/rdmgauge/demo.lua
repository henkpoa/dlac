--[[
    ascensionxi/rdmgauge/demo -- /dl gauge demo on a Red Mage: a scripted
    40-second loop that plays the gauge through every state with no server
    behind it, so the art can be judged anywhere. Pure: at(now) answers what
    the gauge would show at that moment.

       0-3 s   nothing held, nothing in the air
       3-7 s   Distortion (level 2) lands and can be gathered
       7-13 s  Skyward Edge: the blade holds Distortion
      13-18 s  Blizzard II cast on yourself: the blade is charged with Ice
      18-25 s  Spellblade: Enblizzard III, nine minutes
      25-29 s  Light (level 3) lands and can be gathered
      29-35 s  the blade holds Light
      35-40 s  a weapon skill carried it: the blade is empty again
]]--

local M = { LOOP = 40 };

local DISTORTION, LIGHT, ICE, BLIZZARD_II = 10, 13, 2, 150;

-- What the server would send at `e` seconds into the loop, and the second
-- each running timer started at.
local function stateAt(e)
    local st = { job = 5, blade = 0, bladeChain = 0, bladeLevel = 0, bladeElement = 0, bladeSpell = 0, bladeSeconds = 0,
                 enspellElement = 0, enspellLevel = 0, enspellSeconds = 0, enspellTotal = 0,
                 gatherChain = 0, gatherLevel = 0, gatherSeconds = 0, flags = 0x01 };
    local step = 0;
    if e >= 3 and e < 7 then
        st.gatherChain, st.gatherLevel, st.gatherSeconds = DISTORTION, 2, math.ceil(30 - (e - 3));
        step = 1;
    end
    if e >= 7 and e < 13 then
        st.blade, st.bladeChain, st.bladeLevel, st.bladeSeconds = 1, DISTORTION, 2, math.ceil(180 - (e - 7));
        step = 2;
    end
    if e >= 13 and e < 18 then
        st.blade, st.bladeElement, st.bladeSpell, st.bladeLevel = 2, ICE, BLIZZARD_II, 2;
        st.bladeSeconds = math.ceil(180 - (e - 13));
        step = 3;
    end
    if e >= 18 then
        st.enspellElement, st.enspellLevel, st.enspellTotal = ICE, 2, 540;
        st.enspellSeconds = math.ceil(540 - (e - 18));
        step = 4;
    end
    if e >= 25 and e < 29 then
        st.gatherChain, st.gatherLevel, st.gatherSeconds = LIGHT, 3, math.ceil(30 - (e - 25));
        step = 5;
    end
    if e >= 29 and e < 35 then
        st.blade, st.bladeChain, st.bladeLevel, st.bladeSeconds = 1, LIGHT, 3, math.ceil(180 - (e - 29));
        step = 6;
    end
    if e >= 35 then step = 7; end
    return st, step;
end
M.stateAt = stateAt;

-- now -> { state, stance }
function M.make(clock)
    local start = clock();
    local src = {};
    function src.at(now)
        local elapsed = now - start;
        local st, step = stateAt(elapsed % M.LOOP);
        -- A new rev only when a step begins: the gauge counts the seconds
        -- down itself, as it does behind a real server.
        st.rev = (math.floor(elapsed / M.LOOP) * 8 + step) % 65536;
        return { state = st, stance = true };
    end
    return src;
end

return M;
