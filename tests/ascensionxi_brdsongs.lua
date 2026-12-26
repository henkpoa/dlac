table.insert(package.searchers or package.loaders, 1, function(name)
    local rel = name:match('^dlac\\(.+)$')
    if rel then return loadfile((rel:gsub('\\', '/')) .. '.lua') end
end)
local base = 'dlac\\servers\\ascensionxi\\modules\\brdsongs\\'
local wire, client = require(base .. 'wire'), require(base .. 'client')
-- Version 2: one row (Bard), no strength rows, no always-overwrite families.
local function state(revision)
    return string.char(2, 1, 50, 100, revision or 1, 0, 1, 0, 0, 0, 0, 0,
        123, 0, 0, 0, 198, 0, 0, 0, 1, 4) .. 'Bard'
end
local function hex(text)
    return (text:gsub('(%x%x) ?', function(h) return string.char(tonumber(h, 16)) end))
end
-- A 0x1E0 frame the way Ashita hands it over: the header carries the padded
-- size, and the buffer runs on past the packet with bytes that are not ours.
local function frame(op, seq, body)
    local s = string.char(op, seq, 0, 0) .. body
    s = s .. string.rep('\0', (4 - (4 + #s) % 4) % 4)
    local header = 0x1E0 + (4 + #s) / 4 * 512
    return string.char(header % 256, math.floor(header / 256), 0x12, 0x34) .. s .. 'ASHITA BUFFER TAIL'
end
local function packet(op, seq, revision)
    return frame(op, seq, state(revision))
end
local request = wire.request(3, 2, 0x12345678, 198, 199)
assert(#request == 20 and request[9] == 2 and request[11] == 0x78 and request[14] == 0x12)
-- The always-overwrite list: bit = family - 195 (Hymnus 218, Mazurka 219).
local always = wire.toggle(wire.toggle(0, 218), 219)
assert(always == 2 ^ 23 + 2 ^ 24 and wire.has(always, 218) and not wire.has(always, 198))
assert(wire.toggle(always, 218) == 2 ^ 24)
local alwaysRequest = wire.request(4, 4, always)
assert(alwaysRequest[10] == 4 and alwaysRequest[13] == 0x80 and alwaysRequest[14] == 0x01)
local decoded = wire.decode(state())
assert(decoded.active and decoded.momentum == 50 and decoded.rows[1].name == 'Bard')
assert(wire.decode(state() .. '\0\0').rows[1].id == 123)
assert(not wire.decode(state():sub(1, -2)))
assert(not wire.decode(state() .. '\1'))
assert(not wire.decode(state() .. '\0\0\0\0'))
assert(wire.newer(0, 65535) and not wire.newer(65535, 0))
assert(wire.payload(packet(wire.STATE, 0, 1)) == state(1) .. '\0\0', 'payload ends at the header size')
assert(not wire.payload(string.rep('\0', 4) .. string.char(wire.STATE, 0, 0, 0) .. state()), 'a zero size is no frame')
-- A state the server sent in xi_test (a party member on Minuet twice, Hymnus and
-- Mazurka always overwrite), as the packet carries it.
local served = hex('02 00 00 64 00 00 02 03 00 00 80 01 00 2d 31 01 00 00 00 00 01 09 54 32 30 30 30 30 30 30 30 01 2d 31 01 c6 00 c6 00 01 09 54 32 30 30 30 30 30 30 31 c6 00 64 01 da 00 64 02 db 00 64 02')
local live = wire.decode(wire.payload(frame(wire.STATE, 0, served)))
assert(live, 'a real server state decodes')
assert(not live.active and live.always == 2 ^ 23 + 2 ^ 24 and #live.rows == 2
    and live.rows[2].first == 198 and live.rows[2].second == 198 and #live.strength == 3
    and live.strength[1].family == 198 and live.strength[1].people == 1
    and live.strength[2].family == 218 and live.strength[2].percent == 100, 'its fields decode')
assert(not wire.decode(served:sub(1, -2)), 'a cut strength row is refused')
local now, sent, abandoned, replies, pushes = 0, 0, 0, 0, 0
client._clock = function() return now end
client._send = function() sent = sent + 1 return true end
client._abandon = function() abandoned = abandoned + 1 end
client._received = function() replies = replies + 1 end
client._notePush = function() pushes = pushes + 1 end
client.reset()
client.pump(true)
assert(sent == 0)
now = 2
client.pump(true)
assert(sent == 1)
local seq = client.pending.seq
client.receive(packet(wire.REQUEST, seq + 1, 1))
assert(client.pending)
client.receive(packet(wire.REQUEST, seq, 1))
assert(client.ready and client.state.momentum == 50 and not client.pending)
client.receive(packet(wire.STATE, 0, 2))
client.receive(packet(wire.STATE, 0, 1))
assert(client.state.revision == 2 and pushes == 2)
client.enqueue(2, 123, 198, 199)
client.pump(true)
assert(sent == 2)
for _ = 1, 3 do now = now + 3 client.pump(true) end
assert(not client.ready and not client.pending and abandoned == 1)
client.pump(false)
assert(client.state == nil)
-- A state it cannot read waits 5 s before asking again, not one reply.
client.reset()
now = now + 10
client.pump(true)
local bad = client.pending.seq
client.receive(frame(wire.REQUEST, bad, 'bad'))
assert(client.error == 'Invalid Bard state.' and not client.pending)
local before = sent
now = now + 4
client.pump(true)
assert(sent == before, 'asked again within 5 s of an unreadable state')
now = now + 2
client.pump(true)
assert(sent == before + 1, 'did not ask again after 5 s')
client.reset()
local transport = require('dlac\\servers\\ascensionxi\\transport')
assert(transport.producerOf(0xD4) == 'bard songs')
assert(transport.producerOf(0xDC) == 'bard songs')
print('Bard codec, shared-channel ownership, retries and stale-state checks passed')

local handlers, grey, combos, ended, title = {}, 0, 0, 0, nil
local texts, checkboxes, dots, selectables = {}, 0, 0, 0
local pushedColours, pushedVars, failBody = 0, 0, false
local clicked, released, current, pick = false, false
local previews, tips, inks, mirrors = {}, {}, {}, {}
-- uistyle builds its theme from these ids, so the stub binding needs a few.
ImGuiCol_Text, ImGuiCol_WindowBg, ImGuiCol_Button = 0, 2, 21
ashita = { events = { register = function(_, name, callback) handlers[name] = callback end } }
AshitaCore = { GetMemoryManager = function()
    return { GetPlayer = function() return { GetMainJob = function() return 10 end } end }
end }
ImGuiStyleVar_FrameRounding, ImGuiStyleVar_FramePadding, ImGuiStyleVar_PopupRounding = 12, 11, 9
ImGuiComboFlags_NoArrowButton = 32
package.loaded.imgui = {
    PushStyleVar = function() pushedVars = pushedVars + 1 end,
    PopStyleVar = function(n) pushedVars = pushedVars - n end,
    CalcTextSize = function(s) return { #s * 8, 14 } end,
    GetFrameHeight = function() return 22 end, SetCursorScreenPos = function() end,
    InvisibleButton = function() return false end,
    Begin = function(name) title = name return true end,
    End = function() ended = ended + 1 end,
    PushStyleColor = function() pushedColours = pushedColours + 1 end,
    PopStyleColor = function(n) pushedColours = pushedColours - (n or 1) end,
    TextUnformatted = function(text) assert(not text:lower():find('saving')) end,
    TextColored = function(colour, text)
        assert(not text:lower():find('saving'))
        texts[#texts + 1] = text
    end,
    IsItemHovered = function() return true end,
    IsMouseClicked = function() return clicked end,
    IsMouseReleased = function() return released end,
    IsMouseDragging = function() return false end,
    SetTooltip = function(s) tips[#tips + 1] = string.format(s) end,
    Checkbox = function() checkboxes = checkboxes + 1 return false end,
    GetCursorScreenPos = function() return 0, 0 end,
    GetFontSize = function() return 14 end,
    GetWindowDrawList = function() return { AddCircleFilled = function() dots = dots + 1 end,
        AddLine = function() end, AddRectFilled = function() end, AddText = function(_, _, colour, text)
            if failBody then error('draw failed') end
            if text == 'Alliance' and colour[1] == .52 then grey = grey + 1 end
            inks[text] = colour
            if colour[4] == .76 then
                mirrors[text] = mirrors[text] or {}
                mirrors[text][colour[1]] = colour
            end
            texts[#texts + 1] = text
        end } end,
    GetColorU32 = function(c) return c end,
    Dummy = function() end,
    ProgressBar = function() end,
    Button = function() return false end,
    Separator = function() end,
    SameLine = function() end,
    SetNextItemWidth = function() end,
    BeginCombo = function(id, preview, flag)
        assert(flag == 32 and not preview:lower():find('saving'))
        current, previews[id] = id, preview
        combos = combos + 1
        return true
    end,
    EndCombo = function() end,
    Selectable = function(song)
        selectables = selectables + 1
        return pick and pick[1] == current and pick[2] == song
    end,
}
local helper = require(base .. 'init')
client.state, client.ready, client.pending, client.queue = decoded, true, nil, {}
client.state.rows[2] = { id = 456, name = 'Alliance', first = 198, second = 0, eligible = false }
local pushes = 0
local stubPush = package.loaded.imgui.PushStyleColor
clicked = true
helper._render()
clicked, released = false, true
helper._render()
released = false
assert(combos == 0 and ended == 2 and dots > 0 and pushedColours == 0, 'compact lyre and balanced theme')
ended = 0
package.loaded.imgui.PushStyleColor = function(...) pushes = pushes + 1 return stubPush(...) end
helper._render()
local families = require(base .. 'families')
assert(grey == 1 and combos == 5 and ended == 1, 'grey alliance rows must still offer two selectors')
assert(selectables == 4 * #families, 'each picker offers every song, the other slot\'s included')
assert(checkboxes == #families - 1, 'the always-overwrite list offers every song')
assert(title == 'dlac -- Bard Songs##dlac_bard', 'the window follows dlac naming')
assert(pushes > 3 and pushedColours == 0 and pushedVars == 0, 'the window draws inside the dlac theme and pops all of it')
failBody = true
helper._render()
failBody = false
assert(ended == 2 and pushedColours == 0 and pushedVars == 0 and texts[#texts]:find('draw failed'), 'a failing draw still ends the window and pops the theme')
-- Edit both slots while the first packet is in flight. All five combos
-- must remain visible, including the unrelated second party member.
local a, b = '##song123:1', '##song123:2'
pick = { a, 'Madrigal' }
helper._render()
assert(client.queue[1][3] == 199)
client._send = function() return true end
client._clock = function() return 1000 end
client.pump(true)
assert(client.pending and client.pending.command == 2)
pick = { b, 'Ballad' }
helper._render()
pick, combos = nil, 0
helper._render()
assert(combos == 5 and previews[a] == 'Madrigal' and previews[b] == 'Ballad')
assert(client.queue[1][3] == 199 and client.queue[1][4] ~= 0)
local refused = string.char(0, 0, 0, 0, wire.REQUEST, client.pending.seq, 2, 0)
client.receive(refused)
assert(not client.pending and #client.queue == 0 and client.error:find('refused'))
helper._render()
assert(previews[a] == 'Minuet' and previews[b] == 'None', 'failed edit restores server values')
client.error = nil
-- Server bard_wire.plan output. Support singer 123 covers both listeners,
-- All for One singer 456 covers only the second.
local two = hex('44 01 01 00 02 7b 00 00 00 03 c8 01 00 00 02 a4 00 fa bf 10')
local three = hex('44 01 02 00 03 7b 00 00 00 03 c8 01 00 00 02 15 03 00 00 01 a4 00 0a c0 ff 42 fc 4f 0a a0 00 00')
assert(not wire.decodePlan(two:sub(1, -2)))
assert(not wire.decodePlan(two:sub(1, 10) .. two:sub(6, 9) .. two:sub(15)), 'duplicate ID')
assert(not wire.decodePlan(two:sub(1, 14) .. string.char(4) .. two:sub(16)), 'two own columns')
assert(not wire.decodePlan(two:sub(1, 15) .. string.char(31) .. two:sub(17)), 'invalid family')
client.receive(frame(wire.STATE, 0, two))
assert(client.plan.me.id == 123 and client.plan.singers[2].active)
assert(not client.plan.singers[2].picks[123] and client.plan.me.picks[456][2] == 214)
local mine, theirs = '##song456:1:123', '##song456:1:456'
combos, texts, previews, pick = 0, {}, {}, { theirs, 'March' }
helper._render()
assert(combos == 7 and previews[mine] == 'None' and previews[theirs] == 'Ballad')
assert(not previews['##song123:1:456'] and table.concat(texts):find('Outside party'))
assert(table.concat(texts):find('Support') and table.concat(texts):find('All for One'))
assert(client.preview(8, 456, 456, 1)[5] == 214)
client.after = 0
client.pump(true)
local bytes = client.pending.packet
assert(bytes[10] == 8 and bytes[11] == 200 and bytes[12] == 1 and bytes[15] == 200 and
    bytes[16] == 1 and bytes[19] == 1 and bytes[20] == 214)
pick = { mine, 'Minuet' }
helper._render()
pick = { '##song456:2:456', 'Madrigal' }
helper._render()
pick = nil
helper._render()
assert(#client.queue == 2 and previews[mine] == 'Minuet' and previews[theirs] == 'March'
    and previews['##song456:2:456'] == 'Madrigal', 'independent singer and slot previews')
client.receive(frame(wire.REQUEST, client.pending.seq, three))
client.receive(frame(wire.STATE, 0, two))
assert(client.plan.revision == 2 and #client.plan.singers == 3)
-- Another planner wins a position while this client has a second row to send.
client.pump(true)
assert(client.pending.command == 8 and client.pending.request[3] == 123)
client.receive(string.char(0, 0, 0, 0, wire.REQUEST, client.pending.seq, 2, 0))
client.pump(true)
assert(client.pending and client.pending.command == 9 and not client.error,
    'refresh a refused shared position immediately without the five-second penalty')
client.receive(frame(wire.REQUEST, client.pending.seq, served))
client.pump(true)
assert(client.pending.command == 8 and client.pending.request[3] == 456 and client.pending.request[4] == 2,
    'keep the unrelated edit after refreshing')
client.receive(frame(wire.REQUEST, client.pending.seq, three))
combos = 0
helper._render()
assert(combos == 1, 'no stale selectors while the matching roster is in transit')
client.state.rows[3] = { id = 789, name = 'Third', eligible = true, first = 0, second = 0 }
package.loaded.imgui.InvisibleButton = function(id) return id == '##bardnext' end
helper._render()
assert(previews['##song123:1:789'] == 'Minuet' and client.page == 2)
package.loaded.imgui.InvisibleButton = function() return false end
-- Independent power readings. Singer 123 has 24 live units and the
-- other is a party-only Bard at 105% with no active songs.
local power = hex('45 02 07 00 12 02 00 7b 00 00 00 00 64 4b 60 09 c8 01 00 00 01 69 ff 00 00 00 00 00')
assert(not wire.decodePower(power:sub(1, -2)))
assert(not wire.decodePower(power:sub(1, 16) .. power:sub(8, 11) .. power:sub(21)))
assert(not wire.decodePower(power:sub(1, 13) .. string.char(120) .. power:sub(15)))
assert(not wire.decodePower(power:sub(1, -2) .. string.char(1)))
client.receive(frame(wire.STATE, 0, power))
client.receive(frame(wire.STATE, 0, power:sub(1, 2) .. string.char(6) .. power:sub(4)))
assert(client.power.revision == 7 and client.power.singers[123].used == 24)
client.plan, client.queue, client.page = wire.decodePlan(two), {}, 1
local support, melee = client.plan.me, client.plan.singers[2]
local warnings, nextPage
package.loaded.imgui.InvisibleButton = function(id)
    local listener = id:match('^##bardcoverage(%d+)$')
    if listener then warnings[tonumber(listener)] = true end
    return nextPage and id == '##bardnext'
end
local function display()
    texts, tips, inks, warnings, previews, mirrors = {}, {}, {}, {}, {}, {}
    helper._render()
    return table.concat(tips, '\n')
end
for i = 1, 18 do
    local id = i == 1 and 123 or i == 2 and 456 or i + 1000
    client.plan.ids[i] = id
    client.state.rows[i] = { id = id, name = 'Listener' .. i, eligible = true, first = 0, second = 0 }
    support.picks[id] = { 198, i <= 6 and 198 or 0 }
    melee.picks[id] = i <= 6 and { 198, 0 } or nil
end
local function readings(revision, pool, third)
    local parts = { string.char(0x45, 2, revision, 0, 18, 18, pool) }
    local singers = client.plan.singers
    for i, id in ipairs(client.plan.ids) do
        parts[#parts + 1] = string.char(id % 256, math.floor(id / 256), 0, 0)
        if not singers[i] then
            parts[#parts + 1] = string.char(4)
        elseif singers[i].active then
            parts[#parts + 1] = string.char(1, 105, 255, 0, 0)
        else
            parts[#parts + 1] = string.char(0, 100, 75, 96, 9)
        end
    end
    if #singers >= 3 then
        for i, singer in ipairs(singers) do
            if not singer.active then
                parts[#parts + 1] = string.char(i == 3 and third or 0) .. string.rep('\0', 17)
            end
        end
    end
    return table.concat(parts)
end
client.receive(frame(wire.STATE, 0, readings(8, 0)))
local tip = display()
assert(inks['24/18'][1] == 1 and inks['24/18'][2] > .75 and inks['105%'])
assert(tip:find('75%%') and tip:find('Move 6') and tip:find('18/18') and tip:find('party only'))
assert(tip:find('Live') and tip:find('weakest') and tip:find('No active songs'))
client.enqueue(8, 1007, 123, 2, 198)
assert(display():find('72%%') and inks['25/18'][2] < .75, 'optimistic pick crosses 75%')
client.queue = {}
for _, pair in pairs(support.picks) do pair[2] = 198 end
assert(display():find('50%%') and inks['36/18'][2] < .75)
client.receive(frame(wire.STATE, 0, readings(9, 6)))
tip = display()
assert(inks['36/24'] and tip:find('18 base %+ 6') and tip:find('Gives 6 slots'))
assert(not next(warnings) and not inks['!'], 'no coverage warning for two Bards')
local oldMemory = AshitaCore.GetMemoryManager
local native = {}
local flags = { 6, 6, 2, 2, 2, 2, 0, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 1 }
function native:GetMemberServerId(i) return client.plan.ids[i + 1] end
function native:GetMemberFlagMask(i) return flags[i + 1] + 256 end
function native:GetMemberIsActive(i) return 1 end
AshitaCore.GetMemoryManager = function()
    local memory = oldMemory()
    memory.GetParty = function() return native end
    return memory
end
display()
local labels = table.concat(texts, '|')
assert(labels:find('Party 1.*Listener7.*Party 2.*Listener9.*Party 3.*Listener2  /  All for One'),
    'use native party flags even when the IDs are interleaved')
assert(previews['##song123:1:123'] and previews['##song123:1:456'], 'two Bards keep independent pairs')
-- The sorted plan is independent of native slots. Test the fallback when
-- XIUI is absent, live changes and a job that has not arrived yet.
function native:GetMemberMainJob(i) return i == 6 and 7 or i == 7 and 3 or 0 end
function native:GetMemberServerId(i)
    return client.plan.ids[i == 6 and 8 or i == 7 and 7 or i + 1]
end
display()
labels = table.concat(texts, '|')
assert(labels:find('WHM|Listener7', 1, true) and labels:find('PLD|Listener8', 1, true))
local files = require('dlac\\ui\\filetex')
local ui = package.loaded.imgui
local oldHandle, oldDraw, oldHover = files.jobHandle, ui.GetWindowDrawList, ui.IsMouseHoveringRect
local painted, badgePos, listenerPos
files.jobHandle = function(job) return job == 'PLD' and 42 or nil end
ui.IsMouseHoveringRect = function() return true end
ui.GetWindowDrawList = function()
    local draw = oldDraw()
    local text = draw.AddText
    function draw:AddImage(handle, a, b)
        assert(handle == 42 and b[1] > a[1] and b[2] > a[2])
        painted, badgePos = (painted or 0) + 1, b
    end
    function draw:AddText(pos, ink, value)
        if value == 'Listener8' then listenerPos = pos end
        text(self, pos, ink, value)
    end
    return draw
end
assert(display():find('PLD', 1, true) and painted == 1 and badgePos[1] < listenerPos[1])
assert(inks.WHM and not inks.PLD, 'one missing icon falls back without hiding another')
files.jobHandle, ui.GetWindowDrawList, ui.IsMouseHoveringRect = oldHandle, oldDraw, oldHover
function native:GetMemberMainJob(i) return i == 7 and 5 or 0 end
display()
labels = table.concat(texts, '|')
assert(labels:find('RDM|Listener7', 1, true) and labels:find('?|Listener8', 1, true))
function native:GetMemberServerId(i) return client.plan.ids[i + 1] end
flags[2] = 1
display()
assert(not inks['Party 1'] and not inks['Party 3'], 'withhold stale headings during a party move')
flags[2] = 6
-- Moving between parties can leave the same ID in a later inactive row.
local last = table.remove(client.plan.ids)
local lastRow = table.remove(client.state.rows)
function native:GetMemberServerId(i) return client.plan.ids[i + 1] or 456 end
function native:GetMemberIsActive(i) return i == 17 and 0 or 1 end
function native:GetMemberMainJob(i) return i == 17 and 6 or 10 end
display()
assert(not inks.THF and inks.BRD, 'ignore job data from inactive slots')
assert(inks['Party 3'], 'ignore a stale copy of the singer from a former party')
client.plan.ids[18], client.state.rows[18] = last, lastRow
AshitaCore.GetMemoryManager = oldMemory
client.plan.singers[3] = { id = 1003, active = false, picks = { [123] = {198, 198} } }
client.receive(frame(wire.STATE, 0, readings(10, 6, 199)))
tip = display()
assert(inks['36/21'] and tip:find('18 base %+ 3') and tip:find('6 split 2 ways'))
assert(not previews['##song123:3:123'] and not previews['##song123:3:456'], 'off-page third pick reserves that position')
assert(inks['!'] and warnings[456] and tip:find('2/3 songs planned'), 'matching Minuets across singers overlap')
assert(not warnings[123], 'two Minuet tiers and a third pick on the other page count')
client.enqueue(8, 123, 1003, 3, 0)
assert(display():find('overlap') and warnings[123], 'queued third pick removal on another page')
assert(previews['##song123:3:123'] == 'None', 'queued clear frees the position')
client.enqueue(8, 123, 1003, 3, 199)
display()
assert(not previews['##song123:3:123'], 'queued off-page reassign reserves the position again')
assert(previews['##song123:1:123'] and previews['##song123:1:456'], 'old overlapping songs remain accessible to clear')
client.queue = {}
melee.picks[456] = { 199, 0 }
client.enqueue(8, 1007, 456, 1, 199)
display()
assert(not warnings[456] and warnings[1007], 'only eligible party picks can complete a row')
client.queue = {}
melee.picks[456] = { 198, 0 }
local remote = '##song123:3:1003'
client.page, pick = 2, { remote, 'March' }
display()
assert(inks['3/21'] and previews[remote] == 'Madrigal' and client.preview(8,123,1003,3)[5] == 214)
pick = nil
client.pump(true)
assert(client.pending.packet[19] == 3)
client.receive(frame(wire.REQUEST, client.pending.seq, readings(11, 6, 214)))
display()
assert(not client.pending and not client.error and previews[remote] == 'March')
client.receive(frame(wire.STATE, 0, readings(12, 6, 255)))
assert(client.power.revision == 11, 'bad third pick rejected')
client.page = 1
client.plan.singers[4] = { id = 1004, active = false, picks = {} }
client.plan.singers[5] = { id = 1005, active = false, picks = {} }
client.receive(frame(wire.STATE, 0, readings(13, 6)))
tip = display()
assert(inks['36/19.5'] and tip:find('18 base %+ 1.5') and tip:find('Move 17'))
for _, id in ipairs(client.plan.ids) do client.power.singers[123].third[id] = 199 end
assert(display():find('36%%') and inks['54/19.5'][2] < .45)
assert(not next(warnings) and not inks['!'], 'complete plans stay clear even when over budget')
support.picks[1007] = { 198, 0 }
assert(display():find('2/3 songs planned') and warnings[1007], 'larger groups still have a three-song goal')
client.plan.singers = { support, melee, client.plan.singers[3] }
melee.active = false
display()
assert(not next(warnings), 'suppress warnings until stances match')
client.receive(frame(wire.STATE, 0, readings(14, 0)))
support.picks[1007] = { 0, 0 }
assert(display():find('0/3 songs planned') and warnings[1007], 'empty row with three Supports')
support.picks[1007] = { 196, 196 }
client.power.singers[123].third[1007] = 196
display()
assert(warnings[1007], 'only two Ballad tiers at level 75')
support.picks[1007] = { 198, 198 }
client.power.singers[123].third[1007] = 198
display()
assert(not warnings[1007], 'one Support can plan three Minuet tiers')
for _, singer in ipairs(client.plan.singers) do singer.active = true end
client.receive(frame(wire.STATE, 0, readings(15, 0)))
display()
assert(not next(warnings) and not inks['!'], 'three All for One singers have no three-song warnings')
support.active = false
client.receive(frame(wire.STATE, 0, readings(16, 12)))
client.page = 2
assert(display():find('2/3 songs planned') and warnings[1007], 'one off-page Support still enables warnings')
client.enqueue(8, 1007, 123, 3, 199)
display()
assert(not warnings[1007], 'the lone Support can fill the third party alone')
client.queue, client.page = {}, 1
for _, pair in pairs(support.picks) do pair[2] = 0 end
client.plan.singers = { support }
client.receive(frame(wire.STATE, 0, readings(17, 0)))
previews = {}
assert(display():find('100%%') and inks['18/18'][1] < .6, 'solo budget is green at full strength')
assert(not previews['##song123:3:123'], 'third slot hidden again')
client.power.singers[123].active = true
display()
assert(not inks['18/18'], 'stale stance cannot show a meter')
client.reset()
assert(not client.plan and not client.power and client.page == 1)
client.after = 0
client.pump(true)
assert(client.pending.command == 9)
client.receive(string.char(0, 0, 0, 0, wire.REQUEST, client.pending.seq, 2, 0))
client.pump(true)
assert(client.pending.command == 7)
client.receive(string.char(0, 0, 0, 0, wire.REQUEST, client.pending.seq, 2, 0))
client.pump(true)
assert(client.pending.command == 0, 'old server falls back to solo subscription')
client.receive(packet(wire.REQUEST, client.pending.seq, 1))
assert(client.ready and not client.plan)
print('Shared Bard plans, blocked cells, simultaneous edits, paging and old server fallback passed')
-- No extra headings when using a single Bard.
texts = {}
client.state = { active = false, momentum = 0, revision = 9, rows = {}, always = 0,
    strength = { { family = 198, percent = 50, people = 12 } } }
helper._render()
assert(#texts == 1 and texts[1] == 'Always overwrite', 'no empty tracking or strength header')

-- The lyre and its click area extend down to 50 scaled units. The first
-- template field must leave a gap even with a short ImGui frame.
do
    local ui = package.loaded.imgui
    local oldCursor, oldCombo, oldPopup = ui.SetCursorScreenPos, ui.BeginCombo, ui.BeginPopup
    local y, top
    ui.SetCursorScreenPos = function(p) y = p[2] end
    ui.BeginCombo = function(id)
        if id == '##bardtemplate' then top = y end
        return false
    end
    ui.BeginPopup = function() return false end
    client.book = { list = {}, selected = 0 }
    for _, scale in ipairs({ 1, 1.5, 2 }) do
        top = nil
        require(base .. 'editor').draw(ui, client, scale, 75)
        assert(top and top >= 56 * scale, 'template field overlaps the lyre')
    end
    ui.SetCursorScreenPos, ui.BeginCombo, ui.BeginPopup = oldCursor, oldCombo, oldPopup
    client.book = nil
end

-- Recording uses the ordinary editor, but none of its edits reach the live queue.
local function demo(scene)
    local event = { command = '/dl gauge demo ' .. scene }
    handlers.dlac_axi_bard_command(event)
    assert(event.blocked)
    previews = {}
    return display()
end
local live, queued = client.state, client.queue
local clock = 100
client._clock = function() return clock end
assert(demo('party'):find('12/18') and inks.Aria and inks.Lyra and not inks['!'])
assert(not previews['##song1:3:1'] and previews['##song6:2:2'])
assert(demo('alliance'):find('6 split 2 ways') and inks['21/21'] and not inks['!'])
assert(previews['##song18:3:7'] and not previews['##song18:1:13'])
nextPage = true
assert(display():find('Gives 6 slots') and previews['##song18:1:13'] == 'Ballad' and not previews['##song1:1:13'])
nextPage = false
local lead, guest = '##song1:3:1', '##song1:3:7'
assert(demo('gap'):find('2/3 songs planned') and warnings[1] and inks['20/21'])
assert(previews[guest] == 'None' and previews[lead] == 'None')
assert(not previews['##song1:1:7'] and not previews['##song1:2:7'], 'Aria reserves the first two positions')
assert(not previews['##song2:3:1'] and previews['##song2:3:7'] == 'March', 'positions are per listener')
assert(not previews['##song13:1:1'] and not previews['##song13:2:7'], 'off-page AFO reserves both local picks')
assert(inks['Party 1'] and inks['Party 2'] and inks['Party 3'] and table.concat(texts):find('Cadence  /  All for One'))
assert(inks['Support in slot 3'] and display():find('Cadence  /  Minuet'))
assert(mirrors.Minuet[.44] and mirrors.March[.78] and mirrors.Minuet[1] and table.concat(tips):find('Lyra  /  March'),
    'reserved songs identify the Support or All for One singer even on another page')
pick = {guest, 'March'}
display()
pick = nil
display()
assert(not next(warnings) and previews[guest] == 'March' and not previews[lead] and not inks['20/21'])
pick = {guest, 'None'}
display()
pick = nil
display()
assert(previews[lead] == 'None' and previews[guest] == 'None' and warnings[1], 'clearing Lyra frees the third position')
assert(demo('gap'):find('2/3 songs planned') and previews[guest] == 'None', 'replay resets the plan')
assert(demo('power'):find('75%% per song') and inks['28/21'] and inks['14/21'] and not inks['!'])
assert(demo('afo'):find('18 base %+ 12') and inks['30/30'] and inks['Outside party'] and not inks['!'])
assert(inks['Party 2'][1] == .78 and inks['Party 3'][1] == 1, 'keep singer colours when stances change')
assert(not previews[guest] and previews['##song7:2:7'] and not previews['##song7:3:7'])
assert(not previews['##song7:1:1'] and not previews['##song7:2:1'] and previews['##song7:3:1'] == 'March')
assert(demo('loop'):find('2/3 songs planned') and inks['20/21'])
clock = 103
assert(display():find('95%% per song') and previews[lead] == 'March' and inks['22/21'] and not inks['!'])
clock = 106
display()
assert(warnings[1] and previews[lead] == 'None')
clock = 107
display()
assert(not inks['!'] and not inks['20/21'] and previews[guest] == 'March')
clock = 112
display()
assert(warnings[1] and previews[guest] == 'None')
pick = {guest, 'Madrigal'}
display()
pick, clock = nil, 116
display()
assert(previews[guest] == 'Madrigal' and not inks['!'], 'editing takes over from the loop')
demo('off')
assert(not inks.Aria and not inks['Always overwrite'])
assert(client.state == live and client.queue == queued and #queued == 0 and not client.plan and not client.power)
print('Bard capture presets, loop, manual editing and live isolation passed')
local malformed = { id = 0x1E0, data = string.rep('\0', 4) .. string.char(0xDC, 0, 0, 0) .. 'bad' }
handlers.dlac_axi_bard_packet(malformed)
assert(malformed.blocked)
handlers.dlac_axi_bard_packet({ id = 0x00B })
assert(client.state == nil and not client.ready)
handlers.dlac_axi_bard_packet({ id = 0x1E0, data = packet(wire.STATE, 0, 3) })
assert(client.state == nil, 'late push after zoning must not restore stale roster')
local direct = 0
client._direct = function(bytes) direct = direct + 1 assert(bytes[10] == 3) end
client.ready = true
client.shutdown()
assert(direct == 1 and not client.ready)
print('Bard helper theme, rendering, grey editable rows, zone reset and unload checks passed')
