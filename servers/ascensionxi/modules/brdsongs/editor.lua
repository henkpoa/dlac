-- Compact song editor. Melody preferences only affect subsequent casts.
local base = 'dlac\\servers\\ascensionxi\\modules\\brdsongs\\'
local mini = require(base .. 'mini')
local wire = require(base .. 'wire')
local families = require(base .. 'families')
local templateView = require(base .. 'templateview')
local jobs = require(base .. 'templates').jobs
local textures = require('dlac\\ui\\filetex')
local M = {}
local byId = {}
local familyIndex = 2
local takes = {
    [0] = 'Use default',
    [7] = 'Original instrument',
    [1] = "Une vie a t'aimer  /  Horn",
    [6] = "Une vie a t'aimer  /  Flute",
}
local defaultOptions = { 7, 1, 6 }
local overrideOptions = { 0, 7, 1, 6 }
for _, family in ipairs(families) do byId[family.id] = family end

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
        ui.SetTooltip("Minstrel's Round and Swan Song.\nBattle Hymn and Symphony of Life have separate choices.")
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

local function powerForPlan(plan, power)
    if not plan or not power or #plan.ids ~= #power.ids or #plan.singers ~= power.supports + power.donors then return end
    for i, id in ipairs(plan.ids) do
        if id ~= power.ids[i] then return end
    end
    for _, singer in ipairs(plan.singers) do
        local live = power.singers[singer.id]
        if not live or live.active ~= singer.active then return end
    end
    return power
end

local function selection(client, singer, id, pair, slot)
    local edit = client.preview(8, id, singer.id, slot)
    if edit then return edit[5] end
    if slot == 3 then return client.power.singers[singer.id].third[id] end
    return pair[slot]
end

-- One singer can plan several tiers. Across singers the same family
-- may overlap, so use the largest count from any one singer.
local function coverage(client, plan, id)
    local best, count, overlap, owners = {}, 0, false, {}
    for _, singer in ipairs(plan.singers) do
        local pair = singer.picks[id]
        if pair then
            local picks = {}
            for slot = 1, singer.active and 2 or 3 do
                local family = selection(client, singer, id, pair, slot)
                if family ~= 0 then
                    local owner = owners[slot]
                    if owner then
                        owner.conflict = true
                    else
                        owners[slot] = { singer = singer, family = family }
                    end
                    local n = (picks[family] or 0) + 1
                    picks[family] = n
                    if n > (best[family] or 0) and n <= (byId[family].variants or 1) then
                        best[family] = n
                        count = count + 1
                    else
                        overlap = true
                    end
                end
            end
        end
    end
    return count, overlap, owners
end

-- The native roster carries PartyNo in the two low flag bits. Server
-- plan order is by character ID, even for partially filled parties.
local function nativeRoster(numbers, mainJobs)
    local party = AshitaCore:GetMemoryManager():GetParty()
    for i = 0, 17 do
        -- Inactive slots can retain an earlier party's ID and flags.
        if party:GetMemberIsActive(i) == 1 then
            local id = party:GetMemberServerId(i)
            if id and id > 0 then
                numbers[id] = party:GetMemberFlagMask(i) % 4 + 1
                if party.GetMemberMainJob then mainJobs[id] = party:GetMemberMainJob(i) end
            end
        end
    end
end

local function roster(rows)
    local numbers, mainJobs = {}, {}
    if rows[1] and rows[1].party then
        -- Demo seats have no relationship to the live party.
        for _, row in ipairs(rows) do numbers[row.id], mainJobs[row.id] = row.party, row.job end
    elseif #rows > 0 and not pcall(nativeRoster, numbers, mainJobs) then
        return {}, {}
    end
    return numbers, mainJobs
end

local function partyRows(rows, plan, numbers)
    local groups, total = {}, 0
    for _, row in ipairs(rows) do
        local n = numbers[row.id]
        if not n or n > 3 then return rows end
        if not groups[n] then
            groups[n] = { number = n, rows = {}, bards = {} }
            total = total + 1
        end
        local group = groups[n]
        group.rows[#group.rows + 1] = row
        for _, singer in ipairs(plan.singers) do
            -- Do not label parties while the native roster and server
            -- eligibility disagree during a party move.
            if singer.active and (singer.picks[row.id] ~= nil) ~= (n == numbers[singer.id]) then return rows end
            if singer.id == row.id then
                group.bards[#group.bards + 1] = row.name .. (singer.active and '  /  All for One' or '  /  Support')
                group.singerId = singer.id
                if singer.active then group.afo = singer end
            end
        end
    end
    if total < 2 then return rows end
    local list = {}
    for i = 1, 3 do
        local group = groups[i]
        if group then
            list[#list + 1] = group
            for _, row in ipairs(group.rows) do list[#list + 1] = row end
        end
    end
    return list
end

local function slots(client, singer)
    local used = 0
    for id, pair in pairs(singer.picks) do
        for slot = 1, client.power.singers[singer.id].third and 3 or 2 do
            if selection(client, singer, id, pair, slot) ~= 0 then used = used + 1 end
        end
    end
    return used
end

-- A family pick doesn't identify a tier, stat or element. Show possible
-- savings on hover, never promise them before the songs actually land.
local function partyMatches(client, plan, singer)
    local matches = 0
    for id, pair in pairs(singer.picks) do
        local covered = {}
        for _, other in ipairs(plan.singers) do
            local theirs = other.active and other.picks[id]
            if theirs then
                local a = selection(client, other, id, theirs, 1)
                local b = selection(client, other, id, theirs, 2)
                covered[a] = math.max(covered[a] or 0, a == b and 2 or 1)
                covered[b] = covered[b] or 1
            end
        end
        for slot = 1, client.power.singers[singer.id].third and 3 or 2 do
            local family = selection(client, singer, id, pair, slot)
            if family ~= 0 and (covered[family] or 0) > 0 then
                matches = matches + 1
                covered[family] = covered[family] - 1
            end
        end
    end
    return matches
end

local function potency(used, limit)
    return used <= limit and 100 or math.floor(100 * limit / used + .000001)
end

local function number(value)
    return (string.format('%.2f', value):gsub('0+$', ''):gsub('%.$', ''))
end

local function powerTip(client, plan, singer, live, used, name)
    local power = client.power
    local limit = power.limit
    local lines = {}
    if singer.active then
        lines[1] = name .. '  /  All for One  /  ' .. live.scale .. '%'
        lines[2] = 'Own party only. Momentum can boost songs to 110%.'
        lines[3] = used .. (used == 1 and ' pick.' or ' picks.') .. ' No dilution.'
        if power.pool > 0 then
            lines[#lines + 1] = 'Gives ' .. number(power.pool / power.donors) .. ' slots to ' ..
                power.supports .. (power.supports == 1 and ' Support Bard.' or ' Support Bards.')
        end
    else
        lines[1] = name .. '  /  Support'
        lines[2] = string.format('Plan   %d/%s slots   %d%% per song', used, number(limit), potency(used, limit))
        if used > limit then
            local excess = math.ceil(used - limit)
            lines[3] = 'Move ' .. excess .. (excess == 1 and ' pick' or ' picks') .. ' for full power.'
        else
            local left = math.floor(limit - used)
            lines[3] = left .. (left == 1 and ' slot' or ' slots') .. ' free. One per song per listener.'
        end
        if power.pool > 0 then
            local split = power.supports > 1 and (' (' .. power.pool .. ' split ' .. power.supports .. ' ways)') or ''
            lines[#lines + 1] = power.base .. ' base + ' .. number(limit - power.base) .. ' from All for One' .. split
        end
        local matches = partyMatches(client, plan, singer)
        if matches > 0 then
            local net = used - matches
            lines[#lines + 1] = 'With ' .. matches .. ' exact All for One ' ..
                (matches == 1 and 'match' or 'matches') .. '   ' .. net .. '/' .. number(limit) ..
                ' (' .. potency(net, limit) .. '%)'
        end
        if live.weakest then
            lines[#lines + 1] = string.format('Live   %g/%s slots   %d%% weakest effect', live.used, number(limit), live.weakest)
            if matches > 0 then
                lines[#lines + 1] = 'All for One covers matching casts first.'
            elseif power.supports > 1 then
                lines[#lines + 1] = 'Matching casts combine up to the strongest copy.'
            end
        end
    end
    if not live.weakest then lines[#lines + 1] = 'No active songs.' end
    if live.always then lines[#lines + 1] = 'Always overwrite can change what lands.' end
    return table.concat(lines, '\n')
end

-- Server ID order is identical for every viewer, page and stance.
-- The power dot has its own scale.
local palette = {
    { .44, .93, .78 }, { .78, .68, 1 }, { 1, .84, .51 }, { .52, .81, 1 },
    { 1, .62, .74 }, { .76, .9, .51 }, { 1, .67, .42 }, { .52, .92, .98 },
    { .91, .57, .96 }, { .98, .93, .55 }, { .63, .73, 1 }, { 1, .57, .51 },
    { .48, .85, .55 }, { .97, .77, .87 }, { .75, .91, 1 }, { .93, .78, .63 },
    { .75, .97, .8 }, { .89, .83, 1 },
}

local function singerColours(p, plan)
    local result = {}
    for index, singer in ipairs(plan.singers) do
        local rgb = palette[index]
        result[singer.id] = { bright = p.ink(rgb[1], rgb[2], rgb[3]), soft = p.ink(rgb[1], rgb[2], rgb[3], .76) }
    end
    return result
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
    local rows = state and state.rows or {}
    local plan = sharedPlan(client, rows)
    local shared = plan and #plan.singers > 1
    local power = powerForPlan(plan, client.power)
    local header = shared or power
    local expanded = power and power.supports > 0 and #plan.singers >= 3
    local warningWidth = expanded and widthOf(ui, '!', scale) + 16
    local numbers, mainJobs = roster(rows)
    local book = client.book
    local notice = book and (book.error or (client.noticeUntil and client._clock() < client.noticeUntil and client.notice))
    local message = client.error or notice
    -- Keep names aligned even if an individual icon is unavailable.
    local iconSize = math.min(24, h)
    local jobWidth, longest = iconSize, 0
    local badges = {}
    for _, row in ipairs(rows) do
        local job = jobs[mainJobs[row.id]]
        local icon = job and textures.jobHandle and textures.jobHandle(job)
        badges[row.id] = { job = job, icon = icon }
        if not icon then jobWidth = math.max(jobWidth, widthOf(ui, job or '?', scale)) end
        longest = math.max(longest, widthOf(ui, row.name, scale))
    end
    local nameX = 14 + jobWidth + 6
    labelWidth = math.max(labelWidth, nameX - 14 + longest + (warningWidth or 0) + (book and 66 or 6))
    local field = math.max(expanded and 112 or 128, widthOf(ui, 'Capriccio', scale) + 34)
    local columnWidth = expanded and field * 3 + 16 or field * 2 + 8
    local w = 28 + labelWidth + columnWidth + (shared and columnWidth + 18 or 0)
    local span = w - 132
    local stacked = #tracked == 2 and tracked[1].width + tracked[2].width > span
    local firstY = #tracked == 0 and 27 or (stacked and 83 or 69)
    local stride = h + 5
    -- Leave six scaled pixels below the lyre, including its click area.
    local templateY = math.max(56 + h/2, firstY + stride)
    local lastY = book and templateY or firstY
    local dividerY = math.max(54, lastY + h/2 + 8)
    local rowY = dividerY + h/2 + 8 + (header and stride or 0)
    local displayRows = rows
    if shared then displayRows = partyRows(rows, plan, numbers) end
    local bottom = #rows > 0 and rowY + (#displayRows - 1) * stride or lastY
    local height = math.max(54, bottom + h/2 + 13) + (message and stride or 0)
    if not state then height = 54 end
    ui.Dummy({ w * scale, height * scale })
    local dl = ui.GetWindowDrawList()
    local p = mini.frame(dl, ui.GetColorU32, x, y, scale, ui.GetFontSize(), w, height)
    local inks = shared and singerColours(p, plan)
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
    local function combo(id, preview, a, center, width, fill, accent)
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
        p.line(right - 4, center - tip, right, center + tip, accent or p.gold, 1.5)
        p.line(right, center + tip, right + 4, center - tip, accent or p.gold, 1.5)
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

    local function action(label, left, center, width, enabled, suffix)
        local clicked = button('##brd' .. label .. (suffix or ''), left, center - h/2, width, h)
        local hover = enabled and ui.IsItemHovered()
        p.rect(left, center - h/2, left + width, center + h/2,
            hover and p.ink(.14, .38, .36) or p.ink(.085, .17, .19), 3)
        p.text(left + (width - widthOf(ui, label, scale))/2, enabled and p.pearl or muted, label, center)
        return enabled and clicked
    end
    if book then templateView.toolbar(ui, client, scale, templateY, w, combo, action) end
    if #rows > 0 then
        local mid, at = w/2, dividerY
        local rule = p.ink(.46, .36, .22, .72)
        p.line(14, at, mid - 7, at, rule)
        p.line(mid + 7, at, w - 14, at, rule)
        p.dot(mid, at, 2, p.gold)
    end
    local columns, namesById = {}, {}
    if header then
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
        local count = shared and 2 or 1
        local offset = math.min((page - 1) * 2, #plan.singers - count)
        for n = 1, count do
            local singer = plan.singers[offset + n]
            columns[n] = singer
            local left = 14 + labelWidth + (n - 1) * (columnWidth + 18)
            local stance = singer.active and 'All for One' or 'Support'
            local name, right = namesById[singer.id], left + columnWidth
            p.text(left, inks and inks[singer.id].bright or p.gold, name, center)
            if shared and singer == plan.me then
                p.line(left, center + h/2 - 1, left + widthOf(ui, name, scale), center + h/2 - 1, p.gold, 1.5)
            end
            local live = power and power.singers[singer.id]
            if live then
                local used, limit = slots(client, singer), client.power.limit
                local percent = singer.active and live.scale or potency(used, limit)
                local badge = singer.active and percent .. '%' or used .. '/' .. number(limit)
                local ink = percent >= 100 and p.ink(.40, .90, .60) or
                    percent >= 75 and p.ink(1, .84, .32) or
                    percent >= 50 and p.ink(1, .55, .25) or p.ink(1, .39, .36)
                local x = right - widthOf(ui, badge, scale)
                p.dot(x - 9, center, 3.5, ink)
                p.text(x, ink, badge, center)
                right = x - 22
                button('##bardpower' .. singer.id, left, center - h/2, columnWidth, h)
                if ui.IsItemHovered() then
                    local text = powerTip(client, plan, singer, live, used, name)
                    ui.SetTooltip((text:gsub('%%', '%%%%')))
                end
            end
            local space = right - left - widthOf(ui, name, scale) - 6
            if space < widthOf(ui, stance, scale) then
                stance = singer.active and 'AFO' or 'SUP'
            end
            local width = widthOf(ui, stance, scale)
            if space >= width then
                p.text(right - width, singer.active and p.gold or p.jade, stance, center)
            end
        end
        if shared then
            local separator = 14 + labelWidth + columnWidth + 9
            p.line(separator, dividerY + 6, separator, bottom + h/2, p.ink(.46, .36, .22, .72))
        end
    else
        columns[1] = plan and plan.me or {}
    end

    local function drawParty(group, center)
        local colour = #group.bards == 1 and inks[group.singerId].bright or group.afo and p.gold or p.jade
        p.rect(10, center - h/2, w - 10, center + h/2, group.afo and p.ink(.19,.16,.11) or p.ink(.07,.14,.16), 4)
        p.text(16, colour, 'Party ' .. group.number, center)
        local label = #group.bards > 0 and table.concat(group.bards, '     ') or 'No local Bard'
        if widthOf(ui, label, scale) > w - labelWidth - 36 then
            button('##bardparty' .. group.number, 12, center - h/2, w - 24, h)
            if ui.IsItemHovered() then ui.SetTooltip(table.concat(group.bards, '\n')) end
            label = #group.bards .. ' Bards' .. (group.afo and '  /  All for One' or '')
        end
        p.text(14 + labelWidth, colour, label, center)
        if expanded and group.afo then
            local hint = 'Support in slot 3'
            for _, row in ipairs(group.rows) do
                local pair = group.afo.picks[row.id]
                if selection(client, group.afo, row.id, pair, 1) == 0 or selection(client, group.afo, row.id, pair, 2) == 0 then
                    hint = 'Party only'
                    break
                end
            end
            local x = w - 16 - widthOf(ui, hint, scale)
            if x > 26 + labelWidth + widthOf(ui, label, scale) then p.text(x, p.pearl, hint, center) end
        end
    end
    local function reserved(owner, id, a, center, width)
        local singer, song = owner.singer, byId[owner.family].name
        local middle = a + width / 2
        local ink = inks[singer.id].soft
        p.text(middle - widthOf(ui, song, scale) / 2, ink, song, center)
        button(id .. ':reserved', a, center - h/2, width, h)
        if ui.IsItemHovered() then
            ui.SetTooltip(namesById[singer.id] .. '  /  ' .. song .. '\nClear that pick to free this position.')
        end
    end
    local function drawListener(row, center)
        local badge = badges[row.id]
        if badge.icon then
            local a = 14 + (jobWidth - iconSize) / 2
            local left, right = p.pos(a, center - iconSize/2), p.pos(a + iconSize, center + iconSize/2)
            dl:AddImage(badge.icon, left, right, { 0, 0 }, { 1, 1 }, p.ink(1, 1, 1))
            if ui.IsMouseHoveringRect and ui.IsMouseHoveringRect(left, right, true) then
                ui.SetTooltip(badge.job)
            end
        else
            p.text(14, badge.job and p.gold or muted, badge.job or '?', center)
        end
        p.text(nameX, (shared or row.eligible) and p.pearl or muted, row.name, center)
        if book then
            local item = book.list[book.selected]
            local left = 14 + labelWidth - (warningWidth or 0) - 61
            if action('Apply', left, center, 55, item and row.eligible, row.id) then
                client.applyTemplate(2, row.id, item.rules)
            end
            if ui.IsItemHovered() then
                ui.SetTooltip(not row.eligible and 'Outside your party' or not item and 'Select a template first' or
                    'Apply ' .. item.name .. ' to ' .. row.name .. ' in your column only.')
            end
        end
        local owners
        if expanded then
            local count, overlap
            count, overlap, owners = coverage(client, plan, row.id)
            if count < 3 then
                local left = 14 + labelWidth - warningWidth
                p.text(left + 8, p.ink(1, .72, .29), '!', center)
                button('##bardcoverage' .. row.id, left, center - h/2, warningWidth, h)
                if ui.IsItemHovered() then
                    local hint = overlap and '\nRepeated picks may overlap. Check tiers, stats or elements.' or ''
                    ui.SetTooltip(count .. '/3 songs planned' .. hint)
                end
            end
        end
        for n, singer in ipairs(columns) do
            local left = 14 + labelWidth + (n - 1) * (columnWidth + 18)
            local pair = singer.picks and singer.picks[row.id]
            if client.plan and not plan then
                p.text(left, muted, 'Updating...', center)
            elseif plan and not pair then
                p.text(left, muted, 'Outside party', center)
            else
                local edit = client.preview(2, row.id)
                pair = pair or { edit and edit[3] or row.first, edit and edit[4] or row.second }
                local count = expanded and not singer.active and 3 or 2
                local width = (columnWidth + 8) / (expanded and 3 or 2) - 8
                for slot = 1, count do
                    local selected = plan and selection(client, singer, row.id, pair, slot) or pair[slot]
                    local a = left + (slot - 1) * (width + 8)
                    local id = '##song' .. row.id .. ':' .. slot .. (plan and ':' .. singer.id or '')
                    local owner = owners and owners[slot]
                    if owner and selected == 0 then
                        reserved(owner, id, a, center, width)
                    else
                        combo(id, (byId[selected] or byId[0]).name, a, center, width, function()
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
                        end, inks and inks[singer.id].bright)
                        if owner and owner.conflict then
                            p.dot(a + width - 27, center, 3, p.gold)
                            if ui.IsItemHovered() then ui.SetTooltip('Shared by existing picks. Clear one to free this position.') end
                        end
                    end
                end
                if expanded and singer.active then
                    local a = left + 2 * (width + 8)
                    if owners[3] then
                        reserved(owners[3], '##afo' .. row.id .. ':' .. singer.id, a, center, width)
                    else
                        p.text(a + 5, muted, 'Support', center)
                    end
                end
            end
        end
    end
    for index, row in ipairs(displayRows) do
        local center = rowY + (index - 1) * stride
        if row.number then drawParty(row, center) else drawListener(row, center) end
    end
    if message then p.text(14, (client.error or book.error) and p.ink(1, .52, .41) or p.jade, message, bottom + stride) end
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
