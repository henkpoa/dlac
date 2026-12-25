-- One saved source set per job in the active profile. Keep the editor's
-- own rows separate from inherited choices so changing the source updates
-- every receiver and rebuilding a receiver never copies the source into it.
local imgui = require('imgui');
local sets = require('dlac\\gear\\profilesets');
local mgr = require('dlac\\gear\\setmanager');
local esc = require('dlac\\gear\\gearfmt').esc;
local M = {};
local notice;

local function report(job)
    if notice and notice.job == job and os.clock() < notice.untilAt then
        imgui.TextWrapped(esc(notice.message));
    end
end

local function save(job, browsing, old, updated)
    local ok, saved, reason = pcall(mgr.commitSharedAutoAcc, job, old, updated);
    local msg;
    if not ok or not saved then
        msg = 'Could not save shared AutoAcc: ' .. tostring(ok and reason or saved);
    else
        sets.invalidate();
        msg = 'Saved shared AutoAcc for ' .. job .. '.';
        if not browsing then
            local queued = pcall(function() AshitaCore:GetChatManager():QueueCommand(1, '/dl sets reload'); end);
            if not queued then msg = msg .. ' Run /dl sets reload to apply.'; end
        end
    end
    notice = { job = job, message = msg, untilAt = os.clock() + 6 };
end

local function change(plan, source, name, on)
    if not source then return nil; end
    local nextPlan = { source = source, enabled = {} };
    for key, v in pairs(plan and plan.enabled or {}) do
        if key ~= source and key ~= name and v then nextPlan.enabled[key] = true; end
    end
    if name and on and name ~= source then nextPlan.enabled[name] = true; end
    return nextPlan;
end

local function optIn(job, browsing, plan, name, label)
    local box = { plan.enabled[name] == true };
    if imgui.Checkbox(label, box) then
        save(job, browsing, plan, change(plan, plan.source, name, box[1]));
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip(esc('Use AutoAcc pieces from ' .. plan.source .. ' where this set has normal armour.\n'
            .. 'Your own eligible AutoAcc piece wins each slot. Changes save immediately.'));
    end
end

-- Compact control beside Keep AutoAcc on the Sets tab.
function M.toggle(job, browsing, name)
    if not job or not name then return; end
    local plan = sets.sharedAutoAcc();
    if not plan or not (sets.getDynamicSets() or {})[name] then return; end
    imgui.SameLine();
    if name == plan.source then
        imgui.TextWrapped(esc('Shared AutoAcc source for ' .. job));
    else
        optIn(job, browsing, plan, name, 'Use shared AutoAcc##aaset');
    end
    report(job);
end

function M.panel(job, browsing)
    if not job or job == '' then return; end
    local plan = sets.sharedAutoAcc();
    local names = sets.dynamicSetNames();
    local source = plan and plan.source;
    imgui.Separator();
    imgui.TextWrapped(esc(job .. ' shared AutoAcc'));
    imgui.TextWrapped('Create a set on the Sets tab. Mark its accuracy pieces AutoAcc, set their priorities and commit. Choose it here to reuse those pieces.');
    if imgui.BeginCombo('Source set##aasource', source or 'Off') then
        local chosen;
        if imgui.Selectable('Off##aanone', source == nil) then chosen = false; end
        for i, name in ipairs(names) do
            if imgui.Selectable(name .. '##aasrc' .. i, source == name) then chosen = name; end
        end
        imgui.EndCombo();
        if chosen ~= nil and (chosen or nil) ~= source then
            save(job, browsing, plan, change(plan, chosen));
            report(job);
            return;
        end
    end
    if imgui.IsItemHovered() then
        imgui.SetTooltip('Changes save immediately. Off clears sharing for this job and keeps the gear in every set.');
    end
    if source then
        local set = (sets.getDynamicSets() or {})[source];
        local count = 0;
        for _, list in pairs(set or {}) do
            if type(list) == 'table' then
                for _, it in pairs(list) do
                    if type(it) == 'table' and it.autoType == 'AutoAcc' then count = count + 1; end
                end
            end
        end
        if not set then
            imgui.TextWrapped('Source set missing. Pick another set or switch sharing off.');
        elseif count == 0 then
            imgui.TextWrapped('No AutoAcc pieces saved in this source yet.');
        else
            imgui.TextWrapped(esc(tostring(count) .. ' tagged. Choose which sets use them. Local AutoAcc pieces take priority.'));
        end
        for i, name in ipairs(names) do
            if name ~= source then optIn(job, browsing, plan, name, name .. '##aause' .. i); end
        end
    end
    report(job);
end

return M;
