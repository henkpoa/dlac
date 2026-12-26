# AscensionXI Bard

## Listener jobs

The expanded lyre shows the main job beside each listener, including Trusts.
Hover an icon for the abbreviation. The editor reads active party slots 0–17
and matches server IDs each frame. This keeps jobs with the right names after
alliance sorting, roster moves and job changes. Unknown jobs show a question
mark until the client receives them. The server still chooses template rules.

The optional art comes from the installed XIUI FFXI theme through
`ui/filetex.lua` and the existing texture cache. XIUI can be unloaded.
Missing files fall back to the three-letter job. No images are bundled.
The demo uses sample jobs so it stays independent of the current party.

Run `lua tests/ascensionxi_brdsongs.lua`, `lua tests/itemicons.lua` and
`lua tests/iconcache.lua`. With a BRD main, summon Kupipi and Curilla and
open the lyre. Expect BRD, WHM and PLD. Check `/dl gauge demo alliance`
for all three parties and `/dl gauge demo off` to return. Tickets client checks
covered live party icons, a missing theme and the 18-listener demo. The private
test copy started expanded. The normal lyre still opens on click.

## December 25 song templates

DLAC 2026.12.25b pairs with the [server ticket batch](https://github.com/henkpoa/AscensionXI/pull/1816). Release the server first or together and reload DLAC. Only the AscensionXI pack changes behavior.

Click the lyre, select New, enter a name and choose up to three song families. All jobs is optional. Set exceptions under a job or stance and save. Matching uses the listener's active main-job stance, then their job, then All jobs. Unmatched listeners keep their picks. Apply All offers All rows and Empty rows only. A partial row counts as filled. Apply beside a listener replaces your picks for that person. The template affects your column, respects shared reservations and never casts. Support covers the alliance. All for One only reaches the party. The third choice needs Support and at least three eligible Bards. Selecting a different template or changing stance alone never reapplies it.

- In `servers/ascensionxi/modules/brdsongs`, `templates.lua` validates and saves the selected index and named rules with safewrite in the character's `brdtemplates.lua`. The client reloads the file on a character change. The popup edits a copy. `templateview.lua` and `editor.lua` draw the toolbar, dialog and listener buttons. The lyre occupies the first 50 scaled pixels. Leave a six-pixel gap before the dropdown. The recording demos stay independent.
- `wire.lua` sends one 0xD4 command 10 through the existing queue after a shared plan and power frame. The first eight payload bytes are version 2, command, scope (0 all, 1 empty, 2 individual), count and little-endian listener ID (zero for groups). Each four-byte rule is a key and three family IDs. Zero key means all jobs. Other keys are four times the main job plus stance index. Keep this table aligned with AscensionXI `modules/custom/lua/bard_support.lua`. The server matches live stances, checks roster, slots and reservations and returns 0x46, changed, matched and zero. Only normal authoritative pushes update the planner. On an older server the template request is refused and manual editing remains available.
- Run `lua tests/ascensionxi_bard_templates.lua`, `lua tests/ascensionxi_brdsongs.lua` and the existing verification below. On local Tickets the client used a BRD75, Kupipi and Curilla. A single Apply targeted the Bard. Empty rows only preserved Minne in slot one with no second pick. Kupipi got two Ballads and Curilla got Minuet and Madrigal. All rows matched two Minuets in All for One. Reloading preserved both local templates. An 18-member server test covers shared positions. The local client test used scripted button input with the new module files over the private 2026.12.25a loader. The shipped code contains no test controls. Rolling back leaves the separate template file unused. No catalog changes.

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

From 2026.12.22a, when two or more Bards are present, each name heads
two slots per listener. Edit any singer's picks.
The picks are saved on that singer for player listeners. Use the arrows
to see more Bards. All for One only accepts listeners in that singer's
party. Switching back to Support reveals the saved alliance picks.
Always overwrite, melodies, stance and pull focus remain personal.

In 2026.12.22c the dot and fraction beside each Support singer count
filled picks, including edits in the queue. Each song on each listener
uses one of 18 slots. Green means full power, yellow means 75–99%,
orange means 50–74% and red means below 50%. Hover over a name for the projected power,
slots to move, possible All for One matches and the server's live
cost and weakest effect. Picks name families. Only actual casts can
establish identical tiers, stats, elements and strength.

All for One shows its current momentum multiplier. In a mixed alliance
each living All for One singer gives six slots split equally among
living Support Bards in the same zone and battle. One donor and two
Supports give 21 slots each. Switch stance to see the budget change.
At three or more eligible main Bards, each Support gains a third
editable slot for every listener. All for One stays at two. When the
group shrinks the server trims excess songs and saves the third pick.
Recast it when it reappears. Two All for One Bards in different parties
let one Support cover those 12 with one each and the other six with
three each, using all 30 slots.

From 2026.12.22d a small amber **!** beside a listener appears only
when the third Support slot is available and the plan falls short of
three songs. Hover to see how many songs are planned. The count includes
eligible singers on every page and pending edits. Two Minuets from one
singer can mean two tiers. One Minuet from each of two singers counts
once because they could sing the same tier. Check actual casts if the
Bards coordinate different tiers, stats or elements across columns.

In 2026.12.22g, party headings list local singers and their stances.
Follow each singer's colour from the name to the dropdown arrows and
reserved songs. A gold underline marks you. The dots still show power.
Colours follow the server's ordered singer list across clients, pages
and stance changes. A change in the list can reassign colours. Match
only active native party rows. Inactive slots can retain an old ID.

When Support gets the third pick, the three positions on each listener
are shared. Aria choosing Minuet in the first two positions leaves
position three for Lyra. A reserved song appears as coloured text in
the other columns, even across pages. Hover to find its singer. Set it
to None in that singer's column to free the position. All for One only
uses positions one and two within the singer's party. Existing overlaps
have a gold dot and stay editable. Clear one of the overlapping choices.
One or two Bards and groups without Support keep independent pairs.
If another editor takes a position or eligibility changes, status 2
on command 8 drops that rejected edit. Repeat the current subscription
through the send gate ahead of unrelated edits. The normal five-second
error delay used to hold those edits too.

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
covers Minstrel's Round and Swan Song. Reprise and Fermata are instant
job abilities with their own sound. Use default removes an override. Check the star
disappears and the next cast follows the default, including after zoning.

## Recording the planner

On Bard main, run `/dl gauge demo alliance` for a full group without
inviting anyone. Drag the demo by a blank area. It has its own position.
Press Scroll Lock to hide the game HUD and record the window. Ashita's
`/screenshot` skips the planner. Type `/dl gauge demo off` to return.

| After `/dl gauge demo` | What opens |
|---|---|
| `party` | Six listeners, two Support Bards and two picks per singer |
| `alliance` | Two Supports at 21/21, one All for One on page two, three songs per person |
| `gap` | One warning. Give Aria March in Lyra's third slot to clear it |
| `power` | Aria at 28/21 and 75% power. Hover the heading to see why |
| `afo` | Two All for One Bards in different parties and one Support at 30/30 |
| `loop` | A 12-second repeat. Aria lacks March, takes it at 22/21, clears it and Lyra supplies it at 21/21 |

Any edit stops the loop. Repeat the command to reset the scene. The
unnamed demo still toggles the small gauge and hides with the HUD.
Zoning and changing jobs leave the demo. Edits to songs, overwrite and
melodies stay in memory and disappear when you leave or restart a scene.
The demo has no active casts. Your real party keeps playing normally.

## Maintenance

Only servers/ascensionxi/modules.lua mounts brdsongs. The pack provides
mainMP for main Bard after a valid detail snapshot. gear/nativemp.lua
keeps ordinary grades when a pack supplies no override. The editor,
mini meter, request queue and codec live under modules/brdsongs.
In 2026.12.22e init.lua passes demo.lua's private roster and edit
callbacks to the normal editor. Only the real client handles packets.
The two have separate ImGui window IDs. Keep this separation when
adding editor controls.
Group the display rows using the native party roster by server ID and
the low two bits of GetMemberFlagMask. Demo rows supply their own
party numbers. The wire order is unchanged. Hide headings until
the roster and the server's All for One eligibility agree. Evaluate
reservations against all eligible picks, including queued edits.
For the warning, editor.lua takes the largest pick count per family
from one singer. Keep families.lua variants in sync with level 75
spells and the server's bard_support.identity, capped at three.

Transport slot 4 owns 0xD4 requests and replies and 0xDC pushes on
0x1E0. See the server's bard_wire.lua and bard_party.lua. Roster version
2 carries a revision, two song assignments per listener, the overwrite
mask and strength rows. Detail tag 0x42 version 1 carries a separate
revision, availability, performance, beat or timer, focus, eight u16
recasts and two count/name pairs. Command 5 selects focus.

Subscribe with command 9. Status 2 retries 7 for plans only, then 0
for older servers. The existing roster supplies names. Match its ordered IDs
against the separate 0x44 version 1 plan before drawing any shared picks.
After a u16 revision and u8 count each row has a u32 ID and a role byte
(0 listener, 1 Support, 2 All for One, add 2 for self). In row order
each singer has a 10-bit pair for every listener, low slot first, packed
least significant bits first. Codes are 0 empty, family ID minus 194,
or 31 in both slots for an unavailable pair. Command 8 carries listener
and singer IDs (u32), slot (1, 2 or 3) and family ID (u8, zero clears).
It returns the updated 0x44 plan for the first two slots or 0x45 for
the third. Newer edits to the same slot win.

Command 9 also enables 0x45 v2 pushes with their own u16 revision,
base limit, listener count and total donated slots (one byte each).
Each nine-byte singer record has a u32 ID, flags (1 All for One,
2 Always overwrite set), momentum power percent, weakest live effect
percent (255 when silent), then live cost in hundredths as u16.
Other listeners have only ID and flag 4. With at least three singers,
append one family byte per listener for each Support in roster order,
singer first. Max 493 bytes before padding.
Only draw when IDs and stances match the plan. Divide the pool by
the number of Supports before rounding any displayed numbers.

Command 6 reads row zero or sets one row. Send 24 in the second field.
Match wire.songbook to bard_melodies.lua in order. The reply tag is
0x43, version 1, count 24 and one byte per choice plus alignment.
Keep 0 for inheritance, 7 for original, 1 for horn and 6 for flute.
Reject retired 2 through 5. The paired server treats stale saves as
unset. Roll back the helper, server and packs together.

In 2026.12.22h the eight custom Bard abilities and four Interlude spells
come from build_abilities and build_spells in AscensionXI
tools/dlac-pack/gen_pack.py at 277539291019. Reprise (35) and Fermata
(45) require Bard main. Use the ability picker for both. Replace any old
spell bindings. Their recast slots and the songbook wire format stay the
same. Keep the hand-maintained module list when refreshing the pack.

## Verification

Run lua tests/ascensionxi_bard_actions.lua and lua tests/ascensionxi_brdsongs.lua
from the repository root. Also run lua tests/pack_lint.lua ascensionxi,
lua tests/server_pack_isolation.lua, lua tests/run_tests.lua and
lua tests/smoke_ui.lua. Run python tests/cexi_release_test.py after
committing because it builds HEAD.

On December 22 two silent Local clients on a private shard showed
the same named pairs, separate stances and picks edited in both
directions through the real request queue. Leaving hid the second
pair and rejoining restored both. To repeat, party two main Bards,
open both lyres and pick March under the other singer. Check it
appears on both. Toggle All for One and check the heading updates.
The live test used a temporary command for opening and queuing picks.
The Lua UI test drives the selectors, paging and blocked alliance cells.
The power test used two real singers and six queued edits. Matching
Minuet IV casts cost the Support zero behind All for One. Minuet III
on the same pair cost two. A private hover trigger and 16 simulated
rows checked the warning colours and explanations in the game client.
The listener warning was tested in the Lua editor suite. To check it
in game, group three Bards, set two to All for One and give a listener
two Minuets from Support. Hover the **!** for 2/3. Add Madrigal on
another page and check the warning clears. Remove it, then switch the
last Support to All for One and check all warnings disappear.

The party and alliance presets rendered in a separate Local client
at 1920×1080. The regular screen capture showed the two Support
columns at 12/18 and 21/21 respectively. The Lua tests cover the
other scenes, the loop clock, queued real edits, Scroll Lock and exit.
The 18-person demo also showed all three party headings, mint Aria,
lavender Lyra and gold Cadence with mirrored picks.

A separate private Local run used six muted clients. Start with three
level 75 main Bards in one party. From one client set Minuet, Madrigal
and March for a second singer on themselves. Cast Valor Minuet IV,
Blade Madrigal and Victory March. All three effects coexisted. Losing
the third Bard removed March. Form three parties of two, each led by
one of the Bards, then join them in an alliance. All three planners
restored the third pick and agreed on the headings despite different
local member orders. With one party leader in All for One both Supports
had 21 slots. With two, the remaining Support had 30. A third-position
March reached five selected players across the three parties. Both
All for One casts stayed local. A deliberately stale claim followed
by an unrelated pick refreshed and finished within the 1.4 second check.
Private commands opened the panel and drove the real queue. The selector
callbacks were tested in Lua. The full 18-player case used simulation.

After updating the client packs, restart the game fully. Check both
instruments, interruption, a nearby listener, both sustained songs,
the stance meter and switching away from Bard.
