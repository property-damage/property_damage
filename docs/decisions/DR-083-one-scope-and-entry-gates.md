# DR-083: Every Step Spec Function Receives One Scope, and an Entry May Carry a Gate

**Status:** Accepted. Amends DR-076 and DR-077.
**Date:** 2026-12-02

## Context

A model of `PropertyDamage.Next` gives functions to three keys of a step
spec: `when:`, `fields:` and `shared:`. Until this record each place handed
its functions a different value:

- a step's `when:` received the predicted state alone;
- a step's `fields:` function received PD's map `%{state:, parent:, shared:}`;
- an alternative's `when:` and `shared:` received that map without `shared`;
- an entry's `fields:` function received the map, and, when it took two
  arguments, a second map from each earlier named entry to its predicted
  events, read with `Command.event/2`.

A spec travels between these places. An entry of a sequence may be a spec
built for `steps/0`, and a function given to `rewrite/2` meets specs at every
level: the specs of `steps/0`, the entries it returned, and, under
`recurse/1`, the entries of those entries. A `when:` or `fields:` function
written for one place broke at another, since it matched a value of another
shape.

An entry also could not say that it runs only after an earlier entry is
predicted to succeed. A capture that follows an authorization was sent after
a declined authorization too, and the system under test answered it with an
error that the model then had to predict.

Last, `as:` took only an atom. A model that builds the entries of a sequence
in a loop, such as three refunds, had to make up an atom per entry.

## Decision

1. **One struct, `PropertyDamage.Next.Scope`.** It is a public struct with
   exactly four fields, `state`, `parent`, `shared` and `predicted`, read by
   pattern or by field. It implements no `Access` and has no accessor
   functions: a pattern `%{state: state}` already reads it.
2. **One argument at every place.** Every function given to `when:`,
   `fields:` or `shared:` receives one `Scope`:

   | Place | `state` | `parent` | `shared` | `predicted` |
   |---|---|---|---|---|
   | a step (`when:`, `fields:`) | predicted state | `nil` | `%{}` | `%{}` |
   | an alternative (`when:`, `shared:`) | predicted state | drawn command being expanded | `%{}` | `%{}` |
   | an entry (`when:`, `fields:`) | predicted state after the earlier leaves | drawn command being expanded | what the sequence drew with `shared:` | per `as:` name, the events predicted for that earlier entry of the same sequence |

   `predicted` holds a name only once its entry was predicted, and never a
   name of an outer sequence. Inside a lane a step's `when:` reads the lane's
   own state, as before. A function of any other arity raises
   `ArgumentError` when the spec is built, in `normalize/1`, `rewrite/2` and
   `merge/2`, and the message names the key and the place. A `fields:`
   function of two arguments is no longer accepted.
3. **`Command.event/3` and `Command.event?/3` replace `event/2`.**
   `event(scope, name, Module)` returns the one event of `Module` in
   `scope.predicted[name]`. It raises `ArgumentError` naming the module when
   the entry predicted none or several, and naming the name when no earlier
   entry was predicted under it. `event?(scope, name, Module)` returns
   `true` for exactly one such event and `false` otherwise, and never
   raises for those cases.
4. **`when:` on an entry is a gate.** An entry takes `fields:`, `as:`,
   `assigns:` and `when:`. PD calls the gate with the entry's `Scope`
   before it draws the entry, and before its pick if the entry has
   alternatives of its own, once per draw. `false` or `nil` withholds the
   entry; any other value holds it. A withheld entry is not sent, predicts
   nothing and draws nothing: the journal holds no key under its node. The
   entries after it keep their positions and keys. A `parent()` entry has
   no gate. A spec given as an entry keeps its `when:`, which is then the
   entry's gate. `weight:` on an entry still raises, and a function given
   to `rewrite/2` still may not change `when:`.
5. **A name is any term.** `as:` takes any term, and `nil` is no name. Two
   entries of one sequence with equal names raise `ArgumentError`, and so
   does a name that holds a function, a pid, a reference or a port at any
   depth. One name may appear in two sequences. The check runs where a
   sequence is built, so the entries a `recurse/1` function creates during
   generation are checked when generation resolves them.
6. **The fingerprint covers a gate on an entry.** An entry with a `when:`
   adds that to its description, as an alternative's `when:` does. A model
   with no gate on an entry keeps its fingerprint. A changed name changes
   the fingerprint, since `as:` is already described. A step's own `when:`
   is still not described.
7. **The private word changes.** The running step that execution makes
   current for `Runtime.ack/2` was called a scope inside `Execution` and
   `Runtime`. It is now called the running step, and no behavior changes.

## Rationale

- **One function, written once, works at every place.** An entry may be a
  spec, and a function given to `rewrite/2` meets specs at every level. With
  one argument of one shape, a `when:` written for a step still holds when
  the step becomes an entry, and a `fields:` function moves between a step
  and an entry unchanged. A field that does not apply at a place holds an
  empty value there, so a pattern that reads only `state` matches at every
  place.
- **A struct with plain fields.** A model reads the value by pattern, which
  needs no accessor; an opaque type or `Access` would add a second way to
  read the same field. Public fields also let a test build a `Scope` by hand
  to call `event/3`.
- **The name `Scope`.** "Context" already names the value an adapter's
  `setup/2` returns and `execute/3` receives, so a second meaning of that
  word in the same model would mislead. The value is what a function can see
  from where it sits: its scope.
- **The predictions travel in the scope.** A gate needs the same predictions
  that a `fields:` function reads, so both read them from `predicted`, and
  a second argument has no reason to exist. `event?/3` lets a gate ask
  without a rescue; `event/3` keeps raising, since a `fields:` function
  that reads a missing event has a bug.
- **A gate reads predictions, not real values.** The gate runs during
  generation, before anything is sent. A value the system under test makes
  is a placeholder at that point, so a gate may pass it on but may not test
  it.
- **Withheld entries keep the keys of the others.** A withheld entry
  leaves its position empty instead of renumbering the later entries. A
  journal key then names the same entry whether an earlier gate holds or
  not, so a shrink that flips a gate keeps every later value in place.
- **Names that print the same on every run.** The fingerprint covers names,
  and a later entry reads the earlier one by name. A function, a pid, a
  reference or a port differs between runs, so a journal saved on one run
  could not be matched on the next.
- **The private word.** With a public `Scope`, the same word for the
  running step inside `Execution` and `Runtime` would name two unrelated
  values in one engine; a reader searching the code for the struct would
  land on both.

## Consequences

- Every `when:` of a step that reads the bare state now receives a
  `Scope`, so it reads `state` by pattern:
  `when: fn %{state: state} -> ... end`. A `when:` written as a capture of a
  function on the state, such as `&Refund.possible?/1`, needs that function
  to match the `Scope`.
- A `fields:` function of two arguments raises when the model loads; it
  reads the earlier entries with `event/3` on its one argument instead.
- `Command.event/2` is removed with no shim.
- A model that gives a spec with a `when:` as an entry now gates that entry,
  and its fingerprint changes, so a journal saved on it raises
  `PropertyDamage.Next.ModelChangedError` when replayed.
- DR-076 decision 10 and the entry keys of its decision 5 are replaced by
  decisions 2 to 5 of this record. DR-077 decisions 1 and 5 hold for every
  entry whose gate holds; a withheld entry is neither a node nor a leaf.
