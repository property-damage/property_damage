defmodule PropertyDamage.Next.CompareMissingPredictionTest do
  # A plan whose `predicted` map lacks a leaf it sends breaks an invariant of
  # the engine, since every generated plan predicts every leaf. The
  # comparison raises and names the leaf, instead of skipping it.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Checks, Execution}
  alias PropertyDamage.Next.Test.CardPayments.{Adapter, Model}

  defp plan, do: Next.plan(Model, 3, max_steps: 4)

  defp run(plan, opts),
    do: Execution.run(plan, Adapter, %{}, Checks.load!(Model), opts)

  test "a leaf without a prediction raises, naming the leaf key" do
    plan = plan()
    [key | _] = Map.keys(plan.predicted)
    trimmed = %{plan | predicted: Map.delete(plan.predicted, key)}

    error = assert_raise RuntimeError, fn -> run(trimmed, []) end

    assert Exception.message(error) =~ inspect(key)
    assert Exception.message(error) =~ "no prediction"
  end

  test "control: the same plan with every prediction compares and passes" do
    assert :ok = run(plan(), [])
  end

  test "a leaf of a lane without a prediction raises too, naming the leaf key" do
    plan = Next.plan(Model, 3, max_steps: 1, lanes: 2, lane_steps: 1, yields: 1)

    lane_key? = fn
      {{lane, _slot}, _index} -> lane in [1, 2]
      {lane, _slot} -> lane in [1, 2]
    end

    assert Enum.any?(Map.keys(plan.predicted), lane_key?)
    trimmed = %{plan | predicted: Map.reject(plan.predicted, fn {key, _} -> lane_key?.(key) end)}

    error = assert_raise RuntimeError, fn -> run(trimmed, []) end
    assert Exception.message(error) =~ "no prediction"

    assert Enum.any?(
             Map.keys(plan.predicted),
             &(lane_key?.(&1) and Exception.message(error) =~ inspect(&1))
           )

    assert :ok = run(plan, [])
  end
end
