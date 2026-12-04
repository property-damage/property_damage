# DR-090: A Shrink Holds Each Plan Once, So It Always Ends

**Status:** Accepted. Amends DR-069: a candidate that fails the same way is adopted only when its plan as run was not held earlier in the shrink, and the passes provably end. Amends DR-085: a failing candidate is held as its plan as run unless that plan was held before.
**Date:** 2026-12-04

## Context

In `PropertyDamage.Next`, the shrinker holds a best failure and tries
candidates, each an edit of the best plan's journal. A candidate that
fails the same way is adopted, and since DR-085 the shrinker adopts the
candidate's plan as run: the plan rebuilt after a leaf took another
outcome its simulator listed. Within one round, a candidate whose rebuilt
plan the round already executed takes that execution's answer and spends
no run.

On a model with listed outcomes, the plan as run can be larger than the
candidate, and it can be the plan already held. A block removal leaves a
recorded outcome stale; generation withdraws a later step; the system
answers the other outcome; and the plan as run brings the step back, equal
to the plan held. The next candidate empties that step and rebuilds the
same steps and schedule as the first, so the round's memo answers it with
the same plan as run. The shrinker adopted it again, and the block pass,
which stays at its position after an adoption, offered the same candidate
again. The loop spent no run and read no clock, so neither
`max_shrink_runs` nor `max_shrink_time` stopped it, and the run never
returned.

## Decision

1. **A plan is held at most once per shrink.** An execution whose plan as
   run is the plan held now, or a plan held earlier in the same shrink, is
   not adopted. The plan the shrink starts from counts as held. Plans are
   told apart as the shrinker already tells them apart: by their steps and
   their schedule.
2. **A refused candidate answers as one that does not fail the same way.**
   The retry of a moved bound still runs after it, and the bisection of
   pass 3a (QuickXplain) reads it as not kept, so it never becomes the
   phase's fewest-kept failure either.
3. **The rule holds at every adoption.** It applies to single edits, the
   moved-bound retry, pass 3a's candidates and its fewest-kept fallback.
   The shrinker keeps the set of held plans for the length of one shrink.
4. **The closing execution is not a search step.** The final execution of
   the kept plan returns its result and nothing is searched from it, so
   the rule does not apply there and its behavior is unchanged.
5. **No other change.** The order in which the shrink prefers plans, the
   journal format, the options and every printed text stay as they were.
   A shrink that ended before this record ends with the same plan and the
   same number of runs, unless it held some plan twice.

## Why every shrink ends

Each adoption holds a plan as run that was not held before, and each plan
as run comes from an execution. A memo answer repeats an execution already
made, so a shrink adopts at most as many plans as it executes.

For one held plan, every loop of the shrinker makes a bounded number of
candidates:

- `rounds/1` repeats only after a pass adopted; `after_stable_round/1`
  returns to `rounds/1` only after an adoption, and otherwise ends the
  search.
- `remove_blocks/1` runs one pass per block size, a list of at most the
  base-2 logarithm of the step count. `block_pass/4` moves its position by
  the block size after every candidate it does not adopt, and stays only
  after an adoption. `until_stable/2` repeats only after a block pass
  adopted.
- `quick_xplain/4` splits a fixed list of values in halves, so it makes at
  most twice as many calls as there are values, and adopts nothing inside.
- The bisections (`bisect/5`, `bisect_member/5`, `bisect_position/6` and
  `bisect_pair/6`) halve the interval between a passing and a failing
  value at every candidate, adopted or not.
- `walk_trees/3` marks one key done per iteration and ends when every key
  of the held plan is done. `descend/6` tries each child of a node once,
  moves down only on an adoption, and ends at the first child that the
  rebuilt plan does not reach or that cannot be rebuilt.
- `first_adopted/4` (the removal of a step with its dependents, the
  hand-over and the lift) and the pass of pairs walk finite lists and stop
  at the first adoption. `cut_after_failure/1` makes one candidate, and a
  retry makes at most one more.

So between two executions the shrinker builds a bounded number of plans,
which depends on the size of the plan, the number of its values and their
ranges. The run limit and the time limit are both checked before every
execution, so they end the search. No loop needed a clock read of its
own, and the time limit of DR-089 is unchanged.

## Rationale

- **Holding a plan again cannot make progress.** A plan held a second
  time is a test case the search has already started from, so adopting it
  again shrinks nothing, and with the round's memo it can repeat without
  end.
- **Refuse the adoption, keep the execution.** The execution already
  happened and its answer stays in the memo; the rule only stops the
  answer from moving the best. Treating the refusal as "not the same way"
  keeps every pass's existing reading of a candidate that is not adopted,
  so no pass needed a new case.
- **The same identity the shrinker already uses.** Plans with the same
  steps and schedule are the same test case for the same-plan skip and the
  memo. Using that identity for the held set keeps one notion of "the same
  plan" in the shrinker.
- **No change for shrinks that ended.** A shrink that never held a plan
  twice is unaffected. On a model without listed outcomes the plan as run
  is the candidate, which the same-plan skip already keeps apart from the
  plan held now, so the rule can refuse there only a plan held earlier.

## Still open

- An adopted plan as run may be larger than the candidate it came from,
  when an execution brings back a step the candidate's rebuild withdrew.
  This record keeps that behavior.
- Whether the shrink should order plans by their plan as run rather than
  by the candidate is not decided here.

## Alternatives

- **Spend a run on a memo answer.** Rejected: it ends the loop only at the
  run limit, so the shrink would burn its budget on one candidate and stop
  with `:cap` on a plan it could not improve.
- **Read the clock in every loop.** Rejected: it ends the loop only when a
  time limit is set, and none is by default.
- **Refuse only the plan held now.** Rejected: a cycle through two or more
  plans as run would still never end.
