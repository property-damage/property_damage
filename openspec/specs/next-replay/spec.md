# New Engine Replay Specification

## Purpose

This spec covers the new engine, `PropertyDamage.Next`, which is unreleased and sits beside today's engine, `PropertyDamage.run/1`. Nothing here changes today's engine.

It defines how a journal is saved, loaded and replayed. `PropertyDamage.Next.Journal.to_binary/1` saves a journal, `Journal.from_binary/2` loads it, and `PropertyDamage.Next.replay/2` rebuilds the journal's plan, from the journal or from its saved binary, and executes it once.

Words used here: a journal is the record of every draw of a plan; it rebuilds its plan. A replay is one call of `replay/2`. A fresh VM is a BEAM node that has loaded PropertyDamage but not the model that wrote the journal.

Reference DRs: DR-069 (Shrinking on the Journal), DR-070 (Layers, Assigns and the Run Report), DR-071 (A Second Engine Through StreamData), DR-078 (Execute Step Leaves and Compare Events), DR-084 (Compare Events Always and maybe_external), DR-085 (List Outcomes and Follow the One Taken)

## Requirements

### Requirement: A Failing Journal Replays to the Same Failure

The journal of a failing run SHALL replay, as a struct or as its saved binary, to the identical plan, the same withdrawn slots, the same step and the same reason (DR-069).

#### Scenario: A seeded fault
- **GIVEN** a failing run's journal
- **WHEN** `replay/2` executes it, and executes the journal saved and loaded again
- **THEN** each replay SHALL fail with the same steps, withdrawn slots, step and reason as the run

#### Scenario: A difference
- **GIVEN** the journal of a run that failed with a difference
- **WHEN** `replay/2` executes the journal or its binary
- **THEN** each replay SHALL fail at the same step with the same reason
- **AND WHEN** the same journal replays on a model whose simulator is right
- **THEN** it SHALL pass

### Requirement: A Replay Sends What the Run Sent

A replay of a passing journal SHALL pass, and SHALL send the adapter the same calls as the run that built the plan, for a model with alternatives too (DR-078).

#### Scenario: A passing journal
- **GIVEN** the journal of a plan built from a seed
- **WHEN** `replay/2` executes it against a correct system
- **THEN** it SHALL return `{:ok, report}`

#### Scenario: A model with alternatives
- **GIVEN** a model whose steps may run as sequences
- **WHEN** `run/1` runs a seed and `replay/2` executes that seed's journal
- **THEN** the adapter SHALL receive the same calls both times

### Requirement: The Saved Format

`Journal.to_binary/1` SHALL save a journal in format version 4, and `Journal.from_binary/2` SHALL load it back equal. Loading SHALL refuse a binary saved in format version 1, 2 or 3, with a message that names the version found and version 4, and SHALL refuse a binary that is not a saved journal (DR-071, DR-085).

#### Scenario: Version 4
- **GIVEN** a journal
- **WHEN** `to_binary/1` saves it
- **THEN** the binary SHALL carry format version 4

#### Scenario: An older version
- **GIVEN** a binary saved in format version 1, 2 or 3
- **WHEN** `from_binary/2` loads it
- **THEN** it SHALL raise with a message naming that version and "version 4"

#### Scenario: Not a journal
- **GIVEN** the binary `"not a journal"`, or a term binary that is no saved journal
- **WHEN** `from_binary/2` loads it
- **THEN** it SHALL raise

#### Scenario: A round trip
- **GIVEN** plans built from random seeds with 1 to 25 slots
- **WHEN** each journal is saved and loaded
- **THEN** the loaded journal SHALL equal the saved one, and SHALL rebuild the same steps and withdrawn slots

### Requirement: A Journal Loads in a Fresh VM

A journal that names only atoms of PropertyDamage SHALL load in a fresh VM without the model. A journal that names the model's atoms SHALL load once `model:` is given, and without it the refusal SHALL say that an atom is not yet loaded in this VM and point to `model:` (DR-071).

#### Scenario: Only atoms of PropertyDamage
- **GIVEN** a journal whose entries name only atoms of PropertyDamage
- **WHEN** a fresh VM loads its binary
- **THEN** the loaded journal SHALL equal the saved one

#### Scenario: The model's atoms
- **GIVEN** a journal whose entries name atoms of the model
- **WHEN** a fresh VM loads its binary without `model:`
- **THEN** it SHALL raise `ArgumentError` saying "not yet loaded in this VM" and naming `model:`
- **AND WHEN** the fresh VM loads it with `model:`
- **THEN** the loaded journal SHALL equal the saved one

### Requirement: Layers and the Fingerprint

A shrunk failure whose steps carry assigns SHALL replay from its binary to the same failure. A journal replayed on a model that gained or lost a layer changing a weight or the assign keys SHALL be refused, and a layer that changes only the value of a command option SHALL replay as built (DR-070).

#### Scenario: Assigns in a binary
- **GIVEN** a shrunk failure whose steps carry assigns
- **WHEN** `replay/2` executes its saved binary
- **THEN** the replay SHALL fail with the same reason, at the same step, with the same steps

#### Scenario: A layer gained or lost
- **GIVEN** a journal recorded on a base model
- **WHEN** it replays on the model with an added layer that changes a weight, or with a layer removed
- **THEN** `replay/2` SHALL raise `ModelChangedError`, and the adapter SHALL execute no command

#### Scenario: A layer that changes only an option's value
- **GIVEN** a journal recorded on a base model
- **WHEN** it replays on the model with a layer that changes only a command option's value
- **THEN** the replay SHALL pass, and the plan SHALL hold the same step specs as on the base model

### Requirement: A Replay Raises What a Run Raises

`replay/2` SHALL raise the acknowledgment errors that `run/1` raises: an acknowledgment of a key the step did not set SHALL raise `AcknowledgedUnsetAssignError` out of `replay/2` (DR-070).

#### Scenario: An unset acknowledgment
- **GIVEN** a journal of a model whose steps set only `:delay`, and an adapter that acknowledges `:retry`
- **WHEN** `replay/2` executes it
- **THEN** it SHALL raise `AcknowledgedUnsetAssignError`
