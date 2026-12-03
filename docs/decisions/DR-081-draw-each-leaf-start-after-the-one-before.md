# DR-081: In Two Lanes, Each Leaf of a Lane-1 Step Starts No Earlier Than the Leaf Before It

**Status:** Accepted. Amends DR-080: the ranges of decision 4 are replaced for the first point of every leaf after a step's first. Amended by DR-087: once a lane-2 leaf took another listed outcome, a lane-1 offset stored past the last point of a lane-2 step at or after that leaf's slot is kept as stored rather than fitted.
**Date:** 2026-12-02

## Context

DR-080 made every leaf of a lane step a point of the two-lane schedule,
and every yield of a leaf another point. Each point of a lane-1 step draws
a position `{i, o}`: the lane-2 slot `i` from `0..lane_steps`, then the
offset `o` among the points of the lane-2 step in slot `i + 1`. Each point
drew from the whole range, independently of the points before it.

A lane-1 point runs once lane 2 has no point left before its position, and
the points of one lane keep their order. A point drawn earlier than the
point before it therefore runs right after that point: the draw changes
nothing in the execution. With independent draws, many plans spend their
later points that way, and lane 2 runs inside an expanded lane-1 step less
often than it could.

The measure is the share of plans of the card payment model in the test
support (`lanes: 2, lane_steps: 3, yields: 1, max_steps: 4`, plan 1 of
each seed, replayed against the correct service) whose calls put a leaf of
the other lane inside an expanded step, counting a plan only when every
interleaving that explains its calls agrees. With independent draws it was
236 of 600 on seeds 1 to 600, and 31 of 60 on seeds 1 to 60.

## Decision

1. **The first point of each later leaf draws from the leaf before it.**
   In a lane-1 step of a model with alternatives, the first point of the
   step's first leaf draws from `{0, 0}`, as before. The first point of
   each later leaf draws at or after the first point of the leaf before it,
   `{low_i, low_o}`: `i` from `low_i..lane_steps`, then `o` from `low_o`
   when `i` is `low_i` and from 0 otherwise, up to the last offset of the
   lane-2 step in slot `i + 1` (0 for an empty slot or after lane 2).
2. **A yield point draws from `{0, 0}`.** The point of a yield keeps the
   ranges of DR-080, and it moves no later leaf's low end.
3. **Everything else of DR-080 stays.** Positions stay absolute `{i, o}`,
   the keys `{{1, slot}, :schedule, {n, 0 | 1}}` and their order are
   unchanged, the entries hang on the step key, the hand-over copies a
   position's two entries, and models without alternatives keep their
   schedule of whole steps.

## Rationale

- **Why it keeps every interleaving.** A leaf that starts earlier than the
  leaf before it runs right after that leaf, which is also what a start at
  the earlier leaf's position gives. Every execution reachable before is
  reachable now; the draw only puts more weight on the starts that split a
  lane-1 step around lane-2 points.
- **Why chain leaf starts and not every point.** Chaining every point,
  yield points included, gave the higher rate but cost about 60% more
  shrink runs. A value whose range starts at an earlier value moves its
  range each time the shrinker lowers that earlier value, and the shrinker
  then needs more runs before a round adopts nothing. A yield point runs
  only when its leaf yields, which most adapters never do, so chaining it
  buys little and adds such a value. Chaining only the leaf starts keeps
  most of the gain at about the shrink cost of independent draws.
- **Why absolute positions.** An offset from the previous point would make
  the lowest value mean "right after the point before", but the hand-over
  copies a position's entries from one step to another, and DR-080's
  rationale for keys numbered by point relies on each entry naming a place
  by itself.

## Measurements

All numbers are two equal runs at the same code state: the state before
is DR-080 as built, the state after is this record. The rate is the count
of the Context.

| | Before | After |
|---|---|---|
| Rate, seeds 1 to 600 | 236 of 600 | 259 of 600 |
| Rate, seeds 1 to 60 | 31 of 60 | 35 of 60 |
| Correct service, plans failed, seeds 1 to 600 | 0 of 600 | 0 of 600 |
| Stale capture, seeds 1 to 20: found / shrunk to one step per lane | 20 / 20 of 20 | 20 / 20 of 20 |
| Stale capture, control with whole lane-1 steps: failed | 0 of 20 | 0 of 20 |
| Stale capture, shrink runs min/median/max | 29/40/47 | 27/41/62 |
| Corpus `stale_capture`, shrink runs over seeds 1 to 20, PD engine / source engine | 785 / 753 | 866 / 714 |
| Corpus `stale_capture`, smallest plan at the harness budget, both engines | 20 of 20 | 20 of 20 |
| Corpus `stale_capture`, smallest plan at a budget of 32, PD engine / source engine | 19 / 20 of 20 | 16 / 20 of 20 |
| Corpus `stale_capture`, plans until found over seeds 1 to 20, PD engine / source engine | 285 / 267 | 313 / 213 |
| Express refunds in two lanes, seeds 1 to 20: found / smallest / runs | 20 / 19 / 68/128/342 | unchanged |

No other corpus row changes.

## Alternatives

Each was measured as above; corpus runs are PD's engine, then the source
engine.

- **Chain every point, yield points included.** Rate 273 of 600 and 36 of
  60; stale capture shrink runs 49/64/78; corpus `stale_capture` runs 1259
  and 954; smallest plan at a budget of 32 on 18 of 20 on PD's engine.
  Rejected for the shrink cost.
- **Chain every point's slot only, each offset from 0.** Rate 268 of 600
  and 36 of 60; shrink runs 36/53/64; corpus runs 1034 and 952; smallest
  plan at 32 on 16 of 20 on PD's engine. Rejected for the shrink cost.
- **Chain leaf starts, and draw each yield point from its leaf's start.**
  Rate 259 of 600 and 35 of 60, the same as this record; shrink runs
  41/60/106; corpus runs 1287 and 900; smallest plan at 32 on 13 of 20
  on PD's engine. Rejected: the same rate for more shrink runs.
- **Count lane-2 offsets by leaf.** Rejected by DR-080's rationale: it
  loses a lane-1 point between a lane-2 yield and its resumption.
- **Store each position as an offset from the point before.** Not built:
  see the rationale on absolute positions.

## Consequences

- More plans interleave the lanes inside an expanded lane-1 step: 23 more
  of 600 on the card payment model.
- The plan of a given seed changes for two-lane models with alternatives,
  since later leaf starts draw from other ranges.
- A two-lane journal saved before this record still rebuilds, and its
  format version is unchanged. Its stored leaf starts are fitted to the
  new ranges, the slot first and then the offset, so a start that sat
  earlier than the leaf before it may move later, and the journal may
  replay another interleaving. Building the plan again from its seed gives
  the plan PD now draws.
- The shrink of a two-lane failure may need a few more or fewer runs; the
  saved corpus table records the new counts.
