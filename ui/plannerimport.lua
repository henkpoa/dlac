-- Sets > Manage... > Import from Gear Planner... (AscensionXI only).
local imgui = require('imgui');
local planner = require('dlac\\gear\\plannerimport');
local esc = require('dlac\\gear\\gearfmt').esc;
local S = require('dlac\\ui\\uihost').services;
local M = {};
local popup = 'Import from Gear Planner##dlac_plan';
local st = {};

function M.open()
    st = { opening = true, text = { '' }, weapons = { false } };
end

local function receipt(p, result)
    print(string.format('[dlac] Imported %s / %s. Slots written: %d. New Wishlist entries: %d. Links updated: %d.',
        p.job, p.name, result.slots, result.added, result.linked));
    print('[dlac] Set backup: ' .. tostring(result.backup));
    for _, line in ipairs(p.approximate) do print('[dlac] ' .. line); end
    if next(p.weights) then
        print('[dlac] Points now follow the stat directions shown in Equipped, including damage taken and delay.');
    end
end

local function details(p)
    local fields = p.target.slots;
    imgui.TextWrapped(fields and 'Replace only the listed slots. Other slots keep their rules. A backup is made before changes.'
        or 'Create a new Dynamic Set. Empty slots stay empty.');
    imgui.Separator();
    for _, r in ipairs(p.rows) do
        if r.skip then
            imgui.TextColored(S.COL.WANT, esc(r.label .. '   Skip - ' .. r.skip));
        else
            local action = not planner.includes(r, st.weapons[1]) and 'Leave out'
                or (fields and fields[r.label] and 'Replace' or 'Add');
            local copy = r.copies == 2 and (' ' .. r.copy .. '/2') or '';
            imgui.TextWrapped(esc(string.format('%s   %s   %s%s  (%s)', r.label, action, r.name, copy, r.owned and 'owned' or 'Wishlist')));
            if r.raceWarning then
                imgui.TextColored(S.COL.WANT, 'Race restriction. Check your character before using this piece.');
            end
        end
    end
    imgui.Separator();
    imgui.Text(string.format('New Wishlist entries: %d. Links to update: %d.', p.added, p.linked));
    for _, item in ipairs(p.adjusted or {}) do
        imgui.TextWrapped(esc(string.format('Wishlist for this set   %s   x%d', item.name, item.copies)));
    end
    if next(p.weights) then
        imgui.TextWrapped('Replace weights and switch this set to points. Keep its Set Type and build slots.');
        local keys = {};
        for key in pairs(p.weights) do keys[#keys + 1] = key; end
        table.sort(keys);
        for _, k in ipairs(keys) do
            local w = p.weights[k];
            imgui.Text(esc(k .. '   ' .. tostring(w.perUnit) .. (w.cap and ('   (cap ' .. w.cap .. ')') or '')));
        end
    else
        imgui.Text('No weights. Keep existing tuning and mode.');
    end
    for _, line in ipairs(p.approximate) do imgui.TextWrapped(esc(line)); end
end

local function body(afterSave)
    local p = st.plan;
    if not p then
        imgui.Text('Paste the text from Gear Planner > Copy for DLAC.');
        if type(imgui.InputTextMultiline) == 'function' then
            imgui.InputTextMultiline('##planner_paste', st.text, 32769, { 465, 165 });
        else
            imgui.InputText('##planner_paste', st.text, 32769);
        end
        if imgui.Button('Preview##planner_preview') then
            st.plan, st.error = planner.preview(st.text[1], S);
        end
    else
        imgui.TextWrapped(esc(string.format('%s / %s   (planned at level %d)', p.job, p.name, p.level)));
        imgui.Checkbox('Include weapons (Main, Sub and Range)##planner_weapons', st.weapons);
        imgui.TextColored(S.COL.DIM, 'Ammo is included. Missing weapons always go on the Wishlist.');
        imgui.BeginChild('##planner_details', { 485, 290 }, true);
        local ok, err = pcall(details, p);
        imgui.EndChild();
        if not ok then error(err); end
        local blocked = planner.blocked(p, st.weapons[1], S);
        if blocked then imgui.TextWrapped(esc(blocked)); end
        if imgui.Button('Back##planner_back') then st.plan, st.error = nil, nil; end
        if not blocked then
            imgui.SameLine();
            if imgui.Button('Confirm import##planner_confirm') then
                local result, reason = planner.confirm(p, st.weapons[1], S);
                if result then
                    imgui.CloseCurrentPopup();
                    st = {};
                    receipt(p, result);
                    local refreshed, issue = pcall(afterSave, p, result);
                    if not refreshed then print('[dlac] Set saved. Refresh failed: ' .. tostring(issue)); end
                    return;
                end
                st.error = reason;
            end
        end
    end
    imgui.SameLine();
    if imgui.Button('Cancel##planner_cancel') then imgui.CloseCurrentPopup(); st = {}; end
    if st.error then imgui.TextWrapped(esc(st.error)); end
end

function M.render(afterSave)
    if st.opening then imgui.OpenPopup(popup); st.opening = nil; end
    if not imgui.BeginPopup(popup) then return; end
    local ok, err = pcall(body, afterSave);
    if not ok then pcall(imgui.TextWrapped, esc('Import failed: ' .. tostring(err))); end
    imgui.EndPopup();
end

return M;
