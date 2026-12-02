# DR-077: Generation Draws a Step's Alternatives Down to Its Leaves, and a Step's Fields Reach the Generator as Written

**Status:** Accepted. Amends DR-076: decisions 5 and 12 are superseded. Amended by DR-083: an entry whose `when:` does not hold is withheld, so decisions 1 and 5 hold for the entries whose gate holds, and a withheld entry is neither drawn nor simulated.
**Date:** 2026-12-01

## Context

DR-076 let a spec of `PropertyDamage.Next` hold alternatives and set
`fields:`, and stopped there: building a plan of such a spec raised. A model
could state that a payment runs as an authorization and a capture, but no
plan ever held one.

Generating those plans needs answers that DR-076 left open: how a pick is
recorded so a journal replays it and a shrinker can lower it, how the
commands a step sends are keyed, which state a later command is drawn from,
which assigns a command is sent with, and when an expansion that applies
again must stop.

`fields:` raised a second question. A command module's `generator/2`
received the spec's `command_opts`, a keyword list that only the module
could interpret, beside `fields:`, which names struct fields. Two channels
into one generator let a step say the same thing twice, and a generator map
refused every value that was not a generator, so a step could not write
`amount: 50`.

## Decision

1. **A spec with alternatives is a node.** At a step, PD draws the spec's
   command and assigns, then picks one alternative among those whose
   `when:` holds. An entry of the picked sequence is a node of its own,
   drawn and picked the same way, depth first. An entry is resolved one
   level (`StepSpec.resolve/1`) right before it is drawn.
2. **Keys count positions from 0.** The step's node key is `{lane, slot}`.
   The entry at position `p` of the alternative picked at node `n` has the
   key `{n, p}`. A node that picks `parent()`, and an entry without
   alternatives, is a leaf, under its own key: a command PD would send. A
   field, an assign and a placeholder of a leaf name the leaf's key, so a
   value keeps its place when a sibling changes.
3. **The pick is an engine draw.** It is recorded under `{node, :path}` as
   a member draw over the indices of the offered alternatives, each index
   repeated as many times as its weight. A journal replays it like any
   other value, and lowering it moves toward the first offered
   alternative, which is where a shrinker looks for a smaller step. A
   stored pick that is no longer offered is fitted to an offered one, as a
   member is.
4. **Shared values are drawn once per sequence.** A sequence's `shared:`
   values are drawn under `{node, :path, name}` in name order, after the
   pick and before the entries, and only the entries of that sequence see
   them.
5. **Every leaf is simulated in order.** The simulator predicts each leaf
   when it is reached, and the projection folds its events, so a later
   entry is drawn from the state after the earlier leaves. A node that is
   not a leaf is not simulated: its command is never sent. `Step.leaves`
   lists the leaves, and `Plan.predicted` maps each leaf key to its
   predicted events; for a step without alternatives, the step's key.
6. **Assigns merge from the step down.** A leaf is sent with the assigns of
   every node above it merged with `Map.merge/2`, the step's first and its
   own last. A `parent()` entry draws nothing and adds no assigns.
7. **A changing later function reaches the step itself.** A function given
   to a later `rewrite/2` that changes a spec, rather than expanding it,
   applies to every spec that has alternatives, the step included, and
   exactly once to every spec of the resolved tree. A spec with
   alternatives draws its command and assigns before it picks, and a
   `parent()` entry sends what it drew; without this, a leaf sent through
   `parent()` would lack an assign the later function adds.
8. **An expansion stops at 32 levels.** A leaf key nests at most 32
   positions below its step key. A node that would place entries deeper
   raises `ArgumentError`, naming the step key and asking for a `when:`
   that stops the expansion, since a recursive expansion without a gate
   never ends.
9. **A withdrawn slot keeps every level.** When a stored pick of a slot is
   no longer offered, the slot keeps the entries of every node below its
   step key, so a later edit that offers the command again brings back the
   same leaves and values.
10. **`generator/1` or `generator/2`, and the fields as written.** A command
    module that defines `generator/1` is called with the predicted state
    alone and takes no fields: `fields:` on it raises when the model loads.
    Any other module is called as `generator(state, fields)`, where `fields`
    is exactly what the step wrote (the map, or what its function returned),
    `%{}` when it wrote none. PD lays nothing over the map the generator
    returns: the generator merges the fields itself, so a module decides
    which of its own fields a step may replace. The default `generator/2`
    returns its fields. Each key of `fields:` must be a field of the struct;
    a map is checked at load, a function's result at each draw.
11. **A value is drawn, plain, or refused.** A value of a generator map or
    of a `shared:` map is drawn when it is a generator, a `from/2`, a mint
    marker, or a tuple whose elements are generators and atoms with at least
    one generator. It is plain when it holds no generator: an integer, a
    float, a string, an atom, a map, a list, a tuple or a struct. PD uses a
    plain value as it is, with no journal entry. A generator, a `from/2` or a
    mint marker inside a map, a list, a struct or a tuple that also holds a
    plain value raises, since PD would never draw it; so do a range and a
    function. Each refusal names the command and the field.
12. **`command_opts` is removed.** The step key, the struct field and
    `merge_command_opts/2` are gone; a `fields:` function that reads the
    predicted state covers what an option did. The fingerprint keeps an
    empty list where the option keys stood, so a spec list that never used
    options keeps its fingerprint. This supersedes the `command_opts:` key
    of DR-076 decision 5.
13. **`run/1` and `replay/2` refuse alternatives for now.** Execution of
    leaves does not exist yet, so a model with a spec that has alternatives
    raises `ArgumentError`, naming the command, before the adapter is set
    up; `replay/2` raises after the fingerprint check. `plan/3` builds such
    plans. This supersedes DR-076 decision 12. A model whose specs set
    `fields:` and hold no alternatives runs.

## Alternatives

- **The pick as a draw outside the engine, like the slot pick.** Rejected:
  the shrinker lowers engine entries, and a pick it cannot lower keeps an
  expanded step at its largest alternative.
- **Keys counted from 1.** Rejected: positions from 0 match the alternative
  index of `Step.path` and the lane offsets.
- **PD lays the fields over the generator's map.** Rejected: a generator
  could not tell a field the step wrote from its own, and a module could not
  refuse or combine a field a step sets.
- **Keep `command_opts:` beside `fields:`.** Rejected: two channels into one
  generator, one of them opaque to the fingerprint and to the key check.
- **Refuse every plain value, as before.** Rejected: `amount: 50` is the
  plain way to state a fixed field, and wrapping it in `constant/1` adds a
  journal entry that draws nothing.

## Consequences

- A model with alternatives builds plans whose leaves, merged assigns and
  predictions can be read and checked before anything executes.
- A journal of an expanded step holds picks and shared values under
  `:path` keys at every level, and saves and loads in format version 3.
- A model that used `command_opts:` must move to `fields:`; its fingerprint
  changes when it gains a `fields:` function, so its saved journals are
  refused on the migrated model.
- A field a generator map holds as an atom or another plain value is no
  longer drawn, so it no longer has a journal entry.
- Until leaves execute, `run/1` and `replay/2` cannot test a model with
  alternatives.
