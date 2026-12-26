table.insert(package.searchers or package.loaders, 1, function(name)
    local rel = name:match('^dlac\\(.+)$')
    if rel then return loadfile((rel:gsub('\\', '/')) .. '.lua') end
end)
local base = 'dlac\\servers\\ascensionxi\\modules\\brdsongs\\'
local t, view = require(base .. 'templates'), require(base .. 'templateview')
local wire, c = require(base .. 'wire'), require(base .. 'client')
local path = os.tmpname()
os.remove(path)
local book = t.load(path)
assert(#book.list == 0)
local rules = { [0] = {198, 199, 214}, [5] = {197, 197, 214}, [41] = {196, 196, 0} }
assert(t.edit(book, nil, 'Party', rules))
assert(not t.edit(book, nil, ' Party ', rules))
assert(not t.edit(book, nil, '  ', rules))
assert(not t.edit(book, nil, 'Unknown', { [5] = {1, 0, 0} }))
assert(not t.edit(book, nil, 'Empty', {}))
assert(t.edit(book, nil, 'Alliance', { [0] = {198, 198, 214} }))
assert(t.choose(book, 1))
rules[0][1] = 0
book = t.load(path)
assert(book.selected == 1 and #book.list == 2 and book.list[1].rules[0][1] == 198)
assert(t.edit(book, 2, nil))
book = t.load(path)
assert(#book.list == 1 and book.selected == 1)
local ui, popup, click, open, current = {}
ui.BeginPopup = function(id) return popup == id end
ui.EndPopup = function() end
ui.OpenPopup = function(id) popup = id end
ui.CloseCurrentPopup = function() popup = nil end
ui.BeginCombo = function(id) current = id return id == open end
ui.EndCombo = function() end
ui.IsItemHovered = function() return false end
for _, fn in ipairs({'BeginChild','EndChild','TextUnformatted','SetNextItemWidth','Separator','SameLine'}) do
    ui[fn] = function() end
end
ui.InputText = function(_, ref) ref[1] = 'Test' end
ui.Selectable = function(label) return click == label or click == current .. label end
ui.Button = function(label) return click == label end
c.reset()
c.book, c.ready, c.plan, c.power, c.state = book, true, {}, {}, { active = false }
local function draw(btn, combo)
    click, open, current = btn, combo, ''
    view.toolbar(ui, c, 1, 60, 480, function() end, ui.Button)
end
draw('New')
draw('WAR / Defender', '##templateRole')
draw('##templateSong1Minne', '##templateSong1')
draw('Save template')
assert(not popup and t.load(path).list[2].rules[5][1] == 197)
draw('Edit')
draw('##templateSong1Minuet', '##templateSong1')
draw('Cancel')
assert(book.list[2].rules[5][1] == 197)
assert(t.choose(book, 1))
local function send(mode, target)
    local sent
    c._send = function(p) sent = p return true end
    c.after = 0
    c.pump(true)
    assert(#sent == 28 and sent[9] == 2 and sent[10] == 10 and sent[11] == mode and sent[12] == 3)
    assert(sent[13] == target % 256 and sent[16] == math.floor(target / 16777216))
    assert(sent[17] == 0 and sent[18] == 198 and sent[21] == 5 and sent[25] == 41)
    local reply = string.char(0xe0, 7, 0, 0, wire.REQUEST, sent[6], 0, 0, 0x46, 2, 4, 0)
    assert(c.receive(reply) and not c.pending and c.notice == '2 of 4 matching rows changed.')
end
draw('Apply All')
assert(#c.queue == 0)
draw('Empty rows only')
send(1, 0)
draw('All rows')
send(0, 0)
assert(c.applyTemplate(2, 0x12000009, book.list[1].rules))
assert(not c.applyTemplate(0, 0, book.list[1].rules))
book.list[1].rules[0][1] = 196
send(2, 0x12000009)
assert(c.enqueue(8, 1, 1, 1, 198))
assert(not c.applyTemplate(0, 0, book.list[1].rules))
c.reset()
assert(not c.notice and not c.pending and #c.queue == 0)
os.remove(path)
print('Bard templates: character persistence, editor, scopes, queue ordering and wire reply passed')
