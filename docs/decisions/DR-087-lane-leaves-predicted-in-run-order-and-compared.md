# DR-087: Lane Leaves Are Predicted in the Order They Run and Compared, and Overlapping Leaves Are Judged Against Every Order

**Status:** Accepted. Amends DR-084: decision 1 now compares the leaves inside the lanes, and decision 4's `Plan.nullable` leaves the public documentation. Amends DR-080: the last sentence of decision 6 is replaced, since lane leaves are compared. Amends DR-081: a stored lane-1 offset past the last point of a lane-2 step is kept after a lane-2 leaf took another listed outcome. Amends DR-085: decision 9 is replaced, so listed outcomes hold inside lanes, and decision 3's reading of a recorded index outside the listing is replaced. Amends DR-082 and DR-076 (decision 8): `merge/2` composes a `fields:` function with the value already set instead of replacing it.
**Date:** 2026-12-03

## Context

In `PropertyDamage.Next`, a plan with two lanes draws each lane from its
own copy of the predicted state after the prefix (DR-072): a lane never
sees the other lane's predicted events, so two lanes can draw requests
that together exceed what the prefix made. That is the shape of a
check-then-act race, and it is why the lanes are drawn apart.

Until now each lane was also predicted apart, and the comparison of real
and predicted events (DR-078, DR-084) skipped every leaf inside the lanes.
A lane leaf's lane-alone prediction does not account for the other lane,
so comparing with it would fail a correct system whenever the other lane
changed the state in between. The cost of skipping was large: a race that
leaves a wrong answer and no failed check went unnoticed, a `nil` for a
field marked `external()` inside a lane passed, and a model that lists
outcomes (DR-085) was refused in two lanes, because a rebuild inside the
lanes had no rule for the points already run.

Prediction and comparison inside the lanes need four further rules:

- an order in which to predict, since the lanes interleave;
- what to do when a leaf yields and the other lane runs inside it, so
  that no single order is known;
- what to do with a command that names a value its own lane minted only
  in the lane-alone prediction;
- what a gate drawn on the lane-alone state means once the leaves are
  predicted in another order.

Three smaller questions about the same engine are decided here too: how
`merge/2` combines `fields:` values, what a journal means when it records
an outcome index the simulator no longer lists, and whether the plan
exposes the set of placeholders that accept `nil`.

## Decision

1. **Lane leaves are predicted again in the order they run.** Generation
   draws each lane as DR-072 decides. Once the schedule is drawn, it
   predicts the lane leaves again, from the predicted state after the
   prefix (every prefix leaf with the outcome the journal records), in the
   order of their first points on the schedule: the order they complete
   when no leaf yields. This pass draws nothing and asks no gate, so the
   commands, the entries sent and the schedule stay as drawn.
   `Plan.predicted` holds these predictions for the lane leaves.
2. **Every lane leaf is compared.** A lane leaf is compared with its
   prediction by the rule outside the lanes: count, module, every field,
   the strict placeholder rule, and the `nil` rules of `external()` and
   `maybe_external()`. A leaf whose call fails is not compared. A
   difference fails with `{:events_differ, leaf_key, predicted, real}`.
3. **A model owes a total simulator.** With two lanes, the simulator must
   predict every command in every state the other lane can produce. A
   simulator that predicts a refund booked without reading what is left
   gives a false alarm on a correct system. No rule of the engine works
   around such a simulator.
4. **Overlapping leaves are judged against every order.** Two leaves
   overlap when one started before the other finished. Execution keeps a
   set of orders: sequences of the lane leaves that keep each lane's own
   order and the real order of the leaves that did not overlap. When a
   lane leaf completes, each standing order gives candidates that place
   the leaf after the leaves that ended before it started. The other
   lane's leaf still open, which overlaps it, may also be placed before
   it, once per outcome it lists, since it may already have taken effect.
   The leaves from the changed place on are predicted again in each
   candidate, from the state the leaves before them leave, through a
   prediction function that the caller of execution passes. A candidate
   stands when every completed leaf in it matches by decision 2. Orders
   that do not stand are dropped, and the run fails at the leaf where none
   is left. Its `predicted` comes from the first candidate tried at that
   leaf, which explains every other completed leaf. `Failure.orders`
   holds `%{count: n, order: keys}`, the number of distinct orders tried
   at that leaf and the order of the prediction, and `Failure.format/1`
   names both. Later leaves are predicted once per order still standing.
   A plan without overlap has one order, the plan's own, and execution
   calls no simulator for it. No bound limits the orders.
5. **Listed outcomes hold inside lanes.** DR-085's refusal is removed. A
   lane leaf's real events are matched against the outcomes listed in
   each standing order, the assumed one first, then the others in listed
   order, and an order stands when one of them explains the leaf. The
   first standing order decides the outcome taken. Another outcome than
   the assumed one is recorded under `{leaf_key, :outcome}` and the plan
   is rebuilt from the journal, as for a prefix leaf. The rebuilt plan
   must keep the prefix and, in each lane, the leaves already started or
   skipped, with the same keys and commands; otherwise the engine raises.
   To keep the schedule as run, a lane-1 offset stored past the last point
   of a lane-2 step is kept as stored, in its stored slot, once a lane-2
   leaf at or before that slot recorded another outcome. `Report.outcomes`
   counts lane leaves. The journal format stays version 4 and records
   nothing about orders beyond the schedule it already holds.
6. **A gate inside a lane is asked once, on the lane's own state.** A
   `when:` on an entry inside a lane is evaluated when the lane is drawn,
   with the lane-alone scope (`state`, the lane-alone predictions of
   earlier named entries in `predicted`, the drawn command in `parent`,
   the sequence's `shared`). It is not evaluated again when the leaves are
   predicted in order. If the other lane, run in between, would have
   changed its answer, the entry stays as drawn and the comparison judges
   its result.
7. **A lane leaf that names a value its lane did not mint is skipped.** A
   lane leaf whose command or assigns hold a placeholder of an earlier
   leaf of its own lane, when that leaf's prediction in order does not
   hold the placeholder at its place, is not sent, not compared, and
   predicts nothing, as an entry whose gate does not hold. A later leaf
   that names a value of a skipped leaf is skipped by the same rule.
   Generation and execution decide with one shared function. While
   exactly one order stands and it is the plan's own, execution asks the
   plan's prediction; with several orders standing, it sends the leaf
   when the real events of the minting leaf hold the value. A skipped leaf
   takes its schedule turn without a call. `Report.skipped` counts the
   skipped leaves of the search plans per command, and `Report.format/1`
   prints them under `Skipped lane commands`. A replay skips the same
   leaves, and the journal holds nothing new.
8. **`merge/2` composes `fields:`.** `StepSpec.merge(spec, fields: later)`
   on a spec whose `fields:` is `earlier` resolves each side, a map as it
   is and a function by calling it with the scope, and merges `later` over
   `earlier`: the later keys win and the earlier keys it does not name
   stay. Two maps merge at once into a map. With a function on either
   side, the spec holds a function of the scope that resolves and merges
   both sides at each draw. A StreamData generator counts as returned by
   a function, for the `dependent_stream_data:` rule, only when the
   function's side wins its key.
9. **An outcome index out of range raises.** A journal given to `plan/3`
   or `replay/2` that records, for a leaf outside the lanes, an outcome
   index outside the outcomes the simulator now lists for that leaf (a
   plain list is one outcome) raises `PropertyDamage.Next.ModelChangedError`,
   whose message names the command, the leaf, the recorded index and the
   number listed. A rebuild from a journal the engine wrote (a shrink
   candidate, or the journal as run after a leaf took another outcome)
   reads such an index as the first outcome and drops it from the
   journal. A lane leaf's index is not checked: it is read as the first
   outcome when it is out of range.
10. **`Plan.nullable` is the engine's own.** The set of placeholders that
    accept a real `nil` stays a field of the plan struct, which generation
    fills and execution reads, but it leaves the moduledoc of
    `PropertyDamage.Next.Plan`, the type `t/0`, the description of the
    `outcomes` entries and every guide.

## Rationale

- **Draw apart, predict together.** Drawing each lane alone keeps the
  races that DR-072 exists to find: two requests that each fit and
  together exceed. Predicting in the order the leaves run lets a correct
  system pass while a leaf is compared, so the comparison can stand guard
  inside the lanes as it does outside.
- **First points give the order without yields.** Each leaf completes at
  its first point when no leaf yields, and execution runs the lanes by
  the same scheduling rule, so generation and execution agree on the
  order by construction.
- **A total simulator is the only sound contract.** The engine cannot
  tell a false alarm from a race: both are real events that differ from
  the prediction. Only a simulator that reads the state it is given can
  separate them.
- **Orders, not a single prediction, for overlaps.** When a leaf yields,
  the system decides at which point the command took effect, and the
  engine does not see it. One prediction would fail a correct system in
  every interleaving but one. Keeping every order that the real events
  allow, and failing only when none is left, accepts exactly the
  behaviors some sequential execution explains. The orders keep each
  lane's order and the real order of non-overlapping leaves because those
  orders are observed, not guessed.
- **Prune after each leaf.** Pruning at each completion keeps the set
  small and lets the failure name the leaf where the last explanation
  ended, which is the place a reader looks for the cause.
- **Outcomes need the same rebuild inside lanes.** The rebuild keeps the
  leaves started in both lanes and the schedule as run, which is the rule
  DR-085 lacked for lanes. The stored offset is kept only after a lane-2
  outcome, because a lane-2 decline can withhold a later entry and so
  remove points a stored lane-1 offset named; fitting that offset again
  would move a point that already ran. A wider rule changed shrinker
  rebuilds that no outcome caused.
- **The gate keeps its draw-time meaning.** A gate decides what is drawn,
  and the draw happens on the lane-alone state. Asking it again in order
  would change the commands after the schedule, which breaks the rule
  that prediction in order draws nothing, and would make the journal
  describe a plan that no longer runs as drawn. The comparison already
  judges the entry's result in the order it ran.
- **Skip, since there is no value to send.** A placeholder of a value the
  lane did not mint has nothing real to resolve to. Sending a placeholder
  or `nil` tests the model's guess, not the system. Skipping keeps the
  plan as drawn, and the report count shows a model whose lanes often
  skip, a sign that its draws assume the lane runs alone.
- **Composing `fields:` keeps layers independent.** A layer that adds one
  field through `merge/2` should not erase the fields an earlier layer
  set through a function. Resolving both sides at each draw keeps the
  later-wins rule of maps for every pair. A map's generator is the same at
  every draw, so it stays outside the dependent-generator rule even when
  a function sits on the other side.
- **Refuse an index the model no longer lists.** An outcome index names an
  outcome by its place. Reading an index the listing no longer reaches as
  the first outcome silently replays another plan than the one recorded.
  The rebuilds that the engine makes from its own journals are exempt,
  because an earlier outcome or a shrink edit can lawfully leave a later
  leaf fewer outcomes, and a raise there would end a run or a shrink on a
  correct model. A lane leaf is exempt because its index counts the
  outcomes listed in the order that explained the real events. The plan
  does not hold that order, and neither listing generation makes (the
  lane-alone one or the one in order) bounds the index: a journal as run
  that records outcome 2 at a lane leaf whose prediction in order is a
  plain list rebuilds and replays only without the check.
- **Keep the nil set out of the contract.** Which placeholders accept
  `nil` follows from `maybe_external()` in the simulator's events, which
  is the public surface. A documented field would invite models to read
  or edit the engine's bookkeeping.

## Measurements

Simulator calls, per plan, of the orders rule (100 plans per model, seeds
1 to 100; the scripted register plans 10). "While built" counts
generation's lane-alone and in-order passes; "while running" counts the
prediction function execution calls.

| Model | Plans with overlap | Orders standing per compared lane leaf, max / median | Calls while built, median | Calls while running, median / max |
|---|---|---|---|---|
| corpus `racing_refunds`, bug off | 59 of 100 | 6 / 1 | 16 | 7 / 45 |
| corpus `racing_refunds`, bug on | 59 of 100 | 6 / 1 | 16 | 5 / 39 |
| corpus `stale_capture` | 0 | 1 / 1 | 27 | 0 / 0 |
| card payments with contending refunds | 0 | 1 / 1 | 20 | 0 / 0 |
| account, withdrawals yield once | 59 of 100 | 3 / 1 | 16 | 6 / 32 |
| register, writes yield twice, effect at the call | 57 of 100 | 5 / 1 | 14 | 3 / 34 |
| register, writes yield twice, effect at the answer | 57 of 100 | 5 / 1 | 14 | 8 / 44 |

A plan without overlap made no simulator call while it ran in every
model measured. Generation's cost is one simulator call per lane leaf
beyond the lane-alone draws, the same with or without overlap.

## Alternatives

- **Keep the lane leaves uncompared.** Rejected: see the context; races
  that leave wrong answers without a failed check stay hidden.
- **Compare each overlapping leaf with the one prediction in order.**
  Rejected: it fails a correct system whenever the system took effect in
  another order than the first points give.
- **Bound the number of orders.** Not built: no measured model came near
  a cost that needs it, and a bound would turn a correct interleaving into
  a false alarm or an accepted race, depending on which orders it drops.
- **Refuse, when the plan is built, a model whose lane leaf can name a
  value its lane does not mint.** Rejected: whether the value is minted
  depends on the schedule and, with overlaps, on the real events, so a
  refusal at build time either refuses models that run correctly on most
  schedules or misses the cases that overlaps decide.
- **Redraw the command that names an unminted value.** Rejected: a redraw
  changes the plan after the schedule, so the journal no longer describes
  the plan as run, and the shrinker would edit draws that the run did not
  use.
- **Ask a lane entry's gate again in order.** Rejected: see the rationale
  on the gate.
- **Check a lane leaf's outcome index against the lane-alone or the
  in-order listing.** Rejected: an index recorded under an order of
  overlapping leaves can exceed both, so the check refuses journals the
  engine wrote.
- **Let the shrinker drop a candidate whose rebuild raises on a stale
  outcome index.** Rejected: such a candidate is often the smaller plan
  that still fails, and dropping it keeps a larger value in the shrunk
  plan.
- **Move the nil set into a private structure the plan carries.** Not
  built: it moves the same data behind one more name, and the field
  already appears nowhere in the documentation.

## Consequences

- A two-lane model needs a total simulator. A model that predicted each
  lane alone may now fail on a correct system, and its simulator must
  read the state it is given.
- Execution needs a prediction function from its caller for a plan whose
  leaves overlap; without one, an overlap raises.
- A run with many leaves inside one long yield can make many orders, and
  each standing order costs a simulator call per later leaf.
- Models that list outcomes run in two lanes.
- `Failure.orders` and `Report.skipped` are new public fields, and the
  report gains the section `Skipped lane commands`.
- A spec that merged a `fields:` map over a function now sends both
  sides' keys. Its fingerprint describes the merged value as a function,
  so a journal saved on such a model before this record is refused with
  `ModelChangedError`. The other three pairs keep their fingerprint.
- A journal edited or saved on an older simulator that records an outcome
  index the simulator no longer lists, for a leaf outside the lanes, is
  refused with `ModelChangedError` instead of replaying another plan.
- `Plan.nullable` is still a key of the struct, so code can read it, but
  no documentation promises its shape.
