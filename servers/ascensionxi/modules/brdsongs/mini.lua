-- Draw-list geometry follows the same scale as DLAC's other job gauges.
local M = {}

-- The song editor and gauge share the same frame and instrument.
function M.frame(dl, u32, x, y, scale, font, width, height, hovered)
    local function pos(a, b) return { x + a * scale, y + b * scale } end
    local function ink(r, g, b, a) return u32({ r, g, b, a or 1 }) end
    local function rect(a, b, c, d, colour, radius)
        dl:AddRectFilled(pos(a, b), pos(c, d), colour, (radius or 0) * scale)
    end
    local function line(a, b, c, d, colour, w)
        dl:AddLine(pos(a, b), pos(c, d), colour, (w or 1) * scale)
    end
    local function dot(a, b, radius, colour)
        dl:AddCircleFilled(pos(a, b), radius * scale, colour, 16)
    end
    local function text(a, colour, value, center)
        dl:AddText(pos(a, (center or 17) - font / (2 * scale)), colour, value)
    end
    local brass = ink(.72, .52, .26)
    local gold = ink(1, .84, .51)
    local pearl = ink(1, .95, .82)
    local jade = ink(.44, .93, .78)
    local edge = hovered and gold or ink(.47, .37, .22)
    rect(1, 1, width - 1, height - 1, edge, 11)
    rect(2, 2, width - 2, height - 2, ink(.045, .081, .11, .98), 10)
    rect(4, 4, 51, 50, ink(.09, .18, .2), 9)

    -- Five strings between two swept arms and a small gold soundbox.
    for i = -2, 2 do
        line(27 + i * 4, 19, 27 + i * 3, 35, i == 0 and jade or brass)
    end
    line(15, 18, 39, 18, gold, 2)
    for _, sign in ipairs({ -1, 1 }) do
        local function arm(a, b, c, d, colour)
            line(27 + a * sign, b, 27 + c * sign, d, colour, 2.5)
        end
        dot(27 + sign * 9, 12, 2.5, gold)
        arm(9, 12, 14, 14, gold)
        arm(14, 14, 12, 21, gold)
        arm(12, 21, 14, 29, brass)
        arm(14, 29, 10, 36, gold)
        arm(10, 36, 4, 39, gold)
    end
    rect(17, 34, 37, 39, brass, 2)
    rect(20, 40, 34, 42, gold, 1)
    dot(27, 36, 2.5, jade)
    return { pos = pos, rect = rect, line = line, dot = dot, text = text, ink = ink,
        gold = gold, brass = brass, jade = jade, pearl = pearl }
end

local spenders = {
    [3] = { 'Cadenza', 'Cadenza   Next staff WS +20%. Closing a chain refunds 20.' },
    [4] = { 'Accel.', 'Accelerando   Double Attack +15%, Store TP +15.' },
    [5] = { 'Finale', 'Grand Finale   Double Attack +20%, WS damage +25%.' },
}

function M.hint(state, detail)
    local legacy = state.cap == 100
    local percent = legacy and state.momentum / 2 or math.min(state.momentum, 100) / 10
    local bonus = string.format('%.1f', percent):gsub('%.0$', '')
    local hint = 'All for One   +' .. bonus .. '% song power'
    if not legacy then
        hint = hint .. '\nFull power at 100. Reserve ' .. math.max(0, state.momentum - 100) .. '/50.' ..
            '\nDamaging staff WS refresh nearby party songs.'
    end
    local active = detail and spenders[detail.playing]
    if active then hint = hint .. '\n' .. active[2] end
    return hint .. '\nSong or kill +5    Ally WS +3    Chain or burst +10\nLoses 1 every 3s.'
end

-- The game font stays fixed while the gauge scales. Reserve the longest
-- timer and count together so the hit area never jumps during a fight.
function M.size(scale, font, compact, measure)
    local function width(s)
        local v = measure(s)
        return type(v) == 'table' and (v[1] or v.x) or v
    end
    local h = compact and math.max(30 * scale, font * 1.5 + 3 * scale) or math.max(54 * scale, font * 2.2)
    local title = math.max(width('Accel. 20s'), width('Finale 30s'), width('Cadenza'))
    local count = width(compact and '150' or '150/150')
    local content = math.max(title + count + 6 * scale, width('Symphony  6/6'), width('Battle Hymn'))
    return math.max((compact and 132 or 250) * scale, 91 * h / 54 + content), h, count
end

function M.panel(dl, u32, x, y, width, height, font, state, detail, hovered, failed, compact, countWidth)
    local scale = height / 54
    local w = width / scale
    local p = M.frame(dl, u32, x, y, scale, font, w, 54, hovered)
    local rect, line, dot, text, ink = p.rect, p.line, p.dot, p.text, p.ink
    local brass, gold, jade, pearl = p.brass, p.gold, p.jade, p.pearl
    local right = w - 31
    local span = right - 60

    if state and state.active then
        local n, cap = state.momentum, state.cap or 150
        local full = 60 + span * 100 / cap
        local active = detail and spenders[detail.playing]
        local title = active and active[1] or 'Momentum'
        if active and detail.phrase > 0 then title = title .. ' ' .. detail.phrase .. 's' end
        local count = string.format('%d/%d', n, cap)
        local colour = n >= 100 and gold or jade
        if compact and not active then
            text(60, colour, count, 22)
        else
            local center = compact and 22 or 17
            text(60, active and gold or pearl, title, center)
            text(right - countWidth / scale, colour, compact and tostring(n) or count, center)
        end
        local top, bottom = compact and 40 or 32, compact and 47 or 42
        rect(60, top, right, bottom, ink(.14, .24, .26), 3)
        if cap > 100 then rect(full, top, right, bottom, ink(.27, .21, .14), 2) end
        if n > 0 then
            local tip = 60 + span * n / cap
            rect(60, top, math.min(full, tip), bottom, ink(.13, .66, .55), 2)
            rect(60, top, math.min(full, tip), top + 3, jade, 1)
            if n > 100 then
                rect(full, top, tip, bottom, brass, 2)
                rect(full, top, tip, top + 3, gold, 1)
            end
            line(tip, top - 1, tip, bottom + 1, pearl, 1.5)
        end
        for i = 25, cap - 1, 25 do
            local tick = 60 + span * i / cap
            line(tick, top, tick, bottom, ink(.04, .1, .11, .7))
        end
        if cap > 100 then line(full, top - 2, full, bottom + 2, gold, 1.5) end
    else
        local playing = detail and detail.playing
        local title = not state and 'Bard' or playing == 1 and 'Battle Hymn'
            or playing == 2 and ('Symphony  ' .. detail.phrase .. '/6') or 'Support'
        text(60, pearl, title, compact and 22 or 17)
        if not compact then
            for i = 0, 4 do line(60, 30 + 3*i, right, 30 + 3*i, ink(.24, .34, .35)) end
        end
        for i, h in ipairs({ 39, 35, 38, 33, 36, 31 }) do
            local a = 60 + (i - .5) * span / 6
            local colour = playing == 2 and detail.phrase == i and gold or jade
            dot(a, compact and 44 or h, 2.6, colour)
            if not compact then line(a + 2, h, a + 2, h - 7, colour, 1.4) end
        end
    end
    local arrow = failed and ink(1, .42, .33) or hovered and pearl or gold
    line(w - 19, 22, w - 14, 27, arrow, 2)
    line(w - 14, 27, w - 19, 32, arrow, 2)
end

return M
