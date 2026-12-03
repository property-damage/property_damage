# DR-089: The Shrink Budget Defaults to 500 Runs, and a Time Limit Can Stop It

**Status:** Accepted. Amends DR-069: `max_shrink_runs` defaults to 500, not 100, and the shrink can stop on a time limit.
**Date:** 2026-12-03

## Context

In `PropertyDamage.Next`, a failed run shrinks its plan, and the shrink
stops after `max_shrink_runs` executions (DR-069 set the default to 100).
A shrink that stops at the limit keeps a plan that may be larger than the
smallest one, and the failure says so (`shrink_ended` is `:cap`).

A count of runs does not bound the time of a shrink. Against a slow
system, a run costs the commands of the plan times the latency of one
command, so the same limit takes seconds against one system and minutes
against another. A caller who wants a result within a fixed time had no
option to say so.

## Measurement

The default was chosen from a measurement of 17 models, each failing under
20 seeds (340 shrinks). Each shrink ran with an unlimited budget and with
fixed budgets, and every cell ran twice, in two VMs, with equal results.

- The median shrink took 26 runs.
- 295 of 340 shrinks (87 percent) converged within 100 runs, so a limit of
  100 stopped 45 shrinks before they finished.
- All 340 converged by 470 runs, so a limit of 500 stopped none.
- Commands sent per shrink: median 76, worst 2,481 (requests counted;
  setup and teardown excluded). At 100 ms per command that is about 8
  seconds for the median and about 248 seconds for the worst; at 20 ms,
  about 1.6 and about 50 seconds.

## Decision

1. **`max_shrink_runs` defaults to 500.** Its meaning is unchanged: the
   most plans executed after the first failing one, the closing execution
   of the kept plan included.
2. **`max_shrink_time` is a run option.** It is a positive integer of
   milliseconds, or `nil` (the default) for no limit. Any other value
   raises `ArgumentError` with `max_shrink_time is a positive integer of
   milliseconds, got: <value>` before the first plan, also with
   `shrink: false`. `replay/2` keeps refusing the shrink options and names
   this one among them.
3. **Where the clock is read.** The shrink reads its clock when it starts,
   before each execution of a candidate at the place where the run limit
   is checked, and when it ends. It stops at the first check where the
   time since the start is at least the limit. A check never interrupts an
   execution, so no command is cut short.
4. **The run limit wins a tie.** When both limits are spent at one check,
   `shrink_ended` is `:cap`, as the run limit was the only limit before.
5. **The closing execution starts only while the time has not passed.**
   The shrink ends with one more execution of the kept plan, so that its
   journal and the commands it sent come from a plan run as it stands.
   When the time limit has passed, whatever stopped the passes (`:cap`,
   `:time` or `:done`), that execution is skipped, and the kept plan is the
   last failing plan the shrink already executed, as run. A shrink passes
   its time limit by at most one plan execution.
6. **The failure.** `shrink_ended` is `:cap`, `:time`, `:done` or `nil`.
   The new key `shrink_time` holds the milliseconds the shrink took by its
   clock, from its start to its end; it is 0 when nothing was shrunk, when
   no plan failed, and for a failure from `replay/2`. For `:time`, the
   last line of `Failure.format/1` is `Shrinking stopped after <shrink_time>
   ms (max_shrink_time). The plan may shrink further; raise max_shrink_time
   or remove it.` The line for `:cap` is unchanged.
7. **A clock seam for tests.** `PropertyDamage.Next.run/2` is
   undocumented. Its second argument is a keyword list with the key
   `:clock`, a function of no arguments that answers integer
   milliseconds; `run/1` passes the monotonic clock. It is not a run
   option.

## Rationale

- **500 covers every measured shrink with margin.** The slowest shrink took
  470 runs, so 500 is the smallest round number above the measurement. A
  lower default stops about one shrink in eight at a larger plan than
  needed; a much higher one only raises the time of a runaway shrink.
- **Time is a second limit, not a replacement.** A run count bounds the
  work of the shrinker and is the same on every machine. A time limit
  bounds the wait of the caller and depends on the system. Each answers a
  different question, so both stay, and the printed line names the one
  that stopped the shrink.
- **Skip the closing execution once the time has passed.** Without the
  skip, a shrink could pass its limit by the passes' last check plus a
  whole execution that the caller did not budget for. With it, the excess
  is the one execution that was already running when the limit passed.
  The kept plan is a plan that failed the same way, so the skip loses only
  the normalizing of withdrawn entries.
- **A time limit loses same-seed equality of the kept plan.** Where the
  clock stops the shrink depends on the speed of the machine and the
  system, so two runs of one seed with a time limit can keep different
  plans. Without a time limit, the shrink is a function of the seed and
  the run limit, as before. Replaying a kept plan is unaffected: the
  journal of a kept plan replays to the plan it was saved from, whatever
  stopped the shrink.
- **The run limit wins a tie** because that is the answer the shrink gave
  before this record, and a caller who sets only the run limit sees no
  change.
- **No default time limit.** A default would stop shrinks on a slow
  machine or a loaded CI worker that the same code finishes elsewhere, and
  would make the kept plan of one seed depend on the machine for every
  caller. A caller who needs the bound states it.

## Alternatives

- **Raise the default of `max_shrink_runs` further.** Not built: the
  measurement shows nothing above 470 runs, and a higher number does not
  bound time.
- **Replace the run limit with a time limit.** Rejected: the shrink would
  no longer be reproducible from a seed alone, for every caller.
- **Cut an execution when the time passes.** Rejected: it leaves a command
  sent and unrecorded, and the next plan starts against a system in an
  unknown state.
- **Always run the closing execution.** Rejected: a shrink could then pass
  its time limit by more than the execution in progress.
