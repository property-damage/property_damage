# Run report

This page is for a user of the [new engine](next_getting_started.md#the-new-engine) whose
[run](next_getting_started.md#run) passed and who wants to know what the run exercised. A
passing run says only that no [plan](next_getting_started.md#plan) failed; the
[run report](next_getting_started.md#run-report) says what those plans did. After this page,
you can get the run report of a passing or a failing run, read each of
its sections, and tell from its counts whether your
[model](next_getting_started.md#model) drew every [step spec](next_getting_started.md#step-spec), whether your
[adapter](next_getting_started.md#adapter) acted on every [assign](next_getting_started.md#assign), and which
listed [outcomes](next_getting_started.md#outcome) your system took.

The page reuses the wallet project of
[Getting started with the new engine](next_getting_started.md), with the files that sections
2 to 8 of that page save, and two files that
[Failures and replay](next_failures_and_replay.md) adds.

## Words this page uses

The getting-started page defines each of these terms in its section
"Words"; each name below links to its entry.

- A [plan](next_getting_started.md#plan) is the list of steps the new engine draws for one
  execution against your system. A [step](next_getting_started.md#step) is one member of it.
  A [slot and its step key](next_getting_started.md#slot-and-step-key) are the step's place
  in the plan, counted from 1, and the key `{lane, slot}`: `{0, 13}` is
  slot 13 of a plan with one lane.
- A [step spec](next_getting_started.md#step-spec) is one kind of step your model lists in
  `steps/0`, with rules such as `weight:`, `when:` and `fields:`.
  `fields:` fixes values of the drawn command.
- A [leaf](next_getting_started.md#leaf) is one command the new engine sends; a step without
  alternatives is its own one leaf.
- The [simulator](next_getting_started.md#simulator) predicts the events of each command from
  the [predicted state](next_getting_started.md#predicted-state), the state the model expects
  before that command.
- A [failure](next_getting_started.md#failure) is what a failing run returns.
- The [shrink](next_getting_started.md#shrink-and-shrink-run) searches for a smaller plan
  that fails the same way.
- A [journal](next_getting_started.md#journal) records every draw of a plan; to
  [replay](next_getting_started.md#replay) is to execute a journal's plan once.
- An [assign](next_getting_started.md#assign) is a value drawn for the adapter rather than
  for the command. An [outcome](next_getting_started.md#outcome) is one list of events a
  command may lead to. A [lane](next_getting_started.md#lane) is one of two sequences of
  steps a plan can run interleaved.

## Before you start

This page needs the wallet without its fault, as section 10 of the
getting-started page fixes it. If your `lib/wallet/service.ex` still
tests `amount < balance`, save the fixed wallet again:

<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/events.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/commands.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/model.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/simulator.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/balance.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/adapter.ex -->

<!-- pd-example: lib/wallet/service.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Service do
  # A wallet that keeps a balance.
  use Agent

  def start, do: Agent.start(fn -> 0 end)

  def stop(wallet), do: Agent.stop(wallet)

  def top_up(wallet, amount) do
    Agent.get_and_update(wallet, fn balance -> {balance + amount, balance + amount} end)
  end

  def withdraw(wallet, amount) do
    Agent.get_and_update(wallet, fn balance ->
      if amount <= balance do
        {{:ok, balance - amount}, balance - amount}
      else
        {{:refused, balance}, balance}
      end
    end)
  end
end
```

Two sections below use two files of
[Failures and replay](next_failures_and_replay.md):

- `lib/wallet/peek.ex` defines `Wallet.PeekModel`, the wallet's model
  with an assign `peek` on each withdrawal, and `Wallet.PeekAdapter`,
  which acknowledges it. Its section
  ["The assigns the leaf received"](next_failures_and_replay.md#the-assigns-the-leaf-received)
  holds the file.
- `lib/wallet/typo_model.ex` defines `Wallet.TypoModel`, the wallet's
  model whose withdrawal `when:` tests `state.expected < 0` where
  `state.expected > 0` is meant. Its section
  ["No plan to blame"](next_failures_and_replay.md#no-plan-to-blame)
  holds the file.

If you skipped that page, save both files from those sections, under the
same names.

<!-- pd-doc-verify: include guides/next_failures_and_replay.md lib/wallet/peek.ex -->
<!-- pd-doc-verify: include guides/next_failures_and_replay.md lib/wallet/typo_model.ex -->

## 1. Get the report

The [run report](next_getting_started.md#run-report) is a
`%PropertyDamage.Next.Report{}`, and
`PropertyDamage.Next.Report.format/1` prints it as text. A run hands you
the report in either result:

- a passing run returns `{:ok, report}`;
- a failing run returns `{:error, failure}`, and `failure.report` holds
  the report of the same run.

Save the next script as `report.exs`:

<!-- pd-example: report.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
report =
  case PropertyDamage.Next.run(model: Wallet.Model, adapter: Wallet.Adapter, seed: 1) do
    {:ok, report} -> report
    {:error, failure} -> failure.report
  end

IO.puts(PropertyDamage.Next.Report.format(report))
```

```bash
mix run report.exs
```

```text
Run report
plans: 100

Layers
  none

Withdrawn
  none

Kept
  none

Never drawn
  none

Assigns
  every assign a port acts on must be acknowledged by that port at least once
  target Wallet.Adapter

Outcomes
  none

Skipped lane commands
  none
```

The report has a header with the number of plans, then seven sections,
each with its title on a line of its own. A section with nothing to list
reads `none`. Section 2 of this page explains each one; in short:

| Section | Lists | Taught in |
|---|---|---|
| `Layers` | the functions that gave the model's steps alternatives | [Layers](#layers) |
| `Withdrawn` | the slots a plan meant to fill and then skipped | [Withdrawn](#withdrawn) |
| `Kept` | the fields drawn in a way the new engine cannot adjust | [Kept](#kept) |
| `Never drawn` | the step specs no plan used | [Never drawn](#never-drawn) |
| `Assigns` | how often each assign was set and acknowledged | [Assigns](#assigns) |
| `Outcomes` | how often the system took each listed outcome | [Outcomes](#outcomes) |
| `Skipped lane commands` | the lane commands the new engine did not send | [Skipped lane commands](#skipped-lane-commands) |

The `Assigns` section is the exception to `none`. Its second line states
a rule in the engine's words, "every assign a port acts on must be
acknowledged by that port", where **port** is the engine's printed word
for the adapter. Its `target` line names the adapter module, even when no
step sets an assign. This page says "adapter" for both.

The counts come from the plans the run drew from its
[seed](next_getting_started.md#seed), the **search plans**. The plans of
a shrink are not counted.

## 2. The sections

Each section below says what its lines count, what the count is good
for, and where it comes from in the struct, so a script can read it too.

### plans

`plans: 100` counts the plans the run executed: up to the option `:max_plans`
(default 100) for a passing run, and up to the plan that failed first for
a failing one. `report.plans` holds the number.

### Layers

A **layer** is a function that `PropertyDamage.Next.StepSpec.rewrite/2`
applies to the model's step specs, to give a step
[alternatives](next_getting_started.md#alternative): several ways to run
([Steps with alternatives](expansions.md#stating-alternatives)). The
section has one line per layer, in the order they apply:
`<layer>: specs changed: <n>`, where `<layer>` names the function, as
`Module.name/arity` for a function captured by name. A layer that
changed 0 step specs matched none of them. For example, its function
clause may name a command module that the model does not have, through
a misspelling. The
wallet model has no layer, so the section reads `none`. `report.layers`
holds one `%{layer: name, specs_changed: n}` per layer.

### Withdrawn

The section title `Withdrawn` is not the event `Wallet.Withdrawn`: it
lists slots, and its lines name command modules.

The new engine **builds a plan again** when the predicted state it drew
the plan from turns out wrong: it draws the rest of the plan once more,
from the corrected state, and keeps each earlier draw that still fits.
A slot is **withdrawn** when, built again, the step spec the slot picked
before is no longer offered there, because its `when:` now returns
false. The new engine then skips that slot. The shrink builds a plan
again for each smaller plan it tries. A run does so when a leaf took
another listed outcome.

A **listed outcome** works like this. A simulator may return
`PropertyDamage.Next.outcomes([outcome_1, outcome_2])` instead of one list
of events, when the system may answer a command in either way. The new
engine assumes the first while it draws the plan. When the real events
match the second, the run takes it and builds the rest of the plan again
([Outcomes](#outcomes) counts them).

The next simulator lists a refusal first and a payout second, so the
plan is drawn as if every withdrawal is refused, which leaves the
balance as it was. The fixed wallet pays out instead. Each payout lowers
the balance, sometimes to 0, and makes the new engine build the rest of
the plan again. A later withdrawal step, drawn while the model assumed
the money was still there, now finds a predicted balance of 0: its
`when:`, `state.expected > 0`, returns false, and its slot is withdrawn.
The script runs 3 plans, `max_plans: 3`, to keep the report short. Save
it as `withdrawn.exs`:

<!-- pd-example: withdrawn.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.RefusalFirstSimulator do
  # A withdrawal is refused or paid out, in that order; a top-up is
  # predicted as before.
  @behaviour PropertyDamage.Model.Simulator

  import PropertyDamage.Next, only: [outcomes: 1]

  @impl true
  def simulate(%Wallet.Withdraw{amount: amount} = withdraw, state) do
    refused = [%Wallet.Refused{amount: amount, balance: state.expected}]
    outcomes([refused, Wallet.Simulator.simulate(withdraw, state)])
  end

  def simulate(command, state), do: Wallet.Simulator.simulate(command, state)
end

defmodule Wallet.RefusalFirstModel do
  # The wallet's steps and projection, with the refusal listed first.
  use PropertyDamage.Next.Model

  def steps, do: Wallet.Model.steps()
  def simulator, do: Wallet.RefusalFirstSimulator
  def command_sequence_projection, do: Wallet.Balance
end

{:ok, report} =
  PropertyDamage.Next.run(
    model: Wallet.RefusalFirstModel,
    adapter: Wallet.Adapter,
    seed: 1,
    max_plans: 3
  )

IO.puts(PropertyDamage.Next.Report.format(report))
```

```bash
mix run withdrawn.exs
```

```text
Run report
plans: 3

Layers
  none

Withdrawn
  Wallet.Withdraw at step {0, 13}

Kept
  none

Never drawn
  none

Assigns
  every assign a port acts on must be acknowledged by that port at least once
  target Wallet.Adapter

Outcomes
  Wallet.Withdraw
    outcome 1 [Wallet.Refused]: matched 0
    outcome 2 [Wallet.Withdrawn]: matched 11

Skipped lane commands
  none
```

The line names the command module of the step spec the slot had picked,
and the slot's step key: slot 13 of a one-lane plan. The `Outcomes`
section shows the rebuilds: the wallet paid out 11 withdrawals and
refused none, so the new engine built a plan again 11 times. Only one of
those payouts emptied the wallet before a withdrawal step, so one slot
was withdrawn.

The run passed. A withdrawn slot is not a failure. It is a step the plan
meant to send and did not send. Many withdrawn slots of one command say
that the outcome the model assumes is often wrong, so its plans often
run otherwise than they were drawn.
`report.withdrawn` holds one `%{key: key, command: module}` per slot.
The lines carry no plan number, so two plans that withdraw the same slot
print the same line twice. For a failing run, the section lists the
slots withdrawn while the failing plan was built, the same list as
`failure.withdrawn`.

### Kept

A **kept site** is a field of a command that gets its value in one
way: a function of a step spec, such as a `fields:` function, builds a
StreamData generator from the predicted state, and the new engine draws
the value from it. When the shrink or a plan built again changes that
state, the function builds another generator. The new engine cannot
tell whether the stored value is still one that generator could draw.
It keeps the way the value was drawn instead, which on the new generator
may give another value. The generators of PropertyDamage, such as
`integer/1`, carry their range, so the new engine can check a stored
value against the new range and keep it or draw again.

A StreamData generator in a command module's `generator/2`, as the
getting-started page allows, is not a kept site; only the functions of a
step spec make one.

The next model draws the amount of a withdrawal with `StreamData.integer/1`
in a `fields:` function. Save the script as `kept.exs`:

<!-- pd-example: kept.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.StreamDataModel do
  # Wallet.Model, with the amount of a withdrawal drawn by StreamData.
  use PropertyDamage.Next.Model

  alias PropertyDamage.Next.StepSpec
  alias Wallet.{TopUp, Withdraw}

  def steps do
    StepSpec.normalize([
      {TopUp, weight: 3},
      {Withdraw,
       when: fn %{state: state} -> state.expected > 0 end,
       fields: fn %{state: state} -> %{amount: StreamData.integer(1..state.expected)} end}
    ])
  end

  def simulator, do: Wallet.Simulator
  def command_sequence_projection, do: Wallet.Balance
end

{:ok, report} =
  PropertyDamage.Next.run(model: Wallet.StreamDataModel, adapter: Wallet.Adapter, seed: 1)

IO.puts(PropertyDamage.Next.Report.format(report))
```

```bash
mix run kept.exs
```

The run logs a warning through Elixir's `Logger` before the report; the
time at its start varies, and a log level above `:warning` hides it. The
report lists the site either way:

```text
20:28:40.549 [warning] Wallet.Withdraw, field :amount: the fields: function returned a StreamData generator. PropertyDamage's engine draws it, but cannot fit its value when the field it depends on changes: the value then follows its stored path on the new generator, and the site is on the kept list. Return one of PropertyDamage's descriptions instead: integer/1, member_of/1 or boolean/0.
Run report
plans: 100

Layers
  none

Withdrawn
  none

Kept
  fields Wallet.Withdraw amount

Never drawn
  none

Assigns
  every assign a port acts on must be acknowledged by that port at least once
  target Wallet.Adapter

Outcomes
  none

Skipped lane commands
  none
```

The line under `Kept` reads `<site> <command> <field>`: the kind of
function, the command module and the field. The warning, logged once per
site, names the fix: return `integer/1`, `member_of/1` or `boolean/0`
from the function instead, and the site leaves the list.
`report.kept` holds one map per site, and so does `failure.kept`.

### Never drawn

This section lists each step spec that no step of the search plans came
from, with why:

- `never eligible`: its `when:` returned false at every slot the run
  asked it;
- `never chosen`: its `when:` held at some slot, but the draw never
  picked it.

A step spec is **eligible** at a slot when its `when:` returns true
there. A step spec that is never drawn tests nothing, so the section
catches a `when:` that cannot hold, or a weight too small for the run's
length. `Wallet.TypoModel`, in `lib/wallet/typo_model.ex`, tests
`state.expected < 0` in the `when:` of its withdrawal where
`state.expected > 0` is meant, so a withdrawal is never eligible. Save
the script as `never_drawn_report.exs`:

<!-- pd-example: never_drawn_report.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
{:ok, report} =
  PropertyDamage.Next.run(model: Wallet.TypoModel, adapter: Wallet.Adapter, seed: 1)

IO.puts(PropertyDamage.Next.Report.format(report))
```

```bash
mix run never_drawn_report.exs
```

```text
Run report
plans: 100

Layers
  none

Withdrawn
  none

Kept
  none

Never drawn
  Wallet.Withdraw (spec 2): never eligible

Assigns
  every assign a port acts on must be acknowledged by that port at least once
  target Wallet.Adapter

Outcomes
  none

Skipped lane commands
  none
```

The run passed: no withdrawal ran, so nothing could fail. The line gives
the command module, the step spec's position in the list `steps/0`
returns, counted from 1, and the reason. `report.never_drawn` holds one
`%{spec: position, command: module, reason: :never_eligible | :never_chosen}`
per line.

To make such a run fail, give `run/1` the option `never_drawn: :fail`.
The default, `never_drawn: :report`, only lists the step specs here.
Save the script as `never_drawn_fail.exs`:

<!-- pd-example: never_drawn_fail.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
{:error, failure} =
  PropertyDamage.Next.run(
    model: Wallet.TypoModel,
    adapter: Wallet.Adapter,
    seed: 1,
    never_drawn: :fail
  )

IO.puts(PropertyDamage.Next.Failure.format(failure))
IO.inspect(failure.report.never_drawn, label: "failure.report.never_drawn")
```

```bash
mix run never_drawn_fail.exs
```

```text
Failed: {:never_drawn, [%{command: Wallet.Withdraw, reason: :never_eligible, spec: 2}]}

failure.report.never_drawn: [%{command: Wallet.Withdraw, reason: :never_eligible, spec: 2}]
```

The run returns `{:error, failure}` with the reason
`{:never_drawn, rows}`. No plan is to blame, so the printed failure is
one line, and `failure.report` holds the same counts as above.

### Assigns

An [assign](next_getting_started.md#assign) is a value the new engine
draws for the adapter rather than for the command's struct. The adapter
acknowledges each assign it acts on with
`PropertyDamage.Next.Runtime.ack/2`. This section counts both, so an
assign that the model draws and the adapter silently ignores shows up.

The section's second line states the rule: the adapter, the engine's
"port", must acknowledge at least once each assign it acts on. The
`target` line names the adapter module; the count lines below it belong
to that adapter. Each count line reads
`<command> <key>: set <n>, acknowledged <n>`. `set` counts the leaves of
the search plans that set the assign, and `acknowledged` the times the
adapter acknowledged it. An assign whose value is `false` or `nil`
counts as not set.

`lib/wallet/peek.ex` draws the assign `peek` for each withdrawal, and
its adapter acknowledges it when it is true. Save the script as
`assigns.exs`:

<!-- pd-example: assigns.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
{:ok, report} =
  PropertyDamage.Next.run(model: Wallet.PeekModel, adapter: Wallet.PeekAdapter, seed: 1)

IO.puts(PropertyDamage.Next.Report.format(report))
```

```bash
mix run assigns.exs
```

```text
Run report
plans: 100

Layers
  none

Withdrawn
  none

Kept
  none

Never drawn
  none

Assigns
  every assign a port acts on must be acknowledged by that port at least once
  target Wallet.PeekAdapter
    Wallet.Withdraw peek: set 221, acknowledged 221

Outcomes
  none

Skipped lane commands
  none
```

Every withdrawal with `peek: true` was acknowledged. Now run the same
model with `Wallet.Adapter`, which ignores every assign. Save the script
as `unacknowledged.exs`:

<!-- pd-example: unacknowledged.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
{:error, failure} =
  PropertyDamage.Next.run(model: Wallet.PeekModel, adapter: Wallet.Adapter, seed: 1)

IO.puts(PropertyDamage.Next.Failure.format(failure))
IO.puts(PropertyDamage.Next.Report.format(failure.report))
```

```bash
mix run unacknowledged.exs
```

```text
Failed: {:unacknowledged_assigns, [%{command: Wallet.Withdraw, set: 221, key: :peek, acknowledged: 0}]}

Run report
plans: 100

Layers
  none

Withdrawn
  none

Kept
  none

Never drawn
  none

Assigns
  every assign a port acts on must be acknowledged by that port at least once
  target Wallet.Adapter
    Wallet.Withdraw peek: set 221, acknowledged 0

Outcomes
  none

Skipped lane commands
  none
```

Every plan passed, and the run still failed: a step set `peek` 221 times
and the adapter acknowledged it 0 times. The failure has no plan to
blame, so its printed failure is one line, and `failure.report` holds the
counts.

An adapter that has no use for an assign lists its key in the option
`:ignored_assigns` of `run/1`. Save the script as `ignored.exs`:

<!-- pd-example: ignored.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
{:ok, report} =
  PropertyDamage.Next.run(
    model: Wallet.PeekModel,
    adapter: Wallet.Adapter,
    seed: 1,
    ignored_assigns: [:peek]
  )

IO.puts("#{report.plans} plans passed")
IO.inspect(report.assigns, label: "report.assigns")
```

```bash
mix run ignored.exs
```

```text
100 plans passed
report.assigns: %{
  Wallet.Adapter => [
    %{command: Wallet.Withdraw, set: 221, key: :peek, acknowledged: 0}
  ]
}
```

The run passes. The report still counts `peek`, acknowledged 0 times,
since the option tells the run not to require it.
`report.assigns` is a map from the adapter module to one
`%{command: module, key: key, set: n, acknowledged: n}` per count line.
The map has one key, since a run has one adapter.

### Outcomes

When a simulator lists several outcomes with
`PropertyDamage.Next.outcomes/1` ([Withdrawn](#withdrawn) shows the
call), this section counts, for each listed outcome, how many leaves of
the search plans answered real events that matched it. A count of 0 says that the run never saw the system take
that outcome, so a model that depends on it is untested there.

The next simulator says that the wallet may pay out a withdrawal or
refuse it. Save the script as `outcomes.exs`:

<!-- pd-example: outcomes.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.RefusingSimulator do
  # A withdrawal is paid out or refused; a top-up is predicted as before.
  @behaviour PropertyDamage.Model.Simulator

  import PropertyDamage.Next, only: [outcomes: 1]

  @impl true
  def simulate(%Wallet.Withdraw{amount: amount} = withdraw, state) do
    refused = [%Wallet.Refused{amount: amount, balance: state.expected}]
    outcomes([Wallet.Simulator.simulate(withdraw, state), refused])
  end

  def simulate(command, state), do: Wallet.Simulator.simulate(command, state)
end

defmodule Wallet.RefusingModel do
  # The wallet's steps and projection, with the listing simulator.
  use PropertyDamage.Next.Model

  def steps, do: Wallet.Model.steps()
  def simulator, do: Wallet.RefusingSimulator
  def command_sequence_projection, do: Wallet.Balance
end

{:ok, report} =
  PropertyDamage.Next.run(model: Wallet.RefusingModel, adapter: Wallet.Adapter, seed: 1)

IO.puts(PropertyDamage.Next.Report.format(report))
```

```bash
mix run outcomes.exs
```

```text
Run report
plans: 100

Layers
  none

Withdrawn
  none

Kept
  none

Never drawn
  none

Assigns
  every assign a port acts on must be acknowledged by that port at least once
  target Wallet.Adapter

Outcomes
  Wallet.Withdraw
    outcome 1 [Wallet.Withdrawn]: matched 450
    outcome 2 [Wallet.Refused]: matched 0

Skipped lane commands
  none
```

The section lists the command module, then one line per listed outcome:
its position in the list, counted from 1, the modules of its events, and
its count. The fixed wallet paid out every withdrawal and refused none.

Read the counts against what you expect. Put the fault of the
getting-started page back in the wallet, and this model still passes:
the wallet's refusal of a whole balance matches the listed refusal, so
the run accepts it. `Wallet.Model`, whose simulator predicts only the
payout, fails on that refusal. So listing an outcome can hide a fault
that a single prediction catches, and a count of refusals above 0 is
then the only sign of it. `report.outcomes` holds one
`%{command: module, outcome: position, events: [module], count: n}` per
line.

### Skipped lane commands

With two [lanes](next_getting_started.md#lane), a command may name a
value, such as an id, that an earlier command of its own lane creates
only when that lane runs alone. (The page linked below says the system
**mints** the value: creates it and returns it.) When the other lane's commands change
that, the earlier command creates no value, and the new engine does not
send the later one: it skips it. This section counts the skipped
commands of the search plans, one line per command module,
`<command>: skipped <n>`. The wallet runs one lane, so the section reads
`none`.
[A command whose value its lane did not mint](expansions.md#a-command-whose-value-its-lane-did-not-mint)
explains the rule. `report.skipped` holds one
`%{command: module, count: n}` per line.

## 3. Commands sent

No section counts every command the run sent. `Outcomes` counts only
the leaves whose simulator lists outcomes, and `Assigns` only the leaves
that set an assign. To count them, wrap your adapter in one that counts in
`execute/3`, and pass it a counter through the run's `:config` option,
which reaches `setup/2`. Save the script as `sent.exs`:

<!-- pd-example: sent.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.CountingAdapter do
  # Wallet.Adapter, which also counts the commands it sends, by module.
  @behaviour PropertyDamage.Next.Adapter

  @impl true
  def setup(config, runtime) do
    {:ok, wallet} = Wallet.Adapter.setup(config, runtime)
    {:ok, %{wallet: wallet, sent: config.sent}}
  end

  @impl true
  def execute(command, assigns, context) do
    Agent.update(context.sent, &Map.update(&1, command.__struct__, 1, fn n -> n + 1 end))
    Wallet.Adapter.execute(command, assigns, context.wallet)
  end

  @impl true
  def teardown(context), do: Wallet.Adapter.teardown(context.wallet)
end

{:ok, sent} = Agent.start(fn -> %{} end)

{:ok, report} =
  PropertyDamage.Next.run(
    model: Wallet.Model,
    adapter: Wallet.CountingAdapter,
    config: %{sent: sent},
    seed: 1
  )

IO.puts("#{report.plans} plans sent #{inspect(Agent.get(sent, & &1))}")
```

```bash
mix run sent.exs
```

```text
100 plans sent %{Wallet.TopUp => 1550, Wallet.Withdraw => 450}
```

The counter sees every call of `execute/3`. For a failing run, that
includes the shrink runs, which the report leaves out.

## Where next

- [Failures and replay](next_failures_and_replay.md): every line of a
  printed failure, and how to [replay](next_getting_started.md#replay)
  its [journal](next_getting_started.md#journal).
- [Running in ExUnit](next_exunit.md): the run inside `mix test`.
- [Steps with alternatives](expansions.md): layers, listed outcomes and
  two lanes.
