# DR-079: The Shrinker Lifts a Child of an Expanded Step, and Classes a Difference of Events by Its Kind

**Status:** Accepted. Amends DR-078: the consequence on how the shrinker classes a difference of events is replaced.
**Date:** 2026-12-01

## Context

DR-077 made a step with alternatives a tree: the step picks an alternative,
each entry of a sequence is a node of its own, and the nodes that run their
command as it is are the step's leaves. DR-078 sends each leaf and lets a
run compare each leaf's predicted events with its real ones.

The shrinker of `PropertyDamage.Next` edits a failing plan's journal and
rebuilds each candidate by generation. Before this record it knew steps
and drawn values, not trees, and that left three gaps.

1. **A deep tree stays deep.** A pick of an alternative is a member draw,
   so the existing member lowering moves it toward the first alternative.
   That edit replaces the alternative at one node; it cannot shorten a
   tree whose failure needs a child's subtree but not the node above it.
   For a refund split in two at any depth, a third refund of one payment
   can first fail on a split several levels deep, while the smallest plan
   needs two. Lowering the outer pick drops the inner splits with it, and
   lowering the inner values keeps every level.
2. **A difference of events is classed by its whole reason.** DR-078 left
   the shrinker comparing `{:events_differ, leaf_key, predicted, real}` as
   one term. A smaller plan almost always has other leaf keys and other
   values in its events, so a candidate that shows the same fault was
   refused. A payment service that captures a repeated capture again
   shrank to its smallest plan in only a few seeds.
3. **Dependents through leaves.** The removal of a step with its
   dependents looked for a placeholder of the step in a later step's drawn
   command. A placeholder minted by a leaf is keyed by the leaf, below the
   step, and a later step can hold it in a leaf's command, so such a pair
   was never removed together.

## Decision

1. **Picks lower toward the first alternative, with no new edit.** The pick
   of an alternative stays a member draw under `{node, :path}`; the
   existing member lowering moves it toward the first offered alternative.
2. **The leaves of a step belong to it.** Every removal edit works on
   steps: emptying a step's pick removes all its leaves, and no edit removes
   one leaf from a sequence. "The same step or an earlier one" compares step
   keys, so a failure that moves to another leaf of the same step is at the
   same step.
3. **Dependents include leaves.** A later step depends on a step when its
   drawn command, or the command of one of its leaves, holds a placeholder
   minted by the step or by any node below it. The pass keeps its place and
   order.
4. **The lift edit.** A new pass replaces an expanded node (the step, or an
   entry below it, with a leaf of the step below it) by one of its children
   (the nodes one level down). The candidate journal drops the entries of
   every node below the node and the node's own path entries (its pick and
   its shared values), then adds back each entry of the child or a node
   below it with the child's key replaced by the node's. A moved entry wins
   over the node's own entry of the same key; the node's other command and
   assigns entries stay; every entry outside the node's subtree is
   unchanged. Nodes and children are read from the step's leaves, so a
   child that draws nothing still counts; lifting it leaves the node with
   no path entry, and generation draws one from the key's seed.
5. **When the lift runs.** Only after a round in which block removal, value
   lowering and the removal of dependents adopted nothing, and before the
   pass of pairs. Candidates go in the order of the plan: step order, a
   node before the nodes below it, then by position, and each node's
   children by position. The first adopted starts the rounds again.
6. **A lift is kept only when the plan gets smaller.** A lift candidate is
   tried only when its rebuilt plan has fewer nodes than the plan held,
   counting each step and each entry below a step that is a leaf or lies
   above one. A candidate that fails this test costs no run.
7. **A difference of events is classed by its kind.** The class of
   `{:events_differ, leaf_key, predicted, real}` is `{:events_differ, kind}`:
   `:count` when the lengths differ, else `:module` when the module of some
   event differs at its position (a value that is not a struct counts as
   itself), else `:fields`, in the order the comparison checks. Every other
   class is unchanged.
8. **No new option and no new message.** The edits need no switch, the
   failure text is unchanged, and the run budget counts lift candidates
   like any other.

## Rationale

- **Why the lift.** A failure that needs a child's subtree, but not the
  levels above it, has no path through value edits: every pick lowering
  either keeps all levels or drops the child with its parent. Moving the
  child's entries up one level keeps the draws the failure needs and
  removes one level. The edit only moves journal entries, so it is the
  same on every engine, a StreamData source entry included.
- **Why only when the plan gets smaller.** The lift drops the node's draws,
  and generation redraws from their key seeds the ones the child does not
  supply. A lift can therefore rebuild a plan of the same size that still
  fails, with a redrawn value higher than the lowered one. Adopting it lets
  the next round lower that value again and the lift apply again, a cycle
  that runs until the budget ends it. An edit that does not make the plan
  smaller is not a shrink.
- **Why fit a nested pick rather than withdraw the step.** Lowering a value
  can close the `when:` of the alternative picked at a nested node. The
  engine then fits the stored pick to an offered alternative, and the step
  stays. Withdrawing the whole step instead would make lowering an expanded
  step's values remove the step, so values the failure needs could not be
  lowered without losing the failure; removing steps belongs to the
  shrinker's own removal edits.
- **Why classes by kind.** The kind of difference names the fault the
  comparison found; the leaf key and the event values name where and with
  which data it showed. A smaller plan changes both, so only the kind can
  hold steady across a shrink. Keeping the comparison's order makes the
  class the first check that failed.
- **Why the lift runs late.** Lowering values and removing steps cost few
  runs and often make a lift unnecessary, so the lift waits for a round
  that adopted nothing. A plan without alternatives has no expanded node,
  so the lift adds no candidate to its shrink.

## Alternatives

- **An edit that collapses a node and tries other values.** Not built: it
  replaces a node by its drawn command and searches the values again. On
  its own it reached the smallest plan less often than the lift, and beside
  the lift no candidate of it was ever adopted, so it would add runs and
  code without making any plan smaller.
- **Adopt every lift that fails the same way.** Rejected: see the cycle
  above.
- **Class a difference by its leaf key as well.** Rejected: a failure that
  moves to another leaf of the same step, or to an earlier step, is the
  same fault in a smaller plan.
- **Withdraw a step whose nested pick is no longer offered.** Rejected: see
  the rationale on fitting a nested pick.

## Consequences

- The shrink of a plan with alternatives can remove levels of expansion and
  reaches smaller plans for faults that need a nested split.
- A difference of events shrinks across leaves and steps as long as its
  kind holds.
- The shrink of a plan without alternatives runs the same candidates as
  before, run for run.
- The journal format is unchanged; the final journal still holds exactly
  the draws of its plan, and replays to it.
