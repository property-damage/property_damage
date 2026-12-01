# DR-075: A Plan Runs Once on the New Engine

**Status:** Accepted. Supersedes DR-073.
**Date:** 2026-12-01

## Context

DR-073 let a model state the paths of a command with `expansions/0`. A model
that did so ran each plan twice against two fresh setups of one adapter, and
the `@compare every: 1` observations were compared between the two after each
step.

The second execution has costs that every user of the engine pays or works
around:

- It doubles the cost of each plan, and every assign count with it.
- It sets up and tears down two contexts of the adapter for one plan.
- It excludes lanes: a variant path has no defined interleaving with another
  lane, so executing `lanes: 2` with paths raised.
- Its one user was the comparison of the plain execution with the path
  execution through `@compare every: 1`. A later change states alternatives
  another way, one that does not run a plan twice, so the second execution
  has no remaining use.

This record removes the second execution and everything only it used.

## Decision

1. **A plan runs once.** `PropertyDamage.Next.run/1` and `replay/2` set the
   adapter up once per plan, call `execute/3` once per step, and tear it down
   once. Lanes work for every model.
2. **The paths machinery is removed.**
   - `PropertyDamage.Next.Model` loses the optional callback `expansions/0`,
     its type `path`, and the checks of its statement.
   - Generation draws no path: it no longer reads `expansions/0`, calls a
     paths function, or draws a pick or a path's own values.
   - Execution loses the lockstep run, the variant's commands, the
     comparison after each step, the `:paths` option and the
     `{:diverged, name, step_key, reference, variant}` reason.
   - The shrinker loses its class for a divergence.
   - The report text no longer describes two executions.
3. **`@compare` is refused for every form.** A check projection or
   command-sequence projection that declares any `@compare` raises
   `ArgumentError` when the model loads, naming the projection and the
   function. One execution has nothing to compare.
4. **`Step.path` and the journal keys stay.** The `path` field of
   `PropertyDamage.Next.Step` stays, with default `nil`. The journal keeps
   `{step, :path}` and `{step, :path, name}` as ordinary member and integer
   entries, and `:path` stays among the atoms the loader names. Generation
   writes none of them. Journals of every model are byte-identical to those
   saved before this record, and the format stays at version 3. A test pins
   the field and the entries, and the digest test pins the bytes.
5. **A model that defines `expansions/0` is not an error.** The engine never
   calls the function and no callback names it, so it changes nothing: the
   model draws and runs as one without it. Nothing checks for it.
6. **The corpus entry `split_refund` is skipped.** The entry compared two
   command paths of one target, which the engine no longer runs. Its file
   carries a skip reason, its saved result in the baseline table is the one
   skipped result a skipped entry saves, and its models are deleted. The
   seeded bug `:split_refund` of the corpus system stays. The entry returns
   when a model states its alternatives another way.

## Alternatives

- **Keep the second execution behind an option.** Rejected: every part of the
  machinery would stay to serve one option nobody needs, and lanes would stay
  excluded when it is on.
- **Raise when a model defines `expansions/0`.** Rejected: the function is
  not a callback of the engine any more, so a check would give a name to
  something the engine does not know.
- **Remove `Step.path` and the journal keys too.** Rejected: dropping them
  changes the journal format's accepted keys and the step struct for no
  benefit while the keys cost nothing.

## Consequences

- A plan costs one execution. Plans per second and assign counts return to
  what a model without `expansions/0` always had.
- No check on the new engine finds a bug that only the difference between
  two routes shows. The corpus loses its measurement of one such bug until
  an entry states the alternatives another way.
- DR-073 is superseded. The amendments it made to DR-069 (the class of a
  divergence, the load rule for `@compare every: 1`) and to DR-070 (the
  assign counts of a model with `expansions/0`) describe behavior that no
  longer exists. DR-069 and DR-070 stay as recorded.
- The corpus engine still writes a `path:` key for a step whose `path` field
  is set. Nothing sets it now.
