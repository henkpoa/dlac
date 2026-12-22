-- Exercise the regular /dl bard draw and packet handlers without Ashita.
table.insert(package.searchers or package.loaders, 1, function(name)
    local rel = name:match('^dlac\\(.+)$')
    if rel then return loadfile((rel:gsub('\\', '/')) .. '.lua') end
end)
local base = 'dlac\\servers\\ascensionxi\\modules\\brdsongs\\'
local client, wire = require(base .. 'client'), require(base .. 'wire')
local handlers, commands, labels, click = {}, {}, {}
local job, level, now = 10, 20, 5
local function label(s) labels[#labels + 1] = s end
ashita = { events = { register = function(_, k, f) handlers[k] = f end } }
local player = {
    GetMainJob = function() return job end,
    GetMainJobLevel = function() return level end,
}
AshitaCore = {
    GetMemoryManager = function() return {
        GetPlayer = function() return player end,
    } end,
    GetChatManager = function() return { QueueCommand = function(_, _, s) commands[#commands + 1] = s end } end,
}
local function noop() end
local width, height
ImGuiWindowFlags_NoTitleBar, ImGuiWindowFlags_NoBackground = 1, 2
ImGuiComboFlags_NoArrowButton = 32
local pen = { AddLine = noop, AddRectFilled = noop, AddCircleFilled = noop,
    AddText = function(_, _, _, s) label(s) end }
package.loaded.imgui = {
    GetWindowDrawList = function() return pen end, GetColorU32 = noop,
    GetFontSize = function() return 18 end, GetCursorScreenPos = function() return 0, 0 end,
    CalcTextSize = function(s) return #s * 10, 18 end,
    GetFrameHeight = function() return 26 end, SetCursorScreenPos = noop,
    InvisibleButton = function(id) return click == id end,
    Dummy = function(size) width, height = size[1], size[2] end, IsMouseClicked = function() return click == 'press' end,
    IsMouseDragging = function() return click == 'drag' end,
    IsMouseReleased = function() return click == 'release' end,
    PushStyleColor = noop, PopStyleColor = noop,
    Begin = function(_, _, flags) assert(flags == 3, 'native frame should be hidden') return true end, End = noop,
    ProgressBar = function(_, _, s) label(s) end, SetNextItemWidth = noop, BeginCombo = noop,
    IsItemHovered = function() return true end,
    SetTooltip = function(s) assert(not s:gsub('%%%%', ''):find('%%'), 'unescaped tooltip') end,
    TextUnformatted = label, TextColored = function(_, s) label(s) end,
}
local sp = require('dlac\\gear\\serverpack')
sp._configLoader = function() return { server = 'ascensionxi' } end
sp.init()
assert(table.concat(sp.modules(), ','):find('brdsongs'))
local hidden = false
package.loaded['dlac\\feature\\gamehud'] = { hidden = function() return hidden end }
local helper = require(base .. 'init')
local nativeMP = require('dlac\\gear\\nativemp')
client._clock = function() return now end
local function render(press)
    labels, click = {}, press
    helper._render()
    local text = table.concat(labels, '\n')
    assert(not text:find('render error', 1, true), text)
    assert(not text:lower():find('saving', 1, true), text)
    if height > 54 then
        for _, name in ipairs({ 'Minimize', 'Momentum', 'All for One', 'Interludes', 'Pulling',
            'Take Note', "Piper's Call", 'Fermata', 'Reprise', 'Full strength', 'nearby', 'Nearest' }) do
            assert(not text:find(name, 1, true), 'editor still showing ' .. name)
        end
    end
    return function(s) return text:find(s, 1, true) ~= nil end
end
local function push(s, replySeq)
    local raw = string.char(replySeq and 0xD4 or 0xDC, replySeq or 0, 0, 0) .. s
    raw = raw .. string.rep('\0', (-#raw) % 4)
    local h = 0x1E0 + (4 + #raw) * 128
    local event = { id = 0x1E0, data = string.char(h % 256, math.floor(h / 256), 0, 0) .. raw .. 'TAIL' }
    handlers.dlac_axi_bard_packet(event)
    assert(event.blocked)
end
-- A separate sample with a full-width revision, two names and different
-- recasts for Reprise and Fermata. Neither name is used as command text.
local function detail(rev, mask, song, phrase, slot)
    return string.char(0x42, 1, rev % 256, math.floor(rev / 256), mask or 255, song or 0, phrase or 0, slot or 0)
        .. string.char(0,0, 0,0, 0,0, 0,0, 27,0, 0,0, 0,0, 0,0)
        .. string.char(4,0,15) .. 'Greater Colibri' .. string.char(2,0,5) .. 'Wivre'
end
client.state = wire.decode(string.char(2, 0, 0, 100, 1, 0, 0, 0, 0, 0, 0, 0))
client.ready = true
assert(render()('Support') and height == 54, 'start compact')
hidden = true
assert(not render()('Support'))
hidden = false
render('press')
render('drag')
render('release')
assert(render()('Support'), 'dragging cannot open the controls')
client.state.active, client.state.momentum = true, 76
assert(render()('Momentum') and render()('76/100'))
local mini = require(base .. 'mini')
assert(mini.hint(client.state):find('+38% song power', 1, true))
local function gauge(n, cap)
    return wire.decode(string.char(2, 1, n, cap, 1, 0, 0, 0, 0, 0, 0, 0))
end
assert(not gauge(151, 150) and not gauge(101, 100) and not gauge(70, 120))
for _, v in ipairs({ { 0, '0', 0 }, { 76, '7.6', 0 }, { 100, '10', 0 }, { 123, '10', 23 }, { 150, '10', 50 } }) do
    client.state = assert(gauge(v[1], 150))
    local hint = mini.hint(client.state)
    assert(hint:find('+' .. v[2] .. '% song power', 1, true))
    assert(hint:find('Reserve ' .. v[3] .. '/50', 1, true))
    assert(render()(v[1] .. '/150') and height == 54)
end
for _, row in ipairs({ {3, 0, 'Cadenza'}, {4, 20, 'Accel. 20s'}, {5, 30, 'Finale 30s'} }) do
    client.detail = assert(wire.decodeDetail(detail(1, 0, row[1], row[2])))
    assert(render()(row[3]) and render()('150/150') and height == 54, row[3])
    assert(not wire.decodeDetail(detail(1, 0, row[1], row[2] + 1)))
end
assert(not wire.decodeDetail(detail(1, 0, 6, 0)))
local function gaugeCommand(args)
    local event = { command = '/dl gauge ' .. args }
    handlers.dlac_axi_bard_command(event)
    assert(event.blocked, args)
end
gaugeCommand('compact')
assert(render()('Finale 30s') and render()('150') and height < 54 and width < 250)
local shortHeight = height
render('press')
render('drag')
render('release')
assert(render()('Finale 30s') and height == shortHeight)
render('press')
render('release')
assert(render()('Always overwrite'), 'compact opens the same editor')
render('##bardcollapse')
assert(render()('Finale 30s') and height == shortHeight)
client.state.active = false
client.detail = wire.decodeDetail(detail(1, 0, 2, 4))
assert(render()('Symphony') and render()('4/6') and height == shortHeight)
client.state.active = true
client.detail = nil
assert(render()('150/150') and height == shortHeight)
gaugeCommand('scale 0.6')
assert(render()('150/150') and height < shortHeight)
gaugeCommand('scale 1')
gaugeCommand('demo')
assert(render()('Accel. 12s') and render()('125') and client.state.momentum == 150)
hidden = true
assert(not render()('Accel. 12s'), 'the regular demo respects Scroll Lock')
gaugeCommand('demo party')
assert(render()('Aria') and render()('Lyra'), 'recording scenes stay visible with Scroll Lock')
gaugeCommand('demo off')
assert(not render()('150/150'), 'restoring the live gauge restores HUD visibility')
hidden = false
gaugeCommand('demo party')
job = 3
assert(not render()('Aria'))
job = 10
assert(render()('150/150'), 'switching jobs cancels the demo')
gaugeCommand('demo')
gaugeCommand('demo')
assert(render()('150/150'))
gaugeCommand('hide')
assert(not render()('150/150'))
gaugeCommand('show')
gaugeCommand('standard')
assert(render()('Momentum') and height == 54)
render('press')
render('release')
assert(render()('Always overwrite') and not render()('Momentum'), 'click opens settings')
render('##bardcollapse')
assert(render()('Momentum') and height == 54)
client.state.active = false
render('press')
render('release')
assert(render()('Always overwrite'))
local emptyHeight = height
assert(nativeMP.get(1, 10, 75) == 0, 'v2 keeps the original Bard MP rules')
assert(not client.enqueue(5, 0, 1, 0), 'old server cannot receive a filter request')
print('Compact panel, drag, click, collapse and fallback passed')
assert(not wire.decodeDetail(detail(1):sub(1, -2)))
assert(not wire.decodeDetail(detail(1) .. 'BAD'))
assert(not wire.decodeDetail(detail(1, 255, 2, 7)))
assert(not wire.decodeDetail(detail(1, 255, 0, 0, 3)))
assert(not wire.decodeDetail(detail(1, 255, 0, 0, 0):gsub('Wivre', 'Wiv\0e')))
push(detail(65535))
for race, expected in ipairs({342,342,266,266,525,525,342,143}) do
    assert(nativeMP.get(race, 10, 75) == expected, 'Bard pool for race ' .. race)
    assert(nativeMP.get(race, 10, 75, 3, 37) == expected + 78, 'WHM subjob for race ' .. race)
end
assert(nativeMP.get(8, 10, 20) == 48 and nativeMP.get(8, 10, 55) == 93, 'Galka level sync')
assert(nativeMP.get(3, 10, 45, 0, 0, 10) == 8 + 58 + 45 + 50 + 10, 'Elvaan curve and merits')
assert(nativeMP.get(1, 1, 75, 10, 37) == 0 and nativeMP.get(1, 7, 75) == 342, 'no global grade changes')
local has = render()
assert(has('Greater Colibri') and has('Wivre') and height > emptyHeight)
local pairHeight = height
level = 19
assert(not render()('Wivre') and height == emptyHeight, 'level sync removes tracking')
level, job = 20, 3
assert(not render()('Always overwrite'), 'main Bard only')
job, client.state.active = 10, true
assert(render()('Wivre') and not render()('Momentum'))
client.state.active = false
push(detail(0, 255, 2, 4))
push(detail(65535))
assert(client.detail.revision == 0 and client.detail.phrase == 4, 'old detail after wrap')
assert(not render()('Symphony'), 'performance only on the gauge')
render('##bardlyre')
assert(render()('Symphony  4/6'))
render('press')
render('release')
render('##bardnote2')
assert(#client.queue == 1 and client.queue[1][1] == 5 and client.queue[1][3] == 2)
client._send = function(pkt)
    assert(pkt[9] == 2 and pkt[10] == 5 and pkt[15] == 2 and pkt[16] == 0, 'v2 filter request')
    return true
end
client.pump(true)
push(detail(3, 255, 0, 0, 2), client.pending.seq)
assert(client.detail.focus == 2 and not client.pending and client.state.revision == 1)
render('##bardnote2')
assert(client.preview(5)[3] == 0, 'click focused name again for nearest')
client.detail.notes[2].name = ''
has = render()
assert(has('Greater Colibri') and not has('Wivre') and not has('Empty'), 'hide empty slots')
local long = string.rep('a', 31)
client.detail.notes[1].name, client.detail.notes[2].name = long, long:upper()
has = render()
assert(has(long) and has(long:upper()) and height > pairHeight, 'long names get their own line')
client.detail.notes[1].name, client.detail.notes[2].name = '', ''
assert(render()('Always overwrite') and height == emptyHeight)
-- The note opens a separate popup. Keep the paired song controls and
-- compact header in place, and fetch preferences only on demand.
local ui = package.loaded.imgui
local opened, which, pick = false
ui.OpenPopup = function() opened = true end
ui.BeginPopup = function() return opened end
ui.EndPopup, ui.Separator, ui.EndCombo = noop, noop, noop
ui.BeginCombo = function(id, preview)
    if id:find('##tune', 1, true) then label(preview) end
    return which and which == id
end
local options = {}
ui.Selectable = function(name)
    options[#options + 1] = name
    return name == pick
end
client.queue = {}
client._send = function(pkt)
    assert(pkt[9] == 2 and pkt[10] == 6 and pkt[15] <= 7 and pkt[17] == 24)
    return true
end
assert(render('##bardmelodies')('Default melody') and height == emptyHeight)
assert(client.preview(6, 0) and #client.queue == 1)
client.pump(true)
local function choices(default, ballad, hymn, symphony)
    return string.char(0x43, 1, 24, default, ballad) .. string.rep('\0', 20) ..
        string.char(hymn or 0, symphony or 0)
end
push(choices(0, 0), client.pending.seq)
assert(client.melodies[1] == 0 and render()('Original instrument'))
assert(not wire.decodeMelodies(choices(1, 8) .. '\0'))
assert(not wire.decodeMelodies(choices(1, 0) .. 'X'))
assert(not wire.decodeMelodies(choices(1, 0, 0, 8) .. '\0'))
local horn, flute = "Une vie a t'aimer  /  Horn", "Une vie a t'aimer  /  Flute"
for take = 2, 5 do
    assert(not wire.decodeMelodies(choices(take, 0) .. '\0'))
    assert(not client.enqueue(6, 2, take, 0))
end
which, pick = '##tune1', flute
render()
assert(table.concat(options, '|') == table.concat({'Original instrument', horn, flute}, '|'))
options = {}
which, pick = '##tune2', 'Original instrument'
render()
assert(table.concat(options, '|') == table.concat({'Use default', 'Original instrument', horn, flute}, '|'))
assert(client.preview(6, 1)[3] == 6 and client.preview(6, 2)[3] == 7)
client.pump(true)
push(choices(6, 0), client.pending.seq)
assert(client.melodies[1] == 6 and client.preview(6, 2)[3] == 7)
client.pump(true)
push(choices(6, 7), client.pending.seq)
which, pick = '##tune2', 'Use default'
render()
assert(client.preview(6, 2)[3] == 0 and client.melodies[1] == 6)
client.pump(true)
push(choices(6, 0), client.pending.seq)
local tips, originalTip = {}, ui.SetTooltip
ui.SetTooltip = function(s)
    originalTip(s)
    tips[#tips + 1] = s
end
which, pick = '##tunefamily', 'Interludes'
render()
ui.SetTooltip = originalTip
local tip = table.concat(tips, '\n')
assert(tip:find("Minstrel's Round", 1, true) and tip:find('Swan Song', 1, true))
assert(not tip:find('Reprise') and not tip:find('Fermata'), 'wards have no melody override')
which, pick = '##tunefamily', 'Battle Hymn'
render()
which, pick = '##tune23', horn
render()
which, pick = '##tunefamily', 'Symphony of Life'
render()
which, pick = '##tune24', 'Original instrument'
render()
assert(client.preview(6, 23)[3] == 1 and client.preview(6, 24)[3] == 7)
client.pump(true)
push(choices(6, 0, 1, 0), client.pending.seq)
client.pump(true)
push(choices(6, 0, 1, 7), client.pending.seq)
assert(client.melodies[22] == 0 and client.melodies[23] == 1 and client.melodies[24] == 7)
which, pick = '##tune24', 'Use default'
render()
assert(client.preview(6, 24)[3] == 0 and client.melodies[23] == 1)
opened, which = false, nil
assert(not render()('Default melody') and height == emptyHeight)
local realEdit = client.preview(6, 24)
gaugeCommand('demo party')
which, pick = '##tune1', flute
render('##bardmelodies')
which, pick = nil, nil
assert(render()(flute) and client.melodies[1] == 6 and not client.pending and client.preview(6, 24) == realEdit)
which, pick = '##tune1', horn
render()
which, pick = nil, nil
assert(render()(horn) and client.melodies[1] == 6 and #client.queue == 1 and client.queue[1] == realEdit,
    'demo melodies leave the queued real edit alone')
opened = false
assert(#commands == 0, 'the editor never sends combat commands')
handlers.dlac_axi_bard_packet({ id = 0x00B })
assert(not render()('Aria'), 'zoning stops the demo')
assert(not client.melodies)
push(detail(3))
assert(not client.detail and not client.ready and #client.queue == 0, 'zone clears both states and ignores late pushes')
assert(nativeMP.get(1, 10, 75) == 0, 'no Bard override carried across zones')
print('Bard editor, tracking, MP, level sync and zoning passed')

local abilities = { ['All for One'] = 1, ['Take Note'] = 20, ["Piper's Call"] = 20,
    Cadenza = 30, Reprise = 35, Accelerando = 45, Fermata = 45, ['Grand Finale'] = 60 }
local spells = { ["Minstrel's Round"] = 15, ['Battle Hymn'] = 25,
    ['Symphony of Life'] = 55, ['Swan Song'] = 65 }
for _, row in ipairs(dofile('servers/ascensionxi/data/abilities.lua')) do
    if abilities[row.Name] then
        assert(row.MainOnly and row.Jobs.BRD == abilities[row.Name], row.Name)
        abilities[row.Name] = nil
    end
end
for _, row in ipairs(dofile('servers/ascensionxi/data/spells.lua')) do
    assert(row.Name ~= 'Reprise' and row.Name ~= 'Fermata', row.Name .. ' still listed as a spell')
    if spells[row.Name] then
        assert(row.MagicType == 'Bard Song' and row.Jobs.BRD == spells[row.Name], row.Name)
        spells[row.Name] = nil
    end
end
assert(not next(abilities) and not next(spells), 'missing Bard actions')
