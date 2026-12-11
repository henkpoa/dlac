# AXI-256: companion scaling, defense and control references

The Stable now describes the implemented INT and STR damage growth for Death
Ray, Fireball and Tremors in generated
`servers/ascensionxi/modules/stable/catalog.lua`. The shiny tooltip in
`servers/ascensionxi/modules/stable/view.lua` also lists ranged attack and ranged
accuracy, matching the server's base-stat repair. Those three magic changes keep their costs and effects; Tremors still
describes DEX Down. Later batches below update the approved costs/effects.
No addon logic or artwork changes are included here.

The physical follow-up updates Spinning Top and Cyclotail to fTP 4.375 at
1,000/2,000/3,000 TP, and Fluid Spread to fTP 3.125 at all three TP values.
All three remain two-charge moves. Fluid Spread retains its 1.5 attack
multiplier. These are coefficient descriptions, not guaranteed damage or a
claim that every family choice is balanced. The server's equal-charge research
and remaining coverage limits are in
`documentation/custom/axi-256-bst-ability-review/charge-value-comparison.md`.

The next physical batch sets Sprout Spin and Wild Rage to fTP 4.375 at all
three TP values. Cross Attack keeps two hits and uses fTP 2.5/2.75/3 on the
first hit at 1,000/2,000/3,000 TP, with fTP 1 on the second hit. Its Attack
multiplier is 1.65 for both hits. These three moves also retain two-charge
costs. Cross Attack's measured surplus over two Tentacles varies from about
4% to 24% across the tested conditions. It is not a fixed damage bonus.

The Funguar/Opo-opo batch adds first-hit fTP 2.375 for Spinning Claw, 2.625 for
Claw Storm and Queasyshroom, 1.75 for Numbshroom and 3.375 for Shakeshroom.
Opo-opo's second and third hits stay at 1. Queasy poison becomes
`max(1, floor(level / 6))` every three seconds for up to 60 seconds. Numbshroom
uses paralysis power 18 for up to 75 seconds. All five still cost two charges.
Three brief descriptions clarify Queasy's level scaling, Numb's duration and
Spinning Claw's area. Disease and Claw Storm poison remain unchanged.

Useful poison damage depends on actual ticks, resistance, target survival and
an available status slot. The paralysis experiment does not establish a
positive standalone control advantage at 95% confidence. Full measurements,
implementation verification and local installation status are in AscensionXI's
`documentation/custom/axi-256-bst-ability-review/funguar-opo-implementation.md`.

The accepted defensive/control batch adds **Crab Provoke** (one charge from
level 15), reduces Scissor Guard to one charge, and describes Uragnite magic
return and Beetle owner protection. Shell return uses actual HP lost while
surviving, capped cumulatively at half maximum HP at activation before enemy
mitigation. Rhino Guard transfers half the owner's resolved direct physical
damage within 5 yalms for 30 seconds, limited by pet HP, while retaining its
90-second self-evasion buff. Protection can kill the pet and does not erase
the combined HP cost or stack another interception after Cover.

The same refresh describes Coeurl Silence/paralysis at 120 seconds and Flytrap
20% Slow/30% base paralysis at 90 seconds, with area Sleep at 60 seconds.
These are base durations subject to resistance and immunity. Charge costs
remain unchanged except Scissor Guard and the new one-charge command.

The final refresh passes all **153** detail views and Stable protocol checks.
Semantic comparison shows only the nine approved commands changed across
16 family records in nine catalog varieties; the three Crab Provoke rows are
new. Other metadata is unchanged. All 136 existing Stable PNG hashes (134
portraits plus two shared assets) match the prior tree. Server native receipts,
useful-value limits and client delivery are documented in
`documentation/custom/axi-256-bst-ability-review/defensive-implementation.md`.
A full client exit and relaunch after launcher delivery is required for the
new native command and protection status; reloading DLAC alone is insufficient.

Source: AscensionXI PR #1618, branch `codex/axi-256-bst-ability-review`, canonical
checkout `C:\Projects\AscensionXI`. Authored descriptions are in
`client/sources/beastmaster/ready-scaling.json`. Generated Stable metadata comes
from `build-portraits.py --metadata-only`, then the existing
`tools/dlac-pack/stable_portraits.py` export used by `gen_pack.py`. Portrait bytes
are identical. The later tooltip change is ordinary authored Lua text.

Validated with AscensionXI's actual Stable protocol/render harness:
`python tools/bst_playtest/check_protocol.py --dlac C:\Projects\DLAC`.
All 152 scaling detail views, literal text, charge presentation and protocol
checks pass. The first physical refresh changed only the three approved moves'
scaling records across four catalog varieties. All costs, other metadata and
134 portrait SHA-256 hashes match the prior catalog. The next batch passed the
same protocol/render harness, with only Sprout Spin, Wild Rage and Cross Attack
scaling changed across five varieties. Its costs, other metadata and all 134
portrait hashes also match the preceding revision. Cross Attack's details
distinguish the first and second hits, and its STR summary assumes both land.
The Funguar/Opo-opo refresh also passes that harness. Its five moves produce
eight changed records across three varieties, including the three intentional
brief-description changes. All other metadata, two-charge costs and all 134
portrait hashes match the preceding revision.
Generation and checks ran
on two CPU cores at BelowNormal priority. No client was launched, controlled or
patched. Delivery requires
the updated addon package and reload; coordinate with the server buff release.
The server's gameplay changes are tested and installed only on its local shard.
The physical follow-up requires the matching server implementation before
delivery. Its local installation and validation status belongs to the server
handoff above.

Continue this paired task branch and PR. Do not merge or publish independently
of the server's damage change. Rollback restores the prior generated catalog
and shiny tooltip. The ranged repair's server handoff is
`documentation/custom/axi-256-bst-ability-review/ranged-repair.md` in AscensionXI.
