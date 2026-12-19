-- Explicit set-planning assumption; never inferred from current player buffs.
-- Pack-owned data keeps stance rules out of the shared scoring machinery.
local M = {};
local cachedPack, cachedData;
local function data()
    local pack = require('dlac\\gear\\serverpack');
    local id = pack.active();
    if id == nil then return nil; end
    if cachedPack ~= id then
        cachedPack = id;
        local ok, rows = pcall(require, 'dlac\\servers\\' .. id .. '\\stances');
        cachedData = ok and type(rows) == 'table' and rows or {};
    end
    return cachedData;
end

-- The Set Type ids that plan with a stance, in menu order. gear\gearoptim's
-- STANCE_TYPES must hold exactly these (tests/stance_sets.lua).
M.TYPES = { 'composure', 'stance', 'divineguard', 'divinefury', 'hasso', 'seigan' };

-- The job's table for a stance type ('stance' when nil), or nil.
local function stanceOf(job, typeId)
    local rows = data();
    local t = rows and rows[job];
    t = type(t) == 'table' and t[typeId or 'stance'] or nil;
    return type(t) == 'table' and t or nil;
end

-- The stance's name as the Set Type menu shows it ('Duelist Stance',
-- 'Composure'), or nil when the pack has no gear for it on that job.
function M.label(job, typeId)
    local t = stanceOf(job, typeId);
    return (t ~= nil and type(t.label) == 'string') and t.label or nil;
end

-- The job's stances as the buff bar names them (the pack's `gates` list):
-- what the Sets tab's Behaviour popup offers as Stance Gates. Only names --
-- this module still never reads your buffs; utils judges a gate live at the
-- flatten. nil when the pack names none for the job.
function M.gates(job)
    local rows = data();
    local t = rows and rows[job];
    local g = (type(t) == 'table') and t.gates or nil;
    return (type(g) == 'table' and #g > 0) and g or nil;
end

-- An implicit gate for paired equipment. LAC can load the gear engine in
-- its own state before the UI initializes the pack.
local twoHandSkills = { greataxe=true, greatsword=true, scythe=true, polearm=true, greatkatana=true, staff=true };
function M.twoHandShieldGate(job, skill, id)
    if type(skill) ~= 'string' or not twoHandSkills[skill:lower():gsub('%W', '')] then return nil; end
    require('dlac\\gear\\serverpack').init();
    local rows = data();
    local t = rows and rows[job];
    local rule = t and t.twoHandShield;
    if rule and rule.ids[tonumber(id)] then return rule.gate; end
end

-- Every stance bonus the pack gives this piece, as { { label, stats } }:
-- jobs in name order, each job's stances in TYPES (menu) order. The hover
-- card lists them whatever set or job is in view; apply() is what counts them.
function M.bonusesOf(rec)
    local out = {};
    local rows = data();
    if type(rec) ~= 'table' or rec.Id == nil or type(rows) ~= 'table' then return out; end
    local jobs = {};
    for job in pairs(rows) do jobs[#jobs + 1] = job; end
    table.sort(jobs);
    for _, job in ipairs(jobs) do
        for _, typeId in ipairs(M.TYPES) do
            local t = stanceOf(job, typeId);
            local deltas = t and t[rec.Id];
            if type(deltas) == 'table' then
                out[#out + 1] = { label = M.label(job, typeId) or typeId, stats = deltas };
            end
        end
    end
    return out;
end

function M.apply(rec, base, ctx)
    if not ctx or ctx.stanceSet ~= true or type(rec) ~= 'table' then return base; end
    if ctx.level and (rec.Level or 0) > ctx.level then return base; end
    local t = stanceOf(ctx.job, ctx.stanceType);
    local deltas = t and t[rec.Id];
    if not deltas then return base; end
    local out = {};
    for k, v in pairs(base or {}) do out[k] = v; end
    for k, v in pairs(deltas) do out[k] = (out[k] or 0) + v; end
    return out;
end
return M;
