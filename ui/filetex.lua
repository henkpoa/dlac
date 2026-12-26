--[[
    dlac/filetex.lua -- load PNG files from the addon's assets/ folder as D3D
    textures for imgui.Image / imgui.ImageButton. Its own module because
    gearui sits at the LuaJIT 200-local cap (hard rule 1). handle(name) returns
    a uint32 texture handle (cached; nil if load failed or d3d/ffi unavailable).
]]--

local M = {};

local _fok, ffi = pcall(require, 'ffi');
local _dok, d3d = pcall(require, 'd3d8');
local has = _fok and _dok and ffi ~= nil and d3d ~= nil;

local dev;
if has then
    pcall(function()
        dev = d3d.get_device();
        pcall(ffi.cdef, 'HRESULT __stdcall D3DXCreateTextureFromFileA(IDirect3DDevice8* pDevice, const char* pSrcFile, IDirect3DTexture8** ppTexture);');
    end);
end

local cache = require('dlac\\ui\\iconcache')();
local queue, queued = {}, {};

-- Key is the PNG path relative to addons, without the extension.
local function loadAsset(name)
    if not has or dev == nil then return nil; end
    local entry = cache.get(name);
    if entry then return entry.handle; end
    local ok, texture, handle = pcall(function()
        local path = string.format('%saddons\\%s.png', AshitaCore:GetInstallPath(), name);
        local ptr = ffi.new('IDirect3DTexture8*[1]');
        if ffi.C.D3DXCreateTextureFromFileA(dev, path, ptr) == 0 then   -- S_OK
            local tex = d3d.gc_safe_release(ffi.cast('IDirect3DTexture8*', ptr[0]));
            return tex, tonumber(ffi.cast('uint32_t', tex));
        end
    end);
    return cache.insert(name, ok and texture, handle);
end

function M.handle(name)
    return loadAsset('dlac\\assets\\' .. name);
end

-- Use XIUI's installed FFXI theme when present. No XIUI runtime dependency.
function M.jobHandle(abbr)
    if type(abbr) ~= 'string' or not abbr:match('^%u%u%u$') then return nil; end
    return loadAsset('XIUI\\assets\\jobs\\FFXI\\' .. abbr:lower());
end

-- Pack artwork travels with its catalog when servers/<pack>/ is copied.
function M.packHandle(pack, name)
    return loadAsset('dlac\\servers\\' .. pack .. '\\assets\\' .. name);
end

-- Large collections opt into a shared two-texture frame budget. The queue is
-- drained by M.pump, which dlac.lua's frame beat calls.
function M.queuedPackHandle(pack, name)
    if not has or dev == nil then return nil; end
    local key = 'dlac\\servers\\' .. pack .. '\\assets\\' .. name;
    local entry = cache.get(key);
    if entry then return entry.handle; end
    if not queued[key] and #queue < 512 then
        queued[key] = true;
        queue[#queue + 1] = key;
    end
    return nil;
end

-- Called once per frame by dlac.lua's 'dlac-seed-watch' beat. This module must
-- not register a d3d_present handler of its own: it is first required lazily,
-- from inside a draw (the tray's Teleports icon on the very first frame), and
-- an older Ashita (CatsEyeXI's, May 2025) calls a nil and unloads dlac when a
-- d3d_present handler is ADDED while d3d_present is being dispatched (field
-- report 2026-11-10, v2026.11.10b: "attempt to call a nil value", empty
-- traceback). Removing handlers mid-dispatch, or adding other events, is fine
-- there; adding to the event being dispatched is not.
function M.pump()
    cache.advance();
    for _ = 1, 2 do
        if #queue == 0 then break; end
        local key = table.remove(queue, 1);
        queued[key] = nil;
        loadAsset(key);
    end
end

function M.release()
    cache.release();
    queue, queued = {}, {};
end

return M;
