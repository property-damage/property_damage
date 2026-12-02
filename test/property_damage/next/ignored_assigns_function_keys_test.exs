defmodule PropertyDamage.Next.IgnoredAssignsFunctionKeysTest do
  # The load check of `:ignored_assigns` sees the keys of an `assigns:` map
  # but not the keys an `assigns:` function returns, since a function runs
  # only at a draw. These tests pin what the check accepts and refuses.
  use ExUnit.Case, async: true

  alias PropertyDamage.Next
  alias PropertyDamage.Next.Gen
  alias PropertyDamage.Next.StepSpec
  alias PropertyDamage.Next.Test.Fixtures, as: F

  defmodule QuietAdapter do
    @moduledoc false
    # Acts on no assign, so no assign is acknowledged.
    @behaviour PropertyDamage.Next.Adapter

    @impl true
    def setup(_config, runtime), do: {:ok, %{pd: runtime}}

    @impl true
    def execute(_command, _assigns, _context), do: {:ok, []}
  end

  defmodule FunctionModel do
    @moduledoc false
    use PropertyDamage.Next.Model

    def steps,
      do: StepSpec.normalize([{F.Plain, assigns: fn _ -> %{echo: Gen.member_of([true])} end}])

    def simulator, do: F.NullSimulator
    def command_sequence_projection, do: F.EmptyProjection
  end

  defmodule MapOnlyModel do
    @moduledoc false
    use PropertyDamage.Next.Model

    def steps, do: StepSpec.normalize([{F.Plain, assigns: %{retry: Gen.member_of([true])}}])

    def simulator, do: F.NullSimulator
    def command_sequence_projection, do: F.EmptyProjection
  end

  defmodule MapAndFunctionModel do
    @moduledoc false
    use PropertyDamage.Next.Model

    def steps,
      do:
        StepSpec.normalize([
          {F.Plain, assigns: %{retry: Gen.member_of([true])}}
        ])
        |> StepSpec.transform(
          &StepSpec.merge(&1, assigns: fn _ -> %{echo: Gen.member_of([true])} end)
        )

    def simulator, do: F.NullSimulator
    def command_sequence_projection, do: F.EmptyProjection
  end

  defp opts(model, ignored),
    do: [
      model: model,
      adapter: QuietAdapter,
      seed: 7,
      max_steps: 2,
      max_plans: 1,
      ignored_assigns: ignored
    ]

  test "a key only an assigns: function returns is accepted at load" do
    assert {:ok, %{assigns: %{QuietAdapter => rows}}} =
             Next.run(opts(FunctionModel, [:echo]))

    assert [%{key: :echo, set: 2, acknowledged: 0}] = rows
  end

  test "a key no spec sets is not refused at load while the model holds an assigns: function" do
    assert {:error, %{reason: {:unacknowledged_assigns, rows}}} =
             Next.run(opts(FunctionModel, [:typo]))

    assert [%{key: :echo}] = rows
  end

  test "a key no spec sets is accepted beside the keys of an assigns: map once a function exists" do
    assert {:error, %{reason: {:unacknowledged_assigns, _}}} =
             Next.run(opts(MapAndFunctionModel, [:typo]))
  end

  test "control: with only assigns: maps, a key no spec sets is refused at load" do
    assert_raise ArgumentError, ~r/:typo/, fn ->
      Next.run(opts(MapOnlyModel, [:typo]))
    end
  end
end
