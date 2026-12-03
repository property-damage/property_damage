# DR-080: In Two Lanes, Each Leaf of a Step Is a Point of the Schedule

**Status:** Accepted. Amends DR-078: the decision that a lane step with leaves runs as one unit is replaced. Amended by DR-087: every lane leaf is compared with its prediction in the order the lane leaves run, so the last sentence of decision 6 no longer holds.
**Date:** 2026-12-02

## Context

A plan of `PropertyDamage.Next` may have two lanes after its prefix. Their
steps run in one process on a schedule that generation draws into the
journal: each lane-1 step draws one integer per point, a point being its
call to `execute/3` or the call to a continuation after a yield, and a
lane-1 point runs once lane 2 has no point left before that position.

DR-078 sent each leaf of a step with alternatives as its own call, but ran
a lane step with leaves as one unit: all its leaves at its first point,
with no point of the other lane between them and no `:yields` bound inside
it. A lane step of a model with alternatives is usually several commands,
such as an authorization and its capture, and the faults two lanes exist
to find sit between such commands. A payment service that refuses a
capture unless its authorization is the latest one minted fails only when
the other lane authorizes between a step's authorization and its capture.
Running the step as one unit never lets that happen, so no plan found it.

Scheduling each leaf needs answers the schedule of whole steps did not
give: what a position names when the lane-2 step has several leaves, where
the draws live in the journal, what happens to the journals and digests of
models without alternatives, how the shrinker keeps a position when it
removes the step that carried it, and how a yield inside a leaf counts.

## Decision

1. **Every leaf is a point, and so is every yield.** With two lanes, each
   lane runs the leaves of its steps in order, a step without leaves being
   its one leaf. A leaf has up to `yields + 1` points: its call to
   `execute/3`, then one per yield. The leaves of one lane keep their
   order, and so do the points of one leaf. The prefix and a one-lane plan
   run as before.
2. **A position has two parts.** Each point of a lane-1 leaf has a position
   `{i, o}`. `i`, from 0 to `lane_steps`, names lane-2 slot `i + 1`, and
   `lane_steps` means after lane 2's last point. `o` is the offset among
   the points of the lane-2 step in that slot: point `j` (from 1) of its
   leaf `k` (from 0) sits at `k * (yields + 1) + (j - 1)`. `o` is 0 for an
   empty slot and after lane 2. A lane-1 point runs once lane 2 has no
   point left before its position, pairs compared slot first, so every
   position `{0, 0}` runs lane 1 to its end first.
3. **The kind of schedule is chosen by model.** A model with at least one
   spec that has alternatives draws the schedule of leaves. A model without
   alternatives keeps the schedule of whole steps: the same keys, ranges,
   integers in `Plan.schedule`, execution, journal bytes and shrink, run
   for run. Execution reads such an integer `v` as the position
   `{div(v, yields + 1), rem(v, yields + 1)}`, so one interleaving serves
   both kinds.
4. **The draws hang on the step and are numbered by point.** Drawn last,
   after both lanes and only when each holds a step: for each lane-1 step
   in slot order and each point `n` of its leaves, numbered from 1 in run
   order (leaf `k`, point `j`: `n = k * (yields + 1) + j`), first
   `{{1, slot}, :schedule, {n, 0}}` from `0..lane_steps`, then
   `{{1, slot}, :schedule, {n, 1}}` from the offsets of the lane-2 step in
   slot `i + 1`, or `0..0`. `Plan.schedule` maps `{1, slot}` to one `{i, o}`
   per point, in run order.
5. **`:yields` bounds each leaf.** In both lanes each leaf may yield at
   most `yields` times; one more yield fails its step with the existing
   `ArgumentError`, whose text is unchanged. A step whose leaves each stay
   within the bound may yield more often in all. For a step without
   alternatives, one leaf, the bound is per step as before.
6. **Folds, checks and failures stay per leaf.** A leaf's events fold and
   the checks run when it completes; a failure names the leaf's step; a
   step the other lane left open is dropped at a failure. Nothing inside
   the lanes is compared under `compare_events:`, as DR-078 decided.
7. **The hand-over edit.** A new shrinker pass, after the removal of a step
   with its dependents and before the lift, and under the same rule as
   those passes (only after a round that adopted nothing; the first
   adoption starts the rounds again). For each lane-1 step `a` and the
   next lane-1 step `b` of the plan, when `b`'s first point sits earlier
   than `a`'s latest position (the largest over `a`'s points), the
   candidate empties `a`'s slot and copies the two entries of `a`'s point
   at that position to `b`'s first point. A schedule of whole steps gets no
   candidate. The lift leaves schedule entries as they are.
8. **No journal version bump.** The binary's encoding is unchanged and
   loads in format version 3. Rebuilding a plan of a model with
   alternatives from a two-lane journal that holds a schedule entry of a
   whole step, `{{1, slot}, :schedule, integer}`, raises `ArgumentError`
   in `plan/3` and `replay/2`, naming the entry and asking for the plan to
   be built again from its seed.

## Rationale

- **Why positions count slots and points.** Counting lane-2 slots rather
  than lane-2 steps keeps a position meaning the same place when the
  shrinker removes another lane-2 step: slot numbers do not shift, so a
  lane-1 position stays inside the lane-2 step it named. Counting the
  offset by point rather than by leaf lets a lane-1 point sit between a
  lane-2 leaf's yield and its resumption.
- **Why the kind is chosen by model.** In a model without alternatives
  every lane step is one leaf with `yields + 1` points, so the integer it
  already draws is the two-part position written flat. Keeping that form
  keeps its journals' bytes, its pinned digests and the numbers of
  existing lane runs. Choosing by model rather than by plan means no edit
  of a journal can switch the kind during a shrink.
- **Why the entries hang on the step key, numbered by point.** A leaf's key
  changes when the shrinker lowers a node's pick to `parent()` or lifts a
  child. Entries under a leaf key would then be lost, the positions redrawn
  from key seeds, and the interleaving the failure needs gone. Entries
  under the step key, numbered by point, survive both edits: the leaves
  before a removed leaf keep their positions, later ones take positions by
  number, and generation drops the entries past the new count.
- **Why the hand-over.** A lane-1 point whose position is earlier than the
  point before it runs right after that point, so a step can run inside a
  lane-2 step only because the lane-1 step before it carries a later
  position. An absolute position loses that delay when the step that
  carried it goes: removing `a` alone moves `b` earlier, and the failure
  can vanish. Handing `a`'s latest position to `b`'s first point keeps `b`
  where it ran; `b`'s later points run no earlier than the one before
  them, so the first point is enough. Copying `a`'s entries keeps the range
  and the engine each value was drawn with, and the lane-2 step it names is
  unchanged.
- **Why no version bump.** A new version for every journal would change
  the bytes of journals whose meaning did not change, one-lane journals and
  models without alternatives included. Only two-lane journals of models
  with alternatives hold entries whose meaning changed, and refusing those
  at rebuild names the problem instead of replaying another interleaving
  silently.

## Alternatives

- **Draw the entries under each leaf's key.** Rejected: see the rationale;
  a pick lowered to `parent()` changes the leaf key, so the failure's
  interleaving is lost during the shrink.
- **Count the first part by lane-2 step.** Rejected: removing an earlier
  lane-2 step shifts every later number, so a lane-1 position that sat
  inside the last lane-2 step names a place after lane 2 and the shrink
  cannot remove the earlier step.
- **A schedule of leaves for every model.** Rejected: it would change the
  journal bytes, the digests and the run numbers of models whose
  interleavings it cannot make finer.
- **Format version 4 for all journals.** Rejected: see the rationale on
  the version.
- **Hand a lane-2 step's position on.** Not built: lane-1 positions count
  lane-2 slots, so removing a lane-2 step moves no other lane-2 step.

## Consequences

- A fault that needs the other lane between two commands of one step, or
  between a yield and its resumption, can be found and shrunk to one step
  per lane.
- Models without alternatives keep their schedules, journal bytes and
  shrink runs.
- A two-lane journal saved from a model with alternatives before this
  record no longer rebuilds; its plan must be built again from its seed.
- The shrinker's passes after the removal of dependents are renumbered:
  the hand-over, the lift, then pairs.
- Offsets of lane-1 points into a lane-2 step whose leaves a lift changed
  are not remapped; generation fits them to the new range.
