-- A private copy of the editor's inputs. The example singers have no
-- connection to the current roster, saved assignments or send queue.
local wire = require('dlac\\servers\\ascensionxi\\modules\\brdsongs\\wire')
local M = {}
local names = {
    'Aria', 'Rowan', 'Kestrel', 'Bryn', 'Mira', 'Solenne',
    'Lyra', 'Finn', 'Aspen', 'Galen', 'Iris', 'Elara',
    'Cadence', 'Reed', 'Rook', 'Cora', 'Sylvie', 'Orion',
}
local jobs = { 10, 7, 1, 12, 3, 5, 10, 2, 6, 8, 4, 20, 10, 13, 14, 11, 3, 15 }
local minuet, madrigal, march, ballad, etude, minne = 198, 199, 214, 196, 215, 197
local scenes = { party = true, alliance = true, gap = true, power = true, afo = true, loop = true }

function M.make(scene, now)
    if scene ~= '' and not scenes[scene] then return end
    local party = scene == 'party'
    local twoLocal = scene == 'afo' or scene == ''
    local pool = party and 0 or twoLocal and 12 or 6
    local plan = { ids = {}, singers = {} }
    local power = { ids = plan.ids, singers = {}, base = 18, pool = pool,
        supports = twoLocal and 1 or 2, donors = pool / 6 }
    power.limit = power.base + pool / power.supports
    local function singer(id, active)
        local column = { id = id, active = active, picks = {} }
        plan.singers[#plan.singers + 1] = column
        power.singers[id] = { active = active, scale = active and 110 or 100,
            third = not party and not active and {} or nil }
        return column
    end
    local aria = singer(1, false)
    local lyra = singer(party and 2 or 7, twoLocal)
    local cadence = not party and singer(13, true)
    plan.me = scene == '' and lyra or aria
    local state = { rows = {}, always = 0, active = plan.me.active, momentum = 125, cap = 150 }
    local function assign(column, id, first, second, third)
        column.picks[id] = { first or 0, second or 0 }
        local extra = power.singers[column.id].third
        if extra then extra[id] = third or 0 end
    end
    for id = 1, party and 6 or 18 do
        local seat = (id - 1) % 6 + 1
        local a, b, c = minuet, seat <= 2 and minuet or madrigal, march
        if seat >= 5 then a, b, c = ballad, ballad, etude end
        plan.ids[id] = id
        state.rows[id] = { id = id, name = party and id == 2 and 'Lyra' or names[id],
            job = party and id == 2 and 10 or jobs[id], party = math.ceil(id / 6), eligible = true }
        if party then
            assign(aria, id, a, b)
            assign(lyra, id, c, minne)
        elseif twoLocal then
            assign(aria, id, id <= 6 and a, id <= 6 and b, c)
            if id > 6 then assign(id <= 12 and lyra or cadence, id, a, b) end
        elseif id <= 6 then
            local move = scene == 'power'
            assign(aria, id, a, b, move and c)
            assign(lyra, id, 0, 0, not move and c)
        elseif id <= 12 then
            -- Move a Madrigal so each double Minuet stays with one singer.
            local move = scene == 'power' and seat == 3
            assign(aria, id, 0, move and b, c)
            assign(lyra, id, a, not move and b)
        else
            assign(aria, id, 0, 0, id <= 15 and c)
            assign(lyra, id, 0, 0, id > 15 and c)
            assign(cadence, id, a, b)
        end
    end
    local demo = { state = state, plan = plan, power = power, page = 1, ready = true,
        detail = state.active and { playing = 4, phrase = 12 } or nil, melodies = { 7 } }
    for i = 2, #wire.songbook do demo.melodies[i] = 0 end
    if scene == 'gap' then power.singers[7].third[1] = 0 end
    if scene == 'loop' then
        -- Show the missing song, the over-budget pick, then its correction.
        function demo.advance(time)
            local t = (time - now) % 12
            power.singers[1].third[1] = t >= 3 and t < 6 and march or 0
            power.singers[7].third[1] = t >= 7 and march or 0
        end
        demo.advance(now)
    end
    function demo.preview() end
    function demo.enqueue(command, target, first, slot, family)
        demo.advance = nil
        if command == 8 then
            for _, column in ipairs(plan.singers) do
                if column.id == first and column.picks[target] then
                    if slot == 3 then
                        power.singers[first].third[target] = family
                    else
                        column.picks[target][slot] = family
                    end
                end
            end
        elseif command == 4 then
            state.always = target
            power.singers[plan.me.id].always = target ~= 0
        elseif command == 6 then
            demo.melodies[target] = first
        end
    end
    return demo
end

return M
