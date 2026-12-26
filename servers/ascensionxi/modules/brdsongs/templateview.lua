-- The main planner owns geometry. The template popup edits an isolated
-- copy, so Cancel and clicking outside never change saved assignments.
local base = 'dlac\\servers\\ascensionxi\\modules\\brdsongs\\'
local templates = require(base .. 'templates')
local families = require(base .. 'families')
local V = {}

local function popup(ui, id, draw)
    if ui.BeginPopup(id) then
        local ok, err = pcall(draw)
        ui.EndPopup()
        if not ok then error(err) end
    end
end

local function edit(ui, book, scale)
    local draft = book.draft
    if not draft then return end
    local rules = draft.rules
    ui.TextUnformatted(draft.index and 'Edit song template' or 'New song template')
    ui.TextUnformatted('Name')
    ui.SetNextItemWidth(340 * scale)
    ui.InputText('##templateName', draft.name, 33)
    if ui.IsItemHovered() then ui.SetTooltip('Template name, up to 32 characters') end
    ui.Separator()
    ui.TextUnformatted('Choose a job or stance, then its songs.')
    ui.SetNextItemWidth(340 * scale)
    if ui.BeginCombo('##templateRole', templates.byKey[draft.key]) then
        for _, role in ipairs(templates.roles) do
            local suffix = rules[role.key] and '   *' or ''
            if ui.Selectable(role.name .. suffix, draft.key == role.key) then draft.key = role.key end
        end
        ui.EndCombo()
    end
    local key = draft.key
    local choices = rules[key] or rules[key - key % 4] or rules[0] or { 0, 0, 0 }
    for i = 1, 3 do
        if i > 1 then ui.SameLine() end
        ui.SetNextItemWidth(125 * scale)
        if ui.BeginCombo('##templateSong' .. i, templates.names[choices[i]]) then
            for _, family in ipairs(families) do
                if ui.Selectable(family.name, family.id == choices[i]) then
                    choices = { choices[1], choices[2], choices[3] }
                    choices[i] = family.id
                    rules[key] = choices
                    if choices[1] + choices[2] + choices[3] == 0 then rules[key] = nil end
                end
            end
            ui.EndCombo()
        end
    end
    if rules[key] then
        if ui.Button('Remove rule') then rules[key] = nil end
    else
        ui.TextUnformatted('Inherited. Pick a song to add a rule.')
    end
    ui.TextUnformatted('Stance first, then job, then All jobs.')
    ui.TextUnformatted('Third song requires three Bards and Support.')
    ui.Separator()
    if next(rules) then
        ui.TextUnformatted('Rules in this template')
        ui.BeginChild('##brdrules', { 506 * scale, 144 * scale }, true)
        for _, role in ipairs(templates.roles) do
            local row = rules[role.key]
            if row then
                local names = {}
                for i = 1, 3 do names[i] = row[i] == 0 and '-' or templates.names[row[i]] end
                if ui.Selectable(role.name .. '    ' .. table.concat(names, ' / '), key == role.key) then
                    draft.key = role.key
                end
            end
        end
        ui.EndChild()
    end
    local function finish(ok, message)
        if ok then ui.CloseCurrentPopup() else draft.error = message end
    end
    if ui.Button('Save template') then finish(templates.edit(book, draft.index, draft.name[1], rules)) end
    ui.SameLine()
    if ui.Button('Cancel') then ui.CloseCurrentPopup() end
    if draft.index then
        ui.SameLine()
        if ui.Button(draft.confirm and 'Confirm delete' or 'Delete') then
            if draft.confirm then finish(templates.edit(book, draft.index)) else draft.confirm = true end
        end
    end
    if draft.error then ui.TextColored({ 1, .52, .41, 1 }, draft.error) end
end

function V.toolbar(ui, client, scale, at, width, combo, button)
    local book = client.book
    local item = book.list[book.selected]
    local field = width - 255
    combo('##bardtemplate', item and item.name or 'Song templates', 14, at, field, function()
        for i, template in ipairs(book.list) do
            if ui.Selectable(template.name, i == book.selected) and i ~= book.selected then
                local ok, message = templates.choose(book, i)
                if not ok then client.error = message end
            end
        end
        if #book.list == 0 then ui.TextUnformatted('Choose New to create a template.') end
    end)
    local function open(index)
        local entry = index and book.list[index]
        local rules = templates.copy(entry and entry.rules)
        book.draft = { index = index, name = { entry and entry.name or '' }, rules = rules,
            key = rules[0] and 0 or next(rules) or 0 }
        ui.OpenPopup('##brdEdit')
    end
    if button('New', field + 22, at, 56, true) then open() end
    if button('Edit', field + 84, at, 56, item) then open(book.selected) end
    if button('Apply All', field + 146, at, 95, item) then ui.OpenPopup('##brdApply') end
    if ui.IsItemHovered() then ui.SetTooltip('Choose all rows or empty rows in your Bard column.') end
    popup(ui, '##brdEdit', function() edit(ui, book, scale) end)
    popup(ui, '##brdApply', function()
        if not item then return end
        ui.TextUnformatted(item.name .. (client.state.active and '  /  Party' or '  /  Support'))
        ui.TextUnformatted('Only your column changes. Other Bards keep their slots.')
        if ui.Selectable('All rows') then client.applyTemplate(0, 0, item.rules) end
        if ui.Selectable('Empty rows only') then client.applyTemplate(1, 0, item.rules) end
        if ui.Selectable('Cancel') then ui.CloseCurrentPopup() end
    end)
end

return V
