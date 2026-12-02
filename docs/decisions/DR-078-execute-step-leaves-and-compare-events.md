# DR-078: Execution Sends Each Leaf of a Step, and a Run Can Compare Each Leaf's Predicted Events With Its Real Ones

**Status:** Accepted. Amends DR-077: decision 13 is superseded. Amended by DR-084: the option `compare_events:` is removed and every leaf outside the lanes is always compared, so decisions 6 and 7 are replaced; a placeholder that resolves to `nil` differs unless it came from `maybe_external()`, which adds to decision 8; and the alternative "Compare by default" is no longer rejected. Amended by DR-085: a leaf whose simulator listed outcomes matches when its real events equal any listed outcome, and a match with another one rebuilds the rest of the plan during the run.
**Date:** 2026-12-01

## Context

DR-077 made generation draw a step's alternatives down to its leaves: each
leaf has a key, a command, merged assigns and, in `Plan.predicted`, the
events the simulator predicted for it. Execution still sent one command per
step, so `run/1` and `replay/2` refused a model with alternatives.

Executing the leaves needs answers DR-077 left open: which key a leaf's
real events live under, which step a failing leaf fails, when the checks
run, and how a step with leaves runs in a lane.

The predictions raise a second question. A model's simulator already
states what each command should answer, yet only the check projections
could fail a run. A system that answers wrongly where no check looks, for
example a second capture of one authorization that books a second payment,
passed. Comparing each leaf's real events with its predicted ones finds
such a fault without a new check, but a simulator that predicts less than
the system answers would then fail every run, so the comparison must be
something a model opts into.

## Decision

1. **One call per leaf.** A step with leaves sends each leaf in order, as
   its own call of `execute/3`, with the leaf's command and merged assigns.
   Each leaf's command and assigns are made concrete right before its call,
   so a placeholder of an earlier leaf of the same step resolves to the
   value the system minted for it. The drawn command of a step with leaves
   is sent only as a leaf, when a node picks `parent()`. A step without
   leaves sends its own command and assigns under its step key, as before.
2. **Real events live under the leaf key.** A leaf's real events are
   stored under its key, the key its predicted events have in
   `Plan.predicted` and its placeholders name.
3. **A failing leaf fails its step.** An adapter error, a raise, a failed
   check, a value that cannot be made concrete or a difference of events
   at a leaf fails the run with `Failure.step` set to the step key, so the
   shrinker's rule of the same step or an earlier one works unchanged.
4. **Checks run per leaf.** After each leaf the projections fold its events
   and the checks run with the leaf's command: a leaf counts as one command
   for `every: N` and triggers `every: Module` for its own module. Assigns
   are counted and acknowledged per leaf.
5. **A lane step with leaves runs as one unit.** When its first point is
   scheduled, its leaves run in order, each driven to completion with its
   continuations called at once, and no point of the other lane runs
   between them; the `:yields` bound does not apply inside it. A lane step
   without leaves runs one point per turn, as before. A prefix step with
   leaves runs as any prefix step.
6. **The run option `compare_events:`.** `run/1` and `replay/2` take
   `compare_events:`, a boolean, `false` by default; any other value raises
   `ArgumentError` naming the option. The shrink's executions compare when
   the run does. The journal does not record the option, so a replay needs
   it given again. With the option off, execution is as without it.
7. **What is compared.** With the option on, a completed leaf's real events
   are compared with its predicted ones after they are stored and before
   the checks run. They differ when the counts differ, when the module at
   some position differs, or when some field differs. Fields compare
   recursively: a struct only with a struct of its module, field by field;
   a map by its keys and values; a list by its length and elements; a tuple
   element by element; anything else with `==`.
8. **The strict rule.** A placeholder in a prediction equals only the value
   it resolves to from the real events stored so far, the leaf's own
   included. A placeholder that does not resolve makes its field differ. A
   stamped mint marker equals only the value execution sent for it; a
   marker without a stamp differs.
9. **The reason.** A difference fails the run with
   `{:events_differ, leaf_key, predicted, real}`: `predicted` as
   `Plan.predicted` holds it, placeholders included, and `real` as the
   adapter answered. For a step without leaves, `leaf_key` is the step key.
   A leaf whose call fails is not compared; it fails as before.
10. **Lanes are not compared.** No leaf of a lane step is compared, nor a
    leaf the plan predicted nothing for. One private function of execution
    decides, per leaf, whether it is compared and what the reason is.
11. **The failure text lists leaves.** `Failure.format/1` prints, below each
    step with leaves, one line per leaf with its key and its command as
    generation drew it, indented below the step line.

## Alternatives

- **Send the drawn command and treat the leaves as a description.**
  Rejected: the system would never receive the commands the model chose,
  and no leaf's prediction would meet a real answer.
- **Fail at the leaf key.** Rejected: the shrinker orders failures by step,
  and a leaf key does not order against a step key. The comparison's reason
  carries the leaf key instead.
- **Compare by default.** Rejected: a model whose simulator predicts less
  than the system answers would fail on its first leaf. A model opts in.
- **Skip a field whose prediction holds a placeholder.** Rejected: a system
  that answers with a value minted for another command, such as a capture
  booked against the wrong authorization, would then pass.
- **Compare inside lanes.** Rejected: each lane is predicted from the state
  after the prefix as if the other lane did not run, so a difference there
  may be the interleaving, not a fault.
- **Interleave the leaves of a lane step with the other lane.** Deferred:
  it needs a schedule value per leaf, which the journal does not draw.

## Consequences

- `run/1` and `replay/2` execute a model with alternatives; the refusal and
  its message are gone.
- A model can find a wrong answer with no check, as long as its simulator
  predicts the events that show it.
- A model whose simulator predicts exactly what the system answers can
  turn the comparison on; one that predicts less fails at the first leaf
  whose answer goes beyond its prediction.
- The shrinker classes a difference by its whole reason, so a candidate is
  kept only when it fails with the same leaf key and the same predicted
  and real events.
- The journal format is unchanged; journals saved before replay as before.
