# New Engine Model Specification

## Purpose

This spec covers the new engine, `PropertyDamage.Next`, which is unreleased and sits beside today's engine, `PropertyDamage.run/1`. Nothing here changes today's engine.

It defines the model of the new engine: the step specs a model lists in `steps/0`, the alternatives a step spec may hold, the two operations that change step specs (`rewrite/2` and `merge/2`), the scope every step spec function receives, and the gates an entry may carry.

Words used here: a step spec is one member of `steps/0` after `PropertyDamage.Next.StepSpec.normalize/1`, a command module with its weight, `when:`, `fields:` and `assigns:`. An alternative is one way to run a drawn step: the drawn command as it is (`parent()`), or a sequence of entries. An entry is one member of a sequence. A leaf is a command the new engine sends; a step without alternatives is its own one leaf.

Reference DRs: DR-070 (Layers, Assigns and the Run Report), DR-076 (Step Spec Alternatives), DR-077 (Generate Step Alternatives), DR-082 (One Verb for a Step Spec), DR-083 (One Scope and Entry Gates), DR-087 (Lane Leaves Predicted in Run Order and Compared)

## Requirements

### Requirement: Normalizing Step Specs

`StepSpec.normalize/1` SHALL turn a bare command module into a step spec with weight 1, no `when:`, no `fields:`, no assigns and an empty history. It SHALL refuse a module that is not a command module, and the error SHALL name that module (DR-076).

#### Scenario: A bare module takes the defaults
- **GIVEN** a model whose `steps/0` lists the bare command module `Pay`
- **WHEN** `StepSpec.normalize/1` normalizes it
- **THEN** the step spec SHALL have command `Pay`, weight 1, `when:` nil, `fields:` nil, assigns `%{}` and history `[]`

#### Scenario: A module that is not a command module
- **GIVEN** a list that names a module which does not `use PropertyDamage.Next.Command`
- **WHEN** `StepSpec.normalize/1` normalizes it
- **THEN** it SHALL raise, and the message SHALL name that module

### Requirement: Two Operations Change Step Specs

`StepSpec.rewrite/2` and `StepSpec.merge/2` SHALL be the only exported functions that change step specs. `rewrite/2` SHALL apply a function to every step spec and record the function in the history of each step spec it changed. A function given to `rewrite/2` that returns something other than a step spec or a list SHALL raise, naming the function (DR-070, DR-082).

#### Scenario: The removed functions are gone
- **GIVEN** the module `PropertyDamage.Next.StepSpec`
- **WHEN** a caller checks its exports
- **THEN** `merge/2` and `rewrite/2` SHALL be exported, and the removed functions such as `transform/2` and `assign/3` SHALL NOT be

#### Scenario: rewrite/2 records the function
- **GIVEN** step specs for `Pay` and `Refund`, and a function that changes only `Pay`
- **WHEN** `rewrite/2` applies it
- **THEN** the history of the `Pay` step spec SHALL mention the function, and the `Refund` step spec SHALL keep its fields

#### Scenario: A function that returns no step spec
- **GIVEN** a function that returns a value which is neither a step spec nor a list
- **WHEN** `rewrite/2` applies it
- **THEN** it SHALL raise, and the message SHALL name the function

### Requirement: merge/2 Sets Fields and Assigns

`StepSpec.merge/2` SHALL set fields with `fields:` and assigns with `assigns:`. A `fields:` map SHALL merge into the fields the step spec already has, the later keys winning (DR-087). `merge/2` SHALL refuse, at the call, a `fields:` key the command does not have and an assign that is not a generator, naming the key (DR-082).

#### Scenario: Fields merge, the later keys winning
- **GIVEN** a step spec with `fields: %{a: 1, b: 2}`
- **WHEN** `merge(spec, fields: %{b: 3})` runs
- **THEN** the step spec's fields SHALL be `%{a: 1, b: 3}`

#### Scenario: An unknown field key
- **GIVEN** a step spec for a command with the field `amount`
- **WHEN** `merge/2` sets `fields: %{amout: ...}`
- **THEN** it SHALL raise at the call, and the message SHALL name `amout`

#### Scenario: An assign that is not a generator
- **GIVEN** a step spec
- **WHEN** `merge/2` sets the assign `:note` to a constant such as `5` or `"text"`
- **THEN** it SHALL raise `ArgumentError`, and the message SHALL name the assign `:note` and say it expected a generator

### Requirement: Alternatives

A function given to `rewrite/2` MAY return a list, and the list SHALL become the alternatives of the step spec it was given. `parent()` alone SHALL be the drawn command as it is, with weight 1. A sequence in a tuple SHALL take `weight:`, `when:` and `shared:` from the tuple. An empty list SHALL raise when the model loads (DR-076).

#### Scenario: parent() alone
- **GIVEN** a function that returns `[parent(), sequence]` for `Pay`
- **WHEN** `rewrite/2` applies it
- **THEN** the first alternative SHALL be the drawn command, with weight 1, no `when:` and no `shared:`

#### Scenario: A sequence's tuple
- **GIVEN** a function that returns `[parent(), {[{Refund, []}], weight: 2, when: gate, shared: shared}]`
- **WHEN** `rewrite/2` applies it
- **THEN** the second alternative SHALL have weight 2, the `when:` gate and the `shared:` map

#### Scenario: An empty list
- **GIVEN** a function that returns `[]`
- **WHEN** `rewrite/2` applies it
- **THEN** it SHALL raise `ArgumentError`

### Requirement: One Scope for Every Step Spec Function

Every function given to `when:`, `fields:` or `shared:` SHALL take one argument, a `PropertyDamage.Next.Scope`. The scope SHALL have exactly the fields `state`, `parent`, `shared` and `predicted`. A function of another arity SHALL be refused when the model loads. `Scope.event/3` SHALL raise, naming the name, when no earlier entry of the sequence has that name (DR-083).

#### Scenario: The fields of the scope
- **GIVEN** a scope
- **WHEN** a caller lists its fields
- **THEN** they SHALL be `parent`, `predicted`, `shared` and `state`, and no others

#### Scenario: A when: of two arguments
- **GIVEN** a step whose `when:` is a function of two arguments
- **WHEN** the model loads
- **THEN** it SHALL be refused with a message naming `when:` and the step; the same step with a function of one argument SHALL load

#### Scenario: event/3 with an unknown name
- **GIVEN** a scope whose earlier entries are named `:auth`
- **WHEN** `event/3` asks for the name `:capture`
- **THEN** it SHALL raise `ArgumentError`, and the message SHALL name `:capture`

### Requirement: Entry Gates

An entry MAY carry `when:`, a gate. A truthy value from the gate SHALL hold it, and `nil` or `false` SHALL withhold the entry. A withheld entry SHALL be no leaf, and its `fields:` function SHALL never be called (DR-083).

#### Scenario: Truthy values hold the gate
- **GIVEN** a sequence of three entries whose second entry carries a gate
- **WHEN** the gate returns `true`, `:yes`, `0`, `""` or `%{}`
- **THEN** every step SHALL have three leaves
- **AND WHEN** the gate returns `nil` or `false`
- **THEN** every step SHALL have two leaves

#### Scenario: A withheld entry draws nothing
- **GIVEN** an entry whose gate returns `false` and whose `fields:` is a function
- **WHEN** generation builds a plan
- **THEN** the gate SHALL be called once per step, and the `fields:` function SHALL never be called

### Requirement: An Expansion Stops at 32 Levels

An alternative's entries MAY expand again, level by level. A leaf SHALL nest at most 32 levels deep, and an expansion that would go deeper SHALL raise with a message that asks for a gate (DR-077).

#### Scenario: A chain that reaches depth 32
- **GIVEN** a gated chain whose leaves reach depth 32
- **WHEN** generation builds a plan
- **THEN** the plan SHALL build

#### Scenario: An expansion that never stops
- **GIVEN** an alternative that always expands again
- **WHEN** generation builds a plan
- **THEN** it SHALL raise, and the message SHALL ask for a gate
