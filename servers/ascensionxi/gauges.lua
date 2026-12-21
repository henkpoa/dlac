-- AXI floating gauges. The settings tab and /dl gauge edit the same live
-- records, including for jobs other than the one the character is on.
local M = {};
local jobs = { 'BST', 'PLD', 'WHM', 'RNG', 'RDM', 'BRD' };
local entries = {};

function M.scale(n)
    return math.max(0.6, math.min(3, n));
end

local function charPath(job)
    local dir = require('dlac\\lib\\statefile').charDir();
    return dir and (dir .. job:lower() .. 'gauge.lua');
end

local function save(cfg)
    cfg.pending = nil;
    if not cfg.path then return; end
    local text = string.format('return { shown=%s, locked=%s, compact=%s, scale=%.2f, x=%s, y=%s };\n',
        tostring(cfg.shown), tostring(cfg.locked), tostring(cfg.compact), cfg.scale, tostring(cfg.x), tostring(cfg.y));
    local f = io.open(cfg.path, 'r');
    local original;
    if f then original = f:read('*a'); f:close(); end
    local ok, err = require('dlac\\lib\\safewrite').replaceLua(cfg.path, text, { origText = original });
    if not ok then print('[dlac] Could not save ' .. cfg.job .. ' gauge: ' .. tostring(err)); end
end

function M.bind(job, getPath)
    local cfg = { job = job, shown = true, locked = false, compact = false, scale = 1 };
    local function loadSettings()
        -- Stable also checks its character path directly on a context switch.
        if cfg.path and not getPath then return; end
        local path = getPath and getPath() or charPath(job);
        if not path or path == cfg.path then return; end
        if cfg.pending then save(cfg); end
        cfg.path, cfg.x, cfg.y = path, nil, nil;
        cfg.shown, cfg.locked, cfg.compact, cfg.scale = true, false, false, 1;
        local chunk = loadfile(path);
        if not chunk then return; end
        local ok, t = pcall(chunk);
        if not ok or type(t) ~= 'table' then return; end
        for _, key in ipairs({ 'shown', 'locked', 'compact' }) do
            if type(t[key]) == 'boolean' then cfg[key] = t[key]; end
        end
        if type(t.scale) == 'number' then cfg.scale = M.scale(t.scale); end
        if type(t.x) == 'number' and type(t.y) == 'number' then
            cfg.x, cfg.y = math.floor(t.x), math.floor(t.y);
        end
    end
    cfg.load = loadSettings;
    entries[job] = cfg;
    return cfg, loadSettings, function() save(cfg); end;
end

-- Keep disk writes out of slider drags. A popup can close before the
-- release frame, so flush from the present hook even while it is closed.
local dirty = false;
local function flush()
    if not dirty then return; end
    dirty = false;
    for _, cfg in pairs(entries) do
        if cfg.pending then save(cfg); end
    end
end

local function drawSettings(imgui, px, col)
    imgui.TextColored(col.DIM, 'Floating gauges only. Drag a slider to resize.');
    imgui.Spacing();
    for _, job in ipairs(jobs) do
        local cfg = entries[job];
        if cfg then
            cfg.load();
            local id = '##axi_gauge_' .. job;
            local compact = { cfg.compact };
            local scale = { math.floor(cfg.scale * 100 + 0.5) };
            imgui.AlignTextToFramePadding();
            imgui.TextColored(col.HEADER, job);
            imgui.SameLine(px(52));
            local changed = imgui.Checkbox('Compact' .. id, compact);
            imgui.SameLine(px(168));
            imgui.SetNextItemWidth(px(180));
            if imgui.SliderInt(id .. '_size', scale, 60, 300, '%d%%') then
                cfg.scale = M.scale(scale[1] / 100);
                cfg.pending, dirty = true, true;
            end
            imgui.SameLine();
            if imgui.Button('Reset' .. id) then
                compact[1], cfg.scale, changed = false, 1, true;
            end
            if changed then
                cfg.compact = compact[1];
                save(cfg);
            end
        end
    end
end

local sp = require('dlac\\gear\\serverpack');
sp.provide('jobGauges', drawSettings);
if ashita and ashita.events and ashita.events.register then
    ashita.events.register('d3d_present', 'dlac_axi_gauge_save', function()
        if dirty and not require('imgui').IsMouseDown(0) then flush(); end
    end);
    ashita.events.register('packet_in', 'dlac_axi_gauge_character', function(e)
        if e.id == 0x00A then
            flush();
            for _, cfg in pairs(entries) do cfg.path = nil; end
        end
    end);
    ashita.events.register('unload', 'dlac_axi_gauge_save_unload', flush);
end

return M;
