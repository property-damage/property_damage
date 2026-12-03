# Run report

This page is for a user of the new engine whose run passed and who wants
to know what the run exercised. A passing run says only that no plan
failed; the run report says what those plans did. After this page, you
can get the run report of a passing or a failing run, read each of its
sections, and tell from its counts whether your model drew every step
spec, whether your adapter acted on every assign, and which listed
outcomes your system took.

The page reuses the wallet project of
[Getting started with the new engine](next_getting_started.md), with the
files that sections 2 to 8 save, and two files that
[Failures and replay](next_failures_and_replay.md) adds. The terms it
uses link to their entries in the "Words" section of the getting-started
page.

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

Two sections below use the files `lib/wallet/peek.ex` and
`lib/wallet/typo_model.ex` of
[Failures and replay](next_failures_and_replay.md). If you skipped that
page, save them from its sections
["The assigns the leaf received"](next_failures_and_replay.md#the-assigns-the-leaf-received)
and ["No plan to blame"](next_failures_and_replay.md#no-plan-to-blame).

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
reads `none`. The `Assigns` section is the exception: it names the
adapter under `target` even when no step sets an assign.

The counts come from the plans the run drew from its seed, the
**search plans**. The plans of a shrink are not counted.

## 2. The sections

Each section below says what its lines count, what the count is good
for, and where it comes from in the struct, so a script can read it too.

### plans

`plans: 100` counts the plans the run executed: up to `:max_plans`
(default 100) for a passing run, and up to the plan that failed first for
a failing one. `report.plans` holds the number.

### Layers

A **layer** is a function that `PropertyDamage.Next.StepSpec.rewrite/2`
applies to the model's step specs, to give a step alternatives
([Steps with alternatives](expansions.md#stating-alternatives)). The
section has one line per layer, in the order they apply:
`<layer>: specs changed: <n>`, where `<layer>` names the function, as
`Module.name/arity` for a function captured by name. A layer that changed 0 step specs matched
nothing, which is how a misspelled pattern in a layer shows up. The
wallet model has no layer, so the section reads `none`. `report.layers`
holds one `%{layer: name, specs_changed: n}` per layer.

### Withdrawn

A slot is **withdrawn** when the new engine builds a plan again and the
step spec that the slot picked before is no longer offered there, for
example because its `when:` now returns false. The new engine then skips
that slot. A run builds a plan again when a leaf took another listed
outcome (see [Outcomes](#outcomes)), and the shrink does so for each
smaller plan it tries.

The next simulator lists a refusal first and a payout second, so every
payout makes the new engine build the rest of the plan again, from the
state after the payout. A withdrawal drawn while the model assumed a
refusal may then find the wallet empty, and its slot is withdrawn. Save
the script as `withdrawn.exs`:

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
and the slot's step key. The `Outcomes` section shows why: the wallet
paid out 11 withdrawals and refused none, so the model's first guess was
wrong 11 times. The run passed: a withdrawn slot is not a
failure, but a step the plan meant to send and did not. Many withdrawn
slots of one command say that the model's guesses, here the outcome it
assumes, often send its plans another way than they were drawn.
`report.withdrawn` holds one `%{key: key, command: module}` per slot.
The lines carry no plan number, so two plans that withdraw the same slot
print the same line twice. For a failing run, the section lists the
slots withdrawn while the failing plan was built, the same list as
`failure.withdrawn`.

### Kept

A **kept site** is a field whose value a function of a step spec, such
as a `fields:` function, draws from a StreamData generator that the
function builds from the predicted state. When the shrink or a rebuild changes the
state that generator depends on, the new engine cannot fit the stored
value to the new generator. It keeps the value's place in the
generator's shrink tree instead, which may lead to another value. The
generators of PropertyDamage, such as `integer/1`, do not have this
limit.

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

The run logs a warning before the report, and the time at the start of
the warning varies:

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

A step spec that is never drawn tests nothing, so the section catches a
`when:` that cannot hold, or a weight too small for the run's length.
The model of `lib/wallet/typo_model.ex` turns the comparison of its
`when:` around. Save the script as `never_drawn_report.exs`:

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
the command module, the step spec's place in the list `steps/0` returns,
counted from 1, and the reason. `report.never_drawn` holds one
`%{spec: place, command: module, reason: :never_eligible | :never_chosen}`
per line.

To make such a run fail, give `run/1` the option `never_drawn: :fail`.
The run then returns `{:error, failure}` with the reason
`{:never_drawn, rows}`, and the printed failure is one line:
[No plan to blame](next_failures_and_replay.md#no-plan-to-blame) shows it.
The default, `never_drawn: :report`, only lists the step specs here.

### Assigns

An [assign](next_getting_started.md#assign) is a value the new engine
draws for the adapter rather than for the command's struct. The adapter
acknowledges each assign it acts on with
`PropertyDamage.Next.Runtime.ack/2`. This section counts both, so an
assign that the model draws and the adapter silently ignores shows up.

The section's second line states the rule. In it, a **port** is the
adapter, and the `target` line names the adapter module that the counts
below it belong to; a run has one. Each count line reads `<command>
<key>: set <n>, acknowledged <n>`: how many leaves of the search plans
set the assign, and how many times the adapter acknowledged it. An
assign whose value is `false` or `nil` counts as not set.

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
counts. An adapter that has no use for an assign lists its key in the
option `:ignored_assigns` of `run/1`, for example `ignored_assigns:
[:peek]`, and the run then passes. `report.assigns` maps the adapter
module to one `%{command: module, key: key, set: n, acknowledged: n}` per
line.

### Outcomes

An [outcome](next_getting_started.md#outcome) is one list of events a
command may lead to. When a simulator lists several outcomes with
`PropertyDamage.Next.outcomes/1`, this section counts, for each listed
outcome, how many leaves of the search plans answered real events that
matched it. A count of 0 says that the run never saw the system take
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
its place in the list, counted from 1, the modules of its events, and its
count. The fixed wallet paid out every withdrawal and refused none.

Read the counts against what you expect. With the fault of the
getting-started page in the wallet, this model passes too: the refusal
of a whole balance matches the listed refusal. Only a count of refusals
above 0 would show the fault, so a listed outcome can hide a fault that
the comparison of a single outcome catches. `report.outcomes` holds one
`%{command: module, outcome: place, events: [module], count: n}` per
line.

### Skipped lane commands

With two [lanes](next_getting_started.md#lane), a command may name a
value, such as an id, that an earlier command of its own lane creates
only when that lane runs alone. When the other lane's commands change
that, the earlier command creates no value, and the new engine does not
send the later one: it skips it. This section counts the skipped
commands of the search plans, one line per command module,
`<command>: skipped <n>`. The wallet runs one lane, so the section reads
`none`.
[A command whose value its lane did not mint](expansions.md#a-command-whose-value-its-lane-did-not-mint)
explains the rule. `report.skipped` holds one
`%{command: module, count: n}` per line.

## 3. Commands sent

The report does not count the commands the run sent, nor the commands
of each kind. To count them, wrap your adapter in one that counts in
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
  printed failure, and how to replay its journal.
- [Running in ExUnit](next_exunit.md): the run inside `mix test`.
- [Steps with alternatives](expansions.md): layers, listed outcomes and
  two lanes.
