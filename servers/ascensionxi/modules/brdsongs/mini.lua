-- Draw-list geometry follows the same scale as DLAC's other job gauges.
local M = { width = 250, height = 54 }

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

function M.panel(dl, u32, x, y, scale, font, state, detail, hovered, failed)
    local p = M.frame(dl, u32, x, y, scale, font, M.width, M.height, hovered)
    local rect, line, dot, text, ink = p.rect, p.line, p.dot, p.text, p.ink
    local brass, gold, jade, pearl = p.brass, p.gold, p.jade, p.pearl

    if state and state.active then
        local n, cap = state.momentum, state.cap or 150
        local full = 60 + 159 * 100 / cap
        local active = detail and spenders[detail.playing]
        local title = active and active[1] or 'Momentum'
        if active and detail.phrase > 0 then title = title .. ' ' .. detail.phrase .. 's' end
        text(60, active and gold or pearl, title)
        text(147, n >= 100 and gold or jade, string.format('%3d/%d', n, cap))
        rect(60, 32, 219, 42, ink(.14, .24, .26), 3)
        if cap > 100 then rect(full, 32, 219, 42, ink(.27, .21, .14), 2) end
        if n > 0 then
            local tip = 60 + 159 * n / cap
            rect(60, 32, math.min(full, tip), 42, ink(.13, .66, .55), 2)
            rect(60, 32, math.min(full, tip), 35, jade, 1)
            if n > 100 then
                rect(full, 32, tip, 42, brass, 2)
                rect(full, 32, tip, 35, gold, 1)
            end
            line(tip, 31, tip, 43, pearl, 1.5)
        end
        for i = 25, cap - 1, 25 do
            local tick = 60 + 159 * i / cap
            line(tick, 32, tick, 42, ink(.04, .1, .11, .7))
        end
        if cap > 100 then line(full, 30, full, 44, gold, 1.5) end
    else
        local playing = detail and detail.playing
        local title = not state and 'Bard' or playing == 1 and 'Battle Hymn'
            or playing == 2 and ('Symphony  ' .. detail.phrase .. '/6') or 'Support'
        text(60, pearl, title)
        for i = 0, 4 do line(60, 30 + 3*i, 219, 30 + 3*i, ink(.24, .34, .35)) end
        for i, h in ipairs({ 39, 35, 38, 33, 36, 31 }) do
            local a = 71 + (i - 1) * 27
            local colour = playing == 2 and detail.phrase == i and gold or jade
            dot(a, h, 2.6, colour)
            line(a + 2, h, a + 2, h - 7, colour, 1.4)
        end
    end
    local arrow = failed and ink(1, .42, .33) or hovered and pearl or gold
    line(231, 22, 236, 27, arrow, 2)
    line(236, 27, 231, 32, arrow, 2)
end

return M
