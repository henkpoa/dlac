# Red Mage blade gauge (AscensionXI)

Implemented for local playtesting. Requires the paired server changes in
AscensionXI PR #1597. It is mounted only by the AscensionXI pack. CatsEyeXI
does not load it. It draws state and nothing else: no automatic abilities,
gear changes or new combat rules. Not seen in game yet.

## What it shows

On a main Red Mage in Duelist's Focus or Duelist's Trance, two boxes:

- **The blade.** Row 1 is what the sword holds: the skillchain Skyward Edge
  gathered (a sword inside a turning ring in the chain's colours, with its
  name and level), or the element of the nuke cast on yourself (a sword on a
  glow in that element's colour). Once Chain Blade is on a gathered
  skillchain (flag 0x02), its name, the sword and an outer ring are gold:
  the next weapon skill takes a piece of it. The seconds it still waits stand on the
  right and a bar runs out with them. Row 2 is Enspell III: its name, the
  level of the chain it was made from, the time left and a bar for it.
- **In the air.** The skillchain Skyward Edge would gather now, with the
  seconds it stays gatherable. Skyward Edge cannot be used while this box is
  empty.

An empty row shows its greyed title alone. The panel is as wide as the
longest label and time it can show, measured in the font in use, so a label
never runs into its time.

Hover explains the current state and names the held nuke. Drag it to move.
`/dl gauge` toggles it on a Red Mage. `show`, `hide`, `lock`, `unlock`,
`scale 1.5`, `demo` and `status` work like the other job gauges. Position,
size and visibility are per character (`rdmgauge.lua`). Composure, no stance,
other jobs and zoning hide it. A server without the slot leaves it hidden.

## Authority and traffic

`rdmgauge/wire.lua` owns slot 5, subscribe 0xD5 and push 0xDD, in the existing
0x1E0 job gauge partition. STATE is 22 bytes: the blade's state, chain, level,
element, spell and seconds, Enspell III's element, level, seconds and total,
the chain in the air with its level and seconds, flags and a revision. The
byte layout is in the file's header. Shared vector, pinned in both repos:
`01 05 02 00 02 02 96 00 2F 00 05 03 38 01 1C 02 0A 02 15 01 02 01`.

The client reads for itself what it can see: its job and the two stance
buffs (icons 520 and 521). Everything else lives only on the server, because
the client gets buff icons and never what they hold.

One subscribe per zone while the main job is Red Mage, sent three seconds
after the zone-in. The server pushes only when something drawn changes. Every
timer is counted down here from the seconds the last STATE carried, and a
timer that reaches zero empties its part of the gauge without waiting for a
push. `/dl gauge hide` and unloading stop the requests.

## Files

| File | What |
|---|---|
| `servers/ascensionxi/modules/rdmgauge/wire.lua` | the bytes |
| `servers/ascensionxi/modules/rdmgauge/gauge.lua` | the subscription and the view, headless |
| `servers/ascensionxi/modules/rdmgauge/draw.lua` | the art, the text and the hover text |
| `servers/ascensionxi/modules/rdmgauge/demo.lua` | `/dl gauge demo`, a 40 second loop |
| `servers/ascensionxi/modules/rdmgauge/init.lua` | the Ashita glue |
| `servers/ascensionxi/modules.lua` | mounts `rdmgauge` |
| `servers/ascensionxi/transport.lua` | slot 5 is the `rdm gauge` producer |
| `servers/ascensionxi/modules/whmgauge/init.lua` | yields `/dl gauge` to a Red Mage |
| `tests/ascensionxi_rdmgauge.lua` | 321 checks |

## Checks

`lua tests/ascensionxi_rdmgauge.lua`, `lua tests/run_tests.lua` and
`lua tests/smoke_ui.lua` pass. The other job gauge suites still pass. No
check was made to fail on purpose yet.

## Owner checks in game

1. `/dl gauge demo` on a Red Mage: every state plays with no server.
2. In a Duelist stance: a skillchain fills the second box, Skyward Edge
   moves it into the first, a nuke on yourself turns it into a charge, and
   Spellblade into Enspell III with its bar.
3. The sizes, colours and text placement at your UI scale.
