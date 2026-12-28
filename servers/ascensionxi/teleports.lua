--[[
    dlac/servers/ascensionxi/teleports.lua -- where AscensionXI's teleport
    items go when it differs from feature\useitem's shared table. HAND-
    MAINTAINED, separate from manifest.lua (gen_pack.py generates that one).
    Item ids override shared rows. The additions list extends this pack only.

    Return Ring (15542), AXI-91, December 7 release: Repatriation to the
    nation you serve, not the outpost warp. One charge that is never spent,
    one use an hour, the same 30 s equip wait. The charges and the hour are
    read from the game, so only the destination is written here. The Homing
    Ring stays the outpost warp.
]]--
return {
    [15542] = { dest = 'your home nation', lbl = 'Home nation' },
    -- Zaldon gives both earrings. Reserve /dl t tav for the Tavnazian Ring.
    additions = {
        { id = 16048, name = 'Safehold Earring', dest = 'Safehold',  slot = 'ear2', grp = 'ear', aliases = { 'safehold' } },
        { id = 16049, name = 'Empire Earring',   dest = 'Whitegate', slot = 'ear2', grp = 'ear', aliases = { 'whitegate', 'empire' } },
    },
};
