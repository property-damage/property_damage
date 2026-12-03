defmodule PropertyDamage.Next.EventsComparisonOptionTest do
  # The comparison of predicted and real events covers the leaves of the
  # prefix of a plan with two lanes and every leaf of a lane step.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Failure

  @moduletag timeout: 300_000

  # The failure reason, as this file names it.
  @differ :events_differ

  defmodule Ping do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct []
  end

  defmodule Pong do
    @moduledoc false
    defstruct [:n]
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator

    @impl true
    def simulate(_ping, _state), do: [%PropertyDamage.Next.EventsComparisonOptionTest.Pong{n: 1}]
  end

  defmodule Adapter do
    @moduledoc false
    # A system that answers every ping with another number than predicted.
    @behaviour PropertyDamage.Next.Adapter

    @impl true
    def setup(config, _runtime), do: {:ok, config}

    @impl true
    def execute(_ping, _assigns, _context),
      do: {:ok, [%PropertyDamage.Next.EventsComparisonOptionTest.Pong{n: 2}]}
  end

  defmodule LeavesModel do
    @moduledoc false
    # Every ping step runs as two pings.
    use PropertyDamage.Next.Model

    import PropertyDamage.Next.StepSpec, only: [once: 1]

    alias PropertyDamage.Next.EventsComparisonOptionTest.{Ping, Simulator}
    alias PropertyDamage.Next.StepSpec

    def steps, do: StepSpec.rewrite([Ping], once(&twice/1))
    defp twice(%StepSpec{command: Ping}), do: [[Ping, Ping]]
    defp twice(spec), do: spec

    def simulator, do: Simulator
    def command_sequence_projection, do: PropertyDamage.Next.Test.Fixtures.EmptyProjection
  end

  defmodule PlainModel do
    @moduledoc false
    use PropertyDamage.Next.Model

    alias PropertyDamage.Next.EventsComparisonOptionTest.{Ping, Simulator}
    alias PropertyDamage.Next.StepSpec

    def steps, do: StepSpec.normalize([Ping])
    def simulator, do: Simulator
    def command_sequence_projection, do: PropertyDamage.Next.Test.Fixtures.EmptyProjection
  end

  @lanes [lanes: 2, lane_steps: 2, yields: 1]

  defp lane_run(model, max_steps) do
    [model: model, adapter: Adapter, seed: 1, max_plans: 5, shrink: false]
    |> Keyword.merge([{:max_steps, max_steps}] ++ @lanes)
    |> Next.run()
  end

  describe "lanes" do
    test "a difference at a leaf of a lane step fails at that leaf's step" do
      plan = Next.plan(LeavesModel, 1, [max_steps: 0] ++ @lanes)
      assert [_ | _] = plan.steps

      assert Enum.all?(
               plan.steps,
               &match?(%{key: {lane, _slot}, leaves: [_, _]} when lane in [1, 2], &1)
             )

      assert {:error, %Failure{step: {lane, _slot} = step, reason: reason}} =
               lane_run(LeavesModel, 0)

      assert lane in [1, 2]
      assert {@differ, {^step, 0}, [%Pong{n: 1}], [%Pong{n: 2}]} = reason
    end

    test "a difference at a lane step without alternatives fails at that step" do
      assert {:error, %Failure{step: {lane, _slot} = step, reason: reason}} =
               lane_run(PlainModel, 0)

      assert lane in [1, 2]
      assert reason == {@differ, step, [%Pong{n: 1}], [%Pong{n: 2}]}
    end

    test "the same difference in the prefix of a plan with two lanes fails at the prefix step" do
      assert {:error, %Failure{} = failure} = lane_run(LeavesModel, 1)
      assert failure.step == {0, 1}

      assert failure.reason ==
               {@differ, {{0, 1}, 0}, [%Pong{n: 1}], [%Pong{n: 2}]}

      assert {:error, %Failure{step: {0, 1}, reason: {@differ, {0, 1}, _, _}}} =
               lane_run(PlainModel, 1)
    end
  end
end
