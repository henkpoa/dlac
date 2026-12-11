# AXI-256: magic scaling and shiny ranged descriptions

The Stable now describes the implemented INT and STR damage growth for Death
Ray, Fireball and Tremors in generated
`servers/ascensionxi/modules/stable/catalog.lua`. The shiny tooltip in
`servers/ascensionxi/modules/stable/view.lua` also lists ranged attack and ranged
accuracy, matching the server's base-stat repair. Costs and effects are
unchanged. Tremors still describes DEX Down. No addon logic or artwork changes.

Source: AscensionXI PR #1618, branch `codex/axi-256-bst-ability-review`, canonical
checkout `C:\Projects\AscensionXI`. Authored descriptions are in
`client/sources/beastmaster/ready-scaling.json`. Generated Stable metadata comes
from `build-portraits.py --metadata-only`, then the existing
`tools/dlac-pack/stable_portraits.py` export used by `gen_pack.py`. Portrait bytes
are identical. The later tooltip change is ordinary authored Lua text.

Validated with AscensionXI's actual Stable protocol/render harness:
`python tools/bst_playtest/check_protocol.py --dlac C:\Projects\DLAC`.
All 152 scaling detail views, literal text, charge presentation and protocol
checks pass. No client was launched, controlled or patched. Delivery requires
the updated addon package and reload; coordinate with the server buff release.
The server's gameplay changes are tested and installed only on its local shard.

Continue this paired task branch and PR. Do not merge or publish independently
of the server's damage change. Rollback restores the prior generated catalog
and shiny tooltip. The ranged repair's server handoff is
`documentation/custom/axi-256-bst-ability-review/ranged-repair.md` in AscensionXI.
