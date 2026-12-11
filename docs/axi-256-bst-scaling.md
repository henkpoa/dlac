# AXI-256: damage scaling and shiny ranged descriptions

The Stable now describes the implemented INT and STR damage growth for Death
Ray, Fireball and Tremors in generated
`servers/ascensionxi/modules/stable/catalog.lua`. The shiny tooltip in
`servers/ascensionxi/modules/stable/view.lua` also lists ranged attack and ranged
accuracy, matching the server's base-stat repair. Costs and effects are
unchanged. Tremors still describes DEX Down. No addon logic or artwork changes.

The physical follow-up updates Spinning Top and Cyclotail to fTP 4.375 at
1,000/2,000/3,000 TP, and Fluid Spread to fTP 3.125 at all three TP values.
All three remain two-charge moves. Fluid Spread retains its 1.5 attack
multiplier. These are coefficient descriptions, not guaranteed damage or a
claim that every family choice is balanced. The server's equal-charge research
and remaining coverage limits are in
`documentation/custom/axi-256-bst-ability-review/charge-value-comparison.md`.

Source: AscensionXI PR #1618, branch `codex/axi-256-bst-ability-review`, canonical
checkout `C:\Projects\AscensionXI`. Authored descriptions are in
`client/sources/beastmaster/ready-scaling.json`. Generated Stable metadata comes
from `build-portraits.py --metadata-only`, then the existing
`tools/dlac-pack/stable_portraits.py` export used by `gen_pack.py`. Portrait bytes
are identical. The later tooltip change is ordinary authored Lua text.

Validated with AscensionXI's actual Stable protocol/render harness:
`python tools/bst_playtest/check_protocol.py --dlac C:\Projects\DLAC`.
All 152 scaling detail views, literal text, charge presentation and protocol
checks pass. The physical refresh changed only the three approved moves'
scaling records across four catalog varieties. All costs, other metadata and
134 portrait SHA-256 hashes match the prior catalog. Generation and checks ran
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
