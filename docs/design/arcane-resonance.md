# Arcane Resonance

On AscensionXI, make a **Default** trigger with **Arcane Resonance** and pick
a max MP set. Keep a normal Default set covering the same slots to change
back. A mode or slot lock can still win, and a cast or pet action can occupy
the whole window. Try it with some MP missing. Once you take the set off,
your current MP can only go as high as your usual maximum.

```lua
Default = {
    { when = { status = 'Engaged' }, set = 'TP' },
    { when = { arcaneResonance = true }, set = 'MaxMP' },
}
```

The AscensionXI pack mounts `servers/ascensionxi/modules/resonance/init.lua`.
It asks the active engine whether the loaded Default rules use this flag,
including alternatives and cases. A rule with other conditions still opts in
even if those conditions sometimes block the gear. Other packs provide no
service, hide the picker and never match. The packet listener only sets a
deadline. The normal outgoing Default pass resolves all gear, priority and
locks. A rule implies no automatic restoration for otherwise unmanaged slots.

The server contract is in AscensionXI's `documentation/custom/arcane-resonance-dlac.md`.
Job gauge slot 6 uses 0x1E0, op 0xD6 for the usual subscribe or stop request
and a status-only reply. A 60-second lease renews after 30 seconds. Only the
server sends 0xDE, sequence zero, protocol 1, earned percent and little-endian
milliseconds until payment. Overlapping cues keep the latest deadline plus
one server tick. Zone-out clears it. An old server can reject this slot and
the client stays quiet until the next zone.

Run `lua tests/ascensionxi_resonance.lua`, `lua tests/smoke_ui.lua` and
`lua tests/run_tests.lua` from the root. The first injects packets and
captures the actual Default plan at the equip boundary. Confirm timing in
game with a caster and an ally, then remove the rule and check that recovery
returns to its usual timing. No in-game result is claimed here.
