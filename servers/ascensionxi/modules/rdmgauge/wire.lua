--[[
    ascensionxi/rdmgauge/wire -- the bytes of the Red Mage's slot on
    AscensionXI's job gauge channel (0x1E0 ops 0xD0-0xDF), pure: no Ashita,
    no state. The server's codec is modules/custom/lua/job_gauge_wire.lua in
    the ascensionxi repo; the contract is documentation/custom/
    rdm-blade-gauge.md there. A shared 22-byte vector is pinned in both
    suites.

    The partition is shared by job: the slot is op % 8. Slot 0 is the White
    Mage flower gauge, slot 1 the Dancer status, slot 2 the Paladin, slot 3
    the Ranger, slot 5 the Red Mage (0xD5, 0xDD). Slot 4 is held for another
    job's work that is not on main yet. Each module reads only its own slot's
    ops.

    Why a channel at all: the blade's state lives only on the server. The
    client gets buff icons, never what they hold: not which skillchain
    Skyward Edge gathered, not which element the blade is charged with, not
    whether the enspell on the buff bar is an Enspell III, and not which
    skillchain is in the air to gather. What the client CAN see it reads
    itself and never asks for: its job and the Duelist stance buffs.

    Packet budget (the AutoAcc lesson): one request per zone while the main
    job is Red Mage, and pushes only when something drawn changes. The
    client counts every timer down itself.

    Envelope (every 0x1E0 here): 4-byte packet header, then
      4 u8 op   5 u8 seq   6 u8 status   7 u8 flags   8.. payload
    Little-endian, offsets 0-based into the payload.

    0xD5 SUBSCRIBE  client -> server, payload 4 bytes:
         0 u8 proto (1)   1 u8 mode (1 subscribe, 0 stop)   2 u16 0
    0xD5 reply      server -> client, same seq, status 0 = OK, payload = STATE.
         BUSY (3): more than one subscribe a second; ask again shortly.
         A server without the slot answers BAD_OP (1), UNAVAILABLE (5) or
         nothing.
    0xDD STATE      server -> client push, seq 0, payload = STATE.

    STATE, 22 bytes. Skillchains are the game's ids 1-16 (Transfixion ...
    Darkness at level 4), elements 1-6 (Fire, Ice, Wind, Earth, Thunder,
    Water):
         0 u8  proto (1)        1 u8 job (5 = RDM)
         2 u8  blade state      0 none, 1 a chain held, 2 a charged blade
         3 u8  blade chain      the skillchain held (state 1); else 0
         4 u8  blade level      the level of the chain held, or under the charge
         5 u8  blade element    the charged nuke's element (state 2); else 0
         6 u16 blade spell      the charged nuke's spell id (state 2); else 0
         8 u16 blade seconds    whole seconds left of that state, rounded up
        10 u8  enspell element  Enspell III's element; 0 without one
        11 u8  enspell level    the level of the chain it was made from
        12 u16 enspell seconds  whole seconds left of it, rounded up
        14 u16 enspell total    its whole length in seconds
        16 u8  gather chain     the skillchain Skyward Edge would gather now; 0 none
        17 u8  gather level
        18 u8  gather seconds   whole seconds it can still be gathered, rounded up
        19 u8  flags
        20 u16 rev              (wraps; a push older than the last one is ignored)
    Flag IN_STANCE (0x01): the server sees Duelist's Focus or Trance.
    Flag CHAIN_BLADE (0x02): Chain Blade is on the held skillchain, so the
    next weapon skill takes a piece of it.
]]--

local M = {};

M.PKT = 0x1E0;
M.OP_FIRST, M.OP_LAST = 0xD0, 0xDF;
M.op = { SUBSCRIBE = 0xD5, STATE = 0xDD };
M.PROTO = 1;
M.STATE_SIZE = 22;
M.JOB_RDM = 5;
M.blade = { NONE = 0, CHAIN_HELD = 1, CHARGED = 2 };
M.MAX_CHAIN = 16;     -- the game's last skillchain id
M.MAX_ELEMENT = 6;    -- Fire to Water
M.MAX_LEVEL = 4;
M.status = { OK = 0, BAD_OP = 1, MALFORMED = 2, BUSY = 3, UNAVAILABLE = 5 };
M.flag = {
    IN_STANCE = 0x01,   -- the server sees Duelist's Focus or Trance
    CHAIN_BLADE = 0x02, -- Chain Blade is on the held skillchain
};

local function u16(s, o)
    local a, b = s:byte(o + 1, o + 2);
    return (a or 0) + (b or 0) * 256;
end
M.u16 = u16;

function M.hasFlag(flags, bit) return (flags or 0) % (bit * 2) >= bit; end

-- Is `op` this slot's?
function M.ours(op) return op == M.op.SUBSCRIBE or op == M.op.STATE; end

-- The byte table AddOutgoingPacket takes (first four bytes left for Ashita).
function M.subscribe(seq, on)
    return { 0, 0, 0, 0, M.op.SUBSCRIBE, seq % 256, 0, 0, M.PROTO, on and 1 or 0, 0, 0 };
end

-- { op, seq, status, flags, payload } of an incoming 0x1E0 string, or nil.
function M.incoming(data)
    if type(data) ~= 'string' or #data < 8 then return nil; end
    local size = math.floor(u16(data, 0) / 512) * 4;
    if size < 8 or size > #data then size = #data; end
    return { op = data:byte(5), seq = data:byte(6), status = data:byte(7), flags = data:byte(8),
             payload = data:sub(9, size) };
end

local function capped(value, max) value = value or 0; return value > max and 0 or value; end

-- A STATE payload as a table, or nil (short, or a protocol this client
-- does not read). Every field is clamped: a chain, element or level the art
-- has no picture for reads as none.
function M.state(p)
    if type(p) ~= 'string' or #p < M.STATE_SIZE then return nil; end
    if p:byte(1) ~= M.PROTO then return nil; end
    local blade = p:byte(3) or 0;
    if blade > 2 then blade = 0; end
    local s = {
        job            = p:byte(2),
        blade          = blade,
        bladeChain     = capped(p:byte(4), M.MAX_CHAIN),
        bladeLevel     = math.min(p:byte(5) or 0, M.MAX_LEVEL),
        bladeElement   = capped(p:byte(6), M.MAX_ELEMENT),
        bladeSpell     = u16(p, 6),
        bladeSeconds   = u16(p, 8),
        enspellElement = capped(p:byte(11), M.MAX_ELEMENT),
        enspellLevel   = math.min(p:byte(12) or 0, M.MAX_LEVEL),
        enspellSeconds = u16(p, 12),
        enspellTotal   = u16(p, 14),
        gatherChain    = capped(p:byte(17), M.MAX_CHAIN),
        gatherLevel    = math.min(p:byte(18) or 0, M.MAX_LEVEL),
        gatherSeconds  = p:byte(19) or 0,
        flags          = p:byte(20) or 0,
        rev            = u16(p, 20),
    };
    -- A state with nothing in it draws nothing of that part.
    if s.blade == M.blade.CHAIN_HELD and s.bladeChain == 0 then s.blade = M.blade.NONE; end
    if s.blade == M.blade.CHARGED and s.bladeElement == 0 then s.blade = M.blade.NONE; end
    if s.enspellTotal < s.enspellSeconds then s.enspellTotal = s.enspellSeconds; end
    return s;
end

-- The same STATE as the server builds it (tests and the demo).
function M.encodeState(s)
    local function b(v) v = math.floor(tonumber(v) or 0); if v < 0 then v = 0; end; return string.char(math.min(255, v)); end
    local function w(v) v = math.floor(tonumber(v) or 0); if v < 0 then v = 0; end
        v = math.min(65535, v); return string.char(v % 256, math.floor(v / 256)); end
    local function rev(v) v = math.floor(tonumber(v) or 0) % 65536; return string.char(v % 256, math.floor(v / 256)); end
    return b(M.PROTO) .. b(s.job or M.JOB_RDM) .. b(s.blade) .. b(s.bladeChain)
        .. b(s.bladeLevel) .. b(s.bladeElement) .. w(s.bladeSpell) .. w(s.bladeSeconds)
        .. b(s.enspellElement) .. b(s.enspellLevel) .. w(s.enspellSeconds) .. w(s.enspellTotal)
        .. b(s.gatherChain) .. b(s.gatherLevel) .. b(s.gatherSeconds) .. b(s.flags)
        .. rev(s.rev);
end

-- A whole server frame, as Ashita would hand it over (tests).
function M.s2cFrame(op, seq, status, payload)
    local body = string.char(op, seq % 256, status or 0, 0) .. (payload or '');
    local words = math.floor((4 + #body + 3) / 4);
    local size = words * 512 + M.PKT;
    local frame = string.char(size % 256, math.floor(size / 256) % 256, 0, 0) .. body;
    return frame .. string.rep('\0', words * 4 - #frame);
end

-- Is rev `a` newer than `b`, across the 16-bit wrap?
function M.newer(a, b)
    if b == nil then return true; end
    local d = (a - b) % 65536;
    return d ~= 0 and d < 32768;
end

return M;
