defmodule PropertyDamage.Next.CheckLifecycleShrinkTest do
  # How the shrinker treats the places a failure can have: `:startup` is
  # before every step and `:teardown` after every step. A candidate is
  # adopted when it fails the same way at a place that is not later; a
  # candidate that fails at a step never replaces a plan that fails at
  # teardown, nor the reverse. A startup failure does not depend on the
  # plan, so it shrinks to a plan of no steps.
  #
  # The step check and the teardown check of these models carry the same
  # name, `balanced`, so only their places tell a candidate's failure apart
  # from the original's. The wallet system, its models and its checks are in
  # `check_forms_fixtures.exs`. Every probe runs a saved list of seeds and
  # prints its count.
  use ExUnit.Case, async: false

  Code.require_file("check_forms_fixtures.exs", __DIR__)

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Failure
  alias PropertyDamage.Next.Test.CheckForms, as: T
  alias PropertyDamage.Next.Test.CheckForms.Fixtures, as: F

  @seeds Enum.to_list(1..20)

  # Seeds whose plan of 8 steps holds a credit and no credit of the lowest
  # amount, 2, which the step check of `ShrinkTeardownModel` fails on. The
  # test below checks it.
  @no_lowest_amount [2, 3, 4, 7, 8, 9, 10, 12, 13, 15, 16, 21, 22, 23, 24, 25, 27, 30, 31, 33]

  setup do
    T.start_log()
    :ok
  end

  defp shrunk(model, seed, overrides) do
    T.clear_log()
    result = T.run(model, seed, overrides, shrink: true)
    {result, T.entries()}
  end

  defp credits(plan), do: for(%{command: %T.Credit{amount: amount}} <- plan.steps, do: amount)

  defp seen(entries, entry), do: Enum.count(entries, &(&1 == entry))

  defp step_key?({lane, slot}) when is_integer(lane) and is_integer(slot), do: true
  defp step_key?(_place), do: false

  defp replay(model, journal, overrides) do
    Next.replay(journal,
      model: model,
      adapter: T.Adapter,
      config: T.config(overrides),
      max_steps: 8
    )
  end

  describe "a teardown failure shrinks and stays at teardown" do
    test "the seeds hold a credit and no credit of the lowest amount" do
      for seed <- @no_lowest_amount do
        amounts = credits(Next.plan(F.ShrinkTeardownModel, seed, max_steps: 8))
        assert amounts != []
        refute 2 in amounts
      end

      assert length(@no_lowest_amount) == 20
    end

    test "the shrunk plan has fewer steps, still fails at teardown with the same check, and replays so" do
      rows =
        for seed <- @no_lowest_amount do
          assert {{:error, %Failure{} = failure}, entries} =
                   shrunk(F.ShrinkTeardownModel, seed, %{lose: true})

          assert failure.original.step == :teardown
          assert {:check, :balanced, _} = failure.original.reason

          step_failures = seen(entries, {:check, :balanced, :step, false})

          assert {:error, %Failure{} = replayed} =
                   replay(F.ShrinkTeardownModel, failure.journal, %{lose: true})

          {failure, replayed, step_failures}
        end

      fewer =
        Enum.count(rows, fn {f, _, _} -> length(f.plan.steps) < length(f.original.plan.steps) end)

      at_teardown =
        Enum.count(rows, fn {f, _, _} ->
          f.step == :teardown and match?({:check, :balanced, _}, f.reason)
        end)

      replayed =
        Enum.count(rows, fn {f, r, _} -> r.step == :teardown and r.reason == f.reason end)

      step_failures = for {_, _, count} <- rows, do: count
      kept = Enum.count(rows, fn {f, _, _} -> f.step != :teardown end)

      IO.puts(
        "teardown shrink: fewer steps #{fewer} of #{length(rows)}; " <>
          "still at teardown #{at_teardown} of #{length(rows)}; replayed #{replayed} of #{length(rows)}; " <>
          "step failures seen per seed #{inspect(step_failures)}, total #{Enum.sum(step_failures)}; " <>
          "kept #{kept}"
      )

      assert fewer == length(rows)
      assert at_teardown == length(rows)
      assert replayed == length(rows)
      assert kept == 0
      assert Enum.sum(step_failures) > 0
      assert Enum.any?(step_failures, &(&1 > 0))
    end

    test "control: the correct system fails on none of the seeds" do
      failed =
        Enum.count(@no_lowest_amount, fn seed ->
          match?({{:error, _}, _}, shrunk(F.ShrinkTeardownModel, seed, %{}))
        end)

      IO.puts("teardown shrink, correct system: failed #{failed} of #{length(@no_lowest_amount)}")
      assert failed == 0
    end

    test "a teardown failure is replaced only by a failure of the same check" do
      rows =
        for seed <- @seeds do
          assert {{:error, %Failure{} = failure}, entries} =
                   shrunk(F.TwoTeardownModel, seed, %{})

          assert failure.original.step == :teardown
          assert {:check, :too_much, _} = failure.original.reason
          {failure, seen(entries, {:check, :too_little, :teardown, false})}
        end

      same =
        Enum.count(rows, fn {f, _} ->
          f.step == :teardown and match?({:check, :too_much, _}, f.reason)
        end)

      other = for {_, count} <- rows, do: count

      IO.puts(
        "two teardown checks: final failure is the first check #{same} of #{length(rows)}; " <>
          "failures of the other check seen per seed #{inspect(other)}, total #{Enum.sum(other)}"
      )

      assert same == length(rows)
      assert Enum.sum(other) > 0
    end
  end

  describe "a startup failure shrinks to a plan of no steps" do
    test "the shrunk plan has no steps and fails at startup with the same reason" do
      rows =
        for seed <- @seeds do
          assert {{:error, %Failure{} = failure}, _entries} =
                   shrunk(F.StartupModel, seed, %{schema: 1})

          assert {:error, %Failure{} = replayed} =
                   replay(F.StartupModel, failure.journal, %{schema: 1})

          {failure, replayed}
        end

      empty = Enum.count(rows, fn {f, _} -> f.plan.steps == [] end)
      original = Enum.count(rows, fn {f, _} -> length(f.original.plan.steps) == 8 end)

      same =
        Enum.count(rows, fn {f, _} -> f.step == :startup and f.reason == f.original.reason end)

      replayed = Enum.count(rows, fn {f, r} -> r.step == :startup and r.reason == f.reason end)

      IO.puts(
        "startup shrink: no steps #{empty} of #{length(rows)} (originals of 8 steps: #{original}); " <>
          "same step and reason #{same} of #{length(rows)}; replayed #{replayed} of #{length(rows)}"
      )

      assert empty == length(rows)
      assert original == length(rows)
      assert same == length(rows)
      assert replayed == length(rows)
    end

    test "control: with shrink: false the original plan stays" do
      for seed <- @seeds do
        assert {:error, %Failure{} = failure} =
                 T.run(F.StartupModel, seed, %{schema: 1}, shrink: false)

        assert failure.step == :startup
        assert length(failure.plan.steps) == 8
        assert failure.plan.steps == failure.original.plan.steps
        assert failure.shrink_runs == 0
      end
    end
  end

  describe "a failure at a step is never replaced by one at teardown" do
    test "the final failure stays at a step although smaller plans fail at teardown" do
      rows =
        for seed <- @seeds do
          assert {{:error, %Failure{} = failure}, entries} =
                   shrunk(F.StepFirstModel, seed, %{})

          assert step_key?(failure.original.step)
          assert {:check, :balanced, _} = failure.original.reason
          {failure, seen(entries, {:check, :balanced, :teardown, false})}
        end

      at_step =
        Enum.count(rows, fn {f, _} ->
          step_key?(f.step) and match?({:check, :balanced, _}, f.reason)
        end)

      teardown_failures = for {_, count} <- rows, do: count

      IO.puts(
        "step failure shrink: final failure at a step #{at_step} of #{length(rows)}; " <>
          "teardown failures seen per seed #{inspect(teardown_failures)}, total #{Enum.sum(teardown_failures)}"
      )

      assert at_step == length(rows)
      assert Enum.any?(teardown_failures, &(&1 > 0))
    end

    test "control: without the teardown check the final failure is at a step and none was seen" do
      rows =
        for seed <- @seeds do
          assert {{:error, %Failure{} = failure}, entries} =
                   shrunk(F.StepOnlyModel, seed, %{})

          {failure, seen(entries, {:check, :balanced, :teardown, false})}
        end

      at_step = Enum.count(rows, fn {f, _} -> step_key?(f.step) end)
      seen_total = rows |> Enum.map(&elem(&1, 1)) |> Enum.sum()

      IO.puts(
        "step failure shrink, no teardown check: at a step #{at_step} of #{length(rows)}, teardown failures seen #{seen_total}"
      )

      assert at_step == length(rows)
      assert seen_total == 0
    end
  end

  describe "replay in this VM" do
    test "a startup failure's journal fails at startup with the same reason" do
      rows =
        for seed <- @seeds do
          assert {:error, %Failure{} = failure} = T.run(F.StartupModel, seed, %{schema: 1})

          assert {:error, %Failure{} = replayed} =
                   replay(F.StartupModel, failure.journal, %{schema: 1})

          {failure, replayed}
        end

      same = Enum.count(rows, fn {f, r} -> r.step == :startup and r.reason == f.reason end)
      IO.puts("startup replay: same step and reason #{same} of #{length(rows)}")
      assert same == length(rows)
    end

    test "a teardown failure's journal fails at teardown with the same reason" do
      rows =
        for seed <- @seeds do
          assert {:error, %Failure{} = failure} = T.run(F.TeardownModel, seed, %{lose: true})

          assert {:error, %Failure{} = replayed} =
                   replay(F.TeardownModel, failure.journal, %{lose: true})

          {failure, replayed}
        end

      same = Enum.count(rows, fn {f, r} -> r.step == :teardown and r.reason == f.reason end)
      IO.puts("teardown replay: same step and reason #{same} of #{length(rows)}")
      assert same == length(rows)
    end

    test "control: the same journals replay clean against a correct system" do
      for {model, overrides} <- [{F.StartupModel, %{schema: 1}}, {F.TeardownModel, %{lose: true}}] do
        assert {:error, %Failure{} = failure} = T.run(model, 1, overrides)
        assert {:ok, %{plans: 1}} = replay(model, failure.journal, %{})
      end
    end
  end
end
