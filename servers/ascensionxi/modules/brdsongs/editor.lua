-- Compact song editor. Melody preferences only affect subsequent casts.
local base = 'dlac\\servers\\ascensionxi\\modules\\brdsongs\\'
local mini = require(base .. 'mini')
local wire = require(base .. 'wire')
local families = require(base .. 'families')
local M = {}
local names = {}
local familyIndex = 2
local takes = {
    [0] = 'Use default',
    [7] = 'Original instrument',
    [1] = "Une vie a t'aimer  /  Horn",
    [6] = "Une vie a t'aimer  /  Flute",
}
local defaultOptions = { 7, 1, 6 }
local overrideOptions = { 0, 7, 1, 6 }
for _, family in ipairs(families) do names[family.id] = family.name end

local colours = {
    Text = { .88, .96, .91, 1 },
    Border = { .50, .39, .23, 1 },
    PopupBg = { .045, .081, .11, 1 },
    FrameBg = { .085, .17, .19, 1 },
    FrameBgHovered = { .11, .26, .27, 1 },
    FrameBgActive = { .12, .31, .3, 1 },
    Header = { .12, .30, .29, 1 },
    HeaderHovered = { .14, .38, .36, 1 },
    HeaderActive = { .18, .43, .40, 1 },
    CheckMark = { .44, .93, .78, 1 },
    ScrollbarBg = { .045, .081, .11, 1 },
    ScrollbarGrab = { .24, .45, .43, 1 },
    ScrollbarGrabHovered = { .44, .73, .65, 1 },
    ScrollbarGrabActive = { .44, .93, .78, 1 },
}

local function style(ui, scale)
    local count, vars = 0, 0
    for key, colour in pairs(colours) do
        local id = rawget(_G, 'ImGuiCol_' .. key)
        if id and pcall(ui.PushStyleColor, id, colour) then count = count + 1 end
    end
    local function push(key, value)
        local id = rawget(_G, 'ImGuiStyleVar_' .. key)
        if id and pcall(ui.PushStyleVar, id, value) then vars = vars + 1 end
    end
    push('FrameRounding', 5 * scale)
    push('PopupRounding', 6 * scale)
    push('FramePadding', { 8 * scale, 4 * scale })
    return function()
        if vars > 0 then ui.PopStyleVar(vars) end
        if count > 0 then ui.PopStyleColor(count) end
    end
end

local function widthOf(ui, value, scale)
    local w = ui.CalcTextSize(value)
    if type(w) == 'table' then w = w[1] or w.x end
    return w / scale
end

local function songbook(ui, client, scale)
    local width = math.max(320, widthOf(ui, takes[6], scale) + 60) * scale
    local function title(s) ui.TextColored({ .96, .79, .46, 1 }, s) end
    title('Default melody')
    if not client.melodies then
        ui.TextUnformatted(client.error or 'Loading melodies...')
        return
    end
    local function value(index)
        local edit = client.preview(6, index)
        return edit and edit[3] or client.melodies[index]
    end
    local function picker(index)
        local selected = value(index)
        if index == 1 and selected == 0 then selected = 7 end
        ui.SetNextItemWidth(width)
        if ui.BeginCombo('##tune' .. index, takes[selected]) then
            for _, id in ipairs(index == 1 and defaultOptions or overrideOptions) do
                if ui.Selectable(takes[id], id == selected) and id ~= selected then
                    client.enqueue(6, index, id, 0)
                end
            end
            ui.EndCombo()
        end
    end
    picker(1)
    ui.Separator()
    title('Song or family override')
    ui.SetNextItemWidth(width)
    if ui.BeginCombo('##tunefamily', wire.songbook[familyIndex]) then
        for i = 2, #wire.songbook do
            local label = wire.songbook[i] .. (value(i) ~= 0 and '  *' or '')
            if ui.Selectable(label, i == familyIndex) then familyIndex = i end
        end
        ui.EndCombo()
    end
    picker(familyIndex)
    if wire.songbook[familyIndex] == 'Interludes' and ui.IsItemHovered() then
        ui.SetTooltip("Minstrel's Round, Reprise, Fermata and Swan Song.\nBattle Hymn and Symphony of Life have separate choices.")
    end
    ui.TextColored({ .51, .80, .73, 1 }, 'Applies on your next cast.')
end

local function sharedPlan(client, rows)
    local plan = client.plan
    if not plan or #plan.ids ~= #rows then return end
    -- Roster names and the plan arrive in separate frames.
    for i, row in ipairs(rows) do
        if row.id ~= plan.ids[i] then return end
    end
    return plan
end

local function draw(ui, client, scale, level)
    local state = client.state
    local detail = client.ready and level >= 20 and client.detail
    local tracked = {}
    for i, note in ipairs(detail and detail.notes or {}) do
        if note.name ~= '' then
            tracked[#tracked + 1] = { slot = i, name = note.name, width = widthOf(ui, note.name, scale) + 32 }
        end
    end

    local x, y = ui.GetCursorScreenPos()
    if type(x) == 'table' then y = x[2] or x.y; x = x[1] or x.x end
    local h = ui.GetFrameHeight() / scale
    local label = 'Always overwrite'
    local labelWidth = math.max(174, widthOf(ui, label, scale) + 12)
    local field = math.max(128, widthOf(ui, 'Capriccio', scale) + 34)
    local rows = state and state.rows or {}
    local plan = sharedPlan(client, rows)
    local shared = plan and #plan.singers > 1
    local pairWidth = field * 2 + 8
    local w = 28 + labelWidth + pairWidth + (shared and pairWidth + 18 or 0)
    local span = w - 132
    local stacked = #tracked == 2 and tracked[1].width + tracked[2].width > span
    local firstY = #tracked == 0 and 27 or (stacked and 83 or 69)
    local stride = h + 5
    local dividerY = math.max(54, firstY + h/2 + 8)
    local rowY = dividerY + h/2 + 8 + (shared and stride or 0)
    local bottom = #rows > 0 and rowY + (#rows - 1) * stride or firstY
    local height = math.max(54, bottom + h/2 + 13) + (client.error and stride or 0)
    if not state then height = 54 end
    ui.Dummy({ w * scale, height * scale })
    local p = mini.frame(ui.GetWindowDrawList(), ui.GetColorU32, x, y, scale, ui.GetFontSize(), w, height)
    local muted = p.ink(.52, .66, .66)
    local function button(id, a, b, width, tall)
        ui.SetCursorScreenPos(p.pos(a, b))
        return ui.InvisibleButton(id, { width * scale, tall * scale })
    end
    local collapse = button('##bardlyre', 4, 4, 47, 46)
    if button('##bardcollapse', w - 36, 5, 32, 44) then collapse = true end
    local arrow = ui.IsItemHovered() and p.pearl or p.gold
    p.line(w - 26, 29, w - 20, 23, arrow, 2)
    p.line(w - 20, 23, w - 14, 29, arrow, 2)

    if not state then
        p.text(61, muted, client.error or 'Waiting for songs...', 27)
        return collapse
    end

    -- A single note opens the preferences without growing the editor.
    local popup = 'Melodies##bardtunes'
    if button('##bardmelodies', w - 69, 5, 32, 44) then
        if not client.melodies and not client.preview(6, 0) then client.enqueue(6, 0, 0, 0) end
        ui.OpenPopup(popup)
    end
    local hover = ui.IsItemHovered()
    if hover then ui.SetTooltip('Choose melodies') end
    local ink = hover and p.pearl or p.gold
    p.dot(w - 58, 33, 3.6, ink)
    p.line(w - 55, 33, w - 55, 18, ink, 2)
    p.line(w - 55, 18, w - 47, 21, ink, 3)
    if ui.BeginPopup and ui.BeginPopup(popup) then
        local ok, err = pcall(songbook, ui, client, scale)
        ui.EndPopup()
        if not ok then error(err) end
    end
    local edit = client.preview(5)
    local focus = edit and edit[3] or (detail and detail.focus)
    for i, mob in ipairs(tracked) do
        local split = #tracked == 2 and not stacked
        local left = split and math.max(tracked[1].width, math.min(span/2, span - tracked[2].width)) or span
        local a = 61 + (split and i == 2 and left or 0)
        local center = stacked and (i == 1 and 18 or 44) or 27
        local width = i == 2 and split and span - left or left
        local selected = focus == mob.slot
        if button('##bardnote' .. mob.slot, a, center - 13, width, 26) then
            client.enqueue(5, 0, selected and 0 or mob.slot, 0)
        end
        local hovered = ui.IsItemHovered()
        if hovered then
            ui.SetTooltip(selected and 'Return to the nearest match' or 'Focus this name')
        end
        local tint = selected and p.gold or focus == 0 and p.jade or muted
        p.dot(a + 6, center + 4, 3.5, tint)
        p.line(a + 9, center + 4, a + 9, center - 8, tint, 1.8)
        p.line(a + 9, center - 8, a + 14, center - 4, tint, 1.8)
        p.text(a + 21, hovered and p.pearl or tint, mob.name, center)
    end

    -- Keep native keyboard navigation and popup handling. Draw the same
    -- small gold chevron on every field, including the overwrite picker.
    local function combo(id, preview, a, center, width, fill)
        ui.SetCursorScreenPos(p.pos(a, center - h/2))
        ui.SetNextItemWidth(width * scale)
        local open = ui.BeginCombo(id, preview, ImGuiComboFlags_NoArrowButton)
        if open then
            local ok, err = pcall(fill)
            ui.EndCombo()
            if not ok then error(err) end
        end
        local right = a + width - 14
        local tip = open and -2 or 2
        p.line(right - 4, center - tip, right, center + tip, p.gold, 1.5)
        p.line(right, center + tip, right + 4, center - tip, p.gold, 1.5)
    end

    local overwrite = client.preview(4)
    local mask = overwrite and overwrite[2] or state.always
    local chosen = {}
    for _, family in ipairs(families) do
        if family.id ~= 0 and wire.has(mask, family.id) then chosen[#chosen + 1] = family.name end
    end
    local start = #tracked == 0 and 61 or 14
    local last = #tracked == 0 and w - 73 or w - 14
    local width = last - start - labelWidth
    local preview = #chosen > 0 and table.concat(chosen, ', ') or 'None'
    if widthOf(ui, preview, scale) > width - 30 then preview = chosen[1] .. '  +' .. (#chosen - 1) end
    p.text(start, p.gold, label, firstY)
    combo('##bardalways', preview, start + labelWidth, firstY, width, function()
        for _, family in ipairs(families) do
            if family.id ~= 0 then
                local ref = { wire.has(mask, family.id) }
                if ui.Checkbox(family.name .. '##always' .. family.id, ref) then
                    mask = wire.toggle(mask, family.id)
                    client.enqueue(4, mask, 0, 0)
                end
            end
        end
    end)

    if #rows > 0 then
        local mid, at = w/2, dividerY
        local rule = p.ink(.46, .36, .22, .72)
        p.line(14, at, mid - 7, at, rule)
        p.line(mid + 7, at, w - 14, at, rule)
        p.dot(mid, at, 2, p.gold)
    end
    local columns = {}
    if shared then
        local namesById = {}
        for _, row in ipairs(rows) do namesById[row.id] = row.name end
        local pages = math.ceil(#plan.singers / 2)
        local page = math.min(client.page or 1, pages)
        local center = rowY - stride
        if pages > 1 then
            if button('##bardprev', 10, center - h/2, 30, h) then page = (page - 2) % pages + 1 end
            if button('##bardnext', 132, center - h/2, 30, h) then page = page % pages + 1 end
            p.text(19, p.gold, '<', center)
            p.text(51, p.pearl, page .. ' / ' .. pages, center)
            p.text(141, p.gold, '>', center)
        else
            p.text(14, muted, 'Listener', center)
        end
        client.page = page
        local offset = math.min((page - 1) * 2, #plan.singers - 2)
        for n = 1, 2 do
            local singer = plan.singers[offset + n]
            columns[n] = singer
            local left = 14 + labelWidth + (n - 1) * (pairWidth + 18)
            local stance = singer.active and 'All for One' or 'Support'
            p.text(left, singer == plan.me and p.gold or p.pearl, namesById[singer.id], center)
            p.text(left + pairWidth - widthOf(ui, stance, scale), singer.active and p.gold or p.jade, stance, center)
        end
        local separator = 14 + labelWidth + pairWidth + 9
        p.line(separator, dividerY + 6, separator, bottom + h/2, p.ink(.46, .36, .22, .72))
    else
        columns[1] = plan and plan.me or {}
    end

    for index, row in ipairs(rows) do
        local center = rowY + (index - 1) * stride
        p.text(14, (shared or row.eligible) and p.pearl or muted, row.name, center)
        for n, singer in ipairs(columns) do
            local left = 14 + labelWidth + (n - 1) * (pairWidth + 18)
            local pair = singer.picks and singer.picks[row.id]
            if client.plan and not plan then
                p.text(left, muted, 'Updating...', center)
            elseif plan and not pair then
                p.text(left, muted, 'Outside party', center)
            else
                local edit = client.preview(2, row.id)
                pair = pair or { edit and edit[3] or row.first, edit and edit[4] or row.second }
                for slot = 1, 2 do
                    local pick = plan and client.preview(8, row.id, singer.id, slot)
                    local selected = pick and pick[5] or pair[slot]
                    local a = left + (slot - 1) * (field + 8)
                    local id = '##song' .. row.id .. ':' .. slot .. (plan and ':' .. singer.id or '')
                    combo(id, names[selected] or 'None', a, center, field, function()
                        for _, family in ipairs(families) do
                            if ui.Selectable(family.name, family.id == selected) and family.id ~= selected then
                                if plan then
                                    client.enqueue(8, row.id, singer.id, slot, family.id)
                                else
                                    client.enqueue(2, row.id, slot == 1 and family.id or pair[1],
                                        slot == 2 and family.id or pair[2])
                                end
                            end
                        end
                    end)
                end
            end
        end
    end
    if client.error then p.text(14, p.ink(1, .52, .41), client.error, bottom + stride) end
    return collapse
end

function M.draw(ui, client, scale, level)
    local pop = style(ui, scale)
    local ok, result = pcall(draw, ui, client, scale, level)
    pop()
    if not ok then error(result) end
    return result
end

return M
