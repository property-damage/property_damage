# New Engine Failure and Run Report Specification

## Purpose

This spec covers the new engine, `PropertyDamage.Next`, which is unreleased and sits beside today's engine, `PropertyDamage.run/1`. Nothing here changes today's engine.

It defines what a run of the new engine returns: the failure of a failing run, with the text `PropertyDamage.Next.Failure.format/1` prints for it, and the run report, `%PropertyDamage.Next.Report{}`, with the counts a run gathers. A passing run returns `{:ok, report}`; a failing run returns `{:error, failure}`, and the failure carries the run report.

Words used here: a failure is the `%PropertyDamage.Next.Failure{}` of a failing run. The run report is `%PropertyDamage.Next.Report{}` and its `format/1` text. A layer is a function given to `StepSpec.rewrite/2`. A withdrawn slot is a slot whose stored pick is no longer offered when a journal rebuilds its plan.

Reference DRs: DR-069 (Shrinking on the Journal), DR-070 (Layers, Assigns and the Run Report), DR-085 (List Outcomes and Follow the One Taken), DR-086 (Startup, Teardown and Listed Checks), DR-088 (Failure Names the Command and Lists Lane Commands)

## Requirements

### Requirement: The First Line Names the Command That Was Sent

The first line of `Failure.format/1` SHALL name the failing step and the short name of the failing command, then the reason. For a step that is one command, the line SHALL read `Failed at step KEY (Command): REASON`. For a failing leaf whose key differs from its step's key, the line SHALL read `Failed at leaf LEAF of step KEY (Command): REASON` (DR-088).

#### Scenario: A step that is one command
- **GIVEN** a system that declines a refund
- **WHEN** the run fails at the refund step
- **THEN** the first line SHALL be `Failed at step {0, N} (Refund): {:adapter_error, :refund_declined}`, with the refund's step key

#### Scenario: A leaf of a step
- **GIVEN** a step that runs as an authorization and a capture, and a system that declines the capture
- **WHEN** the run fails at the capture
- **THEN** the first line SHALL name the capture's leaf key, the step's key, `(Capture)` and the reason

### Requirement: A Raise Prints by Its Message

When the reason is a raise, the first line SHALL end with `raised MODULE: MESSAGE`, the exception's module and its message on one line, and SHALL hold no inspected exception struct (DR-088).

#### Scenario: A KeyError in the system
- **GIVEN** a system that raises `KeyError` at a refund
- **WHEN** the run fails
- **THEN** the first line SHALL be `Failed at step KEY (Refund): raised KeyError: ` followed by the exception's message, and SHALL NOT contain `%KeyError{`

### Requirement: Startup and Teardown Failures Have Their Own Lines

A failure at startup SHALL start with `Failed at startup, before the first step: REASON`, and a failure at teardown with `Failed at teardown, after the last step: REASON`. Both texts SHALL go on with the steps (DR-086).

#### Scenario: A startup failure
- **GIVEN** a startup check that fails
- **WHEN** `Failure.format/1` prints the failure
- **THEN** the first line SHALL be the startup line, and the text SHALL hold a `Steps` line and a `Shrink runs: 0` line

#### Scenario: A teardown failure
- **GIVEN** a teardown check that fails
- **WHEN** `Failure.format/1` prints the failure
- **THEN** the first line SHALL be the teardown line, and the text SHALL hold a `Steps` line

### Requirement: Lane Commands Are Listed in Run Order

When a plan with two lanes fails at a lane command, `Failure.format/1` SHALL list the lane commands in the order the system received them and SHALL mark the failing command. When more than 50 lane commands were sent, the list SHALL leave out the earliest, say how many it left out, and list the last 21. A plan with one lane SHALL print no such list (DR-088).

#### Scenario: A stale capture in two lanes
- **GIVEN** a two-lane plan that fails at a capture
- **WHEN** `Failure.format/1` prints the failure
- **THEN** the list SHALL hold the lane commands in the order the system received them, and SHALL mark the capture the system answered with the error

#### Scenario: Many lane commands
- **GIVEN** two-lane plans that send more than 50 lane commands before they fail
- **WHEN** `Failure.format/1` prints the failure
- **THEN** the list SHALL be 22 lines: the line `... N earlier commands left out`, then 21 commands

#### Scenario: One lane
- **GIVEN** a one-lane plan that fails at a capture
- **WHEN** `Failure.format/1` prints the failure
- **THEN** the lines after the first SHALL be `Steps`, one line per step and per leaf, and `Shrink runs: 0`, with no list of lane commands

### Requirement: Every Run Has a Run Report

A passing run SHALL return `{:ok, report}`, a `%PropertyDamage.Next.Report{}` that counts its plans. A failing run's failure SHALL carry the run report, and the report's withdrawn slots SHALL equal the failure's (DR-070).

#### Scenario: A passing run
- **GIVEN** a model that passes and `max_plans: 2`
- **WHEN** `run/1` runs
- **THEN** it SHALL return `{:ok, report}` with `plans: 2`

#### Scenario: A failing run
- **GIVEN** a model with a seeded fault
- **WHEN** `run/1` fails
- **THEN** the failure SHALL carry a `Report`, whose withdrawn slots equal the failure's

### Requirement: The Report Lists the Layers

The run report SHALL list each layer in the order `rewrite/2` applied it, with the number of step specs it changed (DR-070).

#### Scenario: Two layers
- **GIVEN** a model built with two layers, the first changing no step spec and the second changing one
- **WHEN** the run passes
- **THEN** `report.layers` SHALL list the first layer with 0 step specs changed, then the second with 1

### Requirement: The Report Lists Step Specs Never Drawn

The run report SHALL list each step spec that no plan drew, as `:never_eligible` when its `when:` held at no slot and as `:never_chosen` when it held at some slot but the weights never picked it. With `never_drawn: :fail`, a run that would pass SHALL fail with the reason `{:never_drawn, rows}` and no plan (DR-070).

#### Scenario: Never eligible
- **GIVEN** a model with no `Pay` step spec, so the `when:` of `Refund` holds at no slot
- **WHEN** the run passes
- **THEN** the report SHALL list `Refund` as `:never_eligible`, and its text SHALL say "never eligible"

#### Scenario: Never chosen
- **GIVEN** a rare step spec and a seed that never picks it
- **WHEN** the run passes
- **THEN** the report SHALL list it as `:never_chosen`, and its text SHALL say "never chosen"

#### Scenario: never_drawn: :fail
- **GIVEN** the same seed and `never_drawn: :fail`
- **WHEN** the run ends
- **THEN** it SHALL fail with `{:never_drawn, rows}` and `plan: nil`, the rows naming the step spec

### Requirement: The Report Counts Listed Outcomes

For each command whose simulator listed outcomes, the run report SHALL count, per listed outcome, the leaves that matched it in the journals as run, and `Report.format/1` SHALL print the command, the outcome's index, its events and its count (DR-085).

#### Scenario: A wheel of three outcomes
- **GIVEN** a simulator that lists three outcomes for a command
- **WHEN** the run passes over several seeds
- **THEN** the report's outcome rows SHALL equal a recount of the journals as run, and the text SHALL print each row

### Requirement: The Report Counts Assigns

The run report SHALL count, per adapter, command and assign key, the executed steps that set the assign to a truthy value and the acknowledgments the adapter made. The counts SHALL leave out the shrink's candidate plans (DR-070).

#### Scenario: Two assigns, one acknowledged
- **GIVEN** steps that set `:delay` and `:retry`, an adapter that acknowledges only `:retry`, and `ignored_assigns: [:delay]`
- **WHEN** the run passes
- **THEN** both keys SHALL count every step run as set, `:delay` SHALL count 0 acknowledged, and `:retry` SHALL count every step run as acknowledged

#### Scenario: Shrink candidates
- **GIVEN** a failing run
- **WHEN** it runs once without shrinking and once with
- **THEN** both failures SHALL carry the same assign counts

### Requirement: A Failure Lists Its Withdrawn Slots

A failure SHALL list each withdrawn slot of its plan, with its key and its command module (DR-069, DR-070).

#### Scenario: A refund withdrawn at slot 1
- **GIVEN** a journal whose slot 1 holds a refund no longer offered, and a system with a fault
- **WHEN** `replay/2` executes it and fails
- **THEN** the failure's withdrawn list SHALL name `{0, 1}` and `Refund`
