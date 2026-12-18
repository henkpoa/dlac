-- lua tests/iconcache.lua from the DLAC root.
local made, released = 0, 0
local live = setmetatable({}, { __mode = 'k' })
local function create(...)
    made = made + 1
    local tex = { id = made }
    function tex:Release()
        assert(self.detached and not self.released)
        self.released = true
        released = released + 1
    end
    live[tex] = true
    local out = select(-1, ...)
    out[0] = tex
    return 0
end
package.loaded.ffi = {
    C = { S_OK = 0, D3DXCreateTextureFromFileInMemoryEx = create, D3DXCreateTextureFromFileA = create },
    new = function() return {} end,
    cast = function(t, obj) return t == 'uint32_t' and obj.id or obj end,
    gc = function(tex, fn) tex.detached = fn == nil end,
    cdef = function() end,
}
package.loaded.d3d8 = {
    get_device = function() return {} end,
    gc_safe_release = function(tex) tex.detached = false return tex end,
}
package.loaded.imgui = {}
local reads = 0
local resources = {}
function resources:GetItemById(id)
    reads = reads + 1
    if id ~= 9999 then return { ImageSize = 1, Bitmap = 'x' } end
end
AshitaCore = {
    GetResourceManager = function() return resources end,
    GetInstallPath = function() return 'mock/' end,
}
local function retained()
    collectgarbage('collect')
    local n = 0
    for tex in pairs(live) do if not tex.released then n = n + 1 end end
    return n
end

local function exercise(get, advance, clear)
    local start = released
    for id = 1, 512 do assert(get(id)) end
    local cold = get(1)
    local hot = get(2)
    for id = 3, 512 do assert(get(id)) end
    assert(get(2) == hot and get(513))
    assert(get(2) == hot, 'hot item was evicted')
    assert(get(1) ~= cold, 'oldest item was not evicted')
    assert(retained() == 514, 'a pending draw lost its texture')
    advance()
    advance()
    assert(retained() == 514)
    advance()
    assert(retained() == 512 and released == start + 2, 'retirement did not drain')
    for id = 514, 1600 do assert(get(id)) end
    clear()
    clear()
    assert(retained() == 0 and released == start + 1601, 'missed or duplicate release on unload')
end

package.preload['dlac\\ui\\iconcache'] = function() return dofile('ui/iconcache.lua') end
package.loaded['dlac\\gear\\serverpack'] = { active = function() return nil end }
local items = dofile('ui/itemicons.lua')
exercise(items.handleOf, items.advance, items.release)
assert(not items.handleOf(9999))
local before = reads
assert(not items.handleOf(9999) and reads == before)
items.release()
local files = dofile('ui/filetex.lua')
exercise(function(id) return files.packHandle('test', 'items/' .. id) end, files.pump, files.release)
for id = 1, 3 do assert(not files.queuedPackHandle('test', 'stable/' .. id)) end
files.pump()
assert(retained() == 2, 'portrait budget')
files.pump()
assert(retained() == 3 and files.queuedPackHandle('test', 'stable/1'))
assert(not files.queuedPackHandle('test', 'stable/4'))
files.release()
files.pump()
assert(retained() == 0, 'pending portrait was loaded after unload')
print('DLAC icon ownership passed')
