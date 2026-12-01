defmodule PropertyDamage.Next.SingleExecutionTest do
  # A plan runs once: one setup, one call of `execute/3` per step with the
  # step's assigns, and one teardown. A model that still defines
  # `expansions/0` runs the same way, because the engine never calls it.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Report
  alias PropertyDamage.Next.Test.RefundRun

  alias PropertyDamage.Next.Test.RefundRun.{
    AssignModel,
    PlainModel,
    Recorded,
    StatedAlternativesModel
  }

  @max_steps 6

  defp run(model, seed, opts \\ []) do
    [
      model: model,
      adapter: RefundRun.Adapter,
      seed: seed,
      max_steps: @max_steps,
      max_plans: 1,
      config: %{recorder: self(), ack: true}
    ]
    |> Keyword.merge(opts)
    |> Next.run()
  end

  defp calls(execution),
    do: Enum.map(execution.calls, fn {command, assigns, _} -> {command, assigns} end)

  test "each plan is set up once and torn down once" do
    assert {:ok, %Report{plans: 3}} = run(PlainModel, 1, max_plans: 3)

    executions = Recorded.executions()
    assert length(executions) == 3
    assert Enum.all?(executions, &(&1.teardown != nil))
  end

  test "the one execution receives every step as drawn, with the step's assigns" do
    assert {:ok, _report} = run(AssignModel, 5)
    plan = Next.plan(AssignModel, 5, max_steps: @max_steps)
    assert [execution] = Recorded.executions()

    assert calls(execution) ==
             Enum.map(plan.steps, &{Recorded.concrete(&1.command, plan), &1.assigns})
  end

  test "the assign counts are the steps of the plan, set and acknowledged once each" do
    for seed <- 1..5 do
      assert {:ok, %Report{assigns: assigns}} = run(AssignModel, seed)
      plan = Next.plan(AssignModel, seed, max_steps: @max_steps)
      rows = Map.fetch!(assigns, RefundRun.Adapter)

      assert Enum.sum(Enum.map(rows, & &1.set)) == length(plan.steps)
      assert Enum.sum(Enum.map(rows, & &1.acknowledged)) == length(plan.steps)
    end
  end

  test "a model that defines expansions/0 runs once and draws the journal of the model without it" do
    assert {:ok, %Report{plans: 1}} = run(StatedAlternativesModel, 3)
    assert [execution] = Recorded.executions()

    listed = Next.plan(StatedAlternativesModel, 3, max_steps: @max_steps)
    plain = Next.plan(PlainModel, 3, max_steps: @max_steps)

    assert length(execution.calls) == length(listed.steps)
    assert listed.journal == plain.journal
    assert listed.steps == plain.steps
  end
end
