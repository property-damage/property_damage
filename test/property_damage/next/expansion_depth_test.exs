defmodule PropertyDamage.Next.ExpansionDepthTest do
  # An expansion may nest at most 32 levels below its step: a leaf key holds
  # at most 32 positions below the step key. Generation raises when an
  # expansion would go deeper, with a message that asks for a when: gate.
  use ExUnit.Case, async: true

  import PropertyDamage.Next.StepSpec, only: [parent: 0, recurse: 1]

  alias PropertyDamage.Next
  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.Test.Fixtures.{EmptyProjection, NullSimulator}

  defmodule Link do
    @moduledoc false
    # A link of a chain: n counts the links above it.
    use PropertyDamage.Next.Command
    defstruct [:n]
    def generator(_state, fields), do: Map.merge(%{n: 0}, fields)
  end

  defmodule Chains do
    @moduledoc false
    import PropertyDamage.Next.StepSpec, only: [parent: 0]

    alias PropertyDamage.Next.ExpansionDepthTest.Link
    alias PropertyDamage.Next.StepSpec

    # A link runs as it is, or, while its n is below `limit`, as one more
    # link. The longer chain is heavy, so most chains run to the limit.
    def chain(limit) do
      fn
        %StepSpec{command: Link} ->
          [
            parent(),
            {[{Link, fields: fn %{parent: p} -> %{n: p.n + 1} end}],
             weight: 1_000, when: fn %{parent: p} -> p.n < limit end}
          ]

        spec ->
          spec
      end
    end
  end

  defmodule UpTo32 do
    @moduledoc false
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.ExpansionDepthTest.{Chains, Link}
    def steps, do: StepSpec.rewrite([Link], recurse(Chains.chain(32)))
    def simulator, do: NullSimulator
    def command_sequence_projection, do: EmptyProjection
  end

  defmodule UpTo33 do
    @moduledoc false
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.ExpansionDepthTest.{Chains, Link}
    def steps, do: StepSpec.rewrite([Link], recurse(Chains.chain(33)))
    def simulator, do: NullSimulator
    def command_sequence_projection, do: EmptyProjection
  end

  defmodule AlwaysTwice do
    @moduledoc false
    # A link always runs as itself sent twice, at every level.
    use PropertyDamage.Next.Model
    alias PropertyDamage.Next.ExpansionDepthTest.Link
    def steps, do: StepSpec.rewrite([Link], recurse(&twice/1))
    defp twice(%StepSpec{command: Link}), do: [[parent(), parent()]]
    def simulator, do: NullSimulator
    def command_sequence_projection, do: EmptyProjection
  end

  @seeds 1..20

  defp depth({inner, position}) when is_tuple(inner) and is_integer(position),
    do: 1 + depth(inner)

  defp depth(_step_key), do: 0

  defp outcome(model, seed) do
    {:ok, Next.plan(model, seed, max_steps: 1)}
  rescue
    error -> {:raised, error}
  end

  defp deepest(plan) do
    plan.steps
    |> Enum.flat_map(&(&1.leaves || [%{key: &1.key}]))
    |> Enum.map(&depth(&1.key))
    |> Enum.max(fn -> 0 end)
  end

  defp asks_for_a_gate?(%ArgumentError{} = error) do
    message = Exception.message(error)
    message =~ "32" and message =~ "when:"
  end

  defp asks_for_a_gate?(_error), do: false

  test "a gated chain whose leaves reach depth 32 builds" do
    outcomes = for seed <- @seeds, do: outcome(UpTo32, seed)
    raised = for {:raised, error} <- outcomes, do: Exception.message(error)
    built = for {:ok, plan} <- outcomes, do: plan
    at_limit = Enum.filter(built, &(deepest(&1) == 32))

    IO.puts(
      "chain gated at 32, seeds 1..20: built #{length(built)}, raised #{length(raised)}, " <>
        "a leaf at depth 32 in #{length(at_limit)}"
    )

    assert raised == []
    assert at_limit != []
    assert Enum.all?(built, &(deepest(&1) <= 32))
  end

  test "the same chain allowed one level more raises, asking for a gate" do
    outcomes = for seed <- @seeds, do: outcome(UpTo33, seed)
    raised = for {:raised, error} <- outcomes, do: error
    built = for {:ok, plan} <- outcomes, do: plan

    IO.puts("chain gated at 33, seeds 1..20: raised #{length(raised)}, built #{length(built)}")

    assert raised != []
    assert Enum.all?(raised, &asks_for_a_gate?/1)
    assert Enum.all?(built, &(deepest(&1) <= 32))
  end

  test "an expansion that always expands again raises, asking for a gate" do
    for seed <- 1..3 do
      assert {:raised, error} = outcome(AlwaysTwice, seed)
      assert asks_for_a_gate?(error), Exception.message(error)
    end
  end
end
