defmodule PropertyDamage.Next.LanesEntryGateTest do
  # A gate on an entry inside a lane. A visit to the till runs as a probe of
  # the total, then a spend of the visit's amount that is sent only when its
  # gate finds the total at least that amount. Deposits raise the total and
  # spends lower it, in either lane.
  #
  # The gate is asked when the commands are drawn, on the lane's own state:
  # it sees the state its lane alone predicts after the probe, the drawn
  # visit, the visit's shared values and the lane's own prediction of the
  # probe. It is not asked again when PD predicts the lane leaves in the
  # order they run, so when the other lane's leaves, run before the spend,
  # would have changed its answer, the spend stays as drawn and the
  # comparison judges what the till answers. The gate tells the test process
  # what it sees. Each probe runs a saved list of seeds and prints its
  # counts.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [once: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Gen, Scope, StepSpec}
  alias PropertyDamage.Next.Test.LanePredictions

  @moduletag timeout: 600_000

  @lanes [lanes: 2, lane_steps: 3, yields: 1, max_steps: 2]
  @seeds Enum.to_list(1..60)

  defmodule Added do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Probed do
    @moduledoc false
    defstruct [:total, :tag]
  end

  defmodule Spent do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule SpendRefused do
    @moduledoc false
    defstruct [:amount]
  end

  defmodule Add do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..5)}, fields)
  end

  defmodule Visit do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
    def generator(_state, fields), do: Map.merge(%{amount: integer(1..3)}, fields)
  end

  defmodule Probe do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:tag]
  end

  defmodule Spend do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:amount]
  end

  defmodule Simulator do
    @moduledoc false
    # Predicts a spend refused when it is more than the total it is given.
    @behaviour PropertyDamage.Model.Simulator
    alias PropertyDamage.Next.LanesEntryGateTest, as: T

    @impl true
    def simulate(%T.Add{amount: amount}, _state), do: [%T.Added{amount: amount}]
    def simulate(%T.Probe{tag: tag}, state), do: [%T.Probed{total: state.total, tag: tag}]

    def simulate(%T.Spend{amount: amount}, state) do
      if amount <= state.total,
        do: [%T.Spent{amount: amount}],
        else: [%T.SpendRefused{amount: amount}]
    end
  end

  defmodule Till do
    @moduledoc false
    use PropertyDamage.Model.Projection
    alias PropertyDamage.Next.LanesEntryGateTest, as: T

    @impl true
    def init, do: %{total: 0}

    @impl true
    def apply(state, %T.Added{amount: amount}), do: %{state | total: state.total + amount}
    def apply(state, %T.Spent{amount: amount}), do: %{state | total: state.total - amount}
    def apply(state, _event), do: state
  end

  defmodule TillModel do
    @moduledoc false
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.LanesEntryGateTest, as: T

    def steps do
      [{T.Add, weight: 1}, {T.Visit, weight: 2}]
      |> StepSpec.normalize()
      |> StepSpec.rewrite(once(&T.visit/1))
    end

    def simulator, do: T.Simulator
    def command_sequence_projection, do: T.Till
  end

  defmodule TillService do
    @moduledoc false
    # Refuses a spend of more than the total. With `fault: :overdraw` it
    # books every spend.
    @behaviour PropertyDamage.Next.Adapter
    alias PropertyDamage.Next.LanesEntryGateTest, as: T

    @impl true
    def setup(config, _runtime) do
      {:ok, till} = Agent.start(fn -> 0 end)
      {:ok, %{till: till, fault: Map.get(config, :fault)}}
    end

    @impl true
    def teardown(%{till: till}) do
      if Process.alive?(till), do: Agent.stop(till)
      :ok
    end

    @impl true
    def execute(command, _assigns, context),
      do: {:ok, Agent.get_and_update(context.till, &answer(command, &1, context.fault))}

    defp answer(%T.Add{amount: amount}, total, _fault),
      do: {[%T.Added{amount: amount}], total + amount}

    defp answer(%T.Probe{tag: tag}, total, _fault),
      do: {[%T.Probed{total: total, tag: tag}], total}

    defp answer(%T.Spend{amount: amount}, total, fault) do
      if amount <= total or fault == :overdraw,
        do: {[%T.Spent{amount: amount}], total - amount},
        else: {[%T.SpendRefused{amount: amount}], total}
    end
  end

  @doc false
  def visit(%StepSpec{command: Visit}) do
    [
      {[
         {Probe, as: :probe, fields: fn %{shared: shared} -> %{tag: shared.tag} end},
         {Spend,
          when: &__MODULE__.gate/1, fields: fn %{parent: visit} -> %{amount: visit.amount} end}
       ], shared: %{tag: Gen.integer(1..1_000_000)}}
    ]
  end

  def visit(spec), do: spec

  # The spend's gate: it tells the test process what it sees.
  @doc false
  def gate(%Scope{} = scope) do
    send(self(), {:lane_gate, scope})
    scope.state.total >= scope.parent.amount
  end

  defp gates(acc \\ []) do
    receive do
      {:lane_gate, scope} -> gates([scope | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # The visits of `plan` in the order generation draws them (the prefix,
  # then lane 1, then lane 2), each with its probe leaf and its spend leaf
  # or nil.
  defp visits(plan) do
    for lane <- [0, 1, 2],
        step <- LanePredictions.steps(plan, lane),
        match?(%Visit{}, step.command) do
      [probe | rest] = step.leaves
      %{step: step, lane: lane, probe: probe, spend: List.first(rest)}
    end
  end

  defp state_after(model, plan, state, leaf) do
    projection = model.command_sequence_projection()

    model
    |> LanePredictions.predict(plan, leaf, state)
    |> Enum.reduce(state, &projection.apply(&2, &1))
  end

  # The gate's answer on the state the leaves before the spend leave in the
  # order they run: right before the spend when it was sent, right after the
  # probe when it was withheld.
  defp in_order_answer(plan, visit) do
    order = LanePredictions.first_points(plan)

    state =
      case visit.spend do
        nil -> LanePredictions.in_order_state_after(TillModel, plan, order, visit.probe.key)
        spend -> Map.fetch!(LanePredictions.in_order_states(TillModel, plan, order), spend.key)
      end

    state.total >= visit.step.command.amount
  end

  describe "a gate on an entry inside a lane" do
    test "sees the lane's own state, the drawn command, the shared values and the lane's own predictions, once per entry, when the commands are drawn" do
      rows =
        for seed <- @seeds do
          gates()
          plan = Next.plan(TillModel, seed, @lanes)
          seen = gates()
          visits = visits(plan)

          assert {seed, length(seen)} == {seed, length(visits)}

          alone = LanePredictions.lane_alone(TillModel, plan)
          states = LanePredictions.lane_alone_states(TillModel, plan)

          for {visit, scope} <- Enum.zip(visits, seen) do
            assert scope.parent == visit.step.command
            assert scope.shared == %{tag: visit.probe.command.tag}
            assert visit.spend != nil == scope.state.total >= visit.step.command.amount

            if visit.lane in [1, 2] do
              probe = Map.fetch!(alone, visit.probe.key)

              state =
                state_after(TillModel, plan, Map.fetch!(states, visit.probe.key), visit.probe)

              assert scope.predicted == %{probe: probe}
              assert scope.state == state
            end
          end

          assert {:ok, _} = Next.replay(plan.journal, model: TillModel, adapter: TillService)
          again = gates()

          {seed, Enum.count(visits, &(&1.lane in [1, 2])), length(again) - length(visits),
           Enum.count(visits, &(&1.lane in [1, 2] and &1.spend == nil))}
        end

      lane_gates = rows |> Enum.map(&elem(&1, 1)) |> Enum.sum()
      extra = rows |> Enum.map(&elem(&1, 2)) |> Enum.sum()
      withheld = rows |> Enum.map(&elem(&1, 3)) |> Enum.sum()

      IO.puts(
        "gates inside lanes: #{lane_gates} asked when drawn, #{withheld} of them withheld their " <>
          "entry; gate calls beyond the draws while replaying #{extra}"
      )

      assert lane_gates > 0
      assert withheld in 1..(lane_gates - 1)//1
      assert extra == 0
    end

    test "keeps the entry as drawn when the other lane would have changed the gate's answer, and the comparison judges the till's answer" do
      rows =
        for seed <- @seeds do
          plan = Next.plan(TillModel, seed, @lanes)
          gates()

          flipped =
            for visit <- visits(plan),
                visit.lane in [1, 2],
                in_order_answer(plan, visit) != (visit.spend != nil),
                do: visit

          correct = Next.replay(plan.journal, model: TillModel, adapter: TillService)

          overdraw =
            Next.replay(plan.journal,
              model: TillModel,
              adapter: TillService,
              config: %{fault: :overdraw}
            )

          gates()
          {seed, plan, flipped, correct, overdraw}
        end

      sent =
        for {_seed, _plan, flipped, _, _} <- rows, visit <- flipped, visit.spend != nil, do: visit

      held =
        for {_seed, _plan, flipped, _, _} <- rows, visit <- flipped, visit.spend == nil, do: visit

      failed = for {seed, _plan, _flipped, {:error, _}, _} <- rows, do: seed

      found =
        for {seed, plan, flipped, _correct, {:error, %Failure{} = failure}} <- rows,
            {:events_differ, key, [%SpendRefused{}], [%Spent{}]} <- [failure.reason],
            Enum.any?(flipped, &(&1.spend != nil and &1.spend.key == key)),
            LanePredictions.leaf(plan, key).step == failure.step,
            do: seed

      overdrawn = for {seed, _plan, _flipped, _correct, {:error, _}} <- rows, do: seed

      IO.puts(
        "gates inside lanes, answer changed by the other lane: entries sent though the order " <>
          "they ran in would withhold them #{length(sent)}, withheld though it would send them " <>
          "#{length(held)}; correct till failed #{length(failed)} of #{length(@seeds)}; " <>
          "overdrawing till failed #{length(overdrawn)} of #{length(@seeds)}, at such a sent " <>
          "entry #{length(found)}"
      )

      assert sent != []
      assert held != []
      assert failed == []
      assert found != []
      assert found == overdrawn
    end
  end
end
