# Steps with alternatives

This page is for a developer who has worked through
[Getting started with the new engine](next_getting_started.md) and
kept its `wallet` project. After it, you can give a step more than one
way to run, read a failure inside such a step, let a simulator list
several correct answers of your system, and run steps in two
interleaved lanes.

A step with alternatives lets one generated step run in more than one
way. A top-up of 50 can run as one top-up of 50, or as a top-up of 20
followed by a top-up of 30. The new engine picks one way for each step
it draws, sends the commands of that way to the system one after
another, and checks the result. When a run fails, the shrink reduces
the plan, and the way each step ran is part of what it reduces.

Like getting started, this page covers the new engine,
`PropertyDamage.Next`, which is not released yet
([Which engine is which](next_getting_started.md#which-engine-is-which)).

## Words this page uses

Every term on this page has an entry in the glossary
[Words](next_getting_started.md#words) of the getting-started page.
Besides the terms of getting started, this page leans on
[alternative](next_getting_started.md#alternative),
[sequence](next_getting_started.md#sequence),
[entry](next_getting_started.md#entry),
[scope](next_getting_started.md#scope),
[leaf](next_getting_started.md#leaf),
[outcome](next_getting_started.md#outcome),
[lane](next_getting_started.md#lane),
[prefix](next_getting_started.md#prefix),
[schedule](next_getting_started.md#schedule),
[yield](next_getting_started.md#yield),
[assign](next_getting_started.md#assign) and
[placeholder](next_getting_started.md#placeholder). Each section below
also defines its terms where it first uses them.

## Quickstart

The quickstart continues the `wallet` project. It puts a new fault
into the wallet: the wallet accepts a top-up of less than 5 but never
credits it. The model of getting started draws top-ups of 10 or more,
so a single top-up never shows the fault. A top-up that runs as two
smaller top-ups does.

### Before you start

You need the project as sections 1 to 10 of getting started leave it,
with the fixed wallet. These files of `lib/wallet/` stay as they are:
`events.ex`, `commands.ex`, `model.ex`, `simulator.ex`, `balance.ex`
and `adapter.ex`. This page changes `service.ex`, and adds files and
scripts next to the others. The files of section 11 may stay too;
nothing on this page uses them.

<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/service.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/events.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/commands.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/model.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/simulator.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/balance.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/adapter.ex -->

### 1. Put a fault in the wallet

Replace `lib/wallet/service.ex` with a wallet whose top-up loses any
amount of less than 5. Its withdrawal is the fixed one of getting
started:

<!-- pd-example: lib/wallet/service.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Service do
  # A wallet that keeps a balance. Fault: a top-up of less than 5 is
  # accepted, but the wallet never credits it.
  use Agent

  def start, do: Agent.start(fn -> 0 end)

  def stop(wallet), do: Agent.stop(wallet)

  def top_up(wallet, amount) do
    Agent.get_and_update(wallet, fn balance ->
      new_balance = if amount < 5, do: balance, else: balance + amount
      {new_balance, new_balance}
    end)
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

### 2. Give the top-up two alternatives

Save a second model as `lib/wallet/split_model.ex`. It draws top-ups
only, and gives each top-up two
[alternatives](next_getting_started.md#alternative): it runs as drawn,
or as two top-ups that add up to it.

<!-- pd-example: lib/wallet/split_model.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.SplitModel do
  # One kind of step: a top-up, which runs as it is or as two top-ups
  # that add up to it.
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]
  import PropertyDamage.Next.Gen, only: [integer: 1]

  alias PropertyDamage.Next.StepSpec
  alias Wallet.TopUp

  def steps do
    StepSpec.rewrite([TopUp], once(&split/1))
  end

  defp split(%StepSpec{command: TopUp}) do
    [
      parent(),
      {[
         {TopUp, fields: fn %{shared: shared} -> %{amount: shared.first} end},
         {TopUp,
          fields: fn %{parent: top_up, shared: shared} ->
            %{amount: top_up.amount - shared.first}
          end}
       ], shared: fn %{parent: top_up} -> %{first: integer(1..(top_up.amount - 1))} end}
    ]
  end

  def simulator, do: Wallet.Simulator
  def command_sequence_projection, do: Wallet.Balance
end
```

- `StepSpec.rewrite/2` takes a list of step specs and a function, and
  gives the function each step spec. Here the list holds one step spec,
  `TopUp`.
- `split/1` returns the top-up's two alternatives. `parent()` sends the
  drawn command as it is. The tuple holds a
  [sequence](next_getting_started.md#sequence): a list of two
  [entries](next_getting_started.md#entry), each a top-up, which the new
  engine sends one after the other.
- `shared:` draws the first part once, from 1 to one less than the drawn
  amount. The first entry takes that part, and the second takes the
  rest of the drawn amount, which `parent` holds.
- `once/1` applies `split/1` to the step specs `rewrite/2` receives, not
  again to the two top-ups it returns.
- A model module does not `use PropertyDamage.Next.Command`, so it
  imports the generators it uses, here `integer/1`, from
  `PropertyDamage.Next.Gen`.

[Stating alternatives](#stating-alternatives) explains each part in
full. The model reuses `Wallet.Simulator` and `Wallet.Balance` of
getting started. The check of `Wallet.Balance` runs after a withdrawal,
which this model never draws, so the comparison is what finds the
fault.

### 3. Run it

Create `split.exs` in the project directory:

<!-- pd-example: split.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
case PropertyDamage.Next.run(model: Wallet.SplitModel, adapter: Wallet.Adapter, seed: 1) do
  {:ok, report} -> IO.puts("#{report.plans} plans passed")
  {:error, failure} -> IO.puts(PropertyDamage.Next.Failure.format(failure))
end
```

```bash
mix run split.exs
```

The run fails, and the script prints the shrunk plan:

```text
Failed at leaf {{0, 5}, 0} of step {0, 5} (TopUp): {:events_differ, {{0, 5}, 0}, [%Wallet.ToppedUp{amount: 1, balance: 1}], [%Wallet.ToppedUp{amount: 1, balance: 0}]}
Either the system under test or the simulator is wrong; PropertyDamage cannot tell which.
Steps
  {0, 5} %Wallet.TopUp{amount: 10}
    {{0, 5}, 0} %Wallet.TopUp{amount: 1}
    {{0, 5}, 1} %Wallet.TopUp{amount: 9}
Shrink runs: 8
```

### 4. Read the failure

[Read the failure](next_getting_started.md#9-read-the-failure), section 9
of getting started, reads a failure line by line, and
[Failures and replay](next_failures_and_replay.md) explains every line
a failure can print. What is new here is the
[leaf](next_getting_started.md#leaf): a command the new engine sends.
A step that picks a sequence sends one leaf per entry.

- The first line names the leaf that was sent when the run failed:
  `{{0, 5}, 0}` of step `{0, 5}`, a `TopUp`. A leaf key is
  `{step_key, n}`: the leaf at place `n` of the step's sequence,
  counted from 0. After the colon, the reason says that the wallet
  reported a balance of 0 where the simulator predicted 1.
- Under `Steps`, the line of step `{0, 5}` shows its drawn command, a
  top-up of 10. The two lines indented below it are its leaves. The
  step picked the sequence, so the new engine sent a top-up of 1, then
  a top-up of 9. The wallet did not credit the top-up of 1, so the run
  failed at that leaf.

The shrunk plan is the smallest the model can build that still fails. A
top-up is at least 10. The split's first part is at least 1, and the
wallet loses any top-up of less than 5.

A raise inside the adapter prints by its message on one line: a message
that spans lines is joined by spaces, for example `raised KeyError: key
:id not found in: %{}`. `failure.reason` keeps the exception.

### 5. Fix the wallet and run again

Put back the fixed wallet of
[Fix the wallet and run again](next_getting_started.md#10-fix-the-wallet-and-run-again),
section 10 of getting started, in
`lib/wallet/service.ex`:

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

Run the same script again:

```bash
mix run split.exs
```

```text
100 plans passed
```

The rest of this page uses the fixed wallet. Each later example adds a
file under `lib/wallet/`, or a script in the project directory that you
run with `mix run`, as getting started does.

## The checks a run accepts

A [check](next_getting_started.md#check) is a function of a projection
marked with `@check`. Its first argument is that projection's state.
Getting started uses one form, `every: Wallet.Withdraw`. The new engine
runs five forms:

- `@check every: N` runs after every Nth command or event.
- `@check every: CommandModule` runs after each command or event of that
  module, as `Wallet.Balance` does with `Wallet.Withdraw`.
- `@check every: [CommandModule, ...]` runs after each command or event of
  any listed module. A module listed twice runs the check once.
- `@check at: :startup` runs once per execution, after `setup/2` and before
  the first leaf, on the projection's initial state.
- `@check at: :teardown` runs once per execution, after the last leaf and
  before `teardown/1`, on the final state.

Each leaf is a command, so a check that names a command module runs
after each leaf of that module, inside a sequence too.

The second argument of a check that follows steps is the command or event.
For `at: :startup` and `at: :teardown` it is the phase atom, `:startup` or
`:teardown`. A check fails when it returns `false` or `nil`, returns
`{:fail, message}`, or raises (`PropertyDamage.fail!/2` raises).

The next projection holds one check of each new form. A model names
such a projection, run for its checks, in `check_projections/0`. The
list of the first check names `Wallet.TopUp`, a command, and
`Wallet.ToppedUp`, an event, so the check runs after both. Save the
projection and its model as `lib/wallet/audit.ex`:

<!-- pd-example: lib/wallet/audit.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Audit do
  # The balance the wallet reported last.
  use PropertyDamage.Model.Projection

  @impl true
  def init, do: %{balance: 0}

  @impl true
  def apply(state, %Wallet.ToppedUp{balance: balance}), do: %{state | balance: balance}

  @check every: [Wallet.TopUp, Wallet.ToppedUp]
  def balance_not_negative(state, _command_or_event), do: state.balance >= 0

  @check at: :startup
  def starts_empty(state, :startup), do: state.balance == 0

  @check at: :teardown
  def ends_not_negative(state, :teardown), do: state.balance >= 0
end

defmodule Wallet.AuditModel do
  # The steps of Wallet.SplitModel, with the audit projection added.
  use PropertyDamage.Next.Model

  def steps, do: Wallet.SplitModel.steps()
  def simulator, do: Wallet.Simulator
  def command_sequence_projection, do: Wallet.Balance
  def check_projections, do: [Wallet.Audit]
end
```

Run it with a script, `audit.exs`:

<!-- pd-example: audit.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
{:ok, report} =
  PropertyDamage.Next.run(model: Wallet.AuditModel, adapter: Wallet.Adapter, seed: 1)

IO.puts("#{report.plans} plans passed")
```

```bash
mix run audit.exs
```

```text
100 plans passed
```

A teardown check runs only when every leaf passed, so it sees the state
after the whole plan. A teardown check that fails, fails the run at the
step `:teardown`; a startup check that fails, fails it at the step
`:startup`, before any leaf reaches the adapter. In both, `failure.sent_assigns` is `nil`, and the
reason is `{:check, name, message}`.
[At startup and at teardown](next_failures_and_replay.md#at-startup-and-at-teardown)
shows the first line each prints, and
[The first line](next_failures_and_replay.md#1-the-first-line) lists
every place a first line can name. The next check expects an empty
wallet at the end, which no top-up leaves, so it fails after the first
plan. Save the script as `drained.exs`:

<!-- pd-example: drained.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Drained do
  # Expects a wallet with no balance at the end.
  use PropertyDamage.Model.Projection

  @impl true
  def init, do: %{balance: 0}

  @impl true
  def apply(state, %Wallet.ToppedUp{balance: balance}), do: %{state | balance: balance}

  @check at: :teardown
  def wallet_is_empty(state, :teardown) do
    state.balance == 0 or PropertyDamage.fail!("the wallet holds #{state.balance}")
  end
end

defmodule Wallet.DrainedModel do
  # The steps of Wallet.SplitModel, with the teardown check added.
  use PropertyDamage.Next.Model

  def steps, do: Wallet.SplitModel.steps()
  def simulator, do: Wallet.Simulator
  def command_sequence_projection, do: Wallet.Balance
  def check_projections, do: [Wallet.Drained]
end

{:error, failure} =
  PropertyDamage.Next.run(model: Wallet.DrainedModel, adapter: Wallet.Adapter, seed: 1)

:teardown = failure.step
nil = failure.sent_assigns

failure |> PropertyDamage.Next.Failure.format() |> String.split("\n") |> hd() |> IO.puts()
```

```bash
mix run drained.exs
```

The script prints the first line of the failure:

```text
Failed at teardown, after the last step: {:check, :wallet_is_empty, "the wallet holds 10"}
```

The shrink keeps a teardown failure at teardown: a plan that fails at a
step never replaces it, and the reverse holds too. A startup failure does
not depend on the steps, so it shrinks to a plan with no step.

The new engine differs from today's engine, `PropertyDamage.run/1`, in two
ways. It has no pollers, so the teardown point is after the last leaf, not
after pollers settle. It runs one target, so no teardown check runs after
a failed execution.

The new engine does not support `@eventually` yet: its state changes
only when a leaf returns, and nothing else delivers events. A model
with an `@eventually` check, or with any form not listed above, raises
`ArgumentError` when the run loads it, naming the check.

## Stating alternatives

`PropertyDamage.Next.StepSpec.rewrite/2` is the one function that gives
a step alternatives. It takes the step specs and a function. The new
engine calls the function with each step spec. The function returns the
step spec unchanged, or a list of alternatives for it.

```elixir
StepSpec.rewrite([TopUp], once(&split/1))
```

`rewrite/2` normalizes its list itself: it takes command modules,
`{Module, options}` tuples and step specs, and returns step specs. The
[run report](next_run_report.md#layers) calls each function given to
`rewrite/2` a layer, and prints a `Layers` section with one line per
layer.

### The alternatives

The list the function returns holds one or more alternatives:

- `parent()` sends the drawn command as it is.
- A list of entries is a sequence: the new engine sends its entries one
  after another.
- Either one inside a tuple with options: `{parent(), weight: 3}` or
  `{[entry, entry], weight: 1, when: ..., shared: ...}`.

The new engine picks one alternative by weight each time it draws the
step. An alternative without `weight:` counts 1. The order matters to the
shrink: it lowers a pick toward the first alternative, so put the
plainest one, usually `parent()`, first.

The tuple of a sequence also takes:

- `when:` a function that says whether the new engine may pick the
  sequence. It receives a scope (see [The scope](#the-scope)), and its
  `state` and `parent` fields are the ones it can use.
- `shared:` a map, or a function of the scope that returns one. The new
  engine draws its values once per pick, and every entry of the sequence
  reads them under `shared`.

The quickstart's split uses `shared:` to draw the first part once, so
that both entries agree on it. Its top-ups are always 10 or more, so the
split needs no `when:`. A model whose amounts can be 1 would add
`when: fn %{parent: top_up} -> top_up.amount >= 2 end`, because a top-up
of 1 cannot split into two top-ups of at least 1.

### The scope

Every function you give to `when:`, `fields:` or `shared:` takes exactly
one argument: a `PropertyDamage.Next.Scope`. A function of any other
arity raises `ArgumentError` when the model loads. The same function may
sit at a step, at an alternative or at an entry, so every place passes
the same struct with the same four fields. A pattern such as
`fn %{state: state} -> ... end` reads it, and so does `scope.state`.

What each field holds depends on the place:

| Place | `state` | `parent` | `shared` | `predicted` |
|---|---|---|---|---|
| a step of `steps/0` (`when:`, `fields:`) | the predicted state | `nil` | `%{}` | `%{}` |
| an alternative (`when:`, `shared:`) | the predicted state; for an alternative of an entry, the predicted state after the earlier leaves | the drawn command being expanded | `%{}` | `%{}` |
| an entry of a sequence (`when:`, `fields:`) | the predicted state after the earlier leaves | the drawn command being expanded | the values the sequence drew with `shared:` | the events predicted for each earlier named entry of the sequence |

A field that does not apply at a place holds an empty value there. A
function that reads only `state` therefore matches at every place.

`predicted` maps each `as:` name to the list of events the simulator
predicts for that entry. A name appears only after its entry was
predicted. It never holds the names of an outer sequence: an entry of a
nested expansion sees its own sequence only.

Two functions of `PropertyDamage.Next.Command` read it:

- `event(scope, name, Module)` returns the one event of `Module` that
  the entry `name` predicts. It raises `ArgumentError` when the entry
  predicts none or several, and when no earlier entry has that name.
- `event?(scope, name, Module)` returns `true` when the entry `name`
  predicts exactly one event of `Module`, and `false` in every other
  case. It never raises for those cases.

A value your system makes is a `PropertyDamage.Next.Placeholder` in
`predicted` and in `state`. A function can pass it on, but cannot test it.

### Entries

An entry is one of:

- a command module, such as `TopUp`;
- `{Module, options}`, with `fields:`, `as:`, `assigns:` and `when:`;
- `parent()`, which sends the drawn command as one entry of the sequence.

`weight:` on an entry raises `ArgumentError`: the new engine picks among
alternatives, not among entries.

`fields:` is a map, or a function that returns a map. The new engine
hands the map to the command's `generator/2` exactly as written, and the
generator merges it over its own map. The function receives the scope.
Every key must be a field of the command's struct. Otherwise the new
engine raises `ArgumentError`: for a map when the model loads, for a
function when it draws the entry.

A function can read other draws, so the new engine treats a StreamData
generator it returns as it treats one that a `from/2` function returns:
it draws the generator, warns about it once and lists it in the plan's
`kept`, or raises with `dependent_stream_data: :raise`. Return one of the
new engine's own generators, `integer/1`, `member_of/1` or `boolean/0`,
to avoid both ([Kept](next_run_report.md#kept) shows the warning and the
list).

The next model lets a top-up run as itself followed by a confirmation of
the balance. It names the first entry with `as:` and reads its predicted
event in a later entry with `event/3`. The confirmation also carries a
gate, which the next section explains. Save the script as
`confirmed.exs`:

<!-- pd-example: confirmed.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Confirm do
  # Asks the wallet to confirm the balance it reported.
  use PropertyDamage.Next.Command

  defstruct [:balance]
end

defmodule Wallet.ConfirmedModel do
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]
  import PropertyDamage.Next.Command, only: [event: 3, event?: 3]

  alias PropertyDamage.Next.StepSpec
  alias Wallet.{Confirm, ToppedUp, TopUp}

  def steps do
    StepSpec.rewrite([TopUp], once(&confirmed/1))
  end

  # A top-up runs as it is, or as the same top-up followed by a
  # confirmation of the balance it predicts.
  defp confirmed(%StepSpec{command: TopUp}) do
    [
      parent(),
      [
        {TopUp, fields: fn %{parent: top_up} -> %{amount: top_up.amount} end, as: :top_up},
        {Confirm,
         when: fn scope -> event?(scope, :top_up, ToppedUp) end,
         fields: fn scope -> %{balance: event(scope, :top_up, ToppedUp).balance} end}
      ]
    ]
  end

  def simulator, do: Wallet.ConfirmedSimulator
  def command_sequence_projection, do: Wallet.Balance
end

defmodule Wallet.ConfirmedSimulator do
  @behaviour PropertyDamage.Model.Simulator

  @impl true
  def simulate(%Wallet.Confirm{}, _state), do: []
  def simulate(command, state), do: Wallet.Simulator.simulate(command, state)
end

plan = PropertyDamage.Next.plan(Wallet.ConfirmedModel, 3)

for step <- Enum.take(plan.steps, 3), leaf <- step.leaves do
  IO.puts("#{inspect(leaf.key)} #{inspect(leaf.command)}")
end
```

```bash
mix run confirmed.exs
```

The script builds the plan of seed 3 without running it
(`PropertyDamage.Next.plan/3`, which
[What generation does with alternatives](#what-generation-does-with-alternatives)
explains), and prints the leaves of its first three steps, each with
its leaf key:

```text
{0, 1} %Wallet.TopUp{amount: 23}
{0, 2} %Wallet.TopUp{amount: 35}
{{0, 3}, 0} %Wallet.TopUp{amount: 13}
{{0, 3}, 1} %Wallet.Confirm{balance: 71}
```

Every step of this model has alternatives. For a step without them,
`step.leaves` is `nil`, so a loop over a model that mixes both reads
`step.leaves || []`.

Steps `{0, 1}` and `{0, 2}` picked `parent()`, so each sent one leaf,
whose key is the step's key. Step `{0, 3}` picked the sequence: a top-up
of 13, then a confirmation of the balance that top-up predicts, 71
(23 + 35 + 13).

`Wallet.Confirm` defines no `generator/2`, so it uses the default one,
which returns the fields as they are. The adapter would need a clause for
`Wallet.Confirm` before this model could run.

### Gating an entry

`when:` on an entry is a gate. The new engine calls it with the entry's
scope before it draws the entry, once per draw. `false` or `nil` withholds the entry,
and any other value keeps it. A withheld entry is not sent, predicts
nothing and draws nothing. The entries after it keep their positions, so
their keys do not move.

A gate reads predictions. It may not test a value your system makes: that
value is a placeholder when the gate runs, because nothing has been sent
yet. A gate can ask what the simulator predicts, for example whether an
earlier entry predicts an `Authorized` event or a `Declined` one.

Take a `Pay` that runs as an authorization followed by a capture. The
capture makes sense only if the simulator predicts that the authorization
succeeds:

```elixir
defp pay_in_two(%StepSpec{command: Pay}),
  do: [
    parent(),
    [
      {Authorize, fields: fn %{parent: pay} -> %{amount: pay.amount} end, as: :auth},
      {Capture,
       when: fn scope -> event?(scope, :auth, Authorized) end,
       fields: fn scope ->
         %{authorization: event(scope, :auth, Authorized).authorization}
       end}
    ]
  ]
```

When the simulator predicts a `Declined` event for the authorization,
`event?/3` answers `false`, so the new engine sends no capture. A step
spec given as an entry keeps its `when:` as the entry's gate. A
`parent()` entry has no gate.

The gate travels with the step spec. Here is one step spec, `capture`,
with a gate that states when a capture is valid: it holds while the last
authorization the model predicted was granted. The author uses the step
spec as a step and as entry 2 of the sequence a payment runs as. The
sequence is an authorization, then the capture. Save the payment model
as `lib/wallet/gate.ex`:

<!-- pd-example: lib/wallet/gate.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Gate.Authorized do
  defstruct [:amount]
end

defmodule Gate.Declined do
  defstruct [:amount]
end

defmodule Gate.Captured do
  defstruct [:amount]
end

defmodule Gate.Refunded do
  defstruct [:amount]
end

defmodule Gate.Pay do
  use PropertyDamage.Next.Command

  defstruct [:amount]

  def generator(_state, fields), do: Map.merge(%{amount: integer(1..20)}, fields)
end

defmodule Gate.Authorize do
  # `decline` says whether the system declines the authorization.
  use PropertyDamage.Next.Command

  defstruct [:amount, :decline]

  def generator(_state, fields), do: Map.merge(%{decline: boolean()}, fields)
end

defmodule Gate.Capture do
  use PropertyDamage.Next.Command

  defstruct [:amount]

  def generator(_state, fields), do: Map.merge(%{amount: integer(1..20)}, fields)
end

defmodule Gate.Refund do
  use PropertyDamage.Next.Command

  defstruct [:amount]

  def generator(_state, fields), do: Map.merge(%{amount: integer(1..5)}, fields)
end

defmodule Gate.RefundAll do
  use PropertyDamage.Next.Command

  defstruct []
end

defmodule Gate.Books do
  # `authorized` is 1 while the last authorization predicted was granted and
  # 0 once one was declined; `refunds` counts the refunds predicted.
  use PropertyDamage.Model.Projection

  @impl true
  def init, do: %{authorized: 0, refunds: 0}

  @impl true
  def apply(state, %Gate.Authorized{}), do: %{state | authorized: 1}
  def apply(state, %Gate.Declined{}), do: %{state | authorized: 0}
  def apply(state, %Gate.Refunded{}), do: %{state | refunds: state.refunds + 1}
  def apply(state, _event), do: state
end

defmodule Gate.Simulator do
  @behaviour PropertyDamage.Model.Simulator

  @impl true
  def simulate(%Gate.Pay{amount: amount}, _state), do: [%Gate.Authorized{amount: amount}]

  def simulate(%Gate.Authorize{decline: true, amount: amount}, _state),
    do: [%Gate.Declined{amount: amount}]

  def simulate(%Gate.Authorize{amount: amount}, _state), do: [%Gate.Authorized{amount: amount}]
  def simulate(%Gate.Capture{amount: amount}, _state), do: [%Gate.Captured{amount: amount}]
  def simulate(%Gate.Refund{amount: amount}, _state), do: [%Gate.Refunded{amount: amount}]
  def simulate(%Gate.RefundAll{}, _state), do: []
end

defmodule Gate.AuthorizeModel do
  # `capture` is one step spec, used as a step and as entry 2 of the
  # sequence a payment runs as. Its gate holds while the last authorization predicted
  # was granted.
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]

  alias PropertyDamage.Next.StepSpec

  def capture, do: {Gate.Capture, when: fn %{state: state} -> state.authorized > 0 end}

  def steps, do: StepSpec.rewrite([Gate.Pay, capture()], once(&pay_in_two/1))

  defp pay_in_two(%StepSpec{command: Gate.Pay}),
    do: [
      parent(),
      [{Gate.Authorize, fields: fn %{parent: pay} -> %{amount: pay.amount} end}, capture()]
    ]

  defp pay_in_two(spec), do: spec

  def simulator, do: Gate.Simulator
  def command_sequence_projection, do: Gate.Books
end
```

Entry 2 is sent when the model predicts that entry 1 authorized. When the
model predicts a decline, the state still says no authorization is held,
the gate fails, and PropertyDamage sends no capture of that payment. The reused gate
does what the author would have written by hand. Over 40 seeds, the model
draws sequences with and without a capture. Save the script as
`gate.exs`:

<!-- pd-example: gate.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
# Pay sequences by whether a capture follows the authorization.
sequences =
  for seed <- 1..40,
      %{path: {1, [_authorize | rest]}} <-
        PropertyDamage.Next.plan(Gate.AuthorizeModel, seed, max_steps: 8).steps,
      do: rest != []

IO.inspect(Enum.frequencies(sequences))
```

```bash
mix run gate.exs
```

```text
%{false: 50, true: 52}
```

Fifty sequences hold no capture, because their authorization was declined,
and 52 hold one.

A gate can serve two purposes. The gate of `capture` says when the command
is valid. Another gate shapes the plan: it limits how often a step is
picked. Reused as an entry, a limiting gate can withhold part of a
sequence. Here `refund` is picked while fewer than 3 refunds are
predicted, and it is also both entries of the sequence a `RefundAll` runs
as. Save the script as `refunds.exs`:

<!-- pd-example: refunds.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Gate.RefundModel do
  # `refund` is one step spec, used as a step and as both entries of the sequence
  # a `RefundAll` runs as. Its gate holds while fewer than 3 refunds are
  # predicted.
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]

  alias PropertyDamage.Next.StepSpec

  def refund, do: {Gate.Refund, when: fn %{state: state} -> state.refunds < 3 end}

  def steps, do: StepSpec.rewrite([Gate.RefundAll, refund()], once(&refund_all/1))

  defp refund_all(%StepSpec{command: Gate.RefundAll}), do: [parent(), [refund(), refund()]]
  defp refund_all(spec), do: spec

  def simulator, do: Gate.Simulator
  def command_sequence_projection, do: Gate.Books
end

# RefundAll sequences by the number of refunds they send.
refunds =
  for seed <- 1..40,
      %{path: {1, commands}} <-
        PropertyDamage.Next.plan(Gate.RefundModel, seed, max_steps: 8).steps,
      do: length(commands)

IO.inspect(Enum.frequencies(refunds))
```

```bash
mix run refunds.exs
```

```text
%{0 => 100, 1 => 12, 2 => 25}
```

A `RefundAll` drawn with 2 refunds predicted sends one refund where its
author meant two. Entry 1 asks the gate on a state with 2 refunds and is
sent. Entry 2 asks it on the state after entry 1, with 3 refunds, and is
withheld. The 12 sequences of one refund are those. With fewer than 2
refunds predicted, the sequence sends two (25 of them), and with 3 or more
it sends none (100). The plan is valid and the run passes, because the
simulator predicts one refund and the system makes one. Only a count of
the commands sent shows the effect.

A step spec's own `when:` is asked wherever the step spec is used. As a
step, it is asked on the state before the step. As an entry of a sequence, it is asked
on the state after the earlier entries of the same sequence, as the
earlier entries predict it. If a gate states when a command is valid, that
is the rule you want. If it limits how often the command is picked, write
the entry without it, or with a gate of its own.

### Names of any term

`as:` takes any term, and `nil` means no name. A model that builds a
sequence in a loop gives each entry its own name from the loop. Save the
script as `many.exs`:

<!-- pd-example: many.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.ManyModel do
  # A top-up runs as it is, or as three top-ups of a third each. Each
  # entry has a name that holds its number.
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]
  import PropertyDamage.Next.Command, only: [event: 3]

  alias PropertyDamage.Next.StepSpec
  alias Wallet.{ToppedUp, TopUp}

  def steps do
    StepSpec.rewrite([TopUp], once(&in_three/1))
  end

  defp in_three(%StepSpec{command: TopUp}) do
    [
      parent(),
      for i <- 1..3 do
        {TopUp,
         fields: fn %{parent: top_up} = scope ->
           %{amount: amount(scope, top_up, i)}
         end,
         as: {:top_up, i}}
      end
    ]
  end

  # The first top-up is a third of the parent. A later one repeats the
  # amount that the first one predicts.
  defp amount(_scope, top_up, 1), do: div(top_up.amount, 3)
  defp amount(scope, _top_up, _i), do: event(scope, {:top_up, 1}, ToppedUp).amount

  def simulator, do: Wallet.Simulator
  def command_sequence_projection, do: Wallet.Balance
end

plan = PropertyDamage.Next.plan(Wallet.ManyModel, 3)

for step <- Enum.take(plan.steps, 3), leaf <- step.leaves do
  IO.puts("#{inspect(leaf.key)} #{inspect(leaf.command)}")
end
```

```bash
mix run many.exs
```

The script prints the leaves of the first three steps of seed 3:

```text
{0, 1} %Wallet.TopUp{amount: 23}
{0, 2} %Wallet.TopUp{amount: 35}
{{0, 3}, 0} %Wallet.TopUp{amount: 4}
{{0, 3}, 1} %Wallet.TopUp{amount: 4}
{{0, 3}, 2} %Wallet.TopUp{amount: 4}
```

Step `{0, 3}` drew a top-up of 13 and picked the sequence. The first
entry takes a third of 13, rounded down to 4, and the two later entries
repeat the amount the first one predicts.

Two entries of one sequence may not share a name. A name that holds a
function, a pid, a reference or a port, at any depth, also raises
`ArgumentError`: such a value differs from one run to the next, so a
saved journal could not match it. One name may appear in two different
sequences. The new engine checks names where it builds a sequence, which
is when the model loads, or during generation for the entries a `recurse/1` function
creates.

### Assigns

An [assign](next_getting_started.md#assign) is a value the new engine
draws for your adapter rather than for the command's struct, for example whether to retry a request. A step or an
entry sets assigns with `assigns:`, a map from key to generator, or a
function of the drawn command. A leaf receives the assigns of every
level above it, merged with `Map.merge/2` from the step down, its own
last. A `parent()` entry adds none of its own.

The adapter receives a leaf's assigns as the second argument of
`execute/3`. It must acknowledge each assign it acts on with
`PropertyDamage.Next.Runtime.ack/2`. A run in which some step set an
assign that no call acknowledged fails with
`{:unacknowledged_assigns, rows}`, so an adapter cannot silently ignore
an assign the model draws.

The call is `Runtime.ack(runtime, key)`. `runtime` is the
[runtime](next_getting_started.md#runtime) the adapter's `setup/2`
receives as its second argument, so the adapter keeps
it in the context `setup/2` returns, where `execute/3` can reach it.

An assign whose value is `nil` or `false` counts as not set. The adapter
must not acknowledge it: `ack/2` raises
`PropertyDamage.Next.AcknowledgedUnsetAssignError` for a key that is
absent, `nil` or `false`.

The first argument must be that runtime. `ack/2` raises
`PropertyDamage.Next.AcknowledgedWithoutRuntimeError` for any other first
argument, such as the adapter's own context, whatever the key. Like the
other two errors, it is a misuse of PropertyDamage and not a failure of the
system:
`PropertyDamage.Next.run/1` and `PropertyDamage.Next.replay/2` raise it,
and a run does not shrink it.

An adapter that never acts on an assign lists its key in the
`:ignored_assigns` option of `PropertyDamage.Next.run/1`. The new engine
refuses a listed key that no step spec sets, which catches a typo, but it
reads only the keys of `assigns:` maps. It cannot see the keys an
`assigns:` function returns, because the function runs only when the new
engine draws a step. While any step spec of the model holds such a
function, the new engine accepts every listed key, so a misspelled key
is not refused.

[The assigns the leaf received](next_failures_and_replay.md#the-assigns-the-leaf-received)
shows how a failure prints a leaf's assigns, and
[Assigns](next_run_report.md#assigns) shows what the run report says
about them.

### `once/1`, `recurse/1` and later functions

The function you give `rewrite/2` may return entries of the same command
as the step spec it receives. The quickstart's split returns two `TopUp`
entries. Should the new engine apply the function to those entries too?
You decide by wrapping the function:

- `once(fun)` applies `fun` only to the step specs `rewrite/2` receives. A
  split top-up splits once.
- `recurse(fun)` also applies `fun` to the entries it returned, one level
  at a time. A half of a split top-up may split again, and so on.

A bare function that would expand an entry it returned raises when the
model loads, and the message names both wrappers. To find out, the new
engine calls a bare function once more on each entry it returned, so keep
side effects out of it. A recursive split needs a `when:` that stops it:
the new engine raises during generation when a leaf would sit more than
32 levels below its step. Each level wraps the key of its node, so the
leaf key `{{{0, 7}, 0}, 1}` is the second entry of the first entry of
step `{0, 7}`.

`recurse(fun)` applies `fun` to every entry it returned, whatever the
entry's command. In a model whose sequences hold entries of other
commands, `fun` needs a clause for each command it can meet. A clause
that returns its step spec unchanged leaves that step spec or entry as
it is. If
no clause matches, generation raises `FunctionClauseError`. In a level
that expands an entry, `parent` is that entry's drawn command. Save the
script as `deep.exs`:

<!-- pd-example: deep.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.DeepModel do
  # A top-up runs as it is or as two top-ups, and each of those may split
  # again while it is 2 or more.
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.StepSpec, only: [parent: 0, recurse: 1]
  import PropertyDamage.Next.Gen, only: [integer: 1]

  alias PropertyDamage.Next.StepSpec
  alias Wallet.TopUp

  def steps do
    StepSpec.rewrite([TopUp], recurse(&split/1))
  end

  defp split(%StepSpec{command: TopUp}) do
    [
      parent(),
      {[
         {TopUp, fields: fn %{shared: shared} -> %{amount: shared.first} end},
         {TopUp,
          fields: fn %{parent: top_up, shared: shared} ->
            %{amount: top_up.amount - shared.first}
          end}
       ],
       when: fn %{parent: top_up} -> top_up.amount >= 2 end,
       shared: fn %{parent: top_up} -> %{first: integer(1..(top_up.amount - 1))} end}
    ]
  end

  def simulator, do: Wallet.Simulator
  def command_sequence_projection, do: Wallet.Balance
end

{:ok, report} =
  PropertyDamage.Next.run(model: Wallet.DeepModel, adapter: Wallet.Adapter, seed: 1)

IO.puts("#{report.plans} plans passed")
```

```bash
mix run deep.exs
```

```text
100 plans passed
```

You can call `rewrite/2` more than once. A function given to a later
`rewrite/2` applies to every leaf that earlier functions produced, as a
level of its own. The new engine also calls it once on each step spec
that already has alternatives. A change it makes there applies, since the
new engine draws that step spec's command before it picks an
alternative. A list it returns there is dropped unless the step spec has
a `parent()` alternative. `StepSpec.merge/2` is the one function that
sets `fields:` and `assigns:` on a step spec, so it changes a step spec
without expanding it. A later function that merges an assign into every
step spec gives every leaf that assign. Save the model as
`lib/wallet/retry_model.ex`:

<!-- pd-example: lib/wallet/retry_model.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.RetryModel do
  # The steps of Wallet.SplitModel, with a retry assign on every leaf.
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.Gen, only: [member_of: 1]

  alias PropertyDamage.Next.StepSpec

  def steps do
    StepSpec.rewrite(
      Wallet.SplitModel.steps(),
      &StepSpec.merge(&1, assigns: %{retry: member_of([false, true])})
    )
  end

  def simulator, do: Wallet.Simulator
  def command_sequence_projection, do: Wallet.Balance
end
```

The adapter must then acknowledge `:retry` when a leaf's `:retry` is
true (see [Assigns](#assigns)). The next adapter keeps the runtime in its
context and acknowledges `:retry` only then. Save it as
`lib/wallet/retry_adapter.ex`:

<!-- pd-example: lib/wallet/retry_adapter.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.RetryAdapter do
  # Acknowledges `:retry` on a leaf that sets it to true.
  @behaviour PropertyDamage.Next.Adapter

  alias PropertyDamage.Next.Runtime

  @impl true
  def setup(config, runtime) do
    with {:ok, wallet} <- Wallet.Adapter.setup(config, runtime), do: {:ok, {runtime, wallet}}
  end

  @impl true
  def execute(command, assigns, {runtime, wallet}) do
    if assigns[:retry], do: Runtime.ack(runtime, :retry)
    Wallet.Adapter.execute(command, assigns, wallet)
  end

  @impl true
  def teardown({_runtime, wallet}), do: Wallet.Adapter.teardown(wallet)
end
```

The script `retry.exs` checks that every leaf of a plan holds the
assign, then runs the model with the adapter:

<!-- pd-example: retry.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
plan = PropertyDamage.Next.plan(Wallet.RetryModel, 1)

for step <- plan.steps, leaf <- step.leaves do
  true = Map.has_key?(leaf.assigns, :retry)
end

{:ok, report} =
  PropertyDamage.Next.run(model: Wallet.RetryModel, adapter: Wallet.RetryAdapter, seed: 1)

IO.puts("#{report.plans} plans passed")
```

```bash
mix run retry.exs
```

```text
100 plans passed
```

`merge/2` composes `fields:` with the value a step spec already has, so a later
function can add a field without losing the fields an earlier one set.
The rule: PropertyDamage resolves each side, a map as it is and a function
by calling it with the scope, and merges the later side over the earlier
one. The later side wins a key both name, and the earlier keys the later
side does not name stay. Two maps merge into one map at once. When either
side is a function, the step spec holds a function of the scope that resolves
and merges both sides at each draw. The next script, `merge.exs`,
merges a map over a function and calls the result with a scope:

<!-- pd-example: merge.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Transfer do
  # A transfer of an amount, with a note.
  use PropertyDamage.Next.Command

  defstruct [:amount, :note]

  def generator(_state, fields),
    do: Map.merge(%{amount: integer(10..100), note: member_of([:rent, :gift])}, fields)
end

alias PropertyDamage.Next.{Scope, StepSpec}

[spec] = StepSpec.normalize([Wallet.Transfer])

merged =
  spec
  |> StepSpec.merge(fields: fn %Scope{state: state} -> %{amount: state.expected, note: :rent} end)
  |> StepSpec.merge(fields: %{note: :gift})

scope = %Scope{state: %{expected: 40}, parent: nil, shared: %{}, predicted: %{}}

%{amount: 40, note: :gift} = merged.fields.(scope)
IO.inspect(merged.fields.(scope))
```

```bash
mix run merge.exs
```

The function sets the amount from the state and the note to `:rent`; the
map sets the note to `:gift`. The merged value prints:

```text
%{amount: 40, note: :gift}
```

## What generation does with alternatives

The new engine builds a plan before it runs anything. For a step whose
step spec has alternatives, the new engine:

1. draws the step's command and assigns, as for any step;
2. picks one alternative by weight, among those whose `when:` holds, and
   records the pick in the plan's journal;
3. draws the `shared:` values of the pick, once;
4. draws each entry in order, depth first. An entry with alternatives of
   its own picks among them in the same way.

Each leaf is predicted in turn. The new engine calls the simulator for a
leaf with the state after the earlier leaves, so a later entry can depend on what an
earlier one predicts.

Each leaf has a key that nests one level per expansion below the step's
key. In the quickstart, the step `{0, 5}` has leaves `{{0, 5}, 0}` and
`{{0, 5}, 1}`: positions 0 and 1 of the sequence the step picked. A step
that picks `parent()` has one leaf, whose key is the step's key.

`PropertyDamage.Next.plan/3` builds a plan without running it, which
helps you check what a model draws. Save the script as `plan.exs`:

<!-- pd-example: plan.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
plan = PropertyDamage.Next.plan(Wallet.SplitModel, 1)

for step <- plan.steps do
  {pick, commands} = step.path
  IO.puts("#{inspect(step.key)}: alternative #{pick}, leaf count #{length(commands)}")
end
```

```bash
mix run plan.exs
```

On seed 1 the first lines read (`...` marks the lines left out):

```text
{0, 1}: alternative 0, leaf count 1
{0, 2}: alternative 0, leaf count 1
{0, 3}: alternative 0, leaf count 1
{0, 4}: alternative 1, leaf count 2
...
```

`step.path` holds the pick: the index of the alternative, counted from 0
in the order your function returned them, and the leaf commands in order.
Alternative 0 is `parent()` in `Wallet.SplitModel`, so those steps have one
leaf. `step.leaves` lists each leaf as
`%{key: key, command: command, assigns: assigns}`. Both are `nil` for a
step whose step spec has no alternatives.

If no alternative is offered at a step, generation raises. Leave one
alternative without a `when:`, such as `parent()`.

## Running each leaf, and comparing events

The new engine sends each leaf as its own call of `execute/3`, in order,
with the leaf's command and its merged assigns. After each leaf the
projections fold the events the adapter returned, and the checks run. A
failing leaf fails the run at its step, and later leaves of that step do
not run.

A value your system creates and returns for one leaf reaches
later leaves as the real value, as it reaches later steps
([How the receipt number travels](next_getting_started.md#how-the-receipt-number-travels)).
Inside a sequence, a later entry can name the
[placeholder](next_getting_started.md#placeholder) of an earlier
entry's event, and the adapter receives the real value.

### The comparison

A model finds only the faults its checks catch, unless the new engine
also compares each leaf's real events with the events the simulator predicted for it.
PropertyDamage does this on every run, for every leaf, the leaves
inside lanes included (see [Two lanes](#two-lanes)). There is no option to turn it
off. PropertyDamage compares, in order:

1. the number of events;
2. the module of the event at each position;
3. every field, with `==`, through structs, maps, lists and tuples.

The strict rule for placeholders: a field whose prediction holds a
placeholder equals only the real value that placeholder stands for. A
system that answers with an id it created for another command therefore
differs.

The comparison runs after the leaf completes and before the checks run.
A leaf whose call fails (`{:error, reason}`) is not compared.
A difference fails the run with
`{:events_differ, leaf_key, predicted, real}`, and the checks of that
leaf do not run.

Section 9 of getting started shows a fault that the comparison finds
before any check runs
([Which part caught the fault](next_getting_started.md#which-part-caught-the-fault)).
Inside a sequence, the comparison works the same way on each leaf: the
quickstart's failure above is a comparison failure at the first leaf of
a split top-up.

For a difference, `Failure.format/1` prints a line that says either the
system under test or the simulator is wrong, and, when the leaf received
assigns, lists them.
[The difference lines](next_failures_and_replay.md#2-the-difference-lines)
shows each of these lines on real output. A leaf whose simulator listed
several outcomes adds one more line (see
[What the new engine does with listed outcomes](#what-the-new-engine-does-with-listed-outcomes)).

### A value the system must create: `external()`

A field marked with `external()` in an event struct is a value the system
creates. If the system answers `nil` there, the leaf fails with
`:events_differ`, at the leaf that should have created the value. Without
this rule, the `nil` would pass the comparison and reach a later command
that picks the value, far from the leaf at fault. Save the script as
`open.exs`:

<!-- pd-example: open.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Opened do
  # The wallet's id is created by the system.
  import PropertyDamage, only: [external: 0]

  defstruct [:owner, id: external()]
end

defmodule Wallet.Open do
  use PropertyDamage.Next.Command

  defstruct [:owner]

  def generator(_state, fields), do: Map.merge(%{owner: member_of(["alice", "bob"])}, fields)
end

defmodule Wallet.OpenSimulator do
  @behaviour PropertyDamage.Model.Simulator

  @impl true
  def simulate(%Wallet.Open{owner: owner}, _state), do: [%Wallet.Opened{owner: owner}]
end

defmodule Wallet.Nothing do
  # A projection that keeps nothing: the example judges the events only.
  use PropertyDamage.Model.Projection

  @impl true
  def init, do: %{}

  @impl true
  def apply(state, _event), do: state
end

defmodule Wallet.OpenModel do
  use PropertyDamage.Next.Model

  def steps, do: PropertyDamage.Next.StepSpec.normalize([Wallet.Open])
  def simulator, do: Wallet.OpenSimulator
  def command_sequence_projection, do: Wallet.Nothing
end

defmodule Wallet.OpenAdapter do
  # Answers with the id the config holds.
  @behaviour PropertyDamage.Next.Adapter

  @impl true
  def setup(config, _runtime), do: {:ok, config}

  @impl true
  def execute(%Wallet.Open{owner: owner}, _assigns, config),
    do: {:ok, [%Wallet.Opened{owner: owner, id: config.id}]}
end

options = [model: Wallet.OpenModel, adapter: Wallet.OpenAdapter, seed: 1, max_plans: 1]

{:ok, _report} = PropertyDamage.Next.run([config: %{id: "w-1"}] ++ options)
{:error, failure} = PropertyDamage.Next.run([config: %{id: nil}] ++ options)

IO.inspect(elem(failure.reason, 0))
```

```bash
mix run open.exs
```

A system that answers `"w-1"` passes. A system that answers `nil` fails,
and the script prints the tag of its reason:

```text
:events_differ
```

### A value the system may leave `nil`: `maybe_external()`

Some fields are created for some requests only, such as a code a system
issues when it has one. Mark such a field with `maybe_external()`. It
behaves as `external()` with one difference: a real `nil` passes. A real
value still follows the strict rule.

A later command that picks the value is then sent `nil`. Write the
command, the simulator and the adapter so that `nil` is a valid argument
there, or keep the model from picking the value when it may be absent.
The next script, `codes.exs`, sends the adapter's answer back through a
command, and shows what the command receives:

<!-- pd-example: codes.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Invited do
  # The wallet's referral code: issued for some wallets only.
  import PropertyDamage, only: [maybe_external: 0]

  defstruct [:owner, code: maybe_external()]
end

defmodule Wallet.Shared do
  defstruct [:code]
end

defmodule Wallet.Invite do
  use PropertyDamage.Next.Command

  defstruct [:owner]

  def generator(_state, fields), do: Map.merge(%{owner: member_of(["alice", "bob"])}, fields)
end

defmodule Wallet.Share do
  # Shares a referral code the model has seen issued.
  use PropertyDamage.Next.Command

  defstruct [:code]

  def possible?(%{state: state}), do: state.codes != []

  def generator(state, fields), do: Map.merge(%{code: member_of(state.codes)}, fields)
end

defmodule Wallet.Codes do
  use PropertyDamage.Model.Projection

  @impl true
  def init, do: %{codes: []}

  @impl true
  def apply(state, %Wallet.Invited{code: code}), do: %{state | codes: state.codes ++ [code]}
  def apply(state, _event), do: state
end

defmodule Wallet.CodeSimulator do
  @behaviour PropertyDamage.Model.Simulator

  @impl true
  def simulate(%Wallet.Invite{owner: owner}, _state), do: [%Wallet.Invited{owner: owner}]
  def simulate(%Wallet.Share{code: code}, _state), do: [%Wallet.Shared{code: code}]
end

defmodule Wallet.CodeModel do
  use PropertyDamage.Next.Model

  alias PropertyDamage.Next.StepSpec

  def steps, do: StepSpec.normalize([Wallet.Invite, {Wallet.Share, when: &Wallet.Share.possible?/1}])
  def simulator, do: Wallet.CodeSimulator
  def command_sequence_projection, do: Wallet.Codes
end

defmodule Wallet.CodeAdapter do
  # Answers with the code the config holds, and tells the process that runs
  # the plan which code each share received.
  @behaviour PropertyDamage.Next.Adapter

  @impl true
  def setup(config, _runtime), do: {:ok, config}

  @impl true
  def execute(%Wallet.Invite{owner: owner}, _assigns, config),
    do: {:ok, [%Wallet.Invited{owner: owner, code: config.code}]}

  def execute(%Wallet.Share{code: code}, _assigns, _config) do
    send(self(), {:shared, code})
    {:ok, [%Wallet.Shared{code: code}]}
  end
end

options = [
  model: Wallet.CodeModel,
  adapter: Wallet.CodeAdapter,
  config: %{code: nil},
  seed: 1,
  max_plans: 1
]

{:ok, _report} = PropertyDamage.Next.run(options)

receive do
  {:shared, code} -> IO.inspect(code)
after
  0 -> IO.puts("no share ran")
end
```

```bash
mix run codes.exs
```

```text
nil
```

The run passes, and the first share received `nil`. With `external()` in
place of `maybe_external()`, the same system fails at the invite.

What the comparison does not do:

- It does not know a field your simulator cannot know, such as a
  timestamp or a counter, so such a field differs on every leaf. Mark
  it `external()`, or `maybe_external()` if the system may answer `nil`:
  the strict rule then stands in for the prediction.
- A [journal](next_getting_started.md#journal) records nothing about
  the comparison, except which listed outcome a leaf took (see the next
  section), so a replay compares as a run does.

## Several correct answers: `outcomes/1`

An **outcome** is one list of events a command may lead to. Most commands
have one correct outcome, and the simulator predicts it. Some systems may
answer one command in more than one correct way: a card payment system
may authorize a payment or decline it by a rule the model cannot see. This
section shows how to predict each case.

### When the test decides, predict exactly

If the test itself decides which answer the system gives, the simulator
predicts that answer and needs nothing more. The test decides when the
answer follows from a field of the command, or from a mock the test
configures. Take the authorization and the gated capture of
[Gating an entry](#gating-an-entry). Here the payment carries a card
that the test marks valid or blocked, and the system declines a blocked
card. Save the card model as `lib/wallet/card.ex`:

<!-- pd-example: lib/wallet/card.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Card.Authorized do
  defstruct [:amount]
end

defmodule Card.Declined do
  defstruct [:amount]
end

defmodule Card.Captured do
  defstruct [:amount]
end

defmodule Card.Pay do
  # A payment of an amount, with a card the test marks valid or blocked.
  use PropertyDamage.Next.Command

  defstruct [:amount, :card]

  def generator(_state, fields),
    do: Map.merge(%{amount: integer(1..20), card: member_of([:valid, :blocked])}, fields)
end

defmodule Card.Authorize do
  use PropertyDamage.Next.Command

  defstruct [:amount, :card]
end

defmodule Card.Capture do
  use PropertyDamage.Next.Command

  defstruct [:amount]
end

defmodule Card.Captures do
  # The amounts captured so far.
  use PropertyDamage.Model.Projection

  @impl true
  def init, do: %{captured: []}

  @impl true
  def apply(state, %Card.Captured{amount: amount}), do: %{captured: state.captured ++ [amount]}
  def apply(state, _event), do: state
end

defmodule Card.Simulator do
  # Predicts exactly: the card field decides the answer.
  @behaviour PropertyDamage.Model.Simulator

  @impl true
  def simulate(%Card.Authorize{amount: amount, card: :blocked}, _state),
    do: [%Card.Declined{amount: amount}]

  def simulate(%Card.Authorize{amount: amount}, _state), do: [%Card.Authorized{amount: amount}]
  def simulate(%Card.Capture{amount: amount}, _state), do: [%Card.Captured{amount: amount}]
end

defmodule Card.Model do
  # A payment runs as an authorization, then a capture that the new engine
  # sends only when the authorization is predicted to succeed.
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.StepSpec, only: [once: 1]
  import PropertyDamage.Next.Command, only: [event: 3, event?: 3]

  alias PropertyDamage.Next.StepSpec
  alias Card.{Authorize, Authorized, Capture, Pay}

  def steps, do: StepSpec.rewrite([Pay], once(&pay_in_two/1))

  defp pay_in_two(%StepSpec{command: Pay}) do
    [
      [
        {Authorize, fields: fn %{parent: pay} -> Map.from_struct(pay) end, as: :auth},
        {Capture,
         when: fn scope -> event?(scope, :auth, Authorized) end,
         fields: fn scope -> %{amount: event(scope, :auth, Authorized).amount} end}
      ]
    ]
  end

  def simulator, do: Card.Simulator
  def command_sequence_projection, do: Card.Captures
end

defmodule Card.Adapter do
  # Declines a blocked card. With `risk_check: true` in the config, it also
  # declines every amount that is a multiple of 7, by a rule of its own.
  @behaviour PropertyDamage.Next.Adapter

  @impl true
  def setup(config, _runtime), do: {:ok, config}

  @impl true
  def execute(%Card.Authorize{amount: amount, card: card}, _assigns, config) do
    if card == :blocked or (config[:risk_check] && rem(amount, 7) == 0),
      do: {:ok, [%Card.Declined{amount: amount}]},
      else: {:ok, [%Card.Authorized{amount: amount}]}
  end

  def execute(%Card.Capture{amount: amount}, _assigns, _config),
    do: {:ok, [%Card.Captured{amount: amount}]}
end
```

Run it with `card.exs`:

<!-- pd-example: card.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
{:ok, report} = PropertyDamage.Next.run(model: Card.Model, adapter: Card.Adapter, seed: 1)

IO.puts("#{report.plans} plans passed")
```

```bash
mix run card.exs
```

```text
100 plans passed
```

Prefer this form whenever the test can decide. Every prediction is
exact, so a wrong answer fails at once, and the gate on the capture
reads a prediction that holds.

### When the system decides, list the outcomes

With `risk_check: true`, the system also declines some valid cards by a
rule the model does not know. The exact simulator predicts `Authorized`
for those payments, so the run fails at the first one. Save the script
as `risky.exs`:

<!-- pd-example: risky.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
risky = [adapter: Card.Adapter, config: %{risk_check: true}, seed: 1]

{:error, failure} = PropertyDamage.Next.run([model: Card.Model] ++ risky)

IO.puts(PropertyDamage.Next.Failure.format(failure))
```

```bash
mix run risky.exs
```

```text
Failed at leaf {{0, 4}, 0} of step {0, 4} (Authorize): {:events_differ, {{0, 4}, 0}, [%Card.Authorized{amount: 7}], [%Card.Declined{amount: 7}]}
Either the system under test or the simulator is wrong; PropertyDamage cannot tell which.
Steps
  {0, 4} %Card.Pay{amount: 7, card: :valid}
    {{0, 4}, 0} %Card.Authorize{amount: 7, card: :valid}
    {{0, 4}, 1} %Card.Capture{amount: 7}
Shrink runs: 15
```

When the system decides, the simulator lists every correct outcome with
`PropertyDamage.Next.outcomes/1`. Import it with
`import PropertyDamage.Next, only: [outcomes: 1]`, and return
`outcomes([[...], [...]])` from `simulate/2`. Each element of the list is
one outcome, a list of events. Save the listing simulator and its
model as `lib/wallet/card_listing.ex`:

<!-- pd-example: lib/wallet/card_listing.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Card.ListingSimulator do
  # Lists both answers for a valid card: the system may decline it.
  @behaviour PropertyDamage.Model.Simulator

  import PropertyDamage.Next, only: [outcomes: 1]

  @impl true
  def simulate(%Card.Authorize{amount: amount, card: :valid}, _state),
    do: outcomes([[%Card.Authorized{amount: amount}], [%Card.Declined{amount: amount}]])

  def simulate(command, state), do: Card.Simulator.simulate(command, state)
end

defmodule Card.ListingModel do
  use PropertyDamage.Next.Model

  def steps, do: Card.Model.steps()
  def simulator, do: Card.ListingSimulator
  def command_sequence_projection, do: Card.Captures
end
```

The script `listing.exs` runs it against the same system, and prints the
section `Outcomes` of the
[run report](next_getting_started.md#run-report):

<!-- pd-example: listing.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
risky = [adapter: Card.Adapter, config: %{risk_check: true}, seed: 1]

{:ok, report} = PropertyDamage.Next.run([model: Card.ListingModel] ++ risky)

report
|> PropertyDamage.Next.Report.format()
|> String.split("\n\n")
|> Enum.find(&String.starts_with?(&1, "Outcomes"))
|> IO.puts()
```

```bash
mix run listing.exs
```

```text
Outcomes
  Card.Authorize
    outcome 1 [Card.Authorized]: matched 914
    outcome 2 [Card.Declined]: matched 103
```

The same system now gives no failure. The rules of the list:

- A plain list of events, as before, stays one outcome.
- An outcome carries no weight. The new engine does not pick among the
  outcomes: the system does, and the new engine follows it.
- Two outcomes of one listing must differ. An empty listing, an element
  that is not a list, and `outcomes/1` inside a list instead of as the
  whole result of `simulate/2` each raise `ArgumentError`, naming the
  command.
- Gates and later entries read the assumed outcome (see the next
  section) through `Command.event?/3` and `Command.event/3`, as they read
  any prediction. In `Card.Model`, the capture's gate reads the assumed
  `Authorized`.

### What the new engine does with listed outcomes

The new engine builds the plan before it runs anything, so it must
assume one outcome per leaf. It assumes the outcome the journal records for the
leaf, or the first listed outcome when the journal records none. The
predicted state, the gates and the later draws all follow the assumed
outcome.

When the leaf runs, the new engine compares its real events with the
assumed outcome, as for any leaf:

1. If they match, the run goes on.
2. If they differ, the new engine compares them with each other listed
   outcome, in the listed order. On the first match, it records that
   outcome in the journal, under the key `{leaf_key, :outcome}` with its
   index counted from 1. It then rebuilds the rest of the plan from that
   journal and goes on with the next leaf. The leaves already sent stay
   as they ran, and the new engine never sends a leaf twice.
3. If they match no listed outcome, the leaf fails with
   `{:events_differ, leaf_key, predicted, real}`, where `predicted` is the
   assumed outcome. `Failure.format/1` adds a line that says so
   ([Listed outcomes that do not match](next_failures_and_replay.md#listed-outcomes-that-do-not-match)
   shows it on real output).

The rebuilt plan follows the outcome the system took. In the card model,
a declined authorization rebuilds the plan with the capture's gate
reading `Declined`, so the new engine sends no capture. A later step
whose stored pick the new state no longer offers is withdrawn: the new
engine skips that step in this plan, and its slot shows in the run
report's `Withdrawn` list ([Withdrawn](next_run_report.md#withdrawn)). The
rebuilt plan is the same plan as run: it counts once against
`:max_plans`.

List the most common outcome first. Each time the system takes another
outcome, the new engine rebuilds the rest of the plan once, and the first outcome
needs no rebuild.

### The journal as run

A journal saved from a run records the outcomes the leaves took, so it
rebuilds the plan as it ran:

- `failure.journal` and `failure.plan` are the journal and plan as run,
  with or without a shrink.
- Replay and the shrink start from the journal as run. Each leaf assumes
  the outcome its journal records, and may take another one as in a run.
- A `replay/2` that ends without a failure returns the journal as run
  under `:journal`.

The next script, `as_run.exs`, replays the plan of seed 3 against the
risky system, and lists the outcomes its leaves took
([Replay it](next_failures_and_replay.md#replay-it) explains
`replay/2`):

<!-- pd-example: as_run.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
plan = PropertyDamage.Next.plan(Card.ListingModel, 3)

{:ok, %{journal: as_run}} =
  PropertyDamage.Next.replay(plan.journal,
    model: Card.ListingModel,
    adapter: Card.Adapter,
    config: %{risk_check: true}
  )

for {{leaf, :outcome}, index} <- as_run.entries do
  IO.puts("#{inspect(leaf)} took outcome #{index}")
end
```

```bash
mix run as_run.exs
```

```text
{{0, 1}, 0} took outcome 2
```

The journal of seed 3 records no outcome: every leaf assumes outcome 1.
The system declined the authorization `{{0, 1}, 0}`, so the journal as
run records outcome 2 for it.

A recorded outcome is an index into the outcomes the simulator lists. If
you change the simulator so that it lists fewer outcomes for a leaf than
the index a saved journal records, PropertyDamage cannot tell which
outcome the journal meant. `plan/3` and `replay/2` then raise
`PropertyDamage.Next.ModelChangedError` for a leaf outside the lanes,
before anything runs. The next script, `changed.exs`, records outcome 5
for the authorization, which lists 2:

<!-- pd-example: changed.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
plan = PropertyDamage.Next.plan(Card.ListingModel, 3)
edited = Map.put(plan.journal.entries, {{{0, 1}, 0}, :outcome}, 5)

try do
  PropertyDamage.Next.plan(Card.ListingModel, %{plan.journal | entries: edited})
rescue
  error in PropertyDamage.Next.ModelChangedError -> IO.puts(Exception.message(error))
end
```

```bash
mix run changed.exs
```

```text
the model changed: the journal records that the command Card.Authorize at {{0, 1}, 0} took outcome 5, but the simulator of Card.ListingModel now lists 2 outcomes for it. PropertyDamage finds a recorded outcome by its place in that list, so it cannot tell which outcome the journal meant, and it does not build a plan from this journal
```

A shrink and a rebuild during a run never raise this error. They read
such an index as the first outcome and drop it from the journal: the
shrinker's edit of another value, or another outcome an earlier leaf
took, can leave a later leaf fewer outcomes than its journal entry
records.

### The report's `Outcomes` section

The run report counts, for each listed outcome of each command, how many
compared leaves of the search plans matched it. The shrink's runs are
not counted. The `Outcomes` section of the report that `listing.exs`
printed holds one line per listed outcome of `Card.Authorize`.

Each outcome line gives its index, the modules of its events and its
count. A count of 0 means that no leaf of the search plans took that
outcome. [Outcomes](next_run_report.md#outcomes) explains the section on
the wallet.

### Limits of listed outcomes

- **Generation runs during a run.** A rebuild calls your generators,
  gates and simulator again while the system waits, so keep them free of
  side effects.
- **A system that answers at random makes shrinking flaky.** The shrink
  runs each candidate plan again, and a candidate fails the same way only
  if the system takes the same outcomes. A system that picks its answer
  at random may answer a candidate differently, so the shrink may end on
  a larger plan, and two runs of one seed may shrink differently.
- **The shrink does not reach a value that leads to another outcome when
  that rule is not monotone.** The shrink lowers a value toward its lower
  bound, then by bisection, and keeps a lower value only if the failure
  stays. Take a system that declines multiples of 7 and a failure that
  needs a decline at 21. Most values the shrink tries below 21 are not
  multiples of 7, so the system authorizes them and the failure goes
  away. The shrunk plan may keep 21.

## How the shrink reduces an expanded failure

When a plan fails, the new engine shrinks it
([shrink](next_getting_started.md#shrink-and-shrink-run)): it edits the
plan's draws, rebuilds each candidate plan, runs it, and keeps a candidate that fails the same
way at the same step or an earlier one. For a step with alternatives, the
shrink also:

- lowers each pick toward the first alternative, so a step that can run as
  `parent()` ends up doing so unless the failure needs the sequence;
- removes a step together with all its leaves, and together with every
  later step that uses a value one of those leaves created. It never
  removes one leaf alone;
- lifts a child: it replaces a step, or an entry below it, by one of the
  entries of the alternative it picked, and keeps the result only when
  the plan gets smaller.

"Fails the same way" means the same failed check, the same adapter error
(its tag, for a tagged tuple such as `{:declined, id}`), or the same
exception module. For `:events_differ`, it means the same kind of
difference: the number of events, the module of an event, or its fields.

### The shrink budget

The shrink budget is the option `:max_shrink_runs`: the most plans the
shrink runs (default 500).
[Shrink runs, and the two stop lines](next_failures_and_replay.md#5-shrink-runs-and-the-two-stop-lines)
shows both limits of the shrink on the wallet, `:max_shrink_runs` and
`:max_shrink_time`, with the line a failure prints when one of them
stops the shrink. This section gives the measurement behind the default,
what a shrink costs, and the exact rule of the time limit.

The default comes from a measurement: over 340 shrinks, 17 models with 20
seeds each, the median shrink took 26 runs, 295 of the 340 (87 percent)
converged within 100 runs, and all 340 converged by 470 runs. A default of
100 stopped one shrink in eight before it finished; 500 stops none of
those 340. A failure at a leaf two or more levels below its step can need
several hundred runs to reach the smallest plan, because every lift and
every lowered pick costs a run. When the budget ends the shrink,
`failure.shrink_ended` is `:cap` and the printed failure ends with a line
that says so. Raise the budget for such a model.

#### What a shrink costs against a slow system

Every run of the shrink sends the plan's commands to the system, so the
time a shrink takes is the commands it sends times the time of one
command. In the same 340 shrinks, a shrink sent a median of 76 commands
and at most 2,481 (requests counted; setup and teardown excluded). At 100
ms per command that is about 8 seconds for the median shrink and about 248
seconds for the worst. At 20 ms per command it is about 1.6 seconds and
about 50 seconds.

#### Limiting the time

`:max_shrink_time` is a number of milliseconds (default `nil`, no limit).
The shrink reads a clock when it starts, before each execution of a
candidate plan (the place where it checks `:max_shrink_runs`) and when it
ends. It stops at the first check where the time since the start is at
least the limit. Then `failure.shrink_ended` is `:time`, `failure.shrink_time`
holds the milliseconds the shrink took, and the printed failure ends with a
line that says so and names the option. When both limits are spent at one
check, `shrink_ended` is `:cap`.

A check never interrupts an execution, so no command is cut short. A
shrink can pass its limit by at most one plan execution: the closing
execution of the kept plan starts only while the limit has not passed, and
once it has, the kept plan is the last failing plan the shrink already ran.

A time limit makes the kept plan depend on the machine: where the clock
stops the shrink is not the same on a fast and a slow machine, so with a
time limit the kept plan can differ between two runs of one seed. Without
a time limit, one seed always keeps the same plan. Replaying the journal
of a kept plan is not affected, since the journal replays to the plan it
was saved from whatever stopped the shrink.

## Two lanes

`lanes:` is 1 (the default) or 2. With `lanes: 2`, a plan has a prefix
of `:max_steps` steps, then two lanes of `:lane_steps` steps each
(default 3). The prefix runs first. Then the
two lanes run interleaved on a schedule that the new engine draws into
the plan.

Every leaf of a lane step is a point of that schedule. The other lane may
run between two leaves of one step. Inside one leaf, your adapter may
also return `{:yield, continuation}` to mark a place where the other lane
may run; the new engine calls `continuation` later to finish the leaf.
Each leaf may yield at most `:yields` times (default 1). In the prefix,
and in a plan with one lane, the new engine calls the continuation right
away. See
`PropertyDamage.Next.Adapter` for the rules of a yield.

Both lanes run against the one context that the adapter's `setup/2`
returned for the plan.

A prefix step keeps the key `{0, slot}`. A lane step has the key
`{1, slot}` or `{2, slot}`. Each lane counts its slots from 1. A printed failure lists the prefix steps,
then lane 1's, then lane 2's. The next script, `lanes.exs`, runs the
split model in two lanes, and checks the step keys of one plan:

<!-- pd-example: lanes.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
{:ok, report} =
  PropertyDamage.Next.run(
    model: Wallet.SplitModel,
    adapter: Wallet.Adapter,
    seed: 1,
    max_steps: 2,
    lanes: 2
  )

IO.puts("#{report.plans} plans passed in two lanes")

plan = PropertyDamage.Next.plan(Wallet.SplitModel, 1, max_steps: 2, lanes: 2)
[{0, _}, {0, _}, {1, _}, {1, _}, {1, _}, {2, _}, {2, _}, {2, _}] = Enum.map(plan.steps, & &1.key)
```

```bash
mix run lanes.exs
```

```text
100 plans passed in two lanes
```

The split model draws top-ups only, which a simulator predicts the same
in any order. A model whose commands depend on the state, such as the
withdrawals of `Wallet.Model`, owes more in two lanes
([What a model owes](#what-a-model-owes)).

In a plan with two lanes, the shrink may also remove a lane-1 step and
give its schedule position to the next step of lane 1, so that step runs
where the removed one ran.

### Prediction in order

PropertyDamage draws each lane's commands from that lane's own predicted
state, as if the other lane did not run. A lane step can therefore use a
value of the prefix or of an earlier step of its own lane, never one of
the other lane.

Once the schedule is drawn, PropertyDamage predicts the lane leaves again,
in the order they run, starting from the predicted state after the
prefix. Without yields, a leaf runs whole at its point of the schedule, so
the order is the order of those points; a leaf that yields can let the
other lane run inside it (see [Overlapping leaves](#overlapping-leaves)). This second prediction draws
nothing: the commands stay as each lane drew them, and only the predicted
events change. A lane leaf's prediction therefore reads the state that
the other lane's earlier leaves left.

While the plan runs, each lane leaf is compared with that prediction, by
the rules of [The comparison](#the-comparison): the strict rule for placeholders and the
`nil` rules of `external()` and `maybe_external()` hold inside lanes as
they do outside. The projections fold each leaf's real events when the
leaf completes, so the checks see the leaves of the two lanes in the order
they complete.

### What a model owes

Since a lane leaf is predicted after the other lane's earlier leaves, the
simulator must predict every command in every state the other lane can
produce. A simulator that predicts well for one lane alone can fail a
correct system.

The next shop holds a payment of 100 that its two lanes refund. Each lane
refunds 80, which a lane alone can always do. The simulator predicts
every refund booked, without looking at what is left. Save the shop as
`lib/wallet/shop.ex`:

<!-- pd-example: lib/wallet/shop.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Shop.Refunded do
  defstruct [:amount]
end

defmodule Shop.Refused do
  defstruct [:amount]
end

defmodule Shop.Refund do
  use PropertyDamage.Next.Command

  defstruct [:amount]

  def generator(_state, fields), do: Map.merge(%{amount: integer(1..100)}, fields)
end

defmodule Shop.Left do
  # What is left of the payment.
  use PropertyDamage.Model.Projection

  @impl true
  def init, do: %{left: 100}

  @impl true
  def apply(state, %Shop.Refunded{amount: amount}), do: %{left: state.left - amount}
  def apply(state, _event), do: state
end

defmodule Shop.BookingSimulator do
  # Predicts every refund booked.
  @behaviour PropertyDamage.Model.Simulator

  @impl true
  def simulate(%Shop.Refund{amount: amount}, _state), do: [%Shop.Refunded{amount: amount}]
end

defmodule Shop.BookingModel do
  use PropertyDamage.Next.Model

  def steps, do: PropertyDamage.Next.StepSpec.normalize([{Shop.Refund, fields: %{amount: 80}}])
  def simulator, do: Shop.BookingSimulator
  def command_sequence_projection, do: Shop.Left
end

defmodule Shop.Adapter do
  # A shop that books a refund when enough is left, and refuses it otherwise.
  @behaviour PropertyDamage.Next.Adapter

  @impl true
  def setup(_config, _runtime), do: Agent.start(fn -> 100 end)

  @impl true
  def execute(%Shop.Refund{amount: amount}, _assigns, shop) do
    Agent.get_and_update(shop, fn
      left when amount <= left -> {{:ok, [%Shop.Refunded{amount: amount}]}, left - amount}
      left -> {{:ok, [%Shop.Refused{amount: amount}]}, left}
    end)
  end

  @impl true
  def teardown(shop), do: Agent.stop(shop)
end
```

The script `booking.exs` runs it with one refund in each lane and no
prefix:

<!-- pd-example: booking.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
lanes = [lanes: 2, lane_steps: 1, max_steps: 0, max_plans: 1, seed: 1]

{:error, failure} = PropertyDamage.Next.run([model: Shop.BookingModel, adapter: Shop.Adapter] ++ lanes)

IO.puts(PropertyDamage.Next.Failure.format(failure))
```

```bash
mix run booking.exs
```

The shop is correct, and the run fails:

```text
Failed at step {2, 1} (Refund): {:events_differ, {2, 1}, [%Shop.Refunded{amount: 80}], [%Shop.Refused{amount: 80}]}
Either the system under test or the simulator is wrong; PropertyDamage cannot tell which.
Commands of the two lanes (the two sequences of commands PropertyDamage runs in parallel), in the order PropertyDamage sent them:
  lane 1 {1, 1} Refund
  lane 2 {2, 1} Refund  <- failed here
Steps
  {1, 1} %Shop.Refund{amount: 80}
  {2, 1} %Shop.Refund{amount: 80}
Shrink runs: 6
```

The refund of lane 1 ran first and left 20. The refund of lane 2 then
asked for 80 with 20 left, so the shop refused it, while the simulator
predicted it booked. The lines under "Commands of the two lanes" show that
order: they list the commands of both lanes in the order PropertyDamage
sent them, and mark the command that failed. The fix is a simulator that
reads what is left in the state it is given. Save it, with a model that
uses it, as `lib/wallet/shop_model.ex`:

<!-- pd-example: lib/wallet/shop_model.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Shop.Simulator do
  # Predicts a refund booked when enough is left, and refused otherwise.
  @behaviour PropertyDamage.Model.Simulator

  @impl true
  def simulate(%Shop.Refund{amount: amount}, %{left: left}) when amount <= left,
    do: [%Shop.Refunded{amount: amount}]

  def simulate(%Shop.Refund{amount: amount}, _state), do: [%Shop.Refused{amount: amount}]
end

defmodule Shop.Model do
  use PropertyDamage.Next.Model

  def steps, do: Shop.BookingModel.steps()
  def simulator, do: Shop.Simulator
  def command_sequence_projection, do: Shop.Left
end
```

The script `shop.exs` runs the same plan with the fixed simulator:

<!-- pd-example: shop.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
lanes = [lanes: 2, lane_steps: 1, max_steps: 0, max_plans: 1, seed: 1]

{:ok, report} = PropertyDamage.Next.run([model: Shop.Model, adapter: Shop.Adapter] ++ lanes)

IO.puts("#{report.plans} plan passed")
```

```bash
mix run shop.exs
```

```text
1 plan passed
```

### Which command failed, and in what order

A step with several commands can fail at any one of them, and the other
lane may run between two of them. A failure shows both. The next bank
pays in two commands, an authorization and then a capture. It also lets a
release of everything it holds run. The simulator predicts every capture
booked. A release between a payment's two commands leaves nothing to
capture. Save the bank as `lib/wallet/bank.ex`:

<!-- pd-example: lib/wallet/bank.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Bank.Authorized do
  defstruct [:amount]
end

defmodule Bank.Captured do
  defstruct [:amount]
end

defmodule Bank.Released do
  defstruct []
end

defmodule Bank.Pay do
  use PropertyDamage.Next.Command

  defstruct [:amount]

  def generator(_state, fields), do: Map.merge(%{amount: integer(1..20)}, fields)
end

defmodule Bank.Authorize do
  use PropertyDamage.Next.Command

  defstruct [:amount]
end

defmodule Bank.Capture do
  use PropertyDamage.Next.Command

  defstruct [:amount]
end

defmodule Bank.Release do
  use PropertyDamage.Next.Command

  defstruct []
end

defmodule Bank.Seen do
  # The model's one projection: it counts the commands answered.
  use PropertyDamage.Model.Projection

  @impl true
  def init, do: %{answered: 0}

  @impl true
  def apply(state, _event), do: %{state | answered: state.answered + 1}
end

defmodule Bank.Simulator do
  @behaviour PropertyDamage.Model.Simulator

  @impl true
  def simulate(%Bank.Pay{amount: amount}, _state), do: [%Bank.Captured{amount: amount}]
  def simulate(%Bank.Authorize{amount: amount}, _state), do: [%Bank.Authorized{amount: amount}]
  def simulate(%Bank.Capture{amount: amount}, _state), do: [%Bank.Captured{amount: amount}]
  def simulate(%Bank.Release{}, _state), do: [%Bank.Released{}]
end

defmodule Bank.Model do
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.StepSpec, only: [parent: 0, once: 1]

  alias PropertyDamage.Next.StepSpec

  def steps, do: StepSpec.rewrite([Bank.Pay, Bank.Release], once(&pay_in_two/1))

  defp pay_in_two(%StepSpec{command: Bank.Pay}),
    do: [
      parent(),
      [
        {Bank.Authorize, fields: fn %{parent: pay} -> %{amount: pay.amount} end},
        {Bank.Capture, fields: fn %{parent: pay} -> %{amount: pay.amount} end}
      ]
    ]

  defp pay_in_two(spec), do: spec

  def simulator, do: Bank.Simulator
  def command_sequence_projection, do: Bank.Seen
end

defmodule Bank.Adapter do
  # A bank that holds what it authorizes, captures only what it holds, and
  # lets a release drop everything it holds.
  @behaviour PropertyDamage.Next.Adapter

  @impl true
  def setup(_config, _runtime), do: Agent.start(fn -> 0 end)

  @impl true
  def execute(%Bank.Pay{amount: amount}, _assigns, _bank),
    do: {:ok, [%Bank.Captured{amount: amount}]}

  def execute(%Bank.Authorize{amount: amount}, _assigns, bank) do
    Agent.update(bank, &(&1 + amount))
    {:ok, [%Bank.Authorized{amount: amount}]}
  end

  def execute(%Bank.Capture{amount: amount}, _assigns, bank) do
    Agent.get_and_update(bank, fn
      held when amount <= held -> {{:ok, [%Bank.Captured{amount: amount}]}, held - amount}
      held -> {{:error, :nothing_held}, held}
    end)
  end

  def execute(%Bank.Release{}, _assigns, bank) do
    Agent.update(bank, fn _held -> 0 end)
    {:ok, [%Bank.Released{}]}
  end

  @impl true
  def teardown(bank), do: Agent.stop(bank)
end
```

The script `bank.exs` runs it with two steps in each lane and no
prefix:

<!-- pd-example: bank.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
bank_run =
  PropertyDamage.Next.run(
    model: Bank.Model,
    adapter: Bank.Adapter,
    seed: 1,
    max_steps: 0,
    lanes: 2,
    lane_steps: 2
  )

{:error, bank_failure} = bank_run

IO.puts(PropertyDamage.Next.Failure.format(bank_failure))
```

```bash
mix run bank.exs
```

The run fails:

```text
Failed at leaf {{1, 1}, 1} of step {1, 1} (Capture): {:adapter_error, :nothing_held}
Commands of the two lanes (the two sequences of commands PropertyDamage runs in parallel), in the order PropertyDamage sent them:
  lane 1 {{1, 1}, 0} Authorize
  lane 2 {2, 2} Release
  lane 1 {{1, 1}, 1} Capture  <- failed here
Steps
  {1, 1} %Bank.Pay{amount: 1}
    {{1, 1}, 0} %Bank.Authorize{amount: 1}
    {{1, 1}, 1} %Bank.Capture{amount: 1}
  {2, 2} %Bank.Release{}
Shrink runs: 17
```

The first line names the command that failed, a `Capture`, by its key
`{{1, 1}, 1}`: the second command of step `{1, 1}`. `failure.leaf` holds
that key. The step list under `Steps` shows lane 1's step and then lane
2's, so it hides that the release ran between the payment's two commands.
The list under "Commands of the two lanes" shows it: one line per command
of both lanes, in the order PropertyDamage sent them, with the lane and the
key, up to the failing command. A command the plan skipped because it uses
a value an earlier command of its lane did not create keeps its place and
ends with `(not sent: ...)`. A failure at teardown lists every command and
marks none. A failure at startup, at setup or at a command of the prefix
prints no list. A list of more than 50 lines prints `... <n> earlier
commands left out`, then the 20 lines before the failing command and its
own line.

The list comes from the failure's plan and its schedule alone, and
`failure.leaf` marks the failing command.

### Overlapping leaves

A leaf that yields lets the other lane run before it finishes. Two leaves
overlap when one started before the other finished. PropertyDamage cannot
see at which point an overlapping command took effect in your system, so
it considers every order in which the lane leaves could have taken
effect: every order that keeps each lane's own order and the real order
of the leaves that did not overlap.

- When a leaf completes, PropertyDamage drops each order whose predictions
  the real events so far contradict, by the rules of
  [The comparison](#the-comparison).
- The leaves after it are predicted again in each order still standing,
  each from the state that order leaves.
- The run fails at the leaf where no order is left, with
  `{:events_differ, leaf_key, predicted, real}`. `predicted` comes from
  the first order PropertyDamage tried at that leaf, which explains every
  other leaf that had completed.

A plan whose leaves do not overlap has one order, the plan's own, and
makes no simulator call while it runs.

The next two adapters make a refund yield once. The first checks what is
left and books the refund in one step, after the yield, so it is correct.
The second checks at the call, yields, then books what it checked, so two
refunds that overlap both book 80 of 100. Save the script as
`overlap.exs`:

<!-- pd-example: overlap.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Shop.YieldingAdapter do
  # Yields once, then checks and books the refund in one step.
  @behaviour PropertyDamage.Next.Adapter

  @impl true
  def setup(config, runtime), do: Shop.Adapter.setup(config, runtime)

  @impl true
  def execute(refund, assigns, shop),
    do: {:yield, fn -> Shop.Adapter.execute(refund, assigns, shop) end}

  @impl true
  def teardown(shop), do: Shop.Adapter.teardown(shop)
end

defmodule Shop.RacingAdapter do
  # Checks what is left at the call, yields, then books what it checked.
  @behaviour PropertyDamage.Next.Adapter

  @impl true
  def setup(config, runtime), do: Shop.Adapter.setup(config, runtime)

  @impl true
  def execute(%Shop.Refund{amount: amount}, _assigns, shop) do
    enough? = amount <= Agent.get(shop, & &1)

    {:yield,
     fn ->
       if enough? do
         Agent.update(shop, &(&1 - amount))
         {:ok, [%Shop.Refunded{amount: amount}]}
       else
         {:ok, [%Shop.Refused{amount: amount}]}
       end
     end}
  end

  @impl true
  def teardown(shop), do: Shop.Adapter.teardown(shop)
end

overlapping = [model: Shop.Model, lanes: 2, lane_steps: 1, max_steps: 0, yields: 1, seed: 1]

{:ok, report} = PropertyDamage.Next.run([adapter: Shop.YieldingAdapter] ++ overlapping)
IO.puts("#{report.plans} plans passed")

{:error, failure} = PropertyDamage.Next.run([adapter: Shop.RacingAdapter] ++ overlapping)
IO.puts(PropertyDamage.Next.Failure.format(failure))
```

```bash
mix run overlap.exs
```

The first line comes from the correct shop, which passes every plan,
whichever refund took effect first. The racing shop fails:

```text
100 plans passed
Failed at step {2, 1} (Refund): {:events_differ, {2, 1}, [%Shop.Refused{amount: 80}], [%Shop.Refunded{amount: 80}]}
Either the system under test or the simulator is wrong; PropertyDamage cannot tell which.
Commands of the two lanes, the two sequences of commands PropertyDamage runs in parallel, ran at the same time: one started before another finished. So PropertyDamage tried each order in which they could have taken effect, 2 orders at this command, and none of them explains the real events the system returned. The predicted events above come from the first of those orders, which explains every other command that had answered:
  {1, 1}, {2, 1}
Commands of the two lanes (the two sequences of commands PropertyDamage runs in parallel), in the order PropertyDamage sent them:
These commands overlapped, so 2 orders of them could have explained the real events; the list shows the order PropertyDamage sent them in. A command whose call began while the failing command was still running may be missing from the list.
  lane 1 {1, 1} Refund
  lane 2 {2, 1} Refund  <- failed here
Steps
  {1, 1} %Shop.Refund{amount: 80}
  {2, 1} %Shop.Refund{amount: 80}
Shrink runs: 4
```

Both refunds answered `Refunded`, and no order of the two explains that:
in each, the second refund meets 20 left. After the line "Either the
system under test or the simulator is wrong", the failure says that the
lanes overlapped, how many orders PropertyDamage tried at the failing
command, and the order the predicted events come from. `failure.orders`
holds the same two facts as `%{count: count, order: keys}`; it is `nil`
for every other failure. The list of lane commands that follows adds a line
right after its header: it says how many orders could have explained the
real events, and that the list shows the order PropertyDamage sent the
commands in. A command whose call began while the failing command was
still running may be missing from the list (see [Limits](#limits)).

Each overlap multiplies the orders, and each order standing costs one
simulator call per later leaf. Keep `:yields` small and the lanes short.

### Listed outcomes inside lanes

A lane leaf may list outcomes with `outcomes/1`, as any leaf may (see
[Several correct answers](#several-correct-answers-outcomes-1)). Its real events are matched against the
outcomes listed in each order still standing, the assumed one first, and
an order stands when one of them explains the leaf. When the leaf takes
another outcome than the one the plan assumed, PropertyDamage records it
in the journal as for a leaf outside the lanes and rebuilds the rest of
the plan. The rebuilt plan keeps the schedule as run and the leaves
already sent in both lanes, and no leaf is sent twice. The report's
`Outcomes` section counts lane leaves too. The script `card_lanes.exs`
runs the listing card model in two lanes:

<!-- pd-example: card_lanes.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
two_lanes = [adapter: Card.Adapter, config: %{risk_check: true}, seed: 1, lanes: 2]

{:ok, report} = PropertyDamage.Next.run([model: Card.ListingModel] ++ two_lanes)

IO.puts("#{report.plans} plans passed in two lanes")
```

```bash
mix run card_lanes.exs
```

```text
100 plans passed in two lanes
```

### A gate inside a lane

A `when:` gate on an entry inside a lane is asked once, when the lane's
commands are drawn, on the lane's own predicted state: the scope's
`state` is the lane-alone state, and its `predicted` holds the lane-alone
predictions of the earlier named entries. PropertyDamage does not ask the
gate again when it predicts the lane leaves in order. So the entries a
lane sends are the entries it drew.

Take a sequence that refunds part of a payment, then refunds the rest
behind a gate that asks whether anything is left. In lane 1 alone,
something is left, so the gate lets the second refund in. If lane 2's
refund runs between the two and takes the rest, the gate would have
answered no in that order. The entry is sent anyway, and the comparison
judges its result: a total simulator predicts the refund refused, and a
correct shop refuses it.

### A command whose value its lane did not create

A lane's commands are drawn from the lane's own predicted state, so a
later command of a lane can name a value, a field marked `external()`,
that an earlier leaf of the same lane creates only when the lane runs
alone. Say lane 1 refunds 80 and then cancels that refund by the refund id
the shop creates. If lane 2's refund ran first, lane 1's refund is refused
and creates no id.

PropertyDamage does not send such a command. There is no real value to
send in place of the id, and sending a placeholder or `nil` would test
the model's guess rather than your system. The leaf is skipped: it is not
sent, not compared, and predicts nothing, as an entry whose gate does not
hold. A later leaf of the lane that names a value of a skipped leaf is
skipped too. PropertyDamage decides this from the prediction in order,
in generation and in execution alike. When leaves overlap and several
orders stand, it sends the leaf if the real events of the leaf that creates
the value hold that value, and skips it otherwise.

The run report counts the skipped leaves of the search plans per command,
in the section `Skipped lane commands`
([Skipped lane commands](next_run_report.md#skipped-lane-commands)).
`report.skipped` holds the same counts. A replay of the same journal skips
the same leaves, and the journal records nothing about them.

## Limits

These are the limits of steps with alternatives as built:

- **No atomic sequence.** No option keeps the other lane out of a
  sequence. If your system must see two commands with nothing in
  between, keep them as one command.
- **Depth.** A leaf may sit at most 32 levels below its step. A deeper
  expansion raises during generation and asks for a `when:` that stops
  it.
- **The comparison is per leaf and exact.** It has one form: count,
  module, then every field with `==`. It accepts no second answer of your
  system, except an outcome the simulator listed with `outcomes/1`, `nil`
  for a field marked `maybe_external()`, and, inside lanes, the
  prediction of another order in which overlapping leaves could have
  taken effect.
- **A simulator for lanes is total.** The simulator must predict every
  command in every state the other lane can leave (see
  [What a model owes](#what-a-model-owes)). A simulator that predicts one lane alone well can fail a correct
  system.
- **Overlaps cost simulator calls.** PropertyDamage sets no bound on the
  orders it considers: a lane with many leaves inside one long yield of
  the other lane makes many orders, each predicted again for every later
  leaf.
- **A gate inside a lane reads its own lane.** It is asked once, on the
  lane-alone state, and not again in the order the leaves run (see
  [A gate inside a lane](#a-gate-inside-a-lane)).
- **The list of lane commands has two weak spots.** With yields, a command
  of the other lane whose call began while the failing command was open is
  not listed: the list stops at the failing command, and the failure does
  not record which later commands had already begun. A command
  skipped from the real events after an overlap, not from the prediction,
  is not marked as not sent.
- **The printed leaves are the drawn commands.** `Failure.format/1`
  prints each leaf as generation drew it, placeholders included, not the
  concrete command the new engine sent. A step that picked `parent()` prints one leaf
  line equal to its step line.
- **The shrink budget.** The default of 500 shrink runs may stop before
  the smallest plan of a deep expansion (see
  [The shrink budget](#the-shrink-budget)).
- **Fields and generators.** `fields:` on a command module that defines
  `generator/1` raises when the model loads; define `generator/2` to
  receive fields and merge them over its own map. Nothing outside a
  command changes the map its generator returns.

## See also

- [Getting started with the new engine](next_getting_started.md): the
  wallet project, the plain model, and the glossary.
- [Failures and replay](next_failures_and_replay.md): every line a
  failure prints, and how to save, load and replay its journal.
- [Run report](next_run_report.md): what a passing run exercised.
- [Running in ExUnit](next_exunit.md): the run inside `mix test`.
- `PropertyDamage.Next.StepSpec`: every form `rewrite/2` accepts, with
  the load-time errors.
- `PropertyDamage.Next.run/1`: every option of a run.
- `PropertyDamage.Next.Step` and `PropertyDamage.Next.Plan`: the shape of
  a built plan.
- `PropertyDamage.Next.Failure`: every failure reason.
