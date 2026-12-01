defmodule PropertyDamage.Next.ShrinkStepAlternativesAcceptanceTest do
  # Two faults that only a step with alternatives reaches, each shrunk over
  # a fixed list of seeds. Each test prints how many shrunk plans reached
  # the smallest plan for the fault, how many seeds exercised what the
  # smallest plan needs, and the shrink runs per seed, and asserts its
  # floor. The last test replays every shrunk journal.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Journal, Step}
  alias PropertyDamage.Next.Test.{CardPayments, ExpressRefunds}
  alias PropertyDamage.Next.Test.CardPayments.{Authorize, Capture}

  @moduletag timeout: 900_000

  @seeds Enum.to_list(1..20)

  # A payment service that captures a repeated capture again, run against
  # the card payment model, which predicts no events for it.
  @repeated_capture [
    model: CardPayments.Model,
    adapter: CardPayments.Adapter,
    config: %{fault: :repeated_capture},
    max_steps: 12,
    compare_events: true
  ]

  # A payment service that refuses a third express refund of one payment.
  @express_refund [
    model: ExpressRefunds.Model,
    adapter: ExpressRefunds.Adapter,
    config: %{fault: :express_limit},
    max_steps: 8,
    compare_events: true
  ]

  defp run(fault, seed, opts \\ []) do
    fault
    |> Keyword.merge(seed: seed, max_plans: 200, max_shrink_runs: 1_000)
    |> Keyword.merge(opts)
    |> Next.run()
  end

  # The class of a failure: for a difference of events its kind (the count
  # when the lengths differ, else the module when some event's module
  # differs at its position, a value that is not a struct counting as
  # itself, else the fields); for an adapter error its tag.
  defp class({:events_differ, _leaf_key, predicted, real}) do
    cond do
      length(predicted) != length(real) ->
        {:events_differ, :count}

      Enum.map(predicted, &module_of/1) != Enum.map(real, &module_of/1) ->
        {:events_differ, :module}

      true ->
        {:events_differ, :fields}
    end
  end

  defp class({:adapter_error, {tag, _detail}}), do: {:adapter_error, tag}
  defp class({:adapter_error, reason}), do: {:adapter_error, reason}

  defp module_of(%module{}), do: module
  defp module_of(other), do: other

  defp leaves(%Step{leaves: nil} = step), do: [%{key: step.key, command: step.command}]
  defp leaves(%Step{leaves: leaves}), do: leaves

  # How many levels a leaf key lies below its step.
  defp depth({node, position}) when is_tuple(node) and is_integer(position), do: 1 + depth(node)
  defp depth(_step), do: 0

  defp spread(runs) do
    sorted = Enum.sort(runs)
    "#{List.first(sorted)}/#{Enum.at(sorted, div(length(sorted), 2))}/#{List.last(sorted)}"
  end

  # Prints each seed's shrink, then how many shrunk plans reached `goal`,
  # how many seeds exercised it and the spread of the shrink runs.
  defp report(label, goal, failures, reached, exercised) do
    for {seed, %Failure{} = failure} <- failures do
      IO.puts(
        "#{label}, seed #{seed}: #{failure.shrink_runs} shrink runs, ended #{failure.shrink_ended}, " <>
          "#{goal} #{seed in reached}"
      )
    end

    runs = for {_seed, failure} <- failures, do: failure.shrink_runs

    IO.puts(
      "#{label}: #{goal} in #{length(reached)} of #{length(@seeds)}; " <>
        "seeds that exercised it #{length(exercised)}; " <>
        "shrink runs min/median/max #{spread(runs)}"
    )
  end

  defp failures(fault) do
    for seed <- @seeds do
      assert {:error, %Failure{} = failure} = run(fault, seed)
      {seed, failure}
    end
  end

  # --- A repeated capture

  # One step whose leaves are exactly an authorization and two captures,
  # failing with a count difference at the second capture.
  defp one_step_three_leaves?(%Failure{plan: %{steps: [step]}} = failure) do
    case leaves(step) do
      [%{command: %Authorize{}}, %{command: %Capture{}}, %{key: second, command: %Capture{}}] ->
        failure.step == step.key and match?({:events_differ, ^second, _, _}, failure.reason) and
          class(failure.reason) == {:events_differ, :count}

      _other ->
        false
    end
  end

  defp one_step_three_leaves?(_failure), do: false

  describe "a payment service that captures a repeated capture again" do
    test "shrinks to one step of an authorization and two captures on every seed" do
      failures = failures(@repeated_capture)

      for {_seed, failure} <- failures do
        assert class(failure.reason) == {:events_differ, :count}
        assert {:events_differ, leaf_key, _predicted, _real} = failure.reason

        assert %Capture{} =
                 failure.plan.steps
                 |> Enum.flat_map(&leaves/1)
                 |> Enum.find(&(&1.key == leaf_key))
                 |> Map.fetch!(:command)
      end

      reached = for {seed, failure} <- failures, one_step_three_leaves?(failure), do: seed

      exercised =
        for {seed, failure} <- failures, length(failure.original.plan.steps) > 1, do: seed

      report("repeated capture", "one step of three leaves", failures, reached, exercised)

      assert exercised != []
      assert length(reached) == 20
    end

    test "ends every shrink with no candidate left, on one step of three leaves" do
      # A node that gives its place to a child draws again what the child
      # does not hold; a plan of as many nodes that still fails is no
      # smaller, so keeping it would let the shrink go round until its run
      # budget ends it.
      failures = failures(@repeated_capture)
      ended = for {seed, failure} <- failures, do: {seed, failure.shrink_ended}
      capped = for {seed, :cap} <- ended, do: seed

      IO.puts("repeated capture: shrinks ended by the run budget #{inspect(capped)}")

      assert capped == []

      assert Enum.all?(failures, fn {_seed, failure} ->
               failure.shrink_runs < 1_000 and one_step_three_leaves?(failure)
             end)
    end
  end

  # --- A third express refund

  # Three refunds of one payment need a refund step whose split has a half
  # that splits again: three leaves, each refunding at least 1, so the step
  # refunds at least 3. A step refunds at most its payment's amount less 1,
  # so the payment is at least 4. The smallest plan is a payment of 4 and
  # one refund step of 3 whose three leaves each refund 1, all express, the
  # deeper half first or second.
  defp smallest?(%Failure{plan: %{steps: [pay, refund]}}) do
    match?(%ExpressRefunds.Pay{amount: 4}, pay.command) and
      match?(%ExpressRefunds.Refund{amount: 3}, refund.command) and
      match?([_, _, _], refund.leaves) and
      Enum.all?(
        refund.leaves,
        &match?(%ExpressRefunds.Refund{amount: 1, express: true}, &1.command)
      ) and
      Enum.sort(Enum.map(refund.leaves, &depth(&1.key))) == [1, 2, 2]
  end

  defp smallest?(_failure), do: false

  describe "a payment service that refuses a third express refund of one payment" do
    test "shrinks to the smallest plan the model allows on every seed" do
      failures = failures(@express_refund)

      for {_seed, failure} <- failures do
        assert class(failure.reason) == {:adapter_error, :express_limit}
      end

      reached = for {seed, failure} <- failures, smallest?(failure), do: seed

      exercised =
        for {seed, failure} <- failures,
            Enum.any?(failure.original.plan.steps, fn step ->
              Enum.any?(leaves(step), &(depth(&1.key) >= 2))
            end),
            do: seed

      report("third express refund", "smallest plan", failures, reached, exercised)

      control = Keyword.put(@express_refund, :config, %{})
      failed = Enum.count(@seeds, &match?({:error, _}, run(control, &1)))
      IO.puts("third express refund, correct service: failed #{failed} of #{length(@seeds)}")

      assert exercised != []
      assert failed == 0
      assert length(reached) == 20
    end
  end

  # --- Replay

  # Whether a replay rebuilt the shrunk plan and failed at its step with
  # the class of its reason.
  defp replayed_same?({:error, %Failure{} = again}, failure) do
    again.plan.steps == failure.plan.steps and again.step == failure.step and
      class(again.reason) == class(failure.reason)
  end

  defp replayed_same?(_passed, _failure), do: false

  describe "every shrunk journal" do
    test "replays to its plan, failing at the same step with the same class" do
      for {label, fault} <- [
            {"repeated capture", @repeated_capture},
            {"third express refund", @express_refund}
          ] do
        replay_opts =
          Keyword.take(fault, [:model, :adapter, :config, :max_steps, :compare_events])

        same =
          for {seed, failure} <- failures(fault),
              replayed_same?(
                Next.replay(Journal.to_binary(failure.journal), replay_opts),
                failure
              ),
              do: seed

        IO.puts(
          "#{label}: shrunk journals that replay to the same failure #{length(same)} of " <>
            "#{length(@seeds)}; seeds that did not #{inspect(@seeds -- same)}"
        )

        assert length(same) == 20
      end
    end
  end
end
