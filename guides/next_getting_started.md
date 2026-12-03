# Getting started with the new engine

This page is for a developer who is new to PropertyDamage and wants to
try its new engine. It builds one small project from an empty directory.
After it, you can write a model whose steps each run in one way, run
it against your system, read the failure the run prints, confirm a fix
with a passing run, and name a value that your system creates, such as
an id, in a later command.

The project tests a wallet that you can top up and withdraw from. The
wallet has a fault: it refuses a withdrawal of the whole balance. The
test finds the fault and prints the two commands that show it. You
then fix the wallet and test again.

## Which engine is which

PropertyDamage has two engines. They live side by side in the same
library, and each has its own pages.

- **Today's engine** is `PropertyDamage.run/1`. It is the released
  engine. Its guides start at [Getting Started](getting_started.md).
- **The new engine** is `PropertyDamage.Next`, with its entry point
  `PropertyDamage.Next.run/1`. It is not released yet. It adds steps
  that run in more than one way and steps that run in two interleaved
  lanes ([Steps with alternatives](expansions.md)).

This page and the pages it links to under "Where next" teach the new
engine only. The two engines use different modules for models,
commands and adapters, so code written for one does not run on the
other. Both use the same simulator and projection modules,
`PropertyDamage.Model.Simulator` and `PropertyDamage.Model.Projection`.

## How a run works

The diagram shows what the new engine does with one plan. A **plan** is
the list of steps the new engine draws, from your model, for one
execution against your system ([plan](#plan)). A **step** is one member
of the plan, and holds one command ([step](#step)).

```
  model ── draws steps ──> plan of commands
                               │
              ┌────────────────┴─────────────────┐
              v                                  v
  simulator: predicted events      adapter: sends the command
  (before anything runs)           to the system, returns real events
              │                                  │
              └──────────> comparison <──────────┘
                    (do the events match?)
                               │
                               v
               projection folds the real events
               into a state; its checks run
```

The diagram names these parts:

- The **model** lists the kinds of step a plan may hold
  ([model](#model)). You write it, with every part below except the
  comparison.
- Each step holds a **command**: a struct that the adapter sends to the
  system ([command](#command)).
- The **simulator** predicts the events of each command before anything
  runs ([simulator](#simulator)).
- The **adapter** sends each command to the **system under test**, the
  code you are testing, and returns the events it observed
  ([adapter](#adapter), [system under test](#system-under-test)). After
  first use, this page calls it "the system".
- After each command, the new engine compares the real events with the
  predicted events. A difference fails the run ([comparison](#comparison)).
- A **projection** folds events into a state, and its **checks** test
  that state ([projection](#projection), [check](#check)).

One call of `PropertyDamage.Next.run/1` is a **run** ([run](#run)). A
run builds and executes up to 100 plans, and stops at the first plan
that fails.

## 1. Create the project

You need Elixir 1.17 or later and git. In an empty directory, clone
PropertyDamage and create the project next to it:

```bash
git clone https://github.com/property-damage/property_damage.git
mix new wallet
cd wallet
```

The new engine lives in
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

The path names the directory of the clone, relative to `wallet`. If you
cloned PropertyDamage into a directory with another name, or elsewhere,
write that path instead. An absolute path, such as
`"/home/alice/src/property_damage"`, works too. Then fetch the dependencies:

```bash
mix deps.get
```

Delete `lib/wallet.ex` and `test/wallet_test.exs`. The test calls
`Wallet.hello/0`, which this project does not define. Every module this
page asks you to save goes under `lib/wallet/`, which Mix compiles with
the rest of `lib/`.

## 2. The wallet

The system under test is a wallet that keeps a balance. A real project
would test a system that runs elsewhere, over the network. Here the wallet is a process in
the same project, so that the page runs on its own. Save it as
`lib/wallet/service.ex`:

<!-- pd-example: lib/wallet/service.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Service do
  # A wallet that keeps a balance. Fault: it refuses a withdrawal of the
  # whole balance, because it tests `amount < balance` where `<=` is right.
  use Agent

  def start, do: Agent.start(fn -> 0 end)

  def stop(wallet), do: Agent.stop(wallet)

  def top_up(wallet, amount) do
    Agent.get_and_update(wallet, fn balance -> {balance + amount, balance + amount} end)
  end

  def withdraw(wallet, amount) do
    Agent.get_and_update(wallet, fn balance ->
      if amount < balance do
        {{:ok, balance - amount}, balance - amount}
      else
        {{:refused, balance}, balance}
      end
    end)
  end
end
```

The wallet answers each call with what happened. The model describes
those answers as **events**: one struct per thing the system reports.
Save the three events as `lib/wallet/events.ex`:

<!-- pd-example: lib/wallet/events.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.ToppedUp do
  # The wallet credited a top-up and reports its new balance.
  defstruct [:amount, :balance]
end

defmodule Wallet.Withdrawn do
  # The wallet paid out a withdrawal and reports its new balance.
  defstruct [:amount, :balance]
end

defmodule Wallet.Refused do
  # The wallet refused a withdrawal and reports its unchanged balance.
  defstruct [:amount, :balance]
end
```

## 3. The commands

A command is a struct that the adapter sends to the system. Its module,
the **command module**, also says how to draw the command's fields.
Save the two commands as `lib/wallet/commands.ex`:

<!-- pd-example: lib/wallet/commands.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.TopUp do
  # A top-up of 10 to 100.
  use PropertyDamage.Next.Command

  defstruct [:amount]

  def generator(_state, fields), do: Map.merge(%{amount: integer(10..100)}, fields)
end

defmodule Wallet.Withdraw do
  # A withdrawal of 1 up to the whole balance the model expects.
  use PropertyDamage.Next.Command

  defstruct [:amount]

  def generator(state, fields), do: Map.merge(%{amount: integer(1..state.expected)}, fields)
end
```

`use PropertyDamage.Next.Command` makes the module a command module and
imports the generators, such as `integer/1`. `generator/2` returns a map
from field name to a value or a generator. Each time a plan needs the
command, the new engine draws a value from each generator in the map and
builds the struct. `integer(10..100)` draws an integer from 10 to 100.

A value in the map can be any of these:

| In the map | What the new engine puts in the field |
|---|---|
| `integer(1..5)` | an integer from 1 to 5 |
| `member_of([:eur, :usd])` | one member of the list |
| `member_of(["alice", "bob"])` | one member of the list, here a string |
| `boolean()` | `false` or `true` |
| `string(:alphanumeric, min_length: 1)` | a value from that StreamData generator |
| `:eur`, `42`, `"note"` | the value as it is: nothing is drawn |

`use PropertyDamage.Next.Command` imports `integer/1`, `member_of/1` and
`boolean/0`. The shrink lowers their values toward the start of the range
or the list. It also imports every other generator of StreamData under its
own name, such as `string/2` and `list_of/1`. A generator built
with `StreamData` directly, such as `StreamData.constant(7)`, works too.

`generator/2` takes two arguments:

- `state` is the **predicted state**: the state of the model's
  projection after the predicted events of every earlier step
  ([predicted state](#predicted-state)). Section 6
  writes that projection; its state is a map with the key `:expected`,
  the balance the model expects. A withdrawal reads it, so it never
  draws more than the wallet should hold.
- `fields` holds values that the model fixes for this command, with the
  `fields:` rule of section 4. The model on this page fixes none, so
  `fields` is `%{}`. `Map.merge/2` lets a value from `fields` replace
  the drawn one when the model fixes it. `generator/2` builds its whole
  map before `Map.merge/2` runs, so a generator in the map is built even
  for a key that `fields` fixes, and `member_of([])` raises there
  (`member_of/1 needs at least one member to draw from, got: []`). Leave
  such a key out of the map when `fields` gives it, for example with
  `Map.has_key?/2`.

## 4. The model and its step specs

The model lists the kinds of step a plan may hold. Each kind is a
**step spec**: a command module with the rules for drawing it
([step spec](#step-spec)). Save the model as `lib/wallet/model.ex`:

<!-- pd-example: lib/wallet/model.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Model do
  # Two kinds of step: a top-up, drawn three times as often as a
  # withdrawal, and a withdrawal, drawn only when the wallet holds money.
  use PropertyDamage.Next.Model

  alias PropertyDamage.Next.StepSpec
  alias Wallet.{TopUp, Withdraw}

  def steps do
    StepSpec.normalize([
      {TopUp, weight: 3},
      {Withdraw, when: fn %{state: state} -> state.expected > 0 end}
    ])
  end

  def simulator, do: Wallet.Simulator
  def command_sequence_projection, do: Wallet.Balance
end
```

### `steps/0` returns step specs, not modules

`steps/0` returns a list of `%PropertyDamage.Next.StepSpec{}` structs.
`StepSpec.normalize/1` builds them from a list in which each member is a
command module, or a command module with a keyword list of rules:

```elixir
# Two step specs with the default rules.
StepSpec.normalize([TopUp, Withdraw])

# The same two, with a weight on the top-up and a when: on the withdrawal.
StepSpec.normalize([
  {TopUp, weight: 3},
  {Withdraw, when: fn %{state: state} -> state.expected > 0 end}
])
```

A plain list of modules, `def steps, do: [TopUp, Withdraw]`, is not a
list of step specs: the run raises `ArgumentError` when it loads the
model. Always pass the list through `StepSpec.normalize/1`.

The keyword list of a member takes these keys:

| Key | What it does | Default |
|---|---|---|
| `weight:` | how often the step spec is drawn, relative to the others | 1 |
| `when:` | a function that decides whether the step spec may be drawn | always |
| `fields:` | values that replace the drawn fields of the command | none |
| `assigns:` | values drawn for the adapter, beside the command ([assign](#assign)) | none |

This page uses `weight:` and `when:`. The [step spec](#step-spec) entry
in "Words" says where the other two are taught.

### Weights

A weight goes inside the member's tuple: `{TopUp, weight: 3}`. At each
step of a plan, the new engine picks one step spec among those that may
be drawn, at random, in proportion to their weights. `Withdraw` has the
default weight of 1. When both step specs may be drawn, a top-up comes
three times out of four and a withdrawal once out of four.

### `when:`

`when:` takes a function of one argument and returns true or false. The
new engine calls it before each step, and draws the step spec only when
the function returns true. `when:` is optional: a step spec without it
may be drawn at every step, so a command that is valid in every state,
such as `TopUp`, needs none. The argument is a **scope**, a
`PropertyDamage.Next.Scope` struct ([scope](#scope)). On this page you
read only its `state` field, the predicted state, by pattern:
`fn %{state: state} -> ... end`.

`Withdraw` asks for a balance above 0. Without that rule, a plan could
withdraw from an empty wallet, and the generator of `Wallet.Withdraw`
would have no amount from 1 up to the balance to draw.

### The rest of the model

`simulator/0` names the simulator and `command_sequence_projection/0`
names the projection that computes the predicted state. The next two
sections write both.

## 5. The simulator

The simulator predicts the events of each command from the predicted
state, before anything runs. Save it as `lib/wallet/simulator.ex`:

<!-- pd-example: lib/wallet/simulator.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Simulator do
  # Predicts the event of each command from the state the model expects.
  @behaviour PropertyDamage.Model.Simulator

  @impl true
  def simulate(%Wallet.TopUp{amount: amount}, state),
    do: [%Wallet.ToppedUp{amount: amount, balance: state.expected + amount}]

  def simulate(%Wallet.Withdraw{amount: amount}, state),
    do: [%Wallet.Withdrawn{amount: amount, balance: state.expected - amount}]
end
```

`simulate/2` receives a command and the predicted state, and returns a
list of events: the **predicted events** of that command. The events
the adapter returns from the system are the **real events**
([predicted events, real events](#predicted-events-and-real-events)).
A withdrawal never exceeds the expected balance, so the simulator
predicts a payout every time and never predicts `Wallet.Refused`.

A simulator may also choose its prediction from the predicted state. If
the model drew withdrawals larger than the balance too, the withdrawal
clause would predict a refusal for them:

```elixir
def simulate(%Wallet.Withdraw{amount: amount}, state) do
  if amount <= state.expected do
    [%Wallet.Withdrawn{amount: amount, balance: state.expected - amount}]
  else
    [%Wallet.Refused{amount: amount, balance: state.expected}]
  end
end
```

The simulator serves twice. While the new engine draws a plan, the
projection folds the predicted events, so each step reads the state the
earlier steps leave. While the plan runs, the new engine compares each
command's real events with its predicted events. This **comparison**
fails the run when the two differ ([comparison](#comparison)).

## 6. The projection and its check

A projection folds events into a state, and its checks test that state.
Save it as `lib/wallet/balance.ex`:

<!-- pd-example: lib/wallet/balance.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Balance do
  # The balance the model expects and the balance the wallet reported last.
  use PropertyDamage.Model.Projection

  @impl true
  def init, do: %{expected: 0, reported: 0}

  @impl true
  def apply(state, %Wallet.ToppedUp{amount: amount, balance: balance}),
    do: %{expected: state.expected + amount, reported: balance}

  def apply(state, %Wallet.Withdrawn{amount: amount, balance: balance}),
    do: %{expected: state.expected - amount, reported: balance}

  def apply(state, %Wallet.Refused{balance: balance}),
    do: %{state | reported: balance}

  @check every: Wallet.Withdraw
  def balance_matches(state, _command) do
    state.reported == state.expected or
      PropertyDamage.fail!(
        "the wallet reports #{state.reported}, the model expects #{state.expected}"
      )
  end
end
```

- `init/0` returns the state before the first event: an empty wallet.
  The state can be any term the model chooses: a map, a struct, a list.
  The generators, the `when:` functions and the checks read whatever
  `init/0` and `apply/2` build.
- `apply/2` folds one event into the state. `expected` follows the
  amounts; `reported` keeps the balance the last event reported.
- `@check every: Wallet.Withdraw` marks the function below it as a
  **check** that runs after each withdrawal ([check](#check)). Its first
  argument is the projection's state, and its second the command that
  triggered it: the command struct with its fields, such as
  `%Wallet.Withdraw{amount: 10}`. A
  check fails when it returns `false` or `nil`, or when it raises, as
  `PropertyDamage.fail!/1` does with its message.

After each command, the new engine works in this order:

1. It compares the command's real events with its predicted events. A
   difference fails the run here, and no check runs.
2. The projection folds every real event of the command.
3. The checks that the command triggers run, then the checks that each
   event triggers, in event order.

So `balance_matches` sees the state after the withdrawal's events: the
balance the wallet reported for that withdrawal.

`init/0` takes no argument, so a projection cannot receive configuration
from the run. The `:config` option of a run reaches only the adapter
(section 7). A value the model needs, such as a starting balance or a
limit, is a constant in the projection or the model, as the wallet's
starting balance of 0 is in `init/0`.

The model names this projection in `command_sequence_projection/0`, so
it serves twice too. While the new engine draws a plan, it folds the
predicted events, and its state is the predicted state that the
generators and the `when:` functions read. While the plan runs, it folds
the real events, and its checks run. Other forms of `@check`, such as
`every: N` or `at: :teardown`, are listed in
[The checks a run accepts](expansions.md#the-checks-a-run-accepts).

## 7. The adapter

The adapter sends each command to the system and returns the events it
observed. Save it as `lib/wallet/adapter.ex`:

<!-- pd-example: lib/wallet/adapter.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Adapter do
  # Starts a wallet for each plan and sends each command to it.
  @behaviour PropertyDamage.Next.Adapter

  @impl true
  def setup(_config, _runtime), do: Wallet.Service.start()

  @impl true
  def execute(%Wallet.TopUp{amount: amount}, _assigns, wallet) do
    balance = Wallet.Service.top_up(wallet, amount)
    {:ok, [%Wallet.ToppedUp{amount: amount, balance: balance}]}
  end

  def execute(%Wallet.Withdraw{amount: amount}, _assigns, wallet) do
    case Wallet.Service.withdraw(wallet, amount) do
      {:ok, balance} -> {:ok, [%Wallet.Withdrawn{amount: amount, balance: balance}]}
      {:refused, balance} -> {:ok, [%Wallet.Refused{amount: amount, balance: balance}]}
    end
  end

  @impl true
  def teardown(wallet), do: Wallet.Service.stop(wallet)
end
```

For each plan, the new engine calls the three functions in this order:

1. `setup/2` once, before the first command of the plan. It starts what
   the plan needs and returns `{:ok, context}` or `{:error, reason}`.
   Here the context is the pid of a fresh wallet, so each plan starts
   from a balance of 0.
2. `execute/3` once per command, with the command, its assigns and the
   context. It returns `{:ok, events}` with the real events, or
   `{:error, reason}`, which fails the run.
3. `teardown/1` once, after the last command, with the context. It
   stops what `setup/2` started.

The adapter reports a refusal as an event, `Wallet.Refused`, rather
than as `{:error, reason}`. A refusal is an answer of the system, so it
belongs in the events that the comparison and the projection see. An
answer such as "missing" or "not found" is an answer too: give it an
event of its own, which the simulator predicts from the predicted state,
as it would predict the refusal.

The first argument of `setup/2`, `config`, is the `:config` option of
the run (`%{}` by default). Only the adapter receives it: the model, the
simulator and the projection never see it (see section 6). The second is the **runtime**
([runtime](#runtime)). An adapter needs the runtime only when a step
spec sets assigns: values drawn for the adapter, which `execute/3`
receives as its second argument. An adapter that acts on an assign
acknowledges it from `execute/3` with
`PropertyDamage.Next.Runtime.ack(runtime, key)`, where `runtime` is the
value `setup/2` received and `key` is the assign's key. Such an adapter
keeps the runtime in its context. The steps on this page set no
assigns, so this adapter ignores the runtime and the assigns.
[Assigns](expansions.md#assigns) teaches both.

## 8. Run it

Create `run.exs` in the project directory:

<!-- pd-example: run.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
case PropertyDamage.Next.run(model: Wallet.Model, adapter: Wallet.Adapter, seed: 1) do
  {:ok, report} -> IO.puts("#{report.plans} plans passed")
  {:error, failure} -> IO.puts(PropertyDamage.Next.Failure.format(failure))
end
```

`PropertyDamage.Next.run/1` takes three options you must give:

- `model:` the model module;
- `adapter:` the adapter module;
- `seed:` an integer that fixes every random draw of the run
  ([seed](#seed)). The same seed builds the same plans, so a failure
  reproduces each time you run with it.

The run builds up to 100 plans of up to 20 steps each. The options
`:max_plans` and `:max_steps` change those numbers.

`run/1` returns one of two results:

- `{:ok, report}` when every plan passed. `report` is a
  `%PropertyDamage.Next.Report{}`, the **run report** ([run
  report](#run-report)). Its field `plans` counts the plans the run
  executed, and `PropertyDamage.Next.Report.format/1` prints the whole
  report as text.
- `{:error, failure}` for the first plan that failed. `failure` is a
  `%PropertyDamage.Next.Failure{}` ([failure](#failure)). Before it
  returns, the new engine shrinks the failing plan: it looks for a
  smaller plan that fails the same way ([shrink](#shrink-and-shrink-run)).
  `PropertyDamage.Next.Failure.format/1` prints the shrunk plan as
  text.

Run the script:

```bash
mix run run.exs
```

The run fails, and the script prints the failure. It lists the steps of
the shrunk plan by keys such as `{0, 9}`, whose second number is the
step's place in the plan, its slot. A shrunk plan keeps the slots of the
steps it kept, so its slots need not start at 1:

```text
Failed at step {0, 10} (Withdraw): {:events_differ, {0, 10}, [%Wallet.Withdrawn{amount: 10, balance: 0}], [%Wallet.Refused{amount: 10, balance: 10}]}
Either the system under test or the simulator is wrong; PropertyDamage cannot tell which.
Steps
  {0, 9} %Wallet.TopUp{amount: 10}
  {0, 10} %Wallet.Withdraw{amount: 10}
Shrink runs: 29
```

## 9. Read the failure

Read the printed failure line by line.

**The first line** says where the run failed and why.
`Failed at step {0, 10} (Withdraw)` names the failing step by its key,
`{0, 10}`, and its command module. A **step key** is
`{lane, slot}` ([slot and step key](#slot-and-step-key)). The lane is 0
because a plan on this page has one lane. The **slot** is the step's
place in the plan, counted from 1. After the colon comes the reason,
`{:events_differ, leaf_key, predicted, real}`:

- `{0, 10}` is the key of the **leaf**, the command that was sent
  ([leaf](#leaf)). A step without alternatives sends one command, so its
  leaf key is the step's own key.
- `[%Wallet.Withdrawn{amount: 10, balance: 0}]` are the predicted
  events: the simulator predicted a payout that leaves 0.
- `[%Wallet.Refused{amount: 10, balance: 10}]` are the real events: the
  wallet refused and kept 10.

**The second line** says that the comparison found the fault, and that
it cannot say which side is wrong. Either the wallet misbehaves or the
simulator predicts the wrong events. Here the wallet is wrong: a wallet
that holds 10 should pay out 10.

**`Steps`** lists the shrunk plan, one step per line, each with its key
and its command. The plan that failed first had more steps. The shrink
removed every step it could while the plan still failed the same way,
and lowered each amount as far as it could. Two steps remain: a top-up
of 10, the smallest top-up, then a withdrawal of the whole balance.
The steps kept their slots, 9 and 10, while the shrink removed the steps
before them.

**`Shrink runs: 29`** counts the plans the new engine executed while it
shrank the failing plan, each a **shrink run**.

### Which part caught the fault

The comparison caught it, not the check. The new engine compares a
command's real events with its predicted events before any check runs,
and every event of the wallet carries the balance. So any wrong balance
fails the comparison first, and `balance_matches` never sees it.

The check still states the rule of the wallet in one place, apart from
the simulator: the balance the wallet reports equals the balance the
model expects. A comparison only fails when the simulator predicts the
events that show a fault. A check tests the state, whatever the
simulator predicts.

A failure is a struct, so a script can read it as well as print it.
`failure.step` is the key `{0, 10}`, `failure.reason` is the
`{:events_differ, ...}` tuple, and `failure.journal` is the
**journal** of the shrunk plan: the record of every draw of the plan,
which replays it ([journal](#journal)).
[Failures and replay](next_failures_and_replay.md) covers every field
and every line `Failure.format/1` can print.

## 10. Fix the wallet and run again

In `lib/wallet/service.ex`, test `amount <= balance` so that the wallet
pays out the whole balance:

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

Leave `run.exs` as it is, and run it again:

```bash
mix run run.exs
```

Every plan passes now:

```text
100 plans passed
```

A passing run is evidence for the plans it drew, not proof. Another
seed draws other plans: change `seed: 1` to try them.

## 11. A value the system creates

Many systems create a value and hand it back, such as an id or an order
number. The model cannot know that value before the command runs, yet a
later command must name it. This section shows how a model without
alternatives handles such a value.

The wallet now gives each top-up a receipt with a number, which a
receipt book creates. A new command asks the book for the amount of a
receipt. The book has a fault of its own: it files each receipt under
the next number, not under the number it hands back. Save the book as
`lib/wallet/receipt_book.ex`:

<!-- pd-example: lib/wallet/receipt_book.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.ReceiptBook do
  # Numbers each top-up with a receipt and answers the amount of a receipt.
  # Fault: it files a receipt under the next number, not the one it returns.
  use Agent

  def start, do: Agent.start(fn -> %{} end)

  def stop(book), do: Agent.stop(book)

  def issue(book, amount) do
    Agent.get_and_update(book, fn receipts ->
      number = map_size(receipts) + 100
      {number, Map.put(receipts, number + 1, amount)}
    end)
  end

  def amount(book, number), do: Agent.get(book, &Map.get(&1, number))
end
```

The test of the receipts is a second model beside `Wallet.Model`, with
its own simulator, projection and adapter. It reuses `Wallet.TopUp` and
`Wallet.Simulator`, and leaves every file of sections 2 to 8 as it is.
Save it as `lib/wallet/receipts.ex`:

<!-- pd-example: lib/wallet/receipts.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Issued do
  # The receipt the wallet gave a top-up. The wallet creates the number.
  import PropertyDamage, only: [external: 0]

  defstruct [:amount, number: external()]
end

defmodule Wallet.ReceiptShown do
  # The amount the wallet shows for a receipt.
  defstruct [:number, :amount]
end

defmodule Wallet.ShowReceipt do
  # Asks for the amount of a receipt the wallet gave earlier.
  use PropertyDamage.Next.Command

  defstruct [:number]

  def generator(state, fields),
    do: Map.merge(%{number: member_of(Map.keys(state.receipts))}, fields)
end

defmodule Wallet.ReceiptSimulator do
  # A top-up predicts its credit and a receipt whose number the model
  # cannot know; showing a receipt predicts the amount it was given for.
  @behaviour PropertyDamage.Model.Simulator

  @impl true
  def simulate(%Wallet.TopUp{} = top_up, state),
    do: Wallet.Simulator.simulate(top_up, state) ++ [%Wallet.Issued{amount: top_up.amount}]

  def simulate(%Wallet.ShowReceipt{number: number}, state),
    do: [%Wallet.ReceiptShown{number: number, amount: Map.fetch!(state.receipts, number)}]
end

defmodule Wallet.Receipts do
  # The balance the model expects, and the amount of each receipt.
  use PropertyDamage.Model.Projection

  @impl true
  def init, do: %{expected: 0, receipts: %{}}

  @impl true
  def apply(state, %Wallet.ToppedUp{amount: amount}),
    do: %{state | expected: state.expected + amount}

  def apply(state, %Wallet.Issued{number: number, amount: amount}),
    do: %{state | receipts: Map.put(state.receipts, number, amount)}

  def apply(state, %Wallet.ReceiptShown{}), do: state
end

defmodule Wallet.ReceiptModel do
  # Top-ups, and a look at a receipt once the wallet has given one.
  use PropertyDamage.Next.Model

  alias PropertyDamage.Next.StepSpec
  alias Wallet.{ShowReceipt, TopUp}

  def steps do
    StepSpec.normalize([
      TopUp,
      {ShowReceipt, when: fn %{state: state} -> state.receipts != %{} end}
    ])
  end

  def simulator, do: Wallet.ReceiptSimulator
  def command_sequence_projection, do: Wallet.Receipts
end

defmodule Wallet.ReceiptAdapter do
  # Starts a wallet and a receipt book for each plan.
  @behaviour PropertyDamage.Next.Adapter

  @impl true
  def setup(_config, _runtime) do
    {:ok, wallet} = Wallet.Service.start()
    {:ok, book} = Wallet.ReceiptBook.start()
    {:ok, %{wallet: wallet, book: book}}
  end

  @impl true
  def execute(%Wallet.TopUp{amount: amount}, _assigns, context) do
    balance = Wallet.Service.top_up(context.wallet, amount)
    number = Wallet.ReceiptBook.issue(context.book, amount)

    {:ok,
     [
       %Wallet.ToppedUp{amount: amount, balance: balance},
       %Wallet.Issued{amount: amount, number: number}
     ]}
  end

  def execute(%Wallet.ShowReceipt{number: number}, _assigns, context) do
    amount = Wallet.ReceiptBook.amount(context.book, number)
    {:ok, [%Wallet.ReceiptShown{number: number, amount: amount}]}
  end

  @impl true
  def teardown(context) do
    Wallet.Service.stop(context.wallet)
    Wallet.ReceiptBook.stop(context.book)
  end
end
```

### How the receipt number travels

Follow one receipt number from the top-up that creates it to the
command that names it:

1. **The event marks the field.** `number: external()` in
   `Wallet.Issued` marks `number` as a value the system creates.
   `ReceiptSimulator` leaves the field out, so the predicted
   `Wallet.Issued` keeps that mark.
2. **The plan holds a placeholder.** While the new engine draws the
   plan, it replaces the mark with a **placeholder**, a
   `%PropertyDamage.Next.Placeholder{}` that stands for the real number
   of that one top-up ([placeholder](#placeholder)). The projection
   folds the placeholder like any other value, so `state.receipts` maps
   placeholders to amounts.
3. **A later command names it.** `member_of(Map.keys(state.receipts))`
   picks one of those placeholders, so a `ShowReceipt` always names a
   receipt that an earlier top-up created.
4. **The run learns the real value.** When the top-up runs, the adapter
   returns the real number, for example 100. The comparison accepts it
   in place of the placeholder and records it. If the system answered
   `nil` there, the run would fail at this top-up.
5. **The adapter receives the real value.** Before it sends the
   `ShowReceipt`, the new engine replaces the placeholder with 100. The
   adapter never receives a placeholder.
6. **Later comparisons use the real value.** Once the placeholder
   stands for 100, a predicted field that holds it equals only 100.

A model can store a placeholder, pass it on and compare it with another
placeholder: two placeholders are equal when they stand for the same
field of the same event. A model cannot read the number behind it, for example to test
`number > 100`, because the number does not exist until the command
runs.

### Run the receipts

Create `receipts.exs` in the project directory:

<!-- pd-example: receipts.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
case PropertyDamage.Next.run(model: Wallet.ReceiptModel, adapter: Wallet.ReceiptAdapter, seed: 1) do
  {:ok, report} -> IO.puts("#{report.plans} plans passed")
  {:error, failure} -> IO.puts(PropertyDamage.Next.Failure.format(failure))
end
```

```bash
mix run receipts.exs
```

The run fails at the book's fault:

```text
Failed at step {0, 4} (ShowReceipt): {:events_differ, {0, 4}, [%Wallet.ReceiptShown{number: %PropertyDamage.Next.Placeholder{step: {0, 3}, event_index: 1, path: [:number]}, amount: 10}], [%Wallet.ReceiptShown{number: 100, amount: nil}]}
Either the system under test or the simulator is wrong; PropertyDamage cannot tell which.
Steps
  {0, 3} %Wallet.TopUp{amount: 10}
  {0, 4} %Wallet.ShowReceipt{number: %PropertyDamage.Next.Placeholder{step: {0, 3}, event_index: 1, path: [:number]}}
Shrink runs: 8
```

The failure prints the placeholder, not the number it stands for. A
placeholder names where its real value comes from:

- `step: {0, 3}` is the step whose events hold the value: the top-up.
- `event_index: 1` is the event among that step's events, counted from
  0: the second event, `Wallet.Issued`.
- `path: [:number]` is the field of that event.

So the `ShowReceipt` at `{0, 4}` named the receipt of the top-up at
`{0, 3}`. The real events show the number the adapter sent, 100, and the
amount the book answered, `nil`: the book holds no receipt 100. The
simulator predicted 10, the amount of that top-up.

Fix the book so that it files each receipt under the number it hands
back. Replace `lib/wallet/receipt_book.ex` with:

<!-- pd-example: lib/wallet/receipt_book.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.ReceiptBook do
  # Numbers each top-up with a receipt and answers the amount of a receipt.
  use Agent

  def start, do: Agent.start(fn -> %{} end)

  def stop(book), do: Agent.stop(book)

  def issue(book, amount) do
    Agent.get_and_update(book, fn receipts ->
      number = map_size(receipts) + 100
      {number, Map.put(receipts, number, amount)}
    end)
  end

  def amount(book, number), do: Agent.get(book, &Map.get(&1, number))
end
```

```bash
mix run receipts.exs
```

```text
100 plans passed
```

[A value the system must create](expansions.md#a-value-the-system-must-create-external)
and [The comparison](expansions.md#the-comparison) give the full rules,
and [A value the system may leave
`nil`](expansions.md#a-value-the-system-may-leave-nil-maybe_external)
covers a value the system may leave `nil`.

## Words

Each term below has its own anchor, so every page of the new engine can
link to it.

### Today's engine

`PropertyDamage.run/1`, the released engine of PropertyDamage, with its
own guides.

### The new engine

`PropertyDamage.Next`, an engine that is not released yet. It lives
beside today's engine in the same library.

### System under test

The code you are testing, which the adapter talks to. After first use,
a page calls it "the system".

### Model

The module that `use`s `PropertyDamage.Next.Model` and lists step specs
in `steps/0`. It also names the simulator and the projection.

### Step spec

One member of the list `steps/0` returns, built by
`PropertyDamage.Next.StepSpec.normalize/1`: a command module with its
`weight:`, `when:`, `fields:` and `assigns:`. This page teaches
`weight:` and `when:`. The documentation of
`PropertyDamage.Next.StepSpec` describes `fields:`, and
[Assigns](expansions.md#assigns) teaches `assigns:`.

### Command

A struct that the adapter sends to the system. Its module, the
**command module**, uses `PropertyDamage.Next.Command` and defines the
struct and a `generator/2`.

### Drawn command

The command the new engine generates from a step spec to draw a step:
the step's drawn command.

### Plan

The list of steps the new engine draws for one execution against your
system.

### Step

One member of the plan, drawn from a step spec in your model's
`steps/0`. To draw a step, the new engine generates a command from the
step spec: the step's drawn command.

### Slot and step key

A slot is a step's place in the plan, counted from 1. The step key is
`{lane, slot}`; in a plan with one lane, the lane is 0.

### Leaf

A command the new engine sends to your system. A step without
alternatives is its own one leaf (its `step.leaves` field is `nil`). A step that picks a sequence has one
leaf per entry, or more when an entry has a sequence of its own.

### Run

One call of `PropertyDamage.Next.run/1`. It builds and executes up to
`:max_plans` plans (default 100).

### Seed

The integer that fixes every draw of a run. The same seed builds the
same plans.

### Predicted state

The state of the model's command-sequence projection after it folds the
predicted events of every earlier step. Generators and `when:` functions
read it.

### Simulator

The module that predicts the events of each command from the predicted
state. It implements `PropertyDamage.Model.Simulator`.

### Predicted events and real events

The predicted events are what the simulator predicts for a command. The
real events are what the adapter returned for it.

### Comparison

The check of real events against predicted events after every leaf. A
difference fails the run with `{:events_differ, leaf_key, predicted,
real}`.

### Projection

A module that folds events into a state. It uses
`PropertyDamage.Model.Projection`. The model's
`command_sequence_projection/0` folds predicted events while a plan is
drawn, which gives the predicted state, and real events while it runs.

### Check

A function of a projection marked with `@check`. It receives the
projection's state and fails the run when it returns `false` or `nil`,
or raises.

### Adapter

The module that sends commands to the system. It implements
`PropertyDamage.Next.Adapter`: `setup/2` once per plan, `execute/3` once
per leaf, `teardown/1` once at the end of the plan.

### Runtime

The second argument of the adapter's `setup/2`. The adapter keeps it
for `PropertyDamage.Next.Runtime.ack/2`, whose first argument it is.

### Failure

The `%PropertyDamage.Next.Failure{}` of a failing run, returned as
`{:error, failure}`. `PropertyDamage.Next.Failure.format/1` prints it.

### Shrink and shrink run

The shrink is the search for a smaller plan that fails the same way. A
shrink run is one plan executed during that search.

### Journal

The record of every draw of a plan. A journal can be saved, loaded and
replayed; `failure.journal` holds the shrunk plan's journal.

### Replay

`PropertyDamage.Next.replay/2`: execute a journal's plan once.

### Run report

The `%PropertyDamage.Next.Report{}` of a run and the text
`PropertyDamage.Next.Report.format/1` prints from it. A passing run
returns it as `{:ok, report}`; a failure carries it in its `report`
field.

### Alternative

One way a step may run. `parent()` is the alternative that sends the
drawn command as it is. A sequence is the alternative that sends a list
of commands instead.

### Sequence

The alternative that sends a list of commands instead of the drawn
command.

### Entry

One member of a sequence. An entry can have alternatives of its own.

### Scope

The one argument the new engine gives to every function in a step
spec's `when:`, `fields:` or `shared:`: a `PropertyDamage.Next.Scope`
struct. Its `state` field holds the predicted state (see
[The scope](expansions.md#the-scope)).

### Outcome

One list of events a command may lead to. The simulator predicts one
outcome per command, or lists several with `outcomes/1` (see
[Several correct answers](expansions.md#several-correct-answers-outcomes-1)).

### Lane

With `lanes: 2`, a plan has two lanes of `:lane_steps` steps each after
its prefix. The two lanes run interleaved. A lane step has the key
`{1, slot}` or `{2, slot}` (see [Two lanes](expansions.md#two-lanes)).

### Prefix

The steps of a plan with two lanes that run first, each to completion,
before the lanes. A prefix step keeps the key `{0, slot}`.

### Schedule

The order in which the leaves of the two lanes run, which the new
engine draws into the plan. Every leaf of a lane step is a point of the
schedule.

### Yield

An answer `{:yield, continuation}` from `execute/3`. It marks a place
inside one leaf where the other lane may run; the new engine calls
`continuation` later to finish the leaf.

### Assign

A value the new engine draws for your adapter rather than for the
command's struct, for example whether to retry a request. A step spec
sets assigns with `assigns:`. The adapter acknowledges each assign it
acts on with `PropertyDamage.Next.Runtime.ack/2`.

### Placeholder

A `PropertyDamage.Next.Placeholder`: what a value the system creates, a
field marked with `PropertyDamage.external()`, holds while the new
engine draws the plan. When the leaf runs, the new engine replaces it
with the value the system returned. It prints as
`%PropertyDamage.Next.Placeholder{step: step_key, event_index: i, path:
fields}`: the step whose events hold the real value, the event's place
among them counted from 0, and the field.

## Where next

- [Failures and replay](next_failures_and_replay.md): every section of
  a printed failure, and how to save, load and replay its journal.
- [Run report](next_run_report.md): what a passing run exercised.
- [Running in ExUnit](next_exunit.md): the run inside `mix test`.
- [Steps with alternatives](expansions.md): steps that run in more than
  one way, outcomes and two lanes, on the same wallet.
