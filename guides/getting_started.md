# Getting Started with PropertyDamage

This guide walks you through creating your first stateful property-based test
with PropertyDamage.

## What is Stateful Property-Based Testing?

Traditional property-based testing generates random inputs and verifies
properties hold. **Stateful** property-based testing goes further:

- Generate random **sequences of operations** (not just inputs)
- Maintain expected state throughout the sequence
- Verify **invariants** hold after every operation
- **Shrink** failing sequences to minimal reproductions

## Installation

Add PropertyDamage to your `mix.exs`:

```elixir
def deps do
  [
    {:property_damage, "~> 0.2"},
    {:stream_data, "~> 1.0"}
  ]
end
```

The command generators in this guide call `StreamData` functions directly, so
your project lists `:stream_data` itself.

Each module in Steps 1 to 6 goes in its own file under `lib/my_app/` (for
example `lib/my_app/commands/create_user.ex`). Step 7 shows how to start a run;
its test module goes under `test/` (for example `test/property_test.exs`), so
`mix test` runs it.

## Core Concepts

PropertyDamage has five key components:

| Component | Purpose |
|-----------|---------|
| **Commands** | Operations that can be executed (create, update, delete) |
| **Events** | Outcomes of operations (what happened) |
| **Projections** | State reducers that process events |
| **Model** | Ties commands and projections together |
| **Adapter** | Bridge between tests and your actual system |

## Step 1: Define Events

Events represent the outcomes of operations. They're simple structs.

For fields that are **server-generated** (like IDs returned by your system),
use `external()` to mark them:

<!-- pd-doc-verify: runnable -->
```elixir
defmodule MyApp.Events do
  import PropertyDamage, only: [external: 0]

  defmodule UserCreated do
    # user_id is server-generated, email and name come from the command
    defstruct [:email, :name, user_id: external()]
  end

  defmodule UserUpdated do
    defstruct [:user_id, :name]
  end

  defmodule UserDeleted do
    defstruct [:user_id]
  end
end
```

The `external()` marker tells PropertyDamage that this field will be populated
by your System Under Test during execution. The framework handles tracking
these values automatically.

## Step 2: Define Commands

Commands represent operations. Each command implements the
`PropertyDamage.Command` behaviour, most simply via `use`:

<!-- pd-doc-verify: runnable -->
```elixir
defmodule MyApp.Commands.CreateUser do
  @moduledoc "Create a user with a random name and email."
  use PropertyDamage.Command
  import PropertyDamage.Generator, only: [merge_overrides: 2]

  defstruct [:email, :name]

  @impl true
  def generator(overrides \\ %{}) do
    %{
      name: StreamData.string(:alphanumeric, min_length: 5),
      email: StreamData.map(
        StreamData.string(:alphanumeric, min_length: 5),
        &"#{&1}@example.com"
      )
    }
    |> merge_overrides(overrides)
    |> StreamData.fixed_map()
  end
end
```

Note: The `user_id` is **not** in the command - it's server-generated and marked
with `external()` in the `UserCreated` event struct.

> The `UpdateUser` and `DeleteUser` commands (mentioned only in comments in the
> model and adapter below) follow the same pattern and are left as an exercise.
> The run in this guide does not need them.

### Key Command Surface

- **`generator/1`** - Generate command field values (returns `StreamData` of maps)
- **`command_spec/1`** (via `use` options) - Static metadata: `execution`, `shrink`
  (`:prefer_remove` for read-only commands), `observables`, `idempotent`, ...

## Step 3: Define Projections

Projections are state reducers. They process events and maintain state:

<!-- pd-doc-verify: runnable -->
```elixir
defmodule MyApp.Projections.ModelState do
  @moduledoc "Tracks the users the system has created, updated and deleted."
  use PropertyDamage.Model.Projection

  alias MyApp.Events.{UserCreated, UserUpdated, UserDeleted}

  @impl true
  def init, do: %{users: %{}}

  @impl true
  def apply(state, %UserCreated{user_id: id, email: email, name: name}) do
    put_in(state, [:users, id], %{email: email, name: name})
  end

  def apply(state, %UserUpdated{user_id: id, name: name}) do
    put_in(state, [:users, id, :name], name)
  end

  def apply(state, %UserDeleted{user_id: id}) do
    update_in(state, [:users], &Map.delete(&1, id))
  end

  def apply(state, _), do: state
end
```

## Step 4: Define Invariants

Invariants are checks that should always hold. Define them in check
projections using `@check` functions. By convention their names start with `assert_`, but any name works:

<!-- pd-doc-verify: runnable -->
```elixir
defmodule MyApp.Projections.UserInvariants do
  @moduledoc "Checks that every user the system creates has a unique email."
  use PropertyDamage.Model.Projection

  alias MyApp.Events.UserCreated

  @impl true
  def init, do: %{emails: MapSet.new()}

  @impl true
  def apply(state, %UserCreated{email: email}) do
    update_in(state, [:emails], &MapSet.put(&1, email))
  end

  def apply(state, _), do: state

  # Checks use @check to specify when to run
  # (the assert_ prefix is a convention, not a requirement)
  @doc "No two users share an email address."
  @check every: 1
  def assert_emails_unique(_state, _cmd_or_event) do
    # In a real system, duplicate emails would be caught at creation time.
    # This is just an example of the pattern (see writing_invariants.md).
    :ok
  end
end
```

The failure report shows a check by its function name without the `assert_`
prefix, so a failing `assert_emails_unique` appears as `emails_unique`.

Optional: to see a failure, replace the body of `assert_emails_unique` with a
check that fails on purpose, then run as in Step 7 with
`report_html: "_build/pd_reports"` and open the page it writes (see
[Understanding Results](#understanding-results)). Restore the `:ok` body
afterward.

```elixir
def assert_emails_unique(state, _cmd_or_event) do
  if MapSet.size(state.emails) >= 1 do
    {:fail, "broken on purpose: a user exists"}
  else
    :ok
  end
end
```

## Step 5: Define the Model

The model ties everything together. Every module that calls
`use PropertyDamage.Model`, `use PropertyDamage.Model.Projection`,
`use PropertyDamage.Command` or `use PropertyDamage.Adapter` must put that line first, before any `def`, `defp`
or other `use` that defines functions (such as `use GenServer`). Otherwise the
module does not compile.

<!-- pd-doc-verify: runnable -->
```elixir
defmodule MyApp.TestModel do
  @moduledoc "A user registry: users are created, and every email stays unique."
  use PropertyDamage.Model

  alias MyApp.Commands.CreateUser
  alias MyApp.Projections.{ModelState, UserInvariants}

  @impl true
  def commands do
    [
      {CreateUser, weight: 5}
      # Add {UpdateUser, weight: 2} and {DeleteUser, weight: 1} once you define
      # those command modules and their adapter clauses (left as an exercise).
    ]
  end

  @impl true
  def command_sequence_projection, do: ModelState

  @impl true
  def check_projections, do: [UserInvariants]

  @impl true
  def injectable_events, do: []
end
```

The `@moduledoc` and `@doc` lines in Steps 2 to 5 are not decoration. When a run
fails, the report's "What this checks" section prints the model's `@moduledoc`,
the check function's `@doc` and the `@moduledoc` of the check's projection and of
the failing command. A module without one prints a "no description" line
instead, so a first failure page stays empty of context. See
[What this checks](debugging_failures.md#what-this-checks) for what each
item reads.

The model above implements four callbacks, but only two are **required**:
`commands/0` and `command_sequence_projection/0`. Every other `PropertyDamage.Model`
callback is optional (they are listed in `@optional_callbacks`), so a minimal
model is just those two. The optional ones:

- `check_projections/0`: invariant projections to run; defaults to `[]`.
- `injectable_events/0`: events that arrive from outside command execution
  (webhooks, callbacks) rather than from commands; defaults to `[]`.
- `simulator/0`: the simulator module for sequence generation. It has no
  default: without `simulator/0` the generator predicts no events, so projection
  state stays at `init/0` while the sequence is generated and any `when:` guard
  that reads state never opens. A model whose commands need no such guard can
  leave it out.
- `setup_each/0`, `teardown_each/0`: setup commands and teardown commands: a
  fixture such as "a user is logged in" is a command that runs before the first
  root of every run (or after the last), and each target's adapter decides how
  to do it. Both default to `[]`. See
  [Writing Commands](writing_commands.md#setup-and-teardown-commands).
- `terminate_early?/3`: a predicate to stop generating a sequence early.
- `expansions/0`: command sequences a root command may run as, per target, when
  they mean the same as the root. A model without it has none. See
  [Writing Commands](writing_commands.md#expansions-one-root-several-commands).

This example spells out `check_projections/0` and `injectable_events/0`
(even though `injectable_events` returns `[]`) to show their shape; you can drop
either until you need it.

## Step 6: Define the Adapter

The adapter executes commands against your actual system:

<!-- pd-doc-verify: runnable -->
```elixir
defmodule MyApp.TestAdapter do
  use PropertyDamage.Adapter

  alias MyApp.Commands.CreateUser
  alias MyApp.Events.UserCreated

  @impl true
  def setup(_config), do: {:ok, %{}}

  @impl true
  def teardown(_ctx), do: :ok

  # In-memory SUT: mints a server-side user_id so this guide runs with no
  # external service. To drive a real system, call it here instead -- see the
  # "Adapter Variations" section below for HTTP/gRPC shapes.
  @impl true
  def execute(%CreateUser{email: email, name: name}, _ctx, _runtime) do
    user_id = "user_#{System.unique_integer([:positive])}"
    {:ok, [%UserCreated{user_id: user_id, email: email, name: name}]}
  end

  # execute/3 clauses for UpdateUser and DeleteUser are left as an exercise;
  # they follow the same shape as the CreateUser clause above.
end
```

> #### Where adapter state lives
>
> Each command is run under the adapter's `timeout/1` as a hard wall-clock bound,
> which means `execute/3` runs in a short-lived child process (so a hung command
> fails with `PropertyDamage.CommandTimeoutError` instead of hanging the run).
> Keep your SUT state in the SUT and your adapter state in `user_context` (what
> `setup/1` returns) and the `runtime`, never in the run process's process
> dictionary or keyed on `self()`. Ecto's `SQL.Sandbox` and `Mox` keep working
> unchanged (they resolve access through `$callers`, which is propagated). See
> the `PropertyDamage.Adapter` module docs, "Execution process and the
> per-command timeout", for the full contract.

### Adapter Variations

The example above is in-memory, but adapters can target any transport:

**In-memory** — Call application functions directly for fast tests:

    def execute(%CreateOrder{amount: amt}, _ctx, _runtime) do
      case MyApp.Orders.create(%{amount: amt}) do
        {:ok, order} -> {:ok, [%OrderCreated{id: order.id, amount: amt}]}
        {:error, reason} -> {:ok, [%OrderRejected{reason: reason}]}
      end
    end

**gRPC** — Use a gRPC channel:

    def setup(config) do
      {:ok, channel} = GRPC.Stub.connect(config.grpc_host)
      {:ok, %{channel: channel}}
    end

    def execute(%CreateOrder{amount: amt}, %{channel: ch}, _runtime) do
      {:ok, reply} = OrderService.Stub.create(ch, %CreateRequest{amount: amt})
      {:ok, [%OrderCreated{id: reply.id, amount: amt}]}
    end

**Testing in IEx** — Test your adapter manually:

    iex> {:ok, ctx} = MyAdapter.setup(%{base_url: "http://localhost:4000"})
    iex> runtime = %PropertyDamage.Runtime{inject: fn _ -> :ok end, start_poller: fn _ -> nil end}
    iex> {:ok, events} = MyAdapter.execute(%CreateOrder{amount: 100}, ctx, runtime)
    iex> MyAdapter.teardown(ctx)

See the [Cheatsheet](cheatsheet.md) for complete adapter templates.

## Step 7: Run the Tests

### Basic Run

Put the call in a script such as `run.exs` and start it with `mix run run.exs`,
or paste it into `iex -S mix`.

<!-- pd-doc-verify: runnable -->
```elixir
PropertyDamage.run(
  model: MyApp.TestModel,
  targets: [MyApp.TestAdapter],
  max_runs: 100,
  max_commands: 50
)
```

A passing run returns `{:ok, stats}` and prints nothing. A failing run returns
`{:error, report}`; [Reading the report](debugging_failures.md#reading-the-report)
shows what the report holds.

### In ExUnit

`use PropertyDamage.ExUnit` gives you `property_damage/2`, which takes the same
options as `PropertyDamage.run/1`. When the run fails, the test's failure message
is the full failure report:

```elixir
defmodule MyApp.PropertyTest do
  use ExUnit.Case
  use PropertyDamage.ExUnit

  property_damage "system maintains invariants",
    model: MyApp.TestModel,
    targets: [MyApp.TestAdapter],
    max_runs: 100
end
```

A plain `test` that asserts on `PropertyDamage.run/1` also works, but a failed
`assert {:ok, _stats} = PropertyDamage.run(...)` shows only a compact summary of
the report. Use it when the test needs the result for more than pass or fail.

### Verbose Mode

To see what PropertyDamage generates, add `verbose: true`:

    PropertyDamage.run(
      model: OrderModel,
      targets: [OrderAdapter],
      verbose: true
    )

This prints a run-configuration summary and a per-run progress line (commands
executed, pass/fail). For per-command detail (each command, its result, and the
checks) use step-by-step replay; see the
[Debugging Failures](debugging_failures.md) guide.

## Understanding Results

When tests pass, `PropertyDamage.run/1` returns `{:ok, stats}` and prints
nothing. `stats.runs` is the number of runs and `stats.seed` the seed they
started from. Add `verbose: true` to print a summary and one progress line per
run.

When tests fail, `PropertyDamage.run/1` returns `{:error, report}` and does not
print the report. The report holds the shrunk failure, its events, the state it
left and the calls that reproduce it. To read it in full, call
`IO.inspect(report, pretty: true)`. A `property_damage/2` test prints the full
report when it fails, but a failed `assert {:ok, _stats} = ...` in ExUnit shows
only a compact summary of it.

To read the failure as an HTML page, pass `report_html: "_build/pd_reports"` to
the run, or set the environment variable `PD_REPORT_HTML` to a directory (the
variable wins when both are set). Each failing run then writes a page there, and
the directory's `index.html` browses them all; see
[The report in a browser](debugging_failures.md#the-report-in-a-browser).
[Reading the report](debugging_failures.md#reading-the-report) walks through a
real one. Shrinking can simplify a command's values to ones your generator
would never draw, such as an empty string for a name that needs five
characters; the shrunk failure still fails the same way. To put your own lines
in the report, such as the requests an adapter sends, call
`PropertyDamage.log/2`; see the [log lines guide](log_lines.md).

## The new engine (unreleased)

PropertyDamage holds a second engine, `PropertyDamage.Next`, beside
today's engine. Today's engine, `PropertyDamage.run/1`, is the released
one, and this page teaches it. The new
engine is not released yet. It adds steps that run in more than one way
and steps that run in two interleaved lanes. It has its own modules for
models, commands and adapters, so code written for one engine does not
run on the other. These pages teach the new engine:

- [Getting started with the new engine](next_getting_started.md)
- [Failures and replay](next_failures_and_replay.md)
- [Run report](next_run_report.md)
- [Running in ExUnit](next_exunit.md)
- [Steps with alternatives](expansions.md)

## Next Steps

- [Writing Effective Invariants](writing_invariants.md)
- [Debugging Failures](debugging_failures.md)
- See `benches/` for complete, CI-gated working examples against real software
