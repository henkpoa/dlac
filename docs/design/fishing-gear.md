# Fishing Gear System — design

Status: **DESIGNED 2026-07-18** — implementation in progress. The third sibling of the
craft-gear (docs/design/craft-automation.md) and HELM (docs/design/helm-gear.md) systems.
Same philosophy: **don't fight the engine, BE the engine** — a per-char state file read by
dispatch every tick, engine wears the result as the last writer, idle-only.

**Scope guard (Henrik, verbatim intent):** *"I am NOT out to automate fishing, I just want
to streamline the experience."* This system equips gear and informs. It never casts, never
reacts to bites, never touches the mini-game. The server carries an explicit anti-bot
surface (`[Fish]LastCastTime` char var written per cast, core `GetRecentFishers()`, GM
`!getfishers` — fishingutils.cpp:1957-1968) — one more reason the line stays bright.

Heritage: Henrik's pre-dlac hand-written profile had exactly this feature in miniature —
`/fishset` toggling `{ Range = 'Halcyon Rod', Ring2 = 'Pelican Ring' }` in the idle pass
(ffxi-lac/gcinclude.lua:60-63, 255-258). The fish pill is its descendant.

---

## 0. Server research summary (2026-07-18, CatsAndBoats/catseyexi branch `base`)

Fishing is **stock-LSB C++** (an older snapshot: chart quests stripped, chest catching
commented out): `src/map/utils/fishingutils.cpp` (3,242 lines) + `.h` (all enums), driven
by public SQL: `fishing_fish` (138), `fishing_bait` (39), `fishing_bait_affinity` (617),
`fishing_rod` (20), `fishing_zone` (294), `fishing_area` (169), `fishing_catch` (165),
`fishing_group` (1,068), `fishing_mob` (286). There is NO scripts/globals/fishing.lua and
NO hobbies/fishing dir. Trust ladder (per-table assessment in the research): public code +
SQL are the baseline the server builds; the **private overlay provably adds content on
top** — custom mods 2004/2005 (semantics NOT public; carriers: Ebisu =10, Ebisu +1 =15,
Halieutica =50/=5, Mariners Tunica/Boots, Brigands Eyepatch) and those custom items have
no public rows at all. We ship the public baseline, mark the customs "stats unverified",
and let live captures correct us — never guess private semantics (server-questions.md §4).

**Round-2 update (2026-07-18, Henrik's field pass):** mods **2004/2005 are
IDENTIFIED** — the bg-wiki page https://www.bg-wiki.com/ffxi/CatsEyeXI_Content/Ventures
lists "Expert Angler: Fatigue Limit +10%, Golden Arrow Rate +1%" on Mariners
Tunica/Boots, matching the live DB values exactly (2004 = 10/20 base/+1, 2005 = 1/2).
So **2004 = Fatigue Limit +%, 2005 = Golden Arrow Rate +%** (server-questions.md §4
updated). Display policy from the same pass: only Mariners glows (the real fishing
end-game); Halieutica, Brigands Eyepatch and the legendary-rod +1s are NOT displayed
(unmentioned in-game / look unobtainable — data stays shipped, autoPick still honours
an owned one); owning Lu Shang's or Ebisu greens the whole standard rod ladder.

**Round-3 amendment (2026-08-06):** the Eyepatch is OUT of that exclusion — a player
owns one, so it displays. It gets **its own row under the matrix**, headed `CROOKED
JONES (doubloons)`, not a cell in the Mariners column: the matrix's columns ARE the
currencies (craft / +1 / GP / VP) and doubloons are a third one. Green when owned, no
glow — the glow ruling names the Mariners set specifically. It still counts toward
coverage 3 (level 3's label says "guild/venture"; what it means is "past the craftable
set, into a shop"). It is the only carrier with **no Fish mod at all**, so its Expert
Angler tooltip says so rather than implying a skill line it does not have.
Halieutica and the rod +1s keep the round-2 ruling.

**Crooked Jones** (bg-wiki `CatsEyeXI_Systems/Fishing#Crooked_Jones`, Henrik 2026-08-06)
is a fishing economy the design doc had never covered: he stands in **Norg (H-8)** and
each day names three fish — one lower-tier (max 60), one middle (max 40), one legendary
(max 15) — trading them for **doubloons**; fishing 20+ to play, +100 doubloons for
maxing all three. The **Sinister Stash** stalls in Norg and Lower Jeuno spend them.
The **whole Stash is listed** on the panel (Henrik, 2026-08-06: "add the rest of the
Sinister Stash shop items") — the panel is where you read your doubloon balance, so it is
where "what do they buy" belongs, fishing gear or not:

| Item | Doubloons | id | Note |
|---|---|---|---|
| Brigand's Shovel | 5,000 | 18888 | required for Treasure Hunts (a HELM staff) |
| Crab Cap +1 | 8,000 | 25669 | crab costumes |
| Buccaneer's Chart | 10,000 | 9426 | spawns an encounter in Cape Terrigan |
| **Brigand's Eyepatch** | **12,000** | **28443** | **the fishing piece — "Expert Angler"+2** |
| Red Crab Mount | 15,000 | — | ACE only |
| Shaper's Shawl | 15,000 | 11009 | CW only |
| Rusty Fishing Hook | 20,000 | 9420 | Fishing ultimate-weapon material |

**The Chart and the Hook are live ids that dlac's catalog does not carry** (Henrik,
`catseyexi.com/item/9426` and `/9420`, 2026-08-06) — the catalog is equipment, and these
are general items. **Do not "correct" them against the public server clone**: it holds
`woodworking_set_94` at 9420 and `smithing_set_80` at 9426. The live DB repurposed both
ids, the same collision the augment and Garrison-latent work hit; the client resource is
the authority at runtime and it is what draws the icon and resolves the name.
`SHOP_NAMES` in fishui is only the headless/last-resort spelling and sits UNDER the
client resource, never over it.

**The mount has no id because it is not an item.** Its art is `assets\redcrab.png`
(bg-wiki's icon) through `filetex`, the restockui crate-icon precedent; a missing file
means the row draws without art, never an error. It carries no ownership state either —
we cannot see a mount in a bag, and inventing an id to fill the icon column would be a
lie the rest of the panel never tells. Every row that HAS an id gets the usual
green-when-owned, because "I already bought the shovel" is exactly what the list is for.
Only the Eyepatch counts toward coverage.

The wiki also frames Expert Angler the way the item card does: **+1 per increment = +10%
daily capacity, multiplicative**, which is exactly the cx4 = N x 10 / cx5 = N shape in
fishdb.

Mechanics the addon USES (file:line = fishingutils.cpp unless noted):

- **What bites**: position → fishing area (point-in-poly/cylinder, :1287) → catch groups
  (`fishing_catch` zone+area → `fishing_group`) → fish list. A fish is in YOUR pool only
  if `fishing_bait_affinity[bait][fish]` exists — **no affinity row = that fish can never
  bite that bait**. That's what makes bait isolation computable offline.
- **Pool weights** (:2140-2154): four buckets rolled once per cast — Fish / Item / Mob /
  NoCatch, all moon-modulated; mobs only outside cities; item share +boost with
  Robber/Rogue Rig (POOR_FISH flag), −25% into NoCatch with Fisherman's Apron/Smock.
  Items and monsters ride SEPARATE buckets: perfect fish-isolation still leaves item and
  (outside cities) mob bites possible — the UI must say so, not imply exclusivity.
- **Hook chance per fish** (:610-673): bait affinity power 1/2/3 → +35/+65/+80 (lures −5),
  moon×3+hour×2+month cosine patterns, skill deficit −0.25/level, over-skill −0.15/level
  past +10, small/large rod mismatch −3/−5 (non-legendary), shellfish+SHELLFISH_AFFINITY
  bait +50, ×rarity/1000, clamp 20..120.
- **The three fail rolls** — this is the "which rod won't break" math, rolled at reel-in
  (`ReelCheck` :2626, order lose → linesnap → rodbreak):
  - *Lose* (:719-782): non-legendary rod + fish.size&gt;rod.size + fish.ranking&gt;rod.max_rank
    → "too large" 50+(fishSkill−skill), cap 50; small-fish-on-large-rod analog cap 50;
    skill+7 &lt; fishSkill → 0.8/level, cap 55.
  - *Line snap* (:784-826): `durability = rod.max_rank + (skill+10&gt;fishSkill ? 2 : 0) +
    (legendary rod on legendary fish ? 1 : 0) − (fish.size&gt;rod.size on non-leg ? 2 : 0) −
    (legendary fish on non-leg rod ? 3 more : 0)`; snap when `fish.ranking &gt; durability`,
    chance `floor((ranking−durability)*8.5)` cap 55.
  - *Rod break* (:828-869): breakable rods only (`fishing_rod.breakable`; **Ebisu, Judge's,
    Goldfish Basket never break; Lu Shang's DOES** → broken id 489, restorable via
    quests/otherAreas/Recycling_Rods.lua); same durability idea, penalty +2 wrong-size,
    +5 legendary fish on non-legendary rod, ×1.3 cap 55.
- **Skill** (:1062): effective = floor(raw/10) + `Mod::FISH` (127) from gear. Hook gate
  :2208: fish enters pool while `fish.skill_level − skill ≤ 100` (you can always TRY far
  up; the fail math is the wall). Skill-ups peak ~11 levels above current (:1756-1904);
  cap = (guild rank + 1) × 10, Expert = 110; rank-up = trade test fish to **Thubu
  Parohren, Port Windurst** (rank→fish table shipped in fishdb).
- **Bite-time patterns** per fish: `hour_pattern` 0-7 / `moon_pattern` 0-5 /
  `month_pattern` 0-10 → cosine curves (fishingutils.h:773-809). Displayable hints
  (hour 3 = ONLY 5:00/17:00, 4 = night 20:00-3:00, 2 = anything except dawn/dusk).
  New/Full moon −4 s bite wait; rain ×1.1 / squall ×1.2 fish pool.
- **Bait vs lure**: `fishing_bait.type` 0 = consumed bait (stack 99), 1 = lure (persists;
  lost only on line break), 2 = one-use special. Sabiki Rig 17399 / Super Scoop 17003
  `maxhook=3` multi-catch on 9 specific fish. Bait NOT consumed when an item bites.
- **Guild points**: fishing guild = **guild id 0** (sql/guilds.sql). Balance arrives in
  s2c 0x113 at **offset 0x20** — the exact packet craftwatch already parses (its
  GP_OFFSET starts at 0x24 and a run_tests fixture proves 0x20 is currently skipped).
  Today's turn-in item = server-random `rand(8)` daily pattern (guildutils.cpp:150-176)
  — NOT predictable offline; the panel shows balance + the static GP shop, not the item.
  GP shop (hobbies/crafting/guild_points.lua): Fisherman's Belt 10k, Waders 70k,
  Fisherman's Apron 100k, Net &amp; Lure 50k, Fishermen's Emblem 15k, Fishing Hole Map 150k,
  Signboard 200k; KIs: Frog Fishing 30k, Serpent Rumors 95k, **Mooching 115k** (+30 s
  hook time on live bait), Angler's Almanac 20k (Expert prerequisite).
- **Lu Shang's**: the retail 10,000-carp pair IS active (quests/sandoria/The_Rivalry.lua
  + The_Competition.lua; Moat Carp 4401 / Forest Carp 4289). Ebisu acquisition is not in
  public source (private overlay).
- **Player status while fishing**: the entity animation byte — new-client values
  **56 FISHING_START … 62 FISHING_STOP** (baseentity.h:60-93). LAC/gData knows nothing of
  these (no fishing event exists in LAC — verified), so the engine's Default-event gate
  keeps running while fishing; only Engaged/Dead stand the overlay down (helm precedent).

## 1. The progression this UI models

### Item matrix (ids catalog-verified; stats from server SQL + live API cache)

| Row | Base | Next tier | Source |
|---|---|---|---|
| Head | — | Tlahtlamah Glasses 25608 (Fish+1, custom shop?) | catalog custom block |
| Body | Fisherman's Tunica 13808 (+1) | Angler's Tunica 13809 (+1, Lv15) · Fisherman's Smock 11337 (+1, item-bite −25%) | retail/AH · GP tier |
| Hands | Fisherman's Gloves 14070 (+1) | Angler's Gloves 14071 (+1) | |
| Legs | Fisherman's Hose 14292 (+1) | Angler's Hose 14293 (+1) | |
| Feet | Fisherman's Boots 14171 (+1) | Angler's Boots 14172 (+1) · Waders 14195 (+2, GP 70k) | |
| Neck | Fisher's Torque 10925 (+2) | — | |
| Waist | Fisherman's Belt 15452 (+2 via 2 h enchantment) | Fisherman's Apron 14400 (GP 100k, item-bite −25%) | |
| Ring | Pelican Ring 15554 (skill-up rolls, 20 min ench.) | Angler's Ring 39051 (Fish+2, Lv75, custom) | |
| CUSTOM | — | see below | live DB only |

**The Mariners set is fishing's VP tier** (generator discovery 2026-07-18): its ids
interleave HELM's Plain block — Plain Hose 25897/98 then **Mariners Hose 25899/25900
(+1)**, Plain Boots 25964/65 then **Mariners Boots 25966/67**, Plain Gloves 25984/85 then
**Mariners Gloves 25986/87**, Plain Tunica 26533/34 then **Mariners Tunica 26535/36**.
~~and **Brigands Eyepatch 28443** is the hat analog~~ — **WRONG, corrected 2026-08-06**:
the Eyepatch is **Crooked Jones** gear, bought with doubloons, an entirely different
economy (see below). Its id sits beside the block and nothing more. **Adjacent ids are
not an acquisition path** — the generator discovery was a real pattern for the four
Mariners pieces and a coincidence for the fifth id, and nothing in the id alone can tell
the two apart. All the Mariners pieces carry Fish+1 (+2 on +1 pieces);
Tunica/Boots (+1s) add cx-mods 2004/2005 (10/1 base, 20/2 on +1). The panel's Mariners
column is the Plain column's sibling; VP prices field-verifiable (likely 3000/hat 5000).
**Halieutica 20945 is NOT a rod** — a Main-slot weapon (polearm-skill fishing spear):
DEX/ATT + Fish+2 + cx4=50/cx5=5. **Ebisu carries cx4 only (10; +1 = 15)** and Brigands
Eyepatch cx4=20/cx5=2 with NO Fish mod — those two are the only pieces invisible to the
catalog's FishingSkill stat, which is exactly what the fishdb `gearBonus` supplement is
for. cx = **Expert Angler** (2004 Fatigue Limit +%, 2005 Golden Arrow Rate +% — round-2
identification above); ladder tiebreakers below real skill. Halieutica/Eyepatch/the +1
rods ship in fishdb but are NOT displayed (round-2 ruling).

Armor ladders are **stat-driven from the catalog** (`Stats.FishingSkill`, statdefs mod
127) exactly like craft/HELM ladders — future gear lands automatically. The custom
2004/2005 carriers are invisible to the catalog (apicrawl drops unmapped mods), so the
generator also scans `tools/api_cache/*.json` for mods 127/2004/2005 and ships a
`gearBonus` supplement in fishdb — **ordering-only** (the Surveyor-2/4 precedent:
monotone, so sort-safe even though the custom mods' semantics are unverified).

### Rod ladder (all 20 public rods shipped with full stats; the four that matter)

| Rod | id | size | max_rank | breakable | notes |
|---|---|---|---|---|---|
| Willow → Yew → Bamboo → Fastwater → Tarutaru | 17391/90/89/88/87 | S | 5-9 | yes | starter wood |
| Glass Fiber / Carbon / Hume / Halcyon | 17385/84/14/15 | S | 12/13/10/18 | yes | mid synthetics |
| Mithran / Clothespole / Composite / Single Hook | 17380/83/81/82 | **L** | 18/16/24/22 | yes | large-fish rods |
| **Lu Shang's** | 17386 | S | 28 | **yes** → 489 | legendary; 10k carp |
| **Ebisu** | 17011 | S | 30 | **no** | legendary; best everything |
| Ebisu +1 / Lu Shang's +1 | 19321/19320 | S | 30/28 | no/yes | custom upgrades |
| Judge's Rod / Goldfish Basket / MMM | 17012/13/19319 | S | 40/5/25 | no/no/yes | special |
| Halieutica | (live id TBD) | ? | ? | ? | **custom, stats private — verdict shows "?"** |

## 2. UI — the fishing panel (Automations → "Auto Fish Set")

New Automations row (triggersui rows table): `key='fish'`, name **Auto Fish Set**, kind
`fishing-gear helper (idle only)`, status from `fishui.status(deps)` (level 0-4: 1 = any
fishing gear owned, 2 = base body/hands/legs/feet complete, 3 = a next-tier/GP piece,
4 = legendary rod owned; glow language identical to HELM). Detail delegates to
`ui/fishui.lua` (own module — triggersui rides the 200-local cap; helmui precedent).

Panel layout, top to bottom:

1. **Status line**: `Fishing skill 54 (+4 gear) / cap 58 · rank Apprentice` (skill =
   `GetCraftSkill(0)` memory read — craftwatch's map deliberately omitted index 0; gear
   bonus = worn Mod::FISH sum; cap/rank if Ashita exposes the rank bits, else skill
   alone) · `GP 1,250` (craftwatch, new Fishing=0x20 offset) · `VP 5,000` (helmwatch
   `pointsFor('Fishing')` — **already streaming today**, zero new packet work).
2. **Gear matrix** — four columns, helm's rendering language (green owned /
   "you're awesome" cascade within a slot / dim unowned): `BASE SET · ANGLER'S (+1) ·
   GUILD (GP) · MARINERS (VP)`. **Holy-light glow: Mariners column ONLY** (Henrik
   round 2 — the real fishing end-game; Expert Angler tooltips on Tunica/Boots) plus
   the two legendary rods. Rods below: standard ladder greens by ownership OR by the
   legendary cascade (owning Lu Shang's/Ebisu greens them all); LEGENDARY column =
   Lu Shang's + Ebisu (the +1s undisplayed). Every cell = icon + name + tooltip
   (renderItemTooltip — view_ids rides along free; explicit notes win over the card).
3. **Target fish** — search box over fishdb (picker-style filtered list, the G3
   browse-list pattern). On selection:
   - fish facts line: required skill vs yours (skill-up window note: "+11 is the
     sweet spot"), size/legendary badge, bite-pattern hint ("night only", "dawn/dusk"),
     multi-hook flag.
   - **Where + bait table**: every (zone, area) the fish swims × every bait it takes,
     sorted best-first: **ISOLATED** rows (no other fish shares that zone+bait pool)
     first — the exact "isolate the fish over others" ask — then by fewest competitors
     (competitors listed by name in the tooltip). ⚠ badge when `fishing_mob` says that
     zone+bait can hook a monster; footnote that items can always bite (less with
     Smock/Apron).
   - **Rod verdict row**: every owned rod + the recommended buy, each scored with the
     REAL server math (lose/snap/break chances at your current skill): `SAFE` /
     `RISKY n%` / `TOO SMALL` / `LOSES: TOO LARGE` / `?` (customs). Best owned rod
     highlighted; legendary fish → legendary rods pushed to front.
   - **[Make target]** button → writes fishstate (rod+bait+target) → the bar and the
     engine follow.
4. **Baits owned** — every `AmmoType="FishingRod"` item you own, with per-container
   counts from `ownedcache.whereOf` (Inventory/Wardrobes vs Safe/Storage/Locker/Satchel
   split — "and box, if available"). Click a bait → reverse lookup: what it can catch
   HERE (current zone) vs anywhere, isolation rows included.
5. **Today's fishing ventures** — `[!ventures fishing]` button (types the command
   user-visibly, opens the 6 s 0x017 capture window — helmwatch's exact pattern) +
   parsed objective lines with JST-day staleness ("run !ventures fishing to refresh").
   Format PINNED by field capture (2026-07-18, re-confirmed 07-28): the fishing
   reply is **level bands, over TWO chat lines** — the second one carries no
   `Fishing:` prefix, so it only counts while armed by the header right before it:

   ```
   Fishing: (0-19) Quus, (20-39) Cheval Salmon, (40-59) Bluetail,
   (60-79) Bladefish, (80-99) Gavial Fish, (100+) Giant Chirai
   ```

   The `(Low)/(Mid)/(High)` shape (HELM's) is still read in case Fishing ever wears
   it, a drifted line keeps its raw tail, and unrecognized captured lines are drawn
   dim under the block ("also captured") rather than swallowed — the wrap going
   missing there was the 07-28 bug. Raw lines still mirror to
   `fishventures_capture.txt`. A re-ask reprints the whole reply, so its first
   named line (banner / header / wrap) replaces what was stored.
6. **Guild corner**: GP balance, the static GP shop list (what to save for), the
   rank-up test fish for your NEXT rank (Thubu Parohren, Port Windurst), Lu Shang
   carp-quest note (Moat Carp 4401 pays 10 g, Forest Carp 15 g, counter is server-side).

## 3. Fish bar + engine overlay (idle-only pin)

- **`ui/fishbar.lua`** — craftbar/helmbar clone (own `d3d_present` hook, outlives the
  main window; `onOffSwitch` delegated to craftbar's pill). Content: pill ON/OFF +
  target-fish name button (opens the panel) + rod and bait **item icons** (itemicons
  module — no new assets needed; icons carry the shared tooltip) + bait count left.
  No category glyphs — fishing is one category; the rod icon IS the identity.
- **`fishstate.lua`** (per char): `{ enabled, at, target = &lt;fishid|nil&gt;, rod = '&lt;Name&gt;',
  bait = '&lt;Name&gt;' }`. `enabled` is **session-only, never restored** (the craftstate
  rule); `target`/`rod`/`bait` persist. `rod`/`bait` are RESOLVED item names — fishwatch
  picks them (verdict math + ownedcache) on target change and re-validates on the ~4 s
  bag heartbeat (bait stack exhausted → next owned candidate written; none left → field
  cleared, engine leaves the slot alone). The engine stays dumb: wear what the file says.
- **Engine (dispatch v64)**: `ensureFishState` (1 s cached read) + `fishStateActive`
  (enabled only — no auto/hold mode in v1) + `fishOverlayFor`, gated `event == 'Default'`
  AND standing aside on Engaged/Dead (v61 lesson verbatim — fishing animations 56-62
  never reach LAC as a status, so no extra case needed). `FISH_OVERLAY_SLOTS = { Main,
  Range, Ammo, Head, Neck, Body, Hands, Ring1, Ring2, Waist, Legs, Feet }` — Range/Ammo
  carry rod/bait straight from fishstate; armor (and Main) resolve `dlac:AutoFish`
  through the manifest `fish` ladders. From v182 Fishing leaves Feet unclaimed
  while running if the final movement rule already supplies an available
  pair with a positive speed bonus. The sorted trigger plan determines
  the winner, including the idle fallback of an AutoAcc piece. See
  [the movement checks](../reference/ascensionxi-fishing.md#fishers-rope-and-movement-boots-axi-402).
  **The rod always brings an Ammo claim (v91)**:
  no bait resolved → `Ammo = 'remove'` (LAC's native unequip). Left unclaimed, an idle
  set's stat-stick trinket (Cinderstone etc.) re-plans into Ammo every Default frame
  beside the rod and the server strips the rod (ADR 0010) — the overlay applies above
  the sets, so the claim overwrites the trinket plan and it settles rod-on, ammo-empty
  (field case 2026-07-21, born of the v78 within-set scope ruling). **Main included on the CRAFT precedent** (craft's
  slot list carries Main/Sub) because Halieutica is a Main-slot fishing weapon — the
  ladder only ever contains fishing Mains, so players without one never see a Main swap;
  a swap does eat TP, which idle fishing accepts (worth a doc note in the panel).
  **Sub never touched**; no Back/Ear until a fishing item shows up there.
- **Arbitration**: CO-CLAIM (ADR 0012 amendment, engine v98) — craft, helm and fish all
  read at Default and **each claims whenever armed**; the Arbiter's rank list settles
  every overlapping slot **per slot** (default rank Craft &gt; HELM &gt; Fishing; pins still
  beat everything). The **newest-`at`-wins whole** exclusivity is RETIRED: it was the
  pre-Arbiter conflict resolver, redundant once rank arbitrates and actively defeating
  per-slot composition (the PUP field case — arming HELM pulled a fishing rod out of Range
  that HELM never claims). The bars no longer cross-disable: arming fishing leaves an armed
  craft/helm switch on, and disarming a peer is the player's own act.
- **Manifest**: AUTO_FMT 7 → **8**; `fish` block built in triggersui's autoCommit walk —
  candidates = owned gear with `Stats.FishingSkill &gt; 0` OR a fishdb `gearBonus` entry;
  score = FishingSkill + gearBonus.fish (+ gearBonus.cexi ordering nudge); sort score
  desc, name asc, `FLADDER=4` rungs, level-gated at resolve time like helm.

## 4. Data — `data/fishdb.lua` (shipped) + `tools/gen_fishdb.py` (local, untracked)

Generator fetches the public SQL (raw.githubusercontent, cached under
`tools/fishing_cache/`), parses INSERTs, and emits one compact shipped table:

- `fish[id]` = name, skill, size, ranking, legendary(+flags), water, patterns
  (hour/moon/month), maxhook, rarity, item-flag, contest-flag, family.
- `baits[id]` = name, type (bait/lure/special), maxhook, flags. `aff[baitid][fishid] =
  power`.
- `rods[id]` = the full fishing_rod row (verdict math needs min/max_rank, atk, sizes,
  breakable, broken id, legendary, rating).
- `pools[zoneid][areaid]` = sorted fishid list (catch → group join, deduped);
  `fishZones[fishid]` = { {z, a}, … } reverse index. `zoneNames[zoneid]` from
  fishing_zone (self-contained — no GetString dependency in tests), `areaNames`.
- `mobs[zoneid]` = { {baitid|0, areaid, nm}, … } — the ⚠ mob-bite warning.
- `guild` = GP shop rows, rank ladder + test fish, KI list.
- `gearBonus[itemid]` = { fish=+n, cexi=+n } scanned from tools/api_cache (mods
  127/2004/2005) — the private-mod supplement, ordering-only.
- `meta` = { generated = &lt;date&gt;, source = &lt;branch/sha&gt;, counts per table }.

Isolation is NOT precomputed — `fishcalc.isolationFor(fishid)` derives it live from
`pools` + `aff` (138 fish × small lists; trivial), so future skill-aware refinements
don't need a regen. The generator PRINTS a handful of verified isolation examples for
the test fixtures.

## 5. Modules

| File | Role |
|---|---|
| `data/fishdb.lua` | shipped database (generated; §4) |
| `feature/fishcalc.lua` | PURE logic, fully headless-testable: effective skill, verdictFor(fish,rod,skill) → {lose,snap,break,label}, rodRanking, isolationFor, baitsFor, hourHint, gear-ladder scoring helper |
| `feature/fishwatch.lua` | state owner: fishstate read/write (session-only enabled), target/rod/bait resolution + bag heartbeat re-validation, skill read (GetCraftSkill(0)), !ventures 0x0B5 trigger + 0x017 capture → fishventures.lua + raw mirror, `/dl fish` subcommands, barVisible; VP delegated to helmwatch, GP to craftwatch |
| `ui/fishui.lua` | the panel (§2), helmui's DI shape (`render(deps, availW)`), imgui pcall-guard |
| `ui/fishbar.lua` | floating bar (§3) |
| `dispatch.lua` v64 (co-claim v98) | ensureFishState/fishStateActive/fishOverlayFor/FISH_OVERLAY_SLOTS, `dlac:AutoFish` resolveVirtual branch (manifest `a.fish`); the three-way `at`-stamp arbitration is retired — craft/helm/fish CO-CLAIM and the Arbiter's rank settles each slot (ADR 0012 amendment) |
| `ui/triggersui.lua` | +1 Automations row, fish detail delegation, autoCommit `fish` manifest block (AUTO_FMT 8) |
| `feature/craftwatch.lua` | GP_OFFSET += `Fishing = 0x20` (fixture test flips from "ignored" to parsed) |

## 6. Field tests (dlacprobe stays home — none of these need probes)

**All CONFIRMED in the field, rounds 5–6 (2026-07-18), except item 5:**

1. ~~`!ventures fishing`~~ **CONFIRMED** — the command exists as spelled and the reply
   parses structurally ("works like a charm": the HELM line shape holds). The tolerant
   parse + raw mirror stay as drift insurance, no longer a blocker.
2. ~~VP sanity~~ **CONFIRMED** — label field-confirmed in the 0x1A4 stream 2026-07-17;
   Henrik: not worried.
3. ~~GP offset 0x20~~ **CONFIRMED** — "we know it works since other times."
4. ~~Overlay live run~~ **CONFIRMED** — round 5 pond session (no-rod detection, the
   heartbeat) and round 6 (the dropdown pins behave).
5. Halieutica/Mariners/Brigands Eyepatch: if Henrik owns any, hover shows them in
   ladders via gearBonus; report actual in-game stats text so the "unverified" labels
   can be tightened. **Eyepatch ANSWERED 2026-08-06** (a player's item card, relayed
   by Henrik — he does not own one): DEF 15,
   MP+15, CHR+3, Water+10, `"Expert Angler"+2`, Lv.50 all jobs — and an enchantment
   the fishing work never saw, `Teleport` (Norg), which is why it now also rides
   useitem's Other Teleports cascade. Halieutica/Mariners still open.

## 7. Open questions (server-questions.md style)

- ~~Mods **2004/2005** semantics~~ **ANSWERED round 2**: Expert Angler — 2004 Fatigue
  Limit +%, 2005 Golden Arrow Rate +% (bg-wiki Ventures page; values match the DB).
- ~~Are Lu Shang's +1 / Ebisu +1 / Halieutica / Brigands Eyepatch obtainable at all?~~
  **The Eyepatch is** — a player has one (2026-08-06): "I was wrong about the eyepatch."
  The round-2 undisplayed ruling rested on "nothing in-game mentions them", so it died
  with the premise and the Eyepatch now DISPLAYS (its own Crooked Jones row). The other
  three keep the ruling until one of them turns up the same way.
- Does `!ventures fishing` exist as a sub-command (vs plain `!ventures`)? Field test 1.
- Ashita rank bits for fishing cap: if `GetCraftSkill(0)` exposes rank like retail
  (cap = (rank+1)×10), status line shows skill/cap; else skill only.
- Fish Ranking contest (fully wired server-side, 23 eligible fish) — deliberately out
  of v1; the `contest` flag ships in fishdb for a later "contest corner".

## 8. Field round 5 (2026-07-18) — rod priority, manual overrides, Clear

Henrik's live findings (Moat Carp + Lu Shang's/Clothespole session), all shipped:

- **Legendary rod tier** (`fishcalc.LEG_RANK` / `legRank()`): at equal risk the sort
  runs Ebisu +1 > Ebisu > Lu Shang's +1 > Lu Shang's > the field. The tier sits BELOW
  the risk sort on purpose — a fish that would snap Lu Shang's still gets the safe
  base rod (F73). The live bug: Clothespole's raw `atk` outranked Lu Shang's on any
  risk-0 fish (F70b). The panel's "safest rod" shopping hint now skips legendaries
  (LEG_ANY) or it would pitch Ebisu for every carp. The no-target generic pick runs
  legRank before the rating column too.
- **Upgrade heartbeat**: `revalidate()` re-ranks every ~2s beat instead of reacting
  only to a vanish — a rod added to an empty hand ("rod in your bags -- using X.") or
  a better rod returning over a base one ("better rod in your bags -- switched to
  X.") is adopted with no pill toggle (F79 pins the exact field scenario).
- **Manual overrides (fish bar dropdowns)**: the rod and bait names in the bar are
  buttons now — the popup lists what the bags hold (rods with live verdict tags at
  the panel's effective-skill convention via `fishcalc.wornFishTotal`, moved there
  from fishui; baits affine-first with power, off-affinity rows marked "target will
  NOT bite this" but still pickable — manual beats automation, every day). A pick
  PINS (`rodPin`/`baitPin`, persisted in fishstate; the engine reads only
  `enabled/rod/bait/at`, extra keys ignored): auto never trades a pinned item while
  it's in the bags; a vanish unpins; changing target unpins (a rod pinned for carp
  could snap on the new fish). `*` on the bar and "(manual)" on the panel's
  current-target line mark a held pin; the AUTO row hands the slot back.
- **Clear, fixed for real**: round 4 reset `sel.*`, but the target-adopt line ran
  later in the SAME frame with the stale `tgtId` local and re-pinned the old fish —
  the spot list looked unclearable. Clear now also nils the frame's copy.

Tests F70–F84; fishstate format gained `rodId/baitId/rodPin/baitPin`.

## 9. AscensionXI (2026-10-15, `2026.10.15a`)

Everything above is CatsEye's server. AscensionXI runs the same fail math but its
own economy and rules, all read from its pack — the full handoff is
[reference/ascensionxi-fishing.md](../reference/ascensionxi-fishing.md):

- **Data**: the pack's `data/fishdb.lua` comes from the server repo's
  `tools/dlac-pack/fishdb.py` (a port of `tools/gen_fishdb.py`, reading the
  website's era rules from `extract.ts`), in the §4 shape plus `rules`, `points`
  and `shop`.
- **Rules** (`fishcalc.rules`): a fish bites only up to effective skill + 10
  (`canHook`), skill-ups are a flat band chance until the lowest of the fish's
  skill, the guild cap and 110 (`skillupFor`), and a landed fish pays Fishing
  points (`pointsFor`). With no `rules` table (CatsEye) every helper answers as
  before; the stock "skill-up window / ~+11 sweet spot" line stays CatsEye's.
- **Currency**: Fishing points from the server's silent op 0x83, beside the
  skill in tenths, the wardrobe slots and the guild rank; no GP, no VP, no
  doubloons. A fishdb `shop` (Fennella) replaces the four-column matrix with
  her Fisherman's → Angler's ladder, caps included.
- **fishstate** gained `moveCase/moveSatchel/moveTrash`: the Catch mover
  (`feature/fishstorage`), armed only by the pack's `fishing` service. It moves
  fish; trash (fishdb `item` rows) only with `moveTrash`, off by default
  (Henrik, `2026.10.15b`).
