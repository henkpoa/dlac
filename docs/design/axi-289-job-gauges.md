# Compact job gauges on AscensionXI

[AXI-289](https://discord.com/channels/1542169498277126204/1577600485852975125) asks for smaller optional displays, especially for Beastmaster. In **DLAC → Settings → Gauges**, each row controls one floating window on the current character. Set **Compact** and choose a size from 60% to 300%. **Reset** returns that job to Standard at 100% and keeps its visibility, lock and position. Existing settings start in Standard at their saved size.

![Standard and Compact job gauges](../img/axi-289-job-gauges.png)

Offline comparison using the Lua draw lists with sample data, simulated font metrics and a canvas renderer. The client font can change text spacing. Each row represents the same state across all three columns.

| Job | Compact display |
| --- | --- |
| BST | Three amber orbs. The ring around the next orb fills as its charge recovers. At 100% the panel is 58 × 22 pixels. The Stable still shows paws and move costs. |
| PLD | The stance colors the points and progress bar. Guard shows Palisade in the ring. Fury shows a red orb. A blue underline marks MP overflow. |
| WHM | Flower sizes show tiers. The cross shows Divine Seal, the sun or moon shows Banish, and gold dots show the boost tier. |
| RNG | A moving gold highlight while aiming, green recovery with seconds remaining and OK when ready. |
| RDM | Blade, Enspell and gatherable skillchain from top to bottom. Gold marks Chain Blade. Below 85%, longer names shorten. Hover for full names. |
| BRD | Click the small lyre for the full song editor. Support keeps the performance and Symphony beat. All for One shows Momentum, the gold reserve beyond 100 and active spender timers. Both layouts share `modules/brdsongs/mini.lua`. |

## Maintenance and checks

The AXI pack provides the optional `jobGauges` settings tab through `servers/ascensionxi/gauges.lua`. The tab, `/dl gauge compact`, `/dl gauge standard` and `/dl gauge scale 0.8` share existing character files. The slider changes the live value while dragging and saves on release. The other packs have no provider. Dancer Status and Divine Elements use separate windows.

`servers/ascensionxi/compact.lua` takes each module's already-computed view. It never requests data or drives abilities. Standard remains in each job's existing draw code. The hover text comes from the same functions in both layouts.

Run `lua tests/ascensionxi_compact_gauges.lua` from the DLAC root alongside the job gauge, Stable, pack lint, engine and UI smoke suites. In a client, try both layouts with `/dl gauge demo` on each supported job, then repeat the command to leave demo mode. Drag and lock the gauge, reload DLAC and confirm the layout, size and position. Check both stances for PLD and WHM, and verify that the Stable move-cost highlights still align. Live client review is pending.
