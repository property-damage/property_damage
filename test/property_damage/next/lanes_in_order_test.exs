defmodule PropertyDamage.Next.LanesInOrderTest do
  # With two lanes, the commands stay as each lane drew them, and once the
  # schedule is drawn PD predicts the lane leaves again, in the order the
  # leaves complete when none yields, from the predicted state after the
  # prefix. The plan's `predicted` holds those predictions.
  #
  # The tests compute the order and the predictions here: the order from
  # the plan's schedule (a lane-1 leaf runs once lane 2's next leaf sits at
  # or after its first point), the predictions by folding the model's
  # simulator and projection in that order. The order is checked against
  # the calls the service received.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Test.{CardLanes, CardPayments, ContendRefunds, LanePredictions}
  alias PropertyDamage.Next.Test.ContendRefunds.{Adapter, Model}

  @moduletag timeout: 600_000

  @lanes [lanes: 2, lane_steps: 3, yields: 1, max_steps: 4]
  @seeds Enum.to_list(1..60)
  @draw_seeds Enum.to_list(1..20)

  # The draws of plans 1..20 of each model, as the engine drew them before
  # the lanes were predicted in order: every journal entry, every step's
  # command and assigns, every leaf, and the schedule.
  @draws %{
    ContendRefunds.Model => "e52821921d8dd76c65b683c0516278e7677691ec832ef943a72a817d0829683d",
    CardPayments.Model => "9851e2977256dc3086d57f541768c3234f42b0b2b72b94e4c669985d3166db11"
  }

  defp lane_keys(plan),
    do: for(lane <- [1, 2], leaf <- LanePredictions.lane_leaves(plan, lane), do: leaf.key)

  defp contend_calls(acc \\ []) do
    receive do
      {:contend_call, command, answer} -> contend_calls([{command, answer} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp draws(plan) do
    steps =
      for step <- plan.steps do
        leaves = Enum.map(step.leaves || [], &{&1.key, &1.command, &1.assigns})
        {step.key, step.spec_id, step.command, step.assigns, step.path, leaves}
      end

    {plan.journal.entries |> Enum.sort(), steps, plan.schedule}
  end

  defp digest(model) do
    @draw_seeds
    |> Enum.map(&draws(Next.plan(model, &1, @lanes)))
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  test "the order of first points is the order the service receives the lane leaves in" do
    agreed =
      for seed <- @seeds do
        plan = Next.plan(Model, seed, @lanes)

        assert {:ok, _} =
                 Next.replay(plan.journal,
                   model: Model,
                   adapter: Adapter,
                   config: %{recorder: self()}
                 )

        prefix =
          for step <- LanePredictions.steps(plan, 0),
              _ <- LanePredictions.leaves(step),
              do: {0, step.key}

        lanes =
          for key <- LanePredictions.first_points(plan),
              %{step: {lane, _} = step} = LanePredictions.leaf(plan, key),
              do: {lane, step}

        assert {:ok, attributions} = CardLanes.attributions(plan, contend_calls())
        (prefix ++ lanes) in attributions
      end

    IO.puts(
      "order of first points equals the calls received: #{Enum.count(agreed, & &1)} of #{length(@seeds)}"
    )

    assert Enum.all?(agreed)
  end

  test "every lane leaf is predicted in the order the leaves run, from the state after the prefix" do
    rows =
      for seed <- @seeds,
          plan = Next.plan(Model, seed, @lanes),
          ordered = LanePredictions.in_order(Model, plan, LanePredictions.first_points(plan)),
          alone = LanePredictions.lane_alone(Model, plan),
          key <- lane_keys(plan) do
        predicted = Map.fetch!(plan.predicted, key)

        {predicted == Map.fetch!(ordered, key),
         Map.fetch!(ordered, key) != Map.fetch!(alone, key)}
      end

    in_order = Enum.count(rows, &elem(&1, 0))
    moved = Enum.count(rows, &elem(&1, 1))

    IO.puts(
      "lane leaves predicted in order #{in_order} of #{length(rows)}; " <>
        "lane leaves whose prediction in order differs from their lane alone #{moved}"
    )

    assert moved > 0
    assert in_order == length(rows)
  end

  test "the prefix keeps its predictions, and the draws stay as each lane drew them" do
    for seed <- @seeds do
      plan = Next.plan(Model, seed, @lanes)

      prefix =
        LanePredictions.lane_leaves(plan, 0)
        |> Enum.reduce({%{}, Model.command_sequence_projection().init()}, fn leaf, {acc, state} ->
          events = LanePredictions.predict(Model, plan, leaf, state)
          projection = Model.command_sequence_projection()
          {Map.put(acc, leaf.key, events), Enum.reduce(events, state, &projection.apply(&2, &1))}
        end)
        |> elem(0)

      for {key, events} <- prefix,
          do: assert({seed, key, plan.predicted[key]} == {seed, key, events})
    end

    for {model, expected} <- @draws do
      assert {model, digest(model)} == {model, expected}
    end
  end
end
