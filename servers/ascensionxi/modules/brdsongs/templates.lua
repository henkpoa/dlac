-- One template book per character. Only the selected rules travel to AXI.
local base = 'dlac\\servers\\ascensionxi\\modules\\brdsongs\\'
local families = require(base .. 'families')
local M = { roles = {}, byKey = {}, names = {} }
for _, family in ipairs(families) do M.names[family.id] = family.name end

-- Key = main job * 4 + stance. The server resolves this on Apply.
local jobs = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG',
    'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN' }
M.jobs = jobs
local stances = {
    WAR = { 'Defender', 'Berserk' }, MNK = { 'Counterstance', 'Footwork' },
    WHM = { 'Afflatus Solace', 'Afflatus Misery' },
    RDM = { 'Composure', "Duelist's Focus", "Duelist's Trance" },
    PLD = { 'Divine Guard', 'Divine Fury' }, BRD = { 'Support', 'All for One' },
    RNG = { 'Velocity Shot' }, SAM = { 'Hasso', 'Seigan' }, NIN = { 'Yonin', 'Innin' },
    SCH = { 'Light Arts', 'Dark Arts' },
}
local function role(key, name)
    M.roles[#M.roles + 1] = { key = key, name = name }
    M.byKey[key] = name
end
role(0, 'All jobs')
for id, job in ipairs(jobs) do
    role(id * 4, job)
    for i, stance in ipairs(stances[job] or {}) do role(id * 4 + i, job .. ' / ' .. stance) end
end

function M.copy(rules)
    local copy = {}
    for key, picks in pairs(rules or {}) do copy[key] = { picks[1], picks[2], picks[3] } end
    return copy
end

function M.valid(rules)
    if type(rules) ~= 'table' or not next(rules) then return false end
    for key, picks in pairs(rules) do
        if not M.byKey[key] or type(picks) ~= 'table' then return false end
        for i = 1, 3 do if not M.names[picks[i]] then return false end end
        if picks[1] == 0 and picks[2] == 0 and picks[3] == 0 then return false end
    end
    return true
end

local function validName(name)
    return type(name) == 'string' and #name <= 32 and name:find('%S') and not name:find('[%c#%%]')
end

function M.load(path)
    local book = { path = path, list = {}, selected = 0 }
    local f = io.open(path, 'r')
    if not f then return book end
    book.original = f:read('*a')
    f:close()
    local chunk = loadfile(path)
    local ok, saved = pcall(chunk)
    if ok and type(saved) == 'table' and type(saved.list) == 'table' then
        for i, item in ipairs(saved.list) do
            if type(item) ~= 'table' or not validName(item.name) or not M.valid(item.rules) then
                book.error = 'Invalid song template file. Check brdtemplates.lua.'
                return book
            end
            book.list[i] = item
        end
        book.selected = book.list[saved.selected] and saved.selected or (#book.list > 0 and 1 or 0)
    else
        book.error = 'Cannot load brdtemplates.lua. Check the file.'
    end
    return book
end

-- Publish the new in-memory book only after the character file is safe.
local function persist(book, list, selected)
    if book.error then return false, book.error end
    local out = { 'return { selected = ' .. selected .. ', list = {' }
    for _, item in ipairs(list) do
        out[#out + 1] = ('    { name = %q, rules = {'):format(item.name)
        for _, role in ipairs(M.roles) do
            local row = item.rules[role.key]
            if row then
                out[#out + 1] = ('        [%d] = { %d, %d, %d },'):format(role.key, row[1], row[2], row[3])
            end
        end
        out[#out + 1] = '    } },'
    end
    out[#out + 1] = '} }\n'
    local text = table.concat(out, '\n')
    local ok, err = require('dlac\\lib\\safewrite').replaceLua(book.path, text, { origText = book.original })
    if not ok then return false, 'Could not save templates. ' .. tostring(err) end
    book.list, book.selected, book.original = list, selected, text
    return true
end

function M.choose(book, index)
    if not book.list[index] then return false end
    return persist(book, book.list, index)
end

function M.edit(book, index, name, rules)
    local list = {}
    for i, item in ipairs(book.list) do list[i] = item end
    if index and not list[index] then return false, 'Select a template.' end
    if index and name == nil then
        table.remove(list, index)
        return persist(book, list, math.min(index, #list))
    end
    name = name:match('^%s*(.-)%s*$')
    if not validName(name) then return false, 'Enter a name without # or percent signs.' end
    if not M.valid(rules) then return false, 'Choose at least one song for each rule.' end
    for i, item in ipairs(list) do
        if i ~= index and item.name:lower() == name:lower() then return false, 'Name already in use.' end
    end
    index = index or #list + 1
    list[index] = { name = name, rules = M.copy(rules) }
    return persist(book, list, index)
end

return M
