defmodule PropertyDamage.Next.LanesOverlapOutcomesTest do
  # Listed outcomes at a lane leaf that overlaps a leaf of the other lane.
  #
  # Lane 1 writes the register and its write yields twice; lane 2 claims the
  # register inside that write. A claim of an empty register may answer
  # `Pending` or `Empty` (listed in that order), and a claim of a written
  # register answers `Held` with its value. The plan predicts the lane
  # leaves in the order of their first points, the write first, so it
  # predicts `Held` for the claim. When the write takes effect at its
  # answer, the claim meets an empty register and answers `Empty`: only the
  # order that puts the claim first explains it, with the second outcome
  # that order lists, which the journal as run records. That index counts
  # the outcomes of an order the plan does not predict in, so the journal
  # as run builds and replays as it ran. A claim answer no outcome of any
  # order explains fails at the claim, naming the 2 orders tried.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.{Failure, StepSpec}
  alias PropertyDamage.Next.Test.RegisterLanes
  alias PropertyDamage.Next.Test.RegisterLanes.{Register, Write, Written}

  defmodule Pending do
    @moduledoc false
    defstruct []
  end

  defmodule Empty do
    @moduledoc false
    defstruct []
  end

  defmodule Held do
    @moduledoc false
    defstruct [:value]
  end

  defmodule Garbled do
    @moduledoc false
    defstruct []
  end

  defmodule Claim do
    @moduledoc false
    use PropertyDamage.Next.Command
    defstruct [:tag]
    def generator(_state, fields), do: Map.merge(%{tag: integer(1..1_000_000_000)}, fields)
  end

  defmodule Simulator do
    @moduledoc false
    @behaviour PropertyDamage.Model.Simulator
    alias PropertyDamage.Next.LanesOverlapOutcomesTest, as: T

    @impl true
    def simulate(%Write{value: value}, _state), do: [%Written{value: value}]

    def simulate(%T.Claim{}, %{value: nil}),
      do: PropertyDamage.Next.outcomes([[%T.Pending{}], [%T.Empty{}]])

    def simulate(%T.Claim{}, %{value: value}), do: [%T.Held{value: value}]
  end

  defmodule Model do
    @moduledoc false
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.LanesOverlapOutcomesTest, as: T

    def steps, do: StepSpec.normalize([Write, T.Claim])
    def simulator, do: T.Simulator
    def command_sequence_projection, do: Register
  end

  defmodule Desk do
    @moduledoc false
    # A write yields twice and its value takes effect at the point `:effect`
    # names: 1, its call, or `:answer`. A claim answers what the register
    # holds; with `fault: :garbled` it answers `Garbled`.
    @behaviour PropertyDamage.Next.Adapter
    alias PropertyDamage.Next.LanesOverlapOutcomesTest, as: T

    @impl true
    def setup(config, _runtime) do
      {:ok, register} = Agent.start(fn -> nil end)
      {:ok, Map.put(config, :register, register)}
    end

    @impl true
    def teardown(%{register: register}), do: Agent.stop(register)

    @impl true
    def execute(%Write{} = write, _assigns, context), do: write_point(write, 1, context)

    def execute(%T.Claim{}, _assigns, %{fault: :garbled}), do: {:ok, [%T.Garbled{}]}

    def execute(%T.Claim{}, _assigns, context) do
      case Agent.get(context.register, & &1) do
        nil -> {:ok, [%T.Empty{}]}
        value -> {:ok, [%T.Held{value: value}]}
      end
    end

    # Point `at` of a write: points 1 and 2 yield, point 3 answers.
    defp write_point(%Write{value: value} = write, at, context) do
      if at == context.effect or (at == 3 and context.effect == :answer),
        do: Agent.update(context.register, fn _held -> value end)

      if at < 3,
        do: {:yield, fn -> write_point(write, at + 1, context) end},
        else: {:ok, [%Written{value: value}]}
    end
  end

  @opts [lanes: 2, lane_steps: 3, yields: 2, max_steps: 0]
  @seeds Enum.to_list(1..10)

  # Lane 1 writes and lane 2 claims. The write starts first and resumes once
  # the claim has answered: lane 2's slot 1 holds points 0 to 2.
  defp plan(seed),
    do: RegisterLanes.script(Model, seed, @opts, %{1 => [Write], 2 => [Claim]}, %{1 => [0, 3, 3]})

  defp claim_key(plan) do
    [%{key: key}] = Enum.filter(plan.steps, &match?(%{key: {2, _slot}}, &1))
    key
  end

  defp replay(journal, config) do
    config = Map.merge(%{effect: :answer, fault: nil}, config)
    Next.replay(journal, model: Model, adapter: Desk, config: config)
  end

  test "a correct desk passes; a claim the write overlaps takes the second outcome of the order that puts it first" do
    rows =
      for seed <- @seeds do
        plan = plan(seed)
        claim = claim_key(plan)
        [%{command: %Write{value: value}}] = Enum.filter(plan.steps, &match?(%{key: {1, _}}, &1))

        # The plan predicts in the order of first points, the write first.
        assert plan.predicted[claim] == [%Held{value: value}]
        refute Map.has_key?(plan.outcomes, claim)

        {:ok, %{journal: at_answer}} = replay(plan.journal, %{effect: :answer})
        {:ok, %{journal: at_call}} = replay(plan.journal, %{effect: 1})

        # The journal as run records the outcome taken, and rebuilds and
        # replays as it ran, without a ModelChangedError.
        rebuilt = Next.plan(Model, at_answer)
        {:ok, %{journal: again}} = replay(at_answer, %{effect: :answer})

        {at_answer.entries[{claim, :outcome}], Map.has_key?(at_call.entries, {claim, :outcome}),
         rebuilt.steps == plan.steps, again == at_answer}
      end

    took_second = Enum.count(rows, &match?({2, _, _, _}, &1))
    plain_at_call = Enum.count(rows, &match?({_, false, _, _}, &1))
    rebuilt = Enum.count(rows, &match?({_, _, true, true}, &1))

    IO.puts(
      "overlapping claim: took the second outcome #{took_second} of #{length(@seeds)}; " <>
        "no outcome recorded with the effect at the call #{plain_at_call} of #{length(@seeds)}; " <>
        "journal as run rebuilt and replayed #{rebuilt} of #{length(@seeds)}"
    )

    assert took_second == length(@seeds)
    assert plain_at_call == length(@seeds)
    assert rebuilt == length(@seeds)
  end

  test "control: a claim answer no listed outcome explains in any order fails at the claim, naming 2 orders" do
    for seed <- @seeds do
      plan = plan(seed)
      claim = claim_key(plan)

      assert {:error, %Failure{step: ^claim, reason: reason} = failure} =
               replay(plan.journal, %{fault: :garbled})

      assert {:events_differ, ^claim, _predicted, [%Garbled{}]} = reason
      assert Failure.format(failure) =~ "2 orders"
    end
  end
end
