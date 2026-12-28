# Gear Planner imports and scoring in 2026.12.27c

## AscensionXI

On the website, choose a job, name your set, fill in some slots and choose
**Copy for DLAC**. In the addon choose **Sets → Manage... → Import from
Gear Planner...**, paste, and choose **Preview**. Check the destination job,
the set name, each slot and any warnings. Confirm once.

- A new name creates a Dynamic Set. Reusing a name replaces only the slots
  you include. Existing candidates in those slots are replaced. Empty slots
  in the plan leave the set alone. If the set is open with unsaved edits,
  commit or discard them before importing.
- Main, Sub and Range start unchecked. Ammo imports independently.
  Missing gear has a Wishlist link, even when you leave a weapon out.
  Check **Wishlist** to see whether a piece made it into the set.
- Two copies of the same non-Rare ring or earring need two items. Picking up
  the first leaves the Wishlist entry outstanding. The second triggers the
  arrival notice. Two copies of a Rare item cannot be imported.
  When you replace one slot, DLAC counts a single fixed item in the other
  slot. It leaves conditional choices and lists of alternatives alone.
  Splitting a pair updates this set's quantity without a pickup notice.
  Other sets can still require two copies.
- If you just picked up a piece, Confirm finishes the pending automatic
  gear scan before loading your set. With auto-sync disabled, use
  **/dl sync** to index new gear.
- Weights from the plan replace this set's points and switch it to Points.
  An empty weight list keeps the previous weights and mode. Weapon damage
  and delay can share a single key across slots. Where values differ the
  weight with the largest magnitude wins. Haste can round per item.
  Check the preview for approximations.
- A plan can target another job. Your active job stays selected. Reload
  DLAC after updating the addon, then reopen the preview if you move gear
  or edit your files before confirming. You can paste a new copy later.
  There is no ongoing sync.

## Scoring update for all servers

**Review saved weights.** The scoring rule now follows the stored value's
direction in Equipped, including pet versions. A positive point weight
favors a *lower* value for the following stats. Previously it scored them
in the opposite direction. DLAC leaves your saved numbers in place.

| Family | Keys |
| --- | --- |
| Damage taken | `RDT`, `BDT`, `PDTII`, `MDTII` |
| Delay and TP | `Delay`, `DelayPct`, `RangedDelayPct`, `WaltzDelay`, `StepTPConsumed` |
| Recast | `ElementalMagicRecast`, `BlueMagicRecast` |
| Casting | `BlackMagicCast`, `WhiteMagicCast`, `DarkMagicCast`, `GrimoireCastTime` |

For example, `RDT -5` now earns five points at a weight of `+1`. If
you used `−1` to reward that reduction, change the weight to `+1`.
Changes apply to scoring and capped optimization. The item bonuses in the
game stay the same.

The following seven stats already store the *amount saved* as a positive
number. Equipped now shows higher as better for `CureCastTime`,
`SongCastTime`, `BloodPactDelay`, `BloodPactDelayII`,
`PerpetuationCost`, `SpiritCastReduction` and `WhiteMagicCost`.
Leave positive weights on these to favor a larger reduction.
