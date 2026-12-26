-- AscensionXI Bard slot 4. Payloads match the server's bard_wire.lua (version 2).
-- Commands: 0 subscribe, 1 stance, 2 assignments, 3 unsubscribe,
-- 4 always-overwrite families (target = family mask, bit = family - 195).
-- Only after a detail push: 5 selects nearest (first=0), I (1) or II (2).
local w = { REQUEST = 0xD4, STATE = 0xDC, VERSION = 2, MASK_BASE = 195, STRENGTH_ROWS = 8 }
-- Keep the optional action snapshot separate. A full roster already
-- needs almost the entire packet. Version 2 replies stay byte-identical.
w.DETAIL = 0x42
w.PLAN = 0x44
w.POWER = 0x45
-- Command 6 reads the songbook (row zero) or changes one choice.
-- Match the server's bard_melodies.lua v1 row order.
w.songbook = {
    'Default', 'Ballad', 'Minuet', 'Madrigal', 'March', 'Carol', 'Dirge', 'Elegy',
    'Etude', 'Finale', 'Hymnus', 'Lullaby', 'Mambo', 'Mazurka', 'Minne', 'Paeon',
    'Prelude', 'Requiem', 'Sirvente', 'Threnody', 'Virelai', 'Interludes',
    'Battle Hymn', 'Symphony of Life',
}

-- Keep the original recording IDs for saved choices and older clients.
function w.validTake(id)
    return id == 0 or id == 1 or id == 6 or id == 7
end

function w.decodeMelodies(s)
    local count = #w.songbook
    if type(s) ~= 'string' or #s ~= count + 3 + (-(count + 3)) % 4 or
        s:byte(1) ~= 0x43 or s:byte(2) ~= 1 or s:byte(3) ~= count or
        s:sub(4 + count):find('[^%z]') then return nil end
    local choices = {}
    for i = 1, count do
        local take = s:byte(3 + i)
        if not w.validTake(take) then return nil end
        choices[i] = take
    end
    return choices
end
local function u16(n) return string.char(n % 256, math.floor(n / 256) % 256) end
local function read16(s, p) return s:byte(p) + s:byte(p + 1) * 256 end

function w.request(seq, command, target, first, second, family)
    target, first, second = target or 0, first or 0, second or 0
    -- Request the extended songbook. A zero here selects the legacy 22 rows.
    if command == 6 then second = #w.songbook end
    local s = string.rep('\0', 4) .. string.char(w.REQUEST, seq, 0, 0, w.VERSION, command) ..
        u16(target % 65536) .. u16(math.floor(target / 65536))
    if command == 10 then
        -- Scope, count, listener ID and a four-byte record per job/stance.
        local rules, parts = second, {}
        for _, role in ipairs(require('dlac\\servers\\ascensionxi\\modules\\brdsongs\\templates').roles) do
            local row = rules[role.key]
            if row then parts[#parts + 1] = string.char(role.key, row[1], row[2], row[3]) end
        end
        s = s:sub(1, 10) .. string.char(first, #parts) .. s:sub(11) .. table.concat(parts)
    elseif command == 8 then
        s = s .. u16(first) .. u16(math.floor(first / 65536)) .. string.char(second, family)
    else
        s = s .. u16(first) .. u16(second) .. '\0\0'
    end
    return { s:byte(1, #s) }
end

local valid = {}
for _, family in ipairs(require('dlac\\servers\\ascensionxi\\modules\\brdsongs\\families')) do
    valid[family.id] = true
end

-- Power and third picks share the same roster. A listener without a
-- column has only an ID and flag 4. A full grid fits in 493 bytes.
function w.decodePower(s)
    if type(s) ~= 'string' or #s < 7 or s:byte(1) ~= w.POWER or s:byte(2) ~= 2 then return end
    local limit, count, pool = s:byte(5, 7)
    if limit < 1 or limit > 36 or count < 1 or count > 18 then return end
    local power = { revision = read16(s, 3), base = limit, pool = pool, supports = 0, donors = 0,
        singers = {}, ids = {} }
    local pos, seen = 8, {}
    for i = 1, count do
        if #s < pos + 4 then return end
        local id = read16(s, pos) + read16(s, pos + 2) * 65536
        local flags = s:byte(pos + 4)
        if id == 0 or seen[id] or flags > 4 then return end
        power.ids[i], seen[id], pos = id, true, pos + 5
        if flags ~= 4 then
            if #s < pos + 3 then return end
            local scale, weakest = s:byte(pos, pos + 1)
            local used = read16(s, pos + 2) / 100
            if scale < 100 or scale > 110 or (weakest > 100 and weakest ~= 255) or used > 54 then return end
            local active = flags % 2 == 1
            power.singers[id] = { active = active, always = flags >= 2, scale = scale,
                weakest = weakest ~= 255 and weakest or nil, used = used }
            if active then power.donors = power.donors + 1 else power.supports = power.supports + 1 end
            pos = pos + 4
        end
    end
    local bards = power.supports + power.donors
    if bards == 0 or (pool > 0 and (power.supports == 0 or power.donors == 0 or pool % power.donors ~= 0)) then return end
    power.limit = limit + pool / math.max(1, power.supports)
    if bards >= 3 then
        for _, id in ipairs(power.ids) do
            local singer = power.singers[id]
            if singer and not singer.active then
                singer.third = {}
                for _, target in ipairs(power.ids) do
                    local family = s:byte(pos)
                    if not valid[family] then return end
                    singer.third[target], pos = family, pos + 1
                end
            end
        end
    end
    if #s - pos + 1 ~= (1 - pos) % 4 or s:sub(pos):find('[^%z]') then return end
    return power
end

-- Each listener has a full ID and a role. Each singer follows in that
-- same order, with two five-bit family codes per listener (31/31 blocked).
function w.decodePlan(s)
    if type(s) ~= 'string' or #s < 5 or s:byte(1) ~= w.PLAN or s:byte(2) ~= 1 then return end
    local count = s:byte(5)
    if count < 1 or count > 18 or #s < 5 + count * 5 then return end
    local plan = { revision = read16(s, 3), ids = {}, singers = {} }
    local seen, pos = {}, 6
    for i = 1, count do
        local id, role = read16(s, pos) + read16(s, pos + 2) * 65536, s:byte(pos + 4)
        if id == 0 or seen[id] or role > 4 then return end
        plan.ids[i], seen[id], pos = id, true, pos + 5
        if role > 0 then
            local singer = { id = id, active = role % 2 == 0, picks = {} }
            plan.singers[#plan.singers + 1] = singer
            if role > 2 then
                if plan.me then return end
                plan.me = singer
            end
        end
    end
    local length = pos - 1 + math.ceil(count * #plan.singers * 10 / 8)
    if not plan.me or #s ~= length + (-length) % 4 or s:sub(length + 1):find('[^%z]') then return end
    local buffer, bits = 0, 0
    for _, singer in ipairs(plan.singers) do
        for _, id in ipairs(plan.ids) do
            while bits < 10 do
                buffer, bits, pos = buffer + s:byte(pos) * 2 ^ bits, bits + 8, pos + 1
            end
            local pair = buffer % 1024
            buffer, bits = math.floor(buffer / 1024), bits - 10
            if pair ~= 1023 then
                local a, b = pair % 32, math.floor(pair / 32)
                a, b = a == 0 and 0 or a + 194, b == 0 and 0 or b + 194
                if not valid[a] or not valid[b] then return end
                singer.picks[id] = { a, b }
            end
        end
    end
    if buffer ~= 0 then return end
    return plan
end

-- This frame's payload. Ashita's packet buffer runs past the packet, so only
-- the size in the header (in 4-byte units, bits 9-15) belongs to it.
function w.payload(data)
    if type(data) ~= 'string' or #data < 8 then return nil end
    local size = math.floor(read16(data, 1) / 512) * 4
    if size < 8 or size > #data then return nil end
    return data:sub(9, size)
end

function w.has(mask, family)
    return math.floor(mask / 2 ^ (family - w.MASK_BASE)) % 2 == 1
end

function w.toggle(mask, family)
    local bit = 2 ^ (family - w.MASK_BASE)
    return w.has(mask, family) and mask - bit or mask + bit
end

-- Header: version, stance, momentum, cap, revision u16, rows u8, strength
-- rows u8, always-overwrite mask u32. Rows: ID u32, two families u16,
-- eligible u8, name length u8, name. Strength: family u16, percent u8, people u8.
function w.decode(s)
    if type(s) ~= 'string' or #s < 12 or s:byte(1) ~= w.VERSION or s:byte(2) > 1 or
        s:byte(7) > 18 or s:byte(8) > w.STRENGTH_ROWS then return nil end
    local momentum, cap = s:byte(3, 4)
    if (cap ~= 100 and cap ~= 150) or momentum > cap then return nil end
    local state = { active = s:byte(2) == 1, momentum = momentum, cap = cap, revision = read16(s, 5), rows = {},
        always = read16(s, 9) + read16(s, 11) * 65536, strength = {} }
    local offset, ids = 13, {}
    for _ = 1, s:byte(7) do
        if #s < offset + 9 then return nil end
        local id = read16(s, offset) + read16(s, offset + 2) * 65536
        local length = s:byte(offset + 9)
        if id == 0 or ids[id] or length < 1 or length > 15 or #s < offset + 9 + length or
            s:byte(offset + 8) > 1 then return nil end
        ids[id] = true
        state.rows[#state.rows + 1] = { id = id, first = read16(s, offset + 4),
            second = read16(s, offset + 6), eligible = s:byte(offset + 8) == 1,
            name = s:sub(offset + 10, offset + 9 + length) }
        offset = offset + 10 + length
    end
    for _ = 1, s:byte(8) do
        if #s < offset + 3 or s:byte(offset + 2) > 100 then return nil end
        state.strength[#state.strength + 1] = { family = read16(s, offset), percent = s:byte(offset + 2),
            people = s:byte(offset + 3) }
        offset = offset + 4
    end
    -- Native packets pad their final payload to a four-byte boundary.
    if #s - offset + 1 > 3 or s:sub(offset):find('[^%z]') then return nil end
    return state
end

-- Detail push or command 5 reply. See docs/design/ascensionxi-bard.md for field order.
function w.decodeDetail(s)
    if type(s) ~= 'string' or #s < 30 or s:byte(1) ~= w.DETAIL or s:byte(2) ~= 1 then return nil end
    local mask, playing, phrase, focus = s:byte(5, 8)
    -- An Interlude and an All for One ability never occupy this byte together.
    local limit = ({ [0] = 0, 0, 6, 0, 20, 30 })[playing]
    if not limit or phrase > limit or (playing >= 4 and phrase == 0) or focus > 2 then return nil end
    local detail = { revision = read16(s, 3), mask = mask, playing = playing,
        phrase = phrase, focus = focus, recasts = {}, notes = {} }
    for i = 1, 8 do detail.recasts[i] = read16(s, 9 + 2 * (i - 1)) end
    local p = 25
    for i = 1, 2 do
        if #s < p + 2 then return nil end
        local count, length = read16(s, p), s:byte(p + 2)
        p = p + 3
        if length > 31 or #s < p + length - 1 then return nil end
        local name = s:sub(p, p + length - 1)
        if name:find('%c') or (length == 0 and (count > 0 or focus == i)) then return nil end
        detail.notes[i] = { name = name, count = count }
        p = p + length
    end
    if #s - p + 1 > 3 or s:sub(p):find('[^%z]') then return nil end
    return detail
end

function w.newer(a, b) return b == nil or (a - b) % 65536 < 32768 end
return w
