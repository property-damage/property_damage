defmodule PropertyDamage.Next.ExternalNilTest do
  # A field marked `external()` is a value the system under test must mint.
  # When the system answers `nil` for it, the leaf that should have minted
  # it fails with `{:events_differ, leaf_key, predicted, real}`, a
  # difference of the fields, and the run stops there.
  #
  # The measurement: a ping service stamps each ping with a counter in a
  # field marked `external()` that no later command reads. It never answers
  # `nil`, so no plan fails. The control predicts the same field as `nil`
  # with no marker, and every plan fails at its first ping.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, Placeholder}

  @seeds Enum.to_list(1..60)

  defmodule Pinged do
    @moduledoc false
    import PropertyDamage, only: [external: 0]
    defstruct [:n, at: external()]
  end

  defmodule Ping do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:n]
    def generator(_state, fields), do: Map.merge(%{n: integer(1..9)}, fields)
  end

  defmodule MarkedSimulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator
    alias PropertyDamage.Next.ExternalNilTest.{Ping, Pinged}

    @impl true
    def simulate(%Ping{n: n}, _state), do: [%Pinged{n: n}]
  end

  defmodule UnmarkedSimulator do
    @moduledoc false
    # Predicts the counter field as `nil`, with no marker.
    @behaviour PropertyDamage.Model.Simulator
    alias PropertyDamage.Next.ExternalNilTest.{Ping, Pinged}

    @impl true
    def simulate(%Ping{n: n}, _state), do: [%Pinged{n: n, at: nil}]
  end

  defmodule MarkedModel do
    @moduledoc false
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.ExternalNilTest.{MarkedSimulator, Ping}
    alias PropertyDamage.Next.StepSpec
    alias PropertyDamage.Next.Test.Fixtures.EmptyProjection

    def steps, do: StepSpec.normalize([Ping])
    def simulator, do: MarkedSimulator
    def command_sequence_projection, do: EmptyProjection
  end

  defmodule UnmarkedModel do
    @moduledoc false
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.ExternalNilTest.{Ping, UnmarkedSimulator}
    alias PropertyDamage.Next.StepSpec
    alias PropertyDamage.Next.Test.Fixtures.EmptyProjection

    def steps, do: StepSpec.normalize([Ping])
    def simulator, do: UnmarkedSimulator
    def command_sequence_projection, do: EmptyProjection
  end

  defmodule CounterService do
    @moduledoc false
    # Stamps each ping with a counter from 1 per execution, or with `nil`
    # when the config says `answer: nil`.
    @behaviour PropertyDamage.Next.Adapter
    alias PropertyDamage.Next.ExternalNilTest.{Ping, Pinged}

    @impl true
    def setup(config, _runtime) do
      {:ok, counter} = Agent.start(fn -> 0 end)
      {:ok, Map.put(config, :counter, counter)}
    end

    @impl true
    def teardown(%{counter: counter}) do
      if Process.alive?(counter), do: Agent.stop(counter)
      :ok
    end

    @impl true
    def execute(%Ping{n: n}, _assigns, context) do
      at = Agent.get_and_update(context.counter, &{&1 + 1, &1 + 1})
      at = if Map.has_key?(context, :answer), do: context.answer, else: at
      {:ok, [%Pinged{n: n, at: at}]}
    end
  end

  defp run(model, seed, config \\ %{}) do
    Next.run(
      model: model,
      adapter: CounterService,
      config: config,
      seed: seed,
      max_steps: 6,
      max_plans: 1,
      shrink: false
    )
  end

  defp kind({:events_differ, _leaf_key, predicted, real}) do
    cond do
      length(predicted) != length(real) -> :count
      Enum.map(predicted, &module_of/1) != Enum.map(real, &module_of/1) -> :module
      true -> :fields
    end
  end

  defp module_of(%module{}), do: module
  defp module_of(other), do: other

  defp holds_ping?(plan), do: Enum.any?(plan.steps, &match?(%Ping{}, &1.command))

  describe "a counter in a field marked external()" do
    test "no plan of 60 fails, and every plan holds the command" do
      failed = Enum.count(@seeds, &match?({:error, _}, run(MarkedModel, &1)))
      holding = Enum.count(@seeds, &holds_ping?(Next.plan(MarkedModel, &1, max_steps: 6)))

      IO.puts(
        "counter marked external(): failed #{failed} of #{length(@seeds)}; " <>
          "plans holding the command #{holding} of #{length(@seeds)}"
      )

      assert failed == 0
      assert holding == 60
    end

    test "control: the same field predicted as nil fails every plan with a field difference" do
      results = for seed <- @seeds, do: run(UnmarkedModel, seed)

      fields =
        Enum.count(results, fn
          {:error, %Failure{step: {0, 1}, reason: {:events_differ, {0, 1}, _, _} = reason}} ->
            kind(reason) == :fields

          _other ->
            false
        end)

      IO.puts("counter predicted as nil: failed with a field difference #{fields} of 60")
      assert fields == 60
    end
  end

  describe "a system that answers nil for a field marked external()" do
    test "fails at the leaf that should have minted it, with a field difference" do
      assert {:error, %Failure{} = failure} = run(MarkedModel, 1, %{answer: nil})

      assert {:events_differ, {0, 1}, predicted, real} = failure.reason
      assert failure.step == {0, 1}
      assert [%Pinged{at: %Placeholder{step: {0, 1}, event_index: 0, path: [:at]}}] = predicted
      assert [%Pinged{at: nil}] = real
      assert kind(failure.reason) == :fields
    end

    test "control: the same system answering a value passes" do
      assert {:ok, %{plans: 1}} = run(MarkedModel, 1)
      assert {:ok, %{plans: 1}} = run(MarkedModel, 1, %{answer: "stamp-1"})
    end
  end
end
