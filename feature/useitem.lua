--[[
    dlac/useitem.lua

    Timed enchantment commands -- equip, wait out the equip delay, /item:
        /dl p              lock Ring2, equip the Provenance Ring, use it (panic escape).
        /dl w              same with the Warp Ring (shorter delay).
        /dl lift           same with AscensionXI's Lifter's Ring: home on the
                           first use, back to the spot you left on the second.
        /dl iw             use an Instant Warp scroll from Inventory -- a USABLE
                           item, not an enchantment: no equip, no lock, no wait.
        /dl ir             same with an Instant Retrace scroll -- back to your
                           Campaign nation (the server refuses it without an
                           allegiance; that message is the server's to give).
        /dl c              lock Neck, equip the Chocobo Whistle, call the chocobo.
        /dl sprint         lock Feet, equip the Sprinter's Shoes, use them
                           (Quickening: you run faster for a while).
        /dl shirt          lock Body, equip the Shadow Lord Shirt, teleport to
                           Castle Zvahl Keep (server-gated on having visited).
        /dl nexus          lock Back, equip the Nexus Cape, teleport to your
                           PARTY LEADER (server-gated: leader in a valid zone
                           you have visited, not in a Mog House, not yourself
                           -- all refusals are the server's messages).
        /dl t <where>      lock the matching item's slot (earrings Ear2, rings
                           Ring2, caps Head, stables gear Neck, suits Body),
                           equip it, use it. <where> matches a destination or
                           alias (norg, jeuno, sandy, holla, maat, ducal,
                           purgonorgo...); when several items share a
                           destination the one you OWN wins (readiest first);
                           an ambiguous query lists the options, no argument
                           lists every destination.
        /dl xp <ring>      lock Ring2, equip the matching EXPERIENCE ring, use it
                           (empress, emperor, resolution, chariot, expertise,
                           anniversary, kupofried, allied, caliber, echad,
                           anchor, star, venture). Same
                           countdown machinery; the GUI menu lists only the ones
                           you own.
        /dl p|w|lift|c|sprint|shirt|t|xp off   cancel the pending use and release the slot.
        /dl lift off       with nothing pending this is lift-off: it uses the
                           Lifter's Ring like /dl lift. With a use pending it
                           cancels, like every other off.

    Readiness is read from the GAME, not guessed: an enchanted item's Extra data
    carries its last-use timestamp (offset 5) and -- for Flags == 5 equipment --
    the equip timestamp (offset 9), both against the client's UTC clock (the same
    state that turns the item blue in the menu). We poll the equipped slot and
    fire the moment the game says usable. The configured wait only remains as the
    FALLBACK when the clock or the item can't be read (then we fire blind on the
    timer, exactly the old behavior). Decode layout is tCrossBar's, via XIUI's
    itemrecast.lua -- both field-proven on this client. SE quirk (field-verified):
    the displayed 0 is still a live second, so we hold fire ~1.2s past it.
    Two seconds before the /item goes out, a yellow "Stop moving" line: moving
    interrupts the use, so you run until it shows (WARN_LEAD, 2026-11-10).

    Runs in the ADDON state: native /equip + /item bypass LuaAshitacast; the
    engine lock (/dl lock <slot>) stops dlac dispatch from swapping the piece back
    out mid-countdown, and /lac disable <slot> covers hand-written profile code.
]]--

local _cfok, _cfmt = pcall(require, 'dlac\\chatfmt');
local print = (_cfok and type(_cfmt) == 'table' and type(_cfmt.print) == 'function') and _cfmt.print or print;
local _stok, struct = pcall(require, 'struct');
-- THE equipped-item resolution + equip-bag list (issue #70).
local oracle = require('dlac\\gear\\gearoracle');

local M = {};

-- One-word shortcuts: a single item each, no query to resolve.
-- The Chocobo Whistle's equip delay is NOT field-measured yet -- 15 is a guess,
-- and it only ever costs anything on the blind path (clock unreadable); the
-- game-clock poll below fires at the true moment as it does for the rest.
local ITEMS = {
    p = { name = 'Provenance Ring',  slot = 'ring2', wait = 20 },  -- 15s equip delay + margin
    w = { name = 'Warp Ring',        slot = 'ring2', wait = 12 },  --  8s equip delay + margin
    -- AscensionXI's Lifter's Ring, named after Lift, the player who asked
    -- for it (item 26582, the Courier's Ring until 2026-11-16, in that
    -- server's client DAT only, so only an AscensionXI character can own
    -- it). One ring, two
    -- legs: the first use warps you to your Home Point and saves the spot
    -- you stood on, the second takes you back. Which leg is next is the
    -- server's state, so the verb names both. Warp Ring's timing (8s equip
    -- delay). No id pin: the name is matched as the client spells it, and
    -- another server may give 26582 to something else.
    lift = { name = "Lifter's Ring", slot = 'ring2', wait = 12,
          verb = 'warping home, or back to the spot you left' },
    c = { name = 'Chocobo Whistle',  slot = 'neck',  wait = 15,    -- delay unknown; clock rules
          verb = 'calling your chocobo' },
    -- Sprinter's Shoes (AXI-138, WarpedChaos 2026-11-17): Quickening, a run
    -- speed boost. Feet, 15s equip delay like the Provenance Ring, 15
    -- charges, 5 min between uses (AscensionXI item_usable 15754, checked
    -- 2026-11-19). No id pin, the Lifter's Ring shape.
    sprint = { name = "Sprinter's Shoes", slot = 'feet', wait = 20,
          verb = 'casting Quickening on you' },
    shirt = { name = 'Shadow Lord Shirt', slot = 'body', wait = 34,   -- 30s equip delay + margin
          verb = 'teleporting to Castle Zvahl Keep' },
    nexus = { name = 'Nexus Cape',   slot = 'back',  wait = 34,   -- 30s equip delay (item_usable) + margin
          verb = 'teleporting to your party leader' },
};

-- Teleport earrings + teleport rings + the utility family (CatsEyeXI): 30s
-- equip delay + margin for ALL of them (item_usable useDelay = 30 on every
-- entry, verified against the server sql 2026-07-23). One list so /dl t
-- resolves ANY destination; grp splits the GUI's cascading submenus ('ear' /
-- 'ring' keep dim not-owned rows as destination reminders; 'util' rows are
-- owned-only -- Henrik, 2026-07-23). aliases are matched exact -> prefix ->
-- substring; keep them lowercase. lbl = short menu label when dest runs past
-- the ~12 chars the label column holds. Entries with an id resolve their
-- client-exact name at load (the apostrophe items need it); slots verified
-- against item_equipment slot masks.
-- Obtainability (wiki, Henrik 2026-07-23): the town earrings come from
-- Marceo's Guttable Fish; Dem/Holla/Mea rings can be bought with Domain
-- Shards.
local TELE_WAIT = 34;
local TELEPORTS = {
    { name = 'Nashmau Earring',    dest = 'Nashmau',    slot = 'ear2', grp = 'ear', aliases = { 'nashmau' } },
    { name = 'Norg Earring',       dest = 'Norg',       slot = 'ear2', grp = 'ear', aliases = { 'norg' } },
    -- Kazham rides between Norg and Jeuno (Elshimo neighbors) -- added 07-23
    -- with the utility batch; same Guttable Fish source as the rest.
    { name = 'Kazham Earring',     dest = 'Kazham',     slot = 'ear2', grp = 'ear', aliases = { 'kazham' }, id = 16046 },
    { name = 'Duchy Earring',      dest = 'Jeuno',      slot = 'ear2', grp = 'ear', aliases = { 'jeuno', 'duchy' } },
    { name = 'Rabao Earring',      dest = 'Rabao',      slot = 'ear2', grp = 'ear', aliases = { 'rabao' } },
    { name = 'Selbina Earring',    dest = 'Selbina',    slot = 'ear2', grp = 'ear', aliases = { 'selbina' } },
    { name = 'Mhaura Earring',     dest = 'Mhaura',     slot = 'ear2', grp = 'ear', aliases = { 'mhaura' } },
    { name = 'Kingdom Earring',    dest = "San d'Oria", slot = 'ear2', grp = 'ear', aliases = { 'sandoria', 'sandy', 'sand', 'san', 'kingdom' } },
    { name = 'Federation Earring', dest = 'Windurst',   slot = 'ear2', grp = 'ear', aliases = { 'windurst', 'windy', 'wind', 'federation' } },
    { name = 'Republic Earring',   dest = 'Bastok',     slot = 'ear2', grp = 'ear', aliases = { 'bastok', 'republic' } },
    -- The six crag/teleport rings (Henrik's order, 2026-07-19). dest is the
    -- classic Teleport name -- that IS the destination the enchant casts.
    { name = 'Holla Ring',         dest = 'Holla',      slot = 'ring2', grp = 'ring', aliases = { 'holla' } },
    { name = 'Dem Ring',           dest = 'Dem',        slot = 'ring2', grp = 'ring', aliases = { 'dem' } },
    { name = 'Mea Ring',           dest = 'Mea',        slot = 'ring2', grp = 'ring', aliases = { 'mea' } },
    { name = 'Yhoat Ring',         dest = 'Yhoat',      slot = 'ring2', grp = 'ring', aliases = { 'yhoat' } },
    { name = 'Altep Ring',         dest = 'Altep',      slot = 'ring2', grp = 'ring', aliases = { 'altep', 'altepa' } },
    { name = 'Vahzl Ring',         dest = 'Vahzl',      slot = 'ring2', grp = 'ring', aliases = { 'vahzl' } },
    -- ------------------------------------------------------------------
    -- The utility family (Henrik, 2026-07-23): every other equippable
    -- teleport enchant the server carries (scripts/items sweep). All grp
    -- 'util' -- one "Other Teleports" cascade, owned rows only. Weapons
    -- (Warp Cudgel, the [S] Retrace staves) are deliberately OUT: equipping
    -- a main weapon wipes TP. Server-only earrings come from the active pack.
    -- Maat's Cap keeps +7 all stats (item_mods) -- the ONLY entry that is
    -- real gear, so it alone stays visible in the set-building picker
    -- (keepInPicker; everything else is DEF 1-2 trinketry the travel filter
    -- rightly hides).
    { name = "Maat's Cap",         dest = "Ru'Lude Gardens", lbl = "Ru'Lude", slot = 'head', grp = 'util', aliases = { 'maat', 'maats', 'rulude' }, id = 15194, keepInPicker = true },
    { name = "Ducal Guard's Ring", dest = "Ru'Lude Gardens", lbl = "Ru'Lude", slot = 'ring2', grp = 'util', aliases = { 'ducal' }, id = 14657 },
    -- CoP 8-1 completion reward (wiki, Henrik 2026-07-23).
    { name = 'Tavnazian Ring',     dest = 'Tavnazia',        slot = 'ring2', grp = 'util', aliases = { 'tavnazia' }, id = 14672 },
    { name = 'Nomad Cap',          dest = 'your home nation', lbl = 'Home nation', slot = 'head', grp = 'util', aliases = { 'nomad' }, id = 16119 },
    { name = 'Moogle Cap',         dest = 'your home nation', lbl = 'Home nation', slot = 'head', grp = 'util', aliases = { 'moogle' }, id = 16118 },
    -- On stock LSB the Return and Homing Rings cast the same outpost warp
    -- (scripts verified 07-23) and differ only in charges (10 vs 30). A
    -- server can send one elsewhere through its pack's teleports.lua:
    -- AscensionXI's Return Ring repatriates you (AXI-91).
    { name = 'Return Ring',       dest = 'the outpost',     lbl = 'Outpost', slot = 'ring2', grp = 'util', aliases = { 'return' }, id = 15542 },
    { name = 'Homing Ring',        dest = 'the outpost',     lbl = 'Outpost', slot = 'ring2', grp = 'util', aliases = { 'homing' }, id = 15541 },
    { name = 'Olduum Ring',        dest = 'Wajaom Woodlands', lbl = 'Wajaom', slot = 'ring2', grp = 'util', aliases = { 'olduum', 'wajaom' }, id = 15769 },
    -- The [S] Recall rings (Campaign).
    { name = 'Jugner Ring',        dest = 'Jugner [S]',      slot = 'ring2', grp = 'util', aliases = { 'jugner' }, id = 15841 },
    { name = 'Pashhow Ring',       dest = 'Pashhow [S]',     slot = 'ring2', grp = 'util', aliases = { 'pashhow' }, id = 15842 },
    { name = 'Meriphataud Ring',   dest = 'Meriphataud [S]', lbl = 'Meriph. [S]', slot = 'ring2', grp = 'util', aliases = { 'meriphataud', 'meri' }, id = 15843 },
    -- Chocobo stables: the three nation neck pieces + the Jeuno cap.
    { name = 'Black Chocobo Cap',        dest = 'Jeuno stables',      lbl = 'Jeuno',      slot = 'head', grp = 'util', aliases = { 'blackchocobo' }, id = 25585 },
    { name = 'Kingdom Stables Collar',   dest = "San d'Oria stables", lbl = "San d'Oria", slot = 'neck', grp = 'util', aliases = { 'collar' }, id = 13179 },
    { name = 'Republic Stables Medal',   dest = 'Bastok stables',     lbl = 'Bastok',     slot = 'neck', grp = 'util', aliases = { 'medal' }, id = 13180 },
    { name = 'Federation Stables Scarf', dest = 'Windurst stables',   lbl = 'Windurst',   slot = 'neck', grp = 'util', aliases = { 'scarf' }, id = 13181 },
    -- Destination depends on the zone you use it in (the server's
    -- tidalDestinations map) -- BODY slot here, not retail's pendant slot.
    -- Bought with Obsidian Fragments on ACE/CW (wiki, Henrik 2026-07-23).
    { name = 'Tidal Talisman',     dest = 'the coast',       lbl = 'Coast', slot = 'body', grp = 'util', aliases = { 'tidal' }, id = 11290 },
    -- Brigand's Eyepatch (a player's item card, relayed 2026-08-06): Enchantment
    -- "Teleport" (Norg), Lv.50 all jobs, [20:00, 0:15] -- the ONLY entry in
    -- the family whose use delay is 15s and not 30, hence its own wait (the
    -- Provenance Ring's 15+margin). It shares Norg with the Norg Earring, so
    -- '/dl t norg' resolves by ownership like the other shared destinations;
    -- the row's own command is the unambiguous 'eyepatch'. keepInPicker with
    -- Maat's Cap: real gear (MP+15 CHR+3 Water+10 and "Expert Angler"+2 --
    -- fishdb gearBonus 28443), which set building must keep offering.
    { name = "Brigand's Eyepatch", dest = 'Norg', slot = 'head', grp = 'util', aliases = { 'eyepatch', 'brigand', 'brigands' }, id = 28443, wait = 20, keepInPicker = true },
    -- The HQ seasonal swimsuits (Celestial Nights / Sunbreeze): one per
    -- race+gender (RSE), all -> Purgonorgo Isle -- owned-only rows mean you
    -- see just yours. Wyrmking Suit +1 and Cumulus Masque +1 ride the same
    -- event family but land elsewhere (server scripts, 07-23).
    { name = 'Custom Gilet +1',    dest = 'Purgonorgo', slot = 'body', grp = 'util', aliases = { 'purgonorgo', 'beach' }, id = 11273 },
    { name = 'Custom Top +1',      dest = 'Purgonorgo', slot = 'body', grp = 'util', aliases = { 'purgonorgo', 'beach' }, id = 11274 },
    { name = 'Magna Gilet +1',     dest = 'Purgonorgo', slot = 'body', grp = 'util', aliases = { 'purgonorgo', 'beach' }, id = 11275 },
    { name = 'Magna Top +1',       dest = 'Purgonorgo', slot = 'body', grp = 'util', aliases = { 'purgonorgo', 'beach' }, id = 11276 },
    { name = 'Wonder Maillot +1',  dest = 'Purgonorgo', slot = 'body', grp = 'util', aliases = { 'purgonorgo', 'beach' }, id = 11277 },
    { name = 'Wonder Top +1',      dest = 'Purgonorgo', slot = 'body', grp = 'util', aliases = { 'purgonorgo', 'beach' }, id = 11278 },
    { name = 'Savage Top +1',      dest = 'Purgonorgo', slot = 'body', grp = 'util', aliases = { 'purgonorgo', 'beach' }, id = 11279 },
    { name = 'Elder Gilet +1',     dest = 'Purgonorgo', slot = 'body', grp = 'util', aliases = { 'purgonorgo', 'beach' }, id = 11280 },
    { name = 'Wyrmking Suit +1',   dest = 'Riverne #B01', slot = 'body', grp = 'util', aliases = { 'wyrmking', 'riverne' }, id = 25757 },
    { name = 'Cumulus Masque +1',  dest = 'Reisenjima',   slot = 'head', grp = 'util', aliases = { 'cumulus', 'reisenjima' }, id = 10385 },
};
-- id-pinned entries resolve their CLIENT name at load: catalog/API names drop
-- apostrophes ("Maats Cap") while /equip and the bag scan need the exact
-- client string ("Maat's Cap") -- the hardcoded-names-must-pin-ids law (HELM
-- hats, 2026-07-22). The literals above are only the headless fallback; same
-- pattern as SCROLLS below.
local function resolveTeleportName(t)
    if t.id ~= nil then
        pcall(function()
            local r = AshitaCore:GetResourceManager():GetItemById(t.id);
            local nm = (r ~= nil and r.Name ~= nil) and r.Name[1] or nil;
            if type(nm) == 'string' and #nm > 0 then t.name = nm; end
        end);
    end
end

for _, t in ipairs(TELEPORTS) do resolveTeleportName(t); end

-- Where the active server sends an item differently, its pack says so by item
-- id (servers\<id>\teleports.lua). serverpack.init() runs before this module
-- loads, so the menu rows built below already carry the change.
pcall(function()
    local changes = require('dlac\\gear\\serverpack').teleports();
    if type(changes) ~= 'table' then return; end
    for _, t in ipairs(TELEPORTS) do
        local change = (t.id ~= nil) and changes[t.id] or nil;
        if type(change) == 'table' then
            for field, value in pairs(change) do t[field] = value; end
        end
    end
    -- Copy each extra row so name resolution leaves the cached pack intact.
    for _, row in ipairs(changes.additions or {}) do
        local t = {};
        for field, value in pairs(row) do t[field] = value; end
        resolveTeleportName(t);
        TELEPORTS[#TELEPORTS + 1] = t;
    end
end);

-- Experience bands/rings (Henrik): equip Ring2, wait out the equip delay, use
-- -- exactly the teleport machinery. `dest` doubles as the short label the
-- list/menu shows; bonus rides along for the menu label. Only OWNED ones
-- appear in the GUI menu (you can't have them all). Fallback wait = 10s equip
-- delay + margin -- entries whose server useDelay is longer carry their own
-- wait; the game-clock poll fires at the true moment as always. Bonuses are
-- CatsEyeXI's item scripts, NOT retail; only DEDICATION (true exp) rings
-- belong here -- the capacity-point rings (Trizek, Endorsement, Facility,
-- Capacity, Vocation) grant COMMITMENT, which is not exp on this server.
-- Venture Ring included by maintainer ruling (2026-07-21); capacity/commitment
-- rings stay excluded.
local XP_WAIT = 15;
local EXPRINGS = {
    { name = 'Empress Band',     dest = 'Empress',     bonus = '+50%',  aliases = { 'empress' } },
    { name = 'Emperor Band',     dest = 'Emperor',     bonus = '+50%',  aliases = { 'emperor' } },
    { name = 'Resolution Ring',  dest = 'Resolution',  bonus = '+50%',  aliases = { 'resolution', 'reso' } },
    { name = 'Chariot Band',     dest = 'Chariot',     bonus = '+75%',  aliases = { 'chariot' } },
    { name = 'Expertise Ring',   dest = 'Expertise',   bonus = '+75%',  aliases = { 'expertise' } },
    { name = 'Anniversary Ring', dest = 'Anniversary', bonus = '+100%', aliases = { 'anniversary', 'anni' },
      wait = 20 },   -- 15s equip delay (item_usable), not the usual 10
    { name = "Kupofried's Ring", dest = 'Kupofried',   bonus = '+100%', aliases = { 'kupofried', 'kupo' } },
    { name = 'Allied Ring',      dest = 'Allied',      bonus = '+150%', aliases = { 'allied' } },
    { name = 'Caliber Ring',     dest = 'Caliber',     bonus = '+150%', aliases = { 'caliber' } },
    { name = 'Echad Ring',       dest = 'Echad',       bonus = '+150%', aliases = { 'echad' } },
    -- AscensionXI's EXP bank: the Echad Ring's item (27556), renamed in that
    -- server's client DAT, so only an AscensionXI character can own it. No
    -- bonus: one use arms it, disarms it or pays the banked EXP out, as the
    -- server decides. Its 5s equip delay fits inside XP_WAIT.
    { name = 'Anchor Ring',      dest = 'Anchor',      aliases = { 'anchor' },
      verb = 'using it (it arms, disarms or pays out your banked EXP)' },
    -- AscensionXI's Star Band (item 26583, in that server's client DAT only,
    -- so only an AscensionXI character can own it). A switch, not a charge:
    -- one use turns its +30% on, the next turns it off, and which comes next
    -- is the server's state, so the verb names both. Matched by its client
    -- name with no id pin, like the Anchor Ring. Its 5s equip delay fits
    -- inside XP_WAIT.
    { name = 'Star Band',        dest = 'Star',        bonus = '+30%',  aliases = { 'star' },
      verb = 'switching its +30% exp bonus on or off' },
    { name = 'Venture Ring',     dest = 'Venture',     bonus = '+100% VP', aliases = { 'venture' } },   -- Venture POINT bonus, not exp (field-confirmed 07-21)
};

local SLOT_ID = { ring2 = 0x0E, ear2 = 0x0C, neck = 0x09, body = 0x05, back = 0x0F, head = 0x04, feet = 0x08 };   -- native equip-slot indexes

-- Usable travel scrolls: /item straight from Inventory -- no equip, no slot
-- lock, no delay. /item works from Inventory ONLY, which the menu's avail flag
-- already expresses (scrolls can't sit in wardrobes, so avail=true is exactly
-- "in Inventory"). iw warps home; ir returns you to your Campaign nation (the
-- server refuses it without an allegiance -- its message, not ours). The
-- canonical names come from the client resource so the bag scan and the /item
-- command can never drift from what the game calls it; the literals are only
-- the headless fallback.
local SCROLLS = {
    iw = { id = 4181, name = 'Instant Warp',    verb = 'warping home' },
    ir = { id = 5428, name = 'Instant Retrace', verb = 'returning to your Campaign nation' },
};
for _, sc in pairs(SCROLLS) do
    pcall(function()
        local r = AshitaCore:GetResourceManager():GetItemById(sc.id);
        local nm = (r ~= nil and r.Name ~= nil) and r.Name[1] or nil;
        if type(nm) == 'string' and #nm > 0 then sc.name = nm; end
    end);
end

-- Seconds to hold fire past the first measured remaining==0 (the SE quirk: the
-- displayed 0 is still a live second). 1.2 still fired early at times in the
-- field (Henrik, 07-14) -- 1.7 is that plus his requested half second.
local ZERO_HOLD = 1.7;

-- Seconds of warning before the /item goes out (Henrik, 2026-11-10). Moving
-- interrupts the use, so you can run until this line, then stop. One yellow
-- line per use, timed to the moment fire() will really happen (fireEta).
local WARN_LEAD = 2;

local state = nil;   -- { name, slot, useAt, stage, releaseAt, nextPoll, measured, zeroAt, lastRem, tickAt, warned }

local function queue(cmd)
    pcall(function() AshitaCore:GetChatManager():QueueCommand(1, cmd); end);
end

local function release(slot)
    queue('/dl lock ' .. slot .. ' off');
    queue('/lac enable ' .. slot);
end

-- ---------------------------------------------------------------------------
-- Game-clock readiness (tCrossBar / XIUI itemrecast decode).
-- ---------------------------------------------------------------------------
local VANA_OFFSET = 0x3C307D70;
local _timePtr = nil;
local function gameNow()
    if _timePtr == nil then
        pcall(function()
            local p = ashita.memory.find('FFXiMain.dll', 0,
                '8B0D????????8B410C8B49108D04808D04808D04808D04C1C3', 0x02, 0);
            if p == 0 then return; end
            local ptr = ashita.memory.read_uint32(p);
            if ptr == 0 then return; end
            ptr = ashita.memory.read_uint32(ptr);
            if ptr ~= 0 then _timePtr = ptr; end
        end);
        if _timePtr == nil then return 0; end
    end
    local t = 0;
    pcall(function() t = ashita.memory.read_uint32(_timePtr + 0x0C) or 0; end);
    return t;
end

-- Remaining seconds until the item equipped in def.slot is usable.
-- Returns: seconds (0 = usable NOW), or nil when unreadable (slot empty / wrong
-- item still swapping in / clock unavailable) -- the caller falls back to the timer.
local function readiness(def)
    if not _stok then return nil; end
    local rem = nil;
    pcall(function()
        -- Packed-index decode lives in gearoracle (issue #70); we read the worn
        -- item's charge timestamps (Extra) + Flags below.
        local w = oracle.wornItem(SLOT_ID[def.slot]);
        if w == nil then return; end
        local item = w.item;
        if item == nil or item.Id == nil or item.Id == 0 then return; end
        local res = AshitaCore:GetResourceManager():GetItemById(item.Id);
        local nm = res ~= nil and res.Name ~= nil and res.Name[1] or nil;
        if nm == nil or string.lower(nm) ~= string.lower(def.name) then return; end
        local now = gameNow();
        if now == 0 then return; end
        local r = 0;
        if type(item.Extra) == 'string' and #item.Extra >= 12 then
            local useT = struct.unpack('I', item.Extra, 5) or 0;
            if useT > 0 then r = math.max(r, (useT + VANA_OFFSET) - now); end
            if item.Flags == 5 then                    -- enchanted equipment: equip delay
                local eqT = struct.unpack('I', item.Extra, 9) or 0;
                if eqT > 0 then r = math.max(r, (eqT + VANA_OFFSET) - now); end
            end
        end
        rem = r;
    end);
    return rem;
end

local function start(def, verb, cancelHint)
    if state ~= nil and state.slot ~= def.slot then
        release(state.slot);                           -- switching item type: free the old slot
    end
    queue('/dl lock ' .. def.slot .. ' on');
    queue('/lac disable ' .. def.slot);
    queue('/equip ' .. def.slot .. ' "' .. def.name .. '"');
    state = {
        name = def.name, slot = def.slot, stage = 'wait', verb = verb,
        cancel = cancelHint,                           -- the exact abort command (GUI stop button)
        useAt = os.clock() + def.wait,                 -- fallback timer only
        nextPoll = os.clock() + 1.0,                   -- give /equip a moment to land
        measured = false,
    };
    print(string.format('[dlac] %s equipped in %s -- %s when the game says ready (~%ds)  (%s cancels)',
        def.name, def.slot, verb, def.wait, cancelHint));
end

local function cancel()
    if state == nil then print('[dlac] nothing pending.'); return; end
    print('[dlac] ' .. state.name .. ' use cancelled -- ' .. state.slot .. ' released.');
    local slot = state.slot;
    state = nil;
    release(slot);
end

-- Resolve a query against a list (teleports or exp rings): exact alias, then
-- alias/destination prefix, then substring across alias/destination/item
-- name. One hit = go; several = the caller lists them; none = nil.
local function findTeleports(list, q)
    local exact, prefix, sub = {}, {}, {};
    for _, t in ipairs(list) do
        local hitE, hitP, hitS = false, false, false;
        local hay = { string.lower(t.dest), string.lower(t.name) };
        for _, a in ipairs(t.aliases) do hay[#hay + 1] = a; end
        for _, h in ipairs(hay) do
            if h == q then hitE = true; end
            if string.sub(h, 1, #q) == q then hitP = true; end
            if string.find(h, q, 1, true) ~= nil then hitS = true; end
        end
        if hitE then exact[#exact + 1] = t; end
        if hitP then prefix[#prefix + 1] = t; end
        if hitS then sub[#sub + 1] = t; end
    end
    if #exact > 0 then return exact; end
    if #prefix > 0 then return prefix; end
    return sub;
end

-- Destination listing. Duplicate dests collapse (the eight Purgonorgo suits
-- are ONE destination to the reader); withNames instead keeps every item and
-- tags the ones whose dest repeats in the list ("Ru'Lude Gardens (Maat's
-- Cap)") -- that form is for ambiguity messages, where the items must stay
-- tellable apart.
local function listTeleports(items, withNames)
    local parts = {};
    if withNames then
        local dcount = {};
        for _, t in ipairs(items) do dcount[t.dest] = (dcount[t.dest] or 0) + 1; end
        for _, t in ipairs(items) do
            parts[#parts + 1] = (dcount[t.dest] > 1) and (t.dest .. ' (' .. t.name .. ')') or t.dest;
        end
    else
        local seen = {};
        for _, t in ipairs(items) do
            if not seen[t.dest] then seen[t.dest] = true; parts[#parts + 1] = t.dest; end
        end
    end
    return table.concat(parts, ', ');
end

-- When fire() will run, by the same rules the tick uses. Once remaining hit 0
-- it is that moment + ZERO_HOLD. Before that it comes from the game clock: it
-- only counts whole seconds, so the reading is anchored to the poll where the
-- number last changed (tickAt). The fallback timer counts too, because
-- whichever comes first fires.
local function fireEta()
    if state.zeroAt ~= nil then return state.zeroAt + ZERO_HOLD; end
    if state.tickAt ~= nil and state.lastRem ~= nil then
        return math.min(state.useAt, state.tickAt + state.lastRem + ZERO_HOLD);
    end
    return state.useAt;
end

local function warnSoon(now)
    if state.warned then return; end
    local left = fireEta() - now;
    if left > WARN_LEAD then return; end
    state.warned = true;
    local s = string.format('Stop moving -- %s goes off in %ds (%s).',
        state.name, math.max(1, math.floor(left + 0.5)), state.verb or 'using it');
    if _cfok and type(_cfmt) == 'table' and type(_cfmt.warn) == 'function' then
        _cfmt.warn(s);
    else
        print('[dlac] ' .. s);
    end
end

local function fire()
    queue('/item "' .. state.name .. '" <me>');
    print('[dlac] using ' .. state.name .. ' NOW.');
    state.stage = 'used';
    state.releaseAt = os.clock() + 3;                  -- give the use a moment, then unlock
end

ashita.events.register('d3d_present', 'dlac-useitem-tick', function()
    if state == nil then return; end
    local now = os.clock();
    if state.stage == 'wait' then
        if now >= (state.nextPoll or 0) then
            state.nextPoll = now + 0.25;
            local rem = readiness(state);
            if rem ~= nil then
                if not state.measured then
                    state.measured = true;
                    -- the game clock is now authoritative; announce if it disagrees
                    -- with the estimate by more than a couple of seconds
                    local est = state.useAt - now;
                    if math.abs(rem - est) > 2 then
                        print(string.format('[dlac] %s ready in %ds (game clock).', state.name, math.ceil(rem)));
                    end
                end
                -- Note the poll where the whole-second count changed (fireEta's
                -- anchor). A jump UP is a re-equip reset: the countdown starts
                -- over, and so does the warning.
                if rem ~= state.lastRem then
                    if state.lastRem ~= nil and rem > state.lastRem then state.warned = false; end
                    state.lastRem, state.tickAt = rem, now;
                end
                if rem <= 0 then
                    -- SE quirk (field-verified): the displayed 0 is still a live
                    -- second -- the item only becomes usable ~1s after remaining
                    -- hits 0. Hold fire until ZERO_HOLD past the first measured 0
                    -- (1.2 fired early at times in the field -- Henrik, 07-14).
                    if state.zeroAt == nil then state.zeroAt = now; end
                    state.useAt = math.max(state.useAt, state.zeroAt + ZERO_HOLD);   -- keep the fallback honest too
                    warnSoon(now);
                    if now >= state.zeroAt + ZERO_HOLD then fire(); end
                    return;
                end
                state.zeroAt = nil;                               -- bounced back above 0 (re-equip reset)
                -- keep the fallback honest, hold included: if the polls go dark
                -- it fires when the clock would have, not on the 0 itself. And
                -- fireEta reads it, so a fallback guess shorter than the real
                -- delay doesn't drag the warning early.
                state.useAt = math.max(state.useAt, now + rem + ZERO_HOLD);
            end
        end
        -- Every frame, so the line lands on time between polls too.
        if state.stage == 'wait' then warnSoon(now); end
        -- Fallback: fire on the timer when the polls go dark (readiness never
        -- readable, or the item vanished mid-wait). useAt is pushed to the
        -- measured remaining on every good poll, so this can't fire early.
        if state.stage == 'wait' and now >= state.useAt then
            fire();
        end
    elseif state.stage == 'used' and now >= state.releaseAt then
        local slot = state.slot;
        state = nil;
        release(slot);
    end
end);

-- ---------------------------------------------------------------------------
-- Menu data for the GUI (gearui's "Teleports" header dropdown): the same items
-- the commands drive, with live bag state. One container scan per second (the
-- popup reads this every frame). Row: { name, label, cmd, id, owned, avail,
-- where, rem, charges, maxch } -- rem is the RECHARGE remaining (seconds) read
-- from the item's Extra use-timestamp, i.e. "out of charges" while > 0.
-- charges = enchantment charges left on the owned copy (Extra byte 2, same
-- field-proven extdata layout as the timestamps); maxch = the cap from the
-- item resource. charges is nil / maxch 0 when unowned or not charge-tracked.
-- ---------------------------------------------------------------------------
-- ownedOnly rows are dropped from the menu entirely when you don't have one,
-- instead of showing as a dim "not owned" row. The TOP strip is all ownedOnly
-- (Henrik, 2026-07-19: it shows the instant/panic options you can actually
-- reach for, otherwise nothing) and so are the exp rings (you can't have them
-- all -- a wall of "not owned" rows is noise). The teleport earrings/rings
-- keep their unowned rows: they live inside their own cascading submenus now,
-- and there the dim row is the reminder the destination exists.
local MENU = {
    -- Instant Warp scroll rides on TOP (Henrik, 2026-07-17): the instant, free
    -- option should be the first thing you see when you have one.
    { name = SCROLLS.iw.name,     label = 'Instant Warp', cmd = '/dl iw',    ownedOnly = true },
    { name = 'Warp Ring',         label = 'Warp',         cmd = '/dl w',     ownedOnly = true },
    -- Lifter's Ring sits with Warp: it is the same trip home, plus the way
    -- back (2026-11-15). Owned-only like the rest of the strip, so a server
    -- without the item never shows the row.
    { name = "Lifter's Ring",     label = 'Lifter',       cmd = '/dl lift',  ownedOnly = true },
    { name = 'Provenance Ring',   label = 'Provenance',   cmd = '/dl p',     ownedOnly = true },
    { name = 'Chocobo Whistle',   label = 'Chocobo',      cmd = '/dl c',     ownedOnly = true },
    -- Sprinter's Shoes sit beside the Chocobo Whistle: the other way to
    -- travel faster on the spot (AXI-138).
    { name = "Sprinter's Shoes",  label = 'Sprinter',     cmd = '/dl sprint', ownedOnly = true },
    -- Nexus Cape and Shadow Lord Shirt moved OFF the top strip into the "Other
    -- Teleports" cascade (Henrik, 2026-07-26). The top strip is the instant/panic
    -- row -- warp out, call the chocobo -- and these two are ordinary 30s enchant
    -- teleports to a fixed destination, i.e. exactly what that cascade is. They
    -- lead it (grp order follows this table) because they are the two you actually
    -- reach for. Still ownedOnly, still /dl nexus and /dl shirt.
    { name = 'Nexus Cape',        label = 'Party leader', cmd = '/dl nexus', ownedOnly = true, grp = 'util' },
    { name = 'Shadow Lord Shirt', label = 'Zvahl Keep',   cmd = '/dl shirt', ownedOnly = true, grp = 'util' },
    { name = SCROLLS.ir.name,     label = 'Retrace',      cmd = '/dl ir',    ownedOnly = true },
};
-- Earrings, rings and the utility family carry their grp through to the rows:
-- the GUI folds each group into its own cascading submenu ("Teleport
-- Earrings" / "Teleport Rings" / "Other Teleports"). Utility rows are
-- ownedOnly (Henrik, 2026-07-23: show them only when the player actually has
-- them -- a grab-bag of unowned misc is noise, unlike the earring/ring
-- cascades where the dim row is the destination reminder).
for _, t in ipairs(TELEPORTS) do
    MENU[#MENU + 1] = { name = t.name, label = t.lbl or t.dest, cmd = '/dl t ' .. t.aliases[1],
                        grp = t.grp, ownedOnly = (t.grp == 'util') or nil,
                        keepInPicker = t.keepInPicker };
end
-- Exp rings ride the same menu, grp 'xp': the GUI draws them in their own
-- section under the teleports. label = the short name only (Henrik: no
-- percentages in the first column; the bonus still shows in the /dl xp line).
for _, x in ipairs(EXPRINGS) do
    MENU[#MENU + 1] = { name = x.name, label = x.dest,
                        cmd = '/dl xp ' .. x.aliases[1], grp = 'xp', ownedOnly = true };
end
local WANTED = {};
for _, m in ipairs(MENU) do WANTED[string.lower(m.name)] = true; end

-- The Teleports-menu name-set for OTHER modules: { lower(name) -> true } over
-- everything above (scrolls, Warp/Provenance rings, Chocobo Whistle, Shadow
-- Lord Shirt, teleport earrings/rings, exp rings, the utility family).
-- gearui's + Add picker hides these from set building by default -- utility
-- enchantments carry no combat stats and only bloat the slot lists. Entries
-- flagged keepInPicker are EXEMPT: Maat's Cap is +7 all stats on this server
-- (item_mods), real gear that set building must keep offering. WANTED (the
-- bag-scan whitelist) still holds everything.
local PICKER_HIDE = {};
for _, m in ipairs(MENU) do
    if not m.keepInPicker then PICKER_HIDE[string.lower(m.name)] = true; end
end
function M.menuNames() return PICKER_HIDE; end

-- Containers the game lets you EQUIP from (inventory + wardrobes); anything
-- else is owned-but-stored -- the menu paints it red, as everywhere in dlac.
-- The list is the oracle's (issue #70); we index it as a set for the lookup below.
local EQUIP_BAGS = {};
for _, cid in ipairs(oracle.equipBags()) do EQUIP_BAGS[cid] = true; end
local BAG_NAMES = { [0] = 'Inventory', [1] = 'Mog Safe', [2] = 'Storage', [3] = 'Temporary',
                    [4] = 'Mog Locker', [5] = 'Satchel', [6] = 'Sack', [7] = 'Case',
                    [8] = 'Wardrobe', [9] = 'Mog Safe 2', [10] = 'Wardrobe 2', [11] = 'Wardrobe 3',
                    [12] = 'Wardrobe 4', [13] = 'Wardrobe 5', [14] = 'Wardrobe 6',
                    [15] = 'Wardrobe 7', [16] = 'Wardrobe 8' };

-- The in-flight use, for the GUI: nil when idle, else { name, cancel, stage } --
-- the Teleports buttons turn into an ABORT control while this is set (clicking
-- queues .cancel, i.e. '/dl w|p|t off').
function M.pending()
    if state == nil then return nil; end
    return { name = state.name, cancel = state.cancel, stage = state.stage };
end

local _menuAt, _menuRows = 0, nil;
function M.menu()
    if _menuRows ~= nil and os.clock() < _menuAt then return _menuRows; end
    _menuAt = os.clock() + 1.0;
    local found = {};   -- lower(name) -> best instance { id, bag, avail, rem }
    pcall(function()
        local inv = AshitaCore:GetMemoryManager():GetInventory();
        local res = AshitaCore:GetResourceManager();
        local now = gameNow();
        for bag = 0, 16 do
            local max = inv:GetContainerCountMax(bag) or 0;
            for i = 1, max do
                local item = inv:GetContainerItem(bag, i);
                if item ~= nil and item.Id ~= nil and item.Id > 0 and (item.Count or 0) > 0 then
                    local r = res:GetItemById(item.Id);
                    local nm = (r ~= nil and r.Name ~= nil) and r.Name[1] or nil;
                    local key = (nm ~= nil) and string.lower(nm) or nil;
                    if key ~= nil and WANTED[key] then
                        local rem = 0;
                        if _stok and type(item.Extra) == 'string' and #item.Extra >= 8 and now ~= 0 then
                            local useT = struct.unpack('I', item.Extra, 5) or 0;
                            if useT > 0 then rem = math.max(0, (useT + VANA_OFFSET) - now); end
                        end
                        -- Enchantment charges left ride Extra byte 2; the cap comes
                        -- from the item resource. Own pcall: a missing binding must
                        -- not abort the whole scan.
                        local charges, maxch = nil, 0;
                        pcall(function() maxch = r.MaxCharges or 0; end);
                        if maxch > 0 and type(item.Extra) == 'string' and #item.Extra >= 2 then
                            charges = string.byte(item.Extra, 2);
                        end
                        local avail = (EQUIP_BAGS[bag] == true);
                        local cur = found[key];
                        -- prefer an available copy; among equals, the readiest one
                        if cur == nil or (avail and not cur.avail)
                           or (avail == cur.avail and rem < cur.rem) then
                            found[key] = { id = item.Id, bag = bag, avail = avail, rem = rem,
                                           charges = charges, maxch = maxch,
                                           count = item.Count or 0 };
                        end
                    end
                end
            end
        end
    end);
    local rows = {};
    for _, m in ipairs(MENU) do
        local f = found[string.lower(m.name)];
        if f ~= nil or not m.ownedOnly then            -- exp rings, Provenance: owned only
            rows[#rows + 1] = {
                name = m.name, label = m.label, cmd = m.cmd, grp = m.grp,
                id = f and f.id or nil,
                owned = (f ~= nil),
                avail = (f ~= nil) and f.avail or false,
                where = f and (BAG_NAMES[f.bag] or ('bag ' .. tostring(f.bag))) or nil,
                rem = f and f.rem or 0,
                charges = f and f.charges or nil,
                maxch = f and f.maxch or 0,
                count = f and f.count or 0,    -- stack size (scrolls); 1 for equipment
            };
        end
    end
    -- A pack can expose owned utility items kept in its server-side storage.
    pcall(function()
        local recharge = require('dlac\\gear\\serverpack').service('expRingRecharge');
        if recharge and recharge.extendMenu then recharge.extendMenu(rows); end
    end);
    _menuRows = rows;
    return rows;
end

local function argStart(raw)
    if raw == '/dlac' or string.sub(raw, 1, 6) == '/dlac ' then return 7; end
    if raw == '/dl'   or string.sub(raw, 1, 4)  == '/dl '   then return 5; end
    return nil;
end

ashita.events.register('command', 'dlac-useitem', function(e)
    local raw = string.lower(e.command);
    local s = argStart(raw);
    if s == nil then return; end
    local args = {};
    for a in string.gmatch(string.sub(raw, s), '[^%s]+') do args[#args + 1] = a; end
    local sub = args[1];
    if ITEMS[sub] == nil and SCROLLS[sub] == nil and sub ~= 't' and sub ~= 'xp' then return; end
    e.blocked = true;
    local liftOff = sub == 'lift' and args[2] == 'off' and state == nil;
    if not liftOff and (args[2] == 'off' or args[2] == 'cancel' or args[2] == 'stop') then cancel(); return; end

    local sc = SCROLLS[sub];
    if sc ~= nil then
        -- Usable scroll: nothing to equip, nothing to lock, nothing to wait out.
        -- Verify it's in Inventory (the game can't /item from any other bag),
        -- then use it on the spot.
        local inInv, where = false, nil;
        pcall(function()
            local inv = AshitaCore:GetMemoryManager():GetInventory();
            for bag = 0, 16 do
                local max = inv:GetContainerCountMax(bag) or 0;
                for i = 1, max do
                    local item = inv:GetContainerItem(bag, i);
                    if item ~= nil and item.Id == sc.id and (item.Count or 0) > 0 then
                        if bag == 0 then inInv = true; return; end
                        where = where or (BAG_NAMES[bag] or ('bag ' .. tostring(bag)));
                    end
                end
            end
        end);
        if inInv then
            queue('/item "' .. sc.name .. '" <me>');
            print('[dlac] using ' .. sc.name .. ' -- ' .. sc.verb .. '.');
        elseif where ~= nil then
            print('[dlac] your ' .. sc.name .. ' is in ' .. where .. ' -- move it to Inventory to use it.');
        else
            print('[dlac] no ' .. sc.name .. ' owned.');
        end
        return;
    end

    if sub == 't' then
        local q = table.concat(args, ' ', 2);
        if q == '' then
            print('[dlac] teleports: ' .. listTeleports(TELEPORTS) .. '   (/dl t <where>)');
            return;
        end
        local hits = findTeleports(TELEPORTS, q);
        if #hits > 1 then
            -- Ownership narrows a multi-hit (2026-07-23): several items can
            -- share a destination now (8 Purgonorgo suits, both Ru'Lude
            -- items, the outpost pair) -- the one you OWN is the one you
            -- meant. menu() already knows owned/avail/rem per name (1s
            -- cache). Equippable-now beats owned-but-stored; among several
            -- equippable copies of ONE destination the readiest wins. Items
            -- owned by nobody with a single shared dest get a plain "not
            -- owned" instead of a fake ambiguity ("Purgonorgo, Purgonorgo,
            -- ..." helps no one). Distinct destinations stay ambiguous --
            -- ownership must not silently pick a PLACE for you.
            local byName = {};
            for _, r in ipairs(M.menu() or {}) do byName[string.lower(r.name)] = r; end
            local avail, owned = {}, {};
            local oneDest = true;
            for _, t in ipairs(hits) do
                local r = byName[string.lower(t.name)];
                if r ~= nil and r.owned then
                    owned[#owned + 1] = t;
                    if r.avail then avail[#avail + 1] = t; end
                end
                if t.dest ~= hits[1].dest then oneDest = false; end
            end
            if #avail == 1 then
                hits = avail;
            elseif #avail > 1 then
                local same = true;
                for _, t in ipairs(avail) do if t.dest ~= avail[1].dest then same = false; end end
                if same then                           -- interchangeable: the readiest wins
                    local best = avail[1];
                    for _, t in ipairs(avail) do
                        local rb = byName[string.lower(best.name)];
                        local rt = byName[string.lower(t.name)];
                        if rt ~= nil and rb ~= nil and (rt.rem or 0) < (rb.rem or 0) then best = t; end
                    end
                    hits = { best };
                end                                    -- mixed dests: stays ambiguous below
            elseif oneDest then
                -- One destination, nothing equippable: say the true reason --
                -- stored beats a fake ambiguity, unowned lists what to get.
                if #owned > 0 then
                    local r = byName[string.lower(owned[1].name)];
                    print(string.format('[dlac] your %s is in %s -- move it to Inventory/Wardrobe to use it.',
                        owned[1].name, tostring(r and r.where)));
                else
                    local names = {};
                    for _, t in ipairs(hits) do names[#names + 1] = t.name; end
                    print('[dlac] you don\'t own a teleport to ' .. hits[1].dest
                        .. ' (' .. table.concat(names, ', ') .. ').');
                end
                return;
            end
        end
        if #hits == 0 then
            print('[dlac] no teleport matches "' .. q .. '" -- options: ' .. listTeleports(TELEPORTS));
        elseif #hits > 1 then
            print('[dlac] "' .. q .. '" is ambiguous -- did you mean: ' .. listTeleports(hits, true) .. '?');
        else
            local t = hits[1];
            -- TELE_WAIT covers the family's usual 30s use delay; an entry
            -- whose card says otherwise carries its own (the exp rings'
            -- pattern). Fallback only -- the game clock still rules, and it
            -- can only push the moment LATER.
            start({ name = t.name, slot = t.slot, wait = t.wait or TELE_WAIT },
                'teleporting to ' .. t.dest, '/dl t off');
        end
        return;
    end

    if sub == 'xp' then
        local q = table.concat(args, ' ', 2);
        if q == '' then
            print('[dlac] exp rings: ' .. listTeleports(EXPRINGS) .. '   (/dl xp <ring>)');
            return;
        end
        local hits = findTeleports(EXPRINGS, q);
        if #hits == 0 then
            print('[dlac] no exp ring matches "' .. q .. '" -- options: ' .. listTeleports(EXPRINGS));
        elseif #hits > 1 then
            print('[dlac] "' .. q .. '" is ambiguous -- did you mean: ' .. listTeleports(hits) .. '?');
        else
            local x = hits[1];
            start({ name = x.name, slot = 'ring2', wait = x.wait or XP_WAIT },
                x.verb or ('popping the ' .. x.bonus .. ' exp bonus'), '/dl xp off');
        end
        return;
    end

    local it = ITEMS[sub];
    start(it, it.verb or 'using', '/dl ' .. sub .. ' off');
end);

return M;
