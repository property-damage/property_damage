# DR-086: The New Engine Runs Startup, Teardown and Listed Checks

**Status:** Accepted. Amends DR-024 for `PropertyDamage.Next`: `@check at: :startup` and `@check at: :teardown` run in the new engine, at two points of one execution. Amends DR-079: the shrinker's rule on the place of a failure names `:startup` and `:teardown`. Amended by DR-088: the first line of `Failure.format/1` names the failing command of a step, and a raise prints by its message.
**Date:** 2026-12-03

## Context

`PropertyDamage.Next` loaded a model only when its checks were `every: N`
or `every: CommandModule`, and raised for every other form, so no check
was skipped without a word. The forms it refused are the ones today's
engine runs: `every: [A, B]`, `at: :startup` and `at: :teardown`
(DR-024). A model that relies on them could not move to the new engine.

The new engine has one lifecycle per execution: the adapter's `setup/2`,
one `execute/3` per leaf, and the adapter's `teardown/1`. It has no
pollers and one target. Its state changes only when a leaf returns.

## Decision

1. **Startup runs after setup and before the first leaf.** Each
   `@check at: :startup` runs once per execution, on the projections'
   initial states, in projection order and then declaration order. A
   failing setup runs no startup check.
2. **Teardown runs after the last leaf and before the adapter's teardown.**
   Each `@check at: :teardown` runs once per execution, on the final
   states, after the last leaf of both lanes completed. It runs only when
   every leaf passed: a failing startup check, a failing leaf and a failing
   setup run no teardown check.
3. **Once per execution.** Both points belong to the execution, not to a
   plan. A plan rebuilt during the execution, after a leaf took another
   listed outcome (DR-085), does not run either again.
4. **The argument is the phase atom.** A lifecycle check receives its
   projection's state and `:startup` or `:teardown`, as in today's engine.
   The verdict is read as for a step check: `false`, `nil`, `{:fail,
   message}` or a raise fails it, and the engine counts a firing before it
   runs, so a failing check counts as exercised.
5. **The failure names its place.** A failing startup check fails the
   execution with `Failure.step` `:startup`; a failing teardown check with
   `:teardown`. The reason is `{:check, name, message}` and `sent_assigns`
   is `nil`. At startup no leaf was sent, and the failure's plan is the plan
   as given; at teardown it is the plan as run. The first line of
   `Failure.format/1` is `Failed at startup, before the first step: ` or
   `Failed at teardown, after the last step: ` and the reason; the lines
   after it are unchanged. The adapter's teardown runs in both cases.
6. **`every: [A, B]` runs after each command or event of a listed module.**
   A module listed twice fires once, since the check tests membership of the
   list. `every: []` raises `ArgumentError` when the model loads, naming
   the check, since it would never run. A list holding a value that is no
   module, reachable only through a hand-written `__checks__/0`, raises
   the same way. A projection that declares such a list through `@check`
   is refused by its own compile-time rule.
7. **The shrinker keeps the place of a failure.** The place is `:startup`,
   a step key `{lane, slot}`, or `:teardown`. A candidate is adopted only
   when it fails with the same kind of reason (unchanged) and: both
   are at `:startup`; or both at `:teardown`; or both at step keys and the
   candidate's step is not later. A step and `:teardown` never replace each
   other, and neither do `:startup` and a step. A failing setup matches
   only a failing setup.
8. **A startup failure shrinks to an empty plan.** No step affects a startup
   check, which reads the initial states, so every candidate that removes
   steps still fails at startup. The ordinary passes reach the smallest plan
   generation allows, an empty plan for a model whose every step can be
   removed. No pass has a special case for it.
9. **`@eventually` stays refused at load.** The message names the check as
   an `@eventually` check and lists the five accepted forms: `every: N`,
   `every: CommandModule`, `every: [CommandModule, ...]`, `at: :startup` and
   `at: :teardown`. The new engine runs no pollers.

## Rationale

- **Where the points sit.** A startup check needs a state to read, and the
  initial states exist as soon as the projections are built; running it
  after setup lets a failing setup stay a setup failure, and running it
  before the first leaf keeps the system untouched by any command. A
  teardown check needs every leaf's events folded, so it follows the last
  leaf; it runs before the adapter's teardown because the check is about
  the run, not about the context the adapter releases.
- **No teardown check after a failure.** The new engine runs one target,
  so a state after a failing leaf is a state the run already failed on, and
  a teardown check on it would report a second failure for one cause. A
  failing startup check ends the execution the same way.
- **Once per execution.** A rebuilt plan is the same execution with a
  different tail. A startup check run again would read the initial states a
  second time against a system that already acted, and a teardown check
  would run on a plan that was not the one that finished.
- **The place rule.** The shrinker ordered steps only, with a final clause
  that answered "later" for any place it did not order. Spelled out as
  clauses, the rule keeps each kind of failure at its own place: a step
  failure replaced by a teardown failure reports a check that a smaller
  plan fails, not the step that failed first, and a teardown failure
  replaced by a step failure hides the final-state defect. Each answers
  another question than the first failure asked.
- **No pollers: teardown is after the last leaf.** In today's engine the
  teardown point waits for the pollers to settle. This engine has none:
  its state changes only when a leaf returns, so after the last leaf the
  states are final.
- **Why `@eventually` waits.** An eventual check reads a state that
  changes between commands, as events arrive from the system without a
  command. Nothing in the new engine delivers events except the return of a
  leaf, so a poller would never see a change. Running it as a plain check
  would silently turn "eventually" into "now".

## Alternatives

- **Skip the shrink for a startup failure.** Rejected: the failure keeps
  the original plan, which prints steps that never ran, and a reader looks
  for a cause among them. The shrink to an empty plan shows that no step
  matters.
- **Rank the places: `:startup` before steps before `:teardown`, adopting
  a candidate that is not later.** Rejected: while the plan held fails at
  teardown, a candidate that fails at a step is earlier, so a rank rule
  adopts it, although it reports another failure than the defect of the
  final state.
- **Run the teardown check after a failing leaf.** Rejected: see the
  rationale on one target.
- **Run the startup and teardown checks for each plan of a rebuild.**
  Rejected: see the rationale on once per execution.
- **Run `@eventually` as a check after the last leaf.** Rejected: see the
  rationale on why it waits.

## Consequences

- A model that declares `every: [A, B]`, `at: :startup` or `at: :teardown`
  runs on the new engine without change.
- `Failure.step` may be `:startup` or `:teardown`, and code that reads it
  as a step key handles both.
- A teardown failure's shrink may execute candidates that fail at a step
  and are not adopted, so it can cost more runs than a step failure of the
  same size.
- A model with an `@eventually` check still raises when the run loads it.
