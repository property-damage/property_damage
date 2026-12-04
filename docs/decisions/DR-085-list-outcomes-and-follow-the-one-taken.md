# DR-085: A Simulator May List Several Outcomes, and a Run Follows the One the System Took

**Status:** Accepted. Amends DR-078 and DR-084: a leaf whose simulator listed outcomes matches when its real events equal any listed outcome, and a match with another one rebuilds the rest of the plan during the run. Amends DR-071: the journal format moves to version 4, and versions 1 to 3 are refused. Amends DR-069: the shrinker holds each failing candidate as its plan as run. Amends DR-070: the run report gains the `outcomes` field. Amended by DR-087: decision 9 is replaced, as listed outcomes hold inside lanes; a recorded index outside the outcomes listed now raises `ModelChangedError` for a leaf outside the lanes, except in the engine's own rebuilds, which replaces that part of decision 3. Amended by DR-090: a failing candidate is held as its plan as run unless that plan was held earlier in the shrink.
**Date:** 2026-12-02

## Context

In `PropertyDamage.Next`, the simulator predicts the events of each leaf
while generation builds the plan, before anything runs. DR-084 made the
comparison of each leaf's real events with that prediction always on.
A prediction is one list of events, so the engine assumes that a correct
system answers each command in exactly one way.

Some correct systems answer one command in more than one way, by a rule
the model cannot see: a card service may decline a payment by its own
risk rule, and a desk may queue a visit or open it at once. If the model
can decide the answer itself, through a field of the command or a mock
the test configures, the simulator predicts it exactly. If only the
system decides, the exact prediction is wrong on some leaves, and DR-084's
comparison fails a correct system there.

The later steps of a plan depend on the prediction. A gate reads it
through `Command.event?/3`, a later draw reads the predicted state, and a
later entry reads `scope.predicted`. Accepting another answer at the leaf
alone would leave the rest of the plan built on an answer the system did
not give.

## Decision

1. **`outcomes/1` lists the correct answers.** An outcome is one list of
   events a command may lead to. `PropertyDamage.Next.outcomes/1` wraps a
   list of outcomes, and a simulator's `simulate/2` may return it in place
   of a plain list. A plain list stays one outcome. Generation checks the
   listing where it meets the return of `simulate/2`, since only there is
   the command known, and raises `ArgumentError` naming the command module
   for an empty listing, an element that is not a list, two outcomes equal
   after placeholder marking, and an `outcomes/1` value inside a returned
   list.
2. **No weights.** An outcome carries no weight, and generation draws
   nothing to choose one. The system chooses the outcome, and the run
   follows the system's choice.
3. **The assumed outcome.** Each leaf with listed outcomes assumes one of
   them: the outcome whose index the journal records under
   `{leaf_key, :outcome}`, or the first listed when the journal records
   none. A recorded index outside the listing, which an edited journal can
   hold, assumes the first and is not written back. The assumed outcome is
   the leaf's entry in `Plan.predicted`, so the predicted state, gates,
   `scope.predicted` and later draws follow it. `Plan.outcomes` holds every
   listed outcome of the leaf, each with its events and its own
   placeholders that accept a real `nil`.
4. **The comparison tries the listed outcomes in order.** Execution
   compares the real events with the assumed outcome by DR-078's rule, with
   DR-084's nil rule. If they differ, it compares them with each other
   listed outcome in the listed order, each with that outcome's own
   placeholders that accept a real `nil`, and takes the first that
   matches. If none matches, the leaf fails with
   `{:events_differ, leaf_key, predicted, real}`, `predicted` being the
   assumed outcome, and `Failure.format/1` adds the line "The simulator
   listed N outcomes for this leaf and the real events match none of
   them; the predicted events above are the outcome PD assumed." A leaf
   whose call fails takes no outcome.
5. **The rest of the plan is rebuilt from the journal, during the run.**
   When a leaf takes another outcome, execution records its index in the
   plan's journal (deleting the entry for the first outcome), rebuilds the
   plan from that journal as `plan/3` would, and goes on with the rebuilt
   plan's first leaf not yet sent. The rebuilt plan must start with the
   leaves already sent, with the same keys and commands, and must predict
   the taken outcome for the leaf; anything else raises as a fault of the
   engine. No leaf is sent twice. The real events already stored stay, so
   a placeholder of a leaf already run resolves as before. A later step
   whose stored pick the new state no longer offers is withdrawn, as in
   any rebuild. The rebuilt plan is the same plan as run: it counts once
   against `:max_plans`, and it keeps the journal's `max_steps`.
6. **The journal as run travels with the result.** `Failure.plan` and
   `Failure.journal` are the final plan as run and its journal, with and
   without a shrink, and `original` holds the first failing plan as run.
   A `replay/2` without a failure returns
   `{:ok, %{plans: 1, kept: kept, journal: journal}}`, `journal` being the
   journal as run. Replay and the shrinker start from the journal as run.
   Where a failing candidate becomes the shrinker's best, the shrinker
   adopts its plan as run, so every later candidate is an edit of a journal
   that records the outcomes taken. The shrinker edits no outcome entry; a
   later edit can make one stale, and the execution of the candidate then
   takes the outcome the system answers. `Failure.sent_assigns` is looked
   up by the plan as run.
7. **The journal entry and format version 4.** The entry key is
   `{leaf_key, :outcome}`, and its value is a bare positive integer: the
   index of the taken outcome, counted from 1 in the listed order. No entry
   means the first outcome. Generation writes only an index above 1 back
   into the journal it rebuilds. The saved format moves to version 4, and
   `Journal.from_binary/2` refuses versions 1, 2 and 3 with a message that
   names the version found and the version it loads.
8. **The report counts outcomes.** `Report.outcomes` holds one row
   `%{command: module, outcome: index, events: [module], count: n}` per
   listed outcome of each command met at a compared leaf of the search
   plans, sorted by command, then by index. `count` is how many such leaves
   matched that outcome, and may be 0. A leaf that matched none counts
   nowhere, and the shrink's executions are not counted.
   `Report.format/1` renders the rows under the header `Outcomes`.
9. **No outcomes inside lanes.** A plan with two lanes in which a leaf's
   simulator returns `outcomes/1` raises `ArgumentError`: "<model> lists
   outcomes (the simulator returned outcomes/1 for <command>), and outcomes
   inside lanes are not supported yet; run it with one lane." Generation
   raises when it meets the return of `simulate/2` in a two-lane plan, so
   the run's earlier plans that never met such a return have already run,
   and a two-lane plan that never draws such a command does not raise.

## Rationale

- **The system chooses, so a weight would steer nothing.** A weight
  could only change which outcome the plan assumes. The comparison
  corrects a wrong assumption at the cost of one rebuild, so a weight
  would change the cost of a run and never its verdict. Listing the
  most common outcome first already sets that cost.
- **One assumed outcome keeps the plan a plan.** Generation must build the
  full plan before it runs, so each leaf needs one prediction for the
  state, the gates and the later draws. Taking it from the journal makes a
  journal saved from a run rebuild the plan as it ran.
- **The rebuild reuses the journal.** A rebuild from the journal keeps
  every later draw whose key survives and fits each stored value to the
  domain the new state offers, as every candidate of the shrinker is
  built. The plan after the leaf therefore changes only where the taken
  outcome changes what the model offers.
- **The leaves already sent cannot be taken back.** The system has acted
  on them, so a rebuild may change only the leaves not yet sent. The check
  on the rebuilt prefix states that rule and turns a model whose rebuild
  would rewrite the past into an engine fault rather than a silent
  divergence.
- **The failure and the replay must carry the journal as run.** A journal
  that lacked the outcomes taken would rebuild the plan as generated,
  whose later steps follow the first outcome. Replaying it against a
  system that declines again would run, and shrink, a different plan from
  the one that failed.
- **Version 4 makes an older PD refuse.** A PD that loads version 3 does
  not read outcome entries, so a journal it accepted would replay a plan
  built on the first outcomes. With version 4, that PD refuses the journal
  with a message that names both versions, as DR-071 reasoned for its own
  entries.
- **No entry for the first outcome.** A model whose leaves always take the
  first outcome keeps the same entries it had before this record.
- **The report shows what the search reached.** An outcome that no leaf
  took in the search plans names a case the model never exercised against
  the system; a count of 0 makes that visible.
- **Lanes predict alone.** Each lane is predicted as if the other did not
  run (DR-072), and the schedule interleaves points already drawn. A
  rebuild inside the lanes would have to keep the points already run in
  both lanes and their schedule. That rule is not designed, so the engine
  refuses rather than guesses. The check sits where generation meets the
  simulator's answer, because only there is it known that a model lists
  outcomes.

## Alternatives

- **Weights on outcomes.** Rejected: see the first rationale. A weighted
  draw of the assumed outcome would also add a journal entry per leaf for
  a choice the system overrides.
- **Drop the journal entries after the leaf and redraw the rest of the
  plan.** Rejected: it redraws everything after the leaf, including draws
  the taken outcome does not touch, so one decline would change every
  later step and the plan as run would share little with the plan
  generated.
- **Restart the plan from its first leaf with the outcome recorded.**
  Rejected: it sends leaves twice against a system that already acted on
  them.
- **Record the first outcome as an explicit 1.** Rejected: the journals of
  models that take the first outcome would gain entries for nothing.
- **Keep format version 3.** Rejected: see the rationale on version 4.

## Consequences

- A correct system that answers another listed outcome no longer fails
  the run, and the plan's later steps follow its answer.
- Journals saved in format versions 1 to 3 no longer load; tests that pin
  journal bytes or digests move with the version.
- `Report` gains the field `outcomes`, and `Report.format/1` a section
  `Outcomes`.
- A rebuild calls the model's generators, gates and simulator during the
  run, and a rebuild that raises propagates out of `run/1` or `replay/2`.
- A system that picks its answer at random makes the shrink and the
  replay depend on its answers, since a candidate fails the same way only
  if the system takes the same outcomes.
- The shrinker lowers a value without regard to the outcome it leads to.
  When the rule that leads to another outcome is not monotone, such as a
  decline of every multiple of 7, most lowered values lead to the first
  outcome, and the shrunk plan may keep a larger value.
