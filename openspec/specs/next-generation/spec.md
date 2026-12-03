# New Engine Generation Specification

## Purpose

This spec covers the new engine, `PropertyDamage.Next`, which is unreleased and sits beside today's engine, `PropertyDamage.run/1`. Nothing here changes today's engine.

It defines how the new engine builds a plan: from a seed, or from a journal, without executing anything. `PropertyDamage.Next.plan/3` is the public entry point; `run/1` and `replay/2` build their plans the same way.

Words used here: a plan is the list of steps the new engine draws for one execution, and a step is one member of a plan. A slot is a step's place in the plan, and its step key is `{lane, slot}`. A journal is the record of every draw of a plan, one entry per draw, keyed by where generation made the draw; a journal rebuilds its plan. A simulator predicts the events of each command, and an outcome is one list of events a simulator predicts for a command.

Reference DRs: DR-068 (Descriptions and Drawing), DR-069 (Shrinking on the Journal), DR-070 (Layers, Assigns and the Run Report), DR-077 (Generate Step Alternatives), DR-085 (List Outcomes and Follow the One Taken)

## Requirements

### Requirement: A Seed Fixes the Plan

A plan built from a seed SHALL be the same every time the same seed and options build it, and its journal SHALL record that seed. Different seeds SHOULD build different plans (DR-068).

#### Scenario: The same seed builds the same plan
- **GIVEN** a model and the seeds 1 to 20
- **WHEN** `plan/3` builds a plan from each seed twice
- **THEN** both builds of each seed SHALL be equal
- **AND** the plans of the 20 seeds SHALL NOT all hold the same steps

#### Scenario: The journal records the seed
- **GIVEN** a model
- **WHEN** `plan/3` builds a plan from seed 17
- **THEN** the plan's journal SHALL record seed 17

### Requirement: A Journal Entry Fixes One Draw

Generation SHALL key each draw by where it made the draw, so that an edited journal entry changes the rebuilt plan at that key and nowhere else. In a plan with one lane, every key SHALL start with `{0, slot}`, slots counted from 1 (DR-068).

#### Scenario: Keys of a one-lane plan
- **GIVEN** plans of 12 slots built from seeds 1 to 10
- **WHEN** a caller reads the keys of each journal
- **THEN** every key SHALL start with `{0, slot}`, with `slot` in `1..12`

#### Scenario: An edited entry
- **GIVEN** a plan whose first step's command has a `count` field drawn under the key `{{0, 1}, :command, :count}`
- **WHEN** that entry is replaced with another value and `plan/3` rebuilds the plan from the edited journal
- **THEN** the first command SHALL hold the new `count`, the fields that read it SHALL follow it, its other drawn fields SHALL keep their values, and every later step SHALL be unchanged

### Requirement: The Pick Follows when: and the Weights

At each slot, generation SHALL pick a step spec only from those whose `when:` holds on the predicted state, and SHALL pick among them by weight. A slot where no step spec is eligible SHALL yield no step and no journal entry (DR-070).

#### Scenario: when: decides eligibility
- **GIVEN** a model whose `Refund` needs a payment and whose `Pay` needs nothing
- **WHEN** generation builds plans from seeds 1 to 20
- **THEN** the first step of every plan SHALL be a `Pay`

#### Scenario: Weights decide the pick
- **GIVEN** a model that weighs `Probe` far above `Plain`
- **WHEN** generation builds plans from seeds 1 to 20
- **THEN** `Plain` SHALL be drawn at least once, and `Probe` SHALL be drawn more than three times as often

#### Scenario: No eligible step spec
- **GIVEN** a model whose only step spec is never eligible
- **WHEN** generation builds a plan
- **THEN** the plan SHALL hold no step, its journal no entry, and its withdrawn list nothing

### Requirement: A Value Is Drawn, Plain, or Refused

A value in a command's generator map SHALL be drawn when it is a generator, a `from/2` or a mint marker. A plain value, such as a number, SHALL reach the command as it is, with no journal entry. A bare range SHALL raise `ArgumentError` at the first draw, naming the command module and the field. A mint field SHALL record no journal entry, and the plan SHALL hold the mint marker (DR-069, DR-077).

#### Scenario: A number
- **GIVEN** a command whose generator map gives `amount: 5`
- **WHEN** generation builds a plan
- **THEN** every such command SHALL hold `amount: 5`, and the journal SHALL hold no entry for that field

#### Scenario: A bare range
- **GIVEN** a command whose generator map gives a range for `amount`
- **WHEN** generation makes the first draw
- **THEN** it SHALL raise `ArgumentError`, and the message SHALL name the command module and `:amount`

#### Scenario: A mint field
- **GIVEN** a `Pay` command whose `idempotency_key` is a mint field
- **WHEN** generation builds a plan
- **THEN** each `Pay` SHALL hold a `PropertyDamage.Mint` marker, and the journal SHALL hold no entry for that field

### Requirement: A Pick No Longer Offered Withdraws Its Slot

When a journal's stored pick is no longer offered at its slot, generation SHALL withdraw that slot: no step, and generation goes on with the later slots. The plan SHALL list the withdrawn slot with its step spec (DR-069).

#### Scenario: A refund whose payment is gone
- **GIVEN** a journal that pays twice and then refunds, edited so that slot 1 holds the refund
- **WHEN** `plan/3` rebuilds the plan
- **THEN** no step SHALL have key `{0, 1}`, the step at `{0, 2}` SHALL equal the original second step, later slots SHALL still hold steps, and the withdrawn list SHALL name `{0, 1}` and `Refund`

### Requirement: A Journal Belongs to One Spec List

A journal SHALL carry the fingerprint of the model's step spec list. Building or replaying a journal on a model with a changed step spec list SHALL raise `PropertyDamage.Next.ModelChangedError`, and `replay/2` SHALL raise it before the adapter is called (DR-070).

#### Scenario: A changed spec list
- **GIVEN** a journal built on a model
- **WHEN** `plan/3` rebuilds it on a model with a heavier weight, a reordered spec list or an added step spec
- **THEN** it SHALL raise `ModelChangedError`

#### Scenario: Nothing runs on a changed model
- **GIVEN** a journal built on a model
- **WHEN** `replay/2` executes it on a model with a changed spec list
- **THEN** it SHALL raise `ModelChangedError`, and the adapter SHALL receive no command

### Requirement: The Assumed Outcome

A simulator MAY list several outcomes with `PropertyDamage.Next.outcomes/1`. Generation SHALL assume, for each leaf, the outcome the journal records for it, or the first listed when it records none, and the predicted state, the gates and the later draws SHALL follow the assumed outcome. Generation SHALL raise, naming the command module, for an empty list of outcomes and for two outcomes equal as predictions (DR-085).

#### Scenario: A plan from a seed
- **GIVEN** a simulator that lists two outcomes for `Ask`
- **WHEN** `plan/3` builds plans from seeds 1 to 10
- **THEN** every `Ask` leaf SHALL predict the first outcome, and the predicted state SHALL follow it

#### Scenario: A journal that records outcome 2
- **GIVEN** a journal whose entry for an `Ask` leaf is edited to record outcome 2
- **WHEN** `plan/3` rebuilds the plan
- **THEN** that leaf SHALL predict the second outcome, its step SHALL gain the leaf that the second outcome's gate allows, and later draws SHALL read the state of the second outcome

#### Scenario: Refused listings
- **GIVEN** a simulator that returns `outcomes([])`, or two outcomes equal as predictions
- **WHEN** `plan/3` builds a plan
- **THEN** it SHALL raise, and the message SHALL name the command module
- **AND** a simulator that lists one outcome, or two different ones, SHALL plan

### Requirement: A Dependent Field That Returns a StreamData Generator

A `from/2` field whose function returns a StreamData generator SHALL be drawn from that generator, with one warning per site per call that names the command module and the field. With `dependent_stream_data: :raise`, generation SHALL raise at the first draw, naming the site (DR-068).

#### Scenario: The default warns
- **GIVEN** a `from/2` field whose function returns a StreamData generator
- **WHEN** `plan/3` builds a plan of 6 steps
- **THEN** the plan SHALL hold 6 steps, and the log SHALL hold exactly one warning that names the command module and the field

#### Scenario: Raise mode
- **GIVEN** the same field and the option `dependent_stream_data: :raise`
- **WHEN** `plan/3` builds a plan
- **THEN** it SHALL raise, and the message SHALL name the command module and the field
