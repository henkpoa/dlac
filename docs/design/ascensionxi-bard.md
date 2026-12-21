# AscensionXI Bard

DLAC 2026.12.21a adds the Bard lyre to the AscensionXI pack. Pair it
with the AscensionXI server and both client packs described under
"Melody selection and nearby listeners" in documentation/custom/bard-party.md.
The game client plays the music. No recordings are part of DLAC.

## Using it

On Bard main, drag the lyre to move it or click to expand. Use /dl bard
to hide or restore it. Pick two song families per listener, choose which
families always overwrite and click a remembered monster name to focus
Piper's Call. Click it again to return to the nearest match. The editor
never casts or pulls. Use the game menus or macros for those actions.

In 2026.12.21b select **Settings → Gauges → BRD → Compact** or type
`/dl gauge compact`. The 60–300% size slider changes the floating bar only.
Click to edit songs at the usual size. Collapse to return to the selected
layout. Use `/dl gauge standard` to restore the full bar. Preferences
live in the character's `brdgauge.lua`. ImGui still remembers the position.

![Standard and Compact Bard displays at 100%](../img/axi-bard-gauge.png)

Offline preview from the Lua draw calls with a simulated game font.

Click the gold note. Original instrument is the default. Choose Une vie
à t'aimer on horn or flute for all instrument casts or override one
family. Battle Hymn and Symphony of Life have individual rows. Interludes
covers the other four. Use default removes an override. Check the star
disappears and the next cast follows the default, including after zoning.

## Maintenance

Only servers/ascensionxi/modules.lua mounts brdsongs. The pack provides
mainMP for main Bard after a valid detail snapshot. gear/nativemp.lua
keeps ordinary grades when a pack supplies no override. The editor,
mini meter, request queue and codec live under modules/brdsongs.

Transport slot 4 owns 0xD4 requests and replies and 0xDC pushes on
0x1E0. See the server's bard_wire.lua and bard_party.lua. Roster version
2 carries a revision, two song assignments per listener, the overwrite
mask and strength rows. Detail tag 0x42 version 1 carries a separate
revision, availability, performance, beat or timer, focus, eight u16
recasts and two count/name pairs. Command 5 selects focus.

Command 6 reads row zero or sets one row. Send 24 in the second field.
Match wire.songbook to bard_melodies.lua in order. The reply tag is
0x43, version 1, count 24 and one byte per choice plus alignment.
Keep 0 for inheritance, 7 for original, 1 for horn and 6 for flute.
Reject retired 2 through 5. The paired server treats stale saves as
unset. Roll back the helper, server and packs together.

The six Bard abilities and six Interludes come from build_abilities
and build_spells in AscensionXI tools/dlac-pack/gen_pack.py at
978c3995746. This change takes only Bard rows and the matching counts.
Keep the hand-maintained module list when refreshing the pack.

## Verification

Run lua tests/ascensionxi_bard_actions.lua and lua tests/ascensionxi_brdsongs.lua
from the repository root. Also run lua tests/pack_lint.lua ascensionxi,
lua tests/server_pack_isolation.lua, lua tests/run_tests.lua and
lua tests/smoke_ui.lua. Run python tests/cexi_release_test.py after
committing because it builds HEAD. No live client acceptance yet.
After updating the client packs, restart the game fully. Check both
instruments, interruption, a nearby listener, both sustained songs,
the stance meter and switching away from Bard.
