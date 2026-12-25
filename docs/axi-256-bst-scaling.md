# AXI-256: current companion reference delivery

This paired change updates the Stable reference for all 37 companion families
and 67 collectible varieties. It accompanies AscensionXI server PR #1621.
Earlier server work in #1618 is already merged. Continue DLAC PR #286 on its
existing branch, `codex/axi-256-bst-scaling`.

## Current behavior

The generated catalog contains 122 active Ready moves. The 31 retired moves
no longer appear. Metallic Body, Blockhead and Zephyr Mantle cost two charges.
Drainkiss, Tail Blow, Wild Oats, Eye Scratch and Lamb Chop unlock at level 1,
and Blockhead unlocks at level 20.

Damage details describe the current physical and magical scaling, including
ordinary STR contributions to magic, INT growth, TP effects and the distinction
between a multi-hit move's first hit and later hits. These are formula
references, not guaranteed final damage. Enemy defenses and resistance apply.

Healing shows 35% maximum HP for the four self-heals, snapshotted percentage
Regen, and Healing Breeze's per-recipient 8% / 10% / 12% recovery. Breeze targets
the companion and nearby party members. Rage and Dhalmel Berserk identify the
companion and Beastmaster as recipients. Their details show separate Attack
bonuses and the shared Defense penalty. Debuff descriptions include player
ceilings and remove retired effects such as Shakeshroom's Disease.

Crab Provoke, Uragnite magic return and Beetle owner protection remain described.
The shiny tooltip includes ranged attack and ranged accuracy. All portrait
pixels are unchanged.

Damage hovers show raw damage plus added damage per +1 pet stat
received from equipment. They use the active pet's actual stats and TP from an
on-demand F6 version-7 read. Raw damage assumes all hits land without criticals,
neutral physical ratio and no target-stat differences. Enemy defenses, resistance,
weather and other target effects are excluded. It is not expected combat damage.
All 75 damage moves have audited numeric preview metadata. TP-removal utility
moves keep their effect summaries. Random Needles shows a range before splitting
damage among targets. The full-stat increments and per-hit rounding are included.
Multiplier coefficients and full formulas appear after clicking for details.
No pet or an older server produces an explanation, never a guessed damage gain.
Normal version-5 Stable operations and version-4/5/6 reads remain compatible.
Equipment changes invalidate the snapshot, including replies already in flight.
Gameplay formulas are unchanged.

## Source and regeneration

Author source only in `C:\Projects\AscensionXI`, then export to the separate
canonical `C:\Projects\DLAC` checkout. Do not edit an installed client addon.

- `modules/custom/data/beastmaster_catalog.json` owns family membership,
  unlocks, costs and recipient hints.
- `client/sources/beastmaster/ready-descriptions.json` and `ready-scaling.json`
  own the reviewed description and formula text.
- Run `python tools/bst_playtest/generate_catalog.py`, then
  `python client/sources/beastmaster/build-portraits.py --metadata-only`.
- Export `client/sources/beastmaster/dlac` with
  `tools/dlac-pack/stable_portraits.py::export` to
  `C:\Projects\DLAC\servers\ascensionxi`.

The full generator checks reviewed source hashes. A changed formula requires
its authored reference and audit digest to be reviewed together. Persistent
server command IDs remain allocated even when absent from the Stable menu.
Do not restore the retired abilities from earlier draft proposals.

## Validation and release

Passed the actual server/Stable protocol and rendering harness:
`python tools/bst_playtest/check_protocol.py --dlac C:\Projects\DLAC`.
It checks all 122 active detail views and rejects retired entries, plus charge
presentation, literal percentages, paging, rename handling and habitat data.
The five DLAC `tests/stable_*.lua` suites pass under the canonical server's
LuaJIT runtime. Portrait assets are unchanged. The live damage hover also
updates Stable's `init.lua` and `view.lua` alongside the server's Lua wire handler.

Coordinate delivery with server PR #1621 and its native client DATs. The
separate written wiki update remains an unpublished draft in AscensionXI.
No staging or production deployment, manual wiki publication or client control
is part of this update. Native gameplay results and remaining balance limits
belong to `documentation/custom/axi-256-bst-ability-review/` in AscensionXI.
Rollback restores the prior generated catalog with the matching server and
client resources.

## December 25 · Healing Breeze · ticket batch #306

The recipient's Paladin Ascension bonus now appears in both the short description and calculation details. The server already applied it. See AscensionXI #1816, `client/sources/beastmaster/ready-scaling.json` and `scripts/tests/systems/bst_healing_support.lua`. An owner with 1,000 maximum HP below half at 1,000 TP recovers 132 HP before the perk and 147 with rank VI. The pet does not inherit the owner's bonus.

Only the Healing Breeze explanation changed in `servers/ascensionxi/modules/stable/catalog.lua`. Preserve the Stable's existing portrait layout. Copying AscensionXI's whole internal catalog would also copy its per-companion UV coordinates. The authored data and both exports agree on guides and moves. From the AscensionXI root, run `python -m tools.bst_playtest.check_protocol --dlac <DLAC-checkout>`. The protocol and UI checks, 146 damage checks, plus this repo's six Stable test files on Lua 5.4.6 all passed. No version, wire, balance or portrait asset changes are needed beyond this batch. Revert the corresponding descriptions together if the perk changes.
