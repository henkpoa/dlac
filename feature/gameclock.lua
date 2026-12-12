-- The client's own UTC stamp: the server's clock as the client tracks it.
--
-- A status timer and an item's ready time are moments on the SERVER's clock, so
-- they are read against this, never os.time(). A PC 42 s behind the server
-- showed 1:12 on an Unbroken Rhythm stack with 30 s left (AXI-307). tTimers,
-- XIUI and tCrossBar read the same stamp behind the same signature.
local M = {};

M.SIG        = '8B0D????????8B410C8B49108D04808D04808D04808D04C1C3';
M.VANA_EPOCH = 0x3C307D70;

-- Seams (the suite replaces them).
M._find = function() return ashita.memory.find('FFXiMain.dll', 0, M.SIG, 0x02, 0); end;
M._u32  = function(addr) return ashita.memory.read_uint32(addr); end;

local site = nil;   -- where the client's code names the clock; false = not in this client

-- Epoch seconds on the server's clock, or nil when the signature is not in this
-- client or the clock is not set yet (the title screen). The pointer is followed
-- on every read: it is still 0 before the first zone-in.
function M.utc()
    if site == nil then
        local ok, found = pcall(M._find);
        site = (ok and type(found) == 'number' and found ~= 0) and found or false;
    end
    if site == false then return nil; end
    local stamp = nil;
    pcall(function()
        local ptr = M._u32(site);
        if type(ptr) ~= 'number' or ptr == 0 then return; end
        ptr = M._u32(ptr);
        if type(ptr) ~= 'number' or ptr == 0 then return; end
        stamp = M._u32(ptr + 0x0C);
    end);
    if type(stamp) ~= 'number' or stamp <= M.VANA_EPOCH then return nil; end
    return stamp;
end

function M._reset() site = nil; end

return M;
