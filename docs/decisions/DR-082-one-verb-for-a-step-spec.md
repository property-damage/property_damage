# DR-082: One Verb Sets the Fields and Assigns of a Step Spec

**Status:** Accepted. Amends DR-070 and DR-076. Amended by DR-087: `merge/2` composes `fields:`, each side resolved (a map as it is, a function called with the scope) and the later keys winning.
**Date:** 2026-12-02

## Context

A model of `PropertyDamage.Next` set the parts of a step spec through six
functions of `PropertyDamage.Next.StepSpec`, beside `merge/2`:

- `assign/3` and `merge_assigns/2` set assigns, which `merge/2` also sets
  through `assigns:`;
- `put_command_field/3` and `merge_command_fields/2` recorded a field of the
  command on the spec as a change, which `merge/2` also sets through
  `fields:`;
- `update_command/2` recorded a function of the generator's map and the
  predicted state, which a `fields:` function also expresses;
- `transform/2` applied one function, or a list of them, to a list of specs,
  which `rewrite/2` also does, one function per call.

Each pair said one thing in two shapes. A reader met two answers to "how do I
set an assign" and two to "how do I change a spec", and a spec carried two
places for a field: the `fields` the command's `generator/2` merges, and the
`changes` PD applied to the map the generator returned. DR-076 had already
made `rewrite/2` the one operation that expands specs, and kept `transform/2`
beside it.

## Decision

1. **Six functions leave.** `assign/3`, `merge_assigns/2`,
   `put_command_field/3`, `merge_command_fields/2`, `update_command/2` and
   `transform/2` are removed, with their docs, specs and private helpers. No
   shim and no deprecation.
2. **`merge/2` is the one function that sets fields and assigns.**
   `merge(spec, assigns: %{key => generator})` replaces `assign/3` and
   `merge_assigns/2`. `merge(spec, fields: %{field => generator})` replaces
   `put_command_field/3` and `merge_command_fields/2`.
3. **A `fields:` function replaces `update_command/2`.**
   `fields: fn %{state: state} -> %{field => generator} end` reads the
   predicted state through PD's map, as any `fields:` function does, and
   returns the fields. The command's `generator/2` merges them over its own
   map. What a `fields:` function receives does not change.
4. **`rewrite/2` is the one operation that changes specs.** A list of
   functions becomes one call per function, in the same order:
   `specs |> rewrite(&a/1) |> rewrite(&b/1)`. `rewrite/2` takes the same
   functions as `transform/2` took, and records each in `history` as before,
   so the run report counts the specs each function changed.
5. **The `changes` field leaves.** Nothing writes it once the functions are
   gone, so the field, its type, `record/2`, `field!/2` and their
   application at a draw are removed. The fingerprint of a journal keeps the
   shape of its description: the slot of the recorded changes holds an empty
   list, so a model that never recorded a change keeps its fingerprint.
6. **A refusal changes its wording.** An assign that is not a generator, set
   through `merge/2` or an `assigns:` key, names `the assign :key` where it
   named `StepSpec.assign/3, key :key`. The rest of the message is
   unchanged.

## Rationale

- **One name for one act.** A model author sets a field or an assign with
  `merge/2`, and changes a spec with `rewrite/2`. The docs state the two
  rules in one sentence each.
- **The generator is the one owner of its map.** A step reaches the
  command's fields through `fields:`, which `generator/2` receives and
  merges. With the changes gone, the map a generator returns is not edited
  after the generator returns it, so a reader finds every value of a drawn
  field in the generator and in `fields:`.
- **The draws stay.** For the models that used the removed forms, the plans
  PD draws for seeds 1 to 20 are identical after the port: the same steps,
  commands and assigns.

## Consequences

- Nothing outside a command changes the map its generator returns. A
  layer that adds a field to a command whose own `generator/2` ignores its
  second argument has no effect until that generator merges the fields.
- A command with `generator/1` takes no fields. `fields:` on it raises when
  the model loads, so a command a layer reaches needs `generator/2`.
- `merge/2` with a `fields:` map replaces a `fields:` function the spec
  already has, since only a map merges into a map. A function that adds one
  field to the entries of a split, which already name their fields with a
  function, wraps that function and adds the field to what it returns.
- The fingerprint of a model that used `put_command_field/3`,
  `merge_command_fields/2` or `update_command/2` changes, since its fields
  now appear in the description. A journal saved on such a model raises
  `PropertyDamage.Next.ModelChangedError` when replayed. A model that used
  only `assign/3` and `transform/2` keeps its fingerprint.
- `StepSpec.assign/3` and the other five names in DR-070 and DR-076 are
  historical: those records keep their text.
