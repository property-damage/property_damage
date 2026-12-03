# New Engine Lanes Specification

## Purpose

This spec covers the new engine, `PropertyDamage.Next`, which is unreleased and sits beside today's engine, `PropertyDamage.run/1`. Nothing here changes today's engine.

It defines plans with two lanes: how the new engine draws them, how it interleaves their steps on a schedule, how it compares the leaves inside the lanes, and how the journal records the lane options. Lanes have their own spec because they cut across generation, execution and replay, and a model author turns them on with one option.

Words used here: with `lanes: 2`, a plan holds a prefix of `:max_steps` slots in lane 0, then `:lane_steps` slots in each of lane 1 and lane 2. A step key is `{lane, slot}`. The schedule is a set of journal entries that fix when each lane-1 leaf starts relative to the lane-2 leaves. An adapter yields when `execute/3` returns `{:yield, continuation}`, which lets the other lane in before the command completes; `:yields` sets how many times a command may yield.

Reference DRs: DR-072 (Two Lanes on a Simulated Schedule), DR-080 (Schedule Each Leaf in Two Lanes), DR-087 (Lane Leaves Predicted in Run Order and Compared)

## Requirements

### Requirement: Lane Options Are Checked Before Anything Runs

A bad value of `:lanes`, `:lane_steps` or `:yields` SHALL raise `ArgumentError` from `run/1` before the adapter is called. A plan of one lane SHALL refuse `:lane_steps` and `:yields`, with a message saying the option needs `lanes: 2` (DR-072).

#### Scenario: A bad lane option
- **GIVEN** a bad value for a lane option
- **WHEN** `run/1` starts
- **THEN** it SHALL raise `ArgumentError`, and the adapter SHALL record no execution

#### Scenario: Options that need two lanes
- **GIVEN** a journal of one lane
- **WHEN** `plan/3` is given `lane_steps: 3` or `yields: 1`
- **THEN** it SHALL raise `ArgumentError` with "the :lane_steps option needs lanes: 2" or "the :yields option needs lanes: 2"

### Requirement: The Journal Records the Lane Options

A journal SHALL record `lanes`, `lane_steps` and `yields`, and a plan rebuilt from it SHALL need none of them. A lane option given beside a journal that differs from what the journal recorded SHALL raise `ArgumentError` in `plan/3` and `replay/2`, and `replay/2` SHALL raise it before any execution (DR-072).

#### Scenario: A rebuilt plan needs no lane option
- **GIVEN** a journal recorded with `lanes: 2`, `lane_steps: 3` and `yields: 1`
- **WHEN** `plan/3` rebuilds it without lane options
- **THEN** the plan SHALL equal the plan built from the same seed with those options

#### Scenario: A lane option that differs
- **GIVEN** a journal recorded with `lanes: 2`
- **WHEN** `plan/3` or `replay/2` is given `lanes: 1`
- **THEN** it SHALL raise `ArgumentError` with "the journal was recorded with lanes 2, but the :lanes option is 1", and no execution SHALL take place

### Requirement: Each Lane Is Drawn From the State After the Prefix

Generation SHALL draw each lane from the predicted state after the prefix, folding only that lane's own steps. A lane step SHALL never hold a placeholder of the other lane (DR-072).

#### Scenario: Two withdrawals above the deposit
- **GIVEN** a prefix that deposits an amount, and one withdrawal in each lane, each allowed up to the balance
- **WHEN** generation builds plans from seeds 1 to 200
- **THEN** some plan SHALL hold two withdrawals that sum above the deposit

#### Scenario: Placeholders stay in their lane
- **GIVEN** a model whose refunds name a payment by placeholder
- **WHEN** generation builds two-lane plans from seeds 1 to 100
- **THEN** a lane refund SHALL name a payment of the prefix or of its own lane only, and every plan SHALL replay

### Requirement: The Schedule Is Drawn Into the Journal

Generation SHALL draw one schedule key per point of each lane-1 step, after every key of both lanes, in lane-1 slot order and then point order. A schedule of all zeros SHALL run the prefix, then all of lane 1, then all of lane 2 (DR-072, DR-080).

#### Scenario: The order of schedule keys
- **GIVEN** two-lane plans built from seeds 1 to 10
- **WHEN** a caller lists the keys in the order the engine drew them
- **THEN** the last keys SHALL be the schedule keys, by lane-1 slot and then point, and no schedule key SHALL come earlier

#### Scenario: A schedule of zeros
- **GIVEN** a two-lane journal whose schedule values are all 0
- **WHEN** `replay/2` executes it
- **THEN** the commands SHALL run in step key order: the prefix, lane 1, then lane 2

### Requirement: An Adapter May Yield

In a plan with two lanes, `execute/3` MAY return `{:yield, continuation}`. An answer that is neither `{:ok, events}`, `{:yield, continuation}` nor `{:error, reason}` SHALL fail the step with an `ArgumentError` that names the adapter and the answer. Events SHALL fold and checks SHALL run in the order steps complete, across lanes (DR-072).

#### Scenario: A bad answer
- **GIVEN** an adapter that answers `:done`, or yields something other than a one-argument function
- **WHEN** the run reaches that step
- **THEN** the failure's reason SHALL be `{:raise, %ArgumentError{}}` whose message names the adapter's `execute/3`, the three allowed shapes and the answer

#### Scenario: Completion order
- **GIVEN** one job in each lane, scheduled so that lane 2's job completes first
- **WHEN** `replay/2` executes the plan
- **THEN** the check SHALL see lane 2's job first, then both jobs

### Requirement: Lane Leaves Are Compared

The new engine SHALL compare every lane leaf with its prediction, as it does in the prefix. A wrong prediction inside a lane SHALL fail the run at the first lane leaf with `:events_differ` (DR-087).

#### Scenario: A wrong prediction in a lane
- **GIVEN** a simulator that predicts one field wrong, and a plan with no prefix and two lane steps per lane
- **WHEN** `run/1` runs
- **THEN** the run SHALL fail at a step of lane 1 or lane 2 with `:events_differ`, after one call

### Requirement: Overlapping Leaves Are Judged Against Every Order

When a lane-1 leaf overlaps a lane-2 leaf, the new engine SHALL accept the real events if any order of the overlapping leaves explains them, and SHALL fail when no order does (DR-087).

#### Scenario: Two overlapping writes
- **GIVEN** a correct system and two writes, one per lane, that overlap
- **WHEN** the system applies the writes at their start, or at their answer
- **THEN** no plan SHALL fail, and every plan's writes SHALL overlap

#### Scenario: A read no order explains
- **GIVEN** the same writes and a read that answers a value neither write wrote
- **WHEN** the run reaches the read
- **THEN** the run SHALL fail at the read with `:events_differ`, and `Failure.format/1` SHALL say that 2 orders were tried
