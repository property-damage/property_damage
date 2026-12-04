# Failures and replay

This page is for a user of the [new engine](next_getting_started.md#the-new-engine) whose
[run](next_getting_started.md#run) failed. It reads the text that
`PropertyDamage.Next.Failure.format/1` prints for a
[failure](next_getting_started.md#failure), line by line, names every field of the failure
struct, and shows how to keep the failing [plan](next_getting_started.md#plan) and run it
again. After it, you can read any text `Failure.format/1` prints, save
the failing plan's [journal](next_getting_started.md#journal) to a file,
[replay](next_getting_started.md#replay) it, rebuild its plan without running it, and tell
what to do when the [model](next_getting_started.md#model) has changed since you saved the
journal.

The page reuses the wallet project of
[Getting started with the new engine](next_getting_started.md), with the files that sections
2 to 8 of that page save.

## Words this page uses

Each term links to its entry in the getting-started page's "Words".

- [Plan](next_getting_started.md#plan): the list of steps drawn for one execution. To
  **draw** is to choose at random, from the seed, a step spec for a slot
  and the fields of its command, the [drawn command](next_getting_started.md#drawn-command).
- [Step](next_getting_started.md#step): one member of a plan. Its [slot](next_getting_started.md#slot-and-step-key)
  is its place in the plan, counted from 1. Its step key is
  `{lane, slot}`; a plan with one lane uses lane 0.
- [Step spec](next_getting_started.md#step-spec): one kind of step the model lists in
  `steps/0`, built from a [command module](next_getting_started.md#command) and rules such as
  `weight:` and `when:`.
- [Leaf](next_getting_started.md#leaf): one command the new engine sends. A step without
  [alternatives](next_getting_started.md#alternative) is one leaf; a step with alternatives
  can send several.
- [Simulator](next_getting_started.md#simulator), [predicted state](next_getting_started.md#predicted-state),
  [predicted and real events](next_getting_started.md#predicted-events-and-real-events),
  [comparison](next_getting_started.md#comparison): the simulator predicts each command's
  events from the predicted state; the comparison fails the run when the
  real events differ.
- [Projection](next_getting_started.md#projection), [check](next_getting_started.md#check),
  [adapter](next_getting_started.md#adapter), [runtime](next_getting_started.md#runtime).
- [Shrink and shrink run](next_getting_started.md#shrink-and-shrink-run): the search for a
  smaller plan that fails the same way, and one plan it executes.
- [Journal](next_getting_started.md#journal), [replay](next_getting_started.md#replay): the record of every draw
  of a plan, and one execution of a journal's plan.
- A plan is **built again** from its journal when the shrink tries a
  smaller plan, or when a leaf's real events match an outcome the model
  did not assume. The new engine keeps each recorded draw that still
  fits and draws again where it does not.
- [Assign](next_getting_started.md#assign), [outcome](next_getting_started.md#outcome), [lane](next_getting_started.md#lane).

## Before you start

The failures on this page need the wallet's fault. If you fixed the wallet
in section 10 of the getting-started page, put the fault back: in
`lib/wallet/service.ex`, test `amount < balance` again where the fix tests
`amount <= balance`.

<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/service.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/events.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/commands.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/model.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/simulator.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/balance.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/adapter.ex -->

Most examples on this page are scripts: `.exs` files in the project
directory, run with `mix run`. A module that a script defines exists only
while the script runs. Two examples are project files instead,
`lib/wallet/typo_model.ex` and `lib/wallet/peek.ex`; keep them, since the
[Run report](next_run_report.md) page uses them. Save each file before
you run the script that follows it. The first script runs the wallet
model and prints the failure. Save it as `failure.exs`:

<!-- pd-example: failure.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
{:error, failure} = PropertyDamage.Next.run(model: Wallet.Model, adapter: Wallet.Adapter, seed: 1)

IO.puts(PropertyDamage.Next.Failure.format(failure))
```

```bash
mix run failure.exs
```

```text
Failed at step {0, 10} (Withdraw): {:events_differ, {0, 10}, [%Wallet.Withdrawn{amount: 10, balance: 0}], [%Wallet.Refused{amount: 10, balance: 10}]}
Either the system under test or the simulator is wrong; PropertyDamage cannot tell which.
Steps
  {0, 9} %Wallet.TopUp{amount: 10}
  {0, 10} %Wallet.Withdraw{amount: 10}
Shrink runs: 29
```

## The parts of a printed failure

A **printed failure** is the text `Failure.format/1` returns for a
[failure](next_getting_started.md#failure). It has up to six parts, in
this order. Section n of this page explains part n, and section 5 also
explains part 6. The wallet's failure above prints parts 1, 2, 4 and 5:

```
part  starts with                      printed for
1     Failed at ...: <reason>          every failure
2     Either the system under test ... a difference of events
3     Commands of the two lanes ...    a failure inside two lanes
4     Steps                            every failure with a plan
5     Shrink runs: N                   every failure with a plan
6     Shrinking stopped ...            a shrink stopped early by a limit
```

A failure that no plan caused prints part 1 alone
([No plan to blame](#no-plan-to-blame)). Some parts need two lanes or
steps with alternatives, which the wallet does not have; those sections
link to [Steps with alternatives](expansions.md), which prints them on
real output.

## 1. The first line

The first line says where the run failed and why: a place, a colon, and
the **reason**. For every reason except a raise, the line prints
`failure.reason` as `inspect/1` shows it, so a script can match on the
same term.

The place takes one of six forms:

| First line starts with | When |
|---|---|
| `Failed at step <step> (<Command>): ` | the step's own command failed |
| `Failed at leaf <leaf> of step <step> (<Command>): ` | one command of a step with alternatives failed, not the step's own |
| `Failed at startup, before the first step: ` | a startup check failed: a check that runs before the first step ([At startup and at teardown](#at-startup-and-at-teardown)) |
| `Failed at teardown, after the last step: ` | a teardown check failed: a check that runs after the last step (same section) |
| `Failed at step nil: ` | the adapter's `setup/2` failed, before any step |
| `Failed: ` | the run failed after every plan passed, with no plan to blame |

`<step>` is a step key. `<leaf>` is a leaf key: `{step_key, n}` for the
command at place `n`, counted from 0, among the commands of a step with
alternatives. `<Command>` is the last part of the module name of the command that failed: the leaf's command, not the step's drawn command. The wallet run above prints the
first form. The second form needs a step with
[alternatives](next_getting_started.md#alternative), which sends several
commands:
[Which command failed, and in what order](expansions.md#which-command-failed-and-in-what-order)
shows it on real output, `Failed at leaf {{1, 1}, 1} of step {1, 1}
(Capture)`.

The reason takes one of these forms:

| Reason | Printed as | Cause |
|---|---|---|
| `{:events_differ, leaf_key, predicted, real}` | the term | the [comparison](next_getting_started.md#comparison) found a difference |
| `{:check, name, message}` | the term | a [check](next_getting_started.md#check) failed |
| `{:adapter_error, term}` | the term | `setup/2` or `execute/3` returned `{:error, term}` |
| `{:raise, exception}` | `raised <Module>: <message>` | your code raised, threw or exited |
| `{:never_drawn, rows}` | the term | a step spec was never drawn, and the option `never_drawn: :fail` was given ([No plan to blame](#no-plan-to-blame)); `rows` holds one map per such step spec |
| `{:unacknowledged_assigns, rows}` | the term | a step set an assign that the adapter never acknowledged ([No plan to blame](#no-plan-to-blame)); `rows` holds one map per such assign |

For a raise, the line shows the exception's module and message, and
`failure.reason` holds the whole exception struct.

### At startup and at teardown

A **startup check** is a check marked `@check at: :startup`. It runs once
per plan, after the adapter's `setup/2` and before the first step, on the
projection's state from `init/0`. A **teardown check** is marked
`@check at: :teardown`. It runs once per plan, after the last step, and
only when every step passed. Each receives two arguments: the
projection's state, and the atom `:startup` or `:teardown`.

Without events, a startup check can only test what the model sets in
`init/0`. The next projection sets a withdrawal limit of 0 by mistake,
and its startup check catches it. A model may name extra projections,
run for their checks, in `check_projections/0`. Save the script as
`startup.exs`:

<!-- pd-example: startup.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Limit do
  # The most a withdrawal may take. The limit of 0 is the mistake.
  use PropertyDamage.Model.Projection

  @impl true
  def init, do: %{limit: 0}

  @impl true
  def apply(state, _event), do: state

  @check at: :startup
  def limit_is_set(state, :startup) do
    state.limit > 0 or PropertyDamage.fail!("the withdrawal limit is #{state.limit}")
  end
end

defmodule Wallet.LimitModel do
  # The wallet's steps, with Wallet.Limit as a check projection.
  use PropertyDamage.Next.Model

  def steps, do: Wallet.Model.steps()
  def simulator, do: Wallet.Simulator
  def command_sequence_projection, do: Wallet.Balance
  def check_projections, do: [Wallet.Limit]
end

{:error, failure} =
  PropertyDamage.Next.run(model: Wallet.LimitModel, adapter: Wallet.Adapter, seed: 1)

IO.puts(PropertyDamage.Next.Failure.format(failure))
```

```bash
mix run startup.exs
```

```text
Failed at startup, before the first step: {:check, :limit_is_set, "the withdrawal limit is 0"}
Steps
Shrink runs: 3
```

The reason is `{:check, name, message}`: the check's function name and
the message of `PropertyDamage.fail!/1`. No step caused the failure, so
the shrink removed every step and `Steps` lists none. No command was
sent, and `failure.step` and `failure.leaf` both hold the place,
`:startup`.

A teardown check prints `Failed at teardown, after the last step: ` and
the reason, and `failure.step` is `:teardown`.
[The checks a run accepts](expansions.md#the-checks-a-run-accepts) shows
one on real output, a check that expects an empty wallet at the end.

### At setup, and a raise

The next script runs the wallet model with two adapters that have a
mistake each. `Wallet.ClosedAdapter` cannot start a wallet.
`Wallet.TopUpAdapter` has no `execute/3` clause for a withdrawal.
(`Wallet.ClosedAdapter` also has no `teardown/1`. That is not a mistake:
the callback is optional.) Save the script as `adapters.exs`:

<!-- pd-example: adapters.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.ClosedAdapter do
  # Cannot start a wallet.
  @behaviour PropertyDamage.Next.Adapter

  @impl true
  def setup(_config, _runtime), do: {:error, :no_wallet}

  @impl true
  def execute(_command, _assigns, _wallet), do: {:ok, []}
end

defmodule Wallet.TopUpAdapter do
  # Sends top-ups, and has no clause for a withdrawal.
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

for adapter <- [Wallet.ClosedAdapter, Wallet.TopUpAdapter] do
  {:error, failure} = PropertyDamage.Next.run(model: Wallet.Model, adapter: adapter, seed: 1)
  IO.puts(PropertyDamage.Next.Failure.format(failure))
end
```

```bash
mix run adapters.exs
```

```text
Failed at step nil: {:adapter_error, :no_wallet}
Steps
Shrink runs: 3

Failed at step {0, 6} (Withdraw): raised FunctionClauseError: no function clause matching in Wallet.TopUpAdapter.execute/3
Steps
  {0, 5} %Wallet.TopUp{amount: 10}
  {0, 6} %Wallet.Withdraw{amount: 1}
Shrink runs: 9
```

- A failing `setup/2` has no step, so the first line prints `step nil`,
  and `failure.step` and `failure.leaf` are `nil`. The reason holds the
  term of `{:error, term}`.
- A raise in the adapter fails the step whose command it was sending.
  `failure.reason` is `{:raise, %FunctionClauseError{...}}`. A throw or an
  exit becomes `{:raise, %ErlangError{original: {:throw, value}}}` or
  `{:raise, %ErlangError{original: {:exit, reason}}}`.

A mistake in the adapter fails the run, and the run shrinks it, as it
would a fault of the system. The first line tells them apart. Here it names the adapter's own
function, `Wallet.TopUpAdapter.execute/3`, so the adapter is wrong. A
fault of the system shows as a difference of events or a failed check
instead.

### No plan to blame

A run can fail after every plan passed. Then the failure has no plan, and
the printed failure is the first line alone, `Failed: ` and the reason.
Two cases do this:

- The run never drew some step spec, and you gave `run/1` the option
  `never_drawn: :fail`, which asks the run to fail for that. The reason
  is `{:never_drawn, rows}`.
- A step spec set an assign that the adapter never acknowledged. The
  reason is `{:unacknowledged_assigns, rows}`; [Run report](next_run_report.md#assigns)
  shows it.

The next model tests `state.expected < 0` in the `when:` of its
withdrawal, where `state.expected > 0` is meant, so it never draws a
withdrawal. Save it as `lib/wallet/typo_model.ex`:

<!-- pd-example: lib/wallet/typo_model.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.TypoModel do
  # Wallet.Model with `<` where the withdrawal's `when:` means `>`.
  use PropertyDamage.Next.Model

  alias PropertyDamage.Next.StepSpec
  alias Wallet.{TopUp, Withdraw}

  def steps do
    StepSpec.normalize([
      {TopUp, weight: 3},
      {Withdraw, when: fn %{state: state} -> state.expected < 0 end}
    ])
  end

  def simulator, do: Wallet.Simulator
  def command_sequence_projection, do: Wallet.Balance
end
```

Save the script as `never_drawn.exs`:

<!-- pd-example: never_drawn.exs -->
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
```

```bash
mix run never_drawn.exs
```

```text
Failed: {:never_drawn, [%{command: Wallet.Withdraw, reason: :never_eligible, spec: 2}]}
```

Each row holds three keys:

- `command`: the command module of the step spec;
- `spec`: the step spec's position in the list `steps/0` returns,
  counted from 1;
- `reason`: `:never_eligible` when its `when:` returned false at every
  slot, or `:never_chosen` when its `when:` held at some slot but the
  draw never picked it.

Without a withdrawal, the run never meets the wallet's fault, so every
plan passed. In such a failure, `plan`, `journal`, `step`, `leaf`,
`seed`, `plan_number`, `original`, `sent_assigns` and `orders` are `nil`, and `failure.report` holds the
counts of the run ([Run report](next_run_report.md)).

## 2. The difference lines

A reason `{:events_differ, ...}` adds the line "Either the system under
test or the simulator is wrong; PropertyDamage cannot tell which." This
section shows, on real output, the lines that can follow it about
assigns and about listed outcomes. Two more lines, about lane commands
that overlapped, are in [The lane lines](#3-the-lane-lines).

### The assigns the leaf received

An [assign](next_getting_started.md#assign) is a value the new engine
draws for your adapter rather than for the command's struct. When the
leaf that failed received assigns, the printed failure lists them, since
data that reaches the system only as an assign may explain its answer.

The next model draws one assign for each withdrawal, `peek`: whether the
client reads the balance before it withdraws. `boolean()` draws `false`
or `true`. A model is not a command module, so it imports `boolean/0`
from `PropertyDamage.Next.Gen`, where the generators live. The
adapter reads the balance when `peek` is true, and acknowledges the
assign with `PropertyDamage.Next.Runtime.ack/2`, which takes the
runtime and the assign's key ([Assigns](expansions.md#assigns) teaches
both). Save it as `lib/wallet/peek.ex`:

<!-- pd-example: lib/wallet/peek.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.PeekModel do
  # Wallet.Model; a withdrawal also draws whether the client reads the
  # balance before it withdraws.
  use PropertyDamage.Next.Model

  import PropertyDamage.Next.Gen, only: [boolean: 0]

  alias PropertyDamage.Next.StepSpec
  alias Wallet.{TopUp, Withdraw}

  def steps do
    StepSpec.normalize([
      {TopUp, weight: 3},
      {Withdraw, when: fn %{state: state} -> state.expected > 0 end, assigns: %{peek: boolean()}}
    ])
  end

  def simulator, do: Wallet.Simulator
  def command_sequence_projection, do: Wallet.Balance
end

defmodule Wallet.PeekAdapter do
  # Wallet.Adapter, which also reads the balance before a withdrawal whose
  # assign `peek` is true.
  @behaviour PropertyDamage.Next.Adapter

  alias PropertyDamage.Next.Runtime

  @impl true
  def setup(config, runtime) do
    {:ok, wallet} = Wallet.Adapter.setup(config, runtime)
    {:ok, %{wallet: wallet, runtime: runtime}}
  end

  @impl true
  def execute(command, %{peek: true} = assigns, context) do
    Runtime.ack(context.runtime, :peek)
    _balance = Agent.get(context.wallet, & &1)
    Wallet.Adapter.execute(command, assigns, context.wallet)
  end

  def execute(command, assigns, context),
    do: Wallet.Adapter.execute(command, assigns, context.wallet)

  @impl true
  def teardown(context), do: Wallet.Adapter.teardown(context.wallet)
end
```

The adapter acknowledges `peek` only when it is true: a `false` or `nil`
assign counts as not set. Save the script as `peek.exs`:

<!-- pd-example: peek.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
{:error, failure} =
  PropertyDamage.Next.run(model: Wallet.PeekModel, adapter: Wallet.PeekAdapter, seed: 1)

IO.puts(PropertyDamage.Next.Failure.format(failure))
```

```bash
mix run peek.exs
```

```text
Failed at step {0, 10} (Withdraw): {:events_differ, {0, 10}, [%Wallet.Withdrawn{amount: 10, balance: 0}], [%Wallet.Refused{amount: 10, balance: 10}]}
Either the system under test or the simulator is wrong; PropertyDamage cannot tell which.
PropertyDamage sent the leaf these assigns:
  peek: false
If a correct system hides this data, the system is wrong; if not, the data belongs in the command.
Steps
  {0, 9} %Wallet.TopUp{amount: 10}
  {0, 10} %Wallet.Withdraw{amount: 10}
Shrink runs: 30
```

The lines after "Either" list each assign the failing leaf received, with
the value the adapter got, then a rule to judge them by. Here the
withdrawal received `peek: false`. Whether the client read the balance
first must not change what a wallet pays out, so a correct wallet hides
that data, and the wallet is wrong.

The printed rule's second half, "if not, the data belongs in the
command", covers a system that may depend on the assign. The simulator
receives the command and the predicted state, never the assigns. So if a correct
system did answer differently by an assign, the simulator could not
predict that answer. Move such data into the command's fields, where the
simulator sees it.

Only the failing leaf's assigns print. `failure.plan` holds the assigns
of every step, each as drawn, such as `true`, not a generator: the
`assigns` of a step without alternatives, and the `assigns` of each of
the `leaves` of a step with alternatives (`PropertyDamage.Next.Step`).

`failure.sent_assigns` holds the same map, whenever the failing leaf was
sent and then failed: by a difference of events or by a failed check. It
is `%{}` when that leaf received no assigns, and `nil` for any other
failure.

### Listed outcomes that do not match

An [outcome](next_getting_started.md#outcome) is one list of events a
command may lead to. A simulator can list several with
`PropertyDamage.Next.outcomes/1`, when the system may answer a command
in more than one correct way
([Several correct answers](expansions.md#several-correct-answers-outcomes-1)).
The new engine builds the whole plan before it sends anything. Each
step is drawn from the predicted state that the earlier steps' predicted
events leave. To have those events before anything runs, the new engine
must pick one listed outcome per leaf: the first one, unless the journal
records another. When the real events match another listed outcome, the
run takes that one and goes on. When they match none of them, the
printed failure says so.

The next simulator says that the wallet may pay out a withdrawal or hold
it for review. The faulty wallet refuses instead, which is neither. Save
the script as `held.exs`:

<!-- pd-example: held.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Held do
  # The wallet holds a withdrawal for review.
  defstruct [:amount]
end

defmodule Wallet.HoldingSimulator do
  # A withdrawal is paid out or held; a top-up is predicted as before.
  @behaviour PropertyDamage.Model.Simulator

  import PropertyDamage.Next, only: [outcomes: 1]

  @impl true
  def simulate(%Wallet.Withdraw{amount: amount} = withdraw, state),
    do: outcomes([Wallet.Simulator.simulate(withdraw, state), [%Wallet.Held{amount: amount}]])

  def simulate(command, state), do: Wallet.Simulator.simulate(command, state)
end

defmodule Wallet.HoldingModel do
  # The wallet's steps and projection, with the listing simulator.
  use PropertyDamage.Next.Model

  def steps, do: Wallet.Model.steps()
  def simulator, do: Wallet.HoldingSimulator
  def command_sequence_projection, do: Wallet.Balance
end

{:error, failure} =
  PropertyDamage.Next.run(model: Wallet.HoldingModel, adapter: Wallet.Adapter, seed: 1)

IO.puts(PropertyDamage.Next.Failure.format(failure))
```

```bash
mix run held.exs
```

```text
Failed at step {0, 10} (Withdraw): {:events_differ, {0, 10}, [%Wallet.Withdrawn{amount: 10, balance: 0}], [%Wallet.Refused{amount: 10, balance: 10}]}
Either the system under test or the simulator is wrong; PropertyDamage cannot tell which.
The simulator listed 2 outcomes for this leaf and the real events match none of them; the predicted events above are the outcome PropertyDamage assumed.
Steps
  {0, 9} %Wallet.TopUp{amount: 10}
  {0, 10} %Wallet.Withdraw{amount: 10}
Shrink runs: 29
```

The new engine assumed the first listed outcome, the payout, so the
predicted events in the first line are the payout. The new line, below
"Either", says that the real refusal matches neither the payout nor the
hold.

## 3. The lane lines

With the option `lanes: 2`, a plan runs a [prefix](next_getting_started.md#prefix)
of steps first, then two [lanes](next_getting_started.md#lane) of steps.
The new engine sends one command at a time, taking the lanes' commands
in turns, in an order the plan draws, its
[schedule](next_getting_started.md#schedule). The engine's printed text
calls the lanes "the two sequences of commands PropertyDamage runs in
parallel"; read "in parallel" as this interleaving.

The wallet model has one lane, so it never prints these lines, and this
page cannot show them on the wallet. The bank models of
[Steps with alternatives](expansions.md) print them on real output; the
excerpts below are copied from there.

**The block of lane commands.** It lists each command of both lanes in
the order sent, up to the failing command, which ends with
`<- failed here`. `Steps` lists lane 1's steps and then lane 2's, so the
block is where you see how the lanes interleaved. From
[Which command failed, and in what order](expansions.md#which-command-failed-and-in-what-order):

```
Commands of the two lanes (the two sequences of commands PropertyDamage runs in parallel), in the order PropertyDamage sent them:
  lane 1 {{1, 1}, 0} Authorize
  lane 2 {2, 2} Release
  lane 1 {{1, 1}, 1} Capture  <- failed here
```

**The orders lines.** Two commands **overlap** when one starts before
the other finishes. The new engine then cannot know which took effect
first, so it tries each **order**: each sequence of the lane commands
that keeps each lane's own order. If no order explains the real events,
two lines follow "Either": how many orders it tried, and the keys of the
order the predicted events come from. The block then also gets a line
under its header saying the commands overlapped. From
[Overlapping leaves](expansions.md#overlapping-leaves), shortened:

```
Commands of the two lanes, ... ran at the same time: ... So PropertyDamage tried each order in which they could have taken effect, 2 orders at this command, and none of them explains the real events the system returned. ...
  {1, 1}, {2, 1}
```

`failure.orders` holds the same two facts as
`%{count: count, order: keys}`. It is `nil` for every other failure.

## 4. Steps

`Steps` lists the final plan: one line per step, with its key and its
drawn command. A step with alternatives sends several commands, its
[leaves](next_getting_started.md#leaf), and lists them below its own line, indented further, in the order
they ran, each with its leaf key and its command. The wallet's steps have
no alternatives, so each is one leaf and has no line below it. A step
with alternatives that picked `parent()` sends its own command as its one
leaf, and still lists that leaf below its line, under the step's key.
[Which command failed, and in what order](expansions.md#which-command-failed-and-in-what-order)
shows a step with two leaves under `Steps`:

```
  {1, 1} %Bank.Pay{amount: 1}
    {{1, 1}, 0} %Bank.Authorize{amount: 1}
    {{1, 1}, 1} %Bank.Capture{amount: 1}
```

A command prints as the new engine drew it. A value the system creates
prints as its [placeholder](next_getting_started.md#placeholder), not as
the real value the adapter received.

## 5. Shrink runs, and the two stop lines

A **stop line** is the last line of a printed failure when a limit
stopped the shrink early. `Shrink runs: N` counts the plans the new engine executed while it
shrank the failing plan, each a
[shrink run](next_getting_started.md#shrink-and-shrink-run). It is 0 when
nothing was shrunk.

The shrink stops on its own when it finds no smaller plan to try, and it
always stops: within one shrink it never keeps the same plan twice. Two
options of `PropertyDamage.Next.run/1` stop it sooner:

- `max_shrink_runs`: the most shrink runs, the number `Shrink runs: N`
  prints. The default is 500.
- `max_shrink_time`: the most milliseconds the shrink may take. The
  default is `nil`, no limit.

When a limit stops the shrink, the printed failure ends with a line that
names the option. Save the next script as `budget.exs`. Its second run
uses an adapter that waits 10 milliseconds before each command, like a
system over a network:

<!-- pd-example: budget.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.SlowAdapter do
  # Wallet.Adapter, with 10 ms of latency on each command.
  @behaviour PropertyDamage.Next.Adapter

  @impl true
  def setup(config, runtime), do: Wallet.Adapter.setup(config, runtime)

  @impl true
  def execute(command, assigns, wallet) do
    Process.sleep(10)
    Wallet.Adapter.execute(command, assigns, wallet)
  end

  @impl true
  def teardown(wallet), do: Wallet.Adapter.teardown(wallet)
end

{:error, capped} =
  PropertyDamage.Next.run(
    model: Wallet.Model,
    adapter: Wallet.Adapter,
    seed: 1,
    max_shrink_runs: 5
  )

IO.puts(PropertyDamage.Next.Failure.format(capped))

{:error, timed} =
  PropertyDamage.Next.run(
    model: Wallet.Model,
    adapter: Wallet.SlowAdapter,
    seed: 1,
    max_shrink_time: 100
  )

timed
|> PropertyDamage.Next.Failure.format()
|> String.split("\n", trim: true)
|> List.last()
|> IO.puts()
```

```bash
mix run budget.exs
```

The number of milliseconds in the last line varies from machine to
machine:

```text
Failed at step {0, 10} (Withdraw): {:events_differ, {0, 10}, [%Wallet.Withdrawn{amount: 80, balance: 0}], [%Wallet.Refused{amount: 80, balance: 80}]}
Either the system under test or the simulator is wrong; PropertyDamage cannot tell which.
Steps
  {0, 9} %Wallet.TopUp{amount: 80}
  {0, 10} %Wallet.Withdraw{amount: 80}
Shrink runs: 5
Shrinking stopped at 5 runs (max_shrink_runs). The plan may shrink further.

Shrinking stopped after 121 ms (max_shrink_time). The plan may shrink further; raise max_shrink_time or remove it.
```

With five shrink runs, the shrink removed the other steps but had not yet
lowered the amounts: the same failure with no limit keeps a top-up of 10.
`failure.shrink_ended` says why the shrink stopped: `:cap` for
`max_shrink_runs`, `:time` for `max_shrink_time` (`:cap` when both ran
out at the same moment), `:done` when it found no smaller plan to try, and
`nil` when nothing was shrunk.

The **shrink budget** is the limit `max_shrink_runs` sets. Its default of
500 comes from a measurement of 340 shrinks over 17 models, which
[The shrink budget](expansions.md#the-shrink-budget) reports: every one of
them ended on its own before 500 runs. A model whose steps have
alternatives can need several hundred runs, because each of its steps
can send commands that themselves have alternatives, and the shrink
spends a run on each one it tries. That section also gives the cost of
a shrink against a slow system, and how a time limit stops the shrink. With a time limit, two runs of one
seed can keep different plans, since where the clock stops the shrink
depends on the machine.

## 6. The fields of a failure

A failure is a struct, so a script can read what the printed failure
shows, and more. Two of its fields hold structs of their own:

- `failure.plan` is a `%PropertyDamage.Next.Plan{}`. `plan.steps` lists
  its steps, each a struct whose `key` is the step key and whose
  `command` is the drawn command. `plan.predicted` maps each leaf key to
  the predicted events of that leaf.
- `failure.journal` is a `%PropertyDamage.Next.Journal{}`, which
  [The journal](#7-the-journal) describes.

Save the next script as `fields.exs`:

<!-- pd-example: fields.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
{:error, failure} = PropertyDamage.Next.run(model: Wallet.Model, adapter: Wallet.Adapter, seed: 1)

IO.inspect(failure.plan_number, label: "plan_number")
IO.inspect(failure.seed, label: "seed")
IO.inspect(failure.step, label: "step")
IO.inspect(failure.leaf, label: "leaf")
IO.inspect(failure.reason, label: "reason")
IO.inspect(Enum.map(failure.plan.steps, & &1.command), label: "plan")
IO.inspect(failure.sent_assigns, label: "sent_assigns")
IO.inspect(failure.orders, label: "orders")
IO.inspect(failure.withdrawn, label: "withdrawn")
IO.inspect(failure.kept, label: "kept")
IO.inspect(failure.shrink_runs, label: "shrink_runs")
IO.inspect(failure.shrink_dropped, label: "shrink_dropped")
IO.inspect(failure.shrink_ended, label: "shrink_ended")
IO.inspect(is_integer(failure.shrink_time), label: "shrink_time is an integer")
IO.inspect(length(failure.original.plan.steps), label: "steps of the original plan")
IO.inspect(failure.report.plans, label: "report.plans")
```

```bash
mix run fields.exs
```

```text
plan_number: 1
seed: 1
step: {0, 10}
leaf: {0, 10}
reason: {:events_differ, {0, 10}, [%Wallet.Withdrawn{amount: 10, balance: 0}],
 [%Wallet.Refused{amount: 10, balance: 10}]}
plan: [%Wallet.TopUp{amount: 10}, %Wallet.Withdraw{amount: 10}]
sent_assigns: %{}
orders: nil
withdrawn: []
kept: []
shrink_runs: 29
shrink_dropped: 0
shrink_ended: :done
shrink_time is an integer: true
steps of the original plan: 20
report.plans: 1
```

| Field | What it holds |
|---|---|
| `plan_number` | which plan of the run failed first, counted from 1 |
| `seed` | the seed of the plan that failed first |
| `step` | the key of the failing step, or `:startup`, `:teardown`, or `nil` for a failing setup |
| `leaf` | the key of the command that was sent when the run failed: the step's key for a step without alternatives, `{step_key, n}` for a leaf of a step with alternatives. With no command sent, it holds the place, as `step` does: `:startup`, `:teardown` or `nil` |
| `reason` | why it failed, in one of the forms of section 1 |
| `plan` | the final plan, as run: after a shrink, the shrunk plan |
| `journal` | the [journal](next_getting_started.md#journal) of the final plan, which replays it (section 7) |
| `report` | the [run report](next_getting_started.md#run-report) of the run ([Run report](next_run_report.md)); `nil` for a failure that `replay/2` returns |
| `sent_assigns` | the assigns the failing leaf received, when it was sent and then failed by a difference of events or a failed check; `%{}` when it received none; `nil` for any other failure |
| `orders` | the orders tried when lane commands overlapped (section 3); `nil` otherwise |
| `withdrawn` | the slots the final plan skipped, each `%{key: key, command: module}`: when the plan was built again, the step spec a slot had picked was no longer allowed there ([Run report](next_run_report.md#withdrawn)) |
| `kept` | the fields drawn from a StreamData generator inside a step spec's function; the new engine cannot check such a value when the plan is built again ([Run report](next_run_report.md#kept)) |
| `shrink_runs` | the shrink runs, as printed |
| `shrink_dropped` | the smaller plans the shrink did not run, because the model raised while the plan was built again |
| `shrink_ended` | why the shrink stopped (section 5) |
| `shrink_time` | the milliseconds the shrink took; 0 when nothing was shrunk |
| `original` | the `plan`, `journal`, `step`, `reason` and `withdrawn` of the plan that failed first, before the shrink |

The plan that failed first had 20 steps, as `failure.original` shows,
and the shrink kept 2 of them. The run stopped at that first plan, so
its report counts 1 plan.

## 7. The journal

A [journal](next_getting_started.md#journal) records every draw of a
plan, so the new engine can build the same plan again without the run
that drew it. `failure.journal` is the journal of the final plan. It
holds:

- `seed`: the seed of the plan;
- `max_steps`: the number of slots the plan had, 20 by default. A shrunk
  plan keeps its slot count and the slots of the steps it kept, so the
  wallet's journal holds 20 slots, of which only 9 and 10 hold a step;
- `entries`: one entry per draw, keyed by where the draw was made: which
  step spec each slot picked, the value of each drawn field, and, for a
  leaf that took a listed outcome other than the first, that outcome's
  position in the list;
- `fingerprint`: a digest of the model's step specs, which the section
  [The model changed](#the-model-changed) explains;
- `lanes`: `nil` for a plan with one lane.

### Save it

`PropertyDamage.Next.Journal.to_binary/1` turns a journal into a binary,
which you can write to a file. Save the next script as `save.exs`:

<!-- pd-example: save.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
{:error, failure} = PropertyDamage.Next.run(model: Wallet.Model, adapter: Wallet.Adapter, seed: 1)

File.write!("withdraw.journal", PropertyDamage.Next.Journal.to_binary(failure.journal))
IO.puts("saved the journal of the plan that failed at #{inspect(failure.step)}")
```

```bash
mix run save.exs
```

```text
saved the journal of the plan that failed at {0, 10}
```

The binary holds the journal's fields and a format version, and nothing
about the machine or the version of PropertyDamage that saved it.

### Replay it

`PropertyDamage.Next.replay/2` builds the journal's plan again and
executes it once. It takes the journal, or its binary as saved, and
options: `model:` and `adapter:`, which it needs, and `config:` for an
adapter that reads one. `save.exs` must have run first, with the
wallet's fault in and the model as it is. Save the next script as
`replay.exs`:

<!-- pd-example: replay.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
journal = File.read!("withdraw.journal")

case PropertyDamage.Next.replay(journal, model: Wallet.Model, adapter: Wallet.Adapter) do
  {:ok, _result} -> IO.puts("the replay passed")
  {:error, failure} -> IO.puts(PropertyDamage.Next.Failure.format(failure))
end
```

```bash
mix run replay.exs
```

```text
Failed at step {0, 10} (Withdraw): {:events_differ, {0, 10}, [%Wallet.Withdrawn{amount: 10, balance: 0}], [%Wallet.Refused{amount: 10, balance: 10}]}
Either the system under test or the simulator is wrong; PropertyDamage cannot tell which.
Steps
  {0, 9} %Wallet.TopUp{amount: 10}
  {0, 10} %Wallet.Withdraw{amount: 10}
Shrink runs: 0
```

The replay sent the two commands of the shrunk plan and failed the same
way. A replay neither searches nor shrinks:

- it returns `{:error, failure}` with `plan_number` 1, `shrink_runs` 0
  and `report` `nil`;
- when the plan passes, for example after you fix the wallet, it returns
  `{:ok, result}`, where `result` is a map, not a run report:
  `%{plans: 1, kept: kept, journal: journal}`;
- it raises `ArgumentError` for the options of a search: `seed:`,
  `max_plans:`, `shrink:`, `max_shrink_runs:`, `max_shrink_time:` and
  `never_drawn:`.

A replay is how you confirm a fix on the exact plan that failed: fix the
system, then replay the saved journal. [Running in ExUnit](next_exunit.md)
keeps one as a test.

### Load it, and build its plan without running it

`PropertyDamage.Next.Journal.from_binary/2` turns a saved binary back
into a journal. Give it the option `model:` whenever another `mix run`,
`mix test` or IEx session saved the binary. The binary names modules and
fields by atom, and `from_binary/2` creates no atom. An atom exists only
once a module that uses it is loaded, so `model:` makes `from_binary/2`
load the model's modules first. `replay/2` does this for you when you
give it a binary.

`PropertyDamage.Next.plan/3` builds a plan from a model and a seed, or
from a model and a journal, and runs nothing. Its third argument, a
keyword list of options such as `max_steps:`, may be left out. It lets
you read what a journal would send before you send it. `plan.exs` reads
`withdraw.journal`, so run `save.exs` first. Save the next script as
`plan.exs`:

<!-- pd-example: plan.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
journal =
  "withdraw.journal"
  |> File.read!()
  |> PropertyDamage.Next.Journal.from_binary(model: Wallet.Model)

plan = PropertyDamage.Next.plan(Wallet.Model, journal)

for step <- plan.steps do
  IO.puts("#{inspect(step.key)} #{inspect(step.command)}")
  IO.puts("  predicts #{inspect(plan.predicted[step.key])}")
end

first = PropertyDamage.Next.plan(Wallet.Model, 1)
IO.puts("seed 1 builds a first plan of #{length(first.steps)} steps")
```

```bash
mix run plan.exs
```

```text
{0, 9} %Wallet.TopUp{amount: 10}
  predicts [%Wallet.ToppedUp{amount: 10, balance: 10}]
{0, 10} %Wallet.Withdraw{amount: 10}
  predicts [%Wallet.Withdrawn{amount: 10, balance: 0}]
seed 1 builds a first plan of 20 steps
```

The journal's plan holds the two steps of the shrunk plan, each with
its predicted events. `plan(Wallet.Model, 1)`, given a seed instead of a
journal, builds the first plan of seed 1: the plan of 20 steps that
failed before the shrink.

### The model changed

A journal names each step spec by its position in the list `steps/0`
returns. If you change that list after you save a journal, a position
may name another step spec, so the new engine refuses the journal rather
than guess. The journal's **fingerprint** is how the new engine notices:
a digest of each step spec's command module, position in the list,
weight and assign keys, the keys of its `fields:`, and the shape of its
alternatives. The new engine compares the journal's fingerprint with the
model's before it builds anything.

Run `save.exs` first if you have not, since the journal must come from
the model as it was. Then change the weight of the top-up in
`lib/wallet/model.ex` from 3 to 2.
One line changes, `{TopUp, weight: 3},` to `{TopUp, weight: 2},`; here
is the whole file:

<!-- pd-example: lib/wallet/model.ex -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.Model do
  # Two kinds of step: a top-up, drawn twice as often as a withdrawal,
  # and a withdrawal, drawn only when the wallet holds money.
  use PropertyDamage.Next.Model

  alias PropertyDamage.Next.StepSpec
  alias Wallet.{TopUp, Withdraw}

  def steps do
    StepSpec.normalize([
      {TopUp, weight: 2},
      {Withdraw, when: fn %{state: state} -> state.expected > 0 end}
    ])
  end

  def simulator, do: Wallet.Simulator
  def command_sequence_projection, do: Wallet.Balance
end
```

Then replay the journal you saved before the change. `mix run` compiles
the changed file before it runs the script:

```bash
mix run replay.exs
```

The replay raises `PropertyDamage.Next.ModelChangedError` before the
adapter is called. Its first line reads as below; the lines after it are
the stack trace, the functions the error passed through, which differ
with the version of PropertyDamage:

```text
** (PropertyDamage.Next.ModelChangedError) the model changed: Wallet.Model no longer has the spec list the journal was recorded on (a spec was added, removed, moved or reweighted, or its option, change or assign keys differ), so the journal cannot be replayed on it
```

The message also names "option" and "change" keys; step specs no longer
have them, so ignore those two words.
`plan/3` raises the same error for that journal. Two ways out:

- Undo the change, and the journal replays again.
- Keep the change, and run the model again with the seed of the journal,
  `failure.seed` or `journal.seed`, to find the failure again and save a
  new journal. The new plan may differ, since the weights changed what
  the seed draws.

The fingerprint covers names and shapes, not functions or values. An
edit inside a `when:` function, a generator or a simulator goes
unnoticed: the journal still loads, and the new engine fits each stored
value to the generator as it now is.

The same error has a second cause. A journal records a listed outcome by
its position, say 2. If the simulator now lists fewer outcomes for that
leaf, the position names nothing
([The journal as run](expansions.md#the-journal-as-run) shows that
message).

Put the weight back to 3: save the file below as `lib/wallet/model.ex`
again, and run `replay.exs` once more. The journal replays, and fails as
before:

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

```bash
mix run replay.exs
```

```text
Failed at step {0, 10} (Withdraw): {:events_differ, {0, 10}, [%Wallet.Withdrawn{amount: 10, balance: 0}], [%Wallet.Refused{amount: 10, balance: 10}]}
Either the system under test or the simulator is wrong; PropertyDamage cannot tell which.
Steps
  {0, 9} %Wallet.TopUp{amount: 10}
  {0, 10} %Wallet.Withdraw{amount: 10}
Shrink runs: 0
```

## Where next

- [Run report](next_run_report.md): what a run exercised, from
  `{:ok, report}` or from `failure.report`.
- [Running in ExUnit](next_exunit.md): the run, and a saved journal,
  inside `mix test`.
- [Steps with alternatives](expansions.md): failures at a leaf, inside
  two lanes, and with listed outcomes.
