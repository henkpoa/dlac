--[[
    dlac/servers/ascensionxi/features.lua -- which dlac surfaces exist on AscensionXI
    out of the box. HAND-MAINTAINED, deliberately separate from manifest.lua
    (which gen_pack.py generates and would clobber): flip a surface on here the
    day it is field-tested on this server.

    For tabs/menu, only an explicit false disables; anything unlisted defaults ON. A player
    can re-enable any of these for their character from Menu > Settings >
    Features -- this file is the default, never a wall.

    September 14: Gear Helpers and Hobby Bar enabled for HELM. The helpers
    allowlist keeps other helpers hidden until enabled for AscensionXI.
    October 4: Chocobo (the Digging tab and its Gear Helpers row) enabled,
    fed by the pack's digging module.
    October 5: AutoAcc (its Gear Helpers row and readout), fed by the pack's
    telemetry module. Turn it off here if its field round finds a fault.
    October 10: the Job Helpers tab, with DNC Status as its only helper (fed
    by the pack's dncstatus module). The `jobhelpers` list names the helper
    folders this server loads; /dl jh names the ones it leaves out.
    October 15: Fishing (its Gear Helpers row and the Hobby bar's Fishing
    tab), fed by the pack's fishing module and data/fishdb.lua.
    October 15: MaxMP (its Gear Helpers row and panel). The engine needed
    nothing new for this server; batteries are the MP pieces in your bags
    and wardrobes, so a copy left in the Gear Vault is not one.
    October 25: Divine Elements, the Paladin's Divine Fury helper (what the
    divine elements on the weapon give, and what each level 2 property
    costs); read-only, like DNC Status.
    December 27: Wishlist for Gear Planner imports. Field checked on the
    AscensionXI test shard, including the second copy of a planned pair.
]]--
return {
    tabs = {
        gearhelpers = true,
        jobhelpers  = true,
        stable      = true,
    },
    menu = {
        lockstyle = true,
        macrobook = true,
        hobbybar  = true,
        teleports = true,
        nm        = false,
        wishlist  = true,
    },
    -- Also controls the shared hobby bar. Add helpers as they are enabled.
    helpers = { helm = true, choco = true, autoacc = true, fish = true, maxmp = true },
    jobhelpers = { ['dnc-status'] = true, ['divine-elements'] = true },
};
