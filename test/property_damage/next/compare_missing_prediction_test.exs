defmodule PropertyDamage.Next.CompareMissingPredictionTest do
  # A plan whose `predicted` map lacks a leaf it sends breaks an invariant of
  # the engine, since every generated plan predicts every leaf. With the
  # comparison on, the run raises and names the leaf, instead of skipping it.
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

    error = assert_raise RuntimeError, fn -> run(trimmed, compare_events: true) end

    assert Exception.message(error) =~ inspect(key)
    assert Exception.message(error) =~ "no prediction"
  end

  test "control: the same plan with every prediction compares and passes" do
    assert :ok = run(plan(), compare_events: true)
  end

  test "control: with the comparison off, the missing prediction is not looked up" do
    plan = plan()
    [key | _] = Map.keys(plan.predicted)
    trimmed = %{plan | predicted: Map.delete(plan.predicted, key)}

    assert :ok = run(trimmed, compare_events: false)
  end
end
