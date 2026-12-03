defmodule PropertyDamage.Next.LanesInOrderAcceptanceTest do
  # Two lanes that refund the same payments. A refund picks what its lane's
  # own state leaves, so only the other lane's refunds can leave too little,
  # and the model holds no check: its predictions alone say what the
  # service should answer. PD predicts the lane leaves in the order they
  # run, from the state after the prefix, and compares every lane leaf with
  # that prediction.
  #
  # Each probe runs a saved list of seeds, prints its counts and asserts its
  # floor. A lane leaf's lane-alone prediction is computed here, by folding
  # the model's simulator and projection over the prefix's predictions and
  # the lane's own leaves.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Journal}
  alias PropertyDamage.Next.Test.{CardPayments, LanePredictions}
  alias PropertyDamage.Next.Test.CardPayments.{Pay, Refund, Refunded}
  alias PropertyDamage.Next.Test.ContendRefunds.{Adapter, LaneAloneModel, Model, RefundRefused}

  @moduletag timeout: 1_800_000

  @lanes [lanes: 2, lane_steps: 3, yields: 1, max_steps: 4]
  @correct_seeds Enum.to_list(1..60)
  @fault_seeds Enum.to_list(1..20)

  @double %{fault: :double_refund}

  defp search(config, seed, opts) do
    [model: Model, adapter: Adapter, config: config, seed: seed, max_plans: 200]
    |> Keyword.merge(@lanes)
    |> Keyword.merge(opts)
    |> Next.run()
  end

  defp lane_keys(plan),
    do: for(lane <- [1, 2], leaf <- LanePredictions.lane_leaves(plan, lane), do: leaf.key)

  # Whether some lane leaf of `plan` is predicted otherwise than its lane
  # alone predicts it.
  defp contends?(plan) do
    alone = LanePredictions.lane_alone(Model, plan)
    Enum.any?(lane_keys(plan), &(Map.fetch!(plan.predicted, &1) != Map.fetch!(alone, &1)))
  end

  # Whether a failure is the double refund: a lane leaf predicted refused
  # and answered booked, at that leaf's step.
  defp double_refund?(%Failure{plan: plan, step: step, reason: reason}),
    do: double_refund?(plan, step, reason)

  defp double_refund?(plan, {lane, _slot} = step, reason) when lane in [1, 2] do
    case reason do
      {:events_differ, key, [%RefundRefused{} = refused], [%Refunded{} = booked]} ->
        LanePredictions.leaf(plan, key).step == step and booked.amount == refused.amount

      _other ->
        false
    end
  end

  defp double_refund?(_plan, _step, _reason), do: false

  defp kind({:events_differ, _key, predicted, real}) do
    cond do
      length(predicted) != length(real) -> :count
      Enum.map(predicted, & &1.__struct__) != Enum.map(real, & &1.__struct__) -> :module
      true -> :fields
    end
  end

  defp kind(other), do: {:other, other}

  defp spread(values) do
    sorted = Enum.sort(values)
    "#{List.first(sorted)}/#{Enum.at(sorted, div(length(sorted), 2))}/#{List.last(sorted)}"
  end

  defp failing_leaf(%Failure{reason: {:events_differ, key, _, _}, plan: plan}),
    do: LanePredictions.leaf(plan, key)

  describe "a correct service, with lanes that refund the same payments" do
    test "fails no plan, while the lanes contend in some plans" do
      rows =
        for seed <- @correct_seeds do
          plan = Next.plan(Model, seed, @lanes)
          result = Next.replay(plan.journal, model: Model, adapter: Adapter, config: %{})
          {seed, result, contends?(plan)}
        end

      failed = for {seed, {:error, _}, _} <- rows, do: seed
      contending = for {seed, _, true} <- rows, do: seed

      IO.puts(
        "contending lanes, correct service: failed #{length(failed)} of " <>
          "#{length(@correct_seeds)}; plans whose lanes contend #{length(contending)} of " <>
          "#{length(@correct_seeds)}; failing seeds #{inspect(failed)}"
      )

      assert failed == []
      assert contending != []
    end

    test "control: a simulator that predicts every refund booked fails plans where the lanes contend" do
      failed =
        for seed <- @correct_seeds,
            plan = Next.plan(LaneAloneModel, seed, @lanes),
            match?(
              {:error, _},
              Next.replay(plan.journal, model: LaneAloneModel, adapter: Adapter, config: %{})
            ),
            do: seed

      IO.puts(
        "contending lanes, simulator that is not total: failed #{length(failed)} of " <>
          "#{length(@correct_seeds)} (reference 17 of 60)"
      )

      assert failed != []
    end
  end

  describe "a service that books a refund of more than is left" do
    test "is found on every seed as a lane leaf predicted refused and answered booked" do
      failures = for seed <- @fault_seeds, do: {seed, search(@double, seed, shrink: false)}
      found = for {seed, {:error, failure}} <- failures, double_refund?(failure), do: seed

      own =
        for {seed, {:error, %Failure{} = failure}} <- failures,
            double_refund?(failure),
            leaf = failing_leaf(failure),
            failure.sent_assigns == leaf.assigns,
            Enum.count(failure.plan.steps, &(&1.assigns == leaf.assigns)) == 1,
            do: seed

      IO.puts(
        "double refund: found #{length(found)} of #{length(@fault_seeds)}; " <>
          "sent assigns of the failing leaf #{length(own)} of #{length(found)}; " <>
          "seeds not found #{inspect(@fault_seeds -- found)}"
      )

      assert length(found) == length(@fault_seeds)
      assert own == found
    end

    test "control: the correct service fails on no seed" do
      failed =
        for seed <- @fault_seeds,
            match?({:error, _}, search(%{}, seed, shrink: false)),
            do: seed

      IO.puts("double refund control, correct service: failed #{length(failed)} of 20")
      assert failed == []
    end

    test "shrinks to one payment in the prefix and one refund in each lane, and replays to the same failure" do
      failures =
        for seed <- @fault_seeds do
          assert {:error, %Failure{} = failure} =
                   search(@double, seed, shrink: true, max_shrink_runs: 1_000)

          {seed, failure}
        end

      shaped =
        for {seed, failure} <- failures,
            double_refund?(failure),
            double_refund?(failure.original.plan, failure.original.step, failure.original.reason),
            kind(failure.reason) == kind(failure.original.reason),
            [%{command: %Pay{}}] <- [LanePredictions.steps(failure.plan, 0)],
            [%{command: %Refund{}}] <- [LanePredictions.steps(failure.plan, 1)],
            [%{command: %Refund{}}] <- [LanePredictions.steps(failure.plan, 2)],
            do: seed

      replayed =
        for {seed, failure} <- failures,
            {:error, %Failure{} = again} <- [
              Next.replay(Journal.to_binary(failure.journal),
                model: Model,
                adapter: Adapter,
                config: @double
              )
            ],
            {again.step, again.reason} == {failure.step, failure.reason},
            do: seed

      own =
        for {seed, failure} <- failures,
            double_refund?(failure),
            failure.sent_assigns == failing_leaf(failure).assigns,
            do: seed

      runs = for {_seed, failure} <- failures, do: failure.shrink_runs

      IO.puts(
        "double refund, shrunk: three steps (a payment, a refund per lane) " <>
          "#{length(shaped)} of #{length(@fault_seeds)}; replays to the same leaf and reason " <>
          "#{length(replayed)} of #{length(@fault_seeds)}; sent assigns of the failing leaf " <>
          "#{length(own)} of #{length(@fault_seeds)}; shrink runs min/median/max " <>
          "#{spread(runs)} (reference 16/22/83)"
      )

      assert length(shaped) == length(@fault_seeds)
      assert length(replayed) == length(@fault_seeds)
      assert length(own) == length(@fault_seeds)
    end
  end

  describe "lanes that do not contend" do
    test "keep every lane leaf's prediction as each lane alone predicts it" do
      lanes = [lanes: 2, lane_steps: 3, yields: 1, max_steps: 4]

      rows =
        for seed <- @correct_seeds,
            plan = Next.plan(CardPayments.Model, seed, lanes),
            alone = LanePredictions.lane_alone(CardPayments.Model, plan),
            key <- lane_keys(plan),
            do: Map.fetch!(plan.predicted, key) == Map.fetch!(alone, key)

      kept = Enum.count(rows, & &1)

      IO.puts(
        "lanes that do not contend: lane leaves predicted as each lane alone " <>
          "#{kept} of #{length(rows)}"
      )

      assert rows != []
      assert kept == length(rows)
    end
  end
end
