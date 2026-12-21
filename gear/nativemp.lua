--[[
    dlac/data/nativemp.lua -- native (naked, meritless) max MP of a character.
    THE server formula, ported verbatim from the CatsEyeXI server repo
    (stable branch, fetched 2026-07-18): src/map/utils/charutils.cpp
    CalculateStats() MP section + src/map/grades.cpp tables. stable = the live
    branch; base is stale (memory: catseyexi-not-lsb).

        nativemp.get(race, mjob, mlvl, sjob, slvl [, meritMP])
            -> integer MP, or nil on unusable input (nil never means 0 MP --
               a WAR/NIN really is 0)
        nativemp.self([meritMP])
            -> MP for the local player from live reads, nil when unreadable

    Server shape (PLAYER_MP_MULTIPLIER=1.0 and SJ_MP_DIVISOR=2.0 on CatsEyeXI,
    settings/default/map.lua; final value truncates to int like the (int16)
    cast):
        upTo60 = min(mlvl,60)-1        over60 = max(mlvl-60,0)
        race : base + perLvl*upTo60 + over60rate*over60      (main job has MP)
               (base + perLvl*(slvl-1)) / 2                  (main 0 MP, sub has)
        main : base + perLvl*upTo60 + over60rate*over60      (0 when no grade)
        sub  : (base + perLvl*(slvl-1)) / 2                  (0 when no grade)
        MP   = floor(race + main + sub + meritMP)
    Merits are NOT native: pass merit MP in (10/level, 10 usable at Lv75 --
    merit.cpp cap[75]; the merits.sql upgrade=15 headroom needs Lv80+). And
    the on-screen naked max can still read HIGHER than get()+merits: Max MP
    Boost traits (Mod::BASE_MP) and weapon/food MP ride health.modmp -- the
    DISPLAYED max -- never health.maxmp, which this module reproduces. Field
    pin 2026-07-18, fully decomposed: Mindie Hume WHM75/SCH37 shows 724
    naked = 614 formula + 100 merits (10/10) + 10 SCH-sub Max MP Boost
    (traits.sql trait 8, SCH Lv30) -- and the LATENT denominator is 714.

    Race here is the LOOK race (GRAP_LIST id 1..8) -- exactly what the server
    switches on (PChar->look.race). Cosmetic client mods (sexchange,
    singlerace) repaint that id locally and would fool self(); dlac does not
    carry those, so the read is trusted.
]]--

local M = {};

-- MP growth per grade rank (grades.cpp MPScale): base, per level up to 60,
-- per level over 60. Rank 1..7 = A..G. Note D-G GAIN rate after 60 -- the
-- retail curve steepens for weak pools.
M.SCALE = {
    [1] = { 16, 6,   4 },   -- A
    [2] = { 14, 5,   4 },   -- B
    [3] = { 12, 4,   4 },   -- C
    [4] = { 10, 3,   4 },   -- D
    [5] = {  8, 2,   3 },   -- E
    [6] = {  6, 1,   2 },   -- F
    [7] = {  4, 0.5, 1 },   -- G
};

-- Race MP grade by CLIENT race id (look id; both sexes share a row --
-- charutils folds HumeMale/HumeFemale to one grade line).
M.RACE_GRADE = {
    [1] = 4, [2] = 4,   -- Hume    D
    [3] = 5, [4] = 5,   -- Elvaan  E
    [5] = 1, [6] = 1,   -- Tarutaru A
    [7] = 4,            -- Mithra  D
    [8] = 7,            -- Galka   G
};

-- Job MP grade by job id (grades.cpp JobGrades column 1); absent/0 = the job
-- carries no MP pool at all.
M.JOB_GRADE = {
    [3]  = 3,   -- WHM C
    [4]  = 2,   -- BLM B
    [5]  = 4,   -- RDM D
    [7]  = 6,   -- PLD F
    [8]  = 6,   -- DRK F
    [15] = 1,   -- SMN A
    [16] = 4,   -- BLU D
    [20] = 4,   -- SCH D
    [21] = 2,   -- GEO B
    [22] = 6,   -- RUN F
};

M.SJ_MP_DIVISOR       = 2;      -- settings map.SJ_MP_DIVISOR (retail half)
M.PLAYER_MP_MULT      = 1.0;    -- settings map.PLAYER_MP_MULTIPLIER
-- A pack tunes both off its own settings (ADR 0035; const mpSjDivisor /
-- mpPlayerMultiplier). The historical CEXI values above are the fallbacks.
local service;
pcall(function()
    local sp = require('dlac\\gear\\serverpack');
    service = sp.service;
    M.SJ_MP_DIVISOR  = tonumber(sp.const('mpSjDivisor')) or M.SJ_MP_DIVISOR;
    M.PLAYER_MP_MULT = tonumber(sp.const('mpPlayerMultiplier')) or M.PLAYER_MP_MULT;
end);
M.MERIT_MP_PER_LEVEL  = 10;     -- merits.sql id 66 value
M.MERIT_MP_CAP_LEVELS = 10;     -- USABLE cap: merit.cpp min(count, cap[mlvl]) and
                                -- cap[75]=10 -- the sql upgrade=15 headroom only
                                -- opens at Lv80+, unreachable on a 75-cap server
                                -- (field truth 2026-07-18: menu shows 10/10).
                                -- NOTE for display math: Max MP Boost traits
                                -- (SCH>=30 / GEO>=30 / BLU, Mod::BASE_MP 1096)
                                -- and food/gear ride health.modmp -- the shown
                                -- max -- but NEVER health.maxmp, which this
                                -- module computes; naked on-screen max can read
                                -- above get()+merits legitimately.

local function pool(grade, upTo60, over60)
    local s = M.SCALE[grade];
    if s == nil then return 0; end
    return s[1] + s[2] * upTo60 + s[3] * over60;
end

-- Native max MP. race = look id 1..8 (unknown ids fall back to Hume like the
-- server's default case), mjob/sjob = job ids 1..22, slvl 0/nil = no subjob.
-- meritMP (optional) is added AFTER the formula, matching the server.
function M.get(race, mjob, mlvl, sjob, slvl, meritMP)
    mlvl = tonumber(mlvl);
    if type(race) ~= 'number' or type(mjob) ~= 'number' or mlvl == nil or mlvl < 1 then
        return nil;
    end
    slvl = tonumber(slvl) or 0;

    local rg = M.RACE_GRADE[race] or M.RACE_GRADE[1];
    local mg = M.JOB_GRADE[mjob] or 0;
    -- A server may supply a different main-job grade or racial curve.
    -- Query at use time so zoning and the current pack can withdraw it.
    local mainMP = service and service('mainMP');
    local racialMP;
    if mainMP then
        local grade, racial = mainMP(race, mjob, mlvl);
        mg, racialMP = grade or mg, racial;
    end
    local sg = (slvl > 0) and (M.JOB_GRADE[sjob] or 0) or 0;

    local upTo60 = (mlvl < 60) and (mlvl - 1) or 59;
    local over60 = (mlvl < 60) and 0 or (mlvl - 60);

    local raceStat = 0;
    if mg == 0 then
        -- main job has no pool: the race contributes at the SUBJOB's level,
        -- halved (this is why NIN/WHM has any MP at all)
        if sg ~= 0 then
            raceStat = pool(rg, slvl - 1, 0) / M.SJ_MP_DIVISOR;
        end
    else
        raceStat = racialMP or pool(rg, upTo60, over60);
    end

    local jobStat  = (mg ~= 0) and pool(mg, upTo60, over60) or 0;
    local sJobStat = (sg ~= 0) and (pool(sg, slvl - 1, 0) / M.SJ_MP_DIVISOR) or 0;

    -- The settings multiplier scales the FORMULA half only (the server adds
    -- merit MP as a modifier after CalculateStats). 1.0 on CEXI, so this was
    -- invisible until a pack tuned it (ADR 0035).
    return math.floor((raceStat + jobStat + sJobStat) * (M.PLAYER_MP_MULT or 1.0)
                      + (tonumber(meritMP) or 0));
end

-- Live readers, injectable for headless tests (gamemode.lua pattern). All
-- nil out on failure -- self() answers nil for "unknown", never a guess.
M.selfIndex = function()
    local idx = nil;
    pcall(function()
        idx = AshitaCore:GetMemoryManager():GetParty():GetMemberTargetIndex(0);
    end);
    if idx == 0 then idx = nil; end
    return idx;
end;

M.readRace = function(idx)
    local r = nil;
    pcall(function()
        r = AshitaCore:GetMemoryManager():GetEntity():GetRace(idx);
    end);
    return r;
end;

M.readJobs = function()
    local mj, ml, sj, sl = nil, nil, nil, nil;
    pcall(function()
        local p = AshitaCore:GetMemoryManager():GetPlayer();
        mj = p:GetMainJob();
        ml = p:GetMainJobLevel();    -- the SYNCED level when level sync is on,
        sj = p:GetSubJob();          -- which is also the level the server
        sl = p:GetSubJobLevel();     -- recalculates the pool at
    end);
    return mj, ml, sj, sl;
end;

-- Native MP of the local player, or nil when any read fails (headless, zoning,
-- login settle). meritMP is the caller's to supply -- the client only learns
-- merit allocations when the merit menu opens, so dlac cannot read it here.
function M.self(meritMP)
    local idx = M.selfIndex();
    if idx == nil then return nil; end
    local race = M.readRace(idx);
    local mj, ml, sj, sl = M.readJobs();
    if type(race) ~= 'number' or race < 1 or (mj or 0) == 0 or (ml or 0) == 0 then
        return nil;
    end
    return M.get(race, mj, ml, sj, sl, meritMP);
end

return M;
