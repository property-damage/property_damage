# Running in ExUnit

This page is for a user of the [new engine](next_getting_started.md#the-new-engine) who
wants the [run](next_getting_started.md#run) inside `mix test`, beside the project's other
tests. After it, you can write one test per property, choose its
[seeds](next_getting_started.md#seed), make a failing run print a readable
[failure](next_getting_started.md#failure) in the test output, and keep the
[journal](next_getting_started.md#journal) of a failure as a regression test.

The page reuses the wallet project of
[Getting started with the new engine](next_getting_started.md), with the files that sections
2 to 8 of that page save; it does not need that page's `run.exs`. It
adds one script in the project directory and files under `test/`. It
assumes you have read how to save and replay a journal in
[Failures and replay](next_failures_and_replay.md).

PropertyDamage has no ExUnit case template and no assertion macro for the
new engine. A test calls `PropertyDamage.Next.run/1` or
`PropertyDamage.Next.replay/2` like any other function, as this page
shows.

## Words this page uses

The getting-started page defines each of these terms in its section
"Words"; each name below links to its entry.

- A [model](next_getting_started.md#model) lists the kinds of step a plan may hold, each a
  [step spec](next_getting_started.md#step-spec), in its function `steps/0`, with rules such
  as `weight:`, how often the step spec is drawn.
- A [plan](next_getting_started.md#plan) is the list of steps the new engine draws for one
  execution against your [system](next_getting_started.md#system-under-test). Its
  [steps](next_getting_started.md#step) have [step keys](next_getting_started.md#slot-and-step-key) such as
  `{0, 10}`: lane 0, slot 10.
- The [adapter](next_getting_started.md#adapter) sends each command to the system; its
  `setup/2` starts what one plan needs.
- The [simulator](next_getting_started.md#simulator) predicts the
  [predicted events](next_getting_started.md#predicted-events-and-real-events) of each
  command.
- The [shrink](next_getting_started.md#shrink-and-shrink-run) searches for a smaller plan
  that fails the same way, the shrunk plan; each plan it executes is a
  shrink run.
- A [failure](next_getting_started.md#failure) is what a failing run returns.
  `PropertyDamage.Next.Failure.format/1` prints it as text, the printed
  failure.
- A [journal](next_getting_started.md#journal) records every draw of a plan; to
  [replay](next_getting_started.md#replay) is to execute a journal's plan once, with
  `PropertyDamage.Next.replay/2`.

## Before you start

The first tests on this page need the wallet's fault: it refuses a
withdrawal of the whole balance. Section 4 of this page fixes it again,
so the project ends as the getting-started page left it. If you fixed the
wallet in section 10 of the getting-started page, put the fault back: in
`lib/wallet/service.ex`, test `amount < balance` again where the fix
tests `amount <= balance`.

<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/service.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/events.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/commands.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/model.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/simulator.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/balance.ex -->
<!-- pd-doc-verify: include guides/next_getting_started.md lib/wallet/adapter.ex -->

`mix new` wrote `test/test_helper.exs`, which starts ExUnit. Keep it as
it is:

<!-- pd-example: test/test_helper.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
ExUnit.start()
```

The outputs on this page come from Elixir 1.20. Two lines of each vary
from run to run: the first, with ExUnit's seed and `max_cases`, the
number of tests ExUnit may run at once; and the line `Finished in`, with
the times. Earlier versions of Elixir print the
last lines of the summary in another form.

## 1. One test per property

A **property** is what one model states about your system: here, that
the wallet keeps the balance the model expects. (The getting-started
page has no entry for it; this page means only that.) Give each property
one test, and run its model in it. The first try asserts that the run
passes. Save it as `test/wallet_property_test.exs`:

<!-- pd-example: test/wallet_property_test.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.PropertyTest do
  use ExUnit.Case, async: true

  test "the wallet keeps the balance the model expects" do
    assert {:ok, _report} =
             PropertyDamage.Next.run(model: Wallet.Model, adapter: Wallet.Adapter, seed: 1)
  end
end
```

```bash
mix test
```

The test fails, and ExUnit prints the whole failure struct, about 90
lines of it. The output starts:

```text
Running ExUnit with seed: 727744, max_cases: 32



  1) test the wallet keeps the balance the model expects (Wallet.PropertyTest)
     test/wallet_property_test.exs:4
     match (=) failed
     code:  assert {:ok, _report} = PropertyDamage.Next.run(model: Wallet.Model, adapter: Wallet.Adapter, seed: 1)
     left:  {:ok, _report}
     right: {:error,
             %PropertyDamage.Next.Failure{
               plan_number: 1,
               seed: 1,
               plan: %PropertyDamage.Next.Plan{
...
```

Somewhere in those lines are the reason and the steps of the shrunk
plan, mixed with the plan's internals: every draw the journal records
and the events predicted for each step. `PropertyDamage.Next.Failure.format/1`
prints only the readable lines, which
[Failures and replay](next_failures_and_replay.md) explains. So match on
the result, and hand that text to `flunk/1`, which fails the test with
the text as its message. Replace the contents of
`test/wallet_property_test.exs` with:

<!-- pd-example: test/wallet_property_test.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.PropertyTest do
  use ExUnit.Case, async: true

  alias PropertyDamage.Next.Failure

  test "the wallet keeps the balance the model expects" do
    case PropertyDamage.Next.run(model: Wallet.Model, adapter: Wallet.Adapter, seed: 1) do
      {:ok, _report} -> :ok
      {:error, failure} -> flunk(Failure.format(failure))
    end
  end
end
```

```bash
mix test
```

```text
Running ExUnit with seed: 630181, max_cases: 32



  1) test the wallet keeps the balance the model expects (Wallet.PropertyTest)
     test/wallet_property_test.exs:6
     Failed at step {0, 10} (Withdraw): {:events_differ, {0, 10}, [%Wallet.Withdrawn{amount: 10, balance: 0}], [%Wallet.Refused{amount: 10, balance: 10}]}
     Either the system under test or the simulator is wrong; PropertyDamage cannot tell which.
     Steps
       {0, 9} %Wallet.TopUp{amount: 10}
       {0, 10} %Wallet.Withdraw{amount: 10}
     Shrink runs: 29

     code: {:error, failure} -> flunk(Failure.format(failure))
     stacktrace:
       test/wallet_property_test.exs:9: (test)


Finished in 0.04 seconds (0.04s async, 0.00s sync)

Result: 0/1 passed
Failed: 1 test
```

The message that `flunk/1` received, the printed failure, shows
indented under the test's name. A test may take
`async: true`: each plan starts its own wallet in the adapter's
`setup/2`, so tests that run at the same time share nothing.

ExUnit stops a test after 60 seconds. A run against a slow system, with
many plans, or with a long shrink can take longer. To raise the limit
for one test, put `@tag timeout: 300_000`, in milliseconds, on the line
above its `test`.

## 2. Choose the seeds

The [seed](next_getting_started.md#seed) fixes every plan a run draws.
The test above gives `seed: 1`, so every `mix test` sends the same plans,
and a failure in it reproduces on every machine.

Two seeds are in play, and only one reaches the run:

- **The run's seed** is the `seed:` option of `run/1`. The new engine
  draws every plan from it.
- **ExUnit's seed** is the number ExUnit prints on the first line, and
  draws anew for each `mix test`. ExUnit uses it to order the tests;
  `mix test --seed 5` repeats an order. It does not reach the run: the
  test above sends the same plans, and prints the same failure, under
  every ExUnit seed.

To try more plans, run more seeds. To try a seed you choose without
editing the test, read it from the environment. The next test does both:
it runs seeds 1, 2 and 3, or the one seed in `WALLET_SEED` when that
variable is set. `Failure.format/1` does not print the seed, so the
test's message names it. Replace the contents of
`test/wallet_property_test.exs` with:

<!-- pd-example: test/wallet_property_test.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.PropertyTest do
  use ExUnit.Case, async: true

  alias PropertyDamage.Next.Failure

  test "the wallet keeps the balance the model expects" do
    for seed <- seeds() do
      case PropertyDamage.Next.run(model: Wallet.Model, adapter: Wallet.Adapter, seed: seed) do
        {:ok, _report} -> :ok
        {:error, failure} -> flunk("seed #{seed}\n" <> Failure.format(failure))
      end
    end
  end

  # WALLET_SEED, if it is set, or seeds 1 to 3.
  defp seeds do
    case System.get_env("WALLET_SEED") do
      nil -> [1, 2, 3]
      seed -> [String.to_integer(seed)]
    end
  end
end
```

Run the test file with its three seeds:

```bash
mix test test/wallet_property_test.exs
```

```text
Running ExUnit with seed: 424248, max_cases: 32



  1) test the wallet keeps the balance the model expects (Wallet.PropertyTest)
     test/wallet_property_test.exs:6
     seed 1
     Failed at step {0, 10} (Withdraw): {:events_differ, {0, 10}, [%Wallet.Withdrawn{amount: 10, balance: 0}], [%Wallet.Refused{amount: 10, balance: 10}]}
     Either the system under test or the simulator is wrong; PropertyDamage cannot tell which.
     Steps
       {0, 9} %Wallet.TopUp{amount: 10}
       {0, 10} %Wallet.Withdraw{amount: 10}
     Shrink runs: 29

     code: for seed <- seeds() do
     stacktrace:
       test/wallet_property_test.exs:10: anonymous fn/2 in Wallet.PropertyTest."test the wallet keeps the balance the model expects"/1
       (elixir 1.20.1) lib/enum.ex:2622: Enum."-reduce/3-lists^foldl/2-0-"/3
       test/wallet_property_test.exs:7: (test)


Finished in 0.04 seconds (0.04s async, 0.00s sync)

Result: 0/1 passed
Failed: 1 test
```

Seed 1 fails first, and the test stops there. Now run seed 2 alone:

```bash
WALLET_SEED=2 mix test test/wallet_property_test.exs
```

```text
Running ExUnit with seed: 612743, max_cases: 32



  1) test the wallet keeps the balance the model expects (Wallet.PropertyTest)
     test/wallet_property_test.exs:6
     seed 2
     Failed at step {0, 3} (Withdraw): {:events_differ, {0, 3}, [%Wallet.Withdrawn{amount: 10, balance: 0}], [%Wallet.Refused{amount: 10, balance: 10}]}
     Either the system under test or the simulator is wrong; PropertyDamage cannot tell which.
     Steps
       {0, 1} %Wallet.TopUp{amount: 10}
       {0, 3} %Wallet.Withdraw{amount: 10}
     Shrink runs: 20

     code: for seed <- seeds() do
     stacktrace:
       test/wallet_property_test.exs:10: anonymous fn/2 in Wallet.PropertyTest."test the wallet keeps the balance the model expects"/1
       (elixir 1.20.1) lib/enum.ex:2622: Enum."-reduce/3-lists^foldl/2-0-"/3
       test/wallet_property_test.exs:7: (test)


Finished in 0.05 seconds (0.05s async, 0.00s sync)

Result: 0/1 passed
Failed: 1 test
```

Seed 2 draws other plans and finds the same fault with another shrunk
plan, at slot 3. A run of three seeds sends up to three times the plans
of one, so it takes up to three times as long when every plan passes.

To draw a new run seed on each `mix test`, pass ExUnit's seed to the run
yourself: `ExUnit.configuration()[:seed]` returns it inside a test. Save
the next test as `test/wallet_any_seed_test.exs`:

<!-- pd-example: test/wallet_any_seed_test.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.AnySeedTest do
  use ExUnit.Case, async: true

  alias PropertyDamage.Next.Failure

  test "the wallet keeps the balance on ExUnit's seed" do
    seed = ExUnit.configuration()[:seed]

    case PropertyDamage.Next.run(model: Wallet.Model, adapter: Wallet.Adapter, seed: seed) do
      {:ok, _report} -> :ok
      {:error, failure} -> flunk("seed #{seed}\n" <> Failure.format(failure))
    end
  end
end
```

Each `mix test` now tries another seed. To repeat a failure, pass the
seed the message names back to ExUnit:

```bash
mix test test/wallet_any_seed_test.exs --seed 7
```

```text
Running ExUnit with seed: 7, max_cases: 32



  1) test the wallet keeps the balance on ExUnit's seed (Wallet.AnySeedTest)
     test/wallet_any_seed_test.exs:6
     seed 7
     Failed at step {0, 4} (Withdraw): {:events_differ, {0, 4}, [%Wallet.Withdrawn{amount: 10, balance: 0}], [%Wallet.Refused{amount: 10, balance: 10}]}
     Either the system under test or the simulator is wrong; PropertyDamage cannot tell which.
     Steps
       {0, 3} %Wallet.TopUp{amount: 10}
       {0, 4} %Wallet.Withdraw{amount: 10}
     Shrink runs: 28

     code: {:error, failure} -> flunk("seed #{seed}\n" <> Failure.format(failure))
     stacktrace:
       test/wallet_any_seed_test.exs:11: (test)


Finished in 0.05 seconds (0.05s async, 0.00s sync)

Result: 0/1 passed
Failed: 1 test
```

## 3. Keep a failure as a regression test

A **regression test** runs the exact plan that once failed, so the fault
cannot come back unnoticed. The [journal](next_getting_started.md#journal)
of a failure replays that plan. Save it under `test/`, next to the tests
that read it, and replay it in a test.

Save the next script as `save_journal.exs`, in the project directory
beside `mix.exs`, and run it from there. It runs the model, which must
still have the wallet's fault, and writes the journal of the shrunk plan
to `test/journals/`. `PropertyDamage.Next.Journal.to_binary/1` turns a
journal into a binary that a file can hold:

<!-- pd-example: save_journal.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
alias PropertyDamage.Next.Journal

{:error, failure} = PropertyDamage.Next.run(model: Wallet.Model, adapter: Wallet.Adapter, seed: 1)

File.mkdir_p!("test/journals")
File.write!("test/journals/withdraw_whole_balance.journal", Journal.to_binary(failure.journal))
IO.puts("saved test/journals/withdraw_whole_balance.journal")
```

```bash
mix run save_journal.exs
```

```text
saved test/journals/withdraw_whole_balance.journal
```

The file is binary: keep it as the script wrote it, and do not edit it.

The test reads the binary and gives it to
`PropertyDamage.Next.replay/2`, which loads it and executes its plan
once. The path in `File.read!/1` is relative to the project directory,
where `mix test` runs. Save the test as
`test/wallet_regression_test.exs`:

<!-- pd-example: test/wallet_regression_test.exs -->
<!-- pd-doc-verify: runnable -->
```elixir
defmodule Wallet.RegressionTest do
  use ExUnit.Case, async: true

  alias PropertyDamage.Next.Failure

  test "the wallet pays out a withdrawal of the whole balance" do
    journal = File.read!("test/journals/withdraw_whole_balance.journal")

    case PropertyDamage.Next.replay(journal, model: Wallet.Model, adapter: Wallet.Adapter) do
      {:ok, _result} -> :ok
      {:error, failure} -> flunk(Failure.format(failure))
    end
  end
end
```

Run only that test file:

```bash
mix test test/wallet_regression_test.exs
```

```text
Running ExUnit with seed: 207391, max_cases: 32



  1) test the wallet pays out a withdrawal of the whole balance (Wallet.RegressionTest)
     test/wallet_regression_test.exs:6
     Failed at step {0, 10} (Withdraw): {:events_differ, {0, 10}, [%Wallet.Withdrawn{amount: 10, balance: 0}], [%Wallet.Refused{amount: 10, balance: 10}]}
     Either the system under test or the simulator is wrong; PropertyDamage cannot tell which.
     Steps
       {0, 9} %Wallet.TopUp{amount: 10}
       {0, 10} %Wallet.Withdraw{amount: 10}
     Shrink runs: 0

     code: {:error, failure} -> flunk(Failure.format(failure))
     stacktrace:
       test/wallet_regression_test.exs:11: (test)


Finished in 0.03 seconds (0.03s async, 0.00s sync)

Result: 0/1 passed
Failed: 1 test
```

The replay sends the two commands of the shrunk plan and fails the same
way, with `Shrink runs: 0`: a replay never shrinks. Commit the journal
file with the test.

## 4. Fix the wallet, and run every test

Fix the wallet as section 10 of the getting-started page does. Replace
the contents of `lib/wallet/service.ex` with:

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

```bash
mix test
```

```text
Running ExUnit with seed: 41534, max_cases: 32

...
Finished in 0.1 seconds (0.1s async, 0.00s sync)

Result: 3 passed
```

The three tests pass: the property on seeds 1 to 3, the property on
ExUnit's seed, and the replay of the saved plan.

A saved journal replays only on the model it was recorded on. If you
change the list `steps/0` returns, for example a weight, the replay
cannot tell which step spec each recorded draw meant. It then raises
`PropertyDamage.Next.ModelChangedError`, and the test errors without
sending anything.
The journal can no longer show the fault it was saved for. Delete it
and its test, or, if the changed model still finds a failure, save that
failure's journal in its place.
[The model changed](next_failures_and_replay.md#the-model-changed) shows
the error and what the journal checks.

## Where next

- [Failures and replay](next_failures_and_replay.md): every line of the
  message a failing test prints.
- [Run report](next_run_report.md): what a passing run exercised, from
  its [run report](next_getting_started.md#run-report).
- [Steps with alternatives](expansions.md): steps that run in more than
  one way, and two [lanes](next_getting_started.md#lane).
