defmodule PropertyDamage.Next.FailureLeafTest do
  # A failed run names the command that was sent when it failed: the key
  # `leaf` of the failure. For a step with leaves it is the failing leaf's
  # key, for a step that is one command it is the step's key, and where no
  # command is to blame (a failing setup, a failure with no plan) it is
  # `nil`. The key is set on a failure `run/1` returns, shrunk or not, and
  # on one `replay/2` returns.
  #
  # The key is read with `Map.get/2`, so a failure without it fails at the
  # assertion that names it. Each probe runs a saved list of seeds and
  # prints its counts.
  use ExUnit.Case, async: false

  Code.require_file("check_forms_fixtures.exs", __DIR__)
  Code.require_file("failure_names_fixtures.exs", __DIR__)

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Failure
  alias PropertyDamage.Next.Test.CardLanes
  alias PropertyDamage.Next.Test.CardPayments.{Capture, Model}
  alias PropertyDamage.Next.Test.CheckForms, as: T
  alias PropertyDamage.Next.Test.CheckForms.Fixtures, as: F
  alias PropertyDamage.Next.Test.FailureNames.{AckAdapter, FaultAdapter, PayModel, Refunds, Text}
  alias PropertyDamage.Next.Test.FailureNames.RetryModel

  @moduletag timeout: 900_000

  @seeds Enum.to_list(1..20)
  @max_steps 12

  # A payment service that refuses a capture unless its authorization is
  # the one it minted last, run in two lanes.
  @stale [
    model: Model,
    adapter: CardLanes.Adapter,
    config: %{fault: :stale_capture},
    max_plans: 200,
    max_shrink_runs: 1_000,
    lanes: 2,
    lane_steps: 3,
    yields: 1,
    max_steps: 4
  ]

  defp leaf(%Failure{} = failure), do: Text.leaf(failure)

  defp pay(seed, fault, opts \\ []) do
    [
      model: PayModel,
      adapter: FaultAdapter,
      config: %{fault: fault},
      seed: seed,
      max_steps: @max_steps,
      max_plans: 1
    ]
    |> Keyword.merge(opts)
    |> Next.run()
  end

  defp replay(%Failure{journal: journal}, fault),
    do: Next.replay(journal, model: PayModel, adapter: FaultAdapter, config: %{fault: fault})

  defp step_of(%Failure{plan: plan, step: step}), do: Enum.find(plan.steps, &(&1.key == step))

  defp leaf_modules(step), do: Enum.map(CardLanes.leaves(step), & &1.command.__struct__)

  # The failing leaf is the second one of a step run as an authorization and
  # a capture, and `leaf` is its key.
  defp second_leaf?(%Failure{} = failure, key) do
    step = step_of(failure)

    key == {failure.step, 1} and key != failure.step and
      leaf_modules(step) |> Enum.at(1) == Capture
  end

  defp count(failures, fun), do: Enum.count(failures, fun)

  describe "a fault at the second command of a two-command step" do
    test "the failure names that command: its leaf key differs from the step's key" do
      failures =
        for seed <- @seeds do
          assert {:error, %Failure{reason: {:adapter_error, :capture_declined}} = failure} =
                   pay(seed, :declined_capture, shrink: false)

          failure
        end

      named = count(failures, &second_leaf?(&1, leaf(&1)))

      IO.puts(
        "leaf, fault at a capture: named the second leaf of its step #{named} of #{length(@seeds)}"
      )

      assert named == length(@seeds)
    end

    test "after the shrink, the failure names the failing leaf of the shrunk plan" do
      failures =
        for seed <- @seeds do
          assert {:error, %Failure{reason: {:adapter_error, :capture_declined}} = failure} =
                   pay(seed, :declined_capture)

          failure
        end

      shrunk = count(failures, &(&1.shrink_runs > 0))
      named = count(failures, &second_leaf?(&1, leaf(&1)))

      IO.puts(
        "leaf, shrunk: shrunk #{shrunk} of #{length(@seeds)}; named the second leaf of the " <>
          "shrunk plan's step #{named} of #{length(@seeds)}"
      )

      assert shrunk > 0
      assert named == length(@seeds)
    end

    test "a replay of the journal names the same leaf" do
      rows =
        for seed <- @seeds do
          assert {:error, %Failure{} = failure} = pay(seed, :declined_capture)
          assert {:error, %Failure{} = again} = replay(failure, :declined_capture)
          {failure, again}
        end

      named = count(rows, fn {_failure, again} -> second_leaf?(again, leaf(again)) end)

      same =
        count(rows, fn {failure, again} ->
          leaf(again) != nil and leaf(again) == leaf(failure)
        end)

      IO.puts(
        "leaf, replay: named the second leaf #{named} of #{length(@seeds)}; " <>
          "same key as the run's #{same} of #{length(@seeds)}"
      )

      assert named == length(@seeds)
      assert same == length(@seeds)
    end

    test "control: a fault at a command that is a step of its own names the step" do
      failures =
        for seed <- @seeds,
            shrink <- [false, true] do
          assert {:error, %Failure{reason: {:adapter_error, :refund_declined}} = failure} =
                   pay(seed, :declined_refund, shrink: shrink)

          failure
        end

      without_leaves = count(failures, &(step_of(&1).leaves == nil))
      same = count(failures, &(leaf(&1) == &1.step))

      IO.puts(
        "leaf, fault at a refund: steps without leaves #{without_leaves} of #{length(failures)}; " <>
          "leaf equal to the step #{same} of #{length(failures)}"
      )

      assert without_leaves == length(failures)
      assert same == length(failures)
    end

    test "control: a payment sent as itself names its step, though the step has leaves" do
      failures =
        for seed <- @seeds do
          assert {:error, %Failure{reason: {:adapter_error, :pay_declined}} = failure} =
                   pay(seed, :declined_pay, shrink: false)

          failure
        end

      with_leaves = count(failures, &(step_of(&1).leaves != nil))
      same = count(failures, &(leaf(&1) == &1.step))

      IO.puts(
        "leaf, fault at a payment sent as itself: steps with leaves #{with_leaves} " <>
          "of #{length(failures)}; leaf equal to the step #{same} of #{length(failures)}"
      )

      assert with_leaves == length(failures)
      assert same == length(failures)
    end

    test "control: the correct system fails no plan, and runs steps of two commands" do
      failed =
        for seed <- @seeds, match?({:error, _}, pay(seed, nil, shrink: false)), do: seed

      two_commands =
        for seed <- @seeds,
            step <- Next.plan(PayModel, seed, max_steps: @max_steps).steps,
            length(CardLanes.leaves(step)) == 2,
            do: step.key

      IO.puts(
        "leaf, correct system: failed #{length(failed)} of #{length(@seeds)}; " <>
          "steps of two commands run #{length(two_commands)}"
      )

      assert failed == []
      assert two_commands != []
    end
  end

  describe "a failure inside a lane" do
    test "names the lane leaf: the key of the capture inside its step" do
      failures =
        for seed <- @seeds do
          assert {:error, %Failure{reason: {:adapter_error, {:stale_capture, _}}} = failure} =
                   Next.run(Keyword.merge(@stale, seed: seed, shrink: false))

          failure
        end

      named =
        count(failures, fn failure ->
          {lane, _slot} = failure.step
          key = leaf(failure)

          lane in [1, 2] and key != failure.step and match?({_nested, _k}, key) and
            key in Enum.map(CardLanes.leaves(step_of(failure)), & &1.key) and
            match?(
              %Capture{},
              Enum.find(CardLanes.leaves(step_of(failure)), &(&1.key == key)).command
            )
        end)

      IO.puts(
        "leaf, lanes, stale capture: named a capture leaf inside its lane step " <>
          "#{named} of #{length(failures)}"
      )

      assert named == length(failures)
    end

    test "names the step of a lane step that is one command, in either lane" do
      rows =
        for seed <- @seeds do
          {plan, result, _received} =
            Refunds.run(seed, lanes: 2, lane_steps: 4, yields: 1, max_steps: 3)

          assert {:error, %Failure{} = failure} = result
          {List.last(Refunds.sent(plan)), failure}
        end

      named = count(rows, fn {key, failure} -> leaf(failure) == key and key == failure.step end)
      lanes = rows |> Enum.map(fn {{lane, _slot}, _failure} -> lane end) |> Enum.frequencies()

      IO.puts(
        "leaf, lanes, steps of one command: named the step #{named} of #{length(rows)}; " <>
          "failing lane counts #{inspect(lanes)}"
      )

      assert named == length(rows)
      assert Map.get(lanes, 1, 0) > 0
      assert Map.get(lanes, 2, 0) > 0
    end
  end

  describe "a failure at no command of a plan step" do
    test "at startup and at teardown, the leaf is the step" do
      startup =
        for seed <- @seeds do
          assert {:error, %Failure{step: :startup} = failure} =
                   T.run(F.StartupModel, seed, %{schema: 1})

          failure
        end

      teardown =
        for seed <- @seeds do
          assert {:error, %Failure{step: :teardown} = failure} =
                   T.run(F.TeardownModel, seed, %{lose: true})

          failure
        end

      at_startup = count(startup, &(leaf(&1) == :startup))
      at_teardown = count(teardown, &(leaf(&1) == :teardown))

      IO.puts(
        "leaf, lifecycle: at startup #{at_startup} of #{length(startup)}; " <>
          "at teardown #{at_teardown} of #{length(teardown)}"
      )

      assert at_startup == length(startup)
      assert at_teardown == length(teardown)
    end

    test "a failing setup has no leaf" do
      assert {:error, %Failure{step: nil, reason: {:adapter_error, _}} = failure} =
               T.run(F.BareModel, 1, %{setup: :fail})

      assert :leaf in Map.keys(Map.from_struct(failure))
      assert leaf(failure) == nil
    end

    test "a failure with no plan, an assign no port acknowledged, has no leaf" do
      assert {:error, %Failure{plan: nil, reason: {:unacknowledged_assigns, _}} = failure} =
               Next.run(
                 model: RetryModel,
                 adapter: AckAdapter,
                 config: %{ack: :none},
                 seed: 7,
                 max_steps: 3,
                 max_plans: 2
               )

      assert :leaf in Map.keys(Map.from_struct(failure))
      assert leaf(failure) == nil
    end
  end
end
