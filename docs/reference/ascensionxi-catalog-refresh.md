A log of AscensionXI catalog refreshes, newest first. To get one from DLAC main to players
(AXI pin PR, staging channel, prod promotion), follow
[ascensionxi-release-routine.md](ascensionxi-release-routine.md).

---

# AscensionXI Fishing Gear, December 27, 2026

DLAC 2026.12.27b uses the paired fishing generator based on AXI
`6de911d0247`. The only generated file with a content change is
`servers/ascensionxi/data/fishdb.lua`. Keep the updated generator for
future refreshes. The [helper handoff](ascensionxi-fishing.md) covers
the roll calculation, water links and checks. The existing catalog still
has 15,566 entries.

# AscensionXI equipment, December 26, 2026

DLAC 2026.12.26a includes the AutoAcc and Bard work through #306 and #310.
From AscensionXI main `d76031f42d9`, run the generator in the
[release routine](ascensionxi-release-routine.md) against the installed
client. It adds the level 40 BRD staff Minstrel's Pole (20098) and icon,
bringing the pack to 15,566 entries. It also refreshes the Galkan Dagger
Earth effect and both paralysis arrows. These are equipment records.
The game server handles resists and damage.

From the DLAC root run `lua tests/ascensionxi_catalog.lua` to check the four
records and icon, then `lua tests/pack_lint.lua ascensionxi`,
`lua tests/run_tests.lua` and `lua tests/smoke_ui.lua`. These passed locally
(56 lint, 8,216 core and 1,906 UI checks). Race masks, stat mapping,
Bard templates, AutoAcc and fishing tests passed as well.

Merge DLAC first. The AXI catalog must point to this exact tree or a
regenerated pin if it changes. After staging sync, check `/dl check` and
the level 40 Bard staff in the gear picker. No staging session or production
release yet. To roll back the pack, restore the previous AXI pin and matching
file list together.

---

# AscensionXI Defender, December 25, 2026

The ticket batch for 2026.12.25a tracks AscensionXI #1816.
The SQL in `modules/custom/sql/war_rage.sql` moves Defender to WAR20.
The ability also works at /WAR20. Iron Will, Ignore Pain, Earthsplitter
and Ravager's Wheel remain main-job actions. Keep the two-handed shield
rule in the Warrior main stance. Other server packs retain their own
levels.

Run the AXI generator in the release routine on the matching server
branch. Comparing `data/abilities.lua` with the previous batch gives one
change among 586 records. Only Defender moves from 25 to 20. The catalog,
stance, AutoAcc dispatch, pack lint, main and UI suites passed on Lua 5.4.
Refresh the pin only after the owner has merged this batch.

---

# AscensionXI Bard abilities, December 22, 2026

Version 2026.12.22h follows AscensionXI `277539291019`. Run the pack
generator as described in the release routine. The only picker changes
move Reprise and Fermata from spells to main Bard abilities at levels
35 and 45, leaving 551 spells and 583 abilities. The Interludes melody
override applies to Minstrel's Round and Swan Song. Battle Hymn and
Symphony of Life retain their individual choices.

Run `lua tests/ascensionxi_bard_actions.lua` to check the levels,
main-job flags, absence of the old spells and the hover text. The old
tooltip and spell rows each failed before the update. The two Bard
suites, pack lint, core tests and UI smoke checks passed. Check the
ability picker on Bard main and hover Interludes under the gold note
after updating. The server release pin delivers this version separately.

---

# AscensionXI Bard gear and Sky, December 21, 2026

Version 2026.12.21b uses AscensionXI main `724939f27e2` and the paired
generator spelling fixes in `codex/bard-addon-catalogs`. See that repo's
`documentation/custom/dlac-2026-12-21-release.md` for the two PRs and release order.

- 15,559 pieces, 165 icons. The 12 additions are Bard Horns and Poles
  (20080–20091). The 36 edits cover Paper Knife, Choral and Bard's armour
  and the Sky job masks. No removals.
- In Sets choose **All for One** on Bard to plan with the 15 conditional
  bonuses on ten armour pieces. Normal sets keep the base stats. The
  server tracks this stance without a buff, so there is no Stance Gate.
  Keep `stances.lua` in sync with `BARD_ALL_FOR_ONE` in the generated
  latents. Run `lua tests/stance_sets.lua` to compare both directions.
- 581 abilities and 553 spells. The picker adds the four Warrior and two
  Paladin abilities plus Wyvern Recall, adjusts seven Summoner ward levels
  and uses the client spellings for four Bard songs.

Run the generation steps above via the release routine, then run
`lua tests/ascensionxi_catalog.lua`, the stance test and pack lint. All
passed offline. Check the Bard's Jstcorps card and All for One set totals
on staging after both merges. Roll back the AXI pin to `1ceb7b8` with
its matching hashes to restore 2026.12.21a.

---

# AscensionXI Fishing Log, December 13, 2026

Version 2026.12.13b adds the Ebisu +1 inventory icon from AXI-293.
The AscensionXI pack now has 153 icon overrides. Compare item 19321 with
the blue Onslaught +1 frame in the Local client.

Version 2026.12.13a. Regenerated the AscensionXI pack from AXI-293 at
7aec174e27. Keep the Stable adjustment in DLAC #290, the launcher baseline.

- Fishing Gear shows Fennella's two books with prices, ranks and ownership.
  Search for Quicksilver Blade and Dragon's Tabernacle by their full names.
  The fishing database lists 142 catches including items and quest entries.
  Only 119 species count for the personal Fishing Log.
- Effective Fishing includes +20 with Lu Shang's and +30 with either Ebisu.
  The target helper compares each rod with its own bonus. The skill cap
  remains 110 at Expert. Ebisu +1 guarantees an eligible bite on ordinary casts.
- The Catalog has 15,547 records and a new icon for Apprentice's Cape.
  Plumb Boots are level 75. Craftmaster's Ring grants five percentage
  points on the initial HQ roll. Orvail Ring's existing raw modifier now
  displays in percentage points as well.
- The generated data, manifest and icon belong to servers/ascensionxi.
  Shared UI code uses the pack's shop and progression data. The CatsEye
  fishing calculations still match their golden output.

Verified with Lua 5.4 headless CI commands, pack lint, the Fishing UI suite
and the status test against the AXI checkout. The live client still needs a
visual check. Release the matching server and catalog together. To roll back,
restore the AXI launcher pin to b06a781 and resolve the catalog again.

---

# AscensionXI catalog refresh, December 12, 2026

DLAC `2026.12.12a` regenerates the complete pack from AscensionXI main
`663427910c` (after #1645), for the delayed December release. The generator
needed no change, and its `tools/dlac-pack` tests pass (95).

- **Reese Torr's staves (AXI #1626, AXI-316):** the Awakened Club, Sickle,
  Rapier and Staff (20025, 20026, 20027, 20032) and their +1s (20068, 20069,
  20070, 20075) lose their staff bonuses, perpetuation cut, Cure Potency and
  Iridescence from their plain stats. The server now grants them as latent
  30004 (`REESE_STAFF_BONUS_AT_LEAST`, param 1 Iridal Staff, 2 Chatoyant
  Staff), turned on by trading the staves to Reese Torr. DLAC does not
  evaluate this latent, so these stats no longer appear on the hover card or
  in gear scoring. The club and rapier stance rows keep one outranked marker
  (`stat = "NONE"`) each instead of the negative rows. `stances.lua` needed
  no change.
- **Awakened Knuckles and +1 (AXI #1641):** model 901 becomes 473, the paired
  hand-to-hand model.
- **Abilities:** Stringcutter Decoy Shot at Ranger 30, main job only
  (AXI #1636).

10 records change, none is added or removed: 15,546 records, 151 icons, 547
spells, 569 abilities, 904 latent-stat items, 513 pet-stat items and 1,627 HQ
pairs. Fishing, digging, zones, gear sets, level scaling, item scripts and the
Stable catalog come back identical apart from line endings. The Stable already
had the Beastmaster rework through #286 and #287.

The release's other server changes reach no table DLAC keeps by hand: the
Chocobo Jig timer (AXI-317), Void Storage sigils (AXI-313), Trusts in the
party status packet, gutting (AXI-311), Find (AXI-319) and the NM claim draws.

Every CI command passes on Lua 5.4, plus `tests/ascensionxi_rdmgauge.lua` and
`tests/pack_lint.lua ascensionxi`. Not checked in game.

# AscensionXI catalog refresh, December 11, 2026

DLAC `2026.12.11a` regenerates the complete pack from AscensionXI main
`2b97fa7424` (after #1608 and #1609), for the December 11 release. The
generator needed no change. This branch is stacked on the Red Mage blade
gauge (#283), so the two merge in either order.

- **The Onslaught weapon ladder (AXI #1593, #1607):** 58 Rekindled and
  Awakened weapons take the owner's December numbers: damage, stats, and the
  new stats Mantra duration, Exploit damage, Recure charge-up, Counter,
  Zanshin and the Iridal and Chatoyant Staff bonuses. The Beastmaster Axes
  give Pet: Attack where CHR was and the Awakened ones Pet: "Store TP". The
  Awakened Staves give Avatar: "Store TP" where Avatar: "Magic Atk. Bonus"
  was. The Awakened Jambiyas add 3 and 4 seconds to Unbroken Rhythm.
- **Stance stats:** the rapiers' and clubs' latent rows follow the ladder,
  and the two-hand rows (latent 30003) come in. `stances.lua`, which is
  hand-kept, has the five rapiers' new rows, as `tests/stance_sets.lua`
  requires.
- **Elemental staves:** the sixteen staves, the Iridal Staff and the
  Chatoyant Staff now show their element's staff bonus and perpetuation cut,
  which the generator names since AXI #1593.
- **Amemet Mantle and +1 (AXI-272):** worn from level 60.
- **Icons:** 42 Onslaught weapon icons carry the tier frame (AXI #1601).
- **Spells:** Curaga II and III at White Mage 30 and 50, Recuraga I to IV for
  Red Mage (AXI #1592).
- **Abilities:** Skyward Edge, Chain Blade and Spellblade at Red Mage 20,
  main job only (AXI #1597).

78 records change, none is added or removed: 15,546 records, 151 icons, 547
spells, 568 abilities, 900 latent-stat items, 513 pet-stat items and 1,627 HQ
pairs. Fishing, digging, zones, gear sets, level scaling and item scripts come
back identical apart from line endings. The Masterwork Tool (AXI-64) is not
gear and reaches no table here.

The `tools/dlac-pack` tests pass on the server side. Every CI command passes
on Lua 5.4. Not checked in game.

# AscensionXI catalog refresh, December 7, 2026

DLAC `2026.12.07a` regenerates the complete pack from AscensionXI main
`4d1df58e52` (after #1544), for the December 7 release, and `2026.12.07b`
makes the Return Ring's row follow AscensionXI (below). The generator needed
no change. The `tools/dlac-pack` tests pass (93). One record changes. Nothing
is added or removed.

- **Olduum Ring (AXI-247):** id 15769 is worn from level 50, not 60.

Everything else in the pack comes back identical apart from line endings:
15,546 records (the Tier 5 Onslaught rewards and Awakened +1 gear from #280
included), 151 icons, 543 spells, 565 abilities, 897 latent-stat items, 508
pet-stat items and 1,627 HQ pairs. The other server changes in this release
reach no generated table here. Recure's new main-job-only flag (AXI-246) is
not something the spell picker models, its levels are labels only. Rage pact
skillchains (AXI-238), Ammo Mastery (AXI-231), the weapon skill numbers, the
Dragon Talon recipe (#1544), the crafted HQ sale prices and Burdock Root on
HELM band 5 (AXI-230) have no field in the pack.

**Return Ring (AXI-91), `2026.12.07b`:** on AscensionXI the Return Ring now
takes you to the nation you serve, keeps one charge that is never spent, and
works once an hour. `feature/useitem.lua` still called it the outpost warp, in
a table shared with the other server packs. The new hand-kept
`servers/ascensionxi/teleports.lua`, read through `serverpack.teleports()`,
changes that row by item id. The Teleports menu reads "Home nation",
`/dl t return` says "teleporting to your home nation", `/dl t home` finds it
beside the Nomad and Moogle Caps, and `/dl t outpost` is the Homing Ring
alone. The CEXI pack ships no such file and keeps "Outpost". The charge count
(1/1) and the hour's countdown were already read from the game, so they
follow the server with no change. The 30 second equip wait is the same. No
generated file changes for this.

Client DATs: the AXI checkout's LFS files were hydrated before generating,
and all 15,546 records take their name from the tracked DATs, none from the
fallback.

Verification, offline only: pack lint (ascensionxi 51), core tests 8,216
(SPK33b-f and UTP1-5 are new, and UTP1, 2b, 3 and 4 fail with the pack
lookup switched off), UI smoke 1,849, the server pack isolation check (both
packs' `teleports()`), and the other commands in DLAC CI, all on Lua 5.4.
Not checked in game.

---

# AscensionXI catalog refresh, December 2, 2026

DLAC `2026.12.02a` regenerates the complete pack from AscensionXI main
`5a4e91ceaa` (after #1515) plus the generator change in AscensionXI commit
`162c611865` (branch `claude/addon-catalogs-recure`). The spell picker read
only the stock spell table, so it never saw a module change. It now replays
the enabled module SQL, as the ability picker already did. The
`tools/dlac-pack` tests pass (91). Only the two picker databases and the
manifest's spell count change. The item catalog, icons and every other
generated file are identical apart from line endings.

- **Spell picker (543 spells, was 537):** Recure, Recure II, III and IV at
  Red Mage 10, 20, 30 and 40 (#1498, #1515), and Baramnesia (Red Mage 65)
  and Baramnesra (White Mage 65) are new. Cure II is White Mage 10 (#1476),
  Refresh is Red Mage 40 (#1476), Regen is 20 for White Mage, Red Mage and
  Rune Fencer, Regen II is White Mage 40 and Red Mage 75, Regen III is White
  Mage 60, Sleep II is Red Mage 50, and Banishga is White Mage only (the era
  rollback).
- **Ability picker:** Composure at Red Mage 10, not 20 (#1515). 565 abilities.

The GM diagnostic spell 4095 gives every job level 1 on the server, so the
generator leaves it out.

Client DATs: the AXI checkout's LFS files were hydrated before generating,
and all 15,529 records take their name from the tracked DATs, none from the
fallback.

Verification, offline only: pack lint (ascensionxi 51), core tests 8,204,
UI smoke 1,849. Not checked in game.

---

# AscensionXI catalog refresh, December 1, 2026

DLAC `2026.12.01b` regenerates the complete pack from AscensionXI main
`48ee89ca8e` (after #1511). It also carries `2026.12.01a`'s guild ring
change (#277), which no AscensionXI pin had picked up yet. The generator
needed no change. The `tools/dlac-pack` tests pass (84). 15,529 records
(2 added, 4 changed, none removed), 2 new icons. Every other generated file
is identical apart from line endings.

- **Bronze Great Axe and Bronze G. Axe +1 (#1489, #1495):** ids 20052 and
  20053, level 1 for WAR, DRK and RUN, with their icons and the NQ/HQ pair
  in `hqpairs`.
- **Prime Ring (#1494):** id 15790 is renamed from Multiple Ring. Its latent
  is HP+6 and MP+7 at level 67, replacing DEF+50 and MP+20 on multiples of 10.
- **Mercurial Kris (#1505):** Red Mage can equip it.
- **Thrakon Breastplate (#1501):** level 60, not 61.
- **Lu Shang's Fishing Rod (#1457):** Fishing skill +20, in the catalog and
  in the Fishing Gear helper's `gearBonus`.
- **Ability picker:** Samurai's Mikiri (20), Sasoi (30) and Shukuchi (30)
  (#1451), and Velocity Shot at Ranger 20, not 45 (#1466). 565 abilities.

Client DATs: the AXI checkout's LFS files were hydrated before generating,
and all 15,529 records take their name from the tracked DATs, none from the
fallback.

Verification, offline only: pack lint (ascensionxi 51), core tests 8,204,
UI smoke 1,849. Not checked in game.

---

# AscensionXI catalog refresh, November 23, 2026

DLAC `2026.11.23b` regenerates the complete pack from AscensionXI main
`73f4aa1b14` (after #1324), for the Samurai release. The generator had
already been taught Samurai's three stats on the AscensionXI side
(`modtable.py`, #1374 and #1380). The `tools/dlac-pack` tests pass (80).
15,516 records (21 added, 15 changed, none removed), 21 new icons. Every
other generated file is identical apart from line endings, except
`latentstats` (11 more items) and `petmods` (3 more).

- **Samurai's Artifact and relic gear (#1374, #1380):** the five Myochin
  pieces are level 50 with the server's new stats, the five Saotome pieces
  carry theirs, and all ten have a Hasso line and a Seigan line (status
  latents on effects 353 and 354). Saotome Haidate no longer has a Third Eye
  counter rate; Sao. Haidate +1 reads Third Eye counter damage.
- **Magoroku (#1374):** level 40, DMG 63, with its new stats.
- **Samurai's Onslaught great katanas (#1374):** Forsaken Gr. Katana (20036),
  Rkndl. Gr. Katana, +1 and +2 (20037 to 20039).
- **Awakened weapons (#1324):** fourteen level 40 weapons, ids 20023 to
  20035 and Awk. Gr. Katana 20040, with the Awakened Club's Afflatus lines,
  the Awakened Rapier's stance lines and the Staff's and Lance's pet stats.
- **Onslaught T4 rewards (#1324):** Sanguine Cape (26584), Equilibrium Ring
  (26585) and Companion's Pendant (26586, Regen for every pet).
- **Spike Necklace and Fang Necklace (#1372):** level 20.
- **Pet Food Alpha (#1345):** level 10.

Hand-kept, in the same change:

- `stances.lua`: the Awakened Rapier joins Red Mage's Duelist Stance and
  Composure tables. Samurai gets a `hasso` and a `seigan` table (the ten
  Artifact and relic pieces, plus the two level 99 Kasuga pieces that carry
  the same latents and never count under the cap) and both as Stance Gates.
- `gear\stancestats` and `gear\gearoptim`: Set Types `hasso` and `seigan`,
  offered on Samurai. This is general client code, as Paladin's two were on
  October 25.
- `statdefs.lua` (the pack's): labels for Skill Chain TP Bonus, TP Counter
  and Third Eye Counter Dmg.

The Awakened Club's Afflatus lines stay raw (`JUDGEMENT_BONUS`,
`REGEN_BONUS`), as the Rekindled Clubs' are: the generator has no name for
them.

Client DATs: the worktree's LFS files were hydrated before generating, and
all 15,516 records take their name from the tracked DATs, none from the
fallback.

Verification, offline only: all 47 DLAC CI commands (core 8,201, UI smoke
1,849), pack lint (ascensionxi 50, cexi 39). `tests/stance_sets.lua` holds
the Samurai tables to the generated latent rows both ways. Not checked in
game.

---

# AscensionXI catalog refresh, November 16, 2026

DLAC `2026.11.16b` regenerates the complete pack from AscensionXI main
`7a38364f18` (after #1303). The generator needed no change. The
`tools/dlac-pack` tests pass (79). 15,495 records (1 added, 4 changed, none
removed), 1 new icon. Every other generated file is identical apart from line
endings.

- **Star Band (#1284, #1297):** id 26583, a level-1 ring for every job with
  no stats, with its icon.
- **Light Crossbow and Light Crossbow +1 (#1302):** Thief can equip them.
- **Leaping Boots and Leaping Boots +1 (#1292):** Monk can wear them.
- **Lifter's Ring (#1299):** id 26582 already carried the new name since
  `2026.11.16a`. This run writes the same record.

Client DATs, checked in the same AXI checkout before generating:
`sync-dats.py verify --require-content` reads 1,531 DATs, 988 HD DATs and
3 launcher files with 0 problems, and its own suite passes. All 15,495
records take their name from the tracked DATs, none from the fallback.

Verification, offline only: all 46 DLAC CI commands (core 8,120, UI smoke
1,831), pack lint (ascensionxi 50, cexi 39).

---

# One record renamed, November 16, 2026

DLAC `2026.11.16a`. AscensionXI renamed item 26582 from Courier's Ring to
**Lifter's Ring** (AXI #1299). The catalog record is now `LiftersRing`, with
the new name, in its sorted place. It comes from a generator run on that AXI
branch. Nothing else from that run was taken: Star Band (26583) and its icon
wait for the next full refresh.

---

# AscensionXI catalog refresh, November 15, 2026

DLAC `2026.11.15b` regenerates the complete pack from AscensionXI main
`8ac9bef8d0` (after #1272). The generator needed no change here: the one new
mapping came with the server PR. The `tools/dlac-pack` tests pass (63).
15,494 records (5 added, 14 changed, none removed), 503 pet-stat items
(3 added), 5 new icons. The 884 latent-stat items, the 27 dig zones, the
fishing tables and the Stable catalog and portraits are unchanged.

- **Dragoon's Artifact and relic gear (#1268):** Peregrine at 40 (DMG 66,
  STR+2, DEX+2, VIT+2, Accuracy+3). The five Drachen pieces drop to level 50
  with new lines built on STR, Accuracy and Attack, and lose their elemental
  resistances. The five Wyrm pieces keep their levels and get new lines too,
  with Haste on the Mail, Finger Gauntlets and Brais.
- **Spirit Link TP Kept (#1268):** 25 each on Wyvern Mail, Drachen Brais
  (and +1) and Wyrm Armet (and +1).
- **Dragoon's Onslaught lances (#1268):** Forsaken Lance and Rekindled Lance
  (Lv10), Rkndl. Lance +1 (Lv20) and +2 (Lv30), ids 20019-20022, each with its
  icon. The three Rekindled lances give the wyvern Store TP +2 / +3 / +4,
  which DLAC shows under `Wyvern`.
- **Courier's Ring (#1236):** id 26582, a level-1 ring for every job with no
  stats, with its icon.

One new stat had no DLAC name. The server maps it in
`tools/dlac-pack/modtable.py` (#1268), and `statdefs` and `modaliases`
register it here:

| Server modifier | Catalog key | Label |
|---|---|---|
| `SPIRIT_LINK_TP_KEPT` | `SpiritLinkTPKept` | Spirit Link TP Kept (%, new) |

The label follows the server's wording and is not yet approved by the owner.

Hand-kept tables checked: `stances.lua` (no latent row changed) and the
Avatar-Rage table (the only pet ability script that changed, Ruinous Omen, is
Diabolos's Astral Flow and isn't in it). Every other generated file is
identical apart from line endings.

Client DATs, checked in the same AXI checkout before generating:
`sync-dats.py verify --require-content` reads 1,531 DATs, 988 HD DATs and
3 launcher files with 0 problems (manifest hashes, no LFS pointers, Japanese
twins), and its own suite passes. All 15,494 records take their name from the
tracked DATs, none from the fallback.

Still not in DLAC:

- `abilities.lua` and `spells.lua` read stock SQL only, so Dragoon's reworked
  wyvern abilities (#1268) are missing from the Triggers browse list, like the
  earlier Ranger, Paladin and Summoner kits. Typed names still work.
- The Courier's Ring isn't in the Teleports menu. The catalog only knows the
  item. (Added in `2026.11.15c`.)

Verification, offline only: all 45 DLAC CI commands on Lua 5.4 (core 8,098,
UI smoke 1,814), pack lint (ascensionxi 49, cexi 39).

---

# AscensionXI catalog refresh, November 10, 2026 (BST release fixes)

DLAC `2026.11.10b` refreshes the full pack from AscensionXI
`3da7ad338af7bdca886303ee9015767cc84d53fc`, after the BST fixes and launcher
publication PRs #1201 and #1203. Only the generated Stable catalog changes:

- Dhalmel's move is named **Dhalmel Berserk**, matching the client DAT and
  avoiding the native resolver collision with Warrior's Berserk.
- The five healing moves show Onslaught's Carbuncle's Light bonuses of
  **5% / 10% / 20%**. Shared moves appear on eight companion entries.

The semantic diff contains nine changed strings. Equipment, pet stats, icons,
portraits, fishing, digging, other generated tables and handwritten UI are
unchanged. The full generator ran with the installed base client as a read-only
fallback and the release checkout's DAT overlays.

Verification: 62 generator tests, pack lint (49 checks), 8,083 core checks,
1,778 UI smoke checks, catalog/stat mapping, all five Stable suites and the
cross-repository server/DLAC protocol suite passed. Core and smoke tests ran
under Lua 5.4. The protocol suite used the project's LuaJIT runtime after
generating enum files with `python -m tools.codegen build`.

Merge this DLAC PR before its linked AscensionXI pin PR. The pin may reference
this reviewed commit before merge, as allowed by the authoritative AXI release
routine. The AXI merge updates staging only. Do not promote the channel to
production until the paired BST server release is ready. On staging, update
through the launcher, reload DLAC and confirm `/dl check` shows `2026.11.10b`,
the Dhalmel move name and the healing details. Rollback is an AXI pin revert.

---

# AscensionXI catalog refresh, November 8, 2026

DLAC `2026.11.07b` regenerates the complete pack from AscensionXI main
`e8c6ae9893` (after #1167). The generator needed no change, and the
`tools/dlac-pack` tests pass (61). 15,485 records (5 added, 13 changed, none
removed), 884 latent-stat items (15 changed), 5 new icons. Pet stats (491
items) and the 27 dig zones are unchanged.

- **Ranger's Artifact and relic gear (#1167):** Sniping Bow at 40 (DMG 36,
  AGI+5, Ranged Accuracy+5, Ranged Attack+5). All five Hunter's pieces drop to
  level 50, with new lines built on AGI, STR, Ranged Accuracy and Ranged
  Attack. The five Scout's pieces keep their levels and get new lines too:
  Snapshot+3 on the Jerkin, and Barrage Acc+10 with Ranged Accuracy+5 on the
  Bracers.
- **Ranger's Onslaught bows (#1167):** Forsaken Bow and Rekindled Bow (Lv10),
  Rkndl. Bow +1 (Lv20) and +2 (Lv30), ids 20011-20014, each with its icon.
- **Hostile Herbivores rings (#1123):** the 15 job rings' latents read
  `HP_OVER_PERCENT` 75 instead of `HP_UNDER_TP_UNDER_100`. The Sorcerer's
  Ring's threshold moves from 76 to 75. DLAC evaluates neither condition, so
  only the item card's data changes.
- **GM Saber (#1132):** id 20010, a GM-only level-1 sword, with its icon.
- **Save the Queen (#1127):** model 1195, its own sword.
- **Garrison Hose (#1118):** level 20 instead of 21.

Every stat key is one DLAC already names, including `BarrageAcc` and
`Snapshot`. Hand-kept tables checked: `stances.lua` (no stance latent changed)
and the Avatar-Rage table (the only pet ability script that changed, Spring
Water, is a Ward). Every other generated file is identical apart from line
endings.

Still not in DLAC:

- `abilities.lua` and `spells.lua` read stock SQL only. Ranger's Decoy Mark,
  Decoy Shots and Arrow Coating (#1149) and Paladin's Rebuke (#1156) are
  missing from the Triggers browse list, like the earlier Paladin and
  Summoner kits. Typed names still work.

---

# AscensionXI catalog refresh, November 1, 2026

DLAC `2026.10.31c` regenerates the complete pack from AscensionXI main
`4d773d1371` (after #1110), with the generator mapping in the November 1 pin
PR. The `tools/dlac-pack` tests pass (58). 15,480 records (5 added, 11
changed, none removed), 884 latent-stat items (1 added, 2 removed), 5 new
icons, 27 dig zones.

- **Summoner's Artifact and relic gear (#1088):** Kukulcan's Staff at 40
  (DMG 24, Perp. Cost 1), the five Evoker's pieces at 50 and the Summoner's
  pieces at their levels, with new lines. The Evoker's Doublet loses its
  per-avatar elemental resistances (latent `PET_ID`).
- **Summoner's Onslaught staves (#1088):** Forsaken Staff and Rekindled Staff
  (Lv10), Rkndl. Staff +1 (Lv20) and +2 (Lv30), ids 20006-20009, each with
  its icon.
- **Carbuncle Mitts (#1083):** Carby Perp- 3 instead of the retail halving,
  plus No Departure Threat. An obsolete Carbuncle latent worth 0 is gone.
- **Grand Aketon (#1083):** id 26581, a level-1 body for every job, DEF 1,
  with Movement Speed +12 as a `ZONE` latent in the city zones 230-246. Its
  icon is new.
- **Digging (#1083):** Caedarva Mire (79) has a Burrow and a Bore pool.
- **Zones (#1076):** Gwora-Throne Room allows pets and Trusts (`m = 2176`).

Two of the new stats had no DLAC name. The pin PR maps them in
`tools/dlac-pack/modtable.py`, and `statdefs` and `modaliases` register
them:

| Server modifier | Catalog key | Label |
|---|---|---|
| `WARD_TP_KEPT` (30021) | `WardTPKept` | Ward TP Kept (%, new) |
| `NO_AVATAR_DEPARTURE_THREAT` (30020) | `NoDepartureThreat` | No Departure Threat (new) |

`tests/ascensionxi_digging_ui.lua` expects 27 zones and checks Caedarva's
pools. Every other generated file comes back identical apart from line
endings.

Still not in DLAC:

- The AscensionXI generator doesn't read `item_mods_pet`, so avatar-side
  stats (the Summoner's Horn's "Avatar: Magic Accuracy+10") aren't in the
  catalog.
- `abilities.lua` and `spells.lua` read stock SQL only. Summoner's Avatar
  Wards and the new Siphons are missing from the Triggers browse list, like
  Paladin's kit. Typed names still work.

---

# AscensionXI catalog refresh, October 25, 2026

DLAC `2026.10.25a` regenerates the complete pack from AscensionXI main
`5add37d501` (after #1061), with the generator mapping in the October 25 pin
PR. The `tools/dlac-pack` tests pass (56). 15,475 records (8 added, 14
changed, none removed), 885 latent-stat items (13 added, 1 changed), 8 new
icons.

- **Paladin's Onslaught weapons (#1061):** Forsaken Sword and Forsaken
  Gt.Sword (Lv10), Rekindled Sword and Rkndl. Gt.Sword (Lv10), the +1s (Lv20)
  and the +2s (Lv30), ids 19998-20005, each with its icon.
- **Paladin's Artifact and relic gear (#1061):** Honor Sword at 40 (DMG 31).
  The five Gallant pieces at 50 and the five Valor pieces at their retail
  levels get new base lines. Each piece also has a Divine Guard line and a
  Divine Fury line (latent 30002, `PLD_STANCE_EXACTLY`, power 1 and 2), so
  Enmity, Cover, Rampart, Shield Bash and Sentinel move out of the plain
  stats.
- **Rekindled Rapiers (#1058):** the plain INT/MND is gone. Composure gives
  INT/MND (latent 30001), and Focus or Trance gives Enhancing skill and
  Enspell damage (latent 30000).
- Venery Bow's Skillchain damage latent reads `SkillchainDamage` instead of
  the raw `SKILLCHAINBONUS`.

Three of #1061's latent stats had no DLAC name. The pin PR maps them in
`tools/dlac-pack/modtable.py`, and `statdefs` and `modaliases` register
them:

| Server modifier | Catalog key | Label |
|---|---|---|
| `PLD_LIGHT_DURATION` (30017) | `PaladinLightDuration` | PLD Light Dur. (new) |
| `COVER_MAGIC_ON_USE` (30018) | `CoverMagicRanged` | Cover M/R |
| `SKILLCHAINBONUS` (174) | `SkillchainDamage` | SC Dmg |

`catalog_stat_mapping` now also refuses a raw name in the latent rows.

The hand-kept `stances.lua` follows the server. Paladin gets two Set Types,
**Divine Guard** and **Divine Fury**, each with its ten pieces' rows. The
Rekindled Rapiers join Duelist Stance and Composure. `tests/stance_sets.lua`
holds each table equal to its latent rows both ways, and now fails on any
stance latent row that no table claims.

Still not in DLAC:

- `abilities.lua` and `spells.lua` read stock SQL only. The Triggers browse
  list still shows Composure at 50 (the server says 20 since #1058) and has
  none of Paladin's new abilities (Divine Guard, Divine Fury, Palisade, the
  divine elements and Lights). Typed action names still work.

# AscensionXI catalog refresh, October 22, 2026

DLAC `2026.10.22b` regenerates the complete pack from AscensionXI main
`b55f2d3416` (after #1038). Every generated file comes back identical to
main's apart from line endings: #222's refresh (`2026.10.21a`) had already
picked up the relic armor rework (#1022) and Craftsman's Restraint. Nothing
is added, changed or removed. The `tools/dlac-pack` tests pass (54).

One hand-kept table did need the server's change. `stances.lua` gains the
four Duelist's relic pieces' Focus or Trance stats (#1022, latent 30000), so
a **Duelist Stance** set counts them. `tests/stance_sets.lua` now fails when
that table and the pack's latent 30000 rows disagree.

`2026.10.22c` names #1022's six ability modifiers (30011-30016), which had
reached the catalog under their raw server names. The generator change that
maps them is in the AXI pin PR (#1040, `tools/dlac-pack/modtable.py`). Six
records change one key each:

| Piece | Catalog key | Label |
|---|---|---|
| Warrior's Mask | `DefenderCureReceived` 5 | Defender Cure Rcv.% |
| Assassin's Vest | `CollaboratorShare` 4 | Collaborator % |
| Melee Crown | `ResonanceDuration` 15 | Resonance Dur. |
| Melee Cyclas | `FocusDuration` 15 | Focus Dur. |
| Etoile Casaque | `UnbrokenRhythmDuration` 5 | U.Rhythm Dur. |
| Sorcerer's Coat | `TwinBurstBonus` 5 | Twin Burst% |

`2026.10.22d` adds the **Composure** Set Type for Red Mage. `stances.lua`
gains the seven Composure-only rows (latent 30001, power 1) of the Warlock's
and Duelist's pieces, and the parity check holds them to the pack too.

Still not in DLAC:

- `abilities.lua` reads stock `sql/abilities.sql` only, so the ability picker
  doesn't offer module abilities such as #1013's Subjugate, Primal Font and
  Power Trip.

# AscensionXI catalog refresh, October 19, 2026

DLAC `2026.10.19b` regenerates the complete pack from AscensionXI main
`073c9ac6ec` (after #1012), with the generator fix in the October 19 pin
PR. One record changes. Nothing is added or removed.

On main it lands after DLAC `2026.10.21a` (#222), whose own pack refresh
(Craftsman's Restraint; 15,467 records, 872 latent-stat items) already
carries the Mercurial Kris line, so `catalog.lua` stays as #222 wrote it.
With this PR on main, DLAC prints `2026.10.22a`.

- Mercurial Kris (18020) adds Dancer to its jobs (AXI #1004,
  `mercurial_kris_dnc.sql`).

AXI #1004 also put the Sand Charm (13095, a neck with no fishing stat) on
Fennella's shelf while Celestina's quest is active, and that stopped the
generator: `fishdb.py` refused any shelf item outside Head to Feet. It now
leaves gear without a fishing stat off the set's ladder, so the fish window
shows the same five Fisherman's pieces. `data/fishdb.lua` comes back
byte-identical. #1004's new fish turn-ins (half a catch's points, six fish
excluded) are not read: nothing in DLAC shows them yet.

The Debahocho's Cooking +2 / +3 (`2026.10.19a`, same PR) stays a main-hand
latent in `data/latentstats.lua`, not a catalog stat: the generator reads
`item_mods` into the catalog and `item_latents` into the latents, and DLAC
now folds a piece's latents for its own slot into the craft numbers.

Totals: 15,466 equipment records, all named from tracked client DATs, 71
icon overrides and 869 latent-stat items, all unchanged. Every other
generated file comes back byte-identical.

The spell and ability gap below is still open.

# AscensionXI catalog refresh, October 17, 2026

DLAC `2026.10.17b` regenerates the complete pack from AscensionXI main
`776bfe8693` (after #989), with the generator fix in AXI #991
(`d1dd5b5996`). Four existing records change. Nothing is added or removed.

- Pebble (17296) is for every job, not the twelve it listed (AXI #959).
- Sleep Arrow (18158) goes from level 35 to 15, and Sleep Bolt (18149) from
  20 to 15 (AXI #959).
- Chocobo Torque (10924) goes from level 81 to 1 (AXI #901).

`data/fishdb.lua` learns what a skill-up is worth since AXI #982: 0.1 to
0.4, even odds, from a fish at least 10 above your base skill, and 0.1 from
any other (`stepUpTo = 0.4`, `stepGap = 10`). The chances and the ceiling
are unchanged, and they were all the fish window showed, so nothing DLAC
displayed was wrong. `2026.10.17c`, in the same PR, adds the amount: a fish
that qualifies reads "skill-ups: 50% a catch, 0.1-0.4 each, up to 40 (...)",
and any other "0.1 each".

#982 had stopped the generator: `fishdb.py` refuses a progression header it
does not recognise, and #982 reflowed the chance ternary and changed the
amount. AXI #991 reads both shapes, the one before #982 and the one after,
and still fails on anything else. Rerun from main once #991 merges: the pack
should come back byte-identical.

Totals: 15,466 equipment records, all named from tracked client DATs, 71
icon overrides and 869 latent-stat items, all unchanged. Every other
generated file comes back byte-identical.

Not covered, before this refresh or after it: `data/spells.lua` and
`data/abilities.lua` come from the stock `sql/spell_list.sql` and
`sql/abilities.sql` only. The 22 enabled module SQL files that grant or
re-level a spell or an ability never reach DLAC's pickers: Despoil at THF 45
(AXI #979) and Twin Burst at BLM 50 (`blm_elemental.sql`) are missing.
Triggers still match those actions by name.

Verification, offline only: 53 generator tests, AscensionXI pack lint (46
checks), the core suite (7,872 checks, #218 included), UI smoke (1,696
checks) and the other 30 commands in DLAC CI, on Lua 5.4 under Windows and
under WSL from an LF export of the tree.

This release also carries everything merged into DLAC main since AXI's
current pin `f5b7779` (`2026.10.12c`), the head of #211, which did not
include #209 and #210: HELM's Always on and badge switch (#209), the Gear
Vault layout's one-click right-click (#210), mode sections from one row
(#212), smoother frames and Sets Copy to (#213), the Gathering Gear skill
table (#214), Fishing Gear on AscensionXI (#215, with AXI #964), MaxMP on
AscensionXI (#216), race-specific gear in words (#217) and the Pet
conditions on the pet's element (#218, `2026.10.17a`). Promote the
pin's channel in the same deploy as a server image from AXI main at or after
`776bfe8693`, which holds #964 and every catalog change above
([ascensionxi-release-routine.md](ascensionxi-release-routine.md)).

---

# AscensionXI catalog refresh, October 12, 2026

DLAC `2026.10.12c` regenerates the complete pack from AscensionXI main
`8f8e736aee` (after #923). Five existing records change. Nothing is added
or removed.

- Rekindled Club (19976), +1 (19985) and +2 (19992) gain stance latents:
  Regen +1/+2/+3 (`REGEN_BONUS`) while Solace (417) is active and
  Judgement +1/+2/+3 (`JUDGEMENT_BONUS`) while Misery (418) is active
  (AXI #914). Like `GUARD_PERCENT`, both keep their raw server names.
- Sleep Bolt (18149) and Sleep Arrow (18158) go from +100 to +40 ranged
  accuracy, and both take a 180 delay (the bolt was 90, the arrow 288)
  (AXI #905).

Totals: 15,466 equipment records, all named from tracked client DATs, 71
icon overrides, and 869 latent-stat items (866 before). Every other
generated file comes back byte-identical.

Verification, offline only: AscensionXI pack lint (39 checks), the core
suite (7,577 checks), UI smoke (1,645 checks) and the other 28 commands in
DLAC CI, all on Lua 5.4.

The version letter is `c` because the open DLAC #209 and #210 already
claim `2026.10.12a` and `b`. Whichever of the three merges last resolves
the one-line `addon.version` conflict in `dlac.lua`.

---

# AscensionXI catalog refresh, October 11, 2026

DLAC `2026.10.11a` regenerates the complete pack from AscensionXI main
`65225edf03` (after #896). Six existing records change. Nothing is added
or removed.

- Royal Cloak (13749), Aristocrat's Coat (13774), Demon's Cloak (13780)
  and Dalmatica +1 (13788) go from Refresh +1 to Refresh +2 (AXI #871).
  Vermillion Cloak and Dalmatica keep +1 on purpose.
- Sleep Bolt (18149) and Sleep Arrow (18158) gain +100 ranged accuracy and
  `RANGED_FIXED_DAMAGE = 1`, so a hit lands as exactly 1 damage. Sleep
  Arrow's sleep chance goes from 95 to 100 (AXI #891).

`RANGED_FIXED_DAMAGE` has no DLAC stat name, so it shows as a raw key under
Misc. Totals: 15,466 equipment records, all named from tracked client DATs,
and 71 icon overrides, both unchanged. Every other generated file comes back
byte-identical, so the generator still reproduces the committed pack and the
diff is only these two server changes.

Verification, offline only: 37 generator tests, AscensionXI pack lint (39
checks), the core suite (7,577 checks), UI smoke (1,645 checks) and the other
27 commands in DLAC CI, all on Lua 5.4.

This release also carries everything merged into DLAC main since AXI's
current pin `ea8f4cf` (`2026.10.09a`): the Nexus crafting-odds preview
(#204), the Anchor Ring in the Teleports menu (#205), the dig and HELM
storage fixes (#206), the White Mage flower gauge (#207, 10.10a-f) and the
DNC Status Job helper (#201). Their server halves (AXI #855, #873, #876) and
the two catalog changes above are all on AXI main. Prod runs `6134da8063`,
which has none of them, so promote the pin's channel in the same deploy as
a server image built from AXI main at or after `65225edf03`
([ascensionxi-release-routine.md](ascensionxi-release-routine.md)).

---

# AscensionXI catalog refresh, October 9, 2026

DLAC `2026.10.09a` regenerates the complete pack from AscensionXI main
`b311f830b3` (AXI #834). The four guild crafting headpieces are added with
their icons: Carpenter's Cap (26576), Smithy's Goggles (26577), Tanner's
Bandana (26578) and Alchemist's Goggles (26579). Each is a level-1 Head piece
with DEF 1 and +1 to its craft. Carpenter's Gloves, Smithy's Mitts, Tanner's
Gloves and Caduceus lose their +1 craft skill. Those pieces sat outside the
Head slot, so they could stack with Artisan's Hat past the intended +10. The
refresh also picks up Almogavar Bow +1 (19997) and Faerie Tunic +1 (26575),
which were already live on the server. Totals: 15,466 equipment records, all
named from tracked client DATs, and 71 icon overrides.

A fresh `gen_pack.py` run from that commit is byte-identical to the
committed pack. Generator tests (37), AscensionXI pack lint, the core and UI
suites, and `tests/ascensionxi_guild_headgear.lua` all pass. That last test
checks +10 for all eight crafts with the full set. The server half (items,
guild menus, free exchanges, the Artisan recipe) shipped in AXI #834. The
DLAC pin follows in an AXI PR
([ascensionxi-release-routine.md](ascensionxi-release-routine.md)). Prod must
promote that pin's channel together with #834's server image.

---

# AscensionXI catalog refresh, October 4, 2026

DLAC `2026.10.04b` regenerates the complete pack from AscensionXI main
`b0222b6a41`. It adds the fourteen Rekindled +1/+2 weapons (19983-19996)
and their icons: seven level-20 weapons and seven level-30 weapons. No
existing equipment records change or disappear. Totals: 15,460 equipment
records, all named from tracked client DATs, and 65 icon overrides.

The generator change to write `data/digdata.lua` on every run is already
merged in AscensionXI (`3271801528`, PR #780). This refresh verifies that
the table in DLAC #197 matches main: 26 zones, 649 rows, Burrow and Bore
enabled. The other generated datasets and hand-maintained pack files are
unchanged. No new generator code is needed.

Reproduce from that server commit with hydrated item DATs:

```powershell
python -m unittest discover -s tools/dlac-pack -v
python tools/dlac-pack/gen_pack.py --out <dlac>/servers/ascensionxi --game "C:/AscensionXI/Game/FINAL FANTASY XI"
```

The release extends DLAC #197 so the accepted digging feature and current
catalog ship together. The companion AscensionXI launcher PR must pin this
exact DLAC revision and resolve every file hash; re-resolve if review changes
the payload. Human merge order: DLAC first, launcher pin second. The pin merge
publishes the staging DAT channel automatically. Test that channel, then select
its resulting `sha-...` tag as `channel_tag` in today's production deployment;
`keep` would retain the old DLAC release. See the companion server handoff
`documentation/custom/dlac-2026-10-04-release.md` for validation and rollback.

Players following addon updates receive this version on their next launcher
start after channel promotion. Developer Git installs require a Git update;
running clients need `/addon reload dlac`. Verify `/dl check` says
`2026.10.04b`, inspect the new weapons and icons, and open the Digging tab.
The digging feature was owner-accepted in the client in #197; this catalog
refresh is verified offline only. Prepared for review, not deployed.

Verification: 35 generator tests; all DLAC CI commands (7,547 core checks,
1,628 UI smoke checks and focused regressions); 35 pack-lint checks; digging
and HELM tests against the source server checkout. A complete record comparison
confirms exactly IDs 19983-19996 were added at the intended levels, each with
a PNG, and every previous catalog record is unchanged.

---

# AscensionXI catalog refresh, October 2, 2026

DLAC `2026.10.02a` regenerates the complete pack from AscensionXI main
`3a3e7f9df1`. It adds six equipment records and icons (26569-26574):
Shaman's Belt +1, Artisan's Apron, Artisan's Hat, Kupo Shield +1/+2 and
Artisan's Torque. The base Kupo Shield now grants +1 crafting skills;
eight individual crafting torques now require level 1. No records are removed.
The pack contains 15,446 equipment records and 51 icon overrides, with all
names read from tracked client DATs. Hand-maintained pack files are unchanged.

Reproduce from that server checkout (with LFS DATs available):

```powershell
python -m unittest discover -s tools/dlac-pack -v
python tools/dlac-pack/gen_pack.py --out <dlac>/servers/ascensionxi --game "C:/AscensionXI/Game/FINAL FANTASY XI"
```

The normal generation command also runs the icon pipeline. Commit the whole
pack, including PNGs. Verification passed: 24 generator tests, all DLAC CI
commands (7,521 core checks, 1,620 UI smoke checks and focused regressions),
and 33 pack-lint checks. Live client rendering remains unverified.

Prepared for review, not deployed. Merge this DLAC PR before the companion
AscensionXI launcher-pin PR; that PR must pin the exact reviewed DLAC commit
and be re-resolved if the payload changes. Human release and client acceptance
remain required. After installation, reload DLAC and check new names, icons
and crafting bonuses. Developer Git installations need a Git update because
the launcher protects them. Rollback restores the previous full pack and
launcher pin together; no player configuration or database changes.

---

# AscensionXI catalog refresh, September 27, 2026

DLAC `2026.09.27e` regenerates the complete AscensionXI pack from server
main `2999eea01c`. Exactly 36 existing records change: the six base-job
Artifact weapons (level 40) and thirty armor pieces (level 50), matching
`client/sources/artifact-gear/items.json` and enabled `artifact_gear.sql`.
Traveler's Mantle +1 (26568, level 12) and its icon are added. Nothing is
removed: 15,437 equipment records, 42 icon overrides, 866 latent-stat items.
All equipment names come from tracked client DATs.

The generated latents include Berserk (56) and RDM stance (419) conditions.
This exports reference data; it does not add runtime latent evaluation or
new stat mappings. Existing unmapped modifiers remain raw server keys.
Hand-maintained pack modules and features are preserved.

Reproduce from the server checkout:

```powershell
python tools/dlac-pack/gen_pack.py --out C:/repos/dlac-catalog-refresh/servers/ascensionxi --game "C:/AscensionXI/Game/FINAL FANTASY XI"
python -m unittest discover -s tools/dlac-pack -v
```

Verification: 21 generator tests; DLAC pack lint (33 checks), catalog,
custom equipment and icon regressions; core suite (7,519 checks) and UI
smoke (1,612 checks). A comparison against the previous catalog verifies
that the changed IDs are exactly the 36 authored Artifact IDs and all
have the intended levels. No live-client verification was performed.

Prepared for review, not deployed. Merge this DLAC PR before its paired
AXI launcher-catalog PR. The AXI PR pins this immutable release commit;
re-resolve it if review changes the payload. A human releases the staging
channel and promotes it after acceptance. Check Artifact names, levels,
stats, and Traveler's Mantle +1 artwork in the client. Developer Git
installations require a Git update and `/addon reload dlac`; the launcher
protects them from overwrites. Rollback restores the prior full pack and
launcher pin together. No player configuration or database changes.

---

# AscensionXI catalog refresh, September 12, 2026

This branch regenerates the AscensionXI pack from server main `26d8accdec`
plus the corrected `tools/dlac-pack` generator on server branch
`codex/dlac-item-catalog`. The generator now applies enabled item SQL modules
in `modules/init.txt` order. The prior generator read only stock item dumps.

Result versus DLAC main `51c6005`: 17 added equipment records, 103 existing
records corrected, no removals, 15,418 total. Names all came from client DATs.
Added IDs 26547–26563 cover the two Forge Probe vests, Rabbit Charm +1,
Field/Worker caps, five Worker +1 pieces, Fisherman's/Angler's caps and five
Angler +1 pieces. A catalog record does not mean an item is obtainable:
probe gear and deferred Angler +1 equipment remain defined reference data.

The generator also restores Anchor Ring's level 15 requirement, level and
defense updates to Worker/Angler, expert crafting weapon damage and mods,
and isolated gear model IDs. It maps FishingSkill, TreasureHunter,
ResistSilence and CursnaReceived to existing DLAC vocabulary.

New stat definitions preserve AscensionXI's gathering values:

- `HarvestingExtraRoll`, `LoggingExtraRoll`, `MiningExtraRoll`,
  `ExcavationExtraRoll`: percent. Each 100 guarantees an extra roll; the
  remainder is the chance for one more. Not per-roll success chance.
- `HelmBreakReduction`: positive percentage points removed from the 50%
  break check after a failed swing, including excavation and headgear.
  Full Field leaves 25%; full Worker and Worker +1 reach zero.
- `HELM = 1` remains a compatibility/discovery flag. Do not turn it into a
  numeric upgrade tier or treat it as the actual break reduction.

The owner approved showing both numeric bonuses on September 12, 2026.
The owner also approved the Gathering Gear correction. It now uses
`gear/gathering.lua` for category-specific ladders ordered by extra rolls,
break reduction, lower equip level, then name. The generator declares
`helmModel = 'extra-rolls'` and reads `helmBreakBase` from the enabled server
HELM module's `BREAK_CHANCE`. Packs without the numeric model keep their
existing rules. Worker +1 outranks Worker, which outranks Field; eligible
headgear participates. All candidates are retained for level fallback.

`ui/automationsui.lua` keeps job/bag gates and writes the numeric category
ladders at autogear format 16. `dispatch.lua` version 168 selects them,
refusing saved manifests older than format 16 until rescan. Opening Gear
Helpers refreshes the old format. `feature/helmwatch.lua` computes planned
outfit totals; its `bonuses()` returns extraRoll, breakReduction, breakChance
and breakProof. `ui/helmui.lua`, `ui/helmbar.lua` and `/dl helm show` present
those numeric results without CatsEyeXI hats, Surveyor or venture-point claims.
The panel shows planned pieces and their individual bonuses. Totals explicitly
describe **planned gear**, since locks/other equipment rules can alter what is
actually worn. Weapon slots remain excluded and combat stand-aside is preserved.
The existing Fishing Gear helper does recognize `FishingSkill` after rescan.

Verification from this checkout:

```powershell
lua tests/pack_lint.lua ascensionxi
lua tests/ascensionxi_catalog.lua
lua tests/run_tests.lua
lua tests/smoke_ui.lua
```

All pass. Pack lint runs 30 checks through the real mount/walker. The item
test checks names, equipment levels, stats, display units and all three full
gathering sets across all four activities. Removing headgear from the totals
deliberately makes it fail. The headless suite passes 7,490 checks and UI smoke
passes 1,508, including numeric writer/engine integration, underlevel fallback,
job/bag filtering, category selection, stale data, headgear, clamping and numeric
render branches. The CEXI golden output changes only its format marker, 15 to 16.
In the server repository, nine Python tests pass, including source-derived HELM
constants; disabling module replay makes the Anchor Ring regression fail.
No live client testing or captures were used.

Client acceptance: default helper visibility remains off. Enable Gear Helpers
and Hobby Bar under Settings > Features and open Gathering Gear to refresh the
saved manifest. Inspect Field/Worker/Worker +1 at level 1: full sets give
+50/+100/+200 extra rolls and 25/0/0 percent break chance on a failed swing,
including excavation. Remove the cap to check totals, move the upgrade to a
non-equippable bag to check fallback, arm near a Point and confirm the planned
outfit equips. Enter combat to verify stand-aside and test a slot lock to confirm
the distinction between planned stats and actual equipment. Live appearance and
equip acceptance remain outstanding.

For regeneration, read server `documentation/custom/dlac-item-catalog.md`
and `tools/dlac-pack/README.md`. Run the generator into this pack directory,
preserving hand-maintained `features.lua`, `detect.lua`, `modules.lua` and
`modules/`. Three extra stock zone-latent rows for item 18693 are recovered
from the old whitespace-sensitive reader; latent condition support is not
newly certified. Other unmapped historical modifiers remain a wider audit.

Release follow-up, September 12: both implementation PRs below merged. DLAC
main `9542854` contains the catalog and engine 168, but its entry point still
declared `2026.09.10b`. This follow-up changes `dlac.lua` to `2026.09.12a`.
The display string is independent of `dispatch.lua`'s engine version; both
must be checked when releasing behavior changes.

The reported installed copy at `C:/AscensionXI/Ashita/addons/dlac` was on
`codex/gear-vault-duplicate-text`, commit `960200a`, with engine 167. Its four
uncommitted catalog/stat files match merged main exactly after normalizing
line endings. The old branch's patches are already represented on main
(`git log --left-right --cherry-pick HEAD...origin/main` has no left-only
commits). Preserve the branch and a named stash before updating this working
copy. No player configuration lives in those four files.

The launcher's `.git` protection deliberately skips this developer install.
Separately, AscensionXI's public catalog still pinned DLAC `0b272cdb54dc`
when the report arrived. A DLAC merge alone updates neither this Git checkout
nor that public pin. After this version correction merges, run in a server
topic checkout:

```powershell
python tools/addon-catalog.py bump dlac
python tools/addon-catalog.py verify
```

Review the resolved DLAC version and hashes, then submit the pin PR for human
merge. Do not pin unmerged work or dispatch release workflows. Developer
installs need a Git update; ordinary installs receive the published pin on
their next launcher start. In either case a running addon needs
`/addon reload dlac`, then `/dl check` should show `2026.09.12a`, engine 168.
Open Gear Helpers to refresh saved autogear format 16. Live client acceptance
remains outstanding. Rollback uses the preserved local branch/stash or a
revert PR plus the previous launcher pin; no database migration is involved.

Review: [DLAC #169](https://github.com/henkpoa/dlac/pull/169), paired with
[server #464](https://github.com/henkpoa/AscensionXI/pull/464).
