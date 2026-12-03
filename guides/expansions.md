# Steps with alternatives

A step with alternatives lets one generated step run in more than one way.
A top-up of 50 can run as one top-up of 50, or as a top-up of 20 followed
by a top-up of 30. PropertyDamage (PD) picks one way for each step it draws, sends the
commands of that way to your system one after another, and checks the
result. When a run fails, PD shrinks the plan, and the way a step ran is
part of what it shrinks.

This guide covers the engine in `PropertyDamage.Next`. It starts with a
quickstart you can follow in a new project. The later sections explain
each part of the quickstart in more depth.

## Words used in this guide

- A **plan** is the list of steps PD draws for one run of your system.
- A **step** is one member of the plan, drawn from a **step spec** in
  your model's `steps/0`. To draw a step, PD generates a command from the
  spec: the step's **drawn command**.
- An **alternative** is one way a step may run. `parent()` is the
  alternative that sends the drawn command as it is. A **sequence** is
  the alternative that sends a list of commands instead.
- An **entry** is one member of a sequence. An entry can have
  alternatives of its own.
- A **scope** is the one argument PD gives to every function in a step
  spec's `when:`, `fields:` or `shared:` (see "The scope").
- A **leaf** is a command PD sends to your system. A step without
  alternatives is its own one leaf. A step that picks a sequence has one
  leaf per entry, or more when an entry has a sequence of its own.
- An **outcome** is one list of events a command may lead to. The
  simulator predicts one outcome per command, or lists several with
  `outcomes/1` (see "Several correct answers").

## Quickstart

The quickstart builds a wallet you can top up. The wallet has a bug: it
accepts a top-up of less than 5 but never credits it. The model draws
top-ups of 10 or more, so a single top-up never shows the bug. A top-up
that runs as two smaller top-ups does.

You need Elixir 1.17 or later and git.

### 1. Create the project

In an empty directory, clone PropertyDamage and create the project next
to it:

```bash
git clone https://github.com/property-damage/property_damage.git
mix new wallet
cd wallet
```

The engine this guide uses is `PropertyDamage.Next`, in
`property_damage/lib/property_damage/next.ex`. If your checkout lacks
that file, check out a branch of PropertyDamage that has it.

Open `mix.exs` and replace the `deps` function with:

```elixir
defp deps do
  [
    {:property_damage, path: "../property_damage"}
  ]
end
```

Then fetch the dependencies:

```bash
mix deps.get
```

### 2. Write the wallet, the model and the adapter

Replace the content of `lib/wallet.ex` with the code below, and delete
`test/wallet_test.exs`: its test calls `Wallet.hello/0`, which the new
file no longer defines. The file holds seven modules:

- `Wallet.Service` is the system under test: a wallet that keeps a
  balance. It holds the bug.
- `Wallet.ToppedUp` is the event a top-up produces.
- `Wallet.TopUp` is the command: a top-up of an amount.
- `Wallet.Simulator` predicts the event of a top-up before anything runs.
- `Wallet.Balance` is a projection: it folds events into a state and
  checks that state after every top-up.
- `Wallet.Model` lists the steps. It gives the top-up two alternatives.
- `Wallet.Adapter` sends each command to the wallet and returns the event
  it observed.

<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Service do
  # A wallet that keeps a balance. Bug: a top-up of less than 5 is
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
end

defmodule Wallet.ToppedUp do
  # What a top-up produces: the amount and the balance the wallet reports.
  defstruct [:amount, :balance]
end

defmodule Wallet.TopUp do
  # A top-up of 10 to 100. A step that writes `fields:` replaces the
  # drawn amount with its own.
  use PropertyDamage.Next.Command

  defstruct [:amount]

  def generator(_state, fields), do: Map.merge(%{amount: integer(10..100)}, fields)
end

defmodule Wallet.Simulator do
  # Predicts the event of a top-up from the state the model expects.
  @behaviour PropertyDamage.Model.Simulator

  @impl true
  def simulate(%Wallet.TopUp{amount: amount}, state),
    do: [%Wallet.ToppedUp{amount: amount, balance: state.expected + amount}]
end

defmodule Wallet.Balance do
  # The balance the model expects and the balance the wallet reported.
  use PropertyDamage.Model.Projection

  @impl true
  def init, do: %{expected: 0, reported: 0}

  @impl true
  def apply(state, %Wallet.ToppedUp{amount: amount, balance: balance}),
    do: %{expected: state.expected + amount, reported: balance}

  @check every: Wallet.TopUp
  def balance_matches(state, _command) do
    state.reported == state.expected or
      PropertyDamage.fail!(
        "the wallet reports #{state.reported}, the model expects #{state.expected}"
      )
  end
end

defmodule Wallet.Model do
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

defmodule Wallet.Adapter do
  # Starts a wallet for each run and sends each top-up to it.
  @behaviour PropertyDamage.Next.Adapter

  @impl true
  def setup(_config, _runtime), do: Wallet.Service.start()

  @impl true
  def execute(%Wallet.TopUp{amount: amount}, _assigns, wallet) do
    balance = Wallet.Service.top_up(wallet, amount)
    {:ok, [%Wallet.ToppedUp{amount: amount, balance: balance}]}
  end

  @impl true
  def teardown(wallet), do: Wallet.Service.stop(wallet)
end
```

### 3. Run it

Create `run.exs` in the project directory:

<!-- pd-doc-verify: runnable -->
```elixir
{:error, failure} =
  PropertyDamage.Next.run(model: Wallet.Model, adapter: Wallet.Adapter, seed: 1)

IO.puts(PropertyDamage.Next.Failure.format(failure))
```

Then run the script:

```bash
mix run run.exs
```

The run fails, and PD prints the shrunk plan:

```text
Failed at leaf {{0, 5}, 0} of step {0, 5} (TopUp): {:events_differ, {{0, 5}, 0}, [%Wallet.ToppedUp{amount: 1, balance: 1}], [%Wallet.ToppedUp{amount: 1, balance: 0}]}
Either the system under test or the simulator is wrong; PD cannot tell which.
Steps
  {0, 5} %Wallet.TopUp{amount: 10}
    {{0, 5}, 0} %Wallet.TopUp{amount: 1}
    {{0, 5}, 1} %Wallet.TopUp{amount: 9}
Shrink runs: 8
```

### 4. Read the failure

- The first line names the command that was sent when the run failed:
  the leaf `{{0, 5}, 0}` of step `{0, 5}`, a `TopUp`. After the colon comes
  the reason: the events the wallet returned differ from the events the
  simulator predicted for that leaf, a balance of 0 where the simulator
  predicted 1.
- The second line says that PropertyDamage cannot tell whether the wallet
  or the simulator is wrong.
- Under `Steps` is the shrunk plan. It holds one step, a top-up of 10.
  `{0, 5}` is the step's key: lane 0 (the plan has one lane) and slot 5.
  The step kept its slot while the shrink removed the steps before it.
- The two indented lines are the step's leaves. The step picked the
  sequence, so PD sent a top-up of 1, then a top-up of 9. The wallet did
  not credit the top-up of 1, so the run failed at that leaf.
- `Shrink runs: 8` is the number of plans PD ran while it shrank the
  failing plan to this one.
- A raise inside the adapter prints by its message on one line (a message
  that spans lines is joined by spaces), for example `raised KeyError: key
  :id not found in: %{}`, and `failure.reason` keeps the exception.

The shrunk plan is the smallest the model can build that still fails. A
top-up is at least 10. The split's first part is at least 1, and the
wallet loses any top-up of less than 5.

### 5. Fix the bug and run again

In `lib/wallet.ex`, replace the `Wallet.Service` module with one that
credits every top-up:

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
end
```

Replace the content of `run.exs` with a run that expects a pass:

<!-- pd-doc-verify: runnable -->
```elixir
{:ok, report} =
  PropertyDamage.Next.run(model: Wallet.Model, adapter: Wallet.Adapter, seed: 1)

IO.puts("#{report.plans} plans passed")
```

`mix run run.exs` now prints `100 plans passed`.

The rest of this guide uses the fixed wallet. Its longer examples build
on the modules of `lib/wallet.ex`. To try one, save it in the project as
a script, such as `example.exs`, and run `mix run example.exs`.

## How a run fits together

`PropertyDamage.Next.run/1` takes a model, an adapter and a seed. The
quickstart used each piece once:

- The **model** (`PropertyDamage.Next.Model`) lists the step specs in
  `steps/0`, names a simulator in `simulator/0`, and names a projection
  in `command_sequence_projection/0`. It may name more projections in
  `check_projections/0`.
- A **command module** (`PropertyDamage.Next.Command`) defines a struct
  and a `generator/2`. The generator returns a map from field name to a
  value or a generator, and PD draws each generator.
- The **simulator** predicts the events of each command from the
  predicted state. PD calls it while it builds a plan, before anything
  runs, so a later step can depend on what an earlier one predicts.
- A **projection** folds events into a state. While PD builds a plan, the
  projection folds predicted events. While the plan runs, it folds the
  events your adapter returns, and its `@check` functions run.
- The **adapter** (`PropertyDamage.Next.Adapter`) starts the system in
  `setup/2`, sends each leaf in `execute/3`, and stops the system in
  `teardown/1`. `execute/3` returns `{:ok, events}` or
  `{:error, reason}`.

For each plan, PD calls `setup/2`, then `execute/3` once per leaf, then
`teardown/1`. PD builds up to `:max_plans` plans (default 100) of up to
`:max_steps` steps (default 20). The same seed builds the same plans, so a
failure reproduces.

`run/1` returns `{:ok, report}` when every plan passes, or
`{:error, failure}` for the first plan that fails, shrunk.
`PropertyDamage.Next.Failure.format/1` prints a failure, and
`failure.journal` replays it with `PropertyDamage.Next.replay/2`.

## The checks a run accepts

A `@check` function sits in a projection, and its first argument is that
projection's state. This engine runs five forms:

- `@check every: N` runs after every Nth command or event.
- `@check every: CommandModule` runs after each command or event of that
  module, as `Wallet.Balance` does with `Wallet.TopUp`.
- `@check every: [CommandModule, ...]` runs after each command or event of
  any listed module. A module listed twice runs the check once.
- `@check at: :startup` runs once per execution, after `setup/2` and before
  the first leaf, on the projection's initial state.
- `@check at: :teardown` runs once per execution, after the last leaf and
  before `teardown/1`, on the final state.

The second argument of a check that follows steps is the command or event.
For `at: :startup` and `at: :teardown` it is the phase atom, `:startup` or
`:teardown`. A check fails when it returns `false` or `nil`, returns
`{:fail, message}`, or raises (`PropertyDamage.fail!/2` raises).

The next projection holds one check of each new form. The list names
`Wallet.TopUp`, a command, and `Wallet.ToppedUp`, an event, so the check
runs after both:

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
  # The quickstart's steps, with the audit projection added.
  use PropertyDamage.Next.Model

  def steps, do: Wallet.Model.steps()
  def simulator, do: Wallet.Simulator
  def command_sequence_projection, do: Wallet.Balance
  def check_projections, do: [Wallet.Audit]
end

{:ok, _report} =
  PropertyDamage.Next.run(model: Wallet.AuditModel, adapter: Wallet.Adapter, seed: 1)
```

A teardown check runs only when every leaf passed, so it sees the state
after the whole plan. It fails the run with the step `:teardown`, and a
startup check that fails does so with the step `:startup`, before any leaf
reaches the adapter. In both, `failure.sent_assigns` is `nil`, and the
reason is `{:check, name, message}`. The first line of
`PropertyDamage.Next.Failure.format/1` names the place:

- `Failed at startup, before the first step: ` and the reason;
- `Failed at teardown, after the last step: ` and the reason.

A failure at a command of a step names the command by the last segment of
its module name: `Failed at step <step> (<Command>): ` and the reason when
the command is the step's own, and `Failed at leaf <leaf> of step <step>
(<Command>): ` and the reason when another command of a step with several
commands failed. The next
check expects an empty wallet at the end, which no top-up leaves, so it
fails after the first plan:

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
  # The quickstart's steps, with the teardown check added.
  use PropertyDamage.Next.Model

  def steps, do: Wallet.Model.steps()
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

The run prints the first line of the failure:

```text
Failed at teardown, after the last step: {:check, :wallet_is_empty, "the wallet holds 10"}
```

The shrink keeps a teardown failure at teardown: a plan that fails at a
step never replaces it, and the reverse holds too. A startup failure does
not depend on the steps, so it shrinks to a plan with no step.

This engine differs from the one behind `PropertyDamage.run/1` in two
ways. It has no pollers, so the teardown point is after the last leaf, not
after pollers settle. It runs one target, so no teardown check runs after
a failed execution.

`@eventually` is not supported by the new engine yet: the new engine's
state changes only when a leaf returns, and nothing else delivers events.
A model with an `@eventually` check, or with any form not listed above,
raises `ArgumentError` when the run loads it, naming the check.

## Stating alternatives

`PropertyDamage.Next.StepSpec.rewrite/2` is the one function that gives
a step alternatives. It takes the step specs and a function. PD calls the
function with each spec. The function returns the spec unchanged, or a
list of alternatives for it.

```elixir
StepSpec.rewrite([TopUp], once(&split/1))
```

### The alternatives

The list the function returns holds one or more alternatives:

- `parent()` sends the drawn command as it is.
- A list of entries is a sequence: PD sends its entries one after
  another.
- Either one inside a tuple with options: `{parent(), weight: 3}` or
  `{[entry, entry], weight: 1, when: ..., shared: ...}`.

PD picks one alternative by weight each time it draws the step. An
alternative without `weight:` counts 1. The order matters to the shrink:
PD lowers a pick toward the first alternative, so put the plainest one,
usually `parent()`, first.

The tuple of a sequence also takes:

- `when:` a function that says whether PD may pick the sequence. It
  receives a scope (see "The scope"), and its `state` and `parent` fields
  are the ones it can use.
- `shared:` a map, or a function of the scope that returns one. PD
  draws its values once per pick, and every entry of the sequence reads
  them under `shared`.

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
| an alternative (`when:`, `shared:`) | the predicted state | the drawn command being expanded | `%{}` | `%{}` |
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

`weight:` on an entry raises `ArgumentError`: PD picks among alternatives,
not among entries.

`fields:` is a map, or a function that returns a map. PD hands the map to
the command's `generator/2` exactly as written, and the generator merges
it over its own map. The function receives the scope. Every key must be a field of the command's struct.
Otherwise PD raises `ArgumentError`: for a map when the model loads, for
a function when PD draws the entry.

A function can read other draws, so PD treats a StreamData generator it
returns as it treats one that a `from/2` function returns: PD's engine
draws it, warns about it once and lists it in the plan's `kept`, or
raises with `dependent_stream_data: :raise`. Return one of PD's
descriptions, `integer/1`, `member_of/1` or `boolean/0`, to avoid both.

The next model lets a top-up run as itself followed by a confirmation of
the balance. It names the first entry with `as:` and reads its predicted
event in a later entry with `event/3`. The confirmation also carries a
gate, which the next section explains:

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

for step <- plan.steps, leaf <- step.leaves || [] do
  IO.inspect(leaf.command)
end
```

`Wallet.Confirm` defines no `generator/2`, so it uses the default one,
which returns the fields as they are. The adapter would need a clause for
`Wallet.Confirm` before this model could run.

### Gating an entry

`when:` on an entry is a gate. PD calls it with the entry's scope before
it draws the entry, once per draw. `false` or `nil` withholds the entry,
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
`event?/3` answers `false`, so PD sends no capture. A spec given as an
entry keeps its `when:` as the entry's gate. A `parent()` entry has no
gate.

The gate travels with the spec. Here is one spec, `capture`, with a gate
that states when a capture is valid: it holds while the last authorization
the model predicted was granted. The author uses the spec as a step and as
entry 2 of the sequence a payment runs as. The sequence is an
authorization, then the capture:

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
  # `decline` says whether the service declines the authorization.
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
  # `capture` is one spec, used as a step and as entry 2 of the sequence a
  # payment runs as. Its gate holds while the last authorization predicted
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
draws sequences with and without a capture:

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
as:

<!-- pd-doc-verify: runnable -->
```elixir
defmodule Gate.RefundModel do
  # `refund` is one spec, used as a step and as both entries of the sequence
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

A spec's own `when:` is asked wherever the spec is used. As a step, it is
asked on the state before the step. As an entry of a sequence, it is asked
on the state after the earlier entries of the same sequence, as the
earlier entries predict it. If a gate states when a command is valid, that
is the rule you want. If it limits how often the command is picked, write
the entry without it, or with a gate of its own.

### Names of any term

`as:` takes any term, and `nil` means no name. A model that builds a
sequence in a loop gives each entry its own name from the loop:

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

for step <- plan.steps, leaf <- step.leaves || [] do
  IO.inspect(leaf.command)
end
```

Two entries of one sequence may not share a name. A name that holds a
function, a pid, a reference or a port, at any depth, also raises
`ArgumentError`: such a value differs from one run to the next, so a
saved journal could not match it. One name may appear in two different
sequences. PD checks names where it builds a sequence, which is when the
model loads, or during generation for the entries a `recurse/1` function
creates.

### Assigns

An assign is a value PD draws for your adapter rather than for the
command's struct, for example whether to retry a request. A step or an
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

The call is `Runtime.ack(runtime, key)`. `runtime` is the handle the
adapter's `setup/2` receives as its second argument, so the adapter keeps
it in the context `setup/2` returns, where `execute/3` can reach it.

An assign whose value is `nil` or `false` counts as not set. The adapter
must not acknowledge it: `ack/2` raises
`PropertyDamage.Next.AcknowledgedUnsetAssignError` for a key that is
absent, `nil` or `false`.

The first argument must be that handle. `ack/2` raises
`PropertyDamage.Next.AcknowledgedWithoutRuntimeError` for any other first
argument, such as the adapter's own context, whatever the key. Like the
other two errors, it is a misuse of PropertyDamage and not a failure of the
system:
`PropertyDamage.Next.run/1` and `PropertyDamage.Next.replay/2` raise it,
and a run does not shrink it.

An adapter that never acts on an assign lists its key in the
`:ignored_assigns` option of `PropertyDamage.Next.run/1`. PD refuses a
listed key that no spec sets, which catches a typo, but it reads only the
keys of `assigns:` maps. It cannot see the keys an `assigns:` function
returns, because the function runs only when PD draws a step. While any
spec of the model holds such a function, PD accepts every listed key, so
a misspelled key is not refused.

### `once/1`, `recurse/1` and later functions

The function you give `rewrite/2` may return entries of the same command
as the spec it receives. The quickstart's split returns two `TopUp`
entries. Should PD apply the function to those entries too? You decide by
wrapping the function:

- `once(fun)` applies `fun` only to the specs `rewrite/2` receives. A
  split top-up splits once.
- `recurse(fun)` also applies `fun` to the entries it returned, one level
  at a time. A half of a split top-up may split again, and so on.

A bare function that would expand an entry it returned raises when the
model loads, and the message names both wrappers. To find out, PD calls a
bare function once more on each entry it returned, so keep side effects
out of it. A recursive split needs
a `when:` that stops it: PD raises during generation when a leaf would sit
more than 32 levels below its step.

`recurse(fun)` applies `fun` to every entry it returned, whatever the
entry's command. In a model whose sequences hold entries of other
commands, `fun` needs a clause for each command it can meet. A clause
that returns its spec unchanged leaves that spec or entry as it is. If
no clause matches, generation raises `FunctionClauseError`. In a level
that expands an entry, `parent` is that entry's drawn command.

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

{:ok, _report} =
  PropertyDamage.Next.run(model: Wallet.DeepModel, adapter: Wallet.Adapter, seed: 1)
```

You can call `rewrite/2` more than once. A function given to a later
`rewrite/2` applies to every leaf that earlier functions produced, as a
level of its own. PD also calls it once on each spec that already has
alternatives: a change it makes there applies, since PD draws that spec's
command before it picks an alternative, and a list it returns there is
dropped unless the spec has a `parent()` alternative. `StepSpec.merge/2` is
the one function that sets `fields:` and `assigns:` on a spec, so it changes
a spec without expanding it. A later function that merges an assign into
every spec gives every leaf that assign:

<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.RetryModel do
  # The quickstart's steps, with a retry assign on every leaf.
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.Gen, only: [member_of: 1]

  alias PropertyDamage.Next.StepSpec

  def steps do
    StepSpec.rewrite(
      Wallet.Model.steps(),
      &StepSpec.merge(&1, assigns: %{retry: member_of([false, true])})
    )
  end

  def simulator, do: Wallet.Simulator
  def command_sequence_projection, do: Wallet.Balance
end

plan = PropertyDamage.Next.plan(Wallet.RetryModel, 1)

for step <- plan.steps, leaf <- step.leaves do
  true = Map.has_key?(leaf.assigns, :retry)
end
```

The adapter must then acknowledge `:retry` when a leaf's `:retry` is
true (see "Assigns"). The next adapter keeps the runtime in its context
and acknowledges `:retry` only then:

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

{:ok, _report} =
  PropertyDamage.Next.run(model: Wallet.RetryModel, adapter: Wallet.RetryAdapter, seed: 1)
```

`merge/2` composes `fields:` with the value a spec already has, so a later
function can add a field without losing the fields an earlier one set.
The rule: PropertyDamage resolves each side, a map as it is and a function
by calling it with the scope, and merges the later side over the earlier
one. The later side wins a key both name, and the earlier keys the later
side does not name stay. Two maps merge into one map at once. When either
side is a function, the spec holds a function of the scope that resolves
and merges both sides at each draw. The next example merges a map over a
function and calls the result with a scope:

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

The function sets the amount from the state and the note to `:rent`; the
map sets the note to `:gift`. The merged value prints:

```text
%{amount: 40, note: :gift}
```

## What generation does with alternatives

PD builds a plan before it runs anything. For a step whose spec has
alternatives, PD:

1. draws the step's command and assigns, as for any step;
2. picks one alternative by weight, among those whose `when:` holds, and
   records the pick in the plan's journal;
3. draws the `shared:` values of the pick, once;
4. draws each entry in order, depth first. An entry with alternatives of
   its own picks among them in the same way.

Each leaf is predicted in turn. PD calls the simulator for a leaf with the
state after the earlier leaves, so a later entry can depend on what an
earlier one predicts.

Each leaf has a key that nests one level per expansion below the step's
key. In the quickstart, the step `{0, 5}` has leaves `{{0, 5}, 0}` and
`{{0, 5}, 1}`: positions 0 and 1 of the sequence the step picked. A step
that picks `parent()` has one leaf, whose key is the step's key.

`PropertyDamage.Next.plan/3` builds a plan without running it, which
helps you check what a model draws:

<!-- pd-doc-verify: runnable -->
```elixir
plan = PropertyDamage.Next.plan(Wallet.Model, 1)

for step <- plan.steps do
  {pick, commands} = step.path
  IO.puts("#{inspect(step.key)}: alternative #{pick}, leaf count #{length(commands)}")
end
```

On seed 1 the first lines read:

```text
{0, 1}: alternative 0, leaf count 1
{0, 2}: alternative 0, leaf count 1
{0, 3}: alternative 0, leaf count 1
{0, 4}: alternative 1, leaf count 2
```

`step.path` holds the pick: the index of the alternative, counted from 0
in the order your function returned them, and the leaf commands in order.
Alternative 0 is `parent()` in `Wallet.Model`, so those steps have one
leaf. `step.leaves` lists each leaf as
`%{key: key, command: command, assigns: assigns}`. Both are `nil` for a
step whose spec has no alternatives.

If no alternative is offered at a step, generation raises. Leave one
alternative without a `when:`, such as `parent()`.

## Running each leaf, and comparing events

PD sends each leaf as its own call of `execute/3`, in order, with the
leaf's command and its merged assigns. After each leaf the projections
fold the events the adapter returned, and the checks run. A failing leaf
fails the run at its step, and later leaves of that step do not run.

A value your system mints for one leaf reaches later leaves as the real
value. A field marked with `PropertyDamage.external()` in an event struct
is minted by your system. While PD builds the plan, such a field holds a
placeholder. When the leaf runs, PD replaces the placeholder with the
value the system returned.

### The comparison

A model finds only the faults its checks catch, unless PD also compares
each leaf's real events with the events the simulator predicted for it.
PropertyDamage does this on every run, for every leaf, the leaves
inside lanes included (see "Two lanes"). There is no option to turn it
off. PropertyDamage compares, in order:

1. the number of events;
2. the module of the event at each position;
3. every field, with `==`, through structs, maps, lists and tuples.

The strict rule for placeholders: a field whose prediction holds a
placeholder equals only the real value that placeholder stands for. A
system that answers with an id it minted for another command therefore
differs.

The comparison runs after the leaf completes and before the checks run.
A leaf whose call fails (`{:error, reason}`) is not compared.
A difference fails the run with
`{:events_differ, leaf_key, predicted, real}`, and the checks of that
leaf do not run.

The next example wraps the fixed wallet in an adapter that misreports the
balance after a top-up of less than 5. The model's projection holds no
check, so only the comparison finds the fault:

<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Expected do
  # The balance the model expects, with no check.
  use PropertyDamage.Model.Projection

  @impl true
  def init, do: %{expected: 0}

  @impl true
  def apply(state, %Wallet.ToppedUp{amount: amount}), do: %{expected: state.expected + amount}
end

defmodule Wallet.UncheckedModel do
  use PropertyDamage.Next.Model

  def steps, do: Wallet.Model.steps()
  def simulator, do: Wallet.Simulator
  def command_sequence_projection, do: Wallet.Expected
end

defmodule Wallet.MisreportingAdapter do
  # Reports the balance from before a top-up of less than 5.
  @behaviour PropertyDamage.Next.Adapter

  @impl true
  def setup(config, runtime), do: Wallet.Adapter.setup(config, runtime)

  @impl true
  def execute(%Wallet.TopUp{amount: amount}, _assigns, wallet) do
    balance = Wallet.Service.top_up(wallet, amount)
    reported = if amount < 5, do: balance - amount, else: balance
    {:ok, [%Wallet.ToppedUp{amount: amount, balance: reported}]}
  end

  @impl true
  def teardown(wallet), do: Wallet.Adapter.teardown(wallet)
end

options = [model: Wallet.UncheckedModel, adapter: Wallet.MisreportingAdapter, seed: 1]

{:error, failure} = PropertyDamage.Next.run(options)

IO.puts(PropertyDamage.Next.Failure.format(failure))
```

The run fails, although no check names the fault:

```text
Failed at leaf {{0, 5}, 0} of step {0, 5} (TopUp): {:events_differ, {{0, 5}, 0}, [%Wallet.ToppedUp{amount: 1, balance: 1}], [%Wallet.ToppedUp{amount: 1, balance: 0}]}
Either the system under test or the simulator is wrong; PD cannot tell which.
Steps
  {0, 5} %Wallet.TopUp{amount: 10}
    {{0, 5}, 0} %Wallet.TopUp{amount: 1}
    {{0, 5}, 1} %Wallet.TopUp{amount: 9}
Shrink runs: 8
```

The first line names the leaf `{{0, 5}, 0}` and its command, the events the
simulator predicted for it, and the events the adapter returned. The second line is
the message of the next section.

### The message

`Failure.format/1` prints two things for a difference, besides the first
line:

- "Either the system under test or the simulator is wrong; PD cannot tell
  which."
- When PD sent the leaf assigns, the line "PD sent the leaf these
  assigns:", then one indented line per assign with the value the adapter
  received, then "If a correct system hides this data, the system is
  wrong; if not, the data belongs in the command." A leaf that was sent
  no assigns prints neither these lines nor the second text.

No other failure prints them. A leaf whose simulator listed several
outcomes adds one more line (see "What PD does with listed outcomes").

### A value the system must mint: `external()`

A field marked with `external()` in an event struct is a value the system
mints. If the system answers `nil` there, the leaf fails with
`:events_differ`, at the leaf that should have minted the value. Without
this rule, the `nil` would pass the comparison and reach a later command
that picks the value, far from the leaf at fault.

<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Opened do
  # The wallet's id is minted by the system.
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

A system that answers `"w-1"` passes. A system that answers `nil` fails
with `:events_differ`.

### A value the system may leave `nil`: `maybe_external()`

Some fields are minted for some requests only, such as a code a service
issues when it has one. Mark such a field with `maybe_external()`. It
behaves as `external()` with one difference: a real `nil` passes. A real
value still follows the strict rule.

A later command that picks the value is then sent `nil`. Write the
command, the simulator and the adapter so that `nil` is a valid argument
there, or keep the model from picking the value when it may be absent.
The next example sends the adapter's answer back through a command, and
shows what the command receives:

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

The run passes, and the first share received `nil`. With `external()` in
place of `maybe_external()`, the same system fails at the invite.

What the comparison does not do:

- It does not know a field your simulator cannot know, such as a
  timestamp or a counter, so such a field differs on every leaf. Mark
  it `external()`, or `maybe_external()` if the system may answer `nil`:
  the strict rule then stands in for the prediction.
- A journal records nothing about the comparison, except which listed
  outcome a leaf took (see the next section), so a replay compares as a
  run does.

## Several correct answers: `outcomes/1`

An **outcome** is one list of events a command may lead to. Most commands
have one correct outcome, and the simulator predicts it. Some systems may
answer one command in more than one correct way: a card service may
authorize a payment or decline it by a rule the model cannot see. This
section shows how to predict each case.

### When the test decides, predict exactly

If the test itself decides which answer the system gives, the simulator
predicts that answer and needs nothing more. The test decides when the
answer follows from a field of the command, or from a mock the test
configures. Take the authorization and the gated capture of "Gating an
entry". Here the payment carries a card that the test marks valid or
blocked, and the service declines a blocked card:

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
  # A payment runs as an authorization, then a capture that PD sends only
  # when the authorization is predicted to succeed.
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

{:ok, _report} = PropertyDamage.Next.run(model: Card.Model, adapter: Card.Adapter, seed: 1)
```

Prefer this form whenever the test can decide. Every prediction is
exact, so a wrong answer fails at once, and the gate on the capture
reads a prediction that holds.

### When the system decides, list the outcomes

With `risk_check: true`, the service also declines some valid cards by a
rule the model does not know. The exact simulator predicts `Authorized`
for those payments, so the run fails at the first one:

<!-- pd-doc-verify: runnable -->
```elixir
risky = [adapter: Card.Adapter, config: %{risk_check: true}, seed: 1]

{:error, failure} = PropertyDamage.Next.run([model: Card.Model] ++ risky)

IO.puts(PropertyDamage.Next.Failure.format(failure))
```

```text
Failed at leaf {{0, 4}, 0} of step {0, 4} (Authorize): {:events_differ, {{0, 4}, 0}, [%Card.Authorized{amount: 7}], [%Card.Declined{amount: 7}]}
Either the system under test or the simulator is wrong; PD cannot tell which.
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
one outcome, a list of events:

<!-- pd-doc-verify: runnable -->
```elixir
defmodule Card.ListingSimulator do
  # Lists both answers for a valid card: the service may decline it.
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

{:ok, report} = PropertyDamage.Next.run([model: Card.ListingModel] ++ risky)

IO.puts(PropertyDamage.Next.Report.format(report))
```

The same service now gives no failure. The rules of the list:

- A plain list of events, as before, stays one outcome.
- An outcome carries no weight. PD does not pick among the outcomes: the
  system does, and PD follows it.
- Two outcomes of one listing must differ. An empty listing, an element
  that is not a list, and `outcomes/1` inside a list instead of as the
  whole result of `simulate/2` each raise `ArgumentError`, naming the
  command.
- Gates and later entries read the assumed outcome (see the next
  section) through `Command.event?/3` and `Command.event/3`, as they read
  any prediction. In `Card.Model`, the capture's gate reads the assumed
  `Authorized`.

### What PD does with listed outcomes

PD builds the plan before it runs anything, so it must assume one
outcome per leaf. It assumes the outcome the journal records for the
leaf, or the first listed outcome when the journal records none. The
predicted state, the gates and the later draws all follow the assumed
outcome.

When the leaf runs, PD compares its real events with the assumed
outcome, as for any leaf:

1. If they match, the run goes on.
2. If they differ, PD compares them with each other listed outcome, in
   the listed order. On the first match, PD records that outcome in the
   journal, under the key `{leaf_key, :outcome}` with its index counted
   from 1. PD then rebuilds the rest of the plan from that journal and
   goes on with the next leaf. The leaves already sent stay as they ran,
   and PD never sends a leaf twice.
3. If they match no listed outcome, the leaf fails with
   `{:events_differ, leaf_key, predicted, real}`, where `predicted` is the
   assumed outcome. `Failure.format/1` adds the line "The simulator
   listed N outcomes for this leaf and the real events match none of
   them; the predicted events above are the outcome PD assumed."

The rebuilt plan follows the outcome the system took. In the card model,
a declined authorization rebuilds the plan with the capture's gate
reading `Declined`, so PD sends no capture. A later step whose stored
pick the new state no longer offers is withdrawn: PD skips that step in
this plan, and its slot shows in the report's `Withdrawn` list. The
rebuilt plan is the same plan as run: it counts once against
`:max_plans`.

List the most common outcome first. Each time the system takes another
outcome, PD rebuilds the rest of the plan once, and the first outcome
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

The next example replays the plan of seed 3 against the risky service,
and lists the outcomes its leaves took:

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

```text
{{0, 1}, 0} took outcome 2
```

The journal of seed 3 records no outcome: every leaf assumes outcome 1.
The service declined the authorization `{{0, 1}, 0}`, so the journal as
run records outcome 2 for it.

A recorded outcome is an index into the outcomes the simulator lists. If
you change the simulator so that it lists fewer outcomes for a leaf than
the index a saved journal records, PropertyDamage cannot tell which
outcome the journal meant. `plan/3` and `replay/2` then raise
`PropertyDamage.Next.ModelChangedError` for a leaf outside the lanes,
before anything runs. The next example records outcome 5 for the
authorization, which lists 2:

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
not counted. The report of the risky run above ends with:

```text
Outcomes
  Card.Authorize
    outcome 1 [Card.Authorized]: matched 914
    outcome 2 [Card.Declined]: matched 103
```

Each outcome line gives its index, the modules of its events and its
count. A count of 0 means that no leaf of the search plans took that
outcome.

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
  stays. Take a service that declines multiples of 7 and a failure that
  needs a decline at 21. Most values the shrink tries below 21 are not
  multiples of 7, so the service authorizes them and the failure goes
  away. The shrunk plan may keep 21.

## How the shrink reduces an expanded failure

When a plan fails, PD shrinks it: it edits the plan's draws, rebuilds
each candidate plan, runs it, and keeps a candidate that fails the same
way at the same step or an earlier one. For a step with alternatives, the
shrink also:

- lowers each pick toward the first alternative, so a step that can run as
  `parent()` ends up doing so unless the failure needs the sequence;
- removes a step together with all its leaves, and together with every
  later step that uses a value one of those leaves minted. It never
  removes one leaf alone;
- lifts a child: it replaces a step, or an entry below it, by one of the
  entries of the alternative it picked, and keeps the result only when
  the plan gets smaller.

"Fails the same way" means the same failed check, the same adapter error
(its tag, for a tagged tuple such as `{:declined, id}`), or the same
exception module. For `:events_differ`, it means the same kind of
difference: the number of events, the module of an event, or its fields.

### The shrink budget

The shrink runs at most `:max_shrink_runs` plans (default 500). The
default comes from a measurement: over 340 shrinks, 17 models with 20
seeds each, the median shrink took 26 runs, 295 of the 340 (87 percent)
converged within 100 runs, and all 340 converged by 470 runs. A default of
100 stopped one shrink in eight before it finished; 500 stops none of
those 340. A failure at a leaf two or more levels below its step can need
several hundred runs to reach the smallest plan, because every lift and
every lowered pick costs a run. When the budget ends the shrink,
`failure.shrink_ended` is `:cap` and the printed failure ends with a line
that says so. Raise the budget for such a model:

<!-- pd-doc-verify: runnable -->
```elixir
options = [
  model: Wallet.UncheckedModel,
  adapter: Wallet.MisreportingAdapter,
  seed: 1
]

{:error, capped} = PropertyDamage.Next.run([max_shrink_runs: 3] ++ options)
IO.puts(PropertyDamage.Next.Failure.format(capped))

{:error, done} = PropertyDamage.Next.run([max_shrink_runs: 1_000] ++ options)
IO.inspect({capped.shrink_ended, done.shrink_ended})
```

With a budget of 3, the printed failure ends with:

```text
Shrinking stopped at 3 runs (max_shrink_runs). The plan may shrink further.
```

With a budget of 1,000, the shrink ends on its own, and `shrink_ended` is
`:done`.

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

<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.SlowAdapter do
  # The same system, with 20 ms of latency on each command.
  @behaviour PropertyDamage.Next.Adapter

  @impl true
  def setup(config, runtime), do: Wallet.MisreportingAdapter.setup(config, runtime)

  @impl true
  def execute(command, assigns, wallet) do
    Process.sleep(20)
    Wallet.MisreportingAdapter.execute(command, assigns, wallet)
  end

  @impl true
  def teardown(wallet), do: Wallet.MisreportingAdapter.teardown(wallet)
end

{:error, limited} =
  PropertyDamage.Next.run(
    model: Wallet.UncheckedModel,
    adapter: Wallet.SlowAdapter,
    seed: 1,
    max_shrink_time: 50
  )

limited.shrink_ended |> IO.inspect()

limited
|> PropertyDamage.Next.Failure.format()
|> String.split("\n", trim: true)
|> List.last()
|> IO.puts()
```

The shrink stops on the time limit, and the last line of the printed
failure reads like this (the number of milliseconds varies with the
machine):

```text
Shrinking stopped after 126 ms (max_shrink_time). The plan may shrink further; raise max_shrink_time or remove it.
```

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
two lanes run interleaved on a schedule that PD draws into the plan.

Every leaf of a lane step is a point of that schedule. The other lane may
run between two leaves of one step. Inside one leaf, your adapter may
also return `{:yield, continuation}` to mark a place where the other lane
may run; PD calls `continuation` later to finish the leaf. Each leaf may
yield at most `:yields` times (default 1). In the prefix, and in a plan
with one lane, PD calls the continuation right away. See
`PropertyDamage.Next.Adapter` for the rules of a yield.

Both lanes run against the one context that the adapter's `setup/2`
returned for the plan.

A prefix step keeps the key `{0, slot}`. A lane step has the key
`{1, slot}` or `{2, slot}`. A printed failure lists the prefix steps,
then lane 1's, then lane 2's.

<!-- pd-doc-verify: runnable -->
```elixir
{:ok, report} =
  PropertyDamage.Next.run(
    model: Wallet.Model,
    adapter: Wallet.Adapter,
    seed: 1,
    max_steps: 2,
    lanes: 2
  )

IO.puts("#{report.plans} plans passed in two lanes")

plan = PropertyDamage.Next.plan(Wallet.Model, 1, max_steps: 2, lanes: 2)
[{0, _}, {0, _}, {1, _}, {1, _}, {1, _}, {2, _}, {2, _}, {2, _}] = Enum.map(plan.steps, & &1.key)
```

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
other lane run inside it (see "Overlapping leaves"). This second prediction draws
nothing: the commands stay as each lane drew them, and only the predicted
events change. A lane leaf's prediction therefore reads the state that
the other lane's earlier leaves left.

While the plan runs, each lane leaf is compared with that prediction, by
the rules of "The comparison": the strict rule for placeholders and the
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
every refund booked, without looking at what is left:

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

lanes = [lanes: 2, lane_steps: 1, max_steps: 0, max_plans: 1, seed: 1]

{:error, failure} = PropertyDamage.Next.run([model: Shop.BookingModel, adapter: Shop.Adapter] ++ lanes)

IO.puts(PropertyDamage.Next.Failure.format(failure))
```

The shop is correct, and the run fails:

```text
Failed at step {2, 1} (Refund): {:events_differ, {2, 1}, [%Shop.Refunded{amount: 80}], [%Shop.Refused{amount: 80}]}
Either the system under test or the simulator is wrong; PD cannot tell which.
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
reads what is left in the state it is given:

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

{:ok, report} = PropertyDamage.Next.run([model: Shop.Model, adapter: Shop.Adapter] ++ lanes)

IO.puts("#{report.plans} plan passed")
```

### Which command failed, and in what order

A step with several commands can fail at any one of them, and the other
lane may run between two of them. A failure shows both. The next bank
pays in two commands, an authorization and then a capture. It also lets a
release of everything it holds run. The simulator predicts every capture
booked. A release between a payment's two commands leaves nothing to
capture:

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
  the real events so far contradict, by the rules of "The comparison".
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
refunds that overlap both book 80 of 100:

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

The correct shop passes every plan, whichever refund took effect first.
The racing shop fails:

```text
Failed at step {2, 1} (Refund): {:events_differ, {2, 1}, [%Shop.Refused{amount: 80}], [%Shop.Refunded{amount: 80}]}
Either the system under test or the simulator is wrong; PD cannot tell which.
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
still running may be missing from the list (see "Limits").

Each overlap multiplies the orders, and each order standing costs one
simulator call per later leaf. Keep `:yields` small and the lanes short.

### Listed outcomes inside lanes

A lane leaf may list outcomes with `outcomes/1`, as any leaf may (see
"Several correct answers"). Its real events are matched against the
outcomes listed in each order still standing, the assumed one first, and
an order stands when one of them explains the leaf. When the leaf takes
another outcome than the one the plan assumed, PropertyDamage records it
in the journal as for a leaf outside the lanes and rebuilds the rest of
the plan. The rebuilt plan keeps the schedule as run and the leaves
already sent in both lanes, and no leaf is sent twice. The report's
`Outcomes` section counts lane leaves too.

<!-- pd-doc-verify: runnable -->
```elixir
two_lanes = [adapter: Card.Adapter, config: %{risk_check: true}, seed: 1, lanes: 2]

{:ok, report} = PropertyDamage.Next.run([model: Card.ListingModel] ++ two_lanes)

IO.puts("#{report.plans} plans passed in two lanes")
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

### A command whose value its lane did not mint

A lane's commands are drawn from the lane's own predicted state, so a
later command of a lane can name a value, a field marked `external()`,
that an earlier leaf of the same lane mints only when the lane runs
alone. Say lane 1 refunds 80 and then cancels that refund by the refund id
the shop mints. If lane 2's refund ran first, lane 1's refund is refused
and mints no id.

PropertyDamage does not send such a command. There is no real value to
send in place of the id, and sending a placeholder or `nil` would test
the model's guess rather than your system. The leaf is skipped: it is not
sent, not compared, and predicts nothing, as an entry whose gate does not
hold. A later leaf of the lane that names a value of a skipped leaf is
skipped too. PropertyDamage decides this from the prediction in order,
in generation and in execution alike. When leaves overlap and several
orders stand, it sends the leaf if the real events of the leaf that mints
the value hold that value, and skips it otherwise.

The run report counts the skipped leaves of the search plans per command,
in the section `Skipped lane commands`, one line per command with its
count, or `none`. `report.skipped` holds the same counts as a list of
`%{command: module, count: count}`. A replay of the same journal skips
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
  command in every state the other lane can leave (see "What a model
  owes"). A simulator that predicts one lane alone well can fail a correct
  system.
- **Overlaps cost simulator calls.** PropertyDamage sets no bound on the
  orders it considers: a lane with many leaves inside one long yield of
  the other lane makes many orders, each predicted again for every later
  leaf.
- **A gate inside a lane reads its own lane.** It is asked once, on the
  lane-alone state, and not again in the order the leaves run (see "A
  gate inside a lane").
- **The list of lane commands has two weak spots.** With yields, a command
  of the other lane whose call began while the failing command was open is
  not listed: the list stops at the failing command, and the failure does
  not record which later commands had already begun. A command
  skipped from the real events after an overlap, not from the prediction,
  is not marked as not sent.
- **The printed leaves are the drawn commands.** `Failure.format/1`
  prints each leaf as generation drew it, placeholders included, not the
  concrete command PD sent. A step that picked `parent()` prints one leaf
  line equal to its step line.
- **The shrink budget.** The default of 500 shrink runs may stop before
  the smallest plan of a deep expansion (see "The shrink budget").
- **Fields and generators.** `fields:` on a command module that defines
  `generator/1` raises when the model loads; define `generator/2` to
  receive fields and merge them over its own map. Nothing outside a
  command changes the map its generator returns.

## See also

- `PropertyDamage.Next.StepSpec`: every form `rewrite/2` accepts, with
  the load-time errors.
- `PropertyDamage.Next.run/1`: every option of a run.
- `PropertyDamage.Next.Step` and `PropertyDamage.Next.Plan`: the shape of
  a built plan.
- `PropertyDamage.Next.Failure`: every failure reason.
