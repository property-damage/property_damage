defmodule PropertyDamage.Next.AckWrongRuntimeTest do
  # `Runtime.ack/2` takes, as its first argument, the runtime PropertyDamage
  # gave to the adapter's `setup/2`. Any other first argument is a misuse
  # of PropertyDamage, not a failure of the system under test: the call
  # raises `PropertyDamage.Next.AcknowledgedWithoutRuntimeError` before it
  # checks anything else, and `run/1` and `replay/2` let that error out as a
  # raise, with no failure and no shrink, as they do the two errors of an
  # acknowledgment of an assign the step did not set.
  #
  # The adapter of these tests hands its own context in place of the
  # runtime. Each probe runs a saved list of seeds and prints its counts.
  use ExUnit.Case, async: false

  Code.require_file("failure_names_fixtures.exs", __DIR__)

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Runtime
  alias PropertyDamage.Next.Test.FailureNames.{AckAdapter, Context, RetryModel}

  @moduletag timeout: 900_000

  @error PropertyDamage.Next.AcknowledgedWithoutRuntimeError
  @seeds Enum.to_list(1..20)
  @max_steps 3
  @max_plans 4

  @prefix "Runtime.ack/2 takes, as its first argument, the runtime that PropertyDamage " <>
            "passed to the adapter's setup/2. It received: "

  defp context, do: %Context{service: :card_service, calls: 3}

  defp opts(seed, config) do
    [
      model: RetryModel,
      adapter: AckAdapter,
      config: config,
      seed: seed,
      max_steps: @max_steps,
      max_plans: @max_plans
    ]
  end

  defp suffix(key),
    do:
      "Keep the runtime in the adapter's context and call Runtime.ack(runtime, #{inspect(key)})."

  # `Runtime.ack/2` called through `apply/3`, so that this file compiles
  # without a type warning for a first argument that is not a runtime.
  defp ack(first, key) do
    call = :ack
    apply(Runtime, call, [first, key])
  end

  # What `fun` did: the exception it raised, or what it returned.
  defp attempt(fun) do
    {:returned, fun.()}
  rescue
    exception -> {:raised, exception}
  end

  defp raised?({:raised, %{__struct__: @error}}), do: true
  defp raised?(_other), do: false

  # The messages the adapter sent, oldest first.
  defp mailbox(acc \\ []) do
    receive do
      {kind, instance} when kind in [:setup, :before_ack] -> mailbox([{kind, instance} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # How many executions were set up after the one that made the first call
  # of `Runtime.ack/2`, and how many were set up in all.
  defp after_raise(messages) do
    first = Enum.find(messages, &match?({:before_ack, _}, &1))
    {:before_ack, instance} = first || {:before_ack, nil}
    setups = for {:setup, setup} <- messages, do: setup
    at = Enum.find_index(setups, &(&1 == instance))
    {if(at, do: length(setups) - at - 1, else: length(setups)), length(setups)}
  end

  describe "an adapter that hands its own context to Runtime.ack/2" do
    test "makes run/1 raise the named error, and no execution follows the one that raised" do
      rows =
        for seed <- @seeds do
          mailbox()
          result = attempt(fn -> Next.run(opts(seed, %{ack: context(), log: self()})) end)
          {result, after_raise(mailbox())}
        end

      raised = Enum.count(rows, fn {result, _} -> raised?(result) end)
      after_counts = for {_result, {after_count, _setups}} <- rows, do: after_count
      setups = for {_result, {_after_count, setups}} <- rows, do: setups

      IO.puts(
        "ack, wrong runtime, run: raised the named error #{raised} of #{length(@seeds)}; " <>
          "setups per run #{Enum.join(setups, ",")}; executions after a raise " <>
          "#{Enum.sum(after_counts)}"
      )

      assert raised == length(@seeds)
      assert Enum.sum(after_counts) == 0
      assert Enum.all?(setups, &(&1 == 1))
    end

    test "makes replay/2 raise it too" do
      rows =
        for seed <- @seeds do
          journal = Next.plan(RetryModel, seed, max_steps: @max_steps).journal

          attempt(fn ->
            Next.replay(journal,
              model: RetryModel,
              adapter: AckAdapter,
              config: %{ack: context()}
            )
          end)
        end

      raised = Enum.count(rows, &raised?/1)
      IO.puts("ack, wrong runtime, replay: raised the named error #{raised} of #{length(@seeds)}")
      assert raised == length(@seeds)
    end

    test "control: the same adapter with the right call completes every run, and its acknowledgments are counted" do
      rows =
        for seed <- @seeds do
          mailbox()
          result = Next.run(opts(seed, %{ack: :runtime, log: self()}))
          mailbox()
          result
        end

      completed = Enum.count(rows, &match?({:ok, _}, &1))

      acknowledged =
        for {:ok, %{assigns: assigns}} <- rows,
            {_target, rows} <- assigns,
            %{acknowledged: count} <- rows,
            reduce: 0,
            do: (total -> total + count)

      IO.puts(
        "ack, right runtime: completed #{completed} of #{length(@seeds)}; acknowledged #{acknowledged}"
      )

      assert completed == length(@seeds)
      assert acknowledged > 0
    end
  end

  describe "the message of the error" do
    test "for a small struct holds the struct inspected in full, and the advice" do
      value = context()
      error = assert_raise(@error, fn -> ack(value, :retry) end)
      message = Exception.message(error)

      assert String.starts_with?(message, @prefix)
      assert String.contains?(message, inspect(value))
      assert String.ends_with?(message, suffix(:retry))
      refute message =~ "PD "
    end

    test "is the same one a run raises" do
      error =
        assert_raise(@error, fn ->
          Next.run(opts(1, %{ack: context()}))
        end)

      message = Exception.message(error)

      assert String.starts_with?(message, @prefix)
      assert String.contains?(message, inspect(context()))
      assert String.ends_with?(message, suffix(:retry))
    end

    test "names the key it was called with" do
      error = assert_raise(@error, fn -> ack(context(), :delay) end)
      assert String.ends_with?(Exception.message(error), suffix(:delay))
    end

    test "for a map of 10 000 entries holds at most 600 characters" do
      value = Map.new(1..10_000, &{&1, &1})
      error = assert_raise(@error, fn -> ack(value, :retry) end)
      message = Exception.message(error)

      IO.puts("ack, message, map of 10 000 entries: #{String.length(message)} characters")

      assert String.starts_with?(message, @prefix)
      assert String.ends_with?(message, suffix(:retry))
      assert String.length(message) <= 600
      refute message =~ "PD "
    end

    test "for a binary of 100 000 bytes holds at most 600 characters" do
      value = :binary.copy("x", 100_000)
      error = assert_raise(@error, fn -> ack(value, :retry) end)
      message = Exception.message(error)

      IO.puts("ack, message, binary of 100 000 bytes: #{String.length(message)} characters")

      assert String.starts_with?(message, @prefix)
      assert String.ends_with?(message, suffix(:retry))
      assert String.length(message) <= 600
      refute message =~ "PD "
    end

    test "holds the small values other than structs inspected in full" do
      for value <- [nil, :runtime, "text", %{runtime: %Runtime{}}, [1, 2, 3]] do
        error = assert_raise(@error, fn -> ack(value, :retry) end)
        assert String.contains?(Exception.message(error), inspect(value))
      end
    end
  end

  describe "the first argument is checked before anything else" do
    test "a wrong runtime raises the named error outside a step, whatever the key" do
      for key <- [:retry, "not an atom"] do
        error = assert_raise(@error, fn -> ack(:not_a_runtime, key) end)
        assert String.ends_with?(Exception.message(error), suffix(key))
      end
    end

    test "control: the right runtime outside a step still raises ArgumentError" do
      assert_raise ArgumentError, ~r/outside a step/, fn -> Runtime.ack(%Runtime{}, :retry) end
    end
  end
end
