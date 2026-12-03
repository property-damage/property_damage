# New Engine Execution Specification

## Purpose

This spec covers the new engine, `PropertyDamage.Next`, which is unreleased and sits beside today's engine, `PropertyDamage.run/1`. Nothing here changes today's engine.

It defines how `PropertyDamage.Next.run/1` executes a plan against the system under test: the calls the adapter receives, the comparison of real events with predicted events after every leaf, the checks, listed outcomes, and the assigns an adapter acknowledges. Plans with two lanes are in the spec `next-lanes`.

Words used here: an adapter sends commands to the system under test, called the system below. A leaf is a command the new engine sends; a step without alternatives is its own one leaf. The comparison is the check of real events against predicted events after every leaf. A check is an `@check` function of a projection. An assign is a value drawn beside a command and sent to the adapter with it, which the adapter acknowledges with `PropertyDamage.Next.Runtime.ack/2`. A failure is the `%PropertyDamage.Next.Failure{}` a failing run returns.

Reference DRs: DR-069 (Shrinking on the Journal), DR-070 (Layers, Assigns and the Run Report), DR-075 (One Run per Plan), DR-078 (Execute Step Leaves and Compare Events), DR-084 (Compare Events Always and maybe_external), DR-085 (List Outcomes and Follow the One Taken), DR-086 (Startup, Teardown and Listed Checks), DR-088 (Failure Names the Command and Lists Lane Commands)

## Requirements

### Requirement: A Plan Runs Once

The new engine SHALL execute each plan once: one adapter setup and one adapter teardown per plan (DR-075).

#### Scenario: Three plans
- **GIVEN** a model that passes
- **WHEN** `run/1` runs with `max_plans: 3`
- **THEN** the report SHALL count 3 plans, the adapter SHALL record 3 executions, and each execution SHALL have been torn down

### Requirement: One Call per Leaf

The adapter SHALL receive one call per leaf, in the plan's leaf order, each with the leaf's command and the assigns merged down to it. The drawn command of a step that runs as a sequence SHALL never be sent (DR-078).

#### Scenario: The calls are the leaves
- **GIVEN** a model whose `Pay` may run as an authorization and a capture
- **WHEN** `run/1` runs a seed that draws such a step
- **THEN** the adapter's calls SHALL equal the plan's leaves in order, each with the leaf's command and assigns

#### Scenario: The drawn payment is not sent
- **GIVEN** the same model
- **WHEN** a step drawn as `Pay` runs as an authorization and a capture
- **THEN** the adapter SHALL receive no `Pay` for that step, and the number of `Pay` commands sent SHALL equal the number of `Pay` leaves

### Requirement: Real Values Reach the System

A command field that names a value an earlier leaf's real events minted SHALL be sent with the real value. No value internal to PropertyDamage SHALL reach the adapter, in a command or in its assigns. A mint marker SHALL be sent as a concrete value, fresh in each execution of the same journal (DR-069, DR-078).

#### Scenario: A capture receives the minted authorization
- **GIVEN** a step that runs as an authorization and a capture of that authorization
- **WHEN** the system answers the authorization with a minted id
- **THEN** the capture SHALL be sent that id, as a binary

#### Scenario: Nothing internal reaches the adapter
- **GIVEN** the journals of seeds 1 to 10
- **WHEN** each is executed
- **THEN** no command and no assigns the adapter receives SHALL hold a term internal to PropertyDamage

#### Scenario: A mint is fresh per execution
- **GIVEN** one journal whose commands carry mint fields
- **WHEN** it is executed twice
- **THEN** every minted value SHALL be a UUID string, the values of one execution SHALL be distinct, the two executions SHALL share no value, and the calls SHALL be otherwise equal

### Requirement: The Comparison Runs After Every Leaf

The new engine SHALL compare the real events of every leaf with its predicted events, with no option to turn the comparison off. A difference SHALL fail the run with the reason `{:events_differ, leaf_key, predicted, real}`. `run/1` SHALL refuse the option `compare_events:` exactly as it refuses an unknown key. A leaf whose adapter call fails SHALL fail with that call's reason, not with a difference (DR-078, DR-084).

#### Scenario: A field predicted wrong
- **GIVEN** a simulator that predicts one field of an event wrong
- **WHEN** `run/1` runs
- **THEN** the run SHALL fail at step `{0, 1}` with `:events_differ`, holding the leaf's predicted events and its real events, and the difference SHALL be of kind fields

#### Scenario: One event too many
- **GIVEN** a simulator that predicts one event more than the system answers
- **WHEN** `run/1` runs
- **THEN** the run SHALL fail with `:events_differ`, and the difference SHALL be of kind count

#### Scenario: The right simulator
- **GIVEN** a simulator that predicts every event right
- **WHEN** `run/1` runs 20 plans
- **THEN** all 20 plans SHALL pass, with every leaf compared

#### Scenario: The removed option
- **GIVEN** a run given `compare_events: true` or `compare_events: false`
- **WHEN** `run/1` validates its options
- **THEN** it SHALL raise `ArgumentError` with the message it gives for an unknown key

#### Scenario: A failing call
- **GIVEN** an adapter that answers `{:error, :refused}` or raises at the first leaf
- **WHEN** `run/1` runs
- **THEN** the failure's reason SHALL be `{:adapter_error, :refused}` or `{:raise, exception}`, not a difference

### Requirement: A Field Marked external() Must Be Minted

A field marked `external()` SHALL differ when the system answers `nil` for it. A field marked `maybe_external()` SHALL accept `nil`, and a later command that names it SHALL be sent `nil` (DR-084).

#### Scenario: external() answered nil
- **GIVEN** a field `at` marked `external()`
- **WHEN** the system answers `at: nil`
- **THEN** the run SHALL fail at that leaf with `:events_differ`, the prediction holding a placeholder for `at`, and the difference SHALL be of kind fields

#### Scenario: maybe_external() answered nil
- **GIVEN** a ticket field marked `maybe_external()`
- **WHEN** the system answers `ticket: nil` and a later command redeems the ticket
- **THEN** the run SHALL pass, and every redeem SHALL be sent `nil`

### Requirement: A Run Follows the Outcome the System Took

When a leaf's simulator listed outcomes, the leaf SHALL match if its real events equal any listed outcome. If they equal another outcome than the assumed one, the run SHALL record the first such in listed order in the journal and rebuild the rest of the plan from it, and no leaf SHALL be sent twice. A leaf whose real events match no listed outcome SHALL fail with the assumed outcome as its prediction, and the failure text SHALL say that the real events match none of the listed outcomes (DR-085).

#### Scenario: Several other outcomes match
- **GIVEN** a simulator that lists three outcomes for `Ask`, of which the second and the third both match the system's answer
- **WHEN** `replay/2` executes a plan of that model
- **THEN** the journal as run SHALL record outcome 2 for each such leaf

#### Scenario: No leaf is sent twice
- **GIVEN** models whose leaves take other listed outcomes
- **WHEN** they run over several seeds
- **THEN** other outcomes SHALL be taken, and no leaf SHALL be sent more than once

#### Scenario: No listed outcome matches
- **GIVEN** a simulator that lists two outcomes and a system that answers an event neither outcome holds
- **WHEN** the run reaches that leaf
- **THEN** it SHALL fail with `:events_differ` at that leaf, the prediction SHALL be the first outcome, and `Failure.format/1` SHALL print the line about the listed outcomes

### Requirement: Checks Run per Leaf

A check scheduled on a command SHALL run once after each leaf of that command, and never for a drawn command that was not sent (DR-078).

#### Scenario: A check on Capture and Pay
- **GIVEN** a check scheduled on `Capture` and `Pay`, and steps drawn as `Pay` that run as an authorization and a capture
- **WHEN** the run executes
- **THEN** the check SHALL run exactly once per `Capture` or `Pay` command sent, in the order sent

### Requirement: Startup and Teardown Checks

A check with `at: :startup` SHALL run once per execution, after the adapter's setup and before the first leaf, on the initial state. A check with `at: :teardown` SHALL run once per execution whose leaves all succeeded, after the last leaf and before the adapter's teardown, on the final state. An execution whose command failed SHALL run no teardown check (DR-086).

#### Scenario: Startup
- **GIVEN** a model with a startup check
- **WHEN** a plan runs
- **THEN** the check SHALL run once, after setup and before the first execute, on the projection's initial state

#### Scenario: Teardown
- **GIVEN** a model with a teardown check
- **WHEN** a plan runs and passes
- **THEN** the check SHALL run once, after the last execute and before the adapter's teardown, on the final state

#### Scenario: A failed command
- **GIVEN** a model with a teardown check and a system that fails a command
- **WHEN** the plan runs
- **THEN** the run SHALL fail, no teardown check SHALL run, and the adapter's teardown SHALL run once

### Requirement: A Failing Leaf Fails Its Step

An adapter error or a raise at any leaf SHALL fail the run at the leaf's step, with the adapter's reason or the exception as the reason (DR-078).

#### Scenario: An adapter error at the second leaf
- **GIVEN** a step that runs as an authorization and a capture, and a system that declines the capture
- **WHEN** the run reaches the capture
- **THEN** the failure's step SHALL be that step's key, and its reason SHALL be `{:adapter_error, :capture_declined}`

#### Scenario: An adapter that raises
- **GIVEN** an adapter that raises at a refund
- **WHEN** the run reaches the refund
- **THEN** the failure's reason SHALL be `{:raise, exception}` holding the exception, and the failure's step SHALL be the refund's step

### Requirement: Assigns and Their Acknowledgment

The adapter SHALL receive each assign with its command, and no simulator or projection SHALL see an assign's value. `Runtime.ack/2` SHALL return `:ok` at a step that set the key, and SHALL raise `ArgumentError` outside a step. An acknowledgment of a key the step did not set SHALL raise `AcknowledgedUnsetAssignError` out of the run, naming the key and the keys the step set. A first argument of `Runtime.ack/2` that is no runtime SHALL raise `AcknowledgedWithoutRuntimeError` out of the run, and no execution SHALL follow. `ignored_assigns:` naming a key no step spec sets SHALL raise `ArgumentError` before the first plan (DR-070, DR-088).

#### Scenario: The assign stays out of the model
- **GIVEN** a step spec with the assign `:secret`
- **WHEN** the run executes
- **THEN** the adapter SHALL receive the assign's value, and nothing the simulator or the projections saw SHALL mention it

#### Scenario: Acknowledgment at a step and outside one
- **GIVEN** an adapter that acknowledges the key its step set
- **WHEN** the run executes
- **THEN** the run SHALL pass
- **AND WHEN** `Runtime.ack/2` is called outside a step
- **THEN** it SHALL raise `ArgumentError` saying "outside a step"

#### Scenario: An unset acknowledgment
- **GIVEN** a step that sets only `:delay` and an adapter that acknowledges `:retry`
- **WHEN** the run executes
- **THEN** it SHALL raise `AcknowledgedUnsetAssignError` with key `:retry` and assigns `[:delay]`

#### Scenario: A wrong runtime
- **GIVEN** an adapter that hands its own context to `Runtime.ack/2`
- **WHEN** `run/1` runs
- **THEN** it SHALL raise `AcknowledgedWithoutRuntimeError`, after one setup and with no execution after the raise

#### Scenario: An ignored key no step spec sets
- **GIVEN** `ignored_assigns: [:retyr]` and no step spec that sets `:retyr`
- **WHEN** `run/1` starts
- **THEN** it SHALL raise `ArgumentError` naming `:retyr`
