# New Engine Shrinking Specification

## Purpose

This spec covers the new engine, `PropertyDamage.Next`, which is unreleased and sits beside today's engine, `PropertyDamage.run/1`. Nothing here changes today's engine.

It defines how the new engine shrinks a failing plan: the search for a smaller plan that fails the same way, run by `run/1` after the first failing plan. The shrinker edits only the journal, and generation rebuilds each candidate plan from the edited journal.

Words used here: a shrink run is one candidate plan executed during the shrink. The original is the first failing plan, kept on the failure as `failure.original`. A difference is the reason `{:events_differ, leaf_key, predicted, real}`, and its kind is count (the number of events differs), module (an event's module differs) or fields (an event's fields differ).

Reference DRs: DR-069 (Shrinking on the Journal), DR-079 (Shrink Step Alternatives), DR-086 (Startup, Teardown and Listed Checks), DR-089 (Shrink Budget Default and Time Limit), DR-090 (A Shrink Holds Each Plan Once)

## Requirements

### Requirement: The Final Plan Is the Plan Its Journal Builds

The failure a shrink returns SHALL hold a journal that rebuilds exactly the failure's plan, and replaying that journal SHALL fail the same way (DR-069).

#### Scenario: A difference after a shrink
- **GIVEN** a system with a fault at the refund, and seeds 1, 2, 3, 5 and 8
- **WHEN** `run/1` fails and shrinks
- **THEN** the failure's journal SHALL rebuild the failure's plan, the reason SHALL be a difference at the refund, and a replay of the journal SHALL fail the same way

### Requirement: Shrinking Removes Steps

The shrinker SHALL remove steps from the journal while the plan keeps failing the same way. A shrunk plan SHALL hold no more steps than the original (DR-069).

#### Scenario: The fifth refund
- **GIVEN** a system that fails the fifth refund of one payment
- **WHEN** runs of 14 slots fail and shrink
- **THEN** each failure SHALL keep the reason `{:adapter_error, :fifth_refund}` at a refund step, hold at least five refunds, and hold no more steps than the original

### Requirement: An Integer Shrinks to Its Lower Bound First

The shrinker SHALL try an integer's lower bound first and then bisect, so that a failure that needs a value of at least N shrinks to exactly N (DR-069).

#### Scenario: An amount of at least 37
- **GIVEN** a system that fails any amount of 37 or more, and plans of one step
- **WHEN** `run/1` fails and shrinks
- **THEN** the shrunk plan's amount SHALL be exactly 37, and when the original amount was above 37 the first value tried SHALL be 1

### Requirement: A Shrink Is Deterministic

Two shrinks of the same run SHALL give the same final plan, journal, step and reason, and the same number of shrink runs (DR-069).

#### Scenario: The same seed twice
- **GIVEN** seeds 1, 2, 3 and 5 of a failing model
- **WHEN** each seed runs twice
- **THEN** both failures of a seed SHALL hold the same plan, journal, step, reason and number of shrink runs

### Requirement: The Original Stays on the Failure

A shrunk failure SHALL hold the original's plan, journal, step, reason and withdrawn slots, and keep the original's plan number and seed. With `shrink: false`, the run SHALL return the first failing plan with no shrink runs (DR-069).

#### Scenario: A shrunk failure
- **GIVEN** a seed that fails
- **WHEN** it runs once with `shrink: false` and once with shrinking
- **THEN** the shrunk failure's original SHALL equal the unshrunk failure's plan, journal, step, reason and withdrawn slots, with the same plan number and seed, and at least one shrink run

#### Scenario: shrink: false
- **GIVEN** seeds 1, 2 and 3 of a failing model
- **WHEN** `run/1` runs with `shrink: false`
- **THEN** the failure SHALL be plan 1, hold the steps `plan/3` builds from the seed, count 0 shrink runs, and its original SHALL equal it

### Requirement: The Run Budget

`max_shrink_runs` SHALL bound the candidate plans executed while shrinking, and the failure SHALL count each of them in its shrink runs. Without the option, a shrink SHALL be allowed more than 100 runs. The default budget is 500 runs (DR-089).

#### Scenario: A small budget
- **GIVEN** `max_shrink_runs: 1` or `max_shrink_runs: 3`
- **WHEN** a run fails and shrinks
- **THEN** the shrink runs SHALL be at most the budget, and SHALL equal the number of candidate plans the adapter executed

#### Scenario: The default budget
- **GIVEN** failing seeds whose shrinks need more than 100 runs
- **WHEN** they run without `max_shrink_runs`
- **THEN** every shrink SHALL end as `:done`, after more than 100 runs

### Requirement: A Time Limit Can Stop the Shrink

`max_shrink_time` SHALL stop the shrink once the time limit is reached, between shrink runs, so that no started command is cut. The failure SHALL record that the shrink ended on `:time`, and `Failure.format/1` SHALL end with a notice naming the time and `max_shrink_time` (DR-089).

#### Scenario: A limit of 55 ms
- **GIVEN** a test clock that advances 10 ms per plan execution, and `max_shrink_time: 55`
- **WHEN** a run fails and shrinks
- **THEN** the failure SHALL end on `:time` after 6 shrink runs at 60 ms, its last line SHALL be the notice "Shrinking stopped after 60 ms (max_shrink_time).", and its journal SHALL replay to the same failure

#### Scenario: No command is cut
- **GIVEN** `max_shrink_time: 40` and a budget of 1 000 runs
- **WHEN** failing seeds shrink
- **THEN** some shrinks SHALL end on `:time`, and every command the adapter started SHALL finish

### Requirement: A Difference Keeps Its Kind

The shrinker SHALL adopt a candidate only when its difference has the kind of the original's, so that a shrink passes only through plans of the kind it started from (DR-079).

#### Scenario: A count difference that becomes a fields difference
- **GIVEN** a system that answers a count difference for amounts of 50 and above and a fields difference from 10 to 49
- **WHEN** a run that first fails with a count difference shrinks
- **THEN** the final failure SHALL be a count difference at an amount of exactly 50, in a plan of one step

### Requirement: A Child of an Expanded Step Can Take Its Place

The shrinker SHALL try lifting a child of an expanded step into the step's place, so that a failure deep in an expansion shrinks to a plan with fewer levels. The shrink SHALL reach the same journal every time (DR-079).

#### Scenario: A refund that splits three levels deep
- **GIVEN** seeds whose first failing step holds a leaf three or more levels below the step
- **WHEN** the run shrinks
- **THEN** the final plan SHALL be the smallest one, its journal SHALL rebuild it with exactly its entries, and a second run SHALL give the same journal bytes and the same number of shrink runs

### Requirement: The Place of a Failure Is Kept

A failure at startup SHALL shrink to a plan of no steps that still fails at startup with the same reason. A failure at a step SHALL never be replaced by a failure at teardown (DR-086).

#### Scenario: A startup failure
- **GIVEN** a system that reports the wrong schema, and plans of 8 steps
- **WHEN** a run fails at startup and shrinks
- **THEN** the final plan SHALL hold no steps, fail at `:startup` with the original reason, and replay to the same

#### Scenario: A step failure among teardown failures
- **GIVEN** a model whose original failure is a check at a step, and whose smaller plans fail at teardown
- **WHEN** the run shrinks
- **THEN** the final failure SHALL still be the check at a step

### Requirement: A Shrink Always Ends

A shrink SHALL end on every plan, with `:done`, `:cap` or `:time`, and SHALL build a bounded number of plans between two shrink runs. Within one shrink, the shrinker SHALL hold a plan as the best at most once: an execution whose plan as run is the plan held, or a plan held earlier in the shrink, SHALL NOT be adopted (DR-090).

#### Scenario: A plan as run that equals the plan held
- **GIVEN** a model whose claim lists two outcomes, with contention, and seeds on which a block removal leaves a recorded outcome stale so that a candidate's plan as run equals the plan held
- **WHEN** each seed runs with the default options, with `max_shrink_runs: 25`, and with `max_shrink_time` on a test clock
- **THEN** every shrink SHALL return within the run budget, end as `:done`, `:cap` or `:time`, and its journal SHALL replay to the same failure (`test/property_damage/next/shrink_always_returns_test.exs`)

#### Scenario: An execution that always answers the plan held
- **GIVEN** a shrinker whose every execution answers the failure of the plan held, as the plan as run
- **WHEN** the shrinker searches with a budget of 25 runs
- **THEN** it SHALL return `:done` with the plan held, within the budget (`test/property_damage/next/shrink_search_unit_test.exs`)
