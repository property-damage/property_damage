# DR-076: A Step Spec May Hold Alternatives, and `rewrite/2` Is the One Operation That Changes Specs

**Status:** Accepted. Amends DR-070. Amended by DR-082: `transform/2` is removed, so `rewrite/2` is the only operation that changes specs and records a function in `history`. Amended by DR-083: every `when:`, `fields:` and `shared:` function receives one `PropertyDamage.Next.Scope`, so decision 10 is replaced; `Command.event/3` and `event?/3` replace `event/2`; an entry also takes `when:`, a gate, and `as:` takes any term. Amended by DR-087: a `fields:` value given to `merge/2` composes with the one already set, each side resolved and the later keys winning, so decision 8's replacement of a non-map value no longer holds.
**Date:** 2026-12-01

## Context

A model of `PropertyDamage.Next` lists its steps as specs. Until this record
a spec was one command with a weight, and a layer could change it
(`transform/2`) but could not say that one step runs as several commands, such
as a payment that runs as an authorization and a capture, or a refund that
splits into two refunds.

Saying that needs four things: a way to return several ways of running one
step, a way to name the drawn command inside them, a way to say how far a
function reaches into what it produced, and a fingerprint that notices when a
model changes any of it. `assign_from_command/3` also sat beside `assign/3`
as a second way to say the same thing, an assign, with a different shape.

This record adds the surface of a spec that holds alternatives. It does not
generate or run them.

## Decision

1. **One operation, `StepSpec.rewrite/2`.** It takes a list of members and a
   function. The function receives one spec and returns a spec or a non-empty
   list of alternatives. A returned spec replaces the given one, may not
   change `when:` and is recorded in `history` as `transform/2` records a
   layer, so a run report counts it the same way. A returned list attaches
   alternatives to the given spec. An empty list raises. `transform/2` and
   the single-purpose verbs keep working as they did.
2. **Alternatives hang off their spec.** A spec has an `alternatives` field,
   a list of `%StepSpec.Alternative{}` in the order returned, and an
   expanded step stays one spec in `steps/0`. A flat list of specs would lose
   the unit that the journal keys a pick on and that the shrinker edits: one
   pick per step, among the alternatives of that step.
3. **`parent()` is the one spelling of the drawn command.** As an alternative
   it runs the command as it is, and as an entry it sends the drawn command.
   A spec in a returned list is a new draw. The spec the function received
   raises, as an alternative and as an entry, with a message that names
   `parent()`: two spellings of one meaning would let a model write a draw
   that looks like the parent but is a second, unrelated one.
4. **Members are specs only.** A member of `steps/0` is a command module, a
   tuple or a spec. A sequence and `parent()` are not members. A sequence
   belongs to the alternatives of a spec, so a list as a member would have no
   spec to hang from.
5. **Every key place is checked at load.** A step takes `weight:`, `when:`,
   `fields:`, `assigns:` and `command_opts:`. An entry takes `fields:`, `as:`
   and `assigns:`. A sequence takes `weight:`, `when:` and `shared:`; a
   `parent()` alternative takes `weight:`; `merge/2` takes `fields:` and
   `assigns:`. Any other key raises `ArgumentError`, naming the key and the
   place, so a misplaced `weight:` on an entry fails when the model loads and
   not as a silent default.
6. **`once/1` and `recurse/1`.** `rewrite/2` has to know whether a function
   applies to the entries it produced. A bare function that would expand an
   entry it returned, whether a new draw or a `parent()` entry, raises and
   names both wrappers, since the author has to choose and a wrong default
   would either stop short or never stop. `once(fun)` applies `fun` to the
   specs it is given. `recurse(fun)` applies it to each entry it produced,
   one level at a time: each entry holds `fun` pending, and `resolve/1`
   applies it. The check runs `fun` on its own output at load, which is the
   only place a bare function can be caught.
7. **A later function is a level of its own.** A function in a later
   `rewrite/2` applies to every leaf the earlier ones produced, and to the
   leaves a later `resolve/1` creates. If it expands a spec that runs as it
   is, its alternatives go below that spec: the `parent()` alternative
   becomes a sequence of one `parent()` entry that carries them, with its
   weight. Siblings would let the pick choose the later function's
   alternatives in place of the earlier ones' instead of inside the case where
   the spec runs as it is.
8. **`merge/2`.** `StepSpec.merge(spec, fields: ..., assigns: ...)` sets
   the two values on a spec, and a tuple member takes the same keys. A
   `fields:` map merges into a map already set; any other `fields:` value
   replaces the earlier one. `weight:`, `when:` and `as:` raise in `merge/2`:
   they identify the spec, not what it draws.
9. **`assigns:` replaces `assign_from_command/3`.** `assigns:` is a map from
   key to generator, or a function of the drawn command that returns such a
   map. `assign_from_command/3` and `StepSpec.FromCommand` are removed. PD
   draws the keys a function returns after the step's other assigns, in
   sorted order, under the same journal keys `{step, :assigns, name}` and with
   the same dependent-generator handling as before, so a journal of a
   migrated model has the same entries. A key a function returns wins over a
   generator the step sets under the same name. The fingerprint cannot see
   the keys of a function, which makes a migrated model's fingerprint
   differ from the one the removed function had, since the removed function
   showed its key.
10. **`fields:`, `shared:` and an alternative's `when:`.** `fields:` is a map or
    a function of PD's map `%{state:, parent:, shared:}`; a function of two
    arguments also receives the earlier entries that carry `as:`. `shared:`
    is a map or a function of PD's map. An alternative's `when:` is a
    function of PD's map. `Command.event/2` reads the one predicted event of a
    module from a named entry's events, and raises when there is none or
    several.
11. **The fingerprint covers alternatives.** For a spec with alternatives it
    covers each alternative's weight, whether it has `when:` and `shared:`,
    and its entries (command, `as:`, `parent()` entry, the keys of `fields:`
    and `assigns:` where they are maps, nested alternatives, pending
    functions), at any depth. Without that, a replay on a model whose
    alternatives changed would rebuild a plan with the picks pointing at
    other alternatives. A spec with no alternatives and none of the new keys
    describes as before, so every journal saved before this record keeps its
    fingerprint.
12. **Generation and execution come later.** Building a plan of a model with a
    spec that has alternatives or sets `fields:` raises `ArgumentError`,
    naming the command, before generation draws anything. The check sits in
    generation, not in `Model.specs!/1`, so a model still loads and a replay
    still meets the fingerprint check first.

## Alternatives

- **Several verbs, one per shape.** Rejected: a function that may return a
  spec or a list is the one place a model states it, and the check of a
  function's own output needs one entry point.
- **Alternatives as a flat list of specs.** Rejected, see decision 2.
- **A default for a bare function that expands its own entries.** Rejected,
  see decision 6.
- **Keep `assign_from_command/3` beside the `assigns:` function.** Rejected:
  two spellings for one thing, and the older one stored a marker struct in
  the map of generators that the engine had to tell apart.

## Consequences

- A model can state what a step may run as, and every error in that
  statement appears when the model loads.
- Nothing runs an expanded step yet. A model that uses alternatives or
  `fields:` loads, and building its plan raises.
- Keys of an `assigns:` function are invisible to anything that reads
  `spec.assigns` before a draw, such as the load check of `ignored_assigns:`
  and the fingerprint. The check of `ignored_assigns:` cannot confirm a key
  a function returns.
- The journal of a model that uses an `assigns:` function has the entries of
  the former `assign_from_command/3`, and a different fingerprint, so a
  journal saved before the migration is refused on the migrated model.
